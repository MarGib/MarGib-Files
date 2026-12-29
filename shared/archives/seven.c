// 7z archives with a password, presented as ones without it: the coder of the encryption is taken out of the list
// of coders, and what it would give is decrypted while it is read. Follows 7zFormat.txt of the 7-Zip project.
#include "crypto.h"
#include "source.h"
#include <lzma.h>
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

enum { LARGEST_HEADER = 1 << 28, MOST_CODERS = 8, MOST_STREAMS = 32, MOST_ROUNDS = 24 };
enum { END = 0, HEADER = 1, PROPERTIES = 2, MAIN = 4, PACK = 6, UNPACK = 7, SIZES = 9, SUMS = 10, FOLDER = 11, UNPACK_SIZES = 12, PACKED_HEADER = 23 };

typedef struct {
    const uint8_t *at, *end;
    int is_bad;
} Reader;

static uint8_t byte(Reader *r) { return r->at < r->end ? *r->at++ : (r->is_bad = 1, 0); }

static const uint8_t *bytes(Reader *r, uint64_t size) {
    const uint8_t *at = r->at;
    if (size > (uint64_t)(r->end - r->at)) return r->is_bad = 1, NULL;
    r->at += size;
    return at;
}

static uint64_t number(Reader *r) {
    uint8_t first = byte(r), mask = 128;
    uint64_t value = 0;
    for (int i = 0; i < 8; i++, mask >>= 1) {
        if (!(first & mask)) return value | (uint64_t)(first & (mask - 1)) << 8 * i;
        value |= (uint64_t)byte(r) << 8 * i;
    }
    return value;
}

typedef struct {
    uint8_t *start;
    size_t size, room;
    int is_bad;
} Writer;

static void put(Writer *w, const void *from, size_t size) {
    if (w->is_bad || !size) return;
    if (size > w->room - w->size) {
        size_t room = (w->size + size) * 2;
        uint8_t *more = realloc(w->start, room);
        if (!more) {
            w->is_bad = 1;
            return;
        }
        w->start = more;
        w->room = room;
    }
    memcpy(w->start + w->size, from, size);
    w->size += size;
}
static void put_byte(Writer *w, uint8_t value) { put(w, &value, 1); }
static void put_number(Writer *w, uint64_t value) {
    if (value < 128) {
        put_byte(w, (uint8_t)value);
        return;
    }
    uint8_t all[9] = {255};
    put64(all + 1, value);
    put(w, all, 9);
}

// ── Folders ──

typedef struct {
    const uint8_t *id, *options;
    size_t id_size, options_size;
    unsigned inputs, outputs;
    uint8_t flags;
} Coder;

typedef struct {
    Coder coders[MOST_CODERS];
    unsigned coder_count, inputs, outputs, bond_count, packed_count;
    unsigned bond_in[MOST_STREAMS], bond_out[MOST_STREAMS], packed[MOST_STREAMS];
    uint64_t sizes[MOST_STREAMS];
    int has_sum;
    uint32_t sum;
} Folder;

static int read_folder(Reader *r, Folder *f) {
    memset(f, 0, sizeof *f);
    uint64_t count = number(r);
    if (!count || count > MOST_CODERS) return 0;
    f->coder_count = (unsigned)count;
    for (unsigned i = 0; i < f->coder_count; i++) {
        Coder *c = &f->coders[i];
        c->flags = byte(r);
        c->id_size = c->flags & 15;
        c->id = bytes(r, c->id_size);
        uint64_t in = c->flags & 16 ? number(r) : 1, out = c->flags & 16 ? number(r) : 1;
        c->options_size = c->flags & 32 ? (size_t)number(r) : 0;
        c->options = bytes(r, c->options_size);
        if (r->is_bad || in > MOST_STREAMS || out > MOST_STREAMS || f->inputs + in > MOST_STREAMS || f->outputs + out > MOST_STREAMS) return 0;
        f->inputs += c->inputs = (unsigned)in;
        f->outputs += c->outputs = (unsigned)out;
    }
    if (!f->outputs || f->inputs < f->outputs - 1) return 0;
    f->bond_count = f->outputs - 1;
    f->packed_count = f->inputs - f->bond_count;
    uint32_t used = 0;
    for (unsigned i = 0; i < f->bond_count; i++) {
        uint64_t in = number(r), out = number(r);
        if (in >= f->inputs || out >= f->outputs) return 0;
        f->bond_in[i] = (unsigned)in;
        f->bond_out[i] = (unsigned)out;
        used |= (uint32_t)1 << in;
    }
    for (unsigned i = 0; i < f->packed_count; i++) {
        uint64_t in = 0;
        if (f->packed_count > 1) in = number(r);
        else while (in < f->inputs && used >> in & 1) in++;
        if (in >= f->inputs) return 0;
        f->packed[i] = (unsigned)in;
    }
    return !r->is_bad;
}

