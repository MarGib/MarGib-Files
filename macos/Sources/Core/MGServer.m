#import "MGServer.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGTransfer.h"
#import <os/lock.h>
#import <sys/stat.h>

BOOL MGIsLost(NSError *e) { return [e.domain isEqualToString:MGSftpDomain] && (e.code == MGSftpLost || e.code == MGSftpNoServer); }
BOOL MGIsCancelled(NSError *e) { return [e.domain isEqualToString:MGSftpDomain] && e.code == MGSftpCancelled; }
static BOOL IsMissing(NSError *e) { return [e.domain isEqualToString:MGSftpDomain] && e.code == MGSftpMissing; }

#define FAIL(e) do { NSError *_e = (e); if (error) *error = _e; return NO; } while (0)
#define NOTHING(e) do { NSError *_e = (e); if (error) *error = _e; return nil; } while (0)

@implementation MGLoad
@end

static void Report(MGJob *job, MGLoad *load, NSError *e) { if (load->tells) load->error = e; else [job report:e]; }

static NSString *const QuietKey = @"MGServerQuiet";
static BOOL IsQuiet(void) { return NSThread.currentThread.threadDictionary[QuietKey] != nil; }

@implementation MGTally {
    os_unfair_lock _lock;
    int64_t _bytes;
    double _done;
    NSUInteger _files, _filesDone;
    CFAbsoluteTime _shown;
    MGTally *_whole;
}
- (instancetype)initWithJob:(MGJob *)job bytes:(int64_t)bytes files:(NSUInteger)files {
    if (!(self = [super init])) return nil;
    _job = job;
    _bytes = job.totalBytes = bytes;
    _files = job.totalFiles = files;
    _weight = 1;
    return self;
}
- (void)show {   // with the lock
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - _shown < 0.05 && _filesDone < _files) return;
    _shown = now;
    _job.doneBytes = (int64_t)_done;
    _job.doneFiles = _filesDone;
    _job.fraction = _bytes ? MAX(0, MIN(1, _done / _bytes)) : _files ? (double)_filesDone / _files : 0;
}
- (instancetype)half {
    MGTally *t = [MGTally new];
    t->_job = _job;
    t->_whole = self;
    return t;
}
- (void)passed:(int64_t)bytes {
    if (_whole) { [_whole passed:bytes]; return; }
    os_unfair_lock_lock(&_lock);
    _done += bytes * _weight;
    [self show];
    os_unfair_lock_unlock(&_lock);
}
- (BOOL)moved:(int64_t)bytes {
    if (bytes) [self passed:bytes];
    if (bytes > 0) [_job pace:bytes];
    return [_job proceed];
}
- (void)now:(NSString *)name { _job.current = name; }
- (void)fileDone { if (_whole) return; os_unfair_lock_lock(&_lock); _filesDone++; [self show]; os_unfair_lock_unlock(&_lock); }
@end

@interface MGServer ()
@property BOOL isLeft;
@end

@interface MGSftpServer : MGServer
@end
@interface MGFtpServer : MGServer
@end

#pragma mark Common

static BOOL MGSameName(NSString *a, NSString *b) { return b && [a.precomposedStringWithCanonicalMapping isEqualToString:b.precomposedStringWithCanonicalMapping]; }

@implementation MGServer { @protected MGSite *_site; NSError *_refused; }
static NSMutableDictionary<NSString *, MGServer *> *servers;
static void (^asks)(MGServer *, MGQuestion *);

+ (void)initialize { if (self == MGServer.class) servers = [NSMutableDictionary dictionary]; }
+ (void (^)(MGServer *, MGQuestion *))ask { return asks; }
+ (void)setAsk:(void (^)(MGServer *, MGQuestion *))ask { asks = [ask copy]; }
static void (^Asker(void))(MGServer *, MGQuestion *) { return IsQuiet() ? ^(MGServer *s, MGQuestion *q) { [q answer:nil]; } : asks; }
+ (void)quietly:(void (^)(void))work {
    NSMutableDictionary *thread = NSThread.currentThread.threadDictionary;
    BOOL already = thread[QuietKey] != nil;
    thread[QuietKey] = @YES;
    work();
    if (!already) [thread removeObjectForKey:QuietKey];
}
+ (BOOL)needsUser:(NSError *)e {
    return [e.domain isEqualToString:MGSftpDomain] && (e.code == MGSftpWrongLogin || e.code == MGSftpUnknownKey || e.code == MGSftpChangedKey || e.code == MGSftpCertificate || e.code == MGSftpCancelled);
}

static NSInteger UsualPort(NSString *protocol) { return [protocol isEqualToString:@"SFTP"] ? 22 : 21; }

+ (NSString *)keyOf:(MGSite *)site {
    NSMutableString *address = [NSMutableString stringWithFormat:@"%@://", site.protocol.lowercaseString];
    if (site.user.length) [address appendFormat:@"%@@", [site.user stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet]];
    [address appendString:site.host.lowercaseString ?: @""];
    if (site.port && site.port != UsualPort(site.protocol)) [address appendFormat:@":%ld", (long)site.port];
    return [@"server:" stringByAppendingString:[address stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet]];
}

+ (NSString *)unsafe:(NSString *)name { return [NSString stringWithFormat:L(@"%@: the server does not let this file be replaced safely, so the old one was left as it was. Delete it there first, then send the new one again."), name]; }

+ (NSError *)changed:(NSString *)name {
    return [NSError errorWithDomain:MGSftpDomain code:MGSftpChanged userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:L(@"%@ was changed on the server in the meantime and was left as it is."), name] }];
}

+ (instancetype)of:(MGSite *)site {
    NSString *key = [self keyOf:site];
    @synchronized (servers) {
        MGServer *s = servers[key];
        if (!s) {
            s = [site.isSFTP ? MGSftpServer.class : MGFtpServer.class new];
            s->_key = key;
            servers[key] = s;
            s->_site = site;
        }
        return s;
    }
}

