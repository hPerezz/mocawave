"""Inspect copies of device catalogs. Build new playlists in isolation before adding them to a device."""
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import tempfile
import threading
import wave
import uuid
from pathlib import Path

from pyrekordbox.utils import get_rekordbox_pid
from rekordbox import alive
from rekordbox_cues import check_device, collection_points
from rekordbox_tools import Refused, inventory, page, progress, require, songs

CLI = Path(__file__).resolve().parents[1] / ".local/rbx-cli"
if not CLI.is_file():
    CLI = Path(os.getenv("MOCA_REKORDBOX_READER") or Path.home() / "Library/Application Support/Mocawave rekordbox") / "bin/rbx-cli"
EXPORTS = Path.home() / "Music/Mocawave/USB Exports"
SYSTEM = {".Spotlight-V100", ".Trashes", ".fseventsd", ".DS_Store", ".TemporaryItems"}


def cli(*args, request=None):
    require(CLI.is_file(), "Install the optional exporter with zsh scripts/setup-rekordbox-usb.zsh.")
    command = [str(CLI), "--json", "usb", *args]
    last = None
    with subprocess.Popen(command, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL) as process:
        timer = threading.Timer(3600, process.kill)
        timer.start()
        try:
            with process.stdin:
                if request:
                    process.stdin.write(json.dumps(request) + "\n")
            for line in process.stdout:
                last = json.loads(line)
                if not request or last.get("type") != "progress":
                    continue
                # "check" alternates with "copy" for each track. Only count it once.
                phase = last.get("phase")
                if phase in ("analyze", "export", "copy"):
                    progress(phase, last["current"], last["total"])
                elif phase == "database":
                    progress("database")
                elif phase == "verify":
                    progress("verify")
            process.wait()
        finally:
            timer.cancel()
            if process.poll() is None:
                process.kill()
    require(process.returncode == 0 and last, "USB operation failed. Check device, source files and free space.")
    require(last.get("type") == "result" and last.get("protocol") == 2, "Unexpected rbx-cli version.")
    return last["data"]


def devices():
    for path in Path("/Volumes").iterdir():
        if path.is_symlink() or not path.is_mount():
            continue
        status = subprocess.run(["/usr/sbin/diskutil", "info", "-plist", str(path)], capture_output=True, timeout=10)
        if status.returncode:
            continue
        data = plistlib.loads(status.stdout)
        if data.get("Internal") is not False or data.get("BusProtocol") != "USB" or data.get("MountPoint") != str(path):
            continue
        identity = [data.get(k) for k in ("VolumeUUID", "DeviceIdentifier", "TotalSize", "MountPoint")]
        uid = "usb" + hashlib.sha256(json.dumps(identity).encode()).hexdigest()[:16]
        roots = [name for name in ("PIONEER", ".PIONEER") if (path / name).is_dir()]
        empty = not any(child.name not in SYSTEM for child in path.iterdir())
        base = path / "PIONEER/rekordbox"
        existing = roots == ["PIONEER"] and base.resolve() == base and all(
            (base / f).is_file() and not (base / f).is_symlink() for f in ("export.pdb", "exportLibrary.db"))
        fresh = not roots and not os.path.lexists(path / "Contents") and not os.path.lexists(path / "PIONEER")
        ready = bool((existing or fresh) and data.get("Writable") and data.get("VolumeUUID")
                     and data.get("FilesystemType") in ("msdos", "exfat"))
        yield path, dict(existing=existing, id=uid, name=path.name, format=data.get("FilesystemName"), bytes=data.get("TotalSize"),
                         free=data.get("FreeSpace"), libraries=roots, empty=empty, can_export=ready)


def device(uid):
    selected = [(p, d) for p, d in devices() if d["id"] == uid]
    require(len(selected) == 1, "USB device missing or changed. Use rekordbox_usb again.")
    return selected[0]


