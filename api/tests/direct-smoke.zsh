#!/bin/zsh
# Astra looking for music: a made-up Codex searches, uses the tools of Discover and answers. Only what can be proven reaches
# the screen, and a title nobody published never leaves this Mac.
set -euo pipefail
repo=${0:A:h:h:h}; box=$(mktemp -d); moca=; trap 'kill $moca 2>/dev/null || true; rm -rf $box' EXIT
port=$((46000 + RANDOM % 900)); base=$((port + 1000))
export MOCA_SET_AGENT_PORT=$port MOCA_ENV_FILE=$box/.env MOCA_STARTER= MOCA_CLOUD=$box/cloud HOME=$box PYTHONDONTWRITEBYTECODE=1 MOCA_CODEX=$box/codex
export MOCA_ALIKE_URL=http://127.0.0.1:$base MOCA_ALIKE_GENRES_URL=http://127.0.0.1:$base MOCA_APPLE_URL=http://127.0.0.1:$base/search BASE_PORT=$base BOX=$box
print "MOCAWAVE_CLOUD_URL=http://127.0.0.1:$base\nMOCAWAVE_CLOUD_KEY=public-key\nMOCA_PRIVATE=demo house\nMOCA_LISTENER=chatgpt" > $box/.env
mkdir -p $box/cloud; print ready > $box/mode
cat > $box/codex <<'PY'
#!/usr/bin/env python3
import json, sys, time
from pathlib import Path
here = Path(__file__).parent
assert "features.shell_tool=false" in sys.argv and 'web_search="live"' in sys.argv
def say(**words): print(json.dumps(words), flush=True)
def heard(): return json.loads(sys.stdin.readline())
def use(name, **given):
    say(method="item/started", params={"item": {"type": "dynamicToolCall", "tool": name}}); say(id=70, method="item/tool/call", params={"tool": name, "arguments": given})
    back = heard(); assert back["id"] == 70; told = back["result"]
    with (here / "told").open("a") as book: book.write(json.dumps([name, told["success"], told["contentItems"][0]["text"]]) + "\n")
def pick(artist, title, id="", page=""): return {"id": id, "artist": artist, "title": title, "why": "Same label", "page": page, "origin": "web"}
while line := sys.stdin.readline():
    asked = json.loads(line); method, given = asked["method"], asked.get("params"); mode = (here / "mode").read_text().strip()
    if method == "initialize": assert given["capabilities"] == {"experimentalApi": True}; say(id=asked["id"], result={})
    elif method == "account/read": say(id=asked["id"], result={"account": {"type": "chatgpt"}})
    elif method == "model/list": say(id=asked["id"], result={"data": [{"id": "gpt-6.3-astra", "inputModalities": ["text", "audio"]}], "nextCursor": None})
    elif method == "account/rateLimits/read": say(id=asked["id"], result={"rateLimits": {"primary": {"usedPercent": 100 if mode == "empty" else 3, "resetsAt": 1900000000}}})
    elif method == "thread/start":
        assert [t["name"] for t in given["dynamicTools"]] == ["discover_like", "artists_like", "propose_tracks"] and given["sandbox"] == "read-only" and given["ephemeral"]
        for word in ("Bandcamp", "1001Tracklists", "Brazilian Portuguese"): assert word in given["baseInstructions"], word
        say(id=asked["id"], result={"thread": {"id": "one"}})
    elif method == "turn/start":
        (here / "asked").write_text(given["input"][0]["text"])
        say(id=asked["id"], result={"turn": {"id": "t1"}}); say(method="turn/started", params={"turn": {"id": "t1"}})
        if mode == "waits": time.sleep(60)
        if mode == "slow":
            told = heard(); assert told["method"] == "turn/steer" and told["params"]["expectedTurnId"] == "t1" and "almost up" in told["params"]["input"][0]["text"]; say(id=told["id"], result={})
        say(id=71, method="item/fileChange/requestApproval", params={}); assert "error" in heard()     # never offered, never given
        use("discover_like", artists=["Label Mate"]); use("discover_like"); use("artists_like", songs=[]); use("rm", path="/")
        use("propose_tracks", tracks=[{"artist": "New", "title": "Real"}, {"artist": "Band", "title": "Mine"}])
        if mode == "greedy":
            for _ in range(12): use("discover_like", genres=["House"])
        found = [{"title": "All Stars", "url": "https://label.example/all-stars", "snippet": "1. Ghost - White Label 2. Other"}, {"title": "x", "url": "https://label.example/other", "snippet": "nothing"}]
        say(method="item/completed", params={"item": {"type": "webSearch", "action": {"type": "search", "query": "site:label.example dub house"}, "results": found}})
        page = "https://label.example/all-stars"
        picks = [pick("Other", "Tune (X Remix)", id="d7"), pick("New", "Real", page=page), pick("Band", "Mine"), pick("Old", "Nope"), pick("Ghost", "White Label", page=page), pick("Ghost", "Madeup", page=page),
                 pick("Ghost", "Unlinked", page="https://invented.example/x"), pick("New", "Cover"), pick("Wrong", "Real", id="d7"), pick("", "x")]
        say(method="item/completed", params={"item": {"type": "agentMessage", "text": json.dumps({"idea": "They  share a groove", "picks": picks})}})
        say(method="turn/completed", params={"turn": {"status": "completed"}})
