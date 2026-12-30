"""Explicit local worker for Browse DJ analysis requests."""

import argparse
from contextlib import contextmanager
import fcntl
import json
import math
import os
from pathlib import Path
import stat
import sys
import time
import uuid

from .dj_publish import publish_profile

MAX_REQUEST_BYTES = 16384
MAX_AGE = 300
AUDIO_EXTENSIONS = {".wav", ".aif", ".aiff", ".flac", ".mp3", ".m4a", ".aac", ".ogg", ".opus"}


def load_callbacks(pipeline):
    """Replace djpipe's downloading model resolver with a disk-only resolver."""
    pipeline = pipeline.resolve(strict=True)
    sys.path.insert(0, str(pipeline))
    from djpipe import analyze
    from djpipe.classify import classify, load_taxonomy

    if Path(analyze.__file__).resolve().parent != pipeline / "djpipe":
        raise ValueError("unexpected djpipe module location")

    def local_model(relative):
        path = pipeline / "models" / Path(relative).name
        if not path.is_file() or path.stat().st_size == 0:
            raise FileNotFoundError(f"required offline model unavailable: {path.name}")
        return path

    def deny_network(*args, **kwargs):
        raise RuntimeError("network unavailable in offline DJ worker")

    analyze._fetch = local_model
    analyze.requests.sessions.Session.request = deny_network
    taxonomy = load_taxonomy(pipeline / "taxonomy.yaml")
    analyzer = None

    def analyze_mix(source):
        nonlocal analyzer
        if analyzer is None:
            analyzer = analyze.Analyzer()
        return analyzer.analyze(source)

    return analyze_mix, classify, taxonomy


def request_source(request, root):
    fd = os.open(request, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise ValueError("request must be a regular file")
        payload = stream.read(MAX_REQUEST_BYTES + 1)
    if len(payload) > MAX_REQUEST_BYTES:
        raise ValueError("oversized request")
    data = json.loads(payload)
    if not isinstance(data, dict) or set(data) != {"schema", "path", "created"}:
        raise ValueError("invalid request")
    if type(data["schema"]) is not int or data["schema"] != 1:
        raise ValueError("invalid request schema")
    now = time.time()
    created = data["created"]
    if type(created) not in (int, float) or not math.isfinite(created) or not now - MAX_AGE <= created <= now + 5:
        raise ValueError("expired or future request")
    if not isinstance(data["path"], str):
        raise ValueError("invalid source path")
    source = Path(data["path"])
    if not source.is_absolute() or source.suffix.lower() not in AUDIO_EXTENSIONS:
        raise ValueError("invalid source path")
    resolved = source.resolve(strict=True)
    if not resolved.is_relative_to(root) or source.is_symlink() or not resolved.is_file():
        raise ValueError("source outside approved root or not a regular file")
    return source


def write_response(response, status):
    temporary = response.parent / (".response-" + uuid.uuid4().hex)
    try:
        with temporary.open("x", encoding="utf-8") as stream:
            json.dump({"schema": 1, "status": status}, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.replace(temporary, response)
    finally:
        temporary.unlink(missing_ok=True)


def process_requests(cache, root, callbacks):
    requests = cache / "Requests"
    responses = cache / "Responses"
    profiles = cache / "Profiles"
    for directory in (requests, responses, profiles):
        directory.mkdir(exist_ok=True)
        if directory.is_symlink() or not directory.is_dir():
            raise ValueError("invalid cache directory")

    # Hold an exclusive local worker lock across analysis and publication.
    lock_fd = os.open(cache / ".worker.lock", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW, 0o600)
    with os.fdopen(lock_fd, "r+b") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        for request in requests.iterdir():
            if request.suffix != ".json":
                continue
            try:
                if str(uuid.UUID(request.stem)) != request.stem.lower():
                    continue
            except ValueError:
                continue
            response = responses / request.name
            if response.exists() or response.is_symlink():
                continue
            status = "failed"
            try:
                source = request_source(request, root)
                publish_profile(source, profiles, *callbacks)
                status = "ready"
            except Exception as error:
                print(f"DJ analysis failed ({request.stem}): {type(error).__name__}", file=sys.stderr)
            if request.exists():
                write_response(response, status)


@contextmanager
def worker_presence(cache):
    """Advertise a running polling worker for the lifetime of its lock."""
    fd = os.open(cache / ".worker.online", os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise ValueError("worker presence must be a regular file")
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        os.fchmod(fd, 0o600)
        yield
    finally:
        os.close(fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cache", required=True, type=Path)
    parser.add_argument("--root", required=True, type=Path)
    parser.add_argument("--pipeline", required=True, type=Path)
    parser.add_argument("--once", action="store_true")
    args = parser.parse_args()
    cache = args.cache.resolve(strict=True)
    root = args.root.resolve(strict=True)
    if not cache.is_dir() or not root.is_dir():
        parser.error("cache and root must be existing directories")
    callbacks = load_callbacks(args.pipeline)
    if args.once:
        process_requests(cache, root, callbacks)
        return
    with worker_presence(cache):
        while True:
            process_requests(cache, root, callbacks)
            time.sleep(1)


if __name__ == "__main__":
    main()
