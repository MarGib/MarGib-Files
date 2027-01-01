// Opens a book and gives what it is called, its cover, its blocks and its contents. EPUB is read here; libmobi makes the same
// files of a Kindle book, so both go one way from there.
#include "book.h"
#include <mobi.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <io.h>
#else
#include <unistd.h>
#endif

enum { EPUB, MOBI, AZW3 };
enum { LOCKED = 1, FIXED = 2, RIGHT_TO_LEFT = 4 };
enum { MOST_PIXELS = 64 << 20, PICTURE_START = 1 << 18, FRAME = 1 << 18, MOST_LEVEL = 8, MOST_TITLE = 1000, MOST_BOOK = 256 << 20 };

typedef struct {
    const char *path;
    const char *id;
    uint8_t is_nav, is_ncx, is_linear;
} Item;

typedef struct {
    const char *title, *path, *place;
    int64_t block;  // when it is known already
    uint8_t level;
} Line;

static struct {
    Shelf shelf;
    const char *title, *author, *language, *publisher, *year;
    uint8_t format, flags;
    Item *items, *spine;
    size_t item_count, item_room, spine_count, spine_room;
    Line *lines;
    size_t line_count, line_room;
    int titles_are_lines;  // the book has no contents of its own
    Picture *pictures;     // for each file; a number of 0: not looked at, 1: none, 2: one
    uint32_t cover;
} the;

// ── Pictures ──

static uint32_t be16(const uint8_t *p) { return (uint32_t)(p[0] << 8 | p[1]); }
static uint32_t be32(const uint8_t *p) { return be16(p) << 16 | be16(p + 2); }

// Its size from its beginning. 0 when it is no picture that the systems can show.
static int measure(const uint8_t *p, size_t size, Picture *is, int *is_drawing) {
    *is_drawing = 0;
    if (size >= 24 && !memcmp(p, "\x89PNG\r\n\x1a\n", 8)) is->width = be32(p + 16), is->height = be32(p + 20);
    else if (size >= 10 && !memcmp(p, "GIF8", 4)) is->width = le16(p + 6), is->height = le16(p + 8);
    else if (size >= 26 && !memcmp(p, "BM", 2)) is->width = le32(p + 18), is->height = le32(p + 22) >> 31 ? 0 - le32(p + 22) : le32(p + 22);
    else if (size >= 30 && !memcmp(p, "RIFF", 4) && !memcmp(p + 8, "WEBP", 4)) {
        if (!memcmp(p + 12, "VP8X", 4)) is->width = (le32(p + 24) & 0xffffff) + 1, is->height = (le32(p + 26) >> 8) + 1;
        else if (!memcmp(p + 12, "VP8L", 4)) is->width = (le32(p + 21) & 0x3fff) + 1, is->height = (le32(p + 21) >> 14 & 0x3fff) + 1;
        else is->width = le16(p + 26) & 0x3fff, is->height = le16(p + 28) & 0x3fff;
    } else if (size >= 4 && p[0] == 0xff && p[1] == 0xd8) {
        for (size_t at = 2; at + 9 < size;) {
            if (p[at] != 0xff) return 0;
            uint8_t kind = p[at + 1];
            if (kind == 0xff) {
                at++;
                continue;
            }
            if (kind >= 0xc0 && kind <= 0xcf && kind != 0xc4 && kind != 0xc8 && kind != 0xcc) {
                is->height = be16(p + at + 5), is->width = be16(p + at + 7);
                break;
            }
            at += 2 + (kind == 1 || (kind >= 0xd0 && kind <= 0xd8) ? 0 : be16(p + at + 2));
        }
    } else {
        // <svg width="..." height="..." viewBox="0 0 w h">
        Scan s = {(const char *)p, (const char *)p + size};
        Token t;
        for (int i = 0; i < 4 && next_token(&s, &t); i++) {
            if (t.kind != OPEN || strcmp(t.name, "svg")) continue;
            char *w = attribute(&t, "width"), *h = attribute(&t, "height"), *box = attribute(&t, "viewbox");
            double width = w && !strchr(w, '%') ? strtod(w, NULL) : 0, height = h && !strchr(h, '%') ? strtod(h, NULL) : 0, x, y;
            if (box && !(width >= 1 && height >= 1) && sscanf(box, "%lf%*[ ,]%lf%*[ ,]%lf%*[ ,]%lf", &x, &y, &width, &height) != 4) width = 0;
            if (!(width >= 1 && height >= 1 && width < 65536 && height < 65536)) width = height = 300;
            is->width = (uint32_t)width, is->height = (uint32_t)height;
            *is_drawing = 1;
            break;
        }
    }
    return is->width && is->height && is->width < 65536 && is->height < 65536 && (uint64_t)is->width * is->height <= MOST_PIXELS;
}

