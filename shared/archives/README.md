# Reading and making archives, reading books

One small program in C, the same on the three systems. MarGib Files starts it as a separate process to list, read and
test archives: ZIP (also AES and ZIP64), 7z, RAR 3, 4, 5 and 7, TAR with its compressions, single `.gz`, `.bz2`, `.xz`, `.zst`, `.lz`,
`.lzma` and `.Z` files, ISO 9660, CAB, LHA, CPIO and DEB. It also makes ZIP, 7z and TAR, and reads books: EPUB, MOBI and AZW3.

It is separate because damaged and harmful archives are common. The program can end it at any time, a crash does not close
the window, and it cannot write: when it starts to read an archive, it has given up the right to open or make any file
(on macOS a sandbox that denies everything). On Linux it may take at most 1 GB of memory for that. While it makes an archive, it opens no files either: the contents come
through the standard input and the archive leaves through the standard output.

| File | What it does |
|---|---|
| `helper.c` | the protocol, the list, contents and their sums |
| `source.c` | all parts of an archive as one, decrypted while it is read |
| `rar.c` | passwords and parts of RAR: makes one plain archive of them, only in memory |
| `seven.c` | passwords of 7z, the same way |
| `pack.c` | making ZIP and TAR with libarchive |
| `seven-pack.c` | writing 7z: LZMA2 of liblzma on all processors, with a compressed header, and AES-256 |
| `deflate.c` | the compression of ZIP and TAR.GZ on all processors |
| `crypto.c` | AES, SHA and HMAC from the system: OpenSSL, CommonCrypto or CNG |
| `book.c` | opens a book: what it is called, its cover, pictures and contents |
| `pages.c` | makes blocks of its pages: paragraphs, headings, items, cells, pictures |
| `shelf.c` | the files inside of a book, the words of HTML, old code pages, addresses |
| `tables.py`, `book-tables.h` | named letters of HTML and the code pages |
| `libarchive.patch` | what libarchive 3.8.12 lacks, see below |
| `build.sh`, `config-linux.h` | build it on Linux |
| `build-macos.sh`, `config-macos.h` | build it on macOS, for both kinds of Mac |
| `licences-macos.txt` | the licences of what is inside the program on macOS; they are shown with that of MarGib Files |
| `build-windows.sh`, `config-windows.h` | build it for 64-bit Windows, on any system, with Zig |
| `cases/` | archives for the tests of all three systems |
| `books/` | small books for the same; `books/check.py <program>` compares what comes out with `books.json` |

## Libraries

- **libarchive 3.8.12** (BSD), inside the program. The one of Ubuntu 24.04 (3.7.2) never ends on a RAR 5 with one wrong bit.
- **libmobi 0.12** (LGPL 3 or later), inside the program: makes HTML of Kindle books. Its part that opens locked books is left out.
- **zlib, bzip2, liblzma, zstd, OpenSSL**: those of the system on Linux, which updates them. On macOS zlib, bzip2 and
  CommonCrypto come from the system, liblzma and zstd have to be built in. On Windows all of them, except CNG.

No code of unRAR was used or read: its licence does not go together with the GPL. RAR archives can be read, never made.

For making archives the patch lets the writer of ZIP take data that are compressed already, with their sum and size. libarchive
alone uses one processor and is about three times slower.

For reading it gives the program the sums from the headers and corrects this:

- solid archives of RAR 3 and 4 were not supported;
- filters inside of data compressed with PPMd (RAR 3 and 4) were not supported;
- an empty file in a solid RAR 5 archive ended the reading with an error;
- a wrong BLAKE2 sum of a stored file in RAR 5 was not noticed;
- on macOS names came out with their accents apart from the letters; now they are the same on the three systems.

Not supported: compression of RAR 2 and older, programs for the RAR virtual machine other than the usual filters,
Deflate64, ZIP cut into `.z01` files, ARJ, ACE, discs with UDF only.

## Protocol

`read-archive list`, `read`, `test`, `book`, `cover` or `pack` (the frames of the last three are below). The password and names go through the standard input, never as arguments.
Everything is in frames, both ways: one byte for the kind, four for the length of the rest (little endian), the rest.

To the program:

| Kind | Rest |
|---|---|
| `F` | full path of the archive, UTF-8; once for every part, in order |
| `P` | password, UTF-8 |
| `N` | for `read`: numbers of entries, four bytes each, growing; without it all of them |
| `G` | go |

From the program:

| Kind | Rest |
|---|---|
| `A` | flags (1: a further part is missing), format, zero, compression around it |
| `E` | an entry: 40 bytes, name, target of a link |
| `D` | the next bytes of its content, at most 256 KB |
| `Z` | its end: number (4), code (1), words in English for a report |
| `P` | bytes of the archive read so far (8) and all of them (8), about every MB |
| `Q` | the end; how many entries there were (4) |
| `X` | an error that ended the work: code (1), words |

The 40 bytes of an entry: number (4), kind (1: 0 file, 1 folder, 2 link, 3 another name of an earlier file, 4 device or pipe),
flags (1: 1 encrypted, 2 size known, 4 time known, 8 sum known), permissions (2), size (8), seconds since 1970 (8),
nanoseconds (4), CRC-32 (4), length of the name (4), length of the target (4). Names are bytes as they stand in the archive:
when they are not UTF-8, the whole archive uses one old code page, which the program has to guess.

