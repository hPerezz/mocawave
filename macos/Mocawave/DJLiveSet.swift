import Combine
import Foundation

/// One stretch of the night (warm-up, midnight, peak…) and the tracks that carry it.
nonisolated struct DJSetMoment: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    /// How long the artist wants this moment to last. A guide, never a limit.
    var minutes: Int
    /// 1 (calm) to 5 (peak): the shape of the night, used when suggesting an order.
    var energy: Int
    var tracks: [URL] = []

    /// A starting arc around the anchor, e.g. a countdown at minute 60 of 120.
    static func template(minutes: Int, anchorAt: Int?) -> [DJSetMoment] {
        if let at = anchorAt, at >= 10, minutes - at >= 20 {
            let after = minutes - at - 5
            let peak = after * 3 / 5
            return [.init(name: "Warm-up", minutes: at / 2, energy: 2),
                    .init(name: "Build", minutes: max(1, at - at / 2 - 5), energy: 3),
                    .init(name: "Countdown", minutes: 10, energy: 5),
                    .init(name: "Peak", minutes: peak, energy: 4),
                    .init(name: "Closing", minutes: after - peak, energy: 3)]
        }
        let opening = minutes / 4, build = minutes / 4, peak = minutes * 7 / 20
        return [.init(name: "Warm-up", minutes: opening, energy: 2),
                .init(name: "Build", minutes: build, energy: 3),
                .init(name: "Peak", minutes: peak, energy: 5),
                .init(name: "Closing", minutes: minutes - opening - build - peak, energy: 3)]
    }
}

