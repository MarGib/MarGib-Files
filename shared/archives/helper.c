// Reads and makes archives for MarGib Files in a process of its own: a harmful archive can at most end this one. It gets
// open files and never creates any. What goes in and out is described in README.md.
#include "book.h"
#include "crypto.h"
#include "pack.h"
#include "source.h"
#include <archive.h>
#include <archive_blake2.h>
#include <archive_entry.h>
#include <errno.h>
#include <locale.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <zlib.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#else
#include <sys/resource.h>
#ifdef __APPLE__
#include <limits.h>
#include <sandbox.h>
#endif
#endif

enum { BLOCK = 1 << 18, MOST_ENTRIES = 1000000, MOST_NAMES = 1 << 28, MOST_MEMORY = 1 << 30 };

// Added to the bundled libarchive by libarchive.patch
int archive_read_entry_crc32(struct archive *, uint32_t *);
int64_t archive_read_entry_folder(struct archive *);
void archive_read_set_is_list(struct archive *, int);

// ── Messages ──

void die(void) { exit(1); }

void frame(char type, const void *head, size_t head_size, const void *body, size_t body_size) {
    uint8_t start[5] = {(uint8_t)type};
    put32(start + 1, (uint32_t)(head_size + body_size));
    if (fwrite(start, 1, 5, stdout) != 5 || fwrite(head, 1, head_size, stdout) != head_size || fwrite(body, 1, body_size, stdout) != body_size) die();
}

static void error_frame(int code, const char *text) {
    uint8_t number = (uint8_t)code;
    if (!text) text = "";
    frame('X', &number, 1, text, strlen(text));
    fflush(stdout);
}

void fail(int code) {
    error_frame(code, NULL);
    exit(1);
}

uint8_t *read_frame(char *type, size_t *size) {
    uint8_t start[5];
    if (fread(start, 1, 5, stdin) != 5) die();
    *type = (char)start[0];
    *size = le32(start + 1);
    uint8_t *body = *size < 1 << 26 ? malloc(*size + 1) : NULL;
    if (!body || fread(body, 1, *size, stdin) != *size) die();
    body[*size] = 0;
    return body;
}

// ── The password ──

int set_password(Password *password, const char *text) {
    const uint8_t *p = (const uint8_t *)text;
    password->text = text;
    while (*p && password->utf16_size + 4 <= sizeof password->utf16) {
        size_t size = to_utf16(&p, password->utf16 + password->utf16_size);
        if (!size) return 0;
        password->utf16_size += size;
    }
    return !*p;
}

static void cut_for_rar(Password *password, char *text) {
    size_t count = 0;
    char *p = text;
    for (; *p && count < 127; count++)
        do p++; while ((*p & 0xc0) == 0x80);
    *p = 0;
    if (password->utf16_size > 254) password->utf16_size = 254;
}

// ── Between the source and libarchive ──

static uint8_t block[BLOCK];
static int64_t told;

static la_ssize_t on_read(struct archive *a, void *data, const void **out) {
    Source *s = data;
    int64_t got = source_read(s, block, BLOCK), whole = s->pieces ? s->size : s->raw_size;
    *out = block;
    if (got < 0) {
        archive_set_error(a, errno ? errno : EIO, "The disk could not be read");
        return -1;
    }
    if (s->position < told || s->position - told >= 1 << 20) {
        uint8_t progress[16];
        put64(progress, (uint64_t)(told = s->position));
        put64(progress + 8, (uint64_t)whole);
        frame('P', progress, 16, "", 0);
        fflush(stdout);
    }
    return (la_ssize_t)got;
}

static la_int64_t on_seek(struct archive *a, void *data, la_int64_t to, int whence) {
    Source *s = data;
    int64_t whole = s->pieces ? s->size : s->raw_size;
    int64_t from = whence == SEEK_SET ? 0 : whence == SEEK_CUR ? s->position : whole;
    (void)a;
    if (to > 0 ? to > whole - from : to < -from) return ARCHIVE_FATAL;
    return s->position = from + to;
}

