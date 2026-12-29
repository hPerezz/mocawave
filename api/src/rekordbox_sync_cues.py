"""Add missing cues to existing tracks. Only the local connector supplies the app's candidates."""
import fcntl
import hashlib
import json
import os
import shutil
import tempfile
from pathlib import Path

from pyrekordbox.onelibrary.models import Cue
import rekordbox_append as storage
import rekordbox_cue_tags as tags
import rekordbox_usb as usb
from rekordbox import alive
from rekordbox_cues import KINDS, SLOTS, append_points, kind, points
from rekordbox_tools import Refused, require

STALE = "Selection, cues or library changed. Preview again."
UNSAFE = "Unsupported or inconsistent cue index. Check this track in rekordbox."


def message(plan):
    titles = ", ".join(item["title"] for item in plan["items"] if item["add"])
    return (f"Adicionar {plan['cues']} cues em {plan['count']} faixa(s) no destino {plan['destination']}?\n"
            f"{' '.join(titles.split())[:220]}\nInclui cópias idênticas indicadas na prévia. "
            "Cues e loops existentes serão mantidos. Backup antes de gravar. Mantenha o rekordbox fechado.")


class Selection:
    def __init__(self, args, destination):
        self.destination = destination
        self.files, self.seen, self.sizes = {}, set(), set()
        self.items, self.skipped = [], []
        targets = args.get("targets")
        prefix = "rb" if args["device"] == "local" else "ut"
        require(targets is None or isinstance(targets, list) and targets and all(
                isinstance(t, str) and t.startswith(prefix) and t[2:].isdigit() for t in targets),
                "Choose destination track ids from the preview.")
        self.targets = set(targets or [])
        slots = args.get("slots", [*SLOTS, "memory"])
        require(isinstance(slots, list) and slots and all(s in [*SLOTS, "memory"] for s in slots), "Invalid cue slots.")
        rows = args.get("candidates")
        require(isinstance(rows, list) and 1 <= len(rows) <= 200, "Choose 1–200 Mocawave tracks.")
        for row in rows:
            if row.get("skipped"):
                self.skipped.append(row)
                continue
            chosen = [p for p in points(row["cues"]) if p.get("slot", "memory") in slots]
            if not chosen:
                self.skipped.append(dict(track=row["track"], skipped="No cues in selection"))
                continue
            key = row["sha256"]
            if key in self.files:
                require(self.files[key]["cues"] == chosen, "Identical audio has different cues. Choose one source track.")
                self.files[key]["sources"].append(row["track"])
            else:
                self.files[key] = dict(cues=chosen, sources=[row["track"]], title=row["title"])
            self.sizes.add(row["bytes"])

    def match(self, path):
        if not path.is_file() or not os.access(path, os.R_OK) or path.stat().st_size not in self.sizes:
            return None
        key = storage.digest(path).hex()
        if key in self.files:
            self.seen.add(key)
            return key

    def merge(self, key, target, before):
        """One pad per letter, at most ten memories. Nothing ever evicts a DJ's loop."""
        source = self.files[key]
        pads = {slot for slot, _, _ in before if slot}
        times = [time for slot, time, _ in before if not slot]
        added, kept = [], []
        for cue in source["cues"]:
            slot, time = tags.number(cue), cue["timeMs"]
            if slot in pads:
                kept.append(cue["slot"])
            elif not slot and (len(times) >= 10 or any(abs(time - old) <= 1 for old in times)):
                kept.append("memory")
            else:
                added.append(cue)
                if not slot:
                    times.append(time)
        self.items.append(dict(id=target, sources=source["sources"], title=source["title"], add=added, kept=kept))
        return added

    def result(self):
        require(self.targets.issubset(item["id"] for item in self.items), "A selected destination has no matching source. Preview again.")
        for key, row in self.files.items():
            if key not in self.seen:
                self.skipped.append(dict(sources=row["sources"], title=row["title"], skipped="No readable byte-identical audio"))
        self.items.sort(key=lambda x: x["id"])
        return dict(action="sync_cues", destination=self.destination, items=self.items, skipped=self.skipped,
                    cues=sum(len(item["add"]) for item in self.items), count=sum(bool(x["add"]) for x in self.items))


def pad(kind_id):
    require(kind_id in (0, *KINDS), UNSAFE)
    return KINDS.index(kind_id) + 1 if kind_id else 0


