import SwiftUI

/// Semitone transposition in the Key popover: − / value / + / reset. Tempo doesn't change.
/// Keys while the popover is open: − and = (+) shift a semitone, 0 resets.
struct TransposeControl: View {
    let semitones: Int
    let onChange: (Int) -> Void

    static func label(_ semitones: Int) -> String {
        semitones == 0 ? "0 st" : (semitones > 0 ? "+\(semitones) st" : "−\(-semitones) st")
    }

    var body: some View {
        HStack(spacing: 4) {
            Text("PITCH")
                .font(.system(size: 8, weight: .semibold, design: .monospaced))
                .foregroundColor(.secondary)
                .padding(.trailing, 2)
            StepButton(symbol: "minus", help: "Down a semitone (−)",
                       enabled: semitones > AudioPlayerViewModel.pitchRange.lowerBound) { onChange(semitones - 1) }
            Text(Self.label(semitones))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundColor(semitones == 0 ? .white.opacity(0.7) : .accentColor)
                .frame(minWidth: 40)
                .accessibilityLabel(semitones == 0 ? "Original key" : "Transposed \(Self.label(semitones))")
            StepButton(symbol: "plus", help: "Up a semitone (=)",
                       enabled: semitones < AudioPlayerViewModel.pitchRange.upperBound) { onChange(semitones + 1) }
        }
    }

    private struct StepButton: View {
        let symbol: String
        let help: String
        let enabled: Bool
        let action: () -> Void
        @State private var hovered = false

        var body: some View {
            Button(action: action) {
                Image(systemName: symbol)
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(.white.opacity(enabled ? (hovered ? 0.95 : 0.7) : 0.25))
                    .frame(width: 18, height: 18)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color.white.opacity(hovered && enabled ? 0.12 : 0.06)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!enabled)
            .onHover { hovered = $0 }
            .help(help)
            .accessibilityLabel(help)
        }
    }
}

struct KeyPopover: View {
    @ObservedObject var viewModel: AudioPlayerViewModel

    var body: some View {
        let original = TrackCamelot(viewModel.keyAnalysisResult)
        VStack(alignment: .leading, spacing: MocaSpace.m) {
            HStack {
                Text("Key").font(.headline)
                Spacer()
                Button("Reset") { viewModel.setPitch(0) }
                    .disabled(viewModel.pitchSemitones == 0)
            }
            if let key = original.primary, !original.isUncertain {
                Text("Original · " + key.musicalName).foregroundColor(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                    ForEach(0..<12, id: \.self) { index in
                        let target = CamelotKey(CamelotKey.camelotByPitchClass[index][key.isMajor ? 1 : 0])
                        if let target {
                            let selected = target == viewModel.trackCamelot.primary
                            Button {
                                let candidates = AudioPlayerViewModel.pitchRange.filter { key.transposed(semitones: $0) == target }
                                if let nearest = candidates.min(by: {
                                    abs($0 - viewModel.pitchSemitones) < abs($1 - viewModel.pitchSemitones)
                                }) {
                                    viewModel.setPitch(nearest)
                                }
                            } label: {
                                Text(target.shortName)
                                    .font(.system(size: 11, weight: .semibold))
                                    .frame(maxWidth: .infinity, minHeight: 28)
                                    .foregroundColor(selected ? .black : .white)
                                    .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.white : MocaTheme.chrome))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(target.musicalName)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
            } else {
                Text("Key unavailable · adjust by semitones").foregroundColor(.secondary)
            }
            TransposeControl(semitones: viewModel.pitchSemitones) { viewModel.setPitch($0) }
        }
        .controlSize(.small)
        .padding(MocaSpace.l)
        .frame(width: 282)
        .preferredColorScheme(.dark)
    }
}

struct TempoPopover: View {
    @ObservedObject var viewModel: AudioPlayerViewModel
    @State private var draft = ""

    static func number(_ value: Float) -> String {
        String(format: "%.1f", value).replacingOccurrences(of: #"\.0$"#, with: "", options: .regularExpression)
    }

    private var original: Float? {
        guard let bpm = viewModel.displayBPM, bpm > 0 else { return nil }
        return Float(bpm)
    }

    private var tempo: String {
        original.map { Self.number($0 * viewModel.playbackRate) } ?? ""
    }

    private func apply(_ bpm: Float, original: Float) {
        guard bpm.isFinite, bpm > 0 else { draft = tempo; return }
        viewModel.setPlaybackRate(bpm / original)
        draft = tempo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: MocaSpace.m) {
            HStack {
                Text("Playback tempo").font(.headline)
                Spacer()
                Button("Reset") { viewModel.setPlaybackRate(1); draft = tempo }
                    .disabled(viewModel.playbackRate == 1 && draft == tempo)
            }
            if let original {
                HStack {
                    Button { apply(original * viewModel.playbackRate - 1, original: original) } label: {
                        Image(systemName: "minus")
                    }
                    .disabled(viewModel.playbackRate <= 0.5)
                    .accessibilityLabel("Decrease by one BPM")
                    TextField("BPM", text: $draft)
                        .multilineTextAlignment(.center)
                        .font(.system(.body, design: .monospaced))
                        .onSubmit {
                            if let value = Float(draft.replacingOccurrences(of: ",", with: ".")) {
                                apply(value, original: original)
                            } else { draft = tempo }
                        }
                        .help("Enter a target BPM and press Return")
                    Button { apply(original * viewModel.playbackRate + 1, original: original) } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(viewModel.playbackRate >= 2)
                    .accessibilityLabel("Increase by one BPM")
                    Text("BPM").foregroundColor(.secondary)
                }
                Text("Original · \(Self.number(original)) BPM").foregroundColor(.secondary)
            }
            HStack {
                Slider(value: Binding(get: { viewModel.playbackRate }, set: { viewModel.setPlaybackRate($0) }),
                       in: 0.5...2, step: 0.01)
                    .accessibilityLabel("Playback speed")
                Text(String(format: "%.2f×", viewModel.playbackRate)).monospacedDigit()
            }
            Text("Preserves key and the original beat grid.").font(.caption).foregroundColor(.secondary)
        }
        .controlSize(.small)
        .padding(MocaSpace.l)
        .frame(width: 254)
        .preferredColorScheme(.dark)
        .onAppear { draft = tempo }
        .onChange(of: tempo) { draft = $0 }
    }
}
