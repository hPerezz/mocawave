#!/bin/zsh
# The Discover screen without a window: what it asks Moca, what stays on screen after an answer, and the way back.
set -euo pipefail
repo=${0:A:h:h:h}; M=$repo/macos/Mocawave; temp=$(mktemp -d); trap 'kill $moca 2>/dev/null || true; rm -rf "$temp"' EXIT
cat > "$temp/moca.py" <<'PY'
import json, sys, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
log = open(sys.argv[2], "a", buffering=1)
kept = [{"artist": "Old", "title": "One"}]
class Moca(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_GET(self):
        data = json.dumps({"listener": "chatgpt", "key": False, "astra": True, "claude": True, "ears": False, "ffmpeg": True, "director": True}).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
    def direct(self, body):
        self.send_response(200); self.send_header("Content-Type", "application/x-ndjson"); self.send_header("Connection", "close"); self.end_headers(); self.close_connection = True
        def send(**event): self.wfile.write(json.dumps(event).encode() + b"\n"); self.wfile.flush()
        send(type="step", step="read", words=""); time.sleep(0.15); send(type="step", step="web", words="small label"); time.sleep(0.15)
        if "versions" in body:
            return send(type="done", idea="", found=[{"id":"v1", "artist":"Band", "title":"Song (Mett Remix)", "page":"https://soundcloud.com/example/edit", "from":"web", "shows":0, "same_set":0, "beside":0}])
        if body["name"] == "empty plan": return send(type="error", error="plan_limit", message="Your ChatGPT plan reached its limit. Nothing was charged.", until=1900000000)
        if body["name"] == "slow":
            time.sleep(1)
        n = len(body["again"])
        send(type="done", idea="They share a groove", found=[{"id": f"a{n}", "artist": "Web", "title": f"Find {n}", "beside": 0, "same_set": 0, "shows": 0, "why": "Same label", "page": "https://label.example/1", "from": "web"},
            {"id": "d12", "artist": "A12", "title": "T12", "beside": 0, "same_set": 1, "shows": 2, "why": "Played beside it", "from": "sets"}])
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"]))); name = self.path.rsplit("/", 1)[1]
        assert self.headers["X-Mocawave"] == "1"
        log.write(json.dumps([name, body], sort_keys=True) + "\n")
        if name == "direct": return self.direct(body)
        status, answer = 200, {}
        if name == "find" and body["look"] == "artists": status, answer = 502, {"error": "signed_out", "message": "Sign in to use the cloud."}
        elif name == "find" and body["page"]: answer = {"known": 0, "found": [{"id": f"p{n}", "artist": f"P{n}", "title": f"Q{n}", "beside": 0, "same_set": 1, "shows": 2} for n in range(12)], "next": None}
        elif name == "find" and not any(t["path"] for t in body["tracks"]): answer = {"known": 1, "found": [{"id": f"n{body['tracks'][0]['title']}{n}", "artist": f"N{n}", "title": body["tracks"][0]["title"] + str(n), "beside": 1, "same_set": 1, "shows": 2} for n in range(8)]}
        elif name == "find": answer = {"next": 1, "known": len(body["tracks"]), "found": [{"id": f"d{n}", "artist": f"A{n}", "title": f"T{n}", "beside": 0, "same_set": 1, "shows": 2, "seen": [{"set": "2024-04-06 - Someone - A Mix"}]} for n in range(30)]}
        elif name == "kept": answer = {"kept": kept}
        elif name == "shop": answer = {"tracks": [{"state": "same", "link": "https://shop.example/" + t["id"], "seconds": 200} if "id" in t else {"state":"other", "preview":"https://example.org/wrong", "link":"https://example.org/wrong"} if t.get("title") == "Song (Mett Remix)" else {"state": "none"} for t in body["tracks"]]}
        elif name == "list":
            log.write(json.dumps(["renamed", body]) + "\n")
            for k in kept: k["lists"] = sorted({body["new_name"] if l == body["list"] else l for l in k.get("lists", [])} - {""})
            answer = {"tracks": 1}
        elif name == "answer":
            for t in body["tracks"]:
                title = t.get("title") or "T" + t["id"][1:]
                if t.get("id") != "d9":
                    was = next((k.get("lists", []) for k in kept if k["title"] == title), [])
                    kept[:] = [{"artist": "A" + title[1:] if title != "One" else "Old", "title": title, "have": title == "T7", "lists": sorted({*was, *t.get("lists", [])} - {*t.get("out_of", [])})}] * (t["answer"] == "keep") + [k for k in kept if k["title"] != title]
            answer = {"saved": [t.get("id") != "d9" for t in body["tracks"]]}
        data = json.dumps(answer).encode(); self.send_response(status); self.send_header("Content-Length", str(len(data))); self.end_headers(); self.wfile.write(data)
ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Moca).serve_forever()
PY
cat > "$temp/Fixture.swift" <<'SWIFT'
import Foundation