typedef struct {
    uint64_t start;
    size_t pack_count, folder_count;
    uint64_t *packs;
    Folder *folders;
} Streams;

static void forget(Streams *s) {
    free(s->packs);
    free(s->folders);
    *s = (Streams){0};
}

// Sums of which some may be missing; without a place for them they are only skipped
static int read_sums(Reader *r, size_t count, Folder *folders) {
    int all = byte(r);
    const uint8_t *bits = all ? NULL : bytes(r, (count + 7) / 8);
    for (size_t i = 0; i < count && !r->is_bad; i++) {
        if (!all && !(bits[i / 8] >> (7 - i % 8) & 1)) continue;
        const uint8_t *sum = bytes(r, 4);
        if (sum && folders) folders[i].has_sum = 1, folders[i].sum = le32(sum);
    }
    return !r->is_bad;
}

// The description of the packed data and of the folders; what follows them is left to be copied
static int read_streams(Reader *r, Streams *s) {
    size_t used = 0;
    uint64_t type = number(r);
    if (type != PACK) return DAMAGED;
    s->start = number(r);
    uint64_t count = number(r);
    // Every one of them needs at least a byte in the header
    if (r->is_bad || count > (uint64_t)(r->end - r->at)) return DAMAGED;
    s->pack_count = (size_t)count;
    if (!(s->packs = calloc(s->pack_count + 1, sizeof *s->packs))) return MEMORY;
    while ((type = number(r)) != END) {
        if (type == SIZES) for (size_t i = 0; i < s->pack_count; i++) s->packs[i] = number(r);
        else if (type != SUMS || !read_sums(r, s->pack_count, NULL)) return DAMAGED;
        if (r->is_bad) return DAMAGED;
    }
    if (number(r) != UNPACK || number(r) != FOLDER) return DAMAGED;
    count = number(r);
    if (byte(r)) return UNSUPPORTED;
    if (r->is_bad || count > (uint64_t)(r->end - r->at) || count > SIZE_MAX / sizeof *s->folders - 1) return DAMAGED;
    s->folder_count = (size_t)count;
    // Not touched until it is needed, so an exaggerated number costs nothing
    if (!(s->folders = calloc(s->folder_count + 1, sizeof *s->folders))) return MEMORY;
    for (size_t i = 0; i < s->folder_count; i++) {
        if (!read_folder(r, &s->folders[i])) return DAMAGED;
        used += s->folders[i].packed_count;
    }
    if (used > s->pack_count) return DAMAGED;
    while ((type = number(r)) != END) {
        if (type == UNPACK_SIZES) {
            for (size_t i = 0; i < s->folder_count; i++)
                for (unsigned k = 0; k < s->folders[i].outputs; k++) s->folders[i].sizes[k] = number(r);
        } else if (type != SUMS || !read_sums(r, s->folder_count, s->folders)) {
            return DAMAGED;
        }
        if (r->is_bad) return DAMAGED;
    }
    return r->is_bad ? DAMAGED : OK;
}

// ── The password ──

