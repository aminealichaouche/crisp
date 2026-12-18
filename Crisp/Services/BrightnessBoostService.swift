// Crisp/Services/BrightnessBoostService.swift
import AppKit
import os
import CoreGraphics

/// Policy brain for the Extra Brightness (EDR upscaling) feature. Decides which
/// displays can boost, maps brightness above 100% to an overlay factor (via
/// BrightnessBoostMath + EDROverlayManager), switches external monitors into
/// HDR mode when boost needs it, and persists the per-display toggle by
/// displayUUID. Also exposes the explicit per-display HDR toggle (private
/// MonitorPanel.framework, same dlopen + KVC pattern as DisplayPresetService).
@MainActor
final class BrightnessBoostService {
    static let shared = BrightnessBoostService()

    private var manager: NSObject? { MonitorPanelManager.shared }

    /// Animates DisplayInfo.maxBrightness for the slider range glide, and
    /// doubles as the disable-collapse animator's home (collapseAndDisable),
    /// so a rapid re-enable cancels whichever of the two is running.
    private var maxAnimators: [CGDirectDisplayID: BrightnessAnimator] = [:]

    private func animateMaxBrightness(to target: Double, for display: DisplayInfo) {
        let animator = maxAnimators[display.displayID] ?? BrightnessAnimator()
        maxAnimators[display.displayID] = animator
        animator.animate(
            from: display.maxBrightness, to: target,
            steps: max(8, Int(0.2 / 0.008)), duration: 0.2
        ) { [weak display] value, _ in
            display?.maxBrightness = value
        }
    }

    /// Displays currently running the disable-collapse animation (see
    /// collapseAndDisable below). syncOverlay returns early for these so the
    /// headroom poll and other callers cannot fight the collapse mid-flight.
    private var collapsingDisplays: Set<CGDirectDisplayID> = []

    /// Re-clamps the overlay factor while boost is engaged: deliverable
    /// headroom drifts with panel brightness and thermals with no reliable
    /// notification. Ends itself once nothing is boosted. See
    /// docs/brightness-notes.md (Extra Brightness (EDR boost)).
    private var headroomPollTask: Task<Void, Never>?

    /// Pending post-reconfiguration reconcile. One at a time: a connect or
    /// disconnect storm posts didChangeScreenParametersNotification many
    /// times, and each reapplyAll is a full DDC/gamma/overlay pass.
    private var reapplyAfterReconfigTask: Task<Void, Never>?

    /// Debounces auto-disable when an enabled external's headroom drops to
    /// nothing: fires only after the loss persists 1.5s (wall clock) to ride
    /// out transient dips during mode-change storms. See
    /// docs/brightness-notes.md (Extra Brightness (EDR boost)).
    private var headroomLossSince: [CGDirectDisplayID: Date] = [:]

    /// While set and in the future, the poll runs at 16ms instead of 500ms,
    /// to track the EDR ramp right after a display enters the boost region.
    /// See docs/brightness-notes.md (Extra Brightness (EDR boost)).
    private var fastPollUntil: Date?
    /// Displays whose overlay factor is currently above identity; used to
    /// detect the first entry into the boost region (arms fastPollUntil).
    private var activeBoostDisplays: Set<CGDirectDisplayID> = []

