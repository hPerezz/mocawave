#if MOCA_LIVE_DEV
import AppKit

/// Only the local development build watches for a successful replacement.
/// Keep playback uninterrupted. Restore a paused session after the new build opens.
@MainActor
enum DevPreview {
    struct Mix: Codable {
        let kind: StemKind
        let volume: Double
        let muted: Bool
        let solo: Bool
    }
    struct Snapshot: Codable {
        let url: URL
        let seconds: Double
        let selected: Bool
        let stems: Bool
        let pitch: Int
        let rate: Float
        let mix: [Mix]?
        let key: String?
    }
    static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("mocawave")
    static let request = folder.appendingPathComponent("dev-reload")
    static let state = folder.appendingPathComponent("dev-tabs.json")

    static func start() {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = TabStore.shared
        if CommandLine.arguments.contains("--resume-preview"),
           let data = try? Data(contentsOf: state),
           let tabs = try? JSONDecoder().decode([Snapshot].self, from: data) {
            var selected: UUID?
            for item in tabs where (item.selected || store.usesTabs) && FileManager.default.isReadableFile(atPath: item.url.path) {
                if !store.selected.isEmpty { store.newTab() }
                let tab = store.selected
                guard tab.viewModel.open(url: item.url, autoplay: false) else { continue }
                if let code = item.key, let chosen = CamelotKey(code) {
                    tab.viewModel.restorePreviewKey(chosen, pitch: item.pitch)
                }
                tab.viewModel.setPitch(item.pitch)
                if let mix = item.mix, !mix.isEmpty {
                    Task { @MainActor [weak tab] in
                        for _ in 0..<100 {
                            guard let tab, tab.viewModel.loadedURL == item.url else { return }
                            let model = tab.viewModel
                            if model.stemsState == .ready {
                                var lanes = model.stemLanes
                                for i in lanes.indices {
                                    if let previous = mix.first(where: { $0.kind == lanes[i].kind }) {
                                        lanes[i].volume = previous.volume
                                        lanes[i].isMuted = previous.muted
                                        lanes[i].isSoloed = previous.solo
                                    }
                                }
                                model.stemLanes = lanes
                                break
                            }
                            try? await Task.sleep(nanoseconds: 100_000_000)
                        }
                    }
                }
                tab.viewModel.setPlaybackRate(item.rate)
                tab.viewModel.seek(to: item.seconds)
                if item.stems {
                    tab.openDrawers = [.stems]
                    tab.viewModel.setStemMixActive(true)
                }
                if item.selected { selected = tab.id }
            }
            if let selected { store.selectedID = selected }
        }
        try? FileManager.default.removeItem(at: state)
        try? FileManager.default.removeItem(at: request)
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { checkForReload() }
        }
    }

    private static func checkForReload() {
        guard FileManager.default.fileExists(atPath: request.path) else { return }
        let store = TabStore.shared
        guard NSApp.modalWindow == nil, NSApp.keyWindow?.attachedSheet == nil,
              !store.tabs.contains(where: { $0.reviewOpen || $0.viewModel.midiState.isWorking || $0.viewModel.isPlaying || $0.viewModel.stemsState.isWorking || $0.viewModel.isPreparingAudio }) else { return }
        let tabs = store.tabs.compactMap { tab -> Snapshot? in
            let model = tab.viewModel
            guard let url = model.loadedURL else { return nil }
            return Snapshot(url: url, seconds: model.currentTime, selected: tab.id == store.selectedID,
                            stems: tab.openDrawers.contains(.stems), pitch: model.pitchSemitones, rate: model.playbackRate,
                            mix: model.stemLanes.map { Mix(kind: $0.kind, volume: $0.volume, muted: $0.isMuted, solo: $0.isSoloed) },
                            key: model.keyAdjusted ? model.selectedKey?.code : nil)
        }
        do {
            try JSONEncoder().encode(tabs).write(to: state, options: .atomic)
            try FileManager.default.removeItem(at: request)
            NSApp.terminate(nil)
        } catch { NSLog("Dev reload postponed: %@", error.localizedDescription) }
    }
}
#endif
