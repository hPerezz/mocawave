import SwiftUI

struct AlbumDNAIndex: Decodable {
    let tracks: [Track]

    struct Track: Decodable, Identifiable {
        let id, title: String
        let source: String?
        let bpm, duration, bass_ms: Double
        let near_kick_pct: Double?
        let vocal_pct: Double
        let passages: [Passage]
    }

    struct Passage: Decodable {
        let label: String
        let start, end: Double
        let detail: String
    }
}

/// A local, read-only comparison. Only a loop button requests a transport change.
struct AlbumDNAView: View {
    private typealias Track = AlbumDNAIndex.Track
    private let index: AlbumDNAIndex
    private let player: AudioPlayerViewModel?
    private let onSelect: (String, Double, Double) -> Void
    @AppStorage("dna.surrender.left") private var leftID = "01"
    @AppStorage("dna.surrender.right") private var rightID = "07"
    @Environment(\.dismiss) private var dismiss

    init(index: AlbumDNAIndex, player: AudioPlayerViewModel? = nil, onSelect: @escaping (String, Double, Double) -> Void) {
        self.index = index
        self.player = player
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "waveform").foregroundColor(MocaTheme.Stem.bass)
                Text("Album DNA").font(.headline)
                Text("·  Surrender   /   \(index.tracks.count) tracks").foregroundColor(.secondary)
                Spacer()
                if let player { AlbumLoopControl(player: player) }
                Text("Estimated from stems").font(.caption).foregroundColor(MocaTheme.secondaryText)
                Button { dismiss() } label: {
                    Image(systemName: "xmark").frame(width: 22, height: 22)
                }
                .buttonStyle(.plain).accessibilityLabel("Close comparison")
            }
            if index.tracks.isEmpty {
                Text("No tracks available for comparison.").frame(maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 14) {
                    column("A", selection: $leftID, other: $rightID)
                    if index.tracks.count > 1 {
                        Divider()
                        column("B", selection: $rightID, other: $leftID)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 650, height: 420)
        .background(MocaTheme.transportGradient.opacity(0.65))
        .background(.regularMaterial)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func column(_ letter: String, selection: Binding<String>, other: Binding<String>) -> some View {
        if let track = index.tracks.first(where: { $0.id == selection.wrappedValue })
            ?? index.tracks.first(where: { $0.id != other.wrappedValue }) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(letter).font(.caption.bold())
                        .frame(width: 20, height: 20).background(MocaTheme.segmentSelected, in: Circle())
                    Menu {
                        ForEach(index.tracks) { option in
                            Button {
                                if option.id == other.wrappedValue { other.wrappedValue = track.id }
                                selection.wrappedValue = option.id
                            } label: {
                                if option.id == track.id {
                                    Label(option.title, systemImage: "checkmark")
                                } else {
                                    Text(option.title)
                                }
                            }
                        }
                    } label: {
                        Text(track.title).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .menuStyle(.borderlessButton)
                    .accessibilityLabel("Track \(letter), \(track.title)")
                    .help(track.title)
                }
                VStack(spacing: 8) {
                    metric("Tempo", track.bpm, " BPM", .white, index.tracks.map(\.bpm).max() ?? 1)
                    metric("Bass length", track.bass_ms, " ms", MocaTheme.Stem.bass,
                           index.tracks.map(\.bass_ms).max() ?? 1)
                        .help("Median duration of a bass note")
                    metric("Bass on kick", track.near_kick_pct, "%", MocaTheme.Stem.drums, 100)
                        .help("Bass attacks within 40 ms of a kick. A dash means insufficient evidence.")
                    metric("Vocal pitch", track.vocal_pct, "%", MocaTheme.Stem.vocals, 100)
                        .help("Share of the track with a detected vocal pitch")
                }
                .padding(11)
                .background(MocaTheme.panelBackground, in: RoundedRectangle(cornerRadius: 9))
                Text("PASSAGES").font(.caption2.bold()).tracking(1.1).foregroundColor(.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if track.passages.isEmpty {
                            Text("No passages identified.").foregroundColor(.secondary)
                        }
                        ForEach(track.passages.indices, id: \.self) { i in
                            if i > 0 { Divider() }
                            passage(track.passages[i], in: track)
                        }
                    }
                    .padding(.trailing, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(track.id)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func metric(_ name: String, _ value: Double?, _ unit: String, _ tint: Color, _ ceiling: Double) -> some View {
        let fraction = min(1, max(0, (value ?? 0) / max(1, ceiling)))
        let reading = value.map { $0.formatted(.number.precision(.fractionLength(0...1))) + unit } ?? "—"
        return HStack(spacing: 8) {
            Text(name).frame(width: 84, alignment: .leading)
            GeometryReader { proxy in
                Capsule().fill(MocaTheme.segmentSelected)
                    .overlay(alignment: .leading) {
                        Capsule().fill(tint).frame(width: proxy.size.width * fraction)
                    }
            }
            .frame(height: 4)
            Text(reading).monospacedDigit().frame(width: 78, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .medium))
        .accessibilityElement(children: .combine)
        .accessibilityValue(value == nil ? "Insufficient evidence" : reading)
    }

    private func passage(_ item: AlbumDNAIndex.Passage, in track: Track) -> some View {
        let valid = item.start >= 0 && item.start < item.end && item.end <= track.duration
            && item.end < Double(Int.max / 10)
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(item.label).fontWeight(.semibold).lineLimit(1).help(item.label)
                Spacer(minLength: 4)
                Button {
                    onSelect(track.id, item.start, item.end)
                } label: {
                    Label("Loop", systemImage: "repeat")
                }
                .controlSize(.small)
                .disabled(!valid)
                .accessibilityLabel("Loop \(item.label) in \(track.title)")
            }
            Text(valid ? stamp(item.start) + " – " + stamp(item.end) : "Unavailable range")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(MocaTheme.secondaryText)
            Text(item.detail).font(.system(size: 12)).foregroundColor(MocaTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func stamp(_ seconds: Double) -> String {
        let tenths = Int((seconds * 10).rounded())
        return String(format: "%02ld:%02ld.%ld", tenths / 600, tenths / 10 % 60, tenths % 10)
    }
}

private struct AlbumLoopControl: View {
    @ObservedObject var player: AudioPlayerViewModel

    var body: some View {
        if player.studioLoop != nil {
            Button {
                player.setStudioLoop(nil)
            } label: {
                Label("Stop loop", systemImage: "repeat")
            }
            .controlSize(.small)
            .help("Turn off loop and continue from the current position")
        }
    }
}
