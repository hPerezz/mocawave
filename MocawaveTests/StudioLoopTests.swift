import AVFoundation
import XCTest
@testable import Mocawave

final class StudioLoopTests: XCTestCase {
    @MainActor
    func testLoopRendersPartialFirstPassAndKeepsClippedStemAligned() throws {
        for rate in [44_100.0, 48_000.0] { try renderLoop(rate: rate) }
    }

    @MainActor
    private func renderLoop(rate: Double) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        let engine = AVAudioEngine()
        let player = StemPlayer()
        let manifest = StemManifest(version: 1, model: "loop", source: .init(path: "impulse", size: nil, duration: 1),
                                    sampleRate: rate, created: nil, stems: [])
        var set = StemSet(directory: dir, manifest: manifest, files: [])
        for kind in [StemKind.bass, .drums] {
            let url = dir.appendingPathComponent(kind.rawValue + ".wav")
            // The drums stem ends 57 frames before B, including decoder delay.
            let count = kind == .bass ? 2048 : 984
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<2 {
                buffer.floatChannelData![channel].update(repeating: 0, count: count)
            }
            buffer.floatChannelData![kind == .bass ? 0 : 1][832 + 17] = 0.5
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
            set.files.append((kind, url, -20))
        }
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 2048)
        XCTAssertTrue(player.attach(set, to: engine, offsetFrames: 17))
        defer { player.stop(); engine.stop(); player.detach() }
        try engine.start()
        player.scheduleLoopSegment(768..<1024, at: 0, sourceRate: rate)
        for pass in 0..<12 {
            player.scheduleLoopSegment(512..<1024, at: Int64(256 + pass * 512), sourceRate: rate)
        }
        player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
        let out = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 2048))
        var hits = [[Int](), [Int]()]
        for block in 0..<3 {
            XCTAssertEqual(try engine.renderOffline(2048, to: out), .success)
            for channel in 0..<2 {
                for i in 0..<Int(out.frameLength) where abs(out.floatChannelData![channel][i]) > 0.25 {
                    hits[channel].append(block * 2048 + i)
                }
            }
        }
        for channel in 0..<2 {
            XCTAssertEqual(hits[channel], (0..<12).map { 64 + 512 * $0 }, "Sample rate \(rate)")
        }
    }
}
