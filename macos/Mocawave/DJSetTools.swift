import Foundation

/// What Moca can do to a set. Each tool acts at once on the set on screen and answers with the measured
/// result, so the agent can see whether its idea worked. A new ability is one more case in `run`.
@MainActor
final class DJSetTools {
    struct Outcome {
        /// For the agent.
        let text: String
        /// For the artist: what just happened. nil when there is nothing worth showing.
        var note: String? = nil
        var icon = "checkmark"
    }

    struct Refusal: Error { let text: String }

    private let id: UUID
    private let session: DJBrowserSession
    private let library: DJLiveSetStore
    private let names: DJTrackNames
    private let play: (URL, Double?) -> Void
    private var catalogue: [URL] = []

    // Avoid the back-deployed isolated deinit trampoline on older macOS runtimes.
    nonisolated deinit {}

    init(id: UUID, session: DJBrowserSession, library: DJLiveSetStore, names: DJTrackNames, play: @escaping (URL, Double?) -> Void) {
        self.id = id
        self.session = session
        self.library = library
        self.names = names
        self.play = play
    }

    func run(_ name: String, _ input: [String: Any]) async throws -> Outcome {
        if catalogue.isEmpty {
            let set = try? current()
            catalogue = await DJSetCatalogue.gather(session, sets: library.sets, first: (set?.order ?? []) + (set?.bench ?? []))
            catalogue.forEach { _ = names.id(of: $0) }
        }
        switch name {
        case "get_set": return Outcome(text: overview(try current()), note: String(localized: "Looked at the set"), icon: "list.bullet")
        case "search_tracks": return try search(input)
        case "find_replacements": return try replacements(input)
        case "build_set": return try await build(input)
        case "add_tracks":
            let urls = try tracks(input["tracks"]), moment = try moment(input["moment"])
            let before = try input["before"].map { try track($0) }
            return try edit(String(localized: "Added \(names(urls)) to \(moment.name)"), "plus") { set in
                set.add(urls, moment: nil)
                for url in urls { set.place(url, moment: moment.id, before: before) }
            }
        case "remove_tracks":
            let urls = try tracks(input["tracks"]), order = Set(try current().order)
            guard urls.allSatisfy(order.contains) else { throw Refusal(text: "Some of these tracks are not in the set.") }
            return try edit(String(localized: "Took out \(names(urls))"), "minus") { set in urls.forEach { set.moveToBench($0) } }
        case "move_track":
            let url = try inSet(input["track"]), moment = try moment(input["moment"])
            let before = try input["before"].map { try track($0) }
            return try edit("Moved \(title(url))\(before.map { " before \(title($0))" } ?? " to \(moment.name)")", "arrow.up.arrow.down") {
                $0.place(url, moment: moment.id, before: before)
            }
        case "replace_track":
            let old = try inSet(input["old"]), new = try track(input["new"])
            guard !(try current().order.contains(new)) else { throw Refusal(text: "The new track is already in the set. Move it instead.") }
            let anchored = try current().anchor == old
            let seconds = anchored ? await names.impact(new, session: session) : 0
            return try edit(String(localized: "Swapped \(title(old)) for \(title(new))"), "arrow.triangle.2.circlepath") {
                $0.replace(old, with: new)
                if anchored { $0.offset = DJLiveSet.offsetText(seconds) }
            }
        case "edit_moment": return try editMoment(input)
        case "set_timing":
            let minutes = number(input["minutes"]).map { min(480, max(15, $0)) }, start = number(input["starts_at"])
            return try edit("Set the timing" + (minutes.map { ": \(DJSetClock.length(Double($0 * 60)).dropLast(3)) h" } ?? "")
                            + (start.map { $0 < 0 ? ", no clock" : ", from \(DJSetClock.wall($0))" } ?? ""), "clock") { set in
                if let minutes { set.minutes = minutes; set.at = min(set.at, minutes) }
                if let start { set.startsAt = start < 0 ? nil : start % 1440 }
            }
        case "set_anchor":
            let url = try inSet(input["track"]), set = try current()
            guard let minute = number(input["at_minute"]), (1...set.minutes).contains(minute) else {
                throw Refusal(text: "at_minute must be between 1 and \(set.minutes).")
            }
            let seconds: Double
            if let given = (input["impact_seconds"] as? NSNumber)?.doubleValue, given > 0 { seconds = given }
            else { seconds = await names.impact(url, session: session) }
            return try edit("\(title(url)) hits at \(DJSetClock.text(Double(minute * 60), start: set.startsAt))", "flag.fill") {
                $0.anchor = url
                $0.at = minute
                $0.offset = DJLiveSet.offsetText(seconds)
            }
        case "tag_tracks":
            let urls = try tracks(input["tracks"])
            let known = Set(DJTag.Group.allCases.flatMap(DJTag.all))
            let add = input["add"] as? [String] ?? [], remove = input["remove"] as? [String] ?? []
            if let odd = (add + remove).first(where: { !known.contains($0) }) {
                throw Refusal(text: "There is no tag called \(odd). The tags are: \(known.sorted().joined(separator: ", ")).")
            }
            guard !(add + remove).isEmpty else { throw Refusal(text: "Say which tags to add or remove.") }
            if !add.isEmpty { session.setTags(add, true, on: urls) }
            if !remove.isEmpty { session.setTags(remove, false, on: urls) }
            let what = [add.isEmpty ? nil : "+ " + add.joined(separator: ", "), remove.isEmpty ? nil : "− " + remove.joined(separator: ", ")].compactMap { $0 }
            return Outcome(text: "Done.", note: "Tagged \(names(urls)): \(what.joined(separator: " "))", icon: "tag")
        case "rate_tracks":
            let urls = try tracks(input["tracks"]), stars = number(input["stars"])
            let comment = (input["comment"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard stars != nil || !comment.isEmpty else { throw Refusal(text: "Give stars, a comment or both.") }
            if let stars, !(0...DJOpinion.top).contains(stars) { throw Refusal(text: "Stars go from 1 to 5, or 0 to clear them.") }
            for url in urls {
                session.signals.opine(url) {
                    if let stars { $0.stars = stars }
                    // Added under what is there: a chat never erases what the artist wrote.
                    if !comment.isEmpty, $0.comment?.contains(comment) != true { $0.comment = [$0.comment, comment].compactMap { $0 }.joined(separator: "\n") }
                }
            }
            return Outcome(text: "Done.", note: String(localized: "Rated \(names(urls))"), icon: "star")
        case "rate_mix":
            guard let a = try tracks([input["from"] as? String ?? ""]).first, let b = try tracks([input["to"] as? String ?? ""]).first, a != b else { throw Refusal(text: "Say which track goes into which.") }
            let answer = input["answer"] as? String, comment = (input["comment"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard answer != nil || !comment.isEmpty else { throw Refusal(text: "Give an answer, a comment or both.") }
            if let answer, !["works", "does_not_work", "clear"].contains(answer) { throw Refusal(text: "The answer is works, does_not_work or clear.") }
            session.signals.opineMix(a, b) {
                if let answer { $0.works = answer == "clear" ? nil : answer == "works" }
                if !comment.isEmpty, $0.comment?.contains(comment) != true { $0.comment = [$0.comment, comment].compactMap { $0 }.joined(separator: "\n") }
            }
            return Outcome(text: "Done.", note: String(localized: "Rated the mix \(title(a)) → \(title(b))"), icon: answer == "does_not_work" ? "hand.thumbsdown" : "hand.thumbsup")
        case "link_tracks":
            guard let one = try tracks([input["track"] as? String ?? ""]).first else { throw Refusal(text: "Say which track.") }
            let others = try tracks(input["with"]).filter { $0 != one }, on = input["linked"] as? Bool ?? true
            guard !others.isEmpty else { throw Refusal(text: "Say which other track goes well with it.") }
            for other in others { session.signals.link(one, other, on) }
            return Outcome(text: "Done.", note: on ? String(localized: "Connected \(title(one)) with \(names(others))") : String(localized: "Disconnected \(title(one)) from \(names(others))"), icon: "link")
        case "find_similar":
            guard let one = try tracks([input["track"] as? String ?? ""]).first else { throw Refusal(text: "Say which track.") }
            let near = session.partners(one), found = session.similar(to: one, limit: min(30, max(1, number(input["limit"]) ?? 12))).filter { !near.contains($0.url) }
            let lines = near.map { "connected by the artist | " + line($0) } + found.map { "shares \($0.shares.joined(separator: ", ")) | " + line($0.url) }
            return Outcome(text: lines.isEmpty ? "Nothing close was found. The track may not have been listened to yet." : lines.joined(separator: "\n"),
                           note: String(localized: "Looked for tracks like \(title(one))"), icon: "waveform")
        case "avoid_tracks":
            let urls = try tracks(input["tracks"]), on = input["avoid"] as? Bool ?? true
            session.signals.avoid(urls, on)
            return Outcome(text: "Done. They stay in this set until you take them out.",
                           note: on ? String(localized: "Not for sets: \(names(urls))") : String(localized: "Back for sets: \(names(urls))"), icon: on ? "hand.thumbsdown" : "hand.thumbsup")
        case "play":
            let url = try track(input["track"])
            play(url, (input["from_seconds"] as? NSNumber)?.doubleValue)
            return Outcome(text: "Playing.", note: String(localized: "Playing \(title(url))"), icon: "play.fill")
        default: throw Refusal(text: "There is no tool called \(name).")
        }
    }

    // MARK: Reading the input

    private func current() throws -> DJLiveSet {
        guard let set = library.sets.first(where: { $0.id == id }) else { throw Refusal(text: "There is no such set. See list_sets, or the artist deleted it.") }
        return set
    }

    private func number(_ value: Any?) -> Int? { (value as? NSNumber).map { Int($0.doubleValue.rounded()) } }

    private func track(_ value: Any?) throws -> URL {
        guard let text = value as? String, let url = names.track(text) else {
            throw Refusal(text: "There is no track with the id \(value ?? "nothing"). Use ids from get_set or search_tracks.")
        }
        return url
    }

    private func inSet(_ value: Any?) throws -> URL {
        let url = try track(value)
        guard try current().order.contains(url) else { throw Refusal(text: "\(title(url)) is not in the set. Add it first.") }
        return url
    }

    private func tracks(_ value: Any?) throws -> [URL] {
        guard let list = value as? [Any], !list.isEmpty else { throw Refusal(text: "Give at least one track id.") }
        return try list.map { try track($0) }
    }

    private func moment(_ value: Any?) throws -> DJSetMoment {
        let moments = try current().moments ?? []
        guard let text = value as? String, let index = Int(text.dropFirst()), text.hasPrefix("m"), moments.indices.contains(index - 1) else {
            throw Refusal(text: "There is no moment \(value ?? "nothing"). They go from m1 to m\(moments.count), see get_set.")
        }
        return moments[index - 1]
    }

    // MARK: Words

    private func name(_ url: URL) -> DJTrackName {
        let info = session.queue.results[url]
        return DJTrackName(url, title: info?.title, artist: info?.artist)
    }

    private func title(_ url: URL) -> String { name(url).title }

    private func names(_ urls: [URL]) -> String {
        urls.prefix(3).map(title).joined(separator: ", ") + (urls.count > 3 ? " and \(urls.count - 3) more" : "")
    }

    func line(_ url: URL) -> String {
        let info = session.queue.results[url], name = name(url), signals = session.signals
        var parts: [String] = [names.id(of: url), name.title, name.artist ?? "?"]
        let tags = signals.tags(url, info).all
        parts.append(tags.isEmpty ? "no tags" : tags.joined(separator: ", "))
        parts.append(info?.bpm.map { "\($0) BPM" } ?? "BPM ?")
        parts.append(info?.key.map { KeyNotation.current.text($0) } ?? "key ?")
        parts.append(signals.energy(url, info).map { "E\($0.tenths)" } ?? "E?")
        parts.append(info?.duration.map { "\(Int($0.rounded()))s" } ?? "length ?")
        if let drop = signals.shapes[url]?.mainDrop { parts.append("drop at \(Int(drop.rounded()))s") }
        if signals.files[url]?.isLow == true { parts.append("low quality file") }
        if let low = signals.pair(url, info).low { parts.append(String(format: "low end %+.1f dB", low)) }
        if let known = signals.parts[url], known.found {
            func times(_ spans: [DJTrackParts.Span]) -> String { spans.map { "\(DJSetClock.length($0.from))–\(DJSetClock.length($0.to))" }.joined(separator: ", ") }
            parts.append(known.voice.isEmpty ? "no voice" : "voice " + times(known.voice))
            if !known.solo.isEmpty { parts.append("solo " + times(known.solo)) }
        }
        if let opinion = signals.opinion(url) {
            if let stars = opinion.stars { parts.append("the artist gave it \(stars) of 5 stars") }
            if let comment = opinion.comment { parts.append("the artist's comment: “\(comment.replacingOccurrences(of: "\n", with: " "))”") }
        }
        if signals.avoids(url) { parts.append("the artist does not want this in sets") }
        let near = session.partners(url)
        if !near.isEmpty { parts.append("the artist says it goes well with " + near.map { "\(names.id(of: $0)) \(title($0))" }.joined(separator: ", ")) }
        let levels = DJSound.levels(signals.sounds[url], low: signals.loudness[url]?.low)
        if !levels.isEmpty { parts.append(levels.map { "\($0.name.lowercased()) \($0.value)/5" }.joined(separator: ", ")) }
        if let heard = signals.heard[url] { parts.append("notes: " + heard.traits.joined(separator: ", ") + ". " + heard.about) }
        return parts.joined(separator: " | ")
    }

    private var durations: [URL: Double] { session.queue.results.compactMapValues(\.duration) }

    private func timing(_ set: DJLiveSet) -> String {
        let schedule = DJSetSchedule(set, durations: durations, bars: session.signals.bars)
        var text = "Timing: " + (DJSetAgent.complaint(schedule) ?? "everything lands on time") + "."
        let rough = zip(schedule.slots, schedule.slots.dropFirst()).compactMap { a, b -> String? in
            let mix = DJSetTransition(session.queue.results[a.url], session.queue.results[b.url])
            let results = session.queue.results, signals = session.signals
            let rubs = signals.rubs(a.url, b.url, results, mix: b.mix).filter { !$0.liked }
            // Heard and approved: numbers have nothing to add.
            if signals.mixes[a.url, b.url]?.works == true { return nil }
            let steep = mix.fit == .jump || mix.keySteps.map { $0 > 2 } == true || mix.fit == .stretch
            guard steep || !rubs.isEmpty else { return nil }
            let why = (steep ? [mix.text] : []) + rubs.map(\.text)
            return "\(names.id(of: a.url)) → \(names.id(of: b.url)) (\(mix.fit == .jump || rubs.contains(where: \.hard) ? "repair: " : "")\(why.joined(separator: "; ")))"
        }
        if !rough.isEmpty { text += " Rough mixes: " + rough.prefix(16).joined(separator: "; ") + "." }
        return text
    }

    private func verdict(_ opinion: DJMixOpinion) -> String {
        [opinion.works.map { $0 ? "works" : "does not work" }, opinion.comment.map { "“\($0.replacingOccurrences(of: "\n", with: " "))”" }].compactMap { $0 }.joined(separator: ", ")
    }

    func overview(_ set: DJLiveSet) -> String {
        let schedule = DJSetSchedule(set, durations: durations, bars: session.signals.bars)
        var lines = ["\"\(set.name)\", \(set.minutes) minutes, " + (set.startsAt.map { "starts at \(DJSetClock.wall($0))" } ?? "no start time given")]
        if let anchor = set.anchor {
            lines.append("Anchor: \(names.id(of: anchor)) \(title(anchor)), hits \(Int(set.impact.rounded()))s into the track, wanted at minute \(set.at)")
        }
        for (index, moment) in (set.moments ?? []).enumerated() {
            let slots = schedule.slots.filter { $0.moment == index }
            let seconds = slots.isEmpty ? 0 : slots.last!.end - slots.first!.start
            lines.append("m\(index + 1) \(moment.name): planned \(moment.minutes) min, has \(Int((seconds / 60).rounded())), energy \(moment.energy) of 5")
            for slot in slots {
                let position = schedule.slots.firstIndex { $0.url == slot.url } ?? 0
                let said = position > 0 ? session.signals.mixes[schedule.slots[position - 1].url, slot.url].map { " | the artist on the mix into it: " + verdict($0) } : nil
                lines.append("  \(DJSetClock.length(slot.start)) | \(line(slot.url))\(slot.mixText.map { " | mix " + $0 } ?? "")\(said ?? "")")
            }
        }
        if let bench = set.bench, !bench.isEmpty { lines.append("Bench:"); lines += bench.prefix(60).map { "  " + line($0) } + (bench.count > 60 ? ["  and \(bench.count - 60) more"] : []) }
        lines.append(timing(set))
        return lines.joined(separator: "\n")
    }

    // MARK: Tools

    private func edit(_ note: String, _ icon: String, _ change: (inout DJLiveSet) -> Void) throws -> Outcome {
        let before = try current()
        library.edit(id, change)
        let after = try current()
        guard after != before else { throw Refusal(text: "That changed nothing.") }
        session.queue.enqueue(after.order.filter { session.queue.results[$0] == nil })
        return Outcome(text: "Done. " + timing(after), note: note, icon: icon)
    }

    private func search(_ input: [String: Any]) throws -> Outcome {
        let signals = session.signals, results = session.queue.results
        func rank(_ url: URL) -> Int { signals.opinion(url)?.stars ?? 3 }
        let ready = catalogue.filter { results[$0]?.bpm != nil && results[$0]?.duration != nil }
        var counts: [String: Int] = [:]
        for url in ready { for tag in signals.tags(url, results[url]).all { counts[tag, default: 0] += 1 } }
        var found = ready
        var words: [String] = []
        if let text = input["text"] as? String, !text.isEmpty {
            // The same search as the window's. Best match first, unless another order is asked for.
            found = DJSearch.find(text, in: session.searchable(found)).map(\.url)
            words.append("“\(text)”")
        }
        if let tags = input["tags"] as? [String], !tags.isEmpty {
            let known = Set(DJTag.genres), genres = Set(tags.filter(known.contains)), rest = Set(tags).subtracting(genres)
            found = found.filter { url in
                let mine = Set(signals.tags(url, results[url]).all)
                return (genres.isEmpty || !mine.isDisjoint(with: genres)) && rest.isSubset(of: mine)
            }
            words.append(tags.joined(separator: ", "))
        }
        let low = number(input["bpm_min"]), high = number(input["bpm_max"])
        if low != nil || high != nil {
            found = found.filter { (low ?? 0)...max(low ?? 0, high ?? 999) ~= results[$0]!.bpm! }
            words.append("\(low.map(String.init) ?? "up to")\(low != nil && high != nil ? "–" : low != nil ? "+" : " ")\(high.map(String.init) ?? "") BPM")
        }
        let calm = number(input["energy_min"]), hot = number(input["energy_max"])
        if calm != nil || hot != nil {
            found = found.filter { url in signals.energy(url, results[url]).map { ((calm ?? 1)...max(calm ?? 1, hot ?? 10)).contains($0.tenths) } ?? false }
            words.append("energy \(calm ?? 1)–\(hot ?? 10)")
        }
        if let text = input["near_key"] as? String, let key = CamelotKey(tag: text) {
            found = found.filter { url in results[url]?.key.flatMap { CamelotKey($0) }.map { CamelotRelation(from: key, to: $0) <= .diagonal } ?? false }
            words.append("mixes with \(key.shown)")
        }
        if let least = number(input["stars_min"]), least > 0 {
            found = found.filter { (signals.opinion($0)?.stars ?? 0) >= least }
            words.append("\(least)★+")
        }
        if input["not_in_set"] as? Bool == true { let order = Set(try current().order); found = found.filter { !order.contains($0) } }
        switch input["sort"] as? String {
        case "energy": found.sort { (signals.energy($0, results[$0])?.tenths ?? 0) < (signals.energy($1, results[$1])?.tenths ?? 0) }
        case "bpm": found.sort { results[$0]!.bpm! < results[$1]!.bpm! }
        case "title": found.sort { title($0).localizedCaseInsensitiveCompare(title($1)) == .orderedAscending }
        // The best loved first, so a long library never hides them. Without stars a track stands in the middle.
        default: found = found.enumerated().sorted { (rank($1.element), $0.offset) < (rank($0.element), $1.offset) }.map(\.element)
        }
        let limit = min(200, max(1, number(input["limit"]) ?? 60))
        let unread = catalogue.count - ready.count
        let head = "\(found.count) of \(ready.count) tracks" + (unread > 0 ? " (\(unread) more are still being read)" : "")
            + ". Tags: " + counts.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        // What was turned down says more about taste than any question.
        let turned = session.allTracks.filter(signals.avoids).prefix(12).map { "\(title($0)) (\(signals.words($0, results[$0]).prefix(5).joined(separator: ", ")))" }
        let rated = session.allTracks.filter { signals.opinion($0)?.stars != nil }, loved = rated.filter { signals.opinion($0)?.isFavorite == true }
        let stars = rated.isEmpty ? [] : ["The artist rated \(rated.count) tracks, \(loved.count) of them with 4 or 5 stars. Build sets around those, read the comments, and leave tracks with 1 or 2 stars out unless asked."]
        let here = Dictionary((catalogue + session.allTracks).map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        let heard = signals.mixes.all.compactMap { mix in here[mix.from].flatMap { a in here[mix.to].map { "\(names.id(of: a)) → \(names.id(of: $0)) \(verdict(mix.opinion))" } } }
        let mixes = heard.isEmpty ? [] : ["Mixes the artist heard and judged, in that order only. Use the ones that work, never put the others side by side: " + heard.prefix(80).joined(separator: "; ")]
        let taste = stars + mixes + (turned.isEmpty ? [] : ["Turned down by the artist, avoid what they share: " + turned.joined(separator: "; ")])
        // A song on a disk or in rekordbox is still the artist's: never say that it is not there.
        let away = (input["text"] as? String).map { session.disks.find($0, limit: 20) } ?? []
        let outside = away.isEmpty ? [] : ["Not in the library yet, so without tags or tempo. add_to_library brings them, only if the person wants:"]
            + away.map { "\(names.id(of: $0.url)) | \($0.title) | \($0.artist ?? "unknown artist") | \(session.disks.label($0))" + (session.disks.isHere($0) ? "" : ", cannot be played now") }
        return Outcome(text: ([head] + taste + found.prefix(limit).map(line) + outside).joined(separator: "\n"),
                       note: "Searched \(words.isEmpty ? "all your music" : words.joined(separator: ", ")) · \(found.count) found", icon: "magnifyingglass")
    }

    private func replacements(_ input: [String: Any]) throws -> Outcome {
        let url = try inSet(input["track"]), set = try current(), order = set.order
        func entry(_ url: URL?) -> DJMatch.Track? {
            guard let url, let info = session.queue.results[url] else { return nil }
            return .init(url: url, metadata: info, groove: session.grooves.results[url],
                         energy: session.signals.energy(url, info)?.tenths, style: session.signals.style(url, info), pair: session.signals.pair(url, info), stars: session.signals.opinion(url)?.stars)
        }
        guard let now = entry(url), let index = order.firstIndex(of: url) else { throw Refusal(text: "This track is still being read.") }
        let place = DJMatch.Place(current: now, previous: index > 0 ? entry(order[index - 1]) : nil,
                                  next: index + 1 < order.count ? entry(order[index + 1]) : nil, mixes: session.signals.mixes)
        let playing = Set(order), lengths = durations, bars = session.signals.bars
        let ranked = DJMatch.rank(catalogue.filter { !playing.contains($0) }.compactMap { entry($0) }, for: place) { candidate in
            guard candidate.metadata.duration != nil else { return nil }
            var changed = set
            changed.replace(url, with: candidate.url)
            let schedule = DJSetSchedule(changed, durations: lengths, bars: bars)
            return max(abs(schedule.anchorDrift), abs(schedule.endDrift))
        }
        let rows = ranked.prefix(min(30, max(1, number(input["limit"]) ?? 10))).map { match in
            "\(Int((match.score * 100).rounded()))% " + line(match.url) + " | "
                + DJMatch.Signal.allCases.compactMap { match.readings[$0]?.text }.filter { !$0.isEmpty }.joined(separator: ", ")
        }
        return Outcome(text: rows.isEmpty ? "Nothing else at hand." : rows.joined(separator: "\n"),
                       note: String(localized: "Compared \(ranked.count) tracks against \(title(url))"), icon: "slider.horizontal.3")
    }

    private func build(_ input: [String: Any]) async throws -> Outcome {
        guard let list = input["moments"] as? [[String: Any]], !list.isEmpty else { throw Refusal(text: "Give at least one moment.") }
        let anchor = (input["anchor"] as? [String: Any]).flatMap { anchor -> DJSetAgent.Plan.Anchor? in
            guard let track = anchor["track"] as? String, let minute = number(anchor["at_minute"]) else { return nil }
            return .init(track: track, atMinute: minute, impactSeconds: (anchor["impact_seconds"] as? NSNumber)?.doubleValue)
        }
        let plan = DJSetAgent.Plan(name: input["name"] as? String ?? "", minutes: number(input["minutes"]) ?? 120, startsAt: number(input["starts_at"]),
                                   moments: list.map { .init(name: $0["name"] as? String ?? "", minutes: number($0["minutes"]) ?? 20,
                                                             energy: number($0["energy"]) ?? 3, tracks: $0["tracks"] as? [String] ?? []) },
                                   anchor: anchor, spares: input["spares"] as? [String] ?? [])
        let set = try current()
        let wanted = Set(plan.moments.flatMap(\.tracks) + plan.spares)
        let known = Dictionary(uniqueKeysWithValues: wanted.compactMap { id in names.track(id).map { (id, $0) } })
        guard var next = DJSetAgent.apply(plan, to: set, tracks: known) else { throw Refusal(text: "None of these track ids exist.") }
        if let anchor = next.anchor, plan.anchor?.impactSeconds == nil, next.impact == 0 || anchor != set.anchor {
            next.offset = DJLiveSet.offsetText(await names.impact(anchor, session: session))
        }
        let spares = plan.spares.compactMap { known[$0] }
        let tuned = await DJSetAgent.tighten(next, from: set, spares: spares, durations: durations, metadata: session.queue.results, bars: session.signals.bars)
        let unnamed = set.name.range(of: "^New set( \\d+)?$", options: .regularExpression) != nil
        let title = plan.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let missing = wanted.filter { known[$0] == nil }
        let change = DJSetAgent.change(from: next.order, to: tuned.order)
        var outcome = try edit(String(localized: "Built \(tuned.order.count) tracks in \(tuned.moments?.count ?? 0) moments"), "sparkles") {
            $0 = tuned
            if unnamed, !title.isEmpty { $0.name = String(title.prefix(60)) }
        }
        var extra = ""
        let disliked = tuned.order.filter { session.signals.avoids($0) || (session.signals.opinion($0)?.stars ?? 3) <= 2 }
        if !disliked.isEmpty { extra += " The artist rated these low or does not want them in sets, so swap them unless they asked for them: \(disliked.map(names.id(of:)).joined(separator: ", "))." }
        if !missing.isEmpty { extra += " These ids do not exist and were left out: \(missing.sorted().joined(separator: ", "))." }
        if !change.isEmpty {
            extra += " To land on time the app also added \(change.added.map(names.id(of:)).joined(separator: ", ")) and took out \(change.removed.map(names.id(of:)).joined(separator: ", "))."
        }
        outcome = Outcome(text: outcome.text + extra, note: outcome.note, icon: outcome.icon)
        return outcome
    }

    private func editMoment(_ input: [String: Any]) throws -> Outcome {
        let moment = try moment(input["moment"])
        let name = (input["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let minutes = number(input["minutes"]).map { min(480, max(1, $0)) }, energy = number(input["energy"]).map { min(5, max(1, $0)) }
        switch input["action"] as? String {
        case "remove": return try edit(String(localized: "Removed the moment \(moment.name)"), "minus") { $0.removeMoment(moment.id) }
        case "add_after":
            return try edit("Added the moment \(name ?? "New moment")", "plus") { set in
                guard let index = set.moments?.firstIndex(where: { $0.id == moment.id }) else { return }
                set.moments?.insert(.init(name: name ?? "New moment", minutes: minutes ?? 15, energy: energy ?? moment.energy), at: index + 1)
            }
        default:
            return try edit(String(localized: "Changed the moment \(name ?? moment.name)"), "pencil") { set in
                guard let index = set.moments?.firstIndex(where: { $0.id == moment.id }) else { return }
                if let name, !name.isEmpty { set.moments?[index].name = name }
                if let minutes { set.moments?[index].minutes = minutes }
                if let energy { set.moments?[index].energy = energy }
            }
        }
    }
}
