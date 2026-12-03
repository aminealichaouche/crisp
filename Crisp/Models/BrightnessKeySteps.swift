import Foundation

/// The stops the brightness and volume keys move between, and what the OSD
/// banner's tick dots mark: volume the sixteen macOS uses, brightness ten of
/// them up to 100% (brightnessStopValues), then Extra Brightness's.
///
/// Do not step by a fraction of the range from the current value: it must
/// land on a stop every time, or the dots stop meaning anything.
enum BrightnessKeySteps {
    static let stops = 16.0
    static let step = 100.0 / stops
    /// Quarter-stop grid macOS moves the built-in on when Option+Shift are held.
    static let fineStep = step / 4.0

    /// The next stop above or below `value`, 0...100 (continues past 100 for
    /// Extra Brightness; caller clamps). `fine` moves a quarter-stop, snapped
    /// to the nearest quarter so a rounded readback still advances.
    static func next(from value: Double, up: Bool, fine: Bool = false) -> Double {
        if fine {
            return ((value / fineStep).rounded() + (up ? 1 : -1)) * fineStep
        }
        let index = value / step
        // A value on a stop must move a whole step; a rounded readback near one must too.
        let epsilon = 0.001
        let target = up ? (index + epsilon).rounded(.down) + 1 : (index - epsilon).rounded(.up) - 1
        return target * step
    }

    /// The brightness keys' stops from 0 to 100%: macOS's own up to 25%, where the eye tells
    /// small steps apart and fine-tuning is worth a press, then every other one (12.5%). Ten
    /// presses instead of sixteen, which took too many. All on macOS's grid, so a level its own
    /// keys or Control Center left sits on a stop or halfway between two. Volume keeps sixteen.
    static let brightnessStopValues: [Double] = (0...4).map { Double($0) * step }
        + (3...8).map { Double($0) * step * 2 }

    /// The volume keys' dots, as fractions of the track: macOS's sixteen stops.
    static let volumeStopFractions = (0...Int(stops)).map { Double($0) / stops }

    /// The brightness keys' next stop at or below 100% (brightnessStopValues; past either end it
    /// goes one step on, and the caller clamps). A value on a stop, or a rounded readback a hair
    /// off one, moves a whole step. `fine` keeps macOS's quarter-stop grid.
    static func nextBrightness(from value: Double, up: Bool, fine: Bool = false) -> Double {
        if fine { return next(from: value, up: up, fine: true) }
        let here = step * 0.001
        if up { return brightnessStopValues.first { $0 > value + here } ?? value + step * 2 }
        return brightnessStopValues.last { $0 < value - here } ?? value - step
    }

    /// Presses across the boost range (100% to Extra Brightness's maximum).
    static let boostStops = 5.0

    /// Every stop the brightness keys land on from 0 to `maximum`, as fractions of `maximum`:
    /// brightnessStopValues up to 100%, then the boost range's (boostStopValues, `marks`
    /// included). The banner draws its dots here.
    static func stopFractions(maximum: Double, marks: [Double] = []) -> [Double] {
        let normal = brightnessStopValues
        guard maximum > 100 else { return normal.map { $0 / 100 } }
        let boost = boostStopValues(maximum: maximum, fine: false, marks: marks).dropFirst()
        return (normal + boost).map { $0 / maximum }
    }

    /// The boost range's stops, 100 first: five even steps to `maximum` (twenty with `fine`),
    /// plus each of `marks` inside the range (the built-in's 600 nits,
    /// BrightnessBoostService.builtinFullSDRMark). An even stop within a third of a step of a
    /// mark gives way to it, and a mark that close to 100% or `maximum` is left out, so no press
    /// moves only a sliver.
    static func boostStopValues(maximum: Double, fine: Bool, marks: [Double]) -> [Double] {
        let count = Int(fine ? boostStops * 4 : boostStops)
        let boostStep = (maximum - 100) / Double(count)
        let near = boostStep / 3
        let inside = marks.filter { $0 > 100 + near && $0 < maximum - near }
        let even = (0...count).compactMap { index -> Double? in
            let stop = index == count ? maximum : 100 + Double(index) * boostStep
            let end = index == 0 || index == count
            return end || !inside.contains { abs($0 - stop) < near } ? stop : nil
        }
        return (even + inside).sorted()
    }

    /// The brightness keys' next stop toward `maximum`. Above 100% (Extra Brightness) five
    /// presses cover the boost range (four times as many with `fine`), and `marks` add stops of
    /// their own (boostStopValues). A stop within 15% of a step of `value` counts as where it
    /// already is: a mark follows the room's light, so it can sit a little off the value it gave
    /// a moment ago. At or below 100 (or with no boost range) it is nextBrightness.
    static func next(from value: Double, up: Bool, fine: Bool = false, maximum: Double,
                     marks: [Double] = []) -> Double {
        let epsilon = 0.001
        guard maximum > 100, up ? value >= 100 - epsilon : value > 100 + epsilon else {
            return nextBrightness(from: value, up: up, fine: fine)
        }
        let stops = boostStopValues(maximum: maximum, fine: fine, marks: marks)
        let here = (maximum - 100) / (fine ? boostStops * 4 : boostStops) * 0.15
        if up { return stops.first { $0 > value + here } ?? maximum }
        return stops.last { $0 < value - here } ?? 100
    }
}
