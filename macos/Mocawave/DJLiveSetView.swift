import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A live set opened like a playlist: moments and tracks in running order, the bench below them and
/// the whole night drawn at the bottom. Every change is saved as it happens and can be undone.
struct DJLiveSetView: View {
    @ObservedObject var session: DJBrowserSession
    @ObservedObject var store: TabStore
    @ObservedObject var library: DJLiveSetStore
    @ObservedObject var signals: DJSignalQueue
    @ObservedObject private var mixer = DJAutoMixer.shared
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot
    let id: UUID
    /// What the search found, while there is one.
    let found: DJSearchFound?
    /// Plays a track, from a given second when the preview asks for one.
    let play: (URL, Double?) -> Void
    /// Moves to a second of a track and keeps playing or stays paused, as it was.
    let seek: (URL, Double) -> Void
    let analyze: (URL) -> Void

    @State private var dragged: URL?
    @State private var insertion: Insertion?
    /// Held, not observed: the list must not be drawn again for every move of the pointer.
    @State private var carry = DJSetCarry()
    @GestureState private var holding = false
    @State private var fixes: [DJSetComposer.Fix] = []
    /// The best place for each track on the bench, so the list says which ones have one.
    @State private var places: [URL: DJSetPlace] = [:]

    private struct PlacesInput: Equatable {
        let set: DJLiveSet?
        let durations: [URL: Double]
        let read: Int, measured: Int, bars: Int
    }
    @State private var composing = false
    @State private var benchOpen = true
    @State private var showExport = false
    /// The mix being asked about, while it is fresh in the ear.
    @State private var asked: DJAutoMixer.Change?
    @State private var explaining = false
    @State private var fileDrop = false
    @State private var picking: Picking?
    /// A list of tracks open for one row: to take its place, or to go beside it.
    private struct Picking: Equatable { let url: URL; let way: DJReplaceView.Way }

    enum Insertion: Equatable {
        case track(URL, after: Bool)
        case moment(UUID)
        case bench
    }

    private struct FixInput: Equatable {
        let set: DJLiveSet?
        let durations: [URL: Double]
        let bars: [URL: DJBars]
    }

    private var set: DJLiveSet? { library.sets.first { $0.id == id } }

    private func durations(_ set: DJLiveSet) -> [URL: Double] {
        var result: [URL: Double] = [:]
        for url in set.order + (set.bench ?? []) {
            if let value = session.queue.results[url]?.duration, value.isFinite, value > 0 { result[url] = value }
        }
        for tab in store.tabs {
            let vm = tab.viewModel
            if let url = vm.loadedURL?.standardizedFileURL, result[url] == nil, vm.duration.isFinite, vm.duration > 0 {
                result[url] = vm.duration
            }
        }
        return result
    }

    var body: some View {
        if let set {
            let lengths = durations(set)
            let schedule = DJSetSchedule(set, durations: lengths, bars: signals.bars)
            VStack(spacing: 0) {
                if set.moments == nil {
                    VStack(spacing: 10) {
                        ProgressView()
                        Text("Reading the tracks of this set…").foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    status(set, schedule: schedule, durations: lengths)
                    Divider()
                    ScrollViewReader { proxy in
                        GeometryReader { geometry in
                            list(set, schedule: previewed(set, durations: lengths) ?? schedule, wide: geometry.size.width >= 760)
                        }
                        Divider()
                        DJSetPreview(set: set, schedule: schedule, metadata: session.queue.results, signals: signals,
                                     waveforms: session.waveformQueue, vm: store.selected.viewModel,
                                     selection: session.selection,
                                     select: { url in
                                         session.selection = url
                                         if let moment = set.moments?.first(where: { $0.tracks.contains(url) }) { session.foldedMoments.remove(moment.id) }
                                         withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(url, anchor: .center) }
                                     },
                                     play: { url, seconds in session.selection = url; play(url, seconds) }, seek: seek,
                                     accessory: AnyView(exportButton(set, schedule: schedule)))
                            .onAppear { reveal(in: set, proxy); revealPreview(in: set, proxy) }
                            .onChange(of: session.reveal) { _ in reveal(in: self.set ?? set, proxy) }
                            .onChange(of: session.revealsPreview) { _ in revealPreview(in: self.set ?? set, proxy) }
                            .onChange(of: session.preview) { _ in revealPreview(in: self.set ?? set, proxy) }
                    }
                }
            }
            .onAppear { open(set); listen(); mixer.follow(schedule.slots, bars: signals.bars, in: store) }
            .onChange(of: schedule) { mixer.follow($0.slots, bars: signals.bars, in: store) }
            // The highlight goes along with the music, unless the artist is looking at another track.
            .onChange(of: mixer.change) { change in if let change, session.selection == change.from { session.selection = change.to } }
            .onChange(of: session.queue.pending.count) { _ in adoptIfReady(); listen() }
            .onChange(of: picking) { session.holdsPlayer = $0 != nil && (session.holdsPlayer || store.selected.viewModel.loadedURL == nil) }
            .onDisappear { session.holdsPlayer = false }
            .onChange(of: set.order + (set.bench ?? [])) { urls in session.queue.enqueue(missing(urls)); listen() }
            .task(id: FixInput(set: set, durations: lengths, bars: signals.bars)) { await suggest(set, durations: lengths) }
            .task(id: PlacesInput(set: set, durations: lengths, read: session.queue.results.count, measured: signals.labels.count, bars: signals.bars.count)) {
                await findPlaces(set, durations: lengths)
            }
            // The night changed: what was being shown for a benched track no longer holds.
            .onChange(of: set) { now in
                if let shown = session.preview, shown.set == id, now.order.contains(shown.track) || now.bench?.contains(shown.track) == true { session.preview = nil }
            }
            .background(shortcuts)
            .onDrop(of: [.fileURL], isTargeted: $fileDrop) { providers in
                DJLibraryImport.collect(providers) { urls in add(files: urls.compactMap { $0 }) }
                return true
            }
            .overlay {
                if fileDrop {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2).padding(3)
                        .allowsHitTesting(false)
                }
            }
        } else {
            Text("This set is no longer here.").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Scrolls to the place being shown, once, by the track beside it: rows not built yet can only be found by their track.
    private func revealPreview(in set: DJLiveSet, _ proxy: ScrollViewProxy) {
        guard session.revealsPreview, let shown = session.preview, shown.set == id,
              let moment = set.moments?.first(where: { $0.id == shown.place.moment.id }) else { return }
        session.foldedMoments.remove(moment.id)
        DispatchQueue.main.async {
            session.revealsPreview = false
            withAnimation(.easeOut(duration: 0.25)) {
                if let near = shown.place.before ?? moment.tracks.last { proxy.scrollTo(near, anchor: .center) }
                else { proxy.scrollTo(moment.id, anchor: .center) }
            }
        }
    }

    /// The night with the track being shown in it, so every time and mix on the list is the one it would have.
    private func previewed(_ set: DJLiveSet, durations: [URL: Double]) -> DJSetSchedule? {
        guard let shown = session.preview, shown.set == id, !set.order.contains(shown.track) else { return nil }
        var next = set, durations = durations
        next.insert(shown.track, moment: shown.place.moment.id, before: shown.place.before)
        if let length = session.queue.results[shown.track]?.duration, length > 0 { durations[shown.track] = length }
        return DJSetSchedule(next, durations: durations, bars: signals.bars)
    }

    /// The track in the place it would take, between the two it would play with.
    @ViewBuilder
    private func preview(before url: URL?, in moment: DJSetMoment, set: DJLiveSet, schedule: DJSetSchedule) -> some View {
        if let shown = session.preview, shown.set == id, shown.place.moment.id == moment.id,
           url == shown.place.before.flatMap({ moment.tracks.contains($0) ? $0 : nil }) {
            DJLandingFrame(fit: shown.place.fit, title: title(shown.track),
                           starts: DJSetClock.text(schedule.slots.first { $0.url == shown.track }?.start ?? shown.place.start, start: set.startsAt),
                           add: { add(shown.track, at: shown.place) },
                           cancel: {
                               session.preview = nil
                               // Back to where it was asked from.
                               if set.bench?.contains(shown.track) == true { session.reveal = shown.track }
                           })
                .padding(.vertical, 3)
                .transition(.opacity)
        }
    }

    /// Brings a track that was just added into view, unfolding its moment.
    private func reveal(in set: DJLiveSet, _ proxy: ScrollViewProxy) {
        guard let url = session.reveal else { return }
        if let moment = set.moments?.first(where: { $0.tracks.contains(url) }) { session.foldedMoments.remove(moment.id) }
        else if set.bench?.contains(url) != true { return }
        DispatchQueue.main.async {
            session.reveal = nil
            withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(url, anchor: .center) }
        }
    }

