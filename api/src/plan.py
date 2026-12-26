"""The artist's ChatGPT plan: the same Astra, asked through the Codex that comes with ChatGPT for Mac. It hears tracks, and it
looks for new music with the tools of Discover.

Codex keeps the sign-in and Moca never sees it. Only the question goes through: no commands, connectors or plugins, the web only
to look for music, and nothing is written to the artist's Codex settings or history. When the plan has no usage left Moca stops before asking, so it
never spends credits. OpenAI accepts this in apps that run on the person's own Mac, not in one that is sold.
"""
import json, os, queue, re, signal, subprocess, sys, tempfile, threading, time
from pathlib import Path

from chats import find_codex
from claude import Failure, environment
from config.settings import ASTRA

PLAN = "plan"   # stands where a key would be: the artist's plan pays
INSIDE = "Contents/Resources/codex-cli/bin/codex"
OFF = ("apps", "plugins", "hooks", "memories", "goals", "shell_tool", "unified_exec", "view_image", "image_generation", "multi_agent",
       "browser_use", "computer_use", "in_app_browser", "sleep_tool", "tool_suggest", "workspace_dependencies")


def find():
    """The Codex inside ChatGPT for Mac comes first: it updates itself, and an old one cannot take sound."""
    if chosen := os.environ.get("MOCA_CODEX"):
        return chosen if os.access(chosen, os.X_OK) else None
    inside = (folder / "ChatGPT.app" / INSIDE for folder in (Path("/Applications"), Path.home() / "Applications"))
    return next((str(path) for path in inside if os.access(path, os.X_OK)), None) or find_codex()


def quiet(web=False):
    """What keeps everything else in Codex off, for this one run."""
    home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    try:
        connectors = re.findall(r'^\s*\[mcp_servers\.([\w-]+)\]', (home / "config.toml").read_text(), re.M)
    except (OSError, ValueError):
        connectors = []
    said = [f"mcp_servers.{name}.enabled=false" for name in connectors] + [f"features.{name}=false" for name in OFF]
    return [word for one in (*said, f'web_search="{"live" if web else "disabled"}"', "project_doc_max_bytes=0") for word in ("-c", one)]


