#import "MGImport.h"
#import "MGLine.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import <fcntl.h>
#import <sys/stat.h>

NSString *MGPhoneMessage(MGPhoneState state) {
    switch (state) {
        case MGPhoneAway: return L(@"The phone was disconnected. Plug it in and copying continues by itself.");
        case MGPhoneLocked: return L(@"Unlock the phone and allow access to its files.");
        case MGPhoneBusy: return L(@"Another program is using the phone. Close it, and copying continues by itself.");
        case MGPhoneEmpty: return [NSString stringWithFormat:@"%@. %@", L(@"The phone shows no files now"), L(@"Another program may be reading it, or it is locked. Close that program and unlock the phone. The list then comes by itself.")];
        case MGPhoneSilent:
        case MGPhoneStuck: return L(@"The phone stopped answering. Unplug the cable, wait 5 seconds and plug it in again. Nothing is lost.");
        case MGPhoneListing: return L(@"Reading the list of photos…");
        case MGPhoneReady: return nil;
    }
    return nil;
}

enum { Tries = 3, MostLost = 5, Few = 20, MostRead = 3, Confirmed = 64 << 20 };
static const double Pauses[] = { 2, 5, 15, 30, 60 };
static double patience = 1;
static double PauseFor(int n) { return Pauses[MIN(MAX(n, 0), 4)] * patience; }

/// What came of trying something.
typedef NS_ENUM(NSInteger, MGTried) {
    MGGood,
    MGCancelled,
    MGFileFailed,    // only this file
    MGPhoneFailed,   // the phone is away, locked or silent
    MGDiskFailed,
};

/// A piece that was asked for and comes later.
@interface MGTicket : NSObject {
@public
    NSString *path;
    int64_t at, length;
    dispatch_semaphore_t came;
    NSData *data;
    NSError *error;
}
@end
@implementation MGTicket
@end

@interface MGImport ()
@property (atomic, readwrite) BOOL checking;
@property (atomic, readwrite) NSUInteger postponed, verified;
@property (atomic, readwrite) MGImportEnd end;
@property (atomic) BOOL leaving;
@property (atomic, readwrite) NSString *why;
@end

@implementation MGImport {
    MGCopyDisk *_disk;
    NSArray<MGJournal *> *_earlier;
    MGTarget *_there;
    MGAlbum *_album;
    NSArray<MGCopy *> *_copies;
    NSString *_target, *_parts, *_own;   // `_own` begins the names of unfinished files, so that two imports do not mix
    NSMutableSet<NSString *> *_used, *_bad;
    NSMutableDictionary<NSData *, NSString *> *_prints;         // content that is in the folder already
    NSMutableDictionary<NSNumber *, NSString *> *_unitFolders;
    dispatch_queue_t _phone;             // one thing at a time
    MGTicket *_ahead;
    MGPhoto *_next;
    NSError *_error;                     // the reason of the last MGTried that was not good
    NSUInteger _wholeOnly;               // files in a row that could only be had as a whole
    BOOL _lastRound, _missing;           // the phone does not show the file that failed last
    NSArray<MGPhoto *> *_settled;        // the list that did not change any more when it was read again
    int64_t _done, _total;
    CFAbsoluteTime _shown;
}
- (NSString *)area { return @"phone"; }

+ (double)patience { return patience; }
+ (void)setPatience:(double)p { patience = p; }

#pragma mark Patience

- (void)show:(int64_t)bytes {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - _shown < 0.08 && bytes < _total) return;
    _shown = now;
    self.doneBytes = bytes;
    self.fraction = _total ? MIN(1, (double)bytes / _total) : 0;
}

- (BOOL)proceed { return !self.leaving && [super proceed] && !self.leaving; }
- (void)leave {
    self.leaving = YES;
    if (self.state == MGJobPaused) [self togglePause];
}

/// NO when cancelled.
- (BOOL)rest:(double)seconds {
    for (CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + seconds; CFAbsoluteTimeGetCurrent() < end; usleep((useconds_t)(MIN(0.05, seconds) * 1e6))) if (![self proceed]) return NO;
    return [self proceed];
}

- (BOOL)hasDisk { return [[_disk volumeOf:_target] isEqualToString:_journal.volume]; }

/// The very same disk, also when it comes back under another name. NO when cancelled.
- (BOOL)waitForDisk {
    if ([self hasDisk]) return [self proceed];
    for (NSString *place; [self proceed]; ) {
        if ((place = [_journal targetOn:_disk])) {
            _target = place;
            _parts = [place stringByAppendingPathComponent:@".margib-part"];
            self.problem = nil;
            // Nobody knows what happened to the copies meanwhile.
            for (MGCopy *c in _copies) c->checkedNow = NO;
            return YES;
        }
        self.problem = L(@"The disk with the copies is not there. Connect it and copying continues by itself.");
        if (![self rest:MIN(1, patience)]) break;
    }
    return NO;
}

/// A phone that is locked or read by another program sometimes says that it is ready, and has nothing.
- (MGPhoneState)phoneState {
    MGPhoneState state = _source.state;
    return state == MGPhoneReady && !_source.photos.count && _copies.count ? MGPhoneEmpty : state;
}

