import AVFoundation
import XCTest
@testable import Mocawave

final class StemTests: XCTestCase {
    func testStemSelectionShiftTogglesAndPlainClickReplaces() {
        let drums = StemSelection.clicked(.drums, in: [], adding: false)
        let pair = StemSelection.clicked(.bass, in: drums, adding: true)
        XCTAssertEqual(pair, [.drums, .bass])
        XCTAssertEqual(StemSelection.clicked(.drums, in: pair, adding: true), [.bass])
        XCTAssertEqual(StemSelection.clicked(.vocals, in: pair, adding: false), [.vocals])
    }

    func testGroupedStemToggleNormalizesMixedStateAndKeepsOtherLanes() {
        var drums = StemLane(kind: .drums, peaks: [1], rmsDb: nil)
        drums.isMuted = true
        let bass = StemLane(kind: .bass, peaks: [1], rmsDb: nil)
        var vocals = StemLane(kind: .vocals, peaks: [1], rmsDb: nil)
        vocals.isSoloed = true
        let lanes = [drums, bass, vocals]
        let selected: Set<StemKind> = [.drums, .bass]
        let muted = StemSelection.toggled(lanes, selected: selected, property: \.isMuted)
        XCTAssertEqual(muted.map(\.isMuted), [true, true, false])
        let unmuted = StemSelection.toggled(muted, selected: selected, property: \.isMuted)
        XCTAssertEqual(unmuted.map(\.isMuted), [false, false, false])
        let soloed = StemSelection.toggled(unmuted, selected: selected, property: \.isSoloed)
        XCTAssertEqual(soloed.map(\.isSoloed), [true, true, true])
        let unsoloed = StemSelection.toggled(soloed, selected: selected, property: \.isSoloed)
        XCTAssertEqual(unsoloed.map(\.isSoloed), [false, false, true])
        XCTAssertEqual(StemSelection.toggled(lanes, selected: [.other], property: \.isMuted), lanes)
    }

    @MainActor
    func testStemPromptActions() {
        XCTAssertEqual(StemPromptAction.resolve(.idle, track: true, engine: .idle), .generate)
        XCTAssertEqual(StemPromptAction.resolve(.idle, track: false, engine: .idle), .open)
        XCTAssertEqual(StemPromptAction.resolve(.offline, track: true, engine: .idle), .start)
        XCTAssertEqual(StemPromptAction.resolve(.offline, track: true, engine: .starting), .starting)
        XCTAssertEqual(StemPromptAction.resolve(.failed("test"), track: true, engine: .idle), .retry)
        XCTAssertNil(StemPromptAction.resolve(.unavailable, track: true, engine: .idle))
        XCTAssertNil(StemPromptAction.resolve(.loading, track: true, engine: .idle))
    }

    func testTimelineZoomAndLoop() {
        var window = StemViewport()
        window.zoom(2, around: 0.7)
        XCTAssertEqual(window.source(0.5), 0.7, accuracy: 0.00001)
        window.pan(1)
        XCTAssertEqual(window.source(1), 1, accuracy: 0.00001)
        window.pan(-2)
        XCTAssertEqual(window.source(0), 0, accuracy: 0.00001)
        XCTAssertEqual(window.source(0.5), 0.25, accuracy: 0.00001)
        XCTAssertEqual(StudioLoop.position(10_001, in: 1000..<2000), 1001)
        XCTAssertEqual(StudioLoop.position(2000, in: 1000..<2000), 1000)
        XCTAssertEqual(StudioLoop.position(1234, in: 1000..<2000), 1234)
    }

    func testStemClipBreaks() {
        let peaks: [Float] = [0, 1, 0, 1, 1, 0, 0, 0, 0.3, 0]
        let spans = StemClipLayout.regions(peaks: peaks, duration: 5, cuts: [0.35], gap: 1)
        XCTAssertEqual(spans, [0.1..<0.35, 0.35..<0.5, 0.8..<0.9])
        XCTAssertTrue(StemClipLayout.regions(peaks: [0, 0], duration: 2, cuts: [], gap: 1).isEmpty)
        XCTAssertEqual(StemClipLayout.regions(peaks: [0.008], duration: 2, cuts: [], gap: 1), [0.0..<1.0])
    }

