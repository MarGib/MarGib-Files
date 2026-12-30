#import "MGBackupKeeper.h"
#import "MGCloud.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGTools.h"
#import <CoreServices/CoreServices.h>
#import <IOKit/ps/IOPowerSources.h>
#import <Network/Network.h>
#import <sys/resource.h>

NSNotificationName const MGBackupMoved = @"MGBackupMoved";

static const double Soon = 120, Quiet = 600, Tick = 30, Day = 86400;

@interface MGBackupKeeper ()
- (void)changed;
@end

@implementation MGBackupKeeper {
    FSEventStreamRef _stream;
    NSArray<NSString *> *_watched;
    double _touched;                   // when a file changed the last time; 0 when nothing waits
    double _tried;                     // the last attempt that ran by itself
    BOOL _want;                        // changes that were missed while the program was closed
    NSMutableArray<NSMutableSet<NSString *> *> *_going;   // for each place: files that its program has not sent yet
    NSMutableIndexSet *_says;          // places whose program tells what it has sent
    NSMutableIndexSet *_short;         // places that lack files, because the last copy was interrupted or somebody took them away
    NSMutableSet<NSString *> *_heavy;  // files that were sent, but whose content this Mac still has to let go
    NSMutableDictionary<NSNumber *, NSString *> *_problems;
    int _asked;
    BOOL _stop, _isQueued, _isChanging;
    NSString *_mark;                   // of the backup that all of this is about
}

static NSMutableDictionary<NSString *, MGBackupKeeper *> *keepers;
static dispatch_queue_t line;          // one at a time: the disk belongs to the user
static dispatch_source_t clock_;
static double begun;
static BOOL ending;
static double haste = 1;
static NSUInteger busy;
static void (^queueing)(MGJob *), (^telling)(MGBackup *, NSString *);
static NSString *(^hindering)(void);
static double Now(void) { return clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1e9 * haste; }

+ (void (^)(MGJob *))queue { return queueing; }
+ (NSUInteger)queued { NSUInteger n = 0; for (MGBackupKeeper *k in keepers.allValues) n += k->_isQueued && !k->_job.finished && k->_job; return n; }
+ (void)setQueue:(void (^)(MGJob *))b { queueing = [b copy]; }
+ (void (^)(MGBackup *, NSString *))tell { return telling; }
+ (void)setTell:(void (^)(MGBackup *, NSString *))b { telling = [b copy]; }
+ (NSString *(^)(void))hindered { return hindering; }
+ (void)setHindered:(NSString *(^)(void))b { hindering = [b copy]; }
+ (double)haste { return haste; }
+ (void)setHaste:(double)times { haste = times; }
+ (BOOL)isBusy { return busy > 0; }

+ (instancetype)of:(MGBackup *)b {
    if (!b) return nil;
    if (!keepers) { keepers = [NSMutableDictionary dictionary]; line = dispatch_queue_create("backup", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)); }
    MGBackupKeeper *k = keepers[b.ident];
    if (k) return k;
    k = keepers[b.ident] = [self new];
    k->_backup = b;
    k->_want = YES;
    k->_mark = b.mark;
    [k forgetSending];
    [k recall];
    return k;
}
- (void)forgetSending {
    _going = [NSMutableArray array];
    for (NSUInteger i = 0; i < _backup.places.count; i++) [_going addObject:[NSMutableSet set]];
    _says = [NSMutableIndexSet indexSet];
    _short = [NSMutableIndexSet indexSet];
    _heavy = [NSMutableSet set];
    _problems = [NSMutableDictionary dictionary];
}
/// What was copied before the program ended may not have been sent then, so it is asked about again.
- (void)recall {
    MGBackup *b = _backup;
    if (!b.isSaved || !b.last) return;
    NSString *mark = b.mark;
    dispatch_async(line, ^{ @autoreleasepool {
        NSMutableArray<NSArray<NSString *> *> *late = [NSMutableArray array];
        for (MGBackupPlace *p in b.places) {
            NSMutableArray<NSString *> *paths = [NSMutableArray array];
            if ([MGClouds does:p.service speakIn:p.root] && p.isThere)
                [p.record.all enumerateKeysAndObjectsUsingBlock:^(NSString *key, MGWebEntry *e, BOOL *stop) {
                    NSString *path = [p.folder stringByAppendingPathComponent:b.isEncrypted ? [key stringByAppendingString:@".mgenc"] : key];
                    if (!access(path.fileSystemRepresentation, F_OK)) [paths addObject:path];
                }];
            [late addObject:paths];
        }
        dispatch_async(dispatch_get_main_queue(), ^{ if ([mark isEqualToString:b.mark] && self->_going.count == late.count) [self follow:late]; });
    } });
}

