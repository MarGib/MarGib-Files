#import "NCTools.h"
#import "NCDirectory.h"
#import "NCFileOps.h"
#import "NCLocalization.h"
#import "NCProcess.h"
#import <CommonCrypto/CommonCrypto.h>
#import <CommonCrypto/CommonRandom.h>
#import <ImageIO/ImageIO.h>
#import <fcntl.h>
#import <fnmatch.h>
#import <pwd.h>
#import <sys/resource.h>
#import <sys/stat.h>
#import <sys/vnode.h>

enum { ChunkSize = 1 << 20, HeaderSize = kCCBlockSizeAES128 * 2, KeyRounds = 100000, SearchTextLimit = 2 << 20 };

#define FAIL(e, value) do { NSError *_e = (e); if (error) *error = _e; return value; } while (0)

/// Feeds a file to `use` in chunks. Returns 0, errno, or the first non-zero value `use` returns.
static int ReadChunks(int fd, int (^use)(const uint8_t *bytes, size_t n)) {
    uint8_t *buffer = malloc(ChunkSize);
    ssize_t n;
    int code = 0;
    while (!code && (n = read(fd, buffer, ChunkSize))) {
        if (n < 0) { if (errno == EINTR) continue; code = errno; }
        else code = use(buffer, (size_t)n);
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

@implementation NCTools

#pragma mark Checksums

+ (NSString *)sha256:(NSString *)path md5:(NSString **)md5 error:(NSError **)error {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) FAIL(NCPosixError(errno, path), nil);
    CC_SHA256_CTX sha;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"   // MD5 is offered for comparing, not for security
    CC_MD5_CTX md;
    CC_SHA256_CTX *shaRef = &sha;
    CC_MD5_CTX *mdRef = md5 ? &md : NULL;
    CC_SHA256_Init(&sha);
    CC_MD5_Init(&md);
    int code = ReadChunks(fd, ^int(const uint8_t *bytes, size_t n) {
        CC_SHA256_Update(shaRef, bytes, (CC_LONG)n);
        if (mdRef) CC_MD5_Update(mdRef, bytes, (CC_LONG)n);
        return 0;
    });
    close(fd);
    if (code) FAIL(NCPosixError(code, path), nil);
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    if (md5) { CC_MD5_Final(digest, &md); *md5 = Hex(digest, CC_MD5_DIGEST_LENGTH); }
#pragma clang diagnostic pop
    CC_SHA256_Final(digest, &sha);
    return Hex(digest, CC_SHA256_DIGEST_LENGTH);
}

+ (NSInteger)createManifest:(NSString *)manifest forFolder:(NSString *)folder error:(NSError **)error {
    NSMutableArray *items = [NCDirectory list:folder showHidden:NO error:error];
    [NCDirectory sort:items by:NCSortName ascending:YES];
    NSMutableString *text = [NSMutableString string];
    NSInteger count = 0;
    for (NCItem *it in items) {
        if (it->isFolder || [it.path isEqualToString:manifest]) continue;
        NSString *digest = [self sha256:it.path md5:NULL error:error];
        if (!digest) return -1;
        [text appendFormat:@"%@  %@\n", digest, it->name];
        count++;
    }
    return [text writeToFile:manifest atomically:YES encoding:NSUTF8StringEncoding error:error] ? count : -1;
}

+ (BOOL)verifyManifest:(NSString *)manifest ok:(NSUInteger *)ok failed:(NSUInteger *)failed missing:(NSUInteger *)missing error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:manifest options:0 error:error];
    if (!data) return NO;
    NSString *text = [self textFromData:data encoding:NULL];
    NSString *folder = manifest.stringByDeletingLastPathComponent;
    NSCharacterSet *hex = [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet;
    NSUInteger good = 0, bad = 0, gone = 0;
    for (NSString *raw in [text componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        // Manifests written on Windows start with a byte order mark.
        NSString *line = [raw stringByReplacingOccurrencesOfString:@"\uFEFF" withString:@""];
        if (line.length < 66 || [[line substringToIndex:64] rangeOfCharacterFromSet:hex].length) continue;
        NSString *name = [[line substringFromIndex:64] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([name hasPrefix:@"*"]) name = [name substringFromIndex:1];
        NSString *path = [folder stringByAppendingPathComponent:name];
        if (![NCFileOps exists:path]) { gone++; continue; }
        NSString *digest = [self sha256:path md5:NULL error:nil];
        if ([digest caseInsensitiveCompare:[line substringToIndex:64]] == NSOrderedSame && digest) good++; else bad++;
    }
    *ok = good; *failed = bad; *missing = gone;
    if (!(good + bad + gone)) FAIL(NCError(L(@"This is not a SHA-256 list.")), NO);
    return YES;
}

#pragma mark Encryption

// A file: 16 bytes of salt, 16 bytes of IV, AES-256-CBC. AES itself does not notice a wrong password or damage. So the
// salt starts with a mark, and the IV is a fingerprint of the content that only the right key can check. Older
// versions and the one for Windows read such files as before; in files without the mark only the end can be checked.
static const uint8_t Mark[4] = { 'M', 'G', 'F', '2' };

static void StartCheck(CCHmacContext *check, const uint8_t *key) {
    uint8_t own[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, key, kCCKeySizeAES256, "MarGib Files", 12, own);
    CCHmacInit(check, kCCHmacAlgSHA256, own, sizeof own);
    memset_s(own, sizeof own, 0, sizeof own);
}

+ (BOOL)crypt:(CCOperation)operation from:(NSString *)source to:(NSString *)target password:(NSString *)password error:(NSError **)error {
    if ([NCFileOps exists:target]) FAIL(NCPosixError(EEXIST, target), NO);
    int in = open(source.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (in < 0) FAIL(NCPosixError(errno, source), NO);
    NSError *(^damaged)(void) = ^{ return NCError(L(@"Wrong password or damaged file.")); };

    uint8_t header[HeaderSize], key[kCCKeySizeAES256];
    if (operation == kCCEncrypt) { CCRandomGenerateBytes(header, sizeof header); memcpy(header, Mark, sizeof Mark); }
    else if (read(in, header, sizeof header) != sizeof header) { close(in); FAIL(damaged(), NO); }
    NSData *secret = [password dataUsingEncoding:NSUTF8StringEncoding];
    CCKeyDerivationPBKDF(kCCPBKDF2, secret.bytes, secret.length, header, kCCBlockSizeAES128, kCCPRFHmacAlgSHA256, KeyRounds, key, sizeof key);
    BOOL marked = !memcmp(header, Mark, sizeof Mark);
    __block CCHmacContext check;
    uint8_t print[CC_SHA256_DIGEST_LENGTH];
    StartCheck(&check, key);
    if (operation == kCCEncrypt) {
        int trouble = ReadChunks(in, ^int(const uint8_t *bytes, size_t n) { CCHmacUpdate(&check, bytes, n); return 0; });
        if (!trouble && lseek(in, 0, SEEK_SET)) trouble = errno;
        if (trouble) { close(in); memset_s(key, sizeof key, 0, sizeof key); FAIL(NCPosixError(trouble, source), NO); }
        CCHmacFinal(&check, print);
        memcpy(header + kCCBlockSizeAES128, print, kCCBlockSizeAES128);
        StartCheck(&check, key);
    }
    CCCryptorRef cryptor = NULL;
    // The end is checked here: macOS lets a wrong one pass.
    CCCryptorCreate(operation, kCCAlgorithmAES, operation == kCCEncrypt ? kCCOptionPKCS7Padding : 0, key, sizeof key, header + kCCBlockSizeAES128, &cryptor);
    memset_s(key, sizeof key, 0, sizeof key);

    NSString *temp = [target.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".nc-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    int out = open(temp.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0600);
    int code = out < 0 ? errno : 0;
    if (!code && operation == kCCEncrypt) code = WriteAll(out, header, sizeof header);
    uint8_t *buffer = malloc(ChunkSize + kCCBlockSizeAES128);
    __block struct { uint8_t of[kCCBlockSizeAES128]; } end;   // decrypted, but not written before it is known what of it belongs to the file
    __block size_t held = 0;
    if (!code) code = ReadChunks(in, ^int(const uint8_t *bytes, size_t n) {
        size_t produced = 0;
        if (operation == kCCEncrypt) CCHmacUpdate(&check, bytes, n);
        if (CCCryptorUpdate(cryptor, bytes, n, buffer, ChunkSize + kCCBlockSizeAES128, &produced)) return EIO;
        if (operation == kCCEncrypt || !produced) return WriteAll(out, buffer, produced);
        CCHmacUpdate(&check, end.of, held);
        int trouble = WriteAll(out, end.of, held);
        held = sizeof end;   // whole blocks only
        CCHmacUpdate(&check, buffer, produced - held);
        memcpy(end.of, buffer + produced - held, held);
        return trouble ?: WriteAll(out, buffer, produced - held);
    });
    NSError *failure = nil;
    size_t last = 0;
    if (code) failure = NCPosixError(code, target);
    else if (CCCryptorFinal(cryptor, buffer, ChunkSize, &last)) failure = damaged();
    else if (operation == kCCDecrypt) {
        uint8_t extra = held ? end.of[held - 1] : 0;
        BOOL right = extra > 0 && extra <= held;
        for (int i = 0; i < extra && right; i++) right = end.of[held - 1 - i] == extra;
        if (right) { CCHmacUpdate(&check, end.of, held - extra); CCHmacFinal(&check, print); }
        if (!right || (marked && memcmp(print, header + kCCBlockSizeAES128, kCCBlockSizeAES128))) failure = damaged();
        else if ((code = WriteAll(out, end.of, held - extra))) failure = NCPosixError(code, target);
    }
    else if (CCHmacFinal(&check, print), memcmp(print, header + kCCBlockSizeAES128, kCCBlockSizeAES128)) failure = NCPosixError(EBUSY, source);   // it changed meanwhile
    else if ((code = WriteAll(out, buffer, last))) failure = NCPosixError(code, target);
    free(buffer);
    CCCryptorRelease(cryptor);
    close(in);
    if (out >= 0 && close(out) && !failure) failure = NCPosixError(errno, target);
    if (!failure) [NCFileOps rename:temp to:target error:&failure];
    if (failure) { unlink(temp.fileSystemRepresentation); FAIL(failure, NO); }
    return YES;
}

+ (BOOL)encrypt:(NSString *)source to:(NSString *)target password:(NSString *)password error:(NSError **)error {
    return [self crypt:kCCEncrypt from:source to:target password:password error:error];
}

+ (BOOL)decrypt:(NSString *)source to:(NSString *)target password:(NSString *)password error:(NSError **)error {
    return [self crypt:kCCDecrypt from:source to:target password:password error:error];
}

#pragma mark Split and join

+ (NSUInteger)split:(NSString *)path into:(NSString *)folder partSize:(int64_t)partSize error:(NSError **)error {
    int in = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (in < 0 || fstat(in, &st)) FAIL(NCPosixError(errno, path), 0);
    int64_t parts = MAX(1, (st.st_size + partSize - 1) / partSize);
    NSString *base = [folder stringByAppendingPathComponent:path.lastPathComponent];
    if (parts > 999) { close(in); FAIL(NCError(L(@"That would make more than 999 parts. Choose a larger size.")), 0); }

    NSMutableArray<NSString *> *written = [NSMutableArray array];
    uint8_t *buffer = malloc(ChunkSize);
    NSError *failure = nil;
    for (int64_t part = 1; part <= parts && !failure; part++) {
        NSString *name = [base stringByAppendingFormat:@".%03lld", part];
        int out = open(name.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
        if (out < 0) { failure = NCPosixError(errno, name); break; }
        [written addObject:name];
        for (int64_t left = partSize; left > 0 && !failure;) {
            ssize_t n = read(in, buffer, (size_t)MIN(left, ChunkSize));
            if (n <= 0) { if (n < 0) failure = NCPosixError(errno, path); break; }
            int code = WriteAll(out, buffer, (size_t)n);
            if (code) failure = NCPosixError(code, name);
            left -= n;
        }
        close(out);
    }
    free(buffer);
    close(in);
    if (failure) {
        for (NSString *name in written) unlink(name.fileSystemRepresentation);
        FAIL(failure, 0);
    }
    return written.count;
}

+ (NSUInteger)join:(NSString *)anyPart to:(NSString *)target error:(NSError **)error {
    NSString *suffix = anyPart.pathExtension, *base = anyPart.stringByDeletingPathExtension;
    if (suffix.length != 3 || suffix.integerValue < 1) FAIL(NCError(L(@"Select a part such as name.001.")), 0);
    int out = open(target.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
    if (out < 0) FAIL(NCPosixError(errno, target), 0);
    NSUInteger parts = 0;
    int code = 0;
    NSString *name = nil;
    while (!code) {
        name = [base stringByAppendingFormat:@".%03lu", parts + 1];
        int in = open(name.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (in < 0) { if (errno != ENOENT || !parts) code = errno; break; }
        code = ReadChunks(in, ^int(const uint8_t *bytes, size_t n) { return WriteAll(out, bytes, n); });
        close(in);
        parts++;
    }
    close(out);
    if (code) { unlink(target.fileSystemRepresentation); FAIL(NCPosixError(code, name), 0); }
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
    if (!data) return NO;
    const char *ascii = [text.lowercaseString cStringUsingEncoding:NSASCIIStringEncoding];
    if (ascii && ContainsASCII(data.bytes, data.length, ascii, strlen(ascii))) return YES;
    // Plain ASCII needles are settled above, unless the file is UTF-16.
    const uint8_t *b = data.bytes;
    BOOL wide = data.length > 1 && ((b[0] == 0xFF && b[1] == 0xFE) || (b[0] == 0xFE && b[1] == 0xFF));
    if (ascii && !wide) return NO;
    return [[self textFromData:data encoding:NULL] rangeOfString:text options:NSCaseInsensitiveSearch].location != NSNotFound;
}

+ (void)search:(NSString *)folder name:(NSString *)name text:(NSString *)text limit:(NSUInteger)limit
     cancelled:(BOOL (^)(void))cancelled found:(void (^)(NSArray<NCItem *> *))found {
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    BOOL pattern = [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?"]].length > 0;
    const char *glob = pattern ? name.precomposedStringWithCanonicalMapping.UTF8String : NULL;
    NSMutableArray<NSString *> *stack = [NSMutableArray arrayWithObject:folder];
    NSMutableArray<NCItem *> *batch = [NSMutableArray array];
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
            NCEnumerateDirectory(fd, ^BOOL(const NCEntry *e) {
                NSString *file = [NSString stringWithUTF8String:e->name];
                if (!file) return YES;
                if (e->type == VDIR) { [stack addObject:[current stringByAppendingPathComponent:file]]; return YES; }
                if (glob ? fnmatch(glob, file.precomposedStringWithCanonicalMapping.UTF8String, FNM_CASEFOLD) != 0
                         : name.length && [file rangeOfString:name options:NSCaseInsensitiveSearch].location == NSNotFound) return YES;
                if (text.length && (e->type != VREG || ![self file:[current stringByAppendingPathComponent:file] size:e->size containsText:text])) return !(cancelled && cancelled());
                NCItem *it = [NCItem itemWithName:file directory:current folder:NO];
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

+ (NSArray<NSArray<NCItem *> *> *)duplicatesIn:(NSArray<NCItem *> *)items {
    NSMutableDictionary<NSNumber *, NSMutableArray<NCItem *> *> *bySize = [NSMutableDictionary dictionary];
    NSMutableSet *seen = [NSMutableSet set];
    for (NCItem *it in items) {
        if (it->isFolder || it->isRemote || it->size <= 0 || [seen containsObject:it.path]) continue;
        [seen addObject:it.path];
        NSMutableArray *group = bySize[@(it->size)] ?: (bySize[@(it->size)] = [NSMutableArray array]);
        [group addObject:it];
    }
    NSMutableArray *result = [NSMutableArray array];
    for (NSArray<NCItem *> *group in bySize.allValues) {
        if (group.count < 2) continue;
        NSMutableDictionary<NSString *, NSMutableArray *> *byDigest = [NSMutableDictionary dictionary];
        for (NCItem *it in group) {
            NSString *digest = [self sha256:it.path md5:NULL error:nil];
            if (!digest) continue;
            NSMutableArray *same = byDigest[digest] ?: (byDigest[digest] = [NSMutableArray array]);
            [same addObject:it];
        }
        for (NSArray *same in byDigest.allValues) if (same.count > 1) [result addObject:same];
    }
    [result sortUsingComparator:^NSComparisonResult(NSArray<NCItem *> *a, NSArray<NCItem *> *b) {
        int64_t x = a[0]->size, y = b[0]->size;
        return x > y ? NSOrderedAscending : x < y ? NSOrderedDescending : NSOrderedSame;
    }];
    return result;
}

+ (BOOL)item:(NCItem *)item matches:(NSString *)pattern {
    pattern = [pattern stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (item->isParent || !pattern.length) return NO;
    unichar first = [pattern characterAtIndex:0];
    if (first == '>' || first == '<') {
        NSScanner *scanner = [NSScanner scannerWithString:[pattern substringFromIndex:1]];
        double value;
        if (![scanner scanDouble:&value]) return NO;
        NSString *unit = [[pattern substringFromIndex:1 + scanner.scanLocation] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].uppercaseString;
        NSUInteger power = [@[@"", @"KB", @"MB", @"GB"] indexOfObject:[unit isEqualToString:@"B"] ? @"" : unit];
        if (power == NSNotFound || !item->sizeKnown) return NO;
        double limit = value * pow(1024, power);
        return first == '>' ? item->size > limit : item->size < limit;
    }
    return !fnmatch(pattern.precomposedStringWithCanonicalMapping.UTF8String, item->name.precomposedStringWithCanonicalMapping.UTF8String, FNM_CASEFOLD);
}

#pragma mark Text

+ (NSString *)export:(NSArray<NCItem *> *)items format:(NSString *)format {
    BOOL csv = [format isEqualToString:@"csv"], md = [format isEqualToString:@"md"];
    // Excel recognises UTF-8 in a CSV file only by the byte order mark.
    NSMutableString *s = [NSMutableString stringWithString:csv ? @"\uFEFFName,Ext,SizeBytes,Modified,Path\n" : md ? @"| Name | Ext | Size | Modified |\n|---|---|---:|---|\n" : @""];
    NSString *(^quote)(NSString *) = ^(NSString *t) {
        return [NSString stringWithFormat:@"\"%@\"", [t stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
    };
    for (NCItem *it in items) {
        if (it->isParent) continue;
        if (csv) [s appendFormat:@"%@,%@,%lld,%@,%@\n", quote(it->name), quote(it->extension), it->size, it.modifiedText, quote(it.path)];
        else if (md) [s appendFormat:@"| %@ | %@ | %@ | %@ |\n", [it->name stringByReplacingOccurrencesOfString:@"|" withString:@"\\|"], it->extension, it.sizeText, it.modifiedText];
        else [s appendFormat:@"%10s  %16s  %@\n", it.sizeText.UTF8String, it.modifiedText.UTF8String, it->name];
    }
    return s;
}

+ (NSString *)metadataOf:(NSString *)path {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st)) return @(strerror(errno));
    NSDateFormatter *date = [NSDateFormatter new];
    date.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *(^when)(time_t) = ^(time_t t) { return [date stringFromDate:[NSDate dateWithTimeIntervalSince1970:t]]; };
    char mode[12];
    strmode(st.st_mode, mode);
    struct passwd *owner = getpwuid(st.st_uid);
    NSMutableString *s = [NSMutableString string];
    void (^row)(NSString *, NSString *) = ^(NSString *label, id value) { if (value) [s appendFormat:@"%@: %@\n", label, value]; };
    row(L(@"File"), path.lastPathComponent);
    row(L(@"Size"), [NSString stringWithFormat:@"%@ (%lld B)", NCFormatBytes(st.st_size), st.st_size]);
    row(L(@"Created"), when(st.st_birthtime));
    row(L(@"Modified"), when(st.st_mtime));
    row(L(@"Permissions"), [NSString stringWithFormat:@"%s %s", mode, owner ? owner->pw_name : ""]);

    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    NSDictionary *image = source ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL)) : nil;
    if (source) CFRelease(source);
    if (image[@"PixelWidth"]) {
        NSDictionary *exif = image[@"{Exif}"], *tiff = image[@"{TIFF}"], *gps = image[@"{GPS}"];
        [s appendFormat:@"\n[%@]\n", L(@"IMAGE")];
        row(L(@"Dimensions"), [NSString stringWithFormat:@"%@ × %@ px", image[@"PixelWidth"], image[@"PixelHeight"]]);
        row(@"DPI", image[@"DPIWidth"]);
        row(L(@"Color profile"), image[@"ProfileName"]);
        row(L(@"Date taken"), exif[@"DateTimeOriginal"]);
        row(L(@"Camera make"), tiff[@"Make"]);
        row(L(@"Camera model"), tiff[@"Model"]);
        row(L(@"Lens"), exif[@"LensModel"]);
        double exposure = [exif[@"ExposureTime"] doubleValue];
        if (exposure > 0) row(L(@"Exposure"), [NSString stringWithFormat:exposure < 1 ? @"1/%.0f s" : @"%.1f s", exposure < 1 ? 1 / exposure : exposure]);
        if (exif[@"FNumber"]) row(L(@"Aperture"), [NSString stringWithFormat:@"f/%@", exif[@"FNumber"]]);
        row(@"ISO", [exif[@"ISOSpeedRatings"] firstObject]);
        if (gps[@"Latitude"]) row(@"GPS", [NSString stringWithFormat:@"%@ %@, %@ %@", gps[@"Latitude"], gps[@"LatitudeRef"] ?: @"", gps[@"Longitude"], gps[@"LongitudeRef"] ?: @""]);
    }
    return s;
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

+ (NSString *)differenceBetween:(NSString *)left and:(NSString *)right error:(NSError **)error {
    NCProcess *p = [NCProcess run:@"/usr/bin/diff" arguments:@[@"-U", @"2", left, right] folder:nil input:nil];
    if (!p.status) return nil;
    if (p.status != 1) FAIL(NCError(p.errorText), nil);
    NSUInteger limit = 1 << 20;
    BOOL cut = p.output.length > limit;
    // Latin-1 as the last resort inside textFromData: a cut in the middle of a character must not lose the text.
    NSString *text = [self textFromData:cut ? [p.output subdataWithRange:NSMakeRange(0, limit)] : p.output encoding:NULL];
    return cut ? [text stringByAppendingString:@"\n…"] : text;
}
@end
