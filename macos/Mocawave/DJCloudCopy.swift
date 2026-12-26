import Combine
import CryptoKit
import Foundation

/// A copy of the library in the cloud, only when the artist asked for one. This Mac keeps the originals and works
/// without it. macOS keeps other programs out of the app's folder, so the app hands its files to Moca, and Moca sends
/// what changed (api/src/cloud.py).
@MainActor
final class DJCloudCopy: ObservableObject {
    nonisolated deinit {}

    static let shared = DJCloudCopy()
    nonisolated static let key = DJSetAgent.cloudKey

    @Published private(set) var state: DJSetAgent.Cloud?
    @Published private(set) var handing = false
    @Published private(set) var problem: String?

    private var sent = "", next = Date.distantPast, asked = false

    var isOn: Bool { UserDefaults.standard.bool(forKey: Self.key) }
    var working: Bool { handing || state?.busy == true }

    /// Runs while the window is open: soon after something changed, and now and then for what was made outside the app.
    func watch() async {
        while !Task.isCancelled {
            if isOn, !working { await copy() }
            try? await Task.sleep(nanoseconds: 60_000_000_000)
        }
    }

    /// Something was just made outside the app's own folder: the next look, within a minute, does not wait.
    func soon() { asked = true }

    func copy(now: Bool = false) async {
        guard !handing else { return }
        handing = true
        defer { handing = false }
        let library = await Task.detached(priority: .utility) { Self.library() }.value
        guard now || asked || library.mark != sent || Date() > next else { return }
        let wasAsked = asked
        asked = false
        defer { if problem != nil || state?.problem != nil { asked = asked || wasAsked } }
        do {
            guard let found = await DJSetAgent.state()?.cloud else { return }
            state = found
            guard found.ready, found.email != nil else { return }
            for name in try await DJSetAgent.cloudLook(root: library.root.path, files: library.files) {
                try await DJSetAgent.cloudHand(name, from: name == Self.setsFile ? .bytes(library.sets) : .file(library.root.appendingPathComponent(name)))
            }
            state = try await DJSetAgent.cloudSend()
            while state?.busy == true {
                try await Task.sleep(nanoseconds: 700_000_000)
                state = await DJSetAgent.look()?.cloud
            }
            problem = nil
            if state != nil, state?.problem == nil { sent = library.mark; next = Date().addingTimeInterval(30 * 60) }
        } catch is CancellationError {
        } catch { problem = (error as? DJSetAgent.Problem)?.message }
    }

    /// Only looks, for the page in Settings.
    func look() async { if !working { state = await DJSetAgent.look()?.cloud } }

    func enter(email: String, password: String) async {
        do {
            state = try await DJSetAgent.cloudEnter(email: email, password: password)
            problem = nil
        } catch { problem = (error as? DJSetAgent.Problem)?.message ?? String(localized: "Moca could not answer. Try again.") }
    }

    func leave() async {
        problem = nil
        if let now = try? await DJSetAgent.cloudLeave() { state = now }
        sent = ""
    }

    // MARK: What the app keeps

    nonisolated struct Library: Sendable {
        let root: URL, files: [String: [Double]], sets: Data
        /// Changes when any of them does.
        let mark: String
    }

    nonisolated static let setsFile = "sets.json"
    /// Chats, the rekordbox library and settings are not here on purpose.
    nonisolated private static let kept = ["mocawave/audio_cache.json", "mocawave/cues.json"]
        + ["DJFiles", "DJLoudness", "DJSignals", "DJSound", "DJHeard", "DJParts", "DJTags"].map { "Mocawave-1.6/\($0).json" }
    nonisolated private static let folders = ["DJAnalysis", "DJGroove", "DJWaveforms"].map { "Mocawave-1.6/\($0)" }

    nonisolated static func library(support: URL? = nil, sets: Data? = nil) -> Library {
        let disk = FileManager.default
        let support = support ?? disk.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let sets = sets ?? UserDefaults.standard.data(forKey: DJLiveSetStore.storageKey) ?? Data("[]".utf8)
        func inside(_ folder: String) -> [String] {
            ((try? disk.contentsOfDirectory(atPath: support.appendingPathComponent(folder).path)) ?? []).filter { !$0.hasPrefix(".") }.map { "\(folder)/\($0)" }
        }
        // Stems count once their manifest is there: before that they are still being made.
        let stems = inside("mocawave/stems").filter { disk.fileExists(atPath: support.appendingPathComponent("\($0)/manifest.json").path) }
        var files: [String: [Double]] = [:]
        for name in kept + folders.flatMap(inside) + stems.flatMap(inside) {
            guard let about = try? disk.attributesOfItem(atPath: support.appendingPathComponent(name).path), about[.type] as? FileAttributeType == .typeRegular,
                  let size = about[.size] as? NSNumber, let changed = about[.modificationDate] as? Date else { continue }
            files["\(support.lastPathComponent)/\(name)"] = [size.doubleValue, changed.timeIntervalSince1970]
        }
        let number = SHA256.hash(data: sets).prefix(6).reduce(0.0) { $0 * 256 + Double($1) }
        files[setsFile] = [Double(sets.count), number]
        let mark = SHA256.hash(data: Data(files.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "\n").utf8))
        return Library(root: support.deletingLastPathComponent(), files: files, sets: sets, mark: mark.map { String(format: "%02x", $0) }.joined())
    }
}
