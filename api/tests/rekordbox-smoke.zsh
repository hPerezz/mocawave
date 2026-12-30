#!/bin/zsh
# The rekordbox reader end to end, through the helper, on a library made here. The real one is never opened.
set -euo pipefail
repo=${0:A:h:h:h}
reader=${MOCA_REKORDBOX_READER:-$HOME/Library/Application Support/Mocawave rekordbox}
[[ -x $reader/.venv/bin/python ]] || { echo "SKIP: run scripts/setup-rekordbox.zsh first"; exit 0; }
temp=$(mktemp -d); port=47395
trap 'kill ${maker:-} ${server:-} 2>/dev/null || true; rm -rf "$temp"' EXIT
cat > "$temp/make.py" <<'PY'
import sys, time
from datetime import datetime
from pathlib import Path
from sqlalchemy import create_engine, text
from sqlalchemy.orm import Session
from pyrekordbox.masterdb import models as m
temp = Path(sys.argv[1]); (temp / "song.wav").write_bytes(b"x")
engine = create_engine(f"sqlite:///{temp}/master.db")
with engine.connect() as link: link.execute(text("pragma journal_mode=wal")); link.execute(text("pragma wal_autocheckpoint=0"))
m.Base.metadata.create_all(engine)
def row(kind, **known):
    """rekordbox asks for a value in many columns this reader never looks at."""
    for column in kind.__table__.columns:
        if not column.nullable and column.name not in known and column.default is None:
            known[column.name] = "" if column.type.python_type is str else 0
    return kind(**known)
now = dict(created_at=datetime(2026, 1, 1), updated_at=datetime(2026, 1, 1))
session = Session(engine)
session.add(row(m.DjmdArtist, ID="7", Name="Ana", UUID="a7", **now)); session.add(row(m.DjmdKey, ID="8", ScaleName="8A", UUID="k8", **now))
for id, title, path in (("1", "One", str(temp / "song.wav")), ("2", "Two", "/Volumes/Away/two.mp3"), ("3", "Stream", "spotify:track:3")):
    session.add(row(m.DjmdContent, ID=id, Title=title, FolderPath=path, ArtistID="7", KeyID="8", BPM=12150, Length=301, UUID="c" + id, **now))
for id, seq, name, kind, parent in (("10", 2, "Loose", 0, "root"), ("11", 1, "Nights", 1, "root"), ("12", 1, " Beach ", 0, "11")):
    session.add(row(m.DjmdPlaylist, ID=id, Seq=seq, Name=name, Attribute=kind, ParentID=parent, UUID="p" + id, **now))
for n, (playlist, song, place) in enumerate((("12", "2", 1), ("12", "1", 2), ("12", "3", 3), ("10", "1", 1))):
    session.add(row(m.DjmdSongPlaylist, ID=f"s{n}", PlaylistID=playlist, ContentID=song, TrackNo=place, UUID=f"s{n}", **now))
session.commit()
(temp / "made").touch()
time.sleep(60)   # still open, as rekordbox would be, with everything in the -wal file
PY
"$reader/.venv/bin/python" "$temp/make.py" "$temp" & maker=$!
for _ in {1..100}; do [[ -f $temp/made ]] && break; sleep 0.1; done
before=$(shasum "$temp"/master.db "$temp"/master.db-wal)
export MOCA_REKORDBOX_DB="$temp/master.db" MOCA_REKORDBOX_PLAIN=1 MOCA_REKORDBOX_READER="$reader" TMPDIR="$temp/"
ask() { curl -s -m 30 -H "X-Mocawave: ${1:-1}" -d '{}' http://127.0.0.1:$port/rekordbox; }
serve() { [[ -n ${server:-} ]] && { kill $server; wait $server 2>/dev/null || true; }; MOCA_SET_AGENT_PORT=$port python3 -B "$repo/api/src/server.py" > "$temp/log" 2>&1 & server=$!; for _ in {1..50}; do curl -s -o /dev/null -H "X-Mocawave: 1" http://127.0.0.1:$port/ && break; sleep 0.1; done; }
serve
curl -fsS -m 30 -H "X-Mocawave: 1" -H "Accept: application/x-ndjson" \
    -d '{"destination":"mac","lists":[]}' http://127.0.0.1:$port/rekordbox/export > "$temp/events"
python3 - "$temp/events" <<'PY'
import json, sys
start, failed = map(json.loads, open(sys.argv[1]))
assert start["phase"] == "prepare" and failed["error"] == "export" and not failed.get("saved")
PY
ask > "$temp/answer.json"
python3 - "$temp" <<'PY'
import json, sys
temp = sys.argv[1]; found = json.load(open(temp + "/answer.json")); lists = found["playlists"]
assert [(p["id"], p["parent"], p["name"], p["folder"]) for p in lists if p["parent"] is None] == [("11", None, "Nights", True), ("10", None, "Loose", False)], found
beach = next(p for p in lists if p["id"] == "12")
assert beach["name"] == "Beach" and beach["parent"] == "11" and beach["tracks"] == ["2", "1"], beach   # its order, without the stream
assert found["tracks"]["1"] == {"path": temp + "/song.wav", "title": "One", "artist": "Ana", "seconds": 301, "bpm": 122, "key": "8A", "exists": True}, found
assert not found["tracks"]["2"]["exists"]
PY
[[ $(shasum "$temp"/master.db "$temp"/master.db-wal) == $before ]] || { echo "The library changed"; exit 1; }
[[ -z $(print -l "$temp"/mocawave-rekordbox-*(N)) ]] || { echo "The copy was left behind"; exit 1; }
[[ $(ask 0) == *forbidden* ]]
export MOCA_REKORDBOX_DB="$temp/none.db"; serve; [[ $(ask) == *no_rekordbox* ]]
print "not a database" > "$temp/broken.db"; export MOCA_REKORDBOX_DB="$temp/broken.db"; serve; [[ $(ask) == *unreadable* ]]
[[ $(cat "$temp/log") != *$temp* ]] || { echo "The log names files"; exit 1; }
export MOCA_REKORDBOX_READER="$temp/nowhere"; serve; [[ $(ask) == *no_reader* ]]
echo "PASS: rekordbox playlists, order, folders, missing files, untouched library, no copy left, and every refusal"
