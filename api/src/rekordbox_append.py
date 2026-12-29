"""Append to private copies of both USB indexes, preserving their independent histories."""
import fcntl
import hashlib
import os
import shutil
import tempfile
from contextlib import contextmanager
from datetime import datetime
from pathlib import Path

from pyrekordbox.onelibrary import Content, OneLibrary
from pyrekordbox.onelibrary.models import Cue
from pyrekordbox.utils import get_rekordbox_pid
from rekordbox_tools import Refused, fold, progress, require
from vendor.rekordbox_pdb import Database
from vendor.rekordbox_pdb.edit import PdbEditor

CATALOG = Path("PIONEER/rekordbox")
INDEXES = ("export.pdb", "exportLibrary.db")
BACKUPS = Path.home() / "Library/Application Support/Mocawave rekordbox/USB Backups"
CHANGED = "USB changed during export. Check the drive and try again."
VERIFY = "USB indexes could not be verified. The original library was not replaced."
BUSY = "USB database is busy. Quit rekordbox, then retry."


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").digest()


def version(root):
    base = root / CATALOG
    require(base.resolve() == base and all((base / n).is_file() and not (base / n).is_symlink()
                                           for n in INDEXES), CHANGED)
    require(not any(os.path.lexists(base / ("exportLibrary.db" + s)) for s in ("-wal", "-shm", "-journal")), BUSY)
    return tuple(digest(base / name) for name in INDEXES)


@contextmanager
def modern(folder):
    db = OneLibrary(folder / "exportLibrary.db")
    try:
        yield db
    finally:
        db.close()
        db.engine.dispose()


def modern_state(db):
    return ({c.content_id: (c.path, c.analysisDataFilePath) for c in db.get_content()},
            {p.playlist_id: (p.name, p.playlist_id_parent, p.sequenceNo,
                             [s.content_id for s in sorted(p.songs, key=lambda s: s.sequenceNo)])
             for p in db.get_playlist()})


def extend_legacy(folder, source, book):
    editor = PdbEditor.from_file(folder / INDEXES[0])
    old = editor.db
    generated = {t.id: t for t in Database.from_file(source / INDEXES[0]).tracks}
    ids = {}
    for row in book["tracks"]:
        t = generated[row["id"]]
        ids[t.id] = editor.add_track(t.title, t.file_path, artist=row["artist"], album=row["album"],
                                     key=row["key"], genre=row["genre"], label=row["label"], comment=t.comment,
                                     analyze_path=t.analyze_path, tempo=t.tempo, duration=t.duration, bitrate=t.bitrate,
                                     sample_rate=t.sample_rate, sample_depth=t.sample_depth, file_size=t.file_size,
                                     rating=t.rating, year=t.year)
    expected = {}
    for entry in book["playlists"]:
        pid = editor.create_playlist(entry["name"])
        expected[pid] = [ids[i] for i in entry["trackIds"]]
        for i, tid in enumerate(expected[pid], 1):
            editor.add_to_playlist(pid, tid, i)
    editor.save(folder / INDEXES[0])
    reread = Database.from_file(folder / INDEXES[0])
    for attr in ("tracks", "artists", "albums", "genres", "keys", "playlist_tree", "playlist_entries",
                 "history_playlists", "history_entries", "artwork", "labels"):
        previous = getattr(old, attr)
        require(getattr(reread, attr)[:len(previous)] == previous, VERIFY)
    return ids, expected


def extend_modern(folder, source, book):
    # The older and newer libraries can disagree even on the same stick. Never infer IDs across them.
    with modern(source) as fresh, modern(folder) as db:
        before, playlists = modern_state(db)
        def cues(database):
            return sorted((c.content_id, c.kind, c.inUsec, c.outUsec, c.cueComment) for c in database.get_cue())
        wanted_cues = cues(db)
        ids = {}
        for row in book["tracks"]:
            incoming = fresh.get_content(content_id=row["id"])
            values = {col.name: getattr(incoming, col.name) for col in Content.__table__.columns
                      if col.name != "content_id" and not col.foreign_keys}
            for field in ("artist", "album", "key", "genre", "label"):
                name = row[field]
                if name:
                    obj = getattr(db, "get_" + field)(name=name).first() or getattr(db, "add_" + field)(name)
                    values["artist_id_artist" if field == "artist" else field + "_id"] = getattr(obj, field + "_id")
            # Omit absent dates. The reader's DateTime adapter does not accept None.
            insert = Content.__table__.insert().values(**{k: v for k, v in values.items() if v is not None})
            ids[row["id"]] = db.session.execute(insert).inserted_primary_key[0]
        for cue in fresh.get_cue():
            values = {col.name: getattr(cue, col.name) for col in Cue.__table__.columns
                      if col.name not in ("cue_id", "content_id") and getattr(cue, col.name) is not None}
            tid = ids[cue.content_id]
            db.session.execute(Cue.__table__.insert().values(content_id=tid, **values))
            wanted_cues.append((tid, cue.kind, cue.inUsec, cue.outUsec, cue.cueComment))
        seq = max((n for _, parent, n, _ in playlists.values() if not parent), default=-1)
        added = {}
        for i, entry in enumerate(book["playlists"], 1):
            playlist = db.add_playlist(entry["name"], seq=seq + i)
            order = [ids[tid] for tid in entry["trackIds"]]
            for n, tid in enumerate(order, 1):
                db.add_playlist_content(playlist.playlist_id, tid, seq=n)
            added[playlist.playlist_id] = (entry["name"], 0, seq + i, order)
        db.commit()
    with modern(folder) as check:
        tracks, lists = modern_state(check)
        extra = {ids[t["id"]]: (t["path"], t["analysisPath"]) for t in book["tracks"]}
        require(tracks == {**before, **extra} and lists == {**playlists, **added}, VERIFY)
        require(cues(check) == sorted(wanted_cues), VERIFY)


