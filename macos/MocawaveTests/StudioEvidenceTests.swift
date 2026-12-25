#if MOCA_LIVE_DEV
import Foundation
import XCTest
@testable import Mocawave

final class StudioEvidenceTests: XCTestCase {
    func testReadsStructuredEventsAndOmitsMissingOccurrences() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func write(_ name: String, _ json: String) throws {
            try Data(json.utf8).write(to: directory.appendingPathComponent(name))
        }

        try write("dna.json", """
        {"schema":1,"bpm":120,"duration":20,"counts":{"bass":2,"drums":1,"vocals":0},
         "parts":{"bass":{"sha256":"b","notes":2,"median_ms":200,"near_kick_40ms":1},
                  "drums":{"sha256":"d","notes":1,"gm":{"36":1}},
                  "vocals":{"sha256":"v","notes":0,"pitched_pct":0}},
         "uncertainty":["Check in solo"]}
        """)
        try write("drums.json", """
        [{"start":10,"end":10.05,"note":36}]
        """)
        try write("bass.json", """
        [{"start":9.97,"end":10.17,"note":36},{"start":3,"end":3.2,"note":32}]
        """)
        try write("vocals.json", """
        {"duration":20,"sha256":"v","notes":[]}
        """)
        let evidence = try StudioEvidence.read(directory: directory)
        XCTAssertEqual(evidence.rows.map(\.id), ["kick", "bass", "groove"])
        XCTAssertEqual(evidence.rows.map(\.seconds), [10, 3, 9.97])
        XCTAssertEqual(evidence.rows.last?.detail, "Bass 30.0 ms earlier than nearest kick · 1 of 2 bass notes within 40 ms of a kick")
        XCTAssertEqual(evidence.uncertainty, ["Check in solo"])
        XCTAssertEqual(evidence.coincidences.map(\.seconds), [9.97])
        XCTAssertEqual(evidence.coincidences.first?.detail, evidence.rows.last?.detail)
        try write("bass.json", "[]")
        XCTAssertThrowsError(try StudioEvidence.read(directory: directory))
    }

    func testCoincidencesUseNearestGM36KickAndChronologicalOrder() throws {
        let evidence = try readCoincidences(
            bass: [1.02, 0.04, 1.03, 0.039, 0.041, 0.99, 0.75, 0],
            drums: [(1.03, 36), (0.75, 38), (0, 36), (1, 36)],
            count: 5
        )

        XCTAssertEqual(evidence.coincidences.map(\.seconds), [0, 0.039, 0.99, 1.02, 1.03])
        XCTAssertEqual(evidence.coincidences.map(\.id), Array(repeating: "groove", count: 5))
        XCTAssertEqual(evidence.coincidences.map(\.title),
                       Array(repeating: "Bass / kick coincidence", count: 5))
        let suffix = " · 5 of 8 bass notes within 40 ms of a kick"
        XCTAssertEqual(evidence.coincidences.map(\.detail), [
            "Bass at the nearest kick" + suffix,
            "Bass 39.0 ms later than nearest kick" + suffix,
            "Bass 10.0 ms earlier than nearest kick" + suffix,
            "Bass 10.0 ms earlier than nearest kick" + suffix,
            "Bass at the nearest kick" + suffix
        ])
        let first = evidence.rows.first { $0.id == "groove" }
        XCTAssertEqual(first?.title, "First bass / kick coincidence")
        XCTAssertEqual(first?.seconds, evidence.coincidences.first?.seconds)
        XCTAssertEqual(first?.detail, evidence.coincidences.first?.detail)
    }

    func testNoCoincidencesWhenKicksAreMissingOrOutsideWindow() throws {
        for drums in [[(0.0, 36)], [(0.04, 38)], []] {
            let evidence = try readCoincidences(bass: [0.04, 0.041], drums: drums, count: 0)
            XCTAssertTrue(evidence.coincidences.isEmpty)
            XCTAssertFalse(evidence.rows.contains { $0.id == "groove" })
        }
    }

    private func readCoincidences(bass: [Double], drums: [(Double, Int)],
                                  count: Int) throws -> StudioEvidence {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        func write(_ name: String, _ object: Any) throws {
            try JSONSerialization.data(withJSONObject: object)
                .write(to: directory.appendingPathComponent(name))
        }

        try write("dna.json", [
            "schema": 1, "bpm": 120, "duration": 20,
            "counts": ["bass": bass.count, "drums": drums.count, "vocals": 0],
            "parts": [
                "bass": ["sha256": "b", "notes": bass.count, "median_ms": 200, "near_kick_40ms": count],
                "drums": ["sha256": "d", "notes": drums.count,
                          "gm": ["36": drums.filter { $0.1 == 36 }.count]],
                "vocals": ["sha256": "v", "notes": 0, "pitched_pct": 0]
            ],
            "uncertainty": []
        ])
        try write("bass.json", bass.map { ["start": $0, "end": $0 + 0.2, "note": 32] })
        try write("drums.json", drums.map { ["start": $0.0, "end": $0.0 + 0.05, "note": $0.1] })
        try write("vocals.json", ["duration": 20, "sha256": "v", "notes": []])
        return try StudioEvidence.read(directory: directory)
    }
}
#endif
