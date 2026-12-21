#!/bin/zsh
# Compile the production browser model and scanner with isolated fixture storage.
set -euo pipefail
repo=${0:A:h:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/mocawave-djsession.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
{
    print 'import Foundation'
    print 'import Combine'
    # Substitute only storage initializers so the actual model logic runs without touching user preferences or caches.
    awk '
        /^@MainActor$/ { extracting = 1 }
        /^struct DJBrowserView: View/ { exit }
        extracting { print }
    ' "$repo/Mocawave/DJBrowserView.swift" | sed -e 's/let folderStore = DJFolderStore()/let folderStore = DJFolderStore(defaults: FixtureStorage.defaults)/' -e 's/DJFolderStore(storageKey:/DJFolderStore(defaults: FixtureStorage.defaults, storageKey:/g' -e 's/let playlistOrder = DJPlaylistOrder()/let playlistOrder = DJPlaylistOrder(defaults: FixtureStorage.defaults)/' -e 's/let queue = DJAnalysisQueue()/let queue = DJAnalysisQueue(cacheDirectory: FixtureStorage.root, reader: { _ in nil })/' -e 's/let waveformQueue = DJWaveformQueue()/let waveformQueue = DJWaveformQueue(cacheDirectory: FixtureStorage.root)/'
    print 'enum Scanner {'
    awk '
        /nonisolated private static func (scanFiles|audioFiles)\(/ {
            extracting = 1
            found++
            sub(/private /, "")
        }
        extracting { print; if ($0 == "    }") extracting = 0 }
        END { if (found != 2 || extracting) exit 1 }
    ' "$repo/Mocawave/DJBrowserView.swift"
    print '}'
    cat <<'SWIFT'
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

    @MainActor static func main() async throws {
        defer { FixtureStorage.defaults.removePersistentDomain(forName: FixtureStorage.suite) }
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
        print("PASS: playlist discovery, sidebar counts and unresolved status, source order, manual order, missing track recovery, reopen, playlist removal, no leaked tracks")
    }
}
SWIFT
} > "$scratch/SessionSmoke.swift"
swiftc -module-cache-path "$scratch/module-cache" -swift-version 6 "$repo/Mocawave/DJFolderStore.swift" \
    "$repo/Mocawave/DJPlaylistOrder.swift" "$repo/Mocawave/DJPlaylistFile.swift" \
    "$repo/Mocawave/DJAnalysisQueue.swift" "$repo/Mocawave/DJWaveformQueue.swift" \
    "$repo/Mocawave/DJWaveformReader.swift" "$scratch/SessionSmoke.swift" -o "$scratch/session-smoke"
"$scratch/session-smoke" "$scratch"
