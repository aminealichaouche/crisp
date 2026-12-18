import SwiftUI

/// Sun step icon flanking a brightness slider: brightens while pressed, steps
/// once on click, and keeps stepping while held (initial delay, then repeat),
/// like holding a hardware brightness key.
struct BrightnessStepButton: View {
    let systemName: String
    let action: () -> Void

    var body: some View {
        // A Button, not a raw DragGesture: the panel's ScrollView steals a
        // DragGesture, so onEnded never fires and "pressed" sticks on.
        // ButtonStyle.isPressed always resets on release instead.
        Button(action: {}) {
            Image(systemName: systemName)
                .font(.system(size: 15))
                // Widest glyph (speaker.wave.3.fill, 24pt), so stacked
                // brightness and volume tracks line up.
                .frame(width: 24)
        }
        .buttonStyle(HoldRepeatButtonStyle(action: action))
        .accessibilityHidden(true)
    }
}

/// Lights the glyph only while physically held, and repeats the step action
/// (initial delay, then steady repeat) for as long as it stays held.
private struct HoldRepeatButtonStyle: ButtonStyle {
    let action: () -> Void

    func makeBody(configuration: Configuration) -> some View {
        HoldRepeatLabel(configuration: configuration, action: action)
    }

    private struct HoldRepeatLabel: View {
        let configuration: ButtonStyleConfiguration
        let action: () -> Void
        @State private var repeatTask: Task<Void, Never>? = nil

        var body: some View {
            configuration.label
                .foregroundColor(configuration.isPressed ? .primary : .secondary)
                .contentShape(Rectangle())
                .onChange(of: configuration.isPressed) { _, pressed in
                    if pressed {
                        action()
                        repeatTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            while !Task.isCancelled {
                                action()
                                try? await Task.sleep(nanoseconds: 150_000_000)
                            }
                        }
                    } else {
                        repeatTask?.cancel()
                        repeatTask = nil
                    }
                }
        }
    }
}

struct BrightnessSliderView: View {
    @ObservedObject var display: DisplayInfo
    var compact: Bool = false  // Compact mode: hides the mode label row (used for top-level inline sliders)
    /// Advanced Settings: never the mode row, not even with the debug switch.
    var inForm = false
    @State private var localBrightness: Double = 50
    @State private var isDragging: Bool = false
    @State private var ddcStatus: Bool? = nil  // nil=unknown, true=DDC, false=Software
    // Track-click vs drag: defer the first value change of an editing session. A click
    // produces a single change (glide it on release); a drag produces a stream (write live).
    @State private var dragConfirmed: Bool = false
    @State private var deferredFirstChange: Bool = false
    // While a click's fade runs, hold the thumb at the target (see the
    // display.brightness onChange below) instead of snapping back through the fade.
    @State private var clickGliding: Bool = false
    /// Apple panels' linear level for the nits readout (refreshed on brightness changes).
    @State private var nativeLinear: Double?
    /// The built-in's live SDR nits from CoreBrightness, for the readout.
    @State private var builtinNits: Double?
    /// The panel is open: the built-in's readout re-reads while it is.
    @State private var panelShown = false
    /// The thumb sits in a detent (see detented(_:)), for the haptic on the way in.
    @State private var inDetent = false
    /// The built-in's 600 nits inside Extra Brightness (BrightnessBoostService.builtinFullSDRMark):
    /// a second notch and detent past 100%. Re-read with the readout.
    @State private var fullSDRMark: Double?
    @ObservedObject private var settings = SettingsService.shared

    /// Debug switch: `defaults write com.crisp.app crisp.showBrightnessControlMode -bool true`
    /// (relaunch) shows the DDC/software mode row on every slider, for support threads.
    /// Read once at launch; no Settings row on purpose.
    static let showControlMode = UserDefaults.standard.bool(forKey: "crisp.showBrightnessControlMode")