PY
chmod +x $box/codex
python3 $repo/api/src/server.py > $box/log 2>&1 & moca=$!
python3 - $repo <<'PY'
import http.client, json, os, pathlib, sys, threading, time, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
box, port = pathlib.Path(os.environ["BOX"]), os.environ["MOCA_SET_AGENT_PORT"]
def row(artist, title, base, version="", **more): return {"artist": artist, "title": title, "names": [artist.lower()], "base": base, "version": version, **more}
CHECK = {"Tune (X Remix)": row("Other", "Tune (X Remix)", "tune", "x", id="d7", shows=1), "Mine": row("Band", "Mine", "mine", have="Band - Mine"), "Nope": row("Old", "Nope", "nope", answer="pass"),
         "Real": row("New", "Real", "real"), "Madeup": row("Ghost", "Madeup", "madeup"), "Unlinked": row("Ghost", "Unlinked", "unlinked"), "White Label": row("Ghost", "White Label", "white label"),
         "Cover": row("New", "Cover", "cover"), "Song": row("Band", "Song", "song", id="d1", have="Band - Song"), "Not out yet": row("Me", "Not out yet", "not out yet", have="Me - Not out yet")}
FOUND = {"start": {"tracks": 1, "in_sets": 1, "sets": 9}, "taste": {}, "found": [{"id": "d7", "artist": "Other", "title": "Tune (X Remix)", "beside": 2, "same_set": 3, "around": 4, "shows": 1, "seen": [{"set": "A night", "url": "https://sets.example/1"}]}]}
class Fake(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def say(self, body, status=200):
        data = json.dumps(body).encode(); self.send_response(status); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def do_GET(self):
        path = urllib.parse.urlparse(self.path).path
        if path == "/search":
            return self.say({"results": [{"kind": "song", "artistName": "New", "trackName": t, "releaseDate": "1981-01-01", "trackTimeMillis": 200000, "trackViewUrl": "https://music.example/1", "trackId": 1} for t in ("Real", "Cover (Live)")]})
        if "discover_answers" in path: return self.say([{"artist": "Old", "title": "Nope", "answer": "pass", "reason": "too slow"}, {"artist": "Kept", "title": "One", "answer": "keep", "reason": None}])
        self.say({}, 500)
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"]))); name = self.path.rsplit("/", 1)[1]
        if name == "discover_like": return self.say(FOUND)
        if name == "discover_check": return self.say([CHECK["Tune (X Remix)"] if s.get("id") == "d7" else {**CHECK[s["title"]], "artist": s["artist"], "names": [s["artist"].lower()]} for s in body["songs"]])
        if name == "discover_people": return self.say([{"who": w, "tags": None, "sets": {}} for w in {"", *body["names"]}])
        self.say([], 200 if name == "discover_learn" else 404)
threading.Thread(target=ThreadingHTTPServer(("127.0.0.1", int(os.environ["BASE_PORT"])), Fake).serve_forever, daemon=True).start()
json.dump({"email": "dj@example.com", "user": "me", "token": "tok", "refresh": "r", "until": time.time() + 3600}, open(box / "cloud/session.json", "w"))
def call(path, body=None):
    return urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{port}{path}", None if body is None else json.dumps(body).encode(), {"X-Mocawave": "1"}), timeout=30)
for _ in range(100):
    try: state = json.load(call("/")); break
    except OSError: time.sleep(0.05)
assert state["director"] is True, state
mine = [{"path": "/Users/x/Song.wav", "artist": "Band", "title": "Song", "stars": "5", "comment": "closing", "sound": "Dub Chords"}, {"path": "/y.wav", "artist": "Me", "title": "Not out yet", "sound": "My sketch"},
        {"path": "/Demo House/z.wav", "artist": "Friend", "title": "Secret"}, {"path": "/noname.wav", "artist": "", "title": "x"}]
def direct(mode="ready", tracks=mine, **more):
    (box / "mode").write_text(mode); (box / "told").unlink(missing_ok=True)
    return [json.loads(line) for line in call("/discover/direct", {"tracks": tracks, "name": "My folder", "language": "pt-BR", **more}).read().splitlines()]
def tools(): return [json.loads(line) for line in (box / "told").read_text().splitlines()]
events = direct(); last = events[-1]; assert last["type"] == "done" and last["idea"] == "They share a groove", (events, (box / "log").read_text())
# What holds: played in the sets, in the shop, or written on a page that the search returned. Theirs, refused, invented and unproven ones do not.
page = "https://label.example/all-stars"
assert [(f["id"][0], f["artist"], f["title"], f["from"], f.get("page")) for f in last["found"]] == [("d", "Other", "Tune (X Remix)", "sets", None), ("a", "New", "Real", "web", page), ("a", "Ghost", "White Label", "web", page)], last
assert last["found"][0]["beside"] == 2 and last["found"][0]["seen"][0]["set"] == "A night" and last["found"][0]["why"] == "Same label"
steps = [(e["step"], e["words"]) for e in events if e["type"] == "step"]
assert steps[0] == ("read", "") and ("sets", "") in steps and ("alike", "") in steps and ("web", "dub house") in steps and steps[-1] == ("check", ""), steps
# Only published names go out, with what was heard in them. Never a path.
asked = (box / "asked").read_text(); told = json.loads(asked)
assert told["tracks"] == [{"track": "Band - Song", "stars": "5", "comment": "closing", "sound": "Dub Chords"}] and told["tracks not named, because they may not be out"] == 1, told
assert not any(w in asked for w in ("Not out yet", "Secret", "sketch", "/Users", "dj@example")) and told["turned down before"] == ["Old - Nope (too slow)"] and told["candidates from the sets"][0].startswith("d7 | Other - Tune"), asked
assert told["the group"] == "My folder" and [t[1] for t in tools()] == [True, False, True, False, True] and tools()[0][2].startswith("d7 |") and "New - Real" in tools()[4][2], tools()
# From one track its own artist is no discovery, only new artists can be asked for, and a private folder has no name.
assert "New" not in [f["artist"] for f in direct(tracks=[{"path": "", "artist": "New", "title": "Real"}], one=True)[-1]["found"]]
CHECK["White Label"]["known_artist"] = True; assert "Ghost" not in [f["artist"] for f in direct(new_artists=True)[-1]["found"]]; del CHECK["White Label"]["known_artist"]
direct(again=["Web - Find"], name="Demo House 2026"); told = json.loads((box / "asked").read_text()); assert told["already suggested, bring others"] == ["Web - Find"] and told["the group"] == "their library", told
direct("greedy"); assert len(tools()) == 17 and tools()[-1][2].startswith("That was enough") and not tools()[-1][1]
# The plan ran out, nothing published, turned off.
assert direct("empty")[-1] == {"type": "error", "error": "plan_limit", "message": "Your ChatGPT plan reached its limit. Nothing was charged.", "until": 1900000000}
assert direct(tracks=mine[1:2])[-1]["error"] == "unknown"
assert json.load(call("/settings", {"director": False}))["director"] is False and direct()[-1]["error"] == "off" and json.load(call("/settings", {"director": True}))["director"] is True
# When nobody waits any more the search stops, and the next one can start.
(box / "mode").write_text("waits"); left = http.client.HTTPConnection("127.0.0.1", int(port)); left.request("POST", "/discover/direct", json.dumps({"tracks": mine}), {"X-Mocawave": "1"})
answer = left.getresponse(); answer.readline(); time.sleep(1); answer.close(); left.close()
started = time.monotonic(); assert direct()[-1]["type"] == "done" and time.monotonic() - started < 8
# Told to finish when it takes long, and stopped when that does not help.
sys.path[:0] = [sys.argv[1] + "/api/src", sys.argv[1] + "/api"]
import plan
from claude import Failure
# What the shop said of somebody with a longer name does not make a track of this one published.
import discover
wrong = {"at": time.time(), "is": {"same": True, "artist": "Me Mars", "title": "Not out yet", "genre": ""}}
(box / "cloud/apple.json").write_text(json.dumps({discover.key(CHECK["Not out yet"]): wrong})); direct(); assert "Not out yet" not in (box / "asked").read_text()
wrong["is"]["artist"] = "Me"; (box / "cloud/apple.json").write_text(json.dumps({discover.key(CHECK["Not out yet"]): wrong})); direct(); assert "Not out yet" in (box / "asked").read_text()
def ask(mode, late, most):
    (box / "mode").write_text(mode)
    return plan.search("Bandcamp 1001Tracklists Brazilian Portuguese", "{}", {}, "low", [{"name": n} for n in ("discover_like", "artists_like", "propose_tracks")], lambda name, given: ("x", True), lambda *_: None, lambda: False, (late, "Time is almost up."), most)
assert ask("slow", 0.2, 20)["idea"].startswith("They")
try: ask("waits", 9, 1); raise SystemExit("it should have stopped")
except Failure as problem: assert problem.code == "timeout"
log = (box / "log").read_text(); assert not any(w in log for w in ("Song", "Ghost", "dub house", "dj@")), log
print("PASS: Astra searches with our tools, only what is proven stays, and what is not out is not named")
PY
