"""Local MCP tools. Run once per request in the existing pyrekordbox environment."""
import hashlib
import json
import os
import re
import sys
import unicodedata
from contextlib import contextmanager

from rekordbox import FOLDER, SMART, DjmdContent, MasterDatabase, alive


class Refused(Exception):
    pass


def progress(phase, current=0, total=0):
    """Only the streaming app request opts in. MCP expects a single JSON answer."""
    if len(sys.argv) == 3 and sys.argv[1] == "--job":
        from rekordbox_jobs import save
        try:
            save(sys.argv[2], dict(state="running", phase=phase, current=current, total=total))
        except OSError:
            pass  # Reporting must not interrupt publishing the indexes.
    elif sys.argv[1:] == ["--progress"]:
        print(json.dumps(dict(phase=phase, current=current, total=total)), flush=True)


def require(ok, message):
    if not ok:
        raise Refused(message)


@contextmanager
def database(path):
    db = MasterDatabase(path=path, db_dir=path.parent, unlock=not os.getenv("MOCA_REKORDBOX_PLAIN"))
    try:
        yield db
    finally:
        db.close()
        db.engine.dispose()


def fold(text):
    return unicodedata.normalize("NFC", text or "").strip().casefold()


def track(row):
    return dict(id="rb" + row.ID, title=row.Title, artist=row.ArtistName, genre=row.GenreName,
                bpm=row.BPM / 100 if row.BPM else None, key=row.KeyName, stars=row.Rating or 0,
                plays=row.DJPlayCount or 0, seconds=row.Length, comment=row.Commnt,
                local=bool(row.FolderPath and row.FolderPath.startswith("/")))


def page(rows, args):
    start, size = args.get("offset", 0), args.get("limit", 50)
    require(type(start) is int and start >= 0 and type(size) is int and 1 <= size <= 100,
            "Use offset >= 0 and limit between 1 and 100.")
    return dict(total=len(rows), offset=start, items=rows[start:start + size])


def inventory(rows, args, available, source):
    """Hash the whole ordered selection, not just this page. No paths leave the reader."""
    used = {key for row in rows for key in row.get("tracks", [])}
    missing = {key for key in used if not available(key)}
    version = hashlib.sha256(json.dumps([source, rows, sorted(missing)], sort_keys=True).encode()).hexdigest()
    require(args.get("version", version) == version, "Playlist inventory changed. Read the first page again.")
    result = page(rows, args)
    visible = {key for row in result["items"] for key in row.get("tracks", [])}
    return dict(result, source=source, version=version, missing=sorted(visible & missing), uniqueTracks=len(used))


def search(db, args):
    for key in ("query", "key"):
        require(isinstance(args.get(key, ""), str), f"{key} must be text.")
    query, key = fold(args.get("query")), fold(args.get("key"))
    low, high, stars = args.get("bpm_min", 0), args.get("bpm_max", 9999), args.get("stars_min", 0)
    require(all(type(n) in (int, float) and 0 <= n <= 9999 for n in (low, high)) and low <= high
            and type(stars) is int and 0 <= stars <= 5, "Check the BPM range and stars (0 to 5).")
    rows = []
    for c in db.get_content().order_by(DjmdContent.ID):
        if not alive(c) or (c.Rating or 0) < stars or key and fold(c.KeyName) != key:
            continue
        if "bpm_min" in args or "bpm_max" in args:
            if not c.BPM or not low <= c.BPM / 100 <= high:
                continue
        if query and not any(query in fold(s) for s in (c.Title, c.ArtistName, c.GenreName, c.Commnt)):
            continue
        rows.append(c)
    result = page(rows, args)
    result["items"] = [track(c) for c in result["items"]]
    return result


def songs(row):
    return [s.ContentID for s in sorted(row.Songs, key=lambda s: s.TrackNo or 0) if alive(s)]


def browse(db, args, history):
    tree = args.get("inventory") is True or "version" in args
    require(not tree or not history and "id" not in args, "Use inventory on the playlist tree only.")
    prefix = "h" if history else "r"
    rows = [r for r in (db.get_history() if history else db.get_playlist()) if alive(r)]
    if "id" in args:
        row = next((r for r in rows if prefix + r.ID == args["id"]), None)
        require(row and row.Attribute != FOLDER, "Choose an existing playlist or session, not a folder.")
        ids = ([c[0] for c in db.get_playlist_contents(row, DjmdContent.ID)] if not history and row.Attribute == SMART
               else songs(row))
        result = page(ids, args)
        result["name"] = row.Name
        result["items"] = [track(c) if (c := db.get_content(ID=i)) and alive(c) else {"unavailable": True}
                           for i in result["items"]]
        return result
    if history:
        rows.sort(key=lambda r: (r.DateCreated or "", r.ID), reverse=True)
        return page([dict(id="h" + r.ID, name=r.Name, date=r.DateCreated, count=len(songs(r)))
                     for r in rows if r.Attribute != FOLDER], args)
    rows.sort(key=lambda r: (r.ParentID or "", r.Seq or 0, r.ID))
    result = [dict(id="r" + r.ID, name=r.Name, folder=r.Attribute == FOLDER, smart=r.Attribute == SMART,
                      parent="r" + r.ParentID if r.ParentID and r.ParentID != "root" else None,
                      count=len(songs(r)) if r.Attribute == 0 else None) for r in rows]
    if not tree:
        return page(result, args)
    for row, item in zip(rows, result):
        if row.Attribute == 0:
            item["tracks"] = ["rb" + i for i in songs(row)]
        elif row.Attribute == SMART:
            item["dynamic"] = True  # not a static ordering. Read it separately by id.
    paths = {"rb"+r.ID: r.FolderPath for r in db.get_content() if alive(r) and r.FolderPath and r.FolderPath.startswith("/")}
    return inventory(result, args, lambda key: key in paths and os.path.isfile(paths[key]) and os.access(paths[key], os.R_OK), "local")


def resolve(db, ids):
    """DJTrackNames.swift uses the first 7 or more SHA256 digits of the standardized file path."""
    require(isinstance(ids, list) and 1 <= len(ids) <= 500 and all(
        isinstance(i, str) and re.fullmatch(r"rb[0-9]+|t[0-9a-f]{7,64}", i) for i in ids),
        "Give 1 to 500 track ids from rekordbox_search or Mocawave.")
    local = [c for c in db.get_content() if alive(c) and c.FolderPath and c.FolderPath.startswith("/")]
    by_id = {"rb" + c.ID: c for c in local}
    hashes = [(hashlib.sha256(os.path.normpath(c.FolderPath).encode()).hexdigest(), c) for c in local]
    tracks = []
    for i in ids:
        if i.startswith("t"):
            matches = [c for digest, c in hashes if digest.startswith(i[1:])]
            require(len(matches) == 1, f"{i} has no unique local match. Use rekordbox_search to check.")
            tracks.append(matches[0])
        else:
            require(i in by_id, f"{i} is not a local track in this collection.")
            tracks.append(by_id[i])
    require(len({c.ID for c in tracks}) == len(ids), "The request repeats a track.")
    return tracks
