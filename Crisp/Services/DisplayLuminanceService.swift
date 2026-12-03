import Foundation
import CoreGraphics
import IOKit
import os

/// CoreDisplay's per-display info dictionary. Shared with PhysicalDisplayToggleService,
/// which reads kCGDisplayIsVirtualDevice from it.
let _CoreDisplayCreateInfoDictionary: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?)? = {
    guard let handle = dlopen("/System/Library/Frameworks/CoreDisplay.framework/CoreDisplay", RTLD_LAZY),
          let symbol = dlsym(handle, "CoreDisplay_DisplayCreateInfoDictionary") else { return nil }
    return unsafeBitCast(
        symbol,
        to: (@convention(c) (CGDirectDisplayID) -> Unmanaged<CFDictionary>?).self
    )
}()

/// Reads the display's absolute-luminance ceiling used to put built-in and DDC
/// brightness on one scale. Apple publishes SDR nits through CoreDisplay; an
/// external monitor publishes CTA/EDID max luminance in IORegistry as 16.16.
enum DisplayLuminanceService {
    private static let log = Logger(subsystem: "com.crisp.app", category: "brightness")
    /// Below 40 nits nothing is a display panel; above 10 000 nothing is a nominal peak.
    private static let plausibleNits: ClosedRange<Double> = 40...10_000

    static func maximumSDRNits(displayID: CGDirectDisplayID, isBuiltin: Bool) -> Double? {
        let nits = isBuiltin ? builtinMaximumSDRNits(displayID: displayID) : externalMaximumNits(displayID: displayID)
        log.notice("display \(displayID, privacy: .public): nominal peak \(nits.map { String(Int($0)) } ?? "unknown", privacy: .public) nits, combined brightness \(nits == nil ? "proportional" : "by luminance", privacy: .public)")
        return nits
    }

    /// The built-in panel's SDR white right now, in nits, as the panel gives it: CoreBrightness'
    /// "NitsPhysical" (DisplayServices' linear level times 600). The brightness level's white
    /// (builtinLevelNits) is what the slider asks for; with Automatically adjust brightness on,
    /// macOS fits it to the room: at 100%, 400 nits indoors (linear 0.667) and up to 1000 in
    /// direct sunlight ("AuroraFactor" 1.667, "DisplayNitsMaxAurora"), the level saying 600 in
    /// both. macOS's EDR headroom follows this reading, not the level: fully ramped it is the
    /// 1600 peak over it, 4.0 at 400 and 1.6 at 1000 (M5 Max 16", macOS 27.2). The boost is not
    /// in it (1000 at 100% and at 150%). From the level alone, the readout said 600 at 100%
    /// indoors and 960 at MAX in sunlight while the panel gave 400 and 1600. Without
    /// NitsPhysical, the level times AuroraFactor. A reading, not an estimate; nil where neither
    /// can be read.
    @MainActor static func builtinCurrentNits() -> Double? {
        if let physical = brightnessProperty("NitsPhysical") { return physical }
        guard let level = builtinLevelNits() else { return nil }
        let aurora = brightnessProperty("AuroraFactor").flatMap { (1...4).contains($0) ? $0 : nil } ?? 1
        return level * aurora
    }

    /// The SDR white the built-in's brightness level asks for, before the outdoor boost
    /// (builtinCurrentNits): CoreBrightness' "DisplayNitsKey", the value Auto-Brightness
    /// steers. Measured on an M5 MacBook Pro against the slider: 600 at 100%, 335 at 80%,
    /// 140 at 50%. nil where the private client or the key is missing.
    @MainActor static func builtinLevelNits() -> Double? {
        brightnessProperty("DisplayNitsKey")
    }

    /// The built-in's full SDR white: CoreBrightness' "DisplayNitsMaxSDR", the level's top
    /// (600 on an XDR MacBook Pro), which 100% gives with Automatically adjust brightness off.
    /// With it on, 100% gives less indoors (400) and more in sunlight (1000).
    @MainActor static func builtinFullSDRNits() -> Double? {
        brightnessProperty("DisplayNitsMaxSDR").flatMap { plausibleNits.contains($0) ? $0 : nil }
    }

    /// A number CoreBrightness publishes under `key`, when it is finite and 0...10 000.
    @MainActor private static func brightnessProperty(_ key: String) -> Double? {
        let copy = NSSelectorFromString("copyPropertyForKey:")
        guard let client = brightnessClient, client.responds(to: copy),
              let value = client.perform(copy, with: key)?.takeRetainedValue() as? NSNumber
        else { return nil }
        let number = value.doubleValue
        return number.isFinite && (0...10_000).contains(number) ? number : nil
    }