    var body: some View {
        VStack(spacing: 2) {
            if inForm {
                // Advanced Settings keeps the step buttons on both sides, no header.
                HStack(spacing: 8) {
                    BrightnessStepButton(systemName: "sun.min.fill") { step(-brightnessStep) }
                    slider
                    BrightnessStepButton(systemName: "sun.max.fill") { step(brightnessStep) }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
            } else {
                PanelSliderHeader(title: "Brightness", value: valueText) {
                    // Outside compact mode, or always with the debug switch.
                    if !compact || Self.showControlMode { controlModeTag }
                }
                HStack(spacing: 8) {
                    PanelSliderGlyph(systemName: "sun.max.fill")
                    slider
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 2)
            }
        }
        .task(id: display.displayID) {
            localBrightness = display.brightness
            updateDDCStatus()
        }
        // Apple panels: re-read the linear level the nits readout scales, now and once the
        // coalesced hardware write has landed. A newer change cancels the pending read.
        .task(id: localBrightness) {
            if inForm { refreshFullSDRMark() }
            guard display.hasNativeBrightness, !inForm else { return }
            refreshNativeLinear()
            try? await Task.sleep(nanoseconds: 250_000_000)
            if !Task.isCancelled { refreshNativeLinear() }
        }
        // The built-in's white also moves with the slider still: Auto-Brightness, and in sunlight
        // macOS's outdoor boost (DisplayLuminanceService.builtinCurrentNits), which ramps over
        // seconds. So re-read on every open and every two seconds while the panel shows; the view
        // mounts once, so the open and close notifications say when.
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in panelShown = true }
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidClose)) { _ in panelShown = false }
        .task(id: panelShown) {
            guard panelShown, display.isBuiltin, !inForm else { return }
            while !Task.isCancelled {
                if settings.showBrightnessNits { refreshNativeLinear() }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: BrightnessService.routeChanged)) { _ in
            updateDDCStatus()
        }
        // Extra Brightness switched on or off: the 600-nit mark comes or goes with its range.
        .onChange(of: display.maxBrightness) { _, _ in refreshFullSDRMark() }
        .onChange(of: display.brightness) { _, newValue in
            // Holds at the click target until the fade catches up (see click-glide above).
            if clickGliding {
                if abs(newValue - localBrightness) < 0.75 { clickGliding = false }
                return
            }
            // External change (preset fade, keys, another app): NSSlider doesn't
            // interpolate, so track every fade step with a low threshold.
            if !isDragging && abs(newValue - localBrightness) >= 0.1 {
                localBrightness = newValue
            }
        }
    }

    /// With Extra Brightness, 100% (the panel's full normal brightness, where the boost starts)
    /// and the built-in's 600-nit mark each hold the thumb for 2% of the track either side, so a
    /// drag lands on them easily. A haptic marks the way in on a Force Touch trackpad.
    private func detented(_ value: Double) -> Double {
        let maximum = display.maxBrightness
        guard maximum > 100 else { return value }
        let stop = notchValues.first { abs(value - $0) <= maximum * 0.02 }
        let held = stop != nil
        if held != inDetent {
            inDetent = held
            if held { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        }
        return stop ?? value
    }

    /// Where the track has a notch and a detent: 100%, and the built-in's 600 nits past it.
    private var notchValues: [Double] {
        [100] + (fullSDRMark.map { [$0] } ?? [])
    }

    private func refreshFullSDRMark() {
        guard display.isBuiltin else { return }
        fullSDRMark = BrightnessBoostService.shared.builtinFullSDRMark(for: display)
    }

    /// "185 nits · 69%", or the percentage alone when nits are off or the panel has no
    /// rated peak.
    private var valueText: String {
        let percent = "\(Int(localBrightness.rounded()))%"
        guard settings.showBrightnessNits,
              let nits = BrightnessNits.estimate(
                  brightness: localBrightness,
                  maxBrightness: display.maxBrightness,
                  ratedNits: display.nominalMaxNits,
                  nativeLinear: nativeLinear,
                  nativePanel: display.hasNativeBrightness,
                  softwareRoute: !display.hasNativeBrightness && ddcStatus == false,
                  measuredNits: display.isBuiltin ? builtinNits : nil,
                  boostFactor: BrightnessBoostService.shared.luminanceFactor(for: display, brightness: localBrightness),
                  peakNits: display.isBuiltin ? BrightnessBoostService.shared.trustedBuiltinPeakNits() : nil)
        else { return percent }
        return String(localized: "\(Int(nits.rounded())) nits") + " · " + percent
    }

    private func refreshNativeLinear() {
        if display.isBuiltin {
            builtinNits = DisplayLuminanceService.builtinCurrentNits()
            refreshFullSDRMark()
        }
        guard BrightnessService.supportsLinearBrightness else { return }
        nativeLinear = BrightnessService.shared.linearBrightness(for: display.displayID)
    }

    /// How brightness is set right now: System, DDC, or Software.
    @ViewBuilder
    private var controlModeTag: some View {
        Group {
            if display.hasNativeBrightness {
                Text("System").foregroundColor(.blue)
            } else if let status = ddcStatus {
                Text(status ? "DDC" : "Software").foregroundColor(status ? .green : .orange)
            }
        }
        .font(.caption2)
        .accessibilityLabel(
            display.hasNativeBrightness
                ? "Brightness control mode: System"
                : (ddcStatus == true
                    ? "Brightness control mode: DDC hardware"
                    : "Brightness control mode: Software emulation")
        )
    }

    /// Native macOS slider, exactly as in the system Display panel.
    private var slider: some View {
        Slider(value: $localBrightness, in: 0...max(100.0, display.maxBrightness)) { editing in
            if editing {
                isDragging = true
                dragConfirmed = false
                deferredFirstChange = false
            } else {
                isDragging = false
                // A click near the notch lands on it too.
                localBrightness = detented(localBrightness)
                if !dragConfirmed {
                    // A click glides to the target instead of jumping, like
                    // brightness keys and presets. Hold the thumb until it lands.
                    // Measured: see docs/ui-notes.md (BrightnessSliderView: click-glide fade)
                    clickGliding = true
                    BrightnessService.shared.setBrightnessSmooth(localBrightness, for: display, duration: 0.2)
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 600_000_000)  // fallback release
                        clickGliding = false
                        updateDDCStatus()
                    }
                } else {
                    Task { @MainActor in
                        // Flush the final value; the coalescing writer already tracked the drag.
                        await BrightnessService.shared.setBrightness(localBrightness, for: display)
                        updateDDCStatus()
                    }
                }
            }
        }
        .modifier(BoostTintModifier(progress: localBrightness > 100.5 ? 1 : 0))
        .animation(.easeInOut(duration: 0.3), value: localBrightness > 100.5)
        .overlay {
            if display.maxBrightness > 100 {
                GeometryReader { geo in
                    // Notch at 100%: track to its right is Extra Brightness. A second one at the
                    // built-in's 600 nits, when that falls past 100%.
                    // ponytail: inset is eyeballed for .small; retune if it
                    // drifts off the thumb center at 100.
                    let inset: CGFloat = 10
                    let usable = geo.size.width - inset * 2
                    ForEach(notchValues, id: \.self) { value in
                        RoundedRectangle(cornerRadius: 0.75)
                            .fill(Color.secondary.opacity(0.55))
                            .frame(width: 1.5, height: 8)
                            .position(x: inset + usable * value / display.maxBrightness, y: geo.size.height / 2)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        // Matches Control Center's own slider size per OS version.
        // Measured: see docs/ui-notes.md (BrightnessSliderView: control size by OS)
        .panelSliderSize()
        .accessibilityLabel("Display brightness")
        .accessibilityValue("\(Int(localBrightness))%")
        .onChange(of: localBrightness) { _, newValue in
            guard isDragging else { return }
            // Held at 100% for a stretch of the drag: snap, and let the snapped value through.
            let held = detented(newValue)
            if held != newValue {
                localBrightness = held
                return
            }
            if dragConfirmed {
                // Applies immediately; the service picks DDC or software and paces writes.
                display.brightness = newValue
                Task { @MainActor in
                    await BrightnessService.shared.setBrightness(newValue, for: display)
                }
            } else if !deferredFirstChange {
                // Defer the first change so a click can glide instead of jumping.
                deferredFirstChange = true
            } else {
                // Second change confirms a real drag: go live from here.
                dragConfirmed = true
                display.brightness = newValue
                Task { @MainActor in
                    await BrightnessService.shared.setBrightness(newValue, for: display)
                }
            }
        }
    }

    /// Animates the slider tint accent -> boost yellow past 100: .tint doesn't
    /// interpolate on its own, so progress is the animatable data.
    private struct BoostTintModifier: ViewModifier, Animatable {
        var progress: Double
        // ViewModifier's body puts the modifier on the main actor, while
        // Animatable's data is read off it, so this accessor says so itself.
        nonisolated var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }
        func body(content: Content) -> some View {
            content.tint(boostTint)
        }

        private var boostTint: Color {
            guard progress > 0 else { return .accentColor }
            let fraction = min(1.0, progress)
            if #available(macOS 15.0, *) {
                return Color.accentColor.mix(with: .yellow, by: fraction)
            }
            // macOS 14: Color.mix is 15+; AppKit's blend interpolates in a
            // slightly different space, indistinguishable across a tint ramp.
            return Color(nsColor: NSColor.controlAccentColor
                .blended(withFraction: fraction, of: .systemYellow) ?? .controlAccentColor)
        }
    }

    private func updateDDCStatus() {
        // Software by the user's choice or in HDR: writes still ack there, so the
        // latch alone would say "DDC" while brightness goes through gamma.
        if BrightnessService.shared.brightnessControlRow(for: display).shown == .software {
            ddcStatus = .some(false)
            return
        }
        ddcStatus = BrightnessService.shared.isDDCAvailable(for: display.displayID)
    }

    /// Brightness change per tap (and per hold-repeat) of the sun buttons.
    private var brightnessStep: Double { 10.0 }

    private func step(_ delta: Double) {
        let target = max(0, min(display.maxBrightness, display.brightness + delta))
        // The smooth fade updates display.brightness per frame; localBrightness
        // follows through the existing onChange sync.
        BrightnessService.shared.setBrightnessSmooth(target, for: display)
    }
}

