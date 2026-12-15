import SwiftUI
import AppKit

// "Welcome to Crisp": a few short pages shown once, at the first start (crisp.welcomeShown absent), after NX
// Library's welcome tour. ← → or Back / Next move between the pages (the dots show where, and take a click), Skip or
// Esc closes it. The last page sets up App Signing (CodeSigningService: Crisp relaunches signed and reopens here),
// then the brightness keys' Accessibility permission, which it notices by itself. The panel's Settings and
// Advanced Settings > General show it again.

enum Welcome {
    struct Line { let symbol: String; let text: String }
    struct Page { let small: String; let title: String; let lead: String; let lines: [Line] }

    static var pages: [Page] { [
        Page(small: "Welcome", title: "Welcome to Crisp",
             lead: "Every display control macOS hides, in one menu bar panel.", lines: [
                Line(symbol: "display", text: "Click the display icon in the menu bar to open Crisp"),
                Line(symbol: "sun.max.fill", text: "Each display has a brightness bar, in nits and percent"),
                Line(symbol: "arrow.up.backward.and.arrow.down.forward.square",
                     text: "And a resolution bar: drag it, let go, and the display switches")]),
        Page(small: "1 · Your displays", title: "Your displays",
             lead: "The lip under a display opens everything else it can do.", lines: [
                Line(symbol: "chevron.compact.down", text: "Resolution, refresh rate, rotation, color profile and HDR"),
                Line(symbol: "slider.horizontal.3", text: "Image adjustments: contrast, color temperature, gamma"),
                Line(symbol: "rectangle.on.rectangle.angled", text: "Mirror Display: show one display's picture on another"),
                Line(symbol: "rectangle.slash", text: "Disconnect a display without unplugging it, and bring it back")]),
        Page(small: "2 · Brightness", title: "Brightness",
             lead: "Control every display, including monitors macOS can't dim.", lines: [
                Line(symbol: "sun.max.circle.fill", text: "Extra Brightness: past 100% on XDR and HDR displays"),
                Line(symbol: "keyboard", text: "F1 and F2 continue into Extra Brightness, once the keys are allowed"),
                Line(symbol: "display.2", text: "External monitors follow the brightness keys, over DDC"),
                Line(symbol: "sun.min.fill", text: "Combined: one slider for every display, matched by nits")]),
        Page(small: "3 · Tools & Settings", title: "Tools & Settings",
             lead: "The two buttons at the bottom of the panel.", lines: [
                Line(symbol: "ellipsis.circle", text: "The three dots: Tools, such as virtual displays and arranging displays"),
                Line(symbol: "circle.lefthalf.filled", text: "Dark Mode, Night Shift and True Tone are in Tools too, with Quit"),
                Line(symbol: "gearshape", text: "The gear: nits, the resolution bar, syncing external brightness, Advanced Settings")]),
        Page(small: "4 · Set up", title: "Set up",
             lead: "Two steps, so the brightness keys work and keep working after each new build of Crisp.",
             lines: [])
    ] }

    static var lastPage: Int { pages.count - 1 }
}

