#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h:h}
pipeline=${1:-$repo/../../dj-stack/pipeline}
pipeline=${pipeline:A}
cd "$repo"

"$pipeline/.venv/bin/python" -B - "$pipeline" <<'PY'
import hashlib
from pathlib import Path
import sys
import tempfile
import wave

from api.src.worker.dj_mix import analyze_profile

pipeline = Path(sys.argv[1])
sys.path.insert(0, str(pipeline))
from djpipe.classify import classify, load_taxonomy

taxonomy = load_taxonomy(pipeline / "taxonomy.yaml")

with tempfile.TemporaryDirectory() as temp:
    source = Path(temp) / "mix.wav"
    with wave.open(str(source), "wb") as wav:
        wav.setparams((1, 2, 8000, 0, "NONE", "not compressed"))
        wav.writeframes(b"\0\0" * 8000)

    def check(features, expected_genre, expected_why=None):
        def analyze(path):
            assert path == source.resolve(), path
            return features

        profile = analyze_profile(source, analyze, classify, taxonomy)
        assert profile["source_sha256"] == hashlib.sha256(source.read_bytes()).hexdigest(), profile
        if expected_genre is None:
            assert profile["genre"] is None, profile
        else:
            assert profile["genre"]["value"] == expected_genre, profile
            assert profile["genre"]["why"] == expected_why, profile
        assert profile["energy"]["value"] == 6, profile
        print(f"PASS: bpm={features['bpm']}, genre={expected_genre}, energy=6")

    baseline = {"bpm": 120, "styles": {"Electronic---Deep House": 0.75}, "energy": 6}
    tagged = classify(baseline, "tech house", taxonomy)
    assert tagged == ("Tech House", "tag 'tech house'"), tagged
    check(baseline, "Organic & Afro Deep", "áudio 0.75 @ 120 BPM")
    check({"bpm": 120, "styles": {"Electronic---Deep House": 0.05}, "energy": 6}, None)
    competing_styles = {"Electronic---Deep House": 0.54, "Electronic---Tech House": 0.40}
    check({"bpm": 124, "styles": competing_styles, "energy": 6}, "Organic & Afro Deep", "áudio 0.54 @ 124 BPM")
    check({"bpm": 130, "styles": competing_styles, "energy": 6}, "Tech House", "áudio 0.40 @ 130 BPM")
PY
