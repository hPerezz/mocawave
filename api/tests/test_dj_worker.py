import json
import os
import stat
import subprocess
import sys
from pathlib import Path
import tempfile
import time
import unittest
from unittest.mock import patch
import uuid

from api.src.worker.dj_worker import process_requests, request_source, worker_presence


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

    def test_presence_stale_concurrency_and_cleanup(self):
        marker = self.cache / ".worker.online"
        marker.touch()
        inode = marker.stat().st_ino
        with worker_presence(self.cache):
            self.assertEqual(stat.S_IMODE(marker.stat().st_mode), 0o600)
            with self.assertRaises(BlockingIOError):
                with worker_presence(self.cache):
                    self.fail("second worker acquired presence")
        with self.assertRaises(RuntimeError):
            with worker_presence(self.cache):
                raise RuntimeError("worker failed")
        with worker_presence(self.cache):
            self.assertEqual(marker.stat().st_ino, inode)

    def test_presence_process_death(self):
        code = (
            "from api.src.worker.dj_worker import worker_presence; "
            "from pathlib import Path; import sys, time\n"
            "with worker_presence(Path(sys.argv[1])):\n"
            "    print('ready', flush=True)\n    time.sleep(60)\n"
        )
        with subprocess.Popen([sys.executable, "-B", "-c", code, str(self.cache)],
                              stdout=subprocess.PIPE, text=True) as worker:
            try:
                self.assertEqual(worker.stdout.readline().strip(), "ready")
                with self.assertRaises(BlockingIOError):
                    with worker_presence(self.cache):
                        self.fail("second worker acquired presence")
            finally:
                worker.kill()
                worker.wait(timeout=5)
        with worker_presence(self.cache):
            self.assertTrue((self.cache / ".worker.online").is_file())

    def test_presence_rejects_unsafe_file(self):
        marker = self.cache / ".worker.online"
        marker.symlink_to(self.source)
        with self.assertRaises(OSError):
            with worker_presence(self.cache):
                self.fail("symlink accepted")
        marker.unlink()
        os.mkfifo(marker)
        with self.assertRaises(ValueError):
            with worker_presence(self.cache):
                self.fail("FIFO accepted")

    def test_ready_and_duplicate(self):
        request = self.request(self.source)
        response = self.cache / "Responses" / request.name
        with patch("api.src.worker.dj_worker.publish_profile") as publish:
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
        with patch("api.src.worker.dj_worker.publish_profile", side_effect=RuntimeError):
            process_requests(self.cache, self.root.resolve(), (None, None, {}))
        self.assertEqual(json.loads((self.cache / "Responses" / request.name).read_text())["status"], "failed")


if __name__ == "__main__":
    unittest.main()
