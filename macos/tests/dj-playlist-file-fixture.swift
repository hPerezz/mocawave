import Foundation

@main struct Fixture {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("A song.mp3")
        let b = root.appendingPathComponent("nested/B.wav")
        let c = root.appendingPathComponent("C.flac")
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.wav")
        let playlist = root.appendingPathComponent("set.m3u8")
        let contents = "\u{FEFF}#EXTM3U\r\n#EXTINF:180, A\r\nA song.mp3\nnested/B.wav\n\(c.absoluteString)\n\(a.path)\n../outside.wav\nhttps://example.com/a.mp3\nfile://server\(b.path)\nmissing.mp3\n"
        try Data(contents.utf8).write(to: playlist)
        let result = try DJPlaylistFile.read(playlist, allowed: [b, a, outside, c])
        precondition(result == [a, b, c], "Unexpected result: \(result)")
        let report = try DJPlaylistFile.readReport(playlist, allowed: [b, a, outside, c])
        precondition(report.tracks == result && report.unresolvedCount == 4)
        let rescanned = try DJPlaylistFile.readReport(playlist, allowed: [b, a, outside, c, root.appendingPathComponent("missing.mp3")])
        precondition(rescanned.tracks.count == 4 && rescanned.unresolvedCount == 3)
        let open = try DJPlaylistFile.readReport(playlist, authorized: .init([a]), reachable: { $0 == b })
        precondition(open.tracks == [a, b] && open.unresolvedCount == 5, "Unexpected report: \(open)")
        try Data("#EXTM3U\n#Comment\n".utf8).write(to: playlist)
        let empty = try DJPlaylistFile.readReport(playlist, allowed: [a])
        precondition(empty.tracks.isEmpty && empty.unresolvedCount == 0)
        try Data("missing.mp3\n".utf8).write(to: playlist)
        let unavailable = try DJPlaylistFile.readReport(playlist, allowed: [a])
        precondition(unavailable.tracks.isEmpty && unavailable.unresolvedCount == 1)
        try Data([0xff]).write(to: playlist)
        do { _ = try DJPlaylistFile.read(playlist, allowed: []); fatalError("invalid encoding accepted") }
        catch DJPlaylistFile.ReadError.invalidUTF8 {}
        try Data(repeating: 65, count: 4 * 1024 * 1024 + 1).write(to: playlist)
        do { _ = try DJPlaylistFile.read(playlist, allowed: []); fatalError("oversized file accepted") }
        catch DJPlaylistFile.ReadError.inputTooLarge {}
        print("DJ playlist import fixture passed")
    }
}
