import Combine
import Foundation

/// What Analyze knows about each track of a set (energy, style, sections), gathered in the background:
/// one request at a time to the local agent, one track at a time through the cue detector.
@MainActor
final class DJSignalQueue: ObservableObject {
    nonisolated deinit {}

    struct Labels: Codable, Equatable {
        var energy: Int?
        /// Who says which genre. nil in files from before tags, which are asked again.
        var votes: [DJTagVote]?
        /// When they were asked. nil from before this was written down.
        var at: Date? = nil
    }

    @Published private(set) var labels: [URL: Labels] = [:] { didSet { known = [:] } }
    @Published private(set) var shapes: [URL: DJTrackShape] = [:]
    /// Where each track's bars and phrases fall, for mixes that start on the one.
    @Published private(set) var bars: [URL: DJBars] = [:]
    @Published private(set) var book = Book() { didSet { known = [:] } }
    /// Tags already worked out, so a long list stays quick to scroll.
    private var known: [URL: DJTagSet] = [:]
    @Published private(set) var sorting: Sorting?
    /// Notes from listening to each track. They live in a file of their own.
    @Published private(set) var heard: [URL: DJHeard] = [:] { didSet { known = [:] } }
    /// What this Mac measured in each track. Also in a file of its own.
    @Published private(set) var sounds: [URL: DJSound] = [:]
    /// What each file is worth on a big sound system. In a file of its own too.
    @Published private(set) var files: [URL: DJFileQuality] = [:]
    /// Volume, low end and cut peaks of each file, and when its voices and solos play. Each in a file of its own.
    @Published private(set) var loudness: [URL: DJLoudness] = [:]
    @Published private(set) var parts: [URL: DJTrackParts] = [:]
    private var stemTimes: [URL: DJStemTiming.Evidence] = [:]

    func readStemTimes(_ tracks: [URL]) async {
        for url in tracks {
            guard !Task.isCancelled else { return }
            stemTimes[url] = await DJStemTiming.shared.read(url)
        }
    }
    /// Looking for voices and solos in several tracks.
    @Published private(set) var parting: Parting?
    struct Parting: Equatable { var done = 0; var total: Int; var problem: DJSetAgent.Problem? }
    private var partTask: Task<Void, Never>?
    @Published private(set) var hearProblem: DJSetAgent.Problem?
    /// The artist saved a key or uses their ChatGPT plan, so new tracks go to GPT-6.3 Astra.
    @Published private(set) var astra = false
    /// It is the plan, so there is no price to show.
    @Published private(set) var onPlan = false
    /// More tracks than Astra takes without asking, because listening costs money.
    @Published private(set) var held = false
    static let freelyKey = "DJListen.freely"
    static var freely: Int { UserDefaults.standard.object(forKey: freelyKey) as? Int ?? 200 }

    /// What Moca and the artist decided. The audio files are never written to.
    struct Book: Codable, Equatable {
        var copinho: [String: DJTagSet] = [:]
        var edits: [String: DJTagEdit] = [:]
        var folders: [DJSmartFolder] = []
        /// Tracks the artist does not want in sets. nil in files from before this existed.
        var avoid: [String]?
        /// Stars and comments, by path. nil in files from before this existed.
        var opinions: [String: DJOpinion]?
        /// Whether one track going into another works: from, to. nil in files from before this existed.
        var mixes: DJMixBook.Saved?
        /// Songs that go well together, in any order. nil in files from before this existed.
        var links: [DJLink]?
    }

    struct Sorting: Equatable {
        let since: Date
        var step: String
        var problem: String?
    }

    /// Files that are the same as another, and which one. What was heard in one was heard in all.
    var copies: [URL: URL] = [:] { didSet { if copies != oldValue { heard = shared(heard); sounds = shared(sounds); parts = shared(parts); shareOpinions(); mixes = DJMixBook(book.mixes ?? [:], links: book.links ?? [], copies: copies) } } }
    /// The mixes the DJ judged, ready to be asked.
    private(set) lazy var mixes = DJMixBook(book.mixes ?? [:], links: book.links ?? [], copies: copies)

    private func shared<Value>(_ notes: [URL: Value]) -> [URL: Value] {
        var notes = notes
        for (copy, shown) in copies where notes[shown] == nil { notes[shown] = notes[copy] }
        for (copy, shown) in copies where notes[copy] == nil { notes[copy] = notes[shown] }
        return notes
    }

