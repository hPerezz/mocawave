import AppKit
import CryptoKit
import AudioToolbox
import Darwin
import SwiftUI

// MIDI from the stems: drums (per piece, GM map) and bass, made by the local midi agent (midi-agent/), plus a
// drum kit cut from the track, top loops and bass samples. Installed where a DAW can read it:
// ~/Music/Mocawave/MIDI/<track>/ (drums.mid, bass.mid, drums_kit/, loops/, bass_samples/, manifest.json).

/// One track's MIDI result on disk.
struct MidiSet: Equatable, Sendable {
    var directory: URL
    var manifest: MidiManifest

    /// The MIDI file for a stem ("drums", "bass"), when the result covers it.
    func midiURL(for part: String) -> URL? {
        guard let name = manifest.parts[part]?.midi else { return nil }
        let url = directory.appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Lab 24 exports a conductor track plus drums, bass and vocals in one SMF1 file.
    /// Its session file is outside the parts manifest, so check it and all three listed parts.
    func sessionMidiURL() -> URL? {
        guard manifest.version == 24, manifest.bpm.isFinite, manifest.bpm > 0,
              Set(manifest.parts.keys) == Set(["drums", "bass", "vocals"]),
              manifest.parts.values.allSatisfy({ (0...1_000_000).contains($0.notes ?? -1) }),
              manifest.parts.values.compactMap(\.notes).reduce(0, +) > 0,
              manifest.parts.keys.allSatisfy({ midiURL(for: $0) != nil }) else { return nil }
        let url = directory.appendingPathComponent("session.mid")
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              (1...16_000_000).contains(values.fileSize ?? 0),
              let data = try? Data(contentsOf: url), validSessionData(data) else { return nil }
        return url
    }

    /// Preserve the worker's note events and deltas verbatim, moving only its
    /// identical tick-zero tempo onto the conductor track.
    func studioSessionData() -> Data? {
        guard manifest.version == 26, manifest.gridConstant == true, manifest.tick0Seconds == 0,
              manifest.bpm.isFinite, (20...400).contains(manifest.bpm),
              Set(manifest.parts.keys) == Set(["drums", "bass", "vocals"]) else { return nil }
        let tempo = Int((60_000_000 / manifest.bpm).rounded(.toNearestOrEven))
        let tempoEvent: [UInt8] = [0, 255, 81, 3, UInt8((tempo >> 16) & 255),
                                  UInt8((tempo >> 8) & 255), UInt8(tempo & 255)]
        func chunk(_ events: [UInt8]) -> Data {
            var length = UInt32(events.count).bigEndian
            var result = Data("MTrk".utf8)
            withUnsafeBytes(of: &length) { result.append(contentsOf: $0) }
            result.append(contentsOf: events)
            return result
        }
        var combined = Data([77, 84, 104, 100, 0, 0, 0, 6, 0, 1, 0, 4, 3, 192])
        combined.append(chunk(tempoEvent + [0, 255, 47, 0]))
        for (part, channel) in [("drums", 9), ("bass", 0), ("vocals", 1)] {
            guard let expected = manifest.parts[part]?.notes, (0...1_000_000).contains(expected),
                  manifest.parts[part]?.midi == part + ".mid",
                  let url = midiURL(for: part),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  (1...16_000_000).contains(values.fileSize ?? 0),
                  let data = try? Data(contentsOf: url),
                  let track = Self.studioTrack(data, name: part, channel: UInt8(channel),
                                               tempoEvent: tempoEvent, noteCount: expected) else { return nil }
            combined.append(chunk(track))
        }
        return validSessionData(combined) ? combined : nil
    }

    private static func studioTrack(_ data: Data, name: String, channel: UInt8,
                                    tempoEvent: [UInt8], noteCount: Int) -> [UInt8]? {
        let bytes = [UInt8](data)
        let header: [UInt8] = [77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1, 3, 192, 77, 84, 114, 107]
        let nameEvent: [UInt8] = [0, 255, 3, UInt8(name.utf8.count)] + Array(name.utf8)
        guard bytes.count >= 22 + nameEvent.count + tempoEvent.count + 4,
              bytes.prefix(header.count).elementsEqual(header) else { return nil }
        let length = bytes[18..<22].reduce(0) { ($0 << 8) | Int($1) }
        let prefix = nameEvent + tempoEvent
        guard length == bytes.count - 22,
              bytes[22..<(22 + prefix.count)].elementsEqual(prefix) else { return nil }
        let notesStart = 22 + prefix.count
        var position = notesStart
        var active = Set<UInt8>()
        var count = 0
        var running = false
        while position < bytes.count {
            // A delta is an SMF variable-length integer (at most four bytes).
            var deltaBytes = 0
            repeat {
                guard position < bytes.count, deltaBytes < 4 else { return nil }
                deltaBytes += 1
                position += 1
            } while bytes[position - 1] & 128 != 0
            guard position < bytes.count else { return nil }
            if bytes[position] == 255 {
                guard bytes[position...].elementsEqual([255, 47, 0]), active.isEmpty,
                      count == noteCount else { return nil }
                return nameEvent + bytes[notesStart...]
            }
            if bytes[position] & 128 != 0 {
                guard bytes[position] == (144 | channel) else { return nil }
                position += 1
                running = true
            }
            guard running, position + 1 < bytes.count,
                  bytes[position] < 128, bytes[position + 1] < 128 else { return nil }
            let key = bytes[position], velocity = bytes[position + 1]
            position += 2
            if velocity > 0 {
                guard active.insert(key).inserted else { return nil }
                count += 1
            } else {
                guard active.remove(key) != nil else { return nil }
            }
        }
        return nil
    }

    private func validSessionData(_ data: Data) -> Bool {
        guard data.count >= 14,
              Array(data.prefix(12)) == [77, 84, 104, 100, 0, 0, 0, 6, 0, 1, 0, 4],
              let notes = MidiNotes.parse(data),
              notes.notes.count == manifest.parts.values.compactMap(\.notes).reduce(0, +),
              let tempo = notes.tempoMicroseconds,
              abs(Double(tempo) - 60_000_000 / manifest.bpm) <= 1 else { return false }
        var sequence: MusicSequence?
        guard NewMusicSequence(&sequence) == noErr, let sequence else { return false }
        defer { DisposeMusicSequence(sequence) }
        return MusicSequenceFileLoadData(sequence, data as CFData, .midiType, []) == noErr
    }

    /// Invoked only from explicit drag and Finder button closures. A fresh temporary
    /// directory prevents overwrites.
    func exportSessionMidiURL() -> URL? {
        if manifest.version != 26 { return sessionMidiURL() }
        guard let data = studioSessionData() else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Mocawave-MIDI-" + UUID().uuidString)
        let url = folder.appendingPathComponent("Mocawave - All MIDI.mid")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try data.write(to: url, options: .withoutOverwriting)
            return url
        } catch { return nil }
    }

