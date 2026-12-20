import AVFoundation
import XCTest
@testable import Mocawave

final class PairAuditionTests: XCTestCase {
    private let rate = 44_100.0

    @MainActor
    func testSwitchesBetweenPairAndOrdinaryMidiWithoutReschedulingLoop() throws {
        try withPlayer(offset: 17, impulses: [7936]) { player, engine, pair in
            // The first pass is a partial loop and subsequent passes are full loops.
            // A, B and ordinary MIDI all have different channel/level signatures.
            player.scheduleLoopSegment(4352..<8192, at: 0, sourceRate: rate)
            for i in 0..<5 {
                player.scheduleLoopSegment(4096..<8192, at: Int64(3840 + i * 4096), sourceRate: rate)
            }
            let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
            player.apply(lanes, audible: true, proposed: false)
            player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
            try assertImpulse(engine, at: 3584, channel: 0, gain: 0.5)

            player.apply(lanes, audible: true, proposed: true)
            try assertImpulse(engine, at: 3584, channel: 1, gain: 0.5)

            player.apply(lanes, audible: true, audition: .midi(.bass))
            try assertImpulse(engine, at: 3584, channel: 0, gain: 0.25)

            // Re-select the pair after ordinary MIDI, with no detach or re-prime.
            XCTAssertTrue(player.hasPreviewPair(.bass, pair: pair))
            XCTAssertTrue(player.installPreviewPair(.bass, pair: pair))
            player.apply(lanes, audible: true, proposed: false)
            try assertImpulse(engine, at: 3584, channel: 0, gain: 0.5)

            // Leaving the comparison restores the stem mix and mutes both pair files.
            player.apply(lanes, audible: true)
            try assertImpulse(engine, at: 3584, channel: 1, gain: 0.125)
        }
    }

    @MainActor
    func testPairKeepsItsLoopClockWhileReturningToStemMix() throws {
        for offset in [-17, 17] {
            try withPlayer(offset: offset, impulses: [7680]) { player, engine, pair in
                let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
                let loop: Range<Int64> = 4096..<8192
                for turn in 0..<10 {
                    player.scheduleLoopSegment(loop, at: Int64(turn * 4096), sourceRate: rate)
                }
                player.apply(lanes, audible: true, proposed: false)
                player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
                try assertImpulse(engine, at: 3584, channel: 0, gain: 0.5)
                player.apply(lanes, audible: true, proposed: true)
                try assertImpulse(engine, at: 3584, channel: 1, gain: 0.5)

                // All four players share the same render clock, including the
                // ordinary preview and the two muted pair nodes during the mix.
                let decoders = engine.attachedNodes.compactMap { $0 as? AVAudioPlayerNode }
                XCTAssertEqual(decoders.count, 4)
                func decoderPositions() throws -> [AVAudioFramePosition] {
                    try decoders.map { node in
                        XCTAssertTrue(node.isPlaying)
                        let render = try XCTUnwrap(node.lastRenderTime)
                        return try XCTUnwrap(node.playerTime(forNodeTime: render)).sampleTime
                    }
                }

                player.apply(lanes, audible: true)
                try assertImpulse(engine, at: 3584, channel: 1, gain: 0.125)
                let before = try decoderPositions()
                for _ in 0..<3 {
                    try assertImpulse(engine, at: 3584, channel: 1, gain: 0.125)
                }
                let after = try decoderPositions()
                for (previous, current) in zip(before, after) {
                    XCTAssertEqual(current - previous, 3 * 4096)
                }

                XCTAssertTrue(player.hasPreviewPair(.bass, pair: pair))
                player.apply(lanes, audible: true, proposed: true)
                try assertImpulse(engine, at: 3584, channel: 1, gain: 0.5)
                player.apply(lanes, audible: true, proposed: false)
                try assertImpulse(engine, at: 3584, channel: 0, gain: 0.5)
                player.apply(lanes, audible: true, proposed: true)
                try assertImpulse(engine, at: 3584, channel: 1, gain: 0.5)
                player.apply(lanes, audible: true)
                try assertImpulse(engine, at: 3584, channel: 1, gain: 0.125)
            }
        }
    }

    @MainActor
    func testPairTransitionPreservesCombinedGain() throws {
        try withPlayer(offset: 17, impulses: [1024, 3584, 5120, 7680]) { player, engine, _ in
            let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
            player.apply(lanes, audible: true, proposed: false)
            player.prepare(from: 0)
            player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
            let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096))
            XCTAssertEqual(try engine.renderOffline(4096, to: out), .success)
            XCTAssertEqual(out.floatChannelData![0][3584], 0.5, accuracy: 0.001)
            XCTAssertEqual(out.floatChannelData![1][3584], 0, accuracy: 0.001)

