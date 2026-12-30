#import "MGTransfer.h"
#import "MGCarry.h"
#import "MGCopyOrder.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import "MGServerSpace.h"
#import <copyfile.h>
#import <os/lock.h>
#import <sys/clonefile.h>
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/vnode.h>

@implementation MGJob {
@public
    NSCondition *_gate;
    NSString *_firstError;
    BOOL _isWaiting;
}

- (instancetype)init {
    if ((self = [super init])) { _gate = [NSCondition new]; _detail = @""; _action = [MGAction new]; }
    return self;
}

- (BOOL)waiting { return _isWaiting; }
- (BOOL)finished { return self.state > MGJobPaused; }

- (void)togglePause {
    [_gate lock];
    if (self.state == MGJobRunning) self.state = MGJobPaused;
    else if (self.state == MGJobPaused) { self.state = MGJobRunning; [_gate broadcast]; }
    [_gate unlock];
}

- (void)cancel {
    [_gate lock];
    if (!self.finished) { self.state = MGJobCancelled; [_gate broadcast]; }
    [_gate unlock];
}

static double limit;           // bytes a second for all copying together, 0 for none
static CFAbsoluteTime next;    // when more bytes may follow
static os_unfair_lock gate = OS_UNFAIR_LOCK_INIT;
+ (void)limitSpeed:(double)megabytes { os_unfair_lock_lock(&gate); limit = MAX(0, megabytes) * 1048576; next = 0; os_unfair_lock_unlock(&gate); }
+ (double)speedLimit { os_unfair_lock_lock(&gate); double now = limit; os_unfair_lock_unlock(&gate); return now; }

- (void)pace:(int64_t)bytes {
    static const double Late = 0.25;
    os_unfair_lock_lock(&gate);
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent(), until = 0;
    if (limit > 0 && bytes > 0) until = next = (next > now - Late ? next : now) + bytes / limit;   // a sleep that took too long is made good, a pause is not
    os_unfair_lock_unlock(&gate);
    // In short pieces, so that Cancel, Pause and another limit work at once.
    while (until > (now = CFAbsoluteTimeGetCurrent()) && self.state != MGJobCancelled) {
        usleep((useconds_t)(MIN(0.05, until - now) * 1e6));
        os_unfair_lock_lock(&gate);
        if (!limit || next < until - 1e-6) until = 0;
        os_unfair_lock_unlock(&gate);
    }
}

- (BOOL)proceed {
    if (self.state == MGJobRunning) return YES;
    [_gate lock];
    while (self.state == MGJobPaused) [_gate wait];
    [_gate unlock];
    return self.state != MGJobCancelled;
}

- (void)report:(NSError *)error {
    _errorCount++;
    _firstError = _firstError ?: error.localizedDescription;
}

- (void)endWithDetail:(NSString *)detail {
    [_gate lock];
    if (self.state == MGJobCancelled) self.detail = L(@"Cancelled");
    else {
        if (!_errorCount) self.fraction = 1;
        self.detail = _errorCount ? [NSString stringWithFormat:L(@"Errors: %lu. %@"), _errorCount, _firstError] : detail;
        self.state = _errorCount ? MGJobFailed : MGJobDone;
    }
    [_gate unlock];
}
@end

/// An original that goes away once its copy is safely on the other disk.
@interface MGLeftover : NSObject {
@public
    NSString *from, *to;
    struct stat was;
    BOOL merged;
}
@end
@implementation MGLeftover
@end

/// The state of one running job; lives on its worker thread only.
@interface MGTransferWorker : NSObject {
@public
    MGJob *job;
    BOOL move;
    MGConflict conflict;
    MGCopyOrder *order;                           // nil for a plain copy
    BOOL replaces;                            // the file being copied takes the place of another one
    NSString *landed;                         // where it went
    NSMutableArray<NSArray<NSString *> *> *unmade;   // folders in which no file was wanted so far, and their originals
    int64_t total, done, currentBase;
    NSUInteger files, totalFiles;
    CFAbsoluteTime lastUpdate;
    NSString *current;
    NSString *asideName;
    NSString *aside;                          // the file being replaced, on a disk without a Trash
    NSMutableDictionary<NSString *, NSNumber *> *twins;   // pairs of folders, and whether they are one
    NSMutableArray<MGLeftover *> *leftovers;  // originals of a move to another disk, in the order of their deletion
    int64_t unsaved;                          // bytes of their copies that the disk may still hold in its memory
}
@end

@implementation MGTransferWorker

