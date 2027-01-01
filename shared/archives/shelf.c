// The files inside of a book: of the ZIP that an EPUB is, or those that were made of a Kindle book before.
#include "book.h"
#include "book-tables.h"
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

enum { MOST_FILES = 200000, END_SIZE = 22, ENTRY_SIZE = 46, LOCAL_SIZE = 30 };

// ── Memory ──

void *keep(size_t size) {
    static char *rest;
    static size_t left;
    size = (size + 15) & ~(size_t)15;
    if (size > 1 << 16) {
        void *large = calloc(1, size);
        if (!large) fail(MEMORY);
        return large;
    }
    if (size > left) {
        rest = calloc(1, left = 1 << 20);
        if (!rest) fail(MEMORY);
    }
    void *given = rest;
    rest += size;
    left -= size;
    return given;
}

char *keep_text(const char *text, size_t size) {
    char *copy = keep(size + 1);
    memcpy(copy, text, size);
    return copy;
}

void text_add(Text *t, const char *bytes, size_t size) {
    if (t->size + size + 1 > t->room) {
        t->room = (t->size + size + 1) * 2;
        t->bytes = realloc(t->bytes, t->room);
        if (!t->bytes) fail(MEMORY);
    }
    if (size) memcpy(t->bytes + t->size, bytes, size);
    t->bytes[t->size += size] = 0;
}

void text_letter(Text *t, uint32_t c) {
    char b[4];
    if (!c || c > 0x10ffff || (c >= 0xd800 && c < 0xe000)) c = 0xfffd;
    if (c < 0x80) b[0] = (char)c, text_add(t, b, 1);
    else if (c < 0x800) b[0] = (char)(0xc0 | c >> 6), b[1] = (char)(0x80 | (c & 63)), text_add(t, b, 2);
    else if (c < 0x10000) b[0] = (char)(0xe0 | c >> 12), b[1] = (char)(0x80 | (c >> 6 & 63)), b[2] = (char)(0x80 | (c & 63)), text_add(t, b, 3);
    else b[0] = (char)(0xf0 | c >> 18), b[1] = (char)(0x80 | (c >> 12 & 63)), b[2] = (char)(0x80 | (c >> 6 & 63)), b[3] = (char)(0x80 | (c & 63)), text_add(t, b, 4);
}

static uint64_t sum_of(const char *name) {
    uint64_t sum = 14695981039346656037u;
    for (; *name; name++) sum = (sum ^ (uint8_t)*name) * 1099511628211u;
    return sum ^ sum >> 29;
}

int64_t names_get(const Names *n, const char *name) {
    if (!n->room) return -1;
    for (const struct Name *e = n->rows[sum_of(name) & (n->room - 1)]; e; e = e->next)
        if (!strcmp(e->name, name)) return e->value;
    return -1;
}

void names_set(Names *n, const char *name, int64_t value) {
    if (names_get(n, name) >= 0) return;
    if (n->count >= n->room) {
        Names larger = {keep((n->room ? n->room * 4 : 256) * sizeof *n->rows), n->count, n->room ? n->room * 4 : 256};
        for (size_t i = 0; i < n->room; i++)
            for (struct Name *e = n->rows[i], *next; e; e = next) {
                struct Name **row = &larger.rows[sum_of(e->name) & (larger.room - 1)];
                next = e->next;
                e->next = *row;
                *row = e;
            }
        *n = larger;
    }
    struct Name *e = keep(sizeof *e), **row = &n->rows[sum_of(name) & (n->room - 1)];
    *e = (struct Name){keep_text(name, strlen(name)), value, *row};
    *row = e;
    n->count++;
}

// ── Files ──

static char *lower(const char *name) {
    char *copy = keep_text(name, strlen(name));
    for (char *p = copy; *p; p++)
        if (*p >= 'A' && *p <= 'Z') *p += 32;
    return copy;
}

Inner *shelf_add(Shelf *shelf, const char *name) {
    shelf->files = grown(shelf->files, shelf->count, &shelf->room, sizeof *shelf->files);
    if (!shelf->files) fail(MEMORY);
    Inner *file = &shelf->files[shelf->count];
    *file = (Inner){.name = name};
    names_set(&shelf->names, name, (int64_t)shelf->count);
    // Books made on Windows do not always keep to capital letters. "//" is in no true name.
    Text other = {0};
    text_add(&other, "//", 2);
    text_add(&other, lower(name), strlen(name));
    names_set(&shelf->names, other.bytes, (int64_t)shelf->count);
    free(other.bytes);
    shelf->count++;
    return file;
}