    // MARK: Loading

    private func missing(_ urls: [URL]) -> [URL] { urls.filter { session.queue.results[$0] == nil } }

    /// Energy, style and sections of the tracks on screen, once their tempo is known.
    private func listen() {
        guard let set else { return }
        signals.request((set.order + (set.bench ?? [])).filter { session.queue.results[$0] != nil }) { session.queue.results[$0]?.bpm }
    }

    private func open(_ set: DJLiveSet) {
        session.queue.enqueue(missing(set.moments == nil ? set.orders.flatMap { $0 } : set.order + (set.bench ?? [])))
        adoptIfReady()
    }

    /// Drafts from earlier builds become moments once their lengths are known, so the split is by time.
    private func adoptIfReady() {
        guard var draft = set, draft.moments == nil else { return }
        let pending = Set(session.queue.pending)
        guard !draft.order.contains(where: { session.queue.results[$0] == nil && pending.contains($0) }) else { return }
        draft.adoptMoments(durations: durations(draft))
        try? library.save(draft)
    }

    private func suggest(_ set: DJLiveSet, durations: [URL: Double]) async {
        guard set.moments != nil, set.order.allSatisfy({ durations[$0] != nil }) else { fixes = []; return }
        let metadata = session.queue.results, bars = signals.bars
        let found = await Task.detached(priority: .userInitiated) {
            DJSetComposer.fixes(set, durations: durations, metadata: metadata, bars: bars)
        }.value
        if !Task.isCancelled { fixes = found }
    }

    private func findPlaces(_ set: DJLiveSet, durations: [URL: Double]) async {
        guard set.moments != nil, let bench = set.bench, !bench.isEmpty else { places = [:]; return }
        // Readings arrive one by one, and edits come in bursts.
        try? await Task.sleep(nanoseconds: 250_000_000)
        let metadata = session.queue.results, energies = tenths(set.order + bench), bars = signals.bars, rubs = signals.rubs(set.order + bench, metadata)
        var found: [URL: DJSetPlace] = [:]
        for track in bench where metadata[track] != nil {
            guard !Task.isCancelled else { return }
            found[track] = await Task.detached(priority: .utility) {
                DJSetPlace.best(track, in: set, durations: durations, metadata: metadata, energies: energies, bars: bars, rubs: rubs, limit: 1).first
            }.value
        }
        if !Task.isCancelled, places != found { places = found }
    }

    private func tenths(_ tracks: [URL]) -> [URL: Int] {
        Dictionary(tracks.compactMap { url in signals.energy(url, session.queue.results[url]).map { (url, $0.tenths) } }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Editing

    private func edit(_ change: (inout DJLiveSet) -> Void) { library.edit(id, change) }

    private func compose(_ set: DJLiveSet, durations: [URL: Double]) {
        let metadata = session.queue.results, energies = energies(set), bars = signals.bars, rubs = signals.rubs(set.order + (set.bench ?? []), metadata)
        composing = true
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                DJSetComposer.compose(set, durations: durations, metadata: metadata, energies: energies, bars: bars, rubs: rubs)
            }.value
            composing = false
            guard self.set == set else { return }
            edit { $0 = result }
        }
    }

    private func energies(_ set: DJLiveSet) -> [URL: Double] {
        Dictionary((set.order + (set.bench ?? [])).compactMap { url in
            signals.energy(url, session.queue.results[url]).map { (url, Double($0.tenths) / 10) }
        }, uniquingKeysWith: { first, _ in first })
    }

    private func smooth(_ index: Int) {
        let metadata = session.queue.results, energies = set.map(energies) ?? [:]
        edit { set in
            let previous = set.moments?.prefix(index).flatMap(\.tracks).last
            DJSetComposer.smooth(&set, moment: index, after: previous, metadata: metadata, energies: energies)
        }
    }

    /// Files and folders become candidates on the bench, and stay in the library for next time.
    private func add(files: [URL]) {
        var found: [URL] = []
        for original in files {
            switch DJLibraryImport.kind(of: original) {
            case .audio:
                _ = try? session.importFile(original)
                found.append(original)
            case .folder:
                try? session.folderStore.remember(original)
                found += (try? DJBrowserView.audioFiles(in: original)) ?? []
            case .playlist:
                _ = try? session.importPlaylist(original)
                session.refreshPlaylists()
                found += session.folders[original.standardizedFileURL] ?? []
            case .unsupported: break
            }
        }
        session.finishFileBatch()
        add(found, to: nil)
    }

    private func add(_ tracks: [URL], to moment: UUID?) {
        session.queue.enqueue(missing(tracks.map(\.standardizedFileURL)))
        edit { $0.add(tracks, moment: moment) }
        benchOpen = benchOpen || moment == nil
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Add to set")
        panel.allowedContentTypes = DJLibraryImport.audioExtensions.union(DJLibraryImport.playlistExtensions)
            .compactMap { UTType(filenameExtension: $0) }
        if panel.runModal() == .OK { add(files: panel.urls) }
    }

    private var shortcuts: some View {
        Group {
            Button("") { nudge(-1) }.keyboardShortcut(.upArrow, modifiers: .option)
            Button("") { nudge(1) }.keyboardShortcut(.downArrow, modifiers: .option)
            Button("", action: undo).keyboardShortcut("z", modifiers: .command)
        }
        .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
    }