static la_int64_t on_skip(struct archive *a, void *data, la_int64_t by) {
    Source *s = data;
    int64_t left = (s->pieces ? s->size : s->raw_size) - s->position;
    (void)a;
    if (by > left) by = left > 0 ? left : 0;
    s->position += by;
    return by;
}

static struct archive *open_archive(Source *s, const Password *password) {
    struct archive *a = archive_read_new();
    if (!a) return NULL;
    // Only what is needed: more formats would mean more ways to break in, and a list of numbers in a .gz file was
    // once taken for an archive of 400 000 files
    archive_read_support_format_7zip(a);
    archive_read_support_format_zip_seekable(a);
    archive_read_support_format_rar(a);
    archive_read_support_format_rar5(a);
    archive_read_support_format_tar(a);
    archive_read_support_format_iso9660(a);
    archive_read_support_format_cab(a);
    archive_read_support_format_lha(a);
    archive_read_support_format_cpio(a);
    archive_read_support_format_ar(a);
    archive_read_support_format_raw(a);
    archive_read_support_filter_gzip(a);
    archive_read_support_filter_bzip2(a);
    archive_read_support_filter_xz(a);
    archive_read_support_filter_lzma(a);
    archive_read_support_filter_lzip(a);
    archive_read_support_filter_zstd(a);
    archive_read_support_filter_compress(a);
    if (password->text && *password->text) archive_read_add_passphrase(a, password->text);
    archive_read_set_is_list(a, s->is_list);
    s->position = told = 0;
    archive_read_set_read_callback(a, on_read);
    archive_read_set_seek_callback(a, on_seek);
    archive_read_set_skip_callback(a, on_skip);
    archive_read_set_callback_data(a, s);
    archive_read_open1(a);
    return a;
}

static const char *format_name(struct archive *a) {
    switch (archive_format(a) & ARCHIVE_FORMAT_BASE_MASK) {
    case ARCHIVE_FORMAT_7ZIP: return "7z";
    case ARCHIVE_FORMAT_ZIP: return "zip";
    case ARCHIVE_FORMAT_RAR:
    case ARCHIVE_FORMAT_RAR_V5: return "rar";
    case ARCHIVE_FORMAT_TAR: return "tar";
    case ARCHIVE_FORMAT_ISO9660: return "iso";
    case ARCHIVE_FORMAT_CAB: return "cab";
    case ARCHIVE_FORMAT_LHA: return "lha";
    case ARCHIVE_FORMAT_CPIO: return "cpio";
    case ARCHIVE_FORMAT_AR: return "ar";
    default: return "raw";
    }
}

// The words of libarchive are the only place where it tells these cases from damage
static int code_of(struct archive *a) {
    const char *text = archive_error_string(a);
    int number = archive_errno(a);
    if (!text) text = "";
    if (number == ENOMEM || strstr(text, "allocate") || strstr(text, "out of memory")) return MEMORY;
    if (strstr(text, "Unrecognized archive format")) return NOT_AN_ARCHIVE;
    if (strstr(text, "Passphrase required") || strstr(text, "ncryption support unavailable") || strstr(text, "is encrypted")) return NEEDS_PASSWORD;
    if (strstr(text, "Incorrect passphrase")) return WRONG_PASSWORD;
    if (strstr(text, "nsupported") || strstr(text, "No support for") || strstr(text, "Unknown codec") || strstr(text, "support unavailable") || strstr(text, "not supported")) return UNSUPPORTED;
    if (number == EIO || strstr(text, "could not be read")) return IO;
    return DAMAGED;
}

// ── Entries ──

typedef struct {
    Source source;
    Password password;
    uint32_t *wanted;
    size_t wanted_count;
    int command;       // 'l'ist, 'r'ead, 't'est, 'b'ook or 'c'over
    int password_works;  // something encrypted with it was read and its sum was right
} Task;

