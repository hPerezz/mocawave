import Foundation

// mocawave: command-line access to what the Mocawave app does, for scripts and other agents.
// Stems go through the same local dj-stack agent and the same requests as the app (AgentAPI), so a track
// separated here opens with its stems ready in Mocawave, and the other way round.

let version = "0.1.0"

let usage = """
mocawave \(version): Mocawave from the command line (stems via the local dj-stack agent)

USAGE
  mocawave stems split  <file>... [--model roformer|demucs6s]   queue separations, return at once
  mocawave stems status <file>...                               queued | running | ready | error | unknown
  mocawave stems get    <file>... --out DIR [--stems vocals,drums] [--skip-silent] [--force]
                                                                copy finished stems to DIR/<track>/<stem>.flac
  mocawave engine status | start                                is the agent up · start it (LaunchAgent)
  mocawave midi make   <file>...                                drums + bass MIDI from the stems (midi agent)
  mocawave midi status <file>...                                queued | running | ready | needs_stems | unknown
  mocawave midi get    <file>... --out DIR                      DIR/<track>/: drums.mid, bass.mid, drums_kit/,
                                                                loops/, bass_samples/, manifest.json

OPTIONS
  --json / --human   output format (default: JSON when piped, a table on a terminal)
  --agent URL        agent address (default $MOCAWAVE_AGENT or \(AgentAPI.defaultBase.absoluteString))
  --midi-agent URL   midi agent address (default $MOCAWAVE_MIDI_AGENT or \(AgentAPI.defaultMidiBase.absoluteString))

OUTPUT
  JSON: an array with one object per file, in argument order (engine: one object).
  Exit codes: 0 ok · 1 usage · 2 agent offline · 3 some files not ready / failed

EXAMPLE (20 tracks)
  mocawave stems split ~/Music/set/*.flac
  mocawave stems status ~/Music/set/*.flac          # poll until every status is "ready"
  mocawave stems get ~/Music/set/*.flac --out ./stems --skip-silent
"""

// MARK: - Arguments

struct Options {
    var json = isatty(STDOUT_FILENO) == 0
    var agent = ProcessInfo.processInfo.environment["MOCAWAVE_AGENT"].flatMap(URL.init(string:)) ?? AgentAPI.defaultBase
    var midiAgent = ProcessInfo.processInfo.environment["MOCAWAVE_MIDI_AGENT"].flatMap(URL.init(string:)) ?? AgentAPI.defaultMidiBase
    var model = "roformer"
    var out: String?
    var stems: [String]?
    var skipSilent = false
    var force = false
    var positional: [String] = []
}

enum ExitCode: Int32 {
    case ok = 0, usage = 1, offline = 2, partial = 3
}

func fail(_ message: String, _ code: ExitCode = .usage) -> Never {
    FileHandle.standardError.write(Data("mocawave: \(message)\n".utf8))
    exit(code.rawValue)
}

func parse(_ args: [String]) -> Options {
    var o = Options()
    var i = 0
    func value(_ flag: String) -> String {
        i += 1
        guard i < args.count else { fail("\(flag) needs a value") }
        return args[i]
    }
    while i < args.count {
        let a = args[i]
        switch a {
        case "--json": o.json = true
        case "--human": o.json = false
        case "--midi-agent":
            guard let url = URL(string: value(a)), url.scheme != nil else { fail("--midi-agent must be a URL") }
            o.midiAgent = url
        case "--agent":
            guard let url = URL(string: value(a)), url.scheme != nil else { fail("--agent must be a URL") }
            o.agent = url
        case "--model":
            o.model = value(a)
            guard AgentAPI.models.contains(o.model) else { fail("--model must be one of: \(AgentAPI.models.joined(separator: ", "))") }
        case "--out": o.out = value(a)
        case "--stems":
            let names = value(a).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            let bad = names.filter { !AgentAPI.stemNames.contains($0) }
            guard bad.isEmpty, !names.isEmpty else { fail("--stems takes \(AgentAPI.stemNames.joined(separator: ","))") }
            o.stems = names
        case "--skip-silent": o.skipSilent = true
        case "--force": o.force = true
        case "-h", "--help": print(usage); exit(0)
        case "--version": print(version); exit(0)
        default:
            if a.hasPrefix("--") { fail("unknown option \(a) (see mocawave --help)") }
            o.positional.append(a)
        }
        i += 1
    }
    return o
}

// MARK: - Reports

struct StemFile: Encodable {
    var name: String
    var file: String
    var bytes: Int?
    var rmsDb: Double?
    var silent: Bool
}

/// One line of output per file.
struct TrackReport: Encodable {
    var path: String
    var status: String
    var key: String?
    var position: Int?
    var progress: Double?
    var eta: Double?
    var stage: String?
    var model: String?
    var error: String?
    var dir: String?
    var stems: [StemFile]?
    var skipped: [String]?

