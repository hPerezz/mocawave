#if MOCA_LIVE_DEV
import XCTest
@testable import Mocawave

final class ReviewAnchorTests: XCTestCase {
    func testFixedSelectionAndExclusiveBarEnd() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Always.mp3")
        let anchor = ReviewAnchor(source: source, seconds: 184, selection: 0.44..<0.48,
                                  duration: 400, guide: root, grid: BeatGrid(bpm: 120, downbeat: 0))
        XCTAssertEqual(anchor.bars, "Bars 89–96")
        XCTAssertEqual(anchor.timeLabel, "02:56.0 – 03:12.0")
        let file = try anchor.save("  Check the tom.  ", in: root)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(data["id"] as? String, file.deletingPathExtension().lastPathComponent)
        XCTAssertEqual(data["seconds"] as? Double, 184)
        XCTAssertEqual(data["bpm"] as? Double, 120)
        XCTAssertEqual(data["rangeSeconds"] as? [Double], [176,192])
        XCTAssertEqual(data["note"] as? String, "Check the tom.")
        XCTAssertEqual(data["source"] as? String, source.path)
        XCTAssertEqual(data["guide"] as? String, root.path)
        XCTAssertNil(data["part"])
        XCTAssertNotEqual(try anchor.save("Again", in: root), file)
    }

    func testRestoredEvidenceSelectionIsSubmittedEvenWithPlayheadInsideAnotherLoop() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Song.wav")
        let selection = 0.44..<0.48
        let loop = 40.0..<56.0
        let restored = PlayerTabSelection.restore(saved: selection, savedLoop: loop, sameTrack: true,
                                                  loop: loop, duration: 400)
        XCTAssertEqual(restored, selection)
        let anchor = ReviewAnchor(source: source, seconds: 48, selection: restored, duration: 400,
                                  guide: nil, grid: BeatGrid(bpm: 120, downbeat: 0))
        let file = try anchor.save("Review evidence", in: root, musicRoot: nil)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(data["source"] as? String, source.path)
        XCTAssertEqual(data["seconds"] as? Double, 48)
        XCTAssertEqual(data["rangeSeconds"] as? [Double], [176, 192])
        XCTAssertEqual(data["bars"] as? String, "Bars 89–96")
    }

    func testExplicitPartOnlyWhenPresentInGuide() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("Song.mp3")
        let manifest = MidiManifest(version: 26, bpm: 120, tick0Seconds: 0, gridConstant: true,
                                    source: .init(path: source.path, size: nil),
                                    parts: ["bass": .init(midi: "bass.mid", notes: nil, method: nil, tomPitches: nil), "drums": .init(midi: "drums.mid", notes: nil, method: nil, tomPitches: nil)],
                                    files: [])
        try Data().write(to: root.appendingPathComponent("bass.mid"))
        let set = MidiSet(directory: root, manifest: manifest)
        let anchor = ReviewAnchor(source: source, seconds: 5, selection: nil, duration: 60,
                                  guideSet: set, grid: nil)
        XCTAssertEqual(anchor.availableParts, [.bass])
        XCTAssertEqual(anchor.guideLabel, "Studio 26 · MIDI + DNA")
        let file = try anchor.save("Bass", part: .bass, in: root)
        let data = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        XCTAssertEqual(data["part"] as? String, "bass")
        XCTAssertEqual(data["guide"] as? String, root.path)
        XCTAssertThrowsError(try anchor.save("Drums", part: .drums, in: root))

        try Data().write(to: root.appendingPathComponent("drums.mid"))
        XCTAssertEqual(anchor.availableParts, [.bass])
        let refreshedAnchor = ReviewAnchor(source: source, seconds: 5, selection: nil, duration: 60,
                                            guideSet: set, grid: nil)
        XCTAssertEqual(refreshedAnchor.availableParts, [.bass, .drums])
        let drums = try refreshedAnchor.save("Drums", part: .drums, in: root)
        let drumsData = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: drums)) as? [String: Any])
        XCTAssertEqual(drumsData["part"] as? String, "drums")

        let general = ReviewAnchor(source: source, seconds: 5, selection: nil, duration: 60,
                                   guideSet: nil, grid: nil)
        XCTAssertEqual(general.guideLabel, "No active MIDI guide")
        XCTAssertTrue(general.availableParts.isEmpty)
        XCTAssertThrowsError(try general.save("Bass", part: .bass, in: root))
        let generalFile = try general.save("Musical idea", in: root)
        let generalData = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: generalFile)) as? [String: Any])
        XCTAssertNil(generalData["guide"])
        XCTAssertNil(generalData["part"])
    }

    func testSinglePositionAndLimits() {
        let source = URL(fileURLWithPath: "/Music/song.mp3")
        let anchor = ReviewAnchor(source: source, seconds: 59.98, selection: nil, duration: 90, guide: nil, grid: nil)
        XCTAssertNil(anchor.selection)
        XCTAssertNil(anchor.bars)
        XCTAssertEqual(anchor.timeLabel, "01:00.0")
        XCTAssertFalse(ReviewAnchor.valid("  \n  "))
        XCTAssertTrue(ReviewAnchor.valid(String(repeating: "x", count: 2000)))
        XCTAssertFalse(ReviewAnchor.valid(String(repeating: "x", count: 2001)))
    }
}
#endif
