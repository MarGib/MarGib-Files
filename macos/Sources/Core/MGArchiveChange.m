#import "MGArchiveChange.h"
#import "MGCopyOrder.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import "MGPack.h"
#import "MGZip.h"
#import <copyfile.h>
#import <fcntl.h>
#import <sys/clonefile.h>

static NSError *Stopped(void) { return [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil]; }
static NSError *Exists(NSString *path) { return MGError([NSString stringWithFormat:L(@"“%@” already exists."), path.lastPathComponent]); }
static NSError *Other(void) { return MGError(L(@"The file was changed by another program.")); }
static BOOL Same(struct stat a, struct stat b) {
    return a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec;
}
static int64_t RoomAt(NSString *path) {
    NSNumber *n;
    NSURL *folder = [NSURL fileURLWithPath:path.stringByDeletingLastPathComponent];
    [folder getResourceValue:&n forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (!n.longLongValue) [folder getResourceValue:&n forKey:NSURLVolumeAvailableCapacityKey error:nil];
    return n ? n.longLongValue : INT64_MAX;
}
static NSString *NewName(NSString *path) { return [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]]; }

/// The new file takes the name in one step. What it takes it from has to be `old`; otherwise somebody else was faster, and nothing happens.
static BOOL TakeName(NSString *temp, NSString *path, struct stat old, NSError **error) {
    const char *t = temp.fileSystemRepresentation, *p = path.fileSystemRepresentation;
    struct stat st;
    BOOL good = !lstat(p, &st) && Same(st, old);
    if (good && !renamex_np(t, p, RENAME_SWAP)) {
        if (!lstat(t, &st) && Same(st, old)) { unlink(t); return YES; }
        renamex_np(t, p, RENAME_SWAP);
        good = NO;
    } else if (good && (errno == ENOTSUP || errno == EINVAL)) {
        if (!rename(t, p)) return YES;
        if (error) *error = MGPosixError(errno, path);
        return NO;
    } else if (good) { if (error) *error = MGPosixError(errno, path); return NO; }
    if (error) *error = Other();
    return good;
}

#pragma mark Versions

/// A version of an archive that lies in its place no more, but is still open.
@interface MGKeptVersion : NSObject { @public NSString *path; uint64_t number; int file; int64_t size; }
@end
@implementation MGKeptVersion
- (void)dealloc { if (file >= 0) close(file); }
@end

/// The one that lies in its place.
@interface MGStandingVersion : NSObject { @public uint64_t number; struct stat st; }
@end
@implementation MGStandingVersion
@end

static NSMutableArray<MGKeptVersion *> *kept;   // the oldest first
static NSMutableDictionary<NSString *, MGStandingVersion *> *standing;
static void (^forgotten)(NSString *);
static NSLock *Writing(void) { static NSLock *lock; static dispatch_once_t once; dispatch_once(&once, ^{ lock = [NSLock new]; }); return lock; }

static void Keep(NSString *path, uint64_t number, int file, int64_t size) {
    enum { MostKept = 10 };
    const int64_t mostBytes = 1 << 30;
    MGKeptVersion *v = [MGKeptVersion new];
    v->path = path;
    v->number = number;
    v->file = file;
    v->size = size;
    @synchronized (MGArchiveChange.class) {
        if (!kept) kept = [NSMutableArray array];
        [kept addObject:v];
        int64_t all = 0;
        for (MGKeptVersion *k in kept) all += k->size;
        while (kept.count > 1 && (kept.count > MostKept || all > mostBytes)) { all -= kept[0]->size; [kept removeObjectAtIndex:0]; }
    }
}
static MGStandingVersion *Standing(NSString *path) { @synchronized (MGArchiveChange.class) { return standing[path]; } }
static uint64_t Stand(NSString *path, uint64_t number, struct stat st) {
    static uint64_t last;
    MGStandingVersion *v = [MGStandingVersion new];
    @synchronized (MGArchiveChange.class) {
        if (!standing) standing = [NSMutableDictionary dictionary];
        v->number = number ?: ++last;
        v->st = st;
        standing[path] = v;
    }
    return v->number;
}

#pragma mark - A change

@interface MGArchiveChange ()
@property (readonly) BOOL isEmpty;
@end

@interface MGArchiveAddition : MGPacking { @public NSString *replaces; }
@end
@implementation MGArchiveAddition
@end