Inner *shelf_find(const Shelf *shelf, const char *name) {
    int64_t at = names_get(&shelf->names, name);
    if (at < 0) {
        Text other = {0};
        text_add(&other, "//", 2);
        text_add(&other, lower(name), strlen(name));
        at = names_get(&shelf->names, other.bytes);
        free(other.bytes);
    }
    return at < 0 ? NULL : &shelf->files[at];
}

int shelf_zip(Shelf *shelf, const Source *source) {
    uint8_t *tail, *list;
    int64_t whole = source->raw_size, tail_size = whole < 65557 ? whole : 65557, at;
    shelf->source = source;
    if (whole < END_SIZE) return NOT_AN_ARCHIVE;
    tail = keep((size_t)tail_size);
    if (raw_read(source, whole - tail_size, tail, (size_t)tail_size) != tail_size) return IO;
    for (at = tail_size - END_SIZE; at >= 0 && le32(tail + at) != 0x06054b50; at--) {}
    if (at < 0) return DAMAGED;
    uint32_t count = le16(tail + at + 10), size = le32(tail + at + 12), offset = le32(tail + at + 16);
    int64_t start = whole - tail_size + at - size, before = start - offset;  // something may stand before the ZIP
    if (start < 0 || before < 0 || count == 0xffff) return DAMAGED;
    list = keep((size_t)size + 1);
    if (raw_read(source, start, list, size) != size) return IO;
    for (uint32_t p = 0; count && shelf->count < MOST_FILES; count--) {
        if (size - p < ENTRY_SIZE || le32(list + p) != 0x02014b50) return shelf->count ? OK : DAMAGED;
        uint32_t name_size = le16(list + p + 28), step = ENTRY_SIZE + name_size + le16(list + p + 30) + le16(list + p + 32);
        if (size - p < step) return shelf->count ? OK : DAMAGED;
        char *name = keep_text((char *)list + p + ENTRY_SIZE, name_size);
        for (char *c = name; *c; c++)
            if (*c == '\\') *c = '/';
        Inner *file = shelf_add(shelf, name);
        file->at = before + le32(list + p + 42);
        file->method = le16(list + p + 10);
        file->is_locked = list[p + 8] & 1;
        file->packed = le32(list + p + 20);
        file->size = le32(list + p + 24);
        p += step;
    }
    return OK;
}

static voidpf give_memory(voidpf unused, uInt count, uInt size) { return (void)unused, calloc(count, size); }
static void take_memory(voidpf unused, voidpf memory) { (void)unused, free(memory); }

const uint8_t *shelf_read(const Shelf *shelf, const Inner *file, size_t most, int is_start, size_t *size) {
    uint8_t head[LOCAL_SIZE];
    *size = file->size;
    if (file->bytes) return file->bytes;
    if (file->size > most) {
        if (!is_start) return NULL;
        *size = most;
    }
    if (file->is_locked || (file->method != 0 && file->method != 8)) return NULL;
    if (raw_read(shelf->source, file->at, head, LOCAL_SIZE) != LOCAL_SIZE || le32(head) != 0x04034b50) return NULL;
    int64_t at = file->at + LOCAL_SIZE + le16(head + 26) + le16(head + 28), end = at + file->packed;
    if (end > shelf->source->raw_size) return NULL;
    uint8_t *out = calloc(1, *size + 1);
    if (!out) fail(MEMORY);
    if (!file->method) {
        if (raw_read(shelf->source, at, out, *size) == (int64_t)*size) return out;
        return free(out), NULL;
    }
    static uint8_t in[1 << 16];
    z_stream z = {.next_out = out, .avail_out = (uInt)*size, .zalloc = give_memory, .zfree = take_memory};
    if (inflateInit2(&z, -15) != Z_OK) fail(MEMORY);
    int result = Z_OK;
    while (result == Z_OK && z.avail_out && at < end) {
        size_t part = end - at < (int64_t)sizeof in ? (size_t)(end - at) : sizeof in;
        if (raw_read(shelf->source, at, in, part) != (int64_t)part) break;
        at += (int64_t)part;
        z.next_in = in;
        z.avail_in = (uInt)part;
        result = inflate(&z, Z_NO_FLUSH);
    }
    *size -= z.avail_out;
    inflateEnd(&z);
    // What could be read of a damaged page is better than nothing
    if (*size) return out;
    return free(out), NULL;
}

// ── Letters ──

