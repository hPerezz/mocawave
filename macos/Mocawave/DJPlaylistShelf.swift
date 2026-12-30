import Foundation

/// A set, playlist or folder waiting for its name, with the track it starts with if there is one. A group is a folder of playlists.
struct DJNewList: Equatable {
    enum Kind { case set, playlist, folder, group }
    let kind: Kind
    var track: URL?
    /// The playlist that goes in the new group, and the name of a group that is getting another.
    var list: URL?
    var old: String?
}

/// Playlists made in Mocawave, and the tracks added to or taken out of playlists that came from somewhere else. Those files
/// are never written to: what changed here stays beside them.
@MainActor final class DJPlaylistShelf {
    struct Problem: LocalizedError { let errorDescription: String? }

    private let defaults: UserDefaults
    private let key = "DJPlaylistShelf.added.v1"
    nonisolated static let storageKey = "DJPlaylistShelf.mine.v1"
    /// By the path of the playlist, in the order they were added.
    private var added: [String: [String]]
    private let leftKey = "DJPlaylistShelf.left.v1"
    /// By the path of the playlist, what was taken out of it here.
    private var left: [String: [String]]
    private(set) var mine: [DJPlaylist]
    private let guestsKey = "DJPlaylistShelf.guestGroups.v1", vacantKey = "DJPlaylistShelf.vacantGroups.v1"
    /// The group of each playlist that came from somewhere else, by its path. One made here says its own.
    private var guests: [String: String]
    /// Groups with no playlist in them yet, or no longer.
    private var vacant: [String]
    /// The artist changed something here, and something new came from the cloud.
    var onChange: () -> Void = {}
    var onArrival: () -> Void = {}

    convenience init() { self.init(defaults: .standard, root: Self.place) }

