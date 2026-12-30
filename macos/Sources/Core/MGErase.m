#import "MGErase.h"
#import "MGFileOps.h"
#import "MGLine.h"
#import "MGLocalization.h"
#import <fcntl.h>

enum { Sample = 64 << 10, MostRefused = 3, Silence = 60 };

MGFact MGAgainst(const MGFacts *facts) {
    MGFact f = 0;
    while (f < MGFactCount && facts->is[f] == 1) f++;
    return f;
}

NSString *MGWhyItStays(MGFact against) {
    switch (against) {
        case MGFactRoute: case MGFactSystem: case MGFactCloudOff: return L(@"Files can be deleted only from Android phones that allow it. On an iPhone, delete them in the Photos app.");
        case MGFactLocalDisk: return L(@"The copy is on a server or in a cloud folder. Copy the files also to a disk of this computer.");
        case MGFactDiskThere: return L(@"The disk with the copy was disconnected. The copy has to be verified again.");
        case MGFactPhoneSums: case MGFactReadAgain: return L(@"It has no verified copy.");
        case MGFactEqual: return L(@"The copy differs from the file on the phone.");
        case MGFactCopyUnchanged: return L(@"The copy was changed or removed after it was verified.");
        case MGFactPhoneSize: case MGFactPhoneDate: return L(@"The file on the phone was changed or removed after it was copied.");
        case MGFactOnlyOne: return L(@"The phone has two files with this name.");
        case MGFactWholeUnit: return L(@"It belongs together with a file that has no verified copy.");
        case MGFactConsent: return L(@"It was not among the confirmed files.");
        case MGPhoneRefused: return L(@"The phone did not delete it.");
        case MGFactCount: return nil;
    }
    return nil;
}

@interface MGErase ()
@property (atomic, readwrite) MGEraseEnd end;
@end

@implementation MGErase {
    id<MGPhotoSource> _source;
    MGCopyDisk *_disk;
    NSString *_target, *_trouble;
    NSArray<MGPhoto *> *_photos;     // the list of the phone, read by us
    NSMutableDictionary<NSNumber *, NSNumber *> *_staying;
    NSMutableArray<MGCopy *> *_deleted;
    NSUInteger _gone;                // so many the phone says it has deleted
}
- (NSString *)area { return @"phone"; }

+ (instancetype)of:(MGJournal *)journal from:(id<MGPhotoSource>)source disk:(MGCopyDisk *)disk {
    MGErase *me = [self new];
    me->_journal = journal;
    me->_source = source;
    me->_disk = disk;
    me->_target = journal.target;
    me->_ready = @[];
    me->_staying = [NSMutableDictionary dictionary];
    me->_deleted = [NSMutableArray array];
    me.title = journal.phoneName;
    me.symbol = @"iphone";
    return me;
}

- (NSDictionary *)staying { return _staying; }
- (NSArray *)deleted { return _deleted; }

#pragma mark What is known

/// The list as it is now, not as it was when the phone was connected. NO when the phone is not ready for it, or the work was cancelled.
- (BOOL)readPhone:(BOOL)always {
    NSArray *before = _source.state == MGPhoneReady ? _source.photos : nil;
    if (before) [_source reconnect];
    NSUInteger found = 0;
    for (CFAbsoluteTime news = CFAbsoluteTimeGetCurrent(); CFAbsoluteTimeGetCurrent() - news < Silence * MGImport.patience;) {
        if (_source.found != found) { found = _source.found; news = CFAbsoluteTimeGetCurrent(); }
        if (!always && ![self proceed]) return NO;
        MGPhoneState state = _source.state;
        NSArray<MGPhoto *> *photos = state == MGPhoneReady ? _source.photos : nil;
        if (photos && (photos != before || !photos.count)) {
            // A phone that shows nothing at all is locked or busy, unless this work has emptied it.
            if (!photos.count && (!_photos || _gone < _photos.count)) { _trouble = MGPhoneMessage(MGPhoneEmpty); return NO; }
            _photos = photos;
            return YES;
        }
        if (state != MGPhoneReady && state != MGPhoneListing) { _trouble = MGPhoneMessage(state); return NO; }
        usleep((useconds_t)(MIN(0.1, MGImport.patience / 10) * 1e6));
    }
    _trouble = MGPhoneMessage(MGPhoneSilent);
    return NO;
}

