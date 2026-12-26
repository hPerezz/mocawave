import AppKit
import SwiftUI

private extension Int { var inBytes: String { ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .file) } }

extension DJBrowserSession {
    /// Asks macOS to let the app read a disk, or any folder, such as the one of a cloud drive.
    func openDisk(_ disk: DJDisk?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = disk.map { URL(fileURLWithPath: $0.root, isDirectory: true) }
        panel.message = disk.map { String(localized: "Click Allow to look through “\($0.name)”. Mocawave only reads it.") } ?? String(localized: "Choose a disk or folder to look through. Mocawave only reads it.")
        panel.prompt = String(localized: "Allow")
        guard panel.runModal() == .OK, let url = panel.url?.standardizedFileURL else { return }
        do {
            try disks.grant(url)
            open(.disk(url.path))
        } catch { importFeedback = error.localizedDescription }
    }

    /// Brings a folder of a disk into the library. Answers how many tracks it holds.
    @discardableResult func takeFolder(_ path: String) async throws -> Int {
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        try folderStore.remember(url)
        if folders[url] == nil { folders[url] = [] }
        scanning.insert(url)
        do {
            let found = try await Task.detached(priority: .utility) { try DJBrowserView.audioFiles(in: url) }.value
            finishScan(folder: url, tracks: playlistOrder.restore(folder: url, scanned: found), playlists: [])
            importFeedback = String(localized: "\(found.count) tracks from “\(url.lastPathComponent)” are in the library")
            return found.count
        } catch {
            failScan(folder: url)
            throw error
        }
    }

    func holds(_ path: String) -> Bool { folders.keys.contains { !playlistURLs.contains($0) && (path == $0.path || path.hasPrefix($0.path + "/")) } }

    /// What the library and rekordbox have, to tell the same song in two places.
    func compareDisks() {
        disks.compare(library: allTracks.map { .init(path: $0.path, title: queue.results[$0]?.title, artist: queue.results[$0]?.artist) } + copies.keys.map { .init(path: $0.path, title: nil, artist: nil) },
                      rekordbox: rekordbox.book.map { book in book.tracks.values.map { .init(path: $0.path, title: $0.title, artist: $0.artist) } } ?? [])
    }

    /// Changes when there is something new to compare.
    var disksStamp: [Int] { [allTracks.count, queue.results.count, rekordbox.book?.tracks.count ?? 0] + disks.indexes.sorted { $0.key < $1.key }.map(\.value.songs.count) }
}

/// The disks in the left menu: the ones plugged in, and the ones that were.
struct DJDiskSection: View {
    @ObservedObject var disks: DJDisks
    let selected: String?
    let open: (DJDisk) -> Void
    let add: () -> Void
    @AppStorage("DJSidebar.disks") private var showsDisks = true

    var body: some View {
        DJSidebarSection(title: "Disks", open: $showsDisks) {
            Button(action: add) { Image(systemName: "plus").frame(width: 20, height: 18).contentShape(Rectangle()) }
                .buttonStyle(.plain).help("Look through another folder, such as the one of a cloud drive").accessibilityLabel("Look through another folder")
        }
        if showsDisks {
            VStack(alignment: .leading, spacing: 1) { ForEach(disks.disks, content: row) }
        }
    }

    private func row(_ disk: DJDisk) -> some View {
        let count = disks.indexes[disk.root]?.songs.count
        return DJSidebarRow(title: disk.name, icon: disk.icon, tint: .secondary, count: count.map { $0.formatted() }, selected: disks.isInside(selected, disk),
                            working: disks.reading.contains(disk.root) && count == nil) { open(disk) }
            .opacity(disk.connected ? 1 : 0.5)
            .help(!disk.connected ? Text("Not connected. You still see what is on it.") : disk.free.map { Text("\(disk.name) · \($0.inBytes) free") } ?? Text(verbatim: disk.name))
            .contextMenu {
                if disk.granted {
                    Button("Read Again") { disks.readAgain(disk) }.disabled(!disk.connected || disks.reading.contains(disk.root))
                    Button(disk.connected ? "Stop Looking Through It" : "Forget This Disk") { disks.forget(disk) }
                }
            }
    }
}

extension DJDisks {
    func isInside(_ path: String?, _ disk: DJDisk) -> Bool { path.map { self.disk(holding: $0)?.root == disk.root } ?? false }
}

