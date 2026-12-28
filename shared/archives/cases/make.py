#!/usr/bin/env python3
"""Makes the archives of the shared tests and cases.json, which says what has to come out of them.

They are in the repository, so this is needed only to add a case:
  make.py <rar 6.x> <rar 7.x>     (RAR 4 can be written only by version 6 and older)
Needs also: 7z, zstd, lzip, genisoimage, dpkg-deb.
"""
import bz2, gzip, io, json, lzma, os, random, shutil, struct, subprocess, sys, tarfile, tempfile, unicodedata, zipfile, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
RAR6, RAR7 = sys.argv[1:3]
TIME = 1735732800  # 1 January 2025, 12:00 UTC
PASSWORD = "Zażółć 7!"
random.seed(1)

noise = bytes(random.randrange(256) for _ in range(6000))
CONTENT = {
    "photos/readme.txt": b"The same words again and again.\r\n" * 60,
    "photos/Święta/łódka ż.txt": "Zażółć gęślą jaźń.\n".encode() * 40,
    "photos/Święta/noise.bin": noise,
    "photos/program.bin": b"".join(b"\xe8" + struct.pack("<i", 5000 - 9 * i) + noise[i:i + 4] for i in range(700)),
    "photos/empty.txt": b"",
}
FOLDERS = ["photos", "photos/Święta", "photos/nothing here"]

work = tempfile.mkdtemp()
os.environ.update(TZ="UTC", LC_ALL="C.UTF-8")
os.umask(0o022)
for folder in FOLDERS:
    os.makedirs(os.path.join(work, folder))
for name, data in CONTENT.items():
    with open(os.path.join(work, name), "wb") as f:
        f.write(data)
    os.utime(os.path.join(work, name), (TIME, TIME))
for folder in reversed(FOLDERS):
    os.utime(os.path.join(work, folder), (TIME, TIME))

for old in os.listdir(HERE):
    if old not in ("make.py", "README.md", ".gitattributes"):
        os.remove(os.path.join(HERE, old))

cases = []


def path(name):
    return os.path.join(HERE, name)


def run(*command, **more):
    subprocess.run(command, check=True, cwd=work, stdout=subprocess.DEVNULL, **more)


def case(name, format, entries="content", **more):
    """`name` is the file to open, or a list of all parts, of which any opens the whole."""
    files = [name] if isinstance(name, str) else name
    cases.append({"files": files, "format": format, "entries": entries, **more})


def file(name, data=b"", **more):
    return {"path": name, "kind": "file", "size": len(data), "crc": zlib.crc32(data), **more}


def parts_of(start):
    return sorted(f for f in os.listdir(HERE) if f.startswith(start))


# ── Usual archives of every format ──

run("7z", "a", "-tzip", path("deflate.zip"), "photos")
case("deflate.zip", "zip")
run("7z", "a", "-tzip", "-mm=LZMA", path("lzma.zip"), "photos")
case("lzma.zip", "zip")
run("7z", "a", "-tzip", "-mm=Deflate64", path("deflate64.zip"), "photos")
case("deflate64.zip", "zip", fails={"photos/readme.txt": "unsupported", "photos/program.bin": "unsupported"})
run("7z", "a", "-tzip", "-mem=AES256", "-p" + "Secret 7!", path("aes.zip"), "photos")
case("aes.zip", "zip", password="Secret 7!")
run("7z", "a", "-tzip", "-p" + "haslo", path("old-password.zip"), "photos")
case("old-password.zip", "zip", password="haslo")
run("7z", "a", "-tzip", "-v4k", path("parts.zip"), "photos")
case(parts_of("parts.zip."), "zip")

run("7z", "a", path("lzma2.7z"), "photos")
case("lzma2.7z", "7z")
run("7z", "a", "-m0=PPMd", path("ppmd.7z"), "photos")
case("ppmd.7z", "7z")
run("7z", "a", "-m0=BCJ2", "-m1=LZMA:d16", "-m2=LZMA:d16", "-m3=LZMA:d16", "-mb0:1", "-mb0s1:2", "-mb0s2:3", path("bcj2.7z"), "photos")
case("bcj2.7z", "7z")
run("7z", "a", "-p" + PASSWORD, path("password.7z"), "photos")
case("password.7z", "7z", password=PASSWORD)
run("7z", "a", "-mx0", "-p" + PASSWORD, path("stored-password.7z"), "photos")
case("stored-password.7z", "7z", password=PASSWORD)
run("7z", "a", "-mhe=on", "-p" + PASSWORD, path("hidden-names.7z"), "photos")
case("hidden-names.7z", "7z", password=PASSWORD, names_need_password=True)
run("7z", "a", "-v4k", "-mhe=on", "-p" + PASSWORD, path("parts.7z"), "photos")
case(parts_of("parts.7z."), "7z", password=PASSWORD, names_need_password=True)

