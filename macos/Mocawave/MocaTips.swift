import AppKit
import SwiftUI

/// The words shown when the pointer rests on something. The app draws them itself: SwiftUI's own `help` brings the app
/// down when its view goes away under the pointer while the window changes size, as closing the stems panel does.
@MainActor
final class MocaTips {
    nonisolated deinit {}
    static let shared = MocaTips()

    private var owner: UUID?
    private var waiting: Task<Void, Never>?
    private var panel: NSPanel?
    private var watch: Any?
    var isShown: Bool { panel?.isVisible == true }

    /// Something of ours is over the place under the pointer, as a panel that was opened from it. What is behind keeps
    /// noticing the pointer, and its words would cover the panel.
    static func covered(_ window: NSWindow?, at mouse: NSPoint = NSEvent.mouseLocation) -> Bool {
        guard let window, let order = NSWindow.windowNumbers(options: []) else { return false }
        for number in order {
            guard let front = NSApp.window(withWindowNumber: number.intValue) else { continue }
            if front === window { return false }
            if !front.ignoresMouseEvents, front.frame.contains(mouse) { return true }
        }
        return false
    }

    func enter(_ id: UUID, _ text: Text, in window: NSWindow? = nil) {
        guard !Self.covered(window) else { return }
        leave()
        owner = id
        waiting = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled, let self, self.owner == id, !Self.covered(window) else { return }
            self.show(text)
        }
    }

    /// Only the one it belongs to takes it away: the pointer may already be on the next.
    func leave(_ id: UUID? = nil) {
        guard id == nil || id == owner else { return }
        waiting?.cancel()
        (owner, waiting) = (nil, nil)
        panel?.orderOut(nil)
        if let watch { NSEvent.removeMonitor(watch) }
        watch = nil
    }

    func show(_ text: Text, at mouse: NSPoint = NSEvent.mouseLocation) {
        var host = NSHostingView(rootView: Words(text: text, width: nil))
        if host.fittingSize.width > Words.widest { host = NSHostingView(rootView: Words(text: text, width: Words.widest)) }
        let size = host.fittingSize
        guard size.width > 14 else { return }
        let panel = panel ?? {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.level = .popUpMenu
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.ignoresMouseEvents = true
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            return panel
        }()
        self.panel = panel
        panel.contentView = host
        let screen = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? .main)?.visibleFrame ?? .zero
        let below = mouse.y - 20 - size.height
        let spot = NSPoint(x: max(screen.minX, min(mouse.x, screen.maxX - size.width)), y: below < screen.minY ? mouse.y + 8 : below)
        panel.setFrame(NSRect(origin: spot, size: size), display: true)
        panel.orderFrontRegardless()
        if watch == nil {
            watch = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { event in
                MainActor.assumeIsolated { MocaTips.shared.leave() }
                return event
            }
        }
    }

    private struct Words: View {
        static let widest: CGFloat = 280
        let text: Text
        let width: CGFloat?
        var body: some View {
            text.font(.system(size: 11)).fixedSize(horizontal: width == nil, vertical: true).frame(width: width, alignment: .leading)
                .padding(.horizontal, 7).padding(.vertical, 4)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.12), lineWidth: 1))
        }
    }
}

private struct MocaTip: ViewModifier {
    let text: Text
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onHover { inside in if inside { MocaTips.shared.enter(id, text, in: NSApp.currentEvent?.window) } else { MocaTips.shared.leave(id) } }
            .onDisappear { MocaTips.shared.leave(id) }
            .accessibilityHint(text)
    }
}

/// Use these, never SwiftUI's `help`.
extension View {
    func tip(_ text: Text) -> some View { modifier(MocaTip(text: text)) }
    func tip(_ key: LocalizedStringKey) -> some View { tip(Text(key)) }
    @_disfavoredOverload func tip<S: StringProtocol>(_ text: S) -> some View { tip(Text(text)) }
}