    private func startHeadroomPollIfNeeded() {
        guard headroomPollTask == nil else { return }
        headroomPollTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let fast = self.flatMap { s in s.fastPollUntil.map { Date() < $0 } } ?? false
                try? await Task.sleep(nanoseconds: fast ? 16_000_000 : 500_000_000)
                guard let self else { return }
                var anyBoosted = false
                // Also visits inert-but-enabled displays (flag set, capability
                // currently missing) so the debounced auto-disable below can
                // resolve them; syncOverlay no-ops for them.
                for display in DisplayManagerAccessor.shared.displays
                where display.maxBrightness > 100 || self.isEnabled(for: display) {
                    anyBoosted = true
                    self.syncOverlay(for: display)
                    if display.isBuiltin {
                        self.logBuiltinSnapshot(display)
                        // Keeps the white at 100% current for the 600-nit mark, whatever set 100%.
                        _ = self.builtinWhiteAtFull(for: display.displayID)
                    }
                    guard !display.isBuiltin else { continue }
                    guard self.isEnabled(for: display), self.potentialHeadroom(for: display.displayID) <= 1.05 else {
                        self.headroomLossSince.removeValue(forKey: display.displayID)
                        continue
                    }
                    let since = self.headroomLossSince[display.displayID] ?? Date()
                    self.headroomLossSince[display.displayID] = since
                    if Date().timeIntervalSince(since) >= 1.5 {
                        self.headroomLossSince.removeValue(forKey: display.displayID)
                        await self.setEnabled(false, for: display)
                    }
                }
                if !anyBoosted {
                    self.headroomPollTask = nil
                    return
                }
            }
        }
    }

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    // MARK: - Persistence (displayUUID keyed, survives displayID reassignment)

    private func enabledKey(_ uuid: String) -> String { "crisp.BoostEnabled.\(uuid)" }
    /// Set when boost itself switched an external into HDR mode, so disabling
    /// can revert it; untouched when the user already had HDR on.
    private func switchedHDRKey(_ uuid: String) -> String { "crisp.BoostSwitchedHDR.\(uuid)" }

    func isEnabled(for display: DisplayInfo) -> Bool {
        UserDefaults.standard.bool(forKey: enabledKey(display.displayUUID))
    }

    // MARK: - Screen and headroom helpers

    private func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screen(for: displayID)
    }

    /// Potential headroom: what the display could do (basis for eligibility and
    /// the slider ceiling). 1.0 on SDR-only displays.
    private func potentialHeadroom(for displayID: CGDirectDisplayID) -> Double {
        guard let s = screen(for: displayID) else { return 1.0 }
        return Double(s.maximumPotentialExtendedDynamicRangeColorComponentValue)
    }

    /// Current headroom: what the display can do right now (basis for clamping
    /// the overlay factor; macOS moves this with panel brightness and thermals).
    private func currentHeadroom(for displayID: CGDirectDisplayID) -> Double {
        guard let s = screen(for: displayID) else { return 1.0 }
        return Double(s.maximumExtendedDynamicRangeColorComponentValue)
    }

    // MARK: - Eligibility

    /// A display can boost when it reports usable EDR headroom (built-in XDR,
    /// or an external already in HDR mode) or when we know how to switch it
    /// into HDR mode (external with MonitorPanel HDR support).
    func isEligible(_ display: DisplayInfo) -> Bool {
        guard display.isOnline, !VirtualDisplayService.shared.isVirtualDisplay(display.displayID) else { return false }
        if potentialHeadroom(for: display.displayID) > 1.05 { return true }
        if !display.isBuiltin, supportsHDRMode(display.displayID) { return true }
        return false
    }

    /// The display a built-in XDR panel is mirroring, which pauses its Extra Brightness: a mirror
    /// target has no screen of its own, so macOS gives it no EDR headroom and isEligible is false.
    /// The panel shows the row paused rather than letting it vanish, which read as the setting
    /// having turned itself off when a monitor was plugged in. nil when not mirroring, or for a
    /// panel that could not boost anyway.
    func mirrorPausingBoost(for display: DisplayInfo) -> CGDirectDisplayID? {
        guard display.isBuiltin, let source = MirrorService.shared.physicalMirrorSource(for: display.displayID) else { return nil }
        guard isEnabled(for: display) || (DisplayLuminanceService.builtinPeakNits ?? 0) >= 1000 else { return nil }
        return source
    }

    /// Extra Brightness itself switched this external into HDR mode, so turning it off switches back.
    func switchedHDRForBoost(_ display: DisplayInfo) -> Bool {
        UserDefaults.standard.bool(forKey: switchedHDRKey(display.displayUUID))
    }

    /// Live logical ceiling exposed to automation. Unlike DisplayInfo.maxBrightness,
    /// this is not transiently lower while the UI range expansion is animating.
    func maximumBrightness(for display: DisplayInfo) -> Double {
        guard isEnabled(for: display), isEligible(display) else { return 100 }
        return BrightnessBoostMath.sliderMax(potentialHeadroom: potentialHeadroom(for: display.displayID))
    }

    /// An accepted CLI set must not be clamped by the remaining range animation.
    func settleMaximumBrightness(_ maximum: Double, for display: DisplayInfo) {
        maxAnimators[display.displayID]?.cancel()
        display.maxBrightness = maximum
    }

    // MARK: - Toggle

    /// Enables or disables boost. Async: switching an external into HDR mode
    /// needs time to settle. Returns false when enabling failed (caller
    /// reverts the toggle UI); `revertOwnHDR` false skips the HDR revert on
    /// disable, for the explicit HDR-off path, which switches modes itself.
    @discardableResult
    func setEnabled(_ enabled: Bool, for display: DisplayInfo, revertOwnHDR: Bool = true) async -> Bool {
        let uuid = display.displayUUID
        if enabled {
            // Cancel any disable-collapse still running from a rapid off/on
            // flip, and clear the collapsing marker so syncOverlay stops
            // skipping this display.
            BrightnessService.shared.cancelAnimation(for: display.displayID)
            maxAnimators[display.displayID]?.cancel()
            collapsingDisplays.remove(display.displayID)
            // Externals in SDR mode: switch to HDR first.
            var switchedHDRForThisAttempt: (uuid: String, token: UUID)?
            if !display.isBuiltin, potentialHeadroom(for: display.displayID) <= 1.05 {
                guard let targetUUID = uniqueDisplayUUID(for: display),
                      supportsHDRMode(display.displayID) else { return false }
                let requestToken = UUID()
                hdrRequestTokens[display.displayID] = requestToken
                guard setHDRMode(
                    true, for: display, expectedUUID: targetUUID,
                    requestToken: requestToken
                ) else { return false }
                switchedHDRForThisAttempt = (targetUUID, requestToken)
                // Give WindowServer a moment to re-sync the display in HDR mode.
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            let potential = potentialHeadroom(for: display.displayID)
            let newMax = BrightnessBoostMath.sliderMax(potentialHeadroom: potential)
            guard newMax > 100 else {
                // No usable headroom: fail quietly, and roll back an HDR
                // switch made by THIS attempt (a half-engaged switch leaves
                // HDR rendering into an SDR link). A user-set HDR mode is
                // left alone.
                if let request = switchedHDRForThisAttempt {
                    _ = setHDRMode(
                        false, for: display, expectedUUID: request.uuid,
                        requestToken: request.token
                    )
                }
                return false
            }
            UserDefaults.standard.set(true, forKey: enabledKey(uuid))
            if switchedHDRForThisAttempt != nil {
                UserDefaults.standard.set(true, forKey: switchedHDRKey(uuid))
            }
            animateMaxBrightness(to: newMax, for: display)
            syncOverlay(for: display)
            if display.isBuiltin { logEnabled(display, potential: potential, sliderMax: newMax) }
            return true
        } else {
            if display.isBuiltin { Self.boostLog.notice("Extra Brightness off on the built-in") }
            let switchedHDR = UserDefaults.standard.bool(forKey: switchedHDRKey(uuid))
            UserDefaults.standard.removeObject(forKey: switchedHDRKey(uuid))
            UserDefaults.standard.set(false, forKey: enabledKey(uuid))
            collapseAndDisable(for: display)
            // Revert HDR only if boost switched it on for itself; already-off
            // HDR means nothing to undo.
            if revertOwnHDR, switchedHDR, !display.isBuiltin, isHDREnabled(for: display) {
                _ = await setHDRPreference(false, for: display)
            }
            return true
        }
    }

    /// Combined collapse: brightness and maxBrightness glide back to 100
    /// together from one progress animator (a two-phase version made the
    /// slider thumb visibly drop then rise; see docs/brightness-notes.md).
    /// The overlay factor uses the frozen starting maxBrightness (max0), not
    /// the live shrinking one, so the multiplier tracks the thumb.
    private func collapseAndDisable(for display: DisplayInfo) {
        let displayID = display.displayID
        let v0 = display.brightness
        let max0 = display.maxBrightness
        guard abs(v0 - 100) > 0.001 || abs(max0 - 100) > 0.001 else {
            finishDisable(for: display)
            return
        }
        collapsingDisplays.insert(displayID)
        let animator = maxAnimators[displayID] ?? BrightnessAnimator()
        maxAnimators[displayID] = animator
        animator.animate(
            from: 1.0, to: 0.0,
            steps: max(8, Int(0.35 / 0.008)), duration: 0.35
        ) { [weak self, weak display] p, isLast in
            guard let self else { return }
            guard let display else {
                // Deallocated mid-collapse (disconnect): drop the marker so a
                // reused CGDirectDisplayID isn't stuck with syncOverlay muted.
                self.collapsingDisplays.remove(displayID)
                self.maxAnimators[displayID]?.cancel()
                return
            }
            // A brightness already at or below 100 is in the native range and
            // must stay put; only the boosted excess collapses toward 100.
            let vEnd = min(v0, 100)
            display.brightness = vEnd + p * (v0 - vEnd)
            display.maxBrightness = 100 + p * (max0 - 100)
            if display.isBuiltin {
                let factor = BrightnessBoostMath.overlayFactor(
                    brightness: display.brightness, sliderMax: max0,
                    currentEDR: self.builtinCeiling(for: displayID),
                    potentialHeadroom: self.potentialHeadroom(for: displayID)
                )
                self.applyBuiltinBoost(factor, displayID: displayID)
            } else {
                let factor = BrightnessBoostMath.externalBoostFactor(
                    brightness: display.brightness, sliderMax: max0)
                BrightnessService.shared.setBoostFactor(factor, for: displayID)
            }
            if isLast {
                self.collapsingDisplays.remove(displayID)
                self.finishDisable(for: display)
            }
        }
    }

    private func finishDisable(for display: DisplayInfo) {
        // Close the EDR surface only after everything is static: closing
        // exits EDR mode, and doing that mid-motion is what flashed.
        let displayID = display.displayID
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !self.isEnabled(for: display) else { return }
            EDROverlayManager.shared.removeOverlay(for: displayID)
        }
    }

    // MARK: - Built-in boost method

    static let colorTableKey = "crisp.boostBuiltinColorTable"

    /// The built-in's boost through its color table (default) rather than the overlay's multiply.
    /// With the overlay, the boost dropped out during App Exposé and came back when it closed;
    /// BrightIntosh left the overlay for the table for the same reason (its issue #4: Mission
    /// Control and Space switches). The table applies after everything is drawn. Off (Advanced
    /// Settings) brings the overlay back, which BrightIntosh found slightly more accurate in color.
    static var builtinUsesColorTable: Bool {
        UserDefaults.standard.object(forKey: colorTableKey) as? Bool ?? true
    }

    /// The table scale last written per built-in, so a switch back to the overlay resets it once.
    private var builtinTableScale: [CGDirectDisplayID: Double] = [:]

    /// Automatically adjust brightness on the built-in, read at most once a second: every sync
    /// asks (60 Hz during a fade), and the setting only moves in System Settings.
    private var autoBrightnessCache: (on: Bool?, at: Date)?

    func builtinAutoBrightness(for displayID: CGDirectDisplayID) -> Bool? {
        if let cached = autoBrightnessCache, Date().timeIntervalSince(cached.at) < 1 { return cached.on }
        let on = BrightnessService.shared.autoBrightnessEnabled(for: displayID)
        autoBrightnessCache = (on, Date())
        return on
    }

    /// The built-in's boost method right now: the color table when chosen and auto-brightness
    /// is on, else the overlay (BrightnessBoostMath.builtinUsesColorTable). Re-read on every
    /// sync, so flipping the setting in System Settings moves a live boost within a second.
    func usesColorTable(for displayID: CGDirectDisplayID) -> Bool {
        BrightnessBoostMath.builtinUsesColorTable(preferred: Self.builtinUsesColorTable,
                                                  autoBrightness: builtinAutoBrightness(for: displayID))
    }

    /// The method in words for the logs, with why the overlay stands in for a chosen table.
    private func methodDescription(for displayID: CGDirectDisplayID) -> String {
        if usesColorTable(for: displayID) { return "color table" }
        return Self.builtinUsesColorTable ? "overlay, auto-brightness off" : "overlay"
    }

    /// One linear factor (BrightnessBoostMath.overlayFactor), carried by the table or the overlay.
    /// With the table: until macOS has ramped the headroom, the overlay's small nudge is what makes
    /// it ramp; once it has, the overlay stays at identity, only keeping EDR engaged, and the
    /// table scales the picture (256 samples: macOS clamps a full 1024-sample table at 1.0).
    private func applyBuiltinBoost(_ factor: Double, displayID: CGDirectDisplayID) {
        let headroom = currentHeadroom(for: displayID)
        let brightness = DisplayManagerAccessor.shared.displays.first { $0.displayID == displayID }?.brightness ?? 0
        guard usesColorTable(for: displayID) else {
            if builtinTableScale[displayID] != 1 {
                BrightnessService.shared.releaseBuiltinBoostTable(for: displayID)
                builtinTableScale[displayID] = 1
            }
            // The trigger asks for the headroom here too: the multiply overlay alone never did on
            // a 14" M6 (headroom 1.00 for minutes at 120%), and until headroom is up the overlay
            // only clips near-whites, so it waits at identity.
            let boosting = factor > 1.001
            if boosting { EDROverlayManager.shared.engage(for: displayID) }
            EDROverlayManager.shared.setRequestingHeadroom(boosting, for: displayID)
            let overlay = BrightnessBoostMath.deliveredFactor(factor, currentEDR: headroom)
            EDROverlayManager.shared.setFactor(overlay, for: displayID)
            logChange("sync-\(displayID)", String(
                format: "sync (%@): slider %.1f, headroom %.2f, factor %.3f",
                methodDescription(for: displayID), brightness, headroom, overlay))
            return
        }
        // The order BrightIntosh uses: EDR headroom first, requested by content (the trigger, and
        // the overlay's small nudge until it ramps), and the color table above 1.0 only once the
        // headroom is really up. At or below 100% the trigger goes, so macOS can let the headroom
        // and backlight go. (The 14" M5 Pro whose 100% stayed as bright as the top, then whose
        // boost added nothing, had auto-brightness off: see usesColorTable.)
        let boosting = factor > 1.001
        if boosting { EDROverlayManager.shared.engage(for: displayID) }
        EDROverlayManager.shared.setRequestingHeadroom(boosting, for: displayID)
        let engaged = headroom > Self.engagedHeadroom
        let overlay = boosting && !engaged ? max(factor, BrightnessBoostMath.pendingHDRBrightnessFactor) : 1
        EDROverlayManager.shared.setFactor(overlay, for: displayID)
        let scale = boosting && engaged ? BrightnessBoostMath.encodedTableScale(forLuminance: factor) : 1
        if scale > 1.0005 {
            BrightnessService.shared.setBoostFactor(scale, for: displayID)
            builtinTableScale[displayID] = scale
        } else if builtinTableScale[displayID] != 1 {
            // Nothing to add: give the table back to macOS once, not an identity table each poll.
            BrightnessService.shared.releaseBuiltinBoostTable(for: displayID)
            builtinTableScale[displayID] = 1
        }
        logChange("sync-\(displayID)", String(
            format: "sync (color table): slider %.1f, headroom %.2f (%@), factor %.3f, overlay %.3f, table scale %.3f",
            brightness, headroom, engaged ? "engaged" : "not engaged", factor, overlay, scale))
    }

    // MARK: - Diagnostics

    private func logEnabled(_ display: DisplayInfo, potential: Double, sliderMax: Double) {
        let presets = DisplayPresetService.shared.presets(for: display.displayID)
        let active = DisplayPresetService.shared.activePresetIndex(for: display.displayID)
        let preset = active.flatMap { index in presets.first { $0.index == index }?.name } ?? "unknown"
        let autoBrightness = builtinAutoBrightness(for: display.displayID).map { $0 ? "on" : "off" } ?? "unknown"
        Self.boostLog.notice("""
            Extra Brightness on for the built-in: potential headroom \(potential, privacy: .public), \
            slider max \(sliderMax, privacy: .public), headroom now \(self.currentHeadroom(for: display.displayID), privacy: .public), \
            method \(self.methodDescription(for: display.displayID), privacy: .public), \
            auto-brightness \(autoBrightness, privacy: .public), preset \(preset, privacy: .public)
            """)
    }

    private var lastBoostLog: [String: String] = [:]

    /// Logs `line` under `key` only when it differs from the last line logged there, so a
    /// steady state writes nothing and Copy Debug Info carries the changes.
    private func logChange(_ key: String, _ line: String) {
        guard lastBoostLog[key] != line else { return }
        lastBoostLog[key] = line
        Self.boostLog.notice("\(line, privacy: .public)")
    }

    /// What the built-in looks like from outside Crisp's own state, every headroom poll while
    /// Extra Brightness is on (logged on change): the panel's own brightness, macOS's headroom,
    /// the color table read back from the display, and the overlay. For a report from a Mac
    /// where the boost misbehaves.
    private func logBuiltinSnapshot(_ display: DisplayInfo) {
        let id = display.displayID
        let native = BrightnessService.shared.liveNativeBrightness(for: id)
        let linear = BrightnessService.shared.linearBrightness(for: id)
        let line = String(
            // swiftlint:disable:next line_length - one log line, kept whole so it greps
            format: "snapshot: slider %.1f of %.0f, panel %@%%, linear %@, SDR %@ nits, headroom %.2f (potential %.2f), auto-brightness %@, method %@, table read back %@, overlay %@",
            display.brightness, display.maxBrightness,
            native.map { String(format: "%.1f", $0) } ?? "?",
            linear.map { String(format: "%.3f", $0) } ?? "?",
            builtinSDRNits()?.logText ?? "?",
            currentHeadroom(for: id), potentialHeadroom(for: id),
            builtinAutoBrightness(for: id).map { $0 ? "on" : "off" } ?? "unknown",
            usesColorTable(for: id) ? "color table" : "overlay",
            Self.transferTableMax(for: id).map { String(format: "%.3f", $0) } ?? "?",
            EDROverlayManager.shared.debugState(for: id))
        logChange("snapshot-\(id)", line)
    }

    /// The largest value in the display's transfer table as macOS reports it back.
    private static func transferTableMax(for displayID: CGDirectDisplayID) -> Double? {
        let capacity = Int(CGDisplayGammaTableCapacity(displayID))
        guard capacity > 0 else { return nil }
        var red = [CGGammaValue](repeating: 0, count: capacity)
        var green = red
        var blue = red
        var count: UInt32 = 0
        guard CGGetDisplayTransferByTable(displayID, UInt32(capacity), &red, &green, &blue, &count) == .success,
              count > 0 else { return nil }
        return Double(red.prefix(Int(count)).max() ?? 0)
    }

    /// The built-in's boost ceiling: live headroom, but no further than the panel's peak over its
    /// physical SDR white, so every step asks for light the panel can make. Fully ramped, macOS's
    /// headroom is that ratio already (4.0 at 400 nits indoors, 1.6 at 1000 in sunlight, on a
    /// 1600-nit M5 Max 16"); the cap is for a Mac that reports more. Against the level's white
    /// (600 in both), the cap was 2.67 indoors and stopped MAX near 1070 nits, two thirds of
    /// the way: the 4.0 that looked like asking for 2400 nits was 400 x 4.0, exactly the peak.
    private func builtinCeiling(for displayID: CGDirectDisplayID) -> Double {
        let current = currentHeadroom(for: displayID)
        let reading = builtinSDRNits()
        let sdr = reading?.physical
        let peak = trustedBuiltinPeakNits()
        // Not ramped yet: the real headroom, so overlayFactor's pending nudge still asks
        // macOS to ramp. A trusted peak is at least 1.5x SDR, so the cap never drops a
        // ramped display to the "not ready" side either.
        var ceiling = current
        if current > BrightnessBoostMath.hdrReadyThreshold, let peak, let sdr, sdr > 0 {
            ceiling = min(current, peak / sdr)
        }
        logCeiling(current: current, peak: peak, sdr: reading, ceiling: ceiling)
        return ceiling
    }

    /// The built-in's peak in nits when it reads as an HDR peak: at least 1.5x its SDR white
    /// (1600 against 600 on an M5 MacBook Pro 16"). A Mac whose backlight reports its SDR
    /// maximum there instead capped the boost at 1x, the readout stuck at 600 nits and every
    /// step past 100% alike (a 14" MacBook Pro), so a peak that close to SDR is ignored and
    /// the boost rides macOS's headroom alone. Without an SDR reading, 1000 nits or more.
    /// Against the brightness level's white, not the physical one: this asks what the backlight
    /// reports, and sunlight lifting SDR white to 1000 says nothing about that.
    func trustedBuiltinPeakNits() -> Double? {
        guard let peak = DisplayLuminanceService.builtinPeakNits else { return nil }
        guard let sdr = builtinSDRNits()?.level, sdr > 0 else { return peak >= 1000 ? peak : nil }
        return peak >= sdr * 1.5 ? peak : nil
    }

    // MARK: - The built-in's full-SDR mark

    /// Where the built-in's slider gives its full SDR white (DisplayNitsMaxSDR, 600 nits on an
    /// XDR MacBook Pro: what 100% gives with Automatically adjust brightness off) inside Extra
    /// Brightness: a stop for the keys, a dot on the banner, a notch and detent on the slider.
    /// Indoors with auto-brightness on, 100% is 400, so 600 is the boost's 1.5x: at 1.5 =
    /// (peak / white)^t, 129% of a 200% slider on a 1600-nit panel. That ceiling is what macOS's
    /// headroom settles at (4.0 at 400 nits) and does not dip with the live headroom, so the
    /// mark stays put under the keys; the readout there says 600 once the headroom is up. nil
    /// when 100% already gives that much (auto-brightness off, a bright room, sunlight), or
    /// without a boost range, a trusted peak or a known white at 100%.
    func builtinFullSDRMark(for display: DisplayInfo) -> Double? {
        guard display.isBuiltin, display.maxBrightness > 100, isEnabled(for: display),
              let target = builtinFullSDRNits(),
              let white = builtinWhiteAtFull(for: display.displayID),
              let peak = trustedBuiltinPeakNits(),
              target > white * 1.02, target < peak * 0.98 else { return nil }
        let t = log(target / white) / log(peak / white)
        return 100 + t * (display.maxBrightness - 100)
    }

    /// The built-in's SDR white at 100%, the base Extra Brightness multiplies: read while the
    /// panel sits at 100% (where a boost keeps it), kept across launches. Auto-brightness moves
    /// it with the room, so it is refreshed whenever it can be, but only from a reading that has
    /// held within 1% for a second with the panel at 100% all along: NitsPhysical trails the
    /// panel, and builtinSDRNits caches for half a second, so the first readings after a drag up
    /// to 100% are from the level it came from. Taken at once, 13 and 204 nits did, and the
    /// slider's 600-nit notch jumped to 180% until the next reading put it back.
    private func builtinWhiteAtFull(for displayID: CGDirectDisplayID) -> Double? {
        guard (BrightnessService.shared.liveNativeBrightness(for: displayID) ?? 0) >= 99.5,
              let white = builtinSDRNits()?.physical, white > 0 else {
            whiteCandidate = nil
            return whiteAtFull
        }
        let now = Date()
        guard let candidate = whiteCandidate, abs(white - candidate.nits) <= candidate.nits * 0.01 else {
            whiteCandidate = (nits: white, since: now)
            return whiteAtFull
        }
        if now.timeIntervalSince(candidate.since) >= 1, abs(white - (whiteAtFull ?? 0)) >= 1 {
            whiteAtFull = white
            UserDefaults.standard.set(white, forKey: Self.whiteAtFullKey)
        }
        return whiteAtFull
    }

    /// A white read at 100% that has not held long enough to count yet (builtinWhiteAtFull).
    private var whiteCandidate: (nits: Double, since: Date)?

    private static let whiteAtFullKey = "crisp.BuiltinWhiteAtFull"
    private var whiteAtFull: Double? = {
        let stored = UserDefaults.standard.double(forKey: BrightnessBoostService.whiteAtFullKey)
        return stored > 0 ? stored : nil
    }()

    /// DisplayNitsMaxSDR, read once it answers: a fixed property of the panel.
    private func builtinFullSDRNits() -> Double? {
        if let fullSDRNits { return fullSDRNits }
        fullSDRNits = DisplayLuminanceService.builtinFullSDRNits()
        return fullSDRNits
    }

    private var fullSDRNits: Double?

    private static let boostLog = Logger(subsystem: "com.crisp.app", category: "boost")

    /// One line whenever the inputs move, so Copy Debug Info shows what a Mac reports.
    private func logCeiling(current: Double, peak: Double?, sdr: BuiltinSDR?, ceiling: Double) {
        let line = String(format: "built-in boost: headroom %.2f, SDR %@ nits, raw peak %@ nits, trusted peak %@, ceiling %.2f",
                          current, sdr?.logText ?? "unknown",
                          DisplayLuminanceService.builtinPeakNits.map { String(Int($0)) } ?? "unknown",
                          peak.map { String(Int($0)) } ?? "no", ceiling)
        logChange("ceiling", line)
    }

    /// The built-in's SDR white two ways (DisplayLuminanceService): what the panel gives, the
    /// outdoor boost included, and what the brightness level asks for.
    private struct BuiltinSDR {
        let physical: Double
        let level: Double

        /// "1000 (level 600)" while macOS's outdoor boost is on, "600" otherwise.
        var logText: String {
            let text = String(Int(physical.rounded()))
            return abs(physical - level) < 1 ? text : "\(text) (level \(Int(level.rounded())))"
        }
    }

    /// CoreBrightness' SDR white, read at most every half second: the fast headroom poll asks
    /// at 60 Hz, and it only moves with the panel's own brightness and the ambient light.
    private func builtinSDRNits() -> BuiltinSDR? {
        if let cached = sdrNitsCache, Date().timeIntervalSince(cached.at) < 0.5 { return cached.sdr }
        guard let physical = DisplayLuminanceService.builtinCurrentNits() else {
            sdrNitsCache = nil
            return nil
        }
        let sdr = BuiltinSDR(physical: physical, level: DisplayLuminanceService.builtinLevelNits() ?? physical)
        sdrNitsCache = (sdr: sdr, at: Date())
        return sdr
    }

    private var sdrNitsCache: (sdr: BuiltinSDR, at: Date)?

    /// Headroom that counts as engaged for the color table: above the 1.2 macOS rests at with no
    /// EDR content on screen (both an M5 Max on macOS 27.2.1 and an M5 Pro on 27.0).
    static let engagedHeadroom = 1.3

    /// Applies a change of method at once, for every boosted display.
    func builtinMethodChanged() {
        for display in DisplayManagerAccessor.shared.displays where display.isBuiltin {
            syncOverlay(for: display)
        }
    }

    /// How much brighter than its 100% white the display is at `brightness`, as Extra Brightness
    /// applies it: the built-in rides live headroom up to the panel's peak (builtinCeiling^t);
    /// externals scale their
    /// transfer table toward a fixed luminance ceiling. 1 at or below 100.
    func luminanceFactor(for display: DisplayInfo, brightness: Double) -> Double {
        guard brightness > 100, display.maxBrightness > 100 else { return 1 }
        if display.isBuiltin {
            let ceiling = builtinCeiling(for: display.displayID)
            let factor = BrightnessBoostMath.overlayFactor(
                brightness: brightness,
                sliderMax: display.maxBrightness,
                currentEDR: ceiling,
                potentialHeadroom: potentialHeadroom(for: display.displayID))
            return BrightnessBoostMath.deliveredFactor(factor, currentEDR: ceiling)
        }
        let t = min(1.0, (brightness - 100) / (display.maxBrightness - 100))
        return pow(BrightnessBoostMath.externalBoostCeilingLuminance, t)
    }

    // MARK: - Overlay sync (called on every brightness change)

    /// Recomputes and applies the overlay factor for the display's current
    /// brightness, clamped against live headroom (see
    /// BrightnessBoostMath.overlayFactor and docs/brightness-notes.md for the
    /// ramp-in and auto-disable behavior this feeds).
    func syncOverlay(for display: DisplayInfo) {
        guard display.maxBrightness > 100 else { return }
        // The disable-collapse animation drives the overlay factor itself;
        // running concurrently (e.g. from the headroom poll) would fight it.
        guard !collapsingDisplays.contains(display.displayID) else { return }
        if display.isBuiltin {
            let factor = BrightnessBoostMath.overlayFactor(
                brightness: display.brightness,
                sliderMax: display.maxBrightness,
                currentEDR: builtinCeiling(for: display.displayID),
                potentialHeadroom: potentialHeadroom(for: display.displayID)
            )
            applyBuiltinBoost(factor, displayID: display.displayID)
            // First entry into the boost region arms the fast-poll window: the
            // EDR ramp that follows is what the poll needs to track closely.
            if factor > 1.001 {
                if activeBoostDisplays.insert(display.displayID).inserted {
                    fastPollUntil = Date().addingTimeInterval(3.0)
                }
            } else {
                activeBoostDisplays.remove(display.displayID)
            }
        } else {
            // Externals boost via the display transfer table, not an EDR
            // overlay (see BrightnessBoostMath.externalBoostCeiling). Written
            // unconditionally so the poll re-heals the table after an
            // ICC-restore clobber.
            let factor = BrightnessBoostMath.externalBoostFactor(
                brightness: display.brightness, sliderMax: display.maxBrightness)
            BrightnessService.shared.setBoostFactor(factor, for: display.displayID)
        }
        if display.maxBrightness > 100 { startHeadroomPollIfNeeded() }
    }

    // MARK: - Lifecycle

    /// Re-establish boost state for every connected display. Called at launch,
    /// after wake, and on display reconfiguration.
    func reapplyAll() {
        syncHDRRouting()
        var anyEnabled = false
        for display in DisplayManagerAccessor.shared.displays where isEnabled(for: display) {
            anyEnabled = true
            guard isEligible(display) else { continue }
            let potential = potentialHeadroom(for: display.displayID)
            let newMax = BrightnessBoostMath.sliderMax(potentialHeadroom: potential)
            // No usable headroom right now: leave the decision to the
            // headroom poll's debounced auto-disable; wake/reconfig reads
            // are unreliable single samples.
            guard newMax > 100 else { continue }
            if display.isBuiltin {
                logChange("max-\(display.displayID)", "reapply: slider max \(Int(newMax)) from potential headroom \(String(format: "%.2f", potential))")
            }
            display.maxBrightness = newMax
            syncOverlay(for: display)
        }
        // Watch every enabled display, including inert ones, so the debounced
        // auto-disable can resolve them into a coherent off state.
        if anyEnabled { startHeadroomPollIfNeeded() }
        EDROverlayManager.shared.rerenderAll()
    }

    /// Quit: drop overlays (they die with the process anyway). HDR mode is
    /// left as the user set it: it is now an explicit per-display toggle (see
    /// HDRToggleView), and boost no longer silently reverts it on exit.
    func prepareForTermination() {
        EDROverlayManager.shared.removeAll()
    }

    /// Drop all per-display state for a disconnected display so a reused
    /// displayID cannot inherit it (same hazard as BrightnessService's
    /// invalidateDDCState; DisplayManager calls both from its removed loop).
    func invalidate(for displayID: CGDirectDisplayID) {
        maxAnimators[displayID]?.cancel()
        maxAnimators.removeValue(forKey: displayID)
        headroomLossSince.removeValue(forKey: displayID)
        hdrRequestTokens.removeValue(forKey: displayID)
        collapsingDisplays.remove(displayID)
        hdrSupportCache.removeValue(forKey: displayID)
        builtinTableScale.removeValue(forKey: displayID)
    }

    @objc private func screenParametersChanged() {
        // macOS posts this for every step of a headroom ramp, over 100 a second: one line once it
        // settles (below), or the ramps push everything else out of Copy Debug Info.
        screenChangesSinceSettled += 1
        // DisplayIDs can be reassigned across a reconfiguration; drop the
        // capability cache before anything re-reads it.
        hdrSupportCache.removeAll()
        // Reconcile ONCE after connect/disconnect storms settle (mirrors the
        // panel's own debounce; mid-reconfig geometry and headroom reads are
        // garbage): cancel any reconcile a previous notification scheduled.
        reapplyAfterReconfigTask?.cancel()
        reapplyAfterReconfigTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            self.logScreenChangesSettled()
            self.reapplyAll()
        }
    }

    private var screenChangesSinceSettled = 0

    private func logScreenChangesSettled() {
        let count = screenChangesSinceSettled
        screenChangesSinceSettled = 0
        guard let builtin = DisplayManagerAccessor.shared.displays.first(where: \.isBuiltin) else { return }
        let headroom = String(format: "%.2f", currentHeadroom(for: builtin.displayID))
        Self.boostLog.notice("screen parameters settled after \(count, privacy: .public) changes: built-in headroom \(headroom, privacy: .public)")
    }

    // MARK: - HDR toggle (explicit, per-display)

    /// Whether this display is offered the explicit HDR row at all: externals
    /// only (the built-in panel never shows it, matching System Settings)
    /// that MonitorPanel reports as HDR-capable.
    func isEligibleForHDRToggle(_ display: DisplayInfo) -> Bool {
        let displayID = display.displayID
        return CGDisplayIsOnline(displayID) != 0
            && CGDisplayIsBuiltin(displayID) == 0
            && supportsHDRMode(displayID)
    }

    /// Live HDR mode state, read straight from MPDisplay (not persisted: the
    /// OS already remembers HDR preference itself).
    func isHDREnabled(for display: DisplayInfo) -> Bool {
        guard let d = mpDisplay(for: display.displayID) else { return false }
        return (d.value(forKey: "preferHDRModes") as? Bool) == true
    }

    /// Returns nil when this runtime ID no longer names the expected online
    /// display or its HDR state cannot be read.
    func hdrState(for display: DisplayInfo, expectedUUID: String) -> Bool? {
        guard display.displayUUID.caseInsensitiveCompare(expectedUUID) == .orderedSame,
              isEligibleForHDRToggle(display),
              let d = mpDisplay(for: display.displayID) else { return nil }
        return d.value(forKey: "preferHDRModes") as? Bool
    }

    func mutationHDRState(for display: DisplayInfo, expectedUUID: String) -> Bool? {
        guard uniqueDisplayUUID(for: display)?.caseInsensitiveCompare(expectedUUID) == .orderedSame,
              isEligibleForHDRToggle(display),
              let d = mpDisplay(for: display.displayID) else { return nil }
        return d.value(forKey: "preferHDRModes") as? Bool
    }

    func uniqueDisplayUUID(for display: DisplayInfo) -> String? {
        let displayID = display.displayID
        guard CGDisplayIsOnline(displayID) != 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(displayID),
              let uuidString = CFUUIDCreateString(nil, uuid.takeRetainedValue()) else { return nil }
        return uuidString as String
    }

    /// Current HDR-preference request token per display: guards a stale mode
    /// switch from firing after a newer request supersedes it mid-wait
    /// (setHDRPreference).
    private var hdrRequestTokens: [CGDirectDisplayID: UUID] = [:]

    /// Explicit HDR on/off. Turning off while boost is enabled first runs
    /// boost's own disable-collapse to completion, so brightness is back at
    /// 100 before the mode switch instead of fighting it underneath.
    @discardableResult
    func setHDRPreference(
        _ on: Bool, for display: DisplayInfo, expectedUUID: String? = nil
    ) async -> Bool {
        let displayID = display.displayID
        guard let targetUUID = expectedUUID ?? uniqueDisplayUUID(for: display),
              mutationHDRState(for: display, expectedUUID: targetUUID) != nil else { return false }
        let requestToken = UUID()
        hdrRequestTokens[displayID] = requestToken
        if on {
            return setHDRMode(
                true, for: display, expectedUUID: targetUUID,
                requestToken: requestToken
            )
        }
        if isEnabled(for: display) {
            _ = await setEnabled(false, for: display, revertOwnHDR: false)
        }
        // Wait on the live collapse set, not the isEnabled flag: a collapse
        // may already be animating this display with the flag cleared.
        // Capped at 2s so a cancelled animator can't spin this forever.
        var waited = 0
        while collapsingDisplays.contains(displayID), waited < 40 {
            try? await Task.sleep(nanoseconds: 50_000_000)
            waited += 1
        }
        // Brief settle so the collapse's last brightness write lands
        // before the mode switch.
        try? await Task.sleep(nanoseconds: 200_000_000)
        return setHDRMode(
            false, for: display, expectedUUID: targetUUID,
            requestToken: requestToken
        )
    }

    // MARK: - MonitorPanel HDR mode (private API; selectors verified by the Task 1 spike)

    private func mpDisplay(for displayID: CGDirectDisplayID) -> NSObject? {
        guard let displays = manager?.value(forKey: "displays") as? [NSObject] else { return nil }
        return displays.first { ($0.value(forKey: "displayID") as? UInt32) == displayID }
    }

    /// Hardware capability, cached per displayID: MPDisplay's read is a
    /// synchronous WindowServer round-trip hit on every HDR-toggle render.
    /// Cache clears on screen reconfiguration. See docs/brightness-notes.md
    /// (Extra Brightness (EDR boost)).
    private var hdrSupportCache: [CGDirectDisplayID: Bool] = [:]

    private func supportsHDRMode(_ displayID: CGDirectDisplayID) -> Bool {
        if let cached = hdrSupportCache[displayID] { return cached }
        guard let d = mpDisplay(for: displayID) else { return false }
        let supported = (d.value(forKey: "hasHDRModes") as? Bool) == true
        hdrSupportCache[displayID] = supported
        return supported
    }

    @discardableResult
    private func setHDRMode(
        _ on: Bool,
        for display: DisplayInfo,
        expectedUUID: String,
        requestToken: UUID
    ) -> Bool {
        let displayID = display.displayID
        guard isEligibleForHDRToggle(display) else { return false }
        guard let d = mpDisplay(for: displayID) else { return false }
        let sel = NSSelectorFromString("setPreferHDRModes:")
        guard d.responds(to: sel) else { return false }
        typealias Fn = @convention(c) (NSObject, Selector, Bool) -> Void
        guard hdrRequestTokens[displayID] == requestToken,
              uniqueDisplayUUID(for: display)?.caseInsensitiveCompare(expectedUUID) == .orderedSame else {
            return false
        }
        unsafeBitCast(d.method(for: sel), to: Fn.self)(d, sel, on)
        BrightnessService.shared.setHDRSoftwareDimming(on, for: displayID)
        return true
    }

    /// Keeps BrightnessService.hdrDimmedDisplays in step with each external's
    /// live HDR mode, including flips made outside Crisp (every HDR change
    /// fires a reconfiguration, which lands here via reapplyAll).
    private func syncHDRRouting() {
        // Every external gets an explicit answer, not just HDR-eligible ones:
        // a reused ID inheriting state from a disconnected HDR display must
        // be actively cleared out of software dimming.
        for display in DisplayManagerAccessor.shared.displays where !display.isBuiltin {
            let dimmed = isEligibleForHDRToggle(display) && isHDREnabled(for: display)
            BrightnessService.shared.setHDRSoftwareDimming(dimmed, for: display.displayID)
        }
    }
}
