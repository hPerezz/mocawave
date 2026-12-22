import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct DJSetPlannerView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var session: DJBrowserSession
    let store: TabStore
    let library: DJLiveSetStore
    let initial: [URL]
    let savedSource: URL?
    let snapshot: [URL]
    let id: UUID
    @State private var sources: [URL]
    @State private var orders: [[URL]]
    @State private var option: Int
    private struct ReorderDrag {
        let token = UUID()
        let option: Int
        let source: URL
        let order: [URL]
        let displayed: [URL]
    }
    @State private var dragged: ReorderDrag?
    @State private var stale = false
    @State private var automatic = true
    fileprivate static let reorder = UTType(exportedAs: "wave.mocawave.set-reorder")
    @State private var generating = false
    @State private var edited = false
    @State private var confirmReset = false
    private var urls: [URL] { orders[option] }
    private var pool: [[URL]] {
        sources.map { url in
            if url == Self.all { return initial }
            if let rows = session.folders[url], !rows.isEmpty { return rows }
            return url == savedSource ? snapshot : []
        }
    }
    private static let all = URL(fileURLWithPath: "/")
    private var poolURLs: [URL] {
        var seen = Set<URL>()
        return pool.flatMap { $0 }.filter { seen.insert($0).inserted }
    }
    @State private var name: String
    @State private var minutes = 120
    @State private var anchor: URL?
    @State private var offset = "0:00"
    @State private var at = 60
    @State private var saving = false
    @State private var saved: URL?
    @State private var message: String?
    @State private var entries: [DJTimedSet.Entry] = []
    @State private var problem: String?
    @State private var planning: Task<Void, Never>?

    init(session: DJBrowserSession, store: TabStore, urls: [URL], title: String, library: DJLiveSetStore, draft: DJLiveSet?) {
        self.session = session
        self.store = store
        self.library = library
        var seen = Set<URL>()
        let tracks = (draft?.orders ?? []).flatMap { $0 }.filter { seen.insert($0).inserted }
        self.snapshot = tracks
        self.savedSource = draft?.sources.count == 1 ? draft?.sources.first : nil
        self.initial = draft == nil ? urls : tracks
        id = draft?.id ?? UUID()
        let source: URL
        if case .folder(let url) = session.source { source = url } else { source = Self.all }
        _sources = State(initialValue: draft?.sources ?? [source])
        _orders = State(initialValue: draft?.orders ?? Array(repeating: urls, count: 3))
        _name = State(initialValue: draft?.name ?? title + " Set")
        _minutes = State(initialValue: draft?.minutes ?? 120)
        _at = State(initialValue: draft?.at ?? 60)
        _anchor = State(initialValue: draft?.anchor)
        _offset = State(initialValue: draft?.offset ?? "0:00")
        _option = State(initialValue: draft?.selected ?? 0)
        _edited = State(initialValue: draft != nil)
    }

    private func metadataDurations(for urls: [URL]) -> [URL: Double] {
        var durations = [URL: Double]()
        for url in urls {
            durations[url] = session.queue.results[url]?.duration
        }
        return durations
    }

    private var orderDurations: [URL: Double] {
        var durations = metadataDurations(for: urls)
        for tab in store.tabs {
            let vm = tab.viewModel
            if let url = vm.loadedURL?.standardizedFileURL, vm.duration.isFinite, vm.duration > 0,
               !(durations[url].map { $0.isFinite && $0 > 0 } ?? false) {
                durations[url] = vm.duration
            }
        }
        return durations
    }

    private var orderProgress: DJSetScanProgress {
        DJSetScanProgress(urls: urls, durations: orderDurations, pending: Set(session.queue.pending))
    }

    private var poolProgress: DJSetScanProgress {
        DJSetScanProgress(urls: poolURLs, durations: metadataDurations(for: poolURLs), pending: Set(session.queue.pending))
    }

    private func retry(_ urls: Set<URL>) {
        session.queue.enqueue(urls.filter(\.isFileURL))
    }

    private func scanStatus(_ title: String, _ progress: DJSetScanProgress) -> some View {
        HStack {
            ProgressView(value: Double(progress.ready.count), total: Double(max(1, progress.total)))
                .frame(width: 80)
            Text("\(title): \(progress.ready.count)/\(progress.total) ready")
            if !progress.queued.isEmpty { Text("\(progress.queued.count) queued") }
            if !progress.missing.isEmpty {
                Text("\(progress.missing.count) missing/failed").foregroundStyle(.orange)
                Button("Retry") { retry(progress.missing) }
            }
        }
        .font(.caption)
    }

    private func generate() {
        guard !generating, let impact else { return }
        let groups = pool, meta = session.queue.results, key = anchor
        let target = Double(minutes*60), point = Double(at*60)
        guard !groups.isEmpty, groups.allSatisfy({ !$0.isEmpty }) else {
            message = "Select available playlists first."; return
        }
        guard poolProgress.complete else {
            message = "Waiting for track durations. Rescan missing files before generating."; return
        }
        automatic = false
        message = nil
        generating = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                DJSetOptions.generate(sources: groups, metadata: meta, target: target, anchor: key, impact: impact, at: point)
            }.value
            generating = false
            guard result.count == 3 else { message = "Could not build options."; return }
            stale = false
            orders = result
            edited = false
            refresh()
        }
    }

    private func saveDraft() {
        do {
            try library.save(DJLiveSet(id: id, name: name, sources: sources, orders: orders, selected: option,
                                       minutes: minutes, anchor: anchor, offset: offset, at: at))
            edited = true
            message = "Saved in Live Sets"
        } catch { message = error.localizedDescription }
    }

    private var sourceControls: some View {
        HStack {
            Menu {
                ForEach([Self.all] + Set(session.folders.keys).union(sources).subtracting([Self.all]).sorted(by: { $0.path < $1.path }), id: \.self) { url in
                    Button {
                        if sources.contains(url) { sources.removeAll { $0 == url } }
                        else { sources.append(url) }
                        if let anchor, !poolURLs.contains(anchor) { self.anchor = nil }
                        stale = true
                        automatic = false
                        refresh()
                    } label: {
                        Label(url == Self.all ? "Current selection" : url.lastPathComponent,
                              systemImage: sources.contains(url) ? "checkmark" : "circle")
                    }
                }
            } label: { Text("Sources (\(sources.count))") }.frame(width: 126)
            Text("\(poolURLs.count) unique tracks").foregroundStyle(.secondary)
            Spacer()
            Button("Generate A / B / C") {
                if edited { confirmReset = true } else { generate() }
            }.confirmationDialog("Replace all three orders?", isPresented: $confirmReset) {
                Button("Replace orders", role: .destructive) { generate() }
            }
        }
    }

    private func time(_ seconds: Double) -> String {
        let value = Int((seconds * 10).rounded())
        return String(format: "%02d:%02d:%02d.%d", value / 36000, value / 600 % 60, value / 10 % 60, value % 10)
    }

    private var impact: Double? {
        guard anchor != nil else { return 0 }
        let parts = offset.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let m = Int(parts[0]), (0...1440).contains(m),
              let s = Double(parts[1]), s >= 0, s < 60 else { return nil }
        return Double(m * 60) + s
    }

    private func refresh() {
        guard !saving, saved == nil else { return }
        planning?.cancel()
        planning = nil
        entries = []
        message = nil
        guard !stale else { problem = "Generate options to apply source changes."; return }
        guard let impact else { problem = "Use m:ss.s for the track position."; return }
        let durations = orderDurations
        guard orderProgress.complete else {
            problem = nil
            return
        }
        problem = "Calculating set…"
        let list = urls, durationMap = durations, target = Double(minutes * 60), key = anchor, point = Double(at * 60)
        planning = Task {
            do {
                try await Task.sleep(nanoseconds: 140_000_000)
                let result = try await Task.detached(priority: .userInitiated) {
                    try DJTimedSet.plan(urls: list, durations: durationMap, target: target,
                                        anchor: key, impact: impact, at: point)
                }.value
                guard !Task.isCancelled else { return }
                entries = result
                problem = nil
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }

    private var displayRows: [DJTimedSet.Entry] {
        entries.isEmpty ? urls.map { .init(url: $0, start: 0, duration: 0, overlap: 0) } : entries
    }

    private func reason(_ url: URL) -> String {
        guard let i = urls.firstIndex(of: url), i > 0,
              let a = session.queue.results[urls[i - 1]], let b = session.queue.results[url] else { return url.lastPathComponent }
        return DJSonicOrder.reason(a, b)
    }

    private func startDrag(_ source: URL) -> NSItemProvider {
        let drag = ReorderDrag(option: option, source: source, order: urls, displayed: displayRows.map(\.url))
        dragged = drag
        let data = Data(drag.token.uuidString.utf8)
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: Self.reorder.identifier, visibility: .ownProcess) { done in
            done(data, nil)
            return nil
        }
        return provider
    }

    private func drop(_ destination: URL, edge: DJSetReorder.Edge, providers: [NSItemProvider]) -> Bool {
        guard let drag = dragged, drag.option == option,
              !stale, !generating, !saving, saved == nil,
              drag.order == urls, drag.displayed == displayRows.map(\.url),
              let provider = providers.first,
              let moved = DJSetReorder.moving(drag.source, to: destination, edge: edge,
                                             in: urls, displayed: drag.displayed) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: Self.reorder.identifier) { data, _ in
            DispatchQueue.main.async {
                guard let data, String(data: data, encoding: .utf8) == drag.token.uuidString,
                      dragged?.token == drag.token, drag.option == option,
                      !stale, !generating, !saving, saved == nil,
                      drag.order == urls, drag.displayed == displayRows.map(\.url) else { return }
                dragged = nil
                orders[option] = moved
                edited = true
                automatic = false
                refresh()
            }
        }
        return true
    }

    private func prepare() {
        if automatic && !edited && !generating && poolProgress.complete {
            generate()
        } else { refresh() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Live Set").font(.title2.bold())
            Text("Combine playlists, generate options, then drag tracks to fine-tune each order.")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("Set name", text: $name)
                    Stepper("\(minutes) min", value: $minutes, in: 15...480, step: 5).fixedSize()
                }
                sourceControls
                Picker("Anchor track", selection: $anchor) {
                    Text("None").tag(nil as URL?)
                    ForEach(poolURLs, id: \.self) { url in
                        Text(url.deletingPathExtension().lastPathComponent).tag(Optional(url))
                    }
                }
                if let anchor {
                    HStack {
                        Text("Track position")
                        TextField("m:ss.s", text: $offset).frame(width: 80)
                        if store.selected.viewModel.loadedURL?.standardizedFileURL == anchor {
                            Button("Use playhead") {
                                let tenths = Int((store.selected.viewModel.currentTime * 10).rounded())
                                offset = String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
                            }
                        }
                        Spacer()
                        Stepper("At minute \(at) of set", value: $at, in: 1...minutes)
                    }
                }
            }
            .disabled(saving || saved != nil || generating)
            Picker("Order", selection: $option) {
                    Text("A · Source").tag(0)
                    Text("B · Similarity").tag(1)
                    Text("C · Energy").tag(2)
                }.pickerStyle(.segmented)
            .disabled(saving || saved != nil || generating)
            if generating {
                ProgressView("Building orders…").controlSize(.small)
            }
            Divider()
            if !stale && !orderProgress.complete { scanStatus("Selected order", orderProgress) }
            if !poolProgress.complete && (stale || poolProgress != orderProgress) {
                scanStatus("Source pool", poolProgress)
            }
            if let problem {
                Text(problem).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if !stale {
                HStack {
                    Text("\(entries.count) of \(urls.count) tracks").bold()
                    let shortCount = entries.enumerated().filter { DJTimedSet.needsRehearsal($0.element, at: $0.offset) }.count
                    if shortCount > 0 {
                        Label("\(shortCount) to rehearse", systemImage: "exclamationmark.circle")
                            .font(.caption).foregroundStyle(.orange)
                            .help("Incoming overlaps under 10 seconds at the displayed precision.")
                            .accessibilityLabel("\(shortCount) transitions to rehearse: incoming overlaps under 10 seconds")
                    }
                    Spacer()
                    Text(entries.isEmpty ? "" : "Planned  " + time(Double(minutes * 60))).monospacedDigit()
                }
                HStack {
                    Text("SET TIME").frame(width: 96, alignment: .leading)
                    Text("TRACK")
                    Spacer()
                    Text("OVERLAP")
                }.font(.caption.bold()).foregroundStyle(.secondary)
                ScrollView {
                    LazyVStack(spacing: 7) {
                        ForEach(Array(displayRows.enumerated()), id: \.element.url) { index, item in
                            HStack {
                                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                                    .onDrag { startDrag(item.url) }
                                DJSetDropRow(onDrop: { edge, providers in
                                    drop(item.url, edge: edge, providers: providers)
                                }) {
                                    HStack {
                                        Text(entries.isEmpty ? "—" : time(item.start)).monospacedDigit().frame(width: 96, alignment: .leading)
                                        if item.url == anchor { Image(systemName: "flag.fill").foregroundStyle(.orange) }
                                        Text(item.url.deletingPathExtension().lastPathComponent).lineLimit(1)
                                        Spacer()
                                        if !entries.isEmpty && DJTimedSet.needsRehearsal(item, at: index) {
                                            Image(systemName: "exclamationmark.circle")
                                                .foregroundStyle(.orange)
                                                .help("Rehearse this incoming transition: overlap under 10 seconds.")
                                                .accessibilityLabel("Rehearse incoming transition: overlap under 10 seconds")
                                        }
                                        Text(entries.isEmpty ? "—" : DJTimedSet.displayedOverlap(item.overlap)).monospacedDigit().foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .help(reason(item.url))
                        }
                    }
                }.frame(minHeight: 76, maxHeight: .infinity).disabled(saving || generating || saved != nil)
            }
            Spacer(minLength: 0)
            if let message { Text(message).foregroundStyle(.orange) }
            Text("M3U8, Rekordbox XML and CSV in Music/Mocawave/Sets. Mix cues are timing guides. Fades are manual.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button(saved == nil ? "Cancel" : "Done") { dismiss() }.disabled(saving || generating)
                Spacer()
                if let saved {
                    Button("Show in Finder") { NSWorkspace.shared.open(saved) }
                    Button("Open playlist") { showPlaylist(saved) }.keyboardShortcut(.defaultAction)
                } else {
                    if saving { ProgressView().controlSize(.small) }
                    Button("Save set") { saveDraft() }.disabled(saving || generating || stale || urls.isEmpty)
                    Button("Export M3U8 + Rekordbox") { save() }
                        .disabled(saving || generating || stale || entries.isEmpty || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(22).frame(width: 650, height: 598)
        .interactiveDismissDisabled(saving || generating)
        .onChange(of: option) { _ in dragged = nil; refresh() }
        .onChange(of: orders) { _ in dragged = nil }
        .onChange(of: sources) { _ in dragged = nil }
        .onChange(of: generating) { _ in dragged = nil }
        .onChange(of: saving) { _ in dragged = nil }
        .onDisappear { dragged = nil }
        .onAppear {
            retry(orderProgress.missing.union(poolProgress.missing))
            prepare()
        }
        .onChange(of: minutes) { value in at = min(at, value); refresh() }
        .onChange(of: anchor) { _ in offset = "0:00"; refresh() }
        .onChange(of: offset) { _ in refresh() }
        .onChange(of: at) { _ in refresh() }
        .onChange(of: poolProgress) { progress in
            if progress.complete && saved == nil && !saving && !generating { prepare() }
        }
        .onChange(of: orderProgress) { _ in
            if !generating { refresh() }
        }
        .onChange(of: poolURLs) { _ in
            retry(poolProgress.missing)
        }
    }

    private func showPlaylist(_ folder: URL) {
        do {
            guard let url = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "m3u8" }) else { throw CocoaError(.fileNoSuchFile) }
            _ = try session.importPlaylist(url)
            session.refreshPlaylists()
            session.source = .folder(url.standardizedFileURL)
            session.query = ""
            session.selection = nil
            dismiss()
        } catch { message = error.localizedDescription }
    }

    private func save() {
        guard !saving, impact != nil, let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first else { return }
        let plan = entries, title = name + " - " + ["A","B","C"][option], key = anchor, metadata = session.queue.results, impactTime = Double(at * 60)
        let directory = session.queue.cacheDirectory
        var open = [URL: [Cue]]()
        for tab in store.tabs {
            if let url = tab.viewModel.loadedURL?.standardizedFileURL { open[url] = tab.viewModel.cues }
        }
        saving = true
        Task {
            defer { saving = false }
            let closed = await DJClosedAnalysis.lookupForExport(plan.map(\.url).filter { open[$0] == nil }, metadataDirectory: directory)
            let cues = open.merging(closed.mapValues(\.cues)) { first, _ in first }
            do {
                saved = try await Task.detached(priority: .utility) {
                    try DJTimedSetExport.save(name: title, entries: plan, metadata: metadata, cues: cues,
                                              anchor: key, impact: impactTime, musicRoot: music.resolvingSymlinksInPath())
                }.value
                message = nil
            } catch { message = error.localizedDescription }
        }
    }
}


/// Two drop zones provide explicit insertion edges beside the visible track.
private struct DJSetDropRow<Content: View>: View {
    let onDrop: (DJSetReorder.Edge, [NSItemProvider]) -> Bool
    @ViewBuilder var content: Content
    @State private var before = false
    @State private var after = false

    var body: some View {
        content
            .padding(.vertical, 3)
            .overlay {
                VStack(spacing: 0) {
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onDrop(of: [DJSetPlannerView.reorder], isTargeted: $before) { onDrop(.before, $0) }
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onDrop(of: [DJSetPlannerView.reorder], isTargeted: $after) { onDrop(.after, $0) }
                }
            }
            .overlay(alignment: .top) {
                if before { Capsule().fill(Color.accentColor).frame(height: 3).allowsHitTesting(false) }
            }
            .overlay(alignment: .bottom) {
                if after { Capsule().fill(Color.accentColor).frame(height: 3).allowsHitTesting(false) }
            }
    }
}
