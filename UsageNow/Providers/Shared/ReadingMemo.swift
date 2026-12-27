import Foundation
import Synchronization

/// Keeps the last result worked out from a set of session files.
///
/// `IncrementalFileCache` already avoids reading unchanged files, but adding
/// up and pricing a month of records takes seconds of CPU time on its own.
/// Most refreshes find the same files on the same day, and the result depends
/// on nothing else.
final class ReadingMemo<Value: Sendable>: Sendable {
    private struct Entry {
        var files: [SessionFile]
        var period: ActivityPeriod
        var value: Value
    }

    private let last = Mutex<Entry?>(nil)

    /// The stored result, if it was worked out from exactly these files.
    func value(files: [SessionFile], period: ActivityPeriod) -> Value? {
        last.withLock { entry in
            guard let entry, entry.period == period, entry.files == files else { return nil }
            return entry.value
        }
    }

    /// Store only complete readings: a file that couldn't be read is tried
    /// again on the next refresh.
    func store(_ value: Value, files: [SessionFile], period: ActivityPeriod) {
        last.withLock { $0 = Entry(files: files, period: period, value: value) }
    }
}
