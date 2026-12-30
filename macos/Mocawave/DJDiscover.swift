import AVFoundation
import Combine
import Foundation

/// How far the preview is, on its own so that only its wave is drawn again as it plays.
@MainActor
final class DJPreviewClock: ObservableObject {
    nonisolated deinit {}
    @Published fileprivate(set) var progress = 0.0
}

/// The Discover screen, and the Suggested part of each set and playlist: music the DJ does not have, from what DJs play around the music they do have. Moca searches the
/// cloud (api/src/discover.py), so the chat and this screen share the same answers. Nothing is bought or downloaded.
@MainActor
final class DJDiscover: ObservableObject {
    nonisolated deinit {}

    enum Start: Hashable { case library, set(UUID), track(URL), list(String?) }
    /// What counts most: the same sets, what was played right after, or other artists of those sets.
    enum Look: String, CaseIterable, Sendable { case vibe, after, artists }
    enum Answer: String, Sendable { case keep, pass, have, later = "not_now", undo }

    struct Row: Identifiable, Equatable {
        let id, artist, title: String
        /// nil in the favorites, which can hold tracks that came from a chat.
        var found: DJSetAgent.Fresh?
        var link: String?
        var said: Answer?
        /// Only for the favorites: the lists it is in besides the Wishlist, and whether it reached the library.
        var lists: [String] = []
        var have = false
        /// How Moca knows the track.
        var name: [String: String] { found.flatMap { $0.id.hasPrefix("d") ? ["id": $0.id] : nil } ?? ["artist": artist, "title": title] }
    }

    /// As many as wait for an answer at a time.
    @Published private(set) var shown: Int
    /// The Discover screen follows the wishlist and has no end. The suggestions of a set or playlist stay with it.
    private let follows: Bool
    init(shown: Int = 20, follows: Bool = true) { self.shown = shown; self.follows = follows }
    /// Older than this, the list is asked for again when the screen opens.
    static let fresh: TimeInterval = 86400

    @Published private(set) var start = Start.library
    @Published private(set) var look = Look.vibe
    @Published private(set) var newArtists = false
    @Published private(set) var versions = false
    @Published var artist = ""
    @Published var title = ""
    @Published var style = ""
    @Published private(set) var searched = false
    @Published var showsKept = false { didSet { opened = nil; hush() } }
    /// The list on screen, of those the person made. nil is the Wishlist.
    @Published var list: String? { didSet { opened = nil; hush() } }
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
    /// More is on its way: from what was just loved, or because the end came near.
    @Published private(set) var growing = false
    /// Goes up when tracks come in among the others.
    @Published private(set) var arrived = 0

    /// What Astra needs to know of a start: the name of the group, and its tracks with what was heard in them.
    var brief: (Start) -> (name: String, tracks: [[String: String]]) = { _ in ("", []) }
    /// Astra may look for music, on the artist's ChatGPT plan.
    @Published private(set) var directs = false
    /// What Astra is doing now. nil when it is not looking.
    @Published private(set) var step: DJSetAgent.Step?
    /// What Astra understood of this music, and what kept it from answering.
    @Published private(set) var idea: String?
    @Published private(set) var stopped: DJSetAgent.Problem?
    private var directing: Task<Void, Never>?

    private var next: Int?
    private var loved: [Row] = []
    private var following: Task<Void, Never>?
    private var knowsKept = false
    private var search: Task<Void, Never>?
    private var sending: Task<Void, Never>?
    private var loaded = Date.distantPast
    /// The waves of the previews heard so far, by their address.
    @Published private(set) var waves: [String: DJWaveformBars] = [:]
    private var drawing: Set<String> = []
    let clock = DJPreviewClock()
    private var ticking: Any?
    private var player: AVPlayer?
    private var ended: NSObjectProtocol?
    private var last: String?

    /// Favorites stay where they are and do not take the place of one that waits for an answer.
    var visible: [Row] {
        showsKept ? inside(list) : front
    }

