import SwiftUI

/// A list a set can be made from.
struct DJSetSource: Identifiable, Equatable {
    let id: DJBrowserSession.Source
    let name: String
    let tracks: [URL]
}

extension DJBrowserSession {
    func listName(_ list: URL) -> String { playlistURLs.contains(list) ? list.deletingPathExtension().lastPathComponent : list.lastPathComponent }

    /// The playlists and folders with music in them, playlists first.
    var setSources: [DJSetSource] {
        folders.filter { !$0.value.isEmpty }.map { (list: playlistURLs.contains($0.key), source: DJSetSource(id: .folder($0.key), name: listName($0.key), tracks: $0.value)) }
            .sorted { $0.list != $1.list ? $0.list : $0.source.name.localizedStandardCompare($1.source.name) == .orderedAscending }.map(\.source)
    }

    /// Tracks of rekordbox playlists whose files cannot be played now.
    func outOfReach(_ sources: [DJSetSource]) -> Int {
        sources.reduce(0) { sum, source in
            guard case .rekordbox(let id) = source.id, let playlist = rekordbox.playlist(id) else { return sum }
            return sum + max(0, playlist.tracks.count - source.tracks.count)
        }
    }

    /// The folder of playlists each list is in. nil for sources and loose playlists.
    func folder(of source: DJSetSource) -> String? { if case .folder(let list) = source.id { return shelf.group(of: list) } else { return nil } }

    /// Crosses folders: Deep House or Indie Dance from one, and Warm-up from another. Lists in no folder count together.
    func crossed(_ sources: [DJSetSource]) -> [DJSetSource] {
        let folders = Dictionary(grouping: sources) { folder(of: $0) }.values.map { Set($0.flatMap(\.tracks).map(shown)) }
        guard folders.count > 1, let first = folders.first else { return sources }
        let both = folders.dropFirst().reduce(first) { $0.intersection($1) }
        return sources.map { .init(id: $0.id, name: $0.name, tracks: $0.tracks.filter { both.contains(shown($0)) }) }
    }

    private func durations(of sources: [DJSetSource]) -> [URL: Double] {
        var known = queue.results.compactMapValues(\.duration)
        for case .rekordbox(let id) in sources.map(\.id) {
            for entry in rekordbox.playlist(id)?.tracks ?? [] {
                guard case .ready? = rekordbox.reach[entry], let track = rekordbox.book?.tracks[entry], let seconds = track.seconds else { continue }
                let url = URL(fileURLWithPath: track.path).standardizedFileURL
                if known[url] == nil { known[url] = seconds }
            }
        }
        return known
    }

    /// Each song once, in the order of the lists, and how long they play.
    func music(in sources: [DJSetSource]) -> (tracks: [URL], seconds: Double) {
        var seen = Set<URL>()
        let tracks = sources.flatMap(\.tracks).map(\.standardizedFileURL).filter { seen.insert($0).inserted }, known = durations(of: sources)
        return (tracks, tracks.reduce(0) { $0 + (known[$1] ?? 0) })
    }

