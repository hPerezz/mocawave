#!/bin/zsh
# Listening on the ChatGPT plan: a made-up Codex answers as the real one does, with usage left, without, and signed out.
set -euo pipefail
repo=${0:A:h:h:h}
temp=$(mktemp -d)
export PYTHONDONTWRITEBYTECODE=1
trap 'kill $server 2>/dev/null; rm -rf "$temp"' EXIT
port=$((20000 + RANDOM % 20000))
cat > "$temp/codex" <<'PY'
#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
here = Path(__file__).parent
mode = (here / "mode").read_text().strip()
assert sys.argv[1] == "app-server" and "features.shell_tool=false" in sys.argv and "mcp_servers.my-tools.enabled=false" in sys.argv
assert "OPENAI_API_KEY" not in os.environ, "a key here would charge by the token"
def say(**words): print(json.dumps(words), flush=True)
def limits(used): return {"ordinaryUsageAllowed": used < 100, "rateLimits": {"limitId": "codex", "primary": {"usedPercent": used, "resetsAt": 1900000000}, "secondary": {"usedPercent": 40, "resetsAt": 1950000000}, "rateLimitReachedType": "rate_limit_reached" if used >= 100 else None}}
spent = False
for line in sys.stdin:
    asked = json.loads(line); method, given = asked["method"], asked.get("params")
    if method == "initialize": say(method="skills/changed", params={}); say(id=asked["id"], result={})
    elif method == "account/read":
        kind = {"signed_out": None, "with_key": {"type": "apiKey"}}.get(mode, {"type": "chatgpt", "email": "someone@example.com", "planType": "pro"})
        say(id=asked["id"], result={"account": kind})
    elif method == "model/list":
        first = "cursor" not in given
        say(id=asked["id"], result={"data": [{"id": "gpt-6-sol", "inputModalities": ["text"]}] if first else [{"id": "gpt-6.3-astra", "inputModalities": ["text", "image"] + ["audio"] * (mode != "deaf")}], "nextCursor": "2" if first else None})
    elif method == "account/rateLimits/read": say(id=asked["id"], result=limits(100 if mode == "empty" or spent else 12))
    elif method == "thread/start":
        assert given["ephemeral"] and given["sandbox"] == "read-only" and given["approvalPolicy"] == "never" and given["model"] == "gpt-6.3-astra"
        parts = "seconds long" in given["baseInstructions"]
        say(id=asked["id"], result={"thread": {"id": "one"}})
    elif method == "turn/start":
        sound, words = given["input"]
        assert sound["type"] == "localAudio" and len(Path(sound["path"]).read_bytes()) > 1000 and str(here) not in words["text"]
        say(id=asked["id"], result={"turn": {"id": "1"}})
        turns = here / "turns"; turns.open("a").write("x"); count = len(turns.read_text())
        problem = {"runs_out": {"message": "You've hit your usage limit.", "codexErrorInfo": "usageLimitExceeded"},
                   "refused": {"message": "Audio input is not supported by this model.", "codexErrorInfo": "badRequest"},
                   "cut": {"message": "gone", "codexErrorInfo": {"responseStreamDisconnected": {"httpStatusCode": None}}}}.get(mode)
        if mode == "halfway" and "Second" in words["text"]: problem = {"message": "x", "codexErrorInfo": "usageLimitExceeded"}
        if mode == "dies": sys.exit(1)
        if problem:
            spent = "usage" in str(problem).lower()
            say(method="error", params={"error": problem, "willRetry": False}); say(method="turn/completed", params={"turn": {"status": "failed", "error": problem}}); continue
        note = {"id": "x", "traits": ["No Vocals"], "about": "Calm.", "vocals": "none", "known": False, "genres": [], "moods": [], "moments": [], "sounds": []}
        if not parts:
            spec = given["outputSchema"]["properties"]["tracks"]["items"]
            assert "parts" in spec["required"] and "sections" in spec["required"]
            note["parts"] = {"voice": [], "solo": []}
        answer = {"voice": [{"from": 0, "to": 9}], "solo": []} if parts else {"tracks": [note]}
        say(method="item/completed", params={"item": {"type": "agentMessage", "text": json.dumps(answer)}})
        say(method="turn/completed", params={"turn": {"status": "completed"}})
PY
cat > "$temp/openai.py" <<'PY'
import http.server, json, sys
class OpenAI(http.server.BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_POST(self):
        self.rfile.read(int(self.headers["Content-Length"]))
        note = {"id": "x", "traits": ["Paid"], "about": "Calm.", "vocals": "none", "known": False, "genres": [], "moods": [], "moments": [], "sounds": []}
        data = json.dumps({"output": [{"content": [{"type": "output_text", "text": json.dumps({"tracks": [note]})}]}], "usage": {"input_tokens": 1000, "output_tokens": 100}}).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), OpenAI).serve_forever()
