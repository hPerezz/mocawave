import SwiftUI
import XCTest
@testable import Mocawave

/// A song copied to a folder of the Mac, from the menu or by dragging it.
@MainActor
final class DJFolderCopyTests: XCTestCase {
    private var root: URL!
    private var saved: Data?
    private let key = "DJFolderStore.bookmarks.v1"

    override func setUp() async throws {
        saved = UserDefaults.standard.data(forKey: key)
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        root = root.standardizedFileURL
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(saved, forKey: key)
        try? FileManager.default.removeItem(at: root)
    }

    nonisolated deinit {}

    private func folder(_ name: String, _ songs: [String: String] = [:]) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (song, sound) in songs { try Data(sound.utf8).write(to: folder.appendingPathComponent(song)) }
        return folder.standardizedFileURL
    }

    private func names(_ folder: URL) throws -> [String] { try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() }

    func testNothingIsReplacedAndTheOriginalStays() throws {
        let from = try folder("House", ["Song.wav": "one"]), to = try folder("D&B", ["Song.wav": "another"]), song = from.appendingPathComponent("Song.wav")
        let copy = try XCTUnwrap(DJFolderCopy.copy(song, into: to, beside: [to.appendingPathComponent("Song.wav")]))
        XCTAssertEqual(copy.lastPathComponent, "Song 2.wav")
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "one")
        XCTAssertEqual(try String(contentsOf: to.appendingPathComponent("Song.wav"), encoding: .utf8), "another")
        XCTAssertEqual(try names(from), ["Song.wav"])
        XCTAssertNil(try DJFolderCopy.copy(song, into: to, beside: [copy]), "the folder has this song already")
        XCTAssertThrowsError(try DJFolderCopy.copy(from.appendingPathComponent("Gone.wav"), into: to, beside: []))
        XCTAssertEqual(try names(to), ["Song 2.wav", "Song.wav"], "no half copies left behind")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: to.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: to.path) }
        XCTAssertThrowsError(try DJFolderCopy.copy(song, into: to, beside: [])) { XCTAssertTrue($0 is DJFolderCopy.Problem, "\($0)") }
    }

    func testTheCopyShowsInTheFolderAndTheLibraryKeepsOneSong() async throws {
        let from = try folder("House", ["Song.wav": "one"]), to = try folder("D&B", ["Other.wav": "two"]), song = from.appendingPathComponent("Song.wav")
        let session = DJBrowserSession(), other = to.appendingPathComponent("Other.wav")
        session.finishScan(folder: from, tracks: [song], playlists: [])
        session.finishScan(folder: to, tracks: [other], playlists: [])
        XCTAssertEqual(session.diskFolders, [to, from])
        XCTAssertFalse(session.holds(song, in: to))
        await session.add(song, toFolder: to).value
        let copy = to.appendingPathComponent("Song.wav")
        XCTAssertEqual(session.folders[to], [other, copy])
        XCTAssertEqual(session.folders[from], [song])
        XCTAssertEqual(session.allTracks.count, 2, "a copy is not a new song, not even for a moment")
        XCTAssertTrue(session.holds(song, in: to))
        await session.add(song, toFolder: to).value
        XCTAssertEqual(try names(to), ["Other.wav", "Song.wav"])
        XCTAssertEqual(session.importsInProgress, 0)
    }

    func testANewFolderGoesBesideTheOthers() async throws {
        let from = try folder("House", ["Song.wav": "one"]), song = from.appendingPathComponent("Song.wav"), session = DJBrowserSession()
        session.finishScan(folder: from, tracks: [song], playlists: [])
        XCTAssertEqual(session.newFolderPlace.path, root.path)
        XCTAssertNotNil(session.make(.init(kind: .folder, track: song), called: "House"))
        XCTAssertNotNil(session.make(.init(kind: .folder, track: song), called: " . "))
        XCTAssertNil(session.make(.init(kind: .folder, track: song), called: "Garage"))
        let made = try XCTUnwrap(session.diskFolders.first { $0.lastPathComponent == "Garage" })
        for _ in 0..<200 where session.folders[made]?.isEmpty != false { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(session.folders[made]?.map(\.lastPathComponent), ["Song.wav"])
        XCTAssertEqual(try names(made), ["Song.wav"])
    }
}
