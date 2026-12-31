#import "MGWebSend.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGServer.h"
#import "MGSftp.h"
#import "MGText.h"
#import "MGTransfer.h"
#import <copyfile.h>
#import <sys/clonefile.h>
#import <sys/stat.h>

@implementation MGWebTask
+ (instancetype)with:(MGWebFile *)file { MGWebTask *t = [self new]; t->file = file; return t; }
@end

@implementation MGWebSend

+ (int)turnOf:(NSString *)path {
    static NSSet<NSString *> *pages, *helpers;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pages = [NSSet setWithArray:@[@"html", @"htm", @"xhtml", @"php", @"phtml", @"asp", @"aspx", @"jsp", @"htaccess"]];
        helpers = [NSSet setWithArray:@[@"css", @"js", @"mjs", @"map", @"json", @"xml", @"wasm"]];
    });
    NSString *ending = path.pathExtension.lowercaseString;
    if ([path.lastPathComponent hasPrefix:@".ht"]) return 2;
    return [pages containsObject:ending] ? 2 : [helpers containsObject:ending] ? 1 : 0;
}

static void Fail(MGWebTask *t, MGWebTrouble trouble, NSError *e) { if (!t->done) { t->trouble = trouble; t->error = e; } }
static NSError *Changed(MGWebTask *t) { return [MGServer changed:t->file->path.lastPathComponent]; }

/// One at a time for each site.
static NSObject *LockOf(MGWeb *web) {
    static NSMapTable<MGWeb *, NSObject *> *all;
    @synchronized (MGWebSend.class) {
        if (!all) all = [NSMapTable strongToStrongObjectsMapTable];
        NSObject *lock = [all objectForKey:web];
        if (!lock) [all setObject:lock = [NSObject new] forKey:web];
        return lock;
    }
}

