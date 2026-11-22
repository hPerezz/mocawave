import Foundation

/// Talks to the local dj-stack agent with the same requests the app's StemClient sends (AgentAPI).
struct AgentClient {
    enum Failure: Error, CustomStringConvertible {
        case offline(URL)
        case transport(String)
        case http(Int, String)

        var description: String {
            switch self {
            case .offline(let base): return "agent offline at \(base.absoluteString) (try: mocawave engine start)"
            case .transport(let message): return message
            case .http(let code, let message): return "HTTP \(code): \(message)"
            }
        }
    }

    let api: AgentAPI
    private let session: URLSession

    init(base: URL) {
        api = AgentAPI(base: base)
        let config = URLSessionConfiguration.ephemeral
        // A first POST can import an existing separation (seeding) before answering: give it time.
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 1800
        config.waitsForConnectivity = false
        session = URLSession(configuration: config)
    }

    /// `POST /stems`: enqueue, or the cached result / the job already queued or running.
    func separate(path: String, model: String) async throws -> AgentStemStatus {
        AgentAPI.decodeStatus(try await send(api.separate(path: path, model: model)))
    }

    /// `GET /stems?path=…`: never enqueues.
    func status(path: String) async throws -> AgentStemStatus {
        AgentAPI.decodeStatus(try await send(api.status(path: path)))
    }

    /// `GET /health`; nil when the agent isn't answering.
    func health() async -> AgentAPI.Health? {
        var request = api.health
        request.timeoutInterval = 2
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(AgentAPI.Health.self, from: data)
    }

    /// `GET /stems/file` into `destination` (written to a temp file first, then moved in place).
    @discardableResult
    func download(key: String, name: String, to destination: URL) async throws -> Int {
        do {
            let (temp, response) = try await session.download(for: api.stemFile(key: key, name: name))
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard code == 200 else {
                try? FileManager.default.removeItem(at: temp)
                throw Failure.http(code, "missing stem \(name)")
            }
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            try fm.moveItem(at: temp, to: destination)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)   // temp files are 0600
            return (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int) ?? 0
        } catch let error as URLError {
            throw map(error)
        }
    }

    /// The body of any answer (the stems API carries its status in the JSON for every HTTP code).
    private func send(_ request: URLRequest) async throws -> Data {
        do {
            return try await session.data(for: request).0
        } catch let error as URLError {
            throw map(error)
        }
    }

    private func map(_ error: URLError) -> Failure {
        switch error.code {
        case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet:
            return .offline(api.base)
        default:
            return .transport(error.localizedDescription)
        }
    }
}