static int CopyProgress(int what, int stage, copyfile_state_t state, const char *src, const char *dst, void *context) {
    MGTransferWorker *w = (__bridge MGTransferWorker *)context;
    if (stage == COPYFILE_ERR) return COPYFILE_QUIT;
    if (what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS) {
        off_t copied = 0;
        copyfile_state_get(state, COPYFILE_STATE_COPIED, &copied);
        [w->job pace:w->currentBase + copied - w->done];
        w->done = w->currentBase + copied;
        [w update:NO];
    }
    return [w->job proceed] ? COPYFILE_CONTINUE : COPYFILE_QUIT;
}

- (void)update:(BOOL)force {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!force && now - lastUpdate < 0.08) return;
    lastUpdate = now;
    job.fraction = total > 0 ? MIN(1, (double)done / total) : 0;
    job.doneBytes = done;
    job.totalBytes = total;
    job.current = current;
    job.doneFiles = files;
    job.totalFiles = totalFiles;
}

/// The data goes to a temporary name first and is then renamed, so an interrupted copy never leaves a half-written
/// file under the final name nor destroys the one it was going to replace.
- (BOOL)copyFile:(NSString *)src to:(NSString *)dst size:(int64_t)size {
    current = src.lastPathComponent;
    currentBase = done;
    const char *from = src.fileSystemRepresentation;
    // Within one APFS disk the new file appears whole or not at all, so it needs no temporary name. Fails when the name is taken.
    if (!clonefile(from, dst.fileSystemRepresentation, CLONE_NOFOLLOW | CLONE_ACL)) {
        done = currentBase + size;
        landed = dst;
        [self update:NO];
        return YES;
    }
    NSString *temp = [dst.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    copyfile_state_t state = copyfile_state_alloc();
    copyfile_state_set(state, COPYFILE_STATE_STATUS_CB, CopyProgress);
    copyfile_state_set(state, COPYFILE_STATE_STATUS_CTX, (__bridge void *)self);
    // In small steps a limit is kept evenly; without one, large steps are fastest.
    uint32_t bufferSize = MGJob.speedLimit > 0 ? 64 << 10 : 1 << 20;
    copyfile_state_set(state, COPYFILE_STATE_BSIZE, &bufferSize);
    // COPYFILE_CLONE shares the blocks on APFS (instant, takes no space) and falls back to a normal copy elsewhere.
    int failed = copyfile(from, temp.fileSystemRepresentation, state, COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW);
    int code = errno;
    copyfile_state_free(state);
    if (job.state == MGJobCancelled) failed = 1;

    NSError *error = nil;
    if (failed) error = MGPosixError(code, src);
    else {
        BOOL replaced = replaces && [self makeRoomAt:dst];
        if (![MGFileOps rename:temp to:dst error:&error] && !replaced) dst = [self rename:temp nextTo:dst error:&error];
        if (replaced) { if (error) [self putBack]; else [self forgetOld]; }
    }

    if (error) {
        unlink(temp.fileSystemRepresentation);
        if (job.state != MGJobCancelled) [job report:error];
        return NO;
    }
    done = currentBase + size;
    landed = dst;
    [self update:NO];
    return YES;
}

/// Something has taken the name after the user was asked. It is not replaced: the new file gets a name of its own.
- (NSString *)rename:(NSString *)from nextTo:(NSString *)taken error:(NSError **)error {
    enum { Tries = 100 };
    NSString *to = taken;
    if (order) for (int i = 0; i < Tries && [MGFileOps exists:to]; i++) {
        to = [MGFileOps freePathFor:taken];
        *error = nil;
        if ([MGFileOps rename:from to:to error:error]) { [order isLate:taken.lastPathComponent]; return to; }
    }
    return taken;
}

/// The folders on the way to the first file that is wanted in them.
- (BOOL)makeWay {
    for (NSArray<NSString *> *pair in unmade) {
        if (mkdir(pair[1].fileSystemRepresentation, 0700)) { if (errno == EEXIST) continue; [job report:MGPosixError(errno, pair[1])]; return NO; }
        [job.action madeFolder:pair[1]];
    }
    return YES;
}

- (void)finish {
    if (total) [self update:YES];
    NSString *size = MGFormatBytes(done);
    [job endWithDetail:!done ? L(@"Done") : [NSString stringWithFormat:L(@"Done (%@)"), files > 1 ? [NSString stringWithFormat:L(@"files: %@, %@"), MGFormatCount(files), size] : size]];
}

/// Puts the file that is about to be replaced into the Trash. On a disk without one it only steps aside, until the new one is there.
- (BOOL)makeRoomAt:(NSString *)path {
    aside = nil;
    if (![MGFileOps exists:path]) return NO;
    NSString *trash = [MGFileOps trash:path error:nil];
    if (trash) { [job.action trashed:path to:trash]; return YES; }
    NSString *name = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (![MGFileOps rename:path to:name error:nil]) return NO;
    aside = name;
    asideName = path.lastPathComponent;
    return YES;
}

/// The new file is there, and the user chose to replace the old one.
- (void)forgetOld { if (aside) unlink(aside.fileSystemRepresentation); aside = nil; }

/// The new file did not arrive after all: the old one returns.
- (void)putBack {
    if (aside) {
        [MGFileOps rename:aside to:[aside.stringByDeletingLastPathComponent stringByAppendingPathComponent:asideName] error:nil];
        aside = nil;
        return;
    }
    MGStep *last = job.action.steps.lastObject;
    if ([MGFileOps rename:last->to to:last->from error:nil]) [job.action.steps removeLastObject];
}

/// A folder that went through as a whole is one step, whatever happened inside.
- (void)noteWhole:(NSString *)src to:(NSString *)dst since:(NSUInteger)first {
    NSMutableArray *steps = job.action.steps;
    [steps removeObjectsInRange:NSMakeRange(first, steps.count - first)];
    if (move) [job.action moved:src to:dst]; else [job.action created:dst];
}

static NSError *IsItself(NSString *path) { return MGError([NSString stringWithFormat:L(@"%@: source and destination are the same"), path.lastPathComponent]); }

/// Both have the size, the kind and the time of one file.
static BOOL Alike(struct stat a, struct stat b) { return a.st_size == b.st_size && a.st_mode == b.st_mode && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec; }

/// A disk that is reached in two ways, such as a shared folder that was connected twice, has other numbers for the same file. Moving
/// it onto itself would delete the only one. Files that differ are not the same, so the disks are seldom asked. `to` is NULL when
/// nothing seems to be there, which may be old news from a network disk.
- (MGTwins)twins:(NSString *)src :(struct stat)from :(NSString *)dst :(const struct stat *)to {
    NSString *one = src.stringByDeletingLastPathComponent, *other = dst.stringByDeletingLastPathComponent;
    if (!to || !Alike(from, *to)) {
        struct statfs a, b;
        if (statfs(one.fileSystemRepresentation, &a) || statfs(other.fileSystemRepresentation, &b)) return MGTwinsNo;
        if (a.f_flags & b.f_flags & MNT_LOCAL || (!to && !memcmp(&a.f_fsid, &b.f_fsid, sizeof a.f_fsid))) return MGTwinsNo;
    }
    NSString *pair = [NSString stringWithFormat:@"%@\n%@", one, other];
    twins = twins ?: [NSMutableDictionary dictionary];
    if (!twins[pair]) twins[pair] = @([MGFileOps make:^BOOL(NSString *n) { return !mkdir([other stringByAppendingPathComponent:n].fileSystemRepresentation, 0700); }
        other:^MGTwins(NSString *n) { return [MGFileOps folder:one has:n]; } take:^BOOL(NSString *n) { return [MGFileOps take:[other stringByAppendingPathComponent:n]]; }]);
    return twins[pair].unsignedCharValue;
}

/// Copies or moves one item, merging folders. YES when everything inside went through.
- (BOOL)process:(NSString *)src to:(NSString *)dst {
    if (![job proceed]) return NO;
    struct stat from, to;
    if (lstat(src.fileSystemRepresentation, &from)) { [job report:MGPosixError(errno, src)]; return NO; }
    BOOL exists = !lstat(dst.fileSystemRepresentation, &to);

    if (exists && from.st_dev == to.st_dev && from.st_ino == to.st_ino) {
        [job report:IsItself(src)];
        return NO;
    }
    // A link in the place of the file that it leads to would lead to itself.
    struct stat led;
    if (exists && S_ISLNK(from.st_mode) && !stat(src.fileSystemRepresentation, &led) && led.st_dev == to.st_dev && led.st_ino == to.st_ino && conflict != MGConflictSkip) {
        [job report:IsItself(src)];
        return NO;
    }
    BOOL merge = exists && S_ISDIR(from.st_mode) && S_ISDIR(to.st_mode);
    MGPattern *only = S_ISDIR(from.st_mode) ? nil : order.only;
    if (only && ![only fits:src.lastPathComponent size:from.st_size known:S_ISREG(from.st_mode) modified:from.st_mtime]) return NO;
    MGConflict answer = conflict;
    if (order && exists && !merge) {
        answer = [order answerAt:dst mixed:S_ISDIR(from.st_mode) || S_ISDIR(to.st_mode)];
        if (answer == MGConflictKeepBoth) {
            // A new name after a move onto itself makes no sense.
            MGTwins one = move ? [self twins:src :from :dst :&to] : MGTwinsNo;
            if (one == MGTwinsYes) return NO;
            if (one == MGTwinsDoubt) { [job report:MGPosixError(EACCES, dst.stringByDeletingLastPathComponent)]; return NO; }
            dst = [MGFileOps freePathFor:dst];
            exists = NO;
        }
    }
    if (exists && !merge) {
        BOOL folders = S_ISDIR(from.st_mode) || S_ISDIR(to.st_mode), older = to.st_mtime < from.st_mtime;
        if (answer == MGConflictSkip || (answer == MGConflictReplaceOlder && !folders && !older)) { if (S_ISREG(from.st_mode)) done += from.st_size; files++; return NO; }
        if (folders) {   // never replace a whole folder by a file or the reverse
            [job report:MGError([NSString stringWithFormat:L(@"%@: a file and a folder have the same name"), src.lastPathComponent])];
            return NO;
        }
    }
    MGTwins one = move ? [self twins:src :from :dst :exists ? &to : NULL] : MGTwinsNo;
    if (one == MGTwinsYes) return NO;   // it is where it was to go
    if (one == MGTwinsDoubt) { [job report:MGPosixError(EACCES, dst.stringByDeletingLastPathComponent)]; return NO; }
    if (order.only && S_ISDIR(from.st_mode)) return [self sift:src to:dst merge:merge];
    if (unmade.count && ![self makeWay]) return NO;
    if (move && !merge) {
        // A shared disk can show a link as the file that it leads to. With another name it would replace the only content, a copy has it.
        BOOL oneVolume = !exists || (from.st_dev == to.st_dev && !(Alike(from, to) && [MGFileOps isFar:dst])), replaced = exists && oneVolume && [self makeRoomAt:dst];
        BOOL went = oneVolume && [MGFileOps rename:src to:dst error:nil];
        if (oneVolume && !went && !replaced && order && !S_ISDIR(from.st_mode) && [MGFileOps exists:dst]) {
            NSError *e;
            NSString *free = [self rename:src nextTo:dst error:&e];
            if (free != dst) { dst = free; went = YES; }
        }
        if (went) { if (replaced) [self forgetOld]; [job.action moved:src to:dst]; return YES; }
        if (replaced) [self putBack];
        // Anything else, usually another volume: copy, then delete the original.
    }
    if (S_ISDIR(from.st_mode)) return [self processFolder:src to:dst merge:merge];
    if (!S_ISREG(from.st_mode) && !S_ISLNK(from.st_mode)) {
        [job report:MGError([NSString stringWithFormat:L(@"%@: not a regular file"), src.lastPathComponent])];
        return NO;
    }
    replaces = order ? exists : answer == MGConflictReplace || answer == MGConflictReplaceOlder;
    BOOL copied = [self copyFile:src to:dst size:S_ISREG(from.st_mode) ? from.st_size : 0];
    files++;
    if (!copied) return NO;
    dst = landed;
    if (move) [self dropLater:src to:dst was:from merged:NO];
    if (move) [job.action moved:src to:dst]; else [job.action created:dst];
    return YES;
}

/// A copy on a stick is at first only in the memory of the Mac. Pulled out in that moment, the stick would have
/// nothing and the original would be gone. So originals wait until macOS has written everything, in portions.
- (void)dropLater:(NSString *)src to:(NSString *)dst was:(struct stat)was merged:(BOOL)merged {
    enum { MostWaiting = 2000 };
    const int64_t mostBytes = 1LL << 30;
    MGLeftover *l = [MGLeftover new];
    l->from = src;
    l->to = dst;
    l->was = was;
    l->merged = merged;
    leftovers = leftovers ?: [NSMutableArray array];
    [leftovers addObject:l];
    if (S_ISREG(was.st_mode)) unsaved += was.st_size;
    if (leftovers.count >= MostWaiting || unsaved >= mostBytes) [self dropOriginals];
}

/// NO when something had to stay.
- (BOOL)dropOriginals {
    NSArray<MGLeftover *> *all = leftovers;
    leftovers = nil;
    unsaved = 0;
    if (!all.count) return YES;
    NSString *folder = all.lastObject->to.stringByDeletingLastPathComponent;
    // Servers and some file systems do not know this call; they have the file when it is closed.
    int failed = sync_volume_np(folder.fileSystemRepresentation, SYNC_VOLUME_WAIT);
    if (failed && failed != ENOTSUP && failed != EINVAL && failed != ENOSYS && failed != ENOTTY) { [job report:MGPosixError(failed, folder)]; return NO; }
    BOOL ok = YES;
    for (MGLeftover *l in all) {
        const char *from = l->from.fileSystemRepresentation;
        struct stat now, copy;
        if (S_ISDIR(l->was.st_mode)) {
            if (!rmdir(from)) { if (l->merged) [job.action removedFolder:l->from]; }
            else { if (ok) [job report:MGPosixError(errno, l->from)]; ok = NO; }   // after a file that stayed this is no news
            continue;
        }
        if (lstat(from, &now)) continue;
        BOOL there = !lstat(l->to.fileSystemRepresentation, &copy) && (!S_ISREG(l->was.st_mode) || copy.st_size == l->was.st_size);
        BOOL changed = now.st_size != l->was.st_size || now.st_mtimespec.tv_sec != l->was.st_mtimespec.tv_sec || now.st_mtimespec.tv_nsec != l->was.st_mtimespec.tv_nsec;
        if (!there || changed) { [job report:MGError([NSString stringWithFormat:L(@"%@ changed while it was being moved. The original stays."), l->from.lastPathComponent])]; ok = NO; }
        else if (unlink(from)) { [job report:MGPosixError(errno, l->from)]; ok = NO; }
    }
    return ok;
}

/// A folder of which only some files are wanted. It never goes away itself, and it is made only when there is something for it.
- (BOOL)sift:(NSString *)src to:(NSString *)dst merge:(BOOL)merge {
    unmade = unmade ?: [NSMutableArray array];
    if (!merge) [unmade addObject:@[src, dst]];
    NSArray<NSString *> *names = [self namesIn:src whole:NULL];
    for (NSString *name in names) {
        if (job.state == MGJobCancelled) break;
        @autoreleasepool { [self process:[src stringByAppendingPathComponent:name] to:[dst stringByAppendingPathComponent:name]]; }
    }
    if (!merge) {
        [unmade removeLastObject];
        if ([MGFileOps isFolder:dst]) copyfile(src.fileSystemRepresentation, dst.fileSystemRepresentation, NULL, COPYFILE_METADATA);
    }
    return NO;
}

- (BOOL)processFolder:(NSString *)src to:(NSString *)dst merge:(BOOL)merge {
    if (!merge && mkdir(dst.fileSystemRepresentation, 0700)) { [job report:MGPosixError(errno, dst)]; return NO; }
    if (!merge && twins) twins[[NSString stringWithFormat:@"%@\n%@", src, dst]] = @(MGTwinsNo);   // nobody had it before
    NSUInteger first = job.action.steps.count;
    if (!merge) [job.action created:dst];
    BOOL ok = YES;
    NSArray<NSString *> *names = [self namesIn:src whole:&ok];
    if (!names) return NO;
    for (NSString *name in names) {
        @autoreleasepool {
            if (![self process:[src stringByAppendingPathComponent:name] to:[dst stringByAppendingPathComponent:name]]) ok = NO;
        }
        if (job.state == MGJobCancelled) break;
    }
    if (job.state == MGJobCancelled) ok = NO;
    // Permissions and dates last: a read-only folder could not be filled otherwise.
    if (!merge) copyfile(src.fileSystemRepresentation, dst.fileSystemRepresentation, NULL, COPYFILE_METADATA);
    if (move && ok) {
        struct stat was = { 0 };
        lstat(src.fileSystemRepresentation, &was);
        [self dropLater:src to:dst was:was merged:merge];
    }
    if (!merge && (ok || !move)) [self noteWhole:src to:dst since:first];
    return ok;
}

/// What is in a folder; nil when it cannot be read, and `whole` is NO when some of it cannot.
- (NSArray<NSString *> *)namesIn:(NSString *)src whole:(BOOL *)whole {
    int fd = open(src.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) { [job report:MGPosixError(errno, src)]; return nil; }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    __block BOOL ok = YES;
    int code = MGEnumerateDirectory(fd, ^BOOL(const MGEntry *e) {
        NSString *name = [NSString stringWithUTF8String:e->name];
        if (name) [names addObject:name];
        else ok = NO;
        return YES;
    });
    close(fd);
    // Volumes without extended attributes (FAT, exFAT, SMB) keep them in "._name" files. copyfile() already carries
    // their content over and the system deletes them together with "name".
    struct statfs fs;
    if (!statfs(src.fileSystemRepresentation, &fs) && strcmp(fs.f_fstypename, "apfs") && strcmp(fs.f_fstypename, "hfs")) {
        NSSet *all = [NSSet setWithArray:names];
        [names filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *name, id _) {
            return ![name hasPrefix:@"._"] || ![all containsObject:[name substringFromIndex:2]];
        }]];
    }
    if (code || !ok) { [job report:MGPosixError(code ?: EILSEQ, src)]; if (whole) *whole = NO; }
    return names;
}
@end

