import AppKit
import SwiftUI

/// The local quality estimate is independent of store availability.
struct TrackInfoFooter: View {
    let state: TrackInfoState
    let quality: String
    let onRetry: () -> Void
    var engine: EngineStartState = .idle
    var onStartEngine: () -> Void = {}
    @State private var analysisOpen = false

    var body: some View {
        HStack(spacing: MocaSpace.s) {
            switch state {
            case .idle:
                note("tag", "Genre and labels load once the track has played for a second")
            case .queued(let position):
                ProgressView().controlSize(.mini)
                note(nil, position > 1 ? "Analysing… \(position - 1) track(s) ahead" : "Analysing the track and asking the stores…")
            case .offline:
                if engine == .starting {
                    ProgressView().controlSize(.mini)
                    note(nil, "Starting the labels engine…")
                } else {
                    OfflinePill(text: engine == .notInstalled ? "Labels engine not installed" : "Start labels engine",
                                icon: "power",
                                help: engine == .notInstalled
                                    ? "One-time setup: run tools/install-mocawave-agent.sh. Everything else works without it."
                                    : "The local labels engine isn't running. Click to start it on this Mac; store labels (Beatport, Apple, Deezer) need internet, our own analysis doesn't.",
                                hint: "Starts the local labels engine",
                                action: onStartEngine)
                }
            case .failed(let reason):
                note("exclamationmark.triangle", "No labels: \(reason)")
                retry
            case .ready(let info):
                ready(info)
            }
            Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 11).accessibilityHidden(true)
            HStack(spacing: 5) {
                Text(quality).font(.system(size: 10, weight: .semibold, design: .monospaced))
            }
            .foregroundColor(Color(white: 0.79))
            .fixedSize()
            .accessibilityElement(children: .combine)
            .help("Estimated audio quality from the file spectrum")
            Spacer(minLength: MocaSpace.m)
            if case .ready(let info) = state { releaseCredit(info) }
        }
        .frame(height: 18)
        .animation(MocaMotion.state, value: state)
        .onChange(of: state) { newState in
            if case .ready = newState { return }
            analysisOpen = false
        }
    }

    @ViewBuilder
    private func ready(_ info: TrackInfo) -> some View {
        Button { analysisOpen.toggle() } label: {
            HStack(spacing: MocaSpace.m) {
                item("tag", genre(info), help: "genre · \(info.labels.genre?.source ?? "consensus")", emphasis: true)
                if let energy = info.labels.energy, case .number(let e) = energy.value {
                    EnergyMeter(level: Int(e)).help("energy \(Int(e))/10 · \(energy.source)")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(info.localSources.isEmpty)
        .help("Open local analysis")
        .accessibilityHint("Open local analysis")
        .popover(isPresented: $analysisOpen, arrowEdge: .top) {
            LocalAnalysisDetails(info: info)
                .frame(width: 260)
                .padding(8)
        }
    }

    private func releaseCredit(_ info: TrackInfo) -> some View {
        HStack(spacing: MocaSpace.s) {
            if !info.storeSources.isEmpty { SourcesButton(info: info) }
            if info.storesOffline == true {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
                    .help("No internet: showing our own analysis only. Store labels load when you're back online.")
                    .accessibilityLabel("Stores offline")
            }
            if let release = info.labels.releaseLine {
                Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1, height: 12).accessibilityHidden(true)

                Text(release)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help([release, info.labels.year.map { "year · \($0.source)" }, info.labels.label.map { "label · \($0.source)" }]
                            .compactMap { $0 }.joined(separator: "\n"))
                    .accessibilityLabel("Release \(release)")
            }
        }
    }

    /// Most specific genre a store gives (e.g. "Organic House"), else our consensus style.
    private func genre(_ info: TrackInfo) -> String {
        info.labels.genre?.value.description ?? info.labels.style?.value ?? "Unclear"
    }

    /// Icon + value, the same type as the header values (monospaced 10 pt semibold).
    private func item(_ icon: String, _ value: String, help: String, emphasis: Bool = false) -> some View {
        HStack(spacing: MocaSpace.xs) {
            Image(systemName: icon).font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
                .accessibilityHidden(true)
            Text(value)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundColor(.white.opacity(emphasis ? 0.95 : 0.8))
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(help.components(separatedBy: " · ").first.map { "\($0) \(value)" } ?? value)
    }

    private var retry: some View {
        Button("Retry", action: onRetry).buttonStyle(.borderless).font(.system(size: 10, weight: .semibold))
    }

    private func note(_ icon: String?, _ text: String) -> some View {
        HStack(spacing: 6) {
            if let icon { Image(systemName: icon).font(.system(size: 9, weight: .semibold)) }
            Text(text).font(.system(size: 10, weight: .medium)).lineLimit(1)
        }
        .foregroundColor(.secondary)
    }
}

/// Energy 1–10 as ten tiny segments plus the number (colour is never the only signal).
private struct EnergyMeter: View {
    let level: Int

    var body: some View {
        HStack(spacing: 3) {
            Text("E\(level)").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundColor(.white.opacity(0.9))
            HStack(spacing: 1.5) {
                ForEach(1...10, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1)
                        .fill(i <= level ? color(i) : Color.white.opacity(0.1))
                        .frame(width: 3, height: 8)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("energy \(level) of 10")
    }

    private func color(_ i: Int) -> Color {
        i >= 8 ? MocaTheme.Cue.drop : (i >= 5 ? MocaTheme.Cue.build : MocaTheme.Cue.introOutro)
    }
}

// MARK: - Sources

/// Each source's mark: Apple = system Apple logo; Beatport = its official icon mark (vector); Deezer = its
/// official heart; ours = a waveform; file tag = a document.
private struct SourceIcon: View {
    let source: TrackInfo.Source

    var body: some View {
        Group {
            switch source.name {
            case "Apple Music":
                Image(systemName: "apple.logo").font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.9))
            case "Beatport":
                BeatportMark().fill(Color(red: 0.0, green: 0.86, blue: 0.56)).frame(width: 11, height: 13)
            case "Deezer":
                if let heart = DeezerMark.image {
                    Image(nsImage: heart).resizable().interpolation(.high).frame(width: 13, height: 13)
                } else {
                    monogram("D", Color(red: 0.64, green: 0.22, blue: 1.0))
                }
            case "Our audio analysis":
                Image(systemName: "waveform").font(.system(size: 10, weight: .bold)).foregroundColor(MocaTheme.Cue.drop)
            default:
                Image(systemName: "doc.text").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
            }
        }
        .frame(width: 16, height: 16)
    }

    private func monogram(_ letter: String, _ color: Color) -> some View {
        Text(letter)
            .font(.system(size: 9, weight: .heavy, design: .rounded))
            .foregroundColor(.black.opacity(0.85))
            .frame(width: 14, height: 14)
            .background(RoundedRectangle(cornerRadius: 3.5).fill(color))
    }
}

private struct SourcesButton: View {
    let info: TrackInfo
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            Image(systemName: NSImage(systemSymbolName: "storefront", accessibilityDescription: nil) == nil ? "bag" : "storefront")
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Stores")
        .accessibilityLabel("Stores")
        .popover(isPresented: $open, arrowEdge: .top) {
            SourceList(info: info, sources: info.storeSources)
                .frame(width: 238)
                .padding(8)
        }
    }
}

struct SourceList: View {
    let info: TrackInfo
    let sources: [TrackInfo.Source]
    @State private var selected: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sources) { source in
                let expanded = selected == source.id
                Button {
                    withAnimation(MocaMotion.state) { selected = expanded ? nil : source.id }
                } label: {
                    HStack(spacing: 8) {
                        SourceIcon(source: source)
                        Text(source.name).font(.system(size: 12, weight: .medium))
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                    }
                    .padding(.horizontal, 8).frame(height: 32).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "Expanded" : "Collapsed")
                if expanded {
                    SourceDropdown(source: source,
                                   beatportURL: source.name == "Beatport" ? info.labels.beatportUrl.flatMap(URL.init(string:)) : nil,
                                   agrees: info.labels.style?.agree.contains(source.name) ?? false)
                }
                if source.id != sources.last?.id { Divider() }
            }
        }
        .onDisappear { selected = nil }
    }
}

