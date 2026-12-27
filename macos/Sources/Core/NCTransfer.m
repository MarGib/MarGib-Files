#import "NCTransfer.h"
#import "NCDirectory.h"
#import "NCFileOps.h"
#import "NCHistory.h"
#import "NCLocalization.h"
#import <copyfile.h>
#import <sys/clonefile.h>
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/vnode.h>

@implementation NCJob {
@public
    NSCondition *_gate;
    NSString *_firstError;
    BOOL _isWaiting;
}

- (instancetype)init {
    if ((self = [super init])) { _gate = [NSCondition new]; _detail = @""; _action = [NCAction new]; }
    return self;
}

- (BOOL)waiting { return _isWaiting; }
- (BOOL)finished { return self.state > NCJobPaused; }

- (void)togglePause {
    [_gate lock];
    if (self.state == NCJobRunning) self.state = NCJobPaused;
    else if (self.state == NCJobPaused) { self.state = NCJobRunning; [_gate broadcast]; }
    [_gate unlock];
}

- (void)cancel {
    [_gate lock];
    if (!self.finished) { self.state = NCJobCancelled; [_gate broadcast]; }
    [_gate unlock];
}

- (BOOL)proceed {
    if (self.state == NCJobRunning) return YES;
    [_gate lock];
    while (self.state == NCJobPaused) [_gate wait];
    [_gate unlock];
    return self.state != NCJobCancelled;
}

- (void)report:(NSError *)error {
    _errorCount++;
    _firstError = _firstError ?: error.localizedDescription;
}

- (void)endWithDetail:(NSString *)detail {
    [_gate lock];
    if (self.state == NCJobCancelled) self.detail = L(@"Cancelled");
    else {
        if (!_errorCount) self.fraction = 1;
        self.detail = _errorCount ? [NSString stringWithFormat:L(@"Errors: %lu. %@"), _errorCount, _firstError] : detail;
        self.state = _errorCount ? NCJobFailed : NCJobDone;
    }
    [_gate unlock];
}
@end

/// An original that goes away once its copy is safely on the other disk.
@interface NCLeftover : NSObject {
@public
    NSString *from, *to;
    struct stat was;
    BOOL merged;
}
@end
@implementation NCLeftover
@end

/// The state of one running job; lives on its worker thread only.
@interface NCTransferWorker : NSObject {
@public
    NCJob *job;
    BOOL move;
    NCConflict conflict;
    uint32_t bufferSize;
    int64_t total, done, currentBase;
    NSUInteger files, totalFiles;
    CFAbsoluteTime lastUpdate;
    NSString *current;
    NSString *asideName;
    NSString *aside;                          // the file being replaced, on a disk without a Trash
    NSMutableArray<NCLeftover *> *leftovers;  // originals of a move to another disk, in the order of their deletion
    int64_t unsaved;                          // bytes of their copies that the disk may still hold in its memory
}
@end

@implementation NCTransferWorker

