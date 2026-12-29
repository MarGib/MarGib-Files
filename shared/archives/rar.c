// RAR archives in parts or with a password, written again in memory as one plain archive: only the headers are
// made anew, the data is decrypted while it is read. Follows the public description of the format; nothing here
// comes from unRAR, whose licence does not go together with the GPL.
#include "crypto.h"
#include "source.h"
#include <stdlib.h>
#include <string.h>
#include <zlib.h>

enum { LARGEST_HEADER = 1 << 21, MOST_ROUNDS = 24 };

// ── A file, gathered from its pieces ──

typedef struct {
    int is_open;
    uint8_t *header;  // the one that is kept
    size_t header_size;
    Run *runs;
    size_t count, room;
    int64_t size;
} Member;

static int add_run(Member *m, int64_t at, int64_t size) {
    Run *more = grown(m->runs, m->count, &m->room, sizeof *more);
    if (!more) return MEMORY;
    m->runs = more;
    more[m->count++] = (Run){at, size};
    m->size += size;
    return OK;
}

static void forget(Member *m) {
    free(m->header);
    free(m->runs);
    *m = (Member){0};
}

static int keep_header(Member *m, const uint8_t *bytes, size_t size) {
    free(m->header);
    m->header_size = size;
    return (m->header = malloc(size)) ? memcpy(m->header, bytes, size), OK : MEMORY;
}

// Without a cipher it may still come in pieces
static int add_data(Source *s, Member *m, const Cipher *cipher, int64_t size) {
    if (cipher) {
        Cipher *own = malloc(sizeof *own);
        if (!own) return MEMORY;
        *own = *cipher;
        own->runs = m->runs;
        own->count = m->count;
        m->runs = NULL;
        return add_cipher(s, own, size);
    }
    for (size_t i = 0; i < m->count; i++) {
        int64_t part = m->runs[i].size < size ? m->runs[i].size : size;
        int error = add_raw(s, m->runs[i].at, part);
        if (error) return error;
        size -= part;
    }
    return OK;
}

static int64_t plain_size(const Member *m, int is_encrypted, int is_stored, uint64_t unpacked) {
    int64_t size = is_encrypted ? m->size & ~(int64_t)15 : m->size;
    return is_stored && unpacked < (uint64_t)size ? (int64_t)unpacked : size;
}

// ── RAR 5 ──

typedef struct {
    const uint8_t *at, *end;
    int is_bad;
} Reader;

static uint64_t number(Reader *r) {
    uint64_t value = 0;
    for (int shift = 0; shift < 64 && r->at < r->end; shift += 7) {
        uint8_t byte = *r->at++;
        value |= (uint64_t)(byte & 127) << shift;
        if (byte < 128) return value;
    }
    r->is_bad = 1;
    return 0;
}

static const uint8_t *bytes(Reader *r, uint64_t size) {
    const uint8_t *at = r->at;
    if (size > (uint64_t)(r->end - r->at)) return r->is_bad = 1, NULL;
    r->at += size;
    return at;
}

static uint8_t *put_number(uint8_t *to, uint64_t value) {
    for (; value > 127; value >>= 7) *to++ = (uint8_t)(value | 128);
    *to++ = (uint8_t)value;
    return to;
}

static uint8_t *put_bytes(uint8_t *to, const void *from, size_t size) { return size ? memcpy(to, from, size), to + size : to; }

typedef struct {
    uint8_t salt[16], rounds;
    uint8_t key[32], mac_key[32], check[8];
} Keys5;

static int keys5(const Password *password, const uint8_t *salt, uint8_t rounds, const Keys5 **out) {
    static Keys5 known[8];
    static unsigned count;
    if (rounds > MOST_ROUNDS) return UNSUPPORTED;
    for (unsigned i = 0; i < count && i < 8; i++)
        if (known[i].rounds == rounds && !memcmp(known[i].salt, salt, 16)) return *out = &known[i], OK;
    Keys5 *keys = &known[count % 8];
    uint8_t check[32];
    uint32_t times = (uint32_t)1 << rounds;
    size_t size = strlen(password->text);
    if (!pbkdf2_sha256(password->text, size, salt, 16, times, keys->key) || !pbkdf2_sha256(password->text, size, salt, 16, times + 16, keys->mac_key)
        || !pbkdf2_sha256(password->text, size, salt, 16, times + 32, check))
        return MEMORY;
    for (int i = 0; i < 8; i++) keys->check[i] = check[i] ^ check[i + 8] ^ check[i + 16] ^ check[i + 24];
    memcpy(keys->salt, salt, 16);
    keys->rounds = rounds;
    count++;
    return *out = keys, OK;
}

