"""Versions of one public song, shared by Discover and both MCP doors.

discover_like joins on the base song. To credit a particular remix we need the
actual catalogue row, and even then the catalogue collapses some cuts together.
"""
import hashlib
import re
import time
from urllib.parse import urlencode, urlsplit

import discover as d
from claude import Failure
from cloud import Problem, read

CUT = r"\b(remix|rmx|edit|rework|bootleg|vip|dub|flip|mashup|revision|reinterpretation)\b"


def field(given, name, required=False):
    value = given.get(name, "")
    if not isinstance(value, str) or len(value) > 200 or required and not d.plain(value):
        raise d.Told(f"Give a public {name} of up to 200 characters.")
    return " ".join(value.split())


def source(url):
    try:
        parts = urlsplit(url or "")
        if parts.scheme == "https" and parts.hostname and not parts.username and len(url) <= 490 and not re.search(r"[\s\\]", url):
            return url
    except ValueError:
        pass
    return None


def catalogue(cloud, base):
    # Use the authenticated DJ's permissions on the existing The Channel copy.
    params = {"select": "artist,title,names,version,shows,discover_evidence(position,discover_sets(name,url,credit,played_on))",
              "base": "eq." + base, "shows": "gt.0", "order": "shows.desc", "limit": 80,
              "discover_evidence.limit": 3, "discover_evidence.order": "set_id.desc"}
    return cloud.ask("/rest/v1/discover_tracks?" + urlencode(params), headers={"Accept-Profile": "mocawave"}, timeout=12)


def credited(track):
    return [{"set": s["name"], "url": source(s.get("url")), "on": s.get("played_on"), "credit": s.get("credit")}
            for e in track.get("discover_evidence") or [] if (s := e.get("discover_sets"))]


def matches(artist, title, seed):
    head = re.split(r"\s*[(\[]|\s[-–—]\s", title)[0]
    return (d.plain(head) == seed["base"] and d.signed(artist).intersection(seed["names"])
            and re.search(CUT, d.plain(title[len(head):])) and not re.search(d.OTHERS, d.plain(title[len(head):])))


