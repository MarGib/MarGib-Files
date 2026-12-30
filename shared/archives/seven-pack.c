// Writes 7z in one go, with LZMA2 on all processors. liblzma does that only for .xz, so its blocks are taken out of that
// wrapping on the way: the data inside are the same.
#include "crypto.h"
#include "pack.h"
#include "source.h"
#include <errno.h>
#include <lzma.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>
#ifdef _WIN32
#include <io.h>
#define lseek _lseeki64
#else
#include <unistd.h>
#endif

// Files are compressed together up to this size. More would hardly make them smaller, and one file has to be unpacked
// with all that come before it.
enum { TOGETHER = 64 << 20, SIGNATURE = 32, ROUNDS = 19 };

typedef struct {
    uint64_t unpacked, packed, files;  // `packed` without what fills the last block of a cipher
    int is_stored, is_closed;
    uint8_t iv[16];
} Folder;

typedef struct {
    int64_t size, time;
    uint32_t attributes, crc;
    int is_folder;
} File;

typedef struct {
    uint8_t *bytes;
    size_t size, room;
} Buffer;

static struct {
    lzma_stream lzma;
    int runs;
    uint32_t level, threads;
    uint8_t dictionary;  // the property of LZMA2
    Folder *folders;
    size_t folder_count, folder_room, now;  // `now` is the one whose blocks come out
    File *files;
    size_t file_count, file_room;
    Buffer names;
    uint64_t written, unpacked;  // of the archive, and of the folder that comes out
    // The password
    int is_secret;
    uint8_t salt[16], key[32], chain[16];
    uint8_t open[1 << 16];  // not encrypted yet
    size_t open_size;
} seven;

// ── What liblzma gives, without .xz around it ──

static struct {
    enum { START, BLOCK, HEADER, CONTROL, SIZES, DATA, PADDING, INDEX } state;
    uint32_t left;  // bytes of this part
    uint64_t size;  // of the data of this block
    uint8_t head[6];
    int head_size, head_length;
} strip;

static int put(const void *bytes, size_t size) {
    seven.written += size;
    return put_out(bytes, size);
}

// ── The password ──

static uint64_t filled(uint64_t size) { return seven.is_secret ? (size + 15) & ~(uint64_t)15 : size; }

static int new_chain(uint8_t iv[16]) {
    if (!seven.is_secret) return 1;
    if (!random_bytes(iv, 16)) return errno = EIO, 0;
    return 1;
}

// Encrypts what is there. The last block is filled up with zeros.
static int put_open(void) {
    size_t size = (size_t)filled(seven.open_size);
    if (!size) return 1;
    memset(seven.open + seven.open_size, 0, size - seven.open_size);
    if (!aes_cbc(1, seven.key, 256, seven.chain, seven.open, size)) return errno = EIO, 0;
    memcpy(seven.chain, seven.open + size - 16, 16);
    seven.open_size = 0;
    return put(seven.open, size);
}

static int put_secret(const uint8_t *bytes, size_t size) {
    if (!seven.is_secret) return put(bytes, size);
    while (size) {
        size_t room = sizeof seven.open - seven.open_size, part = size < room ? size : room;
        memcpy(seven.open + seven.open_size, bytes, part);
        bytes += part, size -= part;
        if ((seven.open_size += part) == sizeof seven.open && !put_open()) return 0;
    }
    return 1;
}

static int put_packed(const void *bytes, size_t size) {
    Folder *folder = &seven.folders[seven.now];
    if (!folder->packed) memcpy(seven.chain, folder->iv, 16);
    folder->packed += size;
    return put_secret(bytes, size);
}

// All blocks of the folder are out
static int close_folder(void) {
    static const uint8_t end = 0;
    Folder *folder = &seven.folders[seven.now];
    if (folder->is_stored || !folder->is_closed || seven.unpacked != folder->unpacked) return 1;
    seven.unpacked = 0;
    int is_well = put_packed(&end, 1) && put_open();
    // Only when another one follows, which is known by then
    seven.now++;
    return is_well;
}

