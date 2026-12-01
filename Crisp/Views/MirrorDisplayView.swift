import SwiftUI
import AppKit

// Mirror Display: make this display show the same picture as another one, or stop.
// Uses MirrorService (CGConfigureDisplayMirrorOfDisplay, session-only, so a restart or
// System Settings undoes it too).

/// Which displays the Mirror rows offer. Physical displays only: Crisp's virtual screens
/// have their own lifecycle, and a panel Crisp already mirrors for beyond-cap HiDPI
/// (MirroredModeService) must not be re-pointed from here.
@MainActor
enum MirrorOptions {
    static func physical(_ displays: [DisplayInfo]) -> [DisplayInfo] {
        displays.filter { !VirtualDisplayService.shared.isVirtualDisplay($0.displayID) }
    }

    static func isOffered(_ display: DisplayInfo, among displays: [DisplayInfo]) -> Bool {
        !VirtualDisplayService.shared.isVirtualDisplay(display.displayID)
            && !MirroredModeService.shared.isActive(for: display.displayID)
            && physical(displays).count > 1
    }

    /// Displays this one can copy: any other physical display not itself a copy.
    static func sources(for display: DisplayInfo, among displays: [DisplayInfo]) -> [DisplayInfo] {
        physical(displays).filter {
            $0.displayID != display.displayID
                && MirrorService.shared.mirrorSource(for: $0.displayID) == nil
                && !MirroredModeService.shared.isActive(for: $0.displayID)
        }
    }

    /// Displays currently showing this one's picture.
    static func targets(of display: DisplayInfo, among displays: [DisplayInfo]) -> [DisplayInfo] {
        physical(displays).filter { MirrorService.shared.mirrorSource(for: $0.displayID) == display.displayID }
    }
}

/// Mirror Display header row; its subtitle says what this display shows now.
struct MirrorHeadBlock: View {
    @ObservedObject var display: DisplayInfo
    @ObservedObject var state: PanelSectionState
    @EnvironmentObject private var displayManager: DisplayManager
    /// Bumped on screen changes: mirroring state lives in CoreGraphics, not in a model.
    @State private var tick = 0

    var body: some View {
        _ = tick
        return Group {
            if MirrorOptions.isOffered(display, among: displayManager.displays) {
                ExpandableRow(
                    icon: "rectangle.on.rectangle.angled",
                    iconActive: MirrorService.shared.mirrorSource(for: display.displayID) != nil,
                    label: "Mirror Display",
                    subtitle: subtitle,
                    isExpanded: state.openBinding(\.mirrorOpenIDs, display.displayID)
                )
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            tick += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: .crispPanelDidOpen)) { _ in tick += 1 }
    }

    private var subtitle: String {
        let displays = displayManager.displays
        if let source = MirrorService.shared.mirrorSource(for: display.displayID) {
            let name = displays.first { $0.displayID == source }?.name ?? String(localized: "another display")
            return String(localized: "Same as \(name)")
        }
        let targets = MirrorOptions.targets(of: display, among: displays)
        if !targets.isEmpty {
            return String(localized: "Shown on \(targets.map(\.name).joined(separator: ", "))")
        }
        return String(localized: "Off")
    }
}

/// The choices under Mirror Display: Off, one row per display to copy, and a Stop row for
/// each display currently copying this one.
struct MirrorListBlock: View {
    let display: DisplayInfo
    @ObservedObject var state: PanelSectionState
    @EnvironmentObject private var displayManager: DisplayManager
    @State private var tick = 0
    @State private var pendingID: CGDirectDisplayID?
    @State private var errorMessage: String?

    var body: some View {
        _ = tick
        let id = display.displayID
        let displays = displayManager.displays
        let source = MirrorService.shared.mirrorSource(for: id)
        return VStack(alignment: .leading, spacing: 0) {
            if MirrorOptions.isOffered(display, among: displays) {
                CheckmarkRow(label: String(localized: "Off"), isSelected: source == nil,
                             isPending: pendingID == id) {
                    run(pending: id) { await MirrorService.shared.disableMirror(displayID: id) }
                }
                ForEach(MirrorOptions.sources(for: display, among: displays)) { other in
                    CheckmarkRow(label: String(localized: "Same as \(other.name)"),
                                 isSelected: source == other.displayID,
                                 isPending: pendingID == other.displayID) {
                        run(pending: other.displayID) {
                            await MirrorService.shared.enableMirror(source: other.displayID, target: id)
                        }
                    }
                }
                ForEach(MirrorOptions.targets(of: display, among: displays)) { target in
                    CheckmarkRow(label: String(localized: "Stop mirroring on \(target.name)"),
                                 isSelected: false, isPending: pendingID == target.displayID) {
                        run(pending: target.displayID) {
                            await MirrorService.shared.disableMirror(displayID: target.displayID)
                        }
                    }
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundColor(.red)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 2)
                }
            }
        }
        .padding(.bottom, 2)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            tick += 1
        }
    }

    /// One mirroring change at a time; closes the list on success, like the other pickers.
    private func run(pending: CGDirectDisplayID, _ change: @escaping @MainActor () async -> Bool) {
        guard pendingID == nil else { return }
        pendingID = pending
        errorMessage = nil
        Task { @MainActor in
            let ok = await change()
            pendingID = nil
            tick += 1
            if ok {
                withAnimation(.panelResize) { _ = state.mirrorOpenIDs.remove(display.displayID) }
            } else {
                errorMessage = String(localized: "Mirroring could not be changed, please try again")
            }
        }
    }
}

/// Opens System Settings > Displays.
struct DisplaySettingsRow: View {
    @State private var isHovered = false

    var body: some View {
        HStack {
            MenuItemIcon(systemName: "gearshape.fill", active: false)
            Text("Display Settings…")
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .menuRowHover(isHovered)
        .onHover { isHovered = $0 }
        .contentShape(Rectangle())
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation,
                  let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings") else { return }
            NSWorkspace.shared.open(url)
        }
        .accessibilityAddTraits(.isButton)
    }
}
