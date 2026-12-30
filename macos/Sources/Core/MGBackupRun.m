#import "MGBackupRun.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGTools.h"
#import "MGWebLook.h"
#import <CommonCrypto/CommonDigest.h>
#import <copyfile.h>
#import <removefile.h>
#import <sys/clonefile.h>
#import <sys/mount.h>
#import <sys/resource.h>
#import <sys/stat.h>

@interface MGBackupResult () {
@public
    NSMutableDictionary<NSString *, NSString *> *_failed;
    NSMutableArray<NSString *> *_sent;
}
@property (readwrite) NSUInteger copied;
@property (readwrite) NSString *stopped;
@end
@implementation MGBackupResult
- (instancetype)init { if ((self = [super init])) { _failed = [NSMutableDictionary dictionary]; _sent = [NSMutableArray array]; } return self; }
@end

static int64_t Nanos(struct timespec t) { return (int64_t)t.tv_sec * NSEC_PER_SEC + t.tv_nsec; }
/// The nearest folder above a path that exists.
static NSString *Standing(NSString *path) {
    struct stat st;
    while (path.length > 1 && stat(path.fileSystemRepresentation, &st)) path = path.stringByDeletingLastPathComponent;
    return path;
}
static dev_t DiskOf(NSString *path) { struct stat st; return stat(Standing(path).fileSystemRepresentation, &st) ? -1 : st.st_dev; }
/// Files can be copied there without taking space or time.
static BOOL Clones(NSString *from, NSString *to) {
    struct statfs fs;
    dev_t disk = DiskOf(from);
    return disk != -1 && disk == DiskOf(to) && !statfs(Standing(to).fileSystemRepresentation, &fs) && !strcmp(fs.f_fstypename, "apfs");
}
static BOOL IsFull(int code) { return code == ENOSPC || code == EDQUOT; }

/// Copies a file, or clones it where the disk can. `sum` gets the SHA-256 of the copy. Returns 0, ECANCELED, EAGAIN when the file was changing, or errno.
static int Take(NSString *from, NSString *to, NSString **sum, struct stat *was, MGJob *job) {
    int in = open(from.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW), code = 0, out = -1;
    if (in < 0) return errno;
    if (fstat(in, was)) code = errno;
    else if (!S_ISREG(was->st_mode)) code = EFTYPE;
    BOOL cloned = !code && !fclonefileat(in, AT_FDCWD, to.fileSystemRepresentation, CLONE_NOOWNERCOPY);
    if (cloned) {
        close(in);
        struct stat got;
        // A locked file could not be moved to its place.
        lchflags(to.fileSystemRepresentation, 0);
        if ((in = open(to.fileSystemRepresentation, O_RDONLY | O_CLOEXEC)) < 0 && errno == EACCES && !chmod(to.fileSystemRepresentation, 0600)) in = open(to.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (in < 0 || fstat(in, &got)) code = errno;
        else { was->st_size = got.st_size; was->st_mtimespec = got.st_mtimespec; }   // the copy is of one moment
    } else if (!code) {
        out = open(to.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (out < 0) code = errno;
    }
    if (!code && (sum || out >= 0)) {
        enum { Piece = 1 << 20 };
        uint8_t *buffer = malloc(Piece), digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256_CTX all;
        CC_SHA256_Init(&all);
        for (ssize_t n; !code && (n = read(in, buffer, Piece));) {
            if (n < 0) { code = errno; break; }
            if (sum) CC_SHA256_Update(&all, buffer, (CC_LONG)n);
            for (ssize_t done = 0, w; !code && out >= 0 && done < n; done += w) if ((w = write(out, buffer + done, n - done)) < 0) { code = errno; w = 0; }
            if (![job proceed]) code = ECANCELED;
        }
        free(buffer);
        CC_SHA256_Final(digest, &all);
        if (sum && !code) {
            NSMutableString *text = [NSMutableString stringWithCapacity:64];
            for (size_t i = 0; i < sizeof digest; i++) [text appendFormat:@"%02x", digest[i]];
            *sum = text;
        }
    }
    if (out >= 0) {
        struct stat now;
        if (!code && (fstat(in, &now) || now.st_size != was->st_size || Nanos(now.st_mtimespec) != Nanos(was->st_mtimespec))) code = EAGAIN;
        if (!code) fcopyfile(in, out, NULL, COPYFILE_XATTR);
        struct timespec times[2] = { was->st_atimespec, was->st_mtimespec };
        if (!code && (fchmod(out, was->st_mode & 0777) || futimens(out, times))) code = errno;
        if (close(out) && !code) code = errno;
    }
    if (in >= 0) close(in);
    if (code) unlink(to.fileSystemRepresentation);
    return code;
}

static NSString *FolderName(void) {
    static NSDateFormatter *form;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ form = [NSDateFormatter new]; form.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]; form.dateFormat = @"yyyy-MM-dd HH-mm-ss"; });
    @synchronized (form) { return [form stringFromDate:NSDate.date]; }
}

