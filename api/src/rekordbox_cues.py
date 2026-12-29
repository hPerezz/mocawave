"""Translate the same points to rekordbox, ANLZ and OneLibrary. Kind 4 is reserved."""
import json
import uuid
from datetime import datetime, timezone
from pathlib import Path

from pyrekordbox.masterdb.models import ContentCue, DjmdCue
from rekordbox import alive
from rekordbox_tools import require

SLOTS = "ABCDEFGH"
KINDS = (1, 2, 3, 5, 6, 7, 8, 9)


def points(raw):
    require(isinstance(raw, list) and len(raw) <= 18, "Invalid cue list.")
    memory, hot, result = set(), set(), []
    for entry in raw:
        ms, slot = entry["timeMs"], entry.get("slot")
        require(type(ms) is int and 0 <= ms < 86400000, "Invalid cue time.")
        point = dict(type=entry["type"], timeMs=ms, comment=entry.get("comment", "")[:100])
        if point["type"] == "hot":
            require(isinstance(slot, str) and len(slot) == 1 and slot in SLOTS and slot not in hot, "Invalid hot cue.")
            point["slot"] = slot
            hot.add(slot)
        else:
            require(point["type"] == "memory" and slot is None and ms not in memory and len(memory) < 10,
                    "Invalid memory cue.")
            memory.add(ms)
        result.append(point)
    return result


def kind(point):
    return KINDS[SLOTS.index(point["slot"])] if "slot" in point else 0


def collection_points(db, content):
    rows = [c for c in db.get_cue(ContentID=content.ID) if alive(c)]
    result = []
    for c in rows:
        if c.Kind not in (0, *KINDS) or c.InMsec is None or c.InMsec < 0:
            continue
        point = dict(type="hot" if c.Kind else "memory", timeMs=c.InMsec, comment=c.Comment or "")
        if c.Kind:
            point["slot"] = SLOTS[KINDS.index(c.Kind)]
        if c.OutMsec and c.OutMsec > c.InMsec:
            point.update(loopEndMs=c.OutMsec, activeLoop=bool(c.ActiveLoop))
        result.append(point)
    return result


def save_missing(db, c, marks):
    # Never replace a DJ's marker, loop or bank. Existing tracks with cues keep their whole set.
    if not marks or not c.UUID or db.get_cue(ContentID=c.ID).first():
        return []
    index = db.get_content_cue(ContentID=c.ID).first()
    if index and (not alive(index) or index.rb_cue_count or json.loads(index.Cues or "[]")):
        return []
    if any(kind(x) for x in marks):
        c.HotCueAutoLoad = "on"
    return append_points(db, c, marks, index, [])


def append_points(db, c, marks, index, rows):
    """Keep every pre-existing index entry and its corresponding database row intact."""
    now = datetime.now()
    when = now.astimezone(timezone.utc).isoformat(timespec="milliseconds")
    for mark in marks:
        ms = mark["timeMs"]
        data = dict(ID=str(db.generate_unused_id(DjmdCue, is_28_bit=False)), ContentID=c.ID, ContentUUID=c.UUID,
                    InMsec=ms, InFrame=ms*150//1000, InMpegFrame=0, InMpegAbs=0, OutMsec=-1, OutFrame=0,
                    OutMpegFrame=0, OutMpegAbs=0, Kind=kind(mark), Color=255, ColorTableIndex=0,
                    ActiveLoop=0, Comment=mark["comment"], BeatLoopSize=0, CueMicrosec=0, UUID=str(uuid.uuid4()))
        db.add(DjmdCue(**data, created_at=now, updated_at=now))
        rows.append(dict(data, created_at=when, updated_at=when))
    if not index:
        index = ContentCue(ID=c.UUID, ContentID=c.ID, UUID=str(uuid.uuid4()), created_at=now, updated_at=now)
        db.add(index)
    index.Cues = json.dumps(rows, ensure_ascii=False, separators=(",", ":"))
    index.rb_cue_count = len(rows)
    index.updated_at = now
    return sorted((x["Kind"], x["InMsec"]) for x in rows)


def check_local(db, expected):
    for cid, marks in expected.items():
        actual = sorted((p.Kind, p.InMsec) for p in db.get_cue(ContentID=cid))
        index = db.get_content_cue(ContentID=cid).one()
        require(actual == marks and len(actual) == index.rb_cue_count and
                actual == sorted((p["Kind"], p["InMsec"]) for p in json.loads(index.Cues)), "Local cue verification failed.")


def check_device(folder, request, ids, book, db):
    from pyrekordbox.anlz import AnlzFile
    paths = {t["id"]: t["analysisPath"] for t in book["tracks"]}
    for track in request["tracks"]:
        if not track.get("cues"):
            continue
        tid = ids[track["ref"]]
        wanted = sorted((kind(p), p["timeMs"]) for p in track["cues"])
        actual = sorted((c.kind, c.inUsec // 1000) for c in db.get_cue(content_id=tid))
        require(wanted == actual, "OneLibrary cue verification failed.")
        dat = (Path(folder) / paths[tid].lstrip("/")).resolve()
        require(folder.resolve() in dat.parents, "Invalid analysis location.")
        for file, tag_type, limit in ((dat, "PCOB", 3), (dat.with_suffix(".EXT"), "PCO2", 8)):
            tags = AnlzFile.parse_file(file).tags
            actual = sorted((e.hot_cue, e.time) for t in tags if t.type == tag_type for e in t.content.entries)
            expected = sorted((SLOTS.index(p["slot"]) + 1 if "slot" in p else 0, p["timeMs"]) for p in track["cues"])
            require(actual == [p for p in expected if p[0] <= limit], "ANLZ cue verification failed.")
