#import "MGPack.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGReader.h"
#import <dirent.h>
#import <fcntl.h>
#import <sys/stat.h>

@implementation MGPacking
@end

@implementation MGPack

static NSString *const Endings[] = { @"zip", @"7z", @"tar.gz", @"tar.xz", @"tar.zst" };
+ (NSString *)endingOf:(MGPackFormat)format { return Endings[format]; }
+ (BOOL)takesPassword:(MGPackFormat)format { return format == MGPackZip || format == MGPackSeven; }
+ (MGPackFormat)formatOf:(NSString *)name {
    name = name.lowercaseString;
    for (MGPackFormat f = 0; f < MGPackFormatCount; f++) if ([name hasSuffix:[@"." stringByAppendingString:Endings[f]]]) return f;
    NSNumber *shorter = @{ @"tgz": @(MGPackTarGz), @"txz": @(MGPackTarXz), @"tzst": @(MGPackTarZst) }[name.pathExtension];
    return shorter ? shorter.unsignedCharValue : MGPackFormatCount;
}

/// Compressing them again would only take time.
static BOOL IsCompressed(NSString *name) {
    static NSSet<NSString *> *endings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ endings = [NSSet setWithArray:[@"zip 7z rar gz tgz xz txz bz2 zst deb rpm jar apk dmg jpg jpeg png gif webp heic avif mp3 m4a aac ogg opus flac mp4 m4v mov mkv webm avi docx xlsx pptx odt ods odp epub mgenc ncenc" componentsSeparatedByString:@" "]]; });
    return [endings containsObject:name.pathExtension.lowercaseString];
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

static void Skip(NSMutableArray<NSString *> *skipped, NSString *path, int code) { [skipped addObject:[NSString stringWithFormat:@"%@: %s", path.lastPathComponent, strerror(code)]]; }

/// Adds one path and everything below it. What cannot be read is left out and named at the end. NO when the work is to stop.
static BOOL Add(NSString *path, NSString *name, NSMutableArray<MGPacking *> *items, NSMutableArray<NSString *> *skipped, BOOL (^stopped)(void)) {
    if (stopped()) return NO;
    MGPacking *it = [MGPacking new];
    it->path = path;
    it->name = name.precomposedStringWithCanonicalMapping;   // as other systems write it
    const char *p = path.fileSystemRepresentation;
    if (lstat(p, &it->st)) { Skip(skipped, path, errno); return YES; }
    if (S_ISLNK(it->st.st_mode)) {
        char target[PATH_MAX];
        ssize_t n = readlink(p, target, sizeof target);
        if (n < 0) { Skip(skipped, path, errno); return YES; }
        it->target = [[NSString alloc] initWithBytes:target length:(NSUInteger)n encoding:NSUTF8StringEncoding] ?: @"";
    } else if (!S_ISDIR(it->st.st_mode) && !S_ISREG(it->st.st_mode)) { Skip(skipped, path, EFTYPE); return YES; }
    [items addObject:it];
    if (!S_ISDIR(it->st.st_mode)) return YES;
    DIR *dir = opendir(p);
    if (!dir) { Skip(skipped, path, errno); return YES; }
    NSMutableArray<NSString *> *inside = [NSMutableArray array];
    for (struct dirent *e; (e = readdir(dir));) {
        const char *n = e->d_name;
        // What macOS writes for itself means nothing elsewhere.
        if (!strcmp(n, ".") || !strcmp(n, "..") || !strcmp(n, ".DS_Store") || !strncmp(n, "._", 2)) continue;
        NSString *child = [NSFileManager.defaultManager stringWithFileSystemRepresentation:n length:strlen(n)];
        if (child) [inside addObject:child];
    }
    closedir(dir);
    [inside sortUsingSelector:@selector(localizedStandardCompare:)];
    for (NSString *child in inside) @autoreleasepool {
        if (!Add([path stringByAppendingPathComponent:child], [name stringByAppendingFormat:@"/%@", child], items, skipped, stopped)) return NO;
    }
    return YES;
}

