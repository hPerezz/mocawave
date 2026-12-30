#!/usr/bin/env python3
"""Moca: the agent that builds and changes live sets inside Mocawave.

Run with `python3 api/server.py`. It answers only on 127.0.0.1 and uses the Claude Code sign-in of
this Mac, with every built-in tool turned off. Claude only gets the tools below, and Mocawave itself runs
them: a request streams events to the app, and the app posts each tool's result back.

    POST /chat              {"message", "conversation", "context"} -> one JSON event per line:
                            {"type": "tool", "call", "name", "input"} | {"type": "block"} |
                            {"type": "text", "text"} | {"type": "done"} | {"type": "error", "error", "message"}
    POST /result/<call>     {"text", "error"}
    POST /tags              {"tracks", "vocabulary"} -> {"tracks": [{"id", "genres", "moods", "moments", "sounds"}]}
    POST /folders           {"tracks"} -> {"folders": [{"name", "why", "tracks"}]}
    POST /listen            {"tracks": [{"id", "path", "title", "artist", ...}], "vocabulary"} -> {"tracks": [{"id",
                            "traits", "about", "vocals", "genres", "moods", "moments", "sounds"}], "unheard": [ids],
                            "sounds": {id: measurements}, "problem": what stopped it halfway, or null}
    POST /plan              {} -> {"status": "ready" or what is wrong, "message", "used": percent, "until"}, the ChatGPT plan. Spends none
    POST /measure           {"tracks": [{"id", "path"}]} -> {"sounds": {id: measurements}}, made here and sent to nobody
    POST /waves             {"tracks": [paths], "version", "cloud"} -> {"waves": {path: {"bars", "low", "mid", "high"}}}, the
                            small waves of the lists the cloud already has
    POST /rekordbox         {} -> {"playlists": [{"id", "parent", "name", "folder", "smart", "tracks": [ids]}], "tracks": {id:
                            {"path", "title", "artist", "seconds", "bpm", "key", "exists"}}}, read from a copy and sent to nobody
    POST /cloud/enter       {"email", "password"} -> the state, or why not. The password is used once and never kept
    POST /cloud/join        {"email", "name", "password", "invite"} -> a new account, signed in, or why not
    POST /cloud/invite      {} -> {"code"}, from whoever may invite
    POST /cloud/leave       {} -> the state
    POST /cloud/look        {"root", "files": {name: [size, changed]}} -> {"want": [names]}, the app's own files to hand over
    POST /cloud/playlists   {} -> {"playlists": [{"id", "name", "tracks": [paths], "changed", "gone", "folder"}]}, the ones made in Mocawave
    POST /cloud/file/<name> the bytes of one of them
    POST /cloud/send        {} -> the state; the copy goes on in the background, see cloud.py
    POST /discover/find     {"tracks": [{"path", "artist", "title", "genres", "stars"}], "look", "new_artists", "wishlist", "alike", "page", "skip"} -> {"known", "found": [...], "next"}, new music, see discover.py
    POST /discover/direct   the same and "name", "one", "again", "language", or {"versions": {"artist", "title", "style", "web", "language"}} -> one JSON event per line: {"type": "step", "step", "words"} |
                            {"type": "done", "idea", "found"} | {"type": "error", "error", "message", "until"}. Astra searches, see direct.py
    POST /discover/shop     {"tracks": [{"id"} or {"artist", "title"}]} -> {"tracks": [{"state", "link", "preview", "art", "genre", "genres", ...}]}, asked of Apple, with our own genres
    POST /discover/answer   {"tracks": [{"id" or "artist" and "title", "answer", "reason", "link", "lists", "out_of"}]} -> {"saved": [bool]}
    POST /discover/kept     {} -> {"kept": [{"artist", "title", "link", "lists", "have"}]}, the wishlist and the lists the person made
    POST /discover/list     {"list", "new_name"} -> {"tracks": n}, a new name for a list, or none to undo it
    GET  /stems?path=       what somebody already made of this audio: {"status": "ready", "key", "manifest"} or "unknown"
    GET  /midi?path=&bpm=   the same for MIDI; without bpm, the older kind
    GET  /stems/file?key=&name=  and  /midi/file?key=&name=   one of its files, straight from the cloud
    POST /mcp/<secret>      Claude's side of the same tools (MCP over HTTP)

Sent to Claude: the artist's words and, for the tracks it looks at, title, artist, tags, tempo, key, energy,
length, what listen.py measured in the sound and the name of the folder they are in. Never audio, never full file paths.

Two ears for /listen, and either is enough. Without a key, listen.py measures the sound on this Mac and Claude writes the notes. With
OPENAI_API_KEY in the .env file at the top of this repo (never committed, never printed), GPT-6.3 Astra hears the whole
track: the audio goes to OpenAI inside the request, with the same measurements when there are any, and is not stored there as a file.
On the artist's ChatGPT plan the same goes through the Codex of this Mac, see plan.py. There Astra also looks for new music when it is
asked to: it gets the names of published tracks with their notes, stars and comments, and searches the web with its own words.
"""
import json, queue, re, select, shutil, subprocess, sys, tempfile, threading, time, urllib.error, urllib.parse, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.path[:0] = [str(Path(__file__).resolve().parent), str(Path(__file__).resolve().parents[1])]
import chats  # noqa: E402
import desk  # noqa: E402
import direct  # noqa: E402
import discover  # noqa: E402
import plan  # noqa: E402
import protocol  # noqa: E402
from chat import Turn  # noqa: E402
from claude import Failure, environment, find_claude  # noqa: E402
from cloud import Problem as CloudProblem  # noqa: E402
from config.settings import (ASTRA, ASTRA_URL, KEY_NAMES, LISTENERS, MAX_BODY, MODEL, PORT, READER, TIMEOUT, astra_key, director, listener,  # noqa: E402
                             save, spare_key)
