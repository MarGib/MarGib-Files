#import "MGArchiveSpace.h"
#import "MGCarry.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGGitParts.h"
#import "MGLocalization.h"
#import "MGServerSpace.h"
#import "MGZip.h"
#import "MGTools.h"
#import "MGArchiveChange.h"
#import <copyfile.h>
#import <fcntl.h>
#import <sys/clonefile.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/xattr.h>
#import <zlib.h>

static NSString *const Start = @"archive:";
static MGItem *Item(MGPacked *e, NSString *directory);
enum { Deepest = 4 };                       // archives in archives
static const int64_t Quick = 64 << 20;      // more is not unpacked for a look that nobody asked for
static const int64_t LeastLeft = 1 << 30;   // on the disk, by files whose size is not known before
static const char Quarantine[] = "com.apple.quarantine";

@implementation MGArchiveSpace {
    MGArchive *_archive;
    NSString *_copy;                        // of an archive in another space: a file of this Mac
    NSString *_language;
    struct timespec _time;                  // of the archive when it was read
    int64_t _length;
    NSString *_closed;
    BOOL _old;                              // the next reading asks the disk again
    int _shown;                             // by panels and by work in the background
    NSLock *_opening;
}
@synthesize key = _key;

static NSHashTable<MGArchiveSpace *> *all;
static BOOL (^shows)(NSString *);
static NSString *desk;
+ (void)setShows:(BOOL (^)(NSString *))block { shows = [block copy]; }
+ (BOOL (^)(NSString *))shows { return shows; }

/// The archive that a key leads into.
static NSString *Outer(NSString *path) {
    if (![path hasPrefix:Start]) return nil;
    NSString *key = [path componentsSeparatedByString:@"/"].firstObject, *outer = [key substringFromIndex:Start.length].stringByRemovingPercentEncoding;
    return outer.length ? outer : nil;
}

+ (instancetype)new:(NSString *)key {
    NSString *path = Outer(key);
    int depth = 0;
    for (NSString *p = path; p; p = Outer(p)) if (++depth > Deepest) return nil;
    if (!path) return nil;
    MGArchiveSpace *s = [[self alloc] init];
    s->_key = key;
    s->_path = path;
    s->_opening = [NSLock new];
    @synchronized (self) { if (!all) all = [NSHashTable weakObjectsHashTable]; [all addObject:s]; }
    return s;
}

+ (NSString *)pathInto:(NSString *)archive { return [Start stringByAppendingString:[archive stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet] ?: @""]; }
+ (instancetype)at:(NSString *)path { id s = [path hasPrefix:Start] ? [MGSpaces of:path] : nil; return [s isKindOfClass:self] ? s : nil; }
+ (NSString *)onDisk:(NSString *)path { for (NSString *p; (p = Outer(path));) path = p; return path; }

- (NSString *)inside:(NSString *)path { return path.length > _key.length ? [path substringFromIndex:_key.length + 1] : @""; }
- (NSString *)outside:(NSString *)inside { return inside.length ? [_key stringByAppendingFormat:@"/%@", inside] : _key; }
+ (NSString *)plain:(NSString *)path {
    NSString *outer = Outer(path);
    MGServerSpace *server = outer ? nil : [MGServerSpace at:path];
    if (!outer) return server ? [server addressOf:path] : path;
    NSUInteger slash = [path rangeOfString:@"/"].location;
    return MGJoined([self plain:outer], slash == NSNotFound ? @"" : [path substringFromIndex:slash + 1]);
}
+ (NSString *)fromPlain:(NSString *)path {
    NSString *file = path;
    struct stat st;
    if ([MGSpaces of:path]) {   // a server is not asked: the name has to do
        NSArray<NSString *> *parts = path.pathComponents;
        NSUInteger at = [parts indexOfObjectPassingTest:^BOOL(NSString *part, NSUInteger i, BOOL *stop) { return i && [MGArchive isArchiveName:part]; }];
        if (at == NSNotFound || ![MGServerSpace at:path]) return nil;
        file = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, at + 1)]];
    } else while (file.length > 1 && lstat(file.fileSystemRepresentation, &st)) file = file.stringByDeletingLastPathComponent;
    if (![MGSpaces of:path] && (file.length < 2 || stat(file.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || ![MGArchive isArchive:file])) return nil;
    NSString *way = [self pathInto:file];
    for (NSString *part in [path substringFromIndex:file.length].pathComponents) {
        if ([part isEqualToString:@"/"]) continue;
        way = [way stringByAppendingPathComponent:part];
        if ([MGArchive isArchiveName:part]) way = [self pathInto:way];
    }
    return way;
}

