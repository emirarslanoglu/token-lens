import SwiftUI

/// What the updater is doing, and the one button that makes sense now. In
/// Settings, and in the menu bar window when there is something to install.
struct UpdateRow: View {
    let updates: UpdateController
    /// The menu bar window has no room for checking and logs.
    var compact = false

    var body: some View {
        HStack(spacing: 8) {
            Text(updates.status)
                .foregroundStyle(updates.available == nil ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
            if updates.phase.isBusy {
                ProgressView().controlSize(.small)
            } else {
                buttons
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if updates.phase == .installFailed, !compact {
            Button("Show Log") { NSWorkspace.shared.open(UpdateController.log) }
        }
        if let available = updates.available {
            Link("What’s New", destination: available.page)
            if !updates.needsXcode {
                Button("Update Now") { Task { await updates.install() } }
                    .disabled(!updates.canInstall)
            }
        }
        if !compact, updates.available == nil || updates.needsXcode {
            Button("Check Now") { Task { await updates.check() } }
                .disabled(!updates.canCheckForUpdates)
        }
    }
}

#if DEBUG
#Preview("Update available") {
    let updates = PreviewFixtures.updates(available: 42)
    VStack { UpdateRow(updates: updates); UpdateRow(updates: updates, compact: true) }
        .padding()
        .frame(width: MenuBarContentView.width)
}
#endif
