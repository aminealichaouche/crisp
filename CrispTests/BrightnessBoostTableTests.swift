import XCTest

final class BrightnessBoostTableTests: XCTestCase {
    func testTableScaleIsTheEncodedRootOfTheLuminanceFactor() {
        // 4x the light (two stops) is a 4^(1/2.2) ≈ 1.877 table scale.
        XCTAssertEqual(BrightnessBoostMath.encodedTableScale(forLuminance: 4), pow(4, 1 / 2.2), accuracy: 1e-9)
        XCTAssertEqual(BrightnessBoostMath.encodedTableScale(forLuminance: 4), 1.877, accuracy: 0.001)
    }

    func testTableScaleNeverDims() {
        XCTAssertEqual(BrightnessBoostMath.encodedTableScale(forLuminance: 1), 1)
        XCTAssertEqual(BrightnessBoostMath.encodedTableScale(forLuminance: 0.5), 1)
    }

    /// No headroom, no light: the pending nudge must reach neither the overlay method's picture
    /// nor the nits readout. Values from a 14" M6 at 120% of 200%.
    func testNothingIsDeliveredWithoutHeadroom() {
        func delivered(_ headroom: Double) -> Double {
            let factor = BrightnessBoostMath.overlayFactor(
                brightness: 120, sliderMax: 200, currentEDR: headroom, potentialHeadroom: 16)
            return BrightnessBoostMath.deliveredFactor(factor, currentEDR: headroom)
        }
        XCTAssertEqual(delivered(1.0), 1)
        XCTAssertEqual(delivered(1.05), 1)
        XCTAssertEqual(delivered(1.06), 1.012, accuracy: 0.001)
        XCTAssertEqual(delivered(2.67), 1.217, accuracy: 0.001)
    }

    /// Without Automatically adjust brightness the table adds no light, so the overlay takes over;
    /// an unreadable setting keeps the user's choice.
    func testColorTableOnlyWhileAutoBrightnessIsOn() {
        XCTAssertTrue(BrightnessBoostMath.builtinUsesColorTable(preferred: true, autoBrightness: true))
        XCTAssertTrue(BrightnessBoostMath.builtinUsesColorTable(preferred: true, autoBrightness: nil))
        XCTAssertFalse(BrightnessBoostMath.builtinUsesColorTable(preferred: true, autoBrightness: false))
        XCTAssertFalse(BrightnessBoostMath.builtinUsesColorTable(preferred: false, autoBrightness: true))
    }
}
