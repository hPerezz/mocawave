"""Discover: new music for the person, asked from their own chat. The app can be closed.

The search runs in the database (supabase/migrations, mocawave_discover) over what DJs played, and knows the tracks, stars
and comments of who is signed in. The chat's own model picks, explains and brings what it remembers or finds on the web;
propose_tracks checks that against the library and Apple's public catalogue. Apple is told the artist and the title of a
suggestion, and nothing about the person. For a set or playlist, alike.py adds the artists of the same style.
"""
import hashlib, json, math, os, re, threading, time, unicodedata, urllib.error, urllib.parse, urllib.request
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import genres as styles
from alike import alike
from cloud import Problem, plain_text, read, track_id, write

SKILL = Path(__file__).resolve().parents[2] / "skills/mocawave-track-search/SKILL.md"
APPLE = os.environ.get("MOCA_APPLE_URL", "https://itunes.apple.com/search")
A_MINUTE = 18        # Apple asks for about 20 searches a minute
PATIENCE = 45        # seconds one answer may take looking there
SLICE = 40           # tracks of a big library that start one more page
MOST = 20            # tracks in one propose_tracks
SEEDS, NEAR = 6, 9   # artists of a set or playlist that are looked at, and artists like them that come in
FRESH = 30 * 86400   # seconds an answer of Apple is kept
OTHERS = r"\b(karaoke|tribute|made famous|originally performed|in the style of|cover version|re ?recorded|live|8 bit|lullaby|workout)\b"
NOISE = r"original|extended|club|radio|album|single|full|length|main|remaster(ed)?|digital|mix|edit|version|long|short|7|12|inch|(19|20)\d\d"   # words that leave a song the same

REMIX = r"\b(remix|rmx|rework|bootleg|mashup|flip|(?<!radio )(?<!extended )(?<!original )(?<!single )(?<!album )(?<!club )edit)\b"   # words that make it someone else's
CREDIT = r"[(\[]([^()\[\]]*?)\s*\b(?:(?:extended|club|dub|vocal)\s+)*(?:remix|rmx|rework|edit|dub|bootleg|revision|re-edit)\b"
STARS = {"5": 1.5, "4": 1.25, "3": 0.8, "2": 0.3, "1": 0}   # what a track says of the style of a folder. Without stars, 1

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
    if look != "after" and got["found"]:     # after a track, how often it follows is the answer
        start = got["start"].get("examples") or []
        who = {n for r in [*start, *named] for n in makers(r.get("artist"), r.get("title"))} | {n for a in artists for n in people(a)}
        got["found"] = by_style(got["found"], who, {styles.called(g) or g: 1 for g in genres}, cloud)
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
    lines.append("These sets group versions by song. A neighbour does not prove which remix was played. Use discover_versions and verify the tracklist.")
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
        if r.get("genres"):
            parts.append(" / ".join(r["genres"]))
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


OTHER_CUT = r"dub|dubstrumental|instrumental|acapella|acappella|capella|beats|reprise|bonus|tool"   # the same people, and still not the version asked for


def signed(artist):
    """The artists of a shop's credit, one by one: JUNO is JUNO (DE), and not Juno Mars."""
    names = people(re.sub(r"\s*\([A-Za-z]{2,3}\)", "", artist or ""))
    return names | {re.sub(r"^(the|dj) ", "", n) for n in names}


def within(part, whole):
    return f" {part} " in f" {whole} "


def best(row, results):
    """The one of Apple's answers that is this song, and whether it is this version."""
    fits = []
    for r in results:
        artist = signed(r.get("artistName"))
        name = re.sub(r"\s*[(\[](feat|ft|featuring|with)\b[^)\]]*[)\]]|\s(feat|ft|featuring)\b[^()\[\]]*(?=[(\[]|$)", " ", r.get("trackName") or "", flags=re.I)
        title, head = plain(name), plain(re.split(r"\s*[(\[]|\s[-–—]\s", name.strip())[0])
        there = [n for n in row["names"] if n in artist or re.sub(r"^(the|dj) ", "", n) in artist]
        if r.get("kind") != "song" or row["base"] not in (title, head) or not there:
            continue
        rest = title[len(row["base"]):]
        extra = [w for w in rest.split() if not re.fullmatch(NOISE, w)]
        cut = set(re.findall(rf"\b(?:{OTHER_CUT})\b", rest)) - set(plain(row["version"] + " " + (row.get("title_shown") or "")).split())
        same = all(within(w, rest) for w in row["version"].split()) and not cut if row["version"] else not extra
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
    found = results(f"{row['names_shown']} {row['title_shown']}", until)
    return "later" if found is None else best(row, found)