    func testStemClipGrid() {
        let grid = BeatGrid(bpm: 120, downbeat: 0)
        let layout = StemClipLayout(grid: grid, duration: 64, markers: [0, 0.26, 0.75])
        XCTAssertEqual(layout.cuts, [0.26, 0.5, 0.75])
        // The two nearby section edges replace their grid lines.
        XCTAssertEqual(layout.lines, [0.125, 0.375, 0.5, 0.625, 0.875])
        XCTAssertEqual(StemClipLayout(grid: nil, duration: 64, markers: [0.3]).cuts, [0.3])
    }

    func testBottomInspectorBounds() {
        XCTAssertEqual(InspectorSize.fit(50, available: 400), 156)
        XCTAssertEqual(InspectorSize.fit(250, available: 400), 250)
        XCTAssertEqual(InspectorSize.fit(600, available: 400), 400)
        XCTAssertEqual(InspectorSize.fit(210, available: 118), 118)
        XCTAssertEqual(InspectorSize.fit(10, available: 118), 88)
    }

    func testMeterTintFollowsSignal() {
        XCTAssertEqual(PlayerLevel.band(-.infinity), .quiet)
        XCTAssertEqual(PlayerLevel.band(-24), .normal)
        XCTAssertEqual(PlayerLevel.band(-4), .normal)
        XCTAssertEqual(PlayerLevel.band(-3), .nearLimit)
        XCTAssertEqual(PlayerLevel.band(-0.1), .nearLimit)
        XCTAssertEqual(PlayerLevel.band(0), .clip)
        XCTAssertEqual(PlayerLevel.band(1), .clip)
    }

    func testMasterGainAndPeakHold() throws {
        XCTAssertEqual(PlayerLevel.gain(at: -1), 0)
        XCTAssertEqual(PlayerLevel.gain(at: 0.5), 0.25)
        XCTAssertEqual(PlayerLevel.gain(at: 1.2), 1)
        let meter = LUFSMeter(sampleRate: 48000, channelCount: 1, computeLUFS: false)
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        buffer.frameLength = 1024
        buffer.floatChannelData![0].update(repeating: 1, count: 1024)
        meter.process(buffer: buffer)
        buffer.floatChannelData![0].update(repeating: 0.5, count: 1024)
        meter.process(buffer: buffer)
        XCTAssertEqual(meter.takePeakDB(), 0)
        meter.process(buffer: buffer)
        XCTAssertEqual(try XCTUnwrap(meter.takePeakDB()), -6.02, accuracy: 0.01)
    }

