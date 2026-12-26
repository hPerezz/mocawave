"""Discover: new music for the person, asked from their own chat. The app can be closed.

The search runs in the database (supabase/migrations, mocawave_discover) over what DJs played, and knows the tracks, stars
and comments of who is signed in. The chat's own model picks, explains and brings what it remembers or finds on the web;
propose_tracks checks that against the library and Apple's public catalogue. Apple is told the artist and the title of a
suggestion, and nothing about the person.
"""
import hashlib, json, os, re, threading, time, unicodedata, urllib.error, urllib.parse, urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from cloud import Problem, plain_text, read, track_id, write

SKILL = Path(__file__).resolve().parents[2] / "skills/mocawave-track-search/SKILL.md"
APPLE = os.environ.get("MOCA_APPLE_URL", "https://itunes.apple.com/search")
A_MINUTE = 18        # Apple asks for about 20 searches a minute
PATIENCE = 45        # seconds one answer may take looking there
MOST = 20            # tracks in one propose_tracks
FRESH = 30 * 86400   # seconds an answer of Apple is kept
OTHERS = r"\b(karaoke|tribute|made famous|originally performed|in the style of|cover version|re ?recorded|live|8 bit|lullaby|workout)\b"
NOISE = r"original|extended|club|radio|album|single|full|length|main|remaster(ed)?|digital|mix|edit|version|long|short|7|12|inch|(19|20)\d\d"   # words that leave a song the same

lock, asked = threading.Lock(), []   # when Apple was asked in the last minute


class Told(Exception):
    """Something to say to the chat instead of an answer."""


def run(name, given, cloud):
    try:
        return {"text": DOES[name](given, cloud), "error": False}
    except (Told, Problem) as problem:
        return {"text": str(problem), "error": True}


def rpc(cloud, name, body, timeout=20):
    return cloud.ask(f"/rest/v1/rpc/{name}", lambda: body, headers={"Content-Profile": "mocawave"}, timeout=timeout)


# What the chat may send

def words(given, name, most):
    value = given.get(name) or []
    if isinstance(value, str):
        value = [value]
    if not isinstance(value, list) or not all(isinstance(v, str) for v in value):
        raise Told(f"{name} must be a list of words.")
    return [v.strip()[:200] for v in value if v.strip()][:most]


def songs(value, name, most, ids=False):
    if not isinstance(value, list) or not all(isinstance(v, dict) for v in value):
        raise Told(f"{name} must be a list of objects.")
    if len(value) > most:
        raise Told(f"At most {most} tracks at a time.")
    for v in value:
        if ids and v.get("id"):
            if not re.fullmatch(r"d\d{1,9}", str(v["id"])):
                raise Told(f"{v['id']} is not an id from discover_like. Send artist and title instead.")
        elif not all(isinstance(v.get(k), str) and v[k].strip() for k in ("artist", "title")):
            raise Told("Each track needs its artist and its title" + (", or an id from discover_like." if ids else "."))
    return [{k: words(v, k, 10) if k in ("lists", "out_of") else str(x)[:300] for k, x in v.items() if x is not None} for v in value]


def own(ids, cloud):
    """The ids the other tools give are made from where the file is; the cloud knows the track by its sound."""
    found, missing = {}, []
    if ids:
        known = read(cloud.folder / "ids.json", {})
        names = {hashlib.sha256(path.encode()).hexdigest(): row[2] for path, row in known.items()}
        for id in ids:
            audio = next((a for name, a in names.items() if a and len(id) > 7 and id[0] == "t" and name.startswith(id[1:])), None)
            if audio:
                found[id] = str(track_id(audio))
            else:
                missing.append(id)
    return found, missing


# Finding

def search(cloud, body):
    """The first search after a quiet while reads from disk and can pass the time limit. The second finds it warm."""
    for last in (False, True):
        try:
            return rpc(cloud, "discover_like", body)
        except Problem as problem:
            if "statement timeout" not in getattr(problem, "told", ""):
                raise
            if last:
                raise Told("This start is too wide to answer in time. Try fewer tracks, or one genre.") from None


