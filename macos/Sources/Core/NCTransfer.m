#import "NCTransfer.h"
#import "NCDirectory.h"
#import "NCFileOps.h"
#import "NCLocalization.h"
#import <copyfile.h>
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/vnode.h>

@implementation NCJob {
@public
    NSCondition *_gate;
    NSString *_firstError;
}

- (instancetype)init {
    if ((self = [super init])) { _gate = [NSCondition new]; _detail = @""; }
    return self;
}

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

/// Blocks while paused. NO once the job has been cancelled.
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

- (NSString *)statusLine {
    return [NSString stringWithFormat:@"%.0f%%  •  %.1f MB/s  •  %@", self.fraction * 100, self.bytesPerSecond / 1048576, self.detail];
}
@end

/// The state of one running job; lives on its worker thread only.
@interface NCTransferWorker : NSObject {
@public
    NCJob *job;
    BOOL move;
    NCConflict conflict;
    uint32_t bufferSize;
    int64_t total, done, currentBase;
    CFAbsoluteTime started, lastUpdate;
    NSString *current;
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
    double speed = done / MAX(0.05, now - started);
    NSString *eta = @"";
    if (speed > 1024 && total > done) {
        long s = (long)((total - done) / speed);
        eta = s >= 3600 ? [NSString stringWithFormat:@" • ETA %ldh %02ldm", s / 3600, s / 60 % 60] : [NSString stringWithFormat:@" • ETA %02ld:%02ld", s / 60, s % 60];
    }
    job.fraction = total > 0 ? MIN(1, (double)done / total) : 0;
    job.bytesPerSecond = speed;
    job.detail = [NSString stringWithFormat:@"%@ / %@%@ • %@", NCFormatBytes(done), NCFormatBytes(total), eta, current ?: @""];
}

/// The data goes to a temporary name first and is then renamed, so an interrupted copy never leaves a half-written
/// file under the final name nor destroys the one it was going to replace.
- (BOOL)copyFile:(NSString *)src to:(NSString *)dst size:(int64_t)size {
    current = src.lastPathComponent;
    currentBase = done;
    const char *from = src.fileSystemRepresentation;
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
    else if (conflict == NCConflictReplace) {
        if (rename(temp.fileSystemRepresentation, dst.fileSystemRepresentation)) error = NCPosixError(errno, dst);
    } else [NCFileOps rename:temp to:dst error:&error];

    if (error) {
        unlink(temp.fileSystemRepresentation);
        if (job.state != NCJobCancelled) [job report:error];
        return NO;
    }
    done = currentBase + size;
    [self update:NO];
    return YES;
}

/// Copies or moves one item, merging folders. YES when everything inside went through.
- (BOOL)process:(NSString *)src to:(NSString *)dst {
    if (![job proceed]) return NO;
    struct stat from, to;
    if (lstat(src.fileSystemRepresentation, &from)) { [job report:NCPosixError(errno, src)]; return NO; }
    BOOL exists = !lstat(dst.fileSystemRepresentation, &to);

    if (exists && from.st_dev == to.st_dev && from.st_ino == to.st_ino) {
        [job report:NCError([NSString stringWithFormat:L(@"%@: source and destination are the same", @"%@: źródło i cel to ten sam plik"), src.lastPathComponent])];
        return NO;
    }
    BOOL merge = exists && S_ISDIR(from.st_mode) && S_ISDIR(to.st_mode);
    if (exists && !merge) {
        if (conflict == NCConflictSkip) { if (S_ISREG(from.st_mode)) done += from.st_size; return NO; }
        if (S_ISDIR(from.st_mode) || S_ISDIR(to.st_mode)) {   // never replace a whole folder by a file or the reverse
            [job report:NCError([NSString stringWithFormat:L(@"%@: a file and a folder have the same name", @"%@: plik i folder mają tę samą nazwę"), src.lastPathComponent])];
            return NO;
        }
    }
    if (move && !merge) {
        BOOL renamed = exists ? !rename(src.fileSystemRepresentation, dst.fileSystemRepresentation) : [NCFileOps rename:src to:dst error:nil];
        if (renamed) return YES;
        // Anything else, usually another volume: copy, then delete the original.
    }
    if (S_ISDIR(from.st_mode)) return [self processFolder:src to:dst merge:merge];
    if (!S_ISREG(from.st_mode) && !S_ISLNK(from.st_mode)) {
        [job report:NCError([NSString stringWithFormat:L(@"%@: not a regular file", @"%@: to nie jest zwykły plik"), src.lastPathComponent])];
        return NO;
    }
    if (![self copyFile:src to:dst size:S_ISREG(from.st_mode) ? from.st_size : 0]) return NO;
    if (move && unlink(src.fileSystemRepresentation)) { [job report:NCPosixError(errno, src)]; return NO; }
    return YES;
}