#pragma mark The clock

static nw_path_monitor_t net;
static BOOL metered;
/// Only once somebody has a backup, so nobody else pays for it.
+ (void)start {
    if (clock_ || !MGBackup.all.count) return;
    begun = Now();
    net = nw_path_monitor_create();
    nw_path_monitor_set_queue(net, dispatch_get_main_queue());
    nw_path_monitor_set_update_handler(net, ^(nw_path_t path) { metered = nw_path_is_expensive(path) || nw_path_is_constrained(path); });
    nw_path_monitor_start(net);
    clock_ = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(clock_, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(Tick / haste * NSEC_PER_SEC)), (uint64_t)(Tick / haste * NSEC_PER_SEC), (uint64_t)(5 / haste * NSEC_PER_SEC));
    dispatch_source_set_event_handler(clock_, ^{ [self tick]; });
    dispatch_resume(clock_);
    [self refresh];
}
+ (void)refresh {
    NSArray<MGBackup *> *all = MGBackup.all;
    for (NSString *ident in keepers.allKeys) {
        MGBackupKeeper *k = keepers[ident];
        if ([all containsObject:k.backup]) continue;
        [k unwatch];
        k->_stop = YES;
        keepers[ident] = nil;
    }
    for (MGBackup *b in all) {
        MGBackupKeeper *k = [self of:b];
        if (![k->_mark isEqualToString:b.mark]) { k->_mark = b.mark; [k forgetSending]; k->_look = nil; k->_results = nil; k->_want = YES; k->_tried = 0; }
        [k watch];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:MGBackupMoved object:nil];
    [self start];
}
+ (void)end {
    ending = YES;
    for (MGBackupKeeper *k in keepers.allValues) [k unwatch];
    if (!busy) return;
    // A small file may be finished. A large one is given up, and nothing of it is seen in the cloud.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(line, ^{ dispatch_semaphore_signal(done); });
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC));
}

/// What speaks against copying by itself.
static NSString *Hindrance(void) {
    if (hindering) return hindering();
    if (metered) return L(@"The connection is metered, the copy waits.");
    NSString *why;
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    NSArray *sources = info ? CFBridgingRelease(IOPSCopyPowerSourcesList(info)) : nil;
    for (id s in sources) {
        NSDictionary *d = (__bridge NSDictionary *)IOPSGetPowerSourceDescription(info, (__bridge CFTypeRef)s);
        if (![d[@"Type"] isEqual:@"InternalBattery"] || ![d[@"Power Source State"] isEqual:@"Battery Power"]) continue;
        double now = [d[@"Current Capacity"] doubleValue], most = [d[@"Max Capacity"] doubleValue];
        if (most > 0 && now / most < 0.2) why = L(@"The battery is low, the copy waits.");
    }
    if (info) CFRelease(info);
    return why;
}

+ (void)tick {
    if (ending) return;
    NSString *why = nil;
    BOOL asked = NO;
    for (MGBackup *b in MGBackup.all) {
        MGBackupKeeper *k = [self of:b];
        if ([k isDue]) { if (!asked) { why = Hindrance(); asked = YES; } [k wait:why]; if (!why) [k goAlone]; }
        else if (k->_waitsFor) [k wait:nil];
        [k remind];
    }
}
- (void)wait:(NSString *)why { if (why == _waitsFor || [why isEqualToString:_waitsFor]) return; _waitsFor = why; [self moved]; }

- (BOOL)isDue {
    MGBackup *b = _backup;
    double now = Now();
    if (!b.seen || b.paused || b.halt || _isCopying || _isChanging || b.when == MGBackupByHand || now - begun < Soon) return NO;
    if (b.isEncrypted && _tried && !b.secret) return NO;                 // somebody has to give the password; that was said already
    if (_tried && now - _tried < (b.failing ? 1800 : 300)) return NO;    // a cloud that is not there is looked for twice an hour
    if (b.failing) return YES;
    if (b.when == MGBackupAfterChanges) return _want || (_touched && now - _touched >= Quiet);
    return !b.last || ![NSCalendar.currentCalendar isDateInToday:b.last];
}