    /// The agent's ready envelope, shaped like docs/stems-contract.md (snake_case all the way down).
    static let readyEnvelope = #"""
{"status":"ready","key":"0123456789abcdef","manifest":{"version":1,"model":"BS-Roformer-SW.ckpt",
"source":{"path":"/x/01. Next to Me.mp3","size":12582912,"duration":314.4359},"sample_rate":44100,
"created":"2026-11-17T12:00:00Z","stems":[{"name":"vocals","file":"vocals.flac","bytes":27000000,"rms_db":-19.5},
{"name":"guitar","file":"guitar.flac","bytes":686218,"rms_db":-64.5}]}}
"""#

    func testDecodesAgentEnvelopes() {
        guard case .ready(let key, let manifest) = StemClient.decode(Data(Self.readyEnvelope.utf8)) else {
            return XCTFail("expected ready")
        }
        XCTAssertEqual(key, "0123456789abcdef")
        XCTAssertEqual(manifest.modelName, "BS-Roformer")
        XCTAssertEqual(manifest.sampleRate, 44100)
        XCTAssertEqual(manifest.source.duration ?? 0, 314.4359, accuracy: 1e-6)
        XCTAssertEqual(manifest.stems.first?.rmsDb ?? 0, -19.5, accuracy: 1e-9)

        let running = #"{"status":"running","key":"k","position":0,"progress":0.42,"eta":80,"stage":"separating"}"#
        XCTAssertEqual(StemClient.decode(Data(running.utf8)), .state(.separating(progress: 0.42, eta: 80, stage: "separating")))
        let queued = #"{"status":"queued","key":"k","position":2,"progress":0,"eta":null,"stage":null}"#
        XCTAssertEqual(StemClient.decode(Data(queued.utf8)), .state(.queued(position: 2)))
        XCTAssertEqual(StemClient.decode(Data(#"{"status":"unknown"}"#.utf8)), .state(.idle))
        XCTAssertEqual(StemClient.decode(Data(#"{"status":"error","key":"k","error":"boom"}"#.utf8)), .state(.failed("boom")))
        XCTAssertEqual(StemClient.decode(Data("<html>".utf8)), .state(.failed("unreadable response")))
    }

    func testManifestRoundTripsInContractCase() throws {
        let manifest = StemManifest(version: 1, model: "htdemucs_6s", source: .init(path: "/a.mp3", size: 1, duration: 2),
                                    sampleRate: 44100, created: nil,
                                    stems: [.init(name: "bass", file: "bass.flac", bytes: 3, rmsDb: -20)])
        let json = String(decoding: try StemManifest.encoder.encode(manifest), as: UTF8.self)
        XCTAssertTrue(json.contains("\"rms_db\""))
        XCTAssertTrue(json.contains("\"sample_rate\""))
        XCTAssertEqual(try StemManifest.decoder.decode(StemManifest.self, from: Data(json.utf8)), manifest)
        XCTAssertEqual(manifest.modelName, "Demucs 6s")
    }

    func testLaneGainMuteAndSolo() {
        var vocals = StemLane(kind: .vocals, peaks: [], rmsDb: -19.5)
        var drums = StemLane(kind: .drums, peaks: [], rmsDb: -16.6)
        vocals.volume = 1.2
        XCTAssertEqual(vocals.gain(anySolo: false), 1.2, accuracy: 1e-6)
        drums.isSoloed = true
        XCTAssertEqual(vocals.gain(anySolo: true), 0)          // someone else soloed
        XCTAssertEqual(drums.gain(anySolo: true), 1)
        drums.isMuted = true
        XCTAssertEqual(drums.gain(anySolo: true), 0)           // mute wins over solo
        XCTAssertFalse(vocals.isNearlySilent)
        XCTAssertTrue(StemLane(kind: .guitar, peaks: [], rmsDb: -64.5).isNearlySilent)
        XCTAssertFalse(StemLane(kind: .other, peaks: [], rmsDb: nil).isNearlySilent)   // unknown: show it
    }

    @MainActor
    func testPlaybackRateAndPitchAreIndependent() {
        let model = AudioPlayerViewModel(userDefaults: UserDefaults(suiteName: "StemTests-\(UUID())")!)
        XCTAssertEqual(model.playbackRate, 1)
        model.setPitch(3)
        model.setPlaybackRate(1.25)
        XCTAssertEqual(model.pitchSemitones, 3)
        model.setPitch(0)
        XCTAssertEqual(model.playbackRate, 1.25)
        model.setPlaybackRate(.nan)
        XCTAssertEqual(model.playbackRate, 1.25)
        model.setPlaybackRate(3)
        XCTAssertEqual(model.playbackRate, 2)
        model.setPlaybackRate(0)
        XCTAssertEqual(model.playbackRate, 0.5)
    }

    @MainActor
    func testOpeningStemsKeepsOriginalUntilMixChanges() {
        let model = AudioPlayerViewModel(userDefaults: UserDefaults(suiteName: "StemTests-\(UUID())")!)
        model.stemLanes = StemKind.allCases.map { StemLane(kind: $0, peaks: [], rmsDb: -20) }
        model.setStemMixActive(true)
        XCTAssertFalse(model.shouldMonitorStems)
        model.toggleStemSolo(.bass)
        XCTAssertTrue(model.shouldMonitorStems)
        model.setStemMixActive(false)
        XCTAssertFalse(model.shouldMonitorStems)
        model.setStemMixActive(true)
        XCTAssertTrue(model.shouldMonitorStems)
        model.resetStemMix()
        XCTAssertFalse(model.shouldMonitorStems)
        model.setStemVolume(.drums, 0.7)
        XCTAssertTrue(model.shouldMonitorStems)
    }

    @MainActor
    func testExclusiveSoloAndReset() {
        let model = AudioPlayerViewModel(userDefaults: UserDefaults(suiteName: "StemTests-\(UUID())")!)
        model.stemLanes = StemKind.allCases.map { StemLane(kind: $0, peaks: [], rmsDb: -20) }
        model.toggleStemSolo(.vocals)
        model.toggleStemSolo(.drums)
        XCTAssertEqual(model.stemLanes.filter(\.isSoloed).map(\.kind), [.vocals, .drums])
        model.toggleStemSolo(.bass, exclusive: true)
        XCTAssertEqual(model.stemLanes.filter(\.isSoloed).map(\.kind), [.bass])
        model.toggleStemSolo(.bass, exclusive: true)            // ⌥-click again: nothing soloed
        XCTAssertTrue(model.stemLanes.allSatisfy { !$0.isSoloed })
        model.setStemVolume(.piano, 9)
        XCTAssertEqual(model.stemLanes.first { $0.kind == .piano }?.volume, 1.5)
        model.toggleStemMute(.other)
        XCTAssertTrue(model.isStemMixDirty)
        model.resetStemMix()
        XCTAssertFalse(model.isStemMixDirty)
    }

    func testDrawerFormatting() {
        XCTAssertEqual(StemLane.dbText(1), "0.0")
        XCTAssertEqual(StemLane.dbText(0), "−∞")
        XCTAssertEqual(StemLane.dbText(1.5), "+3.5")
        XCTAssertEqual(StemLane.dbText(0.5), "−6.0")
        XCTAssertEqual(StemsState.separating(progress: 0.42, eta: 80, stage: "separating").etaText, "~1:20 left")
        XCTAssertNil(StemsState.separating(progress: 0.01, eta: nil, stage: "loading").etaText)
        XCTAssertEqual(StemsState.separating(progress: 0, eta: nil, stage: "loading").stageLabel, "Loading model")
        // The bar never runs backwards from separating into saving.
        let end = StemsState.separating(progress: 1, eta: 0, stage: "writing").displayProgress ?? 0
        let saving = StemsState.downloading(progress: 0).displayProgress ?? 0
        XCTAssertLessThanOrEqual(end, saving)
    }

    @MainActor
    func testKeyModeAndTonic() {
        let model = AudioPlayerViewModel(userDefaults: UserDefaults(suiteName: "KeyTests-\(UUID())")!)
        model.selectTonic(5)
        model.selectMode(major: false)
        XCTAssertEqual(model.selectedKey?.code, "4A")
        model.selectMode(major: true)
        XCTAssertEqual(model.selectedKey?.code, "7B")
        XCTAssertEqual(model.pitchSemitones, 0)
        model.selectTonic(7)
        XCTAssertEqual(model.selectedKey?.shortName, "G")
        XCTAssertEqual(model.pitchSemitones, 2)
        model.selectMode(major: false)
        XCTAssertEqual(model.selectedKey?.shortName, "Gm")
        XCTAssertEqual(model.pitchSemitones, 2)
        model.resetKey()
        XCTAssertNil(model.selectedKey)
        XCTAssertFalse(model.keyAdjusted)
    }

    @MainActor
    func testVisibleTracksPreserveShortParts() {
        let model = AudioPlayerViewModel(userDefaults: UserDefaults(suiteName: "StemTests-\(UUID())")!)
        model.stemLanes = [
            StemLane(kind: .vocals, peaks: [0, 0.35], rmsDb: -52),
            StemLane(kind: .drums, peaks: [1], rmsDb: -15),
            StemLane(kind: .bass, peaks: [0], rmsDb: nil),
            StemLane(kind: .guitar, peaks: [0.015], rmsDb: -98.95),
            StemLane(kind: .piano, peaks: [0.0065], rmsDb: -105.27),
            StemLane(kind: .other, peaks: [], rmsDb: nil)]
        XCTAssertEqual(model.visibleStemLanes.map(\.kind), [.vocals, .drums, .other])
        XCTAssertEqual(model.stemLanes.count, 6)
    }

    @MainActor
    func testPanelHeightFollowsLanes() {
        let lanes = StemKind.allCases.map { StemLane(kind: $0, peaks: [], rmsDb: $0 == .guitar ? -64.5 : -20) }
        let model = AudioPlayerViewModel(userDefaults: UserDefaults(suiteName: "StemTests-\(UUID())")!)
        model.stemLanes = lanes
        let ready = StemLanesView.contentHeight(state: .ready, lanes: model.visibleStemLanes)
        let global = StemLaneMetrics.globalRowHeight + StemLaneMetrics.spacing
        let rows = 5 * StemLaneMetrics.laneHeight + 4 * StemLaneMetrics.spacing
        XCTAssertEqual(ready, global + rows)
        let working = StemLanesView.contentHeight(state: .separating(progress: 0.5, eta: nil, stage: "separating"), lanes: [])
        XCTAssertEqual(working, 6 * StemLaneMetrics.laneHeight + 5 * StemLaneMetrics.spacing)
        XCTAssertEqual(StemLanesView.contentHeight(state: .idle, lanes: []), StemLaneMetrics.messageHeight)
        XCTAssertEqual(InspectorDrawer.allCases.first, .stems)
        XCTAssertEqual(InspectorDrawer.extraHeight(for: [.stems], stemsHeight: 100), 100 + InspectorDrawer.bottomInset)
    }

    @MainActor
    func testSixStemsRenderBassAndDrumsInSyncAfterSeeks() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for rate in [44100, 48000] {
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
            let engine = AVAudioEngine()
            let player = StemPlayer()
            let manifest = StemManifest(version: 1, model: "sync", source: .init(path: "impulse", size: nil, duration: 1),
                                        sampleRate: Double(rate), created: nil, stems: [])
            var set = StemSet(directory: dir, manifest: manifest, files: [])
            for kind in StemKind.allCases {
                let url = dir.appendingPathComponent("\(rate)-\(kind.rawValue).wav")
                let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate))!
                buf.frameLength = buf.frameCapacity
                for channel in 0..<2 {
                    buf.floatChannelData![channel].update(repeating: 0, count: rate)
                }
                if kind == .bass || kind == .drums {
                    for start in [0, rate / 2, rate * 3 / 4] {
                        buf.floatChannelData![kind == .bass ? 0 : 1][start + 529 + 256] = 0.5
                    }
                }
                try AVAudioFile(forWriting: url, settings: format.settings).write(from: buf)
                set.files.append((kind, url, -20))
            }
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
            XCTAssertTrue(player.attach(set, to: engine, offsetFrames: 529))
            try engine.start()
            let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            for seconds in [0.0, 0.75, 0.5, 0.0] {
                player.prepare(from: seconds)
                player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: Double(rate)))
                XCTAssertEqual(try engine.renderOffline(1024, to: out), .success)
                for channel in 0..<2 {
                    let hits = (0..<Int(out.frameLength)).filter { abs(out.floatChannelData![channel][$0]) > 0.25 }
                    XCTAssertEqual(hits, [256], "rate \(rate) seek \(seconds) channel \(channel)")
                }
            }
            player.stop()
            engine.stop()
            player.detach()
        }
    }

    @MainActor
    func testEarlyStemMatchesLoopAndExportNearZero() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for rate in [44_100.0, 48_000.0] {
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
            let file = dir.appendingPathComponent("early-\(Int(rate)).wav")
            let impulse = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
            impulse.frameLength = impulse.frameCapacity
            for channel in 0..<2 {
                impulse.floatChannelData![channel].update(repeating: 0, count: 4096)
                impulse.floatChannelData![channel][128] = 0.5
            }
            try AVAudioFile(forWriting: file, settings: format.settings).write(from: impulse)
            let output = dir.appendingPathComponent("padded-\(Int(rate)).wav")
            let delay = 529
            let count = try StemExport.writeWAV(from: file, to: output, skip: -delay)
            XCTAssertEqual(count, 4096 + Int64(delay))
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
            try AVAudioFile(forReading: output).read(into: buffer)
            func hits() -> [Int] {
                (0..<Int(buffer.frameLength)).filter { abs(buffer.floatChannelData![0][$0]) > 0.25 }
            }
            XCTAssertEqual(hits(), [128 + delay], "Export must pad the start")

            let engine = AVAudioEngine()
            let player = StemPlayer()
            let manifest = StemManifest(version: 1, model: "early", source: .init(), sampleRate: rate, stems: [])
            let set = StemSet(directory: dir, manifest: manifest, files: [(.bass, file, -20)])
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
            XCTAssertTrue(player.attach(set, to: engine, offsetFrames: -delay))
            defer { player.stop(); engine.stop(); player.detach() }
            try engine.start()
            for start in [0, 173, 528, 529, 600, 0] {
                let seconds = Double(start) / rate
                player.prepare(from: seconds)
                player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
                XCTAssertEqual(try engine.renderOffline(1024, to: buffer), .success)
                XCTAssertEqual(hits(), [128 + delay - start], "Playback at \(rate) from \(start)")
            }
            player.stop()
            for pass in 0..<3 {
                player.scheduleLoopSegment(0..<1024, at: Int64(pass * 1024), sourceRate: rate)
            }
            player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: rate))
            for _ in 0..<3 {
                XCTAssertEqual(try engine.renderOffline(1024, to: buffer), .success)
                XCTAssertEqual(hits(), [128 + delay], "Loop at \(rate)")
            }
        }
    }

    @MainActor
    func testTenLoopPassesAfterSeeksAcrossSampleRates() throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for rate in [44_100, 48_000] {
            let sourceRate = rate == 44_100 ? 48_000 : 44_100
            let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2))
            let engine = AVAudioEngine()
            let player = StemPlayer()
            defer { player.stop(); engine.stop(); player.detach() }
            let manifest = StemManifest(version: 1, model: "loop", source: .init(), sampleRate: Double(rate), stems: [])
            var set = StemSet(directory: dir, manifest: manifest, files: [])
            let offset = 529
            for kind in [StemKind.bass, .drums] {
                let url = dir.appendingPathComponent("loop-\(rate)-\(kind.rawValue).wav")
                let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(rate)))
                input.frameLength = input.frameCapacity
                for channel in 0..<2 {
                    input.floatChannelData![channel].update(repeating: 0, count: rate)
                }
                // Separate outputs make any bass/drum skew observable. Distinct
                // patterns at the two seek destinations catch stale queued audio.
                let samples = input.floatChannelData![kind == .bass ? 0 : 1]
                for quarter in [1, 3] {
                    let base = quarter * rate / 4 + offset
                    samples[base + quarter * 128] = 0.5
                    samples[base + 2500] = 0.5
                }
                try AVAudioFile(forWriting: url, settings: format.settings).write(from: input)
                set.files.append((kind, url, -20))
            }
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
            guard player.attach(set, to: engine, offsetFrames: offset) else { return XCTFail("Cannot attach stems") }
            try engine.start()
            let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
            // Each period converts to a fractional number of stem frames in
            // both directions. Rounding each pass separately accumulates drift.
            let period = 3883
            func converted(_ frames: Int) -> Int {
                (frames * rate + sourceRate / 2) / sourceRate
            }
            XCTAssertNotEqual(converted(10 * period), 10 * converted(period))
            for (quarter, skip) in [(1, 0), (3, sourceRate / 30), (1, sourceRate / 30)] {
                player.stop()
                let start = quarter * sourceRate / 4
                var elapsed = 0
                var expected: [Int] = []
                // After a seek inside the loop the first segment is a partial
                // pass. Queue one extra pass to check cancellation on the next seek.
                for pass in 0...11 {
                    let cut = pass == 0 ? skip : 0
                    let range = Int64(start + cut)..<Int64(start + period)
                    player.scheduleLoopSegment(range, at: Int64(elapsed), sourceRate: Double(sourceRate))
                    if pass < 11 {
                        for hit in [quarter * 128, 2500] where hit >= converted(cut) {
                            expected.append(converted(elapsed) + hit - converted(cut))
                        }
                    }
                    elapsed += period - cut
                }
                player.start(at: AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: Double(rate)))
                let total = converted(11 * period - skip)
                var rendered = 0
                var hits = [[Int](), [Int]()]
                while rendered < total {
                    let count = min(1024, total - rendered)
                    guard try engine.renderOffline(AVAudioFrameCount(count), to: buffer) == .success,
                          Int(buffer.frameLength) == count else { return XCTFail("Short offline render") }
                    for channel in 0..<2 {
                        let data = buffer.floatChannelData![channel]
                        for i in 0..<count where abs(data[i]) > 0.25 {
                            hits[channel].append(rendered + i)
                        }
                    }
                    rendered += count
                }
                for channel in 0..<2 {
                    XCTAssertEqual(hits[channel], expected,
                                   "\(sourceRate) → \(rate) Hz, seek \(start + skip), channel \(channel)")
                }
            }
        }
    }

    // MARK: Store

    /// A short stereo WAV with a constant-amplitude sine (peak = `amplitude`).
    static func writeTone(_ url: URL, seconds: Double = 1, amplitude: Float, rate: Double = 44_100) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                       AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let frames = AVAudioFrameCount(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for c in 0..<2 {
            for i in 0..<Int(frames) { buffer.floatChannelData![c][i] = amplitude * sin(Float(i) * 0.05) }
        }
        try file.write(from: buffer)
    }

    /// Stages a two-stem set for `source` the way StemClient does (files + manifest) and installs it.
    static func install(_ store: StemStore, for source: URL, loud: Float = 0.8, quiet: Float = 0.2) async throws -> StemSet {
        let staging = try await store.makeStaging()
        try writeTone(staging.appendingPathComponent("drums.wav"), amplitude: loud)
        try writeTone(staging.appendingPathComponent("vocals.wav"), amplitude: quiet)
        let manifest = StemManifest(version: 1, model: "BS-Roformer-SW.ckpt", source: .init(path: source.path, size: nil, duration: 1),
                                    sampleRate: 44_100, created: nil,
                                    stems: [.init(name: "vocals", file: "vocals.wav", bytes: nil, rmsDb: -17),
                                            .init(name: "drums", file: "drums.wav", bytes: nil, rmsDb: -5)])
        try StemManifest.encoder.encode(manifest).write(to: staging.appendingPathComponent("manifest.json"))
        return try await store.install(staging: staging, for: source)
    }

    static func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("StemTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testInstallCachedAndPeaks() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let source = dir.appendingPathComponent("track.mp3")
        try Data(repeating: 7, count: 10_000).write(to: source)
        let store = StemStore(root: dir.appendingPathComponent("stems"))

        let installed = try await Self.install(store, for: source)
        XCTAssertEqual(installed.files.map(\.kind), [.vocals, .drums])     // lane order, not manifest order
        let cached = await store.cached(for: source)
        XCTAssertEqual(cached, installed)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: await store.root.path).filter { $0.hasPrefix(".staging") }
        XCTAssertEqual(leftovers, [])

        let peaks = await store.peaks(for: installed)
        XCTAssertEqual(peaks[.drums]?.count, StemStore.peakBins)
        XCTAssertEqual(peaks[.drums]?.max() ?? 0, 1, accuracy: 0.01)        // loudest stem tops the shared scale
        let quiet = peaks[.vocals]?.max() ?? 0
        XCTAssertEqual(quiet, pow(0.25, 0.7), accuracy: 0.02)              // 0.2 / 0.8, same curve
        XCTAssertTrue(FileManager.default.fileExists(atPath: installed.directory.appendingPathComponent("peaks.json").path))
        let again = await store.peaks(for: installed)
        XCTAssertEqual(again, peaks)

        // A missing stem file makes the entry incomplete (never half-loaded).
        try FileManager.default.removeItem(at: installed.directory.appendingPathComponent("drums.wav"))
        let broken = await store.cached(for: source)
        XCTAssertNil(broken)
    }

    /// Stems that kept a decoder delay (529 frames, like the real MP3 separation) are measured and the
    /// offset cached; aligned stems measure 0.
    func testMeasuresStemOffset() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let rate = 44_100.0, frames = Int(3 * rate), delay = 529
        var seed: UInt32 = 1
        let noise: [Float] = (0..<frames).map { _ in seed = seed &* 1_664_525 &+ 1_013_904_223; return Float(seed >> 8) / Float(1 << 24) - 0.5 }
        func write(_ name: String, _ samples: [Float], rate: Double = 44_100) throws -> URL {
            let url = dir.appendingPathComponent(name)
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
            let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                           AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true]
            let file = try AVAudioFile(forWriting: url, settings: settings)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
            buffer.frameLength = AVAudioFrameCount(samples.count)
            for i in samples.indices { buffer.floatChannelData![0][i] = samples[i] }
            try file.write(from: buffer)
            return url
        }
        let source = try write("source.wav", noise)
        let late = [Float](repeating: 0, count: delay) + noise.prefix(frames - delay)
        let a = try write("a.wav", late.map { $0 * 0.7 }), b = try write("b.wav", late.map { $0 * 0.3 })
        let measured = StemStore.measureOffset(stems: [a, b], source: source)
        XCTAssertEqual(measured?.lag, delay)
        XCTAssertGreaterThan(measured?.score ?? 0, 0.95)
        XCTAssertEqual(StemStore.measureOffset(stems: [source], source: source)?.lag, 0)

        // The source is 48 kHz. The delay is still counted in 44.1 kHz stem frames.
        let converted = (0..<144_000).map { i -> Float in
            let position = Double(i) * rate / 48_000
            let j = Int(position)
            return noise[j] + Float(position - Double(j)) * (noise[min(j+1,frames-1)] - noise[j])
        }
        let highRate = try write("source48.wav", converted, rate: 48_000)
        let mixed = try XCTUnwrap(StemStore.measureOffset(stems: [a,b], source: highRate))
        XCTAssertEqual(mixed.lag, delay)
        XCTAssertGreaterThan(mixed.score, 0.8)
        XCTAssertEqual(StemStore.measureOffset(stems: [source], source: highRate)?.lag, 0)
        XCTAssertNil(StemStore.measureOffset(stems: [a, highRate], source: source))
    }

    func testEvictsLeastRecentlyUsed() async throws {
        let dir = try Self.tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let sources = (0..<3).map { dir.appendingPathComponent("t\($0).mp3") }
        for (i, s) in sources.enumerated() { try Data(repeating: UInt8(i), count: 100).write(to: s) }
        // One entry ≈ 2 × 353 KB of float WAV: the limit holds two, not three.
        let store = StemStore(root: dir.appendingPathComponent("stems"), byteLimit: 1_600_000)
        _ = try await Self.install(store, for: sources[0])
        try await Task.sleep(nanoseconds: 20_000_000)
        _ = try await Self.install(store, for: sources[1])
        try await Task.sleep(nanoseconds: 20_000_000)
        _ = await store.cached(for: sources[0])                            // touch: t0 is now newer than t1
        try await Task.sleep(nanoseconds: 20_000_000)
        _ = try await Self.install(store, for: sources[2])
        let t0 = await store.cached(for: sources[0])
        let t1 = await store.cached(for: sources[1])
        let t2 = await store.cached(for: sources[2])
        XCTAssertNotNil(t0)
        XCTAssertNil(t1)
        XCTAssertNotNil(t2)
        await store.clear()
        let total = await store.totalBytes()
        XCTAssertEqual(total, 0)
    }
}