/// The "Combined" title over the combined brightness and volume sliders, shown when either is.
struct CombinedHeaderBlock: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionDivider()
            // Matches DisplayRowView's bold title so this reads as another row.
            // 14pt inset matches the display titles; the sliders below use 12pt.
            Text("Combined")
                .fontWeight(.semibold)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.top, 6)
                .padding(.bottom, 2)
        }
    }
}

struct CombinedBrightnessView: View {
    let displays: [DisplayInfo]
    @ObservedObject private var settings = SettingsService.shared
    @State private var combinedBrightness: Double = 50
    @State private var isDragging: Bool = false
    @State private var dragConfirmed: Bool = false
    @State private var deferredFirstChange: Bool = false
    @State private var clickGliding: Bool = false
    @State private var routeChanges = 0

    /// Externals define the shared scale; unlike the built-in panel, their
    /// current DDC percentage is already the combined control's reference.
    private var referenceDisplays: [DisplayInfo] {
        let externals = displays.filter { !$0.isBuiltin }
        return externals.isEmpty ? displays : externals
    }

    /// nil makes every display take the same percentage (CombinedBrightnessMath's fallback).
    private var referenceMaxNits: Double? {
        guard settings.matchBrightnessByLuminance else { return nil }
        let values = referenceDisplays.compactMap(\.nominalMaxNits)
        guard !values.isEmpty else { return nil }
        return values.reduce(0, +) / Double(values.count)
    }