/// Only what the user has to do something about, and never more often than once a day.
- (void)remind {
    MGBackup *b = _backup;
    NSString *text = b.halt ? L(@"The copy waits for your decision.") : b.failing && -b.failing.timeIntervalSinceNow > 3 * Day ? L(@"Nothing could be copied for three days.") : nil;
    if (!text || !telling || b.paused || (b.told && -b.told.timeIntervalSinceNow < Day)) return;
    b.told = NSDate.date;
    [b save];
    telling(b, text);
}

#pragma mark Watching

static void Changed(ConstFSEventStreamRef s, void *info, size_t count, void *paths, const FSEventStreamEventFlags *flags, const FSEventStreamEventId *ids) { [(__bridge MGBackupKeeper *)info changed]; }
- (void)changed { _touched = Now(); }

- (void)unwatch {
    if (!_stream) return;
    FSEventStreamStop(_stream);
    FSEventStreamInvalidate(_stream);
    FSEventStreamRelease(_stream);
    _stream = NULL;
    _watched = nil;
}
- (void)watch {
    BOOL want = _backup.when == MGBackupAfterChanges && !_backup.paused;
    if (want && [_watched isEqual:_backup.sources]) return;
    [self unwatch];
    if (!want) return;
    _want = YES;
    FSEventStreamContext context = { .info = (__bridge void *)self };
    // Folders that are made later belong to it as well. The system collects what happens for five seconds, so watching costs nothing.
    _stream = FSEventStreamCreate(NULL, Changed, &context, (__bridge CFArrayRef)_backup.sources, kFSEventStreamEventIdSinceNow, 5, kFSEventStreamCreateFlagWatchRoot);
    if (!_stream) return;
    FSEventStreamSetDispatchQueue(_stream, dispatch_get_main_queue());
    FSEventStreamStart(_stream);
    _watched = _backup.sources;
}

#pragma mark Looking and copying

- (void)moved { [NSNotificationCenter.defaultCenter postNotificationName:MGBackupMoved object:self]; }

- (void)look:(BOOL)deep then:(void (^)(MGBackupLook *))then {
    MGBackup *b = _backup;
    _isLooking = YES;
    [self moved];
    dispatch_async(line, ^{ @autoreleasepool {
        MGBackupLook *look = [MGBackupLook at:b deep:deep cancelled:^BOOL { return self->_stop || ending; }];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_isLooking = NO;
            if (look && [look.mark isEqualToString:b.mark]) self->_look = look;
            [self moved];
            if (then) then(look);
        });
    } });
}

/// Why somebody has to look before the copy goes on.
static NSString *HaltFor(MGBackupLook *look) {
    if (look.alarm) return look.alarm;
    if (look.foreign.count) return MGBackupForeignText(look.backup.places[look.foreign.firstIndex]);
    if (look.emptied.count) return [NSString stringWithFormat:L(@"The copy is no longer in %@. Check whether its program is signed in."), look.backup.places[look.emptied.firstIndex].title];
    return nil;
}
static BOOL Plain(MGBackupFile *f, NSUInteger i) { return f->path && !f->onlyThere && !f->secret && MGBackupGoes(f->states[i]); }

- (void)goAlone {
    _tried = Now();
    MGBackup *b = _backup;
    if (b.isEncrypted && !b.secret) { [self moved]; return; }
    [self run:^NSArray<MGBackupResult *> *(MGJob *job, NSString **halt) {
        // Everybody else comes first.
        setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_THROTTLE);
        MGBackupLook *look = [MGBackupLook at:b deep:NO cancelled:^BOOL { return self->_stop || ending; }];
        NSArray *results;
        if (look) {
            *halt = HaltFor(look);
            dispatch_async(dispatch_get_main_queue(), ^{ self->_look = look; });
            if (!*halt) results = [MGBackupRun copy:look.files of:b goes:^BOOL(MGBackupFile *f, NSUInteger i) { return Plain(f, i); } last:^BOOL { return self->_stop || ending || b.paused; } job:job];
        }
        setiopolicy_np(IOPOL_TYPE_DISK, IOPOL_SCOPE_THREAD, IOPOL_DEFAULT);
        return results;
    } job:[MGJob new] then:nil];
}

- (void)copyNow:(void (^)(BOOL))then {
    MGBackup *b = _backup;
    if (!b.seen || _isChanging || (b.isEncrypted && !b.secret)) { if (then) then(NO); return; }
    [self look:NO then:^(MGBackupLook *look) {
        NSString *halt = look ? HaltFor(look) : nil;
        if (halt) { b.halt = halt; [b save]; [self moved]; }
        if (!look || halt) { if (then) then(NO); return; }
        [self copy:nil goes:nil away:nil then:nil];
        if (then) then(YES);
    }];
}