def apply_local(db, args):
    selection = Selection(args, "Local · rekordbox")
    markers = {}
    for track in db.get_content():
        if selection.targets and "rb" + track.ID not in selection.targets:
            continue
        if not alive(track) or not track.FolderPath or not track.FolderPath.startswith("/"):
            continue
        key = selection.match(Path(track.FolderPath))
        if not key:
            continue
        index = db.get_content_cue(ContentID=track.ID).one_or_none()
        rows = json.loads(index.Cues or "[]") if index else []
        stored = list(db.get_cue(ContentID=track.ID))
        require(track.UUID and all(alive(p) for p in stored) and (not index or
                (alive(index) and len(rows) == index.rb_cue_count)), UNSAFE)
        require(sorted((p.ID, p.Kind, p.InMsec, p.OutMsec) for p in stored) ==
                sorted((str(r["ID"]), r["Kind"], r["InMsec"], r.get("OutMsec")) for r in rows), UNSAFE)
        before = [(pad(p.Kind), p.InMsec, p.OutMsec) for p in stored]
        incoming = selection.merge(key, "rb" + track.ID, before)
        if incoming:
            markers[track.ID] = append_points(db, track, incoming, index, rows)
    return dict(selection.result(), markers=markers)


def safe(root, name, prefix):
    path = root / name.lstrip("/")
    require(path.is_relative_to(root / prefix) and path.resolve() == path and path.is_file(), storage.CHANGED)
    return path


