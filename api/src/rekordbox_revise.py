"""Explicit, compare-before-write local hot cue edits through the MCP backup transaction."""
import json
from datetime import datetime, timezone
from rekordbox import alive
from rekordbox_cues import SLOTS, KINDS, append_points, kind
from rekordbox_sync_cues import Selection, UNSAFE
from rekordbox_tools import require, songs

COLORS = dict(default=0, green=22, red=42, orange=38, blue=1, cyan=9)
STALE = "Pad changed, contains a loop or differs from its index. Preview again."


def validate(edits, duration):
    seen = set()
    for e in edits:
        require(e.get("slot") in list(SLOTS) and e["slot"] not in seen, "Repeated or invalid pad.")
        seen.add(e["slot"])
        require(type(e["beforeMs"]) is int and e["beforeMs"] >= -1 and
                type(e["timeMs"]) is int and 0 <= e["timeMs"] < duration and
                isinstance(e["beforeComment"], str) and isinstance(e["comment"], str)
                and len(e["comment"]) <= 100 and e["comment"].isprintable()
                and e["color"] in COLORS, "Invalid pad parameters.")


def check_before(cue, e):
    if cue is None:
        require(e["beforeMs"] == -1 and e["beforeComment"] == "", STALE)
    else:
        require(cue.InMsec == e["beforeMs"] and (cue.Comment or "") == e["beforeComment"]
                and cue.OutMsec in (None, -1, 0) and not cue.ActiveLoop and not cue.BeatLoopSize, STALE)


def read(db, cid):
    idx = db.get_content_cue(ContentID=cid).one_or_none()
    records = list(db.get_cue(ContentID=cid))
    rows = json.loads(idx.Cues or "[]") if idx else []
    require((not idx or alive(idx) and len(rows) == idx.rb_cue_count) and len(rows) == len(records), UNSAFE)
    lookup = {str(row["ID"]): row for row in rows}
    pads = {}
    for c in records:
        r = lookup.get(str(c.ID))
        require(alive(c) and r and all(r.get(k) == getattr(c,k) for k in ("Kind","InMsec","OutMsec")), UNSAFE)
        if c.Kind in KINDS:
            require(c.Kind not in pads, UNSAFE)
            pads[c.Kind] = c
    return idx, rows, lookup, pads


def apply_local(db, args):
    selection = Selection(args, "Local · rekordbox")
    pid = args["playlist"]
    require(pid.startswith("r") and pid[1:].isdigit(), "Select a regular playlist.")
    playlist = db.get_playlist(ID=pid[1:])
    require(playlist and alive(playlist) and playlist.Attribute == 0, "Playlist unavailable.")
    membership = set(songs(playlist))
    edits = args["edits"]
    require(1 <= len(edits) <= 160 and 1 <= len(args["tracks"]) <= 20, "Invalid selection size.")
    items, markers = [], {}
    for target in dict.fromkeys(e["target"] for e in edits):
        cid = target[2:]
        require(target.startswith("rb") and cid in membership, "Track outside the selected playlist.")
        track = db.get_content(ID=cid)
        require(track and alive(track) and track.UUID and track.FolderPath, UNSAFE)
        from pathlib import Path
        key = selection.match(Path(track.FolderPath))
        require(key is not None, "No byte-identical track in Mocawave.")
        group = [e for e in edits if e["target"] == target]
        validate(group, (track.Length or 0) * 1000)
        idx, rows, lookup, pads = read(db, cid)
        new = []
        for e in group:
            c = pads.get(kind(e))
            check_before(c, e)
            if not c:
                new.append(e)
            else:
                r = lookup[str(c.ID)]
                require((r.get("Comment") or "") == (c.Comment or "") and not r.get("ActiveLoop")
                        and not r.get("BeatLoopSize"), STALE)
        if new:
            append_points(db, track, new, idx, rows)
            db.flush()
            idx, rows, lookup, pads = read(db, cid)
        now = datetime.now()
        for e in group:
            c = pads[kind(e)]
            changes = dict(InMsec=e["timeMs"], InFrame=e["timeMs"]*150//1000,
                           Comment=e["comment"], ColorTableIndex=COLORS[e["color"]])
            if c.InMsec != e["timeMs"]:
                changes.update(InMpegFrame=0, InMpegAbs=0, CueMicrosec=0)
            for field,value in changes.items():
                setattr(c, field, value)
            c.updated_at = now
            lookup[str(c.ID)].update(changes, updated_at=now.astimezone(timezone.utc).isoformat(timespec="milliseconds"))
        idx.Cues = json.dumps(rows, ensure_ascii=False, separators=(",",":"))
        idx.updated_at = now
        markers[cid] = sorted((r["Kind"],r["InMsec"]) for r in rows)
        items.append(dict(id=target, title=track.Title or target, edits=group))
    require(not selection.skipped and selection.seen == set(selection.files), "Unmatched source.")
    return dict(action="revise_hot_cues", destination=selection.destination, items=items,
                cues=len(edits), count=len(items), markers=markers)


def verify(db, items):
    for item in items:
        _, _, lookup, pads = read(db, item["id"][2:])
        for e in item["edits"]:
            c = pads[kind(e)]
            row = lookup[str(c.ID)]
            for field,value in (("InMsec",e["timeMs"]),("ColorTableIndex",COLORS[e["color"]]),("Comment",e["comment"])):
                require(getattr(c,field) == value == row.get(field), UNSAFE)
