#import "MGWebKept.h"
#import <copyfile.h>
#import <sys/clonefile.h>
#import <sys/stat.h>

@implementation MGWebChange
+ (instancetype)at:(NSString *)path before:(NSString *)before after:(NSString *)after lost:(BOOL)lost {
    MGWebChange *c = [self new];
    c->_path = [path copy]; c->_before = [before copy]; c->_after = [after copy]; c->_lost = lost;
    return c;
}
@end
@interface MGWebSending ()
@property NSDate *when;
@property MGWebKind kind;
@property NSArray<MGWebChange *> *changes;
@end
@implementation MGWebSending
@end

@implementation MGWebKept { MGWeb *_web; NSString *_folder, *_log; }

+ (instancetype)of:(MGWeb *)web {
    static NSMapTable<MGWeb *, MGWebKept *> *all;
    @synchronized (MGWebKept.class) {
        if (!all) all = [NSMapTable strongToStrongObjectsMapTable];
        MGWebKept *k = [all objectForKey:web];
        if (k) return k;
        k = [self new];
        k->_web = web;
        k->_folder = [web.place stringByAppendingPathComponent:@"versions"];
        k->_log = [web.place stringByAppendingPathComponent:@"history"];
        [all setObject:k forKey:web];
        return k;
    }
}

- (NSString *)placeOf:(NSString *)sum { return [_folder stringByAppendingPathComponent:sum]; }
- (NSString *)fileOf:(NSString *)sum {
    if (!sum.length) return nil;
    NSString *path = [self placeOf:sum];
    return access(path.fileSystemRepresentation, R_OK) ? nil : path;
}

- (NSString *)keep:(NSString *)file sum:(NSString *)sum {
    if (!sum && !(sum = MGWebSum(file))) return nil;
    @synchronized (self) {
        NSString *path = [self placeOf:sum], *part = [path stringByAppendingString:@".new"];
        if ([self fileOf:sum]) return sum;
        [NSFileManager.defaultManager createDirectoryAtPath:_folder withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
        const char *from = file.fileSystemRepresentation, *to = part.fileSystemRepresentation;
        unlink(to);
        if (clonefile(from, to, CLONE_NOFOLLOW) && copyfile(from, to, NULL, COPYFILE_DATA)) { unlink(to); return nil; }
        chmod(to, 0600);
        // The file could have changed since somebody counted its sum.
        if (![MGWebSum(part) isEqualToString:sum] || rename(to, path.fileSystemRepresentation)) { unlink(to); return nil; }
        return sum;
    }
}

static id Or(id value) { return value ?: NSNull.null; }
static NSString *Text(id value) { return [value isKindOfClass:NSString.class] ? value : nil; }

- (NSData *)lineOf:(MGWebSending *)s {
    NSMutableArray *rows = [NSMutableArray array];
    for (MGWebChange *c in s.changes) [rows addObject:@[c.path, Or(c.before), Or(c.after), @(c.lost)]];
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:@[@((int64_t)s.when.timeIntervalSince1970), @(s.kind), rows] options:0 error:nil] mutableCopy];
    [line appendBytes:"\n" length:1];
    return line;
}

- (void)note:(NSArray<MGWebChange *> *)changes kind:(MGWebKind)kind {
    if (!changes.count) return;
    MGWebSending *s = [MGWebSending new];
    s.when = [NSDate date];
    s.kind = kind;
    s.changes = changes;
    NSData *line = [self lineOf:s];
    @synchronized (self) {
        [NSFileManager.defaultManager createDirectoryAtPath:_web.place withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
        int fd = open(_log.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
        if (fd >= 0) { write(fd, line.bytes, line.length); close(fd); }
    }
}

- (NSArray<MGWebSending *> *)history {
    NSData *data;
    @synchronized (self) { data = [NSData dataWithContentsOfFile:_log]; }
    NSMutableArray<MGWebSending *> *all = [NSMutableArray array];
    const char *at = data.bytes, *end = at + data.length;
    for (const char *stop; at < end && (stop = memchr(at, '\n', end - at)); at = stop + 1) @autoreleasepool {
        NSArray *row = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)at length:stop - at freeWhenDone:NO] options:0 error:nil];
        if (![row isKindOfClass:NSArray.class] || row.count < 3 || ![row[0] isKindOfClass:NSNumber.class] || ![row[1] isKindOfClass:NSNumber.class] || ![row[2] isKindOfClass:NSArray.class]) continue;
        MGWebSending *s = [MGWebSending new];
        s.when = [NSDate dateWithTimeIntervalSince1970:[row[0] doubleValue]];
        s.kind = [row[1] unsignedCharValue];
        NSMutableArray *changes = [NSMutableArray array];
        for (NSArray *c in row[2]) if ([c isKindOfClass:NSArray.class] && c.count > 3 && Text(c[0])) [changes addObject:[MGWebChange at:c[0] before:Text(c[1]) after:Text(c[2]) lost:[c[3] isEqual:@YES]]];
        s.changes = changes;
        [all addObject:s];
    }
    return all.reverseObjectEnumerator.allObjects;
}

static int64_t SizeOf(NSString *path) { struct stat st; return stat(path.fileSystemRepresentation, &st) ? 0 : st.st_size; }

- (int64_t)size {
    int64_t all = 0;
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:_folder error:nil]) all += SizeOf([_folder stringByAppendingPathComponent:f]);
    return all;
}

- (void)tidy { [self tidyFrom:[NSDate dateWithTimeIntervalSinceNow:-30 * 86400.0] most:500 << 20]; }
- (void)clear { [self tidyFrom:NSDate.distantFuture most:0]; }

- (void)tidyFrom:(NSDate *)oldest most:(int64_t)most {
    @synchronized (self) {
        NSArray<MGWebSending *> *all = self.history;
        NSMutableSet<NSString *> *stay = [NSMutableSet set], *counted = [NSMutableSet set];
        for (MGWebEntry *e in _web.record.all.allValues) if (e->sum) [stay addObject:e->sum];
        NSMutableArray<MGWebSending *> *rest = [NSMutableArray array];
        int64_t bytes = 0;
        for (MGWebSending *s in all) {
            if ([s.when compare:oldest] == NSOrderedAscending) break;
            for (MGWebChange *c in s.changes) for (NSString *sum in @[c.before ?: @"", c.after ?: @""]) if (sum.length && ![counted containsObject:sum]) { [counted addObject:sum]; bytes += SizeOf([self placeOf:sum]); }
            if (bytes > most) break;
            [rest addObject:s];
        }
        for (MGWebSending *s in rest) for (MGWebChange *c in s.changes) { if (c.before) [stay addObject:c.before]; if (c.after) [stay addObject:c.after]; }
        if (rest.count < all.count) {
            NSMutableData *data = [NSMutableData data];
            for (MGWebSending *s in rest.reverseObjectEnumerator) [data appendData:[self lineOf:s]];
            if ([data writeToFile:_log options:NSDataWritingAtomic error:nil]) chmod(_log.fileSystemRepresentation, 0600);
        }
        for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:_folder error:nil]) if (![stay containsObject:f]) unlink([_folder stringByAppendingPathComponent:f].fileSystemRepresentation);
    }
}
@end