static NSMutableArray<MGPacking *> *List(NSArray<NSString *> *paths, NSMutableArray<NSString *> *skipped, BOOL (^stopped)(void)) {
    // A file inside a folder that is packed anyway is in the archive already.
    NSMutableOrderedSet<NSString *> *outer = [NSMutableOrderedSet orderedSet];
    NSSet<NSString *> *chosen = [NSSet setWithArray:paths];
    for (NSString *p in paths) {
        BOOL inside = NO;
        for (NSString *up = p.stringByDeletingLastPathComponent; up.length > 1 && !inside; up = up.stringByDeletingLastPathComponent) inside = [chosen containsObject:up];
        if (!inside) [outer addObject:p];
    }
    NSString *(^key)(NSString *) = ^(NSString *p) { return p.lastPathComponent.precomposedStringWithCanonicalMapping.lowercaseString; };
    NSCountedSet<NSString *> *names = [NSCountedSet set];
    for (NSString *p in outer) [names addObject:key(p)];
    NSString *common = [MGPack commonFolderOf:outer.array];
    NSMutableArray<MGPacking *> *items = [NSMutableArray array];
    for (NSString *p in outer) {
        BOOL alone = [names countForObject:key(p)] < 2;
        if (!Add(p, alone ? p.lastPathComponent : [p substringFromIndex:common.length > 1 ? common.length + 1 : 1], items, skipped, stopped)) return nil;
    }
    return items;
}