- (BOOL)processFolder:(NSString *)src to:(NSString *)dst merge:(BOOL)merge {
    if (!merge && mkdir(dst.fileSystemRepresentation, 0700)) { [job report:NCPosixError(errno, dst)]; return NO; }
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
        if (job.state == NCJobCancelled) return NO;
    }
    // Permissions and dates last: a read-only folder could not be filled otherwise.
    if (!merge) copyfile(src.fileSystemRepresentation, dst.fileSystemRepresentation, NULL, COPYFILE_METADATA);
    if (move && ok && rmdir(src.fileSystemRepresentation)) { [job report:NCPosixError(errno, src)]; return NO; }
    return ok;
}
@end

@implementation NCTransfer

+ (NSArray<NSString *> *)conflictsOf:(NSArray<NSString *> *)paths in:(NSString *)folder {
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *p in paths) {
        NSString *target = [folder stringByAppendingPathComponent:p.lastPathComponent];
        if ([NCFileOps exists:target] && ![NCFileOps isSameFile:p as:target]) [names addObject:p.lastPathComponent];
    }
    return names;
}

+ (int64_t)sizeOf:(NSString *)path job:(NCJob *)job {
    struct stat st;
    if (lstat(path.fileSystemRepresentation, &st)) return 0;
    if (!S_ISDIR(st.st_mode)) return st.st_size;
    return MAX(0, [NCDirectory measure:path cancelled:^BOOL { return job.state == NCJobCancelled; }]);
}

+ (NCJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move
           conflict:(NCConflict)conflict bufferKB:(NSInteger)bufferKB completion:(void (^)(NCJob *))completion {
    NCJob *job = [NCJob new];
    job.title = [NSString stringWithFormat:@"%@ %@ → %@", move ? L(@"Move:", @"Przenoszenie:") : L(@"Copy:", @"Kopiowanie:"),
                 paths.count == 1 ? paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items", @"elementy: %lu"), paths.count], folder.lastPathComponent];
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
            w->total += [self sizeOf:p job:job];
        }
        w->started = CFAbsoluteTimeGetCurrent();

        for (NSString *p in paths) {
            if (![job proceed]) break;
            NSString *target = [folder stringByAppendingPathComponent:p.lastPathComponent];
            if ([NCFileOps isFolder:folder inside:p] && !lstat(p.fileSystemRepresentation, &src) && S_ISDIR(src.st_mode)) {
                [job report:NCError([NSString stringWithFormat:L(@"%@: cannot copy a folder into itself", @"%@: nie można skopiować folderu do niego samego"), p.lastPathComponent])];
                continue;
            }
            BOOL same = [NCFileOps isSameFile:p as:target];
            if (same && move) continue;
            if (same || conflict == NCConflictKeepBoth) target = [NCFileOps freePathFor:target];
            [w process:p to:target];
        }

        if (job.state != NCJobCancelled) {
            if (!job.errorCount) job.fraction = 1;
            job.detail = job.errorCount
                ? [NSString stringWithFormat:L(@"%lu error(s): %@", @"Błędy: %lu. %@"), job.errorCount, job->_firstError]
                : !w->done ? L(@"Done", @"Gotowe") : [NSString stringWithFormat:L(@"Done (%@)", @"Gotowe (%@)"), NCFormatBytes(w->done)];
            job.state = job.errorCount ? NCJobFailed : NCJobDone;
        } else job.detail = L(@"Cancelled", @"Anulowano");
        for (NSString *p in paths) [NCDirectory invalidateSizeOf:p];
        [NCDirectory invalidateSizeOf:folder];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(job); });
    });
    return job;
}
@end