PY
chmod +x "$temp/codex"; mkdir "$temp/home"
print '[mcp_servers.my-tools]\ncommand = "x"\n[mcp_servers.my-tools.env]\nA = "1"' > "$temp/home/config.toml"
print ready > "$temp/mode"; print "OPENAI_API_KEY=sk-mine" > "$temp/.env"
python3 "$temp/openai.py" $((port + 1)) & server=$!
trap 'kill $server $openai 2>/dev/null; rm -rf "$temp"' EXIT; openai=$server
CODEX_HOME="$temp/home" OPENAI_API_KEY=sk-from-outside MOCA_CODEX="$temp/codex" MOCA_EARS="$temp/none" MOCA_ENV_FILE="$temp/.env" MOCA_ASTRA_URL="http://127.0.0.1:$((port + 1))/v1/responses" \
    MOCA_SET_AGENT_PORT=$port python3 "$repo/api/src/server.py" > "$temp/log" 2>&1 & server=$!
python3 - $port "$temp" <<'PY'
import json, sys, time, urllib.error, urllib.request, wave
from pathlib import Path
base, temp = f"http://127.0.0.1:{sys.argv[1]}", Path(sys.argv[2])
def call(path, body=None):
    asked = urllib.request.Request(base + path, None if body is None else json.dumps(body).encode(), {"X-Mocawave": "1"})
    try: return json.load(urllib.request.urlopen(asked, timeout=30))
    except urllib.error.HTTPError as error: return json.load(error)
def mode(name): (temp / "mode").write_text(name); (temp / "turns").unlink(missing_ok=True)
def turns(): return len((temp / "turns").read_text()) if (temp / "turns").exists() else 0
for _ in range(50):
    try: assert call("/")["ok"]; break
    except urllib.error.URLError: time.sleep(0.1)
songs = []
for name in ("Song", "Second"):
    with wave.open(str(temp / f"{name}.wav"), "wb") as song: song.setparams((1, 2, 44100, 0, "NONE", "")); song.writeframes(bytes(44100 * 4))
    songs.append({"id": name, "path": str(temp / f"{name}.wav"), "title": name})
ask = {"vocabulary": {g: ["t1"] for g in ("genres", "moods", "moments", "sounds")}, "tracks": songs}
state = call("/settings", {"listener": "chatgpt"})
assert state["listener"] == "chatgpt" and state["astra"] and state["spare"] is False, state
assert call("/plan", {}) == {"status": "ready", "message": None, "used": 40, "until": 1950000000} and turns() == 0
heard = call("/listen", ask)
assert [row["by"] for row in heard["tracks"]] == ["astra"] * 2 and heard["tracks"][0]["recipe"] == "gpt-6.3-astra/listen-2" and heard["problem"] is None, heard
assert turns() == 2 and all(row["parts"]["searched"] for row in heard["tracks"])
assert all(row["cost"] == 0 for row in heard["tracks"]) and call("/parts", {"path": songs[0]["path"]})["voice"] == [{"from": 0, "to": 2}]
# Nothing left: it stops before asking, says when it comes back, and the saved key is not touched.
mode("empty")
out = {"error": "plan_limit", "message": "Your ChatGPT plan reached its limit. Nothing was charged.", "until": 1900000000}
assert call("/listen", ask) == out == call("/parts", {"path": songs[0]["path"]}) and turns() == 0
assert call("/plan", {}) == {"status": "plan_limit", "message": out["message"], "used": None, "until": 1900000000}
mode("runs_out"); assert call("/listen", ask) == out
mode("halfway"); heard = call("/listen", ask)
assert [row["id"] for row in heard["tracks"]] == ["Song"] and heard["unheard"] == ["Second"] and heard["problem"] == out, heard
# Only whoever asks for it goes on with the key.
mode("empty"); assert call("/settings", {"spare": True})["spare"]
heard = call("/listen", ask); assert [row["traits"] for row in heard["tracks"]] == [["Paid"]] * 2 and heard["tracks"][0]["cost"] == 0.012, heard
for name, code in {"signed_out": "plan_sign_in", "with_key": "plan_sign_in", "deaf": "plan_deaf", "refused": "plan_deaf", "cut": "offline", "dies": "failed"}.items():
    mode(name); told = call("/listen", ask); assert told["error"] == code and told["until"] is None, (name, told)
assert not call("/settings", {"spare": False})["spare"] and (temp / ".env").read_text() == "OPENAI_API_KEY=sk-mine\nMOCA_LISTENER=chatgpt\n"
(temp / "codex").rename(temp / "away"); assert call("/listen", ask)["error"] == call("/plan", {})["status"] == "plan_missing"
log = (temp / "log").read_text(); assert "someone@" not in log and str(temp) not in log and "sk-" not in log, log
print("PASS: listening on the ChatGPT plan, its limit, the spare key, signing in and what is missing")
PY