static NSString *Desk(MGWeb *web) {
    NSString *desk = [web.place stringByAppendingPathComponent:[@"desk-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtPath:desk withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    return desk;
}

/// The name on the server: as it is there, or as it is here.
static NSString *Named(MGWebSide *s) { return s ? s->name : nil; }
static NSString *NameOf(MGWebFile *f) { return Named(f->there) ?: f->path; }

/// The server never tells of hidden files, so they count as they were noted.
static BOOL IsHidden(MGWeb *web, NSString *name) { return !web.server.knowsSeconds && !web.server.exactDates && [name.lastPathComponent hasPrefix:@"."]; }

/// Leaves only those tasks that find on the server what was seen there.
static NSArray<MGWebTask *> *Standing(NSArray<MGWebTask *> *tasks, MGWeb *web) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (MGWebTask *t in tasks) [names addObject:NameOf(t->file)];
    NSError *e;
    NSDictionary<NSString *, id> *now = names.count ? [MGWebTree now:names of:web error:&e] : @{};
    NSMutableArray<MGWebTask *> *good = [NSMutableArray array];
    BOOL exact = web.server.knowsSeconds;
    for (MGWebTask *t in tasks) {
        if (!now) { Fail(t, MGWebFailed, e); continue; }
        MGWebSide *seen = t->file->there, *is = now[NameOf(t->file)];
        if ((id)is == NSNull.null) is = nil;
        if (!is && IsHidden(web, NameOf(t->file))) { [good addObject:t]; continue; }
        if (is ? !seen || is->link || seen->link || !MGWebSameThere(is->size, is->time, seen->size, seen->time, exact) : seen != nil) { Fail(t, MGWebChanged, Changed(t)); continue; }
        if (is) t->file->there = is;
        [good addObject:t];
    }
    return good;
}

/// What is on the server now is kept here first. `before` gets the sums; those without one had nothing there, or it may be lost.
static NSArray<MGWebTask *> *Keep(NSArray<MGWebTask *> *tasks, MGWeb *web, NSString *desk, MGJob *job, NSMapTable<MGWebTask *, NSString *> *before) {
    MGWebKept *kept = [MGWebKept of:web];
    NSMutableArray<MGWebTask *> *good = [NSMutableArray array];
    NSMutableArray<MGLoad *> *loads = [NSMutableArray array];
    NSMapTable<MGLoad *, MGWebTask *> *of = [NSMapTable strongToStrongObjectsMapTable];
    for (MGWebTask *t in tasks) {
        MGWebSide *there = t->file->there;
        MGWebEntry *e = t->file->entry;
        if (!there) { [good addObject:t]; continue; }
        if (e && e->sum && MGWebSameThere(there->size, there->time, e->thereSize, e->thereTime, web.server.knowsSeconds) && [kept fileOf:e->sum]) { [before setObject:e->sum forKey:t]; [good addObject:t]; continue; }
        if (there->size > MGWebKeepMost) {
            if (t->withoutCopy) [good addObject:t];
            else Fail(t, MGWebNoCopy, MGError([NSString stringWithFormat:L(@"%@ is larger than 20 MB, so its earlier version would not be kept."), t->file->path.lastPathComponent]));
            continue;
        }
        MGLoad *l = [MGLoad new];
        l->there = [web insideOf:NameOf(t->file)];
        l->here = [desk stringByAppendingPathComponent:[NSString stringWithFormat:@"old%lu", loads.count]];
        l->size = there->size;
        l->modified = there->time;
        l->mode = -1;
        l->tells = YES;
        [loads addObject:l];
        [of setObject:t forKey:l];
    }
    if (loads.count) {
        // It has a tally of its own, because the bytes that somebody waits for go the other way.
        MGJob *aside = [MGJob new];
        aside.insists = job.insists;
        dispatch_semaphore_t over = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            while (dispatch_semaphore_wait(over, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10))) {
                if (job.state == MGJobCancelled) { [aside cancel]; return; }
                if (aside.problem && !aside.insists) { [aside cancel]; return; }
                if (job.insists) job.problem = aside.problem;
            }
        });
        [web.server fetch:loads tally:[[MGTally alloc] initWithJob:aside bytes:0 files:loads.count] arrived:^(MGLoad *l) {
            NSString *sum = [kept keep:l->here sum:nil];
            unlink(l->here.fileSystemRepresentation);
            @synchronized (of) {
                MGWebTask *t = [of objectForKey:l];
                if (sum) { [before setObject:sum forKey:t]; [good addObject:t]; }
            }
        }];
        dispatch_semaphore_signal(over);
        for (MGLoad *l in loads) {
            MGWebTask *t = [of objectForKey:l];
            if ([good indexOfObjectIdenticalTo:t] != NSNotFound) continue;
            BOOL lost = !l->error || MGIsLost(l->error);
            if (!lost && t->withoutCopy) [good addObject:t];
            else Fail(t, lost ? MGWebFailed : MGWebNoCopy, l->error ?: MGError(aside.problem ?: L(@"The server does not answer.")));
        }
    }
    return good;
}