static BOOL MakeFolder(NSString *path) { return [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil]; }

@implementation MGBackupRun

+ (int64_t)freeAt:(NSString *)path {
    struct statfs fs;
    return statfs(Standing(path).fileSystemRepresentation, &fs) ? 0 : (int64_t)fs.f_bavail * fs.f_bsize;
}
+ (int64_t)reserveAt:(NSString *)path {
    struct statfs fs;
    return statfs(Standing(path).fileSystemRepresentation, &fs) ? 0 : MAX((int64_t)5 << 30, (int64_t)fs.f_blocks * fs.f_bsize / 20);
}
static NSString *Desk(MGBackup *b) { return [b.place stringByAppendingPathComponent:@"desk"]; }
+ (void)tidy:(MGBackup *)b { [NSFileManager.defaultManager removeItemAtPath:Desk(b) error:nil]; }

+ (int64_t)spaceFor:(NSArray<MGBackupFile *> *)files of:(MGBackup *)b goes:(BOOL (^)(MGBackupFile *, NSUInteger))goes {
    BOOL free[MGBackupMostPlaces];
    for (NSUInteger i = 0; i < b.places.count; i++) free[i] = Clones(b.place, b.places[i].folder);
    BOOL near = YES;
    for (NSString *s in b.sources) near &= Clones(s, b.place);
    int64_t all = 0;
    for (MGBackupFile *f in files) {
        BOOL any = NO;   // copies on one disk share what they hold
        for (NSUInteger i = 0; i < b.places.count; i++) if (goes(f, i)) { if (free[i]) any = YES; else all += f->size; }
        if (any && (b.isEncrypted || !near)) all += f->size;
    }
    return all;
}

/// The path of a file in a place: as it is spelled there, or as it is here.
static NSString *TargetOf(MGBackup *b, NSUInteger i, MGBackupFile *f) {
    return [b.places[i].folder stringByAppendingPathComponent:f->names[i] ?: b.isEncrypted ? [f->key stringByAppendingString:@".mgenc"] : f->key];
}
static NSString *EarlierOf(MGBackup *b, NSUInteger i, NSString *stamp, NSString *target) {
    return [[[b.places[i].folder stringByAppendingPathComponent:b.earlier] stringByAppendingPathComponent:stamp] stringByAppendingPathComponent:[target substringFromIndex:b.places[i].folder.length + 1]];
}

