#!/bin/zsh
# Compile the production browser model and scanner with isolated fixture storage.
set -euo pipefail
repo=${DJ_BROWSER_SOURCE_ROOT:-${0:A:h:h:h}}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/mocawave-djsession.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
{
    print 'import Foundation'
    print 'import Combine'
    awk '/^nonisolated struct DJExportReply:/, /^}/' "$repo/macos/Mocawave/DJSetAgent.swift"
    grep -v '^import' "$repo/macos/Mocawave/DJExportProgress.swift"
    awk '/^struct DJSetExportView:/ { exit } { print }' "$repo/macos/Mocawave/DJExportDestination.swift"
    # Substitute only storage initializers so the actual model logic runs without touching user preferences or caches.
    awk '
        /^@MainActor$/ { extracting = 1 }
        /^struct DJBrowserView: View/ { exit }
        extracting { print }
    ' "$repo/macos/Mocawave/DJBrowserView.swift" | sed -e 's/let folderStore = DJFolderStore()/let folderStore = DJFolderStore(defaults: FixtureStorage.defaults)/' -e 's/DJFolderStore(storageKey:/DJFolderStore(defaults: FixtureStorage.defaults, storageKey:/g' -e 's/let playlistOrder = DJPlaylistOrder()/let playlistOrder = DJPlaylistOrder(defaults: FixtureStorage.defaults)/' -e 's/let shelf = DJPlaylistShelf()/let shelf = DJPlaylistShelf(defaults: FixtureStorage.defaults, root: FixtureStorage.root.appendingPathComponent("Playlists"))/' -e 's/DJDisks(directory: \(.*\))$/DJDisks(directory: \1, store: DJFolderStore(defaults: FixtureStorage.defaults, storageKey: "disks"), volumes: { [] })/' -e 's/let queue = DJAnalysisQueue()/let queue = DJAnalysisQueue(cacheDirectory: FixtureStorage.root, reader: { _ in nil })/' -e 's/let waveformQueue = DJWaveformQueue()/let waveformQueue = DJWaveformQueue(cacheDirectory: FixtureStorage.root)/' -e 's/let grooves = DJGrooveQueue()/let grooves = DJGrooveQueue(directory: FixtureStorage.root)/'
    print 'enum Scanner {'
    awk '
        /nonisolated (private )?static func (scanFiles|audioFiles)\(/ {
            extracting = 1
            found++
            sub(/private /, "")
        }
        extracting { print; if ($0 == "    }") extracting = 0 }
        END { if (found != 2 || extracting) exit 1 }
    ' "$repo/macos/Mocawave/DJBrowserView.swift"
    print '}'
    cat <<'SWIFT'
// The model only asks these for tags; the real ones talk to local agents.
@MainActor final class DJSignalQueue: ObservableObject {
    struct Tags { var all: [String] = [] }
    struct Book { var folders: [DJLiveSetStore.Item] = [] }
    var book = Book()
    var asked: [URL] = []
    var copies: [URL: URL] = [:]
    func request(_ tracks: [URL], shapes: Bool, quietly: Bool = false, bpm: (URL) -> Int?) { asked += tracks }
    func tags(_ url: URL, _ metadata: DJTrackMetadata?) -> Tags { Tags() }
    struct Opinion { var stars: Int?; var isFavorite: Bool { (stars ?? 0) >= 4 } }
    var opinions: [String: Opinion] = [:]
    func hearLibrary(_ tracks: [URL], metadata: [URL: DJTrackMetadata]) {}
}
@MainActor final class DJTrackNames {}
@MainActor final class DJLiveSetStore: ObservableObject {
    struct Item { let id: UUID }
    var sets: [Item] = []
}
@MainActor final class DJDiscover { var files: (Int) -> [[String: String]] = { _ in [] }; var genres: (Int) -> [String] = { _ in [] }; var brief: (Int) -> (name: String, tracks: [[String: String]]) = { _ in ("", []) }; func hush() {} }
extension DJBrowserSession { func discoverFiles(_ start: Int) -> [[String: String]] { [] }; func discoverGenres(_ start: Int) -> [String] { [] }; func discoverBrief(_ start: Int) -> (name: String, tracks: [[String: String]]) { ("", []) } }
@MainActor final class DJScrollPlaces {}
@MainActor final class DJOrganizing {}
struct DJPlacePreview {}
nonisolated enum AppDelegate { static let hosting = true }
enum DJSetExport { enum Item: Equatable { case list(URL) } }
enum DJSetAgent {
    @MainActor static func exportDestination(_ request: [String: Any], progress: (@MainActor (DJExportReply.Step) -> Void)? = nil) async throws -> DJExportReply {
        if request["destination"] as? String == "usb-test" {
            progress?(.init(phase: "copy", current: 1, total: 2))
            return DJExportReply(saved: true, destination: "USB", count: 2)
        }
        throw Problem(code: "failed", message: "Drive disconnected")
    }
    struct Problem: Error { let code, message: String }
    static func rekordbox() async throws -> DJRekordboxBook { throw Problem(code: "offline", message: "") }
}

@MainActor enum FixtureStorage {
    static let suite = "DJBrowserSessionSmoke." + UUID().uuidString
    static let defaults = UserDefaults(suiteName: suite)!
    static let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        .resolvingSymlinksInPath()
}

@main struct SessionSmoke {
    @MainActor static func scan(_ folder: URL, into session: DJBrowserSession) {
        session.scanning.insert(folder)
        do {
            let scanned = try Scanner.scanFiles(in: folder)
            let ordered = session.playlistOrder.restore(folder: folder, scanned: scanned.tracks)
            session.finishScan(folder: folder, tracks: ordered, playlists: scanned.playlists)
        } catch {
            session.failScan(folder: folder)
        }
        precondition(!session.scanning.contains(folder))
    }

    @MainActor static func benchmark() throws {
        let folder = FixtureStorage.root.appendingPathComponent("benchmark", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let tracks = (0..<500).map { folder.appendingPathComponent(String(format: "Track%03d.wav", $0)) }
        var expected: [URL: [URL]] = [:]
        for i in 0..<20 {
            let playlist = folder.appendingPathComponent("Set\(i).m3u8")
            let entries = Array(tracks[(i * 20)..<(i * 20 + 20)].reversed())
            try Data(("#EXTM3U\n" + (entries.map(\.lastPathComponent) + ["Missing.wav"]).joined(separator: "\n") + "\n").utf8).write(to: playlist)
            expected[playlist] = entries
        }
        let session = DJBrowserSession()
        session.finishScan(folder: folder, tracks: tracks, playlists: Array(expected.keys))
        var publications = 0
        let observation = session.$allTracks.dropFirst().sink { _ in publications += 1 }
        var durations: [Double] = []
        var counts: [Int] = []
        for _ in 0..<3 {
            publications = 0
            let start = ProcessInfo.processInfo.systemUptime
            session.refreshPlaylists()
            durations.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            counts.append(publications)
            precondition(session.allTracks == tracks)
            precondition(session.folders[folder] == tracks)
            precondition(session.playlistURLs == Set(expected.keys))
            precondition(session.folders.count == 21)
            precondition(session.playlistStatus.count == 20)
            for (playlist, entries) in expected {
                precondition(session.folders[playlist] == entries)
                precondition(session.playlistStatus[playlist] == "1 unavailable entry")
            }
        }
        withExtendedLifetime(observation) {}
        print("refreshPlaylists: 500 tracks, 20 playlists × 20 valid entries + 1 missing each")
        print("milliseconds: \(durations), median: \(durations.sorted()[1]), allTracks publications: \(counts)")
    }

    @MainActor static func main() async throws {
        defer { FixtureStorage.defaults.removePersistentDomain(forName: FixtureStorage.suite) }
        if CommandLine.arguments.contains("--benchmark") { try benchmark(); return }
        let fm = FileManager.default
        let root = FixtureStorage.root
        let folder = root.appendingPathComponent("library", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let a = folder.appendingPathComponent("A.wav")
        let b = folder.appendingPathComponent("B.wav")
        let missing = folder.appendingPathComponent("C.wav")
        let outside = root.appendingPathComponent("Outside.wav")
        let playlist = folder.appendingPathComponent("Set.m3u8")
        for track in [a, b, outside] { try Data().write(to: track) }
        try Data("#EXTM3U\nB.wav\nA.wav\nC.wav\n\(outside.path)\n".utf8).write(to: playlist)
        let session = DJBrowserSession()
        // The export lives in the window even when its popover is closed or reset.
        let job = session.destinationExport
        job.start(.list(playlist), destination: "usb-test", compatible: true, lists: [["name": "Set"]], session: session)
        job.dismissNotice()
        precondition(job.running && job.showNotice)
        while job.running { await Task.yield() }
        precondition(job.step == .init(phase: "copy", current: 1, total: 2))
        job.clear()
        precondition(job.showNotice && job.receipt?.count == 2 && job.playlistNames == "Set")
        job.dismissNotice()
        precondition(!job.showNotice)
        job.start(.list(playlist), destination: "usb-offline", compatible: true, lists: [["name": "Set"]], session: session)
        precondition(job.step.phase == "prepare" && job.step.total == 0)
        while job.running { await Task.yield() }
        precondition(job.showNotice && job.receipt == nil && job.problem == "Drive disconnected")
        print("PASS: window export notice survives picker reset and shows success and failure")
        scan(folder, into: session)
        precondition(session.playlistURLs == [playlist])
        precondition(Set(session.folders.keys) == [folder, playlist])
        precondition(session.folders[folder] == [a, b])
        precondition(session.folders[playlist] == [b, a])
        precondition(session.playlistStatus[playlist] == "2 unavailable entries")
        precondition(session.allTracks == [a, b])
        precondition(session.moveTrack(folder: playlist, source: a, target: b, after: false))
        precondition(session.folders[playlist] == [a, b])
        try Data().write(to: missing)
        scan(folder, into: session)
        precondition(session.folders[folder]?.count == 3)
        precondition(session.folders[playlist] == [a, b, missing])
        precondition(session.playlistStatus[playlist] == "1 unavailable entry")
        precondition(session.allTracks == [a, b, missing])
        try fm.removeItem(at: b)
        scan(folder, into: session)
        precondition(session.folders[playlist] == [a, missing])
        precondition(session.playlistStatus[playlist] == "2 unavailable entries")
        precondition(session.allTracks == [a, missing])
        try Data().write(to: b)
        scan(folder, into: session)
        precondition(session.folders[playlist] == [a, b, missing])
        let reopened = DJBrowserSession()
        scan(folder, into: reopened)
        precondition(reopened.folders[playlist] == [a, b, missing])
        precondition(reopened.allTracks == [a, b, missing])
        // Once the outside reference is removed, every playlist entry resolves.
        try Data("#EXTM3U\nB.wav\nA.wav\nC.wav\n".utf8).write(to: playlist)
        scan(folder, into: reopened)
        precondition(reopened.playlistStatus[playlist] == nil)
        reopened.source = .folder(playlist)
        reopened.selection = b
        reopened.query = "B"
        let moved = root.appendingPathComponent("moved")
        try fm.moveItem(at: folder, to: moved)
        scan(folder, into: reopened)
        precondition(reopened.scanFailures == [folder])
        precondition(reopened.folders[folder] == [a, b, missing])
        precondition(reopened.source == .folder(playlist))
        try fm.moveItem(at: moved, to: folder)
        try fm.removeItem(at: playlist)
        scan(folder, into: reopened)
        precondition(reopened.scanFailures.isEmpty)
        precondition(reopened.source == .folder(folder))
        precondition(reopened.selection == nil && reopened.query == "B")
        precondition(reopened.playlistURLs.isEmpty)
        precondition(reopened.playlistStatus.isEmpty)
        precondition(Set(reopened.folders.keys) == [folder])
        precondition(reopened.allTracks == [a, b, missing])
        // Adding to a playlist from elsewhere leaves its file alone, and one made here is a file of its own.
        let guest = folder.appendingPathComponent("Guest.m3u8")
        try Data("#EXTM3U\nB.wav\n".utf8).write(to: guest)
        scan(folder, into: reopened)
        let original = try Data(contentsOf: guest)
        reopened.addToPlaylist([a], guest)
        precondition(reopened.folders[guest] == [b, a])
        let untouched = try Data(contentsOf: guest)
        precondition(untouched == original)
        reopened.removeFromPlaylist([a], guest)
        precondition(reopened.folders[guest] == [b])
        // One that the file lists leaves the list too, stays out after a new look at the folder, and comes back.
        reopened.source = .folder(guest)
        precondition(reopened.playlist(holding: b) == guest && reopened.playlist(holding: a) == nil)
        reopened.removeFromPlaylist([b], guest)
        scan(folder, into: reopened)
        precondition(reopened.folders[guest] == [] && DJPlaylistShelf(defaults: FixtureStorage.defaults, root: nil).taken(guest) == [a.path, b.path])
        reopened.removeFromPlaylist([b], guest)
        reopened.takeBack!()
        precondition(reopened.folders[guest] == [b] && reopened.takeBack == nil && reopened.importFeedback == nil)
        reopened.addToPlaylist([a], guest)
        reopened.removeFromPlaylist([a], guest)
        reopened.takeBack!()
        precondition(reopened.folders[guest] == [b, a])
        let same = try Data(contentsOf: guest)
        precondition(same == original && fm.fileExists(atPath: b.path))
        // A folder is what is on the disk: nothing leaves it from here.
        reopened.source = .folder(folder)
        precondition(reopened.playlist(holding: b) == nil)
        reopened.removeFromPlaylist([a], guest)
        let mine = try reopened.makePlaylist("Late: night/", [b])
        reopened.addToPlaylist([a, b], mine)
        precondition(mine.lastPathComponent == "Late  night.m3u8" && reopened.folders[mine] == [b, a] && reopened.playlistURLs.contains(mine))
        precondition((try? reopened.makePlaylist("Late: night/", [a])) == nil && reopened.folders[mine] == [b, a])
        let later = DJBrowserSession()
        scan(folder, into: later)
        precondition(later.folders[mine] == [b, a] && later.folders[folder] == [a, b, missing])
        later.removeFromPlaylist([b], mine)
        later.takeBack!()
        precondition(later.folders[mine] == [b, a])
        later.removeFromPlaylist([b], mine)
        precondition(later.folders[mine] == [a])
        reopened.shelf.discard(mine)
        try fm.removeItem(at: guest)
        // The same file in two folders is one song in the library, and still in both folders.
        let first = root.appendingPathComponent("first"), second = root.appendingPathComponent("second")
        for folder in [first, second] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        func write(_ folder: URL, _ name: String, _ bytes: [UInt8]) throws -> URL {
            let url = folder.appendingPathComponent(name)
            try Data(bytes).write(to: url)
            return url
        }
        let song = [UInt8](repeating: 7, count: 300_000)
        var ending = song; ending[299_999] = 8      // Same size and middle, another song.
        let kept = try write(first, "Song.wav", song), copy = try write(second, "Song.wav", song)
        let other = try write(second, "Other.wav", ending)
        let library = DJBrowserSession()
        func settle(_ count: Int) async throws {
            for _ in 0..<200 where library.allTracks.count != count { try await Task.sleep(nanoseconds: 10_000_000) }
        }
        scan(second, into: library)
        library.selection = copy
        scan(first, into: library)
        try await settle(2)
        precondition(library.allTracks == [other, kept])
        precondition(library.selection == kept && library.shown(copy) == kept)
        precondition(library.folders[second] == [other, copy] && library.folders[first] == [kept])
        precondition(library.tracks(at: [copy.path, kept.path, other.path]) == [kept, other])
        precondition(library.signals.copies == [copy: kept])
        // Without the one shown, the copy takes its place.
        try fm.removeItem(at: kept)
        scan(first, into: library)
        precondition(library.allTracks == [other, copy])
        print("PASS: playlist discovery, sidebar counts and unresolved status, source order, manual order, missing track recovery, reopen, playlist removal, no leaked tracks")
    }
}
SWIFT
} > "$scratch/SessionSmoke.swift"
swiftc -module-cache-path "$scratch/module-cache" -swift-version 6 "$repo/macos/Mocawave/DJFolderStore.swift" \
    "$repo/macos/Mocawave/DJPlaylistOrder.swift" "$repo/macos/Mocawave/DJPlaylistFile.swift" "$repo/macos/Mocawave/DJPlaylistShelf.swift" "$repo/macos/Mocawave/DJPlaylist.swift" "$repo/macos/Mocawave/DJTrackSort.swift" "$repo/macos/Mocawave/MocaTips.swift" "$repo/macos/Mocawave/DJTrackName.swift" \
    "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" "$repo/macos/Mocawave/DJWaveformQueue.swift" \
    "$repo/macos/Mocawave/DJWaveformReader.swift" "$repo/macos/Mocawave/DJGroove.swift" "$repo/macos/Mocawave/DJCopies.swift" "$repo/macos/Mocawave/DJDisks.swift" "$repo/macos/Mocawave/DJRekordboxLibrary.swift" "$scratch/SessionSmoke.swift" -o "$scratch/session-smoke"
"$scratch/session-smoke" "$scratch" "$@"
