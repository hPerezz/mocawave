import Foundation

/// Writes a set or a playlist for rekordbox: its folder, and the shared file with everything exported so far. The rekordbox library
/// itself is never touched. The popover and the chats outside the app both come here.
@MainActor
enum DJSetExport {
    /// A playlist or folder is known by its address in the library, a folder of playlists by its name.
    enum Item: Hashable { case set(UUID), list(URL), group(String) }
    struct Saved: Sendable { let folder, library: URL; let tracks, cues: Int; var left = 0, lists = 1; var confidence = "" }

    nonisolated static func confidence(in tracks: [DJRekordboxXML.Track]) -> String {
        let pads = tracks.flatMap(\.hot)
        let review = pads.filter { $0.confidence == .medium }.count
        let omitted = tracks.reduce(0) { $0 + $1.skippedPads.count }
        guard !pads.isEmpty || omitted > 0 else { return "" }
        return String(localized: "Hot cues · \(pads.count - review) high · \(review) medium (?) · \(omitted) low, skipped")
    }
    enum Step { case reading(Int, Int), copying(Int, Int), writing }
    struct Problem: LocalizedError { let errorDescription: String? }

    private struct Job: Sendable {
        let name: String
        let entries: [DJTimedSet.Entry]
        let anchor: URL?
        let impact: Double
        var timed = true
        var group: String? = nil
    }

    static func read(_ everything: [URL], session: DJBrowserSession, store: TabStore, step: (Step) -> Void) async throws
        -> ([URL: DJBars], [URL: DJRekordboxPlan.Source], [URL: Double]) {
        var open: [URL: DJRekordboxPlan.Source] = [:]
        for tab in store.tabs {
            guard let url = tab.viewModel.loadedURL?.standardizedFileURL else { continue }
            open[url] = .init(duration: tab.viewModel.duration, cues: tab.viewModel.cues)
        }
        let tracks = everything.filter { open[$0]?.cues.isEmpty != false }
        // The cues for each mix belong on the beat, also in sets that were not opened today. Measured first, so the
        // sections of tracks last read by an older detector go along too.
        let bars = await session.signals.bars(for: everything) { url in session.queue.results[url]?.bpm } progress: { done, total in
            if !Task.isCancelled { step(.reading(done, total)) }
        }
        try Task.checkCancellation()
        if DJTimedSetExport.Cues.chosen == .all {
            await session.signals.readStemTimes(everything)
            try Task.checkCancellation()
        }
        step(.writing)
        let closed = await DJClosedAnalysis.lookupForExport(tracks, metadataDirectory: session.queue.cacheDirectory)
        let sources = open.merging(closed) { first, measured in first.cues.isEmpty ? measured : first }
        let metadata = session.queue.results
        var durations = metadata.compactMapValues(\.duration).merging(sources.compactMapValues(\.duration)) { first, _ in first }
        for url in everything where (durations[url] ?? 0) <= 0 {
            durations[url] = await DJAnalysisQueue.readMetadata(url)?.duration
        }
        return (bars, sources, durations)
    }