struct WelcomeTour: View {
    let close: () -> Void
    let bringToFront: () -> Void
    @State private var page: Int
    @ObservedObject private var signing = CodeSigningService.shared
    @State private var keyAccess = BrightnessKeyService.shared.access
    private var keysAllowed: Bool { keyAccess == .full }
    private var splitPermissions: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }
    @State private var forward = true
    @State private var selected = 0
    @FocusState private var focused: Bool

    init(page: Int, close: @escaping () -> Void, bringToFront: @escaping () -> Void) {
        _page = State(initialValue: max(0, min(Welcome.lastPage, page)))
        self.close = close
        self.bringToFront = bringToFront
    }

    private var last: Bool { page == Welcome.lastPage }

    var body: some View {
        let current = Welcome.pages[page]
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(LocalizedStringKey(current.small))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !last {
                    Button("Skip") { close() }
                        .buttonStyle(.plain)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .help("Close the welcome (Settings shows it again)")
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text(LocalizedStringKey(current.title))
                    .font(.system(size: 28, weight: .bold))
                    .padding(.top, 4)
                Text(LocalizedStringKey(current.lead))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .padding(.top, 6)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 13) {
                    ForEach(Array(current.lines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: line.symbol)
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 24)
                            Text(LocalizedStringKey(line.text))
                                .font(.system(size: 14, weight: .medium))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.top, current.lines.isEmpty ? 0 : 20)
                if last { setupPart }
            }
            .id(page)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: forward ? 36 : -36)),
                                    removal: .opacity))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            pager
        }
        .padding(28)
        .frame(width: WelcomeWindowController.size.width, height: WelcomeWindowController.size.height)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear {
            focused = true
            signing.refresh()
        }
        .onKeyPress(.leftArrow) { go(-1); return .handled }
        .onKeyPress(.rightArrow) { go(1); return .handled }
        .onKeyPress(.upArrow) { moveSelection(-1); return .handled }
        .onKeyPress(.downArrow) { moveSelection(1); return .handled }
        .onKeyPress(.return) { confirm(); return .handled }
        .onKeyPress(.escape) { close(); return .handled }
        // On the setup page, notice the Accessibility grant by itself (no notification exists for it),
        // start the keys, and come back to the front to show it.
        .task(id: last) {
            guard last else { return }
            while !Task.isCancelled {
                // start() is idempotent; on macOS 27.3 only a live tap can tell full access apart.
                if !keysAllowed && AXIsProcessTrusted() { BrightnessKeyService.shared.start() }
                let access = BrightnessKeyService.shared.access
                if access != keyAccess && (access == .full || access == .pending) { bringToFront() }
                keyAccess = access
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    // MARK: - Pager

    private var pager: some View {
        HStack(spacing: 14) {
            HStack(spacing: 7) {
                ForEach(0..<Welcome.pages.count, id: \.self) { index in
                    Capsule()
                        .fill(index == page ? Color.accentColor : Color.primary.opacity(0.2))
                        .frame(width: index == page ? 20 : 7, height: 7)
                        .contentShape(Rectangle())
                        .onTapGesture { jump(to: index) }
                }
            }
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: page)
            Spacer()
            if page > 0 {
                Button("Back") { go(-1) }
                    .controlSize(.large)
            }
            if !last {
                Button("Next") { go(1) }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.top, 18)
    }

    private func go(_ delta: Int) {
        let target = page + delta
        guard target >= 0 else { return }
        guard target <= Welcome.lastPage else { close(); return }
        jump(to: target)
    }

    private func jump(to target: Int) {
        guard target != page else { return }
        forward = target > page
        selected = 0
        withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) { page = target }
    }

    // MARK: - Setup page

    private struct Row {
        let symbol: String
        let title: String
        let value: String
        var done = false
        var enabled = true
        let act: () -> Void
    }

    /// Signing first: a permission given before it would belong to the old, ad hoc signature.
    private var signingReady: Bool { signing.appSigned || !signing.isAvailable }

    private var rows: [Row] {
        var out: [Row] = []
        if signing.appSigned {
            out.append(Row(symbol: "checkmark.seal.fill", title: "App Signing", value: "Set up", done: true) {})
        } else if !signing.isAvailable {
            out.append(Row(symbol: "signature", title: "Set Up App Signing", value: "needs make install",
                           enabled: false) {})
        } else {
            out.append(Row(symbol: "signature", title: signing.busy == nil ? "Set Up App Signing" : "Setting Up…",
                           value: "password once", enabled: signing.busy == nil) {
                signing.setUp(resumeWelcomeAt: Welcome.lastPage)
            })
        }
        if keysAllowed {
            out.append(Row(symbol: "checkmark.circle.fill", title: "Brightness Keys", value: "Allowed", done: true) {})
        } else {
            out.append(Row(symbol: "keyboard", title: "Allow Brightness Keys",
                           value: signingReady ? "Accessibility" : "after App Signing", enabled: signingReady) {
                BrightnessKeyService.requestAccess()
            })
        }
        let finished = keysAllowed && signingReady
        out.append(Row(symbol: finished ? "play.fill" : "clock", title: finished ? "Start Using Crisp" : "Later",
                       value: finished ? "" : "set up from Settings") { close() })
        return out
    }

    @ViewBuilder
    private var setupPart: some View {
        let list = rows
        VStack(alignment: .leading, spacing: 4) {
            Group {
                if let busy = signing.busy {
                    Text(busy).foregroundStyle(.secondary)
                } else if let note = signing.note {
                    Text(note).foregroundStyle(.orange)
                } else if !signing.appSigned {
                    // swiftlint:disable:next line_length - localized literal, splitting would change its catalog key
                    Text("App Signing gives Crisp a signature of its own, made on this Mac, so macOS remembers the brightness keys' permission from one build to the next.")
                        .foregroundStyle(.secondary)
                } else if keyAccess == .limited {
                    // swiftlint:disable:next line_length - localized literal, splitting would change its catalog key
                    Text("Crisp was added with Choose Apps, which cannot reach the keys. In System & App Protection Override, remove Crisp with −, then add it again with Override System Protections.")
                        .foregroundStyle(.orange)
                } else if !keysAllowed && splitPermissions {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("1. Click +, then choose Crisp under Recently Requested.")
                        Text("2. Click Override System Protections, then OK on each row.")
                        Text("Choose Apps does not work for the keys.")
                    }
                    .foregroundStyle(.secondary)
                } else if !keysAllowed {
                    Text("Turn Crisp on in System Settings › Accessibility. Crisp notices by itself.")
                        .foregroundStyle(.secondary)
                } else {
                    Label("All set: the brightness keys reach every display, and F2 continues into Extra Brightness.",
                          systemImage: "checkmark.seal.fill")
                        .foregroundStyle(.green)
                }
            }
            .font(.system(size: 13, weight: .medium))
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 8)

            ForEach(Array(list.enumerated()), id: \.offset) { index, row in
                setupRow(row, selected: index == selected && row.enabled && !row.done)
                    .onHover { if $0 { selected = index } }
                    .onTapGesture {
                        guard row.enabled, !row.done else { return }
                        selected = index
                        row.act()
                    }
            }
        }
        .padding(.top, 18)
    }

    private func setupRow(_ row: Row, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: row.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(row.done ? Color.green : (selected ? Color.white : Color.primary))
                .frame(width: 24)
            Text(LocalizedStringKey(row.title))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(selected ? Color.white : Color.primary)
            Spacer(minLength: 12)
            if !row.value.isEmpty {
                Text(LocalizedStringKey(row.value))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Color.white.opacity(0.8) : Color.secondary)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
        .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.06)))
        .opacity(row.enabled || row.done ? 1 : 0.45)
        .contentShape(Capsule())
    }

    private func moveSelection(_ delta: Int) {
        guard last else { return }
        let actionable = rows.indices.filter { rows[$0].enabled && !rows[$0].done }
        guard !actionable.isEmpty else { return }
        let position = actionable.firstIndex(of: selected) ?? 0
        selected = actionable[(position + delta + actionable.count) % actionable.count]
    }

    private func confirm() {
        guard last else { go(1); return }
        let list = rows
        let index = list.indices.contains(selected) && list[selected].enabled && !list[selected].done
            ? selected
            : list.indices.first { list[$0].enabled && !list[$0].done }
        if let index { list[index].act() }
    }
}

