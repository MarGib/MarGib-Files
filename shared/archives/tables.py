#!/usr/bin/env python3
"""Makes book-tables.h: the named letters of HTML 4 and the old code pages that books are written in."""
from html.entities import name2codepoint
from pathlib import Path

lines = ["// Made by tables.py", "#include <stdint.h>", "", "// Sorted by name", "static const struct { char name[9]; uint16_t letter; } LETTERS[] = {"]
row = "   "
for name, letter in sorted({**name2codepoint, "apos": 39}.items(), key=lambda e: e[0].encode()):
    cell = f' {{"{name}", {letter}}},'
    if len(row) + len(cell) > 150:
        lines.append(row)
        row = "   "
    row += cell
lines += [row, "};", "", "// The upper half of each code page; 0xfffd where it has no letter", "static const uint16_t PAGES[][128] = {"]
pages = ["cp1252", "cp1250", "iso8859-2", "cp1251", "koi8-r"]
for page in pages:
    lines.append(f"    {{  // {page}")
    letters = [ord(bytes([b]).decode(page, "replace")) for b in range(128, 256)]
    lines += ["        " + ", ".join(f"0x{c:04x}" for c in letters[i:i + 16]) + "," for i in range(0, 128, 16)]
    lines.append("    },")
lines.append("};")
Path(__file__).with_name("book-tables.h").write_text("\n".join(lines) + "\n", encoding="utf-8")