    func previewURL(for kind: StemKind) -> URL? {
        guard [24, 25].contains(manifest.version), let midi = midiURL(for: kind.rawValue),
              let bytes = try? Data(contentsOf: midi) else { return nil }
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let url = directory.appendingPathComponent("Preview-1/" + kind.rawValue + "-" + digest + ".flac")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// What to show in Finder for a stem: its kit / samples folder next to the MIDI.
    func folder(for part: String) -> URL {
        let sub = part == "drums" ? "drums_kit" : "bass_samples"
        let url = directory.appendingPathComponent(sub, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : directory
    }
}

enum MidiState: Equatable, Sendable {
    /// Release builds (no local agents).
    case unavailable
    case idle
    case offline
    case needsStems
    case queued(position: Int)
    case working(progress: Double, stage: String)
    case downloading(progress: Double)
    case ready(MidiSet)
    case failed(String)

    var isWorking: Bool {
        switch self {
        case .queued, .working, .downloading: return true
        default: return false
        }
    }

    var displayProgress: Double? {
        switch self {
        case .working(let p, _): return p
        case .downloading(let p): return p
        default: return nil
        }
    }

    var set: MidiSet? { if case .ready(let s) = self { return s } else { return nil } }

    /// Stems this feature makes MIDI for.
    static func supports(_ kind: StemKind) -> Bool { kind == .drums || kind == .bass }
}

enum MidiError: Error, Equatable {
    case offline, needsStems, cancelled
    case agent(String), disk(String)

    var message: String {
        switch self {
        case .offline: return "MIDI agent offline (start midi-agent/run.sh)"
        case .needsStems: return "Separate the stems first"
        case .cancelled: return "Cancelled"
        case .agent(let m): return m
        case .disk(let m): return "Couldn't save the MIDI: \(m)"
        }
    }
}

/// Asks the midi agent for a track's MIDI, follows the job, then installs the files in ~/Music/Mocawave/MIDI.
actor MidiClient {
    static let shared = MidiClient()

    func savedStudio(for path: String) -> MidiSet? {
        StudioSelection.local.restored(for: URL(fileURLWithPath: path))
    }

    #if MOCA_LIVE_DEV
    @MainActor static func lab(for source: URL, version: Int) async -> MidiSet? {
        guard [24, 25].contains(version) else { return nil }
        let dir = Self.root.appendingPathComponent("Lab-" + String(version), isDirectory: true)
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent, isDirectory: true)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let manifest = try? StemManifest.decoder.decode(MidiManifest.self, from: data),
              manifest.version == version, manifest.source.path == source.path,
              let size = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              manifest.source.size == size, manifest.bpm > 0,
              ["drums", "bass", "vocals"].allSatisfy({ part in
                  manifest.parts[part]?.midi == part + ".mid" &&
                  FileManager.default.fileExists(atPath: dir.appendingPathComponent(part + ".mid").path)
              }), FileManager.default.fileExists(atPath: dir.appendingPathComponent("vocals.json").path)
        else { return nil }
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let expected = fields["source_sha256"] as? String else { return nil }
        let matches = await Task.detached(priority: .utility) {
            guard let file = try? FileHandle(forReadingFrom: source) else { return false }
            defer { try? file.close() }
            var hash = SHA256()
            do {
                while let buffer = try file.read(upToCount: 1_048_576), !buffer.isEmpty {
                    hash.update(data: buffer)
                }
            } catch { return false }
            return hash.finalize().map { String(format: "%02x", $0) }.joined() == expected
        }.value
        return matches ? MidiSet(directory: dir, manifest: manifest) : nil
    }
    #endif

    private let api: AgentAPI
    init(api: AgentAPI = AgentAPI(), session: URLSession? = nil) {
        self.api = api
        self.session = session ?? Self.makeSession()
    }
    private let session: URLSession
    private static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }

