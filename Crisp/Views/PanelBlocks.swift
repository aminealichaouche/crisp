import SwiftUI
import AppKit

// The panel's content, decomposed into split-canvas blocks: each block renders
// once at its natural size, and AppKit animates the clips and window instead
// of SwiftUI. See docs/panel-resize.md for the full architecture.

/// Section open/close state, lifted out of the view tree so both the SwiftUI
/// headers (chevrons, bindings) and the AppKit canvas (clip targets) share it.
@MainActor
final class PanelSectionState: ObservableObject {
    @Published var showTools = false
    @Published var showVirtualDisplays = false
    @Published var showArrangement = false
    @Published var showSettings = false
    @Published var expandedDisplayIDs: Set<CGDirectDisplayID> = []
    // Per-display dropdown sections, lifted out of view @State so each reveal
    // is its own canvas block (docs/panel-resize.md).
    @Published var resolutionOpenIDs: Set<CGDirectDisplayID> = []
    @Published var allResolutionsOpenIDs: Set<CGDirectDisplayID> = []
    @Published var refreshOpenIDs: Set<CGDirectDisplayID> = []
    @Published var rotationOpenIDs: Set<CGDirectDisplayID> = []
    @Published var profileOpenIDs: Set<CGDirectDisplayID> = []
    @Published var imageOpenIDs: Set<CGDirectDisplayID> = []
    @Published var inputOpenIDs: Set<CGDirectDisplayID> = []
    @Published var mirrorOpenIDs: Set<CGDirectDisplayID> = []
    /// Image Adjustment sections unlocked with their lock button. Emptied on every panel close
    /// (AppDelegate.closePanel), so the sliders are locked each time the menu opens.
    @Published var imageUnlockedIDs: Set<CGDirectDisplayID> = []

    /// Drop state for displays that disappeared (disconnect, reconfiguration).
    func retainDisplays(_ valid: Set<CGDirectDisplayID>) {
        imageUnlockedIDs.formIntersection(valid)
        expandedDisplayIDs.formIntersection(valid)
        resolutionOpenIDs.formIntersection(valid)
        allResolutionsOpenIDs.formIntersection(valid)
        refreshOpenIDs.formIntersection(valid)
        rotationOpenIDs.formIntersection(valid)
        profileOpenIDs.formIntersection(valid)
        imageOpenIDs.formIntersection(valid)
        inputOpenIDs.formIntersection(valid)
        mirrorOpenIDs.formIntersection(valid)
    }

    /// Fold All (FoldAllButton): every display section, every dropdown inside them, and the
    /// Settings and Tools sections. Expand All opens only the display sections.
    func foldAll() {
        expandedDisplayIDs = []
        resolutionOpenIDs = []
        allResolutionsOpenIDs = []
        refreshOpenIDs = []
        rotationOpenIDs = []
        profileOpenIDs = []
        imageOpenIDs = []
        inputOpenIDs = []
        mirrorOpenIDs = []
        showSettings = false
        showTools = false
        showVirtualDisplays = false
        showArrangement = false
    }

    /// Binding into one of the per-display sets, for ExpandableRow chevrons.
    func openBinding(
        _ keyPath: ReferenceWritableKeyPath<PanelSectionState, Set<CGDirectDisplayID>>,
        _ id: CGDirectDisplayID
    ) -> Binding<Bool> {
        Binding(
            get: { self[keyPath: keyPath].contains(id) },
            set: {
                if $0 { self[keyPath: keyPath].insert(id) } else { self[keyPath: keyPath].remove(id) }
            }
        )
    }
}

/// Wraps a block's content with the fixed panel width, natural-height sizing,
/// and the height reporter feeding the canvas.
struct BlockHost<Content: View>: View {
    let onHeight: (CGFloat) -> Void
    @ViewBuilder var content: Content

    var body: some View {
        // Report natural height; the canvas springs the clip to it.
        content
            .frame(width: 308)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
            // Top-glue: pin to .top so NSHostingView doesn't center a nested
            // curtain's shorter mid-reveal content (that drifts the top row).
            // Do not add .fixedSize: it defeats this fill.
            // Measured: see docs/ui-notes.md (PanelBlocks: BlockHost top-glue)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

/// An ExpandableRow bound to a PanelSectionState flag; observes the state so
/// the chevron re-renders when the flag flips.
struct ExpandableRowStateful: View {
    let icon: String
    var iconColor: Color = .blue
    var iconActive: Bool = true
    let label: String
    @ObservedObject var state: PanelSectionState
    let key: ReferenceWritableKeyPath<PanelSectionState, Bool>

    var body: some View {
        ExpandableRow(
            icon: icon,
            iconColor: iconColor,
            iconActive: iconActive,
            label: label,
            isExpanded: Binding(
                get: { state[keyPath: key] },
                set: { state[keyPath: key] = $0 }
            )
        )
    }
}

/// Display name row + inline brightness slider (the always-visible part of a
/// display section).
struct DisplayHeaderBlock: View {
    @ObservedObject var display: DisplayInfo
    /// Shared with the Resolution section, so the header's resolution bar and its slider agree.
    let modeController: DisplayModeController
    let isFirst: Bool
    @ObservedObject var state: PanelSectionState
    @ObservedObject private var settings = SettingsService.shared

    var body: some View {
        VStack(spacing: 0) {
            DisplayRowView(
                display: display,
                isExpanded: state.expandedDisplayIDs.contains(display.displayID),
                showsAppName: isFirst,
                foldAllState: isFirst ? state : nil,
                onToggleExpand: {
                    withAnimation(.panelResize) {
                        if state.expandedDisplayIDs.contains(display.displayID) {
                            state.expandedDisplayIDs.remove(display.displayID)
                        } else {
                            state.expandedDisplayIDs.insert(display.displayID)
                        }
                    }
                }
            )
            BrightnessSliderView(display: display, compact: true)
                .padding(.bottom, 4)

            ResolutionBarView(controller: modeController)

            // Speaker volume: shown only when DDC volume answered (#23) and
            // the setting is on; height changes flow through BlockHost.
            if settings.showVolumeSliders && display.volumeSupported {
                VolumeSliderView(display: display)
                    .padding(.bottom, 4)
            }
        }
        .padding(.top, isFirst ? 0 : 8)
    }
}

/// Saved and off by default; see EdgeCrossingService. Hidden with one
/// display, which has no shared edge.
struct EdgeCrossingRow: View {
    @ObservedObject private var settings = SettingsService.shared
    @EnvironmentObject private var displayManager: DisplayManager

    var body: some View {
        if displayManager.displays.count > 1 {
            toggle
        }
    }

    private var toggle: some View {
        PanelToggleRow(icon: "cursorarrow.motionlines", title: "Cross Unaligned Edges",
                       detail: Text("The pointer jumps to the nearest display where edges don't line up"),
                       isOn: settings.crossDisplayGaps) {
            settings.crossDisplayGaps.toggle()
        }
    }
}

