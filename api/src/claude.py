"""Claude Code on this Mac: where it is, what went wrong with it, and one question with one answer."""
import json, os, shutil, subprocess, tempfile
from pathlib import Path

from config.settings import MODEL


class Failure(Exception):
    def __init__(self, code, message, until=None):
        super().__init__(message)
        self.code, self.until = code, until   # until: when it is worth trying again, in seconds since 1970

    def told(self):
        return {"error": self.code, "message": str(self), "until": self.until}


def find_claude():
    for path in (os.environ.get("CLAUDE_BIN"), Path.home() / ".claude/local/claude", shutil.which("claude"),
                 Path.home() / ".local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"):
        if path and os.access(path, os.X_OK):
            return str(path)
    return None


def explain(text):
    low = text.lower()
    if "authenticat" in low or "login" in low or "oauth" in low:
        return Failure("sign_in", "Claude Code is signed out on this Mac. Open Terminal, run claude, type /login, and try again.")
    if "limit" in low:
        return Failure("limit", "Your Claude plan reached its limit for now. Try again later.")
    return Failure("failed", "Claude could not answer this one. Try again.")


def environment():
    # Started from inside another Claude Code session, the child must not think it belongs to it.
    return {k: v for k, v in os.environ.items() if not k.startswith("CLAUDE")}


def answer(prompt, schema, body, model=None):
    """One question, one JSON answer that follows the schema, no tools."""
    claude = find_claude()
    if not claude:
        raise Failure("no_claude", "Claude Code is not installed on this Mac.")
    command = [claude, "-p", "--model", model or MODEL, "--effort", "low", "--output-format", "json", "--system-prompt", prompt,
               "--json-schema", json.dumps(schema), "--tools", "", "--restricted", "--strict-mcp-config",
               "--no-session-persistence"]
    with tempfile.TemporaryDirectory(prefix="mocawave-set-") as folder:
        try:
            done = subprocess.run(command, input=json.dumps(body, ensure_ascii=False), text=True, cwd=folder,
                                  env=environment(), capture_output=True, timeout=540)
        except subprocess.TimeoutExpired:
            raise Failure("timeout", "Moca took too long. Try again.")
    try:
        result = json.loads(done.stdout)
    except ValueError:
        raise explain(done.stdout + done.stderr)
    if result.get("is_error") or not isinstance(result.get("structured_output"), dict):
        raise explain(str(result.get("result") or ""))
    return result["structured_output"]
