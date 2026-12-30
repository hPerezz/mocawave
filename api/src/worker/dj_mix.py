"""Bind fresh, local mix analysis to the exact source used for DJ profiling."""

from contextlib import ExitStack
from pathlib import Path

from .dj_flac import _check_evidence, _manifest_entries, measure_flac
from .dj_profile import _finite_number, build_profile
from .dj_split import _capture


_RAW_FIELDS = {
    "duration", "bpm", "key", "camelot", "key_strength", "lufs",
    "loudness_range", "peak_db", "onset_rate", "pulse", "four_floor", "sub_pct",
    "bass_pct", "mood", "instruments", "styles", "energy", "groove",
}


def _validate_features(features):
    if not isinstance(features, dict) or features.keys() - _RAW_FIELDS:
        raise ValueError("expected raw djpipe analysis features")
    bpm = features.get("bpm")
    if not _finite_number(bpm) or not 30 <= bpm <= 300:
        raise ValueError("invalid analysis BPM")
    styles = features.get("styles")
    if not isinstance(styles, dict) or not styles:
        raise ValueError("expected analysis style probabilities")
    for label, probability in styles.items():
        if (
            not isinstance(label, str) or not label.strip()
            or not _finite_number(probability) or not 0 <= probability <= 1
        ):
            raise ValueError("invalid analysis style probability")
    if "energy" in features:
        energy = features["energy"]
        if type(energy) is not int or not 1 <= energy <= 10:
            raise ValueError("invalid analysis energy")


def analyze_profile(source_path, analyze, classify, taxonomy, *, stem_dir=None, manifest=None, ranges=None):
    """Run trusted synchronous analysis and classification against a stable mix.

    The analyzer must generate features from the supplied resolved Path on each
    call. An optional trusted v2 manifest permits local FLAC section measurements.
    """
    if not callable(analyze) or not callable(classify) or not isinstance(taxonomy, dict):
        raise ValueError("expected analyzer, classifier and taxonomy")
    stem_args = (stem_dir, manifest, ranges)
    with_stems = any(arg is not None for arg in stem_args)
    if with_stems and any(arg is None for arg in stem_args):
        raise ValueError("stem directory, manifest and ranges are required together")

    try:
        source_path = Path(source_path)
        if source_path.is_symlink():
            raise ValueError("source must not be a symbolic link")
        source_path = source_path.parent.resolve(strict=True) / source_path.name
        with ExitStack() as stack:
            source = _capture(stack, source_path)
            size, digest = source[2]
            if size <= 0:
                raise ValueError("expected a nonempty source")
            if with_stems:
                entries, _ = _manifest_entries(manifest)
                if entries["source"] != source[2]:
                    raise ValueError("stem manifest does not match source")

            features = analyze(source_path)
            _validate_features(features)
            energy = features.get("energy")
            result = classify(features, "", taxonomy)
            if (
                not isinstance(result, (tuple, list)) or len(result) != 2
                or any(not isinstance(value, str) or not value.strip() for value in result)
            ):
                raise ValueError("invalid classifier result")
            genre, why = result
            _check_evidence(source_path, *source)

            track_info = {
                "source_sha256": digest,
                "sources": [{
                    "name": "djpipe",
                    "kind": "audio",
                    "origin": "analysis",
                    "genre": genre,
                    "why": why,
                    "energy": energy,
                }],
            }
            stems = measure_flac(source_path, stem_dir, manifest, ranges) if with_stems else None
            if with_stems and stems.get("source_sha256") != digest:
                raise ValueError("stem measurements do not match source")
            profile = build_profile(digest, track_info, stems)
            if with_stems:
                _check_evidence(source_path, *source)
            return profile
    except (OSError, TypeError, OverflowError, RuntimeError, KeyError) as exc:
        raise ValueError("invalid or unavailable mix analysis evidence") from exc
