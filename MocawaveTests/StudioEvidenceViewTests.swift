#if MOCA_LIVE_DEV
import AppKit
import SwiftUI
import XCTest
@testable import Mocawave

final class StudioEvidenceViewTests: XCTestCase {
    @MainActor
    func testCompactEvidencePopover() throws {
        let evidence = StudioEvidence(bpm: 119.999, duration: 261.0416,
                                      rows: [
                                        .init(id: "kick", title: "First kick", detail: "271 estimated GM 36 kicks", seconds: 48.036),
                                        .init(id: "bass", title: "First bass note", detail: "260 ms median note duration", seconds: 48.030),
                                        .init(id: "groove", title: "First bass / kick coincidence", detail: "Bass 5.8 ms earlier than nearest kick · 177 of 550 bass notes within 40 ms of a kick", seconds: 48.030),
                                        .init(id: "vocals", title: "First pitched vocal note", detail: "58.5% pitched", seconds: 8.190)
                                      ], uncertainty: ["Baixo e voz são guias monofônicas. Dobras e harmônicos podem deslocar a oitava.",
                                                        "Ataques por banda podem confundir caixa, tom, palmas e pratos. Confira em solo.",
                                                        "Grade fixa desde o início do stem. BPM e primeiro tempo precisam de escuta."])
        let view = StudioEvidenceContent(evidence: evidence,
                                         onSelect: { _ in XCTFail("Unexpected selection") },
                                         onReveal: { XCTFail("Unexpected Finder reveal") })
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("moca53-evidence-popover.png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        print("EVIDENCE-SHOT", url.path)
    }
}
#endif
