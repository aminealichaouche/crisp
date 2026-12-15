import SwiftUI
import ApplicationServices

// MARK: - Shared Icon Helper

/// A colored circular SF Symbol icon chip, macOS 26 Control Center style.
/// `active` follows the native menu-bar rule: the colored chip is spent on
/// state (connected, on, selected); inactive rows render a bare monochrome glyph.
struct MenuItemIcon: View {
    let systemName: String
    var color: Color = .blue
    var active: Bool = true
    /// Optical size compensation: sparse glyphs read smaller than dense ones at the
    /// same point size. Leave at 13 unless a call site needs the nudge.
    var glyphSize: CGFloat = 11

    /// Colored chips keep the filled glyph; the gray inactive chip takes the outline
    /// twin (falling back to the filled name if no outline variant exists).
    private var glyph: String {
        guard !active else { return systemName }
        let outline = systemName.replacingOccurrences(of: ".fill", with: "")
        return NSImage(systemSymbolName: outline, accessibilityDescription: nil) != nil ? outline : systemName
    }

    var body: some View {
        // One view, not two branches, so active<->inactive cross-fades the glyph
        // and fill instead of hard-swapping.
        Image(systemName: glyph)
            .font(.system(size: glyphSize, weight: .regular))
            // Full label strength, not .secondary: color, not glyph dimness, marks inactive.
            .foregroundColor(active ? .white : .primary)
            // 22 pt, with 26 pt rows: the compact metrics of the Wakeful menu.
            .frame(width: 22, height: 22)
            .background(Circle().fill(active ? color : Color.clear))
            // Same curve as the panel's section reveal, so a toggle that recolors its
            // icon and glides a section open move together.
            .animation(.panelResize, value: active)
    }
}

/// Native menus ignore activation for a moment after opening, so a fast
/// second click aimed at the status item can't trigger whatever row happens
/// to appear under the cursor. Same rule here.
@MainActor
enum PanelOpenGuard {
    static var openedAt = Date.distantPast
    static var allowsActivation: Bool { Date().timeIntervalSince(openedAt) > 0.25 }
    /// While true, the panel ignores resign-key and outside-click dismissal. Set around
    /// a system-modal prompt we raise ourselves (e.g. the HiDPI-override admin dialog).
    static var suppressAutoDismiss = false {
        didSet { if suppressAutoDismiss { suppressGeneration &+= 1 } }
    }
    /// Bumped on every suppression window so a delayed reset from an older one can't
    /// clear a newer one still in flight.
    static var suppressGeneration = 0
    /// Ignore bare resign-key dismissals until this instant: WindowServer keeps stealing
    /// key focus briefly after some settle operations. Real outside clicks still dismiss.
    static var resignKeyGraceUntil = Date.distantPast
    /// True while a SwiftUI `Menu` (e.g. a row's ⋯) is tracking: it renders outside the
    /// panel frame, so a click on it would otherwise read as an outside-click.
    static var isMenuTracking = false
    /// True while an in-panel confirmation alert is presented, so an outside-click or
    /// resign-key can't tear the panel down mid-decision.
    static var isConfirmationActive = false
}

/// The content view remounts on every panel open, resetting @State. Remembering
/// the measured height lets the panel render at the right size on the first
/// frame instead of reflowing (which shifts rows under a stationary cursor).
@MainActor
enum PanelMetrics {
    /// Set per-screen on panel open; the scroll viewport caps at this so the
    /// panel only actually scrolls when content exceeds the screen.
    static var maxContentHeight: CGFloat = 600
}

extension Notification.Name {
    /// Posted once the panel has finished hiding, so the menu content can reset
    /// transient UI (collapse the tool/nav sections) and reopen fresh like a native menu.
    static let crispPanelDidClose = Notification.Name("crisp.panelDidClose")

    /// Posted each time the panel opens, so content mirroring live external state can
    /// re-read it (the view mounts once, so .onAppear can't re-fire on later opens).
    static let crispPanelDidOpen = Notification.Name("crisp.panelDidOpen")

    /// Stops an in-flight shortcut recording elsewhere: posted by the preset form before
    /// it commits/closes, and by a recorder row starting its own recording. A recorder's
    /// onDisappear alone is too late, firing only after the close animation.
    static let crispStopShortcutRecording = Notification.Name("crisp.stopShortcutRecording")
}

extension Animation {
    /// Duration shared by the SwiftUI curtains nested inside blocks and the
    /// panel window's FrameSpring (PanelCanvas); change both by changing this.
    static let panelResizeDuration: Double = 0.16
    /// The one curve every panel size change shares (rows, footer, window, icon fades):
    /// the smooth spring Control Center panels use when a list expands.
    static let panelResize = Animation.smooth(duration: panelResizeDuration)
}

