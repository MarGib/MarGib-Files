#import "MGWebLook.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGServer.h"
#import "MGTransfer.h"
#import <fts.h>
#import <sys/stat.h>

MGWebGroup MGWebGroupOf(MGWebState s) {
    return s == MGWebSent ? MGWebGroupNone : s <= MGWebUnchecked ? MGWebGroupSend : s == MGWebNewer ? MGWebGroupNewer : s == MGWebOnlyThere ? MGWebGroupOnlyThere : MGWebGroupBoth;
}
NSString *MGWebSign(MGWebState s) {
    switch (s) {
        case MGWebToSend: case MGWebNew: return @"↑";
        case MGWebNewer: return @"↓";
        case MGWebSent: case MGWebOnlyThere: case MGWebUnchecked: return nil;
        default: return @"!";
    }
}

BOOL MGWebSameThere(int64_t sizeA, int64_t timeA, int64_t sizeB, int64_t timeB, BOOL exact) {
    if (sizeA != sizeB) return NO;
    if (timeA == timeB) return YES;
    if (exact) return NO;
    // "Dec 12 10:00" becomes "Dec 12 2026" after half a year.
    time_t a = timeA, b = timeB;
    struct tm x, y;
    localtime_r(&a, &x); localtime_r(&b, &y);
    BOOL day = (!x.tm_hour && !x.tm_min) || (!y.tm_hour && !y.tm_min);
    return day && x.tm_year == y.tm_year && x.tm_yday == y.tm_yday;
}

@implementation MGWebSide
@end
@implementation MGWebFile
@end

@implementation MGWebTree { @public BOOL _hides; }

- (instancetype)init { if ((self = [super init])) { _files = [NSMutableDictionary dictionary]; _closed = [NSMutableDictionary dictionary]; } return self; }

static int64_t Nanos(struct timespec t) { return (int64_t)t.tv_sec * NSEC_PER_SEC + t.tv_nsec; }
static MGWebSide *SideOf(const struct stat *st, NSString *name) {
    MGWebSide *s = [MGWebSide new];
    s->name = name;
    s->size = st->st_size;
    s->time = Nanos(st->st_mtimespec);
    s->mode = st->st_mode & 07777;
    return s;
}
static MGWebSide *SideOfItem(MGItem *it, NSString *name) {
    MGWebSide *s = [MGWebSide new];
    s->name = name;
    s->size = it->size;
    s->time = it->modified;
    s->mode = it->mode;
    s->link = (it->attributes & MGAttrLink) != 0;
    return s;
}

+ (MGWebSide *)fileAt:(NSString *)path {
    struct stat st;
    return stat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) ? nil : SideOf(&st, nil);
}

+ (instancetype)noted:(MGWeb *)web {
    MGWebTree *tree = [self new];
    [web.record.all enumerateKeysAndObjectsUsingBlock:^(NSString *key, MGWebEntry *e, BOOL *stop) {
        MGWebSide *s = tree->_files[key] = [MGWebSide new];
        s->name = e->name ?: key; s->size = e->thereSize; s->time = e->thereTime; s->mode = e->mode;
    }];
    return tree;
}

- (void)forget:(NSString *)folder deep:(BOOL)deep {
    NSString *start = folder.length ? [folder stringByAppendingString:@"/"] : @"";
    for (NSString *key in _files.allKeys)
        if ((!start.length || [key hasPrefix:start]) && (deep || ![[key substringFromIndex:start.length] containsString:@"/"])) _files[key] = nil;
}

- (void)lookAt:(NSArray<NSString *> *)paths of:(MGWeb *)web {
    for (NSString *path in paths) @autoreleasepool {
        NSString *key = [MGWebRecord keyOf:path];
        if (!key.length || [web skipsAnywhere:key]) continue;
        struct stat st, link;
        const char *file = [web hereOf:path].fileSystemRepresentation;
        BOOL there = !lstat(file, &link) && !stat(file, &st);
        if (there && S_ISREG(st.st_mode)) { _files[key] = SideOf(&st, path); continue; }
        if (_files[key]) _files[key] = nil;
        [self forget:key deep:YES];
        if (there && S_ISDIR(st.st_mode) && !S_ISLNK(link.st_mode)) [self walk:file of:web cancelled:nil any:NULL];
    }
}

- (void)saw:(NSArray<MGItem *> *)items in:(NSString *)folder of:(MGWeb *)web {
    [self forget:[MGWebRecord keyOf:folder] deep:NO];
    for (MGItem *it in items) {
        if (it->isParent || (it->isFolder && !(it->attributes & MGAttrLink))) continue;
        NSString *name = folder.length ? [NSString stringWithFormat:@"%@/%@", folder, it->name] : it->name, *key = [MGWebRecord keyOf:name];
        if (![web skips:key]) _files[key] = SideOfItem(it, name);
    }
}