+ (instancetype)withKey:(NSString *)key {
    @synchronized (servers) { if (servers[key]) return servers[key]; }
    for (MGSite *s in MGSite.saved) if ([[self keyOf:s] isEqualToString:key]) return [self of:s];
    // A bookmark to a server that is not saved any more
    NSString *address = [key substringFromIndex:7].stringByRemovingPercentEncoding;
    NSRegularExpression *e = [NSRegularExpression regularExpressionWithPattern:@"^(sftp|ftps?)://(?:([^@]*)@)?(.+?)(?::(\\d+))?$" options:0 error:nil];
    NSTextCheckingResult *m = address ? [e firstMatchInString:address options:0 range:NSMakeRange(0, address.length)] : nil;
    if (!m) return nil;
    NSString *(^group)(NSUInteger) = ^NSString *(NSUInteger i) { return [m rangeAtIndex:i].location == NSNotFound ? nil : [address substringWithRange:[m rangeAtIndex:i]]; };
    MGSite *s = [MGSite new];
    s.protocol = group(1).uppercaseString;
    s.user = group(2).stringByRemovingPercentEncoding ?: @"";
    s.host = group(3);
    s.port = group(4) ? group(4).integerValue : UsualPort(s.protocol);
    return [[self keyOf:s] isEqualToString:key] ? [self of:s] : nil;
}

+ (NSArray<MGServer *> *)connected {
    NSMutableArray<MGServer *> *all = [NSMutableArray array];
    @synchronized (servers) { for (MGServer *s in servers.allValues) if (s.isConnected) [all addObject:s]; }
    return [all sortedArrayUsingComparator:^(MGServer *a, MGServer *b) { return [a.title localizedStandardCompare:b.title]; }];
}

- (MGSite *)site { @synchronized (self) { return _site; } }
- (void)setSite:(MGSite *)site { @synchronized (self) { _site = site; _refused = nil; } }
- (NSString *)title { MGSite *s = self.site; return s.name.length ? s.name : s.host; }
- (NSString *)addressOf:(NSString *)path {
    MGSite *s = self.site;
    NSMutableCharacterSet *plain = [NSCharacterSet.URLPathAllowedCharacterSet mutableCopy];
    [plain removeCharactersInString:@":;"];
    return [NSString stringWithFormat:@"%@://%@%@%@%@", s.protocol.lowercaseString, s.user.length ? [[s.user stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLUserAllowedCharacterSet] stringByAppendingString:@"@"] : @"",
            s.host, s.port && s.port != UsualPort(s.protocol) ? [NSString stringWithFormat:@":%ld", (long)s.port] : @"", [path stringByAddingPercentEncodingWithAllowedCharacters:plain] ?: @""];
}
- (void)allow { @synchronized (self) { _refused = nil; } }
- (NSError *)refused { @synchronized (self) { return _refused; } }
- (void)setRefused:(NSError *)error { @synchronized (self) { _refused = error; } }

/// The password in memory, or the one in the Keychain.
- (NSString *)password {
    MGSite *s = self.site;
    if (!s.password.length && s.remembers) s.password = s.keptPassword;
    return s.password;
}

- (void)disconnect { self.site.password = nil; self.refused = nil; _isLeft = YES; }

- (NSArray *)lists:(NSArray<NSString *> *)folders cancelled:(BOOL (^)(void))cancelled {
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < folders.count; i++) [all addObject:NSNull.null];
    [self many:folders.count do:^(NSUInteger i) {
        if (cancelled && cancelled()) return;
        NSError *e;
        id items = [self list:folders[i] cancelled:cancelled error:&e];
        @synchronized (all) { all[i] = items ?: e ?: MGError(folders[i]); }
    }];
    return cancelled && cancelled() ? nil : all;
}
- (BOOL)knowsSeconds { return self.exactDates; }

/// Folder after folder of one depth, several at a time.
- (NSArray<MGItem *> *)below:(NSArray<NSString *> *)folders cancelled:(BOOL (^)(void))cancelled failed:(void (^)(NSString *, NSError *))failed { return [self below:folders care:MGCareNone cancelled:cancelled failed:failed]; }
- (NSError *)elsewhere:(NSString *)folder {
    return [NSError errorWithDomain:MGSftpDomain code:MGSftpElsewhere userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:L(@"%@ may be a link to another folder, so nothing in it was touched."), folder.lastPathComponent] }];
}
- (NSArray<MGItem *> *)below:(NSArray<NSString *> *)folders care:(MGCare)care cancelled:(BOOL (^)(void))cancelled failed:(void (^)(NSString *, NSError *))failed {
    enum { Deepest = 200 };
    NSMutableArray<MGItem *> *all = [NSMutableArray array];
    NSArray<NSString *> *level = folders;
    for (int depth = 0; level.count && depth < Deepest; depth++) {
        NSMutableArray<NSString *> *next = [NSMutableArray array];
        NSMutableArray *found = [NSMutableArray array];
        if (care) {
            NSDictionary<NSString *, NSNumber *> *standing = [self standing:level care:care];
            NSMutableArray<NSString *> *own = [NSMutableArray array];
            for (NSString *f in level) {
                MGStanding s = standing[f].unsignedCharValue;
                if (s == MGStandingOwn) [own addObject:f];
                else if (s == MGStandingDoubt && !(cancelled && cancelled()) && failed) failed(f, [self elsewhere:f]);
            }
            level = own;
        }
        for (NSUInteger i = 0; i < level.count; i++) [found addObject:NSNull.null];
        NSArray<NSString *> *now = level;
        [self many:level.count do:^(NSUInteger i) {
            if (cancelled && cancelled()) return;
            NSError *e;
            NSArray *items = [self list:now[i] cancelled:cancelled error:&e];
            if (items) @synchronized (found) { found[i] = items; }
            else if (!(cancelled && cancelled()) && failed) @synchronized (found) { failed(now[i], e); }
        }];
        if (cancelled && cancelled()) return nil;
        for (id items in found) if (items != NSNull.null) for (MGItem *it in items) {
            [all addObject:it];
            if (it->isFolder && !(it->attributes & MGAttrLink)) [next addObject:it.path];
        }
        level = next;
    }
    return all;
}

/// How many questions the server takes at the same time.
- (NSUInteger)width { return 1; }
- (void)many:(NSUInteger)count do:(void (^)(NSUInteger i))work {
    if (!count) return;
    NSUInteger threads = MIN(count, self.width);
    if (threads < 2) { for (NSUInteger i = 0; i < count; i++) @autoreleasepool { work(i); } return; }
    __block _Atomic(NSUInteger) next = 0;
    dispatch_group_t all = dispatch_group_create();
    BOOL quiet = IsQuiet();
    // Threads of their own: they wait for the network most of the time, and must not take the places of those who calculate.
    for (NSUInteger t = 0; t < threads; t++) {
        dispatch_group_enter(all);
        NSThread *thread = [[NSThread alloc] initWithBlock:^{
            if (quiet) NSThread.currentThread.threadDictionary[QuietKey] = @YES;
            for (NSUInteger i; (i = next++) < count;) @autoreleasepool { work(i); }
            dispatch_group_leave(all);
        }];
        thread.qualityOfService = NSQualityOfServiceUserInitiated;
        [thread start];
    }
    dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
}

