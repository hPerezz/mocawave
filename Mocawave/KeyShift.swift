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
                Button("Reset") { viewModel.resetKey() }
                    .disabled(!viewModel.keyAdjusted)
            }
            if let key = original.primary, !original.isUncertain {
                Text("Original · " + key.musicalName).foregroundColor(.secondary)
            } else {
                Text("Choose the current key to set a reference.").foregroundColor(.secondary)
            }
            Picker("Mode", selection: Binding(get: { viewModel.selectedMajor },
                                              set: { viewModel.selectMode(major: $0) })) {
                Text("Minor").tag(false)
                Text("Major").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                ForEach(CamelotKey.pitchClasses.indices, id: \.self) { index in
                    let selected = viewModel.selectedKey?.pitchIndex == index
                    Button { viewModel.selectTonic(index) } label: {
                        Text(CamelotKey.pitchClasses[index])
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 28)
                            .foregroundColor(selected ? .black : .white)
                            .background(RoundedRectangle(cornerRadius: 6).fill(selected ? Color.white : MocaTheme.chrome))
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text("Mode changes the key label only. Notes transpose playback.")
                .font(.caption).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
            TransposeControl(semitones: viewModel.pitchSemitones) { viewModel.setPitch($0) }
        }
        .controlSize(.small)
        .padding(MocaSpace.l)
        .frame(width: 282)
        .background(MocaTheme.transportGradient.ignoresSafeArea())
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
        .background(MocaTheme.transportGradient.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { draft = tempo }
        .onChange(of: tempo) { draft = $0 }
    }
}
