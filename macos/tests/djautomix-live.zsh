#!/bin/zsh
# Plays click tracks through the real Auto Mix, 80 dB down, and measures the kicks of both tracks on the sound card's clock.
# Takes about a minute and needs a sound output. MOCA_AUTOMIX_CASES picks some of the cases.
set -euo pipefail
repo=${0:A:h:h:h}
temp=$(mktemp -d); trap 'rm -rf "$temp"' EXIT
cat > "$temp/Fixture.swift" <<'SWIFT'
import AVFoundation
import SwiftUI
@testable import Mocawave

@main struct AutoMixFixture {
    static let rate = 44_100.0

    /// A click on every beat, louder low end on the "1", from `first` on.
    static func track(_ url: URL, bpm: Double, first: Double, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let count = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count))!
        buffer.frameLength = AVAudioFrameCount(count)
        var beat = 0
        while case let start = Int(((first + Double(beat) * 60 / bpm) * rate).rounded()), start + 400 < count {
            for index in 0..<400 {
                let value = Float(exp(-Double(index) / 60) * sin(Double(index) * 0.35)) * 0.9
                buffer.floatChannelData![0][start + index] = value
                buffer.floatChannelData![1][start + index] = value
            }
            beat += 1
        }
        try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
                                                    AVLinearPCMBitDepthKey: 16]).write(from: buffer)
    }

    nonisolated final class Ear: @unchecked Sendable {
        private let lock = NSLock()
        private var found: [(time: Double, level: Float)] = []
        private var last = 0.0
        var hits: [(time: Double, level: Float)] { lock.withLock { found } }
        func hear(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
            guard time.isHostTimeValid, let data = buffer.floatChannelData?[0] else { return }
            let start = AVAudioTime.seconds(forHostTime: time.hostTime)
            lock.withLock {
                for index in 0..<Int(buffer.frameLength) where abs(data[index]) > 0.000008 {
                    let now = start + Double(index) / buffer.format.sampleRate
                    if now - last > 0.1 { found.append((now, 0)) }
                    if now - last > 0.1 || now - (found.last?.time ?? 0) < 0.01 { found[found.count - 1].level = max(found.last!.level, abs(data[index])) }
                    last = now
                }
            }
        }
    }

    static func listen(_ player: AudioPlayerViewModel) -> Ear {
        let ear = Ear()
        let unit = Mirror(reflecting: player).descendant("pitchUnit") as! AVAudioUnitTimePitch?
        attach(ear, to: unit!)
        return ear
    }
    nonisolated static func attach(_ ear: Ear, to unit: AVAudioUnitTimePitch) {
        unit.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in ear.hear(buffer, at: time) }
    }

    static func wait(_ seconds: Double, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end, !done() { try? await Task.sleep(nanoseconds: 5_000_000) }
    }

    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let name = CommandLine.arguments[2]
        setvbuf(stdout, nil, _IOLBF, 0)
        let defaults = UserDefaults(suiteName: "AutoMix.\(UUID())")!
        PlayerVolume.shared.position = 0.01
        // name: first bpm, second bpm, sure, second to start from
        let cases: [String: (Double, Double, Bool, Double)] = [
            "same": (120, 120, true, 24), "faster": (115, 117, true, 26), "slower": (124, 120, true, 23),
            "loose": (122, 124, false, 24), "third": (120, 123, true, 24), "far": (120, 138, true, 24), "inside": (120, 122, true, 36), "paused": (120, 122, true, 24), "jumped": (120, 124, true, 28), "off": (120, 122, true, 24), "crooked": (120, 122, true, 25),
        ]
        let (one, two, sure, from) = cases[name]!
        let a = folder.appendingPathComponent("\(name)-a.wav"), b = folder.appendingPathComponent("\(name)-b.wav")
        try track(a, bpm: one, first: 0.4, seconds: 0.4 + 24.5 * 240 / one)
        try track(b, bpm: two, first: 1.1, seconds: 90)
        let first = DJBars(lines: [0.4], period: 240 / one, sure: sure)!, second = DJBars(lines: [name == "crooked" ? 1.155 : 1.1], period: 240 / two, sure: true)!
        // "crooked": the beat of the second is marked 55 ms late, as in some real files. By ear it still lands.
        // The second track comes in at bar 16 and the first is gone by bar 24.
        let mix = DJMix.options(first, 0.4 + 24.5 * 240 / one, second, 90).first { $0.bars == 8 }!
        let slots = [DJSetSchedule.Slot(url: a, moment: 0, start: 0, duration: 0.4 + 24.5 * 240 / one, overlap: 0, estimated: false),
                     DJSetSchedule.Slot(url: b, moment: 0, start: 0, duration: 90, overlap: mix.overlap, estimated: false, mix: mix)]
        let store = TabStore(usesTabs: false), mixer = DJAutoMixer(defaults: defaults)
        mixer.isOn = name != "off"
        // The third track of a night starts from one that was itself mixed in, and went back to its own tempo.
        if name == "third" { store.selected.viewModel.opensAsDeck = true }
        store.open(a, autoplay: false)
        let playing = store.selected.viewModel
        if name == "third" { playing.setDeckSpeed(1.02); try? await Task.sleep(nanoseconds: 300_000_000); playing.setDeckSpeed(1); try? await Task.sleep(nanoseconds: 300_000_000) }
        let left = listen(playing)
        playing.seek(to: from)
        playing.play()
        mixer.follow(slots, bars: [a: first, b: second], in: store)

        let plan = DJHandover(from: 0, in: slots, bars: [a: first, b: second])!
        if name == "off" {
            await wait(40) { !playing.isPlaying }
            precondition(store.selected.viewModel === playing && mixer.change == nil, "Off, nothing follows")
            print("off: the track ends and nothing follows"); return
        }
        await wait(20) { mixer.isMixing }
        precondition(mixer.isMixing && mixer.change == .init(from: a, to: b), "\(name): the next track never came in")
        let next = store.selected.viewModel, began = DJDeckClock.now
        precondition(next !== playing && next.loadedURL == b && next.isPlaying && playing.isPlaying, "\(name): both play, and the player shows the new one")
        // What the room would show as the playing track's second when the change happened.
        let at = playing.deckTime(at: DJDeckClock.now)!
        // Started in the middle of a mix, the next track enters as soon as it is open.
        let entered = name == "inside" ? from : plan.start
        precondition(at > entered - 0.1 && at < entered + (name == "inside" ? 2.5 : 0.1), "\(name): came in at \(at), not \(entered)")
        let right = listen(next)
        // The rest of the first is drawn over the second, up to where the player says it leaves, and sinks with its volume.
        if !playing.waveformSamples.isEmpty {
            let tail = mixer.tail!
            precondition(tail.on == b && abs(tail.end - mix.leaves) < 0.3 && tail.start < tail.end, "\(name): drawn from \(tail.start) to \(tail.end), not to \(mix.leaves)")
            precondition(tail.levels.last! < 0.1 && tail.columns.allSatisfy { $0.low.isFinite }, "\(name): the first is gone at the end")
        } else { print("\(name): no wave of the first yet") }
        if name == "paused" {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            next.pause()
            await wait(1) { !playing.isPlaying }
            precondition(mixer.tail == nil, "What was cut is not drawn")
            precondition(!playing.isPlaying && !mixer.isMixing, "Pausing leaves nothing playing underneath")
            next.play()
            try? await Task.sleep(nanoseconds: 300_000_000)
            precondition(next.isPlaying && abs(next.deckRate - 1) < 0.02 && store.selected.viewModel === next)
            print("paused: only the new track is left"); return
        }
        await wait(30) { !mixer.isMixing }
        // Both are heard for as long as the player shows.
        let lasted = (DJDeckClock.now - began) * plan.speed, shown = mix.leaves - mix.into
        precondition(name == "inside" || abs(lasted - shown) < 0.15, "\(name): the first was heard for \(lasted), and the player shows \(shown)")
        try? await Task.sleep(nanoseconds: 300_000_000)
        let ours = left.hits.map(\.time)
        var pairs: [Double] = []
        for hit in right.hits {
            let gaps: [Double] = ours.map { hit.time - $0 }
            if let gap = gaps.min(by: { abs($0) < abs($1) }), abs(gap) < 0.12 { pairs.append(gap * 1000) }
        }
        let worst = pairs.map { abs($0) }.max() ?? 99
        let text = pairs.isEmpty ? "-" : String(format: "%.1f to %.1f ms apart over %d beats", pairs.min()!, pairs.max()!, pairs.count)
        print("\(name): \(plan.style), in at \(String(format: "%.2f", at)) (planned \(String(format: "%.2f", plan.start))), \(text)")
        if plan.matched { precondition(pairs.count >= 6 && worst < 5, "\(name): beats \(worst) ms apart") }
        if name == "jumped" {
            // Moved right after a mix, while it was still going back to its own tempo.
            precondition(next.deckRate != 1)
            next.seek(to: 60)
            await wait(1) { next.deckRate == 1 }
            precondition(next.isPlaying && next.deckRate == 1, "Ready for the next mix at once")
            print("jumped: ready for the next mix at once")
        }
        if name == "faster" {
            precondition(abs(next.deckRate - 115.0 / 117) < 0.002, "Still close to the tempo of the first track")
            await wait(20) { next.deckRate == 1 }
            precondition(next.deckRate == 1, "Back to its own tempo")
            print("faster: back to its own tempo \(String(format: "%.1f", DJDeckClock.now - right.hits[0].time)) s after coming in")
        }
        next.pause()
    }
}
SWIFT
flags=(-Onone -swift-version 5 -default-isolation MainActor -enable-upcoming-feature MemberImportVisibility
    -enable-upcoming-feature NonisolatedNonsendingByDefault -enable-upcoming-feature InferIsolatedConformances -suppress-warnings)
