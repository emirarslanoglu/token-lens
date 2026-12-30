import AppKit
import SwiftUI

/// Content that shows how long ago or until something is, redrawn at an
/// interval while its window is on screen.
///
/// SwiftUI keeps the window of a closed `MenuBarExtra`, and a `TimelineView`
/// in it goes on redrawing everything for nobody.
struct VisibleClock<Content: View>: View {
    var interval: TimeInterval
    @ViewBuilder var content: (Date) -> Content

    @State private var isOnScreen = false
    @State private var tick = Date.now

    var body: some View {
        // Something else may have changed since the last tick.
        content(max(tick, .now))
            .trackingWindowVisibility($isOnScreen)
            .task(id: isOnScreen) {
                while isOnScreen, !Task.isCancelled {
                    tick = .now
                    try? await Task.sleep(for: .seconds(interval), tolerance: .seconds(interval / 10))
                }
            }
    }
}

extension View {
    /// Keeps `isVisible` up to date with whether any of the hosting window
    /// is on screen. Closing a `MenuBarExtra` window doesn't end in
    /// `onDisappear`.
    func trackingWindowVisibility(_ isVisible: Binding<Bool>) -> some View {
        background(WindowVisibilityObserver(isVisible: isVisible))
    }
}

private struct WindowVisibilityObserver: NSViewRepresentable {
    @Binding var isVisible: Bool

    func makeNSView(context: Context) -> ObserverView { ObserverView() }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onChange = { if isVisible != $0 { isVisible = $0 } }
    }

    final class ObserverView: NSView {
        var onChange: (@MainActor (Bool) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionDidChange),
                                                   name: NSWindow.didChangeOcclusionStateNotification, object: window)
            // SwiftUI may be updating views right now, when state can't change.
            Task { [weak self] in self?.occlusionDidChange() }
        }

        @objc private func occlusionDidChange() {
            guard let window else { return }
            onChange?(window.occlusionState.contains(.visible))
        }
    }
}
