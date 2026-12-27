import CryptoKit
import Foundation

/// How far a session file was read and what was learned from it.
struct FileReading<State: Sendable>: Sendable {
    /// Where the line that named the session's folder is, so the folder can
    /// be read from the session again instead of being written to the index.
    struct Line: Sendable, Equatable {
        var offset: UInt64
        var length: Int
    }

    var identity: UInt64?
    /// A fingerprint of the last bytes read.
    var boundary: UInt64?
    var offset: UInt64 = 0
    var size: UInt64 = 0
    var modificationDate: Date = .distantPast
    var folderLine: Line?
    var state: State
}

/// How a reader's state is written to the index.
struct SessionIndexCodec<State: Sendable>: Sendable {
    /// Names the reader's part of the index.
    var name: String
    /// Raise it when the parser learns something new from a line, so that
    /// files are read again. `decode` has to go on reading older versions:
    /// for deleted sessions, theirs is all there is.
    var version: Int
    var folder: @Sendable (State) -> String?
    /// The records that count toward totals.
    var records: @Sendable (State) -> [ActivityRecord]
    var encode: @Sendable (State, inout SessionIndexWriter) throws -> Void
    /// Records come back without a folder; the closure's argument is the one
    /// read from the session.
    var decode: @Sendable (inout SessionIndexReader, String?) throws -> State
}

enum SessionIndexFolder {
    /// In Application Support rather than Caches, which macOS may empty:
    /// counts of deleted sessions can't be worked out again.
    /// None in unit tests, which run inside the app.
    static let standard: URL? = {
        let manager = FileManager.default
        guard !UserDefaults.standard.bool(forKey: "UsageNowTesting"), let bundle = Bundle.main.bundleIdentifier,
              let support = manager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first,
              let caches = manager.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let path = "\(bundle)/SessionIndex"
        let folder = support.appending(path: path, directoryHint: .isDirectory)
        move(caches.appending(path: path, directoryHint: .isDirectory), to: folder)
        return folder
    }()

    /// Build 35 and 36 kept the index in Caches.
    static func move(_ old: URL, to new: URL) {
        let manager = FileManager.default
        guard manager.fileExists(atPath: old.path), !manager.fileExists(atPath: new.path) else { return }
        try? manager.createDirectory(at: new.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.moveItem(at: old, to: new)
    }
}

/// Remembers between launches how far each session file was read, so that a
/// launch or All Time only reads what was added since.
///
/// Every session file has a small file of its own here, holding timestamps,
/// session and response identifiers, model names, token counts and whether a
/// subagent, skill or MCP server was involved. It never holds text
/// from a session or the name of a folder: files are named after a hash of
/// the session's path, and folders are read from the session again.
///
/// A missing, damaged or outdated file only means that its session is read
/// from the start. Files of deleted sessions stay, so that All Time doesn't
/// shrink when a tool removes its old sessions.
struct SessionIndex<State: Sendable>: Sendable {
    /// What a session may grow before its reading is written again.
    static var growthBeforeSaving: UInt64 { 4 * 1024 * 1024 }
    /// How long a session has to be left alone for its reading to be written
    /// before it has grown that much.
    static var quietBeforeSaving: TimeInterval { 5 * 60 }

    let codec: SessionIndexCodec<State>
    private let roots: [URL]
    private let directory: URL

    init?(_ codec: SessionIndexCodec<State>, roots: [URL], base: URL?) {
        guard let base else { return nil }
        self.codec = codec
        self.roots = roots
        directory = base.appending(path: "\(codec.name)-\(Self.hash(roots.map(\.path).joined(separator: "\n")))", directoryHint: .isDirectory)
    }

    /// Whether to write `reading` now. A session in use grows all the time;
    /// writing it on every refresh would add up to gigabytes a day. What
    /// isn't written is read again after a launch: at most a few megabytes
    /// per session.
    static func isWorthSaving(_ reading: FileReading<State>, savedOffset: UInt64, now: Date = .now) -> Bool {
        reading.offset >= savedOffset + growthBeforeSaving
            || now.timeIntervalSince(reading.modificationDate) >= quietBeforeSaving
    }

    // MARK: Files

    func location(of file: URL) -> URL {
        directory.appending(path: Self.hash(file.path), directoryHint: .notDirectory)
    }

    /// - Parameter folder: Reads the session's folder from its line again.
    func load(_ file: URL, folder: (FileReading<State>.Line) -> String?) -> FileReading<State>? {
        guard let data = try? Data(contentsOf: location(of: file)) else { return nil }
        return try? decode(data, folder: folder)
    }

    func save(_ reading: FileReading<State>, for file: URL) {
        do {
            let data = try encode(reading, name: file.lastPathComponent)
            let manager = FileManager.default
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let location = location(of: file)
            try data.write(to: location, options: .atomic)
            try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: location.path)
        } catch {
            Log.provider.debug("Could not write a session index file")
        }
    }