class Line:
    """One conversation with Codex: questions go out numbered, and answers and news come back one per line."""

    def __init__(self, program, folder, web=False):
        clean = {name: value for name, value in environment().items() if name not in ("OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN")}
        try:
            self.child = subprocess.Popen([program, "app-server", *quiet(web)], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                                          text=True, cwd=folder, env=clean, start_new_session=True)
        except OSError:
            raise missing()
        self.news, self.last = queue.Queue(), 0
        threading.Thread(target=self.read, daemon=True).start()

    def read(self):
        for line in self.child.stdout:
            try:
                self.news.put(json.loads(line))
            except ValueError:
                pass
        self.news.put(None)

    def __enter__(self):
        return self

    def __exit__(self, *_):
        try:
            os.killpg(self.child.pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        try:
            self.child.wait(5)
        except subprocess.TimeoutExpired:
            self.child.kill()
        for end in (self.child.stdin, self.child.stdout):
            try:
                end.close()
            except OSError:
                pass

    def say(self, **words):
        try:
            self.child.stdin.write(json.dumps(words) + "\n")
            self.child.stdin.flush()
        except (OSError, ValueError):
            raise Failure("failed", "ChatGPT stopped answering. Open the ChatGPT app and try again.")

    def next(self, until):
        try:
            heard = self.news.get(timeout=max(0.1, until - time.monotonic()))
        except queue.Empty:
            raise Failure("timeout", "ChatGPT took too long. Try again.")
        if heard is None:
            raise Failure("failed", "ChatGPT stopped answering. Open the ChatGPT app and try again.")
        return heard

    def ask(self, method, seconds=30, **given):
        self.last += 1
        self.say(id=self.last, method=method, params=given)
        until = time.monotonic() + seconds
        while True:
            heard = self.next(until)
            if heard.get("id") == self.last and "method" not in heard:
                if "error" in heard:
                    raise explain({"message": str((heard["error"] or {}).get("message"))})
                return heard.get("result") or {}


def missing():
    return Failure("plan_missing", "To listen with your plan, install the ChatGPT app for Mac and sign in to it.")


def signed_out():
    return Failure("plan_sign_in", "ChatGPT is signed out on this Mac. Open the ChatGPT app, sign in, and try again.")


def deaf():
    return Failure("plan_deaf", "Your ChatGPT account cannot hear music yet. Update the ChatGPT app, or use your API key for now.")


def limit(limits):
    """The plan has nothing left until `until`, the latest of the windows that ran out."""
    windows = [window for name in ("primary", "secondary") if (window := limits.get(name)) and window.get("usedPercent", 0) >= 100]
    back = [window["resetsAt"] for window in windows if window.get("resetsAt")]
    return Failure("plan_limit", "Your ChatGPT plan reached its limit. Nothing was charged.", until=max(back, default=None))


def explain(error, did="listen"):
    """What went wrong with an answer, in words that say what to do."""
    kind, words = error.get("codexErrorInfo"), str(error.get("message") or "")
    kind = kind if isinstance(kind, str) else next(iter(kind or {}), "")
    low = words.lower()
    if kind == "usageLimitExceeded" or "usage limit" in low:
        return limit({})
    if kind == "unauthorized" or "not logged in" in low or "sign in again" in low:
        return signed_out()
    if "audio" in low and "support" in low or "unknown variant `localaudio`" in low or kind == "modelNotFound":
        return deaf()
    print(f"plan: {kind or 'error'}", file=sys.stderr, flush=True)   # the words may hold something of the artist's
    if kind in ("rateLimitExceeded", "serverOverloaded", "policyCapacityUnavailable"):
        return Failure("busy", "ChatGPT is busy right now. Try again in a few minutes.")
    if kind in ("httpConnectionFailed", "responseStreamConnectionFailed", "responseStreamDisconnected"):
        return Failure("offline", "OpenAI did not answer. Check the internet and try again.")
    return Failure("failed", f"Astra could not {did} right now. Try again.")


def usage(line):
    """How much of the plan is gone, in percent, and when the fullest window starts again. A Failure when nothing is left."""
    told = line.ask("account/rateLimits/read")
    limits = (told.get("rateLimitsByLimitId") or {}).get("codex") or told.get("rateLimits") or {}
    windows = [window for name in ("primary", "secondary") if (window := limits.get(name))]
    fullest = max(windows, key=lambda window: window.get("usedPercent", 0), default={})
    if told.get("ordinaryUsageAllowed") is False or limits.get("rateLimitReachedType") or fullest.get("usedPercent", 0) >= 100:
        raise limit(limits)
    return {"used": fullest.get("usedPercent"), "until": fullest.get("resetsAt")}


def opened(folder, web=False):
    """A line to a Codex that is signed in with ChatGPT and may listen, and what is left of the plan. With `web` it can also take tools of ours."""
    program = find()
    if not program:
        raise missing()
    line = Line(program, folder, web)
    try:
        line.ask("initialize", clientInfo={"name": "mocawave", "title": "Mocawave", "version": "1.6"}, **({"capabilities": {"experimentalApi": True}} if web else {}))
        line.say(method="initialized")
        account = line.ask("account/read").get("account") or {}
        if account.get("type") != "chatgpt":   # with a key Codex would charge by the token, which is not what was chosen
            raise signed_out()
        models, page = [], None
        while True:
            told = line.ask("model/list", includeHidden=True, **({"cursor": page} if page else {}))
            models += told.get("data") or []
            page = told.get("nextCursor")
            if not page:
                break
        if not any(ASTRA in (model.get("id"), model.get("model")) and "audio" in (model.get("inputModalities") or ()) for model in models):
            raise deaf()
        return line, usage(line)
    except BaseException:
        line.__exit__()
        raise


def look(_=None):
    """Whether the plan can listen now, without spending any of it."""
    with tempfile.TemporaryDirectory(prefix="mocawave-plan-") as folder:
        try:
            line, left = opened(folder)
            line.__exit__()
            return {"status": "ready", "message": None, **left}
        except Failure as problem:
            return {"status": problem.code, "message": str(problem), "used": None, "until": problem.until}


def hear(sound, instructions, text, schema, effort):
    """What Astra answers after hearing one MP3, on the plan. The file is gone when this ends."""
    with tempfile.TemporaryDirectory(prefix="mocawave-plan-") as folder:
        track = Path(folder, "track.mp3")
        track.write_bytes(sound)
        line, _ = opened(folder)
        with line:
            thread = line.ask("thread/start", model=ASTRA, ephemeral=True, sandbox="read-only", approvalPolicy="never", cwd=folder,
                              baseInstructions=instructions)["thread"]["id"]
            line.ask("turn/start", threadId=thread, effort=effort, outputSchema=schema,
                     input=[{"type": "localAudio", "path": str(track)}, {"type": "text", "text": text}])
            until, said = time.monotonic() + 300, None
            while True:
                news = line.next(until)
                given = news.get("params") or {}
                item = given.get("item") or {}
                if news.get("method") == "item/completed" and item.get("type") == "agentMessage":
                    said = item.get("text")
                elif news.get("method") == "turn/completed":
                    turn = given.get("turn") or {}
                    if turn.get("status") == "completed" and said:
                        return json.loads(said)
                    problem = explain(turn.get("error") or {})
                    if problem.code == "plan_limit" and not problem.until:
                        usage(line)   # raises the same, with the time it comes back
                    raise problem


def search(instructions, text, schema, effort, tools, use, news, gone, hurry, seconds=300):
    """What Astra answers after searching the web and using our `tools`, on the plan. `use(name, given)` answers one of them, `news(over, item)`
    is told of each thing it does, and `gone()` says when nobody waits any more: then it stops, and so does what it spends. `hurry` is after
    how many seconds it should finish, and the words that ask for it."""
    with tempfile.TemporaryDirectory(prefix="mocawave-plan-") as folder:
        line, _ = opened(folder, web=True)
        with line:
            thread = line.ask("thread/start", model=ASTRA, ephemeral=True, sandbox="read-only", approvalPolicy="never", cwd=folder,
                              baseInstructions=instructions, dynamicTools=tools)["thread"]["id"]
            line.say(id="turn", method="turn/start", params={"threadId": thread, "effort": effort, "outputSchema": schema, "input": [{"type": "text", "text": text}]})
            now = time.monotonic()
            until, late, turn, said = now + seconds, now + hurry[0], None, None
            while True:
                if turn and time.monotonic() > late:
                    line.say(id="hurry", method="turn/steer", params={"threadId": thread, "expectedTurnId": turn, "input": [{"type": "text", "text": hurry[1]}]})
                    late = until
                if gone():
                    raise Failure("gone", "Nobody waits for this any more.")
                if time.monotonic() > until:
                    raise Failure("timeout", "ChatGPT took too long. Try again.")
                try:
                    heard = line.news.get(timeout=1)
                except queue.Empty:
                    continue
                if heard is None:
                    raise Failure("failed", "ChatGPT stopped answering. Open the ChatGPT app and try again.")
                method, given = heard.get("method"), heard.get("params") or {}
                if heard.get("id") == "turn" and "error" in heard:
                    raise explain({"message": str((heard["error"] or {}).get("message"))}, "search")
                if method == "turn/started":
                    turn = (given.get("turn") or {}).get("id")
                elif method == "item/tool/call":
                    told, good = use(given.get("tool"), given.get("arguments") or {})
                    line.say(id=heard["id"], result={"success": good, "contentItems": [{"type": "inputText", "text": told}]})
                elif method and "id" in heard:     # it asks for something that was never offered
                    line.say(id=heard["id"], error={"code": -32601, "message": "Not available."})
                elif method in ("item/started", "item/completed"):
                    item = given.get("item") or {}
                    news(method == "item/completed", item)
                    if method == "item/completed" and item.get("type") == "agentMessage":
                        said = item.get("text")
                elif method == "turn/completed":
                    done = given.get("turn") or {}
                    if done.get("status") == "completed" and said:
                        return json.loads(said)
                    problem = explain(done.get("error") or {}, "search")
                    if problem.code == "plan_limit" and not problem.until:
                        usage(line)
                    raise problem