def search(given, cloud, tell=lambda *a: None, gone=lambda: False):
    from direct import secret, versions_web
    if not isinstance(given, dict):
        raise d.Told("Give an artist and a song title.")
    artist, title, style = field(given, "artist", True), field(given, "title", True), field(given, "style")
    if secret(f"{artist} {title} {style}", cloud):
        raise d.Told("These words are marked private on this Mac.")
    tell("sets")
    seed, = d.rpc(cloud, "discover_check", {"songs": [{"artist": artist, "title": title}]})
    if not seed.get("base") or not seed.get("names"):
        raise d.Told("Give the original artist and song title.")
    title = re.split(r"\s*[(\[]|\s[-–—]\s", title)[0].strip()
    candidates, warnings, leads = {}, [], []
    pt = str(given.get("language")).startswith("pt")

    def add(who, name, **data):
        if matches(who, name, seed):
            entry = candidates.setdefault(d.plain(name), {"artist": who, "title": name})
            entry.update(data)

    try:
        for track in catalogue(cloud, seed["base"]):
            # A nameless or year-only rework can have the same DB key as the
            # original. Its set count must never be claimed for that specific cut.
            if track["version"]:
                add(track["artist"], track["title"], shows=track["shows"], seen=credited(track))
            elif matches(track["artist"], track["title"], seed):
                leads.append(track["title"])
    except Problem as error:
        warnings.append(str(error))
    if gone():
        raise Failure("gone", "Search cancelled.")
    tell("check")
    releases = d.results(f"{artist} {title} remix", time.monotonic() + 3, limit=50)
    if releases is None:
        warnings.append("A Apple Music não respondeu." if pt else "Apple Music did not answer.")
    for track in releases or []:
        if track.get("kind") == "song" and not re.search(d.OTHERS, d.plain(track.get("collectionName"))):
            add(track.get("artistName") or "", track.get("trackName") or "", release=track)

    # Public credits verified by hand. No personal search history or wishlist
    # is used to build this file. Keep these URLs even if web search finds a repost.
    for credit in read(d.SKILL.with_name("versions.json"), []):
        if source(credit["page"]):
            add(credit["artist"], credit["title"], page=credit["page"], tag=credit["tag"],
                why=credit["tag"] + " · " + credit["source"])

    idea = ""
    if given.get("web") is True:
        try:
            answer = versions_web(artist, title, style, given.get("language"), [*leads, *(c["title"] for c in candidates.values())], cloud, tell, gone)
            for pick in answer["picks"]:
                if source(pick["page"]) and not candidates.get(d.plain(pick["title"]), {}).get("tag"):
                    add(pick["artist"], pick["title"], page=pick["page"], why=" ".join(pick["why"].split())[:140])
            if any("page" in c and "tag" not in c for c in candidates.values()):
                idea = answer["idea"][:180]
            else:
                warnings.append("Nenhuma página confirmou outra versão." if pt else "No additional version confirmed on the web.")
        except Failure as error:
            if error.code == "gone":
                raise
            warnings.append(str(error))

    tell("check")
    # Check ownership and feedback in one batch. Reuse the one store response
    # instead of spending a whole minute querying the store for each remix.
    def rank(candidate):
        tag = d.plain(candidate.get("tag"))
        requested = tag and d.within(tag, d.plain(style))
        return (not requested, "page" not in candidate, bool(style and tag))
    items = sorted(candidates.values(), key=rank)[:40]
    sent = [{"artist": c["artist"], "title": c["title"]} for c in items]
    rows = d.rpc(cloud, "discover_check", {"songs": sent}) if sent else []
    found, seen, cache = [], set(), {}
    for item, row in zip(items, rows):
        if (row.get("base") != seed["base"] or not set(row.get("names") or []) & set(seed["names"])
                or row.get("have") or row.get("answer") in ("pass", "keep", "have", "not_now")):
            continue
        row.setdefault("version", "")
        identity = row["version"] or d.plain(item["title"])
        if identity in seen:
            continue
        seen.add(identity)
        release = item.get("release")
        link = item.get("page")
        if release:
            shop = d.best(dict(row, names_shown=item["artist"], title_shown=item["title"]), [release])
            if shop and shop["same"] and row["version"]:
                cache[d.key(row)] = shop
            link = link or source(release.get("trackViewUrl"))
        evidence = item.get("seen", [])
        link = link or next((s["url"] for s in evidence if s["url"]), None)
        token = d.plain(artist) + "|" + d.plain(item["title"])
        found.append({"id": "v" + hashlib.sha256(token.encode()).hexdigest()[:16],
                      "artist": item["artist"], "title": item["title"], "page": link, "why": item.get("why"),
                      "beside": 0, "same_set": 0, "shows": item.get("shows", 0), "seen": evidence,
                      "from": "web" if item.get("page") or not evidence else "sets",
                      "have_version": row.get("have_version")})
    d.remember(cache, cloud)
    unconfirmed = [name for name in leads if d.plain(name) not in candidates]
    if unconfirmed:
        label = "Pista do catálogo, versão a confirmar" if pt else "Catalogue lead, version unconfirmed"
        warnings.append(label + " — " + ", ".join(unconfirmed[:3]))
    return {"idea": " ".join(filter(None, [idea, *warnings])), "found": found}


def describe(given, cloud):
    result = search(given, cloud)
    lines = [result["idea"]] if result["idea"] else []
    for row in result["found"]:
        lines.append(" | ".join(filter(None, [d.song(row), row["why"], row["page"]])))
        for show in row["seen"]:
            lines.append("  " + " | ".join(filter(None, [show["set"], show["url"], show["credit"]])))
    if not result["found"]:
        lines.append("No new verified versions here. Check the artist's uploads and tracklists.")
    term = urlencode({"q": f"{given['artist']} {given['title']} remix"})
    lines += ["Search links only, not evidence:", "https://soundcloud.com/search/sounds?" + term,
              "https://bandcamp.com/search?" + term,
              "Verify the exact credit on the source before attributing a play or saying unreleased. Save by artist, full title and source link."]
    return "\n".join(lines)