    init(path: String, _ status: AgentStemStatus) {
        self.path = path
        switch status {
        case .queued(let key, let position):
            self.status = "queued"; self.key = key; self.position = position
        case .running(let key, let progress, let eta, let stage):
            self.status = "running"; self.key = key; self.progress = progress; self.eta = eta; self.stage = stage
        case .ready(let key, let manifest):
            self.status = "ready"; self.key = key; model = manifest.model
        case .unknown:
            self.status = "unknown"
        case .error(let message):
            self.status = "error"; error = message
        }
    }

    init(path: String, error: String) {
        self.path = path
        status = "error"
        self.error = error
    }

    var isReady: Bool { status == "ready" }
    var isError: Bool { status == "error" }

    var humanLine: String {
        let name = (path as NSString).lastPathComponent
        let detail: String
        switch status {
        case "queued": detail = "#\(position ?? 0) in queue"
        case "running":
            let pct = Int(((progress ?? 0) * 100).rounded(.down))
            detail = "\(pct)% \(stage ?? "")" + (eta.map { " · eta \(Int($0) / 60):" + String(format: "%02d", Int($0) % 60) } ?? "")
        case "ready":
            if let stems, let dir {
                detail = "\(stems.count) stems → \(dir)" + ((skipped ?? []).isEmpty ? "" : " (skipped \(skipped!.joined(separator: ",")))")
            } else {
                detail = model.map { "\($0)" } ?? ""
            }
        case "error": detail = error ?? ""
        default: detail = "not separated (mocawave stems split)"
        }
        return "\(status.padding(toLength: 8, withPad: " ", startingAt: 0)) \(name)  \(detail)"
    }
}

func emit<T: Encodable>(_ value: T, human: () -> String, json: Bool) {
    if json {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(value), let text = String(data: data, encoding: .utf8) { print(text) }
    } else {
        print(human())
    }
}

/// Absolute, standardized path of an argument, or nil when the file isn't there.
func trackPath(_ arg: String) -> String? {
    let path = URL(fileURLWithPath: (arg as NSString).expandingTildeInPath).standardizedFileURL.path
    var isDir: ObjCBool = false
    return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue ? path : nil
}

// MARK: - Commands

/// split / status: one request per file, in order; stops at the first sign the agent is down.
func stemsQuery(_ o: Options, enqueue: Bool) async -> ExitCode {
    guard !o.positional.isEmpty else { fail("give one or more audio files") }
    let client = AgentClient(base: o.agent)
    var reports: [TrackReport] = []
    for arg in o.positional {
        guard let path = trackPath(arg) else { reports.append(TrackReport(path: arg, error: "file not found")); continue }
        do {
            let status = enqueue ? try await client.separate(path: path, model: o.model) : try await client.status(path: path)
            reports.append(TrackReport(path: path, status))
        } catch let failure as AgentClient.Failure {
            if case .offline = failure { fail(failure.description, .offline) }
            reports.append(TrackReport(path: path, error: failure.description))
        } catch {
            reports.append(TrackReport(path: path, error: error.localizedDescription))
        }
    }
    emit(reports, human: { reports.map(\.humanLine).joined(separator: "\n") }, json: o.json)
    return enqueue && reports.contains(where: \.isError) ? .partial : .ok
}

/// get: copies finished stems out of the agent's cache. Files that aren't ready are reported, not waited for.
func stemsGet(_ o: Options) async -> ExitCode {
    guard !o.positional.isEmpty else { fail("give one or more audio files") }
    guard let outArg = o.out else { fail("stems get needs --out DIR") }
    let outDir = URL(fileURLWithPath: (outArg as NSString).expandingTildeInPath).standardizedFileURL
    let fm = FileManager.default
    do { try fm.createDirectory(at: outDir, withIntermediateDirectories: true) } catch {
        fail("can't create \(outDir.path): \(error.localizedDescription)")
    }
    let client = AgentClient(base: o.agent)
    var reports: [TrackReport] = []
    for arg in o.positional {
        guard let path = trackPath(arg) else { reports.append(TrackReport(path: arg, error: "file not found")); continue }
        do {
            let status = try await client.status(path: path)
            var report = TrackReport(path: path, status)
            guard case .ready(let key, let manifest) = status else { reports.append(report); continue }
            let dir = trackFolder(for: path, key: key, in: outDir)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            var files: [StemFile] = []
            var skipped: [String] = []
            let wanted = o.stems ?? AgentAPI.stemNames
            for name in AgentAPI.stemNames where wanted.contains(name) {
                guard let entry = manifest.stems.first(where: { $0.name == name }) else { continue }
                let silent = (entry.rmsDb ?? 0) < AgentAPI.silentThresholdDB
                if silent && o.skipSilent { skipped.append(name); continue }
                let dest = dir.appendingPathComponent("\(name).flac")
                let have = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? nil
                var bytes = have
                if o.force || have == nil || (entry.bytes != nil && have != entry.bytes) {
                    bytes = try await client.download(key: key, name: name, to: dest)
                }
                files.append(StemFile(name: name, file: dest.path, bytes: bytes, rmsDb: entry.rmsDb, silent: silent))
            }
            try StemManifest.encoder.encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
            report.dir = dir.path
            report.stems = files
            report.skipped = skipped.isEmpty ? nil : skipped
            reports.append(report)
        } catch let failure as AgentClient.Failure {
            if case .offline = failure { fail(failure.description, .offline) }
            reports.append(TrackReport(path: path, error: failure.description))
        } catch {
            reports.append(TrackReport(path: path, error: error.localizedDescription))
        }
    }
    emit(reports, human: { reports.map(\.humanLine).joined(separator: "\n") }, json: o.json)
    return reports.allSatisfy(\.isReady) ? .ok : .partial
}

