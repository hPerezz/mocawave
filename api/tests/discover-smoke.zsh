#!/bin/zsh
# Discover end to end with the app closed: a chat, the connector, Moca, a pretend project and a pretend shop. What is sent
# to the shop is only the artist and the title of a suggestion.
set -euo pipefail
repo=${0:A:h:h:h}; box=$(mktemp -d); trap 'kill $moca 2>/dev/null || true; rm -rf $box' EXIT
port=$((48000 + RANDOM % 900)); base=$((port + 1000))
export MOCA_SET_AGENT_PORT=$port MOCA_ENV_FILE=$box/.env MOCA_APP=wave.mocawave.nothing.here MOCA_STARTER= MOCA_CLOUD=$box/cloud HOME=$box PYTHONDONTWRITEBYTECODE=1
export MOCA_ALIKE_URL=http://127.0.0.1:$base MOCA_ALIKE_GENRES_URL=http://127.0.0.1:$base MOCA_APPLE_URL=http://127.0.0.1:$base/search BASE_PORT=$base BOX=$box CONNECTOR=$repo/api/src/connector.py REPO=$repo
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
fixture_song = row
CHECK = {"Tune (X Remix)": row("Other", "Tune (X Remix)", "tune", "x", id="d7", shows=1, have_version="Other - Tune"), "Mine": row("Band", "Mine", "mine", have="Band - Mine"),
         "Nope": row("Old", "Nope", "nope", answer="pass"), "Real": row("New", "Real (Original Mix)", "real"), "Madeup": row("Ghost", "Madeup", "madeup"), "Cover": row("New", "Cover", "cover"), "Clash": {**row("One vs Two", "Clash", "clash"), "names": ["one", "two"]}}
NEAR = {"Near Hit": row("Near", "Near Hit", "near hit"), "Near Second": row("Near", "Near Second", "near second", id="d9", shows=4), "Near Mine": row("Near", "Near Mine", "near mine", have="Near - Near Mine")}
PEOPLE = {"": ({}, {"": 100, "Progressive House": 90, "Techno": 10, "Tech House": 20}), "x": (None, {}), "band": ({}, {"": 20, "Progressive House": 18, "Tech House": 16}), "near": ({"new wave": 3, "house": 1}, {"": 9, "Progressive House": 9})}; learnt = []
style = {"w": "new wave", "n": "new wave", "l": "metal"}; labs = []
SHOP = [("Wave", "Wave Hit", "1983"), ("Near", "Near Hit (Live)", "1990"), ("Near", "Near Hit (2010 Remaster)", "1984"), ("Near", "Near Second", "1985"), ("Near", "Near Mine", "1986"), ("Loud", "Loud Hit", "1987"), ("New", "Real (2009 Remaster)", "2009"), ("New", "Real", "1981"), ("New", "Real (Someone Remix)", "1980"), ("Tribute Band", "Real", "1970"), ("Other", "Tune", "2020"), ("Other", "Tune (X Extended Remix)", "2024"), ("New", "Cover (Live)", "1985"), ("New", "Real Life", "1979"), ("New", "Real (feat. Somebody) [2017 Revision]", "1978"), ("One", "Clash", "1990")]
KEPT = [{"artist": "New", "title": "Real", "link": "https://music.example/Real", "origin": "web", "reason": "for warm-up", "answered_at": "2026-12-25T10:00:00Z", "lists": ["Afro"]},
        {"artist": "Band", "title": "Mine", "link": None, "origin": "memory", "reason": None, "answered_at": "2026-12-24T10:00:00Z", "lists": ["Afro", "Remix ideas"]},
        {"artist": "Band", "title": "Mine", "link": None, "origin": "memory", "reason": None, "answered_at": "2026-12-23T10:00:00Z", "lists": []}]
