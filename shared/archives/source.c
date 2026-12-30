#ifndef _WIN32
#define _FILE_OFFSET_BITS 64
#endif
#include "source.h"
#include "crypto.h"
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#ifdef _WIN32
#include <io.h>
#include <stdio.h>
#include <windows.h>
#else
#include <unistd.h>
#endif

void *grown(void *list, size_t count, size_t *room, size_t item) {
    if (count < *room) return list;
    size_t more = *room ? *room * 2 : 16;
    void *bigger = more > SIZE_MAX / item ? NULL : realloc(list, more * item);
    if (bigger) *room = more;
    return bigger;
}

#ifdef _WIN32
static int open_file(const char *path) {
    int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, path, -1, NULL, 0);
    wchar_t *wide = length > 0 ? malloc((size_t)length * sizeof *wide) : NULL;
    if (!wide) return -1;
    MultiByteToWideChar(CP_UTF8, 0, path, -1, wide, length);
    int fd = _wopen(wide, _O_RDONLY | _O_BINARY | _O_NOINHERIT);
    free(wide);
    return fd;
}
static int64_t size_of(int fd) { return _filelengthi64(fd); }
static int64_t read_at(int fd, void *to, size_t size, int64_t at) {
    return _lseeki64(fd, at, SEEK_SET) < 0 ? -1 : _read(fd, to, (unsigned)(size > 1 << 30 ? 1 << 30 : size));
}
#else
static int open_file(const char *path) { return open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK); }
static int64_t size_of(int fd) {
    struct stat info;
    if (fstat(fd, &info)) return -1;
    if (!S_ISREG(info.st_mode)) return errno = S_ISDIR(info.st_mode) ? EISDIR : EINVAL, -1;
    return info.st_size;
}
static int64_t read_at(int fd, void *to, size_t size, int64_t at) { return pread(fd, to, size, at); }
#endif

int source_add_part(Source *s, const char *path) {
    Part *more = realloc(s->parts, (s->part_count + 1) * sizeof *more);
    if (!more) return MEMORY;
    s->parts = more;
    int fd = open_file(path);
    int64_t size = fd < 0 ? -1 : size_of(fd);
    if (size < 0) return IO;
#ifdef POSIX_FADV_SEQUENTIAL
    posix_fadvise(fd, 0, 0, POSIX_FADV_SEQUENTIAL);
#endif
    more[s->part_count++] = (Part){fd, s->raw_size, size};
    s->raw_size += size;
    return OK;
}

int64_t raw_read(const Source *s, int64_t at, void *to, size_t size) {
    if (at < 0 || at >= s->raw_size) return 0;
    size_t low = 0, high = s->part_count, done = 0;
    while (high - low > 1) {
        size_t middle = (low + high) / 2;
        if (s->parts[middle].start <= at) low = middle; else high = middle;
    }
    while (done < size && low < s->part_count) {
        const Part *part = &s->parts[low];
        int64_t inside = at + (int64_t)done - part->start;
        if (inside >= part->size) {
            low++;
            continue;
        }
        size_t want = size - done;
        if ((int64_t)want > part->size - inside) want = (size_t)(part->size - inside);
        int64_t got = read_at(part->fd, (uint8_t *)to + done, want, inside);
        if (got < 0 && errno == EINTR) continue;
        if (got < 0) return -1;
        if (!got) break;  // it was shortened meanwhile
        done += (size_t)got;
    }
    return (int64_t)done;
}

static int64_t encrypted_read(const Source *s, const Cipher *c, int64_t at, uint8_t *to, size_t size) {
    size_t done = 0;
    for (size_t i = 0; i < c->count && done < size; i++) {
        const Run *run = &c->runs[i];
        if (at >= run->size) {
            at -= run->size;
            continue;
        }
        size_t want = size - done;
        if ((int64_t)want > run->size - at) want = (size_t)(run->size - at);
        int64_t got = raw_read(s, run->at + at, to + done, want);
        if (got < 0) return -1;
        done += (size_t)got;
        if ((size_t)got < want) break;
        at = 0;
    }
    return (int64_t)done;
}

