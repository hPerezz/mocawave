#!/bin/zsh
# Mount the production planner offscreen using fixture metadata and isolated preferences.
set -euo pipefail
repo=${DJ_PLANNER_SOURCE_ROOT:-${0:A:h:h:h}}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/mocawave-djplanner.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
cat > "$scratch/Smoke.swift" <<'SWIFT'
import AppKit
import Combine
import SwiftUI

@MainActor final class DJBrowserSession: ObservableObject {
    enum Source { case all, folder(URL) }
    @Published var folders: [URL: [URL]] = [:]
    @Published var source: Source = .all
    var query = ""
    var selection: URL?
    let queue: DJAnalysisQueue
    private var observation: AnyCancellable?
    init(queue: DJAnalysisQueue) {
        self.queue = queue
        observation = queue.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }
    func importPlaylist(_ url: URL) throws -> URL { fatalError("Unexpected export") }
    func refreshPlaylists() { fatalError("Unexpected export") }
}
struct Cue: Sendable {}
struct FixtureVM { var loadedURL: URL? = nil; var duration = 0.0; var currentTime = 0.0; var cues: [Cue] = [] }
struct FixtureTab { var viewModel = FixtureVM() }
struct TabStore { var tabs: [FixtureTab] = []; var selected = FixtureTab() }
struct DJClosedAnalysis {
    var cues: [Cue] = []
    static func lookupForExport(_ urls: [URL], metadataDirectory: URL) async -> [URL: Self] { fatalError("Unexpected export") }
}
enum DJTimedSetExport {
    static func save(name: String, entries: [DJTimedSet.Entry], metadata: [URL: DJTrackMetadata], cues: [URL: [Cue]], anchor: URL?, impact: Double, musicRoot: URL) throws -> URL { fatalError("Unexpected export") }
}
@main struct Smoke {
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true).resolvingSymlinksInPath()
        let tracks = (0..<23).map { root.appendingPathComponent("Track \($0).wav") }
        let marker = root.appendingPathComponent("recovered")
        let queue = DJAnalysisQueue(cacheDirectory: root, reader: { url in
            try? await Task.sleep(for: .milliseconds(15))
            if url == tracks.last && !FileManager.default.fileExists(atPath: marker.path) { return nil }
            return DJTrackMetadata(title: url.lastPathComponent, artist: "Fixture", duration: 330)
        })
        for track in tracks { try Data().write(to: track) }
        let session = DJBrowserSession(queue: queue)
        let suite = "DJPlannerSmoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let library = DJLiveSetStore(defaults: defaults)
        let draft = DJLiveSet(name: "Fixture", sources: [URL(fileURLWithPath: "/")], orders: Array(repeating: tracks, count: 3), selected: 0, minutes: 120, anchor: nil, offset: "0:00", at: 60)
        let host = NSHostingView(rootView: DJSetPlannerView(session: session, store: TabStore(), urls: tracks, title: "Fixture", library: library, draft: draft))
        func layout(_ phase: String) {
            let size = host.fittingSize
            precondition(size.width == 650 && size.height == 598, "\(phase): unexpected fitting size \(size)")
            host.frame = NSRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            print("\(phase): mounted planner \(size.width) × \(size.height)")
        }
        queue.enqueue(tracks)
        layout("pending")
        for _ in 0..<300 {
            if queue.pending.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(queue.results.count == 22 && queue.failed == [tracks.last!])
        layout("failed")
        try Data().write(to: marker)
        queue.enqueue([tracks.last!])
        for _ in 0..<300 {
            if queue.pending.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        precondition(queue.results.count == 23 && queue.failed.isEmpty)
        layout("recovered")
    }
}
SWIFT
swiftc -module-cache-path "$scratch/module-cache" -swift-version 6 "$repo/Mocawave"/{DJSetPlannerView,DJLiveSet,DJAnalysisQueue,DJSetOptions,DJSonicOrder,DJTimedSet}.swift "$scratch/Smoke.swift" -o "$scratch/smoke"
"$scratch/smoke" "$scratch"
