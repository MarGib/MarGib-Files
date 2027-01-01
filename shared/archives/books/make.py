#!/usr/bin/env python3
"""Makes the small books of the shared tests. They are in the repository, so this is needed only to add one.
After it, check.py <read-archive> --write puts into books.json what comes out of them; read the difference before you keep it.
"""
import struct, zipfile, zlib
from pathlib import Path

HERE = Path(__file__).parent


def picture(width, height, colour):
    chunk = lambda kind, data: struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    rows = (b"\0" + bytes(colour) * width) * height
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")


CONTAINER = '<?xml version="1.0"?><container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0"><rootfiles><rootfile full-path="{}" media-type="application/oebps-package+xml"/></rootfiles></container>'


def epub(name, package, files):
    with zipfile.ZipFile(HERE / name, "w", zipfile.ZIP_DEFLATED) as book:
        for path, data in {"mimetype": "application/epub+zip", "META-INF/container.xml": CONTAINER.format(package), **files}.items():
            entry = zipfile.ZipInfo(path, (2025, 1, 1, 12, 0, 0))
            entry.compress_type = zipfile.ZIP_STORED if path == "mimetype" else zipfile.ZIP_DEFLATED
            book.writestr(entry, data)


def package(metadata, items, spine, more="", attributes=""):
    manifest = "".join(f'<item id="{i}" href="{href}" media-type="{kind}" {rest}/>' for i, href, kind, rest in items)
    refs = "".join(f'<itemref idref="{i.rstrip("-")}"{" linear=" + chr(34) + "no" + chr(34) if i.endswith("-") else ""}/>' for i in spine)
    return ('<?xml version="1.0" encoding="utf-8"?><package xmlns="http://www.idpf.org/2007/opf" xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">'
            f"<metadata>{metadata}</metadata><manifest>{manifest}</manifest><spine {attributes}>{refs}</spine>{more}</package>")


XHTML = "application/xhtml+xml"


def page(body, head=""):
    return f'<?xml version="1.0" encoding="utf-8"?><!DOCTYPE html><html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>Not shown</title>{head}</head><body>{body}</body></html>'


STYLE = """/* p { text-align: center } */
@font-face { font-family: X; src: url(x.otf) }
@media print { p { font-weight: bold } }
.middle, p.right-not { text-align: center }
p.right { text-align: RIGHT !important }
.strong { font-weight: 700 } .slanted { font-style: italic }
div .never { font-weight: bold }
.gone { display: none }
.pause { margin: 2em 0 0 }
.new { page-break-before: always }
.title { font-size: 1.6em; text-align: center }
.mono { font-family: "Courier New", monospace }
ul.plain { list-style: none }
"""
LINK = '<link rel="stylesheet" type="text/css" href="../look/main.css"/>'

everything = [
    page('<div><img src="../pictures/cover.png" alt="Cover"/></div>'),
    page("""<h1 id="one">Chapter &amp; <em>verse</em></h1>
<p>  Words   with
 spaces, <b>bold</b>, <i>slanted <b>and both</b></i>, H<sub>2</sub>O, x<sup>2</sup>, <code>code</code>, <u>under</u>, <s>gone</s>.</p>
<p class="middle">In the middle</p><p class="right">At the right</p><p style="text-align:center;font-style:italic">By itself</p>
<p class="never">Only inside of a div, which this reader does not ask</p><p class="gone">Hidden</p><p hidden="hidden">Hidden too</p>
<p>A <a href="two.xhtml#there">place</a>, a <a href="https://example.com/?a=1&amp;b=2">page</a>, a note<a epub:type="noteref" href="#n1">1</a>, <a href="nowhere.xhtml">nowhere</a>.</p>
<p>&nbsp;</p><p>After a pause</p><p class="pause">After another</p>
<p>First line<br/>second line</p><p class="title">A title by its size</p>
<blockquote><p>Said by somebody</p></blockquote><hr/>
<aside epub:type="footnote" id="n1"><p>1. The note</p></aside><span epub:type="pagebreak">17</span>
<script>document.write("<p>never</p>")</script><p>Zażółć gęślą jaźń &#8212; &#x17C; &hellip; &unknown;</p>""", LINK),
    page("""<h2>Lists</h2><ol start="3"><li>three</li><li><p>four</p><p>goes on</p><ul><li>inner</li></ul></li><li value="9">nine</li></ol>
<ul class="plain"><li>without a sign</li></ul><dl><dt>Word</dt><dd>What it means</dd></dl>
<h2 id="there" class="new">Tables</h2><table><caption>Prices</caption><thead><tr><th>Thing</th><th>Price</th></tr></thead>
<tbody><tr><td>Tea</td><td>2</td></tr><tr><td colspan="2"><p>Both</p><p>lines</p></td></tr></tbody></table>
<table><tr><td><p>Only a frame</p></td></tr></table>
<pre>
int main(void) {
    return 0;  // &lt;ok&gt;
}
</pre><p class="mono">typed</p>
<figure><img src="../pictures/large%20one.png" alt="Large"/><figcaption>Under it</figcaption></figure>
<p>A small <img src="../pictures/small.png" alt="sign"/> in the line, one <img src="missing.png" alt="[missing]"/>, one <img src="http://example.com/x.png" alt="[outside]"/>.</p>
<p>x = <math alttext="a/b"><mfrac><mi>a</mi><mi>b</mi></mfrac></math></p>""", LINK),
    page("<p>Beside the text</p>"),
]
nav = page('<nav epub:type="landmarks"><ol><li><a href="text/zero.xhtml">Cover</a></li></ol></nav><nav epub:type="toc"><h1>Contents</h1><ol><li><a href="text/one.xhtml">Chapter <b>one</b></a></li>'
           '<li><span>Part</span><ol><li><a href="text/two.xhtml">Lists</a></li><li><a href="text/two.xhtml#there">Tables</a></li></ol></li></ol></nav>')
