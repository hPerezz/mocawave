#!/bin/zsh
# Compile the browser's actual scanning method with the production order and queue.
set -euo pipefail

repo=${0:A:h:h:h}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/mocawave-djbrowser.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT

{
    print 'import Foundation'
    print 'enum Scanner {'
    awk '
        /nonisolated (private )?static func audioFiles\(/ {
            if (found) exit 1
            found = 1
            extracting = 1
            sub(/private /, "")
        }
        extracting {
            print
            if ($0 == "    }") extracting = 0
        }
        END { if (!found || extracting) exit 1 }
    ' "$repo/macos/Mocawave/DJBrowserView.swift"
    print '}'
    cat <<'SWIFT'
@main
struct BrowserSmoke {
    @MainActor
    static func awaitResults(_ queue: DJAnalysisQueue) async throws {
        for _ in 0..<500 {
            if queue.pending.isEmpty { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        preconditionFailure("Metadata queue did not drain")
    }

    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let temp = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .resolvingSymlinksInPath()
        let folder = temp.appendingPathComponent("playlist", isDirectory: true)
        let nested = folder.appendingPathComponent("sub", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true)

        let first = folder.appendingPathComponent("A.wav")
        let second = nested.appendingPathComponent("B.MP3")
        let hidden = folder.appendingPathComponent(".hidden.wav")
        let unsupported = folder.appendingPathComponent("notes.txt")
        let outside = temp.appendingPathComponent("outside.wav")
        for file in [first, second, hidden, unsupported, outside] {
            try Data("synthetic fixture".utf8).write(to: file)
        }
        let link = folder.appendingPathComponent("link.wav")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        let suite = "DJBrowserSmoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let cache = temp.appendingPathComponent("cache", isDirectory: true)

        let order = DJPlaylistOrder(defaults: defaults)
        let scanned = try Scanner.audioFiles(in: folder)
        precondition(scanned == [first, second], "Unexpected scan: \(scanned)")
        let restored = order.restore(folder: folder, scanned: scanned)
        precondition(restored == scanned)
        let queue = DJAnalysisQueue(cacheDirectory: cache, reader: { url in
            DJTrackMetadata(title: url.lastPathComponent, artist: "Synthetic", duration: 1)
        })
        queue.enqueue(restored)
        try await awaitResults(queue)
        precondition(queue.failed.isEmpty)
        precondition(Set(queue.results.keys) == Set(restored))
        precondition(queue.results[first]?.title == "A.wav")
        precondition(queue.results[second]?.title == "B.MP3")

        let moved = order.move(folder: folder, tracks: restored, source: first, target: second, after: true)
        precondition(moved == [second, first])
        let reopened = DJPlaylistOrder(defaults: UserDefaults(suiteName: suite)!)
        let reopenedTracks = reopened.restore(folder: folder, scanned: try Scanner.audioFiles(in: folder))
        precondition(reopenedTracks == moved, "Reopening did not retain playlist order")
        let reopenedQueue = DJAnalysisQueue(cacheDirectory: cache, reader: { _ in nil })
        reopenedQueue.enqueue(reopenedTracks)
        try await awaitResults(reopenedQueue)
        precondition(reopenedQueue.failed.isEmpty)
        precondition(reopenedQueue.results == queue.results, "Reopened queue did not read persistent cache")
        print("PASS: playlist scan, nested file, hidden file, symlink exclusion, reorder, reopen, metadata cache")
    }
}
SWIFT
} > "$scratch/BrowserSmoke.swift"

swiftc -swift-version 6 "$repo/macos/Mocawave/DJFolderStore.swift" \
    "$repo/macos/Mocawave/DJPlaylistOrder.swift" \
    "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" \
    "$scratch/BrowserSmoke.swift" -o "$scratch/browser-smoke"
"$scratch/browser-smoke" "$scratch"
