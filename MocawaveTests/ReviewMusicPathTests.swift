#if MOCA_LIVE_DEV
import XCTest
import Darwin
@testable import Mocawave

final class ReviewMusicPathTests: XCTestCase {
    func testSaveTranslatesOnlyMusicRootAndPreservesExternalPaths() throws {
        let fm = FileManager.default
        let tempPath = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(tempPath) }
        let temp = URL(fileURLWithPath: String(cString: tempPath), isDirectory: true)
        let fixture = temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: fixture) }
        let music = fixture.appendingPathComponent("Real Music", isDirectory: true)
        let alias = fixture.appendingPathComponent("Music", isDirectory: true)
        let external = fixture.appendingPathComponent("Music-backup", isDirectory: true)
        let queue = fixture.appendingPathComponent("Review", isDirectory: true)
        try fm.createDirectory(at: music, withIntermediateDirectories: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: music)
        try fm.createSymbolicLink(at: music.appendingPathComponent("Linked"), withDestinationURL: external)
        try fm.createSymbolicLink(at: external.appendingPathComponent("Music"), withDestinationURL: music)

        let source = alias.appendingPathComponent("Linked/Track #1.wav")
        let guide = alias.appendingPathComponent("Mocawave/Track #1", isDirectory: true)
        let anchor = ReviewAnchor(source: source, seconds: 12, selection: nil,
                                  duration: 30, guide: guide, grid: nil)
        let queued = try anchor.save("Inspect", in: queue, musicRoot: alias)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: queued)) as? [String: Any])
        let actual = music
        XCTAssertEqual(request["source"] as? String, actual.appendingPathComponent("Linked/Track #1.wav").path)
        XCTAssertEqual(request["guide"] as? String, actual.appendingPathComponent("Mocawave/Track #1").path)

        let externalSource = external.appendingPathComponent("Music/Track #1.wav")
        let externalGuide = actual.appendingPathComponent("Linked", isDirectory: true)
        let externalAnchor = ReviewAnchor(source: externalSource, seconds: 12, selection: nil,
                                          duration: 30, guide: externalGuide, grid: nil)
        let externalQueued = try externalAnchor.save("Inspect", in: queue, musicRoot: alias)
        let externalRequest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: externalQueued)) as? [String: Any])
        XCTAssertEqual(externalRequest["source"] as? String, externalSource.path)
        XCTAssertEqual(externalRequest["guide"] as? String, externalGuide.path)
    }
}
#endif