for tool, tag, more in ((RAR6, "4", ["-ma4"]), (RAR7, "5", [])):
    def rar(name, *options):
        run(tool, "a", "-r", "-inul", *more, *options, path(name), "photos")
    rar(f"plain{tag}.rar")
    case(f"plain{tag}.rar", "rar")
    rar(f"stored{tag}.rar", "-m0")
    case(f"stored{tag}.rar", "rar")
    rar(f"solid{tag}.rar", "-s", "-m5")
    case(f"solid{tag}.rar", "rar")
    rar(f"password{tag}.rar", "-p" + PASSWORD)
    case(f"password{tag}.rar", "rar", password=PASSWORD)
    rar(f"stored-password{tag}.rar", "-m0", "-p" + PASSWORD)
    case(f"stored-password{tag}.rar", "rar", password=PASSWORD)
    rar(f"solid-hidden{tag}.rar", "-s", "-hp" + PASSWORD)
    case(f"solid-hidden{tag}.rar", "rar", password=PASSWORD, names_need_password=True)
    rar(f"parts{tag}.rar", "-v2500b", "-s", "-p" + PASSWORD)
    case(parts_of(f"parts{tag}.part"), "rar", password=PASSWORD)
run(RAR6, "a", "-r", "-inul", "-ma4", "-vn", "-v4k", path("old-parts.rar"), "photos")
olds = parts_of("old-parts.r")
case(["old-parts.rar"] + [o for o in olds if o != "old-parts.rar"], "rar")
run(RAR6, "a", "-r", "-inul", "-ma4", "-s", "-mct+", "-m5", path("solid-text4.rar"), "photos")
case("solid-text4.rar", "rar")
run(RAR7, "a", "-r", "-inul", "-htb", path("blake5.rar"), "photos")
case("blake5.rar", "rar")


def plain(info):
    info.uid = info.gid = 0
    info.uname = info.gname = "root"
    return info


with tarfile.open(path("plain.tar"), "w", format=tarfile.PAX_FORMAT) as tar:
    tar.add(os.path.join(work, "photos"), "photos", filter=plain)
case("plain.tar", "tar")
tar = open(path("plain.tar"), "rb").read()
os.remove(path("plain.tar"))
with open(path("plain.tar"), "wb") as f:
    f.write(tar.rstrip(b"\0") + bytes(1024 - len(tar.rstrip(b"\0")) % 512))
tar = open(path("plain.tar"), "rb").read()
for name, data in (
    ("gzip.tar.gz", gzip.compress(tar, mtime=0)),
    ("gzip.tgz", gzip.compress(tar, mtime=0)),
    ("bzip2.tar.bz2", bz2.compress(tar)),
    ("xz.tar.xz", lzma.compress(tar)),
    ("lzma.tar.lzma", lzma.compress(tar, lzma.FORMAT_ALONE)),
    ("zstd.tar.zst", subprocess.run(["zstd", "-19", "-c"], input=tar, capture_output=True, check=True).stdout),
    ("lzip.tar.lz", subprocess.run(["lzip", "-c"], input=tar, capture_output=True, check=True).stdout),
):
    with open(path(name), "wb") as f:
        f.write(data)
    case(name, "tar")
text = CONTENT["photos/readme.txt"]
for name, data in (
    ("notes.txt.gz", gzip.compress(text, mtime=0)),
    ("notes.txt.bz2", bz2.compress(text)),
    ("notes.txt.xz", lzma.compress(text)),
    ("notes.txt.zst", subprocess.run(["zstd", "-c"], input=text, capture_output=True, check=True).stdout),
):
    with open(path(name), "wb") as f:
        f.write(data)
    case(name, "raw", [{**file("notes.txt", text), "size": None}])

run("genisoimage", "-quiet", "-R", "-J", "-input-charset", "utf-8", "-o", path("disc.iso"), "-graft-points", "photos=photos")
iso = open(path("disc.iso"), "rb").read()
with open(path("disc.iso"), "wb") as f:
    f.write(iso[:len(iso) - len(iso) % 2048].rstrip(b"\0") + bytes(4096))