/// As long as it takes. NO when cancelled.
- (BOOL)waitForPhone {
    while ([self proceed]) {
        MGPhoneState state = [self phoneState];
        NSString *message = state == MGPhoneAway && [_source respondsToSelector:@selector(awayText)] ? _source.awayText : MGPhoneMessage(state);
        if (message && !self.problem) { _shown = 0; [self show:_done]; }
        self.problem = message;
        if (!message) return YES;
        if (![self rest:MIN(0.2, patience / 4)]) break;
    }
    self.problem = nil;
    return NO;
}

- (MGTried)failed:(MGTried)what because:(NSError *)error { _error = error ?: MGPosixError(EIO, _target); return what; }
- (MGTried)fileFailed:(NSString *)why { return [self failed:MGFileFailed because:MGError(why)]; }
- (MGTried)diskFailed { return [self failed:MGDiskFailed because:MGPosixError(errno ?: EIO, _target)]; }
- (MGTried)noted:(BOOL)written { return written ? MGGood : [self failed:MGDiskFailed because:MGPosixError(errno ?: EIO, _journal.path)]; }

static BOOL IsFull(NSError *e) { return [e.domain isEqualToString:NSPOSIXErrorDomain] && (e.code == ENOSPC || e.code == EDQUOT); }

/// For work that needs only the disk. NO when it does not work; `end` says how it ended.
- (BOOL)withDisk:(MGTried (^)(void))work {
    for (int tries = 0;;) {
        MGTried tried = work();
        if (tried == MGGood) return YES;
        if (tried == MGCancelled) return NO;
        if (IsFull(_error)) { self.end = MGImportFull; return NO; }
        if (![self hasDisk]) { if (![self waitForDisk]) return NO; continue; }
        if (++tries == Tries) { self.end = MGImportDiskFailed; return NO; }
        if (![self rest:PauseFor(0)]) return NO;
    }
}

#pragma mark Reading from the phone

- (MGTicket *)ask:(MGPhoto *)p at:(int64_t)at length:(int64_t)length {
    MGTicket *t = [MGTicket new];
    t->path = p->path;
    t->at = at;
    t->length = length;
    t->came = dispatch_semaphore_create(0);
    id<MGPhotoSource> source = _source;
    MGLine *line = [MGLine to:source];
    dispatch_async(_phone, ^{
        @autoreleasepool {
            NSMutableData *all = nil;
            for (int64_t have = 0; have < length;) {
                __block NSError *e = nil;
                __block NSData *data = nil;
                [line rank:MGRankCopy unless:nil ask:^{ NSError *why = nil; data = [source read:p at:at + have length:length - have error:&why]; e = why; }];
                if (!data.length || (int64_t)data.length > length - have) { t->error = e ?: MGError(data.length ? L(@"The phone sent more than it had promised.") : L(@"The phone did not send the file.")); break; }
                have += data.length;
                if (have == length && !all) t->data = data;
                else { if (!all) all = [NSMutableData dataWithCapacity:length]; [all appendData:data]; if (have == length) t->data = all; }
            }
        }
        dispatch_semaphore_signal(t->came);
    });
    return t;
}

/// The next piece is asked for while this one is counted and written, so that the phone never waits.
- (NSData *)read:(MGPhoto *)p at:(int64_t)at {
    int64_t length = MIN(MGChunk, p->size - at);
    MGTicket *t = _ahead;
    _ahead = nil;
    if (!t || t->at != at || t->length != length || ![t->path isEqualToString:p->path]) t = [self ask:p at:at length:length];
    while (dispatch_semaphore_wait(t->came, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20))) if (self.state == MGJobCancelled || self.leaving) return nil;
    if (!t->data) { _error = t->error; return nil; }
    if (self.state == MGJobRunning) {
        if (at + length < p->size) _ahead = [self ask:p at:at + length length:MIN(MGChunk, p->size - at - length)];
        else if (_next) _ahead = [self ask:_next at:0 length:MIN(MGChunk, _next->size)];
    }
    return t->data;
}

static NSData *SumOf(const void *bytes, size_t length) {
    NSMutableData *sum = [NSMutableData dataWithLength:MGSum];
    CC_SHA256(bytes, (CC_LONG)length, sum.mutableBytes);
    return sum;
}

