import AppKit

/// Deep links into System Settings. Since macOS 13 a pane is named by its settings
/// extension: "com.apple.Displays-Settings.extension". The bare "com.apple.Displays-Settings"
/// Crisp used opened General instead (macOS 27.2.1, 2026-11-30). The Accessibility link
/// (BrightnessKeyService) still works with its legacy form: on macOS 27 it lands on
/// Privacy & Security > Device Control and Data Access, the renamed Accessibility list.
@MainActor
enum SystemSettingsLink {
    static func openDisplays() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}
