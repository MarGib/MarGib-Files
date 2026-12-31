#import "MGWebKeeper.h"
#import "MGFileOps.h"
#import "MGGit.h"
#import "MGLocalization.h"
#import "MGServer.h"
#import "MGTransfer.h"
#import <CoreServices/CoreServices.h>
#import <sys/stat.h>

NSNotificationName const MGWebMoved = @"MGWebMoved";
NSNotificationName const MGWebArrived = @"MGWebArrived";

enum { Many = 20, Largest = 100 << 20 };
static const double Quiet = 0.6;

/// What Git was doing in the folder.
@interface MGWebBranch : NSObject { @public NSString *head; MGUnfinished unfinished; int64_t stash; BOOL locked; }
@end
@implementation MGWebBranch
+ (instancetype)in:(MGGitPlace *)place {
    if (!place) return nil;
    MGWebBranch *b = [self new];
    struct stat st;
    b->head = [place head:NULL] ?: @"";
    b->unfinished = place.unfinished;
    b->stash = stat([place.common stringByAppendingPathComponent:@"logs/refs/stash"].fileSystemRepresentation, &st) ? 0 : st.st_size;
    b->locked = !stat([place.own stringByAppendingPathComponent:@"index.lock"].fileSystemRepresentation, &st);
    return b;
}
@end

@interface MGWebKeeper ()
- (void)changed:(NSArray<NSString *> *)paths;
@end

static void Changed(ConstFSEventStreamRef s, void *info, size_t count, void *paths, const FSEventStreamEventFlags *flags, const FSEventStreamEventId *ids) {
    enum { All = kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagRootChanged | kFSEventStreamEventFlagEventIdsWrapped };
    NSMutableArray<NSString *> *some = [NSMutableArray array];
    for (size_t i = 0; i < count; i++) {
        if (flags[i] & All) { some = nil; break; }
        NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:((char **)paths)[i] length:strlen(((char **)paths)[i])];
        if (path) [some addObject:path];
    }
    [(__bridge MGWebKeeper *)info changed:some];
}

@implementation MGWebKeeper {
    dispatch_queue_t _queue;      // looks and decides
    FSEventStreamRef _stream;
    NSString *_root;              // of the stream, without links
    NSDictionary<NSString *, NSString *> *_signs;
    BOOL _stop;
    MGJob *_job;
    void (^_finishing)(void), (^_finished)(void);   // the second one counts once the files are on their way

    // For the queue only
    MGWebTree *_here, *_there;
    NSMutableSet<NSString *> *_dirty;
    BOOL _all, _planned, _going;
    MGWebBranch *_branch;
    NSMutableDictionary<NSString *, NSArray *> *_fresh;   // size, date and when that was read
    NSMutableDictionary<NSString *, NSArray *> *_stays;   // files that wait for the user: the reason, and size and date for which it counts
    NSUInteger _tries;
    MGWebPause _why;
    NSSet<NSString *> *_agreed;   // the user has seen these, so they need not be few
}

static NSMutableDictionary<NSString *, MGWebKeeper *> *keepers;
+ (instancetype)of:(MGWeb *)web {
    if (!web) return nil;
    if (!keepers) keepers = [NSMutableDictionary dictionary];
    MGWebKeeper *k = keepers[web.place];
    if (k) return k;
    k = keepers[web.place] = [self new];
    k->_web = web;
    k->_queue = dispatch_queue_create("site", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    k->_dirty = [NSMutableSet set];
    k->_fresh = [NSMutableDictionary dictionary];
    k->_stays = [NSMutableDictionary dictionary];
    k->_all = YES;
    k->_atOnce = web.atOnce;
    if (web.atOnce) k->_why = k->_pause = MGWebPauseSince;
    return k;
}
+ (NSArray<MGWebKeeper *> *)all { return keepers.allValues ?: @[]; }
+ (void)start { for (MGWeb *w in MGWeb.all) if (w.atOnce) [[self of:w] refresh]; }
+ (void)awake { for (MGWebKeeper *k in self.all) if (k->_stream) [k changed:nil]; }

- (void)tell { [NSNotificationCenter.defaultCenter postNotificationName:MGWebMoved object:self]; }

#pragma mark Looking

- (void)refresh {
    if (!_stream) {
        char *real = realpath(_web.here.fileSystemRepresentation, NULL);
        _root = real ? [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)] : _web.here;
        free(real);
        FSEventStreamContext context = { .info = (__bridge void *)self };
        _stream = FSEventStreamCreate(NULL, Changed, &context, (__bridge CFArrayRef)@[_root], kFSEventStreamEventIdSinceNow, 0.05, kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot);
        if (_stream) { FSEventStreamSetDispatchQueue(_stream, dispatch_get_main_queue()); FSEventStreamStart(_stream); }
        [self changed:nil];
    } else if (!_look) [self changed:nil];
}

