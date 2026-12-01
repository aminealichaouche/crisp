import SwiftUI

// The layout every per-display bar in the panel shares: a small title on the left with
// its live value on the right ("Brightness ... 185 nits · 69%"), and under it a glyph
// followed by the slider.

/// Title and value line over a panel slider. `accessory` sits right after the title
/// (the brightness bar's DDC/Software tag).
struct PanelSliderHeader<Accessory: View>: View {
    let title: LocalizedStringKey
    let value: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
            accessory
            Spacer(minLength: 8)
            Text(verbatim: value)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .font(.subheadline)
        .foregroundColor(.secondaryReadable)
        .lineLimit(1)
        // 14pt matches the display title above; the glyph column below sits at 12pt.
        .padding(.horizontal, 14)
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
    }
}

extension PanelSliderHeader where Accessory == EmptyView {
    init(title: LocalizedStringKey, value: String) {
        self.init(title: title, value: value) { EmptyView() }
    }
}

/// The glyph column at the leading edge of a panel slider.
struct PanelSliderGlyph: View {
    let systemName: String

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13))
            .foregroundColor(.secondary)
            .frame(width: 20)
            .accessibilityHidden(true)
    }
}

/// Control Center's slider size per OS version (docs/ui-notes.md).
extension View {
    func panelSliderSize() -> some View {
        controlSize(SystemLook.isMacOS27OrLater ? .regular : .small)
            // No keyboard focus, so no focus ring around the knob: the panel opened with
            // the first slider focused, and its ring drew artifacts over the glass.
            .focusable(false)
            .focusEffectDisabled()
    }
}
