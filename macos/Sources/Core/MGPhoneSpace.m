#import "MGPhoneSpace.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGLine.h"
#import "MGLocalization.h"
#import <sys/stat.h>

/// The folder with everything; a real one cannot begin like this.
static NSString *const Album = @":media";

@interface MGBranch : NSObject {
@public
    NSMutableOrderedSet<NSString *> *folders;   // names
    NSMutableArray<MGPhoto *> *photos;
    int64_t size;
    time_t date;                                // the newest
}
@end
@implementation MGBranch
- (instancetype)init { if ((self = [super init])) { folders = [NSMutableOrderedSet orderedSet]; photos = [NSMutableArray array]; } return self; }
@end

@implementation MGPhoneSpace {
    NSArray<MGPhoto *> *_photos;                          // from which the tree was made
    NSDictionary<NSString *, MGBranch *> *_tree;
    NSString *_onlyStorage;                               // a phone with one storage shows at once what is in it
    NSArray<NSString *> *_journals;
    MGPast *_past;
    NSMapTable<MGJournal *, NSString *> *_places;
    int _guests;
}
@synthesize key = _key;

+ (NSString *)keyOf:(NSString *)identity { return [@"phone:" stringByAppendingString:[identity stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet] ?: @""]; }
+ (NSString *)identityOf:(NSString *)key { return [key substringFromIndex:6].stringByRemovingPercentEncoding ?: @""; }

- (instancetype)initWithSource:(id<MGPhotoSource>)source {
    if (!(self = [super init])) return nil;
    _source = source;
    _key = [MGPhoneSpace keyOf:source.identity];
    [(NSObject *)source addObserver:self forKeyPath:@"state" options:0 context:NULL];
    return self;
}
- (void)dealloc { [(NSObject *)_source removeObserver:self forKeyPath:@"state"]; }

- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:MGSpaceChanged object:self]; });
}

- (NSString *)symbol { return @"iphone"; }

- (NSString *)inside:(NSString *)path {
    NSString *inside = path.length > _key.length ? [path substringFromIndex:_key.length + 1] : @"";
    return [inside isEqualToString:Album] ? @"" : inside;
}

- (BOOL)isAlbum:(NSString *)path { return [path hasSuffix:[@"/" stringByAppendingString:Album]]; }

- (NSString *)titleOf:(NSString *)path { return [path isEqualToString:_key] ? _source.name : [self isAlbum:path] ? L(@"All photos and videos") : path.lastPathComponent; }

- (NSString *)above:(NSString *)path {
    if (path.length <= _key.length) return nil;
    NSString *above = path.stringByDeletingLastPathComponent;
    @synchronized (self) { return _onlyStorage && [above isEqualToString:[_key stringByAppendingPathComponent:_onlyStorage]] ? _key : above; }
}

- (NSString *)waits {
    MGPhoneState state = _source.state;
    if (state == MGPhoneAway) return [NSString stringWithFormat:L(@"Connect the phone “%@”. This folder then opens by itself."), _source.name];
    if (state == MGPhoneBusy) return L(@"Another program is using the phone");
    return MGPhoneMessage(state);
}

- (NSString *)refuses:(MGNeed)need {
    return need == MGNeedWrite ? L(@"Files on the phone cannot be changed from here. Copy them to the computer first.")
        : need == MGNeedMove && _source.mayDelete ? nil
        : need == MGNeedDelete || need == MGNeedMove ? L(@"Files on the phone cannot be deleted from here.") : L(@"This works only with files on the computer. Copy them from the phone first (F5).");
}

#pragma mark Folders

