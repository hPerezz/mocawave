import AppKit
import SwiftUI

/// Converts native scrolling deltas into fractions of one visible timeline page.
enum StemTimelineScroll {
    static func pages(horizontal: CGFloat, vertical: CGFloat, shift: Bool,
                      precise: Bool, width: CGFloat) -> Double? {
        guard width.isFinite, width > 0, horizontal.isFinite, vertical.isFinite else { return nil }
        let delta: CGFloat
        if shift {
            // AppKit may already remap Shift-wheel events onto the horizontal axis.
            delta = horizontal != 0 ? horizontal : vertical
        } else {
            guard abs(horizontal) > abs(vertical) else { return nil }
            delta = horizontal
        }
        guard delta != 0 else { return nil }
        // Precise deltas are points; traditional wheel deltas are measured in lines.
        return Double(-delta * (precise ? 1 : 10) / width)
    }

    static func pan(_ viewport: inout StemViewport, pages: Double) {
        viewport.pan(pages)
    }
}

private struct StemTimelineScrollSurface: NSViewRepresentable {
    @Binding var viewport: StemViewport
    let enabled: Bool

    func makeNSView(context: Context) -> Surface {
        Surface()
    }

    func updateNSView(_ view: Surface, context: Context) {
        view.viewport = enabled ? $viewport : nil
    }

    final class Surface: NSView {
        var viewport: Binding<StemViewport>?

        private func pages(for event: NSEvent) -> Double? {
            guard (viewport?.wrappedValue.scale ?? 1) > 1 else { return nil }
            return StemTimelineScroll.pages(horizontal: event.scrollingDeltaX,
                                            vertical: event.scrollingDeltaY,
                                            shift: event.modifierFlags.contains(.shift),
                                            precise: event.hasPreciseScrollingDeltas,
                                            width: bounds.width)
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            // Participate only in horizontal wheel dispatch. Clicks, drags and vertical
            // scrolling keep the underlying SwiftUI view's normal event routing.
            guard let event = NSApp.currentEvent, event.type == .scrollWheel,
                  pages(for: event) != nil else { return nil }
            return super.hitTest(point)
        }

        override func scrollWheel(with event: NSEvent) {
            guard let viewport, let pages = pages(for: event) else {
                super.scrollWheel(with: event)
                return
            }
            var next = viewport.wrappedValue
            StemTimelineScroll.pan(&next, pages: pages)
            if next != viewport.wrappedValue {
                viewport.wrappedValue = next
            }
        }
    }
}

extension View {
    func stemTimelineScroll(viewport: Binding<StemViewport>, leading: CGFloat, trailing: CGFloat, enabled: Bool = true) -> some View {
        overlay {
            StemTimelineScrollSurface(viewport: viewport, enabled: enabled)
                .padding(.leading, leading)
                .padding(.trailing, trailing)
                .accessibilityHidden(true)
        }
    }
}
