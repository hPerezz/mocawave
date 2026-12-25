import AVFoundation
import XCTest
@testable import Mocawave

@MainActor
func assertRenderedReviewLoop(pair: MidiPreviewPair, range: Range<Double>) async throws {
    let rate = 44_100.0
    let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
    let lower = Int64((range.lowerBound * rate).rounded())
    let upper = Int64((range.upperBound * rate).rounded())
    let length = Int(upper - lower)

    func decode(_ url: URL) throws -> [[Float]] {
        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.processingFormat.sampleRate, rate)
        XCTAssertEqual(file.processingFormat.channelCount, 2)
        file.framePosition = lower
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(length)))
        try file.read(into: buffer)
        guard Int(buffer.frameLength) == length else {
            XCTFail("Decoded review loop has \(buffer.frameLength) of \(length) expected frames")
            throw CocoaError(.fileReadCorruptFile)
        }
        let channels = try XCTUnwrap(buffer.floatChannelData)
        return (0..<2).map { Array(UnsafeBufferPointer(start: channels[$0], count: Int(buffer.frameLength))) }
    }

    let base = try decode(pair.baseURL)
    let proposal = try decode(pair.proposalURL)
    XCTAssertGreaterThan(base[0].map(abs).max() ?? 0, 0.01)
    XCTAssertGreaterThan(proposal[0].map(abs).max() ?? 0, 0.01)
    XCTAssertGreaterThan(zip(base[0], proposal[0]).map { abs($0 - $1) }.max() ?? 0, 0.01)

    // A spare decoder uses the real base file as a synthetic stem. It is muted
    // for the whole comparison. No production stems or audio devices are used.
    let manifest = StemManifest(version: 1, model: "synthetic",
                                source: .init(path: "fixture", size: nil, duration: pair.duration),
                                sampleRate: rate, created: nil, stems: [])
    let set = StemSet(directory: pair.baseURL.deletingLastPathComponent(),
                      manifest: manifest, files: [(.bass, pair.baseURL, -10)])
    let engine = AVAudioEngine()
    let player = StemPlayer()
    defer { player.stop(); engine.stop(); player.detach() }
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
    XCTAssertTrue(player.attach(set, to: engine))
    XCTAssertTrue(player.installPreviewPair(.bass, pair: pair))
    try engine.start()

    let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
    for turn in 0..<3 {
        player.scheduleLoopSegment(lower..<upper, at: Int64(turn * length), sourceRate: rate)
    }
    player.apply(lanes, audible: true, proposed: false)
    player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
    let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
    for (turn, proposed) in [false, true, false].enumerated() {
        player.apply(lanes, audible: true, proposed: proposed)
        XCTAssertTrue(player.hasPreviewPair(.bass, pair: pair))
        let expected = proposed ? proposal : base
        var elapsed = 0
        var maximumError: Float = 0
        while elapsed < length {
            let count = min(4096, length - elapsed)
            XCTAssertEqual(try engine.renderOffline(AVAudioFrameCount(count), to: out), .success)
            guard Int(out.frameLength) == count else {
                XCTFail("Rendered review loop has \(out.frameLength) of \(count) expected frames")
                return
            }
            let channels = try XCTUnwrap(out.floatChannelData)
            for channel in 0..<2 {
                for frame in 0..<count {
                    maximumError = max(maximumError, abs(channels[channel][frame] - expected[channel][elapsed + frame]))
                }
            }
            elapsed += count
        }
        print("Rendered review pass \(turn): \(elapsed) frames, maximum PCM error \(maximumError)")
        XCTAssertLessThanOrEqual(maximumError, 0.001, "PCM mismatch in A/B/A loop pass \(turn)")
        XCTAssertEqual(engine.manualRenderingSampleTime, Int64((turn + 1) * length))
    }
}