@implementation MGArchiveChange {
    MGArchiveSpace *_space;
    MGJob *_job;
    NSMutableSet<NSString *> *_gone;
    NSMutableDictionary<NSString *, NSString *> *_names;
    NSMutableArray<NSArray<NSString *> *> *_copies;
    NSMutableOrderedSet<NSString *> *_folders;
    NSMutableArray<MGArchiveAddition *> *_new;
    NSMutableSet<NSString *> *_arrived;
}

+ (instancetype)of:(MGArchiveSpace *)space job:(MGJob *)job {
    MGArchiveChange *c = [self new];
    c->_space = space;
    c->_job = job;
    c->_gone = [NSMutableSet set];
    c->_names = [NSMutableDictionary dictionary];
    c->_copies = [NSMutableArray array];
    c->_folders = [NSMutableOrderedSet orderedSet];
    c->_new = [NSMutableArray array];
    c->_arrived = [NSMutableSet set];
    return c;
}

- (void)remove:(NSString *)path { [_gone addObject:path]; }
- (void)name:(NSString *)path as:(NSString *)name { _names[path] = name.precomposedStringWithCanonicalMapping; }
- (void)copy:(NSString *)path as:(NSString *)name { [_copies addObject:@[path, name.precomposedStringWithCanonicalMapping]]; }
- (void)folder:(NSString *)path { [_folders addObject:path.precomposedStringWithCanonicalMapping]; }
- (void)add:(NSString *)file as:(NSString *)path replacing:(NSString *)old {
    MGArchiveAddition *a = [MGArchiveAddition new];
    a->path = file;
    a->name = path.precomposedStringWithCanonicalMapping;
    a->replaces = old;
    [_new addObject:a];
}
- (BOOL)isEmpty { return !_gone.count && !_names.count && !_copies.count && !_folders.count && !_new.count; }

/// The path itself, and then every folder above it. `look` says YES to end it.
static void Upwards(NSString *path, BOOL (^look)(NSString *)) {
    for (;;) {
        if (look(path)) return;
        NSUInteger slash = [path rangeOfString:@"/" options:NSBackwardsSearch].location;
        if (slash == NSNotFound) return;
        path = [path substringToIndex:slash];
    }
}

/// What becomes of a path. nil when it stays as it is, and "" when it goes away. The nearest folder decides.
- (NSString *)fateOf:(NSString *)path gone:(NSSet<NSString *> *)gone {
    if (!gone.count && !_names.count) return nil;
    __block NSString *fate;
    Upwards(path, ^BOOL(NSString *up) {
        NSString *name = self->_names[up];
        if (name) fate = [name stringByAppendingString:[path substringFromIndex:up.length]];
        else if ([gone containsObject:up]) fate = @"";
        return fate != nil;
    });
    return fate;
}

/// Looks at new files before anything is written. Reasons for those that cannot be read go to the job.
- (void)readNew {
    for (MGArchiveAddition *a in _new.copy) {
        const char *p = a->path.fileSystemRepresentation;
        int why = lstat(p, &a->st) ? errno : 0;
        if (!why && S_ISLNK(a->st.st_mode)) {
            char target[PATH_MAX];
            ssize_t n = readlink(p, target, sizeof target);
            if (n < 0) why = errno;
            else a->target = [[NSString alloc] initWithBytes:target length:(NSUInteger)n encoding:NSUTF8StringEncoding] ?: @"";
        } else if (!why && S_ISREG(a->st.st_mode)) why = access(p, R_OK) ? errno : 0;
        else if (!why && !S_ISDIR(a->st.st_mode)) why = EFTYPE;
        if (!why) continue;
        [_job report:MGError([MGPack whyNot:a->path code:why])];
        [_new removeObjectIdenticalTo:a];
    }
}

- (BOOL)commit:(NSError **)error {
    NSLock *lock = Writing();   // one after the other, whatever archive it is
    while (![lock lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]]) if (![_job proceed]) { if (error) *error = Stopped(); return NO; }
    NSError *e;
    BOOL good = NO;
    @autoreleasepool {
        NSError *inner;
        good = [self write:&inner];
        e = inner;
    }
    [lock unlock];
    if (error) *error = e;
    return good;
}

