import AppKit
import os
import ServiceManagement

/// Manages "Launch at Login" using SMAppService (macOS 13+).
@MainActor
final class LaunchService: @unchecked Sendable {
    static let shared = LaunchService()
    private init() {}

    private static let log = Logger(subsystem: "com.crisp.app", category: "login")

    /// Why the last enable or disable did not take, in words; nil when it did.
    private(set) var lastProblem: String?

    // MARK: - State

    var isEnabled: Bool {
        if #available(macOS 13.0, *) {
            return SMAppService.mainApp.status == .enabled
        }
        return false
    }

    // MARK: - Enable / Disable

    /// Registers Crisp as a login item. Errors used to be swallowed, so a refused register
    /// looked like a switch that did nothing; now the reason is logged and kept for the UI,
    /// and a register that needs approval opens System Settings > Login Items.
    @discardableResult
    func enable() -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        do {
            try SMAppService.mainApp.register()
        } catch {
            Self.log.error("login item register failed: \(error.localizedDescription, privacy: .public) (\(String(describing: error), privacy: .public)), status \(SMAppService.mainApp.status.rawValue, privacy: .public); retrying after unregister")
            // A record an earlier build left (another signature, the same name in Login Items)
            // can refuse this one: clear ours and register once more.
            try? SMAppService.mainApp.unregister()
            do {
                try SMAppService.mainApp.register()
            } catch {
                Self.log.error("login item register failed again: \(error.localizedDescription, privacy: .public)")
            }
        }
        return settle(wanted: true)
    }

    @discardableResult
    func disable() -> Bool {
        guard #available(macOS 13.0, *) else { return false }
        do {
            try SMAppService.mainApp.unregister()
        } catch {
            Self.log.error("login item unregister failed: \(error.localizedDescription, privacy: .public), status \(SMAppService.mainApp.status.rawValue, privacy: .public)")
        }
        return settle(wanted: false)
    }

    @available(macOS 13.0, *)
    private func settle(wanted: Bool) -> Bool {
        let status = SMAppService.mainApp.status
        Self.log.notice("login item status after \(wanted ? "enable" : "disable", privacy: .public): \(status.rawValue, privacy: .public)")
        switch status {
        case .enabled where wanted, .notRegistered where !wanted, .notFound where !wanted:
            lastProblem = nil
            return true
        case .requiresApproval:
            lastProblem = String(localized: "Turn Crisp on in System Settings › General › Login Items.")
            SMAppService.openSystemSettingsLoginItems()
        default:
            lastProblem = String(localized: "macOS did not add Crisp as a login item.")
        }
        return false
    }

    @discardableResult
    func toggle() -> Bool {
        if isEnabled {
            disable()
            return false
        } else {
            enable()
            return true
        }
    }
}