enum { FILE_ENTRY, FOLDER_ENTRY, LINK_ENTRY, COPY_ENTRY, OTHER_ENTRY };
enum { IS_ENCRYPTED = 1, HAS_SIZE = 2, HAS_TIME = 4, HAS_CRC = 8 };

static int describe(struct archive *a, struct archive_entry *e, uint32_t number, const Secret *secret, size_t *names) {
    uint8_t head[40] = {0};
    const char *name = archive_entry_pathname(e), *copy = archive_entry_hardlink(e), *link = copy ? copy : archive_entry_symlink(e);
    unsigned type = archive_entry_filetype(e);
    uint32_t crc = 0;
    if (!name) name = archive_entry_pathname_utf8(e);
    if (!name) name = "";
    if (!link) link = "";
    int kind = copy ? COPY_ENTRY : type == AE_IFDIR ? FOLDER_ENTRY : type == AE_IFLNK ? LINK_ENTRY : type == AE_IFREG || !type ? FILE_ENTRY : OTHER_ENTRY;
    int flags = (secret ? secret->encrypted : archive_entry_is_encrypted(e)) ? IS_ENCRYPTED : 0;
    if (archive_entry_size_is_set(e)) flags |= HAS_SIZE;
    if (archive_entry_mtime_is_set(e)) flags |= HAS_TIME;
    if (archive_read_entry_crc32(a, &crc)) flags |= HAS_CRC;
    size_t name_size = strlen(name), link_size = strlen(link);
    put32(head, number);
    head[4] = (uint8_t)kind;
    head[5] = (uint8_t)flags;
    head[6] = (uint8_t)archive_entry_perm(e);
    head[7] = (uint8_t)(archive_entry_perm(e) >> 8);
    put64(head + 8, (uint64_t)archive_entry_size(e));
    put64(head + 16, (uint64_t)archive_entry_mtime(e));
    put32(head + 24, (uint32_t)archive_entry_mtime_nsec(e));
    put32(head + 28, crc);
    put32(head + 32, (uint32_t)name_size);
    put32(head + 36, (uint32_t)link_size);
    *names += name_size + link_size;
    if (name_size + link_size > MOST_NAMES || *names > MOST_NAMES) return 0;
    uint8_t start[5] = {'E'};
    put32(start + 1, (uint32_t)(sizeof head + name_size + link_size));
    if (fwrite(start, 1, 5, stdout) != 5 || fwrite(head, 1, sizeof head, stdout) != sizeof head) die();
    if (fwrite(name, 1, name_size, stdout) != name_size || fwrite(link, 1, link_size, stdout) != link_size) die();
    return 1;
}

static void end_entry(uint32_t number, int code, const char *text) {
    uint8_t head[5];
    put32(head, number);
    head[4] = (uint8_t)code;
    if (!text) text = "";
    frame('Z', head, 5, text, strlen(text));
}

static void give(const uint8_t *bytes, size_t size, int is_test) {
    // No frame may be longer than its reader expects
    for (size_t part; size && !is_test; bytes += part, size -= part) frame('D', "", 0, bytes, part = size < BLOCK ? size : BLOCK);
}

static int has_macs(const Secret *secret, uint32_t crc, blake2sp_state *blake) {
    uint8_t mac[32], raw[32];
    if (secret->has_crc_mac) {
        uint32_t folded = 0;
        put32(raw, crc);
        if (!hmac_sha256(secret->mac_key, 32, raw, 4, mac)) return 0;
        for (int i = 0; i < 32; i++) folded ^= (uint32_t)mac[i] << 8 * (i & 3);
        if (folded != secret->crc_mac) return 0;
    }
    if (secret->has_blake_mac) {
        blake2sp_final(blake, raw, 32);
        if (!hmac_sha256(secret->mac_key, 32, raw, 32, mac) || memcmp(mac, secret->blake_mac, 32)) return 0;
    }
    return 1;
}