    /// The built-in panel's peak luminance: the top of its backlight's BrightnessMilliNits range
    /// (1600 on an XDR MacBook Pro). Extra Brightness stops here (builtinCeiling caps it at this
    /// over SDR white). Fixed, so read once.
    static let builtinPeakNits: Double? = {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleARMBacklight"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard let parameters = IORegistryEntryCreateCFProperty(
                  service, "IODisplayParameters" as CFString, kCFAllocatorDefault, 0
              )?.takeRetainedValue() as? [String: Any],
              let milliNits = parameters["BrightnessMilliNits"] as? [String: Any],
              let maximum = number(milliNits["max"]), maximum > 0 else { return nil }
        let nits = (maximum / 1000).rounded()
        return plausibleNits.contains(nits) ? nits : nil
    }()

    /// One CoreBrightness client for the app's lifetime (it holds an XPC connection).
    @MainActor private static let brightnessClient: NSObject? = {
        guard dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_LAZY) != nil,
              let type = NSClassFromString("BrightnessSystemClient") as? NSObject.Type else { return nil }
        return type.init()
    }()

    private static func builtinMaximumSDRNits(displayID: CGDirectDisplayID) -> Double? {
        guard let dictionary = _CoreDisplayCreateInfoDictionary?(displayID)?.takeRetainedValue()
                as? [String: Any] else { return nil }
        // Non-reference is the normal Apple XDR preset; the reference peak
        // is the fallback for fixed-luminance reference presets.
        for key in ["NonReferencePeakSDRLuminance", "ReferencePeakSDRLuminance"] {
            if let value = number(dictionary[key]), plausibleNits.contains(value) { return value }
        }
        return nil
    }

    /// Finds the external display's node the same way DDC pairing finds its channel
    /// (same identity parser, same matcher, same DisplayAttributes traversal order),
    /// so a monitor that pairs for brightness reads its luminance from the same node.
    private static func externalMaximumNits(displayID: CGDirectDisplayID) -> Double? {
        let nodes = registryNodes()
        guard !nodes.isEmpty else { return nil }
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        let displays = ids.prefix(Int(count)).filter { CGDisplayIsBuiltin($0) == 0 }.map {
            (id: $0, identity: DDCServiceMatcher.Identity(
                vendor: CGDisplayVendorNumber($0), product: CGDisplayModelNumber($0), serial: CGDisplaySerialNumber($0)))
        }
        let result = DDCServiceMatcher.match(services: nodes.map(\.identity), displays: displays)
        guard let index = result.byDisplayID[displayID] else { return nil }
        return nodes[index].nits
    }

    private struct Node {
        let identity: DDCServiceMatcher.Identity?
        let nits: Double?
    }

    /// One walk serves every display of a reconfiguration: loadDetails asks once
    /// per display within the same second, and the walk covers the whole service
    /// plane (about half a second on this Mac).
    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var nodes: [Node] = []
        var at = Date.distantPast
    }
    private static let cache = Cache()

    private static func registryNodes() -> [Node] {
        cache.lock.lock()
        defer { cache.lock.unlock() }
        if Date().timeIntervalSince(cache.at) < 5 { return cache.nodes }
        var nodes: [Node] = []
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        defer { IOObjectRelease(root) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(
            root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator
        ) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var entry = IOIteratorNext(iterator)
        while entry != IO_OBJECT_NULL {
            if let attributes = IORegistryEntryCreateCFProperty(
                    entry, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0
               )?.takeRetainedValue() as? [String: Any],
               let product = attributes["ProductAttributes"] as? [String: Any] {
                nodes.append(Node(identity: DDCService.displayIdentity(from: product),
                                  nits: maximumNits(in: attributes["Luminance"] as? [String: Any])))
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        cache.nodes = nodes
        cache.at = Date()
        return nodes
    }

    /// CoreDisplay publishes CTA luminance as unsigned 16.16 fixed point; on an HDR
    /// monitor it is the HDR peak, which is why the settings keep a fine-tuning ratio.
    private static func maximumNits(in luminance: [String: Any]?) -> Double? {
        guard let raw = number(luminance?["Max"]), raw > 0 else { return nil }
        let nits = raw > 10_000 ? raw / 65_536.0 : raw
        return plausibleNits.contains(nits) ? nits : nil
    }

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        return nil
    }
}
