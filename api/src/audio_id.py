"""Which recording a file holds, whatever it is called, wherever it is and however it is tagged.

Only the audio is read: the checksum FLAC keeps of its own samples, or the bytes of the audio itself in MP3, WAV and
AIFF. The same song in another format or bitrate is another recording here; matching those needs a fingerprint.
"""
import hashlib
import os
import struct
import uuid

SPACE = uuid.UUID("5d0c7a52-6f0e-4c57-9a9b-0f5f0d6f7a16")


def _digest(file, start, end):
    sha, left = hashlib.sha256(), end - start
    file.seek(start)
    while left > 0:
        block = file.read(min(1 << 20, left))
        if not block:
            break
        sha.update(block)
        left -= len(block)
    return sha.hexdigest()


def _id3(file, start):
    """Where the audio starts after any ID3v2 tags at `start`."""
    while True:
        file.seek(start)
        head = file.read(10)
        if len(head) < 10 or head[:3] != b"ID3":
            return start
        size = head[6] << 21 | head[7] << 14 | head[8] << 7 | head[9]
        start += 10 + size + (10 if head[5] & 0x10 else 0)


_RATES = {3: (0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320), 0: (0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160)}


def _index(file, start):
    """The length of a first MP3 frame that holds no sound, only an index for players. Programs rewrite it freely."""
    file.seek(start)
    frame = file.read(200)
    if len(frame) < 200 or frame[0] != 0xFF or frame[1] & 0xE6 != 0xE2 or frame[2] >> 4 == 15 or frame[2] >> 2 & 3 == 3:
        return 0
    if not any(mark in frame for mark in (b"Xing", b"Info", b"VBRI")):
        return 0
    version = frame[1] >> 3 & 3
    rate = (44100, 48000, 32000)[frame[2] >> 2 & 3] // {3: 1, 2: 2, 0: 4}.get(version, 1)
    bits = _RATES[3 if version == 3 else 0][frame[2] >> 4]
    return (144 if version == 3 else 72) * bits * 1000 // rate + (frame[2] >> 1 & 1)


def _mp3(file, size):
    start, end = _id3(file, 0), size
    file.seek(start)
    # Some taggers leave zeros between the tag and the audio.
    while (block := file.read(4096)):
        rest = block.lstrip(b"\0")
        start += len(block) - len(rest)
        if rest:
            break
    start += _index(file, start)
    moved = True
    while moved and end > start:
        moved = False
        file.seek(max(start, end - 128))
        if file.read(3) == b"TAG":
            end, moved = end - 128, True
        file.seek(max(start, end - 32))
        foot = file.read(32)
        if foot[:8] == b"APETAGEX":
            length, _, flags = struct.unpack("<III", foot[12:24])
            end, moved = end - length - (32 if flags & 0x80000000 else 0), True
    return "mp3", _digest(file, start, end) if end > start else None


def _flac(file, size):
    start = _id3(file, 0)
    file.seek(start + 4)
    kind = file.read(4)
    if len(kind) < 4 or kind[0] & 0x7F != 0:
        return "flac", None
    info = file.read(34)
    if any(info[18:34]):
        return "flac", info[18:34].hex()
    # Written without a checksum: the frames themselves, after the last block of information.
    at, last = start + 4, False
    while not last:
        file.seek(at)
        head = file.read(4)
        if len(head) < 4:
            return "flac", None
        last, at = bool(head[0] & 0x80), at + 4 + int.from_bytes(head[1:4], "big")
    return "flac", _digest(file, at, size)


def _chunks(file, size, order, wanted, name):
    at = 12
    while at + 8 <= size:
        file.seek(at)
        kind, length = struct.unpack(order + "4sI", file.read(8))
        if kind == wanted:
            return name, _digest(file, at + 8, min(size, at + 8 + length))
        at += 8 + length + (length & 1)
    return name, None


def audio_id(path):
    """For example "flac:9f…". None when the audio cannot be found in the file."""
    size = os.path.getsize(path)
    with open(path, "rb") as file:
        head = file.read(12)
        file.seek(_id3(file, 0))
        inner = file.read(4)
        if inner == b"fLaC":
            kind, digest = _flac(file, size)
        elif head[:4] == b"RIFF" and head[8:] == b"WAVE":
            kind, digest = _chunks(file, size, "<", b"data", "wav")
        elif head[:4] == b"FORM" and head[8:] in (b"AIFF", b"AIFC"):
            kind, digest = _chunks(file, size, ">", b"SSND", "aiff")
        elif head[:3] == b"ID3" or (head[0] == 0xFF and head[1] & 0xE0 == 0xE0):
            kind, digest = _mp3(file, size)
        else:
            return None
    return f"{kind}:{digest}" if digest else None


def track_id(audio):
    """The same on every computer, so two people with the same recording meet in the same row."""
    return str(uuid.uuid5(SPACE, audio))
