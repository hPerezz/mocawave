#!/bin/zsh
# The connector end to end: a chat on one side, a pretend Mocawave on the other, both ways of speaking the protocol.
set -eu
repo=${0:A:h:h:h}
box=$(mktemp -d); trap 'kill $moca 2>/dev/null || true; rm -rf $box' EXIT
export MOCA_SET_AGENT_PORT=$((49000 + RANDOM % 900)) MOCA_ENV_FILE=$box/.env MOCA_APP=wave.mocawave.nothing.here MOCA_STARTER= MOCAWAVE_CLOUD_HOME=$box HOME=$box PYTHONDONTWRITEBYTECODE=1
python3 $repo/api/src/server.py > $box/log 2>&1 & moca=$!
CONNECTOR=$repo/api/src/connector.py python3 - <<'PY'
import json, os, subprocess, sys, threading, time, urllib.error, urllib.request
BASE = "http://127.0.0.1:" + os.environ["MOCA_SET_AGENT_PORT"]
NEW, F = "2026-07-28", "io.modelcontextprotocol/"
META = {F + "protocolVersion": NEW, F + "clientCapabilities": {}, F + "clientInfo": {"name": "test", "version": "1"}}


def http(path, body=None, headers=None, raw=False):
    call = urllib.request.Request(BASE + path, data=None if body is None else json.dumps(body).encode(), headers={"X-Mocawave": "1", **(headers or {})})
    try:
        answer = urllib.request.urlopen(call, timeout=20)
    except urllib.error.HTTPError as error:
        answer = error
    if raw:
        return answer
    data = answer.read()
    return answer.status, json.loads(data) if data else None


for _ in range(100):
    try:
        http("/"); break
    except OSError:
        time.sleep(0.05)