def results(term, until, **more):
    """The songs Apple finds, or None when it could not be asked."""
    if not turn(until):
        return None
    try:
        with urllib.request.urlopen(urllib.request.Request(APPLE + "?" + urllib.parse.urlencode({"term": term[:200], "entity": "song", "limit": 25, **more}),
                                                           headers={"User-Agent": "Mocawave"}), timeout=10) as answer:
            return json.loads(answer.read()).get("results", [])
    except (urllib.error.URLError, TimeoutError, ConnectionError, ValueError):
        return None


def key(row):
    return json.dumps([row["names"], row["base"], row["version"]], ensure_ascii=False)


def remember(found, cloud):
    if found:
        file = cloud.folder / "apple.json"
        with lock:
            now = {k: v for k, v in read(file, {}).items() if time.time() - v["at"] < FRESH}
            write(file, {**now, **{k: {"at": time.time(), "is": v} for k, v in found.items()}})


def holds(row, there):
    """Whether an answer kept from before is still the answer: what counts as the same version gets stricter."""
    if not there:
        return True
    now = best(row, [{"kind": "song", "artistName": there.get("artist"), "trackName": there.get("title"), "collectionName": there.get("album")}])
    return bool(now) and now["same"] == there.get("same")


def shop(rows, cloud):
    """One answer for each row, from what was asked before when it is recent."""
    file = cloud.folder / "apple.json"
    kept, until = read(file, {}), time.monotonic() + PATIENCE
    keys = [key(r) for r in rows]
    # Answers from before the genre was kept are asked again, and serve until the new one comes.
    new = {k: r for k, r in zip(keys, rows) if not (k in kept and time.time() - kept[k]["at"] < FRESH and "genre" in (kept[k]["is"] or {"genre": ""}) and holds(r, kept[k]["is"]))}
    with ThreadPoolExecutor(4) as several:
        found = dict(zip(new, several.map(lambda r: apple(r, until), new.values())))
    remember({k: v for k, v in found.items() if v != "later"}, cloud)
    return [found[k] if k in found and not (found[k] == "later" and k in kept) else kept[k]["is"] for k in keys]


def lead(artist):
    return re.split(r"\s\(?(?:feat|ft|featuring)\b", artist or "", flags=re.I)[0].strip()


def checked(sent, cloud):
    """Each track as the database knows it for this person, with what the shop has of the ones that are new to them in "there"."""
    rows = rpc(cloud, "discover_check", {"songs": sent})
    look = []
    for r in rows:
        r.setdefault("version", "")
        artist = lead(r.get("artist"))
        r["names_shown"], r["title_shown"] = artist, re.sub(r"\s*[\[(](?:original|extended)(?: mix| version)?[\])]", "", r.get("title") or "", flags=re.I)
        if not r["version"] and re.search(REMIX, plain(r.get("title"))):
            r["version"] = "remix"      # a remix with no name of who made it. The original is not it
            if r.get("have") and not re.search(REMIX, plain(r["have"])):
                r["have_version"] = r.pop("have")
        if r.get("base") and r.get("names") and not r.get("have") and r.get("answer") != "pass":
            look.append(r)
    for r, there in zip(look, shop(look, cloud)):
        r["there"] = there
    name_styles(rows, cloud)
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
            parts.append(("EXISTS" if there["same"] else "ONLY ANOTHER VERSION FOUND, the one you named is not confirmed") + f": {there['artist']} - {there['title']}, {there['year']}, {there['seconds'] // 60}:{there['seconds'] % 60:02}")
            parts += [there["link"]] + ([f"preview {there['preview']}"] if there.get("preview") else [])
        if r.get("genres"):
            parts.append(" / ".join(r["genres"]))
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
    lines.append("The year is of the release found, which can be a reissue. Links and previews are from Apple Music. Suggest only what EXISTS and is new to them. A version that is not confirmed may not exist: find a page that has it, or leave it out.")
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
        r.setdefault("version", "")
        r.update(names_shown=lead(r.get("artist")), title_shown=r.get("title") or "")
        exact = there and there.get("same") and holds(r, there)
        link = s.get("link") or (there.get("link") if exact else None)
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


