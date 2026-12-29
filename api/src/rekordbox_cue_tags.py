"""Append points only to known ANLZ cue blocks. Keep opaque data (including waveforms) verbatim."""
import struct

from pyrekordbox.anlz import AnlzFile
from rekordbox_cues import SLOTS
from rekordbox_tools import require

UNKNOWN = "Unsupported ANLZ cue layout. No files changed."
MISMATCH = "Device Library and OneLibrary cues disagree. Check the track in rekordbox."
COLORS = ("00000000", "0028e214", "00c3af04", "00de44cf", "00b432ff", "0050b4ff", "00305aff", "00e0641b", "00e62828")


def number(p):
    return SLOTS.index(p["slot"]) + 1 if "slot" in p else 0


def entry(p, extended):
    """Single point in the formats written by the bundled USB exporter."""
    pad, ms = number(p), p["timeMs"]
    if not extended:
        return struct.pack(">4s8Ii16x", b"PCPT", 28, 56, pad, 0, 65536, 0xffffffff, 0x010003e8, ms, -1)
    text = (p["comment"] + "\0").encode("utf-16-be")
    return (struct.pack(">4s5Ii4I", b"PCP2", 16, 88 + len(text), pad, 0x010003e8, ms, -1,
                        65536, 0, 0, len(text)) + text + bytes.fromhex(COLORS[pad]) + bytes(40))


def extend(block, hot, extended, incoming):
    header = 20 if extended else 24
    offset = 16 if extended else 18
    count = struct.unpack_from(">H", block, offset)[0]
    rows, pos = [], header
    for _ in range(count):
        require(pos + 12 <= len(block), UNKNOWN)
        tag, _, length = struct.unpack_from(">4sII", block, pos)
        require(tag == (b"PCP2" if extended else b"PCPT") and
                (length >= 48 if extended else length == 56) and pos + length <= len(block), UNKNOWN)
        rows.append(block[pos:pos + length])
        pos += length
    require(pos == len(block), UNKNOWN)
    additions = [entry(p, extended) for p in incoming if bool(number(p)) == hot]
    if not additions:
        return block
    rows.extend(additions)
    sort_at = 12 if hot else 20 if extended else 32
    rows.sort(key=lambda data: struct.unpack_from(">I", data, sort_at)[0])
    changed = bytearray(block[:header])
    struct.pack_into(">H", changed, offset, len(rows))
    if not extended and not hot:
        # DAT links adjacent memory points by their zero-based positions in time order.
        struct.pack_into(">I", changed, 20, len(rows) - 1)
        for i, row in enumerate(rows):
            links = struct.pack(">HH", i - 1 if i else 65535, i + 1 if i + 1 < len(rows) else 65535)
            rows[i] = row[:24] + links + row[28:]
    changed.extend(b"".join(rows))
    struct.pack_into(">I", changed, 8, len(changed))
    return bytes(changed)


def rewrite(data, extended, incoming):
    require(len(data) >= 28, UNKNOWN)
    magic, start, size = struct.unpack_from(">4sII", data)
    require(magic == b"PMAI" and size == len(data) and 12 <= start <= size, UNKNOWN)
    changed, seen = bytearray(data[:start]), set()
    # Legacy hot pads A–C live in DAT, D–H in EXT. The newer EXT bank holds both.
    banks = {b"PCOB": [p for p in incoming if (number(p) > 3) == extended]}
    if extended:
        banks[b"PCO2"] = incoming
    while start < size:
        require(start + 12 <= size, UNKNOWN)
        name, header, length = struct.unpack_from(">4sII", data, start)
        require(12 <= header <= length and start + length <= size, UNKNOWN)
        block = data[start:start + length]
        if name in banks:
            modern = name == b"PCO2"
            require(header == (20 if modern else 24), UNKNOWN)
            bank = struct.unpack_from(">I", block, 12)[0]
            require(bank in (0, 1) and (name, bank) not in seen, UNKNOWN)
            seen.add((name, bank))
            block = extend(block, bool(bank), modern, banks[name])
        elif name == b"PCO2":
            require(False, UNKNOWN)
        changed.extend(block)
        start += length
    require(seen == {(name, bank) for name in banks for bank in (0, 1)}, UNKNOWN)
    struct.pack_into(">I", changed, 8, len(changed))
    return bytes(changed)


def verify(file, expected):
    """Read back independently, including loop endpoints."""
    extended = file.suffix == ".EXT"
    tags = AnlzFile.parse_file(file).tags
    for name in (("PCOB", "PCO2") if extended else ("PCOB",)):
        rows = [(e.hot_cue, e.time, e.loop_time if e.loop_time > e.time and e.loop_time != 0xffffffff else -1)
                for tag in tags if tag.type == name for e in tag.content.entries]
        require(sorted(rows) == sorted(row for row in expected if name == "PCO2" or (row[0] > 3) == extended), MISMATCH)