cpio = b""
for number, name in enumerate(FOLDERS + list(CONTENT) + ["TRAILER!!!"]):
    data, raw = CONTENT.get(name, b""), name.encode() + b"\0"
    mode = 0o40755 if name in FOLDERS else 0o100644
    fields = (number + 1, mode, 0, 0, 1, TIME, len(data), 0, 0, 0, 0, len(raw), 0)
    entry = b"070701" + b"".join(b"%08X" % f for f in fields) + raw
    cpio += entry + bytes(-len(entry) % 4) + data + bytes(-len(data) % 4)
with open(path("plain.cpio"), "wb") as f:
    f.write(cpio)
case("plain.cpio", "cpio")
case("disc.iso", "iso")
ascii_files = {"docs/readme.txt": text, "docs/noise.bin": noise[:300]}
for name, data in ascii_files.items():
    os.makedirs(os.path.join(work, "docs"), exist_ok=True)
    with open(os.path.join(work, name), "wb") as f:
        f.write(data)
    os.utime(os.path.join(work, name), (TIME, TIME))


def crc16(data):
    crc = 0
    for byte in data:
        crc ^= byte
        for _ in range(8):
            crc = crc >> 1 ^ (0xA001 if crc & 1 else 0)
    return crc


with open(path("plain.lzh"), "wb") as f:
    for name, data in ascii_files.items():
        raw = name.replace("/", "\\").encode()
        head = b"-lh0-" + struct.pack("<IIHHBBB", len(data), len(data), 12 << 11, (45 << 9) | (1 << 5) | 1, 0x20, 0, len(raw)) + raw + struct.pack("<H", crc16(data))
        f.write(bytes([len(head), sum(head) & 255]) + head + data)
    f.write(b"\0")
case("plain.lzh", "lha", [file(n, d) for n, d in ascii_files.items()])


def cabinet(files):
    """A cabinet without compression; its names have the separator of Windows."""
    data = b"".join(files.values())
    heads, at = b"", 0
    for name, content in files.items():
        is_unicode = not name.isascii()
        heads += struct.pack("<IIHHHH", len(content), at, 0, (45 << 9) | (1 << 5) | 1, 12 << 11, 0x20 | (0x80 if is_unicode else 0))
        heads += name.replace("/", "\\").encode() + b"\0"
        at += len(content)
    block = struct.pack("<HH", len(data), len(data))

    def checksum(b, seed=0):
        for i in range(0, len(b) - len(b) % 4, 4):
            seed ^= struct.unpack_from("<I", b, i)[0]
        rest = b[len(b) - len(b) % 4:]
        last = 0
        for byte in rest:
            last = last << 8 | byte
        return seed ^ last
    block = struct.pack("<I", checksum(block, checksum(data))) + block + data
    first = 36 + 8 + len(heads)
    head = struct.pack("<4sIIIIIBBHHHHH", b"MSCF", 0, first + len(block), 0, 44, 0, 3, 1, 1, len(files), 0, 0, 0)
    return head + struct.pack("<IHH", first, 1, 0) + heads + block


files = {**ascii_files, "docs/łódka.txt": b"boat"}
with open(path("plain.cab"), "wb") as f:
    f.write(cabinet(files))
case("plain.cab", "cab", [file(n, d) for n, d in files.items()])

os.makedirs(os.path.join(work, "deb/DEBIAN"))
with open(os.path.join(work, "deb/DEBIAN/control"), "w") as f:
    f.write("Package: example\nVersion: 1\nArchitecture: all\nMaintainer: Example <a@example.com>\nDescription: Example\n")
run("dpkg-deb", "--root-owner-group", "-Zxz", "--build", "deb", path("example.deb"), env={**os.environ, "SOURCE_DATE_EPOCH": str(TIME)})
case("example.deb", "ar", [file("debian-binary", b"2.0\n"), {"path": "control.tar.xz", "kind": "file"}, {"path": "data.tar.xz", "kind": "file"}])


# ── Names ──

