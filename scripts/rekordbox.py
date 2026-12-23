"""Reads the playlists of the rekordbox on this Mac and prints them as JSON. Run by set-agent.py with the Python that
setup-rekordbox.zsh made.

rekordbox's own files are never opened: the database is copied to a private folder, read there and deleted.
"""
import json, logging, os, shutil, sys, tempfile, time, warnings
from pathlib import Path

warnings.simplefilter("ignore")
logging.disable(logging.CRITICAL)   # the library logs the database key at debug level
from pyrekordbox import config
from pyrekordbox.masterdb import MasterDatabase
from pyrekordbox.masterdb.models import DjmdContent

FOLDER, SMART = 1, 4
PARTS = ("", "-wal")   # the changes rekordbox has not merged yet are in -wal


def find():
    chosen = os.environ.get("MOCA_REKORDBOX_DB")
    if chosen:
        return Path(chosen)
    for version in ("rekordbox7", "rekordbox6"):
        path = (config.get_config(version) or {}).get("db_path")
        if path and Path(path).is_file():
            return Path(path)
    path = Path.home() / "Library/Pioneer/rekordbox/master.db"
    return path if path.is_file() else None


def stamp(path):
    return [(part.stat().st_mtime_ns, part.stat().st_size) if part.exists() else None for part in (Path(f"{path}{end}") for end in PARTS)]


def copy(path, folder):
    """A copy taken while nothing was being written, or the last of a few tries."""
    for _ in range(5):
        before = stamp(path)
        for end in PARTS:
            target = folder / f"master.db{end}"
            target.unlink(missing_ok=True)
            if Path(f"{path}{end}").exists():
                shutil.copyfile(f"{path}{end}", target)
        if stamp(path) == before:
            break
        time.sleep(0.3)
    return folder / "master.db"


def alive(row):
    return not getattr(row, "rb_local_deleted", 0)


def read(path):
    with tempfile.TemporaryDirectory(prefix="mocawave-rekordbox-") as folder:   # only this user can open it
        db = MasterDatabase(path=copy(path, Path(folder)), db_dir=folder, unlock=not os.environ.get("MOCA_REKORDBOX_PLAIN"))
        try:
            tracks = {}
            for row in db.get_content():
                if alive(row) and row.FolderPath and row.FolderPath.startswith("/"):
                    tracks[row.ID] = {"path": row.FolderPath, "title": row.Title or None, "artist": row.ArtistName or None,
                                      "seconds": row.Length or None, "bpm": round(row.BPM / 100) if row.BPM else None,
                                      "key": row.KeyName or None, "exists": os.path.exists(row.FolderPath)}
            lists = []
            for row in sorted((row for row in db.get_playlist() if alive(row)), key=lambda row: row.Seq or 0):
                held = []
                if row.Attribute == SMART:
                    try:
                        held = [found[0] for found in db.get_playlist_contents(row, DjmdContent.ID)]
                    except Exception:
                        continue   # a rule this reader does not know: better no list than a wrong one
                elif row.Attribute != FOLDER:
                    held = [song.ContentID for song in sorted((song for song in row.Songs if alive(song)), key=lambda song: song.TrackNo or 0)]
                lists.append({"id": str(row.ID), "parent": None if row.ParentID in (None, "", "root") else str(row.ParentID),
                              "name": (row.Name or "").strip(), "folder": row.Attribute == FOLDER, "smart": row.Attribute == SMART,
                              "tracks": [song for song in held if song in tracks]})
            used = {song for item in lists for song in item["tracks"]}
            return {"playlists": lists, "tracks": {song: tracks[song] for song in used}}
        finally:
            db.close()
            db.engine.dispose()


if __name__ == "__main__":
    path = find()
    if not path or not path.is_file():
        print(json.dumps({"error": "no_rekordbox"}))
        sys.exit()
    json.dump(read(path), sys.stdout, ensure_ascii=False)
