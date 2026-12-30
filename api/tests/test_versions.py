"""Verify attribution across the Discover app and chat without touching a DJ's account."""
import sys
import unittest
from pathlib import Path
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / "src"), str(ROOT)]
import direct
import discover
import tools

ARTIST = "Vintage Culture & Rooftime"
TITLE = "I Will Find"
METT = TITLE + " (Mett Remix)"
URL = "https://soundcloud.com/playforu/iwillfindmettremix"


def check(cloud, name, body):
    assert name == "discover_check"
    return [dict(song, base="i will find", names=["vintage culture", "rooftime"],
                 version="mett" if song["title"] == METT else "") for song in body["songs"]]


def web(prompt, request, schema, effort, tools, use, news, *args, **kwargs):
    assert "deep house" in request and not tools
    news(True, {"type": "webSearch", "results": [
        {"url": URL, "title": f"{ARTIST} - {METT}"},
        {"url": "https://example.org/other", "title": "Other - I Will Find (Unknown Remix)"},
        {"url": "https://example.org/wrong", "title": ARTIST + " - I Will Find (Live)"}]})
    def pick(title, url):
        return dict(artist=ARTIST, title=title, page=url, why="Deep house")
    return {"idea": "Deep edits", "picks": [pick(METT, URL), pick(METT, "https://fake.example/x"),
            pick(TITLE + " (Unknown Remix)", "https://example.org/other"), pick(METT, "https://example.org/wrong")]}


class Versions(unittest.TestCase):
    def setUp(self):
        self.cloud = Mock()
        self.cloud.setting.return_value = ""
        self.cloud.ask.return_value = []
        self.query = dict(artist=ARTIST, title=TITLE, style="deep house", web=True)
        for target, replacement in (("versions.read", Mock(return_value=[])), ("discover.results", Mock(return_value=[])), ("discover.rpc", check),
                                    ("direct.director", lambda: True), ("direct.plan.search", web)):
            stub = patch(target, replacement)
            stub.start()
            self.addCleanup(stub.stop)

    def test_version_requires_its_own_source(self):
        answer = direct.direct({"versions": self.query}, self.cloud, lambda *_: None, lambda: False)
        self.assertEqual([(r["title"], r["page"]) for r in answer["found"]], [(METT, URL)])
        self.assertIn(URL, discover.run("discover_versions", self.query, self.cloud)["text"])
        for catalogue in (tools.OUTSIDE, tools.CHAT_TOOLS):
            self.assertEqual(sum(t["name"] == "discover_versions" for t in catalogue), 1)

    def test_settings_and_private_filter(self):
        with patch("direct.director", return_value=False), patch("direct.plan.search") as plan:
            self.assertIn("Enable Astra", discover.run("discover_versions", self.query, self.cloud)["text"])
            plan.assert_not_called()
        self.cloud.setting.return_value = "vintage culture"
        self.cloud.ask.reset_mock()
        self.assertTrue(discover.run("discover_versions", self.query, self.cloud)["error"])
        self.cloud.ask.assert_not_called()

    def test_skip_owned_or_declined(self):
        for flags in [{"have": METT}, {"answer": "pass"}, {"answer": "keep"}, {"answer": "have"}]:
            with patch("discover.rpc", lambda *args: [dict(row, **flags) for row in check(*args)]):
                self.assertNotIn(URL, discover.run("discover_versions", self.query, self.cloud)["text"])


if __name__ == "__main__":
    unittest.main()
