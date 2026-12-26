#!/bin/zsh
# Discover end to end with the app closed: a chat, the connector, Moca, a pretend project and a pretend shop. What is sent
# to the shop is only the artist and the title of a suggestion.
set -euo pipefail
repo=${0:A:h:h:h}; box=$(mktemp -d); trap 'kill $moca 2>/dev/null || true; rm -rf $box' EXIT
port=$((48000 + RANDOM % 900)); base=$((port + 1000))
export MOCA_SET_AGENT_PORT=$port MOCA_ENV_FILE=$box/.env MOCA_APP=wave.mocawave.nothing.here MOCA_STARTER= MOCA_CLOUD=$box/cloud HOME=$box PYTHONDONTWRITEBYTECODE=1
export MOCA_APPLE_URL=http://127.0.0.1:$base/search BASE_PORT=$base BOX=$box CONNECTOR=$repo/api/src/connector.py REPO=$repo
print "MOCAWAVE_CLOUD_URL=http://127.0.0.1:$base\nMOCAWAVE_CLOUD_KEY=public-key\nMOCA_PRIVATE=demo house" > $box/.env
mkdir -p $box/cloud
python3 $repo/api/src/server.py > $box/log 2>&1 & moca=$!
python3 - <<'PY'
import hashlib, json, os, pathlib, subprocess, sys, tempfile, threading, time, urllib.parse, urllib.request, uuid
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
box, repo = os.environ["BOX"], os.environ["REPO"]
sys.path[:0] = [repo + "/api/src", repo + "/api"]
from cloud import track_id
import discover
calls, shop, slow = [], [], []
FOUND = {"start": {"tracks": 2, "in_sets": 1, "sets": 9, "examples": [{"artist": "Band", "title": "Song", "stars": 5, "own": True}]},
         "taste": {"loved": [{"artist": "Band", "title": "Song", "stars": 5, "comment": "secret words"}, {"artist": "Me", "title": "Not out yet", "stars": 5, "track": str(track_id("flac:mine"))}, {"artist": "Demo House", "title": "Sketch", "stars": 4}], "disliked": None, "genres": ["New Wave"], "kept": None, "passed": ["Old - Thing (too slow)"]},
         "found": [{"id": "d7", "artist": "Other", "title": "Tune (X Remix)", "label": "L", "beside": 2, "same_set": 3, "around": 4, "shows": 1, "last": "2025-01-02", "known_artist": True, "have_version": "Other - Tune",
                    "seen": [{"set": "A night", "on": "2025-01-02", "next_to": "Band - Song", "url": "https://sets.example/1", "credit": "Tracklist from Somewhere (CC BY-SA)"}]}]}
def row(artist, title, base, version="", **more): return {"artist": artist, "title": title, "names": [artist.lower()], "base": base, "version": version, **more}
CHECK = {"Tune (X Remix)": row("Other", "Tune (X Remix)", "tune", "x", id="d7", shows=1, have_version="Other - Tune"), "Mine": row("Band", "Mine", "mine", have="Band - Mine"),
         "Nope": row("Old", "Nope", "nope", answer="pass"), "Real": row("New", "Real (Original Mix)", "real"), "Madeup": row("Ghost", "Madeup", "madeup"), "Cover": row("New", "Cover", "cover"), "Clash": {**row("One vs Two", "Clash", "clash"), "names": ["one", "two"]}}
SHOP = [("New", "Real (2009 Remaster)", "2009"), ("New", "Real", "1981"), ("New", "Real (Someone Remix)", "1980"), ("Tribute Band", "Real", "1970"), ("Other", "Tune", "2020"), ("Other", "Tune (X Extended Remix)", "2024"), ("New", "Cover (Live)", "1985"), ("New", "Real Life", "1979"), ("New", "Real (feat. Somebody) [2017 Revision]", "1978"), ("One", "Clash", "1990")]
KEPT = [{"artist": "New", "title": "Real", "link": "https://music.example/Real", "origin": "web", "reason": "for warm-up", "answered_at": "2026-12-25T10:00:00Z", "lists": ["Afro"]},
        {"artist": "Band", "title": "Mine", "link": None, "origin": "memory", "reason": None, "answered_at": "2026-12-24T10:00:00Z", "lists": ["Afro", "Remix ideas"]},
        {"artist": "Band", "title": "Mine", "link": None, "origin": "memory", "reason": None, "answered_at": "2026-12-23T10:00:00Z", "lists": []}]
