"""Run with the reader's Python. Only a temporary SQLite fixture is ever edited."""
import hashlib
import importlib.util
import io
import json
import os
import shutil
import sys
import tempfile
import unittest
import wave
from datetime import datetime
from pathlib import Path
from unittest.mock import patch
from xml.etree import ElementTree

if not importlib.util.find_spec("pyrekordbox"):
    raise unittest.SkipTest("Run with the optional rekordbox reader Python")

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "src"))
import rekordbox_mcp as rb
import rekordbox_usb as usb
import rekordbox_append as append
from pyrekordbox.masterdb import models as m
from sqlalchemy import MetaData, create_engine
from sqlalchemy.orm import Session


def row(kind, **values):
    return kind(created_at=datetime(2026, 1, 1), updated_at=datetime(2026, 1, 1), **values)


def fixture(path):
    engine = create_engine(f"sqlite:///{path}")
    # pyrekordbox infers NOT NULL from type hints for fields the real schema allows to be empty.
    schema = MetaData()
    for table in m.Base.metadata.tables.values():
        copy = table.to_metadata(schema)
        for column in copy.columns:
            if not column.primary_key:
                column.nullable = True
    schema.create_all(engine)
    with Session(engine) as session:
        session.add(row(m.AgentRegistry, registry_id="localUpdateCount", int_1=10, date_1=datetime(2026, 1, 1), date_2=datetime(2026, 1, 1)))
        session.add(row(m.DjmdPlaylist, ID="10", Seq=1, ParentID="root", Name="Sets", Attribute=1, UUID="f"))
        session.add(row(m.DjmdPlaylist, ID="11", Seq=2, ParentID="root", Name="Smart", Attribute=4, UUID="p"))
        session.add(row(m.DjmdHistory, ID="99", Name="Night", Attribute=0, UUID="h"))
        for i in ("1", "2", "3"):
            session.add(row(m.DjmdContent, ID=i, Title="Título " + i, FolderPath=f"/Music/{i}.wav",
                            BPM=12150, Rating=int(i), UUID="c" + i, rb_local_deleted=int(i == "3")))
        for n, song in enumerate(("2", "1", "2")):
            session.add(row(m.DjmdSongHistory, ID=str(n), HistoryID="99", ContentID=song, TrackNo=n+1, UUID=f"s{n}"))
        session.commit()
    engine.dispose()
    path.with_name(rb.XML).write_text('''<MASTER_PLAYLIST Version="3.0.0" AutomaticSync="0">
        <PRODUCT Name="rekordbox" Version="7"/><PLAYLISTS>
        <NODE Id="A" ParentId="0" Attribute="1" Timestamp="1234567890000" Lib_Type="0" CheckType="0"/>
        <NODE Id="B" ParentId="0" Attribute="4" Timestamp="1234567890000" Lib_Type="0" CheckType="0"/>
        </PLAYLISTS></MASTER_PLAYLIST>''')


MARKERS = [dict(type="memory", comment="IN", timeMs=0), dict(type="hot", slot="A", timeMs=0, comment="IN"),
           dict(type="hot", slot="H", timeMs=6700, comment="OUT")]


class PlaylistTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name) / "master.db"
        fixture(self.path)
        # Test exports are confined to this fixture, even when the real DJ app is running.
        original_cli = usb.cli
        def fixture_cli(*args, request=None):
            if args[0] == "export":
                self.assertTrue(Path(args[args.index("--to") + 1]).resolve().is_relative_to(self.path.parent.resolve()))
                request = {**request, "options": {**request["options"], "allowRekordboxRunning": True}}
            return original_cli(*args, request=request)
        cli_patch = patch.object(usb, "cli", side_effect=fixture_cli)
        cli_patch.start()
        self.addCleanup(cli_patch.stop)
        for change in (patch.dict(os.environ, MOCA_REKORDBOX_DB=str(self.path), MOCA_REKORDBOX_PLAIN="1"),
                       patch.object(rb, "BACKUPS", self.path.parent / "backups"),
                       patch.object(rb, "confirm", return_value=True),
                       patch.object(rb, "get_rekordbox_pid", return_value=0),
                       patch("pyrekordbox.masterdb.database.get_rekordbox_pid", return_value=0)):
            change.start()
            self.addCleanup(change.stop)
        self.before = rb.fingerprint(self.path)
        self.args = dict(name="Noite", folder="r10", tracks=["rb2"])

    def cue_request(self, audio, device):
        return dict(device=device, tracks=["t1"], candidates=[dict(track="t1", title="Fixture",
            bytes=audio.stat().st_size, sha256=append.digest(audio).hex(), cues=[
                dict(type="hot", slot="A", comment="Would replace a DJ cue", timeMs=1100),
                dict(type="hot", slot="C", comment="VOX IN ?", timeMs=2300),
                dict(type="hot", slot="D", comment="VOX OUT ?", timeMs=5000),
                dict(type="memory", comment="IN", timeMs=0),
                dict(type="memory", comment="Voz", timeMs=2300)])])

    def test_local_hot_revision(self):
        file = self.path.parent.resolve() / "test.wav"
        file.write_bytes(b"fixture")
        with rb.database(self.path) as db:
            c = db.get_content(ID="1")
            c.FolderPath, c.Length = str(file), 100
            db.commit()
        rb.app_export(dict(destination="local", lists=[dict(name="Keep", tracks=[dict(path=str(file), cues=MARKERS)])]))
        with rb.database(self.path) as db:
            pid = next(x.ID for x in db.get_playlist() if x.Name == "Keep")
        name = "rekordbox_revise_hot_cues"
        change = dict(target="rb1", slot="H", beforeMs=6700, beforeComment="OUT", timeMs=7500, comment="OUT", color="red")
        add = dict(target="rb1", slot="B", beforeMs=-1, beforeComment="", timeMs=4200, comment="DROP", color="blue")
        args = dict(self.cue_request(file, "local"), playlist="r"+pid, edits=[change, add])
        before = rb.fingerprint(self.path)
        plan = rb.run(name, args)
        self.assertEqual(before, rb.fingerprint(self.path))
        self.assertEqual(plan["cues"], 2)
        for invalid in (dict(change, beforeMs=-1), dict(change, target="rb2"), dict(change, timeMs=110000)):
            self.assertRaises(rb.Refused, rb.run, name, dict(args, edits=[invalid]))
        self.assertRaises(rb.Refused, rb.run, name, dict(args, preview="wrong"))
        self.assertRaises(rb.Refused, rb.run, "rekordbox_sync_cues", args)
        self.assertTrue(rb.run(name, dict(args,preview=plan["preview"]))["saved"])
        with rb.database(self.path) as db:
            self.assertEqual(sorted((c.Kind,c.InMsec) for c in db.get_cue(ContentID="1")),
                             [(0,0),(1,0),(2,4200),(9,7500)])
        self.assertRaises(rb.Refused, rb.run, name, args)

    def test_local_cue_sync(self):
        root = self.path.parent.resolve()
        one, two = root / "a.wav", root / "b.wav"
        one.write_bytes(b"existing")
        shutil.copyfile(one, two)
        with rb.database(self.path) as db:
            for cid, file in (("1", one), ("2", two)):
                db.get_content(ID=cid).FolderPath = str(file)
            db.commit()
        rb.app_export(dict(destination="local", lists=[dict(name="Keep", tracks=[dict(path=str(one), cues=MARKERS)])]))
        args = self.cue_request(one, "local")
        name = "rekordbox_sync_cues"
        before = rb.fingerprint(self.path)
        xml = self.path.with_name(rb.XML).read_bytes()
        plan = rb.run(name, args)
        self.assertEqual((plan["count"], plan["cues"], plan["saved"]), (2, 8, False))
        subset = rb.run(name, dict(args, slots=["C","D"], targets=["rb2"]))
        self.assertEqual((subset["count"], subset["cues"]), (1, 2))
        self.assertRaises(rb.Refused, rb.run, name, dict(args, targets=["ut2"]))
        self.assertEqual(rb.fingerprint(self.path), before)
        write = dict(args, preview=plan["preview"])
        two.write_bytes(b"modified")
        self.assertRaisesRegex(rb.Refused, "changed", rb.run, name, write)
        shutil.copyfile(one, two)
        self.assertRaisesRegex(rb.Refused, "changed", rb.run, name, dict(write, slots=["C"]))
        self.assertEqual(rb.fingerprint(self.path), before)
        self.assertTrue(rb.run(name, write)["saved"])
        self.assertEqual(self.path.with_name(rb.XML).read_bytes(), xml)
        self.assertEqual(rb.run(name, args)["cues"], 0)
        with rb.database(self.path) as db:
            self.assertEqual(db.get_cue(ContentID="1", Kind=1).one().Comment, "IN")
            self.assertEqual(db.get_cue(ContentID="1", Kind=5).one().InMsec, 5000)
            self.assertEqual(db.get_cue(ContentID="1").count(), 6)

    @unittest.skipUnless(usb.CLI.is_file(), "install rbx-cli")
    def test_usb_cue_sync(self):
        import struct
        from rekordbox_app import selection
        root = self.path.parent.resolve()
        target = root / "usb"
        target.mkdir()
        source = root / "a.wav"
        with wave.open(str(source), "wb") as w:
            w.setparams((2, 2, 44100, 0, "NONE", "NONE"))
            w.writeframes(bytes(44100 * 4 * 10))
        device = dict(name="TEST", can_export=True, free=10**9, libraries=["PIONEER"], format="FAT32")
        params = dict(destination="usb-test", lists=[dict(name="Keep", tracks=[dict(path=str(source), cues=MARKERS)])])
        def snapshot():
            return {f: append.digest(f) for f in target.rglob("*") if f.is_file()}
        def preserved():
            blocks = []
            for path in sorted((target / "PIONEER/USBANLZ").rglob("ANLZ*.*")):
                data = path.read_bytes()
                offset = struct.unpack_from(">I", data, 4)[0]
                while offset < len(data):
                    tag, _, length = struct.unpack_from(">4sII", data, offset)
                    if tag not in (b"PCOB", b"PCO2"):
                        blocks.append(data[offset:offset+length])
                    offset += length
            return blocks
        with patch.object(usb, "device", return_value=(target, device)), patch.object(rb, "ask", return_value=True), \
             patch.object(usb, "get_rekordbox_pid", return_value=0), patch.object(append, "BACKUPS", root / "usb-backups"), \
             patch.object(append, "get_rekordbox_pid", return_value=0):
            request, _ = selection(params["lists"])
            request["tracks"][0]["hotCueAutoLoad"] = False
            request["tracks"][0]["cues"][1].update(loopEndMs=1500, activeLoop=True)
            usb.build(target, request)
            device["existing"] = True
            name = "rekordbox_sync_cues"
            audio = next(target.rglob("*.wav"))
            args = self.cue_request(audio, "usb-test")
            before, waveforms = snapshot(), preserved()
            self.assertTrue(any(block.startswith(b"PWAV") for block in waveforms))
            plan = rb.run(name, args)
            self.assertEqual(plan["cues"], 3)
            self.assertFalse(plan["items"][0]["hotCueAutoLoad"])
            self.assertEqual(snapshot(), before)
            write = dict(args, preview=plan["preview"])
            self.assertRaises(rb.Refused, rb.run, name, dict(write, slots=["D"]))
            with patch.object(rb, "ask", return_value=False):
                self.assertRaisesRegex(rb.Refused, "Cancelled", rb.run, name, write)
            replace = os.replace
            def fail(src, dest):
                if Path(dest) == target / append.CATALOG / "exportLibrary.db":
                    raise OSError("simulated failure")
                replace(src, dest)
            with patch.object(os, "replace", side_effect=fail):
                self.assertRaisesRegex(rb.Refused, "restored", rb.run, name, write)
            self.assertEqual(snapshot(), before)
            saved = rb.run(name, write)
            self.assertTrue(saved["saved"])
            self.assertEqual(preserved(), waveforms)
            with append.modern(target / append.CATALOG) as check:
                self.assertFalse(check.get_content().one().isHotCueAutoLoadOn)
                self.assertEqual(check.get_cue(kind=1).one().outUsec, 1500000)
            self.assertEqual(rb.run(name, args)["cues"], 0)
            after = snapshot()
            for f in before:
                if before[f] != after[f]:
                    self.assertIn(f.name, {"exportLibrary.db", "ANLZ0000.DAT", "ANLZ0000.EXT"})
                    self.assertEqual(append.digest(append.BACKUPS / saved["backup"] / f.relative_to(target)), before[f])
            self.assertTrue(usb.cli("verify", str(target))["ok"])

    def test_read(self):
        result = rb.run("rekordbox_search", dict(query="TÍTULO", stars_min=2, bpm_min=121.5, bpm_max=121.5))
        self.assertEqual([r["id"] for r in result["items"]], ["rb2"])
        self.assertEqual(rb.run("rekordbox_history", {})["items"][0]["count"], 3)
        history = rb.run("rekordbox_history", dict(id="h99", offset=1))
        self.assertEqual([r["id"] for r in history["items"]], ["rb1", "rb2"])
        self.assertEqual(rb.fingerprint(self.path), self.before)

    def test_create_and_append(self):
        def nodes():
            return [e.attrib for e in ElementTree.parse(self.path.with_name(rb.XML)).iter("NODE")]
        original = nodes()
        plan = rb.run("rekordbox_preview_playlist", self.args)
        self.assertFalse(plan["saved"])
        self.assertEqual(rb.fingerprint(self.path), self.before)
        saved = rb.run("rekordbox_write_playlist", dict(self.args, preview=plan["preview"]))
        self.assertTrue(saved["saved"])
        self.assertEqual(rb.fingerprint(rb.BACKUPS / saved["backup"] / "master.db"), self.before)
        self.assertEqual(nodes()[:-1], original)
        self.assertEqual(nodes()[-1]["ParentId"], "A")
        tid = "t" + hashlib.sha256(b"/Music/1.wav").hexdigest()[:7]
        add = dict(playlist=saved["playlist"], tracks=[tid])
        preview = rb.run("rekordbox_preview_playlist", add)
        rb.run("rekordbox_write_playlist", dict(add, preview=preview["preview"]))
        result = rb.run("rekordbox_playlists", {"id": saved["playlist"]})
        self.assertEqual([r["id"] for r in result["items"]], ["rb2", "rb1"])
        self.assertEqual(nodes()[:-1], original)
        self.assertRaises(rb.Refused, rb.run, "rekordbox_preview_playlist", add)
        self.assertRaises(rb.Refused, rb.run, "rekordbox_preview_playlist", self.args)

    def test_app_preserves_tonality_when_importing_for_device_export(self):
        files = []
        for i, key in enumerate(("3A", "11B", "unknown")):
            file = self.path.parent.resolve() / f"new{i}.wav"
            with wave.open(str(file), "wb") as wav:
                wav.setparams((1, 2, 44100, 0, "NONE", "NONE"))
                wav.writeframes(bytes(88200))
            files.append(dict(path=str(file), key=key))
        with rb.database(self.path) as db:
            db.add(row(m.DjmdMenuItems, ID="8", Name="TRACK", rb_local_usn=8))
            db.add(row(m.DjmdDevice, ID="7", MasterDBID="7"))
            db.add(row(m.DjmdKey, ID="5", ScaleName="Bbm"))
            db.add(row(m.DjmdKey, ID="6", ScaleName="11B"))
            db.commit()
        rb.app_export(dict(destination="local", lists=[dict(name="Keys", tracks=files)]))
        with rb.database(self.path) as db:
            self.assertEqual([db.get_content(FolderPath=x["path"]).one().KeyName for x in files],
                             ["Bbm", "11B", None])
        rb.app_export(dict(destination="local", lists=[dict(name="Keep", tracks=[dict(files[0], key="11B")])]))
        with rb.database(self.path) as db:
            self.assertEqual(db.get_content(FolderPath=files[0]["path"]).one().KeyName, "Bbm")

    def test_app_adds_two_playlists(self):
        paths = []
        with rb.database(self.path) as db:
            for i in ("1", "2"):
                file = self.path.parent.resolve() / (i + ".wav")
                file.touch()
                db.get_content(ID=i).FolderPath = str(file)
                paths.append(dict(path=str(file), cues=MARKERS))
            db.commit()
        before = rb.fingerprint(self.path)
        params = dict(destination="local", lists=[dict(name="A", tracks=paths), dict(name="B", tracks=paths[::-1])])
        with patch.object(rb, "confirm", return_value=False):
            self.assertRaises(rb.Refused, rb.app_export, params)
        self.assertEqual(rb.fingerprint(self.path), before)
        result = rb.app_export(params)
        self.assertEqual((result["count"], result["imported"], result["cues"]), (2, 0, 6))
        again = rb.app_export(dict(destination="local", lists=[dict(name="Another", tracks=paths)]))
        self.assertEqual(again["cues"], 0)
        with rb.database(self.path) as db:
            self.assertEqual(rb.songs(db.get_playlist(Name="A").one()), ["1", "2"])
            self.assertEqual(rb.songs(db.get_playlist(Name="B").one()), ["2", "1"])
        self.assertRaises(rb.Refused, rb.app_export, params)
        self.assertFalse(list(self.path.parent.rglob("*.m3u8")))

    @unittest.skipUnless(usb.CLI.is_file() and shutil.which("ffmpeg"), "install rbx-cli and ffmpeg")
    def test_xdj_rr(self):
        root = self.path.parent.resolve()
        source = root / "source.wav"
        with wave.open(str(source), "wb") as w:
            w.setparams((1, 2, 48000, 0, "NONE", "NONE"))
            w.writeframes(bytes(48000 * 2 * 10))
        target = root / "fat32"
        target.mkdir()
        device = dict(id="usb-test", name="TEST", can_export=True, free=10**9, format="MS-DOS FAT32")
        def fake_disk():
            # macOS creates this exact sidecar on a FAT32 volume.
            for stage in target.glob(".mocawave-*"):
                (target / ("._" + stage.name)).touch()
            return [(target, device)]
        with patch.object(usb, "devices", side_effect=fake_disk), patch.object(rb, "ask", return_value=True), \
             patch.object(usb, "get_rekordbox_pid", return_value=0):
            params = dict(destination="usb-test", compatible=True, lists=[dict(name="RR", tracks=[dict(path=str(source), cues=MARKERS)])])
            with patch.dict(device, format="ExFAT"):
                self.assertRaises(rb.Refused, rb.app_export, params)
            second = root / "second.wav"
            shutil.copyfile(source, second)
            params["lists"][0]["tracks"].append(dict(path=str(second)))
            with patch.object(sys, "argv", ["rekordbox_mcp.py", "--progress"]), patch("sys.stdout", new_callable=io.StringIO) as output:
                self.assertTrue(rb.app_export(params)["saved"])
            events = [json.loads(line) for line in output.getvalue().splitlines()]
            phases = [e["phase"] for e in events]
            self.assertLess(phases.index("confirm"), phases.index("wav"))
            self.assertEqual(phases[-1], "publish")
            for phase in ("wav", "analyze", "copy"):
                steps = [e["current"] for e in events if e["phase"] == phase and e["total"] == 2]
                self.assertEqual(steps, sorted(steps))
                self.assertIn(1, steps)
            self.assertIn("verify", phases)
        usb.check_wav(next((target / "Contents").rglob("*.wav")))
        with wave.open(str(source), "rb") as w:
            self.assertEqual(w.getparams()[:3], (1, 2, 48000))

    @unittest.skipUnless(usb.CLI.is_file() and shutil.which("ffmpeg"), "install rbx-cli and ffmpeg")
    def test_append_preserves_playlists_and_rolls_back(self):
        root = self.path.parent.resolve()
        target = root / "usb"
        target.mkdir()
        source = root / "a.wav"
        with wave.open(str(source), "wb") as w:
            w.setparams((2, 2, 44100, 0, "NONE", "NONE"))
            w.writeframes(bytes(44100 * 4 * 10))
        device = dict(name="TEST", can_export=True, free=10**9, libraries=["PIONEER"], format="FAT32")
        params = dict(destination="usb-test", compatible=True, lists=[dict(name="Old", tracks=[dict(path=str(source), cues=MARKERS)])])
        with patch.object(usb, "device", return_value=(target, device)), patch.object(rb, "ask", return_value=True), \
             patch.object(usb, "get_rekordbox_pid", return_value=0), patch.object(append, "BACKUPS", root / "usb-backups"), \
             patch.object(append, "get_rekordbox_pid", return_value=0):
            self.assertTrue(rb.app_export(params)["saved"])
            device["existing"] = True
            before = append.version(target)
            (target / "keep.txt").write_text("untouched")
            params["lists"][0]["name"] = "New"
            replace = os.replace
            def fail_second(src, dest):
                if Path(dest) == target / append.CATALOG / "exportLibrary.db":
                    raise OSError("injected failure")
                return replace(src, dest)
            with patch.object(os, "replace", side_effect=fail_second):
                with self.assertRaisesRegex(rb.Refused, "restored"):
                    rb.app_export(params)
            self.assertEqual(append.version(target), before)
            self.assertEqual(len(list(target.rglob("*.wav"))), 1)
            result = rb.app_export(params)
            self.assertEqual(result["cues"], 3)
            with append.modern(target / append.CATALOG) as verify:
                self.assertEqual(verify.get_cue().count(), 6)
            backup = append.BACKUPS / result["backup"]
            self.assertEqual(tuple(append.digest(backup / name) for name in append.INDEXES), before)
            self.assertEqual((target / "keep.txt").read_text(), "untouched")
            self.assertEqual(len(list(target.rglob("*.wav"))), 2)
            self.assertEqual([p["name"] for p in usb.inspect(dict(device="usb-test"))["items"]], ["Old", "New"])
            saved = append.version(target)
            with self.assertRaisesRegex(rb.Refused, "already exists"):
                rb.app_export(params)
            self.assertEqual(append.version(target), saved)

    def test_usb_protects_existing_volume(self):
        with patch.object(usb, "device", return_value=(self.path.parent, {"can_export": False})), \
             patch.object(usb, "CLI", self.path), patch.object(usb, "generate") as generate:
            with self.assertRaisesRegex(rb.Refused, "Protected volume"):
                usb.export({}, [], {"device": "usb-test"}, lambda _: True)
            generate.assert_not_called()

    @unittest.skipUnless(usb.CLI.is_file(), "install optional rbx-cli")
    def test_usb_export(self):
        # Simulate only the mounted volume and the confirmation. Use the real exporter and reader.
        root = self.path.parent.resolve()
        target = root / "usb"
        target.mkdir()
        with rb.database(self.path) as db:
            for i in ("1", "2"):
                file = root / (i + ".wav")
                with wave.open(str(file), "wb") as w:
                    w.setparams((2, 2, 44100, 0, "NONE", "NONE"))
                    w.writeframes(bytes(44100 * 4 * (10 + int(i))))
                db.get_content(ID=i).FolderPath = str(file)
            db.commit()
        playlist = rb.edit(self.path, dict(name="Teste", tracks=["rb2", "rb1"]), rb.fingerprint(self.path))
        device = dict(id="usb-test", name="TEST", can_export=True, free=10**9, libraries=["PIONEER"])
        with patch.object(usb, "devices", return_value=[(target, device)]), patch.object(rb, "ask", return_value=True), \
             patch.object(usb, "get_rekordbox_pid", return_value=0), patch.object(usb, "EXPORTS", root / "local"):
            for dest in ("mac", "usb-test"):
                args = dict(device=dest, playlists=[playlist["playlist"]])
                plan = rb.run("rekordbox_export_usb", args)
                self.assertFalse(plan["saved"])
                result = rb.run("rekordbox_export_usb", dict(args, preview=plan["preview"]))
                self.assertTrue(result["saved"])
                base = usb.EXPORTS / result["folder"] if dest == "mac" else target
                for file in ("export.pdb", "exportLibrary.db"):
                    self.assertTrue((base / "PIONEER/rekordbox" / file).is_file())
            tree = rb.run("rekordbox_usb", dict(device="usb-test"))
            tracks = rb.run("rekordbox_usb", dict(device="usb-test", playlist=tree["items"][0]["id"]))
            self.assertEqual([x["title"] for x in tracks["items"]], ["Título 2", "Título 1"])

    def organize(self, device, **kwargs):
        name = "rekordbox_organize"
        args = dict(device=device, **kwargs)
        plan = rb.run(name, args)
        self.assertFalse(plan["saved"])
        self.assertRaises(rb.Refused, rb.run, name, dict(args, preview="stale"))
        return rb.run(name, dict(args, preview=plan["preview"]))

    def remove(self, device, playlist, name):
        tool = "rekordbox_delete_playlist"
        args = dict(device=device, playlist=playlist)
        plan = rb.run(tool, args)
        self.assertEqual(plan["name"], name)
        args["preview"] = plan["preview"]
        self.assertRaises(rb.Refused, rb.run, tool, args)
        self.assertRaises(rb.Refused, rb.run, tool, dict(args, confirm_name="wrong"))
        self.assertTrue(rb.run(tool, dict(args, confirm_name=name))["saved"])

    def test_job_status(self):
        import rekordbox_jobs as jobs
        root = self.path.parent / "jobs"
        root.mkdir()
        job = "b" * 32
        def work(name, args):
            self.assertEqual(name, "rekordbox_export_usb")
            rb.progress("copy", 1, 2)
            self.assertEqual(rb.run("rekordbox_export_status", dict(job=job))["current"], 1)
            return dict(saved=True, tracks=2)
        with patch.object(jobs, "ROOT", root), patch.object(sys, "argv", ["rb", "--job", job]):
            jobs.save(job, dict(state="starting"))
            self.assertRaises(rb.Refused, jobs.status, "../master.db")
            jobs.worker(job, work, {})
            self.assertEqual(jobs.status(job)["state"], "verified")
            jobs.worker(job, lambda name,args: dict(saved=False), {})
            self.assertEqual(jobs.status(job)["state"], "failed")

    def test_folder_tree(self):
        self.organize("local", folders=["Sets/Clube", "_2025"],
                      playlists=[dict(folder="Sets/Clube", name="Pico", tracks=["rb2", "rb1"])])
        def lists():
            result = rb.run("rekordbox_playlists", {})
            self.assertEqual(result["folder_management"]["tool"], "rekordbox_organize")
            return {p["name"]: p for p in result["items"]}
        old = lists()
        club, peak = old["Clube"]["id"], old["Pico"]["id"]
        before = rb.fingerprint(self.path)
        for moves in [
            [dict(playlist="r10", folder="Sets")],
            [dict(playlist="r10", folder="Sets/Clube/X")],
            [dict(playlist=club, folder="Sets/Clube")],
            [dict(playlist="r10", new_name="_2025")],
            [dict(playlist="r10", new_name="bad/name")],
            [dict(playlist="r10", new_name="A"), dict(playlist="r10", folder="B")],
            [dict(playlist="r10", folder="Sets/Clube/Pico")],
            [dict(playlist="r11", new_name="X")],
            [dict(playlist="u10", folder="_2025")],
            [dict(playlist="r10")],
        ]:
            with self.subTest(moves=moves):
                self.assertRaises(rb.Refused, rb.run, "rekordbox_organize", dict(device="local", moves=moves))
        self.assertEqual(before, rb.fingerprint(self.path))
        result = self.organize("local", moves=[dict(playlist="r10", folder="_2026", new_name="Festas"),
                                               dict(playlist=club, new_name="São Paulo")],
                               folders=["2027/Sets", "2027/Momentos"])
        self.assertEqual(result["moved"][0]["to_path"], "_2026/Festas")
        self.assertEqual(result["renamed"][1]["to_path"], "_2026/Festas/São Paulo")
        saved = lists()
        self.assertEqual(saved["Festas"]["id"], "r10")
        self.assertEqual(saved["Festas"]["parent"], saved["_2026"]["id"])
        self.assertEqual(saved["São Paulo"]["id"], club)
        self.assertEqual(saved["São Paulo"]["parent"], "r10")
        self.assertEqual(saved["Pico"]["parent"], club)
        first = rb.run("rekordbox_playlists", dict(inventory=True, limit=1))
        full = rb.run("rekordbox_playlists", dict(inventory=True, version=first["version"]))
        self.assertEqual(full["missing"], ["rb1", "rb2"])
        self.assertEqual(next(row for row in full["items"] if row["id"] == peak)["tracks"], ["rb2", "rb1"])
        self.assertEqual([t["id"] for t in rb.run("rekordbox_playlists", dict(id=peak))["items"]], ["rb2", "rb1"])
        self.organize("local", moves=[dict(playlist=club, folder="")])
        self.assertRaises(rb.Refused, rb.run, "rekordbox_playlists", dict(inventory=True, version=first["version"]))
        self.assertIsNone(lists()["São Paulo"]["parent"])

    def test_manage_local(self):
        self.assertRaises(rb.Refused, rb.run, "rekordbox_delete_playlist", dict(device="local", playlist="r10"))
        self.assertRaises(rb.Refused, rb.run, "rekordbox_delete_playlist", dict(device="local", playlist="r11"))
        result = self.organize("local", archive="_2026", folders=["GENRE", "Momentos/Abertura"],
                               playlists=[dict(folder="GENRE", name="House", tracks=["rb2","rb1"])])
        self.assertTrue(result["saved"])
        self.assertEqual(len(result["moved"]), 2)
        with rb.database(self.path) as db:
            p = db.get_playlist(Name="House").one()
            pid = "r"+p.ID
            self.assertEqual(rb.songs(p), ["2","1"])
            self.assertEqual(db.get_playlist(ID="10").ParentID, db.get_playlist(Name="_2026").one().ID)
        self.organize("local", moves=[dict(playlist=pid, folder="Momentos/Abertura")])
        self.remove("local",pid,"House")
        self.assertEqual(rb.run("rekordbox_search", {})["total"], 2)
        self.assertRaises(rb.Refused, rb.run, "rekordbox_playlists", dict(id=pid))

    @unittest.skipUnless(usb.CLI.is_file(), "install rbx-cli")
    def test_manage_usb(self):
        root = self.path.parent.resolve()
        target = root / "usb"
        target.mkdir()
        source = root / "a.wav"
        with wave.open(str(source), "wb") as w:
            w.setparams((2, 2, 44100, 0, "NONE", "NONE"))
            w.writeframes(bytes(44100 * 4 * 10))
        device = dict(name="TEST", can_export=True, free=10**9, libraries=["PIONEER"], format="FAT32")
        params = dict(destination="usb-test", lists=[dict(name="Old", tracks=[dict(path=str(source), cues=MARKERS, genre="House")])])
        with patch.object(usb, "device", return_value=(target, device)), patch.object(rb, "ask", return_value=True), \
             patch.object(usb, "get_rekordbox_pid", return_value=0), patch.object(append, "BACKUPS", root / "usb-backups"), \
             patch.object(append, "get_rekordbox_pid", return_value=0), patch("rekordbox_organize.get_rekordbox_pid",return_value=0):
            self.assertTrue(rb.app_export(params)["saved"])
            device["existing"] = True
            self.organize("usb-test", archive="_backup", by_genre="2027/GENRE", genre_map={"House":"Groove"}, folders=["Momentos"])
            def lists():
                return {p["name"]:p for p in usb.inspect(dict(device="usb-test"))["items"]}
            items = lists()
            inventory = usb.inspect(dict(device="usb-test", inventory=True))
            self.assertEqual(inventory["uniqueTracks"], 1)
            self.assertEqual(inventory["missing"], [])
            self.assertRaises(rb.Refused, usb.inspect, dict(device="usb-test", inventory=True, version="changed"))
            self.assertEqual(items["Old"]["parent"],items["_backup"]["id"])
            self.assertEqual(items["Groove"]["parent"],items["GENRE"]["id"])
            self.assertEqual(items["GENRE"]["parent"],items["2027"]["id"])
            self.organize("usb-test", moves=[dict(playlist=items["GENRE"]["id"], folder="_backup", new_name="Gêneros anteriores"),
                                             dict(playlist=items["Old"]["id"], new_name="Set anterior")])
            saved = lists()
            self.assertEqual(saved["Gêneros anteriores"]["parent"], items["_backup"]["id"])
            self.assertEqual(saved["Gêneros anteriores"]["id"], items["GENRE"]["id"])
            self.assertEqual(saved["Groove"]["parent"], items["GENRE"]["id"])
            self.assertEqual(saved["Set anterior"]["id"], items["Old"]["id"])
            self.assertEqual(saved["Set anterior"]["count"], 1)
            self.organize("usb-test", moves=[dict(playlist=items["Groove"]["id"],folder="Momentos")])
            self.assertEqual(lists()["Groove"]["parent"],items["Momentos"]["id"])
            before = append.version(target)
            with patch.object(rb, "ask", return_value=False):
                with self.assertRaisesRegex(rb.Refused, "Cancelled"):
                    self.remove("usb-test",items["Old"]["id"],"Set anterior")
            self.assertEqual(before, append.version(target))
            self.remove("usb-test",items["Old"]["id"],"Set anterior")
            self.assertNotIn("Set anterior",lists())
            self.assertEqual(lists()["Groove"]["count"],1)
            with append.modern(target/append.CATALOG) as db:
                self.assertEqual(db.get_cue().count(),3)
            self.assertEqual(len(list(target.rglob("*.wav"))),1)

    def test_refusals(self):
        for changes in [dict(tracks=["rb3"]), dict(tracks=["rb1","rb1"]), dict(tracks=["rb1","rb123"]),
                        dict(tracks=[]), dict(name=" "), dict(folder="r11"), dict(playlist="r10")]:
            self.assertRaises(rb.Refused, rb.run, "rekordbox_preview_playlist", dict(self.args, **changes))
        for playlist in ("r10", "r11"):
            self.assertRaises(rb.Refused, rb.run, "rekordbox_preview_playlist", dict(playlist=playlist, tracks=["rb1"]))
        plan = rb.run("rekordbox_preview_playlist", self.args)
        write = dict(self.args, preview=plan["preview"])
        self.assertRaises(rb.Refused, rb.run, "rekordbox_write_playlist", dict(write, name="Different"))
        with patch.object(rb, "confirm", return_value=False):
            self.assertRaises(rb.Refused, rb.run, "rekordbox_write_playlist", write)
        with patch.object(rb, "get_rekordbox_pid", return_value=33):
            self.assertRaises(rb.Refused, rb.run, "rekordbox_write_playlist", write)
        with patch.object(rb, "BACKUPS", self.path):
            self.assertRaises(OSError, rb.run, "rekordbox_write_playlist", write)
        self.assertEqual(rb.fingerprint(self.path), self.before)
        with self.path.with_name(rb.XML).open("a") as f:
            f.write(" ")
        self.assertRaises(rb.Refused, rb.run, "rekordbox_write_playlist", write)
        self.assertFalse(rb.BACKUPS.exists())


if __name__ == "__main__":
    unittest.main()
