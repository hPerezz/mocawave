import AVFoundation
import Combine
import SwiftUI

/// Label, year and album, as the file carries them or as the stores told the labels engine.
nonisolated struct DJReleaseFacts: Equatable, Sendable {
    var label: String?
    var year: String?
    var album: String?

    static func clean(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        // Where a file was downloaded is not who released it.
        let web = text.range(of: #"www\.|https?:|\.(com|net|org|club|info|ru|me|io|fm|co|vip|xyz)\b|^beatport$|^not? (on|no) label"#, options: [.regularExpression, .caseInsensitive]) != nil
        return web ? nil : text
    }

    static func year(_ text: String?) -> String? {
        text.flatMap { $0.range(of: #"(19|20)\d{2}"#, options: .regularExpression).map { String(text![$0]) } }
    }

    static func read(_ url: URL) async -> DJReleaseFacts {
        var facts = DJReleaseFacts()
        for item in (try? await AVURLAsset(url: url).load(.metadata)) ?? [] {
            guard let id = item.identifier?.rawValue.lowercased() else { continue }
            func ends(_ names: [String]) -> Bool { names.contains { id.hasSuffix("/" + $0) } }
            if facts.label == nil, ends(["tpub", "label", "organization", "publisher"]) { facts.label = clean(try? await item.load(.stringValue)) }
            if facts.year == nil, ends(["tdrc", "tyer", "tdrl", "tdor", "date", "year", "%a9day"]) { facts.year = year(try? await item.load(.stringValue)) }
            if facts.album == nil, ends(["talb", "album", "%a9alb"]) { facts.album = clean(try? await item.load(.stringValue)) }
        }
        return facts
    }
}

actor DJReleaseShelf {
    static let shared = DJReleaseShelf()
    private var known: [URL: DJReleaseFacts] = [:]

    func facts(_ url: URL) async -> DJReleaseFacts {
        if let facts = known[url] { return facts }
        var facts = await DJReleaseFacts.read(url)
        if facts.label == nil || facts.year == nil, let labels = await TrackInfoClient.shared.known(url)?.labels {
            facts.label = facts.label ?? DJReleaseFacts.clean(labels.label?.value.description)
            facts.year = facts.year ?? DJReleaseFacts.year(labels.year?.value.description)
        }
        known[url] = facts
        return facts
    }
}

/// Which track of the list the pointer rests on. Rows report to it and only the card watches it, so moving the pointer
/// redraws nothing else.
@MainActor final class DJPeek: ObservableObject {
    struct Spot: Equatable {
        let url: URL
        /// The row, in the coordinates of the window.
        let row: CGRect
    }
    @Published private(set) var shown: Spot?
    private var over: URL?
    private var task: Task<Void, Never>?
    private var monitor: Any?
    /// Passing by opens nothing. Once a card is open the next one comes sooner.
    static var rest = 0.5, next = 0.12

    nonisolated deinit {}

    func enter(_ url: URL, row: @escaping () -> CGRect?) {
        over = url
        // Any other gesture is about the list, not about reading.
        if monitor == nil {
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .scrollWheel, .keyDown]) { [weak self] event in
                self?.close()
                return event
            }
        }
        after(shown == nil ? Self.rest : Self.next) { $0.shown = row().map { Spot(url: url, row: $0) } }
    }

    func leave(_ url: URL) {
        guard over == url else { return }
        over = nil
        after(0.1) { $0.close() }
    }

    func close() {
        task?.cancel()
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if shown != nil { shown = nil }
    }

    private func after(_ seconds: Double, _ change: @escaping (DJPeek) -> Void) {
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if let self, !Task.isCancelled { change(self) }
        }
    }
}

extension View {
    /// Tells the card when the pointer rests on this row.
    func peeks(_ url: URL, _ peek: DJPeek) -> some View { modifier(DJPeekRow(url: url, peek: peek)) }
}

private struct DJPeekRow: ViewModifier {
    let url: URL
    let peek: DJPeek

    func body(content: Content) -> some View { content.background(DJPeekSpot(url: url, peek: peek)) }
}

/// Only while its window has the keyboard: never under a sheet or an open menu.
struct DJPeekSpot: NSViewRepresentable {
    let url: URL
    let peek: DJPeek

    func makeNSView(context: Context) -> Spot { Spot() }
    func updateNSView(_ view: Spot, context: Context) { (view.url, view.peek) = (url, peek) }
    static func dismantleNSView(_ view: Spot, coordinator: ()) { if let url = view.url { view.peek?.leave(url) } }

    final class Spot: NSView {
        var url: URL?
        weak var peek: DJPeek?

        nonisolated deinit {}