static int unwrap(const uint8_t *p, size_t size) {
    while (size) {
        size_t part = strip.left < size ? strip.left : size;
        switch (strip.state) {
        case START:
        case HEADER:
        case PADDING:
            p += part, size -= part;
            if (strip.left -= (uint32_t)part) break;
            strip.state = strip.state == HEADER ? CONTROL : BLOCK;
            break;
        case BLOCK:
            strip.state = *p ? HEADER : INDEX;
            strip.left = (uint32_t)*p * 4 + 3;
            strip.size = 0;
            p++, size--;
            break;
        case CONTROL:
            strip.size++;
            if (!*p) {
                strip.left = (uint32_t)(-strip.size & 3);
                strip.state = strip.left ? PADDING : BLOCK;
                if (!close_folder()) return 0;
            } else {
                strip.head[0] = *p;
                strip.head_size = 1;
                strip.head_length = *p < 0x80 ? 3 : *p < 0xc0 ? 5 : 6;
                strip.state = SIZES;
            }
            p++, size--;
            break;
        case SIZES:
            strip.head[strip.head_size++] = *p++;
            size--;
            if (strip.head_size < strip.head_length) break;
            uint32_t unpacked = (uint32_t)(strip.head[1] << 8 | strip.head[2]) + 1;
            if (strip.head[0] >= 0x80) unpacked += (uint32_t)(strip.head[0] & 0x1f) << 16;
            strip.left = strip.head[0] < 0x80 ? unpacked : (uint32_t)(strip.head[3] << 8 | strip.head[4]) + 1;
            seven.unpacked += unpacked;
            strip.size += (uint32_t)strip.head_length - 1 + strip.left;
            strip.state = DATA;
            if (!put_packed(strip.head, (size_t)strip.head_length)) return 0;
            break;
        case DATA:
            if (!put_packed(p, part)) return 0;
            p += part, size -= part;
            if (!(strip.left -= (uint32_t)part)) strip.state = CONTROL;
            break;
        case INDEX: return 1;
        }
    }
    return 1;
}

static int run(const void *bytes, size_t size, lzma_action action) {
    static uint8_t out[1 << 18];
    lzma_stream *s = &seven.lzma;
    lzma_ret result;
    s->next_in = bytes;
    s->avail_in = size;
    do {
        s->next_out = out;
        s->avail_out = sizeof out;
        result = lzma_code(s, action);
        if (result != LZMA_OK && result != LZMA_STREAM_END) return errno = ENOMEM, result == LZMA_MEM_ERROR ? MEMORY : IO;
        if (!unwrap(out, sizeof out - s->avail_out)) return IO;
    } while (action == LZMA_RUN ? s->avail_in > 0 : result != LZMA_STREAM_END);
    return OK;
}

// ── Contents ──

static Folder *last_folder(void) { return seven.folder_count ? &seven.folders[seven.folder_count - 1] : NULL; }

// `action` is to begin a new block, or to end the stream
static int end_folder(lzma_action action) {
    Folder *folder = last_folder();
    int error = OK;
    if (!seven.runs) return OK;
    if (!folder->is_closed) {
        folder->is_closed = 1;
        // Its blocks may be out already, or come during this
        error = close_folder() ? run(NULL, 0, action) : IO;
    } else if (action == LZMA_FINISH) {
        error = run(NULL, 0, action);
    }
    if (action == LZMA_FINISH) {
        lzma_end(&seven.lzma);
        seven.runs = 0;
    }
    return error;
}

static int end_stored(void) {
    Folder *last = last_folder();
    if (!last || !last->is_stored || last->is_closed) return 1;
    last->is_closed = 1;
    return put_open();
}

