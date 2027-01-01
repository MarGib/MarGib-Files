// From a page of HTML to blocks: paragraphs, headings, items, cells and pictures. Of its looks only what carries meaning stays;
// letters, sizes and colours are chosen by the reader.
#include "book.h"
#include <stdlib.h>
#include <string.h>

enum { UNSET = -1, LARGE_PICTURE = 200, LARGEST_TITLE = 300, MOST_CELL = 2000, MOST_COLUMNS = 24 };

// ── What is read of CSS ──

typedef struct {
    int8_t align, bold, italic, underlined, struck, raised, typed, pre;  // raised: 1 up, 2 down
    int8_t is_hidden, is_new_page, page_ends, has_space, has_no_sign;
    int16_t size;  // in percent; 0 is not set. Negative: of that around it
} Style;

static const Style NOT_SET = {UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, UNSET, 0};

typedef struct {
    Names names;  // "p", ".title" and "p.title"
    Style *styles;
    size_t count, room;
} Sheet;

static int starts(const char *text, const char *with) { return !strncmp(text, with, strlen(with)); }

// Percent of the usual size, negative when it depends on that around it
static int16_t size_from(const char *v) {
    static const struct { const char *name; int16_t size; } WORDS_FOR[] = {
        {"xx-small", 60}, {"x-small", 70}, {"small", 85}, {"medium", 100}, {"large", 120}, {"x-large", 150}, {"xx-large", 200}, {"larger", -120}, {"smaller", -85}};
    for (size_t i = 0; i < sizeof WORDS_FOR / sizeof *WORDS_FOR; i++)
        if (!strcmp(v, WORDS_FOR[i].name)) return WORDS_FOR[i].size;
    char *unit;
    double n = strtod(v, &unit);
    if (!(n > 0 && n < 1000)) return 0;
    double size = starts(unit, "rem") ? n * 100 : starts(unit, "em") ? -n * 100 : *unit == '%' ? -n : starts(unit, "px") ? n * 100 / 16 : starts(unit, "pt") ? n * 100 / 12 : 0;
    return (int16_t)(size > 1000 ? 1000 : size < -1000 ? -1000 : size);
}

// Whether it is more than the usual line between two paragraphs
static int is_wide(const char *v) {
    char *unit;
    double n = strtod(v, &unit);
    return starts(unit, "px") ? n >= 8 : starts(unit, "pt") ? n >= 6 : *unit == '%' ? n >= 2 : n >= 0.5;
}

static void declare(Style *s, const char *name, const char *v) {
    if (!strcmp(name, "text-align")) s->align = starts(v, "cent") ? 2 : starts(v, "right") || !strcmp(v, "end") ? 3 : starts(v, "left") || !strcmp(v, "start") ? 1 : starts(v, "justify") ? 0 : s->align;
    else if (!strcmp(name, "font-weight")) s->bold = starts(v, "bold") || (*v >= '6' && *v <= '9' && strlen(v) >= 3);
    else if (!strcmp(name, "font-style")) s->italic = starts(v, "italic") || starts(v, "oblique");
    else if (starts(name, "text-decoration")) {
        if (strstr(v, "underline")) s->underlined = 1;
        else if (strstr(v, "line-through")) s->struck = 1;
        else if (starts(v, "none")) s->underlined = s->struck = 0;
    } else if (!strcmp(name, "vertical-align")) s->raised = !strcmp(v, "super") ? 1 : !strcmp(v, "sub") ? 2 : !strcmp(v, "baseline") ? 0 : s->raised;
    else if (!strcmp(name, "font-family")) s->typed = strstr(v, "mono") || strstr(v, "courier") || strstr(v, "consolas");
    else if (!strcmp(name, "font-size")) s->size = size_from(v);
    else if (!strcmp(name, "white-space")) s->pre = starts(v, "pre") && strcmp(v, "pre-line");
    else if (!strcmp(name, "display")) s->is_hidden = !strcmp(v, "none");
    else if (!strcmp(name, "visibility")) s->is_hidden = !strcmp(v, "hidden");
    else if (starts(name, "list-style")) s->has_no_sign = strstr(v, "none") != NULL;
    else if (!strcmp(name, "margin") || !strcmp(name, "margin-top")) s->has_space = (int8_t)is_wide(v);
    else if (!strcmp(name, "page-break-before") || !strcmp(name, "break-before")) s->is_new_page = starts(v, "always") || !strcmp(v, "page") || !strcmp(v, "left") || !strcmp(v, "right");
    else if (!strcmp(name, "page-break-after") || !strcmp(name, "break-after")) s->page_ends = starts(v, "always") || !strcmp(v, "page") || !strcmp(v, "left") || !strcmp(v, "right");
}

