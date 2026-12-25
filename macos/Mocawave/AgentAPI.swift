import Foundation

// The stems contract with the local dj-stack agent (docs/stems-contract.md), Foundation only, so the app
// (StemClient) and the command-line tool (MocawaveCLI) build the same requests and read the same answers.

/// `manifest.json`, written by whoever separated the track (agent today, Core ML later).
struct StemManifest: Codable, Equatable, Sendable {
    var version: Int
    var model: String
    var source: Source
    var sampleRate: Double?
    var created: String?
    var stems: [Entry]

    struct Source: Codable, Equatable, Sendable {
        var path: String?
        var size: Int?
        var duration: Double?
        var sha256: String?
    }

    struct Entry: Codable, Equatable, Sendable {
        var name: String
        var file: String
        var bytes: Int?
        var rmsDb: Double?
        var sha256: String?
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }()

    /// Short, human name of the model ("BS-Roformer", "Demucs 6s").
    var modelName: String {
        let lower = model.lowercased()
        if lower.contains("roformer") { return "BS-Roformer" }
        if lower.contains("htdemucs_6s") { return "Demucs 6s" }
        if lower.contains("demucs") { return "Demucs" }
        return (model as NSString).deletingPathExtension
    }
}

/// `manifest.json` of a MIDI result (midi-agent, docs in midi-agent/midi_agent.py): MIDI per part, drum kit
/// one-shots, top loops and bass samples, on the track's grid (tick 0 = bar 1).
struct MidiManifest: Codable, Equatable, Sendable {
    var version: Int
    var bpm: Double
    var tick0Seconds: Double
    var gridConstant: Bool?
    var source: Source
    var parts: [String: Part]
    var files: [File]

    struct Source: Codable, Equatable, Sendable {
        var path: String?
        var size: Int?
    }

    struct Part: Codable, Equatable, Sendable {
        var midi: String
        var notes: Int?
        var method: String?
        /// Drums: the note each tom rings at, by kind ("tom_bass", "tom_low", …; camel-cased by the decoder).
        var tomPitches: [String: TomPitch]?
    }

    struct TomPitch: Codable, Equatable, Sendable {
        var note: String          // most played, e.g. "F1"
        var hz: Double?
        var notes: [String: Int]?  // every note it plays ≥ 10 % of the time, with counts
    }

    /// GM drum key → the note that tom rings at ("F1", or "F1/G1" when it plays two), from the drums part.
    var tomNotes: [UInt8: String] {
        let gm: [String: UInt8] = ["tomBass": 41, "tom_bass": 41, "tomLow": 45, "tom_low": 45, "tomMid": 47,
                                   "tom_mid": 47, "tomHigh": 50, "tom_high": 50]
        var out: [UInt8: String] = [:]
        for (kind, pitch) in parts["drums"]?.tomPitches ?? [:] {
            guard let key = gm[kind] else { continue }
            let played = (pitch.notes ?? [:]).sorted { $0.value > $1.value }.map(\.key)
            out[key] = played.count > 1 ? played.prefix(2).joined(separator: "/") : pitch.note
        }
        return out
    }

    struct File: Codable, Equatable, Sendable {
        var name: String
        var kind: String          // midi · one_shot · loop · sample · …
        var part: String          // drums · bass
        var bytes: Int?
    }

    /// The parts a MIDI result covers, as stem names ("drums", "bass").
    static let parts = ["drums", "bass"]
}

/// Where one track's MIDI stands on the midi agent.
enum AgentMidiStatus: Equatable, Sendable {
    case queued(key: String?, position: Int)
    case running(key: String?, progress: Double, eta: Double?, stage: String)
    case ready(key: String, manifest: MidiManifest)
    case unknown
    /// The stems agent hasn't separated this file yet (MIDI is made from the stems).
    case needsStems
    case error(String)
}