- (void)copy:(NSArray<MGBackupFile *> *)files goes:(BOOL (^)(MGBackupFile *, NSUInteger))goes away:(NSArray<MGBackupFile *> *)away then:(void (^)(NSArray<MGBackupResult *> *))then {
    MGBackup *b = _backup;
    NSUInteger places = b.places.count;
    NSString *mark = _look.mark;   // what the files were compared with
    BOOL (^takes)(MGBackupFile *, NSUInteger) = goes ?: ^BOOL(MGBackupFile *f, NSUInteger i) { return Plain(f, i); };
    NSArray<MGBackupFile *> *chosen = [files ?: _look.files filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGBackupFile *f, id x) {
        for (NSUInteger i = 0; i < places; i++) if (takes(f, i)) return YES;
        return NO;
    }]];
    MGJob *job = [MGJob new];
    job.area = @"cloud";
    job.title = [NSString stringWithFormat:L(@"Backup “%@”"), b.name];
    job.symbol = @"checkmark.shield";
    _isQueued = queueing && (chosen.count || away.count);
    if (_isQueued) queueing(job);
    [self run:^NSArray<MGBackupResult *> *(MGJob *j, NSString **halt) {
        if (mark && ![mark isEqualToString:b.mark]) return nil;
        // Of files that are only in a cloud the content is fetched, when the user has chosen them.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_ON);
        NSArray<MGBackupResult *> *moved = away.count ? [MGBackupRun putAway:away of:b job:j] : nil;
        NSArray<MGBackupResult *> *results = [MGBackupRun copy:chosen of:b goes:takes last:^BOOL { return self->_stop || ending; } job:j];
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_DEFAULT);
        for (MGBackupResult *r in moved) for (NSString *key in r.failed) [j report:MGError([NSString stringWithFormat:@"%@: %@", key.lastPathComponent, r.failed[key]])];
        return results;
    } job:job then:then];
}

- (void)run:(NSArray<MGBackupResult *> *(^)(MGJob *job, NSString **halt))work job:(MGJob *)job then:(void (^)(NSArray<MGBackupResult *> *))then {
    MGBackup *b = _backup;
    _isCopying = YES;
    _job = job;
    _waitsFor = nil;
    _tried = Now();
    double touched = _touched;
    busy++;
    [self moved];
    dispatch_async(line, ^{ @autoreleasepool {
        NSString *halt;
        NSArray<MGBackupResult *> *results = work(job, &halt);
        BOOL whole = results && job.state != MGJobCancelled && !ending && !self->_stop, fine = whole;
        NSUInteger copied = 0;
        for (MGBackupResult *r in results) {
            copied = MAX(copied, r.copied);
            fine &= !r.stopped && !r.failed.count;
            if (r.stopped) [job report:MGError(r.stopped)];
            for (NSString *key in r.failed) [job report:MGError([NSString stringWithFormat:@"%@: %@", key.lastPathComponent, r.failed[key]])];
        }
        [job endWithDetail:[NSString stringWithFormat:L(@"Done (%@)"), [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(copied)]]];
        MGBackupLook *after = whole ? [MGBackupLook at:b deep:NO cancelled:^BOOL { return self->_stop || ending; }] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            busy--;
            self->_isCopying = NO;
            self->_job = nil;
            if (after) self->_look = after;
            if (results) self->_results = results;
            if (results && whole) [self->_short removeAllIndexes]; else [self->_short addIndexesInRange:NSMakeRange(0, b.places.count)];
            if (halt) b.halt = halt;
            if (fine) { b.last = NSDate.date; b.failing = nil; b.halt = nil; self->_want = NO; if (self->_touched == touched) self->_touched = 0; }
            else if (whole && !b.failing) b.failing = NSDate.date;
            if (b.isSaved) [b save];
            NSMutableArray<NSArray<NSString *> *> *sent = [NSMutableArray array];
            for (MGBackupResult *r in results) [sent addObject:r.sent];
            [self follow:sent];
            [self moved];
            if (then) then(results);
        });
    } });
}

- (void)pause:(BOOL)on {
    _backup.paused = on;
    if (on) [_job cancel];
    [_backup save];
    [self watch];
    [self moved];
}

