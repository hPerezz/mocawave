"""Produce a local, verified version 2 stem manifest using a supplied separator."""

from contextlib import ExitStack
from datetime import datetime, timezone
import json
import math
import os
from pathlib import Path
import stat
import uuid

from .dj_flac import _check_evidence, _hash, _rms, _stamp

STEMS = ("vocals", "drums", "bass", "guitar", "piano", "other")


def _capture(stack, path, *, single_link=False):
    before = path.lstat()
    stamp = _stamp(before)
    if single_link and before.st_nlink != 1:
        raise ValueError(f"hard-linked stem: {path}")
    descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    file = stack.enter_context(os.fdopen(descriptor, "rb"))
    if _stamp(os.fstat(file.fileno())) != stamp:
        raise ValueError(f"file changed while opening: {path}")
    entry = (stamp[2], _hash(file))
    if _stamp(os.fstat(file.fileno())) != stamp or _stamp(path.lstat()) != stamp:
        raise ValueError(f"file changed while hashing: {path}")
    return file, stamp, entry


def _directory_identity(path):
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode):
        raise ValueError(f"expected output directory: {path}")
    return info.st_dev, info.st_ino


def run_split(source_path, output_dir, model, separate):
    """Run a trusted synchronous separator and publish evidence after validation.

    An unsuccessful job retains its output directory for inspection.
    """
    import numpy as np
    import soundfile as sf

    if not isinstance(model, str) or not model.strip():
        raise ValueError("expected a non-empty model name")
    if not callable(separate):
        raise TypeError("expected a separator callback")
    source_path = Path(source_path)
    if source_path.is_symlink():
        raise ValueError("source must not be a symbolic link")
    source_path = source_path.parent.resolve(strict=True) / source_path.name
    output_dir = Path(output_dir)
    output_dir = output_dir.parent.resolve(strict=True) / output_dir.name

    with ExitStack() as stack:
        source = _capture(stack, source_path)
        with sf.SoundFile(source[0]) as reader:
            if reader.frames <= 0 or reader.samplerate <= 0:
                raise ValueError("empty or invalid source audio")
            duration = reader.frames / reader.samplerate

        output_dir.mkdir()
        directory = _directory_identity(output_dir)
        directory_fd = os.open(output_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        stack.callback(os.close, directory_fd)
        opened_directory = os.fstat(directory_fd)
        if (opened_directory.st_dev, opened_directory.st_ino) != directory:
            raise ValueError("output directory changed while opening")
        separate(source_path, output_dir)
        if _directory_identity(output_dir) != directory:
            raise ValueError("output directory changed during separation")
        manifest_path = output_dir / "manifest.json"
        if os.path.lexists(manifest_path):
            raise ValueError("separator must not create a manifest")

        evidence = {source_path: source}
        identities = {source[1][:2]}
        geometry = None
        stems = []
        for name in STEMS:
            path = output_dir / f"{name}.flac"
            file, stamp, entry = _capture(stack, path, single_link=True)
            if stamp[:2] in identities:
                raise ValueError(f"duplicate file identity: {path}")
            identities.add(stamp[:2])
            evidence[path] = file, stamp, entry
            with sf.SoundFile(file) as reader:
                rate, channels, frames = reader.samplerate, reader.channels, reader.frames
                current = rate, channels, frames
                if reader.format != "FLAC" or min(current) <= 0:
                    raise ValueError(f"invalid FLAC stem: {path}")
                if geometry is None:
                    geometry = current
                if current != geometry:
                    raise ValueError("stems must have identical audio geometry")
                if abs(frames / rate - duration) > 0.5:
                    raise ValueError(f"stem duration differs from source: {path}")
                rms = _rms(reader, 0, frames, channels, np)
                if not math.isfinite(rms):
                    raise ValueError(f"nonfinite stem RMS: {path}")
                rms_db = round(max(-120.0, 20 * math.log10(rms)), 2) if rms else -120.0
            stems.append({
                "name": name, "file": path.name, "bytes": entry[0],
                "rms_db": rms_db, "sha256": entry[1],
            })

        manifest = {
            "version": 2,
            "model": model,
            "source": {
                "path": str(source_path), "size": source[2][0],
                "duration": round(duration, 4), "sha256": source[2][1],
            },
            "sample_rate": geometry[0],
            "created": datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "stems": stems,
        }
        payload = json.dumps(manifest, indent=2, ensure_ascii=False, allow_nan=False)
        for path, (file, stamp, entry) in evidence.items():
            _check_evidence(path, file, stamp, entry)

        temporary_name = ".manifest-" + uuid.uuid4().hex
        temporary_fd = os.open(
            temporary_name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
            0o600, dir_fd=directory_fd,
        )
        temporary_identity = os.fstat(temporary_fd)
        try:
            with os.fdopen(temporary_fd, "w", encoding="utf-8") as temporary:
                temporary.write(payload)
                temporary.flush()
                os.fsync(temporary.fileno())

            for path, (file, stamp, _) in evidence.items():
                current = path.lstat()
                if _stamp(os.fstat(file.fileno())) != stamp or _stamp(current) != stamp:
                    raise ValueError(f"file changed before publication: {path}")
                if path != source_path and current.st_nlink != 1:
                    raise ValueError(f"hard-linked stem: {path}")
            if _directory_identity(output_dir) != directory:
                raise ValueError("output directory changed before publication")

            # Publish within the original directory and never replace a manifest.
            os.link(
                temporary_name, "manifest.json", src_dir_fd=directory_fd,
                dst_dir_fd=directory_fd, follow_symlinks=False,
            )
        finally:
            try:
                current = os.stat(temporary_name, dir_fd=directory_fd, follow_symlinks=False)
            except FileNotFoundError:
                pass
            else:
                if (current.st_dev, current.st_ino) == (temporary_identity.st_dev, temporary_identity.st_ino):
                    os.unlink(temporary_name, dir_fd=directory_fd)
        return manifest