- (NSString *)partOf:(MGCopy *)c { return [_parts stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%u", _own, c->number]]; }

/// How many pieces of a file on the disk are what the phone has sent; -1 when it cannot be read.
- (NSInteger)piecesIn:(NSString *)path like:(NSData *)sums each:(BOOL (^)(NSInteger same))each {
    __block NSInteger same = 0;
    NSError *error = nil;
    BOOL ok = [_disk readAgain:path piece:MGChunk each:^BOOL(const void *bytes, size_t length) {
        if ((NSUInteger)(same + 1) * MGSum > sums.length || memcmp(SumOf(bytes, length).bytes, (const char *)sums.bytes + same * MGSum, MGSum)) { same = -1 - same; return NO; }
        same++;
        return !each || each(same);
    } error:&error];
    if (!ok) _error = error;
    return !ok ? -1 : same < 0 ? -1 - same : same;
}

/// A phone that was plugged in again may show only a part of its files at first. Reads the list until it stays the same or has `path`.
- (MGTried)readListFor:(NSString *)path {
    self.current = MGPhoneMessage(MGPhoneListing);
    NSUInteger missing = 0;
    for (MGCopy *c in _copies) if (c->state == MGCopyFailed && ![_source at:c->photo->path].count && ++missing > Few) break;
    int enough = missing > Few ? 3 : 1;   // one photo may well have been deleted, but hardly hundreds
    for (int same = 0; same < enough;) {
        NSArray<MGPhoto *> *before = _source.photos, *now = before;
        if (![self rest:PauseFor(same)]) return MGCancelled;
        [_source reconnect];
        for (CFAbsoluteTime start = CFAbsoluteTimeGetCurrent(); now == before; now = [self phoneState] == MGPhoneReady ? _source.photos : before) {
            MGPhoneState state = [self phoneState];
            if ((state != MGPhoneReady && state != MGPhoneListing) || CFAbsoluteTimeGetCurrent() - start > 60 * patience) return MGPhoneFailed;
            if (![self rest:MIN(0.2, patience / 4)]) return MGCancelled;
        }
        if ([_source at:path].count) return MGGood;
        // A cable that slips out in the middle of the list ends it without an error. Then the phone is gone a moment later.
        if (![self rest:MIN(1, patience)]) return MGCancelled;
        if ([self phoneState] != MGPhoneReady || _source.photos != now) return MGPhoneFailed;
        same = now.count == before.count ? same + 1 : 0;
        _settled = now;
    }
    return MGGood;
}

/// The phone may have another file under this path after a while.
- (MGTried)lookAgain:(MGCopy *)c {
    MGPhoto *was = c->photo, *now = nil;
    for (int look = 0; look < 2 && !now; look++) {
        for (MGPhoto *p in [_source at:was->path]) if (!now || (p->size == was->size && p->date == was->date)) now = p;
        if (now) break;
        if ([self phoneState] != MGPhoneReady) return MGPhoneFailed;
        // The others go first. Only at the end it matters whether the list is complete.
        if (look || !_lastRound || _source.photos == _settled) { _missing = YES; return [self fileFailed:L(@"The photo is no longer on the phone.")]; }
        MGTried tried = [self readListFor:was->path];
        if (tried != MGGood) return tried;
    }
    if (now->size == was->size && now->date == was->date) return MGGood;
    _total += MAX(0, now->size) - MAX(0, was->size);
    self.totalBytes = _total;
    return [self noted:[_journal copy:c restartsAs:now]];
}

/// The piece from which copying goes on. The one before it comes again: when it differs, the phone has another file now.
- (MGTried)begin:(MGCopy *)c at:(NSUInteger *)piece {
    *piece = 0;
    NSString *part = [self partOf:c];
    if (!c->sums.length || ![MGThere at:part]) return MGGood;
    NSInteger same = [self piecesIn:part like:c->sums each:^BOOL(NSInteger n) { return [self proceed]; }];
    if (![self proceed]) return MGCancelled;
    if (same < 0) return MGDiskFailed;
    if (c->length >= 0 && same * MGSum == (NSInteger)c->sums.length) { *piece = same; return MGGood; }   // it has only no name yet
    same = MIN(same, (NSInteger)(c->photo->size / MGChunk));
    if (!same) return MGGood;
    NSData *last = [self read:c->photo at:(int64_t)(same - 1) * MGChunk];
    if (!last) return [self proceed] ? MGFileFailed : MGCancelled;
    if (!memcmp(SumOf(last.bytes, last.length).bytes, (const char *)c->sums.bytes + (same - 1) * MGSum, MGSum)) *piece = same;
    return MGGood;
}

- (MGTried)download:(MGCopy *)c from:(NSUInteger)piece {
    MGPhoto *p = c->photo;
    int fd = open([self partOf:c].fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0644);
    if (fd < 0) return [self diskFailed];
    fcntl(fd, F_NOCACHE, 1);   // otherwise hundreds of gigabytes push everything else out of the memory
    __block NSUInteger from = piece;
    NSMutableData *sums = [NSMutableData data];
    __block MGTried tried = MGGood;
    // Sums are written down only when the disk has the bytes.
    void (^confirm)(BOOL) = ^(BOOL whole) {
        if (!sums.length && !whole) return;
        if (![self->_disk sync:fd]) { tried = [self diskFailed]; return; }
        if (![self->_journal copy:c sums:sums from:from length:whole ? p->size : -1]) { tried = [self noted:NO]; return; }
        from += sums.length / MGSum;
        sums.length = 0;
    };
    int64_t at = (int64_t)piece * MGChunk;
    if (ftruncate(fd, at)) tried = [self diskFailed];
    while (tried == MGGood && at < p->size) {
        @autoreleasepool {
            [self show:_done + at];
            if (![self proceed]) { tried = MGCancelled; break; }
            NSData *data = [self read:p at:at];
            NSError *error = nil;
            if (!data) tried = self.state == MGJobCancelled || self.leaving ? MGCancelled : MGFileFailed;
            else {
                [sums appendData:SumOf(data.bytes, data.length)];
                if (![_disk write:data to:fd at:at error:&error]) { sums.length -= MGSum; tried = [self failed:MGDiskFailed because:error]; }
                else { at += data.length; [self pace:data.length]; }
            }
            if (tried == MGGood && sums.length * (MGChunk / MGSum) >= Confirmed) confirm(NO);
        }
    }
    // What came before the trouble does not have to come again.
    MGTried trouble = tried;
    NSError *why = _error;
    if (trouble != MGDiskFailed) {
        tried = MGGood;
        confirm(trouble == MGGood);
        if (trouble != MGGood) { tried = trouble; _error = why; }
    }
    close(fd);
    if (tried == MGGood) c->copiedNow = YES;
    return tried;
}

/// For a phone that does not give pieces, or does not know how large the file is. The sums are then those of the file on the disk.
- (MGTried)fetch:(MGCopy *)c {
    MGPhoto *p = c->photo;
    NSString *part = [self partOf:c];
    unlink(part.fileSystemRepresentation);
    NSError *error = nil;
    __block BOOL ok = NO;
    dispatch_semaphore_t came = dispatch_semaphore_create(0);
    __block NSError *e = nil;
    int64_t done = _done;
    dispatch_async(_phone, ^{
        [[MGLine to:self->_source] rank:MGRankCopy unless:nil ask:^{
            NSError *why = nil;
            ok = [self->_source fetch:p to:part progress:^(int64_t bytes) { [self show:done + (p->size > 0 ? MIN(bytes, p->size) : 0)]; } error:&why];
            e = why;
        }];
        dispatch_semaphore_signal(came);
    });
    dispatch_semaphore_wait(came, DISPATCH_TIME_FOREVER);   // to its end: a phone that is interrupted here may fall silent
    error = e;
    MGThere *there = ok ? [MGThere at:part] : nil;
    if (!there) return [self failed:MGFileFailed because:error ?: MGError(L(@"The phone did not send the file."))];
    if (p->size != MGUnknownSize && there->size != p->size) { unlink(part.fileSystemRepresentation); return [self fileFailed:L(@"The phone did not send the whole file.")]; }
    NSMutableData *sums = [NSMutableData data];
    if (![_disk readAgain:part piece:MGChunk each:^BOOL(const void *bytes, size_t length) { [sums appendData:SumOf(bytes, length)]; return YES; } error:&error]) return [self failed:MGDiskFailed because:error];
    c->converted = YES;
    return [self noted:[_journal copy:c sums:sums from:0 length:there->size]];
}

#pragma mark One file

- (BOOL)isPlain { return _journal.order.layout == MGLayoutBelow; }

- (NSString *)placeOf:(NSString *)path { return [path substringFromIndex:_target.length + 1]; }

- (void)remember:(MGCopy *)c {
    if (!c->place) return;
    [_used addObject:[_target stringByAppendingPathComponent:c->place]];
    NSData *print = c.print;
    if (print && !_prints[print]) _prints[print] = c->place;
    NSNumber *unit = @(_album->unitOf[c->number]);
    if (c->state != MGCopySame && !_unitFolders[unit]) _unitFolders[unit] = c->place.stringByDeletingLastPathComponent;
}

- (MGTried)copy:(MGCopy *)c became:(MGCopyState)state at:(NSString *)place {
    MGTried tried = [self noted:[_journal copy:c became:state place:place why:nil]];
    if (tried == MGGood) [self remember:c];
    return tried;
}

/// The same photo from earlier, or one that is probably the same.
- (BOOL)find:(MGCopy *)c {
    NSString *path = nil;
    MGCopy *known;
    // Another photo may have taken the place, with the same name and size.
    while ((known = [_there knownCopyOf:c->photo at:&path without:_bad]) && ![[MGThere at:path] hasDateOf:c->photo] && ![self is:path like:known]) {
        if (![self proceed]) return NO;
        [_bad addObject:path];
        [_used addObject:path];
    }
    if (known) {
        // What an earlier journal knows about the copy stays true.
        c->converted = known->converted;
        if (![_journal copy:c sums:known->sums from:0 length:known->length]) return NO;
    } else {
        MGThere *there = [_there probableCopyOf:c->photo used:_used];
        if (!there || ![MGThere at:there->path]) return NO;
        path = there->path;
    }
    return [self copy:c became:MGCopyFound at:[self placeOf:path]] == MGGood;
}

/// The place of another file with the same content.
- (NSString *)repeated:(MGCopy *)c {
    NSString *place = _prints[c.print];
    if (place && [self is:[_target stringByAppendingPathComponent:place] like:c]) return place;   // read, because the new file is thrown away then
    // Copies that no journal knows. Some cameras make all their photos equally large, so only a few are read.
    NSArray<MGThere *> *same = [_there filesOfSize:c->length];
    for (NSUInteger i = 0; i < MIN(MostRead, same.count); i++) if ([self is:same[i]->path like:c]) return [self placeOf:same[i]->path];
    return nil;
}
- (BOOL)is:(NSString *)path like:(MGCopy *)c {
    MGThere *there = [MGThere at:path];
    return there && there->size == c->length && [self piecesIn:path like:c->sums each:nil] * MGSum == (NSInteger)c->sums.length;
}

/// The whole file is in the hidden folder. It gets its date, its folder and its name; never the name of another file.
- (MGTried)finish:(MGCopy *)c {
    NSString *part = [self partOf:c];
    MGPhoto *p = c->photo;
    BOOL keepsRepeated = _journal.order.keepsRepeated || self.isPlain;
    NSString *same = keepsRepeated ? nil : [self repeated:c];
    if (same) {
        MGTried tried = [self copy:c became:MGCopySame at:same];
        if (tried == MGGood) unlink(part.fileSystemRepresentation);
        return tried;
    }
    NSNumber *unit = @(_album->unitOf[c->number]);
    NSString *folder = self.isPlain ? nil : _unitFolders[unit];
    if (!folder) {
        MGLayout layout = _journal.order.layout;
        BOOL dated = layout == MGLayoutYearAndMonth || layout == MGLayoutMonth || layout == MGLayoutYear;
        MGUnit u = _album->units[unit.unsignedIntValue];
        folder = [_journal.order folderFor:p taken:dated ? MGDateTaken(p, MGDateInFile(part)) : 0 film:!u.hasPhoto];
    }
    if (p->date > 0) {
        struct timespec times[2] = { { p->date, 0 }, { p->date, 0 } };
        utimensat(AT_FDCWD, part.fileSystemRepresentation, times, 0);
    }
    NSString *whole = [_target stringByAppendingPathComponent:folder], *name = MGSafeName(p->name);
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:whole withIntermediateDirectories:YES attributes:nil error:&error]) return [self failed:MGDiskFailed because:error];
    NSString *stem = name.stringByDeletingPathExtension, *ending = name.pathExtension;
    for (int n = 0; n < 100000; n++) {
        NSString *own = !n ? name : ending.length ? [NSString stringWithFormat:@"%@ (%d).%@", stem, n, ending] : [NSString stringWithFormat:@"%@ (%d)", stem, n];
        NSString *path = [whole stringByAppendingPathComponent:own], *place = [folder stringByAppendingPathComponent:own];
        if ([MGFileOps exists:path]) {
            if (!n && _journal.order.replaces && ![_used containsObject:path] && ![MGFileOps isFolder:path]) {
                NSString *trashed = [MGFileOps trash:path error:&error];
                if (!trashed) return [self failed:MGFileFailed because:error];
                [self.action trashed:path to:trashed];
            } else {
                if (keepsRepeated || ![self is:path like:c]) continue;
                MGTried tried = [self copy:c became:MGCopyFound at:place];
                if (tried == MGGood) unlink(part.fileSystemRepresentation);
                return tried;
            }
        }
        // Written down first: after a sudden end the hidden file tells whether it got its name.
        MGTried tried = [self copy:c became:MGCopyCopied at:place];
        if (tried != MGGood) return tried;
        if ([MGFileOps rename:part to:path error:&error]) { [self.action created:path]; return MGGood; }
        if (![MGFileOps exists:path]) return [self failed:MGDiskFailed because:error];
    }
    return [self fileFailed:L(@"The phone did not send the file.")];
}

