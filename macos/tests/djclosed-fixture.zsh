#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT

cat > "$temp/Dependencies.swift" <<'SWIFT'
import Foundation
import CryptoKit
import SwiftUI

enum MocaTheme {
    enum Cue {
        static let introOutro = Color.white
        static let build = Color.white
        static let drop = Color.white
        static let breakdown = Color.white
    }
}

nonisolated enum WaveformAnalyzer {
    struct AudioQualityResult: Codable, Sendable {}
    struct ColoredWaveformData: Codable, Sendable {}
}
SWIFT

# The real KeyAnalyzer model is independent of its DSP implementation.
awk '/^    private struct SegmentWindow/ { print "}"; exit } { print }' \
    "$repo/macos/Mocawave/BPMAnalysis/KeyAnalyzer.swift" > "$temp/KeyTypes.swift"

cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation
import CryptoKit

@main struct Fixture {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let audioDir = directory.appendingPathComponent("audio", isDirectory: true)
        let cueDir = directory.appendingPathComponent("cue", isDirectory: true)
        let audio = AudioCache(baseDirectoryURL: audioDir)
        let cues = CueStore(directory: cueDir)
        let valid = directory.appendingPathComponent("valid.wav")
        let stale = directory.appendingPathComponent("stale.wav")
        let missing = directory.appendingPathComponent("missing.wav")
        let unsupported = directory.appendingPathComponent("unsupported.txt")
        let uncertain = directory.appendingPathComponent("uncertain.wav")
        let old = directory.appendingPathComponent("old.wav")
        let uncached = directory.appendingPathComponent("uncached.wav")
        let noDuration = directory.appendingPathComponent("no-duration.wav")
        let noCues = directory.appendingPathComponent("no-cues.wav")
        let tracks = [valid, stale, missing, unsupported, uncertain, old]
        let bytes = Data(repeating: 42, count: 10_000)
        let initialDate = Date(timeIntervalSince1970: 1_700_000_000)
        for track in tracks + [uncached, noDuration, noCues] {
            try bytes.write(to: track)
            try FileManager.default.setAttributes([.modificationDate: initialDate], ofItemAtPath: track.path)
        }
        let resolved = KeyAnalyzer.KeyAnalysisResult(status: .resolved, key: "A minor", camelot: "8A",
                                                    confidence: 0.9, runnerUpKey: nil, uncertaintyReason: nil)
        let ambiguous = KeyAnalyzer.KeyAnalysisResult(status: .uncertain, key: nil, camelot: "8A",
                                                     confidence: 0.2, runnerUpKey: nil, uncertaintyReason: .lowAbsoluteScore)
        let marker = CueAnalysis(grid: BeatGrid(bpm: 124, downbeat: 0),
                                 cues: [Cue(kind: .outro, time: 60, confidence: 0.9)])
        for track in tracks {
            await audio.store(waveformSamples: [0.2], analyzedBPM: 124,
                              keyAnalysisResult: track == uncertain ? ambiguous : resolved, for: track)
            await cues.store(marker, edited: false, for: track)
            // AudioCache saves asynchronously. Wait for this entry to persist before proceeding.
            let audioFile = audioDir.appendingPathComponent("audio_cache.json")
            let expected = AudioCache.trackKey(for: track)!
            for attempt in 0..<100 {
                if let data = try? Data(contentsOf: audioFile),
                   String(decoding: data, as: UTF8.self).contains(expected) { break }
                precondition(attempt < 99, "cache write timed out")
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        let manual = Cue(kind: .cue, time: 12, confidence: 0.1, isManual: true, label: "Manual original")
        let combined = CueAnalysis(grid: marker.grid, cues: marker.cues + [manual])
        await cues.store(combined, edited: true, for: old)
        await cues.store(combined, edited: true, for: stale)
        await cues.store(combined, edited: true, for: uncached)
        await cues.store(marker, edited: false, for: noDuration)
        let cueFile = cueDir.appendingPathComponent("cues.json")
        var entries = try JSONSerialization.jsonObject(with: Data(contentsOf: cueFile)) as! [String: [String: Any]]
        let oldKey = entries.keys.first { key in
            // The store uses SHA256(path); select the old entry by matching its path digest.
            key == pathDigest(old)
        }!
        entries[oldKey]!["detectorVersion"] = CueStore.detectorVersion - 1
        try JSONSerialization.data(withJSONObject: entries).write(to: cueFile)
        let reloadedCues = CueStore(directory: cueDir)
        let reloadedAudio = AudioCache(baseDirectoryURL: audioDir)
        try FileManager.default.setAttributes([.modificationDate: initialDate.addingTimeInterval(0.25)],
                                              ofItemAtPath: stale.path)
        try FileManager.default.removeItem(at: missing)
        let audioFile = audioDir.appendingPathComponent("audio_cache.json")
        let metadataDir = directory.appendingPathComponent("metadata", isDirectory: true)
        let queue = DJAnalysisQueue(cacheDirectory: metadataDir, reader: { _ in
            DJTrackMetadata(title: nil, artist: nil, duration: 120)
        })
        queue.enqueue([valid, old, uncertain, uncached, noCues, stale])
        while !queue.pending.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let metadataFiles = try FileManager.default.contentsOfDirectory(at: metadataDir, includingPropertiesForKeys: nil)
        let persistedFiles = [audioFile, cueFile] + metadataFiles
        let before = try persistedFiles.map { try Snapshot($0) }
        let results = await DJClosedAnalysis.lookup(tracks + [uncached], audio: reloadedAudio, cues: reloadedCues, metadataDirectory: metadataDir)
        precondition(results[valid]?.bpm == 124 && results[valid]?.camelot == "8A")
        precondition(results[valid]?.cueAnalysis == marker)
        precondition(results[valid]?.duration == 120)
        let noMetadata = await DJClosedAnalysis.lookup([valid], audio: reloadedAudio, cues: reloadedCues)
        precondition(noMetadata[valid]?.duration == nil)
        for excluded in [stale, missing, unsupported, uncertain, uncached] {
            precondition(results[excluded] == nil, "unexpected result: \(excluded.lastPathComponent)")
        }
        precondition(results[old]?.bpm == 124 && results[old]?.camelot == "8A")
        precondition(results[old]?.cueAnalysis == nil, "old detector cues must not be reused")
        let exports = await DJClosedAnalysis.lookupForExport(tracks + [uncached, noDuration, noCues],
                                                               cues: reloadedCues, metadataDirectory: metadataDir)
        for track in [valid, uncertain, uncached, old, stale, noCues] {
            precondition(exports[track]?.duration == 120, "missing verified duration: \(track.lastPathComponent)")
        }
        precondition(exports[valid]?.cues == marker.cues)
        precondition(exports[uncertain]?.cues == marker.cues)
        precondition(exports[uncached]?.cues == combined.cues)
        precondition(exports[old]?.cues == [manual])
        precondition(exports[stale]?.cues.isEmpty == true)
        precondition(exports[noCues]?.cues.isEmpty == true)
        for excluded in [missing, unsupported, noDuration] {
            precondition(exports[excluded] == nil)
        }
        let report = try DJRekordboxPlan.make(name: "Closed fixture",
                                             urls: [valid, uncertain, uncached, old, stale, noCues, noDuration],
                                             metadata: [:], open: [:], closed: exports)
        precondition(report.marks == 5)
        precondition(Set(report.withoutCues) == Set([stale, noCues, noDuration].map(\.standardizedFileURL)))
        let xml = String(decoding: report.data, as: UTF8.self)
        precondition(xml.components(separatedBy: "Name=\"Outro\" Type=\"0\" Start=\"60.000\"").count == 4)
        precondition(xml.components(separatedBy: "Name=\"Manual original\" Type=\"0\" Start=\"12.000\"").count == 3)
        try await Task.sleep(for: .milliseconds(100))
        let after = try persistedFiles.map { try Snapshot($0) }
        precondition(after == before, "lookup modified persistent cache")
        print("PASS: closed-file cache identity, key confidence, cue versions, export marks and read-only lookup")
    }

    static func pathDigest(_ url: URL) -> String {
        SHA256.hash(data: Data(url.path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    struct Snapshot: Equatable {
        let data: Data
        let modificationDate: Date

        init(_ url: URL) throws {
            data = try Data(contentsOf: url)
            modificationDate = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as! Date
        }
    }
}
SWIFT

swiftc -module-cache-path "$temp/modules" -swift-version 6 -default-isolation MainActor \
    "$temp/Dependencies.swift" "$temp/KeyTypes.swift" "$repo/macos/Mocawave/AudioCache.swift" \
    "$repo/macos/Mocawave/Cues.swift" "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" "$repo/macos/Mocawave/DJClosedAnalysis.swift" \
    "$repo/macos/Mocawave/DJRekordboxPlan.swift" "$repo/macos/Mocawave/DJCueCode.swift" "$repo/macos/Mocawave/DJRekordboxXML.swift" \
    "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture" "$temp"
