"""A detached, locally confirmed rekordbox-to-USB export. No audio paths in status files."""
import json
import os
import re
import subprocess
import sys
import tempfile
import time
import uuid
from pathlib import Path

from rekordbox_tools import Refused, require

ROOT = Path.home() / "Library/Caches/MocawaveDev16/USBJobs"


def save(job, result):
    with tempfile.NamedTemporaryFile(dir=ROOT, mode="w", delete=False) as f:
        json.dump(dict(result, job=job, updated=int(time.time()), pid=os.getpid()), f)
    os.replace(f.name, ROOT / job)


def status(job):
    require(isinstance(job, str) and re.fullmatch("[0-9a-f]{32}", job) and (ROOT / job).is_file(), "Unknown USB export job.")
    result = json.loads((ROOT / job).read_text())
    pid = result.pop("pid")
    if result["state"] == "running":
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            result["state"] = "unverified"
    return result


def start(args):
    ROOT.mkdir(mode=0o700, parents=True, exist_ok=True)
    job = uuid.uuid4().hex
    save(job, dict(state="starting"))
    proc = subprocess.Popen([sys.executable, "-B", str(Path(__file__).with_name("rekordbox_mcp.py")), "--job", job],
                            stdin=subprocess.PIPE, start_new_session=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                            text=True)
    with proc.stdin:
        json.dump(["rekordbox_export_usb", dict(args, background=False)], proc.stdin)
    return dict(job=job, state="starting", saved=False)


def worker(job, run, args):
    require(re.fullmatch("[0-9a-f]{32}", job) and (ROOT / job).exists(), "Unknown USB job.")
    save(job, dict(state="running", phase="prepare"))
    try:
        result = run("rekordbox_export_usb", args)
        require(result.get("saved"), "No verified result.")
        save(job, dict(result, state="verified"))
    except Refused as error:
        save(job, dict(state="failed", message=str(error)))
    except Exception:
        save(job, dict(state="unverified", message="Check the device before retrying."))
