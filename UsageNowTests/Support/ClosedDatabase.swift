import Foundation
import SQLite3
import Testing
@testable import UsageNow

/// Leaves a database the way a tool in WAL mode does when it quits: folded
/// into one file, without the two beside it.
func closeAsItsToolWould(_ handle: inout OpaquePointer?, at url: URL) throws {
    try #require(sqlite3_exec(handle, "PRAGMA journal_mode=WAL; PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil) == SQLITE_OK)
    try #require(sqlite3_close(handle) == SQLITE_OK)
    handle = nil
    // Apple's SQLite leaves these behind; the one a tool ships may not.
    for suffix in ["-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
    #expect(throws: ReadOnlyDatabase.Failure.query(SQLITE_CANTOPEN)) { _ = try ReadOnlyDatabase(url: url).hasTable("any") }
}