/// A local set draft. `moments` is the set the artist edits; `orders` keeps drafts readable by
/// builds that only knew the three generated orders.
nonisolated struct DJLiveSet: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var name: String
    var sources: [URL]
    var orders: [[URL]]
    var selected: Int
    var minutes: Int
    var anchor: URL?
    var offset: String
    var at: Int
    var moments: [DJSetMoment]? = nil
    /// Candidates kept at hand but not played.
    var bench: [URL]? = nil
    /// Minutes after midnight when the set starts, to show clock times.
    var startsAt: Int? = nil
    var exported: Bool? = nil
    /// Out of the way: still there, no longer among the sets in use.
    var archived: Bool? = nil

    /// The running order: every track of every moment.
    var order: [URL] { moments?.flatMap(\.tracks) ?? (orders.indices.contains(selected) ? orders[selected] : []) }

    /// Seconds into the anchor track where its impact happens ("m:ss.s").
    var impact: Double {
        guard anchor != nil else { return 0 }
        let parts = offset.replacingOccurrences(of: ",", with: ".").split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let minutes = Int(parts[0]), minutes >= 0,
              let seconds = Double(parts[1]), seconds >= 0, seconds < 60 else { return 0 }
        return Double(minutes * 60) + seconds
    }

    static func offsetText(_ seconds: Double) -> String {
        let tenths = Int((max(0, seconds) * 10).rounded())
        return String(format: "%d:%02d.%d", tenths / 600, tenths / 10 % 60, tenths % 10)
    }

    /// A new set from the tracks on screen. More music than the set can hold waits on the bench.
    static func make(name: String, tracks: [URL], durations: [URL: Double], minutes: Int = 120) -> DJLiveSet {
        var seen = Set<URL>()
        let unique = tracks.map(\.standardizedFileURL).filter { seen.insert($0).inserted }
        var set = DJLiveSet(name: name, sources: [], orders: [[], [], []], selected: 0, minutes: minutes,
                            anchor: nil, offset: "0:00", at: minutes / 2,
                            moments: DJSetMoment.template(minutes: minutes, anchorAt: nil), bench: [])
        let total = unique.reduce(0) { $0 + (durations[$1] ?? DJSetSchedule.assumedDuration) }
        if total > Double(minutes * 60) * 1.35 {
            set.bench = unique
        } else {
            set.distribute(unique, durations: durations)
        }
        return set
    }

    /// A set that keeps the order and the length of a playlist, under its name or the next free one.
    static func following(_ playlist: String, tracks: [URL], durations: [URL: Double], taken: Set<String> = []) -> DJLiveSet {
        let plain = playlist.trimmingCharacters(in: .whitespacesAndNewlines)
        let base = plain.isEmpty ? "New set" : plain
        let name = ([base] + (2...99).map { "\(base) \($0)" }).first { !taken.contains($0) } ?? base
        // Neighbours share about 25 seconds.
        let played = tracks.reduce(0) { $0 + (durations[$1.standardizedFileURL] ?? DJSetSchedule.assumedDuration) } - Double(max(0, tracks.count - 1)) * 25
        return make(name: name, tracks: tracks, durations: durations, minutes: min(480, max(15, Int((played / 60).rounded(.up)))))
    }

    /// Opens a draft saved as three plain orders: the chosen order becomes moments, in the same
    /// sequence, and tracks used only by the other orders wait on the bench.
    mutating func adoptMoments(durations: [URL: Double]) {
        guard moments == nil else { return }
        let running = order
        let playing = Set(running)
        var seen = Set<URL>()
        bench = orders.flatMap { $0 }.filter { !playing.contains($0) && seen.insert($0).inserted }
        let anchored = anchor.map(running.contains) ?? false
        moments = DJSetMoment.template(minutes: minutes, anchorAt: anchored ? at : nil)
        distribute(running, durations: durations)
    }

    /// Fills the moments in sequence without changing the order. The anchor opens its own moment.
    private mutating func distribute(_ tracks: [URL], durations: [URL: Double]) {
        guard var filled = moments, !filled.isEmpty else { return }
        func fill(_ tracks: ArraySlice<URL>, _ range: Range<Int>) {
            guard !range.isEmpty else { return }
            let total = tracks.reduce(0) { $0 + (durations[$1] ?? DJSetSchedule.assumedDuration) }
            let planned = range.reduce(0) { $0 + filled[$1].minutes }
            var limit = 0.0
            var elapsed = 0.0
            var index = range.lowerBound
            limit = total * Double(filled[index].minutes) / Double(max(1, planned))
            for track in tracks {
                let length = durations[track] ?? DJSetSchedule.assumedDuration
                while index < range.upperBound - 1, elapsed + length / 2 > limit {
                    index += 1
                    limit += total * Double(filled[index].minutes) / Double(max(1, planned))
                }
                filled[index].tracks.append(track)
                elapsed += length
            }
        }
        if let anchor, let position = tracks.firstIndex(of: anchor), filled.count == 5 {
            fill(tracks[..<position], 0..<2)
            filled[2].tracks = [anchor]
            fill(tracks[(position + 1)...], 3..<5)
        } else {
            fill(tracks[...], filled.indices)
        }
        moments = filled
    }

    // MARK: Editing

    /// Puts `track` in a moment before `target` (nil: at the end). Works from another moment or the bench.
    mutating func place(_ track: URL, moment id: UUID, before target: URL?) {
        guard track != target, moments?.contains(where: { $0.id == id }) == true else { return }
        detach(track)
        guard let index = moments?.firstIndex(where: { $0.id == id }) else { return }
        let position = target.flatMap { moments?[index].tracks.firstIndex(of: $0) } ?? moments?[index].tracks.count ?? 0
        moments?[index].tracks.insert(track, at: position)
    }

    /// Puts another track in this one's place; the one that leaves waits on the bench.
    mutating func replace(_ old: URL, with new: URL) {
        guard old != new, let moment = moments?.first(where: { $0.tracks.contains(old) }) else { return }
        let anchored = anchor == old
        add([new], moment: nil)
        place(new, moment: moment.id, before: old)
        moveToBench(old)
        if anchored { anchor = new; offset = "0:00.0" }
    }

    mutating func moveToBench(_ track: URL) {
        detach(track)
        bench = [track] + (bench ?? [])
    }

    /// Adds tracks the set does not hold yet, to a moment or (nil) the bench.
    mutating func add(_ tracks: [URL], moment id: UUID?) {
        var held = Set(order + (bench ?? []))
        let fresh = tracks.map(\.standardizedFileURL).filter { held.insert($0).inserted }
        if let index = moments?.firstIndex(where: { $0.id == id }) {
            moments?[index].tracks += fresh
        } else {
            bench = (bench ?? []) + fresh
        }
    }

    /// Takes a track out of the set and the bench. The file itself is never touched.
    mutating func forget(_ track: URL) {
        detach(track)
        if anchor == track { anchor = nil }
    }

    /// One step earlier or later, crossing into the neighbouring moment at the edges.
    mutating func nudge(_ track: URL, by step: Int) {
        guard var list = moments, step == 1 || step == -1,
              let index = list.firstIndex(where: { $0.tracks.contains(track) }),
              let position = list[index].tracks.firstIndex(of: track) else { return }
        if list[index].tracks.indices.contains(position + step) {
            list[index].tracks.swapAt(position, position + step)
        } else {
            guard list.indices.contains(index + step) else { return }
            list[index].tracks.remove(at: position)
            list[index + step].tracks.insert(track, at: step > 0 ? 0 : list[index + step].tracks.count)
        }
        moments = list
    }

    /// Removing a moment hands its tracks to its neighbour, so nothing leaves the set by surprise.
    mutating func removeMoment(_ id: UUID) {
        guard var list = moments, list.count > 1, let index = list.firstIndex(where: { $0.id == id }) else { return }
        let removed = list.remove(at: index)
        if index > 0 { list[index - 1].tracks += removed.tracks }
        else { list[0].tracks = removed.tracks + list[0].tracks }
        moments = list
    }

    private mutating func detach(_ track: URL) {
        for index in (moments ?? []).indices { moments?[index].tracks.removeAll { $0 == track } }
        bench?.removeAll { $0 == track }
    }
}

