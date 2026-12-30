#import "MGTools.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGTransfer.h"
#import <CommonCrypto/CommonCrypto.h>
#import <CommonCrypto/CommonRandom.h>
#import <ImageIO/ImageIO.h>
#import <fcntl.h>
#import <fnmatch.h>
#import <pwd.h>
#import <sys/resource.h>
#import <sys/stat.h>
#import <sys/vnode.h>

enum { ChunkSize = 1 << 20, SearchTextLimit = 2 << 20 };
enum { MarkSize = 8, SaltSize = 16, HeaderSize = MarkSize + SaltSize + kCCBlockSizeAES128, CheckSize = CC_SHA256_DIGEST_LENGTH, KeyRounds = 600000, OldKeyRounds = 100000 };
static const char Mark[] = "MGFILES2";

#define FAIL(e, value) do { NSError *_e = (e); if (error) *error = _e; return value; } while (0)

/// Feeds a file to `use` in chunks, up to `most` bytes of it. Returns 0, errno, or the first non-zero value `use` returns.
static int ReadChunks(int fd, int64_t most, int (^use)(const uint8_t *bytes, size_t n)) {
    uint8_t *buffer = malloc(ChunkSize);
    ssize_t n;
    int code = 0;
    while (!code && most > 0 && (n = read(fd, buffer, (size_t)MIN(most, ChunkSize)))) {
        if (n < 0) { if (errno == EINTR) continue; code = errno; }
        else { code = use(buffer, (size_t)n); most -= n; }
    }
    free(buffer);
    return code;
}

static int WriteAll(int fd, const uint8_t *bytes, size_t n) {
    while (n) {
        ssize_t w = write(fd, bytes, n);
        if (w < 0) { if (errno == EINTR) continue; return errno; }
        bytes += w;
        n -= (size_t)w;
    }
    return 0;
}

static NSString *Hex(const uint8_t *bytes, size_t n) {
    char text[2 * CC_SHA256_DIGEST_LENGTH + 1];
    for (size_t i = 0; i < n; i++) snprintf(text + 2 * i, 3, "%02x", bytes[i]);
    return @(text);
}

/// Keys from the password: the first 32 bytes for AES, the other 32 for the check (only in the present format).
static void MakeKeys(NSString *password, const uint8_t *salt, unsigned rounds, uint8_t *keys, size_t length) {
    // The same letters may be written in two ways, and the two systems prefer different ones.
    NSData *secret = [password.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding];
    CCKeyDerivationPBKDF(kCCPBKDF2, secret.bytes, secret.length, salt, SaltSize, kCCPRFHmacAlgSHA256, rounds, keys, length);
}

@implementation MGSecret { NSMutableDictionary<NSData *, NSData *> *_keys; }
- (instancetype)initWithPassword:(NSString *)password salt:(NSData *)salt {
    self = [super init];
    _password = [password copy];
    _keys = [NSMutableDictionary dictionary];
    NSMutableData *new = [NSMutableData dataWithLength:SaltSize];
    if (salt.length != SaltSize && CCRandomGenerateBytes(new.mutableBytes, SaltSize)) return nil;
    _salt = salt.length == SaltSize ? [salt copy] : new;
    return self;
}
- (void)keys:(uint8_t *)keys length:(size_t)length salt:(const uint8_t *)salt rounds:(unsigned)rounds {
    NSData *key = [NSData dataWithBytes:salt length:SaltSize], *known;
    @synchronized (self) {
        known = _keys[key];
        if (known.length != length) {
            NSMutableData *made = [NSMutableData dataWithLength:length];
            MakeKeys(_password, salt, rounds, made.mutableBytes, length);
            if (_keys.count > 20) [_keys removeAllObjects];
            _keys[key] = known = made;
        }
    }
    memcpy(keys, known.bytes, length);
}
@end

@implementation MGTools

#pragma mark Checksums