/// The folder came back under its name: the stream knows only the one that it began with.
- (void)rewatch {
    if (!_stream) return;
    FSEventStreamStop(_stream);
    FSEventStreamInvalidate(_stream);
    FSEventStreamRelease(_stream);
    _stream = NULL;
}

- (void)changed:(NSArray<NSString *> *)paths {
    NSMutableArray<NSString *> *some = paths ? [NSMutableArray array] : nil;
    for (NSString *p in paths) {
        if (p.length <= _root.length + 1 || ![p hasPrefix:_root]) { if ([p isEqualToString:_root]) continue; some = nil; break; }
        [some addObject:[p substringFromIndex:_root.length + 1]];
    }
    dispatch_async(_queue, ^{
        if (some) [self->_dirty addObjectsFromArray:some]; else self->_all = YES;
        [self plan:0.1];
    });
}

- (void)plan:(double)seconds {   // on the queue
    if (_planned) return;
    _planned = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), _queue, ^{ self->_planned = NO; [self examine]; });
}

/// Priority of signs, for folders with several of them.
static int Weight(NSString *sign) { return [sign isEqualToString:@"!"] ? 3 : [sign isEqualToString:@"↑"] ? 2 : 1; }

/// On the queue: what is there now, and what follows from it.
- (void)examine {
    MGWeb *web = _web;
    if (!_there) _there = [MGWebTree noted:web];
    struct stat st;
    BOOL gone = stat(web.here.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode);
    if (_all || gone || !_here) {
        MGWebTree *tree = [MGWebTree here:web cancelled:nil error:nil];
        if (!tree) {
            // Nothing is known of this Mac, and so nothing of what would have to go anywhere.
            [_dirty removeAllObjects];
            _here = nil;
            _all = YES;
            _why = MGWebPauseFolder;
            [self publish:nil];
            // It may come back, for example with its disk.
            [self plan:5];
            return;
        }
        BOOL back = _why == MGWebPauseFolder;
        _here = tree;
        _all = NO;
        if (back) {
            _why = MGWebPauseSince;
            dispatch_async(dispatch_get_main_queue(), ^{ [self rewatch]; [self refresh]; });
        }
    } else {
        // Two spellings of one path would be asked twice; that is all.
        [_here lookAt:_dirty.allObjects of:web];
        if (!_here.files.count && web.record.count) { _all = YES; [self plan:0.1]; [_dirty removeAllObjects]; return; }
    }
    [_dirty removeAllObjects];
    MGWebLook *look = [MGWebLook at:web here:_here there:_there];
    if (!_branch) _branch = [MGWebBranch in:[MGGitPlace find:web.here]];
    if (web.atOnce) [self decide:look];
    [self publish:look];
}

- (void)publish:(MGWebLook *)look {
    NSMutableDictionary<NSString *, NSString *> *signs = [NSMutableDictionary dictionary], *held = [NSMutableDictionary dictionary];
    NSUInteger up = 0, down = 0, odd = 0;
    for (MGWebFile *f in look.files) {
        MGWebGroup g = MGWebGroupOf(f->state);
        if (g == MGWebGroupSend && f->state <= MGWebDeleted) up++; else if (g == MGWebGroupNewer) down++; else if (g != MGWebGroupOnlyThere && f->state != MGWebLink) odd++;
        NSString *sign = MGWebSign(f->state);
        if (_stays[f->path]) { held[f->path] = _stays[f->path][0]; sign = @"!"; }
        if (sign) for (NSString *p = f->path; p.length; p = p.stringByDeletingLastPathComponent) {
            NSString *old = signs[p];
            if (old && Weight(old) >= Weight(sign)) break;
            signs[p] = sign;
        }
    }
    MGWebPause why = _why;
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_look = look ?: self->_look;
        if (look) { self->_signs = signs; self->_up = up; self->_down = down; self->_odd = odd; self->_held = held; }
        self->_pause = self->_atOnce ? why : MGWebGoes;
        [self tell];
        if (self->_finished && (self->_pause || (!self->_isSending && !self.waiting))) { void (^f)(void) = self->_finished; self->_finished = nil; f(); }
    });
}

