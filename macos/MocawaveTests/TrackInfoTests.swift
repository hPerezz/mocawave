import XCTest
@testable import Mocawave

// Simulate an absent agent even in sandboxed builds without network access.
private final class RefusedConnection: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
    }
    override func stopLoading() {}
}

final class TrackInfoTests: XCTestCase {
    /// Real response from the dj-stack agent for "Rafael Cerato - Distain" (mood/why trimmed).
    static let distain = #"""
{"status":"ready","info":{"artist":"Rafael Cerato","title":"Distain","mix":"","labels":{"style":{"value":"Deep & Organic","agree":["Our audio analysis","Beatport"],"of":3},"genre":{"value":"Deep House","source":"Beatport"},"sub_genre":null,"energy":{"value":4,"source":"Our audio analysis"},"bpm":{"value":114.8,"source":"Our audio analysis"},"key":{"value":"D Minor","source":"Beatport"},"year":{"value":"2017","source":"Beatport"},"label":{"value":"Einmusika Recordings","source":"Beatport"},"beatport_url":"https://www.beatport.com/track/-/18144725"},"sources":[{"name":"Our audio analysis","kind":"audio","origin":"analysis","genre":"Downtempo & Warmup","style":null,"styles":[{"label":"Deep House","p":0.214},{"label":"Ambient","p":0.156},{"label":"House","p":0.143}],"energy":4,"lufs":-10.8,"bpm":114.8,"key":"Dm","camelot":"7A","key_strength":0.87,"sub_pct":57.0,"bass_pct":22.9,"groove":"4x4"},{"name":"Beatport","kind":"store","genre":"Deep House","sub_genre":"","label":"Einmusika Recordings","year":"2017","bpm":165,"key":"D Minor","url":"https://www.beatport.com/track/-/18144725","match":5.3},{"name":"Apple Music","kind":"store","genre":"House","year":"2017","album":"Antika - Single"},{"name":"Deezer","kind":"store","bpm":null,"year":"2017"},{"name":"File tag","kind":"tag","genre":"Электронная музыка"}]}}
"""#

    func testFooterReleaseHandlesPartialMetadata() throws {
        guard case .ready(let info) = TrackInfoClient.shared.decode(Data(Self.distain.utf8)) else {
            return XCTFail("Expected track info")
        }
        var labels = info.labels
        XCTAssertEqual(labels.releaseLine, "Einmusika Recordings · 2017")
        labels.year = nil
        XCTAssertEqual(labels.releaseLine, "Einmusika Recordings")
        labels.year = info.labels.year
        labels.label = nil
        XCTAssertEqual(labels.releaseLine, "2017")
        labels.year = nil
        XCTAssertNil(labels.releaseLine)
    }

    func testDecodesAgentResponse() throws {
        let state = TrackInfoClient.shared.decode(Data(Self.distain.utf8))
        guard case .ready(let info) = state else { return XCTFail("expected ready, got \(state)") }
        XCTAssertEqual(info.storeSources.map { $0.name }, ["Beatport", "Apple Music", "Deezer"])
        XCTAssertEqual(info.localSources.map { $0.name }, ["Our audio analysis", "File tag"])
        XCTAssertEqual(info.artist, "Rafael Cerato")
        XCTAssertEqual(info.labels.style?.value, "Deep & Organic")
        XCTAssertEqual(info.labels.style?.agree, ["Our audio analysis", "Beatport"])
        XCTAssertEqual(info.labels.style?.of, 3)
        XCTAssertEqual(info.labels.bpm?.source, "Our audio analysis")
        XCTAssertEqual(info.labels.bpm?.value.description, "114.8")
        XCTAssertEqual(info.labels.year?.value.description, "2017")
        XCTAssertEqual(info.sources.first?.kind, "audio")
        XCTAssertEqual(info.sources.first(where: { $0.name == "Beatport" })?.label, "Einmusika Recordings")
        XCTAssertNotNil(info.sources.first?.styles?.first)
    }

    func testLocalAnalysisDisplaysDetailRowsAndKeepsStoreSourcesSeparate() {
        guard case .ready(let info) = TrackInfoClient.shared.decode(Data(Self.distain.utf8)),
              let audio = info.localSources.first(where: { $0.kind == "audio" }),
              let tag = info.localSources.first(where: { $0.kind == "tag" }) else {
            return XCTFail("Expected local audio analysis and file tags")
        }
        let analysis = SourceDropdown(source: audio, beatportURL: nil,
                                      agrees: info.labels.style?.agree.contains(audio.name) ?? false)
        let localRows = Dictionary(uniqueKeysWithValues: analysis.rows)
        XCTAssertEqual(localRows["Genre"], "Downtempo & Warmup")
        // The measured values are read, but the track details show them once, so this list does not repeat them.
        XCTAssertEqual(audio.energy, 4)
        XCTAssertEqual(audio.lufs ?? 0, -10.8, accuracy: 0.01)
        XCTAssertEqual(audio.groove, "4x4")
        XCTAssertEqual(audio.styles?.prefix(3).map(\.label), ["Deep House", "Ambient", "House"])
        XCTAssertTrue(["Energy", "LUFS", "Groove", "Model"].allSatisfy { localRows[$0] == nil })
        XCTAssertTrue(analysis.agrees)
        XCTAssertEqual(SourceDropdown(source: tag, beatportURL: nil, agrees: false).rows.first?.1,
                       "Электронная музыка")
        XCTAssertEqual(info.storeSources.map(\.name), ["Beatport", "Apple Music", "Deezer"])
    }

    func testQueuedAndErrorEnvelopes() {
        let client = TrackInfoClient.shared
        XCTAssertEqual(client.decode(Data(#"{"status":"queued","position":3}"#.utf8)), .queued(position: 3))
        XCTAssertEqual(client.decode(Data(#"{"status":"running","position":1}"#.utf8)), .queued(position: 1))
        XCTAssertEqual(client.decode(Data(#"{"status":"error","error":"boom"}"#.utf8)), .failed("boom"))
        XCTAssertEqual(client.decode(Data("not json".utf8)), .failed("unreadable response"))
        // The agent doesn't know the path yet (POST lost): keep going and post again, never "failed"/"offline".
        XCTAssertEqual(client.decode(Data(#"{"status":"unknown"}"#.utf8)), .queued(position: -1))
    }

    func testStoresOfflineFlag() {
        let json = #"{"status":"ready","info":{"labels":{},"sources":[{"name":"Our audio analysis","kind":"audio","genre":"House & Disco"}],"stores_offline":true}}"#
        guard case .ready(let info) = TrackInfoClient.shared.decode(Data(json.utf8)) else { return XCTFail("expected ready") }
        XCTAssertEqual(info.storesOffline, true)
        XCTAssertEqual(info.sources.count, 1)
    }

    func testFeatureFlagOffByDefault() {
        // Regular (offline-first) builds have no MOCA_TRACK_INFO flag; only the env var can turn it on.
        #if !MOCA_TRACK_INFO
        XCTAssertEqual(FeatureFlags.trackInfo, ProcessInfo.processInfo.environment["MOCA_TRACK_INFO"] == "1")
        #endif
    }

    func testLabelValueFormatting() {
        XCTAssertEqual(LabelValue.number(122).description, "122")
        XCTAssertEqual(LabelValue.number(114.8).description, "114.8")
        XCTAssertEqual(LabelValue.text("D Minor").description, "D Minor")
    }

    func testOfflineWhenNoAgentListens() async {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [RefusedConnection.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = TrackInfoClient(session: session)
        let state = await client.fetch(URL(fileURLWithPath: "/tmp/x.mp3")) { _ in }
        XCTAssertEqual(state, .offline)
    }
}
