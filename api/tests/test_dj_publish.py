"""Synthetic tests of offline profile publication."""
import hashlib
import json
import tempfile
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

from api.src.worker.dj_mix import analyze_profile
from api.src.worker.dj_publish import publish_profile


class DJPublishTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.source = self.root / "mix é.wav"
        self.source.write_bytes(b"synthetic mix")
        self.output = self.root / "profiles"
        self.output.mkdir()
        self.taxonomy = {"House": {}}

    @staticmethod
    def analyze(path):
        return {"bpm": 120, "styles": {"house": 0.8}, "energy": 6}

    @staticmethod
    def classify(*args):
        return "House", "áudio 0.8 @ 120 BPM"

    def publish(self, output=None):
        return publish_profile(self.source, output or self.output,
                               self.analyze, self.classify, self.taxonomy)

    def test_path_key_and_unchanged_profile_payload(self):
        destination = self.publish()
        path = self.source
        if sys.platform == "darwin" and path.parts[:2] == ("/", "private"):
            alias = Path("/").joinpath(*path.parts[2:])
            if alias.exists() and alias.samefile(path):
                path = alias
        key = hashlib.sha256(str(path).encode("utf-8")).hexdigest()
        self.assertEqual(destination, self.output / (key + ".json"))
        expected = analyze_profile(self.source, self.analyze, self.classify, self.taxonomy)
        self.assertEqual(json.loads(destination.read_text()), expected)
        self.assertEqual(list(self.output.iterdir()), [destination])

    def test_replaces_prior_profile(self):
        destination = self.publish()
        self.source.write_bytes(b"new mix")
        self.assertEqual(destination, self.publish())
        self.assertEqual(json.loads(destination.read_text())["source_sha256"],
                         hashlib.sha256(b"new mix").hexdigest())

    def test_source_mutated_after_analysis_preserves_previous_version(self):
        destination = self.publish()
        previous = destination.read_bytes()

        def mutate_after_analysis(*args, **kwargs):
            result = analyze_profile(*args, **kwargs)
            self.source.write_bytes(b"replacement!")
            return result

        with patch("api.src.worker.dj_publish.analyze_profile", side_effect=mutate_after_analysis):
            with self.assertRaises(ValueError):
                self.publish()
        self.assertEqual(destination.read_bytes(), previous)
        self.assertEqual(list(self.output.iterdir()), [destination])

    def test_symlink_output_directory_rejected(self):
        alias = self.root / "alias"
        alias.symlink_to(self.output, target_is_directory=True)
        with self.assertRaises(ValueError):
            self.publish(alias)
        self.assertEqual(list(self.output.iterdir()), [])
