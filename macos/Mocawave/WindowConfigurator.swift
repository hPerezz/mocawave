import AppKit
import SwiftUI

struct WindowConfigurator: NSViewRepresentable {
    let configure: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                configure(window)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        // Don't reconfigure on every view update - only configure once in makeNSView
    }
}

extension View {
    func configureWindow(_ configure: @escaping (NSWindow) -> Void) -> some View {
        #if MOCA_SNAPSHOT
        self   // headless snapshot builds have no window to configure
        #else
        background(WindowConfigurator(configure: configure))
        #endif
    }
}

/// Slides the window from one height to another. Each view is laid out at its final height from the start, so the
/// window uncovers it like a drawer: nothing inside is measured again on the way, and the top edge stays where it is.
final class MocaWindowMotion {
    static let shared = MocaWindowMotion()
    private var timer: Timer?
    private var end: NSRect?

    // Avoid the back-deployed isolated deinit trampoline on older macOS runtimes.
    nonisolated deinit {}

    func stop() {
        timer?.invalidate()
        timer = nil
        end = nil
    }

    func move(_ window: NSWindow, to end: NSRect, in seconds: TimeInterval = MocaMotion.windowInDuration, done: @escaping () -> Void) {
        // Asked again on the way there: carry on.
        if timer != nil, self.end == end { return }
        stop()
        let start = window.frame
        guard seconds > 0, window.isVisible, abs(start.height - end.height) > 1 else {
            window.setFrame(end, display: true, animate: false)
            return done()
        }
        var spent: TimeInterval = 0, last: TimeInterval?
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self, weak window] timer in
            MainActor.assumeIsolated {
                guard let window else { return timer.invalidate() }
                // A slow frame delays the slide instead of making it jump.
                let now = CACurrentMediaTime()
                spent += min(now - (last ?? now), 1 / 30)
                last = now
                let part = min(1, spent / seconds)
                window.setFrame(Self.step(from: start, to: end, part: part, now: window.frame), display: true, animate: false)
                guard part >= 1 else { return }
                self?.stop()
                done()
            }
        }
        self.timer = timer
        self.end = end
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Whole points only, so the top edge never trembles.
    static func step(from start: NSRect, to end: NSRect, part: Double, now: NSRect) -> NSRect {
        let eased = 1 - pow(1 - part, 3)
        let top = (start.maxY + (end.maxY - start.maxY) * eased).rounded()
        let height = (start.height + (end.height - start.height) * eased).rounded()
        return NSRect(x: now.minX, y: top - height, width: now.width, height: height)
    }
}

extension View {
    /// Keeps a view at least this tall, hanging from the top, while the window around it is still growing,
    /// and lets it come in softly.
    func hangs(atLeast height: CGFloat) -> some View { modifier(MocaHanging(height: height)) }
}

private struct MocaHanging: ViewModifier {
    let height: CGFloat
    @State private var here = false

    func body(content: Content) -> some View {
        content
            .frame(minHeight: height, maxHeight: .infinity, alignment: .top)
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            .opacity(here ? 1 : 0)
            .onAppear { withAnimation(.easeOut(duration: 0.18)) { here = true } }
    }
}

/// The window a view is in, without keeping it alive.
final class MocaWindowBox {
    weak var window: NSWindow?
    nonisolated deinit {}
}
