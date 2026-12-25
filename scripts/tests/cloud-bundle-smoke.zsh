#!/bin/zsh
# What goes to the cloud: copies meet in one track, sets keep their order, and nothing private ends up in the shared part.
set -euo pipefail
repo=${0:A:h:h:h}; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export HOME=$t/home; app=$t/home/app; own="$app/Application Support/Mocawave-1.6"; sup="$app/Application Support/mocawave"; music="$t/home/My Music"
mkdir -p "$own"/{DJAnalysis,DJGroove,DJWaveforms} "$sup" "$app/Preferences" "$music/copy" "$t/stems/a" "$t/midi/a"
for n in 220 330; do ffmpeg -nostdin -v error -f lavfi -i "sine=$n:duration=2" "$music/Song é $n.wav"; done
ffmpeg -nostdin -v error -i "$music/Song é 220.wav" -c copy -metadata title=Other "$music/copy/renamed.wav"
PYTHONDONTWRITEBYTECODE=1 python3 - "$t" "$app" "$music" <<'PY'
import json, plistlib, sys
from urllib.parse import quote
t, app, music = sys.argv[1:]; own = f"{app}/Application Support/Mocawave-1.6"
one, two, copy, gone = (f"{music}/{n}.wav" for n in ("Song é 220", "Song é 330", "copy/renamed", "gone"))
put = lambda path, value: json.dump(value, open(path, "w"))
put(f"{own}/DJHeard.json", {copy: {"about": "Calm.", "by": "a model", "traits": []}})
put(f"{own}/DJLoudness.json", {one: {"lufs": -9.0, "modified": 1.0, "bytes": 2}})
put(f"{own}/DJAnalysis/x.json", {"path": two, "stamp": {}, "metadata": {"title": "Two", "bpm": 120, "duration": 2.0}})
put(f"{own}/DJTags.json", {"edits": {}, "copinho": {one: {"moods": ["Calm"]}}, "folders": [{"id": "AA" + "0" * 6 + "-0000-4000-8000-000000000000", "name": "Mine", "why": "", "paths": [one, copy, gone]}]})
put(f"{t}/stems/a/manifest.json", {"model": "m", "source": {"path": two}, "stems": [{"name": "bass"}]})
put(f"{t}/midi/a/manifest.json", {"bpm": 120.0, "source": {"path": two}}); open(f"{t}/midi/a/bass.mid", "wb").write(b"MThd")
link = lambda p: "file://" + quote(p)
night = {"id": "BB" + "0" * 6 + "-0000-4000-8000-000000000000", "name": "Night", "minutes": 60, "bench": [link(copy)], "sources": [link(music)], "anchor": link(two),
         "moments": [{"name": "Start", "tracks": [link(two)]}, {"name": "End", "tracks": [link(one), link(gone)]}], "orders": [[link(one), link(two)]]}
plistlib.dump({"DJLiveSetStore.drafts.v1": json.dumps([night]).encode()}, open(f"{app}/Preferences/wave.mocawave.app.alpha16.plist", "wb"))
PY
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/scripts/cloud-bundle.py" "$t/out.json" --app "$app" --stems "$t/stems" --midi "$t/midi" > "$t/said"
grep -q "set entries whose file is gone': 1" "$t/said"
python3 - "$t" <<'PY'
import json, os, stat, sys
t = sys.argv[1]; b = json.load(open(f"{t}/out.json"))
assert stat.S_IMODE(os.stat(f"{t}/out.json").st_mode) == 0o600
assert len(b["tracks"]) == 2 and len(b["track_files"]) == 3
two = next(x["id"] for x in b["tracks"] if x["title"] == "Two"); one = next(x["id"] for x in b["tracks"] if x["id"] != two)
kinds = {(x["track_id"], x["kind"]): x for x in b["track_analyses"]}
assert kinds[one, "heard"]["made_by"] == "a model" and kinds[one, "loudness"]["data"] == {"lufs": -9.0}
assert [(x["moment"], x["track_id"], x["benched"]) for x in b["set_tracks"]] == [("Start", two, False), ("End", one, False), (None, one, True)]
assert b["sets"][0]["data"]["anchor"] == two and b["folders"][0]["tracks"] == [one]
assert b["stems"][0]["track_id"] == b["midi"][0]["track_id"] == two and b["midi"][0]["files"] == {"bass.mid": "TVRoZA=="}
assert t + "/home" not in json.dumps(b) and "~/" not in json.dumps([b["tracks"], b["track_analyses"]])
print("PASS: the cloud bundle is whole, and its shared part names no file")
PY
