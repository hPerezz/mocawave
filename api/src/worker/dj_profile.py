"""Build an offline DJ profile from source-bound analysis evidence."""

import math
import re


_SHA256 = re.compile(r"[0-9a-f]{64}")
_NUMBER = r"(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)"
_AUDIO_WHY = re.compile(rf"áudio ({_NUMBER}) @ ({_NUMBER}) BPM")
_DRUMS_MAX_FRACTION = 0.10
_BASS_MIN_FRACTION = 0.50


def _valid_digest(value):
    return isinstance(value, str) and _SHA256.fullmatch(value) is not None


def _finite_number(value):
    if type(value) not in (int, float):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:
        return False


def _mix_fields(source_sha256, track_info):
    if not isinstance(track_info, dict) or track_info.get("source_sha256") != source_sha256:
        return None, None
    sources = track_info.get("sources")
    if not isinstance(sources, list) or any(not isinstance(item, dict) for item in sources):
        return None, None

    audio = [item for item in sources if item.get("kind") == "audio"]
    if len(audio) != 1 or audio[0].get("origin") != "analysis":
        return None, None
    item = audio[0]
    name = item.get("name")
    if not isinstance(name, str) or not name.strip():
        return None, None

    provenance = {"source": name, "origin": "analysis"}
    genre = item.get("genre")
    why = item.get("why")
    genre_result = None
    if isinstance(genre, str) and genre.strip() and genre.strip().casefold() != "_revisar" and isinstance(why, str):
        match = _AUDIO_WHY.fullmatch(why)
        if match and math.isfinite(float(match[1])) and float(match[1]) > 0 and 30 <= float(match[2]) <= 300:
            genre_result = {"value": genre, **provenance, "why": why}

    energy = item.get("energy")
    energy_result = None
    if type(energy) is int and 1 <= energy <= 10:
        energy_result = {"value": energy, **provenance}
    return genre_result, energy_result


def _log_power(drums, bass):
    """Log10 of summed RMS squared, without squaring extreme amplitudes."""
    peak = max(drums, bass)
    if peak == 0:
        return None
    return 2 * math.log10(peak) + math.log10((drums / peak) ** 2 + (bass / peak) ** 2)


def _stem_fields(source_sha256, stems):
    if not isinstance(stems, dict) or stems.get("source_sha256") != source_sha256:
        return [], None
    drums_sha256 = stems.get("drums_sha256")
    bass_sha256 = stems.get("bass_sha256")
    if not all(map(_valid_digest, (drums_sha256, bass_sha256))):
        return [], None
    if len({source_sha256, drums_sha256, bass_sha256}) != 3:
        return [], None

    raw = stems.get("sections")
    if not isinstance(raw, list) or len(raw) < 2:
        return [], None
    rows = []
    previous_end = 0
    for item in raw:
        if not isinstance(item, dict):
            return [], None
        start, end, drums, bass = (item.get(key) for key in ("start_s", "end_s", "drums_rms", "bass_rms"))
        if not all(map(_finite_number, (start, end, drums, bass))):
            return [], None
        if start < previous_end or end <= start or drums < 0 or bass < 0:
            return [], None
        rows.append((start, end, drums, bass))
        previous_end = end

    drums_max = max(row[2] for row in rows)
    bass_max = max(row[3] for row in rows)
    if drums_max == 0 or bass_max == 0:
        return [], None

    log_powers = [_log_power(drums, bass) for _, _, drums, bass in rows]
    peak_log_power = max(power for power in log_powers if power is not None)
    sections = []
    for (start, end, drums, bass), log_power in zip(rows, log_powers):
        tags = []
        if drums / drums_max <= _DRUMS_MAX_FRACTION and bass / bass_max >= _BASS_MIN_FRACTION:
            tags.append("drums_low_bass_present")
        sections.append({
            "start_s": start,
            "end_s": end,
            "energy_db_relative": None if log_power is None else 10 * (log_power - peak_log_power),
            "tags": tags,
        })

    provenance = {
        "source_sha256": source_sha256,
        "drums_sha256": drums_sha256,
        "bass_sha256": bass_sha256,
        "thresholds": {
            "drums_max_fraction": _DRUMS_MAX_FRACTION,
            "bass_min_fraction": _BASS_MIN_FRACTION,
        },
    }
    return sections, provenance


def build_profile(source_sha256, track_info, stems):
    """Independently accept source-bound mix evidence and valid stem sections."""
    profile = {
        "schema": 1,
        "source_sha256": source_sha256 if _valid_digest(source_sha256) else None,
        "genre": None,
        "energy": None,
        "sections": [],
        "stems_provenance": None,
    }
    if not _valid_digest(source_sha256):
        return profile

    profile["genre"], profile["energy"] = _mix_fields(source_sha256, track_info)
    profile["sections"], profile["stems_provenance"] = _stem_fields(source_sha256, stems)
    return profile
