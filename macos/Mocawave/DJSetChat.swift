import Combine
import CryptoKit
import Foundation

/// The music a set can be made from.
@MainActor
enum DJSetCatalogue {
    /// Tracks beside the given ones: that is usually where the rest of the pack is.
    static func nearby(_ tracks: [URL]) async -> [URL] {
        guard let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath() else { return [] }
        let folders = Set(tracks.map { $0.deletingLastPathComponent() }).filter { $0.path.hasPrefix(music.path + "/") }
        return await Task.detached(priority: .userInitiated) {
            folders.sorted { $0.path < $1.path }.flatMap { (try? DJBrowserView.audioFiles(in: $0)) ?? [] }.prefix(600).map(\.standardizedFileURL)
        }.value
    }

    /// The library, every set and the folders around them, one copy of each song. `first` wins over copies.
    static func gather(_ session: DJBrowserSession, sets: [DJLiveSet], first: [URL]) async -> [URL] {
        let known = first + session.allTracks + sets.flatMap { $0.order + ($0.bench ?? []) }
        let found = await nearby(known)
        var songs = Set<String>()
        // What the artist already put in this set stays; anything else they turned down is not offered again.
        let chosen = Set(first)
        return (known + found).filter { (chosen.contains($0) || !session.signals.avoids($0)) && songs.insert($0.deletingPathExtension().lastPathComponent.lowercased()).inserted }
    }
}

/// The conversation with Moca about each set, kept between launches, and the work it is doing.
@MainActor
final class DJSetChat: ObservableObject {
    struct Item: Codable, Identifiable, Equatable {
        enum Kind: String, Codable { case artist, copinho, action, choices, change, problem }
        var id = UUID()
        let kind: Kind
        var text: String
        var icon: String? = nil
        var options: [String]? = nil
        var several: Bool? = nil
        /// Choices are pressed once.
        var answered: Bool? = nil
    }

    struct Work: Equatable { let since: Date; var step: String }
    struct Change { let before: DJLiveSet, after: DJLiveSet, tracks: DJSetAgent.Change }

    @Published private(set) var items: [UUID: [Item]] = [:]
    @Published private(set) var working: [UUID: Work] = [:]
    /// What each answer did to its set, so it can be taken back whole. Only for this launch.
    @Published private(set) var changes: [UUID: Change] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var ids: [URL: String] = [:]
    private var urls: [String: URL] = [:]
    private let file: URL