static const uint8_t AES[4] = {6, 0xf1, 7, 1};
static int is_aes(const Coder *c) { return c->id_size == 4 && !memcmp(c->id, AES, 4); }

static int cipher_of(const Coder *c, const Password *password, Cipher *out) {
    static struct { uint8_t salt[16], salt_size, rounds, key[32]; } known[8];
    static unsigned known_count;
    Reader r = {c->options, c->options + c->options_size, 0};
    uint8_t first = byte(&r), second = first & 0xc0 ? byte(&r) : 0;
    uint8_t salt_size = (uint8_t)((first >> 7) + (second >> 4)), iv_size = (uint8_t)((first >> 6 & 1) + (second & 15)), rounds = first & 63;
    const uint8_t *salt = bytes(&r, salt_size), *iv = bytes(&r, iv_size);
    if (r.is_bad || !password->text) return r.is_bad ? DAMAGED : NEEDS_PASSWORD;
    if (rounds > MOST_ROUNDS) return UNSUPPORTED;
    memset(out, 0, sizeof *out);
    out->bits = 256;
    if (iv_size) memcpy(out->iv, iv, iv_size);
    for (unsigned i = 0; i < known_count && i < 8; i++)
        if (known[i].rounds == rounds && known[i].salt_size == salt_size && (!salt_size || !memcmp(known[i].salt, salt, salt_size))) return memcpy(out->key, known[i].key, 32), OK;
    // Salt, password and a counter, many times over, hashed in larger pieces
    size_t one = salt_size + password->utf16_size + 8, times = (size_t)1 << rounds, in_piece = times < 64 ? times : 64;
    uint8_t *piece = malloc(one * in_piece);
    Sha256 *hash = sha256_start();
    int good = piece && hash;
    for (size_t i = 0; good && i < times; i += in_piece) {
        for (size_t k = 0; k < in_piece; k++) {
            uint8_t *to = piece + one * k;
            if (!i) {
                if (salt_size) memcpy(to, salt, salt_size);
                memcpy(to + salt_size, password->utf16, password->utf16_size);
            }
            put64(to + one - 8, i + k);
        }
        good = sha256_add(hash, piece, one * in_piece);
    }
    free(piece);
    if (!sha256_end(hash, out->key) || !good) return MEMORY;
    unsigned at = known_count++ % 8;
    if (salt_size) memcpy(known[at].salt, salt, salt_size);
    known[at].salt_size = salt_size;
    known[at].rounds = rounds;
    memcpy(known[at].key, out->key, 32);
    return OK;
}

// Takes the encryption out of a folder. `packs` are the sizes of its packed streams.
static int without_aes(Folder *f, uint64_t *packs, const int64_t *starts, const Password *password, Cipher **ciphers) {
    unsigned in = 0, out = 0;
    for (unsigned i = 0; i < f->coder_count; in += f->coders[i].inputs, out += f->coders[i].outputs, i++) {
        Coder *c = &f->coders[i];
        if (!is_aes(c)) continue;
        unsigned slot = 0, bond = 0;
        while (slot < f->packed_count && f->packed[slot] != in) slot++;
        if (c->inputs != 1 || c->outputs != 1 || slot == f->packed_count || ciphers[slot]) return UNSUPPORTED;
        Cipher *cipher = malloc(sizeof *cipher);
        Run *run = malloc(sizeof *run);
        if (!cipher || !run) return free(cipher), free(run), MEMORY;
        int error = cipher_of(c, password, cipher);
        if (!error && (packs[slot] & 15 || f->sizes[out] > packs[slot])) error = DAMAGED;
        if (error) return free(cipher), free(run), error;
        *run = (Run){starts[slot], (int64_t)packs[slot]};
        cipher->runs = run;
        cipher->count = 1;
        ciphers[slot] = cipher;
        packs[slot] = f->sizes[out];
        if (f->coder_count == 1) {
            static const uint8_t copy = 0;
            *c = (Coder){.id = &copy, .id_size = 1, .inputs = 1, .outputs = 1, .flags = 1};
            return OK;
        }
        while (bond < f->bond_count && f->bond_out[bond] != out) bond++;
        if (bond == f->bond_count) return UNSUPPORTED;
        f->packed[slot] = f->bond_in[bond];
        f->bond_count--;
        for (unsigned k = bond; k < f->bond_count; k++) f->bond_in[k] = f->bond_in[k + 1], f->bond_out[k] = f->bond_out[k + 1];
        for (unsigned k = 0; k < f->bond_count; k++) f->bond_in[k] -= f->bond_in[k] > in, f->bond_out[k] -= f->bond_out[k] > out;
        for (unsigned k = 0; k < f->packed_count; k++) f->packed[k] -= f->packed[k] > in;
        f->inputs--;
        f->outputs--;
        for (unsigned k = out; k < f->outputs; k++) f->sizes[k] = f->sizes[k + 1];
        f->coder_count--;
        memmove(c, c + 1, (f->coder_count - i) * sizeof *c);
        return without_aes(f, packs, starts, password, ciphers);
    }
    return OK;
}

