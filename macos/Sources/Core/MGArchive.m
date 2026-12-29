#import "MGArchive.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGTools.h"

@implementation MGArchiveEntry
- (BOOL)isFolder { return [self.name hasSuffix:@"/"]; }
@end

static uint64_t LE(const uint8_t *p, int bytes) {
    uint64_t v = 0;
    for (int i = bytes; i--;) v = v << 8 | p[i];
    return v;
}

@implementation MGArchive

/// Reads the central directory at the end of the file, including ZIP64. Every offset is checked: the file is untrusted.
+ (NSArray<MGArchiveEntry *> *)entriesOf:(NSString *)zip error:(NSError **)error {
    NSData *data = [NSData dataWithContentsOfFile:zip options:NSDataReadingMappedIfSafe error:error];
    if (!data) return nil;
    const uint8_t *b = data.bytes;
    uint64_t n = data.length, end = n;
    for (uint64_t i = n >= 22 ? n - 22 : 0, stop = n > 65557 ? n - 65557 : 0; n >= 22; i--) {
        if (LE(b + i, 4) == 0x06054b50) { end = i; break; }
        if (i == stop) break;
    }
    NSMutableArray *entries = [NSMutableArray array];
    if (end < n) {
        uint64_t count = LE(b + end + 10, 2), at = LE(b + end + 16, 4);
        if (end >= 20 && LE(b + end - 20, 4) == 0x07064b50) {
            uint64_t record = LE(b + end - 12, 8);
            if (n >= 56 && record <= n - 56 && LE(b + record, 4) == 0x06064b50) { count = LE(b + record + 32, 8); at = LE(b + record + 48, 8); }
        }
        for (uint64_t i = 0; i < count && n >= 46 && at <= n - 46 && LE(b + at, 4) == 0x02014b50; i++) {
            uint64_t nameLength = LE(b + at + 28, 2), extraLength = LE(b + at + 30, 2), commentLength = LE(b + at + 32, 2);
            if (at + 46 + nameLength + extraLength > n) break;
            MGArchiveEntry *e = [MGArchiveEntry new];
            uint64_t packed = LE(b + at + 20, 4), size = LE(b + at + 24, 4);
            const uint8_t *x = b + at + 46 + nameLength, *xEnd = x + extraLength;
            while (x + 4 <= xEnd) {
                uint64_t tag = LE(x, 2), length = LE(x + 2, 2);
                const uint8_t *v = x + 4, *vEnd = v + length;
                if (vEnd > xEnd) break;
                if (tag == 1) {
                    if (size == 0xFFFFFFFF && v + 8 <= vEnd) { size = LE(v, 8); v += 8; }
                    if (packed == 0xFFFFFFFF && v + 8 <= vEnd) packed = LE(v, 8);
                }
                x = vEnd;
            }
            e.name = [MGTools textFromData:[NSData dataWithBytes:b + at + 46 length:nameLength] encoding:NULL];
            e.size = (int64_t)size;
            e.packedSize = (int64_t)packed;
            [entries addObject:e];
            at += 46 + nameLength + extraLength + commentLength;
        }
        return entries;
    }
    if (error) *error = MGError(L(@"This is not a ZIP archive."));
    return nil;
}

/// The names in the archive, below the folder that each group starts from.
+ (NSDictionary<NSString *, NSArray<NSString *> *> *)groupsOf:(NSArray<NSString *> *)paths {
    NSMutableArray<NSString *> *outer = [NSMutableArray array];
    // A file inside a folder that is packed anyway is in the archive already.
    NSSet *chosen = [NSSet setWithArray:paths];
    for (NSString *p in paths) {
        BOOL inside = NO;
        for (NSString *up = p.stringByDeletingLastPathComponent; up.length > 1 && !inside; up = up.stringByDeletingLastPathComponent) inside = [chosen containsObject:up];
        if (!inside) [outer addObject:p];
    }
    NSMutableSet *names = [NSMutableSet set];
    for (NSString *p in outer) [names addObject:p.lastPathComponent.precomposedStringWithCanonicalMapping.lowercaseString];
    if (names.count < outer.count) {
        NSString *common = [self commonFolderOf:outer];
        NSUInteger skip = [common isEqualToString:@"/"] ? 1 : common.length + 1;
        NSMutableArray *below = [NSMutableArray array];
        for (NSString *p in outer) [below addObject:[p substringFromIndex:skip]];
        return @{ common: below };
    }
    NSMutableDictionary<NSString *, NSMutableArray *> *groups = [NSMutableDictionary dictionary];
    for (NSString *p in outer) {
        NSString *folder = p.stringByDeletingLastPathComponent;
        if (!groups[folder]) groups[folder] = [NSMutableArray array];
        [groups[folder] addObject:p.lastPathComponent];
    }
    return groups;
}