    static var root: URL {
        StemExport.root.deletingLastPathComponent().appendingPathComponent("MIDI", isDirectory: true)
    }

    /// `~/Music/Mocawave/MIDI/<file name>/`.
    static func directory(for sourcePath: String) -> URL {
        let name = (URL(fileURLWithPath: sourcePath).deletingPathExtension().lastPathComponent)
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return root.appendingPathComponent(name, isDirectory: true)
    }

    /// The installed result for a file, if its manifest says it was made from this very file (path + size).
    static func installed(sourcePath: String) -> MidiSet? {
        let dir = directory(for: sourcePath)
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let manifest = try? StemManifest.decoder.decode(MidiManifest.self, from: data),
              manifest.source.path == sourcePath else { return nil }
        if let size = manifest.source.size,
           let actual = (try? FileManager.default.attributesOfItem(atPath: sourcePath)[.size]) as? Int, actual != size {
            return nil
        }
        return MidiSet(directory: dir, manifest: manifest)
    }

    /// Already installed, or already made on the agent (GET only: never starts a job) → installed set.
    func existing(sourcePath: String, progress: @Sendable @escaping (MidiState) async -> Void) async -> MidiSet? {
        if !api.isStudioMidi, let set = Self.installed(sourcePath: sourcePath) { return set }
        let poll = api.midiStatus(path: sourcePath)
        var status = await send(poll)
        if api.midiBase == AgentAPI.studio {
            let deadline = Date().addingTimeInterval(30 * 60)
            while !Task.isCancelled, Date() < deadline {
                switch status {
                case .queued(_, let position): await progress(.queued(position: position))
                case .running(_, let p, _, let stage): await progress(.working(progress: p, stage: stage))
                default: break
                }
                guard Self.isPending(status) else { break }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return nil }
                status = await send(poll)
            }
        }
        guard case .ready(let key, let manifest) = status, !Task.isCancelled else { return nil }
        if case .success(let set) = await install(key: key, manifest: manifest, sourcePath: sourcePath, progress: progress) {
            return set
        }
        return nil
    }

    /// Makes (or finds) the MIDI for the file and installs it, reporting progress.
    func make(sourcePath: String, progress: @Sendable @escaping (MidiState) async -> Void) async -> Result<MidiSet, MidiError> {
        let post = api.makeMidi(path: sourcePath)
        let poll = api.midiStatus(path: sourcePath)
        let studio = api.midiBase == AgentAPI.studio
        guard !Task.isCancelled else { return .failure(.cancelled) }
        // An explicit click may retry a failed job; the agent deduplicates active jobs.
        var status = await send(post)
        let deadline = Date().addingTimeInterval(30 * 60)
        while !Task.isCancelled, Date() < deadline {
            switch status {
            case .ready(let key, let manifest):
                return await install(key: key, manifest: manifest, sourcePath: sourcePath, progress: progress)
            case .needsStems:
                return .failure(.needsStems)
            case .error(let message) where message == "offline":
                return .failure(.offline)
            case .error(let message):
                return .failure(.agent(message))
            case .unknown:
                if studio { return .failure(.agent("Studio lost the job. Click to retry.")) }
                await progress(.queued(position: 0))
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled else { return .failure(.cancelled) }
                status = await send(post)
            case .queued(_, let position):
                await progress(.queued(position: position))
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                status = await send(poll)
            case .running(_, let p, _, let stage):
                await progress(.working(progress: p, stage: stage))
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                status = await send(poll)
            }
        }
        return .failure(Task.isCancelled ? .cancelled : .agent("timed out"))
    }

    static func isPending(_ status: AgentMidiStatus) -> Bool {
        switch status {
        case .queued, .running: return true
        default: return false
        }
    }

    private func send(_ request: URLRequest) async -> AgentMidiStatus {
        do {
            let (data, _) = try await session.data(for: request)
            return AgentAPI.decodeMidiStatus(data)
        } catch let error as URLError where [.cannotConnectToHost, .cannotFindHost, .networkConnectionLost].contains(error.code) {
            return .error("offline")
        } catch {
            return .error(error.localizedDescription)
        }
    }

    private nonisolated static let studioParts: Set<String> = ["bass", "drums", "vocals"]

    nonisolated static func validStudioManifest(_ manifest: MidiManifest, source: URL,
                                                expectedBPM: Double? = nil) -> Bool {
        let original = source.resolvingSymlinksInPath()
        let names = studioParts.flatMap { [$0 + ".mid", $0 + ".json"] } + ["dna.json"]
        guard manifest.version == 26, manifest.bpm.isFinite, (20...400).contains(manifest.bpm),
              expectedBPM.map({ $0.isFinite && String(format: "%.5f", $0) == String(format: "%.5f", manifest.bpm) }) ?? true,
              manifest.tick0Seconds == 0, manifest.gridConstant == true,
              let path = manifest.source.path, path == original.path,
              let size = try? original.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              manifest.source.size == size, size > 0,
              Set(manifest.parts.keys) == studioParts,
              studioParts.allSatisfy({ manifest.parts[$0]?.midi == $0 + ".mid" &&
                  (manifest.parts[$0]?.notes ?? -1) >= 0 }),
              manifest.files.count == names.count, Set(manifest.files.map(\.name)) == Set(names),
              manifest.files.allSatisfy({ ($0.bytes ?? 0) > 0 }) else { return false }
        return true
    }

    private nonisolated static func readRegularFile(_ file: URL, bytes: Int? = nil) -> Data? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_size > 0, bytes.map({ Int64($0) == info.st_size }) ?? true,
              let data = try? handle.readToEnd(), data.count == info.st_size else { return nil }
        return data
    }

    private nonisolated struct StudioDNA: Decodable {
        let schema: Int
        let bpm: Double
        let duration: Double
        let counts: [String: Int]
        let evidence: [String]
        let uncertainty: [String]
    }

    nonisolated static func validatedStudio(directory: URL, source: URL, expectedBPM: Double? = nil,
                                            expectedManifest: MidiManifest? = nil) -> MidiSet? {
        guard !Task.isCancelled,
              let data = readRegularFile(directory.appendingPathComponent("manifest.json")),
              let manifest = try? StemManifest.decoder.decode(MidiManifest.self, from: data),
              validStudioManifest(manifest, source: source, expectedBPM: expectedBPM),
              expectedManifest.map({ $0 == manifest }) ?? true else { return nil }
        for file in manifest.files {
            guard !Task.isCancelled,
                  let bytes = readRegularFile(directory.appendingPathComponent(file.name), bytes: file.bytes)
            else { return nil }
            if file.name == "dna.json" {
                guard let dna = try? JSONDecoder().decode(StudioDNA.self, from: bytes),
                      dna.schema == 1, dna.bpm == manifest.bpm, dna.duration.isFinite, dna.duration >= 0.1,
                      Set(dna.counts.keys) == studioParts,
                      studioParts.allSatisfy({ dna.counts[$0] == manifest.parts[$0]?.notes }),
                      let fields = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                      let parts = fields["parts"] as? [String: [String: Any]], Set(parts.keys) == studioParts,
                      fields["corrections"] is [[String: Any]] else { return nil }
            } else if file.name.hasSuffix(".mid") {
                var sequence: MusicSequence?
                guard NewMusicSequence(&sequence) == noErr, let sequence else { return nil }
                defer { DisposeMusicSequence(sequence) }
                guard MusicSequenceFileLoadData(sequence, bytes as CFData, .midiType, []) == noErr,
                      let parsed = MidiNotes.parse(bytes),
                      parsed.notes.count == manifest.parts[String(file.name.dropLast(4))]?.notes,
                      let tempo = parsed.tempoMicroseconds,
                      abs(Double(tempo) - 60_000_000 / manifest.bpm) <= 0.5 else { return nil }
            } else {
                guard (try? JSONSerialization.jsonObject(with: bytes)) != nil else { return nil }
            }
        }
        return MidiSet(directory: directory, manifest: manifest)
    }

    /// The result already in `dir`, when it was made from this file the same way.
    static func kept(in dir: URL, like manifest: MidiManifest, sourcePath: String) -> MidiSet? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("manifest.json")),
              let old = try? StemManifest.decoder.decode(MidiManifest.self, from: data),
              old.source.path == sourcePath, old.version == manifest.version, old.bpm == manifest.bpm else { return nil }
        return MidiSet(directory: dir, manifest: old)
    }

    /// Downloads every file of the result into a staging folder, then swaps it into place.
    private func install(key: String, manifest: MidiManifest, sourcePath: String,
                         progress: @Sendable @escaping (MidiState) async -> Void) async -> Result<MidiSet, MidiError> {
        let fm = FileManager.default
        let studio = api.isStudioMidi
        var dir = Self.directory(for: sourcePath)
        var tempo = api.studioTempo ?? 120
        // Until a track is measured the app knows its tempo to the nearest whole number; the cloud answers with the exact one.
        if api.fromCloud, tempo == tempo.rounded(), abs(manifest.bpm - tempo) <= 0.5 { tempo = manifest.bpm }
        if studio {
            guard key.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  Self.validStudioManifest(manifest, source: URL(fileURLWithPath: sourcePath),
                                           expectedBPM: tempo) else {
                return .failure(.agent("Invalid Studio result"))
            }
            dir = Self.root.appendingPathComponent("Studio-26").appendingPathComponent(key)
                .appendingPathComponent(dir.lastPathComponent, isDirectory: true)
            if let set = Self.validatedStudio(directory: dir, source: URL(fileURLWithPath: sourcePath),
                                              expectedBPM: tempo, expectedManifest: manifest) {
                return .success(set)
            }
            if Task.isCancelled { return .failure(.cancelled) }
            if fm.fileExists(atPath: dir.path) {
                return .failure(.disk("Existing Studio export failed validation"))
            }
        } else if api.fromCloud, fm.fileExists(atPath: dir.path) {
            // New tags change the size of a music file and not its sound. What is already in this folder may have been
            // worked on, so the cloud never takes its place.
            return Self.kept(in: dir, like: manifest, sourcePath: sourcePath).map { .success($0) } ?? .failure(.disk("Another track has this folder"))
        }
        let staging = dir.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).staging")
        do {
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch { return .failure(.disk(error.localizedDescription)) }
        let total = max(manifest.files.reduce(0.0) { $0 + Double($1.bytes ?? 1) }, 1)
        var done = 0.0
        await progress(.downloading(progress: 0))
        for file in manifest.files {
            if studio && Task.isCancelled {
                try? fm.removeItem(at: staging)
                return .failure(.cancelled)
            }
            guard !file.name.contains(".."), !file.name.hasPrefix("/") else { continue }
            let dest = staging.appendingPathComponent(file.name)
            do {
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                let (temp, response) = try await session.download(for: api.midiFile(key: key, name: file.name))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    try? fm.removeItem(at: staging)
                    return .failure(.agent("missing \(file.name)"))
                }
                try fm.moveItem(at: temp, to: dest)
            } catch {
                try? fm.removeItem(at: staging)
                return .failure(Task.isCancelled ? .cancelled : .disk(error.localizedDescription))
            }
            done += Double(file.bytes ?? 1)
            await progress(.downloading(progress: done / total))
        }
        do {
            var local = manifest
            if !studio { local.source.path = sourcePath }              // the app's own view of the file (same as the agent's)
            try StemManifest.encoder.encode(local).write(to: staging.appendingPathComponent("manifest.json"))
            if studio {
                guard !Task.isCancelled else {
                    try? fm.removeItem(at: staging)
                    return .failure(.cancelled)
                }
                guard Self.validatedStudio(directory: staging, source: URL(fileURLWithPath: sourcePath),
                                           expectedBPM: tempo, expectedManifest: manifest) != nil else {
                    try? fm.removeItem(at: staging)
                    return .failure(Task.isCancelled ? .cancelled : .agent("Invalid Studio artifacts"))
                }
                guard !Task.isCancelled else {
                    try? fm.removeItem(at: staging)
                    return .failure(.cancelled)
                }
                // Never overwrite a Studio export, even if its validation failed.
                do {
                    try fm.moveItem(at: staging, to: dir)
                } catch {
                    if let set = Self.validatedStudio(directory: dir, source: URL(fileURLWithPath: sourcePath),
                                                      expectedBPM: tempo, expectedManifest: manifest) {
                        try? fm.removeItem(at: staging)
                        return .success(set)
                    }
                    throw error
                }
            } else {
                try? fm.removeItem(at: dir)
                try fm.moveItem(at: staging, to: dir)
            }
            return .success(MidiSet(directory: dir, manifest: local))
        } catch {
            try? fm.removeItem(at: staging)
            return .failure(.disk(error.localizedDescription))
        }
    }
}

