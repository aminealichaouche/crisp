import Foundation

/// Luminance for the brightness bar's "185 nits" readout. The built-in passes a live
/// reading (`measuredNits`, from CoreBrightness). Other displays get an estimate: their
/// rated peak (DisplayInfo.nominalMaxNits) scaled by the curves the combined brightness
/// control uses, so only as accurate as that rating; HDR monitors report their HDR peak,
/// so their SDR figure reads high. Above 100 (Extra Brightness) it multiplies by the boost
/// Crisp applies, capped at the panel's peak: what is asked of the panel. A panel may hold a
/// whole bright screen below its peak (XDR MacBook Pros: 1000 sustained, 1600 peak).
enum BrightnessNits {
    /// - Parameters:
    ///   - brightness: the slider value, 0...maxBrightness (above 100 is Extra Brightness).
    ///   - measuredNits: a live reading of SDR white; wins over everything below.
    ///   - boostFactor: Extra Brightness's luminance multiplier at `brightness`
    ///     (BrightnessBoostService.luminanceFactor); nil falls back to maxBrightness / 100.
    ///   - peakNits: the panel's peak; the result never goes past it.
    ///   - ratedNits: the panel's rated SDR peak; nil gives nil.
    ///   - nativeLinear: an Apple panel's linear level (0...1) read from DisplayServices.
    ///     Apple panels use a perceptual slider, so this beats any curve guessed here.
    ///   - nativePanel: brightness goes through DisplayServices (built-in, Apple displays).
    ///   - softwareRoute: an external dimmed through the gamma table rather than DDC.
    static func estimate(
        brightness: Double,
        maxBrightness: Double,
        ratedNits: Double?,
        nativeLinear: Double?,
        nativePanel: Bool,
        softwareRoute: Bool,
        measuredNits: Double? = nil,
        boostFactor: Double? = nil,
        peakNits: Double? = nil
    ) -> Double? {
        guard brightness.isFinite else { return nil }
        var nits: Double
        if let measuredNits, measuredNits.isFinite, measuredNits >= 0 {
            nits = measuredNits
        } else {
            guard let estimate = sdrEstimate(brightness: brightness, ratedNits: ratedNits, nativeLinear: nativeLinear,
                                             nativePanel: nativePanel, softwareRoute: softwareRoute)
            else { return nil }
            nits = estimate
        }
        if brightness > 100, maxBrightness.isFinite, maxBrightness > 100 {
            if let boostFactor, boostFactor.isFinite, boostFactor > 0 {
                nits *= boostFactor
            } else {
                // Exponential onto the headroom (BrightnessBoostMath), taken as maxBrightness / 100.
                let t = min(1.0, (brightness - 100) / (maxBrightness - 100))
                nits *= pow(maxBrightness / 100.0, t)
            }
        }
        if let peakNits, peakNits.isFinite, peakNits > 0 { nits = min(nits, peakNits) }
        return nits
    }

    private static func sdrEstimate(
        brightness: Double, ratedNits: Double?, nativeLinear: Double?, nativePanel: Bool, softwareRoute: Bool
    ) -> Double? {
        guard let ratedNits, ratedNits.isFinite, ratedNits > 0 else { return nil }
        let sdr = min(100.0, max(0.0, brightness))
        let fraction: Double
        if nativePanel {
            // Without the linear read, a 2.2 power is close to Apple's perceptual curve.
            fraction = nativeLinear.map { min(1.0, max(0.0, $0)) } ?? pow(sdr / 100.0, 2.2)
        } else if softwareRoute {
            fraction = CombinedBrightnessMath.forcedSoftwareControlValue(
                brightness: sdr, displayMaxNits: ratedNits, referenceMaxNits: ratedNits) / 100.0
        } else {
            fraction = CombinedBrightnessMath.controlValue(
                brightness: sdr, maxBrightness: 100, displayMaxNits: ratedNits,
                referenceMaxNits: ratedNits) / 100.0
        }
        return fraction * ratedNits
    }
}
