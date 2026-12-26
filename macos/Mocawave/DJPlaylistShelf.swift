import Foundation

/// A set or playlist waiting for its name, with the track it starts with if there is one.
struct DJNewList: Equatable {
    enum Kind { case set, playlist }
    let kind: Kind
    var track: URL?
}

/// A playlist made in Mocawave. It is the person's, not a file of this Mac: it goes to their cloud and comes back from it.
nonisolated struct DJPlaylist: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// Paths, in order. "cloud:…" is a track that is not on this Mac.
    var tracks: [String]
    /// Seconds since 1970. The later one wins when two Macs disagree.
    var changed: Double
    var gone: Bool? = nil

    static let away = "cloud:"

    /// Names go in a path, see `DJPlaylistShelf.url`.
    static func clean(_ name: String) -> String {
        String(name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "."))).prefix(100))
    }
}

/// Playlists made in Mocawave, and the tracks added here to playlists that came from somewhere else. Those files are never
/// written to: what was added stays beside them.
@MainActor final class DJPlaylistShelf {
    struct Problem: LocalizedError { let errorDescription: String? }

    private let defaults: UserDefaults
    private let key = "DJPlaylistShelf.added.v1"
    nonisolated static let storageKey = "DJPlaylistShelf.mine.v1"
    /// By the path of the playlist, in the order they were added.
    private var added: [String: [String]]
    private(set) var mine: [DJPlaylist]
    /// The artist changed something here, and something new came from the cloud.
    var onChange: () -> Void = {}
    var onArrival: () -> Void = {}

    convenience init() { self.init(defaults: .standard, root: Self.place) }

    init(defaults: UserDefaults, root: URL?) {
        self.defaults = defaults
        added = defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        mine = defaults.data(forKey: Self.storageKey).flatMap { try? JSONDecoder().decode([DJPlaylist].self, from: $0) } ?? []
        bringFiles(root)
    }

    nonisolated deinit {}

    /// Where builds 101 and 102 wrote playlists as files. Tests keep theirs somewhere else.
    static var place: URL? = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath()
        .appendingPathComponent("Mocawave/Playlists", isDirectory: true)

