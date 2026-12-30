import Foundation

nonisolated struct DJExportReply: Decodable, Sendable {
    struct Step: Decodable, Equatable, Sendable {
        let phase: String
        var current = 0
        var total = 0
    }

    struct Device: Decodable, Identifiable, Sendable {
        let id, name: String
        let format: String?
        let free: Int64?
        let can_export: Bool
        let existing: Bool?
    }
    var devices: [Device]?
    var exporter_installed: Bool?
    var saved: Bool?
    var folder, destination: String?
    var count: Int?
    var cues: Int?
}

/// The line to Moca, the AI agent on this Mac, and the rules that turn its plans into valid sets. Only
/// text about the tracks is sent: titles, styles, tempo, key, energy and lengths. Only `listen` names files, and only
/// when the artist saved an OpenAI key does the helper send their sound out.
nonisolated enum DJSetAgent {
    struct Plan: Codable, Equatable, Sendable {
        struct Moment: Codable, Equatable, Sendable { var name: String; var minutes: Int; var energy: Int; var tracks: [String] }
        struct Anchor: Codable, Equatable, Sendable { var track: String; var atMinute: Int; var impactSeconds: Double? }
        var name: String
        var minutes: Int
        var startsAt: Int?
        var moments: [Moment]
        var anchor: Anchor?
        var spares: [String]
    }

    struct Problem: Error, Equatable, Sendable {
        let code: String
        let message: String
        /// When it is worth trying again, if that is known.
        var until: Date?

        /// The artist's ChatGPT plan has nothing left. It comes back by itself.
        var isPlanLimit: Bool { code == "plan_limit" }

        init(code: String, message: String, until: Date? = nil) { (self.code, self.message, self.until) = (code, message, until) }

        /// What the helper answered instead.
        init(_ said: Said?) {
            self.init(code: said?.error ?? "failed", message: local(said?.message) ?? String(localized: "Moca could not answer. Try again."),
                      until: said?.until.map(Date.init(timeIntervalSince1970:)))
        }
    }

    struct Said: Decodable, Sendable { var error, message: String?; var until: Double? }

    // MARK: Talking to the helper

    /// The helper speaks English. What it says is in the app's own list of phrases.
    private static func local(_ message: Any?) -> String? { (message as? String).map { MocaFolder.here(String(localized: String.LocalizationValue($0))) } }

    static let base: URL = {
        #if DEBUG
        // Unit tests never reach the real helper: it could spend the artist's key.
        if NSClassFromString("XCTestCase") != nil { return URL(string: "http://127.0.0.1:9")! }
        #endif
        #if MOCA_LIVE_DEV
        // A test copy can talk to a helper of its own.
        let port = UserDefaults.standard.integer(forKey: "MocaPort")
        if port > 0 { return URL(string: "http://127.0.0.1:\(port)")! }
        #endif
        return URL(string: "http://127.0.0.1:47324")!
    }()

    /// Turns the helper on when it is off. The app sets this; without it nothing is started.
    nonisolated(unsafe) static var wake: @Sendable () async -> Bool = { false }

    /// The helper is only started when something needs it: the first call that finds nobody there starts it and goes again.
    private static func awake<Answer>(_ call: () async throws -> Answer) async throws -> Answer {
        do { return try await call() } catch let error as URLError where error.code == .cannotConnectToHost {
            guard await wake() else { throw error }
            return try await call()
        }
    }

    static func request(_ path: String, _ body: [String: Any], timeout: TimeInterval) throws -> URLRequest {
        var call = URLRequest(url: base.appendingPathComponent(path))
        call.httpMethod = "POST"
        call.timeoutInterval = timeout
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.setValue("1", forHTTPHeaderField: "X-Mocawave")
        call.httpBody = try JSONSerialization.data(withJSONObject: body)
        return call
    }

    /// A request with one answer.
    private static func ask<Answer: Decodable>(_ path: String, _ body: [String: Any], timeout: TimeInterval = 600) async throws -> Answer {
        do {
            let call = try request(path, body, timeout: timeout)
            let (data, response) = try await awake { try await URLSession.shared.data(for: call) }
            if (response as? HTTPURLResponse)?.statusCode == 200 { return try JSONDecoder().decode(Answer.self, from: data) }
            throw Problem(try? JSONDecoder().decode(Said.self, from: data))
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            throw Problem(code: "offline", message: String(localized: "Moca did not start on this Mac. Settings › AI says what to do."))
        }
    }

    private static var vocabulary: [String: [String]] {
        ["genres": DJTag.genres, "moods": DJTag.moods, "moments": DJTag.moments, "sounds": DJTag.sounds]
    }

    static func tag(_ tracks: [[String: Any]]) async throws -> [String: DJTagSet] {
        struct Answer: Decodable {
            struct Row: Decodable { let id: String; let genres, moods, moments, sounds: [String] }
            let tracks: [Row]
        }
        let answer: Answer = try await ask("tags", ["tracks": tracks, "vocabulary": vocabulary])
        return Dictionary(answer.tracks.map { ($0.id, DJTagSet(genres: $0.genres, moods: $0.moods, moments: $0.moments, sounds: $0.sounds)) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// The artist keeps a copy in the cloud, so Moca may also reuse what somebody already worked out for the same recording.
    static let cloudKey = "MocaCloudCopy"
    nonisolated static var usesCloud: Bool { UserDefaults.standard.bool(forKey: cloudKey) }

    /// Tracks listened to from start to end. This one names the files, for the helper on this Mac to open.
    /// `problem` is what stopped it halfway: what was heard until then is still good.
    static func listen(_ tracks: [[String: Any]], quiet: Bool = false) async throws -> (notes: [String: DJHeard], sounds: [String: DJSound], sections: [String: DJHeardSections], parts: [String: DJTrackParts], problem: Problem?) {
        struct Answer: Decodable {
            struct Row: Decodable { let id, about, vocals, by: String; let recipe, at: String?; let traits, genres, moods, moments, sounds: [String]; let heard: DJHeardSections?; let parts: DJTrackParts? }
            let tracks: [Row]
            let sounds: [String: DJSound]?
            let problem: Said?
        }
        let answer: Answer = try await ask("listen", ["tracks": tracks, "vocabulary": vocabulary, "cloud": usesCloud, "quiet": quiet])
        let notes = Dictionary(answer.tracks.map { row in
            var seen = Set<String>()
            let traits = row.traits.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32)) }
                .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
            let tags = DJTagSet(genres: row.genres, moods: row.moods, moments: row.moments, sounds: row.sounds).cleaned()
            return (row.id, DJHeard(traits: Array(traits.prefix(6)), about: String(row.about.prefix(300)), vocals: row.vocals, tags: tags, by: row.by, recipe: row.recipe, at: row.at))
        }, uniquingKeysWith: { first, _ in first })
        let sections = Dictionary(answer.tracks.compactMap { row in row.heard.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
        let parts = Dictionary(answer.tracks.compactMap { row in row.parts.map { (row.id, $0) } }, uniquingKeysWith: { first, _ in first })
        return (notes, answer.sounds ?? [:], sections, parts, answer.problem.map { Problem($0) })
    }

    /// Only the measurements, made on this Mac. Nothing is sent anywhere, so nothing is paid.
    static func measure(_ tracks: [[String: Any]], quiet: Bool = false) async throws -> [String: DJSound] {
        struct Answer: Decodable { let sounds: [String: DJSound] }
        let answer: Answer = try await ask("measure", ["tracks": tracks, "cloud": usesCloud, "quiet": quiet])
        return answer.sounds
    }

    /// When voices and solos play in one track, heard by Astra. About half a minute.
    static func parts(_ url: URL) async throws -> DJTrackParts { try await ask("parts", ["path": url.path, "cloud": usesCloud]) }

    /// The sections of a track that was listened to before they were asked for. A fresh hearing never comes from the cloud,
    /// where it could be the same one again.
    static func sections(_ url: URL, bpm: Int?, fresh: Bool = false) async throws -> (DJHeardSections, DJTrackParts?) {
        struct Answer: Decodable {
            let sections: [DJHeardSections.Section]
            let recipe, at: String?
            let parts: DJTrackParts?
        }
        var row: [String: Any] = ["path": url.path, "cloud": usesCloud && !fresh]
        row["bpm"] = bpm
        let result: Answer = try await ask("sections", row)
        return (.init(sections: result.sections, recipe: result.recipe, at: result.at), result.parts)
    }

    /// What the helper has at hand. The key itself is never told, only that there is one.
    struct State: Decodable, Equatable, Sendable {
        /// astra, chatgpt, opus, sonnet or haiku.
        var listener: String
        var key, astra, claude, ears, ffmpeg: Bool
        /// nil with a helper from before the cloud.
        var cloud: Cloud?
        /// nil with a helper from before the connector.
        var chats: Chats?
        /// The saved key goes on when the ChatGPT plan runs out. nil with a helper from before the plan.
        var spare: Bool?
        /// Astra may search for new music on that plan. nil with a helper from before it could.
        var director: Bool?
        /// Astra listens on the artist's ChatGPT plan, so nothing is charged by the track.
        var onPlan: Bool { listener == "chatgpt" }
    }

    /// The ChatGPT plan on this Mac: `ready`, or why it cannot listen.
    struct ChatPlan: Decodable, Equatable, Sendable {
        var status: String
        var message: String?
        /// Percent of the week, or of the hours, that is gone.
        var used: Int?
        var until: Double?
        var problem: Problem? { status == "ready" ? nil : Problem(Said(error: status, message: message, until: until)) }
    }

    /// Looks at the plan without spending any of it. About two seconds.
    static func planLeft() async throws -> ChatPlan { try await ask("plan", [:]) }

    /// The chats outside the app that can use Mocawave.
    struct Chats: Decodable, Equatable, Sendable {
        enum Link: String, Decodable, Sendable { case on, off, missing }
        /// What a chat runs to reach Mocawave.
        var command: [String]
        var claude, chatgpt: Link
    }

    static func connect(_ chat: String, _ on: Bool) async throws -> Chats { try await ask("chats", ["chat": chat, "on": on]) }

    // MARK: New music

    /// A track the person does not have, and where DJs played it.
    struct Fresh: Decodable, Equatable, Sendable {
        struct Seen: Decodable, Equatable, Sendable {
            var set, on, next_to, url, credit: String?
            /// Tracklist sites open the name with the date. The year at the end is enough.
            var name: String? {
                guard let set else { return nil }
                let bare = set.replacingOccurrences(of: #"^\d{4}(-\d{2}){0,2}\s+-\s+"#, with: "", options: .regularExpression)
                return bare == set ? set : bare + " (\(set.prefix(4)))"
            }
        }
        var id, artist, title: String
        var beside, same_set, shows: Int
        var have_version: String?
        /// The artist of the set or playlist it resembles, when the style brought it and not the sets.
        var like: String?
        /// The genres of who made it, most telling first.
        var genres: [String]?
        var seen: [Seen]?
        /// Only what Astra chose: its reason, a page about the track, and where it came from: sets, web or memory.
        var why, page, from: String?
    }

    /// What Apple's shop has of a track. `state` is same, other (only another version), none, or later when it could not be asked yet.
    struct Shop: Decodable, Equatable, Sendable {
        var state: String
        var artist, title, year, link, preview, art, genre: String?
        /// The genres of who made it, most telling first.
        var genres: [String]?
        var seconds: Int?
        /// The year it came out, when the shop says.
        var released: String? { year.flatMap { $0.isEmpty ? nil : $0 } }
    }

    /// `lists` are the ones the person made; the Wishlist is every track that is not in the library yet.
    struct Kept: Decodable, Equatable, Sendable { var artist, title: String; var link: String?; var lists: [String]?; var have: Bool? }

    /// `known` is how many of the tracks sent were found in the sets.
    /// `wishlist` counts what was kept last too. `page` is the `next` of the answer before, and `skip` what is there already.
    /// `alike` brings artists of the same style, whoever plays them.
    static func discover(_ tracks: [[String: String]], look: String, newArtists: Bool, genres: [String] = [], wishlist: Bool = false, alike: Bool = false, page: Int = 0,
                         skip: [String] = []) async throws -> (known: Int, found: [Fresh], next: Int?) {
        struct Answer: Decodable { let known: Int; let found: [Fresh]; let next: Int? }
        let answer: Answer = try await ask("discover/find", ["tracks": tracks, "look": look, "new_artists": newArtists, "genres": genres, "wishlist": wishlist, "alike": alike, "page": page, "skip": skip])
        return (answer.known, answer.found, answer.next)
    }

    /// What Astra is doing while it looks for music: read, sets, alike, web or check. `words` are those of a search on the web.
    struct Step: Decodable, Equatable, Sendable { var step: String; var words: String? }

    /// Astra looks for music that goes with these tracks, on the artist's ChatGPT plan. It takes about a minute and a half, and stops when the task does.
    static func direct(_ body: [String: Any], _ step: (Step) -> Void) async throws -> (idea: String, found: [Fresh]) {
        struct Event: Decodable { let type: String; let step, words, idea: String?; let found: [Fresh]? }
        do {
            let call = try request("discover/direct", body, timeout: 400)
            let (bytes, response) = try await awake { try await URLSession.shared.bytes(for: call) }
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem(nil) }
            for try await line in bytes.lines {
                let data = Data(line.utf8)
                guard let event = try? JSONDecoder().decode(Event.self, from: data) else { continue }
                switch event.type {
                case "step": step(Step(step: event.step ?? "", words: event.words))
                case "done": return (event.idea ?? "", event.found ?? [])
                default: throw Problem(try? JSONDecoder().decode(Said.self, from: data))
                }
            }
            try Task.checkCancellation()
            throw Problem(nil)
        } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch is URLError {
            throw Problem(code: "offline", message: String(localized: "Moca did not start on this Mac. Settings › AI says what to do."))
        }
    }

    static func shop(_ tracks: [[String: String]]) async throws -> [Shop] {
        struct Answer: Decodable { let tracks: [Shop] }
        let answer: Answer = try await ask("discover/shop", ["tracks": tracks])
        return answer.tracks
    }

    static func kept() async throws -> [Kept] {
        struct Answer: Decodable { let kept: [Kept] }
        let answer: Answer = try await ask("discover/kept", [:])
        return answer.kept
    }

    /// False when Discover did not recognise the track, so nothing was saved.
    static func say(_ track: [String: String], lists: [String] = [], outOf: [String] = []) async throws -> Bool {
        struct Answer: Decodable { let saved: [Bool] }
        var sent: [String: Any] = track
        if !lists.isEmpty { sent["lists"] = lists }
        if !outOf.isEmpty { sent["out_of"] = outOf }
        let answer: Answer = try await ask("discover/answer", ["tracks": [sent]])
        return answer.saved.first == true
    }

    /// Another name for a list, or none to undo it. Its tracks stay in the Wishlist.
    static func rename(list: String, to name: String?) async throws {
        struct Answer: Decodable { let tracks: Int }
        let _: Answer = try await ask("discover/list", ["list": list, "new_name": name ?? ""])
    }

    // MARK: The copy in the cloud

    struct Cloud: Decodable, Equatable, Sendable {
        /// This copy of Mocawave knows which project to use.
        var ready: Bool
        var email: String?
        /// The username, and whether this person may invite others. nil from a helper from before the invitations.
        var name: String?
        var host: Bool?
        var busy: Bool
        var done, total: Int
        /// Seconds since 1970, when the last copy ended whole.
        var last: Double?
        var problem: String?
        var message: String? { local(problem) }
    }

    enum Bytes: Sendable { case bytes(Data), file(URL) }

    /// The password goes to the helper once, to sign in. Neither keeps it.
    static func cloudEnter(email: String, password: String) async throws -> Cloud { try await ask("cloud/enter", ["email": email, "password": password]) }
    static func cloudJoin(email: String, name: String, password: String, invite: String) async throws -> Cloud {
        try await ask("cloud/join", ["email": email, "name": name, "password": password, "invite": invite])
    }
    static func cloudInvite() async throws -> String {
        struct Answer: Decodable { let code: String }
        let answer: Answer = try await ask("cloud/invite", [:])
        return answer.code
    }
    static func cloudLeave() async throws -> Cloud { try await ask("cloud/leave", [:]) }
    static func cloudSend() async throws -> Cloud { try await ask("cloud/send", [:]) }

    /// Tells what the app has and learns what to hand over.
    static func cloudLook(root: String, files: [String: [Double]]) async throws -> [String] {
        struct Answer: Decodable { let want: [String] }
        let answer: Answer = try await ask("cloud/look", ["root": root, "files": files])
        return answer.want
    }

    /// The playlists of the person signed in, each track as the file of this Mac that has the same audio.
    static func cloudPlaylists() async throws -> [DJPlaylist] {
        struct Answer: Decodable { let playlists: [DJPlaylist] }
        let answer: Answer = try await ask("cloud/playlists", [:])
        return answer.playlists
    }

    static func cloudHand(_ name: String, from source: Bytes) async throws {
        var call = try request("cloud/file/" + name, [:], timeout: 300)
        call.httpBody = nil
        let answer: (Data, URLResponse)
        switch source {
        case .bytes(let data): answer = try await URLSession.shared.upload(for: call, from: data)
        case .file(let url): answer = try await URLSession.shared.upload(for: call, fromFile: url)
        }
        guard (answer.1 as? HTTPURLResponse)?.statusCode == 200 else { throw Problem(code: "failed", message: String(localized: "Moca could not answer. Try again.")) }
    }

    /// nil when the helper is not running and could not be started.
    static func state() async -> State? {
        if let now = await look() { return now }
        return await wake() ? await look() : nil
    }

    /// Only looks: nothing is started.
    static func look() async -> State? {
        var call = URLRequest(url: base)
        call.timeoutInterval = 5
        call.setValue("1", forHTTPHeaderField: "X-Mocawave")
        guard let (data, _) = try? await URLSession.shared.data(for: call) else { return nil }
        return try? JSONDecoder().decode(State.self, from: data)
    }

    /// An empty key forgets the one saved.
    static func change(listener: String? = nil, key: String? = nil, spare: Bool? = nil, director: Bool? = nil) async throws -> State {
        var body: [String: Any] = [:]
        body["director"] = director
        body["spare"] = spare
        body["listener"] = listener
        body["key"] = key
        return try await ask("settings", body)
    }

    struct Folder: Decodable, Sendable { let name, why: String; let tracks: [String] }

    static func folders(_ tracks: [[String: Any]]) async throws -> [Folder] {
        struct Answer: Decodable { let folders: [Folder] }
        let answer: Answer = try await ask("folders", ["tracks": tracks])
        return answer.folders
    }

    static func exportDestination(_ body: [String: Any], progress: (@MainActor (DJExportReply.Step) -> Void)? = nil) async throws -> DJExportReply {
        guard let progress else { return try await ask("rekordbox/export", body, timeout: 60) }
        var call = try request("rekordbox/export", body, timeout: 3900)
        call.setValue("application/x-ndjson", forHTTPHeaderField: "Accept")
        let decoder = JSONDecoder()
        let unverified = Problem(code: "failed", message: String(localized: "Export not verified. Check the destination before retrying."))
        do {
            let (bytes, response) = try await awake { try await URLSession.shared.bytes(for: call) }
            for try await line in bytes.lines {
                let data = Data(line.utf8)
                if let step = try? decoder.decode(DJExportReply.Step.self, from: data) {
                    await progress(step)
                } else if let issue = try? decoder.decode(Said.self, from: data), issue.error != nil {
                    throw Problem(issue)
                } else if (response as? HTTPURLResponse)?.statusCode == 200,
                          let reply = try? decoder.decode(DJExportReply.self, from: data), reply.saved == true {
                    return reply
                }
            }
        } catch let problem as Problem { throw problem }
        catch { throw unverified }
        throw unverified
    }

    /// The playlists of the rekordbox on this Mac, read from a copy by the helper. Nothing leaves the Mac.
    static func rekordbox() async throws -> DJRekordboxBook { try await ask("rekordbox", [:]) }

    /// What chats outside the app ask for, until the helper goes away. It never starts the helper: with nobody asking,
    /// there is nothing to wait for. False when the helper is off or is from before this.
    static func asked(_ step: (_ call: String, _ name: String, _ input: [String: Any]) -> Void) async -> Bool {
        var call = URLRequest(url: base.appendingPathComponent("app"))
        call.timeoutInterval = 60   // it says something every 15 seconds
        call.setValue("1", forHTTPHeaderField: "X-Mocawave")
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: call), (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        do {
            for try await line in bytes.lines {
                guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any], event["type"] as? String == "tool",
                      let id = event["call"] as? String, let name = event["name"] as? String else { continue }
                step(id, name, event["input"] as? [String: Any] ?? [:])
            }
        } catch {}
        return true
    }

    static func finish(_ call: String, text: String, failed: Bool) async throws {
        _ = try await URLSession.shared.data(for: request("result/" + call, ["text": text, "error": failed], timeout: 20))
    }

    // MARK: Between plans and sets

    static func plan(_ set: DJLiveSet, ids: [URL: String]) -> Plan? {
        guard let moments = set.moments, !set.order.isEmpty else { return nil }
        let anchor = set.anchor.flatMap { ids[$0] }.map { id in
            Plan.Anchor(track: id, atMinute: set.at, impactSeconds: set.impact > 0 ? set.impact : nil)
        }
        return Plan(name: set.name, minutes: set.minutes, startsAt: set.startsAt,
                    moments: moments.map { .init(name: $0.name, minutes: $0.minutes, energy: $0.energy, tracks: $0.tracks.compactMap { ids[$0] }) },
                    anchor: anchor, spares: (set.bench ?? []).compactMap { ids[$0] })
    }

    /// The set the plan describes. Unknown and repeated ids are dropped, and whatever leaves the set waits
    /// on the bench. nil when the plan has no usable track.
    static func apply(_ plan: Plan, to set: DJLiveSet, tracks: [String: URL]) -> DJLiveSet? {
        var used = Set<URL>()
        var old = set.moments ?? []
        let moments = plan.moments.map { moment -> DJSetMoment in
            let name = moment.name.trimmingCharacters(in: .whitespacesAndNewlines)
            var next = DJSetMoment(name: name.isEmpty ? "Moment" : String(name.prefix(40)), minutes: min(480, max(1, moment.minutes)),
                                   energy: min(5, max(1, moment.energy)),
                                   tracks: moment.tracks.compactMap { tracks[$0] }.filter { used.insert($0).inserted })
            // A moment that keeps its name is the same moment, so it stays folded or open.
            if let index = old.firstIndex(where: { $0.name == next.name }) { next.id = old.remove(at: index).id }
            return next
        }
        guard !used.isEmpty else { return nil }
        var result = set
        result.moments = moments
        result.minutes = min(480, max(15, plan.minutes))
        result.startsAt = plan.startsAt.map { (($0 % 1440) + 1440) % 1440 }
        let anchor = plan.anchor.flatMap { tracks[$0.track] }.flatMap { used.contains($0) ? $0 : nil }
        result.anchor = anchor
        if let anchor, let wanted = plan.anchor {
            result.at = min(result.minutes, max(1, wanted.atMinute))
            if let seconds = wanted.impactSeconds, seconds > 0 { result.offset = DJLiveSet.offsetText(seconds) }
            else if anchor != set.anchor { result.offset = "0:00.0" }
        } else { result.at = min(result.minutes, max(1, set.at)) }
        var waiting = Set<URL>()
        result.bench = (set.order + plan.spares.compactMap { tracks[$0] } + (set.bench ?? []))
            .filter { !used.contains($0) && waiting.insert($0).inserted }
        return result
    }

    /// What is off in the timing, in words. nil when the set lands and ends on time.
    static func complaint(_ schedule: DJSetSchedule) -> String? {
        var parts: [String] = []
        if schedule.anchorDrift != 0 {
            parts.append("the anchor lands \(Int(abs(schedule.anchorDrift).rounded())) seconds \(schedule.anchorDrift > 0 ? "late: there is too much music before it" : "early: there is too little music before it")")
        }
        if schedule.endDrift != 0 {
            parts.append("the set ends \(Int(abs(schedule.endDrift).rounded())) seconds \(schedule.endDrift > 0 ? "over: there is too much music" : "short: there is too little music")" + (schedule.landing == nil ? "" : " after the anchor"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "; ")
    }

    /// Up to two small changes, only with tracks left as spares, when they put everything on time.
    static func tighten(_ set: DJLiveSet, from old: DJLiveSet, spares: [URL], durations: [URL: Double],
                        metadata: [URL: DJTrackMetadata], bars: [URL: DJBars] = [:]) async -> DJLiveSet {
        guard complaint(DJSetSchedule(set, durations: durations, bars: bars)) != nil else { return set }
        let playing = Set(set.order), dropped = Set(old.order).subtracting(playing)
        return await Task.detached(priority: .userInitiated) {
            var next = set
            next.bench = spares.filter { !dropped.contains($0) && !playing.contains($0) }
            for _ in 0..<2 {
                guard let fix = DJSetComposer.fixes(next, durations: durations, metadata: metadata, bars: bars, limit: 1).first else { break }
                next = fix.result
            }
            guard complaint(DJSetSchedule(next, durations: durations, bars: bars)) == nil else { return set }
            let used = Set(next.order)
            var waiting = Set<URL>()
            next.bench = ((next.bench ?? []) + (set.bench ?? [])).filter { !used.contains($0) && waiting.insert($0).inserted }
            return next
        }.value
    }

    struct Change: Equatable, Sendable {
        let added: [URL], removed: [URL], moved: [URL]
        var isEmpty: Bool { added.isEmpty && removed.isEmpty && moved.isEmpty }
    }

    /// The fewest tracks that explain the new order.
    static func change(from old: [URL], to new: [URL]) -> Change {
        let before = Set(old), after = Set(new)
        let kept = new.filter(before.contains)
        let place = Dictionary(old.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // Longest run that still climbs: everything outside it moved.
        var best: [[URL]] = []
        for (index, url) in kept.enumerated() {
            let run = best[..<index].filter { place[$0.last!]! < place[url]! }.max { $0.count < $1.count } ?? []
            best.append(run + [url])
        }
        let still = Set(best.max { $0.count < $1.count } ?? [])
        return Change(added: new.filter { !before.contains($0) }, removed: old.filter { !after.contains($0) },
                      moved: kept.filter { !still.contains($0) })
    }
}

/// Where the scripts that set Moca up are. The app people download carries Moca inside; one built from the project has
/// them in the project's folder.
enum MocaFolder {
    static let inside: URL? = Bundle.main.url(forResource: "moca", withExtension: nil)
    /// Opened from the disk image, or from where macOS puts what was just downloaded: a place that goes away.
    static let isPassing = passes(Bundle.main.bundlePath)

    static func passes(_ path: String) -> Bool { path.hasPrefix("/Volumes/") || path.contains("/AppTranslocation/") }

    /// The same words with the full address of each script, when Moca is inside the app.
    static func here(_ text: String, folder: URL? = inside) -> String {
        guard let folder else { return text }
        return text.replacingOccurrences(of: #"zsh scripts/([a-z-]+\.zsh)"#,
                                         with: "zsh \"" + NSRegularExpression.escapedTemplate(for: folder.path) + "/scripts/$1\"", options: .regularExpression)
    }
}
