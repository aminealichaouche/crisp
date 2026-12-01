import SwiftUI
import AppKit

/// Per-display "Extra Brightness" toggle: unlocks the brightness slider beyond
/// 100% by engaging the EDR upscaling overlay. Rendered only for displays that
/// can actually boost (built-in XDR panels, HDR-capable externals). For an
/// external in SDR mode, enabling also switches the monitor into HDR mode.
struct ExtraBrightnessView: View {
    @ObservedObject var display: DisplayInfo
    /// Plain form switch for Advanced Settings instead of the panel row.
    var inForm = false
    @State private var isOn: Bool = false
    /// Guards the onChange handler while we set isOn programmatically
    /// (initial sync, revert on failure), so those writes do not re-trigger
    /// the service.
    @State private var isProgrammaticChange = false

    var body: some View {
        if BrightnessBoostService.shared.isEligible(display) {
            SettingSwitchRow(inForm: inForm, icon: "sun.max.fill", color: .blue,
                             label: "Extra Brightness", detail: hdrNote, isOn: $isOn)
            .onChange(of: isOn) { _, newValue in
                guard !isProgrammaticChange else { return }
                Task { @MainActor in
                    let ok = await BrightnessBoostService.shared.setEnabled(newValue, for: display)
                    if !ok {
                        // Quiet revert, per the spec: no dialogs.
                        isProgrammaticChange = true
                        isOn = false
                        isProgrammaticChange = false
                    }
                }
            }
            .onAppear {
                isProgrammaticChange = true
                isOn = BrightnessBoostService.shared.isEnabled(for: display)
                isProgrammaticChange = false
            }
            // The service can silently disable boost (BrightnessBoostService.headroomLossPolls).
            // Re-read on every panel open so the toggle doesn't go stale.
            .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
                isProgrammaticChange = true
                isOn = BrightnessBoostService.shared.isEnabled(for: display)
                isProgrammaticChange = false
            }
            // Catches the same auto-disable while the panel stays open, once
            // maxBrightness collapses back to 100.
            .onChange(of: display.maxBrightness) { _, newValue in
                guard isOn, newValue <= 100.5, !BrightnessBoostService.shared.isEnabled(for: display) else { return }
                isProgrammaticChange = true
                isOn = false
                isProgrammaticChange = false
            }
        } else if let source = BrightnessBoostService.shared.mirrorPausingBoost(for: display) {
            // Greyed, showing the kept setting: it comes back as it was once mirroring stops.
            SettingSwitchRow(inForm: inForm, icon: "sun.max.fill", color: .blue, label: "Extra Brightness",
                             detail: Text("Paused while this screen mirrors \(MirrorService.shared.displayName(source)). Turn mirroring off to use it"),
                             isOn: .constant(BrightnessBoostService.shared.isEnabled(for: display)), disabled: true)
        }
    }

    /// For an external: Extra Brightness needs HDR mode, and switching HDR makes the monitor
    /// re-sync its signal, a second of black (the same as the HDR switch in System Settings).
    /// Said before it happens: on, when HDR is off; off, when Extra Brightness turned HDR on.
    private var hdrNote: Text? {
        guard !display.isBuiltin else { return nil }
        let boost = BrightnessBoostService.shared
        if !isOn, !boost.isHDREnabled(for: display) {
            return Text("Turns HDR on first, so the screen goes black for a moment")
        }
        if isOn, boost.switchedHDRForBoost(display) {
            return Text("Turning it off turns HDR off too, so the screen goes black for a moment")
        }
        return nil
    }
}
