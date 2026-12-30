"""Rehearse playlist edits on a copy, then require a matching preview and a Mac dialog."""
import fcntl
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unicodedata
from datetime import datetime
from pathlib import Path

from pyrekordbox.utils import get_rekordbox_pid
from rekordbox import FOLDER, alive, copy, find, stamp
from rekordbox_tools import Refused, browse, database, fold, progress, require, resolve, search, songs

XML = "masterPlaylists6.xml"
BACKUPS = Path.home() / "Library/Application Support/Mocawave rekordbox/Backups"


def idle(path):
    require(not get_rekordbox_pid(), "Quit rekordbox before preparing or saving a playlist.")
    require(path.name == "master.db" and not path.is_symlink() and path.with_name(XML).is_file()
            and not path.with_name(XML).is_symlink(), "Expected master.db and masterPlaylists6.xml together.")
    require(not any(Path(str(path) + s).exists() for s in ("-wal", "-shm", "-journal")),
            "The database has active or pending changes. Open and quit rekordbox normally, then retry.")


def fingerprint(path):
    digest = hashlib.sha256()
    for file in (path, path.with_name(XML)):
        with file.open("rb") as f:
            for block in iter(lambda: f.read(1024 * 1024), b""):
                digest.update(block)
    return digest.hexdigest()


def clone(path, folder, expected):
    target = folder / "master.db"
    shutil.copy2(path, target)
    shutil.copy2(path.with_name(XML), folder / XML)
    require(fingerprint(target) == expected, "The copy did not match the library. Try again.")
    return target


def confirm(plan):
    if plan["action"] == "revise_hot_cues":
        return ask("Corrigir hot cues no rekordbox local?\n" + "\n".join(
            f"{x['title'][:45]} · {','.join(e['slot'] for e in x['edits'])}" for x in plan["items"])
            + "\nSomente os pads indicados. Backup antes de gravar.")
    if plan["action"] == "sync_cues":
        from rekordbox_sync_cues import message
        return ask(message(plan))
    if plan["action"] in ("organize", "delete"):
        from rekordbox_organize import message
        return ask(message(plan))
    if plan["action"] == "library":
        names = ", ".join(plan["names"])[:240]
        return ask(f"Criar no rekordbox deste Mac?\n{names}\n{plan['count']} faixa(s), {plan['imported']} nova(s) na coleção.\n"
                   f"{plan['cues']} cues novos somente em faixas sem cues. Backup antes da gravação. Mantenha o rekordbox fechado.")
    action = "Criar playlist" if plan["action"] == "create" else "Adicionar ao fim da playlist"
    label = " ".join(plan["name"].split())[:120]
    message = (f"{action} “{label}”\n{len(plan['tracks'])} faixa(s) no rekordbox deste Mac.\n\n"
               "Gravação direta experimental. Um backup será salvo antes. Mantenha o rekordbox fechado.")
    return ask(message)


def ask(message):
    # Data only as argv. Dismissing, timing out or failing to show the dialog all mean no.
    script = '''on run argv
        set choice to display dialog (item 1 of argv) with title "Mocawave 1.6" buttons {"Cancelar", (item 2 of argv)} default button "Cancelar" cancel button "Cancelar" with icon caution giving up after 60
        if not (gave up of choice) then return button returned of choice
    end run'''
    button = "Apagar playlist" if message.startswith("APAGAR a playlist") else "Gravar"
    answer = subprocess.run(["/usr/bin/osascript", "-e", script, message, button], text=True, capture_output=True, timeout=70)
    return answer.returncode == 0 and answer.stdout.strip() == button


