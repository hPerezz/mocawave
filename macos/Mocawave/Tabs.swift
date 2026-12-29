import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Model

/// One open track. Keeps its own player (waveform, cues, stems, labels) and the drawers it had open, so
/// switching tabs never re-analyses anything.
@MainActor
final class PlayerTab: ObservableObject, Identifiable {
    let id = UUID()
    let viewModel: AudioPlayerViewModel
    var openDrawers: Set<InspectorDrawer> = []
    var timelineURL: URL?
    var viewport = StemViewport()
    var folded = Set<StemKind>()
    var selection: Range<Double>?
    var selectionLoop: Range<Double>?
    #if MOCA_LIVE_DEV
    struct AlbumDNAPassage: Equatable {
        let id = UUID()
        let source: URL
        let range: Range<Double>
    }

    @Published private(set) var albumDNAPassage: AlbumDNAPassage?

    func requestAlbumDNAPassage(_ range: Range<Double>, source: URL) {
        albumDNAPassage = AlbumDNAPassage(source: source, range: range)
    }

    func takeAlbumDNAPassage(for source: URL?) -> AlbumDNAPassage? {
        guard let request = albumDNAPassage else { return nil }
        albumDNAPassage = nil
        return request.source == source ? request : nil
    }
    #endif
    var autoGuide = true
    var showSavedStudio = false
    var preferLab = true
    var revisedLab = false

    init(viewModel: AudioPlayerViewModel? = nil) {
        self.viewModel = viewModel ?? AudioPlayerViewModel()
    }

    // Avoid the back-deployed isolated deinit trampoline on older macOS runtimes.
    nonisolated deinit {}

    var isEmpty: Bool { viewModel.loadedURL == nil }
    /// Separating stems or reading MIDI: replacing the song would throw that work away.
    var isWorking: Bool { viewModel.stemsState.isWorking || viewModel.midiState.isWorking }
}

enum PlayerTabSelection {
    static func restore(saved: Range<Double>?, savedLoop: Range<Double>?, sameTrack: Bool,
                        loop: Range<Double>?, duration: Double) -> Range<Double>? {
        if sameTrack && savedLoop == loop { return saved }
        guard let loop, duration > 0 else { return nil }
        return (loop.lowerBound / duration)..<(loop.upperBound / duration)
    }

    static func reveal(_ range: Range<Double>, viewport: inout StemViewport) {
        guard viewport.local(range.lowerBound) < 0 || viewport.local(range.upperBound) > 1 else { return }
        let length = range.upperBound - range.lowerBound
        guard length > 0 else { return }
        let scale = min(viewport.scale, max(1, 0.8 / length))
        viewport.zoom(scale / viewport.scale, around: (range.lowerBound + range.upperBound) / 2)
    }
}

/// The single Mocawave window's tabs. Opening a file (Finder, ⌘O, drop) lands in a tab: the empty one if
/// there is one, the tab already showing that file, or a new tab next to the current one.
/// Only one tab plays at a time: starting one pauses the others.
@MainActor
final class TabStore: ObservableObject {
    static let shared = TabStore()

    @Published private(set) var tabs: [PlayerTab]
    @Published var selectedID: UUID
    /// The app opens on the library, like a DJ's crate. A song opened from the Finder goes to the player instead.
    @Published var showingDJBrowser = true
    /// The page of Settings on screen, or nil when they are closed.
    @Published var settings: DJSettings.Page?

    /// Settings open over the library: the Analyze window is too short for them.
    func openSettings(_ page: DJSettings.Page = .general) {
        showingDJBrowser = true
        settings = page
    }
    /// Folders and playlists opened from the Finder or the Dock, until the library takes them in.
    @Published var incoming: [URL] = []
    #if MOCA_LIVE_DEV
    @Published var showingAlbumDNA = false
    #endif
    private var watchers: [UUID: AnyCancellable] = [:]
    let usesTabs: Bool

    static let supportedContentTypes = ["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"]
        .compactMap { UTType(filenameExtension: $0) }

