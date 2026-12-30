"""Synthetic fixtures for the DJ profile evidence boundary."""
import copy
import math
import unittest

from api.src.worker.dj_profile import build_profile


SOURCE = "a" * 64
DRUMS = "b" * 64
BASS = "c" * 64


def track_info():
    return {
        "source_sha256": SOURCE,
        "sources": [
            {
                "kind": "audio",
                "origin": "analysis",
                "name": "Our audio analysis",
                "genre": "Deep House",
                "why": "áudio 0.75 @ 120 BPM",
                "energy": 7,
            },
            {"kind": "store", "name": "Beatport", "genre": "Techno", "energy": 4},
        ],
    }


def stems():
    return {
        "source_sha256": SOURCE,
        "drums_sha256": DRUMS,
        "bass_sha256": BASS,
        "sections": [
            {"start_s": 0, "end_s": 8, "drums_rms": 1, "bass_rms": 1},
            {"start_s": 8, "end_s": 16, "drums_rms": 0.1, "bass_rms": 0.5},
            {"start_s": 16, "end_s": 24, "drums_rms": 0, "bass_rms": 0},
        ],
    }


class DJProfileTests(unittest.TestCase):
    def test_valid_sources_and_provenance(self):
        profile = build_profile(SOURCE, track_info(), stems())
        self.assertEqual(profile["schema"], 1)
        self.assertEqual(profile["source_sha256"], SOURCE)
        self.assertEqual(profile["genre"], {
            "value": "Deep House", "source": "Our audio analysis",
            "origin": "analysis", "why": "áudio 0.75 @ 120 BPM",
        })
        self.assertEqual(profile["energy"], {
            "value": 7, "source": "Our audio analysis", "origin": "analysis",
        })
        self.assertEqual(profile["stems_provenance"], {
            "source_sha256": SOURCE, "drums_sha256": DRUMS, "bass_sha256": BASS,
            "thresholds": {"drums_max_fraction": 0.10, "bass_min_fraction": 0.50},
        })
        sections = profile["sections"]
        self.assertEqual([(s["start_s"], s["end_s"]) for s in sections],
                         [(0, 8), (8, 16), (16, 24)])
        self.assertEqual(sections[0]["energy_db_relative"], 0)
        self.assertAlmostEqual(sections[1]["energy_db_relative"], 10 * math.log10(0.26 / 2))
        self.assertIsNone(sections[2]["energy_db_relative"])
        self.assertEqual([s["tags"] for s in sections],
                         [[], ["drums_low_bass_present"], []])

    def test_genre_and_energy_are_independent(self):
        for why in ("tag", "", None, "prefix áudio 0.75 @ 120 BPM",
                    "áudio 0.75 @ 120 BPM suffix", "áudio 0 @ 120 BPM",
                    "áudio -0.1 @ 120 BPM", "áudio 0.75 @ 29 BPM",
                    "áudio 0.75 @ 301 BPM", "áudio NaN @ 120 BPM", True):
            with self.subTest(why=why):
                info = track_info()
                info["sources"][0]["why"] = why
                profile = build_profile(SOURCE, info, None)
                self.assertIsNone(profile["genre"])
                self.assertEqual(profile["energy"]["value"], 7)
        for value in (None, True, False, 0, 11, 7.0, "7", float("nan"), float("inf")):
            with self.subTest(energy=value):
                info = track_info()
                info["sources"][0]["energy"] = value
                profile = build_profile(SOURCE, info, None)
                self.assertEqual(profile["genre"]["value"], "Deep House")
                self.assertIsNone(profile["energy"])

    def test_aggregate_score_above_one(self):
        info = track_info()
        info["sources"][0]["why"] = "áudio 1.01 @ 120 BPM"
        self.assertEqual(build_profile(SOURCE, info, None)["genre"]["value"], "Deep House")

    def test_no_invented_genre(self):
        for genre in ("_revisar", "_Revisar", "", "  ", None, True):
            with self.subTest(genre=genre):
                info = track_info()
                info["sources"][0]["genre"] = genre
                self.assertIsNone(build_profile(SOURCE, info, None)["genre"])

    def test_audio_evidence_must_be_unique_and_current(self):
        info = track_info()
        for wrong in (None, [], {}, {"source_sha256": SOURCE, "sources": None},
                      {"source_sha256": SOURCE, "sources": [info["sources"][1]]},
                      {"source_sha256": DRUMS, "sources": info["sources"]},
                      {"source_sha256": SOURCE, "sources": info["sources"] + [info["sources"][0]]}):
            with self.subTest(wrong=wrong):
                profile = build_profile(SOURCE, wrong, stems())
                self.assertIsNone(profile["genre"])
                self.assertIsNone(profile["energy"])
                self.assertEqual(len(profile["sections"]), 3)
        for update in ({"origin": "catalog"}, {"name": ""}, {"name": "  "},
                       {"name": False}, {"kind": "store"}):
            with self.subTest(update=update):
                info = track_info()
                info["sources"][0].update(update)
                profile = build_profile(SOURCE, info, None)
                self.assertIsNone(profile["genre"])
                self.assertIsNone(profile["energy"])

    def test_stems_validation_is_independent_of_track_info(self):
        bad = [None, [], {}, {"source_sha256": SOURCE}]
        for field, value in (
            ("source_sha256", DRUMS), ("drums_sha256", SOURCE),
            ("bass_sha256", DRUMS), ("bass_sha256", "C" * 64),
            ("bass_sha256", True), ("drums_sha256", "b" * 63),
            ("sections", []), ("sections", [stems()["sections"][0]]),
        ):
            fixture = stems()
            fixture[field] = value
            bad.append(fixture)
        for field, value in (
            ("start_s", True), ("start_s", -1), ("start_s", 7),
            ("end_s", 8), ("end_s", float("inf")),
            ("drums_rms", -1), ("drums_rms", True),
            ("bass_rms", float("nan")), ("bass_rms", "0.5"),
        ):
            fixture = stems()
            fixture["sections"][1][field] = value
            bad.append(fixture)
        for field in ("drums_rms", "bass_rms"):
            fixture = stems()
            for section in fixture["sections"]:
                section[field] = 0
            bad.append(fixture)
        for fixture in bad:
            with self.subTest(fixture=fixture):
                profile = build_profile(SOURCE, track_info(), fixture)
                self.assertEqual(profile["sections"], [])
                self.assertIsNone(profile["stems_provenance"])
                self.assertEqual(profile["genre"]["value"], "Deep House")
                self.assertEqual(profile["energy"]["value"], 7)

    def test_relative_energy_and_tags_are_gain_invariant(self):
        original = stems()
        baseline = build_profile(SOURCE, None, original)["sections"]
        for scale in (0.001, 10, 10000):
            scaled = copy.deepcopy(original)
            for section in scaled["sections"]:
                section["drums_rms"] *= scale
                section["bass_rms"] *= scale
            result = build_profile(SOURCE, None, scaled)["sections"]
            self.assertEqual([s["tags"] for s in result], [s["tags"] for s in baseline])
            for actual, expected in zip(result, baseline):
                if expected["energy_db_relative"] is None:
                    self.assertIsNone(actual["energy_db_relative"])
                else:
                    self.assertAlmostEqual(actual["energy_db_relative"], expected["energy_db_relative"])


if __name__ == "__main__":
    unittest.main()
