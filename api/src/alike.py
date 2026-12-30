"""Artists like those of a set or playlist. What DJs play side by side says little about styles they seldom play: around Depeche
Mode their sets have progressive house. ListenBrainz knows who the same people listen to, and the genres of each artist.
It is told the names of artists with one of their published songs, never the person's own titles.
"""
import json, math, os, re, threading, time, urllib.error, urllib.parse, urllib.request

from cloud import read, write

LABS = os.environ.get("MOCA_ALIKE_URL", "https://labs.api.listenbrainz.org")
GENRES = os.environ.get("MOCA_ALIKE_GENRES_URL", "https://api.listenbrainz.org")
HOW = "session_based_days_7500_session_300_contribution_5_threshold_10_limit_100_filter_True_skip_30"
PAUSE = 0 if "MOCA_ALIKE_URL" in os.environ else 1    # seconds between two questions, as they ask
FRESH = 30 * 86400
CLUB = r"house|techno|trance|edm|garage|dubstep|drum and bass|jungle|breakbeat|breaks|big beat|electro|minimal|bass music|amapiano|afrobeats?|hardstyle|hardcore|club"

lock, last = threading.Lock(), [0.0]


def ask(url, body=None):
    with lock:
        time.sleep(max(0, last[0] + PAUSE - time.monotonic()))
        last[0] = time.monotonic()
    data = json.dumps(body).encode() if body is not None else None
    with urllib.request.urlopen(urllib.request.Request(url, data, {"User-Agent": "Mocawave", "Content-Type": "application/json"}), timeout=8) as answer:
        return json.loads(answer.read())


def alike(artists, song_of, folder, want=None):
    """The artists nearest to these: ([{"name", "like"}], whether the style is club music). `song_of` gives a published song of an artist, or
    None. With `want`, how much of each of the app's genres it should be, that is the style. Raises OSError or ValueError when it cannot be known now."""
    file = folder / "alike.json"
    kept = {part: {k: v for k, v in rows.items() if time.time() - v["at"] < FRESH} for part, rows in read(file, {}).items()}
    ids, near, tags = (kept.setdefault(part, {}) for part in ("ids", "near", "tags"))
    now = {"at": time.time()}
    try:
        if new := [(a, s) for a in artists if a not in ids and (s := song_of(a))]:
            told = ask(LABS + "/acr-lookup/json", [{"artist_credit_name": a, "recording_name": s} for a, s in new])
            ids.update({r["artist_credit_arg"]: {**now, "is": r["artist_mbids"][0]} for r in told if len(r.get("artist_mbids") or []) == 1})
        seeds = {ids[a]["is"]: a for a in artists if a in ids}
        for id in seeds:
            if id not in near:
                rows = ask(LABS + "/similar-artists/json?" + urllib.parse.urlencode({"artist_mbids": id, "algorithm": HOW}))
                near[id] = {**now, "is": [[r["artist_mbid"], r["name"], r["score"]] for r in rows]}
        points, name, like = {}, {}, {}
        for id, artist in seeds.items():
            top = max((s for *_, s in near[id]["is"]), default=1)
            for other, called, score in near[id]["is"]:
                if other not in seeds:
                    points[other] = points.get(other, 0) + score / top
                    name[other] = called
                    like[other] = max(like.get(other, (0, "")), (score / top, artist))
        first = sorted(points, key=lambda i: -points[i])[:60]
        if new := [i for i in [*seeds, *first] if i not in tags]:
            rows = ask(GENRES + "/1/metadata/artist/?" + urllib.parse.urlencode({"artist_mbids": ",".join(new), "inc": "tag"}))
            told = {r["artist_mbid"]: {t["tag"]: t["count"] for t in (r.get("tag") or {}).get("artist") or [] if t.get("genre_mbid") and t["count"] > 0} for r in rows}
            tags.update({i: {**now, "is": told.get(i, {})} for i in new})
    finally:
        write(file, kept)
    style = {}
    for id in seeds:
        for genre, n in even(tags[id]["is"]).items():
            style[genre] = style.get(genre, 0) + n
    style = even(style)
    fits = {i: sum(n * style.get(g, 0) for g, n in even(tags[i]["is"]).items()) if style else 1 for i in first}
    if want:
        import genres       # it asks through this file
        want = even(want)
        fits = {i: sum(n * want.get(g, 0) for g, n in even(genres.told(tags[i]["is"])).items()) for i in first}
    order = sorted((i for i in first if fits[i] >= 0.2), key=lambda i: -math.sqrt(points[i]) * fits[i])
    club = sum(n * n for g, n in style.items() if re.search(CLUB, g))    # the squares add up to 1
    return [{"name": name[i], "like": like[i][1]} for i in order], not style or club >= 0.4


def even(genres):
    size = math.sqrt(sum(n * n for n in genres.values()))
    return {g: n / size for g, n in genres.items()} if size else {}