    init(initialTabs: [PlayerTab] = [], usesTabs: Bool = FeatureFlags.tabs) {
        self.usesTabs = usesTabs
        let first = initialTabs.first ?? PlayerTab()
        tabs = initialTabs.isEmpty ? [first] : initialTabs
        selectedID = first.id
        tabs.forEach(watch)
    }

    var selected: PlayerTab { tabs.first { $0.id == selectedID } ?? tabs[0] }
    var selectedIndex: Int { tabs.firstIndex { $0.id == selectedID } ?? 0 }

    // MARK: Opening

    /// Opens every file in its own tab; the last one is selected (and plays). Without tabs, one file plays
    /// and several go to the library.
    func open(urls: [URL]) {
        if !usesTabs, urls.count > 1 {
            incoming += urls
            showingDJBrowser = true
            return
        }
        if !urls.isEmpty { showingDJBrowser = false }
        for (i, url) in urls.enumerated() { open(url, select: i == urls.count - 1) }
    }

    @discardableResult
    func open(_ url: URL, select: Bool = true, autoplay: Bool = true) -> PlayerTab {
        if let existing = tabs.first(where: { $0.viewModel.loadedURL?.standardizedFileURL == url.standardizedFileURL }) {
            if select { selectedID = existing.id }
            if !usesTabs { dropIdleTabs() }
            return existing
        }
        if !usesTabs { return replace(with: url, autoplay: autoplay) }
        let target: PlayerTab
        if selected.isEmpty {
            target = selected
        } else if let empty = tabs.first(where: \.isEmpty) {
            target = empty
        } else {
            target = PlayerTab()
            tabs.insert(target, at: min(selectedIndex + 1, tabs.count))
            watch(target)
        }
        if select { selectedID = target.id }
        target.viewModel.open(url: url, autoplay: autoplay)
        if !select { target.viewModel.pause() }
        return target
    }

    /// One song at a time: the new one takes the place of the current one. A song still being worked on
    /// finishes out of sight, and leaves the next time something opens.
    private func replace(with url: URL, autoplay: Bool) -> PlayerTab {
        if selected.isWorking {
            selected.viewModel.pause()
            let fresh = PlayerTab()
            tabs.append(fresh)
            watch(fresh)
            selectedID = fresh.id
        }
        let target = selected
        dropIdleTabs()
        objectWillChange.send()   // same tab, another song: the library marks and measures what is loaded
        target.viewModel.open(url: url, autoplay: autoplay)
        return target
    }

    /// Puts a track that is already playing in the place of the selected one, which is given back to play out on its own.
    func handOver(to tab: PlayerTab) -> PlayerTab {
        let old = selected
        watchers[old.id] = nil
        tabs[selectedIndex] = tab
        selectedID = tab.id
        watch(tab)
        return old
    }

    /// Takes back a track that is still being worked on, out of sight.
    func keep(_ tab: PlayerTab) {
        guard !tabs.contains(where: { $0.id == tab.id }) else { return }
        tabs.append(tab)
        watch(tab)
    }

    private func dropIdleTabs() {
        for tab in tabs where tab.id != selectedID && !tab.isWorking { close(tab.id) }
    }