    private var labelWork: [URL] = [], shapeWork: [(URL, Int?)] = []
    private var askedLabels = Set<URL>(), askedShapes = Set<URL>()
    @Published private(set) var labellingTrack: URL?
    private var labelling: Bool { labellingTrack != nil }
    private var shaping = false
    private let file: URL
    private var bookFile: URL { file.deletingLastPathComponent().appendingPathComponent("DJTags.json") }
    private var sortTask: Task<Void, Never>?
    private var heardFile: URL { file.deletingLastPathComponent().appendingPathComponent("DJHeard.json") }
    private var soundFile: URL { file.deletingLastPathComponent().appendingPathComponent("DJSound.json") }
    private var qualityFile: URL { file.deletingLastPathComponent().appendingPathComponent("DJFiles.json") }
    private var loudFile: URL { file.deletingLastPathComponent().appendingPathComponent("DJLoudness.json") }
    private var partsFolder: URL { file.deletingLastPathComponent() }
    private var loudWork: [URL] = [], loudTask: Task<Void, Never>?
    private var qualityWork: [URL] = [], askedQuality = Set<URL>(), qualityTask: Task<Void, Never>?
    private var measureTask: Task<Void, Never>?
    private var askedMeasure = Set<URL>()
    private var hearWork: [(url: URL, row: [String: Any])] = []
    private var askedHear = Set<URL>(), unlabelled = Set<URL>()
    @Published private(set) var listeningTracks: [URL] = []
    private var hearing: Int { listeningTracks.count }
    private var earsKnown = false

    /// What a set or a click asked for: it goes first, and does not stop with the rest.
    private var wanted = Set<URL>()
    private var unmeasured: [URL] = []
    let rest: DJRest
    private var resting: AnyCancellable?

