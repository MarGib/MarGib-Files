// The file tools: checksums, encryption, split and join, search, duplicates, export, metadata.
// All of them block and are meant to run off the main thread.
#import "MGItem.h"
@class MGJob;

/// A password with the keys that were made from it. Making them takes a quarter of a second for each salt, so files with the same salt share them.
/// Safe on many threads.
@interface MGSecret : NSObject
/// `salt` is that of the files to come; nil for a new one.
- (instancetype)initWithPassword:(NSString *)password salt:(NSData *)salt;
@property (readonly) NSString *password;
@property (readonly) NSData *salt;
@end

@interface MGTools : NSObject
/// Lower-case hex digests, computed in one pass. `md5` may be NULL.
+ (NSString *)sha256:(NSString *)path md5:(NSString **)md5 error:(NSError **)error;
/// Writes "digest  name" lines for every file of `folder`. Returns the number of files, or -1.
+ (NSInteger)createManifest:(NSString *)manifest forFolder:(NSString *)folder error:(NSError **)error;
/// `failed` and `missing` receive the names.
+ (BOOL)verifyManifest:(NSString *)manifest ok:(NSUInteger *)ok failed:(NSArray<NSString *> **)failed missing:(NSArray<NSString *> **)missing error:(NSError **)error;

/// The .mgenc format is shared with the Windows version: "MGFILES2", 16 bytes of salt, 16 bytes of IV, AES-256-CBC with
/// PKCS #7, and HMAC-SHA256 of all that. The password in UTF-8 (NFC) gives 64 bytes by PBKDF2-SHA256 with 600 000 rounds:
/// 32 for AES, 32 for the HMAC. Files without the mark are older: 100 000 rounds, 32 bytes, no HMAC. They can only be read.
+ (BOOL)encrypt:(NSString *)source to:(NSString *)target password:(NSString *)password error:(NSError **)error;
+ (BOOL)decrypt:(NSString *)source to:(NSString *)target password:(NSString *)password error:(NSError **)error;
/// The same for many files. `sum` gets the SHA-256 of what was written, `job` is told of every piece and may stop it.
+ (BOOL)encrypt:(NSString *)source to:(NSString *)target secret:(MGSecret *)secret sum:(NSString **)sum job:(MGJob *)job error:(NSError **)error;
+ (BOOL)decrypt:(NSString *)source to:(NSString *)target secret:(MGSecret *)secret error:(NSError **)error;
/// How large a file is when it is encrypted.
+ (int64_t)encryptedSize:(int64_t)size;
/// The salt at the beginning of an encrypted file, which is another one for every password of a backup. nil for other files.
+ (NSData *)saltOf:(NSString *)path;

/// Writes name.001, name.002... Returns the number of parts, or 0.
+ (NSUInteger)split:(NSString *)path into:(NSString *)folder partSize:(int64_t)partSize error:(NSError **)error;
/// Joins name.001, name.002... into `target`. Returns the number of parts, or 0.
+ (NSUInteger)join:(NSString *)anyPart to:(NSString *)target error:(NSError **)error;

/// Finds files under `folder` by name (part of it, or a * ? pattern) and text. `found` receives batches.
+ (void)search:(NSString *)folder name:(NSString *)name text:(NSString *)text limit:(NSUInteger)limit
     cancelled:(BOOL (^)(void))cancelled found:(void (^)(NSArray<MGItem *> *batch))found;
/// The same for a file that is somewhere else.
+ (BOOL)name:(NSString *)file fits:(NSString *)name;
+ (BOOL)data:(NSData *)data containsText:(NSString *)text;
@property (class, readonly) int64_t largestSearched;
/// Groups of files with identical content.
+ (NSArray<NSArray<MGItem *> *> *)duplicatesIn:(NSArray<MGItem *> *)items;

/// Format is csv, md or txt.
+ (NSString *)export:(NSArray<MGItem *> *)items format:(NSString *)format;
/// Pairs of a name and a value.
+ (NSArray<NSArray<NSString *> *> *)metadataOf:(NSString *)path;
/// "Zażółć" → "Zazolc".
+ (NSString *)stripDiacritics:(NSString *)text;
/// Decodes text files that are not UTF-8 too. `encoding` may be NULL.
+ (NSString *)textFromData:(NSData *)data encoding:(NSStringEncoding *)encoding;
@end
