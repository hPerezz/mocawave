#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
worker_pid=""
trap 'if [[ -n "$worker_pid" ]]; then kill "$worker_pid" 2>/dev/null || true; wait "$worker_pid" 2>/dev/null || true; fi; rm -rf "$temp"' EXIT
cd "$repo"

cat > "$temp/worker.py" <<'PYTHON'
from pathlib import Path
import sys
import time
import wave

from api.src.worker.dj_worker import process_requests, worker_presence

root = Path(sys.argv[1]).resolve()
source = root / "source.wav"
cache = root / "cache"
cache.mkdir()
with wave.open(str(source), "wb") as audio:
    audio.setparams((1, 2, 8000, 8000, "NONE", "not compressed"))
    audio.writeframes(b"\x01\x00" * 8000)


def analyze(path):
    assert path.resolve() == source
    return {"bpm": 120, "styles": {"house": 0.8}, "energy": 6}


def classify(features, tag, taxonomy):
    assert tag == ""
    return "House", "áudio 0.8 @ 120 BPM"


with worker_presence(cache):
    (root / "worker-ready").touch()
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        process_requests(cache, root, (analyze, classify, {}))
        if list((cache / "Responses").glob("*.json")):
            break
        time.sleep(0.05)
    else:
        raise AssertionError("Worker did not respond")
PYTHON

cat > "$temp/WorkerBridge.swift" <<'SWIFT'
import Foundation

@main struct WorkerBridge {
    @MainActor
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .resolvingSymlinksInPath()
        let source = root.appendingPathComponent("source.wav")
        let cache = root.appendingPathComponent("cache", isDirectory: true)
        let queue = DJAnalysisQueue(cacheDirectory: cache, reader: { _ in
            DJTrackMetadata(title: "Synthetic", artist: nil, duration: 1)
        })

        queue.analyzeProfileLocally(source, timeout: 10)
        for _ in 0..<500 {
            if queue.localProfileJob == nil && queue.pending.isEmpty { break }
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        precondition(queue.localProfileJob == nil && queue.pending.isEmpty)
        precondition(queue.localProfileStatus?.hasPrefix("Verified DJ profile") == true,
                     "Unexpected local profile status: \(queue.localProfileStatus ?? "nil")")
        precondition(queue.results[source]?.profile?.genre == "House")
        precondition(queue.results[source]?.profile?.energy == 6)
        for name in ["Requests", "Responses"] {
            let files = try FileManager.default.contentsOfDirectory(
                atPath: cache.appendingPathComponent(name).path)
            precondition(files.isEmpty, "\(name) contains unexpected files: \(files)")
        }
        print("PASS: real Swift request and Python worker publication, verified profile, and cleanup")
    }
}
SWIFT

swiftc -D DJ_PROFILE_CLIENT_TEST -swift-version 6 -module-cache-path "$temp/modules" \
    "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" "$temp/WorkerBridge.swift" -o "$temp/bridge"
PYTHONPATH="$repo" "${PYTHON:-python3}" -B "$temp/worker.py" "$temp" &
worker_pid=$!
for attempt in {1..100}; do
    [[ -f "$temp/worker-ready" ]] && break
    sleep 0.05
done
[[ -f "$temp/worker-ready" ]]
"$temp/bridge" "$temp"
wait "$worker_pid"
worker_pid=""
