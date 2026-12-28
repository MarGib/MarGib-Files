#import "MGDirectory.h"
#import "MGPhoto.h"
#import <fcntl.h>
#import <os/lock.h>
#import <sys/attr.h>
#import <sys/mount.h>
#import <sys/resource.h>
#import <sys/stat.h>
#import <sys/vnode.h>

/// Reads the next packed attribute; the kernel aligns them to 4 bytes only, hence memcpy.
#define TAKE(p, var) (memcpy(&(var), (p), sizeof(var)), (p) += sizeof(var))

enum { BufferSize = 128 * 1024 };

/// Fills the buffer with the next records. Returns their number, 0 at the end, or -1 with errno.
static int ReadRecords(int fd, char *buffer) {
    struct attrlist want = {
        .bitmapcount = ATTR_BIT_MAP_COUNT,
        .commonattr = ATTR_CMN_RETURNED_ATTRS | ATTR_CMN_ERROR | ATTR_CMN_NAME | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME
                    | ATTR_CMN_FNDRINFO | ATTR_CMN_ACCESSMASK | ATTR_CMN_FLAGS,
        .fileattr = ATTR_FILE_DATALENGTH,
    };
    return getattrlistbulk(fd, &want, buffer, BufferSize, 0);
}

/// NO when `visit` wanted to stop.
static BOOL VisitRecords(const char *record, int count, BOOL (^visit)(const MGEntry *)) {
    for (int i = 0; i < count; i++) {
        const char *p = record;
        uint32_t length, error = 0;
        attribute_set_t got;
        MGEntry e = {0};
        TAKE(p, length);
        TAKE(p, got);
        if (got.commonattr & ATTR_CMN_ERROR) TAKE(p, error);
        if (got.commonattr & ATTR_CMN_NAME) {
            attrreference_t ref;
            const char *base = p;
            TAKE(p, ref);
            e.name = base + ref.attr_dataoffset;
        }
        if (got.commonattr & ATTR_CMN_OBJTYPE) TAKE(p, e.type);
        if (got.commonattr & ATTR_CMN_MODTIME) { struct timespec t; TAKE(p, t); e.modified = t.tv_sec; }
        if (got.commonattr & ATTR_CMN_FNDRINFO) {
            uint8_t info[32];
            TAKE(p, info);
            e.finderFlags = (uint16_t)(info[8] << 8 | info[9]);
        }
        if (got.commonattr & ATTR_CMN_ACCESSMASK) TAKE(p, e.mode);
        if (got.commonattr & ATTR_CMN_FLAGS) TAKE(p, e.flags);
        if (got.fileattr & ATTR_FILE_DATALENGTH) { off_t n; TAKE(p, n); e.size = n; }
        record += length;
        if (e.name && !error && !visit(&e)) return NO;
    }
    return YES;
}

int MGEnumerateDirectory(int fd, BOOL (^visit)(const MGEntry *)) {
    char *buffer = malloc(BufferSize);
    if (!buffer) return ENOMEM;
    int count;
    while ((count = ReadRecords(fd, buffer)) > 0 && VisitRecords(buffer, count, visit));
    int result = count < 0 ? errno : 0;
    free(buffer);
    return result;
}

static NSError *PosixError(int code, NSString *path) {
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:@{
        NSFilePathErrorKey: path, NSLocalizedDescriptionKey: @(strerror(code)) }];
}

@implementation MGInside
- (BOOL)differs { return different || unread; }
@end

@implementation MGDirectory

static os_unfair_lock sizeLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSNumber *> *sizeCache;
+ (void)initialize { if (self == MGDirectory.class) sizeCache = [NSMutableDictionary dictionary]; }

+ (NSArray<MGItem *> *)filter:(NSArray<MGItem *> *)items by:(BOOL (^)(MGItem *))test {
    // Large portions: handing items over one by one costs more than looking at them.
    enum { Portion = 4096 };
    NSUInteger count = items.count, kept = 0;
    if (!count) return items;
    __unsafe_unretained MGItem **all = (__unsafe_unretained MGItem **)malloc(count * sizeof *all);
    BOOL *pass = malloc(count);
    [items getObjects:all range:NSMakeRange(0, count)];
    dispatch_apply((count + Portion - 1) / Portion, DISPATCH_APPLY_AUTO, ^(size_t part) {
        @autoreleasepool {
            for (NSUInteger i = part * Portion, end = MIN(count, i + Portion); i < end; i++) pass[i] = test(all[i]);
        }
    });
    for (NSUInteger i = 0; i < count; i++) if (pass[i]) all[kept++] = all[i];
    NSArray *result = [NSArray arrayWithObjects:all count:kept];
    free(all);
    free(pass);
    return result;
}

