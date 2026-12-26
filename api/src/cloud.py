"""Moca's copy of the library in the cloud: sets, tags, analyses, and the MIDI and stems made from each track.

The app hands over its own files, because macOS keeps other programs out of its folder. They wait in a private folder
on this Mac, become the tables of api/supabase/migrations with cloud_bundle.py, and only what changed is sent, as the
person who signed in: the rules of the database decide what that person can see and write. The music files themselves
never leave the Mac, and nothing is ever deleted up there.

Stems and MIDI are kept once for each recording and way of making them (the table `renders`). Whoever has the same audio
gets them from there: Moca answers the app like the programs that make them do, see `ready` and `piece`.

    MOCA_PRIVATE in the .env file, words with a comma between them, keeps for yourself the stems and MIDI of the music files
    with one of them in their path: they are copied, and never shared. For music that is not out yet.
    MOCAWAVE_CLOUD_URL and MOCAWAVE_CLOUD_KEY (the publishable one) in the .env file say which project it is.
"""
import hashlib, json, mimetypes, os, re, sys, threading, time, unicodedata, urllib.error, urllib.parse, urllib.request
from datetime import datetime, timezone
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from audio_id import track_id  # noqa: E402
from cloud_bundle import gather, known  # noqa: E402

BUCKET = "mocawave"
BIGGEST = 157_286_400   # what the bucket takes in one file
KEYS = {"tracks": "id", "analyses": "track_id,kind,recipe,result", "track_files": "owner,path", "track_tags": "owner,track_id", "stems": "owner,folder",
        "midi": "owner,folder", "sets": "owner,id", "set_tracks": "owner,set_id,benched,position", "folders": "owner,id", "playlists": "owner,id"}
SHARED = {"tracks": "id", "analyses": "track_id,kind,recipe"}   # for everybody: what somebody else already has like this is not sent again
JOINING = {   # why an account was not made
    "bad_invite": "This invitation is not valid. Ask for a new one.",
    "bad_name": "Pick a username with 3 to 24 letters or numbers, without accents or spaces.",
    "name_taken": "Somebody already has this username. Pick another.",
    "bad_email": "This email does not look right.",
    "bad_password": "Pick a password with 8 characters or more, and not a common one.",
    "email_used": "This email already has an account. Use its password here, or another email.",
}
DATED = ("track_tags", "sets", "folders", "playlists")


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


def plain_text(words):
    return unicodedata.normalize("NFC", words).strip().casefold()


