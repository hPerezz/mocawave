#!/bin/zsh
# The same audio keeps its id under another name and other tags; other audio gets another.
set -euo pipefail
repo=${0:A:h:h:h}; t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
ff() { ffmpeg -nostdin -v error -y "$@"; }
for note in 220 330; do ff -f lavfi -i "sine=$note:duration=3" -ac 2 "$t/$note.wav"; done
for kind in wav aiff flac mp3; do
  for note in 220 330; do ff -i "$t/$note.wav" -map_metadata -1 "$t/$note-plain.$kind"; done
  extra=(); [[ $kind == mp3 ]] && extra=(-write_id3v1 1 -id3v2_version 3); [[ $kind == aiff ]] && extra=(-write_id3v2 1)
  ff -i "$t/220-plain.$kind" -c copy -metadata title="Another name altogether" -metadata artist="Somebody" $extra "$t/tagged.$kind"
done
PYTHONDONTWRITEBYTECODE=1 python3 - "$repo/scripts" "$t" <<'PY'
import sys
sys.path.insert(0, sys.argv[1]); t = sys.argv[2]
from audio_id import audio_id, track_id
for kind in ("wav", "aiff", "flac", "mp3"):
    plain, tagged, other = (audio_id(f"{t}/{n}.{kind}") for n in ("220-plain", "tagged", "330-plain"))
    assert plain and plain.startswith(kind + ":"), (kind, plain)
    assert open(f"{t}/220-plain.{kind}", "rb").read() != open(f"{t}/tagged.{kind}", "rb").read(), kind
    assert plain == tagged, (kind, plain, tagged)
    assert plain != other and track_id(plain) != track_id(other), kind
data = open(f"{t}/220-plain.mp3", "rb").read()
ape = b"APETAGEX" + (2000).to_bytes(4, "little") + (32).to_bytes(4, "little") + (0).to_bytes(4, "little") + (0).to_bytes(4, "little") + bytes(8)
open(f"{t}/ape.mp3", "wb").write(b"ID3\x04\0\0\0\0\0\x0a" + bytes(10) + bytes(700) + data[data.index(b"\xff\xfb"):] + ape + b"TAG" + bytes(125))
assert audio_id(f"{t}/ape.mp3") == audio_id(f"{t}/220-plain.mp3")
open(f"{t}/text.mp3", "w").write("not music at all")
assert audio_id(f"{t}/text.mp3") is None
print("PASS: a recording keeps its id whatever its name and tags")
PY