    private var averageBrightness: Double {
        guard !referenceDisplays.isEmpty else { return 50 }
        return referenceDisplays.map { combinedControlValue(for: $0) }
            .reduce(0, +) / Double(referenceDisplays.count)
    }

    /// The combined handle's position for one reference display. A display the
    /// Brightness Control row shows as Software reports luminance through the
    /// gamma square, every other route through its DDC-linear percent.
    private func combinedControlValue(for display: DisplayInfo) -> Double {
        if usesGammaCurve(display) {
            return CombinedBrightnessMath.forcedSoftwareControlValue(
                brightness: display.brightness,
                displayMaxNits: display.nominalMaxNits,
                referenceMaxNits: referenceMaxNits)
        }
        return CombinedBrightnessMath.controlValue(
            brightness: display.brightness,
            maxBrightness: display.maxBrightness,
            displayMaxNits: display.nominalMaxNits,
            referenceMaxNits: referenceMaxNits)
    }

    /// A display the Brightness Control row shows as Software, while the combined slider
    /// matches by luminance: with matching off every display takes the same percentage (#298).
    private func usesGammaCurve(_ display: DisplayInfo) -> Bool {
        settings.matchBrightnessByLuminance
            && BrightnessService.shared.brightnessControlRow(for: display).shown == .software
    }

