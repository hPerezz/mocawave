import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DJBrowserSession: ObservableObject {
    nonisolated deinit {}

    enum Source: Hashable {
        case all
        case favorites
        case opened
        case pending
        case folder(URL)
        case liveSet(UUID)
        case smart(UUID)
        case tag(String)
        case rekordbox(String)
    }

    let folderStore = DJFolderStore()
    let fileStore = DJFolderStore(storageKey: "DJFileStore.bookmarks.v1", directories: false)
    let playlistStore = DJFolderStore(storageKey: "DJPlaylistStore.bookmarks.v1", directories: false)
    private var explicitPlaylists = Set<URL>()
    private var discoveredPlaylists: [URL: Set<URL>] = [:]
    @Published private(set) var playlistURLs = Set<URL>()
    @Published private(set) var playlistStatus: [URL: String] = [:]
    @Published var importFeedback: String?
    @Published var importsInProgress = 0
    let playlistOrder = DJPlaylistOrder()
    let shelf = DJPlaylistShelf()
    let queue = DJAnalysisQueue()
    let waveformQueue = DJWaveformQueue()
    let grooves = DJGrooveQueue()
    let signals = DJSignalQueue()
    let names = DJTrackNames()
    let sets = DJLiveSetStore()
    let places = DJScrollPlaces()
    private(set) lazy var rekordbox = DJRekordboxLibrary(directory: queue.cacheDirectory.deletingLastPathComponent())
    /// The player keeps its small size while Replace is open, so the panel does not move when a track plays.
    @Published var holdsPlayer = false
    /// The track the artist came back from the player with, while a set may want it.
    @Published private(set) var offer: URL?
    private var dismissedOffer: URL?
    /// A track the set list should bring into view.
    @Published var reveal: URL?
    /// A track the set list shows in the place it would take, before it is there.
    @Published var preview: DJPlacePreview?
    /// The list still has to scroll to that place.
    @Published var revealsPreview = false

    func offer(_ url: URL?) { offer = url == dismissedOffer ? nil : url }
    func dismissOffer() { dismissedOffer = offer; offer = nil; preview = nil }

    /// The track whose comment is being written, from a menu.
    @Published var commenting: URL?
    /// The track being connected to others, and the set or playlist being named.
    @Published var linking: URL?
    @Published var making: DJNewList?

    /// Moments folded in the set list, kept while the app is open.
    @Published var foldedMoments: Set<UUID> = []
    private var queueObservation: AnyCancellable?
    private var signalObservation: AnyCancellable?
    private var rekordboxObservation: AnyCancellable?
    private var restored = false
    @Published var bookmarkError = false

    init() {
        queueObservation = queue.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        signalObservation = signals.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        rekordboxObservation = rekordbox.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        shelf.onArrival = { [weak self] in self?.refreshPlaylists() }
    }

    /// Asks for the tags of everything in the library, a track at a time in the background.
    func tagLibrary() {
        let read = allTracks.filter { queue.results[$0] != nil }
        signals.request(read, shapes: false) { queue.results[$0]?.bpm }
        signals.hearLibrary(allTracks, metadata: queue.results)
    }

    /// Four and five stars, the best first.
    var favorites: [URL] {
        let stars = signals.opinions
        return allTracks.filter { stars[$0.path]?.isFavorite == true }.enumerated()
            .sorted { (stars[$1.element.path]!.stars!, $0.offset) < (stars[$0.element.path]!.stars!, $1.offset) }.map(\.element)
    }

    func tracks(tagged tag: String) -> [URL] { allTracks.filter { signals.tags($0, queue.results[$0]).all.contains(tag) } }

    func restoreFolders() -> [URL] {
        guard !restored else { return [] }
        restored = true
        let urls = folderStore.restore()
        importedURLs.formUnion(fileStore.restore().map(\.standardizedFileURL))
        explicitPlaylists = Set(playlistStore.restore().map(\.standardizedFileURL))
        refreshPlaylists()
        queue.enqueue(Array(importedURLs))
        objectWillChange.send()
        return urls
    }

    private var openURLs = Set<URL>()
    private var importedURLs = Set<URL>()

    func importFile(_ original: URL) throws -> Bool {
        let url = original.standardizedFileURL
        try fileStore.remember(original)
        let inserted = importedURLs.insert(url).inserted
        return inserted && !collectionURLs.contains(url)
    }

    /// A song opened from the Finder stays in the library once a set uses it.
    func keep(_ original: URL) {
        let url = original.standardizedFileURL
        guard !importedURLs.contains(url), !folders.values.contains(where: { $0.contains(url) }) else { return }
        _ = try? importFile(original)
        finishFileBatch()
    }

    func finishFileBatch() {
        rebuildCollection(from: folders)
        queue.enqueue(Array(importedURLs))
    }
    func importPlaylist(_ original: URL) throws -> Bool {
        try playlistStore.remember(original)
        let url = original.standardizedFileURL
        let inserted = !playlistURLs.contains(url)
        explicitPlaylists.insert(url)
        return inserted
    }

    func addToPlaylist(_ tracks: [URL], _ playlist: URL) {
        tracks.forEach(keep)
        shelf.add(tracks, to: playlist)
        refreshPlaylists()
    }

    func makePlaylist(_ name: String, _ tracks: [URL]) throws -> URL {
        tracks.forEach(keep)
        let playlist = try shelf.make(name, tracks)
        refreshPlaylists()
        return playlist
    }

    func removeFromPlaylist(_ track: URL, _ playlist: URL) {
        shelf.remove(track, from: playlist)
        refreshPlaylists()
    }

    func discardPlaylist(_ playlist: URL) {
        shelf.discard(playlist)
        refreshPlaylists()
        if case .folder(let open) = source, open == playlist, !playlistURLs.contains(playlist) { source = .all }
    }

    func finishScan(folder: URL, tracks: [URL], playlists: [URL]) {
        let previousPlaylists = discoveredPlaylists[folder] ?? []
        var updatedFolders = folders
        updatedFolders[folder] = tracks
        discoveredPlaylists[folder] = Set(playlists)
        scanning.remove(folder)
        scanFailures.remove(folder)
        queue.enqueue(tracks, refreshActive: true)
        waveformQueue.refreshVisible(in: tracks)
        refreshPlaylists(in: updatedFolders)
        if case .folder(let selected) = source, previousPlaylists.contains(selected), !playlistURLs.contains(selected) {
            source = .folder(folder)
            selection = nil
        } else if let selection {
            switch source {
            case .folder(let selected):
                if !(folders[selected] ?? []).contains(selection) { self.selection = nil }
            case .all:
                if !allTracks.contains(selection) { self.selection = nil }
            case .favorites:
                if !favorites.contains(selection) { self.selection = nil }
            case .opened, .pending, .liveSet, .smart, .tag, .rekordbox: break
            }
        }
    }

    func failScan(folder: URL) {
        scanning.remove(folder)
        scanFailures.insert(folder)
    }

    func refreshPlaylists() {
        refreshPlaylists(in: folders)
    }

    private func refreshPlaylists(in snapshot: [URL: [URL]]) {
        var updatedFolders = snapshot
        let current = explicitPlaylists.union(discoveredPlaylists.values.flatMap { $0 }).union(shelf.playlists)
        let previous = playlistURLs
        for removed in previous.subtracting(current) {
            updatedFolders.removeValue(forKey: removed)
        }
        playlistURLs = current
        rebuildCollection(from: updatedFolders)
        let authorized = DJPlaylistFile.AuthorizedTracks(current.isEmpty ? [] : collectionURLs)
        // The app may read the whole Music folder, so a playlist works before its folder is added.
        let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first
            .map { $0.resolvingSymlinksInPath().path + "/" }
        let reachable: (URL) -> Bool = { url in
            music.map(url.path.hasPrefix) == true && FileManager.default.isReadableFile(atPath: url.path)
        }
        var status: [URL: String] = [:]
        func note(_ playlist: URL, missing: Int, empty: Bool) {
            if missing > 0 { status[playlist] = "\(missing) unavailable \(missing == 1 ? "entry" : "entries")" }
            else if empty { status[playlist] = String(localized: "Empty playlist") }
        }
        for playlist in current {
            if shelf.owns(playlist) {
                let entries = shelf.entries(playlist)
                let tracks = entries.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
                    .filter { collectionURLs.contains($0) || FileManager.default.isReadableFile(atPath: $0.path) }
                queue.enqueue(tracks.filter { !collectionURLs.contains($0) && queue.results[$0] == nil })
                updatedFolders[playlist] = tracks
                note(playlist, missing: entries.count - tracks.count, empty: tracks.isEmpty)
                continue
            }
            do {
                let report = try DJPlaylistFile.readReport(playlist, authorized: authorized, reachable: reachable)
                let listed = Set(report.tracks)
                let tracks = report.tracks + shelf.extras(playlist).filter { !listed.contains($0) && (collectionURLs.contains($0) || FileManager.default.isReadableFile(atPath: $0.path)) }
                queue.enqueue(tracks.filter { !collectionURLs.contains($0) && queue.results[$0] == nil })
                updatedFolders[playlist] = playlistOrder.restore(playlist: playlist, scanned: tracks)
                note(playlist, missing: report.unresolvedCount, empty: tracks.isEmpty)
            } catch {
                updatedFolders[playlist] = []
                status[playlist] = String(localized: "Could not read playlist")
            }
        }
        publishFolders(updatedFolders)
        playlistStatus = status
    }

    func moveTrack(folder: URL, source: URL, target: URL, after: Bool) -> Bool {
        guard let current = folders[folder], source != target,
              current.contains(source), current.contains(target) else { return false }
        if shelf.owns(folder) {
            shelf.move(source, to: target, after: after, in: folder)
            refreshPlaylists()
            return true
        }
        var updatedFolders = folders
        if playlistURLs.contains(folder) {
            updatedFolders[folder] = playlistOrder.move(playlist: folder, tracks: current,
                                                  source: source, target: target, after: after)
        } else {
            updatedFolders[folder] = playlistOrder.move(folder: folder, tracks: current,
                                                  source: source, target: target, after: after)
        }
        publishFolders(updatedFolders)
        return true
    }

    /// The library, each song once. A folder still lists every file in it.
    @Published private(set) var allTracks: [URL] = []
    /// Files that are the same as one already in the library, and which one.
    private(set) var copies: [URL: URL] = [:]
    /// Every file by its path, as the track the library shows for it.
    private var songs: [String: URL] = [:]
    private var comparing: Task<Void, Never>?

    /// The track the library shows for this file.
    func shown(_ url: URL) -> URL { copies[url] ?? url }

    /// The tracks a smart folder holds, whichever copy it was made with.
    func tracks(at paths: [String]) -> [URL] {
        var seen = Set<URL>()
        return paths.compactMap { songs[$0] }.filter { seen.insert($0).inserted }
    }

    /// One line of a rekordbox playlist: a track to play, or one whose file is out of reach.
    enum RekordboxLine: Identifiable {
        case track(URL)
        case missing(String, DJRekordboxBook.Track, DJRekordboxReach)
        var id: AnyHashable {
            switch self {
            case .track(let url): return url
            case .missing(let song, _, _): return song
            }
        }
    }

    func rekordboxLines(_ id: String) -> [RekordboxLine] {
        guard let book = rekordbox.book, let item = rekordbox.playlist(id) else { return [] }
        var seen = Set<URL>()
        return item.tracks.compactMap { song in
            guard let track = book.tracks[song], let reach = rekordbox.reach[song] else { return nil }
            guard reach == .ready else { return .missing(song, track, reach) }
            let url = songs[track.path] ?? URL(fileURLWithPath: track.path).standardizedFileURL
            return seen.insert(url).inserted ? .track(url) : nil
        }
    }

    /// The tracks of a rekordbox playlist that can be played now, in its order.
    func rekordboxTracks(_ id: String) -> [URL] {
        rekordboxLines(id).compactMap { if case .track(let url) = $0 { return url } else { return nil } }
    }

    /// Tempo, key and energy are read only for the playlist the artist opens, not for all of rekordbox.
    func openRekordbox(_ id: String) {
        open(.rekordbox(id))
        readRekordbox(id)
    }

    func readRekordbox(_ id: String) {
        queue.enqueue(rekordboxTracks(id).filter { queue.results[$0] == nil && !queue.failed.contains($0) })
    }

    func updateOpenTracks(_ urls: [URL]) {
        let changed = openURLs != Set(urls)
        openURLs = Set(urls)
        if changed && !playlistURLs.isEmpty { refreshPlaylists() }
        else if changed { rebuildCollection(from: folders) }
        queue.enqueue(urls)
    }

    private var collectionURLs = Set<URL>()
    private var publishingFolders = false

    private func rebuildCollection(from snapshot: [URL: [URL]]) {
        let tracks = openURLs.union(importedURLs).union(snapshot.filter { !playlistURLs.contains($0.key) }.values.flatMap { $0 })
        guard tracks != collectionURLs else { return }
        collectionURLs = tracks
        // What was already known holds until the new files are compared, unless the one shown is gone.
        listTracks(copies: copies.filter { tracks.contains($0.key) && tracks.contains($0.value) })
        comparing?.cancel()
        comparing = Task { [weak self] in
            let search = Task.detached(priority: .userInitiated) { DJCopies.find(in: tracks) }
            let found = await withTaskCancellationHandler { await search.value } onCancel: { search.cancel() }
            guard !Task.isCancelled, let self, found != self.copies else { return }
            self.listTracks(copies: found)
            switch self.source {
            case .all, .smart, .tag: self.selection = self.selection.map(self.shown)
            default: break
            }
        }
    }

    private func listTracks(copies: [URL: URL]) {
        self.copies = copies
        signals.copies = copies
        songs = Dictionary(collectionURLs.map { ($0.path, copies[$0] ?? $0) }, uniquingKeysWith: { first, _ in first })
        allTracks = collectionURLs.filter { copies[$0] == nil }.sorted {
            let comparison = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
            if comparison == .orderedSame { return $0.absoluteString < $1.absoluteString }
            return comparison == .orderedAscending
        }
    }

    private func publishFolders(_ snapshot: [URL: [URL]]) {
        publishingFolders = true
        folders = snapshot
        publishingFolders = false
    }

    @Published var folders: [URL: [URL]] = [:] {
        didSet {
            if !publishingFolders { rebuildCollection(from: folders) }
        }
    }
    @Published var scanning: Set<URL> = []
    @Published private(set) var scanFailures: Set<URL> = []
    @Published var source: Source = .all { didSet { if source != oldValue { leave(Page(source: oldValue, query: query, selection: selection)) } } }
    @Published var query = "" { didSet { if query.isEmpty, !oldValue.isEmpty { leave(Page(source: source, query: oldValue, selection: selection)) } } }
    @Published var selection: URL?
    /// The order picked in each list, while the app is open.
    @Published var sorts: [Source: DJTrackSort] = [:]
    let sorter = DJTrackSorter()

    /// What the library was showing, to come back to it as it was.
    struct Page: Equatable {
        var source: Source
        var query = ""
        var selection: URL?
    }
    @Published private var behind: [Page] = []
    @Published private var ahead: [Page] = []
    /// The page being left. One gesture may set the search and the source more than once: only where it ends counts.
    private var leaving: Page?

    private func leave(_ page: Page) {
        guard leaving == nil else { return }
        leaving = page
        Task { [weak self] in self?.settlePage() }
    }

    /// Clearing a search is not another page; going somewhere else is.
    private func settlePage() {
        guard let page = leaving else { return }
        leaving = nil
        guard page.source != source else { return }
        behind = Array((behind + [page]).suffix(50))
        ahead = []
    }

    /// Shows a page picked by the artist, without the search that was open.
    func open(_ place: Source) {
        query = ""
        source = place
        selection = nil
    }

    /// The nearest page that still exists, for the arrows by the title.
    var previousPage: Page? { behind.last(where: exists) }
    var nextPage: Page? { ahead.last(where: exists) }
    func goBack() { settlePage(); travel(from: \.behind, to: \.ahead) }
    func goForward() { settlePage(); travel(from: \.ahead, to: \.behind) }

    private func travel(from: ReferenceWritableKeyPath<DJBrowserSession, [Page]>, to: ReferenceWritableKeyPath<DJBrowserSession, [Page]>) {
        guard let index = self[keyPath: from].lastIndex(where: exists) else { return }
        let page = self[keyPath: from][index], here = Page(source: source, query: query, selection: selection)
        self[keyPath: from].removeSubrange(index...)
        self[keyPath: to].append(here)
        leaving = here          // the changes below are the journey itself, not a new step
        (source, query, selection) = (page.source, page.query, page.selection)
        leaving = nil
        if case .rekordbox(let id) = source { readRekordbox(id) }
    }

    /// Sets, folders and playlists may be gone, and the page on screen is not a step.
    private func exists(_ page: Page) -> Bool {
        guard page.source != source else { return false }
        switch page.source {
        case .folder(let url): return folders[url] != nil
        case .liveSet(let id): return sets.sets.contains { $0.id == id }
        case .smart(let id): return signals.book.folders.contains { $0.id == id }
        case .rekordbox(let id): return rekordbox.playlist(id) != nil
        default: return true
        }
    }
    @Published var sidebarVisible = true
}