def prepare(folder, source, book, inspect):
    names = {fold(p.name) for p in Database.from_file(folder / INDEXES[0]).playlist_tree if not p.parent_id}
    with modern(folder) as db:
        names.update(fold(p.name) for p in db.get_playlist() if not p.playlist_id_parent)
    require(not any(fold(p["name"]) in names for p in book["playlists"]),
            "This playlist name already exists on the USB. Choose another name.")
    ids, expected = extend_legacy(folder, source, book)
    # A second parser must be able to read the changed Device Library by itself.
    with tempfile.TemporaryDirectory() as tmp:
        base = Path(tmp) / CATALOG
        base.mkdir(parents=True)
        shutil.copyfile(folder / INDEXES[0], base / INDEXES[0])
        read = inspect("inspect", tmp)
        playlists = {p["id"]: p for p in read["playlists"]}
        paths = {t["id"]: (t["path"], t["analysisPath"]) for t in read["tracks"]}
        for row in book["tracks"]:
            require(paths[ids[row["id"]]] == (row["path"], row["analysisPath"]), VERIFY)
        for (pid, order), p in zip(expected.items(), book["playlists"]):
            require(playlists[pid]["trackIds"] == order and playlists[pid]["name"] == p["name"], VERIFY)
    extend_modern(folder, source, book)


def payload(root, stage, book):
    """Only move the newly generated audio and ANLZ files. Leave settings, art and history alone."""
    for row in book["tracks"]:
        audio, analysis = (Path(row[field].lstrip("/")) for field in ("path", "analysisPath"))
        require(audio.parts[0] == "Contents" and analysis.parts[:2] == ("PIONEER", "USBANLZ") and
                ".." not in audio.parts + analysis.parts and len(analysis.parts) >= 5, VERIFY)
        for rel in (audio, analysis.parent):
            src, dest = stage / rel, root / rel
            require(src.exists() and src.resolve() == src and dest.resolve() == dest and not os.path.lexists(dest),
                    "A generated file conflicts with an existing USB file. Try again.")
            yield src, dest


def publish(root, stage, book, check_device, inspect, replacement=None):
    """Serialize publishes. Only switch indexes after the files and both edited copies are complete."""
    progress("backup")
    BACKUPS.mkdir(parents=True, mode=0o700, exist_ok=True)
    with (BACKUPS / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        require(check_device() and not get_rekordbox_pid(), BUSY)
        original = version(root)
        if replacement:
            require(original == replacement[0], CHANGED)
        backup = Path(tempfile.mkdtemp(prefix=datetime.now().strftime("%Y%m%d-%H%M%S-"), dir=BACKUPS))
        working = stage / "indexes"
        working.mkdir()
        for name in INDEXES:
            shutil.copyfile(root / CATALOG / name, backup / name)
            shutil.copyfile((replacement[1] if replacement else backup) / name, working / name)
        require(tuple(digest(backup / name) for name in INDEXES) == original, CHANGED)
        try:
            progress("database")
            if replacement:
                require(all(digest(working / n) == digest(replacement[1] / n) for n in INDEXES), VERIFY)
            else:
                prepare(working, stage / CATALOG, book, inspect)
        except Refused:
            raise
        except Exception as error:
            raise Refused(VERIFY) from error
        wanted = tuple(digest(working / name) for name in INDEXES)
        moves = list(payload(root, stage, book))
        require(check_device() and not get_rekordbox_pid() and version(root) == original, CHANGED)
        moved, replaced = [], []
        try:
            progress("publish", 0, len(book["tracks"]))
            for src, dest in moves:
                dest.parent.mkdir(parents=True, exist_ok=True)
                require(not os.path.lexists(dest), CHANGED)
                src.rename(dest)
                moved.append((src, dest))
                # Each track has two moves, the audio file and its analysis directory.
                if len(moved) % 2 == 0:
                    progress("publish", len(moved) // 2, len(book["tracks"]))
            progress("verify")
            require(check_device() and not get_rekordbox_pid() and version(root) == original, CHANGED)
            for name in INDEXES:
                os.replace(working / name, root / CATALOG / name)
                replaced.append(name)
            require(version(root) == wanted, "USB verification failed.")
        except Exception as error:
            try:
                require(check_device() and not get_rekordbox_pid(), BUSY)
                for name in replaced:
                    shutil.copyfile(backup / name, working / name)
                    os.replace(working / name, root / CATALOG / name)
                require(version(root) == original, CHANGED)
                for src, dest in reversed(moved):
                    dest.rename(src)
            except Exception as failure:
                raise Refused(f"USB save unverified. Keep rekordbox closed. USB Backups: {backup.name}") from failure
            raise Refused("USB export stopped. Original indexes restored.") from error
        return backup.name