// Gives the content of the entry and checks it. Returns 0 when nothing more can be read from the archive.
static int read_content(Task *task, struct archive *a, struct archive_entry *e, uint32_t number, const Secret *secret) {
    static const uint8_t zeros[1 << 16];
    int is_test = task->command == 't', format = archive_format(a) & ARCHIVE_FORMAT_BASE_MASK, is_rar = format == ARCHIVE_FORMAT_RAR || format == ARCHIVE_FORMAT_RAR_V5;
    int is_encrypted = secret ? secret->encrypted : archive_entry_is_encrypted(e);
    int knows_size = archive_entry_size_is_set(e) && archive_entry_filetype(e) == AE_IFREG && !archive_entry_hardlink(e);
    uint32_t crc = 0, expected = 0;
    // libarchive leaves out the sum of files that RAR only stored (issue 3685)
    int has_crc = is_rar && archive_read_entry_crc32(a, &expected);
    int needs_crc = has_crc || (secret && secret->has_crc_mac), needs_blake = secret && secret->has_blake_mac;
    int64_t size = archive_entry_size(e), done = 0, at;
    const void *data;
    size_t count;
    int result, code = OK;
    blake2sp_state blake;
    if (secret && secret->wrong_password) return end_entry(number, WRONG_PASSWORD, NULL), 1;
    if (is_encrypted && !task->password.text) return end_entry(number, NEEDS_PASSWORD, NULL), 1;
    if (needs_blake) blake2sp_init(&blake, 32);
    while ((result = archive_read_data_block(a, &data, &count, &at)) == ARCHIVE_OK || result == ARCHIVE_WARN) {
        if (!count) continue;
        // More than was promised is a trick, and holes are written as zeros
        if (at < done || (knows_size && (at > size || (int64_t)count > size - at))) {
            code = DAMAGED;
            break;
        }
        while (done < at) {
            size_t hole = at - done < (int64_t)sizeof zeros ? (size_t)(at - done) : sizeof zeros;
            if (needs_crc) crc = (uint32_t)crc32(crc, zeros, (uInt)hole);
            give(zeros, hole, is_test);
            done += (int64_t)hole;
        }
        if (needs_crc) crc = (uint32_t)crc32_z(crc, data, count);
        if (needs_blake) blake2sp_update(&blake, data, count);
        give(data, count, is_test);
        done += (int64_t)count;
        // For 7z a wrong sum is only a warning
        if (result == ARCHIVE_WARN) {
            code = DAMAGED;
            break;
        }
        // What was encrypted ends with some filling, which the reader would take for more data
        if (secret && secret->encrypted && is_rar && done == size) {
            result = ARCHIVE_EOF;
            break;
        }
    }
    const char *text = NULL;
    if (!code && result != ARCHIVE_EOF) code = code_of(a), text = archive_error_string(a);
    // A sparse file may end with a hole
    while (!code && knows_size && done < size && format == ARCHIVE_FORMAT_TAR && archive_entry_sparse_count(e)) {
        size_t hole = size - done < (int64_t)sizeof zeros ? (size_t)(size - done) : sizeof zeros;
        give(zeros, hole, is_test);
        done += (int64_t)hole;
    }
    if (!code && knows_size && done != size) code = DAMAGED;
    if (!code && has_crc && crc != expected) code = DAMAGED;
    if (!code && secret && !has_macs(secret, crc, &blake)) code = DAMAGED;
    if (is_encrypted && !code && done) task->password_works = 1;
    // Only RAR 5 says that a password is wrong; elsewhere it looks like damage
    if (is_encrypted && code == DAMAGED && !task->password_works && !(secret && (secret->has_crc_mac || secret->has_blake_mac))) code = WRONG_PASSWORD;
    end_entry(number, code, text);
    return result != ARCHIVE_FATAL;
}