def chat_playlist(db, xml, args):
    tracks = resolve(db, args.get("tracks"))
    require(("name" in args) != ("playlist" in args), "Give name to create OR playlist to append.")
    rows = [p for p in db.get_playlist() if alive(p)]
    if "name" in args:
        name = args["name"]
        require(isinstance(name, str) and 1 <= len(name.strip()) <= 120 and
                all(not unicodedata.category(c).startswith("C") for c in name), "Invalid playlist name.")
        name = name.strip()
        parent = None
        if "folder" in args:
            parent = next((p for p in rows if "r" + p.ID == args["folder"] and p.Attribute == FOLDER), None)
            require(parent and xml.get(parent.ID), "Choose a rekordbox folder from rekordbox_playlists.")
        require(not any(p.ParentID == (parent.ID if parent else "root") and fold(p.Name) == fold(name) for p in rows),
                "This name is already used in that folder.")
        playlist = db.create_playlist(name, parent=parent)
        previous = []
    else:
        playlist = next((p for p in rows if "r" + p.ID == args["playlist"]), None)
        require(playlist and playlist.Attribute == 0 and xml.get(playlist.ID) and "folder" not in args,
                "Append only to an existing regular playlist. Omit folder.")
        previous = songs(playlist)
        require(not set(previous).intersection(c.ID for c in tracks), "A track is already in that playlist.")
        require(sorted(s.TrackNo for s in playlist.Songs) == list(range(1, len(previous) + 1)),
                "This playlist has gaps or deleted entries. No changes made.")
        playlist.updated_at = datetime.now()
        xml.update(playlist.ID, updated_at=playlist.updated_at)
    added = [dict(id="rb" + c.ID, artist=c.ArtistName, title=c.Title) for c in tracks]
    expected = previous + [c.ID for c in tracks]
    pid, name = playlist.ID, playlist.Name
    for c in tracks:
        db.add_to_playlist(playlist, c)
    result = dict(action="create" if "name" in args else "append", name=name, playlist="r" + pid,
                  tracks=added, total=len(expected))
    return [(pid, name, expected)], result


def edit(path, args, version, rehearsal=False, approved=None):
    """One database commit. Stage only the target's XML change beside the original."""
    with database(path) as db, tempfile.TemporaryDirectory(dir=path.parent) as stage:
        # Lock before checking the snapshot again. Another writer may have won during confirmation.
        db.session.connection().exec_driver_sql("BEGIN IMMEDIATE")
        require(fingerprint(path) == version, "The library changed. Preview again.")
        xml = db.playlist_xml
        require(xml and xml.automatic_sync == "0", "Missing playlist index or automatic sync is enabled.")
        if "sync" in args:
            if "edits" in args["sync"]:
                from rekordbox_revise import apply_local
            else:
                from rekordbox_sync_cues import apply_local
            checks, result = [], apply_local(db, args["sync"])
            if not rehearsal:
                require({k: v for k, v in result.items() if k != "markers"} == approved,
                        "Matched audio changed. Preview again.")
        elif "manage" in args:
            from rekordbox_organize import local
            checks, result = local(db, args["manage"])
        elif "app" in args:
            from rekordbox_app import add_to_library
            checks, result = add_to_library(db, args["app"], "rehearse" if rehearsal else "library")
            progress("rehearse" if rehearsal else "verify")
        else:
            checks, result = chat_playlist(db, xml, args)
        # pyrekordbox 0.5.0 otherwise rewrites timestamps for unrelated playlists at commit.
        db.playlist_xml = None
        staged = Path(stage) / XML
        if "sync" not in args:
            xml.save(staged)
            shutil.copymode(path.with_name(XML), staged)
        db.commit()
        if "sync" not in args:
            os.replace(staged, path.with_name(XML))
    with database(path) as check:
        if "tree_check" in result:
            from rekordbox_organize import verify_local
            verify_local(check, result.pop("tree_check"))
        if "markers" in result:
            from rekordbox_cues import check_local
            check_local(check, result.pop("markers"))
            if result["action"] == "revise_hot_cues":
                from rekordbox_revise import verify
                verify(check, result["items"])
        for pid, name, expected in checks:
            saved = check.get_playlist(ID=pid)
            require(saved and saved.Name == name and songs(saved) == expected and check.playlist_xml.get(pid),
                    "Could not verify the saved playlist.")
    return result