- (NSString *)signOf:(NSString *)relative { return _signs[[MGWebRecord keyOf:relative]]; }

- (void)saw:(NSArray<MGItem *> *)items in:(NSString *)relative {
    if (!_web.server.exactDates) return;   // its lists are not as exact as what was noted
    NSArray *all = [items copy];
    dispatch_async(_queue, ^{
        if (!self->_there) self->_there = [MGWebTree noted:self->_web];
        [self->_there saw:all in:relative of:self->_web];
        [self plan:0.05];
    });
}

- (void)did:(NSArray<MGWebTask *> *)tasks {
    dispatch_async(_queue, ^{ [self learn:tasks]; self->_all = YES; [self plan:0]; });
}

/// On the queue: how files are on the server after somebody has worked on them.
- (void)learn:(NSArray<MGWebTask *> *)tasks {
    if (!_there) _there = [MGWebTree noted:_web];
    for (MGWebTask *t in tasks) if (t->done) {
        MGWebEntry *e = [_web.record at:t->file->path];
        MGWebSide *s = nil;
        if (e && t->file->there) { s = [MGWebSide new]; s->name = e->name ?: t->file->path; s->size = e->thereSize; s->time = e->thereTime; s->mode = e->mode; }
        _there.files[t->file->path] = s;
        _stays[t->file->path] = nil;
    }
}

- (void)compare:(BOOL)ask then:(void (^)(NSError *))then {
    if (_isComparing) { if (then) then(nil); return; }
    _isComparing = YES;
    _stop = NO;
    _seen = 0;
    [self refresh];
    [self tell];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __block NSError *e;
        __block MGWebTree *there;
        BOOL (^stop)(void) = ^BOOL { return self->_stop; };
        void (^work)(void) = ^{
            if ([MGWebSend recover:self->_web error:&e])
                there = [MGWebTree there:self->_web seen:^(NSUInteger n) { dispatch_async(dispatch_get_main_queue(), ^{ self->_seen = n; [self tell]; }); } cancelled:stop error:&e];
        };
        if (ask) { [self->_web.server allow]; work(); } else [MGServer quietly:work];
        dispatch_async(self->_queue, ^{
            if (there) { self->_there = there; self->_all = YES; [self->_stays removeAllObjects]; }
            [self examine];
            MGWebTree *here = self->_here;
            dispatch_async(dispatch_get_main_queue(), ^{   // after what `examine` publishes
                self->_isComparing = NO;
                if (there && here) { self->_compared = [NSDate date]; if (!self->_web.compared) { self->_web.compared = YES; if (self->_web.isSaved) [self->_web save]; } }
                NSError *problem = there && here ? nil : e;
                if (there && !here) [MGWebTree here:self->_web cancelled:nil error:&problem];
                [self tell];
                if (then) then(problem);
            });
        });
    });
}
- (void)stopComparing { _stop = YES; }