    /// File > Open… (⌘O): several files at once → several tabs.
    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.supportedContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard response == .OK else { return }
            self?.open(urls: panel.urls)
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            panel.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(panel.runModal())
        }
    }

    #if MOCA_LIVE_DEV
    /// Finish previews before scheduling the destination loop. Hidden tabs may still
    /// own the playing transport or have callbacks from a departing MIDI panel.
    func prepareAlbumDNAPassage(from previousID: UUID) {
        for tab in tabs where tab.id == selectedID || tab.id == previousID ||
            tab.viewModel.isPlaying || tab.viewModel.audition != nil ||
            tab.viewModel.auditioningProposal != nil || tab.viewModel.previewUnavailable {
            if tab.id != selectedID, tab.viewModel.isPlaying {
                tab.viewModel.pause()
            }
            tab.viewModel.invalidateAuditionRoute()
        }
    }
    #endif

    // MARK: Tabs

    func newTab() {
        showingDJBrowser = false
        if let empty = tabs.first(where: \.isEmpty) {
            selectedID = empty.id
            return
        }
        let tab = PlayerTab()
        tabs.insert(tab, at: min(selectedIndex + 1, tabs.count))
        watch(tab)
        selectedID = tab.id
    }

    func close(_ id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs[index]
        tab.viewModel.stopAndReset()
        watchers[id] = nil
        tabs.remove(at: index)
        MediaTransport.shared.refresh()
        if tabs.isEmpty {
            let fresh = PlayerTab()
            tabs = [fresh]
            watch(fresh)
            selectedID = fresh.id
        } else if selectedID == id {
            selectedID = tabs[min(index, tabs.count - 1)].id   // the right neighbour, else the left one
        }
    }

    /// ⌘W: closes the tab; on the last, empty tab it closes the window (like a browser).
    func closeSelectedOrWindow() {
        if tabs.count == 1, selected.isEmpty {
            (NSApp.keyWindow ?? NSApp.mainWindow)?.performClose(nil)
        } else {
            close(selectedID)
        }
    }

    func closeAll() {
        tabs.forEach { $0.viewModel.stopAndReset() }
    }

    func select(index: Int) {
        guard !tabs.isEmpty else { return }
        selectedID = tabs[min(max(index, 0), tabs.count - 1)].id
    }

    func selectNext(_ step: Int) {
        guard !tabs.isEmpty else { return }
        selectedID = tabs[(selectedIndex + step + tabs.count) % tabs.count].id
    }

    func move(_ id: UUID, to destination: Int) {
        guard let from = tabs.firstIndex(where: { $0.id == id }) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: min(max(destination, 0), tabs.count))
    }

    private func watch(_ tab: PlayerTab) {
        let id = tab.id
        watchers[id] = tab.viewModel.$isPlaying
            .removeDuplicates()
            .sink { [weak self, weak tab] isPlaying in
                guard let self, let tab else { return }
                if isPlaying {
                    self.pauseAll(except: id)
                    MediaTransport.shared.playbackStarted(in: tab)
                }
                Task { @MainActor in MediaTransport.shared.refresh() }
            }
    }

    private func pauseAll(except id: UUID) {
        for tab in tabs where tab.id != id && tab.viewModel.isPlaying {
            tab.viewModel.pause()
        }
    }
}

// MARK: - Window root

