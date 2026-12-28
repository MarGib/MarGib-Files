#import "MGImport.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>

@implementation MGPhoto
@end
@implementation MGMissed
@end

NSString *MGPhoneMessage(MGPhoneState state) {
    switch (state) {
        case MGPhoneAway: return L(@"The phone is not connected. Plug it in and copying goes on.");
        case MGPhoneLocked: return L(@"Unlock the phone and tap “Trust” if it asks.");
        case MGPhoneSilent: return L(@"The phone does not answer. Unplug the cable and plug it in again.");
        case MGPhoneListing: return L(@"Reading the list of photos…");
        case MGPhoneReady: return nil;
    }
    return nil;
}

enum { Tries = 5 };
static const int64_t LargestPiece = 4 << 20, SmallestPiece = 128 << 10, Overlap = 256 << 10;
static double patience = 0.5;

@interface MGImport () {
    MGJob *_job;
    id<MGPhotoSource> _source;
    NSString *_folder;
    BOOL _byMonth, _stopped;   // stopped: the disk is full or gone, no other file has a chance
    int64_t _piece, _done, _total;
    CFAbsoluteTime _lastUpdate;
    NSMutableSet<NSString *> *_taken;
    NSUInteger _wholeOnly;     // files that could only be had as a whole
}
@end

@implementation MGImport

+ (double)patience { return patience; }
+ (void)setPatience:(double)seconds { patience = seconds; }

- (void)show:(int64_t)bytes force:(BOOL)force {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!force && now - _lastUpdate < 0.08) return;
    _lastUpdate = now;
    _job.doneBytes = bytes;
    _job.fraction = _total ? MIN(1, (double)bytes / _total) : 0;
}

/// NO when cancelled.
- (BOOL)rest:(double)seconds {
    for (CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds; CFAbsoluteTimeGetCurrent() < end; usleep(20000)) if (_job.state == MGJobCancelled) return NO;
    return [_job proceed];
}

/// Waits as long as it takes. NO when cancelled.
- (BOOL)phone {
    while ([_job proceed]) {
        NSString *message = MGPhoneMessage(_source.state);
        _job.problem = message;
        if (!message) return YES;
        if (![self rest:MIN(0.2, patience)]) break;
    }
    _job.problem = nil;
    return NO;
}

/// Some bytes from `offset`, or nil after several tries in a row. Time without the phone does not count as a try.
- (NSData *)read:(MGPhoto *)p at:(int64_t)offset length:(int64_t)length error:(NSError **)error {
    double pause = patience;
    for (int tries = 0; tries < Tries;) {
        if (![self phone]) return nil;
        NSError *e = nil;
        NSData *data = [_source read:p at:offset length:MIN(length, _piece) error:&e];
        if (data.length && (int64_t)data.length <= length) {
            _piece = MIN(LargestPiece, _piece * 2);
            return data;
        }
        if (error) *error = e ?: MGError(L(@"The phone did not send the file."));
        _piece = MAX(SmallestPiece, _piece / 2);
        // It may take a moment until a pulled cable is noticed.
        if (![self rest:pause]) return nil;
        if (_source.state != MGPhoneReady) continue;
        pause *= 2;
        if (++tries == 3) [_source reconnect];
    }
    return nil;
}

/// NO when something went wrong with the disk, which `error` then says.
static BOOL WriteAll(int fd, NSData *data, int64_t offset, NSString *path, NSError **error) {
    const char *bytes = data.bytes;
    for (size_t written = 0; written < data.length;) {
        ssize_t n = pwrite(fd, bytes + written, data.length - written, offset + written);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { if (error) *error = MGPosixError(n ? errno : EIO, path); return NO; }
        written += n;
    }
    return YES;
}

/// Fills `temp`. What an earlier attempt left there is used when its end is what the phone has at that place.
- (BOOL)fill:(NSString *)temp with:(MGPhoto *)p error:(NSError **)error {
    int fd = open(temp.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0644);
    if (fd < 0) { *error = MGPosixError(errno, temp); _stopped = YES; return NO; }
    struct stat st;
    int64_t have = fstat(fd, &st) ? 0 : st.st_size;
    BOOL ok = YES;
    if (have > p->size) have = 0;
    if (have) {
        int64_t from = MAX(0, have - Overlap);
        @autoreleasepool {
            NSData *there = [self read:p at:from length:have - from error:nil];
            NSMutableData *here = [NSMutableData dataWithLength:there.length];
            BOOL same = there && pread(fd, here.mutableBytes, here.length, from) == (ssize_t)here.length && [here isEqual:there];
            have = same ? from + (int64_t)there.length : 0;
        }
    }
    if (ftruncate(fd, have)) { *error = MGPosixError(errno, temp); _stopped = YES; ok = NO; }
    NSError *failure = nil;   // outlives the pool below
    while (ok && have < p->size) {
        @autoreleasepool {
            NSError *e = nil;
            NSData *data = [self read:p at:have length:p->size - have error:&e];
            if (!data) ok = NO;
            else if (!WriteAll(fd, data, have, temp, &e)) { ok = NO; _stopped = YES; }
            else [self show:_done + (have += data.length) force:NO];
            if (!ok) failure = e;
        }
    }
    if (failure) *error = failure;
    if (ok && fsync(fd) && errno != ENOTSUP) { *error = MGPosixError(errno, temp); _stopped = YES; ok = NO; }
    close(fd);
    return ok;
}

