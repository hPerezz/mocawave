#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cd "$repo"

default_python=python3
if [[ -x ../../midi-agent/.venv/bin/python ]]; then
    default_python=../../midi-agent/.venv/bin/python
fi

"${PYTHON:-$default_python}" -B - "$temp" <<'PYTHON'
from pathlib import Path
import sys
import json

import numpy as np
import soundfile as sf

from api.src.worker.dj_split import run_split

from api.src.worker.dj_publish import publish_profile

root = Path(sys.argv[1]).resolve()
source = root / "source.wav"
directory = root / "cache" / "Profiles"
directory.mkdir(parents=True)
rate = 8000
samples = {
    "vocals": np.repeat([0.015625, 0.015625, 0], rate),
    "drums": np.repeat([0.5, 0.03125, 0], rate),
    "bass": np.repeat([0.25, 0.25, 0], rate),
    "guitar": np.repeat([0.03125, 0.0625, 0], rate),
    "piano": np.repeat([0.0625, 0.03125, 0], rate),
    "other": np.repeat([0.03125, 0.015625, 0], rate),
}
sf.write(source, sum(samples.values()), rate, subtype="PCM_16")
stems = root / "stems"


def separate(source_path, output_dir):
    assert source_path == source
    for name, audio in samples.items():
        sf.write(output_dir / f"{name}.flac", audio, rate, subtype="PCM_16")


run_split(source, stems, "demucs6s", separate)
manifest = json.loads((stems / "manifest.json").read_text())


def analyze(path):
    assert path == source
    return {"bpm": 120, "styles": {"house": 0.8}, "energy": 6}


def classify(features, tag, taxonomy):
    assert tag == ""
    return "House", "áudio 0.8 @ 120 BPM"


mix_only_dir = root / "mix-only"
mix_only_dir.mkdir()
mix_only = publish_profile(source, mix_only_dir, analyze, classify, {})
profile = publish_profile(source, directory, analyze, classify, {}, stem_dir=stems,
                          manifest=manifest, ranges=[(0, 1), (1, 2), (2, 3)])
assert profile.name == mix_only.name
previous = profile.read_bytes()
# Change the bass while retaining a valid FLAC but violating its manifest hash.
sf.write(stems / "bass.flac", samples["drums"], rate, subtype="PCM_16")
try:
    publish_profile(source, directory, analyze, classify, {}, stem_dir=stems,
                    manifest=manifest, ranges=[(0, 1), (1, 2), (2, 3)])
except ValueError:
    pass
else:
    raise AssertionError("mismatched stems accepted")
assert profile.read_bytes() == previous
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
            DJTrackMetadata(title: "Synthetic", artist: nil, duration: 3, fileGenre: "File tag")
        })
        func refresh() async throws {
            queue.enqueue([source])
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
        precondition(metadata?.profile?.tags == ["drums_low_bass_present"])

        let mixOnly = root.appendingPathComponent("mix-only")
        let files = try FileManager.default.contentsOfDirectory(at: mixOnly, includingPropertiesForKeys: nil)
        precondition(files.count == 1)
        let destination = cache.appendingPathComponent("Profiles").appendingPathComponent(files[0].lastPathComponent)
        try Data(contentsOf: files[0]).write(to: destination, options: .atomic)
        try await refresh()
        precondition(queue.results[source]?.profile?.genre == "House")
        precondition(queue.results[source]?.profile?.energy == 6)
        precondition(queue.results[source]?.profile?.tags == [])
        print("PASS: stem-backed, mismatched-stem rejection, and mix-only refresh through Python and Swift")
    }
}
SWIFT

swiftc -swift-version 6 -module-cache-path "$temp/modules" \
    "$repo/macos/Mocawave/Camelot.swift" "$repo/macos/Mocawave/DJAnalysisQueue.swift" "$temp/ProfileBridge.swift" -o "$temp/bridge"
"$temp/bridge" "$temp"