// ── The header ──

static int unpack_header(const Coder *c, const uint8_t *from, size_t size, uint8_t *to, size_t unpacked) {
    static const uint8_t LZMA[3] = {3, 1, 1};
    if (c->id_size == 1 && !c->id[0]) return size >= unpacked ? memcpy(to, from, unpacked), OK : DAMAGED;
    lzma_filter filters[2] = {{.id = LZMA_VLI_UNKNOWN}, {.id = LZMA_VLI_UNKNOWN}};
    if (c->id_size == 3 && !memcmp(c->id, LZMA, 3)) filters[0].id = LZMA_FILTER_LZMA1;
    else if (c->id_size == 1 && c->id[0] == 0x21) filters[0].id = LZMA_FILTER_LZMA2;
    else return UNSUPPORTED;
    if (lzma_properties_decode(&filters[0], NULL, c->options, c->options_size) != LZMA_OK) return DAMAGED;
    lzma_stream stream = LZMA_STREAM_INIT;
    lzma_ret result = lzma_raw_decoder(&stream, filters);
    free(filters[0].options);
    stream.next_in = from, stream.avail_in = size;
    stream.next_out = to, stream.avail_out = unpacked;
    // There is no mark at the end, only the size
    while (result == LZMA_OK && stream.avail_out) result = lzma_code(&stream, LZMA_RUN);
    size_t left = stream.avail_out;
    lzma_end(&stream);
    if (result == LZMA_MEM_ERROR) return MEMORY;
    return left ? DAMAGED : OK;
}