def cue_rows(db, tid):
    return [(pad(c.kind), c.inUsec // 1000, c.outUsec // 1000 if c.outUsec and c.outUsec > c.inUsec else -1)
            for c in db.get_cue(content_id=tid)]


def insert(db, track, incoming):
    for point in incoming:
        ms = point["timeMs"]
        db.session.execute(Cue.__table__.insert().values(
            content_id=track.content_id, kind=kind(point), colorTableIndex=0, cueComment=point["comment"],
            isActiveLoop=0, beatLoopNumerator=0, beatLoopDenominator=0, inUsec=ms * 1000, outUsec=-1,
            in150FramePerSec=ms * 150 // 1000, out150FramePerSec=-1))
    # Auto-load is also stored in export.pdb. Preserve the DJ's preference in both indexes.


def stage_usb(root, stage, selection):
    """Resolve each index by path independently. IDs need not agree between catalogues."""
    library = storage.CATALOG / "exportLibrary.db"
    (stage / storage.CATALOG).mkdir(parents=True)
    shutil.copyfile(root / library, stage / library)
    legacy = storage.Database.from_file(root / storage.CATALOG / "export.pdb")
    original, expected, audio = {}, {}, {}
    with storage.modern(stage / storage.CATALOG) as db:
        state = storage.modern_state(db)
        modern = {}
        for track in db.get_content():
            modern.setdefault((track.path, track.analysisDataFilePath), []).append(track)
        for row in legacy.tracks:
            if selection.targets and "ut" + str(row.id) not in selection.targets:
                continue
            if row.file_size and row.file_size not in selection.sizes:
                continue
            file = safe(root, row.file_path, "Contents")
            key = selection.match(file)
            if not key:
                continue
            matches = modern.get((row.file_path, row.analyze_path), [])
            require(len(matches) == 1 and row.analyze_path.endswith(".DAT") and
                    sum(other.analyze_path == row.analyze_path for other in legacy.tracks) == 1 and
                    sum(path == row.analyze_path for _, path in state[0].values()) == 1, tags.MISMATCH)
            track = matches[0]
            tid = track.content_id
            before = cue_rows(db, tid)
            incoming = selection.merge(key, "ut" + str(row.id), before)
            selection.items[-1]["hotCueAutoLoad"] = bool(track.isHotCueAutoLoadOn)
            if not incoming:
                continue
            audio[file] = key
            after = before + [(tags.number(p), p["timeMs"], -1) for p in incoming]
            for suffix in (".DAT", ".EXT"):
                src = safe(root, str(Path(row.analyze_path).with_suffix(suffix)), "PIONEER/USBANLZ")
                rel = src.relative_to(root)
                require(rel not in original and src.stat().st_size <= 64 * 1024 * 1024, UNSAFE)
                original[rel] = storage.digest(src)
                tags.verify(src, before)
                data = src.read_bytes()
                require(hashlib.sha256(data).digest() == original[rel], STALE)
                result = tags.rewrite(data, suffix == ".EXT", incoming)
                if result == data:
                    continue
                dest = stage / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(result)
                tags.verify(dest, after)
            insert(db, track, incoming)
            expected[tid] = sorted(after)
        if expected:
            db.commit()
    if expected:
        with storage.modern(stage / storage.CATALOG) as check:
            require(storage.modern_state(check) == state, storage.VERIFY)
            for tid, wanted in expected.items():
                require(sorted(cue_rows(check, tid)) == wanted, storage.VERIFY)
    original[library] = storage.digest(root / library)
    return original, audio


def publish(root, stage, original, check):
    """Stage verified files beside the library, back up on the Mac, restore on a failed switch."""
    base = storage.BACKUPS
    base.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (base / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        check()
        backup = Path(tempfile.mkdtemp(prefix="cues-", dir=base))
        changed = [rel for rel in original if (stage / rel).is_file()]
        with tempfile.TemporaryDirectory(prefix=".mocawave-cues-", dir=root) as tmp:
            pending = Path(tmp)
            for rel in changed:
                (backup / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(root / rel, backup / rel)
                require(storage.digest(backup / rel) == original[rel], STALE)
                (pending / rel).parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(stage / rel, pending / rel)
                require(storage.digest(pending / rel) == storage.digest(stage / rel), storage.VERIFY)
            check()
            replaced = []
            try:
                for rel in changed:
                    require((root / rel).resolve() == root / rel and storage.digest(root / rel) == original[rel], STALE)
                    os.replace(pending / rel, root / rel)
                    replaced.append(rel)
                    require(storage.digest(root / rel) == storage.digest(stage / rel), storage.VERIFY)
            except Exception as error:
                try:
                    require(not storage.get_rekordbox_pid() and root.stat().st_dev == pending.stat().st_dev, storage.BUSY)
                    for rel in reversed(replaced):
                        require((root / rel).resolve() == root / rel and storage.digest(root / rel) == storage.digest(stage / rel), STALE)
                        shutil.copyfile(backup / rel, pending / rel)
                        os.replace(pending / rel, root / rel)
                        require(storage.digest(root / rel) == original[rel], storage.VERIFY)
                except Exception as failure:
                    raise Refused(f"USB save unverified. Keep rekordbox closed. USB Backups: {backup.name}") from failure
                raise Refused("Cue update stopped. Original files restored.") from error
    return backup.name


def run(args, find, change, ask):
    device = args["device"]
    params = {k: v for k, v in args.items() if k != "preview"}
    if device == "local":
        path = find()
        require(path and path.is_file(), "No local rekordbox library.")
        return change(path, dict(sync=params, preview=args.get("preview")), "preview" in args)
    root, info = usb.device(device)
    require(info["can_export"] and info.get("existing"), "Choose a writable USB with both DJ libraries.")
    require(not storage.get_rekordbox_pid(), storage.BUSY)
    before = storage.version(root)
    mounted = root.stat().st_dev
    selection = Selection(params, info["name"])
    with tempfile.TemporaryDirectory(prefix="mocawave-cue-plan-") as folder:
        stage = Path(folder)
        original, audio = stage_usb(root, stage, selection)

        def check():
            require(usb.device(device)[0] == root and root.stat().st_dev == mounted and not storage.get_rekordbox_pid(), storage.BUSY)
            require(storage.version(root) == before and
                    all((root / rel).resolve() == root / rel and storage.digest(root / rel) == digest
                        for rel, digest in original.items()) and
                    all(file.resolve() == file and storage.digest(file).hex() == key for file, key in audio.items()), STALE)

        check()
        plan = selection.result()
        stamps = {str(name): value.hex() for name, value in original.items()}
        token = hashlib.sha256(json.dumps([params, plan, stamps, before[0].hex()], sort_keys=True).encode()).hexdigest()
        if "preview" not in args:
            return dict(plan, saved=False, **({"preview": token} if plan["cues"] else {}))
        require(args["preview"] == token and plan["cues"], STALE)
        require(ask(message(plan)), "Cancelled. Nothing saved.")
        backup = publish(root, stage, original, check)
        return dict(plan, saved=True, backup=backup)