// Some versions wrote zeros instead of the check, and a damaged one says nothing about the password
static int is_wrong(const Keys5 *keys, const uint8_t *check) {
    static const uint8_t none[8];
    uint8_t sum[32];
    if (!check || !memcmp(check, none, 8) || !memcmp(check, keys->check, 8)) return 0;
    Sha256 *hash = sha256_start();
    sha256_add(hash, check, 8);
    return sha256_end(hash, sum) && !memcmp(sum, check + 8, 4);
}

typedef struct {
    const uint8_t *salt, *iv, *check;
    uint8_t rounds;
    int has_macs;
} Encryption5;

static int encryption5(Reader *r, int has_iv, Encryption5 *out) {
    uint64_t version = number(r), flags = number(r);
    const uint8_t *rounds = bytes(r, 1);
    out->salt = bytes(r, 16);
    out->iv = has_iv ? bytes(r, 16) : NULL;
    out->check = flags & 1 ? bytes(r, 12) : NULL;
    out->has_macs = (flags & 2) != 0;
    if (r->is_bad) return DAMAGED;
    out->rounds = *rounds;
    return version ? UNSUPPORTED : OK;
}

static int add_header5(Source *s, const uint8_t *body, size_t size) {
    uint8_t *header = malloc(size + 8), length[8];
    if (!header) return MEMORY;
    size_t count = (size_t)(put_number(length, size) - length);
    memcpy(header + 4, length, count);
    memcpy(header + 4 + count, body, size);
    put32(header, (uint32_t)crc32(0, header + 4, (uInt)(count + size)));
    return add_memory(s, header, 4 + count + size);
}

typedef struct {
    int right, wrong;  // how many files say so about the password
    int is_solid;
} Trials;

// What was encrypted has some filling at its end, and no size without it. In a solid archive the
// next file begins right behind it, so its blocks are followed to the last one.
static int64_t end_of_blocks(Source *s, const Cipher *cipher, const Member *m, int64_t size) {
    Source part = *s;
    Cipher whole = *cipher;
    whole.runs = m->runs;
    whole.count = m->count;
    part.pieces = NULL;
    part.piece_count = part.piece_room = 0;
    part.size = part.position = 0;
    if (add_cipher(&part, &whole, size)) return size;
    int64_t at = 0;
    for (;;) {
        uint8_t block[5];
        part.position = at;
        if (source_read(&part, block, 3) != 3) break;
        unsigned count = (block[0] >> 3 & 3) + 1u, length = 0;
        if (count > 3 || (count > 1 && source_read(&part, block + 3, count - 1) != (int64_t)count - 1)) break;
        uint8_t sum = 0x5a ^ block[0];
        for (unsigned i = 0; i < count; i++) sum ^= block[2 + i], length |= (unsigned)block[2 + i] << 8 * i;
        at += 2 + count + (int64_t)length;
        if (sum != block[1] || at > size) break;
        if (block[0] & 0x40) {  // the last one
            size = at;
            break;
        }
    }
    free(part.pieces);
    return size;
}

