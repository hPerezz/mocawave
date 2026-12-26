"""What an artist plays, in the app's own genres. Apple calls nearly all club music "Dance".

Two sources say more. ListenBrainz has the genres people gave each artist in MusicBrainz, and the database counts the genres
of the sets where DJs play them. What ListenBrainz said is kept in the database for everyone, by artist, so it is asked once.
It is told the names of artists with a published song, never whose library they came from.
"""
import re, threading, urllib.parse
from collections import Counter

from alike import GENRES, LABS, ask
from cloud import Problem

CLUB = {"Deep House", "Organic House", "Afro House", "Melodic House", "Progressive House", "House", "Tech House", "Nu Disco", "Indie Dance",
        "Electro", "Melodic Techno", "Techno", "Trance", "Breaks", "Drum & Bass", "Baile Funk"}
# The app's genre for a word of MusicBrainz or of the sets. The first that fits wins.
SAYS = [(name, re.compile(words)) for name, words in (
    ("Deep House", "deep house"), ("Organic House", "organic house|ethnic house"), ("Afro House", "afro house|afro tech|amapiano|gqom|3 step|latin house|tribal house"),
    ("Melodic House", "melodic house"), ("Melodic Techno", "melodic techno"), ("Progressive House", "progressive house"), ("Tech House", "tech house"),
    ("Indie Dance", "indie dance|alternative dance|dance punk|new rave"), ("Nu Disco", "nu disco|disco|french house|post disco|italo disco|boogie|disco house|funky house"),
    ("Trance", r"(\w+ )?trance|psytrance"), ("Techno", r"(\w+ )?techno|peak time techno"), ("Drum & Bass", "drum bass|drum and bass|drum n bass|liquid funk|jungle|neurofunk|jump up"),
    ("Breaks", r"(\w+ )?breaks|breakbeat|big beat|uk garage|future garage|2 step|speed garage|bassline"), ("Electro", "electro|electroclash|electro house|electro disco"),
    ("House", r"house|(acid|chicago|garage|vocal|hip|piano|ghetto|jackin|slap|future|tropical|bass|jazzy) house|minimal|microhouse|edm"),
    ("Synth-pop", "synth ?pop|electropop|synthwave|indietronica"), ("New Wave", "new wave|post punk|darkwave|new romantic|coldwave"),
    ("Downtempo", "downtempo|trip hop|chill ?out|ambient|lounge|chillwave|lo fi|balearic"), ("Electronica", "electronica|idm|folktronica|leftfield|glitch|dubstep|future bass"),
    ("Baile Funk", "baile funk|funk carioca|brazilian funk"), ("Brasil", "mpb|bossa nova|samba|tropicalia|forro|axe"),
    ("Hip-Hop", r"hip hop|(\w+ )?rap|trap|boom bap|grime"), ("R&B & Soul", r"(\w+ )?r b|(\w+ )?soul|funk|motown"),
    ("Indie Pop", "indie pop|dream pop|bedroom pop"), ("Pop", "pop|dance pop|teen pop|art pop|europop|eurodance|sophisti pop"), ("Rock", r"([\w ]+ )?rock|(\w+ )?metal|punk|grunge|shoegaze|britpop"))]


def called(word):
    word = " ".join(re.sub(r"[\W_]+", " ", word.lower()).split())
    return next((name for name, says in SAYS if says.fullmatch(word)), None)


def shares(counts):
    size = sum(counts.values())
    return {g: n / size for g, n in counts.items()} if size else {}


def told(tags):
    """The app's genres out of the words people gave an artist."""
    counts = Counter()
    for word, n in (tags or {}).items():
        if genre := called(word):
            counts[genre] += min(n, 6)
    if len(counts) > 1 and "House" in counts:   # the word that says least
        counts["House"] *= 0.6
    return shares(counts)


def played(sets, everywhere):
    """The genres of the sets that play an artist, against how common each is. A few sets prove little."""
    n, all_sets, here, usual = sets.get("", 0), everywhere.get("", 0), Counter(), Counter()
    if not n or not all_sets:
        return {}
    for side, given in ((here, sets), (usual, everywhere)):
        for word, count in given.items():
            if word and (genre := called(word)):
                side[genre] += count
    return shares({g: ((c + 4 * usual[g] / all_sets) / (n + 4)) / (usual[g] / all_sets) ** LIFT for g, c in here.items() if usual[g]})


LIFT, TOLD = 0.45, 1.5


def of(tags, sets, everywhere):
    """How much of each genre an artist is; the shares add up to 1. Empty when nobody knows."""
    said, sum_ = told(tags), Counter()
    for genre, n in said.items():
        sum_[genre] += TOLD * n
    # DJs also play Depeche Mode. That does not make them progressive house.
    if not said or sum(n for g, n in said.items() if g in CLUB) >= 0.3:
        for genre, n in played(sets or {}, everywhere).items():
            sum_[genre] += n
    return shares(sum_)


def artists(names, rpc, songs=None):
    """{name: its genres} for names as the database writes them. `songs` gives for some a credit and a published song: the ones nobody
    asked about yet are looked up with it afterwards, and kept for everyone. No answer waits for that."""
    names = [n for n in dict.fromkeys(names) if n][:300]
    if not names:
        return {}
    try:
        kept = {r["who"]: r for r in rpc("discover_people", {"names": names})}
    except Problem:      # a database that does not have them yet
        return {}
    if new := [n for n in names if n in (songs or {}) and (kept.get(n) or {}).get("tags") is None][:100]:
        def later():
            try:
                rpc("discover_learn", {"people": learn({n: songs[n] for n in new})})
            except (OSError, ValueError, KeyError, TypeError, Problem):   # next time, then
                pass
        threading.Thread(target=later, daemon=True).start()
    everywhere = (kept.get("") or {}).get("sets") or {}
    return {n: genres for n in names if (genres := of((kept.get(n) or {}).get("tags"), (kept.get(n) or {}).get("sets"), everywhere))}


def learn(songs):
    """{name: words people gave it}, asked from ListenBrainz. An artist it does not know has none."""
    order = list(songs)
    rows = ask(LABS + "/acr-lookup/json", [{"artist_credit_name": songs[n][0], "recording_name": songs[n][1]} for n in order])
    ids = {order[r["index"]]: r["artist_mbids"][0] for r in rows if len(r.get("artist_mbids") or []) == 1}
    tags = {}
    if ids:
        for r in ask(GENRES + "/1/metadata/artist/?" + urllib.parse.urlencode({"artist_mbids": ",".join(sorted(set(ids.values()))), "inc": "tag"})):
            tags[r["artist_mbid"]] = {t["tag"]: t["count"] for t in (r.get("tag") or {}).get("artist") or [] if t.get("genre_mbid") and t["count"] > 0}
    return {n: tags.get(ids.get(n), {}) for n in order}