class Fake(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def say(self, body, status=200):
        data = json.dumps(body).encode(); self.send_response(status); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_GET(self):
        url = urllib.parse.urlparse(self.path); q = dict(urllib.parse.parse_qsl(url.query))
        if url.path in ("/similar-artists/json", "/1/metadata/artist/"):
            assert not self.headers.get("Authorization"); labs.append(self.path)
            if not style: return self.say({}, 500)
            return self.say([{"artist_mbid": i, "name": n, "score": s} for i, n, s in (("n", "Near", 10), ("l", "Loud", 9))] if "similar" in url.path else
                            [{"artist_mbid": i, "tag": {"artist": [{"tag": style[i], "count": 3, "genre_mbid": "g"}]}} for i in q["artist_mbids"].split(",")])
        if url.path == "/rest/v1/discover_tracks":
            assert q["base"] == "eq.tune" and self.headers["Accept-Profile"] == "mocawave"
            return self.say([{**CHECK["Tune (X Remix)"], "discover_evidence": [{"discover_sets":{"name":"One show", "url":"https://set.example/x", "credit":"CC BY-SA"}}]},
                             fixture_song("Other", "Tune (2021 Rework)", "tune"), fixture_song("Other", "Tune", "tune"), fixture_song("Unrelated", "Tune (Z Remix)", "tune", "z", shows=1)])
        if url.path == "/search":
            assert not self.headers.get("Authorization") and not self.headers.get("apikey") and set(q) - {"attribute"} == {"term", "entity", "limit"}
            shop.append(q["term"])
            return self.say({"results": [{"kind": "song", "artistName": a, "trackName": t, "releaseDate": y + "-01-01", "trackTimeMillis": 200000, "primaryGenreName": "House", "trackViewUrl": "https://music.example/" + urllib.parse.quote(t) + "?i=1&uo=4", "previewUrl": "https://p.example/1", "trackId": n} for n, (a, t, y) in enumerate(SHOP)]})
        assert self.headers["Authorization"] == "Bearer tok" and self.headers["Accept-Profile"] == "mocawave" and q["answer"] == "eq.keep"
        self.say(KEPT)
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"]))); name = self.path.rsplit("/", 1)[1]
        if self.path == "/acr-lookup/json":
            assert not self.headers.get("Authorization"); labs.append(body)
            return self.say([{"artist_credit_arg": s["artist_credit_name"], "artist_mbids": ["w"]} for s in body if s["artist_credit_name"] == "Wave"])
        assert self.headers["Authorization"] == "Bearer tok" and self.headers["Content-Profile"] == "mocawave"
        if name not in ("discover_people", "discover_learn"): calls.append((name, body))
        if name == "discover_like":
            if slow: slow.pop(); return self.say({"message": "canceling statement due to statement timeout"}, 500)
            return self.say({"message": "canceling statement due to statement timeout"}, 500) if body.get("genres") == ["Everything"] else self.say(FOUND)
        if name == "discover_check":
            return self.say([CHECK["Tune (X Remix)"] if s.get("id") == "d7" else {**CHECK, **NEAR}[s["title"]] for s in body["songs"]])
        if name == "discover_people":
            if PEOPLE.get("broken"): return self.say({"message": "no such function"}, 404)
            return self.say([{"who": w, "tags": PEOPLE[w][0], "sets": PEOPLE[w][1]} if w in PEOPLE else {"who": w, "tags": None, "sets": {}} for w in {"", *body["names"]}])
        if name == "discover_learn": learnt.append(body["people"]); return self.say(len(body["people"]))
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

# A remix without the name of who made it is not the original. Without the genres in the database, the rest goes on.
CHECK["Real (Remix)"] = row("New", "Real (Remix)", "real"); text = use("propose_tracks", tracks=[{"artist": "New", "title": "Real (Remix)"}])[0]
assert "EXISTS: New - Real (Someone Remix)" in text, text
CHECK["Cover (Remix)"] = row("New", "Cover (Remix)", "cover"); text = use("propose_tracks", tracks=[{"artist": "New", "title": "Cover (Remix)"}])[0]
assert "ONLY ANOTHER VERSION FOUND, the one you named is not confirmed" in text and " | EXISTS" not in text, text
del shop[-2:]
assert "ONLY ANOTHER VERSION" in use("propose_tracks", tracks=[{"artist": "One vs Two", "title": "Clash"}])[0]   # a mashup is not one of its songs
# Who has the original does not have a remix of it.
CHECK["Mine (Remix)"] = row("Band", "Mine (Remix)", "mine", have="Band - Mine"); text = use("propose_tracks", tracks=[{"artist": "Band", "title": "Mine (Remix)"}])[0]
assert "ALREADY THEIRS" not in text and "they have another version: Band - Mine" in text, text
shop.pop()
# An artist is a whole name of the credit, and a dub is not the remix.
def found(names, base, version, artist, title, shown=""):
    got = discover.best({"names": names, "base": base, "version": version, "names_shown": names[0], "title_shown": shown}, [{"kind": "song", "artistName": artist, "trackName": title}])
    return got and got["same"]
assert found(["juno"], "heat", "", "King Casitone, Donkey Korg & Juno Mars", "Heat") is None and found(["juno"], "heat", "", "JUNO (DE) & Someone", "Heat")
assert found(["rapture"], "gone", "", "The Rapture", "Gone") and found(["kerri chandler"], "rain", "", "Frankie Feliciano & Kerri Chandler Presents The Mood EP", "Rain")
assert found(["ame"], "blind", "frankie knuckles", "Âme", "Blind (Frankie Knuckles Dub)", "Blind (Frankie Knuckles Remix)") is False
assert found(["ame"], "blind", "frankie knuckles", "Âme", "Blind (Frankie Knuckles Extended Remix)") and found(["ame"], "blind", "frankie knuckles dub", "Âme", "Blind (Frankie Knuckles Dub)")
assert not discover.holds({"names": ["juno"], "base": "heat", "version": "", "names_shown": "JUNO"}, {"artist": "Juno Mars", "title": "Heat", "same": True}), "a wrong answer kept from before is asked again"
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
assert calls[-1] == ("discover_like", {"ids": [str(track_id("flac:abc"))], "songs": [{"artist": "Else", "title": "Fresh"}], "look": "after", "new_artists": True, "many": 60}), calls[-1]
n = len(calls); assert screen("find", tracks=[{"path": "/noname.wav"}]) == {"known": 0, "found": []} and len(calls) == n
# A set or playlist sends its genres too. What fits both comes first; when that second search fails, the first is enough.
n = len(calls); assert [f["id"] for f in screen("find", tracks=[{"path": path}], genres=["Indie Dance"])["found"]] == ["d7"]
assert calls[n][1].get("genres") is None and calls[n + 1] == ("discover_like", {"genres": ["Indie Dance"], "look": "vibe", "new_artists": False, "many": 60}), calls[n:]
assert screen("find", tracks=[{"path": path}], genres=["Everything"])["found"][0]["id"] == "d7"
assert [r["id"] for r in discover.blend([{"id": "a"}, {"id": "b"}, {"id": "c"}], [{"id": "z"}, {"id": "c"}])] == ["c", "a", "b", "z"]
# From the library, what they kept last counts too. What is on screen is left out. One file has no next page.
n = len(calls); got = screen("find", tracks=[{"path": path}], wishlist=True); assert [f["id"] for f in got["found"]] == ["d7"] and got["next"] is None
assert sorted((len(c[1].get("ids") or []), len(c[1].get("songs") or [])) for c in calls[n:]) == [(0, len(KEPT)), (1, 0)], calls[n:]
assert screen("find", tracks=[{"path": path}], skip=["d7"])["found"] == []
# A playlist brings artists of its style, by their published songs. Its own titles go nowhere, and what does not fit its style stays out.
mine = [{"path": "", "artist": "Wave", "title": "Unreleased"}]; n = len(shop); got = screen("find", tracks=mine, alike=True)["found"]
assert [(f["id"][0], f["title"], f["like"]) for f in got] == [("d", "Near Second", "Wave"), ("s", "Near Hit", "Wave")], got
assert [{"artist_credit_name": "Wave", "recording_name": "Wave Hit"}] in labs and "Unreleased" not in json.dumps([labs, shop]) and "Loud" not in shop[n:], (labs, shop[n:])
n, m = len(labs), len(shop); assert screen("shop", tracks=[{"artist": "Near", "title": "Near Second"}])["tracks"][0]["state"] == "same" and len(shop) == m, "its cover is known already"
assert screen("find", tracks=mine, alike=True)["found"] == got and len(labs) == n, "asked once a month"
# The genres of who made a track, not the shop's: people's words first, and the sets where they are played. Asked once for everyone.
assert screen("shop", tracks=[{"artist": "Near", "title": "Near Second"}])["tracks"][0]["genres"][0] == "New Wave"
import genres
assert genres.of({}, PEOPLE["band"][1], PEOPLE[""][1]).keys() == {"Progressive House", "Tech House"} and max(g := genres.of({}, PEOPLE["band"][1], PEOPLE[""][1]), key=g.get) == "Tech House", "what is common everywhere says little"
assert "Progressive House" not in genres.of({"synth-pop": 5, "new wave": 4}, PEOPLE["band"][1], PEOPLE[""][1]), "a band DJs like is not club music"
assert [genres.called(w) for w in ("deep house", "Progressive Trance", "drum and bass", "hip hop", "alternative rock", "k-pop idol", "UK Garage")] == ["Deep House", "Trance", "Drum & Bass", "Hip-Hop", "Rock", None, "Breaks"]
assert discover.makers("Pink Floyd", "Comfortably Numb (Mita Gami Maccabi Edit)", {"maccabi"}) == {"mita gami"} and discover.makers("", "Shouse- Sunrise (Adam Ten Remix)") == {"adam ten"}
assert discover.makers("Juno (DE)", "Kiddo (Extended Mix)") == {"juno"} and "eric prydz" in discover.makers("Depeche Mode", "Personal Jesus (Eric Prydz 2013 Edit)") and "adam ten" in discover.makers("Rafael & Adam Ten", "Beat (Extended Mix) 124")
who, want, club = discover.sound([{"artist": "Laurie", "title": "O", "genres": "Electronica", "stars": "1"}, {"artist": "Aa", "title": "x", "genres": "Tech House, House", "stars": "5"}, {"artist": "B", "title": "y (Cc Remix)", "genres": "House"}])
assert who == ["aa", "cc"] and club == 1 and want["Electronica"] == 0, (who, want, club)
rows = [{"id": n, "artist": a, "title": n, "shows": s} for n, a, s in (("hit", "Everyone", 60), ("one", "Mine", 1), ("two", "Mine", 1), ("three", "Mine", 1), ("off", "Near", 1), ("on", "Band", 1))]
class Real:
    folder = pathlib.Path(tempfile.mkdtemp())
    def ask(self, path, body=None, **_): return [{"who": w, "tags": PEOPLE[w][0], "sets": PEOPLE[w][1]} if w in PEOPLE else {"who": w, "tags": None, "sets": {}} for w in {"", *body()["names"]}]
order = [r["id"] for r in discover.by_style([dict(r) for r in rows], {"mine"}, {"Tech House": 2, "House": 1}, Real())]
assert order[:2] == ["one", "two"] and order[-1] == "three" and order.index("on") < order.index("off") and order.index("on") < order.index("hit"), order
# A club folder follows its own artists and remixers in the sets, and asks nobody for artists like them.
n, m = len(calls), len(labs); got = screen("find", tracks=[{"path": path, "artist": "Pink Floyd", "title": "Numb (Band Edit)", "genres": "Tech House, House", "stars": "5"}], alike=True)["found"]
assert [f["id"] for f in got] == ["d7"] and len(labs) == m and [c[1]["artists"] for c in calls[n:] if c[1].get("artists")] == [["band"]], calls[n:]
for _ in range(100):
    if any("new" in people for people in learnt): break
    time.sleep(0.05)
assert any("new" in people for people in learnt) and all(set(people) <= {"new", "other", "near", "wave"} for people in learnt), learnt
PEOPLE["broken"] = 1; assert screen("shop", tracks=[{"artist": "Near", "title": "Near Second"}])["tracks"][0]["genre"] == "House"; del PEOPLE["broken"]
# In club music the sets lead. Without the source, they are all there is.
os.remove(box + "/cloud/alike.json"); style.update(w="techno", n="techno"); assert [f["id"][0] for f in screen("find", tracks=mine, alike=True)["found"]] == ["d", "d", "s"]
os.remove(box + "/cloud/alike.json"); style.clear(); assert [f["id"] for f in screen("find", tracks=mine, alike=True)["found"]] == ["d7"]
# A big library goes on: each page starts from its next part, and passes over the parts that bring nothing new.
parts = []; real, discover.search = discover.search, lambda cloud, body: parts.append(body["ids"]) or {"found": [{"id": f"p{len(parts)}"}] if len(parts) != 2 else []}
every = [f"{i:03}" for i in range(100)]; got = discover.further(every, 1, {"p1"}, {"many": 60}, None); discover.search = real
assert [len(p) for p in parts] == [40, 40, 20] and parts[1][0] == "040" and [f["id"] for f in got["found"]] == ["p3"] and got["next"] is None, (parts, got)
got = screen("shop", tracks=[{"id": "d7"}] + [{"artist": "a", "title": t} for t in ("Madeup", "Cover", "Mine")])["tracks"]
assert [t["state"] for t in got] == ["same", "none", "other", "none"] and got[0]["preview"] and [t.get("genre") for t in got] == ["House", None, "House", "Tech House"] and got[0]["link"].startswith("https://"), got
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
n = len(shop); assert discover.apple({"names_shown": "a", "title_shown": "b"}, time.monotonic() + 1) == "later" and len(shop) == n
CHECK["Tune"] = fixture_song("Other", "Tune", "tune", have="Other - Tune")
CHECK["Tune (X Extended Remix)"] = fixture_song("Other", "Tune (X Extended Remix)", "tune", "x")
n = len(calls)
assert use("discover_versions", artist="Demo House", title="Tune")[1] and n == len(calls)
text, bad = use("discover_versions", artist="Other", title="Tune")
if bad: print((pathlib.Path(box) / "log").read_text()[-1700:])
assert not bad and "One show" in text and "CC BY-SA" in text and "https://set.example/x" in text, text
assert "unconfirmed" in text and "Z Remix" not in text and "soundcloud.com/search/sounds" in text, text
chat.stdin.close(); chat.wait(5)
print("discover: with the app closed, by id and by group, suggestions checked, only the person's words kept")
PY
! grep -q "secret words" $box/log