// The next one from UTF-8; 0xfffd for what is none
static uint32_t from_utf8(const uint8_t **p, const uint8_t *end) {
    uint32_t c = *(*p)++;
    int more = c < 0x80 ? 0 : c >= 0xc2 && c < 0xe0 ? 1 : c >= 0xe0 && c < 0xf0 ? 2 : c >= 0xf0 && c < 0xf5 ? 3 : -1;
    static const uint32_t LEAST[] = {0, 0x80, 0x800, 0x10000};
    if (more < 0) return 0xfffd;
    if (more) c &= 0x3fu >> more;
    for (int i = 0; i < more; i++) {
        if (*p == end || (**p & 0xc0) != 0x80) return 0xfffd;
        c = c << 6 | (*(*p)++ & 0x3f);
    }
    return c < LEAST[more] || c > 0x10ffff || (c >= 0xd800 && c < 0xe000) ? 0xfffd : c;
}

static int page_of(const char *bytes, size_t size) {
    // <?xml encoding="..."?> or <meta charset="...">, at the beginning
    static const struct { const char *name; int page; } KNOWN[] = {{"windows-1252", 0}, {"iso-8859-1", 0}, {"us-ascii", 0}, {"windows-1250", 1}, {"iso-8859-2", 2}, {"windows-1251", 3}, {"koi8-r", 4}};
    char start[1025];
    size_t count = size < 1024 ? size : 1024;
    for (size_t i = 0; i < count; i++) start[i] = (char)(bytes[i] >= 'A' && bytes[i] <= 'Z' ? bytes[i] + 32 : bytes[i] ? bytes[i] : ' ');
    start[count] = 0;
    const char *at = strstr(start, "encoding=");
    if (!at) at = strstr(start, "charset=");
    if (!at) return -1;
    at = strchr(at, '=') + 1;
    at += *at == '"' || *at == '\'';
    for (size_t i = 0; i < sizeof KNOWN / sizeof *KNOWN; i++)
        if (!strncmp(at, KNOWN[i].name, strlen(KNOWN[i].name))) return KNOWN[i].page;
    return -1;
}

const char *shelf_page(const Shelf *shelf, const Inner *file, size_t *size) {
    const uint8_t *bytes = shelf_read(shelf, file, MOST_PAGE, 0, size), *p = bytes, *end;
    Text out = {0};
    if (!bytes) return NULL;
    end = bytes + *size;
    if (*size >= 2 && ((p[0] == 0xff && p[1] == 0xfe) || (p[0] == 0xfe && p[1] == 0xff))) {
        int low = p[0] == 0xff ? 0 : 1;
        for (p += 2; end - p >= 2; p += 2) {
            uint32_t c = (uint32_t)(p[low] | p[!low] << 8);
            if (c >= 0xd800 && c < 0xdc00 && end - p >= 4) {
                uint32_t d = (uint32_t)(p[2 + low] | p[2 + !low] << 8);
                if (d >= 0xdc00 && d < 0xe000) c = 0x10000 + ((c - 0xd800) << 10) + (d - 0xdc00), p += 2;
            }
            text_letter(&out, c);
        }
    } else {
        if (*size >= 3 && p[0] == 0xef && p[1] == 0xbb && p[2] == 0xbf) p += 3;
        int page = -1, is_good = 1;
        const uint8_t *start = p;
        while (p < end && is_good) is_good = from_utf8(&p, end) != 0xfffd || (p - start >= 3 && p[-3] == 0xef && p[-2] == 0xbf && p[-1] == 0xbd);
        size_t rest = *size - (size_t)(start - bytes);
        if (is_good && (!rest || !memchr(start, 0, rest))) {
            *size = rest;
            return (const char *)start;
        }
        page = page_of((const char *)start, (size_t)(end - start));
        for (p = start; p < end;) {
            if (page >= 0) text_letter(&out, *p < 0x80 ? *p : PAGES[page][*p - 0x80]), p++;
            else text_letter(&out, from_utf8(&p, end));
        }
    }
    text_add(&out, "", 0);
    if (!file->bytes) free((void *)bytes);
    *size = out.size;
    return out.bytes;
}

// ── Words of HTML ──

