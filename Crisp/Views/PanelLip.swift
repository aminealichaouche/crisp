import SwiftUI
import AppKit

// The panel's open/close affordances: a lip under each section, a pill heading for the
// Tools and Settings sections, and the footer's round buttons that open them.

/// A wide flat chevron under a section that opens or closes it: down while closed, up in
/// a faint capsule while open.
struct PanelLip: View {
    let isExpanded: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Image(systemName: isExpanded ? "chevron.compact.up" : "chevron.compact.down")
            .font(.system(size: 20, weight: .medium))
            .foregroundColor(.secondary)
            .frame(width: 112, height: 20)
            .background(
                Capsule().fill(Color.primary.opacity(isHovered ? 0.14 : (isExpanded ? 0.08 : 0)))
            )
            .contentShape(Capsule())
            .onHover { isHovered = $0 }
            .onTapGesture {
                guard PanelOpenGuard.allowsActivation else { return }
                withAnimation(.panelResize) { action() }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 2)
            .accessibilityLabel(isExpanded ? "Collapse" : "Expand")
            .accessibilityAddTraits(.isButton)
    }
}

/// The lip that ends a display section and opens its options.
struct DisplayLipBlock: View {
    let display: DisplayInfo
    @ObservedObject var state: PanelSectionState

    var body: some View {
        let id = display.displayID
        PanelLip(isExpanded: state.expandedDisplayIDs.contains(id)) {
            if state.expandedDisplayIDs.contains(id) {
                state.expandedDisplayIDs.remove(id)
            } else {
                state.expandedDisplayIDs.insert(id)
            }
        }
    }
}

/// Heading of a section the footer opened (Tools, Settings): a rounded pill with the
/// button's glyph. Clicking it closes the section.
struct PanelSectionPill: View {
    let icon: String
    let title: LocalizedStringKey
    let close: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.primary)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.primary.opacity(0.14)))
                .accessibilityHidden(true)
            Text(title)
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(Color.primary.opacity(isHovered ? 0.12 : 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation else { return }
            withAnimation(.panelResize) { close() }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Click to close this section")
    }
}

/// Quit, the last row of Tools.
struct QuitRow: View {
    @State private var isHovered = false

    var body: some View {
        HStack {
            MenuItemIcon(systemName: "xmark.square", active: false)
            Text("Quit Crisp")
                .font(.body)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .menuRowHover(isHovered)
        .contentShape(Rectangle())
        .onTapGesture { NSApplication.shared.terminate(nil) }
        .onHover { isHovered = $0 }
        .accessibilityAddTraits(.isButton)
    }
}

/// One round footer button; tinted while its section is open.
private struct FooterCircleButton: View {
    let systemName: String
    let label: LocalizedStringKey
    let isOn: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundColor(.primary)
            .frame(width: 28, height: 28)
            .background(Circle().fill(Color.primary.opacity(isOn ? 0.22 : (isHovered ? 0.16 : 0.09))))
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            .contentShape(Circle())
            .onHover { isHovered = $0 }
            .onTapGesture {
                guard PanelOpenGuard.allowsActivation else { return }
                withAnimation(.panelResize) { action() }
            }
            .accessibilityLabel(Text(label))
            .accessibilityAddTraits(.isButton)
    }
}

/// Fixed footer: the gear opens Settings, the three dots open Tools.
struct PanelFooterBlock: View {
    @ObservedObject var state: PanelSectionState

    var body: some View {
        HStack(spacing: 8) {
            Spacer()
            FooterCircleButton(systemName: "gearshape", label: "Settings", isOn: state.showSettings) {
                state.showSettings.toggle()
            }
            FooterCircleButton(systemName: "ellipsis", label: "Tools", isOn: state.showTools) {
                state.showTools.toggle()
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }
}
