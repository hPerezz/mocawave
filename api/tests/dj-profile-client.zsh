#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cd "$repo"

"${PYTHON:-python3}" -B - "$temp" <<'PYTHON'
from pathlib import Path
import sys
import wave

from api.src.worker.dj_publish import publish_profile

root = Path(sys.argv[1]).resolve()
source = root / "source.wav"
directory = root / "cache" / "Profiles"
directory.mkdir(parents=True)
with wave.open(str(source), "wb") as audio:
    audio.setparams((1, 2, 8000, 8000, "NONE", "not compressed"))
    audio.writeframes(b"\x01\x00" * 8000)


def analyze(path):
    assert path == source
    return {"bpm": 120, "styles": {"house": 0.8}, "energy": 6}


def classify(features, tag, taxonomy):
    assert tag == ""
    return "House", "áudio 0.8 @ 120 BPM"


assert publish_profile(source, directory, analyze, classify, {}).is_file()
PYTHON

cat > "$temp/ProfileBridge.swift" <<'SWIFT'
import Foundation
import Darwin

@main struct ProfileBridge {
    @MainActor
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .resolvingSymlinksInPath()
        let source = root.appendingPathComponent("source.wav")
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let queue = DJAnalysisQueue(cacheDirectory: cache, reader: { _ in
            DJTrackMetadata(title: "Synthetic", artist: nil, duration: 1, fileGenre: "File tag")
        })
        func refresh() async throws {
            queue.analyzeProfileLocally(source, timeout: 2)
            while queue.localProfileJob != nil { try await Task.sleep(nanoseconds: 20_000_000) }
            precondition(queue.localProfileStatus?.hasPrefix("Verified") == true)

            for _ in 0..<500 {
                if queue.pending.isEmpty { break }
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            precondition(queue.pending.isEmpty)
        }
        try await refresh()
        let metadata = queue.results[source]
        precondition(metadata?.profile?.genre == "House", "Queue: \(queue.results), source: \(source.path), profiles: \(try! FileManager.default.contentsOfDirectory(atPath: cache.appendingPathComponent("Profiles").path))")
        precondition(metadata?.profile?.energy == 6)
        precondition(metadata?.fileGenre == "File tag")
        let requests = cache.appendingPathComponent("Requests")
        let responses = cache.appendingPathComponent("Responses")
        func offline() async throws {
            let start = ProcessInfo.processInfo.systemUptime
            queue.analyzeProfileLocally(source, reanalyze: true, timeout: 10)
            while queue.localProfileJob != nil { try await Task.sleep(nanoseconds: 20_000_000) }
            precondition(queue.localProfileStatus?.contains("offline") == true)
            precondition(ProcessInfo.processInfo.systemUptime - start < 2)
            precondition(!FileManager.default.fileExists(atPath: requests.path))
        }
        try await offline()
        let marker = cache.appendingPathComponent(".worker.online")
        let descriptor = open(marker.path, O_CREAT | O_RDWR, 0o600)
        precondition(descriptor >= 0)
        defer { close(descriptor) }
        try await offline()
        precondition(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        queue.analyzeProfileLocally(source, reanalyze: true, timeout: 3)
        var request: URL?
        for _ in 0..<100 {
            request = (try? FileManager.default.contentsOfDirectory(at: requests, includingPropertiesForKeys: nil))?.first
            if request != nil { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard let file = request else { fatalError("Missing local request") }
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        precondition(payload["path"] as? String == source.path)
        precondition(payload["schema"] as? Int == 1 && payload["created"] is Double)
        queue.analyzeProfileLocally(source, reanalyze: true)
        let reply = responses.appendingPathComponent(file.lastPathComponent)
        try Data("{\"schema\":1,\"status\":\"ready\"}".utf8).write(to: reply, options: .atomic)
        precondition(flock(descriptor, LOCK_UN) == 0)
        while queue.localProfileJob != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(queue.localProfileStatus?.hasPrefix("Verified") == true)
        precondition(!FileManager.default.fileExists(atPath: file.path))
        precondition(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        queue.analyzeProfileLocally(source, reanalyze: true, timeout: 10)
        for _ in 0..<100 {
            if !(try FileManager.default.contentsOfDirectory(atPath: requests.path)).isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(!(try! FileManager.default.contentsOfDirectory(atPath: requests.path)).isEmpty)
        precondition(flock(descriptor, LOCK_UN) == 0)
        while queue.localProfileJob != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(queue.localProfileStatus?.contains("stopped") == true)
        precondition(try! FileManager.default.contentsOfDirectory(atPath: requests.path).isEmpty)
        precondition(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        queue.analyzeProfileLocally(source, reanalyze: true, timeout: 0.1)
        while queue.localProfileJob != nil { try await Task.sleep(nanoseconds: 20_000_000) }
        precondition(queue.localProfileStatus?.contains("timed out") == true)
        precondition(try! FileManager.default.contentsOfDirectory(atPath: requests.path).isEmpty)
        print("PASS: verified cache reuse, local request, ready response, single-flight, missing/stale worker, worker exit and timeout cleanup")
    }
}
SWIFT

swiftc -D DJ_PROFILE_CLIENT_TEST -swift-version 6 -module-cache-path "$temp/modules" \
    "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" "$temp/ProfileBridge.swift" -o "$temp/bridge"
"$temp/bridge" "$temp"