    private var front: [Row] {
        var waiting = 0
        return Array(rows.prefix { row in
            if row.said != .keep { waiting += 1 }
            return waiting <= shown
        })
    }

    /// Nothing was asked for yet, so there is nothing to say about it.
    var untouched: Bool { loaded == .distantPast && problem == nil }

    // MARK: Lists

    /// The Wishlist is what is still to get. A list of the person's keeps its tracks after they arrive.
    func inside(_ list: String?) -> [Row] { kept.filter { row in list.map(row.lists.contains) ?? !row.have } }

    /// The lists the person made. One exists while a track is in it.
    var lists: [String] { Set(kept.flatMap(\.lists)).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }

    func lists(of row: Row) -> [String] { saved(row)?.lists ?? [] }

    private func saved(_ row: Row) -> Row? {
        let id = row.found == nil ? row.id : Self.key(row.artist, row.title)
        return kept.first { $0.id == id }
    }

    func open(_ list: String?) {
        showsKept = true
        self.list = list
    }

    /// Puts a track in a list, or takes it out. In a list it is also in the Wishlist.
    func put(_ row: Row, in name: String, _ on: Bool = true) {
        guard let name = Self.clean(name) else { return }
        let list = lists.first { $0.lowercased() == name.lowercased() } ?? name
        problem = nil
        let isNew = saved(row) == nil
        if isNew { keep(row) }
        let id = saved(row)?.id
        guard let at = kept.firstIndex(where: { $0.id == id }), kept[at].lists.contains(list) != on else { return }
        if on { kept[at].lists = (kept[at].lists + [list]).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } } else { kept[at].lists.removeAll { $0 == list } }
        settleList()
        send(.keep, row, lists: on ? [list] : [], outOf: on ? [] : [list])
        if isNew { follow([row]) }
    }

    /// Another name for a list, or nil to undo it.
    func rename(_ list: String, to name: String?) {
        let new = name.flatMap(Self.clean)
        guard name == nil || new != nil, new != list else { return }
        let there = new.map { new in lists.first { $0 != list && $0.lowercased() == new.lowercased() } ?? new }
        for at in kept.indices where kept[at].lists.contains(list) {
            kept[at].lists = Set(kept[at].lists.compactMap { $0 == list ? there : $0 }).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        }
        if self.list == list { self.list = there }
        settleList()
        problem = nil
        after { try await DJSetAgent.rename(list: list, to: there) }
    }

    /// The names a list can have: not empty, not the one of the Wishlist.
    static func clean(_ name: String) -> String? {
        let name = String(name.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(60))
        return name.isEmpty || name.lowercased() == "wishlist" ? nil : name
    }

    /// A list without tracks is gone, and a track of the library in none of them too.
    private func settleList() {
        kept.removeAll { $0.have && $0.lists.isEmpty }
        if let list, !lists.contains(list) { self.list = nil }
    }

    // MARK: Finding

    func more() { shown += 10 }

    /// This row came on screen. The last one brings the next ones.
    func reach(_ row: Row) {
        guard follows, !showsKept, !busy, front.last?.id == row.id else { return }
        if rows.count > front.count { shown += 20 }
        guard rows.count - front.count < 20, !growing, let page = next else { return }
        growing = true
        search = Task { [look, newArtists] in
            defer { if !Task.isCancelled { growing = false } }
            guard let answer = try? await DJSetAgent.discover(files(start), look: look.rawValue, newArtists: newArtists, page: page, skip: rows.map(\.id)), !Task.isCancelled else { return }
            next = answer.next
            rows += unseen(answer.found)
        }
    }

    private func unseen(_ found: [DJSetAgent.Fresh]) -> [Row] {
        let ids = Set(rows.map(\.id)), wished = Set(kept.map(\.id))
        return found.filter { !ids.contains($0.id) && !wished.contains(Self.key($0.artist, $0.title)) }.map { Row(id: $0.id, artist: $0.artist, title: $0.title, found: $0) }
    }

    /// What was just loved brings its neighbours: the best five right under it, the others next in line.
    private func follow(_ new: [Row]) {
        guard follows, !versions, !busy, !rows.isEmpty else { return }
        loved = Array((loved + new).suffix(10))
        following?.cancel()
        growing = true
        following = Task { [newArtists] in
            defer { if !Task.isCancelled { growing = false } }
            // A few hearts in a row are one search.
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            await sending?.value
            guard !Task.isCancelled, !loved.isEmpty else { return }
            let songs = loved.map { ["path": "", "artist": $0.artist, "title": $0.title] }
            guard let answer = try? await DJSetAgent.discover(songs, look: Look.vibe.rawValue, newArtists: newArtists, skip: rows.map(\.id)), !Task.isCancelled else { return }
            let new = unseen(answer.found), from = Set(loved.map { Self.key($0.artist, $0.title) })
            loved = []
            guard !new.isEmpty else { return }
            let under = rows.lastIndex { from.contains(Self.key($0.artist, $0.title)) }.map { $0 + 1 } ?? 0
            rows.insert(contentsOf: new.prefix(5), at: under)
            shown += min(5, new.count)
            rows.insert(contentsOf: new.dropFirst(5).prefix(15), at: front.count)
            arrived += 1
        }
    }

    // MARK: Astra

    /// Whether Astra may be asked. The Settings can have changed.
    private func meet() async {
        directs = await DJSetAgent.state()?.director == true
    }

    /// Astra looks further than the sets. Its tracks come first in the list, and the rest stays.
    func ask() {
        guard directs, step == nil, !busy else { return }
        step = .init(step: "read"); stopped = nil
        let (name, tracks) = brief(start), one: Bool
        if case .track = start, follows { one = true } else { one = false }
        let body: [String: Any] = ["name": name, "tracks": tracks, "one": one, "look": Look.vibe.rawValue, "new_artists": newArtists, "genres": genres(start), "alike": !follows || start != .library,
                                   "again": rows.filter { $0.found?.why != nil }.map { "\($0.artist) - \($0.title)" }, "language": Bundle.main.preferredLocalizations.first ?? "en"]
        directing = Task {
            defer { if !Task.isCancelled { step = nil } }
            do {
                let answer = try await DJSetAgent.direct(body) { if !Task.isCancelled { step = $0 } }
                guard !Task.isCancelled else { return }
                let chosen = Set(answer.found.map { Self.key($0.artist, $0.title) }), ids = Set(answer.found.map(\.id))
                // The sets may have brought it too: with the reason of Astra it goes up.
                rows.removeAll { $0.said == nil && $0.id != opened && $0.id != playing && (ids.contains($0.id) || chosen.contains(Self.key($0.artist, $0.title))) }
                let new = unseen(answer.found)
                idea = new.isEmpty || answer.idea.isEmpty ? nil : answer.idea
                if new.isEmpty { stopped = .init(code: "nothing", message: String(localized: "Astra found nothing sure this time.")) }
                rows.insert(contentsOf: new, at: 0)
                shown += new.count
                arrived += 1
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                stopped = error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "Moca could not answer. Try again."))
            }
        }
    }

    /// Stops Astra, and what it spends.
    func stop() {
        directing?.cancel()
        step = nil
    }

    private func forget() {
        search?.cancel(); following?.cancel()
        stop(); idea = nil; stopped = nil
        loved = []; next = nil; growing = false
    }

    /// Back to before it was asked for.
    func clear() {
        forget()
        hush()
        rows = []; opened = nil; problem = nil; busy = false; basis = nil
    }

    func showVersions() {
        showsKept = false
        guard !versions else { return }
        clear()
        versions = true
        searched = false
        if case .track = start, let track = files(start).first {
            artist = track["artist"] ?? ""
            title = track["title"] ?? ""
        }
        refresh()
    }

    var canSearch: Bool {
        [artist, title].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.count <= 200 }
            && style.count <= 200 && step == nil
    }

    func findVersions(web: Bool) {
        guard versions, canSearch else { return }
        clear()
        searched = true
        step = .init(step: "sets")
        let request: [String: Any] = ["artist": artist, "title": title, "style": style, "web": web && directs,
                                      "language": Bundle.main.preferredLocalizations.first ?? "en"]
        directing = Task {
            defer { if !Task.isCancelled { step = nil } }
            await sending?.value
            guard !Task.isCancelled else { return }
            do {
                let answer = try await DJSetAgent.direct(["versions": request]) { if !Task.isCancelled { step = $0 } }
                guard !Task.isCancelled else { return }
                idea = answer.idea.isEmpty ? nil : answer.idea
                rows = unseen(answer.found)
                loaded = Date()
                refresh()
            } catch {
                guard !Task.isCancelled else { return }
                stopped = error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "Moca could not answer. Try again."))
            }
        }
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
        Task { await meet() }
        if versions { refresh(); return }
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
            let known = Set(kept.map(\.id)), knew = knowsKept
            show(list)
            let wished = Set(kept.map(\.id))
            for at in rows.indices where rows[at].said == nil && wished.contains(Self.key(rows[at].artist, rows[at].title)) { rows[at].said = .keep }
            let new = kept.filter { !$0.have && !known.contains($0.id) }
            if knew, !new.isEmpty { follow(new) }
        }
    }

    func load() {
        versions = false
        forget()
        hush()
        rows = []; opened = nil; problem = nil; known = nil; busy = true
        let files = files(start), genres = genres(start)
        basis = files.compactMap { $0["path"] }
        search = Task { [look, newArtists, start] in
            do {
                // What was just said has to count before asking again.
                await sending?.value
                let answer = try await DJSetAgent.discover(files, look: look.rawValue, newArtists: newArtists, genres: genres, wishlist: follows && start == .library, alike: !follows || start != .library)
                guard !Task.isCancelled else { return }
                known = answer.known
                next = answer.next
                rows = answer.found.map { Row(id: $0.id, artist: $0.artist, title: $0.title, found: $0) }
                loaded = Date()
                busy = false
                // Generate, in a set or playlist, asks for the best there is. In the Discover screen Astra waits for its button.
                if !follows {
                    await meet()
                    if !Task.isCancelled { ask() }
                }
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
        knowsKept = true
        kept = list.map { Row(id: Self.key($0.artist, $0.title), artist: $0.artist, title: $0.title, link: $0.link, lists: $0.lists ?? [], have: $0.have ?? false) }
        settleList()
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
        for (row, found) in zip(rows, there) where found.state != "later" {
            var exact = found
            if found.state == "other" {
                exact.preview = nil; exact.link = nil; exact.art = nil; exact.year = nil; exact.seconds = nil
            }
            shop[row.id] = exact
        }
        return true
    }

    // MARK: Listening

    /// Listening opens the row, where its wave is. `part` says where to start, from 0 to 1.
    func play(_ row: Row, from part: Double = 0) {
        if playing == row.id { return hush() }
        hush()
        last = row.id
        opened = row.id
        if let found = shop[row.id] { return begin(found.preview, row.id, part) }
        fetching = row.id
        Task {
            _ = await ask([row])
            guard fetching == row.id else { return }
            fetching = nil
            begin(shop[row.id]?.preview, row.id, part)
        }
    }

    private func begin(_ preview: String?, _ id: String, _ part: Double) {
        guard let preview, let url = URL(string: preview), url.scheme == "https" else { return }
        let item = AVPlayerItem(url: url), player = AVPlayer(playerItem: item)
        ended = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hush() }
        }
        clock.progress = part
        ticking = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak clock, weak item] time in
            MainActor.assumeIsolated {
                guard let length = item?.duration.seconds, length.isFinite, length > 0 else { return }
                clock?.progress = min(1, max(0, time.seconds / length))
            }
        }
        self.player = player
        playing = id
        draw(preview)
        guard part > 0 else { return player.play() }
        Task {
            if let length = try? await item.asset.load(.duration).seconds, length.isFinite {
                await player.seek(to: CMTime(seconds: part * length, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            if self.player === player { player.play() }
        }
    }

    /// To a part of the preview, from 0 to 1.
    func jump(_ part: Double) {
        guard let player, let length = player.currentItem?.duration.seconds, length.isFinite, length > 0 else { return }
        clock.progress = part
        player.seek(to: CMTime(seconds: part * length, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func wave(of row: Row) -> DJWaveformBars? { shop[row.id]?.preview.flatMap { waves[$0] } }

    /// The preview is read once for its wave, from a copy that is gone right after. Without it the line stays flat.
    func draw(_ preview: String) {
        guard waves[preview] == nil, let url = URL(string: preview), url.scheme == "https", drawing.insert(preview).inserted else { return }
        Task {
            defer { drawing.remove(preview) }
            guard let bars = await Self.bars(url) else { return }
            waves[preview] = bars
        }
    }

    private nonisolated static func bars(_ url: URL) async -> DJWaveformBars? {
        guard let (there, _) = try? await URLSession.shared.download(from: url) else { return nil }
        // The reader goes by the ending of the name.
        let file = there.deletingLastPathComponent().appendingPathComponent("\(UUID().uuidString).\(url.pathExtension)")
        defer { for left in [there, file] { try? FileManager.default.removeItem(at: left) } }
        guard (try? FileManager.default.moveItem(at: there, to: file)) != nil else { return nil }
        return await Task.detached(priority: .userInitiated) { DJWaveformReader.bars(file) }.value
    }

    /// Stops the preview.
    func hush() {
        player?.pause()
        if let ticking { player?.removeTimeObserver(ticking) }
        ticking = nil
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
            kept.removeAll { $0.id == Self.key(row.artist, row.title) }
            if answer == .keep { keep(row) }
        }
        settleList()
        send(answer, row, why: why)
        if answer == .keep { follow([row]) } else { loved.removeAll { $0.artist == row.artist && $0.title == row.title } }
    }

    private func source(_ row: Row) -> String? {
        row.link ?? row.found?.page ?? shop[row.id].flatMap { $0.state == "same" ? $0.link : nil }
    }

    private func keep(_ row: Row) {
        let id = Self.key(row.artist, row.title)
        if let at = rows.firstIndex(where: { $0.id == row.id }) { rows[at].said = .keep }
        kept.insert(Row(id: id, artist: row.artist, title: row.title, link: source(row)), at: 0)
        shop[id] = shop[row.id]
    }

    private func send(_ answer: Answer, _ row: Row, why: String? = nil, lists: [String] = [], outOf: [String] = []) {
        var told = row.name
        told["answer"] = answer.rawValue
        told["reason"] = why
        told["origin"] = row.found?.from
        told["link"] = source(row)
        let inKept = showsKept, sent = told
        after {
            guard try await DJSetAgent.say(sent, lists: lists, outOf: outOf) else { throw DJSetAgent.Problem(code: "unknown", message: String(localized: "This answer was not saved. Try again.")) }
        } failed: { [weak self] in
            if !inKept, let self, let at = self.rows.firstIndex(where: { $0.id == row.id }) { self.rows[at].said = row.said }
        }
    }

    /// One answer after the other. What could not be saved goes back to how the cloud has it.
    private func after(_ act: @escaping () async throws -> Void, failed: @escaping () -> Void = {}) {
        let before = sending
        sending = Task {
            await before?.value
            do { try await act() } catch {
                problem = error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "This answer was not saved. Try again."))
                failed()
                try? await readKept()
            }
        }
    }

    /// The reason was given, or was not wanted: the row can go.
    func settle(_ row: Row) {
        rows.removeAll { $0.id == row.id && $0.said != nil }
        if !versions, !busy, !rows.contains(where: { $0.said == nil }) { load() }
    }
}
