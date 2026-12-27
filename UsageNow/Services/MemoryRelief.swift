import Darwin

/// Hands freed memory back to the system after a large read.
///
/// The allocator keeps freed read buffers for reuse, shown as well over
/// 100 MB more in Activity Monitor after reading a month of session files.
/// On a Mac with 8 GB, other apps need it more. Runs off the main actor.
enum MemoryRelief {
    static func returnFreedMemory() async { returnNow() }

    /// For a reader that isn't on the main actor and has more to read.
    static func returnNow() { malloc_zone_pressure_relief(nil, 0) }
}
