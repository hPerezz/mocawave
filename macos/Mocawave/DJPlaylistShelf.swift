import Foundation

/// A set or playlist about to be made with a track in it, waiting for its name.
struct DJNewList: Equatable {
    enum Kind { case set, playlist }
    let kind: Kind
    let track: URL
}

/// Playlists made in Mocawave, kept as M3U8 files in Music, and the tracks added here to playlists that came from
/// somewhere else. Those files are never written to: what was added stays beside them.
@MainActor final class DJPlaylistShelf {
    struct Problem: LocalizedError { let errorDescription: String? }

    private let defaults: UserDefaults
    private let root: URL?
    private let key = "DJPlaylistShelf.added.v1"
    /// By the path of the playlist, in the order they were added.
    private var added: [String: [String]]

    convenience init() { self.init(defaults: .standard, root: Self.place) }

    init(defaults: UserDefaults, root: URL?) {
        self.defaults = defaults
        self.root = root?.standardizedFileURL
        added = defaults.dictionary(forKey: key) as? [String: [String]] ?? [:]
    }

    nonisolated deinit {}

    /// Tests keep theirs somewhere else.
    static var place: URL? = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath()
        .appendingPathComponent("Mocawave/Playlists", isDirectory: true)

    /// The ones made here.
    var playlists: [URL] {
        guard let root, let files = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return files.filter { $0.pathExtension.lowercased() == "m3u8" }.map(\.standardizedFileURL)
    }

    func owns(_ playlist: URL) -> Bool { root != nil && playlist.standardizedFileURL.deletingLastPathComponent().path == root?.path }

    /// Tracks added here to a playlist that came from somewhere else.
    func extras(_ playlist: URL) -> [URL] { (added[playlist.path] ?? []).map { URL(fileURLWithPath: $0) } }

    func canRemove(_ track: URL, from playlist: URL) -> Bool { owns(playlist) || added[playlist.path]?.contains(track.path) == true }

    func make(_ name: String, _ tracks: [URL]) throws -> URL {
        let clean = String(name.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "."))).prefix(100))
        guard !clean.isEmpty else { throw Problem(errorDescription: String(localized: "Give the playlist a name.")) }
        guard let root else { throw Problem(errorDescription: String(localized: "The Music folder is unavailable.")) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent(clean + ".m3u8").standardizedFileURL
        guard !FileManager.default.fileExists(atPath: file.path) else { throw Problem(errorDescription: String(localized: "There is already a playlist called “\(clean)”.")) }
        try write(tracks.map(\.path), to: file)
        return file
    }

    func add(_ tracks: [URL], to playlist: URL) throws {
        if owns(playlist) {
            let old = try lines(playlist)
            try write(old + tracks.map(\.path).filter { !old.contains($0) }, to: playlist)
        } else {
            let old = added[playlist.path] ?? []
            added[playlist.path] = old + tracks.map(\.path).filter { !old.contains($0) }
            defaults.set(added, forKey: key)
        }
    }

    func remove(_ track: URL, from playlist: URL) throws {
        if owns(playlist) { return try write(lines(playlist).filter { $0 != track.path }, to: playlist) }
        added[playlist.path] = added[playlist.path]?.filter { $0 != track.path }
        if added[playlist.path]?.isEmpty == true { added[playlist.path] = nil }
        defaults.set(added, forKey: key)
    }

    /// Only a playlist made here, and to the Trash.
    func discard(_ playlist: URL) throws {
        guard owns(playlist) else { return }
        try FileManager.default.trashItem(at: playlist, resultingItemURL: nil)
    }

    private func lines(_ file: URL) throws -> [String] {
        try String(contentsOf: file, encoding: .utf8).split(whereSeparator: \.isNewline).map(String.init).filter { !$0.hasPrefix("#") }
    }

    private func write(_ paths: [String], to file: URL) throws {
        try Data((["#EXTM3U"] + paths).joined(separator: "\n").appending("\n").utf8).write(to: file, options: .atomic)
    }
}
