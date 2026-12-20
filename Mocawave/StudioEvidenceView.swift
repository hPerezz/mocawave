#if MOCA_LIVE_DEV
import AppKit
import SwiftUI

struct StudioEvidenceView: View {
    let set: MidiSet
    let source: URL
    let onSelect: (Double, Bool) -> Void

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
                        .id(context.source.path + "|" + context.set.directory.path)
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
    let onSelect: (Double, Bool) -> Void
    let onReveal: () -> Void
    @State var coincidenceIndex = 0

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
                    ForEach(evidence.rows, id: \.id) { summary in
                        let row = summary.id == "groove" ? selectedCoincidence ?? summary : summary
                        HStack(alignment: .center, spacing: 6) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(color(row.id))
                                .frame(width: 3, height: 30)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.title).font(.subheadline.weight(.semibold)).foregroundStyle(color(row.id))
                                Text(row.detail).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                if row.id == "groove", !evidence.coincidences.isEmpty {
                                    coincidenceNavigation
                                }
                            }
                            Spacer(minLength: 8)
                            Button { onSelect(row.seconds, false) } label: {
                                Label(timestamp(row.seconds, milliseconds: true), systemImage: "location.magnifyingglass")
                                    .font(.caption.monospacedDigit().weight(.medium))
                                    .padding(.horizontal, 8).padding(.vertical, 5)
                                    .background(Color.white.opacity(0.09), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .help("Select up to 4 bars without seeking")
                            .accessibilityLabel("Select \(row.title) at \(timestamp(row.seconds, milliseconds: true))")
                            Button { onSelect(row.seconds, true) } label: {
                                Image(systemName: "repeat")
                                    .font(.caption.weight(.medium))
                                    .padding(6)
                                    .background(Color.white.opacity(0.09), in: Circle())
                            }
                            .buttonStyle(.plain)
                            .help("Set loop and seek to start (up to 4 bars)")
                            .accessibilityLabel("Loop \(row.title) at \(timestamp(row.seconds, milliseconds: true))")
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

    private var selectedCoincidence: StudioEvidence.Row? {
        guard !evidence.coincidences.isEmpty else { return nil }
        return evidence.coincidences[clampedCoincidenceIndex]
    }

    private var clampedCoincidenceIndex: Int {
        Self.navigationIndex(from: coincidenceIndex, delta: 0, count: evidence.coincidences.count)
    }

    static func navigationIndex(from index: Int, delta: Int, count: Int) -> Int {
        min(max(0, index + delta), max(0, count - 1))
    }

    private var navigationStep: Int {
        NSEvent.modifierFlags.contains(.option) ? 10 : 1
    }

    private var coincidenceNavigation: some View {
        HStack(spacing: 8) {
            Button { coincidenceIndex = Self.navigationIndex(from: clampedCoincidenceIndex, delta: -navigationStep, count: evidence.coincidences.count) } label: {
                Image(systemName: "chevron.left")
            }
            .disabled(clampedCoincidenceIndex == 0)
            .accessibilityLabel("Previous bass / kick coincidence")
            .help("Previous coincidence (Option-click skips 10)")
            Text("\(clampedCoincidenceIndex + 1) / \(evidence.coincidences.count)")
                .monospacedDigit()
                .accessibilityLabel("Coincidence \(clampedCoincidenceIndex + 1) of \(evidence.coincidences.count)")
            Button { coincidenceIndex = Self.navigationIndex(from: clampedCoincidenceIndex, delta: navigationStep, count: evidence.coincidences.count) } label: {
                Image(systemName: "chevron.right")
            }
            .disabled(clampedCoincidenceIndex == evidence.coincidences.count - 1)
            .accessibilityLabel("Next bass / kick coincidence")
            .help("Next coincidence (Option-click skips 10)")
        }
        .buttonStyle(.borderless)
        .font(.caption)
        .foregroundStyle(.secondary)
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