#ifdef _WIN32
// No other process, and not more memory than on Linux
static void limit_memory(void) {
    JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {.BasicLimitInformation = {.LimitFlags = JOB_OBJECT_LIMIT_PROCESS_MEMORY | JOB_OBJECT_LIMIT_ACTIVE_PROCESS, .ActiveProcessLimit = 1},
                                                   .ProcessMemoryLimit = MOST_MEMORY};
    HANDLE job = CreateJobObjectW(NULL, NULL);
    if (job && SetInformationJobObject(job, JobObjectExtendedLimitInformation, &limits, sizeof limits)) AssignProcessToJobObject(job, GetCurrentProcess());
}

// From here on the system lets the process change nothing that belongs to the user. What is open stays open.
static void give_up_writing(void) {
    SID low = {SID_REVISION, 1, SECURITY_MANDATORY_LABEL_AUTHORITY, {SECURITY_MANDATORY_LOW_RID}};
    TOKEN_MANDATORY_LABEL label = {{&low, SE_GROUP_INTEGRITY}};
    HANDLE token;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_ADJUST_DEFAULT, &token)) return;
    SetTokenInformation(token, TokenIntegrityLevel, &label, sizeof label + sizeof low);
    CloseHandle(token);
}
#endif

// Everything is open by now. From here on nothing can be opened or made.
static void close_doors(void) {
#ifdef _WIN32
    give_up_writing();
#else
    // Also the rules of the local time, in which ZIP writes
    tzset();
    struct rlimit none = {0, 0};
    setrlimit(RLIMIT_NOFILE, &none);
#ifdef __APPLE__
    // Nothing but computing: no files, no network, no other program. What is open stays open. 0: the rules themselves
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    char *words;
    if (sandbox_init("(version 1)(deny default)", 0, &words)) sandbox_free_error(words);
#pragma clang diagnostic pop
#endif
#endif
}

static int run(Task *task) {
    Source *s = &task->source;
    s->is_list = task->command == 'l';
    int error = rar_layer(s, &task->password);
    if (!error) error = seven_layer(s, &task->password);
    if (error) return error_frame(error, NULL), 1;
    close_doors();
    struct archive *a = open_archive(s, &task->password);
    if (!a) return error_frame(MEMORY, NULL), 1;
    struct archive_entry *e;
    uint32_t number = 0;
    size_t next = 0, names = 0;
    int result, is_all = task->command != 'r' || !task->wanted, is_first = 1;
    while ((result = archive_read_next_header(a, &e)) >= ARCHIVE_WARN && result != ARCHIVE_EOF) {
        if (is_first) {
            const char *format = format_name(a), *filter = archive_filter_name(a, 0);
            if (!strcmp(format, "raw") && archive_filter_code(a, 0) == ARCHIVE_FILTER_NONE) return error_frame(NOT_AN_ARCHIVE, NULL), 1;
            uint8_t flags = (uint8_t)(s->next_is_missing != 0);
            char text[64];
            int size = snprintf(text, sizeof text, "%s%c%s", format, 0, filter ? filter : "none");
            frame('A', &flags, 1, text, (size_t)size);
            is_first = 0;
        }
        if (number >= MOST_ENTRIES) return error_frame(TOO_MANY, NULL), 1;
        int64_t of = s->secrets_of == ENTRIES ? (int64_t)number : s->secrets_of == FOLDERS ? archive_read_entry_folder(a) : -1;
        const Secret *secret = of >= 0 && (uint64_t)of < s->secret_count ? &s->secrets[of] : NULL;
        int is_wanted = is_all || (next < task->wanted_count && task->wanted[next] == number);
        if (is_wanted && !describe(a, e, number, secret, &names)) return error_frame(TOO_MANY, NULL), 1;
        int has_content = archive_entry_filetype(e) == AE_IFREG || !archive_entry_filetype(e);
        if (is_wanted && task->command != 'l' && !has_content) end_entry(number, OK, NULL);
        if (is_wanted && task->command != 'l' && has_content && !read_content(task, a, e, number, secret)) return error_frame(code_of(a), archive_error_string(a)), 1;
        number++;
        if (!is_all && is_wanted && ++next == task->wanted_count) break;
    }
    if (result == ARCHIVE_FATAL || result == ARCHIVE_FAILED) {
        int code = code_of(a);
        if (code != MEMORY && is_first && archive_read_has_encrypted_entries(a) > 0) code = task->password.text ? WRONG_PASSWORD : NEEDS_PASSWORD;
        return error_frame(code, archive_error_string(a)), 1;
    }
    if (s->is_broken && (is_all || next < task->wanted_count)) return error_frame(DAMAGED, NULL), 1;
    if (is_first) {
        uint8_t flags = 0;
        const char *format = format_name(a);
        frame('A', &flags, 1, format, strlen(format) + 1);
    }
    uint8_t count[4];
    put32(count, number);
    frame('Q', count, 4, "", 0);
    return fflush(stdout) != 0;
}