/// NO when it was cancelled.
- (BOOL)walk:(const char *)top of:(MGWeb *)web cancelled:(BOOL (^)(void))cancelled any:(BOOL *)any {
    size_t length = strlen(web.here.fileSystemRepresentation);
    FTS *walk = fts_open((char *[]){ (char *)top, NULL }, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    BOOL whole = YES;
    for (FTSENT *e; walk && (e = fts_read(walk));) @autoreleasepool {
        if (e->fts_level == 0) { if (e->fts_info == FTS_DNR || e->fts_info == FTS_ERR) { if (any) *any = NO; break; } continue; }
        if (any) *any = YES;
        if (cancelled && cancelled()) { whole = NO; break; }
        if (e->fts_info == FTS_DP) continue;
        const char *rest = e->fts_path + length;
        while (*rest == '/') rest++;
        NSString *name = [NSFileManager.defaultManager stringWithFileSystemRepresentation:rest length:strlen(rest)];
        NSString *key = [MGWebRecord keyOf:name];
        if (!key) continue;
        if ([web skips:key]) { if (e->fts_info == FTS_D) fts_set(walk, e, FTS_SKIP); continue; }
        if (e->fts_info == FTS_D) continue;
        if (e->fts_info == FTS_DNR || e->fts_info == FTS_ERR || e->fts_info == FTS_NS) { _closed[key] = MGPosixError(e->fts_errno, web.here); continue; }
        struct stat to = *e->fts_statp;
        if (e->fts_info == FTS_SL || e->fts_info == FTS_SLNONE) {
            if (stat(e->fts_accpath, &to)) continue;
            if (S_ISDIR(to.st_mode)) _links++;
        }
        if (S_ISREG(to.st_mode)) _files[key] = SideOf(&to, name);
    }
    if (walk) fts_close(walk);
    return whole;
}

+ (instancetype)here:(MGWeb *)web cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGWebTree *tree = [self new];
    const char *root = web.here.fileSystemRepresentation;
    struct stat st;
    BOOL any = NO, stopped = !stat(root, &st) && S_ISDIR(st.st_mode) && ![tree walk:root of:web cancelled:cancelled any:&any];
    if (stopped) return nil;
    if (!any && (web.record.count || stat(root, &st))) {
        if (error) *error = MGError([NSString stringWithFormat:L(@"The folder “%@” is empty or not there, so nothing was compared. Nothing changes on the server."), web.here.lastPathComponent]);
        return nil;
    }
    return tree;
}

- (void)forget:(NSString *)path { _files[path] = nil; [self forget:path deep:YES]; }

+ (instancetype)there:(MGWeb *)web seen:(void (^)(NSUInteger))seen cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return [self there:web in:@[@""] seen:seen cancelled:cancelled error:error]; }
+ (instancetype)there:(MGWeb *)web in:(NSArray<NSString *> *)folders seen:(void (^)(NSUInteger))seen cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    enum { AtOnce = 256, Deepest = 200 };
    MGWebTree *tree = [self new];
    MGServer *server = web.server;
    NSArray<NSString *> *level = folders;
    BOOL dots = NO;
    NSError *problem;   // outlives the pool below
    for (int depth = 0; level.count && depth < Deepest && !problem; depth++) {
        NSMutableArray<NSString *> *next = [NSMutableArray array];
        for (NSUInteger at = 0; at < level.count; at += AtOnce) @autoreleasepool {
            NSArray<NSString *> *some = [level subarrayWithRange:NSMakeRange(at, MIN((NSUInteger)AtOnce, level.count - at))];
            NSMutableArray *inside = [NSMutableArray array];
            for (NSString *f in some) [inside addObject:[web insideOf:f]];
            NSArray *lists = [server lists:inside cancelled:cancelled];
            if (!lists) return nil;
            for (NSUInteger i = 0; i < some.count; i++) {
                NSError *e = [lists[i] isKindOfClass:NSError.class] ? lists[i] : nil;
                if (e) {
                    // Without a connection, or without the first folder, nothing at all is known.
                    if (!some[i].length || MGIsLost(e) || [MGServer needsUser:e]) { problem = e; break; }
                    tree->_closed[[MGWebRecord keyOf:some[i]]] = e;
                    continue;
                }
                for (MGItem *it in lists[i]) {
                    NSString *name = some[i].length ? [NSString stringWithFormat:@"%@/%@", some[i], it->name] : it->name, *key = [MGWebRecord keyOf:name];
                    if ([it->name hasPrefix:@"."]) dots = YES;
                    if ([web skips:key]) continue;
                    BOOL link = (it->attributes & MGAttrLink) != 0;
                    if (it->isFolder && !link) { [next addObject:name]; continue; }
                    if (link) tree->_links++;
                    // Two spellings of one name are two files there, and one here.
                    MGWebSide *twin = tree->_files[key];
                    tree->_files[key] = SideOfItem(it, name);
                    if (twin) tree->_files[key]->link = YES;
                }
            }
            if (problem) break;
            if (seen) seen(tree->_files.count);
        }
        level = next;
    }
    if (problem) { if (error) *error = problem; return nil; }
    tree->_hides = !dots && !server.knowsSeconds;
    return tree;
}