/// Makes the folders that a file needs. Many threads ask for the same ones.
static BOOL MakeFolders(NSArray<MGWebTask *> *tasks, MGWeb *web, NSError **error) {
    MGServer *server = web.server;
    NSMutableSet<NSString *> *wanted = [NSMutableSet set];
    for (MGWebTask *t in tasks) if (!t->file->there) for (NSString *f = NameOf(t->file).stringByDeletingLastPathComponent;; f = f.stringByDeletingLastPathComponent) { [wanted addObject:f]; if (!f.length) break; }
    if (!wanted.count) return YES;
    NSMutableDictionary<NSNumber *, NSMutableArray<NSString *> *> *levels = [NSMutableDictionary dictionary];
    NSUInteger deepest = 0;
    for (NSString *f in wanted) {
        NSUInteger deep = f.length ? f.pathComponents.count : 0;
        deepest = MAX(deepest, deep);
        [levels[@(deep)] = levels[@(deep)] ?: [NSMutableArray array] addObject:f];
    }
    __block NSError *problem;
    NSMutableSet<NSString *> *missing = [NSMutableSet set];
    for (NSUInteger deep = 0; deep <= deepest && !problem; deep++) {
        NSArray<NSString *> *some = levels[@(deep)];
        [server many:some.count do:^(NSUInteger i) {
            NSString *f = some[i], *path = [web insideOf:f];
            NSError *e;
            BOOL sure;
            @synchronized (missing) { sure = [missing containsObject:f.stringByDeletingLastPathComponent] && f.length; }
            __block MGItem *it = sure || [path isEqualToString:@"/"] ? nil : [server itemAt:path error:&e];
            if ([path isEqualToString:@"/"] || (it && it->isFolder)) return;
            if (!e && !f.length) e = MGError(L(@"The folder of this site is not on the server any more. Nothing was sent."));
            if (!e && it) e = MGPosixError(EEXIST, path);
            if (!e) {
                @synchronized (missing) { [missing addObject:f]; }
                if (![server makeFolder:path error:&e]) { NSError *no; it = [server itemAt:path error:&no]; if (it && it->isFolder) e = nil; }
            }
            if (e) @synchronized (missing) { problem = problem ?: e; }
        }];
    }
    if (problem && error) *error = problem;
    return !problem;
}