def like(given, cloud):
    ids, artists, genres = words(given, "tracks", 500), words(given, "artists", 30), words(given, "genres", 10)
    named = songs(given.get("songs") or [], "songs", 50)
    if given.get("list"):
        named = (named + [{"artist": r["artist"], "title": r["title"]} for r in inside(given["list"], wished(cloud))])[:50]
    if not (ids or artists or genres or named):
        raise Told("Say where to start: tracks of the library, songs by name, artists or genres.")
    look, since, many = given.get("look") or "vibe", given.get("since"), given.get("limit") or 40
    if look not in ("vibe", "after", "artists"):
        raise Told("look is vibe, after or artists.")
    if not isinstance(many, int) or since is not None and not (isinstance(since, int) and 1950 <= since <= 2100):
        raise Told("since is a year, and limit a whole number.")
    found, missing = own(ids, cloud)
    if ids and not found and not (artists or genres or named):
        raise Told("These tracks are not in the cloud copy yet, so Discover does not know them. Send them in songs, with artist and title.")
    got = search(cloud, {"ids": list(found.values()), "songs": named, "artists": artists, "genres": genres, "look": look,
                         "new_artists": given.get("new_artists") is True, "since": since, "many": max(1, min(many, 60))})
    return tell(quiet(got, cloud), missing)


def quiet(got, cloud):
    """Music to keep private (MOCA_PRIVATE) still counts for the taste, but its name does not go to the chat."""
    secret = [w for w in map(plain_text, (cloud.setting("MOCA_PRIVATE") or "").split(",")) if w]
    if secret:
        hidden = {str(track_id(row[2])) for path, row in read(cloud.folder / "ids.json", {}).items() if row[2] and any(w in plain_text(path) for w in secret)}
        for part, name in ((got["start"], "examples"), (got["taste"], "loved"), (got["taste"], "disliked")):
            part[name] = [r for r in part.get(name) or [] if r.get("track") not in hidden and not any(w in plain_text(song(r)) for w in secret)]
        for r in got["found"]:
            if any(w in plain_text(r.get("have_version") or "") for w in secret):
                del r["have_version"]
    return got


def song(row):
    return " - ".join(x for x in (row.get("artist"), row.get("title")) if x)


def opinion(row):
    return song(row) + (f" ({row['stars']} stars)" if row.get("stars") else "") + (f": “{row['comment']}”" if row.get("comment") else "")


def tell(got, missing):
    start, taste, rows = got["start"], got["taste"], got["found"]
    lines = [f"Started from {start['tracks']} tracks: " + "; ".join(map(song, start.get("examples") or [])) + (" and more." if start["tracks"] > 15 else ".")
             if start["tracks"] else "None of the person's tracks match this start, so only the names given were used."]
    if missing:
        lines.append(f"Not in the cloud copy yet, so left out: {', '.join(missing)}.")
    strong = sum(1 for r in rows if r["same_set"] > 1)
    lines.append(f"{start['in_sets']} of them are in the tracklists, and {start['sets']} sets were read.")
    if strong < 5:
        lines.append("The sets say little about this start: most of what follows was seen once. Lead with what you know and what you find on the web, and check it with propose_tracks.")
    lines += ["", "The person's taste"]
    for name, title, show in (("loved", "Loved", opinion), ("disliked", "Did not like", opinion), ("genres", "Most common genres", str),
                              ("kept", "Kept from Discover", str), ("passed", "Passed on in Discover", str)):
        if taste.get(name):
            lines.append(f"{title}: " + "; ".join(map(show, taste[name])))
    lines += ["", f"{len(rows)} candidates the person does not have, best first. “Beside” is how many shows played it right next to one of the start, “together” in the same set, “near its artists” in a set with the same artists."]
    credits = set()
    for r in rows:
        parts = [r["id"], song(r) + (f" [{r['label']}]" if r.get("label") else ""), f"beside {r['beside']}, together {r['same_set']}, near its artists {r['around']}, played in {r['shows']} show{'s' * (r['shows'] != 1)}" + (f", last {r['last']}" if r.get("last") else "")]
        if r.get("known_artist"):
            parts.append("they have this artist")
        if r.get("have_version"):
            parts.append("they have another version: " + r["have_version"])
        for seen in (r.get("seen") or [])[:1]:
            parts.append(f"seen in “{seen['set']}”" + (f", next to {seen['next_to']}" if seen.get("next_to") else "") + (f", {seen['url']}" if seen.get("url") else ""))
        credits |= {s["credit"] for s in r.get("seen") or [] if s.get("credit")}
        lines.append(" | ".join(parts))
    if credits:
        lines += ["", "Credit to show with these: " + "; ".join(sorted(credits)) + "."]
    lines += ["", "Pick about 10, not the first 10: judge them by the taste above and by what you know. Then send your picks to propose_tracks for links. search_guide has ways to find more on the web."]
    return "\n".join(lines)


