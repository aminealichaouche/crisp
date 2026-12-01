import SwiftUI

/// "Auto Brightness" section, follows builtin screen brightness and adjusts external display brightness automatically.
struct AutoBrightnessView: View {
    @StateObject private var service = AutoBrightnessService.shared
    @EnvironmentObject var displayManager: DisplayManager

    /// From the display list, not the service's own read: that read exists only once
    /// tracking runs, so a Mac with no built-in display showed the switch until it was
    /// turned on, then locked it on.
    private var builtinUnavailable: Bool {
        !displayManager.displays.contains(where: \.isBuiltin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Not "Auto Brightness": that read as macOS's own ambient-light setting
            // (Advanced Settings > Displays), which this is not.
            PanelToggleRow(icon: "sun.and.horizon.fill", title: "Sync External Brightness",
                           detail: Text(statusText), isOn: service.isEnabled,
                           disabled: builtinUnavailable && !service.isEnabled) {  // can always be turned off
                withAnimation(.panelResize) { service.isEnabled.toggle() }
            }

            // Relative vs absolute mapping. Revealed with the panel spring while
            // tracking is on, instead of popping in at full height.
            PanelToggleRow(icon: "arrow.left.and.right", title: "Keep Display Offsets",
                           detail: Text("External displays follow the built-in but keep the difference you set"),
                           isOn: service.relativeMode) {
                service.relativeMode.toggle()
            }
            .padding(.leading, 30)
            .curtainReveal(service.isEnabled && !builtinUnavailable)
        }
    }

    private var statusText: String {
        builtinUnavailable
            ? String(localized: "No built-in display detected")
            : String(localized: "External displays follow the built-in display's brightness")
    }
}
