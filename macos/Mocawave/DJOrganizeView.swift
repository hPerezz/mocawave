import SwiftUI

/// What the artist has, and a place for it: folders and playlists on the left, their songs on the right. One button makes them.
struct DJOrganizeView: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var organizer: DJOrganizing
    @ObservedObject var signals: DJSignalQueue
    @ObservedObject var player: AudioPlayerViewModel
    let play: (URL) -> Void
    @State private var open: String?
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot

    private var lists: [DJOrganizer.List] { organizer.lists }
    private var current: DJOrganizer.List? { lists.first { $0.id == open } ?? lists.first }
    private var most: Int { lists.map(\.tracks.count).max() ?? 1 }

    var body: some View {
        Group {
            if session.allTracks.isEmpty {
                note("square.stack.3d.up", "Drop all your music here", "Folders, disks, loose songs, however they are. Mocawave puts them in order and leaves the files where they are.")
            } else if !organizer.ready {
                DJRowsSkeleton()
            } else { page }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var page: some View {
        VStack(spacing: 0) {
            overview
            Divider()
            HStack {
                Picker("Organize by", selection: $organizer.way) {
                    Text("Catalog").tag(DJOrganizer.Way.catalog)
                    Text("Ideas").tag(DJOrganizer.Way.ideas)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if organizer.way == .ideas { ideas } else {
                    Toggle("New music goes in by itself", isOn: $organizer.follows).toggleStyle(.switch).controlSize(.mini).font(.system(size: 12))
                        .help("Into the playlists you made on this page, as soon as Mocawave knows what each song is. You can undo it.")
                }
            }
            .padding(.horizontal, 18).frame(height: 44)
            Divider()
            if lists.isEmpty { nothing } else {
                HStack(spacing: 0) {
                    proposal.frame(width: 330)
                    Divider()
                    songs
                }
                footer
            }
        }
    }

    // MARK: What there is

    private var overview: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(session.allTracks.count) songs from \(session.diskFolders.count) sources").font(.system(size: 20, weight: .semibold))
                if !organizer.genres.isEmpty {
                    Text("Mostly \(ListFormatter.localizedString(byJoining: organizer.genres.prefix(3).map(\.name)))").foregroundStyle(.secondary)
                }
            }
            if !organizer.insights.isEmpty {
                HStack(spacing: 8) { ForEach(organizer.insights) { card($0) } }
            }
            let left = session.queue.pending.count
            if left > 0 {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Reading \(left) more. They join the proposal by themselves.").foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 14)
    }

    private func card(_ insight: DJOrganizing.Insight) -> some View {
        Button { session.open(.insight(insight.id)) } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "\(insight.tracks.count)").font(.system(size: 18, weight: .semibold)).monospacedDigit()
                HStack(spacing: 4) {
                    Image(systemName: insight.icon).font(.system(size: 9, weight: .semibold))
                    Text(verbatim: insight.title).lineLimit(1).minimumScaleFactor(0.85)
                }
                .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: 190, alignment: .leading)
            .background(Color.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
            .contentShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .disabled(insight.tracks.isEmpty)
        .help("See these songs")
        .accessibilityElement(children: .combine)
    }

    // MARK: The proposal

    private var folders: [(name: String?, lists: [DJOrganizer.List])] {
        var order: [String?] = []
        for list in lists where !order.contains(list.folder) { order.append(list.folder) }
        return order.map { name in (name, lists.filter { $0.folder == name }) }
    }

    private var proposal: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 1) {
                ForEach(folders, id: \.name) { folder in
                    if let name = folder.name { folderLine(name, folder.lists) } else if folders.count > 1 { Color.clear.frame(height: 10) }
                    ForEach(folder.lists) { line($0, deep: folder.name != nil) }
                }
            }
            .padding(10)
        }
    }

    private func folderLine(_ name: String, _ lists: [DJOrganizer.List]) -> some View {
        let on = lists.contains(where: organizer.isOn)
        return HStack(spacing: 8) {
            check(on, name) { lists.forEach { organizer.turn($0, !on) } }
            Image(systemName: "folder.fill").foregroundStyle(.secondary).frame(width: 18)
            Text(verbatim: name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 4)
            Text(verbatim: "\(lists.reduce(0) { $0 + $1.tracks.count })").monospacedDigit().foregroundStyle(.secondary)
        }
        .font(.system(size: 12)).padding(.horizontal, 8).padding(.top, 6).frame(height: 34)
    }

    private func line(_ list: DJOrganizer.List, deep: Bool) -> some View {
        let on = organizer.isOn(list), here = current?.id == list.id, count = organizer.tracks(list).count
        return HStack(spacing: 8) {
            check(on, list.name) { organizer.turn(list, !on) }
            Button { open = list.id } label: {
                HStack(spacing: 8) {
                    Image(systemName: list.review ? "questionmark.circle" : "music.note.list").foregroundStyle(.secondary).frame(width: 18)
                    Text(verbatim: list.name).lineLimit(1).help(list.why ?? list.name)
                    Spacer(minLength: 4)
                    Capsule().fill(Color.ink.opacity(0.22)).frame(width: max(3, 44 * CGFloat(count) / CGFloat(most)), height: 4).accessibilityHidden(true)
                    // A plus says the playlist is already there.
                    Text(verbatim: (list.into == nil ? "" : "+") + "\(count)").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(here ? .isSelected : [])
        }
        .font(.system(size: 13)).opacity(on ? 1 : 0.5)
        .padding(.leading, deep ? 26 : 8).padding(.trailing, 8).frame(height: 30)
        .background(here ? Color.primary.opacity(0.11) : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    private func check(_ on: Bool, _ name: String, turn: @escaping () -> Void) -> some View {
        Button(action: turn) {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 14)).foregroundStyle(on ? Color.accentColor : .secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(Text(verbatim: name)).accessibilityValue(on ? "On" : "Off")
    }

    // MARK: Its songs

    @ViewBuilder private var songs: some View {
        if let list = current {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(organizer.tracks(list), id: \.self) { DJOrganizeSong(session: session, player: player, url: $0, notation: notation, play: play) { organizer.leaveOut($0, of: list) } }
                }
                .padding(.vertical, 6)
            }
            .id(organizer.way.rawValue + list.id)
        }
    }

    // MARK: Making it

    private var footer: some View {
        let picked = organizer.picked, songs = Set(picked.flatMap(\.tracks)).count, new = picked.filter { $0.into == nil }.count
        return DJTableFooter(summary: String(localized: "\(songs) songs in \(picked.count) playlists")) {
            Text("The files stay where they are").font(.system(size: 12)).foregroundStyle(.secondary)
            Button(new == 0 ? "Add to Playlists" : "Create Playlists") {
                withAnimation(MocaMotion.state) { _ = session.organize(picked) }
                open = nil
            }
            .keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
        }
    }

    @ViewBuilder private var nothing: some View {
        if organizer.way == .ideas {
            note("sparkles", "No ideas yet", "Ask Moca here, or ask the chat connected to Mocawave for folders the way you want them. They show up in this page before anything is made.")
        } else {
            note("checkmark.circle", "Everything is in its place", "Make a set by combining playlists of the catalog: open one and click Make Set.")
        }
    }

    /// Moca reads titles, tags and tempo, and thinks of folders.
    @ViewBuilder private var ideas: some View {
        if let sorting = signals.sorting {
            if let problem = sorting.problem {
                Text(problem).font(.system(size: 12)).foregroundStyle(.orange).lineLimit(2)
                Button("Dismiss") { signals.cancelSort() }.controlSize(.small)
            } else {
                DJWorking(since: sorting.since, step: sorting.step).font(.system(size: 12))
                Button("Stop") { signals.cancelSort() }.controlSize(.small)
            }
        } else {
            Button("Ask Moca for Ideas") {
                organizer.asked = nil
                signals.sort(session.allTracks.filter { session.queue.results[$0] != nil }, metadata: session.queue.results)
            }
            .controlSize(.small).disabled(!session.queue.pending.isEmpty)
            .help("Moca reads titles, tags, BPM and folder names. The audio stays on this Mac.")
        }
    }

    private func note(_ icon: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 35, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
        }
        .padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A song the playlist would get: hear it, or leave it out.
private struct DJOrganizeSong: View {
    let session: DJBrowserSession
    @ObservedObject var player: AudioPlayerViewModel
    let url: URL
    let notation: KeyNotation
    let play: (URL) -> Void
    let leaveOut: (URL) -> Void
    @State private var hovering = false

    var body: some View {
        let info = session.queue.results[url], name = DJTrackName(url, title: info?.title, artist: info?.artist)
        HStack(spacing: 10) {
            DJReplacePlay(player: player, url: url, title: name.title, play: play)
            DJAlbumCover(url: url, size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(name.title).lineLimit(1)
                Text(name.artist ?? "").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(info?.bpm.map(String.init) ?? "—").monospacedDigit().foregroundStyle(.secondary).frame(width: 32, alignment: .trailing)
            Text(info?.key.map { notation.text($0) } ?? "—").foregroundStyle(.secondary).frame(width: 36, alignment: .trailing)
            Button { leaveOut(url) } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 22).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).opacity(hovering ? 1 : 0)
                .help("Leave this song out").accessibilityLabel("Leave this song out")
        }
        .font(.system(size: 13)).padding(.horizontal, 14).frame(height: 40)
        .background(hovering ? Color.primary.opacity(0.05) : .clear)
        .onHover { hovering = $0 }
    }
}

/// Shows one genre of the library, picked from the shelves they stand on.
struct DJGenreFilter: View {
    @ObservedObject var session: DJBrowserSession
    let shown: String?

    private var shelves: [(name: String, genres: [DJSearch.Summary.Count])] {
        let counts = DJSearch.counts(session.allTracks.flatMap { session.signals.tags($0, session.queue.results[$0]).genres })
        var order: [String] = []
        for genre in counts where !order.contains(DJOrganizer.shelf(genre.name)) { order.append(DJOrganizer.shelf(genre.name)) }
        return order.map { shelf in (shelf, counts.filter { DJOrganizer.shelf($0.name) == shelf }) }
    }

    var body: some View {
        Menu {
            Button("All Genres") { session.source = .all }.disabled(shown == nil)
            ForEach(shelves, id: \.name) { shelf in
                Section(shelf.name) {
                    ForEach(shelf.genres, id: \.name) { genre in
                        Button((genre.name == shown ? "✓ " : "") + "\(genre.name)  \(genre.count)") { session.source = .tag(genre.name) }
                    }
                }
            }
        } label: { Text(verbatim: shown ?? String(localized: "Genre")) }
            .menuStyle(.borderlessButton).font(.system(size: 12)).fixedSize()
            .padding(.horizontal, 10).frame(height: 24)
            .background(Color.ink.opacity(shown == nil ? 0.07 : 0.18), in: Capsule())
            .overlay(Capsule().strokeBorder(Color.ink.opacity(shown == nil ? 0.08 : 0.25)))
            .accessibilityLabel("Genre").accessibilityValue(Text(verbatim: shown ?? ""))
    }
}