    /// The records of sessions that no longer exist. Their folder went with
    /// them: the index never knew it. A session that only moved or was
    /// compressed comes back as well; its records have the same keys.
    func deletedSessions() -> [(name: String?, records: [ActivityRecord])] {
        let manager = FileManager.default
        guard let kept = try? manager.contentsOfDirectory(atPath: directory.path) else { return [] }
        var existing = Set<String>()
        for root in roots {
            autoreleasepool {
                let files = manager.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let file = files?.nextObject() as? URL {
                    if file.lastPathComponent.contains(".jsonl") { existing.insert(Self.hash(file.path)) }
                }
            }
        }
        return kept.sorted().compactMap { file in
            guard !existing.contains(file), let data = try? Data(contentsOf: directory.appending(path: file)),
                  let (reading, name, _) = try? decodeAny(data, folder: { _ in "" }) else { return nil }
            var records = codec.records(reading.state)
            for index in records.indices { records[index].folder = nil }
            return (name, records)
        }
    }

    // MARK: Format

    private static var magic: [UInt8] { Array("TLIX".utf8) }
    /// 2 added the session's file name.
    private static var format: UInt64 { 2 }

    func encode(_ reading: FileReading<State>, name: String) throws -> Data {
        var writer = SessionIndexWriter()
        writer.bytes += Self.magic
        writer.write(Self.format)
        writer.write(UInt64(codec.version))
        writer.write(name)
        writer.write(reading.identity)
        writer.write(reading.boundary)
        writer.write(reading.offset)
        writer.write(reading.size)
        writer.write(reading.modificationDate)
        writer.write(reading.folderLine?.offset)
        writer.write(UInt64(reading.folderLine?.length ?? 0))
        try codec.encode(reading.state, &writer)
        return Data(writer.bytes) + Data(SHA256.hash(data: writer.bytes))
    }

    func decode(_ data: Data, folder: (FileReading<State>.Line) -> String?) throws -> FileReading<State> {
        let (reading, _, isCurrent) = try decodeAny(data, folder: folder)
        guard isCurrent else { throw SessionIndexReader.Failure() }
        return reading
    }