        /// Without clipping, macOS 14 and later count what is around the row as part of it.
        override init(frame: NSRect) {
            super.init(frame: frame)
            clipsToBounds = true
        }

        required init?(coder: NSCoder) { nil }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
        }

        override func mouseEntered(with event: NSEvent) {
            guard let url else { return }
            peek?.enter(url) { [weak self] in self.flatMap { view in view.window.map { _ in view.convert(view.bounds, to: nil) } } }
        }

        override func mouseExited(with event: NSEvent) { if let url { peek?.leave(url) } }
    }
}

/// The card, over the list and right under its row. The pointer goes through it, so it is never in the way.
struct DJPeekLayer: View {
    @ObservedObject var peek: DJPeek
    @ObservedObject var session: DJBrowserSession
    @State private var spot = DJPointerSpot()

    var body: some View {
        GeometryReader { room in
            ZStack {
                spot
                if let shown = peek.shown, let box = spot.frame {
                    let top = box.maxY - shown.row.minY, above = top > room.size.height * 0.55
                    DJTrackCard(session: session, url: shown.url)
                        .frame(width: min(540, room.size.width - 36))
                        .padding(.leading, 18)
                        .padding(above ? .bottom : .top, above ? room.size.height - (box.maxY - shown.row.maxY) + 2 : top + 2)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: above ? .bottomLeading : .topLeading)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: peek.shown)
        }
        .allowsHitTesting(false)
        .onDisappear { peek.close() }
    }
}

/// Everything known about a track, once.
struct DJTrackCard: View {
    @ObservedObject var session: DJBrowserSession
    let url: URL
    @State private var facts: DJReleaseFacts?

    private var signals: DJSignalQueue { session.signals }
    private var info: DJTrackMetadata? { session.queue.results[url] }

    private var sound: String {
        let tags = signals.tags(url, info), levels = signals.sounds[url] == nil ? [] : ["Groovy", "Vocal", "Instrumental"]
        var seen = Set<String>()
        return ((signals.heard[url]?.traits ?? []) + tags.moods + tags.sounds + tags.moments).filter { !levels.contains($0) && seen.insert($0.lowercased()).inserted }.joined(separator: " · ")
    }

    private var genre: String {
        let genres = signals.tags(url, info).genres.joined(separator: " · ")
        return genres.isEmpty ? DJGenre.resolve(info?.fileGenre, url, profile: info?.profile).label ?? "" : genres
    }

    private var file: String { [signals.files[url]?.format, signals.files[url]?.kbps.map { "\($0) kbps" }, url.deletingLastPathComponent().lastPathComponent].compactMap { $0 }.joined(separator: " · ") }

    private var places: String { session.sets.sets.filter { $0.order.map(session.shown).contains(session.shown(url)) }.map(\.name).joined(separator: " · ") }

    private var energy: DJLevel? {
        signals.energy(url, info).map { DJLevel(name: "Energy", value: min(5, max(1, Int((Double($0.tenths) / 2).rounded(.up)))), about: "") }
    }

    var body: some View {
        let levels = [energy].compactMap { $0 } + DJSound.levels(signals.sounds[url], low: signals.loudness[url]?.low)
        VStack(alignment: .leading, spacing: 10) {
            if let about = signals.heard[url]?.about ?? info?.profile?.explanation, !about.isEmpty {
                Text(about).font(.system(size: 13)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            HStack(alignment: .top, spacing: 24) {
                VStack(alignment: .leading, spacing: 5) {
                    line("Genre", genre)
                    line("Label", facts?.label ?? (facts == nil ? "…" : "—"))
                    line("Release", [facts?.year, facts?.album].compactMap { $0 }.joined(separator: " · "))
                    line("Sound", sound, lines: 3)
                    line("Comment", signals.opinion(url)?.comment ?? "", lines: 2)
                    line("Goes with", session.partners(url).map(session.title).joined(separator: " · "), lines: 2)
                    line("In sets", places)
                    line("File", file)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !levels.isEmpty { VStack(spacing: 2) { ForEach(levels) { DJLevelRow(level: $0) } }.frame(width: 176) }
            }
        }
        .font(.system(size: 12))
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)).shadow(color: .black.opacity(0.3), radius: 14, y: 6))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
        .task(id: url) {
            facts = nil
            facts = await DJReleaseShelf.shared.facts(url)
        }
    }

    @ViewBuilder private func line(_ name: LocalizedStringKey, _ text: String, lines: Int = 1) -> some View {
        if !text.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(name).foregroundStyle(.secondary).lineLimit(1).frame(width: 84, alignment: .leading)
                Text(verbatim: text).lineLimit(lines).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