from listening import CLOUD, astra_way, find_ffmpeg, folders, has_ears, listen, measure, parts, sections, tags, waves  # noqa: E402
from prompts import PROMPT  # noqa: E402
from tools import CHAT_TOOLS, FROM_CLOUD, INSTRUCTIONS, OUTSIDE  # noqa: E402



def state():
    return {"ok": True, "claude": find_claude() is not None, "ears": has_ears(), "ffmpeg": find_ffmpeg() is not None,
            "key": astra_key() is not None, "listener": listener(), "astra": astra_way() is not None, "spare": spare_key() is not None, "director": director(),
            "cloud": CLOUD.state(), "chats": chats.state()}


def settings(body):
    """Changes who listens, the OpenAI key, or what happens when the ChatGPT plan runs out. The key is tried first, which is free, and never sent back."""
    chosen, key = body.get("listener"), body.get("key")
    if chosen is not None and chosen not in LISTENERS:
        raise Failure("bad_request", "Moca does not know this model.")
    if key is not None:
        key = str(key).strip()
        if key and not re.fullmatch(r"[\x21-\x7e]{8,400}", key):
            raise Failure("key", "This does not look like an OpenAI key.")
        if key:
            call = urllib.request.Request(ASTRA_URL.rsplit("/", 1)[0] + "/models/" + ASTRA, headers={"Authorization": "Bearer " + key})
            try:
                urllib.request.urlopen(call, timeout=20).close()
            except urllib.error.HTTPError as error:
                if error.code == 401:
                    raise Failure("key", "OpenAI refused this key. Copy it again and check that it is still active.")
                if error.code == 404:
                    raise Failure("key", f"This OpenAI account cannot use {ASTRA} yet.")
                # 403: a key limited to answers cannot look models up. Listening tells if it works.
            except (urllib.error.URLError, TimeoutError):
                raise Failure("offline", "OpenAI did not answer, so the key was not saved. Check the internet and try again.")
        save(KEY_NAMES[0], key, *KEY_NAMES[1:])
    if chosen is not None:
        save("MOCA_LISTENER", chosen)
    if isinstance(body.get("spare"), bool):
        save("MOCA_PLAN_SPARE", "key" if body["spare"] else "")
    if isinstance(body.get("director"), bool):
        save("MOCA_DIRECTOR", "" if body["director"] else "off")
    return state()


reading = threading.Lock()


