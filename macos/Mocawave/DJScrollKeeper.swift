import AppKit
import SwiftUI

/// How far each list was scrolled. The library is built anew every time the artist comes back from Analyze, so it is kept outside it.
final class DJScrollPlaces {
    nonisolated deinit {}

    fileprivate var offsets: [AnyHashable: CGFloat] = [:]
}

/// Behind the content of a `ScrollView`: puts it back where it was the last time this `key` was on screen.
struct DJScrollKeeper: NSViewRepresentable {
    let places: DJScrollPlaces
    let key: AnyHashable
    /// Something else is about to choose the place, such as a track that was just added.
    var yields = false

    func makeNSView(context: Context) -> Keeper {
        let view = Keeper(places: places)
        view.show(key, yields: yields)
        return view
    }
    func updateNSView(_ view: Keeper, context: Context) { view.show(key, yields: yields) }

    final class Keeper: NSView {
        private let places: DJScrollPlaces
        private var key: AnyHashable?
        /// Where to go. Nothing is remembered until it got there: a list still filling up is not where the artist left it.
        private var goal: CGFloat?
        private var patience = Date.distantPast
        private weak var clip: NSClipView?
        private var watching: [NSObjectProtocol] = []

        init(places: DJScrollPlaces) {
            self.places = places
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func show(_ key: AnyHashable, yields: Bool) {
            if yields { goal = nil }
            guard key != self.key else { return }
            // The first list of a new view opens at the top by itself; another list in the same view would keep its place.
            let fresh = self.key == nil
            self.key = key
            goal = yields ? nil : places.offsets[key] ?? (fresh ? nil : 0)
            patience = Date().addingTimeInterval(2)
            if clip != nil { DispatchQueue.main.async { [weak self] in self?.settle() } }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            watching.forEach(NotificationCenter.default.removeObserver)
            watching = []
            clip = nil
            guard window != nil else { return }
            patience = Date().addingTimeInterval(2)
            // The scroll view is complete once this pass is over.
            DispatchQueue.main.async { [weak self] in self?.watch() }
        }

        private func watch() {
            guard window != nil, clip == nil, let scroll = enclosingScrollView, let list = scroll.documentView else { return }
            clip = scroll.contentView
            scroll.contentView.postsBoundsChangedNotifications = true
            list.postsFrameChangedNotifications = true
            func on(_ name: Notification.Name, _ object: NSView, _ act: @escaping (Keeper) -> Void) {
                watching.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { act(self) } }
                })
            }
            on(NSView.boundsDidChangeNotification, scroll.contentView) { $0.remember() }
            on(NSView.frameDidChangeNotification, list) { keeper in
                if keeper.goal != nil { DispatchQueue.main.async { [weak keeper] in keeper?.settle() } }
            }
            // The artist's own hand wins.
            on(NSScrollView.willStartLiveScrollNotification, scroll) { $0.goal = nil }
            settle()
        }

        private func remember() {
            guard goal == nil, window != nil, let clip, clip.bounds.height > 0, let key else { return }
            places.offsets[key] = clip.bounds.minY
        }

        private func settle() {
            guard let goal, let clip, let list = clip.documentView, let scroll = clip.enclosingScrollView else { return }
            let most = max(0, list.frame.height - clip.bounds.height), late = Date() > patience
            let y = min(goal, most)
            if abs(clip.bounds.minY - y) > 0.5 {
                clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
                scroll.reflectScrolledClipView(clip)
            }
            // Rows that come on screen may still change the height, so it looks again until it holds.
            guard !late, y < goal - 0.5 || abs(clip.bounds.minY - goal) > 0.5 else { self.goal = nil; remember(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.settle() }
        }

        deinit { watching.forEach(NotificationCenter.default.removeObserver) }
    }
}