    // Avoid the back-deployed isolated deinit trampoline on older macOS runtimes.
    nonisolated deinit {}

    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Mocawave-1.6/DJSetChats.json")
        items = (try? JSONDecoder().decode([UUID: [Item]].self, from: Data(contentsOf: self.file))) ?? [:]
    }

    private func save() {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(items.mapValues { Array($0.suffix(200)) }).write(to: file, options: .atomic)
    }

    // MARK: Short names for tracks

    /// The same in every launch, because a chat outside the app may come back to a track days later.
    func id(of url: URL) -> String {
        if let id = ids[url] { return id }
        let id = (7...64).lazy.map { "t" + Self.short(url, $0) }.first { self.urls[$0] == nil }!
        ids[url] = id
        urls[id] = url
        return id
    }

    func track(_ id: String) -> URL? { urls[id] }

    static func short(_ url: URL, _ length: Int = 7) -> String {
        String(SHA256.hash(data: Data(url.standardizedFileURL.path.utf8)).map { String(format: "%02x", $0) }.joined().prefix(length))
    }

    // MARK: Talking

    func clear(_ id: UUID) {
        cancel(id)
        items[id] = nil
        save()
    }

    func cancel(_ id: UUID) {
        guard working[id] != nil else { return }
        tasks[id]?.cancel()
        tasks[id] = nil
        working[id] = nil
        items[id, default: []].append(Item(kind: .action, text: "Stopped", icon: "stop.fill"))
        save()
    }

    /// Takes back a message that got no answer, to send it again. Work already done stays.
    func rewind(_ id: UUID) -> String? {
        guard working[id] == nil, var list = items[id], let last = list.lastIndex(where: { $0.kind == .artist }) else { return nil }
        let text = list[last].text
        if list[last...].contains(where: { $0.kind == .change }) {
            list.removeAll { $0.kind == .problem }
            items[id] = list
            return "Please go on from where you stopped: " + text
        }
        items[id] = Array(list[..<last])
        return text
    }

    func undo(_ item: UUID, in library: DJLiveSetStore) {
        guard let change = changes[item] else { return }
        library.edit(change.before.id) { $0 = change.before }
        changes[item] = nil
        if let set = items.first(where: { $0.value.contains { $0.id == item } })?.key, let index = items[set]?.firstIndex(where: { $0.id == item }) {
            items[set]?[index].text = "Undone"
            save()
        }
    }

    /// Four short things to ask for, ready at once: what the measurements say is wrong comes first, and what was just asked is left out.
    func ideas(_ set: DJLiveSet, session: DJBrowserSession) -> [String] {
        var list: [String]
        if set.order.isEmpty {
            list = [String(localized: "New Year’s Eve, 2 hours"), String(localized: "Sunset, 90 minutes"),
                    String(localized: "Warm-up, 1 hour"), String(localized: "Peak time, 1 hour")]
        } else {
            let results = session.queue.results
            let schedule = DJSetSchedule(set, durations: results.compactMapValues(\.duration), bars: session.signals.bars)
            list = [String(localized: "Stronger ending"), String(localized: "Calmer opening"), String(localized: "Add a surprise"), String(localized: "More groove"),
                    String(localized: "More vocals"), String(localized: "Darker mood"), String(localized: "Less repetition")]
            if DJSetAgent.complaint(schedule) != nil { list.insert(String(localized: "Fix the timing"), at: 0) }
            if zip(set.order, set.order.dropFirst()).contains(where: { a, b in
                let mix = DJSetTransition(results[a], results[b])
                return mix.fit == .jump || mix.keySteps.map { $0 > 2 } == true
            }) {
                list.insert(String(localized: "Smooth the mixes"), at: 0)
            }
        }
        let asked = Set((items[set.id] ?? []).filter { $0.kind == .artist }.suffix(3).map(\.text))
        return Array(list.filter { !asked.contains($0) }.prefix(4))
    }

    func send(_ message: String, to id: UUID, session: DJBrowserSession, library: DJLiveSetStore, play: @escaping (URL, Double?) -> Void) {
        let message = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, working[id] == nil, let before = library.sets.first(where: { $0.id == id }) else { return }
        let history = (items[id] ?? []).suffix(40).compactMap { item -> [String: String]? in
            switch item.kind {
            case .artist: return ["artist": item.text]
            case .copinho: return ["moca": item.text]
            case .action, .change: return ["moca did": item.text]
            case .choices: return ["moca asked": item.text]
            case .problem: return nil
            }
        }
        for index in (items[id] ?? []).indices where items[id]?[index].kind == .choices { items[id]?[index].answered = true }
        items[id, default: []].append(Item(kind: .artist, text: message))
        working[id] = Work(since: Date(), step: String(localized: "Thinking"))
        let tools = DJSetTools(id: id, session: session, library: library, chat: self, play: play)
        let context = "The set " + (before.order.isEmpty ? "\"\(before.name)\" is new and empty." : "\"\(before.name)\" has \(before.order.count) tracks and lasts \(before.minutes) minutes.")
        tasks[id] = Task {
            var writing: UUID?
            do {
                try await DJSetAgent.chat(message, conversation: history, context: context) { event in
                    try Task.checkCancellation()
                    switch event {
                    case .block: writing = nil
                    case .text(let text):
                        if let index = self.items[id]?.firstIndex(where: { $0.id == writing }) { self.items[id]?[index].text += text }
                        else {
                            let item = Item(kind: .copinho, text: text)
                            writing = item.id
                            self.items[id, default: []].append(item)
                        }
                    case .tool(let call, let name, let input):
                        writing = nil
                        self.working[id]?.step = DJSetTools.doing(name)
                        do {
                            let outcome = try await tools.run(name, input)
                            try Task.checkCancellation()
                            if let note = outcome.note, self.items[id]?.last?.text != note {
                                self.items[id, default: []].append(Item(kind: .action, text: note, icon: outcome.icon))
                            }
                            if let choices = outcome.choices {
                                self.items[id, default: []].append(Item(kind: .choices, text: choices.question, options: choices.options, several: choices.several))
                            }
                            try await DJSetAgent.finish(call, text: outcome.text, failed: false)
                        } catch let refusal as DJSetTools.Refusal {
                            try await DJSetAgent.finish(call, text: refusal.text, failed: true)
                        }
                        self.working[id]?.step = String(localized: "Thinking")
                    }
                }
            } catch {
                if Task.isCancelled || error is CancellationError { self.note(before, id: id, library: library); return }
                let problem = error as? DJSetAgent.Problem ?? .init(code: "failed", message: String(localized: "Something went wrong. Try again."))
                items[id, default: []].append(Item(kind: .problem, text: problem.message))
            }
            note(before, id: id, library: library)
            working[id] = nil
            tasks[id] = nil
            save()
        }
    }

    /// One line for everything an answer changed, with Undo.
    private func note(_ before: DJLiveSet, id: UUID, library: DJLiveSetStore) {
        guard let after = library.sets.first(where: { $0.id == id }), after != before else { return }
        let tracks = DJSetAgent.change(from: before.order, to: after.order)
        let parts = [tracks.added.isEmpty ? nil : String(localized: "\(tracks.added.count) in"), tracks.removed.isEmpty ? nil : String(localized: "\(tracks.removed.count) out"),
                     tracks.moved.isEmpty ? nil : String(localized: "\(tracks.moved.count) moved")].compactMap { $0 }
        let item = Item(kind: .change, text: parts.isEmpty ? String(localized: "Set updated") : parts.joined(separator: ", "))
        items[id, default: []].append(item)
        changes[item.id] = Change(before: before, after: after, tracks: tracks)
        save()
    }

    /// Seconds into the track where it hits: its measured drop, or a little before the middle.
    func impact(_ track: URL, session: DJBrowserSession) async -> Double {
        let shape: DJTrackShape
        if let known = session.signals.shapes[track] { shape = known }
        else { shape = await session.signals.shape(track, bpm: session.queue.results[track]?.bpm) }
        return shape.mainDrop ?? 0.45 * (session.queue.results[track]?.duration ?? DJSetSchedule.assumedDuration)
    }
}