static int start_folder(int is_stored) {
    Folder *last = last_folder();
    if (last && !last->is_closed && !last->is_stored && !is_stored && last->unpacked < TOGETHER) return OK;
    if (!end_stored()) return IO;
    int error = end_folder(is_stored ? LZMA_FINISH : LZMA_FULL_BARRIER);
    Folder *folder = grown(seven.folders, seven.folder_count, &seven.folder_room, sizeof *folder);
    if (error || !folder) return error ? error : MEMORY;
    seven.folders = folder;
    folder += seven.folder_count++;
    memset(folder, 0, sizeof *folder);
    folder->is_stored = is_stored;
    if (!new_chain(folder->iv)) return IO;
    if (is_stored || !seven.runs) seven.now = seven.folder_count - 1;
    if (is_stored || seven.runs) return OK;
    lzma_mt options = {.threads = seven.threads, .preset = seven.level, .check = LZMA_CHECK_NONE};
    seven.lzma = (lzma_stream)LZMA_STREAM_INIT;
    seven.unpacked = 0;
    memset(&strip, 0, sizeof strip);
    strip.left = 12;
    seven.runs = 1;
    return lzma_stream_encoder_mt(&seven.lzma, &options) == LZMA_OK ? OK : MEMORY;
}

int seven_start(int strength, const char *password) {
    static const uint8_t nothing[SIGNATURE];
    lzma_options_lzma options;
    seven.level = lzma_strength(strength, &seven.threads);
    lzma_lzma_preset(&options, seven.level);
    lzma_filter filter = {LZMA_FILTER_LZMA2, &options};
    lzma_properties_encode(&filter, &seven.dictionary);
    if (password) {
        Password secret = {0};
        if (!set_password(&secret, password)) return errno = EINVAL, IO;
        if (!random_bytes(seven.salt, sizeof seven.salt)) return errno = EIO, IO;
        if (!seven_key(secret.utf16, secret.utf16_size, seven.salt, sizeof seven.salt, ROUNDS, seven.key)) return errno = ENOMEM, MEMORY;
        seven.is_secret = 1;
    }
    return put_out(nothing, SIGNATURE) ? OK : IO;
}

static int add(Buffer *to, const void *bytes, size_t size) {
    if (to->room - to->size < size) {
        size_t room = (to->size + size) * 2 + 1024;
        uint8_t *larger = realloc(to->bytes, room);
        if (!larger) die();
        to->bytes = larger;
        to->room = room;
    }
    memcpy(to->bytes + to->size, bytes, size);
    to->size += size;
    return 1;
}

int seven_item(const Item *item) {
    static const uint16_t kinds[] = {0100000, 0040000, 0120000};
    size_t link = item->kind == IS_LINK ? strlen(item->target) : 0;
    File *file = grown(seven.files, seven.file_count, &seven.file_room, sizeof *file);
    if (!file) return MEMORY;
    seven.files = file;
    file += seven.file_count++;
    // 100 nanoseconds since 1601. The high half of the attributes is what Unix knows about a file.
    int64_t time = (item->time + 11644473600) * 10000000 + item->nanoseconds / 100;
    uint32_t mode = (uint32_t)kinds[item->kind] | (item->mode & 07777);
    *file = (File){item->kind == IS_FILE ? item->size : (int64_t)link, time < 0 ? 0 : time, mode << 16 | 0x8000 | (item->kind == IS_FOLDER ? 0x10 : 0x20), 0, item->kind == IS_FOLDER};
    for (const uint8_t *p = (const uint8_t *)item->name; *p;) {
        uint8_t units[4];
        size_t size = to_utf16(&p, units);
        // Not a letter: the sign for that
        if (!size) p++, put32(units, 0xfffd), size = 2;
        add(&seven.names, units, size);
    }
    add(&seven.names, "\0", 2);
    if (!file->size) return OK;
    int error = start_folder(item->is_packed && item->kind == IS_FILE);
    if (error) return error;
    last_folder()->files++;
    last_folder()->unpacked += (uint64_t)file->size;
    return link ? seven_data(item->target, link) : OK;
}

int seven_data(const void *bytes, size_t size) {
    File *file = &seven.files[seven.file_count - 1];
    file->crc = (uint32_t)crc32_z(file->crc, bytes, size);
    if (!last_folder()->is_stored) return run(bytes, size, LZMA_RUN);
    return put_packed(bytes, size) ? OK : IO;
}

// ── The list at the end ──

