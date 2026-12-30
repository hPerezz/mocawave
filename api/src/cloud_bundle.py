#!/usr/bin/env python3
"""Gathers what Mocawave knows on this Mac into one file, ready for the tables in api/supabase/migrations.

Only reads. Sends nothing. The audio, the chats, the rekordbox library and any key stay out.
    python3 api/src/cloud_bundle.py OUT.json [--stems FOLDER] [--midi FOLDER]
"""
import argparse
import base64
import collections
import glob
import hashlib
import json
import os
import plistlib
import re
import sys
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from urllib.parse import unquote

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from audio_id import audio_id, track_id  # noqa: E402

HOME = os.path.expanduser("~")

# The version of each way of listening. Raise it when the instructions, the models or the arithmetic change enough for the
# answers to differ: older ones stay in the cloud, and nobody gets them in place of a new one.
LISTEN, PARTS, SECTIONS, EARS = "listen-1", "parts-1", "sections-1", "mocawave-ears/1"
ASTRA = "gpt-6.3-astra"   # who heard what was made before each answer carried its own recipe
# Measured by the app itself, in Swift. The ones not here carry a version of their own.
RECIPES = {"energy": "track-info/1", "sound": EARS, "loudness": "mocawave-loudness/1", "overview": "mocawave-overview/1", "voices": f"{ASTRA}/{PARTS}"}
NOT_DATA = ("path", "stamp", "size", "bytes", "modified", "fileSize", "modificationDate", "by", "recipe", "at", "version", "detectorVersion", "edited")


def checksum(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, ensure_ascii=False).encode()).hexdigest()[:32]


def read(path, fallback=None):
    try:
        with open(path, encoding="utf-8") as file:
            return json.load(file)
    except (OSError, ValueError):
        return fallback