@main struct Fixture {
    @MainActor static func main() async throws {
        let discover = DJDiscover(follows: false), track = URL(fileURLWithPath: "/x/song.wav")
        discover.files = { start in start == .library ? [["path": "/x/a.wav"], ["path": "/x/b.wav"]] : [["path": "/x/song.wav"]] }
        func settled() async { for _ in 0..<200 { try? await Task.sleep(nanoseconds: 10_000_000); if !discover.busy, !discover.kept.isEmpty || discover.problem != nil { return } } }
        func pause() async { try? await Task.sleep(nanoseconds: 200_000_000) }
        discover.appear(); precondition(discover.busy)
        await settled()
        precondition(discover.known == 2 && discover.rows.count == 30 && discover.visible.count == 20 && discover.kept.map(\.title) == ["One"])
        precondition(discover.rows[0].found?.seen?.first?.name == "Someone - A Mix (2024)")
        discover.appear(); precondition(!discover.busy, "a recent list is not asked for again")
        await discover.browse()
        precondition(discover.shop.count == 20 && discover.shop["d3"]?.link == "https://shop.example/d3")

        // An answer stays with its way back until the next one.
        discover.say(.keep, discover.rows[0])
        precondition(discover.visible[0].said == .keep && discover.kept.map(\.title) == ["T0", "One"])
        discover.say(.pass, discover.rows[1])
        // The favorite stays, beside twenty others.
        precondition(discover.visible.map(\.said).prefix(3) == [.keep, .pass, nil] && discover.visible.count == 21)
        discover.say(.undo, discover.rows[1]); precondition(discover.rows[1].said == nil)
        discover.say(.pass, discover.rows[1], why: "not my style"); discover.settle(discover.rows[1]); precondition(discover.rows.prefix(2).map(\.id) == ["d0", "d2"])
        // What could not be saved comes back as it was, and says so.
        discover.say(.keep, discover.rows.first { $0.id == "d9" }!); await pause()
        precondition(discover.rows.first { $0.id == "d9" }?.said == nil && discover.problem != nil && !discover.kept.contains { $0.title == "T9" }, "\(discover.kept.map(\.title))")

        discover.showsKept = true
        discover.say(.undo, discover.kept[0]); precondition(discover.visible.map(\.title) == ["One"] && discover.rows[0].said == nil, "the heart goes out in both lists")
        await pause()

        // Saved by the chat while the screen is open: it is in the favorites, and its heart is on.
        discover.showsKept = false
        guard try await DJSetAgent.say(["artist": "A5", "title": "T5", "answer": "keep"]) else { fatalError() }
        discover.refresh(); await pause()
        precondition(discover.kept.map(\.title) == ["T5", "One"] && discover.rows.first { $0.id == "d5" }?.said == .keep)

        // Lists: a new one from a row that was not a favorite yet, the same name in another case, out of one, a new name.
        discover.put(discover.rows.first { $0.id == "d6" }!, in: "  Remix   ideas "); discover.put(discover.kept.first { $0.title == "One" }!, in: "remix IDEAS")
        precondition(discover.lists == ["Remix ideas"] && discover.rows.first { $0.id == "d6" }?.said == .keep && discover.inside("Remix ideas").count == 2 && discover.inside(nil).count == 3)
        discover.put(discover.rows.first { $0.id == "d7" }!, in: "Afro"); discover.put(discover.kept[0], in: "Wishlist"); await pause(); discover.refresh(); await pause()
        precondition(discover.lists == ["Afro", "Remix ideas"] && discover.inside("Afro").first?.have == true && !discover.inside(nil).contains { $0.title == "T7" }, "what arrived stays only in its lists")
        discover.open("Remix ideas"); precondition(discover.visible.count == 2 && discover.showsKept)
        discover.put(discover.visible.first { $0.title == "One" }!, in: "Remix ideas", false); precondition(discover.visible.map(\.title) == ["T6"])
        discover.rename("Remix ideas", to: "Edits"); precondition(discover.list == "Edits" && discover.visible.map(\.title) == ["T6"])
        await pause(); discover.refresh(); await pause(); precondition(discover.lists == ["Afro", "Edits"] && discover.problem == nil)
        discover.rename("Edits", to: nil); precondition(discover.list == nil && discover.inside(nil).contains { $0.title == "T6" })
        discover.files = { start in if case .list(let name) = start { return discover.inside(name).map { ["path": "", "title": $0.title] } }; return start == .library ? [["path": "/x/a.wav"], ["path": "/x/b.wav"]] : [["path": "/x/song.wav"]] }
        await pause()

        // From one track, and what is said when nobody is signed in.
        discover.begin(.track(track)); await pause(); precondition(!discover.showsKept && discover.known == 1 && discover.start == .track(track))
        discover.turn(look: .artists); await pause()
        precondition(discover.problem?.code == "signed_out" && discover.rows.isEmpty && !discover.busy)
        discover.begin(.library); await pause(); precondition(discover.look == .vibe && discover.problem == nil && !discover.rows.isEmpty)
        precondition(!discover.space() && discover.playing == nil)

        // What the style brought is not in the sets, so it goes by its names.
        let fresh = { (id: String) in DJDiscover.Row(id: id, artist: "A", title: "T", found: .init(id: id, artist: "A", title: "T", beside: 0, same_set: 0, shows: 0, like: "B")) }
        precondition(fresh("s12").name == ["artist": "A", "title": "T"] && fresh("d12").name == ["id": "d12"])
        // The screen itself: the wishlist counts, a heart brings its neighbours under it, and the end brings the next page.
        let main = DJDiscover(); main.files = discover.files
        main.load(); for _ in 0..<200 { try? await Task.sleep(nanoseconds: 10_000_000); if !main.busy { break } }; await pause()
        precondition(main.visible.count == 20 && main.rows.count == 30)
        main.say(.keep, main.rows[2]); main.say(.keep, main.rows[3]); precondition(main.growing)
        for _ in 0..<300 { try? await Task.sleep(nanoseconds: 10_000_000); if !main.growing { break } }
        precondition(main.arrived == 1 && main.rows[4...8].allSatisfy { $0.id.hasPrefix("nT2") } && main.rows[9].id == "d4", "\(main.rows.map(\.id))")
        precondition(main.rows.count == 38 && Set(main.rows.map(\.id)).count == 38 && main.visible.contains { $0.id == "d19" }, "nothing on screen goes away")
        main.reach(main.rows[0]); precondition(!main.growing, "only the last one")
        main.reach(main.visible.last!); for _ in 0..<200 where main.growing { try? await Task.sleep(nanoseconds: 10_000_000) }
        precondition(main.rows.count == 50 && main.rows.last?.id == "p11" && main.visible.count > 40)
        main.reach(main.visible.last!); precondition(!main.growing, "there is no other page")
        // Loved in the chat meanwhile: the same.
        guard try await DJSetAgent.say(["artist": "Chat", "title": "Tchat", "answer": "keep"]) else { fatalError() }
        main.refresh(); for _ in 0..<400 { try? await Task.sleep(nanoseconds: 10_000_000); if main.arrived == 2 { break } }
        precondition(main.arrived == 2 && main.rows[0].id.hasPrefix("nTchat"), "\(main.rows.prefix(3).map(\.id))")
        // A heart taken back before the search brings nothing.
        main.say(.keep, main.rows[0]); main.say(.undo, main.rows[0]); try? await Task.sleep(nanoseconds: 1_600_000_000)
        precondition(main.arrived == 2 && !main.growing)
        // Astra: only when asked in the Discover screen, first in the list, with its reason. What the sets had too goes up and is not twice.
        let guided = DJDiscover(); guided.files = discover.files; guided.brief = { _ in ("My folder", [["path": "/x/a.wav", "sound": "Dub Chords. Slow."]]) }
        guided.ask(); precondition(guided.step == nil, "nothing is asked before the helper says that it can")
        guided.appear(); for _ in 0..<200 { try? await Task.sleep(nanoseconds: 10_000_000); if !guided.busy, guided.directs { break } }
        precondition(guided.directs && guided.step == nil && guided.idea == nil)
        func done(_ one: DJDiscover) async { for _ in 0..<400 { try? await Task.sleep(nanoseconds: 10_000_000); if one.step == nil { return } } }
        guided.ask(); precondition(guided.step?.step == "read")
        for _ in 0..<100 where guided.step?.step == "read" { try? await Task.sleep(nanoseconds: 5_000_000) }
        precondition(guided.step == .init(step: "web", words: "small label"), "\(String(describing: guided.step))")
        await done(guided)
        precondition(guided.rows.prefix(3).map(\.id) == ["a0", "d12", "d0"] && guided.rows.count == 31 && guided.idea == "They share a groove" && guided.rows[0].found?.why == "Same label", "\(guided.rows.prefix(4).map(\.id))")
        precondition(guided.rows[0].name == ["artist": "Web", "title": "Find 0"])
        guided.ask(); await done(guided); precondition(guided.rows.prefix(3).map(\.id) == ["a2", "d12", "a0"] && Set(guided.rows.map(\.id)).count == guided.rows.count, "\(guided.rows.prefix(4).map(\.id))")
        guided.say(.pass, guided.rows[0])     // a heart would bring its neighbours while this waits
        // The plan ran out: said, and the list of the sets stays.
        guided.brief = { _ in ("empty plan", []) }; let before = guided.rows.map(\.id)
        guided.ask(); await done(guided); precondition(guided.stopped?.isPlanLimit == true && guided.stopped?.until != nil && guided.rows.map(\.id) == before)
        // Stopped, nothing comes in later.
        guided.brief = { _ in ("slow", []) }; guided.ask(); await pause(); guided.stop(); precondition(guided.step == nil)
        try? await Task.sleep(nanoseconds: 1_500_000_000); precondition(guided.rows.map(\.id) == before && guided.stopped == nil)
        // Generate, in a set or playlist, asks Astra by itself.
        let place = DJDiscover(shown: 10, follows: false); place.files = discover.files; place.brief = { _ in ("A playlist", []) }
        place.load(); for _ in 0..<400 { try? await Task.sleep(nanoseconds: 10_000_000); if place.idea != nil { break } }
        precondition(place.rows.first?.id == "a0" && place.visible.count == 12)
        place.clear(); precondition(place.idea == nil && place.rows.isEmpty)
        guided.showVersions()
        guided.artist = "Band"; guided.title = "Song"; guided.style = "deep house"
        guided.findVersions(web: true); await done(guided)
        precondition(guided.rows.map(\.id) == ["v1"])
        await guided.browse()
        precondition(guided.shop["v1"]?.state == "other" && guided.shop["v1"]?.preview == nil)
        guided.say(.keep, guided.rows[0]); await pause()
        precondition(guided.kept[0].link == "https://soundcloud.com/example/edit" && !guided.growing)
        print("PASS: new music is listed, answered, taken back and kept")
    }
}
SWIFT
port=$((49000 + RANDOM % 900)); python3 "$temp/moca.py" $port "$temp/log" & moca=$!
# The pretend Moca answers on another port.
sed "s/47324/$port/" $M/DJSetAgent.swift > "$temp/DJSetAgent.swift"
swiftc -parse-as-library -swift-version 5 -default-isolation MainActor -target arm64-apple-macosx12.0 -module-cache-path "$temp/cache" \
  $M/{DJDiscover,DJHeardSections,DJPlaylist,DJTags,DJSound,DJLiveSet,DJSetSchedule,DJTimedSet,DJAnalysisQueue,Camelot,DJTrackSignals,DJCueCode,DJRekordboxLibrary,DJWaveformReader}.swift "$temp/DJSetAgent.swift" "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