/// nil for what stays hidden and for names that are not valid UTF-8.
static MGItem *ItemFor(const MGEntry *e, int fd, NSString *path, BOOL hidden) {
    BOOL invisible = e->name[0] == '.' || (e->flags & UF_HIDDEN) || (e->finderFlags & 0x4000);
    if (invisible && !hidden) return nil;
    NSString *name = [NSString stringWithUTF8String:e->name];
    if (!name) return nil;

    BOOL folder = e->type == VDIR;
    struct stat st;
    if (e->type == VLNK && !fstatat(fd, e->name, &st, 0)) folder = S_ISDIR(st.st_mode);

    MGItem *it = [MGItem itemWithName:name directory:path folder:folder];
    it->modified = e->modified;
    it->tag = (e->finderFlags >> 1) & 7;
    if (!folder) { it->size = e->size; it->sizeKnown = YES; it->inCloud = (e->flags & SF_DATALESS) != 0; }
    if (invisible) it->attributes |= MGAttrHidden;
    if (e->type == VLNK) it->attributes |= MGAttrLink;
    if (!(e->mode & 0222) || (e->flags & (UF_IMMUTABLE | SF_IMMUTABLE | SF_RESTRICTED))) it->attributes |= MGAttrReadOnly;
    if (e->type == VREG && (e->mode & 0111)) it->attributes |= MGAttrExecutable;
    [it prepareSortKey];
    return it;
}

+ (NSMutableArray<MGItem *> *)listTree:(NSString *)path showHidden:(BOOL)hidden cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSMutableArray<MGItem *> *items = [NSMutableArray arrayWithObject:[MGItem parentItemForDirectory:path remote:NO]];
    NSMutableArray<NSString *> *stack = [NSMutableArray arrayWithObject:path];
    // Folders that exist only in the cloud must not be downloaded for this.
    int policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    int code = 0;
    while (stack.count && !cancelled()) {
        @autoreleasepool {
            NSString *folder = stack.lastObject;
            BOOL top = folder == path;
            [stack removeLastObject];
            int fd = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (top ? 0 : O_NOFOLLOW));
            if (fd < 0) {
                if (top) code = errno;
                continue;   // a folder without permission inside the tree is left out
            }
            MGEnumerateDirectory(fd, ^BOOL(const MGEntry *e) {
                MGItem *it = ItemFor(e, fd, folder, hidden);
                if (e->type != VDIR || (it && it->isPackage)) { if (it) [items addObject:it]; }
                else if (it) [stack addObject:it.path];
                return YES;
            });
            close(fd);
        }
    }
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy);
    if (code && error) *error = PosixError(code, path);
    [self updateSizeRatios:items];
    return items;
}

+ (NSMutableArray<MGItem *> *)list:(NSString *)path showHidden:(BOOL)hidden error:(NSError **)error {
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    if (![path isEqualToString:@"/"]) [items addObject:[MGItem parentItemForDirectory:path remote:NO]];

    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) {
        if (error) *error = PosixError(errno, path);
        return items;
    }
    // The system hands out a folder from one thread only. In a large one the other cores make the items meanwhile.
    dispatch_group_t group = dispatch_group_create();
    dispatch_queue_t cores = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    NSMutableArray<NSMutableArray<MGItem *> *> *parts = [NSMutableArray array];
    int count, code = 0;
    for (;;) {
        char *buffer = malloc(BufferSize);
        count = buffer ? ReadRecords(fd, buffer) : -1;
        if (count <= 0) { code = count < 0 ? errno : 0; free(buffer); break; }
        NSMutableArray<MGItem *> *part = parts.count ? [NSMutableArray arrayWithCapacity:count] : items;
        [parts addObject:part];
        void (^make)(void) = ^{
            VisitRecords(buffer, count, ^BOOL(const MGEntry *e) {
                MGItem *it = ItemFor(e, fd, path, hidden);
                if (it) [part addObject:it];
                return YES;
            });
            free(buffer);
        };
        if (part == items) make(); else dispatch_group_async(group, cores, make);
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    for (NSMutableArray *part in parts) if (part != items) [items addObjectsFromArray:part];
    close(fd);
    if (code && error) *error = PosixError(code, path);

    os_unfair_lock_lock(&sizeLock);
    if (sizeCache.count)
        for (MGItem *it in items)
            if (it->isFolder && !it->isParent) {
                NSNumber *n = sizeCache[it.path];
                if (n) { it->size = n.longLongValue; it->sizeKnown = YES; }
            }
    os_unfair_lock_unlock(&sizeLock);
    [self updateSizeRatios:items];
    return items;
}

