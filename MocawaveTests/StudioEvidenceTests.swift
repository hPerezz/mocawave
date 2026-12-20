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
        try write("bass.json", "[]")
        XCTAssertThrowsError(try StudioEvidence.read(directory: directory))
    }
}
#endif