/// Somebody may remove them at any time.
- (MGTried)makeFolders {
    NSError *error = nil;
    return [MGFileOps isFolder:_parts] || [NSFileManager.defaultManager createDirectoryAtPath:_parts withIntermediateDirectories:YES attributes:nil error:&error] ? MGGood : [self failed:MGDiskFailed because:error];
}

- (MGTried)one:(MGCopy *)c whole:(BOOL)whole {
    MGPhoto *p = c->photo;
    MGTried tried = [self makeFolders];
    if (tried != MGGood) return tried;
    MGRoom room = [_disk roomAt:_target];
    if (p->size > room.largestFile && room.largestFile) return [self fileFailed:L(@"This disk does not take files over 4 GB.")];
    int64_t have = (int64_t)(c->sums.length / MGSum) * MGChunk;
    if (room.free && room.free < (self.isPlain ? 0 : room.reserve) + MAX(0, p->size - have)) return [self failed:MGDiskFailed because:MGPosixError(ENOSPC, _target)];
    tried = [self lookAgain:c];
    if (tried != MGGood) return tried;
    p = c->photo;
    if (!p->size && !self.isPlain) return [self fileFailed:L(@"The phone has no content for this file. The original is probably only in the cloud.")];
    if (whole || p->size == MGUnknownSize) tried = [self fetch:c];
    else {
        NSUInteger piece = 0;
        tried = [self begin:c at:&piece];
        if (tried == MGGood && (c->length < 0 || piece * MGSum < c->sums.length)) tried = [self download:c from:piece];
    }
    return tried == MGGood ? [self finish:c] : tried;
}

