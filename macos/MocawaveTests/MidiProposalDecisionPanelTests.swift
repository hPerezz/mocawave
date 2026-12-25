#if MOCA_LIVE_DEV
import AppKit
import SwiftUI
import XCTest
@testable import Mocawave

final class MidiProposalDecisionPanelTests: XCTestCase {
    @MainActor
    func testDecisionIsExplicitAndKeepsPairAndVisualSelection() throws {
        let context = context()
        let first = try preview("first", pitch: 45)
        let second = try preview("second", pitch: 48)
        var comparison = selected(first, other: second, context: context)
        let selection = try XCTUnwrap(comparison.pairContext(for: context))
        let pair = try makePair(comparison: &comparison, selection: selection)
        let load = try XCTUnwrap(comparison.beginDecisionLoad(selection))
        XCTAssertNil(comparison.beginDecisionChange(.accept, for: selection))
        comparison.finishDecision(.init(revision: 0, acceptedVersion: nil), token: load)
        XCTAssertNil(comparison.beginDecisionChange(.undo, for: selection))

        let acceptance = try XCTUnwrap(comparison.beginDecisionChange(.accept, for: selection))
        XCTAssertEqual(acceptance.revision, 0)
        XCTAssertNil(comparison.beginDecisionChange(.accept, for: selection))
        comparison.finishDecision(.init(revision: 1, acceptedVersion: first.version), token: acceptance.token)
        XCTAssertEqual(comparison.selected(for: context)?.id, first.id)
        XCTAssertEqual(comparison.pairAvailability(for: context), .ready(pair))
        XCTAssertNil(comparison.beginDecisionChange(.accept, for: selection))

        let undo = try XCTUnwrap(comparison.beginDecisionChange(.undo, for: selection))
        XCTAssertEqual(undo.revision, 1)
        comparison.finishDecision(.init(revision: 2, acceptedVersion: nil), token: undo.token)
        XCTAssertEqual(comparison.selected(for: context)?.id, first.id)
        XCTAssertEqual(comparison.pairAvailability(for: context), .ready(pair))
        XCTAssertEqual(comparison.reviewAvailability(for: context), .ready(.init(revision: 2, acceptedVersion: nil)))

        comparison.select(second.id, for: context)
        let secondSelection = try XCTUnwrap(comparison.pairContext(for: context))
        let secondLoad = try XCTUnwrap(comparison.beginDecisionLoad(secondSelection))
        comparison.finishDecision(.init(revision: 3, acceptedVersion: first.version), token: secondLoad)
        XCTAssertNil(comparison.beginDecisionChange(.undo, for: secondSelection))
        XCTAssertNotNil(comparison.beginDecisionChange(.accept, for: secondSelection))
    }

    @MainActor
    func testConflictReloadRequiresFreshExplicitAction() throws {
        let context = context()
        let candidate = try preview("candidate", pitch: 45)
        var comparison = selected(candidate, context: context)
        let selection = try XCTUnwrap(comparison.pairContext(for: context))
        let load = try XCTUnwrap(comparison.beginDecisionLoad(selection))
        comparison.finishDecision(.init(revision: 0, acceptedVersion: nil), token: load)
        let acceptance = try XCTUnwrap(comparison.beginDecisionChange(.accept, for: selection))
        XCTAssertTrue(comparison.beginDecisionReload(token: acceptance.token, notice: .changed))
        XCTAssertEqual(comparison.reviewAvailability(for: context), .checking)
        XCTAssertNil(comparison.beginDecisionChange(.accept, for: selection))
        comparison.finishDecision(.init(revision: 7, acceptedVersion: candidate.version), token: acceptance.token)
        XCTAssertEqual(comparison.reviewNotice(for: context), .changed)
        XCTAssertEqual(comparison.reviewAvailability(for: context), .ready(.init(revision: 7, acceptedVersion: candidate.version)))
        XCTAssertEqual(comparison.selected(for: context)?.id, candidate.id)
        XCTAssertNil(comparison.beginDecisionChange(.accept, for: selection))
        let undo = try XCTUnwrap(comparison.beginDecisionChange(.undo, for: selection))
        XCTAssertEqual(undo.revision, 7)
    }

