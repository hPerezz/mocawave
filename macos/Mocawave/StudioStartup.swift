#if MOCA_LIVE_DEV
import AppKit

nonisolated enum StudioRoute: Equatable, Sendable {
    case studio, legacy, unavailable
}

/// Shares a single launch and readiness check across every window requesting Studio.
actor StudioStartup {
    static let shared = StudioStartup()

    private let eligible: @Sendable (String) -> Bool
    private let health: @Sendable () async -> AgentAPI.StudioHealth
    private let launch: @Sendable () async -> Bool
    private let timeout: TimeInterval
    private let interval: TimeInterval
    private var startup: Task<StudioRoute, Never>?

    init(eligible: @escaping @Sendable (String) -> Bool = { AgentAPI.isStudioPath($0) },
         health: @escaping @Sendable () async -> AgentAPI.StudioHealth = { await AgentAPI.studioHealth() },
         launch: @escaping @Sendable () async -> Bool = { await StudioStartup.launchApplication() },
         timeout: TimeInterval = 30,
         interval: TimeInterval = 0.3) {
        self.eligible = eligible
        self.health = health
        self.launch = launch
        self.timeout = timeout
        self.interval = interval
    }

    func route(for path: String) async -> StudioRoute {
        guard eligible(path) else { return .legacy }
        guard !Task.isCancelled else { return .unavailable }
        if let startup { return await startup.value }

        let task = Task<StudioRoute, Never> {
            switch await health() {
            case .ready: return StudioRoute.studio
            case .occupied: return .unavailable
            case .absent: break
            }

            guard await launch() else { return .unavailable }
            let deadline = ProcessInfo.processInfo.systemUptime + timeout
            while ProcessInfo.processInfo.systemUptime < deadline {
                switch await health() {
                case .ready: return .studio
                case .occupied: return .unavailable
                case .absent: break
                }
                let remaining = max(0, deadline - ProcessInfo.processInfo.systemUptime)
                try? await Task.sleep(nanoseconds: UInt64(min(interval, remaining) * 1_000_000_000))
            }
            return .unavailable
        }

        startup = task
        let result = await task.value
        startup = nil
        return result
    }

    @MainActor
    private static func launchApplication() async -> Bool {
        let workspace = NSWorkspace.shared
        guard let url = workspace.urlForApplication(withBundleIdentifier: "wave.mocawave.studio.dev15") else {
            return false
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        // LaunchServices may wait indefinitely for a background helper to finish launching.
        // Its HTTP health endpoint is the readiness signal and the polling loop owns the deadline.
        workspace.openApplication(at: url, configuration: configuration, completionHandler: nil)
        return true
    }
}
#endif
