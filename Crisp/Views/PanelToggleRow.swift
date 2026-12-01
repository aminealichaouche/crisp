import SwiftUI

/// A row that turns something on or off, in the Wakeful menu's style: no switch. A 22 pt
/// circle carries the state, blue when on and grey when off, and the whole row is the
/// control, with the panel's hover highlight. Switches stay only on display header rows.
struct PanelToggleRow: View {
    let icon: String
    let title: Text
    let detail: Text?
    let isOn: Bool
    let disabled: Bool
    /// A spinner on the right while the change it started is still running.
    let busy: Bool
    let action: () -> Void
    @State private var isHovered = false

    init(icon: String, title: LocalizedStringKey, detail: Text? = nil, isOn: Bool,
         disabled: Bool = false, busy: Bool = false, action: @escaping () -> Void) {
        self.init(icon: icon, titleText: Text(title), detail: detail, isOn: isOn,
                  disabled: disabled, busy: busy, action: action)
    }

    /// For a name the user typed (a virtual display's), shown as is.
    init(icon: String, verbatim title: String, detail: Text? = nil, isOn: Bool,
         disabled: Bool = false, busy: Bool = false, action: @escaping () -> Void) {
        self.init(icon: icon, titleText: Text(verbatim: title), detail: detail, isOn: isOn,
                  disabled: disabled, busy: busy, action: action)
    }

    private init(icon: String, titleText: Text, detail: Text?, isOn: Bool,
                 disabled: Bool, busy: Bool, action: @escaping () -> Void) {
        self.icon = icon
        self.title = titleText
        self.detail = detail
        self.isOn = isOn
        self.disabled = disabled
        self.busy = busy
        self.action = action
    }

    var body: some View {
        HStack(alignment: detail == nil ? .center : .top, spacing: 8) {
            ToggleChip(systemName: icon, isOn: isOn)
            VStack(alignment: .leading, spacing: 1) {
                title
                    .font(.body)
                    .lineLimit(2)
                    .frame(minHeight: 22, alignment: .leading)
                if let detail {
                    detail
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            if busy {
                ProgressView()
                    .scaleEffect(0.6)
                    .frame(width: 16, height: 16)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, detail == nil ? 2 : 3)
        .opacity(disabled ? 0.45 : 1)
        .menuRowHover(isHovered && !disabled)
        .contentShape(Rectangle())
        .onTapGesture {
            guard PanelOpenGuard.allowsActivation, !disabled, !busy else { return }
            action()
        }
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? Text("On") : Text("Off"))
    }
}

/// The state circle of a PanelToggleRow: the accent color on, a grey disc off (the Wakeful
/// menu's colors). Navigation rows keep MenuItemIcon's bare glyph instead.
struct ToggleChip: View {
    let systemName: String
    let isOn: Bool

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(isOn ? Color.white : Color.primary)
            .frame(width: 22, height: 22)
            .background(Circle().fill(isOn ? Color.accentColor : Color.primary.opacity(0.12)))
            .animation(.panelResize, value: isOn)
            .accessibilityHidden(true)
    }
}