epub("everything.epub", "book/main.opf", {
    "book/main.opf": package('<dc:title>A book of everything</dc:title><dc:creator>Anna Example</dc:creator><dc:creator opf:role="ill">A Painter</dc:creator><dc:creator>Jan Przykład</dc:creator>'
                             "<dc:language>en</dc:language><dc:publisher>Nobody</dc:publisher><dc:date>2025-01-01</dc:date>",
                             [("nav", "nav.xhtml", XHTML, 'properties="nav"'), ("c", "pictures/cover.png", "image/png", 'properties="cover-image"'), ("zero", "text/zero.xhtml", XHTML, ""), ("one", "text/one.xhtml", XHTML, ""),
                              ("beside", "text/beside.xhtml", XHTML, ""), ("two", "text/two.xhtml", XHTML, "")],
                             ["zero", "one", "beside-", "two"]),
    "book/nav.xhtml": nav, "book/look/main.css": STYLE, "book/text/zero.xhtml": everything[0], "book/text/one.xhtml": everything[1], "book/text/two.xhtml": everything[2], "book/text/beside.xhtml": everything[3],
    "book/pictures/cover.png": picture(300, 450, (40, 90, 160)), "book/pictures/large one.png": picture(400, 300, (200, 120, 40)), "book/pictures/small.png": picture(16, 16, (0, 0, 0)),
})

old = '<?xml version="1.0" encoding="windows-1250"?><html><head><title>x</title></head><body>{}</body></html>'
epub("old.epub", "OEBPS/content.opf", {
    "OEBPS/content.opf": package('<dc:title>Stara książka</dc:title><dc:creator opf:role="aut">Jan Przykład</dc:creator><dc:language>pl</dc:language><meta name="cover" content="img"/>',
                                 [("ncx", "toc.ncx", "application/x-dtbncx+xml", ""), ("img", "Cover.JPG", "image/jpeg", ""), ("a", "Rozdzia%C5%82%201.html", XHTML, ""), ("b", "b.html", XHTML, "")], ["a", "b"], attributes='toc="ncx"'),
    "OEBPS/toc.ncx": '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/"><navMap><navPoint><navLabel><text>Część I</text></navLabel><content src="Rozdzia%C5%82%201.html"/><navPoint><navLabel><text>Rozdział 2</text></navLabel>'
                     '<content src="b.html#x"/></navPoint></navPoint></navMap><pageList><pageTarget><navLabel><text>7</text></navLabel><content src="b.html"/></pageTarget></pageList></ncx>',
    "OEBPS/cover.jpg": b"\xff\xd8\xff\xe0\0\x10JFIF\0\1\1\0\0\1\0\1\0\0\xff\xc0\0\x11\x08\x02\x58\x01\x90\x03\1\x22\0\2\x11\1\3\x11\1\xff\xd9",
    "OEBPS/Rozdział 1.html": old.format("<h2>Część I</h2><p>Zażółć gęślą jaźń<p>Without an end<p align=center>In the middle").encode("cp1250"),
    "OEBPS/b.html": old.format('<p>Pierwszy</p><a name="x"></a><p><font size="6">Rozdział 2</font></p><p>Drugi</p>').encode("cp1250"),
})

