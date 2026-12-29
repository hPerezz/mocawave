"""Plan against a snapshot, apply only the exact reviewed change. Audio is never moved."""
import hashlib
import json
import shutil
import tempfile
import unicodedata
from collections import defaultdict
from dataclasses import dataclass, replace
from datetime import datetime
from pathlib import Path

from pyrekordbox.utils import get_rekordbox_pid
from rekordbox import alive
from rekordbox_tools import fold, require, songs
import rekordbox_append as usbdb
import rekordbox_usb as usb

INVALID = "Check folder paths, playlist names and ids. Use new names within each folder."
MISMATCH = "The two USB catalogs disagree on this selection. Reconcile in rekordbox before editing it."


@dataclass(frozen=True)
class Node:
    name: str
    parent: str
    seq: int
    kind: int
    tracks: tuple = ()


def clean(value):
    require(isinstance(value, str) and 0 < len(value.strip()) <= 100 and value.strip() not in (".", "..")
            and "/" not in value and all(not unicodedata.category(c).startswith("C") for c in value), INVALID)
    return value.strip()


def group_genres(nodes, genres, args):
    aliases = args.get("genre_map", {})
    require(isinstance(aliases, dict) and len(aliases) <= 500, "Use a mapping of genre names to playlist names.")
    aliases = {fold(source): clean(target) for source, target in aliases.items()}
    groups = defaultdict(list)
    for key in dict.fromkeys(t for n in nodes.values() if n.kind == 0 for t in n.tracks):
        raw = genres.get(key) or ""
        genre = aliases.get(fold(raw), "".join(c for c in raw if not unicodedata.category(c).startswith("C")))
        genre = genre.replace("/", " · ").strip()[:100].strip()
        if not genre or genre in (".", ".."):
            genre = "Sem gênero"
        groups[genre].append(key)
    return groups


def lineage(tree, key):
    chain = []
    while key:
        require(key in tree and key not in chain, "Invalid folder hierarchy.")
        chain.append(key)
        key = tree[key].parent
    return reversed(chain)


def full_path(tree, key):
    return "/".join(tree[k].name for k in lineage(tree, key))


def plan(nodes, args, tracks, genres):
    """Virtual ids keep previews independent of the ids allocated by each catalog."""
    tree = dict(nodes)
    report = dict(action="organize", destination=args["device"], created=[], moved=[], renamed=[])
    if "delete" in args:
        key = args["delete"]
        node = tree.get(key)
        require(node and node.kind == 0 and not any(n.parent == key for n in tree.values()),
                "Only one regular playlist may be deleted. No folders or smart playlists.")
        del tree[key]
        report.update(action="delete", playlist=key, name=node.name, count=len(node.tracks))
    else:
        def child(parent, name):
            return [k for k, n in tree.items() if n.parent == parent and fold(n.name) == fold(name)]

        def add(parent, name, kind, order=()):
            require(not child(parent, name) and len(report["created"]) < 200, INVALID)
            key = "+" + str(len(report["created"]))
            tree[key] = Node(name, parent, len(tree)+1, kind, tuple(order))
            report["created"].append(dict(name=name, folder=bool(kind), parent=tree[parent].name if parent else None,
                                          count=len(order)))
            return key

        def folder(path):
            require(isinstance(path, str) and len(path.split("/")) <= 5, INVALID)
            parent = ""
            for name in path.split("/") if path else []:
                name = clean(name)
                match = child(parent, name)
                require(not match or len(match) == 1 and tree[match[0]].kind == 1, INVALID)
                parent = match[0] if match else add(parent, name, 1)
            return parent

        def move(key, dest, name):
            old = tree[key]
            require(key not in lineage(tree, dest), "A folder cannot go inside itself or its descendants.")
            require(old.parent != dest or old.name != name, "That name and folder are unchanged.")
            require(not any(k != key for k in child(dest, name)), "Name already in use in the destination folder.")
            seq = old.seq
            if old.parent != dest:
                seq = 1 + max((n.seq for n in tree.values() if n.parent == dest), default=-1)
                report["moved"].append(dict(id=key, name=name, into=tree[dest].name if dest else None))
            if old.name != name:
                report["renamed"].append(dict(id=key, name=old.name, new_name=name))
            tree[key] = replace(old, name=name, parent=dest, seq=seq)

        if "archive" in args:
            require(not args.get("moves"), "Archive and individual moves are separate operations.")
            backup = add("", clean(args["archive"]), 1)
            for key in sorted(nodes, key=lambda k: nodes[k].seq):
                if not nodes[key].parent:
                    move(key, backup, nodes[key].name)
        seen = set()
        for row in args.get("moves", []):
            require(isinstance(row, dict) and not set(row) - {"playlist", "folder", "new_name"}
                    and ("folder" in row or "new_name" in row), INVALID)
            key = row.get("playlist")
            require(isinstance(key, str) and key in nodes and nodes[key].kind in (0, 1) and key not in seen,
                    "Choose each existing folder or regular playlist once, from this destination.")
            seen.add(key)
            dest = folder(row["folder"]) if "folder" in row else tree[key].parent
            move(key, dest, clean(row["new_name"]) if "new_name" in row else tree[key].name)
        for path in args.get("folders", []):
            folder(path)
        lists = list(args.get("playlists", []))
        if "by_genre" in args:
            path = args["by_genre"]
            require(path, INVALID)
            groups = group_genres(nodes, genres, args)
            names = {}
            for genre in groups:
                names.setdefault(fold(genre), genre)
            parent = folder(path)
            for name in sorted(names.values()):
                order = [key for g in groups if fold(name) == fold(g) for key in groups[g] if key in tracks]
                if order:
                    add(parent, name, 0, order)
        for row in lists:
            order = row["tracks"]
            require(isinstance(order, list) and 0 < len(order) <= 2000 and len(set(order)) == len(order)
                    and all(key in tracks for key in order), "Choose distinct tracks from this destination.")
            add(folder(row.get("folder", "")), clean(row["name"]), 0, order)
        for row in report["moved"] + report["renamed"]:
            key = row["id"]
            row.update(folder=bool(nodes[key].kind), from_path=full_path(nodes, key), to_path=full_path(tree, key))
        for i, row in enumerate(report["created"]):
            row["path"] = full_path(tree, "+" + str(i))
    require(tree != nodes, "Nothing would change.")
    # Renumber only siblings affected by the operation.
    affected = {n.parent for k, n in nodes.items() if tree.get(k) != n}
    affected.update(n.parent for k, n in tree.items() if nodes.get(k) != n)
    for parent in affected:
        children = sorted((k for k, n in tree.items() if n.parent == parent), key=lambda k: tree[k].seq)
        for i, key in enumerate(children):
            tree[key] = replace(tree[key], seq=i)
    return tree, report


