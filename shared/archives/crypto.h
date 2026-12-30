// The ciphers of the system: OpenSSL on Linux, CommonCrypto on a Mac, CNG on Windows.
#ifndef CRYPTO_H
#define CRYPTO_H
#include <stddef.h>
#include <stdint.h>

typedef struct Sha256 Sha256;
Sha256 *sha256_start(void);
int sha256_add(Sha256 *hash, const void *bytes, size_t size);
int sha256_end(Sha256 *hash, uint8_t out[32]);  // frees it as well

int hmac_sha256(const void *key, size_t key_size, const void *bytes, size_t size, uint8_t out[32]);
int pbkdf2_sha256(const char *password, size_t password_size, const uint8_t *salt, size_t salt_size, uint32_t rounds, uint8_t out[32]);
int random_bytes(uint8_t *to, size_t size);
// In place, whole blocks only; iv is the encrypted block before the first one. The key has 128 or 256 bits.
int aes_cbc(int encrypts, const uint8_t *key, int bits, const uint8_t iv[16], uint8_t *bytes, size_t size);

// The key of 7z, hashed 2 to the power of `rounds` times; the password is UTF-16
int seven_key(const uint8_t *password, size_t password_size, const uint8_t *salt, size_t salt_size, int rounds, uint8_t key[32]);

// The key of RAR 3 and 4, which hashes in a way of its own
void rar3_key(const uint8_t *password, size_t password_size, const uint8_t salt[8], uint8_t key[16], uint8_t iv[16]);
#endif