/// Puts a finished file to its place in one step. What was there is in `earlier` afterwards. The new file goes there first, and then both change
/// places, so nothing ever leaves the folder of the cloud, and nobody has to download anything.
static int Settle(NSString *new, NSString *target, NSString *earlier) {
    const char *from = new.fileSystemRepresentation, *to = target.fileSystemRepresentation;
    if (!earlier) {
        if (!renamex_np(from, to, RENAME_EXCL)) return 0;
        if (errno != ENOTSUP && errno != EINVAL) return errno;
        struct stat st;
        return !lstat(to, &st) ? EEXIST : rename(from, to) ? errno : 0;
    }
    const char *old = earlier.fileSystemRepresentation;
    if (!MakeFolder(earlier.stringByDeletingLastPathComponent)) return errno ?: EACCES;
    struct stat st;
    if (!lstat(old, &st)) return EEXIST;
    if (rename(from, old)) return errno;
    if (!renamex_np(old, to, RENAME_SWAP)) return 0;
    int code = errno;
    if (rename(old, from)) return errno;
    if (code != ENOTSUP && code != EINVAL) return code;
    // A disk that cannot do that. When the program ends in between, the next copy finds the file missing and brings it back.
    if (rename(to, old)) return errno;
    if (!rename(from, to)) return 0;
    code = errno;
    rename(old, to);
    return code;
}

static NSString *Reason(int code, MGBackupPlace *place, NSString *path) {
    if (IsFull(code)) return [NSString stringWithFormat:L(@"%@ is full."), place.title];
    return MGPosixError(code, path).localizedDescription;
}

+ (NSArray<MGBackupResult *> *)resultsOf:(MGBackup *)b {
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < b.places.count; i++) {
        MGBackupResult *r = [MGBackupResult new];
        if (!b.places[i].isThere) r.stopped = [NSString stringWithFormat:L(@"The folder of %@ is not there, the copy waits."), b.places[i].title];
        [all addObject:r];
    }
    return all;
}

/// Whether a file there is still the one that was seen. nil when it is, or the reason.
static NSString *Moved(MGBackupFile *f, NSUInteger i, NSString *target) {
    struct stat st;
    if (lstat(target.fileSystemRepresentation, &st)) return f->thereSize[i] < 0 || errno == ENOENT ? nil : MGPosixError(errno, target).localizedDescription;
    if (!S_ISREG(st.st_mode)) return L(@"This is not an ordinary file.");
    if (f->thereSize[i] < 0) return L(@"A file with this name has appeared in the meantime.");
    return st.st_size == f->thereSize[i] && llabs((int64_t)st.st_mtimespec.tv_sec - f->thereTime[i]) <= 2 ? nil : L(@"It has changed in the cloud in the meantime.");
}