// MARK: - Lane chip

/// "MIDI" on the drums / bass lane header: make it · progress · drag the .mid into a DAW (right-click: show the
/// kit / samples in Finder).
struct MidiChip: View {
    let kind: StemKind
    let state: MidiState
    let onMake: () -> Void
    /// The piano roll of this lane is open (chip outlined).
    var isViewing = false
    /// Click on a ready chip: show / hide the piano roll under the lanes.
    var onView: () -> Void = {}
    @State private var hovered = false

    private var midiURL: URL? { state.set?.midiURL(for: kind.rawValue) }

    var body: some View {
        content
            .font(.system(size: 7, weight: .bold, design: .monospaced))
            .padding(.horizontal, 5)
            .frame(height: 15)
            .background(Capsule().fill(background))
            .overlay(Capsule().stroke(stroke, lineWidth: 1))
            .contentShape(Capsule())
            .onHover { inside in
                hovered = inside
                guard midiURL != nil else { return }
                if inside { NSCursor.openHand.push() } else { NSCursor.pop() }
            }
            .onTapGesture { if case .ready = state { onView() } else if !state.isWorking { onMake() } }
            .onDrag { dragProvider() }
            .contextMenu {
                if let set = state.set {
                    Button("Show \(kind == .drums ? "Kit" : "Samples") in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([set.folder(for: kind.rawValue)])
                    }
                    Button("Show MIDI in Finder") { reveal() }
                    if [24, 26].contains(set.manifest.version) {
                        Button("Show All MIDI in Finder (⌥-drag)") {
                            guard let session = set.exportSessionMidiURL() else {
                                NSSound.beep()
                                return
                            }
                            NSWorkspace.shared.activateFileViewerSelecting([session])
                        }
                    }
                } else if !state.isWorking {
                    Button("Make MIDI (drums + bass)", action: onMake)
                }
            }
            .help(help)
            .accessibilityLabel("MIDI for \(kind.rawValue): \(accessibility)")
            .animation(MocaMotion.state, value: hovered)
    }