    static func run(_ item: Item, session: DJBrowserSession, store: TabStore, library: DJLiveSetStore, level: Bool,
                    music: URL? = nil, step: (Step) -> Void) async throws -> Saved {
        let signals = session.signals
        guard let music = music ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath() else {
            throw Problem(errorDescription: String(localized: "The Music folder is unavailable."))
        }
        // What was exported before stays in the shared file, so opening it in rekordbox never loses anything.
        var sets = library.sets.filter { $0.exported == true && item != .set($0.id) }
        let before = session.folders.keys.filter { session.shelf.exported.contains($0.path) }.sorted { $0.path < $1.path }
        // What this export is about, and all its tracks.
        var chosen: [URL] = []
        let own: [URL]
        switch item {
        case .set(let id):
            guard let set = library.sets.first(where: { $0.id == id }) else { throw Problem(errorDescription: String(localized: "There is nothing to export here yet.")) }
            sets.insert(set, at: 0)
            own = set.order
        case .list(let list):
            chosen = [list]
            own = session.folders[list] ?? []
        case .group(let group):
            // An empty playlist, or one with all its files away, does not keep the others from going.
            chosen = session.playlists(in: group).filter { session.folders[$0]?.contains { FileManager.default.isReadableFile(atPath: $0.path) } == true }
            own = session.tracks(in: group)
            if chosen.isEmpty { throw Problem(errorDescription: String(localized: "There is nothing to export here yet.")) }
        }
        guard !own.isEmpty else { throw Problem(errorDescription: String(localized: "There is nothing to export here yet.")) }
        // A set needs all its files. A playlist goes without the ones that are away.
        let lists = chosen + before.filter { !chosen.contains($0) }, names = Self.names(lists.map { ($0, session.listName($0), session.shelf.group(of: $0)) }, sets: sets.map(\.name))
        let playable = lists.map { list in (name: names[list]!, tracks: (session.folders[list] ?? []).filter { FileManager.default.isReadableFile(atPath: $0.path) }) }
        let everything = Array(Set(sets.flatMap(\.order) + playable.flatMap(\.tracks)))
        let (bars, sources, durations) = try await read(everything, session: session, store: store, step: step)
        let metadata = session.queue.results
        // A track that is in a set too keeps the cues of its mix there, so the sets come first.
        let jobs = sets.map { set -> Job in
            let schedule = DJSetSchedule(set, durations: durations, bars: bars)
            return Job(name: set.name, entries: schedule.entries, anchor: set.anchor, impact: schedule.landing ?? 0)
        } + playable.map { list in
            Job(name: list.name.list, entries: list.tracks.map { url in
                .init(url: url, start: 0, duration: max(0, durations[url] ?? 0), overlap: 0, cueIn: bars[url]?.time(0) ?? 0, sureIn: bars[url]?.sure ?? false)
            }, anchor: nil, impact: 0, timed: false, group: list.name.group)
        }
        let mine = chosen.isEmpty ? 0..<1 : sets.count..<(sets.count + chosen.count)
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
            var seen = Set<URL>()
            let missing = jobs[mine].flatMap(\.entries).map(\.url).filter { copies[$0.standardizedFileURL] == nil && seen.insert($0).inserted }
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
        let whole: Bool
        if case .group = item { whole = true } else { whole = false }
        let saved = try await Task.detached(priority: .userInitiated) { () -> Saved in
            func prepare(_ job: Job) throws -> (tracks: [DJRekordboxXML.Track], playlist: [String], schedule: [String]) {
                try DJTimedSetExport.prepare(entries: job.entries, metadata: metadata, cues: cues, parts: parts, anchor: job.anchor, impact: job.impact,
                                             include: include, copies: files, timed: job.timed)
            }
            var ready: [Int: [DJRekordboxXML.Track]] = [:], folder = music
            for index in mine {
                let job = jobs[index], made = try prepare(job)
                ready[index] = made.tracks
                folder = job.timed ? try DJTimedSetExport.save(name: job.name, entries: job.entries, metadata: metadata, cues: cues, parts: parts,
                                                               anchor: job.anchor, impact: job.impact, musicRoot: music, include: include, copies: files)
                    : try DJTimedSetExport.saveList(name: job.name, paths: made.playlist, tracks: made.tracks, group: whole ? job.group : nil, musicRoot: music)
            }
            let playlists = try jobs.enumerated().compactMap { index, job -> DJRekordboxXML.Playlist? in
                if let tracks = ready[index] { return .init(name: job.name, tracks: tracks, folder: job.group) }
                do { return .init(name: job.name, tracks: try prepare(job).tracks, folder: job.group) }
                catch is DJTimedSetExport.ExportError { return nil }   // an older one with a moved file must not block this one
            }
            // A track in two playlists is one file for rekordbox.
            var seen = Set<URL>()
            let went = ready.sorted { $0.key < $1.key }.flatMap(\.value).filter { !whole || seen.insert($0.url).inserted }
            return Saved(folder: folder, library: try DJTimedSetExport.saveLibrary(playlists, musicRoot: music),
                         tracks: went.count, cues: went.reduce(0) { $0 + $1.cues.count }, left: own.count - went.count, lists: mine.count,
                         confidence: confidence(in: went))
        }.value
        try Task.checkCancellation()
        switch item {
        case .set(let id): if library.sets.first(where: { $0.id == id })?.exported != true { library.markExported(id) }
        case .list, .group: chosen.forEach(session.shelf.markExported)
        }
        return saved
    }

    /// rekordbox takes no two things with one name in the same folder, and a set made from a playlist often has its name.
    /// The same lists always get the same names, whichever is exported now.
    static func names(_ lists: [(url: URL, name: String, group: String?)], sets: [String]) -> [URL: (list: String, group: String?)] {
        var used = ["": Set(sets.map { $0.lowercased() })]
        func free(_ name: String, _ kind: String, in place: String) -> String {
            let options = [name, "\(name) (\(kind))"] + (2...999).map { "\(name) (\(kind) \($0))" }
            let pick = options.first { used[place]?.contains($0.lowercased()) != true } ?? name
            used[place, default: []].insert(pick.lowercased())
            return pick
        }
        let groups = Dictionary(uniqueKeysWithValues: Set(lists.compactMap(\.group)).sorted().map { ($0, free($0, "playlists", in: "")) })
        return Dictionary(uniqueKeysWithValues: lists.sorted { $0.url.path < $1.url.path }.map { list in
            (list.url, (free(list.name, "playlist", in: list.group.map { "/" + $0 } ?? ""), list.group.flatMap { groups[$0] }))
        })
    }
}