# MOCA_AUTOMIX_CACHE keeps the compiled app between runs.
lib=${MOCA_AUTOMIX_CACHE:-$temp}; mkdir -p "$lib"
if [[ -z $(find "$lib" -name libMocawave.a) || -n $(find "$repo/macos/Mocawave" -name '*.swift' -newer "$lib/libMocawave.a") ]]; then
    (cd "$lib" && swiftc $flags -D DEBUG -D LOCAL_DEV -D MOCA_TRACK_INFO -D MOCA_LIVE_DEV -parse-as-library -enable-testing -wmo -num-threads 8 \
        -module-name Mocawave -emit-module -emit-library -static -o libMocawave.a ${(f)"$(find "$repo/macos/Mocawave" -name '*.swift' ! -name MocawaveApp.swift)"})
fi
swiftc $flags -parse-as-library -I "$lib" -L "$lib" -lMocawave "$temp/Fixture.swift" -o "$temp/automix"
status_all=0; pids=()
for name in ${=MOCA_AUTOMIX_CASES:-same faster slower third loose far inside paused jumped crooked off}; do "$temp/automix" "$temp" $name 2> "$temp/$name.log" || { echo "FAILED $name ($?)"; grep -ha "Fatal\|rror\|Precond" "$temp/$name.log" | head -3; false; } & pids+=($!); done
for pid in $pids; do wait $pid || status_all=1; done
exit $status_all