    init(defaults: UserDefaults, root: URL?) {
        self.defaults = defaults
        added = defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
        left = defaults.dictionary(forKey: leftKey) as? [String: [String]] ?? [:]
        guests = defaults.dictionary(forKey: guestsKey) as? [String: String] ?? [:]
        vacant = defaults.stringArray(forKey: vacantKey) ?? []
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

    /// Paths taken out here of a playlist that came from somewhere else.
    func taken(_ playlist: URL) -> Set<String> { Set(left[playlist.path] ?? []) }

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

    /// Only the ones made here: a playlist file keeps the name it has.
    func rename(_ playlist: URL, _ name: String) throws -> URL {
        guard let index = index(playlist) else { throw Problem(errorDescription: String(localized: "Only playlists made in Mocawave can be renamed.")) }
        let clean = DJPlaylist.clean(name)
        guard !clean.isEmpty else { throw Problem(errorDescription: String(localized: "Give the playlist a name.")) }
        guard !mine.contains(where: { $0.gone != true && $0.id != mine[index].id && $0.name.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw Problem(errorDescription: String(localized: "There is already a playlist called “\(clean)”."))
        }
        guard mine[index].name != clean else { return playlist }
        mine[index].name = clean
        mine[index].changed = Date().timeIntervalSince1970
        changed()
        return Self.url(mine[index])
    }

    func add(_ tracks: [URL], to playlist: URL) {
        if let index = index(playlist) {
            let old = mine[index].tracks
            edit(index) { $0 = old + tracks.map(\.path).filter { !old.contains($0) } }
        } else {
            let old = added[playlist.path] ?? []
            added[playlist.path] = old + tracks.map(\.path).filter { !old.contains($0) }
            let back = Set(tracks.map(\.path))
            left[playlist.path]?.removeAll(where: back.contains)
            keepGuests()
        }
    }

    /// Only the list changes, never the track. The answer puts it back where it was.
    func remove(_ track: URL, from playlist: URL) -> () -> Void {
        let path = track.path
        func insert(_ place: Int?, _ list: inout [String]) { if let place, !list.contains(path) { list.insert(path, at: min(place, list.count)) } }
        if let index = index(playlist) {
            let place = mine[index].tracks.firstIndex(of: path)
            edit(index) { $0.removeAll { $0 == path } }
            return { [weak self] in
                guard let self, let index = self.index(playlist) else { return }
                self.edit(index) { insert(place, &$0) }
            }
        }
        let place = added[playlist.path]?.firstIndex(of: path)
        added[playlist.path]?.removeAll { $0 == path }
        if left[playlist.path]?.contains(path) != true { left[playlist.path, default: []].append(path) }
        keepGuests()
        return { [weak self] in
            guard let self else { return }
            insert(place, &self.added[playlist.path, default: []])
            self.left[playlist.path]?.removeAll { $0 == path }
            self.keepGuests()
        }
    }

    private func keepGuests() {
        added = added.filter { !$0.value.isEmpty }
        left = left.filter { !$0.value.isEmpty }
        defaults.set(added, forKey: key)
        defaults.set(left, forKey: leftKey)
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
        if let group = mine[index].folder { keepVacant(group); keepGroups() }
        changed()
    }

    // MARK: Folders of playlists

    func group(of playlist: URL) -> String? { index(playlist).map { mine[$0].folder } ?? guests[playlist.path] }

    /// The groups these playlists are in, and the ones still waiting for a playlist.
    func groups(of playlists: Set<URL>) -> [String] {
        Set(playlists.compactMap(group) + vacant).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private func used(_ group: String) -> Bool { mine.contains { $0.gone != true && $0.folder == group } || guests.values.contains(group) }

    private func keepVacant(_ group: String) { if !used(group), !vacant.contains(group) { vacant.append(group) } }

    private func freeGroup(_ name: String, except old: String? = nil) throws -> String {
        let clean = DJPlaylist.clean(name)
        guard !clean.isEmpty else { throw Problem(errorDescription: String(localized: "Give it a name.")) }
        let taken = Set(mine.filter { $0.gone != true }.compactMap(\.folder) + guests.values + vacant)
        guard !taken.contains(where: { $0 != old && $0.caseInsensitiveCompare(clean) == .orderedSame }) else {
            throw Problem(errorDescription: String(localized: "There is already a folder called “\(clean)”."))
        }
        return clean
    }

    func makeGroup(_ name: String) throws -> String {
        let name = try freeGroup(name)
        vacant.append(name)
        keepGroups()
        return name
    }

    /// Only the list moves. nil takes it out of the group it is in.
    func put(_ playlists: [URL], in group: String?) {
        let now = Date().timeIntervalSince1970
        var left = Set<String>()
        for playlist in playlists where self.group(of: playlist) != group {
            if let old = self.group(of: playlist) { left.insert(old) }
            if let index = index(playlist) { mine[index].folder = group; mine[index].changed = now } else { guests[playlist.path] = group }
        }
        left.sorted().forEach(keepVacant)
        if let group, used(group) { vacant.removeAll { $0 == group } }
        keepGroups()
        changed()
    }

    func renameGroup(_ old: String, _ name: String) throws -> String {
        let name = try freeGroup(name, except: old)
        guard name != old else { return old }
        for index in mine.indices where mine[index].folder == old && mine[index].gone != true { mine[index].folder = name; mine[index].changed = Date().timeIntervalSince1970 }
        guests = guests.mapValues { $0 == old ? name : $0 }
        vacant = vacant.map { $0 == old ? name : $0 }
        keepGroups()
        changed()
        return name
    }

    /// The playlists stay, outside.
    func removeGroup(_ group: String) {
        for index in mine.indices where mine[index].folder == group && mine[index].gone != true { mine[index].folder = nil; mine[index].changed = Date().timeIntervalSince1970 }
        guests = guests.filter { $0.value != group }
        vacant.removeAll { $0 == group }
        keepGroups()
        changed()
    }

    private func keepGroups() {
        defaults.set(guests, forKey: guestsKey)
        defaults.set(vacant, forKey: vacantKey)
    }

    /// Lists of any origin that went to rekordbox, by their address. Later exports keep them in the shared file.
    private static let exportedKey = "DJPlaylistShelf.exported.v1"
    var exported: Set<String> { Set(defaults.stringArray(forKey: Self.exportedKey) ?? []) }
    func markExported(_ list: URL) { if !exported.contains(list.path) { defaults.set(exported.union([list.path]).sorted(), forKey: Self.exportedKey) } }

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
            item.folder = item.folder.map(DJPlaylist.clean).flatMap { $0.isEmpty ? nil : $0 }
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
