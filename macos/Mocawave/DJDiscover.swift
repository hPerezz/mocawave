import AVFoundation
import Combine
import Foundation

/// The Discover screen, and the Suggested part of each set and playlist: music the DJ does not have, from what DJs play around the music they do have. Moca searches the
/// cloud (api/src/discover.py), so the chat and this screen share the same answers. Nothing is bought or downloaded.
@MainActor
final class DJDiscover: ObservableObject {
    nonisolated deinit {}

    enum Start: Hashable { case library, set(UUID), track(URL) }
    /// What counts most: the same sets, what was played right after, or other artists of those sets.
    enum Look: String, CaseIterable, Sendable { case vibe, after, artists }
    enum Answer: String, Sendable { case keep, pass, have, later = "not_now", undo }

    struct Row: Identifiable, Equatable {
        let id, artist, title: String
        /// nil in the favorites, which can hold tracks that came from a chat.
        var found: DJSetAgent.Fresh?
        var link: String?
        var said: Answer?
        /// How Moca knows the track.
        var name: [String: String] { found.map { ["id": $0.id] } ?? ["artist": artist, "title": title] }
    }

    /// As many as wait for an answer at a time.
    @Published private(set) var shown: Int
    init(shown: Int = 20) { self.shown = shown }
    /// Older than this, the list is asked for again when the screen opens.
    static let fresh: TimeInterval = 86400

    @Published private(set) var start = Start.library
    @Published private(set) var look = Look.vibe
    @Published private(set) var newArtists = false
    @Published var showsKept = false { didSet { opened = nil; hush() } }
    @Published private(set) var rows: [Row] = []
    @Published private(set) var kept: [Row] = []
    @Published private(set) var busy = false
    @Published private(set) var problem: DJSetAgent.Problem?
    /// How many of the tracks it started from are in the sets.
    @Published private(set) var known: Int?
    @Published private(set) var shop: [String: DJSetAgent.Shop] = [:]
    /// The row whose details are open.
    @Published var opened: String?
    /// The row whose preview is playing, and the one that waits for the shop to play.
    @Published private(set) var playing: String?
    @Published private(set) var fetching: String?

    /// The tracks a start stands for, from the library.
    var files: (Start) -> [[String: String]] = { _ in [] }
    /// The style of a set or playlist.
    var genres: (Start) -> [String] = { _ in [] }
    /// The files the list was made from. nil until it was asked for.
    @Published private(set) var basis: [String]?
    private var search: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var loaded = Date.distantPast
    private var player: AVPlayer?
    private var ended: NSObjectProtocol?
    private var last: String?

    /// Favorites stay where they are and do not take the place of one that waits for an answer.
    var visible: [Row] {
        if showsKept { return kept }
        var waiting = 0
        return Array(rows.prefix { row in
            if row.said != .keep { waiting += 1 }
            return waiting <= shown
        })
    }

    /// Nothing was asked for yet, so there is nothing to say about it.
    var untouched: Bool { loaded == .distantPast && problem == nil }

    // MARK: Finding

    func more() { shown += 10 }

    /// Back to before it was asked for.
    func clear() {
        search?.cancel()
        hush()
        rows = []; opened = nil; problem = nil; busy = false; basis = nil
    }

    func begin(_ start: Start) {
        if start != self.start { look = .vibe }
        self.start = start
        showsKept = false
        load()
    }

    func turn(look: Look? = nil, newArtists: Bool? = nil) {
        if let look { self.look = look }
        if let newArtists { self.newArtists = newArtists }
        load()
    }

    /// The screen came up: ask only when there is nothing recent.
    func appear() {
        if !busy, !rows.contains(where: { $0.said == nil }) || problem != nil || Date().timeIntervalSince(loaded) > Self.fresh { load() } else if !busy {
            refresh()
        }
    }

    /// Favorites also come from the chat, and from the suggestions of a set or playlist.
    func refresh() {
        guard !busy else { return }
        Task {
            await sending?.value
            let before = sending
            guard let list = try? await DJSetAgent.kept(), !busy, sending == before else { return }
            show(list)
            let loved = Set(kept.map(\.id))
            for at in rows.indices where rows[at].said == nil && loved.contains(Self.key(rows[at].artist, rows[at].title)) { rows[at].said = .keep }
        }
    }

