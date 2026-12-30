#!/bin/zsh
# Moca's copy to the cloud against a pretend project on this Mac: signing in, only what changed is sent, nothing is lost
# when the internet drops, and the password never touches the disk.
set -euo pipefail
repo=${0:A:h:h:h}; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
export HOME=$t/home; mkdir -p "$HOME/Music" "$t/midi/a/bass_samples"
for n in 220 330; do ffmpeg -nostdin -v error -f lavfi -i "sine=$n:duration=1" "$HOME/Music/$n.wav"; done
PYTHONDONTWRITEBYTECODE=1 python3 - "$repo" "$t" <<'PY'
import json, os, re, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
repo, t = sys.argv[1:]; home = os.environ["HOME"]
one, two = f"{home}/Music/220.wav", f"{home}/Music/330.wav"
KEYS = {"tracks": "id", "analyses": "track_id,kind,recipe,result", "track_files": "owner,path", "track_tags": "owner,track_id", "stems": "owner,folder",
        "midi": "owner,folder", "sets": "owner,id", "set_tracks": "owner,set_id,benched,position", "folders": "owner,id", "playlists": "owner,id",
        "renders": "track_id,kind,recipe"}
class Fake:
    tables, files, wrote, live, tokens, member, broken = {k: {} for k in KEYS}, {}, [], "tok0", 0, True, False
    about = {"username": None, "can_invite": False}
class Project(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def say(self, status, body=None):
        data = b"" if body is None else json.dumps(body).encode()
        self.send_response(status); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def handle_all(self):
        raw = self.rfile.read(int(self.headers.get("Content-Length") or 0)); url = urllib.parse.urlparse(self.path); q = dict(urllib.parse.parse_qsl(url.query))
        assert self.headers["apikey"] == "public-key" and self.headers["User-Agent"] == "Mocawave"
        if url.path == "/auth/v1/token":
            b = json.loads(raw)
            if q["grant_type"] == "password" and b["password"] != "right-one": return self.say(400, {"error_code": "invalid_credentials"})
            if q["grant_type"] == "refresh_token" and b["refresh_token"] != "r-" + Fake.live: return self.say(400, {})
            Fake.tokens += 1; Fake.live = f"tok{Fake.tokens}"
            return self.say(200, {"access_token": Fake.live, "refresh_token": "r-" + Fake.live, "expires_in": 3600, "user": {"id": "me", "email": "dj@example.com"}})
        if url.path == "/functions/v1/mocawave-join":
            b = json.loads(raw); assert set(b) == {"email", "username", "password", "invite"}
            if b["invite"] != "ABCDE-23456": return self.say(400, {"code": "bad_invite"})
            if b["username"] == "odd": return self.say(502, {"code": "failed"})
            Fake.member = True; Fake.about = {"username": b["username"], "can_invite": False}; return self.say(200, {"ok": True})
        if self.headers["Authorization"] != "Bearer " + Fake.live: return self.say(401, {"message": "JWT expired"})
        if url.path.startswith("/auth/v1/logout"): return self.say(204)
        if url.path == "/rest/v1/rpc/is_member": return self.say(200, Fake.member)
        if url.path == "/rest/v1/rpc/invite": return self.say(200, "NEWCD-34567") if Fake.about["can_invite"] else self.say(403, {"code": "42501"})
        if url.path == "/rest/v1/members": return self.say(200, [Fake.about])
        if Fake.broken: return self.say(503, {})
        if url.path.startswith("/storage/v1/object/list/"):
            prefix, seen = json.loads(raw)["prefix"] + "/", {}
            for name, data in Fake.files.items():
                if name.startswith(prefix):
                    head, _, rest = name[len(prefix):].partition("/"); seen[head] = {"name": head, "id": None if rest else "x", "metadata": None if rest else {"size": len(data)}}
            return self.say(200, list(seen.values()))
        if url.path.startswith("/storage/v1/object/authenticated/mocawave/"):
            data = Fake.files.get(urllib.parse.unquote(url.path.split("/mocawave/", 1)[1]))
            if data is None: return self.say(404, {})
            self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); return self.wfile.write(data)
        if url.path.startswith("/storage/v1/object/mocawave/"):
            name = urllib.parse.unquote(url.path.split("/mocawave/", 1)[1])
            if not re.fullmatch(r"[\w/!\-.*'() &$@=;:+,?]*", name, re.A): return self.say(400, {"error": "InvalidKey"})
            Fake.files[name] = raw; Fake.wrote.append(name); return self.say(200, {})
        table = url.path.rsplit("/", 1)[1]; rows = Fake.tables[table]; keys = KEYS[table].split(",")
        if self.command == "GET":
            some = lambda name: set(json.loads("[" + q[name][4:-1] + "]")); named = [n for n in ("id", "track_id", "kind", "recipe") if n in q]
            return self.say(200, [{k: r.get(k) for k in q["select"].split(",")} for r in rows.values()
                                  if ("added_by" not in q or r["added_by"] != "me") and all(r[n] in some(n) for n in named)])
        assert self.headers["Content-Profile"] == "mocawave"
        if self.command == "POST":
            for r in json.loads(raw):
                Fake.wrote.append(table); k = tuple(str(r[x]) for x in keys); new = {**rows.get(k, {}), **r}
                rows[k] = rows.get(k, new) if "ignore-duplicates" in self.headers["Prefer"] else new
        if self.command == "PATCH":
            for r in rows.values():
                if r["folder"] == q["folder"][3:]: r.update(json.loads(raw))
        if self.command == "DELETE":
            for k in [k for k, r in rows.items() if r["set_id"] == q["set_id"][3:] and str(r["benched"]).lower() == q["benched"][3:] and r["position"] >= int(q["position"][4:])]: del rows[k]
        self.say(201)
    do_GET = do_POST = do_PATCH = do_DELETE = handle_all
