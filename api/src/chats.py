#!/usr/bin/env python3
"""Adds Mocawave's connector to the chats on this Mac and says which have it.

Claude Code and Codex take it through their own command lines. Claude for Mac reads it from a settings file, and ChatGPT for
Mac from the same settings as Codex. scripts/setup-chats.zsh runs this from Terminal; Settings › Chats asks Moca for the same.
"""
import json, os, shutil, subprocess, sys
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1])]
from claude import Failure, environment, find_claude  # noqa: E402

COMMAND = [sys.executable, str(Path(__file__).with_name("connector.py"))]
CHATS = {"claude": "Claude", "chatgpt": "ChatGPT"}


def find_codex():
    for path in (os.environ.get("CODEX_BIN"), shutil.which("codex"), "/opt/homebrew/bin/codex", "/usr/local/bin/codex", Path.home() / ".local/bin/codex"):
        if path and os.access(path, os.X_OK):
            return str(path)
    return None


class Program:
    """A chat with a command line of its own. What it has is read from its settings: asking it would start every connector."""

    def __init__(self, find, has, kind=(), scope=()):
        self.find, self.has, self.kind, self.scope = find, has, kind, scope

    def tell(self, *words):
        try:
            subprocess.run([self.find(), "mcp", *words], env=environment(), timeout=60, stdin=subprocess.DEVNULL,
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired):
            pass

    def change(self, on):
        # Out first, so an address from before this folder moved does not stay.
        if self.has():
            self.tell("remove", *self.scope, "mocawave")
        if on:
            self.tell("add", *self.kind, *self.scope, "mocawave", "--", *COMMAND)


class Desktop:
    """Claude for Mac: one file, shared with its other settings, which stay as they are."""

    def file(self):
        return Path.home() / "Library/Application Support/Claude/claude_desktop_config.json"

    def find(self):
        return self.file().parent.is_dir()

    def read(self):
        try:
            data = json.loads(self.file().read_text() or "{}")
        except FileNotFoundError:
            data = {}
        if not isinstance(data, dict) or not isinstance(data.get("mcpServers", {}), dict):
            raise ValueError("not a settings file")
        return data

    def has(self):
        try:
            return "mocawave" in self.read().get("mcpServers", {})
        except (OSError, ValueError):
            return False

    def change(self, on):
        try:
            data = self.read()
            if on:
                data.setdefault("mcpServers", {})["mocawave"] = {"command": COMMAND[0], "args": COMMAND[1:]}
            elif "mocawave" not in data.get("mcpServers", {}):
                return
            else:
                del data["mcpServers"]["mocawave"]
            file, new = self.file(), self.file().with_suffix(".mocawave")
            new.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
            new.chmod(file.stat().st_mode & 0o777 if file.exists() else 0o600)
            new.replace(file)
        except (OSError, ValueError):
            raise Failure("failed", "The settings of Claude for Mac could not be read, so nothing was changed there.")


def in_claude():
    try:
        return "mocawave" in json.loads((Path.home() / ".claude.json").read_text()).get("mcpServers", {})
    except (OSError, ValueError, AttributeError):
        return False


def in_codex():
    try:
        lines = (Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex") / "config.toml").read_text().splitlines()
        return any(line.strip() in ("[mcp_servers.mocawave]", '[mcp_servers."mocawave"]') for line in lines)
    except (OSError, ValueError):
        return False


PLACES = {"claude": [Program(find_claude, in_claude, ("--transport", "stdio"), ("--scope", "user")), Desktop()],
          "chatgpt": [Program(find_codex, in_codex)]}


def here(chat):
    return [place for place in PLACES[chat] if place.find()]


def link(chat):
    places = here(chat)
    return "missing" if not places else "on" if all(place.has() for place in places) else "off"


def state():
    return {"command": COMMAND, **{chat: link(chat) for chat in CHATS}}


def change(body):
    chat, on = body.get("chat"), body.get("on")
    if chat not in CHATS or not isinstance(on, bool):
        raise Failure("bad_request", "Moca does not know this chat.")
    places = here(chat)
    if not places:
        raise Failure("no_chat", f"{CHATS[chat]} is not installed on this Mac.")
    for place in places:
        place.change(on)
    if any(place.has() != on for place in places):
        raise Failure("failed", f"{CHATS[chat]} did not accept the change. In Terminal: zsh scripts/setup-chats.zsh {chat}")
    return state()


def show():
    print("Claude Code and Claude for Mac: zsh scripts/setup-chats.zsh claude")
    print("Codex and ChatGPT for Mac:      zsh scripts/setup-chats.zsh chatgpt")
    print("\nAny other MCP client runs this, over standard input and output:\n  " + " ".join(COMMAND))


if __name__ == "__main__":
    asked = sys.argv[1:] or ["show"]
    try:
        if asked == ["show"]:
            show()
        elif asked == ["remove"]:
            for name in CHATS:
                if any(place.has() for place in here(name)):
                    change({"chat": name, "on": False})
                    print(f"Taken out of {CHATS[name]}.")
        elif len(asked) == 1 and asked[0] in CHATS:
            change({"chat": asked[0], "on": True})
            print(f"{CHATS[asked[0]]} can use Mocawave now. Open a new conversation there, and Claude for Mac again if it was open.")
        else:
            sys.exit("Use claude, chatgpt or remove.")
    except Failure as failure:
        sys.exit(str(failure))
