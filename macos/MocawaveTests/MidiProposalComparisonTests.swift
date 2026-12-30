#if MOCA_LIVE_DEV
import Foundation
import XCTest
@testable import Mocawave

final class MidiProposalComparisonTests: XCTestCase {
    @MainActor
    func testRefreshKeepsSelectionAndInFlightPairCheck() throws {
        let context = context()
        let first = try preview(version: "first", pitch: 45)
        let second = try preview(version: "second", pitch: 50)
        var comparison = MidiProposalComparison()
        let refresh = comparison.begin(context)
        comparison.finish([first], token: refresh)
        comparison.select(first.id, for: context)
        let pairContext = try XCTUnwrap(comparison.pairContext(for: context))
        let pairToken = try XCTUnwrap(comparison.beginPairCheck(pairContext))
        comparison.finish([first, second], token: refresh)
        XCTAssertEqual(comparison.selected(for: context)?.id, first.id)
        XCTAssertEqual(comparison.pairAvailability(for: context), .checking)
        comparison.finishPairCheck(nil, token: pairToken)
        XCTAssertEqual(comparison.pairAvailability(for: context), .visualOnly)
        comparison.finish([second], token: refresh)
        XCTAssertNil(comparison.selected(for: context))
    }

    @MainActor
    func testExplicitSelectionOfMultipleProposalsAndBase() throws {
        let context = context()
        let first = try preview(version: "first", pitch: 45)
        let second = try preview(version: "second", pitch: 50)
        var comparison = MidiProposalComparison()
        let token = comparison.begin(context)
        XCTAssertTrue(comparison.previews(for: context).isEmpty)
        XCTAssertNil(comparison.selected(for: context))
        comparison.finish([first, second], token: token)
        XCTAssertEqual(comparison.previews(for: context).map(\.id), [first.id, second.id])
        XCTAssertNil(comparison.selected(for: context))
        comparison.select(second.id, for: context)
        XCTAssertEqual(comparison.selected(for: context)?.notes.keys, [50])
        comparison.select(first.id, for: context)
        XCTAssertEqual(comparison.selected(for: context)?.notes.keys, [45])
        comparison.select(nil, for: context)
        XCTAssertNil(comparison.selected(for: context))
    }

    @MainActor
    func testContextChangesImmediatelyHidePriorResultsAndRejectStaleArrival() throws {
        let original = context()
        let changes = [context(source: "other.wav"), context(guide: "other-guide"), context(kind: .drums),
                       context(bpm: 110)]
        let candidate = try preview(version: "candidate", pitch: 45)
        var comparison = MidiProposalComparison()
        for changed in changes {
            let oldToken = comparison.begin(original)
            comparison.finish([candidate], token: oldToken)
            comparison.select(candidate.id, for: original)
            XCTAssertNotNil(comparison.selected(for: original))
            XCTAssertNil(comparison.selected(for: changed))
            XCTAssertTrue(comparison.previews(for: changed).isEmpty)
            let newToken = comparison.begin(changed)
            comparison.finish([candidate], token: oldToken)
            XCTAssertTrue(comparison.previews(for: changed).isEmpty)
            comparison.finish([candidate], token: newToken)
            XCTAssertNil(comparison.selected(for: changed))
        }
    }

    @MainActor
    func testVerifiedPairAndVisualSelectionAreSeparate() throws {
        let context = context()
        let candidate = try preview(version: "candidate", pitch: 45)
        var comparison = MidiProposalComparison()
        let initial = comparison.begin(context)
        comparison.finish([candidate], token: initial)
        XCTAssertNil(comparison.pairContext(for: context))
        XCTAssertEqual(comparison.pairAvailability(for: context), .none)

        comparison.select(candidate.id, for: context)
        XCTAssertEqual(comparison.pairAvailability(for: context), .checking)
        let selection = try XCTUnwrap(comparison.pairContext(for: context))
        let token = try XCTUnwrap(comparison.beginPairCheck(selection))
        let pair = MidiPreviewPair(baseURL: URL(fileURLWithPath: "/synthetic/base.flac"),
                                   proposalURL: URL(fileURLWithPath: "/synthetic/proposal.flac"),
                                   frames: 22_050, gain: 1)
        comparison.finishPairCheck(pair, token: token)
        XCTAssertEqual(comparison.pairAvailability(for: context), .ready(pair))
        XCTAssertEqual(comparison.selected(for: context)?.id, candidate.id)

        comparison.select(nil, for: context)
        XCTAssertEqual(comparison.pairAvailability(for: context), .none)
        XCTAssertNil(comparison.selected(for: context))
    }