def inspect(args):
    tree = args.get("inventory") is True or "version" in args
    require(not tree or "device" in args and "playlist" not in args, "Choose a device and omit playlist for inventory.")
    if "device" not in args:
        require("playlist" not in args, "Give the USB device id.")
        return {"devices": [d for _, d in devices()], "exporter_installed": CLI.is_file()}
    path, info = device(args["device"])
    require(len(info["libraries"]) == 1, "Expected one PIONEER directory on the device.")
    root = info["libraries"][0]
    source = path / root / "rekordbox"
    require(source.resolve() == source and source.is_dir(), "Unexpected USB database location.")
    with tempfile.TemporaryDirectory() as tmp:
        dest = Path(tmp) / root / "rekordbox"
        dest.mkdir(parents=True)
        files = [source / f for f in ("export.pdb", "exportExt.pdb", "exportLibrary.db", "exportLibrary.db-wal")]
        def stamps():
            return [(p.stat().st_mtime_ns, p.stat().st_size) if p.exists() else None for p in files]
        before = stamps()
        for p in files:
            if p.exists():
                require(not p.is_symlink() and p.is_file(), "Unexpected USB database file.")
                shutil.copyfile(p, dest / p.name)
        require(before == stamps(), "USB library changed during copy. Try again.")
        # A combined inspection can merge unrelated ids across the two indexes.
        if (dest / "export.pdb").exists() and (dest / "exportLibrary.db").exists():
            (dest / "exportLibrary.db").rename(Path(tmp) / "modern.db")
            book = cli("inspect", tmp)
            book["databases"]["oneLibrary"] = True
        else:
            book = cli("inspect", tmp)
    if "playlist" in args:
        entry = next((p for p in book["playlists"] if "u" + str(p["id"]) == args["playlist"] and not p["folder"]), None)
        require(entry, "Choose a playlist from this device.")
        tracks = {t["id"]: t for t in book["tracks"]}
        rows = [dict(id="ut" + str(i), genre=tracks[i].get("genre"), title=tracks[i]["title"], artist=tracks[i]["artist"], bpm=tracks[i]["bpm"],
                     key=tracks[i]["key"]) if i in tracks else dict(unavailable=True) for i in entry["trackIds"]]
        return page(rows, args)
    lists = [dict(id="u" + str(p["id"]), name=p["name"], folder=p["folder"], count=len(p["trackIds"]),
                  parent="u" + str(p["parentId"]) if p["parentId"] else None) for p in book["playlists"]]
    if tree:
        for row, item in zip(lists, book["playlists"]):
            if not row["folder"]:
                row["tracks"] = ["ut"+str(i) for i in item["trackIds"]]
        audio_paths = {"ut"+str(t["id"]): t.get("path") for t in book["tracks"]}
        def available(key):
            name = audio_paths.get(key)
            if not name:
                return False
            file = path / name.lstrip("/")
            return ".." not in file.parts and file.resolve().is_relative_to(path) and file.is_file() and os.access(file, os.R_OK)
        result = inventory(lists, args, available, args["device"])
        require(before == stamps(), "USB changed during inventory. Try again.")
        result["catalog"] = "Device Library" if book["databases"].get("deviceLibrary") else "OneLibrary"
    else:
        result = page(lists, args)
    return dict(result, databases=book["databases"], tracks=book["trackCount"])


def request_for(db, ids, library):
    require(isinstance(ids, list) and 1 <= len(ids) <= 30 and all(isinstance(i, str) for i in ids)
            and len(set(ids)) == len(ids), "Choose 1 to 30 distinct playlists.")
    lists = {"r" + p.ID: p for p in db.get_playlist() if alive(p) and p.Attribute == 0}
    playlists, tracks, stamps = [], {}, []
    for pid in ids:
        require(pid in lists, "Choose a regular playlist from rekordbox_playlists.")
        playlist = lists[pid]
        order = songs(playlist)
        require(order and len(order) == len(set(order)), "Empty playlist or repeated tracks.")
        require(playlist.Name and not any(p["name"].casefold() == playlist.Name.casefold() for p in playlists),
                "Choose playlists with distinct names.")
        playlists.append(dict(name=playlist.Name, tracks=["rb" + i for i in order]))
        for i in order:
            if i in tracks:
                continue
            c = db.get_content(ID=i)
            require(c and alive(c) and c.FolderPath and c.FolderPath.startswith("/"), f"Missing local track rb{i}.")
            file = Path(c.FolderPath)
            require(file.suffix.lower() in (".wav", ".aif", ".aiff", ".mp3", ".m4a", ".aac", ".flac") and
                    file.is_file() and not file.is_symlink(), f"Offline or unsupported audio for rb{i}.")
            stat = file.stat()
            stamps.append((stat.st_size, stat.st_mtime_ns))
            row = dict(ref="rb" + i, path=str(file), title=c.Title, artist=c.ArtistName, genre=c.GenreName,
                       key=c.KeyName, bpm=c.BPM / 100 if c.BPM else None, rating=c.Rating)
            if c.AnalysisDataPath:
                base = (library / "share").resolve()
                analysis = (base / c.AnalysisDataPath.lstrip("/")).resolve()
                if base in analysis.parents and analysis.name == "ANLZ0000.DAT" and analysis.is_file():
                    row["analysisPath"] = str(analysis)
            if marks := collection_points(db, c):
                row.update(cues=marks, hotCueAutoLoad=True)
            tracks[i] = {k: v for k, v in row.items() if v is not None}
    return dict(protocol=2, tracks=list(tracks.values()), playlists=playlists,
                options=dict(root="standard", prune=False, allowRekordboxRunning=False)), stamps