/// One file, with as much patience as the cable needs. MGFileFailed when it was given up.
- (MGTried)patiently:(MGCopy *)c {
    int tries = 0, lost = 0, refused = 0;   // by the phone, by the cable, by the disk
    while (YES) {
        if (![self waitForDisk] || ![self waitForPhone]) return MGCancelled;
        self.current = c->photo->name;
        NSUInteger had = c->sums.length;
        // A phone that never gives pieces, or the last try
        BOOL whole = (tries == Tries - 1 && (_lastRound || !c->sums.length)) || (_wholeOnly >= MostRead && !c->sums.length);
        _missing = NO;
        MGTried tried = [self one:c whole:whole];
        if (_missing) return tried;
        if (tried == MGGood) { if (c->converted && c->photo->size != MGUnknownSize) _wholeOnly++; else _wholeOnly = 0; return tried; }
        if (tried == MGCancelled || ![self proceed]) return MGCancelled;
        if (c->sums.length > had) tries = lost = refused = 0;
        if (tried == MGDiskFailed) {
            if (IsFull(_error)) { self.end = MGImportFull; return tried; }
            if (![self hasDisk]) continue;
            if (++refused >= Tries || ([_error.domain isEqualToString:NSPOSIXErrorDomain] && (_error.code == EROFS || _error.code == EACCES))) { self.end = MGImportDiskFailed; return tried; }
            if (![self rest:PauseFor(refused - 1)]) return MGCancelled;
            continue;
        }
        // It may take a moment until a pulled cable is noticed.
        if (![self rest:MIN(1, patience)]) return MGCancelled;
        if (tried == MGPhoneFailed || [self phoneState] != MGPhoneReady) {
            if (++lost < MostLost) continue;   // the file is not to blame
            return [self fileFailed:L(@"The phone disconnects at this file.")];
        }
        if (++tries >= Tries) return MGFileFailed;
        if (![self rest:PauseFor(tries - 1)]) return MGCancelled;
    }
}