/// A disk by its folders, or all its music in one list. Nothing enters the library or is analyzed before the artist asks.
struct DJDiskView<Menu: View>: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var disks: DJDisks
    let path: String
    let playing: URL?
    let play: (URL) -> Void
    let carry: (URL) -> NSItemProvider
    @ViewBuilder let menu: (URL) -> Menu
    @AppStorage("DJDisk.allTracks") private var flat = false
    @State private var onlyNew = false
    @State private var asking: String?
    /// What the page lists, and what of it the library does not have. A whole disk is too long to look through at every change.
    @State private var all: [DJDiskIndex.Song] = []
    @State private var fresh: [DJDiskIndex.Song] = []

    private var disk: DJDisk? { disks.disk(holding: path) }

    var body: some View {
        Group {
            if let disk, disk.granted {
                if let index = disks.indexes[disk.root] { page(disk, index) }
                else if disks.failed.contains(disk.root) || !disk.connected {
                    note(disk.icon, disk.connected ? "Could not read this disk" : "This disk is not connected", "Plug it in and try again.") {
                        Button("Try Again") { disks.refresh() }
                    }
                } else { DJRowsSkeleton() }
            } else if let disk {
                note("externaldrive.badge.questionmark", "See what is on “\(disk.name)”", "Mocawave only reads the disk. Nothing enters the library or is analyzed until you choose it.") {
                    Button("Open Disk…") { session.openDisk(disk) }.keyboardShortcut(.defaultAction)
                }
            } else {
                note("externaldrive.badge.xmark", "This disk is not connected", "Plug it in and try again.") { EmptyView() }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: session.disksStamp) { session.compareDisks() }
        .confirmationDialog("Add \(asking.flatMap { disks.index(holding: $0)?.folders[$0]?.count } ?? 0) tracks to the library?", isPresented: Binding(get: { asking != nil }, set: { if !$0 { asking = nil } }), presenting: asking) { folder in
            Button("Add to Library") { take(folder) }
        } message: { _ in Text("Each one goes to the analysis queue. The files stay on the disk.") }
    }

    private func note<Action: View>(_ icon: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey, @ViewBuilder action: () -> Action) -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 35, weight: .light)).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(text).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            action()
        }
        .padding(24)
    }

    private func page(_ disk: DJDisk, _ index: DJDiskIndex) -> some View {
        let here = index.folders[path] ?? .init(), songs = onlyNew ? fresh : all
        return VStack(spacing: 0) {
            HStack(spacing: 6) {
                crumbs(disk)
                Spacer(minLength: 12)
                if disks.reading.contains(disk.root) { ProgressView().controlSize(.small) }
                DJFilterChip(title: "Not in the library", icon: "circle.dashed", count: fresh.count, on: onlyNew, filled: false) { onlyNew.toggle() }
                    .help("Show only songs the library does not have, in any folder or format")
                Picker("View", selection: $flat) {
                    Image(systemName: "folder").tag(false).help("By folder")
                    Image(systemName: "list.bullet").tag(true).help("All tracks in here, each song once")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(.horizontal, 18).frame(height: 36)
            Divider()
            if here.count == 0 {
                note("music.note.list", "No music here", "Only folders with music show up.") { EmptyView() }.frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if !flat {
                            ForEach(here.folders, id: \.self) { folder in
                                DJDiskFolderRow(name: (folder as NSString).lastPathComponent, count: index.folders[folder]?.count ?? 0, inLibrary: session.holds(folder), canAdd: disk.connected,
                                                add: { ask(folder) }) { session.open(.disk(folder)) }
                            }
                        }
                        ForEach(songs) { song in row(song, connected: disk.connected) }
                        if songs.isEmpty, onlyNew, !all.isEmpty {
                            Text("The library already has every song in here.").foregroundStyle(.secondary).padding(.vertical, 24)
                        }
                    }
                    .background(DJScrollKeeper(places: session.places, key: [AnyHashable("disk"), AnyHashable(path), AnyHashable(flat)]))
                }
            }
            DJTableFooter(summary: [String(localized: "\(here.count) tracks"), disk.connected ? disk.free.map { String(localized: "\($0.inBytes) free") } : String(localized: "Not connected")].compactMap { $0 }.joined(separator: " · ")) {
                if session.holds(path) {
                    Label("In the library", systemImage: "checkmark").font(.system(size: 12)).foregroundStyle(.secondary)
                } else if here.count > 0 {
                    Button { ask(path) } label: { Label("Add Folder to Library", systemImage: "plus") }.disabled(!disk.connected)
                }
            }
        }
        .task(id: [flat ? 1 : 0, index.songs.count, disks.owned.count]) {
            all = flat ? index.all(under: path) : index.songs(in: path)
            fresh = all.filter { !disks.owns($0) }
        }
    }

    private func row(_ song: DJDiskIndex.Song, connected: Bool) -> some View {
        DJDiskSongRow(song: song, inLibrary: disks.owns(song), others: disks.others(song), playing: playing == song.url, connected: connected, disk: nil, add: { add(song) }, play: { play(song.url) })
            .onDrag { carry(song.url) } preview: { DJCarriedLabel(title: song.title) }
            .contextMenu { if connected { menu(song.url) } }
    }

    private func add(_ song: DJDiskIndex.Song) { session.keep(song.url) }

    /// The way down to this folder. Each step goes back to it.
    private func crumbs(_ disk: DJDisk) -> some View {
        let parts = path.dropFirst(disk.root.count).split(separator: "/").map(String.init)
        return HStack(spacing: 4) {
            crumb(disk.name, disk.root, icon: disk.icon, last: parts.isEmpty)
            ForEach(Array(parts.enumerated()), id: \.offset) { at, name in
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                crumb(name, disk.root + "/" + parts[...at].joined(separator: "/"), icon: nil, last: at == parts.count - 1)
            }
        }
        .font(.system(size: 12)).lineLimit(1)
    }

    private func crumb(_ name: String, _ target: String, icon: String?, last: Bool) -> some View {
        Button { session.open(.disk(target)) } label: {
            HStack(spacing: 5) {
                if let icon { Image(systemName: icon).font(.system(size: 11)) }
                Text(verbatim: name).truncationMode(.middle)
            }
            .foregroundStyle(last ? .primary : .secondary).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(last).layoutPriority(last ? 1 : 0)
    }

    /// A whole disk is a lot to analyze, so a big folder is asked about first.
    private func ask(_ folder: String) {
        if disks.index(holding: folder)?.folders[folder]?.count ?? 0 > 200 { asking = folder } else { take(folder) }
    }

    private func take(_ folder: String) {
        Task { do { try await session.takeFolder(folder) } catch { session.importFeedback = error.localizedDescription } }
    }
}