/// What is changed has to be there, and what is new must not take the place of anything, nor lie in a file.
- (BOOL)isPossibleIn:(MGArchive *)a error:(NSError **)error {
    NSMutableSet<NSString *> *gone = [_gone mutableCopy];
    for (MGArchiveAddition *n in _new) if (n->replaces) [gone addObject:n->replaces];
    NSMutableSet<NSString *> *needed = [_gone mutableCopy];
    [needed addObjectsFromArray:_names.allKeys];
    for (NSArray<NSString *> *c in _copies) [needed addObject:c[0]];
    for (NSString *p in needed) if (!p.length || ![a at:p]) { *error = MGPosixError(ENOENT, p.lastPathComponent); return NO; }
    // Names inside a ZIP have two bytes for their length.
    enum { Longest = 60000 };
    __block NSString *taken, *into;
    __block NSError *why;
    BOOL (^new)(NSString *, BOOL) = ^BOOL(NSString *name, BOOL folder) {
        if ([name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > Longest) { why = MGPosixError(ENAMETOOLONG, name.lastPathComponent); return NO; }
        Upwards(name, ^BOOL(NSString *up) {
            MGPacked *there = [a at:up];
            BOOL own = up.length == name.length;
            if (there && ![self fateOf:up gone:gone] && (own ? !folder || !there->inside : !there->inside)) taken = up;
            return taken != nil;
        });
        if (taken) why = Exists(taken);
        return !taken;
    };
    BOOL good = YES;
    for (NSString *from in _names) {
        if ([_names[from] hasPrefix:[from stringByAppendingString:@"/"]]) into = from;
        if (![_names[from] isEqualToString:from]) good &= new(_names[from], NO);
    }
    for (NSArray<NSString *> *c in _copies) good &= new(c[1], NO);
    for (NSString *f in _folders) good &= new(f, NO);
    for (MGArchiveAddition *n in _new) good &= new(n->name, S_ISDIR(n->st.st_mode));
    if (into) why = MGError([NSString stringWithFormat:L(@"%@: cannot copy a folder into itself"), into.lastPathComponent]);
    if (why) *error = why;
    return good && !into;
}

- (BOOL)write:(NSError **)error {
    MGJob *job = _job;
    BOOL (^stopped)(void) = ^BOOL { return ![job proceed]; };
    MGArchive *a = [_space open:stopped error:error];
    if (!a) return NO;
    if (_space.closed) { *error = MGError(_space.closed); return NO; }
    [self readNew];
    if (self.isEmpty) return YES;   // nothing of it could be read
    if (![self isPossibleIn:a error:error]) return NO;
    char real[PATH_MAX];
    if (!realpath(_space.path.fileSystemRepresentation, real)) { *error = MGPosixError(errno, _space.path); return NO; }
    NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)];
    struct stat was;
    int old = access(real, W_OK) ? -1 : open(real, O_RDONLY | O_CLOEXEC);
    if (old < 0 || fstat(old, &was)) { *error = MGPosixError(errno, path); if (old >= 0) close(old); return NO; }
    MGZip *zip = [a isStill:&was] ? [MGZip of:old from:0] : nil;
    BOOL known = zip.count == a.all.count;
    for (MGPacked *p in zip ? a.all : @[]) known &= p->number < zip.count && (p->kind != MGPackedFile || p->size < 0 || (uint64_t)p->size == zip.parts[p->number].size);
    if (!zip || !known) { *error = Other(); close(old); return NO; }

    NSString *password;
    for (MGArchiveAddition *n in _new) if (a.encrypted && S_ISREG(n->st.st_mode)) {
        if ((password = [a password:stopped])) break;
        *error = Stopped();
        close(old);
        return NO;
    }
    // A file can still turn out to be unreadable. Then once more without it.
    for (;;) {
        NSUInteger bad = NSNotFound;
        int why = 0;
        MGArchive *made;
        struct stat now;
        NSString *temp = NewName(path);
        NSError *e;
        BOOL good = [self write:temp from:old zip:zip archive:a password:password made:&made bad:&bad why:&why error:&e];
        if (good && (stat(temp.fileSystemRepresentation, &now) || !TakeName(temp, path, was, &e))) { good = NO; e = e ?: MGPosixError(errno, temp); }
        if (!good) unlink(temp.fileSystemRepresentation);
        if (!good && bad != NSNotFound) {
            [job report:MGError([MGPack whyNot:_new[bad]->path code:why])];
            [_new removeObjectAtIndex:bad];
            if (!self.isEmpty) continue;
            close(old);
            return YES;
        }
        if (!good) { *error = e; close(old); return NO; }
        for (MGArchiveAddition *n in _new) [_arrived addObject:n->path];
        MGStandingVersion *before = Standing(path);
        uint64_t number = before && Same(before->st, was) ? before->number : Stand(path, 0, was);
        Keep(path, number, old, was.st_size);
        [job.action changed:path before:number after:Stand(path, 0, now)];
        [made lies:_space.path];
        [_space adopt:made];
        return YES;
    }
}