#pragma mark Taking turns

/// Two copies at once make a spinning disk, a memory card or a network share slower than one after the other.
/// The built-in SSD takes several at a time.
static NSString *SlowDisk(NSString *path) {
    NSNumber *internal;
    NSURL *volume, *url = [NSURL fileURLWithPath:path];
    [url getResourceValue:&internal forKey:NSURLVolumeIsInternalKey error:nil];
    [url getResourceValue:&volume forKey:NSURLVolumeURLKey error:nil];
    return internal.boolValue || [volume.path isEqualToString:@"/"] ? nil : volume.path;
}

static NSCondition *turns;
static NSMapTable<MGJob *, NSSet<NSString *> *> *busyDisks;

/// A paused job lets the others go first.
static BOOL IsBusy(NSSet<NSString *> *disks) {
    for (MGJob *other in busyDisks) if (other.state == MGJobRunning && [disks intersectsSet:[busyDisks objectForKey:other]]) return YES;
    return NO;
}

/// Waits until no other job uses these disks. NO when the job was cancelled meanwhile.
static BOOL TakeTurn(MGJob *job, NSSet<NSString *> *disks) {
    [turns lock];
    while (IsBusy(disks) && job.state != MGJobCancelled) {
        job->_isWaiting = YES;
        [turns waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    }
    job->_isWaiting = NO;
    BOOL go = job.state != MGJobCancelled;
    if (go) [busyDisks setObject:disks forKey:job];
    [turns unlock];
    return go;
}

static void EndTurn(MGJob *job) {
    [turns lock];
    [busyDisks removeObjectForKey:job];
    [turns broadcast];
    [turns unlock];
}

@implementation MGTransfer

+ (void)initialize { if (self == MGTransfer.class) { turns = [NSCondition new]; busyDisks = [NSMapTable strongToStrongObjectsMapTable]; } }

+ (NSArray<NSString *> *)conflictsOf:(NSArray<NSString *> *)paths in:(NSString *)folder {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *p in paths) {
        NSString *target = [folder stringByAppendingPathComponent:p.lastPathComponent];
        if ([MGFileOps exists:target] && ![MGFileOps isSameFile:p as:target]) [names addObject:p.lastPathComponent];
    }
    return names;
}