static void add_byte(Buffer *to, uint8_t byte) { add(to, &byte, 1); }

static void add_number(Buffer *to, uint64_t number) {
    uint8_t bytes[9] = {0};
    int more = 0;
    while (more < 8 && number >> (7 * (more + 1))) more++;
    // As many ones at the top as bytes follow, then the highest bits
    bytes[0] = (uint8_t)(0xff00 >> more);
    if (more < 7) bytes[0] |= (uint8_t)(number >> 8 * more);
    for (int i = 0; i < more; i++) bytes[i + 1] = (uint8_t)(number >> 8 * i);
    add(to, bytes, (size_t)more + 1);
}

static void add_bits(Buffer *to, int property, size_t count, int (*is_set)(const File *), int only_empty) {
    Buffer bits = {0};
    uint8_t byte = 0;
    size_t done = 0;
    for (size_t i = 0; i < seven.file_count; i++) {
        if (only_empty && seven.files[i].size) continue;
        if (is_set(&seven.files[i])) byte |= (uint8_t)(0x80 >> (done & 7));
        if (!(++done & 7)) add_byte(&bits, byte), byte = 0;
    }
    if (done & 7) add_byte(&bits, byte);
    if (count) {
        add_byte(to, (uint8_t)property);
        add_number(to, bits.size);
        add(to, bits.bytes, bits.size);
    }
    free(bits.bytes);
}

static int is_empty(const File *file) { return !file->size; }
static int is_empty_file(const File *file) { return !file->size && !file->is_folder; }

static void add_folder(Buffer *to, const Folder *folder, uint8_t dictionary) {
    uint8_t lzma2[] = {0x21, 0x21, 1, dictionary}, copy[] = {1, 0}, cipher[] = {0x24, 6, 0xf1, 7, 1, 34, 0xc0 | ROUNDS, 0xff};
    int is_secret = seven.is_secret, is_packed = !folder->is_stored;
    add_byte(to, (uint8_t)(is_secret && is_packed ? 2 : 1));
    if (is_packed) add(to, lzma2, sizeof lzma2);
    else if (!is_secret) add(to, copy, sizeof copy);
    if (!is_secret) return;
    add(to, cipher, sizeof cipher);
    add(to, seven.salt, 16);
    add(to, folder->iv, 16);
    // The first takes what the second gives
    if (is_packed) add(to, "\0\1", 2);
}

static void add_sizes(Buffer *to, const Folder *folder) {
    add_number(to, folder->unpacked);
    if (seven.is_secret && !folder->is_stored) add_number(to, folder->packed);
}

static void add_streams(Buffer *to) {
    add_byte(to, 6);
    add_number(to, 0);
    add_number(to, seven.folder_count);
    add_byte(to, 9);
    for (size_t i = 0; i < seven.folder_count; i++) add_number(to, filled(seven.folders[i].packed));
    add_byte(to, 0);
    add_byte(to, 7);
    add_byte(to, 0x0b);
    add_number(to, seven.folder_count);
    add_byte(to, 0);
    for (size_t i = 0; i < seven.folder_count; i++) add_folder(to, &seven.folders[i], seven.dictionary);
    add_byte(to, 0x0c);
    for (size_t i = 0; i < seven.folder_count; i++) add_sizes(to, &seven.folders[i]);
    add_byte(to, 0);
    add_byte(to, 8);
    add_byte(to, 0x0d);
    for (size_t i = 0; i < seven.folder_count; i++) add_number(to, seven.folders[i].files);
    // The size of the last file in a folder follows from the others
    add_byte(to, 9);
    const File *file = seven.files;
    for (size_t i = 0; i < seven.folder_count; i++)
        for (uint64_t left = seven.folders[i].files; left; file++)
            if (file->size && --left) add_number(to, (uint64_t)file->size);
    add_byte(to, 0x0a);
    add_byte(to, 1);
    for (size_t i = 0; i < seven.file_count; i++) {
        uint8_t crc[4];
        put32(crc, seven.files[i].crc);
        if (seven.files[i].size) add(to, crc, 4);
    }
    add_byte(to, 0);
    add_byte(to, 0);
}