    init(file: URL? = nil, rest: DJRest? = nil) {
        self.rest = rest ?? .shared
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mocawave-1.6/DJSignals.json")
        if let data = try? Data(contentsOf: self.file), let saved = try? JSONDecoder().decode([String: Labels].self, from: data) {
            labels = Dictionary(uniqueKeysWithValues: saved.map { (URL(fileURLWithPath: $0.key), $0.value) })
        }
        if let saved = try? JSONDecoder().decode(Book.self, from: Data(contentsOf: bookFile)) { book = saved }
        if let saved = try? JSONDecoder().decode([String: DJHeard].self, from: Data(contentsOf: heardFile)) {
            heard = Dictionary(uniqueKeysWithValues: saved.map { (URL(fileURLWithPath: $0.key), $0.value) })
        }
        if let saved = try? JSONDecoder().decode([String: DJSound].self, from: Data(contentsOf: soundFile)) {
            sounds = Dictionary(uniqueKeysWithValues: saved.map { (URL(fileURLWithPath: $0.key), $0.value) })
        }
        if let saved = try? JSONDecoder().decode([String: DJFileQuality].self, from: Data(contentsOf: qualityFile)) {
            files = Dictionary(uniqueKeysWithValues: saved.map { (URL(fileURLWithPath: $0.key), $0.value) })
        }
        if let saved = try? JSONDecoder().decode([String: DJLoudness].self, from: Data(contentsOf: loudFile)) {
            loudness = Dictionary(uniqueKeysWithValues: saved.map { (URL(fileURLWithPath: $0.key), $0.value) })
        }
        parts = DJTrackParts.saved(in: partsFolder)
        // The artist can move the "1" or a cue in the player: the set follows at once.
        stored = NotificationCenter.default.publisher(for: .cuesStored).compactMap { $0.object as? URL }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in Task { @MainActor in await self?.reread(url) } }
        opened = NotificationCenter.default.publisher(for: .cuesOpened).compactMap { $0.object as? URL }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] url in Task { @MainActor in await self?.findSections(url) } }
        // Told before it changes, so it looks right after.
        resting = self.rest.$reason.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.goOn()
        }
    }

    private var stored: AnyCancellable?, opened: AnyCancellable?
    private var askedSections = Set<URL>()

    /// Astra hears the sections of the track on the player, when it was listened to before they were asked for. Only on the
    /// plan, where it costs nothing: on a key, new tracks bring theirs and the others keep the ones found here.
    private func findSections(_ url: URL) async {
        let track = url.standardizedFileURL
        if !earsKnown, let found = await DJSetAgent.state() { astra = found.astra; onPlan = found.onPlan; earsKnown = true }
        // One nobody listened to yet brings its sections along when its turn comes.
        guard onPlan, hearProblem == nil, heard[track] != nil, askedSections.insert(track).inserted else { return }
        let bpm = bars[track].map { Int((240 / $0.period).rounded()) }
        do {
            func listen(fresh: Bool = false) async throws -> DJHeardSections {
                let (sections, timing) = try await DJSetAgent.sections(url, bpm: bpm, fresh: fresh)
                if let timing, parts[track]?.found != true { keepParts([track: timing]) }
                return sections
            }
            if case .first = await CueStore.shared.wantsEars(url) { await CueStore.shared.hear(try await listen(), in: url) }
            if case .second(let first, let grid) = await CueStore.shared.wantsEars(url) {
                // Asked on their own, the times come out steadier than in the notes: these stay, and two that agree are enough.
                var starts = [first.sections.map(\.start)], found = first
                for _ in 0..<2 where found.again == nil {
                    found = try await listen(fresh: true)
                    let now = found.sections.map(\.start)
                    found.again = starts.first { grid.beat(of: $0) != nil && grid.beat(of: $0) == grid.beat(of: now) }
                    starts.append(now)
                }
                found.again = found.again ?? []   // no two agreed: the "1" stays, and nobody asks again
                await CueStore.shared.hear(found, in: url)
            }
        } catch {
            // The plan is at its limit or the internet is gone: the detector's are there, and a later visit asks again.
            askedSections.remove(track)
        }
    }

    private func reread(_ url: URL) async {
        let url = url.standardizedFileURL
        guard bars[url] != nil || shapes[url] != nil, let now = await CueStore.shared.analysis(for: url), now.isCurrent else { return }
        let next = DJBars(now.analysis), shape = Self.shape(now.analysis)
        if bars[url] != next { bars[url] = next }
        if shapes[url] != shape { shapes[url] = shape }
    }

    func energy(_ url: URL, _ metadata: DJTrackMetadata?) -> DJEnergy? { DJEnergy(measured: labels[url]?.energy, metadata) }

    /// The genre that says most about the track.
    func style(_ url: URL, _ metadata: DJTrackMetadata?) -> String? { tags(url, metadata).genres.first }

    func votes(_ url: URL, _ metadata: DJTrackMetadata?) -> [DJTagVote] {
        let known = labels[url]?.votes ?? DJTagger.votes(heard: [], stores: [], file: metadata?.profile?.genre ?? metadata?.fileGenre)
        return known + [DJTagger.folderVote(url)].compactMap { $0 }
    }

    func tags(_ url: URL, _ metadata: DJTrackMetadata?) -> DJTagSet {
        if let known = known[url] { return known }
        // Someone who listened knows better than someone who read the title.
        var tags = heard[url]?.tags ?? book.copinho[url.path] ?? DJTagSet()
        if tags.genres.isEmpty { tags.genres = DJTagger.genres(votes(url, metadata)) }
        if tags.moments.isEmpty { tags.moments = DJTagger.moments(energy: labels[url]?.energy) }
        tags = DJTagger.apply(book.edits[url.path], to: tags)
        if metadata != nil { known[url] = tags }
        return tags
    }

    /// The words that say most in a narrow row: main genre, what was heard, then the rest.
    func words(_ url: URL, _ metadata: DJTrackMetadata?) -> [String] {
        let tags = tags(url, metadata)
        guard let traits = heard[url]?.traits, !traits.isEmpty else { return tags.all }
        return Array(tags.genres.prefix(1)) + traits + Array(tags.genres.dropFirst()) + tags.moods + tags.moments + tags.sounds
    }

    /// Why a track has its tags, for the tooltip.
    func reasons(_ url: URL, _ metadata: DJTrackMetadata?) -> String {
        let tags = tags(url, metadata)
        var lines = [tags.all.joined(separator: " · ")]
        if let heard = heard[url] { lines = [heard.about, heard.traits.joined(separator: " · ")] + lines + [heard.ear] }
        if book.copinho[url.path] != nil { lines.append(String(localized: "Reviewed by Moca")) }
        lines += votes(url, metadata).filter { $0.weight >= 0.2 }.map { "\($0.source): \($0.genre)" }
        return lines.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Puts back what was changed by hand, as it was.
    func putBack(_ edits: [String: DJTagEdit?]) {
        for (path, edit) in edits { book.edits[path] = edit }
        saveBook()
    }

    func set(_ names: [String], _ on: Bool, on url: URL) {
        var edit = book.edits[url.path] ?? DJTagEdit()
        for name in names {
            edit.added.removeAll { $0 == name }
            edit.removed.removeAll { $0 == name }
            if on { edit.added.append(name) } else { edit.removed.append(name) }
        }
        book.edits[url.path] = edit
        saveBook()
    }

    // MARK: Stars and comments

    var opinions: [String: DJOpinion] { book.opinions ?? [:] }

    func opinion(_ url: URL) -> DJOpinion? { book.opinions?[url.path] }

    /// A song is one song, however many files of it there are.
    func opine(_ url: URL, _ change: (inout DJOpinion) -> Void) {
        let url = url.standardizedFileURL, shown = copies[url] ?? url
        let old = opinion(url) ?? opinion(shown) ?? DJOpinion()
        var next = old
        change(&next)
        next = next.cleaned()
        guard next != old else { return }
        next.at = Date()
        for file in Set([url, shown] + copies.filter { $0.value == shown }.map(\.key)) {
            book.opinions = opinions.merging([file.path: next]) { $1 }.filter { !$0.value.isEmpty }
        }
        saveBook()
    }

    func opineMix(_ a: URL, _ b: URL, _ change: (inout DJMixOpinion) -> Void) {
        let old = mixes[a, b] ?? DJMixOpinion()
        var next = old
        change(&next)
        next = next.cleaned()
        guard next != old else { return }
        next.at = Date()
        let from = copies[a] ?? a, to = copies[b] ?? b
        var saved = book.mixes ?? [:]
        // Said once for the song: what was kept for another file of it goes.
        for x in [from] + copies.filter({ $0.value == from }).map(\.key) {
            for y in [to] + copies.filter({ $0.value == to }).map(\.key) { saved[x.path]?[y.path] = nil }
        }
        if !next.isEmpty { saved[from.path, default: [:]][to.path] = next }
        saved = saved.filter { !$0.value.isEmpty }
        mixes = DJMixBook(saved, links: book.links ?? [], copies: copies)
        book.mixes = saved
        saveBook()
    }

    /// Connects two songs, or takes the connection back.
    func link(_ x: URL, _ y: URL, _ on: Bool = true) {
        let pair = [copies[x] ?? x, copies[y] ?? y].map(\.path).sorted()
        guard pair[0] != pair[1], mixes.linked(x, y) != on else { return }
        func song(_ path: String) -> String { copies[URL(fileURLWithPath: path)]?.path ?? path }
        var links = (book.links ?? []).filter { [song($0.a), song($0.b)].sorted() != pair }
        if on { links.append(.init(a: pair[0], b: pair[1], at: Date())) }
        mixes = DJMixBook(book.mixes ?? [:], links: links, copies: copies)
        book.links = links
        saveBook()
    }

    private func shareOpinions() {
        var all = opinions
        for (copy, shown) in copies where all[shown.path] == nil { all[shown.path] = all[copy.path] }
        for (copy, shown) in copies where all[copy.path] == nil { all[copy.path] = all[shown.path] }
        guard all != opinions else { return }
        book.opinions = all
        saveBook()
    }

    // MARK: Not for sets

    func avoids(_ url: URL) -> Bool { book.avoid?.contains(url.path) == true }

    func avoid(_ tracks: [URL], _ on: Bool = true) {
        var list = (book.avoid ?? []).filter { path in !tracks.contains { $0.path == path } }
        if on { list += tracks.map(\.path) }
        book.avoid = list
        saveBook()
    }

    // MARK: What rubs between two tracks

    func pair(_ url: URL, _ metadata: DJTrackMetadata?) -> DJPair.Side {
        let notes = heard[url]
        return .init(style: style(url, metadata), sound: sounds[url], vocals: notes?.vocals, traits: notes?.traits ?? [],
                     low: loudness[url]?.low, parts: timeline(url))
    }

    /// The question every place in a set is asked, ready to be asked away from the screen.
    func rubs(_ tracks: [URL], _ metadata: [URL: DJTrackMetadata]) -> DJRub.Between {
        let sides = Dictionary(tracks.map { ($0, pair($0, metadata[$0])) }, uniquingKeysWith: { first, _ in first })
        let mixes = mixes
        return { a, b in mixes.rubs(a, b) { sides[a].flatMap { a in sides[b].map { DJPair.rubs(a, $0) } } ?? [] } }
    }

    /// The same for two tracks whose mix is known.
    func rubs(_ a: URL, _ b: URL, _ metadata: [URL: DJTrackMetadata], mix: DJMix?) -> [DJRub] {
        mixes.rubs(a, b) { DJPair.rubs(pair(a, metadata[a]), pair(b, metadata[b]), mix: mix, length: metadata[a]?.duration) }
    }

    /// What is known of when things play: voices and solos as they were heard, kick and low end as measured here.
    func timeline(_ url: URL, bars: [URL: DJBars]? = nil) -> DJTrackParts? {
        let grid = (bars ?? self.bars)[url]
        guard parts[url] != nil || loudness[url] != nil || grid != nil || stemTimes[url] != nil else { return nil }
        var known = parts[url] ?? DJTrackParts()
        known.grid = grid.map { .init(lines: $0.cueLines ?? $0.lines, period: $0.period, sure: $0.sure) }
        known.stemVoice = stemTimes[url]?.voice
        known.drumKick = stemTimes[url]?.kick
        known.kick = known.kick ?? loudness[url]?.kick
        known.bar = known.bar ?? (bars ?? self.bars)[url].flatMap { $0.sure ? $0.period : nil } ?? loudness[url]?.bar
        // Two ways of measuring do not compare, so only this one.
        known.low = loudness[url]?.low
        return known
    }

    private func keepParts(_ results: [URL: DJTrackParts]) {
        guard !results.isEmpty else { return }
        var next = parts
        for (url, found) in results where found.searched == true {
            var known = next[url] ?? DJTrackParts()
            (known.voice, known.solo, known.searched, known.recipe, known.at) = (found.voice, found.solo, true, found.recipe, found.at)
            next[url] = known
        }
        parts = shared(next)
        write(parts, to: partsFolder.appendingPathComponent("DJParts.json"))
    }

    func unheardParts(_ tracks: [URL]) -> [URL] { tracks.filter { parts[$0]?.found != true } }

    /// Astra hears when voices and solos play, three tracks at a time. It costs money, so only when asked.
    func findParts(_ tracks: [URL]) {
        let missing = unheardParts(tracks)
        guard partTask == nil, !missing.isEmpty else { return }
        parting = Parting(total: missing.count)
        partTask = Task {
            await withTaskGroup(of: (URL, Result<DJTrackParts, Error>).self) { group in
                var waiting = missing
                func start() {
                    guard !waiting.isEmpty else { return }
                    let url = waiting.removeFirst()
                    group.addTask {
                        do { return (url, .success(try await DJSetAgent.parts(url))) } catch { return (url, .failure(error)) }
                    }
                }
                for _ in 0..<3 { start() }
                for await (url, result) in group {
                    switch result {
                    case .success(let found):
                        keepParts([url: found])
                        parting?.done += 1
                    case .failure(let error):
                        if !Task.isCancelled { parting?.problem = error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "Astra could not listen right now. Try again.")) }
                    }
                    if !Task.isCancelled, parting?.problem == nil { start() }
                }
            }
            if parting?.problem == nil { parting = nil }
            partTask = nil
        }
    }

    func stopParts() {
        partTask?.cancel()
        parting = nil
    }

    func removeFolder(_ id: UUID) {
        book.folders.removeAll { $0.id == id }
        saveBook()
    }

    private func saveBook() {
        try? FileManager.default.createDirectory(at: bookFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(book).write(to: bookFile, options: .atomic)
    }

    // MARK: Moca sorts the library

    func cancelSort() {
        sortTask?.cancel()
        sortTask = nil
        sorting = nil
    }

    /// Reviews the tags of every track in groups, then proposes folders from the result.
    func sort(_ tracks: [URL], metadata: [URL: DJTrackMetadata]) {
        guard sortTask == nil, !tracks.isEmpty else { return }
        sorting = Sorting(since: Date(), step: String(localized: "Reading \(tracks.count) tracks"))
        let ids = Dictionary(uniqueKeysWithValues: tracks.enumerated().map { ("t\($0.offset + 1)", $0.element) })
        func row(_ index: Int) -> [String: Any] {
            let url = tracks[index], info = metadata[url], name = DJTrackName(url, title: info?.title, artist: info?.artist)
            var row: [String: Any] = ["id": "t\(index + 1)", "title": name.title, "folder": url.deletingLastPathComponent().lastPathComponent]
            row["artist"] = name.artist
            row["bpm"] = info?.bpm
            row["energy"] = energy(url, info)?.tenths
            row["heard"] = (labels[url]?.votes ?? []).map { "\($0.source): \($0.genre) \(Int(($0.weight * 100).rounded()))" }
            return row
        }
        sortTask = Task {
            do {
                // Listening already tagged the others, and better.
                let size = 60, untagged = tracks.indices.filter { heard[tracks[$0]] == nil }
                for start in stride(from: 0, to: untagged.count, by: size) {
                    let end = min(untagged.count, start + size)
                    if untagged.count > size { sorting?.step = String(localized: "Tagging \(start + 1)–\(end) of \(untagged.count)") }
                    let found = try await DJSetAgent.tag(untagged[start..<end].map(row))
                    try Task.checkCancellation()
                    for (id, tags) in found { if let url = ids[id] { book.copinho[url.path] = tags.cleaned() } }
                    saveBook()
                }
                sorting?.step = String(localized: "Choosing folders")
                let listed = tracks.enumerated().map { index, url -> [String: Any] in
                    let info = metadata[url]
                    return ["id": "t\(index + 1)", "title": DJTrackName(url, title: info?.title, artist: info?.artist).title,
                            "bpm": info?.bpm ?? 0, "energy": energy(url, info)?.tenths ?? 0, "tags": words(url, info)]
                }
                let folders = try await DJSetAgent.folders(listed)
                try Task.checkCancellation()
                book.folders = folders.compactMap { folder in
                    var seen = Set<String>()
                    let paths = folder.tracks.compactMap { ids[$0]?.path }.filter { seen.insert($0).inserted }
                    return paths.isEmpty ? nil : DJSmartFolder(name: String(folder.name.prefix(40)), why: folder.why, paths: paths)
                }
                saveBook()
                sorting = nil
            } catch {
                if !(error is CancellationError) {
                    sorting?.problem = (error as? DJSetAgent.Problem)?.message ?? String(localized: "Moca could not sort these. Try again.")
                }
            }
            sortTask = nil
        }
    }

    /// The next ones to work on, and whether nobody is waiting for them. None while it rests.
    private func take(_ count: Int, from work: inout [URL]) -> (batch: [URL], quiet: Bool) {
        let first = work.lazy.filter(wanted.contains).prefix(count)
        let quiet = first.isEmpty, batch = quiet ? (rest.reason == nil ? Array(work.prefix(count)) : []) : Array(first)
        let gone = Set(batch)
        work.removeAll(where: gone.contains)
        return (batch, quiet)
    }

    private func goOn() {
        nextLoudness()
        nextQuality()
        nextLabel()
        nextHear()
        measure(unmeasured)
    }

    var waiting: Int { max(labelWork.count + (labelling ? 1 : 0), hearWork.count + hearing) }

    // MARK: Listening

    /// Listens to the tracks nobody has listened to yet. `again` also takes the ones only this Mac measured.
    func hear(_ tracks: [URL], again: Bool = false, metadata: [URL: DJTrackMetadata]) {
        guard FeatureFlags.trackInfo, hearProblem == nil else { return }
        // A few by hand are being waited for. A whole library is not, whoever asked.
        if again, tracks.count <= 12 { wanted.formUnion(tracks) }
        for url in tracks where heard[url] == nil || again && heard[url]?.by != "astra" {
            // Not read yet: it comes back here once it is, so it does not count as asked.
            guard let info = metadata[url], askedHear.insert(url).inserted || again && !hearWork.contains(where: { $0.url == url }) else { continue }
            let name = DJTrackName(url, title: info.title, artist: info.artist)
            var row: [String: Any] = ["path": url.path, "title": name.title]
            row["artist"] = name.artist
            row["bpm"] = info.bpm
            row["key"] = info.key
            hearWork.append((url, row))
        }
        nextHear()
    }

    func retryHearing(_ tracks: [URL], metadata: [URL: DJTrackMetadata]) {
        hearProblem = nil
        hear(tracks, metadata: metadata)
    }

    /// Everything new in the library, on its own, unless it would be a big bill.
    func hearLibrary(_ tracks: [URL], metadata: [URL: DJTrackMetadata]) {
        Task {
            if !earsKnown, let found = await DJSetAgent.state() { astra = found.astra; onPlan = found.onPlan; earsKnown = true }
            held = astra && tracks.filter { heard[$0] == nil }.count > Self.freely
            if !held { hear(tracks, metadata: metadata) }
            measure(tracks.filter { metadata[$0] != nil && (held || heard[$0] != nil) })
        }
    }

    /// The levels of tracks heard before there were levels. Listening to a new one brings them along.
    private func measure(_ tracks: [URL]) {
        guard FeatureFlags.trackInfo, measureTask == nil else { return }
        let missing = tracks.filter { sounds[$0] == nil && !askedMeasure.contains($0) }
        guard !missing.isEmpty else { return }
        measureTask = Task {
            for start in stride(from: 0, to: missing.count, by: 4) {
                unmeasured = Array(missing[start...])
                guard rest.reason == nil else { break }
                let batch = Array(missing[start..<min(start + 4, missing.count)])
                // The helper is off or cannot measure: a later visit asks again.
                guard let found = try? await DJSetAgent.measure(batch.enumerated().map { ["id": "t\($0.offset + 1)", "path": $0.element.path] }, quiet: true) else { break }
                askedMeasure.formUnion(batch)
                keep(found, of: batch)
                unmeasured.removeFirst(batch.count)
            }
            measureTask = nil
        }
    }

    private func keep(_ found: [String: DJSound], of batch: [URL]) {
        guard !found.isEmpty else { return }
        var next = sounds
        for (index, url) in batch.enumerated() { if let sound = found["t\(index + 1)"] { next[url] = sound } }
        sounds = shared(next)
        write(sounds, to: soundFile)
    }

    private func write<Value: Encodable>(_ notes: [URL: Value], to file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: notes.map { ($0.key.path, $0.value) })).write(to: file, options: .atomic)
    }

    /// The helper may have been started, or given a key, since the last look.
    func checkEars() { earsKnown = false }

    /// Another model or key: what stopped the listening may be solved.
    func changed(to state: DJSetAgent.State) {
        astra = state.astra
        onPlan = state.onPlan
        earsKnown = true
        hearProblem = nil
    }

    /// Eight at a time, once the stores have said what they know about them. Four when nobody waits, so a pause is soon a pause.
    private func nextHear() {
        guard hearing == 0, !hearWork.isEmpty else { return }
        var open = hearWork.indices.filter { wanted.contains(hearWork[$0].url) }
        let quiet = open.isEmpty
        if quiet, rest.reason == nil { open = Array(hearWork.indices) }
        guard !open.isEmpty else { return }
        let size = quiet ? 4 : 8, labelsRun = labelling || (rest.reason == nil ? !labelWork.isEmpty : labelWork.contains(where: wanted.contains))
        let ready = open.filter { labels[hearWork[$0].url]?.votes != nil || unlabelled.contains(hearWork[$0].url) || !labelsRun }.prefix(size)
        guard ready.count == min(size, open.count) || !labelsRun else { return }
        let batch = ready.map { hearWork[$0] }
        for index in ready.reversed() { hearWork.remove(at: index) }
        listeningTracks = batch.map(\.url)
        Task {
            do {
                let found = try await DJSetAgent.listen(batch.enumerated().map { index, item in
                    var row = item.row
                    row["id"] = "t\(index + 1)"
                    row["energy"] = labels[item.url]?.energy
                    return row
                }, quiet: quiet)
                var next = heard
                for (index, item) in batch.enumerated() { if let notes = found.notes["t\(index + 1)"] { next[item.url] = notes } }
                next = shared(next)
                heard = next
                write(next, to: heardFile)
                keep(found.sounds, of: batch.map(\.url))
                var timings: [URL: DJTrackParts] = [:]
                for (index, item) in batch.enumerated() { timings[item.url] = found.parts["t\(index + 1)"] }
                keepParts(timings)
                await readStemTimes(batch.map(\.url))
                for (index, item) in batch.enumerated() { if let sections = found.sections["t\(index + 1)"] { await CueStore.shared.hear(sections, in: item.url) } }
                listeningTracks = []
                if let problem = found.problem {
                    stopHearing(problem, asking: batch.map(\.url).filter { heard[$0] == nil })
                } else { nextHear() }
            } catch {
                listeningTracks = []
                stopHearing(error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "Moca could not listen. Try again.")), asking: batch.map(\.url))
            }
        }
    }

    /// Everything that was waiting may be asked for again.
    private func stopHearing(_ problem: DJSetAgent.Problem, asking urls: [URL]) {
        askedHear.subtract(urls + hearWork.map(\.url))
        hearWork = []
        hearProblem = problem
    }

    /// `shapes` also finds the sections, which takes longer and only sets need.
    /// `quietly` is for the library, which can wait for the charger.
    func request(_ tracks: [URL], shapes: Bool = true, quietly: Bool = false, bpm: (URL) -> Int?) {
        if !quietly { wanted.formUnion(tracks) }
        for url in tracks {
            if FeatureFlags.trackInfo, labels[url]?.votes == nil, askedLabels.insert(url).inserted { labelWork.append(url) }
            if shapes, askedShapes.insert(url).inserted { shapeWork.append((url, bpm(url))) }
            if askedQuality.insert(url).inserted { qualityWork.append(url); loudWork.append(url) }
        }
        nextLoudness()
        nextQuality()
        nextLabel()
        nextShape()
    }

    /// Reads the files not read yet, or changed since, one at a time. A few are shown together, so lists are not drawn for each.
    private func nextQuality() {
        guard qualityTask == nil, !qualityWork.isEmpty else { return }
        qualityTask = Task {
            while true {
                let (batch, quiet) = take(8, from: &qualityWork), known = files
                guard !batch.isEmpty else { break }
                let found = await Task.detached(priority: quiet ? .background : .utility) { () -> [URL: DJFileQuality] in
                    var found: [URL: DJFileQuality] = [:]
                    for url in batch {
                        if let old = known[url], let now = DJFileQuality.stamp(url), now == (old.bytes, old.modified) { continue }
                        found[url] = await DJFileQuality.read(url)
                    }
                    return found
                }.value
                guard !found.isEmpty else { continue }
                files.merge(found) { $1 }
                write(files, to: qualityFile)
            }
            qualityTask = nil
        }
    }

    private func nextLoudness() {
        guard loudTask == nil, !loudWork.isEmpty else { return }
        loudTask = Task {
            while true {
                let (batch, quiet) = take(6, from: &loudWork), known = loudness
                guard !batch.isEmpty else { break }
                let found = await Task.detached(priority: quiet ? .background : .utility) { () -> [URL: DJLoudness] in
                    var found: [URL: DJLoudness] = [:]
                    for url in batch {
                        if let old = known[url], let now = DJFileQuality.stamp(url), now == (old.bytes, old.modified) { continue }
                        found[url] = DJLoudness.read(url)
                    }
                    return found
                }.value
                guard !found.isEmpty else { continue }
                loudness.merge(found) { $1 }
                write(loudness, to: loudFile)
            }
            loudTask = nil
        }
    }

    /// Volume and low end of these tracks, measuring the ones not read yet.
    func loudness(for tracks: [URL]) async -> [URL: DJLoudness] {
        let missing = tracks.filter { loudness[$0] == nil }
        guard !missing.isEmpty else { return loudness }
        // Three at a time: each one reads a whole track.
        await withTaskGroup(of: (URL, DJLoudness?).self) { group in
            var next = missing.makeIterator()
            func start() {
                guard !Task.isCancelled, let url = next.next() else { return }
                group.addTask(priority: .userInitiated) { await Task.detached { (url, DJLoudness.read(url)) }.value }
            }
            for _ in 0..<3 { start() }
            for await (url, level) in group {
                if let level { loudness[url] = level }
                start()
            }
        }
        write(loudness, to: loudFile)
        return loudness
    }

    private func nextLabel() {
        guard !labelling, let url = take(1, from: &labelWork).batch.first else { return }
        labellingTrack = url
        Task {
            let state = await TrackInfoClient.shared.fetch(url) { _ in }
            labellingTrack = nil
            switch state {
            case .ready(let info):
                var energy: Int?
                if case .number(let value) = info.labels.energy?.value { energy = Int(value) }
                labels[url] = Labels(energy: energy,
                                     votes: DJTagger.votes(
                                        heard: info.localSources.flatMap { $0.styles ?? [] }.map { ($0.label, $0.p) },
                                        stores: info.storeSources.compactMap { source in (source.subGenre.flatMap { $0.isEmpty ? nil : $0 } ?? source.genre).map { (source.name, $0) } },
                                        file: info.localSources.first { $0.kind == "tag" }?.genre),
                                     at: Date())
                save()
            case .offline:
                // The agent is not running: let a later visit ask again.
                askedLabels.subtract(labelWork + [url])
                labelWork = []
                nextHear()
                return
            default: unlabelled.insert(url)
            }
            nextLabel()
            nextHear()
        }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Dictionary(uniqueKeysWithValues: labels.map { ($0.key.path, $0.value) }))
            .write(to: file, options: .atomic)
    }

    private func nextShape() {
        guard !shaping, !shapeWork.isEmpty else { return }
        shaping = true
        let (url, bpm) = shapeWork.removeFirst()
        Task {
            let analysis = await analysis(url, bpm: bpm)
            bars[url] = DJBars(analysis)
            shapes[url] = Self.shape(analysis)
            shaping = false
            nextShape()
        }
    }

    /// The same markers Analyze shows, from its cache or measured now and left there for it.
    func shape(_ url: URL, bpm: Int?) async -> DJTrackShape { Self.shape(await analysis(url, bpm: bpm)) }

    /// The bars of these tracks, measuring the ones not read yet.
    func bars(for tracks: [URL], bpm: (URL) -> Int?, progress: (Int, Int) -> Void = { _, _ in }) async -> [URL: DJBars] {
        var found = bars
        let missing = tracks.filter { found[$0] == nil }.map { (url: $0, bpm: bpm($0)) }
        guard !missing.isEmpty else { return found }
        progress(0, missing.count)
        // Three at a time: each one reads a whole track.
        await withTaskGroup(of: (URL, DJBars?).self) { group in
            var next = missing.makeIterator(), done = 0
            func start() {
                guard !Task.isCancelled, let track = next.next() else { return }
                group.addTask { (track.url, DJBars(await self.analysis(track.url, bpm: track.bpm))) }
            }
            for _ in 0..<3 { start() }
            for await (url, bars) in group {
                found[url] = bars
                done += 1
                progress(done, missing.count)
                start()
            }
        }
        return found
    }

    private static func shape(_ analysis: CueAnalysis?) -> DJTrackShape {
        DJTrackShape(marks: (analysis?.cues ?? []).filter { !$0.isSuggestion }.compactMap { cue in
            DJTrackShape.Part(rawValue: cue.kind.title).map { .init(part: $0, time: cue.time) }
        })
    }

    private func analysis(_ url: URL, bpm: Int?) async -> CueAnalysis? {
        let stored = await CueStore.shared.analysis(for: url)
        var analysis = stored?.isCurrent == true ? stored?.analysis : nil   // what waits for its bars is never current
        if analysis == nil {
            let found = await Task.detached(priority: .utility) { () -> CueAnalysis? in
                let accessed = url.startAccessingSecurityScopedResource()
                defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                return try? CueDetector.analyze(url: url, bpmHint: bpm.map(Double.init))
            }.value
            if let found {
                let merged = found.keeping(stored?.analysis)
                await CueStore.shared.store(merged, edited: false, for: url)
                analysis = merged
            }
        }
        return analysis
    }
}