/// Two folders become one, so what matters is the files inside them. Only names that both have are looked at.
static void FindClashes(NSString *path, NSString *target, NSUInteger most, NSMutableArray<NSArray<NSString *> *> *found) {
    struct stat from, to;
    if (found.count >= most || lstat(path.fileSystemRepresentation, &from) || lstat(target.fileSystemRepresentation, &to)) return;
    if (from.st_dev == to.st_dev && from.st_ino == to.st_ino) return;
    if (!S_ISDIR(from.st_mode) || !S_ISDIR(to.st_mode)) { [found addObject:@[path, target]]; return; }
    @autoreleasepool {
        for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
            FindClashes([path stringByAppendingPathComponent:name], [target stringByAppendingPathComponent:name], most, found);
    }
}

+ (NSArray<NSArray<NSString *> *> *)clashesOf:(NSArray<NSString *> *)paths in:(NSString *)folder most:(NSUInteger)most {
    NSMutableArray<NSArray<NSString *> *> *found = [NSMutableArray array];
    for (NSString *path in paths) {
        NSString *target = [folder stringByAppendingPathComponent:path.lastPathComponent];
        NSUInteger before = found.count;
        FindClashes(path, target, most, found);
        // A folder that only gets new files still says that it is there.
        if (found.count == before && before < most && [MGFileOps exists:target] && ![MGFileOps isSameFile:path as:target]) [found addObject:@[path, target]];
    }
    return found;
}