+ (NSDictionary<NSString *, id> *)now:(NSArray<NSString *> *)paths of:(MGWeb *)web error:(NSError **)error {
    NSMutableDictionary<NSString *, id> *all = [NSMutableDictionary dictionary];
    MGServer *server = web.server;
    __block NSError *problem;
    if (server.exactDates) {
        [server many:paths.count do:^(NSUInteger i) {
            NSError *e;
            MGItem *it = problem ? nil : [server itemAt:[web insideOf:paths[i]] error:&e];
            @synchronized (all) {
                if (e) problem = e;
                else all[paths[i]] = it ? (id)SideOfItem(it, paths[i]) : NSNull.null;
            }
        }];
    } else {
        NSArray<NSString *> *folders = [NSSet setWithArray:[paths valueForKey:@"stringByDeletingLastPathComponent"]].allObjects;
        NSMutableArray *inside = [NSMutableArray array];
        for (NSString *f in folders) [inside addObject:[web insideOf:f]];
        NSArray *lists = [server lists:inside cancelled:nil];
        NSMutableDictionary<NSString *, NSDictionary *> *found = [NSMutableDictionary dictionary];
        for (NSUInteger i = 0; i < folders.count; i++) {
            NSError *e = [lists[i] isKindOfClass:NSError.class] ? lists[i] : nil;
            if (e && (MGIsLost(e) || [e.domain isEqualToString:MGSftpDomain])) { problem = e; break; }
            NSMutableDictionary *names = [NSMutableDictionary dictionary];
            if (!e) for (MGItem *it in lists[i]) names[it->name] = it;
            found[folders[i]] = names;   // a folder that is not there has no files
        }
        for (NSString *p in problem ? @[] : paths) {
            MGItem *it = found[p.stringByDeletingLastPathComponent][p.lastPathComponent];
            all[p] = it ? (id)SideOfItem(it, p) : NSNull.null;
        }
    }
    if (problem) { if (error) *error = problem; return nil; }
    return all;
}
@end

@implementation MGWebLook

/// Something above it could not be read.
static BOOL IsClosed(NSString *key, NSDictionary *closed) {
    if (!closed.count) return NO;
    for (NSString *f = key; f.length; f = f.stringByDeletingLastPathComponent) if (closed[f]) return YES;
    return NO;
}

+ (instancetype)at:(MGWeb *)web here:(MGWebTree *)here there:(MGWebTree *)there {
    MGWebLook *look = [self new];
    look->_web = web;
    look->_here = here;
    look->_there = there;
    MGWebRecord *record = web.record;
    NSDictionary<NSString *, MGWebEntry *> *known = record.all;
    BOOL exact = web.server.knowsSeconds;
    NSMutableSet<NSString *> *keys = [NSMutableSet setWithArray:here.files.allKeys];
    if (there) [keys addObjectsFromArray:there.files.allKeys];
    for (NSString *key in known) if (![web skipsAnywhere:key]) [keys addObject:key];

    // Names that only capital letters tell apart are one file for most Macs.
    NSMutableDictionary<NSString *, NSString *> *small = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *alike = [NSMutableSet set];
    for (NSString *key in there.files) {
        NSString *s = key.lowercaseString, *other = small[s];
        if (other) { [alike addObject:key]; [alike addObject:other]; } else small[s] = key;
    }
    for (NSString *key in there ? here.files : nil) {
        NSString *other = small[key.lowercaseString];
        if (other && ![other isEqualToString:key] && !there.files[key]) [alike addObject:other];
    }

    NSMutableArray<MGWebFile *> *all = [NSMutableArray array];
    for (NSString *key in keys) @autoreleasepool {
        if (IsClosed(key, here.closed) || IsClosed(key, there.closed)) continue;
        MGWebFile *f = [MGWebFile new];
        MGWebSide *h = here.files[key], *t = there.files[key];
        MGWebEntry *e = known[key];
        f->path = key;
        f->here = h;
        f->entry = e;
        // The lists of some servers never tell of hidden files.
        BOOL hidden = there && !t && e && there->_hides && [key.lastPathComponent hasPrefix:@"."];
        if ((!there || hidden) && e) {
            t = [MGWebSide new];
            t->name = e->name ?: key;
            t->size = e->thereSize;
            t->time = e->thereTime;
            t->mode = e->mode;
        }
        f->there = t;
        BOOL changed = h && e && (h->size != e->size || h->time != e->time);
        if (changed && h->size == e->size && e->sum && [MGWebSum([web hereOf:h->name]) isEqualToString:e->sum]) {
            // Only touched, or a branch and back again.
            changed = NO;
            MGWebEntry *now = [MGWebEntry new];
            now->size = e->size; now->time = h->time; now->thereSize = e->thereSize; now->thereTime = e->thereTime; now->mode = e->mode; now->when = e->when; now->sum = e->sum; now->name = e->name;
            [record set:now at:key];
            f->entry = now;
        }
        BOOL other = t && e && !MGWebSameThere(t->size, t->time, e->thereSize, e->thereTime, exact);
        if (!h && !t) { if (e) [record set:nil at:key]; continue; }
        if (t && t->link) f->state = MGWebLink;
        else if ([alike containsObject:key]) f->state = MGWebAlike;
        else if (h && t) f->state = !e ? (h->size == t->size ? MGWebUnchecked : MGWebDiffers) : changed ? (other ? MGWebBoth : MGWebToSend) : other ? MGWebNewer : MGWebSent;
        else if (h) f->state = !e ? MGWebNew : changed ? MGWebGoneBoth : MGWebGone;
        else f->state = !e ? MGWebOnlyThere : other ? MGWebDeletedBoth : MGWebDeleted;
        if (f->state == MGWebSent) look->_same++; else [all addObject:f];
    }
    [all sortUsingComparator:^(MGWebFile *a, MGWebFile *b) { return [a->path compare:b->path options:NSCaseInsensitiveSearch | NSNumericSearch]; }];
    look->_files = all;
    return look;
}