    /// A set with everything in the order it is in, or one of so many minutes: the app then picks tracks of
    /// close tempo and orders them by energy and key, the ones with four and five stars first, and the rest waits on the bench.
    func makeSet(_ name: String, from sources: [DJSetSource], minutes: Int?) async throws -> UUID {
        let tracks = music(in: sources).tracks, durations = durations(of: sources)
        var set = DJLiveSet.following(name, tracks: tracks, durations: durations, taken: Set(sets.sets.map(\.name)))
        if let minutes {
            let metadata = queue.results, stars = Dictionary(tracks.map { ($0, signals.opinion($0)?.stars ?? 3) }) { first, _ in first }
            let unwanted = tracks.filter { signals.avoids($0) || stars[$0]! <= 2 }, left = Set(unwanted), pool = tracks.filter { !left.contains($0) }
            let draft = DJLiveSet.make(name: set.name, tracks: [], durations: [:], minutes: min(480, max(15, minutes)))
            let energies = Dictionary(pool.compactMap { url in signals.energy(url, metadata[url]).map { (url, Double($0.tenths) / 10) } }) { first, _ in first }
            let bars = signals.bars, rubs = signals.rubs(pool, metadata)
            set = await Task.detached(priority: .userInitiated) {
                let near = DJSetComposer.steady(pool, seconds: Double(draft.minutes * 60), durations: durations, metadata: metadata), loved = Set(near.filter { stars[$0]! >= 4 })
                var next = draft
                next.moments?[0].tracks = near.filter(loved.contains)
                next.bench = near.filter { !loved.contains($0) }
                next = DJSetComposer.compose(next, durations: durations, metadata: metadata, energies: energies, bars: bars, rubs: rubs)
                next = DJSetComposer.polish(next, loved: loved, durations: durations, metadata: metadata, energies: energies, rubs: rubs)
                for _ in 0..<4 {
                    guard let fix = DJSetComposer.fixes(next, durations: durations, metadata: metadata, bars: bars, limit: 1).first else { break }
                    next = fix.result
                }
                let held = Set(next.order + (next.bench ?? []))
                next.bench = (next.bench ?? []) + pool.filter { !held.contains($0) }
                return next
            }.value
            set.bench = (set.bench ?? []) + unwanted
        }
        try sets.save(set)
        queue.enqueue(set.order.filter { queue.results[$0] == nil })
        return set.id
    }
}

/// Makes a set from the list on screen, alone or together with others.
struct DJMakeSetButton: View {
    @ObservedObject var session: DJBrowserSession
    let start: DJSetSource
    let made: (UUID, Int) -> Void
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { Label("Make Set", systemImage: "clock.badge.checkmark") }
            .tip("Make a set from this list, or from several")
            .popover(isPresented: $showing, arrowEdge: .top) {
                DJMakeSet(session: session, start: start) { id, left in
                    showing = false
                    made(id, left)
                }
            }
    }
}

struct DJMakeSet: View {
    @ObservedObject var session: DJBrowserSession
    let start: DJSetSource
    let made: (UUID, Int) -> Void
    @State private var name = ""
    @State private var picked: Set<DJBrowserSession.Source> = []
    /// nil until somebody chooses. 0 is everything, in the order it is in.
    @State private var length: Int?
    /// Only the songs every chosen folder has.
    @State private var crossing = false
    @State private var making = false
    @State private var problem: String?

    private var sources: [DJSetSource] { [start] + session.setSources.filter { $0.id != start.id } }

    static func text(_ minutes: Int) -> String {
        [minutes >= 60 ? "\(minutes / 60) h" : nil, minutes % 60 > 0 ? "\(minutes % 60) min" : nil].compactMap { $0 }.joined(separator: " ")
    }

    /// Only lengths the music can fill.
    static func lengths(_ seconds: Double) -> [Int] { [30, 45, 60, 90, 120, 180, 240, 300].filter { Double($0 * 60) <= seconds } }

    /// A list that is about as long as a set is probably in order already. Several lists, or a long one, have to be chosen from.
    static func suggested(_ seconds: Double, lists: Int) -> Int {
        lists > 1 || seconds > 150 * 60 ? lengths(seconds).last { $0 <= 120 } ?? 0 : 0
    }