// Writes the gathered file as one that was never cut nor encrypted
static int finish5(Source *s, Member *m, int is_whole, const Password *password, Trials *trials) {
    Reader r = {m->header, m->header + m->header_size, 0};
    number(&r);  // type
    uint64_t flags = number(&r), extra_size = flags & 1 ? number(&r) : 0;
    if (flags & 2) number(&r);
    if (extra_size > (uint64_t)(r.end - r.at)) return DAMAGED;
    Reader extra = {r.end - extra_size, r.end, 0};
    r.end -= extra_size;
    uint64_t file_flags = number(&r), unpacked = number(&r);
    const uint8_t *middle = r.at;
    number(&r);  // attributes
    if (file_flags & 2) bytes(&r, 4);
    size_t middle_size = (size_t)(r.at - middle);
    const uint8_t *sum = file_flags & 4 ? bytes(&r, 4) : NULL;
    uint64_t compression = number(&r);
    const uint8_t *rest = r.at;
    if (s->is_list) compression &= ~(uint64_t)64;  // or every file would be unpacked
    if (r.is_bad) return DAMAGED;

    Secret *secret = add_secret(s);
    uint8_t *out = malloc(m->header_size + 64);
    uint8_t *kept = malloc((size_t)extra_size + 1), *kept_end = kept;
    if (!secret || !out || !kept) return free(out), free(kept), MEMORY;
    Encryption5 how = {0};
    const uint8_t *blake = NULL;
    int error = OK, is_encrypted = 0;
    // A record that does not fit ends the list, it does not spoil the file
    while (!error && extra.at < extra.end) {
        const uint8_t *start = extra.at;
        uint64_t size = number(&extra);
        const uint8_t *record = bytes(&extra, size);
        if (!record) break;
        Reader inside = {record, record + size, 0};
        uint64_t type = number(&inside);
        if (type == 1) {
            is_encrypted = 1;
            error = encryption5(&inside, 1, &how);
            continue;
        }
        if (type == 2 && !blake && number(&inside) == 0) blake = bytes(&inside, 32);
        if (type != 2) kept_end = put_bytes(kept_end, start, (size_t)(extra.at - start));
    }
    if (!is_whole) sum = blake = NULL;

    Cipher cipher = {.bits = 256};
    if (!error && is_encrypted) {
        const Keys5 *keys = NULL;
        secret->encrypted = 1;
        if (password->text && !(error = keys5(password, how.salt, how.rounds, &keys))) {
            secret->wrong_password = (uint8_t)is_wrong(keys, how.check);
            if (secret->wrong_password) trials->wrong++; else trials->right++;
            memcpy(cipher.key, keys->key, 32);
            memcpy(cipher.iv, how.iv, 16);
            memcpy(secret->mac_key, keys->mac_key, 32);
            if (how.has_macs && sum) secret->has_crc_mac = 1, secret->crc_mac = le32(sum);
            if (how.has_macs && blake) secret->has_blake_mac = 1, memcpy(secret->blake_mac, blake, 32);
        }
        if (how.has_macs) sum = blake = NULL;
    }
    if (!error) {
        if (blake) {
            *kept_end++ = 34, *kept_end++ = 2, *kept_end++ = 0;
            kept_end = put_bytes(kept_end, blake, 32);
        }
        size_t kept_size = (size_t)(kept_end - kept);
        int is_stored = (compression >> 7 & 7) == 0, is_readable = is_encrypted && password->text;
        int64_t size = plain_size(m, is_readable, is_stored, unpacked);
        if (is_readable && !is_stored && trials->is_solid && !s->is_list && !secret->wrong_password) size = end_of_blocks(s, &cipher, m, size);
        uint8_t *to = put_number(out, 2);
        to = put_number(to, (flags & ~(uint64_t)0x19) | 2 | (kept_size ? 1 : 0));
        if (kept_size) to = put_number(to, kept_size);
        to = put_number(to, (uint64_t)size);
        to = put_number(to, sum ? file_flags : file_flags & ~(uint64_t)4);
        to = put_number(to, unpacked);
        to = put_bytes(to, middle, middle_size);
        if (sum) to = put_bytes(to, sum, 4);
        to = put_number(to, compression);
        to = put_bytes(to, rest, (size_t)(r.end - rest));
        to = put_bytes(to, kept, kept_size);
        error = add_header5(s, out, (size_t)(to - out));
        if (!error) error = add_data(s, m, is_readable ? &cipher : NULL, size);
    }
    free(out);
    free(kept);
    return error;
}

static const uint8_t SIGNATURE5[8] = "Rar!\x1a\x07\x01";

