#include "crypto.h"
#include <stdlib.h>
#include <string.h>

#if defined(__APPLE__)
#include <CommonCrypto/CommonCrypto.h>
#include <CommonCrypto/CommonRandom.h>

struct Sha256 { CC_SHA256_CTX state; };

Sha256 *sha256_start(void) {
    Sha256 *hash = malloc(sizeof *hash);
    if (hash) CC_SHA256_Init(&hash->state);
    return hash;
}
int sha256_add(Sha256 *hash, const void *bytes, size_t size) { return hash && CC_SHA256_Update(&hash->state, bytes, (CC_LONG)size); }
int sha256_end(Sha256 *hash, uint8_t out[32]) {
    int good = hash && CC_SHA256_Final(out, &hash->state);
    free(hash);
    return good;
}
int hmac_sha256(const void *key, size_t key_size, const void *bytes, size_t size, uint8_t out[32]) {
    CCHmac(kCCHmacAlgSHA256, key, key_size, bytes, size, out);
    return 1;
}
int pbkdf2_sha256(const char *password, size_t password_size, const uint8_t *salt, size_t salt_size, uint32_t rounds, uint8_t out[32]) {
    return CCKeyDerivationPBKDF(kCCPBKDF2, password, password_size, salt, salt_size, kCCPRFHmacAlgSHA256, rounds, out, 32) == kCCSuccess;
}
int random_bytes(uint8_t *to, size_t size) { return CCRandomGenerateBytes(to, size) == kCCSuccess; }
int aes_cbc(int encrypts, const uint8_t *key, int bits, const uint8_t iv[16], uint8_t *bytes, size_t size) {
    size_t done = 0;
    return CCCrypt(encrypts ? kCCEncrypt : kCCDecrypt, kCCAlgorithmAES, 0, key, (size_t)bits / 8, iv, bytes, size, bytes, size, &done) == kCCSuccess && done == size;
}

#elif defined(_WIN32)
#include <windows.h>
#include <bcrypt.h>

static BCRYPT_ALG_HANDLE algorithm(LPCWSTR name, ULONG flags) {
    BCRYPT_ALG_HANDLE handle = NULL;
    return BCryptOpenAlgorithmProvider(&handle, name, NULL, flags) ? NULL : handle;
}

struct Sha256 { BCRYPT_HASH_HANDLE handle; };

Sha256 *sha256_start(void) {
    static BCRYPT_ALG_HANDLE sha;
    if (!sha) sha = algorithm(BCRYPT_SHA256_ALGORITHM, 0);
    Sha256 *hash = calloc(1, sizeof *hash);
    if (hash && (!sha || BCryptCreateHash(sha, &hash->handle, NULL, 0, NULL, 0, 0))) free(hash), hash = NULL;
    return hash;
}
int sha256_add(Sha256 *hash, const void *bytes, size_t size) { return hash && !BCryptHashData(hash->handle, (PUCHAR)bytes, (ULONG)size, 0); }
int sha256_end(Sha256 *hash, uint8_t out[32]) {
    int good = hash && !BCryptFinishHash(hash->handle, out, 32, 0);
    if (hash) BCryptDestroyHash(hash->handle);
    free(hash);
    return good;
}
static BCRYPT_ALG_HANDLE keyed_sha(void) {
    static BCRYPT_ALG_HANDLE sha;
    if (!sha) sha = algorithm(BCRYPT_SHA256_ALGORITHM, BCRYPT_ALG_HANDLE_HMAC_FLAG);
    return sha;
}
int hmac_sha256(const void *key, size_t key_size, const void *bytes, size_t size, uint8_t out[32]) {
    BCRYPT_HASH_HANDLE hash;
    if (!keyed_sha() || BCryptCreateHash(keyed_sha(), &hash, NULL, 0, (PUCHAR)key, (ULONG)key_size, 0)) return 0;
    int good = !BCryptHashData(hash, (PUCHAR)bytes, (ULONG)size, 0) && !BCryptFinishHash(hash, out, 32, 0);
    BCryptDestroyHash(hash);
    return good;
}
int pbkdf2_sha256(const char *password, size_t password_size, const uint8_t *salt, size_t salt_size, uint32_t rounds, uint8_t out[32]) {
    return keyed_sha() && !BCryptDeriveKeyPBKDF2(keyed_sha(), (PUCHAR)password, (ULONG)password_size, (PUCHAR)salt, (ULONG)salt_size, rounds, out, 32, 0);
}
int random_bytes(uint8_t *to, size_t size) { return !BCryptGenRandom(NULL, to, (ULONG)size, BCRYPT_USE_SYSTEM_PREFERRED_RNG); }
int aes_cbc(int encrypts, const uint8_t *key, int bits, const uint8_t iv[16], uint8_t *bytes, size_t size) {
    static BCRYPT_ALG_HANDLE aes;
    static BCRYPT_KEY_HANDLE ready;
    static uint8_t last[32];
    static int last_bits;
    uint8_t chain[16];
    ULONG done = 0;
    if (!aes) {
        aes = algorithm(BCRYPT_AES_ALGORITHM, 0);
        if (!aes || BCryptSetProperty(aes, BCRYPT_CHAINING_MODE, (PUCHAR)BCRYPT_CHAIN_MODE_CBC, sizeof BCRYPT_CHAIN_MODE_CBC, 0)) return 0;
    }
    if (last_bits != bits || memcmp(last, key, (size_t)bits / 8)) {
        if (ready) BCryptDestroyKey(ready);
        ready = NULL;
        last_bits = 0;
        if (BCryptGenerateSymmetricKey(aes, &ready, NULL, 0, (PUCHAR)key, (ULONG)bits / 8, 0)) return 0;
        memcpy(last, key, (size_t)bits / 8);
        last_bits = bits;
    }
    memcpy(chain, iv, 16);
    return !(encrypts ? BCryptEncrypt : BCryptDecrypt)(ready, bytes, (ULONG)size, NULL, chain, 16, bytes, (ULONG)size, &done, 0) && done == size;
}

