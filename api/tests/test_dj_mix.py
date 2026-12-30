"""Offline synthetic fixtures for the source-bound DJ mix orchestrator."""
import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import Mock

from api.src.worker.dj_mix import analyze_profile

try:
    import numpy as np
    import soundfile as sf
except ImportError:
    np = sf = None


class DJMixTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        self.source = self.root / "mix.wav"
        self.source.write_bytes(b"synthetic audio evidence")
        self.taxonomy = {"Deep House": {}}

    @staticmethod
    def features():
        return {"bpm": 120, "styles": {"Deep House": 0.75}, "energy": 7}

    def classify(self, features, tag, taxonomy):
        self.assertEqual(features, self.features())
        self.assertEqual(tag, "")
        self.assertIs(taxonomy, self.taxonomy)
        return "Deep House", "áudio 0.75 @ 120 BPM"

    def analyze(self, path):
        self.assertEqual(path, self.source.resolve())
        return self.features()

    def run_profile(self, analyze=None, classify=None, **kwargs):
        return analyze_profile(self.source, analyze or self.analyze,
                               classify or self.classify, self.taxonomy, **kwargs)

    def test_source_bound_profile_without_stems(self):
        result = self.run_profile()
        self.assertEqual(result["source_sha256"], hashlib.sha256(self.source.read_bytes()).hexdigest())
        self.assertEqual(result["genre"]["value"], "Deep House")
        self.assertEqual(result["genre"]["origin"], "analysis")
        self.assertEqual(result["genre"]["why"], "áudio 0.75 @ 120 BPM")
        self.assertEqual(result["energy"]["value"], 7)
        self.assertEqual(result["sections"], [])
        self.assertIsNone(result["stems_provenance"])

    def test_same_size_mutation_during_analysis(self):
        def mutate(path):
            path.write_bytes(b"x" * path.stat().st_size)
            return self.features()

        with self.assertRaises((ValueError, RuntimeError, OSError)):
            self.run_profile(analyze=mutate)

    def test_same_size_mutation_during_classification(self):
        def mutate(features, tag, taxonomy):
            self.source.write_bytes(b"x" * self.source.stat().st_size)
            return self.classify(features, tag, taxonomy)

        with self.assertRaises((ValueError, RuntimeError, OSError)):
            self.run_profile(classify=mutate)

    def test_replacement_during_analysis_with_identical_bytes(self):
        def replace(path):
            replacement = self.root / "replacement.wav"
            replacement.write_bytes(path.read_bytes())
            replacement.replace(path)
            return self.features()

        with self.assertRaises((ValueError, RuntimeError, OSError)):
            self.run_profile(analyze=replace)

    def test_manifest_mismatch_rejected_before_analysis(self):
        analyzer = Mock(side_effect=AssertionError("analysis must not run"))
        manifest = {
            "version": 2,
            "model": "fixture",
            "sample_rate": 8000,
            "source": {"sha256": "a" * 64, "size": self.source.stat().st_size},
            "stems": [
                {"name": role, "file": f"{role}.flac", "bytes": 1, "sha256": digest * 64}
                for role, digest in (("drums", "b"), ("bass", "c"))
            ],
        }
        with self.assertRaisesRegex(ValueError, "stem manifest does not match source"):
            self.run_profile(analyze=analyzer, stem_dir=self.root, manifest=manifest,
                             ranges=[(0, 1), (1, 2)])
        analyzer.assert_not_called()

    def test_tag_reason_has_no_genre_but_preserves_energy(self):
        result = self.run_profile(classify=lambda *_: ("Deep House", "tag"))
        self.assertIsNone(result["genre"])
        self.assertEqual(result["energy"]["value"], 7)

    def test_energy_is_optional(self):
        features = self.features()
        del features["energy"]
        result = self.run_profile(analyze=lambda _: features,
                                  classify=lambda *_: ("Deep House", "áudio 0.75 @ 120 BPM"))
        self.assertEqual(result["genre"]["value"], "Deep House")
        self.assertIsNone(result["energy"])

    def test_non_audio_analyzer_payloads_rejected(self):
        for payload in (
            None, [], {},
            {"genre": "Deep House", "tag": "Deep House"},
            {"source_sha256": "a" * 64, "sources": [{"kind": "audio"}]},
            {**self.features(), "origin": "catalog"},
            {**self.features(), "tag": "Deep House"},
            {**self.features(), "styles": {"Deep House": float("nan")}},
            {**self.features(), "bpm": True},
            {**self.features(), "energy": "7"},
        ):
            with self.subTest(payload=payload):
                classifier = Mock(side_effect=AssertionError("classification must not run"))
                with self.assertRaises(ValueError):
                    self.run_profile(analyze=lambda _: payload, classify=classifier)
                classifier.assert_not_called()

    def test_partial_stem_arguments_rejected(self):
        analyzer = Mock(side_effect=AssertionError("analysis must not run"))
        with self.assertRaises(ValueError):
            self.run_profile(analyze=analyzer, stem_dir=self.root)
        analyzer.assert_not_called()

    @unittest.skipUnless(sf is not None, "requires numpy and soundfile")
    def test_real_split_and_measurement(self):
        from api.src.worker.dj_flac import measure_flac
        from api.src.worker.dj_profile import build_profile
        from api.src.worker.dj_split import run_split

        rate = 8000
        stem_dir = self.root / "split"
        roles = ("vocals", "drums", "bass", "guitar", "piano", "other")
        samples = {role: np.full(rate * 3, 0.0625 * (index + 1))
                   for index, role in enumerate(roles)}
        samples["drums"][rate:2 * rate] = 0.005
        sf.write(self.source, samples["drums"] + samples["bass"], rate, subtype="PCM_16")

        def separate(source, output):
            self.assertEqual(source, self.source)
            for role, signal in samples.items():
                sf.write(output / f"{role}.flac", signal, rate, subtype="PCM_16")

        manifest = run_split(self.source, stem_dir, "fixture", separate)
        ranges = [(0, 1), (1, 2), (2, 3)]
        result = self.run_profile(stem_dir=stem_dir, manifest=manifest, ranges=ranges)
        measured = measure_flac(self.source, stem_dir, manifest, ranges)
        expected = build_profile(manifest["source"]["sha256"], None, measured)
        self.assertEqual(result["sections"], expected["sections"])
        self.assertEqual(result["stems_provenance"], expected["stems_provenance"])
        self.assertIn("drums_low_bass_present", result["sections"][1]["tags"])
        self.assertEqual(result["genre"]["value"], "Deep House")
        self.assertEqual(result["energy"]["value"], 7)


if __name__ == "__main__":
    unittest.main()