int main(int count, char **arguments) {
    static Task task;
    char *password = NULL;
    size_t size;
    char type;
    if (count != 2 || !strchr("lrtpbc", *arguments[1])) return fputs("This program belongs to MarGib Files.\n", stderr), 2;
    task.command = *arguments[1];
#ifdef _WIN32
    _setmode(0, _O_BINARY);
    _setmode(1, _O_BINARY);
    setlocale(LC_CTYPE, ".UTF-8");
    if (task.command == 'p') return pack();
    limit_memory();
#else
    // Names are converted to the character set of the process
    if (!setlocale(LC_CTYPE, "C.UTF-8") && !setlocale(LC_CTYPE, "UTF-8")) setlocale(LC_CTYPE, "en_US.UTF-8");
    struct rlimit nothing = {0, 0}, files;
    setrlimit(RLIMIT_CORE, &nothing);
    if (task.command == 'p') return pack();
    setrlimit(RLIMIT_FSIZE, &nothing);
    // An archive may have more parts than a program usually opens files
#ifdef __APPLE__
    // A Mac says "without a limit" and then refuses that
    enum { MOST_FILES = OPEN_MAX };
    if (!getrlimit(RLIMIT_NOFILE, &files)) files.rlim_cur = files.rlim_max < MOST_FILES ? files.rlim_max : MOST_FILES, setrlimit(RLIMIT_NOFILE, &files);
#else
    if (!getrlimit(RLIMIT_NOFILE, &files)) files.rlim_cur = files.rlim_max, setrlimit(RLIMIT_NOFILE, &files);
#endif
#ifndef NO_MEMORY_LIMIT
    struct rlimit memory = {MOST_MEMORY, MOST_MEMORY};
    setrlimit(RLIMIT_AS, &memory);
#endif
#endif
    static char out[1 << 16];
    setvbuf(stdout, out, _IOFBF, sizeof out);
    for (;;) {
        uint8_t *body = read_frame(&type, &size);
        if (type == 'F') {
            errno = 0;
            int error = source_add_part(&task.source, (const char *)body);
            if (error) return error_frame(error, strerror(errno)), 1;
        } else if (type == 'P' && size) {
            password = (char *)body;
            if (!set_password(&task.password, password)) return error_frame(WRONG_PASSWORD, NULL), 1;
        } else if (type == 'N') {
            task.wanted_count = size / 4;
            task.wanted = malloc(size + 4);
            if (!task.wanted) return error_frame(MEMORY, NULL), 1;
            for (size_t i = 0; i < task.wanted_count; i++) task.wanted[i] = le32(body + 4 * i);
        } else if (type == 'G') {
            break;
        }
        if (type != 'P') free(body);
    }
    uint8_t start[4] = {0};
    if (password && raw_read(&task.source, 0, start, 4) == 4 && !memcmp(start, "Rar!", 4)) cut_for_rar(&task.password, password);
    if (task.wanted && !task.wanted_count) return error_frame(OK, NULL), 0;
    if (task.command == 'b' || task.command == 'c') {
        if (task.source.part_count != 1) return error_frame(NOT_AN_ARCHIVE, NULL), 1;
        close_doors();
        return book(&task.source, task.command == 'c', task.wanted, task.wanted_count) || fflush(stdout);
    }
    return run(&task);
}
