import XCTest
@testable import Mocawave

/// The cache is one big file: what arrives together is written once, and nothing is lost.
@MainActor
final class AudioCacheSavingTests: XCTestCase {
    nonisolated deinit {}
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    private var file: URL { folder.appendingPathComponent("audio_cache.json") }

    override func setUp() async throws { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func song(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(name.utf8).write(to: url)
        return url
    }

    func testWhatArrivesTogetherIsWrittenOnceAndWhatComesLaterToo() async throws {
        let cache = AudioCache(baseDirectoryURL: folder, settle: 0.3), a = try song("a.wav"), b = try song("b.wav")
        await cache.store(waveformSamples: [0.1], analyzedBPM: nil, for: a)
        await cache.updateBPM(120, for: a)
        await cache.store(waveformSamples: [0.2], analyzedBPM: 124, for: b)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "it waits for the rest")
        try await Task.sleep(nanoseconds: 800_000_000)
        let first = await AudioCache(baseDirectoryURL: folder)
        let bpmA = await first.getCached(for: a)?.analyzedBPM, bpmB = await first.getCached(for: b)?.analyzedBPM
        XCTAssertEqual([bpmA, bpmB], [120, 124])
        await cache.updateBPM(121, for: a)
        try await Task.sleep(nanoseconds: 800_000_000)
        let later = await AudioCache(baseDirectoryURL: folder).getCached(for: a)?.analyzedBPM
        XCTAssertEqual(later, 121)
    }

    func testClosingTheAppWritesWhatIsWaiting() async throws {
        let cache = AudioCache(baseDirectoryURL: folder, settle: 60), a = try song("a.wav")
        await cache.store(waveformSamples: [0.1], analyzedBPM: 120, for: a)
        await cache.flush()
        let kept = await AudioCache(baseDirectoryURL: folder).getCached(for: a)?.analyzedBPM
        XCTAssertEqual(kept, 120)
        // Changes made after it are saved as well.
        await cache.updateBPM(122, for: a)
        await cache.flush()
        let again = await AudioCache(baseDirectoryURL: folder).getCached(for: a)?.analyzedBPM
        XCTAssertEqual(again, 122)
    }
}