static int64_t plain_read(const Source *s, const Cipher *c, int64_t at, uint8_t *to, size_t size) {
    static uint8_t buffer[(1 << 16) + 32];
    int64_t first = at & ~(int64_t)15;
    size_t skip = (size_t)(at - first), want = (size + skip + 15) & ~(size_t)15;
    if (want > 1 << 16) want = 1 << 16;
    // The block before is needed to undo the chain
    int64_t got = first ? encrypted_read(s, c, first - 16, buffer, want + 16) : encrypted_read(s, c, 0, buffer + 16, want);
    if (got < 0) return -1;
    if (!first) memcpy(buffer, c->iv, 16);
    else if ((got -= 16) <= 0) return 0;
    size_t whole = (size_t)got & ~(size_t)15;
    if (whole <= skip) return 0;
    if (!aes_cbc_decrypt(c->key, c->bits, buffer, buffer + 16, whole)) return -1;
    size_t give = whole - skip < size ? whole - skip : size;
    memcpy(to, buffer + 16 + skip, give);
    return (int64_t)give;
}

int64_t source_read(Source *s, void *to, size_t size) {
    if (!s->pieces) {
        int64_t got = raw_read(s, s->position, to, size);
        if (got > 0) s->position += got;
        return got;
    }
    size_t low = 0, high = s->piece_count, done = 0;
    while (high - low > 1) {
        size_t middle = (low + high) / 2;
        if (s->pieces[middle].start <= s->position) low = middle; else high = middle;
    }
    while (done < size && low < s->piece_count) {
        const Piece *piece = &s->pieces[low];
        int64_t inside = s->position - piece->start;
        if (inside >= piece->size) {
            low++;
            continue;
        }
        size_t want = size - done;
        if ((int64_t)want > piece->size - inside) want = (size_t)(piece->size - inside);
        uint8_t *place = (uint8_t *)to + done;
        int64_t got = (int64_t)want;
        if (piece->memory) memcpy(place, piece->memory + inside, want);
        else if (piece->cipher) got = plain_read(s, piece->cipher, piece->at + inside, place, want);
        else got = raw_read(s, piece->at + inside, place, want);
        if (got < 0) return -1;
        if (!got) break;
        done += (size_t)got;
        s->position += got;
    }
    return (int64_t)done;
}

static int add_piece(Source *s, Piece piece) {
    if (piece.size < 0 || piece.size > INT64_MAX - s->size) return DAMAGED;
    Piece *more = grown(s->pieces, s->piece_count, &s->piece_room, sizeof piece);
    if (!more) return MEMORY;
    s->pieces = more;
    piece.start = s->size;
    s->size += piece.size;
    more[s->piece_count++] = piece;
    return OK;
}

int add_memory(Source *s, const uint8_t *bytes, size_t size) { return bytes ? add_piece(s, (Piece){.size = (int64_t)size, .memory = bytes}) : MEMORY; }
int add_raw(Source *s, int64_t at, int64_t size) { return add_piece(s, (Piece){.size = size, .at = at}); }
int add_cipher(Source *s, const Cipher *cipher, int64_t size) { return add_piece(s, (Piece){.size = size, .cipher = cipher}); }

Secret *add_secret(Source *s) {
    Secret *more = grown(s->secrets, s->secret_count, &s->secret_room, sizeof *more);
    if (!more) return NULL;
    s->secrets = more;
    memset(&more[s->secret_count], 0, sizeof *more);
    return &more[s->secret_count++];
}

size_t to_utf16(const uint8_t **text, uint8_t to[4]) {
    const uint8_t *p = *text;
    int more = *p < 0x80 ? 0 : *p >> 5 == 6 ? 1 : *p >> 4 == 14 ? 2 : *p >> 3 == 30 ? 3 : -1;
    if (more < 0) return 0;
    uint32_t c = more ? *p & (0x3f >> more) : *p;
    for (p++; more; more--, p++) {
        if ((*p & 0xc0) != 0x80) return 0;
        c = c << 6 | (*p & 0x3f);
    }
    *text = p;
    put32(to, c > 0xffff ? (0xd800 + ((c - 0x10000) >> 10)) | (0xdc00 + ((c - 0x10000) & 0x3ff)) << 16 : c);
    return c > 0xffff ? 4 : 2;
}