struct DJBrowserView: View {
    @ObservedObject var store: TabStore
    @ObservedObject var session: DJBrowserSession
    let onAnalyze: () -> Void
    @ObservedObject private var liveSets: DJLiveSetStore
    @State private var setToDelete: DJLiveSet?
    @State private var playlistToDelete: URL?
    @State private var setTab: UUID?
    @State private var jumpCount = 0
    /// A jump that will play once its track is ready: skipping again before then must not leave it paused.
    @State private var playsWhenReady = false
    @State private var setName = ""
    @FocusState private var renamingSet: Bool
    @State private var dropTargeted = false
    @AppStorage("DJSidebar.folders") private var showsFolders = true
    @AppStorage("DJSidebar.sets") private var showsSets = true
    @AppStorage("DJSidebar.archived") private var showsArchived = false
    @State private var keyMonitor: Any?
    @State private var clickMonitor: Any?
    @State private var windowRef: NSWindow?
    @FocusState private var searchFocused: Bool
    @State private var draggedTrack: URL?
    @State private var insertion: PlaylistInsertion?
    @State private var lastFound: DJSearchFound?
    /// Not observed here: only the card follows the pointer.
    @State private var peek = DJPeek()

    private var query: String { session.query.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// What the search found, while there is one.
    private var found: DJSearchFound? { query.isEmpty ? nil : lastFound }

    init(store: TabStore, session: DJBrowserSession, onAnalyze: @escaping () -> Void) {
        self.store = store
        self.session = session
        self.onAnalyze = onAnalyze
        liveSets = session.sets
    }

    private var reorderFolder: URL? {
        guard session.query.isEmpty, case .folder(let folder) = session.source,
              !session.scanning.contains(folder) else { return nil }
        return folder
    }

    /// Dragging changes the order of the list itself, so it needs to be the one on screen.
    private var dragFolder: URL? { sort.steps.isEmpty ? reorderFolder : nil }

    private var liveSetID: UUID? {
        if case .liveSet(let id) = session.source { return id }
        return nil
    }

    private var rekordboxID: String? {
        if case .rekordbox(let id) = session.source { return id }
        return nil
    }

    /// Sets and playlists are played in order, so their mixes are worth marking.
    private var showsMixes: Bool {
        switch session.source {
        case .liveSet: return true
        case .folder(let url): return ["m3u", "m3u8"].contains(url.pathExtension.lowercased())
        case .rekordbox: return true
        default: return false
        }
    }

    /// The neighbours of the loaded track in what is on screen, and where they meet it.
    private var around: DJMixPoints {
        guard let url = store.selected.viewModel.loadedURL?.standardizedFileURL else { return DJMixPoints(URL(fileURLWithPath: "/"), order: []) }
        func duration(_ url: URL) -> Double? {
            session.queue.results[url]?.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        }
        if let id = liveSetID, let set = liveSets.sets.first(where: { $0.id == id }) {
            let known = Dictionary(set.order.compactMap { url in duration(url).map { (url, $0) } }, uniquingKeysWith: { first, _ in first })
            return DJMixPoints(url, schedule: DJSetSchedule(set, durations: known, bars: session.signals.bars))
        }
        return showsMixes ? DJMixPoints(url, playlist: tracks, durations: duration, bars: session.signals.bars)
            // Playing from another folder, it is still this song in the library.
            : DJMixPoints(tracks.contains(url) ? url : session.shown(url), order: tracks)
    }

    /// Back and forward keep playing if it was playing, and stay paused if it was not.
    private func go(_ url: URL) {
        session.selection = url
        jump(to: url, at: 0, playing: store.selected.viewModel.isPlaying || playsWhenReady)
    }

    private var libraryTitle: String { title(session.source) }

    private func title(_ source: DJBrowserSession.Source) -> String {
        switch source {
        case .liveSet(let id): return liveSets.sets.first { $0.id == id }?.name ?? "Set"
        case .all: return String(localized: "Library")
        case .favorites: return String(localized: "Favorites")
        case .opened: return String(localized: "Open tracks")
        case .pending: return String(localized: "Metadata queue")
        case .smart(let id): return session.signals.book.folders.first { $0.id == id }?.name ?? "Folder"
        case .tag(let tag): return tag
        case .rekordbox(let id): return session.rekordbox.playlist(id)?.name ?? "rekordbox"
        case .folder(let url):
            return ["m3u", "m3u8"].contains(url.pathExtension.lowercased())
                ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        }
    }

    private var openTracks: [URL] {
        store.tabs.compactMap { $0.viewModel.loadedURL?.standardizedFileURL }
    }

    private var sort: DJTrackSort { session.sorts[session.source] ?? DJTrackSort() }

    /// In the order picked in the columns. Back, forward and the space bar follow it.
    private var tracks: [URL] { ordered(plainTracks, for: "list") }

    private func ordered(_ urls: [URL], for list: String) -> [URL] {
        let sort = sort
        guard !sort.steps.isEmpty else { return urls }
        let known = session.queue.results
        return session.sorter.order(urls.map { url in
            let info = known[url]
            return .init(url: url, title: info?.title, artist: info?.artist, genre: session.signals.style(url, info), key: info?.key, seconds: info?.duration, bpm: info?.bpm)
        }, by: sort, for: list)
    }

    /// In the order of the list itself.
    private var plainTracks: [URL] {
        let urls: Set<URL>
        switch session.source {
        case .all: return session.allTracks
        case .favorites: return session.favorites
        case .opened: urls = Set(openTracks)
        case .pending: return session.queue.pending
        case .folder(let url): return session.folders[url] ?? []
        case .liveSet(let id): return liveSets.sets.first { $0.id == id }?.order ?? []
        case .tag(let tag): return session.tracks(tagged: tag)
        case .rekordbox(let id): return session.rekordboxTracks(id)
        case .smart(let id):
            return session.tracks(at: session.signals.book.folders.first { $0.id == id }?.paths ?? [])
        }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    var body: some View {
        HStack(spacing: 0) {
            if session.sidebarVisible {
                sidebar
                    .padding(.top, 26)
                    .frame(width: 224)
                    // On the line of the window's own buttons.
                    .overlay(alignment: .topTrailing) { sidebarButton.padding(.top, 1).padding(.trailing, 10) }
                Divider()
            }
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    if !session.sidebarVisible { sidebarButton }
                    HStack(spacing: 0) {
                        pageButton("chevron.left", session.previousPage, "[", help: { "Back to \($0)" }, label: "Back", action: session.goBack)
                        pageButton("chevron.right", session.nextPage, "]", help: { "Forward to \($0)" }, label: "Forward", action: session.goForward)
                    }
                    if liveSetID != nil {
                        TextField("Set name", text: $setName).textFieldStyle(.plain)
                            .font(.system(size: 17, weight: .semibold)).focused($renamingSet)
                            .onSubmit { renamingSet = false }
                            .onChange(of: renamingSet) { focused in if !focused { renameSet() } }
                            .help("Click to rename this set")
                    } else {
                        Text(libraryTitle).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    }
                    if !session.sidebarVisible {
                        if session.importsInProgress > 0 {
                            ProgressView().controlSize(.small)
                        } else if let feedback = session.importFeedback {
                            Text(feedback).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    if case .rekordbox(let id) = session.source {
                        Button { makeSet(rekordbox: id) } label: {
                            Label("Make Set", systemImage: "clock.badge.checkmark")
                        }
                        .disabled(tracks.isEmpty)
                        .help("A new set with these tracks, in this order. The playlist in rekordbox stays as it is.")
                    }
                    HStack(spacing: 7) {
                        Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                        TextField("Search everything", text: $session.query).textFieldStyle(.plain)
                            .focused($searchFocused)
                        if !session.query.isEmpty {
                            Button { session.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10).frame(maxWidth: 264, minHeight: 28)
                    .background(Color.ink.opacity(0.09), in: Capsule()).overlay(Capsule().strokeBorder(Color.ink.opacity(0.08)))
                }
                .padding(.leading, session.sidebarVisible ? 16 : 86)
                .padding(.trailing, 18).padding(.vertical, 9)
                .background(WindowDragArea())
                Divider()
                DJBrowserPlayer(vm: store.selected.viewModel, held: session.holdsPlayer, around: around, showsMixes: showsMixes, name: { url in
                    let info = session.queue.results[url]
                    return DJTrackName(url, title: info?.title, artist: info?.artist).title
                }, go: go, onAnalyze: onAnalyze)
                .task(id: [store.selected.viewModel.loadedURL?.standardizedFileURL, around.previous, around.next]) {
                    // A set reads the beats of all its tracks; a playlist only of the ones about to meet.
                    guard showsMixes, liveSetID == nil else { return }
                    let near = [store.selected.viewModel.loadedURL?.standardizedFileURL, around.previous, around.next].compactMap { $0 }
                    session.signals.request(near) { session.queue.results[$0]?.bpm }
                }
                Divider()
                if let url = session.offer, url == store.selected.viewModel.loadedURL?.standardizedFileURL {
                    DJSetOffer(session: session, library: liveSets, vm: store.selected.viewModel, current: liveSetID, newSet: startSet).id(url)
                }
                if let found {
                    DJSearchBand(found: found) { place in
                        searchFocused = false
                        session.open(place)
                    }
                    Divider()
                }
                if let id = liveSetID {
                    DJLiveSetView(session: session, store: store, library: liveSets, signals: session.signals, id: id, found: found,
                                  play: { url, seconds in searchFocused = false; playTrack(url, at: seconds) },
                                  seek: { url, seconds in jump(to: url, at: seconds, playing: store.selected.viewModel.isPlaying) },
                                  analyze: open)
                        .id(id)
                } else {
                    trackList
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: DJSearchInput(query: query, tracks: session.allTracks.count, read: session.queue.results.count, heard: session.signals.heard.count,
                                labels: session.signals.labels.count, opinions: session.signals.opinions, sets: query.isEmpty ? [] : liveSets.sets, links: session.signals.book.links ?? [])) {
            lastFound = query.isEmpty ? nil : session.look(for: query, extra: tracks)
        }
        .configureWindow { window in windowRef = window }
        // Closing a panel hands the keyboard back to the first field, which is the set's name: nobody asked to rename.
        .onReceive(NotificationCenter.default.publisher(for: NSPopover.didCloseNotification)) { _ in
            guard NSApp.currentEvent?.type != .leftMouseDown else { return }
            DispatchQueue.main.async {
                if (windowRef?.firstResponder as? NSTextView)?.isFieldEditor == true { windowRef?.makeFirstResponder(nil) }
            }
        }
        .onAppear {
            installKeyMonitor()
            setName = libraryTitle
            // AppKit hands the first field the keyboard when the browser opens: nobody asked to rename.
            DispatchQueue.main.async {
                if (windowRef?.firstResponder as? NSTextView)?.isFieldEditor == true { windowRef?.makeFirstResponder(nil) }
            }
            addFolders(session.restoreFolders(), remember: false)
            session.updateOpenTracks(openTracks)
            session.offer(store.selected.viewModel.loadedURL?.standardizedFileURL)
            takeIncoming()
            session.signals.checkEars()
            session.tagLibrary()
            session.rekordbox.refreshOnce()
        }
        .onDisappear {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
            if let clickMonitor {
                NSEvent.removeMonitor(clickMonitor)
                self.clickMonitor = nil
            }
        }
        .onChange(of: session.source) { _ in setName = libraryTitle }
        .onChange(of: libraryTitle) { setName = $0 }
        .onChange(of: store.incoming) { _ in takeIncoming() }
        .onChange(of: session.queue.pending.count) { _ in session.tagLibrary() }
        .onChange(of: session.allTracks.count) { _ in session.tagLibrary(); session.rekordbox.check() }
        .onChange(of: session.rekordbox.reach) { _ in if case .rekordbox(let id) = session.source { session.readRekordbox(id) } }
        .sheet(isPresented: Binding(get: { session.commenting != nil }, set: { if !$0 { session.commenting = nil } })) {
            if let url = session.commenting {
                DJCommentEditor(url: url, opinions: session.signals.opinions, opine: { [signals = session.signals] in signals.opine($0, $1) }) { session.commenting = nil }
            }
        }
        .sheet(isPresented: Binding(get: { session.linking != nil }, set: { if !$0 { session.linking = nil } })) {
            if let url = session.linking {
                DJLinkPicker(session: session, signals: session.signals, player: store.selected.viewModel, track: url, play: { playTrack($0) }) { session.linking = nil }.id(url)
            }
        }
        .sheet(isPresented: Binding(get: { session.making != nil }, set: { if !$0 { session.making = nil } })) {
            if let new = session.making { DJNewListSheet(new: new, make: { session.make(new, called: $0) }) { session.making = nil } }
        }
        .confirmationDialog("Delete “\(setToDelete?.name ?? "")”?", isPresented: Binding(
            get: { setToDelete != nil }, set: { if !$0 { setToDelete = nil } }), presenting: setToDelete) { item in
            Button("Delete Set", role: .destructive) {
                if liveSetID == item.id { session.source = .all }
                liveSets.delete(item.id)
            }
        } message: { _ in Text("Only the set goes away. Your music files and exports stay where they are.") }
        .confirmationDialog("Delete “\(playlistToDelete?.deletingPathExtension().lastPathComponent ?? "")”?", isPresented: Binding(
            get: { playlistToDelete != nil }, set: { if !$0 { playlistToDelete = nil } }), presenting: playlistToDelete) { list in
            Button("Delete Playlist", role: .destructive) { session.discardPlaylist(list) }
        } message: { _ in Text("Only the playlist goes away, here and in the cloud. Your music files stay where they are.") }
        .onChange(of: openTracks) { urls in
            session.updateOpenTracks(urls)
        }
        .onChange(of: session.source) { _ in clearPlaylistDrag() }
        .onChange(of: session.query) { _ in clearPlaylistDrag() }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted, perform: handleDrop)
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .padding(4)
                    .allowsHitTesting(false)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Collection")
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 10)
            sourceRow(String(localized: "All tracks"), icon: "music.note.list", count: session.allTracks.count, source: .all)
            let favorites = session.favorites.count
            if favorites > 0 || session.source == .favorites { sourceRow(String(localized: "Favorites"), icon: "star", count: favorites, source: .favorites) }
            if store.usesTabs { sourceRow(String(localized: "Open tracks"), icon: "rectangle.on.rectangle", count: openTracks.count, source: .opened) }
            sourceRow(String(localized: "Analysis queue"), icon: "list.bullet", count: session.queue.pending.count, source: .pending)
            if !session.queue.failed.isEmpty {
                Text("\(session.queue.failed.count) tracks could not be read")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }

            #if MOCA_LIVE_DEV
            if session.queue.localProfileJob != nil {
                ProgressView("Analyzing DJ profile locally…").controlSize(.small)
                    .padding(.horizontal, 10)
            }
            if let status = session.queue.localProfileStatus {
                Text(status).font(.caption).foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }
            #endif
            if !liveSets.sets.isEmpty {
                DJSectionTitle(title: "Sets", open: $showsSets).padding(.horizontal, 10).padding(.top, 16)
                if !showsSets {
                    EmptyView()
                } else if liveSets.current.count + (liveSets.archived.isEmpty ? 0 : 1) + (showsArchived ? liveSets.archived.count : 0) > 5 {
                    ScrollView { setRows.background(DJScrollKeeper(places: session.places, key: "sidebar sets")) }.frame(maxHeight: 190)
                } else { setRows }
            }
            ScrollView {
            VStack(alignment: .leading, spacing: 8) {
            DJSmartFolders(session: session, signals: session.signals) { title, icon, count, source in
                sourceRow(title, icon: icon, count: count, source: source)
            }
            HStack {
                DJSectionTitle(title: "Folders & playlists", open: $showsFolders)
                Button { session.making = .init(kind: .playlist) } label: { Image(systemName: "plus").frame(width: 20, height: 18).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .help("New playlist").accessibilityLabel("New playlist")
            }
            .padding(.horizontal, 10)
            .padding(.top, 16)
            if showsFolders {
            if session.folderStore.unavailableCount > 0 {
                Text("Some saved folders are unavailable. Reconnect them or add them again.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }
            if session.fileStore.unavailableCount > 0 {
                Text("Some saved tracks are unavailable. Reconnect them or add them again.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }
            if session.playlistStore.unavailableCount > 0 {
                Text("Some saved playlists are unavailable.")
                    .font(.caption).foregroundColor(.secondary).padding(.horizontal, 10)
            }
            if session.bookmarkError {
                Text("Some items could not be saved for the next session.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(session.folders.keys.sorted { $0.path < $1.path }, id: \.self) { folder in
                        sourceRow(session.playlistURLs.contains(folder) ? folder.deletingPathExtension().lastPathComponent : folder.lastPathComponent,
                                  icon: session.playlistURLs.contains(folder) ? "music.note.list" : "folder", count: session.folders[folder]?.count ?? 0,
                                  source: .folder(folder))
                            .help(session.shelf.owns(folder) ? folder.deletingPathExtension().lastPathComponent : folder.path)
                            .contextMenu {
                                if !session.playlistURLs.contains(folder) {
                                    Button("Rescan Folder") { addFolders([folder], remember: false) }
                                        .disabled(session.scanning.contains(folder))
                                } else if session.shelf.owns(folder) {
                                    Button("Delete Playlist…") { playlistToDelete = folder }
                                }
                            }
                        if session.scanFailures.contains(folder) {
                            Text("Could not scan folder. Rescan to retry.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.leading, 34)
                        }
                        if let status = session.playlistStatus[folder] {
                            Text(status)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .padding(.leading, 34)
                        }
                    }
                }
            }
            DJRekordboxSection(library: session.rekordbox, selected: rekordboxID, select: session.openRekordbox,
                               makeSet: { makeSet(rekordbox: $0) })
            }
            .background(DJScrollKeeper(places: session.places, key: "sidebar"))
            }
            Spacer(minLength: 8)
            if session.importsInProgress > 0 {
                ProgressView("Importing…").controlSize(.small)
            }
            if let feedback = session.importFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("libraryImportFeedback")
            }
            Button(action: pickFilesAndFolders) {
                Group {
                    if session.allTracks.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "folder.badge.plus")
                                .font(.title2)
                            Text("Drop tracks, folders or playlists")
                                .font(.callout.weight(.medium))
                            Text("or browse for files and folders")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .padding(.vertical, 18)
                    } else {
                        // With music in, the folders above need the room.
                        Label("Drop or add music", systemImage: "folder.badge.plus").font(.system(size: 12)).padding(.vertical, 10)
                    }
                }
                .frame(maxWidth: .infinity)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.35),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var setRows: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(liveSets.current, content: setRow)
            if !liveSets.archived.isEmpty {
                Button { withAnimation(MocaMotion.state) { showsArchived.toggle() } } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "archivebox").frame(width: 16)
                        Text("Archived").lineLimit(1)
                        Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).rotationEffect(.degrees(showsArchived ? 90 : 0))
                        Spacer()
                        Text(verbatim: "\(liveSets.archived.count)").font(.caption).monospacedDigit()
                    }
                    .foregroundColor(.secondary).padding(.horizontal, 10).padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityValue(showsArchived ? "Expanded" : "Collapsed")
                if showsArchived { ForEach(liveSets.archived, content: setRow).opacity(0.7) }
            }
        }
    }

    private func setRow(_ item: DJLiveSet) -> some View {
        sourceRow(item.name, icon: "moon.stars", count: item.order.count, source: .liveSet(item.id))
            .help("\(item.name) · \(item.minutes) min")
            .contextMenu {
                Button("Duplicate") {
                    if let copy = liveSets.duplicate(item.id) { session.source = .liveSet(copy) }
                }
                Button(item.archived == true ? "Unarchive" : "Archive") { liveSets.archive(item.id, item.archived != true) }
                Button("Delete…") { setToDelete = item }
            }
    }

    private var freeName: String {
        let taken = Set(liveSets.sets.map(\.name))
        let base = "New set"
        return ([base] + (2...99).map { "\(base) \($0)" }).first { !taken.contains($0) } ?? base
    }

    /// A set that opens with one track, without a conversation first.
    private func startSet(with track: URL) {
        store.selected.viewModel.loadedURL.map(session.keep)
        let set = DJLiveSet.make(name: freeName, tracks: [track], durations: session.queue.results.compactMapValues(\.duration))
        guard (try? liveSets.save(set)) != nil else { return }
        session.query = ""
        session.source = .liveSet(set.id)
        session.selection = track
    }

    /// A rekordbox playlist as a set of its own, in the same order. Tracks out of reach stay out, and the artist is told.
    private func makeSet(rekordbox id: String) {
        guard let playlist = session.rekordbox.playlist(id) else { return }
        let tracks = session.rekordboxTracks(id)
        var durations = session.queue.results.compactMapValues(\.duration)
        for case (let track, .ready) in playlist.tracks.map({ (session.rekordbox.book?.tracks[$0], session.rekordbox.reach[$0]) }) {
            guard let track, let seconds = track.seconds else { continue }
            let url = URL(fileURLWithPath: track.path).standardizedFileURL
            if durations[url] == nil { durations[url] = seconds }
        }
        let set = DJLiveSet.following(playlist.name, tracks: tracks, durations: durations, taken: Set(liveSets.sets.map(\.name)))
        guard !tracks.isEmpty, (try? liveSets.save(set)) != nil else { return }
        let left = playlist.tracks.count - tracks.count
        session.importFeedback = left > 0 ? String(localized: "Left out of the set, files out of reach: \(left)") : nil
        searchFocused = false
        session.query = ""
        session.selection = nil
        session.source = .liveSet(set.id)
    }

    private func renameSet() {
        guard let id = liveSetID else { return }
        let name = setName.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { setName = libraryTitle } else { liveSets.edit(id) { $0.name = name } }
    }

    /// Inside the sidebar while it is open, and by the title to bring it back.
    private var sidebarButton: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) { session.sidebarVisible.toggle() }
        } label: {
            Image(systemName: "sidebar.left").font(.system(size: 15, weight: .medium))
                .frame(width: 24, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.sidebarVisible ? "Hide sidebar" : "Show sidebar")
        .accessibilityLabel(session.sidebarVisible ? "Hide sidebar" : "Show sidebar")
    }

    /// Back or forward through the pages, like in the Finder. The tooltip says where it goes.
    private func pageButton(_ icon: String, _ page: DJBrowserSession.Page?, _ key: KeyEquivalent, help: (String) -> LocalizedStringKey,
                            label: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button {
            searchFocused = false
            action()
        } label: {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(key, modifiers: .command)
        .disabled(page == nil).opacity(page == nil ? 0.3 : 0.85)
        .help(page.map { help(title($0.source)) } ?? label)
        .accessibilityLabel(label)
    }

    private func sourceRow(_ title: String, icon: String, count: Int, source target: DJBrowserSession.Source) -> some View {
        Button {
            session.open(target)
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .frame(width: 16)
                Text(title).lineLimit(1)
                Spacer()
                if case .folder(let url) = target, session.scanning.contains(url) {
                    ProgressView().controlSize(.small)
                } else {
                    Text(String(count))
                        .monospacedDigit()
                        .foregroundColor(.secondary)
                }
            }
            .font(.system(size: 12))
            .padding(9)
            .background(session.source == target ? Color.primary.opacity(0.11) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var trackList: some View {
        GeometryReader { geometry in
            trackList(columns: DJColumns(width: geometry.size.width - (dragFolder == nil ? 0 : 28)))
        }
    }

    private func header(_ title: LocalizedStringKey, _ column: DJTrackSort.Column, trailing: Bool = false) -> some View {
        DJSortHeader(title: title, column: column, sort: Binding(get: { sort }, set: { session.sorts[session.source] = $0 }), trailing: trailing)
    }

    private func trackList(columns: DJColumns) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if dragFolder != nil {
                    Color.clear.frame(width: 16, height: 1)
                }
                HStack(spacing: 8) {
                    header("Track", .title)
                    if let folder = reorderFolder, !tracks.isEmpty {
                        DJRekordboxPreviewButton(folder: folder, urls: tracks,
                                                 metadata: session.queue.results,
                                                 store: store,
                                                 metadataDirectory: session.queue.cacheDirectory)
                            .id(DJRekordboxPreviewContext(folder: folder, urls: tracks,
                                                          tabIDs: store.tabs.map(\.id),
                                                          openURLs: openTracks,
                                                          selectedID: store.selectedID))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                header("Artist", .artist).frame(width: DJColumns.artist)
                if columns.genre { header("Genre", .genre).frame(width: DJColumns.style) }
                if columns.waveform {
                    Text("Waveform").frame(width: 124, alignment: .leading)
                }
                header("Time", .time, trailing: true).frame(width: DJColumns.time)
                header("BPM", .bpm, trailing: true).frame(width: DJColumns.bpm)
                header("Key", .key, trailing: true).frame(width: DJColumns.key)
            }
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.035))
            Divider()
            if let id = rekordboxID {
                DJRekordboxNotice(missing: session.rekordbox.missing(id)) { pickFolder(at: $0) }
            }
            if let found {
                results(found, columns: columns)
            } else if tracks.isEmpty, rekordboxID.map({ session.rekordbox.missing($0).isEmpty }) ?? true {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 35, weight: .light))
                        .foregroundColor(.secondary)
                    Text("No tracks")
                        .font(.headline)
                    Text(session.source == .pending ? "No tracks waiting for metadata." : "Drop the folder containing your audio files to load tracks.")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            if let id = rekordboxID, !sort.steps.isEmpty {
                                ForEach(tracks, id: \.self) { url in trackRow(url, columns: columns).id(url) }
                                ForEach(session.rekordboxLines(id)) { line in
                                    if case .missing(_, let track, let reach) = line { DJRekordboxMissingRow(track: track, reach: reach, columns: columns, query: "") }
                                }
                            } else if let id = rekordboxID {
                                ForEach(session.rekordboxLines(id)) { line in
                                    switch line {
                                    case .track(let url): trackRow(url, columns: columns).id(url)
                                    case .missing(_, let track, let reach):
                                        DJRekordboxMissingRow(track: track, reach: reach, columns: columns, query: "")
                                    }
                                }
                            } else {
                                ForEach(tracks, id: \.self) { url in
                                    trackRow(url, columns: columns)
                                        .id(url)
                                }
                            }
                        }
                        .background(DJScrollKeeper(places: session.places, key: [AnyHashable(session.source), AnyHashable(session.query)]))
                    }
                    if reorderFolder != nil && tracks.count >= 2 {
                        Divider()
                        DJSetStrip(timeline: DJSetTimeline(urls: tracks, metadata: session.queue.results),
                                   selection: session.selection,
                                   closedURLs: {
                                       let opened = Set(openTracks)
                                       return tracks.filter { !opened.contains($0) }
                                   },
                                   metadataDirectory: session.queue.cacheDirectory,
                                   nextTrack: nextTrackSnapshot) { url in
                            searchFocused = false
                            session.selection = url
                            proxy.scrollTo(url, anchor: .center)
                        }
                        .id(DJNextTrackContext(source: session.source, playlist: tracks,
                                               selection: session.selection, openURLs: openTracks,
                                               activeURL: store.selected.viewModel.loadedURL?.standardizedFileURL))
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
        .overlay { DJPeekLayer(peek: peek, session: session) }
    }