extension DJBars {
    /// The grid Analyze draws, counted from the phrase its drops and breaks agree on. Most tracks start on
    /// it; one with a pickup is cued at its first whole phrase.
    nonisolated init?(_ analysis: CueAnalysis?) {
        guard let grid = analysis?.grid, grid.bpm.isFinite, grid.bpm > 0, grid.downbeat.isFinite else { return nil }
        // A first beat a hair before the file starts is still bar 1.
        let first = grid.downbeats?.isEmpty == false ? 0 : Int((-grid.downbeat / grid.barPeriod - 0.06).rounded(.up))
        var votes = [Int](repeating: 0, count: Self.phrase)
        for cue in analysis?.cues ?? [] where !cue.isSuggestion && cue.kind != .intro && cue.kind != .cue {
            let bar = grid.bar(at: cue.time + grid.barPeriod / 2) - first
            votes[((bar % Self.phrase) + Self.phrase) % Self.phrase] += cue.kind == .drop ? 2 : 1
        }
        let most = votes.indices.max { votes[$0] < votes[$1] } ?? 0
        let start = first + (Double(votes[0]) * 1.5 >= Double(votes[most]) ? 0 : most)
        let map = grid.downbeats.map { Array($0.dropFirst(start)) } ?? []
        self.init(lines: map.isEmpty ? [grid.time(ofBar: start)] : map, period: grid.barPeriod, sure: grid.isSure)
        cueLines = grid.downbeats?.isEmpty == false ? grid.downbeats : [grid.downbeat]
    }
}