# Checking

def plain(text):
    text = "".join(c for c in unicodedata.normalize("NFKD", (text or "").lower()) if not unicodedata.combining(c))
    return " ".join(re.sub(r"[^\w]+|_", " ", re.sub(r"['’`´]", "", text)).split())


def within(part, whole):
    return f" {part} " in f" {whole} "


def best(row, results):
    """The one of Apple's answers that is this song, and whether it is this version."""
    fits = []
    for r in results:
        artist = plain(r.get("artistName"))
        name = re.sub(r"\s*[(\[](feat|ft|featuring|with)\b[^)\]]*[)\]]|\s(feat|ft|featuring)\b[^()\[\]]*(?=[(\[]|$)", " ", r.get("trackName") or "", flags=re.I)
        title, head = plain(name), plain(re.split(r"\s*[(\[]|\s[-–—]\s", name.strip())[0])
        there = [n for n in row["names"] if within(n, artist)]
        if r.get("kind") != "song" or row["base"] not in (title, head) or not there:
            continue
        rest = title[len(row["base"]):]
        extra = [w for w in rest.split() if not re.fullmatch(NOISE, w)]
        same = all(within(w, rest) for w in row["version"].split()) if row["version"] else not extra
        if re.search(OTHERS, rest + " " + plain(r.get("collectionName"))) and not re.search(OTHERS, row["version"]) or " vs" in row["names_shown"].lower() and len(there) < len(row["names"]):
            same = False
        fits.append((not same, r.get("releaseDate") or "9999", len(title), r))
    if not fits:
        return None
    wrong, _, _, r = min(fits, key=lambda f: f[:3])
    return {"artist": r.get("artistName"), "title": r.get("trackName"), "year": (r.get("releaseDate") or "")[:4], "album": r.get("collectionName"),
            "seconds": round((r.get("trackTimeMillis") or 0) / 1000), "link": (r.get("trackViewUrl") or "").replace("&uo=4", ""), "preview": r.get("previewUrl"), "art": r.get("artworkUrl100"), "genre": r.get("primaryGenreName") or "", "same": not wrong}


def turn(until):
    """Waits for a place among this minute's searches. False when it would take too long."""
    while True:
        with lock:
            now = time.monotonic()
            asked[:] = [t for t in asked if now - t < 60]
            if len(asked) < A_MINUTE:
                asked.append(now)
                return True
            wait = 60 - (now - asked[0])
        if now + wait > until:
            return False
        time.sleep(min(wait, 1))


def apple(row, until):
    """What Apple's shop has of it: a match, None for nothing, or "later" when it could not be asked."""
    if not turn(until):
        return "later"
    term = f"{row['names_shown']} {row['title_shown']}"
    try:
        with urllib.request.urlopen(urllib.request.Request(APPLE + "?" + urllib.parse.urlencode({"term": term[:200], "entity": "song", "limit": 25}),
                                                           headers={"User-Agent": "Mocawave"}), timeout=10) as answer:
            return best(row, json.loads(answer.read()).get("results", []))
    except (urllib.error.URLError, TimeoutError, ConnectionError, ValueError):
        return "later"


