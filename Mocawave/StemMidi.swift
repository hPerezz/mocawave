import AppKit
import CryptoKit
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
        if api.midiBase != AgentAPI.studio, let set = Self.installed(sourcePath: sourcePath) { return set }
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

    /// Downloads every file of the result into a staging folder, then swaps it into place.
    private func install(key: String, manifest: MidiManifest, sourcePath: String,
                         progress: @Sendable @escaping (MidiState) async -> Void) async -> Result<MidiSet, MidiError> {
        let fm = FileManager.default
        let studio = api.midiBase == AgentAPI.studio
        var dir = Self.directory(for: sourcePath)
        if studio {
            guard manifest.version == 26, key.count == 64, key.allSatisfy({ $0.isHexDigit }),
                  manifest.source.path == URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().path,
                  manifest.files.contains(where: { $0.name == "dna.json" }) else {
                return .failure(.agent("Invalid Studio result"))
            }
            dir = Self.root.appendingPathComponent("Studio-26").appendingPathComponent(key)
                .appendingPathComponent(dir.lastPathComponent)
            if fm.fileExists(atPath: dir.appendingPathComponent("manifest.json").path),
               manifest.files.allSatisfy({ f in
                   guard !f.name.contains("/"), let bytes = f.bytes else { return false }
                   return (try? dir.appendingPathComponent(f.name).resourceValues(forKeys: [.fileSizeKey]).fileSize) == bytes
               }) { return .success(MidiSet(directory: dir, manifest: manifest)) }
        }
        let staging = dir.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).staging")
        do {
            try? fm.removeItem(at: staging)
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        } catch { return .failure(.disk(error.localizedDescription)) }
        let total = Double(max(manifest.files.reduce(0) { $0 + ($1.bytes ?? 1) }, 1))
        var done = 0.0
        await progress(.downloading(progress: 0))
        for file in manifest.files {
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
            local.source.path = sourcePath              // the app's own view of the file (same as the agent's)
            try StemManifest.encoder.encode(local).write(to: staging.appendingPathComponent("manifest.json"))
            if !studio { try? fm.removeItem(at: dir) }
            try fm.moveItem(at: staging, to: dir)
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
            .onDrag {
                guard let url = midiURL else { return NSItemProvider() }
                let provider = NSItemProvider(object: url as NSURL)
                provider.suggestedName = url.lastPathComponent
                return provider
            }
            .contextMenu {
                if let set = state.set {
                    Button("Show \(kind == .drums ? "Kit" : "Samples") in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([set.folder(for: kind.rawValue)])
                    }
                    Button("Show MIDI in Finder") { reveal() }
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
                    Circle().stroke(Color.white.opacity(0.2), lineWidth: 1.5)
                    Circle().trim(from: 0, to: max(0.05, state.displayProgress ?? 0.05))
                        .stroke(kind.color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 8, height: 8)
                Text(state.displayProgress.map { "\(Int(($0 * 100).rounded(.down)))%" } ?? "MIDI")
                    .monospacedDigit()
            }
            .foregroundColor(.white.opacity(0.85))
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
            Text("MIDI").foregroundColor(.white.opacity(hovered ? 0.95 : 0.6))
        }
    }

    private var background: Color {
        switch state {
        case .ready: return kind.color.opacity(hovered ? 1 : 0.85)
        case .queued, .working, .downloading: return Color.white.opacity(0.1)
        default: return Color.white.opacity(hovered ? 0.1 : 0.04)
        }
    }

    private var stroke: Color {
        if case .ready = state { return isViewing ? .white.opacity(0.9) : .clear }
        return Color.white.opacity(hovered ? 0.35 : 0.18)
    }

    private var help: String {
        switch state {
        case .ready(let set):
            let notes = set.manifest.parts[kind.rawValue]?.notes.map { "\($0) notes · " } ?? ""
            return "\(notes)\(Int(set.manifest.bpm.rounded())) BPM, quantized to 1/16 from bar 1. Click to see the notes; drag into Ableton (or Finder); right-click to show the files."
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

    private func reveal() {
        guard let url = midiURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