    @ViewBuilder
    private var content: some View {
        switch state {
        case .queued, .working, .downloading:
            HStack(spacing: 3) {
                ZStack {                                  // ring like the tabs' (drawn, not an AppKit spinner)
                    Circle().stroke(Color.ink.opacity(0.2), lineWidth: 1.5)
                    Circle().trim(from: 0, to: max(0.05, state.displayProgress ?? 0.05))
                        .stroke(kind.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 8, height: 8)
                Text(state.displayProgress.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? "MIDI")
                    .monospacedDigit()
            }
            .foregroundColor(.ink.opacity(0.85))
        case .ready:
            HStack(spacing: 2) {
                Image(systemName: "pianokeys").font(.system(size: 7, weight: .bold))
                Text("MIDI")
            }
            .foregroundColor(.black.opacity(0.85))
        case .failed, .offline, .needsStems:
            HStack(spacing: 2) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 6))
                Text("MIDI")
            }
            .foregroundColor(.orange.opacity(0.9))
        default:
            Text("MIDI").foregroundColor(.ink.opacity(hovered ? 0.95 : 0.6))
        }
    }

    private var background: Color {
        switch state {
        case .ready: return kind.color.opacity(hovered ? 1 : 0.85)
        case .queued, .working, .downloading: return Color.ink.opacity(0.1)
        default: return Color.ink.opacity(hovered ? 0.1 : 0.04)
        }
    }

    private var stroke: Color {
        if case .ready = state { return isViewing ? .ink.opacity(0.9) : .clear }
        return Color.ink.opacity(hovered ? 0.35 : 0.18)
    }

    private var help: String {
        switch state {
        case .ready(let set):
            let notes = set.manifest.parts[kind.rawValue]?.notes.map { "\($0) notes · " } ?? ""
            return "\(notes)\(Int(set.manifest.bpm.rounded())) BPM. Click to see the notes; drag into Ableton (or Finder); right-click to show the files." + ([24, 26].contains(set.manifest.version) ? " Option-drag to export all MIDI when available." : "")
        case .queued(let p): return p > 1 ? "MIDI queued (#\(p))" : "Making MIDI…"
        case .working(let p, let stage): return "Making MIDI · \(stage) · \(Int(p * 100))%"
        case .downloading: return "Saving MIDI…"
        case .failed(let m): return "MIDI failed: \(m). Click to try again."
        case .offline: return MidiError.offline.message + ". Click to try again."
        case .needsStems: return MidiError.needsStems.message
        default: return "Make MIDI for drums and bass (pieces → GM drum map, bass notes), plus a drum kit, top loops and bass samples cut from this track."
        }
    }

    private var accessibility: String {
        switch state {
        case .ready: return "ready, draggable"
        case .queued, .working, .downloading: return "in progress"
        case .failed(let m): return "failed, \(m)"
        default: return "not made"
        }
    }

    private func dragProvider() -> NSItemProvider {
        let url: URL?
        if NSEvent.modifierFlags.contains(.option), let set = state.set,
           [24, 26].contains(set.manifest.version) {
            url = set.exportSessionMidiURL()
            if url == nil { NSSound.beep() }
        } else {
            url = midiURL
        }
        guard let url else { return NSItemProvider() }
        let provider = NSItemProvider(object: url as NSURL)
        provider.suggestedName = url.lastPathComponent
        return provider
    }

    private func reveal() {
        guard let url = midiURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
