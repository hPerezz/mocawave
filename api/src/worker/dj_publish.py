"""Publish a fresh DJ profile as an atomic local JSON sidecar."""

from contextlib import ExitStack
import hashlib
import json
import os
import sys
from pathlib import Path
import uuid

from .dj_flac import _check_evidence
from .dj_mix import analyze_profile
from .dj_split import _capture, _directory_identity


def publish_profile(source_path, output_dir, analyze, classify, taxonomy, *,
                    stem_dir=None, manifest=None, ranges=None):
    """Analyze a local mix and return the path of its published profile."""
    source_path = Path(os.path.abspath(source_path))
    output_dir = Path(os.path.abspath(output_dir))
    path_key = source_path
    if sys.platform == "darwin" and source_path.parts[:2] == ("/", "private"):
        alias = Path("/").joinpath(*source_path.parts[2:])
        if alias.exists() and source_path.samefile(alias):
            path_key = alias
    filename = hashlib.sha256(str(path_key).encode("utf-8")).hexdigest() + ".json"
    with ExitStack() as stack:
        directory = _directory_identity(output_dir)
        directory_fd = os.open(output_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        stack.callback(os.close, directory_fd)
        opened = os.fstat(directory_fd)
        if (opened.st_dev, opened.st_ino) != directory:
            raise ValueError("output directory changed while opening")

        source = _capture(stack, source_path)
        profile = analyze_profile(source_path, analyze, classify, taxonomy,
                                  stem_dir=stem_dir, manifest=manifest, ranges=ranges)
        if profile.get("schema") != 1 or profile.get("source_sha256") != source[2][1]:
            raise ValueError("profile does not match source")
        payload = json.dumps(profile, ensure_ascii=False, allow_nan=False, indent=2)

        temporary_name = ".profile-" + uuid.uuid4().hex
        temporary_fd = os.open(
            temporary_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
            0o600, dir_fd=directory_fd,
        )
        try:
            with os.fdopen(temporary_fd, "w", encoding="utf-8") as temporary:
                temporary.write(payload)
                temporary.flush()
                os.fsync(temporary.fileno())
            _check_evidence(source_path, *source)
            if _directory_identity(output_dir) != directory:
                raise ValueError("output directory changed during analysis")
            os.replace(temporary_name, filename, src_dir_fd=directory_fd, dst_dir_fd=directory_fd)
        finally:
            try:
                os.unlink(temporary_name, dir_fd=directory_fd)
            except FileNotFoundError:
                pass

    return output_dir / filename