#pragma mark What a panel asks

- (NSString *)symbol { return @"archivebox"; }
- (NSString *)titleOf:(NSString *)path { return path.length > _key.length ? path.lastPathComponent : _path.lastPathComponent; }
- (NSString *)above:(NSString *)path {
    if (path.length > _key.length) return path.stringByDeletingLastPathComponent;
    return _path.stringByDeletingLastPathComponent;
}
/// The beginning of the archive when it has not that folder any more, and where it lay when it is gone.
- (NSString *)instead:(NSString *)path {
    if ([MGFileOps exists:[MGArchiveSpace onDisk:_path]]) return path.length > _key.length ? _key : nil;
    return [MGArchiveSpace onDisk:_path].stringByDeletingLastPathComponent;
}
- (NSString *)waits { return nil; }
- (BOOL)isAlbum:(NSString *)path { return NO; }
- (NSString *)refuses:(MGNeed)need {
    return need == MGNeedCopy ? nil : need == MGNeedRealPath ? L(@"This works only with files on a disk. Copy them first (F5).") : self.closed;
}
- (NSString *)addressOf:(NSString *)path { return [MGArchiveSpace plain:path]; }
- (NSString *)note {
    MGArchive *a = self.archive;
    NSString *part = a.missing;
    if (part) return [NSString stringWithFormat:L(@"Part %@ is missing."), part];
    return a.size > 0 || !self.closed ? [NSString stringWithFormat:L(@"%@ after unpacking"), MGFormatBytes(a.size)] : L(@"Read only");
}
- (NSData *)pictureOf:(MGItem *)item cancelled:(BOOL (^)(void))cancelled { return nil; }
/// What is locked, or lies behind much else, waits for a clear wish.
- (BOOL)isQuick:(MGItem *)item {
    MGArchive *a = self.archive;
    MGPacked *e = item->handle;
    return a && e && [a canRead:e] && (e->kind == MGPackedLink || (item->sizeKnown ? [a wayTo:e] : a.packedSize) <= Quick);
}

- (void)enter { @synchronized (self) { _shown++; } }
- (void)leave {
    @synchronized (self) { if (--_shown) return; }
    // The next folder of the same archive comes at once.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [MGArchiveSpace sweep]; });
}
- (BOOL)isShown { @synchronized (self) { return _shown > 0; } }
- (void)forget { @synchronized (self) { _old = YES; } }

/// Work that began while the others were looked at keeps its copy.
- (void)drop {
    NSString *copy;
    BOOL open;
    @synchronized (self) { if (_shown > 0) return; open = _archive != nil; _archive = nil; copy = _copy; _copy = nil; }
    if (open && ![MGSpaces of:_path]) [MGArchiveChange forget:_path];
    // A large file takes the disk a while.
    if (copy) dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [NSFileManager.defaultManager removeItemAtPath:copy.stringByDeletingLastPathComponent error:nil]; });
}

+ (void)sweep {
    NSArray<MGArchiveSpace *> *spaces;
    @synchronized (self) { spaces = all.allObjects; }
    NSMutableSet<NSString *> *used = [NSMutableSet set];
    for (MGArchiveSpace *s in spaces) if (s.isShown || (shows && shows(s->_key))) for (NSString *k = s->_key; k;) {   // with those around it
        [used addObject:k];
        NSString *outer = Outer(k);
        k = [outer hasPrefix:Start] ? [outer componentsSeparatedByString:@"/"].firstObject : nil;
    }
    for (MGArchiveSpace *s in spaces) if (![used containsObject:s->_key]) [s drop];
    if (!used.count) [MGArchive forgetPasswords];
}
+ (void)finish { @synchronized (self) { if (desk) [NSFileManager.defaultManager removeItemAtPath:desk error:nil]; desk = nil; } }

#pragma mark The list

