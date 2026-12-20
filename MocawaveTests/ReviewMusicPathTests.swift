#if MOCA_LIVE_DEV
import AppKit
import CryptoKit
import SwiftUI
import XCTest
import Darwin
@testable import Mocawave

final class ReviewMusicPathTests: XCTestCase {
    @MainActor
    func testSavedSelectionDrivesVerifiedProposalReviewLoop() async throws {
        let fm = FileManager.default
        let resolved = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(resolved) }
        let music = URL(fileURLWithPath: String(cString: resolved)).appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: music) }
        let root = music.appendingPathComponent("Mocawave/MIDI")
        let source = music.appendingPathComponent("source.wav")
        let guide = music.appendingPathComponent("guide")
        try fm.createDirectory(at: guide, withIntermediateDirectories: true)
        let sourceBytes = Data("synthetic audio identity".utf8)
        try sourceBytes.write(to: source)
        func midi(_ pitch: UInt8) -> Data {
            let track: [UInt8] = [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
                                  0, 0x90, pitch, 60, 0x87, 0x40, 0x80, pitch, 0,
                                  0, 0xFF, 0x2F, 0]
            return Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 1, 0xE0,
                         77, 84, 114, 107, 0, 0, 0, UInt8(track.count)] + track)
        }
        func sha(_ bytes: Data) -> String {
            SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        }
        let base = guide.appendingPathComponent("bass.mid")
        let baseBytes = midi(40)
        try baseBytes.write(to: base)
        let selection = 0.25..<0.75
        let anchor = ReviewAnchor(source: source, seconds: 0.9, selection: selection, duration: 1,
                                  guide: guide, grid: nil, availableParts: [.bass])
        let request = try anchor.save("Inspect bass", part: .bass, in: root.appendingPathComponent("Review"), musicRoot: music)
        let requestBytes = try Data(contentsOf: request)
        let requestID = request.deletingPathExtension().lastPathComponent
        let proposalBytes = midi(45)
        let metadata: [String: Any] = [
            "schema": 1, "requestId": requestID, "requestSha256": sha(requestBytes),
            "part": "bass", "duration": 1, "source": ["path": source.path, "sha256": sha(sourceBytes)],
            "base": ["path": base.path, "sha256": sha(baseBytes)], "midi": "proposal.mid",
            "validation": ["sha256": sha(proposalBytes), "part": "bass", "notes": 1,
                           "duration": 1, "channel": 0, "tempo": 500_000, "ticks_per_beat": 480]
        ]
        let bytes = try JSONSerialization.data(withJSONObject: metadata, options: [.sortedKeys, .withoutEscapingSlashes])
        let version = sha(bytes)
        let directory = root.appendingPathComponent("Proposals/\(requestID)/versions/\(version)")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        var manifest = Data(bytes.dropLast())
        manifest.append(contentsOf: ",\"version\":\"\(version)\"}".utf8)
        try manifest.write(to: directory.appendingPathComponent("proposal.json"))
        try proposalBytes.write(to: directory.appendingPathComponent("proposal.mid"))
        let proposals = await MidiProposalReader.proposals(for: source, guide: guide, part: "bass", musicRoot: music)
        let proposal = try XCTUnwrap(proposals.first)
        XCTAssertEqual(proposals.count, 1)
        XCTAssertEqual(proposal.reviewRange, selection)
        XCTAssertEqual(proposal.reviewLoop(trackDuration: 1), selection)
        XCTAssertNotEqual(proposal.reviewLoop(trackDuration: 1)?.lowerBound, anchor.seconds)
        XCTAssertNil(proposal.reviewLoop(trackDuration: 0.1))
        let context = MidiProposalComparison.Context(source: source,
            set: MidiSet(directory: guide, manifest: MidiManifest(version: 26, bpm: 120, tick0Seconds: 0,
                source: .init(path: source.path, size: 1), parts: ["bass": .init(midi: "bass.mid")], files: [])), kind: .bass)
        var comparison = MidiProposalComparison()
        let token = comparison.begin(context)
        let previews = await MidiProposalPreview.prepare(proposals, guideBPM: 120)
        comparison.finish(previews, token: token)
        XCTAssertNil(comparison.selected(for: context))
        comparison.select(proposal.id, for: context)
        XCTAssertEqual(comparison.selected(for: context)?.proposal.reviewLoop(trackDuration: 1), selection)
        let pairContext = try XCTUnwrap(comparison.pairContext(for: context))
        let pairToken = try XCTUnwrap(comparison.beginPairCheck(pairContext))
        let pair = MidiPreviewPair(baseURL: directory.appendingPathComponent("base.flac"),
                                  proposalURL: directory.appendingPathComponent("proposal.flac"), frames: 44_100, gain: 0.8)
        comparison.finishPairCheck(pair, token: pairToken)
        XCTAssertEqual(comparison.pairAvailability(for: context), .ready(pair))
        XCTAssertEqual(comparison.selected(for: context)?.proposal.reviewLoop(trackDuration: pair.duration), selection)
        var frame = AnalyzerFrame.silent
        frame.isSilent = false
        frame.spectrum = (0..<AnalyzerFrame.pointCount).map { -15 - Float($0) * 0.75 }
        frame.peaks = frame.spectrum.map { $0 + 4 }
        let feed = AnalyzerFeed(layers: [.init(target: .mix, frame: frame)])
        for (name, duration, width, height) in [("ready", 1.0, 720.0, 112.0), ("compact", 1.0, 440.0, 56.0),
                                                 ("disabled", 0.5, 720.0, 72.0), ("spectrum", 1.0, 800.0, 56.0)] {
            let panel = MidiViewerPanel(kind: .bass, set: context.set, time: 0.9, panelHeight: height,
                source: source, canAudition: true, onAuditionPair: { _, _ in XCTFail("Unexpected playback") },
                trackDuration: duration, onLoopReview: { _ in XCTFail("Unexpected loop action") }, comparison: comparison)
            let view = HStack(spacing: 8) {
                panel.panelContent
                if name == "spectrum" {
                    AnalyzerPanel(panelHeight: height, targets: [.mix], feed: feed, compact: true)
                }
            }.frame(width: width, height: height).padding(8)
                .background(Color(white: 0.115)).environment(\.colorScheme, .dark)
            let host = NSHostingView(rootView: view)
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.appearance = NSAppearance(named: .darkAqua)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let output = fm.temporaryDirectory.appendingPathComponent("moca58-review-loop-\(name).png")
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: output)
            print("REVIEW-LOOP-SHOT", output.path)
        }
        comparison.select(nil, for: context)
        XCTAssertNil(comparison.selected(for: context))
        XCTAssertEqual(try Data(contentsOf: request), requestBytes)
        XCTAssertEqual(try Data(contentsOf: base), baseBytes)
    }

    func testSaveTranslatesOnlyMusicRootAndPreservesExternalPaths() throws {
        let fm = FileManager.default
        let tempPath = try XCTUnwrap(realpath(fm.temporaryDirectory.path, nil))
        defer { free(tempPath) }
        let temp = URL(fileURLWithPath: String(cString: tempPath), isDirectory: true)
        let fixture = temp.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: fixture) }
        let music = fixture.appendingPathComponent("Real Music", isDirectory: true)
        let alias = fixture.appendingPathComponent("Music", isDirectory: true)
        let external = fixture.appendingPathComponent("Music-backup", isDirectory: true)
        let queue = fixture.appendingPathComponent("Review", isDirectory: true)
        try fm.createDirectory(at: music, withIntermediateDirectories: true)
        try fm.createDirectory(at: external, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: music)
        try fm.createSymbolicLink(at: music.appendingPathComponent("Linked"), withDestinationURL: external)
        try fm.createSymbolicLink(at: external.appendingPathComponent("Music"), withDestinationURL: music)

        let source = alias.appendingPathComponent("Linked/Track #1.wav")
        let guide = alias.appendingPathComponent("Mocawave/Track #1", isDirectory: true)
        let anchor = ReviewAnchor(source: source, seconds: 12, selection: nil,
                                  duration: 30, guide: guide, grid: nil)
        let queued = try anchor.save("Inspect", in: queue, musicRoot: alias)
        let request = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: queued)) as? [String: Any])
        let actual = music
        XCTAssertEqual(request["source"] as? String, actual.appendingPathComponent("Linked/Track #1.wav").path)
        XCTAssertEqual(request["guide"] as? String, actual.appendingPathComponent("Mocawave/Track #1").path)

        let externalSource = external.appendingPathComponent("Music/Track #1.wav")
        let externalGuide = actual.appendingPathComponent("Linked", isDirectory: true)
        let externalAnchor = ReviewAnchor(source: externalSource, seconds: 12, selection: nil,
                                          duration: 30, guide: externalGuide, grid: nil)
        let externalQueued = try externalAnchor.save("Inspect", in: queue, musicRoot: alias)
        let externalRequest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: externalQueued)) as? [String: Any])
        XCTAssertEqual(externalRequest["source"] as? String, externalSource.path)
        XCTAssertEqual(externalRequest["guide"] as? String, externalGuide.path)
    }
}
#endif
