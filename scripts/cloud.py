"""Moca's copy of the library in the cloud: sets, tags, analyses, and the MIDI and stems made from each track.

The app hands over its own files, because macOS keeps other programs out of its folder. They wait in a private folder
on this Mac, become the tables of supabase/migrations with cloud_bundle.py, and only what changed is sent, as the
person who signed in: the rules of the database decide what that person can see and write. The music files themselves
never leave the Mac, and nothing is ever deleted up there.

    MOCAWAVE_CLOUD_URL and MOCAWAVE_CLOUD_KEY (the publishable one) in the .env file say which project it is.
"""
import hashlib, json, mimetypes, os, re, shutil, sys, threading, time, urllib.error, urllib.parse, urllib.request
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from audio_id import track_id  # noqa: E402
from cloud_bundle import gather, known  # noqa: E402

BUCKET = "mocawave"
BIGGEST = 157_286_400   # what the bucket takes in one file
KEYS = {"tracks": "id", "analyses": "track_id,kind,recipe,result", "track_files": "owner,path", "track_tags": "owner,track_id", "stems": "owner,folder",
        "midi": "owner,folder", "sets": "owner,id", "set_tracks": "owner,set_id,benched,position", "folders": "owner,id"}
SHARED = {"tracks": "id", "analyses": "track_id,kind,recipe"}   # for everybody: what somebody else already has like this is not sent again
DATED = ("track_tags", "sets", "folders")


