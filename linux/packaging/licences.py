#!/usr/bin/env python3
"""Prints the licences of all libraries that are built into the program. They have to come with the package."""
import collections
import json
import pathlib
import platform
import subprocess
import sys

target = f"{platform.machine()}-unknown-linux-gnu"
data = json.loads(subprocess.run(
    ["cargo", "metadata", "--locked", "--format-version", "1", "--filter-platform", target],
    check=True, capture_output=True, text=True).stdout)
packages = {p["id"]: p for p in data["packages"]}
nodes = {n["id"]: n for n in data["resolve"]["nodes"]}

# Only what ends up in the program: neither tools of the build nor libraries for tests
used, waiting = set(), [data["resolve"]["root"]]
while waiting:
    name = waiting.pop()
    if name not in used:
        used.add(name)
        waiting += [d["pkg"] for d in nodes[name]["deps"] if any(k["kind"] is None for k in d["dep_kinds"])]
used.discard(data["resolve"]["root"])

texts, without = collections.defaultdict(list), []
for package in sorted((packages[p] for p in used), key=lambda p: p["name"]):
    title = f'{package["name"]} {package["version"]} ({package["license"]})'
    folder = pathlib.Path(package["manifest_path"]).parent
    files = [f for f in sorted(folder.iterdir()) if f.is_file() and f.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "COPYRIGHT", "NOTICE", "UNLICENSE"))]
    if not files:
        without.append(title)
    for file in files:
        texts["\n".join(line.rstrip() for line in file.read_text(errors="replace").strip().splitlines())].append(title)

print("MarGib Files contains the libraries listed below. The source of each one is at https://crates.io/crates/<name>.\n")
for text, titles in texts.items():
    print("=" * 100, *dict.fromkeys(titles), "-" * 100, text, "", sep="\n")
shared = pathlib.Path(__file__).resolve().parents[2] / "shared/archives"
print("=" * 100, "libarchive, which reads and makes archives (https://libarchive.org)", "-" * 100, (shared / "libarchive-licence.txt").read_text(), sep="\n")
print("=" * 100, (shared / "libmobi-licence.txt").read_text(), sep="\n")
MIT = """Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated
documentation files (the "Software"), to deal in the Software without restriction, including without limitation the
rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit
persons to whom the Software is furnished to do so, subject to the following conditions: The above copyright notice and
this permission notice shall be included in all copies or substantial portions of the Software. THE SOFTWARE IS PROVIDED
"AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT
HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE."""
for file in sorted((shared.parent / "reader/hyphens").glob("*.txt")):
    about = "\n".join(line[2:] for line in file.read_text().splitlines() if line.startswith("% "))
    print("=" * 100, about, *([MIT] if "MIT" in about else []), "", sep="\n")
if without:
    print("=" * 100, "Under the licences named here, without a file with the text of their own:", *without, sep="\n")
print(f"{len(used)} libraries, {len(without)} without a text", file=sys.stderr)