/// The archive as a file of this Mac.
- (NSString *)file:(BOOL (^)(void))cancelled error:(NSError **)error {
    id<MGSpace> space = [MGSpaces of:_path];
    if (!space) return _path;
    @synchronized (self) { if (_copy && [MGFileOps exists:_copy]) return _copy; }
    NSString *above = _path.stringByDeletingLastPathComponent;
    MGItem *item;
    for (MGItem *it in [space list:above flat:NO cancelled:cancelled error:error]) if ([it->name isEqualToString:_path.lastPathComponent]) item = it;
    if (!item) { if (error && !*error && !(cancelled && cancelled())) *error = MGPosixError(ENOENT, _path.lastPathComponent); return nil; }
    NSString *folder;
    @synchronized (MGArchiveSpace.class) {
        if (!desk) desk = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"MarGibFiles-fetched/%d/archives", getpid()]];
        folder = [desk stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    }
    NSString *copy = [folder stringByAppendingPathComponent:item->name];
    if (![space fetch:item to:copy cancelled:cancelled error:error]) { [NSFileManager.defaultManager removeItemAtPath:folder error:nil]; return nil; }
    @synchronized (self) { return _copy = copy; }
}

- (MGArchive *)archive { @synchronized (self) { return _archive; } }
- (NSString *)closed { @synchronized (self) { return _archive ? _closed : L(@"This archive can only be read. Unpack it to a folder to change its files."); } }

/// A ZIP in one file on a disk of this Mac can be changed, unless there is something unusual about it.
static NSString *WhyNot(MGArchive *a, NSString *file) {
    NSString *only = L(@"This archive can only be read. Unpack it to a folder to change its files.");
    if (![a.format isEqualToString:@"ZIP"] || a.parts.count > 1 || a.missing || [MGFileOps isFar:file]) return only;
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return only;
    MGZip *zip = [MGZip of:fd from:0];
    NSString *why = !zip || zip.count != a.all.count ? only : zip.isSigned ? L(@"This archive is digitally signed. A change would break the signature.") : nil;
    close(fd);
    return why;
}

- (void)adopt:(MGArchive *)a {
    struct stat st;
    if (stat(a.path.fileSystemRepresentation, &st)) return;
    NSString *language = self.language;
    if (language) [a readNamesAs:language];
    @synchronized (self) { _archive = a; _closed = nil; _old = NO; _time = st.st_mtimespec; _length = st.st_size; }
}

- (MGItem *)now:(NSString *)path error:(NSError **)error {
    MGArchive *a = [self open:nil error:error];
    MGPacked *e = [a at:[self inside:path]];
    if (a && !e && error) *error = MGPosixError(ENOENT, path.lastPathComponent);
    return e ? Item(e, path.stringByDeletingLastPathComponent) : nil;
}

- (NSString *)language { @synchronized (self) { return _language; } }
- (void)setLanguage:(NSString *)language { @synchronized (self) { _language = [language copy]; _old = YES; } }

- (MGArchive *)open:(BOOL (^)(void))cancelled error:(NSError **)error {
    [self enter];   // no tab may show it yet, and its copy must not be swept away meanwhile
    MGArchive *a = [self read:cancelled error:error];
    [self leave];
    return a;
}
- (MGArchive *)read:(BOOL (^)(void))cancelled error:(NSError **)error {
    // Two panels can ask at once, and a password is asked for only once.
    while (![_opening lockBeforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]]) if (cancelled && cancelled()) return nil;
    MGArchive *a;
    NSError *e;
    NSString *file = [self file:cancelled error:&e];
    struct stat st;
    if (file && stat(file.fileSystemRepresentation, &st)) { e = MGPosixError(errno, file); file = nil; }
    if (file) {
        NSString *language;
        @synchronized (self) {
            if (_archive && !_old && st.st_size == _length && st.st_mtimespec.tv_sec == _time.tv_sec && st.st_mtimespec.tv_nsec == _time.tv_nsec) a = _archive;
            else { _archive = nil; _old = NO; }
            language = _language;
        }
        if (!a) a = [MGArchive open:file cancelled:cancelled error:&e];
        // Another program may be writing it just now. So it is asked once more before it is called damaged.
        if (!a && !MGIsCancelled(e) && !(cancelled && cancelled()) && time(NULL) - st.st_mtimespec.tv_sec < 5) {
            usleep(400000);
            stat(file.fileSystemRepresentation, &st);
            a = [MGArchive open:file cancelled:cancelled error:&e];
            if (a) e = nil;
        }
        if (a && !self.archive) {
            if (language) [a readNamesAs:language];
            NSString *closed = [MGSpaces of:_path] ? L(@"This archive can only be read. Unpack it to a folder to change its files.") : WhyNot(a, file);
            @synchronized (self) { _archive = a; _closed = closed; _time = st.st_mtimespec; _length = st.st_size; }
        }
    }
    [_opening unlock];
    if (!a && error) *error = e;
    return a;
}