    func load() {
        search?.cancel()
        hush()
        rows = []; opened = nil; problem = nil; known = nil; busy = true
        let files = files(start), genres = genres(start)
        basis = files.compactMap { $0["path"] }
        search = Task { [look, newArtists] in
            do {
                // What was just said has to count before asking again.
                await sending?.value
                let answer = try await DJSetAgent.discover(files, look: look.rawValue, newArtists: newArtists, genres: genres)
                guard !Task.isCancelled else { return }
                known = answer.known
                rows = answer.found.map { Row(id: $0.id, artist: $0.artist, title: $0.title, found: $0) }
                loaded = Date()
                busy = false
                try await readKept()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                problem = error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "Moca could not answer. Try again."))
                busy = false
            }
        }
    }

    private func readKept() async throws {
        let list = try await DJSetAgent.kept()
        guard !Task.isCancelled else { return }
        show(list)
    }

    private func show(_ list: [DJSetAgent.Kept]) {
        kept = list.map { Row(id: Self.key($0.artist, $0.title), artist: $0.artist, title: $0.title, link: $0.link) }
    }

    private static func key(_ artist: String, _ title: String) -> String { "\(artist)\n\(title)" }

    // MARK: The shop

    /// Covers and previews for what is on screen, a few at a time: the shop answers about 18 searches a minute.
    func browse() async {
        while !Task.isCancelled {
            let missing = visible.filter { shop[$0.id] == nil }.prefix(4)
            guard !missing.isEmpty else { return }
            guard await ask(Array(missing)) else { return }
            if missing.contains(where: { shop[$0.id] == nil }) { try? await Task.sleep(nanoseconds: 20_000_000_000) }
        }
    }

    private func ask(_ rows: [Row]) async -> Bool {
        guard let there = try? await DJSetAgent.shop(rows.map(\.name)), there.count == rows.count else { return false }
        for (row, found) in zip(rows, there) where found.state != "later" { shop[row.id] = found }
        return true
    }

    // MARK: Listening

    func play(_ row: Row) {
        if playing == row.id { return hush() }
        hush()
        last = row.id
        if let found = shop[row.id] { return begin(found.preview, row.id) }
        fetching = row.id
        Task {
            _ = await ask([row])
            guard fetching == row.id else { return }
            fetching = nil
            begin(shop[row.id]?.preview, row.id)
        }
    }

    private func begin(_ preview: String?, _ id: String) {
        guard let preview, let url = URL(string: preview), url.scheme == "https" else { return }
        let item = AVPlayerItem(url: url), player = AVPlayer(playerItem: item)
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hush() }
        }
        self.player = player
        playing = id
        player.play()
    }

    /// Stops the preview.
    func hush() {
        player?.pause()
        player = nil
        ended.map(NotificationCenter.default.removeObserver)
        ended = nil
        if playing != nil { playing = nil }
        if fetching != nil { fetching = nil }
    }

    /// The space key: stops the preview, or plays the last one again. False when there is none.
    func space() -> Bool {
        if playing != nil || fetching != nil { hush(); return true }
        guard let row = visible.first(where: { $0.id == last }) else { return false }
        play(row)
        return true
    }

    // MARK: Answering

    /// A favorite stays in the list. Any other answer stays, with the way back, until the next one.
    func say(_ answer: Answer, _ row: Row, why: String? = nil) {
        problem = nil
        if playing == row.id, answer != .undo, answer != .keep { hush() }
        if showsKept {
            kept.removeAll { $0.id == row.id }
            for at in rows.indices where rows[at].said == .keep && Self.key(rows[at].artist, rows[at].title) == row.id { rows[at].said = nil }
        } else {
            rows.removeAll { $0.said != nil && $0.said != .keep && $0.id != row.id }
            guard let at = rows.firstIndex(where: { $0.id == row.id }) else { return }
            rows[at].said = answer == .undo ? nil : answer
            let id = Self.key(row.artist, row.title)
            kept.removeAll { $0.id == id }
            if answer == .keep { kept.insert(Row(id: id, artist: row.artist, title: row.title, link: shop[row.id]?.link), at: 0); shop[id] = shop[row.id] }
        }
        var told = row.name
        told["answer"] = answer.rawValue
        told["reason"] = why
        told["link"] = shop[row.id]?.link ?? row.link
        let before = sending, inKept = showsKept
        sending = Task {
            await before?.value
            do {
                guard try await DJSetAgent.say(told) else { throw DJSetAgent.Problem(code: "unknown", message: String(localized: "This answer was not saved. Try again.")) }
            } catch {
                problem = error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "This answer was not saved. Try again."))
                if !inKept, let at = rows.firstIndex(where: { $0.id == row.id }) { rows[at].said = row.said }
                try? await readKept()
            }
        }
    }

    /// The reason was given, or was not wanted: the row can go.
    func settle(_ row: Row) {
        rows.removeAll { $0.id == row.id && $0.said != nil }
        if !busy, !rows.contains(where: { $0.said == nil }) { load() }
    }
}