class Fake(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def say(self, body, status=200):
        data = json.dumps(body).encode(); self.send_response(status); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_GET(self):
        url = urllib.parse.urlparse(self.path); q = dict(urllib.parse.parse_qsl(url.query))
        if url.path == "/search":
            assert not self.headers.get("Authorization") and not self.headers.get("apikey") and set(q) == {"term", "entity", "limit"}
            shop.append(q["term"])
            return self.say({"results": [{"kind": "song", "artistName": a, "trackName": t, "releaseDate": y + "-01-01", "trackTimeMillis": 200000, "primaryGenreName": "House", "trackViewUrl": "https://music.example/" + urllib.parse.quote(t) + "?i=1&uo=4", "previewUrl": "https://p.example/1"} for a, t, y in SHOP]})
        assert self.headers["Authorization"] == "Bearer tok" and self.headers["Accept-Profile"] == "mocawave" and q["answer"] == "eq.keep"
        self.say(KEPT)
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"]))); name = self.path.rsplit("/", 1)[1]
        assert self.headers["Authorization"] == "Bearer tok" and self.headers["Content-Profile"] == "mocawave"
        calls.append((name, body))
        if name == "discover_like":
            if slow: slow.pop(); return self.say({"message": "canceling statement due to statement timeout"}, 500)
            return self.say({"message": "canceling statement due to statement timeout"}, 500) if body.get("genres") == ["Everything"] else self.say(FOUND)
        if name == "discover_check":
            return self.say([CHECK["Tune (X Remix)"] if s.get("id") == "d7" else CHECK[s["title"]] for s in body["songs"]])
        if name == "discover_rename":
            return self.say(2 if body["list"].lower() == "afro" else 0)
        self.say([{"lists": a.get("lists", []), "artist": a.get("artist", "Other"), "title": a.get("title", "Tune (X Remix)"), "answer": a["answer"]} for a in body["answers"]])
threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", int(os.environ["BASE_PORT"])), Fake).serve_forever, daemon=True).start()
for _ in range(100):
    try:
        urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{os.environ['MOCA_SET_AGENT_PORT']}/", headers={"X-Mocawave": "1"})); break
    except OSError: time.sleep(0.05)
chat = subprocess.Popen([sys.executable, os.environ["CONNECTOR"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def use(tool, **given):
    chat.stdin.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": tool, "arguments": given}}) + "\n"); chat.stdin.flush()
    got = json.loads(chat.stdout.readline())["result"]
    return got["content"][0]["text"], bool(got.get("isError"))

# Nobody signed in: said in words, nothing sent. The guide needs no one.
text, bad = use("discover_like", genres=["New Wave"]); assert bad and "Sign in" in text and not calls
text, bad = use("search_guide"); assert not bad and "propose_tracks" in text and "name: mocawave" not in text
json.dump({"email": "dj@example.com", "user": "me", "token": "tok", "refresh": "r", "until": time.time() + 3600}, open(box + "/cloud/session.json", "w"))
path = "/Users/x/Music/Canção.flac"; id = "t" + hashlib.sha256(path.encode()).hexdigest()[:7]
json.dump({path: [1, 2, "flac:abc", "k"], "/Users/x/Music/Demo House/a.wav": [1, 2, "flac:mine", "k"]}, open(box + "/cloud/ids.json", "w"))

# The id of the chat becomes the track of the cloud, with the app closed.
text, bad = use("discover_like", tracks=[id, "t0000000"], artists=["Band"], genres=["New Wave"], look="after", new_artists=True, since=2020, limit=500)
assert not bad, text
assert calls[-1] == ("discover_like", {"ids": [str(track_id("flac:abc"))], "songs": [], "artists": ["Band"], "genres": ["New Wave"], "look": "after", "new_artists": True, "since": 2020, "many": 60}), calls[-1]
for part in ("d7 | Other - Tune (X Remix) [L]", "beside 2, together 3", "played in 1 show,", "next to Band - Song", "https://sets.example/1", "CC BY-SA", "secret words", "too slow", "t0000000", "The sets say little"): assert part in text, (part, text)
assert "Not out yet" not in text and "Sketch" not in text   # private music stays out of the chat
n = len(calls)
for given in ({}, {"tracks": ["t0000000"]}, {"songs": [{"artist": "Band"}]}, {"genres": ["a"], "look": "up"}, {"genres": ["a"], "since": 20}, {"songs": "x"}): assert use("discover_like", **given)[1], given
assert len(calls) == n
text, bad = use("discover_like", genres=["Everything"]); assert bad and "too wide" in text

# Suggestions: theirs, turned down, real, another version and made up.
sent = [{"id": "d7"}] + [{"artist": "a", "title": t} for t in ("Mine", "Nope", "Real", "Madeup", "Cover")]
text, bad = use("propose_tracks", tracks=sent); lines = text.splitlines()
assert not bad and "EXISTS: Other - Tune (X Extended Remix), 2024" in lines[0] and "another version: Other - Tune" in lines[0], text
assert "ALREADY THEIRS" in lines[1] and "PASSED" in lines[2] and "EXISTS: New - Real, 1981, 3:20 | https://music.example/Real?i=1 | preview" in lines[3], text
assert "NOT FOUND" in lines[4] and "ONLY ANOTHER VERSION FOUND" in lines[5], text
assert sorted(shop) == ["Ghost Madeup", "New Cover", "New Real", "Other Tune (X Remix)"], shop
use("propose_tracks", tracks=sent); assert len(shop) == 4   # remembered
assert use("propose_tracks", tracks=[])[1] and use("propose_tracks", tracks=[{"artist": "a", "title": "b"}] * 21)[1] and use("propose_tracks", tracks=[{"id": "7; drop"}])[1]

assert "ONLY ANOTHER VERSION" in use("propose_tracks", tracks=[{"artist": "One vs Two", "title": "Clash"}])[0]   # a mashup is not one of its songs
shop.pop()

# Only what the person said is kept. The link comes from the shop, and never one that is not https.
text, bad = use("answer_suggestion", tracks=[{"artist": "New", "title": "Real", "answer": "keep", "reason": "for warm-up", "origin": "web", "link": "javascript:x"}, {"id": "d7", "answer": "pass"}])
assert not bad and text == "New - Real: saved in the wishlist\nOther - Tune (X Remix): passed on", text
assert calls[-1] == ("discover_answer", {"answers": [{"artist": "New", "title": "Real", "answer": "keep", "reason": "for warm-up", "origin": "web"}, {"id": "d7", "answer": "pass", "link": "https://music.example/Tune%20%28X%20Extended%20Remix%29?i=1"}]}), calls[-1]
n = len(calls); assert use("answer_suggestion", tracks=[{"id": "d7", "answer": "love"}])[1] and calls[-1][0] == "discover_check"
text, bad = use("list_kept")
assert not bad and text == "1 in Wishlist, newest first. Nothing was bought or downloaded.\nNew - Real | 2026-12-25 | lists: Afro | for warm-up | https://music.example/Real\nTheir lists: Wishlist (1), Afro (2), Remix ideas (1).", text

# Other lists: a track they already have stays in them, marked. A list can start a search, change its name or be undone.
text, bad = use("list_kept", list=" remix  IDEAS"); assert not bad and "Band - Mine | 2026-12-24 | already in the library | lists: Afro, Remix ideas" in text and "New - Real" not in text, text
text, bad = use("list_kept", list="Techno"); assert bad and "Wishlist, Afro, Remix ideas" in text, text
text, bad = use("answer_suggestion", tracks=[{"id": "d7", "answer": "keep", "lists": ["Afro", "2026"], "out_of": ["Remix ideas"]}])
assert not bad and text == "Other - Tune (X Remix): saved in the wishlist and in Afro, 2026", text
assert calls[-1][1]["answers"][0]["lists"] == ["Afro", "2026"] and calls[-1][1]["answers"][0]["out_of"] == ["Remix ideas"], calls[-1]
assert use("answer_suggestion", tracks=[{"id": "d7", "answer": "keep", "lists": [1]}])[1]
assert not use("discover_like", list="afro")[1] and calls[-1][1]["songs"] == [{"artist": "New", "title": "Real"}, {"artist": "Band", "title": "Mine"}], calls[-1]
assert use("edit_wishlist", list="Afro", new_name="Afro house") == ("Afro is now Afro house, with 2 tracks.", False) and calls[-1] == ("discover_rename", {"list": "Afro", "new_name": "Afro house"})
assert use("edit_wishlist", list="Afro", delete=True)[0].endswith("stay in the Wishlist.") and calls[-1][1]["new_name"] is None
n = len(calls); assert all(use("edit_wishlist", **g)[1] for g in ({"list": "Wishlist", "delete": True}, {"list": "Afro"}, {"list": "Afro", "new_name": "x", "delete": True}, {"list": "Afro", "new_name": "wishlist"})) and len(calls) == n
assert use("edit_wishlist", list="Techno", delete=True)[1]

# The Discover screen of the app: the same answers as rows. A file the cloud does not have yet goes by its name.
def screen(name, **given):
    call = urllib.request.Request(f"http://127.0.0.1:{os.environ['MOCA_SET_AGENT_PORT']}/discover/{name}", json.dumps(given).encode(), {"X-Mocawave": "1", "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(call) as got: return json.loads(got.read())
    except urllib.error.HTTPError as error: return json.loads(error.read())
got = screen("find", tracks=[{"path": path, "artist": "Band", "title": "Song"}, {"path": "/new.wav", "artist": "Else", "title": "Fresh"}, {"path": "/noname.wav", "artist": "", "title": "x"}], look="after", new_artists=True)
assert got.get("known") == 1 and got["found"][0]["id"] == "d7", got
assert calls[-1] == ("discover_like", {"ids": [str(track_id("flac:abc"))], "songs": [{"artist": "Else", "title": "Fresh"}], "look": "after", "new_artists": True, "many": 40}), calls[-1]
n = len(calls); assert screen("find", tracks=[{"path": "/noname.wav"}]) == {"known": 0, "found": []} and len(calls) == n
# A set or playlist sends its genres too. What fits both comes first; when that second search fails, the first is enough.
n = len(calls); assert [f["id"] for f in screen("find", tracks=[{"path": path}], genres=["Indie Dance"])["found"]] == ["d7"]
assert calls[n][1].get("genres") is None and calls[n + 1] == ("discover_like", {"genres": ["Indie Dance"], "look": "vibe", "new_artists": False, "many": 40}), calls[n:]
assert screen("find", tracks=[{"path": path}], genres=["Everything"])["found"][0]["id"] == "d7"
assert [r["id"] for r in discover.blend([{"id": "a"}, {"id": "b"}, {"id": "c"}], [{"id": "z"}, {"id": "c"}])] == ["c", "a", "b", "z"]
got = screen("shop", tracks=[{"id": "d7"}] + [{"artist": "a", "title": t} for t in ("Madeup", "Cover", "Mine")])["tracks"]
assert [t["state"] for t in got] == ["same", "none", "other", "none"] and got[0]["preview"] and [t.get("genre") for t in got] == ["House", None, "House", None] and got[0]["link"].startswith("https://"), got
assert screen("kept") == {"kept": [{"artist": "New", "title": "Real", "link": "https://music.example/Real", "lists": ["Afro"], "have": False}, {"artist": "Band", "title": "Mine", "link": None, "lists": ["Afro", "Remix ideas"], "have": True}]}
assert screen("list", list="Afro", new_name="House") == {"tracks": 2}
CHECK["Real"]["have"] = "New - Real"; assert [t["have"] for t in screen("kept")["kept"]] == [True, True] and use("list_kept")[0].startswith("Wishlist is empty.")   # it reached the library
assert screen("answer", tracks=[{"id": "d7", "answer": "not_now"}]) == {"saved": [True]} and calls[-1][1]["answers"][0]["answer"] == "not_now"
assert screen("answer", tracks=[{"id": "d7", "answer": "love"}])["error"] == "bad_request"

# The first search after a quiet while can pass the time limit: it is tried once more.
slow.append(1); assert screen("find", tracks=[{"path": path}])["known"] == 1 and not slow

# An answer from before the genre was kept is asked again. While the shop cannot be asked, the old one serves.
class Old: folder = pathlib.Path(tempfile.mkdtemp())
row = {"names": ["other"], "base": "tune", "version": "x remix", "names_shown": "Other", "title_shown": "Tune (X Remix)"}
key = json.dumps([row["names"], row["base"], row["version"]], ensure_ascii=False)
(Old.folder / "apple.json").write_text(json.dumps({key: {"at": time.time(), "is": {"title": "Old", "same": True}}})); before = list(discover.asked), len(shop)
wait, discover.PATIENCE = discover.PATIENCE, 0; discover.asked[:] = [time.monotonic()] * discover.A_MINUTE
assert discover.shop([row], Old)[0]["title"] == "Old"
discover.PATIENCE = wait; discover.asked[:] = []
assert discover.shop([row], Old)[0]["genre"] == "House" and discover.shop([row], Old)[0]["genre"] == "House" and len(shop) == before[1] + 1
discover.asked[:] = before[0]; shop.pop()

# The shop's limit: past it, the answer says what is left instead of waiting forever.
discover.asked[:] = [time.monotonic()] * discover.A_MINUTE
assert discover.apple({"names_shown": "a", "title_shown": "b"}, time.monotonic() + 1) == "later" and len(shop) == 4
chat.stdin.close(); chat.wait(5)
print("discover: with the app closed, by id and by group, suggestions checked, only the person's words kept")
PY
! grep -q "secret words" $box/log