static MGItem *Item(MGPacked *e, NSString *directory) {
    BOOL folder = e->kind == MGPackedFolder;
    MGItem *it = [MGItem itemWithName:e.name directory:directory folder:folder];
    it->isRemote = YES;
    it->isPackage = NO;
    it->size = MAX(e->size, 0);
    it->sizeKnown = folder || e->size >= 0;
    it->modified = e->time;
    it->mode = e->mode ? e->mode | 0600 : 0644;
    if (e->kind == MGPackedLink) { it->attributes |= MGAttrLink; it->kind = MGKindLink; it->size = (int64_t)[e->target lengthOfBytesUsingEncoding:NSUTF8StringEncoding]; it->sizeKnown = YES; }
    it->handle = e;
    [it prepareSortKey];
    return it;
}

/// Everything below a folder, folders before what is in them.
static void Below(MGPacked *top, NSString *path, BOOL folders, NSMutableArray<MGItem *> *items, BOOL (^cancelled)(void)) {
    NSMutableArray<NSArray *> *queue = [NSMutableArray arrayWithObject:@[top, path]];
    for (NSUInteger at = 0; at < queue.count && !(cancelled && cancelled()); at++) @autoreleasepool {
        for (MGPacked *e in ((MGPacked *)queue[at][0])->inside) {
            if (e->inside) [queue addObject:@[e, [queue[at][1] stringByAppendingPathComponent:e.name]]];
            if (!e->inside || folders) [items addObject:Item(e, queue[at][1])];
        }
    }
}

- (MGPacked *)folder:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGArchive *a = [self open:cancelled error:error];
    MGPacked *f = [a at:[self inside:path]];
    if (a && !f->inside) { if (error) *error = MGPosixError(ENOENT, path.lastPathComponent); return nil; }
    return f;
}

- (NSMutableArray<MGItem *> *)list:(NSString *)path flat:(BOOL)flat cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGPacked *f = [self folder:path cancelled:cancelled error:error];
    if (!f) return nil;
    NSMutableArray<MGItem *> *items = [NSMutableArray arrayWithCapacity:f->inside.count + 1];
    MGItem *parent = [MGItem parentItemForDirectory:path remote:YES];
    parent->leads = [self above:path];
    [items addObject:parent];
    if (flat) Below(f, path, NO, items, cancelled);
    else for (MGPacked *e in f->inside) [items addObject:Item(e, path)];
    [MGDirectory updateSizeRatios:items];
    return items;
}
- (NSArray<MGItem *> *)below:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGPacked *f = [self folder:path cancelled:cancelled error:error];
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    if (f) Below(f, path, YES, items, cancelled);
    return f ? items : nil;
}
- (int64_t)measure:(NSString *)path cancelled:(BOOL (^)(void))cancelled { MGPacked *f = [self folder:path cancelled:cancelled error:nil]; return f ? f->size : -1; }

- (void)search:(NSString *)folder name:(NSString *)name text:(NSString *)text limit:(NSUInteger)limit cancelled:(BOOL (^)(void))cancelled found:(void (^)(NSArray<MGItem *> *))found error:(NSError **)error {
    [self enter];
    NSMutableArray<MGItem *> *hits = [NSMutableArray array];
    NSMapTable<MGPacked *, MGItem *> *items = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray<MGPacked *> *files = [NSMutableArray array];
    for (MGItem *it in [self below:folder cancelled:cancelled error:error]) {
        if (it->isFolder || ![MGTools name:it->name fits:name]) continue;
        MGPacked *p = it->handle;
        if (!text.length) { if (hits.count < limit) [hits addObject:it]; }
        else if (p->kind == MGPackedFile && p->size <= MGTools.largestSearched) { [files addObject:p]; [items setObject:it forKey:p]; }
    }
    if (hits.count) found(hits.copy);
    if (files.count) {
        __block NSMutableData *all;
        __block NSUInteger count = 0;
        __block CFAbsoluteTime sent = CFAbsoluteTimeGetCurrent();
        BOOL (^over)(void) = ^BOOL { return count >= limit || (cancelled && cancelled()); };
        [self.archive read:files cancelled:over begun:^(MGPacked *p) { all = [NSMutableData dataWithCapacity:(NSUInteger)MAX(p->size, 0)]; }
            more:^BOOL(MGPacked *p, const void *bytes, NSUInteger length) {
                if (all.length + length > (NSUInteger)MGTools.largestSearched) return YES;   // it told another size
                [all appendBytes:bytes length:length];
                return YES;
            } over:^(MGPacked *p, NSError *e) {
                if (!e && !over() && [MGTools data:all containsText:text]) { [hits addObject:[items objectForKey:p]]; count++; }
                if (!hits.count || CFAbsoluteTimeGetCurrent() - sent < 0.15) return;
                found(hits.copy);
                [hits removeAllObjects];
                sent = CFAbsoluteTimeGetCurrent();
            }];
        if (hits.count) found(hits);
    }
    [self leave];
}