static int is_space(char c) { return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f'; }

// "text-align: center; font-weight: bold"
static void declare_all(Style *s, const char *p, const char *end) {
    char name[32], value[80];
    while (p < end) {
        size_t n = 0, v = 0;
        for (; p < end && *p != ':' && *p != ';'; p++)
            if (!is_space(*p) && n < sizeof name - 1) name[n++] = (char)(*p >= 'A' && *p <= 'Z' ? *p + 32 : *p);
        if (p < end && *p == ':')
            for (p++; p < end && *p != ';'; p++) {
                if (is_space(*p) && !v) continue;
                if (*p == '!') {
                    while (p + 1 < end && p[1] != ';') p++;
                    continue;
                }
                if (v < sizeof value - 1) value[v++] = (char)(*p >= 'A' && *p <= 'Z' ? *p + 32 : is_space(*p) ? ' ' : *p);
            }
        while (v && value[v - 1] == ' ') v--;
        name[n] = value[v] = 0;
        if (n && v) declare(s, name, value);
        p += p < end;
    }
}

static void cover_style(Style *s, const Style *with) {
    int8_t *to = &s->align;
    const int8_t *from = &with->align;
    for (size_t i = 0; i < offsetof(Style, has_no_sign) + 1; i++)
        if (from[i] != UNSET) to[i] = from[i];
    if (with->size) s->size = with->size;
}

static const char *after_braces(const char *p, const char *end) {
    for (int depth = 0; p < end; p++) {
        if (*p == '{') depth++;
        else if (*p == '}' && --depth <= 0) return p + 1;
        else if (*p == ';' && !depth) return p + 1;
    }
    return end;
}

static void sheet_read(Sheet *sheet, const char *text, size_t size) {
    // Without remarks
    char *plain = malloc(size + 1), *q = plain;
    if (!plain) fail(MEMORY);
    for (const char *p = text, *end = text + size; p < end; p++) {
        if (*p == '/' && p + 1 < end && p[1] == '*') {
            for (p += 2; p + 1 < end && !(*p == '*' && p[1] == '/'); p++) {}
            p++;
        } else *q++ = *p;
    }
    for (const char *p = plain; p < q;) {
        if (is_space(*p) || *p == '}') {
            p++;
            continue;
        }
        if (*p == '@') {
            p = after_braces(p, q);
            continue;
        }
        const char *open = memchr(p, '{', (size_t)(q - p)), *close = open ? memchr(open, '}', (size_t)(q - open)) : NULL;
        if (!open) break;
        if (!close) close = q;
        Style style = NOT_SET;
        declare_all(&style, open + 1, close);
        for (const char *from = p; from < open;) {
            const char *to = from;
            while (to < open && *to != ',') to++;
            const char *next = to + 1;
            while (from < to && is_space(*from)) from++;
            while (to > from && is_space(to[-1])) to--;
            // Only names and classes: a rule for something inside of something else must not change every paragraph
            int is_simple = to > from && to - from < 200, dots = 0;
            for (const char *c = from; c < to && is_simple; c++) {
                dots += *c == '.';
                is_simple = (*c | 32) >= 'a' ? (*c | 32) <= 'z' || (uint8_t)*c >= 0x80 : (*c >= '0' && *c <= '9') || *c == '-' || *c == '.';
            }
            for (const char *c = from; c < to && !is_simple; c++)
                if (*c == '_') is_simple = -1;
            if (is_simple < 0) {
                is_simple = 1;
                for (const char *c = from; c < to; c++) is_simple &= !strchr(" >+~:#[]()*\"'=\t\n\r", *c);
            }
            if (is_simple && dots <= 1) {
                char name[201];
                memcpy(name, from, (size_t)(to - from));
                name[to - from] = 0;
                for (char *c = name; *c && *c != '.'; c++)
                    if (*c >= 'A' && *c <= 'Z') *c += 32;
                int64_t at = names_get(&sheet->names, name);
                if (at < 0) {
                    sheet->styles = grown(sheet->styles, sheet->count, &sheet->room, sizeof *sheet->styles);
                    if (!sheet->styles) fail(MEMORY);
                    at = (int64_t)sheet->count;
                    names_set(&sheet->names, name, at);
                    sheet->styles[sheet->count++] = NOT_SET;
                }
                cover_style(&sheet->styles[at], &style);
            }
            from = next;
        }
        p = close + 1;
    }
    free(plain);
}

// ── What the words of HTML mean ──

enum { INLINE, BLOCK_OF_TEXT, LIST, LIST_ITEM, TABLE, ROW, TABLE_CELL, SKIPPED, RAW };

static const struct Meaning {
    char name[12];
    uint8_t is, kind, level, style;
} MEANINGS[] = {
    {"address", BLOCK_OF_TEXT, 0, 0, ITALIC}, {"article", BLOCK_OF_TEXT, 0, 0, 0}, {"aside", BLOCK_OF_TEXT, 0, 0, 0}, {"audio", SKIPPED, 0, 0, 0}, {"b", INLINE, 0, 0, BOLD},
    {"blockquote", BLOCK_OF_TEXT, QUOTE, 0, 0}, {"body", BLOCK_OF_TEXT, 0, 0, 0}, {"caption", BLOCK_OF_TEXT, CAPTION, 0, 0}, {"center", BLOCK_OF_TEXT, 0, 0, 0}, {"cite", INLINE, 0, 0, ITALIC},
    {"code", INLINE, 0, 0, TYPED}, {"dd", BLOCK_OF_TEXT, ITEM, 1, 0}, {"del", INLINE, 0, 0, STRUCK}, {"dfn", INLINE, 0, 0, ITALIC}, {"div", BLOCK_OF_TEXT, 0, 0, 0},
    {"dl", BLOCK_OF_TEXT, 0, 0, 0}, {"dt", BLOCK_OF_TEXT, 0, 0, BOLD}, {"em", INLINE, 0, 0, ITALIC}, {"figcaption", BLOCK_OF_TEXT, CAPTION, 0, 0}, {"figure", BLOCK_OF_TEXT, 0, 0, 0},
    {"footer", BLOCK_OF_TEXT, 0, 0, 0}, {"form", BLOCK_OF_TEXT, 0, 0, 0}, {"h1", BLOCK_OF_TEXT, HEADING, 1, 0}, {"h2", BLOCK_OF_TEXT, HEADING, 2, 0}, {"h3", BLOCK_OF_TEXT, HEADING, 3, 0},
    {"h4", BLOCK_OF_TEXT, HEADING, 4, 0}, {"h5", BLOCK_OF_TEXT, HEADING, 5, 0}, {"h6", BLOCK_OF_TEXT, HEADING, 6, 0}, {"head", INLINE, 0, 0, 0}, {"header", BLOCK_OF_TEXT, 0, 0, 0},
    {"i", INLINE, 0, 0, ITALIC}, {"iframe", SKIPPED, 0, 0, 0}, {"ins", INLINE, 0, 0, UNDERLINED}, {"kbd", INLINE, 0, 0, TYPED}, {"li", LIST_ITEM, ITEM, 0, 0}, {"main", BLOCK_OF_TEXT, 0, 0, 0},
    {"nav", BLOCK_OF_TEXT, 0, 0, 0}, {"ol", LIST, 0, 0, 0}, {"p", BLOCK_OF_TEXT, 0, 0, 0}, {"pre", BLOCK_OF_TEXT, CODE, 0, 0}, {"rp", SKIPPED, 0, 0, 0}, {"rt", SKIPPED, 0, 0, 0},
    {"s", INLINE, 0, 0, STRUCK}, {"samp", INLINE, 0, 0, TYPED}, {"script", RAW, 0, 0, 0}, {"section", BLOCK_OF_TEXT, 0, 0, 0}, {"strike", INLINE, 0, 0, STRUCK}, {"strong", INLINE, 0, 0, BOLD},
    {"style", RAW, 0, 0, 0}, {"sub", INLINE, 0, 0, LOWERED}, {"sup", INLINE, 0, 0, RAISED}, {"table", TABLE, 0, 0, 0}, {"td", TABLE_CELL, CELL, 0, 0}, {"template", SKIPPED, 0, 0, 0},
    {"th", TABLE_CELL, CELL, 0, BOLD}, {"title", SKIPPED, 0, 0, 0}, {"tr", ROW, 0, 0, 0}, {"tt", INLINE, 0, 0, TYPED}, {"u", INLINE, 0, 0, UNDERLINED}, {"ul", LIST, 0, 0, 0},
    {"var", INLINE, 0, 0, ITALIC}, {"video", SKIPPED, 0, 0, 0}};

static int order(const void *name, const void *row) { return strcmp(name, ((const struct Meaning *)row)->name); }

// ── The page ──

typedef struct {
    char name[24];
    Style style;        // with all that it has from those around it
    const char *class;  // and the address of a link: what is open inside of it
    uint32_t link;      // number + 1
    uint32_t next;      // LIST: of the next item; 0 in <ul>
    uint8_t is, kind, level, depth, is_flat;
} Element;

struct Pages {
    const Shelf *shelf;
    Reader reader;
    uint32_t count;
    Names places, known_links, known_sheets;
    Sheet **all_sheets;
    size_t sheet_count, sheet_room;
    Link *links;
    size_t link_count, link_room;

    // Only for the page that is read
    const char *file;
    Sheet *sheets[32];
    size_t sheets_here;
    Element stack[MOST_DEPTH];
    size_t depth, lost;
    int is_over;

    // The block that grows
    Text runs;
    size_t run_at;  // where the head of the last run stands
    int has_run, has_text, has_space, is_open;
    uint8_t kind, level, align;
    uint32_t value, sign;
    uint32_t space_link;  // of the space that waits for the next word, and its look
    uint8_t space_style;
    uint8_t flags, cell_flags;  // for the next one
    int16_t least_size;
};

static Element *top(Pages *p) { return &p->stack[p->depth - 1]; }

static uint8_t style_bits(const Style *s) {
    return (uint8_t)((s->bold > 0 ? BOLD : 0) | (s->italic > 0 ? ITALIC : 0) | (s->underlined > 0 ? UNDERLINED : 0) | (s->struck > 0 ? STRUCK : 0) | (s->raised == 1 ? RAISED : s->raised == 2 ? LOWERED : 0) |
                     (s->typed > 0 ? TYPED : 0));
}

static void send(Pages *p, uint8_t kind, uint8_t level, uint32_t value, uint8_t *runs, size_t size) {
    if (p->is_over) return;
    Block b = {size ? runs : (uint8_t *)"", size, p->count, value, kind, level, p->align, p->flags};
    p->flags = 0;
    if (!p->reader.give(&b) || ++p->count == MOST_BLOCKS) p->is_over = 1;
}

// Without the empty lines at its end
static void trim(Pages *p) {
    uint8_t *last = (uint8_t *)p->runs.bytes + p->run_at;
    uint32_t size = le32(last + 5);
    if (*last & IMAGE) return;
    while (size > 1 && (uint8_t)p->runs.bytes[p->runs.size - 1] <= ' ') size--, p->runs.size--;
    put32(last + 5, size);
}

static void end_block(Pages *p) {
    if (!p->is_open) return;
    Text *t = &p->runs;
    if (p->has_run) trim(p);
    if (p->has_text || p->kind == CELL) {
        uint8_t kind = p->kind, level = p->level;
        // Many books have titles that are only larger letters
        if (kind == PARAGRAPH && p->has_text && t->size < LARGEST_TITLE && p->least_size >= 135) kind = HEADING, level = p->least_size >= 180 ? 1 : p->least_size >= 150 ? 2 : 3;
        send(p, kind, level, p->value, (uint8_t *)t->bytes, t->size);
    } else if (p->has_run) {
        // Nothing but pictures
        for (size_t at = 0; at < t->size;) {
            uint32_t size = le32((uint8_t *)t->bytes + at + 5);
            if (t->bytes[at] & (char)IMAGE && (p->count || le32((uint8_t *)t->bytes + at + RUN_HEAD) != p->reader.cover)) send(p, PICTURE, 0, 0, (uint8_t *)t->bytes + at, RUN_HEAD + size);
            at += RUN_HEAD + size;
        }
    } else {
        p->flags |= SPACE_BEFORE;  // an empty paragraph is a pause
    }
    t->size = 0;
    p->has_run = p->has_text = p->has_space = p->is_open = 0;
}

static void begin_block(Pages *p) {
    const Element *e = top(p);
    p->kind = e->kind;
    p->level = e->level;
    p->align = (uint8_t)(e->style.align > 0 ? e->style.align : 0);
    p->value = e->kind == ITEM ? p->sign : 0;
    if (e->kind == ITEM) p->sign = NO_SIGN;
    p->least_size = 1000;
    p->is_open = 1;
}

static void run(Pages *p, uint8_t style, uint32_t link, const char *bytes, size_t size) {
    Text *t = &p->runs;
    uint8_t *last = p->has_run ? (uint8_t *)t->bytes + p->run_at : NULL;
    if (!last || last[0] != style || le32(last + 1) != link || style & IMAGE) {
        uint8_t head[RUN_HEAD] = {style};
        put32(head + 1, link);
        p->run_at = t->size;
        p->has_run = 1;
        text_add(t, (char *)head, sizeof head);
    }
    text_add(t, bytes, size);
    last = (uint8_t *)t->bytes + p->run_at;
    put32(last + 5, le32(last + 5) + (uint32_t)size);
}

static void add_words(Pages *p, const char *at, const char *end, int is_plain) {
    const Element *e = top(p);
    int is_pre = e->style.pre > 0;
    uint8_t style = style_bits(&e->style);
    while (at < end) {
        const char *start = at;
        while (at < end && (uint8_t)*at > ' ' && (*at != '&' || is_plain)) at++;
        Text letter = {0};
        const char *bytes = start;
        size_t size = (size_t)(at - start);
        if (!size) {
            uint32_t c = next_letter(&at, end, is_plain);
            if (c <= ' ' && !(is_pre && (c == '\n' || c == ' ' || c == '\t'))) {
                // One space between words, none at the ends of a block
                if (p->has_run && p->runs.bytes[p->runs.size - 1] != '\n' && !p->has_space) {
                    p->has_space = 1;
                    p->space_style = style;
                    p->space_link = e->link;
                }
                continue;
            }
            if (c == '\n' && !p->has_run) continue;  // the line after <pre>
            text_letter(&letter, c);
            bytes = letter.bytes;
            size = letter.size;
            if (!p->is_open && c == 0xa0 && at >= end) {
                // <p>&nbsp;</p>
                begin_block(p);
                free(letter.bytes);
                continue;
            }
        }
        if (!p->is_open) begin_block(p);
        if (p->has_space) {
            // It looks as where it stands, so that a line under a link ends with the link
            run(p, p->space_style, p->space_link, " ", 1);
            p->has_space = 0;
        }
        run(p, style, e->link, bytes, size);
        if (!letter.bytes || *(uint8_t *)bytes > ' ') {
            p->has_text = 1;
            if (e->style.size < p->least_size) p->least_size = e->style.size;
        }
        free(letter.bytes);
        if (p->runs.size > MOST_TEXT) {
            uint8_t kind = p->kind, level = p->level;
            end_block(p);
            begin_block(p);
            p->kind = kind, p->level = level, p->value = NO_SIGN;
        }
    }
}

static void add_picture(Pages *p, const char *to, const char *words) {
    const Element *e = top(p);
    char *path = to ? address(p->file, to, NULL) : NULL;
    Inner *file = path ? shelf_find(p->shelf, path) : NULL;
    Picture is;
    if (!words) words = "";
    if (!file || !p->reader.picture(file, &is)) {
        add_words(p, words, words + strlen(words), 1);
        return;
    }
    int is_apart = (is.width > LARGE_PICTURE || is.height > LARGE_PICTURE) && e->kind != CELL;
    if (is_apart && p->has_text) end_block(p);
    if (!p->is_open) begin_block(p);
    if (p->has_space && p->has_text) run(p, style_bits(&e->style), e->link, " ", 1);
    p->has_space = 0;
    Text body = {0};
    uint8_t number[4];
    put32(number, is.number);
    text_add(&body, (char *)number, 4);
    text_add(&body, words, strlen(words));
    run(p, (uint8_t)(style_bits(&e->style) | IMAGE), e->link, body.bytes, body.size);
    free(body.bytes);
    if (is_apart) end_block(p);
}

static uint32_t add_link(Pages *p, const Token *t) {
    char *to = attribute(t, "href"), *place = NULL;
    if (!to || !*to) return 0;
    Link link = {.is_outside = (uint8_t)is_outside(to)};
    if (link.is_outside) {
        link.to = to;
    } else {
        char *path = address(p->file, to, &place);
        if (!path) return 0;
        Text whole = {0};
        text_add(&whole, path, strlen(path));
        if (place && *place) text_add(&whole, "#", 1), text_add(&whole, place, strlen(place));
        link.to = keep_text(whole.bytes, whole.size);
        free(whole.bytes);
    }
    char *type = attribute(t, "epub:type"), *role = attribute(t, "role");
    link.is_note = (type && has_word(type, "noteref")) || (role && has_word(role, "doc-noteref"));
    int64_t known = names_get(&p->known_links, link.to);
    if (known >= 0) return (uint32_t)known + 1;
    p->links = grown(p->links, p->link_count, &p->link_room, sizeof *p->links);
    if (!p->links) fail(MEMORY);
    names_set(&p->known_links, link.to, (int64_t)p->link_count);
    p->links[p->link_count++] = link;
    return (uint32_t)p->link_count;
}

static void mark(Pages *p, const char *place) {
    Text whole = {0};
    if (!place || !*place) return;
    text_add(&whole, p->file, strlen(p->file));
    text_add(&whole, "#", 1);
    text_add(&whole, place, strlen(place));
    names_set(&p->places, whole.bytes, p->count);
    free(whole.bytes);
}

// ── Elements ──

static void leave(Pages *p) {
    Element e = *top(p);
    if (e.is == TABLE_CELL || (e.is != INLINE && e.kind != CELL)) end_block(p);
    if (e.style.page_ends > 0 && e.is != INLINE) p->flags |= NEW_PAGE;
    p->depth--;
}

// Ends the innermost element with this name, unless one of `most` is nearer
static void leave_to(Pages *p, const char *name, int most) {
    for (size_t i = p->depth; i-- > 1;) {
        if (!strcmp(p->stack[i].name, name)) {
            while (p->depth > i) leave(p);
            return;
        }
        if (most && p->stack[i].is == most) return;
    }
}

// Whether a table only puts things in their places on the page. Looks no further than the next table.
static int is_layout(Scan s) {
    Token t;
    int cells = 0, most = 0;
    size_t size = 0;
    while (next_token(&s, &t)) {
        if (!strcmp(t.name, "table") && t.kind != WORDS) return t.kind == OPEN || most < 2;
        if (t.kind == OPEN && !strcmp(t.name, "tr")) cells = 0;
        if (t.kind == OPEN && (!strcmp(t.name, "td") || !strcmp(t.name, "th"))) {
            size = 0;
            if (++cells > most) most = cells;
            if (cells > MOST_COLUMNS) return 1;
        }
        if (t.kind == WORDS && (size += (size_t)(t.end - t.start)) > MOST_CELL) return 1;
    }
    return 1;
}

static void use_sheet(Pages *p, Sheet *sheet) {
    if (p->sheets_here < sizeof p->sheets / sizeof *p->sheets) p->sheets[p->sheets_here++] = sheet;
}

static void link_sheet(Pages *p, const Token *t) {
    char *rel = attribute(t, "rel"), *to = attribute(t, "href"), *path = to ? address(p->file, to, NULL) : NULL;
    if (!rel || !path || !has_word(rel, "stylesheet") || has_word(rel, "alternate")) return;
    int64_t known = names_get(&p->known_sheets, path);
    if (known < 0) {
        const Inner *file = shelf_find(p->shelf, path);
        size_t size;
        const char *text = file ? shelf_page(p->shelf, file, &size) : NULL;
        if (!text) return;
        p->all_sheets = grown(p->all_sheets, p->sheet_count, &p->sheet_room, sizeof *p->all_sheets);
        if (!p->all_sheets) fail(MEMORY);
        Sheet *sheet = keep(sizeof *sheet);
        sheet_read(sheet, text, size);
        names_set(&p->known_sheets, path, known = (int64_t)p->sheet_count);
        p->all_sheets[p->sheet_count++] = sheet;
    }
    use_sheet(p, p->all_sheets[known]);
}

static void style_by(Style *s, const Sheet *sheet, const char *name) {
    int64_t at = names_get(&sheet->names, name);
    if (at >= 0) cover_style(s, &sheet->styles[at]);
}

static Style style_of(Pages *p, const Token *t) {
    Style s = NOT_SET;
    if (p->sheets_here) {
        char name[256], *class = attribute(t, "class");
        size_t size = strlen(t->name);
        for (size_t i = 0; i < p->sheets_here; i++) style_by(&s, p->sheets[i], t->name);
        memcpy(name, t->name, size);
        name[size] = '.';
        for (int with_tag = 0; class && with_tag < 2; with_tag++)
            for (const char *c = class; *c;) {
                size_t n = strcspn(c, " \t\r\n\f");
                if (n && n < sizeof name - size - 2) {
                    memcpy(name + size + 1, c, n);
                    name[size + 1 + n] = 0;
                    for (size_t i = 0; i < p->sheets_here; i++) style_by(&s, p->sheets[i], with_tag ? name : name + size);
                }
                c += n;
                c += *c != 0;
            }
    }
    char *own = attribute(t, "style");
    if (own) declare_all(&s, own, own + strlen(own));
    return s;
}

// Everything up to the end of this element means nothing here
static void skip(Scan *s, const char *name) {
    Token t;
    for (int depth = 1; depth && next_token(s, &t);)
        if (t.kind != WORDS && !t.is_empty && !strcmp(t.name, name)) depth += t.kind == OPEN ? 1 : -1;
}

static int is_empty_word(const char *name) {
    static const char *const EMPTY[] = {"area", "base", "col", "embed", "input", "param", "source", "track", "wbr", "basefont", "meta"};
    for (size_t i = 0; i < sizeof EMPTY / sizeof *EMPTY; i++)
        if (!strcmp(name, EMPTY[i])) return 1;
    return 0;
}

static uint32_t number_of(const Token *t, const char *name, uint32_t most) {
    char *text = attribute(t, name);
    long n = text ? strtol(text, NULL, 10) : 0;
    return n < 1 ? 1 : n > (long)most ? most : (uint32_t)n;
}

static void open_element(Pages *p, Scan *s, const Token *t) {
    const char *name = t->name;
    const struct Meaning *m = bsearch(name, MEANINGS, sizeof MEANINGS / sizeof *MEANINGS, sizeof *MEANINGS, order);
    uint8_t is = m ? m->is : INLINE;

    if (is == RAW) {
        const char *start = s->at, *at = start;
        size_t size = strlen(name);
        if (t->is_empty) return;
        // In HTML nothing but its own end has a meaning
        while (at && at < s->end && !(s->end - at > (ptrdiff_t)size + 2 && at[1] == '/' && !strncmp(at + 2, name, size))) at = memchr(at + 1, '<', (size_t)(s->end - at - 1));
        s->at = at ? at : s->end;
        if (*name == 's' && name[1] == 't') {
            Sheet *sheet = keep(sizeof *sheet);
            sheet_read(sheet, start, (size_t)(s->at - start));
            use_sheet(p, sheet);
        }
        return;
    }
    if (is == SKIPPED) {
        if (!t->is_empty) skip(s, name);
        return;
    }
    if (!strcmp(name, "link")) return link_sheet(p, t);
    if (!strcmp(name, "br")) {
        if (p->is_open && p->has_run) {
            p->has_space = 0;
            run(p, style_bits(&top(p)->style), top(p)->link, "\n", 1);
        }
        return;
    }
    // A table, a row and a cell end the same that stand before them, also where the page does not say so
    if (is != INLINE) {
        for (size_t i = p->depth; i-- > 1 && p->stack[i].is != TABLE && p->stack[i].is != TABLE_CELL;)
            if (!strcmp(p->stack[i].name, "p")) {
                while (p->depth > i) leave(p);
                break;
            }
        if (is == LIST_ITEM) leave_to(p, "li", LIST);
        if (is == TABLE_CELL) leave_to(p, "td", TABLE), leave_to(p, "th", TABLE);
        if (is == ROW) leave_to(p, "tr", TABLE);
        if (!strcmp(name, "dt") || !strcmp(name, "dd")) leave_to(p, "dt", LIST), leave_to(p, "dd", LIST);
        if (top(p)->kind != CELL || is == TABLE) end_block(p);
        else if (p->has_text) p->has_space = 0, run(p, 0, 0, "\n", 1);
    }
    mark(p, attribute(t, "id"));
    if (!strcmp(name, "a")) mark(p, attribute(t, "name"));

    if (!strcmp(name, "hr")) {
        if (top(p)->kind != CELL) end_block(p), p->align = 0, send(p, RULE, 0, 0, NULL, 0);
        return;
    }
    if (!strcmp(name, "pagebreak")) {  // <mbp:pagebreak/>
        end_block(p);
        p->flags |= NEW_PAGE;
        return;
    }
    if (!strcmp(name, "img") || !strcmp(name, "image")) {
        char *to = attribute(t, *name == 'i' && name[2] == 'g' ? "src" : "href");
        if (style_of(p, t).is_hidden <= 0) add_picture(p, to, attribute(t, "alt"));
        return;
    }
    if (is_empty_word(name)) return;
    if (!strcmp(name, "math")) {
        char *words = attribute(t, "alttext");
        if (!words) words = t->is_empty ? "" : words_inside(s, name);
        else if (!t->is_empty) skip(s, name);
        return add_words(p, words, words + strlen(words), 1);
    }

    Style own = style_of(p, t);
    char *type = attribute(t, "epub:type");
    if (own.is_hidden > 0 || attribute(t, "hidden") || (type && has_word(type, "pagebreak"))) {
        if (!t->is_empty) skip(s, name);
        return;
    }
    const Element *around = top(p);
    Element e = *around;
    e.is = is;
    strcpy(e.name, name);
    e.style.is_new_page = e.style.page_ends = e.style.has_space = UNSET;
    if (m) {
        uint8_t with = m->style;
        if (with & BOLD) e.style.bold = 1;
        if (with & ITALIC) e.style.italic = 1;
        if (with & UNDERLINED) e.style.underlined = 1;
        if (with & STRUCK) e.style.struck = 1;
        if (with & RAISED) e.style.raised = 1;
        if (with & LOWERED) e.style.raised = 2;
        if (with & TYPED && e.kind != CODE) e.style.typed = 1;
    }
    int16_t size = own.size;
    own.size = 0;
    cover_style(&e.style, &own);
    // Headings have their own size
    if (size && !(m && m->kind == HEADING)) e.style.size = size > 0 ? size : (int16_t)(-size * around->style.size / 100 > 1000 ? 1000 : -size * around->style.size / 100);
    if (!strcmp(name, "body") || !strcmp(name, "html")) e.style.size = 100;
    if (!strcmp(name, "font")) {
        char *is_size = attribute(t, "size");
        static const int16_t SIZES[] = {70, 85, 100, 120, 150, 200, 300};
        int n = is_size ? atoi(is_size) + (*is_size == '+' || *is_size == '-' ? 3 : 0) : 0;
        if (n > 0) e.style.size = SIZES[(n > 7 ? 7 : n) - 1];
    }
    if (is != INLINE) {
        char *align = attribute(t, "align");
        if (align) declare(&e.style, "text-align", align);
        if (!strcmp(name, "center")) e.style.align = 2;
        if (e.style.is_new_page > 0) p->flags |= NEW_PAGE;
        if (e.style.has_space > 0) p->flags |= SPACE_BEFORE;
        if (m->kind && around->kind != CELL) {
            // Paragraphs and quotes inside of an item stay in it
            if (!(around->kind == ITEM && m->kind == QUOTE)) e.kind = m->kind, e.level = m->level;
        }
        if (e.kind == CODE && around->kind != CODE) e.style.pre = 1;
        if (!strcmp(name, "dd")) p->sign = NO_SIGN;
    }
    if (is == LIST) {
        if (e.depth < 200) e.depth++;
        e.next = *name == 'o' ? number_of(t, "start", 1000000) : 0;
    }
    if (is == LIST_ITEM) {
        Element *list = top(p);
        while (list > p->stack && list->is != LIST) list--;
        if (e.kind == ITEM) e.level = e.depth ? e.depth : 1;
        if (list->is == LIST && list->next && attribute(t, "value")) list->next = number_of(t, "value", 1000000);
        p->sign = e.style.has_no_sign > 0 ? NO_SIGN : list->is == LIST && list->next ? list->next++ : 0;
    }
    if (is == TABLE) {
        p->cell_flags = TABLE_START | ROW_START;
        e.is_flat = around->kind == CELL || around->kind == ITEM || is_layout(*s);
    }
    if (is == ROW) p->cell_flags |= ROW_START;
    if (is == TABLE_CELL && e.is_flat) e.kind = around->kind, e.level = around->level, e.is = BLOCK_OF_TEXT;
    if (!strcmp(name, "a")) {
        uint32_t link = add_link(p, t);
        if (link) e.link = link;
    }
    if (t->is_empty) {  // <p/>, <a id="..."/>
        if (is == BLOCK_OF_TEXT) p->flags |= SPACE_BEFORE;
        return;
    }
    if (p->depth == MOST_DEPTH) {
        p->lost++;
        return;
    }
    p->stack[p->depth++] = e;
    if (e.is == TABLE_CELL) {
        begin_block(p);
        p->value = number_of(t, "colspan", MOST_COLUMNS) | number_of(t, "rowspan", 1000) << 16;
        p->flags |= (uint8_t)(p->cell_flags | (name[1] == 'h' ? HEAD_CELL : 0));
        p->cell_flags = 0;
    }
}

int pages_read(Pages *p, const Inner *file) {
    size_t size;
    const char *text = shelf_page(p->shelf, file, &size);
    if (!text) return !p->is_over;
    Scan s = {text, text + size};
    Token t;
    p->file = file->name;
    p->sheets_here = p->lost = 0;
    p->depth = 1;
    p->sign = NO_SIGN;
    p->stack[0] = (Element){.style = NOT_SET};
    p->stack[0].style.size = 100;
    p->flags = p->count ? NEW_PAGE : 0;
    names_set(&p->places, p->file, p->count);
    while (!p->is_over && next_token(&s, &t)) {
        if (t.kind == WORDS) add_words(p, t.start, t.end, t.is_plain);
        else if (t.kind == OPEN) open_element(p, &s, &t);
        else if (p->lost) p->lost--;
        else leave_to(p, t.name, 0);
    }
    while (p->depth > 1) leave(p);
    end_block(p);
    if (!file->bytes) free((char *)text);
    return !p->is_over;
}

int pages_picture(Pages *p, const Inner *file) {
    Picture is;
    uint8_t run[RUN_HEAD + 4] = {IMAGE};
    if (!p->reader.picture(file, &is)) return !p->is_over;
    names_set(&p->places, file->name, p->count);
    p->flags = p->count ? NEW_PAGE : 0;
    p->align = 2;
    put32(run + 5, 4);
    put32(run + RUN_HEAD, is.number);
    if (p->count || is.number != p->reader.cover) send(p, PICTURE, 0, 0, run, sizeof run);
    return !p->is_over;
}

Pages *pages_start(const Shelf *shelf, const Reader *reader) {
    Pages *p = keep(sizeof *p);
    p->shelf = shelf;
    p->reader = *reader;
    return p;
}

uint32_t pages_count(const Pages *p) { return p->count; }

const Link *pages_links(const Pages *p, size_t *count) {
    *count = p->link_count;
    return p->links;
}

int64_t pages_place(const Pages *p, const char *file, const char *place) {
    int64_t at = -1;
    if (place && *place) {
        Text whole = {0};
        text_add(&whole, file, strlen(file));
        text_add(&whole, "#", 1);
        text_add(&whole, place, strlen(place));
        at = names_get(&p->places, whole.bytes);
        free(whole.bytes);
    }
    if (at < 0) at = names_get(&p->places, file);
    return at >= (int64_t)p->count ? (int64_t)p->count - 1 : at;
}