def when(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat()


def moment(at):
    """Swift counts its dates from 2001; Moca writes them out."""
    return when(at + 978307200) if isinstance(at, (int, float)) else at


def short(path):
    """The account name on this Mac is nobody's business."""
    return "~" + path[len(HOME):] if path.startswith(HOME + "/") else path


def app_key(path):
    """AudioCache.trackKey."""
    size = os.path.getsize(path)
    with open(path, "rb") as file:
        return hashlib.sha256(path.encode() + size.to_bytes(8, "little") + file.read(8192)).hexdigest()


def plain(path):
    """Sets keep links, everything else keeps paths."""
    return unquote(re.sub("^file://(localhost)?", "", path)) if path.startswith("file://") else path


def pick(value, *names):
    return {name: value[name] for name in names if value.get(name) is not None}


def known(path, cache):
    """The two names of a file. Reading the audio is slow, so it is done again only when the file changed."""
    old = cache.get(path)
    try:
        info = os.stat(path)
        stamp = [info.st_size, info.st_mtime]
        if not old or old[:2] != stamp:
            cache[path] = old = [*stamp, audio_id(path), app_key(path)]
    except OSError:   # macOS keeps some folders closed: what was known still holds
        pass
    return old[2:] if old else (None, None)


def gather(app, stem_folders, midi_folders, cache=None, really=None, stamps=None):
    """`cache` remembers what each file is called between calls. `really` says where the folders in `app` are for the
    app, when `app` is a copy of them, and `stamps` when each file changed there: name -> [size, changed]."""
    stamps = stamps or {}
    changed = lambda f: (stamps.get(os.path.relpath(f, app)) or [0, os.path.getmtime(f)])[1]
    cache = {} if cache is None else cache
    at = lambda folder: short(really + folder[len(app):] if really and folder.startswith(app + "/") else folder)
    support, own = f"{app}/Application Support/mocawave", f"{app}/Application Support/Mocawave-1.6"
    store = {name: read(f"{own}/{name}.json", {}) for name in ("DJFiles", "DJLoudness", "DJSignals", "DJSound", "DJHeard", "DJParts", "DJTags")}
    per_track = {name: {v["path"]: {**v, "at": when(changed(f))} for f in glob.glob(f"{own}/{name}/*.json") if (v := read(f)) and v.get("path")} for name in ("DJAnalysis", "DJGroove", "DJWaveforms")}
    cues = read(f"{support}/cues.json", {})
    overview = read(f"{support}/audio_cache.json", {}).get("entries", {})
    try:
        sets = read(f"{app}/sets.json")
        if sets is None:
            with open(f"{app}/Preferences/wave.mocawave.app.alpha16.plist", "rb") as file:
                sets = json.loads(plistlib.load(file).get("DJLiveSetStore.drafts.v1", b"[]"))
    except OSError:
        sets = []
    playlists = read(f"{app}/playlists.json", [])
    made = {"stems": [(os.path.dirname(f), v) for r in stem_folders for f in sorted(glob.glob(f"{r}/*/manifest.json")) if (v := read(f)) and v.get("stems")],
            "midi": [(os.path.dirname(f), v) for r in midi_folders for f in sorted(glob.glob(f"{r}/*/manifest.json")) if (v := read(f)) and not v.get("stems")]}

    paths = {p for name in ("DJFiles", "DJLoudness", "DJSignals", "DJSound", "DJHeard", "DJParts") for p in store[name]}
    paths |= {p for v in per_track.values() for p in v}
    paths |= {p for s in sets for p in [*(s.get("bench") or []), *(t for m in s.get("moments") or [] for t in m["tracks"]), *(t for o in s.get("orders") or [] for t in o)]}
    paths |= {t for p in playlists for t in p["tracks"] if t.startswith("/")}
    paths |= {v["source"]["path"] for kind in made.values() for _, v in kind if v.get("source", {}).get("path")}
    paths |= {p for f in store["DJTags"].get("folders", []) for p in f["paths"]} | set(store["DJTags"].get("copinho", {})) | set(store["DJTags"].get("opinions") or {})
    judged = store["DJTags"].get("mixes") or {}
    paths |= {p for a, others in judged.items() for p in (a, *others)}
    linked = collections.defaultdict(list)
    for link in store["DJTags"].get("links") or []:
        linked[link["a"]].append(link["b"])
        linked[link["b"]].append(link["a"])
    paths |= set(linked)
    paths = {plain(p) for p in paths}
    here = sorted(p for p in paths if os.path.isfile(p))
    with ThreadPoolExecutor(4) as pool:
        names = dict(zip(here, pool.map(lambda p: known(p, cache), here)))
    # On a drive that is not plugged in now: a set must not lose these.
    names.update({p: cache[p][2:] for p in paths if p in cache and p not in names})
    ids, keys = {p: a for p, (a, _) in names.items() if a}, {p: k for p, (_, k) in names.items()}

    out, left = collections.defaultdict(list), collections.Counter()
    left["files no longer on this Mac"] = len(paths) - len(here)
    left["files whose audio could not be found"] = len(names) - len(ids)
    copies = collections.defaultdict(list)
    for path in sorted(ids):
        copies[ids[path]].append(path)
    row = lambda path: track_id(ids[plain(path)]) if path and plain(path) in ids else None

    for audio, files in copies.items():
        track = track_id(audio)
        first = lambda table: next((table[p] for p in files if table.get(p)), None)
        analysis = first(per_track["DJAnalysis"]) or {}
        meta = analysis.get("metadata") or {}
        groove, waveform, heard = first(per_track["DJGroove"]), first(per_track["DJWaveforms"]), first(store["DJHeard"])
        found = {"energy": first(store["DJSignals"]), "sound": first(store["DJSound"]), "loudness": first(store["DJLoudness"]), "voices": first(store["DJParts"]),
                 "metadata": meta and {**meta, "recipe": f"mocawave-file/{analysis.get('version', 0)}", "at": analysis.get("at")},
                 "groove": groove and {**groove, "recipe": f"mocawave-groove/{groove.get('version', 0)}"},
                 "waveform": waveform and {**waveform, "recipe": f"mocawave-waveform/{waveform.get('version', 0)}"},
                 "heard": heard and {"recipe": f"{ASTRA if heard.get('by') == 'astra' else 'claude'}/{LISTEN}", **heard}}
        marks = next((c for p in files if (c := cues.get(hashlib.sha256(p.encode()).hexdigest()))), None)
        mine = marks["analysis"] if marks and marks.get("edited") else None
        # Heard by Astra, or found by the app in the sound.
        ear = marks and marks["analysis"].get("heard") or {}
        found["sections"] = marks and not mine and {**marks["analysis"], "recipe": ear.get("recipe") or f"mocawave-cues/{marks.get('detectorVersion', 0)}",
                                                    "at": ear.get("at") or marks.get("at")}
        found["overview"] = next((c for p in files if (c := overview.get(keys[p]))), None)
        out["tracks"].append({"id": track, "audio_id": audio, "title": meta.get("title") or os.path.splitext(os.path.basename(files[0]))[0], "artist": meta.get("artist"),
                              "seconds": meta.get("duration"), "bpm": meta.get("bpm"), "camelot": meta.get("key")})
        for kind, whole in found.items():
            data = {k: v for k, v in (whole or {}).items() if k not in NOT_DATA}
            if data:
                out["analyses"].append({"track_id": track, "kind": kind, "recipe": whole.get("recipe") or RECIPES[kind], "result": checksum(data),
                                        "data": data, "made_at": moment(whole.get("at"))})
        for path in filter(os.path.isfile, files):
            info = os.stat(path)
            out["track_files"].append({"track_id": track, "path": short(path), "bytes": info.st_size, "format": audio.split(":")[0], "modified": when(info.st_mtime)})
        tags, edits = first(store["DJTags"].get("copinho", {})), first(store["DJTags"].get("edits", {}))
        said = first(store["DJTags"].get("opinions") or {})
        if said:
            edits = {**(edits or {}), "opinion": said}
        into = {to: v for p in files for b, v in (judged.get(p) or {}).items() if (to := row(b))}
        if into:
            edits = {**(edits or {}), "into": into}
        near = sorted({to for p in files for b in linked.get(p, []) if (to := row(b)) and to != track})
        if near:
            edits = {**(edits or {}), "goes_with": near}
        if tags or edits or mine:
            out["track_tags"].append({"track_id": track, "suggested": tags, "edited": edits, "cues": mine})

    for folder, v in made["stems"]:
        if not (track := row(v.get("source", {}).get("path"))):
            left["stems of a track no longer here"] += 1
            continue
        out["stems"].append({"track_id": track, "folder": at(folder), "model": v.get("model"), "sample_rate": v.get("sample_rate"), "parts": v.get("stems", []), "made_at": v.get("created")})
    for folder, v in made["midi"]:
        if not (track := row(v.get("source", {}).get("path"))):
            left["MIDI of a track no longer here"] += 1
            continue
        files = {os.path.basename(f): base64.b64encode(open(f, "rb").read()).decode() for f in sorted(glob.glob(f"{folder}/*.mid"))}
        out["midi"].append({"track_id": track, "folder": at(folder), "bpm": v.get("bpm"), "bar_one": v.get("tick0_seconds"), "parts": v.get("parts"), "files": files, "made_at": v.get("created") or when(os.path.getmtime(f"{folder}/manifest.json"))})

    for s in sets:
        swap = lambda urls: [t for u in urls or [] if (t := row(u))]
        moments = [{**m, "tracks": swap(m["tracks"])} for m in s.get("moments") or []]
        left["set entries whose file is gone"] += sum(len(m["tracks"]) for m in s.get("moments") or []) - sum(len(m["tracks"]) for m in moments)
        data = {**s, "moments": moments, "bench": swap(s.get("bench")), "orders": [swap(o) for o in s.get("orders") or []],
                "sources": [short(plain(x)) for x in s.get("sources") or []]}
        if s.get("anchor"):
            data["anchor"] = row(s["anchor"]) or None
        out["sets"].append({"id": s["id"].lower(), "name": s["name"], "minutes": s.get("minutes"), "data": data})
        order = [(m["name"], t) for m in moments for t in m["tracks"]]
        out["set_tracks"] += [{"set_id": s["id"].lower(), "position": n, "moment": name, "benched": False, "track_id": t} for n, (name, t) in enumerate(order)]
        out["set_tracks"] += [{"set_id": s["id"].lower(), "position": n, "moment": None, "benched": True, "track_id": t} for n, t in enumerate(data["bench"])]
    for p in playlists:
        # A track of another Mac keeps the name the cloud gave it.
        tracks = [t[6:] if t.startswith("cloud:") else row(t) for t in p["tracks"]]
        left["playlist entries whose file is gone"] += tracks.count(None)
        out["playlists"].append({"id": p["id"].lower(), "name": p["name"], "tracks": [t for t in tracks if t], "changed": p["changed"], "gone": bool(p.get("gone")), "folder": p.get("folder")})
    for f in store["DJTags"].get("folders", []):
        out["folders"].append({"id": f["id"].lower(), "name": f["name"], "why": f.get("why"), "tracks": list(dict.fromkeys(t for p in f["paths"] if (t := row(p))))})
    return dict(out), {k: v for k, v in left.items() if v}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("out")
    parser.add_argument("--app", default=f"{HOME}/Library/Containers/wave.mocawave.app.alpha16/Data/Library")
    parser.add_argument("--stems", action="append", default=[])
    parser.add_argument("--midi", action="append", default=[])
    a = parser.parse_args()
    tables, left = gather(a.app, [f"{a.app}/Application Support/mocawave/stems", *a.stems], a.midi)
    with open(os.open(a.out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600), "w", encoding="utf-8") as file:
        json.dump(tables, file, ensure_ascii=False)
    for name, rows in tables.items():
        print(f"{name}: {len(rows)}")
    print("kinds:", dict(collections.Counter(r["kind"] for r in tables.get("analyses", []))))
    print("left out:", left or "nothing", f"\n{os.path.getsize(a.out) / 1e6:.1f} MB")
