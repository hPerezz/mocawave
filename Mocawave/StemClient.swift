import Foundation

/// Asks the local dj-stack agent to separate a track, follows its progress, then copies the stems into the
/// app's `StemStore`. Contract: `docs/stems-contract.md`. Dev builds only (`FeatureFlags.trackInfo`), like labels.
actor StemClient {
    static let shared = StemClient()

    let api: AgentAPI
    private let session: URLSession

    init(base: URL = AgentAPI.defaultBase, session: URLSession? = nil) {
        self.init(api: AgentAPI(base: base), session: session)
    }

    /// What anybody on the list already separated from the same audio. It only finds: it never separates.
    static var cloud: StemClient { StemClient(api: .cloud()) }

    init(api: AgentAPI, session: URLSession? = nil) {
        self.api = api
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 10
        config.timeoutIntervalForResource = 600
        config.waitsForConnectivity = false
        self.session = session ?? URLSession(configuration: config)
    }

    enum Step: Equatable {
        case state(StemsState)
        case ready(key: String, manifest: StemManifest)
    }

    /// Separates `url` (or finds it cached on the agent), reporting progress, and installs the result.
    /// `agentPath`: the file the agent reads when it differs from `url` (decoded copies: the original).
    func separate(_ url: URL, agentPath: String? = nil, model: String = "roformer", store: StemStore = .shared,
                  progress: @Sendable @escaping (StemsState) async -> Void) async -> Result<StemSet, StemError> {
        let post = api.separate(path: agentPath ?? url.path, model: model)
        let poll = api.status(path: agentPath ?? url.path)

        let studio = api.base == AgentAPI.studio
        guard !Task.isCancelled else { return .failure(.cancelled) }
        // An explicit click may retry a failed job; the agent deduplicates active jobs.
        var step = await send(post)
        let deadline = Date().addingTimeInterval(30 * 60)
        while !Task.isCancelled, Date() < deadline {
            switch step {
            case .ready(let key, let manifest):
                return await download(key: key, manifest: manifest, for: url, source: agentPath ?? url.path, store: store, progress: progress)
            case .state(.offline):
                return .failure(.offline)
            case .state(.failed(let message)):
                return .failure(.agent(message))
            case .state(.idle):
                if studio { return .failure(.agent("Studio lost the job. Click to retry.")) }
                await progress(.queued(position: 0))
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return .failure(.cancelled) }
                step = await send(post)
            case .state(let state):
                await progress(state)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                step = await send(poll)
            }
        }
        return .failure(Task.isCancelled ? .cancelled : .agent("timed out"))
    }

    /// Opening a track is read-only for every service. The cloud comes first when the artist uses it, then the Studio result
    /// and keep the legacy lookup for older caches and offline Studio sessions.
    static func restore(_ url: URL, agentPath: String, store: StemStore = .shared,
                        progress: @Sendable @escaping (StemsState) async -> Void) async -> StemSet? {
        guard !Task.isCancelled else { return nil }
        if DJSetAgent.usesCloud, let set = await cloud.existing(url, agentPath: agentPath, store: store, progress: progress) {
            return set
        }
        guard !Task.isCancelled else { return nil }
        if await AgentAPI.availableStudio(for: agentPath), !Task.isCancelled,
           let set = await StemClient(base: AgentAPI.studio).existing(
               url, agentPath: agentPath, store: store, progress: progress) {
            return set
        }
        guard !Task.isCancelled else { return nil }
        return await shared.existing(url, agentPath: agentPath, store: store, progress: progress)
    }

    static func validStudioManifest(_ m: StemManifest, source: URL) -> Bool {
        let resolved = source.resolvingSymlinksInPath()
        guard m.source.path == resolved.path,
              let size = try? resolved.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              m.source.size == size, m.stems.count == AgentAPI.stemNames.count,
              Set(m.stems.map(\.name)) == Set(AgentAPI.stemNames) else { return false }
        return m.stems.allSatisfy { $0.file == $0.name + ".flac" && ($0.bytes ?? 0) > 0 }
    }

    /// Quiet check when a track opens and the app cache misses: does the agent already have it separated
    /// (seeded from dj-stack/stems/out, or separated earlier)? GET only — never enqueues a separation. When it
    /// is ready, downloads and installs it (progress as `.downloading`); otherwise nil and the drawer keeps
    /// offering the button.
    func existing(_ url: URL, agentPath: String? = nil, store: StemStore = .shared,
                  progress: @Sendable @escaping (StemsState) async -> Void) async -> StemSet? {
        let poll = api.status(path: agentPath ?? url.path)
        var step = await send(poll)
        if api.base == AgentAPI.studio {
            let deadline = Date().addingTimeInterval(30 * 60)
            while !Task.isCancelled, Date() < deadline {
                guard case .state(let state) = step, state.isWorking else { break }
                await progress(state)
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return nil }
                step = await send(poll)
            }
        }
        guard case .ready(let key, let manifest) = step, !Task.isCancelled else {
            return nil
        }
        if case .success(let set) = await download(key: key, manifest: manifest, for: url, source: agentPath ?? url.path, store: store, progress: progress) {
            return set
        }
        return nil
    }

    private func send(_ request: URLRequest, retried: Bool = false) async -> Step {
        do {
            let (data, _) = try await session.data(for: request)
            return Self.decode(data)
        } catch let error as URLError where error.code == .networkConnectionLost && !retried && (api.base != AgentAPI.studio || request.httpMethod != "POST") {
            return await send(request, retried: true)
        } catch let error as URLError where [.cannotConnectToHost, .cannotFindHost].contains(error.code) {
            return .state(.offline)
        } catch let error as URLError where [.timedOut, .networkConnectionLost].contains(error.code) {
            return .state(.queued(position: 0))      // up but busy
        } catch {
            return .state(.failed(error.localizedDescription))
        }
    }

    /// The agent's answer (AgentAPI) as the drawer's state.
    static func decode(_ data: Data) -> Step {
        switch AgentAPI.decodeStatus(data) {
        case .ready(let key, let manifest): return .ready(key: key, manifest: manifest)
        case .queued(_, let position): return .state(.queued(position: position))
        case .running(_, let progress, let eta, let stage): return .state(.separating(progress: progress, eta: eta, stage: stage))
        case .unknown: return .state(.idle)
        case .error(let message): return .state(.failed(message))
        }
    }

    /// Downloads every stem into a staging folder, then installs it in one move.
    private func download(key: String, manifest: StemManifest, for url: URL, source: String, store: StemStore,
                          progress: @Sendable @escaping (StemsState) async -> Void) async -> Result<StemSet, StemError> {
        guard !Task.isCancelled else { return .failure(.cancelled) }
        if api.base == AgentAPI.studio || api.fromCloud, !Self.validStudioManifest(manifest, source: URL(fileURLWithPath: source)) {
            return .failure(.agent("Studio returned an incomplete or mismatched stem set"))
        }
        let staging: URL
        do { staging = try await store.makeStaging() } catch { return .failure(.disk(error.localizedDescription)) }
        let total = Double(max(manifest.stems.reduce(0) { $0 + ($1.bytes ?? 1) }, 1))
        var done = 0.0
        await progress(.downloading(progress: 0))
        for entry in manifest.stems {
            if Task.isCancelled {
                try? FileManager.default.removeItem(at: staging)
                return .failure(.cancelled)
            }
            guard StemKind(rawValue: entry.name) != nil, !entry.file.contains("/") else { continue }
            do {
                let (temp, response) = try await session.download(for: api.stemFile(key: key, name: entry.name))
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    try? FileManager.default.removeItem(at: staging)
                    return .failure(.agent("missing stem \(entry.name)"))
                }
                try FileManager.default.moveItem(at: temp, to: staging.appendingPathComponent(entry.file))
            } catch {
                try? FileManager.default.removeItem(at: staging)
                return .failure(Task.isCancelled ? .cancelled : .agent(error.localizedDescription))
            }
            done += Double(entry.bytes ?? 1)
            await progress(.downloading(progress: done / total))
        }
        do {
            try Task.checkCancellation()
            let data = try StemManifest.encoder.encode(manifest)
            try data.write(to: staging.appendingPathComponent("manifest.json"))
            return .success(try await store.install(staging: staging, for: url))
        } catch {
            try? FileManager.default.removeItem(at: staging)
            return .failure(Task.isCancelled ? .cancelled : .disk(error.localizedDescription))
        }
    }
}

extension AgentAPI {
    static func cloud(tempo: Double? = nil) -> AgentAPI {
        AgentAPI(base: DJSetAgent.base, midiBase: DJSetAgent.base, studioTempo: tempo, fromCloud: true)
    }
}

enum StemError: Error, Equatable {
    case offline
    case cancelled
    case agent(String)
    case disk(String)

    var message: String {
        switch self {
        case .offline: return "Stems agent offline"
        case .cancelled: return "Cancelled"
        case .agent(let m): return m
        case .disk(let m): return "Couldn't save stems: \(m)"
        }
    }
}