/// The folders of all photos. Made once for every list of the phone.
- (NSDictionary<NSString *, MGBranch *> *)tree {
    NSArray<MGPhoto *> *photos = _source.photos ?: @[];
    if (_tree && _photos == photos) return _tree;
    NSMutableDictionary<NSString *, MGBranch *> *tree = [NSMutableDictionary dictionaryWithObject:[MGBranch new] forKey:@""];
    MGBranch *last = nil;
    NSString *lastFolder = nil;
    for (MGPhoto *p in photos) {
        NSString *folder = p.folder;
        if (![folder isEqualToString:lastFolder]) {
            lastFolder = folder;
            last = tree[folder];
            for (NSString *at = folder; !tree[at]; at = at.stringByDeletingLastPathComponent) tree[at] = [MGBranch new];
            last = last ?: tree[folder];
        }
        [last->photos addObject:p];
    }
    [tree enumerateKeysAndObjectsUsingBlock:^(NSString *folder, MGBranch *branch, BOOL *stop) {
        if (folder.length) [tree[folder.stringByDeletingLastPathComponent]->folders addObject:folder.lastPathComponent];
        int64_t size = 0;
        time_t date = 0;
        for (MGPhoto *p in branch->photos) { size += MAX(0, p->size); date = MAX(date, p->date); }
        if (branch->photos.count) for (NSString *at = folder;; at = at.stringByDeletingLastPathComponent) {
            MGBranch *b = tree[at];
            b->size += size;
            b->date = MAX(b->date, date);
            if (!at.length) break;
        }
    }];
    MGBranch *top = tree[@""];
    NSString *only = top->folders.count == 1 && !top->photos.count ? top->folders.firstObject : nil;
    _onlyStorage = [only.uppercaseString isEqualToString:@"DCIM"] ? nil : only;
    _photos = photos;
    return _tree = tree;
}

- (MGItem *)folder:(NSString *)name in:(NSString *)directory branch:(MGBranch *)branch {
    MGItem *it = [MGItem itemWithName:name directory:directory folder:YES];
    it->isRemote = YES;
    it->isPackage = NO;
    it->kind = MGKindRemoteFolder;
    it->size = branch->size;
    it->sizeKnown = YES;
    it->modified = branch->date;
    return it;
}

- (MGItem *)file:(MGPhoto *)p {
    MGItem *it = [MGItem itemWithName:p->path.lastPathComponent directory:p.folder.length ? [_key stringByAppendingPathComponent:p.folder] : _key folder:NO];
    it->isRemote = YES;
    it->size = p->size == MGUnknownSize ? (int64_t)UINT32_MAX + 1 : p->size;
    it->sizeKnown = p->size != MGUnknownSize;
    it->modified = p->date;
    it->handle = p;
    it->copied = [self hasCopy:p];
    return it;
}

- (NSMutableArray<MGItem *> *)list:(NSString *)path flat:(BOOL)flat cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    @synchronized (self) {
        if (_source.state == MGPhoneReady) {
            NSDictionary<NSString *, MGBranch *> *tree = self.tree;
            NSString *inside = [self inside:path];
            [self readPast];
            if (flat || [self isAlbum:path]) {
                NSString *below = [inside stringByAppendingString:@"/"];
                [tree enumerateKeysAndObjectsUsingBlock:^(NSString *folder, MGBranch *branch, BOOL *stop) {
                    if (inside.length && ![folder isEqualToString:inside] && ![folder hasPrefix:below]) return;
                    for (MGPhoto *p in branch->photos) [items addObject:[self file:p]];
                }];
            } else {
                if (!inside.length) {
                    MGItem *all = [self folder:L(@"All photos and videos") in:path branch:tree[@""]];
                    all->leads = [_key stringByAppendingPathComponent:Album];
                    [items addObject:all];
                    if (_onlyStorage) inside = _onlyStorage;
                }
                MGBranch *here = tree[inside];
                NSString *directory = inside.length ? [_key stringByAppendingPathComponent:inside] : _key;
                for (NSString *name in here ? here->folders : nil) [items addObject:[self folder:name in:directory branch:tree[[inside stringByAppendingPathComponent:name]]]];
                for (MGPhoto *p in here ? here->photos : nil) [items addObject:[self file:p]];
            }
        }
    }
    dispatch_apply(items.count / 512 + 1, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t part) {
        for (NSUInteger i = part * 512; i < MIN(items.count, (part + 1) * 512); i++) [items[i] prepareSortKey];
    });
    NSString *above = [self above:path];
    if (above) {
        MGItem *parent = [MGItem parentItemForDirectory:path remote:YES];
        parent->leads = above;
        [items insertObject:parent atIndex:0];
    }
    [MGDirectory updateSizeRatios:items];
    return items;
}

- (NSArray<MGPhoto *> *)photosOf:(NSArray<MGItem *> *)items {
    NSMutableArray<MGPhoto *> *photos = [NSMutableArray array];
    @synchronized (self) {
        for (MGItem *it in items) {
            if (it->handle) { [photos addObject:it->handle]; continue; }
            NSString *inside = [self inside:it.path], *below = [inside stringByAppendingString:@"/"];
            for (MGPhoto *p in _photos) if (!inside.length || [p->path hasPrefix:below]) [photos addObject:p];
        }
    }
    return photos;
}

#pragma mark Copies

