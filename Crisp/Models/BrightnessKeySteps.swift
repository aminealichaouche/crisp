import Foundation

/// The stops the brightness and volume keys move between: the same sixteen
/// macOS uses, and what the OSD banner's tick dots mark.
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

    /// Presses across the boost range (100% to Extra Brightness's maximum).
    static let boostStops = 5.0

    /// Every stop the keys land on from 0 to `maximum`, as fractions of `maximum`: sixteen up to
    /// 100%, then the five of the boost range. The banner draws its dots here.
    static func stopFractions(maximum: Double) -> [Double] {
        guard maximum > 100 else { return (0...Int(stops)).map { Double($0) / stops } }
        let normal = (0...Int(stops)).map { Double($0) * step }
        let boost = (1...Int(boostStops)).map { 100 + Double($0) * (maximum - 100) / boostStops }
        return (normal + boost).map { $0 / maximum }
    }

    /// Steps above 100%, toward `maximum` (Extra Brightness): five presses cover the boost
    /// range (four times as many with `fine`), against sixteen for 0...100, so it is quick to cross.
    /// At or below 100 (or with no boost range) it is the plain next(from:up:fine:).
    static func next(from value: Double, up: Bool, fine: Bool = false, maximum: Double) -> Double {
        let epsilon = 0.001
        guard maximum > 100, up ? value >= 100 - epsilon : value > 100 + epsilon else {
            return next(from: value, up: up, fine: fine)
        }
        let boostStep = (maximum - 100) / (fine ? boostStops * 4 : boostStops)
        let index = (value - 100) / boostStep
        let target = up ? (index + epsilon).rounded(.down) + 1 : (index - epsilon).rounded(.up) - 1
        return 100 + target * boostStep
    }
}