- (void)remove:(NSArray<MGItem *> *)items job:(MGJob *)job {
    BOOL (^stop)(void) = ^BOOL { return ![job proceed]; };
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    for (MGItem *it in items) if (it->isFolder && !(it->attributes & MGAttrLink)) [folders addObject:it.path];
    NSArray<MGItem *> *inside = [self below:folders care:MGCareDelete cancelled:stop failed:^(NSString *folder, NSError *e) { [job report:e]; }];
    if (stop()) return;
    NSArray<MGItem *> *all = [items arrayByAddingObjectsFromArray:inside];
    MGTally *tally = [[MGTally alloc] initWithJob:job bytes:0 files:all.count];
    // Files first, then folders from the deepest one up. After a file that stays, its folders are no news.
    NSMutableArray<MGItem *> *files = [NSMutableArray array];
    NSMutableDictionary<NSNumber *, NSMutableArray<MGItem *> *> *levels = [NSMutableDictionary dictionary];
    for (MGItem *it in all) {
        if (!it->isFolder || (it->attributes & MGAttrLink)) { [files addObject:it]; continue; }
        NSNumber *depth = @(it.path.pathComponents.count);
        [levels[depth] = levels[depth] ?: [NSMutableArray array] addObject:it];
    }
    void (^away)(NSArray<MGItem *> *) = ^(NSArray<MGItem *> *some) {
        [self many:some.count do:^(NSUInteger i) {
            NSError *e;
            if (stop()) return;
            [tally now:some[i]->name];
            if ([self removeOne:some[i] error:&e]) [tally fileDone];
            else @synchronized (tally) { if (!(job.errorCount && e.code == MGSftpNotEmpty)) [job report:e]; }
        }];
    };
    away(files);
    for (NSNumber *depth in [[levels.allKeys sortedArrayUsingSelector:@selector(compare:)] reverseObjectEnumerator]) away(levels[depth]);
}

// The rest is up to the protocol.
- (BOOL)isConnected { return NO; }
- (BOOL)exactDates { return YES; }
- (BOOL)copies { return NO; }
- (NSString *)enter:(BOOL (^)(void))cancelled error:(NSError **)error { return nil; }
- (NSMutableArray<MGItem *> *)list:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return nil; }
- (MGItem *)itemAt:(NSString *)path error:(NSError **)error { return nil; }
- (int64_t)freeAt:(NSString *)path { return -1; }
- (BOOL)makeFolder:(NSString *)path error:(NSError **)error { return NO; }
- (BOOL)makeFile:(NSString *)path error:(NSError **)error { return NO; }
- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error { return NO; }
- (BOOL)removeOne:(MGItem *)item error:(NSError **)error { return NO; }
- (BOOL)set:(NSString *)path mode:(int)mode error:(NSError **)error { return NO; }
- (NSDictionary<NSString *, NSNumber *> *)standing:(NSArray<NSString *> *)folders care:(MGCare)care { return nil; }
- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {}
- (void)send:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {}
- (BOOL)overwrite:(MGLoad *)load error:(NSError **)error { return NO; }
- (NSData *)start:(NSString *)path length:(NSUInteger)length error:(NSError **)error { return nil; }
- (BOOL)copy:(NSString *)from to:(NSString *)to size:(int64_t)size tally:(MGTally *)tally error:(NSError **)error { return NO; }
@end

#pragma mark - SFTP

/// One connection and the lock behind which it is made.
@interface MGSftpLine : NSObject { @public MGSftp *sftp; NSObject *retry; NSError *why; }   // why there was no new connection the last time
@end
@implementation MGSftpLine
- (instancetype)init { if ((self = [super init])) retry = [NSObject new]; return self; }
@end

@implementation MGSftpServer {
    NSArray<MGSftpLine *> *_lines;   // one for looking and for small things, two for copying
    _Atomic(NSUInteger) _jobs;
    _Atomic(BOOL) _coarse;           // an old server, whose lists have only minutes
    NSMutableDictionary<NSString *, NSData *> *_odd;
    _Atomic(NSUInteger) _era;        // goes up when the user disconnects
}

- (instancetype)init { if ((self = [super init])) _lines = @[[MGSftpLine new], [MGSftpLine new], [MGSftpLine new]]; return self; }
- (BOOL)isConnected { for (MGSftpLine *l in _lines) if (l->sftp) return YES; return NO; }   // also when it broke: the next question connects again
- (NSUInteger)width { return 16; }

- (void)disconnect {
    _era++;
    [super disconnect];
    for (MGSftpLine *l in _lines) {
        MGSftp *old = l->sftp;
        l->sftp = nil;
        [old close];
    }
}

/// The connection, made when there is none or when `dead` was it.
- (MGSftp *)line:(NSUInteger)which notThis:(MGSftp *)dead cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGSftpLine *line = _lines[which];
    @synchronized (line) {
        MGSftp *now = line->sftp;
        if (now && now != dead && now.stands) return now;
        NSError *refused = self.refused, *e;
        if (refused) NOTHING(refused);
        NSUInteger era = _era;
        MGSite *site = self.site;
        BOOL (^stop)(void) = ^BOOL { return self->_era != era || (cancelled && cancelled()); };
        if (stop()) NOTHING(([NSError errorWithDomain:MGSftpDomain code:MGSftpCancelled userInfo:nil]));
        void (^asked)(MGServer *, MGQuestion *) = Asker();
        MGSftp *new = [MGSftp connect:site.host user:site.user port:site.port password:self.password
                                  ask:^(MGQuestion *q) { void (^ask)(MGServer *, MGQuestion *) = asked; if (ask) ask(self, q); else [q answer:nil]; } cancelled:stop error:&e];
        if (!new) {
            if (e.code == MGSftpWrongLogin) site.password = nil;   // the next try asks
            // Without the user nothing was tried that a server could count as a wrong password.
            if (!IsQuiet() && (e.code == MGSftpWrongLogin || e.code == MGSftpChangedKey || e.code == MGSftpUnknownKey)) self.refused = e;
            NOTHING(e);
        }
        @synchronized (self) { if (_odd) [new shareNamesWith:_odd]; else _odd = new.odd; }
        if (new.password) site.password = new.password;
        _coarse = !new.exact;
        if (!IsQuiet()) self.isLeft = NO;
        if (_era != era) { [new close]; NOTHING(([NSError errorWithDomain:MGSftpDomain code:MGSftpCancelled userInfo:nil])); }
        return line->sftp = new;
    }
}