// MARK: - Window

/// A borderless window that can still take the keyboard, for the arrow keys and Esc.
private final class WelcomeWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class WelcomeWindowController {
    static let shared = WelcomeWindowController()
    static let shownKey = "crisp.welcomeShown"
    /// Set before a relaunch for signing: the page to reopen on.
    static let resumeKey = "crisp.welcomeResumePage"
    static let size = NSSize(width: 560, height: 470)

    private var window: NSWindow?

    private init() {}

    /// At launch: back on the setup page after a signing relaunch, or page one on a first start.
    func showIfNeeded() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: Self.resumeKey) != nil {
            let page = defaults.integer(forKey: Self.resumeKey)
            defaults.removeObject(forKey: Self.resumeKey)
            show(page: page)
        } else if defaults.object(forKey: Self.shownKey) == nil {
            show(page: 0)
        }
    }

    func show(page: Int = 0) {
        window?.orderOut(nil)
        let frame = NSRect(origin: .zero, size: Self.size)
        let window = WelcomeWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        // Normal level: System Settings, opened for the permission, comes in front of it.
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let card = NSVisualEffectView(frame: frame)
        card.material = .popover
        card.blendingMode = .behindWindow
        card.state = .active
        card.maskImage = Self.roundedMask(radius: 22)
        let host = NSHostingView(rootView: WelcomeTour(
            page: page,
            close: { [weak self] in self?.close() },
            bringToFront: { [weak self] in self?.bringToFront() }
        ))
        host.frame = card.bounds
        host.autoresizingMask = [.width, .height]
        card.addSubview(host)
        window.contentView = card
        window.center()
        self.window = window
        bringToFront()
        window.invalidateShadow()
    }

    func close() {
        UserDefaults.standard.set(true, forKey: Self.shownKey)
        window?.orderOut(nil)
        window = nil
    }

    private func bringToFront() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }

    /// A stretchable rounded-rectangle mask, so the frosted card has rounded corners.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
