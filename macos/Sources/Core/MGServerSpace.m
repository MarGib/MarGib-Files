#import "MGServerSpace.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGTools.h"
#import "MGTransfer.h"
#import <sys/stat.h>

@implementation MGServerSpace
@synthesize key = _key;

+ (instancetype)of:(MGServer *)server {
    MGServerSpace *s = (id)[MGSpaces of:server.key];
    if (!s) [MGSpaces add:s = [self new:server]];
    return s;
}

+ (instancetype)new:(MGServer *)server {
    MGServerSpace *s = [self new];
    s->_server = server;
    s->_key = server.key;
    return s;
}

+ (instancetype)at:(NSString *)path {
    id<MGSpace> s = [MGSpaces of:path];
    return [(id)s isKindOfClass:self] ? (id)s : nil;
}

+ (NSString *)pathOfAddress:(NSString *)address {
    NSString *kind = [address componentsSeparatedByString:@"://"].firstObject.lowercaseString;
    if (kind.length == address.length || ![@[@"sftp", @"ftps", @"ftp"] containsObject:kind]) return nil;
    NSString *rest = [address substringFromIndex:kind.length + 3], *folder = @"/";
    NSRange slash = [rest rangeOfString:@"/"];
    if (slash.location != NSNotFound) { folder = [rest substringFromIndex:slash.location]; rest = [rest substringToIndex:slash.location]; }
    MGSite *s = [MGSite new];
    NSRange at = [rest rangeOfString:@"@" options:NSBackwardsSearch];
    if (at.location != NSNotFound) {
        NSString *user = [[rest substringToIndex:at.location] componentsSeparatedByString:@":"].firstObject;   // never a password
        s.user = user.stringByRemovingPercentEncoding ?: user;
        rest = [rest substringFromIndex:NSMaxRange(at)];
    }
    NSRange colon = [rest rangeOfString:@":" options:NSBackwardsSearch];
    if (colon.location != NSNotFound && [rest substringFromIndex:NSMaxRange(colon)].integerValue > 0) {
        s.port = [rest substringFromIndex:NSMaxRange(colon)].integerValue;
        rest = [rest substringToIndex:colon.location];
    }
    if (!rest.length) return nil;
    s.protocol = kind.uppercaseString;
    s.host = rest;
    folder = (folder.stringByRemovingPercentEncoding ?: folder).stringByStandardizingPath;
    MGServer *server = [MGServer withKey:[MGServer keyOf:s]];
    return server ? [[self of:server] outside:folder] : nil;
}

- (MGItem *)now:(NSString *)path error:(NSError **)error {
    MGItem *it = [_server itemAt:[self inside:path] error:error];
    if (it) [self adopt:@[it]];
    return it;
}

- (void)search:(NSString *)folder name:(NSString *)name text:(NSString *)text limit:(NSUInteger)limit
     cancelled:(BOOL (^)(void))cancelled found:(void (^)(NSArray<MGItem *> *))found error:(NSError **)error {
    NSString *top = [self inside:folder];
    __block NSError *problem;
    NSArray<MGItem *> *all = [_server below:@[top] cancelled:cancelled failed:^(NSString *f, NSError *e) { if (MGIsLost(e) || [f isEqualToString:top]) problem = e; }];
    NSMutableArray<MGItem *> *hits = [NSMutableArray array];
    for (MGItem *it in all) if (!it->isFolder && [MGTools name:it->name fits:name] && (!text.length || (it->size > 0 && it->size <= MGTools.largestSearched))) [hits addObject:it];
    if (error) *error = problem;
    if (!text.length) {
        if (hits.count > limit) [hits removeObjectsInRange:NSMakeRange(limit, hits.count - limit)];
        [self adopt:hits];
        if (hits.count) found(hits);
        return;
    }
    __block NSUInteger total = 0;
    [_server many:hits.count do:^(NSUInteger i) {
        if (total >= limit || (cancelled && cancelled())) return;
        MGItem *it = hits[i];
        NSData *data = [self->_server start:[it->directory stringByAppendingPathComponent:it->name] length:it->size error:nil];
        if (!data || ![MGTools data:data containsText:text]) return;
        @synchronized (hits) { if (total++ >= limit) return; }
        [self adopt:@[it]];
        found(@[it]);
    }];
}

- (NSString *)inside:(NSString *)path { return path.length > _key.length ? [path substringFromIndex:_key.length] : @"/"; }
- (NSString *)outside:(NSString *)inside { return inside.length > 1 ? [_key stringByAppendingString:inside] : _key; }

