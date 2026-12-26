import Accelerate
import AVFoundation
import SwiftUI

/// How good a file is for a big sound system: what it says about itself, and where its sound really stops.
nonisolated struct DJFileQuality: Codable, Equatable, Sendable {
    /// "MP3", "AAC", "FLAC"…
    var format: String
    /// nil for formats that lose nothing.
    var kbps: Int?
    /// Where the sound ends as if cut with a knife, in kHz. A low bitrate leaves that mark, and converting the file to a
    /// higher one afterwards does not remove it. nil when the sound fades out naturally or goes high enough.
    var cut: Double?
    /// The file as it was when read, so a better copy under the same name is read again.
    var bytes: Int
    var modified: Double

    static let least = 160

    var isLow: Bool { cut != nil || (kbps ?? .max) < Self.least }
    var label: String { kbps.map { "\($0)kbps" } ?? format }

    var warning: String? {
        guard isLow else { return nil }
        let says = kbps.map { "\($0) kbps \(format)" } ?? format
        let advice = "\n" + String(localized: "Look for a better copy before playing it loud.")
        guard let cut, (kbps ?? .max) >= Self.least else { return String(localized: "Low quality file: \(says).") + advice }
        return String(localized: "Low quality file: the sound stops at \(String(format: "%g", cut)) kHz, as in a 128 kbps MP3, although the file says \(says).") + advice
    }

    // MARK: Reading

    static func stamp(_ url: URL) -> (bytes: Int, modified: Double)? {
        guard let values = try? URL(fileURLWithPath: url.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let bytes = values.fileSize else { return nil }
        return (bytes, values.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)
    }

    static func read(_ url: URL) async -> DJFileQuality? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let stamp = stamp(url), let track = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio).first,
              let described = try? await track.load(.formatDescriptions).first else { return nil }
        var rate = Double((try? await track.load(.estimatedDataRate)) ?? 0)
        // Some files do not say: their size over their length is close enough.
        if rate <= 0, let seconds = try? await track.load(.timeRange).duration.seconds, seconds > 1 { rate = Double(stamp.bytes) * 8 / seconds }
        let (name, loses) = format(CMFormatDescriptionGetMediaSubType(described), url)
        return DJFileQuality(format: name, kbps: loses && rate > 0 ? min(Int((rate / 1000).rounded()), name == "MP3" ? 320 : .max) : nil,
                             cut: spectrum(url).flatMap(cut), bytes: stamp.bytes, modified: stamp.modified)
    }

    private static func format(_ type: FourCharCode, _ url: URL) -> (String, loses: Bool) {
        switch type {
        case kAudioFormatMPEGLayer3: return ("MP3", true)
        case kAudioFormatFLAC: return ("FLAC", false)
        case kAudioFormatAppleLossless: return ("ALAC", false)
        case kAudioFormatLinearPCM: return (url.pathExtension.lowercased().hasPrefix("aif") ? "AIFF" : "WAV", false)
        case kAudioFormatOpus: return ("Opus", true)
        default: return ("AAC", true)
        }
    }

    /// Loudness from 14 to 21.5 kHz in steps of 500 Hz, in dB against the middle of the music (2 to 8 kHz).
    static let bands = stride(from: 14_000.0, through: 21_500, by: 500).map { $0 }

    /// Sixty short looks spread over the track: a cut is there all the time, so they are enough.
    static func spectrum(_ url: URL) -> [Double]? {
        let size = 4096, looks = 60
        guard let file = try? AVAudioFile(forReading: url), file.length > Int64(size * 4) else { return nil }
        let rate = file.processingFormat.sampleRate
        // A lower sample rate has no room for the bands compared here.
        guard rate >= 40_000, let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(size)),
              let setup = vDSP_create_fftsetup(12, FFTRadix(FFT_RADIX2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: size), seen: [[Double]] = []
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        for look in 0..<looks {
            file.framePosition = (file.length - Int64(size)) * Int64(look * 2 + 1) / Int64(looks * 2)
            guard (try? file.read(into: buffer, frameCount: AVAudioFrameCount(size))) != nil, buffer.frameLength == size,
                  let channels = buffer.floatChannelData else { continue }
            var mono = [Float](repeating: 0, count: size)
            for channel in 0..<Int(buffer.format.channelCount) { vDSP_vadd(mono, 1, channels[channel], buffer.stride, &mono, 1, vDSP_Length(size)) }
            vDSP_vmul(mono, 1, window, 1, &mono, 1, vDSP_Length(size))
            var real = [Float](repeating: 0, count: size / 2), imaginary = real, power = real
            real.withUnsafeMutableBufferPointer { real in
                imaginary.withUnsafeMutableBufferPointer { imaginary in
                    var split = DSPSplitComplex(realp: real.baseAddress!, imagp: imaginary.baseAddress!)
                    mono.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &split, 1, vDSP_Length(size / 2)) }
                    vDSP_fft_zrip(setup, &split, 1, 12, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(size / 2))
                }
            }
            func level(_ low: Double, _ high: Double) -> Double {
                let bins = Int(low * Double(size) / rate)..<min(size / 2, Int(high * Double(size) / rate))
                return 10 * log10(bins.reduce(0) { $0 + Double(power[$1]) } / Double(max(1, bins.count)) + 1e-9)
            }
            let middle = level(2_000, 8_000)
            // Silence says nothing about the file.
            if middle > -20 { seen.append(bands.map { level($0 - 250, $0 + 250) - middle }) }
        }
        guard seen.count >= 10 else { return nil }
        // Three quarters up: hi-hats that come and go still count, a click here and there does not hide the cut.
        return bands.indices.map { band in seen.map { $0[band] }.sorted()[seen.count * 3 / 4] }
    }

    /// A fall of 25 dB or more within 1 kHz, starting by 17 kHz, with next to nothing left above. Better MP3s are cut
    /// too, but from 18.5 kHz up; old and soft recordings fade over several kHz.
    static func cut(_ levels: [Double]) -> Double? {
        guard levels.count == bands.count,
              zip(bands, zip(levels, levels.dropFirst(2))).contains(where: { $0 <= 17_000 && $1.0 - $1.1 >= 25 }),
              zip(bands, levels).allSatisfy({ $0 < 18_500 || $1 < -50 }) else { return nil }
        return zip(bands, levels).filter { $1 > -45 }.last.map { $0.0 / 1000 }
    }
}

