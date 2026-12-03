import XCTest

/// Headless tests for the brightness/volume key stops. `BrightnessKeySteps` compiles
/// directly into this test target, so no `@testable import Crisp` is needed.
final class BrightnessKeyStepsTests: XCTestCase {

    /// A value already on a stop moves a whole step, not a hair.
    func testOnAStopMovesOneWholeStep() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 50, up: true), 56.25, accuracy: 0.0001)
        XCTAssertEqual(BrightnessKeySteps.next(from: 50, up: false), 43.75, accuracy: 0.0001)
    }

    /// A value off the grid lands on the next stop, not carrying its offset along.
    func testOffTheGridSnapsToTheNextStop() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 79, up: true), 81.25, accuracy: 0.0001)
        XCTAssertEqual(BrightnessKeySteps.next(from: 79, up: false), 75, accuracy: 0.0001)
    }

    /// A readback a hair off a stop (DDC and gamma both round) still moves a whole step.
    func testNearlyOnAStopStillMovesAWholeStep() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 56.2499, up: true), 62.5, accuracy: 0.0001)
        XCTAssertEqual(BrightnessKeySteps.next(from: 56.2501, up: false), 50, accuracy: 0.0001)
    }

    /// The grid carries on past 100 for Extra Brightness; the caller clamps.
    func testGridContinuesAboveOneHundred() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: true), 106.25, accuracy: 0.0001)
    }

    /// Below zero is the caller's to clamp too, so the step keeps counting down.
    func testBelowZeroIsLeftToTheCaller() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 0, up: false), -6.25, accuracy: 0.0001)
    }

    /// Option+Shift moves a quarter of a stop, the grid macOS gives the built-in.
    func testFinePressMovesAQuarterOfAStop() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 50, up: true, fine: true), 51.5625, accuracy: 0.0001)
        XCTAssertEqual(BrightnessKeySteps.next(from: 50, up: false, fine: true), 48.4375, accuracy: 0.0001)
    }

    /// Four fine presses land on the next whole stop, so the two grids stay in step.
    func testFourFinePressesReachTheNextStop() {
        for up in [true, false] {
            var target = 50.0
            for _ in 0..<4 { target = BrightnessKeySteps.next(from: target, up: up, fine: true) }
            XCTAssertEqual(target, up ? 56.25 : 43.75, accuracy: 0.0001)
        }
    }

    /// A fine press counts from the nearest quarter, so a rounded readback still advances.
    func testRoundedReadbackStillAdvancesAFineStep() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 52, up: true, fine: true), 53.125, accuracy: 0.0001)
        XCTAssertEqual(BrightnessKeySteps.next(from: 52, up: false, fine: true), 50, accuracy: 0.0001)
    }

    /// Held across the whole range against rounded readbacks, every press still moves.
    func testFineStepsCrossTheRangeWithRoundedReadbacks() {
        for up in [true, false] {
            var readback = up ? 0.0 : 100.0
            for _ in 0..<64 {
                let next = BrightnessKeySteps.next(from: readback, up: up, fine: true).rounded()
                if up {
                    XCTAssertGreaterThan(next, readback)
                } else {
                    XCTAssertLessThan(next, readback)
                }
                readback = next
            }
            XCTAssertEqual(readback, up ? 100 : 0)
        }
    }

    func testBoostRangeTakesFivePresses() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: true, maximum: 200), 120, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 180, up: true, maximum: 200), 200, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 200, up: false, maximum: 200), 180, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 120, up: false, maximum: 200), 100, accuracy: 1e-9)
        // Off a stop (a slider drag left it at 112), down lands on 100, up on 120.
        XCTAssertEqual(BrightnessKeySteps.next(from: 112, up: false, maximum: 200), 100, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 112, up: true, maximum: 200), 120, accuracy: 1e-9)
    }

    func testBelowOneHundredKeepsSixteenStops() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 93.75, up: true, maximum: 200), 100, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: false, maximum: 200), 87.5, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: true, maximum: 100), 112.5, accuracy: 1e-9)
    }

    func testFineBoostStepsAreAQuarterOfAPress() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: true, fine: true, maximum: 200), 105, accuracy: 1e-9)
    }

    func testStopFractionsMatchTheKeys() {
        XCTAssertEqual(BrightnessKeySteps.stopFractions(maximum: 100).count, 11)
        XCTAssertEqual(BrightnessKeySteps.volumeStopFractions.count, 17)
        let boosted = BrightnessKeySteps.stopFractions(maximum: 200)
        XCTAssertEqual(boosted.count, 16)
        XCTAssertEqual(boosted[10], 0.5, accuracy: 1e-9)  // 100% sits halfway along a 0-200 track
        XCTAssertEqual(boosted[11], 0.6, accuracy: 1e-9)  // first boost press, 120%
        XCTAssertEqual(boosted.last!, 1, accuracy: 1e-9)
    }

    // The built-in's 600-nit mark: a stop of its own between the even boost stops.
    func testMarkIsAStopBothWays() {
        let marks = [129.25]
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: true, maximum: 200, marks: marks), 120, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 120, up: true, maximum: 200, marks: marks), 129.25, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 129.25, up: true, maximum: 200, marks: marks), 140, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 140, up: false, maximum: 200, marks: marks), 129.25, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 129.25, up: false, maximum: 200, marks: marks), 120, accuracy: 1e-9)
    }

    func testEvenStopNearAMarkGivesWay() {
        // 122 is within a third of a step (6.67) of 120, so 120 goes.
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: true, maximum: 200, marks: [122]), 122, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 122, up: true, maximum: 200, marks: [122]), 140, accuracy: 1e-9)
    }

    func testMarkHuggingTheEndsIsLeftOut() {
        XCTAssertEqual(BrightnessKeySteps.next(from: 100, up: true, maximum: 200, marks: [103]), 120, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 180, up: true, maximum: 200, marks: [198]), 200, accuracy: 1e-9)
    }

    func testMarkThatDriftedDoesNotMoveASliver() {
        // Landed on the mark at 129.25; the room brightened and it now sits at 128.1.
        XCTAssertEqual(BrightnessKeySteps.next(from: 129.25, up: false, maximum: 200, marks: [128.1]), 120, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 129.25, up: true, maximum: 200, marks: [128.1]), 140, accuracy: 1e-9)
    }

    func testFineStepsKeepTheMark() {
        // Fine boost steps are 5; 130 is within a third of one (1.67) of the mark, so it goes.
        XCTAssertEqual(BrightnessKeySteps.next(from: 125, up: true, fine: true, maximum: 200, marks: [129.25]), 129.25, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.next(from: 129.25, up: true, fine: true, maximum: 200, marks: [129.25]), 135, accuracy: 1e-9)
    }

    func testStopFractionsCarryTheMark() {
        let fractions = BrightnessKeySteps.stopFractions(maximum: 200, marks: [129.25])
        XCTAssertEqual(fractions.count, 17)
        XCTAssertEqual(fractions[12], 129.25 / 200, accuracy: 1e-9)
    }

    // Brightness below 100%: macOS's stops up to 25%, every other one above, ten presses.
    func testBrightnessStepsAreFineLowCoarseHigh() {
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 0, up: true), 6.25, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 18.75, up: true), 25, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 25, up: true), 37.5, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 37.5, up: false), 25, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 25, up: false), 18.75, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 50, up: true), 62.5, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 50, up: false), 37.5, accuracy: 1e-9)
        // A level macOS left between two (Control Center, its own keys) moves to the next.
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 43.75, up: true), 50, accuracy: 1e-9)
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 43.75, up: false), 37.5, accuracy: 1e-9)
        // A rounded readback a hair under a stop still moves a whole step.
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 24.9999, up: true), 37.5, accuracy: 1e-9)
        var level = 0.0
        var presses = 0
        while level < 100 { level = BrightnessKeySteps.next(from: level, up: true, maximum: 200); presses += 1 }
        XCTAssertEqual(presses, 10)
        // Fine keeps macOS's quarter-stop grid.
        XCTAssertEqual(BrightnessKeySteps.nextBrightness(from: 50, up: true, fine: true), 51.5625, accuracy: 1e-9)
        // Volume keeps sixteen.
        XCTAssertEqual(BrightnessKeySteps.next(from: 50, up: true), 56.25, accuracy: 1e-9)
    }
}
