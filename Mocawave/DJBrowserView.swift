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
    let queue = DJAnalysisQueue()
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
                    DJBrowserPlayer(vm: store.selected.viewModel, onAnalyze: onAnalyze)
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
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Track").frame(maxWidth: .infinity, alignment: .leading)
                Text("Artist").frame(width: 140, alignment: .leading)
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
                            DJBrowserTrackRow(
                                url: url,
                                vm: store.tabs.first { $0.viewModel.loadedURL?.standardizedFileURL == url }?.viewModel,
                                metadata: session.queue.results[url],
                                query: session.query, selected: session.selection == url)
                                .onTapGesture(count: 2) { open(url) }
                                .onTapGesture { session.selection = url }
                                .contextMenu { Button("Open in Analyze") { open(url) } }
                        }
                    }
                }
            }
        }
        .frame(maxHeight: .infinity)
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
                session.folders[url] = results
                session.queue.enqueue(results)
                session.scanning.remove(url)
            }
        }
    }

    nonisolated private static func audioFiles(in root: URL) -> [URL] {
        let supported = Set(["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"])
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                         options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return [] }
        return files.compactMap { item -> URL? in
            guard let url = item as? URL, supported.contains(url.pathExtension.lowercased()),
                  (try? url.resourceValues(forKeys: Set(keys)).isRegularFile) == true else { return nil }
            return url.standardizedFileURL
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
}

private struct DJBrowserTrackRow: View {
    let url: URL
    let vm: AudioPlayerViewModel?
    let metadata: DJTrackMetadata?
    let query: String
    let selected: Bool

    var body: some View {
        if let vm {
            DJBrowserLoadedRow(vm: vm, url: url, metadata: metadata, query: query, selected: selected)
        } else {
            DJBrowserTrackCells(url: url, title: metadata?.title ?? url.deletingPathExtension().lastPathComponent,
                                artist: metadata?.artist, duration: metadata?.duration, bpm: nil, key: nil, query: query, selected: selected)
        }
    }
}

private struct DJBrowserLoadedRow: View {
    @ObservedObject var vm: AudioPlayerViewModel
    let url: URL
    let metadata: DJTrackMetadata?
    let query: String
    let selected: Bool

    var body: some View {
        DJBrowserTrackCells(url: url, title: vm.embeddedTitle ?? metadata?.title ?? url.deletingPathExtension().lastPathComponent,
                            artist: vm.embeddedArtist ?? metadata?.artist, duration: vm.duration > 0 ? vm.duration : metadata?.duration, bpm: vm.bpm ?? vm.analyzedBPM,
                            key: vm.analyzedKey, query: query, selected: selected)
    }
}

private struct DJBrowserTrackCells: View {
    let url: URL
    let title: String
    let artist: String?
    let duration: Double?
    let bpm: Int?
    let key: String?
    let query: String
    let selected: Bool

    private var durationText: String {
        guard let duration, duration.isFinite, duration >= 0, duration < Double(Int.max) else { return "—" }
        let seconds = Int(duration)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        let fields = [title, artist ?? "", bpm.map(String.init) ?? "", key ?? ""]
        if query.isEmpty || fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            HStack(spacing: 12) {
                HStack(spacing: 9) {
                    Image(systemName: "waveform")
                        .foregroundColor(.secondary)
                    Text(title).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(artist ?? "—").lineLimit(1).frame(width: 140, alignment: .leading)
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
            ProgressView(value: vm.progress)
                .progressViewStyle(.linear)
                .frame(height: 4)
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08), lineWidth: 1))
    }
}