def verify_formats(folder, expected, request, ids, book):
    # Older players see only export.pdb. Read it in isolation, then use an independent OneLibrary reader.
    from pyrekordbox.onelibrary import OneLibrary
    base = folder / "PIONEER/rekordbox"
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp) / "PIONEER/rekordbox"
        root.mkdir(parents=True)
        shutil.copyfile(base / "export.pdb", root / "export.pdb")
        legacy = cli("inspect", tmp)
        require([(p["name"], p["trackIds"]) for p in legacy["playlists"]] == expected,
                "Device Library verification failed.")
        shutil.copyfile(base / "exportLibrary.db", root / "exportLibrary.db")
        db = OneLibrary(root / "exportLibrary.db")
        try:
            modern = [(p.name, [s.content_id for s in sorted(p.songs, key=lambda s: s.sequenceNo)])
                      for p in sorted(db.get_playlist(), key=lambda p: p.sequenceNo)]
            require(modern == expected, "OneLibrary verification failed.")
            check_device(folder, request, ids, book, db)
        finally:
            db.close()
            db.engine.dispose()


def check_wav(path):
    with wave.open(str(path), "rb") as audio:
        require(audio.getparams()[:3] == (2, 2, 44100) and audio.getnframes() > 0, "WAV verification failed.")


def generate(folder, request, compatible=False):
    if not compatible:
        if not folder.name.startswith(".mocawave-"):
            return build(folder, request)
        with tempfile.TemporaryDirectory() as tmp:
            tracks = []
            progress("prepare", 0, len(request["tracks"]))
            for i, track in enumerate(request["tracks"]):
                src = Path(track["path"])
                alias = Path(tmp) / f"{i + 1:04d}-{uuid.uuid4().hex[:12]}{src.suffix}"
                shutil.copyfile(src, alias)
                tracks.append(dict(track, path=str(alias)))
                progress("prepare", i + 1, len(request["tracks"]))
            return build(folder, dict(request, tracks=tracks))
    ffmpeg = shutil.which("ffmpeg") or next((p for p in ("/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg")
                                            if os.access(p, os.X_OK)), None)
    require(ffmpeg, "Install ffmpeg for XDJ-RR compatibility.")
    with tempfile.TemporaryDirectory(prefix="mocawave-wav-") as tmp:
        tracks = []
        progress("wav", 0, len(request["tracks"]))
        for index, track in enumerate(request["tracks"]):
            file = Path(tmp) / f"{index + 1:04d}-{uuid.uuid4().hex[:12]}.wav"
            process = subprocess.run([ffmpeg, "-nostdin", "-v", "error", "-protocol_whitelist", "file",
                                      "-i", track["path"], "-map", "0:a:0", "-map_metadata", "-1", "-ac", "2",
                                      "-ar", "44100", "-c:a", "pcm_s16le", "-fflags", "+bitexact", str(file)],
                                     capture_output=True, timeout=600)
            require(process.returncode == 0 and file.stat().st_size < 2**32, "Could not prepare a compatible WAV.")
            check_wav(file)
            tracks.append(dict(track, path=str(file)))
            progress("wav", index + 1, len(request["tracks"]))
        build(folder, dict(request, tracks=tracks), wav=True)


def build(folder, request, wav=False):
    require(not any(folder.iterdir()), "Destination must be empty.")
    progress("analyze", 0, len(request["tracks"]))
    result = cli("export", "--to", str(folder), "--no-cache", request=request)
    progress("verify")
    count = len(request["tracks"])
    require(result["verified"] and result["tracks"]["exported"] == count and not result["analysis"]["failed"],
            "Incomplete export. Check source files.")
    book = cli("inspect", str(folder))
    require(all(book["databases"].get(k) for k in ("oneLibrary", "deviceLibrary")), "Missing USB database.")
    ids = {item["ref"]: item["deviceId"] for item in result["items"]}
    expected = [(p["name"], [ids[i] for i in p["tracks"]]) for p in request["playlists"]]
    require([(p["name"], p["trackIds"]) for p in book["playlists"]] == expected, "USB playlist order differs.")
    verify_formats(folder, expected, request, ids, book)
    if wav:
        for item in result["items"]:
            path = (folder / item["devicePath"].lstrip("/")).resolve()
            require(folder.resolve() in path.parents and path.suffix.lower() == ".wav", "Unexpected WAV location.")
            check_wav(path)
    checked = cli("verify", str(folder))
    require(checked["ok"] and checked["audioPresent"] == count and checked["analysisPresent"] == count,
            "USB verification failed.")