+ (void)updateSizeRatios:(NSArray<MGItem *> *)items {
    int64_t largest = 1;
    for (MGItem *it in items) largest = MAX(largest, it->size);
    for (MGItem *it in items) it->sizeRatio = it->size > 0 ? MAX(0.02, (double)it->size / largest) : 0;
}

+ (void)sort:(NSMutableArray<MGItem *> *)items by:(MGSortKey)key ascending:(BOOL)ascending { [self sort:items by:key ascending:ascending foldersFirst:NO]; }

+ (void)sort:(NSMutableArray<MGItem *> *)items by:(MGSortKey)key ascending:(BOOL)ascending foldersFirst:(BOOL)foldersFirst {
    int direction = ascending ? 1 : -1;
    [items sortWithOptions:NSSortConcurrent usingComparator:^NSComparisonResult(MGItem *a, MGItem *b) {
        if (a->isParent != b->isParent) return a->isParent ? NSOrderedAscending : NSOrderedDescending;
        if (foldersFirst && a->isFolder != b->isFolder) return a->isFolder ? NSOrderedAscending : NSOrderedDescending;
        int64_t x = 0, y = 0;
        switch (key) {
            case MGSortName:
            case MGSortExtension:
                if (a->isFolder != b->isFolder) return a->isFolder ? NSOrderedAscending : NSOrderedDescending;
                if (key == MGSortName) return direction * [a compareName:b];
                NSComparisonResult r = [a->extension compare:b->extension];
                return r ? direction * r : [a compareName:b];
            case MGSortSize: x = a->size; y = b->size; break;
            case MGSortModified: x = a->modified; y = b->modified; break;
            case MGSortKind: x = a->kind; y = b->kind; break;
            case MGSortAttributes: x = a->attributes; y = b->attributes; break;
        }
        if (x == y) return [a compareName:b];
        return x < y ? -direction : direction;
    }];
}

#pragma mark Folder sizes

/// Iterative walk that holds at most one descriptor at a time, so deep trees cannot exhaust them.
#pragma mark Folders that macOS guards with a question