private struct DJDiskFolderRow: View {
    let name: String
    let count: Int
    let inLibrary, canAdd: Bool
    let add, open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "folder.fill").font(.system(size: 14)).foregroundStyle(.secondary).frame(width: 24)
            Text(verbatim: name).lineLimit(1)
            Spacer(minLength: 8)
            if inLibrary {
                Image(systemName: "checkmark").foregroundStyle(.secondary).help("In the library")
            } else if hovering, canAdd {
                Button(action: add) { Image(systemName: "plus.circle").contentShape(Rectangle()) }.buttonStyle(.plain).help("Add Folder to Library").accessibilityLabel("Add Folder to Library")
            }
            Text(verbatim: count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 18).frame(height: DJBrowserTrackRow.height)
        .background(Color.ink.opacity(hovering ? 0.05 : 0)).contentShape(Rectangle())
        .overlay(alignment: .bottom) { Divider().opacity(0.3) }
        .onTapGesture(perform: open).onHover { hovering = $0 }
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isButton).accessibilityAction { open() }
    }
}

/// A song on a disk: its name, where else it is, and a way to bring it in.
struct DJDiskSongRow: View {
    let song: DJDiskIndex.Song
    let inLibrary: Bool
    let others: [String]
    let playing, connected: Bool
    /// Told when the row is away from its disk's page.
    let disk: String?
    let add, play: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 9) {
                Button(action: play) {
                    Image(systemName: playing ? "speaker.wave.2.fill" : hovering && connected ? "play.fill" : "music.note").font(.system(size: 12))
                        .foregroundStyle(playing ? Color.accentColor : .secondary).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).disabled(!connected).accessibilityLabel("Play")
                Text(verbatim: song.title).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: song.artist ?? "—").foregroundStyle(song.artist == nil ? .secondary : .primary).lineLimit(1).frame(width: DJColumns.artist, alignment: .leading)
            HStack(spacing: 4) {
                ForEach(([disk].compactMap { $0 } + others).prefix(3), id: \.self) { name in
                    Text(verbatim: name).font(.system(size: 10, weight: .medium)).lineLimit(1).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).frame(height: 17).background(Color.ink.opacity(0.08), in: Capsule())
                }
            }
            .frame(width: 168, alignment: .leading)
            .help(others.isEmpty ? Text(verbatim: "") : Text("Also on \(others.joined(separator: ", "))"))
            Text(verbatim: song.url.pathExtension.uppercased() + " · " + song.size.inBytes)
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1).frame(width: 96, alignment: .trailing)
            Group {
                if inLibrary { Image(systemName: "checkmark").foregroundStyle(.secondary).help("The library has this song") }
                else { Button(action: add) { Image(systemName: "plus.circle").contentShape(Rectangle()) }.buttonStyle(.plain).disabled(!connected).opacity(hovering ? 1 : 0.45).help("Add to Library").accessibilityLabel("Add to Library") }
            }
            .frame(width: 20)
        }
        .font(.system(size: 13))
        .opacity(connected ? 1 : 0.55)
        .padding(.horizontal, 18).frame(height: DJBrowserTrackRow.height)
        .background(Color.ink.opacity(playing ? 0.09 : hovering ? 0.05 : 0)).contentShape(Rectangle())
        .overlay(alignment: .bottom) { Divider().opacity(0.3) }
        .onTapGesture(count: 2) { if connected { play() } }.onHover { hovering = $0 }
        .help(Text(verbatim: song.url.path))
        .accessibilityElement(children: .contain)
    }
}
