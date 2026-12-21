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
        try Data([0xff]).write(to: playlist)
        do { _ = try DJPlaylistFile.read(playlist, allowed: []); fatalError("invalid encoding accepted") }
        catch DJPlaylistFile.ReadError.invalidUTF8 {}
        try Data(repeating: 65, count: 4 * 1024 * 1024 + 1).write(to: playlist)
        do { _ = try DJPlaylistFile.read(playlist, allowed: []); fatalError("oversized file accepted") }
        catch DJPlaylistFile.ReadError.inputTooLarge {}
        print("DJ playlist import fixture passed")
    }
}