class Cloud:
    def __init__(self, folder, setting, stems=(), midi=()):
        self.folder, self.setting, self.stems, self.midi = Path(folder), setting, [str(p) for p in stems], [str(p) for p in midi]
        self.copy = self.folder / "library"
        self.lock = threading.RLock()       # the session and the files of the copy
        self.busy, self.done, self.total, self.problem = False, 0, 0, None
        self.offered = {}                   # what `ready` answered with: key -> the row of `renders`

    # What it knows

    def session(self):
        return read(self.folder / "session.json", None)

    def memory(self, user):
        return read(self.folder / f"sent-{user}.json", {})

    def state(self):
        session = self.session()
        return {"ready": bool(self.setting("MOCAWAVE_CLOUD_URL") and self.setting("MOCAWAVE_CLOUD_KEY")), "email": session and session["email"],
                "name": session and session.get("name"), "host": bool(session and session.get("host")),
                "busy": self.busy, "done": self.done, "total": self.total, "problem": self.problem,
                "last": self.memory(session["user"]).get("last") if session else None}

    # Talking to the project

    def call(self, path, body=None, method=None, token=None, headers=(), size=None, timeout=60, whole=True):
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
            answer = urllib.request.urlopen(call, timeout=timeout)
            if not whole:
                return answer   # a file, read by who asked
            with answer:
                return json.loads(answer.read() or b"null")
        except urllib.error.HTTPError as error:
            told = error.read()[:600].decode(errors="replace")
            error.close()
            raise Refused(error.code, told) from None
        except (urllib.error.URLError, TimeoutError, ConnectionError):
            raise Problem("offline", "The cloud did not answer. Check the internet; Mocawave tries again on its own.") from None

    def keep(self, answer):
        with self.lock:
            before = self.session() or {}
            about = {k: before[k] for k in ("name", "host") if k in before and before.get("user") == answer["user"]["id"]}
            session = {**about, "email": answer["user"]["email"], "user": answer["user"]["id"], "token": answer["access_token"],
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
            raise Problem("not_listed", "This account is not in Mocawave yet. Choose Create Account and use your invitation with this same email and password.")
        self.problem = None
        self.who()
        return self.state()

    def who(self):
        """The name this person chose, and whether they may invite. Without an answer, what was known stays."""
        try:
            rows = self.ask("/rest/v1/members?select=username,can_invite", headers={"Accept-Profile": "mocawave"})
        except Problem:
            return
        with self.lock:
            session = self.session()
            if session and rows:
                about = {"name": rows[0].get("username"), "host": rows[0].get("can_invite") is True}
                if {k: session.get(k) for k in about} != about:
                    write(self.folder / "session.json", {**session, **about})

    def join(self, email, name, password, invite):
        """A new account, with an invitation (api/supabase/functions/mocawave-join). Then it signs in as anybody does."""
        try:
            self.call("/functions/v1/mocawave-join", {"email": str(email), "username": str(name), "password": str(password), "invite": str(invite)})
        except Refused as refused:
            if refused.status == 429:
                raise Problem("wait", "Too many tries. Wait a minute and try again.") from None
            try:
                code = json.loads(refused.told).get("code")
            except (ValueError, AttributeError):
                code = None
            raise Problem(code if code in JOINING else "failed", JOINING.get(code, "The account was not made. Try again in a moment.")) from None
        return self.enter(email, password)

    def invite(self):
        """A new code: ten people, thirty days. Only for whoever may invite; the database decides."""
        try:
            return {"code": self.ask("/rest/v1/rpc/invite", dict, headers={"Content-Profile": "mocawave"})}
        except Refused as refused:
            if refused.status == 403:
                raise Problem("not_host", "This account cannot invite people.") from None
            raise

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

    def playlists(self):
        """The person's playlists. A track is the path of a file here with the same audio, or "cloud:" and its id."""
        user = (self.session() or {}).get("user")
        if not user:
            raise Problem("signed_out", "Sign in to use the cloud.")
        rows = self.ask(f"/rest/v1/playlists?select=id,name,tracks,changed,gone,folder&owner=eq.{user}", headers={"Accept-Profile": "mocawave"})
        here = {}
        for path, known_as in sorted(read(self.folder / "ids.json", {}).items(), key=lambda item: (not os.path.isfile(item[0]), item[0])):
            if known_as[2]:
                here.setdefault(track_id(known_as[2]), path)
        return {"playlists": [{**r, "tracks": [here.get(t, "cloud:" + t) for t in r["tracks"]]} for r in rows]}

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
            self.who()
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

        made = [(kind, row, self.pieces(kind, row, user, copy.get("root", ""))) for kind in ("midi", "stems") for row in tables.get(kind, [])]
        whole = memory.setdefault("whole", {})
        shared = self.shared(made)
        for kind, row, pieces in made:   # what went up before there was a place to share it
            if whole.get(row["folder"]) == self.address(kind, row, user):
                self.share(kind, row, pieces, user, shared)
        uploads, claimed = [], set()
        for kind, row, pieces in made:
            render = self.render(kind, row, pieces)
            key = render and (row["track_id"], kind, render["recipe"])
            if key and (key in shared or key in claimed):
                continue   # once is enough
            claimed.add(key)
            uploads += [(kind, row, *piece) for piece in pieces if files_sent.get(piece[0]) != piece[2]]

        changed = {}
        for name, rows in tables.items():
            known = rows_sent.setdefault(name, {})
            keyed = {"|".join(str(r[k]) for k in KEYS[name].split(",") if k != "owner"): r for r in rows}
            changed[name] = {k: r for k, r in keyed.items() if known.get(k) != mark(r)}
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

        for kind, row, pieces in made:
            own = self.address(kind, row, user)
            if pieces and all(files_sent.get(p[0]) == p[2] for p in pieces):
                self.share(kind, row, pieces, user, shared)
                folder = whole.get(row["folder"]) or own
            else:
                render = self.render(kind, row, pieces)
                folder = render and shared.get((row["track_id"], kind, render["recipe"]))
                if not folder:
                    continue
                for source, path, size in pieces:   # the app does not have to hand these over
                    files_sent[source] = size
                    if path and Path(path).is_relative_to(self.copy.resolve()) and self.heavy(source):
                        Path(path).unlink(missing_ok=True)
            if whole.get(row["folder"]) != folder:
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

    # One copy for everybody

    def render(self, kind, row, pieces):
        """How a folder of stems or MIDI is shared: the files its manifest names and nothing else. None when it is not whole,
        or when it is music to keep private."""
        there = {self.inside(source, row): (path, size) for source, path, size in pieces}
        manifest = read(Path(there["manifest.json"][0]), None) if there.get("manifest.json", (None,))[0] else None
        listed = manifest and manifest.get("stems" if kind == "stems" else "files")
        if not listed or not all(isinstance(f, dict) for f in listed):
            return None
        path = plain_text((manifest.get("source") or {}).get("path") or "")
        if any(word in path for word in map(plain_text, (self.setting("MOCA_PRIVATE") or "").split(",")) if word):
            return None
        names = [f.get("file" if kind == "stems" else "name") for f in listed]
        if not all(name in there and there[name][1] == f.get("bytes", there[name][1]) for name, f in zip(names, listed)):
            return None
        recipe = manifest.get("model") if kind == "stems" else f"midi-{manifest.get('version')}@{float(manifest.get('bpm') or 0):.5f}"
        source = {k: v for k, v in (manifest.get("source") or {}).items() if k in ("size", "duration")}
        return recipe and {"recipe": recipe, "files": {safe(name): {"name": name, "bytes": there[name][1]} for name in names},
                           "manifest": {**{k: v for k, v in manifest.items() if k != "source_mtime_ns"}, "source": source}}

    def shared(self, made):
        """What is already there for these recordings: (track, kind, recipe) -> folder."""
        tracks = sorted({row["track_id"] for _, row, _ in made})
        return {(r["track_id"], r["kind"], r["recipe"]): r["folder"] for n in range(0, len(tracks), 100)
                for r in self.ask(f"/rest/v1/renders?select=track_id,kind,recipe,folder&track_id=in.({self.some(tracks[n:n + 100])})", headers={"Accept-Profile": "mocawave"})}

    def share(self, kind, row, pieces, user, shared):
        render = self.render(kind, row, pieces)
        if not render or (row["track_id"], kind, render["recipe"]) in shared:
            return
        folder = self.address(kind, row, user)
        self.ask("/rest/v1/renders?on_conflict=track_id,kind,recipe", lambda: [{**render, "track_id": row["track_id"], "kind": kind, "folder": folder, "made_at": row.get("made_at"), "added_by": user}],
                 headers={"Content-Profile": "mocawave", "Prefer": "resolution=ignore-duplicates,return=minimal"})
        shared[row["track_id"], kind, render["recipe"]] = folder

    def ready(self, kind, path, bpm=None):
        """The answer of the programs that make stems and MIDI, for the same audio made by anyone. Without a sign-in, the
        internet or a match it is just unknown, and the app makes it here. A whole number of BPM is what the app shows
        before it has the exact tempo, so it also finds the MIDI whose tempo rounds to it."""
        nothing = {"status": "unknown"}
        try:
            path = os.path.realpath(path)
            if not self.session() or not (audio := known(path, {})[0]):
                return nothing
            rows = self.ask(f"/rest/v1/renders?select=recipe,folder,files,manifest&track_id=in.({self.some([track_id(audio)])})&kind=in.({self.some([kind])})&order=added_at.desc",
                            headers={"Accept-Profile": "mocawave"}, timeout=8)
            size = os.path.getsize(path)
        except (Problem, OSError, ValueError):
            return nothing
        fits = (lambda r: "roformer" in r.lower()) if kind == "stems" else (lambda r: r == f"midi-26@{bpm:.5f}") if bpm else (lambda r: r.startswith("midi-1@"))
        row = next((r for r in rows if fits(r["recipe"])), None)
        if not row and kind == "midi" and bpm and bpm == int(bpm):
            near = [(abs(float(r["recipe"].split("@")[1]) - bpm), i) for i, r in enumerate(rows) if r["recipe"].startswith("midi-26@")]
            row = rows[min(near)[1]] if near and min(near)[0] <= 0.5 else None
        if not row:
            return nothing
        key = hashlib.sha256(f"{row['folder']}|{path}|{size}".encode()).hexdigest()
        self.offered[key] = row
        return {"status": "ready", "key": key, "manifest": {**row["manifest"], "source": {**row["manifest"].get("source", {}), "path": path, "size": size}}}

    def piece(self, kind, key, name):
        """One file of what `ready` answered with, straight from the cloud: the open answer and its size."""
        row = self.offered.get(key)
        found = row and next(((at, f["bytes"]) for at, f in row["files"].items() if name in (f["name"], f["name"].removesuffix(".flac") if kind == "stems" else None)), None)
        if not found or row["folder"].split("/")[1] != kind:
            raise Problem("not_found", "Moca does not know this file.")
        answer = self.ask(f"/storage/v1/object/authenticated/{BUCKET}/{urllib.parse.quote(row['folder'] + '/' + found[0])}", whole=False)
        if int(answer.headers.get("Content-Length") or found[1]) != found[1]:
            answer.close()
            raise Problem("cut", "The file in the cloud is not whole.")
        return answer, found[1]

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