/// The folder that everything goes to, with those on the way to it.
+ (BOOL)makeWayTo:(NSString *)folder job:(MGJob *)job {
    if ([MGFileOps isFolder:folder]) return YES;
    NSString *above = folder.stringByDeletingLastPathComponent;
    if (above.length < folder.length && ![self makeWayTo:above job:job]) return NO;
    if (mkdir(folder.fileSystemRepresentation, 0777)) { [job report:MGPosixError(errno, folder)]; return NO; }
    [job.action madeFolder:folder];
    return YES;
}

+ (int64_t)sizeOf:(NSString *)path files:(NSUInteger *)files job:(MGJob *)job {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st)) return 0;
    if (!S_ISDIR(st.st_mode)) { ++*files; return st.st_size; }
    return MAX(0, [MGDirectory measure:path files:files cancelled:^BOOL { return job.state == MGJobCancelled; }]);
}

+ (MGJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move
           conflict:(MGConflict)conflict completion:(void (^)(MGJob *))completion {
    return [self transfer:paths to:folder move:move conflict:conflict order:nil completion:completion];
}
+ (MGJob *)carryOut:(MGCopyOrder *)order completion:(void (^)(MGJob *))completion {
    return [self transfer:order.paths to:order.folder move:order.move conflict:order.conflict order:order completion:completion];
}

+ (MGJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move
           conflict:(MGConflict)conflict order:(MGCopyOrder *)order completion:(void (^)(MGJob *))completion {
    if ([MGCarry carries:paths to:folder]) return [MGCarry transfer:paths to:folder move:move conflict:conflict order:order completion:completion];
    MGJob *job = [MGJob new];
    job.title = [NSString stringWithFormat:@"%@ %@ → %@", move ? L(@"Move:") : L(@"Copy:"),
                 paths.count == 1 ? paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items"), paths.count], folder.lastPathComponent];
    job.action.title = job.title;
    job.paths = paths;
    job.moves = move;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MGTransferWorker *w = [MGTransferWorker new];
        w->job = job;
        w->move = move;
        w->conflict = conflict;
        w->order = order;
        BOOL way = !order || [self makeWayTo:folder job:job];

        struct stat dst, src;
        BOOL haveDst = !stat(folder.fileSystemRepresentation, &dst);
        if (order.only) [order count:&w->totalFiles bytes:&w->total cancelled:^BOOL { return job.state == MGJobCancelled; }];
        else for (NSString *p in paths) {
            // A move within one volume is only a rename, there is nothing to measure.
            if (move && haveDst && !lstat(p.fileSystemRepresentation, &src) && src.st_dev == dst.st_dev) continue;
            w->total += [self sizeOf:p files:&w->totalFiles job:job];
        }
        NSMutableSet<NSString *> *disks = [NSMutableSet set];
        if (w->total) for (NSString *p in [paths arrayByAddingObject:folder]) { NSString *d = SlowDisk(p); if (d) [disks addObject:d]; }
        BOOL turn = TakeTurn(job, disks);
        [w update:YES];

        // Said before the first file rather than after half an hour.
        NSNumber *room;
        [[NSURL fileURLWithPath:folder] getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
        if (!room.longLongValue) [[NSURL fileURLWithPath:folder] getResourceValue:&room forKey:NSURLVolumeAvailableCapacityKey error:nil];
        BOOL other = haveDst && paths.count && !lstat(paths[0].fileSystemRepresentation, &src) && src.st_dev != dst.st_dev;   // on one disk copies take no space
        BOOL tight = other && room && w->total > room.longLongValue && !(order ? order.count : [self conflictsOf:paths in:folder].count);
        if (tight) [job report:MGError([NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(w->total), MGFormatBytes(room.longLongValue)])];

        // The answer about names that are taken is for what was there before. Of two files with one name that arrive together, from
        // different folders, both stay.
        // A disk knows best which names are the same, so what has arrived is known by its number, and by its name where numbers change.
        NSMutableSet *arrived = [NSMutableSet set];
        NSUInteger index = 0;
        if (!tight && way) for (NSString *p in paths) {
            if (![job proceed]) break;
            NSString *own = order ? [order nameAt:index++] : p.lastPathComponent, *target = [folder stringByAppendingPathComponent:own];
            if ([MGFileOps isFolder:folder inside:p] && !lstat(p.fileSystemRepresentation, &src) && S_ISDIR(src.st_mode)) {
                [job report:MGError([NSString stringWithFormat:L(@"%@: cannot copy a folder into itself"), p.lastPathComponent])];
                continue;
            }
            BOOL same = [MGFileOps isSameFile:p as:target];
            if (same && move) {   // "Photo.JPG" can still become "photo.jpg"
                NSError *e;
                if ([own isEqualToString:p.lastPathComponent]) continue;
                if ([MGFileOps rename:p to:target error:&e]) [job.action moved:p to:target]; else [job report:e];
                continue;
            }
            NSString *name = own.precomposedStringWithCanonicalMapping.lowercaseString;
            BOOL taken = !lstat(target.fileSystemRepresentation, &dst);
            // A copy beside itself makes sense, a new name after a move does not.
            if (!order && taken && move && conflict == MGConflictKeepBoth && !lstat(p.fileSystemRepresentation, &src) && [w twins:p :src :target :&dst] == MGTwinsYes) continue;
            if (same || (!order && conflict == MGConflictKeepBoth) || (taken && ([arrived containsObject:@(dst.st_ino)] || [arrived containsObject:name]))) { target = [MGFileOps freePathFor:target]; taken = NO; }
            [w process:p to:target];
            if (!lstat(target.fileSystemRepresentation, &src) && (!taken || src.st_ino != dst.st_ino || S_ISDIR(src.st_mode))) [arrived addObjectsFromArray:@[@(src.st_ino), name]];
        }
        [w dropOriginals];
        if (turn) EndTurn(job);
        [w finish];
        for (NSString *p in paths) [MGDirectory invalidateSizeOf:p];
        [MGDirectory invalidateSizeOf:folder];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(job); });
    });
    return job;
}

