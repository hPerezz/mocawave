"""What Moca knows about a track: tags, folders, notes by ear, measurements, and when voices and solos play."""
import base64, concurrent.futures, json, math, os, shutil, subprocess, sys, threading, time, urllib.error, urllib.parse, urllib.request
from pathlib import Path

from claude import Failure, answer, environment
import plan
from cloud import Cloud
from cloud_bundle import EARS as EARS_RECIPE, LISTEN, PARTS, SECTIONS
from config.settings import (ASTRA, ASTRA_PRICE, ASTRA_URL, AUDIO, EARS, LABELS, LISTENERS, astra_key, cloud_setting, listener, made, saved, spare_key)
from plan import PLAN
from prompts import ALONE, FOLDERS_PROMPT, HEARING, LISTEN_PROMPT, PARTS_PROMPT, READING, SECTIONS_PROMPT, TAGS_PROMPT, TIMINGS_PROMPT
from tools import IDS, TEXT

CLOUD = Cloud(os.environ.get("MOCA_CLOUD") or Path.home() / "Library/Application Support/Mocawave Cloud", cloud_setting,
              made("MOCA_STEMS", "dj-stack/stems/cache"), made("MOCA_MIDI", "midi-agent/cache"))


def listing(name, /, **properties):
    row = {"type": "object", "properties": properties, "required": list(properties), "additionalProperties": False}
    return {"type": "object", "properties": {name: {"type": "array", "items": row}}, "required": [name], "additionalProperties": False}


def tags(body):
    words = body.get("vocabulary") or {}
    def some(group):
        return {"type": "array", "items": {"type": "string", "enum": words[group]}}
    try:
        schema = listing("tracks", id=TEXT, **{group: some(group) for group in ("genres", "moods", "moments", "sounds")})
    except KeyError:
        raise Failure("bad_request", "The vocabulary is missing.")
    return answer(TAGS_PROMPT, schema, {"vocabulary": words, "tracks": body.get("tracks") or []})


def folders(body):
    return answer(FOLDERS_PROMPT, listing("folders", name=TEXT, why=TEXT, tracks=IDS), {"tracks": body.get("tracks") or []})


def labels(path):
    """What the stores and the analysis agent already found, if they did."""
    try:
        with urllib.request.urlopen(LABELS + urllib.parse.quote(path), timeout=5) as reply:
            info = json.load(reply).get("info") or {}
    except (OSError, ValueError):
        return {}
    sources = info.get("sources") or []
    audio = next((s for s in sources if s.get("kind") == "audio"), {})
    found = {"groove": audio.get("groove"), "loudness": audio.get("lufs"),
             "sounds like": [style["label"] for style in audio.get("styles") or []],
             "stores": [f"{s['name']}: {s.get('sub_genre') or s.get('genre')}" for s in sources if s.get("kind") == "store" and s.get("genre")]}
    for name in ("year", "label"):
        found[name] = ((info.get("labels") or {}).get(name) or {}).get("value")
    return {name: value for name, value in found.items() if value}


def has_ears():
    return (EARS / ".venv/bin/python").exists() and (EARS / "models").is_dir()


def seconds(path):
    """The length of a file, from a tool every Mac has. None when it cannot be read."""
    try:
        told = subprocess.run(["/usr/bin/afinfo", path], capture_output=True, text=True, errors="replace", timeout=30).stdout
        return round(float(told.split("estimated duration:")[1].split()[0]))
    except (OSError, subprocess.TimeoutExpired, IndexError, ValueError):
        return None


hearing = threading.Lock()   # one set of ears: two would fight for the processor