static int on_picture(const Inner *file, Picture *is) {
    size_t at = (size_t)(file - the.shelf.files), size;
    Picture *known = &the.pictures[at];
    if (!known->number) {
        int is_drawing = 0;
        const uint8_t *start = file->size > MOST_PICTURE ? NULL : shelf_read(&the.shelf, file, PICTURE_START, 1, &size);
        known->number = start && measure(start, size, known, &is_drawing) ? 2 : 1;
        if (!file->bytes) free((void *)start);
        if (known->number == 2) {
            uint8_t head[13];
            put32(head, (uint32_t)at);
            put32(head + 4, known->width);
            put32(head + 8, known->height);
            head[12] = (uint8_t)is_drawing;
            frame('M', head, sizeof head, "", 0);
        }
    }
    *is = (Picture){(uint32_t)at, known->width, known->height};
    return known->number == 2;
}

static void give_picture(uint32_t number) {
    size_t size;
    uint8_t end[5] = {0};
    const Inner *file = number < the.shelf.count ? &the.shelf.files[number] : NULL;
    const uint8_t *bytes = file ? shelf_read(&the.shelf, file, MOST_PICTURE, 0, &size) : NULL;
    for (size_t at = 0, part; bytes && at < size; at += part) frame('D', "", 0, bytes + at, part = size - at < FRAME ? size - at : FRAME);
    put32(end, number);
    end[4] = bytes ? OK : DAMAGED;
    frame('Z', end, sizeof end, "", 0);
    if (file && !file->bytes) free((void *)bytes);
}

// The first picture of a page that is nothing but a cover
static const Inner *picture_on(const char *path) {
    const Inner *page = shelf_find(&the.shelf, path);
    size_t size;
    const char *text = page ? shelf_page(&the.shelf, page, &size) : NULL;
    if (!text) return NULL;
    Scan s = {text, text + (size < 1 << 16 ? size : 1 << 16)};
    Token t;
    size_t words = 0;
    int is_body = 0;
    while (next_token(&s, &t) && words < 200) {
        if (t.kind == OPEN && !strcmp(t.name, "body")) is_body = 1;
        if (t.kind == WORDS && is_body)
            for (const char *p = t.start; p < t.end; p++) words += (uint8_t)*p > ' ';
        if (t.kind != OPEN || (strcmp(t.name, "img") && strcmp(t.name, "image"))) continue;
        char *to = attribute(&t, t.name[2] == 'g' ? "src" : "href"), *there = to ? address(page->name, to, NULL) : NULL;
        return there ? shelf_find(&the.shelf, there) : NULL;
    }
    return NULL;
}

// ── What the book is made of ──

static void add_line(const char *title, const char *path, const char *place, int64_t block, int level) {
    if (!*title) return;
    the.lines = grown(the.lines, the.line_count, &the.line_room, sizeof *the.lines);
    if (!the.lines) fail(MEMORY);
    the.lines[the.line_count++] = (Line){title, path, place, block, (uint8_t)(level < 1 ? 1 : level > MOST_LEVEL ? MOST_LEVEL : level)};
}

static void read_ncx(const Inner *file) {
    size_t size;
    const char *text = shelf_page(&the.shelf, file, &size), *title = "";
    if (!text) return;
    Scan s = {text, text + size};
    Token t;
    int level = 0;
    while (next_token(&s, &t)) {
        if (!strcmp(t.name, "navpoint")) level += t.kind == OPEN ? 1 : -1;
        if (t.kind != OPEN) continue;
        if (!strcmp(t.name, "text") && level) title = words_inside(&s, "text");
        if (!strcmp(t.name, "pagelist")) break;
        if (!strcmp(t.name, "content") && level) {
            char *to = attribute(&t, "src"), *place = NULL, *path = to ? address(file->name, to, &place) : NULL;
            if (path) add_line(title, path, place, -1, level);
            title = "";
        }
    }
}