- (BOOL)fetch:(MGPhoto *)p to:(NSString *)temp error:(NSError **)error {
    unlink(temp.fileSystemRepresentation);
    for (int tries = 0; tries < 2;) {
        if (![self phone]) return NO;
        if ([_source fetch:p to:temp progress:^(int64_t bytes) { [self show:self->_done + MIN(bytes, p->size) force:NO]; } error:error]) return YES;
        unlink(temp.fileSystemRepresentation);
        if (![self rest:patience]) return NO;
        if (_source.state == MGPhoneReady) tries++;
    }
    return NO;
}

/// The data goes to a temporary name; only a complete file gets its own.
- (BOOL)copy:(MGPhoto *)p to:(NSString *)path error:(NSError **)error {
    if (p->size <= 0) { *error = MGError(L(@"The phone has no content for this file. The original is probably only in iCloud.")); return NO; }
    NSString *folder = path.stringByDeletingLastPathComponent;
    if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error]) { _stopped = YES; return NO; }
    // Always the same name for the same photo, so that also the next start of the program finds it.
    NSString *temp = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@".mg-%@-%lld.part", p->name, p->size]];
    BOOL ok = _wholeOnly < 3 && [self fill:temp with:p error:error];
    if (!ok && !_stopped && _job.state != MGJobCancelled) {
        ok = [self fetch:p to:temp error:error];
        if (ok) _wholeOnly++;
    }
    struct stat st;
    if (ok && (lstat(temp.fileSystemRepresentation, &st) || st.st_size != p->size)) {
        *error = MGError(L(@"The phone did not send the whole file."));
        ok = NO;
    }
    if (ok) {
        struct timespec times[2] = { { p->date, 0 }, { p->date, 0 } };
        if (p->date > 0) utimensat(AT_FDCWD, temp.fileSystemRepresentation, times, 0);
        if ([MGFileOps exists:path]) path = [MGFileOps freePathFor:path];   // came meanwhile
        ok = [MGFileOps rename:temp to:path error:error];
    }
    if (ok) [_job.action created:path];
    else unlink(temp.fileSystemRepresentation);
    return ok;
}

#pragma mark What is there already

/// The dates differ: the beginning, the middle and the end decide.
- (BOOL)is:(NSString *)path sameAs:(MGPhoto *)p {
    enum { Sample = 64 << 10 };
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NO;
    BOOL same = YES;
    const int64_t places[] = { 0, MAX(0, p->size / 2 - Sample / 2), MAX(0, p->size - Sample) };
    for (int i = 0; i < 3 && same; i++) {
        @autoreleasepool {
            NSData *there = [self read:p at:places[i] length:MIN(Sample, p->size - places[i]) error:nil];
            NSMutableData *here = [NSMutableData dataWithLength:there.length];
            same = there && pread(fd, here.mutableBytes, here.length, places[i]) == (ssize_t)here.length && [here isEqual:there];
        }
    }
    close(fd);
    return same;
}

/// Phones start again with IMG_0001 after a while, so different photos may have one name: the second is called "IMG_0001 2".
- (NSString *)placeFor:(MGPhoto *)p there:(BOOL *)there {
    NSString *folder = _folder;
    if (_byMonth) {
        struct tm t;
        char month[16];
        localtime_r(&p->date, &t);
        strftime(month, sizeof month, "%Y-%m", &t);
        folder = [folder stringByAppendingPathComponent:@(month)];
    }
    NSString *stem = p->name.stringByDeletingPathExtension, *ext = p->name.pathExtension;
    *there = NO;
    for (int n = 1;; n++) {
        NSString *name = n == 1 ? p->name : [NSString stringWithFormat:ext.length ? @"%@ %d.%@" : @"%@ %d", stem, n, ext];
        NSString *path = [folder stringByAppendingPathComponent:name];
        if ([_taken containsObject:path.lowercaseString]) continue;
        struct stat st;
        BOOL exists = !lstat(path.fileSystemRepresentation, &st);
        if (exists && S_ISREG(st.st_mode) && st.st_size == p->size && p->size && (llabs((long long)st.st_mtime - p->date) <= 2 || [self is:path sameAs:p])) *there = YES;
        else if (exists) { if (_job.state == MGJobCancelled) return path; continue; }
        [_taken addObject:path.lowercaseString];
        return path;
    }
}

#pragma mark The job

