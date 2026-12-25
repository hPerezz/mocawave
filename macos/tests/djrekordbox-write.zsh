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
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let base = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let music = base.appendingPathComponent("Music", isDirectory: true)
        try fm.createDirectory(at: music, withIntermediateDirectories: true)
        let source = music.appendingPathComponent("original.wav")
        let original = Data("source audio placeholder".utf8)
        try original.write(to: source)
        let track = DJRekordboxXML.Track(url: source, title: "Lost & Found", artist: "Omaya",
                                       duration: 20, cues: [Cue(kind: .intro, time: 0, confidence: 1)])
        let data = try DJRekordboxXML.encode(name: "Test & Set", tracks: [track])
        let first = try DJRekordboxWriter.save(data, name: "Set", musicRoot: music)
        let exportDir = music.appendingPathComponent("Mocawave/Rekordbox", isDirectory: true)
        precondition(first.path == exportDir.appendingPathComponent("Set.xml").path)
        let roundtrip = try XMLDocument(contentsOf: first)
        let rows = try roundtrip.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK") as! [XMLElement]
        precondition(rows.count == 1)
        precondition(rows[0].attribute(forName: "Name")?.stringValue == "Lost & Found")
        let initial = try Data(contentsOf: first)
        precondition(initial == data)

        let second = try DJRekordboxWriter.save(data, name: "Set", musicRoot: music)
        precondition(second != first)
        precondition(second.pathExtension == "xml")
        let symlink = exportDir.appendingPathComponent("Link.xml")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: source)
        let linkSave = try DJRekordboxWriter.save(data, name: "Link", musicRoot: music)
        precondition(linkSave != symlink)
        let dangling = exportDir.appendingPathComponent("Dangling.xml")
        let missing = base.appendingPathComponent("missing")
        try fm.createSymbolicLink(at: dangling, withDestinationURL: missing)
        let danglingSave = try DJRekordboxWriter.save(data, name: "Dangling", musicRoot: music)
        precondition(danglingSave != dangling)
        precondition(!fm.fileExists(atPath: missing.path))
        let sourceLink = try fm.destinationOfSymbolicLink(atPath: symlink.path)
        precondition(sourceLink == source.path)
        let missingLink = try fm.destinationOfSymbolicLink(atPath: dangling.path)
        precondition(missingLink == missing.path)

        var traversalSaves = [URL]()
        for name in ["../../outside", "/absolute/path", "..", ".", "nested/file", "back\\slash"] {
            do {
                let saved = try DJRekordboxWriter.save(data, name: name, musicRoot: music)
                precondition(saved.deletingLastPathComponent().path == exportDir.path)
                precondition(saved.pathExtension == "xml")
                traversalSaves.append(saved)
            } catch {
                // Rejecting unsafe names and sanitizing them are both safe.
            }
        }
        precondition(!fm.fileExists(atPath: base.appendingPathComponent("outside.xml").path))
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        for component in ["Mocawave", "Mocawave/Rekordbox"] {
            let isolated = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: isolated, withIntermediateDirectories: true)
            let link = isolated.appendingPathComponent(component)
            try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: link, withDestinationURL: outside)
            try rejects { try DJRekordboxWriter.save(data, name: "Escaped", musicRoot: isolated) }
        }
        let outsideFiles = try fm.contentsOfDirectory(atPath: outside.path)
        precondition(outsideFiles.isEmpty)

        let cancelled = Task.detached {
            withUnsafeCurrentTask { task in task?.cancel() }
            return try DJRekordboxWriter.save(data, name: "Cancelled", musicRoot: music)
        }
        do {
            _ = try await cancelled.value
            preconditionFailure("cancelled save succeeded")
        } catch {}
        try rejects { try DJRekordboxWriter.save(Data(), name: "Empty", musicRoot: music) }

        let concurrent = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try DJRekordboxWriter.save(data, name: "Concurrent", musicRoot: music)
                }
            }
            var urls = [URL]()
            for try await url in group { urls.append(url) }
            return urls
        }
        precondition(Set(concurrent).count == 8)
        let saved = [first, second, linkSave, danglingSave] + traversalSaves + concurrent
        for url in saved {
            let bytes = try Data(contentsOf: url)
            precondition(bytes == data)
        }
        let contents = try fm.contentsOfDirectory(atPath: exportDir.path)
        precondition(Set(contents) == Set((saved + [symlink, dangling]).map(\.lastPathComponent)),
                     "unexpected export directory entries: \(contents)")
        let sourceBytes = try Data(contentsOf: source)
        precondition(sourceBytes == original)
        print("PASS: Rekordbox export roundtrip, safe destination, collisions, concurrent saves, cancellation and cleanup")
    }

    static func rejects(_ operation: () throws -> URL) throws {
        do {
            _ = try operation()
        } catch {
            return
        }
        preconditionFailure("unsafe save succeeded")
    }
}
SWIFT

swiftc -module-cache-path "$temp/modules" -swift-version 6 -default-isolation MainActor \
    -target "$(uname -m)-apple-macosx12.0" \
    "$temp/Dependencies.swift" "$repo/macos/Mocawave/Cues.swift" "$repo/macos/Mocawave/DJCueCode.swift" "$repo/macos/Mocawave/DJRekordboxXML.swift" \
    "$repo/macos/Mocawave/DJRekordboxWriter.swift" "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture" "$temp"
