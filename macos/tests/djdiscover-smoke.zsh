#!/bin/zsh
# The Discover screen without a window: what it asks Moca, what stays on screen after an answer, and the way back.
set -euo pipefail
repo=${0:A:h:h:h}; M=$repo/macos/Mocawave; temp=$(mktemp -d); trap 'kill $moca 2>/dev/null || true; rm -rf "$temp"' EXIT
cat > "$temp/moca.py" <<'PY'
import json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
log = open(sys.argv[2], "a", buffering=1)
kept = [{"artist": "Old", "title": "One"}]
class Moca(BaseHTTPRequestHandler):
    def log_message(self, *_): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"]))); name = self.path.rsplit("/", 1)[1]
        assert self.headers["X-Mocawave"] == "1"
        log.write(json.dumps([name, body], sort_keys=True) + "\n")
        status, answer = 200, {}
        if name == "find" and body["look"] == "artists": status, answer = 502, {"error": "signed_out", "message": "Sign in to use the cloud."}
        elif name == "find": answer = {"known": len(body["tracks"]), "found": [{"id": f"d{n}", "artist": f"A{n}", "title": f"T{n}", "beside": 0, "same_set": 1, "shows": 2, "seen": [{"set": "2024-04-06 - Someone - A Mix"}]} for n in range(30)]}
        elif name == "kept": answer = {"kept": kept}
        elif name == "shop": answer = {"tracks": [{"state": "same", "link": "https://shop.example/" + t["id"], "seconds": 200} if "id" in t else {"state": "none"} for t in body["tracks"]]}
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
        let discover = DJDiscover(), track = URL(fileURLWithPath: "/x/song.wav")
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
        print("PASS: new music is listed, answered, taken back and kept")
    }
}
SWIFT
port=$((49000 + RANDOM % 900)); python3 "$temp/moca.py" $port "$temp/log" & moca=$!
# The pretend Moca answers on another port.
sed "s/47324/$port/" $M/DJSetAgent.swift > "$temp/DJSetAgent.swift"
swiftc -parse-as-library -swift-version 5 -default-isolation MainActor -target arm64-apple-macosx12.0 -module-cache-path "$temp/cache" \
  $M/{DJDiscover,DJPlaylist,DJTags,DJSound,DJLiveSet,DJSetSchedule,DJTimedSet,DJAnalysisQueue,Camelot,DJTrackSignals,DJCueCode,DJRekordboxLibrary,DJWaveformReader}.swift "$temp/DJSetAgent.swift" "$temp/Fixture.swift" -o "$temp/fixture"
"$temp/fixture"
python3 - "$temp/log" <<'PY'
import json, sys
calls = [json.loads(l) for l in open(sys.argv[1])]
said = [c[1]["tracks"][0] for c in calls if c[0] == "answer"]
assert [(s.get("id") or s["title"], s["answer"]) for s in said] == [("d0", "keep"), ("d1", "pass"), ("d1", "undo"), ("d1", "pass"), ("d9", "keep"), ("T0", "undo"), ("T5", "keep"), ("d6", "keep"), ("One", "keep"), ("d7", "keep"), ("One", "keep")], said
assert [s.get("lists") for s in said[-4:]] == [["Remix ideas"], ["Remix ideas"], ["Afro"], None] and said[-1]["out_of"] == ["Remix ideas"], said[-4:]
assert [c[1] for c in calls if c[0] == "renamed"] == [{"list": "Remix ideas", "new_name": "Edits"}, {"list": "Edits", "new_name": ""}]
assert said[0]["link"] == "https://shop.example/d0" and said[3]["reason"] == "not my style"
finds = [c[1] for c in calls if c[0] == "find"]
assert [len(f["tracks"]) for f in finds] == [2, 1, 1, 2] and [f["look"] for f in finds] == ["vibe", "vibe", "artists", "vibe"], finds
assert all(len(c[1]["tracks"]) <= 4 for c in calls if c[0] == "shop")
PY