/// Makes the new file. NO without an error when `bad` has to be left out.
- (BOOL)write:(NSString *)temp from:(int)old zip:(MGZip *)zip archive:(MGArchive *)a password:(NSString *)password made:(MGArchive **)made bad:(NSUInteger *)bad why:(int *)why error:(NSError **)error {
    MGJob *job = _job;
    BOOL (^stopped)(void) = ^BOOL { return ![job proceed]; };
    NSMutableSet<NSString *> *gone = [_gone mutableCopy];
    for (MGArchiveAddition *n in _new) if (n->replaces) [gone addObject:n->replaces];

    // What every entry becomes: 0 it stays, 1 it goes, 2 it has a new name.
    NSUInteger count = zip.count;
    NSMutableData *fates = [NSMutableData dataWithLength:count];
    uint8_t *fate = fates.mutableBytes;
    NSMutableDictionary<NSNumber *, NSString *> *names = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *emptied = [NSMutableSet set], *known = [NSMutableSet set];   // folders that lose something, and those with an entry of their own
    NSCountedSet<NSString *> *wanted = [NSCountedSet set];                                  // names that are given away here
    for (NSString *n in _names.allValues) [wanted addObject:n];
    for (NSArray<NSString *> *c in _copies) [wanted addObject:c[1]];
    for (NSString *f in _folders) [wanted addObject:f];
    for (MGArchiveAddition *n in _new) if (!S_ISDIR(n->st.st_mode)) [wanted addObject:n->name];
    NSString *twice;
    for (NSString *n in wanted) if ([wanted countForObject:n] > 1) twice = n;
    NSMutableDictionary<NSString *, NSMutableArray<MGPacked *> *> *sources = [NSMutableDictionary dictionary];
    for (NSArray<NSString *> *c in _copies) sources[c[0]] = [NSMutableArray array];
    BOOL some = gone.count || _names.count;
    for (MGPacked *p in a.all) @autoreleasepool {
        NSString *to = some ? [self fateOf:p->path gone:gone] : nil, *stays = to ?: p->path;
        fate[p->number] = !to ? 0 : to.length ? 2 : 1;
        if (to.length) names[@(p->number)] = to;
        if (to) {
            NSString *above = p->path.stringByDeletingLastPathComponent;
            if (above.length && ![self fateOf:above gone:gone]) [emptied addObject:above];
        }
        if (stays.length && p->kind == MGPackedFolder) [known addObject:stays];
        if (!to && [wanted containsObject:stays]) twice = stays;
        if (sources.count) Upwards(p->path, ^BOOL(NSString *up) { [sources[up] addObject:p]; return sources[up] != nil; });
    }
    if (twice) { *error = Exists(twice); return NO; }
    // A folder that is only known from its files would go away with the last of them.
    void (^holds)(NSString *) = ^(NSString *name) { if (emptied.count) Upwards(name, ^BOOL(NSString *up) { [emptied removeObject:up]; return NO; }); };
    for (MGPacked *p in emptied.count ? a.all : @[]) if (fate[p->number] != 1) holds(names[@(p->number)] ?: p->path);
    for (NSArray<NSString *> *c in _copies) holds(c[1]);
    for (NSString *f in _folders) holds(f);
    for (MGArchiveAddition *n in _new) holds(n->name);

    int64_t fresh = 0, stay = 0, first = -1;
    for (NSUInteger i = 0; i < count; i++) {
        int64_t whole = (int64_t)((i + 1 < count ? zip.parts[i + 1].start : zip.end) - zip.parts[i].start);
        if (fate[i] && first < 0) first = (int64_t)zip.parts[i].start;
        if (fate[i] != 1) stay += whole;
    }
    for (NSArray<MGPacked *> *s in sources.allValues) for (MGPacked *p in s) stay += (int64_t)zip.parts[p->number].packed;
    for (MGArchiveAddition *n in _new) if (S_ISREG(n->st.st_mode)) fresh += n->st.st_size;
    // On APFS the new file begins as a copy that shares everything with the old one.
    BOOL shares = !fclonefileat(old, AT_FDCWD, temp.fileSystemRepresentation, 0);
    int64_t need = stay - (shares ? first < 0 ? (int64_t)zip.end : first : 0), room = RoomAt(temp);
    if (need > room) { *error = MGError([NSString stringWithFormat:L(@"The whole archive is written anew, and that needs %@ on this disk. Free: %@"), MGFormatBytes(need), MGFormatBytes(room)]); return NO; }
    int file = open(temp.fileSystemRepresentation, shares ? O_RDWR | O_NOFOLLOW | O_CLOEXEC : O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (file < 0) { *error = MGPosixError(errno, temp.stringByDeletingLastPathComponent); return NO; }

    // Half of the time belongs to reading back what is new.
    __block int64_t done = 0;
    int64_t all = MAX(1, need + 2 * fresh);
    MGZipWriter *w = [MGZipWriter to:file copyOf:shares ? old : -1 moved:^BOOL(uint64_t n) { done += (int64_t)n; job.fraction = MIN(1, (double)done / all); return !stopped(); }];
    BOOL (^folder)(NSUInteger) = ^BOOL(NSUInteger i) { NSData *n = [zip nameAt:i]; return n.length && ((const char *)n.bytes)[n.length - 1] == '/'; };
    for (NSUInteger i = 0; i < count && !w.error; i++) @autoreleasepool {
        if (fate[i] == 1) continue;
        NSString *name = fate[i] ? names[@(i)] : nil;
        [w take:i of:zip as:name && folder(i) ? [name stringByAppendingString:@"/"] : name];
    }
    for (NSArray<NSString *> *c in _copies) {
        for (MGPacked *p in sources[c[0]]) [w take:p->number of:zip as:[[c[1] stringByAppendingString:[p->path substringFromIndex:c[0].length]] stringByAppendingString:folder(p->number) ? @"/" : @""]];
        if (!sources[c[0]].count) [w folder:[c[1] stringByAppendingString:@"/"]];
    }
    for (NSString *f in _folders) if (![known containsObject:f]) { [w folder:[f stringByAppendingString:@"/"]]; [known addObject:f]; }
    for (NSString *f in emptied) if (![known containsObject:f]) { [w folder:[f stringByAppendingString:@"/"]]; [known addObject:f]; }
    NSUInteger before = w.count;
    NSError *e = w.error;
    if (!e && _new.count) {
        [w here];
        e = w.error;
        int64_t base = done;
        if (!e) e = [MGPack write:_new to:file format:MGPackZip strength:MGPackNormal password:password stopped:stopped moved:^BOOL(int64_t n, NSString *now) {
            done = base + n;
            job.current = now.lastPathComponent;
            job.fraction = MIN(1, (double)done / all);
            return !stopped();
        } bad:bad why:why];
        if (!e && *bad != NSNotFound) { close(file); return NO; }
        if (!e) [w join:^BOOL(NSString *name) { return [known containsObject:name]; }];
    }
    if (!e && ![w finish:zip.comment]) e = w.error;
    struct timespec times[2] = { { 0, UTIME_NOW }, { 0, UTIME_NOW } };
    if (!e && !shares) fcopyfile(old, file, NULL, COPYFILE_METADATA);
    if (!e && (futimens(file, times) || fsync(file))) e = MGPosixError(errno, temp);
    if (!e && stopped()) e = Stopped();
    // The other program has to find the same in it, and be able to read what is new.
    if (!e) {
        MGZip *now = [MGZip of:file from:0];
        MGArchive *b = now ? [MGArchive open:temp cancelled:stopped error:nil] : nil;
        BOOL right = b && now.count == w.count && b.all.count == w.count;
        for (MGPacked *p in right ? b.all : @[]) right &= p->number < now.count && (p->kind != MGPackedFile || p->size < 0 || (uint64_t)p->size == now.parts[p->number].size);
        NSIndexSet *added = right && w.count > before ? [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(before, w.count - before)] : nil;
        if (added) right = [self reads:temp numbers:added password:password moved:^BOOL(int64_t n) { done += n; job.fraction = MIN(1, (double)done / all); return !stopped(); }];
        if (!right) e = stopped() ? Stopped() : MGError(L(@"The new archive could not be read back, so it was not kept."));
        else if (made) *made = b;
    }
    if (close(file) && !e) e = MGPosixError(errno, temp);
    if (!e && shares) chmod(temp.fileSystemRepresentation, [self modeOf:old]);
    *error = e;
    return !e;
}

- (mode_t)modeOf:(int)file { struct stat st; return fstat(file, &st) ? 0644 : st.st_mode & 0777; }

- (BOOL)reads:(NSString *)path numbers:(NSIndexSet *)numbers password:(NSString *)password moved:(BOOL (^)(int64_t))moved {
    MGReader *r = [MGReader start:@"read" parts:@[path] password:password numbers:numbers cancelled:^BOOL { return !moved(0); }];
    for (;;) {
        char kind = [r next];
        if (kind == 'D') { if (!moved((int64_t)r->length)) return NO; }
        else if (kind == 'Q') return YES;
        else if (kind == 'X' || (kind == 'Z' && r->code)) return NO;
    }
}
@end

#pragma mark Copying

/// One file or folder that travels: of this Mac, or of the same archive.
@interface MGArchiveLoad : NSObject { @public NSString *name, *path; BOOL folder; int64_t size; time_t modified; MGPacked *packed; struct stat st; }
@end
@implementation MGArchiveLoad
+ (instancetype)file:(NSString *)path {
    MGArchiveLoad *l = [self new];
    if (lstat(path.fileSystemRepresentation, &l->st)) return nil;
    l->path = path;
    l->name = path.lastPathComponent.precomposedStringWithCanonicalMapping;
    l->folder = S_ISDIR(l->st.st_mode);
    l->size = l->folder ? 0 : l->st.st_size;
    l->modified = l->st.st_mtime;
    return l;
}
+ (instancetype)packed:(MGPacked *)p {
    if (!p) return nil;
    MGArchiveLoad *l = [self new];
    l->packed = p;
    l->path = p->path;
    l->name = p.name;
    l->folder = p->inside != nil;
    l->size = l->folder ? 0 : MAX(p->size, 0);
    l->modified = p->time;
    return l;
}
@end

/// Decides what goes where, with the answers about names that are taken.
@interface MGArchiveCarrier : NSObject {
@public
    MGArchiveSpace *space;
    MGArchive *archive;
    MGArchiveChange *change;
    MGJob *job;
    BOOL move;
    MGConflict conflict;
    MGCopyOrder *order;
    NSMutableSet<NSString *> *given;             // names that something of this action gets
    NSMutableArray<MGArchiveLoad *> *files;      // of this Mac
    int64_t bytes;
    NSUInteger count;
}
@end
@implementation MGArchiveCarrier

- (void)report:(NSString *)format name:(NSString *)name { [job report:MGError([NSString stringWithFormat:format, name])]; }

- (NSString *)beside:(NSString *)to folder:(BOOL)folder {
    MGArchive *a = archive;
    NSMutableSet<NSString *> *g = given;
    // The names are only thought of, no disk is asked.
    NSString *free = [MGFileOps freePathFor:[@"/" stringByAppendingString:to] like:folder ? NSTemporaryDirectory() : @"" taken:^BOOL(NSString *p) { return [a at:[p substringFromIndex:1]] != nil || [g containsObject:[p substringFromIndex:1]]; }];
    return [free substringFromIndex:1];
}

- (NSArray<MGArchiveLoad *> *)inside:(MGArchiveLoad *)it {
    NSMutableArray<MGArchiveLoad *> *all = [NSMutableArray array];
    if (it->packed) { for (MGPacked *p in it->packed->inside) [all addObject:[MGArchiveLoad packed:p]]; return all; }
    NSError *e;
    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:it->path error:&e];
    if (!names) { [job report:MGError([MGPack whyNot:it->path code:EACCES])]; return nil; }
    for (NSString *n in [names sortedArrayUsingSelector:@selector(compare:)]) {
        if ([n isEqualToString:@".DS_Store"] || [n hasPrefix:@"._"]) continue;   // notes of the Finder
        MGArchiveLoad *l = [MGArchiveLoad file:[it->path stringByAppendingPathComponent:n]];
        if (l) [all addObject:l];
    }
    return all;
}

