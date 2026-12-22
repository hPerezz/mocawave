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

from backend.dj_publish import publish_profile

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
        queue.enqueue([source])
        for _ in 0..<500 {
            if queue.pending.isEmpty { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        precondition(queue.pending.isEmpty)
        let metadata = queue.results[source]
        precondition(metadata?.profile?.genre == "House", "Queue: \(queue.results), source: \(source.path), profiles: \(try! FileManager.default.contentsOfDirectory(atPath: cache.appendingPathComponent("Profiles").path))")
        precondition(metadata?.profile?.energy == 6)
        precondition(metadata?.fileGenre == "File tag")
        print("PASS: Python profile publication and verified Swift queue enrichment")
    }
}
SWIFT

swiftc -swift-version 6 -module-cache-path "$temp/modules" \
    "$repo/Mocawave/DJAnalysisQueue.swift" "$temp/ProfileBridge.swift" -o "$temp/bridge"
"$temp/bridge" "$temp"