class Problem(Exception):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def write(path, value):
    draft = path.with_name(path.name + ".new")
    draft.unlink(missing_ok=True)
    with os.fdopen(os.open(draft, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w", encoding="utf-8") as file:
        json.dump(value, file, ensure_ascii=False)
    draft.replace(path)


def read(path, fallback):
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return fallback


def mark(value):
    return hashlib.sha1(json.dumps(value, sort_keys=True, ensure_ascii=False).encode()).hexdigest()


def safe(name):
    """Storage refuses some characters, and the samples are named after notes: D#2 becomes Ds2."""
    return re.sub(r"[^\w/!\-.*'() &$@=;:+,?]", "_", name.replace("#", "s"), flags=re.ASCII)


class Cloud:
    def __init__(self, folder, setting, stems=(), midi=()):
        self.folder, self.setting, self.stems, self.midi = Path(folder), setting, [str(p) for p in stems], [str(p) for p in midi]
        self.copy = self.folder / "library"
        self.lock = threading.RLock()       # the session and the files of the copy
        self.busy, self.done, self.total, self.problem = False, 0, 0, None

    # What it knows

    def session(self):
        return read(self.folder / "session.json", None)

    def memory(self, user):
        return read(self.folder / f"sent-{user}.json", {})

    def state(self):
        session = self.session()
        return {"ready": bool(self.setting("MOCAWAVE_CLOUD_URL") and self.setting("MOCAWAVE_CLOUD_KEY")), "email": session and session["email"],
                "busy": self.busy, "done": self.done, "total": self.total, "problem": self.problem,
                "last": self.memory(session["user"]).get("last") if session else None}

    # Talking to the project

    def call(self, path, body=None, method=None, token=None, headers=(), size=None, timeout=60):
        url, key = self.setting("MOCAWAVE_CLOUD_URL"), self.setting("MOCAWAVE_CLOUD_KEY")
        if not url or not key:
            raise Problem("not_ready", "This copy of Mocawave does not know its cloud yet.")
        data = body if size is not None or body is None else json.dumps(body, ensure_ascii=False).encode()
        call = urllib.request.Request(url.rstrip("/") + path, data=data, method=method or ("GET" if body is None else "POST"),
                                      headers={"apikey": key, "Content-Type": "application/json", "User-Agent": "Mocawave", **dict(headers)})
        if token:
            call.add_header("Authorization", "Bearer " + token)
        if size is not None:
            call.add_header("Content-Length", str(size))
        try:
            with urllib.request.urlopen(call, timeout=timeout) as answer:
                return json.loads(answer.read() or b"null")
        except urllib.error.HTTPError as error:
            told = error.read()[:600].decode(errors="replace")
            error.close()
            raise Refused(error.code, told) from None
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            raise Problem("offline", "The cloud did not answer. Check the internet; Mocawave tries again on its own.") from None

    def keep(self, answer):
        with self.lock:
            session = {"email": answer["user"]["email"], "user": answer["user"]["id"], "token": answer["access_token"],
                       "refresh": answer["refresh_token"], "until": time.time() + answer.get("expires_in", 3600)}
            self.folder.mkdir(parents=True, exist_ok=True, mode=0o700)
            write(self.folder / "session.json", session)
            return session

    def token(self, fresh=False):
        with self.lock:
            session = self.session()
            if not session:
                raise Problem("signed_out", "Sign in to use the cloud.")
            if fresh or session["until"] < time.time() + 120:
                try:
                    session = self.keep(self.call("/auth/v1/token?grant_type=refresh_token", {"refresh_token": session["refresh"]}))
                except Refused as refused:
                    if refused.status in (400, 401, 403):
                        (self.folder / "session.json").unlink(missing_ok=True)
                        raise Problem("signed_out", "The sign-in ended. Sign in again to keep the cloud up to date.") from None
                    raise
            return session["token"]

    def ask(self, path, make=lambda: None, **options):
        """As the person signed in. `make` gives the body, and gives it again if the sign-in had to be renewed."""
        for again in (False, True):
            try:
                return self.call(path, make(), token=self.token(fresh=again), **options)
            except Refused as refused:
                if refused.status != 401 and "jwt expired" not in refused.told.lower() or again:
                    raise

    # Signing in and out

    def enter(self, email, password):
        try:
            self.keep(self.call("/auth/v1/token?grant_type=password", {"email": str(email).strip(), "password": str(password)}))
        except Refused as refused:
            if refused.status == 429:
                raise Problem("wait", "Too many tries. Wait a minute and try again.") from None
            raise Problem("wrong", "The email or the password is wrong.") from None
        try:
            welcome = self.ask("/rest/v1/rpc/is_member", dict, headers={"Content-Profile": "mocawave"})
        except Problem:
            self.leave()
            raise
        if welcome is not True:
            self.leave()
            raise Problem("not_listed", "This account is not on the Mocawave list yet.")
        self.problem = None
        return self.state()

    def leave(self):
        """Forgets the person. What is in the cloud stays there."""
        try:
            self.call("/auth/v1/logout?scope=local", {}, token=self.token())
        except Problem:
            pass
        with self.lock:
            (self.folder / "session.json").unlink(missing_ok=True)
            self.problem = None
        return self.state()

    # The app's own files

    def place(self, name):
        path = (self.copy / name).resolve()
        if not path.is_relative_to(self.copy.resolve()) or path == self.copy.resolve():
            raise Problem("bad_request", "This file name is not valid.")
        return path

    def look(self, root, files):
        """`files` is everything the app has: name -> [size, changed]. Answers with the ones to hand over."""
        with self.lock:
            session = self.session()
            if not session:
                raise Problem("signed_out", "Sign in to use the cloud.")
            if self.busy:
                return {"want": []}
            self.copy.mkdir(parents=True, exist_ok=True, mode=0o700)
            have, sent = read(self.folder / "copy.json", {}).get("have", {}), self.memory(session["user"]).get("files", {})
            for name in have.keys() - files.keys():
                self.place(name).unlink(missing_ok=True)
                del have[name]
            write(self.folder / "copy.json", {"root": str(root), "files": files, "have": have})
            want = []
            for name, stamp in files.items():
                if self.heavy(name):   # sound goes straight through and is not kept twice
                    missing = sent.get(self.copied(root, name)) != stamp[0] and not self.place(name).is_file()
                else:
                    missing = have.get(name) != stamp or not self.place(name).is_file()
                if missing:
                    want.append(name)
            return {"want": want}

    @staticmethod
    def heavy(name):
        return "/stems/" in name and not name.endswith(".json")

    @staticmethod
    def copied(root, name):
        return f"{root}/{name}"

    def take(self, name, stream, size):
        if name not in read(self.folder / "copy.json", {}).get("files", {}):
            raise Problem("bad_request", "Moca did not ask for this file.")
        if self.busy:
            raise Problem("busy", "A copy is already running.")
        path = self.place(name)
        path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        draft = path.with_name(path.name + ".part")
        with open(draft, "wb") as file:
            left = size
            while left > 0 and (piece := stream.read(min(left, 1 << 20))):
                file.write(piece)
                left -= len(piece)
        if left:
            draft.unlink()
            raise Problem("cut", "The file did not arrive whole.")
        with self.lock:
            draft.replace(path)
            copy = read(self.folder / "copy.json", {})
            copy.setdefault("have", {})[name] = copy.get("files", {}).get(name)
            write(self.folder / "copy.json", copy)

    # Sending

    def send(self):
        """Starts in the background. Asking again while it runs changes nothing."""
        with self.lock:
            if not self.session():
                raise Problem("signed_out", "Sign in to use the cloud.")
            if not self.busy:
                self.busy, self.done, self.total = True, 0, 0
                threading.Thread(target=self.run, daemon=True).start()
        return self.state()

    def run(self):
        started = time.monotonic()
        try:
            rows, files = self.once()
            self.problem = None
            print(f"cloud: {rows} rows, {files} files, {time.monotonic() - started:.1f}s", flush=True)
        except Problem as problem:
            self.problem = str(problem)
            print(f"cloud: {problem.code} {getattr(problem, 'status', '')} {getattr(problem, 'told', '')[:200]}", flush=True)
        except Exception as error:
            self.problem = "The copy to the cloud stopped before the end. Mocawave tries again on its own."
            print(f"cloud: {type(error).__name__}: {error}", file=sys.stderr, flush=True)
        finally:
            self.busy = False

    def once(self):
        user = self.session()["user"]
        memory, copy = self.memory(user), read(self.folder / "copy.json", {})
        rows_sent, files_sent = memory.setdefault("rows", {}), memory.setdefault("files", {})
        keep = lambda: write(self.folder / f"sent-{user}.json", memory)
        ids = read(self.folder / "ids.json", {})
        # `library` stands for the app's own Library folder, which is what it calls root.
        tables, _ = gather(str(self.copy), [f"{self.copy}/Application Support/mocawave/stems", *self.stems], self.midi, ids, copy.get("root"), copy.get("files"))
        write(self.folder / "ids.json", ids)

        changed = {}
        for name, rows in tables.items():
            known = rows_sent.setdefault(name, {})
            keyed = {"|".join(str(r[k]) for k in KEYS[name].split(",") if k != "owner"): r for r in rows}
            changed[name] = {k: r for k, r in keyed.items() if known.get(k) != mark(r)}
        uploads = [(kind, row, *item) for kind in ("midi", "stems") for row in tables.get(kind, []) for item in self.pieces(kind, row, user, copy.get("root", ""))
                   if files_sent.get(item[0]) != item[2]]
        self.total = sum(map(len, changed.values())) + len(uploads)

        count = self.total - len(uploads)
        for name in KEYS:   # tracks and sets come before what points at them
            waiting = list(changed.get(name, {}).items())
            while waiting:
                batch, size = [], 0
                while waiting and size < 600_000 and len(batch) < 100:
                    batch.append(waiting.pop(0))
                    size += len(json.dumps(batch[-1][1], ensure_ascii=False))
                self.put(name, [r for _, r in batch], user)
                rows_sent[name].update({k: mark(r) for k, r in batch})
                self.done += len(batch)
            if name == "set_tracks":
                self.trim(tables.get("sets", []), tables.get(name, []), changed.get("sets", {}))
            keep()

        listed = {}
        for kind, row, source, path, size in uploads:
            folder = self.address(kind, row, user)
            if folder not in listed:
                listed[folder] = self.listing(folder)
            target = f"{folder}/{safe(self.inside(source, row))}"
            if listed[folder].get(target) != size:
                if path is None:
                    continue   # still with the app: it is handed over next time
                self.upload(path, target, size)
            files_sent[source] = size
            if path and Path(path).is_relative_to(self.copy.resolve()) and self.heavy(source):
                Path(path).unlink(missing_ok=True)
            self.done += 1
            keep()

        whole = memory.setdefault("whole", {})
        for kind in ("midi", "stems"):
            for row in tables.get(kind, []):
                folder = self.address(kind, row, user)
                pieces = self.pieces(kind, row, user, copy.get("root", ""))
                if pieces and whole.get(row["folder"]) != folder and all(files_sent.get(p[0]) == p[2] for p in pieces):
                    self.ask(f"/rest/v1/{kind}?owner=eq.{user}&folder=eq.{urllib.parse.quote(row['folder'], safe='')}", lambda: {"cloud_folder": folder},
                             method="PATCH", headers={"Content-Profile": "mocawave", "Prefer": "return=minimal"})
                    whole[row["folder"]] = folder
        memory["last"] = time.time()
        keep()
        return count, len(uploads)

    def address(self, kind, row, user):
        return f"{user}/{kind}/{row['track_id']}/{os.path.basename(row['folder'])}"

    @staticmethod
    def inside(source, row):
        return source[len(os.path.expanduser(row["folder"])) + 1:]

    def pieces(self, kind, row, user, root):
        """The files of one folder: where it really is, where it can be read (None while only the app has it), and its size."""
        folder = os.path.expanduser(row["folder"])
        if root and folder.startswith(root + "/"):
            found = []
            for name, (size, _) in read(self.folder / "copy.json", {}).get("files", {}).items():
                source = self.copied(root, name)
                if source.startswith(folder + "/"):
                    path = self.place(name)
                    found.append((source, str(path) if path.is_file() else None, size))
        else:
            found = [(p, p, os.path.getsize(p)) for base, _, names in os.walk(folder) for n in sorted(names) if not n.startswith(".") for p in [f"{base}/{n}"]]
        return [f for f in found if not f[0].endswith(".log") and f[2] <= BIGGEST]

    def put(self, name, rows, user):
        if name in SHARED:
            same = SHARED[name].split(",")
            only = "".join(f"&{k}=in.({self.some({r[k] for r in rows})})" for k in same)
            others = self.ask(f"/rest/v1/{name}?select={SHARED[name]}&added_by=neq.{user}{only}", headers={"Accept-Profile": "mocawave"})
            taken = {tuple(o[k] for k in same) for o in others}
            rows = [r for r in rows if tuple(r[k] for k in same) not in taken]
        if not rows:
            return
        extra = {"added_by" if name in SHARED else "owner": user}
        if name in DATED:
            extra["updated_at"] = datetime.now(timezone.utc).isoformat()
        self.ask(f"/rest/v1/{name}?on_conflict={KEYS[name]}", lambda: [{**r, **extra} for r in rows],
                 headers={"Content-Profile": "mocawave", "Prefer": f"resolution={'ignore' if name == 'analyses' else 'merge'}-duplicates,return=minimal"}, timeout=120)

    @staticmethod
    def some(values):
        """A list for a filter. Quoted, because recipes have dots."""
        return urllib.parse.quote(",".join(f'"{v}"' for v in sorted(values)))

    # What somebody already worked out

    def found(self, paths, recipes):
        """{path: {kind: row}} for the same audio, made with one of these recipes: {kind: [best, next]}. Never stops the
        work that asked: without a sign-in or an answer there is just nothing to reuse."""
        try:
            if not paths or not self.session():
                return {}
            files = {}
            for path in paths:
                if audio := known(path, {})[0]:
                    files.setdefault(track_id(audio), []).append(path)
            if not files:
                return {}
            wanted = self.some({r for some in recipes.values() for r in some})
            rows = self.ask(f"/rest/v1/analyses?select=track_id,kind,recipe,data,made_at,added_at&track_id=in.({self.some(files)})"
                            f"&kind=in.({self.some(recipes)})&recipe=in.({wanted})&order=made_at.desc.nullslast,added_at.desc",
                            headers={"Accept-Profile": "mocawave"}, timeout=8)
        except (Problem, OSError, ValueError):
            return {}
        best = {}
        for row in rows:
            order = recipes.get(row["kind"], [])
            if row["recipe"] in order and isinstance(row["data"], dict):
                for path in files.get(row["track_id"], []):
                    now = best.setdefault(path, {}).get(row["kind"])
                    if not now or order.index(row["recipe"]) < order.index(now["recipe"]):
                        best[path][row["kind"]] = row
        return best

    def trim(self, sets, tracks, changed):
        """A set that got shorter: the places after its end go away."""
        for s in sets:
            if s["id"] in changed:
                for benched in (False, True):
                    end = sum(1 for t in tracks if t["set_id"] == s["id"] and t["benched"] == benched)
                    self.ask(f"/rest/v1/set_tracks?set_id=eq.{s['id']}&benched=is.{str(benched).lower()}&position=gte.{end}", method="DELETE",
                             headers={"Content-Profile": "mocawave", "Prefer": "return=minimal"})

    def listing(self, folder):
        """What is already in one folder of the bucket: name -> size."""
        found, waiting = {}, [folder]
        while waiting:
            here, start = waiting.pop(), 0
            while True:
                page = self.ask(f"/storage/v1/object/list/{BUCKET}", lambda: {"prefix": here, "limit": 1000, "offset": start})
                for item in page:
                    name = f"{here}/{item['name']}"
                    if item.get("id"):
                        found[name] = (item.get("metadata") or {}).get("size")
                    else:
                        waiting.append(name)
                if len(page) < 1000:
                    break
                start += 1000
        return found

    def upload(self, path, target, size):
        opened = []

        def body():
            opened.append(open(path, "rb"))
            return opened[-1]
        try:
            self.ask(f"/storage/v1/object/{BUCKET}/{urllib.parse.quote(target)}", body, method="POST", size=size, timeout=600,
                     headers={"Content-Type": mimetypes.guess_type(target)[0] or "application/octet-stream", "x-upsert": "true"})
        finally:
            for file in opened:
                file.close()


class Refused(Problem):
    """The project answered no."""
    def __init__(self, status, told):
        super().__init__("refused", "The cloud refused a part of the copy. Mocawave tries again on its own.")
        self.status, self.told = status, told
