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
        /// A folder of playlists, by name.
        case group(String)
        case liveSet(UUID)
        case smart(UUID)
        case tag(String)
        case rekordbox(String)
        case discover
        /// A folder of a disk, by its path.
        case disk(String)
        case organize
        /// The songs something worth knowing is about, by its id.
        case insight(String)
    }

    let folderStore = DJFolderStore()
    let fileStore = DJFolderStore(storageKey: "DJFileStore.bookmarks.v1", directories: false)
    let playlistStore = DJFolderStore(storageKey: "DJPlaylistStore.bookmarks.v1", directories: false)
    private var explicitPlaylists = Set<URL>()
    private var discoveredPlaylists: [URL: Set<URL>] = [:]
    @Published private(set) var playlistURLs = Set<URL>()
    @Published private(set) var playlistStatus: [URL: String] = [:]
    @Published var importFeedback: String? { didSet { takeBack = nil } }
    /// Undoes what `importFeedback` says, when that can be undone.
    @Published var takeBack: (() -> Void)?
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
    let discover = DJDiscover()
    let organizer = DJOrganizing()
    /// The Suggested part of each set and playlist, kept while the app is open.
    var suggestions: [Source: DJDiscover] = [:]
    func hushSuggestions() { suggestions.values.forEach { $0.hush() } }
    private(set) lazy var rekordbox = DJRekordboxLibrary(directory: queue.cacheDirectory.deletingLastPathComponent())
    private(set) lazy var disks = DJDisks(directory: queue.cacheDirectory.deletingLastPathComponent().appendingPathComponent("DJDisks", isDirectory: true))
    private var disksObservation: AnyCancellable?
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
        discover.files = { [weak self] in self?.discoverFiles($0) ?? [] }
        discover.genres = { [weak self] in self?.discoverGenres($0) ?? [] }
        discover.brief = { [weak self] in self?.discoverBrief($0) ?? ("", []) }
        queueObservation = queue.objectWillChange.sink { [weak self] _ in self?.changed() }
        signalObservation = signals.objectWillChange.sink { [weak self] _ in self?.changed() }
        rekordboxObservation = rekordbox.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        disksObservation = disks.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // Opening a disk opens what rekordbox has on it too.
        disks.onChange = { [weak self] in self?.rekordbox.check() }
        shelf.onArrival = { [weak self] in self?.refreshPlaylists() }
    }

    private var told = Date.distantPast, owes = false
    private static let together = 0.25

    /// What is read in the background arrives a track at a time, and each one would draw the whole window again. The first
    /// shows at once, so a click never waits, and the ones right behind it come together.
    private func changed() {
        guard !owes else { return }
        let wait = Self.together - Date().timeIntervalSince(told)
        guard wait > 0 else { told = Date(); return objectWillChange.send() }
        owes = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            owes = false
            told = Date()
            objectWillChange.send()
        }
    }

    /// Asks for the tags of everything in the library, a track at a time in the background.
    func tagLibrary() {
        let read = allTracks.filter { queue.results[$0] != nil }
        signals.request(read, shapes: false, quietly: true) { queue.results[$0]?.bpm }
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

    /// The folders and files that were on a disk just plugged in.
    func returnedFolders() -> [URL] {
        guard restored else { return [] }
        let back = folderStore.restore().map(\.standardizedFileURL).filter { folders[$0] == nil || scanFailures.contains($0) }
        importedURLs.formUnion(fileStore.restore().map(\.standardizedFileURL))
        explicitPlaylists.formUnion(playlistStore.restore().map(\.standardizedFileURL))
        refreshPlaylists()
        queue.enqueue(importedURLs.filter { queue.results[$0] == nil })
        return back
    }

    private var openURLs = Set<URL>()
    private var importedURLs = Set<URL>()

    func importFile(_ original: URL) throws -> Bool {
        let url = original.standardizedFileURL
        try fileStore.remember(original)
        // Asked for again, it is back.
        if hidden.contains(url.path) { setHidden([url.path], false) }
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

    /// The playlist on screen, when the track is in it. The files of a folder and what rekordbox keeps stay as they are.
    func playlist(holding track: URL?) -> URL? {
        guard let track, case .folder(let list) = source, playlistURLs.contains(list), folders[list]?.contains(track) == true else { return nil }
        return list
    }

    func removeFromPlaylist(_ tracks: [URL], _ playlist: URL) {
        let back = tracks.map { shelf.remove($0, from: playlist) }
        refreshPlaylists()
        importFeedback = String(localized: "Removed from “\(playlist.deletingPathExtension().lastPathComponent)”")
        takeBack = { [weak self] in
            back.reversed().forEach { $0() }
            self?.refreshPlaylists()
            self?.importFeedback = nil
        }
    }

    func discardPlaylist(_ playlist: URL) {
        shelf.discard(playlist)
        refreshPlaylists()
        if case .folder(let open) = source, open == playlist, !playlistURLs.contains(playlist) { source = .all }
    }

    func finishScan(folder: URL, tracks: [URL], playlists: [URL]) {
        let previousPlaylists = discoveredPlaylists[folder] ?? []
        var updatedFolders = folders
        whole[folder] = tracks
        let tracks = tracks.filter { !hidden.contains($0.path) }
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
            case .opened, .pending, .liveSet, .group, .smart, .tag, .rekordbox, .discover, .disk, .organize, .insight: break
            }
        }
    }

    // MARK: Songs taken out of the library

    private static let hiddenKey = "DJBrowser.hidden.v1"
    /// Paths of songs the artist does not want in the library. The files stay where they are.
    private(set) var hidden = Set(UserDefaults.standard.stringArray(forKey: hiddenKey) ?? [])
    /// Every file of each folder, also the ones taken out.
    private var whole: [URL: [URL]] = [:]

    func setHidden(_ paths: Set<String>, _ on: Bool) {
        hidden = on ? hidden.union(paths) : hidden.subtracting(paths)
        UserDefaults.standard.set(hidden.sorted(), forKey: Self.hiddenKey)
        var updated = folders
        for (folder, files) in whole where updated[folder] != nil {
            updated[folder] = playlistOrder.restore(folder: folder, scanned: files.filter { !hidden.contains($0.path) })
        }
        refreshPlaylists(in: updated)
    }

    /// Every file of a folder of the Mac, also what is out of the library.
    func files(in folder: URL) -> [URL] { whole[folder] ?? folders[folder] ?? [] }

    func dropSource(_ folder: URL) {
        discoveredPlaylists[folder] = nil
        whole[folder] = nil
        scanFailures.remove(folder)
        folders.removeValue(forKey: folder)
    }

    /// A copy just made in a folder. It is the same song from the first moment, not a new one to listen to.
    func gained(_ file: URL, of original: URL, in folder: URL) {
        copies[file] = shown(original)
        finishScan(folder: folder, tracks: playlistOrder.restore(folder: folder, scanned: files(in: folder) + [file]), playlists: Array(discoveredPlaylists[folder] ?? []))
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
                let listed = Set(report.tracks), taken = shelf.taken(playlist)
                let tracks = (report.tracks + shelf.extras(playlist).filter { !listed.contains($0) && (collectionURLs.contains($0) || FileManager.default.isReadableFile(atPath: $0.path)) })
                    .filter { !taken.contains($0.path) }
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

    func inLibrary(_ url: URL) -> Bool { songs[url.path] != nil }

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
        let tracks = openURLs.union(importedURLs).union(snapshot.filter { !playlistURLs.contains($0.key) }.values.flatMap { $0 }).filter { !hidden.contains($0.path) }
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
    @Published var source: Source = .all { didSet { if source != oldValue { hushSuggestions(); leave(Page(source: oldValue, query: query, selection: selection)) } } }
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

    var isGroup: Bool { if case .group = source { return true } else { return false } }

    /// Sets, folders and playlists may be gone, and the page on screen is not a step.
    private func exists(_ page: Page) -> Bool {
        guard page.source != source else { return false }
        switch page.source {
        case .folder(let url): return folders[url] != nil
        case .group(let name): return shelf.groups(of: playlistURLs).contains(name)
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
    @State private var sourceToRemove: URL?
    @State private var setTab: UUID?
    @State private var jumpCount = 0
    /// A jump that will play once its track is ready: skipping again before then must not leave it paused.
    @State private var playsWhenReady = false
    @State private var setName = ""
    @FocusState private var renamingSet: Bool
    @State private var dropTargeted = false
    /// What the search found on the disks and the library does not have.
    @State private var onDisks: [DJDiskIndex.Song] = []
    @AppStorage("DJSidebar.folders") private var showsFolders = true
    @AppStorage("DJSidebar.sources") private var showsSources = false
    @AppStorage("DJSidebar.library") private var showsLibrary = true
    @AppStorage("DJSidebar.sets") private var showsSets = true
    @AppStorage("DJSidebar.archived") private var showsArchived = false
    @State private var keyMonitor: Any?
    @State private var clickMonitor: Any?
    @State private var windowRef: NSWindow?
    @FocusState private var searchFocused: Bool
    @State private var draggedTrack: URL?
    @State private var draggedList: URL?
    /// Folders of playlists that are closed. A line each: a name never has one.
    @AppStorage("DJSidebar.closedGroups") private var closedGroups = ""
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

    private var diskPath: String? { if case .disk(let path) = session.source { return path } else { return nil } }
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

    private var genreShown: String? { if case .tag(let tag) = session.source, DJTag.genres.contains(tag) { return tag } else { return nil } }

    /// Favorites, the tracks with four and five stars, is a filter of the library.
    @ViewBuilder private var tableFilters: some View {
        let on = session.source == .favorites, count = session.favorites.count
        if session.query.isEmpty, on || genreShown != nil || session.source == .all && !session.allTracks.isEmpty {
            DJTableFilters {
                DJGenreFilter(session: session, shown: genreShown)
                DJFilterChip(title: "Favorites", icon: "star", count: count, on: on) {
                    searchFocused = false
                    session.source = on ? .all : .favorites
                }
                .help(on ? "Show all tracks" : "Show only tracks with 4 and 5 stars")
            }
            Divider()
        }
    }

    /// The time of all the tracks, and the buttons that take the whole list.
    @ViewBuilder private var tableFooter: some View {
        if let summary {
            DJTableFooter(summary: summary) {
                if case .folder(let list) = session.source {
                    DJExportButton(session: session, store: store, item: .list(list)).id(list)
                } else if case .group(let group) = session.source {
                    DJExportButton(session: session, store: store, item: .group(group)).id(group)
                }
                if let start = setStart {
                    DJMakeSetButton(session: session, start: start) { set, left in open(set: set, left: left) }.id(session.source)
                }
            }
        }
    }

    /// How much music the page holds, under its table.
    private var summary: String? {
        guard liveSetID == nil, session.query.isEmpty, session.source != .pending else { return nil }
        let tracks = plainTracks, known = session.queue.results, lengths = tracks.compactMap { known[$0]?.duration }.filter { $0.isFinite && $0 > 0 }
        guard !tracks.isEmpty else { return nil }
        return String(localized: "\(tracks.count) tracks") + (lengths.count == tracks.count ? " · " + DJSetClock.length(lengths.reduce(0, +)) : "")
    }

    /// The page as the start of a set, when it is a list somebody chose.
    private var setStart: DJSetSource? {
        switch session.source {
        case .all, .folder, .group, .rekordbox, .smart, .favorites, .tag, .insight:
            let tracks = plainTracks
            return tracks.isEmpty ? nil : DJSetSource(id: session.source, name: libraryTitle, tracks: tracks)
        case .opened, .pending, .liveSet, .discover, .disk, .organize: return nil
        }
    }

    private func open(set id: UUID, left: Int) {
        session.importFeedback = left > 0 ? String(localized: "Left out of the set, files out of reach: \(left)") : nil
        searchFocused = false
        session.query = ""
        session.selection = nil
        session.source = .liveSet(id)
    }

    private func title(_ source: DJBrowserSession.Source) -> String {
        switch source {
        case .liveSet(let id): return liveSets.sets.first { $0.id == id }?.name ?? "Set"
        case .all: return String(localized: "Library")
        case .favorites: return String(localized: "Favorites")
        case .discover: return "Discover"
        case .organize: return String(localized: "Organize")
        case .insight(let id): return session.organizer.insights.first { $0.id == id }?.title ?? String(localized: "Organize")
        case .disk(let path): return session.disks.disks.first { $0.root == path }?.name ?? (path as NSString).lastPathComponent
        case .opened: return String(localized: "Open tracks")
        case .pending: return String(localized: "Metadata queue")
        case .smart(let id): return session.signals.book.folders.first { $0.id == id }?.name ?? "Folder"
        case .tag(let tag): return tag
        case .group(let name): return name
        case .rekordbox(let id): return session.rekordbox.playlist(id)?.name ?? "rekordbox"
        case .folder(let url):
            return ["m3u", "m3u8"].contains(url.pathExtension.lowercased())
                ? url.deletingPathExtension().lastPathComponent : url.lastPathComponent
        }
    }

    private var openTracks: [URL] {
        store.tabs.compactMap { $0.viewModel.loadedURL?.standardizedFileURL }
    }

    /// Favorites is a filter of the library, so it keeps the library's order.
    private var sortKey: DJBrowserSession.Source { session.source == .favorites ? .all : session.source }
    private var sort: DJTrackSort { session.sorts[sortKey] ?? DJTrackSort() }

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
        case .discover, .organize: return []
        case .insight(let id): return session.tracks(insight: id)
        case .disk(let path): return session.disks.index(holding: path)?.songs(in: path).map(\.url) ?? []
        case .opened: urls = Set(openTracks)
        case .pending: return session.queue.pending
        case .folder(let url): return session.folders[url] ?? []
        case .group(let name): return session.tracks(in: name)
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
                        Text(session.source == .favorites || genreShown != nil ? title(.all) : libraryTitle).font(.system(size: 17, weight: .semibold)).lineLimit(1)
                    }
                    if !session.sidebarVisible {
                        if session.importsInProgress > 0 {
                            ProgressView().controlSize(.small)
                        } else if let feedback = session.importFeedback {
                            Text(feedback).font(.caption).foregroundColor(.secondary).lineLimit(1)
                            if let back = session.takeBack { Button("Undo", action: back).controlSize(.small) }
                        }
                    }
                    Spacer()
                    searchField.frame(maxWidth: 264).background(diskWatch)
                }
                .padding(.leading, session.sidebarVisible ? 16 : 86)
                .padding(.trailing, 18).padding(.vertical, 9)
                .background(WindowDragArea())
                Divider()
                // Discover plays its own previews: the list takes the whole window.
                if session.source != .discover || found != nil {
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
                } else if session.source == .discover, found == nil {
                    DJDiscoverView(session: session, discover: session.discover, player: store.selected.viewModel)
                } else if session.source == .organize, found == nil {
                    DJOrganizeView(session: session, organizer: session.organizer, signals: session.signals, player: store.selected.viewModel) { url in
                        searchFocused = false
                        playTrack(url)
                    }
                } else if case .disk(let path) = session.source, found == nil {
                    diskPage(path)
                } else {
                    tableFilters
                    trackList
                    tableFooter
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: DJSearchInput(query: query, tracks: session.allTracks.count, read: session.queue.results.count, heard: session.signals.heard.count,
                                labels: session.signals.labels.count, opinions: session.signals.opinions, sets: query.isEmpty ? [] : liveSets.sets, links: session.signals.book.links ?? [])) {
            lastFound = query.isEmpty ? nil : session.look(for: query, extra: diskPath == nil ? tracks : [])
            onDisks = query.count < 2 ? [] : session.disks.find(query)
            if !query.isEmpty { session.compareDisks() }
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
        // One thing plays at a time.
        .onReceive(store.selected.viewModel.$isPlaying) { if $0 { session.hushSuggestions() } }
        .onDisappear {
            session.hushSuggestions()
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
            if let new = session.making { DJNewListSheet(new: new, place: session.newFolderPlace, make: { session.make(new, called: $0) }) { session.making = nil } }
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
        .background(sourceDialog)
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

    /// Apart from the page, which is long enough for the compiler.
    private var sourceDialog: some View {
        Color.clear
            .confirmationDialog("Remove “\(sourceToRemove?.lastPathComponent ?? "")” from Mocawave?", isPresented: Binding(
                get: { sourceToRemove != nil }, set: { if !$0 { sourceToRemove = nil } }), presenting: sourceToRemove) { folder in
                Button("Remove Source", role: .destructive) { session.removeSource(folder) }
            } message: { _ in Text("The files stay on your Mac. Songs in your playlists and sets stay in Mocawave.") }
            // The proposal follows the library while it is on screen.
            .task(id: organizing ? session.organizeStamp : []) { if organizing { session.lookAtLibrary() } }
            // Analysis and listening come in one by one: the catalog waits for a quiet moment.
            .task(id: session.organizer.placed.isEmpty ? [] : session.organizeStamp) {
                guard (try? await Task.sleep(nanoseconds: 4_000_000_000)) != nil else { return }
                session.followLibrary()
            }
    }

    private func diskPage(_ path: String) -> some View {
        DJDiskView(session: session, disks: session.disks, path: path, playing: store.selected.viewModel.loadedURL?.standardizedFileURL, play: { url in
            searchFocused = false
            session.selection = url
            playTrack(url)
        }, carry: { carry($0) }) { diskMenu($0) }.id(path)
    }

    /// Follows the disks from every page.
    private var diskWatch: some View {
        Color.clear
        .onChange(of: session.disks.owned) { _ in if !query.isEmpty { onDisks = session.disks.find(query) } }
        // What the library had on a disk comes back with it.
        .onChange(of: session.disks.arrivals) { _ in addFolders(session.returnedFolders(), remember: false) }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 8) {
            ScrollView {
            VStack(alignment: .leading, spacing: 1) {
            DJSidebarSection(title: "Library", open: $showsLibrary)
            if showsLibrary {
                sourceRow(String(localized: "All tracks"), icon: "music.note", count: session.allTracks.count, source: .all)
                DJSidebarRow(title: title(.organize), icon: "square.stack.3d.up", selected: organizing) { session.open(.organize) }
                sourceRow("Discover", icon: "binoculars", count: nil, source: .discover, tint: MocaTheme.suggested)
                if store.usesTabs { sourceRow(String(localized: "Open tracks"), icon: "rectangle.on.rectangle", count: openTracks.count, source: .opened) }
                // Only while there is something in it.
                if !session.queue.pending.isEmpty || session.source == .pending {
                    sourceRow(String(localized: "Analysis queue"), icon: "waveform", count: session.queue.pending.count, source: .pending)
                }
            }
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
                DJSidebarSection(title: "Sets", open: $showsSets) { if !liveSets.archived.isEmpty { archivedButton } }
                if showsSets { setRows }
            }
            DJSidebarSection(title: "Folders & playlists", open: $showsFolders) {
                Menu {
                    Button("New Playlist…") { session.making = .init(kind: .playlist) }
                    Button("New Playlist Folder…") { session.making = .init(kind: .group) }
                } label: { Image(systemName: "plus") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20, height: 18)
                    .help("New playlist or folder").accessibilityLabel("New playlist or folder")
            }
            // Dropped on the title, a playlist leaves its folder.
            .takesTrack($draggedList) { session.put([$0], in: nil) }
            if showsFolders {
                VStack(alignment: .leading, spacing: 1) {
                    ForEach(session.playlistGroups) { group in
                        groupRow(group)
                        if !isClosed(group.name) { ForEach(group.lists, id: \.self) { folderRow($0, depth: 1) } }
                    }
                    ForEach(session.loosePlaylists, id: \.self) { folderRow($0) }
                    if session.playlistURLs.isEmpty, session.playlistGroups.isEmpty, !session.allTracks.isEmpty {
                        Button("Organize my music…") { session.open(.organize) }.controlSize(.small).padding(.horizontal, 10).padding(.vertical, 4)
                    }
                }
            }
            sources
            DJRekordboxSection(library: session.rekordbox, selected: rekordboxID, select: session.openRekordbox,
                               makeSet: { makeSet(rekordbox: $0) })
            }
            .background(DJScrollKeeper(places: session.places, key: "sidebar"))
            }
            Spacer(minLength: 8)
            DJListening(session: session, signals: session.signals)
            if session.importsInProgress > 0 {
                ProgressView("Importing…").controlSize(.small)
            }
            if let feedback = session.importFeedback {
                Text(feedback)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("libraryImportFeedback")
                if let back = session.takeBack { Button("Undo", action: back).controlSize(.small) }
            }
            if session.allTracks.isEmpty {
                Button(action: pickFilesAndFolders) {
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
                    .frame(maxWidth: .infinity)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                    .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.35),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                }
                .buttonStyle(.plain)
            } else {
                // Files can be dropped anywhere in the window, so this is one more line.
                DJSidebarRow(title: String(localized: "Add music"), icon: "plus.circle", tint: .secondary, selected: false, open: pickFilesAndFolders)
                    .help("Drop or add music")
                    .overlay(alignment: .trailing) { DJListeningMark(signals: session.signals) }
            }
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// Where the music comes from: folders of the Mac, as they are. What the artist makes of it is over them.
    @ViewBuilder private var sources: some View {
        DJSidebarSection(title: "Sources", open: $showsSources) {
            Menu {
                Button("Add Music…", action: pickFilesAndFolders)
                DJDiskMenu(session: session, disks: session.disks)
            } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 20, height: 18)
                .help("Add music, or look through a disk").accessibilityLabel("Add music, or look through a disk")
        }
        if showsSources {
            VStack(alignment: .leading, spacing: 1) {
                sourceNotes
                ForEach(session.diskFolders, id: \.self) { folderRow($0) }
            }
        }
    }

    @ViewBuilder private var sourceNotes: some View {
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
    }

    private var organizing: Bool {
        if case .insight = session.source { return true }
        return session.source == .organize
    }

    private func isClosed(_ group: String) -> Bool { closedGroups.components(separatedBy: "\n").contains(group) }

    private func fold(_ group: String) {
        let closed = closedGroups.components(separatedBy: "\n").filter { !$0.isEmpty }
        withAnimation(MocaMotion.state) { closedGroups = (closed.contains(group) ? closed.filter { $0 != group } : closed + [group]).joined(separator: "\n") }
    }

    /// Opens all its playlists as one page. The arrow shows them under it.
    private func groupRow(_ group: DJPlaylistGroup) -> some View {
        DJSidebarRow(title: group.name, icon: "folder.fill", tint: .secondary, selected: session.source == .group(group.name),
                     expanded: !isClosed(group.name), fold: { fold(group.name) }) { session.open(.group(group.name)) }
            .help("\(group.name) · \(group.lists.count) playlists")
            .takesTrack($draggedList) { list in
                session.put([list], in: group.name)
                if isClosed(group.name) { fold(group.name) }
            }
            .contextMenu {
                Button("Rename Folder…") { session.making = .init(kind: .group, old: group.name) }
                Button("Remove Folder") { session.removeGroup(group.name) }
            }
    }

    @ViewBuilder private func folderRow(_ folder: URL, depth: Int = 0) -> some View {
        let isList = session.playlistURLs.contains(folder)
        sourceRow(session.listName(folder), icon: isList ? "music.note.list" : "folder", count: session.folders[folder]?.count ?? 0,
                  source: .folder(folder), tint: .secondary, depth: depth, carry: isList ? { carry(list: folder) } : nil)
            .help(session.shelf.owns(folder) ? session.listName(folder) : folder.path)
            .takesTrack($draggedTrack) { track in
                if isList { session.add([track], toPlaylist: folder) } else { session.add(track, toFolder: folder) }
            }
            .contextMenu {
                if isList {
                    let current = session.shelf.group(of: folder)
                    Menu("Move to Folder") {
                        ForEach(session.playlistGroups) { group in
                            Button((group.name == current ? "✓ " : "") + group.name) { session.put([folder], in: group.name) }.disabled(group.name == current)
                        }
                        Button("New Playlist Folder…") { session.making = .init(kind: .group, list: folder) }
                    }
                    if current != nil { Button("Take Out of the Folder") { session.put([folder], in: nil) } }
                    if session.shelf.owns(folder) {
                        Divider()
                        Button("Rename Playlist…") { session.making = .init(kind: .playlist, list: folder, old: session.listName(folder)) }
                        Button("Delete Playlist…") { playlistToDelete = folder }
                    }
                } else {
                    let out = session.hiddenCount(in: folder), scanning = session.scanning.contains(folder)
                    Button("Rescan Folder") { addFolders([folder], remember: false) }.disabled(scanning)
                    if out > 0 { Button("Bring Back \(out) Songs Taken Out") { session.showHidden(in: folder) } }
                    Divider()
                    Button("Remove Source…") { sourceToRemove = folder }.disabled(scanning)
                }
            }
        if session.scanFailures.contains(folder) { note(Text("Could not scan folder. Rescan to retry."), depth) }
        if let status = session.playlistStatus[folder] { note(Text(verbatim: status), depth) }
    }

    private func note(_ text: Text, _ depth: Int) -> some View {
        text.font(.caption).foregroundColor(.secondary).padding(.leading, 34 + CGFloat(depth) * 14)
    }

    private func carry(list: URL) -> NSItemProvider {
        let provider = carry(list)
        (draggedTrack, draggedList) = (nil, list)
        return provider
    }

    private var setRows: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(liveSets.current, content: setRow)
            if showsArchived { ForEach(liveSets.archived, content: setRow).opacity(0.7) }
        }
    }

    /// Shows or hides the archived sets, under the others.
    private var archivedButton: some View {
        let shown = showsArchived && showsSets, count = liveSets.archived.count
        return Button {
            withAnimation(MocaMotion.state) { showsArchived = !shown; showsSets = true }
        } label: {
            Image(systemName: shown ? "archivebox.fill" : "archivebox").foregroundStyle(shown ? Color.accentColor : .secondary)
                .frame(width: 20, height: 18).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Archived sets: \(count)").accessibilityLabel("Archived sets: \(count)").accessibilityValue(shown ? "Expanded" : "Collapsed")
    }

    private func setRow(_ item: DJLiveSet) -> some View {
        sourceRow(item.name, icon: item.archived == true ? "archivebox" : "moon.stars", count: item.order.count, source: .liveSet(item.id), tint: item.archived == true ? .secondary : .accentColor)
            .help("\(item.name) · \(item.minutes) min")
            .takesTrack($draggedTrack) { session.add([$0], toSet: item.id) }
            .contextMenu {
                Button("Find New Music for This Set") { session.discoverFrom(.set(item.id)) }.disabled(item.order.isEmpty)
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
        let source = DJSetSource(id: .rekordbox(id), name: playlist.name, tracks: session.rekordboxTracks(id))
        Task { if let set = try? await session.makeSet(playlist.name, from: [source], minutes: nil) { open(set: set, left: session.outOfReach([source])) } }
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

    private func sourceRow(_ title: String, icon: String, count: Int?, source target: DJBrowserSession.Source, tint: Color = .accentColor,
                           depth: Int = 0, carry: (() -> NSItemProvider)? = nil) -> some View {
        var working = false
        if case .folder(let url) = target { working = session.scanning.contains(url) }
        return DJSidebarRow(title: title, icon: icon, tint: tint, count: count.map(String.init),
                            selected: session.source == target || target == .all && (session.source == .favorites || genreShown != nil), depth: depth, working: working, carry: carry) { session.open(target) }
    }

    /// At the right end of the header, on every page.
    private var searchField: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Search everything", text: $session.query).textFieldStyle(.plain)
                .focused($searchFocused)
            if !session.query.isEmpty {
                Button { session.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundColor(.secondary).accessibilityLabel("Clear search")
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 9).frame(height: 28)
        .background(Color.ink.opacity(0.08), in: RoundedRectangle(cornerRadius: 7)).overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color.ink.opacity(0.1)))
    }

    private var trackList: some View {
        GeometryReader { geometry in
            trackList(columns: DJColumns(width: geometry.size.width - (dragFolder == nil ? 0 : 28)))
        }
    }

    private func header(_ title: LocalizedStringKey, _ column: DJTrackSort.Column, trailing: Bool = false) -> some View {
        DJSortHeader(title: title, column: column, sort: Binding(get: { sort }, set: { session.sorts[sortKey] = $0 }), trailing: trailing)
    }

    private func trackList(columns: DJColumns) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if dragFolder != nil {
                    Color.clear.frame(width: 16, height: 1)
                }
                header("Track", .title).frame(maxWidth: .infinity, alignment: .leading)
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
                    Text(session.source == .pending ? "No tracks waiting for metadata." : session.source == .favorites ? "Tracks with 4 and 5 stars show up here." : session.isGroup ? "Drag playlists onto this folder in the left menu." : "Drop the folder containing your audio files to load tracks.")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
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
                        switch session.source {
                        case .folder, .rekordbox, .smart, .tag:
                            DJSuggested(session: session, discover: session.suggested(session.source), urls: tracks, isSet: false, player: store.selected.viewModel)
                                .id(session.source)
                        default: EmptyView()
                        }
                    }
                    .background(DJScrollKeeper(places: session.places, key: [AnyHashable(session.source), AnyHashable(session.query)]))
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
                if !onDisks.isEmpty {
                    DJSearchHeading(title: "On your disks, not in the library")
                    ForEach(onDisks) { song in
                        let there = session.disks.disk(holding: song.url.path)
                        DJDiskSongRow(song: song, inLibrary: false, others: session.disks.others(song), playing: store.selected.viewModel.loadedURL?.standardizedFileURL == song.url,
                                      connected: there?.connected == true, disk: there?.name, add: { session.keep(song.url) }, play: { playTrack(song.url) })
                            .contextMenu { if there?.connected == true { diskMenu(song.url) } }
                    }
                }
            }
            .background(DJScrollKeeper(places: session.places, key: [AnyHashable(session.source), AnyHashable(found.query)]))
        }
    }

    @ViewBuilder
    private func trackRow(_ url: URL, columns: DJColumns) -> some View {
        if let folder = dragFolder {
            row(url, columns: columns, grip: { carry(url) })
            .overlay(alignment: insertion?.after == true ? .bottom : .top) {
                if insertion?.target == url {
                    Rectangle()
                        .fill(Color.accentColor)
                        .frame(height: 2)
                        .allowsHitTesting(false)
                }
            }
            .onDrop(of: [DJCarried.type], delegate: PlaylistRowDrop(
                target: url, dragged: $draggedTrack, insertion: $insertion,
                move: { source, after in
                    guard dragFolder == folder else { return false }
                    return session.moveTrack(folder: folder, source: source, target: url, after: after)
                }))
        } else {
            row(url, columns: columns, grip: nil)
        }
    }

    /// To another place in the list, or to a set, playlist or folder in the left menu.
    private func carry(_ url: URL) -> NSItemProvider {
        (draggedTrack, draggedList) = (url, nil)
        insertion = nil
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: DJCarried.type.identifier, visibility: .ownProcess) { completion in
            completion(Data([1]), nil)
            return nil
        }
        return provider
    }

    @ViewBuilder private func diskMenu(_ url: URL) -> some View {
        Button("Add to Library") { session.keep(url) }
        DJAddMenu(session: session, sets: liveSets, url: url)
        Divider()
        Button("Show Its Folder") { session.open(.disk((url.path as NSString).deletingLastPathComponent)) }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// `said` is why a search shows the track. Everything else known about it is in the card.
    private func row(_ url: URL, columns: DJColumns, said: [String]? = nil, grip: (() -> NSItemProvider)?) -> some View {
        DJBrowserTrackRow(
            url: url,
            tags: said ?? [], main: session.signals.style(url, session.queue.results[url]), partners: session.partners(url).map(session.title),
            vm: store.tabs.first { $0.viewModel.loadedURL?.standardizedFileURL == url }?.viewModel,
            metadata: session.queue.results[url],
            waveformQueue: session.waveformQueue, columns: columns,
            selected: session.selection == url, playing: store.selected.viewModel.loadedURL?.standardizedFileURL == url, peek: peek, grip: grip,
            play: { session.selection = url; playTrack(url, at: $0) })
            .opacity(session.disks.away(url) == nil ? 1 : 0.45)
            .onTapGesture(count: 2) {
                searchFocused = false
                session.selection = url
                playTrack(url)
            }
            .simultaneousGesture(TapGesture().onEnded {
                searchFocused = false
                session.selection = url
            })
            .onDrag { carry(url) } preview: { DJCarriedLabel(title: session.title(url)) }
            .contextMenu {
                Button("Open in Analyze") { open(url) }
                Divider()
                DJAddMenu(session: session, sets: liveSets, url: url)
                if let list = session.playlist(holding: url) {
                    Button("Remove from Playlist") { remove(url, from: list) }
                } else if session.inLibrary(url) {
                    Button("Remove from Library") { session.hide([url]) }
                }
                DJLinkMenu(session: session, url: url, playing: store.selected.viewModel.loadedURL?.standardizedFileURL) { playTrack($0) }
                Button("Find New Music Like This") { session.discoverFrom(.track(session.shown(url))) }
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

    /// The one after it is selected, so the next Delete goes on from there.
    private func remove(_ url: URL, from list: URL) {
        let shown = found.map { ordered($0.hits.map(\.url), for: "found") } ?? tracks, place = shown.firstIndex(of: url)
        session.removeFromPlaylist([url], list)
        guard session.selection == url, let place else { return }
        session.selection = shown.indices.contains(place + 1) ? shown[place + 1] : place > 0 ? shown[place - 1] : nil
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            // Delete takes the selected track out of the playlist on screen, and ⌘Z brings it back.
            if store.showingDJBrowser, !event.isARepeat, let key = PlaybackSpaceShortcut.edits(event, in: windowRef) {
                if key == .delete, let url = session.selection, let list = session.playlist(holding: url) { remove(url, from: list); return nil }
                if key == .undo, case .folder = session.source, let back = session.takeBack { back(); return nil }
            }
            guard store.showingDJBrowser,
                  PlaybackSpaceShortcut.accepts(event, in: windowRef) else { return event }
            if !event.isARepeat {
                let vm = store.selected.viewModel
                if session.source == .discover, query.isEmpty, !vm.isPlaying, session.discover.space() { return nil }
                if let sounding = session.suggestions[session.source], sounding.playing != nil { sounding.hush(); return nil }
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
        if let disk = session.disks.away(url) {
            session.importFeedback = String(localized: "Connect the disk “\(disk)” to play this track")
            return
        }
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
        // On a disk, opening the disk is enough, and it opens every playlist kept there.
        if let disk = session.disks.disks.first(where: { $0.isVolume && !$0.granted && folder.path.hasPrefix($0.root) }) {
            let source = session.source
            session.openDisk(disk)
            session.source = source
            return
        }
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
        if addedPlaylists > 0 { showsFolders = true }
        // A folder dropped in is a source. What the artist wants next is its music in order.
        if addedFolders > 0 { session.source = .organize }
        var feedback: [String] = []
        if addedFiles > 0 { feedback.append(String(localized: "Tracks added: \(addedFiles)")) }
        if addedFolders > 0 { feedback.append(String(localized: "Sources added: \(addedFolders)")) }
        if addedPlaylists > 0 { feedback.append(String(localized: "Playlists added: \(addedPlaylists)")) }
        if duplicates > 0 { feedback.append(String(localized: "Already here: \(duplicates)")) }
        if failed > 0 { feedback.append(String(localized: "Could not be added: \(failed)")) }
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
    let target: URL
    @Binding var dragged: URL?
    @Binding var insertion: PlaylistInsertion?
    let move: (URL, Bool) -> Bool

    func validateDrop(info: DropInfo) -> Bool {
        guard let dragged else { return false }
        return dragged != target && info.hasItemsConforming(to: [DJCarried.type])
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
    /// One line a track, with room to breathe.
    static let height: CGFloat = 32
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
    /// It is the one in the player.
    var playing = false
    let peek: DJPeek
    let grip: (() -> NSItemProvider)?
    /// From a second of it.
    let play: (Double) -> Void

    var body: some View {
        if let vm {
            DJBrowserLoadedRow(vm: vm, url: url, tags: tags, main: main, partners: partners, metadata: metadata, waveformQueue: waveformQueue, columns: columns, selected: selected, playing: playing, peek: peek, grip: grip, play: play)
        } else {
            DJBrowserTrackCells(url: url, tags: tags, main: main, partners: partners, title: DJTrackName(url, title: metadata?.title, artist: metadata?.artist).title,
                                artist: DJTrackName(url, title: metadata?.title, artist: metadata?.artist).artist, duration: metadata?.duration, bpm: metadata?.bpm, key: metadata?.key, genre: metadata?.fileGenre, profile: metadata?.profile, waveformQueue: waveformQueue, columns: columns, selected: selected, player: nil, peek: peek, grip: grip, play: play)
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
    let playing: Bool
    let peek: DJPeek
    let grip: (() -> NSItemProvider)?
    /// From a second of it.
    let play: (Double) -> Void

    var body: some View {
        DJBrowserTrackCells(url: url, tags: tags, main: main, partners: partners, title: vm.embeddedTitle ?? metadata?.title ?? url.deletingPathExtension().lastPathComponent,
                            artist: vm.embeddedArtist ?? metadata?.artist, duration: vm.duration > 0 ? vm.duration : metadata?.duration, // What the list and the sets go by. Playing a track must not change it: some files carry a tempo of 0.
                            bpm: metadata?.bpm ?? vm.displayBPM,
                            key: metadata?.key ?? vm.analyzedCamelot ?? vm.analyzedKey, genre: metadata?.fileGenre, profile: metadata?.profile, waveformQueue: waveformQueue, columns: columns, selected: selected, player: playing ? vm : nil, peek: peek, grip: grip, play: play)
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
    /// The player, in the row it is playing.
    let player: AudioPlayerViewModel?
    let peek: DJPeek
    let grip: (() -> NSItemProvider)?
    /// From a second of it.
    let play: (Double) -> Void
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
                    DJAlbumCover(url: url, size: 24)
                    HStack(spacing: 5) {
                        if let player { DJPlayingMark(vm: player) }
                        Text(title).fontWeight(player == nil ? .regular : .semibold).lineLimit(1)
                    }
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
                DJRowWaveform(queue: waveformQueue, url: url, player: player, length: duration, play: play)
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
        .background(DJRowGround(selected: selected, playing: player != nil))
        .overlay(alignment: .bottom) { Divider().opacity(0.3) }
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
                        Ticking(vm) { Text(vm.formattedCurrentTime) }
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
                if showsMixes { Ticking(vm) { mixLabels }.padding(.top, -6) }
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
