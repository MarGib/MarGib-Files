// Where the bytes of an archive come from: the parts on disk, or what the layer of passwords made of them.
#ifndef SOURCE_H
#define SOURCE_H
#include <stddef.h>
#include <stdint.h>

// What the program is told when something goes wrong. The numbers are part of the protocol, see README.md.
enum { OK = 0, NOT_AN_ARCHIVE = 1, DAMAGED = 2, NEEDS_PASSWORD = 3, WRONG_PASSWORD = 4, UNSUPPORTED = 5, IO = 6, MEMORY = 7, TOO_MANY = 8 };

typedef struct {
    int fd;
    int64_t start, size;
} Part;

// A run of bytes in the parts
typedef struct {
    int64_t at, size;
} Run;

// Data encrypted as one chain of blocks, even when it is cut between parts
typedef struct {
    uint8_t key[32], iv[16];
    int bits;
    Run *runs;
    size_t count;
} Cipher;

typedef struct {
    int64_t start, size;    // in what is read
    int64_t at;             // in the parts, or in the decrypted data
    const uint8_t *memory;  // made by a layer
    const Cipher *cipher;
} Piece;

// What a layer knows about one entry, or about one folder of a 7z archive
typedef struct {
    uint8_t encrypted, wrong_password, has_crc_mac, has_blake_mac;
    uint32_t crc_mac;
    uint8_t blake_mac[32], mac_key[32];
} Secret;

typedef struct {
    Part *parts;
    size_t part_count;
    int64_t raw_size;

    int is_list;  // only the names are needed

    // Empty when the parts are read as they are
    Piece *pieces;
    size_t piece_count, piece_room;
    int64_t size, position;

    Secret *secrets;
    size_t secret_count, secret_room;
    enum { NOTHING, ENTRIES, FOLDERS } secrets_of;  // 7z keeps files together in folders with one password
    int next_is_missing;  // the last part says that another one follows
    int is_broken;      // the layer had to stop before the end
} Source;

int source_add_part(Source *s, const char *path);
// From the parts as they are; less than asked only at the end, -1 for an error of the disk
int64_t raw_read(const Source *s, int64_t at, void *to, size_t size);
// What the reader of archives gets
int64_t source_read(Source *s, void *to, size_t size);

int add_memory(Source *s, const uint8_t *bytes, size_t size);  // keeps the pointer
int add_raw(Source *s, int64_t at, int64_t size);
int add_cipher(Source *s, const Cipher *cipher, int64_t size);
Secret *add_secret(Source *s);
void *grown(void *list, size_t count, size_t *room, size_t item);

typedef struct {
    const char *text;  // UTF-8, or NULL
    uint8_t utf16[508];  // little endian, for the older formats
    size_t utf16_size;
} Password;

// RAR and 7z hash it in UTF-16, RAR only its first 127 characters. 0 when it is too long or not UTF-8.
int set_password(Password *password, const char *text);

// Both give an error code, and change the source only when it cannot be read as it is
int rar_layer(Source *s, const Password *password);
int seven_layer(Source *s, const Password *password);

// One letter of UTF-8 as two or four bytes, little endian; 0 when it is not UTF-8
size_t to_utf16(const uint8_t **text, uint8_t to[4]);

static inline uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
static inline uint32_t le32(const uint8_t *p) { return le16(p) | (uint32_t)le16(p + 2) << 16; }
static inline uint64_t le64(const uint8_t *p) { return le32(p) | (uint64_t)le32(p + 4) << 32; }
static inline void put32(uint8_t *p, uint32_t v) { for (int i = 0; i < 4; i++) p[i] = (uint8_t)(v >> 8 * i); }
static inline void put64(uint8_t *p, uint64_t v) { for (int i = 0; i < 8; i++) p[i] = (uint8_t)(v >> 8 * i); }
#endif
