import Foundation

/// Runs an action on a fixed interval until rescheduled or stopped.
///
/// Intervals are minutes long on purpose — Token Lens never polls aggressively.
/// Opening the popover triggers its own refresh when data is old.
@MainActor
final class AutoRefreshScheduler {
    private let action: @MainActor () async -> Void
    private var task: Task<Void, Never>?

    init(action: @escaping @MainActor () async -> Void) {
        self.action = action
    }

    /// Replaces the current schedule. `nil` stops automatic refreshing.
    func schedule(every interval: Duration?) {
        task?.cancel()
        task = nil
        guard let interval else { return }

        // Nobody is waiting for a scheduled refresh. At this priority macOS
        // favors the efficiency cores and lets other work go first.
        task = Task(priority: .utility) { [action] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval, tolerance: interval / 10)
                guard !Task.isCancelled else { return }
                await action()
            }
        }
    }

    func stop() {
        schedule(every: nil)
    }
}