    var body: some View {
        let sources = sources, all = sources.filter { picked.contains($0.id) }, crosses = Set(all.map { session.folder(of: $0) }).count > 1
        let chosen = crosses && crossing ? session.crossed(all) : all, music = session.music(in: chosen)
        let lengths = Self.lengths(music.seconds), length = length.flatMap { $0 == 0 || lengths.contains($0) ? $0 : nil } ?? Self.suggested(music.seconds, lists: chosen.count)
        VStack(alignment: .leading, spacing: 10) {
            TextField("Set name", text: $name).textFieldStyle(.roundedBorder)
            if sources.count > 6 { ScrollView { shelves(sources) }.frame(height: 236) } else { rows(sources) }
            if crosses {
                Toggle("Only what the folders have in common", isOn: $crossing).toggleStyle(.checkbox)
                    .tip("Deep House and Indie Dance from one folder, Warm-up from another: the songs of these genres that are for the warm-up.")
            }
            Divider()
            HStack {
                Text("Length")
                Spacer(minLength: 8)
                Menu(length == 0 ? String(localized: "All, in this order") : Self.text(length)) {
                    Button("All, in this order") { self.length = 0 }
                    ForEach(lengths, id: \.self) { minutes in Button(Self.text(minutes)) { self.length = minutes } }
                }
                .fixedSize()
                .tip("With a length, Mocawave picks and orders the tracks by energy, tempo, key and your stars. The rest waits on the bench.")
            }
            if let problem { Text(problem).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text(verbatim: String(localized: "\(music.tracks.count) tracks") + (music.seconds > 0 ? " · " + DJSetClock.length(music.seconds) : ""))
                    .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if making { ProgressView().controlSize(.small) }
                Button("Make Set") { make(chosen, length) }.keyboardShortcut(.defaultAction).disabled(making || music.tracks.isEmpty)
            }
        }
        .font(.system(size: 12))
        .padding(14).frame(width: 300, alignment: .leading)
        .solidPopover()
        .onAppear { name = start.id == .all ? String(localized: "New set") : start.name; picked = [start.id] }
    }

    /// The list on screen first, then each folder of the catalog, and the sources in the end.
    private func shelves(_ sources: [DJSetSource]) -> some View {
        let rest = sources.filter { $0.id != start.id }
        func isList(_ source: DJSetSource) -> Bool { if case .folder(let list) = source.id { return session.playlistURLs.contains(list) } else { return true } }
        let folders = Set(rest.compactMap { session.folder(of: $0) }).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return VStack(alignment: .leading, spacing: 0) {
            rows([start])
            ForEach(folders, id: \.self) { folder in
                part(Text(verbatim: folder))
                rows(rest.filter { session.folder(of: $0) == folder })
            }
            let loose = rest.filter { isList($0) && session.folder(of: $0) == nil }, places = rest.filter { !isList($0) }
            if !loose.isEmpty { part(Text("Playlists")); rows(loose) }
            if !places.isEmpty { part(Text("Sources")); rows(places) }
        }
    }

    private func part(_ name: Text) -> some View {
        name.font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1).padding(.top, 8).padding(.bottom, 2).accessibilityAddTraits(.isHeader)
    }

    private func rows(_ sources: [DJSetSource]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sources) { source in
                Toggle(isOn: Binding(get: { picked.contains(source.id) }, set: { if $0 { picked.insert(source.id) } else { picked.remove(source.id) } })) {
                    HStack(spacing: 8) {
                        Text(verbatim: source.name).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(verbatim: "\(source.tracks.count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .toggleStyle(.checkbox).frame(height: 24)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func make(_ chosen: [DJSetSource], _ length: Int) {
        let typed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        making = true
        Task {
            do {
                let id = try await session.makeSet(typed.isEmpty ? start.name : typed, from: chosen, minutes: length == 0 ? nil : length)
                made(id, session.outOfReach(chosen))
            } catch { (problem, making) = (error.localizedDescription, false) }
        }
    }
}

/// Sends the list on screen to the DJ program, or to any player as a plain playlist file.
struct DJExportButton: View {
    let session: DJBrowserSession
    let store: TabStore
    let item: DJSetExport.Item
    @ObservedObject private var programs = DJProgramChoice.shared
    @State private var showing = false

    var body: some View {
        Button { showing = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
            .tip("Send this list to \(programs.program.name) or save it as a playlist file")
            .popover(isPresented: $showing, arrowEdge: .top) {
                DJSetExportView(session: session, store: store, library: session.sets, signals: session.signals, item: item)
            }
    }
}
