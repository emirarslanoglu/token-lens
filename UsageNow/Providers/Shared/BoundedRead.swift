import Foundation

extension FileHandle {
    /// Reads until the other side closes, but no longer than `timeout`.
    ///
    /// Stopping a process isn't enough to end a plain read: the pipe stays
    /// open for as long as anything the process started still holds it.
    func readToEnd(timeout: TimeInterval) -> (data: Data, isComplete: Bool) {
        let deadline = ContinuousClock.now + .seconds(timeout)
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let left = (deadline - .now) / .milliseconds(1)
            guard left > 0 else { return (data, false) }
            var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
            let ready = poll(&descriptor, 1, Int32(left.rounded(.up)))
            if ready == 0 || (ready < 0 && errno == EINTR) { continue }
            let count = ready < 0 ? -1 : Darwin.read(fileDescriptor, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { return (data, count == 0) }
            data.append(contentsOf: buffer[..<count])
        }
    }
}