    /// Also reads what earlier versions of the app wrote.
    private func decodeAny(_ data: Data, folder: (FileReading<State>.Line) -> String?) throws
        -> (reading: FileReading<State>, name: String?, isCurrent: Bool) {
        let body = data.dropLast(SHA256.byteCount)
        guard body.count > Self.magic.count, SHA256.hash(data: body) == data.suffix(SHA256.byteCount) else {
            throw SessionIndexReader.Failure()
        }
        var reader = SessionIndexReader(bytes: [UInt8](body))
        guard try reader.read(count: Self.magic.count) == Self.magic[...] else { throw SessionIndexReader.Failure() }
        let format = try reader.readNumber(), version = try reader.readNumber()
        guard format <= Self.format, version <= UInt64(codec.version) else { throw SessionIndexReader.Failure() }
        reader.version = Int(version)
        let session = format >= 2 ? try reader.readString() : nil
        let identity = try reader.readOptionalNumber()
        let boundary = try reader.readOptionalNumber()
        let offset = try reader.readNumber()
        let size = try reader.readNumber()
        let modificationDate = try reader.readDate()
        let lineOffset = try reader.readOptionalNumber()
        let lineLength = try reader.readCount()
        let line = lineOffset.map { FileReading<State>.Line(offset: $0, length: lineLength) }
        let name = line.flatMap(folder)
        // The session no longer says what it did.
        guard (line == nil) == (name == nil) else { throw SessionIndexReader.Failure() }
        let reading = FileReading(identity: identity, boundary: boundary, offset: offset, size: size,
                                  modificationDate: modificationDate, folderLine: line, state: try codec.decode(&reader, name))
        return (reading, session, format == Self.format && version == UInt64(codec.version))
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// Writes the few kinds of values the index holds. Compact, because a month
/// of sessions has a great many records.
struct SessionIndexWriter {
    /// A record the index has no place for.
    struct Unsupported: Error {}

    fileprivate(set) var bytes: [UInt8] = []

    /// Seven bits per byte, lowest first.
    mutating func write(_ value: UInt64) {
        var rest = value
        while rest >= 0x80 {
            bytes.append(UInt8(truncatingIfNeeded: rest) | 0x80)
            rest >>= 7
        }
        bytes.append(UInt8(rest))
    }

    mutating func write(_ value: Int64) { write(UInt64(bitPattern: value)) }

    mutating func write(_ value: Bool) { bytes.append(value ? 1 : 0) }

    mutating func write(_ value: Double) {
        withUnsafeBytes(of: value.bitPattern.littleEndian) { bytes.append(contentsOf: $0) }
    }

    mutating func write(_ value: Date) { write(value.timeIntervalSinceReferenceDate) }

    mutating func write(_ value: String) {
        write(UInt64(value.utf8.count))
        bytes.append(contentsOf: value.utf8)
    }

    mutating func write(_ value: UInt64?) {
        write(value != nil)
        if let value { write(value) }
    }

    mutating func write(_ value: Int64?) { write(value.map { UInt64(bitPattern: $0) }) }

    mutating func write(_ value: Date?) {
        write(value != nil)
        if let value { write(value) }
    }

    mutating func write(_ value: String?) {
        write(value != nil)
        if let value { write(value) }
    }

    /// Records of one model response each. Only whether a record has a
    /// folder is written, not which.
    mutating func write(_ records: [ActivityRecord]) throws {
        var models: [String: Int] = [:]
        var names: [String] = []
        for model in records.lazy.compactMap(\.model) where models[model] == nil {
            models[model] = names.count
            names.append(model)
        }
        write(UInt64(names.count))
        for name in names { write(name) }
        write(UInt64(records.count))
        for record in records {
            guard record.requests == 1, record.cost == nil else { throw Unsupported() }
            write(record.key)
            write(record.timestamp)
            write(record.tokens)
            write(UInt64(record.model.flatMap { models[$0] }.map { $0 + 1 } ?? 0))
            bytes.append((record.breakdown == nil ? 0 : 1) | (record.folder == nil ? 0 : 2))
            guard let split = record.breakdown else { continue }
            write(split.input)
            write(split.output)
            write(split.cacheWrite)
            write(split.cacheRead)
            write(split.cacheWriteOneHour)
        }
    }
}

struct SessionIndexReader {
    /// Not something this version of the app wrote.
    struct Failure: Error {}

    /// The codec's version when the file was written, for `decode` to tell
    /// what it holds.
    fileprivate(set) var version = 0
    private let bytes: [UInt8]
    private var position = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    mutating func read(count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= bytes.count - position else { throw Failure() }
        defer { position += count }
        return bytes[position..<(position + count)]
    }

    mutating func readNumber() throws -> UInt64 {
        var value: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 64 {
            guard position < bytes.count else { throw Failure() }
            let byte = bytes[position]
            position += 1
            value |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return value }
            shift += 7
        }
        throw Failure()
    }

    /// A number of things that follow, each at least a byte long, or the
    /// length of a line.
    mutating func readCount() throws -> Int {
        guard let count = Int(exactly: try readNumber()) else { throw Failure() }
        return count
    }

    mutating func readInteger() throws -> Int64 { Int64(bitPattern: try readNumber()) }

    mutating func readBool() throws -> Bool { try read(count: 1).first == 1 }

    mutating func readDouble() throws -> Double {
        let bits = try read(count: 8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        return Double(bitPattern: UInt64(littleEndian: bits))
    }

    mutating func readDate() throws -> Date { Date(timeIntervalSinceReferenceDate: try readDouble()) }

    mutating func readString() throws -> String {
        String(decoding: try read(count: try readCount()), as: UTF8.self)
    }

    mutating func readOptionalNumber() throws -> UInt64? { try readBool() ? try readNumber() : nil }

    mutating func readOptionalInteger() throws -> Int64? { try readBool() ? try readInteger() : nil }

    mutating func readOptionalDate() throws -> Date? { try readBool() ? try readDate() : nil }

    mutating func readOptionalString() throws -> String? { try readBool() ? try readString() : nil }

    mutating func readRecords(folder: String?) throws -> [ActivityRecord] {
        let names = try (0..<readBoundedCount()).map { _ in try readString() }
        let count = try readBoundedCount()
        var records: [ActivityRecord] = []
        records.reserveCapacity(count)
        for _ in 0..<count {
            let key = try readString()
            let timestamp = try readDate()
            let tokens = try readInteger()
            let model = try readCount()
            guard model <= names.count, let flags = try read(count: 1).first else { throw Failure() }
            var split: TokenBreakdown?
            if flags & 1 != 0 {
                split = TokenBreakdown(input: try readInteger(), output: try readInteger(), cacheWrite: try readInteger(),
                                       cacheRead: try readInteger(), cacheWriteOneHour: try readInteger())
            }
            guard flags & 2 == 0 || folder != nil else { throw Failure() }
            records.append(ActivityRecord(key: key, timestamp: timestamp, tokens: tokens,
                                          model: model == 0 ? nil : names[model - 1], breakdown: split,
                                          folder: flags & 2 == 0 ? nil : folder))
        }
        return records
    }

    /// Never more than the bytes left, so a damaged count can't reserve
    /// memory for billions of records.
    private mutating func readBoundedCount() throws -> Int {
        let count = try readCount()
        guard count <= bytes.count - position else { throw Failure() }
        return count
    }
}
