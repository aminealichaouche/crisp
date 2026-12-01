// Crisp/Services/EDROverlayManager.swift
import AppKit
import os
import CoreGraphics
import Metal
import QuartzCore

/// Fullscreen invisible EDR overlay per display that multiplies all content
/// beneath it into the HDR headroom, brightening the whole desktop beyond the
/// SDR maximum. One borderless click-through window per CGDirectDisplayID,
/// torn down when the screen goes away; content is a uniform EDR color
/// through a CAMetalLayer with a multiply compositing filter. Renders
/// continuously at 5fps for as long as it exists, not just on factor changes:
/// see docs/brightness-notes.md (Extra Brightness (EDR boost)) for why.
@MainActor
final class EDROverlayManager {
    static let shared = EDROverlayManager()

    private struct Overlay {
        let window: NSWindow
        let layer: CAMetalLayer
        /// One point that asks for EDR headroom; see makeTrigger.
        var trigger: NSWindow
        /// The trigger's Metal pixel when it sits in the camera notch; nil for the corner fallback.
        var triggerPixel: CAMetalLayer?
        var factor: Double
        var timer: Timer?
        var revealed: Bool = false
        var presentsPending: Int = 0
        var lastPresentActivity: Date = Date()
        var renderPending: Bool = false
    }

    private var overlays: [CGDirectDisplayID: Overlay] = [:]
    private static let log = Logger(subsystem: "com.crisp.app", category: "boost")

    /// "none", or the overlay's factor and the trigger's place, for the boost snapshot log.
    func debugState(for displayID: CGDirectDisplayID) -> String {
        guard let overlay = overlays[displayID] else { return "none" }
        let trigger = overlay.trigger.frame
        return String(format: "factor %.3f, %@, %@ trigger at %.0f,%.0f %@", overlay.factor,
                      overlay.revealed ? "revealed" : "hidden", overlay.triggerPixel == nil ? "corner" : "notch",
                      trigger.minX, trigger.minY, overlay.trigger.isVisible ? "on screen" : "off screen")
    }
    private let device = MTLCreateSystemDefaultDevice()
    private lazy var commandQueue = device?.makeCommandQueue()

    private init() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    /// Applies a multiplier to a display. Once a window exists it stays alive
    /// even at factor 1.0: closing and reopening the EDR surface can visibly
    /// flash the display, so crossing the 100% boundary must not churn
    /// windows (see docs/brightness-notes.md). Explicit teardown goes through
    /// removeOverlay. Returns false when an overlay was needed but could not
    /// be created, so callers can revert the toggle.
    @discardableResult
    func setFactor(_ factor: Double, for displayID: CGDirectDisplayID) -> Bool {
        let clamped = max(1.0, factor)
        if overlays[displayID] == nil {
            // Nothing to show and nothing to keep alive.
            guard clamped > 1.001 else { return true }
            guard makeOverlay(for: displayID) else { return false }
        }
        guard var overlay = overlays[displayID] else { return false }
        // Skip sub-0.5% changes to avoid pointless re-renders during fades.
        guard abs(overlay.factor - clamped) > 0.005 else { return true }
        overlay.factor = clamped
        overlays[displayID] = overlay
        render(for: displayID)
        return true
    }

    /// Creates the display's overlay (and its headroom trigger) at identity when it has none, for
    /// a boost carried by the color table: setFactor(1) alone never creates one, and macOS rests
    /// at 1.2 headroom, above the ready threshold, so nothing else would ask it to ramp.
    @discardableResult
    func engage(for displayID: CGDirectDisplayID) -> Bool {
        overlays[displayID] != nil || makeOverlay(for: displayID)
    }

