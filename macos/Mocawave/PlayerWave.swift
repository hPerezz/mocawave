import SwiftUI

/// How the player draws the sound, in the ways DJ players do.
nonisolated enum WaveLook: String, CaseIterable, Sendable {
    /// Lows, mids and highs apart, one inside the other.
    case bands
    /// One bar whose colour says which of them leads.
    case rgb
    /// Only the loudness.
    case plain
    static let key = "WaveLook"

    @MainActor var name: Text {
        switch self {
        case .bands: return Text("3 bands")
        case .rgb: return Text(verbatim: "RGB")
        case .plain: return Text("One color")
        }
    }
}

/// The track in the player: its sound, and under it a strip with the sections.
struct PlayerWave: View {
    @ObservedObject var vm: AudioPlayerViewModel
    @ObservedObject private var mixer = DJAutoMixer.shared
    @AppStorage(WaveLook.key) private var look = WaveLook.bands

    static let strip: CGFloat = 15

    static func sections(_ vm: AudioPlayerViewModel) -> [WaveformSection] {
        guard vm.duration > 0 else { return [] }
        return vm.cues.filter { $0.kind != .cue }.sorted { $0.time < $1.time }
            .map { WaveformSection(start: $0.time / vm.duration, color: $0.kind.color, label: $0.kind.letter, name: $0.kind.title) }
    }

    @Environment(\.waveInList) private var waveInList

    var body: some View {
        let sections = Self.sections(vm)
        let tail = mixer.tail.flatMap { $0.on == vm.loadedURL?.standardizedFileURL ? $0 : nil }, shared = tail?.stretch(of: vm.duration)
        VStack(spacing: 3) {
            // The wave of the list is there at once, in colour, until the finer one is ready.
            PlayerWaveBody(vm: vm, look: look, early: vm.loadedURL.flatMap { waveInList($0.standardizedFileURL) })
                .id(vm.loadedURL)
                .environment(\.waveUnderMix, shared)
                .overlay {
                    if let tail, let shared {
                        Ticking(vm) { DJMixTailWave(tail: tail, stretch: shared, progress: vm.progress, look: look) }.transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: tail)
            // Its place is kept from the start, so finding the sections moves nothing.
            ZStack {
                if sections.isEmpty { Rectangle().fill(Color.ink.opacity(0.05)).transition(.opacity).accessibilityHidden(true) }
                else { Ticking(vm) { SectionStrip(sections: sections, at: vm.progress) { vm.seekToFraction($0) }.equatable() }.transition(.opacity) }
            }
            .frame(height: Self.strip)
            .animation(.easeOut(duration: 0.18), value: sections.isEmpty)
        }
        .onAppear { vm.prepareColoredWaveform() }
        .onChange(of: look) { _ in vm.prepareColoredWaveform() }
    }
}

/// One track's sound. It rises from the middle line when the track opens, and only gets finer after that.
private struct PlayerWaveBody: View {
    @ObservedObject var vm: AudioPlayerViewModel
    let look: WaveLook
    let early: DJWaveformBars?
    @State private var risen = false

    var body: some View {
        let columns = vm.coloredWaveformData?.columns ?? []
        let fine = !columns.isEmpty && !vm.waveformSamples.isEmpty
        ZStack {
            if look == .plain {
                plainWave
            } else if fine {
                Ticking(vm) { [samples = vm.waveformSamples] in ColoredWaveformView(samples: samples, columns: columns, look: look, progress: vm.progress, onSeek: vm.seekToFraction) }
                    .transition(.opacity)
            } else if let early, early.hasBands {
                Ticking(vm) { [columns = early.columns] in ColoredWaveformView(samples: early.levels, columns: columns, look: look, progress: vm.progress, onSeek: vm.seekToFraction) }
                    .transition(.opacity)
            } else {
                // Nobody has read this one yet: quiet, so the colours come in instead of replacing white.
                plainWave.opacity(0.3).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: fine)
        .scaleEffect(x: 1, y: risen || MocaMotion.reduceMotion ? 1 : 0.2)
        .opacity(risen ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: MocaMotion.reduceMotion ? 0.1 : 0.18)) { risen = true } }
    }

    private var plainWave: some View {
        Ticking(vm) { [samples = plain] in WaveformView(samples: samples, progress: vm.progress, onSeek: vm.seekToFraction) }
    }

    private var plain: [Float] {
        if !vm.waveformSamples.isEmpty { return vm.waveformSamples }
        return early?.levels ?? vm.waveformPreviewSamples
    }
}

extension DJWaveformBars {
    /// As the player draws them.
    var columns: [WaveformAnalyzer.ColoredWaveformData.Column] {
        guard let low, let mid, let high else { return [] }
        return levels.indices.map { index in
            let parts = [low, mid, high].map { Float($0[index]) / 255 }
            return .init(height: levels[index], red: parts[0], green: parts[1] * 0.7, blue: parts[2], low: parts[0], mid: parts[1], high: parts[2])
        }
    }
}

private struct WaveUnderMixKey: EnvironmentKey { static let defaultValue: ClosedRange<Double>? = nil }
extension EnvironmentValues {
    /// The part of the wave where the track before is still heard, as fractions of the track. It is drawn fainter.
    var waveUnderMix: ClosedRange<Double>? {
        get { self[WaveUnderMixKey.self] }
        set { self[WaveUnderMixKey.self] = newValue }
    }
}

private struct WaveInListKey: EnvironmentKey { static let defaultValue: (URL) -> DJWaveformBars? = { _ in nil } }
extension EnvironmentValues {
    /// The small wave the lists already have of a file.
    var waveInList: (URL) -> DJWaveformBars? {
        get { self[WaveInListKey.self] }
        set { self[WaveInListKey.self] = newValue }
    }
}

/// How a name with a colour is shown: a tint, and a line of the full colour where it starts.
struct MocaTint: View {
    let color: Color
    var strong = false
    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(color.opacity(strong ? 0.54 : 0.22))
            Rectangle().fill(color).frame(width: 2)
        }
    }
}

/// The sections of the track, by colour and name, as quiet as over the stems: a tint with a line where each one starts,
/// stronger on the one that plays. A click goes to the start of one.
struct SectionStrip: View, Equatable {
    let sections: [WaveformSection]
    /// The one being heard.
    let current: Int?
    let go: (Double) -> Void

    init(sections: [WaveformSection], at progress: Double, go: @escaping (Double) -> Void) {
        self.sections = sections
        current = progress < 1 ? sections.lastIndex { $0.start <= progress } : nil
        self.go = go
    }

    /// While the music stays in the same section there is nothing to draw again.
    nonisolated static func == (one: Self, other: Self) -> Bool { one.current == other.current && one.sections == other.sections }

    var body: some View {
        GeometryReader { box in
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                let end = index + 1 < sections.count ? sections[index + 1].start : 1
                let width = max(1, box.size.width * CGFloat(end - section.start) - 1.5)
                let current = index == self.current
                Button { go(section.start) } label: {
                    ZStack(alignment: .leading) {
                        MocaTint(color: section.color, strong: current)
                        if width > 14, let name = section.name, let letter = section.label {
                            Text(verbatim: width > 38 ? name : letter)
                                .font(.system(size: 10, weight: .medium)).foregroundColor(.ink.opacity(current ? 1 : 0.93))
                                .lineLimit(1).fixedSize().padding(.leading, width > 38 ? 7 : 5)
                        }
                    }
                    .frame(width: width, height: box.size.height).clipped().contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(section.name ?? "").accessibilityLabel(section.name ?? "")
                .offset(x: box.size.width * CGFloat(section.start))
            }
        }
    }
}