    private func results(_ found: DJSearchFound, columns: DJColumns) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                let said = Dictionary(found.hits.map { ($0.url, $0.quote) }, uniquingKeysWith: { first, _ in first })
                ForEach(ordered(found.hits.map(\.url), for: "found"), id: \.self) { url in row(url, columns: columns, said: said[url].flatMap { $0 }.map { [$0] }, grip: nil) }
                // What rekordbox knows of files that are not here.
                if let id = rekordboxID {
                    ForEach(session.rekordboxLines(id)) { line in
                        if case .missing(_, let track, let reach) = line { DJRekordboxMissingRow(track: track, reach: reach, columns: columns, query: query) }
                    }
                }
                if !found.linked.isEmpty {
                    DJSearchHeading(title: "Goes well with what you found")
                    ForEach(found.linked, id: \.url) { row($0.url, columns: columns, said: $0.shares, grip: nil) }
                }
                if !found.alike.isEmpty {
                    DJSearchHeading(title: "Sounds alike in your library")
                    ForEach(found.alike, id: \.url) { row($0.url, columns: columns, said: $0.shares, grip: nil) }
                }
            }
            .background(DJScrollKeeper(places: session.places, key: [AnyHashable(session.source), AnyHashable(found.query)]))
        }
    }

    private func nextTrackSnapshot(closed: [URL: DJClosedAnalysis]) -> DJNextTrackSnapshot {
        let playlist = tracks
        let currentURL = store.selected.viewModel.loadedURL?.standardizedFileURL
        let anchor = session.selection.flatMap { playlist.contains($0) ? $0 : nil }
            ?? currentURL.flatMap { playlist.contains($0) ? $0 : nil }

        var analyzed: [URL: DJNextTrack.Track] = [:]
        var mixTracks: [URL: DJMixCues.Track] = [:]
        for tab in store.tabs {
            let vm = tab.viewModel
            guard let url = vm.loadedURL?.standardizedFileURL else { continue }
            let bpm = vm.analyzedBPM.flatMap { $0 > 0 ? $0 : nil }
            let camelot = vm.keyAnalysisResult?.isResolved == true
                ? vm.analyzedCamelot.flatMap { CamelotKey($0)?.code } : nil
            var energy = session.queue.results[url]?.profile?.energy
            if energy == nil, case .ready(let info) = vm.trackInfo {
                let sources = info.sources.filter {
                    $0.kind == "audio" && $0.name == "Our audio analysis" && $0.origin == "analysis"
                }
                if sources.count == 1, let score = sources.first?.energy,
                   score.isFinite, (1...10).contains(score), score.rounded() == score {
                    energy = Int(score)
                }
            }
            analyzed[url] = DJNextTrack.Track(url: url, bpm: bpm, camelot: camelot, energy: energy)
            mixTracks[url] = DJMixCues.Track(duration: vm.duration, cues: vm.cues, grid: vm.beatGrid)
        }
        let openCount = playlist.filter { analyzed[$0] != nil }.count
        var cacheCount = 0
        for url in playlist where analyzed[url] == nil {
            guard let cached = closed[url] else {
                if let meta = session.queue.results[url], let bpm = meta.bpm,
                   let code = meta.key.flatMap({ CamelotKey($0)?.code }) {
                    analyzed[url] = DJNextTrack.Track(url: url, bpm: bpm, camelot: code, energy: meta.profile?.energy)
                    cacheCount += 1
                }
                continue
            }
            cacheCount += 1
            analyzed[url] = DJNextTrack.Track(url: url, bpm: cached.bpm,
                                             camelot: cached.camelot, energy: session.queue.results[url]?.profile?.energy)
            if let duration = cached.duration, duration.isFinite, duration > 0,
               let analysis = cached.cueAnalysis {
                mixTracks[url] = DJMixCues.Track(duration: duration, cues: analysis.cues,
                                                grid: analysis.grid)
            }
        }
        let snapshot = playlist.map {
            analyzed[$0] ?? DJNextTrack.Track(url: $0, bpm: nil, camelot: nil, energy: nil)
        }
        let results = anchor.map { DJNextTrack.suggest(after: $0, tracks: snapshot) } ?? []
        var transitions: [URL: DJMixCues.Pair] = [:]
        if let anchor, let from = mixTracks[anchor] {
            for result in results {
                if let to = mixTracks[result.url] {
                    transitions[result.url] = DJMixCues.suggest(from: from, to: to)
                }
            }
        }
        return DJNextTrackSnapshot(anchor: anchor, tracks: snapshot,
                                   results: results, transitions: transitions,
                                   openCount: openCount, cacheCount: cacheCount)
    }

    @ViewBuilder
    private func trackRow(_ url: URL, columns: DJColumns) -> some View {
        if let folder = dragFolder {
            row(url, columns: columns, grip: {
                draggedTrack = url
                insertion = nil
                let provider = NSItemProvider()
                provider.registerDataRepresentation(forTypeIdentifier: PlaylistRowDrop.type.identifier,
                                                    visibility: .ownProcess) { completion in
                    completion(Data([1]), nil)
                    return nil
                }
                return provider
            })
            .overlay(alignment: insertion?.after == true ? .bottom : .top) {
                if insertion?.target == url {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(height: 2)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [PlaylistRowDrop.type], delegate: PlaylistRowDrop(
                target: url, dragged: $draggedTrack, insertion: $insertion,
                move: { source, after in
                    guard dragFolder == folder else { return false }
                    return session.moveTrack(folder: folder, source: source, target: url, after: after)
                }))
        } else {
            row(url, columns: columns, grip: nil)
        }
    }

    /// `said` is why a search shows the track. Everything else known about it is in the card.
    private func row(_ url: URL, columns: DJColumns, said: [String]? = nil, grip: (() -> NSItemProvider)?) -> some View {
        DJBrowserTrackRow(
            url: url,
            tags: said ?? [], main: session.signals.style(url, session.queue.results[url]), partners: session.partners(url).map(session.title),
            vm: store.tabs.first { $0.viewModel.loadedURL?.standardizedFileURL == url }?.viewModel,
            metadata: session.queue.results[url],
            waveformQueue: session.waveformQueue, columns: columns,
            selected: session.selection == url, peek: peek, grip: grip)
            .onTapGesture(count: 2) {
                searchFocused = false
                session.selection = url
                playTrack(url)
            }
            .simultaneousGesture(TapGesture().onEnded {
                searchFocused = false
                session.selection = url
            })
            .contextMenu {
                Button("Open in Analyze") { open(url) }
                Divider()
                DJAddMenu(session: session, sets: liveSets, url: url)
                if case .folder(let list) = session.source, query.isEmpty, session.shelf.canRemove(url, from: list) {
                    Button("Remove from Playlist") { session.removeFromPlaylist(url, list) }
                }
                DJLinkMenu(session: session, url: url, playing: store.selected.viewModel.loadedURL?.standardizedFileURL) { playTrack($0) }
                Divider()
                DJTagMenu(signals: session.signals, url: url, metadata: session.queue.results[url])
                if session.signals.astra, session.signals.heard[url]?.by != "astra" {
                    Button("Listen with Astra") { session.signals.hear([url], again: true, metadata: session.queue.results) }
                }
                DJOpinionMenu(signals: session.signals, url: url) { session.commenting = url }
                DJAvoidButton(signals: session.signals, url: url)
                #if MOCA_LIVE_DEV
                Button("Analyze DJ profile locally") { session.queue.analyzeProfileLocally(url) }
                    .disabled(session.queue.localProfileJob != nil)
                if session.queue.results[url]?.profile != nil {
                    Button("Reanalyze DJ profile locally") {
                        session.queue.analyzeProfileLocally(url, reanalyze: true)
                    }
                    .disabled(session.queue.localProfileJob != nil)
                }
                #endif
            }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            guard store.showingDJBrowser,
                  PlaybackSpaceShortcut.accepts(event, in: windowRef) else { return event }
            if !event.isARepeat {
                let vm = store.selected.viewModel
                if vm.duration > 0 {
                    vm.togglePlay()
                } else if !vm.isPreparingAudio, let url = session.selection, found?.hits.contains(where: { $0.url == url }) ?? tracks.contains(url) {
                    playTrack(url)
                }
            }
            return nil
        }
        // A click anywhere outside the text being edited ends the edit.
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { event in
            if store.showingDJBrowser, let window = event.window, window === windowRef,
               let editor = window.firstResponder as? NSTextView {
                let box = (editor.isFieldEditor ? editor.superview?.superview : editor.enclosingScrollView) ?? editor
                if !box.bounds.contains(box.convert(event.locationInWindow, from: nil)) { window.makeFirstResponder(nil) }
            }
            return event
        }
    }

    private func playTrack(_ url: URL, at seconds: Double? = nil) {
        if let seconds { return jump(to: url, at: seconds, playing: true) }
        let tab = store.open(url)
        if tab.viewModel.duration > 0 && !tab.viewModel.isPlaying && !tab.viewModel.isPreparingAudio {
            tab.viewModel.togglePlay()
        }
    }

    /// Goes to a second of a track. Moving through a set reuses one tab instead of opening one per track.
    private func jump(to url: URL, at seconds: Double, playing: Bool) {
        let isOpen = store.tabs.contains { $0.viewModel.loadedURL?.standardizedFileURL == url.standardizedFileURL }
        let tab: PlayerTab
        if store.usesTabs, !isOpen, store.selectedID == setTab {
            tab = store.selected
            tab.viewModel.open(url: url, autoplay: false)
        } else {
            if store.selected.viewModel.loadedURL?.standardizedFileURL != url.standardizedFileURL { store.selected.viewModel.pause() }
            tab = store.open(url, autoplay: false)
            if !isOpen { setTab = tab.id }
        }
        let vm = tab.viewModel
        jumpCount += 1
        let request = jumpCount
        playsWhenReady = playing
        Task {
            defer { if request == jumpCount { playsWhenReady = false } }
            // A track that is still being prepared goes to the asked point once it can.
            for _ in 0..<200 where vm.isPreparingAudio || vm.duration <= 0 {
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            guard request == jumpCount, vm.loadedURL?.standardizedFileURL == url.standardizedFileURL, vm.duration > 0 else { return }
            vm.seek(to: seconds)
            if playing, !vm.isPlaying { vm.play() }
        }
    }

    private func clearPlaylistDrag() {
        draggedTrack = nil
        insertion = nil
    }

    private func open(_ url: URL) {
        searchFocused = false
        session.selection = url
        store.open(url)
        onAnalyze()
    }

    private func takeIncoming() {
        guard !store.incoming.isEmpty else { return }
        let items = store.incoming
        store.incoming = []
        importItems(items)
        // One folder opened from the Finder is what the artist wants to see.
        if items.count == 1, let folder = items.first?.standardizedFileURL, session.folders[folder] != nil { session.source = .folder(folder) }
    }

    private func pickFilesAndFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = DJLibraryImport.audioExtensions.union(DJLibraryImport.playlistExtensions).compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK {
            importItems(panel.urls.map(Optional.some))
        }
    }

    /// Asks for the folder a rekordbox track is in, without leaving the playlist.
    private func pickFolder(at folder: URL) {
        let source = session.source
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = folder
        guard panel.runModal() == .OK else { return }
        importItems(panel.urls.map(Optional.some))
        session.source = source
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty else { return false }
        session.importsInProgress += 1
        session.source = .all
        session.query = ""
        DJLibraryImport.collect(providers) { urls in
            importItems(urls)
            session.importsInProgress -= 1
        }
        return true
    }

    private func importItems(_ items: [URL?]) {
        session.source = .all
        session.query = ""
        session.selection = nil
        var addedFiles = 0
        var addedFolders = 0
        var addedPlaylists = 0
        var duplicates = 0
        var failed = 0
        for item in items {
            guard let original = item else { failed += 1; continue }
            switch DJLibraryImport.kind(of: original) {
            case .folder:
                let url = original.standardizedFileURL
                let existed = session.folders[url] != nil
                do {
                    try session.folderStore.remember(original)
                    addFolders([url], remember: false)
                    if existed { duplicates += 1 } else { addedFolders += 1 }
                } catch {
                    session.bookmarkError = true
                    failed += 1
                }
            case .audio:
                do {
                    if try session.importFile(original) { addedFiles += 1 } else { duplicates += 1 }
                } catch {
                    session.bookmarkError = true
                    failed += 1
                }
            case .playlist:
                do {
                    if try session.importPlaylist(original) { addedPlaylists += 1 } else { duplicates += 1 }
                } catch {
                    session.bookmarkError = true
                    failed += 1
                }
            case .unsupported:
                failed += 1
            }
        }
        session.finishFileBatch()
        session.refreshPlaylists()
        // What was just added must not land in a folded section.
        if addedFolders + addedPlaylists > 0 { showsFolders = true }
        var feedback: [String] = []
        if addedFiles > 0 { feedback.append("\(addedFiles) tracks added") }
        if addedFolders > 0 { feedback.append("\(addedFolders) folders added") }
        if addedPlaylists > 0 { feedback.append("\(addedPlaylists) playlists added") }
        if duplicates > 0 { feedback.append("\(duplicates) already added") }
        if failed > 0 { feedback.append("\(failed) could not be imported") }
        session.importFeedback = feedback.isEmpty ? nil : feedback.joined(separator: " · ")
    }

    private func addFolders(_ urls: [URL], remember: Bool = true) {
        for original in urls {
            let url = original.standardizedFileURL
            guard !session.scanning.contains(url) else { continue }
            if remember {
                guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
                do {
                    try session.folderStore.remember(original)
                } catch {
                    session.bookmarkError = true
                }
            }
            if session.folders[url] == nil { session.folders[url] = [] }
            session.scanning.insert(url)
            Task {
                do {
                    let results = try await Task.detached(priority: .utility) { try Self.scanFiles(in: url) }.value
                    let ordered = session.playlistOrder.restore(folder: url, scanned: results.tracks)
                    session.finishScan(folder: url, tracks: ordered, playlists: results.playlists)
                } catch {
                    session.failScan(folder: url)
                }
            }
        }
    }

    nonisolated private static func scanFiles(in root: URL) throws -> (tracks: [URL], playlists: [URL]) {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        let playlists = (try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: keys,
                                                                      options: [.skipsHiddenFiles])).filter { url in
            guard DJLibraryImport.playlistExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)) else { return false }
            return values.isRegularFile == true && values.isSymbolicLink == false
        }.map(\.standardizedFileURL)
        return (try audioFiles(in: root), playlists)
    }

    nonisolated static func audioFiles(in root: URL) throws -> [URL] {
        let supported = DJLibraryImport.audioExtensions
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        var scanError: Error?
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                         errorHandler: { _, error in
            scanError = error
            return false
        }) else { throw CocoaError(.fileReadUnknown) }
        let tracks = files.compactMap { item -> URL? in
            guard let url = item as? URL, supported.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
            return url.standardizedFileURL
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        if let scanError { throw scanError }
        return tracks
    }
}

