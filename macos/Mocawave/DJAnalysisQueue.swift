import AudioToolbox
import AVFoundation
import Combine
import CryptoKit
import CoreFoundation
import Foundation
import Darwin

nonisolated struct DJAudioTraits: Codable, Equatable, Sendable {
    let bass: Double
    let brightness: Double
    let density: Double
    let dynamics: Double
}

nonisolated struct DJVerifiedProfile: Equatable, Sendable {
    let genre: String?
    let energy: Int?
    let tags: [String]
    let explanation: String
}

nonisolated struct DJTrackMetadata: Codable, Equatable, Sendable {
    let title: String?
    let artist: String?
    let duration: Double?
    let fileGenre: String?
    let bpm: Int?
    let key: String?
    let traits: DJAudioTraits?
    var profile: DJVerifiedProfile? = nil

    private enum CodingKeys: String, CodingKey {
        case title, artist, duration, fileGenre, bpm, key, traits
    }

    init(title: String?, artist: String?, duration: Double?, fileGenre: String? = nil,
         bpm: Int? = nil, key: String? = nil, traits: DJAudioTraits? = nil) {
        self.title = title
        self.artist = artist
        self.duration = duration
        self.fileGenre = fileGenre
        self.bpm = bpm
        // One notation everywhere: files say "Am", mixes are compared in Camelot.
        self.key = key.map { CamelotKey(tag: $0)?.code ?? $0 }
        self.traits = traits
    }

    /// Through the same door, so tracks read before are shown and compared like new ones.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(title: try values.decodeIfPresent(String.self, forKey: .title), artist: try values.decodeIfPresent(String.self, forKey: .artist),
                  duration: try values.decodeIfPresent(Double.self, forKey: .duration), fileGenre: try values.decodeIfPresent(String.self, forKey: .fileGenre),
                  bpm: try values.decodeIfPresent(Int.self, forKey: .bpm), key: try values.decodeIfPresent(String.self, forKey: .key),
                  traits: try values.decodeIfPresent(DJAudioTraits.self, forKey: .traits))
    }
}

@MainActor
final class DJAnalysisQueue: ObservableObject {
    nonisolated deinit {}

    @Published private(set) var pending: [URL] = []
    @Published private(set) var results: [URL: DJTrackMetadata] = [:]
    @Published private(set) var failed: Set<URL> = []

    let cacheDirectory: URL
    private let reader: @Sendable (URL) async -> DJTrackMetadata?
    private var known: Set<URL> = []

