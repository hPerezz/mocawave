#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
signal='anullsrc=r=44100:cl=mono'

ffmpeg -hide_banner -loglevel error -f lavfi -i "$signal" -t 1 -metadata genre='  Progressive House  ' -c:a libmp3lame "$temp/tagged.mp3"
ffmpeg -hide_banner -loglevel error -f lavfi -i "$signal" -t 1 -metadata genre='Deep House' -c:a aac "$temp/tagged.m4a"
ffmpeg -hide_banner -loglevel error -f lavfi -i "$signal" -t 1 -metadata genre=' Unknown ' -c:a aac "$temp/unknown.m4a"
ffmpeg -hide_banner -loglevel error -f lavfi -i "$signal" -t 1 -c:a libmp3lame "$temp/untagged.mp3"
ffmpeg -hide_banner -loglevel error -f lavfi -i "$signal" -t 1 -metadata genre='(999)' -c:a libmp3lame "$temp/numeric.mp3"

cat > "$temp/GenreFixture.swift" <<'SWIFT'
import Foundation

@main struct GenreFixture {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let cache = directory.appendingPathComponent("cache", isDirectory: true)
        let files = ["tagged.mp3", "tagged.m4a", "unknown.m4a", "untagged.mp3", "numeric.mp3"].map {
            directory.appendingPathComponent($0)
        }
        let expectations: [String?] = ["Progressive House", "Deep House", nil, nil, nil]
        let queue = DJAnalysisQueue(cacheDirectory: cache)
        queue.enqueue(files)
        while !queue.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        for (file, expected) in zip(files, expectations) {
            precondition(queue.results[file] != nil)
            precondition(queue.results[file]?.fileGenre == expected, "\(file): \(String(describing: queue.results[file]?.fileGenre))")
        }
        let cacheOnly = DJAnalysisQueue(cacheDirectory: cache, reader: { _ in nil })
        cacheOnly.enqueue(files)
        while !cacheOnly.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(cacheOnly.results == queue.results)

        // Simulate older persisted entries with neither version nor genre.
        for file in try FileManager.default.contentsOfDirectory(at: cache, includingPropertiesForKeys: nil) {
            var entry = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            entry.removeValue(forKey: "version")
            var metadata = entry["metadata"] as! [String: Any]
            metadata.removeValue(forKey: "fileGenre")
            entry["metadata"] = metadata
            try JSONSerialization.data(withJSONObject: entry).write(to: file)
        }
        let refreshed = DJAnalysisQueue(cacheDirectory: cache)
        refreshed.enqueue(files)
        while !refreshed.pending.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(refreshed.results == queue.results)
        print("PASS: embedded ID3 and iTunes genre, unknown and missing genre, versioned cache")
    }
}
SWIFT
swiftc -module-cache-path "$temp/modules" -swift-version 6 -default-isolation MainActor \
    "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" "$temp/GenreFixture.swift" -o "$temp/fixture"
"$temp/fixture" "$temp"