private struct PlaylistInsertion: Equatable {
    let target: URL
    let after: Bool
}

private struct PlaylistRowDrop: DropDelegate {
    static let type = UTType(exportedAs: "com.mocawave.playlist-reorder")

    let target: URL
    @Binding var dragged: URL?
    @Binding var insertion: PlaylistInsertion?
    let move: (URL, Bool) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        guard let dragged else { return false }
        return dragged != target && info.hasItemsConforming(to: [Self.type])
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        guard validateDrop(info: info) else { return DropProposal(operation: .cancel) }
        insertion = PlaylistInsertion(target: target, after: info.location.y >= DJBrowserTrackRow.height / 2)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) {
        if insertion?.target == target { insertion = nil }
    }

    func performDrop(info: DropInfo) -> Bool {
        defer {
            dragged = nil
            insertion = nil
        }
        guard validateDrop(info: info), let dragged else { return false }
        return move(dragged, info.location.y >= DJBrowserTrackRow.height / 2)
    }
}

/// The columns of a list of tracks, and which ones fit.
struct DJColumns {
    static let artist: CGFloat = 130, style: CGFloat = 116, time: CGFloat = 44, bpm: CGFloat = 40, key: CGFloat = 46
    let waveform: Bool
    let genre: Bool

    init(width: CGFloat) {
        waveform = width >= 640
        genre = width >= 780
    }
}