/// What did not come is added to `postponed`. NO when the work cannot go on.
- (BOOL)round:(NSArray<MGCopy *> *)files again:(BOOL)last postponed:(NSMutableArray<MGCopy *> *)postponed {
    int inARow = 0;
    _lastRound = last;
    for (NSUInteger i = 0; i < files.count; i++) {
        @autoreleasepool {
            MGCopy *c = files[i], *after = i + 1 < files.count ? files[i + 1] : nil;
            _next = after && !after->sums.length && after->photo->size > 0 && _wholeOnly < MostRead ? after->photo : nil;
            int64_t size = MAX(0, c->photo->size);
            MGTried tried = [self patiently:c];
            if (tried != MGGood && tried != MGFileFailed) return NO;
            if (tried == MGGood) {
                inARow = 0;
                self.doneFiles++;
                _done += MAX(0, c->photo->size);
            } else {
                NSString *why = _error.localizedDescription;
                if (![self withDisk:^{ return [self noted:[self->_journal copy:c became:MGCopyFailed place:nil why:why]]; }]) return NO;
                [postponed addObject:c];
                self.postponed = postponed.count;
                if (last) _done += size;
                // Three different files are not to blame, but the phone.
                if (!_missing && ++inARow % Tries == 0) { [_source reconnect]; if (![self rest:PauseFor(1)]) return NO; }
            }
            [self show:_done];
        }
    }
    _next = nil;
    return YES;
}

#pragma mark What is there already

- (void)lookAround {
    _earlier = [[MGJournal allIn:_journal.path.stringByDeletingLastPathComponent] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGJournal *j, id _) { return ![j.path isEqualToString:self->_journal.path]; }]];
    _there = [MGTarget read:_target journals:_earlier phone:_journal.phone disk:_disk cancelled:^{ return (BOOL)![self proceed]; }];
    for (MGCopy *c in _journal.latest) {
        NSString *path = c->state == MGCopyCopied && c->length >= 0 ? [_target stringByAppendingPathComponent:c->place] : nil;
        if (path && [MGThere at:path] && ![self is:path like:c] && (![self proceed] || ![self putAside:c->place files:@[c] alone:YES])) return;
    }
    // A file was written down just before it got its name; now it is clear whether it did.
    for (MGCopy *c in _copies) {
        if (!c->place) continue;
        MGThere *there = [MGThere at:[_target stringByAppendingPathComponent:c->place]];
        BOOL gone = c->state == MGCopyDeleting || c->state == MGCopyDeleted;
        BOOL other = there && c->length >= 0 && (there->size != c->length || (![there hasDateOf:c->photo] && ![self is:there->path like:c]));
        if (!gone && (!there || other || (c->state == MGCopyCopied && [MGThere at:[self partOf:c]]))) c->state = MGCopyWaiting;
        else [self remember:c];
    }
    for (MGJournal *j in _earlier) {
        if (![j.volume isEqualToString:_journal.volume]) continue;
        NSString *place = [j targetOn:_disk], *inside = [_target stringByAppendingString:@"/"];
        for (MGCopy *c in j.copies) {
            NSString *path = c.hasCopy && c->length >= 0 ? [place stringByAppendingPathComponent:c->place] : nil;
            NSData *print = [path hasPrefix:inside] ? c.print : nil;
            if (print && !_prints[print]) _prints[print] = [self placeOf:path];
        }
    }
}

#pragma mark Reading the copies again

/// The system knows new names long before the disk does, and reading asks the system.
- (BOOL)settle {
    return [self withDisk:^{
        NSMutableSet<NSString *> *folders = [NSMutableSet setWithObjects:self->_target, self->_target.stringByDeletingLastPathComponent, nil];
        for (MGCopy *c in self->_copies) if (c.hasCopy) for (NSString *f = c->place.stringByDeletingLastPathComponent; f.length; f = f.stringByDeletingLastPathComponent) [folders addObject:[self->_target stringByAppendingPathComponent:f]];
        return [self->_disk settle:self->_target folders:folders] ? MGGood : [self diskFailed];
    }];
}

