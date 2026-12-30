import Combine
import SwiftUI

extension DJBrowserSession {
    func title(_ url: URL) -> String {
        let info = queue.results[url]
        return DJTrackName(url, title: info?.title, artist: info?.artist).title
    }

    /// The tracks connected to this one that are at hand.
    func partners(_ url: URL) -> [URL] {
        let paths = signals.mixes.partners(url)
        guard !paths.isEmpty else { return [] }
        let known = tracks(at: paths), found = Set(known.map(\.path))
        return known + paths.filter { !found.contains($0) && FileManager.default.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// What could go well with a track: close to it, and to what is already connected to it.
    func similar(to url: URL, limit: Int = 24) -> [DJSearch.Alike] {
        var seen = Set<URL>()
        let near = partners(url).map(shown), track = shown(url)
        let library = searchable((allTracks + [track] + near).filter { seen.insert($0).inserted })
        let models = library.filter { track == $0.url || near.contains($0.url) }
        // Another file of the same song is not a suggestion.
        func name(_ track: DJSearch.Track) -> [String] { [DJSearch.fold(track.title), DJSearch.fold(track.artist ?? "")] }
        let names = Set(models.map(name)), urls = Set(models.map(\.url))
        return DJSearch.alike(models, in: library.filter { urls.contains($0.url) || !names.contains(name($0)) }, limit: limit, least: 0.08)
    }
}

/// Says in a list that a track has others that go well with it.
struct DJLinkMark: View {
    let names: [String]

    var body: some View {
        if !names.isEmpty {
            Image(systemName: "link").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                .contentShape(Rectangle())
                .tip("Goes well with \(names.joined(separator: ", "))")
                .accessibilityLabel("Goes well with \(names.joined(separator: ", "))")
        }
    }
}

/// The tracks that go well with one, and the ways to say so.
struct DJLinkMenu: View {
    @ObservedObject var session: DJBrowserSession
    let url: URL
    /// What is in the player, the one most likely meant.
    let playing: URL?
    let play: (URL) -> Void

    var body: some View {
        Menu("Goes Well With") {
            let near = session.partners(url)
            ForEach(near, id: \.self) { other in
                Button { play(other) } label: { Label(session.title(other), systemImage: "play.fill") }
            }
            if !near.isEmpty { Divider() }
            if let playing, session.shown(playing) != session.shown(url), !session.signals.mixes.linked(playing, url) {
                Button("Connect with “\(session.title(playing))”") { session.signals.link(url, playing) }
            }
            Button("Find a Track…") { session.linking = url }
        }
    }
}

/// Where a track is connected to the ones that go well with it. The analysis only suggests; what the DJ connects stays.
struct DJLinkPicker: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var signals: DJSignalQueue
    let player: AudioPlayerViewModel
    let track: URL
    let play: (URL) -> Void
    let done: () -> Void

    private struct Line: Identifiable {
        let url: URL
        var why: String?
        var id: URL { url }
    }

    @State private var query = ""
    /// Taken when the panel opens, so a track does not jump away when it is connected.
    @State private var connected: [Line] = []
    @State private var suggested: [Line] = []
    @State private var current: [Line] = []
    @State private var library: [DJSearch.Track] = []
    @FocusState private var searching: Bool
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot

    private var words: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func gather() {
        library = session.searchable(session.allTracks.filter { $0 != session.shown(track) })
        let near = session.partners(track), open = player.loadedURL?.standardizedFileURL
        connected = near.map { Line(url: $0) }
        current = open.map { [$0] }?.filter { session.shown($0) != session.shown(track) && !near.contains($0) }.map { Line(url: $0) } ?? []
        let held = Set(current.map(\.url))
        suggested = session.similar(to: track).filter { !held.contains($0.url) }.map { Line(url: $0.url, why: $0.shares.joined(separator: " · ")) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Goes well with \(session.title(track))").font(.headline).lineLimit(1)
                Spacer()
                TextField("Search", text: $query).textFieldStyle(.roundedBorder).frame(width: 170).focused($searching)
            }
            .padding(.horizontal, MocaSpace.l).padding(.vertical, MocaSpace.m)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if !words.isEmpty {
                        let hits = DJSearch.find(words, in: library).prefix(60)
                        if hits.isEmpty {
                            Text("No track has “\(words)”").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 60)
                        }
                        ForEach(hits, id: \.url) { row(Line(url: $0.url, why: $0.quote)) }
                    } else {
                        part("Connected tracks", connected)
                        part("In the player", current)
                        part("Suggested by how they sound", suggested)
                        if connected.isEmpty, current.isEmpty, suggested.isEmpty {
                            Text("Search for the track that goes well with this one.").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 60)
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            Divider()
            HStack {
                Text("Connected tracks come first in searches and suggestions").foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: done).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, MocaSpace.l).frame(height: 44)
        }
        .font(.system(size: 12))
        .frame(width: 600, height: 420)
        .onAppear { gather(); searching = true }
        .onExitCommand(perform: done)
    }

    @ViewBuilder private func part(_ title: LocalizedStringKey, _ lines: [Line]) -> some View {
        if !lines.isEmpty {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, MocaSpace.l).padding(.top, 12).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            ForEach(lines) { row($0) }
        }
    }

    private func row(_ line: Line) -> some View {
        let info = session.queue.results[line.url], name = DJTrackName(line.url, title: info?.title, artist: info?.artist)
        let on = signals.mixes.linked(track, line.url)
        return HStack(spacing: MocaSpace.s) {
            DJReplacePlay(player: player, url: line.url, title: name.title, play: play)
            DJAlbumCover(url: line.url, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(name.title).lineLimit(1)
                    DJOpinionMark(url: line.url)
                }
                Text([name.artist, line.why].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(info?.bpm.map(String.init) ?? "—").monospacedDigit().foregroundStyle(.secondary).frame(width: 32, alignment: .trailing)
            Text(info?.key.map { notation.text($0) } ?? "—").foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
            Button { signals.link(track, line.url, !on) } label: {
                Label(on ? String(localized: "link.connected", defaultValue: "Connected") : String(localized: "Connect"), systemImage: on ? "checkmark" : "link").frame(width: 92)
            }
            .controlSize(.small)
            .tip(on ? "Click to disconnect" : "These two go well together")
        }
        .padding(.horizontal, MocaSpace.l).frame(height: 40)
    }
}