- (void)encryptWith:(NSString *)password keep:(BOOL)keep then:(void (^)(NSError *))then {
    MGBackup *b = _backup;
    _isChanging = YES;
    dispatch_async(line, ^{ @autoreleasepool {
        NSError *e;
        BOOL good = [b encryptWith:password keep:keep error:&e];
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_isChanging = NO;
            then(good ? nil : e ?: MGError(L(@"The encrypted file could not be opened again.")));
        });
    } });
}

#pragma mark Sending

/// Asks the programs of the clouds after 5, 15 and 60 seconds, and then every five minutes.
- (void)follow:(NSArray<NSArray<NSString *> *> *)paths {
    BOOL any = NO;
    for (NSUInteger i = 0; i < paths.count && i < _going.count; i++) {
        MGBackupPlace *p = _backup.places[i];
        if (paths[i].count && [MGClouds does:p.service speakIn:p.root]) { [_going[i] addObjectsFromArray:paths[i]]; any = YES; }
    }
    if (!any) return;
    [self ask:++_asked after:0];
}
- (void)ask:(int)turn after:(int)times {
    static const double waits[] = { 5, 10, 45, 300 };
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(waits[MIN(times, 3)] / haste * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (turn != self->_asked || self->_stop || ending) return;
        MGBackup *b = self->_backup;
        NSArray<NSSet<NSString *> *> *going = [[NSArray alloc] initWithArray:self->_going copyItems:YES];
        NSSet<NSString *> *heavy = [self->_heavy copy];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ @autoreleasepool {
            NSMutableArray<NSSet *> *done = [NSMutableArray array];
            NSMutableIndexSet *says = [NSMutableIndexSet indexSet], *gone = [NSMutableIndexSet indexSet];
            NSMutableSet<NSString *> *stays = [NSMutableSet set], *light = [NSMutableSet set];
            for (NSString *path in heavy) if ([MGBackupRun letGo:path] || access(path.fileSystemRepresentation, F_OK)) [light addObject:path];
            NSMutableDictionary<NSNumber *, NSString *> *problems = [NSMutableDictionary dictionary];
            for (NSUInteger i = 0; i < going.count; i++) {
                NSMutableSet *sent = [NSMutableSet set];
                MGBackupPlace *p = b.places[i];
                BOOL lets = b.onlyThere && [MGBackupRun canLetGo:p.root];
                for (NSString *path in going[i]) @autoreleasepool {
                    NSError *e;
                    // Somebody took it away before it was sent, or the whole cloud is away for a moment.
                    if (access(path.fileSystemRepresentation, F_OK)) { if (p.isThere) { [sent addObject:path]; [gone addIndex:i]; } continue; }
                    MGBackupSending s = [MGBackupRun sendingOf:path error:&e];
                    if (s != MGBackupSendingUnknown) [says addIndex:i];
                    if (s == MGBackupSendingFailed) problems[@(i)] = e.localizedDescription ?: @"";
                    if (s == MGBackupSendingDone) { [sent addObject:path]; if (lets && ![MGBackupRun letGo:path]) [stays addObject:path]; }
                }
                [done addObject:sent];
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (self->_going.count != done.count) return;
                NSUInteger left = 0;
                for (NSUInteger i = 0; i < done.count; i++) { [self->_going[i] minusSet:done[i]]; if ([says containsIndex:i]) left += self->_going[i].count; }
                [self->_says addIndexes:says];
                [self->_short addIndexes:gone];
                [self->_heavy minusSet:light];
                [self->_heavy unionSet:stays];
                self->_problems = problems;
                [self moved];
                if ((left || (self->_heavy.count && times < 20)) && turn == self->_asked) [self ask:turn after:times + 1];
            });
        } });
    });
}
- (NSUInteger)sendingIn:(NSUInteger)i { return i < _going.count && [_says containsIndex:i] ? _going[i].count : 0; }
- (NSUInteger)sending { NSUInteger n = 0; for (NSUInteger i = 0; i < _going.count; i++) n += [self sendingIn:i]; return n; }

#pragma mark In words

- (NSString *)sign {
    MGBackup *b = _backup;
    if (b.halt || b.failing || !b.seen || (b.isEncrypted && _tried && !_isCopying && !b.secret)) return @"!";
    for (NSUInteger i = 0; i < b.places.count; i++) { MGBackupStand s = [self standIn:i]; if (s == MGBackupStandFailed || s == MGBackupStandEmptied) return @"!"; }
    if (_isCopying) return _job.totalFiles > _job.doneFiles ? [NSString stringWithFormat:@"↑ %@", MGFormatCount(_job.totalFiles - _job.doneFiles)] : @"↑";
    return self.sending ? [NSString stringWithFormat:@"↑ %@", MGFormatCount(self.sending)] : nil;
}

