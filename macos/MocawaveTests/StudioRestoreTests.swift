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

    private final class StudioTransport: URLProtocol {
        private static let lock = NSLock()
        private static var calls: [String] = []

        static func reset() { lock.lock(); defer { lock.unlock() }; calls = [] }
        static func methods() -> [String] { lock.lock(); defer { lock.unlock() }; return calls }

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lock.lock()
            Self.calls.append(request.httpMethod ?? "GET")
            let first = Self.calls.count == 1
            Self.lock.unlock()
            let body = first ? #"{"status":"queued","key":"job","position":1}"# : #"{"status":"unknown"}"#
            let response = HTTPURLResponse(url: request.url!, statusCode: first ? 202 : 404,
                                           httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func mockStudioSession() -> URLSession {
        StudioTransport.reset()
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StudioTransport.self]
        return URLSession(configuration: config)
    }

    func testExplicitStudioRequestNeverRepostsWhenJobDisappears() async {
        let source = URL(fileURLWithPath: "/Music/unused.mp3")
        let stems = StemClient(base: AgentAPI.studio, session: mockStudioSession())
        let stemResult = await stems.separate(source) { _ in }
        if case .success = stemResult { XCTFail("Unknown job should return a retryable failure") }
        XCTAssertEqual(StudioTransport.methods(), ["POST", "GET"])

        let midi = MidiClient(api: AgentAPI(midiBase: AgentAPI.studio, studioTempo: 120),
                              session: mockStudioSession())
        let midiResult = await midi.make(sourcePath: source.path) { _ in }
        if case .success = midiResult { XCTFail("Unknown job should return a retryable failure") }
        XCTAssertEqual(StudioTransport.methods(), ["POST", "GET"])
    }

    func testReopeningFollowsStudioJobWithoutSubmitting() async {
        let source = URL(fileURLWithPath: "/Music/unused.mp3")
        let stems = StemClient(base: AgentAPI.studio, session: mockStudioSession())
        let stemResult = await stems.existing(source) { _ in }
        XCTAssertNil(stemResult)
        XCTAssertEqual(StudioTransport.methods(), ["GET", "GET"])

        let midi = MidiClient(api: AgentAPI(midiBase: AgentAPI.studio, studioTempo: 120),
                              session: mockStudioSession())
        let midiResult = await midi.existing(sourcePath: source.path) { _ in }
        XCTAssertNil(midiResult)
        XCTAssertEqual(StudioTransport.methods(), ["GET", "GET"])
    }

    @MainActor func testStudioRestoreWaitsForActualTempo() async {
        var reads = 0
        let tempo = await AudioPlayerViewModel.awaitStudioTempo {
            reads += 1
            return reads < 3 ? nil : 126.4
        }
        XCTAssertEqual(tempo, 126.4)
    }

    @MainActor func testRestoreWithoutTempoTimesOutWithoutInventing120() async {
        let tempo = await AudioPlayerViewModel.awaitStudioTempo(timeout: 0) { nil }
        XCTAssertNil(tempo)
        for bpm in [0, 19.9, 400.1, .nan, .infinity] {
            let invalid = await AudioPlayerViewModel.awaitStudioTempo(timeout: 0) { bpm }
            XCTAssertNil(invalid)
        }
        for bpm in [20.0, 400.0] {
            let valid = await AudioPlayerViewModel.awaitStudioTempo(timeout: 0) { bpm }
            XCTAssertEqual(valid, bpm)
        }
    }

    @MainActor func testCancelledTempoWaitDoesNotReturnDefault() async {
        let task = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await AudioPlayerViewModel.awaitStudioTempo { 120 }
        }
        let tempo = await task.value
        XCTAssertNil(tempo)
    }

    @MainActor func testCancelledStudioPreparationDoesNotSubmit() async {
        let session = mockStudioSession()
        let began = expectation(description: "Tempo wait began")
        let task = Task { @MainActor in
            var firstRead = true
            let client = await AudioPlayerViewModel.prepareStudioMidiClient(current: {
                if firstRead {
                    began.fulfill()
                    firstRead = false
                }
                return nil
            }, makeClient: {
                MidiClient(api: AgentAPI(midiBase: AgentAPI.studio, studioTempo: $0), session: session)
            })
            guard let client else { return }
            _ = await client.make(sourcePath: "/Music/unused.mp3") { _ in }
        }
        await fulfillment(of: [began], timeout: 1)
        task.cancel()
        await task.value
        XCTAssertEqual(StudioTransport.methods(), [])
    }

    func testOpeningChecksOnlyGET() throws {
        for base in [AgentAPI.studio,AgentAPI.defaultBase] {
            let api = AgentAPI(base:base)
            XCTAssertEqual(api.status(path:"/Music/A+B.mp3").httpMethod,"GET")
            XCTAssertEqual(api.stemFile(key:"x",name:"drums").httpMethod,"GET")
        }
    }

    func testMidiAlreadyHereIsKeptWhenOnlyTheTagsChanged() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func manifest(_ path: String, size: Int, bpm: Double) throws -> MidiManifest {
            try StemManifest.decoder.decode(MidiManifest.self, from: Data("""
            {"version":1,"source":{"path":"\(path)","size":\(size)},"bpm":\(bpm),"tick0_seconds":0,"parts":{},"files":[{"name":"bass.mid","kind":"midi","part":"bass","bytes":4}]}
            """.utf8))
        }
        let here = try manifest("/Music/a.mp3", size: 10, bpm: 124)
        XCTAssertNil(MidiClient.kept(in: dir, like: here, sourcePath: "/Music/a.mp3"))
        try StemManifest.encoder.encode(here).write(to: dir.appendingPathComponent("manifest.json"))
        let offered = try manifest("/Music/a.mp3", size: 12, bpm: 124)
        XCTAssertEqual(MidiClient.kept(in: dir, like: offered, sourcePath: "/Music/a.mp3")?.manifest.source.size, 10)
        XCTAssertNil(MidiClient.kept(in: dir, like: offered, sourcePath: "/Music/b.mp3"))
        XCTAssertNil(MidiClient.kept(in: dir, like: try manifest("/Music/a.mp3", size: 12, bpm: 126), sourcePath: "/Music/a.mp3"))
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
