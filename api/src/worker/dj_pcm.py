"""Measure aligned, local, signed 16-bit PCM WAV stems."""
import array
import hashlib
import math
import os
import sys
import wave

_CHUNK = 65536


def _stamp(file):
    stat = os.fstat(file.fileno())
    return stat.st_dev, stat.st_ino, stat.st_size, stat.st_mtime_ns, stat.st_ctime_ns


def _hash(file):
    file.seek(0)
    digest = hashlib.sha256()
    while chunk := file.read(_CHUNK):
        digest.update(chunk)
    file.seek(0)
    return digest.hexdigest()


def _metadata(reader):
    if reader.getsampwidth() != 2 or reader.getcomptype() != "NONE":
        raise ValueError("expected uncompressed 16-bit PCM WAV")
    return reader.getframerate(), reader.getnchannels(), reader.getnframes()


def _rms(reader, start, end, channels):
    reader.setpos(start)
    remaining = end - start
    total = 0
    while remaining:
        count = min(remaining, _CHUNK // max(2 * channels, 1) or 1)
        raw = reader.readframes(count)
        if len(raw) != count * channels * 2:
            raise ValueError("truncated PCM data")
        samples = array.array("h")
        samples.frombytes(raw)
        if sys.byteorder != "little":
            samples.byteswap()
        total += sum(sample * sample for sample in samples)
        remaining -= count
    return math.sqrt(total / ((end - start) * channels)) / 32768


def measure_stems(source_sha256, drums_path, bass_path, ranges):
    """Return source identity and section RMS for two aligned WAV files.

    Ranges are converted to nearest sample frames. The source hash is supplied
    by the caller and does not establish stem provenance.
    """
    if not isinstance(source_sha256, str) or len(source_sha256) != 64 or any(
        c not in "0123456789abcdef" for c in source_sha256
    ):
        raise ValueError("expected lowercase SHA-256 source digest")
    ranges = list(ranges)
    if len(ranges) < 2:
        raise ValueError("at least two ranges required")
    with open(drums_path, "rb") as drums, open(bass_path, "rb") as bass:
        stamps = [_stamp(drums), _stamp(bass)]
        hashes = [_hash(drums), _hash(bass)]
        with wave.open(drums, "rb") as drums_wav, wave.open(bass, "rb") as bass_wav:
            rate, channels, frames = _metadata(drums_wav)
            if (rate, channels, frames) != _metadata(bass_wav):
                raise ValueError("stems must have matching rate, channels and frame count")
            sections = []
            previous_end = 0
            for start, end in ranges:
                if (
                    isinstance(start, bool) or isinstance(end, bool)
                    or not isinstance(start, (int, float))
                    or not isinstance(end, (int, float))
                    or not math.isfinite(start) or not math.isfinite(end)
                    or start < previous_end or end <= start or end > frames / rate
                ):
                    raise ValueError("ranges must be finite, ordered, nonoverlapping and in bounds")
                first, last = round(start * rate), round(end * rate)
                if last <= first:
                    raise ValueError("range contains no sample frames")
                sections.append({
                    "start_s": start, "end_s": end,
                    "drums_rms": _rms(drums_wav, first, last, channels),
                    "bass_rms": _rms(bass_wav, first, last, channels),
                })
                previous_end = end
        if (
            [_stamp(drums), _stamp(bass)] != stamps
            or [(s.st_dev, s.st_ino, s.st_size, s.st_mtime_ns, s.st_ctime_ns)
                for s in (os.stat(drums_path), os.stat(bass_path))] != stamps
        ):
            raise ValueError("stem changed during measurement")
    return {
        "source_sha256": source_sha256, "drums_sha256": hashes[0],
        "bass_sha256": hashes[1], "sections": sections,
    }
