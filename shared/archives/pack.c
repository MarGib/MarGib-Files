// Makes ZIP and TAR with libarchive, and 7z with seven-pack.c.
#include "pack.h"
#include "source.h"
#include <archive.h>
#include <archive_entry.h>
#include <errno.h>
#include <lzma.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#define write _write
#else
#include <unistd.h>
#endif

// Added to the bundled libarchive by libarchive.patch
void archive_write_zip_set_ready(struct archive *);
void archive_write_zip_set_sums(struct archive *, uint32_t, int64_t);

enum { ZIP, SEVEN, TAR_GZIP, TAR_XZ, TAR_ZSTD };

static struct archive *a;  // for all but 7z
static int format = -1;
static int64_t left;  // of the file that is coming

int put_out(const void *bytes, size_t size) {
    for (const char *p = bytes; size;) {
        // A Mac takes at most 2 GB at once
        long done = (long)write(1, p, (unsigned)(size < 1 << 30 ? size : 1 << 30));
        if (done < 0 && errno == EINTR) continue;
        if (done <= 0) return 0;
        p += done;
        size -= (size_t)done;
    }
    return 1;
}

uint32_t lzma_strength(int strength, uint32_t *threads) {
    static const uint32_t levels[] = {1, 6, 9};
    uint64_t most = lzma_physmem() / 4, one;
    lzma_mt options = {.threads = 1, .preset = levels[strength], .check = LZMA_CHECK_CRC32};
    if (most < 1 << 28) most = 1 << 28;
    while ((one = lzma_stream_encoder_mt_memusage(&options)) > most && options.preset > 1) options.preset--;
    uint64_t room = one ? most / one : 1;
    *threads = lzma_cputhreads();
    if (*threads > room) *threads = (uint32_t)room;
    if (!*threads) *threads = 1;
    return options.preset;
}

static la_ssize_t on_write(struct archive *of, void *data, const void *bytes, size_t size) {
    (void)data;
    if (put_out(bytes, size)) return (la_ssize_t)size;
    archive_set_error(of, errno, "%s", strerror(errno));
    return -1;
}

// ── ZIP and GZIP: libarchive makes everything but the compressed data ──

static int to_zip(const Squeezed *piece) {
    struct archive_entry *e = piece->owner;
    int is_file = archive_entry_filetype(e) == AE_IFREG;
    if (piece->is_first) {
        if (piece->is_stored) archive_write_zip_set_compression_store(a);
        else archive_write_zip_set_compression_deflate(a);
        if (archive_write_header(a, e) < ARCHIVE_WARN) return 0;
    }
    if (piece->size && is_file && archive_write_data(a, piece->bytes, piece->size) != (la_ssize_t)piece->size) return 0;
    if (!piece->is_last) return 1;
    if (is_file) archive_write_zip_set_sums(a, piece->crc, (int64_t)piece->raw);
    archive_entry_free(e);
    return archive_write_finish_entry(a) >= ARCHIVE_WARN;
}

static int to_gzip(const Squeezed *piece) {
    static const uint8_t head[] = {0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 3};
    uint8_t sums[8];
    put32(sums, piece->crc);
    put32(sums + 4, (uint32_t)piece->raw);
    return (!piece->is_first || put_out(head, sizeof head)) && put_out(piece->bytes, piece->size) && (!piece->is_last || put_out(sums, sizeof sums));
}

static la_ssize_t on_gzip(struct archive *of, void *data, const void *bytes, size_t size) {
    (void)data;
    if (deflate_data(bytes, size)) return (la_ssize_t)size;
    archive_set_error(of, errno, "%s", strerror(errno));
    return -1;
}

static void start(int strength, const char *password) {
    static const int zlib[] = {1, 6, 9}, zstd[] = {1, 3, 19};
    a = archive_write_new();
    char options[200];
    uint32_t threads, level = lzma_strength(strength, &threads);
    int error = a ? ARCHIVE_OK : ARCHIVE_FATAL;
    if (error) die();
    if (format == ZIP) {
        error |= archive_write_set_format_zip(a);
        snprintf(options, sizeof options, "zip:hdrcharset=UTF-8,zip:compression-level=%d%s", zlib[strength], password ? ",zip:encryption=aes256" : "");
        if (password) error |= archive_write_set_passphrase(a, password);
        archive_write_zip_set_ready(a);
        deflate_start(zlib[strength], lzma_cputhreads(), to_zip);
    } else {
        error |= archive_write_set_format_pax_restricted(a);
        if (format == TAR_GZIP) {
            *options = 0;
            deflate_start(zlib[strength], lzma_cputhreads(), to_gzip);
            deflate_begin(NULL, 0);
        } else if (format == TAR_XZ) {
            error |= archive_write_add_filter_xz(a);
            snprintf(options, sizeof options, "xz:compression-level=%u,xz:threads=%u", level, threads);
        } else {
            error |= archive_write_add_filter_zstd(a);
            if (strength != STRONG) threads = lzma_cputhreads();
            snprintf(options, sizeof options, "zstd:compression-level=%d,zstd:threads=%u", zstd[strength], threads);
        }
    }
    if (*options) error |= archive_write_set_options(a, options);
    archive_write_set_bytes_per_block(a, 1 << 18);
    archive_write_set_bytes_in_last_block(a, 1);
    if (!error) error = archive_write_open(a, NULL, NULL, format == TAR_GZIP ? on_gzip : on_write, NULL);
    if (error != ARCHIVE_OK) {
        fprintf(stderr, "%s", archive_error_string(a) ? archive_error_string(a) : "The options are refused");
        die();
    }
}