/// YES when all of it will arrive.
- (BOOL)plan:(MGArchiveLoad *)it to:(NSString *)to top:(BOOL)top depth:(int)depth {
    enum { Deepest = 200 };
    if (![job proceed]) return NO;
    if (!it->folder && order.only && ![order.only fits:it->name size:it->size known:YES modified:it->modified]) return NO;
    if (!it->packed && !it->folder && [MGFileOps isSameFile:it->path as:space.path]) { [self report:L(@"%@: source and destination are the same") name:it->name]; return NO; }
    BOOL itself = it->packed && [to isEqualToString:it->path];
    if (itself && move) return NO;
    MGPacked *old = [archive at:to];
    BOOL both = itself || [given containsObject:to];
    if (old && !both && !(it->folder && old->inside && !(top && !order && conflict == MGConflictKeepBoth))) {
        BOOL mixed = it->folder != (old->inside != nil);
        MGConflict answer = order ? [order answerAt:[space outside:to] mixed:mixed] : conflict;
        if (mixed && answer != MGConflictKeepBoth && answer != MGConflictSkip) { [self report:L(@"%@: a file and a folder have the same name") name:it->name]; return NO; }
        if (answer == MGConflictSkip || (answer == MGConflictReplaceOlder && !MGIsOlder(old->time, it->modified))) return NO;
        both = answer == MGConflictKeepBoth;
    }
    if (both) { to = [self beside:to folder:it->folder]; old = nil; }
    [given addObject:to];
    if (!it->folder) {
        count++;
        bytes += it->size;
        if (!it->packed) { [change add:it->path as:to replacing:old ? old->path : nil]; [files addObject:it]; return YES; }
        if (old) [change remove:old->path];
        if (move) [change name:it->path as:to]; else [change copy:it->path as:to];
        return YES;
    }
    if (it->packed && !old && !order.only) {
        count++;
        if (move) [change name:it->path as:to]; else [change copy:it->path as:to];
        return YES;
    }
    // Of a folder in which only some files fit, those files are enough: it is known from their names.
    if (!old && !order.only) [change add:it->path as:to replacing:nil];
    NSArray<MGArchiveLoad *> *inside = depth < Deepest ? [self inside:it] : nil;
    BOOL all = inside != nil;
    for (MGArchiveLoad *l in inside) @autoreleasepool { if (![self plan:l to:[to stringByAppendingFormat:@"/%@", l->name] top:NO depth:depth + 1]) all = NO; }
    if (order.only) return NO;
    if (all && it->packed && move) [change remove:it->path];
    return all;
}