def mapped(tree, ids):
    return {ids.get(k, k): replace(n, parent=ids.get(n.parent, n.parent)) for k, n in tree.items()}


def local_tree(db):
    return {"r"+p.ID: Node(p.Name, "" if p.ParentID == "root" else "r"+p.ParentID, p.Seq-1, p.Attribute,
                           tuple("rb"+i for i in songs(p)) if p.Attribute == 0 else ())
            for p in db.get_playlist() if alive(p)}


def local(db, args):
    before = local_tree(db)
    tracks = {"rb"+c.ID: c for c in db.get_content() if alive(c)}
    tree, report = plan(before, args, tracks, {k: c.GenreName for k, c in tracks.items()} if "by_genre" in args else {})
    ids = {}
    for key, n in tree.items():
        if key in before:
            continue
        parent = ids.get(n.parent, n.parent)[1:] or None
        make = db.create_playlist_folder if n.kind else db.create_playlist
        row = make(n.name, parent=parent)
        ids[key] = "r"+row.ID
        for tid in n.tracks:
            db.add_to_playlist(row, tracks[tid])
    for key in before.keys() - tree.keys():
        db.delete_playlist(key[1:])
    expected = mapped(tree, ids)
    for key, n in expected.items():
        if n == before.get(key):
            continue
        row = db.get_playlist(ID=key[1:])
        if row.Name != n.name:
            db.rename_playlist(row, n.name)
        row.ParentID = n.parent[1:] or "root"
        row.Seq = n.seq+1
        row.updated_at = datetime.now()
        db.playlist_xml.update(row.ID, parent_id=row.ParentID, updated_at=row.updated_at)
    report["tree_check"] = (expected, before.keys() - expected.keys(), set(tracks))
    return [], report


def verify_local(db, state):
    expected, removed, tracks = state
    require(expected == local_tree(db) and tracks == {"rb"+c.ID for c in db.get_content() if alive(c)}, "Playlist verification failed.")
    xml = db.playlist_xml
    for k, node in expected.items():
        row = xml.get(k[1:])
        require(row and int(row["ParentId"], 16) == int(node.parent[1:] or 0), "Playlist folder verification failed.")
    require(all(not xml.get(k[1:]) for k in removed), "Playlist still present in XML.")


def legacy_tree(db):
    links = defaultdict(list)
    for e in sorted(db.playlist_entries, key=lambda e: e.entry_index):
        links[e.playlist_id].append("ut"+str(e.track_id))
    return {"u"+str(n.id): Node(n.name, "u"+str(n.parent_id) if n.parent_id else "", n.sort_order, int(n.is_folder),
                                 tuple(links[n.id])) for n in db.playlist_tree}