static int CopyProgress(int what, int stage, copyfile_state_t state, const char *src, const char *dst, void *context) {
    NCTransferWorker *w = (__bridge NCTransferWorker *)context;
    if (stage == COPYFILE_ERR) return COPYFILE_QUIT;
    if (what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS) {
        off_t copied = 0;
        copyfile_state_get(state, COPYFILE_STATE_COPIED, &copied);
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
        [self update:NO];
        return YES;
    }
    NSString *temp = [dst.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".nc-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    copyfile_state_t state = copyfile_state_alloc();
    copyfile_state_set(state, COPYFILE_STATE_STATUS_CB, CopyProgress);
    copyfile_state_set(state, COPYFILE_STATE_STATUS_CTX, (__bridge void *)self);
    copyfile_state_set(state, COPYFILE_STATE_BSIZE, &bufferSize);
    // COPYFILE_CLONE shares the blocks on APFS (instant, takes no space) and falls back to a normal copy elsewhere.
    int failed = copyfile(from, temp.fileSystemRepresentation, state, COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW);
    int code = errno;
    copyfile_state_free(state);
    if (job.state == NCJobCancelled) failed = 1;

    NSError *error = nil;
    if (failed) error = NCPosixError(code, src);
    else {
        BOOL replaced = (conflict == NCConflictReplace || conflict == NCConflictReplaceOlder) && [self makeRoomAt:dst];
        [NCFileOps rename:temp to:dst error:&error];
        if (replaced) { if (error) [self putBack]; else [self forgetOld]; }
    }

    if (error) {
        unlink(temp.fileSystemRepresentation);
        if (job.state != NCJobCancelled) [job report:error];
        return NO;
    }
    done = currentBase + size;
    [self update:NO];
    return YES;
}

- (void)finish {
    if (total) [self update:YES];
    NSString *size = NCFormatBytes(done);
    [job endWithDetail:!done ? L(@"Done") : [NSString stringWithFormat:L(@"Done (%@)"), files > 1 ? [NSString stringWithFormat:L(@"files: %@, %@"), NCFormatCount(files), size] : size]];
}

/// Puts the file that is about to be replaced into the Trash. On a disk without one it only steps aside, until the new one is there.
- (BOOL)makeRoomAt:(NSString *)path {
    aside = nil;
    if (![NCFileOps exists:path]) return NO;
    NSString *trash = [NCFileOps trash:path error:nil];
    if (trash) { [job.action trashed:path to:trash]; return YES; }
    NSString *name = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".nc-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (![NCFileOps rename:path to:name error:nil]) return NO;
    aside = name;
    asideName = path.lastPathComponent;
    return YES;
}

/// The new file is there, and the user chose to replace the old one.
- (void)forgetOld { if (aside) unlink(aside.fileSystemRepresentation); aside = nil; }

/// The new file did not arrive after all: the old one returns.
- (void)putBack {
    if (aside) {
        [NCFileOps rename:aside to:[aside.stringByDeletingLastPathComponent stringByAppendingPathComponent:asideName] error:nil];
        aside = nil;
        return;
    }
    NCStep *last = job.action.steps.lastObject;
    if ([NCFileOps rename:last->to to:last->from error:nil]) [job.action.steps removeLastObject];
}

/// A folder that went through as a whole is one step, whatever happened inside.
- (void)noteWhole:(NSString *)src to:(NSString *)dst since:(NSUInteger)first {
    NSMutableArray *steps = job.action.steps;
    [steps removeObjectsInRange:NSMakeRange(first, steps.count - first)];
    if (move) [job.action moved:src to:dst]; else [job.action created:dst];
}

/// Copies or moves one item, merging folders. YES when everything inside went through.
- (BOOL)process:(NSString *)src to:(NSString *)dst {
    if (![job proceed]) return NO;
    struct stat from, to;
    if (lstat(src.fileSystemRepresentation, &from)) { [job report:NCPosixError(errno, src)]; return NO; }
    BOOL exists = !lstat(dst.fileSystemRepresentation, &to);

    if (exists && from.st_dev == to.st_dev && from.st_ino == to.st_ino) {
        [job report:NCError([NSString stringWithFormat:L(@"%@: source and destination are the same"), src.lastPathComponent])];
        return NO;
    }
    BOOL merge = exists && S_ISDIR(from.st_mode) && S_ISDIR(to.st_mode);
    if (exists && !merge) {
        BOOL folders = S_ISDIR(from.st_mode) || S_ISDIR(to.st_mode), older = to.st_mtime < from.st_mtime;
        if (conflict == NCConflictSkip || (conflict == NCConflictReplaceOlder && !folders && !older)) { if (S_ISREG(from.st_mode)) done += from.st_size; files++; return NO; }
        if (folders) {   // never replace a whole folder by a file or the reverse
            [job report:NCError([NSString stringWithFormat:L(@"%@: a file and a folder have the same name"), src.lastPathComponent])];
            return NO;
        }
    }
    if (move && !merge) {
        BOOL oneVolume = !exists || from.st_dev == to.st_dev, replaced = exists && oneVolume && [self makeRoomAt:dst];
        if (oneVolume && [NCFileOps rename:src to:dst error:nil]) { if (replaced) [self forgetOld]; [job.action moved:src to:dst]; return YES; }
        if (replaced) [self putBack];
        // Anything else, usually another volume: copy, then delete the original.
    }
    if (S_ISDIR(from.st_mode)) return [self processFolder:src to:dst merge:merge];
    if (!S_ISREG(from.st_mode) && !S_ISLNK(from.st_mode)) {
        [job report:NCError([NSString stringWithFormat:L(@"%@: not a regular file"), src.lastPathComponent])];
        return NO;
    }
    BOOL copied = [self copyFile:src to:dst size:S_ISREG(from.st_mode) ? from.st_size : 0];
    files++;
    if (!copied) return NO;
    if (move) [self dropLater:src to:dst was:from merged:NO];
    if (move) [job.action moved:src to:dst]; else [job.action created:dst];
    return YES;
}

/// A copy on a stick is at first only in the memory of the Mac. Pulled out in that moment, the stick would have
/// nothing and the original would be gone. So originals wait until macOS has written everything, in portions.
- (void)dropLater:(NSString *)src to:(NSString *)dst was:(struct stat)was merged:(BOOL)merged {
    enum { MostWaiting = 2000 };
    const int64_t mostBytes = 1LL << 30;
    NCLeftover *l = [NCLeftover new];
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
    NSArray<NCLeftover *> *all = leftovers;
    leftovers = nil;
    unsaved = 0;
    if (!all.count) return YES;
    NSString *folder = all.lastObject->to.stringByDeletingLastPathComponent;
    // Servers and some file systems do not know this call; they have the file when it is closed.
    int failed = sync_volume_np(folder.fileSystemRepresentation, SYNC_VOLUME_WAIT) ? errno : 0;
    if (failed && failed != ENOTSUP && failed != EINVAL && failed != ENOSYS) { [job report:NCPosixError(failed, folder)]; return NO; }
    BOOL ok = YES;
    for (NCLeftover *l in all) {
        const char *from = l->from.fileSystemRepresentation;
        struct stat now, copy;
        if (S_ISDIR(l->was.st_mode)) {
            if (!rmdir(from)) { if (l->merged) [job.action removedFolder:l->from]; }
            else { if (ok) [job report:NCPosixError(errno, l->from)]; ok = NO; }   // after a file that stayed this is no news
            continue;
        }
        if (lstat(from, &now)) continue;
        BOOL there = !lstat(l->to.fileSystemRepresentation, &copy) && (!S_ISREG(l->was.st_mode) || copy.st_size == l->was.st_size);
        BOOL changed = now.st_size != l->was.st_size || now.st_mtimespec.tv_sec != l->was.st_mtimespec.tv_sec || now.st_mtimespec.tv_nsec != l->was.st_mtimespec.tv_nsec;
        if (!there || changed) { [job report:NCError([NSString stringWithFormat:L(@"%@ changed while it was being moved. The original stays."), l->from.lastPathComponent])]; ok = NO; }
        else if (unlink(from)) { [job report:NCPosixError(errno, l->from)]; ok = NO; }
    }
    return ok;
}

- (BOOL)processFolder:(NSString *)src to:(NSString *)dst merge:(BOOL)merge {
    if (!merge && mkdir(dst.fileSystemRepresentation, 0700)) { [job report:NCPosixError(errno, dst)]; return NO; }
    NSUInteger first = job.action.steps.count;
    if (!merge) [job.action created:dst];
    int fd = open(src.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) { [job report:NCPosixError(errno, src)]; return NO; }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    __block BOOL ok = YES;
    int code = NCEnumerateDirectory(fd, ^BOOL(const NCEntry *e) {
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
    if (code || !ok) { [job report:NCPosixError(code ?: EILSEQ, src)]; ok = NO; }
    for (NSString *name in names) {
        @autoreleasepool {
            if (![self process:[src stringByAppendingPathComponent:name] to:[dst stringByAppendingPathComponent:name]]) ok = NO;
        }
        if (job.state == NCJobCancelled) break;
    }
    if (job.state == NCJobCancelled) ok = NO;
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
static NSMapTable<NCJob *, NSSet<NSString *> *> *busyDisks;

/// A paused job lets the others go first.
static BOOL IsBusy(NSSet<NSString *> *disks) {
    for (NCJob *other in busyDisks) if (other.state == NCJobRunning && [disks intersectsSet:[busyDisks objectForKey:other]]) return YES;
    return NO;
}

/// Waits until no other job uses these disks. NO when the job was cancelled meanwhile.
static BOOL TakeTurn(NCJob *job, NSSet<NSString *> *disks) {
    [turns lock];
    while (IsBusy(disks) && job.state != NCJobCancelled) {
        job->_isWaiting = YES;
        [turns waitUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
    }
    job->_isWaiting = NO;
    BOOL go = job.state != NCJobCancelled;
    if (go) [busyDisks setObject:disks forKey:job];
    [turns unlock];
    return go;
}

static void EndTurn(NCJob *job) {
    [turns lock];
    [busyDisks removeObjectForKey:job];
    [turns broadcast];
    [turns unlock];
}

@implementation NCTransfer

+ (void)initialize { if (self == NCTransfer.class) { turns = [NSCondition new]; busyDisks = [NSMapTable strongToStrongObjectsMapTable]; } }

+ (NSArray<NSString *> *)conflictsOf:(NSArray<NSString *> *)paths in:(NSString *)folder {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *p in paths) {
        NSString *target = [folder stringByAppendingPathComponent:p.lastPathComponent];
        if ([NCFileOps exists:target] && ![NCFileOps isSameFile:p as:target]) [names addObject:p.lastPathComponent];
    }
    return names;
}

+ (int64_t)sizeOf:(NSString *)path files:(NSUInteger *)files job:(NCJob *)job {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st)) return 0;
    if (!S_ISDIR(st.st_mode)) { ++*files; return st.st_size; }
    return MAX(0, [NCDirectory measure:path files:files cancelled:^BOOL { return job.state == NCJobCancelled; }]);
}

+ (NCJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move
           conflict:(NCConflict)conflict bufferKB:(NSInteger)bufferKB completion:(void (^)(NCJob *))completion {
    NCJob *job = [NCJob new];
    job.title = [NSString stringWithFormat:@"%@ %@ → %@", move ? L(@"Move:") : L(@"Copy:"),
                 paths.count == 1 ? paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items"), paths.count], folder.lastPathComponent];
    job.action.title = job.title;
    job.moves = move;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NCTransferWorker *w = [NCTransferWorker new];
        w->job = job;
        w->move = move;
        w->conflict = conflict;
        w->bufferSize = (uint32_t)MAX(64, bufferKB) * 1024;

        struct stat dst, src;
        BOOL haveDst = !stat(folder.fileSystemRepresentation, &dst);
        for (NSString *p in paths) {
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
        BOOL tight = other && room && w->total > room.longLongValue && ![self conflictsOf:paths in:folder].count;
        if (tight) [job report:NCError([NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), NCFormatBytes(w->total), NCFormatBytes(room.longLongValue)])];

        if (!tight) for (NSString *p in paths) {
            if (![job proceed]) break;
            NSString *target = [folder stringByAppendingPathComponent:p.lastPathComponent];
            if ([NCFileOps isFolder:folder inside:p] && !lstat(p.fileSystemRepresentation, &src) && S_ISDIR(src.st_mode)) {
                [job report:NCError([NSString stringWithFormat:L(@"%@: cannot copy a folder into itself"), p.lastPathComponent])];
                continue;
            }
            BOOL same = [NCFileOps isSameFile:p as:target];
            if (same && move) continue;
            if (same || conflict == NCConflictKeepBoth) target = [NCFileOps freePathFor:target];
            [w process:p to:target];
        }
        [w dropOriginals];
        if (turn) EndTurn(job);
        [w finish];
        for (NSString *p in paths) [NCDirectory invalidateSizeOf:p];
        [NCDirectory invalidateSizeOf:folder];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(job); });
    });
    return job;
}