/// Where one track stands on the agent. Transport problems (agent not running) are the caller's to map.
enum AgentStemStatus: Equatable, Sendable {
    case queued(key: String?, position: Int)
    case running(key: String?, progress: Double, eta: Double?, stage: String)
    case ready(key: String, manifest: StemManifest)
    /// The agent doesn't know this file (never asked, or it restarted and forgot the job).
    case unknown
    case error(String)
}

/// Requests and responses of the agent's stems API. No state, no networking: callers send the requests.
struct AgentAPI: Sendable {
    static let defaultBase = URL(string: "http://127.0.0.1:47321")!
    /// Stem names in lane order (top → bottom), as the agent writes them.
    static let stemNames = ["vocals", "drums", "bass", "guitar", "piano", "other"]
    /// Separator models the agent accepts (`roformer` = BS-Roformer-SW, best · `demucs6s` = faster).
    static let models = ["roformer", "demucs6s"]
    /// Below this whole-file RMS a stem is practically silent (piano on a techno track): the UI collapses it.
    static let silentThresholdDB = -45.0

    var base: URL = AgentAPI.defaultBase
    /// The MIDI agent (a sibling service: drums/bass MIDI, kit and samples from the stems).
    static let defaultMidiBase = URL(string: "http://127.0.0.1:47322")!
    var midiBase: URL = AgentAPI.defaultMidiBase
    var studioTempo: Double?
    /// Moca answers like the programs that make stems and MIDI, with what somebody already made of the same audio.
    var fromCloud = false
    /// Drums, bass and vocals at one tempo, the kind Studio makes, whoever made it.
    var isStudioMidi: Bool { midiBase == Self.studio || (fromCloud && studioTempo != nil) }
    nonisolated static let studio = URL(string: "http://127.0.0.1:47323")!

    #if MOCA_LIVE_DEV
    nonisolated static func isStudioPath(_ path: String) -> Bool {
        guard let music = FileManager.default.urls(for: .musicDirectory, in: .userDomainMask).first else {
            return false
        }
        return path.hasPrefix(music.resolvingSymlinksInPath().path + "/")
    }

    enum StudioHealth: Equatable, Sendable {
        case ready, absent, occupied
    }

    private final class StudioHealthDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                   willPerformHTTPRedirection response: HTTPURLResponse,
                                   newRequest request: URLRequest,
                                   completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    nonisolated static func studioHealth() async -> StudioHealth {
        let request = URLRequest(url: studio.appendingPathComponent("health"),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 1)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 1
        configuration.timeoutIntervalForResource = 1
        let session = URLSession(configuration: configuration, delegate: StudioHealthDelegate(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (bytes, response) = try await session.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let data = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any],
                  data["service"] as? String == "mocawave-studio-v1" else { return .occupied }
            return .ready
        } catch let error as URLError where error.code == .cannotConnectToHost {
            return .absent
        } catch {
            return .occupied
        }
    }
    #endif

    static func availableStudio(for path: String) async -> Bool {
        #if MOCA_LIVE_DEV
        guard isStudioPath(path) else { return false }
        return await studioHealth() == .ready
        #else
        return false
        #endif
    }

    private func client(_ request: URLRequest) -> URLRequest {
        var copy = request
        if fromCloud {
            copy.setValue("1", forHTTPHeaderField: "X-Mocawave")
        } else if copy.url?.host == Self.studio.host && copy.url?.port == Self.studio.port {
            copy.setValue("studio-v1", forHTTPHeaderField: "X-Mocawave")
        }
        return copy
    }