    private func targetBrightness(_ combined: Double, for display: DisplayInfo) -> Double {
        guard !display.isBuiltin else {
            return CombinedBrightnessMath.targetBrightness(
                combined: combined,
                maxBrightness: display.maxBrightness,
                displayMaxNits: nil,
                referenceMaxNits: nil)
        }
        if usesGammaCurve(display) {
            return CombinedBrightnessMath.forcedSoftwareTargetBrightness(
                combined: combined,
                maxBrightness: display.maxBrightness,
                displayMaxNits: display.nominalMaxNits,
                referenceMaxNits: referenceMaxNits)
        }
        return CombinedBrightnessMath.targetBrightness(
            combined: combined,
            maxBrightness: display.maxBrightness,
            displayMaxNits: display.nominalMaxNits,
            referenceMaxNits: referenceMaxNits)
    }

    private func builtinLinearTarget(_ combined: Double, for display: DisplayInfo) -> Double? {
        guard display.isBuiltin,
              BrightnessService.supportsLinearBrightness,
              let referenceMaxNits,
              let builtinMaxNits = display.nominalMaxNits else { return nil }
        return CombinedBrightnessMath.builtinLinearTarget(
            combined: combined,
            referenceMaxNits: referenceMaxNits,
            builtinMaxNits: builtinMaxNits,
            adjustment: settings.combinedBuiltinBrightnessFactor)
    }

    private func setSmooth(_ combined: Double, for display: DisplayInfo) {
        if let linear = builtinLinearTarget(combined, for: display) {
            BrightnessService.shared.setBuiltinLinearBrightnessSmooth(linear, for: display)
        } else {
            BrightnessService.shared.setBrightnessSmooth(
                targetBrightness(combined, for: display), for: display)
        }
    }

    private func setImmediate(_ combined: Double, for display: DisplayInfo) async {
        if let linear = builtinLinearTarget(combined, for: display) {
            await BrightnessService.shared.setBuiltinLinearBrightness(linear, for: display)
        } else {
            let target = targetBrightness(combined, for: display)
            display.brightness = target
            await BrightnessService.shared.setBrightness(target, for: display)
        }
    }

