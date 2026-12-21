import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DJBrowserSession: ObservableObject {
    enum Source: Hashable {
        case all
        case opened
        case pending
        case folder(URL)
    }

    let folderStore = DJFolderStore()
    let playlistOrder = DJPlaylistOrder()
    let queue = DJAnalysisQueue()
    let waveformQueue = DJWaveformQueue()
    private var queueObservation: AnyCancellable?
    private var restored = false
    @Published var bookmarkError = false

    init() {
        queueObservation = queue.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
    }

    func restoreFolders() -> [URL] {
        guard !restored else { return [] }
        restored = true
        let urls = folderStore.restore()
        objectWillChange.send()
        return urls
    }

    private var openURLs = Set<URL>()
    @Published private(set) var allTracks: [URL] = []

    func updateOpenTracks(_ urls: [URL]) {
        openURLs = Set(urls)
        rebuildCollection()
        queue.enqueue(urls)
    }

    private func rebuildCollection() {
        allTracks = openURLs.union(folders.values.flatMap { $0 }).sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    @Published var folders: [URL: [URL]] = [:] {
        didSet { rebuildCollection() }
    }
    @Published var scanning: Set<URL> = []
    @Published var source: Source = .all
    @Published var query = ""
    @Published var selection: URL?
    @Published var sidebarVisible = true
}

struct DJBrowserView: View {
    @ObservedObject var store: TabStore
    @ObservedObject var session: DJBrowserSession
    let onAnalyze: () -> Void
    @State private var dropTargeted = false
    @State private var draggedTrack: URL?
    @State private var insertion: PlaylistInsertion?

    private var reorderFolder: URL? {
        guard session.query.isEmpty, case .folder(let folder) = session.source,
              !session.scanning.contains(folder) else { return nil }
        return folder
    }

    private var openTracks: [URL] {
        store.tabs.compactMap { $0.viewModel.loadedURL?.standardizedFileURL }
    }

    private var tracks: [URL] {
        let urls: Set<URL>
        switch session.source {
        case .all: return session.allTracks
        case .opened: urls = Set(openTracks)
        case .pending: return session.queue.pending
        case .folder(let url): return session.folders[url] ?? []
        }
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    var body: some View {
        HStack(spacing: 0) {
            if session.sidebarVisible {
                sidebar
                    .frame(width: 224)
                    .background(.regularMaterial)
                Divider()
            }
            VStack(spacing: 0) {
                HStack(spacing: 24) {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    session.sidebarVisible.toggle()
                                }
                            } label: {
                                Image(systemName: "sidebar.left")
                                    .font(.system(size: 15, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .help(session.sidebarVisible ? "Hide sidebar" : "Show sidebar")
                            Text("Library")
                                .font(.system(size: 26, weight: .semibold))
                        }
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .foregroundColor(.secondary)
                            TextField("Search tracks", text: $session.query)
                                .textFieldStyle(.plain)
                            if !session.query.isEmpty {
                                Button { session.query = "" } label: {
                                    Image(systemName: "xmark.circle.fill")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(9)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
                        .frame(maxWidth: 320)
                    }
                    Spacer()
                    DJBrowserPlayer(vm: store.selected.viewModel, waveformQueue: session.waveformQueue, onAnalyze: onAnalyze)
                        .frame(width: 280)
                }
                .padding(20)
                Divider()
                trackList
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(.thinMaterial)
        .onAppear {
            addFolders(session.restoreFolders(), remember: false)
            session.updateOpenTracks(openTracks)
        }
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
            sourceRow("All tracks", icon: "music.note.list", count: session.allTracks.count, source: .all)
            sourceRow("Open tracks", icon: "rectangle.on.rectangle", count: openTracks.count, source: .opened)
            sourceRow("Metadata queue", icon: "list.bullet", count: session.queue.pending.count, source: .pending)
            if !session.queue.failed.isEmpty {
                Text("\(session.queue.failed.count) tracks could not be read")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }

            HStack {
                Text("Folders")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                Spacer()
                Button(action: pickFolders) { Image(systemName: "plus") }
                    .buttonStyle(.plain)
                    .help("Add folders")
            }
            .padding(.horizontal, 10)
            .padding(.top, 16)
            if session.folderStore.unavailableCount > 0 {
                Text("Some saved folders are unavailable. Reconnect them or add them again.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }
            if session.bookmarkError {
                Text("A folder could not be saved for the next session.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(session.folders.keys.sorted { $0.path < $1.path }, id: \.self) { folder in
                        sourceRow(folder.lastPathComponent, icon: "folder", count: session.folders[folder]?.count ?? 0,
                                  source: .folder(folder))
                            .help(folder.path)
                    }
                }
            }
            Spacer(minLength: 8)
            Button(action: pickFolders) {
                VStack(spacing: 8) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title2)
                    Text("Drop folders here")
                        .font(.callout.weight(.medium))
                    Text("or browse for folders")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 18)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9))
                .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.secondary.opacity(0.35),
                       style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private func sourceRow(_ title: String, icon: String, count: Int, source target: DJBrowserSession.Source) -> some View {
        Button {
            session.source = target
            session.selection = nil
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
            trackList(showWaveform: geometry.size.width >= (reorderFolder == nil ? 720 : 748))
        }
    }

    private func trackList(showWaveform: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if reorderFolder != nil {
                    Color.clear.frame(width: 16, height: 1)
                }
                HStack(spacing: 8) {
                    Text("Track")
                    Spacer(minLength: 0)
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
                Text("Artist").frame(width: 140, alignment: .leading)
                if showWaveform {
                    Text("Waveform").frame(width: 124, alignment: .leading)
                }
                Text("Time").frame(width: 58, alignment: .trailing)
                Text("BPM").frame(width: 62, alignment: .trailing)
                Text("Key").frame(width: 72, alignment: .trailing)
            }
            .font(.caption.weight(.semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(Color.primary.opacity(0.035))
            Divider()
            if tracks.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "music.note.list")
                        .font(.system(size: 35, weight: .light))
                        .foregroundColor(.secondary)
                    Text("No tracks")
                        .font(.headline)
                    Text(session.source == .pending ? "No tracks waiting for metadata." : "Add a folder or open an audio file to get started.")
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(tracks, id: \.self) { url in
                                trackRow(url, showWaveform: showWaveform)
                                    .id(url)
                            }
                        }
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
            var energy: Int?
            if case .ready(let info) = vm.trackInfo {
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
            guard let cached = closed[url] else { continue }
            cacheCount += 1
            analyzed[url] = DJNextTrack.Track(url: url, bpm: cached.bpm,
                                             camelot: cached.camelot, energy: nil)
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
    private func trackRow(_ url: URL, showWaveform: Bool) -> some View {
        if let folder = reorderFolder {
            row(url, showWaveform: showWaveform, grip: {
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
                    guard reorderFolder == folder, let current = session.folders[folder] else { return false }
                    session.folders[folder] = session.playlistOrder.move(folder: folder, tracks: current,
                                                                        source: source, target: url, after: after)
                    return true
                }))
        } else {
            row(url, showWaveform: showWaveform, grip: nil)
        }
    }

    private func row(_ url: URL, showWaveform: Bool, grip: (() -> NSItemProvider)?) -> some View {
        DJBrowserTrackRow(
            url: url,
            vm: store.tabs.first { $0.viewModel.loadedURL?.standardizedFileURL == url }?.viewModel,
            metadata: session.queue.results[url],
            waveformQueue: session.waveformQueue, showWaveform: showWaveform,
            query: session.query, selected: session.selection == url, grip: grip)
            .onTapGesture(count: 2) { open(url) }
            .onTapGesture { session.selection = url }
            .contextMenu { Button("Open in Analyze") { open(url) } }
    }

    private func clearPlaylistDrag() {
        draggedTrack = nil
        insertion = nil
    }

    private func open(_ url: URL) {
        session.selection = url
        store.open(url)
        onAnalyze()
    }

    private func pickFolders() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK {
            addFolders(panel.urls)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                guard let url = (item as? Data).flatMap({ URL(dataRepresentation: $0, relativeTo: nil) }) ?? (item as? URL)
                else { return }
                DispatchQueue.main.async {
                    addFolders([url])
                }
            }
        }
        return !providers.isEmpty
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
                let results = await Task.detached(priority: .utility) { Self.audioFiles(in: url) }.value
                let ordered = session.playlistOrder.restore(folder: url, scanned: results)
                session.folders[url] = ordered
                session.queue.enqueue(ordered)
                session.scanning.remove(url)
            }
        }
    }

    nonisolated private static func audioFiles(in root: URL) -> [URL] {
        let supported = Set(["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"])
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        return files.compactMap { item -> URL? in
            guard let url = item as? URL, supported.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true, values.isSymbolicLink == false else { return nil }
            return url.standardizedFileURL
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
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
        insertion = PlaylistInsertion(target: target, after: info.location.y >= 17.5)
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
        return move(dragged, info.location.y >= 17.5)
    }
}

private struct DJBrowserTrackRow: View {
    let url: URL
    let vm: AudioPlayerViewModel?
    let metadata: DJTrackMetadata?
    let waveformQueue: DJWaveformQueue
    let showWaveform: Bool
    let query: String
    let selected: Bool
    let grip: (() -> NSItemProvider)?

    var body: some View {
        if let vm {
            DJBrowserLoadedRow(vm: vm, url: url, metadata: metadata, waveformQueue: waveformQueue, showWaveform: showWaveform, query: query, selected: selected, grip: grip)
        } else {
            DJBrowserTrackCells(url: url, title: metadata?.title ?? url.deletingPathExtension().lastPathComponent,
                                artist: metadata?.artist, duration: metadata?.duration, bpm: nil, key: nil, waveformQueue: waveformQueue, showWaveform: showWaveform, query: query, selected: selected, grip: grip)
        }
    }
}

private struct DJBrowserLoadedRow: View {
    @ObservedObject var vm: AudioPlayerViewModel
    let url: URL
    let metadata: DJTrackMetadata?
    let waveformQueue: DJWaveformQueue
    let showWaveform: Bool
    let query: String
    let selected: Bool
    let grip: (() -> NSItemProvider)?

    var body: some View {
        DJBrowserTrackCells(url: url, title: vm.embeddedTitle ?? metadata?.title ?? url.deletingPathExtension().lastPathComponent,
                            artist: vm.embeddedArtist ?? metadata?.artist, duration: vm.duration > 0 ? vm.duration : metadata?.duration, bpm: vm.bpm ?? vm.analyzedBPM,
                            key: vm.analyzedKey, waveformQueue: waveformQueue, showWaveform: showWaveform, query: query, selected: selected, grip: grip)
    }
}

private struct DJBrowserTrackCells: View {
    let url: URL
    let title: String
    let artist: String?
    let duration: Double?
    let bpm: Int?
    let key: String?
    let waveformQueue: DJWaveformQueue
    let showWaveform: Bool
    let query: String
    let selected: Bool
    let grip: (() -> NSItemProvider)?

    private var durationText: String {
        guard let duration, duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "—" }
        let seconds = Int(duration)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        let fields = [title, artist ?? "", bpm.map(String.init) ?? "", key ?? ""]
        if query.isEmpty || fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            HStack(spacing: 12) {
                if let grip {
                    Image(systemName: "line.3.horizontal")
                        .foregroundColor(.secondary)
                        .frame(width: 16, height: 35)
                        .contentShape(Rectangle())
                        .help("Drag to reorder playlist")
                        .onDrag(grip)
                }
                HStack(spacing: 9) {
                    Image(systemName: "waveform")
                        .foregroundColor(.secondary)
                    Text(title).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(artist ?? "—").lineLimit(1).frame(width: 140, alignment: .leading)
                if showWaveform {
                    DJWaveformThumbnail(queue: waveformQueue, url: url)
                        .frame(width: 124, height: 25)
                        .id(url)
                }
                Text(durationText).monospacedDigit().frame(width: 58, alignment: .trailing)
                Text(bpm.map(String.init) ?? "—").frame(width: 62, alignment: .trailing)
                Text(key ?? "—").lineLimit(1).frame(width: 72, alignment: .trailing)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 18)
            .frame(height: 35)
            .background(selected ? Color.accentColor.opacity(0.19) : .clear)
            .overlay(alignment: .bottom) { Divider().opacity(0.45) }
            .contentShape(Rectangle())
            .help(url.path)
        }
    }
}

private struct DJBrowserPlayer: View {
    @ObservedObject var vm: AudioPlayerViewModel
    let waveformQueue: DJWaveformQueue
    let onAnalyze: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Image(systemName: "waveform")
                    .font(.title3)
                    .frame(width: 32, height: 32)
                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(vm.embeddedTitle ?? vm.loadedURL?.deletingPathExtension().lastPathComponent ?? "No track loaded")
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if let artist = vm.embeddedArtist {
                        Text(artist).font(.caption).foregroundColor(.secondary).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                Button(action: vm.togglePlay) {
                    Image(systemName: vm.isPlaying ? "pause.fill" : "play.fill")
                        .frame(width: 20)
                }
                .disabled(vm.loadedURL == nil)
                .help(vm.isPlaying ? "Pause" : "Play")
                Button(action: onAnalyze) { Image(systemName: "arrow.up.right") }
                    .disabled(vm.loadedURL == nil)
                    .help("Analyze track")
            }
            if let url = vm.loadedURL?.standardizedFileURL {
                DJWaveformThumbnail(queue: waveformQueue, url: url, progress: vm.progress)
                    .frame(height: 22)
                    .id(url)
            } else {
                ProgressView(value: 0.0)
                    .progressViewStyle(.linear)
                    .frame(height: 4)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}

// Each on-screen thumbnail holds a demand reference independently of its row.
private struct DJWaveformThumbnail: View {
    @ObservedObject var queue: DJWaveformQueue
    let url: URL
    var progress: Double? = nil

    var body: some View {
        let samples = queue.results[url] ?? []
        let position = progress.flatMap { $0.isFinite ? min(max($0, 0), 1) : nil }
        Canvas { context, size in
            let center = size.height / 2
            let axis = CGRect(x: 0, y: center, width: size.width, height: 1)
            context.fill(Path(axis), with: .color(Color.primary.opacity(0.12)))

            let step = size.width / CGFloat(max(samples.count, 1))
            let barWidth = max(0.6, step * 0.68)
            let playedWidth = position.map { CGFloat($0) * size.width }
            for (index, sample) in samples.enumerated() {
                let x = (CGFloat(index) + 0.5) * step
                let amplitude = CGFloat(min(max(sample, 0), 1))
                let barHeight = max(1, amplitude * (size.height - 2))
                let rect = CGRect(x: x - barWidth / 2, y: center - barHeight / 2,
                                  width: barWidth, height: barHeight)
                let opacity: Double = (playedWidth.map { x <= $0 } ?? false) ? 0.85 : 0.36
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2),
                             with: .color(Color.primary.opacity(opacity)))
            }

            if let playedWidth {
                let x = min(max(playedWidth, 0.5), size.width - 0.5)
                let playhead = CGRect(x: x - 0.5, y: 0, width: 1, height: size.height)
                context.fill(Path(playhead), with: .color(Color.primary.opacity(0.9)))
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .onAppear { queue.request(url) }
        .onDisappear { queue.release(url) }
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
        let cached = await DJClosedAnalysis.lookup(urls.filter { open[$0] == nil },
                                                  metadataDirectory: metadataDirectory)
        guard !Task.isCancelled, showing else { return }
        let closed = cached.mapValues {
            DJRekordboxPlan.Source(duration: $0.duration, cues: $0.cueAnalysis?.cues ?? [])
        }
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
            Text("Later tracks within 4% BPM, with matching, adjacent or relative keys. Local energy breaks ties.")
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
                Text("File tags")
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
            return "Hover for track details · Click to select"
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
            context.fill(Path(boundary), with: .color(Color.black.opacity(0.4)))
            if segment.url == selection || segment.url == hoveredURL {
                let rect = CGRect(x: x, y: 0, width: width, height: size.height)
                let outline = segment.url == selection ? Color.white : Color.white.opacity(0.55)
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