- (void)lookAt:(NSArray<NSString *> *)paths then:(void (^)(NSArray<MGWebFile *> *, NSError *))then {
    MGWeb *web = _web;
    [self refresh];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<NSString *> *keys = [NSMutableArray array], *folders = [NSMutableArray array], *files = [NSMutableArray array];
        for (NSString *p in paths) [keys addObject:[MGWebRecord keyOf:p]];
        MGWebTree *here = [MGWebTree new];
        [here lookAt:paths of:web];
        __block NSError *e;
        MGServer *server = web.server;
        [server allow];
        [server many:paths.count do:^(NSUInteger i) {
            NSError *problem;
            MGWebEntry *known = [web.record at:keys[i]];
            MGItem *it = [server itemAt:[web insideOf:(known ? known->name : nil) ?: paths[i]] error:&problem];
            @synchronized (files) {
                // FTP has one answer for a folder that is not there and for one that nobody may see. Sending finds out which.
                if (problem && (server.exactDates || MGIsLost(problem) || MGIsCancelled(problem) || [MGServer needsUser:problem])) e = problem;
                else if (it && it->isFolder && !(it->attributes & MGAttrLink)) [folders addObject:paths[i]];
                else if (it) [files addObject:(known ? known->name : nil) ?: paths[i]];
            }
        }];
        MGWebTree *there = e || !folders.count ? nil : [MGWebTree there:web in:folders seen:nil cancelled:nil error:&e];
        NSDictionary<NSString *, id> *single = e ? nil : !files.count ? @{} : [MGWebTree now:files of:web error:&e];
        if (!e && there.closed.count) e = there.closed.allValues.firstObject;
        if (e || !single) { dispatch_async(dispatch_get_main_queue(), ^{ then(nil, e); }); return; }
        dispatch_async(self->_queue, ^{
            if (!self->_there) self->_there = [MGWebTree noted:web];
            for (NSString *k in keys) [self->_there forget:k];
            [self->_there.files addEntriesFromDictionary:there.files ?: @{}];
            for (NSString *name in single) if (single[name] != NSNull.null) self->_there.files[[MGWebRecord keyOf:name]] = single[name];
            [self->_dirty addObjectsFromArray:paths];
            [self examine];
            NSDictionary<NSString *, MGWebSide *> *now = [self->_there.files copy];
            dispatch_async(dispatch_get_main_queue(), ^{   // after what `examine` publishes
                NSMutableDictionary<NSString *, MGWebFile *> *all = [NSMutableDictionary dictionary];
                BOOL (^ours)(NSString *) = ^BOOL(NSString *path) {
                    for (NSString *k in keys) if (!k.length || [path isEqualToString:k] || ([path hasPrefix:k] && [path characterAtIndex:k.length] == '/')) return YES;
                    return NO;
                };
                for (MGWebFile *f in self->_look.files) if (ours(f->path)) all[f->path] = f;
                for (NSString *path in here.files) {
                    if (all[path] || !now[path]) continue;
                    MGWebFile *f = all[path] = [MGWebFile new];
                    f->path = path;
                    f->here = here.files[path];
                    f->there = now[path];
                    f->entry = [web.record at:path];
                }
                then([all.allValues sortedArrayUsingComparator:^(MGWebFile *a, MGWebFile *b) { return [a->path compare:b->path options:NSCaseInsensitiveSearch | NSNumericSearch]; }], nil);
            });
        });
    });
}

#pragma mark At once

- (NSString *)refusal {
    if ([MGFileOps isFar:_web.here]) return L(@"The folder of the website is on a server or in a cloud, where the system does not tell about changes. “Compare and Send” works.");
    if (!_web.compared) return L(@"Compare both sides once before changes are sent at once.");
    for (MGWebFile *f in _look.files) if (f->state == MGWebDiffers || f->state == MGWebUnchecked) return L(@"First decide about the files that differ. Then changes can be sent at once.");
    return nil;
}

- (void)setAtOnce:(BOOL)on {
    if (on && self.refusal) return;
    _atOnce = _web.atOnce = on;
    if (_web.isSaved) [_web save];
    if (!on) [_job cancel];
    _pause = MGWebGoes;
    [self refresh];
    dispatch_async(_queue, ^{
        self->_why = MGWebGoes;
        self->_branch = [MGWebBranch in:[MGGitPlace find:self->_web.here]];
        self->_agreed = nil;
        self->_tries = 0;
        [self->_stays removeAllObjects];
        // What waited until now has not been seen by anybody.
        if (on) for (MGWebFile *f in [MGWebLook at:self->_web here:self->_here ?: [MGWebTree new] there:self->_there].files) if (f->state == MGWebToSend || f->state == MGWebNew) { self->_why = MGWebPauseSince; break; }
        self->_all = YES;
        [self plan:0];
    });
    [self tell];
}

- (NSUInteger)waiting {
    NSUInteger n = 0;
    for (MGWebFile *f in _look.files) if ((f->state == MGWebToSend || f->state == MGWebNew) && !_held[f->path]) n++;
    return n;
}

/// Why a single file does not go by itself; nil when it does. Reads the file.
static NSString *Doubt(MGWebFile *f, NSString *path) {
    static NSSet<NSString *> *pages;
    if (!pages) pages = [NSSet setWithArray:@[@"html", @"htm", @"php", @"css", @"js", @"mjs"]];
    NSString *ending = path.pathExtension.lowercaseString;
    if (!f->here->size && [pages containsObject:ending]) return L(@"The file is empty now");
    if (f->here->size > Largest) return L(@"A large file is not sent by itself");
    if (f->here->size > 8 << 20) return nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    const char *at = data.bytes, *end = at + data.length;
    for (const char *p = at; p < end && (p = memmem(p, end - p, "<<<<<<<", 7)); p++) if ((p == at || p[-1] == '\n') && !memchr(at, 0, MIN(data.length, 8000u))) return L(@"Signs of an unfinished Git conflict are in it");
    return nil;
}