+ (void)send:(NSArray<MGWebTask *> *)tasks of:(MGWeb *)web job:(MGJob *)job kind:(MGWebKind)kind {
    @synchronized (LockOf(web)) {
        NSString *desk = Desk(web);
        MGWebRecord *record = web.record;
        MGWebKept *kept = [MGWebKept of:web];
        NSError *e;
        [self recover:web error:nil];

        // A copy that nobody writes to while it is read, counted and sent.
        NSMapTable<MGWebTask *, NSString *> *copies = [NSMapTable strongToStrongObjectsMapTable], *before = [NSMapTable strongToStrongObjectsMapTable], *sums = [NSMapTable strongToStrongObjectsMapTable];
        NSMapTable<MGWebTask *, MGWebSide *> *sizes = [NSMapTable strongToStrongObjectsMapTable];
        NSMutableArray<MGWebTask *> *ready = [NSMutableArray array];
        int64_t bytes = 0;
        for (MGWebTask *t in tasks) @autoreleasepool {
            NSString *from = t->source ?: [web hereOf:Named(t->file->here) ?: t->file->path], *copy = [desk stringByAppendingPathComponent:[NSString stringWithFormat:@"new%lu", copies.count]];
            MGWebSide *now = [MGWebTree fileAt:from];
            MGWebSide *seen = t->asSeen ? t->file->here : nil;
            NSError *(^changed)(void) = ^{ return MGError([NSString stringWithFormat:L(@"%@ has changed while it was being copied."), from.lastPathComponent]); };
            if (now && seen && (now->size != seen->size || now->time != seen->time)) { Fail(t, MGWebChanged, changed()); continue; }
            char *real = now ? realpath(from.fileSystemRepresentation, NULL) : NULL;
            if (!real) { Fail(t, MGWebFailed, MGPosixError(ENOENT, from)); continue; }
            BOOL copied = !clonefile(real, copy.fileSystemRepresentation, 0) || ((seen || now->size <= 64 << 20) && !copyfile(real, copy.fileSystemRepresentation, NULL, COPYFILE_DATA | COPYFILE_STAT));
            int problem = errno;
            free(real);
            if (!copied && seen) { Fail(t, MGWebFailed, MGPosixError(problem, from)); continue; }   // it would be read later, when it may be another one
            if (!copied) copy = from;
            NSString *sum = MGWebSum(copy);
            MGWebSide *after = [MGWebTree fileAt:from];
            if (!sum || !after || after->size != now->size || after->time != now->time) { Fail(t, MGWebChanged, changed()); continue; }
            [copies setObject:copy forKey:t];
            [sums setObject:sum forKey:t];
            [sizes setObject:now forKey:t];
            [ready addObject:t];
            bytes += now->size;
        }
        MGTally *tally = [[MGTally alloc] initWithJob:job bytes:bytes files:ready.count];
        NSArray<MGWebTask *> *good = [job proceed] ? Standing(ready, web) : @[];
        good = [job proceed] ? Keep(good, web, desk, job, before) : @[];
        if (good.count && !MakeFolders(good, web, &e)) { for (MGWebTask *t in good) Fail(t, MGWebFailed, e); good = @[]; }

        NSMutableArray<MGWebChange *> *changes = [NSMutableArray array];
        for (int turn = 0; turn < 3 && [job proceed]; turn++) {
            NSMutableArray<MGLoad *> *loads = [NSMutableArray array];
            NSMutableArray<MGWebTask *> *now = [NSMutableArray array], *arrived = [NSMutableArray array];
            for (MGWebTask *t in good) {
                if ([self turnOf:t->file->path] != turn) continue;
                MGWebSide *there = t->file->there, *here = [sizes objectForKey:t];
                MGLoad *l = [MGLoad new];
                l->here = [copies objectForKey:t];
                l->there = [web insideOf:NameOf(t->file)];
                l->named = [NSString stringWithFormat:@".mg-%016llx.part", (unsigned long long)arc4random() << 32 | arc4random()];
                l->size = here->size;
                l->mode = there && there->mode > 0 ? there->mode : 0644;
                l->replaces = there != nil;
                l->guarded = l->tells = YES;
                l->oldSize = there ? there->size : -1;
                l->oldTime = there ? there->time : 0;
                MGWebEntry *e = [MGWebEntry new];
                e->size = e->thereSize = here->size;
                e->time = here->time;
                e->thereTime = here->time / (int64_t)NSEC_PER_SEC;
                e->mode = l->mode;
                e->when = time(NULL);
                e->sum = [sums objectForKey:t];
                e->name = l->named;
                [record began:NameOf(t->file) entry:e];
                [loads addObject:l];
                [now addObject:t];
            }
            if (!loads.count) continue;
            [web.server send:loads tally:tally arrived:^(MGLoad *l) { @synchronized (arrived) { [arrived addObject:now[[loads indexOfObjectIdenticalTo:l]]]; } }];
            for (NSUInteger i = 0; i < loads.count; i++) {
                MGWebTask *t = now[i];
                MGLoad *l = loads[i];
                NSError *e = l->error;
                if ([arrived indexOfObjectIdenticalTo:t] != NSNotFound) continue;
                BOOL ours = [e.domain isEqualToString:MGSftpDomain];
                if (ours && e.code == MGSftpUnsafe && web.direct && ([before objectForKey:t] || t->withoutCopy) && [job proceed]) {
                    if ([web.server overwrite:l error:&e]) { [arrived addObject:t]; continue; }
                }
                Fail(t, ours && e.code == MGSftpUnsafe ? MGWebUnsafe : ours && e.code == MGSftpChanged ? MGWebChanged : MGWebFailed, e ?: job.state == MGJobCancelled ? MGError(L(@"Cancelled")) : MGSftpProblem(MGSftpLost, nil, nil));
                if (e && !MGIsLost(e)) [record ended:NameOf(t->file)];
            }
            // How they are there now, in the words of the server.
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            for (MGWebTask *t in arrived) [names addObject:NameOf(t->file)];
            NSError *lost;
            NSDictionary<NSString *, id> *is = names.count ? [MGWebTree now:names of:web error:&lost] : @{};
            for (MGWebTask *t in arrived) {
                NSString *name = NameOf(t->file);
                MGWebSide *here = [sizes objectForKey:t], *there = is[name];
                if ((id)there == NSNull.null) there = nil;
                if (!is) { Fail(t, MGWebFailed, lost); continue; }   // the note stays, and the next look finds it
                if (!there && !IsHidden(web, name)) { Fail(t, MGWebFailed, MGPosixError(ENOENT, name)); [record ended:name]; continue; }
                if (there && there->size != here->size) { Fail(t, MGWebFailed, MGError([NSString stringWithFormat:L(@"%@ did not arrive as a whole on the server."), name.lastPathComponent])); [record ended:name]; continue; }
                [self note:t name:name here:t->source ? nil : here there:there sum:[sums objectForKey:t] of:web];
                [record ended:name];
                t->done = YES;
                t->trouble = MGWebFine;
                t->error = nil;
                NSString *was = [before objectForKey:t], *sum = [sums objectForKey:t], *copy = [copies objectForKey:t];
                if (here->size <= 2 << 20 && [MGTextFile isText:copy]) [kept keep:copy sum:sum];
                [changes addObject:[MGWebChange at:t->file->path before:was after:sum lost:t->file->there && !was]];
                t->file->there = there ?: here;
            }
        }
        for (MGWebTask *t in tasks) if (!t->done && !t->error) Fail(t, MGWebFailed, MGError(L(@"Cancelled")));
        [kept note:changes kind:kind];
        [NSFileManager.defaultManager removeItemAtPath:desk error:nil];
        static _Atomic(int) sent;
        if (sent++ % 100 == 0) [kept tidy];
    }
}