def find_versions(given, cloud):
    from versions import describe
    return describe(given, cloud)


DOES = {"discover_versions": find_versions, "discover_like": like, "propose_tracks": propose, "search_guide": guide, "answer_suggestion": answer, "list_kept": listed, "edit_wishlist": edit_list}


# The same, for the Discover screen of the app: names in, rows out

def app_find(given, cloud):
    """Starts from files of the library: {"tracks": [{"path", "artist", "title", "genres", "stars"}], "look", "new_artists", "genres"}. The genres
    are the style of a set or playlist: they help a short one and never lead. With "wishlist", what they kept last counts as
    much as the library. A big start has more pages: "page" is the "next" of the answer before, and "skip" what is on screen.
    With "alike" the order follows the style of the tracks: who made or remixed them, their genres and stars. Artists like
    them come in too, and lead when the style is not club music."""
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
    body = {"look": look, "new_artists": given.get("new_artists") is True, "many": 60}
    every, page, skip = sorted(ids) + named, given.get("page"), set(words(given, "skip", 5000))
    if isinstance(page, int) and page > 0:
        more = further(every, page, skip, body, cloud)
        name_styles(more["found"], cloud)
        return {"known": 0, **more}
    with ThreadPoolExecutor(2) as beside:
        style = beside.submit(from_style, given["tracks"], body, cloud) if given.get("alike") is True else None
        wish = beside.submit(from_wishlist, body, cloud) if given.get("wishlist") is True else None
        got = search(cloud, {"ids": sorted(ids), "songs": named, **body})
        found, genres = got["found"], words(given, "genres", 3)
        if wish:
            found = blend(found, wish.result(), 1)
    if genres:
        try:
            found = blend(found, search(cloud, {"genres": genres, **body})["found"])[:60]
        except (Problem, Told):   # what the tracks themselves gave is enough
            pass
    if style and style.result():
        found = style.result()(found)
    found = [r for r in found if r["id"] not in skip]
    name_styles([r for r in found if not r.get("genres")], cloud)
    return {"known": got["start"]["in_sets"], "found": found, "next": 1 if len(every) > SLICE else None}


def from_wishlist(body, cloud):
    """What is played around the last tracks they kept. Without it the library is enough."""
    try:
        kept = [{"artist": r["artist"], "title": r["title"]} for r in all_kept(cloud)[:30]]
        return search(cloud, {"songs": kept, **body})["found"] if kept else []
    except (Problem, Told):
        return []


def people(artist):
    parts = re.split(r"\s*[,&+;/]\s*|\s+(?:feat|ft|featuring|vs|pres|presents|and|x|b2b|with)\b\.?\s*", artist or "", flags=re.I)
    return {name for part in [artist, *parts] if len(name := plain(part)) > 1}


def makers(artist, title, shared=()):
    """Who a track sounds like: whoever remixed it, or else its artists. `shared` are last words many remixes have, as in "Mita Gami Maccabi Edit"."""
    artist, title = re.sub(r"\s*\([A-Za-z]{2,3}\)", "", artist or ""), title or ""     # JUNO (DE) is JUNO
    if not artist.strip() and (split := re.match(r"(.+?)\s*[-–—]\s+(.+)", title)):
        artist, title = split[1], split[2]
    for credit in reversed(re.findall(CREDIT, title, flags=re.I)):
        credit = re.sub(r"\b(19|20)\d\d\b", " ", credit)
        names = plain(credit).split()
        if names and names[-1] in shared and len(names) > 1:
            return {" ".join(names[:-1])}
        if names and not all(re.fullmatch(NOISE + "|intro|clean|dirty|vocal|private|dj", w) for w in names):
            return people(credit)
    return people(lead(artist))


def weight(track):
    return STARS.get(str(track.get("stars") or ""), 1)


def sound(tracks):
    """The style of a set or playlist: its artists and remixers, most telling first, how much of each genre it is, and how much of it is club music."""
    ends = Counter(w[-1] for t in tracks for c in re.findall(CREDIT, t.get("title") or "", flags=re.I) if len(w := plain(c).split()) > 1)
    who, genres, club, known = Counter(), Counter(), 0, 0
    for t in tracks:
        for name in makers(t.get("artist"), t.get("title"), {w for w, n in ends.items() if n > 1}):
            who[name] += weight(t)
        its = [g for g in (t.get("genres") or "").split(", ") if g][:3]
        for g, part in zip(its, (1, 0.7, 0.5)):
            genres[g] += part * weight(t)
        known += weight(t) * bool(its)
        club += weight(t) * bool(its and its[0] in styles.CLUB)
    return [w for w, n in who.most_common() if n >= 0.8], genres, club / known if known else None