static int read_volume5(Source *s, const Part *part, const Password *password, Member *m, Trials *trials, int *has_main) {
    static uint8_t block[LARGEST_HEADER + 32];
    const Keys5 *keys = NULL;
    int64_t at = part->start + 8, end = part->start + part->size;
    while (at < end) {
        uint8_t iv[16], *header = block;
        if (keys) {
            if (raw_read(s, at, iv, 16) != 16) return DAMAGED;
            at += 16;
        }
        // Most headers are small, so one reading is enough
        int64_t got = raw_read(s, at, block, 512);
        if (got < 0) return IO;
        if (at + got > end) got = end - at;
        if (keys) {
            uint8_t next[16];
            if (got < 16) return DAMAGED;
            memcpy(next, block, 16);
            if (!aes_cbc_decrypt(keys->key, 256, iv, next, 16)) return MEMORY;
            Reader peek = {next + 4, next + 16, 0};
            uint64_t size = number(&peek);
            if (peek.is_bad || size > LARGEST_HEADER) return DAMAGED;
            size_t whole = ((size_t)(peek.at - next) + (size_t)size + 15) & ~(size_t)15;
            if ((int64_t)whole > got && raw_read(s, at, block, whole) != (int64_t)whole) return DAMAGED;
            if (!aes_cbc_decrypt(keys->key, 256, iv, block, whole)) return MEMORY;
            got = (int64_t)whole;
        }
        if (got < 7) return DAMAGED;
        Reader r = {header + 4, header + got, 0};
        uint64_t size = number(&r);
        size_t before = (size_t)(r.at - header);
        if (r.is_bad || !size || size > LARGEST_HEADER) return DAMAGED;
        if (before + size > (uint64_t)got && (keys || raw_read(s, at, block, before + (size_t)size) != (int64_t)(before + size))) return DAMAGED;
        if (crc32(0, header + 4, (uInt)(before - 4 + size)) != le32(header)) return DAMAGED;
        at += keys ? got : (int64_t)(before + size);
        r.end = r.at + size;
        const uint8_t *body = r.at;
        uint64_t type = number(&r), flags = number(&r);
        if (flags & 1) number(&r);
        uint64_t data = flags & 2 ? number(&r) : 0;
        if (r.is_bad || data > INT64_MAX) return DAMAGED;
        int error = OK;
        if (type == 4) {
            Encryption5 how;
            error = encryption5(&r, 0, &how);
            if (!error && !password->text) error = NEEDS_PASSWORD;
            if (!error) error = keys5(password, how.salt, how.rounds, &keys);
            if (!error && is_wrong(keys, how.check)) error = WRONG_PASSWORD;
        } else if (type == 1 && !*has_main) {
            trials->is_solid = (number(&r) & 4) != 0;
            uint8_t main[3] = {1, 0, trials->is_solid && !s->is_list ? 4 : 0};
            *has_main = 1;
            error = add_header5(s, main, 3);
        } else if (type == 2) {
            // The rest of a file whose beginning is not here
            int is_orphan = flags & 8 && !m->is_open;
            if (!(flags & 8) && m->is_open) error = finish5(s, m, 0, password, trials), forget(m);
            if (!error && !is_orphan) {
                m->is_open = 1;
                error = keep_header(m, body, (size_t)size);
                if (!error) error = add_run(m, at, (int64_t)data);
                if (!error && !(flags & 16)) error = finish5(s, m, 1, password, trials), forget(m);
            }
        } else if (type == 5) {
            s->next_is_missing = (int)(number(&r) & 1);
            return OK;
        }
        if (error) return error;
        if ((int64_t)data > end - at) return s->next_is_missing = 1, OK;  // the last file is cut
        at += (int64_t)data;
    }
    return OK;
}

// ── RAR 3 and 4 ──

typedef struct {
    uint8_t salt[8], key[16], iv[16];
} Keys3;

static const Keys3 *keys3(const Password *password, const uint8_t *salt) {
    static Keys3 known[8];
    static unsigned count;
    for (unsigned i = 0; i < count && i < 8; i++)
        if (!memcmp(known[i].salt, salt, 8)) return &known[i];
    Keys3 *keys = &known[count++ % 8];
    memcpy(keys->salt, salt, 8);
    rar3_key(password->utf16, password->utf16_size, salt, keys->key, keys->iv);
    return keys;
}