static void read_nav(const Inner *file) {
    size_t size;
    const char *text = shelf_page(&the.shelf, file, &size);
    if (!text) return;
    Scan s = {text, text + size};
    Token t;
    int level = 0, is_inside = 0;
    while (next_token(&s, &t)) {
        if (!strcmp(t.name, "nav")) {
            if (is_inside) break;
            char *type = t.kind == OPEN ? attribute(&t, "epub:type") : NULL;
            is_inside = type && has_word(type, "toc");
        }
        if (!is_inside) continue;
        if (!strcmp(t.name, "ol")) level += t.kind == OPEN ? 1 : -1;
        if (t.kind == OPEN && (!strcmp(t.name, "a") || !strcmp(t.name, "span")) && level) {
            char *to = attribute(&t, "href"), *place = NULL, *path = to ? address(file->name, to, &place) : NULL;
            char *title = words_inside(&s, t.name);
            if (path || *t.name == 's') add_line(title, path, place, -1, level);
        }
    }
}

static void add_to_spine(Item item) {
    the.spine = grown(the.spine, the.spine_count, &the.spine_room, sizeof *the.spine);
    if (!the.spine) fail(MEMORY);
    the.spine[the.spine_count++] = item;
}

static const Inner *read_package(const Inner *file) {
    size_t size;
    const char *text = shelf_page(&the.shelf, file, &size), *cover_id = NULL, *cover_path = NULL, *cover_page = NULL, *toc = NULL;
    if (!text) return NULL;
    Scan s = {text, text + size};
    Token t;
    Text authors = {0};
    Names ids = {0};
    while (next_token(&s, &t)) {
        if (t.kind != OPEN) continue;
        if (!strcmp(t.name, "title") && !the.title) the.title = words_inside(&s, t.name);
        else if (!strcmp(t.name, "creator")) {
            char *role = attribute(&t, "role"), *name = words_inside(&s, t.name);
            if (*name && (!role || !*role || !strcmp(role, "aut"))) {
                if (authors.size) text_add(&authors, ", ", 2);
                text_add(&authors, name, strlen(name));
            }
        } else if (!strcmp(t.name, "language") && !the.language) the.language = words_inside(&s, t.name);
        else if (!strcmp(t.name, "publisher") && !the.publisher) the.publisher = words_inside(&s, t.name);
        else if (!strcmp(t.name, "date") && !the.year) {
            char *date = words_inside(&s, t.name);
            if (strspn(date, "0123456789") == 4 && memcmp(date, "0000", 4) && memcmp(date, "0101", 4)) the.year = keep_text(date, 4);
        } else if (!strcmp(t.name, "meta")) {
            char *name = attribute(&t, "name"), *property = attribute(&t, "property"), *content = attribute(&t, "content");
            if (name && content && !strcmp(name, "cover")) cover_id = content;
            if (name && content && !strcmp(name, "fixed-layout") && !strcmp(content, "true")) the.flags |= FIXED;
            if (property && !t.is_empty && !strcmp(property, "rendition:layout") && !strcmp(words_inside(&s, "meta"), "pre-paginated")) the.flags |= FIXED;
        } else if (!strcmp(t.name, "item")) {
            char *id = attribute(&t, "id"), *to = attribute(&t, "href"), *type = attribute(&t, "media-type"), *is = attribute(&t, "properties");
            char *path = to ? address(file->name, to, NULL) : NULL;
            if (!id || !path) continue;
            the.items = grown(the.items, the.item_count, &the.item_room, sizeof *the.items);
            if (!the.items) fail(MEMORY);
            names_set(&ids, id, (int64_t)the.item_count);
            if (is && has_word(is, "cover-image")) cover_path = path;
            the.items[the.item_count++] = (Item){path, id, is && has_word(is, "nav"), type && !strcmp(type, "application/x-dtbncx+xml"), 1};
        } else if (!strcmp(t.name, "spine")) {
            char *way = attribute(&t, "page-progression-direction");
            toc = attribute(&t, "toc");
            if (way && !strcmp(way, "rtl")) the.flags |= RIGHT_TO_LEFT;
        } else if (!strcmp(t.name, "itemref")) {
            char *id = attribute(&t, "idref"), *linear = attribute(&t, "linear");
            int64_t at = id ? names_get(&ids, id) : -1;
            if (at < 0) continue;
            Item item = the.items[at];
            // What stands beside the text, such as notes, comes after it. Only a cover stays at the beginning.
            item.is_linear = !(linear && !strcmp(linear, "no")) || !the.spine_count;
            add_to_spine(item);
        } else if (!strcmp(t.name, "reference")) {
            char *type = attribute(&t, "type"), *to = attribute(&t, "href");
            if (type && to && !strcmp(type, "cover")) cover_page = address(file->name, to, NULL);
        }
    }
    if (authors.size) the.author = authors.bytes;
    const Inner *nav = NULL, *ncx = NULL;
    for (size_t i = 0; i < the.item_count; i++) {
        const Item *item = &the.items[i];
        if (item->is_nav) nav = shelf_find(&the.shelf, item->path);
        if (item->is_ncx || (toc && !strcmp(item->id, toc))) ncx = shelf_find(&the.shelf, item->path);
    }
    if (nav) read_nav(nav);
    if (ncx && !the.line_count) read_ncx(ncx);

    const Inner *cover = cover_path ? shelf_find(&the.shelf, cover_path) : NULL;
    if (!cover && cover_id) {
        int64_t at = names_get(&ids, cover_id);
        const char *path = at >= 0 ? the.items[at].path : address(file->name, cover_id, NULL);
        cover = path ? shelf_find(&the.shelf, path) : NULL;
    }
    Picture is;
    if (cover && !on_picture(cover, &is)) cover = picture_on(cover->name);
    if (!cover && cover_page && (cover = shelf_find(&the.shelf, cover_page)) && !on_picture(cover, &is)) cover = picture_on(cover_page);
    if (!cover && the.spine_count) cover = picture_on(the.spine[0].path);
    return cover;
}