/// `here` is nil for content that is not the one of this Mac: then the file here counts as changed.
+ (void)note:(MGWebTask *)t name:(NSString *)name here:(MGWebSide *)here there:(MGWebSide *)there sum:(NSString *)sum of:(MGWeb *)web {
    MGWebEntry *e = [MGWebEntry new];
    e->size = here ? here->size : -1;
    e->time = here ? here->time : 0;
    e->thereSize = there ? there->size : here->size;
    e->thereTime = there ? there->time : here->time / (int64_t)NSEC_PER_SEC;
    e->mode = there ? there->mode : 0644;
    e->when = time(NULL);
    e->sum = sum;
    if (![name isEqualToString:t->file->path]) e->name = name;
    [web.record set:e at:t->file->path];
    t->file->entry = e;
}

+ (void)remove:(NSArray<MGWebTask *> *)tasks of:(MGWeb *)web job:(MGJob *)job {
    @synchronized (LockOf(web)) {
        NSString *desk = Desk(web);
        NSMapTable<MGWebTask *, NSString *> *before = [NSMapTable strongToStrongObjectsMapTable];
        MGTally *tally = [[MGTally alloc] initWithJob:job bytes:0 files:tasks.count];
        NSMutableArray<MGWebTask *> *some = [NSMutableArray array];
        for (MGWebTask *t in tasks) if (t->file->there) [some addObject:t];
        NSArray<MGWebTask *> *good = [job proceed] ? Keep(Standing(some, web), web, desk, job, before) : @[];
        NSMutableArray<MGWebChange *> *changes = [NSMutableArray array];
        [web.server many:good.count do:^(NSUInteger i) {
            MGWebTask *t = good[i];
            if (![job proceed]) return;
            NSString *path = [web insideOf:NameOf(t->file)];
            [tally now:path.lastPathComponent];
            NSError *e;
            MGItem *it = [MGItem itemWithName:path.lastPathComponent directory:path.stringByDeletingLastPathComponent folder:NO];
            if (![web.server removeOne:it error:&e]) { Fail(t, MGWebFailed, e); return; }
            t->done = YES;
            NSString *was = [before objectForKey:t];
            // A file that is still here is one that was deleted there, so nothing sends it again by itself.
            if (!t->file->here) [web.record set:nil at:t->file->path];
            @synchronized (changes) { [changes addObject:[MGWebChange at:t->file->path before:was after:nil lost:!was]]; }
            [tally fileDone];
        }];
        for (MGWebTask *t in tasks) if (!t->done && !t->error) Fail(t, MGWebFailed, MGError(L(@"Cancelled")));
        [[MGWebKept of:web] note:changes kind:MGWebRemoved];
        [NSFileManager.defaultManager removeItemAtPath:desk error:nil];
    }
}

