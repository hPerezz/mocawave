import SwiftUI

/// Five blocks and the number, so colour is never the only signal.
struct DJLevelRow: View {
    let level: DJLevel

    var body: some View {
        HStack(spacing: 10) {
            Text(LocalizedStringKey(level.name)).font(.system(size: 12, weight: .medium)).frame(width: 52, alignment: .leading)
            HStack(spacing: 3) {
                ForEach(1...5, id: \.self) { step in
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(step <= level.value ? Color.accentColor : Color.primary.opacity(0.12))
                        .frame(height: 8)
                }
            }
            Text("\(level.value)").font(.system(size: 12, weight: .semibold)).monospacedDigit().frame(width: 10, alignment: .trailing)
        }
        .frame(height: 18)
        .contentShape(Rectangle())
        .tip(LocalizedStringKey(level.about))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(level.name)
        .accessibilityValue("\(level.value) of 5")
    }
}

/// Everything known about how a track sounds, said once: words from whoever listened, levels from what was measured.
/// Tempo, key and energy are already on screen beside it.
struct DJTrackNotes: View {
    /// nil when the labels engine is not there.
    let info: TrackInfo?
    let heard: DJHeard?
    let sound: DJSound?
    /// Kick and bass against the whole track, in dB.
    var low: Double? = nil
    /// When it came out, as far as the file or the labels engine tells.
    var year: String? = nil

    private var levels: [DJLevel] { DJSound.levels(sound, low: low) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let heard {
                Text(heard.about).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                // Two columns: one tag never breaks in the middle.
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible())], spacing: 6) {
                    ForEach(heard.traits, id: \.self) { trait in
                        Text(trait).font(.system(size: 11, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                            .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.1)))
                    }
                }
            }
            if !levels.isEmpty { VStack(spacing: 2) { ForEach(levels) { DJLevelRow(level: $0) } } }
            VStack(alignment: .leading, spacing: 4) {
                if !line.isEmpty {
                    Text(line).font(.system(size: 12)).foregroundColor(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if !source.isEmpty { Text(source).font(.system(size: 11)).foregroundColor(.secondary).tip(opinions) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var audio: TrackInfo.Source? { info?.localSources.first { $0.kind == "audio" } }

    /// The year opens the line.
    var line: String { ([year ?? DJReleaseFacts.year(info?.labels.year?.value.description)].compactMap { $0 } + words).joined(separator: " · ") }

    /// Genre and mood in one line. What the levels already show is left out.
    var words: [String] {
        guard let heard else {
            var seen = Set<String>()
            return ([info?.labels.genre?.value.description, info?.labels.style?.value, audio?.style].compactMap { $0 }).filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        }
        let shown: Set<String> = sound == nil ? [] : ["Groovy", "Vocal", "Instrumental"]
        return heard.tags.all.filter { !shown.contains($0) }
    }

    private var source: String {
        [heard?.ear ?? (audio == nil ? nil : String(localized: "Measured on this Mac")), audio?.lufs.map { String(format: "%.1f LUFS", $0) }].compactMap { $0 }.joined(separator: " · ")
    }

    /// Who said which genre, for when they disagree.
    private var opinions: String {
        (info?.localSources ?? []).compactMap { source in
            let styles = source.styles?.prefix(3).map { "\($0.label) \(Int(($0.p * 100).rounded()))%" }.joined(separator: ", ")
            guard let said = styles.flatMap({ $0.isEmpty ? nil : $0 }) ?? source.genre, !said.isEmpty else { return nil }
            return "\(source.name): \(said)"
        }.joined(separator: "\n")
    }
}

private struct DJSoundKey: EnvironmentKey { static let defaultValue: [URL: DJSound] = [:] }

extension EnvironmentValues {
    /// Measurements by track, for the parts of the window that know nothing about the library.
    var measuredTracks: [URL: DJSound] {
        get { self[DJSoundKey.self] }
        set { self[DJSoundKey.self] = newValue }
    }
}