#else
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>

struct Sha256 { EVP_MD_CTX *state; };

Sha256 *sha256_start(void) {
    Sha256 *hash = calloc(1, sizeof *hash);
    if (hash && (!(hash->state = EVP_MD_CTX_new()) || !EVP_DigestInit_ex(hash->state, EVP_sha256(), NULL))) {
        EVP_MD_CTX_free(hash->state);
        free(hash);
        return NULL;
    }
    return hash;
}
int sha256_add(Sha256 *hash, const void *bytes, size_t size) { return hash && EVP_DigestUpdate(hash->state, bytes, size); }
int sha256_end(Sha256 *hash, uint8_t out[32]) {
    int good = hash && EVP_DigestFinal_ex(hash->state, out, NULL);
    if (hash) EVP_MD_CTX_free(hash->state);
    free(hash);
    return good;
}
int hmac_sha256(const void *key, size_t key_size, const void *bytes, size_t size, uint8_t out[32]) {
    return HMAC(EVP_sha256(), key, (int)key_size, bytes, size, out, NULL) != NULL;
}
int pbkdf2_sha256(const char *password, size_t password_size, const uint8_t *salt, size_t salt_size, uint32_t rounds, uint8_t out[32]) {
    return PKCS5_PBKDF2_HMAC(password, (int)password_size, salt, (int)salt_size, (int)rounds, EVP_sha256(), 32, out);
}
int random_bytes(uint8_t *to, size_t size) { return RAND_bytes(to, (int)size) == 1; }
int aes_cbc(int encrypts, const uint8_t *key, int bits, const uint8_t iv[16], uint8_t *bytes, size_t size) {
    static EVP_CIPHER_CTX *state;
    int done = 0;
    if (!state && !(state = EVP_CIPHER_CTX_new())) return 0;
    return EVP_CipherInit_ex(state, bits == 128 ? EVP_aes_128_cbc() : EVP_aes_256_cbc(), NULL, key, iv, encrypts) && EVP_CIPHER_CTX_set_padding(state, 0)
        && EVP_CipherUpdate(state, bytes, &done, bytes, (int)size) && done == (int)size;
}
#endif

// ── 7z ──