    private func nudge(_ step: Int) {
        guard let track = session.selection else { return }
        edit { $0.nudge(track, by: step) }
    }

    // MARK: Actions

    /// The same things Moca does when asked, for whoever prefers a menu or has no Moca.
    @ViewBuilder
    private func byHand(_ set: DJLiveSet, durations: [URL: Double]) -> some View {
        Menu("Length: \(String(format: "%d:%02d h", set.minutes / 60, set.minutes % 60))") {
            ForEach([60, 90, 120, 150, 180, 240, 300, 360], id: \.self) { value in
                Button((value == set.minutes ? "✓ " : "") + String(format: "%d:%02d h", value / 60, value % 60)) {
                    edit { $0.minutes = value; $0.at = min($0.at, value) }
                }
            }
        }
        Menu(set.startsAt.map { "Starts at: \(DJSetClock.wall($0))" } ?? "Starts at") {
            Button((set.startsAt == nil ? "✓ " : "") + String(localized: "No clock, count from zero")) { edit { $0.startsAt = nil } }
            Divider()
            ForEach(Array(stride(from: 12 * 60, to: 36 * 60, by: 30)), id: \.self) { value in
                Button((set.startsAt == value % 1440 ? "✓ " : "") + DJSetClock.wall(value)) { edit { $0.startsAt = value % 1440 } }
            }
        }
        if let anchor = set.anchor {
            Menu("\(title(anchor)) lands at") {
                ForEach(Array(stride(from: 5, through: set.minutes, by: 5)), id: \.self) { value in
                    Button((value == set.at ? "✓ " : "") + DJSetClock.text(Double(value * 60), start: set.startsAt)) { edit { $0.at = value } }
                }
            }
        }
        Divider()
        Button("Add Files or Folders…", action: pickFiles)
        Menu("Add from Library") {
            ForEach(session.folders.keys.sorted { $0.path < $1.path }, id: \.self) { folder in
                Button("\(folder.deletingPathExtension().lastPathComponent) (\(session.folders[folder]?.count ?? 0))") {
                    add(session.folders[folder] ?? [], to: nil)
                }
            }
        }
        .disabled(session.folders.isEmpty)
        Button(composing ? "Arranging…" : "Arrange by Energy, Tempo and Key") { compose(set, durations: durations) }
            .disabled(composing || set.order.count + (set.bench?.count ?? 0) < 2 || !session.queue.pending.isEmpty)
        Button("Find Voices and Solos") { signals.findParts(set.order) }
            .disabled(!signals.astra || signals.parting != nil && signals.parting?.problem == nil || signals.unheardParts(set.order).isEmpty)
        Divider()
        Button("Undo Last Change", action: undo).disabled(!library.canUndo(id))
    }

    private func exportButton(_ set: DJLiveSet, schedule: DJSetSchedule) -> some View {
        Button { showExport = true } label: { Label("Export", systemImage: "square.and.arrow.up") }
            .disabled(set.order.isEmpty || schedule.slots.contains(where: \.estimated))
            .help("Send this set to rekordbox")
            .popover(isPresented: $showExport, arrowEdge: .top) {
                DJSetExportView(session: session, store: store, library: library, signals: signals, item: .set(id))
            }
    }

