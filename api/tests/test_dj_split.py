"""Offline synthetic fixtures for locally verified split manifests."""
import hashlib
import json
import math
import tempfile
import unittest
from pathlib import Path

try:
    import numpy as np
    import soundfile as sf
except ImportError:
    np = sf = None

from api.src.worker.dj_flac import measure_flac
from api.src.worker.dj_profile import build_profile


ROLES = ("vocals", "drums", "bass", "guitar", "piano", "other")


@unittest.skipUnless(sf is not None, "requires numpy and soundfile")
class SplitTests(unittest.TestCase):
    def setUp(self):
        from api.src.worker.dj_split import run_split

        self.run_split = run_split
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.source = self.root / "source.wav"
        self.output = self.root / "split"
        self.rate = 8000
        self.samples = {
            name: np.full(self.rate * 3, 0.0625 * (index + 1))
            for index, name in enumerate(ROLES)
        }
        self.samples["drums"][self.rate:2 * self.rate] = 0.005
        sf.write(self.source, self.samples["drums"] + self.samples["bass"],
                 self.rate, subtype="PCM_16")

    @staticmethod
    def digest(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def separate(self, source, output):
        self.assertIsInstance(source, Path)
        self.assertIsInstance(output, Path)
        self.assertEqual(source.resolve(), self.source.resolve())
        self.assertTrue(output.is_dir())
        for name, samples in self.samples.items():
            sf.write(output / f"{name}.flac", samples, self.rate, subtype="PCM_16")

    def run_fixture(self, callback=None):
        return self.run_split(self.source, self.output, "fixture", callback or self.separate)

    def assert_rejected(self, callback):
        with self.assertRaises((ValueError, RuntimeError, OSError)):
            self.run_fixture(callback)
        self.assertFalse((self.output / "manifest.json").exists())

    def test_manifest_and_profile(self):
        manifest = self.run_fixture()
        self.assertEqual(json.loads((self.output / "manifest.json").read_text()), manifest)
        self.assertEqual(manifest["version"], 2)
        self.assertEqual(manifest["model"], "fixture")
        self.assertEqual(manifest["sample_rate"], self.rate)
        source = manifest["source"]
        self.assertEqual(Path(source["path"]).resolve(), self.source.resolve())
        self.assertEqual(source["size"], self.source.stat().st_size)
        self.assertEqual(source["sha256"], self.digest(self.source))
        self.assertEqual(len(manifest["stems"]), len(ROLES))
        self.assertEqual({stem["name"] for stem in manifest["stems"]}, set(ROLES))
        for stem in manifest["stems"]:
            self.assertEqual(stem["file"], stem["name"] + ".flac")
            path = self.output / stem["file"]
            self.assertEqual(stem["bytes"], path.stat().st_size)
            self.assertEqual(stem["sha256"], self.digest(path))
            signal, _ = sf.read(path)
            rms_db = 20 * math.log10(float(np.sqrt(np.mean(signal ** 2))))
            self.assertAlmostEqual(stem["rms_db"], rms_db, delta=0.1)
        evidence = measure_flac(self.source, self.output, manifest, [(0, 1), (1, 2), (2, 3)])
        profile = build_profile(self.digest(self.source), None, evidence)
        self.assertEqual(len(profile["sections"]), 3)
        self.assertIn("drums_low_bass_present", profile["sections"][1]["tags"])

    def test_existing_cache_untouched(self):
        self.run_fixture()
        before = {path.name: path.read_bytes() for path in self.output.iterdir()}

        def should_not_run(*args):
            self.fail("separator called for existing output")

        with self.assertRaises((ValueError, RuntimeError, OSError)):
            self.run_fixture(should_not_run)
        self.assertEqual({path.name: path.read_bytes() for path in self.output.iterdir()}, before)

    def test_callback_failure(self):
        def fail(source, output):
            self.separate(source, output)
            raise RuntimeError("fixture separator failed")

        self.assert_rejected(fail)

    def test_same_size_source_mutation(self):
        def mutate(source, output):
            self.separate(source, output)
            content = bytearray(source.read_bytes())
            content[-1] ^= 1
            source.write_bytes(content)

        self.assert_rejected(mutate)
        self.assertEqual(list(self.output.glob(".manifest-*")), [])

    def test_symlink_stem(self):
        def mutate(source, output):
            self.separate(source, output)
            path = output / "vocals.flac"
            external = self.root / "external.flac"
            path.rename(external)
            path.symlink_to(external)

        self.assert_rejected(mutate)

    def test_missing_stem(self):
        def mutate(source, output):
            self.separate(source, output)
            (output / "piano.flac").unlink()

        self.assert_rejected(mutate)

    def test_invalid_stems(self):
        for index, (samples, rate, audio_format) in enumerate((
            (self.samples["guitar"], self.rate * 2, "FLAC"),
            (self.samples["guitar"][:-1], self.rate, "FLAC"),
            (self.samples["guitar"], self.rate, "WAV"),
        )):
            self.output = self.root / f"split-{index}"

            def mutate(source, output):
                self.separate(source, output)
                sf.write(output / "guitar.flac", samples, rate,
                         format=audio_format, subtype="PCM_16")

            with self.subTest(rate=rate, frames=len(samples), audio_format=audio_format):
                self.assert_rejected(mutate)

    def test_duration_mismatch_with_source(self):
        def mutate(source, output):
            self.separate(source, output)
            for name, samples in self.samples.items():
                sf.write(output / f"{name}.flac", samples[:-self.rate], self.rate,
                         subtype="PCM_16")

        self.assert_rejected(mutate)


if __name__ == "__main__":
    unittest.main()
