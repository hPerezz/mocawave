import Combine
import Foundation

/// What the library has, and where it could go. Worked out when the page is on screen or a chat asks.
@MainActor
final class DJOrganizing: ObservableObject {
    nonisolated deinit {}

    /// Something worth knowing about the music, with the songs it is about.
    struct Insight: Identifiable, Equatable {
        enum Kind: Hashable { case loose, few(String), noGenre, low, repeated }
        let kind: Kind
        let tracks: [URL]

        var id: String {
            switch kind {
            case .loose: return "loose"
            case .few(let moment): return "few:" + moment
            case .noGenre: return "noGenre"
            case .low: return "low"
            case .repeated: return "repeated"
            }
        }
        var title: String {
            switch kind {
            case .loose: return String(localized: "In no playlist or set")
            case .few(let moment): return String(localized: "Little for \(moment)")
            case .noGenre: return String(localized: "Without a genre")
            case .low: return String(localized: "Low quality files")
            case .repeated: return String(localized: "Repeated files")
            }
        }
        var icon: String {
            switch kind {
            case .loose: return "tray"
            case .few: return "chart.bar"
            case .noGenre: return "questionmark.circle"
            case .low: return "exclamationmark.triangle"
            case .repeated: return "square.on.square"
            }
        }
    }

    @Published var way = DJOrganizer.Way.catalog
    @Published var plans: [DJOrganizer.Way: [DJOrganizer.List]] = [:]
    @Published var insights: [Insight] = []
    /// The most common genres, the first ones first.
    @Published var genres: [DJSearch.Summary.Count] = []
    /// What a chat proposed. Before that, the folders Moca thought of.
    @Published var asked: [DJOrganizer.List]?
    /// Lists turned on or off, and songs left out of each, by hand.
    @Published var chosen: [String: Bool] = [:]
    @Published var out: [String: Set<URL>] = [:]
    /// False until the library was looked at once.
    @Published var ready = false

    /// New music goes by itself into the playlists that were filled from here.
    @Published var follows: Bool { didSet { defaults.set(follows, forKey: Self.followsKey) } }

    private let defaults: UserDefaults
    private static let followsKey = "DJOrganizing.follows.v1"
    private static let key = "DJOrganizing.placed.v1"
    /// The songs each playlist got from here, so one taken out by hand is not proposed again.
    private(set) var placed: [String: Set<String>]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        follows = defaults.object(forKey: Self.followsKey) as? Bool ?? true
        placed = (defaults.dictionary(forKey: Self.key) as? [String: [String]] ?? [:]).mapValues(Set.init)
    }

    func place(_ tracks: [URL], in list: URL) { placed[list.path, default: []].formUnion(tracks.map(\.path)); save() }
    func unplace(_ tracks: [URL], in list: URL) {
        placed[list.path]?.subtract(tracks.map(\.path))
        if placed[list.path]?.isEmpty == true { placed[list.path] = nil }
        save()
    }
    func renamed(_ old: URL, _ new: URL) {
        guard let songs = placed.removeValue(forKey: old.path) else { return }
        placed[new.path] = songs
        save()
    }
    private func save() { defaults.set(placed.filter { !$0.value.isEmpty }.mapValues { $0.sorted() }, forKey: Self.key) }

    var lists: [DJOrganizer.List] { plans[way] ?? [] }
    func isOn(_ list: DJOrganizer.List) -> Bool { chosen[way.rawValue + list.id] ?? !list.review }
    func turn(_ list: DJOrganizer.List, _ on: Bool) { chosen[way.rawValue + list.id] = on }
    func tracks(_ list: DJOrganizer.List, of way: DJOrganizer.Way? = nil) -> [URL] { list.tracks.filter { out[(way ?? self.way).rawValue + list.id]?.contains($0) != true } }
    func leftOut(_ list: DJOrganizer.List) -> [URL] { out[way.rawValue + list.id]?.sorted { $0.path < $1.path } ?? [] }
    func leaveOut(_ track: URL, of list: DJOrganizer.List) { out[way.rawValue + list.id, default: []].insert(track) }

    /// What the button would make.
    var picked: [DJOrganizer.List] {
        lists.filter(isOn).compactMap { list in
            var list = list
            list.tracks = tracks(list)
            return list.tracks.isEmpty ? nil : list
        }
    }
}