enum { VOLUME = 1, SOLID = 8, HIDDEN = 0x80, BEFORE = 1, AFTER = 2, ENCRYPTED = 4, LARGE = 0x100, SALT = 0x400, HAS_DATA = 0x8000 };

static void put16(uint8_t *p, unsigned v) { p[0] = (uint8_t)v, p[1] = (uint8_t)(v >> 8); }

static int add_header3(Source *s, uint8_t *header, size_t size) {
    put16(header + 5, (unsigned)size);
    put16(header, (unsigned)crc32(0, header + 2, (uInt)size - 2) & 0xffff);
    return add_memory(s, header, size);
}

static int finish3(Source *s, Member *m, int is_whole, const Password *password) {
    const uint8_t *h = m->header;
    unsigned flags = le16(h + 3), name_size = le16(h + 26);
    size_t name = flags & LARGE ? 40 : 32, salt = name + name_size, rest = salt + (flags & SALT ? 8 : 0);
    if (rest > m->header_size) return DAMAGED;
    uint64_t unpacked = le32(h + 11) | (flags & LARGE ? (uint64_t)le32(h + 36) << 32 : 0);
    int is_encrypted = (flags & ENCRYPTED) != 0;
    Secret *secret = add_secret(s);
    uint8_t *out = malloc(m->header_size + 8);
    if (!secret || !out) return free(out), MEMORY;
    secret->encrypted = (uint8_t)is_encrypted;
    Cipher cipher = {.bits = 128};
    if (is_encrypted && password->text) {
        if (!(flags & SALT) || h[24] < 29) return free(out), UNSUPPORTED;
        const Keys3 *keys = keys3(password, h + salt);
        memcpy(cipher.key, keys->key, 16);
        memcpy(cipher.iv, keys->iv, 16);
    }
    int64_t size = plain_size(m, is_encrypted && password->text, h[25] == 0x30, unpacked);
    memcpy(out, h, 32);
    if (s->is_list) flags &= ~(unsigned)16;
    put16(out + 3, (flags & ~(unsigned)(BEFORE | AFTER | ENCRYPTED | SALT)) | LARGE | HAS_DATA);
    put32(out + 7, (uint32_t)size);
    put32(out + 32, (uint32_t)((uint64_t)size >> 32));
    put32(out + 36, (uint32_t)(unpacked >> 32));
    memcpy(out + 40, h + name, name_size);
    memcpy(out + 40 + name_size, h + rest, m->header_size - rest);
    int error = add_header3(s, out, 40 + name_size + m->header_size - rest);
    if (!is_whole) s->next_is_missing = 1;
    return error ? error : add_data(s, m, is_encrypted && password->text ? &cipher : NULL, size);
}

