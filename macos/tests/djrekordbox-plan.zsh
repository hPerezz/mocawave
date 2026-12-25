#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

cat > "$temp/Dependencies.swift" <<'SWIFT'
import SwiftUI

enum MocaTheme {
    enum Cue {
        static let introOutro = Color.white
        static let build = Color.white
        static let drop = Color.white
        static let breakdown = Color.white
    }
}
SWIFT

cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation

@main struct Fixture {
    @MainActor static func main() throws {
        let first = URL(fileURLWithPath: "/Music/First.wav")
        let empty = URL(fileURLWithPath: "/Music/Empty.wav")
        let unknownDuration = URL(fileURLWithPath: "/Music/Unknown.wav")
        let unanalysed = URL(fileURLWithPath: "/Music/No Analysis.aiff")
        let cached = URL(fileURLWithPath: "/Music/Cached.wav")
        let cue = Cue(kind: .intro, time: 1, confidence: 0.9)
        let lowConfidence = Cue(kind: .drop, time: 2, confidence: 0.5)
        let boundary = Cue(kind: .outro, time: 9, confidence: 1)
        let report = try DJRekordboxPlan.make(
            name: "Set & Live",
            urls: [first, empty, first, unknownDuration, unanalysed, empty, cached],
            metadata: [
                first: .init(title: "Studio Title", artist: "Artist", duration: 90),
                unknownDuration: .init(title: "Known metadata", artist: nil, duration: 100),
            ],
            open: [
                first: .init(duration: 9, cues: [cue, lowConfidence, boundary]),
                empty: .init(duration: 20, cues: []),
                unknownDuration: .init(duration: nil, cues: [cue]),
            ],
            closed: [
                first: .init(duration: 30, cues: [boundary]),
                empty: .init(duration: 30, cues: [cue]),
                unknownDuration: .init(duration: 30, cues: [cue]),
                cached: .init(duration: 30, cues: [cue]),
            ]
        )
        precondition(report.entries == 7)
        precondition(report.uniqueTracks == 5)
        precondition(report.marks == 2)
        precondition(report.withoutCues == [empty, unknownDuration, unanalysed])
        precondition(report.skippedCues == 3)

        let document = try XMLDocument(data: report.data)
        let rows = try document.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK").map { $0 as! XMLElement }
        precondition(rows.map { attr($0, "Name") } == ["Studio Title", "Empty", "Known metadata", "No Analysis", "Cached"])
        precondition(attr(rows[0], "Artist") == "Artist")
        precondition(attr(rows[0], "TotalTime") == "9")
        let playlists = try document.nodes(forXPath: "/DJ_PLAYLISTS/PLAYLISTS//NODE[@Type='1']").map { $0 as! XMLElement }
        precondition(playlists.count == 1)
        precondition(attr(playlists[0], "Name") == "Set & Live")
        let refs = try playlists[0].nodes(forXPath: "./TRACK").map { $0 as! XMLElement }
        precondition(refs.map { attr($0, "Key") } == ["1", "2", "1", "3", "4", "2", "5"])
        for (index, row) in rows.enumerated() {
            let marks = try row.nodes(forXPath: "./POSITION_MARK").map { $0 as! XMLElement }
            let starts = marks.map { attr($0, "Start") }
            precondition(starts == ([0, 4].contains(index) ? ["1.000"] : []))
        }
        print("PASS: Rekordbox export planning, source precedence, playlist order and per-track report")
    }

    static func attr(_ element: XMLElement, _ name: String) -> String {
        element.attribute(forName: name)?.stringValue ?? ""
    }
}
SWIFT

swiftc -module-cache-path "$temp/modules" -swift-version 6 -default-isolation MainActor \
    -target "$(uname -m)-apple-macosx12.0" \
    "$temp/Dependencies.swift" "$repo/macos/Mocawave/Cues.swift" "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" \
    "$repo/macos/Mocawave/DJCueCode.swift" "$repo/macos/Mocawave/DJRekordboxXML.swift" "$repo/macos/Mocawave/DJRekordboxPlan.swift" \
    "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