/// Native list expansion (the Wi-Fi panel's "Other Networks" format): the
/// content is always laid out at full size and full opacity; expanding just
/// uncovers it downward, collapsing covers it bottom-up. No fade, no squash.
struct CurtainReveal: ViewModifier {
    let isExpanded: Bool
    @State private var naturalHeight: CGFloat = 0
    func body(content: Content) -> some View {
        content
            // Keep the content at its natural height even while the frame
            // below clamps to 0, so rows never compress during the reveal.
            .fixedSize(horizontal: false, vertical: true)
            // A nested curtain toggle changes this height in one step, so
            // re-animate with the shared spring, or rows below this curtain jump instantly.
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { newHeight in
                withAnimation(.panelResize) { naturalHeight = newHeight }
            }
            // Numeric endpoints (not nil) so the toggle is always animatable.
            .frame(height: isExpanded ? naturalHeight : 0, alignment: .top)
            .clipped()
            // .clipped() only clips drawing; block clicks and VoiceOver too.
            .allowsHitTesting(isExpanded)
            .accessibilityHidden(!isExpanded)
    }
}

extension View {
    func curtainReveal(_ isExpanded: Bool) -> some View {
        modifier(CurtainReveal(isExpanded: isExpanded))
    }
}

/// Control Center list-row hover: a rounded highlight inset from the panel
/// edges (the flat full-width wash reads as pre-Tahoe).
struct MenuRowHover: ViewModifier {
    let isHovered: Bool
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.08 : 0))
                .padding(.horizontal, 5)
        )
    }
}

extension View {
    func menuRowHover(_ isHovered: Bool) -> some View {
        modifier(MenuRowHover(isHovered: isHovered))
    }
}

extension View {
    /// Keep scroll content pinned to the top during expansion, or the offset transiently
    /// re-anchors and the panel content shifts up for a moment. Role-scoped anchors are
    /// macOS 15+; the all-roles anchor on 14 is close enough.
    @ViewBuilder func topAnchoredScroll() -> some View {
        if #available(macOS 15.0, *) {
            self.defaultScrollAnchor(.top, for: .sizeChanges)
                .defaultScrollAnchor(.top, for: .initialOffset)
        } else {
            self.defaultScrollAnchor(.top)
        }
    }
}

// MARK: - SectionDivider

/// The one canonical section separator, used across the whole panel so the
/// divider rhythm is consistent everywhere.
struct SectionDivider: View {
    var body: some View {
        Divider()
            .opacity(0.5)
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
    }
}

// MARK: - SectionHeader

/// Secondary text that clears WCAG AA on the light popover background: system
/// .secondary falls short there. Dark mode keeps the system color.
/// Measured: see docs/ui-notes.md (Color.secondaryReadable)
extension Color {
    static let secondaryReadable = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? .secondaryLabelColor
            : NSColor(white: 0.40, alpha: 1.0)
    })
}

extension Color {
    /// Group headers are dimmer than the values at the right of a row, as in the Battery
    /// menu: measured there in dark mode, the header is about 40% white where the
    /// secondary label is 55%. Light mode keeps secondaryReadable (not measured).
    static let groupHeader = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(white: 1.0, alpha: 0.40)
            : NSColor(white: 0.40, alpha: 1.0)
    })
}

/// A group label in the native menu-bar idiom (the "Known Networks" /
/// "Energy Mode" captions in the Wi-Fi and Battery menus): a small semibold
/// secondary caption sitting above a group of rows.
struct SectionHeader: View {
    let title: String
    var body: some View {
        Text(LocalizedStringKey(title))
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.groupHeader)
            .padding(.horizontal, 12)
            .padding(.top, 4)
            .padding(.bottom, 2)
    }
}

// MARK: - ExpandableRow

struct ExpandableRow: View {
    let icon: String
    var iconColor: Color = .blue
    var iconActive: Bool = true
    let label: String
    var subtitle: String? = nil
    @Binding var isExpanded: Bool
    @State private var isHovered = false

    /// Resolve the label key through NSLocalizedString so Text(String) displays
    /// the localized value (Text(_ content: String) does NOT auto-localize,
    /// unlike Text(_ key: LocalizedStringKey)).
    private var localizedLabel: String {
        NSLocalizedString(label, comment: "")
    }

