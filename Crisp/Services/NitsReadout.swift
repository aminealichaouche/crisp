import Foundation

/// "600 nits" for a display at a brightness, the way the panel's brightness bar shows it: the
/// built-in's live reading from CoreBrightness, an estimate from the rated peak elsewhere
/// (BrightnessNits). nil when Show Brightness in Nits is off or there is nothing to go on.
@MainActor
enum NitsReadout {
    static func text(for display: DisplayInfo, brightness: Double) -> String? {
        guard SettingsService.shared.showBrightnessNits else { return nil }
        let native = display.hasNativeBrightness
        let linear = native && BrightnessService.supportsLinearBrightness
            ? BrightnessService.shared.linearBrightness(for: display.displayID) : nil
        let software = !native && BrightnessService.shared.brightnessControlRow(for: display).shown == .software
        guard let nits = BrightnessNits.estimate(
            brightness: brightness,
            maxBrightness: display.maxBrightness,
            ratedNits: display.nominalMaxNits,
            nativeLinear: linear,
            nativePanel: native,
            softwareRoute: software,
            measuredNits: display.isBuiltin ? DisplayLuminanceService.builtinCurrentNits() : nil,
            boostFactor: BrightnessBoostService.shared.luminanceFactor(for: display, brightness: brightness),
            peakNits: display.isBuiltin ? BrightnessBoostService.shared.trustedBuiltinPeakNits() : nil
        ) else { return nil }
        return String(localized: "\(Int(nits.rounded())) nits")
    }
}