/// The window: browser-style tab strip in the title bar, the selected tab's player below.
struct MocawaveRootView: View {
    @State private var frame = MocaWindowBox()
    @StateObject private var browserSession = DJBrowserSession()
    @ObservedObject var store: TabStore
    /// The library is heavy to build. While the window grows, its outline stands in and keeps the movement smooth.
    @State private var libraryReady = true

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if store.showingDJBrowser {
                ZStack(alignment: .top) {
                    if !libraryReady {
                        DJLibraryOutline(sidebar: browserSession.sidebarVisible, playing: store.selected.viewModel.loadedURL != nil,
                                         bars: browserSession.source == .all).transition(.opacity)
                    } else {
                        DJBrowserView(store: store, session: browserSession, onAnalyze: { store.showingDJBrowser = false })
                            .accessibilityHidden(store.settings != nil)
                            .disabled(store.settings != nil)
                            .environment(\.fileQualities, browserSession.signals.files).environment(\.fileLoudness, browserSession.signals.loudness)
                            .environment(\.heardTracks, browserSession.signals.heard).environment(\.measuredTracks, browserSession.signals.sounds)
                            .environment(\.measureLoudness) { [signals = browserSession.signals] url in _ = await signals.loudness(for: [url]) }
                            .environment(\.opinions, browserSession.signals.opinions).environment(\.opine) { [signals = browserSession.signals] in signals.opine($0, $1) }
                            .environment(\.waveInList) { [waves = browserSession.waveformQueue] in waves.known($0) }
                            .environment(\.genreInList) { [session = browserSession] in session.signals.style($0, session.queue.results[$0]) }
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .transition(.opacity)
                    }
                }
                .overlay {
                    if store.settings != nil {
                        DJSettings(signals: browserSession.signals, page: $store.settings).transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.15), value: store.settings == nil)
                .hangs(atLeast: Self.browserHeight(on: nil))
                .background(MocaTheme.canvas)
                .mocaLook()
                .ignoresSafeArea()
                .configureWindow { window in
                    guard store.showingDJBrowser else { return }
                    configureBrowserWindow(window)
                }
            } else {
                ContentView(tab: store.selected)
                    .id(store.selectedID)
                    .environment(\.heardTracks, browserSession.signals.heard)
                    .environment(\.measuredTracks, browserSession.signals.sounds)
                    .environment(\.measureLoudness) { [signals = browserSession.signals] url in _ = await signals.loudness(for: [url]) }
                    .environment(\.fileQualities, browserSession.signals.files).environment(\.fileLoudness, browserSession.signals.loudness)
                        .environment(\.opinions, browserSession.signals.opinions).environment(\.opine) { [signals = browserSession.signals] in signals.opine($0, $1) }
                        .environment(\.waveInList) { [waves = browserSession.waveformQueue] in waves.known($0) }
                        .environment(\.genreInList) { [session = browserSession] in session.signals.style($0, session.queue.results[$0]) }
            }
        }
        .overlay(alignment: .topTrailing) {
            if !store.showingDJBrowser {
                DJExportNotice(job: browserSession.destinationExport)
                    .padding(.top, 48).padding(.trailing, 16)
            }
        }
        .configureWindow { [frame] in frame.window = $0 }
        // The window takes its new height in the same frame the library comes in, never after it.
        .onChange(of: store.showingDJBrowser) { showing in
            guard showing else { return libraryReady = false }
            if let window = frame.window { configureBrowserWindow(window) } else { libraryReady = true }
        }
        .onAppear { libraryReady = store.showingDJBrowser; browserSession.waveformQueue.fetch = { await DJSetAgent.waves($0) } }
        .task {
            DJCloudCopy.shared.follow(browserSession.shelf)
            await DJCloudCopy.shared.watch()
        }
        .task { await DJToolDesk(session: browserSession, store: store).wait() }
        .configureWindow { window in
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.tabbingMode = .disallowed
        }
        .onChange(of: store.selectedID) { _ in
            let name = store.selected.viewModel.fileName
            (NSApp.keyWindow ?? NSApp.mainWindow)?.title = store.selected.isEmpty ? "Mocawave" : name
        }
    }

    private static func browserHeight(on window: NSWindow?) -> CGFloat {
        let screen = (window ?? NSApp?.mainWindow)?.screen ?? NSScreen.main
        return min(680, screen?.visibleFrame.height ?? 680)
    }

    private func configureBrowserWindow(_ window: NSWindow) {
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? window.frame
        let targetHeight = Self.browserHeight(on: window)
        let width = window.contentRect(forFrameRect: window.frame).width
        let frameHeight = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: targetHeight)).height
        var frame = window.frame
        frame.origin.y = max(visible.minY, min(frame.maxY, visible.maxY) - frameHeight)
        frame.size.height = frameHeight

        // The analysis surface owns a fixed-height window. Update its delegate before resizing;
        // mounting ContentView again restores the selected tab's analysis height.
        (window.delegate as? FixedHeightWindowDelegate)?.fixedHeight = targetHeight
        window.contentMinSize = NSSize(width: window.contentMinSize.width, height: min(targetHeight, window.contentRect(forFrameRect: window.frame).height))
        window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        window.minSize = NSSize(width: window.minSize.width, height: min(window.frame.height, frameHeight))
        window.maxSize = NSSize(width: .greatestFiniteMagnitude, height: max(window.frame.height, frameHeight))
        MocaWindowMotion.shared.move(window, to: frame) { [weak window] in
            guard let window else { return }
            window.minSize = NSSize(width: window.minSize.width, height: frameHeight)
            window.maxSize = NSSize(width: .greatestFiniteMagnitude, height: frameHeight)
            guard store.showingDJBrowser, !libraryReady else { return }
            withAnimation(.easeOut(duration: 0.2)) { libraryReady = true }
        }
    }
}