+ (NSString *)sha256:(NSString *)path md5:(NSString **)md5 error:(NSError **)error {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) FAIL(MGPosixError(errno, path), nil);
    CC_SHA256_CTX sha;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"   // MD5 is offered for comparing, not for security
    CC_MD5_CTX md;
    CC_SHA256_CTX *shaRef = &sha;
    CC_MD5_CTX *mdRef = md5 ? &md : NULL;
    CC_SHA256_Init(&sha);
    CC_MD5_Init(&md);
    int code = ReadChunks(fd, INT64_MAX, ^int(const uint8_t *bytes, size_t n) {
        CC_SHA256_Update(shaRef, bytes, (CC_LONG)n);
        if (mdRef) CC_MD5_Update(mdRef, bytes, (CC_LONG)n);
        return 0;
    });
    close(fd);
    if (code) FAIL(MGPosixError(code, path), nil);
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    if (md5) { CC_MD5_Final(digest, &md); *md5 = Hex(digest, CC_MD5_DIGEST_LENGTH); }
#pragma clang diagnostic pop
    CC_SHA256_Final(digest, &sha);
    return Hex(digest, CC_SHA256_DIGEST_LENGTH);
}

+ (NSInteger)createManifest:(NSString *)manifest forFolder:(NSString *)folder error:(NSError **)error {
    NSMutableArray *items = [MGDirectory list:folder showHidden:NO error:error];
    [MGDirectory sort:items by:MGSortName ascending:YES];
    NSMutableString *text = [NSMutableString string];
    NSInteger count = 0;
    for (MGItem *it in items) {
        if (it->isFolder || [it.path isEqualToString:manifest]) continue;
        NSString *digest = [self sha256:it.path md5:NULL error:error];
        if (!digest) return -1;
        [text appendFormat:@"%@  %@\n", digest, it->name];
        count++;
    }
    return [text writeToFile:manifest atomically:YES encoding:NSUTF8StringEncoding error:error] ? count : -1;
}

+ (BOOL)verifyManifest:(NSString *)manifest ok:(NSUInteger *)ok failed:(NSArray<NSString *> **)failed missing:(NSArray<NSString *> **)missing error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:manifest options:0 error:error];
    if (!data) return NO;
    NSString *text = [self textFromData:data encoding:NULL];
    NSString *folder = manifest.stringByDeletingLastPathComponent;
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet;
    NSUInteger good = 0;
    NSMutableArray *bad = [NSMutableArray array], *gone = [NSMutableArray array];
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        // Manifests written on Windows start with a byte order mark.
        NSString *line = [raw stringByReplacingOccurrencesOfString:@"\uFEFF" withString:@""];
        if (line.length < 66 || [[line substringToIndex:64] rangeOfCharacterFromSet:hex].length) continue;
        NSString *name = [[line substringFromIndex:64] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([name hasPrefix:@"*"]) name = [name substringFromIndex:1];
        NSString *path = [folder stringByAppendingPathComponent:name];
        if (![MGFileOps exists:path]) { [gone addObject:name]; continue; }
        NSString *digest = [self sha256:path md5:NULL error:nil];
        if ([digest caseInsensitiveCompare:[line substringToIndex:64]] == NSOrderedSame && digest) good++; else [bad addObject:name];
    }
    *ok = good; *failed = bad; *missing = gone;
    if (!(good + bad.count + gone.count)) FAIL(MGError(L(@"This is not a SHA-256 list.")), NO);
    return YES;
}

#pragma mark Encryption