def shop(rows, cloud):
    """One answer for each row, from what was asked before when it is recent."""
    file = cloud.folder / "apple.json"
    kept, until = read(file, {}), time.monotonic() + PATIENCE
    keys = [json.dumps([r["names"], r["base"], r["version"]], ensure_ascii=False) for r in rows]
    # Answers from before the genre was kept are asked again, and serve until the new one comes.
    new = {k: r for k, r in zip(keys, rows) if not (k in kept and time.time() - kept[k]["at"] < FRESH and "genre" in (kept[k]["is"] or {"genre": ""}))}
    with ThreadPoolExecutor(4) as several:
        found = dict(zip(new, several.map(lambda r: apple(r, until), new.values())))
    if fresh := {k: {"at": time.time(), "is": v} for k, v in found.items() if v != "later"}:
        with lock:
            now = {k: v for k, v in read(file, {}).items() if time.time() - v["at"] < FRESH}
            write(file, {**now, **fresh})
    return [found[k] if k in found and not (found[k] == "later" and k in kept) else kept[k]["is"] for k in keys]


def checked(sent, cloud):
    """Each track as the database knows it for this person, with what the shop has of the ones that are new to them in "there"."""
    rows = rpc(cloud, "discover_check", {"songs": sent})
    look = []
    for r in rows:
        r.setdefault("version", "")
        artist = re.split(r"\s\(?(?:feat|ft|featuring)\b", r.get("artist") or "", flags=re.I)[0]
        r["names_shown"], r["title_shown"] = artist, re.sub(r"\s*[\[(](?:original|extended)(?: mix| version)?[\])]", "", r.get("title") or "", flags=re.I)
        if r.get("base") and r.get("names") and not r.get("have") and r.get("answer") != "pass":
            look.append(r)
    for r, there in zip(look, shop(look, cloud)):
        r["there"] = there
    return rows


def propose(given, cloud):
    sent = songs(given.get("tracks"), "tracks", MOST, ids=True)
    if not sent:
        raise Told("Send at least one track.")
    lines, wait = [], False
    for n, r in enumerate(checked(sent, cloud), 1):
        name, parts = f"{n}. " + song(r), []
        if not (r.get("base") and r.get("names")):
            lines.append(f"{n}. Unknown: send its artist and title.")
            continue
        if r.get("have"):
            lines.append(f"{name} | ALREADY THEIRS: {r['have']}")
            continue
        if r.get("answer") == "pass":
            lines.append(f"{name} | THEY PASSED ON IT before. Leave it out.")
            continue
        there = r["there"]
        if there == "later":
            wait = True
            parts.append("NOT CHECKED YET")
        elif not there:
            parts.append("NOT FOUND in the shop. It may be spelled another way, sold elsewhere, or not exist")
        else:
            parts.append(("EXISTS" if there["same"] else "ONLY ANOTHER VERSION FOUND") + f": {there['artist']} - {there['title']}, {there['year']}, {there['seconds'] // 60}:{there['seconds'] % 60:02}")
            parts += [there["link"]] + ([f"preview {there['preview']}"] if there.get("preview") else [])
        if r.get("id"):
            parts.append(f"{r['id']}, played in {r['shows']} show{'s' * (r['shows'] != 1)}")
        if r.get("have_version"):
            parts.append("they have another version: " + r["have_version"])
        if r.get("known_artist"):
            parts.append("they have this artist")
        if r.get("answer"):
            parts.append(f"they answered {r['answer']} before")
        lines.append(" | ".join([name, *parts]))
    lines.append("")
    if wait:
        lines.append("Apple takes about 20 searches a minute. Send the ones not checked yet again in a minute.")
    lines.append("The year is of the release found, which can be a reissue. Links and previews are from Apple Music. Suggest only what exists and is new to them, and say what is not confirmed.")
    return "\n".join(lines)