def hear(paths, quiet=False):
    """{path: measurements}. Files that cannot be heard are left out. `quiet` is for work nobody waits for: it stays on the
    cores that spend little, takes about four times as long and leaves the others to the music."""
    python = EARS / ".venv/bin/python"
    if not has_ears():
        raise Failure("no_ears", "To hear your tracks, choose Astra in Settings, or add the local models: zsh scripts/setup-ears.zsh")
    with hearing:
        try:
            done = subprocess.run([*(("/usr/sbin/taskpolicy", "-b") if quiet else ("nice", "-n", "10")), str(python), "-B", str(Path(__file__).with_name("listen.py"))],
                                  input="".join(json.dumps({"path": path}) + "\n" for path in paths), text=True,
                                  env={**environment(), "MOCA_EARS": str(EARS), "TF_CPP_MIN_LOG_LEVEL": "3"},
                                  stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=60 + (60 if quiet else 40) * len(paths))
        except subprocess.TimeoutExpired:
            raise Failure("timeout", "Listening took too long. Try again.")
    heard = {}
    for line in done.stdout.splitlines():
        try:
            row = json.loads(line)
        except ValueError:
            continue
        if row.get("error"):
            print(f"unheard: {row['error']}", file=sys.stderr, flush=True)
        elif row.get("path"):
            heard[row["path"]] = row
    if paths and not heard and done.returncode:
        raise Failure("no_ears", "The listening models did not start.")
    return heard


def find_ffmpeg():
    return next((path for path in (shutil.which("ffmpeg"), "/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg") if path and os.access(path, os.X_OK)), None)


def astra_way():
    """How tracks reach Astra: the artist's key, their ChatGPT plan, or None when they do not."""
    chosen = listener()
    return PLAN if chosen == "chatgpt" else astra_key() if chosen == "astra" else None


def ask_astra(way, path, length, instructions, text, schema, effort="low"):
    """What GPT-6.3 Astra answers after hearing one file from start to end, and what it cost."""
    ffmpeg = find_ffmpeg()
    if not ffmpeg:
        raise Failure("no_ffmpeg", "Astra needs ffmpeg to receive your tracks. Install it with: brew install ffmpeg")
    # A request holds 64 MiB of decoded sound: mono fits 12 minutes at full rate, and 20 at half.
    rate = "44100" if length < 700 else "24000"
    try:
        sound = subprocess.run([ffmpeg, "-v", "error", "-nostdin", "-i", path, "-t", "1195", "-vn", "-ac", "1", "-ar", rate,
                                "-b:a", "128k", "-f", "mp3", "-"], capture_output=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired):
        raise Failure("no_ears", "ffmpeg could not prepare the audio.")
    if sound.returncode or not sound.stdout:
        raise ValueError("ffmpeg could not read the file")
    key = way
    if way == PLAN:
        try:
            return plan.hear(sound.stdout, instructions, text, schema, effort), 0
        except Failure as problem:
            key = spare_key() if problem.code == "plan_limit" else None
            if not key:
                raise
    body = {"model": ASTRA, "store": False, "reasoning": {"effort": effort}, "instructions": instructions,
            "input": [{"role": "user", "content": [
                {"type": "input_audio", "audio_url": "data:audio/mpeg;base64," + base64.b64encode(sound.stdout).decode()},
                {"type": "input_text", "text": text}]}],
            "text": {"format": {"type": "json_schema", "name": "notes", "strict": True, "schema": schema}}}
    call = urllib.request.Request(ASTRA_URL, json.dumps(body).encode(),
                                  {"Authorization": "Bearer " + key, "Content-Type": "application/json"})
    for attempt in range(3):
        try:
            with urllib.request.urlopen(call, timeout=300) as reply:
                result = json.load(reply)
            break
        except urllib.error.HTTPError as error:
            try:
                problem = json.loads(error.read()).get("error") or {}
            except ValueError:
                problem = {}
            code = str(problem.get("code") or problem.get("type") or "")
            if error.code == 401:
                raise Failure("key", "OpenAI refused the key. Check it in Settings.")
            if "quota" in code or "billing" in code:
                raise Failure("credit", "The OpenAI account has no credit left.")
            if error.code in (403, 404):
                raise Failure("key", f"This OpenAI key cannot use {ASTRA}.")
            if attempt == 2 or error.code not in (429, 500, 502, 503, 504):
                print(f"astra: {error.code} {code}", file=sys.stderr, flush=True)
                raise Failure("failed", "Astra could not listen right now. Try again.")
            time.sleep(4 * (attempt + 1))
        except (urllib.error.URLError, TimeoutError):
            if attempt == 2:
                raise Failure("offline", "OpenAI did not answer. Check the internet and try again.")
    said = "".join(part.get("text", "") for item in result.get("output") or [] for part in item.get("content") or []
                   if part.get("type") == "output_text")
    used = result.get("usage") or {}
    cost = used.get("input_tokens", 0) * ASTRA_PRICE["in"] + used.get("output_tokens", 0) * ASTRA_PRICE["out"]
    return json.loads(said), round(cost, 4)