    var body: some View {
        // Read so a route change that publishes nothing on the display redraws the handle.
        _ = routeChanges
        return VStack(alignment: .leading, spacing: 2) {
            PanelSliderHeader(title: "Brightness", value: combinedValueText)
            HStack(spacing: 8) {
                PanelSliderGlyph(systemName: "sun.max.fill")

                Slider(value: $combinedBrightness, in: 0...100) { editing in
                    if editing {
                        isDragging = true
                        dragConfirmed = false
                        deferredFirstChange = false
                    } else {
                        isDragging = false
                        if !dragConfirmed {
                            // Same click-glide as the per-display slider (see above);
                            // hold the handle until the probe-driven fades land.
                            clickGliding = true
                            for display in displays {
                                setSmooth(combinedBrightness, for: display)
                            }
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 600_000_000)  // fallback release
                                clickGliding = false
                            }
                        } else {
                            // Drag ended, flush final value to all displays.
                            Task { @MainActor in
                                for display in displays {
                                    await setImmediate(combinedBrightness, for: display)
                                }
                            }
                        }
                    }
                }
                .tint(Color.accentColor)
                .panelSliderSize()
                .accessibilityLabel("Combined brightness")
                .accessibilityValue("\(Int(combinedBrightness))%")
                .onChange(of: combinedBrightness) { _, newValue in
                    guard isDragging else { return }
                    if !dragConfirmed {
                        // Defer the first change, as in BrightnessSliderView.
                        if !deferredFirstChange { deferredFirstChange = true; return }
                        dragConfirmed = true
                    }
                    Task { @MainActor in
                        for display in displays {
                            await setImmediate(newValue, for: display)
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.bottom, 4)
        .background {
            // Mirrors the displays' real brightness so the combined handle glides in
            // sync; skipped while dragging (the drag itself drives the displays).
            ForEach(displays) { display in
                BrightnessProbe(display: display) {
                    // Same click-glide hold as the per-display slider.
                    if clickGliding {
                        if abs(averageBrightness - combinedBrightness) < 0.75 { clickGliding = false }
                        return
                    }
                    if !isDragging { combinedBrightness = averageBrightness }
                }
            }
        }
        .onChange(of: settings.matchBrightnessByLuminance) { _, _ in
            // The handle moves to the new scale; the displays change on the next slider move.
            if !isDragging { combinedBrightness = averageBrightness }
        }
        .onChange(of: settings.combinedBuiltinBrightnessFactor) { _, _ in
            // Visible immediately: keep the external reference fixed, re-aim the built-in.
            guard !isDragging else { return }
            combinedBrightness = averageBrightness
            for display in displays where display.isBuiltin {
                setSmooth(combinedBrightness, for: display)
            }
        }
        .onAppear {
            combinedBrightness = averageBrightness
        }
        .onReceive(NotificationCenter.default.publisher(for: BrightnessService.routeChanged)) { _ in
            // A fallback latch, HDR, and a click in the Brightness Control row
            // change which curve the readback uses without moving any display's
            // brightness, so the probe-driven sync keeps the old handle position.
            routeChanges += 1
            guard !isDragging else { return }
            combinedBrightness = averageBrightness
        }
    }

    /// The shared scale is nits while matching by luminance, so the handle's nits are exact
    /// there; without a rated peak it is a plain percentage.
    private var combinedValueText: String {
        let percent = "\(Int(combinedBrightness.rounded()))%"
        guard settings.showBrightnessNits, let referenceMaxNits else { return percent }
        let nits = CombinedBrightnessMath.targetNits(combined: combinedBrightness, referenceMaxNits: referenceMaxNits)
        return String(localized: "\(Int(nits.rounded())) nits") + " · " + percent
    }
}

/// Invisible observer of one display's brightness. Lets an aggregate control (the
/// combined slider) react to the displays' real per-frame fade without owning a
/// separate animation. Zero-sized, so it adds nothing to layout.
private struct BrightnessProbe: View {
    @ObservedObject var display: DisplayInfo
    let onChange: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: display.brightness) { _, _ in onChange() }
    }
}