/// Performs one step backwards or forwards. The step then describes where the files are now.
+ (BOOL)step:(NCStep *)s undo:(BOOL)undo worker:(NCTransferWorker *)w {
    NCJob *job = w->job;
    NSError *error;
    if (s->kind == NCStepFolderRemoved) {
        int failed = undo ? mkdir(s->from.fileSystemRepresentation, 0755) : rmdir(s->from.fileSystemRepresentation);
        if (failed) [job report:NCPosixError(errno, s->from)];
        return !failed;
    }
    if (s->kind == (undo ? NCStepCreated : NCStepTrashed)) {
        NSString *path = undo ? s->to : s->from, *trash = [NCFileOps trash:path error:&error];
        if (!trash) { [job report:error]; return NO; }
        if (undo) s->from = trash; else s->to = trash;
        return YES;
    }
    NSString *now = undo ? s->to : s->from, *back = undo ? s->from : s->to;
    if ([NCFileOps exists:back] && ![NCFileOps isSameFile:now as:back]) { [job report:NCPosixError(EEXIST, back)]; return NO; }
    if ([NCFileOps rename:now to:back error:&error]) return YES;
    struct stat a, b;
    if (lstat(now.fileSystemRepresentation, &a) || stat(back.stringByDeletingLastPathComponent.fileSystemRepresentation, &b) || a.st_dev == b.st_dev) {
        [job report:error];
        return NO;
    }
    return [w process:now to:back] && [w dropOriginals];   // another disk: copy, then delete
}