    /// `POST /stems {path, model}`: enqueue (or return the cached result / the job already running).
    func separate(path: String, model: String = "roformer") -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("stems"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: ["path": path, "model": model])
        return client(request)
    }

    /// `GET /stems?path=…`: same answer as `separate`, without ever enqueueing.
    func status(path: String) -> URLRequest {
        client(URLRequest(url: url("stems", ["path": path])))
    }

    /// `GET /stems/file?key=…&name=…`: one finished stem (audio/flac).
    func stemFile(key: String, name: String) -> URLRequest {
        client(URLRequest(url: url("stems/file", ["key": key, "name": name])))
    }

    /// `POST /midi {path}`: make the MIDI (or return it / the job already queued or running).
    func makeMidi(path: String) -> URLRequest {
        var request = URLRequest(url: midiBase.appendingPathComponent("midi"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["path": path]
        if let studioTempo, midiBase == Self.studio { body["bpm"] = studioTempo }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return client(request)
    }

    /// `GET /midi?path=…`: same answer as `makeMidi`, never enqueues.
    func midiStatus(path: String) -> URLRequest {
        if let studioTempo, isStudioMidi {
            return client(URLRequest(url: url("midi", ["path": path, "bpm": String(studioTempo)], base: midiBase)))
        }
        return client(URLRequest(url: url("midi", ["path": path], base: midiBase)))
    }

    /// `GET /midi/file?key=…&name=…`: one file listed in that result's manifest.
    func midiFile(key: String, name: String) -> URLRequest {
        client(URLRequest(url: url("midi/file", ["key": key, "name": name], base: midiBase)))
    }

    var midiHealth: URLRequest { URLRequest(url: midiBase.appendingPathComponent("health")) }

    /// `GET /health` → `{ok, queue}`.
    var health: URLRequest { URLRequest(url: base.appendingPathComponent("health")) }

    private func url(_ path: String, _ query: KeyValuePairs<String, String>, base: URL? = nil) -> URL {
        var components = URLComponents(url: (base ?? self.base).appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        // URLComponents leaves "+" alone, but the agent (Python parse_qs) reads it as a space: "A+B.mp3" would
        // never be found. Encode it.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    // MARK: Responses

    struct Envelope: Decodable {
        var status: String?
        var key: String?
        var position: Int?
        var progress: Double?
        var eta: Double?
        var stage: String?
        var manifest: StemManifest?
        var error: String?
    }

    struct Health: Decodable, Sendable {
        var ok: Bool
        var queue: Int?
    }

    /// Body of a `/midi` answer (200 ready · 202 queued/running · 404 unknown · 409 needs_stems · 400/500 error).
    static func decodeMidiStatus(_ data: Data) -> AgentMidiStatus {
        struct Envelope: Decodable {
            var status: String?
            var key: String?
            var position: Int?
            var progress: Double?
            var eta: Double?
            var stage: String?
            var manifest: MidiManifest?
            var error: String?
        }
        guard let e = try? StemManifest.decoder.decode(Envelope.self, from: data) else {
            return .error("unreadable response")
        }
        switch e.status {
        case "ready":
            guard let key = e.key, let manifest = e.manifest else { return .error("empty response") }
            return .ready(key: key, manifest: manifest)
        case "queued": return .queued(key: e.key, position: e.position ?? 1)
        case "running": return .running(key: e.key, progress: e.progress ?? 0, eta: e.eta, stage: e.stage ?? "working")
        case "unknown": return .unknown
        case "needs_stems": return .needsStems
        default: return .error(e.error ?? e.status ?? "unexpected response")
        }
    }

    /// Body of a `/stems` answer (any HTTP code: 200 ready · 202 queued/running · 404 unknown · 400/500 error).
    static func decodeStatus(_ data: Data) -> AgentStemStatus {
        guard let e = try? StemManifest.decoder.decode(Envelope.self, from: data) else {
            return .error("unreadable response")
        }
        switch e.status {
        case "ready":
            guard let key = e.key, let manifest = e.manifest else { return .error("empty response") }
            return .ready(key: key, manifest: manifest)
        case "queued":
            return .queued(key: e.key, position: e.position ?? 1)
        case "running":
            return .running(key: e.key, progress: e.progress ?? 0, eta: e.eta, stage: e.stage ?? "separating")
        case "unknown":
            return .unknown
        default:   // "error", or a 400 like {"error": "path must be an existing file"} (no status)
            return .error(e.error ?? e.status ?? "unexpected response")
        }
    }
}
