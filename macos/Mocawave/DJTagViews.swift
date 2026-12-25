import SwiftUI

/// Tick or untick any tag of a track. The artist's choice wins over every source from then on.
struct DJTagMenu: View {
    let signals: DJSignalQueue
    let url: URL
    let metadata: DJTrackMetadata?

    var body: some View {
        let mine = Set(signals.tags(url, metadata).all)
        Menu("Tags") {
            ForEach(DJTag.Group.allCases, id: \.self) { group in
                Menu(group.rawValue) {
                    ForEach(DJTag.all(group), id: \.self) { tag in
                        Button((mine.contains(tag) ? "✓ " : "") + tag) { signals.toggle(tag, on: url, metadata) }
                    }
                }
            }
        }
    }
}

/// The title of a sidebar section. A click folds it, and it stays that way next time.
struct DJSectionTitle: View {
    let title: String
    @Binding var open: Bool

    var body: some View {
        Button { withAnimation(MocaMotion.state) { open.toggle() } } label: {
            HStack(spacing: 5) {
                Text(LocalizedStringKey(title)).font(.caption.weight(.semibold))
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(open ? 90 : 0))
                Spacer(minLength: 0)
            }
            .foregroundColor(.secondary).frame(minHeight: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(LocalizedStringKey(title)).accessibilityValue(open ? "Expanded" : "Collapsed")
    }
}

/// How far the listening is, what stopped it, and the way to a better ear.
private struct DJListening: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue

    private var quick: [URL] { session.allTracks.filter { signals.heard[$0].map { $0.by != "astra" } ?? signals.held } }

    /// 20 audio tokens a second, and about three cents of thinking and writing.
    private func price(_ tracks: [URL]) -> String {
        let seconds = tracks.reduce(0) { $0 + (session.queue.results[$1]?.duration ?? 360) }
        return String(format: "US$ %.0f", max(1, seconds * 20 * 8 / 1e6 + Double(tracks.count) * 0.03))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let problem = signals.hearProblem {
                Text(problem).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Try Again") { signals.retryHearing(session.allTracks, metadata: session.queue.results) }
                    Button("Settings") { TabStore.shared.openSettings(.analysis) }
                }.controlSize(.small)
            } else if signals.waiting > 0 {
                Text("Listening to \(signals.waiting) more…").foregroundColor(.secondary)
            } else if signals.parting != nil {
                DJPartsButton(session: session, signals: signals, tracks: [])
            } else if signals.astra, !quick.isEmpty {
                Button("Listen to \(quick.count) with Astra") { signals.hear(quick, again: true, metadata: session.queue.results) }
                    .controlSize(.small)
                    .help("GPT-6.3 Astra hears each track from start to end. The audio goes to OpenAI. About \(price(quick)) on your key.")
            }
        }
        .font(.caption).padding(.horizontal, 10)
    }
}

private struct DJHeardKey: EnvironmentKey { static let defaultValue: [URL: DJHeard] = [:] }

extension EnvironmentValues {
    /// Notes by track, for the parts of the window that know nothing about the library.
    var heardTracks: [URL: DJHeard] {
        get { self[DJHeardKey.self] }
        set { self[DJHeardKey.self] = newValue }
    }
}

