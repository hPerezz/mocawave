#!/usr/bin/env python3
"""Mocawave's connector for the chats on this Mac: Claude Code, Claude Desktop, Codex, the ChatGPT app, any MCP client.

The chat starts this program and talks to it over standard input and output, one JSON message a line. Presenting itself
and listing the tools need nothing else running. A tool call goes to Moca, on 127.0.0.1, which passes it to the app.
Moca is started when it is off; the app is not: only the tool open_mocawave does that.

scripts/setup-chats.zsh adds it to the chats. By hand: python3 api/src/connector.py
"""
import json, subprocess, sys, threading, time, urllib.error, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1])]
import protocol  # noqa: E402
from config.settings import PORT, STARTER, TOOL_TIMEOUT  # noqa: E402
from tools import INSTRUCTIONS, OUTSIDE  # noqa: E402

MOCA = f"http://127.0.0.1:{PORT}"
OFF = "Moca, the helper of Mocawave, is off and could not be started. In Terminal, once: zsh scripts/setup-moca.zsh"
writing, starting = threading.Lock(), threading.Lock()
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


def call(name, given):
    if not awake():
        return {"text": OFF, "error": True}
    try:
        reply = ask({"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": name, "arguments": given}}, TOOL_TIMEOUT + 10)
        return {"text": reply["result"]["content"][0]["text"], "error": reply["result"]["isError"]}
    except (OSError, ValueError, KeyError, IndexError):
        return {"text": "Moca did not answer. It may be an older version: update Mocawave and run zsh scripts/setup-moca.zsh.", "error": True}


def handle(line):
    try:
        message = json.loads(line)
    except ValueError:
        reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": "This is not JSON."}}
    else:
        _, reply = protocol.answer(message, OUTSIDE, call, instructions=INSTRUCTIONS)
    if reply:
        with writing:
            sys.stdout.write(json.dumps(reply, ensure_ascii=False) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    sys.stdin.reconfigure(encoding="utf-8")
    sys.stdout.reconfigure(encoding="utf-8")
    with ThreadPoolExecutor(8) as pool:
        for line in sys.stdin:
            if line.strip():
                pool.submit(handle, line)