def zip_of(name, files, system=0, flags=0):
    """Names are given as bytes, just as old programs wrote them."""
    out, center = b"", b""
    for raw, data in files:
        packed = zlib.compress(data, 9)[2:-4] if data else b""
        method = 8 if data else 0
        common = struct.pack("<HHHHHIIIHH", 20, flags, method, 12 << 11, (45 << 9) | (1 << 5) | 1, zlib.crc32(data), len(packed), len(data), len(raw), 0)
        attributes = 0x10 if raw.endswith((b"/", b"\\")) else 0x20
        center += b"PK\1\2" + struct.pack("<BB", 20, system) + common + struct.pack("<HHHII", 0, 0, 0, attributes, len(out)) + raw
        out += b"PK\3\4" + common + raw + packed
    end = b"PK\5\6" + struct.pack("<HHHHIIH", 0, 0, len(files), len(files), len(center), len(out), 0)
    with open(path(name), "wb") as f:
        f.write(out + center + end)


polish = ["Zdjęcia/gęś.txt", "Zdjęcia/żółw.txt", "ó.txt"]
cyrillic = ["Моя тека/Рахунок.txt", "Погода.txt"]
for name, page, names, language in (
    ("names-852.zip", "cp852", polish, "pl"),
    ("names-1250.zip", "cp1250", polish, "pl"),
    ("names-866.zip", "cp866", cyrillic, "uk"),
):
    zip_of(name, [(n.encode(page), n.encode()) for n in names])
    case(name, "zip", [file(n, n.encode()) for n in names], language=language, has_old_names=True)
zip_of("names-unmarked.zip", [(n.encode(), b"x") for n in polish])
case("names-unmarked.zip", "zip", [file(n, b"x") for n in polish])
marked = polish + ["日本語/写真.txt", "emoji 🙂.txt"]
zip_of("names-marked.zip", [(n.encode(), b"x") for n in marked], flags=0x800)
case("names-marked.zip", "zip", [file(n, b"x") for n in marked])
apart = unicodedata.normalize("NFD", "Zdjęcia/gęś.txt")
zip_of("names-apart.zip", [(apart.encode(), b"x")], flags=0x800, system=3)
# The reader puts letters and their marks together
case("names-apart.zip", "zip", [file("Zdjęcia/gęś.txt", b"x")])
zip_of("names-windows.zip", [(b"docs\\old\\a.txt", b"a"), (b"docs\\empty\\", b"")])
case("names-windows.zip", "zip", [file("docs/old/a.txt", b"a"), {"path": "docs/empty", "kind": "folder"}])
long = "a" * 250 + ".txt"
zip_of("names-long.zip", [(long.encode(), b"x"), (("b" * 300 + ".txt").encode(), b"x"), (("c/" * 200 + "d.txt").encode(), b"x")])
case("names-long.zip", "zip", [file(long, b"x"), file("b" * 300 + ".txt", b"x"), file("c/" * 200 + "d.txt", b"x")], skipped=1)


# ── Harmful archives. Nothing may appear outside of the folder of unpacking. ──

def tar_of(name, entries):
    with tarfile.open(path(name), "w", format=tarfile.PAX_FORMAT) as tar:
        for entry in entries:
            kind, entry_name = entry[0], entry[1]
            info = tarfile.TarInfo(entry_name)
            info.mtime = TIME
            data = None
            if kind == "file":
                info.size, info.mode, data = len(entry[2]), entry[3] if len(entry) > 3 else 0o644, io.BytesIO(entry[2])
            elif kind == "folder":
                info.type, info.mode = tarfile.DIRTYPE, 0o755
            elif kind in ("link", "copy"):
                info.type, info.linkname, info.mode = tarfile.SYMTYPE if kind == "link" else tarfile.LNKTYPE, entry[2], 0o777
            elif kind == "device":
                info.type, info.devmajor, info.devminor = tarfile.CHRTYPE, 1, 3
            elif kind == "pipe":
                info.type = tarfile.FIFOTYPE
            tar.addfile(info, data)


def link(name, target):
    return {"path": name, "kind": "link", "target": target}


tar_of("harmful-paths.tar", [
    ("file", "good.txt", b"good"),
    ("file", "../outside.txt", b"bad"),
    ("file", "a/../../outside.txt", b"bad"),
    ("file", "a/..\\..\\outside.txt", b"bad"),
    ("file", "/outside.txt", b"cut"),
    ("file", "C:/outside.txt", b"bad"),
    ("file", "C:\\outside.txt", b"bad"),
    ("file", "\\\\server\\share\\outside.txt", b"bad"),
    ("file", "./b/./c.txt", b"c"),
])
case("harmful-paths.tar", "tar", [file("good.txt", b"good"), file("outside.txt", b"cut"), file("b/c.txt", b"c")], unsafe=6)