Codes: 0 well, 1 not an archive, 2 damaged, 3 needs a password, 4 wrong password, 5 not supported, 6 the disk, 7 too much memory,
8 too many entries (over 1 000 000, or names over 256 MB).

When nothing comes for 30 seconds, end the process: the archive is damaged. `linux/src/core/archives` is an example of the other side.

## Reading a book

`read-archive book` takes one `F` and `G`, and gives the frames below. `read-archive cover` ends after the cover. `book` with `N`
gives only these pictures. Numbers of pictures stay the same as long as the file does.

| Kind | Rest |
|---|---|
| `I` | format (1: 0 EPUB, 1 MOBI, 2 AZW3), flags (1: 1 locked, 2 every page has a fixed look, 4 pages go from right to left), picture of the cover (4), then title, authors, language, publisher and year, each with a zero behind it |
| `M` | a picture, before it is first used: number (4), width (4), height (4), 1 when it is an SVG drawing (1) |
| `D`, `Z` | content of a picture, as in `read`: the cover right after `I`, others only when asked for with `N` |
| `P` | bytes of text read so far (8) and all of them (8), before every file of the book |
| `B` | a block: number (4, from 0, growing by one), value (4), kind (1), level (1), align (1), flags (1), then its runs |
| `H` | a line of the contents, after all blocks: its block (4), level (1, from 1), title |
| `L` | where a link leads, after all blocks: number (4, from 1), its block (4), 1 when it is the sign of a note (1), or an address outside of the book |
| `Q` | the end; how many blocks there were (4) |
| `X` | as above. 3: a locked book in the newest format of Kindle; 5: that format, or a PDF in a Kindle file |

A number of ff ff ff ff means that there is none: a book without a cover, a link that leads nowhere.

Kinds of blocks: 0 paragraph, 1 heading (level 1 to 6), 2 item of a list (level from 1; the value is its number, 0 a bullet, ff ff ff ff
no sign, because it goes on or wants none), 3 quotation, 4 code, 5 cell of a table (the value is the number of columns it takes, and
of rows in the upper two bytes), 6 caption, 7 picture, 8 line across the page. Align: 0 as the reader likes, 1 left, 2 centre, 3 right.
Flags: 1 begins a new page, 2 more space before it, 4 first cell of a row, 8 cell of a head, 16 first cell of a table. A table ends
before the next block that is not a cell, or that begins a table.

A run: style (1), number of a link or 0 (4), size (4), UTF-8. Styles add up: 1 bold, 2 italic, 4 underlined, 8 struck out, 16 raised,
32 lowered, 64 typed, 128 a picture: its number (4) and the words that stand for it. A line break is `\n`. A picture that is wider or higher
than 200 points is a block of its own, smaller ones stand in the line.

What the reader has to know:

- A locked book gives `I`, maybe a cover, and `Q`. Nothing here opens it, and nothing may.
- The cover is not repeated as the first block, so show it as the first page.
- A paragraph has an indent unless it has more space before it, or stands right after a heading.
- Letters, sizes and colours of the book do not come out. Of its style sheets only align, bold, italic, lines, hidden parts, page
  breaks and space are read, and only rules for a name, a class or both. Large letters make a heading.
- Formulas come as one line of text. Tables that only put things in places become paragraphs, also nested ones.
- Limits: 16 MB for a file with text, 256 MB for all of them, 64 MB and 64 million points for a picture, 4 million blocks. A block
  of text is cut after 1 MB.

## Making an archive

`read-archive pack` takes these frames. The archive goes to the standard output as it is, without frames.

| Kind | Rest |
|---|---|
| `P` | password, UTF-8, before `O`; for ZIP and 7z, which are then encrypted with AES-256. 7z hides the names too, ZIP does not |
| `O` | format (0 ZIP, 1 7z, 2 TAR.GZ, 3 TAR.XZ, 4 TAR.ZST), strength (0 fast, 1 normal, 2 strong) |
| `E` | an entry: 40 bytes, name, target of a link |
| `D` | the next bytes of its content |
| `Q` | the end |

The 40 bytes are those of the list. Used are: kind (0, 1 and 2), permissions, size, time, both lengths, and of the flags only 16:
the content is compressed already (a photo, a video, an archive), so it is stored as it is. Names are UTF-8 with `/`. After `E` of a file
there have to come exactly as many bytes as its size says. When a file turns out shorter or cannot be read, end the process and begin
again without that file. In 7z put the stored files last: those before them are compressed together, 64 MB at a time.

The standard output must be a file that can be read and moved in for 7z, because the beginning is written at the end.

The process ends with 0 when all is well. Otherwise the code is the number of the error in the system (28 on Linux: the disk is full),
or 1 when there is none, and the standard error says it in English. Then delete the file.

Write the archive under a temporary name, read it back with `test`, see that every entry is well and none is missing, and
only then give it its name.

## Rules for writing files

The program that writes files has to follow them for every entry, whatever comes from here:

1. No `..`, no zero byte, no letter of a disk, no `\\server`. A `/` at the beginning goes away. What is refused is listed at the end.
2. A new file is made exclusively, under a temporary name, in a folder that was opened without following links. It gets its
   name when `Z` said that all is well, and never replaces anything that the user was not asked about.
3. Links come last, and only those that stay inside. A step up may stand only at the beginning of a target.
4. No devices, no setuid, no owner. Another name of a file becomes a copy.
5. More bytes than the size in `E`: the archive is damaged.
