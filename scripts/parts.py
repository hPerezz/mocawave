"""Finds when the voice sings and when the kick starts in a track, and how strong its low end is.

    python scripts/parts.py --stems <folder> [--out DJParts.json] track.flac ...

<folder> holds the separated parts of each track, named "<track>_(vocals)…" and "<track>_(drums)…", as audio-separator
writes them. Needs numpy, scipy and ffmpeg. Audio is only read. Tracks already in the file keep what is not measured here.
"""
import argparse, json, os, re, subprocess, tempfile
from pathlib import Path

import numpy as np
from scipy.signal import butter, sosfilt

RATE = 11025
LOW = butter(4, [35, 120], "band", fs=RATE, output="sos")
STEP = 0.25          # seconds per reading
QUIET = 22           # dB under the loud parts of the track: softer than this is only what separation leaves behind
PAUSE = 6            # a shorter silence is a breath between lines, not the end of the voice
SHORTEST = 1.5


def decode(path, *filters):
    run = subprocess.run(["ffmpeg", "-hide_banner", "-nostats", "-i", str(path), "-map", "0:a:0", *filters, "-ac", "1", "-ar", str(RATE), "-f", "f32le", "-"],
                         capture_output=True, check=True)
    return np.frombuffer(run.stdout, np.float32), run.stderr.decode(errors="ignore")


def level(sound, step=STEP):
    size = int(RATE * step)
    count = len(sound) // size
    return 20 * np.log10(np.sqrt((sound[:count * size].reshape(count, size) ** 2).mean(1)) + 1e-7)


def spans(on):
    found = []
    for start in np.flatnonzero(on) * STEP:
        if found and start - found[-1][1] <= PAUSE:
            found[-1][1] = start + STEP
        else:
            found.append([start, start + STEP])
    return [{"from": round(float(a), 2), "to": round(float(b), 2)} for a, b in found if b - a >= SHORTEST]


def first_kick(drums):
    """The first kick of a beat that goes on: six of the eight seconds from there have a kick as loud as the rest."""
    low = level(sosfilt(LOW, drums), 0.05)
    seconds = low[:len(low) // 20 * 20].reshape(-1, 20).max(1)
    strong = seconds > np.percentile(seconds, 80) - 6
    for second in np.flatnonzero(strong):
        if strong[second:second + 8].sum() >= 6:
            start = second * 20
            return round(float((start + np.flatnonzero(low[start:start + 20] > seconds[second] - 6)[0]) * 0.05), 2)
    return None


def measure(track, stems):
    mix, notes = decode(track, "-af", "ebur128")
    loudness = float(re.findall(r"I:\s+(-?[\d.]+) LUFS", notes)[-1])
    result = {"low": round(float(np.percentile(level(sosfilt(LOW, mix), 2), 80)) - loudness, 2)}

    def part(name):
        files = [f for f in Path(stems).iterdir() if f.name.lower().startswith(f"{track.stem}_({name})".lower())] if stems else []
        return decode(files[0])[0] if files else None
    voice, drums = part("vocals"), part("drums")
    if voice is not None:
        result["voice"] = spans(level(voice) > np.percentile(level(mix), 90) - QUIET)
    if drums is not None:
        kick = first_kick(drums)
        if kick is not None:
            result["kick"] = kick
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--stems")
    parser.add_argument("--out")
    parser.add_argument("tracks", nargs="+", type=Path)
    options = parser.parse_args()
    known = json.loads(Path(options.out).read_text()) if options.out and Path(options.out).exists() else {}
    for track in options.tracks:
        known[str(track)] = {"voice": [], "solo": [], **known.get(str(track), {}), **measure(track, options.stems)}
        print(track.name, json.dumps(known[str(track)]))
    if options.out:
        handle, temporary = tempfile.mkstemp(dir=Path(options.out).parent)
        with os.fdopen(handle, "w") as file:
            json.dump(known, file, ensure_ascii=False)
        os.replace(temporary, options.out)
