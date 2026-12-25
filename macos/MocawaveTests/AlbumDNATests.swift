#if MOCA_LIVE_DEV
import SwiftUI
import XCTest
import AVFoundation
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

    @MainActor func testComparisonSurvivesTabSelection() async {
        let first = PlayerTab()
        let second = PlayerTab()
        let store = TabStore(initialTabs: [first, second])
        store.showingAlbumDNA = true
        XCTAssertNotEqual(first.id, second.id)
        for index in [0, 1, 0] {
            store.select(index: index)
            XCTAssertEqual(store.selected.id, index == 0 ? first.id : second.id)
            XCTAssertTrue(store.showingAlbumDNA)
        }
    }

    @MainActor func testDNARouteInvalidatesDepartingAndDestinationPreviewCallbacks() async {
        let departing = PlayerTab()
        let destination = PlayerTab()
        let playingElsewhere = PlayerTab()
        let unrelated = PlayerTab()
        let store = TabStore(initialTabs: [departing, destination, playingElsewhere, unrelated])
        // Only the routing signal is synthetic; no audio engine or fixture is opened.
        playingElsewhere.viewModel.isPlaying = true
        let oldDepartingRoute = departing.viewModel.auditionRouteGeneration
        let oldDestinationRoute = destination.viewModel.auditionRouteGeneration
        store.select(index: 1)
        store.prepareAlbumDNAPassage(from: departing.id)
        XCTAssertEqual(store.selected.id, destination.id)
        XCTAssertNotEqual(departing.viewModel.auditionRouteGeneration, oldDepartingRoute)
        XCTAssertNotEqual(destination.viewModel.auditionRouteGeneration, oldDestinationRoute)
        XCTAssertNil(departing.viewModel.auditioningProposal)
        XCTAssertNil(destination.viewModel.auditioningProposal)
        XCTAssertEqual(playingElsewhere.viewModel.auditionRouteGeneration, 1)
        XCTAssertEqual(unrelated.viewModel.auditionRouteGeneration, 0)
        playingElsewhere.viewModel.isPlaying = false
        let departingRoute = departing.viewModel.auditionRouteGeneration
        let destinationRoute = destination.viewModel.auditionRouteGeneration
        store.prepareAlbumDNAPassage(from: destination.id)
        XCTAssertEqual(departing.viewModel.auditionRouteGeneration, departingRoute)
        XCTAssertNotEqual(destination.viewModel.auditionRouteGeneration, destinationRoute)
    }

    func testLoopBounds() {
        XCTAssertNil(AlbumDNAIndex.loop(start: 1, end: 3, reference: 20, decoded: 21))
        XCTAssertNil(AlbumDNAIndex.loop(start: 1, end: .nan, reference: 20, decoded: 20))
        XCTAssertNil(AlbumDNAIndex.loop(start: 19.8, end: 20, reference: 20, decoded: 20))
        XCTAssertEqual(AlbumDNAIndex.loop(start: 8, end: 20, reference: 20, decoded: 19.98), 8..<19.98)
    }

    func testAlbumPassagesDecodeOffline() throws {
        let music = StemExport.root.deletingLastPathComponent().deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: music.appendingPathComponent("Mocawave/DNA/rufus-surrender/browser-1.5.json").path)
        else { throw XCTSkip("No local pilot") }
        let index = try AlbumDNAIndex.readLocal()
        var total = 0
        for track in index.tracks {
            let source = try XCTUnwrap(track.source)
            let url = try XCTUnwrap(AlbumDNAIndex.audioURL(source, under: music))
            let audio = try AVAudioFile(forReading: url)
            let rate = audio.processingFormat.sampleRate
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1024))
            for passage in track.passages {
                let range = try XCTUnwrap(AlbumDNAIndex.loop(start: passage.start, end: passage.end,
                    reference: track.duration, decoded: Double(audio.length)/rate), track.title)
                for t in [range.lowerBound, range.upperBound - 0.1] {
                    audio.framePosition = Int64((t * rate).rounded())
                    try audio.read(into: buffer, frameCount: 1024)
                    XCTAssertEqual(buffer.frameLength, 1024, track.title)
                }
                total += 1
            }
        }
        XCTAssertEqual(total, 23)
    }

    func testNoExternalOrMissingAudio() throws {
        let root = FileManager.default.temporaryDirectory
        XCTAssertNil(AlbumDNAIndex.audioURL("/etc/hosts", under: root))
        XCTAssertNil(AlbumDNAIndex.audioURL("file.mp3", under: root))
        XCTAssertNil(AlbumDNAIndex.audioURL(root.appendingPathComponent(UUID().uuidString + ".mp3").path, under: root))
    }
}
#endif