struct DJBrowserTrackRow: View {
    /// One line a track, so a set fits on the screen.
    static let height: CGFloat = 26
    let url: URL
    let tags: [String]
    /// The genre that says most about it.
    let main: String?
    /// Tracks that go well with it.
    let partners: [String]
    let vm: AudioPlayerViewModel?
    let metadata: DJTrackMetadata?
    let waveformQueue: DJWaveformQueue
    let columns: DJColumns
    let selected: Bool
    let peek: DJPeek
    let grip: (() -> NSItemProvider)?

    var body: some View {
        if let vm {
            DJBrowserLoadedRow(vm: vm, url: url, tags: tags, main: main, partners: partners, metadata: metadata, waveformQueue: waveformQueue, columns: columns, selected: selected, peek: peek, grip: grip)
        } else {
            DJBrowserTrackCells(url: url, tags: tags, main: main, partners: partners, title: DJTrackName(url, title: metadata?.title, artist: metadata?.artist).title,
                                artist: DJTrackName(url, title: metadata?.title, artist: metadata?.artist).artist, duration: metadata?.duration, bpm: metadata?.bpm, key: metadata?.key, genre: metadata?.fileGenre, profile: metadata?.profile, waveformQueue: waveformQueue, columns: columns, selected: selected, peek: peek, grip: grip)
        }
    }
}