/// Does something on the first connection. When that has broken meanwhile, a new one is made, once. `already` then finds out whether the
/// server had done it before the end.
- (BOOL)once:(BOOL (^)(MGSftp *s, NSError **e))work already:(BOOL (^)(MGSftp *s))already cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSError *e;
    MGSftp *s = [self line:0 notThis:nil cancelled:cancelled error:&e];
    if (!s) FAIL(e);
    if (work(s, &e)) return YES;
    if (e.code == MGSftpLost && !(cancelled && cancelled())) {
        if (!(s = [self line:0 notThis:s cancelled:cancelled error:&e])) FAIL(e);
        if (already && already(s)) return YES;
        if (work(s, &e)) return YES;
    }
    FAIL(e);
}

- (NSString *)enter:(BOOL (^)(void))cancelled error:(NSError **)error {
    __block NSString *path;
    NSString *wanted = self.site.path;
    // "/" was what the window filled in when nobody had chosen a folder.
    [self once:^BOOL(MGSftp *s, NSError **e) { return (path = [s realPath:wanted.length > 1 ? wanted : @"." error:e]) != nil; } already:nil cancelled:cancelled error:error];
    return path;
}

- (NSMutableArray<MGItem *> *)list:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    BOOL good = [self once:^BOOL(MGSftp *s, NSError **e) {
        [items removeAllObjects];
        return [s list:path part:^(NSArray<MGItem *> *some) { [items addObjectsFromArray:some]; } cancelled:cancelled error:e];
    } already:nil cancelled:cancelled error:error];
    return good ? items : nil;
}

- (MGItem *)itemAt:(NSString *)path error:(NSError **)error {
    __block MGSftpFacts f, target;
    __block BOOL link = NO, broken = NO;
    NSError *e;
    if (![self once:^BOOL(MGSftp *s, NSError **x) {
        if (![s facts:&f of:path follow:NO error:x]) return NO;
        if ((link = MGSftpIsLink(f)) && !(broken = ![s facts:&target of:path follow:YES error:nil])) f = target;
        return YES;
    } already:nil cancelled:nil error:&e]) { if (!IsMissing(e) && error) *error = e; return nil; }
    MGItem *it = [MGItem itemWithName:path.lastPathComponent directory:path.stringByDeletingLastPathComponent folder:MGSftpIsFolder(f)];
    it->isRemote = YES;
    it->isPackage = NO;
    it->modified = f.modified;
    it->size = MGSftpIsFolder(f) ? 0 : f.size;
    it->sizeKnown = !MGSftpIsFolder(f);
    it->broken = broken;
    it->mode = f.hasMode ? (int)(f.mode & 07777) : -1;
    if (link) it->attributes |= MGAttrLink;
    return it;
}

- (int64_t)freeAt:(NSString *)path {
    MGSftp *s = _lines[0]->sftp;
    return s.stands ? [s freeAt:path] : -1;
}

- (BOOL)makeFolder:(NSString *)path error:(NSError **)error {
    return [self once:^BOOL(MGSftp *s, NSError **e) { return [s makeFolder:path error:e]; }
              already:^BOOL(MGSftp *s) { MGSftpFacts f; return [s facts:&f of:path follow:NO error:nil] && MGSftpIsFolder(f); } cancelled:nil error:error];
}
- (BOOL)makeFile:(NSString *)path error:(NSError **)error {
    return [self once:^BOOL(MGSftp *s, NSError **e) { return [s makeFile:path error:e]; }
              already:^BOOL(MGSftp *s) { MGSftpFacts f; return [s facts:&f of:path follow:NO error:nil] && !f.size; } cancelled:nil error:error];
}
- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error {
    return [self once:^BOOL(MGSftp *s, NSError **e) { return [s rename:from to:to error:e]; } already:^BOOL(MGSftp *s) {
        MGSftpFacts f;
        NSError *gone;
        return ![s facts:&f of:from follow:NO error:&gone] && gone.code == MGSftpMissing && [s facts:&f of:to follow:NO error:nil];
    } cancelled:nil error:error];
}
- (BOOL)set:(NSString *)path mode:(int)mode error:(NSError **)error {
    return [self once:^BOOL(MGSftp *s, NSError **e) { return [s set:path mode:(uint32_t)mode modified:0 error:e]; } already:nil cancelled:nil error:error];
}
- (BOOL)removeOne:(MGItem *)item error:(NSError **)error {
    NSString *path = item.path;
    BOOL folder = item->isFolder && !(item->attributes & MGAttrLink);
    return [self once:^BOOL(MGSftp *s, NSError **e) { return folder ? [s removeFolder:path error:e] : [s removeFile:path error:e]; } already:^BOOL(MGSftp *s) {
        MGSftpFacts f;
        NSError *gone;
        return ![s facts:&f of:path follow:NO error:&gone] && gone.code == MGSftpMissing;
    } cancelled:nil error:error];
}

/// Not a link, and right where its name says inside its parent.
- (NSDictionary<NSString *, NSNumber *> *)standing:(NSArray<NSString *> *)folders care:(MGCare)care {
    NSMutableDictionary<NSString *, NSNumber *> *all = [NSMutableDictionary dictionary];
    NSString *(^real)(NSString *) = ^NSString *(NSString *path) {
        __block NSString *found;
        [self once:^BOOL(MGSftp *s, NSError **e) { return (found = [s realPath:path error:e]) != nil; } already:nil cancelled:nil error:nil];
        return found;
    };
    NSArray<NSString *> *parents = [NSSet setWithArray:[folders valueForKey:@"stringByDeletingLastPathComponent"]].allObjects;
    NSMutableDictionary<NSString *, NSString *> *places = [NSMutableDictionary dictionary];
    [self many:parents.count do:^(NSUInteger i) { NSString *place = real(parents[i]); @synchronized (places) { places[parents[i]] = place; } }];
    [self many:folders.count do:^(NSUInteger i) {
        NSString *f = folders[i], *parent = places[f.stringByDeletingLastPathComponent];
        __block MGSftpFacts facts;
        if (!parent || ![self once:^BOOL(MGSftp *s, NSError **e) { return [s facts:&facts of:f follow:NO error:e]; } already:nil cancelled:nil error:nil] || !MGSftpIsFolder(facts)) return;
        if (MGSameName([parent stringByAppendingPathComponent:f.lastPathComponent], real(f))) @synchronized (all) { all[f] = @(MGStandingOwn); }
    }];
    return all;
}

