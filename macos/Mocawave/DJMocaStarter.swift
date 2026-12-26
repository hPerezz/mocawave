import AppKit

/// Turns Moca on without a Terminal window. The sandbox cannot launch programs, so a tiny helper app that
/// `scripts/setup-moca.zsh` installs once answers `mocawave-moca://start` and macOS runs Moca in the background.
enum DJMocaStarter {
    private static let url = URL(string: "mocawave-moca://start")!
    private static var going: Task<Bool, Never>?, failed: Date?

    static var isInstalled: Bool { NSWorkspace.shared.urlForApplication(toOpen: url) != nil }

    /// True once Moca answers. Everyone who asks meanwhile waits for the same start. After a failure it rests for a
    /// minute, unless the artist asks (`again`).
    static func start(again: Bool = false) async -> Bool {
        if let going { return await going.value }
        guard isInstalled, again || failed.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return false }
        let task = Task { () -> Bool in
            guard NSWorkspace.shared.open(url) else { return false }
            for _ in 0..<30 {
                try? await Task.sleep(nanoseconds: 400_000_000)
                if await DJSetAgent.look() != nil { return true }
            }
            return false
        }
        going = task
        let up = await task.value
        going = nil
        failed = up ? nil : Date()
        return up
    }
}
