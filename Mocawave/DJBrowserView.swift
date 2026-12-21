import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DJBrowserSession: ObservableObject {
    enum Source: Equatable {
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
                Text("Track").frame(maxWidth: .infinity, alignment: .leading)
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
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(tracks, id: \.self) { url in
                            trackRow(url, showWaveform: showWaveform)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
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