+ (BOOL)sweep:(NSArray<NSString *> *)folders of:(MGWeb *)web {
    BOOL all = YES;
    for (NSString *f in folders) {
        NSString *path = [web insideOf:f];
        NSMutableArray<NSString *> *inside = [NSMutableArray array];
        NSArray<MGItem *> *items = [web.server list:path cancelled:nil error:nil];
        BOOL files = !items;
        for (MGItem *it in items) {
            if (it->isParent) continue;
            if (it->isFolder && !(it->attributes & MGAttrLink)) [inside addObject:[f stringByAppendingPathComponent:it->name]]; else files = YES;
        }
        if (inside.count && ![self sweep:inside of:web]) files = YES;
        // A server refuses to take away a folder with something in it, so nothing can be lost here.
        if (files || ![web.server removeOne:[MGItem itemWithName:path.lastPathComponent directory:path.stringByDeletingLastPathComponent folder:YES] error:nil]) all = NO;
    }
    return all;
}

/// The Trash, or where a disk has none the kept versions.
static BOOL Aside(NSString *path, MGWeb *web, NSError **error) {
    if ([MGFileOps trash:path error:error]) return YES;
    if (![MGFileOps hasTrash:path] && [[MGWebKept of:web] keep:path sum:nil] && !unlink(path.fileSystemRepresentation)) return YES;
    return NO;
}

+ (void)fetch:(NSArray<MGWebTask *> *)tasks of:(MGWeb *)web job:(MGJob *)job {
    @synchronized (LockOf(web)) {
        NSMutableArray<MGLoad *> *loads = [NSMutableArray array];
        NSMapTable<MGLoad *, MGWebTask *> *of = [NSMapTable strongToStrongObjectsMapTable];
        BOOL (^same)(MGWebTask *) = ^BOOL(MGWebTask *t) {
            MGWebSide *seen = t->file->here, *now = [MGWebTree fileAt:[web hereOf:Named(seen) ?: NameOf(t->file)]];
            return seen ? now && now->size == seen->size && now->time == seen->time : !now;
        };
        int64_t bytes = 0;
        for (MGWebTask *t in [job proceed] ? Standing(tasks, web) : @[]) {
            NSString *path = [web hereOf:Named(t->file->here) ?: NameOf(t->file)];
            NSError *e;
            if (!same(t)) { Fail(t, MGWebChanged, MGError([NSString stringWithFormat:L(@"%@ has changed here in the meantime and was left as it is."), path.lastPathComponent])); continue; }
            if (!t->file->there) {
                if (Aside(path, web, &e)) { t->done = YES; [web.record set:nil at:t->file->path]; } else Fail(t, MGWebFailed, e);
                continue;
            }
            NSString *folder = path.stringByDeletingLastPathComponent;
            if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:&e]) { Fail(t, MGWebFailed, e); continue; }
            MGLoad *l = [MGLoad new];
            l->there = [web insideOf:NameOf(t->file)];
            l->here = [folder stringByAppendingPathComponent:[NSString stringWithFormat:@".mg-%016llx.part", (unsigned long long)arc4random() << 32 | arc4random()]];
            l->size = t->file->there->size;
            l->modified = t->file->there->time;
            l->mode = -1;
            l->tells = YES;
            bytes += l->size;
            [loads addObject:l];
            [of setObject:t forKey:l];
        }
        if (loads.count) [web.server fetch:loads tally:[[MGTally alloc] initWithJob:job bytes:bytes files:loads.count] arrived:^(MGLoad *l) {
            MGWebTask *t;
            @synchronized (of) { t = [of objectForKey:l]; }
            NSString *path = [web hereOf:Named(t->file->here) ?: NameOf(t->file)], *sum = MGWebSum(l->here);
            NSError *e;
            if (!same(t)) { Fail(t, MGWebChanged, MGError([NSString stringWithFormat:L(@"%@ has changed here in the meantime and was left as it is."), path.lastPathComponent])); return; }
            struct stat old;
            BOOL had = t->file->here && !stat(path.fileSystemRepresentation, &old);
            if (t->file->here && !Aside(path, web, &e)) { Fail(t, MGWebFailed, e); return; }
            if (renamex_np(l->here.fileSystemRepresentation, path.fileSystemRepresentation, RENAME_EXCL) && (errno != ENOTSUP || rename(l->here.fileSystemRepresentation, path.fileSystemRepresentation))) { Fail(t, MGWebFailed, MGPosixError(errno, path)); return; }
            chmod(path.fileSystemRepresentation, had ? old.st_mode & 0777 : 0644);
            MGWebSide *now = [MGWebTree fileAt:path];
            if (now) { [self note:t name:NameOf(t->file) here:now there:t->file->there sum:sum of:web]; t->file->here = now; now->name = NameOf(t->file); }
            t->done = YES;
            if (now && now->size <= 2 << 20 && [MGTextFile isText:path]) [[MGWebKept of:web] keep:path sum:sum];
        }];
        for (MGLoad *l in loads) {
            unlink(l->here.fileSystemRepresentation);
            Fail([of objectForKey:l], MGWebFailed, [of objectForKey:l]->error ?: l->error ?: MGError(L(@"Cancelled")));
        }
    }
}