/// The sign beside a track whose file would sound poor on a big system. The reason is in the tooltip.
struct DJQualityMark: View {
    let url: URL
    @Environment(\.fileQualities) private var files
    @Environment(\.fileLoudness) private var loudness

    var body: some View {
        if let warning = files[url]?.warning ?? loudness[url]?.warning {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(.orange)
                .frame(width: 14, height: 16).contentShape(Rectangle())
                .help(warning).accessibilityLabel(warning)
        }
    }
}

private struct DJFileQualityKey: EnvironmentKey { static let defaultValue: [URL: DJFileQuality] = [:] }

extension EnvironmentValues {
    var fileQualities: [URL: DJFileQuality] {
        get { self[DJFileQualityKey.self] }
        set { self[DJFileQualityKey.self] = newValue }
    }
}

private struct DJFileLoudnessKey: EnvironmentKey { static let defaultValue: [URL: DJLoudness] = [:] }
private struct DJMeasureLoudnessKey: EnvironmentKey { static let defaultValue: (URL) async -> Void = { _ in } }

extension EnvironmentValues {
    /// Measures one track that nobody asked about yet; the answer arrives in `fileLoudness`.
    var measureLoudness: (URL) async -> Void {
        get { self[DJMeasureLoudnessKey.self] }
        set { self[DJMeasureLoudnessKey.self] = newValue }
    }
    var fileLoudness: [URL: DJLoudness] {
        get { self[DJFileLoudnessKey.self] }
        set { self[DJFileLoudnessKey.self] = newValue }
    }
}