/// Performs one step backwards or forwards. The step then describes where the files are now.
/// Servers have no Trash. So a new file or folder goes away only while there is nothing in it.
+ (BOOL)step:(MGStep *)s undo:(BOOL)undo on:(MGServerSpace *)space error:(NSError **)error {
    if (s->kind == MGStepMoved) return [space rename:undo ? s->to : s->from to:undo ? s->from : s->to error:error];
    if (s->kind == MGStepFolderMade) {
        if (!undo) return [space makeFolder:s->to error:error];
        MGItem *it = [space.server itemAt:[space inside:s->to] error:nil];
        // With something in it, it is no longer only ours.
        if (it && it->isFolder) [space.server removeOne:it error:nil];
        return YES;
    }
    if (!undo) return [s->from isEqualToString:@"/"] ? [space makeFolder:s->to error:error] : [space makeFile:s->to error:error];
    MGItem *it = [space.server itemAt:[space inside:s->to] error:error];
    if (!it || (!it->isFolder && it->size)) { if (error) *error = *error ?: MGPosixError(it ? ENOTEMPTY : ENOENT, s->to); return NO; }
    s->from = it->isFolder ? @"/" : @"";
    return [space.server removeOne:it error:error];
}

+ (BOOL)step:(MGStep *)s undo:(BOOL)undo worker:(MGTransferWorker *)w {
    MGJob *job = w->job;
    NSError *error;
    MGServerSpace *space = [MGServerSpace at:s->to];
    if (space) {
        if ([self step:s undo:undo on:space error:&error]) return YES;
        [job report:error];
        return NO;
    }
    if (s->kind == MGStepFolderMade) {
        // With something in it, it is no longer only ours.
        if (undo ? !rmdir(s->to.fileSystemRepresentation) || errno == ENOTEMPTY || errno == ENOENT : !mkdir(s->to.fileSystemRepresentation, 0777) || errno == EEXIST) return YES;
        [job report:MGPosixError(errno, s->to)];
        return NO;
    }
    if (s->kind == MGStepFolderRemoved) {
        int failed = undo ? mkdir(s->from.fileSystemRepresentation, 0755) : rmdir(s->from.fileSystemRepresentation);
        if (failed) [job report:MGPosixError(errno, s->from)];
        return !failed;
    }
    if (s->kind == (undo ? MGStepCreated : MGStepTrashed)) {
        NSString *path = undo ? s->to : s->from, *trash = [MGFileOps trash:path error:&error];
        if (!trash) { [job report:error]; return NO; }
        if (undo) s->from = trash; else s->to = trash;
        return YES;
    }
    NSString *now = undo ? s->to : s->from, *back = undo ? s->from : s->to;
    if ([MGFileOps exists:back] && ![MGFileOps isSameFile:now as:back]) { [job report:MGPosixError(EEXIST, back)]; return NO; }
    if ([MGFileOps rename:now to:back error:&error]) return YES;
    struct stat a, b;
    if (lstat(now.fileSystemRepresentation, &a) || stat(back.stringByDeletingLastPathComponent.fileSystemRepresentation, &b) || a.st_dev == b.st_dev) {
        [job report:error];
        return NO;
    }
    return [w process:now to:back] && [w dropOriginals];   // another disk: copy, then delete
}