static void add_files(Buffer *to) {
    size_t empty = 0, empty_files = 0;
    for (size_t i = 0; i < seven.file_count; i++) empty += (size_t)is_empty(&seven.files[i]), empty_files += (size_t)is_empty_file(&seven.files[i]);
    add_byte(to, 5);
    add_number(to, seven.file_count);
    add_bits(to, 0x0e, empty, is_empty, 0);
    add_bits(to, 0x0f, empty_files, is_empty_file, 1);
    add_byte(to, 0x11);
    add_number(to, seven.names.size + 1);
    add_byte(to, 0);
    add(to, seven.names.bytes, seven.names.size);
    add_byte(to, 0x14);
    add_number(to, seven.file_count * 8 + 2);
    add(to, "\1", 2);
    for (size_t i = 0; i < seven.file_count; i++) {
        uint8_t time[8];
        put64(time, (uint64_t)seven.files[i].time);
        add(to, time, 8);
    }
    add_byte(to, 0x15);
    add_number(to, seven.file_count * 4 + 2);
    add(to, "\1", 2);
    for (size_t i = 0; i < seven.file_count; i++) {
        uint8_t attributes[4];
        put32(attributes, seven.files[i].attributes);
        add(to, attributes, 4);
    }
    add_byte(to, 0);
}

int seven_end(void) {
    int error = end_folder(LZMA_FINISH);
    if (error) return error;
    if (!end_stored()) return IO;
    Buffer list = {0}, outer = {0};
    add_byte(&list, 1);
    if (seven.folder_count) add_byte(&list, 4), add_streams(&list);
    add_files(&list);
    add_byte(&list, 0);
    // The list is compressed too, and then a small one says how
    lzma_options_lzma options;
    lzma_lzma_preset(&options, 6);
    options.dict_size = 1 << 20;
    lzma_filter filters[] = {{LZMA_FILTER_LZMA2, &options}, {LZMA_VLI_UNKNOWN, NULL}};
    size_t room = lzma_stream_buffer_bound(list.size), size = 0;
    uint8_t *packed = malloc(room), dictionary;
    if (!packed) return MEMORY;
    // One that has to be encrypted is compressed in any case
    int is_smaller = lzma_raw_buffer_encode(filters, NULL, list.bytes, list.size, packed, &size, room) == LZMA_OK && list.size > 200 && size + 40 < list.size;
    if (seven.is_secret && !size) return MEMORY;
    if (is_smaller || seven.is_secret) {
        Folder folder = {.unpacked = list.size, .packed = size};
        uint64_t at = seven.written;
        lzma_properties_encode(filters, &dictionary);
        if (!new_chain(folder.iv)) return IO;
        memcpy(seven.chain, folder.iv, 16);
        if (!put_secret(packed, size) || !put_open()) return IO;
        uint8_t crc[4];
        add_byte(&outer, 0x17);
        add_byte(&outer, 6);
        add_number(&outer, at);
        add_byte(&outer, 1);
        add_byte(&outer, 9);
        add_number(&outer, filled(size));
        add(&outer, "\0\7\x0b\1\0", 5);
        add_folder(&outer, &folder, dictionary);
        add_byte(&outer, 0x0c);
        add_sizes(&outer, &folder);
        add(&outer, "\x0a\1", 2);
        put32(crc, (uint32_t)crc32_z(0, list.bytes, list.size));
        add(&outer, crc, 4);
        add(&outer, "\0", 2);
    } else {
        outer = list;
    }
    uint8_t head[SIGNATURE] = {'7', 'z', 0xbc, 0xaf, 0x27, 0x1c, 0, 4};
    put64(head + 12, seven.written);
    put64(head + 20, outer.size);
    put32(head + 28, (uint32_t)crc32_z(0, outer.bytes, outer.size));
    put32(head + 8, (uint32_t)crc32_z(0, head + 12, 20));
    if (!put(outer.bytes, outer.size) || lseek(1, 0, SEEK_SET) || !put_out(head, SIGNATURE)) return IO;
    return OK;
}
