import copy
import hashlib
import tempfile
import unittest
from pathlib import Path

try:
    import numpy as np
    import soundfile as sf
except ImportError:
    np = sf = None

from api.src.worker.dj_pcm import measure_stems
from api.src.worker.dj_profile import build_profile


@unittest.skipUnless(sf is not None, "requires numpy and soundfile")
class FLACTests(unittest.TestCase):
    def setUp(self):
        from api.src.worker.dj_flac import measure_flac

        self.measure = measure_flac
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.root = Path(self.tmp.name)
        self.source = self.root / "source.wav"
        self.stems = self.root / "stems"
        self.stems.mkdir()
        self.rate = 8000
        self.ranges = [(0, 1), (1, 2), (2, 3)]
        self.drums = np.repeat([0.5, 0.03125, 0], self.rate)
        self.bass = np.repeat([0.25, 0.25, 0], self.rate)
        sf.write(self.source, self.drums + self.bass, self.rate, subtype="PCM_16")
        self.write_stems()

    def write_stems(self, subtype="PCM_16"):
        for name in ("drums", "bass"):
            sf.write(self.stems / f"{name}.flac", getattr(self, name),
                     self.rate, subtype=subtype)

    @staticmethod
    def digest(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def manifest(self):
        return {
            "version": 2,
            "model": "fixture",
            "source": {"size": self.source.stat().st_size, "sha256": self.digest(self.source)},
            "sample_rate": self.rate,
            "stems": [
                {"name": name, "file": file.name,
                 "bytes": file.stat().st_size, "sha256": self.digest(file)}
                for name in ("drums", "bass")
                for file in [self.stems / f"{name}.flac"]
            ],
        }

    def measure_current(self, manifest=None, ranges=None):
        return self.measure(self.source, self.stems,
                            self.manifest() if manifest is None else manifest,
                            self.ranges if ranges is None else ranges)

    def test_pcm16_equivalence_and_tags(self):
        for name in ("drums", "bass"):
            sf.write(self.root / f"{name}.wav", getattr(self, name),
                     self.rate, subtype="PCM_16")
        wav = measure_stems(self.digest(self.source), self.root / "drums.wav",
                            self.root / "bass.wav", self.ranges)
        flac = self.measure_current()
        for role in ("drums", "bass"):
            self.assertEqual(flac[f"{role}_sha256"], self.digest(self.stems / f"{role}.flac"))
        self.assertEqual(flac["source_sha256"], wav["source_sha256"])
        self.assertEqual(flac["sections"], wav["sections"])
        profile = build_profile(self.digest(self.source), None, flac)
        baseline = build_profile(self.digest(self.source), None, wav)
        self.assertEqual([s["tags"] for s in profile["sections"]],
                         [s["tags"] for s in baseline["sections"]])
        self.assertIn("drums_low_bass_present", profile["sections"][1]["tags"])

    def test_pcm24(self):
        self.drums[:] = 1 / 2**23
        self.write_stems("PCM_24")
        self.assertAlmostEqual(self.measure_current()["sections"][0]["drums_rms"],
                               1 / 2**23, places=12)

    def test_legacy_and_malformed_manifests(self):
        manifest = self.manifest()
        variants = []
        legacy = copy.deepcopy(manifest)
        legacy["version"] = 1
        legacy["source"].pop("sha256")
        for stem in legacy["stems"]:
            stem.pop("sha256")
        variants.append(legacy)
        for mutate in (lambda m: m.update(model=""),
                       lambda m: m["stems"].append(copy.deepcopy(m["stems"][0])),
                       lambda m: m["stems"][0].update(file="../drums.flac"),
                       lambda m: m["stems"][0].pop("sha256")):
            candidate = copy.deepcopy(manifest)
            mutate(candidate)
            variants.append(candidate)
        for candidate in variants:
            with self.subTest(candidate=candidate), self.assertRaises(ValueError):
                self.measure_current(candidate)

    def test_same_size_changed_source(self):
        manifest = self.manifest()
        data = bytearray(self.source.read_bytes())
        data[-1] ^= 1
        self.source.write_bytes(data)
        with self.assertRaises(ValueError):
            self.measure_current(manifest)

    def test_swapped_stems(self):
        manifest = self.manifest()
        drums = self.stems / "drums.flac"
        bass = self.stems / "bass.flac"
        drums_data, bass_data = drums.read_bytes(), bass.read_bytes()
        drums.write_bytes(bass_data)
        bass.write_bytes(drums_data)
        with self.assertRaises(ValueError):
            self.measure_current(manifest)

    def test_symlink(self):
        manifest = self.manifest()
        original = self.stems / "drums.flac"
        target = self.root / "drums.flac"
        original.rename(target)
        original.symlink_to(target)
        with self.assertRaises(ValueError):
            self.measure_current(manifest)

    def test_wrong_format_rate_frames(self):
        drums = self.stems / "drums.flac"
        for samples, rate, fmt in ((self.drums, self.rate, "WAV"),
                                   (self.drums, self.rate * 2, "FLAC"),
                                   (self.drums[:-1], self.rate, "FLAC")):
            sf.write(drums, samples, rate, format=fmt, subtype="PCM_16")
            with self.subTest(rate=rate, format=fmt, frames=len(samples)), self.assertRaises(ValueError):
                self.measure_current()

    def test_malformed_ranges(self):
        for ranges in ([(0, 1)], [(0, 1), (.5, 2)], [(0, 1), (1, 4)],
                       [(0, 1), (1, float("nan"))], [(False, 1), (1, 2)],
                       [(0, 0.00001), (1, 2)], [(0, 1), (1,)], [None, (1, 2)]):
            with self.subTest(ranges=ranges), self.assertRaises(ValueError):
                self.measure_current(ranges=ranges)


if __name__ == "__main__":
    unittest.main()