@MainActor
final class DJLiveSetStore: ObservableObject {
    nonisolated deinit {}

    enum SaveError: LocalizedError {
        case invalidDraft

        var errorDescription: String? {
            "The set draft has an invalid name, duration, track selection, or order."
        }
    }

    @Published private(set) var sets: [DJLiveSet]
    var current: [DJLiveSet] { sets.filter { $0.archived != true } }
    var archived: [DJLiveSet] { sets.filter { $0.archived == true } }

    private let defaults: UserDefaults
    nonisolated static let storageKey = "DJLiveSetStore.drafts.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sets = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([DJLiveSet].self, from: $0) } ?? []
        #if MOCA_LIVE_DEV
        if defaults === UserDefaults.standard {
            let file = DevPreview.folder.appendingPathComponent("dev-live-set.json")
            if let bytes = try? Data(contentsOf: file),
               let draft = try? JSONDecoder().decode(DJLiveSet.self, from: bytes),
               !sets.contains(where: { $0.id == draft.id }) {
                try? save(draft)
            }
        }
        #endif
    }

    func save(_ set: DJLiveSet) throws {
        var set = set
        if let moments = set.moments {
            // Orders stay in step so an older build opens the same running order.
            let order = set.order
            let held = order + (set.bench ?? [])
            guard !set.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (15...480).contains(set.minutes), (1...set.minutes).contains(set.at),
                  !moments.isEmpty, set.orders.count == 3, set.orders.indices.contains(set.selected),
                  Set(held.map(\.standardizedFileURL)).count == held.count, held.allSatisfy(Self.isLocalFile),
                  set.anchor.map(Self.isLocalFile) ?? true else { throw SaveError.invalidDraft }
            if set.orders.allSatisfy(\.isEmpty) { set.orders = [order, order, order] }
            else { set.orders[set.selected] = order }
            try store(set)
            return
        }
        let sources = Set(set.sources.map(\.standardizedFileURL))
        guard !set.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (15...480).contains(set.minutes), (1...set.minutes).contains(set.at),
              !sources.isEmpty, sources.count == set.sources.count,
              set.sources.allSatisfy(Self.isLocalFile),
              set.orders.count == 3, set.orders.indices.contains(set.selected),
              set.orders.allSatisfy({ order in
                  let paths = Set(order.map(\.standardizedFileURL))
                  return !order.isEmpty && paths.count == order.count && order.allSatisfy(Self.isLocalFile)
              }),
              set.anchor.map(Self.isLocalFile) ?? true else {
            throw SaveError.invalidDraft
        }
        try store(set)
    }

    // MARK: Editing

    private var history: [UUID: [DJLiveSet]] = [:]

    func canUndo(_ id: UUID) -> Bool { history[id]?.isEmpty == false }

    /// Applies and saves one edit. An edit that would leave the set invalid changes nothing.
    @discardableResult
    func edit(_ id: UUID, _ change: (inout DJLiveSet) -> Void) -> Bool {
        guard let current = sets.first(where: { $0.id == id }) else { return false }
        var next = current
        change(&next)
        guard next != current else { return false }
        history[id, default: []].append(current)
        do {
            try save(next)
        } catch {
            history[id]?.removeLast()
            return false
        }
        if history[id]!.count > 60 { history[id]?.removeFirst() }
        return true
    }

    func undo(_ id: UUID) {
        guard var previous = history[id]?.popLast() else { return }
        previous.archived = sets.first { $0.id == id }?.archived
        try? save(previous)
    }

    /// Remembered so later exports keep this set in the shared rekordbox file. Not an edit to undo.
    func markExported(_ id: UUID) {
        guard var set = sets.first(where: { $0.id == id }) else { return }
        set.exported = true
        try? save(set)
    }

    /// Where the set is kept. Not an edit to undo.
    func archive(_ id: UUID, _ archived: Bool) {
        guard var set = sets.first(where: { $0.id == id }), (set.archived == true) != archived else { return }
        set.archived = archived ? true : nil
        try? store(set)
    }

    @discardableResult
    func duplicate(_ id: UUID) -> UUID? {
        guard var copy = sets.first(where: { $0.id == id }) else { return nil }
        copy.id = UUID()
        copy.name += " copy"
        copy.exported = nil
        copy.archived = nil
        guard (try? save(copy)) != nil else { return nil }
        return copy.id
    }

    func delete(_ id: UUID) {
        let updated = sets.filter { $0.id != id }
        guard updated.count != sets.count, let data = try? JSONEncoder().encode(updated) else { return }
        defaults.set(data, forKey: Self.storageKey)
        history[id] = nil
        sets = updated
    }

    private func store(_ set: DJLiveSet) throws {
        var updated = sets
        if let index = updated.firstIndex(where: { $0.id == set.id }) {
            updated[index] = set
        } else {
            updated.append(set)
        }
        let data = try JSONEncoder().encode(updated)
        defaults.set(data, forKey: Self.storageKey)
        sets = updated
    }

    private nonisolated static func isLocalFile(_ url: URL) -> Bool {
        url.isFileURL && url.baseURL == nil && url.path.hasPrefix("/")
            && (url.host == nil || url.host == "" || url.host?.lowercased() == "localhost")
    }
}