# Remembering

def save(given, cloud):
    sent = songs(given.get("tracks"), "tracks", 50, ids=True)
    if not sent:
        raise Told("Send at least one track.")
    kept = read(cloud.folder / "apple.json", {})
    rows = rpc(cloud, "discover_check", {"songs": [{k: s[k] for k in ("id", "artist", "title") if k in s} for s in sent]})
    for s, r in zip(sent, rows):
        if s.get("answer") not in ("keep", "pass", "have", "not_now", "undo"):
            raise Told("answer is keep, pass, have, not_now or undo.")
        if s.get("origin") not in (None, "sets", "memory", "web"):
            raise Told("origin is sets, memory or web.")
        there = kept.get(json.dumps([r.get("names"), r.get("base"), r.get("version", "")], ensure_ascii=False), {}).get("is")
        link = s.get("link") or (there or {}).get("link")
        s.pop("link", None)
        if link and re.fullmatch(r"https://\S{3,490}", link):
            s["link"] = link
    return rpc(cloud, "discover_answer", {"answers": sent})


def answer(given, cloud):
    done = save(given, cloud)
    said = {"keep": "saved in the wishlist", "pass": "passed on", "have": "marked as already theirs", "not_now": "left for later", "undo": "forgotten", "unknown": "NOT SAVED: not found, send its artist and title"}
    return "\n".join(f"{song(d)}: {said[d['answer']]}" + (f" and in {', '.join(d['lists'])}" if d.get("lists") else "") for d in done)


def all_kept(cloud):
    return cloud.ask("/rest/v1/discover_answers?select=artist,title,link,origin,reason,answered_at,lists&answer=eq.keep&order=answered_at.desc&limit=500", headers={"Accept-Profile": "mocawave"}, timeout=20)


def wished(cloud):
    """What they kept. A track that reached the library leaves the Wishlist, and stays, marked, in the lists they made."""
    rows = all_kept(cloud)
    there = rpc(cloud, "discover_check", {"songs": [{"artist": r["artist"], "title": r["title"]} for r in rows]}) if rows else []
    rows = [{**r, "lists": r.get("lists") or [], "have": bool(t.get("have"))} for r, t in zip(rows, there)]
    return [r for r in rows if r["lists"] or not r["have"]]


def named_lists(rows):
    return sorted({name for r in rows for name in r["lists"]}, key=str.lower)


def inside(name, rows):
    """The tracks of one list. The Wishlist is what they still have to get."""
    if not isinstance(name, str):
        raise Told("list is the name of a list.")
    name = " ".join(name.split()).lower()
    if name in ("", "wishlist"):
        return [r for r in rows if not r["have"]]
    if found := [r for r in rows if name in map(str.lower, r["lists"])]:
        return found
    raise Told(f"There is no list with this name. Their lists: {', '.join(['Wishlist', *named_lists(rows)])}.")


def listed(given, cloud):
    rows = wished(cloud)
    here, name = inside(given.get("list") or "", rows), given.get("list") or "Wishlist"
    count = lambda name: f"{name} ({len(inside(name, rows))})"
    return "\n".join([f"{len(here)} in {name}, newest first. Nothing was bought or downloaded." if here else f"{name} is empty.",
                      *(" | ".join(x for x in (song(r), r["answered_at"][:10], "already in the library" if r["have"] else "", r["lists"] and "lists: " + ", ".join(r["lists"]), r.get("reason"), r.get("link")) if x) for r in here),
                      "Their lists: " + ", ".join(map(count, ["Wishlist", *named_lists(rows)])) + "."])


def rename(given, cloud):
    """How many tracks were in the list."""
    old, new = (" ".join(str(given.get(k) or "").split())[:60] for k in ("list", "new_name"))
    if not old or old.lower() == "wishlist":
        raise Told("The Wishlist keeps its name. Say which of the other lists.")
    if new.lower() == "wishlist":
        raise Told("Wishlist is the name of the main list. Choose another.")
    return rpc(cloud, "discover_rename", {"list": old, "new_name": new or None})