/// Local analysis is shown immediately, with the file metadata available in the same popover.
struct LocalAnalysisDetails: View {
    let info: TrackInfo

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(info.localSources) { source in
                HStack(spacing: 8) {
                    SourceIcon(source: source)
                    Text(source.name).font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 8)
                .frame(height: 27)
                SourceDropdown(source: source, beatportURL: nil,
                               agrees: info.labels.style?.agree.contains(source.name) ?? false)
                if source.id != info.localSources.last?.id { Divider() }
            }
        }
    }
}

struct SourceDropdown: View {
    let source: TrackInfo.Source
    let beatportURL: URL?
    let agrees: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: MocaSpace.xs) {
            if agrees {
                Label("Matches the consensus style", systemImage: "checkmark")
                    .font(.system(size: 10)).foregroundColor(MocaTheme.color(for: .perfect))
            }
            ForEach(rows, id: \.0) { title, value in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(title.uppercased())
                        .font(.system(size: 8, weight: .semibold, design: .monospaced))
                        .foregroundColor(.secondary)
                        .frame(width: 52, alignment: .leading)
                    Text(value).font(.system(size: 11, weight: .medium)).lineLimit(2)
                }
            }
            if let url = beatportURL {
                Button { NSWorkspace.shared.open(url) } label: {
                    Label("Open on Beatport", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.borderless)
                .padding(.top, 2)
            }
        }
        .padding(MocaSpace.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    var rows: [(String, String)] {
        var out: [(String, String)] = []
        func add(_ title: String, _ value: String?) { if let v = value, !v.isEmpty { out.append((title, v)) } }
        add("Genre", source.genre)
        add("Sub", source.subGenre)
        if source.kind == "audio" {
            add("Style", source.style)
            if let top = source.styles?.prefix(3), !top.isEmpty {
                add("Model", top.map { "\($0.label) \(Int(($0.p * 100).rounded()))%" }.joined(separator: ", "))
            }
            add("Energy", source.energy.map { "E\(Int($0))" })
            add("LUFS", source.lufs.map { String(format: "%.1f", $0) })
            add("Groove", source.groove)
        }
        add("Label", source.label)
        add("Year", source.year)
        add("Album", source.album)
        add("BPM", source.bpm.map { $0.rounded() == $0 ? "\(Int($0))" : String(format: "%.1f", $0) })
        add("Key", source.key)
        return out
    }
}

/// Calm offline state: grey, no alarm colour, explains itself on hover; click checks again right away
/// (it also retries on its own in the background).
/// Quiet "something local isn't running" pill; click checks again. Shared by labels and stems.
struct OfflinePill: View {
    let text: String
    let icon: String
    let help: String
    var hint = "Checks again for the local track-info agent"
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: MocaSpace.xs) {
                Image(systemName: icon).font(.system(size: 9, weight: .semibold))
                Text(text).font(.system(size: 10, weight: .medium))
            }
            .foregroundColor(.secondary)
            .padding(.horizontal, MocaSpace.s)
            .frame(height: 18)
            .background(Capsule().fill(Color.white.opacity(hovered ? 0.1 : 0.05)))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(text)
        .accessibilityHint(hint)
    }
}