/// `<out>/<file name without extension>/`; when two different tracks share a name, the second gets the key.
func trackFolder(for path: String, key: String, in out: URL) -> URL {
    let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    let plain = out.appendingPathComponent(name, isDirectory: true)
    let manifestURL = plain.appendingPathComponent("manifest.json")
    guard let data = try? Data(contentsOf: manifestURL),
          let existing = try? StemManifest.decoder.decode(StemManifest.self, from: data),
          let existingPath = existing.source.path,
          URL(fileURLWithPath: existingPath).standardizedFileURL.resolvingSymlinksInPath().path
            != URL(fileURLWithPath: path).resolvingSymlinksInPath().path
    else { return plain }
    return out.appendingPathComponent("\(name) [\(key.prefix(8))]", isDirectory: true)
}

// MARK: - MIDI

struct MidiReport: Encodable {
    var path: String
    var status: String
    var key: String?
    var position: Int?
    var progress: Double?
    var eta: Double?
    var stage: String?
    var error: String?
    var bpm: Double?
    var tick0Seconds: Double?
    var dir: String?
    var midi: [String: String]?
    var files: Int?

    init(path: String, _ status: AgentMidiStatus) {
        self.path = path
        switch status {
        case .queued(let key, let position): self.status = "queued"; self.key = key; self.position = position
        case .running(let key, let p, let eta, let stage):
            self.status = "running"; self.key = key; progress = p; self.eta = eta; self.stage = stage
        case .ready(let key, let m):
            self.status = "ready"; self.key = key; bpm = m.bpm; tick0Seconds = m.tick0Seconds; files = m.files.count
        case .unknown: self.status = "unknown"
        case .needsStems: self.status = "needs_stems"; error = "separate the stems first (mocawave stems split)"
        case .error(let message): self.status = "error"; error = message
        }
    }

    init(path: String, error: String) { self.path = path; status = "error"; self.error = error }

    var humanLine: String {
        let name = (path as NSString).lastPathComponent
        let detail: String
        switch status {
        case "queued": detail = "#\(position ?? 0) in queue"
        case "running": detail = "\(Int(((progress ?? 0) * 100).rounded(.down)))% \(stage ?? "")" + (eta.map { " · eta \(Int($0))s" } ?? "")
        case "ready": detail = dir.map { "→ \($0)" } ?? "\(files ?? 0) files · \(Int((bpm ?? 0).rounded())) BPM"
        case "error", "needs_stems": detail = error ?? ""
        default: detail = "not made (mocawave midi make)"
        }
        return "\(status.padding(toLength: 11, withPad: " ", startingAt: 0)) \(name)  \(detail)"
    }
}

func midiQuery(_ o: Options, enqueue: Bool) async -> ExitCode {
    guard !o.positional.isEmpty else { fail("give one or more audio files") }
    let client = AgentClient(base: o.agent, midiBase: o.midiAgent)
    var reports: [MidiReport] = []
    for arg in o.positional {
        guard let path = trackPath(arg) else { reports.append(MidiReport(path: arg, error: "file not found")); continue }
        do {
            reports.append(MidiReport(path: path, enqueue ? try await client.makeMidi(path: path) : try await client.midiStatus(path: path)))
        } catch let failure as AgentClient.Failure {
            if case .offline = failure { fail(failure.description, .offline) }
            reports.append(MidiReport(path: path, error: failure.description))
        } catch {
            reports.append(MidiReport(path: path, error: error.localizedDescription))
        }
    }
    emit(reports, human: { reports.map(\.humanLine).joined(separator: "\n") }, json: o.json)
    return reports.contains { $0.status == "error" || $0.status == "needs_stems" } && enqueue ? .partial : .ok
}

