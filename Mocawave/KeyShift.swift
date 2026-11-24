import SwiftUI

/// Semitone transposition in the Camelot drawer's header: − / value / + / reset. Tempo doesn't change.
/// Keys while the drawer is open: − and = (+) shift a semitone, 0 resets.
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
            if semitones != 0 {
                StepButton(symbol: "arrow.counterclockwise", help: "Back to the original key (0)", enabled: true) {
                    onChange(0)
                }
                .transition(.opacity)
            }
        }
        .padding(.leading, 10)
        .animation(MocaMotion.state, value: semitones == 0)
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