    @MainActor
    func testSelectionAndContextRejectLateDecisionResponses() throws {
        let context = context()
        let changed = self.context(source: "new.wav")
        let first = try preview("first", pitch: 45)
        let second = try preview("second", pitch: 48)
        var comparison = selected(first, other: second, context: context)
        let selection = try XCTUnwrap(comparison.pairContext(for: context))
        let load = try XCTUnwrap(comparison.beginDecisionLoad(selection))
        comparison.finishDecision(.init(revision: 0, acceptedVersion: nil), token: load)
        let acceptance = try XCTUnwrap(comparison.beginDecisionChange(.accept, for: selection))
        comparison.select(second.id, for: context)
        XCTAssertFalse(comparison.beginDecisionReload(token: acceptance.token, notice: .changed))
        comparison.finishDecision(.init(revision: 1, acceptedVersion: first.version), token: acceptance.token)
        XCTAssertEqual(comparison.reviewAvailability(for: context), .checking)
        let secondSelection = try XCTUnwrap(comparison.pairContext(for: context))
        let secondLoad = try XCTUnwrap(comparison.beginDecisionLoad(secondSelection))
        XCTAssertEqual(comparison.reviewAvailability(for: changed), .none)
        let newToken = comparison.begin(changed)
        comparison.finish([second], token: newToken)
        comparison.select(second.id, for: changed)
        comparison.finishDecision(.init(revision: 8, acceptedVersion: second.version), token: secondLoad)
        XCTAssertEqual(comparison.reviewAvailability(for: changed), .checking)
        comparison.select(nil, for: changed)
        XCTAssertEqual(comparison.reviewAvailability(for: changed), .none)
    }

    @MainActor
    func testExportOnlyAcceptedVersionAndKeepsReviewAndComparison() throws {
        let context = context()
        let first = try preview("first", pitch: 45)
        let second = try preview("second", pitch: 48)
        var comparison = selected(first, other: second, context: context)
        let selection = try XCTUnwrap(comparison.pairContext(for: context))
        let pair = try makePair(comparison: &comparison, selection: selection)
        let load = try XCTUnwrap(comparison.beginDecisionLoad(selection))
        XCTAssertNil(comparison.beginDecisionChange(.export, for: selection))
        comparison.finishDecision(.init(revision: 1, acceptedVersion: second.version), token: load)
        XCTAssertNil(comparison.beginDecisionChange(.export, for: selection))
        let accept = try XCTUnwrap(comparison.beginDecisionChange(.accept, for: selection))
        let accepted = MidiReviewDecision(revision: 2, acceptedVersion: first.version)
        comparison.finishDecision(accepted, token: accept.token)

        let export = try XCTUnwrap(comparison.beginDecisionChange(.export, for: selection))
        XCTAssertEqual(export.revision, 2)
        XCTAssertEqual(comparison.reviewAvailability(for: context), .exporting(accepted))
        XCTAssertNil(comparison.beginDecisionChange(.export, for: selection))
        XCTAssertNil(comparison.beginDecisionChange(.undo, for: selection))
        XCTAssertNil(comparison.beginDecisionChange(.accept, for: selection))
        XCTAssertTrue(comparison.finishExport(token: export.token))
        XCTAssertFalse(comparison.finishExport(token: export.token))
        XCTAssertEqual(comparison.reviewAvailability(for: context), .ready(accepted))
        XCTAssertNil(comparison.reviewNotice(for: context))
        XCTAssertEqual(comparison.pairAvailability(for: context), .ready(pair))
        XCTAssertEqual(comparison.selected(for: context)?.id, first.id)
    }

    @MainActor
    func testExportFailureReloadAndSelectionRejectLateFinderReveal() throws {
        let context = context()
        let first = try preview("first", pitch: 45)
        let second = try preview("second", pitch: 48)
        var comparison = selected(first, other: second, context: context)
        let selection = try XCTUnwrap(comparison.pairContext(for: context))
        let load = try XCTUnwrap(comparison.beginDecisionLoad(selection))
        comparison.finishDecision(.init(revision: 2, acceptedVersion: first.version), token: load)
        let failed = try XCTUnwrap(comparison.beginDecisionChange(.export, for: selection))
        XCTAssertTrue(comparison.beginDecisionReload(token: failed.token, notice: .exportFailed))
        XCTAssertNil(comparison.beginDecisionChange(.export, for: selection))
        XCTAssertFalse(comparison.finishExport(token: failed.token))
        comparison.finishDecision(.init(revision: 3, acceptedVersion: first.version), token: failed.token)
        XCTAssertEqual(comparison.reviewNotice(for: context), .exportFailed)
        let conflict = try XCTUnwrap(comparison.beginDecisionChange(.export, for: selection))
        XCTAssertEqual(conflict.revision, 3)
        XCTAssertTrue(comparison.beginDecisionReload(token: conflict.token, notice: .changed))
        comparison.finishDecision(.init(revision: 4, acceptedVersion: second.version), token: conflict.token)
        XCTAssertEqual(comparison.reviewNotice(for: context), .changed)
        XCTAssertNil(comparison.beginDecisionChange(.export, for: selection))

        comparison.select(second.id, for: context)
        let secondSelection = try XCTUnwrap(comparison.pairContext(for: context))
        let secondLoad = try XCTUnwrap(comparison.beginDecisionLoad(secondSelection))
        comparison.finishDecision(.init(revision: 4, acceptedVersion: second.version), token: secondLoad)
        let export = try XCTUnwrap(comparison.beginDecisionChange(.export, for: secondSelection))
        comparison.select(nil, for: context)
        XCTAssertFalse(comparison.finishExport(token: export.token))
        XCTAssertFalse(comparison.beginDecisionReload(token: export.token, notice: .changed))
        XCTAssertNil(comparison.reviewNotice(for: context))

        comparison.select(second.id, for: context)
        let nextLoad = try XCTUnwrap(comparison.beginDecisionLoad(secondSelection))
        comparison.finishDecision(.init(revision: 4, acceptedVersion: second.version), token: nextLoad)
        let partSwitch = try XCTUnwrap(comparison.beginDecisionChange(.export, for: secondSelection))
        let otherPart = MidiProposalComparison.Context(source: context.source, set: context.set, kind: .drums)
        _ = comparison.begin(otherPart)
        XCTAssertFalse(comparison.finishExport(token: partSwitch.token))
        XCTAssertEqual(comparison.reviewAvailability(for: otherPart), .none)
    }

