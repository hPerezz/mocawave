"""Measure local, manifest-verified FLAC stems for DJ profiling."""
from contextlib import ExitStack
import hashlib
import math
import os
from pathlib import Path
import re
import stat

_CHUNK = 65536


def _stamp(info):
    if not stat.S_ISREG(info.st_mode):
        raise ValueError("expected a regular file")
    return info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns


def _verify_digest(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{64}", value):
        raise ValueError("invalid manifest SHA-256")
    return value


def _positive_int(value):
    if type(value) is not int or value <= 0:
        raise ValueError("invalid positive integer in manifest")
    return value


def _manifest_entries(manifest):
    if not isinstance(manifest, dict) or type(manifest.get("version")) is not int or manifest["version"] != 2:
        raise ValueError("expected version 2 split manifest")
    model = manifest.get("model")
    if not isinstance(model, str) or not model.strip():
        raise ValueError("expected split model")
    rate = _positive_int(manifest.get("sample_rate"))
    source = manifest.get("source")
    if not isinstance(source, dict):
        raise ValueError("missing source evidence")
    entries = {"source": (_positive_int(source.get("size")), _verify_digest(source.get("sha256")))}
    stem_entries = manifest.get("stems")
    if not isinstance(stem_entries, list):
        raise ValueError("expected manifest stem list")
    names = set()
    filenames = set()
    for stem in stem_entries:
        if not isinstance(stem, dict):
            raise ValueError("invalid manifest stem")
        name, filename = stem.get("name"), stem.get("file")
        if (
            not isinstance(name, str) or not name.strip() or name == "source"
            or not isinstance(filename, str) or filename != name + ".flac"
            or Path(filename).name != filename or "\\" in filename
            or name in names or filename in filenames
        ):
            raise ValueError("invalid or duplicate manifest stem")
        names.add(name)
        filenames.add(filename)
        entries[name] = (_positive_int(stem.get("bytes")), _verify_digest(stem.get("sha256")))
    if not {"drums", "bass"} <= names:
        raise ValueError("expected drums and bass in manifest")
    return entries, rate


def _hash(file):
    digest = hashlib.sha256()
    file.seek(0)
    while chunk := file.read(_CHUNK):
        digest.update(chunk)
    file.seek(0)
    return digest.hexdigest()


def _open_evidence(stack, path, entry):
    if path.is_symlink():
        raise ValueError("symbolic link evidence")
    before = _stamp(path.lstat())
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    file = stack.enter_context(os.fdopen(descriptor, "rb"))
    if _stamp(os.fstat(file.fileno())) != before or before[2] != entry[0] or _hash(file) != entry[1]:
        raise ValueError("evidence does not match manifest")
    return file, before


def _check_evidence(path, file, stamp, entry):
    if _hash(file) != entry[1] or _stamp(os.fstat(file.fileno())) != stamp or _stamp(path.lstat()) != stamp:
        raise ValueError("evidence changed during measurement")


def _rms(reader, first, last, channels, np):
    reader.seek(first)
    remaining = last - first
    total = 0.0
    while remaining:
        count = min(remaining, max(1, _CHUNK // (8 * channels)))
        data = reader.read(count, dtype="float64", always_2d=True)
        if data.shape != (count, channels):
            raise ValueError("truncated FLAC data")
        total += float(np.sum(data * data, dtype=np.float64))
        remaining -= count
    return math.sqrt(total / ((last - first) * channels))


def measure_flac(source_path, stem_dir, manifest, ranges):
    """Return manifest-verified source/stem identities and section RMS."""
    try:
        import numpy as np
        import soundfile as sf

        entries, manifest_rate = _manifest_entries(manifest)
        ranges = list(ranges)
        if len(ranges) < 2:
            raise ValueError("at least two ranges required")
        stem_dir = Path(stem_dir)
        if stem_dir.is_symlink() or not stem_dir.is_dir():
            raise ValueError("expected regular stem directory")
        paths = {"source": Path(source_path), "drums": stem_dir / "drums.flac", "bass": stem_dir / "bass.flac"}
        with ExitStack() as stack:
            evidence = {name: _open_evidence(stack, path, entries[name]) for name, path in paths.items()}
            if len({stamp[:2] for _, stamp in evidence.values()}) != len(evidence):
                raise ValueError("duplicate filesystem evidence")
            readers = {}
            with ExitStack() as audio_stack:
                for name in ("drums", "bass"):
                    readers[name] = audio_stack.enter_context(sf.SoundFile(evidence[name][0]))
                drums, bass = readers["drums"], readers["bass"]
                rate, channels, frames = drums.samplerate, drums.channels, drums.frames
                if (
                    drums.format != "FLAC" or bass.format != "FLAC"
                    or (rate, channels, frames) != (bass.samplerate, bass.channels, bass.frames)
                    or rate != manifest_rate or channels <= 0 or frames <= 0
                ):
                    raise ValueError("expected aligned FLAC stems at the manifest sample rate")
                previous_end = 0
                sections = []
                for start, end in ranges:
                    if (
                        type(start) not in (int, float) or type(end) not in (int, float)
                        or not math.isfinite(start) or not math.isfinite(end)
                        or start < previous_end or end <= start or end > frames / rate
                    ):
                        raise ValueError("ranges must be finite, ordered, nonoverlapping and in bounds")
                    first, last = round(start * rate), round(end * rate)
                    if last <= first:
                        raise ValueError("range contains no sample frames")
                    sections.append({
                        "start_s": start, "end_s": end,
                        "drums_rms": _rms(drums, first, last, channels, np),
                        "bass_rms": _rms(bass, first, last, channels, np),
                    })
                    previous_end = end
            for name, path in paths.items():
                file, stamp = evidence[name]
                _check_evidence(path, file, stamp, entries[name])
        return {
            "source_sha256": entries["source"][1],
            "drums_sha256": entries["drums"][1],
            "bass_sha256": entries["bass"][1],
            "sections": sections,
        }
    except (OSError, TypeError, OverflowError, RuntimeError, ImportError) as exc:
        raise ValueError("invalid or unavailable FLAC evidence") from exc
