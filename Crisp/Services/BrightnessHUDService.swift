import AppKit
import CoreGraphics

// MARK: - OSDUIHelper Protocol (Private API)

/// Glyph vocabulary shared by both OSD paths: the raw values are what
/// OSDUIHelper expects, and OSDBannerView picks its symbols from the cases.
@objc enum OSDImage: CLong {
    case brightness = 1
    case volume = 3
    case mute = 4
    case eject = 6
}

/// XPC protocol matching OSDUIHelper's interface.
/// This version (with filledChiclets/totalChiclets) shows the brightness level bar.
@objc protocol OSDUIHelperProtocol {
    func showImage(
        _ img: OSDImage,
        onDisplayID displayID: CGDirectDisplayID,
        priority: CUnsignedInt,
        msecUntilFade: CUnsignedInt,
        filledChiclets: CUnsignedInt,
        totalChiclets: CUnsignedInt,
        locked: Bool
    )
}

// MARK: - BrightnessHUDService

/// Shows the brightness / volume OSD for a display: Crisp's own banner on
/// macOS 26 (OSDBannerService), the native OSDUIHelper bezel before that.
///
/// The XPC path is what MonitorControl and BetterDisplay used for the same purpose.
@MainActor
final class BrightnessHUDService: @unchecked Sendable {
    static let shared = BrightnessHUDService()
    private init() {}

    /// Held while Crisp's own panel is open. The panel carries the same value
    /// on its own slider, and a second one over it is noise, so the OSD stays
    /// away until the panel closes. AppDelegate sets this.
    var suppressed = false {
        didSet {
            // A banner already up when the panel opens floats over it, and the
            // pointer landing on it takes key away from the panel.
            guard suppressed, suppressed != oldValue else { return }
            if #available(macOS 26.0, *) { OSDBannerService.shared.hideVisible() }
        }
    }

    // MARK: - Public API

    /// Shows the brightness OSD on the specified display.
    /// - Parameters:
    ///   - brightness: Brightness level 0–100
    ///   - screen: The NSScreen on which the OSD should appear
    func show(brightness: Double, on screen: NSScreen) {
        show(level: brightness, image: .brightness, on: screen)
    }

    /// The brightness OSD for `display` heading to `brightness` (0...maxBrightness), with its nits
    /// top right (Settings > Show Brightness in Nits). The built-in's nits are a reading of the
    /// backlight, which trails the fade, so the label is read again until the fade has landed.
    func show(brightness: Double, for display: DisplayInfo, on screen: NSScreen) {
        show(level: brightness / display.maxBrightness * 100.0, image: .brightness, on: screen)
        guard #available(macOS 26.0, *), !suppressed else { return }
        let displayID = display.displayID
        let marks = BrightnessBoostService.shared.builtinFullSDRMark(for: display).map { [$0] } ?? []
        OSDBannerService.shared.setTicks(BrightnessKeySteps.stopFractions(maximum: display.maxBrightness, marks: marks),
                                         displayID: displayID)
        let generation = (nitsGeneration[displayID] ?? 0) + 1
        nitsGeneration[displayID] = generation
        refreshNits(for: display, brightness: brightness)
        Task { @MainActor in
            for _ in 0..<10 {
                try? await Task.sleep(nanoseconds: 60_000_000)
                guard self.nitsGeneration[displayID] == generation else { return }
                self.refreshNits(for: display, brightness: brightness)
            }
        }
    }

    /// Rewrites the nits on a brightness banner that is up (also after a slide on its track).
    func refreshNits(for display: DisplayInfo, brightness: Double) {
        guard #available(macOS 26.0, *) else { return }
        OSDBannerService.shared.setDetail(NitsReadout.text(for: display, brightness: brightness) ?? "",
                                          boosted: brightness > 100.05, displayID: display.displayID)
    }

    /// One counter per display, so a newer press stops an older press's refreshes.
    private var nitsGeneration: [CGDirectDisplayID: Int] = [:]

    /// Shows the OSD with the given glyph (brightness, volume,
    /// mute) and a 0–100 level bar on the specified display.
    func show(level: Double, image: OSDImage, on screen: NSScreen) {
        guard !suppressed else { return }
        // macOS 26 draws the pre-Tahoe bottom-centre bezel for OSDUIHelper
        // callers while its own HUD is a capsule under the menu bar, so Crisp
        // draws that capsule itself there (#76). macOS 14 and 15 keep the helper.
        if #available(macOS 26.0, *) {
            OSDBannerService.shared.show(level: level, image: image, on: screen)
            return
        }
        guard let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return
        }

        // The bezel fills in proportion to filled/total rather than in whole chiclets
        // (measured on 14.8.7 and 15.7.7), so four units per chiclet put the fill edge
        // on the quarter steps Option+Shift moves in. It still draws sixteen segments.
        let totalChiclets: CUnsignedInt = 64
        let filledChiclets = CUnsignedInt((level / 100.0 * Double(totalChiclets)).rounded())

        let conn = NSXPCConnection(machServiceName: "com.apple.OSDUIHelper", options: [])
        conn.remoteObjectInterface = NSXPCInterface(with: OSDUIHelperProtocol.self)
        conn.resume()

        let proxy = conn.remoteObjectProxyWithErrorHandler { _ in }

        guard let helper = proxy as? OSDUIHelperProtocol else {
            conn.invalidate()
            return
        }

        helper.showImage(
            image,
            onDisplayID: displayID,
            priority: 0x1f4,
            msecUntilFade: 1500,
            filledChiclets: filledChiclets,
            totalChiclets: totalChiclets,
            locked: false
        )

        // Invalidate after a short delay to allow the XPC message to be delivered
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            conn.invalidate()
        }
    }
}