- (void)wait:(MGWebPause)why before:(NSString *)before now:(NSString *)now {   // on the queue
    _why = why;
    dispatch_async(dispatch_get_main_queue(), ^{ self->_before = before; self->_now = now; });
}

/// On the queue: which files go now.
- (void)decide:(MGWebLook *)look {
    if (_why == MGWebPauseLeft && !_web.server.isLeft && _web.server.isConnected) _why = MGWebGoes;
    double now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9;
    NSMutableArray<MGWebFile *> *wait = [NSMutableArray array], *ready = [NSMutableArray array];
    for (MGWebFile *f in look.files) {
        if (f->state != MGWebToSend && f->state != MGWebNew) continue;
        NSArray *stay = _stays[f->path];
        if (stay && [stay[1] longLongValue] == f->here->size && [stay[2] longLongValue] == f->here->time) continue;
        _stays[f->path] = nil;
        [wait addObject:f];
    }
    if (!wait.count) {
        // Another branch without a change in this folder is no news.
        [_fresh removeAllObjects];
        _agreed = nil;
        if (_why == MGWebPauseMany || _why == MGWebPauseBranch || _why == MGWebPauseStash || _why == MGWebPauseJoining || _why == MGWebPauseSince) _why = MGWebGoes;
        MGWebBranch *b = [MGWebBranch in:[MGGitPlace find:_web.here]];
        if (!b || !b->locked) _branch = b;
        return;
    }
    if (_why || _going) return;
    if (_web.server.isLeft) { [self wait:MGWebPauseLeft before:nil now:nil]; return; }

    MGWebBranch *b = [MGWebBranch in:[MGGitPlace find:_web.here]], *a = _branch;
    if (b && b->locked) { [self plan:0.5]; return; }   // Git is at work
    if (b) {
        if (b->unfinished && !_agreed) { [self wait:MGWebPauseJoining before:nil now:b->head]; return; }
        if (a && ![a->head isEqualToString:b->head]) { [self wait:MGWebPauseBranch before:a->head now:b->head]; return; }
        if (a && a->stash != b->stash) { [self wait:MGWebPauseStash before:nil now:nil]; return; }
    }
    NSUInteger news = 0;
    for (MGWebFile *f in wait) if (![_agreed containsObject:f->path]) news++;
    if (news > Many) { [self wait:MGWebPauseMany before:nil now:nil]; return; }

    double next = 0;
    for (MGWebFile *f in wait) {
        NSArray *old = _fresh[f->path];
        BOOL same = old && [old[0] longLongValue] == f->here->size && [old[1] longLongValue] == f->here->time;
        if (!same) _fresh[f->path] = old = @[@(f->here->size), @(f->here->time), @(now)];
        double left = [old[2] doubleValue] + Quiet - now;
        if (left > 0) { next = next ? MIN(next, left) : left; continue; }
        // The second look at it, now that it has been quiet.
        NSString *path = [_web hereOf:f->here->name];
        MGWebSide *is = [MGWebTree fileAt:path];
        if (!is || is->size != f->here->size || is->time != f->here->time) { [_dirty addObject:f->here->name]; next = next ? MIN(next, 0.1) : 0.1; continue; }
        NSString *doubt = [_agreed containsObject:f->path] ? nil : Doubt(f, path);
        if (doubt) { [self hold:f because:doubt]; continue; }
        [ready addObject:f];
    }
    if (next) [self plan:next];
    if (ready.count) [self go:ready];
}

- (void)hold:(MGWebFile *)f because:(NSString *)reason { _stays[f->path] = @[reason, @(f->here->size), @(f->here->time)]; }

- (void)go:(NSArray<MGWebFile *> *)files {   // on the queue
    _going = YES;
    NSMutableArray<MGWebTask *> *tasks = [NSMutableArray array];
    for (MGWebFile *f in files) { MGWebTask *t = [MGWebTask with:f]; t->asSeen = YES; [tasks addObject:t]; }
    MGJob *job = [MGJob new];
    job.area = @"server";
    job.insists = YES;
    BOOL agreed = _agreed != nil;
    dispatch_async(dispatch_get_main_queue(), ^{ self->_job = job; self->_isSending = YES; [self tell]; [self follow:job]; });
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool {
        [MGServer quietly:^{ [MGWebSend send:tasks of:self->_web job:job kind:agreed ? MGWebByHand : MGWebByItself]; }];
        dispatch_async(self->_queue, ^{ [self came:tasks job:job]; });
    } }];
}

