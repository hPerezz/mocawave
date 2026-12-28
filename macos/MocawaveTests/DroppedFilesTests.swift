import XCTest
@testable import Mocawave

@MainActor
final class DroppedFilesTests: XCTestCase {
    func testFilesFromTheFinderGoIntoTheListAndTheLibraryOnce() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let pack = home.appendingPathComponent("Pack/Inside")
        try FileManager.default.createDirectory(at: pack, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let one = home.appendingPathComponent("One.wav"), two = pack.appendingPathComponent("Two.mp3"), text = home.appendingPathComponent("notes.txt")
        for (index, file) in [one, two, text].enumerated() { try Data(repeating: UInt8(index), count: 10 + index).write(to: file) }
        let session = DJBrowserSession(), before = session.allTracks.count
        let list = try session.makePlaylist("Dropped " + UUID().uuidString, [])
        defer { session.discardPlaylist(list) }
        XCTAssertTrue(session.takesFiles(.folder(list)))
        XCTAssertFalse(session.takesFiles(.all) || session.takesFiles(.discover) || session.takesFiles(.liveSet(UUID())))

        await session.take([one, home.appendingPathComponent("Pack"), text, one], into: .folder(list))
        XCTAssertEqual(session.folders[list]?.map(\.lastPathComponent), ["One.wav", "Two.mp3"])
        XCTAssertEqual(session.allTracks.count, before + 2)
        await session.take([one], into: .folder(list))
        XCTAssertEqual(session.folders[list]?.count, 2)
        XCTAssertTrue(session.importFeedback?.contains("Dropped") == true)
        // What is not music changes nothing.
        await session.take([text], into: .folder(list))
        XCTAssertEqual(session.folders[list]?.count, 2)
        XCTAssertEqual(session.importsInProgress, 0)
    }
}
