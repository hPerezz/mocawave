#!/bin/zsh
# What goes to the cloud: copies meet in one track, sets keep their order, and nothing private ends up in the shared part.
set -euo pipefail
repo=${0:A:h:h:h}; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export HOME=$t/home; app=$t/home/app; own="$app/Application Support/Mocawave-1.6"; sup="$app/Application Support/mocawave"; music="$t/home/My Music"
mkdir -p "$own"/{DJAnalysis,DJGroove,DJWaveforms} "$sup" "$app/Preferences" "$music/copy" "$t/stems/a" "$t/midi/a"
for n in 220 330; do ffmpeg -nostdin -v error -f lavfi -i "sine=$n:duration=2" "$music/Song é $n.wav"; done
ffmpeg -nostdin -v error -i "$music/Song é 220.wav" -c copy -metadata title=Other "$music/copy/renamed.wav"
PYTHONDONTWRITEBYTECODE=1 python3 - "$t" "$app" "$music" <<'PY'
import hashlib, json, plistlib, sys
from urllib.parse import quote
t, app, music = sys.argv[1:]; own = f"{app}/Application Support/Mocawave-1.6"
one, two, copy, gone = (f"{music}/{n}.wav" for n in ("Song é 220", "Song é 330", "copy/renamed", "gone"))
put = lambda path, value: json.dump(value, open(path, "w"))
put(f"{own}/DJHeard.json", {copy: {"about": "Calm.", "by": "astra", "recipe": "astra-9/listen-7", "at": "2026-01-02T03:04:05Z", "traits": []}})
put(f"{own}/DJLoudness.json", {one: {"lufs": -9.0, "modified": 1.0, "bytes": 2, "at": 86400.0}})
put(f"{own}/DJAnalysis/x.json", {"path": two, "stamp": {}, "metadata": {"title": "Two", "bpm": 120, "duration": 2.0}})
put(f"{own}/DJTags.json", {"edits": {}, "copinho": {one: {"moods": ["Calm"]}}, "opinions": {two: {"stars": 5, "comment": "Peak"}}, "mixes": {two: {one: {"works": True}}}, "links": [{"a": one, "b": two}], "folders": [{"id": "AA" + "0" * 6 + "-0000-4000-8000-000000000000", "name": "Mine", "why": "", "paths": [one, copy, gone]}]})
marks = lambda time, edited: {"analysis": {"cues": [{"time": time}]}, "detectorVersion": 12, "edited": edited}
put(f"{app}/Application Support/mocawave/cues.json", {hashlib.sha256(p.encode()).hexdigest(): marks(n, n == 2) for n, p in ((1, one), (2, two))} | {hashlib.sha256(one.encode()).hexdigest(): {**marks(1, False), "analysis": {"cues": [{"time": 1}], "heard": {"sections": [], "recipe": "astra-9/sections-7", "at": "2026-01-02T03:04:05Z"}}}})
put(f"{t}/stems/a/manifest.json", {"model": "m", "source": {"path": two}, "stems": [{"name": "bass"}]})
put(f"{t}/midi/a/manifest.json", {"bpm": 120.0, "source": {"path": two}}); open(f"{t}/midi/a/bass.mid", "wb").write(b"MThd")
put(f"{app}/playlists.json", [{"id": "CC" + "0" * 6 + "-0000-4000-8000-000000000000", "name": "P", "tracks": [two, "cloud:abc", copy, gone], "changed": 5.5, "gone": True, "folder": "Rio"}])
link = lambda p: "file://" + quote(p)
night = {"id": "BB" + "0" * 6 + "-0000-4000-8000-000000000000", "name": "Night", "minutes": 60, "bench": [link(copy)], "sources": [link(music)], "anchor": link(two),
         "moments": [{"name": "Start", "tracks": [link(two)]}, {"name": "End", "tracks": [link(one), link(gone)]}], "orders": [[link(one), link(two)]]}
plistlib.dump({"DJLiveSetStore.drafts.v1": json.dumps([night]).encode()}, open(f"{app}/Preferences/wave.mocawave.app.alpha16.plist", "wb"))
PY
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/api/src/cloud_bundle.py" "$t/out.json" --app "$app" --stems "$t/stems" --midi "$t/midi" > "$t/said"
grep -q "set entries whose file is gone': 1" "$t/said"
python3 - "$t" <<'PY'
import json, os, stat, sys
t = sys.argv[1]; b = json.load(open(f"{t}/out.json"))
assert stat.S_IMODE(os.stat(f"{t}/out.json").st_mode) == 0o600
assert len(b["tracks"]) == 2 and len(b["track_files"]) == 3
two = next(x["id"] for x in b["tracks"] if x["title"] == "Two"); one = next(x["id"] for x in b["tracks"] if x["id"] != two)
kinds = {(x["track_id"], x["kind"]): x for x in b["analyses"]}
heard, loud = kinds[one, "heard"], kinds[one, "loudness"]
assert (heard["recipe"], heard["made_at"], heard["data"]) == ("astra-9/listen-7", "2026-01-02T03:04:05Z", {"about": "Calm.", "traits": []}), heard
assert (loud["recipe"], loud["made_at"], loud["data"]) == ("mocawave-loudness/1", "2001-01-02T00:00:00+00:00", {"lufs": -9.0}), loud
assert kinds[one, "sections"]["recipe"] == "astra-9/sections-7" and kinds[one, "sections"]["made_at"] == "2026-01-02T03:04:05Z" and kinds[two, "metadata"]["made_at"]
# Markers corrected by hand stay with whoever corrected them.
assert (two, "sections") not in kinds and next(x["cues"] for x in b["track_tags"] if x["track_id"] == two) == {"cues": [{"time": 2}]}
# Stars and comments are personal: they go beside the tags, never in the shared part.
assert next(x["edited"] for x in b["track_tags"] if x["track_id"] == two) == {"opinion": {"stars": 5, "comment": "Peak"}, "into": {one: {"works": True}}, "goes_with": [one]} and "Peak" not in json.dumps([b["tracks"], b["analyses"]])
assert [(x["moment"], x["track_id"], x["benched"]) for x in b["set_tracks"]] == [("Start", two, False), ("End", one, False), (None, one, True)]
assert b["sets"][0]["data"]["anchor"] == two and b["folders"][0]["tracks"] == [one]
assert b["playlists"] == [{"id": "cc" + "0" * 6 + "-0000-4000-8000-000000000000", "name": "P", "tracks": [two, "abc", one], "changed": 5.5, "gone": True, "folder": "Rio"}], b["playlists"]
assert b["stems"][0]["track_id"] == b["midi"][0]["track_id"] == two and b["midi"][0]["files"] == {"bass.mid": "TVRoZA=="}
assert t + "/home" not in json.dumps(b) and "~/" not in json.dumps([b["tracks"], b["analyses"]])
print("PASS: the cloud bundle is whole, and its shared part names no file")
PY