/// The same 40 bytes that the reader gives, the name and the target of a link.
static NSData *Head(MGPacking *it, const struct stat *st) {
    NSData *name = [it->name dataUsingEncoding:NSUTF8StringEncoding], *target = [it->target dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t h[40] = { 0 };
    BOOL file = S_ISREG(st->st_mode);
    h[4] = file ? 0 : S_ISDIR(st->st_mode) ? 1 : 2;
    h[5] = 6 | (file && IsCompressed(it->name) ? 16 : 0);
    h[6] = st->st_mode & 0xff;
    h[7] = st->st_mode >> 8 & 1;
    MGPutLong(h + 8, file ? (uint64_t)st->st_size : 0);
    MGPutLong(h + 16, (uint64_t)st->st_mtimespec.tv_sec);
    MGPutShort(h + 24, (uint32_t)st->st_mtimespec.tv_nsec);
    MGPutShort(h + 32, (uint32_t)name.length);
    MGPutShort(h + 36, (uint32_t)target.length);
    NSMutableData *all = [NSMutableData dataWithBytes:h length:sizeof h];
    [all appendData:name];
    if (target) [all appendData:target];
    return all;
}

/// Folders alone are no archive when all that was in them had to be left out.
static BOOL OnlyFolders(NSArray<MGPacking *> *items) {
    for (MGPacking *it in items) if (!S_ISDIR(it->st.st_mode)) return NO;
    return YES;
}

+ (NSString *)whyNot:(NSString *)path code:(int)code {
    // ESTALE stands for a file that has become shorter.
    return [NSString stringWithFormat:@"%@: %@", path.lastPathComponent, code == ESTALE ? L(@"The file became shorter while it was being read.") : @(strerror(code))];
}

/// Gives everything to the program. `bad` is a file that cannot be read, of which a part may be in the archive already.
+ (NSError *)write:(NSArray<MGPacking *> *)items to:(int)file format:(MGPackFormat)format strength:(MGPackStrength)strength password:(NSString *)password stopped:(BOOL (^)(void))stopped moved:(BOOL (^)(int64_t, NSString *))moved bad:(NSUInteger *)bad why:(int *)why {
    enum { Part = 1 << 18 };
    MGReader *w = [MGReader packTo:file cancelled:stopped];
    if (w->code) return w.error;
    NSData *secret = password.length ? [password dataUsingEncoding:NSUTF8StringEncoding] : nil;
    BOOL goes = !secret || [w send:'P' bytes:secret.bytes length:secret.length];
    goes = goes && [w send:'O' bytes:(uint8_t[]){ format, strength } length:2];
    char *buffer = malloc(Part);
    int64_t done = 0;
    for (NSUInteger i = 0; i < items.count && goes && *bad == NSNotFound; i++) @autoreleasepool {
        MGPacking *it = items[i];
        if (!S_ISREG(it->st.st_mode)) { NSData *h = Head(it, &it->st); goes = [w send:'E' bytes:h.bytes length:h.length]; continue; }
        struct stat st;
        int fd = open(it->path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK);
        if (fd < 0 || fstat(fd, &st) || !S_ISREG(st.st_mode)) { *bad = i; *why = errno ?: EFTYPE; if (fd >= 0) close(fd); break; }
        fcntl(fd, F_NOCACHE, st.st_size > 64 << 20);
        NSData *h = Head(it, &st);
        goes = [w send:'E' bytes:h.bytes length:h.length];
        // What is added to a file meanwhile stays out of the archive.
        for (int64_t left = st.st_size; left > 0 && goes;) {
            ssize_t n = read(fd, buffer, (size_t)MIN(left, Part));
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { *bad = i; *why = n ? errno : ESTALE; break; }
            left -= n;
            goes = [w send:'D' bytes:buffer length:(NSUInteger)n] && moved(done += n, it->name);
        }
        close(fd);
    }
    free(buffer);
    if (*bad != NSNotFound) { [w end]; return nil; }
    if (goes) [w send:'Q' bytes:NULL length:0];
    return [w finish];
}

/// Reads all of the new archive, so that a disk with a fault is noticed while the files are still there.
static BOOL Check(NSString *path, NSUInteger count, NSString *password, BOOL (^stopped)(void), BOOL (^moved)(double)) {
    MGReader *r = [MGReader start:@"test" parts:@[path] password:password numbers:nil cancelled:stopped];
    for (;;) {
        char kind = [r next];
        if (kind == 'P') { int64_t all = (int64_t)MGLong(r->body + 8); if (!moved(all ? (double)MGLong(r->body) / all : 0)) return NO; }
        else if (kind == 'Q') return MGShort(r->body) == count;
        else if (kind == 'X' || (kind == 'Z' && r->code)) return NO;
    }
}

+ (BOOL)pack:(NSArray<NSString *> *)paths to:(NSString *)path format:(MGPackFormat)format strength:(MGPackStrength)strength password:(NSString *)password
       moved:(BOOL (^)(int64_t, int64_t, NSString *))moved skipped:(NSArray<NSString *> **)skipped error:(NSError **)error {
    if ([MGFileOps exists:path]) { if (error) *error = MGPosixError(EEXIST, path); return NO; }
    if (![self takesPassword:format]) password = nil;
    NSMutableArray<NSString *> *left = [NSMutableArray array];
    __block int64_t done = 0, all = 0;
    __block BOOL stop = NO;
    __block NSString *name = @"";
    BOOL (^stopped)(void) = ^BOOL { return stop = stop || (moved && !moved(done, all, name)); };
    NSMutableArray<MGPacking *> *items = List(paths, left, stopped);
    if (!items) return NO;
    // Files that are only stored would break the others of a 7z into parts.
    if (format == MGPackSeven) [items sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MGPacking *a, MGPacking *b) {
        BOOL x = S_ISREG(a->st.st_mode) && IsCompressed(a->name), y = S_ISREG(b->st.st_mode) && IsCompressed(b->name);
        return x == y ? NSOrderedSame : x ? NSOrderedDescending : NSOrderedAscending;
    }];
    // On the disk of another computer it would be sent, fetched for the check, and sent again.
    BOOL far = [MGFileOps isFar:path.stringByDeletingLastPathComponent];
    NSString *temp = [far ? NSTemporaryDirectory() : path.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *failure = items.count && !(left.count && OnlyFolders(items)) ? nil : MGError(left.firstObject ?: L(@"The archive could not be made."));
    int file = failure ? -1 : open(temp.fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (!failure && file < 0) failure = MGPosixError(errno, temp.stringByDeletingLastPathComponent);
    while (!failure && !stop) {
        int64_t size = 0;
        for (MGPacking *it in items) if (S_ISREG(it->st.st_mode)) size += it->st.st_size;
        all = size * 2;
        done = 0;
        NSUInteger bad = NSNotFound;
        int why = 0;
        failure = [self write:items to:file format:format strength:strength password:password stopped:stopped moved:^BOOL(int64_t n, NSString *now) { done = n; name = now; return !stopped(); } bad:&bad why:&why];
        if (bad == NSNotFound) {
            name = path.lastPathComponent;
            if (!failure && !stop && !Check(temp, items.count, password, stopped, ^BOOL(double part) { done = size + (int64_t)(part * size); return !stopped(); }) && !stop)
                failure = MGError(L(@"The new archive could not be read back, so it was not kept."));
            break;
        }
        // This happens to a disk that breaks, or to a file that is just being written. Without it, from the beginning.
        [left addObject:[self whyNot:items[bad]->path code:why]];
        [items removeObjectAtIndex:bad];
        if (OnlyFolders(items)) failure = MGError(left.lastObject);
        else if (ftruncate(file, 0) || lseek(file, 0, SEEK_SET)) failure = MGPosixError(errno, temp);
    }
    if (file >= 0 && close(file) && !failure) failure = MGPosixError(errno, temp);
    if (!failure && !stop) { if (far) [MGFileOps copyFile:temp to:path replace:NO error:&failure]; else [MGFileOps rename:temp to:path error:&failure]; }
    if (failure || stop || far) unlink(temp.fileSystemRepresentation);
    if (skipped) *skipped = left;
    if (error && !stop) *error = failure;
    return !failure && !stop;
}
@end