+ (NSArray<MGBackupResult *> *)copy:(NSArray<MGBackupFile *> *)files of:(MGBackup *)b goes:(BOOL (^)(MGBackupFile *, NSUInteger))goes last:(BOOL (^)(void))last job:(MGJob *)job {
    NSArray<MGBackupResult *> *results = [self resultsOf:b];
    NSArray<MGBackupPlace *> *places = b.places;
    const NSUInteger n = places.count;
    NSString *desk = Desk(b), *stamp = FolderName();
    MGSecret *secret = b.secret;
    if (b.isEncrypted && !secret) { for (MGBackupResult *r in results) r.stopped = L(@"The password is needed for it."); return results; }
    [NSFileManager.defaultManager createDirectoryAtPath:desk withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    if (secret && ![secret.salt isEqual:b.salt]) { for (MGBackupResult *r in results) r.stopped = L(@"The password is needed for it."); return results; }
    // Once more, just before the first file: another computer may have begun there in the meantime.
    if (secret) for (NSUInteger i = 0; i < n; i++) {
        NSDictionary *there = places[i].isThere ? MGBackupFilesIn(places[i].folder, YES, b.earlier.precomposedStringWithCanonicalMapping, NO, [NSMutableArray array], nil) : nil;
        if (there && MGBackupIsForeign(b, places[i], there)) results[i].stopped = MGBackupForeignText(places[i]);
    }
    [b uses];
    // A program that locks things away from its own files would start here with an earlier version of the same second.
    for (int again = 0; again < 100; again++) {
        BOOL taken = NO;
        for (MGBackupPlace *p in places) taken |= [MGFileOps exists:[[p.folder stringByAppendingPathComponent:b.earlier] stringByAppendingPathComponent:stamp]];
        if (!taken) break;
        stamp = [FolderName() stringByAppendingFormat:@" %d", again + 2];
    }
    BOOL cloned[MGBackupMostPlaces], *clones = cloned;
    for (NSUInteger i = 0; i < n; i++) clones[i] = Clones(desk, places[i].folder);
    int64_t reserve = [self reserveAt:desk];

    job.totalFiles = files.count;
    int64_t bytes = 0;
    for (MGBackupFile *f in files) bytes += f->size;
    job.totalBytes = bytes;
    NSMutableArray<MGBackupFile *> *queue = [files mutableCopy], *again = [NSMutableArray array];
    for (NSUInteger at = 0; at < queue.count || again.count; at++) @autoreleasepool {
        BOOL second = at >= queue.count;
        if (second) { [queue addObjectsFromArray:again]; [again removeAllObjects]; }   // those that were changing, once more at the end
        second = at >= files.count;
        MGBackupFile *f = queue[at];
        NSMutableIndexSet *to = [NSMutableIndexSet indexSet];
        for (NSUInteger i = 0; i < n; i++) if (!results[i].stopped && goes(f, i)) [to addIndex:i];
        if (![job proceed] || (last && last())) break;
        if (!to.count) { if (!second) { job.doneFiles++; job.doneBytes += f->size; } continue; }
        job.current = f->path;

        // One copy on this Mac first: the source is read once, and all clouds get the same.
        NSString *master = [desk stringByAppendingPathComponent:[NSUUID.UUID.UUIDString stringByAppendingString:@".mgpart"]], *sum;
        __block NSString *why;
        void (^fail)(NSUInteger, NSString *) = ^(NSUInteger i, NSString *reason) { results[i]->_failed[f->key] = reason; };
        BOOL plainFree = Clones(f->path, desk);
        if ((!plainFree || b.isEncrypted) && [self freeAt:desk] - f->size < reserve) {
            [to enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { results[i].stopped = L(@"Paused, there is little space left on the computer."); }];
            continue;
        }
        struct stat was;
        int code = Take(f->path, master, b.isEncrypted ? NULL : &sum, &was, job);
        if (code == ECANCELED) break;
        if (code == EAGAIN && !second) { [again addObject:f]; continue; }
        if (code) {
            why = code == EAGAIN ? L(@"It was being changed while it was copied.") : code == ENOENT ? L(@"This file is no longer here.") : MGPosixError(code, f->path).localizedDescription;
            [to enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { fail(i, why); }];
            if (!second) { job.doneFiles++; job.doneBytes += f->size; }
            continue;
        }
        if (secret) {
            NSString *locked = [master stringByAppendingString:@"-e"];
            NSError *e;
            BOOL done = [MGTools encrypt:master to:locked secret:secret sum:&sum job:job error:&e];
            unlink(master.fileSystemRepresentation);
            master = locked;
            if (!done) {
                if (![job proceed]) break;
                [to enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { fail(i, e.localizedDescription ?: @""); }];
                continue;
            }
            struct timespec times[2] = { was.st_atimespec, was.st_mtimespec };
            utimensat(AT_FDCWD, master.fileSystemRepresentation, times, 0);
        }

        [to enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
            MGBackupPlace *place = places[i];
            if (!place.isThere) { results[i].stopped = [NSString stringWithFormat:L(@"The folder of %@ is not there, the copy waits."), place.title]; return; }
            NSString *target = TargetOf(b, i, f), *moved = Moved(f, i, target);
            if (moved) { fail(i, moved); return; }
            struct stat old;
            BOOL replaces = !lstat(target.fileSystemRepresentation, &old);
            MGWebEntry *known = [place.record at:f->key];
            MGWebEntry *entry = [MGWebEntry new];
            entry->size = was.st_size;
            entry->time = Nanos(was.st_mtimespec);
            entry->mode = was.st_mode & 07777;
            entry->when = time(NULL);
            entry->sum = sum;
            if (replaces && !secret && known && [known->sum isEqualToString:sum] && known->thereSize == old.st_size && llabs((int64_t)old.st_mtimespec.tv_sec - known->thereTime) <= 2) {
                // Only the date was another one.
                entry->thereSize = known->thereSize; entry->thereTime = known->thereTime;
                [place.record set:entry at:f->key];
                results[i].copied++;
                return;
            }
            NSString *folder = target.stringByDeletingLastPathComponent;
            if (!MakeFolder(folder)) { fail(i, MGPosixError(errno ?: EACCES, folder).localizedDescription); return; }
            NSString *earlier = replaces ? EarlierOf(b, i, stamp, target) : nil;
            struct stat size;
            entry->thereSize = stat(master.fileSystemRepresentation, &size) ? 0 : size.st_size;
            entry->thereTime = was.st_mtimespec.tv_sec;
            [place.record began:f->key entry:entry];
            int result = 0;
            for (int near = !clones[i]; near < 2; near++) {   // a disk of its own, or a folder that takes nothing from outside
                NSString *temp = [near ? folder : desk stringByAppendingPathComponent:[NSString stringWithFormat:@".mg-%@.mgpart", NSUUID.UUID.UUIDString]];
                if (near && !clones[i] && DiskOf(folder) == DiskOf(desk) && [self freeAt:folder] - f->size < reserve) { [place.record ended:f->key]; results[i].stopped = L(@"Paused, there is little space left on the computer."); return; }
                struct stat ignored;
                result = Take(master, temp, NULL, &ignored, job);
                if (!result) result = Settle(temp, target, earlier);
                if (result) unlink(temp.fileSystemRepresentation);
                if (result != EXDEV && result != EPERM) break;
            }
            struct stat now;
            if (!result && stat(target.fileSystemRepresentation, &now)) result = errno;
            if (result) {
                [place.record ended:f->key];
                if (result == ECANCELED) return;
                if (IsFull(result)) results[i].stopped = Reason(result, place, target);
                fail(i, Reason(result, place, target));
                return;
            }
            entry->thereSize = now.st_size;
            entry->thereTime = now.st_mtimespec.tv_sec;
            [place.record set:entry at:f->key];
            [place.record ended:f->key];
            [place.left set:nil at:f->key];
            results[i].copied++;
            [results[i]->_sent addObject:target];
        }];
        unlink(master.fileSystemRepresentation);
        if (!second) { job.doneFiles++; job.doneBytes += f->size; }
        job.fraction = bytes ? (double)job.doneBytes / bytes : (double)job.doneFiles / files.count;
    }
    [self tidy:b];
    return results;
}