def modern_tree(db):
    paths, lists = usbdb.modern_state(db)
    return paths, {"u"+str(p.playlist_id): Node(p.name, "u"+str(p.playlist_id_parent) if p.playlist_id_parent else "",
                         p.sequenceNo, p.attribute, tuple("ut"+str(t) for t in lists[p.playlist_id][3])) for p in db.get_playlist()}


def apply_usb(folder, args):
    """The same USB can have different tracks in the two catalogs. Match audio by path, never by numeric id."""
    file = folder / usbdb.INDEXES[0]
    editor = usbdb.PdbEditor.from_file(file)
    old = editor.db
    before = legacy_tree(old)
    genres = {x.id: x.name for x in old.genres}
    tracks = {"ut"+str(t.id): t.file_path for t in old.tracks}
    legacy_genres = {"ut"+str(t.id): genres.get(t.genre_id) for t in old.tracks}
    tree, report = plan(before, args, tracks, legacy_genres)
    ids = {}
    for key, node in tree.items():
        if key in before:
            continue
        pid = editor.create_playlist(node.name, int(ids.get(node.parent, node.parent)[1:] or 0), bool(node.kind))
        ids[key] = "u"+str(pid)
        for i, tid in enumerate(node.tracks, 1):
            editor.add_to_playlist(pid, int(tid[2:]), i)
    expected = mapped(tree, ids)
    removed = before.keys() - tree.keys()
    editor.restructure({int(k[1:]): (int(n.parent[1:] or 0), n.seq) for k, n in expected.items() if n != before.get(k)},
                       {int(k[1:]) for k in removed},
                       {int(k[1:]): n.name for k,n in tree.items() if k in before and n.name != before[k].name})
    editor.save(file)
    after = usbdb.Database.from_file(file)
    require(legacy_tree(after) == expected and after.tracks == old.tracks and after.history_entries == old.history_entries,
            usbdb.VERIFY)
    with usbdb.modern(folder) as db:
        paths, current = modern_tree(db)
        # Refuse mismatched hierarchy, but preserve independent track membership on moves.
        structure = lambda nodes: {k: (n.name, n.parent, n.kind) for k, n in nodes.items()}
        require(structure(current) == structure(before), MISMATCH)
        by_path = defaultdict(list)
        for tid, (path, _) in paths.items():
            by_path[path].append("ut"+str(tid))
        def translate(tid):
            found = by_path[tracks[tid]]
            require(len(found) == 1, MISMATCH)
            return found[0]
        for key in removed:
            require(tuple(map(translate, before[key].tracks)) == current[key].tracks, MISMATCH)
        modern_ids, wanted = {}, {}
        # Build genre lists from each catalog's own membership. One may use a different audio format.
        genre_lists = {}
        if "by_genre" in args:
            lookup = {g.genre_id: g.name for g in db.get_genre()}
            groups = group_genres(current, {"ut"+str(t.content_id): lookup.get(t.genre_id) for t in db.get_content()}, args)
            generated = {fold(g) for g in group_genres(before, legacy_genres, args)}
            root = ""
            for part in args["by_genre"].split("/"):
                root = next(k for k,n in tree.items() if n.parent == root and n.kind == 1 and fold(n.name) == fold(part))
            for k,n in tree.items():
                if k not in before and n.parent == root and not n.kind and fold(n.name) in generated:
                    genre_lists[k] = tuple(t for g in groups if fold(g) == fold(n.name) for t in groups[g])
            missing = [g for g in groups if not any(fold(tree[k].name) == fold(g) for k in genre_lists)]
            require(not missing, "OneLibrary has additional genres. Archive first and create playlists by track id.")
            report["oneLibrary"] = [{"name":tree[k].name,"count":len(v)} for k,v in genre_lists.items()]
        for key, node in tree.items():
            if key in before:
                wanted[key] = current[key] if node == before[key] else replace(node, tracks=current[key].tracks)
                continue
            parent = int(modern_ids.get(node.parent, node.parent)[1:] or 0)
            make = db.add_playlist_folder if node.kind else db.add_playlist
            row = make(node.name, parent_id=parent, seq=node.seq)
            modern_ids[key] = "u"+str(row.playlist_id)
            order = genre_lists[key] if key in genre_lists else tuple(map(translate, node.tracks))
            wanted[key] = replace(node, tracks=order)
            for i, tid in enumerate(order, 1):
                db.add_playlist_content(row.playlist_id, int(tid[2:]), seq=i)
        wanted = mapped(wanted, modern_ids)
        for key, node in wanted.items():
            if key in current and node != current[key]:
                row = db.get_playlist(playlist_id=int(key[1:]))
                row.name = node.name
                row.playlist_id_parent = int(node.parent[1:] or 0)
                row.sequenceNo = node.seq
        for key in removed:
            pid = int(key[1:])
            db.get_playlist_content(playlist_id=pid).delete(synchronize_session=False)
            db.session.delete(db.get_playlist(playlist_id=pid))
        db.commit()
    with usbdb.modern(folder) as db:
        require(modern_tree(db) == (paths, wanted), usbdb.VERIFY)
    return report