def edit_list(given, cloud):
    if bool(given.get("new_name")) == (given.get("delete") is True):
        raise Told("Send new_name, or delete true.")
    done = rename(given, cloud)
    if not done:
        raise Told("There is no list with this name. list_kept shows them.")
    return f"{given['list']} is now {given['new_name']}, with {done} tracks." if given.get("new_name") else f"{given['list']} is gone. Its {done} tracks stay in the Wishlist."


def guide(given, cloud):
    try:
        text = SKILL.read_text(encoding="utf-8")
    except OSError:
        raise Told("The guide is not in this copy of Mocawave.") from None
    return text.split("---", 2)[2].strip()


DOES = {"discover_like": like, "propose_tracks": propose, "search_guide": guide, "answer_suggestion": answer, "list_kept": listed, "edit_wishlist": edit_list}


# The same, for the Discover screen of the app: names in, rows out

def app_find(given, cloud):
    """Starts from files of the library: {"tracks": [{"path", "artist", "title"}], "look", "new_artists", "genres"}. The genres
    are the style of a set or playlist: they help a short one and never lead."""
    known, ids, named = read(cloud.folder / "ids.json", {}), set(), []
    for t in given.get("tracks") or []:
        audio = (known.get(t["path"]) or [None] * 3)[2]
        if audio:
            ids.add(str(track_id(audio)))
        elif len(named) < 50 and t.get("artist") and t.get("title"):   # not in the cloud copy yet: by name
            named.append({"artist": t["artist"][:300], "title": t["title"][:300]})
    look = given.get("look") if given.get("look") in ("vibe", "after", "artists") else "vibe"
    if not (ids or named):
        return {"known": 0, "found": []}
    body = {"look": look, "new_artists": given.get("new_artists") is True, "many": 40}
    got = search(cloud, {"ids": sorted(ids), "songs": named, **body})
    found, genres = got["found"], words(given, "genres", 3)
    if genres:
        try:
            found = blend(found, search(cloud, {"genres": genres, **body})["found"])[:40]
        except (Problem, Told):   # what the tracks themselves gave is enough
            pass
    return {"known": got["start"]["in_sets"], "found": found}


def blend(first, second):
    """One list out of two, by place. What fits both the tracks and their style comes first, then what fits the tracks."""
    points, by = {}, {}
    for weight, rows in ((1, first), (0.8, second)):
        for place, row in enumerate(rows):
            points[row["id"]] = points.get(row["id"], 0) + weight / (60 + place)
            by.setdefault(row["id"], row)
    return [by[i] for i in sorted(points, key=lambda i: -points[i])]


def app_shop(given, cloud):
    """Link, cover and preview, in the order asked. A track that could not be looked up yet says "later"."""
    rows = checked(songs(given.get("tracks"), "tracks", MOST, ids=True), cloud)
    told = []
    for r in rows:
        there = r.get("there")
        state = "later" if there == "later" else "none" if not there else "same" if there["same"] else "other"
        told.append({"state": state, **({k: there.get(k) for k in ("artist", "title", "year", "seconds", "link", "preview", "art", "genre")} if state in ("same", "other") else {})})
    return {"tracks": told}


def app_kept(given, cloud):
    return {"kept": [{k: r.get(k) for k in ("artist", "title", "link", "lists", "have")} for r in wished(cloud)]}


APP = {"find": app_find, "shop": app_shop, "kept": app_kept, "list": lambda given, cloud: {"tracks": rename(given, cloud)}, "answer": lambda given, cloud: {"saved": [d["answer"] != "unknown" for d in save(given, cloud)]}}


def screen(name, given, cloud):
    try:
        return APP[name](given, cloud)
    except Told as told:
        raise Problem("bad_request", str(told)) from None
