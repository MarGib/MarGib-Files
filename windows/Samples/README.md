# Sample files

`encrypted-on-windows.txt.mgenc` was made by MarGib Files for Windows. The version for macOS has to open it, and the other way round.

- **Password:** `Zażółć gęślą jaźń 2026`
- **Content:** two lines of text in UTF-8, the first one is `This file was encrypted with MarGib Files on Windows.`

## The format

| Part | Size |
| --- | --- |
| The letters `MGFILES2` | 8 bytes |
| Salt | 16 bytes |
| IV | 16 bytes |
| Content: AES-256-CBC, PKCS#7 | a multiple of 16 bytes |
| HMAC-SHA256 of everything before it | 32 bytes |

PBKDF2-HMAC-SHA256 with 600,000 rounds makes 64 bytes from the password (Unicode NFC, UTF-8) and the salt. The first 32 are the key for AES, the others the key for the HMAC, which is checked before anything is decrypted.