    /// ⌘Z belongs to the text being written, when there is any.
    private func undo() {
        if NSApp.keyWindow?.firstResponder is NSText { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) } else { library.undo(id) }
    }

    /// Makes a track the anchor, with its own measured drop as the impact.
    private func anchor(_ url: URL) {
        Task {
            let seconds = await session.names.impact(url, session: session)
            edit { if $0.order.contains(url) { $0.anchor = url; $0.offset = DJLiveSet.offsetText(seconds) } }
        }
    }

    private func playhead(_ url: URL) -> Double? {
        let vm = store.selected.viewModel
        return vm.loadedURL?.standardizedFileURL == url ? vm.currentTime : nil
    }

    // MARK: Status

    private func status(_ set: DJLiveSet, schedule: DJSetSchedule, durations: [URL: Double]) -> some View {
        let reading = schedule.slots.filter(\.estimated).count
        let failed = set.order.filter { session.queue.failed.contains($0) }.count
        var summary: (text: String, icon: String, color: Color)
        if set.order.isEmpty {
            summary = (String(localized: "Drag tracks here, or ask for the set in Claude or ChatGPT."), "arrow.up.to.line", .secondary)
        } else if failed > 0 {
            summary = (String(localized: "\(failed) tracks could not be read. Check that the files are still there."), "exclamationmark.triangle.fill", .orange)
        } else if reading > 0 {
            summary = (String(localized: "Reading \(reading) tracks…"), "clock", .secondary)
        } else if let anchor = set.anchor, let landing = schedule.landing {
            let name = title(anchor)
            if schedule.anchorDrift == 0 {
                let wait = Int((schedule.slots.first?.start ?? 0).rounded())
                let tail = (wait > 0 ? " · " + String(localized: "press play \(wait)s in") : "") + (schedule.endDrift == 0 ? "" : " · " + ending(schedule))
                summary = (String(localized: "\(name) lands at \(DJSetClock.text(landing, start: set.startsAt))") + tail,
                           "checkmark.circle.fill", schedule.endDrift == 0 ? .green : .orange)
            } else {
                summary = (schedule.anchorDrift > 0 ? String(localized: "\(name) lands \(DJSetClock.length(abs(schedule.anchorDrift))) late") : String(localized: "\(name) lands \(DJSetClock.length(abs(schedule.anchorDrift))) early"),
                           "exclamationmark.circle.fill", .orange)
            }
        } else if schedule.endDrift == 0 {
            summary = (String(localized: "Fills \(DJSetClock.length(schedule.end)) exactly"), "checkmark.circle.fill", .green)
        } else {
            summary = (ending(schedule), "exclamationmark.circle.fill", .orange)
        }
        // The right length is not a good set yet when two neighbours fight.
        let clashes = failed > 0 || reading > 0 ? 0 : zip(set.order, schedule.slots.dropFirst()).filter { a, b in
            DJDropFit(side(b.url), after: side(a), before: nil).rubbed(by: rubs(a, b.url, b.mix)).light == .no
        }.count
        if clashes > 0 {
            summary = (summary.text + " · " + (clashes == 1 ? String(localized: "1 mix clashes") : String(localized: "\(clashes) mixes clash")), "exclamationmark.circle.fill", .orange)
        }
        return HStack(spacing: 8) {
            if let asked, set.order.contains(asked.from), set.order.contains(asked.to) {
                DJMixAsk(from: title(asked.from), to: title(asked.to), said: signals.mixes[asked.from, asked.to],
                         opine: { signals.opineMix(asked.from, asked.to, $0) }, writing: $explaining, close: { self.asked = nil })
                    .id(asked.to)
            } else {
                Image(systemName: summary.icon).foregroundStyle(summary.color)
                Text(summary.text).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            ForEach(fixes.prefix(2)) { fix in
                Button { edit { $0 = fix.result } } label: { Text(label(fix)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 210) }
                    .help(help(fix, set: set))
            }
            Toggle(isOn: $mixer.isOn) { Text("Auto Mix").fontWeight(.medium) }.toggleStyle(.switch).controlSize(.mini).fixedSize()
                .help("The next track comes in by itself at the dashed line, on the beat")
            Text(set.order.count == 1 ? "1 track" : "\(set.order.count) tracks").foregroundStyle(.secondary).fixedSize()
            Menu { byHand(set, durations: durations) } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("Length, start time, files and undo").accessibilityLabel("Set options")
        }
        .font(.system(size: 12)).controlSize(.small)
        .padding(.horizontal, 18).frame(height: 28)
        .background(Color.primary.opacity(0.025))
        .task(id: mixer.change) {
            guard let change = mixer.change, signals.mixes[change.from, change.to] == nil else { return asked = nil }
            asked = change
            try? await Task.sleep(nanoseconds: 90_000_000_000)
            while explaining, !Task.isCancelled { try? await Task.sleep(nanoseconds: 2_000_000_000) }
            if !Task.isCancelled { asked = nil }
        }
    }

    private func ending(_ schedule: DJSetSchedule) -> String {
        schedule.endDrift > 0 ? String(localized: "the set runs \(DJSetClock.length(schedule.endDrift)) over")
            : String(localized: "the set ends \(DJSetClock.length(-schedule.endDrift)) short")
    }

    private func label(_ fix: DJSetComposer.Fix) -> String {
        switch fix.kind {
        case .bench: return String(localized: "Take out \(title(fix.track))")
        case .add: return String(localized: "Add \(title(fix.track))")
        case .swap: return String(localized: "Swap in \(title(fix.track))")
        }
    }

    private func help(_ fix: DJSetComposer.Fix, set: DJLiveSet) -> String {
        var parts = [label(fix)]
        if case .swap(let out) = fix.kind { parts.append(String(localized: "in place of \(title(out))")) }
        if set.anchor != nil, fix.anchorDrift == 0 { parts.append(String(localized: "so the anchor lands on time")) }
        else if fix.endDrift == 0 { parts.append(String(localized: "so the set ends on time")) }
        return parts.joined(separator: " ")
    }

    private func title(_ url: URL) -> String {
        DJTrackName(url, title: session.queue.results[url]?.title, artist: nil).title
    }

    // MARK: List

    private func list(_ set: DJLiveSet, schedule: DJSetSchedule, wide: Bool) -> some View {
        ScrollView {
            Group {
                if let found { results(found, set: set, schedule: schedule, wide: wide) } else { rows(set, schedule: schedule, wide: wide) }
            }
            .background(DJSetCarryAnchor(carry: carry))
            .background(DJScrollKeeper(places: session.places, key: set.id, yields: session.reveal != nil || session.revealsPreview))
            .overlay(alignment: .topLeading) { DJSetCarryCard(carry: carry, url: dragged, title: dragged.map(title) ?? "") }
            .coordinateSpace(name: DJSetSpots.space)
            .onPreferenceChange(DJSetSpots.self) { [carry] spots in carry.spots = spots }
            // On the whole list, so a row that scrolls away does not take the gesture with it.
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .named(DJSetSpots.space))
                .updating($holding) { _, holding, _ in holding = true }
                .onChanged(carryTrack)
                .onEnded { _ in letGo() })
            .onChange(of: holding) { held in if !held { DispatchQueue.main.async { if !holding { stopCarrying() } } } }
            .onDisappear(perform: stopCarrying)
        }
    }

    private func rows(_ set: DJLiveSet, schedule: DJSetSchedule, wide: Bool) -> some View {
        let moments = set.moments ?? []
        return LazyVStack(spacing: 0) {
            ForEach(Array(moments.enumerated()), id: \.element.id) { index, moment in
                header(moment, index: index, set: set, schedule: schedule)
                if !session.foldedMoments.contains(moment.id) {
                    ForEach(moment.tracks, id: \.self) { url in
                        preview(before: url, in: moment, set: set, schedule: schedule)
                        if let position = schedule.slots.firstIndex(where: { $0.url == url }) {
                            row(url, slot: schedule.slots[position],
                                previous: position > 0 ? schedule.slots[position - 1].url : nil,
                                set: set, wide: wide)
                                .id(url)
                        }
                    }
                    preview(before: nil, in: moment, set: set, schedule: schedule)
                    if moment.tracks.isEmpty {
                        Text("Drag tracks here").font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 30)
                            .overlay { if insertion == .moment(moment.id), let fit = landing(in: set) { DJLandingFrame(fit: fit, title: dragged.map(title) ?? "") } }
                            .spot(.moment(moment.id))
                    }
                }
            }
            bench(set, wide: wide)
            suggested
            Color.clear.frame(height: 24)
        }
    }

    /// The tracks found: the ones in the set in running order, then the ones waiting, then the rest of the library, ready to be added.
    private func results(_ found: DJSearchFound, set: DJLiveSet, schedule: DJSetSchedule, wide: Bool) -> some View {
        let hits = Set(found.hits.map(\.url)), waiting = (set.bench ?? []).filter { hits.contains(session.shown($0)) }
        let held = Set((set.order + (set.bench ?? [])).map(session.shown))
        let inside = schedule.slots.indices.filter { hits.contains(session.shown(schedule.slots[$0].url)) }
        let others = found.hits.map(\.url).filter { !held.contains($0) }, alike = found.alike.map(\.url).filter { !held.contains($0) }
        return LazyVStack(spacing: 0) {
            if !inside.isEmpty {
                DJSearchHeading(title: "In this set")
                ForEach(inside, id: \.self) { slot in
                    row(schedule.slots[slot].url, slot: schedule.slots[slot], previous: slot > 0 ? schedule.slots[slot - 1].url : nil, set: set, wide: wide)
                        .id(schedule.slots[slot].url)
                }
            }
            group("Bench", waiting, set: set, wide: wide)
            group("In your library", others, set: set, wide: wide)
            group("Sounds alike in your library", alike, set: set, wide: wide)
            Color.clear.frame(height: 24)
        }
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, _ tracks: [URL], set: DJLiveSet, wide: Bool) -> some View {
        if !tracks.isEmpty {
            DJSearchHeading(title: title)
            ForEach(tracks, id: \.self) { row($0, slot: nil, previous: nil, set: set, wide: wide) }
        }
    }

    private func carryTrack(_ value: DragGesture.Value) {
        if dragged == nil {
            guard let track = carry.track(at: value.startLocation) else { return }
            dragged = track
        }
        carry.move(to: value.location) { aim() }
        aim()
    }

    private func aim() {
        let target = carry.target
        if insertion != target { insertion = target }
    }

    private func letGo() {
        if let dragged, let target = carry.target { drop(dragged, on: target) }
        stopCarrying()
    }

    private func stopCarrying() {
        carry.end()
        if dragged != nil { dragged = nil }
        if insertion != nil { insertion = nil }
    }

    private func header(_ moment: DJSetMoment, index: Int, set: DJLiveSet, schedule: DJSetSchedule) -> some View {
        let slots = schedule.slots.filter { $0.moment == index }
        let seconds = slots.isEmpty ? 0 : slots.last!.end - slots.first!.start
        return DJSetMomentHeader(
            moment: moment, seconds: seconds,
            starts: slots.first.map { DJSetClock.text($0.start, start: set.startsAt) },
            canRemove: (set.moments?.count ?? 0) > 1,
            highlighted: insertion == .moment(moment.id),
            folded: session.foldedMoments.contains(moment.id),
            fold: {
                withAnimation(MocaMotion.state) {
                    if session.foldedMoments.remove(moment.id) == nil { session.foldedMoments.insert(moment.id) }
                }
            },
            foldAll: { folded in
                withAnimation(MocaMotion.state) {
                    let all = (set.moments ?? []).map(\.id)
                    if folded { session.foldedMoments.formUnion(all) } else { session.foldedMoments.subtract(all) }
                }
            },
            rename: { name in edit { $0.moments?[index].name = name } },
            energy: { level in edit { $0.moments?[index].energy = level } },
            minutes: { value in edit { $0.moments?[index].minutes = value } },
            smooth: { smooth(index) },
            insert: { edit { $0.moments?.insert(.init(name: "New moment", minutes: 15, energy: moment.energy), at: index + 1) } },
            remove: { edit { $0.removeMoment(moment.id) } })
            // Dropped on a moment's name, a track opens that moment.
            .overlay { if insertion == .moment(moment.id), !moment.tracks.isEmpty, let fit = landing(in: set) { DJLandingFrame(fit: fit, title: dragged.map(title) ?? "") } }
            .spot(.moment(moment.id))
    }

    private func bench(_ set: DJLiveSet, wide: Bool) -> some View {
        let waiting = set.bench ?? []
        return Group {
            Button { benchOpen.toggle() } label: {
                HStack(spacing: 8) {
                    Image(systemName: benchOpen ? "chevron.down" : "chevron.right").frame(width: 12)
                    Text("Bench").fontWeight(.semibold)
                    Text(waiting.isEmpty ? "Tracks you take out wait here" : "\(waiting.count) waiting · not in the set")
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .font(.system(size: 12)).padding(.horizontal, 18).frame(height: 34)
                .background(insertion == .bench ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .spot(.bench)
            if benchOpen {
                ForEach(waiting, id: \.self) { url in row(url, slot: nil, previous: nil, set: set, wide: wide).id(url) }
            }
        }
    }

    /// Music the artist does not have yet. Announced here, where it will be.
    private var suggested: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").frame(width: 12)
            Text("Suggested").fontWeight(.semibold)
            MocaSoon()
            Text("Tracks from outside your library that fit this set").foregroundColor(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(MocaTheme.suggested)
        .font(.system(size: 12)).padding(.horizontal, 18).frame(height: 34)
        .background(MocaTheme.suggested.opacity(0.07))
        .overlay(alignment: .leading) { MocaTheme.suggested.opacity(0.5).frame(width: 2) }
        .padding(.top, 6)
        .accessibilityElement(children: .combine)
    }

    private func row(_ url: URL, slot: DJSetSchedule.Slot?, previous: URL?,
                     set: DJLiveSet, wide: Bool) -> some View {
        let info = session.queue.results[url]
        let name = DJTrackName(url, title: info?.title, artist: info?.artist)
        let style = signals.style(url, info)
        let before = previous.flatMap { signals.style($0, session.queue.results[$0]) }
        return DJSetTrackRow(
            url: url, position: slot == nil ? nil : set.order.firstIndex(of: url).map { $0 + 1 }, title: name.title, artist: name.artist, style: style, styleDetail: signals.reasons(url, info),
            newStyle: before.flatMap { a in style.map { DJTag.family(a) != DJTag.family($0) } } ?? false, vm: store.selected.viewModel, energy: signals.energy(url, info), bpm: info?.bpm, key: info?.key, duration: info?.duration,
            starts: slot.map { DJSetClock.text($0.start, start: set.startsAt) },
            mix: previous == nil ? nil : slot?.overlap, mixText: slot?.mixText, spot: slot?.mix,
            transition: previous.map { DJSetTransition(session.queue.results[$0], info) },
            fit: previous.map { DJDropFit(side(url), after: side($0), before: nil).rubbed(by: rubs($0, url, slot?.mix)) },
            color: slot.map { MocaTheme.energy(set.moments?[$0.moment].energy ?? 3) } ?? .secondary.opacity(0.5),
            anchor: set.anchor == url, playing: store.selected.viewModel.loadedURL?.standardizedFileURL == url,
            selected: session.selection == url, waveforms: session.waveformQueue, wide: wide,
            place: slot == nil ? { place(url, in: set) } : nil, best: slot == nil ? places[url] : nil,
            replace: slot == nil ? nil : { pick(url, .replace) },
            said: previous.flatMap { signals.mixes[$0, url] },
            card: slot == nil ? nil : previous.map { before in
                let fit = DJDropFit(side(url), after: side(before), before: nil).rubbed(by: DJPair.rubs(signals.pair(before, session.queue.results[before]), signals.pair(url, info), mix: slot?.mix, length: session.queue.results[before]?.duration))
                let out = slot?.mix?.out ?? session.queue.results[before]?.duration.map { max(0, $0 - (slot?.overlap ?? 0)) }
                return DJMixCard(from: title(before), to: name.title, reading: fit.light == .unknown ? nil : fit.line, said: signals.mixes[before, url],
                                 opine: { signals.opineMix(before, url, $0) },
                                 listen: out.map { out in { mixer.isOn = true; session.selection = before; play(before, max(0, out - 12)) } })
            })
            .overlay(alignment: .top) {
                if insertion == .track(url, after: false), let fit = landing(in: set) { DJLandingFrame(fit: fit, title: dragged.map(title) ?? "").offset(y: -DJSetTrackRow.height / 2) }
            }
            .overlay(alignment: .bottom) {
                if insertion == .track(url, after: true), let fit = landing(in: set) { DJLandingFrame(fit: fit, title: dragged.map(title) ?? "").offset(y: DJSetTrackRow.height / 2) }
            }
            .zIndex(insertion == .track(url, after: false) || insertion == .track(url, after: true) ? 1 : 0)
            .opacity(dragged == url ? 0.35 : 1)
            .onTapGesture(count: 2) { session.selection = url; play(url, nil) }
            .simultaneousGesture(TapGesture().onEnded { session.selection = url })
            .spot(slot == nil ? .bench : .track(url, after: false), track: url)
            .contextMenu { menu(url, inSet: slot != nil, set: set) }
            .popover(isPresented: Binding(get: { slot != nil && picking?.url == url }, set: { if !$0, picking?.url == url { picking = nil } }),
                     arrowEdge: .bottom) {
                DJReplaceView(session: session, grooves: session.grooves, signals: signals, player: store.selected.viewModel, set: set, track: url, way: picking?.way ?? .replace,
                              durations: durations(set), play: { play($0, nil) }, pick: { new in
                                  let way = picking?.way ?? .replace
                                  picking = nil
                                  edit { if way == .replace { $0.replace(url, with: new) } else { $0.insert(new, beside: url, after: way == .after) } }
                                  session.selection = new
                                  if way == .replace, set.anchor == url { anchor(new) }
                              })
            }
    }

    private func pick(_ url: URL, _ way: DJReplaceView.Way) {
        session.selection = url
        picking = Picking(url: url, way: way)
    }

    /// Add on a benched track sends it where it fits best, in the whole night or in one moment, and shows it there.
    /// Where nothing mixes, it only shows the closest there is: adding it anyway is the artist's call.
    private func place(_ url: URL, in set: DJLiveSet, moment: UUID? = nil) {
        guard let spot = DJSetPlace.best(url, in: set, durations: durations(set), metadata: session.queue.results, energies: tenths(set.order + [url]),
                                         bars: signals.bars, rubs: signals.rubs(set.order + [url], session.queue.results), within: moment, limit: 1).first else { return }
        session.selection = url
        // From a search, back to the whole set to see where it went.
        session.query = ""
        if moment == nil, spot.fit.light == .no {
            session.preview = .init(set: id, track: url, place: spot)
            session.revealsPreview = true
        } else { add(url, at: spot) }
    }

    private func add(_ url: URL, at spot: DJSetPlace) {
        session.preview = nil
        if url == session.offer, let original = store.selected.viewModel.loadedURL { session.keep(original) }
        edit { $0.insert(url, moment: spot.moment.id, before: spot.before) }
        session.selection = url
        session.reveal = url
    }

    @ViewBuilder
    private func menu(_ url: URL, inSet: Bool, set: DJLiveSet) -> some View {
        Button("Play") { play(url, nil) }
        Button("Open in Analyze") { analyze(url) }
        if let position = playhead(url), store.selected.viewModel.beatGrid?.downbeats?.isEmpty != false, store.selected.viewModel.beatGrid != nil {
            Button("The “1” Is Here (\(DJSetClock.length(position)))") { store.selected.viewModel.markOne() }
        }
        DJTagMenu(signals: signals, url: url, metadata: session.queue.results[url])
        DJOpinionMenu(signals: signals, url: url) { session.commenting = url }
        DJLinkMenu(session: session, url: url, playing: store.selected.viewModel.loadedURL?.standardizedFileURL) { play($0, nil) }
        Button("Find New Music Like This") { session.discoverFrom(.track(session.shown(url))) }
        DJAddMenu(title: "Also Add to", session: session, sets: library, url: url)
        Divider()
        Menu(inSet ? "Move to" : "Add to") {
            ForEach(set.moments ?? []) { moment in
                Button(moment.name) {
                    if inSet { edit { $0.place(url, moment: moment.id, before: nil) } } else { place(url, in: set, moment: moment.id) }
                }
            }
        }
        if inSet {
            Button("Replace…") { pick(url, .replace) }
            Button("Add Track Before…") { pick(url, .before) }
            Button("Add Track After…") { pick(url, .after) }
            Divider()
            Button("Move Up") { edit { $0.nudge(url, by: -1) } }
            Button("Move Down") { edit { $0.nudge(url, by: 1) } }
            Button(set.anchor == url ? "Remove Anchor" : "Make This the Anchor") {
                if set.anchor == url { edit { $0.anchor = nil } } else { anchor(url) }
            }
            .help("The track whose drop has to land on an exact minute")
            if set.anchor == url, let position = playhead(url) {
                Button("Impact at the Playhead (\(DJSetClock.length(position)))") { edit { $0.offset = DJLiveSet.offsetText(position) } }
            }
            Divider()
            Button("Take Out of Set") { edit { $0.moveToBench(url) } }
        } else if set.bench?.contains(url) == true {
            Divider()
            Button("Remove from Bench") { edit { $0.forget(url) } }
        }
    }

    // MARK: Dropping

    private func drop(_ track: URL, on target: Insertion) {
        guard let set, let next = moved(track, to: target, in: set), next != set else { return }
        library.edit(id) { now in now = moved(track, to: target, in: now) ?? now }
    }

    /// The set with a track dropped somewhere. Nil where it cannot go.
    private func moved(_ track: URL, to target: Insertion, in set: DJLiveSet) -> DJLiveSet? {
        var set = set
        switch target {
        case .bench:
            guard set.bench?.contains(track) != true else { return nil }
            set.moveToBench(track)
        case .moment(let moment):
            set.add([track], moment: nil)
            let first = set.moments?.first { $0.id == moment }?.tracks.first { $0 != track }
            set.place(track, moment: moment, before: first)
        case .track(let url, let after):
            guard url != track, set.moments?.contains(where: { $0.tracks.contains(url) }) == true else { return nil }
            set.insert(track, beside: url, after: after)
        }
        return set
    }

    /// How the dragged track would sit where the pointer is now.
    private func landing(in set: DJLiveSet) -> DJDropFit? {
        guard let dragged, let insertion, insertion != .bench,
              let order = moved(dragged, to: insertion, in: set)?.order, let index = order.firstIndex(of: dragged) else { return nil }
        let before = index > 0 ? order[index - 1] : nil, after = index + 1 < order.count ? order[index + 1] : nil
        return DJDropFit.between(side(dragged), after: before.map(side), before.map { rubs($0, dragged, nil) } ?? [], before: after.map(side), after.map { rubs(dragged, $0, nil) } ?? [])
    }

    private func rubs(_ a: URL, _ b: URL, _ mix: DJMix?) -> [DJRub] {
        signals.rubs(a, b, session.queue.results, mix: mix)
    }

    private func side(_ url: URL) -> DJDropFit.Side {
        let info = session.queue.results[url]
        return (info, signals.energy(url, info)?.tenths)
    }
}

extension DJDropFit {
    /// A shape for each light, so it reads without colour.
    var icon: String {
        switch light {
        case .yes: return "circle.fill"
        case .maybe: return "circle.lefthalf.filled"
        case .no: return "exclamationmark.triangle.fill"
        case .unknown: return "circle.dotted"
        }
    }

    /// The reason with its verdict in the app's language.
    var line: String {
        guard reason.hasPrefix(light.word) else { return reason }
        return NSLocalizedString(light.word, comment: "") + reason.dropFirst(light.word.count)
    }

    var color: Color {
        switch light {
        case .yes: return MocaTheme.color(for: .perfect)
        case .maybe: return MocaTheme.color(for: .energy)
        case .no: return MocaTheme.energy(5)
        case .unknown: return .secondary
        }
    }
}

/// The dragged track where it would land, framed in the colour of its fit.
private struct DJLandingFrame: View {
    let fit: DJDropFit
    let title: String
    /// When it would come in, where the rows show theirs.
    var starts: String?
    /// Only while nothing is being dragged: what to do with the place shown.
    var add: (() -> Void)?
    var cancel: (() -> Void)?

    /// Where nothing mixes, the place shown is the closest there is.
    private var line: String {
        add != nil && fit.light == .no ? String(localized: "No easy place. This is the closest") + " · " + fit.reason.dropFirst(fit.light.word.count + 3) : fit.line
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(fit.color.opacity(0.16))
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(fit.color, lineWidth: 2))
            .overlay {
                HStack(spacing: 7) {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 12)
                    Image(systemName: fit.icon).font(.system(size: 10)).foregroundStyle(fit.color)
                    Text(line).font(.system(size: 12, weight: .medium)).monospacedDigit().lineLimit(1).layoutPriority(1)
                    if let add {
                        Button(action: add) {
                            Text(fit.light == .no ? "Add Anyway" : "Add Here").font(.system(size: 11.5, weight: .semibold)).fixedSize()
                                .padding(.horizontal, 10).frame(height: 20)
                                .background(Color.primary.opacity(0.1), in: Capsule()).contentShape(Capsule())
                        }
                        .buttonStyle(.plain).padding(.leading, 6)
                    }
                    if let cancel {
                        Button(action: cancel) {
                            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).frame(width: 22, height: 20).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Hide Place").accessibilityLabel("Hide Place")
                    }
                }
                .padding(.leading, 134).padding(.trailing, 14)
            }
            .overlay(alignment: .leading) {
                if let starts { Text(starts).font(.system(size: 13)).monospacedDigit().foregroundStyle(.secondary).padding(.leading, 54) }
            }
            .padding(.horizontal, 6)
            .frame(height: DJSetTrackRow.height)
            .allowsHitTesting(add != nil)
            .accessibilityElement(children: .contain)
            .accessibilityLabel([title, starts, line].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Time as the artist reads it on stage: the wall clock when the start is known, else time elapsed.
nonisolated enum DJSetClock {
    static func wall(_ minutes: Int) -> String {
        let value = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", value / 60, value % 60)
    }

    static func text(_ seconds: Double, start: Int?) -> String {
        let whole = Int(seconds.rounded())
        if let start { return wall(start + whole / 60) }
        return String(format: "%d:%02d", whole / 3600, whole / 60 % 60)
    }

    static func length(_ seconds: Double) -> String {
        let whole = Int(seconds.rounded())
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

private struct DJSetMomentHeader: View {
    let moment: DJSetMoment
    let seconds: Double
    let starts: String?
    let canRemove: Bool
    let highlighted: Bool
    let folded: Bool
    let fold: () -> Void
    let foldAll: (Bool) -> Void
    let rename: (String) -> Void
    let energy: (Int) -> Void
    let minutes: (Int) -> Void
    let smooth: () -> Void
    let insert: () -> Void
    let remove: () -> Void
    @State private var name = ""
    @FocusState private var editing: Bool

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { name = moment.name } else if trimmed != moment.name { rename(trimmed) }
    }

    var body: some View {
        let color = MocaTheme.energy(moment.energy)
        HStack(spacing: 10) {
            Color.clear.frame(width: DJSetTrackRow.number, height: 1)
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 18)
            Text(starts ?? "—").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            Button(action: fold) {
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                    .rotationEffect(.degrees(folded ? 0 : 90))
                    .frame(width: 28, height: 28).contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help(folded ? "Show the tracks of this moment" : "Fold this moment")
            .accessibilityLabel("\(moment.name), \(folded ? "folded" : "open")")
            TextField("Moment", text: $name)
                .textFieldStyle(.plain).font(.system(size: 13, weight: .semibold)).focused($editing)
                .onSubmit { commit(); editing = false }
                .onChange(of: editing) { focused in if !focused { commit() } }
                .frame(minWidth: 90, maxWidth: 220)
                .help("Click to rename")
            Spacer(minLength: 4)
            if folded { Text(moment.tracks.count == 1 ? "1 track" : "\(moment.tracks.count) tracks").foregroundStyle(.secondary) }
            let actual = Int((seconds / 60).rounded())
            Text("\(actual) of \(moment.minutes) min").monospacedDigit()
                .foregroundStyle(abs(actual - moment.minutes) > max(5, moment.minutes / 3) ? Color.orange : .secondary)
                .help("Music in this moment against the length you planned for it")
            Menu {
                Button("Smooth Order by Tempo and Key", action: smooth).disabled(moment.tracks.count < 2)
                Menu("Energy") {
                    ForEach(1...5, id: \.self) { level in
                        Button((level == moment.energy ? "✓ " : "") + EnergyCup.name(level)) { energy(level) }
                    }
                }
                Menu("Planned Length") {
                    ForEach([5, 10, 15, 20, 25, 30, 40, 45, 60, 90], id: \.self) { value in
                        Button("\(value) min") { minutes(value) }
                    }
                }
                Divider()
                Button("Fold All Moments") { foldAll(true) }
                Button("Open All Moments") { foldAll(false) }
                Divider()
                Button("Add Moment After", action: insert)
                Button("Remove Moment", action: remove).disabled(!canRemove)
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(width: 22)
            .accessibilityLabel("Moment options")
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18).frame(height: 30)
        .background(highlighted ? Color.accentColor.opacity(0.18) : color.opacity(0.10))
        .contentShape(Rectangle())
        .onTapGesture(perform: fold)
        .onAppear { name = moment.name }
        .onChange(of: moment.name) { name = $0 }
    }
}

private struct DJSetTrackRow: View {
    static let height: CGFloat = 26
    /// Room for the number at the left edge.
    static let number: CGFloat = 18
    let url: URL
    /// Its place in the whole set, from 1. nil on the bench.
    let position: Int?
    let title: String
    let artist: String?
    let style: String?
    let styleDetail: String?
    /// The style changes from the track before.
    let newStyle: Bool
    let vm: AudioPlayerViewModel
    let energy: DJEnergy?
    let bpm: Int?
    let key: String?
    let duration: Double?
    let starts: String?
    let mix: Double?
    let mixText: String?
    /// Where the two meet, once both beats are known.
    let spot: DJMix?
    let transition: DJSetTransition?
    let fit: DJDropFit?
    let color: Color
    @AppStorage(KeyNotation.key) private var notation = KeyNotation.camelot
    let anchor: Bool
    let playing: Bool
    let selected: Bool
    let waveforms: DJWaveformQueue
    let wide: Bool
    let place: (() -> Void)?
    /// For a benched track, the best place found for it.
    let best: DJSetPlace?
    let replace: (() -> Void)?
    /// What the DJ said of the mix with the track before, and where to say it.
    let said: DJMixOpinion?
    let card: DJMixCard?
    @State private var hovering = false
    @State private var judging = false

    private var transitionHelp: String {
        guard let transition, let fit, let mix else { return "" }
        let advice: String
        if said?.works != nil { advice = fit.reason } else { switch fit.light {
        case .yes: advice = String(localized: "Mixes easily with the track before")
        case .maybe: advice = String(localized: "Workable after the track before, check it by ear")
        case .no: advice = String(localized: "Hard to blend with the track before: plan a break, an effect or a cut")
        case .unknown: advice = String(localized: "Tempo and key not read yet")
        } }
        let short = mix < DJSetSchedule.shortestMix ? " · Short mix, rehearse it" : ""
        let why = said?.works == nil && fit.light == .maybe || said?.works == nil && fit.light == .no ? "\n" + fit.reason : ""
        var place = ""
        if let spot {
            place = "\n" + String(localized: "Comes in at \(DJSetClock.length(spot.into)), when the track before is at \(DJSetClock.length(spot.out))")
            if !spot.sureIn { place += "\n" + String(localized: "This track's “1” is not certain. Listen first, or play it, stop on a “1” and choose The “1” Is Here.") }
            if !spot.sureOut { place += "\n" + String(localized: "The “1” of the track before is not certain. Listen first, or play it, stop on a “1” and choose The “1” Is Here.") }
        }
        return "\(advice)\(short)\(why)\(place)\n\(transition.text)\nThe two overlap for \(mixText ?? DJSetClock.length(mix))" + (newStyle ? "\nStyle changes to \(style ?? "")" : "")
    }

    /// Says before the click whether the track has a good place in the set.
    private func addButton(_ place: @escaping () -> Void) -> some View {
        let none = best?.fit.light == .no
        return Button(action: place) {
            HStack(spacing: 5) {
                if let best, best.fit.light != .unknown {
                    Image(systemName: best.fit.icon).font(.system(size: 9)).foregroundStyle(best.fit.color)
                } else { Image(systemName: "plus").font(.system(size: 9, weight: .bold)) }
                Text(none ? "No Fit" : "Add").foregroundStyle(none ? Color.secondary : .primary)
            }
            .font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).frame(height: 20)
            .background(Color.primary.opacity(hovering ? 0.13 : 0.07), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(addHelp)
        .accessibilityLabel("Add \(title) to the set").accessibilityHint(addHelp)
    }

    private var addHelp: String {
        guard let best else { return String(localized: "Add to the set where it fits best") }
        let line = best.fit.line
        return best.fit.light == .no ? String(localized: "No easy place in this set. Click to see the closest one, in \(best.moment.name).") + "\n" + line
            : String(localized: "Goes to \(best.moment.name), where it fits best.") + "\n" + line
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(position.map(String.init) ?? "").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).fixedSize()
                .frame(width: Self.number, alignment: .trailing)
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 4, height: 18)
            Text(starts ?? "").monospacedDigit().foregroundStyle(.secondary).frame(width: 40, alignment: .leading)
            DJAlbumCover(url: url, size: 20)
            HStack(spacing: 5) {
                    if anchor { Image(systemName: "flag.fill").foregroundStyle(.orange).font(.system(size: 10)) }
                    if playing { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor).font(.system(size: 10)) }
                    Text(title).lineLimit(1).layoutPriority(1)
                    DJOpinionMark(url: url).layoutPriority(2)
                    Text(wide ? artist ?? "" : [artist, style].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let replace, selected || hovering {
                Button(action: replace) {
                    Image(systemName: "arrow.triangle.2.circlepath").font(.system(size: 12, weight: .medium))
                        .frame(width: 24, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Replace with a track that fits here")
                .accessibilityLabel("Replace \(title)")
            }
            if wide {
                HStack(spacing: 4) {
                    if newStyle { Image(systemName: "arrow.turn.down.right").font(.system(size: 9, weight: .semibold)) }
                    Text(style ?? "").lineLimit(1)
                }
                .font(.system(size: 11, weight: newStyle ? .semibold : .regular))
                .foregroundStyle(newStyle ? Color.primary : .secondary)
                .frame(width: 142, alignment: .leading)
                .help([newStyle ? String(localized: "The style changes here") : nil, styleDetail].compactMap { $0 }.joined(separator: "\n"))
            }
            if let place { addButton(place).frame(width: 76, alignment: .leading) } else { Button { judging = card != nil } label: { HStack(spacing: 6) {
                if mix != nil, transition != nil {
                    Image(systemName: said?.works.map { $0 ? "hand.thumbsup.fill" : "hand.thumbsdown.fill" } ?? fit?.icon ?? "circle.dotted")
                        .font(.system(size: said?.works == nil ? 9 : 11)).foregroundStyle(fit?.color ?? .secondary).frame(width: 12)
                    // The sign and its colour say whether they mix; the words are in the tooltip.
                    if let spot {
                        HStack(spacing: 3) {
                            Text("\(spot.bars) bars").monospacedDigit().foregroundStyle(.secondary)
                            if !spot.sure { Text("1?").fontWeight(.semibold).foregroundStyle(.orange) }
                        }
                        .font(.system(size: 11)).lineLimit(1).fixedSize()
                    } else {
                        Text(LocalizedStringKey(fit.map { $0.light == .unknown ? "—" : $0.light.word } ?? "—")).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 76, height: 20, alignment: .leading).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(card == nil)
            .help([said?.comment.map { "“\($0)”" }, transitionHelp, card == nil ? nil : String(localized: "Click to say if this mix works")].compactMap { $0 }.joined(separator: "\n"))
            .accessibilityLabel(transitionHelp)
            .popover(isPresented: $judging, arrowEdge: .bottom) { card } }
            // Beside how it mixes: the other thing to know before playing it. The place is kept, so columns stay in line.
            Color.clear.frame(width: 14, height: 16).overlay(DJQualityMark(url: url))
            if wide { Group {
                if playing { DJSetRowWaveform(vm: vm, waveforms: waveforms, url: url) } else { DJWaveformThumbnail(queue: waveforms, url: url) }
            }
            .frame(width: 110, height: 20).id(url) }
            Group {
                if let energy {
                    HStack(spacing: 4) {
                        EnergyCup(tenths: energy.tenths, height: 16)
                        Text("E\(energy.tenths)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .opacity(energy.measured ? 1 : 0.55)
                    .help(energy.measured ? "Energy \(energy.tenths) of 10, as in Analyze" : "About \(energy.tenths) of 10. Still being measured.")
                }
            }
            .frame(width: 44, alignment: .leading)
            Text(duration.map { DJSetClock.length($0) } ?? "—").monospacedDigit().frame(width: 40, alignment: .trailing)
            Text(bpm.map(String.init) ?? "—").monospacedDigit().frame(width: 34, alignment: .trailing)
            Text(key.map { notation.text($0) } ?? "—").lineLimit(1).frame(width: 34, alignment: .trailing)
        }
        .font(.system(size: 12))
        .padding(.horizontal, 18).frame(height: Self.height)
        .background(selected ? Color.accentColor.opacity(0.19) : .clear)
        .overlay(alignment: .bottom) { Divider().opacity(0.4) }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }
}

/// The waveform of the loaded track with its "now" line. On its own, so playback redraws only this.
private struct DJSetRowWaveform: View {
    @ObservedObject var vm: AudioPlayerViewModel
    let waveforms: DJWaveformQueue
    let url: URL

    var body: some View {
        DJWaveformThumbnail(queue: waveforms, url: url, progress: vm.duration > 0 ? vm.currentTime / vm.duration : nil, playhead: .accentColor)
    }
}