+ (BOOL)hasFullAccess {
    static BOOL access;
    static dispatch_once_t once;   // macOS starts the program again when the switch is changed
    dispatch_once(&once, ^{
        // There is no call that tells. These folders open only with full access, and trying puts the program on the list in System Settings.
        for (NSString *name in @[@"Library/Safari", @"Library/Mail", @"Library/Messages"]) {
            int fd = open([NSHomeDirectory() stringByAppendingPathComponent:name].fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
            if (fd < 0) continue;
            close(fd);
            access = YES;
            break;
        }
    });
    return access;
}

static BOOL IsInside(NSString *path, NSString *folder) {
    return [path isEqualToString:folder] || [path hasPrefix:[folder isEqualToString:@"/"] ? folder : [folder stringByAppendingString:@"/"]];
}

static NSSet<NSString *> *allowed;
+ (NSSet<NSString *> *)allowedFolders { @synchronized (self) { return allowed ?: [NSSet set]; } }
+ (void)setAllowedFolders:(NSSet<NSString *> *)folders { @synchronized (self) { allowed = [folders copy]; } }

+ (BOOL)isGuarded:(NSString *)path {
    for (NSString *folder in self.allowedFolders) if (IsInside(path, folder)) return NO;
    if (IsInside(path, @"/Volumes")) return !self.hasFullAccess;
    for (NSString *name in @[@"Library", @"Desktop", @"Documents", @"Downloads", @"Pictures", @"Music", @"Movies"])
        if (IsInside(path, [NSHomeDirectory() stringByAppendingPathComponent:name])) return !self.hasFullAccess;
    return NO;
}

+ (BOOL)holdsGuarded:(NSString *)path { return [self isGuarded:path] || (IsInside(NSHomeDirectory(), path) && !self.hasFullAccess); }

+ (int64_t)measure:(NSString *)path cancelled:(BOOL (^)(void))cancelled { return [self measure:path files:NULL cancelled:cancelled]; }

+ (int64_t)measure:(NSString *)path files:(NSUInteger *)files cancelled:(BOOL (^)(void))cancelled {
    // Reading a folder that lives only in iCloud would otherwise download it.
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    __block int64_t total = 0;
    __block NSUInteger count = 0;
    dev_t volume = 0;
    NSMutableArray<NSString *> *stack = [NSMutableArray arrayWithObject:path];
    BOOL root = YES;
    while (stack.count) {
        if (cancelled && cancelled()) return -1;
        @autoreleasepool {
            NSString *folder = stack.lastObject;
            [stack removeLastObject];
            int fd = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | (root ? 0 : O_NOFOLLOW));
            if (fd < 0) { root = NO; continue; }
            struct stat st;
            fstat(fd, &st);
            if (root) { volume = st.st_dev; root = NO; }
            if (st.st_dev == volume)
                MGEnumerateDirectory(fd, ^BOOL(const MGEntry *e) {
                    if (e->type == VDIR) {
                        NSString *name = [NSString stringWithUTF8String:e->name];
                        if (name) [stack addObject:[folder stringByAppendingPathComponent:name]];
                    } else { total += e->size; count++; }
                    return YES;
                });
            close(fd);
        }
    }
    if (files) *files += count;
    return total;
}

+ (NSNumber *)cachedSizeOf:(NSString *)path {
    os_unfair_lock_lock(&sizeLock);
    NSNumber *n = sizeCache[path];
    os_unfair_lock_unlock(&sizeLock);
    return n;
}

+ (void)cacheSize:(int64_t)size of:(NSString *)path {
    os_unfair_lock_lock(&sizeLock);
    sizeCache[path] = @(size);
    os_unfair_lock_unlock(&sizeLock);
}

+ (void)invalidateSizeOf:(NSString *)path {
    NSString *prefix = [path stringByAppendingString:@"/"];
    os_unfair_lock_lock(&sizeLock);
    for (NSString *key in sizeCache.allKeys)
        if ([key isEqualToString:path] || [key hasPrefix:prefix] || [path hasPrefix:[key stringByAppendingString:@"/"]])
            [sizeCache removeObjectForKey:key];
    os_unfair_lock_unlock(&sizeLock);
}

#pragma mark Panels

+ (void)compare:(NSArray<MGItem *> *)left with:(NSArray<MGItem *> *)right
     uniqueLeft:(NSUInteger *)uniqueLeft uniqueRight:(NSUInteger *)uniqueRight different:(NSUInteger *)different {
    NSMutableDictionary<NSString *, MGItem *> *rest = [NSMutableDictionary dictionary];
    for (MGItem *r in right) {
        r->compare = MGCompareNone;
        if (!r->isParent) rest[MGNameKey(r->name)] = r;
    }
    NSUInteger onlyLeft = 0, changed = 0;
    for (MGItem *l in left) {
        l->compare = MGCompareNone;
        if (l->isParent) continue;
        NSString *key = MGNameKey(l->name);
        MGItem *r = rest[key];
        if (!r) { l->compare = MGCompareUnique; onlyLeft++; continue; }
        [rest removeObjectForKey:key];
        if (l->isFolder != r->isFolder) { l->compare = r->compare = MGCompareDifferent; changed++; continue; }
        // Two seconds of tolerance: FAT volumes store modification times no finer than that.
        if (l->isFolder || (l->size == r->size && labs(l->modified - r->modified) <= 2)) continue;
        BOOL same = labs(l->modified - r->modified) <= 2, leftNewer = l->modified > r->modified;   // of one date neither is newer
        l->compare = leftNewer && !same ? MGCompareNewer : MGCompareDifferent;
        r->compare = leftNewer || same ? MGCompareDifferent : MGCompareNewer;
        changed++;
    }
    for (MGItem *r in rest.allValues) r->compare = MGCompareUnique;
    *uniqueLeft = onlyLeft;
    *uniqueRight = rest.count;
    *different = changed;
}

