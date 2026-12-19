import XCTest
@testable import Mocawave

final class StudioRestoreTests: XCTestCase {
    func testRequiresOriginalSourceAndAllSixFiles() throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try Data([1,2,3]).write(to: source)
        defer { try? FileManager.default.removeItem(at: source) }
        let entries = AgentAPI.stemNames.map {
            StemManifest.Entry(name: $0, file: $0 + ".flac", bytes: 10, rmsDb: -24)
        }
        var m = StemManifest(version: 1, model: "BS-Roformer",
            source: .init(path: source.resolvingSymlinksInPath().path, size: 3, duration: 10),
            stems: entries)
        XCTAssertTrue(StemClient.validStudioManifest(m, source: source))
        m.stems[0].bytes = 0
        XCTAssertFalse(StemClient.validStudioManifest(m, source: source))
        m.stems[0] = entries[1]
        XCTAssertFalse(StemClient.validStudioManifest(m, source: source))
        m.stems = entries
        m.source.size = 2
        XCTAssertFalse(StemClient.validStudioManifest(m, source: source))
        m.source.size = 3
        m.source.path = "/other/song.mp3"
        XCTAssertFalse(StemClient.validStudioManifest(m, source: source))
    }

    @MainActor func testIncompleteTransferLeavesExistingCacheUntouched() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = StemStore(root:root)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("input.mp3")
        try Data([1,2,3]).write(to: source)
        let m = StemManifest(version: 1, model: "test", source: .init(path: source.path),
            stems: [.init(name:"bass",file:"bass.flac",bytes:2)])
        for bytes in [2,1] {
            let dir = try await store.makeStaging()
            try StemManifest.encoder.encode(m).write(to: dir.appendingPathComponent("manifest.json"))
            try Data(repeating: 0, count: bytes).write(to: dir.appendingPathComponent("bass.flac"))
            do {
                _ = try await store.install(staging:dir,for:source)
                XCTAssertEqual(bytes,2)
            } catch {
                XCTAssertEqual(bytes,1)
            }
        }
        let cached = await store.cached(for:source)
        let url = try XCTUnwrap(cached?.files.first?.url)
        XCTAssertEqual(try Data(contentsOf:url).count,2)
    }

    func testOpeningChecksOnlyGET() throws {
        for base in [AgentAPI.studio,AgentAPI.defaultBase] {
            let api = AgentAPI(base:base)
            XCTAssertEqual(api.status(path:"/Music/A+B.mp3").httpMethod,"GET")
            XCTAssertEqual(api.stemFile(key:"x",name:"drums").httpMethod,"GET")
        }
    }

    func testCancelledRestoreSkipsFallback() async {
        let source = URL(fileURLWithPath:"/Music/unknown.mp3")
        let task = Task { () -> StemSet? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await StemClient.restore(source,agentPath:source.path) { _ in
                XCTFail("Cancelled lookup started a download")
            }
        }
        let result = await task.value
        XCTAssertNil(result)
    }
}