// ── EPUB ──

static int ends(const char *name, const char *with) {
    size_t size = strlen(name), end = strlen(with);
    return size >= end && !strcmp(name + size - end, with);
}

// Fonts may be mixed up to keep them in their book; everything else that is encrypted needs the key of a shop
static int is_locked(void) {
    static const char *const FONTS[] = {"http://www.idpf.org/2008/embedding", "http://ns.adobe.com/pdf/enc#RC"};
    const Inner *list = shelf_find(&the.shelf, "META-INF/encryption.xml");
    size_t size;
    const char *text = list ? shelf_page(&the.shelf, list, &size) : NULL;
    for (size_t i = 0; i < the.shelf.count; i++)
        if (the.shelf.files[i].is_locked) return 1;
    if (!text) return 0;
    Scan s = {text, text + size};
    Token t;
    int is_data = 0;
    while (next_token(&s, &t)) {
        if (!strcmp(t.name, "encrypteddata")) is_data = t.kind == OPEN;
        if (is_data && t.kind == OPEN && !strcmp(t.name, "encryptionmethod")) {
            char *way = attribute(&t, "algorithm");
            if (way && strcmp(way, FONTS[0]) && strcmp(way, FONTS[1])) return 1;
            is_data = 0;
        }
    }
    return 0;
}

static const Inner *open_epub(const Source *source) {
    int error = shelf_zip(&the.shelf, source);
    if (error) fail(error);
    const Inner *file = shelf_find(&the.shelf, "META-INF/container.xml"), *package = NULL;
    size_t size;
    const char *text = file ? shelf_page(&the.shelf, file, &size) : NULL;
    if (text) {
        Scan s = {text, text + size};
        Token t;
        while (!package && next_token(&s, &t)) {
            char *path = t.kind == OPEN && !strcmp(t.name, "rootfile") ? attribute(&t, "full-path") : NULL;
            if (path && (path = address("", path, NULL))) package = shelf_find(&the.shelf, path);
        }
    }
    for (size_t i = 0; !package && i < the.shelf.count; i++)
        if (ends(the.shelf.files[i].name, ".opf")) package = &the.shelf.files[i];
    if (!package) fail(NOT_AN_ARCHIVE);
    if (is_locked()) the.flags |= LOCKED;
    return package;
}

// ── Kindle ──

static void add_parts(const MOBIPart *part, const char *kind) {
    for (; part; part = part->next) {
        if (!part->size || !part->data || part->size > UINT32_MAX) continue;
        char name[64];
        snprintf(name, sizeof name, "%s%05zu.%s", kind, part->uid, mobi_get_filemeta_by_type(part->type).extension);
        Inner *file = shelf_add(&the.shelf, keep_text(name, strlen(name)));
        file->bytes = part->data;
        file->size = (uint32_t)part->size;
    }
}

#ifdef __APPLE__
// On a Mac fdopen refuses when no more files may be opened, although this one is open
static int read_more(void *fd, char *to, int size) { return (int)read((int)(intptr_t)fd, to, (size_t)size); }
static fpos_t go_to(void *fd, fpos_t at, int from) { return lseek((int)(intptr_t)fd, at, from); }
#endif

