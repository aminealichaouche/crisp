import XCTest

final class BrightnessNitsTests: XCTestCase {
    private func estimate(_ brightness: Double, max: Double = 100, rated: Double? = 500,
                          linear: Double? = nil, native: Bool = false, software: Bool = false,
                          measured: Double? = nil, boost: Double? = nil, peak: Double? = nil) -> Double? {
        BrightnessNits.estimate(brightness: brightness, maxBrightness: max, ratedNits: rated,
                                nativeLinear: linear, nativePanel: native, softwareRoute: software,
                                measuredNits: measured, boostFactor: boost, peakNits: peak)
    }

    func testMeasuredNitsWinEvenWithoutARating() {
        XCTAssertEqual(estimate(80, rated: nil, linear: 0.417, native: true, measured: 335)!, 335, accuracy: 0.01)
    }

    func testMeasuredNitsScaleIntoExtraBrightness() {
        XCTAssertEqual(estimate(200, max: 200, rated: nil, native: true, measured: 600)!, 1200, accuracy: 0.01)
    }

    func testBoostUsesTheAppliedFactorAndStopsAtThePeak() {
        // 600 nits at 4.0 live headroom asks for 2400; an XDR panel stops at 1600.
        XCTAssertEqual(estimate(200, max: 200, rated: nil, native: true, measured: 600, boost: 4.0, peak: 1600)!,
                       1600, accuracy: 0.01)
        XCTAssertEqual(estimate(150, max: 200, rated: nil, native: true, measured: 600, boost: 2.0, peak: 1600)!,
                       1200, accuracy: 0.01)
    }

    func testNoRatedPeakGivesNoEstimate() {
        XCTAssertNil(estimate(50, rated: nil))
        XCTAssertNil(estimate(50, rated: 0))
        XCTAssertNil(estimate(.nan))
    }

    func testNativePanelUsesTheLinearLevel() {
        XCTAssertEqual(estimate(69, rated: 500, linear: 0.37, native: true)!, 185, accuracy: 0.01)
    }

    func testNativePanelWithoutLinearFollowsAPerceptualCurve() {
        let value = estimate(50, rated: 500, native: true)!
        XCTAssertLessThan(value, 250, "a perceptual 50% is well under half the luminance")
        XCTAssertEqual(estimate(100, rated: 500, native: true)!, 500, accuracy: 0.01)
    }

    func testDDCIsLinearAboveTheGammaBlend() {
        XCTAssertEqual(estimate(60, rated: 400)!, 240, accuracy: 0.01)
        XCTAssertEqual(estimate(100, rated: 400)!, 400, accuracy: 0.01)
    }

    func testDDCBelowTheBlendDimsFaster() {
        // Below 15% gamma dimming multiplies the backlight: 10% -> 10% * 10/15.
        XCTAssertEqual(estimate(10, rated: 300)!, 300 * 0.1 * 10 / 15, accuracy: 0.01)
    }

    func testSoftwareRouteSquaresThePercent() {
        XCTAssertEqual(estimate(50, rated: 400, software: true)!, 100, accuracy: 0.01)
    }

    func testExtraBrightnessScalesUpToTheHeadroomCeiling() {
        XCTAssertEqual(estimate(200, max: 200, rated: 500, linear: 1, native: true)!, 1000, accuracy: 0.01)
        let mid = estimate(150, max: 200, rated: 500, linear: 1, native: true)!
        XCTAssertEqual(mid, 500 * 2.0.squareRoot(), accuracy: 0.01)
    }
}