/// Begins when everything is copied: a memory stick that claims to be larger than it is writes the end over the beginning.
- (BOOL)checkAll {
    if (![self settle]) return NO;
    NSMutableDictionary<NSString *, NSMutableArray<MGCopy *> *> *places = [NSMutableDictionary dictionary];
    int64_t total = 0;
    for (MGCopy *c in _copies) {
        if (!c.hasCopy || c->length < 0) continue;
        NSMutableArray *list = places[c->place];
        if (list) { [list addObject:c]; continue; }
        places[c->place] = [NSMutableArray arrayWithObject:c];
        total += c->length;
    }
    int64_t copied = _done, all = _total;
    NSUInteger files = self.doneFiles, allFiles = self.totalFiles;
    _done = 0;
    _total = self.totalBytes = total;
    self.doneFiles = 0;
    self.totalFiles = places.count;
    self.checking = YES;
    self.fraction = 0;
    NSMutableDictionary<NSString *, NSArray<MGCopy *> *> *bad = [NSMutableDictionary dictionary];
    for (NSString *place in [places.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        @autoreleasepool {
            self.current = place.lastPathComponent;
            int64_t length = places[place][0]->length;
            NSArray *wrong = [self wrongAt:place files:places[place]];
            if (!wrong) return NO;
            if (self.skipsCheck) break;
            if (wrong.count) bad[place] = wrong;
            _done += length;
            self.doneFiles++;
            [self show:_done];
        }
    }
    self.checking = NO;
    // A copy that the disk has damaged is made again, once.
    for (NSString *place in bad) {
        NSArray<MGCopy *> *files = bad[place];
        _done = 0;
        _total = self.totalBytes = files[0]->length;
        self.doneFiles = 0;
        self.totalFiles = files.count;
        if (![self putAside:place files:files alone:files.count == places[place].count]) return NO;
        NSMutableArray *failed = [NSMutableArray array];
        if (![self round:files again:YES postponed:failed]) return NO;
        if (![self settle]) return NO;
        for (MGCopy *c in files) {
            if ([failed containsObject:c]) continue;
            NSArray *wrong = [self wrongAt:c->place files:@[c]];
            if (!wrong) return NO;
            if (wrong.count) { self.end = MGImportBadDisk; return NO; }
        }
    }
    _done = copied;
    _total = self.totalBytes = all;
    self.doneFiles = files;
    self.totalFiles = allFiles;
    return YES;
}

/// Several photos may have one copy, so each of them is compared with it. Those that the disk does not hold; nil when the work ends.
- (NSArray<MGCopy *> *)wrongAt:(NSString *)place files:(NSArray<MGCopy *> *)files {
    while (YES) {
        if (![self proceed]) return nil;
        NSString *path = [_target stringByAppendingPathComponent:place];
        MGThere *before = [MGThere at:path];
        NSMutableArray<MGCopy *> *right = [NSMutableArray array];
        for (MGCopy *c in files) if (before && before->size == c->length) [right addObject:c];
        int64_t done = _done;
        __block NSUInteger at = 0;
        NSError *error = nil;
        BOOL ok = right.count && [_disk readAgain:path piece:MGChunk each:^BOOL(const void *bytes, size_t length) {
            NSData *sum = SumOf(bytes, length);
            for (NSUInteger i = right.count; i--;) {
                NSData *sums = right[i]->sums;
                if (at + MGSum > sums.length || memcmp(sum.bytes, (const char *)sums.bytes + at, MGSum)) [right removeObjectAtIndex:i];
            }
            at += MGSum;
            [self show:done + MIN(before->size, (int64_t)(at / MGSum) * MGChunk)];
            return right.count && [self proceed] && !self.skipsCheck;
        } error:&error];
        if (![self proceed]) return nil;
        if (![self hasDisk]) { if (![self waitForDisk]) return nil; continue; }
        MGThere *after = [MGThere at:path];
        if (!ok || !after || after->size != before->size || before->date.tv_sec != after->date.tv_sec || before->date.tv_nsec != after->date.tv_nsec) [right removeAllObjects];
        NSMutableArray<MGCopy *> *wrong = [NSMutableArray array];
        for (MGCopy *c in files) {
            if (![right containsObject:c] || c->sums.length != at) { [wrong addObject:c]; continue; }
            c->checkedNow = YES;
            c->checkedTime = after->date;
            c->checkedOn = [_disk attachmentOf:path];
            [self.journal checked:c];   // without this line it only counts as copied
            self.verified++;
        }
        return wrong;
    }
}

/// Makes room for a new copy. A file that somebody has changed since, or that is right for another photo, stays.
- (BOOL)putAside:(NSString *)place files:(NSArray<MGCopy *> *)files alone:(BOOL)alone {
    NSString *path = [_target stringByAppendingPathComponent:place], *aside = [_parts stringByAppendingPathComponent:@"bad"];
    for (MGCopy *c in files) if (c.print && [_prints[c.print] isEqualToString:place]) [_prints removeObjectForKey:c.print];
    [_used addObject:path];
    [_bad addObject:path];
    MGThere *there = [MGThere at:path];
    BOOL own = NO;
    for (MGCopy *c in files) own |= c->state == MGCopyCopied && there && there->size == c->length && (c->photo->date <= 0 || llabs((long long)there->date.tv_sec - c->photo->date) <= 2);
    return [self withDisk:^{
        NSError *error = nil;
        if (own && alone && [MGThere at:path]) {
            [NSFileManager.defaultManager createDirectoryAtPath:aside withIntermediateDirectories:YES attributes:nil error:nil];
            NSString *to = [aside stringByAppendingPathComponent:[self partOf:files[0]].lastPathComponent];
            if (![MGFileOps rename:path to:to error:&error]) return [self failed:MGDiskFailed because:error];
        }
        for (MGCopy *c in files) if (![self->_journal copy:c restartsAs:c->photo]) return [self noted:NO];
        return MGGood;
    }];
}

#pragma mark The job

- (NSArray<MGCopy *> *)failed { return [_journal.copies filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGCopy *c, id _) { return c->state == MGCopyFailed; }]]; }

- (void)removeParts {
    [NSFileManager.defaultManager removeItemAtPath:[_parts stringByAppendingPathComponent:@"bad"] error:nil];
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:_parts error:nil]) if ([n hasPrefix:[_own stringByAppendingString:@"-"]]) unlink([_parts stringByAppendingPathComponent:n].fileSystemRepresentation);
    rmdir(_parts.fileSystemRepresentation);   // goes only when no other import needs it
}