- (NSArray<MGMissed *> *)run:(NSArray<MGPhoto *> *)photos {
    NSMutableArray<MGPhoto *> *wanted = [NSMutableArray array];
    NSMutableArray<NSString *> *places = [NSMutableArray array];
    NSUInteger there = 0;
    _job.current = L(@"Checking what is there already…");
    for (MGPhoto *p in [photos sortedArrayUsingComparator:^(MGPhoto *a, MGPhoto *b) { return a->date != b->date ? (a->date < b->date ? NSOrderedAscending : NSOrderedDescending) : [a->key compare:b->key]; }]) {
        @autoreleasepool {
            if (![_job proceed]) return @[];
            BOOL have;
            NSString *place = [self placeFor:p there:&have];
            if (have) { there++; continue; }
            [wanted addObject:p];
            [places addObject:place];
            _total += MAX(0, p->size);
        }
    }
    _job.totalFiles = wanted.count;
    _job.totalBytes = _total;
    NSString *existing = _folder;
    while (existing.length > 1 && ![MGFileOps exists:existing]) existing = existing.stringByDeletingLastPathComponent;
    struct statfs fs;
    if (!statfs(existing.fileSystemRepresentation, &fs) && (int64_t)(fs.f_bavail * fs.f_bsize) < _total) {
        [_job report:MGError([NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(_total), MGFormatBytes((int64_t)(fs.f_bavail * fs.f_bsize))])];
        return @[];
    }

    NSMutableArray<MGMissed *> *missed = [NSMutableArray array];
    NSMutableIndexSet *again = [NSMutableIndexSet indexSet];
    __block int64_t bytes = 0;
    BOOL (^one)(NSUInteger, NSError **) = ^BOOL(NSUInteger i, NSError **error) {
        self->_job.current = wanted[i]->name;
        if (![self copy:wanted[i] to:places[i] error:error]) return NO;
        bytes += wanted[i]->size;
        self->_job.doneFiles++;
        return YES;
    };
    NSError *stop = nil;
    for (NSUInteger i = 0; i < wanted.count && !stop; i++) {
        @autoreleasepool {
            if (![_job proceed]) return missed;
            NSError *error = nil;
            if (one(i, &error)) _done += wanted[i]->size;
            else if (_job.state == MGJobCancelled) return missed;
            else if (_stopped) { stop = error ?: MGPosixError(EIO, _folder); [again addIndexesInRange:NSMakeRange(i, wanted.count - i)]; }
            else [again addIndex:i];
            [self show:_done force:NO];
        }
    }
    // What did not work is tried once more at the end, with a fresh connection.
    if (!stop && [again indexPassingTest:^BOOL(NSUInteger i, BOOL *_) { return wanted[i]->size > 0; }] != NSNotFound) [_source reconnect];
    for (NSUInteger i = again.firstIndex; i != NSNotFound; i = [again indexGreaterThanIndex:i]) {
        @autoreleasepool {
            NSError *error = stop;
            if (!stop) {
                if (one(i, &error)) { _done += wanted[i]->size; continue; }
                if (_job.state == MGJobCancelled) return missed;
                if (_stopped) stop = error;
            }
            MGMissed *m = [MGMissed new];
            m.photo = wanted[i];
            m.reason = error.localizedDescription ?: L(@"The phone did not send the file.");
            [missed addObject:m];
            if (!stop) [_job report:MGError([NSString stringWithFormat:@"%@: %@", m.photo->name, m.reason])];
        }
    }
    if (stop) [_job report:stop];
    [self show:_done force:YES];
    NSMutableArray *facts = [NSMutableArray array];
    if (_job.doneFiles) [facts addObject:[NSString stringWithFormat:L(@"files: %@, %@"), MGFormatCount(_job.doneFiles), MGFormatBytes(bytes)]];
    if (there) [facts addObject:[NSString stringWithFormat:L(@"already there: %@"), MGFormatCount(there)]];
    _job.detail = facts.count ? [NSString stringWithFormat:L(@"Done (%@)"), [facts componentsJoinedByString:@", "]] : L(@"Done");
    return missed;
}

+ (MGJob *)photos:(NSArray<MGPhoto *> *)photos from:(id<MGPhotoSource>)source to:(NSString *)folder byMonth:(BOOL)byMonth
       completion:(void (^)(MGJob *, NSArray<MGMissed *> *))completion {
    MGJob *job = [MGJob new];
    job.title = [NSString stringWithFormat:@"%@ %@ → %@", L(@"Copy:"), source.name, folder.lastPathComponent];
    job.symbol = @"iphone";
    job.action.title = job.title;
    MGImport *me = [MGImport new];
    me->_job = job;
    me->_source = source;
    me->_folder = folder;
    me->_byMonth = byMonth;
    me->_piece = 1 << 20;
    me->_taken = [NSMutableSet set];
    [source open];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray<MGMissed *> *missed = [me run:photos];
        job.problem = nil;
        [source close];
        [MGDirectory invalidateSizeOf:folder];
        [job endWithDetail:job.detail];
        dispatch_async(dispatch_get_main_queue(), ^{ completion(job, missed); });
    });
    return job;
}
@end