static const Inner *open_kindle(const Source *source) {
#ifdef __APPLE__
    FILE *file = lseek(source->parts->fd, 0, SEEK_SET) < 0 ? NULL : funopen((void *)(intptr_t)source->parts->fd, read_more, NULL, go_to, NULL);
#elif defined _WIN32
    FILE *file = _lseeki64(source->parts->fd, 0, SEEK_SET) < 0 ? NULL : _fdopen(source->parts->fd, "rb");
#else
    FILE *file = lseek(source->parts->fd, 0, SEEK_SET) < 0 ? NULL : fdopen(source->parts->fd, "rb");
#endif
    MOBIData *m = mobi_init();
    if (!file || !m) fail(MEMORY);
    MOBI_RET result = mobi_load_file(m, file);
    // It says "no memory" when a damaged number asks for too much
    if (result != MOBI_SUCCESS) fail(DAMAGED);
    the.format = mobi_is_kf8(m) ? AZW3 : MOBI;
    the.title = mobi_meta_get_title(m);
    the.author = mobi_meta_get_author(m);
    if (mobi_is_encrypted(m)) {
        // What it is called and its cover are not locked
        const MOBIExthHeader *at = mobi_get_exthrecord_by_tag(m, EXTH_COVEROFFSET);
        const MOBIPdbRecord *record = at ? mobi_get_record_by_seqnumber(m, mobi_get_first_resource_record(m) + mobi_decode_exthvalue(at->data, at->size)) : NULL;
        the.flags |= LOCKED;
        if (!record || !record->data || record->size > UINT32_MAX) return NULL;
        Inner *cover = shelf_add(&the.shelf, "cover");
        cover->bytes = record->data;
        cover->size = (uint32_t)record->size;
        return cover;
    }
    if (mobi_is_replica(m)) fail(UNSUPPORTED);  // a PDF in a Kindle file
    MOBIRawml *raw = mobi_init_rawml(m);
    if (!raw) fail(MEMORY);
    result = mobi_parse_rawml(raw, m);
    if (!raw->markup) fail(result == MOBI_FILE_UNSUPPORTED ? UNSUPPORTED : DAMAGED);
    add_parts(raw->markup, "part");
    add_parts(raw->flow ? raw->flow->next : NULL, "flow");
    add_parts(raw->resources, "resource");
    for (size_t i = 0; i < the.shelf.count; i++)
        if (ends(the.shelf.files[i].name, ".opf")) return &the.shelf.files[i];
    return NULL;
}

// ── What leaves ──

static int on_block(const Block *b) {
    uint8_t head[12];
    put32(head, b->number);
    put32(head + 4, b->value);
    head[8] = b->kind, head[9] = b->level, head[10] = b->align, head[11] = b->flags;
    frame('B', head, sizeof head, b->runs, b->size);
    if (the.titles_are_lines && b->kind == HEADING && b->level <= 2) {
        Text title = {0};
        for (size_t at = 0, size; at < b->size && title.size < MOST_TITLE; at += RUN_HEAD + size) {
            size = le32(b->runs + at + 5);
            if (!(b->runs[at] & IMAGE)) text_add(&title, (char *)b->runs + at + RUN_HEAD, size);
        }
        for (char *p = title.bytes; p && *p; p++)
            if (*p == '\n') *p = ' ';
        if (title.size) add_line(title.bytes, NULL, NULL, b->number, b->level);
    }
    return 1;
}

static void give_info(uint32_t cover) {
    const char *words[] = {the.title, the.author, the.language, the.publisher, the.year};
    uint8_t head[6] = {the.format, the.flags};
    Text all = {0};
    put32(head + 2, cover);
    for (size_t i = 0; i < sizeof words / sizeof *words; i++) {
        size_t size = words[i] ? strlen(words[i]) : 0;
        if (size > MOST_TITLE)  // not in the middle of a letter
            for (size = MOST_TITLE; size && (words[i][size] & 0xc0) == 0x80; size--) {}
        text_add(&all, words[i] ? words[i] : "", size);
        text_add(&all, "", 1);
    }
    frame('I', head, sizeof head, all.bytes, all.size);
}