python3 - "$temp/log" <<'PY'
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1])]
assert any(c == "direct" and body.get("versions", {}).get("style") == "deep house" and body["versions"]["web"] for c,body in calls)
assert any(c == "answer" and body["tracks"][0].get("link") == "https://soundcloud.com/example/edit" for c,body in calls)
asked = [c[1] for c in calls if c[0] == "direct" and "versions" not in c[1]]
own = lambda name: [a for a in asked if a["name"] == name]
assert [len(a["again"]) for a in own("My folder")] == [0, 2] and own("My folder")[0]["tracks"][0]["sound"] == "Dub Chords. Slow." and not own("My folder")[0]["one"], asked
assert own("A playlist")[0]["alike"] and own("A playlist")[0]["again"] == []
assert next(t for c in calls if c[0] == "answer" for t in c[1]["tracks"] if t.get("title") == "Find 2")["origin"] == "web"
mine = next(n for n, c in enumerate(calls) if c[0] == "direct" and c[1]["name"] == "My folder")     # its screen asked the sets first
calls = [c for c in calls[:max(n for n in range(mine) if calls[n][0] == "find")] if c[0] != "direct"]
end = next(n for n, c in enumerate(calls) if c[0] == "find" and c[1]["wishlist"]); after, calls = calls[end:], calls[:end]
finds = [c[1] for c in after if c[0] == "find"]
assert [[t["title"] for t in f["tracks"] if "title" in t] for f in finds] == [[], ["T2", "T3"], [], ["Tchat"]] and [f["page"] for f in finds] == [0, 0, 1, 0], finds
assert [f["alike"] for f in finds] == [False] * 4, "the library and the hearts stay with the sets"
assert len(finds[1]["skip"]) == 30 and not finds[1]["wishlist"], finds[1]
said = [c[1]["tracks"][0] for c in calls if c[0] == "answer"]
assert [(s.get("id") or s["title"], s["answer"]) for s in said] == [("d0", "keep"), ("d1", "pass"), ("d1", "undo"), ("d1", "pass"), ("d9", "keep"), ("T0", "undo"), ("T5", "keep"), ("d6", "keep"), ("One", "keep"), ("d7", "keep"), ("One", "keep")], said
assert [s.get("lists") for s in said[-4:]] == [["Remix ideas"], ["Remix ideas"], ["Afro"], None] and said[-1]["out_of"] == ["Remix ideas"], said[-4:]
assert [c[1] for c in calls if c[0] == "renamed"] == [{"list": "Remix ideas", "new_name": "Edits"}, {"list": "Edits", "new_name": ""}]
assert said[0]["link"] == "https://shop.example/d0" and said[3]["reason"] == "not my style"
finds = [c[1] for c in calls if c[0] == "find"]
assert all(f["alike"] for f in finds), "a set or playlist asks for its style too"
assert [len(f["tracks"]) for f in finds] == [2, 1, 1, 2] and [f["look"] for f in finds] == ["vibe", "vibe", "artists", "vibe"], finds
assert all(len(c[1]["tracks"]) <= 4 for c in calls if c[0] == "shop")
PY
