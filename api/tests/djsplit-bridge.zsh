#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
cd "$repo"

"${PYTHON:-python3}" -B - "$temp" <<'PYTHON'
from pathlib import Path
import sys

import numpy as np
import soundfile as sf

from api.src.worker.dj_split import run_split

root = Path(sys.argv[1])
source = root / "source.wav"
output = root / "stems"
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


def separate(source_path: Path, output_dir: Path):
    assert source_path == source.resolve()
    for name, audio in samples.items():
        sf.write(output_dir / f"{name}.flac", audio, rate, subtype="PCM_16")


assert not output.exists()
run_split(source, output, "demucs6s", separate)
PYTHON

cat > "$temp/ManifestBridge.swift" <<'SWIFT'
import Foundation

@main struct ManifestBridge {
    static func main() throws {
        let input = URL(fileURLWithPath: CommandLine.arguments[1])
        let output = URL(fileURLWithPath: CommandLine.arguments[2])
        let manifest = try StemManifest.decoder.decode(StemManifest.self, from: Data(contentsOf: input))
        precondition(manifest.version == 2 && manifest.source.sha256 != nil)
        precondition(manifest.stems.count == 6 && manifest.stems.allSatisfy { $0.sha256 != nil })
        try StemManifest.encoder.encode(manifest).write(to: output)
        let roundTrip = try StemManifest.decoder.decode(StemManifest.self, from: Data(contentsOf: output))
        precondition(roundTrip == manifest)
    }
}
SWIFT

swiftc -target "$(uname -m)-apple-macosx12.0" -module-cache-path "$temp/modules" \
    "$repo/macos/Mocawave/AgentAPI.swift" "$temp/ManifestBridge.swift" -o "$temp/bridge"
"$temp/bridge" "$temp/stems/manifest.json" "$temp/swift-manifest.json"

"${PYTHON:-python3}" -B - "$temp" <<'PYTHON'
import hashlib
import json
from pathlib import Path
import sys

from api.src.worker.dj_flac import measure_flac
from api.src.worker.dj_profile import build_profile

root = Path(sys.argv[1])
source = root / "source.wav"
stems = root / "stems"
manifest = json.loads((root / "swift-manifest.json").read_text())
source_hash = hashlib.sha256(source.read_bytes()).hexdigest()
assert manifest["version"] == 2
assert manifest["model"] == "demucs6s"
assert manifest["source"]["sha256"] == source_hash
assert manifest["source"]["size"] == source.stat().st_size
assert manifest["sample_rate"] == 8000
records = {stem["name"]: stem for stem in manifest["stems"]}
assert set(records) == {"vocals", "drums", "bass", "guitar", "piano", "other"}
for name, record in records.items():
    path = stems / f"{name}.flac"
    assert record["file"] == path.name
    assert record["bytes"] == path.stat().st_size
    assert record["sha256"] == hashlib.sha256(path.read_bytes()).hexdigest()
assert len({record["sha256"] for record in records.values()}) == 6

measurement = measure_flac(source, stems, manifest, [(0, 1), (1, 2), (2, 3)])
assert measurement["source_sha256"] == source_hash
for name in ("drums", "bass"):
    assert measurement[f"{name}_sha256"] == records[name]["sha256"]
assert [(section["drums_rms"], section["bass_rms"]) for section in measurement["sections"]] == [
    (0.5, 0.25), (0.03125, 0.25), (0, 0)
]
profile = build_profile(source_hash, None, measurement)
assert profile["source_sha256"] == source_hash
for name in ("drums", "bass"):
    assert profile["stems_provenance"][f"{name}_sha256"] == records[name]["sha256"]
assert [section["tags"] for section in profile["sections"]] == [
    [], ["drums_low_bass_present"], []
]
print("PASS: split manifest Swift round-trip and Python FLAC profile")
PYTHON
