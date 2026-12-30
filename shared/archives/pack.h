// Making archives. The frames that come in are described in README.md, the archive goes to the standard output.
#ifndef PACK_H
#define PACK_H
#include <stddef.h>
#include <stdint.h>

enum { FAST, NORMAL, STRONG };
enum { IS_FILE, IS_FOLDER, IS_LINK };

typedef struct {
    const char *name;    // UTF-8
    const char *target;  // of a link
    int64_t size, time;  // seconds since 1970
    uint32_t nanoseconds;
    uint16_t mode;   // permissions
    uint8_t kind;
    uint8_t is_packed;  // compressed already, so it is only stored
} Item;

int pack(void);

// In helper.c
void die(void);
uint8_t *read_frame(char *type, size_t *size);

// To the standard output; 0 when the disk refuses
int put_out(const void *bytes, size_t size);
// How strongly LZMA may work, and in how many threads, without taking more than a quarter of the memory
uint32_t lzma_strength(int strength, uint32_t *threads);

// A part of what is compressed, given on in order
typedef struct {
    void *owner;           // of the stream that it belongs to
    const uint8_t *bytes;  // compressed
    size_t size;
    uint64_t raw;  // bytes of the stream so far, and their sum
    uint32_t crc;
    int is_first, is_last, is_stored;
} Squeezed;

// Many streams of Deflate, one after another: begin, data, end for each. `sink` and all of these give 0 when the disk refuses.
void deflate_start(int level, uint32_t threads, int (*sink)(const Squeezed *));
void deflate_begin(void *owner, int is_stored);
int deflate_data(const void *bytes, size_t size);
int deflate_end(void);
int deflate_finish(void);  // waits for all of them

// The writer of 7z. With a password the names are encrypted as well. Each gives 0 or an error code.
int seven_start(int strength, const char *password);
int seven_item(const Item *item);
int seven_data(const void *bytes, size_t size);
int seven_end(void);
#endif