func midiGet(_ o: Options) async -> ExitCode {
    guard !o.positional.isEmpty else { fail("give one or more audio files") }
    guard let outArg = o.out else { fail("midi get needs --out DIR") }
    let outDir = URL(fileURLWithPath: (outArg as NSString).expandingTildeInPath).standardizedFileURL
    let fm = FileManager.default
    let client = AgentClient(base: o.agent, midiBase: o.midiAgent)
    var reports: [MidiReport] = []
    for arg in o.positional {
        guard let path = trackPath(arg) else { reports.append(MidiReport(path: arg, error: "file not found")); continue }
        do {
            let status = try await client.midiStatus(path: path)
            var report = MidiReport(path: path, status)
            guard case .ready(let key, let manifest) = status else { reports.append(report); continue }
            let dir = outDir.appendingPathComponent(((path as NSString).lastPathComponent as NSString).deletingPathExtension, isDirectory: true)
            for file in manifest.files where !file.name.contains("..") {
                let dest = dir.appendingPathComponent(file.name)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                let have = (try? fm.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? nil
                if o.force || have == nil || (file.bytes != nil && have != file.bytes) {
                    try await client.downloadMidi(key: key, name: file.name, to: dest)
                }
            }
            try StemManifest.encoder.encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
            report.dir = dir.path
            report.midi = Dictionary(uniqueKeysWithValues: manifest.parts.map { ($0.key, dir.appendingPathComponent($0.value.midi).path) })
            reports.append(report)
        } catch let failure as AgentClient.Failure {
            if case .offline = failure { fail(failure.description, .offline) }
            reports.append(MidiReport(path: path, error: failure.description))
        } catch {
            reports.append(MidiReport(path: path, error: error.localizedDescription))
        }
    }
    emit(reports, human: { reports.map(\.humanLine).joined(separator: "\n") }, json: o.json)
    return reports.allSatisfy { $0.status == "ready" } ? .ok : .partial
}

struct EngineReport: Encodable {
    var running: Bool
    var agent: String
    var started: Bool?
    var error: String?
}

func engine(_ o: Options) async -> ExitCode {
    let client = AgentClient(base: o.agent)
    let action = o.positional.first ?? "status"
    var report = EngineReport(running: await client.health() != nil, agent: o.agent.absoluteString)
    func show() {
        emit(report, human: {
            report.running ? "running  \(report.agent)" + (report.started == true ? " (started)" : "")
                           : "offline  \(report.agent)" + (report.error.map { ": \($0)" } ?? "")
        }, json: o.json)
    }
    switch action {
    case "status":
        show()
        return report.running ? .ok : .offline
    case "start":
        if report.running { show(); return .ok }
        // Not sandboxed: kick the LaunchAgent directly (the app goes through the helper URL instead).
        let launchctl = Process()
        launchctl.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        launchctl.arguments = ["kickstart", "gui/\(getuid())/wave.mocawave.agent"]
        launchctl.standardOutput = FileHandle.nullDevice
        launchctl.standardError = FileHandle.nullDevice
        do { try launchctl.run(); launchctl.waitUntilExit() } catch {}
        guard launchctl.terminationStatus == 0 else {
            report.error = "LaunchAgent wave.mocawave.agent not installed (run tools/install-mocawave-agent.sh in music-tech)"
            show()
            return .offline
        }
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if await client.health() != nil { report.running = true; report.started = true; break }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        if !report.running { report.error = "started, but it didn't answer within 30 s (see dj-stack/agent/agent.log)" }
        show()
        return report.running ? .ok : .offline
    default:
        fail("engine takes status or start")
    }
}

// MARK: - Main

var args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first else { print(usage); exit(ExitCode.usage.rawValue) }
args.removeFirst()

let code: ExitCode
switch command {
case "stems":
    guard let sub = args.first else { fail("stems takes split, status or get") }
    let options = parse(Array(args.dropFirst()))
    switch sub {
    case "split": code = await stemsQuery(options, enqueue: true)
    case "status": code = await stemsQuery(options, enqueue: false)
    case "get": code = await stemsGet(options)
    default: fail("stems takes split, status or get")
    }
case "engine":
    code = await engine(parse(args))
case "midi":
    guard let sub = args.first else { fail("midi takes make, status or get") }
    let options = parse(Array(args.dropFirst()))
    switch sub {
    case "make": code = await midiQuery(options, enqueue: true)
    case "status": code = await midiQuery(options, enqueue: false)
    case "get": code = await midiGet(options)
    default: fail("midi takes make, status or get")
    }
case "-h", "--help", "help":
    print(usage); code = .ok
case "--version":
    print(version); code = .ok
default:
    fail("unknown command \(command) (see mocawave --help)")
}
exit(code.rawValue)
