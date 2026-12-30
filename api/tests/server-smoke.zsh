#!/bin/zsh
# The helper end to end with a stand-in for Claude Code: a chat with a tool call, tags, folders and errors.
set -euo pipefail
repo=${0:A:h:h:h}
temp=$(mktemp -d)
port=47391
trap 'kill $server $openai 2>/dev/null || true; rm -rf "$temp"' EXIT
cat > "$temp/claude" <<'PY'
#!/usr/bin/env python3
import json, sys, urllib.request
raw, args = sys.stdin.read(), sys.argv
open(__file__.rsplit("/", 1)[0] + "/models", "a").write(args[args.index("--model") + 1] + "\n")
if "--json-schema" in args:
    schema = json.loads(args[args.index("--json-schema") + 1])
    name = next(iter(schema["properties"]))
    fields = schema["properties"][name]["items"]["properties"]
    row = {key: ["t1"] if kind["type"] == "array" else "t1" for key, kind in fields.items()}
    print(json.dumps({"is_error": False, "structured_output": {name: [row]}}))
    sys.exit()
if "signed out" in raw:
    print(json.dumps({"type": "result", "is_error": True, "result": "Failed to authenticate: OAuth session expired"}))
    sys.exit()
server = json.load(open(args[args.index("--mcp-config") + 1]))["mcpServers"]["set"]
def rpc(method, **params):
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).encode()
    call = urllib.request.Request(server["url"], body, {"Content-Type": "application/json", **server["headers"]})
    return json.load(urllib.request.urlopen(call))