// MARK: - Tab strip

enum TabStripMetrics {
    /// Room for the traffic lights.
    static let leadingInset: CGFloat = 80
    static let height: CGFloat = 30
    static let tabHeight: CGFloat = 26
    static let minTabWidth: CGFloat = 96
    static let maxTabWidth: CGFloat = 230
    static let addButtonWidth: CGFloat = 28
    static let radius: CGFloat = 8
}

/// Tabs in the title bar, next to the traffic lights. Empty space still drags the window; double-click
/// zooms it (title bar behaviour). The selected tab is a raised card that flows into the top bar below.
struct TabStrip: View {
    @ObservedObject var store: TabStore
    var showsBrowserToggle = false
    @State private var dragging: UUID?
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geo in
            let available = geo.size.width - TabStripMetrics.leadingInset - TabStripMetrics.addButtonWidth - (showsBrowserToggle ? 44 : 16)
            let width = min(TabStripMetrics.maxTabWidth,
                            max(TabStripMetrics.minTabWidth, available / CGFloat(max(store.tabs.count, 1))))
            HStack(alignment: .bottom, spacing: 0) {
                if showsBrowserToggle {
                    DJBrowserToggle(store: store, compact: true)
                        .frame(width: 28, height: TabStripMetrics.tabHeight)
                }
                ForEach(Array(store.tabs.enumerated()), id: \.element.id) { index, tab in
                    TabItem(viewModel: tab.viewModel,
                            isSelected: tab.id == store.selectedID,
                            showsDivider: !isSelectedOrBeforeSelected(index),
                            onSelect: { store.selectedID = tab.id },
                            onClose: { withAnimation(MocaMotion.state) { store.close(tab.id) } })
                        .frame(width: width)
                        .offset(x: dragging == tab.id ? dragOffset : 0)
                        .zIndex(dragging == tab.id ? 1 : 0)
                        .gesture(reorderGesture(for: tab, index: index, width: width))
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                }
                AddTabButton { withAnimation(MocaMotion.state) { store.newTab() } }
                    .frame(width: TabStripMetrics.addButtonWidth, height: TabStripMetrics.tabHeight)
                    .padding(.leading, 4)
                Spacer(minLength: 0)
            }
            .padding(.leading, TabStripMetrics.leadingInset)
            .frame(height: TabStripMetrics.height, alignment: .bottom)
            .background(windowDragArea)
        }
        .frame(height: TabStripMetrics.height)
        .animation(MocaMotion.state, value: store.tabs.map(\.id))
    }

    @ViewBuilder
    private var windowDragArea: some View {
        #if MOCA_SNAPSHOT
        Color.clear
        #else
        WindowDragArea()
        #endif
    }

    /// Dividers sit between unselected tabs only (none touching the raised card), like browser tabs.
    private func isSelectedOrBeforeSelected(_ index: Int) -> Bool {
        let selected = store.selectedIndex
        return index == selected || index + 1 == selected || index == store.tabs.count - 1
    }

    /// Drag a tab sideways to reorder it.
    private func reorderGesture(for tab: PlayerTab, index: Int, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                dragging = tab.id
                dragOffset = value.translation.width
            }
            .onEnded { value in
                let steps = Int((value.translation.width / width).rounded())
                withAnimation(MocaMotion.state) {
                    if steps != 0 { store.move(tab.id, to: index + steps) }
                    dragging = nil
                    dragOffset = 0
                }
                store.selectedID = tab.id
            }
    }
}

struct DJBrowserToggle: View {
    @ObservedObject var store: TabStore
    /// Among the tabs there is only room for the icon.
    var compact = false

