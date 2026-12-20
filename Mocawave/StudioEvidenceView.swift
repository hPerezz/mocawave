#if MOCA_LIVE_DEV
import AppKit
import SwiftUI

struct StudioEvidenceView: View {
    let set: MidiSet
    let source: URL
    let onSelect: (Double) -> Void

    private struct Context: Equatable {
        let set: MidiSet
        let source: URL
    }

    private enum Result {
        case ready(StudioEvidence)
        case failed
    }

    @State private var result: Result?
    @State private var loadedContext: Context?

    var body: some View {
        let context = Context(set: set, source: source)
        Group {
            if loadedContext == context, let result {
                switch result {
                case .ready(let evidence):
                    StudioEvidenceContent(evidence: evidence, onSelect: onSelect, onReveal: reveal)
                case .failed:
                    VStack(alignment: .leading, spacing: 0) {
                        status("Evidence unavailable", message: "The guide could not be verified or read. Check the exported DNA and regenerate the guide if needed.", icon: "exclamationmark.circle")
                        Button(action: reveal) { Label("Show dna.json in Finder", systemImage: "folder") }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding([.horizontal, .bottom], 16)
                    }
                }
            } else {
                status("Loading evidence…", message: "", icon: "waveform")
            }
        }
        .task(id: context) {
            do {
                let evidence = try await StudioEvidence.load(set: context.set, source: context.source)
                try Task.checkCancellation()
                result = .ready(evidence)
                loadedContext = context
            } catch {
                guard !Task.isCancelled else { return }
                result = .failed
                loadedContext = context
            }
        }
    }

    private func reveal() {
        NSWorkspace.shared.activateFileViewerSelecting([set.directory.appendingPathComponent("dna.json")])
    }

    private func status(_ title: String, message: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            if !message.isEmpty {
                Text(message).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 320, alignment: .leading)
        .padding(16)
    }
}

struct StudioEvidenceContent: View {
    let evidence: StudioEvidence
    let onSelect: (Double) -> Void
    let onReveal: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Label("Studio evidence", systemImage: "waveform.path").font(.headline)
                Spacer()
                Text("\(evidence.bpm.formatted(.number.precision(.fractionLength(0...1)))) BPM · \(timestamp(evidence.duration))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            if evidence.rows.isEmpty {
                Text("No evidence available for this track.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(evidence.rows, id: \.id) { row in
                        HStack(alignment: .center, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(color(row.id))
                                .frame(width: 3, height: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title).font(.subheadline.weight(.semibold)).foregroundStyle(color(row.id))
                                Text(row.detail).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 8)
                            Button { onSelect(row.seconds) } label: {
                                Label(timestamp(row.seconds, milliseconds: true), systemImage: "location.magnifyingglass")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .padding(.horizontal, 8).padding(.vertical, 5)
                                    .background(Color.white.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("Select 4 bars")
                            .accessibilityLabel("Select \(row.title) at \(timestamp(row.seconds, milliseconds: true))")
                        }
                        .padding(10)
                        if row.id != evidence.rows.last?.id { Divider().padding(.horizontal, 10) }
                    }
                }
                .background(.black.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(MocaTheme.panelStroke) }
            }
            if !evidence.uncertainty.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Uncertainty", systemImage: "exclamationmark.triangle")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    ForEach(Array(evidence.uncertainty.enumerated()), id: \.offset) { _, note in
                        Text(note).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            Divider()
            Button(action: onReveal) { Label("Show dna.json in Finder", systemImage: "folder") }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 350, alignment: .leading)
        .padding(16)
    }

    private func color(_ id: String) -> Color {
        switch id {
        case "kick": MocaTheme.Stem.drums
        case "bass": MocaTheme.Stem.bass
        case "groove": MocaTheme.Stem.other
        case "vocals": MocaTheme.Stem.vocals
        default: .secondary
        }
    }

    private func timestamp(_ seconds: Double, milliseconds: Bool = false) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) / 1000 else { return "–:––" }
        let rounded = Int((seconds * 1000).rounded())
        let whole = rounded / 1000
        let base = String(format: "%d:%02d", whole / 60, whole % 60)
        return milliseconds ? base + String(format: ".%03d", rounded % 1000) : base
    }
}
#endif