/// Writes a file under a temporary name and gives it the right one when `write` succeeded, so nothing half done is left.
static BOOL WriteWhole(NSString *target, NSError **error, NSError *(^write)(int out)) {
    NSString *temp = [target.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    int out = open(temp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    if (out < 0) FAIL(MGPosixError(errno, target), NO);
    NSError *failure = write(out);
    if (close(out) && !failure) failure = MGPosixError(errno, target);
    if (!failure) [MGFileOps rename:temp to:target error:&failure];
    if (failure) { unlink(temp.fileSystemRepresentation); FAIL(failure, NO); }
    return YES;
}

+ (NSData *)saltOf:(NSString *)path {
    uint8_t header[MarkSize + SaltSize];
    int file = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
    if (file < 0) return nil;
    BOOL right = pread(file, header, sizeof header, 0) == sizeof header && !memcmp(header, Mark, MarkSize);
    close(file);
    return right ? [NSData dataWithBytes:header + MarkSize length:SaltSize] : nil;
}
+ (int64_t)encryptedSize:(int64_t)size { return HeaderSize + (size / kCCBlockSizeAES128 + 1) * kCCBlockSizeAES128 + CheckSize; }

+ (BOOL)encrypt:(NSString *)source to:(NSString *)target password:(NSString *)password error:(NSError **)error {
    return [self encrypt:source to:target secret:[[MGSecret alloc] initWithPassword:password salt:nil] sum:NULL job:nil error:error];
}
+ (BOOL)decrypt:(NSString *)source to:(NSString *)target password:(NSString *)password error:(NSError **)error {
    return [self decrypt:source to:target secret:[[MGSecret alloc] initWithPassword:password salt:nil] error:error];
}

+ (BOOL)encrypt:(NSString *)source to:(NSString *)target secret:(MGSecret *)secret sum:(NSString **)sum job:(MGJob *)job error:(NSError **)error {
    if ([MGFileOps exists:target]) FAIL(MGPosixError(EEXIST, target), NO);
    int in = open(source.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (in < 0) FAIL(MGPosixError(errno, source), NO);
    __block CC_SHA256_CTX all;
    CC_SHA256_Init(&all);
    BOOL done = WriteWhole(target, error, ^NSError *(int out) {
        uint8_t header[HeaderSize], keys[2 * kCCKeySizeAES256];
        memcpy(header, Mark, MarkSize);
        if (!secret || CCRandomGenerateBytes(header + MarkSize + SaltSize, kCCBlockSizeAES128)) return MGPosixError(EIO, target);
        memcpy(header + MarkSize, secret.salt.bytes, SaltSize);
        [secret keys:keys length:sizeof keys salt:header + MarkSize rounds:KeyRounds];
        __block CCHmacContext check;
        CCHmacInit(&check, kCCHmacAlgSHA256, keys + kCCKeySizeAES256, kCCKeySizeAES256);
        CCCryptorRef cryptor = NULL;
        CCCryptorCreate(kCCEncrypt, kCCAlgorithmAES, kCCOptionPKCS7Padding, keys, kCCKeySizeAES256, header + MarkSize + SaltSize, &cryptor);
        memset_s(keys, sizeof keys, 0, sizeof keys);

        int (^write)(const uint8_t *, size_t) = ^int(const uint8_t *bytes, size_t n) {
            CCHmacUpdate(&check, bytes, n);
            CC_SHA256_Update(&all, bytes, (CC_LONG)n);
            return WriteAll(out, bytes, n);
        };
        uint8_t *buffer = malloc(ChunkSize + kCCBlockSizeAES128), print[CheckSize];
        size_t last = 0;
        int code = write(header, sizeof header);
        if (!code) code = ReadChunks(in, INT64_MAX, ^int(const uint8_t *bytes, size_t n) {
            size_t produced = 0;
            if (job && ![job proceed]) return ECANCELED;
            return CCCryptorUpdate(cryptor, bytes, n, buffer, ChunkSize + kCCBlockSizeAES128, &produced) ? EIO : write(buffer, produced);
        });
        if (!code) code = CCCryptorFinal(cryptor, buffer, ChunkSize, &last) ? EIO : write(buffer, last);
        CCHmacFinal(&check, print);
        if (!code) code = WriteAll(out, print, sizeof print);
        CC_SHA256_Update(&all, print, sizeof print);
        free(buffer);
        CCCryptorRelease(cryptor);
        return code ? MGPosixError(code, target) : nil;
    });
    close(in);
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &all);
    if (sum) *sum = Hex(digest, sizeof digest);
    return done;
}

+ (BOOL)decrypt:(NSString *)source to:(NSString *)target secret:(MGSecret *)secret error:(NSError **)error {
    if ([MGFileOps exists:target]) FAIL(MGPosixError(EEXIST, target), NO);
    int in = open(source.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (in < 0) FAIL(MGPosixError(errno, source), NO);
    NSError *(^damaged)(void) = ^{ return MGError(L(@"Wrong password or damaged file.")); };

    uint8_t header[HeaderSize] = { 0 }, keys[2 * kCCKeySizeAES256];
    struct stat st;
    BOOL read = !fstat(in, &st) && pread(in, header, sizeof header, 0) >= HeaderSize - MarkSize;
    BOOL checked = read && !memcmp(header, Mark, MarkSize);   // files from before the check start right with the salt
    int64_t start = checked ? HeaderSize : HeaderSize - MarkSize, length = st.st_size - start - (checked ? CheckSize : 0);
    if (!read || length < kCCBlockSizeAES128 || length % kCCBlockSizeAES128) { close(in); FAIL(damaged(), NO); }
    const uint8_t *salt = checked ? header + MarkSize : header;
    [secret keys:keys length:checked ? sizeof keys : kCCKeySizeAES256 salt:salt rounds:checked ? KeyRounds : OldKeyRounds];

    if (checked) {   // nothing is decrypted before the whole file has proved right
        __block CCHmacContext check;
        uint8_t print[CheckSize], written[CheckSize];
        CCHmacInit(&check, kCCHmacAlgSHA256, keys + kCCKeySizeAES256, kCCKeySizeAES256);
        int code = ReadChunks(in, start + length, ^int(const uint8_t *bytes, size_t n) { CCHmacUpdate(&check, bytes, n); return 0; });
        CCHmacFinal(&check, print);
        BOOL right = pread(in, written, sizeof written, start + length) == sizeof written && !timingsafe_bcmp(print, written, sizeof print);
        if (code || !right) { close(in); memset_s(keys, sizeof keys, 0, sizeof keys); FAIL(code ? MGPosixError(code, source) : damaged(), NO); }
    }
    CCCryptorRef cryptor = NULL;
    // The filling at the end is checked here: macOS lets a wrong one pass.
    CCCryptorCreate(kCCDecrypt, kCCAlgorithmAES, 0, keys, kCCKeySizeAES256, salt + SaltSize, &cryptor);
    memset_s(keys, sizeof keys, 0, sizeof keys);
    BOOL done = WriteWhole(target, error, ^NSError *(int out) {
        uint8_t *buffer = malloc(ChunkSize + kCCBlockSizeAES128);
        __block int64_t left = length;
        __block BOOL right = NO;
        int code = lseek(in, start, SEEK_SET) < 0 ? errno : ReadChunks(in, length, ^int(const uint8_t *bytes, size_t n) {
            size_t produced = 0;
            if (CCCryptorUpdate(cryptor, bytes, n, buffer, ChunkSize + kCCBlockSizeAES128, &produced)) return EIO;
            left -= produced;
            if (!left && produced) {
                uint8_t extra = buffer[produced - 1];
                right = extra && extra <= kCCBlockSizeAES128 && extra <= produced;
                for (size_t i = 1; right && i <= extra; i++) right = buffer[produced - i] == extra;
                if (right) produced -= extra;
            }
            return WriteAll(out, buffer, produced);
        });
        free(buffer);
        return code ? MGPosixError(code, target) : right ? nil : damaged();
    });
    CCCryptorRelease(cryptor);
    close(in);
    return done;
}

#pragma mark Split and join

+ (NSUInteger)split:(NSString *)path into:(NSString *)folder partSize:(int64_t)partSize error:(NSError **)error {
    int in = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (in < 0 || fstat(in, &st)) FAIL(MGPosixError(errno, path), 0);
    int64_t parts = MAX(1, (st.st_size + partSize - 1) / partSize);
    NSString *base = [folder stringByAppendingPathComponent:path.lastPathComponent];
    if (parts > 999) { close(in); FAIL(MGError(L(@"That would make more than 999 parts. Choose a larger size.")), 0); }

    NSMutableArray<NSString *> *written = [NSMutableArray array];
    uint8_t *buffer = malloc(ChunkSize);
    NSError *failure = nil;
    for (int64_t part = 1; part <= parts && !failure; part++) {
        NSString *name = [base stringByAppendingFormat:@".%03lld", part];
        int out = open(name.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
        if (out < 0) { failure = MGPosixError(errno, name); break; }
        [written addObject:name];
        for (int64_t left = partSize; left > 0 && !failure;) {
            ssize_t n = read(in, buffer, (size_t)MIN(left, ChunkSize));
            if (n <= 0) { if (n < 0) failure = MGPosixError(errno, path); break; }
            int code = WriteAll(out, buffer, (size_t)n);
            if (code) failure = MGPosixError(code, name);
            left -= n;
        }
        if (close(out) && !failure) failure = MGPosixError(errno, name);
    }
    free(buffer);
    close(in);
    if (failure) {
        for (NSString *name in written) unlink(name.fileSystemRepresentation);
        FAIL(failure, 0);
    }
    return written.count;
}

/// The number of a part, 0 when the name does not end in three digits.
static NSUInteger PartNumber(NSString *name) {
    const char *s = name.pathExtension.UTF8String;
    return strlen(s) == 3 && isdigit(s[0]) && isdigit(s[1]) && isdigit(s[2]) ? (NSUInteger)atoi(s) : 0;
}

+ (NSUInteger)join:(NSString *)anyPart to:(NSString *)target error:(NSError **)error {
    NSString *base = anyPart.stringByDeletingPathExtension, *stem = base.lastPathComponent.precomposedStringWithCanonicalMapping;
    if (!PartNumber(anyPart)) FAIL(MGError(L(@"Select a part such as name.001.")), 0);
    // A gap must not end in a shorter file that looks whole, so all parts are looked for before anything is written.
    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:anyPart.stringByDeletingLastPathComponent error:error];
    if (!names) return 0;
    NSMutableIndexSet *found = [NSMutableIndexSet indexSetWithIndex:PartNumber(anyPart)];
    for (NSString *one in names) {
        NSUInteger number = PartNumber(one);
        if (number && [one.stringByDeletingPathExtension.precomposedStringWithCanonicalMapping caseInsensitiveCompare:stem] == NSOrderedSame) [found addIndex:number];
    }
    const NSUInteger last = found.lastIndex;
    if (found.count < last) {
        NSMutableArray<NSString *> *missing = [NSMutableArray array];
        for (NSUInteger i = 1; i <= last && missing.count < 6; i++)
            if (![found containsIndex:i]) [missing addObject:missing.count < 5 ? [base.lastPathComponent stringByAppendingFormat:@".%03lu", i] : @"…"];
        FAIL(MGError([NSString stringWithFormat:L(@"Missing: %@. Nothing was joined."), [missing componentsJoinedByString:@", "]]), 0);
    }
    int out = open(target.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
    if (out < 0) FAIL(MGPosixError(errno, target), 0);
    NSUInteger parts = 0;
    int code = 0;
    NSString *name = nil;
    while (!code) {
        name = [base stringByAppendingFormat:@".%03lu", parts + 1];
        int in = open(name.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (in < 0) { if (errno != ENOENT || parts < last) code = errno; break; }
        code = ReadChunks(in, INT64_MAX, ^int(const uint8_t *bytes, size_t n) { return WriteAll(out, bytes, n); });
        close(in);
        parts++;
    }
    if (close(out) && !code) code = errno;
    if (code) { unlink(target.fileSystemRepresentation); FAIL(MGPosixError(code, name), 0); }
    return parts;
}

#pragma mark Search

/// Case-insensitive search for an ASCII needle in raw bytes. `needle` must be lower case.
static BOOL ContainsASCII(const uint8_t *hay, size_t n, const char *needle, size_t m) {
    uint8_t low = (uint8_t)needle[0], up = (uint8_t)toupper(low);
    for (size_t i = 0; i + m <= n; i++) {
        if (hay[i] != low && hay[i] != up) continue;
        size_t k = 1;
        while (k < m && tolower(hay[i + k]) == needle[k]) k++;
        if (k == m) return YES;
    }
    return NO;
}

+ (BOOL)file:(NSString *)path size:(int64_t)size containsText:(NSString *)text {
    if (size <= 0 || size > SearchTextLimit) return NO;
    NSData *data = [NSData dataWithContentsOfFile:path];
    return data && [self data:data containsText:text];
}
+ (int64_t)largestSearched { return SearchTextLimit; }

+ (BOOL)name:(NSString *)file fits:(NSString *)name {
    if ([name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?"]].length)
        return !fnmatch(name.precomposedStringWithCanonicalMapping.UTF8String, file.precomposedStringWithCanonicalMapping.UTF8String, FNM_CASEFOLD);
    return !name.length || [file rangeOfString:name options:NSCaseInsensitiveSearch].length > 0;
}

+ (BOOL)data:(NSData *)data containsText:(NSString *)text {
    const char *ascii = [text.lowercaseString cStringUsingEncoding:NSASCIIStringEncoding];
    if (ascii && ContainsASCII(data.bytes, data.length, ascii, strlen(ascii))) return YES;
    // Plain ASCII needles are settled above, unless the file is UTF-16.
    const uint8_t *b = data.bytes;
    BOOL wide = data.length > 1 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF));
    if (ascii && !wide) return NO;
    return [[self textFromData:data encoding:NULL] rangeOfString:text options:NSCaseInsensitiveSearch].location != NSNotFound;
}

+ (void)search:(NSString *)folder name:(NSString *)name text:(NSString *)text limit:(NSUInteger)limit
     cancelled:(BOOL (^)(void))cancelled found:(void (^)(NSArray<MGItem *> *))found {
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    BOOL pattern = [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?"]].length > 0;
    const char *glob = pattern ? name.precomposedStringWithCanonicalMapping.UTF8String : NULL;
    NSMutableArray<NSString *> *stack = [NSMutableArray arrayWithObject:folder];
    NSMutableArray<MGItem *> *batch = [NSMutableArray array];
    __block NSUInteger total = 0;
    CFAbsoluteTime sent = CFAbsoluteTimeGetCurrent();
    BOOL root = YES;
    while (stack.count && total < limit && !(cancelled && cancelled())) {
        @autoreleasepool {
            NSString *current = stack.lastObject;
            [stack removeLastObject];
            int fd = open(current.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (root ? 0 : O_NOFOLLOW));
            root = NO;
            if (fd < 0) continue;
            MGEnumerateDirectory(fd, ^BOOL(const MGEntry *e) {
                NSString *file = [NSString stringWithUTF8String:e->name];
                if (!file) return YES;
                if (e->type == VDIR) { [stack addObject:[current stringByAppendingPathComponent:file]]; return YES; }
                if (glob ? fnmatch(glob, file.precomposedStringWithCanonicalMapping.UTF8String, FNM_CASEFOLD) != 0
                         : name.length && [file rangeOfString:name options:NSCaseInsensitiveSearch].location == NSNotFound) return YES;
                if (text.length && (e->type != VREG || ![self file:[current stringByAppendingPathComponent:file] size:e->size containsText:text])) return !(cancelled && cancelled());
                MGItem *it = [MGItem itemWithName:file directory:current folder:NO];
                it->size = e->size;
                it->sizeKnown = YES;
                it->inCloud = (e->flags & SF_DATALESS) != 0;
                it->modified = e->modified;
                [it prepareSortKey];
                [batch addObject:it];
                return ++total < limit;
            });
            close(fd);
            if (batch.count && CFAbsoluteTimeGetCurrent() - sent > 0.15) {
                found(batch.copy);
                [batch removeAllObjects];
                sent = CFAbsoluteTimeGetCurrent();
            }
        }
    }
    if (batch.count) found(batch);
}

+ (NSArray<NSArray<MGItem *> *> *)duplicatesIn:(NSArray<MGItem *> *)items {
    NSMutableDictionary<NSNumber *, NSMutableArray<MGItem *> *> *bySize = [NSMutableDictionary dictionary];
    NSMutableSet *seen = [NSMutableSet set];
    for (MGItem *it in items) {
        if (it->isFolder || it->isRemote || it->size <= 0 || [seen containsObject:it.path]) continue;
        [seen addObject:it.path];
        NSMutableArray *group = bySize[@(it->size)] ?: (bySize[@(it->size)] = [NSMutableArray array]);
        [group addObject:it];
    }
    NSMutableArray *result = [NSMutableArray array];
    for (NSArray<MGItem *> *group in bySize.allValues) {
        if (group.count < 2) continue;
        NSMutableDictionary<NSString *, NSMutableArray *> *byDigest = [NSMutableDictionary dictionary];
        for (MGItem *it in group) {
            NSString *digest = [self sha256:it.path md5:NULL error:nil];
            if (!digest) continue;
            NSMutableArray *same = byDigest[digest] ?: (byDigest[digest] = [NSMutableArray array]);
            [same addObject:it];
        }
        for (NSArray *same in byDigest.allValues) if (same.count > 1) [result addObject:same];
    }
    [result sortUsingComparator:^NSComparisonResult(NSArray<MGItem *> *a, NSArray<MGItem *> *b) {
        int64_t x = a[0]->size, y = b[0]->size;
        return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
    }];
    return result;
}

#pragma mark Text

+ (NSString *)export:(NSArray<MGItem *> *)items format:(NSString *)format {
    BOOL csv = [format isEqualToString:@"csv"], md = [format isEqualToString:@"md"];
    // Excel recognises UTF-8 in a CSV file only by the byte order mark.
    NSMutableString *s = [NSMutableString stringWithString:csv ? @"\uFEFFName,Ext,SizeBytes,Modified,Path\n" : md ? @"| Name | Ext | Size | Modified |\n|---|---|---:|---|\n" : @""];
    NSString *(^quote)(NSString *) = ^(NSString *t) {
        return [NSString stringWithFormat:@"\"%@\"", [t stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
    };
    for (MGItem *it in items) {
        if (it->isParent) continue;
        NSString *size = [it.sizeText stringByReplacingOccurrencesOfString:@"," withString:@"."];   // the file is the same in every language
        if (csv) [s appendFormat:@"%@,%@,%lld,%@,%@\n", quote(it->name), quote(it->extension), it->size, it.modifiedText, quote(it.path)];
        else if (md) [s appendFormat:@"| %@ | %@ | %@ | %@ |\n", [it->name stringByReplacingOccurrencesOfString:@"|" withString:@"\\|"], it->extension, size, it.modifiedText];
        else [s appendFormat:@"%10s  %16s  %@\n", size.UTF8String, it.modifiedText.UTF8String, it->name];
    }
    return s;
}

+ (NSArray<NSArray<NSString *> *> *)metadataOf:(NSString *)path {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st)) return @[@[L(@"File"), @(strerror(errno))]];
    NSDateFormatter *date = [NSDateFormatter new];
    date.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *(^when)(time_t) = ^(time_t t) { return [date stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]]; };
    char mode[12];
    strmode(st.st_mode, mode);
    struct passwd *owner = getpwuid(st.st_uid);
    NSMutableArray *rows = [NSMutableArray array];
    void (^row)(NSString *, NSString *) = ^(NSString *label, id value) { if (value) [rows addObject:@[label, [value description]]]; };
    row(L(@"File"), path.lastPathComponent);
    row(L(@"Size"), st.st_size < 1024 ? MGFormatBytes(st.st_size) : [NSString stringWithFormat:@"%@ (%lld B)", MGFormatBytes(st.st_size), st.st_size]);
    row(L(@"Created"), when(st.st_birthtime));
    row(L(@"Modified"), when(st.st_mtime));
    row(L(@"Permissions"), [NSString stringWithFormat:@"%s %s", mode, owner ? owner->pw_name : ""]);

    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    NSDictionary *image = source ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL)) : nil;
    if (source) CFRelease(source);
    if (image[@"PixelWidth"]) {
        NSDictionary *exif = image[@"{Exif}"], *tiff = image[@"{TIFF}"], *gps = image[@"{GPS}"];
        row(L(@"Dimensions"), [NSString stringWithFormat:@"%@ × %@ px", image[@"PixelWidth"], image[@"PixelHeight"]]);
        row(@"DPI", image[@"DPIWidth"]);
        row(L(@"Color profile"), image[@"ProfileName"]);
        row(L(@"Date taken"), exif[@"DateTimeOriginal"]);
        row(L(@"Camera make"), tiff[@"Make"]);
        row(L(@"Camera model"), tiff[@"Model"]);
        row(L(@"Lens"), exif[@"LensModel"]);
        double exposure = [exif[@"ExposureTime"] doubleValue];
        if (exposure > 0) row(L(@"Exposure"), MGDecimal([NSString stringWithFormat:exposure < 1 ? @"1/%.0f s" : @"%.1f s", exposure < 1 ? 1 / exposure : exposure]));
        if (exif[@"FNumber"]) row(L(@"Aperture"), MGDecimal([NSString stringWithFormat:@"f/%@", exif[@"FNumber"]]));
        row(@"ISO", [exif[@"ISOSpeedRatings"] firstObject]);
        if (gps[@"Latitude"]) row(@"GPS", [NSString stringWithFormat:@"%@ %@, %@ %@", gps[@"Latitude"], gps[@"LatitudeRef"] ?: @"", gps[@"Longitude"], gps[@"LongitudeRef"] ?: @""]);
    }
    return rows;
}

+ (NSString *)stripDiacritics:(NSString *)text {
    NSMutableString *s = text.mutableCopy;
    CFStringTransform((__bridge CFMutableStringRef)s, NULL, kCFStringTransformStripCombiningMarks, false);
    // Unicode treats the stroke as part of the letter, not as a mark.
    [s replaceOccurrencesOfString:@"ł" withString:@"l" options:NSLiteralSearch range:NSMakeRange(0, s.length)];
    [s replaceOccurrencesOfString:@"Ł" withString:@"L" options:NSLiteralSearch range:NSMakeRange(0, s.length)];
    return s;
}

+ (NSString *)textFromData:(NSData *)data encoding:(NSStringEncoding *)encoding {
    NSString *text = nil;
    NSStringEncoding used = NSUTF8StringEncoding;
    const uint8_t *b = data.bytes;
    if (data.length > 1 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF)))
        text = [[NSString alloc] initWithData:data encoding:used = NSUTF16StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:data encoding:used = NSUTF8StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:data encoding:used = NSWindowsCP1250StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:data encoding:used = NSISOLatin1StringEncoding];
    if (encoding) *encoding = used;
    return text ?: @"";
}

@end