private struct DJBrowserLoadedRow: View {
    @ObservedObject var vm: AudioPlayerViewModel
    let url: URL
    let tags: [String]
    /// The genre that says most about it.
    let main: String?
    /// Tracks that go well with it.
    let partners: [String]
    let metadata: DJTrackMetadata?
    let waveformQueue: DJWaveformQueue
    let columns: DJColumns
    let selected: Bool
    let peek: DJPeek
    let grip: (() -> NSItemProvider)?

    var body: some View {
        DJBrowserTrackCells(url: url, tags: tags, main: main, partners: partners, title: vm.embeddedTitle ?? metadata?.title ?? url.deletingPathExtension().lastPathComponent,
                            artist: vm.embeddedArtist ?? metadata?.artist, duration: vm.duration > 0 ? vm.duration : metadata?.duration, bpm: vm.bpm ?? vm.analyzedBPM ?? metadata?.bpm,
                            key: vm.analyzedCamelot ?? metadata?.key ?? vm.analyzedKey, genre: metadata?.fileGenre, profile: metadata?.profile, waveformQueue: waveformQueue, columns: columns, selected: selected, peek: peek, grip: grip)
    }
}

private struct DJBrowserTrackCells: View {
    let url: URL
    let tags: [String]
    /// The genre that says most about it.
    let main: String?
    /// Tracks that go well with it.
    let partners: [String]
    let title: String
    let artist: String?
    let duration: Double?
    let bpm: Int?
    let key: String?
    let genre: String?
    let profile: DJVerifiedProfile?
    let waveformQueue: DJWaveformQueue
    let columns: DJColumns
    let selected: Bool
    let peek: DJPeek
    let grip: (() -> NSItemProvider)?
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot

    private var durationText: String {
        guard let duration, duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "—" }
        let seconds = Int(duration)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var style: (label: String?, source: String) { DJGenre.resolve(genre, url, profile: profile) }
    private var genreText: String? { main ?? style.label }
    /// What has its own column is not said twice.
    private var words: [String] { columns.genre ? tags.filter { $0 != genreText } : tags }
    var body: some View {
        HStack(spacing: 12) {
            if let grip {
                Image(systemName: "line.3.horizontal")
                    .foregroundColor(.secondary)
                    .frame(width: 16, height: 24)
                    .contentShape(Rectangle())
                    .help("Drag to reorder playlist")
                    .onDrag(grip)
            }
            HStack(spacing: 9) {
                HStack(spacing: 9) {
                    DJAlbumCover(url: url, size: 20)
                    Text(title).lineLimit(1)
                }
                // Only the cover and the title open the card: the rest of the row is for reading.
                .frame(height: DJBrowserTrackRow.height)
                .peeks(url, peek)
                .layoutPriority(1)
                DJOpinionMark(url: url).layoutPriority(2)
                DJLinkMark(names: partners).layoutPriority(2)
                DJQualityMark(url: url).layoutPriority(2)
                if !words.isEmpty {
                    GeometryReader { room in
                        // Half a letter says nothing.
                        if room.size.width >= 44 {
                            Text(words.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                .frame(height: room.size.height)
                        }
                    }
                    .frame(height: 16)
                } else if !columns.genre, let label = genreText {
                    Text(label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(artist ?? "—").lineLimit(1).frame(width: DJColumns.artist, alignment: .leading)
            if columns.genre {
                Text(genreText ?? "—").foregroundStyle(genreText == nil ? .secondary : .primary).lineLimit(1)
                    .frame(width: DJColumns.style, alignment: .leading)
            }
            if columns.waveform {
                DJWaveformThumbnail(queue: waveformQueue, url: url)
                    .frame(width: 124, height: 20)
                    .id(url)
            }
            Text(durationText).monospacedDigit().frame(width: DJColumns.time, alignment: .trailing)
            Text(bpm.map(String.init) ?? "—").frame(width: DJColumns.bpm, alignment: .trailing)
            Text(key.map { notation.text($0) } ?? "—").lineLimit(1).frame(width: DJColumns.key, alignment: .trailing)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18)
        .frame(height: DJBrowserTrackRow.height)
        .background(selected ? Color.accentColor.opacity(0.19) : .clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
        .contentShape(Rectangle())
    }
}

private struct DJBrowserPlayer: View {
    @ObservedObject var vm: AudioPlayerViewModel
    let held: Bool
    let around: DJMixPoints
    let showsMixes: Bool
    let name: (URL) -> String
    /// The genre the list shows for it.
    let go: (URL) -> Void
    let onAnalyze: () -> Void

    private func skip(_ icon: String, _ label: LocalizedStringKey, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 14, weight: .semibold))
                .frame(width: 28, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled).opacity(enabled ? 0.85 : 0.3)
        .help(label).accessibilityLabel(label)
    }

    /// Like every player: back starts the song over, and again goes to the one before.
    private func back() {
        if let previous = around.previous, vm.currentTime < 3 { go(previous) } else { vm.seek(to: 0) }
    }

    /// The stretches shared with the neighbours, with a dashed line where each one leaves or enters.
    private var mixes: some View {
        let duration = vm.duration
        return Canvas { context, size in
            func mark(_ seconds: Double?, from start: Bool) {
                guard let seconds, duration > 0, seconds > 0, seconds < duration else { return }
                let x = size.width * CGFloat(seconds / duration)
                let zone = start ? CGRect(x: 0, y: 0, width: x, height: size.height) : CGRect(x: x, y: 0, width: size.width - x, height: size.height)
                context.fill(Path(zone), with: .color(.primary.opacity(0.13)))
                var line = Path()
                line.move(to: CGPoint(x: x, y: 0))
                line.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(line, with: .color(.primary.opacity(0.9)), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
            }
            mark(around.leaves, from: true)
            mark(around.enters, from: false)
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }

    private var mixLabels: some View {
        HStack(spacing: 12) {
            if let url = around.previous, let time = around.leaves {
                let left = DJCountdown(to: time, from: vm.currentTime, rate: vm.deckRate)
                Group {
                    if let text = left.text { Text("\(name(url)) leaves in \(text)") } else { Text("\(name(url)) left at \(DJSetClock.length(time))") }
                }
                .lineLimit(1).foregroundColor(left.isClose ? .primary : .secondary).help(Text(DJSetClock.length(time)))
            }
            Spacer(minLength: 0)
            if let url = around.next, let time = around.enters {
                let left = DJCountdown(to: time, from: vm.currentTime, rate: vm.deckRate)
                Group {
                    if let text = left.text { Text("\(name(url)) enters in \(text)") } else { Text("\(name(url)) entered at \(DJSetClock.length(time))") }
                }
                .lineLimit(1).foregroundColor(left.isClose ? .primary : .secondary).help(Text(DJSetClock.length(time)))
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .frame(height: 14)
    }

    var body: some View {
        VStack(spacing: 12) {
            if let url = vm.loadedURL, !held {
                HStack(spacing: 12) {
                    DJAlbumCover(url: url, size: 46)
                    HStack(spacing: 4) {
                        skip("backward.fill", "Previous track", enabled: vm.duration > 0 || around.previous != nil, action: back)
                        Button(action: vm.togglePlay) {
                            Image(systemName: vm.isPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .foregroundColor(.paper).frame(width: 36, height: 36)
                                .background(Circle().fill(Color.ink))
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.duration <= 0)
                        .accessibilityLabel(vm.isPlaying ? "Pause" : "Play")
                        skip("forward.fill", "Next track", enabled: around.next != nil) { around.next.map(go) }
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(vm.embeddedTitle ?? url.deletingPathExtension().lastPathComponent)
                            .font(.system(size: 17, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 10) {
                            if let artist = vm.embeddedArtist {
                                Text(artist).foregroundColor(.secondary).lineLimit(1)
                            }
                            DJTrackNotesButton(info: vm.trackInfo.info, url: url.standardizedFileURL, edge: .bottom)
                                .id(url).layoutPriority(1)
                        }
                    }
                    Spacer(minLength: 0)
                    DJOpinionControl(url: url.standardizedFileURL)
                    HStack(spacing: 5) {
                        Text(vm.formattedCurrentTime)
                        Text("/ " + vm.formattedDuration).foregroundColor(.secondary)
                    }
                    .font(.system(size: 12, weight: .medium, design: .monospaced)).fixedSize()
                    Button(action: onAnalyze) {
                        HStack(spacing: 6) {
                            Text("Analyze").fontWeight(.medium)
                            Image(systemName: "arrow.up.right")
                        }
                        .padding(.horizontal, 11).frame(height: 28)
                        .background(Color.primary.opacity(0.09), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                PlayerWave(vm: vm)
                    .frame(maxWidth: .infinity).frame(height: 76)
                    .overlay { if showsMixes { mixes } }
                if showsMixes { mixLabels.padding(.top, -6) }
            } else {
                HStack {
                    Text("Double-click a track to play").foregroundColor(.secondary)
                    Spacer()
                    Button("Back to player", action: onAnalyze).buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .background(Color.primary.opacity(0.025))
    }
}

private struct DJRekordboxPreviewContext: Hashable {
    let folder: URL
    let urls: [URL]
    let tabIDs: [UUID]
    let openURLs: [URL]
    let selectedID: UUID
}

private struct DJRekordboxPreviewButton: View {
    let folder: URL
    let urls: [URL]
    let metadata: [URL: DJTrackMetadata]
    let store: TabStore
    let metadataDirectory: URL
    @State private var showing = false
    @State private var report: DJRekordboxPlan.Report?
    @State private var failed = false
    @State private var saveTask: Task<Void, Never>?
    @State private var savedURL: URL?
    @State private var saveFailed = false

    var body: some View {
        Button {
            report = nil
            failed = false
            savedURL = nil
            saveFailed = false
            showing = true
        } label: {
            Image(systemName: "doc.text.magnifyingglass")
        }
        .buttonStyle(.borderless)
        .help("Preview Rekordbox XML")
        .accessibilityLabel("Preview Rekordbox XML")
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Rekordbox XML preview").font(.headline)
                Text(folder.lastPathComponent).font(.subheadline).lineLimit(2)
                if let report {
                    Text("\(report.entries) playlist entries · \(report.uniqueTracks) unique tracks")
                    Text("\(report.marks) cues · \(report.skippedCues) omitted cues")
                    if !report.withoutCues.isEmpty {
                        Text("\(report.withoutCues.count) tracks without exportable cues")
                            .font(.subheadline.weight(.medium))
                        ForEach(Array(report.withoutCues.prefix(5).enumerated()), id: \.offset) { item in
                            Text(item.element.lastPathComponent)
                                .font(.caption)
                                .lineLimit(1)
                                .help(item.element.path)
                        }
                        if report.withoutCues.count > 5 {
                            Text("And \(report.withoutCues.count - 5) more")
                                .font(.caption)
                        }
                    }
                } else if failed {
                    Text("Could not prepare the XML preview.")
                } else {
                    ProgressView("Preparing preview…").controlSize(.small)
                }
                Text("Save location: Music/Mocawave/Rekordbox. The XML contains local file paths.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                if let savedURL {
                    Text("Saved " + savedURL.lastPathComponent)
                        .font(.caption)
                        .textSelection(.enabled)
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([savedURL])
                    }
                } else if let report {
                    if saveFailed {
                        Text("Could not save the XML. Please try again.")
                            .font(.caption)
                            .foregroundColor(.red)
                    }
                    HStack {
                        Button(saveFailed ? "Retry Save XML" : "Save XML") {
                            save(report.data)
                        }
                        .disabled(saveTask != nil)
                        if saveTask != nil {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 320, alignment: .leading)
            .task { await prepare() }
        }
        .onChange(of: showing) { presented in
            if !presented {
                cancelSave()
                report = nil
                failed = false
                savedURL = nil
                saveFailed = false
            }
        }
        .onDisappear { cancelSave() }
    }

    @MainActor
    private func cancelSave() {
        saveTask?.cancel()
        saveTask = nil
    }

    @MainActor
    private func save(_ data: Data) {
        guard showing, saveTask == nil, savedURL == nil else { return }
        saveFailed = false
        guard let musicRoot = FileManager.default.urls(for: .musicDirectory,
                                                      in: .userDomainMask).first?.resolvingSymlinksInPath() else {
            saveFailed = true
            return
        }
        let name = folder.lastPathComponent
        saveTask = Task {
            let writer = Task.detached(priority: .utility) {
                try Task.checkCancellation()
                return try DJRekordboxWriter.save(data, name: name, musicRoot: musicRoot)
            }
            do {
                let url = try await withTaskCancellationHandler {
                    try await writer.value
                } onCancel: {
                    writer.cancel()
                }
                guard !Task.isCancelled, showing else { return }
                savedURL = url
            } catch {
                guard !Task.isCancelled, showing else { return }
                saveFailed = true
            }
            saveTask = nil
        }
    }

    @MainActor
    private func prepare() async {
        var open: [URL: DJRekordboxPlan.Source] = [:]
        let playlist = Set(urls)
        for tab in store.tabs {
            let vm = tab.viewModel
            guard let url = vm.loadedURL?.standardizedFileURL,
                  playlist.contains(url) else { continue }
            open[url] = DJRekordboxPlan.Source(duration: vm.duration, cues: vm.cues)
        }
        let closed = await DJClosedAnalysis.lookupForExport(urls.filter { open[$0] == nil },
                                                            metadataDirectory: metadataDirectory)
        guard !Task.isCancelled, showing else { return }
        let name = folder.lastPathComponent
        let urls = urls
        let metadata = metadata
        let openSnapshot = open
        let task = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            let report = try DJRekordboxPlan.make(name: name, urls: urls, metadata: metadata,
                                                  open: openSnapshot, closed: closed)
            try Task.checkCancellation()
            return report
        }
        do {
            let result = try await withTaskCancellationHandler {
                try await task.value
            } onCancel: {
                task.cancel()
            }
            guard !Task.isCancelled, showing else { return }
            report = result
        } catch {
            guard !Task.isCancelled, showing else { return }
            failed = true
        }
    }
}

private struct DJNextTrackContext: Hashable {
    let source: DJBrowserSession.Source
    let playlist: [URL]
    let selection: URL?
    let openURLs: [URL]
    let activeURL: URL?
}

private struct DJNextTrackSnapshot {
    let anchor: URL?
    let tracks: [DJNextTrack.Track]
    let results: [DJNextTrack.Suggestion]
    let transitions: [URL: DJMixCues.Pair]
    let openCount: Int
    let cacheCount: Int
}

private struct DJNextTrackPopover: View {
    let snapshot: DJNextTrackSnapshot
    let select: (URL) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Next track").font(.headline)
            if let anchor = snapshot.anchor {
                Text("After " + anchor.deletingPathExtension().lastPathComponent)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(2)
            } else {
                Text("Select a track in this playlist first.")
                    .font(.subheadline)
            }
            Text("Later tracks within 4% BPM, with matching, adjacent or relative keys. Local audio energy breaks ties.")
                .font(.caption)
                .foregroundColor(.secondary)
            let ready = snapshot.tracks.filter { $0.bpm != nil && $0.camelot != nil }.count
            Text("\(ready) of \(snapshot.tracks.count) analyzed · \(snapshot.openCount) open · \(snapshot.cacheCount) cached")
                .font(.caption)
                .foregroundColor(.secondary)
                .help("Open tabs use current analysis; closed tracks use saved local analysis. Energy is available only from open tabs.")
            if snapshot.anchor != nil {
                let results = snapshot.results
                if results.isEmpty {
                    Text("No matching analyzed tracks in this playlist. Analyze more tracks to find matches.")
                        .font(.subheadline)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(results.indices, id: \.self) { index in
                                let result = results[index]
                                Button {
                                    select(result.url)
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(result.url.deletingPathExtension().lastPathComponent)
                                            .font(.subheadline.weight(.medium))
                                        Text(result.reason)
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        transitionDetails(snapshot.transitions[result.url])
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.borderless)
                                Divider()
                            }
                        }
                    }
                    .frame(maxHeight: 260)
                }
            }
        }
        .padding(14)
        .frame(width: 350)
    }

    @ViewBuilder
    private func transitionDetails(_ pair: DJMixCues.Pair?) -> some View {
        if let pair {
            let bars = pair.bars.map { " · \($0) bars" } ?? ""
            Text("Suggested OUT \(cueTime(pair.outCue.time)) · IN \(cueTime(pair.inCue.time))" + bars)
                .font(.caption)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .help("OUT: \(pair.outCue.isManual ? "Manual" : "Detected") · IN: \(pair.inCue.isManual ? "Manual" : "Detected"). Bars indicate available space in each track.")
        } else {
            Text("Transition cues unavailable")
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private func cueTime(_ seconds: Double) -> String {
        let rounded = (seconds * 100).rounded()
        guard rounded.isFinite, rounded >= 0, rounded < Double(Int.max) else { return "—" }
        let centiseconds = Int(rounded)
        return String(format: "%lld:%02lld.%02lld", Int64(centiseconds) / 6000,
                      Int64((centiseconds % 6000) / 100), Int64(centiseconds % 100))
    }
}

private struct DJSetStrip: View {
    let timeline: DJSetTimeline
    let selection: URL?
    let closedURLs: () -> [URL]
    let metadataDirectory: URL
    let nextTrack: ([URL: DJClosedAnalysis]) -> DJNextTrackSnapshot
    let select: (URL) -> Void
    @State private var hoveredURL: URL?
    @State private var suggestions: DJNextTrackSnapshot?
    @State private var showSuggestions = false

    private var header: String {
        if let duration = timeline.totalDuration {
            return "Summed track time · " + time(duration)
        }
        let missing = timeline.missingDurationCount
        return "Track order · \(missing) missing " + (missing == 1 ? "duration" : "durations")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(header)
                    .font(.caption.weight(.medium))
                Spacer()
                Button {
                    suggestions = nil
                    showSuggestions = true
                } label: {
                    Label("Next track", systemImage: "arrow.right")
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .popover(isPresented: $showSuggestions, arrowEdge: .top) {
                    Group {
                        if let suggestions {
                            DJNextTrackPopover(snapshot: suggestions) { url in
                                showSuggestions = false
                                select(url)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Next track").font(.headline)
                                ProgressView("Checking saved analysis…")
                                    .controlSize(.small)
                            }
                            .padding(14)
                            .frame(width: 350, alignment: .leading)
                        }
                    }
                    .task {
                        guard suggestions == nil else { return }
                        let cached = await DJClosedAnalysis.lookup(closedURLs(), metadataDirectory: metadataDirectory)
                        guard !Task.isCancelled, showSuggestions else { return }
                        suggestions = nextTrack(cached)
                    }
                }
                Text("Genre")
                    .help("Local audio profile when available, then file tags and folder hints")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Canvas { context, size in
                renderBlocks(context, size: size)
                renderTrackBoundaries(context, size: size)
            }
            .frame(height: 24)
            .overlay {
                DJSetStripPointer(hover: { hoveredURL = segment(at: $0)?.url },
                                  click: { position in
                                      if let segment = segment(at: position) { select(segment.url) }
                                  })
            }
            Text(detail)
                .lineLimit(1)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
    }

    private var detail: String {
        guard let url = hoveredURL, let segment = timeline.segments.first(where: { $0.url == url }) else {
            return String(localized: "Hover for track details · Click to select")
        }
        let title = url.deletingPathExtension().lastPathComponent
        let genre = segment.genre ?? "Untagged"
        let position = segment.start.map { "Starts at \(time($0)) (summed tracks)" } ?? "Track order"
        let duration = segment.duration.map { time($0) } ?? "Duration unavailable"
        return [title, genre, position, duration].joined(separator: " · ")
    }

    private func renderBlocks(_ context: GraphicsContext, size: CGSize) {
        for block in timeline.blocks {
            let x = CGFloat(block.lower) * size.width
            let width = CGFloat(block.upper - block.lower) * size.width
            let rect = CGRect(x: x, y: 0, width: width, height: size.height)
            context.fill(Path(rect), with: .color(color(block.genre)))
            guard width >= 30 else { continue }
            let text: Text = Text(block.genre ?? "Untagged")
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(.white)
            let label = context.resolve(text)
            if label.measure(in: size).width + 12 < width {
                context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
            }
        }
    }

    private func renderTrackBoundaries(_ context: GraphicsContext, size: CGSize) {
        for segment in timeline.segments {
            let x = CGFloat(segment.lower) * size.width
            let width = CGFloat(segment.upper - segment.lower) * size.width
            let boundary = CGRect(x: x, y: 0, width: 1, height: size.height)
            context.fill(Path(boundary), with: .color(Color.paper.opacity(0.4)))
            if segment.url == selection || segment.url == hoveredURL {
                let rect = CGRect(x: x, y: 0, width: width, height: size.height)
                let outline = segment.url == selection ? Color.ink : Color.ink.opacity(0.55)
                context.stroke(Path(rect.insetBy(dx: min(1, width / 2), dy: 1)),
                               with: .color(outline), lineWidth: 2)
            }
        }
    }

    private func segment(at position: Double?) -> DJSetTimeline.Segment? {
        guard let position else { return nil }
        return timeline.segments.first { position >= $0.lower && position < $0.upper }
            ?? (position == 1 ? timeline.segments.last : nil)
    }

    private func color(_ genre: String?) -> Color {
        guard let genre else { return Color.gray.opacity(0.65) }
        let palette: [Color] = [
            Color(red: 0.29, green: 0.49, blue: 0.51),
            Color(red: 0.46, green: 0.39, blue: 0.59),
            Color(red: 0.59, green: 0.40, blue: 0.34),
            Color(red: 0.34, green: 0.50, blue: 0.37),
            Color(red: 0.36, green: 0.43, blue: 0.62),
            Color(red: 0.55, green: 0.45, blue: 0.28)
        ]
        let index = genre.lowercased().utf8.reduce(0) { ($0 + Int($1)) % palette.count }
        return palette[index]
    }

    private func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "—" }
        let whole = Int(seconds)
        if whole >= 3600 {
            return String(format: "%d:%02d:%02d", whole / 3600, (whole / 60) % 60, whole % 60)
        }
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

private struct DJSetStripPointer: NSViewRepresentable {
    let hover: (Double?) -> Void
    let click: (Double) -> Void

    func makeNSView(context: Context) -> PointerView { PointerView() }

    func updateNSView(_ view: PointerView, context: Context) {
        view.hover = hover
        view.click = click
    }

    final class PointerView: NSView {
        var hover: (Double?) -> Void = { _ in }
        var click: (Double) -> Void = { _ in }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach { removeTrackingArea($0) }
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil))
        }

        private func position(_ event: NSEvent) -> Double {
            guard bounds.width > 0 else { return 0 }
            let x = convert(event.locationInWindow, from: nil).x
            return Double(min(max(x / bounds.width, 0), 1))
        }

        override func mouseEntered(with event: NSEvent) { hover(position(event)) }
        override func mouseMoved(with event: NSEvent) { hover(position(event)) }
        override func mouseExited(with event: NSEvent) { hover(nil) }
        override func mouseDown(with event: NSEvent) { click(position(event)) }
    }
}