- (NSData *)start:(NSString *)path length:(NSUInteger)length error:(NSError **)error {
    __block NSData *data;
    [self once:^BOOL(MGSftp *s, NSError **e) { return (data = [s start:path length:length error:e]) != nil; } already:nil cancelled:nil error:error];
    return data;
}

#pragma mark Copying

/// A connection for a job, however long it takes: tries again after 2, 5, 15 and 30 seconds, and then waits for the user. nil when the job has
/// ended, or when the server does not let anybody in.
- (MGSftp *)line:(NSUInteger)which notThis:(MGSftp *)dead job:(MGJob *)job era:(NSUInteger)era {
    static const int pauses[] = { 0, 2, 5, 15, 30 };
    BOOL (^stop)(void) = ^BOOL { return job.state == MGJobCancelled; };
    MGSftpLine *line = _lines[which];
    // One thread goes for a new connection, the others wait here for what it brings.
    @synchronized (line->retry) {
        for (NSUInteger n = 0;; n++) {
            MGSftp *now = line->sftp;
            if (now && now != dead && now.stands) return now;
            NSError *e;
            if (n < sizeof pauses / sizeof *pauses) for (int i = 0; i < pauses[n] * 10 && !stop() && _era == era; i++) usleep(100000);
            if (stop()) return nil;
            if (_era != era) { @synchronized (job) { if (!job.errorCount) [job report:MGError(L(@"The connection was closed."))]; } return nil; }
            if ((now = [self line:which notThis:dead cancelled:stop error:&e])) { if (job.insists) job.problem = nil; return now; }
            if (stop()) return nil;
            if (!MGIsLost(e)) { line->why = e; @synchronized (job) { if (!job.errorCount) [job report:e]; } return nil; }
            if (n < sizeof pauses / sizeof *pauses) continue;
            job.problem = e.localizedDescription;
            if (job.insists) {
                for (int i = 0; i < 600 && !stop() && _era == era; i++) usleep(100000);
                continue;
            }
            if (job.state == MGJobRunning) [job togglePause];
            BOOL go = [job proceed];   // "Resume" tries again
            job.problem = nil;
            if (!go) return nil;
            n = 0;
        }
    }
}

/// `work` does one file. What was interrupted goes on where it was.
- (void)loads:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally work:(BOOL (^)(MGSftp *s, MGLoad *load, BOOL (^moved)(int64_t), NSError **error))work arrived:(void (^)(MGLoad *))arrived {
    MGJob *job = tally.job;
    NSUInteger which = 1 + _jobs++ % 2, era = _era;
    __block _Atomic(BOOL) over = NO;
    [self many:loads.count do:^(NSUInteger i) {
        MGLoad *load = loads[i];
        MGSftp *s = nil;
        while (!over && [job proceed]) {
            if (!(s = [self line:which notThis:s job:job era:era])) {
                MGSftpLine *line = self->_lines[which];
                if (!over && load->tells && job.state != MGJobCancelled) @synchronized (line->retry) { load->error = line->why; }
                over = YES;
                return;
            }
            [tally now:(load->here ?: load->there).lastPathComponent];
            int64_t before = load->reached;
            __block int64_t counted = before;
            NSError *e;
            if (before) [tally moved:before];
            if (work(s, load, ^BOOL(int64_t n) { counted += n; return [tally moved:n]; }, &e)) {
                [tally fileDone];
                arrived(load);
                return;
            }
            [tally moved:-counted];   // counted again when it goes on
            if (job.state == MGJobCancelled) return;
            BOOL sftp = [e.domain isEqualToString:MGSftpDomain];
            if (sftp && e.code == MGSftpLost) {
                load->lost = load->reached > before ? 0 : load->lost + 1;
                if (load->lost < 4) continue;
            }
            @synchronized (job) { Report(job, load, e); }
            [tally moved:load->size];
            return;
        }
    }];
}

enum { WorthResuming = 5 << 20 };

- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    [self loads:loads tally:tally work:^BOOL(MGSftp *s, MGLoad *l, BOOL (^moved)(int64_t), NSError **error) {
        int64_t from = 0;
        MGSftpFacts f;
        if (l->reached >= WorthResuming && [s facts:&f of:l->there follow:YES error:nil] && f.size == l->size && f.modified == l->modified) from = l->reached;
        if (from != l->reached) moved(from - l->reached);
        l->reached = from;
        int fd = open(l->here.fileSystemRepresentation, O_WRONLY | O_CREAT | O_CLOEXEC | O_NOFOLLOW | (from ? 0 : O_TRUNC), l->mode > 0 ? (l->mode & 0777) | 0600 : 0666);
        if (fd < 0) FAIL(MGPosixError(errno, l->here));
        BOOL good = [s read:l->there from:from into:fd moved:moved reached:&l->reached error:error];
        if (good && ftruncate(fd, l->reached)) { good = NO; if (error) *error = MGPosixError(errno, l->here); }
        if (good) {
            struct timespec times[2] = { { 0, UTIME_NOW }, { l->modified, 0 } };
            if (l->modified > 0) futimens(fd, times);
        }
        if (close(fd) && good) FAIL(MGPosixError(errno, l->here));
        return good;
    } arrived:arrived];
}

