import Combine
import CryptoKit
import Foundation
import Darwin

@MainActor
final class DJWaveformQueue: ObservableObject {
    nonisolated deinit {}

    @Published private(set) var results: [URL: DJWaveformBars] = [:]

    /// Changes with what the numbers mean. The same number names them in the cloud (api/src/cloud_bundle.py).
    nonisolated static let version = 3
    /// Waves somebody already read from the same recording. nil when nobody answered.
    var fetch: (([URL]) async -> [URL: DJWaveformBars]?)?
    private static let together = 30
    private var asked: Set<URL> = []
    private var quiet = Date.distantPast
    /// Seen since the app opened, so a row that comes back has its wave at once.
    private var kept: [URL: DJWaveformBars] = [:]

    private let directory: URL
    private let reader: @Sendable (URL) -> DJWaveformBars?
    private var references: [URL: Int] = [:]
    private var waiting: [URL] = []
    private var current: URL?
    private var decoding: Task<DJWaveformBars?, Never>?

    init(cacheDirectory: URL? = nil,
         reader: @escaping @Sendable (URL) -> DJWaveformBars? = DJWaveformReader.bars) {
        directory = cacheDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                               in: .userDomainMask)[0]
            .appendingPathComponent("Mocawave-1.6/DJWaveforms", isDirectory: true)
        self.reader = reader
    }

    /// What is in memory for a file, without asking for it.
    func known(_ url: URL) -> DJWaveformBars? { results[url] ?? kept[url] }

    func request(_ incoming: URL) {
        guard incoming.isFileURL else { return }
        let url = incoming.standardizedFileURL
        references[url, default: 0] += 1
        guard references[url] == 1 else { return }
        if let bars = kept[url] { results[url] = bars }
        waiting.append(url)
        startNext()
    }

    func release(_ incoming: URL) {
        guard incoming.isFileURL else { return }
        let url = incoming.standardizedFileURL
        guard let count = references[url] else { return }
        if count > 1 {
            references[url] = count - 1
            return
        }
        references.removeValue(forKey: url)
        waiting.removeAll { $0 == url }
        if current == url { decoding?.cancel() }
        results.removeValue(forKey: url)
    }

    func refreshVisible(in urls: [URL]) {
        for incoming in urls {
            let url = incoming.standardizedFileURL
            guard references[url] != nil else { continue }
            if current == url { decoding?.cancel() }
            if !waiting.contains(url) { waiting.append(url) }
        }
        startNext()
    }

    private func startNext() {
        guard current == nil, !waiting.isEmpty else { return }
        let url = waiting.removeFirst()
        current = url
        let directory = directory, read = reader
        let task = Task.detached(priority: .utility) { [weak self] () -> DJWaveformBars? in
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let saved = Self.saved(url, directory)
            if let saved, saved.fresh { return saved.bars }
            // Saved before there were bands: worth showing while they are read.
            if let saved { await self?.show(saved.bars, url) }
            if let made = await self?.fetched(url) { return made }
            return Self.decoded(url, directory, read) ?? saved?.bars
        }
        decoding = task
        Task { [weak self] in
            let bars = await task.value
            guard let self else { return }
            if !task.isCancelled {
                self.kept[url] = bars
                if self.references[url] != nil, self.results[url] != bars { self.results[url] = bars }
            }
            self.current = nil
            self.decoding = nil
            self.startNext()
        }
    }

    private func show(_ bars: DJWaveformBars, _ url: URL) {
        if references[url] != nil, results[url] == nil { results[url] = bars }
    }

    // MARK: Already worked out

    /// Asks once for each file, with the ones next in line in the same question. What comes is kept on disk like any other.
    private func fetched(_ url: URL) async -> DJWaveformBars? {
        guard let fetch, !asked.contains(url), Date() >= quiet else { return nil }
        let some = [url] + waiting.filter { $0 != url && !asked.contains($0) && kept[$0] == nil }.prefix(Self.together - 1)
        let directory = directory
        let missing = await Task.detached(priority: .utility) {
            some.compactMap { file in Self.saved(file, directory)?.fresh == true ? nil : Self.stamp(file).map { (file, $0) } }
        }.value
        guard !missing.isEmpty else { return nil }
        asked.formUnion(missing.map(\.0))
        guard let found = await fetch(missing.map(\.0)) else {
            // Nobody answered: the files are here, so nothing waits for it again for a while.
            quiet = Date().addingTimeInterval(600)
            return nil
        }
        let good = await Task.detached(priority: .utility) {
            missing.compactMap { file, before -> (URL, DJWaveformBars)? in
                guard let bars = found[file], bars.hasBands, Self.valid(bars), Self.stamp(file) == before else { return nil }
                Self.save(bars, file, before, directory)
                return (file, bars)
            }
        }.value
        return good.first { $0.0 == url }?.1
    }

    private nonisolated struct FileStamp: Codable, Equatable, Sendable {
        let size: Int
        let modified: Date
        let inode: UInt64
        let changed: Date
    }

    private nonisolated struct Entry: Codable, Sendable {
        let version: Int
        let path: String
        let stamp: FileStamp
        let bars: [Float]
        var low: [UInt8]? = nil
        var mid: [UInt8]? = nil
        var high: [UInt8]? = nil
    }

    nonisolated private static func stamp(_ url: URL) -> FileStamp? {
        let fresh = URL(fileURLWithPath: url.path)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
                                         .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? fresh.resourceValues(forKeys: keys), values.isRegularFile == true,
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        if values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus != .downloaded,
           values.ubiquitousItemDownloadingStatus != .current { return nil }
        var information = stat()
        guard stat(url.path, &information) == 0 else { return nil }
        let changed = Date(timeIntervalSince1970: Double(information.st_ctimespec.tv_sec)
                           + Double(information.st_ctimespec.tv_nsec) / 1_000_000_000)
        return FileStamp(size: size, modified: modified, inode: UInt64(information.st_ino), changed: changed)
    }

    nonisolated private static func valid(_ bars: DJWaveformBars) -> Bool {
        bars.levels.count == 96 && bars.levels.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 }
            && [bars.low, bars.mid, bars.high].allSatisfy { $0.map { $0.count == 96 } ?? true }
    }

    nonisolated private static func place(_ url: URL, _ directory: URL) -> URL {
        directory.appendingPathComponent(SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined() + ".json")
    }

    /// What is on disk for the file as it is now. Not fresh when it was made before this version.
    nonisolated private static func saved(_ url: URL, _ directory: URL) -> (bars: DJWaveformBars, fresh: Bool)? {
        guard let now = stamp(url), let data = try? Data(contentsOf: place(url, directory)),
              let entry = try? JSONDecoder().decode(Entry.self, from: data),
              [2, version].contains(entry.version), entry.path == url.path, entry.stamp == now else { return nil }
        let bars = DJWaveformBars(levels: entry.bars, low: entry.low, mid: entry.mid, high: entry.high)
        return valid(bars) ? (bars, entry.version == version) : nil
    }

    nonisolated private static func save(_ bars: DJWaveformBars, _ url: URL, _ stamp: FileStamp, _ directory: URL) {
        let entry = Entry(version: version, path: url.path, stamp: stamp, bars: bars.levels, low: bars.low, mid: bars.mid, high: bars.high)
        // The visible row can still use the waveform without a disk cache.
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entry).write(to: place(url, directory), options: .atomic)
    }

    nonisolated private static func decoded(_ url: URL, _ directory: URL, _ reader: @Sendable (URL) -> DJWaveformBars?) -> DJWaveformBars? {
        guard !Task.isCancelled, let before = stamp(url), let bars = reader(url), !Task.isCancelled,
              valid(bars), stamp(url) == before else { return nil }
        save(bars, url, before, directory)
        return bars
    }
}