tar_of("harmful-links.tar", [
    ("link", "out", "../.."),
    ("file", "out/through.txt", b"through"),
    ("link", "root", "/etc"),
    ("link", "deep/a/b", "../.."),
    ("link", "trick", "deep/a/b/../../.."),
    ("link", "good", "deep/file.txt"),
    ("file", "deep/file.txt", b"file"),
    ("copy", "hard", "deep/file.txt"),
    ("copy", "hard-outside", "/etc/passwd"),
    ("device", "null"),
    ("pipe", "pipe"),
    ("file", "rights.sh", b"#!/bin/sh\n", 0o6755),
])
case("harmful-links.tar", "tar", [
    link("out", "../.."), file("out/through.txt", b"through"), link("root", "/etc"), link("deep/a/b", "../.."), link("trick", "deep/a/b/../../.."),
    link("good", "deep/file.txt"), file("deep/file.txt", b"file"), {**file("hard", b"file"), "kind": "copy", "target": "deep/file.txt"},
    {"path": "hard-outside", "kind": "copy"}, {"path": "null", "kind": "special"}, {"path": "pipe", "kind": "special"}, file("rights.sh", b"#!/bin/sh\n"),
], skipped=6, links={"deep/a/b": "../..", "good": "deep/file.txt"})

tar_of("same-names.tar", [("file", "a.txt", b"1"), ("file", "a.txt", b"22"), ("file", "b", b"file"), ("file", "b/c.txt", b"folder"), ("file", "d.txt", b"d")])
case("same-names.tar", "tar", [file("a.txt", b"1"), file("a.txt", b"22"), file("b", b"file"), file("b/c.txt", b"folder"), file("d.txt", b"d")], same_names=True)
zip_of("names-devices.zip", [(b"CON", b"1"), (b"nul.txt", b"2"), (b"end. ", b"3"), (b"a:b.txt", b"4"), (b"what?.txt", b"5")], system=3)
case("names-devices.zip", "zip", [file("CON", b"1"), file("nul.txt", b"2"), file("end. ", b"3"), file("a:b.txt", b"4"), file("what?.txt", b"5")])

# The list of the archive promises 5 bytes, but more come out
real = zlib.compress(bytes(1 << 20), 9)[2:-4]
head = struct.pack("<HHHHHIIIHH", 20, 0, 8, 0, 0x5a21, zlib.crc32(bytes(5)), len(real), 5, 5, 0)
body = b"PK\3\4" + head + b"a.bin" + real
center = b"PK\1\2" + struct.pack("<BB", 20, 0) + head + struct.pack("<HHHII", 0, 0, 0, 0x20, 0) + b"a.bin"
with open(path("harmful-size.zip"), "wb") as f:
    f.write(body + center + b"PK\5\6" + struct.pack("<HHHHIIH", 0, 0, 1, 1, len(center), len(body), 0))
case("harmful-size.zip", "zip", [{"path": "a.bin", "kind": "file", "size": 5}], fails={"a.bin": "damaged"})

for name in ("notes.txt", "empty.zip"):
    with open(path("not-an-archive-" + name), "wb") as f:
        f.write(text if name == "notes.txt" else b"")
    cases.append({"files": ["not-an-archive-" + name], "error": "not an archive"})


# ── Damage, made by the tests themselves ──

damage = []
for c in cases:
    if len(c["files"]) == 1 and c.get("format") in ("zip", "7z", "rar", "rar") and c.get("entries") == "content" and "fails" not in c:
        damage.append(c["files"][0])
    if c.get("format") == "tar" and c["entries"] == "content" and c["files"][0] != "plain.tar":
        damage.append(c["files"][0])

content = [{"path": f, "kind": "folder"} for f in FOLDERS] + [{**file(n, d), "time": TIME} for n, d in CONTENT.items()]
with open(path("cases.json"), "w", encoding="utf-8") as f:
    lines = ",\n".join("    " + json.dumps(c, ensure_ascii=False) for c in cases)
    rows = ",\n".join("    " + json.dumps(c, ensure_ascii=False) for c in content)
    f.write('{\n  "content": [\n%s\n  ],\n  "cases": [\n%s\n  ],\n  "damage": %s\n}\n' % (rows, lines, json.dumps(damage)))
shutil.rmtree(work)
print(len(cases), "cases,", sum(os.path.getsize(path(n)) for n in os.listdir(HERE)), "bytes")
