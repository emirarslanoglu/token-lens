import CryptoKit
import Foundation

/// A session file with the attributes used to detect changes.
struct SessionFile: Sendable, Hashable {
    var url: URL
    var size: UInt64
    var modificationDate: Date
}

extension FileReading {
    /// Folds lines appended to `file` since the last read into the state.
    ///
    /// Unchanged files aren't touched. A file that shrank was replaced or
    /// rewritten, so it's parsed again from the start.
    ///
    /// - Parameter folder: The folder a state names. Pass it to have the
    ///   line it came from remembered.
    mutating func update(
        from file: SessionFile,
        initial: () -> State,
        folder: ((State) -> String?)? = nil,
        fold: (Data, inout State) -> Void
    ) throws {
        // Same-size rewrites, atomic replacements and truncate-then-grow
        // must not reuse offsets from a different session.
        let identity = (try? FileManager.default.attributesOfItem(atPath: file.url.path)[.systemFileNumber] as? NSNumber)?.uint64Value
        if !isContinued(by: file, identity: identity) { self = FileReading(identity: identity, state: initial()) }
        guard size != file.size || modificationDate != file.modificationDate else { return }
        var known = folder?(state)
        var line: Line?
        offset = try JSONLReader.forEachLocatedLine(in: file.url, from: offset) { bytes, start in
            fold(bytes, &state)
            if let folder, let named = folder(state), named != known {
                known = named
                line = Line(offset: start, length: bytes.count)
            }
        }
        folderLine = line ?? folderLine
        boundary = Self.boundary(in: file.url, at: offset)
        size = file.size
        modificationDate = file.modificationDate
    }

    /// Whether `file` is the one read before, at most with lines added.
    func isContinued(by file: SessionFile, identity: UInt64?) -> Bool {
        if self.identity != identity || file.size < size { return false }
        if file.size == size { return file.modificationDate == modificationDate }
        return boundary == Self.boundary(in: file.url, at: offset)
    }

    /// A small fingerprint of the last complete bytes. No session contents
    /// are retained, even when an incomplete line follows them.
    private static func boundary(in url: URL, at offset: UInt64) -> UInt64? {
        guard offset > 0, let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let count = min(offset, 256)
        do {
            try file.seek(toOffset: offset - count)
            guard let bytes = try file.read(upToCount: Int(count)) else { return nil }
            // Not `hashValue`, which differs from launch to launch.
            return SHA256.hash(data: bytes).prefix(8).reduce(0) { $0 << 8 | UInt64($1) }
        } catch { return nil }
    }
}

extension SessionIndex {
    /// What the index knows about `file`, with its folder read back from it.
    func load(_ file: URL, initial: () -> State, fold: (Data, inout State) -> Void) -> FileReading<State>? {
        load(file) { line in
            guard line.length > 0, line.length <= JSONLReader.defaultMaxLineBytes,
                  let handle = try? FileHandle(forReadingFrom: file) else { return nil }
            defer { try? handle.close() }
            guard (try? handle.seek(toOffset: line.offset)) != nil,
                  let bytes = try? handle.read(upToCount: line.length), bytes.count == line.length else { return nil }
            var state = initial()
            fold(bytes, &state)
            return codec.folder(state)
        }
    }
}

/// Remembers how far each file was read and the state derived from it, so
/// a refresh only parses lines appended since the previous one. With a
/// `SessionIndex`, that lasts beyond a launch.
///
/// Parsing happens on this actor, never on the main actor.
actor IncrementalFileCache<State: Sendable> {
    private var entries: [URL: FileReading<State>] = [:]
    /// How much of each file the index covers, for those it doesn't cover fully.
    private var unsaved: [URL: UInt64] = [:]

    /// Folds lines appended to `file` since the last read into its state.
    func state(
        for file: SessionFile,
        index: SessionIndex<State>? = nil,
        initial: @Sendable () -> State,
        prune: @Sendable (inout State) -> Void = { _ in },
        fold: @Sendable (Data, inout State) -> Void
    ) throws -> State {
        // Taken out while it changes, so appending a line doesn't first copy
        // everything known about the file. If reading fails the entry is gone
        // and the next refresh starts the file over.
        var current: FileReading<State>
        if let known = entries.removeValue(forKey: file.url) {
            current = known
        } else {
            let saved = index?.load(file.url, initial: initial, fold: fold)
            unsaved[file.url] = saved == nil ? 0 : nil
            current = saved ?? FileReading(state: initial())
        }
        let before = (offset: current.offset, size: current.size, date: current.modificationDate)
        try current.update(from: file, initial: initial, folder: index?.codec.folder, fold: fold)
        prune(&current.state)
        entries[file.url] = current
        if let index {
            if before.size != current.size || before.date != current.modificationDate {
                // Read from the start again: the index is of no use.
                let covered = current.offset < before.offset ? 0 : before.offset
                unsaved[file.url] = min(unsaved[file.url] ?? covered, covered)
            }
            save(file.url, to: index)
        }
        return current.state
    }

    /// Forgets files that are no longer relevant, such as yesterday's sessions.
    /// What the index doesn't have yet is written first: the file may be gone.
    func retain(only files: Set<URL>, savingTo index: SessionIndex<State>? = nil) {
        if let index {
            for file in unsaved.keys where !files.contains(file) {
                if let reading = entries[file] { index.save(reading, for: file) }
            }
        }
        entries = entries.filter { files.contains($0.key) }
        unsaved = unsaved.filter { files.contains($0.key) }
    }

    /// Writes readings of sessions that have been quiet since they were read.
    func saveQuiet(to index: SessionIndex<State>, now: Date = .now) {
        for file in unsaved.keys { save(file, to: index, now: now) }
    }

    private func save(_ file: URL, to index: SessionIndex<State>, now: Date = .now) {
        guard let covered = unsaved[file], let reading = entries[file],
              SessionIndex.isWorthSaving(reading, savedOffset: covered, now: now) else { return }
        index.save(reading, for: file)
        unsaved[file] = nil
    }
}

enum SessionFileFinder {
    /// `.jsonl` files under `roots` modified at or after `since`.
    ///
    /// Only reads directory metadata; file contents are left alone.
    ///
    /// - Parameter includingCompressed: Also finds `.jsonl.zst` files.
    static func jsonlFiles(in roots: [URL], modifiedSince since: Date, includingCompressed: Bool = false) -> [SessionFile] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        var files: [SessionFile] = []
        for root in roots {
            // The enumerator's objects are autoreleased. Folders can hold tens
            // of thousands of files, listed again on every refresh.
            autoreleasepool {
                guard let enumerator = FileManager.default.enumerator(
                    at: root,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles, .skipsPackageDescendants]
                ) else { return }
                for case let url as URL in enumerator
                where url.pathExtension == "jsonl" || (includingCompressed && url.lastPathComponent.hasSuffix(".jsonl.zst")) {
                    guard let values = try? url.resourceValues(forKeys: keys),
                          values.isRegularFile == true,
                          let modified = values.contentModificationDate,
                          modified >= since else { continue }
                    files.append(SessionFile(url: url, size: UInt64(values.fileSize ?? 0), modificationDate: modified))
                }
            }
        }
        return files
    }
}