static int read_volume3(Source *s, const Part *part, const Password *password, Member *m, int *has_main) {
    static uint8_t block[(1 << 16) + 32];
    int64_t at = part->start + 7, end = part->start + part->size;
    int is_hidden = 0;
    while (at < end) {
        const Keys3 *keys = NULL;
        if (is_hidden) {
            uint8_t salt[8];
            if (raw_read(s, at, salt, 8) != 8) return DAMAGED;
            at += 8;
            keys = keys3(password, salt);
        }
        int64_t got = raw_read(s, at, block, 512);
        if (got < 0) return IO;
        if (at + got > end) got = end - at;
        if (keys) {
            uint8_t next[16];
            if (got < 16) return DAMAGED;
            memcpy(next, block, 16);
            if (!aes_cbc_decrypt(keys->key, 128, keys->iv, next, 16)) return MEMORY;
            size_t whole = ((size_t)le16(next + 5) + 15) & ~(size_t)15;
            if ((int64_t)whole > got && raw_read(s, at, block, whole) != (int64_t)whole) return *has_main ? DAMAGED : WRONG_PASSWORD;
            if (!aes_cbc_decrypt(keys->key, 128, keys->iv, block, whole)) return MEMORY;
            got = (int64_t)whole;
        }
        // Older volumes may end without the last block
        if (got < 7) return OK;
        unsigned type = block[2], flags = le16(block + 3), size = le16(block + 5);
        int is_file = type == 0x74;
        int is_good = size >= (is_file ? 32 : 7);
        if (is_good && size > got) is_good = !keys && raw_read(s, at, block, size) == size;
        // The sum of a comment and of old signatures covers less than the block
        if (is_good && (is_file || type == 0x73 || keys)) is_good = (crc32(0, block + 2, (type == 0x73 ? 13 : size) - 2) & 0xffff) == le16(block);
        if (!is_good) return keys && !*has_main ? WRONG_PASSWORD : DAMAGED;
        at += keys ? got : size;
        uint64_t data = flags & HAS_DATA && size >= 11 ? le32(block + 7) : 0;
        if ((is_file || type == 0x7a) && flags & LARGE && size >= 40) data |= (uint64_t)le32(block + 32) << 32;
        if (data > INT64_MAX) return DAMAGED;
        int error = OK;
        if (type == 0x73) {
            is_hidden = (flags & HIDDEN) != 0;
            if (is_hidden && !password->text) return NEEDS_PASSWORD;
            if (!s->piece_count) {
                uint8_t *start = calloc(1, 20);
                if (!start) return MEMORY;
                memcpy(start, "Rar!\x1a\x07", 7);
                start[9] = 0x73;
                put16(start + 10, s->is_list ? 0 : flags & SOLID);
                put16(start + 12, 13);
                put16(start + 7, (unsigned)crc32(0, start + 9, 11) & 0xffff);
                error = add_memory(s, start, 20);
            }
            if (!is_hidden) *has_main = 1;
        } else {
            *has_main = 1;  // the first hidden header was good, and with it the password
            if (type == 0x7b) return s->next_is_missing = flags & 1, OK;
            if (is_file) {
                int is_orphan = flags & BEFORE && !m->is_open;
                if (!(flags & BEFORE) && m->is_open) error = finish3(s, m, 0, password), forget(m);
                if (!error && !is_orphan) {
                    m->is_open = 1;
                    error = keep_header(m, block, size);
                    if (!error) error = add_run(m, at, (int64_t)data);
                    if (!error && !(flags & AFTER)) error = finish3(s, m, 1, password), forget(m);
                }
            }
        }
        if (error) return error;
        if ((int64_t)data > end - at) return s->next_is_missing = 1, OK;
        at += (int64_t)data;
    }
    return OK;
}

int rar_layer(Source *s, const Password *password) {
    uint8_t start[8] = {0};
    Member member = {0};
    Trials trials = {0};
    int error = OK, has_main = 0;
    if (raw_read(s, 0, start, 8) < 8 || memcmp(start, SIGNATURE5, 6)) return OK;
    int is_new = !memcmp(start, SIGNATURE5, 8);
    if (!is_new && start[6]) return OK;
    const uint8_t *signature = is_new ? SIGNATURE5 : (const uint8_t *)"Rar!\x1a\x07";
    if (is_new) error = add_memory(s, SIGNATURE5, 8);
    for (size_t i = 0; i < s->part_count && !error; i++) {
        const Part *part = &s->parts[i];
        s->next_is_missing = 0;
        if (raw_read(s, part->start, start, 8) < 8 || memcmp(start, signature, is_new ? 8 : 7)) error = DAMAGED;
        else error = is_new ? read_volume5(s, part, password, &member, &trials, &has_main) : read_volume3(s, part, password, &member, &has_main);
    }
    int stop = error;
    if ((!error || error == DAMAGED) && member.is_open) {
        error = is_new ? finish5(s, &member, 0, password, &trials) : finish3(s, &member, 0, password);
        if (!stop) s->next_is_missing = 1;
    }
    forget(&member);
    if (stop == DAMAGED && (!error || error == DAMAGED) && s->secret_count) {
        s->is_broken = 1;
        error = OK;
    } else if (!error) {
        error = stop;
    }
    if (error) return error;
    if (trials.wrong && !trials.right) return WRONG_PASSWORD;
    s->secrets_of = ENTRIES;
    static const uint8_t end5[3] = {5, 0, 0};
    static uint8_t end3[7] = {0, 0, 0x7b, 0, 0x40, 0, 0};
    return is_new ? add_header5(s, end5, 3) : add_header3(s, end3, 7);
}
