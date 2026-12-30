#!/bin/zsh
# What the app hands over for the cloud copy: its analyses, tags, sets and finished stems. Never chats, the rekordbox library or half-made stems.
set -euo pipefail
repo=${0:A:h:h:h}; M=$repo/macos/Mocawave; temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation

@main struct Fixture {
    static func main() async throws {
        let support = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("Library/Application Support"), disk = FileManager.default
        func put(_ name: String, _ text: String = "{}") throws {
            let file = support.appendingPathComponent(name)
            try disk.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        for name in ["Mocawave-1.6/DJTags.json", "Mocawave-1.6/DJSetChats.json", "Mocawave-1.6/DJRekordbox.json", "Mocawave-1.6/DJAnalysis/a.json", "Mocawave-1.6/DJAnalysis/.hidden",
                     "mocawave/cues.json", "mocawave/dev-live-set.json", "mocawave/stems/done/manifest.json", "mocawave/stems/done/bass.flac", "mocawave/stems/half/bass.flac"] { try put(name) }
        let first = DJCloudCopy.library(support: support, sets: Data("[1]".utf8))
        let names = Set(first.files.keys)
        precondition(names == Set(["sets.json", "playlists.json"] + ["Mocawave-1.6/DJTags.json", "Mocawave-1.6/DJAnalysis/a.json", "mocawave/cues.json", "mocawave/stems/done/manifest.json",
                                                   "mocawave/stems/done/bass.flac"].map { "Application Support/" + $0 }), "\(names)")
        precondition(first.root.lastPathComponent == "Library" && names.allSatisfy { first.lists[$0] != nil || disk.fileExists(atPath: first.root.appendingPathComponent($0).path) })
        precondition(DJCloudCopy.library(support: support, sets: Data("[1]".utf8)).mark == first.mark)
        precondition(DJCloudCopy.library(support: support, sets: Data("[2]".utf8)).mark != first.mark)
        precondition(DJCloudCopy.library(support: support, sets: Data("[1]".utf8), playlists: Data("[3]".utf8)).mark != first.mark)
        try put("Mocawave-1.6/DJTags.json", "{\"a\":1}")
        precondition(DJCloudCopy.library(support: support, sets: Data("[1]".utf8)).mark != first.mark)
        let old = try JSONDecoder().decode(DJSetAgent.State.self, from: Data(#"{"listener":"opus","key":false,"astra":false,"claude":true,"ears":false,"ffmpeg":true}"#.utf8))
        precondition(old.cloud == nil)
        print("PASS: only the library is handed over, and only when it changed")
    }
}
SWIFT
swiftc -parse-as-library -swift-version 5 -default-isolation MainActor -target arm64-apple-macosx12.0 -module-cache-path "$temp/mc" $M/{DJPlaylist,Camelot,DJLiveSet,DJSetSchedule,DJTimedSet,DJAnalysisQueue,DJSetAgent,DJHeardSections,DJTags,DJTrackSignals,DJSound,DJRekordboxLibrary,DJCueCode,DJPlaylistShelf,DJCloudCopy}.swift "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture" "$temp"
