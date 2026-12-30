import hashlib
import struct
import tempfile
import unittest
import wave
from pathlib import Path

from api.src.worker.dj_pcm import measure_stems


class PCMTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.drums = Path(self.tmp.name) / "drums.wav"
        self.bass = Path(self.tmp.name) / "bass.wav"
        self.source = "a" * 64

    def write(self, path, values, rate=8, channels=1, width=2):
        with wave.open(str(path), "wb") as out:
            out.setparams((channels, width, rate, 0, "NONE", "not compressed"))
            out.writeframes(struct.pack("<" + "h" * len(values), *values))

    def test_sections_and_profile(self):
        self.write(self.drums, [16384] * 8 + [1024] * 8 + [0] * 8)
        self.write(self.bass, [8192] * 16 + [0] * 8)
        result = measure_stems(self.source, self.drums, self.bass, [(0, 1), (1, 2), (2, 3)])
        self.assertEqual(result["drums_sha256"], hashlib.sha256(self.drums.read_bytes()).hexdigest())
        self.assertEqual(result["bass_sha256"], hashlib.sha256(self.bass.read_bytes()).hexdigest())
        self.assertEqual(result["sections"][0]["drums_rms"], 0.5)
        self.assertEqual(result["sections"][2]["bass_rms"], 0)
        from api.src.worker.dj_profile import build_profile
        profile = build_profile(self.source, None, result)
        self.assertIn("drums_low_bass_present", profile["sections"][1]["tags"])
        self.assertNotIn("drums_low_bass_present", profile["sections"][0]["tags"])
        self.assertNotIn("drums_low_bass_present", profile["sections"][2]["tags"])

    def test_stereo(self):
        self.write(self.drums, [16384, 0] * 16, channels=2)
        self.write(self.bass, [0] * 32, channels=2)
        result = measure_stems(self.source, self.drums, self.bass, [(0, 1), (1, 2)])
        self.assertAlmostEqual(result["sections"][0]["drums_rms"], 0.5 / 2**0.5)
        self.assertEqual(result["sections"][0]["bass_rms"], 0)

    def test_rejections(self):
        self.write(self.drums, [0] * 16)
        self.write(self.bass, [0] * 16, rate=16)
        with self.assertRaises(ValueError):
            measure_stems(self.source, self.drums, self.bass, [(0, 1), (1, 2)])
        self.write(self.bass, [0] * 16, width=1)
        with self.assertRaises(ValueError):
            measure_stems(self.source, self.drums, self.bass, [(0, 1), (1, 2)])
        self.write(self.bass, [0] * 16)
        for ranges in ([(0, 1)], [(0, 1), (.5, 2)], [(0, 1), (1, 3)], [(0, 1), (1, float("nan"))]):
            with self.subTest(ranges=ranges), self.assertRaises(ValueError):
                measure_stems(self.source, self.drums, self.bass, ranges)


if __name__ == "__main__":
    unittest.main()
