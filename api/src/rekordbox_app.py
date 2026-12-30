"""Export the ordered lists from the Mac app. Never accept target paths or CLI options."""
import os
import subprocess
import unicodedata
from pathlib import Path

from rekordbox import alive
from rekordbox_cues import points, save_missing
from rekordbox_tools import fold, progress, require

AUDIO = {".wav", ".mp3", ".aiff", ".aif", ".flac", ".m4a", ".aac"}

# The device indexes use note names. A local collection can contain both
# those names and literal Camelot codes, depending on the original imports.
CAMELOT = {
    f"{number}{ring}": note
    for ring, names in (("A", "Abm Ebm Bbm Fm Cm Gm Dm Am Em Bm F#m Dbm"),
                        ("B", "B F# Db Ab Eb Bb F C G D A E"))
    for number, note in enumerate(names.split(), 1)
}


def import_key_id(db, value):
    name = value.strip().replace("♯", "#").replace("♭", "b")
    code = name.upper()
    if code in CAMELOT:
        name = CAMELOT[code]
    else:
        code = next((k for k, note in CAMELOT.items() if note == name), None)
    for candidate in (name, code):
        if candidate:
            row = next((k for k in db.get_key(ScaleName=candidate) if alive(k)), None)
            if row:
                return row.ID
    return None


def selection(lists):
    require(isinstance(lists, list) and 1 <= len(lists) <= 30, "Choose 1 to 30 playlists.")
    tracks, playlists, stamps, paths = [], [], [], {}
    for item in lists:
        title = item["name"].strip()
        require(0 < len(title) <= 120 and all(not unicodedata.category(c).startswith("C") for c in title)
                and all(fold(p["name"]) != fold(title) for p in playlists), "Use distinct, nonempty playlist names.")
        require(1 <= len(item["tracks"]) <= 1000, "Each playlist needs 1 to 1000 tracks.")
        order = []
        for row in item["tracks"]:
            file = Path(row["path"])
            require(file.is_absolute() and file.suffix.lower() in AUDIO and not file.is_symlink()
                    and file.is_file() and os.access(file, os.R_OK), "An audio file is missing or unavailable.")
            path = str(file.resolve())
            if path not in paths:
                stat = file.stat()
                ref = "t" + str(len(tracks))
                paths[path] = ref
                track = dict(path=path, ref=ref, title=(row.get("title") or file.stem)[:255])
                for key in ("artist", "key", "genre"):
                    if row.get(key):
                        track[key] = row[key][:255]
                if type(row.get("bpm")) is int and 0 < row["bpm"] <= 999:
                    track["bpm"] = row["bpm"]
                if type(row.get("duration")) in (float, int) and 0 < row["duration"] < 86400:
                    track["durationSec"] = round(row["duration"])
                if row.get("cues"):
                    track["cues"] = points(row["cues"])
                    track["hotCueAutoLoad"] = any(p["type"] == "hot" for p in track["cues"])
                tracks.append(track)
                stamps.append((stat.st_size, stat.st_mtime_ns))
            order.append(paths[path])
        require(len(order) == len(set(order)), "The playlist repeats a track.")
        playlists.append(dict(name=title, tracks=order))
    return dict(protocol=2, tracks=tracks, playlists=playlists,
                options=dict(root="standard", prune=False, allowRekordboxRunning=False)), stamps


def known(db):
    matches = {}
    for c in db.get_content():
        if c.FolderPath and c.FolderPath.startswith("/"):
            matches.setdefault(unicodedata.normalize("NFC", c.FolderPath), []).append(c)
    return matches


def add_to_library(db, request, phase):
    """Resolve by full path only. Never update an existing track's tags, analysis or cues."""
    lists = request["playlists"]
    names = {fold(p.Name) for p in db.get_playlist(ParentID="root") if alive(p)}
    require(not any(fold(p["name"]) in names for p in lists), "This name is already used in that folder.")
    matches = known(db)
    found, imported = {}, 0
    markers = {}
    progress(phase, 0, len(request["tracks"]))
    for track in request["tracks"]:
        path = track["path"]
        rows = matches.get(unicodedata.normalize("NFC", path), [])
        if rows:
            require(len(rows) == 1 and alive(rows[0]), "Ambiguous or deleted track in rekordbox.")
            c = rows[0]
        else:
            require(subprocess.run(["/usr/bin/afinfo", path], capture_output=True, timeout=15).returncode == 0,
                    "macOS could not read one of the audio files.")
            details = dict(Title=track["title"])
            if "artist" in track:
                artist = db.get_artist(Name=track["artist"]).first() or db.add_artist(track["artist"])
                details["ArtistID"] = artist.ID
            if "durationSec" in track:
                details["Length"] = track["durationSec"]
            if "bpm" in track:
                details["BPM"] = track["bpm"] * 100
            if track.get("key"):
                key_id = import_key_id(db, track["key"])
                if key_id is not None:
                    details["KeyID"] = key_id
            c = db.add_content(path, **details)
            imported += 1
        found[track["ref"]] = c
        added = save_missing(db, c, track.get("cues"))
        if added:
            markers[c.ID] = added
        progress(phase, len(found), len(request["tracks"]))
    checks = []
    for item in lists:
        row = db.create_playlist(item["name"])
        for ref in item["tracks"]:
            db.add_to_playlist(row, found[ref])
        checks.append((row.ID, row.Name, [str(found[i].ID) for i in item["tracks"]]))
    return checks, dict(action="library", destination="Local · rekordbox", count=len(found),
                        imported=imported, names=[p["name"] for p in lists], markers=markers, cues=sum(map(len, markers.values())))