def by_style(rows, who, want, cloud):
    """The same rows in the order of a style. What an artist of `who` made, or a DJ of `who` played, comes first; then what sounds like `want`.
    A hit that everyone plays says little of anyone, and no artist takes the whole list."""
    ask = lambda name, body: rpc(cloud, name, body)
    made = [makers(r.get("artist"), r.get("title")) for r in rows]
    known = styles.artists([n for names in made for n in names] + ([] if want else sorted(who)[:100]), ask)
    if not want:
        want = Counter()
        for name in who:
            want.update(known.get(name) or {})
    size, scored = math.sqrt(sum(n * n for n in want.values())), []
    for place, (r, names) in enumerate(zip(rows, made)):
        its = Counter()
        for name in names:
            its.update(known.get(name) or {})
        points = 1 / (12 + place) / (1 + (r.get("shows") or 0) / 4) ** 0.75
        if names & who:
            points *= 2.2
        if any(within(n, plain(s.get("set"))) for s in r.get("seen") or [] for n in who if len(n) > 4):
            points *= 1.4
        if its and size:
            points *= 0.3 + 1.1 * sum(n * want.get(g, 0) for g, n in its.items()) / size / math.sqrt(sum(n * n for n in its.values()))
        else:
            points *= 0.8
        if its:
            r["genres"] = [g for g, _ in its.most_common(2)]
        scored.append((points, r, names & who or names))
    scored.sort(key=lambda s: -s[0])
    count, first, rest = Counter(), [], []
    for _, r, names in scored:
        (rest if any(count[n] >= 2 for n in names) else first).append(r)
        count.update(names)
    return first + rest


def name_styles(rows, cloud):
    """Puts in each row the genres of who made it. The ones nobody knows yet are asked once, with a song the shop has."""
    made = [makers(r.get("artist"), r.get("title")) for r in rows]
    songs = {}
    for r, names in zip(rows, made):
        there = r.get("there")
        if isinstance(there, dict) and len(r.get("names") or []) == 1 and plain(there["artist"]) in names:
            songs[plain(there["artist"])] = (there["artist"], re.sub(r"\s*[\[(].*$", "", there["title"]))
    known = styles.artists([n for names in made for n in names], lambda name, body: rpc(cloud, name, body), songs)
    for r, names in zip(rows, made):
        its = Counter()
        for name in names:
            its.update(known.get(name) or {})
        if its:
            r["genres"] = [g for g, _ in its.most_common(3)]


def from_style(tracks, body, cloud):
    """How to order and complete what the sets gave for a set or playlist, as a function of those rows. None when nothing is known."""
    who, want, club = sound(tracks)
    if not who:
        return None
    if club is not None and club >= 0.75:       # DJs know club music best: the sets of these artists and remixers say it all
        rows = search(cloud, {"artists": who[:30], **body})["found"]
        return lambda found: by_style(blend(rows, found, 0.6), set(who), want, cloud)[:60]
    told = like_them(tracks, who, want, body, cloud)
    if not told:
        return lambda found: by_style(found, set(who), want, cloud)[:60]
    rows, near, dance = told
    if club is None:
        return lambda found: blend(found if dance else [r for r in found if near & people(r["artist"])], rows, 0.95)[:60]
    # Of another style, only what DJs play by these artists belongs here. A mixed one takes from both.
    if club < 0.45:
        return lambda found: blend(rows, by_style([r for r in found if near & people(r["artist"])], set(who), want, cloud), 0.95)[:60]
    return lambda found: blend(by_style(found, set(who), want, cloud), rows, 0.95)[:60]


