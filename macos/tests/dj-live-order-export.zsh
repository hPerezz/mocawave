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
        static let breakdown = Color.white, verse = Color.white
    }
}
SWIFT

cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation

@main struct Fixture {
    @MainActor static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let suite = "DJLiveOrderExport.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let tracks = ["Alpha", "Beta", "Anchor"].map { root.appendingPathComponent($0 + ".wav") }
        for track in tracks { try Data([1]).write(to: track) }
        let a = tracks[0], b = tracks[1], anchor = tracks[2]
        let original = [[a, b, anchor], [b, anchor, a], [anchor, a, b]]
        let store = DJLiveSetStore(defaults: defaults)
        var draft = DJLiveSet(name: "Reordered", sources: [root], orders: original,
                              selected: 1, minutes: 15, anchor: anchor, offset: "01:00", at: 10)
        try store.save(draft)
        draft = DJLiveSetStore(defaults: defaults).sets[0]
        draft.orders[1] = DJSetReorder.moving(a, to: anchor, edge: .before,
            in: draft.orders[1], displayed: draft.orders[1])!
        try DJLiveSetStore(defaults: defaults).save(draft)
        let reopened = DJLiveSetStore(defaults: defaults).sets[0]
        let expected = [b, a, anchor]
        precondition(reopened.orders == [original[0], expected, original[2]])
        precondition(reopened.selected == 1 && reopened.anchor == anchor && reopened.offset == "01:00")
        let durations: [URL: Double] = [a: 300, b: 300, anchor: 360]
        let entries = try DJTimedSet.plan(urls: reopened.orders[reopened.selected],
            durations: durations, target: Double(reopened.minutes * 60),
            anchor: reopened.anchor, impact: 60, at: Double(reopened.at * 60))
        precondition(entries.map(\.url) == expected)
        for (entry, start, overlap) in zip(entries, zip([0.0, 270, 540], [0.0, 30, 30])).map({ ($0.0, $0.1.0, $0.1.1) }) {
            precondition(abs(entry.start - start) < 0.001 && abs(entry.overlap - overlap) < 0.001)
        }
        precondition(abs(entries.last!.start + 60 - 600) < 0.001)
        precondition(abs(entries.last!.start + entries.last!.duration - 900) < 0.001)

        let folder = try DJTimedSetExport.save(name: reopened.name, entries: entries, metadata: [:],
            cues: [:], anchor: reopened.anchor, impact: 600, musicRoot: root)
        let playlist = try DJPlaylistFile.read(folder.appendingPathComponent("Reordered.m3u8"), allowed: Set(tracks))
        precondition(playlist == expected)

        let document = try XMLDocument(contentsOf: folder.appendingPathComponent("Rekordbox.xml"))
        let collection = try document.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK") as! [XMLElement]
        let ids = Dictionary(uniqueKeysWithValues: collection.map {
            ($0.attribute(forName: "TrackID")!.stringValue!, $0.attribute(forName: "Name")!.stringValue!)
        })
        let references = try document.nodes(forXPath: "/DJ_PLAYLISTS/PLAYLISTS/NODE/NODE/TRACK") as! [XMLElement]
        precondition(references.map { ids[$0.attribute(forName: "Key")!.stringValue!]! } == ["Beta", "Alpha", "Anchor"])
        let marks = try document.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK[@Name='Anchor']/POSITION_MARK[@Name='IMPACT']") as! [XMLElement]
        precondition(marks.count == 1 && marks[0].attribute(forName: "Start")!.stringValue == "60.000")

        let csv = try String(contentsOf: folder.appendingPathComponent("Schedule.csv"), encoding: .utf8)
        let rows = csv.components(separatedBy: "\r\n")
        precondition(Array(rows.dropFirst()) == [
            "1,\"Beta\",\"\",0.000,300.000,300.000,0.000,",
            "2,\"Alpha\",\"\",270.000,570.000,300.000,30.000,",
            "3,\"Anchor\",\"\",540.000,900.000,360.000,30.000,600.000",
            ""
        ])
        let m3u = try String(contentsOf: folder.appendingPathComponent("Reordered.m3u8"), encoding: .utf8)
        precondition(m3u.hasPrefix("#EXTM3U\n#EXTINF:300,Beta\n"))
        // The shared library keeps every set in one file, and a second export replaces it whole.
        let prepared = try DJTimedSetExport.prepare(entries: entries, metadata: [:], cues: [:], anchor: anchor, impact: 600).tracks
        for names in [["One"], ["One", "Two"]] {
            let shared = try DJTimedSetExport.saveLibrary(names.map { .init(name: $0, tracks: prepared) }, musicRoot: root)
            let library = try XMLDocument(contentsOf: shared)
            let playlists = try library.nodes(forXPath: "/DJ_PLAYLISTS/PLAYLISTS/NODE/NODE[@Name='Mocawave']/NODE") as! [XMLElement]
            precondition(playlists.map { $0.attribute(forName: "Name")!.stringValue! } == names)
            precondition(playlists.allSatisfy { $0.childCount == 3 })
            let collected = try library.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK").count
            precondition(collected == 3)
        }
        print("PASS: persisted alternative B reorder, timing and XML/M3U8/CSV playlist order")
    }
}
SWIFT

swiftc -module-cache-path "$temp/modules" -swift-version 6 -default-isolation MainActor \
    -target "$(uname -m)-apple-macosx12.0" \
    "$temp/Dependencies.swift" "$repo/macos/Mocawave/Cues.swift" "$repo/macos/Mocawave/DJHeardSections.swift" \
    "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" \
    "$repo/macos/Mocawave/DJSetSchedule.swift" "$repo/macos/Mocawave/DJTrackName.swift" "$repo/macos/Mocawave/DJLiveSet.swift" "$repo/macos/Mocawave/DJTimedSet.swift" \
    "$repo/macos/Mocawave/DJTimedSetExport.swift" "$repo/macos/Mocawave/DJCueCode.swift" "$repo/macos/Mocawave/DJRekordboxXML.swift" \
    "$repo/macos/Mocawave/DJPlaylistFile.swift" "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture" "$temp"