    /// Shows the headroom trigger while a boost needs EDR headroom and hides it otherwise, so
    /// macOS lets the headroom go (and the backlight with it) once the slider is back at or
    /// below 100%. The overlay window itself stays: closing and reopening it can flash.
    func setRequestingHeadroom(_ requesting: Bool, for displayID: CGDirectDisplayID) {
        guard let overlay = overlays[displayID], overlay.trigger.isVisible != requesting else { return }
        if requesting {
            overlay.trigger.orderFrontRegardless()
            if let pixel = overlay.triggerPixel { renderTriggerPixel(pixel) }
        } else {
            overlay.trigger.orderOut(nil)
        }
        Self.log.notice("headroom trigger \(requesting ? "shown" : "hidden", privacy: .public) on display \(displayID, privacy: .public)")
    }

    func removeOverlay(for displayID: CGDirectDisplayID) {
        if overlays[displayID] != nil { Self.log.notice("overlay removed for display \(displayID, privacy: .public)") }
        overlays[displayID]?.timer?.invalidate()
        overlays[displayID]?.window.close()
        overlays[displayID]?.trigger.close()
        overlays.removeValue(forKey: displayID)
    }

    func removeAll() {
        for id in Array(overlays.keys) { removeOverlay(for: id) }
    }

    /// Re-render every overlay (Metal drawables can be lost across sleep).
    func rerenderAll() {
        for displayID in Array(overlays.keys) { render(for: displayID) }
    }

    private func makeOverlay(for displayID: CGDirectDisplayID) -> Bool {
        guard let screen = NSScreen.screen(for: displayID),
              let device else { return false }

        let window = NSWindow(
            contentRect: screen.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false,
            screen: screen
        )
        window.isReleasedWhenClosed = false
        window.backgroundColor = .clear
        window.isOpaque = false
        // Shielding level keeps WindowServer's idle-promotion (which would
        // drop the compositingFilter) from ever mattering; see the Extra
        // Brightness section of docs/brightness-notes.md.
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        window.ignoresMouseEvents = true
        // .stationary stays: without it a window above the normal level defaults to
        // .transient, which Exposé hides (AppKit's NSWindow.h).
        window.collectionBehavior = [
            .stationary, .canJoinAllSpaces, .ignoresCycle,
            .canJoinAllApplications, .fullScreenAuxiliary
        ]
        window.hasShadow = false
        // Hidden until the first frame lands; see revealWindow.
        window.alphaValue = 0

        let metalLayer = CAMetalLayer()
        metalLayer.device = device
        metalLayer.pixelFormat = .rgba16Float
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
        metalLayer.wantsExtendedDynamicRangeContent = true
        metalLayer.isOpaque = false
        metalLayer.frame = CGRect(origin: .zero, size: screen.frame.size)
        // Uniform color: a 1x1 drawable scaled to fullscreen costs nothing.
        metalLayer.drawableSize = CGSize(width: 1, height: 1)
        metalLayer.compositingFilter = "multiply"

        let host = NSView(frame: CGRect(origin: .zero, size: screen.frame.size))
        host.wantsLayer = true
        host.layer = metalLayer
        window.contentView = host
        window.orderFrontRegardless()

        // Shown by setRequestingHeadroom while a boost needs headroom.
        let (trigger, pixel) = makeTrigger(on: screen)
        Self.log.notice("overlay created for display \(displayID, privacy: .public), trigger at \(String(describing: trigger.frame), privacy: .public) (\(pixel == nil ? "corner" : "notch", privacy: .public))")
        overlays[displayID] = Overlay(window: window, layer: metalLayer, trigger: trigger, triggerPixel: pixel,
                                      factor: 1.0, timer: nil, revealed: false)

        // Re-presents forever at 5fps for as long as the overlay exists (see class doc).
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in
            // Added to RunLoop.main below, so it fires on the main run loop.
            MainActor.assumeIsolated { self?.render(for: displayID) }
        }
        RunLoop.main.add(timer, forMode: .common)
        overlays[displayID]?.timer = timer