def rekordbox(_):
    """The playlists of the rekordbox on this Mac. rekordbox.py reads a copy, so rekordbox may stay open."""
    python = READER / ".venv/bin/python"
    if not python.exists():
        raise Failure("no_reader", "To read rekordbox, run zsh scripts/setup-rekordbox.zsh in Terminal, once.")
    with reading:
        try:
            done = subprocess.run([str(python), "-B", str(Path(__file__).with_name("rekordbox.py"))], text=True, timeout=60,
                                  env=environment(), stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        except subprocess.TimeoutExpired:
            raise Failure("timeout", "rekordbox took too long to read. Try again.")
    try:
        found = json.loads(done.stdout)
    except ValueError:
        # Only the kind of error: the rest could name the artist's files.
        print("rekordbox: " + (done.stderr.strip().splitlines() or ["no answer"])[-1].split(":")[0], file=sys.stderr, flush=True)
        raise Failure("unreadable", "Mocawave could not read this version of rekordbox.")
    if found.get("error"):
        raise Failure("no_rekordbox", "There is no rekordbox 6 or 7 library on this Mac.")
    return found


def export_destination(body, emit=None):
    python = READER / ".venv/bin/python"
    if not python.exists():
        raise Failure("no_reader", "To read rekordbox, run zsh scripts/setup-rekordbox.zsh in Terminal, once.")
    command = [str(python), "-B", str(Path(__file__).with_name("rekordbox_mcp.py"))]
    if emit:
        command.append("--progress")
    result = None
    with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                          text=True, env=environment()) as process:
        with process.stdin:
            json.dump(["app_export", body], process.stdin)
        for line in process.stdout:
            event = json.loads(line)
            if "phase" in event:
                if emit:
                    emit(event)
            else:
                result = event
    if process.returncode or not result:
        raise Failure("failed", "Export not verified. Check the destination before retrying.")
    if result.get("error"):
        raise Failure("export", result["error"])
    return result


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *_):
        pass

    def reply(self, status, body=None):
        data = b"" if body is None else json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def trusted(self):
        """Only the app and its own Claude: a web page cannot send this header without a preflight, never granted."""
        return (self.headers.get("Host") in (f"127.0.0.1:{PORT}", f"localhost:{PORT}")
                and not self.headers.get("Origin") and self.headers.get("X-Mocawave") == "1")

    def gone(self):
        try:
            readable, _, _ = select.select([self.connection], [], [], 0)
            return bool(readable) and self.connection.recv(1, 2) == b""  # 2 = MSG_PEEK
        except OSError:
            return True

    def do_GET(self):
        if not self.trusted():
            return self.reply(403, {"error": "forbidden", "message": "Only Mocawave can use this."})
        url = urllib.parse.urlparse(self.path)
        if url.path.split("/")[1] in ("stems", "midi"):
            return self.made(url.path[1:], dict(urllib.parse.parse_qsl(url.query)))
        if self.path == "/app":
            return self.app()
        if self.path != "/":
            return self.reply(405)
        self.reply(200, state())

    def app(self):
        """Mocawave waits here for what other chats ask of it. The last copy of the app to come is the one that answers."""
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        with desk.sitting() as seat:
            try:
                for event in seat.asked(self.gone):
                    self.wfile.write(json.dumps(event, ensure_ascii=False).encode() + b"\n")
                    self.wfile.flush()
            except OSError:   # the app went away
                pass

    def made(self, route, asked):
        """Stems and MIDI from the cloud, in the words of the programs that make them."""
        kind, _, file = route.partition("/")
        try:
            if not file:
                found = CLOUD.ready(kind, asked.get("path", ""), float(asked["bpm"]) if asked.get("bpm") else None)
                if found["status"] == "ready":
                    print(f"cloud: {kind} found", flush=True)
                return self.reply(200 if found["status"] == "ready" else 404, found)
            if file != "file":
                return self.reply(404, {"status": "unknown"})
            answer, size = CLOUD.piece(kind, asked.get("key", ""), asked.get("name", ""))
        except CloudProblem as problem:
            return self.reply(404 if problem.code == "not_found" else 502, {"error": problem.code, "message": str(problem)})
        except ValueError:
            return self.reply(400, {"error": "bad_request", "message": "The request is not valid."})
        self.close_connection = True
        with answer:
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(size))
            self.send_header("Connection", "close")
            self.end_headers()
            try:
                shutil.copyfileobj(answer, self.wfile, 1 << 18)
            except OSError:   # the app went away, or the internet did: the app sees a file that is not whole
                pass

    def do_POST(self):
        if not self.trusted():
            return self.reply(403, {"error": "forbidden", "message": "Only Mocawave can use this."})
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if self.path.startswith("/cloud/file/"):
                CLOUD.take(urllib.parse.unquote(self.path[len("/cloud/file/"):]), self.rfile, size)
                return self.reply(200, {"ok": True})
            if not 0 < size <= MAX_BODY:
                return self.reply(413, {"error": "too_big", "message": "This request is too big."})
            body = json.loads(self.rfile.read(size))
            route, _, key = self.path[1:].partition("/")
            if route == "rekordbox" and key == "export":
                if self.headers.get("Accept") == "application/x-ndjson":
                    return self.export_stream(body)
                try:
                    self.reply(200, export_destination(body))
                except Failure as failure:
                    self.reply(422, failure.told())
            elif route == "chat" and not key:
                self.chat(body)
            elif route in ("tags", "folders", "listen", "measure", "parts", "sections", "waves", "settings", "chats", "rekordbox", "plan") and not key:
                started = time.monotonic()
                try:
                    self.reply(200, {"tags": tags, "folders": folders, "listen": listen, "measure": measure, "parts": parts, "sections": sections, "waves": waves, "settings": settings, "chats": chats.change, "rekordbox": rekordbox, "plan": plan.look}[route](body))
                except Failure as failure:
                    self.reply(502, failure.told())
                print(f"{route}: {len(body.get('tracks') or [])} tracks, {time.monotonic() - started:.1f}s", flush=True)
            elif route == "cloud" and key in ("enter", "join", "invite", "leave", "look", "playlists", "send"):
                self.reply(200, {"enter": lambda: CLOUD.enter(body.get("email", ""), body.get("password", "")), "leave": CLOUD.leave, "invite": CLOUD.invite,
                                 "join": lambda: CLOUD.join(body.get("email", ""), body.get("name", ""), body.get("password", ""), body.get("invite", "")),
                                 "look": lambda: CLOUD.look(body["root"], body["files"]), "playlists": CLOUD.playlists, "send": CLOUD.send}[key]())
            elif route == "discover" and key == "direct":
                self.direct(body)
            elif route == "discover" and key in discover.APP:
                self.reply(200, discover.screen(key, body, CLOUD))
            elif route == "result" and key in Turn.waiting:
                Turn.waiting[key].put({"text": str(body.get("text", "")), "error": bool(body.get("error"))})
                self.reply(200, {"ok": True})
            elif route == "mcp" and key in Turn.live:
                turn = Turn.live[key]
                self.mcp(CHAT_TOOLS, lambda name, given: discover.run(name, given, CLOUD) if name in FROM_CLOUD else turn.call(name, given), body)
            elif route == "mcp" and not key:
                self.mcp(OUTSIDE, lambda name, given: discover.run(name, given, CLOUD) if name in FROM_CLOUD else desk.run(name, given, state), body, INSTRUCTIONS)
            else:
                self.reply(404, {"error": "not_found", "message": "Nothing is waiting for this."})
        except CloudProblem as problem:
            self.close_connection = True
            self.reply(502, {"error": problem.code, "message": str(problem)})
        except ValueError:
            self.reply(400, {"error": "bad_request", "message": "The request is not valid JSON."})
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True
        except Exception as error:
            print(f"{self.path.split('/')[1]}: {type(error).__name__}: {error}", file=sys.stderr, flush=True)
            self.reply(500, {"error": "failed", "message": "Moca hit a problem. Try again."})

    def mcp(self, tools, call, body, instructions=None):
        self.reply(*protocol.answer(body, tools, call, self.headers, instructions))

    def export_stream(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        connected = True

        def send(event):
            nonlocal connected
            if connected:
                try:
                    self.wfile.write(json.dumps(event).encode() + b"\n")
                    self.wfile.flush()
                except OSError:
                    # Keep draining the reader so a closed window cannot interrupt a save.
                    connected = False

        try:
            send(export_destination(body, send))
        except Failure as failure:
            send(failure.told())
        except Exception:
            send({"error": "failed", "message": "Export not verified. Check the destination before retrying."})

    def direct(self, body):
        """Astra looks for new music and says what it is doing. It stops when the app goes away."""
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        started = time.monotonic()

        def send(event):
            self.wfile.write(json.dumps(event, ensure_ascii=False).encode() + b"\n")
            self.wfile.flush()

        try:
            send({"type": "done", **direct.direct(body, CLOUD, lambda step, words="": send({"type": "step", "step": step, "words": words}), self.gone)})
        except (Failure, CloudProblem) as problem:
            send({"type": "error", "error": problem.code, "message": str(problem), "until": getattr(problem, "until", None)})
        except (BrokenPipeError, ConnectionResetError):
            pass
        except Exception as error:
            print(f"direct: {type(error).__name__}", file=sys.stderr, flush=True)
            send({"type": "error", "error": "failed", "message": "Moca hit a problem. Try again."})
        print(f"direct: {time.monotonic() - started:.1f}s", flush=True)

    def chat(self, body):
        message = str(body.get("message") or "").strip()
        if not message:
            return self.reply(400, {"error": "bad_request", "message": "There is nothing to answer."})
        self.send_response(200)
        self.send_header("Content-Type", "application/x-ndjson; charset=utf-8")
        self.send_header("Connection", "close")
        self.end_headers()
        self.close_connection = True
        started, calls = time.monotonic(), 0
        turn, child = Turn(), None
        Turn.live[turn.secret] = turn

        def send(event):
            self.wfile.write(json.dumps(event, ensure_ascii=False).encode() + b"\n")
            self.wfile.flush()

        try:
            claude = find_claude()
            if not claude:
                return send({"type": "error", "error": "no_claude", "message": "Claude Code is not installed on this Mac."})
            with tempfile.TemporaryDirectory(prefix="mocawave-set-") as folder:
                config = Path(folder) / "tools.json"
                config.touch(mode=0o600)
                config.write_text(json.dumps({"mcpServers": {"set": {
                    "type": "http", "url": f"http://127.0.0.1:{PORT}/mcp/{turn.secret}", "headers": {"X-Mocawave": "1"}}}}))
                command = [claude, "-p", "--model", MODEL, "--effort", "medium", "--output-format", "stream-json", "--verbose",
                           "--include-partial-messages", "--system-prompt", PROMPT, "--tools", "", "--restricted",
                           "--mcp-config", str(config), "--strict-mcp-config", "--allowedTools", "mcp__set",
                           "--no-session-persistence"]
                child = subprocess.Popen(command, cwd=folder, env=environment(), text=True, stdin=subprocess.PIPE,
                                         stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
                threading.Thread(target=turn.read, args=(child,), daemon=True).start()
                prompt = json.dumps({"conversation so far": body.get("conversation") or [],
                                     "on screen": str(body.get("context") or "")}, ensure_ascii=False)
                child.stdin.write(prompt + "\n\nThe artist says now:\n" + message)
                child.stdin.close()
                while True:
                    try:
                        event = turn.events.get(timeout=0.5)
                    except queue.Empty:
                        if self.gone():
                            return
                        if time.monotonic() - started > TIMEOUT:
                            return send({"type": "error", "error": "timeout", "message": "Moca took too long. Try again."})
                        continue
                    calls += event["type"] == "tool"
                    send(event)
                    if event["type"] in ("done", "error"):
                        return
        except OSError as error:
            if not isinstance(error, (BrokenPipeError, ConnectionResetError)):
                print(error, file=sys.stderr, flush=True)
        finally:
            turn.over = True
            Turn.live.pop(turn.secret, None)
            if child and child.poll() is None:
                child.kill()
            print(f"chat: {calls} tools, {time.monotonic() - started:.1f}s", flush=True)


if __name__ == "__main__":
    print(f"Moca is listening on 127.0.0.1:{PORT}", flush=True)
    try:
        ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
    except KeyboardInterrupt:
        pass
