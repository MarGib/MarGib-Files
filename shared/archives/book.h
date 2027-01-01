// Reading e-books: what is inside of a book, whatever its format, and the blocks that are made of its pages.
#ifndef BOOK_H
#define BOOK_H
#include "source.h"

enum { MOST_DEPTH = 256, MOST_PAGE = 16 << 20, MOST_PICTURE = 64 << 20, MOST_TEXT = 1 << 20, MOST_BLOCKS = 4000000 };

// ── Memory: nothing is given back, because the process ends with the book ──

void *keep(size_t size);  // zeros
char *keep_text(const char *text, size_t size);

typedef struct {
    char *bytes;
    size_t size, room;
} Text;

void text_add(Text *t, const char *bytes, size_t size);
void text_letter(Text *t, uint32_t letter);  // as UTF-8

typedef struct {
    struct Name { const char *name; int64_t value; struct Name *next; } **rows;
    size_t count, room;
} Names;

void names_set(Names *n, const char *name, int64_t value);  // the first one stays
int64_t names_get(const Names *n, const char *name);        // -1 when there is none

// ── The files inside of a book ──

typedef struct {
    const char *name;  // the full path inside of the book
    int64_t at;        // in the file, for EPUB
    uint32_t packed, size;
    uint16_t method;
    uint8_t is_locked;
    const uint8_t *bytes;  // when they are in memory
} Inner;

typedef struct {
    const Source *source;
    Inner *files;
    size_t count, room;
    Names names;
} Shelf;

int shelf_zip(Shelf *shelf, const Source *source);  // gives an error code
Inner *shelf_add(Shelf *shelf, const char *name);
Inner *shelf_find(const Shelf *shelf, const char *name);
// Its content with a zero behind it; NULL when it is damaged or larger than `most`. With `is_start` as much as fits.
const uint8_t *shelf_read(const Shelf *shelf, const Inner *file, size_t most, int is_start, size_t *size);
// A page as UTF-8, whatever it was written in
const char *shelf_page(const Shelf *shelf, const Inner *file, size_t *size);

// ── Words of HTML and XML ──

typedef struct {
    enum { END, WORDS, OPEN, CLOSE } kind;
    const char *start, *end;  // WORDS: the text. OPEN: the attributes
    char name[24];            // lower case, without the prefix
    int is_empty;             // <br/>
    int is_plain;             // CDATA: nothing in it has a meaning
} Token;

typedef struct {
    const char *at, *end;
} Scan;

int next_token(Scan *s, Token *t);
// The value, or NULL. The name with its prefix, such as "epub:type", finds only that one; without it, any.
char *attribute(const Token *t, const char *name);
// One letter of a text, with &amp; and the like
uint32_t next_letter(const char **p, const char *end, int is_plain);
// The text up to the end of this element, with single spaces
char *words_inside(Scan *s, const char *name);
int has_word(const char *list, const char *word);  // "toc" in "toc list"

// ── Addresses in a book ──

// The full path of what a page points to; `place` gets what follows #, or NULL. NULL when it leads out of the book.
char *address(const char *from, const char *to, char **place);
int is_outside(const char *to);  // https:, mailto: and the like

// ── What leaves the program ──

enum { PARAGRAPH, HEADING, ITEM, QUOTE, CODE, CELL, CAPTION, PICTURE, RULE };
enum { NEW_PAGE = 1, SPACE_BEFORE = 2, ROW_START = 4, HEAD_CELL = 8, TABLE_START = 16 };
enum { BOLD = 1, ITALIC = 2, UNDERLINED = 4, STRUCK = 8, RAISED = 16, LOWERED = 32, TYPED = 64, IMAGE = 128 };
enum { RUN_HEAD = 9 };  // style (1), link (4), size (4)
static const uint32_t NO_SIGN = UINT32_MAX, NONE = UINT32_MAX;

typedef struct {
    uint8_t *runs;  // as they leave the program
    size_t size;
    uint32_t number;
    uint32_t value;  // ITEM: its number, 0 for a bullet, NO_SIGN. CELL: columns it takes, and rows << 16
    uint8_t kind, level, align, flags;
} Block;

typedef struct Pages Pages;

typedef struct {
    uint32_t number, width, height;
} Picture;

typedef struct {
    int (*give)(const Block *block);                 // 0: no more is wanted
    int (*picture)(const Inner *file, Picture *is);  // 0: it cannot be shown
    uint32_t cover;                                  // the reader shows it already, so the book does not begin with it again
} Reader;

Pages *pages_start(const Shelf *shelf, const Reader *reader);
// Gives the blocks of one page. 0 when no more is wanted.
int pages_read(Pages *p, const Inner *file);
int pages_picture(Pages *p, const Inner *file);  // one that is a page by itself
uint32_t pages_count(const Pages *p);  // blocks so far

typedef struct {
    const char *to;  // a full path with # and a place, or an address outside
    uint8_t is_outside, is_note;
} Link;
const Link *pages_links(const Pages *p, size_t *count);
// The block at an address inside of the book, or -1
int64_t pages_place(const Pages *p, const char *file, const char *place);

// `is_short`: only what the book is called and its cover. `wanted`: only these pictures.
int book(const Source *source, int is_short, const uint32_t *wanted, size_t wanted_count);

// In helper.c
void frame(char type, const void *head, size_t head_size, const void *body, size_t body_size);
void fail(int code);  // tells it and ends
#endif
