import AppKit
import SwiftUI

/// The local quality estimate is independent of store availability.
struct TrackInfoFooter: View {
    let state: TrackInfoState
    var url: URL?
    let quality: String
    let onRetry: () -> Void
    var engine: EngineStartState = .idle
    var onStartEngine: () -> Void = {}
    @Environment(\.heardTracks) private var heardTracks
    private var heard: DJHeard? { url.flatMap { heardTracks[$0] } }
    @Environment(\.fileQualities) private var files
    private var file: DJFileQuality? { url.flatMap { files[$0] } }
    /// Notes from listening stand on their own: the labels engine is optional.
    private var alone: Bool {
        if case .ready = state { return false }
        return heard != nil
    }

    var body: some View {
        HStack(spacing: MocaSpace.s) {
            if alone { DJTrackNotesButton(info: nil, url: url) } else { switch state {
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
                    OfflinePill(text: engine == .notInstalled ? String(localized: "Labels engine not installed") : String(localized: "Start labels engine"),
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
                DJTrackNotesButton(info: info, url: url)
            } }
            Rectangle().fill(Color.ink.opacity(0.12)).frame(width: 1, height: 11).accessibilityHidden(true)
            HStack(spacing: 5) {
                Text(file?.label ?? quality).font(.system(size: 10, weight: .semibold, design: .monospaced))
                if let url { DJQualityMark(url: url) }
            }
            .foregroundColor(Color.tone(0.79))
            .fixedSize()
            .accessibilityElement(children: .combine)
            .tip(file.map { $0.warning ?? "\($0.format) with its full range of sound" } ?? "Estimated audio quality from the file spectrum")
            if let url { DJOpinionControl(url: url, size: 11, edge: .bottom) }
            Spacer(minLength: MocaSpace.m)
            if case .ready(let info) = state { releaseCredit(info) }
        }
        .frame(height: 18)
        .animation(MocaMotion.state, value: state)
    }

    private func releaseCredit(_ info: TrackInfo) -> some View {
        HStack(spacing: MocaSpace.s) {
            if !info.storeSources.isEmpty { SourcesButton(info: info) }
            if info.storesOffline == true {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.secondary)
                    .tip("No internet: showing our own analysis only. Store labels load when you're back online.")
                    .accessibilityLabel("Stores offline")
            }
            if let release = info.labels.releaseLine {
                Rectangle().fill(Color.ink.opacity(0.1)).frame(width: 1, height: 12).accessibilityHidden(true)

                Text(release)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .tip([release, info.labels.year.map { "year · \($0.source)" }, info.labels.label.map { "label · \($0.source)" }]
                            .compactMap { $0 }.joined(separator: "\n"))
                    .accessibilityLabel("Release \(release)")
            }
        }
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

private struct GenreInListKey: EnvironmentKey { static let defaultValue: (URL) -> String? = { _ in nil } }
extension EnvironmentValues {
    /// The genre the lists show for a file.
    var genreInList: (URL) -> String? {
        get { self[GenreInListKey.self] }
        set { self[GenreInListKey.self] = newValue }
    }
}

/// Genre and energy of the track that plays. A click opens everything known about how it sounds. In both players.
struct DJTrackNotesButton: View {
    let info: TrackInfo?
    let url: URL?
    var edge: Edge = .top
    @State private var open = false
    @State private var facts: (url: URL, year: String?)?
    @Environment(\.genreInList) private var genreInList
    @Environment(\.heardTracks) private var heardTracks
    @Environment(\.measuredTracks) private var measuredTracks
    @Environment(\.fileLoudness) private var loudness
    @Environment(\.measureLoudness) private var measureLoudness
    private var heard: DJHeard? { url.flatMap { heardTracks[$0] } }
    private var sound: DJSound? { url.flatMap { measuredTracks[$0] } }
    private var low: Double? { url.flatMap { loudness[$0]?.low } }
    private var knowsNothing: Bool { info?.localSources.isEmpty != false && heard == nil && sound == nil && low == nil }

    /// What the lists say, so a track has one genre everywhere. A file no list knows: the most specific genre
    /// a store gives (e.g. "Organic House"), else our consensus style.
    private var name: String {
        url.flatMap { genreInList($0.standardizedFileURL) } ?? info.map { $0.labels.genre?.value.description ?? $0.labels.style?.value ?? "Unclear" } ?? heard?.tags.genres.first ?? String(localized: "Notes")
    }

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: MocaSpace.m) {
                HStack(spacing: MocaSpace.xs) {
                    Image(systemName: "tag").font(.system(size: 9, weight: .semibold)).foregroundColor(.secondary).accessibilityHidden(true)
                    Text(name).font(.system(size: 10, weight: .semibold, design: .monospaced)).foregroundColor(.ink.opacity(0.95)).lineLimit(1).truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("genre \(name)")
                if let energy = info?.labels.energy, case .number(let e) = energy.value {
                    EnergyMeter(level: Int(e)).tip("energy \(Int(e))/10 · \(energy.source)")
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(knowsNothing)
        .tip(heard?.about ?? String(localized: "Open local analysis"))
        .accessibilityHint("Opens the tags and the analysis")
        .popover(isPresented: $open, arrowEdge: edge) {
            DJTrackNotes(info: info, heard: heard, sound: sound, low: low, year: facts?.url == url ? facts?.year : nil).frame(width: heard == nil ? 240 : 304).padding(16)
                // A track opened from outside the library has not been measured yet. It takes about a second.
                .task(id: url) { if low == nil, let url { await measureLoudness(url) } }
                .task(id: url) { if let url { facts = (url, await DJReleaseShelf.shared.facts(url).year) } }
        }
        .onChange(of: knowsNothing) { if $0 { open = false } }
    }
}

/// Energy 1–10 as the mascot's cup plus the number (colour is never the only signal).
private struct EnergyMeter: View {
    let level: Int

    var body: some View {
        HStack(spacing: MocaSpace.xs) {
            EnergyCup(tenths: level, height: 16)
            Text("E\(level)").font(.system(size: 10, weight: .bold, design: .monospaced)).foregroundColor(.ink.opacity(0.9))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("energy \(level) of 10")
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
                Image(systemName: "apple.logo").font(.system(size: 10, weight: .semibold)).foregroundColor(.ink.opacity(0.9))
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
        .tip("Stores")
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
            .background(Capsule().fill(Color.ink.opacity(hovered ? 0.1 : 0.05)))
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .tip(help)
        .accessibilityLabel(text)
        .accessibilityHint(hint)
    }
}