/// Folders that follow the tags. Until Moca proposes better ones, one per genre.
struct DJSmartFolders<Row: View>: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue
    let row: (String, String, Int, DJBrowserSession.Source) -> Row
    @AppStorage("DJSidebar.smartFolders") private var open = true

    private var genres: [(name: String, count: Int)] {
        var counts: [String: Int] = [:]
        for url in session.allTracks { for tag in signals.tags(url, session.queue.results[url]).genres { counts[tag, default: 0] += 1 } }
        return counts.map { ($0.key, $0.value) }.filter { $0.1 >= 2 }.sorted { ($1.1, $0.0) < ($0.1, $1.0) }.prefix(8).map { ($0.0, $0.1) }
    }

    var body: some View {
        if !session.allTracks.isEmpty {
            HStack {
                DJSectionTitle(title: "Smart folders", open: $open)
                if signals.sorting == nil {
                    Button { signals.sort(session.allTracks.filter { session.queue.results[$0] != nil }, metadata: session.queue.results) } label: {
                        Image(systemName: "wand.and.stars").frame(width: 20, height: 18).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!session.queue.pending.isEmpty)
                    .help("Let Moca review the tags and suggest folders. It reads titles, tags, BPM and folder names. Your files stay as they are.")
                    .accessibilityLabel("Sort with Moca")
                }
            }
            .padding(.horizontal, 10).padding(.top, 16)
            if let sorting = signals.sorting {
                VStack(alignment: .leading, spacing: 6) {
                    if let problem = sorting.problem {
                        Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Dismiss") { signals.cancelSort() }.controlSize(.small)
                    } else {
                        HStack {
                            DJWorking(since: sorting.since, step: sorting.step)
                            Spacer(minLength: 0)
                            Button { signals.cancelSort() } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).foregroundColor(.secondary).accessibilityLabel("Stop")
                        }
                    }
                }
                .font(.caption).padding(.horizontal, 10)
            }
            if open { VStack(alignment: .leading, spacing: 4) {
                ForEach(signals.book.folders) { folder in
                    row(folder.name, "sparkles", session.tracks(at: folder.paths).count, .smart(folder.id))
                        .help(folder.why)
                        .contextMenu {
                            Button("Remove Folder") {
                                if session.source == .smart(folder.id) { session.source = .all }
                                signals.removeFolder(folder.id)
                            }
                        }
                }
                if signals.book.folders.isEmpty {
                    ForEach(genres, id: \.name) { row($0.name, "tag", $0.count, .tag($0.name)) }
                }
                DJListening(session: session, signals: signals)
            } }
        }
    }
}

/// Turns a track down for sets, or takes it back. It stays in the library.
struct DJAvoidButton: View {
    @ObservedObject var signals: DJSignalQueue
    let url: URL

    var body: some View {
        if signals.avoids(url) { Button("Suggest for Sets Again") { signals.avoid([url], false) } }
        else { Button("Don’t Suggest for Sets") { signals.avoid([url]) } }
    }
}

/// Finds when voices and solos play, for the cues and for the mixes. Says the price first, then how far it is.
struct DJPartsButton: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue
    let tracks: [URL]

    /// 20 audio tokens a second, and under two cents of thinking and writing.
    private func price(_ tracks: [URL]) -> String {
        let seconds = tracks.reduce(0) { $0 + (session.queue.results[$1]?.duration ?? 360) }
        return String(format: "US$ %.2f", seconds * 20 * 8 / 1e6 + Double(tracks.count) * 0.015)
    }

    var body: some View {
        let missing = signals.unheardParts(tracks)
        VStack(alignment: .leading, spacing: 4) {
            if let work = signals.parting {
                if let problem = work.problem {
                    Text(problem).foregroundColor(.orange).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        if !missing.isEmpty { Button("Try Again") { signals.stopParts(); signals.findParts(tracks) } }
                        Button("Close") { signals.stopParts() }
                    }
                    .controlSize(.small)
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Finding voices and solos · \(work.done) of \(work.total)")
                        Spacer(minLength: 4)
                        Button("Stop") { signals.stopParts() }.controlSize(.small)
                    }
                }
            } else if !missing.isEmpty {
                HStack(spacing: 8) {
                    Text("\(missing.count) without voice and solo cues").foregroundColor(.secondary)
                    Spacer(minLength: 4)
                    if signals.astra {
                        Button("Find · \(price(missing))") { signals.findParts(tracks) }
                            .help("GPT-6.3 Astra hears each track from start to end. The audio goes to OpenAI, on your key.")
                    } else {
                        Button("Choose Astra") { TabStore.shared.openSettings(.analysis) }
                    }
                }
                .controlSize(.small)
            }
        }
    }
}

/// What is being done now and for how long.
private struct DJWorking: View {
    let since: Date
    let step: String

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { time in
            HStack(spacing: 7) {
                ProgressView().controlSize(.small)
                Text("\(step)… \(max(0, Int(time.date.timeIntervalSince(since))))s").monospacedDigit()
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }
}