assert {"discover_versions", "list_kept", "search_guide", "answer_suggestion"} <= {t["name"] for t in rpc("tools/list")["result"]["tools"]}
assert "discover_versions" in rpc("tools/call", name="search_guide", arguments={})["result"]["content"][0]["text"]
assert rpc("tools/call", name="discover_versions", arguments={"artist":"  ", "title":"Song"})["result"]["isError"]
answer = rpc("tools/call", name="get_set", arguments={})["result"]["content"][0]["text"]
assert "error" in rpc("tools/call", name="rm", arguments={})
print(json.dumps({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": answer}}}))
print(json.dumps({"type": "result", "is_error": False, "result": answer}))
PY
chmod +x "$temp/claude"
# Ears that hear the same thing in every file, and a stand-in for OpenAI that checks what it is sent.
mkdir -p "$temp/ears/.venv/bin" "$temp/ears/models"
cat > "$temp/ears/.venv/bin/python" <<'PY'
#!/usr/bin/env python3
import json, sys
for line in sys.stdin:
    print(json.dumps({"path": json.loads(line)["path"], "seconds": 2, "voice": [0.1] * 16, "feel": {"aggressive": 0.2, "dark": 0.5},
                      "instruments": {"piano": {"typical": 0.4, "peak": 0.6, "at": 1}}}))
PY
cat > "$temp/openai.py" <<'PY'
import base64, http.server, json, sys
class OpenAI(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        assert self.path == "/v1/models/gpt-6.3-astra"
        self.send_response(200 if self.headers["Authorization"] == "Bearer sk-good-one" else 401); self.send_header("Content-Length", "0"); self.end_headers()
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        sound, words = body["input"][0]["content"]
        good = self.headers["Authorization"] in ("Bearer sk-good", "Bearer sk-good-one")
        if "voice" in body["text"]["format"]["schema"]["properties"]:
            assert good and "2 seconds long" in body["instructions"] and words["text"] == "Return the times."
            words = None
        alone = "sections" in body["text"]["format"]["schema"]["properties"]
        if alone:
            assert good and json.loads(words["text"]) == {"bpm": 120, "seconds": 2}
            words = None
        assert body["store"] is False and body["text"]["format"]["strict"] and (words is None or "/" not in json.loads(words["text"])["tracks"][0]["title"])
        assert len(base64.b64decode(sound["audio_url"].split(",", 1)[1])) > 1000 and "path" not in str(words)
        note = {"id": "x", "traits": ["No Vocals"], "about": "Calm.", "vocals": "none", "known": False, "genres": [], "moods": [], "moments": [], "sounds": []}
        times = {"voice": [{"from": 1.7, "to": 9}, {"from": 0, "to": 0.4}], "solo": [{"from": 0, "to": 1}]}
        spots = [{"start": s, "name": n, "why": "Bass  enters."} for s, n in ((0.8, "drop"), (0, "intro"), (0.9, "drop"), (9, "outro"))]
        if alone: times = {"sections": spots}
        if words:
            assert "parts" in body["text"]["format"]["schema"]["properties"]["tracks"]["items"]["required"]
            note["sections"] = spots
            note["parts"] = {"voice": [{"from": 0, "to": 10, "confidence": "high"}], "solo": []}
        answer = {"output": [{"type": "reasoning"}, {"type": "message", "content": [{"type": "output_text", "text": json.dumps(times if words is None else {"tracks": [note]})}]}],
                  "usage": {"input_tokens": 1000, "output_tokens": 100}} if good else {"error": {"code": "invalid_api_key"}}
        data = json.dumps(answer).encode()
        self.send_response(200 if good else 401); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), OpenAI).serve_forever()
PY
chmod +x "$temp/ears/.venv/bin/python"
python3 "$temp/openai.py" $((port + 1)) & openai=$!
export MOCA_EARS="$temp/ears" MOCA_ENV_FILE="$temp/.env" MOCA_ASTRA_URL="http://127.0.0.1:$((port + 1))/v1/responses"
CLAUDE_BIN="$temp/claude" MOCA_SET_AGENT_PORT=$port python3 "$repo/api/src/server.py" > "$temp/log" 2>&1 &
server=$!
python3 - $port "$temp" <<'PY'
import calendar, json, sys, time, urllib.error, urllib.request
base = f"http://127.0.0.1:{sys.argv[1]}"
def call(path, body=None, **headers):
    data = None if body is None else json.dumps(body).encode()
    return urllib.request.urlopen(urllib.request.Request(base + path, data, {"X-Mocawave": "1", **headers}), timeout=20)
def status(*args, **headers):
    try: return call(*args, **headers).status
    except urllib.error.HTTPError as error: return error.code
for _ in range(50):
    try: assert json.load(call("/"))["ok"]; break
    except urllib.error.URLError: time.sleep(0.1)
assert status("/", None, Origin="https://example.com") == 403 and status("/", None, **{"X-Mocawave": "0"}) == 403
assert status("/mcp/guess", {"id": 1}) == 404 and status("/result/guess", {}) == 404 and status("/chat", {}) == 400
events = []
for line in call("/chat", {"message": "hi"}):
    events.append(json.loads(line))
    if events[-1]["type"] == "tool": call("/result/" + events[-1]["call"], {"text": "23 tracks", "error": False})
assert [e["type"] for e in events] == ["tool", "text", "done"] and events[1]["text"] == "23 tracks", events
signed_out = [json.loads(line) for line in call("/chat", {"message": "signed out"})]
assert signed_out[-1]["error"] == "sign_in", signed_out
words = {g: ["t1"] for g in ("genres", "moods", "moments", "sounds")}
assert json.load(call("/tags", {"tracks": [{}], "vocabulary": words}))["tracks"][0]["genres"] == ["t1"]
assert json.load(call("/folders", {"tracks": [{}]}))["folders"][0]["name"] == "t1"
assert status("/tags", {"tracks": [{}]}) == 502
import wave
from pathlib import Path
temp = Path(sys.argv[2])
with wave.open(str(temp / "song.wav"), "wb") as song: song.setparams((1, 2, 44100, 0, "NONE", "")); song.writeframes(bytes(44100 * 4))
ask = {"vocabulary": words, "tracks": [{"id": "t1", "path": str(temp / "song.wav"), "title": "Song"}, {"id": "t2", "path": str(temp / "claude"), "title": "Not audio"}]}
def when(row):
    """Everything made now says how and when."""
    assert time.time() - 60 < calendar.timegm(time.strptime(row.pop("at"), "%Y-%m-%dT%H:%M:%SZ")) <= time.time() + 1
    return row.pop("recipe")
heard = json.load(call("/listen", ask))
level = {"voice": 0.1, "drums": 0, "bass": 0, "percussion": 0, "aggressive": 0.2, "dark": 0.5}
again = json.load(call("/measure", ask))["sounds"]
assert when(heard["sounds"]["t1"]) == when(again["t1"]) == "mocawave-ears/1" and when(heard["tracks"][0]) == "claude-opus-5-6/listen-1"
assert heard["sounds"] == {"t1": level} == again, heard
assert heard["tracks"][0]["by"] == "local" and heard["unheard"] == ["t2"] and not json.load(call("/"))["astra"], heard
(temp / ".env").write_text("# mine\nOPENAI_API_KEY='sk-good'\n")
heard = json.load(call("/listen", ask))
assert json.load(call("/"))["astra"] and heard["tracks"][0]["by"] == "astra" and heard["tracks"][0]["id"] == "t1", heard
assert heard["tracks"][0]["traits"] == ["No Vocals"] and heard["tracks"][0]["cost"] == 0.012 and heard["unheard"] == ["t2"], heard
# Sections come with the notes, in order, inside the track and never the same twice in a row. Alone, for a track heard before.
told = heard["tracks"][0]["heard"]; assert when(told) == "gpt-6.3-astra/sections-1"
parts = heard["tracks"][0]["parts"]; assert when(parts) == "gpt-6.3-astra/parts-2"
assert parts == {"voice": [{"from": 0, "to": 2, "confidence": "high"}], "solo": [], "searched": True}
assert told == {"sections": [{"start": 0, "name": "intro", "why": "Bass enters"}, {"start": 0.8, "name": "drop", "why": "Bass enters"}]} and "sections" not in heard["tracks"][0], told
found = json.load(call("/sections", {"path": str(temp / "song.wav"), "bpm": 120})); assert when(found) == "gpt-6.3-astra/sections-1" and found == {**told, "cost": 0.012}, found
assert status("/sections", {"path": str(temp / "claude")}) == 502 and status("/sections", {}) == 502
# Voices and solos: short silences are closed, nothing runs past the end, and stray moments are left out.
found = json.load(call("/parts", {"path": str(temp / "song.wav")})); assert when(found) == "gpt-6.3-astra/parts-1"
assert found == {"voice": [{"from": 0, "to": 2}], "solo": [], "searched": True, "cost": 0.012}
assert status("/parts", {"path": str(temp / "claude")}) == 502 and status("/parts", {}) == 502
# With no listening models on this Mac the key is enough, and without either it says what to do.
(temp / "ears").rename(temp / "away")
heard = json.load(call("/listen", ask))
assert not json.load(call("/"))["ears"] and heard["tracks"][0]["by"] == "astra" and not heard["sounds"] and heard["unheard"] == ["t2"], heard
(temp / ".env").write_text("OPENAI_API_KEY=\n")
try: call("/listen", ask); raise AssertionError
except urllib.error.HTTPError as error: assert json.load(error)["error"] == "no_ears"
(temp / "away").rename(temp / "ears")
(temp / ".env").write_text("OPENAI_API_KEY=sk-bad")
try: call("/listen", ask); raise AssertionError
except urllib.error.HTTPError as error: refused = error.read().decode()
assert json.loads(refused)["error"] == "key" and "sk-bad" not in refused, refused
# Settings: a refused key changes nothing, a good one is kept for this user only, and is never told back.
(temp / ".env").write_text("# mine\nOTHER=1\nOPEN_API_KEY=old\n")
try: call("/settings", {"key": "sk-refused"}); raise AssertionError
except urllib.error.HTTPError as error: assert json.load(error)["error"] == "key"
assert "OPEN_API_KEY=old" in (temp / ".env").read_text()
kept = call("/settings", {"key": " sk-good-one ", "listener": "astra"}).read().decode()
assert json.loads(kept)["astra"] and "sk-good" not in kept, kept
assert (temp / ".env").read_text() == "# mine\nOTHER=1\nOPENAI_API_KEY=sk-good-one\nMOCA_LISTENER=astra\n" and (temp / ".env").stat().st_mode & 0o777 == 0o600
assert json.load(call("/listen", ask))["tracks"][0]["by"] == "astra"
state = json.load(call("/settings", {"listener": "haiku"}))
assert status("/parts", {"path": str(temp / "song.wav")}) == 502   # the artist chose a model that keeps the audio here
assert state["key"] and not state["astra"] and state["listener"] == "haiku" and json.load(call("/listen", ask))["tracks"][0]["by"] == "local"
assert "claude-haiku-5-5" in (temp / "models").read_text().splitlines()[-1]
assert status("/settings", {"listener": "gpt-1"}) == 502 and status("/settings", {"key": "sk\nMOCA=1"}) == 502
assert not json.load(call("/settings", {"key": ""}))["key"] and "sk-good" not in (temp / ".env").read_text()
print("PASS: chat with tools, tags, folders, listening with and without local models, measuring, settings, refusals and sign-in")
PY
