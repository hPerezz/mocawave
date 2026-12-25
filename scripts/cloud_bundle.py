#!/usr/bin/env python3
"""Gathers what Mocawave knows on this Mac into one file, ready for the tables in supabase/migrations.

Only reads. Sends nothing. The audio, the chats, the rekordbox library and any key stay out.
    python3 scripts/cloud_bundle.py OUT.json [--stems FOLDER] [--midi FOLDER]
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


def read(path, fallback=None):
    try:
        with open(path, encoding="utf-8") as file:
            return json.load(file)
    except (OSError, ValueError):
        return fallback


def when(seconds):
    return datetime.fromtimestamp(seconds, timezone.utc).isoformat()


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


def gather(app, stem_folders, midi_folders, cache=None, really=None):
    """`cache` remembers what each file is called between calls. `really` says where the folders in `app` are for the
    app, when `app` is a copy of them."""
    cache = {} if cache is None else cache
    at = lambda folder: short(really + folder[len(app):] if really and folder.startswith(app + "/") else folder)
    support, own = f"{app}/Application Support/mocawave", f"{app}/Application Support/Mocawave-1.6"
    store = {name: read(f"{own}/{name}.json", {}) for name in ("DJFiles", "DJLoudness", "DJSignals", "DJSound", "DJHeard", "DJParts", "DJTags")}
    per_track = {name: {v["path"]: v for f in glob.glob(f"{own}/{name}/*.json") if (v := read(f)) and v.get("path")} for name in ("DJAnalysis", "DJGroove", "DJWaveforms")}
    cues = read(f"{support}/cues.json", {})
    overview = read(f"{support}/audio_cache.json", {}).get("entries", {})
    try:
        sets = read(f"{app}/sets.json")
        if sets is None:
            with open(f"{app}/Preferences/wave.mocawave.app.alpha16.plist", "rb") as file:
                sets = json.loads(plistlib.load(file).get("DJLiveSetStore.drafts.v1", b"[]"))
    except OSError:
        sets = []
    made = {"stems": [(os.path.dirname(f), v) for r in stem_folders for f in sorted(glob.glob(f"{r}/*/manifest.json")) if (v := read(f))],
            "midi": [(os.path.dirname(f), v) for r in midi_folders for f in sorted(glob.glob(f"{r}/*/manifest.json")) if (v := read(f))]}

    paths = {p for name in ("DJFiles", "DJLoudness", "DJSignals", "DJSound", "DJHeard", "DJParts") for p in store[name]}
    paths |= {p for v in per_track.values() for p in v}
    paths |= {p for s in sets for p in [*(s.get("bench") or []), *(t for m in s.get("moments") or [] for t in m["tracks"]), *(t for o in s.get("orders") or [] for t in o)]}
    paths |= {v["source"]["path"] for kind in made.values() for _, v in kind if v.get("source", {}).get("path")}
    paths |= {p for f in store["DJTags"].get("folders", []) for p in f["paths"]} | set(store["DJTags"].get("copinho", {}))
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
        found = {"metadata": (meta, None), "energy": (first(store["DJSignals"]), None), "sound": (first(store["DJSound"]), None),
                 "loudness": (first(store["DJLoudness"]), None), "voices": (first(store["DJParts"]), None),
                 "groove": (first(per_track["DJGroove"]), None), "waveform": (first(per_track["DJWaveforms"]), None)}
        heard = first(store["DJHeard"])
        found["heard"] = (heard, (heard or {}).get("by"))
        marks = next((c for p in files if (c := cues.get(hashlib.sha256(p.encode()).hexdigest()))), None)
        found["sections"] = (marks and {**marks["analysis"], **pick(marks, "edited", "detectorVersion")}, None)
        found["overview"] = (next((c for p in files if (c := overview.get(keys[p]))), None), None)
        out["tracks"].append({"id": track, "audio_id": audio, "title": meta.get("title") or os.path.splitext(os.path.basename(files[0]))[0], "artist": meta.get("artist"),
                              "seconds": meta.get("duration"), "bpm": meta.get("bpm"), "camelot": meta.get("key")})
        for kind, (data, by) in found.items():
            data = {k: v for k, v in (data or {}).items() if k not in ("path", "stamp", "size", "bytes", "modified", "fileSize", "modificationDate", "by")}
            if data:
                out["track_analyses"].append({"track_id": track, "kind": kind, "data": data, "made_by": by})
        for path in filter(os.path.isfile, files):
            info = os.stat(path)
            out["track_files"].append({"track_id": track, "path": short(path), "bytes": info.st_size, "format": audio.split(":")[0], "modified": when(info.st_mtime)})
        tags, edits = first(store["DJTags"].get("copinho", {})), first(store["DJTags"].get("edits", {}))
        if tags or edits:
            out["track_tags"].append({"track_id": track, "suggested": tags, "edited": edits})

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
        out["midi"].append({"track_id": track, "folder": at(folder), "bpm": v.get("bpm"), "bar_one": v.get("tick0_seconds"), "parts": v.get("parts"), "files": files, "made_at": v.get("created")})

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
    print("kinds:", dict(collections.Counter(r["kind"] for r in tables.get("track_analyses", []))))
    print("left out:", left or "nothing", f"\n{os.path.getsize(a.out) / 1e6:.1f} MB")
