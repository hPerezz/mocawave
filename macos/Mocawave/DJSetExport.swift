import Foundation

/// Writes a set for rekordbox: its folder, and the shared file with every set exported so far. The rekordbox library
/// itself is never touched. The popover and the chats outside the app both come here.
@MainActor
enum DJSetExport {
    struct Saved: Sendable { let folder, library: URL; let tracks, cues: Int }
    enum Step { case reading(Int, Int), copying(Int, Int), writing }
    struct Problem: LocalizedError { let errorDescription: String? }

    private struct Job: Sendable {
        let name: String
        let entries: [DJTimedSet.Entry]
        let anchor: URL?
        let impact: Double
    }

    static func run(_ id: UUID, session: DJBrowserSession, store: TabStore, library: DJLiveSetStore, level: Bool,
                    step: (Step) -> Void) async throws -> Saved {
        let signals = session.signals
        guard let current = library.sets.first(where: { $0.id == id }),
              let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath() else {
            throw Problem(errorDescription: String(localized: "The Music folder is unavailable."))
        }
        // Sets exported before stay in the shared file, so opening it in rekordbox never loses one.
        let sets = [current] + library.sets.filter { $0.id != id && $0.exported == true }
        var open: [URL: DJRekordboxPlan.Source] = [:]
        for tab in store.tabs {
            guard let url = tab.viewModel.loadedURL?.standardizedFileURL else { continue }
            open[url] = .init(duration: tab.viewModel.duration, cues: tab.viewModel.cues)
        }
        let tracks = Set(sets.flatMap(\.order)).filter { open[$0] == nil }
        // The cues for each mix belong on the beat, also in sets that were not opened today. Measured first, so the
        // sections of tracks last read by an older detector go along too.
        let bars = await session.signals.bars(for: Array(Set(sets.flatMap(\.order)))) { url in session.queue.results[url]?.bpm } progress: { done, total in
            if !Task.isCancelled { step(.reading(done, total)) }
        }
        try Task.checkCancellation()
        step(.writing)
        let closed = await DJClosedAnalysis.lookupForExport(Array(tracks), metadataDirectory: session.queue.cacheDirectory)
        let sources = open.merging(closed) { first, _ in first }
        let metadata = session.queue.results
        let durations = metadata.compactMapValues(\.duration).merging(sources.compactMapValues(\.duration)) { first, _ in first }
        let jobs = sets.map { set -> Job in
            let schedule = DJSetSchedule(set, durations: durations, bars: bars)
            return Job(name: set.name, entries: schedule.entries, anchor: set.anchor, impact: schedule.landing ?? 0)
        }
        let cues = sources.mapValues(\.cues), include = DJTimedSetExport.Cues.chosen
        let everything = Array(Set(sets.flatMap(\.order)))
        let loudness = await signals.loudness(for: everything)
        let parts = Dictionary(everything.compactMap { url in signals.timeline(url, bars: bars).map { (url.standardizedFileURL, $0) } }) { first, _ in first }
        try Task.checkCancellation()
        var copies: [URL: URL] = [:]
        if level {
            let needs = DJLevelCopy.room(current.order, loudness, durations: durations, music: music)
            let free = (try? music.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            if let free, needs > 0, Double(free) < needs + 2e9 {
                throw Problem(errorDescription: String(localized: "The copies need \(ByteCountFormatter.string(fromByteCount: Int64(needs), countStyle: .file)) and this Mac is almost full."))
            }
            // Other sets keep the copies they already have.
            for url in everything {
                if let known = loudness[url], case let copy = DJLevelCopy.place(url, known, music: music), FileManager.default.fileExists(atPath: copy.path) { copies[url.standardizedFileURL] = copy }
            }
            let missing = current.order.filter { copies[$0.standardizedFileURL] == nil }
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
            let first = jobs[0]
            let folder = try DJTimedSetExport.save(name: first.name, entries: first.entries, metadata: metadata, cues: cues, parts: parts,
                                                   anchor: first.anchor, impact: first.impact, musicRoot: music, include: include, copies: files)
            let playlists = try jobs.enumerated().compactMap { index, job -> DJRekordboxXML.Playlist? in
                do {
                    let tracks = try DJTimedSetExport.prepare(entries: job.entries, metadata: metadata, cues: cues, parts: parts,
                                                              anchor: job.anchor, impact: job.impact, include: include, copies: files).tracks
                    return .init(name: job.name, tracks: tracks)
                } catch where index > 0 { return nil }   // an older set with a moved file must not block this one
            }
            return Saved(folder: folder, library: try DJTimedSetExport.saveLibrary(playlists, musicRoot: music),
                    tracks: playlists[0].tracks.count, cues: playlists[0].tracks.reduce(0) { $0 + $1.cues.count })
        }.value
        try Task.checkCancellation()
        if current.exported != true { library.markExported(id) }
        return saved
    }
}