def change(path, args, write, confirm_name=None):
    idle(path)
    version = fingerprint(path)
    params = {k: v for k, v in args.items() if k != "preview"}
    token = hashlib.sha256(json.dumps([str(path), version, params], sort_keys=True).encode()).hexdigest()
    if write and "app" not in args and "sync" not in args:
        require(args.get("preview") == token, "Request or library changed. Preview again.")
    with tempfile.TemporaryDirectory(prefix="mocawave-rekordbox-") as folder:
        plan = edit(clone(path, Path(folder), version), params, version, rehearsal=True)
    if "sync" in args:
        token = hashlib.sha256(json.dumps([token, plan], sort_keys=True).encode()).hexdigest()
        if write:
            require(args.get("preview") == token, "Selection, cues or library changed. Preview again.")
        if not plan["cues"]:
            return dict(plan, saved=False)
    if plan["action"] == "create":
        del plan["playlist"]  # a rehearsal generated a temporary ID
        plan["folder"] = params.get("folder")
    if not write:
        return dict(plan, saved=False, preview=token)
    if plan["action"] == "delete":
        require(confirm_name == plan["name"], "Repeat the exact playlist name to delete it.")
    progress("confirm")
    require(confirm(plan), "Cancelled. Nothing saved.")
    progress("backup")
    BACKUPS.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (BACKUPS / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        idle(path)
        backup = Path(tempfile.mkdtemp(prefix=datetime.now().strftime("%Y%m%d-%H%M%S-"), dir=BACKUPS))
        clone(path, backup, version)
        idle(path)
        require(fingerprint(path) == version, "The library changed. Preview again.")
        try:
            saved = edit(path, params, version, approved=plan)
        except Exception as error:
            # A DB commit and an XML rename cannot be atomic together. Never retry blindly.
            raise Refused(f"Save unverified. Keep rekordbox closed and check both files. Backup: {backup.name}") from error
        return dict(saved, saved=True, backup=backup.name)


def app_export(args):
    import rekordbox_usb as usb
    from rekordbox_app import selection
    destination = args["destination"]
    if destination == "devices":
        return usb.inspect({})
    progress("prepare")
    request, stamps = selection(args["lists"])
    if destination == "local":
        path = find()
        require(path and path.is_file(), "No rekordbox library found.")
        return change(path, {"app": request, "stamps": stamps}, True)
    require(destination == "mac" or destination.startswith("usb"), "Unknown output.")
    params = dict(device=destination, compatible=args.get("compatible") is True)
    params["preview"] = usb.export(request, stamps, params, ask)["preview"]
    result = usb.export(request, stamps, params, ask)
    return dict(result, count=len(stamps))


def run(name, args):
    if name == "app_export":
        return app_export(args)
    require("app" not in args and "manage" not in args and "sync" not in args, "Invalid request.")
    if name == "rekordbox_revise_hot_cues":
        require(args.get("device") == "local" and "edits" in args and
                set(args) <= {"device","playlist","tracks","edits","preview","candidates"}, "Local edits only.")
        from rekordbox_sync_cues import run as revise
        return revise(args, find, change, ask)
    if name == "rekordbox_sync_cues":
        require("edits" not in args, "Use rekordbox_revise_hot_cues to edit existing pads.")
        from rekordbox_sync_cues import run as sync
        return sync(args, find, change, ask)
    if name in ("rekordbox_organize", "rekordbox_delete_playlist"):
        from rekordbox_organize import run as organize
        return organize(name, args, change, ask, find)
    if name == "rekordbox_export_status":
        from rekordbox_jobs import status
        return status(args["job"])
    if name == "rekordbox_export_usb" and "preview" in args and args.get("background") is True:
        from rekordbox_jobs import start
        return start(args)
    if name == "rekordbox_usb":
        import rekordbox_usb
        return rekordbox_usb.inspect(args)
    path = find()
    require(path and path.is_file(), "No rekordbox library found.")
    if name in ("rekordbox_preview_playlist", "rekordbox_write_playlist"):
        return change(path, args, name == "rekordbox_write_playlist")
    with tempfile.TemporaryDirectory(prefix="mocawave-rekordbox-") as folder:
        before = stamp(path)
        snapshot = copy(path, Path(folder))
        require(stamp(path) == before, "The library changed while reading. Try again.")
        with database(snapshot) as db:
            if name == "rekordbox_search":
                return search(db, args)
            if name in ("rekordbox_playlists", "rekordbox_history"):
                result = browse(db, args, name == "rekordbox_history")
                if name == "rekordbox_playlists" and "id" not in args:
                    # Older clients can keep a stale tools/list even after a connector update.
                    result["folder_management"] = {
                        "tool": "rekordbox_organize", "actions": ["create", "move", "rename", "archive"],
                        "if_tool_missing": "Reconnect Mocawave MCP or start a fresh chat to refresh the tool list."}
                return result
            require(name == "rekordbox_export_usb", "Unknown rekordbox tool.")
            import rekordbox_usb
            request, stamps = rekordbox_usb.request_for(db, args["playlists"], path.parent)
    return rekordbox_usb.export(request, stamps, args, ask)


if __name__ == "__main__":
    try:
        name, args = json.load(sys.stdin)
        if len(sys.argv) == 3 and sys.argv[1] == "--job":
            from rekordbox_jobs import worker
            worker(sys.argv[2], run, args)
            sys.exit()
        result = run(name, args)
    except Refused as error:
        result = {"error": str(error)}
    except Exception:
        result = {"error": "Could not process this rekordbox library. Check its version and permissions."}
    print(json.dumps(result, ensure_ascii=False))