    @MainActor
    func testCompactPanelAlongsideSpectrum() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try midi(pitch: 40).write(to: directory.appendingPathComponent("bass.mid"))
        let context = self.context(directory: directory)
        let candidate = try preview("d8c74ea28f3a7dc8", pitch: 45)
        var comparison = selected(candidate, context: context)
        let selection = try XCTUnwrap(comparison.pairContext(for: context))
        _ = try makePair(comparison: &comparison, selection: selection)
        let load = try XCTUnwrap(comparison.beginDecisionLoad(selection))
        comparison.finishDecision(.init(revision: 0, acceptedVersion: nil), token: load)
        try shot(context: context, comparison: comparison, height: 84, name: "moca46-review-pending")
        let acceptance = try XCTUnwrap(comparison.beginDecisionChange(.accept, for: selection))
        comparison.finishDecision(.init(revision: 1, acceptedVersion: candidate.version), token: acceptance.token)
        try shot(context: context, comparison: comparison, height: 84, name: "moca46-review-accepted")
        try shot(context: context, comparison: comparison, height: 56, name: "moca46-review-minimum")
        try shot(context: context, comparison: comparison, height: 56, name: "moca46-review-midi-only", spectrum: false)
        let export = try XCTUnwrap(comparison.beginDecisionChange(.export, for: selection))
        try shot(context: context, comparison: comparison, height: 56, name: "moca46-review-exporting")
        XCTAssertTrue(comparison.beginDecisionReload(token: export.token, notice: .exportFailed))
        comparison.finishDecision(.init(revision: 1, acceptedVersion: candidate.version), token: export.token)
        try shot(context: context, comparison: comparison, height: 56, name: "moca46-review-export-failed")
        let conflict = try XCTUnwrap(comparison.beginDecisionChange(.export, for: selection))
        XCTAssertTrue(comparison.beginDecisionReload(token: conflict.token, notice: .changed))
        comparison.finishDecision(.init(revision: 2, acceptedVersion: candidate.version), token: conflict.token)
        try shot(context: context, comparison: comparison, height: 84, name: "moca46-review-conflict")
        let other = try XCTUnwrap(comparison.beginDecisionChange(.export, for: selection))
        XCTAssertTrue(comparison.beginDecisionReload(token: other.token, notice: .changed))
        comparison.finishDecision(.init(revision: 3, acceptedVersion: "different"), token: other.token)
        try shot(context: context, comparison: comparison, height: 56, name: "moca46-review-other-accepted")
    }

    @MainActor
    func testCompactStemPreparationStatuses() throws {
        let width: CGFloat = 440
        let columns = StemLaneColumns(leading: StemLaneMetrics.headerWidth, trailing: 0)
        let lanes = [StemKind.drums, .bass].map { StemLane(kind: $0, peaks: [0.2, 0.5, 0.8, 0.4, 0.2], rmsDb: -20) }
        let sections = [WaveformSection(start: 0, color: .blue, label: "I"),
                        WaveformSection(start: 0.4, color: .green, label: "B")]
        for (name, phase, failure) in [("starting", "Starting Studio…" as String?, nil as String?),
                                       ("bpm", "Detecting tempo…", nil),
                                       ("retry", nil, "Studio unavailable — retry MIDI generation")] {
            let state = failure.map { MidiState.failed($0) } ?? .idle
            let view = StemLanesView(state: .ready, lanes: lanes, progress: 0.3, hasTrack: true,
                                     columns: columns, sections: sections, grid: BeatGrid(bpm: 120, downbeat: 0),
                                     duration: 30, midi: state, midiPhase: phase, midiFailure: failure,
                                     analyzerFeed: AnalyzerFeed(layers: []))
                .frame(width: width, height: StemLanesView.contentHeight(state: .ready, lanes: lanes, hasGrid: true))
            try stemShot(view, name: name)
        }
        let working = StemsState.separating(progress: 0.4, eta: 80, stage: "separating")
        for (name, phase) in [("separation-starting", "Starting Studio…" as String?), ("separation-progress", nil)] {
            let view = StemsHeaderAccessory(state: phase == nil ? working : .queued(position: 1),
                                            modelName: nil, isMixDirty: false, audition: nil,
                                            studioPhase: phase, trailingWidth: 0, onCancel: {}, onReset: {})
                .frame(width: width)
            try stemShot(view, name: name)
        }
    }

    @MainActor
    private func stemShot<V: View>(_ content: V, name: String) throws {
        let view = content.padding(8).background(Color(white: 0.115)).environment(\.colorScheme, .dark)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("moca52-stems-" + name + ".png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        print("STEM-SHOT", url.path)
    }

    @MainActor
    private func shot(context: MidiProposalComparison.Context, comparison: MidiProposalComparison,
                      height: CGFloat, name: String, spectrum: Bool = true) throws {
        let panel = MidiViewerPanel(kind: .bass, set: context.set, time: 0.3, panelHeight: height,
                                    source: context.source, canAudition: true,
                                    onAuditionPair: { _, _ in XCTFail("Unexpected playback") },
                                    onEndPair: { XCTFail("Unexpected playback change") }, comparison: comparison)
        var frame = AnalyzerFrame.silent
        frame.isSilent = false
        frame.spectrum = (0..<AnalyzerFrame.pointCount).map { -15 - Float($0) * 0.75 }
        frame.peaks = frame.spectrum.map { $0 + 4 }
        let feed = AnalyzerFeed(layers: [.init(target: .mix, frame: frame)])
        let view = HStack(spacing: 8) {
            panel.panelContent
            if spectrum {
                AnalyzerPanel(panelHeight: height, targets: [.mix], feed: feed, compact: true)
            }
        }
        .frame(width: 800, height: height)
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
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(name + ".png")
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: url)
        print("REVIEW-SHOT", url.path)
    }

    @MainActor
    private func context(source: String = "song.wav", directory: URL = URL(fileURLWithPath: "/synthetic/guide")) -> MidiProposalComparison.Context {
        let sourceURL = URL(fileURLWithPath: "/synthetic/" + source)
        let set = MidiSet(directory: directory,
                          manifest: MidiManifest(version: 26, bpm: 120, tick0Seconds: 0,
                                                 source: .init(path: sourceURL.path, size: 1),
                                                 parts: ["bass": .init(midi: "bass.mid")], files: []))
        return .init(source: sourceURL, set: set, kind: .bass)
    }

    @MainActor
    private func selected(_ preview: MidiProposalPreview, other: MidiProposalPreview? = nil,
                          context: MidiProposalComparison.Context) -> MidiProposalComparison {
        var comparison = MidiProposalComparison()
        let token = comparison.begin(context)
        comparison.finish([preview] + [other].compactMap { $0 }, token: token)
        comparison.select(preview.id, for: context)
        return comparison
    }

    @MainActor
    private func makePair(comparison: inout MidiProposalComparison,
                          selection: MidiProposalComparison.PairContext) throws -> MidiPreviewPair {
        let token = try XCTUnwrap(comparison.beginPairCheck(selection))
        let pair = MidiPreviewPair(baseURL: URL(fileURLWithPath: "/synthetic/base.flac"),
                                   proposalURL: URL(fileURLWithPath: "/synthetic/proposal.flac"), frames: 22_050, gain: 1)
        comparison.finishPairCheck(pair, token: token)
        return pair
    }

    private func preview(_ version: String, pitch: UInt8) throws -> MidiProposalPreview {
        let proposal = MidiProposal(requestID: "request", version: version, part: "bass",
                                    midiURL: URL(fileURLWithPath: "/synthetic/proposal.mid"), midiData: midi(pitch: pitch),
                                    noteCount: 1, duration: 0.5, channel: 0)
        return try XCTUnwrap(MidiProposalPreview(proposal: proposal, guideBPM: 120))
    }

    private func midi(pitch: UInt8) -> Data {
        let track: [UInt8] = [0, 0xFF, 0x51, 3, 0x07, 0xA1, 0x20,
                              0, 0x90, pitch, 100, 0x83, 0x60, 0x80, pitch, 0, 0, 0xFF, 0x2F, 0]
        return Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 1, 0xE0,
                     77, 84, 114, 107, 0, 0, 0, UInt8(track.count)] + track)
    }
}
#endif