// The header itself can be packed and encrypted, even several times. Gives the plain one.
static int plain_header(Source *s, const Password *password, uint8_t **header, size_t *size, int *was_encrypted) {
    uint8_t start[32];
    if (raw_read(s, 0, start, 32) != 32) return DAMAGED;
    uint64_t at = le64(start + 12), length = le64(start + 20);
    if (!length) return *size = 0, OK;
    if (length > LARGEST_HEADER) return TOO_MANY;
    if (crc32(0, start + 12, 20) != le32(start + 8) || at > INT64_MAX - 32) return DAMAGED;
    uint8_t *now = malloc((size_t)length);
    if (!now) return MEMORY;
    int64_t got = raw_read(s, 32 + (int64_t)at, now, (size_t)length);
    *size = (size_t)length;
    *header = now;
    if (got < 0) return IO;
    if (got != (int64_t)length || crc32(0, now, (uInt)length) != le32(start + 28)) return DAMAGED;
    for (int depth = 0; depth < 4; depth++) {
        Reader r = {now, now + *size, 0};
        if (number(&r) != PACKED_HEADER) return OK;
        Streams streams = {0};
        Cipher *ciphers[MOST_STREAMS] = {0};
        uint8_t *packed = NULL, *next = NULL;
        size_t next_size = 0;
        int error = read_streams(&r, &streams);
        if (!error && (streams.folder_count != 1 || streams.folders[0].packed_count != 1)) error = UNSUPPORTED;
        if (!error) {
            Folder *f = &streams.folders[0];
            int64_t from = 32 + (int64_t)streams.start;
            error = without_aes(f, streams.packs, &from, password, ciphers);
            if (!error && (f->coder_count != 1 || streams.packs[0] > LARGEST_HEADER || f->sizes[0] > LARGEST_HEADER)) error = UNSUPPORTED;
            if (!error) {
                Source part = *s;
                part.pieces = NULL;
                part.piece_count = part.piece_room = 0;
                part.size = part.position = 0;
                next_size = (size_t)f->sizes[0];
                packed = malloc((size_t)streams.packs[0] + 1);
                next = malloc(next_size + 1);
                if (!packed || !next) error = MEMORY;
                if (!error) error = ciphers[0] ? add_cipher(&part, ciphers[0], (int64_t)streams.packs[0]) : add_raw(&part, from, (int64_t)streams.packs[0]);
                if (!error && source_read(&part, packed, (size_t)streams.packs[0]) != (int64_t)streams.packs[0]) error = DAMAGED;
                if (!error) error = unpack_header(&f->coders[0], packed, (size_t)streams.packs[0], next, next_size);
                if (!error && f->has_sum && crc32(0, next, (uInt)next_size) != f->sum) error = DAMAGED;
                // Nothing but the sum tells that the password was wrong
                if (ciphers[0]) {
                    *was_encrypted = 1;
                    if (error == DAMAGED) error = WRONG_PASSWORD;
                }
                free(part.pieces);
            }
        }
        if (ciphers[0]) free(ciphers[0]->runs), free(ciphers[0]);
        free(packed);
        forget(&streams);
        free(now);
        *header = now = next;
        *size = next_size;
        if (error) return error;
    }
    return UNSUPPORTED;
}

