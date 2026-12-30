#!/usr/bin/env python3
"""Mocawave's connector for the chats on this Mac: Claude Code, Claude Desktop, Codex, the ChatGPT app, any MCP client.

The chat starts this program and talks to it over standard input and output, one JSON message a line. Presenting itself
and listing the tools need nothing else running. Local rekordbox tools use the reader directly. Other tools go to Moca on 127.0.0.1.
Moca is started when it is off; the app is not: only the tool open_mocawave does that.

scripts/setup-chats.zsh adds it to the chats. By hand: python3 api/src/connector.py
"""
import importlib.util, json, subprocess, sys, threading, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.dont_write_bytecode = True   # it may live inside the app, which must stay as it was signed
sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1])]
import protocol  # noqa: E402
from config.settings import PORT, READER, STARTER, TOOL_TIMEOUT  # noqa: E402
import tools  # noqa: E402

MOCA = f"http://127.0.0.1:{PORT}"
OFF = "Moca, the helper of Mocawave, is off and could not be started. In Terminal, once: zsh scripts/setup-moca.zsh"
writing, starting, greeted = threading.Lock(), threading.Lock(), threading.Event()
direct = urllib.request.build_opener(urllib.request.ProxyHandler({}))   # this Mac only, whatever proxy is set


def ask(body=None, timeout=3):
    call = urllib.request.Request(MOCA + ("/mcp" if body else "/"), headers={"X-Mocawave": "1", "Content-Type": "application/json"},
                                  data=json.dumps(body).encode() if body else None)
    with direct.open(call, timeout=timeout) as answer:
        return json.loads(answer.read())


def awake():
    with starting:
        for attempt in range(40):
            try:
                ask()
                return True
            except (OSError, ValueError):
                if attempt == 0 and (not STARTER or subprocess.run(["/usr/bin/open", "-g", STARTER], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode):
                    return False
                time.sleep(0.25)
        return False


def rekordbox(name, given):
    python = READER / ".venv/bin/python"
    if not python.exists():
        return {"text": "Run zsh scripts/setup-rekordbox.zsh first.", "error": True}
    try:
        # No HTTP route, file path argument or credentials from the chat. Do not kill a write mid-commit.
        done = subprocess.run([str(python), "-B", str(Path(__file__).with_name("rekordbox_mcp.py"))],
                              input=json.dumps([name, given]), text=True, capture_output=True,
                              timeout=None if name in ("rekordbox_write_playlist", "rekordbox_export_usb",
                                                       "rekordbox_organize", "rekordbox_delete_playlist", "rekordbox_sync_cues", "rekordbox_revise_hot_cues") else TOOL_TIMEOUT)
        result = json.loads(done.stdout)
        if "error" in result:
            return {"text": result["error"], "error": True}
        return {"text": done.stdout.strip(), "error": False}
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return {"text": "No verified result from rekordbox. Check the library before retrying.", "error": True}


catalogue_lock = threading.Lock()
definitions = Path(tools.__file__)
loaded = None


def catalogue():
    """Check on request too. A reconnect or a tools/list can beat the polling thread."""
    global loaded, tools
    with catalogue_lock:
        try:
            stat = definitions.stat()
            stamp = (stat.st_ino, stat.st_mtime_ns, stat.st_size)
            if stamp != loaded:
                # Build a separate module so partially written files never replace the live catalogue.
                spec = importlib.util.spec_from_file_location("tools", definitions)
                candidate = importlib.util.module_from_spec(spec)
                spec.loader.exec_module(candidate)
                if candidate.OUTSIDE and candidate.LOCAL_REKORDBOX and candidate.INSTRUCTIONS:
                    tools, loaded = candidate, stamp
        except Exception:  # An update is still in progress. Retry at the next request or poll.
            pass
        return tools.OUTSIDE + tools.LOCAL_REKORDBOX


def call(name, given):
    if name in ("rekordbox_sync_cues", "rekordbox_revise_hot_cues"):
        if name == "rekordbox_revise_hot_cues" and ("since" in given or given.get("device") != "local"):
            return {"error": True, "text": "Give explicit track ids and local destination."}
        if ("tracks" in given) == ("since" in given):
            return {"error": True, "text": "Choose tracks or since, exclusively."}
        ids = given.get("tracks")
        try:
            if "since" in given:
                result = call("cue_candidates", {"since": given["since"]})
                if result["error"]:
                    return result
                ids = json.loads(result["text"])["tracks"]
                if ids == []:
                    return {"error": False, "text": json.dumps(dict(saved=False, count=0, message="No tracks analyzed since then."))}
            if not isinstance(ids, list) or not 1 <= len(ids) <= 200 or not all(isinstance(t, str) for t in ids) or len(set(ids)) != len(ids):
                return {"error": True, "text": "Choose 1–200 distinct t ids. For larger selections, split the ids from cue_candidates(since) into batches."}
            rows = []
            for i in range(0, len(ids), 10):
                result = call("cue_candidates", {"tracks": ids[i:i+10]})
                if result["error"]:
                    return result
                rows.extend(json.loads(result["text"])["items"])
            if [row["track"] for row in rows] != ids:
                raise ValueError()
        except (ValueError, TypeError, KeyError):
            return {"error": True, "text": "Could not confirm the cue selection. Check the Mocawave version."}
        return rekordbox(name, dict(given, candidates=rows))
    if any(t["name"] == name for t in tools.LOCAL_REKORDBOX):
        return rekordbox(name, given)
    if not awake():
        return {"text": OFF, "error": True}
    try:
        reply = ask({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": given}}, TOOL_TIMEOUT + 10)
        return {"text": reply["result"]["content"][0]["text"], "error": reply["result"]["isError"]}
    except (OSError, ValueError, KeyError, IndexError):
        return {"text": "Moca did not answer. It may be an older version: update Mocawave and run zsh scripts/setup-moca.zsh.", "error": True}


def say(message):
    with writing:
        sys.stdout.write(json.dumps(message, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def watch(every=2):
    """A chat stays open for hours. When Mocawave is updated meanwhile, read the tools again and tell the chat."""
    told = catalogue()
    while True:
        time.sleep(every)
        current = catalogue()
        if greeted.is_set() and current != told:
            told = current
            say({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})


def handle(line):
    try:
        message = json.loads(line)
    except ValueError:
        reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "This is not JSON."}}
    else:
        _, reply = protocol.answer(message, catalogue(), call, instructions=tools.INSTRUCTIONS, tells=True)
        if isinstance(message, dict) and message.get("method") == "notifications/initialized":
            greeted.set()
    if reply:
        say(reply)


if __name__ == "__main__":
    sys.stdin.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8")
    threading.Thread(target=watch, daemon=True).start()
    with ThreadPoolExecutor(8) as pool:
        for line in sys.stdin:
            if line.strip():
                pool.submit(handle, line)