+ (NSArray<MGBackupResult *> *)putAway:(NSArray<MGBackupFile *> *)files of:(MGBackup *)b job:(MGJob *)job {
    NSArray<MGBackupResult *> *results = [self resultsOf:b];
    NSString *stamp = FolderName();
    for (MGBackupFile *f in files) @autoreleasepool {
        if (![job proceed]) break;
        for (NSUInteger i = 0; i < b.places.count; i++) {
            if (results[i].stopped || f->states[i] != MGBackupGone) continue;
            NSString *target = TargetOf(b, i, f), *earlier = EarlierOf(b, i, stamp, target), *moved = Moved(f, i, target);
            if (!moved && !MakeFolder(earlier.stringByDeletingLastPathComponent)) moved = MGPosixError(errno ?: EACCES, earlier).localizedDescription;
            int code = moved ? 0 : Settle(target, earlier, nil);
            if (code) moved = Reason(code, b.places[i], target);
            if (moved) { results[i]->_failed[f->key] = moved; continue; }
            [b.places[i].record set:nil at:f->key];
            results[i].copied++;
            // Folders with nothing in them any more.
            for (NSString *up = target.stringByDeletingLastPathComponent; up.length > b.places[i].folder.length; up = up.stringByDeletingLastPathComponent) {
                unlink([up stringByAppendingPathComponent:@".DS_Store"].fileSystemRepresentation);
                if (rmdir(up.fileSystemRepresentation)) break;
            }
        }
    }
    return results;
}