/// Insert relative to the visible destination, preserving all other tracks.
nonisolated enum DJSetReorder {
    enum Edge: Equatable { case before, after }

    static func moving(_ source: URL, to destination: URL, edge: Edge,
                       in order: [URL], displayed: [URL]) -> [URL]? {
        guard source != destination, displayed.contains(source), displayed.contains(destination),
              let index = order.firstIndex(of: source) else { return nil }
        var result = order
        result.remove(at: index)
        guard let target = result.firstIndex(of: destination) else { return nil }
        result.insert(source, at: target + (edge == .after ? 1 : 0))
        return result == order ? nil : result
    }
}

/// Duration readiness for a particular selection, independent of other queue work.
nonisolated struct DJSetScanProgress: Equatable {
    let ready: Set<URL>
    let queued: Set<URL>
    let missing: Set<URL>

    init(urls: [URL], durations: [URL: Double], pending: Set<URL>) {
        let selection = Set(urls)
        ready = Set(selection.filter { url in
            guard let duration = durations[url] else { return false }
            return duration.isFinite && duration > 0
        })
        queued = selection.subtracting(ready).intersection(pending)
        missing = selection.subtracting(ready).subtracting(queued)
    }

    var total: Int { ready.count + queued.count + missing.count }
    var complete: Bool { total > 0 && ready.count == total }
}