ENCRYPTED = '<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container" xmlns:enc="http://www.w3.org/2001/04/xmlenc#"><enc:EncryptedData><enc:EncryptionMethod Algorithm="{}"/><enc:CipherData><enc:CipherReference URI="{}"/></enc:CipherData></enc:EncryptedData></encryption>'
simple = package("<dc:title>{}</dc:title>", [("a", "a.html", XHTML, "")], ["a"])
epub("locked.epub", "a.opf", {"a.opf": simple.format("Locked"), "a.html": b"\x93\x12\x88" * 30, "META-INF/encryption.xml": ENCRYPTED.format("http://www.w3.org/2001/04/xmlenc#aes128-cbc", "a.html")})
epub("locked-fonts-only.epub", "a.opf", {"a.opf": simple.format("Open"), "a.html": page("<h1>First</h1><p>Words</p><h1>Second</h1>"), "META-INF/encryption.xml": ENCRYPTED.format("http://www.idpf.org/2008/embedding", "x.otf")})
epub("fixed.epub", "a.opf", {"a.opf": package('<dc:title>Fixed</dc:title><meta property="rendition:layout">pre-paginated</meta>', [("a", "a.html", XHTML, ""), ("b", "b.png", "image/png", "")], ["a", "b"], attributes='page-progression-direction="rtl"'),
                             "a.html": page("<p>A page</p>"), "b.png": picture(300, 400, (9, 99, 9))})
epub("harmful.epub", "../../a.opf", {"a.opf": package("<dc:title>Harmful</dc:title>", [("a", "a.html", XHTML, ""), ("out", "../../../etc/passwd", XHTML, "")], ["a", "out"]),
                                     "../../etc/passwd": "never", "a.html": page("<i>" * 3000 + "<table><td>" * 3000 + '<img src="../../../../etc/passwd" alt="x"/><img src="file:///etc/passwd" alt="y"/>' + "<p>" * 3000 + "Still here")})
(HERE / "not-a-book.epub").write_text("The same words again and again.\n" * 9)


def mobi(name, title, author, text, locked=0):
    text = text.encode()
    extra = b"".join(struct.pack(">II", kind, 8 + len(value)) + value for kind, value in ((100, author.encode()), (503, title.encode()), (524, b"en")))
    extra += b"\0" * (-len(extra) % 4)
    exth = b"EXTH" + struct.pack(">II", 12 + len(extra), 3) + extra
    parts = [text[i:i + 4096] for i in range(0, len(text), 4096)]
    head = bytearray(232)
    head[0:4] = b"MOBI"
    struct.pack_into(">IIIII", head, 4, 232, 2, 65001, 7, 6)
    for at in range(24, 232, 4):
        struct.pack_into(">I", head, at, 0xffffffff)
    struct.pack_into(">III", head, 64, len(parts) + 1, 16 + 232 + len(exth), len(title.encode()))  # first record without text, full name
    struct.pack_into(">I", head, 76, 9)
    struct.pack_into(">I", head, 88, 6)
    struct.pack_into(">I", head, 92, 0)
    struct.pack_into(">I", head, 112, 0x40)  # EXTH follows
    struct.pack_into(">I", head, 224, 0)     # nothing behind the text of a record
    first = struct.pack(">HHIHHHH", 1, 0, len(text), len(parts), 4096, locked, 0) + bytes(head) + exth + title.encode() + b"\0" * 8
    records = [first, *parts, b"\xe9\x8e\r\n"]
    at = 78 + 8 * len(records) + 2
    table = b""
    for i, record in enumerate(records):
        table += struct.pack(">II", at, i)
        at += len(record)
    stamp = TIME
    (HERE / name).write_bytes(title.encode("ascii", "replace")[:31].ljust(32, b"\0") + struct.pack(">HHIIIIII", 0, 0, stamp, stamp, 0, 0, 0, 0) + b"BOOKMOBI" + struct.pack(">IIH", 1, 0, len(records)) + table + b"\0\0" + b"".join(records))


TIME = 1735732800
KINDLE = ('<html><head><guide></guide></head><body><p height="1em" width="0pt" align="center"><font size="7"><b>Część pierwsza</b></font></p><p height="1em" width="1em">Zażółć gęślą jaźń.</p><mbp:pagebreak/>'
          '<h2>Chapter two</h2><p>Words</p><blockquote>Said</blockquote><ul><li>one</li><li>two</li></ul>' + ("<p>" + "The same words again and again. " * 60 + "</p>") * 3 + "</body></html>")
mobi("plain.mobi", "Książka Kindle", "Jan Przykład", KINDLE)
mobi("locked.mobi", "Locked", "Nobody", KINDLE, 2)
(HERE / "locked.kfx").write_bytes(b"\xeaDRMION\xee" + bytes(100))
(HERE / "new.kfx").write_bytes(b"CONT\2\0" + bytes(100))