def message(report):
    if report["action"] == "delete":
        return (f'APAGAR a playlist “{report["name"]}” ({report["playlist"]}) em {report["destination"]}?\n'
                f'{report["count"]} entradas. Os áudios ficam na coleção. Backup antes da gravação.')
    changes = dict.fromkeys(f'{r["from_path"]} → {r["to_path"]}' for r in report["moved"] + report["renamed"])
    lines = list(changes) + ["+ " + r["path"] for r in report["created"]]
    details = "\n".join(lines[:5])[:380]
    if len(lines) > 5 or len(details) == 380:
        details += "…"
    return (f'Organizar playlists em {report["destination"]}?\nMover {len(report["moved"])} · '
            f'Renomear {len(report["renamed"])} · Criar {len(report["created"])}\n'
            f'{details}\nBackup antes da gravação. Nenhum áudio será movido ou apagado.')


def run(name, args, change, ask, find):
    deleting = name == "rekordbox_delete_playlist"
    allowed = {"device", "preview"} | ({"playlist", "confirm_name"} if deleting else
                                      {"archive", "folders", "moves", "playlists", "by_genre", "genre_map"})
    require(not set(args) - allowed, "Invalid organization request.")
    writing = "preview" in args
    params = {k: v for k,v in args.items() if k not in ("preview", "confirm_name")}
    if deleting:
        params["delete"] = params.pop("playlist")
    else:
        require("genre_map" not in params or "by_genre" in params, "Use genre_map with by_genre.")
        for field in ("moves", "folders", "playlists"):
            require(isinstance(params.get(field, []), list) and len(params.get(field, [])) <= 200, INVALID)
    if args["device"] == "local":
        path = find()
        require(path and path.is_file(), "No local rekordbox library.")
        return change(path, {"manage": params, "preview": args.get("preview")}, writing,
                      confirm_name=args.get("confirm_name"))
    root, info = usb.device(args["device"])
    require(info["can_export"] and info["existing"] and not get_rekordbox_pid(), usbdb.BUSY)
    before = usbdb.version(root)
    token = hashlib.sha256(json.dumps([params, [h.hex() for h in before]], sort_keys=True).encode()).hexdigest()
    with tempfile.TemporaryDirectory() as temp:
        folder = Path(temp) / usbdb.CATALOG
        folder.mkdir(parents=True)
        for index in usbdb.INDEXES:
            shutil.copyfile(root / usbdb.CATALOG / index, folder / index)
        require(tuple(usbdb.digest(folder / f) for f in usbdb.INDEXES) == before, usbdb.CHANGED)
        report = apply_usb(folder, params)
        report["destination"] = info["name"]
        # Verify the classic index separately with another reader before touching the drive.
        with tempfile.TemporaryDirectory() as check:
            base = Path(check) / usbdb.CATALOG
            base.mkdir(parents=True)
            shutil.copyfile(folder / usbdb.INDEXES[0], base / usbdb.INDEXES[0])
            inspected = usb.cli("inspect", check)
            classic = legacy_tree(usbdb.Database.from_file(folder / usbdb.INDEXES[0]))
            parsed = {"u"+str(p["id"]): (p["name"], "u"+str(p["parentId"]) if p["parentId"] else "",
                      tuple("ut"+str(i) for i in p["trackIds"])) for p in inspected["playlists"]}
            require(parsed == {k:(n.name,n.parent,n.tracks) for k,n in classic.items()}, usbdb.VERIFY)
        if not writing:
            return dict(report, saved=False, preview=token)
        require(args["preview"] == token and usbdb.version(root) == before, usbdb.CHANGED)
        require(not deleting or args.get("confirm_name") == report["name"], "Repeat the exact playlist name to delete it.")
        require(ask(message(report)), "Cancelled. Nothing saved.")
        def same():
            return usb.device(args["device"])[0] == root and not get_rekordbox_pid()
        require(same() and usbdb.version(root) == before, usbdb.CHANGED)
        with tempfile.TemporaryDirectory(dir=root, prefix=".mocawave-") as stage:
            backup = usbdb.publish(root, Path(stage), {"tracks": []}, same, usb.cli, replacement=(before, folder))
        return dict(report, saved=True, backup=backup)