def stamped(recipe):
    """What goes along with each analysis: what made it, and when."""
    return {"recipe": recipe, "at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}


def listen_recipe(chosen):
    if not LISTENERS[chosen]:
        return f"{ASTRA}/listen-2"
    return f"{LISTENERS[chosen] or ASTRA}/{LISTEN}"


def reused(body, paths, **recipes):
    """What the cloud already knows about these files, when the artist keeps a copy there: {path: {kind: row}}."""
    found = CLOUD.found(paths, recipes) if body.get("cloud") is True else {}
    if found:
        print(f"cloud: {sum(map(len, found.values()))} analyses reused", flush=True)
    return found


def waves(body):
    """The small waves of the lists, only from the cloud: the app reads by itself the ones nobody read yet."""
    paths = [p for p in (body.get("tracks") or [])[:40] if isinstance(p, str) and Path(p).suffix.lower() in AUDIO and Path(p).is_file()]
    found = reused(body, paths, waveform=[f"mocawave-waveform/{int(body.get('version') or 0)}"])
    return {"waves": {path: kinds["waveform"]["data"] for path, kinds in found.items() if isinstance(kinds["waveform"]["data"].get("bars"), list)}}


def files(body):
    """The tracks of a request that are really here: id -> path."""
    return {t["id"]: t["path"] for t in (body.get("tracks") or [])[:12] if isinstance(t, dict) and isinstance(t.get("path"), str)
            and Path(t["path"]).suffix.lower() in AUDIO and Path(t["path"]).is_file()}


def old_notes(id, row):
    """Somebody's notes in the shape the app asked for, or None when they do not fit it."""
    data = row["data"]
    tags = data.get("tags") if isinstance(data.get("tags"), dict) else {}
    notes = {"traits": data.get("traits"), **{group: tags.get(group, []) for group in ("genres", "moods", "moments", "sounds")}}
    if (data.get("vocals") not in ("none", "some", "lead") or not isinstance(data.get("about"), str)
            or not all(isinstance(v, list) and all(isinstance(word, str) for word in v) for v in notes.values())):
        return None
    return {**notes, "id": id, "about": data["about"], "vocals": data["vocals"], "by": "astra" if row["recipe"].startswith(ASTRA + "/") else "local",
            "recipe": row["recipe"], "at": row.get("made_at")}


LEVELS = ("voice", "drums", "bass", "percussion", "aggressive", "dark")


def old_levels(row):
    data = row["data"]
    if all(isinstance(data.get(name), (int, float)) for name in LEVELS):
        return {**{name: data[name] for name in LEVELS}, "recipe": row["recipe"], "at": row.get("made_at")}


PART_RECIPES = [f"{ASTRA}/parts-2", f"{ASTRA}/{PARTS}"]
CONFIDENCE = ["low", "medium", "high"]
SPAN = {"type": "array", "items": {"type": "object", "properties": {
    "from": {"type": "number"}, "to": {"type": "number"}, "confidence": {"type": "string", "enum": CONFIDENCE}},
    "required": ["from", "to", "confidence"], "additionalProperties": False}}
TIMINGS = {"type": "object", "properties": {"voice": SPAN, "solo": SPAN},
           "required": ["voice", "solo"], "additionalProperties": False}


def timings(data, length, at):
    """Keep raw seconds for mixing. The device grid is only applied at export."""
    if not isinstance(data, dict):
        return None
    result = {}
    for kind, pause, shortest in (("voice", 6, 1.5), ("solo", 12, 5)):
        items = data.get(kind)
        if not isinstance(items, list) or not all(
            isinstance(s, dict) and s.get("confidence") in CONFIDENCE and
            all(type(s.get(k)) in (int, float) and math.isfinite(s[k]) for k in ("from", "to")) and
            0 <= s["from"] < min(s["to"], length) for s in items):
            return None
        result[kind] = joined(items, pause, shortest, length)
    return dict(result, searched=True, recipe=PART_RECIPES[0], at=at)


def old_parts(row):
    data = row["data"]
    spans = [data.get(name, []) for name in ("voice", "solo")]
    if data.get("searched") is True and all(isinstance(some, list) and all(
            isinstance(s, dict) and s.get("confidence", "medium") in CONFIDENCE and
            all(type(s.get(end)) in (int, float) and math.isfinite(s[end]) for end in ("from", "to"))
            and 0 <= s["from"] < s["to"] for s in some) for some in spans):
        return {"voice": spans[0], "solo": spans[1], "searched": True, "cost": 0, "recipe": row["recipe"], "at": row.get("made_at")}


NAMES = ("intro", "verse", "pre-chorus", "chorus", "bridge", "solo", "build", "drop", "breakdown", "outro")
SECTION_LIST = {"type": "array", "items": {"type": "object", "properties": {"start": {"type": "number"}, "name": {"type": "string", "enum": list(NAMES)}, "why": TEXT},
                                           "required": ["start", "name", "why"], "additionalProperties": False}}


def in_order(some, length=None):
    """Sections from first to last, without the ones past the end or with the name of the one before."""
    found = []
    for row in sorted((r for r in some if r["name"] in NAMES and r["start"] >= 0 and (not length or r["start"] < length - 1)), key=lambda r: r["start"]):
        if not found or row["name"] != found[-1]["name"]:
            found.append({"start": round(row["start"], 2), "name": row["name"], "why": " ".join(row["why"].split())[:90].rstrip(" .")})
    return found if len(found) > 1 else []


def marked(found, recipe, at):
    return {"sections": found, "recipe": recipe, "at": at} if found else None


def old_sections(row):
    """The sections of a track as somebody's Astra heard them."""
    heard = row["data"].get("heard")
    try:
        return marked(in_order(heard["sections"]), row["recipe"], row.get("made_at"))
    except (KeyError, TypeError, AttributeError):
        return None


def sections(body):
    """The sections of one track that was listened to before they were asked for."""
    path = body.get("path")
    if not isinstance(path, str) or Path(path).suffix.lower() not in AUDIO or not Path(path).is_file():
        raise Failure("bad_request", "This track could not be read.")
    recipe = f"{ASTRA}/{SECTIONS}"
    previous = reused(body, [path], sections=[recipe], voices=PART_RECIPES).get(path, {})
    if (row := previous.get("sections")) and (old := old_sections(row)):
        parts = old_parts(previous["voices"]) if "voices" in previous else None
        return {**old, "cost": 0, **({"parts": parts} if parts else {})}
    way = astra_way()
    if not way:
        raise Failure("no_astra", "Finding sections needs Astra. Choose it in Settings.")
    length = seconds(path)
    if not length:
        raise Failure("bad_request", "This track could not be read.")
    schema = {"type": "object", "properties": {"sections": SECTION_LIST, "parts": TIMINGS}, "required": ["sections", "parts"], "additionalProperties": False}
    try:
        heard, cost = ask_astra(way, path, length, "You hear one whole track. " + SECTIONS_PROMPT + "\n" + TIMINGS_PROMPT, json.dumps({"bpm": body.get("bpm"), "seconds": length}), schema, "medium")
        found = in_order(heard["sections"], length)
    except (ValueError, KeyError, TypeError, AttributeError):
        raise Failure("failed", "Astra could not listen right now. Try again.")
    result = {"sections": found, "cost": cost, **stamped(recipe)}
    if spans := timings(heard.get("parts"), length, result["at"]):
        result["parts"] = spans
    return result


def astra(way, path, row, schema, words):
    """The notes of one track, and its sections."""
    rows = schema["properties"]["tracks"]["items"]
    rows = {**rows, "properties": {**rows["properties"], "sections": SECTION_LIST, "parts": TIMINGS}, "required": [*rows["required"], "sections", "parts"]}
    schema = {**schema, "properties": {"tracks": {"type": "array", "items": rows}}}
    notes, cost = ask_astra(way, path, row["seconds"], LISTEN_PROMPT.replace("HEARING `voice`", (HEARING if "voice" in row else ALONE) + " `voice`") + "\n\n" + SECTIONS_PROMPT + "\n" + TIMINGS_PROMPT,
                            json.dumps({"vocabulary": words, "tracks": [row]}, ensure_ascii=False), schema)
    made = stamped(listen_recipe("astra"))
    item = notes["tracks"][0]
    spans = timings(item.pop("parts", None), row["seconds"], made["at"])
    if spans:
        item["parts"] = spans
    try:
        found = marked(in_order(notes["tracks"][0].pop("sections"), row["seconds"]), f"{ASTRA}/{SECTIONS}", made["at"])
    except (KeyError, TypeError, AttributeError):   # the notes are good without them
        found = None
    return {**notes["tracks"][0], "id": row["id"], "by": "astra", "cost": cost, "heard": found, **made}


def joined(spans, pause, shortest, length):
    """Stretches in order, with short silences closed and stray moments left out."""
    found = []
    for s in sorted(spans, key=lambda s: s["from"]):
        start, end = max(0, s["from"]), min(length, s["to"])
        if end <= start:
            continue
        if found and start - found[-1]["to"] <= pause and s.get("confidence") == found[-1].get("confidence"):
            found[-1]["to"] = max(found[-1]["to"], end)
        else:
            found.append({**s, "from": start, "to": end})
    return [{**s, "from": round(s["from"], 2), "to": round(s["to"], 2)} for s in found if s["to"] - s["from"] >= shortest]


def parts(body):
    """When the voice sings and when a sax or a trumpet leads. Checked against separated tracks: the voice is within a few
    seconds, a solo is roughly there and its end is better than its start."""
    path = body.get("path")
    if not isinstance(path, str) or Path(path).suffix.lower() not in AUDIO or not Path(path).is_file():
        raise Failure("bad_request", "This track could not be read.")
    recipe = f"{ASTRA}/{PARTS}"
    if (row := reused(body, [path], voices=PART_RECIPES).get(path, {}).get("voices")) and (old := old_parts(row)):
        return old
    way = astra_way()
    if not way:
        raise Failure("no_astra", "Finding voices and solos needs Astra. Choose it in Settings.")
    length = seconds(path)
    if not length:
        raise Failure("bad_request", "This track could not be read.")
    span = {"type": "array", "items": {"type": "object", "properties": {"from": {"type": "number"}, "to": {"type": "number"}},
                                       "required": ["from", "to"], "additionalProperties": False}}
    schema = {"type": "object", "properties": {"voice": span, "solo": span}, "required": ["voice", "solo"], "additionalProperties": False}
    try:
        heard, cost = ask_astra(way, path, length, PARTS_PROMPT % length, "Return the times.", schema, "medium")
    except (ValueError, KeyError):
        raise Failure("failed", "Astra could not listen right now. Try again.")
    return {"voice": joined(heard["voice"], 6, 1.5, length), "solo": joined(heard["solo"], 12, 5, length), "searched": True, "cost": cost, **stamped(recipe)}


def measured(body, alone=False):
    """The tracks of a request, their files by id, and what was measured by file. `alone` settles for the length when
    this Mac has no models."""
    tracks = [t for t in body.get("tracks") or [] if isinstance(t, dict) and isinstance(t.get("path"), str)][:12]
    paths = {t["id"]: t["path"] for t in tracks if Path(t["path"]).suffix.lower() in AUDIO and Path(t["path"]).is_file()}
    if alone and not has_ears():
        return tracks, paths, {path: {"seconds": length} for path in paths.values() if (length := seconds(path))}
    return tracks, paths, hear(list(paths.values()), body.get("quiet") is True) if paths else {}


def sounds(paths, heard):
    """The few measurements the app turns into levels."""
    def level(sound):
        played, feel = sound["instruments"], sound["feel"]
        return {"voice": round(sum(sound["voice"]) / max(1, len(sound["voice"])), 3),
                **{name: played.get(name, {}).get("typical", 0) for name in ("drums", "bass", "percussion")},
                "aggressive": feel["aggressive"], "dark": feel["dark"], **stamped(EARS_RECIPE)}
    return {id: level(heard[path]) for id, path in paths.items() if "voice" in heard.get(path, {})}


def measure(body):
    here = files(body)
    found = reused(body, list(here.values()), sound=[EARS_RECIPE])
    old = {id: levels for id, path in here.items() if (row := found.get(path, {}).get("sound")) and (levels := old_levels(row))}
    _, paths, heard = measured({**body, "tracks": [t for t in body.get("tracks") or [] if not isinstance(t, dict) or t.get("id") not in old]})
    return {"sounds": {**old, **sounds(paths, heard)}}


def listen(body):
    words = body.get("vocabulary") or {}
    chosen = listener()
    way = astra_way()
    # Astra hears best, so its notes are good for everyone. Whoever chose Astra gets only those.
    here = files(body)
    found = reused(body, list(here.values()), heard=list(dict.fromkeys([listen_recipe("astra"), f"{ASTRA}/{LISTEN}", listen_recipe(chosen)])), sound=[EARS_RECIPE],
                   sections=[f"{ASTRA}/{SECTIONS}"], voices=PART_RECIPES)
    old = {id: notes for id, path in here.items() if (row := found.get(path, {}).get("heard")) and (notes := old_notes(id, row))}
    for id, notes in old.items():
        if row := found[here[id]].get("voices"):
            notes["parts"] = old_parts(row)
        if row := found[here[id]].get("sections"):
            notes["heard"] = old_sections(row)
    known = {id: levels for id in old if (row := found[here[id]].get("sound")) and (levels := old_levels(row))}
    body = {**body, "tracks": [t for t in body.get("tracks") or [] if not isinstance(t, dict) or t.get("id") not in old]}
    tracks, paths, heard = measured(body, alone=way is not None)
    rows = []
    for track in tracks:
        path = paths.get(track["id"])
        if path not in heard:
            continue
        sound = heard[path]
        rows.append({**{k: v for k, v in track.items() if k != "path"}, **labels(path), "folder": Path(path).parent.name,
                     "seconds": sound["seconds"]})
        if "voice" in sound:
            rows[-1].update({"voice": " ".join(str(min(9, int(v * 10))) for v in sound["voice"]),
                             "instruments": {name: f"{round(i['typical'] * 100)}, peak {round(i['peak'] * 100)} at {i['at']}s"
                                             for name, i in sound["instruments"].items() if i["peak"] >= 0.2},
                             "feel": sound["feel"]})
    answer_rows, stopped = [], []
    if rows:
        def some(group):
            return {"type": "array", "items": {"type": "string", "enum": words[group]}}
        try:
            schema = listing("tracks", id=TEXT, traits={"type": "array", "items": TEXT}, about=TEXT,
                             vocals={"type": "string", "enum": ["none", "some", "lead"]}, known={"type": "boolean"},
                             **{group: some(group) for group in ("genres", "moods", "moments", "sounds")})
        except KeyError:
            raise Failure("bad_request", "The vocabulary is missing.")
        asked = {row["id"] for row in rows}
        if way:
            def one(row):
                if stopped:
                    return None
                try:
                    return astra(way, paths[row["id"]], row, schema, words)
                except (ValueError, KeyError, IndexError) as error:
                    print(f"unheard: {type(error).__name__}", file=sys.stderr, flush=True)
                except Failure as problem:
                    stopped.append(problem)
            with concurrent.futures.ThreadPoolExecutor(3) as pool:
                answer_rows = [row for row in pool.map(one, rows) if row]
            # What was heard before the plan or the credit ran out is kept.
            if stopped and not answer_rows and not old:
                raise stopped[0]
            print(f"astra: {len(answer_rows)} tracks, US$ {sum(row['cost'] for row in answer_rows):.2f}", flush=True)
        else:
            prompt = LISTEN_PROMPT.replace("HEARING `voice`", READING + " `voice`")
            answer_rows = [{**row, "by": "local", **stamped(listen_recipe(chosen))} for row in answer(prompt, schema, {"vocabulary": words, "tracks": rows}, LISTENERS[chosen])["tracks"]
                           if row["id"] in asked]
    done = {row["id"] for row in answer_rows}
    return {"tracks": [*old.values(), *answer_rows], "unheard": [t["id"] for t in tracks if t["id"] not in done],
            "sounds": {**known, **sounds(paths, heard)}, "problem": stopped[0].told() if stopped else None}
