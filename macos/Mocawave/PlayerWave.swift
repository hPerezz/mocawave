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
    @AppStorage(WaveLook.key) private var look = WaveLook.bands

    static let strip: CGFloat = 15

    static func sections(_ vm: AudioPlayerViewModel) -> [WaveformSection] {
        guard vm.duration > 0 else { return [] }
        return vm.cues.filter { $0.kind != .cue }.sorted { $0.time < $1.time }
            .map { WaveformSection(start: $0.time / vm.duration, color: $0.kind.color, label: $0.kind.letter, name: $0.kind.title) }
    }

    var body: some View {
        let sections = Self.sections(vm)
        VStack(spacing: 3) {
            if look != .plain, let columns = vm.coloredWaveformData?.columns, !columns.isEmpty, !vm.waveformSamples.isEmpty {
                ColoredWaveformView(samples: vm.waveformSamples, columns: columns, look: look, progress: vm.progress, onSeek: vm.seekToFraction)
            } else {
                WaveformView(samples: vm.waveformSamples.isEmpty ? vm.waveformPreviewSamples : vm.waveformSamples,
                             progress: vm.progress, onSeek: vm.seekToFraction)
            }
            if !sections.isEmpty {
                SectionStrip(sections: sections, progress: vm.progress) { vm.seekToFraction($0) }.frame(height: Self.strip)
            }
        }
        .onAppear { vm.prepareColoredWaveform() }
        .onChange(of: look) { _ in vm.prepareColoredWaveform() }
    }
}

/// The sections of the track, by colour and name, as quiet as over the stems: a tint with a line where each one starts,
/// stronger on the one that plays. A click goes to the start of one.
struct SectionStrip: View {
    let sections: [WaveformSection]
    let progress: Double
    let go: (Double) -> Void

    var body: some View {
        GeometryReader { box in
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                let end = index + 1 < sections.count ? sections[index + 1].start : 1
                let width = max(1, box.size.width * CGFloat(end - section.start) - 1.5)
                let current = progress >= section.start && progress < end
                Button { go(section.start) } label: {
                    ZStack(alignment: .leading) {
                        Rectangle().fill(section.color.opacity(current ? 0.54 : 0.22))
                        Rectangle().fill(section.color).frame(width: 2)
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