def like_them(tracks, who, want, body, cloud):
    """The best-known songs of the artists most like these: (rows, the names that fit, whether it is club music). None when it cannot be known now."""
    until, count = time.monotonic() + PATIENCE, Counter()
    for t in tracks:
        if (artist := lead(t.get("artist"))) and people(artist) & set(who):      # an edit of Pink Floyd is not Pink Floyd
            count[artist] += weight(t)
    artists = [a for a, _ in count.most_common(SEEDS)]

    def songs_of(artist):
        mine = [r for r in results(artist, until, attribute="artistTerm") or [] if r.get("kind") == "song" and plain(r.get("artistName")) == plain(artist)]
        mine = [r for r in mine if not re.search(OTHERS, plain(f"{r.get('trackName')} {r.get('collectionName')}"))]
        return [{**r, "trackName": re.sub(r"\s*[\[(][^\[\]()]*remaster[^\[\]()]*[\])]|\s[-–—]\s[^-–—]*remaster.*$", "", r["trackName"], flags=re.I)} for r in mine]

    try:
        near, club = alike(artists, lambda a: next((r["trackName"] for r in songs_of(a)), None), cloud.folder, want)
        with ThreadPoolExecutor(4) as several:
            picks = list(several.map(lambda n: songs_of(n["name"]), near[:NEAR]))
        sent, seen = [], set()
        for who, mine in zip(near, picks):
            new = []
            for r in mine:
                head = plain(re.split(r"\s*[(\[]|\s[-–—]\s", r["trackName"].strip())[0])
                if (who["name"], head) not in seen and len(new) < 3:
                    seen.add((who["name"], head))
                    new.append((who, r))
            sent.append(new)
        sent = [pair for new in sent for pair in new]
        told = rpc(cloud, "discover_check", {"songs": [{"artist": r["artistName"], "title": r["trackName"]} for _, r in sent]}) if sent else []
    except (OSError, ValueError, KeyError, TypeError, Problem, Told):
        return None
    turns, shops = {}, {}
    for (who, r), row in zip(sent, told):
        row.setdefault("version", "")
        row["names_shown"] = lead(row.get("artist"))
        if not row.get("base") or not row.get("names") or any(row.get(k) for k in ("have", "have_version", "answer")) or body["new_artists"] and row.get("known_artist"):
            continue
        if there := best(row, [r]):
            shops[key(row)] = there
        turns.setdefault(who["name"], []).append({"id": row.get("id") or f"s{r['trackId']}", "artist": r["artistName"], "title": r["trackName"], "beside": 0, "same_set": 0,
                                                  "shows": row.get("shows") or 0, "like": who["like"]})
    remember(shops, cloud)
    for rows in turns.values():
        rows.sort(key=lambda r: -r["shows"])
    ranked = [rows[n] for n in range(3) for rows in turns.values() if n < len(rows)]    # one of each artist, then the second of each
    return ranked, {n for a in [*artists, *(n["name"] for n in near)] for n in people(a)}, club


def further(every, page, skip, body, cloud):
    """The whole library leads to the same sets every time. A part of it leads to others, so each page starts from the next part."""
    found, tries = [], 0
    while len(found) < 10 and tries < 4 and (part := every[(page - 1) * SLICE:page * SLICE]):
        rows = search(cloud, {"ids": [p for p in part if isinstance(p, str)], "songs": [p for p in part if not isinstance(p, str)], **body})["found"]
        found += [r for r in rows if r["id"] not in skip]
        skip, page, tries = skip | {r["id"] for r in rows}, page + 1, tries + 1
    return {"found": found, "next": page if len(every) > (page - 1) * SLICE else None}


def blend(first, second, share=0.8):
    """One list out of two, by place. What is in both comes first: it fits the tracks and their style, or the library and the wishlist."""
    points, by = {}, {}
    for weight, rows in ((1, first), (share, second)):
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
        told.append({"state": state, **({k: there.get(k) for k in ("artist", "title", "year", "seconds", "link", "preview", "art", "genre")} if state in ("same", "other") else {}),
                     **({"genre": r["genres"][0], "genres": r["genres"]} if r.get("genres") else {})})     # Apple's "Dance" only when nobody knows better
    return {"tracks": told}


def app_kept(given, cloud):
    return {"kept": [{k: r.get(k) for k in ("artist", "title", "link", "lists", "have")} for r in wished(cloud)]}


APP = {"find": app_find, "shop": app_shop, "kept": app_kept, "list": lambda given, cloud: {"tracks": rename(given, cloud)}, "answer": lambda given, cloud: {"saved": [d["answer"] != "unknown" for d in save(given, cloud)]}}


def screen(name, given, cloud):
    try:
        return APP[name](given, cloud)
    except Told as told:
        raise Problem("bad_request", str(told)) from None