- (void)send:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    [self loads:loads tally:tally work:^BOOL(MGSftp *s, MGLoad *l, BOOL (^moved)(int64_t), NSError **error) {
        struct stat st, after;
        int fd = open(l->here.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (fd < 0 || fstat(fd, &st)) { int code = errno; if (fd >= 0) close(fd); FAIL(MGPosixError(code, l->here)); }
        NSString *folder = l->there.stringByDeletingLastPathComponent;
        NSError *e;
        MGSftpFacts f;
        int64_t from = 0;
        if (l->part) {
            // What was there before the connection broke. It may also have broken just after the last step.
            if ([s facts:&f of:l->part follow:NO error:&e]) {
                if (l->reached >= WorthResuming && f.size >= l->reached && st.st_size == l->size && st.st_mtime == l->modified) from = l->reached;
                else [s removeFile:l->part error:nil];
            } else if (e.code == MGSftpMissing && [s facts:&f of:l->there follow:YES error:nil] && f.size == st.st_size && f.modified == st.st_mtime) { close(fd); moved(st.st_size - l->reached); return YES; }
        }
        if (from != l->reached) moved(from - l->reached);
        l->reached = from;
        l->size = st.st_size;
        l->modified = st.st_mtime;
        if (!from) l->part = [folder stringByAppendingPathComponent:l->named ?: [NSString stringWithFormat:@".mg-%016llx.part", (unsigned long long)arc4random() << 32 | arc4random()]];
        BOOL good = [s write:fd to:l->part from:from moved:moved reached:&l->reached error:&e];
        BOOL changed = good && (fstat(fd, &after) || after.st_size != st.st_size || after.st_mtimespec.tv_sec != st.st_mtimespec.tv_sec || after.st_mtimespec.tv_nsec != st.st_mtimespec.tv_nsec);
        close(fd);
        if (good && (![s facts:&f of:l->part follow:NO error:&e] || changed || f.size != st.st_size)) {
            if (!e) e = MGError([NSString stringWithFormat:L(@"%@ has changed while it was being copied."), l->here.lastPathComponent]);
            good = NO;
        }
        if (good && l->guarded) {
            NSError *none;
            BOOL there = [s facts:&f of:l->there follow:NO error:&none];
            if (!there && none.code != MGSftpMissing) { good = NO; e = none; }
            else if (there ? l->oldSize < 0 || f.size != l->oldSize || f.modified != l->oldTime || MGSftpIsLink(f) || MGSftpIsFolder(f) : l->oldSize >= 0) { good = NO; e = [MGServer changed:l->there.lastPathComponent]; }
        }
        if (good) {
            uint32_t mode = l->replaces && l->mode >= 0 ? (uint32_t)l->mode : 0644 | (st.st_mode & 0111);
            // Some servers let nobody change rights or dates. The content is what counts.
            [s set:l->part mode:mode modified:st.st_mtime error:nil];
            if (!l->replaces) good = [s rename:l->part to:l->there error:&e];
            else if (s.replaces) good = [s replace:l->there by:l->part error:&e];
            else good = [self swap:l on:s error:&e];
        }
        if (good) return YES;
        if (e.code == MGSftpRefused && l->replaces && !l->reached) e = [NSError errorWithDomain:MGSftpDomain code:MGSftpUnsafe userInfo:@{ NSLocalizedDescriptionKey: [MGServer unsafe:l->there.lastPathComponent] }];
        if (s.stands) { [s removeFile:l->part error:nil]; l->part = nil; l->reached = 0; }
        FAIL(e);
    } arrived:arrived];
}

/// For servers without the one step that replaces a file: the old one steps aside, and is deleted only when the new one has its name.
- (BOOL)swap:(MGLoad *)l on:(MGSftp *)s error:(NSError **)error {
    NSString *aside = [l->part stringByReplacingOccurrencesOfString:@".part" withString:@".old"];
    if (![s rename:l->there to:aside error:error]) return NO;
    NSError *e;
    if ([s rename:l->part to:l->there error:&e]) { [s removeFile:aside error:nil]; return YES; }
    if (![s rename:aside to:l->there error:nil]) e = MGError([NSString stringWithFormat:L(@"%@: the server stopped answering while the file was being replaced. The old one may be there under the name %@."), l->there.lastPathComponent, aside.lastPathComponent]);
    FAIL(e);
}

- (BOOL)overwrite:(MGLoad *)load error:(NSError **)error {
    return [self once:^BOOL(MGSftp *s, NSError **e) {
        int fd = open(load->here.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (fd < 0) { if (e) *e = MGPosixError(errno, load->here); return NO; }
        BOOL good = [s overwrite:load->there with:fd moved:^BOOL(int64_t n) { return YES; } error:e];
        close(fd);
        return good;
    } already:nil cancelled:nil error:error];
}

- (BOOL)copies { return _lines[0]->sftp.copies; }
- (BOOL)exactDates { return !_coarse; }

- (BOOL)copy:(NSString *)from to:(NSString *)to size:(int64_t)size tally:(MGTally *)tally error:(NSError **)error {
    MGSftp *s = [self line:1 notThis:nil job:tally.job era:_era];
    if (!s) return NO;
    NSString *part = [to.stringByDeletingLastPathComponent stringByAppendingPathComponent:[NSString stringWithFormat:@".mg-%016llx.part", (unsigned long long)arc4random() << 32 | arc4random()]];
    MGSftpFacts f = {0}, now = {0};
    if (![s facts:&f of:from follow:YES error:error]) return NO;
    BOOL good = [s copy:from to:part size:f.size moved:^BOOL(int64_t n) { return [tally moved:n]; } error:error]
        && [s facts:&now of:part follow:NO error:error];
    if (good && now.size != f.size) { good = NO; if (error) *error = MGError([NSString stringWithFormat:L(@"%@ has changed while it was being copied."), from.lastPathComponent]); }
    if (good) {
        [s set:part mode:f.mode & 07777 modified:f.modified error:nil];
        good = [s rename:part to:to error:error];
    }
    if (!good) [s removeFile:part error:nil];
    return good;
}
@end

#pragma mark - FTP and FTPS

@implementation MGFtpServer { BOOL _entered, _sure; NSObject *_asking; }
- (instancetype)init { if ((self = [super init])) _asking = [NSObject new]; return self; }

- (BOOL)isConnected { return _entered; }
- (BOOL)exactDates { return NO; }
- (void)disconnect { _entered = _sure = NO; [super disconnect]; }
- (BOOL)knowsSeconds { return [MGRemote knowsSeconds:self.site]; }

- (NSArray *)lists:(NSArray<NSString *> *)folders cancelled:(BOOL (^)(void))cancelled {
    enum { AtOnce = 50 };
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger at = 0; at < folders.count; at += AtOnce) {
        NSArray<NSString *> *some = [folders subarrayWithRange:NSMakeRange(at, MIN((NSUInteger)AtOnce, folders.count - at))];
        NSError *e;
        MGSite *site = [self ready:&e];
        NSArray *lists = site ? [MGRemote lists:some on:site cancelled:cancelled] : nil;
        if (cancelled && cancelled()) return nil;
        for (NSUInteger i = 0; i < some.count; i++) {
            id one = lists ? lists[i] : e;
            if ([one isKindOfClass:NSError.class]) [self noted:one]; else _entered = YES;
            [all addObject:one];
        }
    }
    return all;
}

/// The same, and sure of its certificate.
- (MGSite *)ready:(NSError **)error {
    MGSite *site = [self known:error];
    if (site && !IsQuiet()) self.isLeft = NO;
    if (!site || _sure || ![site.protocol isEqualToString:@"FTPS"]) return site;
    // The certificate comes first. Only a list asks about it without this.
    NSError *e = [MGRemote command:@[] on:site];
    if ([self asks:e site:site cancelled:nil error:&e]) e = [MGRemote command:@[] on:site];
    if (e) NOTHING([self noted:e]);
    _sure = YES;
    return site;
}