- (void)run:(NSArray<NSString *> *)paths to:(NSString *)folder {
    MGJob *j = job;
    NSError *e;
    archive = [space open:^BOOL { return ![j proceed]; } error:&e];
    if (!archive) { if (e) [job report:e]; return; }
    NSString *into = [space inside:folder].precomposedStringWithCanonicalMapping, *there = [space inside:folder];
    if (into.length && ![archive at:there]) { if (!order) { [job report:MGPosixError(ENOENT, folder.lastPathComponent)]; return; } [change folder:into]; }
    else into = there;
    NSMutableArray<MGArchiveLoad *> *whole = [NSMutableArray array];
    NSUInteger index = 0;
    for (NSString *p in paths) {
        MGArchiveSpace *from = [MGArchiveSpace at:p];
        NSString *own = order.names ? order.names[index] : nil;
        index++;
        if ([MGSpaces of:p] && from != space) { [job report:MGError(L(@"Copy through a local folder."))]; return; }
        MGArchiveLoad *l = from ? [MGArchiveLoad packed:[archive at:[from inside:p]]] : [MGArchiveLoad file:p];
        if (!l) { [job report:MGPosixError(ENOENT, p.lastPathComponent)]; continue; }
        if (from && l->folder && ([into isEqualToString:l->path] || [into hasPrefix:[l->path stringByAppendingString:@"/"]])) { [self report:L(@"%@: cannot copy a folder into itself") name:l->name]; continue; }
        NSString *name = (own ?: l->name).precomposedStringWithCanonicalMapping;
        if ([self plan:l to:into.length ? [into stringByAppendingFormat:@"/%@", name] : name top:YES depth:0] && !from) [whole addObject:l];
    }
    if (!count && !files.count && change.isEmpty) return;
    job.totalFiles = count;
    job.totalBytes = bytes;
    if (![job proceed]) return;
    if (![change commit:&e]) { if (![e.domain isEqualToString:NSCocoaErrorDomain] || e.code != NSUserCancelledError) [job report:e]; else [job cancel]; return; }
    job.doneFiles = count;
    job.doneBytes = bytes;
    if (move) [self dropOriginals:whole];
}