class Chat:
    def __init__(self):
        self.child = subprocess.Popen([sys.executable, os.environ["CONNECTOR"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)

    def say(self, method, params=None, id=1):
        self.child.stdin.write(json.dumps({"jsonrpc": "2.0", "method": method, "params": params or {}, **({"id": id} if id else {})}) + "\n")
        self.child.stdin.flush()
        return json.loads(self.child.stdout.readline()) if id else None

    def use(self, tool, /, **given):
        return self.say("tools/call", {"name": tool, "arguments": given})["result"]


# The way of 2025: a greeting first.
chat = Chat()
hello = chat.say("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}})["result"]
assert hello["protocolVersion"] == "2025-06-18" and hello["serverInfo"]["name"] == "mocawave" and "undo_set" in hello["instructions"]
chat.say("notifications/initialized", id=None)
tools = chat.say("tools/list")["result"]["tools"]
names = [t["name"] for t in tools]
assert len(names) == len(set(names)) and names == [t["name"] for t in chat.say("tools/list")["result"]["tools"]]
local = {t["name"]: t["annotations"] for t in tools if t["name"].startswith("rekordbox_")}
assert set(local) == {"rekordbox_revise_hot_cues", "rekordbox_sync_cues", "rekordbox_organize", "rekordbox_delete_playlist", "rekordbox_export_status", "rekordbox_usb", "rekordbox_export_usb", "rekordbox_search", "rekordbox_playlists", "rekordbox_history", "rekordbox_preview_playlist", "rekordbox_write_playlist"}
assert local["rekordbox_sync_cues"]["destructiveHint"] and "cue_candidates" in names
assert local["rekordbox_revise_hot_cues"]["destructiveHint"]
assert "local destination" in chat.use("rekordbox_revise_hot_cues", device="usb", playlist="r1", tracks=["t1"], edits=[])["content"][0]["text"]
assert local["rekordbox_write_playlist"]["destructiveHint"] and not local["rekordbox_write_playlist"]["readOnlyHint"]
assert local["rekordbox_preview_playlist"]["readOnlyHint"]
organize = next(t for t in tools if t["name"] == "rekordbox_organize")
move = organize["inputSchema"]["properties"]["moves"]["items"]
assert move["required"] == ["playlist"] and set(move["properties"]) == {"playlist", "folder", "new_name"}
assert local["rekordbox_organize"]["destructiveHint"]
assert next(t for t in tools if t["name"] == "playlist_inventory")["annotations"]["readOnlyHint"]
for name in ("rekordbox_playlists", "rekordbox_usb"):
    assert "inventory" in next(t for t in tools if t["name"] == name)["inputSchema"]["properties"]
assert "preview" in chat.use("rekordbox_write_playlist", tracks=["rb1"])["content"][0]["text"]
assert "setup-rekordbox" in chat.use("rekordbox_search")["content"][0]["text"]
status, catalogue = http("/mcp", {"jsonrpc": "2.0", "id": 1, "method": "tools/list"})
assert status == 200 and not set(local).intersection(t["name"] for t in catalogue["result"]["tools"])
assert not {"offer_choices", "delete_set"} & set(names) and {"get_set", "create_set", "split_stems", "make_midi", "export_set", "get_playlist"} <= set(names)
for t in tools:
    s = t["inputSchema"]
    assert s["type"] == "object" and s["additionalProperties"] is False and set(s["required"]) <= set(s["properties"]), t["name"]
    assert set(t["annotations"]) == {"readOnlyHint", "destructiveHint", "idempotentHint", "openWorldHint"} and t["title"] and len(t["description"]) > 20
    assert t["name"] not in ("build_set", "move_track", "set_timing") or "set" in s["required"]
assert chat.say("ping")["result"] == {}
assert chat.say("nothing/here")["error"]["code"] == -32601

# With Mocawave closed nothing is done, and nothing opens it by itself.
closed = chat.use("list_sets")
assert closed["isError"] and "closed" in closed["content"][0]["text"]
status = chat.use("mocawave_status")
assert not status["isError"] and "closed" in status["content"][0]["text"]
assert "not installed" in chat.use("open_mocawave")["content"][0]["text"]
assert chat.say("tools/call", {"name": "delete_set", "arguments": {}})["error"]["code"] == -32602
assert "missing" in chat.use("get_set")["content"][0]["text"]
assert "no argument called" in chat.use("list_sets", all=True)["content"][0]["text"]

# A pretend Mocawave sits down.
asked = []
def act(name, event):
    if event["name"] == "get_set":
        time.sleep(1)
    http("/result/" + event["call"], {"text": f"{name} did {event['name']}", "error": event["name"] == "undo_set"})
def app(name):
    for line in http("/app", raw=True):
        event = json.loads(line)
        if event["type"] == "hello":
            seated.set()
        if event["type"] == "tool":
            asked.append((name, event["name"], event["input"]))
            threading.Thread(target=act, args=(name, event), daemon=True).start()
seated = threading.Event()
threading.Thread(target=app, args=("first",), daemon=True).start()
assert seated.wait(5)
done = chat.use("rename_set", set="s1", name="Noite ☀︎")
assert not done["isError"] and done["content"][0]["text"] == "first did rename_set" and asked[-1][2] == {"set": "s1", "name": "Noite ☀︎"}
assert chat.use("undo_set", set="s1")["isError"]
assert "first did mocawave_status" in chat.use("mocawave_status")["content"][0]["text"]

# Two questions at once: the quick one does not wait for the slow one.
for id, name in ((7, "get_set"), (8, "copy_set")):
    chat.child.stdin.write(json.dumps({"jsonrpc": "2.0", "id": id, "method": "tools/call", "params": {"name": name, "arguments": {"set": "s1"}}}) + "\n")
chat.child.stdin.flush()
assert [json.loads(chat.child.stdout.readline())["id"] for _ in range(2)] == [8, 7]

# The last copy of the app to come is the one that answers.
seated.clear()
threading.Thread(target=app, args=("second",), daemon=True).start()
assert seated.wait(5)
assert chat.use("list_sets")["content"][0]["text"] == "second did list_sets"

# The way of 2026-07-28: no greeting, every request says its version.
new = Chat()
found = new.say("server/discover", {"_meta": META})["result"]
assert found["resultType"] == "complete" and found["supportedVersions"][0] == NEW and found["ttlMs"] and found["cacheScope"] == "public"
fresh = new.say("tools/list", {"_meta": META})["result"]
assert fresh["resultType"] == "complete" and fresh["ttlMs"] == 2_000
assert new.say("tools/call", {"_meta": META, "name": "list_sets", "arguments": {}})["result"]["resultType"] == "complete"
old = new.say("tools/list", {"_meta": {**META, F + "protocolVersion": "1900-01-01"}})["error"]
assert old["code"] == -32022 and NEW in old["data"]["supported"]
assert new.say("tools/list", {"_meta": {F + "protocolVersion": NEW}})["error"]["code"] == -32602

# The same over HTTP, with its headers.
body = {"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"_meta": META, "name": "list_sets", "arguments": {}}}
good = {"MCP-Protocol-Version": NEW, "Mcp-Method": "tools/call", "Mcp-Name": "list_sets"}
assert http("/mcp", body, good)[0] == 200
status, reply = http("/mcp", body, {**good, "Mcp-Name": "undo_set"})
assert status == 400 and reply["error"]["code"] == -32020
assert http("/mcp", {"jsonrpc": "2.0", "id": 1, "method": "ping", "params": {"_meta": META}}, {"MCP-Protocol-Version": NEW, "Mcp-Method": "ping"})[0] == 404
assert http("/mcp", {"jsonrpc": "2.0", "method": "notifications/initialized"})[0] == 202
assert http("/mcp")[0] == 405
assert http("/mcp", body, {**good, "Origin": "https://example.com"})[0] == 403
assert http("/mcp", body, {**good, "X-Mocawave": "0"})[0] == 403

# Moca off: the connector says what to do instead of failing.
os.environ["MOCA_SET_AGENT_PORT"] = "1"
alone = Chat()
assert alone.say("initialize", {"protocolVersion": "2025-11-25"})["result"]["protocolVersion"] == "2025-11-25" and len(alone.say("tools/list")["result"]["tools"]) == len(tools)
assert "setup-moca" in alone.use("list_sets")["content"][0]["text"]
for c in (chat, new, alone):
    c.child.stdin.close(); c.child.wait(5)
print(f"connector: {len(tools)} tools, both protocols, app open, closed and replaced")
PY

# Mocawave is updated while a chat is open: the chat is told, and sees the new tools without starting again.
mkdir $box/moved && cp -R $repo/api $box/moved/api
CONNECTOR=$box/moved/api/src/connector.py python3 - <<'PY'
import json, os, pathlib, select, subprocess, sys
file = pathlib.Path(os.environ["CONNECTOR"]).with_name("tools.py")
new = file.read_text()
file.write_text(new + "\nLOCAL_REKORDBOX = [t for t in LOCAL_REKORDBOX if t['name'] != 'rekordbox_organize']\n")
child = subprocess.Popen([sys.executable, os.environ["CONNECTOR"]], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
def say(method, id=None, **params):
    child.stdin.write(json.dumps({"jsonrpc": "2.0", "method": method, "params": params, **({"id": id} if id else {})}) + "\n")
    child.stdin.flush()
    return json.loads(child.stdout.readline())["result"] if id else None
def names():
    return {t["name"] for t in say("tools/list", 2)["tools"]}
assert say("initialize", 1, protocolVersion="2025-06-18", capabilities={})["capabilities"] == {"tools": {"listChanged": True}}
say("notifications/initialized")
assert "rekordbox_organize" not in names()
file.write_text("OUTSIDE = []\n")   # incomplete but syntactically valid update
assert not select.select([child.stdout], [], [], 3)[0] and "discover_like" in names()
file.write_text(new)
assert "rekordbox_organize" in names()  # immediately, before the next poll
assert select.select([child.stdout], [], [], 8)[0], "the chat was not told"
assert json.loads(child.stdout.readline()) == {"jsonrpc": "2.0", "method": "notifications/tools/list_changed"}
assert "rekordbox_organize" in names()
child.stdin.close()
assert child.wait(5) == 0
print("an open chat: told of the new tools")
PY

# Adding it to the chats, with pretend command lines that keep a settings file like the real ones.
desktop="$box/Library/Application Support/Claude"
mkdir -p $box/bin $box/.codex $desktop
print '{"theme": "dark", "mcpServers": {"other": {"command": "x"}}}' > $desktop/claude_desktop_config.json
cat > $box/bin/claude <<'PY'
#!/usr/bin/env python3
import json, pathlib, sys
file = pathlib.Path.home() / ".claude.json"
data = json.loads(file.read_text()) if file.exists() else {"mcpServers": {"other": {}}}
if sys.argv[2] == "add":
    assert sys.argv[3:8] == ["--transport", "stdio", "--scope", "user", "mocawave"] and sys.argv[8] == "--"
    data["mcpServers"]["mocawave"] = {"command": sys.argv[9], "args": sys.argv[10:]}
else:
    del data["mcpServers"]["mocawave"]
file.write_text(json.dumps(data))
PY
print '#!/bin/zsh\n[[ $2 == add ]] && print "[mcp_servers.mocawave]" >> $HOME/.codex/config.toml || : > $HOME/.codex/config.toml' > $box/bin/codex
chmod +x $box/bin/*
export CLAUDE_BIN=$box/bin/claude CODEX_BIN=$box/bin/codex CODEX_HOME=$box/.codex
zsh $repo/scripts/setup-chats.zsh | grep -q connector.py
[[ ! -e $box/.claude.json ]]
zsh $repo/scripts/setup-chats.zsh claude; zsh $repo/scripts/setup-chats.zsh claude; zsh $repo/scripts/setup-chats.zsh chatgpt
python3 - $box <<'PY'
import json, os, sys
servers = json.load(open(sys.argv[1] + "/.claude.json"))["mcpServers"]
desktop = json.load(open(sys.argv[1] + "/Library/Application Support/Claude/claude_desktop_config.json"))
assert desktop["theme"] == "dark" and set(desktop["mcpServers"]) == {"other", "mocawave"}, desktop
assert set(servers) == {"other", "mocawave"} and os.path.isfile(servers["mocawave"]["args"][0]), servers
PY
zsh $repo/scripts/setup-chats.zsh remove
! grep -q mocawave $box/.claude.json $box/.codex/config.toml $desktop/claude_desktop_config.json
grep -q other $desktop/claude_desktop_config.json
# A settings file that cannot be read stays as it is.
print "{broken" > $desktop/claude_desktop_config.json
! zsh $repo/scripts/setup-chats.zsh claude 2>/dev/null
[[ $(<$desktop/claude_desktop_config.json) == "{broken" ]]
print "chats: added, added again, taken out"