static struct archive_entry *entry_of(const Item *item) {
    struct archive_entry *e = archive_entry_new();
    if (!e) die();
    // A name that is not UTF-8 goes in as it is
    if (!archive_entry_update_pathname_utf8(e, item->name)) archive_entry_set_pathname(e, item->name);
    if (item->kind == IS_LINK && !archive_entry_update_symlink_utf8(e, item->target)) archive_entry_set_symlink(e, item->target);
    archive_entry_set_filetype(e, item->kind == IS_FILE ? AE_IFREG : item->kind == IS_FOLDER ? AE_IFDIR : AE_IFLNK);
    archive_entry_set_perm(e, item->mode);
    archive_entry_set_size(e, item->kind == IS_FILE ? item->size : 0);
    archive_entry_set_mtime(e, item->time, (long)item->nanoseconds);
    return e;
}

// ── All formats ──

static int put_data(const void *bytes, size_t size) {
    if ((int64_t)size > left) die();
    left -= (int64_t)size;
    if (format == SEVEN) return !seven_data(bytes, size);
    if (format != ZIP) return archive_write_data(a, bytes, size) == (la_ssize_t)size;
    return deflate_data(bytes, size) && (left || deflate_end());
}

static int put_item(const Item *item) {
    if (left) die();
    left = item->kind == IS_FILE ? item->size : 0;
    if (format == SEVEN) return !seven_item(item);
    struct archive_entry *e = entry_of(item);
    if (format == ZIP) {
        deflate_begin(e, item->is_packed || !left);
        return left || deflate_end();
    }
    int result = archive_write_header(a, e);
    archive_entry_free(e);
    return result >= ARCHIVE_WARN;
}

static int put_end(void) {
    if (left) die();
    if (format == SEVEN) return !seven_end();
    if (format == ZIP && !deflate_finish()) return 0;
    return archive_write_close(a) == ARCHIVE_OK && (format != TAR_GZIP || (deflate_end() && deflate_finish()));
}

// The number is that of the system when it has one, so that the program can say it in the language of the user
static int failed(void) {
    int number = a ? archive_errno(a) : errno;
    const char *text = a ? archive_error_string(a) : NULL;
    fputs(text ? text : strerror(number), stderr);
    return number > 1 && number < 126 ? number : 1;
}

int pack(void) {
    char type, *password = NULL;
    size_t size;
#ifdef _WIN32
    _setmode(0, _O_BINARY);
    _setmode(1, _O_BINARY);
#endif
    for (;;) {
        uint8_t *body = read_frame(&type, &size);
        if (type == 'P' && size) {
            password = (char *)body;
            continue;
        }
        if (type == 'O') {
            if (size != 2 || body[0] > TAR_ZSTD || body[1] > STRONG) die();
            format = body[0];
            if (format != SEVEN) start(body[1], password);
            else if (seven_start(body[1], password)) return failed();
        } else if (type == 'E' && size >= 40 && format >= 0) {
            size_t name = le32(body + 32), link = le32(body + 36);
            if (name > size - 40 || link != size - 40 - name) die();
            // The name moves back by one byte, so that both end with a zero
            memmove(body + 39, body + 40, name);
            body[39 + name] = 0;
            Item item = {(char *)body + 39, (char *)body + 40 + name, (int64_t)le64(body + 8), (int64_t)le64(body + 16), le32(body + 24), le16(body + 6), body[4], body[5] & 16};
            if (item.kind > IS_LINK || item.size < 0) die();
            if (!put_item(&item)) return failed();
        } else if (type == 'D' && format >= 0) {
            if (!put_data(body, size)) return failed();
        } else if (type == 'Q' && format >= 0) {
            if (!put_end()) return failed();
            return 0;
        } else {
            die();
        }
        free(body);
    }
}