#pragma mark Content

- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    [self enter];
    [self take:loads tally:tally arrived:arrived];
    [self leave];
}
- (void)take:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    MGJob *job = tally.job;
    BOOL (^stopped)(void) = ^BOOL { return job.state == MGJobCancelled; };
    NSError *problem;
    MGArchive *a = [self open:stopped error:&problem];
    if (!a) { if (problem && !stopped()) [job report:problem]; return; }
    // What came from the internet keeps the mark of it, so that macOS asks before it runs.
    char text[256];
    ssize_t marked = getxattr(a.path.fileSystemRepresentation, Quarantine, text, sizeof text, 0, 0);
    const char *mark = text;
    NSMutableArray<MGLoad *> *links = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<MGLoad *> *> *bySource = [NSMutableDictionary dictionary];   // a file with several names is read once
    NSMutableArray<MGPacked *> *files = [NSMutableArray array];
    for (MGLoad *l in loads) {
        MGPacked *e = l->item->handle;
        if (e->kind == MGPackedLink) { [links addObject:l]; continue; }
        NSNumber *source = e->source == MGNoNumber ? nil : @(e->source);
        if (source && bySource[source]) { [bySource[source] addObject:l]; continue; }
        if (!source || e->kind == MGPackedSpecial) { [job report:MGError([NSString stringWithFormat:L(@"Skipped, because it is not a usual file: %@"), l->item->name])]; continue; }
        bySource[source] = [NSMutableArray arrayWithObject:l];
        [files addObject:e];
    }
    __block int fd = -1;
    __block NSError *failed;
    __block int64_t written = 0, checked = 0;
    [a read:files cancelled:stopped begun:^(MGPacked *f) {
        MGLoad *l = bySource[@(f->source)].firstObject;
        failed = nil;
        written = checked = 0;
        [tally now:l->item->name];
        fd = open(l->here.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, l->mode >= 0 ? l->mode & 0777 : 0644);
        if (fd < 0) failed = MGPosixError(errno, l->here.stringByDeletingLastPathComponent);
    } more:^BOOL(MGPacked *f, const void *bytes, NSUInteger length) {
        if (![tally moved:(int64_t)length]) return NO;
        written += (int64_t)length;
        if (f->size < 0 && written > checked + (64 << 20)) {
            struct statfs disk;
            checked = written;
            if (!fstatfs(fd, &disk) && (int64_t)disk.f_bavail * disk.f_bsize < LeastLeft) { failed = MGError([NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(written + LeastLeft), MGFormatBytes((int64_t)disk.f_bavail * disk.f_bsize)]); return NO; }
        }
        for (const char *p = bytes; length && !failed;) {
            ssize_t n = write(fd, p, length);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { failed = MGPosixError(errno, bySource[@(f->source)].firstObject->here.stringByDeletingLastPathComponent); break; }
            p += n; length -= (NSUInteger)n;
        }
        return !failed;
    } over:^(MGPacked *f, NSError *e) {
        NSArray<MGLoad *> *same = bySource[@(f->source)];
        MGLoad *first = same.firstObject;
        if (stopped()) failed = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
        if (e && !failed) failed = e.code == NSUserCancelledError ? e : MGError([NSString stringWithFormat:@"%@: %@", first->item->name, e.localizedDescription]);
        if (fd >= 0) {
            struct timespec times[2] = { { 0, UTIME_NOW }, { first->modified, 0 } };
            if (marked > 0) fsetxattr(fd, Quarantine, mark, (size_t)marked, 0, 0);
            if (first->modified > 0) futimens(fd, times);
            if (close(fd) && !failed) failed = MGPosixError(errno, first->here.stringByDeletingLastPathComponent);
            fd = -1;
        }
        const char *from = first->here.fileSystemRepresentation;
        if (failed) {
            unlink(from);
            if (e.code == NSUserCancelledError && !stopped()) [job cancel];   // no password, so nothing more
            else if (!stopped()) [job report:failed];
            return;
        }
        for (NSUInteger i = same.count; i-- > 0;) {   // the first one last, because it gets its name with `arrived`
            const char *to = same[i]->here.fileSystemRepresentation;
            if (i && clonefile(from, to, CLONE_NOFOLLOW) && copyfile(from, to, NULL, COPYFILE_ALL | COPYFILE_EXCL)) { [job report:MGPosixError(errno, same[i]->here.stringByDeletingLastPathComponent)]; continue; }
            if (i) [tally passed:same[i]->size];
            [tally fileDone];
            arrived(same[i]);
        }
    }];
    // Links come last, so that no file is ever written through one.
    for (MGLoad *l in links) {
        if (stopped()) return;
        MGPacked *e = l->item->handle;
        if (l->deep < 0 || !MGStaysInside(e->target, l->deep)) { [job report:MGError([NSString stringWithFormat:L(@"%@ is a link that leads out of the folder and was skipped."), l->item->name])]; continue; }
        if (symlink(e->target.fileSystemRepresentation, l->here.fileSystemRepresentation)) { [job report:MGPosixError(errno, l->here.stringByDeletingLastPathComponent)]; continue; }
        [tally fileDone];
        arrived(l);
    }
}