/// While something is on its way, whether there is a connection.
- (void)follow:(MGJob *)job {
    if (_job != job || !_isSending) return;
    NSString *problem = job.problem;
    if (problem != _problem && ![problem isEqualToString:_problem]) { _problem = problem; [self tell]; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ [self follow:job]; });
}

- (void)came:(NSArray<MGWebTask *> *)tasks job:(MGJob *)job {   // on the queue
    static const int pauses[] = { 2, 5, 15, 30, 60 };
    _going = NO;
    [self learn:tasks];
    NSString *last, *problem;
    BOOL all = YES;
    for (MGWebTask *t in tasks) {
        if (t->done) { last = t->file->path; _fresh[t->file->path] = nil; continue; }
        all = NO;
        NSError *e = t->error;
        BOOL ours = [e.domain isEqualToString:MGSftpDomain];
        if (job.state == MGJobCancelled) continue;
        if (t->trouble == MGWebUnsafe) [self wait:MGWebPauseDirect before:nil now:nil];
        else if (t->trouble == MGWebNoCopy) [self hold:t->file because:e.localizedDescription];
        else if (t->trouble == MGWebChanged && ours) {
            // Somebody else has changed it. The look that follows has to know how it is there now.
            NSDictionary *now = [MGWebTree now:@[t->file->there ? t->file->there->name : t->file->path] of:_web error:nil];
            id is = now.allValues.firstObject;
            if (is) _there.files[t->file->path] = is == NSNull.null ? nil : is;
            else [self hold:t->file because:e.localizedDescription];
        } else if (t->trouble == MGWebChanged) { _fresh[t->file->path] = nil; [_dirty addObject:t->file->here->name]; }   // changed here since it was seen: once it is quiet again
        else if (_web.server.isLeft) [self wait:MGWebPauseLeft before:nil now:nil];
        else if ([MGServer needsUser:e]) [self wait:MGWebPauseSignIn before:nil now:e.localizedDescription];
        else if (MGIsLost(e)) problem = e.localizedDescription;
        else [self hold:t->file because:e.localizedDescription ?: @""];
    }
    if (all && !_why) _agreed = nil;
    if (problem) {
        double pause = pauses[MIN(_tries, sizeof pauses / sizeof *pauses - 1)];
        _tries++;
        _going = YES;   // nothing goes until then
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(pause * NSEC_PER_SEC)), _queue, ^{ self->_going = NO; [self plan:0]; });
    } else _tries = 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        self->_isSending = NO;
        self->_job = nil;
        self->_problem = problem;
        if (last) { self->_lastSent = last; self->_lastTime = [NSDate date]; }
        [self tell];
        if (last) [NSNotificationCenter.defaultCenter postNotificationName:MGWebArrived object:self];
    });
    [self examine];
}

- (void)resume {
    BOOL sign = _pause == MGWebPauseSignIn || _pause == MGWebPauseLeft;
    if (_pause == MGWebPauseDirect) { _web.direct = YES; if (_web.isSaved) [_web save]; }
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (MGWebFile *f in _look.files) if ((f->state == MGWebToSend || f->state == MGWebNew) && !_held[f->path]) [seen addObject:f->path];
    void (^go)(void) = ^{
        dispatch_async(self->_queue, ^{
            self->_why = MGWebGoes;
            self->_tries = 0;
            self->_agreed = seen;
            self->_branch = [MGWebBranch in:[MGGitPlace find:self->_web.here]];
            self->_all = YES;
            [self counts];
            [self plan:0];
        });
    };
    if (!sign) { go(); return; }
    // Now somebody is there who can answer.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *e;
        [self->_web.server allow];
        if ([self->_web.server enter:nil error:&e]) go();
        else dispatch_async(self->_queue, ^{ [self wait:MGWebPauseSignIn before:nil now:e.localizedDescription]; [self counts]; [self plan:0]; });
    });
}

- (void)counts { dispatch_async(dispatch_get_main_queue(), ^{ if (self->_finishing) { self->_finished = self->_finishing; self->_finishing = nil; } }); }

- (void)finish:(void (^)(void))then {
    if (!self.waiting && !_isSending) { then(); return; }
    _finishing = [then copy];
    [self resume];
}
@end
