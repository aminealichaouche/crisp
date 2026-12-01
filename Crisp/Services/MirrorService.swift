import CoreGraphics
import Foundation

/// Provides hardware-level screen mirroring via CGDisplayConfiguration API.
final class MirrorService: @unchecked Sendable {
    static let shared = MirrorService()
    private init() {}

    // MARK: - Query

    /// Returns the source display that `displayID` is mirroring, or nil if not mirroring.
    func mirrorSource(for displayID: CGDirectDisplayID) -> CGDirectDisplayID? {
        let source = CGDisplayMirrorsDisplay(displayID)
        guard source != kCGNullDirectDisplay else { return nil }
        return source
    }

    /// Returns true when `displayID` is currently mirroring another display.
    func isMirroring(_ displayID: CGDirectDisplayID) -> Bool {
        mirrorSource(for: displayID) != nil
    }

    // MARK: - Enable

    /// Makes `target` mirror `source`, timeout-guarded via `CGHelpers.runWithTimeout` so
    /// `CGCompleteDisplayConfiguration` cannot block WindowServer IPC forever.
    @discardableResult
    func enableMirror(source: CGDirectDisplayID, target: CGDirectDisplayID) async -> Bool {
        // Mirroring a display onto itself is invalid and causes undefined CG behaviour.
        guard source != target else {
            return false
        }
        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success,
                  let cfg = config else { return false }
            CGConfigureDisplayMirrorOfDisplay(cfg, target, source)
            let result = CGCompleteDisplayConfiguration(cfg, .forSession)
            if result != .success {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            return true
        }
    }

    // MARK: - Query (source perspective)

    /// Returns true when `displayID` is acting as a mirror source, 
    /// i.e., at least one other online display is cloning it.
    func isMirrorSource(_ displayID: CGDirectDisplayID) -> Bool {
        mirrorTargets(of: displayID) != nil
    }

    /// Returns the first display that is mirroring `sourceID`, or nil if none.
    func mirrorTargets(of sourceID: CGDirectDisplayID) -> CGDirectDisplayID? {
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        guard count > 0 else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        return ids.first { $0 != sourceID && CGDisplayMirrorsDisplay($0) == sourceID }
    }

    // MARK: - Disable

    /// Stops `displayID` from mirroring. Same timeout-guarded transaction as enableMirror.
    @discardableResult
    func disableMirror(displayID: CGDirectDisplayID) async -> Bool {
        return await CGHelpers.runWithTimeout(seconds: 10, fallback: false) {
            var config: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&config) == .success,
                  let cfg = config else { return false }
            CGConfigureDisplayMirrorOfDisplay(cfg, displayID, kCGNullDirectDisplay)
            let result = CGCompleteDisplayConfiguration(cfg, .forSession)
            if result != .success {
                CGCancelDisplayConfiguration(cfg)
                return false
            }
            return true
        }
    }
}

@MainActor
extension MirrorService {
    /// The real display `displayID` mirrors: nil when it doesn't, or when the source is Crisp's own
    /// virtual display (MirroredModeService's larger sizes), where the built-in's controls still
    /// apply. A screen mirroring a monitor shows that monitor's picture in that monitor's shape, so
    /// its own mode says nothing about it, and changing that mode reshapes both screens (a 16:9
    /// monitor fell to 1280x960 at 24 Hz when the built-in's notch toggle switched modes under it).
    func physicalMirrorSource(for displayID: CGDirectDisplayID) -> CGDirectDisplayID? {
        guard let source = mirrorSource(for: displayID),
              !VirtualDisplayService.shared.isVirtualDisplay(source) else { return nil }
        return source
    }

    /// A display's name for the "mirrors …" notes under paused rows.
    func displayName(_ displayID: CGDirectDisplayID) -> String {
        DisplayManagerAccessor.shared.displays.first { $0.displayID == displayID }?.name
            ?? String(localized: "another display")
    }

    /// Waits (up to 3 s) for `displayID` to leave its mirror set, then a beat for the new
    /// arrangement's bounds to settle. False if it is still mirroring.
    func waitUntilNotMirroring(_ displayID: CGDirectDisplayID) async -> Bool {
        for _ in 0..<30 {
            if !isMirroring(displayID) {
                try? await Task.sleep(nanoseconds: 500_000_000)
                return true
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return !isMirroring(displayID)
    }
}