    @MainActor
    func testMissingPairPreservesVisualAndStalePairCannotReplaceSelection() throws {
        let context = context()
        let changed = self.context(guide: "other-guide")
        let first = try preview(version: "first", pitch: 45)
        let second = try preview(version: "second", pitch: 50)
        var comparison = MidiProposalComparison()
        let initial = comparison.begin(context)
        comparison.finish([first, second], token: initial)
        comparison.select(first.id, for: context)
        let firstSelection = try XCTUnwrap(comparison.pairContext(for: context))
        let firstToken = try XCTUnwrap(comparison.beginPairCheck(firstSelection))

        comparison.select(second.id, for: context)
        let secondSelection = try XCTUnwrap(comparison.pairContext(for: context))
        let secondToken = try XCTUnwrap(comparison.beginPairCheck(secondSelection))
        let stalePair = MidiPreviewPair(baseURL: URL(fileURLWithPath: "/synthetic/base.flac"),
                                        proposalURL: URL(fileURLWithPath: "/synthetic/first.flac"),
                                        frames: 22_050, gain: 1)
        XCTAssertNil(comparison.beginPairCheck(firstSelection))
        comparison.finishPairCheck(stalePair, token: firstToken)
        XCTAssertEqual(comparison.pairAvailability(for: context), .checking)
        comparison.finishPairCheck(nil, token: secondToken)
        XCTAssertEqual(comparison.pairAvailability(for: context), .visualOnly)
        XCTAssertEqual(comparison.selected(for: context)?.notes.keys, [50])

        let oldToken = try XCTUnwrap(comparison.beginPairCheck(secondSelection))
        XCTAssertEqual(comparison.pairAvailability(for: changed), .none)
        let newToken = comparison.begin(changed)
        comparison.finish([second], token: newToken)
        comparison.select(second.id, for: changed)
        comparison.finishPairCheck(stalePair, token: oldToken)
        XCTAssertEqual(comparison.pairAvailability(for: changed), .checking)
    }

    @MainActor
    func testUsesVerifiedBytesAndMapsDifferentTempoAndResolutionToGuideGrid() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try midi(pitch: 77, tempo: 500_000, resolution: 480).write(to: url)
        let verified = midi(pitch: 45, tempo: 750_000, resolution: 960)
        let proposal = MidiProposal(requestID: "request", version: "version", part: "bass", midiURL: url,
                                    midiData: verified, noteCount: 1, duration: 0.75, channel: 0)
        let preview = try XCTUnwrap(MidiProposalPreview(proposal: proposal, guideBPM: 120))
        XCTAssertEqual(preview.notes.keys, [45])
        XCTAssertEqual(preview.notes.ticksPerQuarter, 960)
        XCTAssertEqual(preview.beatScale, 1.5, accuracy: 1e-9)
        XCTAssertEqual(preview.lastBeat, 1.5, accuracy: 1e-9)
        XCTAssertEqual(preview.lastBeat * 60 / 120, proposal.duration, accuracy: 1e-9)
        let base = try XCTUnwrap(MidiNotes.parse(midi(pitch: 40, tempo: 400_000, resolution: 480)))
        let baseScale = try XCTUnwrap(MidiProposalPreview.guideBeatScale(tempoMicroseconds: base.tempoMicroseconds,
                                                                        guideBPM: 120))
        XCTAssertEqual(baseScale, 0.8, accuracy: 1e-9)
        XCTAssertEqual(Double(base.lastTick) / Double(base.ticksPerQuarter) * baseScale * 60 / 120, 0.4, accuracy: 1e-9)
    }

    @MainActor
    private func context(source: String = "song.wav", guide: String = "guide", kind: StemKind = .bass,
                         bpm: Double = 120) -> MidiProposalComparison.Context {
        let sourceURL = URL(fileURLWithPath: "/synthetic/" + source)
        let set = MidiSet(directory: URL(fileURLWithPath: "/synthetic/" + guide),
                          manifest: MidiManifest(version: 26, bpm: bpm, tick0Seconds: 0,
                                                 source: .init(path: sourceURL.path, size: 1),
                                                 parts: [kind.rawValue: .init(midi: kind.rawValue + ".mid")], files: []))
        return .init(source: sourceURL, set: set, kind: kind)
    }

    private func preview(version: String, pitch: UInt8) throws -> MidiProposalPreview {
        let proposal = MidiProposal(requestID: "request", version: version, part: "bass",
                                    midiURL: URL(fileURLWithPath: "/synthetic/never-read.mid"),
                                    midiData: midi(pitch: pitch, tempo: 500_000, resolution: 480),
                                    noteCount: 1, duration: 0.5, channel: 0)
        return try XCTUnwrap(MidiProposalPreview(proposal: proposal, guideBPM: 120))
    }

    private func midi(pitch: UInt8, tempo: Int, resolution: Int) -> Data {
        let track: [UInt8] = [0, 0xFF, 0x51, 3, UInt8(tempo >> 16), UInt8((tempo >> 8) & 255), UInt8(tempo & 255),
                              0, 0x90, pitch, 100, UInt8((resolution >> 7) | 128), UInt8(resolution & 127),
                              0x80, pitch, 0, 0, 0xFF, 0x2F, 0]
        let head: [UInt8] = [77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, UInt8(resolution >> 8), UInt8(resolution & 255),
                             77, 84, 114, 107, 0, 0, 0, UInt8(track.count)]
        return Data(head + track)
    }
}
#endif
