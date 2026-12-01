import SwiftUI

/// Displays the "Set as Main Display" control inside DisplayDetailView.
/// Shows a status row when this display is already main, or a tappable button otherwise.
struct MainDisplayView: View {
    @ObservedObject var display: DisplayInfo
    @EnvironmentObject var displayManager: DisplayManager
    @State private var errorMessage: String?
    @State private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // A toggle row like the others: blue when this display is the main one. It used to
            // read "Current Main Display" in a blue circle that looked switchable but did
            // nothing. Clicking another display's row makes that one main; the main display's
            // row has nothing to turn off (macOS always has a main display).
            PanelToggleRow(icon: "m.circle.fill", title: "Main Display",
                           detail: !display.isMain && mirroredSource != nil
                               ? Text("Ends mirroring first, so each screen gets its own desktop") : nil,
                           isOn: display.isMain, busy: busy) {
                guard !display.isMain else { return }
                setAsMain()
            }

            if let msg = errorMessage {
                Text(msg)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
            }
        }
    }

    /// The monitor this display mirrors. Mirrored screens share one desktop, so "main" moved
    /// nothing and the row did nothing; and swapping which screen leads the mirror would let this
    /// one's shape set the other's resolution. So making it main ends mirroring first.
    private var mirroredSource: CGDirectDisplayID? {
        MirrorService.shared.physicalMirrorSource(for: display.displayID)
    }

    private func setAsMain() {
        busy = true
        Task { @MainActor in
            var success = true
            if mirroredSource != nil {
                success = await MirrorService.shared.disableMirror(displayID: display.displayID)
                if success { success = await MirrorService.shared.waitUntilNotMirroring(display.displayID) }
            }
            if success {
                success = await ArrangementService.shared.setAsMainDisplay(
                    display.displayID,
                    among: displayManager.displays
                )
            }
            busy = false
            if !success {
                errorMessage = String(localized: "Failed to set main display")
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    errorMessage = nil
                }
            }
        }
    }
}