/// Reads the journals again only when they have changed.
- (void)readPast {
    NSMutableArray<NSString *> *now = [NSMutableArray array];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:MGJournal.folder error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        struct stat st;
        if (!lstat([MGJournal.folder stringByAppendingPathComponent:name].fileSystemRepresentation, &st)) [now addObject:[NSString stringWithFormat:@"%@ %lld %ld", name, st.st_size, st.st_mtimespec.tv_sec]];
    }
    if (!_past || ![now isEqual:_journals]) {
        _past = [[MGPast alloc] initWithJournals:[MGJournal allIn:MGJournal.folder] phone:_source.identity];
        _journals = now;
    }
    _places = [NSMapTable strongToStrongObjectsMapTable];
}

/// A copy that was deleted, or whose disk is not here, is none.
- (BOOL)hasCopy:(MGPhoto *)photo {
    for (MGCopy *c in [_past copiesOf:photo]) {
        if (!c.hasCopy || !c->place) continue;
        MGJournal *journal = [_past journalOf:c];
        NSString *place = [_places objectForKey:journal];
        if (!place) [_places setObject:place = [journal targetOn:MGCopyDisk.real] ?: @"" forKey:journal];
        struct stat st;
        if (place.length && !lstat([place stringByAppendingPathComponent:c->place].fileSystemRepresentation, &st) && S_ISREG(st.st_mode) && st.st_size == c->length) return YES;
    }
    return NO;
}

#pragma mark Contents

enum { Quick = 30 << 20 };
- (BOOL)isQuick:(MGItem *)item { return item->sizeKnown && item->size <= Quick && item->kind != MGKindVideo; }

- (BOOL)fetch:(MGItem *)item to:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGPhoto *p = item->handle;
    if (!p) return NO;
    MGLine *line = [MGLine to:_source];
    MGRank rank = [self isQuick:item] ? MGRankLook : MGRankLarge;
    NSString *part = [path stringByAppendingString:@".part"];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    int fd = open(part.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC | O_NOFOLLOW, 0600);
    if (fd < 0) { if (error) *error = MGPosixError(errno, part); return NO; }
    __block NSError *failure = nil;
    BOOL whole = p->size >= 0, given = NO;
    // Piece by piece, so that a copy gets its turn in between and nothing has to be broken off.
    for (int64_t at = 0; whole && at < p->size;) {
        @autoreleasepool {
            __block NSData *data = nil;
            given = ![line rank:rank unless:cancelled ask:^{ NSError *e = nil; data = [self->_source read:p at:at length:MIN(MGChunk, p->size - at) error:&e]; failure = e; }];
            whole = !given && data.length && (int64_t)data.length <= p->size - at;
            if (whole && write(fd, data.bytes, data.length) != (ssize_t)data.length) { failure = MGPosixError(errno, part); whole = NO; given = YES; }
            at += data.length;
        }
    }
    close(fd);
    // Some files the phone hands out only as a whole.
    if (!whole && !given && _source.state == MGPhoneReady) {
        __block BOOL came = NO;
        [line rank:rank unless:cancelled ask:^{ NSError *e = nil; came = [self->_source fetch:p to:part progress:nil error:&e]; failure = e; }];
        whole = came;
    }
    if (whole) {
        struct timespec times[2] = { { p->date, 0 }, { p->date, 0 } };
        if (p->date > 0) utimensat(AT_FDCWD, part.fileSystemRepresentation, times, 0);
        if (!rename(part.fileSystemRepresentation, path.fileSystemRepresentation)) return YES;
        failure = MGPosixError(errno, path);
    }
    unlink(part.fileSystemRepresentation);
    if (error && !(cancelled && cancelled())) *error = failure ?: MGError(self.waits ?: L(@"The phone did not send the file."));
    return NO;
}

- (NSData *)pictureOf:(MGItem *)item cancelled:(BOOL (^)(void))cancelled {
    if (!item->handle || ![(id)_source respondsToSelector:@selector(pictureOf:)]) return nil;
    __block NSData *data = nil;
    [[MGLine to:_source] rank:MGRankPicture unless:cancelled ask:^{ data = [self->_source pictureOf:item->handle]; }];
    return data;
}

#pragma mark Coming and going

- (void)enter { if (!_guests++) [_source open]; }
/// Not at once: whoever comes back within a minute finds the list still there.
- (void)leave {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 60 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (!--self->_guests) [self->_source close]; });
}
- (void)forget { if (![MGLine to:_source].copying) [_source reconnect]; }
@end