project = ThreadingHTTPServer(("127.0.0.1", 0), Project); threading.Thread(target=project.serve_forever, daemon=True).start()
open(f"{t}/env", "w").write(f"MOCAWAVE_CLOUD_URL=http://127.0.0.1:{project.server_port}\nMOCAWAVE_CLOUD_KEY=public-key\nMOCA_MIDI={t}/midi\nMOCA_STEMS={t}/none\nMOCA_PRIVATE=other, my b\u00e4nd\n")

# The app's own folder, handed over file by file
root = f"{home}/app/Library"; sup = "Application Support"
def put(name, value):
    path = f"{root}/{name}"; os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "wb").write(value if isinstance(value, bytes) else json.dumps(value).encode())
night = lambda *tracks: [{"id": "b" * 8 + "-0000-4000-8000-000000000000", "name": "Night", "minutes": 60, "moments": [{"name": "All", "tracks": list(tracks)}]}]
put("sets.json", night("file://" + one, "file://" + two))
put(f"{sup}/Mocawave-1.6/DJLoudness.json", {one: {"lufs": -9.0}, two: {"lufs": -8.0}})
put(f"{sup}/mocawave/stems/s1/manifest.json", {"model": "m", "source": {"path": one}, "stems": [{"name": "bass"}]}); put(f"{sup}/mocawave/stems/s1/bass.flac", b"f" * 3_000_000)
json.dump({"bpm": 120, "source": {"path": two}}, open(f"{t}/midi/a/manifest.json", "w")); open(f"{t}/midi/a/bass.mid", "wb").write(b"MThd")
open(f"{t}/midi/a/bass_samples/bass_D#2.wav", "wb").write(b"RIFF"); open(f"{t}/midi/a/run.log", "w").write("private")

import socket
with socket.socket() as free: free.bind(("127.0.0.1", 0)); port = str(free.getsockname()[1])
def moca():
    child = subprocess.Popen([sys.executable, "-B", f"{repo}/api/src/server.py"], env={**os.environ, "MOCA_SET_AGENT_PORT": port, "MOCA_ENV_FILE": f"{t}/env", "MOCA_CLOUD": f"{t}/cloud", "MOCA_EARS": f"{t}/no-ears"},
                             stdout=open(f"{t}/log", "a"), stderr=subprocess.STDOUT)
    for _ in range(100):
        try: ask(""); return child
        except (OSError, urllib.error.URLError): time.sleep(0.1)
    raise SystemExit("Moca did not start")
def ask(path, body=None, headers={"X-Mocawave": "1"}):
    data = body if isinstance(body, (bytes, type(None))) else json.dumps(body).encode()
    try:
        with urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{port}/{path}", data=data, headers=headers), timeout=30) as r: return json.loads(r.read())
    except urllib.error.HTTPError as e: return json.loads(e.read())