+ (BOOL)recover:(MGWeb *)web error:(NSError **)error {
    @synchronized (LockOf(web)) {
        MGWebRecord *record = web.record;
        NSDictionary<NSString *, MGWebEntry *> *begun = record.begun;
        MGServer *server = web.server;
        for (NSString *name in begun) {
            MGWebEntry *e = begun[name];
            NSString *folder = name.stringByDeletingLastPathComponent, *part = [folder stringByAppendingPathComponent:e->name], *old = [part stringByReplacingOccurrencesOfString:@".part" withString:@".old"];
            NSDictionary<NSString *, id> *now = [MGWebTree now:@[name, part, old] of:web error:error];
            if (!now) return NO;
            BOOL (^is)(NSString *) = ^BOOL(NSString *n) { return now[n] != NSNull.null; };
            void (^away)(NSString *) = ^(NSString *n) { [server removeOne:[MGItem itemWithName:n.lastPathComponent directory:[web insideOf:folder] folder:NO] error:nil]; };
            MGWebSide *there = is(name) ? now[name] : nil;
            // The old one stepped aside, and the new one never came.
            if (!there && is(old)) { if (![server rename:[web insideOf:old] to:[web insideOf:name] error:error]) return NO; }
            else if (is(old)) away(old);
            if (is(part)) away(part);
            BOOL arrived = there && there->size == e->size;
            if (arrived && there->time != e->thereTime) {
                // Of this size, but with another date: only its content can tell.
                NSData *data = there->size <= MGWebKeepMost ? [server start:[web insideOf:name] length:MAX(there->size, 1) error:nil] : nil;
                NSString *desk = data ? Desk(web) : nil, *file = [desk stringByAppendingPathComponent:@"look"];
                arrived = data && [data writeToFile:file atomically:NO] && [MGWebSum(file) isEqualToString:e->sum];
                if (desk) [NSFileManager.defaultManager removeItemAtPath:desk error:nil];
            }
            if (arrived) {
                MGWebEntry *sent = [MGWebEntry new];
                sent->size = e->size; sent->time = e->time; sent->thereSize = there->size; sent->thereTime = there->time; sent->mode = there->mode; sent->when = e->when; sent->sum = e->sum;
                if (![name isEqualToString:[MGWebRecord keyOf:name]]) sent->name = name;
                [record set:sent at:name];
            }
            [record ended:name];
        }
        return YES;
    }
}
@end
