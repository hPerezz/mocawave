import Combine
import Foundation

/// A local set draft, including each independently edited alternative order.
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
}

@MainActor
final class DJLiveSetStore: ObservableObject {
    enum SaveError: LocalizedError {
        case invalidDraft

        var errorDescription: String? {
            "The set draft has an invalid name, duration, track selection, or order."
        }
    }

    @Published private(set) var sets: [DJLiveSet]

    private let defaults: UserDefaults
    private static let storageKey = "DJLiveSetStore.drafts.v1"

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
