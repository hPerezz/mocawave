#if MOCA_LIVE_DEV
import AppKit
import SwiftUI
import XCTest
@testable import Mocawave

final class StudioEvidenceViewTests: XCTestCase {
    @MainActor
    func testCoincidenceNavigationClampsAtBothEnds() {
        for (start, delta, expected) in [(0, -1, 0), (0, -10, 0), (0, 1, 1),
                                          (2, -1, 1), (2, 10, 12), (12, 10, 14),
                                          (14, 1, 14), (14, 10, 14), (7, -10, 0)] {
            XCTAssertEqual(StudioEvidenceContent.navigationIndex(from: start, delta: delta, count: 15), expected)
        }
        XCTAssertEqual(StudioEvidenceContent.navigationIndex(from: 0, delta: 1, count: 1), 0)
        XCTAssertEqual(StudioEvidenceContent.navigationIndex(from: 0, delta: 1, count: 0), 0)
    }

    @MainActor
    func testCompactEvidencePopover() throws {
        let coincidences = (0..<177).map { index in
            StudioEvidence.Row(id: "groove", title: "Bass / kick coincidence",
                               detail: "Bass 5.8 ms earlier than nearest kick · 177 of 550 bass notes within 40 ms of a kick",
                               seconds: 48.030 + Double(index) * 0.49)
        }
        let evidence = StudioEvidence(bpm: 119.999, duration: 261.0416,
                                      rows: [
                                        .init(id: "kick", title: "First kick", detail: "271 estimated GM 36 kicks", seconds: 48.036),
                                        .init(id: "bass", title: "First bass note", detail: "260 ms median note duration", seconds: 48.030),
                                        .init(id: "groove", title: "First bass / kick coincidence", detail: "Bass 5.8 ms earlier than nearest kick · 177 of 550 bass notes within 40 ms of a kick", seconds: 48.030),
                                        .init(id: "vocals", title: "First pitched vocal note", detail: "58.5% pitched", seconds: 8.190)
                                      ], uncertainty: ["Baixo e voz são guias monofônicas. Dobras e harmônicos podem deslocar a oitava.",
                                                        "Ataques por banda podem confundir caixa, tom, palmas e pratos. Confira em solo.",
                                                        "Grade fixa desde o início do stem. BPM e primeiro tempo precisam de escuta."],
                                      coincidences: coincidences)
        let view = StudioEvidenceContent(evidence: evidence,
                                         onSelect: { _, _ in XCTFail("Unexpected selection") },
                                         onReveal: { XCTFail("Unexpected Finder reveal") }, coincidenceIndex: 1)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding(8)
            .background(Color(white: 0.115))
            .environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("moca55-evidence-popover.png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        print("EVIDENCE-SHOT", url.path)
    }
}
#endif
