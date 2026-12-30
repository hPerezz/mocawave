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

    #if MOCA_LIVE_DEV
    @MainActor
    func testEvidenceWindowClippedAtTrackEndStaysOnClockAcrossMidiSwitches() throws {
        let duration = 3.3
        let window = try XCTUnwrap(StudioEvidenceRoute.window(at: 3.05, duration: duration,
                                                              grid: nil, bpm: 400))
        let seconds = try XCTUnwrap(StudioEvidenceRoute.loopSeconds(for: window, duration: duration))
        let lower = Int64((seconds.lowerBound * rate).rounded())
        let upper = Int64((seconds.upperBound * rate).rounded())
        XCTAssertEqual(lower, Int64((1.2 * rate).rounded()))
        XCTAssertEqual(upper, Int64((duration * rate).rounded()))
        let length = Int(upper - lower)
        let firstMarker = 3584
        let lastMarker = length - 512

        // Mark just outside each bound too, so a shifted or extended loop cannot pass.
        let impulses = [Int(lower) - 1, Int(lower) + firstMarker,
                        Int(lower) + lastMarker, Int(upper)]
        try withPlayer(offset: 17, impulses: impulses, frames: Int(upper) + 32) { player, engine, _ in
            let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
            player.scheduleLoopSegment((upper - 4096)..<upper, at: 0, sourceRate: rate)
            for turn in 0..<3 {
                player.scheduleLoopSegment(lower..<upper, at: Int64(4096 + turn * length), sourceRate: rate)
            }
            player.apply(lanes, audible: true, proposed: false)
            player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
            try assertImpulse(engine, at: 3584, channel: 0, gain: 0.5)

            let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                    frameCapacity: 4096))
            for (selection, channel, gain) in [(true, 1, Float(0.5)), (false, 0, Float(0.5))] {
                player.apply(lanes, audible: true, proposed: selection)
                var hits = [[Int](), [Int]()]
                var elapsed = 0
                while elapsed < length {
                    let count = min(4096, length - elapsed)
                    XCTAssertEqual(try engine.renderOffline(AVAudioFrameCount(count), to: out), .success)
                    for c in 0..<2 {
                        for frame in 0..<count where abs(out.floatChannelData![c][frame]) > 0.06 {
                            hits[c].append(elapsed + frame)
                            if c == channel {
                                XCTAssertEqual(out.floatChannelData![c][frame], gain, accuracy: 0.001)
                            }
                        }
                    }
                    elapsed += count
                }
                XCTAssertEqual(hits[channel], [firstMarker, lastMarker])
                XCTAssertEqual(hits[1 - channel], [])
            }
        }
    }
    #endif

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
    func testPairLoopClockWith48kTransportAnd441kPreview() throws {
        let outputRate = 48_000.0
        let loop: Range<Int64> = 4096..<8192
        let marker = 3584
        let block = 4096
        for offset in [-17, 17] {
            try withPlayer(offset: offset, impulses: [Int(loop.lowerBound) + marker],
                           sourceRate: outputRate, markerWidth: 96) { player, engine, pair in
                let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
                for turn in 0..<10 {
                    player.scheduleLoopSegment(loop, at: Int64(turn * block), sourceRate: outputRate)
                }
                let selections: [Bool?] = [false, true, nil, nil, nil, nil, true, false, true, nil]
                let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                        frameCapacity: AVAudioFrameCount(block)))
                player.apply(lanes, audible: true, proposed: selections[0])
                player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: outputRate))
                var convertedMarker: Int?
                for (turn, selection) in selections.enumerated() {
                    player.apply(lanes, audible: true, proposed: selection)
                    XCTAssertTrue(player.hasPreviewPair(.bass, pair: pair))
                    XCTAssertEqual(try engine.renderOffline(AVAudioFrameCount(block), to: out), .success)
                    let channel = selection == false ? 0 : 1
                    let gain: Float = selection == nil ? 0.125 : 0.5
                    let audible = out.floatChannelData![channel]
                    let silent = out.floatChannelData![1 - channel]
                    let hits = (0..<block).filter { audible[$0] > gain / 2 }
                    let first = try XCTUnwrap(hits.first)
                    let last = try XCTUnwrap(hits.last)
                    // The mix is native 48kHz, while the mixer resamples the pair.
                    // Core Audio adds a small fixed filter delay (18 output frames on this runner).
                    // Bound the absolute delay and separately enforce continuity to within
                    // two frames across switches/loops despite fractional frame rounding.
                    if selection == nil {
                        XCTAssertEqual(first, marker, accuracy: 1)
                    } else {
                        XCTAssertLessThanOrEqual(abs(first - marker), 24)
                        if convertedMarker == nil { convertedMarker = first }
                        XCTAssertEqual(first, try XCTUnwrap(convertedMarker), accuracy: 2,
                                       "offset \(offset), turn \(turn)")
                    }
                    XCTAssertEqual(last - first, 95, accuracy: 2)
                    XCTAssertTrue((first + 24..<first + 72).allSatisfy {
                        abs(audible[$0] - gain) < 0.005
                    })
                    XCTAssertTrue((0..<block).allSatisfy { abs(silent[$0]) < 0.005 })
                    XCTAssertTrue((0..<first - 64).allSatisfy { abs(audible[$0]) < 0.005 })
                    XCTAssertTrue((last + 64..<block).allSatisfy { abs(audible[$0]) < 0.005 })
                }
            }
        }
    }

    @MainActor
    func testOfflineRenderCostWithMutedPair() throws {
        let outputRate = 48_000.0
        var timings: [Bool: [Double]] = [:]
        for _ in 0..<3 {
            for installPair in [false, true] {
                try withPlayer(offset: 17, impulses: [7680], sourceRate: outputRate,
                               includePair: installPair) { player, engine, _ in
                    let lanes = [StemLane(kind: .bass, peaks: [1], rmsDb: -10)]
                    let block: Int64 = 4096
                    for turn in 0..<128 {
                        player.scheduleLoopSegment(4096..<8192, at: Int64(turn) * block, sourceRate: outputRate)
                    }
                    player.apply(lanes, audible: true)
                    player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: outputRate))
                    let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                                            frameCapacity: AVAudioFrameCount(block)))
                    for _ in 0..<8 {
                        XCTAssertEqual(try engine.renderOffline(AVAudioFrameCount(block), to: out), .success)
                    }
                    let start = ProcessInfo.processInfo.systemUptime
                    for _ in 0..<120 {
                        XCTAssertEqual(try engine.renderOffline(AVAudioFrameCount(block), to: out), .success)
                    }
                    timings[installPair, default: []].append(ProcessInfo.processInfo.systemUptime - start)
                }
            }
        }
        print("Offline 120 x 4096 frames, seconds: without pair \(timings[false, default: []]); muted pair \(timings[true, default: []])")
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
                            sourceRate: Double? = nil, markerWidth: Int = 1, includePair: Bool = true,
                            frames: Int = 16_384,
                            body: (StemPlayer, AVAudioEngine, MidiPreviewPair) throws -> Void) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sourceRate = sourceRate ?? rate
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sourceRate, channels: 2))

        func fixture(_ name: String, channel: Int, amplitude: Float, fixtureRate: Double) throws -> URL {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: fixtureRate, channels: 2))
            let url = directory.appendingPathComponent(name + ".wav")
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
            buffer.frameLength = buffer.frameCapacity
            for c in 0..<2 { buffer.floatChannelData![c].update(repeating: 0, count: frames) }
            for index in impulses {
                let start = Int((Double(index + offset) * fixtureRate / sourceRate).rounded())
                let end = Int((Double(index + offset + markerWidth) * fixtureRate / sourceRate).rounded())
                for frame in start..<max(start + 1, end) { buffer.floatChannelData![channel][frame] = amplitude }
            }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            return url
        }

        let stem = try fixture("stem", channel: 1, amplitude: 0.125, fixtureRate: sourceRate)
        let ordinary = try fixture("ordinary", channel: 0, amplitude: 0.25, fixtureRate: sourceRate)
        let base = try fixture("base", channel: 0, amplitude: 0.5, fixtureRate: rate)
        let proposal = try fixture("proposal", channel: 1, amplitude: 0.5, fixtureRate: rate)
        // The shared gain was already applied in the render. Playback must use unity.
        let pair = MidiPreviewPair(baseURL: base, proposalURL: proposal, frames: Int64(frames), gain: 0.5)
        let manifest = StemManifest(version: 1, model: "synthetic", source: .init(path: "impulse", size: nil, duration: 1),
                                    sampleRate: sourceRate, created: nil, stems: [])
        let set = StemSet(directory: directory, manifest: manifest, files: [(.bass, stem, -10)])
        let engine = AVAudioEngine()
        let player = StemPlayer()
        defer { player.stop(); engine.stop(); player.detach() }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        XCTAssertTrue(player.attach(set, to: engine, offsetFrames: offset))
        XCTAssertTrue(player.installPreview(.bass, url: ordinary))
        if includePair { XCTAssertTrue(player.installPreviewPair(.bass, pair: pair)) }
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