/// An original goes to the Trash only when it is in the archive, and still the same.
- (void)dropOriginals:(NSArray<MGArchiveLoad *> *)whole {
    NSSet<NSString *> *arrived = change.arrived;
    NSMutableSet<NSString *> *safe = [NSMutableSet set];
    for (MGArchiveLoad *l in files) {
        struct stat now;
        if (![arrived containsObject:l->path]) continue;
        if (!lstat(l->path.fileSystemRepresentation, &now) && Same(now, l->st)) [safe addObject:l->path];
        else [self report:L(@"%@ changed while it was being moved. The original stays.") name:l->name];
    }
    NSMutableArray<NSString *> *away = [NSMutableArray array];
    NSMutableSet<NSString *> *tops = [NSMutableSet set];
    if (safe.count == files.count && !job.errorCount) for (MGArchiveLoad *l in whole) { [away addObject:l->path]; [tops addObject:l->path]; }
    // Of a folder that keeps something, only the files that went.
    for (NSString *path in safe) {
        NSString *above = path;
        while (above.length > 1 && ![tops containsObject:above]) above = above.stringByDeletingLastPathComponent;
        if (above.length <= 1) [away addObject:path];
    }
    if (!away.count) return;
    NSError *e;
    NSArray<NSString *> *left = [MGFileOps remove:away permanently:NO action:job.action error:&e];
    if (left.count) [job report:MGError(L(@"It is in the archive now, and stays here too, because this disk has no Trash."))];
    else if (e) [job report:e];
}
@end