+ (NSString *)commonFolderOf:(NSArray<NSString *> *)paths {
    NSArray<NSString *> *common = paths.firstObject.stringByDeletingLastPathComponent.pathComponents;
    for (NSString *p in paths) {
        NSArray<NSString *> *parts = p.stringByDeletingLastPathComponent.pathComponents;
        NSUInteger n = 0;
        while (n < MIN(common.count, parts.count) && [common[n] isEqualToString:parts[n]]) n++;
        common = [common subarrayWithRange:NSMakeRange(0, n)];
    }
    return common.count ? [NSString pathWithComponents:common] : @"/";
}

+ (BOOL)pack:(NSArray<NSString *> *)paths to:(NSString *)zip error:(NSError **)error {
    enum { MostBytes = 200000 };   // of names in one call; macOS takes 1 MB together with the environment
    if ([MGFileOps exists:zip]) { if (error) *error = MGPosixError(EEXIST, zip); return NO; }
    NSString *temp = [zip.stringByDeletingLastPathComponent stringByAppendingPathComponent:[NSString stringWithFormat:@".mg-%@.zip", NSUUID.UUID.UUIDString]];
    __block NSError *failure;
    [[self groupsOf:paths] enumerateKeysAndObjectsUsingBlock:^(NSString *folder, NSArray<NSString *> *names, BOOL *stop) {
        for (NSUInteger i = 0; i < names.count && !failure;) {
            NSMutableArray *arguments = [@[@"-r", @"-q", @"-y", @"-X", temp] mutableCopy];
            // "./" keeps a name that starts with a dash from being taken for an option.
            for (NSUInteger bytes = 0; i < names.count && bytes < MostBytes; i++) {
                bytes += strlen(names[i].fileSystemRepresentation) + 16;
                [arguments addObject:[@"./" stringByAppendingString:names[i]]];
            }
            [arguments addObjectsFromArray:@[@"-x", @"*.DS_Store"]];
            MGProcess *p = [MGProcess run:@"/usr/bin/zip" arguments:arguments folder:folder input:nil];
            if (!p.status) continue;
            NSString *reason = p.errorText.length ? p.errorText : [[NSString alloc] initWithData:p.output encoding:NSUTF8StringEncoding];
            failure = MGError(reason.length ? reason : L(@"Packing failed."));
        }
        *stop = failure != nil;
    }];
    if (!failure) [MGFileOps rename:temp to:zip error:&failure];
    if (failure) unlink(temp.fileSystemRepresentation);
    if (error) *error = failure;
    return !failure;
}

+ (BOOL)unpack:(NSString *)zip entries:(NSArray<NSString *> *)entries to:(NSString *)folder error:(NSError **)error {
    if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    // bsdtar refuses "..", absolute paths and writing through symbolic links; -k keeps files that already exist.
    NSMutableArray *arguments = [@[@"-x", @"-k", @"-f", zip, @"-C", folder] mutableCopy];
    if (entries) [arguments addObject:@"--"];
    for (NSString *entry in entries) {
        NSMutableString *literal = [NSMutableString string];
        for (NSUInteger i = 0; i < entry.length; i++) {
            unichar c = [entry characterAtIndex:i];
            if (c == '*' || c == '?' || c == '[' || c == ']' || c == '\\') [literal appendString:@"\\"];
            [literal appendFormat:@"%C", c];
        }
        [arguments addObject:literal];
    }
    MGProcess *p = [MGProcess run:@"/usr/bin/tar" arguments:arguments folder:nil input:nil];
    if (!p.status) return YES;
    if (error) *error = MGError(p.errorText.length ? p.errorText : L(@"Unpacking failed."));
    return NO;
}
@end