static int is_space(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'; }

static const char *find(const char *at, const char *end, const char *what) {
    size_t size = strlen(what);
    for (; (size_t)(end - at) >= size; at++) {
        at = memchr(at, what[0], (size_t)(end - at) - size + 1);
        if (!at) return NULL;
        if (!memcmp(at, what, size)) return at;
    }
    return NULL;
}

int next_token(Scan *s, Token *t) {
    *t = (Token){.kind = END};
    while (s->at < s->end) {
        const char *p = s->at, *q;
        if (*p != '<' || s->end - p < 2 || !(p[1] == '/' || p[1] == '!' || p[1] == '?' || (p[1] | 32) >= 'a')) {
            q = s->end - p > 1 ? memchr(p + 1, '<', (size_t)(s->end - p - 1)) : NULL;
            t->kind = WORDS;
            t->start = p;
            s->at = t->end = q ? q : s->end;
            return 1;
        }
        if (s->end - p >= 4 && !memcmp(p, "<!--", 4)) {
            q = find(p + 4, s->end, "-->");
            s->at = q ? q + 3 : s->end;
            continue;
        }
        if (s->end - p >= 9 && !memcmp(p, "<![CDATA[", 9)) {
            q = find(p + 9, s->end, "]]>");
            *t = (Token){.kind = WORDS, .start = p + 9, .end = q ? q : s->end, .is_plain = 1};
            s->at = q ? q + 3 : s->end;
            if (t->start == t->end) continue;
            return 1;
        }
        if (p[1] == '!' || p[1] == '?') {
            // A DOCTYPE may have a list of its own in brackets
            int depth = 0;
            for (q = p + 2; q < s->end && (*q != '>' || depth > 0); q++) depth += *q == '[' ? 1 : *q == ']' ? -1 : 0;
            s->at = q < s->end ? q + 1 : s->end;
            continue;
        }
        t->kind = p[1] == '/' ? CLOSE : OPEN;
        p += t->kind == CLOSE ? 2 : 1;
        size_t n = 0;
        for (; p < s->end && !is_space(*p) && *p != '>' && *p != '/'; p++) {
            if (*p == ':') n = 0;
            else if (n < sizeof t->name - 1) t->name[n++] = (char)(*p >= 'A' && *p <= 'Z' ? *p + 32 : *p);
        }
        t->name[n] = 0;
        t->start = p;
        for (char quote = 0; p < s->end && (quote || *p != '>'); p++) {
            if (quote) quote = *p == quote ? 0 : quote;
            else if ((*p == '"' || *p == '\'') && p > t->start && p[-1] == '=') quote = *p;
        }
        t->end = p;
        t->is_empty = p > t->start && p[-1] == '/';
        s->at = p < s->end ? p + 1 : s->end;
        return 1;
    }
    return 0;
}

static int order(const void *name, const void *row) { return strcmp(name, row); }

uint32_t next_letter(const char **p, const char *end, int is_plain) {
    if (**p != '&' || is_plain) return from_utf8((const uint8_t **)p, (const uint8_t *)end);
    const char *at = *p + 1;
    char name[9] = {0};
    size_t n = 0;
    if (at < end && *at == '#') {
        int is_hex = ++at < end && (*at | 32) == 'x';
        uint32_t value = 0;
        const char *start = at += is_hex;
        for (; at < end && at - start < 9; at++) {
            int digit = *at >= '0' && *at <= '9' ? *at - '0' : is_hex && (*at | 32) >= 'a' && (*at | 32) <= 'f' ? (*at | 32) - 'a' + 10 : -1;
            if (digit < 0) break;
            value = value > 0x110000 ? value : value * (is_hex ? 16 : 10) + (uint32_t)digit;
        }
        if (at == start) return (*p)++, '&';
        *p = at + (at < end && *at == ';');
        // Old programs meant the letters of Windows
        return value >= 0x80 && value < 0xa0 ? PAGES[0][value - 0x80] : value;
    }
    for (; at < end && n < 8 && ((*at | 32) >= 'a' ? (*at | 32) <= 'z' : *at >= '0' && *at <= '9'); at++) name[n++] = *at;
    const void *row = at < end && *at == ';' ? bsearch(name, LETTERS, sizeof LETTERS / sizeof *LETTERS, sizeof *LETTERS, order) : NULL;
    if (!row) return (*p)++, '&';
    *p = at + 1;
    return LETTERS[((const char *)row - (const char *)LETTERS) / (ptrdiff_t)sizeof *LETTERS].letter;
}

char *attribute(const Token *t, const char *name) {
    size_t size = strlen(name);
    for (const char *p = t->start; p < t->end;) {
        while (p < t->end && (is_space(*p) || *p == '/')) p++;
        const char *start = p, *stop, *value, *value_end;
        while (p < t->end && !is_space(*p) && *p != '=' && *p != '/') p++;
        stop = value = value_end = p;
        while (p < t->end && is_space(*p)) p++;
        if (p < t->end && *p == '=') {
            for (p++; p < t->end && is_space(*p);) p++;
            char quote = p < t->end && (*p == '"' || *p == '\'') ? *p++ : 0;
            value = p;
            while (p < t->end && (quote ? *p != quote : !is_space(*p))) p++;
            value_end = p;
            if (quote && p < t->end) p++;
            if (!quote && value_end == t->end && t->is_empty && value_end > value) value_end--;
        }
        const char *from = start;
        if (!strchr(name, ':'))
            for (const char *q = start; q < stop; q++)
                if (*q == ':') from = q + 1;
        int is_same = (size_t)(stop - from) == size;
        for (size_t i = 0; is_same && i < size; i++) is_same = (from[i] >= 'A' && from[i] <= 'Z' ? from[i] + 32 : from[i]) == name[i];
        if (is_same && size) {
            Text text = {0};
            while (value < value_end) text_letter(&text, next_letter(&value, value_end, 0));
            char *result = keep_text(text.bytes ? text.bytes : "", text.size);
            free(text.bytes);
            return result;
        }
        if (p == start) p++;
    }
    return NULL;
}

char *words_inside(Scan *s, const char *name) {
    Text text = {0};
    Token t;
    int depth = 1, has_space = 0;
    while (next_token(s, &t)) {
        if (t.kind == CLOSE && !strcmp(t.name, name) && !--depth) break;
        if (t.kind == OPEN && !t.is_empty && !strcmp(t.name, name)) depth++;
        if (t.kind != WORDS) continue;
        for (const char *p = t.start; p < t.end && text.size < 4096;) {
            uint32_t c = next_letter(&p, t.end, t.is_plain);
            if (c <= ' ' || c == 0xa0) has_space = text.size > 0;
            else {
                if (has_space) text_add(&text, " ", 1), has_space = 0;
                text_letter(&text, c);
            }
        }
    }
    char *result = keep_text(text.bytes ? text.bytes : "", text.size);
    free(text.bytes);
    return result;
}

int has_word(const char *list, const char *word) {
    size_t size = strlen(word);
    for (const char *p = list; p && (p = strstr(p, word)); p += size)
        if ((p == list || is_space(p[-1])) && (!p[size] || is_space(p[size]))) return 1;
    return 0;
}

// ── Addresses ──

int is_outside(const char *to) {
    const char *p = to;
    if (to[0] == '/' && to[1] == '/') return 1;
    while ((*p | 32) >= 'a' && (*p | 32) <= 'z') p++;
    return p > to && *p == ':';
}

char *address(const char *from, const char *to, char **place) {
    const char *hash = strchr(to, '#'), *slash = strrchr(from, '/'), *end = hash ? hash : to + strlen(to);
    if (place) *place = NULL;
    if (is_outside(to)) return NULL;
    size_t room = strlen(from) + strlen(to) + 2, n = 0;
    char *path = keep(room), *plain = keep(strlen(to) + 1), *q = plain;
    for (const char *p = to; *p; p++) {
        int high = -1, low = -1;
        if (*p == '%' && p[1] && p[2]) {
            static const char DIGITS[] = "0123456789abcdef";
            const char *a = strchr(DIGITS, p[1] | 32), *b = strchr(DIGITS, p[2] | 32);
            if (a && b) high = (int)(a - DIGITS), low = (int)(b - DIGITS);
        }
        if (p == hash) *q++ = 0, hash = q, to = NULL;
        else if (high >= 0 && (high || low)) *q++ = (char)(high << 4 | low), p += 2;
        else *q++ = *p;
    }
    *q = 0;
    if (!to && place) *place = (char *)hash;
    if (!*plain && end) {
        strcpy(path, from);  // a place on the same page
        return path;
    }
    if (*plain != '/' && slash) memcpy(path, from, n = (size_t)(slash - from) + 1);
    for (const char *p = plain; *p;) {
        size_t part = strcspn(p, "/?");
        if (part == 2 && !memcmp(p, "..", 2)) {
            if (!n) return NULL;
            for (n--; n && path[n - 1] != '/'; n--) {}
        } else if (part && !(part == 1 && *p == '.')) {
            memcpy(path + n, p, part);
            n += part;
            if (p[part] == '/') path[n++] = '/';
        }
        p += part;
        if (*p == '?') break;
        p += *p == '/';
    }
    path[n] = 0;
    return path;
}