@implementation MGArchiveChange (Carry)
+ (void)carry:(NSArray<NSString *> *)paths into:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict order:(MGCopyOrder *)order job:(MGJob *)job {
    MGArchiveCarrier *c = [MGArchiveCarrier new];
    c->space = [MGArchiveSpace at:folder];
    c->change = [MGArchiveChange of:c->space job:job];
    c->job = job;
    c->move = move;
    c->conflict = conflict;
    c->order = order;
    c->given = [NSMutableSet set];
    c->files = [NSMutableArray array];
    [c run:paths to:folder];
}
@end

#pragma mark - Undo

@implementation MGArchiveChange (Versions)

+ (void)setForgotten:(void (^)(NSString *))block { forgotten = [block copy]; }
+ (void (^)(NSString *))forgotten { return forgotten; }

+ (void)forget:(NSString *)archive {
    char real[PATH_MAX];
    if (archive && realpath(archive.fileSystemRepresentation, real)) archive = [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)];
    NSArray<NSString *> *paths;
    @synchronized (self) {
        paths = archive ? standing[archive] ? @[archive] : @[] : standing.allKeys ?: @[];
        for (NSString *p in paths) {
            [standing removeObjectForKey:p];
            for (MGKeptVersion *v in kept.copy) if ([v->path isEqualToString:p]) [kept removeObjectIdenticalTo:v];
        }
    }
    if (paths.count && forgotten) dispatch_async(dispatch_get_main_queue(), ^{ for (NSString *p in paths) if (forgotten) forgotten(p); });
}

+ (BOOL)perform:(MGStep *)step undo:(BOOL)undo error:(NSError **)error {
    NSLock *lock = Writing();
    [lock lock];
    BOOL good = [self bring:undo ? step->before : step->after insteadOf:undo ? step->after : step->before at:step->to error:error];
    [lock unlock];
    return good;
}

+ (BOOL)bring:(uint64_t)number insteadOf:(uint64_t)from at:(NSString *)path error:(NSError **)error {
    MGStandingVersion *now = Standing(path);
    MGKeptVersion *v;
    @synchronized (self) { for (MGKeptVersion *k in kept) if (k->number == number && [k->path isEqualToString:path]) v = k; }
    struct stat was, st;
    int old = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    if (old < 0 || fstat(old, &was)) { if (error) *error = MGPosixError(errno, path); if (old >= 0) close(old); return NO; }
    if (!now || now->number != from || !Same(now->st, was)) { if (error) *error = Other(); close(old); return NO; }
    if (!v) { if (error) *error = MGError(L(@"This version of the archive is not kept any more.")); close(old); return NO; }
    NSString *temp = NewName(path);
    const char *t = temp.fileSystemRepresentation;
    BOOL good = !fclonefileat(v->file, AT_FDCWD, t, 0);
    if (!good && v->size <= RoomAt(path)) {
        int file = open(t, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0644);
        good = file >= 0 && !lseek(v->file, 0, SEEK_SET) && !fcopyfile(v->file, file, NULL, COPYFILE_ALL) && !fsync(file);
        if (file >= 0 && close(file)) good = NO;
    } else if (!good) errno = ENOSPC;
    if (!good && error) *error = MGPosixError(errno, path);
    if (good) good = !stat(t, &st) && TakeName(temp, path, was, error);
    if (!good) { unlink(t); close(old); return NO; }
    @synchronized (self) { [kept removeObjectIdenticalTo:v]; }
    Keep(path, from, old, was.st_size);
    Stand(path, number, st);
    return YES;
}
@end