static BOOL IsCertificate(NSError *e) { return [e.domain isEqualToString:MGSftpDomain] && e.code == MGSftpCertificate; }

/// Shows a certificate that macOS cannot check. YES when it is to be tried again.
- (BOOL)asks:(NSError *)problem site:(MGSite *)site cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    void (^ask)(MGServer *, MGQuestion *) = Asker();
    if (error) *error = problem;
    if (!IsCertificate(problem) || !ask) return NO;
    @synchronized (_asking) {
        // While this thread waited, another one may have got the answer.
        NSError *now = [MGRemote command:@[] on:site];
        if (!IsCertificate(now)) return YES;
        MGCertificate *c = [MGCertificate of:site cancelled:cancelled];
        if (!c) return NO;
        if (c.isAnother && [MGCertificate isKnown:site]) return YES;
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        if (c.name.length) [lines addObject:[NSString stringWithFormat:L(@"Issued to: %@"), c.name]];
        if (c.end) [lines addObject:[NSString stringWithFormat:L(@"Valid until: %@"), [NSDateFormatter localizedStringFromDate:c.end dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterNoStyle]]];
        MGQuestion *q = [[MGQuestion alloc] initWithCertificate:c.fingerprint of:site.host text:[lines componentsJoinedByString:@"\n"] changed:c.isAnother];
        dispatch_semaphore_t said = dispatch_semaphore_create(0);
        __block BOOL good = NO;
        [q onAnswer:^(NSString *answer) { good = [answer isEqualToString:@"yes"]; dispatch_semaphore_signal(said); }];
        ask(self, q);
        while (dispatch_semaphore_wait(said, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5))) if (cancelled && cancelled()) [q answer:nil];
        if (good) [c accept];
        return good;
    }
}

/// The site with its password; the user is asked for one that is missing or wrong. nil when the server has refused before.
- (MGSite *)known:(NSError **)error {
    if (self.refused) NOTHING(self.refused);
    // Nobody has told the password yet, for example after a bookmark was clicked.
    @synchronized (_asking) {
        if (self.refused) NOTHING(self.refused);
        void (^ask)(MGServer *, MGQuestion *) = Asker();
        MGSite *site = self.site;
        if (![self password] && site.user.length && ask) {
            dispatch_semaphore_t said = dispatch_semaphore_create(0);
            __block NSString *typed;
            MGQuestion *q = [[MGQuestion alloc] initWithText:[NSString stringWithFormat:@"%@@%@'s password:", site.user, site.host]];
            [q onAnswer:^(NSString *answer) { typed = answer; dispatch_semaphore_signal(said); }];
            ask(self, q);
            dispatch_semaphore_wait(said, DISPATCH_TIME_FOREVER);
            if (!typed) NOTHING(([NSError errorWithDomain:MGSftpDomain code:MGSftpCancelled userInfo:@{ NSLocalizedDescriptionKey: L(@"Cancelled") }]));
            site.password = typed;
        }
    }
    return self.site;
}

- (NSError *)noted:(NSError *)e {
    if (e.code == MGSftpWrongLogin && [e.domain isEqualToString:MGSftpDomain]) { self.refused = e; self.site.password = nil; }
    if (IsCertificate(e)) _sure = NO;
    return e;
}

- (NSString *)enter:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSString *path = self.site.path.length ? self.site.path : @"/";
    if (![path hasPrefix:@"/"]) path = [@"/" stringByAppendingString:path];
    return [self list:path cancelled:cancelled error:error] ? path : nil;
}

- (NSMutableArray<MGItem *> *)list:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGSite *site = [self known:error];
    if (!site) return nil;
    NSError *e;
    NSMutableArray *items = [MGRemote list:path on:site cancelled:cancelled error:&e];
    if (!items && [self asks:e site:site cancelled:cancelled error:&e]) items = [MGRemote list:path on:site cancelled:cancelled error:&e];
    if (!items) NOTHING([self noted:e]);
    _entered = _sure = YES;
    return items;
}

- (MGItem *)itemAt:(NSString *)path error:(NSError **)error {
    NSArray<MGItem *> *all = [self list:path.stringByDeletingLastPathComponent cancelled:nil error:error];
    NSString *name = path.lastPathComponent.precomposedStringWithCanonicalMapping;
    for (MGItem *it in all) if ([it->name.precomposedStringWithCanonicalMapping isEqualToString:name]) return it;
    return nil;
}

- (BOOL)command:(NSArray<NSString *> *)commands path:(NSString *)path error:(NSError **)error {
    // Every command is a line of its own, so a name must not hold a second one.
    for (NSString *c in commands) if ([c rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].length) FAIL(MGError([NSString stringWithFormat:@"%@: %@", path.lastPathComponent, L(@"Invalid name.")]));
    MGSite *site = [self ready:error];
    if (!site) return NO;
    NSError *e = [self noted:[MGRemote command:commands on:site]];
    if (e) FAIL(e);
    return YES;
}
static NSString *From(NSString *path) { return [path hasPrefix:@"/"] ? [path substringFromIndex:1] : path; }

/// Many servers put a file in the place of another one without a word.
- (BOOL)isFree:(NSString *)path error:(NSError **)error {
    NSError *e;
    MGItem *there = [self itemAt:path error:&e];
    if (e) FAIL(e);
    if (there) FAIL(MGPosixError(EEXIST, path));
    return YES;
}

- (BOOL)makeFolder:(NSString *)path error:(NSError **)error {
    return [self isFree:path error:error] && [self command:@[[@"MKD " stringByAppendingString:From(path)]] path:path error:error];
}
- (BOOL)makeFile:(NSString *)path error:(NSError **)error {
    if (![self isFree:path error:error]) return NO;
    NSString *empty = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![MGFileOps createEmptyFile:empty error:error]) return NO;
    MGLoad *l = [MGLoad new];
    l->here = empty;
    l->there = path;
    l->mode = -1;
    MGJob *job = [MGJob new];
    __block BOOL good = NO;
    [self send:@[l] tally:[[MGTally alloc] initWithJob:job bytes:0 files:1] arrived:^(MGLoad *x) { good = YES; }];
    unlink(empty.fileSystemRepresentation);
    if (!good) { [job endWithDetail:@""]; FAIL(MGError(job.detail)); }
    return YES;
}
- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error {
    // Only other letters: servers that do not tell them apart would say that the name is taken.
    BOOL letters = [from caseInsensitiveCompare:to] == NSOrderedSame && ![from isEqualToString:to];
    if (!letters && ![self isFree:to error:error]) return NO;
    if (letters) for (MGItem *it in [self list:to.stringByDeletingLastPathComponent cancelled:nil error:nil]) if ([it->name isEqualToString:to.lastPathComponent]) FAIL(MGPosixError(EEXIST, to));
    return [self command:@[[@"RNFR " stringByAppendingString:From(from)], [@"RNTO " stringByAppendingString:From(to)]] path:from error:error];
}
- (BOOL)set:(NSString *)path mode:(int)mode error:(NSError **)error {
    return [self command:@[[NSString stringWithFormat:@"SITE CHMOD %03o %@", mode & 07777, From(path)]] path:path error:error];
}
- (BOOL)removeOne:(MGItem *)item error:(NSError **)error {
    BOOL folder = item->isFolder && !(item->attributes & MGAttrLink);
    return [self command:@[[folder ? @"RMD " : @"DELE " stringByAppendingString:From(item.path)]] path:item.path error:error];
}