/// What became of files whose deleting was begun: the list tells it, and nothing is deleted again for it.
- (BOOL)settle {
    NSArray<MGCopy *> *begun = [_journal.copies filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGCopy *c, id _) { return c->state == MGCopyDeleting; }]];
    if (!begun.count) return YES;
    // A list that is not complete yet would make deleted files of all that it lacks.
    for (NSUInteger before = NSNotFound; before != _photos.count;) { before = _photos.count; if (![self readPhone:YES]) return YES; }
    NSMutableSet<NSString *> *there = [NSMutableSet set];
    for (MGPhoto *p in _photos) [there addObject:p->path];
    for (MGCopy *c in begun) {
        if (![_journal copy:c became:[there containsObject:c->photo->path] ? MGCopyFound : MGCopyDeleted place:c->place why:nil]) return NO;
    }
    return YES;
}

- (NSString *)pathOf:(MGCopy *)c { return [_target stringByAppendingPathComponent:c->place]; }

/// Everything that can be told without asking the phone. `now` is the file as the phone shows it.
- (MGFacts)factsOf:(MGCopy *)c now:(MGPhoto *)now {
    NSString *path = [self pathOf:c];
    MGThere *there = [MGThere at:path];
    BOOL may = _source.mayDelete, whole = c->length > 0 && c->length == c->photo->size && c->sums.length;
    MGFacts f;
#define SAY(fact, yes) f.is[fact] = (yes) ? 1 : -1
    SAY(MGFactRoute, may);
    SAY(MGFactSystem, may);
    SAY(MGFactCloudOff, !_source.usesCloud);
    SAY(MGFactLocalDisk, [_disk isLocal:path]);
    SAY(MGFactDiskThere, !c->checkedNow || (c->checkedOn && [[_disk attachmentOf:path] isEqualToString:c->checkedOn] && [[_disk volumeOf:path] isEqualToString:_journal.volume]));
    SAY(MGFactPhoneSums, whole && !c->converted);
    SAY(MGFactReadAgain, c->checkedNow);
    SAY(MGFactEqual, c->checkedNow);
    SAY(MGFactCopyUnchanged, there && there->size == c->length && there->date.tv_sec == c->checkedTime.tv_sec && there->date.tv_nsec == c->checkedTime.tv_nsec);
    SAY(MGFactPhoneSize, now && now->size == c->photo->size);
    SAY(MGFactPhoneDate, now && now->date == c->photo->date && now->date > 0);
    SAY(MGFactOnlyOne, [_source at:c->photo->path].count == 1);
    SAY(MGFactWholeUnit, YES);   // the others are asked in the same way
    SAY(MGFactConsent, YES);
    return f;
}

/// Files that go or stay together. Only whole groups are given back; for all others the reason is written down.
/// Without `consent` it is what could be confirmed.
- (NSArray<NSArray<MGCopy *> *> *)groups:(NSSet<MGCopy *> *)consent {
    NSMutableDictionary<NSString *, MGCopy *> *known = [NSMutableDictionary dictionary];
    for (MGCopy *c in _journal.copies) if (c.hasCopy) known[c->photo->path] = c;
    [_staying removeAllObjects];
    NSMutableArray<NSArray<MGCopy *> *> *groups = [NSMutableArray array];
    MGAlbum *album = [[MGAlbum alloc] initWithPhotos:_photos];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (uint32_t u = 0; u < album->unitCount; u++) {
        @autoreleasepool {
            MGUnit unit = album->units[u];
            NSMutableOrderedSet<MGCopy *> *own = [NSMutableOrderedSet orderedSet];
            BOOL all = YES;
            for (uint32_t m = 0; m < unit.count; m++) {
                MGPhoto *p = _photos[album->members[unit.first + m]];
                MGCopy *c = known[p->path];
                if (!c) { all = NO; continue; }   // a part without a copy
                [seen addObject:p->path];
                [own addObject:c];
                MGFacts facts = [self factsOf:c now:p];
                if (consent) facts.is[MGFactConsent] = [consent containsObject:c] ? 1 : -1;
                MGFact against = MGAgainst(&facts);
                if (against == MGFactCount) continue;
                all = NO;
                _staying[@(c->number)] = @(against);
            }
            if (all && own.count) [groups addObject:own.array];
            else for (MGCopy *c in own) if (!_staying[@(c->number)]) _staying[@(c->number)] = @(MGFactWholeUnit);
        }
    }
    for (NSString *path in known) if (![seen containsObject:path]) _staying[@(known[path]->number)] = @(MGFactPhoneSize);
    [groups sortUsingComparator:^(NSArray<MGCopy *> *a, NSArray<MGCopy *> *b) { return a[0]->number < b[0]->number ? NSOrderedAscending : NSOrderedDescending; }];
    return groups;
}