- (BOOL)fetch:(MGItem *)item to:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGPacked *e = item->handle;
    if (e->kind != MGPackedLink) return [MGCarry fetch:item from:self to:path cancelled:cancelled error:error];
    // Shown as what it says.
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    return [e->target writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:error];
}

#pragma mark Comparing

/// ZIP keeps every other second, and old archives the time without the zone.
static BOOL SameTime(int64_t a, int64_t b) { int64_t apart = llabs(a - b); return a && b && (apart <= 2 || llabs(apart - 3600) <= 2); }

+ (MGLikeness)item:(MGItem *)one as:(MGItem *)other {
    MGPacked *a = one->handle, *b = other->handle;
    if (!a || !b || a->kind != b->kind) return MGLikeDifferent;
    if (a->kind == MGPackedLink) return [a->target isEqualToString:b->target] ? MGLikeSame : MGLikeDifferent;
    if (a->size >= 0 && b->size >= 0 && a->size != b->size) return MGLikeDifferent;
    if (a->hasSum && b->hasSum) return a->sum == b->sum ? MGLikeSame : MGLikeDifferent;
    return a->size >= 0 && b->size >= 0 && SameTime(a->time, b->time) ? MGLikeSame : MGLikeUnknown;
}

- (MGLikeness)item:(MGItem *)item like:(NSString *)file cancelled:(BOOL (^)(void))cancelled {
    MGPacked *e = item->handle;
    struct stat st;
    if (!e || lstat(file.fileSystemRepresentation, &st)) return MGLikeDifferent;
    if (S_ISLNK(st.st_mode) || e->kind == MGPackedLink) {
        char target[PATH_MAX + 1];
        ssize_t n = e->kind == MGPackedLink ? readlink(file.fileSystemRepresentation, target, PATH_MAX) : -1;
        if (n >= 0) target[n] = 0;
        return n >= 0 && !strcmp(target, e->target.fileSystemRepresentation) ? MGLikeSame : MGLikeDifferent;
    }
    if (!S_ISREG(st.st_mode) || (e->size >= 0 && e->size != st.st_size)) return MGLikeDifferent;
    if (!e->hasSum) {
        return e->size >= 0 && SameTime(e->time, st.st_mtime) ? MGLikeSame : MGLikeUnknown;
    }
    if (st.st_flags & SF_DATALESS) return MGLikeUnknown;   // reading what is only in the cloud would download it
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return MGLikeUnknown;
    enum { Part = 1 << 18 };
    Bytef *buffer = malloc(Part);
    uLong sum = crc32(0, NULL, 0);
    ssize_t n;
    while ((n = read(fd, buffer, Part)) > 0 && !(cancelled && cancelled())) sum = crc32(sum, buffer, (uInt)n);
    free(buffer);
    close(fd);
    return n ? MGLikeUnknown : sum == e->sum ? MGLikeSame : MGLikeDifferent;
}
@end