    var body: some View {
        HStack {
            MenuItemIcon(systemName: icon, color: iconColor, active: iconActive)
            Text(localizedLabel).font(.body)
            Spacer()
            if let sub = subtitle, !sub.isEmpty {
                Text(sub)
                    .font(.caption)
                    .foregroundColor(.secondaryReadable)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .regular))
                .foregroundColor(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        // Highlight on hover only. The native Wi-Fi "Other Networks" header
        // stays flat when expanded (just the chevron rotates), so we do too.
        .menuRowHover(isHovered)
        .contentShape(Rectangle())
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation else { return }
            // Content and window move as one: SwiftUI interpolates the layout
            // and the panel window tracks it per frame via onGeometryChange.
            withAnimation(.panelResize) {
                isExpanded.toggle()
            }
        }
        .onHover { isHovered = $0 }
        .accessibilityLabel(isExpanded ? "\(localizedLabel), expanded" : "\(localizedLabel), collapsed")
        .accessibilityHint("Click to expand or collapse this section")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - SettingSwitchRow

/// A switch row: the panel's icon row, or a plain form toggle in Advanced Settings, which
/// has no icon chips (docs/DESIGN.md). Lets a view keep one copy of its logic for both.
struct SettingSwitchRow: View {
    let inForm: Bool
    let icon: String
    let color: Color
    let label: LocalizedStringKey
    /// A line under the label, in the panel and in Advanced Settings alike.
    var detail: Text?
    @Binding var isOn: Bool
    var disabled = false

    var body: some View {
        if inForm {
            if let detail {
                VStack(alignment: .leading, spacing: 2) {
                    Toggle(label, isOn: $isOn).disabled(disabled)
                    detail.font(.subheadline).foregroundStyle(.secondary)
                }
            } else {
                Toggle(label, isOn: $isOn).disabled(disabled)
            }
        } else {
            PanelToggleRow(icon: icon, title: label, detail: detail, isOn: isOn, disabled: disabled) { isOn.toggle() }
        }
    }
}

/// Opens the welcome walkthrough again, with its App Signing and brightness keys setup.
private struct WelcomeRow: View {
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            MenuItemIcon(systemName: "hand.wave.fill", active: false)
                .accessibilityHidden(true)
            Text("Welcome & Setup…")
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .menuRowHover(isHovered)
        .contentShape(Rectangle())
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation else { return }
            WelcomeWindowController.shared.show()
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The last Settings row: opens the Advanced Settings window, which holds what Crisp
/// works without (docs/DESIGN.md). An action, not a disclosure, so no chevron.
private struct AdvancedSettingsRow: View {
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            MenuItemIcon(systemName: "slider.horizontal.3", active: false)
                .accessibilityHidden(true)
            Text("Advanced Settings…")
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .menuRowHover(isHovered)
        .contentShape(Rectangle())
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation else { return }
            action()
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - SettingsView

struct SettingsView: View {
    @ObservedObject private var settings = SettingsService.shared
    /// Sync External Brightness, which makes the Combined slider redundant.
    @ObservedObject private var autoBrightness = AutoBrightnessService.shared
    // SettingsView stays mounted across panel opens, so expansion state must be reset
    // explicitly on close like every other section.
    // The key access isn't observable, so re-read it on every open (below) or the
    // section shows stale state after the user grants/revokes in System Settings. (vx44)
    @State private var keyAccess = BrightnessKeyService.shared.access
    @EnvironmentObject var displayManager: DisplayManager
    /// Closes the panel and opens the Advanced Settings window (AppDelegate).
    let openAdvancedSettings: () -> Void

    private var physicalDisplays: [DisplayInfo] {
        displayManager.displays.filter {
            !VirtualDisplayService.shared.isVirtualDisplay($0.displayID)
        }
    }

    /// Opt-in control for brightness-key redirection, shown only while the keys can't
    /// work: the in-context trigger for the native trust prompt (nothing is requested
    /// at launch). On grant the parent hides it. (b00d.1, jv1b) On macOS 27.3 the
    /// grant takes steps in System Settings, so they show under the switch until the
    /// keys work, and a "Choose Apps" grant gets a warning with the fix (#365).
    private struct BrightnessKeysPermissionNotice: View {
        let access: KeyAccess
        // ponytail: local intent so the switch animates on tap; harmless if denied.
        @State private var requesting = BrightnessKeyService.shared.asked

        private var splitPermissions: Bool {
            if #available(macOS 27.3, *) { return true }
            return false
        }

        private var isOn: Bool { requesting || access == .pending }

        var body: some View {
            if access == .limited {
                limitedNotice
            } else {
                askRow
            }
        }

        private var limitedNotice: some View {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    MenuItemIcon(systemName: "exclamationmark", color: .orange)
                        .accessibilityHidden(true)
                    Text("Brightness and volume keys")
                        .font(.body)
                    Spacer()
                }
                // swiftlint:disable:next line_length - localized literal, splitting would change its catalog key
                Text("Crisp was added with Choose Apps, which cannot reach the keys. In System & App Protection Override, remove Crisp with −, then add it again with Override System Protections.")
                    .font(.caption)
                    .foregroundColor(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Open System Settings") { BrightnessKeyService.openSettings() }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
        }

        private var steps: some View {
            VStack(alignment: .leading, spacing: 4) {
                Text("To finish in System Settings:")
                Text("1. Click +, then choose Crisp under Recently Requested.")
                Text("2. Click Override System Protections, then OK on each row.")
                Text("Choose Apps does not work for the keys.")
                    .foregroundColor(.secondary)
                Button("Open System Settings") { BrightnessKeyService.openSettings() }
                    .controlSize(.small)
                    .padding(.top, 2)
            }
            .font(.caption)
            .fixedSize(horizontal: false, vertical: true)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }

        private var askRow: some View {
            VStack(alignment: .leading, spacing: 6) {
                PanelToggleRow(icon: "keyboard",
                               title: "Use brightness keys on external displays and for Extra Brightness",
                               isOn: isOn) {
                    requesting = !isOn
                    if requesting {
                        BrightnessKeyService.requestAccess()
                    } else {
                        BrightnessKeyService.shared.asked = false
                        BrightnessKeyService.shared.stop()
                    }
                }
                .padding(.horizontal, -12)

                if splitPermissions && isOn {
                    steps
                } else {
                    Group {
                        if splitPermissions {
                            Text("Lets them control external displays. Needs System & App Protection Override once, no restart.")
                        } else {
                            Text("Lets them control external displays. Needs Accessibility access once, no restart.")
                        }
                    }
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                // Returning from System Settings without granting: un-stick the toggle.
                // Not on 27.3, where the steps under it are what the user comes back for.
                if !splitPermissions && !AXIsProcessTrusted() { requesting = false }
            }
            .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
                // The switch may have been turned on or off in the Keyboard tab.
                if splitPermissions { requesting = BrightnessKeyService.shared.asked }
            }
        }
    }

    var body: some View {
        // spacing 0: each row carries its own .vertical padding. Dividers/headers pad themselves.
        VStack(alignment: .leading, spacing: 0) {
            // Behavior preference, not a display feature, so it sits outside the Tools
            // group and stays shown with no external connected (can be armed before docking).
            AutoBrightnessView()

            // Hidden unless more than one brightness slider exists, or "combined" would
            // just duplicate the single slider.
            if physicalDisplays.count > 1 {
                PanelToggleRow(icon: "sun.min.fill", title: "Show Combined Brightness",
                               detail: autoBrightness.isEnabled
                                   ? Text("Not needed while Sync External Brightness moves them together") : nil,
                               isOn: settings.showCombinedBrightness && !autoBrightness.isEnabled,
                               disabled: autoBrightness.isEnabled) {
                    withAnimation(.panelResize) { settings.showCombinedBrightness.toggle() }
                }
            }

            // Only where the combined volume slider can appear: with the volume sliders
            // shown and two or more externals with DDC speaker volume.
            if settings.showVolumeSliders,
               physicalDisplays.filter({ !$0.isBuiltin && $0.volumeSupported }).count > 1 {
                PanelToggleRow(icon: "hifispeaker.2.fill", title: "Show Combined Volume",
                               isOn: settings.showCombinedVolume) {
                    withAnimation(.panelResize) { settings.showCombinedVolume.toggle() }
                }
            }

            PanelToggleRow(icon: "sun.max.fill", title: "Show Brightness in Nits",
                           isOn: settings.showBrightnessNits) {
                settings.showBrightnessNits.toggle()
            }

            PanelToggleRow(icon: "arrow.up.backward.and.arrow.down.forward.square", title: "Show Resolution Slider",
                           isOn: settings.showResolutionSlider) {
                withAnimation(.panelResize) { settings.showResolutionSlider.toggle() }
            }

            // Asks for access while the keys can't work: without it the brightness keys only
            // reach the built-in, so the ask stays where everyone sees it. Which displays the
            // keys adjust, once granted, is set in Advanced Settings > Keyboard.
            if keyAccess != .full {
                BrightnessKeysPermissionNotice(access: keyAccess)
            }

            WelcomeRow()

            AdvancedSettingsRow(action: openAdvancedSettings)

            SectionDivider()

            Text("Crisp v\(AppVersion.current)")
                .font(.caption)
                .foregroundColor(.secondaryReadable)
                .padding(.horizontal, 12)
        }
        .padding(.vertical, 6)
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in
            // Re-arm whenever trust is effective, not only at launch: after an upgrade the
            // launch-time check can read false while macOS re-validates the bundle. start() is idempotent.
            if AXIsProcessTrusted() { BrightnessKeyService.shared.start() }
            keyAccess = BrightnessKeyService.shared.access  // vx44, see keyAccess's declaration above
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Also refresh on reactivate, so the notice goes away after a grant without
            // closing and reopening the panel.
            if AXIsProcessTrusted() { BrightnessKeyService.shared.start() }
            keyAccess = BrightnessKeyService.shared.access
        }
    }
}

// MARK: - DisplayRowView

struct DisplayRowView: View {
    @ObservedObject var display: DisplayInfo
    @EnvironmentObject var displayManager: DisplayManager
    @ObservedObject private var settings = SettingsService.shared
    @ObservedObject private var toggleService = PhysicalDisplayToggleService.shared
    @ObservedObject private var errors = ConnectionErrors.shared
    @State private var isHovered: Bool = false
    @State private var busy = false

    let isExpanded: Bool
    /// The first display row reads "Crisp · <display>": the panel's title, on the same line.
    var showsAppName = false
    /// Set on the first row only: it ends with the Expand All / Fold All button (FoldAllButton).
    var foldAllState: PanelSectionState?
    let onToggleExpand: () -> Void

    /// Same rule as the Disconnect row: never offered for the last viewable screen.
    private var showsSwitch: Bool {
        settings.showConnectionSwitches && toggleService.isSupported
            && !toggleService.wouldLeaveNoActiveDisplay(display.displayID)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row
            if let msg = errors.messages[display.displayUUID] {
                Text(msg)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 4)
            }
        }
    }

    private var row: some View {
        // Native Display panel style: bold name, gray subtitle, chevron, no icon chip.
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                title
                    .lineLimit(1)
                    .truncationMode(.tail)
                if !settings.showResolutionSlider, let mode = display.currentDisplayMode {
                    Text(mode.resolutionString)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            // Hold the space; the live controls are the overlay below.
            if showsSwitch {
                connectionSwitch.hidden()
            }
            if let foldAllState {
                FoldAllButton(state: foldAllState).hidden()
            }
            // No chevron: the lip at the bottom of the section opens it.
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        // Keep .contentShape after the padding, so the clickable area matches the full
        // padded row like the hover highlight: before the padding, the highlighted edge does not click.
        .contentShape(Rectangle())
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation else { return }
            onToggleExpand()
        }
        .menuRowHover(isHovered)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button {
                SystemSettingsLink.openDisplays()
            } label: {
                Label("Open in System Settings", systemImage: "display")
            }

            Divider()

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(display.name, forType: .string)
            } label: {
                Label("Copy Display Name", systemImage: "doc.on.doc")
            }
        }
        .accessibilityLabel(Text(verbatim: String(localized: "Display: \(display.name)") + "\(display.isMain ? NSLocalizedString(", main display", comment: "") : "")\(isExpanded ? NSLocalizedString(", expanded", comment: "") : NSLocalizedString(", collapsed", comment: ""))"))
        .accessibilityHint("Click to expand the control panel")
        .accessibilityAddTraits(.isButton)
        // Laid over the row so the row's tap and VoiceOver label do not reach the switch or
        // the fold button.
        .overlay(alignment: .trailing) {
            HStack {
                if showsSwitch { connectionSwitch }
                if let foldAllState { FoldAllButton(state: foldAllState) }
            }
            .padding(.trailing, foldAllState == nil ? 14 : 10)
        }
    }

    private var title: Text {
        var name = AttributedString(display.name)
        name.font = .body.weight(.semibold)
        guard showsAppName else { return Text(name) }
        var app = AttributedString("Crisp")
        app.font = .body.weight(.semibold)
        var dot = AttributedString(" · ")
        dot.foregroundColor = .secondary
        return Text(app + dot + name)
    }

    private var connectionSwitch: some View {
        Toggle(isOn: Binding(get: { !busy }, set: { if !$0 { disconnect() } })) {
            Text(verbatim: display.name)
        }
        .labelsHidden()
        .toggleStyle(.switch)
        .controlSize(.regular)
        .disabled(busy)
    }

    private func disconnect() {
        guard PanelOpenGuard.allowsActivation, !busy else { return }
        busy = true
        errors.clear(display.displayUUID)
        Task { @MainActor in
            let result = await toggleService.disconnect(display)
            displayManager.refreshDisplays()
            if case .failure(let err) = result { errors.show(err.description, for: display.displayUUID) }
            busy = false
        }
    }
}
