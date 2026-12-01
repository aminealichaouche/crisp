import SwiftUI

/// The always-visible resolution bar under a display's brightness bar (Settings > Show
/// Resolution Slider). Same stops and controller as the Resolution section's slider, so
/// the two move together; releasing switches to the chosen size.
struct ResolutionBarView: View {
    @ObservedObject var controller: DisplayModeController
    @ObservedObject private var settings = SettingsService.shared

    var body: some View {
        let modes = controller.sliderModes
        // Not on a screen mirroring a monitor: the monitor's own slider sets the shared picture,
        // and ResolutionService refuses this one's modes (they would land on the monitor).
        if settings.showResolutionSlider, modes.count >= 2,
           MirrorService.shared.physicalMirrorSource(for: controller.display.displayID) == nil {
            let label = controller.looksLikeLabel(modes)
            VStack(spacing: 2) {
                PanelSliderHeader(title: "Resolution", value: label)
                HStack(spacing: 8) {
                    PanelSliderGlyph(systemName: "arrow.up.backward.and.arrow.down.forward.square")
                    // Continuous and snapped in onChange, like the section's slider: a
                    // stepped Slider swaps the round knob for a bar.
                    Slider(
                        value: $controller.sliderIndex,
                        in: 0...Double(modes.count - 1),
                        onEditingChanged: { editing in
                            if !editing { controller.applySmooth(modes) }
                        }
                    )
                    .tint(Color.accentColor)
                    .panelSliderSize()
                    .disabled(controller.smoothBusy)
                    .accessibilityLabel("Resolution")
                    .accessibilityValue(label)
                    .onChange(of: controller.sliderIndex) { _, value in
                        let snapped = value.rounded()
                        if snapped != controller.sliderIndex { controller.sliderIndex = snapped }
                    }
                }
                .padding(.horizontal, 12)
            }
            .padding(.bottom, 4)
            .onAppear { controller.sliderIndex = controller.currentSmoothIndex(modes) }
            .onChange(of: controller.currentMode?.id) { _, _ in
                if !controller.smoothBusy { controller.sliderIndex = controller.currentSmoothIndex(modes) }
            }
        }
    }
}