- (BOOL)plan {
    _target = [_journal targetOn:_disk] ?: _journal.target;
    [_source open];
    BOOL ok = [self readPhone:NO];
    if (ok && !(ok = [self settle])) _trouble = MGPosixError(EIO, nil).localizedDescription;
    if (ok) {
        NSMutableArray *ready = [NSMutableArray array];
        for (NSArray *group in [self groups:nil]) [ready addObjectsFromArray:group];
        _ready = ready;
    }
    [_source close];
    return ok;
}

#pragma mark Deleting

typedef NS_ENUM(NSInteger, Answer) { Gone, Stays, PhoneSilent, JournalSilent };

/// The beginning, the middle and the end once more: the list of the phone may be older than the file.
- (Answer)comparesWith:(MGCopy *)c {
    MGPhoto *p = c->photo;
    int64_t length = MIN(p->size, Sample), places[] = { 0, (p->size - length) / 2, p->size - length };
    NSMutableData *own = [NSMutableData dataWithLength:length];
    int file = open([self pathOf:c].fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    Answer answer = file < 0 ? Stays : Gone;
    for (int i = 0; i < 3 && answer == Gone; i++) {
        if (pread(file, own.mutableBytes, length, places[i]) != length) { answer = Stays; break; }
        for (int64_t at = 0; at < length && answer == Gone;) {   // a phone may give less than it was asked for
            NSError *error = nil;
            NSData *data = [_source read:p at:places[i] + at length:length - at error:&error];
            if (!data.length) answer = error || _source.state == MGPhoneReady ? Stays : PhoneSilent;
            else if ((int64_t)data.length > length - at || memcmp(data.bytes, (const char *)own.bytes + at, data.length)) answer = Stays;
            at += data.length;
        }
    }
    if (file >= 0) close(file);
    return answer;
}

/// All files of a group, or none of them. Nothing comes between the last question and the deleting. The phone belongs to us now.
- (Answer)erase:(NSArray<MGCopy *> *)group sent:(NSMutableSet<MGCopy *> *)sent {
    NSMutableDictionary<NSNumber *, NSNumber *> *against = [NSMutableDictionary dictionary];
    for (MGCopy *c in group) {
        if (_source.state != MGPhoneReady) return PhoneSilent;
        Answer same = [self comparesWith:c];
        if (same == PhoneSilent) return same;
        MGFacts facts = [self factsOf:c now:[_source at:c->photo->path].firstObject];
        if (same == Stays) facts.is[MGFactEqual] = -1;
        MGFact f = MGAgainst(&facts);
        if (f != MGFactCount) against[@(c->number)] = @(f);
    }
    if (against.count) {
        for (MGCopy *c in group) _staying[@(c->number)] = against[@(c->number)] ?: @(MGFactWholeUnit);
        return Gone;   // the phone was not asked, so it did not refuse either
    }
    // Written down for sure before the phone is asked.
    for (MGCopy *c in group) {
        if (![_journal copy:c became:MGCopyDeleting place:c->place why:nil]) return JournalSilent;
        [sent addObject:c];
    }
    if (![_journal settle]) return JournalSilent;
    for (MGCopy *c in group) {
        NSError *error = nil;
        if ([_source remove:c->photo error:&error]) { _gone++; continue; }
        if (!error) return PhoneSilent;
        // The list tells in the end which ones are really there.
        for (NSUInteger i = [group indexOfObjectIdenticalTo:c]; i < group.count; i++) _staying[@(group[i]->number)] = @(group[i] == c ? MGPhoneRefused : MGFactWholeUnit);
        return Stays;
    }
    return Gone;
}

- (MGEraseEnd)eraseAll:(NSMutableSet<MGCopy *> *)sent {
    if (![self readPhone:NO]) return self.state == MGJobCancelled ? MGEraseCancelled : MGErasePhoneAway;
    if (![self settle]) return MGEraseDiskAway;
    NSArray<NSArray<MGCopy *> *> *groups = [self groups:[NSSet setWithArray:_ready]];
    for (NSArray<MGCopy *> *group in groups) { self.totalFiles += group.count; for (MGCopy *c in group) self.totalBytes += c->length; }
    int refused = 0;
    for (NSArray<MGCopy *> *group in groups) {
        @autoreleasepool {
            if (![self proceed]) return MGEraseCancelled;
            self.current = group[0]->photo->name;
            for (MGCopy *c in group) if (![[_disk attachmentOf:[self pathOf:c]] isEqualToString:c->checkedOn]) return MGEraseDiskAway;
            __block Answer answer = Gone;
            [[MGLine to:_source] rank:MGRankCopy unless:nil ask:^{ answer = [self erase:group sent:sent]; }];   // once begun it is not broken off
            if (answer == PhoneSilent) return MGErasePhoneAway;
            if (answer == JournalSilent) return MGEraseDiskAway;
            if (answer == Stays) { if (++refused == MostRefused) return MGEraseRefused; }
            else if ([sent containsObject:group[0]]) refused = 0;
            for (MGCopy *c in group) self.doneBytes += c->length;
            self.doneFiles += group.count;
            self.fraction = (double)self.doneFiles / self.totalFiles;
        }
    }
    return MGEraseDone;
}

- (void)run {
    NSMutableSet<MGCopy *> *sent = [NSMutableSet set];
    [_source open];
    id awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated reason:@"Deleting from a phone"];
    MGEraseEnd end = [self eraseAll:sent];
    self.current = nil;
    // This only reads, so it is not stopped. A phone that hangs is not asked again.
    if (sent.count && _source.state != MGPhoneStuck && _source.state != MGPhoneAway && [self readPhone:YES]) [self settle];
    for (MGCopy *c in _journal.copies) {
        if (![sent containsObject:c]) continue;
        if (c->state == MGCopyDeleted) { [_deleted addObject:c]; _freed += c->length; [_staying removeObjectForKey:@(c->number)]; }
        else if (c->state == MGCopyDeleting) { _unknown++; [_staying removeObjectForKey:@(c->number)]; }
        else if (!_staying[@(c->number)]) _staying[@(c->number)] = @(MGPhoneRefused);
    }
    [_journal settle];
    [_source close];
    NSNumber *internal = nil;
    [[NSURL fileURLWithPath:_target] getResourceValue:&internal forKey:NSURLVolumeIsInternalKey error:nil];
    _ejects = internal && !internal.boolValue;
    [NSProcessInfo.processInfo endActivity:awake];
    self.end = end;
    if (end != MGEraseDone && end != MGEraseCancelled) [self report:MGError(self.text)];
    [self endWithDetail:self.result];
}