int seven_key(const uint8_t *password, size_t password_size, const uint8_t *salt, size_t salt_size, int rounds, uint8_t key[32]) {
    // Salt, password and a counter, many times over, hashed in larger pieces
    size_t one = salt_size + password_size + 8, times = (size_t)1 << rounds, in_piece = times < 64 ? times : 64;
    uint8_t *piece = malloc(one * in_piece);
    Sha256 *hash = sha256_start();
    int good = piece && hash;
    for (size_t i = 0; good && i < times; i += in_piece) {
        for (size_t k = 0; k < in_piece; k++) {
            uint8_t *to = piece + one * k;
            if (!i) {
                if (salt_size) memcpy(to, salt, salt_size);
                memcpy(to + salt_size, password, password_size);
            }
            for (int b = 0; b < 8; b++) to[one - 8 + (size_t)b] = (uint8_t)((uint64_t)(i + k) >> 8 * b);
        }
        good = sha256_add(hash, piece, one * in_piece);
    }
    free(piece);
    return sha256_end(hash, key) && good;
}

// ── RAR 3 and 4 ──

static uint32_t turned(uint32_t x, int by) { return x << by | x >> (32 - by); }

// One block of SHA-1. RAR hashes the password over and over in the same buffer and leaves the end of the
// message schedule in it, so a password longer than 27 characters needs exactly that.
static void sha1_block(uint32_t state[5], uint8_t *block, int leave_schedule) {
    uint32_t w[80], a = state[0], b = state[1], c = state[2], d = state[3], e = state[4];
    for (int i = 0; i < 16; i++) w[i] = (uint32_t)block[4 * i] << 24 | (uint32_t)block[4 * i + 1] << 16 | (uint32_t)block[4 * i + 2] << 8 | block[4 * i + 3];
    for (int i = 16; i < 80; i++) w[i] = turned(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    for (int i = 0; i < 80; i++) {
        uint32_t f = i < 20 ? ((b & c) | (~b & d)) + 0x5a827999 : i < 40 ? (b ^ c ^ d) + 0x6ed9eba1 : i < 60 ? ((b & c) | (b & d) | (c & d)) + 0x8f1bbcdc : (b ^ c ^ d) + 0xca62c1d6;
        uint32_t next = turned(a, 5) + f + e + w[i];
        e = d, d = c, c = turned(b, 30), b = a, a = next;
    }
    state[0] += a, state[1] += b, state[2] += c, state[3] += d, state[4] += e;
    if (leave_schedule)
        for (int i = 0; i < 64; i++) block[i] = (uint8_t)(w[64 + i / 4] >> 8 * (i % 4));
}

typedef struct {
    uint32_t state[5];
    uint8_t block[64];
    uint64_t size;
} Sha1;

static void sha1_add(Sha1 *hash, uint8_t *bytes, size_t size, int leave_schedule) {
    size_t used = hash->size & 63;
    hash->size += size;
    if (used + size < 64) {
        memcpy(hash->block + used, bytes, size);
        return;
    }
    size_t at = 64 - used;
    memcpy(hash->block + used, bytes, at);
    sha1_block(hash->state, hash->block, 0);
    for (; at + 64 <= size; at += 64) sha1_block(hash->state, bytes + at, leave_schedule);
    memcpy(hash->block, bytes + at, size - at);
}

static void sha1_end(Sha1 hash, uint32_t out[5]) {
    uint8_t tail[72] = {0x80}, length[8];
    size_t used = hash.size & 63;
    for (int i = 0; i < 8; i++) length[i] = (uint8_t)(hash.size * 8 >> (56 - 8 * i));
    sha1_add(&hash, tail, used < 56 ? 56 - used : 120 - used, 0);
    sha1_add(&hash, length, 8, 0);
    memcpy(out, hash.state, sizeof hash.state);
}

void rar3_key(const uint8_t *password, size_t password_size, const uint8_t salt[8], uint8_t key[16], uint8_t iv[16]) {
    Sha1 hash = {.state = {0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0}};
    uint8_t seed[516], count[3];
    uint32_t out[5];
    memcpy(seed, password, password_size);
    memcpy(seed + password_size, salt, 8);
    for (uint32_t i = 0; i < 0x40000; i++) {
        sha1_add(&hash, seed, password_size + 8, 1);
        for (int k = 0; k < 3; k++) count[k] = (uint8_t)(i >> 8 * k);
        sha1_add(&hash, count, 3, 0);
        if (i % 0x4000 == 0) {
            sha1_end(hash, out);
            iv[i / 0x4000] = (uint8_t)out[4];
        }
    }
    sha1_end(hash, out);
    for (int i = 0; i < 16; i++) key[i] = (uint8_t)(out[i / 4] >> 8 * (i % 4));
}
