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
        let path = "/Music/Brisah/é #?%&'\".wav"
        let source = URL(fileURLWithPath: path)
        let alias = URL(fileURLWithPath: "/Music/Brisah/unused/../é #?%&'\".wav")
        let second = URL(fileURLWithPath: "/Music/Second.wav")
        let title = "Lost & Found <\"é\">"
        let artist = "Omaya & Brisah's"
        let playlist = "Set <1> & \"live\""
        let cues = [
            Cue(kind: .drop, time: 10.9879, confidence: 0.99),
            Cue(kind: .cue, time: 1.2349, confidence: 0, isManual: true, label: "Manual & <é>"),
            Cue(kind: .intro, time: 0, confidence: 0.9),
            Cue(kind: .build, time: 2, confidence: 0.5),
            Cue(kind: .build, time: 3, confidence: 0.49),
            Cue(kind: .outro, time: 20, confidence: 1),
            Cue(kind: .cue, time: 20.001, confidence: 1),
            Cue(kind: .cue, time: -1, confidence: 1),
            Cue(kind: .cue, time: .nan, confidence: 1),
            Cue(kind: .cue, time: .infinity, confidence: 1),
        ]
        let firstTrack = DJRekordboxXML.Track(url: source, title: title, artist: artist, duration: 20, cues: cues)
        let secondTrack = DJRekordboxXML.Track(url: second, title: "Second", artist: "", duration: nil,
                                              cues: [Cue(kind: .cue, time: 30.4569, confidence: 1)])
        let aliasTrack = DJRekordboxXML.Track(url: alias, title: title, artist: artist, duration: 20, cues: cues)
        let data = try DJRekordboxXML.encode(name: playlist, tracks: [firstTrack, secondTrack, aliasTrack])
        let document = try XMLDocument(data: data)
        precondition(document.rootElement()?.name == "DJ_PLAYLISTS")
        let collection = try nodes(document, "/DJ_PLAYLISTS/COLLECTION")
        precondition(collection.count == 1)
        precondition(attribute(collection[0], "Entries") == "2")
        let rows = try nodes(document, "/DJ_PLAYLISTS/COLLECTION/TRACK")
        precondition(rows.count == 2)
        precondition(rows.map { attribute($0, "TrackID") } == ["1", "2"])
        precondition(attribute(rows[0], "Name") == title)
        precondition(attribute(rows[0], "Artist") == artist)
        let location = attribute(rows[0], "Location")
        precondition(location.hasPrefix("file://localhost/"))
        precondition(location.contains("%C3%A9") || location.contains("e%CC%81"))
        for encoded in ["%20", "%23", "%3F", "%25", "%26", "%27", "%22"] {
            precondition(location.contains(encoded), "missing encoding: \(encoded) from \(location)")
        }
        let decoded = URL(string: location)!
        precondition(decoded.path == path)
        let lists = try nodes(document, "/DJ_PLAYLISTS/PLAYLISTS//NODE[@Type='1']")
        precondition(lists.count == 1)
        precondition(attribute(lists[0], "Name") == playlist)
        precondition(attribute(lists[0], "Entries") == "3")
        let refs = try nodes(document, "/DJ_PLAYLISTS/PLAYLISTS//NODE[@Type='1']/TRACK")
        precondition(refs.map { attribute($0, "Key") } == ["1", "2", "1"])
        let marks = try rows[0].nodes(forXPath: "./POSITION_MARK").map { $0 as! XMLElement }
        let starts = marks.compactMap { Double(attribute($0, "Start")) }
        precondition(starts == [0, 1.234, 10.987], "unexpected mark times: \(starts)")
        precondition(attribute(marks[1], "Name") == "Manual & <é>")
        precondition(marks.allSatisfy { attribute($0, "Type") == "0" && attribute($0, "Num") == "-1" })
        let secondMarks = try rows[1].nodes(forXPath: "./POSITION_MARK").map { $0 as! XMLElement }
        precondition(secondMarks.isEmpty)

        try rejects(name: "Bad", tracks: [.init(url: URL(string: "https://example.com/song.wav")!,
                                               title: "Remote", artist: "", duration: nil, cues: [])])
        try rejects(name: "Bad", tracks: [.init(url: URL(string: "file://remote.invalid/Music/song.wav")!,
                                               title: "Remote", artist: "", duration: nil, cues: [])])
        try rejects(name: "Bad\u{0001}", tracks: [firstTrack])
        try rejects(name: "Bad", tracks: [.init(url: source, title: "Bad\u{0001}", artist: "",
                                               duration: nil, cues: [])])
        print("PASS: Rekordbox XML structure, local URLs, escaping, repeated references and memory cues")
    }

    static func attribute(_ element: XMLElement, _ name: String) -> String {
        element.attribute(forName: name)?.stringValue ?? ""
    }

    static func nodes(_ document: XMLDocument, _ xpath: String) throws -> [XMLElement] {
        try document.nodes(forXPath: xpath).map { $0 as! XMLElement }
    }

    @MainActor static func rejects(name: String, tracks: [DJRekordboxXML.Track]) throws {
        do {
            _ = try DJRekordboxXML.encode(name: name, tracks: tracks)
        } catch {
            return
        }
        preconditionFailure("invalid XML input was accepted")
    }
}
SWIFT

swiftc -module-cache-path "$temp/modules" -swift-version 6 -default-isolation MainActor \
    -target "$(uname -m)-apple-macosx12.0" \
    "$temp/Dependencies.swift" "$repo/macos/Mocawave/Cues.swift" "$repo/macos/Mocawave/DJHeardSections.swift" "$repo/macos/Mocawave/DJCueCode.swift" "$repo/macos/Mocawave/DJRekordboxXML.swift" \
    "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