+ (MGJob *)perform:(MGAction *)action undo:(BOOL)undo completion:(void (^)(MGJob *, MGAction *, MGAction *))completion {
    MGJob *job = [MGJob new];
    job.title = [NSString stringWithFormat:undo ? L(@"Undo: %@") : L(@"Redo: %@"), action.title];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MGTransferWorker *w = [MGTransferWorker new];
        w->job = job;
        w->move = YES;
        w->conflict = MGConflictKeepBoth;
        MGAction *done = [MGAction title:action.title], *failed = [MGAction title:action.title];
        NSUInteger count = action.steps.count, tried = 0;
        for (MGStep *s in undo ? action.steps.reverseObjectEnumerator : action.steps.objectEnumerator) {
            @autoreleasepool {
                BOOL ok = [job proceed] && [self step:s undo:undo worker:w];
                [ok ? done.steps : failed.steps addObject:s];
                job.fraction = (double)++tried / count;
                for (NSString *p in @[s->from ?: @"", s->to ?: @""]) if (p.length) [MGDirectory invalidateSizeOf:p];
            }
        }
        // Both lists are in the order of the original action again.
        if (undo) for (MGAction *a in @[done, failed]) [a.steps setArray:a.steps.reverseObjectEnumerator.allObjects];
        [w finish];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(job, done, failed); });
    });
    return job;
}
@end
