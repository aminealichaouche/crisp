import Foundation

/// The running bundle's version (CFBundleShortVersionString). This build has no
/// updater: it never checks for, downloads or installs updates.
enum AppVersion {
    static let current: String =
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
}