extension DJBrowserSession {
    /// Changes when the proposal has to be worked out again.
    var organizeStamp: [Int] {
        let edits = signals.book.edits.values.reduce(0) { $0 + $1.added.count * 7 + $1.removed.count }
        return [allTracks.count, queue.results.count, signals.heard.count, signals.labels.count, signals.files.count, signals.book.edits.count, edits, signals.book.folders.count,
                playlistURLs.count, playlistURLs.reduce(0) { $0 + (folders[$1]?.count ?? 0) }, sets.sets.reduce(0) { $0 + $1.order.count + ($1.bench?.count ?? 0) }, organizer.asked?.count ?? -1]
    }

    private var ownLists: [DJOrganizer.Have] {
        playlistURLs.sorted { $0.path < $1.path }.map { .init(url: $0, name: listName($0), group: shelf.group(of: $0), tracks: Set((folders[$0] ?? []).map(shown))) }
    }

    func lookAtLibrary() {
        let read = allTracks.filter { queue.results[$0] != nil }
        let songs = read.map { url -> DJOrganizer.Song in
            let tags = signals.tags(url, queue.results[url])
            return .init(url: url, genre: tags.genres.first, moment: tags.moments.first, moods: tags.moods)
        }
        let have = ownLists, placed = Dictionary(uniqueKeysWithValues: organizer.placed.map { (URL(fileURLWithPath: $0.key, isDirectory: false), Set($0.value.map { URL(fileURLWithPath: $0) })) })
        let names = DJOrganizer.Names(review: String(localized: "To review"), moments: String(localized: "Moments"), moods: String(localized: "Moods"))
        let ideas: [DJOrganizer.List] = organizer.asked ?? signals.book.folders.map { .init(name: $0.name, folder: String(localized: "Ideas from Moca"), tracks: tracks(at: $0.paths), why: $0.why) }
        let plans: [DJOrganizer.Way: [DJOrganizer.List]] = [.catalog: DJOrganizer.plan(songs, have: have, placed: placed, names: names), .ideas: DJOrganizer.settle(ideas, have, placed)]
        if plans != organizer.plans { organizer.plans = plans }

        let genres = DJSearch.counts(songs.compactMap(\.genre))
        if genres != organizer.genres { organizer.genres = genres }
        var used = have.reduce(into: Set<URL>()) { $0.formUnion($1.tracks) }
        for set in sets.sets { used.formUnion((set.order + (set.bench ?? [])).map(shown)) }
        var insights: [DJOrganizing.Insight] = [.init(kind: .loose, tracks: read.filter { !used.contains($0) })]
        // Only when there are enough to say that one is missing.
        let known = songs.filter { $0.moment != nil }
        let moments: [(name: String, tracks: [URL])] = ["Opening", "Warm-up", "Peak", "Closing"].map { name in (name, known.filter { $0.moment == name }.map(\.url)) }
        if known.count >= 40, let least = moments.min(by: { $0.tracks.count < $1.tracks.count }), least.tracks.count * 10 < known.count {
            insights.append(.init(kind: .few(least.name), tracks: least.tracks))
        }
        insights.append(.init(kind: .noGenre, tracks: songs.filter { $0.genre == nil }.map(\.url)))
        insights.append(.init(kind: .low, tracks: read.filter { signals.files[$0]?.isLow == true }))
        let twice = Set(copies.values)
        insights.append(.init(kind: .repeated, tracks: allTracks.filter(twice.contains)))
        insights.removeAll { insight in
            if case .few = insight.kind { return false }
            return insight.tracks.isEmpty
        }
        if insights != organizer.insights { organizer.insights = insights }
        organizer.ready = true
    }

    func tracks(insight id: String) -> [URL] { organizer.insights.first { $0.id == id }?.tracks ?? [] }

    /// Songs that came in since go to the playlists filled from here, once it is known what they are.
    func followLibrary() {
        guard organizer.follows, !organizer.placed.isEmpty, queue.pending.isEmpty else { return }
        lookAtLibrary()
        let new = (organizer.plans[.catalog] ?? []).compactMap { list -> DJOrganizer.List? in
            guard let into = list.into, organizer.placed[into.path] != nil else { return nil }
            var list = list
            list.tracks = organizer.tracks(list, of: .catalog).filter { signals.labels[$0] != nil }
            return list.tracks.isEmpty ? nil : list
        }
        organize(new, byItself: true)
    }