- (void)run {
    _copies = _journal.copies;
    NSMutableArray<MGPhoto *> *photos = [NSMutableArray arrayWithCapacity:_copies.count];
    for (MGCopy *c in _copies) [photos addObject:c->photo];
    _album = [[MGAlbum alloc] initWithPhotos:photos];
    if (![self waitForDisk]) return;
    self.current = L(@"Checking what is there already…");
    if (![self withDisk:^{ return [self makeFolders]; }]) return;
    [self lookAround];
    // The photo goes first, because its date is the date of everything that belongs to it.
    NSMutableArray<MGCopy *> *waiting = [NSMutableArray array];
    for (uint32_t u = 0; u < _album->unitCount; u++) {
        MGUnit unit = _album->units[u];
        for (int kind = MGPicture; kind <= MGSide + 1; kind++) for (uint32_t m = 0; m < unit.count; m++) {
            MGCopy *c = _copies[_album->members[unit.first + m]];
            MGPhotoKind own = MGKindOf(c->photo->name) ?: MGSide + 1;
            if (own != kind) continue;
            if (c->state == MGCopyFound || c->state > MGCopyFailed) continue;
            _total += MAX(0, c->photo->size);
            self.totalFiles++;
            if (c.hasCopy) { _done += MAX(0, c->photo->size); self.doneFiles++; continue; }
            if (![self proceed]) return;
            if (!c->sums.length && !self.isPlain && [self find:c]) { _total -= MAX(0, c->photo->size); self.totalFiles--; continue; }
            [waiting addObject:c];
        }
    }
    self.totalBytes = _total;
    [self show:_done];
    NSMutableArray<MGCopy *> *postponed = [NSMutableArray array];
    if (![self round:waiting again:NO postponed:postponed]) return;
    if (postponed.count) {
        // Once more at the end, with a fresh connection.
        NSArray *again = postponed.copy;
        [postponed removeAllObjects];
        [_source reconnect];
        if (![self rest:MIN(1, patience)] || ![self round:again again:YES postponed:postponed]) return;
    }
    if (self.skipsCheck ? ![self settle] : ![self checkAll]) return;
    [self removeParts];
    if ([self withDisk:^{ return [self noted:[self->_journal finish]]; }]) self.end = MGImportDone;
}

- (void)start:(void (^)(MGImport *))completion {
    [_source open];
    id awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated reason:@"Copying from a phone"];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (self->_journal.stopped || self->_journal.finished) [self->_journal stop:NO];
        [self run];
        self.problem = nil;
        self->_ahead = nil;
        if (self.end == MGImportRunning) self.end = self.leaving ? MGImportLeft : MGImportStopped;
        if (self.end != MGImportDone && self.end != MGImportLeft) [self->_journal stop:YES];
        [self->_journal settle];
        [MGDirectory invalidateSizeOf:self->_target];
        id<MGPhotoSource> source = self->_source;
        dispatch_async(self->_phone, ^{ [source close]; });   // after the piece that is under way
        self.why = self.end == MGImportFull ? L(@"The disk is full.") : self.end == MGImportDiskFailed ? self->_error.localizedDescription
            : self.end == MGImportBadDisk ? L(@"This disk does not store data correctly. Do not delete anything from the phone and choose another disk.") : nil;
        if (self.why) [self report:MGErrorFrom(self.why, self->_error)];
        else if (self.end == MGImportDone) for (MGCopy *c in self.failed) [self report:MGError([NSString stringWithFormat:@"%@: %@", c->photo->name, c->why])];
        if (self.end == MGImportLeft) [self cancel];
        [self endWithDetail:self.skipsCheck ? L(@"Copied, but not verified.") : [NSString stringWithFormat:L(@"%@ files have a verified copy"), MGFormatCount(self.verified)]];
        if (self.end == MGImportStopped || self.end == MGImportLeft) self.detail = L(@"Stopped. You can finish it later.");
        dispatch_async(dispatch_get_main_queue(), ^{ [NSProcessInfo.processInfo endActivity:awake]; completion(self); });
    });
}

+ (instancetype)importInto:(MGJournal *)journal from:(id<MGPhotoSource>)source disk:(MGCopyDisk *)disk completion:(void (^)(MGImport *))completion {
    MGImport *me = [self new];
    me->_journal = journal;
    me->_source = source;
    me->_disk = disk;
    me->_target = [journal targetOn:disk] ?: journal.target;
    me->_parts = [me->_target stringByAppendingPathComponent:@".margib-part"];
    me->_own = journal.path.lastPathComponent.stringByDeletingPathExtension;
    me->_used = [NSMutableSet set];
    me->_bad = [NSMutableSet set];
    me->_prints = [NSMutableDictionary dictionary];
    me->_unitFolders = [NSMutableDictionary dictionary];
    me->_phone = dispatch_queue_create("phone", DISPATCH_QUEUE_SERIAL);
    me.title = [NSString stringWithFormat:@"%@ → %@", journal.phoneName, journal.target.lastPathComponent];
    me.symbol = @"iphone";
    me.action.title = [NSString stringWithFormat:@"%@ %@", L(@"Copy:"), me.title];
    [me start:completion];
    return me;
}
@end