+ (void)leave:(NSArray<MGBackupFile *> *)files of:(MGBackup *)b {
    for (MGBackupFile *f in files) for (NSUInteger i = 0; i < b.places.count; i++) {
        if (f->states[i] != MGBackupOdd && f->states[i] != MGBackupOther) continue;
        MGWebEntry *e = [MGWebEntry new];
        e->size = f->size; e->time = f->time; e->thereSize = f->thereSize[i]; e->thereTime = f->thereTime[i]; e->when = time(NULL);
        [b.places[i].left set:e at:f->key];
    }
}

#pragma mark Earlier versions

+ (NSDate *)dateOf:(NSString *)version {
    static NSRegularExpression *form;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ form = [NSRegularExpression regularExpressionWithPattern:@"\\A(\\d{4})-(\\d\\d)-(\\d\\d) (\\d\\d)-(\\d\\d)-(\\d\\d)( \\d{1,3})?\\z" options:0 error:nil]; });
    NSTextCheckingResult *m = [form firstMatchInString:version options:0 range:NSMakeRange(0, version.length)];
    if (!m) return nil;
    NSInteger v[6];
    for (int i = 0; i < 6; i++) v[i] = [version substringWithRange:[m rangeAtIndex:i + 1]].integerValue;
    NSDateComponents *c = [NSDateComponents new];
    c.year = v[0]; c.month = v[1]; c.day = v[2]; c.hour = v[3]; c.minute = v[4]; c.second = v[5];
    return [[NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian] dateFromComponents:c];
}
static NSString *Earlier(MGBackup *b, MGBackupPlace *p) { return [p.folder stringByAppendingPathComponent:b.earlier]; }

+ (NSArray<NSString *> *)versionsIn:(MGBackupPlace *)place of:(MGBackup *)b {
    if (!place.isThere) return @[];
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:Earlier(b, place) error:nil]) if ([self dateOf:name]) [all addObject:name];
    [all sortUsingComparator:^(NSString *x, NSString *y) { return [y compare:x options:NSNumericSearch]; }];
    return all;
}

+ (NSDictionary<NSString *, MGWebSide *> *)filesOf:(NSString *)version in:(MGBackupPlace *)place of:(MGBackup *)b deep:(BOOL)deep {
    if (!place.isThere) return @{};
    NSString *folder = version ? [Earlier(b, place) stringByAppendingPathComponent:version] : place.folder;
    return MGBackupFilesIn(folder, b.isEncrypted, version ? nil : b.earlier.precomposedStringWithCanonicalMapping, deep, [NSMutableArray array], nil);
}

