import Foundation

/// Writes a set or a playlist for rekordbox: its folder, and the shared file with everything exported so far. The rekordbox library
/// itself is never touched. The popover and the chats outside the app both come here.
@MainActor
enum DJSetExport {
    /// A playlist or folder is known by its address in the library.
    enum Item: Hashable { case set(UUID), list(URL) }
    struct Saved: Sendable { let folder, library: URL; let tracks, cues: Int; var left = 0 }
    enum Step { case reading(Int, Int), copying(Int, Int), writing }
    struct Problem: LocalizedError { let errorDescription: String? }

    private struct Job: Sendable {
        let name: String
        let entries: [DJTimedSet.Entry]
        let anchor: URL?
        let impact: Double
        var timed = true
    }

    static func run(_ item: Item, session: DJBrowserSession, store: TabStore, library: DJLiveSetStore, level: Bool,
                    music: URL? = nil, step: (Step) -> Void) async throws -> Saved {
        let signals = session.signals
        guard let music = music ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath() else {
            throw Problem(errorDescription: String(localized: "The Music folder is unavailable."))
        }
        // What was exported before stays in the shared file, so opening it in rekordbox never loses anything.
        var sets = library.sets.filter { $0.exported == true && item != .set($0.id) }
        var lists = session.folders.keys.filter { session.shelf.exported.contains($0.path) && item != .list($0) }.sorted { $0.path < $1.path }
        let own: [URL]
        switch item {
        case .set(let id):
            guard let set = library.sets.first(where: { $0.id == id }) else { throw Problem(errorDescription: String(localized: "There is nothing to export here yet.")) }
            sets.insert(set, at: 0)
            own = set.order
        case .list(let list):
            lists.insert(list, at: 0)
            own = session.folders[list] ?? []
        }
        guard !own.isEmpty else { throw Problem(errorDescription: String(localized: "There is nothing to export here yet.")) }
        // A set needs all its files. A playlist goes without the ones that are away.
        let playable = lists.map { list in (name: session.listName(list), tracks: (session.folders[list] ?? []).filter { FileManager.default.isReadableFile(atPath: $0.path) }) }
        let everything = Array(Set(sets.flatMap(\.order) + playable.flatMap(\.tracks)))
        var open: [URL: DJRekordboxPlan.Source] = [:]
        for tab in store.tabs {
            guard let url = tab.viewModel.loadedURL?.standardizedFileURL else { continue }
            open[url] = .init(duration: tab.viewModel.duration, cues: tab.viewModel.cues)
        }
        let tracks = everything.filter { open[$0] == nil }
        // The cues for each mix belong on the beat, also in sets that were not opened today. Measured first, so the
        // sections of tracks last read by an older detector go along too.
        let bars = await session.signals.bars(for: everything) { url in session.queue.results[url]?.bpm } progress: { done, total in
            if !Task.isCancelled { step(.reading(done, total)) }
        }
        try Task.checkCancellation()
        step(.writing)
        let closed = await DJClosedAnalysis.lookupForExport(tracks, metadataDirectory: session.queue.cacheDirectory)
        let sources = open.merging(closed) { first, _ in first }
        let metadata = session.queue.results
        let durations = metadata.compactMapValues(\.duration).merging(sources.compactMapValues(\.duration)) { first, _ in first }
        // A track that is in a set too keeps the cues of its mix there, so the sets come first.
        let jobs = sets.map { set -> Job in
            let schedule = DJSetSchedule(set, durations: durations, bars: bars)
            return Job(name: set.name, entries: schedule.entries, anchor: set.anchor, impact: schedule.landing ?? 0)
        } + playable.map { list in
            // A set made from a playlist often has its name.
            Job(name: sets.contains { $0.name == list.name } ? list.name + " (playlist)" : list.name, entries: list.tracks.map { url in
                .init(url: url, start: 0, duration: max(0, durations[url] ?? 0), overlap: 0, cueIn: bars[url]?.time(0) ?? 0, sureIn: bars[url]?.sure ?? false)
            }, anchor: nil, impact: 0, timed: false)
        }
        let mine: Int
        if case .list = item { mine = sets.count } else { mine = 0 }
        let cues = sources.mapValues(\.cues), include = DJTimedSetExport.Cues.chosen
        let loudness = await signals.loudness(for: everything)
        let parts = Dictionary(everything.compactMap { url in signals.timeline(url, bars: bars).map { (url.standardizedFileURL, $0) } }) { first, _ in first }
        try Task.checkCancellation()
        var copies: [URL: URL] = [:]
        if level {
            let needs = DJLevelCopy.room(own, loudness, durations: durations, music: music)
            let free = (try? music.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            if let free, needs > 0, Double(free) < needs + 2e9 {
                throw Problem(errorDescription: String(localized: "The copies need \(ByteCountFormatter.string(fromByteCount: Int64(needs), countStyle: .file)) and this Mac is almost full."))
            }
            // Everything else keeps the copies they already have.
            for url in everything {
                if let known = loudness[url], case let copy = DJLevelCopy.place(url, known, music: music), FileManager.default.fileExists(atPath: copy.path) { copies[url.standardizedFileURL] = copy }
            }
            let missing = jobs[mine].entries.map(\.url).filter { copies[$0.standardizedFileURL] == nil }
            var made = 0
            step(.copying(0, missing.count))
            // Two at a time: a whole track is in memory while it is written.
            try await withThrowingTaskGroup(of: (URL, URL).self) { group in
                var next = missing.makeIterator()
                func start() throws {
                    guard let url = next.next() else { return }
                    guard let known = loudness[url] else { throw DJTimedSetExport.ExportError.invalidTrack(url) }
                    group.addTask(priority: .userInitiated) { (url, try DJLevelCopy.make(url, known, music: music)) }
                }
                try start()
                try start()
                for try await (url, copy) in group {
                    copies[url.standardizedFileURL] = copy
                    made += 1
                    step(.copying(made, missing.count))
                    try Task.checkCancellation()
                    try start()
                }
            }
            step(.writing)
        }
        let files = copies
        let saved = try await Task.detached(priority: .userInitiated) { () -> Saved in
            func prepare(_ job: Job) throws -> (tracks: [DJRekordboxXML.Track], playlist: [String], schedule: [String]) {
                try DJTimedSetExport.prepare(entries: job.entries, metadata: metadata, cues: cues, parts: parts, anchor: job.anchor, impact: job.impact,
                                             include: include, copies: files, timed: job.timed)
            }
            let job = jobs[mine], ready = try prepare(job)
            let folder = job.timed ? try DJTimedSetExport.save(name: job.name, entries: job.entries, metadata: metadata, cues: cues, parts: parts,
                                                               anchor: job.anchor, impact: job.impact, musicRoot: music, include: include, copies: files)
                : try DJTimedSetExport.saveList(name: job.name, paths: ready.playlist, musicRoot: music)
            let playlists = try jobs.enumerated().compactMap { index, job -> DJRekordboxXML.Playlist? in
                if index == mine { return .init(name: job.name, tracks: ready.tracks) }
                do { return .init(name: job.name, tracks: try prepare(job).tracks) }
                catch is DJTimedSetExport.ExportError { return nil }   // an older one with a moved file must not block this one
            }
            return Saved(folder: folder, library: try DJTimedSetExport.saveLibrary(playlists, musicRoot: music),
                         tracks: ready.tracks.count, cues: ready.tracks.reduce(0) { $0 + $1.cues.count }, left: own.count - ready.tracks.count)
        }.value
        try Task.checkCancellation()
        switch item {
        case .set(let id): if library.sets.first(where: { $0.id == id })?.exported != true { library.markExported(id) }
        case .list(let list): session.shelf.markExported(list)
        }
        return saved
    }
}