def export(request, stamps, args, ask):
    target = args["device"]
    require(CLI.is_file(), "Run zsh scripts/setup-rekordbox-usb.zsh first.")
    compatible = args.get("compatible") is True
    label, existing = "Mac", False
    if target != "mac":
        _, info = device(target)
        require(info["can_export"], "Protected volume. Check write access, FAT32 or exFAT format, and the existing DJ library.")
        require(not compatible or "FAT32" in (info.get("format") or "").upper(), "Choose a FAT32 drive for the XDJ-RR.")
        label, existing = info["name"], info.get("existing", False)
    token = hashlib.sha256(json.dumps([target, request, stamps, compatible, existing], sort_keys=True).encode()).hexdigest()
    summary = dict(destination=label, playlists=[p["name"] for p in request["playlists"]],
                   tracks=len(stamps), cues=sum(len(t.get("cues", [])) for t in request["tracks"]),
                   audio_bytes=sum(s[0] for s in stamps))
    if "preview" not in args:
        return dict(summary, saved=False, preview=token)
    require(args["preview"] == token, "The selection changed. Preview again.")
    require(not get_rekordbox_pid(), "Close rekordbox before exporting.")
    names = ", ".join(" ".join(p["name"].split()) for p in request["playlists"])[:200]
    action = ("Adicionar às playlists existentes e salvar backup dos dois índices no Mac." if existing else
              "Copiar os áudios e criar as duas bibliotecas de DJ.")
    progress("confirm")
    require(ask(f"Exportar para {label}?\n{names} · {len(stamps)} faixa(s).\n{action}"), "Export cancelled.")
    progress("prepare")
    require(not get_rekordbox_pid(), "Close rekordbox before exporting.")
    if target == "mac":
        EXPORTS.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(dir=EXPORTS) as tmp:
            stage = Path(tmp) / "library"
            stage.mkdir()
            generate(stage, request, compatible)
            folder = Path(tempfile.mkdtemp(prefix="Mocawave-", dir=EXPORTS))
            progress("publish")
            stage.replace(folder)
        return dict(summary, saved=True, folder=folder.name)
    path, info = device(target)
    require(info["can_export"] and (info.get("free") or 0) > summary["audio_bytes"], "Check USB and free space.")
    require(info.get("existing", False) == existing, "USB changed during export. Check the drive and try again.")
    if existing:
        import rekordbox_append as append
        before = append.version(path)
        with tempfile.TemporaryDirectory(dir=path, prefix=".mocawave-") as tmp:
            stage = Path(tmp)
            request = dict(request, options=dict(request["options"], embeddedArtwork=False))
            generate(stage, request, compatible)
            book = cli("inspect", str(stage))
            require(append.version(path) == before, append.CHANGED)
            backup = append.publish(path, stage, book, lambda: device(target)[0] == path, cli)
            return dict(summary, saved=True, backup=backup)
    initial = {p.name for p in path.iterdir()}
    with tempfile.TemporaryDirectory(dir=path, prefix=".mocawave-") as tmp:
        stage = Path(tmp)
        generate(stage, request, compatible)
        # FAT32 stores macOS attributes next to the staging directory in one AppleDouble file.
        allowed = initial | SYSTEM | {stage.name, "._" + stage.name}
        require(device(target)[0] == path and not get_rekordbox_pid() and
                all(p.name in allowed for p in path.iterdir()), "Device changed. Export stopped.")
        progress("publish")
        # Publish the index last. If unplugged between renames, leave the audio alone.
        try:
            for name in ("Contents", "PIONEER"):
                require(not os.path.lexists(path / name), "Destination changed. Export stopped.")
                (stage / name).rename(path / name)
        except OSError as error:
            raise Refused("USB export interrupted. Check the device for a partial copy before retrying.") from error
    return dict(summary, saved=True)
