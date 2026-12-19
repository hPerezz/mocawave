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
        XCTAssertNotEqual(try anchor.save("Again", in: root), file)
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
