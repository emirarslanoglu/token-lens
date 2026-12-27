import Foundation

/// Field mapping and request identities adapted from the MIT-licensed T3 Code
/// antigravityUsageReader.ts (v0.1.11). See Resources/T3-Code-LICENSE.txt.
enum AntigravityDecodeError: Error { case malformed }

/// Views into a single protobuf row. Skip fixed-width fields and avoid
/// decoding length-delimited conversation content as text.
private struct Message {
    var numbers: [Int: UInt64] = [:]
    var blocks: [Int: [Data]] = [:]

    init(_ data: Data?) throws {
        guard let data else { return }
        var cursor = data.startIndex
        func varint() throws -> UInt64 {
            var result: UInt64 = 0
            for shift in stride(from: 0, through: 63, by: 7) {
                guard cursor < data.endIndex else { throw AntigravityDecodeError.malformed }
                let byte = data[cursor]
                cursor += 1
                guard shift < 63 || byte <= 1 else { throw AntigravityDecodeError.malformed }
                result |= UInt64(byte & 127) << shift
                if byte < 128 { return result }
            }
            throw AntigravityDecodeError.malformed
        }
        while cursor < data.endIndex {
            let tag = try varint()
            let field = Int(tag >> 3)
            guard field > 0 else { throw AntigravityDecodeError.malformed }
            let wire = tag & 7
            switch wire {
            case 0:
                let value = try varint()
                if numbers[field] == nil { numbers[field] = value }
            case 1, 2, 5:
                let size = wire == 2 ? try varint() : (wire == 1 ? 8 : 4)
                guard size <= UInt64(data.endIndex - cursor) else { throw AntigravityDecodeError.malformed }
                let end = cursor + Int(size)
                if wire == 2 { blocks[field, default: []].append(data[cursor..<end]) }
                cursor = end
            default: throw AntigravityDecodeError.malformed
            }
        }
    }

    func child(_ key: Int) throws -> Message { try Message(blocks[key]?.first) }
    func string(_ key: Int) -> String? {
        guard let bytes = blocks[key]?.first, bytes.count <= 4096,
              let text = String(data: bytes, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
    func number(_ key: Int) -> Int64 { numbers[key].flatMap(Int64.init(exactly:)) ?? 0 }
    var date: Date? {
        guard number(1) > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(number(1)) + Double(number(2) / 1_000_000) / 1000)
    }
}

struct AntigravityUsageMetadata {
    struct Usage {
        var ids: [String]
        var modelID: Int64
        var tokens: TokenBreakdown
    }
    var date: Date?
    var model: String?
    var modelID: Int64
    var usages: [Usage]

    static func trajectoryDate(_ data: Data?) throws -> Date? { try Message(data).child(2).date }

    /// The first folder open in the conversation's workspace.
    static func workspace(_ data: Data?) -> String? {
        guard let text = try? Message(data).child(1).string(1), let url = URL(string: text), url.isFileURL else { return nil }
        return url.path(percentEncoded: false)
    }

    init(data: Data, step: Bool) throws {
        let root = try Message(data)
        let entry = step ? root : try root.child(1)
        let details = step ? try entry.child(24) : entry
        date = step ? try entry.child(8).date ?? entry.child(1).date : try entry.child(9).child(4).date
        let names = [details.string(step ? 12 : 19), details.string(step ? 8 : 21)].compactMap { $0 }.map(Self.normalized)
        model = names.first(where: Self.concrete) ?? names.first { !$0.hasPrefix("model_") && !$0.hasPrefix("model-") }
        var blobs = Array((entry.blocks[step ? 9 : 4] ?? []).prefix(1))
        let primaryID = try Message(blobs.first).number(1)
        modelID = details.number(step ? 1 : 3)
        if modelID == 0 { modelID = primaryID }
        for retry in entry.blocks[step ? 28 : 17] ?? [] {
            if let bytes = try Message(retry).blocks[2]?.first { blobs.append(bytes) }
        }
        usages = try blobs.compactMap { bytes in
            let usage = try Message(bytes)
            // Token fields are per-response counts. Reject implausibly large
            // malformed values before doing arithmetic on them.
            for field in [2,3,4,5,9,10] where (usage.numbers[field] ?? 0) > UInt64(UInt32.max) {
                throw AntigravityDecodeError.malformed
            }
            let split = TokenBreakdown(input: usage.number(2), output: max(usage.number(3), usage.number(9) + usage.number(10)),
                                       cacheWrite: usage.number(4), cacheRead: usage.number(5))
            guard !split.isEmpty else { return nil }
            let ids = [11,12,7].compactMap { key in usage.string(key).map { "\(key):\($0)" } }
            return Usage(ids: ids, modelID: usage.number(1), tokens: split)
        }
    }

