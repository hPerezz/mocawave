import CryptoKit
import Darwin
import Foundation

/// A verified, immutable snapshot for comparison with the original guide.
nonisolated struct MidiProposal: Identifiable, Equatable, Sendable {
    let requestID: String
    let version: String
    let part: String
    let midiURL: URL
    let midiData: Data
    let noteCount: Int
    let duration: Double
    let channel: Int
    var reviewRange: Range<Double>? = nil

    /// The requested passage is on the source timeline, independently of MIDI duration.
    func reviewLoop(trackDuration: Double) -> Range<Double>? {
        guard let range = reviewRange, trackDuration.isFinite,
              range.lowerBound.isFinite, range.upperBound.isFinite,
              range.lowerBound >= 0, range.upperBound <= trackDuration,
              range.upperBound - range.lowerBound >= 0.25 else { return nil }
        return range
    }

    var id: String { requestID + "/" + version }
}

/// Discovers published proposals for the active source and guide. The base guide and review
/// queue are read-only. The publisher's selection state is deliberately irrelevant here.
nonisolated enum MidiProposalReader {
    private static let channels = ["bass": 0, "vocals": 1, "drums": 9]
    private static let midiLimit = 64 * 1_048_576
    private static let documentLimit = 131_072

    static func proposals(for source: URL, guide: URL, part: String,
                          musicRoot: URL? = nil) async -> [MidiProposal] {
        let task = Task.detached(priority: .utility) {
            if let musicRoot {
                return scan(source: source, guide: guide, part: part, musicRoot: musicRoot, trustedRoot: false)
            }
            // The system Music location can be an alias inside the macOS application sandbox.
            // Only this system-provided root is resolved. All descendants still use O_NOFOLLOW.
            guard let location = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first,
                  let actualPath = realpath(location.path, nil) else { return [] }
            defer { free(actualPath) }
            let actual = URL(fileURLWithPath: String(cString: actualPath), isDirectory: true)
            let originalSource = translated(source, from: location, to: actual)
            let originalGuide = translated(guide, from: location, to: actual)
            return scan(source: originalSource, guide: originalGuide, part: part, musicRoot: actual, trustedRoot: true)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Observe publication files by metadata only. Verification still uses the immutable reader.
    static func publicationStamp(source: URL, guide: URL, part: String,
                                 musicRoot: URL? = nil) async -> [String] {
        await Task.detached(priority: .utility) {
            guard let location = musicRoot ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first else { return [] }
            let root: URL
            if musicRoot != nil {
                root = location
            } else {
                guard let actualPath = realpath(location.path, nil) else { return [] }
                defer { free(actualPath) }
                root = URL(fileURLWithPath: String(cString: actualPath), isDirectory: true)
            }
            let proposals = root.appendingPathComponent("Mocawave/MIDI/Proposals")
            let queue = root.appendingPathComponent("Mocawave/MIDI/Review")
            var result = [fileStamp(source), fileStamp(guide.appendingPathComponent(part + ".mid"))]
            guard let proposalDirectory = Directory.absolute(root, trusted: musicRoot == nil)?
                .directory(["Mocawave", "MIDI", "Proposals"]) else { return result }
            for request in proposalDirectory.names().filter({ UUID(uuidString: $0) != nil }).sorted() {
                let versions = proposals.appendingPathComponent(request + "/versions")
                result.append(fileStamp(queue.appendingPathComponent(request + ".json")))
                guard let versionDirectory = proposalDirectory.directory([request, "versions"]) else { continue }
                for version in versionDirectory.names().filter(isDigest).sorted() {
                    let folder = versions.appendingPathComponent(version)
                    result.append(fileStamp(folder.appendingPathComponent("proposal.json")))
                    result.append(fileStamp(folder.appendingPathComponent("proposal.mid")))
                }
            }
            return result
        }.value
    }

    static func previewStamp(for proposal: MidiProposal) async -> [String] {
        await Task.detached(priority: .utility) {
            let folder = proposal.midiURL.deletingLastPathComponent().appendingPathComponent("preview-v1")
            return ["preview.json", "base.flac", "proposal.flac"].map {
                fileStamp(folder.appendingPathComponent($0))
            }
        }.value
    }

    private static func fileStamp(_ url: URL) -> String {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return url.path + ":missing" }
        return "\(url.path):\(info.st_dev):\(info.st_ino):\(info.st_size):\(info.st_mtimespec.tv_sec):\(info.st_mtimespec.tv_nsec):\(info.st_ctimespec.tv_sec):\(info.st_ctimespec.tv_nsec)"
    }

    private struct Origin: Decodable {
        let path: String
        let sha256: String
    }

    private struct Validation: Decodable, Equatable {
        let sha256: String
        let part: String
        let notes: Int
        let duration: Double
        let channel: Int
        let tempo: Int
        let ticks_per_beat: Int
    }

    private struct Manifest: Decodable {
        let schema: Int
        let requestId: String
        let requestSha256: String
        let part: String
        let duration: Double
        let source: Origin
        let base: Origin
        let midi: String
        let validation: Validation
        let version: String
    }

    private struct Request: Decodable {
        let id: String
        let note: String
        let seconds: Double
        let source: String
        let guide: String
        let rangeSeconds: [Double]?
        let bpm: Double?
        let part: String?

        private enum CodingKeys: String, CodingKey {
            case id, note, seconds, source, guide, rangeSeconds, bpm, part
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            id = try values.decode(String.self, forKey: .id)
            note = try values.decode(String.self, forKey: .note)
            seconds = try values.decode(Double.self, forKey: .seconds)
            source = try values.decode(String.self, forKey: .source)
            guide = try values.decode(String.self, forKey: .guide)
            rangeSeconds = values.contains(.rangeSeconds) ? try values.decode([Double].self, forKey: .rangeSeconds) : nil
            bpm = values.contains(.bpm) ? try values.decode(Double.self, forKey: .bpm) : nil
            part = values.contains(.part) ? try values.decode(String.self, forKey: .part) : nil
        }

        var valid: Bool {
            guard !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  seconds.isFinite, seconds >= 0 else { return false }
            if let rangeSeconds {
                guard rangeSeconds.count == 2, rangeSeconds.allSatisfy({ $0.isFinite && $0 >= 0 }),
                      rangeSeconds[0] < rangeSeconds[1] else { return false }
            }
            if let bpm, !bpm.isFinite || bpm <= 0 { return false }
            return true
        }
    }

    private static func translated(_ url: URL, from alias: URL, to actual: URL) -> URL {
        guard let components = relative(url, to: alias) else { return url }
        return components.reduce(actual) { $0.appendingPathComponent($1) }
    }

    private static func scan(source: URL, guide: URL, part: String, musicRoot: URL, trustedRoot: Bool) -> [MidiProposal] {
        guard let channel = channels[part],
              ["mp3", "wav", "aiff", "aif", "flac", "m4a", "aac", "caf", "ogg", "alac"].contains(source.pathExtension.lowercased()),
              let sourcePath = relative(source, to: musicRoot), let guidePath = relative(guide, to: musicRoot),
              let root = Directory.absolute(musicRoot, trusted: trustedRoot),
              let midiRoot = root.directory(["Mocawave", "MIDI"]),
              let queue = midiRoot.directory(["Review"]), let proposals = midiRoot.directory(["Proposals"]),
              let guideFolder = root.directory(guidePath) else { return [] }
        let base = guide.appendingPathComponent(part + ".mid")
        var originalHashes: (source: String, base: Validation)?
        var matches: [MidiProposal] = []
        let decoder = JSONDecoder()
        for requestID in proposals.names().sorted() {
            if Task.isCancelled { return [] }
            guard let uuid = UUID(uuidString: requestID), uuid.uuidString.lowercased() == requestID.lowercased(),
                  let requestBytes = queue.data([requestID + ".json"], limit: documentLimit),
                  JSONStructure.valid(requestBytes),
                  let request = try? decoder.decode(Request.self, from: requestBytes),
                  request.id == requestID, request.valid, request.part == nil || (request.part == part && ["bass", "drums"].contains(part)), request.source == source.path, request.guide == guide.path,
                  let versions = proposals.directory([requestID, "versions"]) else { continue }
            let requestHash = digest(requestBytes)
            for version in versions.names().sorted() {
                if Task.isCancelled { return [] }
                guard isDigest(version), let folder = versions.directory([version]),
                      let bytes = folder.data(["proposal.json"], limit: documentLimit),
                      versionMatches(bytes, version: version),
                      let manifest = try? decoder.decode(Manifest.self, from: bytes),
                      manifest.schema == 1, manifest.version == version, manifest.requestId == requestID,
                      manifest.requestSha256 == requestHash, manifest.part == part,
                      manifest.duration.isFinite, manifest.duration > 0,
                      manifest.source.path == source.path, manifest.base.path == base.path,
                      manifest.midi == "proposal.mid", manifest.validation.channel == channel,
                      manifest.validation.part == part, isDigest(manifest.source.sha256),
                      isDigest(manifest.base.sha256), isDigest(manifest.validation.sha256) else { continue }
                // The source can be a large audio file: read it once per scan, after finding a relevant manifest.
                if originalHashes == nil {
                    guard let sourceHash = root.hash(sourcePath),
                          let baseData = guideFolder.data([part + ".mid"], limit: midiLimit),
                          let baseValidation = validateMidi(baseData, part: part, channel: channel) else { return [] }
                    originalHashes = (sourceHash, baseValidation)
                }
                guard let originals = originalHashes, originals.source == manifest.source.sha256,
                      originals.base.sha256 == manifest.base.sha256,
                      withinTick(originals.base, duration: manifest.duration),
                      let midi = folder.data(["proposal.mid"], limit: midiLimit),
                      let validation = validateMidi(midi, part: part, channel: channel),
                      withinTick(validation, duration: manifest.duration), validation == manifest.validation else { continue }
                let url = musicRoot.appendingPathComponent("Mocawave/MIDI/Proposals")
                    .appendingPathComponent(requestID).appendingPathComponent("versions")
                    .appendingPathComponent(version).appendingPathComponent("proposal.mid")
                matches.append(MidiProposal(requestID: requestID, version: version, part: part,
                                            midiURL: url, midiData: midi, noteCount: validation.notes,
                                            duration: validation.duration, channel: channel,
                                            reviewRange: request.rangeSeconds.map { $0[0]..<$0[1] }))
            }
        }
        return Task.isCancelled ? [] : matches
    }

    private static func relative(_ url: URL, to root: URL) -> [String]? {
        guard url.isFileURL, root.isFileURL else { return nil }
        let components = url.pathComponents, prefix = root.pathComponents
        guard components.starts(with: prefix), components.count > prefix.count else { return nil }
        let path = Array(components.dropFirst(prefix.count))
        return path.allSatisfy(Directory.validComponent) ? path : nil
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isDigest(_ text: String) -> Bool {
        text.utf8.count == 64 && text.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// The publisher writes sorted compact ASCII JSON with `version` last. Removing that exact
    /// suffix preserves Python's own number and Unicode encodings for the content hash.
    private static func versionMatches(_ data: Data, version: String) -> Bool {
        let suffix = Data(",\"version\":\"\(version)\"}".utf8)
        guard data.count > suffix.count, data.suffix(suffix.count) == suffix,
              JSONStructure.valid(data, compact: true),
              let metadata = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let validation = metadata["validation"] as? [String: Any],
              Set(validation.keys) == ["sha256", "part", "notes", "duration", "channel", "tempo", "ticks_per_beat"] else { return false }
        var content = Data(data.dropLast(suffix.count))
        content.append(125)
        return digest(content) == version
    }

    private static func withinTick(_ validation: Validation, duration: Double) -> Bool {
        let secondsPerTick = Double(validation.tempo) / (Double(validation.ticks_per_beat) * 1e6)
        return abs(validation.duration - duration) <= 1.01 * secondsPerTick
    }

    /// The fixed-tempo type-0 guide format from night/midi_validation.py. Validate the bytes that
    /// will be previewed, including channel, note pairing and timing, against the manifest.
    private static func validateMidi(_ data: Data, part: String, channel: Int) -> Validation? {
        let bytes = [UInt8](data)
        guard bytes.count >= 22, bytes[0..<12].elementsEqual([77, 84, 104, 100, 0, 0, 0, 6, 0, 0, 0, 1]),
              bytes[14..<18].elementsEqual([77, 84, 114, 107]) else { return nil }
        let resolution = Int(bytes[12]) << 8 | Int(bytes[13])
        let length = bytes[18..<22].reduce(0) { ($0 << 8) | Int($1) }
        guard (1...32767).contains(resolution), length == bytes.count - 22 else { return nil }
        var pos = 22, tick = 0, tempo = 0, notes = 0
        var running: UInt8 = 0
        var active: [UInt8: Int] = [:]
        var ended = false

        func variableLength() -> Int? {
            var value = 0
            for _ in 0..<4 {
                guard pos < bytes.count else { return nil }
                let byte = bytes[pos]
                pos += 1
                value = (value << 7) | Int(byte & 0x7F)
                if byte < 0x80 { return value }
            }
            return nil
        }
        while pos < bytes.count {
            if Task.isCancelled { return nil }
            guard let delta = variableLength(), pos < bytes.count else { return nil }
            tick += delta
            let status: UInt8
            if bytes[pos] >= 0x80 {
                status = bytes[pos]
                pos += 1
                if status != 0xFF { running = status }
            } else { status = running }
            if status == 0xFF {
                guard pos < bytes.count else { return nil }
                let type = bytes[pos]
                pos += 1
                guard let size = variableLength(), size <= bytes.count - pos else { return nil }
                switch type {
                case 0x51:
                    guard size == 3, tick == 0, tempo == 0 else { return nil }
                    tempo = Int(bytes[pos]) << 16 | Int(bytes[pos + 1]) << 8 | Int(bytes[pos + 2])
                    guard tempo > 0 else { return nil }
                case 0x2F:
                    guard size == 0, pos == bytes.count else { return nil }
                    ended = true
                case 0x01, 0x02, 0x03, 0x06: break
                case 0x58: guard size == 4 else { return nil }
                case 0x59:
                    guard size == 2, (-7...7).contains(Int(Int8(bitPattern: bytes[pos]))), bytes[pos + 1] <= 1 else { return nil }
                default: return nil
                }
                pos += size
            } else {
                let kind = status & 0xF0
                guard (kind == 0x80 || kind == 0x90), Int(status & 0x0F) == channel,
                      pos + 2 <= bytes.count else { return nil }
                let pitch = bytes[pos], velocity = bytes[pos + 1]
                pos += 2
                guard pitch <= 127, velocity <= 127 else { return nil }
                if kind == 0x90, velocity > 0 {
                    guard active[pitch] == nil else { return nil }
                    active[pitch] = tick
                    notes += 1
                } else {
                    guard let start = active.removeValue(forKey: pitch), start < tick else { return nil }
                }
            }
        }
        guard ended, tempo > 0, active.isEmpty else { return nil }
        let seconds = Double(tick) * (Double(tempo) / (Double(resolution) * 1e6))
        return Validation(sha256: digest(data), part: part, notes: notes, duration: seconds,
                          channel: channel, tempo: tempo, ticks_per_beat: resolution)
    }

    /// Walk directories by descriptor, refusing symlinks at every path component. A filename
    /// supplied by a manifest is never used to open a file.
    private final class Directory {
        let fd: Int32
        private init(_ fd: Int32) { self.fd = fd }
        deinit { close(fd) }

        static func validComponent(_ name: String) -> Bool {
            !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.utf8.contains(0)
        }

        static func absolute(_ url: URL, trusted: Bool) -> Directory? {
            guard url.isFileURL, url.pathComponents.first == "/" else { return nil }
            if trusted {
                let fd = open(url.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                return fd >= 0 ? Directory(fd) : nil
            }
            let fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            guard fd >= 0 else { return nil }
            return Directory(fd).directory(Array(url.pathComponents.dropFirst()))
        }

        func directory(_ names: [String]) -> Directory? {
            var current = self
            for name in names {
                guard Self.validComponent(name) else { return nil }
                let child = openat(current.fd, name, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard child >= 0 else { return nil }
                current = Directory(child)
            }
            return current
        }

        func names() -> [String] {
            let copy = dup(fd)
            guard copy >= 0 else { return [] }
            guard let stream = fdopendir(copy) else { close(copy); return [] }
            defer { closedir(stream) }
            var result: [String] = []
            while let entry = readdir(stream) {
                if Task.isCancelled { return [] }
                let name = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                    pointer.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) {
                        String(validatingUTF8: $0)
                    }
                }
                if let name, Self.validComponent(name) { result.append(name) }
            }
            return result
        }

        private func read<T>(_ names: [String], limit: Int? = nil,
                             _ consume: (FileHandle) throws -> T) -> T? {
            guard let name = names.last, Self.validComponent(name),
                  let parent = directory(Array(names.dropLast())) else { return nil }
            let descriptor = openat(parent.fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard descriptor >= 0 else { return nil }
            let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            var before = stat(), after = stat(), current = stat()
            guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG,
                  before.st_size >= 0, limit.map({ before.st_size > 0 && before.st_size <= $0 }) ?? true,
                  let result = try? consume(file), fstat(descriptor, &after) == 0,
                  fstatat(parent.fd, name, &current, AT_SYMLINK_NOFOLLOW) == 0,
                  current.st_dev == after.st_dev, current.st_ino == after.st_ino,
                  before.st_size == after.st_size,
                  before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                  before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
                  before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
                  before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else { return nil }
            return result
        }

        func data(_ names: [String], limit: Int) -> Data? {
            read(names, limit: limit) { file in
                let bytes = try file.read(upToCount: limit + 1) ?? Data()
                guard !bytes.isEmpty, bytes.count <= limit else { throw CocoaError(.fileReadCorruptFile) }
                return bytes
            }
        }

        func hash(_ names: [String]) -> String? {
            read(names) { file in
                var digest = SHA256()
                while let bytes = try file.read(upToCount: 1_048_576), !bytes.isEmpty {
                    if Task.isCancelled { throw CancellationError() }
                    digest.update(data: bytes)
                }
                return digest.finalize().map { String(format: "%02x", $0) }.joined()
            }
        }
    }

    /// JSONDecoder may accept repeated object keys. Scan the structure before decoding, rejecting
    /// duplicates (including escaped spellings) at every level, and noncompact manifest layouts.
    private struct JSONStructure {
        let bytes: [UInt8]
        let compact: Bool
        var position = 0

        static func valid(_ data: Data, compact: Bool = false) -> Bool {
            var parser = Self(bytes: Array(data), compact: compact)
            guard parser.value(depth: 0), parser.space() else { return false }
            return parser.position == parser.bytes.count
        }

        private var next: UInt8? { position < bytes.count ? bytes[position] : nil }

        private mutating func take(_ byte: UInt8) -> Bool {
            guard next == byte else { return false }
            position += 1
            return true
        }

        private mutating func space() -> Bool {
            while let byte = next, [9, 10, 13, 32].contains(byte) {
                if compact { return false }
                position += 1
            }
            return true
        }

        private mutating func string() -> String? {
            let start = position
            guard take(34) else { return nil }
            while let byte = next {
                position += 1
                if byte == 34 {
                    return try? JSONDecoder().decode(String.self, from: Data(bytes[start..<position]))
                }
                guard byte >= 32, !compact || byte < 128 else { return nil }
                if byte == 92 {
                    guard next != nil else { return nil }
                    position += 1
                }
            }
            return nil
        }

        private mutating func value(depth: Int) -> Bool {
            guard depth <= 64, space(), let byte = next else { return false }
            switch byte {
            case 123:
                position += 1
                guard space() else { return false }
                if take(125) { return true }
                var keys = Set<String>()
                var previous: String?
                repeat {
                    guard space(), let key = string(), keys.insert(key).inserted,
                          !compact || previous.map({ $0 < key }) ?? true,
                          space(), take(58), value(depth: depth + 1), space() else { return false }
                    previous = key
                } while take(44)
                return take(125)
            case 91:
                position += 1
                guard space() else { return false }
                if take(93) { return true }
                repeat {
                    guard value(depth: depth + 1), space() else { return false }
                } while take(44)
                return take(93)
            case 34: return string() != nil
            default:
                // JSONDecoder checks the literal's syntax and typed values after this structural pass.
                let start = position
                while let byte = next, ![9, 10, 13, 32, 44, 93, 125, 58].contains(byte) { position += 1 }
                return position > start
            }
        }
    }
}