def backup(expect=None):
    files = {os.path.relpath(os.path.join(d, f), root): [os.path.getsize(os.path.join(d, f)), os.path.getmtime(os.path.join(d, f))] for d, _, fs in os.walk(root) for f in fs}
    want = ask("cloud/look", {"root": root, "files": files})["want"]; Fake.wrote.clear()
    for name in want: assert ask("cloud/file/" + urllib.parse.quote(name), open(f"{root}/{name}", "rb").read()) == {"ok": True}, name
    ask("cloud/send", {})
    for _ in range(200):
        cloud = ask("")["cloud"]
        if not cloud["busy"]: break
        time.sleep(0.05)
    assert (cloud["problem"] is None) == (expect is None), cloud
    return sorted(want), list(Fake.wrote), cloud

child = moca()
try:
    first = ask("")["cloud"]; assert first["ready"] and first["email"] is None
    assert ask("cloud/look", {"root": root, "files": {}})["error"] == "signed_out"
    assert ask("cloud/enter", {"email": "dj@example.com", "password": "bad"})["error"] == "wrong"
    Fake.member = False; assert ask("cloud/enter", {"email": "dj@example.com", "password": "right-one"})["error"] == "not_listed" and ask("")["cloud"]["email"] is None
    # Joining: an invitation that is not valid leaves nobody signed in; a good one signs in at once. Only a host invites.
    new = {"email": "dj@example.com", "name": "nina", "password": "right-one", "invite": "ABCDE-23456"}
    assert ask("cloud/join", {**new, "invite": "nope"})["error"] == "bad_invite" and ask("cloud/join", {**new, "name": "odd"})["error"] == "failed" and ask("")["cloud"]["email"] is None
    joined = ask("cloud/join", new); assert (joined["email"], joined["name"], joined["host"]) == ("dj@example.com", "nina", False), joined
    assert ask("cloud/invite", {})["error"] == "not_host" and ask("cloud/invite", {}, headers={})["error"] == "forbidden"
    Fake.about = {"username": "nina", "can_invite": True}; assert ask("cloud/enter", {"email": "dj@example.com", "password": "right-one"})["host"] is True
    assert ask("cloud/invite", {}) == {"code": "NEWCD-34567"}
    assert ask("cloud/look", {"root": root, "files": {}}, headers={})["error"] == "forbidden"

    want, wrote, cloud = backup(); T = Fake.tables
    assert len(want) == 4 and len(T["tracks"]) == 2 and len(T["set_tracks"]) == 2 and cloud["last"] and cloud["done"] == cloud["total"]
    names = {n.split("/", 3)[3] for n in Fake.files}; assert names == {"a/manifest.json", "a/bass.mid", "a/bass_samples/bass_Ds2.wav", "s1/manifest.json", "s1/bass.flac"}, names
    stem = next(iter(T["stems"].values())); assert stem["cloud_folder"].startswith("me/stems/") and stem["folder"] == "~/app/Library/Application Support/mocawave/stems/s1"
    assert next(iter(T["midi"].values()))["cloud_folder"].endswith("/a") and not os.path.exists(f"{t}/cloud/library/{sup}/mocawave/stems/s1/bass.flac")
    assert backup()[:2] == ([], []), "nothing changed, so nothing is sent"

    # A shorter set, an expired sign-in and a restart
    put("sets.json", night("file://" + two)); Fake.live = "expired"; Fake.tokens += 1
    json.dump({**json.load(open(f"{t}/cloud/session.json"))}, open(f"{t}/cloud/session.json", "w"))
    session = json.load(open(f"{t}/cloud/session.json")); Fake.live = session["refresh"][2:]; session["token"] = "old"; json.dump(session, open(f"{t}/cloud/session.json", "w"))
    child.terminate(); child.wait(); child = moca()
    Fake.about = {"username": "nina.b", "can_invite": False}; want, wrote, about = backup(); assert (about["name"], about["host"]) == ("nina.b", False), about
    assert want == ["sets.json"] and set(wrote) == {"sets", "set_tracks"} and len(T["set_tracks"]) == 1, (want, wrote, len(T["set_tracks"]))

    # The drive with the music is unplugged: the set keeps its track
    os.rename(two, two + ".away"); put(f"{sup}/Mocawave-1.6/DJLoudness.json", {one: {"lufs": -7.0}, two: {"lufs": -8.0}}); backup()
    assert next(iter(T["sets"].values()))["data"]["moments"][0]["tracks"] and len(T["set_tracks"]) == 1; os.rename(two + ".away", two)

    # The project fails in the middle: said, and made up for later. Somebody else's track is left alone.
    put(f"{sup}/Mocawave-1.6/DJLoudness.json", {one: {"lufs": -6.0}, two: {"lufs": -5.0}}); Fake.broken = True; backup("broken"); Fake.broken = False
    # Every version stays. What a friend already has made the same way is not sent again; made another way, it is.
    backup(); loud = lambda: sorted((r["data"]["lufs"], r["recipe"]) for r in T["analyses"].values() if r["kind"] == "loudness" and r["added_by"] == "me")
    assert loud() == [(n, "mocawave-loudness/1") for n in (-9.0, -8.0, -7.0, -6.0, -5.0)], loud()
    for r in T["analyses"].values(): r["added_by"] = "friend"
    put(f"{sup}/Mocawave-1.6/DJLoudness.json", {one: {"lufs": -3.0}, two: {"lufs": -5.0, "recipe": "mocawave-loudness/2"}}); backup()
    assert loud() == [(-5.0, "mocawave-loudness/2")], loud()

    # Three people, one recording. A paid for listening; B and C, with no key and no models, get the same notes with who made them and when.
    ids = {r["title"]: r["id"] for r in T["tracks"].values()}; words = {g: ["Deep House"] for g in ("genres", "moods", "moments", "sounds")}
    def add(title, kind, recipe, data, at="2026-12-01T10:00:00Z", by="A"):
        T["analyses"][ids[title], kind, recipe, at] = {"track_id": ids[title], "kind": kind, "recipe": recipe, "result": at, "data": data, "made_at": at, "added_at": at, "added_by": by}
    notes = lambda about: {"about": about, "traits": ["Warm Chords"], "vocals": "none", "tags": {"genres": ["Deep House"], "moods": [], "moments": [], "sounds": []}}
    levels = {n: 0.5 for n in ("voice", "drums", "bass", "percussion", "aggressive", "dark")}
    add("220", "heard", "gpt-6.3-astra/listen-1", notes("From A.")); add("220", "heard", "gpt-6.3-astra/listen-0", notes("An older way."), "2026-12-20T10:00:00Z"); add("220", "sound", "mocawave-ears/1", levels)
    add("220", "voices", "gpt-6.3-astra/parts-1", {"voice": [{"from": 1, "to": 2}], "solo": [], "searched": True, "kick": 0.5}); add("330", "heard", "gpt-6.3-astra/listen-1", {"about": 7})
    spots = [{"start": 0, "name": "intro", "why": "Kick alone"}, {"start": 30, "name": "drop", "why": "Bass enters"}]
    add("220", "sections", "gpt-6.3-astra/sections-1", {"cues": [], "heard": {"sections": spots}}); add("220", "sections", "mocawave-cues/12", {"cues": [{"time": 1}]}, "2026-12-20T10:00:00Z")
    wanted = {"vocabulary": words, "cloud": True, "tracks": [{"id": "t1", "path": one, "title": "x"}]}
    for person in ("B", "C"):
        got = ask("listen", wanted); note = got["tracks"][0]
        assert (note["about"], note["by"], note["recipe"], note["at"]) == ("From A.", "astra", "gpt-6.3-astra/listen-1", "2026-12-01T10:00:00Z") and got["unheard"] == [], got
        assert got["sounds"]["t1"]["bass"] == 0.5 and note["genres"] == ["Deep House"] and ask("measure", wanted)["sounds"]["t1"]["recipe"] == "mocawave-ears/1"
        assert note["heard"] == {"sections": spots, "recipe": "gpt-6.3-astra/sections-1", "at": "2026-12-01T10:00:00Z"} and ask("sections", {"path": one, "cloud": True}) == {**note["heard"], "parts": note["parts"], "cost": 0}, note
        spans = ask("parts", {"path": one, "cloud": True}); assert spans["voice"] == [{"from": 1, "to": 2}] and spans["cost"] == 0 and "kick" not in spans, spans
        assert note["parts"] == spans
    # The small waves too, only of the version the app reads, and only when a copy in the cloud was asked for.
    wave = {"bars": [0.5] * 96, "low": [9] * 96, "mid": [8] * 96, "high": [7] * 96}
    add("220", "waveform", "mocawave-waveform/3", wave); add("330", "waveform", "mocawave-waveform/2", {"bars": [0.5] * 96})
    drawn = lambda **more: ask("waves", {"tracks": [one, two, "/etc/hosts"], "version": 3, "cloud": True, **more})["waves"]
    assert drawn() == {one: wave} and drawn(cloud=False) == {} and drawn(version=9) == {}, drawn()
    # Stems and MIDI, once for everybody. A's went up whole; the same audio under another name gets them, ready to open.
    def raw(path):
        try:
            with urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{port}/{path}", headers={"X-Mocawave": "1"}), timeout=30) as r: return r.read()
        except urllib.error.HTTPError as e: return e.code
    find = lambda kind, path, **more: json.loads(raw(kind + "?" + urllib.parse.urlencode({"path": path, **more})) if raw(kind + "?" + urllib.parse.urlencode({"path": path, **more})) != 404 else b"null")
    assert not T["renders"] and find("stems", one) is None, "a folder that is not whole is not shared"
    names = ["vocals", "drums", "bass"]; stems = lambda path, model="BS-Roformer-SW.ckpt": {"version": 1, "model": model, "source": {"path": path, "size": 5, "duration": 1.0}, "source_mtime_ns": 7,
                                                                                         "stems": [{"name": n, "file": n + ".flac", "bytes": 1000 + i} for i, n in enumerate(names)]}
    def split(folder, path, model="BS-Roformer-SW.ckpt"):
        for i, n in enumerate(names): put(f"{folder}/{n}.flac", n[0].encode() * (1000 + i))
        put(f"{folder}/manifest.json", stems(path, model))
    split(f"{sup}/mocawave/stems/s2", one); split(f"{sup}/mocawave/stems/s3", one); _, wrote, _ = backup()
    assert len(T["renders"]) == 1 and len([w for w in wrote if w.endswith("vocals.flac")]) == 1, "two copies on one Mac, one in the cloud"
    row = next(iter(T["renders"].values())); assert home not in json.dumps(row) and "source_mtime_ns" not in row["manifest"] and set(row["files"]) == {n + ".flac" for n in names}, row
    assert backup()[:2] == ([], []) and {r["cloud_folder"] for r in T["stems"].values() if not r["folder"].endswith("s1")} == {row["folder"]}
    twin = f"{home}/Music/the same.wav"; open(twin, "wb").write(open(one, "rb").read()); os.utime(twin, (1, 1)); got = find("stems", twin)
    assert got["status"] == "ready" and got["manifest"]["source"] == {"path": os.path.realpath(twin), "size": os.path.getsize(twin), "duration": 1.0} and len(got["key"]) == 64
    assert raw(f"stems/file?key={got['key']}&name=drums") == b"d" * 1001 and raw(f"stems/file?key={got['key']}&name=manifest.json") == 404 and raw(f"midi/file?key={got['key']}&name=drums") == 404
    assert find("stems", two) is None and raw("stems/file?key=x&name=drums") == 404 and ask("stems?path=" + urllib.parse.quote(one), headers={})["error"] == "forbidden"
    # Playlists live up there: they come back with the files of this Mac, and what is not here keeps its place.
    ids = {r["title"]: r["id"] for r in T["tracks"].values()}; pid = "c" * 8 + "-0000-4000-8000-000000000000"
    put("playlists.json", [{"id": pid.upper(), "name": "Sunset", "tracks": [two, "cloud:" + "d" * 8 + "-0000-4000-8000-000000000000", one, "/gone.wav"], "changed": 1700000000.25, "folder": "Rio 27"}])
    _, wrote, _ = backup(); row_ = next(iter(T["playlists"].values()))
    assert wrote == ["playlists"] and row_["owner"] == "me" and row_["tracks"][0] == ids["330"] and len(row_["tracks"]) == 3 and row_["tracks"][2] == next(r["track_id"] for r in T["track_files"].values() if r["path"] == "~/Music/220.wav"), (wrote, row_)
    back = ask("cloud/playlists", {})["playlists"]; assert len(back) == 1 and back[0]["folder"] == "Rio 27" and back[0]["tracks"][0] == two and back[0]["tracks"][1] == "cloud:" + "d" * 8 + "-0000-4000-8000-000000000000" and back[0]["tracks"][2] == one, back
    assert (back[0]["id"], back[0]["changed"], back[0]["gone"]) == (pid, 1700000000.25, False) and backup()[:2] == ([], [])
    assert ask("cloud/playlists", {}, headers={})["error"] == "forbidden"
    # Somebody else made it first: the files stay here and the row points at theirs.
    for r in T["renders"].values(): r["folder"], r["added_by"] = r["folder"].replace("me/", "friend/"), "friend"
    split(f"{sup}/mocawave/stems/s4", one); want, wrote, _ = backup(); assert not [w for w in wrote if "/" in w] and not os.path.exists(f"{t}/cloud/library/{sup}/mocawave/stems/s4/bass.flac"), wrote
    assert next(r for r in T["stems"].values() if r["folder"].endswith("s4"))["cloud_folder"].startswith("friend/") and backup()[:2] == ([], [])
    split(f"{sup}/mocawave/stems/s5", two, "htdemucs_6s"); backup(); assert len(T["renders"]) == 2 and find("stems", two) is None, "a rougher model is kept, not offered"
    # Music that is not out yet: kept for its owner, shared with nobody.
    song = f"{home}/Music/My Bänd - demo.wav"; subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=440:duration=1", song], check=True)
    split(f"{sup}/mocawave/stems/s6", song); _, wrote, _ = backup(); assert any(w.endswith("s6/bass.flac") for w in wrote) and len(T["renders"]) == 2 and find("stems", song) is None
    # MIDI goes by tempo, and the older kind only when no tempo is asked.
    def midi(folder, version, bpm):
        os.makedirs(f"{t}/midi/{folder}/kit", exist_ok=True); open(f"{t}/midi/{folder}/bass.mid", "wb").write(b"MThd" + folder.encode()); open(f"{t}/midi/{folder}/kit/D#2.wav", "wb").write(b"RI")
        json.dump({"version": version, "bpm": bpm, "source": {"path": two, "size": 1}, "files": [{"name": "bass.mid", "bytes": 4 + len(folder)}, {"name": "kit/D#2.wav", "bytes": 2}]}, open(f"{t}/midi/{folder}/manifest.json", "w"))
    midi("new", 26, 124.006); midi("old", 1, 124.0); backup()
    fresh, older = find("midi", two, bpm=124.006), find("midi", two); assert find("midi", two, bpm=124.0)["key"] == fresh["key"] and find("midi", two, bpm=125.0) is None
    assert fresh["manifest"]["version"] == 26 and older["manifest"]["version"] == 1 and find("midi", two, bpm=123.9) is None
    assert raw(f"midi/file?key={fresh['key']}&name=bass.mid") == b"MThdnew" and raw(f"midi/file?key={older['key']}&name=kit/D%232.wav") == b"RI"
    Fake.files[row["folder"] + "/bass.flac"] = b"short"; got = find("stems", one); assert raw(f"stems/file?key={got['key']}&name=bass") == 502, "a file that is not whole is refused"
    Fake.broken = True; assert find("stems", one) is None; Fake.broken = False
    # Only this Mac, broken notes, or no internet: nothing is reused, and it says what listening needs.
    assert ask("listen", {**wanted, "cloud": False})["error"] == "no_ears" and ask("listen", {**wanted, "tracks": [{"id": "t2", "path": two}]})["error"] == "no_ears"
    Fake.broken = True; assert ask("listen", wanted)["error"] == "no_ears"; Fake.broken = False
    # What came from A does not go back up as B's.
    put(f"{sup}/Mocawave-1.6/DJHeard.json", {one: {**notes("From A."), "by": "astra", "recipe": note["recipe"], "at": note["at"]}}); _, wrote, _ = backup(); assert "analyses" not in wrote, wrote

    assert ask("cloud/file/" + urllib.parse.quote("../../out.txt", safe=""), b"x")["error"] == "bad_request" and not os.path.exists(f"{t}/out.txt")
    assert ask("cloud/leave", {})["email"] is None and not os.path.exists(f"{t}/cloud/session.json") and len(T["tracks"]) == 3
finally:
    child.terminate(); child.wait()
for base, _, names in os.walk(t):
    for n in names:
        if n != "env" and b"right-one" in open(f"{base}/{n}", "rb").read(): raise SystemExit("the password was written in " + n)
assert os.stat(f"{t}/cloud").st_mode & 0o77 == 0
print("PASS: only what changed goes up, every version stays, one person's analyses, stems and MIDI serve the others, and the password is never kept")
PY