    static func concrete(_ name: String) -> Bool {
        name.range(of: #"^(gemini-\d|claude-(sonnet|opus|haiku)-\d|gpt-)"#, options: .regularExpression) != nil
            && name.range(of: #"^gemini-3-flash-(agent(-[ab])?|[ab])$"#, options: .regularExpression) == nil
    }
    private static func normalized(_ name: String) -> String {
        let value = name.lowercased().replacingOccurrences(of: #"\s*\(([^)]*)\)\s*$"#, with: "-$1", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: "-", options: .regularExpression)
        guard value.hasPrefix("claude-") else { return value }
        return value.replacingOccurrences(of: #"^claude-(\d+(?:\.\d+)?)-(sonnet|opus|haiku)"#, with: "claude-$2-$1", options: .regularExpression)
            .replacingOccurrences(of: ".", with: "-")
    }
}

extension AntigravityUsageMetadata {
    static let knownModels: [Int64: String] = [
        246: "gemini-2.5-pro",
        312: "gemini-2.5-flash",
        313: "gemini-2.5-flash-thinking",
        329: "gemini-2.5-flash-thinking",
        330: "gemini-2.5-flash-lite",
        281: "claude-sonnet-4",
        282: "claude-sonnet-4",
        290: "claude-opus-4",
        291: "claude-opus-4",
        333: "claude-sonnet-4-5",
        334: "claude-sonnet-4-5",
        340: "claude-haiku-4-5",
        341: "claude-haiku-4-5",
        342: "gpt-oss-120b-medium",
        1026: "claude-opus-4-6",
        1035: "claude-sonnet-4-6",
        1016: "gemini-3.1-pro",
        1036: "gemini-3.1-pro",
        1037: "gemini-3.1-pro",
        1018: "gemini-3-flash-preview",
        1084: "gemini-3-flash-preview",
        1047: "gemini-3-flash-preview",
        1020: "gemini-3.5-flash-medium",
        1021: "gemini-3.1-flash-image",
        1050: "gemini-3.1-flash-lite",
        1071: "gemini-3.6-flash-high",
        1072: "gemini-3.6-flash-medium",
        1073: "gemini-3.6-flash-low",
        1132: "gemini-3.5-flash-high",
        1133: "gemini-3.5-flash-high",
        1187: "gemini-3.5-flash-extra-low",
        1196: "gemini-3.6-flash",
        1266: "gemini-3.6-flash",
        1298: "gemini-3.7-flash-high",
        1299: "gemini-3.7-flash-medium",
        1300: "gemini-3.7-flash-low",
        1301: "gemini-3.7-flash-tiered",
        1318: "gemini-3.8-flash-high",
        1319: "gemini-3.8-flash-medium",
        1320: "gemini-3.8-flash-low",
        1322: "gemini-3.8-flash-tiered",
        1402: "claude-opus-5-5",
        1417: "gemini-4-argon",
        1418: "gemini-4-argon",
        1532: "gemini-4-neon",
        1419: "gemini-4-argon",
    ]
}