    /// Makes what was picked. Songs are only listed in playlists: no file is copied or moved.
    @discardableResult func organize(_ lists: [DJOrganizer.List], byItself: Bool = false) -> [URL] {
        var made: [URL] = [], groups: [String] = [], added: [(URL, [URL])] = [], all: [URL] = []
        let known = Set(organizer.placed.keys)
        for list in lists {
            if let into = list.into, playlistURLs.contains(into) {
                shelf.add(list.tracks, to: into)
                added.append((into, list.tracks))
                all.append(into)
            } else if let new = try? shelf.make(list.name, list.tracks) {
                if let name = list.folder.map(DJPlaylist.clean), !name.isEmpty {
                    let there = shelf.groups(of: playlistURLs.union(made)).first { $0.caseInsensitiveCompare(name) == .orderedSame }
                    let group = there ?? (try? shelf.makeGroup(name))
                    if there == nil, let group { groups.append(group) }
                    shelf.put([new], in: group)
                }
                made.append(new)
                all.append(new)
            } else { continue }
            organizer.place(list.tracks + organizer.leftOut(list), in: all.last!)
        }
        guard !all.isEmpty else { return [] }
        // New folders come closed: the menu stays short.
        let key = "DJSidebar.closedGroups", closed = (UserDefaults.standard.string(forKey: key) ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
        if !groups.isEmpty { UserDefaults.standard.set((closed + groups.filter { !closed.contains($0) }).joined(separator: "\n"), forKey: key) }
        refreshPlaylists()
        let songs = Set(lists.flatMap(\.tracks)).count
        importFeedback = byItself ? String(localized: "New in the catalog: \(songs)") : String(localized: "\(songs) songs in \(all.count) playlists")
        takeBack = { [weak self] in
            guard let self else { return }
            for (list, tracks) in added {
                tracks.forEach { _ = self.shelf.remove($0, from: list) }
                // Undone once, they would only come back by themselves.
                if !byItself, !self.organizer.follows || !known.contains(list.path) { self.organizer.unplace(tracks, in: list) }
            }
            for list in made { self.shelf.discard(list); self.organizer.unplace(lists.flatMap(\.tracks), in: list) }
            groups.forEach(self.shelf.removeGroup)
            self.refreshPlaylists()
            if case .folder(let open) = self.source, made.contains(open) { self.source = .organize }
            if case .group(let open) = self.source, groups.contains(open) { self.source = .organize }
            self.importFeedback = nil
            self.lookAtLibrary()
        }
        lookAtLibrary()
        return all
    }

    /// A playlist is told apart by its address, which has its name in it.
    func rename(_ list: URL, _ name: String) throws -> URL {
        let new = try shelf.rename(list, name)
        guard new != list else { return list }
        organizer.renamed(list, new)
        if shelf.exported.contains(list.path) { shelf.markExported(new) }
        let open = source == .folder(list)
        refreshPlaylists()
        if open { source = .folder(new) }
        return new
    }

    // MARK: Sources

    /// Lets a folder of the Mac go. Its files stay, and so do the songs that sets and playlists use.
    func removeSource(_ folder: URL) {
        let inside = files(in: folder)
        var used = Set(sets.sets.flatMap { $0.order + ($0.bench ?? []) })
        for list in playlistURLs { used.formUnion(folders[list] ?? []) }
        let elsewhere = diskFolders.filter { $0 != folder }.reduce(into: Set<URL>()) { $0.formUnion(folders[$1] ?? []) }
        // While the folder can still be read: each song gets its own way in.
        for track in inside where used.contains(track) && !elsewhere.contains(track) {
            if hidden.contains(track.path) { try? fileStore.remember(track) } else { _ = try? importFile(track) }
        }
        dropSource(folder)
        folderStore.forget(folder.resolvingSymlinksInPath().path)
        finishFileBatch()
        refreshPlaylists()
        if source == .folder(folder) { source = .all }
        importFeedback = String(localized: "“\(folder.lastPathComponent)” is out of Mocawave. The files stay where they are.")
    }

    /// Takes songs out of the library without touching the files. Playlists and sets that have them keep them.
    func hide(_ tracks: [URL]) {
        let songs = Set(tracks.map(shown)), paths = Set(tracks.map(\.path) + songs.map(\.path) + copies.filter { songs.contains($0.value) }.map(\.key.path))
        setHidden(paths, true)
        if let selection, paths.contains(selection.path) { self.selection = nil }
        importFeedback = tracks.count == 1 ? String(localized: "“\(title(tracks[0]))” is out of the library") : String(localized: "\(tracks.count) songs are out of the library")
        takeBack = { [weak self] in
            self?.setHidden(paths, false)
            self?.importFeedback = nil
        }
    }

    func hiddenCount(in folder: URL) -> Int { hidden.filter { $0.hasPrefix(folder.path + "/") }.count }
    func showHidden(in folder: URL) { setHidden(hidden.filter { $0.hasPrefix(folder.path + "/") }, false) }
}