    /// Each of those files once. The file stays where it is.
    private func bringFiles(_ root: URL?) {
        let key = "DJPlaylistShelf.brought.v1"
        var brought = defaults.stringArray(forKey: key) ?? []
        guard let root, let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return }
        let new = files.filter { $0.pathExtension.lowercased() == "m3u8" && !brought.contains($0.lastPathComponent) }
        for file in new {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            let tracks = text.split(whereSeparator: \.isNewline).map(String.init).filter { $0.hasPrefix("/") }
            mine.append(DJPlaylist(name: DJPlaylist.clean(file.deletingPathExtension().lastPathComponent), tracks: tracks, changed: Date().timeIntervalSince1970))
            brought.append(file.lastPathComponent)
        }
        guard !new.isEmpty else { return }
        save()
        defaults.set(brought, forKey: key)
    }

    // MARK: The ones made here

    /// The library tells its lists apart by address, so each playlist has one. There is no file behind it.
    private static let base = "/Mocawave/Playlists/"
    static func url(_ playlist: DJPlaylist) -> URL { URL(fileURLWithPath: base + playlist.id.uuidString + "/" + playlist.name + ".m3u8", isDirectory: false) }

    var playlists: [URL] { mine.filter { $0.gone != true }.map(Self.url) }

    private func index(_ playlist: URL) -> Int? {
        guard playlist.path.hasPrefix(Self.base), let id = UUID(uuidString: playlist.deletingLastPathComponent().lastPathComponent) else { return nil }
        return mine.firstIndex { $0.id == id && $0.gone != true }
    }

    func owns(_ playlist: URL) -> Bool { index(playlist) != nil }

    /// Every entry in order, also what is not on this Mac.
    func entries(_ playlist: URL) -> [String] { index(playlist).map { mine[$0].tracks } ?? [] }

    /// Tracks added here to a playlist that came from somewhere else.
    func extras(_ playlist: URL) -> [URL] { (added[playlist.path] ?? []).map { URL(fileURLWithPath: $0) } }

    func canRemove(_ track: URL, from playlist: URL) -> Bool { owns(playlist) || added[playlist.path]?.contains(track.path) == true }

    func make(_ name: String, _ tracks: [URL]) throws -> URL {
        let clean = DJPlaylist.clean(name)
        guard !clean.isEmpty else { throw Problem(errorDescription: String(localized: "Give the playlist a name.")) }
        guard !mine.contains(where: { $0.gone != true && $0.name.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw Problem(errorDescription: String(localized: "There is already a playlist called “\(clean)”."))
        }
        let playlist = DJPlaylist(name: clean, tracks: tracks.map(\.path), changed: Date().timeIntervalSince1970)
        mine.append(playlist)
        changed()
        return Self.url(playlist)
    }

    func add(_ tracks: [URL], to playlist: URL) {
        if let index = index(playlist) {
            let old = mine[index].tracks
            edit(index) { $0 = old + tracks.map(\.path).filter { !old.contains($0) } }
        } else {
            let old = added[playlist.path] ?? []
            added[playlist.path] = old + tracks.map(\.path).filter { !old.contains($0) }
            defaults.set(added, forKey: key)
        }
    }

    func remove(_ track: URL, from playlist: URL) {
        if let index = index(playlist) { return edit(index) { $0.removeAll { $0 == track.path } } }
        added[playlist.path] = added[playlist.path]?.filter { $0 != track.path }
        if added[playlist.path]?.isEmpty == true { added[playlist.path] = nil }
        defaults.set(added, forKey: key)
    }

    func move(_ track: URL, to target: URL, after: Bool, in playlist: URL) {
        guard track != target, let index = index(playlist), mine[index].tracks.contains(track.path), mine[index].tracks.contains(target.path) else { return }
        edit(index) {
            $0.removeAll { $0 == track.path }
            $0.insert(track.path, at: $0.firstIndex(of: target.path)! + (after ? 1 : 0))
        }
    }

    /// Kept as deleted, so another Mac does not bring it back.
    func discard(_ playlist: URL) {
        guard let index = index(playlist) else { return }
        mine[index].gone = true
        mine[index].changed = Date().timeIntervalSince1970
        changed()
    }

    private func edit(_ index: Int, _ change: (inout [String]) -> Void) {
        var tracks = mine[index].tracks
        change(&tracks)
        guard tracks != mine[index].tracks else { return }
        mine[index].tracks = tracks
        mine[index].changed = Date().timeIntervalSince1970
        changed()
    }

    private func changed() {
        save()
        onChange()
    }

    private func save() { if let data = try? JSONEncoder().encode(mine) { defaults.set(data, forKey: Self.storageKey) } }

    // MARK: The cloud

    /// Some track is known only by its name in the cloud.
    var waits: Bool { mine.contains { $0.gone != true && $0.tracks.contains { $0.hasPrefix(DJPlaylist.away) } } }

    /// What the cloud has. The later version wins, and a track that was away is taken once it is found on this Mac.
    func merge(_ cloud: [DJPlaylist]) {
        func away(_ playlist: DJPlaylist) -> Int { playlist.tracks.filter { $0.hasPrefix(DJPlaylist.away) }.count }
        var next = mine
        for var item in cloud {
            item.name = DJPlaylist.clean(item.name)
            guard !item.name.isEmpty else { continue }
            if let index = next.firstIndex(where: { $0.id == item.id }) {
                if item.changed > next[index].changed || item.changed == next[index].changed && away(item) < away(next[index]) { next[index] = item }
            } else { next.append(item) }
        }
        guard next != mine else { return }
        mine = next
        save()
        onArrival()
    }
}
