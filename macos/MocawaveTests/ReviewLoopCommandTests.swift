#if MOCA_LIVE_DEV && DEBUG
import AVFoundation
import XCTest
@testable import Mocawave

final class ReviewLoopCommandTests: XCTestCase {
    @MainActor
    func testReviewReplacesPausedLoopAndRevealsSelectionAtBothSampleRates() throws {
        for rate in [44_100.0, 48_000.0] {
            try exerciseCommand(rate: rate)
        }
    }

    @MainActor
    private func exerciseCommand(rate: Double) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("synthetic.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(4 * rate)))
        buffer.frameLength = buffer.frameCapacity
        for channel in 0..<2 {
            buffer.floatChannelData![channel].update(repeating: 0, count: Int(buffer.frameLength))
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        let player = try AudioPlayerViewModel(transportTestFile: url)
        XCTAssertEqual(player.duration, 4)
        player.setStudioLoop(0.25..<0.75)
        player.seek(to: 0.5)
        var selection: Range<Double>? = 0.3..<0.4
        var selectionLoop = player.studioLoop
        var viewport = StemViewport(scale: 8, start: 0)
        let priorLoop = player.studioLoop
        let priorTime = player.currentTime
        let priorFrames = player.transportTestLoopFrames
        let priorStartingFrame = player.transportTestStartingFrame
        let priorSelection = selection
        let priorViewport = viewport
        XCTAssertFalse(player.isPlaying)

        let wrong = proposal(reviewRange: nil)
        XCTAssertFalse(ReviewLoopCommand.apply(proposal: wrong, player: player,
                                               selection: &selection, selectionLoop: &selectionLoop,
                                               viewport: &viewport))
        XCTAssertFalse(ReviewLoopCommand.apply(proposal: proposal(reviewRange: 3.9..<4.25), player: player,
                                               selection: &selection, selectionLoop: &selectionLoop,
                                               viewport: &viewport))
        XCTAssertEqual(player.studioLoop, priorLoop)
        XCTAssertEqual(player.currentTime, priorTime)
        XCTAssertEqual(player.transportTestLoopFrames, priorFrames)
        XCTAssertEqual(player.transportTestStartingFrame, priorStartingFrame)
        XCTAssertEqual(selectionLoop, priorLoop)
        XCTAssertEqual(selection, priorSelection)
        XCTAssertEqual(viewport, priorViewport)
        XCTAssertFalse(player.isPlaying)

        let range = 2.123456..<2.789123
        let actual = ((range.lowerBound * rate).rounded() / rate)..<((range.upperBound * rate).rounded() / rate)
        XCTAssertTrue(ReviewLoopCommand.apply(proposal: proposal(reviewRange: range), player: player,
                                              selection: &selection, selectionLoop: &selectionLoop,
                                              viewport: &viewport))
        XCTAssertEqual(player.studioLoop, actual)
        XCTAssertEqual(player.transportTestLoopFrames, Int64((range.lowerBound * rate).rounded())..<Int64((range.upperBound * rate).rounded()))
        XCTAssertEqual(player.transportTestStartingFrame, Int64((range.lowerBound * rate).rounded()))
        XCTAssertEqual(player.currentTime, actual.lowerBound, accuracy: 0.000000001)
        XCTAssertEqual(selectionLoop, actual)
        let normalized = (actual.lowerBound / 4)..<(actual.upperBound / 4)
        XCTAssertEqual(selection, normalized)
        XCTAssertGreaterThanOrEqual(viewport.local(normalized.lowerBound), -0.000001)
        XCTAssertLessThanOrEqual(viewport.local(normalized.upperBound), 1.000001)
        XCTAssertFalse(player.isPlaying)
    }

    private func proposal(reviewRange: Range<Double>?) -> MidiProposal {
        MidiProposal(requestID: "synthetic", version: "review", part: "bass",
                     midiURL: URL(fileURLWithPath: "/synthetic/review.mid"), midiData: Data(),
                     noteCount: 1, duration: 4, channel: 0, reviewRange: reviewRange)
    }
}
#endif