/// Puts a track in a set, playlist or folder, or in a new one, without leaving the list.
struct DJAddMenu: View {
    var title: LocalizedStringKey = "Add to"
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var sets: DJLiveSetStore
    let url: URL

    var body: some View {
        Menu(title) {
            Section("Sets") {
                ForEach(sets.current) { item in
                    entry(item.name, held: item.order.contains(url) || item.bench?.contains(url) == true) { session.add([url], toSet: item.id) }
                }
                Button("New Set…") { session.making = .init(kind: .set, track: url) }
            }
            Section("Playlists") {
                ForEach(session.playlistURLs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }, id: \.self) { list in
                    entry(list.deletingPathExtension().lastPathComponent, held: session.folders[list]?.contains(url) == true) { session.add([url], toPlaylist: list) }
                }
                Button("New Playlist…") { session.making = .init(kind: .playlist, track: url) }
            }
            // The file is copied there, and stays where it was.
            Section("Copy to Folder") {
                ForEach(session.diskFolders, id: \.self) { folder in
                    entry(folder.lastPathComponent, held: session.holds(url, in: folder)) { session.add(url, toFolder: folder) }
                }
                Button("New Folder…") { session.making = .init(kind: .folder, track: url) }
            }
        }
    }

    private func entry(_ name: String, held: Bool, add: @escaping () -> Void) -> some View {
        Button((held ? "✓ " : "") + name, action: add).disabled(held)
    }
}

extension DJBrowserSession {
    /// A track goes to the bench: its place in the set is a decision of its own.
    func add(_ tracks: [URL], toSet id: UUID) {
        guard let set = sets.sets.first(where: { $0.id == id }) else { return }
        tracks.forEach(keep)
        sets.edit(id) {
            $0.adoptMoments(durations: queue.results.compactMapValues(\.duration))
            $0.add(tracks, moment: nil)
        }
        importFeedback = String(localized: "On the bench of “\(set.name)”")
    }

    func add(_ tracks: [URL], toPlaylist list: URL) {
        addToPlaylist(tracks, list)
        followList(list, true, tracks)
        importFeedback = String(localized: "Added to “\(list.deletingPathExtension().lastPathComponent)”")
    }