    init(cacheDirectory: URL? = nil,
         reader: @escaping @Sendable (URL) async -> DJTrackMetadata? = DJAnalysisQueue.readMetadata) {
        self.cacheDirectory = cacheDirectory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                                         in: .userDomainMask)[0]
            .appendingPathComponent("Mocawave-1.6/DJAnalysis", isDirectory: true)
        self.reader = reader
    }
    #if MOCA_LIVE_DEV || DJ_PROFILE_CLIENT_TEST
    @Published private(set) var localProfileJob: URL?
    @Published private(set) var localProfileStatus: String?

    func analyzeProfileLocally(_ incoming: URL, reanalyze: Bool = false, timeout: Double = 180) {
        guard incoming.isFileURL, localProfileJob == nil else { return }
        let url = incoming.standardizedFileURL
        localProfileJob = url
        localProfileStatus = "Checking DJ profile for \(url.lastPathComponent)…"
        let directory = cacheDirectory
        Task {
            let outcome = await Task.detached(priority: .utility) {
                await Self.requestProfile(url, directory: directory, reanalyze: reanalyze, timeout: timeout)
            }.value
            if outcome == nil {
                enqueue([url], refreshActive: true)
                localProfileStatus = "Verified DJ profile for \(url.lastPathComponent)."
            } else {
                localProfileStatus = outcome
            }
            localProfileJob = nil
        }
    }

    nonisolated private static func requestProfile(_ url: URL, directory: URL,
                                                   reanalyze: Bool, timeout: Double) async -> String? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let before = stamp(url) else { return "Audio unavailable. Reconnect the file and retry." }
        if !reanalyze, readProfile(url, directory: directory, before: before) != nil { return nil }

        guard profileWorkerOnline(directory) else {
            return "Local DJ profile worker is offline. Start the worker and retry."
        }

        let requests = directory.appendingPathComponent("Requests", isDirectory: true)
        let responses = directory.appendingPathComponent("Responses", isDirectory: true)
        let filename = UUID().uuidString + ".json"
        let request = requests.appendingPathComponent(filename)
        let response = responses.appendingPathComponent(filename)
        let fm = FileManager.default
        defer {
            try? fm.removeItem(at: request)
            try? fm.removeItem(at: response)
        }
        do {
            try fm.createDirectory(at: requests, withIntermediateDirectories: true)
            try fm.createDirectory(at: responses, withIntermediateDirectories: true)
            let payload: [String: Any] = ["schema": 1, "path": url.path,
                                          "created": Date().timeIntervalSince1970]
            try JSONSerialization.data(withJSONObject: payload).write(to: request, options: .atomic)
        } catch {
            return "Could not submit local DJ analysis. Check cache permissions and retry."
        }

        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while ProcessInfo.processInfo.systemUptime < deadline {
            let workerOnline = profileWorkerOnline(directory)
            // If the worker has exited, its last response may already be published.
            if let data = try? Data(contentsOf: response),
               let reply = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               number(reply["schema"]) == 1 {
                if reply["status"] as? String == "ready" {
                    guard stamp(url) == before,
                          readProfile(url, directory: directory, before: before) != nil else {
                        return "Local analysis returned an unverifiable profile. Check worker logs and retry."
                    }
                    return nil
                }
                if reply["status"] as? String == "failed" {
                    let detail = reply["error"] as? String ?? ""
                    return "Local DJ analysis failed. \(detail) Check worker logs and retry."
                }
            }
            guard workerOnline else {
                return "Local DJ profile worker stopped. Restart the worker and retry."
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        return "Local DJ analysis timed out. Start or check the local DJ profile worker and retry."
    }
    nonisolated private static func profileWorkerOnline(_ directory: URL) -> Bool {
        let path = directory.appendingPathComponent(".worker.online").path
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return false }
        if flock(descriptor, LOCK_SH | LOCK_NB) == 0 {
            flock(descriptor, LOCK_UN)
            return false
        }
        return errno == EWOULDBLOCK
    }
    #endif

    private var pendingIndices: [URL: Int] = [:]
    private var work: [URL] = []
    private var nextIndex = 0
    private var running = false
    private var active: URL?
    private var refreshActiveRequested = false

    func enqueue(_ urls: [URL], refreshActive: Bool = false) {
        let additions = urls.compactMap { incoming -> URL? in
            guard incoming.isFileURL else { return nil }
            let url = incoming.standardizedFileURL
            if refreshActive, active == url { refreshActiveRequested = true }
            return known.insert(url).inserted ? url : nil
        }
        guard !additions.isEmpty else { return }

        for (index, url) in additions.enumerated() {
            pendingIndices[url] = pending.count + index
        }
        if !failed.isDisjoint(with: additions) { failed.subtract(additions) }
        pending.append(contentsOf: additions)
        work.append(contentsOf: additions)
        guard !running else { return }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        while nextIndex < work.count {
            let url = work[nextIndex]
            nextIndex += 1
            active = url
            let directory = cacheDirectory
            let read = reader
            let metadata = await Task.detached(priority: .utility) {
                await Self.cachedMetadata(url, directory: directory, reader: read)
            }.value
            active = nil
            if refreshActiveRequested {
                refreshActiveRequested = false
                work.append(url)
                continue
            }
            if let metadata {
                results[url] = metadata
            } else {
                results.removeValue(forKey: url)
                failed.insert(url)
            }
            known.remove(url)
            removePending(url)
        }
        work.removeAll()
        nextIndex = 0
        running = false
    }

    // The work list preserves FIFO order. The published pending list is
    // an inventory, so removing a completed URL can use a constant-time swap.
    private func removePending(_ url: URL) {
        guard let index = pendingIndices.removeValue(forKey: url) else { return }
        let lastIndex = pending.count - 1
        if index != lastIndex {
            let moved = pending[lastIndex]
            pending.swapAt(index, lastIndex)
            pendingIndices[moved] = index
        }
        pending.removeLast()
    }

    private nonisolated struct FileStamp: Codable, Equatable {
        let size: Int
        let modified: Date
        let inode: UInt64
        let changed: Date
    }

    private nonisolated struct CacheEntry: Codable {
        let version: Int
        let path: String
        let stamp: FileStamp
        let metadata: DJTrackMetadata
    }

    nonisolated private static func stamp(_ url: URL) -> FileStamp? {
        let fresh = URL(fileURLWithPath: url.path)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey,
                                        .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let values = try? fresh.resourceValues(forKeys: keys), values.isRegularFile == true,
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        if values.isUbiquitousItem == true,
           values.ubiquitousItemDownloadingStatus != .current,
           values.ubiquitousItemDownloadingStatus != .downloaded { return nil }
        var information = stat()
        guard stat(url.path, &information) == 0 else { return nil }
        let changed = Date(timeIntervalSince1970: Double(information.st_ctimespec.tv_sec)
                           + Double(information.st_ctimespec.tv_nsec) / 1_000_000_000)
        return FileStamp(size: size, modified: modified, inode: UInt64(information.st_ino), changed: changed)
    }

    nonisolated private static func cacheFile(for url: URL, directory: URL) -> URL {
        let digest = SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(digest + ".json")
    }

    nonisolated private static func readCache(for url: URL, file: URL,
                                              expectedStamp: FileStamp) -> DJTrackMetadata? {
        guard let data = try? Data(contentsOf: file),
              let entry = try? JSONDecoder().decode(CacheEntry.self, from: data),
              entry.version == 6 || entry.version == 5 && !doubtful(entry.metadata), entry.path == url.path,
              entry.stamp == expectedStamp else { return nil }
        return entry.metadata
    }

    /// What was read before the tags macOS leaves out, and before a pattern of three sixteenths was told from the beat.
    nonisolated private static func doubtful(_ metadata: DJTrackMetadata) -> Bool {
        metadata.title == nil || metadata.artist == nil || metadata.fileGenre == nil || metadata.bpm.map { $0 < 70 || (133...187).contains($0) } ?? false
    }

    nonisolated static func cachedDuration(for url: URL, directory: URL) -> Double? {
        guard url.isFileURL else { return nil }
        let url = url.standardizedFileURL
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let before = stamp(url),
              let duration = readCache(for: url, file: cacheFile(for: url, directory: directory),
                                       expectedStamp: before)?.duration,
              duration.isFinite, duration > 0, stamp(url) == before else { return nil }
        return duration
    }

    nonisolated private static func cachedMetadata(
        _ url: URL, directory: URL, reader: @Sendable (URL) async -> DJTrackMetadata?
    ) async -> DJTrackMetadata? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard let before = stamp(url) else { return nil }
        let cacheFile = cacheFile(for: url, directory: directory)
        if let metadata = readCache(for: url, file: cacheFile, expectedStamp: before),
           let duration = metadata.duration, duration.isFinite, duration > 0, stamp(url) == before {
            return withProfile(metadata, url: url, directory: directory, before: before)
        }

        guard let metadata = await reader(url), stamp(url) == before else { return nil }
        let entry = CacheEntry(version: 6, path: url.path, stamp: before, metadata: metadata)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(entry).write(to: cacheFile, options: .atomic)
        } catch {
            // Analysis remains useful even if the optional cache cannot be written.
        }
        return withProfile(metadata, url: url, directory: directory, before: before)
    }

    nonisolated private static func withProfile(_ metadata: DJTrackMetadata, url: URL,
                                                directory: URL, before: FileStamp) -> DJTrackMetadata? {
        var result = metadata
        result.profile = readProfile(url, directory: directory, before: before)
        return stamp(url) == before ? result : nil
    }

    nonisolated private static func readProfile(_ url: URL, directory: URL,
                                                before: FileStamp) -> DJVerifiedProfile? {
        let file = cacheFile(for: url, directory: directory.appendingPathComponent("Profiles", isDirectory: true))
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= 1_048_576,
              let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 1_048_577), data.count <= 1_048_576,
              let profile = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let schema = number(profile["schema"]), schema == 1,
              let digest = profile["source_sha256"] as? String, validDigest(digest),
              stamp(url) == before, let audio = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? audio.close() }
        var hasher = SHA256()
        do {
            while let chunk = try audio.read(upToCount: 1_048_576), !chunk.isEmpty {
                hasher.update(data: chunk)
            }
        } catch { return nil }
        guard hasher.finalize().map({ String(format: "%02x", $0) }).joined() == digest,
              stamp(url) == before else { return nil }

        var genre: String?
        var energy: Int?
        var sources: [String] = []
        if let field = profile["genre"] as? [String: Any], let source = analysisSource(field),
           let value = field["value"] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() != "_revisar",
           let why = field["why"] as? String,
           let regex = try? NSRegularExpression(pattern: #"^áudio ([0-9]+(?:\.[0-9]+)?|\.[0-9]+) @ ([0-9]+(?:\.[0-9]+)?|\.[0-9]+) BPM$"#),
           let match = regex.firstMatch(in: why, range: NSRange(why.startIndex..., in: why)),
           match.range.length == why.utf16.count,
           let scoreRange = Range(match.range(at: 1), in: why), let score = Double(why[scoreRange]),
           score.isFinite, score > 0,
           let bpmRange = Range(match.range(at: 2), in: why), let bpm = Double(why[bpmRange]),
           (30...300).contains(bpm) {
            genre = value
            sources.append("Genre: \(source) (\(why))")
        }
        if let field = profile["energy"] as? [String: Any], let source = analysisSource(field),
           let value = number(field["value"]), (1...10).contains(value), value.rounded() == value {
            energy = Int(value)
            sources.append("Energy: \(source) (analysis)")
        }
        let tags = verifiedStemTags(profile, digest: digest)
        if !tags.isEmpty { sources.append("Stem sections (source-bound drums and bass analysis)") }
        guard genre != nil || energy != nil || !tags.isEmpty else { return nil }
        return DJVerifiedProfile(genre: genre, energy: energy, tags: tags,
                                 explanation: sources.joined(separator: " · "))
    }

    nonisolated private static func validDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    nonisolated private static func number(_ value: Any?) -> Double? {
        guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(),
              value.doubleValue.isFinite else { return nil }
        return value.doubleValue
    }

    nonisolated private static func analysisSource(_ field: [String: Any]) -> String? {
        guard field["origin"] as? String == "analysis", let source = field["source"] as? String,
              !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return source
    }

    nonisolated private static func verifiedStemTags(_ profile: [String: Any], digest: String) -> [String] {
        guard let provenance = profile["stems_provenance"] as? [String: Any],
              provenance["source_sha256"] as? String == digest,
              let drums = provenance["drums_sha256"] as? String, validDigest(drums),
              let bass = provenance["bass_sha256"] as? String, validDigest(bass),
              Set([digest, drums, bass]).count == 3,
              let thresholds = provenance["thresholds"] as? [String: Any],
              number(thresholds["drums_max_fraction"]) == 0.10,
              number(thresholds["bass_min_fraction"]) == 0.50,
              let sections = profile["sections"] as? [[String: Any]], sections.count >= 2 else { return [] }
        var end = 0.0
        var hasPeak = false
        var hasTag = false
        for section in sections {
            guard let start = number(section["start_s"]), start >= end,
                  let nextEnd = number(section["end_s"]), nextEnd > start,
                  let tags = section["tags"] as? [String],
                  tags.isEmpty || tags == ["drums_low_bass_present"] else { return [] }
            end = nextEnd
            if let power = number(section["energy_db_relative"]), power <= 0 {
                hasPeak = hasPeak || power == 0
                hasTag = hasTag || !tags.isEmpty
            } else if !(section["energy_db_relative"] is NSNull && tags.isEmpty) {
                return []
            }
        }
        return hasPeak && hasTag ? ["drums_low_bass_present"] : []
    }

    nonisolated static func readMetadata(_ url: URL) async -> DJTrackMetadata? {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed { url.stopAccessingSecurityScopedResource() }
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]
        guard let properties = try? url.resourceValues(forKeys: keys),
              properties.isRegularFile == true else { return nil }
        if properties.isUbiquitousItem == true,
           properties.ubiquitousItemDownloadingStatus != .current,
           properties.ubiquitousItemDownloadingStatus != .downloaded {
            return nil
        }

        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration),
              let tracks = try? await asset.loadTracks(withMediaType: .audio),
              !tracks.isEmpty else { return nil }

        let common = (try? await asset.load(.commonMetadata)) ?? []
        // For some MP3s AVFoundation leaves out the tempo, the key and the genre, though they are there.
        let spare = fileInfo(url)
        let title = await stringValue(common, identifier: .commonIdentifierTitle) ?? spare[kAFInfoDictionary_Title]
        let artist = await stringValue(common, identifier: .commonIdentifierArtist) ?? spare[kAFInfoDictionary_Artist]
        let metadata = (try? await asset.load(.metadata)) ?? []
        let genre = await embeddedGenre(metadata) ?? spare[kAFInfoDictionary_Genre].flatMap(genreName)
        var bpm = await embeddedBPM(metadata) ?? spare[kAFInfoDictionary_Tempo].flatMap(tempo)
        var key = await embeddedKey(metadata) ?? spare[kAFInfoDictionary_KeySignature].flatMap(keyCode)
        #if MOCA_LIVE_DEV
        if bpm == nil {
            bpm = try? BPMAnalyzer4.analyze(url: url)
        }
        if key == nil, let result = try? KeyAnalyzer.analyze(url: url) {
            key = result.camelot ?? result.key
        }
        #endif
        let traits = try? audioTraits(url)
        let seconds = duration.seconds

        return DJTrackMetadata(title: title, artist: artist,
                               duration: seconds.isFinite && seconds >= 0 ? seconds : nil,
                               fileGenre: genre, bpm: bpm, key: key, traits: traits)
    }

    // Three distributed excerpts capture the body of a track while avoiding intros and outros.
    // Energy ratios and relative levels are independent of overall mastering gain.
    nonisolated private static func audioTraits(_ url: URL) throws -> DJAudioTraits? {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard rate >= 8_000, channels > 0, file.length > 0 else { return nil }
        let windowLength = min(file.length, AVAudioFramePosition(8 * rate))
        let starts = file.length <= windowLength * 3 ? [0, file.length - windowLength] :
            [0.15, 0.50, 0.85].map { AVAudioFramePosition(Double(file.length - windowLength) * $0) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(windowLength)) else { return nil }

        // One-pole low-pass and high-pass split at approximately 160 Hz and 3 kHz.
        let bassCoefficient = Float(1 - exp(-2 * Double.pi * 160 / rate))
        let topCoefficient = Float(1 - exp(-2 * Double.pi * 3_000 / rate))
        let frameSize = max(1, Int(rate * 0.02))
        var totalEnergy = 0.0
        var bassEnergy = 0.0
        var topEnergy = 0.0
        var levels: [Double] = []
        var attackCount = 0
        var measuredSeconds = 0.0

        for start in Set(starts).sorted() {
            file.framePosition = start
            try file.read(into: buffer, frameCount: AVAudioFrameCount(windowLength))
            guard let samples = buffer.floatChannelData else { continue }
            let frameCount = Int(buffer.frameLength)
            var lows = [Float](repeating: 0, count: channels)
            var highLows = lows
            var previousLevel: Double?
            var lastAttack = -5
            var segmentLevels: [Double] = []
            var segmentHighs: [Double] = []
            for offset in stride(from: 0, to: frameCount - frameSize + 1, by: frameSize) {
                var energy = 0.0
                var lowEnergy = 0.0
                var highEnergy = 0.0
                for channel in 0..<channels {
                    let data = samples[channel]
                    var low = lows[channel]
                    var highLow = highLows[channel]
                    for index in offset..<(offset + frameSize) {
                        let value = data[index]
                        low += bassCoefficient * (value - low)
                        highLow += topCoefficient * (value - highLow)
                        let high = value - highLow
                        energy += Double(value * value)
                        lowEnergy += Double(low * low)
                        highEnergy += Double(high * high)
                    }
                    lows[channel] = low
                    highLows[channel] = highLow
                }
                totalEnergy += energy
                bassEnergy += lowEnergy
                topEnergy += highEnergy
                let sampleCount = Double(frameSize * channels)
                segmentLevels.append(energy / sampleCount)
                segmentHighs.append(highEnergy / sampleCount)
            }

            let averageHigh = segmentHighs.reduce(0, +) / Double(max(1, segmentHighs.count))
            for (index, highEnergy) in segmentHighs.enumerated() {
                // Count upward spectral envelope jumps with an 80 ms refractory period.
                if let previousLevel, index - lastAttack >= 4,
                   highEnergy > averageHigh * 0.12, highEnergy > previousLevel * 1.8 {
                    attackCount += 1
                    lastAttack = index
                }
                previousLevel = highEnergy
            }
            measuredSeconds += Double(segmentLevels.count * frameSize) / rate
            // 100 ms power measurements smooth individual waveform cycles and drum transients.
            for offset in stride(from: 0, to: segmentLevels.count - 4, by: 5) {
                let mean = segmentLevels[offset..<(offset + 5)].reduce(0, +) / 5
                levels.append(mean)
            }
        }
        guard totalEnergy > 0, measuredSeconds > 0, !levels.isEmpty else { return nil }
        levels.sort()
        let quiet = levels[Int(Double(levels.count - 1) * 0.10)]
        let loud = levels[Int(Double(levels.count - 1) * 0.90)]
        guard loud > 0 else { return nil }
        let rangeDB = 10 * log10(loud / max(quiet, loud * 0.001))
        return DJAudioTraits(
            bass: min(1, max(0, bassEnergy / totalEnergy)),
            brightness: min(1, max(0, sqrt(topEnergy / totalEnergy))),
            density: min(1, Double(attackCount) / measuredSeconds / 8),
            dynamics: min(1, max(0, rangeDB / 24))
        )
    }

    nonisolated private static func embeddedBPM(_ metadata: [AVMetadataItem]) async -> Int? {
        for item in metadata where item.identifier == .id3MetadataBeatsPerMinute ||
            item.identifier == .iTunesMetadataBeatsPerMin || item.commonKey?.rawValue == "tempo" {
            guard let value = try? await item.load(.stringValue),
                  let bpm = tempo(value) else { continue }
            return bpm
        }
        return nil
    }

    /// The tempo of a tag. Some programs write house at 60: below 70 it is half the beat, as in BPMAnalyzer4.
    nonisolated static func tempo(_ text: String) -> Int? {
        guard let bpm = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)), bpm.isFinite, (30...300).contains(bpm) else { return nil }
        return Int((bpm < 70 ? bpm * 2 : bpm).rounded())
    }

    /// The tags as Audio Toolbox reads them.
    nonisolated static func fileInfo(_ url: URL) -> [String: String] {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, 0, &file) == noErr, let file else { return [:] }
        defer { AudioFileClose(file) }
        var found: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        guard AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &found) == noErr,
              let info = found?.takeRetainedValue() as? [String: Any] else { return [:] }
        return info.compactMapValues { value in
            let text = ((value as? String) ?? (value as? NSNumber)?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
    }

    nonisolated private static func embeddedKey(_ metadata: [AVMetadataItem]) async -> String? {
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .id3MetadataInitialKey) {
            if let value = try? await item.load(.stringValue), let key = keyCode(value) { return key }
        }
        return nil
    }

    nonisolated private static func keyCode(_ text: String) -> String? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = key.uppercased()
        if let ring = code.last, ring == "A" || ring == "B",
           let number = Int(code.dropLast()), (1...12).contains(number) {
            return "\(number)\(ring)"
        }
        // ID3 musical notation uses A–G, optional accidental, and optional minor suffix.
        return key.range(of: #"^[A-Ga-g][#b♯♭]?(?:m|M|\s*(?i:maj(?:or)?|min(?:or)?))?$"#, options: .regularExpression) == nil ? nil : key
    }

    nonisolated private static func embeddedGenre(_ metadata: [AVMetadataItem]) async -> String? {
        let identifiers: [AVMetadataIdentifier] = [
            .id3MetadataContentType, .iTunesMetadataUserGenre, .iTunesMetadataPredefinedGenre
        ]
        for identifier in identifiers {
            for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
                if let value = try? await item.load(.stringValue), let genre = genreName(value) { return genre }
            }
        }
        return nil
    }

    /// A genre in words. "Unknown" and the numbers of old tags say nothing.
    nonisolated private static func genreName(_ text: String) -> String? {
        let genre = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let number = genre.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
        return genre.isEmpty || genre.caseInsensitiveCompare("unknown") == .orderedSame || Int(number) != nil ? nil : genre
    }

    nonisolated private static func stringValue(_ metadata: [AVMetadataItem],
                                                identifier: AVMetadataIdentifier) async -> String? {
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier) {
            if let value = try? await item.load(.stringValue),
               !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return value
            }
        }
        return nil
    }
}
