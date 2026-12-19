#if MOCA_LIVE_DEV
import SwiftUI
import XCTest
@testable import Mocawave
final class AlbumDNATests: XCTestCase {
    @MainActor func shot<V: View>(_ view: V, _ name: String) throws {
        let host = NSHostingView(rootView: view.background(Color(white: 0.14)).environment(\.colorScheme, .dark))
        let window = NSWindow(contentRect: NSRect(origin:.zero, size:host.fittingSize),styleMask:[.borderless],backing:.buffered,defer:false)
        window.appearance = NSAppearance(named:.darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to:rep)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
        try rep.representation(using:.png,properties:[:])!.write(to:url)
        print("REVIEW-SHOT",url.path)
    }

    @MainActor func testLocalAlbumPreview() throws {
        let file = StemExport.root.deletingLastPathComponent().appendingPathComponent("DNA/rufus-surrender/browser-1.5.json")
        guard FileManager.default.fileExists(atPath: file.path) else { throw XCTSkip("No local pilot") }
        let index = try AlbumDNAIndex.readLocal()
        XCTAssertEqual(index.tracks.count, 11)
        let music = StemExport.root.deletingLastPathComponent().deletingLastPathComponent()
        for track in index.tracks {
            let source = try XCTUnwrap(track.source)
            XCTAssertNotNil(AlbumDNAIndex.audioURL(source, under: music))
            XCTAssertFalse(track.passages.isEmpty)
            for item in track.passages {
                XCTAssertGreaterThanOrEqual(item.start, 0)
                XCTAssertLessThanOrEqual(item.end, track.duration)
                XCTAssertEqual((item.end - item.start) * track.bpm / 60, 32, accuracy: 0.01)
            }
        }
        try shot(AlbumDNAView(index: index) { _,_,_ in XCTFail("Unrequested playback") }, "album-dna-41")
    }

    func testNoExternalOrMissingAudio() throws {
        let root = FileManager.default.temporaryDirectory
        XCTAssertNil(AlbumDNAIndex.audioURL("/etc/hosts", under: root))
        XCTAssertNil(AlbumDNAIndex.audioURL("file.mp3", under: root))
        XCTAssertNil(AlbumDNAIndex.audioURL(root.appendingPathComponent(UUID().uuidString + ".mp3").path, under: root))
    }
}
#endif