static int write_plain(Source *s, Streams *streams, const Password *password, const uint8_t *rest, size_t rest_size) {
    int64_t at = 32 + (int64_t)streams->start;
    size_t pack = 0;
    uint8_t *start = calloc(1, 32);
    int error = add_memory(s, start, 32);
    Writer w = {0};
    for (size_t i = 0; i < streams->folder_count && !error; i++) {
        Folder *f = &streams->folders[i];
        Cipher *ciphers[MOST_STREAMS] = {0};
        int64_t starts[MOST_STREAMS];
        Secret *secret = add_secret(s);
        if (!secret) return MEMORY;
        for (unsigned k = 0; k < f->coder_count; k++) secret->encrypted |= (uint8_t)is_aes(&f->coders[k]);
        for (unsigned k = 0; k < f->packed_count; k++) {
            uint64_t size = streams->packs[pack + k];
            starts[k] = at;
            if (size > (uint64_t)(INT64_MAX - at)) return DAMAGED;
            at += (int64_t)size;
        }
        error = without_aes(f, streams->packs + pack, starts, password, ciphers);
        for (unsigned k = 0; k < f->packed_count && !error; k++) {
            int64_t size = (int64_t)streams->packs[pack + k];
            error = ciphers[k] ? add_cipher(s, ciphers[k], size) : add_raw(s, starts[k], size);
        }
        pack += f->packed_count;
    }
    if (error) return error;
    s->secrets_of = FOLDERS;
    int64_t header_at = s->size - 32;
    put_byte(&w, HEADER);
    put_byte(&w, MAIN);
    put_byte(&w, PACK);
    put_number(&w, 0);
    put_number(&w, pack);
    put_byte(&w, SIZES);
    for (size_t i = 0; i < pack; i++) put_number(&w, streams->packs[i]);
    put_byte(&w, END);
    put_byte(&w, UNPACK);
    put_byte(&w, FOLDER);
    put_number(&w, streams->folder_count);
    put_byte(&w, 0);
    for (size_t i = 0; i < streams->folder_count; i++) {
        const Folder *f = &streams->folders[i];
        put_number(&w, f->coder_count);
        for (unsigned k = 0; k < f->coder_count; k++) {
            const Coder *c = &f->coders[k];
            put_byte(&w, c->flags);
            put(&w, c->id, c->id_size);
            if (c->flags & 16) put_number(&w, c->inputs), put_number(&w, c->outputs);
            if (c->flags & 32) put_number(&w, c->options_size), put(&w, c->options, c->options_size);
        }
        for (unsigned k = 0; k < f->bond_count; k++) put_number(&w, f->bond_in[k]), put_number(&w, f->bond_out[k]);
        for (unsigned k = 0; f->packed_count > 1 && k < f->packed_count; k++) put_number(&w, f->packed[k]);
    }
    put_byte(&w, UNPACK_SIZES);
    for (size_t i = 0; i < streams->folder_count; i++)
        for (unsigned k = 0; k < streams->folders[i].outputs; k++) put_number(&w, streams->folders[i].sizes[k]);
    put_byte(&w, SUMS);
    put_byte(&w, 0);
    for (size_t i = 0; i < streams->folder_count; i += 8) {
        uint8_t bits = 0;
        for (size_t k = 0; k < 8 && i + k < streams->folder_count; k++) bits |= (uint8_t)(streams->folders[i + k].has_sum << (7 - k));
        put_byte(&w, bits);
    }
    for (size_t i = 0; i < streams->folder_count; i++) {
        uint8_t sum[4];
        put32(sum, streams->folders[i].sum);
        if (streams->folders[i].has_sum) put(&w, sum, 4);
    }
    put_byte(&w, END);
    put(&w, rest, rest_size);
    if (w.is_bad) return MEMORY;
    memcpy(start, "7z\xbc\xaf\x27\x1c\0\4", 8);
    put64(start + 12, (uint64_t)header_at);
    put64(start + 20, w.size);
    put32(start + 28, (uint32_t)crc32(0, w.start, (uInt)w.size));
    put32(start + 8, (uint32_t)crc32(0, start + 12, 20));
    return add_memory(s, w.start, w.size);
}

int seven_layer(Source *s, const Password *password) {
    uint8_t start[6], *header = NULL;
    size_t size = 0;
    int was_encrypted = 0;
    if (!password->text || raw_read(s, 0, start, 6) != 6 || memcmp(start, "7z\xbc\xaf\x27\x1c", 6)) return OK;
    int error = plain_header(s, password, &header, &size, &was_encrypted);
    if (error || !size) return free(header), error;
    Reader r = {header, header + size, 0};
    Streams streams = {0};
    uint64_t type = number(&r) == HEADER ? number(&r) : 255;
    if (type == PROPERTIES) {
        while (!r.is_bad && number(&r) != END) bytes(&r, number(&r));
        type = number(&r);
    }
    int is_encrypted = was_encrypted;
    // An archive of empty files has no streams
    if (type == MAIN) {
        error = read_streams(&r, &streams);
        for (size_t i = 0; i < streams.folder_count && !error; i++)
            for (unsigned k = 0; k < streams.folders[i].coder_count; k++) is_encrypted |= is_aes(&streams.folders[i].coders[k]);
        if (!error && is_encrypted) error = write_plain(s, &streams, password, r.at, (size_t)(r.end - r.at));
    } else if (type == 255) {
        error = DAMAGED;
    } else if (is_encrypted) {
        uint8_t *plain = calloc(1, 32);
        if (!plain) return MEMORY;
        memcpy(plain, "7z\xbc\xaf\x27\x1c\0\4", 8);
        put64(plain + 20, size);
        put32(plain + 28, (uint32_t)crc32(0, header, (uInt)size));
        put32(plain + 8, (uint32_t)crc32(0, plain + 12, 20));
        error = add_memory(s, plain, 32);
        if (!error) error = add_memory(s, header, size);
        header = NULL;
    }
    forget(&streams);
    free(header);
    return error;
}