    var body: some View {
        Button {
            store.showingDJBrowser.toggle()
        } label: {
            if compact || store.showingDJBrowser {
                Image(systemName: store.showingDJBrowser ? "waveform" : "arrow.left").font(.system(size: 13, weight: .medium)).frame(width: 26, height: 26).contentShape(Rectangle())
            } else {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.left").font(.system(size: 11, weight: .semibold))
                    Text("Plan").font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 11).frame(height: 28)
                .background(Color.primary.opacity(0.09), in: Capsule())
                .contentShape(Capsule())
            }
        }
        .buttonStyle(.plain).fixedSize()
        .tip(store.showingDJBrowser ? "Show Analysis" : "Back to your library and sets")
        .accessibilityLabel(store.showingDJBrowser ? "Show Analysis" : "Plan, back to your library and sets")
    }
}

private struct TabItem: View {
    @ObservedObject var viewModel: AudioPlayerViewModel
    let isSelected: Bool
    let showsDivider: Bool
    let onSelect: () -> Void
    let onClose: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 6) {
            statusIcon
                .frame(width: 12)
            // Name truncates in the middle; the extension always shows (mp3 vs flac vs m4a matters here).
            HStack(spacing: 0) {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(0)
                if let ext = fileExtension {
                    Text("." + ext)
                        .lineLimit(1)
                        .fixedSize()
                        .opacity(0.55)
                        .layoutPriority(1)
                }
            }
            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
            .foregroundColor(.ink.opacity(isSelected ? 0.95 : (hovered ? 0.8 : 0.58)))
            .frame(maxWidth: .infinity, alignment: .leading)
            CloseTabButton(action: onClose)
                .opacity(isSelected || hovered ? 1 : 0)
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: TabStripMetrics.tabHeight)
        .background(background)
        .overlay(alignment: .trailing) {
            if showsDivider && !hovered {
                Rectangle().fill(Color.ink.opacity(0.14)).frame(width: 1, height: 14)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelect)
        .onHover { hovered = $0 }
        .animation(MocaMotion.state, value: hovered)
        .tip(viewModel.loadedURL?.lastPathComponent ?? "New tab")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(viewModel.loadedURL?.lastPathComponent ?? title)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private var title: String {
        guard let url = viewModel.loadedURL else { return "New Tab" }
        return url.deletingPathExtension().lastPathComponent
    }

    private var fileExtension: String? {
        guard let ext = viewModel.loadedURL?.pathExtension, !ext.isEmpty else { return nil }
        return ext.lowercased()
    }

    /// What the tab is doing, so you can tell at a glance without switching: playing, separating stems,
    /// analysing, idle.
    @ViewBuilder
    private var statusIcon: some View {
        if viewModel.isPlaying {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.accentColor)
        } else if let p = viewModel.stemsState.displayProgress, viewModel.stemsState.isWorking {
            ProgressRing(progress: p)
        } else if viewModel.loadedURL == nil {
            Image(systemName: "plus.circle")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.ink.opacity(0.45))
        } else {
            Image(systemName: "waveform")
                .font(.system(size: 9, weight: .semibold))
                .foregroundColor(.ink.opacity(isSelected ? 0.75 : 0.45))
        }
    }

    @ViewBuilder
    private var background: some View {
        if isSelected {
            // No outline: the card is the same surface as the bar below, they read as one piece.
            BrowserTabShape(radius: TabStripMetrics.radius)
                .fill(MocaTheme.tabSelected)
                .padding(.horizontal, -TabStripMetrics.radius)   // the flares reach under the neighbours
        } else if hovered {
            RoundedRectangle(cornerRadius: 6).fill(Color.ink.opacity(0.07)).padding(.vertical, 2)
        }
    }
}

/// Browser tab outline: rounded top corners and concave flares at the bottom, so the tab flows into the bar.
/// `open: true` draws the outline without the bottom edge (for the stroke).
struct BrowserTabShape: Shape {
    var radius: CGFloat
    var open = false

    func path(in rect: CGRect) -> Path {
        let r = radius
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX, y: rect.maxY - r), radius: r,
                 startAngle: .degrees(90), endAngle: .degrees(0), clockwise: true)
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX + 2 * r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX - 2 * r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - 2 * r, y: rect.minY + r), radius: r,
                 startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.maxY - r))
        p.addArc(center: CGPoint(x: rect.maxX, y: rect.maxY - r), radius: r,
                 startAngle: .degrees(180), endAngle: .degrees(90), clockwise: true)
        if !open { p.closeSubpath() }
        return p
    }
}