    /// nil when it was made. Otherwise why not.
    func make(_ new: DJNewList, called name: String) -> String? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return String(localized: "Give it a name.") }
        let tracks = [new.track].compactMap { $0 }
        do {
            switch new.kind {
            case .playlist where new.old != nil:
                if let list = new.list { _ = try rename(list, name) }
                return nil
            case .playlist:
                let list = try makePlaylist(name, tracks)
                if tracks.isEmpty { open(.folder(list)) }
            case .group:
                try makeGroup(name, new)
                return nil
            case .folder:
                // The copy tells how it went by itself.
                try makeFolder(name, new.track)
                return nil
            case .set:
                tracks.forEach(keep)
                try sets.save(DJLiveSet.make(name: name, tracks: tracks, durations: queue.results.compactMapValues(\.duration)))
            }
        } catch { return error.localizedDescription }
        importFeedback = tracks.isEmpty ? nil : String(localized: "Added to “\(name)”")
        return nil
    }
}

/// A folder with playlists in it, which leaves for rekordbox in one go.
struct DJPlaylistGroup: Identifiable, Equatable {
    let name: String
    let lists: [URL]
    var id: String { name }
}

extension DJBrowserSession {
    private func byName(_ lists: some Sequence<URL>) -> [URL] {
        lists.sorted { a, b in
            let order = listName(a).localizedStandardCompare(listName(b))
            return order == .orderedSame ? a.path < b.path : order == .orderedAscending
        }
    }

    var playlistGroups: [DJPlaylistGroup] {
        let inside = Dictionary(grouping: playlistURLs) { shelf.group(of: $0) }
        return shelf.groups(of: playlistURLs).map { .init(name: $0, lists: byName(inside[$0] ?? [])) }
    }

    /// Playlists in no folder, by name.
    var loosePlaylists: [URL] { byName(playlistURLs.filter { shelf.group(of: $0) == nil }) }

    func playlists(in group: String) -> [URL] { byName(playlistURLs.filter { shelf.group(of: $0) == group }) }

    /// One playlist after the other, each song once.
    func tracks(in group: String) -> [URL] {
        var seen = Set<URL>()
        return playlists(in: group).flatMap { folders[$0] ?? [] }.filter { seen.insert($0).inserted }
    }

    fileprivate func makeGroup(_ name: String, _ new: DJNewList) throws {
        if let old = new.old { _ = try renameGroup(old, name); return }
        let group = try shelf.makeGroup(name)
        objectWillChange.send()
        if let list = new.list { shelf.put([list], in: group) } else { open(.group(group)) }
    }

    func renameGroup(_ old: String, _ name: String) throws -> String {
        let name = try shelf.renameGroup(old, name)
        objectWillChange.send()
        if source == .group(old) { source = .group(name) }
        return name
    }

    func put(_ lists: [URL], in group: String?) {
        shelf.put(lists, in: group)
        objectWillChange.send()
    }

    /// The playlists stay in the menu, and one click puts them back.
    func removeGroup(_ group: String) {
        let lists = playlists(in: group)
        shelf.removeGroup(group)
        objectWillChange.send()
        if source == .group(group) { source = .all }
        importFeedback = String(localized: "“\(group)” is gone, its playlists stay")
        takeBack = { [weak self] in
            guard let self, let name = try? self.shelf.makeGroup(group) else { return }
            self.put(lists, in: name)
            self.importFeedback = nil
        }
    }
}

/// Asks only for the name.
struct DJNewListSheet: View {
    let new: DJNewList
    /// Where a folder would go.
    let place: URL
    let make: (String) -> String?
    let done: () -> Void
    @ObservedObject private var cloud = DJCloudCopy.shared
    @State private var name = ""
    @State private var problem: String?
    @FocusState private var focused: Bool

    private func save() {
        problem = make(name)
        if problem == nil { done() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(new.old != nil ? new.kind == .playlist ? "Rename playlist" : "Rename folder" : new.kind == .set ? "New set" : new.kind == .playlist ? "New playlist" : new.kind == .group ? "New playlist folder" : "New folder").font(.system(size: 13, weight: .semibold))
            TextField("Name", text: $name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(save)
            if new.kind == .playlist, new.old == nil, problem == nil {
                Label(cloud.reaches ? "Goes to your cloud account" : "Stays in Mocawave until you use the cloud, in Settings", systemImage: cloud.reaches ? "icloud" : "icloud.slash")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            if new.kind == .folder, problem == nil {
                Label("On your Mac, in “\(place.lastPathComponent)”", systemImage: "folder").font(.system(size: 11)).foregroundStyle(.secondary).tip(place.path)
            }
            if let problem { Text(problem).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Spacer()
                Button("Cancel", action: done).keyboardShortcut(.cancelAction)
                Button(new.old == nil ? "Create" : "Rename", action: save).keyboardShortcut(.defaultAction).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(16).frame(width: 300)
        .onAppear { name = new.old ?? ""; focused = true }
    }
}