/// Not there as it is here, also when somebody has to say first what to do with it. What the user leaves as it is there is no lack.
static BOOL Lacks(MGBackupFile *f, NSUInteger i) {
    MGBackupState s = f->states[i];
    return f->path && (MGBackupGoes(s) || s == MGBackupOdd || s == MGBackupOther || s == MGBackupRefused);
}
/// Files that belong there are not there, whatever its program says about the others.
- (BOOL)lacks:(NSUInteger)i {
    if (_isCopying) return NO;
    if ([_short containsIndex:i]) return YES;
    for (MGBackupFile *f in _look.files) if (Lacks(f, i)) return YES;
    return NO;
}

- (MGBackupStand)standIn:(NSUInteger)i {
    MGBackupResult *r = i < _results.count ? _results[i] : nil;
    if ([_look.away containsIndex:i]) return MGBackupStandWaits;
    if ([_look.emptied containsIndex:i]) return MGBackupStandEmptied;
    if ([_look.foreign containsIndex:i]) return MGBackupStandWaits;
    // The cloud is back, and the next copy goes there.
    if (!r.failed.count && [r.stopped isEqualToString:[NSString stringWithFormat:L(@"The folder of %@ is not there, the copy waits."), _backup.places[i].title]]) return MGBackupStandWaits;
    if (r.failed.count || r.stopped || _problems[@(i)]) return MGBackupStandFailed;
    if (_isCopying) return MGBackupStandSending;
    if ((_backup.last || r.copied) && [self lacks:i]) return MGBackupStandWaits;
    if ([self sendingIn:i]) return MGBackupStandSending;
    if (!_look) return MGBackupStandUnknown;   // nobody has seen since the start whether every file is there
    if ([_says containsIndex:i]) return MGBackupStandSent;
    return _backup.last || r.copied ? MGBackupStandCopied : MGBackupStandUnknown;
}

- (NSString *)wordsIn:(NSUInteger)i more:(NSString **)more {
    MGBackupPlace *p = _backup.places[i];
    MGBackupResult *r = i < _results.count ? _results[i] : nil;
    switch ([self standIn:i]) {
        case MGBackupStandWaits:
            if ([_look.foreign containsIndex:i]) { *more = MGBackupForeignText(p); return L(@"waits"); }
            if (![_look.away containsIndex:i] && !r.stopped) {
                NSUInteger n = 0;
                if (![_short containsIndex:i]) for (MGBackupFile *f in _look.files) n += Lacks(f, i);
                *more = _backup.halt ?: _waitsFor ?: n ? [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(n)] : L(@"Stopped. You can finish it later.");
                return L(@"waits");
            }
            *more = [NSString stringWithFormat:L(@"The folder of %@ is not there, the copy waits."), p.title]; return L(@"waits");
        case MGBackupStandEmptied: *more = [NSString stringWithFormat:L(@"The copy is no longer in %@. Check whether its program is signed in."), p.title]; return L(@"The copy waits for your decision.");
        case MGBackupStandFailed: *more = _problems[@(i)] ?: r.stopped ?: r.failed.count ? [NSString stringWithFormat:@"%@: %@", r.failed.allKeys.firstObject.lastPathComponent, r.failed.allValues.firstObject] : @""; return L(@"not copied");
        case MGBackupStandSending:
            if (_isCopying) { *more = @""; return L(@"Copying…"); }
            *more = [NSString stringWithFormat:L(@"Copied to its folder. The program of %@ sends it."), p.title]; return [NSString stringWithFormat:L(@"sending: %@ left"), MGFormatCount([self sendingIn:i])];
        case MGBackupStandSent: *more = [NSString stringWithFormat:L(@"%@ has confirmed it."), p.title]; return L(@"sent");
        case MGBackupStandCopied: *more = L(@"This program does not tell others whether it has sent the files. Look at its icon."); return L(@"copied|files");
        case MGBackupStandUnknown:
            if (_backup.last || r.copied) { *more = @""; return L(@"The clouds were not checked."); }
            *more = L(@"The first copy begins in the preview."); return L(@"not copied yet");
    }
}
@end