        // First frame now, not at the timer's first tick (0.2 s): an overlay made at identity
        // for the color-table boost (engage) gets no setFactor change to render it, and the
        // fallback below revealed an empty multiply window, a black flash over the screen.
        render(for: displayID)
        // Anti-flash fallback: reveal after a beat regardless, in case the
        // first frame's completion handler is slow to fire.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.revealWindow(for: displayID)
        }
        return true
    }

    private func render(for displayID: CGDirectDisplayID) {
        guard var overlay = overlays[displayID] else { return }
        // The notch trigger is real content: keep presenting it while it is up.
        if overlay.trigger.isVisible, let pixel = overlay.triggerPixel { renderTriggerPixel(pixel) }
        // Frame self-heal: a reconfiguration mid-transition can leave the
        // overlay parked over a neighboring display (see docs/brightness-notes.md).
        // Re-align on every render tick instead of trusting one notification.
        if let screen = NSScreen.screen(for: displayID), overlay.window.frame != screen.frame {
            overlay.window.setFrame(screen.frame, display: true)
            overlay.layer.frame = CGRect(origin: .zero, size: screen.frame.size)
            refreshTrigger(for: displayID, on: screen)
            guard let refreshed = overlays[displayID] else { return }
            overlay = refreshed
        }
        // Coalesce: at most two presents outstanding per overlay, so
        // nextDrawable() never blocks the main thread under rapid calls (see
        // docs/brightness-notes.md). The presented handler re-renders once
        // with the latest factor; the counter self-resets after 1s of
        // silence (display asleep mid-flight) so the keep-alive never stalls.
        if overlay.presentsPending >= 2 {
            if Date().timeIntervalSince(overlay.lastPresentActivity) < 1.0 {
                overlay.renderPending = true
                overlays[displayID] = overlay
                return
            }
            overlay.presentsPending = 0
            overlay.lastPresentActivity = Date()
        }
        guard let commandQueue,
              let drawable = overlay.layer.nextDrawable() else { return }
        overlay.presentsPending += 1
        overlay.renderPending = false
        overlays[displayID] = overlay
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        let f = overlay.factor
        pass.colorAttachments[0].clearColor = MTLClearColor(red: f, green: f, blue: f, alpha: 1.0)
        guard let cmd = commandQueue.makeCommandBuffer(),
              let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        drawable.addPresentedHandler { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, var done = self.overlays[displayID] else { return }
                done.presentsPending = max(0, done.presentsPending - 1)
                done.lastPresentActivity = Date()
                self.overlays[displayID] = done
                if done.renderPending { self.render(for: displayID) }
            }
        }
        cmd.present(drawable)
        if !overlay.revealed {
            cmd.addCompletedHandler { [weak self] _ in
                DispatchQueue.main.async {
                    self?.revealWindow(for: displayID)
                }
            }
        }
        cmd.commit()
    }

    /// Makes the overlay window visible once its first frame has actually
    /// landed (or the anti-flash fallback fires), so the raw EDR clear color
    /// never shows before the multiply filter is compositing. Idempotent.
    /// The EDR headroom request, apart from the multiply overlay. macOS ramps the headroom only
    /// while something on screen is brighter than white, and the color-table boost keeps the
    /// overlay at identity: without a request the headroom sat at its resting 1.2 and capped the
    /// boost at 1.2x (720 nits on an M5 MacBook Pro); with one, the full 4.0 within a second.
    ///
    /// With a camera notch, one opaque Metal pixel at 2.0 white inside it: real EDR content, as
    /// BrightIntosh's trigger is, where the panel has no pixels to show it. Without one (Hide
    /// Notch Area), one point in the bottom-left corner at 0.4% opacity, which shows nothing.
    /// That one needs the wantsExtendedDynamicRangeContent flag: preferredDynamicRange = .high,
    /// its macOS 26 replacement, left the headroom at 1.20 (macOS 27.2, screen unlocked); set by
    /// key, since the property is deprecated and the build treats warnings as errors. Above the
    /// overlay (shielding + 1), so the multiply never covers it.
    private func makeTrigger(on screen: NSScreen) -> (NSWindow, CAMetalLayer?) {
        let frame = Self.triggerFrame(on: screen)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered,
                              defer: false, screen: screen)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
        window.collectionBehavior = [
            .stationary, .canJoinAllSpaces, .ignoresCycle,
            .canJoinAllApplications, .fullScreenAuxiliary
        ]
        let host = NSView(frame: NSRect(origin: .zero, size: frame.size))
        host.wantsLayer = true
        var pixel: CAMetalLayer?
        if Self.notchGap(on: screen) != nil, let device {
            let metal = CAMetalLayer()
            metal.device = device
            metal.pixelFormat = .rgba16Float
            metal.colorspace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)
            metal.wantsExtendedDynamicRangeContent = true
            metal.frame = host.bounds
            metal.drawableSize = CGSize(width: 2, height: 2)
            host.layer = metal
            pixel = metal
        } else {
            let layer = CALayer()
            layer.frame = host.bounds
            layer.setValue(true, forKey: "wantsExtendedDynamicRangeContent")
            if let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB) {
                layer.backgroundColor = CGColor(colorSpace: space, components: [2, 2, 2, 0.004])
            }
            host.layer = layer
        }
        window.contentView = host
        return (window, pixel)
    }

    /// Clears the notch trigger's pixel to 2.0 white and presents it.
    private func renderTriggerPixel(_ pixel: CAMetalLayer) {
        guard let commandQueue, let drawable = pixel.nextDrawable() else { return }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 2, green: 2, blue: 2, alpha: 1)
        guard let cmd = commandQueue.makeCommandBuffer(),
              let encoder = cmd.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.endEncoding()
        cmd.present(drawable)
        cmd.commit()
    }

    /// Re-places the trigger after a screen change, rebuilding it when the notch came or went
    /// (Hide Notch Area), so an opaque pixel never lands in the visible corner.
    private func refreshTrigger(for displayID: CGDirectDisplayID, on screen: NSScreen) {
        guard var overlay = overlays[displayID] else { return }
        if (Self.notchGap(on: screen) != nil) != (overlay.triggerPixel != nil) {
            let wasVisible = overlay.trigger.isVisible
            overlay.trigger.close()
            (overlay.trigger, overlay.triggerPixel) = makeTrigger(on: screen)
            overlays[displayID] = overlay
            if wasVisible {
                overlay.trigger.orderFrontRegardless()
                if let pixel = overlay.triggerPixel { renderTriggerPixel(pixel) }
            }
        } else {
            overlay.trigger.setFrame(Self.triggerFrame(on: screen), display: true)
        }
    }

    /// The camera notch's horizontal span, between the menu bar areas either side of it.
    private static func notchGap(on screen: NSScreen) -> ClosedRange<CGFloat>? {
        guard let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea,
              right.minX - left.maxX >= 8 else { return nil }
        return left.maxX...right.minX
    }

    /// In the notch's middle, just under the top edge, or else the bottom-left corner.
    private static func triggerFrame(on screen: NSScreen) -> NSRect {
        if let gap = notchGap(on: screen) {
            return NSRect(x: ((gap.lowerBound + gap.upperBound) / 2).rounded(), y: screen.frame.maxY - 2,
                          width: 1, height: 1)
        }
        return NSRect(x: screen.frame.minX, y: screen.frame.minY, width: 1, height: 1)
    }

    private func revealWindow(for displayID: CGDirectDisplayID) {
        guard var overlay = overlays[displayID], !overlay.revealed else { return }
        overlay.revealed = true
        overlays[displayID] = overlay
        overlay.window.alphaValue = 1
    }

    @objc private func screenParametersChanged() {
        var toRemove: [CGDirectDisplayID] = []
        for (displayID, overlay) in overlays {
            guard let screen = NSScreen.screen(for: displayID) else {
                overlay.timer?.invalidate()
                overlay.window.close()
                overlay.trigger.close()
                toRemove.append(displayID)
                continue
            }
            overlay.window.setFrame(screen.frame, display: true)
            overlay.layer.frame = CGRect(origin: .zero, size: screen.frame.size)
            refreshTrigger(for: displayID, on: screen)
        }
        for id in toRemove { overlays.removeValue(forKey: id) }
    }
}