- (NSString *)symbol { return @"network"; }
- (NSString *)titleOf:(NSString *)path { return path.length <= _key.length + 1 ? _server.title : path.lastPathComponent; }
- (NSString *)above:(NSString *)path { return path.length <= _key.length + 1 ? nil : path.stringByDeletingLastPathComponent; }
- (NSString *)waits { return nil; }
- (BOOL)isAlbum:(NSString *)path { return NO; }
- (NSString *)refuses:(MGNeed)need { return need == MGNeedRealPath ? L(@"This works only in folders of this computer.") : nil; }
- (NSString *)addressOf:(NSString *)path { return [_server addressOf:[self inside:path]]; }

- (NSMutableArray<MGItem *> *)list:(NSString *)path flat:(BOOL)flat cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSString *inside = [self inside:path];
    NSMutableArray<MGItem *> *items;
    if (flat) {
        __block NSError *problem;
        items = [NSMutableArray array];
        for (MGItem *it in [_server below:@[inside] cancelled:cancelled failed:^(NSString *folder, NSError *e) { if (MGIsLost(e) || [folder isEqualToString:inside]) problem = e; }]) if (!it->isFolder) [items addObject:it];
        if (problem) { if (error) *error = problem; return nil; }
    } else items = [_server list:inside cancelled:cancelled error:error];
    if (!items) return nil;
    [self adopt:items];
    if ([self above:path]) [items insertObject:[MGItem parentItemForDirectory:path remote:YES] atIndex:0];
    [MGDirectory updateSizeRatios:items];
    return items;
}

/// Gives items of the server the paths that panels know them by.
- (void)adopt:(NSArray<MGItem *> *)items {
    NSString *before, *after;
    for (MGItem *it in items) {
        if (it->directory != before) { before = it->directory; after = [self outside:before]; }
        it->directory = after;
    }
}

- (int64_t)freeAt:(NSString *)path { return [_server freeAt:[self inside:path]]; }

- (int64_t)measure:(NSString *)path cancelled:(BOOL (^)(void))cancelled {
    __block BOOL failed = NO;
    NSArray<MGItem *> *all = [_server below:@[[self inside:path]] cancelled:cancelled failed:^(NSString *folder, NSError *e) { if (MGIsLost(e)) failed = YES; }];
    if (!all || failed) return -1;
    int64_t size = 0;
    for (MGItem *it in all) if (!it->isFolder) size += it->size;
    return size;
}

enum { Quick = 50 << 20 };
- (BOOL)isQuick:(MGItem *)item { return item->sizeKnown && item->size <= Quick; }

- (BOOL)fetch:(MGItem *)item to:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGLoad *l = [MGLoad new];
    l->there = [self inside:item.path];
    l->here = [path stringByAppendingString:@".part"];
    l->size = item->size;
    l->modified = item->modified;
    l->mode = -1;
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    MGJob *job = [MGJob new];
    __block BOOL whole = NO, over = NO;
    // The job itself is not asked whether somebody still waits, so this does it.
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self->_server fetch:@[l] tally:[[MGTally alloc] initWithJob:job bytes:l->size files:1] arrived:^(MGLoad *x) { whole = YES; }];
        dispatch_semaphore_signal(done);
    });
    while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20))) if (!over && (job.problem || (cancelled && cancelled()))) { over = YES; [job cancel]; }
    if (whole && !rename(l->here.fileSystemRepresentation, path.fileSystemRepresentation)) return YES;
    unlink(l->here.fileSystemRepresentation);
    if (error && !(cancelled && cancelled())) { [job endWithDetail:@""]; *error = MGError(job.problem ?: job.errorCount ? job.detail : L(@"The server does not answer.")); }
    return NO;
}
- (NSData *)pictureOf:(MGItem *)item cancelled:(BOOL (^)(void))cancelled { return nil; }

- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived { [_server fetch:loads tally:tally arrived:arrived]; }

- (void)enter {}
- (void)leave {}
- (void)forget { [_server allow]; }

- (BOOL)makeFolder:(NSString *)path error:(NSError **)error { return [_server makeFolder:[self inside:path] error:error]; }
- (BOOL)makeFile:(NSString *)path error:(NSError **)error { return [_server makeFile:[self inside:path] error:error]; }
- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error { return [_server rename:[self inside:from] to:[self inside:to] error:error]; }
@end