+ (NCJob *)perform:(NCAction *)action undo:(BOOL)undo completion:(void (^)(NCJob *, NCAction *, NCAction *))completion {
    NCJob *job = [NCJob new];
    job.title = [NSString stringWithFormat:undo ? L(@"Undo: %@") : L(@"Redo: %@"), action.title];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NCTransferWorker *w = [NCTransferWorker new];
        w->job = job;
        w->move = YES;
        w->conflict = NCConflictKeepBoth;
        w->bufferSize = 1 << 20;
        NCAction *done = [NCAction title:action.title], *failed = [NCAction title:action.title];
        NSUInteger count = action.steps.count, tried = 0;
        for (NCStep *s in undo ? action.steps.reverseObjectEnumerator : action.steps.objectEnumerator) {
            @autoreleasepool {
                BOOL ok = [job proceed] && [self step:s undo:undo worker:w];
                [ok ? done.steps : failed.steps addObject:s];
                job.fraction = (double)++tried / count;
                for (NSString *p in @[s->from ?: @"", s->to ?: @""]) if (p.length) [NCDirectory invalidateSizeOf:p];
            }
        }
        // Both lists are in the order of the original action again.
        if (undo) for (NCAction *a in @[done, failed]) [a.steps setArray:a.steps.reverseObjectEnumerator.allObjects];
        [w finish];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(job, done, failed); });
    });
    return job;
}
@end