            player.apply(lanes, audible: true, proposed: true)
            XCTAssertEqual(try engine.renderOffline(4096, to: out), .success)
            let left = out.floatChannelData![0]
            let right = out.floatChannelData![1]
            // The ramp length can differ between renderers. During the switch,
            // summing the two marked channels must still give the original level.
            for frame in [1024, 3584] {
                XCTAssertGreaterThanOrEqual(left[frame], 0)
                XCTAssertGreaterThanOrEqual(right[frame], 0)
                XCTAssertEqual(left[frame] + right[frame], 0.5, accuracy: 0.001)
            }
            XCTAssertEqual(left[3584], 0, accuracy: 0.001)
            XCTAssertEqual(right[3584], 0.5, accuracy: 0.001)
            let hits = (0..<Int(out.frameLength)).filter { abs(left[$0] + right[$0]) > 0.06 }
            XCTAssertEqual(hits, [1024, 3584])
        }
    }

    @MainActor
    func testSeekAndNegativeOffsetPositionBothRendersOnSameClock() throws {
        for offset in [-17, 17] {
            try withPlayer(offset: offset, impulses: [3584, 7680, 11776]) { player, engine, _ in
                let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
                player.apply(lanes, audible: true, proposed: false)
                // Jump forward on the track while paused. Both renders are prepared
                // on the source clock rather than based on MIDI note/bar zero.
                player.prepare(from: 4096.0 / rate)
                player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
                try assertImpulse(engine, at: 3584, channel: 0, gain: 0.5)
                player.apply(lanes, audible: true, proposed: true)
                try assertImpulse(engine, at: 3584, channel: 1, gain: 0.5)

                player.stop()
                // Jump back to the start (also exercises negative decoder offset padding).
                player.prepare(from: 0)
                player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
                try assertImpulse(engine, at: 3584, channel: 1, gain: 0.5)
            }
        }
    }

    @MainActor
    func testReplacingPairIsAtomicAndKeepsOrdinaryPreviewSeparate() throws {
        try withPlayer(offset: 17, impulses: [7680]) { player, engine, pair in
            let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
            let missing = MidiPreviewPair(baseURL: pair.baseURL,
                                          proposalURL: pair.proposalURL.appendingPathExtension("missing"),
                                          frames: pair.frames, gain: pair.gain)
            XCTAssertFalse(player.installPreviewPair(.bass, pair: missing))
            XCTAssertTrue(player.hasPreviewPair(.bass, pair: pair))

            // A second valid pair should replace both decoders and remain independent of Lab.
            engine.stop()
            let newPair = MidiPreviewPair(baseURL: pair.proposalURL, proposalURL: pair.baseURL,
                                          frames: pair.frames, gain: pair.gain)
            XCTAssertTrue(player.installPreviewPair(.bass, pair: newPair))
            XCTAssertFalse(player.hasPreviewPair(.bass, pair: pair))
            try engine.start()
            player.prepare(from: 4096.0 / rate)
            player.apply(lanes, audible: true, proposed: false)
            player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
            try assertImpulse(engine, at: 3584, channel: 1, gain: 0.5)
            player.stop()
            player.prepare(from: 4096.0 / rate)
            player.apply(lanes, audible: true, audition: .midi(.bass))
            player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
            try assertImpulse(engine, at: 3584, channel: 0, gain: 0.25)
            player.stop()
            engine.stop()
            player.detach()
            XCTAssertFalse(player.hasPreviewPair(.bass, pair: newPair))
        }
    }

    @MainActor
    private func withPlayer(offset: Int, impulses: [Int],
                            body: (StemPlayer, AVAudioEngine, MidiPreviewPair) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let frames = 16_384
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))

        func fixture(_ name: String, channel: Int, amplitude: Float) throws -> URL {
            let url = directory.appendingPathComponent(name + ".wav")
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = buffer.frameCapacity
            for c in 0..<2 { buffer.floatChannelData![c].update(repeating: 0, count: frames) }
            for index in impulses { buffer.floatChannelData![channel][index + offset] = amplitude }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            return url
        }

        let stem = try fixture("stem", channel: 1, amplitude: 0.125)
        let ordinary = try fixture("ordinary", channel: 0, amplitude: 0.25)
        let base = try fixture("base", channel: 0, amplitude: 0.5)
        let proposal = try fixture("proposal", channel: 1, amplitude: 0.5)
        // The shared gain was already applied in the render. Playback must use unity.
        let pair = MidiPreviewPair(baseURL: base, proposalURL: proposal, frames: Int64(frames), gain: 0.5)
        let manifest = StemManifest(version: 1, model: "synthetic", source: .init(path: "impulse", size: nil, duration: 1),
                                    sampleRate: rate, created: nil, stems: [])
        let set = StemSet(directory: directory, manifest: manifest, files: [(.bass, stem, -10)])
        let engine = AVAudioEngine()
        let player = StemPlayer()
        defer { player.stop(); engine.stop(); player.detach() }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        XCTAssertTrue(player.attach(set, to: engine, offsetFrames: offset))
        XCTAssertTrue(player.installPreview(.bass, url: ordinary))
        XCTAssertTrue(player.installPreviewPair(.bass, pair: pair))
        try engine.start()
        try body(player, engine, pair)
    }

    private func assertImpulse(_ engine: AVAudioEngine, at expected: Int, channel: Int, gain: Float,
                               file: StaticString = #filePath, line: UInt = #line) throws {
        let block = 4096
        let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                frameCapacity: AVAudioFrameCount(block)))
        XCTAssertEqual(try engine.renderOffline(AVAudioFrameCount(block), to: out), .success, file: file, line: line)
        for c in 0..<2 {
            let data = out.floatChannelData![c]
            let hits = (0..<Int(out.frameLength)).filter { abs(data[$0]) > 0.06 }
            XCTAssertEqual(hits, c == channel ? [expected] : [], file: file, line: line)
            // AVAudioPlayerNode smooths gain changes for ~25 ms; impulses lie
            // after that ramp. Check both the absolute level and silent channel.
            XCTAssertEqual(data[expected], c == channel ? gain : 0, accuracy: 0.001, file: file, line: line)
        }
    }
}