private struct ProgressRing: View {
    let progress: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.ink.opacity(0.18), lineWidth: 1.5)
            Circle().trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 10, height: 10)
        .tip("Separating stems · \(Int(progress * 100))%")
    }
}

private struct CloseTabButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 7.5, weight: .bold))
                .foregroundColor(.ink.opacity(hovered ? 0.95 : 0.6))
                .frame(width: 16, height: 16)
                .background(Circle().fill(Color.ink.opacity(hovered ? 0.14 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .tip("Close tab (⌘W)")
        .accessibilityLabel("Close tab")
    }
}

private struct AddTabButton: View {
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.ink.opacity(hovered ? 0.95 : 0.6))
                .frame(width: 22, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.ink.opacity(hovered ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .tip("New tab (⌘T)")
        .accessibilityLabel("New tab")
    }
}

/// Empty title-bar space behaves like a title bar: drag moves the window, double-click zooms.
struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        #if MOCA_SNAPSHOT
        NSView()
        #else
        DragView()
        #endif
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                window?.performZoom(nil)
            } else {
                window?.performDrag(with: event)
            }
        }
    }
}

// MARK: - Menu commands

struct TabCommands: Commands {
    let store: TabStore

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { store.openSettings() }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            if store.usesTabs {
                Button("New Tab") { store.newTab() }
                    .keyboardShortcut("t")
            }
            Button("Open…") { store.presentOpenPanel() }
                .keyboardShortcut("o")
            if store.usesTabs {
                Divider()
                // Listed before the system "Close" so ⌘W closes the tab, not the window.
                Button("Close Tab") { store.closeSelectedOrWindow() }
                    .keyboardShortcut("w")
            }
        }
        // In the Window menu: a whole menu cannot be left out before macOS 13, its items can.
        CommandGroup(before: .windowList) {
            if store.usesTabs {
                Button("Show Next Tab") { store.selectNext(1) }
                    .keyboardShortcut(.tab, modifiers: .control)
                Button("Show Previous Tab") { store.selectNext(-1) }
                    .keyboardShortcut(.tab, modifiers: [.control, .shift])
                Button("Next Tab") { store.selectNext(1) }
                    .keyboardShortcut("]", modifiers: [.command, .shift])
                Button("Previous Tab") { store.selectNext(-1) }
                    .keyboardShortcut("[", modifiers: [.command, .shift])
                Divider()
                ForEach(1..<9) { n in
                    Button("Tab \(n)") { store.select(index: n - 1) }
                        .keyboardShortcut(KeyEquivalent(Character("\(n)")), modifiers: .command)
                }
                Button("Last Tab") { store.select(index: store.tabs.count - 1) }
                    .keyboardShortcut("9", modifiers: .command)
            }
        }
    }
}

// MARK: - Drops

extension TabStore {
    /// Files dropped on the window: each one in a tab (the current tab if it's empty).
    func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }
        let group = DispatchGroup()
        var urls = [URL?](repeating: nil, count: fileProviders.count)
        let lock = NSLock()
        for (i, provider) in fileProviders.enumerated() {
            group.enter()
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                let url = (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) } ?? (item as? URL)
                lock.lock(); urls[i] = url; lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            // Our own stem exports dragged back over the window (a lane drag that ended here) aren't tracks
            // to open: without this, letting go of a stem over Mocawave opened it as a new tab.
            let exports = StemExport.root.standardizedFileURL.path
            let found = urls.compactMap { $0 }.filter { !$0.standardizedFileURL.resolvingSymlinksInPath().path.hasPrefix(exports) }
            let supported = Set(["mp3", "wav", "aac", "m4a", "flac", "aif", "aiff"])
            MainActor.assumeIsolated {
                self?.open(urls: found.filter { supported.contains($0.pathExtension.lowercased()) })
            }
        }
        return true
    }
}