- (BOOL)isWhole { return self.end == MGEraseDone && !_staying.count && !_unknown; }

- (NSString *)result { return [NSString stringWithFormat:L(@"Deleted from the phone: %@ (%@ freed)"), MGFormatCount(_deleted.count), MGFormatBytes(_freed)]; }

- (NSString *)text {
    NSMutableArray *lines = [NSMutableArray array];
    switch (self.end) {
        case MGEraseWaiting: return _trouble;
        case MGEraseDone: break;
        case MGEraseCancelled: [lines addObject:L(@"Stopped. The other files stay on the phone.")]; break;
        case MGErasePhoneAway: [lines addObject:L(@"The phone stopped answering, so the other files stay on it.")]; break;
        case MGEraseDiskAway: [lines addObject:L(@"The disk with the copies is not there any more, so the other files stay on the phone.")]; break;
        case MGEraseRefused: [lines addObject:L(@"The phone refused several files one after another, so the program stopped.")]; break;
    }
    if (_unknown) [lines addObject:[NSString stringWithFormat:L(@"Files that will be known only when the phone is connected again: %@."), MGFormatCount(_unknown)]];
    if (_staying.count) [lines addObject:[NSString stringWithFormat:L(@"Files that stay on the phone: %@. The report says why."), MGFormatCount(_staying.count)]];
    return [lines componentsJoinedByString:@" "];
}
@end

BOOL MGHasSecondCopy(MGJournal *journal) {
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *disks = [NSMutableDictionary dictionary];
    for (MGJournal *j in [MGJournal allIn:MGJournal.folder]) {
        if (![j.phone isEqualToString:journal.phone]) continue;
        for (MGCopy *c in j.copies) {
            if (!c.hasCopy || c->length < 0) continue;
            NSString *key = [NSString stringWithFormat:@"%lld %ld %@", c->photo->size, c->photo->date, c->photo->path];
            if (!disks[key]) disks[key] = [NSMutableSet set];
            [disks[key] addObject:j.volume ?: @""];
        }
    }
    for (MGCopy *c in journal.copies)
        if (c->checkedNow && disks[[NSString stringWithFormat:@"%lld %ld %@", c->photo->size, c->photo->date, c->photo->path]].count < 2) return NO;
    return YES;
}