- (NSArray<MGWebFile *> *)in:(MGWebGroup)group {
    NSMutableArray *some = [NSMutableArray array];
    for (MGWebFile *f in self.files) if (MGWebGroupOf(f->state) == group) [some addObject:f];
    return some;
}

- (NSArray<MGWebFile *> *)unchecked {
    NSMutableArray *some = [NSMutableArray array];
    for (MGWebFile *f in self.files) if (f->state == MGWebUnchecked && f->there->size <= 2 << 20) [some addObject:f];
    return some;
}

+ (BOOL)isLittle:(NSArray<MGWebFile *> *)files {
    int64_t bytes = 0;
    for (MGWebFile *f in files) bytes += f->there->size;
    return files.count <= 200 && bytes <= 50 << 20;
}

+ (void)check:(NSArray<MGWebFile *> *)files of:(MGWeb *)web job:(MGJob *)job {
    NSString *desk = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"site-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    [NSFileManager.defaultManager createDirectoryAtPath:desk withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    NSMutableArray<MGLoad *> *loads = [NSMutableArray array];
    NSMapTable<MGLoad *, MGWebFile *> *of = [NSMapTable strongToStrongObjectsMapTable];
    int64_t bytes = 0;
    for (MGWebFile *f in files) {
        MGLoad *l = [MGLoad new];
        l->there = [web insideOf:f->there->name];
        l->here = [desk stringByAppendingPathComponent:@(loads.count).stringValue];
        l->size = f->there->size;
        l->modified = f->there->time;
        l->mode = -1;
        l->tells = YES;
        bytes += l->size;
        [loads addObject:l];
        [of setObject:f forKey:l];
    }
    [web.server fetch:loads tally:[[MGTally alloc] initWithJob:job bytes:bytes files:files.count] arrived:^(MGLoad *l) {
        MGWebFile *f;
        @synchronized (of) { f = [of objectForKey:l]; }
        NSString *path = [web hereOf:f->here->name];
        MGWebSide *before = [MGWebTree fileAt:path];
        NSString *a = MGWebSum(l->here), *b = MGWebSum(path);
        MGWebSide *now = [MGWebTree fileAt:path];
        unlink(l->here.fileSystemRepresentation);
        if (!a || !b || !now || now->time != before->time || now->size != before->size) return;
        if (![a isEqualToString:b]) { f->state = MGWebDiffers; return; }
        MGWebEntry *e = [MGWebEntry new];
        e->size = now->size; e->time = now->time; e->thereSize = f->there->size; e->thereTime = f->there->time; e->mode = f->there->mode; e->when = time(NULL); e->sum = a;
        if (![f->there->name isEqualToString:f->path]) e->name = f->there->name;
        [web.record set:e at:f->path];
        f->entry = e;
        f->state = MGWebSent;
    }];
    for (MGLoad *l in loads) if (l->error) { [job report:l->error]; break; }
    [NSFileManager.defaultManager removeItemAtPath:desk error:nil];
}
@end