static void give_contents(const Pages *pages) {
    size_t count;
    const Link *links = pages_links(pages, &count);
    for (size_t i = the.line_count; i-- > 0;) {
        // The title of a part that leads nowhere leads to the first chapter in it
        Line *line = &the.lines[i];
        if (line->block < 0 && line->path) line->block = pages_place(pages, line->path, line->place);
        if (line->block < 0 && i + 1 < the.line_count && the.lines[i + 1].level > line->level) line->block = the.lines[i + 1].block;
    }
    for (size_t i = 0; i < the.line_count; i++) {
        const Line *line = &the.lines[i];
        int64_t block = line->block;
        uint8_t head[5];
        put32(head, block < 0 ? NONE : (uint32_t)block);
        head[4] = line->level;
        frame('H', head, sizeof head, line->title, strlen(line->title));
    }
    for (size_t i = 0; i < count; i++) {
        uint8_t head[9];
        char *path = keep_text(links[i].to, strlen(links[i].to)), *hash = links[i].is_outside ? NULL : strchr(path, '#');
        if (hash) *hash++ = 0;
        int64_t block = links[i].is_outside ? -1 : pages_place(pages, path, hash);
        put32(head, (uint32_t)i + 1);
        put32(head + 4, block < 0 ? NONE : (uint32_t)block);
        head[8] = links[i].is_note;
        frame('L', head, sizeof head, links[i].is_outside ? links[i].to : "", links[i].is_outside ? strlen(links[i].to) : 0);
    }
}

int book(const Source *source, int is_short, const uint32_t *wanted, size_t wanted_count) {
    uint8_t start[68] = {0}, end[4] = {0};
    if (raw_read(source, 0, start, sizeof start) < 0) fail(IO);
    int is_epub = !memcmp(start, "PK", 2), is_kindle = !memcmp(start + 60, "BOOKMOBI", 8) || !memcmp(start + 60, "TEXtREAd", 8);
    // The newest books of Kindle, and the locked ones among them
    if (!is_epub && !is_kindle) fail(!memcmp(start, "\xea" "DRMION", 7) ? NEEDS_PASSWORD : !memcmp(start, "CONT", 4) || !memcmp(start, "TPZ", 3) ? UNSUPPORTED : NOT_AN_ARCHIVE);
    const Inner *package = is_epub ? open_epub(source) : open_kindle(source), *cover;
    if (wanted) {
        for (size_t i = 0; i < wanted_count; i++) give_picture(wanted[i]);
        frame('Q', end, sizeof end, "", 0);
        return 0;
    }
    the.pictures = keep((the.shelf.count + 1) * sizeof *the.pictures);
    cover = the.flags & LOCKED && !is_epub ? package : package ? read_package(package) : NULL;
    if (!the.spine_count)
        for (size_t i = 0; i < the.shelf.count; i++) {
            const char *name = the.shelf.files[i].name;
            if (ends(name, ".html") || ends(name, ".xhtml") || ends(name, ".htm")) add_to_spine((Item){.path = name, .is_linear = 1});
        }
    Picture is;
    the.cover = cover && on_picture(cover, &is) ? is.number : NONE;
    give_info(the.cover);
    if (the.cover != NONE) give_picture(the.cover);
    if (is_short || the.flags & LOCKED) {
        frame('Q', end, sizeof end, "", 0);
        return 0;
    }
    fflush(stdout);

    Reader reader = {on_block, on_picture, the.cover};
    Pages *pages = pages_start(&the.shelf, &reader);
    uint64_t done = 0, all = 0;
    the.titles_are_lines = the.line_count < 2;
    if (the.titles_are_lines) the.line_count = 0;
    for (size_t i = 0; i < the.spine_count; i++) {
        const Inner *file = shelf_find(&the.shelf, the.spine[i].path);
        all += file ? file->size : 0;
    }
    for (int is_linear = 1, more = 1; is_linear >= 0; is_linear--)
        for (size_t i = 0; more && i < the.spine_count; i++) {
            const Inner *file = the.spine[i].is_linear == is_linear ? shelf_find(&the.shelf, the.spine[i].path) : NULL;
            if (!file) continue;
            if (done > MOST_BOOK) break;  // no book is that long, but a trick may be
            uint8_t progress[16];
            put64(progress, done);
            put64(progress + 8, all);
            frame('P', progress, sizeof progress, "", 0);
            // Some books have pictures in the place of pages
            more = ends(file->name, "htm") || ends(file->name, "html") || ends(file->name, "xml") || !on_picture(file, &is) ? pages_read(pages, file) : pages_picture(pages, file);
            done += file->size;
            fflush(stdout);
        }
    give_contents(pages);
    put32(end, pages_count(pages));
    frame('Q', end, sizeof end, "", 0);
    return 0;
}
