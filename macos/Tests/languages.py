"""Compares the texts used in Sources/ with Languages/*.strings. Prints problems; fails if there are any.
The arguments are the languages that must be complete."""
import pathlib
import re
import sys

COMPLETE = sys.argv[1:]

ROOT = pathlib.Path(__file__).resolve().parent.parent
TEXT = r'"((?:[^"\\]|\\.)*)"'


def values(text):
    """The values a format takes, by position: "%2$@ %1$lu" → {1: "lu", 2: "@"}."""
    found, position = {}, 0
    for number, kind in re.findall(r"%(?:(\d+)\$)?(l*[ud]|@)", text):
        position += not number
        found[int(number or position)] = kind
    return found


def edges(text):
    return [text[:1].isspace() or text.startswith("\\n"), text[-1:].isspace() or text.endswith("\\n")]


used = set()
for source in (ROOT / "Sources").rglob("*.m"):
    code = source.read_text("utf-8")
    used.update(re.findall(r"\bL\(@" + TEXT, code))
    used.update(re.findall(r'\{ "([^"]+)", "\w+:"', code))  # tables of commands
used.update(re.findall(r"UsageDescription</key><string>([^<]*)<", (ROOT / "Info.plist").read_text("utf-8")))

broken = False
for file in sorted((ROOT / "Languages").glob("*.strings")):
    pairs = re.findall(rf"^{TEXT}\s*=\s*{TEXT};", file.read_text("utf-8"), re.M)
    texts = dict(pairs)
    problems = [f"unknown key: {k}" for k in texts if k not in used]
    problems += [f"twice: {k}" for k in texts if [p[0] for p in pairs].count(k) > 1]
    problems += [f"other values than in the key: {k}" for k, t in texts.items() if values(k) != values(t)]
    problems += [f"space or line break at an end: {k}" for k, t in texts.items() if edges(k) != edges(t)]
    missing = [k for k in sorted(used) if not texts.get(k)]
    complete = file.stem in COMPLETE
    if complete:
        problems += [f"missing: {k}" for k in missing]
    print(f"{file.stem}: {len(used) - len(missing)} of {len(used)} texts" + ("" if complete else " (partial, the rest is English)"))
    for p in problems:
        print("   ", p)
    broken |= bool(problems)
sys.exit(broken)
