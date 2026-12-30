import AVFoundation
import XCTest
@testable import Mocawave

final class WaveBandsTests: XCTestCase {
    /// One second each of lows, mids, highs and silence.
    private func song() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100 * 4)!
        buffer.frameLength = buffer.frameCapacity
        for (second, tone) in [(60.0, 0.8), (1_000, 0.3), (8_000, 0.1), (0, 0)].enumerated() {
            for frame in 0..<44_100 {
                buffer.floatChannelData![0][second * 44_100 + frame] = Float(sin(2 * .pi * tone.0 * Double(frame) / 44_100) * tone.1)
            }
        }
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testEachSoundFillsOnlyItsOwnBand() throws {
        let columns = try WaveformAnalyzer.analyzeColoredWaveform(url: song(), targetColumns: 40).columns
        XCTAssertEqual(columns.count, 40)
        // Away from the borders between the sounds.
        for (column, wanted) in [(5, SIMD3<Float>(1, 0, 0)), (15, SIMD3(0, 1, 0)), (25, SIMD3(0, 0, 1)), (35, SIMD3(0, 0, 0))] {
            let c = columns[column]
            for (level, target) in [(c.low, wanted.x), (c.mid, wanted.y), (c.high, wanted.z)] { XCTAssertEqual(level, target, accuracy: 0.12, "column \(column)") }
        }
    }

    func testABandTheTrackHardlyHasStaysSmall() {
        let levels = WaveformAnalyzer.bandLevels(Array(repeating: SIMD3(1, 0.000_01, 0.000_000_1), count: 50))
        XCTAssertEqual(levels[0].x, 1, accuracy: 0.001)
        XCTAssertLessThan(levels[0].y, 0.05)
        XCTAssertLessThan(levels[0].z, 0.05)
        XCTAssertEqual(WaveformAnalyzer.bandLevels([SIMD3(0, 0, 0)]), [SIMD3(0, 0, 0)])
        XCTAssertEqual(WaveformAnalyzer.bandLevels([]), [])
    }

    func testKeptSmallAndReadBack() throws {
        let columns = try WaveformAnalyzer.analyzeColoredWaveform(url: song(), targetColumns: 2_000).columns
        let stored = try JSONEncoder().encode(WaveformAnalyzer.ColoredWaveformData(columns: columns))
        XCTAssertLessThan(stored.count, 21_000)
        let back = try JSONDecoder().decode(WaveformAnalyzer.ColoredWaveformData.self, from: stored).columns
        XCTAssertEqual(back.count, columns.count)
        for (a, b) in zip(columns, back) { XCTAssertEqual(a.low, b.low, accuracy: 0.003); XCTAssertEqual(a.red, b.red, accuracy: 0.003) }
    }

    func testColoursFromBeforeTheBandsAreMeasuredAgainWithoutLosingTheRest() throws {
        for old in [#"{"columns":[{"height":0.5,"red":1,"green":0.2,"blue":0.1}]}"#, #"{"bands":"AAAA"}"#, "{}"] {
            XCTAssertTrue(try JSONDecoder().decode(WaveformAnalyzer.ColoredWaveformData.self, from: Data(old.utf8)).columns.isEmpty)
        }
    }
}
