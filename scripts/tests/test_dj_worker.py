import json
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid

from backend.dj_worker import process_requests, request_source


class WorkerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.cache = Path(self.temp.name) / "cache"
        self.cache.mkdir()
        for name in ("Requests", "Responses"):
            (self.cache / name).mkdir()
        self.root = Path(self.temp.name) / "music"
        self.root.mkdir()
        self.source = self.root / "test.wav"
        self.source.write_bytes(b"synthetic")

    def request(self, source, **fields):
        request = self.cache / "Requests" / (str(uuid.uuid4()) + ".json")
        request.write_text(json.dumps(dict(schema=1, path=str(source), created=time.time()) | fields))
        return request

    def test_ready_and_duplicate(self):
        request = self.request(self.source)
        response = self.cache / "Responses" / request.name
        with patch("backend.dj_worker.publish_profile") as publish:
            process_requests(self.cache, self.root.resolve(), (None, None, {}))
            process_requests(self.cache, self.root.resolve(), (None, None, {}))
            publish.assert_called_once()
        self.assertEqual(json.loads(response.read_text()), {"schema": 1, "status": "ready"})

    def test_root_and_age_rejections(self):
        outside = self.cache / "outside.wav"
        outside.touch()
        link = self.root / "link.wav"
        link.symlink_to(outside)
        for source, fields in [(outside, {}), (link, {}), (self.source, {"created": time.time() - 301}), (self.source, {"schema": True})]:
            with self.subTest(source=source, fields=fields):
                with self.assertRaises(ValueError):
                    request_source(self.request(source, **fields), self.root.resolve())

    def test_failure_response(self):
        request = self.request(self.source)
        with patch("backend.dj_worker.publish_profile", side_effect=RuntimeError):
            process_requests(self.cache, self.root.resolve(), (None, None, {}))
        self.assertEqual(json.loads((self.cache / "Responses" / request.name).read_text())["status"], "failed")


if __name__ == "__main__":
    unittest.main()