+ (NSUInteger)restore:(NSArray<NSString *> *)keys from:(NSDictionary<NSString *, MGWebSide *> *)files version:(NSString *)version in:(MGBackupPlace *)place of:(MGBackup *)b secret:(MGSecret *)secret to:(NSString *)folder job:(MGJob *)job {
    NSString *from = version ? [Earlier(b, place) stringByAppendingPathComponent:version] : place.folder;
    int64_t bytes = 0;
    for (NSString *key in keys) { MGWebSide *s = files[key]; if (s) bytes += s->size; }
    job.totalBytes = bytes;
    job.totalFiles = keys.count;
    // The content of files that are only in the cloud is fetched now; the user was told how much it is.
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_ON);
    NSUInteger done = 0;
    for (NSString *key in keys) @autoreleasepool {
        MGWebSide *s = files[key];
        if (!s) continue;
        if (![job proceed]) break;
        NSString *source = [from stringByAppendingPathComponent:s->name], *target = [folder stringByAppendingPathComponent:key];
        job.current = target;
        if ([self freeAt:folder] - s->size < 200 << 20) { [job report:MGPosixError(ENOSPC, target)]; break; }
        NSError *e;
        if (!MakeFolder(target.stringByDeletingLastPathComponent)) e = MGPosixError(errno ?: EACCES, target);
        else {
            target = [MGFileOps freePathFor:target];
            if (b.isEncrypted) {
                if ([MGTools decrypt:source to:target secret:secret error:&e]) {
                    struct timespec times[2] = { { .tv_nsec = UTIME_NOW }, { .tv_sec = s->time } };
                    utimensat(AT_FDCWD, target.fileSystemRepresentation, times, 0);
                }
            } else {
                struct stat was;
                NSString *temp = [target.stringByDeletingLastPathComponent stringByAppendingPathComponent:[NSString stringWithFormat:@".mg-%@.mgpart", NSUUID.UUID.UUIDString]];
                int code = Take(source, temp, NULL, &was, job);
                if (!code && (code = Settle(temp, target, nil))) unlink(temp.fileSystemRepresentation);
                if (code == ECANCELED) break;
                if (code) e = MGPosixError(code, target);
            }
        }
        if (e) [job report:MGError([NSString stringWithFormat:@"%@: %@", key.lastPathComponent, e.localizedDescription])]; else done++;
        job.doneFiles++;
        job.doneBytes += s->size;
        job.fraction = bytes ? (double)job.doneBytes / bytes : 0;
    }
    return done;
}

+ (void)clear:(NSArray<NSString *> *)versions in:(MGBackupPlace *)place of:(MGBackup *)b job:(MGJob *)job {
    for (NSString *v in versions) {
        if (![job proceed]) return;
        if (![self dateOf:v] || !place.isThere) continue;   // nothing but folders that this program has made
        NSString *folder = [Earlier(b, place) stringByAppendingPathComponent:v];
        struct stat st;
        if (lstat(folder.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode)) continue;
        if (removefile(folder.fileSystemRepresentation, NULL, REMOVEFILE_RECURSIVE)) [job report:MGPosixError(errno, folder)];
    }
    rmdir(Earlier(b, place).fileSystemRepresentation);
}

#pragma mark Sending

static MGBackupSending (^answer)(NSString *);
+ (MGBackupSending (^)(NSString *))answer { return answer; }
+ (void)setAnswer:(MGBackupSending (^)(NSString *))block { answer = [block copy]; }

+ (MGBackupSending)sendingOf:(NSString *)path error:(NSError **)error {
    if (answer) return answer(path);
    NSURL *url = [NSURL fileURLWithPath:path];
    NSDictionary<NSURLResourceKey, id> *v = [url resourceValuesForKeys:@[NSURLUbiquitousItemIsUploadedKey, NSURLUbiquitousItemIsUploadingKey, NSURLUbiquitousItemUploadingErrorKey] error:nil];
    if (error) *error = v[NSURLUbiquitousItemUploadingErrorKey];
    if (v[NSURLUbiquitousItemUploadingErrorKey]) return MGBackupSendingFailed;
    if ([v[NSURLUbiquitousItemIsUploadedKey] boolValue]) return MGBackupSendingDone;
    return v[NSURLUbiquitousItemIsUploadedKey] || v[NSURLUbiquitousItemIsUploadingKey] ? MGBackupSendingOn : MGBackupSendingUnknown;
}

static BOOL (^going)(NSString *);
+ (BOOL (^)(NSString *))going { return going; }
+ (void)setGoing:(BOOL (^)(NSString *))block { going = [block copy]; }
+ (BOOL)canLetGo:(NSString *)root { return [root containsString:@"/Library/Mobile Documents/"]; }
+ (BOOL)letGo:(NSString *)path {
    if (going) return going(path);
    struct stat st;
    if (!lstat(path.fileSystemRepresentation, &st) && (st.st_flags & SF_DATALESS)) return YES;
    return [NSFileManager.defaultManager evictUbiquitousItemAtURL:[NSURL fileURLWithPath:path] error:nil];
}
@end
