import AppKit
import Combine
import SwiftUI

/// A place in the set list: what is drawn there and where a track let go over it would land.
struct DJSetSpot: Equatable {
    var track: URL?
    let target: DJLiveSetView.Insertion
    let frame: CGRect
}

struct DJSetSpots: PreferenceKey {
    static let space = "DJSetList"
    static let defaultValue: [DJSetSpot] = []
    static func reduce(value: inout [DJSetSpot], nextValue: () -> [DJSetSpot]) { value += nextValue() }
}

extension View {
    /// Tells the list where this row is, so a carried track knows what is under it.
    func spot(_ target: DJLiveSetView.Insertion, track: URL? = nil) -> some View {
        background(GeometryReader { geometry in
            Color.clear.preference(key: DJSetSpots.self, value: [DJSetSpot(track: track, target: target, frame: geometry.frame(in: .named(DJSetSpots.space)))])
        })
    }
}

/// The track in hand. Only its card follows every move of the pointer; the list hears about it when the landing place changes.
@MainActor
final class DJSetCarry: ObservableObject {
    // Avoid the back-deployed isolated deinit trampoline on older macOS runtimes.
    nonisolated deinit {}

    @Published private(set) var point: CGPoint?
    var spots: [DJSetSpot] = []
    weak var anchor: NSView?
    private var timer: Timer?

    func track(at point: CGPoint) -> URL? { spots.first { $0.track != nil && $0.frame.contains(point) }?.track }

    /// Where it would land. Nil outside the list, so letting go there changes nothing.
    var target: DJLiveSetView.Insertion? {
        guard let point, let spot = spots.first(where: { $0.frame.contains(point) }), visible(point) else { return nil }
        if case .track(let url, _) = spot.target { return .track(url, after: point.y >= spot.frame.midY) }
        return spot.target
    }

    private var clip: NSClipView? { anchor?.enclosingScrollView?.contentView }

    private func visible(_ point: CGPoint) -> Bool {
        guard let clip else { return true }
        return point.y >= clip.bounds.minY && point.y <= clip.bounds.maxY
    }

    func move(to point: CGPoint, changed: @escaping () -> Void) {
        self.point = point
        guard timer == nil else { return }
        // Near an edge the list comes along, also while the pointer rests there.
        let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.follow() == true { changed() } }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func end() {
        timer?.invalidate()
        timer = nil
        point = nil
    }

    private func follow() -> Bool {
        guard let point, let clip, let list = clip.documentView, let scroll = clip.enclosingScrollView else { return false }
        let step = Self.step(at: point.y - clip.bounds.minY, height: clip.bounds.height)
        let y = min(max(0, clip.bounds.minY + step), max(0, list.frame.height - clip.bounds.height))
        let moved = y - clip.bounds.minY
        guard abs(moved) > 0.01 else { return false }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
        self.point = CGPoint(x: point.x, y: point.y + moved)
        return true
    }

    /// Points per frame: nothing in the middle, faster the closer to the edge.
    static func step(at y: CGFloat, height: CGFloat) -> CGFloat {
        let edge = min(44, height / 4)
        if y < edge { return -7 * min(1, (edge - y) / edge) }
        if y > height - edge { return 7 * min(1, (y - height + edge) / edge) }
        return 0
    }
}

/// Finds the scroll view the list lives in.
struct DJSetCarryAnchor: NSViewRepresentable {
    let carry: DJSetCarry
    func makeNSView(context: Context) -> NSView { let view = NSView(); carry.anchor = view; return view }
    func updateNSView(_ view: NSView, context: Context) { carry.anchor = view }
}

/// The track in hand, beside the pointer.
struct DJSetCarryCard: View {
    @ObservedObject var carry: DJSetCarry
    let url: URL?
    let title: String

    var body: some View {
        if let point = carry.point, let url {
            HStack(spacing: 8) {
                DJAlbumCover(url: url, size: 24)
                Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
            }
            .padding(.leading, 6).padding(.trailing, 12).frame(height: 34)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.18)))
            .shadow(color: .black.opacity(0.45), radius: 10, y: 4)
            .fixedSize()
            .offset(x: point.x + 14, y: point.y + 12)
            .allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}
