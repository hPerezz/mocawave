import AppKit
import Combine
import Foundation

/// The playlists of the rekordbox on this Mac, as the helper read them from a copy of its database.
nonisolated struct DJRekordboxBook: Codable, Equatable, Sendable {
    struct Playlist: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let parent: String?
        let name: String
        let folder, smart: Bool
        let tracks: [String]
    }

    struct Track: Codable, Equatable, Sendable {
        let path: String
        let title, artist: String?
        let seconds: Double?
        let bpm: Int?
        let key: String?
        /// Whether the helper, which sees more than the app, found the file.
        let exists: Bool
    }

    let playlists: [Playlist]
    let tracks: [String: Track]
    /// Playlists whose songs are on a drive that is not here. Only Engine DJ has them.
    var away: Int? = nil

    struct Row: Equatable, Identifiable, Sendable {
        let playlist: Playlist
        let depth: Int
        var id: String { playlist.id }
    }

    /// The sidebar from top to bottom, in rekordbox's own order. Closed folders hide what they hold, and playlists
    /// without tracks are left out.
    func rows(open: Set<String>) -> [Row] {
        let known = Set(playlists.map(\.id))
        let inside = Dictionary(grouping: playlists) { item in item.parent.flatMap { known.contains($0) ? $0 : nil } }
        var seen = Set<String>()
        func list(_ parent: String?, _ depth: Int, shown: Bool) -> (rows: [Row], filled: Bool) {
            var rows: [Row] = []
            var filled = false
            for item in inside[parent] ?? [] where seen.insert(item.id).inserted {
                if item.folder {
                    let held = list(item.id, depth + 1, shown: shown && open.contains(item.id))
                    guard held.filled else { continue }
                    filled = true
                    if shown { rows.append(Row(playlist: item, depth: depth)); rows += held.rows }
                } else if !item.tracks.isEmpty {
                    filled = true
                    if shown { rows.append(Row(playlist: item, depth: depth)) }
                }
            }
            return (rows, filled)
        }
        return list(nil, 0, shown: true).rows
    }
}

/// Whether the app can play a track of rekordbox now, and what is in the way.
nonisolated enum DJRekordboxReach: Equatable, Sendable {
    case ready
    case disk(String)
    /// The file is there, in a folder the app was never given.
    case closed
    case gone

    static func of(_ track: DJRekordboxBook.Track, readable: (String) -> Bool, disks: Set<String>) -> DJRekordboxReach {
        if readable(track.path) { return .ready }
        let parts = track.path.split(separator: "/", maxSplits: 2).map(String.init)
        if parts.count > 1, parts[0] == "Volumes", !disks.contains(parts[1]) { return .disk(parts[1]) }
        return track.exists ? .closed : .gone
    }
}

@MainActor
final class DJRekordboxLibrary: ObservableObject {
    nonisolated deinit {}

    @Published private(set) var book: DJRekordboxBook?
    @Published private(set) var reach: [String: DJRekordboxReach] = [:]
    @Published private(set) var reading = false
    @Published private(set) var problem: String?
    private let directory: URL
    private var file: URL
    /// The program these playlists come from. rekordbox, until another one is chosen.
    private var read: @MainActor () async throws -> DJRekordboxBook = { try await DJSetAgent.rekordbox() }
    /// A reading that ends after the program changed is thrown away.
    private var turn = 0
    private var checking: Task<Void, Never>?
    private var disks: [AnyCancellable] = []
    private var refreshed = false

    init(directory: URL) {
        self.directory = directory
        file = directory.appendingPathComponent("DJRekordbox.json")
        book = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(DJRekordboxBook.self, from: $0) }
        // A disk that comes or goes changes what can be played.
        disks = [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification].map { name in
            NSWorkspace.shared.notificationCenter.publisher(for: name).sink { [weak self] _ in self?.check() }
        }
        check()
    }

    static var installed: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.pioneerdj.rekordboxdj") != nil
    }

    /// Another program: what was read of it before shows at once.
    func use(file name: String, read: @escaping @MainActor () async throws -> DJRekordboxBook) {
        self.read = read
        let next = directory.appendingPathComponent(name)
        guard next != file else { return }
        checking?.cancel()
        turn += 1
        file = next
        (reading, refreshed, problem, reach) = (false, false, nil, [:])
        book = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(DJRekordboxBook.self, from: $0) }
        check()
    }

    /// Once each time the app opens, and only after the artist asked for it the first time.
    func refreshOnce() {
        guard book != nil, !refreshed else { return }
        refresh(quietly: true)
    }

    func refresh(quietly: Bool = false) {
        guard !reading else { return }
        refreshed = true
        reading = true
        problem = nil
        let turn = turn
        Task {
            defer { if turn == self.turn { reading = false } }
            do {
                let found = try await read()
                guard turn == self.turn else { return }
                if found != book {
                    book = found
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? JSONEncoder().encode(found).write(to: file, options: .atomic)
                }
                check()
            } catch {
                // What was read last time still works without the helper.
                if !quietly, turn == self.turn { problem = (error as? DJSetAgent.Problem)?.message ?? (error as? LocalizedError)?.errorDescription ?? String(localized: "Moca could not answer. Try again.") }
            }
        }
    }

    /// Looks at every file again, away from the interface.
    func check() {
        guard let book else { return }
        checking?.cancel()
        checking = Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                let disks = Set((try? FileManager.default.contentsOfDirectory(atPath: "/Volumes")) ?? [])
                return book.tracks.mapValues { DJRekordboxReach.of($0, readable: FileManager.default.isReadableFile(atPath:), disks: disks) }
            }.value
            guard !Task.isCancelled, let self, self.reach != found else { return }
            self.reach = found
        }
    }

    func playlist(_ id: String) -> DJRekordboxBook.Playlist? { book?.playlists.first { $0.id == id } }

    func ready(_ playlist: DJRekordboxBook.Playlist) -> Int { playlist.tracks.lazy.filter { self.reach[$0] == .ready }.count }

    /// The tracks of a playlist that cannot be played now.
    func missing(_ id: String) -> [(track: DJRekordboxBook.Track, reach: DJRekordboxReach)] {
        (playlist(id)?.tracks ?? []).compactMap { song in
            guard let track = book?.tracks[song], let state = reach[song], state != .ready else { return nil }
            return (track, state)
        }
    }
}
