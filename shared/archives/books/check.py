#!/usr/bin/env python3
"""Compares what comes out of every book here with books.json: check.py <read-archive> [--write]"""
import json, struct, subprocess, sys
from pathlib import Path

HERE = Path(__file__).parent
KINDS = ["text", "title", "item", "quote", "code", "cell", "caption", "picture", "rule"]
FLAGS = ["new-page", "space", "row", "head", "table"]
ALIGNS = ["", "left", "centre", "right"]
STYLES = "biusSLt"  # bold, italic, underlined, struck, superior, lowered, typed
NONE = 0xffffffff


def frames(program, command, path, numbers=None):
    frame = lambda kind, data=b"": kind + struct.pack("<I", len(data)) + data
    asked = b"" if numbers is None else frame(b"N", struct.pack(f"<{len(numbers)}I", *numbers))
    out = subprocess.run([program, command], input=frame(b"F", str(path).encode()) + asked + frame(b"G"), capture_output=True, timeout=30).stdout
    at = 0
    while at < len(out):
        size, = struct.unpack_from("<I", out, at + 1)
        yield chr(out[at]), out[at + 5:at + 5 + size]
        at += 5 + size


def words_of(data):
    at, text = 0, ""
    while at < len(data):
        style, link, size = struct.unpack_from("<BII", data, at)
        run, at = data[at + 9:at + 9 + size], at + 9 + size
        marks = "".join(c for i, c in enumerate(STYLES) if style >> i & 1) + (str(link) if link else "")
        run = f"(picture {struct.unpack_from('<I', run)[0]} {run[4:].decode()})" if style & 128 else run.decode()
        text += f"<{marks}|{run}>" if marks else run
    return text


def read(program, path):
    book, pictures = {}, {}
    size = 0
    for kind, data in frames(program, "book", path):
        if kind == "I":
            names = [n.decode() for n in data[6:].split(b"\0")[:5]]
            cover, = struct.unpack_from("<I", data, 2)
            book.update(format=data[0], flags=data[1], cover=None if cover == NONE else cover, info=names)
        elif kind == "M":
            number, width, height, is_drawing = struct.unpack("<IIIB", data)
            book.setdefault("pictures", {})[str(number)] = [width, height, is_drawing]
        elif kind == "D":
            size += len(data)
        elif kind == "Z":
            book["cover_bytes"] = size
        elif kind == "B":
            number, value, what, level, align, flags = struct.unpack_from("<IIBBBB", data)
            assert number == len(book.setdefault("blocks", []))
            value = f"{value & 0xffff}x{value >> 16}" if what == 5 else "no-sign" if value == NONE else str(value) if what == 2 else ""
            notes = [KINDS[what] + (str(level) if level else ""), value, ALIGNS[align], *(f for i, f in enumerate(FLAGS) if flags >> i & 1)]
            book["blocks"].append(" ".join(n for n in notes if n) + ": " + words_of(data[12:]))
        elif kind == "H":
            block, level = struct.unpack_from("<IB", data)
            book.setdefault("contents", []).append([level, None if block == NONE else block, data[5:].decode()])
        elif kind == "L":
            number, block, is_note = struct.unpack_from("<IIB", data)
            book.setdefault("links", []).append([number, data[9:].decode() or (None if block == NONE else block), is_note])
        elif kind == "X":
            book["error"] = data[0]
    return book


if __name__ == "__main__":
    program, wrong = sys.argv[1], 0
    files = sorted(p for p in HERE.iterdir() if p.suffix in (".epub", ".mobi", ".azw3", ".kfx"))
    now = {p.name: read(program, p) for p in files}
    if "--write" in sys.argv:
        (HERE / "books.json").write_text(json.dumps(now, ensure_ascii=False, indent=1) + "\n", encoding="utf-8")
    expected = json.loads((HERE / "books.json").read_text(encoding="utf-8"))
    for name in expected.keys() | now.keys():
        for part in expected.get(name, {}).keys() | now.get(name, {}).keys():
            a, b = expected.get(name, {}).get(part), now.get(name, {}).get(part)
            if a != b:
                wrong += 1
                if isinstance(a, list) and isinstance(b, list):
                    a, b = [x for x in a if x not in b], [x for x in b if x not in a]
                print(f"{name}, {part}: expected {a}, got {b}")
        # A picture comes the same when it is asked for alone, and the short way gives the same names and cover
        if now[name].get("cover") is not None:
            alone = sum(len(d) for k, d in frames(program, "book", HERE / name, [now[name]["cover"]]) if k == "D")
            short = [k for k, _ in frames(program, "cover", HERE / name)]
            if alone != now[name]["cover_bytes"] or short[-1] != "Q" or "B" in short:
                wrong += 1
                print(f"{name}: the cover alone is different")
    print(f"{len(now)} books, {wrong} differences")
    sys.exit(wrong > 0)
