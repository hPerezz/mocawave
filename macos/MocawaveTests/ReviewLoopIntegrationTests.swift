#if MOCA_LIVE_DEV
import Foundation
import XCTest
@testable import Mocawave

final class ReviewLoopIntegrationTests: XCTestCase {
    /// Exercise the real Swift request, local publisher, readers and audition transport.
    @MainActor
    func testSavedReviewSelectionAuditionsPublishedBassPair() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let python = env["MOCA_PROPOSAL_PYTHON"], let repository = env["MOCA_PROPOSAL_PYTHON_ROOT"] else {
            throw XCTSkip("Python publisher location not configured")
        }
        let temporaryPath = FileManager.default.temporaryDirectory.path
        let canonical = try XCTUnwrap(realpath(temporaryPath, nil))
        defer { free(canonical) }
        let root = URL(fileURLWithPath: String(cString: canonical), isDirectory: true)
            .appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let music = root.appendingPathComponent("Music")
        let guide = music.appendingPathComponent("Guide")
        let source = music.appendingPathComponent("source.wav")
        try FileManager.default.createDirectory(at: guide, withIntermediateDirectories: true)
        try Data("synthetic review source".utf8).write(to: source)
        let anchor = ReviewAnchor(source: source, seconds: 0.25, selection: 0.25..<0.75,
                                  duration: 4, guide: guide, grid: nil, availableParts: [.bass])
        let request = try anchor.save("Review the selected bass passage", part: .bass,
                                      in: music.appendingPathComponent("Mocawave/MIDI/Review"), musicRoot: music)
        let requestID = request.deletingPathExtension().lastPathComponent

        let process = Process()
        process.executableURL = URL(fileURLWithPath: python)
        process.currentDirectoryURL = URL(fileURLWithPath: repository)
        process.arguments = ["-B", "-c", """
            import hashlib, json, pathlib, sys, mido
            from scripts.night.publish_review import publish_review

            music, request = map(pathlib.Path, sys.argv[1:3])
            data = json.loads(request.read_text())
            assert data['seconds'] == 0.25 and data['rangeSeconds'] == [1, 3]
            source, guide = pathlib.Path(data['source']), pathlib.Path(data['guide'])
            base, candidate = guide / 'bass.mid', music / 'candidate.mid'

            def midi(path, pitches):
                mid = mido.MidiFile(type=0, ticks_per_beat=500)
                track = mid.add_track()
                track.append(mido.MetaMessage('set_tempo', tempo=500000))
                # One tick per millisecond, with silent edges at the selected loop.
                track.append(mido.Message('note_on', channel=0, note=pitches[0], velocity=80, time=1200))
                track.append(mido.Message('note_off', channel=0, note=pitches[0], time=500))
                track.append(mido.Message('note_on', channel=0, note=pitches[1], velocity=80, time=500))
                track.append(mido.Message('note_off', channel=0, note=pitches[1], time=500))
                track.append(mido.MetaMessage('end_of_track', time=1300))
                mid.save(path)

            def sha(path):
                return hashlib.sha256(path.read_bytes()).hexdigest()

            midi(base, (40, 43))
            midi(candidate, (47, 50))
            result = publish_review(request_id=data['id'], request_digest=sha(request),
                source_sha256=sha(source), base_sha256=sha(base), part='bass',
                duration=4, candidate=candidate, music=music)
            assert result['status'] == 'ready'
            """, music.path, request.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            XCTFail("Local publisher exited with status \(process.terminationStatus)")
            return
        }

        let proposals = await MidiProposalReader.proposals(for: source, guide: guide,
                                                            part: "bass", musicRoot: music)
        XCTAssertEqual(proposals.count, 1)
        let proposal = try XCTUnwrap(proposals.first)
        XCTAssertEqual(proposal.requestID, requestID)
        XCTAssertEqual(proposal.duration, 4)
        XCTAssertEqual(proposal.noteCount, 2)
        let range = try XCTUnwrap(proposal.reviewLoop(trackDuration: 4))
        XCTAssertEqual(range, 1..<3)
        let verified = await MidiPreviewPairReader.pair(for: proposal, source: source,
                                                         guide: guide, musicRoot: music)
        let pair = try XCTUnwrap(verified)
        XCTAssertEqual(pair.frames, 176_400)
        try await assertRenderedReviewLoop(pair: pair, range: range)
    }
}
#endif