/// Large folders have to be read fast, so there are no objects here but the names.
typedef struct { int64_t size; time_t modified; BOOL folder, link, hidden; } MGFact;

static BOOL ReadFacts(NSString *path, NSMutableDictionary<NSString *, NSData *> *into) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) return NO;
    int code = MGEnumerateDirectory(fd, ^BOOL(const MGEntry *e) {
        NSString *name = [NSString stringWithUTF8String:e->name];
        if (!name) return YES;
        MGFact f = { e->size, e->modified, e->type == VDIR, e->type == VLNK, e->name[0] == '.' || (e->flags & UF_HIDDEN) || (e->finderFlags & 0x4000) };
        struct stat st;
        if (f.link && !fstatat(fd, e->name, &st, 0)) f.folder = S_ISDIR(st.st_mode);
        into[name] = [NSData dataWithBytes:&f length:sizeof f];
        return YES;
    });
    close(fd);
    return !code;
}

+ (MGInside *)inside:(NSString *)left and:(NSString *)right showHidden:(BOOL)shown cancelled:(BOOL (^)(void))cancelled seen:(void (^)(void))seen {
    MGInside *found = [MGInside new];
    int policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD);
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    NSMutableArray<NSArray *> *stack = [NSMutableArray arrayWithObject:@[left, right, @NO]];
    BOOL stopped = NO;
    while (stack.count && !(stopped = cancelled && cancelled())) @autoreleasepool {
        NSString *a = stack.lastObject[0], *b = stack.lastObject[1];
        BOOL covered = [stack.lastObject[2] boolValue];   // inside a hidden folder everything is hidden
        [stack removeLastObject];
        NSMutableDictionary<NSString *, NSData *> *ours = [NSMutableDictionary dictionary], *theirs = [NSMutableDictionary dictionary];
        if (!ReadFacts(a, ours) || !ReadFacts(b, theirs)) { found->unread = YES; continue; }
        if (seen) seen();
        // The same name first; what is left may differ in large and small letters.
        NSMutableDictionary<NSString *, NSString *> *loose = [NSMutableDictionary dictionary];
        for (NSString *name in theirs) if (!ours[name]) loose[MGNameKey(name)] = name;
        void (^differ)(BOOL) = ^(BOOL hidden) { if (hidden && !shown) found->hidden++; else found->different++; };
        for (NSString *name in ours) {
            const MGFact *l = ours[name].bytes;
            NSString *other = theirs[name] ? name : loose[MGNameKey(name)];
            if (!other) { differ(covered || l->hidden); continue; }
            if (other != name) [loose removeObjectForKey:MGNameKey(name)];
            const MGFact *r = theirs[other].bytes;
            BOOL hidden = covered || l->hidden || r->hidden;
            if (l->folder != r->folder) differ(hidden);
            else if (!l->folder) { if (l->size != r->size || labs(l->modified - r->modified) > 2) differ(hidden); }
            else if (l->link || r->link) found->links++;
            else [stack addObject:@[[a stringByAppendingPathComponent:name], [b stringByAppendingPathComponent:other], @(hidden)]];
        }
        for (NSString *name in loose.allValues) differ(covered || ((const MGFact *)theirs[name].bytes)->hidden);
    }
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy);
    return stopped ? nil : found;
}

+ (int64_t)spaceAt:(NSString *)path free:(int64_t *)free {
    struct statfs fs;
    if (statfs(path.fileSystemRepresentation, &fs)) return *free = 0;
    *free = (int64_t)fs.f_bavail * fs.f_bsize;
    return (int64_t)fs.f_blocks * fs.f_bsize;
}

+ (NSString *)freeSpaceText:(NSString *)path {
    int64_t free, size = [self spaceAt:path free:&free];
    return size ? [NSString stringWithFormat:@"%@ / %@", MGFormatBytes(free), MGFormatBytes(size)] : @"";
}
@end