/// Goes into every folder and asks where that is. A link that looks like a folder is deleted by RMD on some servers; a real folder
/// with something in it never is.
- (NSDictionary<NSString *, NSNumber *> *)standing:(NSArray<NSString *> *)folders care:(MGCare)care {
    enum { AtOnce = 100 };
    NSMutableDictionary<NSString *, NSNumber *> *all = [NSMutableDictionary dictionary];
    MGSite *site = [self ready:nil];
    if (!site) return all;
    NSString *entry = [MGRemote placesOf:@[] on:site].firstObject;
    if (![entry isKindOfClass:NSString.class] || ![entry hasPrefix:@"/"]) return all;
    NSMutableDictionary<NSString *, NSString *> *places = [NSMutableDictionary dictionary];
    void (^ask)(NSArray<NSString *> *, BOOL, void (^)(NSString *, id)) = ^(NSArray<NSString *> *paths, BOOL take, void (^said)(NSString *, id)) {
        for (NSUInteger at = 0; at < paths.count; at += AtOnce) {
            NSArray<NSString *> *some = [paths subarrayWithRange:NSMakeRange(at, MIN(AtOnce, paths.count - at))];
            NSMutableArray *commands = [NSMutableArray array];
            for (NSString *p in some) {
                NSString *whole = [entry stringByAppendingPathComponent:From(p)];
                if ([p rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].length) return;
                [commands addObject:@[whole, @(take)]];
            }
            NSArray *answers = [MGRemote placesOf:commands on:site];
            for (NSUInteger i = 0; i < some.count && i + 1 < answers.count; i++) said(some[i], answers[i + 1]);
        }
    };
    ask([NSSet setWithArray:[folders valueForKey:@"stringByDeletingLastPathComponent"]].allObjects, NO, ^(NSString *p, id place) { if (place != NSNull.null) places[p] = place; });
    ask(folders, care == MGCareDelete, ^(NSString *f, id place) {
        NSString *parent = places[f.stringByDeletingLastPathComponent];
        if ([place isEqual:@YES]) all[f] = @(MGStandingGone);
        else if (parent && [place isKindOfClass:NSString.class] && MGSameName([parent stringByAppendingPathComponent:f.lastPathComponent], place)) all[f] = @(MGStandingOwn);
    });
    return all;
}

- (void)remove:(NSArray<MGItem *> *)items job:(MGJob *)job {
    enum { AtOnce = 100 };
    // Signing in takes far longer than deleting, so many go in one call. What is still there afterwards could not be deleted.
    BOOL (^stop)(void) = ^BOOL { return ![job proceed]; };
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    for (MGItem *it in items) if (it->isFolder && !(it->attributes & MGAttrLink)) [folders addObject:it.path];
    NSArray<MGItem *> *inside = [self below:folders care:MGCareDelete cancelled:stop failed:^(NSString *f, NSError *e) { [job report:e]; }];
    if (stop()) return;
    NSArray<MGItem *> *all = [items arrayByAddingObjectsFromArray:inside];
    MGTally *tally = [[MGTally alloc] initWithJob:job bytes:0 files:all.count];
    // From the end: what is inside a folder comes after it.
    for (NSUInteger left = all.count; left && !stop();) {
        NSMutableArray<NSString *> *commands = [NSMutableArray array];
        NSUInteger from = left > AtOnce ? left - AtOnce : 0;
        for (NSUInteger i = left; i-- > from;) {
            MGItem *it = all[i];
            BOOL folder = it->isFolder && !(it->attributes & MGAttrLink);
            [commands addObject:[NSString stringWithFormat:@"*%@ %@", folder ? @"RMD" : @"DELE", From(it.path)]];
            [tally now:it->name];
        }
        NSError *e;
        if (![self command:commands path:all[from].path error:&e]) { [job report:e]; return; }
        for (NSUInteger i = from; i < left; i++) [tally fileDone];
        left = from;
    }
    if (stop() || job.errorCount) return;
    NSMutableDictionary<NSString *, NSMutableArray<MGItem *> *> *parents = [NSMutableDictionary dictionary];
    for (MGItem *it in items) [parents[it->directory] = parents[it->directory] ?: [NSMutableArray array] addObject:it];
    for (NSString *folder in parents) {
        NSArray *names = [[self list:folder cancelled:nil error:nil] valueForKey:@"name"];
        for (MGItem *it in parents[folder]) if ([names containsObject:it->name]) {
            NSError *e;
            if (![self removeOne:it error:&e]) [job report:e];
        }
    }
}

- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived { [self move:loads up:NO tally:tally arrived:arrived]; }
- (void)send:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived { [self move:loads up:YES tally:tally arrived:arrived]; }
- (void)move:(NSArray<MGLoad *> *)loads up:(BOOL)up tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    NSError *e;
    MGSite *site = [self ready:&e];
    if (!site) { for (MGLoad *l in loads) if (l->tells) l->error = e; if (!loads.firstObject->tells) [tally.job report:e]; return; }
    [MGRemote move:loads up:up on:site tally:tally arrived:arrived];
}

- (BOOL)overwrite:(MGLoad *)load error:(NSError **)error {
    MGSite *site = [self ready:error];
    if (!site) return NO;
    NSError *e = [self noted:[MGRemote overwrite:load on:site]];
    if (e) FAIL(e);
    return YES;
}

- (NSData *)start:(NSString *)path length:(NSUInteger)length error:(NSError **)error {
    MGSite *site = [self ready:error];
    return site ? [MGRemote start:path length:length on:site error:error] : nil;
}
@end
