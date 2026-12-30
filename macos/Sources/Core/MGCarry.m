#import "MGCarry.h"
#import "MGArchiveChange.h"
#import "MGCopyOrder.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import "MGServerSpace.h"
#import <fcntl.h>
#import <sys/stat.h>

#pragma mark One side

/// Where files come from, or go to: this Mac or a server. It remembers folders that it has read.
@interface MGSide : NSObject {
@public
    id<MGLoads> place;      // nil: this Mac
    MGServerSpace *space;   // the same when it is a server
    NSError *problem;       // the first folder that could not be read
    NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, MGItem *> *> *read;
    NSMutableDictionary<NSString *, NSError *> *closed;   // folders in doubt, which nobody opens
}
@end
static id<MGLoads> Loads(NSString *path) { id<MGSpace> s = [MGSpaces of:path]; return [(id)s conformsToProtocol:@protocol(MGLoads)] ? (id<MGLoads>)s : nil; }

@implementation MGSide
+ (instancetype)of:(NSString *)path { MGSide *s = [self new]; s->space = [MGServerSpace at:path]; s->place = Loads(path); s->read = [NSMutableDictionary dictionary]; s->closed = [NSMutableDictionary dictionary]; return s; }

static NSString *Plain(NSString *name) { return name.precomposedStringWithCanonicalMapping; }

/// Of a link on this Mac, the file it leads to is what travels.
static MGItem *Known(MGItem *it) {
    struct stat st;
    if (!it || !(it->attributes & MGAttrLink) || it->isFolder) return it;
    if (stat(it.path.fileSystemRepresentation, &st)) { it->broken = YES; return it; }
    it->size = st.st_size;
    it->modified = st.st_mtime;
    return it;
}

/// The items of a folder by their names. Paths are those of panels.
- (NSMutableDictionary<NSString *, MGItem *> *)inside:(NSString *)folder {
    NSMutableDictionary<NSString *, MGItem *> *all = read[folder];
    if (all) return all;
    if (closed[folder]) { problem = closed[folder]; return nil; }
    NSError *e;
    NSArray<MGItem *> *items = place ? [place list:folder flat:NO cancelled:nil error:&e] : [MGDirectory list:folder showHidden:YES error:&e];
    if (!items || (!place && e)) { problem = problem ?: e; if (!items) return nil; }
    all = [NSMutableDictionary dictionaryWithCapacity:items.count];
    for (MGItem *it in items) if (!it->isParent) all[Plain(it->name)] = place ? it : Known(it);
    return read[folder] = all;
}

/// What has this path; nil when nothing has it.
- (MGItem *)at:(NSString *)path {
    if (!place) return Known([MGItem itemAtPath:path]);
    if (path.length <= place.key.length + 1) return nil;
    return [self inside:path.stringByDeletingLastPathComponent][Plain(path.lastPathComponent)];
}
@end

static BOOL IsLink(MGItem *it) { return (it->attributes & MGAttrLink) != 0; }

#pragma mark The plan

/// A file and where it goes.
@interface MGFreight : NSObject {
@public
    MGItem *from;
    NSString *to, *temp;
    MGItem *old;       // what it replaces
    MGLoad *load;
}
@end
@implementation MGFreight
@end

@interface MGCarrier : NSObject {
@public
    MGJob *job;
    BOOL move;
    MGArchiveSpace *leaves;                              // files go away from this archive once all of them have arrived
    MGConflict conflict;
    MGCopyOrder *order;                                  // nil for a plain copy
    MGSide *source, *target;
    NSMutableArray<MGFreight *> *files;
    NSMutableArray<NSString *> *folders;                 // to make, each before those inside it
    NSMutableDictionary<NSString *, NSNumber *> *dates;  // of these folders
    NSMutableArray<MGItem *> *emptied;                   // folders whose files all go away with a move, each before those inside it
    NSMutableSet<NSString *> *made;                      // paths on this Mac that the plan has given away, without regard to capitals
    NSMutableArray<NSString *> *tops;                    // new things in folders that were there before: what Undo takes back
    NSMutableDictionary<NSString *, NSNumber *> *twins;  // pairs of folders, and whether they are one
    int64_t bytes;
}
@end

@implementation MGCarrier

static BOOL MakeFolder(MGSide *side, NSString *path, NSError **error) {
    if (side->space) return [side->space makeFolder:path error:error];
    if (!mkdir(path.fileSystemRepresentation, 0700)) return YES;
    if (error) *error = MGPosixError(errno, path.stringByDeletingLastPathComponent);
    return NO;
}
static BOOL TakeFolder(MGSide *side, NSString *path) {
    if (!side->space) return [MGFileOps take:path];
    MGItem *it = [MGItem itemWithName:path.lastPathComponent directory:[side->space inside:path.stringByDeletingLastPathComponent] folder:YES];
    return [side->space.server removeOne:it error:nil];
}

/// Whether an item stays because its name is taken by itself: two connections, or a link, can lead to one folder. Its original would
/// be deleted after the copy, and that is the only one. Asked before anything is moved to a name that is taken.
- (BOOL)stays:(MGItem *)it at:(NSString *)to {
    NSString *from = it->directory, *there = to.stringByDeletingLastPathComponent, *pair = [NSString stringWithFormat:@"%@\n%@", from, there];
    __block NSError *e;
    if (!twins[pair]) twins[pair] = @([MGFileOps make:^BOOL(NSString *n) { NSError *x; BOOL good = MakeFolder(self->target, [there stringByAppendingPathComponent:n], &x); e = x; return good; }
        other:^MGTwins(NSString *n) { return !self->source->space ? [MGFileOps folder:from has:n] : TakeFolder(self->source, [from stringByAppendingPathComponent:n]) ? MGTwinsYes : MGTwinsNo; }
        take:^BOOL(NSString *n) { return TakeFolder(self->target, [there stringByAppendingPathComponent:n]); }]);
    MGTwins one = twins[pair].unsignedCharValue;
    if (one == MGTwinsDoubt) [job report:e ?: MGPosixError(EACCES, there)];
    return one != MGTwinsNo;
}

- (void)report:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2) {
    va_list list;
    va_start(list, format);
    NSString *text = [[NSString alloc] initWithFormat:format arguments:list];
    va_end(list);
    [job report:MGError(text)];
}

/// A name is taken, or macOS may not know yet that it is.
- (BOOL)isTaken:(NSString *)to by:(MGItem *)old { return old || (!target->space && [MGFileOps isFar:to.stringByDeletingLastPathComponent]); }

/// Letters with accents as other systems write them: in one piece. What is on a server already keeps its name.
- (NSString *)nameOf:(MGItem *)it { return target->space && !source->space ? Plain(it->name) : it->name; }

/// Disks of a Mac mostly do not tell "A" from "a", servers do.
- (NSString *)unused:(NSString *)path like:(MGItem *)it {
    if (target->space) return path;
    NSString *(^key)(NSString *) = ^(NSString *p) { return Plain(p).lowercaseString; };
    if ([made containsObject:key(path)]) path = [MGFileOps freePathFor:path like:it->isFolder ? NSTemporaryDirectory() : @"" taken:^BOOL(NSString *p) { return [self->made containsObject:key(p)] || [MGFileOps exists:p]; }];
    [made addObject:key(path)];
    return path;
}

/// A name beside the one that is taken.
- (NSString *)beside:(NSString *)to like:(MGItem *)it {
    __weak MGSide *t = target;
    NSMutableSet<NSString *> *given = made;
    return [MGFileOps freePathFor:to like:it->isFolder ? NSTemporaryDirectory() : @"" taken:^BOOL(NSString *p) { return [t at:p] != nil || [given containsObject:Plain(p).lowercaseString]; }];
}

/// Decides about one item and what is inside it. YES when all of it will arrive.
- (BOOL)plan:(MGItem *)it to:(NSString *)to fresh:(BOOL)fresh depth:(int)depth {
    enum { Deepest = 200 };
    if (![job proceed]) return NO;
    if (!it->isFolder && order.only && ![order.only fits:it]) return NO;
    if (it->broken) { [self report:L(@"%@ is a link that leads nowhere and was skipped."), it->name]; return NO; }
    if (it->isFolder && IsLink(it)) { [self report:L(@"%@ is a link to a folder and was skipped."), it->name]; return NO; }
    MGItem *old = fresh ? nil : [target at:to];
    MGConflict answer = conflict;
    if (old && order && !(it->isFolder && old->isFolder)) {
        answer = [order answerAt:to mixed:it->isFolder != old->isFolder];
        if (answer == MGConflictSkip) return NO;
        if (answer == MGConflictKeepBoth) {
            if (move && [self stays:it at:to]) return NO;
            to = [self beside:to like:it];
            if (target->space) [made addObject:Plain(to).lowercaseString];
            old = nil;
        }
    }
    if (old && it->isFolder != old->isFolder) { [self report:L(@"%@: a file and a folder have the same name"), it->name]; return NO; }
    // What it leads to is somewhere else.
    if (old && it->isFolder && !target->space && IsLink(old)) { [self report:L(@"%@: a file and a folder have the same name"), it->name]; return NO; }
    if (!old || !it->isFolder) {
        if (old && (answer == MGConflictSkip || (answer == MGConflictReplaceOlder && !MGIsOlder(old->modified, it->modified)))) return NO;
        if (move && !fresh && [self isTaken:to by:old] && [self stays:it at:to]) return NO;
        if (!old) to = [self unused:to like:it];
        if (!old && !fresh) [tops addObject:to];
    }
    if (old && old->name != to.lastPathComponent) to = [to.stringByDeletingLastPathComponent stringByAppendingPathComponent:old->name];   // the accents may be written another way
    if (!it->isFolder) {
        MGFreight *f = [MGFreight new];
        f->from = it;
        f->to = to;
        f->old = old;
        [files addObject:f];
        bytes += it->size;
        return YES;
    }
    if (old && move && [self stays:it at:to]) return NO;
    NSUInteger before = files.count, way = folders.count, new = tops.count;
    if (!old) { [folders addObject:to]; if (it->modified > 0) dates[to] = @(it->modified); }
    NSUInteger place = emptied.count;
    if (move) [emptied addObject:it];
    BOOL all = depth < Deepest;
    if (all) {
        NSMutableDictionary<NSString *, MGItem *> *inside = [source inside:it.path];
        if (!inside) { [job report:source->problem ?: MGPosixError(EACCES, it.path)]; source->problem = nil; all = NO; }
        for (MGItem *child in [inside.allValues sortedArrayUsingComparator:^(MGItem *a, MGItem *b) { return [a->name compare:b->name options:NSLiteralSearch]; }])
            @autoreleasepool { if (![self plan:child to:[to stringByAppendingPathComponent:[self nameOf:child]] fresh:!old depth:depth + 1]) all = NO; }
    }
    if (order.only) {
        all = NO;   // the folder itself stays, and it is only made there for files
        if (files.count == before) {
            for (NSUInteger i = way; i < folders.count; i++) [dates removeObjectForKey:folders[i]];
            [folders removeObjectsInRange:NSMakeRange(way, folders.count - way)];
            if (!old && !fresh) [tops removeObjectsInRange:NSMakeRange(new - 1, tops.count - new + 1)];
        }
    }
    if (move && !all) [emptied removeObjectAtIndex:place];
    return all;
}

- (void)readBelow:(NSArray<MGItem *> *)items {
    if (![source->place respondsToSelector:@selector(below:cancelled:error:)]) return;
    MGJob *j = job;
    for (MGItem *it in items) {
        if (!it->isFolder || IsLink(it)) continue;
        NSArray<MGItem *> *all = [source->place below:it.path cancelled:^BOOL { return ![j proceed]; } error:nil];
        if (!all) continue;   // asked again, and then it says why
        source->read[it.path] = [NSMutableDictionary dictionary];
        for (MGItem *f in all) {
            NSMutableDictionary *folder = source->read[f->directory] ?: (source->read[f->directory] = [NSMutableDictionary dictionary]);
            folder[Plain(f->name)] = f;
            if (f->isFolder && !f->ignored && !source->read[f.path]) source->read[f.path] = [NSMutableDictionary dictionary];
        }
    }
}

/// Reads all folders of the server at once, several at a time, before the plan asks for them one by one.
- (void)readAhead:(NSArray<MGItem *> *)items {
    MGServerSpace *space = source->space;
    if (!space) { [self readBelow:items]; return; }
    NSMutableArray<NSString *> *tops_ = [NSMutableArray array];
    for (MGItem *it in items) if (it->isFolder && !IsLink(it)) [tops_ addObject:[space inside:it.path]];
    if (!tops_.count) return;
    NSMutableSet<NSString *> *unread = [NSMutableSet set];
    MGJob *j = job;
    NSMutableDictionary<NSString *, NSError *> *closed = source->closed;
    NSArray<MGItem *> *all = [space.server below:tops_ care:move ? MGCareMove : MGCareNone cancelled:^BOOL { return ![j proceed]; } failed:^(NSString *folder, NSError *e) {
        [unread addObject:folder];
        if (e.code == MGSftpElsewhere) closed[[space outside:folder]] = e;
    }];
    NSMutableDictionary *read = source->read;
    for (NSString *t in tops_) read[[space outside:t]] = [NSMutableDictionary dictionary];
    for (MGItem *it in all) if (it->isFolder && !IsLink(it)) read[[space outside:it.path]] = [NSMutableDictionary dictionary];
    for (MGItem *it in all) {
        it->directory = [space outside:it->directory];
        read[it->directory][Plain(it->name)] = it;
    }
    for (NSString *f in unread) [read removeObjectForKey:[space outside:f]];   // asked again, and then it says why
}

#pragma mark Doing it

- (void)run:(NSArray<NSString *> *)paths to:(NSString *)folder {
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    for (NSString *p in paths) {
        MGItem *it = [source at:p];
        if (it) [items addObject:it];
        else { [job report:source->problem ?: MGPosixError(ENOENT, p)]; if (source->problem) return; }
    }
    job.current = folder.lastPathComponent;
    BOOL oneServer = source->space && source->space == target->space;
    if (order && ![self makeWayTo:folder]) return;
    if (![target inside:folder]) { [job report:target->problem ?: MGPosixError(ENOENT, folder)]; return; }
    if (oneServer && move) { if (order.only) [self readAhead:items]; [self renameAll:items to:folder]; return; }

    [self readAhead:items];
    NSMutableArray<MGItem *> *whole = [NSMutableArray array];   // chosen by the user, and nothing of it stays
    NSMutableSet<NSString *> *taken = [NSMutableSet set];
    NSUInteger index = 0;
    for (MGItem *it in items) {
        if (![job proceed]) return;
        NSString *path = it.path, *to = [folder stringByAppendingPathComponent:order.names ? order.names[index] : [self nameOf:it]];
        index++;
        if (oneServer && it->isFolder && ([folder isEqualToString:path] || [folder hasPrefix:[path stringByAppendingString:@"/"]])) { [self report:L(@"%@: cannot copy a folder into itself"), it->name]; continue; }
        BOOL both = !order && conflict == MGConflictKeepBoth;
        if (move && both && [self isTaken:to by:[target at:to]] && [self stays:it at:to]) continue;
        // Of two files with one name that arrive together, from different folders, both stay.
        BOOL twice = [taken containsObject:Plain(to)];
        if (both || twice || (oneServer && [to isEqualToString:path])) {
            __weak MGSide *t = target;
            BOOL (^there)(NSString *) = ^BOOL(NSString *p) { return [taken containsObject:Plain(p)] || [t at:p] != nil; };
            to = [MGFileOps freePathFor:to like:it->isFolder ? NSTemporaryDirectory() : @"" taken:there];
        }
        [taken addObject:Plain(to)];
        if ([self plan:it to:to fresh:NO depth:0]) [whole addObject:it];
    }
    if (![self hasRoomIn:folder]) return;

    MGTally *tally = [[MGTally alloc] initWithJob:job bytes:bytes files:files.count];
    if (![self makeFolders]) return;
    NSMutableSet<MGFreight *> *arrived = [NSMutableSet set];
    void (^there)(MGFreight *) = ^(MGFreight *f) { @synchronized (arrived) { [arrived addObject:f]; } };
    if (!source->place) [self send:files tally:tally arrived:there];
    else if (!target->space) [self fetch:files into:folder tally:tally arrived:there];
    else [self pass:files tally:tally arrived:there];

    if (!target->space) for (NSString *f in dates) {   // last, because every new file changes them
        struct timespec times[2] = { { 0, UTIME_NOW }, { dates[f].longLongValue, 0 } };
        utimensat(AT_FDCWD, f.fileSystemRepresentation, times, 0);
    }
    if (leaves) [self dropPacked:arrived whole:whole folder:folder];
    if (move) [self dropOriginals:arrived whole:whole folder:folder];
    // A move cannot be taken back: that would throw away the only copy.
    else if (!target->space) for (NSString *t in tops) if ([MGFileOps exists:t]) [job.action created:t];
}

/// The folder that everything goes to, with those on the way to it.
- (BOOL)makeWayTo:(NSString *)folder {
    MGServerSpace *space = target->space;
    BOOL (^there)(void) = ^BOOL { MGItem *it = space ? [self->target at:folder] : nil; return it ? it->isFolder : !space && [MGFileOps isFolder:folder]; };
    if ((space && folder.length <= space.key.length + 1) || there()) return YES;
    target->problem = nil;   // of a folder that is not there
    NSString *above = folder.stringByDeletingLastPathComponent;
    if (above.length < folder.length && (!space || above.length >= space.key.length) && ![self makeWayTo:above]) return NO;
    [target->read removeAllObjects];
    if (there()) return YES;
    target->problem = nil;
    NSError *e;
    if (!MakeFolder(target, folder, &e)) { [job report:e]; return NO; }
    if (!space) chmod(folder.fileSystemRepresentation, 0755);
    [target->read removeAllObjects];
    [job.action madeFolder:folder];
    return YES;
}

- (BOOL)hasRoomIn:(NSString *)folder {
    int64_t room = -1;
    if (target->space) room = [target->space freeAt:folder];
    else {
        NSNumber *n;
        [[NSURL fileURLWithPath:folder] getResourceValue:&n forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
        if (!n.longLongValue) [[NSURL fileURLWithPath:folder] getResourceValue:&n forKey:NSURLVolumeAvailableCapacityKey error:nil];
        if (n) room = n.longLongValue;
    }
    if (room < 0 || bytes <= room) return YES;
    [self report:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(bytes), MGFormatBytes(room)];
    return NO;
}

- (BOOL)makeFolders {
    for (NSString *f in folders) {
        if (![job proceed]) return NO;
        NSError *e;
        if (target->space) { if ([target->space makeFolder:f error:&e]) continue; }
        else if (!mkdir(f.fileSystemRepresentation, 0777)) continue;
        else e = MGPosixError(errno, f);
        [job report:e];
        return NO;
    }
    return YES;
}

static MGLoad *Load(NSString *there, NSString *here, MGItem *it) {
    MGLoad *l = [MGLoad new];
    l->there = there;
    l->here = here;
    l->item = it;
    l->size = it->size;
    l->modified = it->modified;
    l->mode = it->isRemote ? it->mode : -1;
    return l;
}

- (void)send:(NSArray<MGFreight *> *)some tally:(MGTally *)tally arrived:(void (^)(MGFreight *))arrived {
    MGServerSpace *space = target->space;
    NSMapTable<MGLoad *, MGFreight *> *all = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray<MGLoad *> *loads = [NSMutableArray array];
    for (MGFreight *f in some) {
        MGLoad *l = Load([space inside:f->to], f->temp ?: f->from.path, f->from);
        l->replaces = f->old != nil;
        l->mode = f->old ? f->old->mode : -1;
        [all setObject:f forKey:l];
        [loads addObject:l];
    }
    [space.server send:loads tally:tally arrived:^(MGLoad *l) { arrived([all objectForKey:l]); }];
}

- (void)fetch:(NSArray<MGFreight *> *)some into:(NSString *)folder tally:(MGTally *)tally arrived:(void (^)(MGFreight *))arrived {
    id<MGLoads> space = source->place;
    NSMapTable<MGLoad *, MGFreight *> *all = [NSMapTable strongToStrongObjectsMapTable];
    NSMutableArray<MGLoad *> *loads = [NSMutableArray array];
    NSUInteger top = folder.pathComponents.count + 1;
    for (MGFreight *f in some) {
        // Under another name until it is complete, so that a broken connection never leaves half a file.
        MGLoad *l = Load([space inside:f->from.path], [f->to.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]], f->from);
        l->deep = (int)(f->to.pathComponents.count - top);
        [all setObject:f forKey:l];
        [loads addObject:l];
    }
    MGJob *j = job;
    [space fetch:loads tally:tally arrived:^(MGLoad *l) {
        MGFreight *f = [all objectForKey:l];
        NSError *e;
        @synchronized (all) {   // the list of what was done is not made for many threads
            NSString *aside, *trash;
            if (f->old && !(trash = [MGFileOps trash:f->to error:nil])) {
                aside = [l->here stringByAppendingString:@".old"];
                if (![MGFileOps rename:f->to to:aside error:nil]) aside = nil;
            }
            BOOL came = [MGFileOps rename:l->here to:f->to error:&e];
            if (!came && self->order && !f->old && [MGFileOps exists:f->to]) {   // it appeared after the answer
                NSString *free = [MGFileOps freePathFor:f->to];
                if ((came = [MGFileOps rename:l->here to:free error:&e])) {
                    [self->order isLate:f->to.lastPathComponent];
                    if (!self->move) [j.action created:free];
                    f->to = free;
                }
            }
            if (came) {
                if (trash) [j.action trashed:f->to to:trash];
                if (f->old && !self->move) [j.action created:f->to];
                if (aside) unlink(aside.fileSystemRepresentation);
                arrived(f);
                return;
            }
            if (trash) [MGFileOps rename:trash to:f->to error:nil];
            if (aside) [MGFileOps rename:aside to:f->to error:nil];
            [j report:e];
        }
        unlink(l->here.fileSystemRepresentation);
    }];
    for (MGLoad *l in loads) unlink(l->here.fileSystemRepresentation);   // of those that did not arrive
}

/// From a server to a server. One server copies by itself when it can; otherwise the files go over this Mac, a few at a time.
- (void)pass:(NSArray<MGFreight *> *)some tally:(MGTally *)tally arrived:(void (^)(MGFreight *))arrived {
    enum { MostFiles = 200 };
    const int64_t mostBytes = 64 << 20;
    if (source->space == target->space && source->space.server.copies) {
        MGServerSpace *space = source->space;
        BOOL plain = YES;
        for (MGFreight *f in some) if (f->old) plain = NO;   // a file is replaced by the way that keeps the old one until the end
        if (plain) {
            for (MGFreight *f in some) {
                if (![job proceed]) return;
                [tally now:f->from->name];
                NSError *e;
                if ([space.server copy:[space inside:f->from.path] to:[space inside:f->to] size:f->from->size tally:tally error:&e]) { [tally fileDone]; arrived(f); }
                else if (e && job.state != MGJobCancelled) [job report:e];
            }
            return;
        }
    }
    NSString *place = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"margib-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (mkdir(place.fileSystemRepresentation, 0700)) { [job report:MGPosixError(errno, place)]; return; }
    tally.weight = 0.5;
    for (NSUInteger at = 0; at < some.count && [job proceed];) {
        @autoreleasepool {
            NSUInteger end = at;
            for (int64_t size = 0; end < some.count && end - at < MostFiles && (end == at || size + some[end]->from->size <= mostBytes); end++) size += some[end]->from->size;
            NSNumber *room;
            [[NSURL fileURLWithPath:place] getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
            if (room && end == at + 1 && some[at]->from->size > room.longLongValue) { [self report:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(some[at]->from->size), MGFormatBytes(room.longLongValue)]; break; }
            NSMapTable<MGLoad *, MGFreight *> *all = [NSMapTable strongToStrongObjectsMapTable];
            NSMutableArray<MGLoad *> *loads = [NSMutableArray array];
            NSMutableSet<MGFreight *> *here = [NSMutableSet set];
            for (NSUInteger i = at; i < end; i++) {
                MGFreight *f = some[i];
                f->temp = [place stringByAppendingPathComponent:@(i).stringValue];
                MGLoad *l = Load([source->place inside:f->from.path], f->temp, f->from);
                l->deep = -1;
                [all setObject:f forKey:l];
                [loads addObject:l];
            }
            // Counted as done only at the other end.
            MGTally *half = [tally half];
            [source->place fetch:loads tally:half arrived:^(MGLoad *l) { @synchronized (here) { [here addObject:[all objectForKey:l]]; } }];
            NSMutableArray<MGFreight *> *ready = [NSMutableArray array];
            for (NSUInteger i = at; i < end; i++) if ([here containsObject:some[i]]) [ready addObject:some[i]];
            if (ready.count && [job proceed]) [self send:ready tally:tally arrived:arrived];
            for (NSUInteger i = at; i < end; i++) unlink(some[i]->temp.fileSystemRepresentation);
            at = end;
        }
    }
    [NSFileManager.defaultManager removeItemAtPath:place error:nil];
}

#pragma mark Moving

/// Within one server nothing travels: the files only get another name.
- (void)renameAll:(NSArray<MGItem *> *)items to:(NSString *)folder {
    MGTally *tally = [[MGTally alloc] initWithJob:job bytes:0 files:items.count];
    NSUInteger index = 0;
    for (MGItem *it in items) {
        if (![job proceed]) return;
        NSString *path = it.path, *to = [folder stringByAppendingPathComponent:order.names ? order.names[index] : it->name];
        index++;
        [tally now:it->name];
        if ([folder isEqualToString:path] || [folder hasPrefix:[path stringByAppendingString:@"/"]]) { [self report:L(@"%@: cannot copy a folder into itself"), it->name]; continue; }
        if (![to isEqualToString:path] && !([target at:to] && [self stays:it at:to])) [self rename:it to:to keep:!order && conflict == MGConflictKeepBoth];
        [tally fileDone];
    }
}

/// Whether any file inside is wanted.
- (BOOL)anyIn:(MGItem *)it {
    if (!it->isFolder || IsLink(it)) return [order.only fits:it];
    for (MGItem *child in [source inside:it.path].allValues) if ([self anyIn:child]) return YES;
    return NO;
}

- (BOOL)rename:(MGItem *)it to:(NSString *)to keep:(BOOL)keep {
    if (![job proceed]) return NO;
    MGServerSpace *space = target->space;
    BOOL some = order.only != nil;
    if (some && ![self anyIn:it]) return NO;
    MGItem *old = [target at:to];
    NSError *e;
    MGConflict answer = conflict;
    if (old && order && !(it->isFolder && old->isFolder)) {
        answer = [order answerAt:to mixed:it->isFolder != old->isFolder];
        keep = answer == MGConflictKeepBoth;
        if (keep && [self stays:it at:to]) return NO;
    }
    if (some && !old && it->isFolder && !IsLink(it)) {   // only a part of it goes
        if (![space makeFolder:to error:&e]) { [job report:e]; return NO; }
        [job.action madeFolder:to];
        old = [MGItem itemWithName:to.lastPathComponent directory:to.stringByDeletingLastPathComponent folder:YES];
        target->read[to] = [NSMutableDictionary dictionary];
    }
    if (old && !keep && [self stays:it at:to]) return NO;
    if (old && keep) {
        __weak MGSide *t = target;
        to = [MGFileOps freePathFor:to like:it->isFolder ? NSTemporaryDirectory() : @"" taken:^BOOL(NSString *p) { return [t at:p] != nil; }];
        old = nil;
    }
    if (old && it->isFolder && old->isFolder && !IsLink(it) && !IsLink(old)) {
        NSString *from = [space inside:it.path];
        if ([space.server standing:@[from] care:MGCareMove][from].unsignedCharValue != MGStandingOwn) { [job report:[space.server elsewhere:from]]; return NO; }
        NSDictionary<NSString *, MGItem *> *inside = [source inside:it.path].copy;
        if (!inside) { [job report:source->problem ?: MGPosixError(EACCES, it.path)]; source->problem = nil; return NO; }
        BOOL all = YES;
        for (MGItem *child in inside.allValues) if (![self rename:child to:[to stringByAppendingPathComponent:child->name] keep:NO]) all = NO;
        MGItem *empty = [MGItem itemWithName:it->name directory:[space inside:it->directory] folder:YES];
        if (some) return NO;
        if (all && ![space.server removeOne:empty error:&e]) { [job report:e]; return NO; }
        return all;
    }
    if (old) {
        // A link never takes the place of a real folder, nor the other way round.
        if (it->isFolder != old->isFolder || (it->isFolder && IsLink(it) != IsLink(old))) { [self report:L(@"%@: a file and a folder have the same name"), it->name]; return NO; }
        if (answer == MGConflictSkip || (answer == MGConflictReplaceOlder && !MGIsOlder(old->modified, it->modified))) return NO;
        // The old one steps aside until the new one has its name.
        NSString *aside = [to.stringByDeletingLastPathComponent stringByAppendingPathComponent:[NSString stringWithFormat:@".mg-%016llx.old", (unsigned long long)arc4random() << 32 | arc4random()]];
        // A link in the place of the file that it leads to would lead to itself, and some servers do not say what is a link.
        BOOL (^has)(void) = ^BOOL { return !it->size || it->isFolder || it->broken || [space.server start:[space inside:it.path] length:1 error:nil].length; };
        if (!has()) { [job report:MGPosixError(EACCES, it.path)]; return NO; }
        if (![space rename:to to:aside error:&e]) { [job report:e]; return NO; }
        if (!has()) {
            [space rename:aside to:to error:nil];
            [self report:L(@"%@: source and destination are the same"), it->name];
            return NO;
        }
        if (![space rename:it.path to:to error:&e]) { [space rename:aside to:to error:nil]; [job report:e]; return NO; }
        MGItem *gone = [MGItem itemWithName:aside.lastPathComponent directory:[space inside:aside.stringByDeletingLastPathComponent] folder:NO];
        if (![space.server removeOne:gone error:&e]) [job report:e];
        return YES;
    }
    if (![space rename:it.path to:to error:&e]) { [job report:e]; return NO; }
    [job.action moved:it.path to:to];
    [target inside:to.stringByDeletingLastPathComponent][Plain(to.lastPathComponent)] = it;
    return YES;
}

/// From an archive nothing goes away unless everything has arrived.
- (void)dropPacked:(NSSet<MGFreight *> *)arrived whole:(NSArray<MGItem *> *)whole folder:(NSString *)folder {
    if (!files.count && !whole.count) return;
    int failed = target->space ? 0 : sync_volume_np(folder.fileSystemRepresentation, SYNC_VOLUME_WAIT);
    if (failed && failed != ENOTSUP && failed != EINVAL && failed != ENOSYS && failed != ENOTTY) [job report:MGPosixError(failed, folder)];
    if (![job proceed]) return;
    if (arrived.count < files.count || job.errorCount) { [self report:@"%@", L(@"Not everything was copied, so nothing was removed from the archive.")]; return; }
    MGArchiveChange *change = [MGArchiveChange of:leaves job:job];
    for (MGItem *it in whole) [change remove:[leaves inside:it.path]];
    for (MGFreight *f in files) [change remove:[leaves inside:f->from.path]];
    NSError *e;
    if (![change commit:&e] && job.state != MGJobCancelled) [job report:e];
}

/// An original goes away only when its copy is safe, and when it is still the same file.
- (void)dropOriginals:(NSSet<MGFreight *> *)arrived whole:(NSArray<MGItem *> *)whole folder:(NSString *)folder {
    if (!arrived.count && !emptied.count) return;
    if (source->space) {
        // The new files may still be only in the memory of the Mac.
        int failed = sync_volume_np(folder.fileSystemRepresentation, SYNC_VOLUME_WAIT);
        if (!target->space && failed && failed != ENOTSUP && failed != EINVAL && failed != ENOSYS && failed != ENOTTY) { [job report:MGPosixError(failed, folder)]; return; }
        MGServerSpace *space = source->space;
        MGSide *now = [MGSide of:space.key];
        for (MGFreight *f in files) {
            if (![arrived containsObject:f]) continue;
            if (![job proceed]) return;
            MGItem *it = f->from, *here = [now at:it.path];
            if (!here) continue;
            struct stat st;
            BOOL there = target->space || (!lstat(f->to.fileSystemRepresentation, &st) && (st.st_size == it->size || IsLink(it)));
            NSError *e;
            if (!there || here->size != it->size || here->modified != it->modified) { [self report:L(@"%@ changed while it was being moved. The original stays."), it->name]; continue; }
            MGItem *one = [MGItem itemWithName:it->name directory:[space inside:it->directory] folder:NO];
            if (![space.server removeOne:one error:&e]) [job report:e];
        }
        if (arrived.count < files.count || job.errorCount) return;
        for (MGItem *it in emptied.reverseObjectEnumerator) {
            NSError *e;
            MGItem *one = [MGItem itemWithName:it->name directory:[space inside:it->directory] folder:YES];
            if ([job proceed] && ![space.server removeOne:one error:&e]) [job report:e];
        }
        return;
    }
    // From this Mac to a server: the size there has to be right. What the user has chosen goes to the Trash as a whole.
    MGSide *there = [MGSide of:target->space.key];
    NSMutableSet<NSString *> *safe = [NSMutableSet set];
    for (MGFreight *f in files) {
        if (![arrived containsObject:f]) continue;
        MGItem *it = f->from, *copy = [there at:f->to], *now = Known([MGItem itemAtPath:it.path]);
        if (now && now->modified == it->modified && now->size == it->size && ((copy && copy->size == it->size) || (!copy && [it->name hasPrefix:@"."] && !target->space.server.exactDates))) [safe addObject:it.path];
        else [self report:L(@"%@ changed while it was being moved. The original stays."), it->name];
    }
    NSMutableArray<NSString *> *away = [NSMutableArray array];
    BOOL all = safe.count == files.count && !job.errorCount;
    NSMutableSet<NSString *> *tops_ = [NSMutableSet set];
    if (all) for (MGItem *it in whole) { [away addObject:it.path]; [tops_ addObject:it.path]; }
    // Of a folder that keeps something, only the files that went.
    for (NSString *path in safe) {
        NSString *above = path;
        while (above.length > 1 && ![tops_ containsObject:above]) above = above.stringByDeletingLastPathComponent;
        if (above.length <= 1) [away addObject:path];
    }
    if (!away.count || ![job proceed]) return;
    NSError *e;
    NSArray<NSString *> *left = [MGFileOps remove:away permanently:NO action:job.action error:&e];
    if (left.count) [MGFileOps remove:left permanently:YES action:nil error:&e];   // a disk without a Trash
    if (e) [job report:e];
}
@end

#pragma mark -

@implementation MGCarry

+ (BOOL)carries:(NSArray<NSString *> *)paths to:(NSString *)folder { return Loads(folder) || Loads(paths.firstObject); }

static BOOL Look(MGItem *it, NSString *to, MGSide *source, MGSide *target, MGPattern *only, NSMutableSet<NSString *> *taken, NSMutableArray<NSArray<MGItem *> *> *found, BOOL (^cancelled)(void)) {
    if (cancelled && cancelled()) return NO;
    MGItem *old = [target at:to];
    if (target->problem) return NO;
    if (!old || [old.path isEqualToString:it.path]) return YES;
    if (it->isFolder && old->isFolder && !IsLink(it) && !IsLink(old)) {
        NSDictionary<NSString *, MGItem *> *inside = [source inside:it.path];
        if (source->problem) return NO;
        for (NSString *name in [inside.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
            if (!Look(inside[name], [to stringByAppendingPathComponent:inside[name]->name], source, target, only, taken, found, cancelled)) return NO;
        return YES;
    }
    if (it->isFolder && old->isFolder) return YES;   // links to folders do not travel
    if (only && !it->isFolder && ![only fits:it]) return YES;
    [taken addObject:[MGCopyOrder keyOf:to]];
    [found addObject:@[it, old]];
    return YES;
}

+ (NSArray<NSArray<MGItem *> *> *)clashesOf:(NSArray<NSString *> *)paths at:(NSArray<NSString *> *)targets only:(MGPattern *)only
                                      taken:(NSMutableSet<NSString *> *)taken cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSMutableArray<NSArray<MGItem *> *> *found = [NSMutableArray array];
    MGSide *source = [MGSide of:paths.firstObject], *target = [MGSide of:targets.firstObject];
    NSString *folder = targets.firstObject.stringByDeletingLastPathComponent;
    // A folder that is not there yet has nothing in the way.
    if (!target->place && ![MGFileOps exists:folder]) return found;
    if (![target inside:folder]) {
        for (NSString *above = folder; target->problem && above.length > target->space.key.length + 1;) {
            above = above.stringByDeletingLastPathComponent;
            target->problem = nil;
            if ([target inside:above] || !target->problem) return @[];
        }
        if (target->problem && error) *error = target->problem;
        return target->problem ? nil : @[];
    }
    for (NSUInteger i = 0; i < paths.count; i++) {
        MGItem *it = [source at:paths[i]];
        if (source->problem || (it && !Look(it, targets[i], source, target, only, taken, found, cancelled))) { if (error) *error = source->problem ?: target->problem; return nil; }
    }
    return found;
}

static BOOL Count(MGItem *it, MGSide *source, MGPattern *only, NSUInteger *files, int64_t *bytes, BOOL (^cancelled)(void)) {
    if (cancelled && cancelled()) return NO;
    if (!it->isFolder) { if (!only || [only fits:it]) { ++*files; *bytes += it->size; } return YES; }
    if (!IsLink(it)) for (MGItem *child in [source inside:it.path].allValues) if (!Count(child, source, only, files, bytes, cancelled)) return NO;
    return YES;
}

+ (BOOL)count:(NSArray<NSString *> *)paths only:(MGPattern *)only files:(NSUInteger *)files bytes:(int64_t *)bytes cancelled:(BOOL (^)(void))cancelled {
    MGSide *source = [MGSide of:paths.firstObject];
    for (NSString *p in paths) {
        MGItem *it = [source at:p];
        if (it && !Count(it, source, only, files, bytes, cancelled)) return NO;
    }
    return YES;
}

static void Finish(MGJob *job, void (^completion)(MGJob *)) {
    NSString *size = MGFormatBytes(job.totalBytes);
    [job endWithDetail:!job.totalBytes ? L(@"Done") : [NSString stringWithFormat:L(@"Done (%@)"), job.totalFiles > 1 ? [NSString stringWithFormat:L(@"files: %@, %@"), MGFormatCount(job.totalFiles), size] : size]];
    dispatch_async(dispatch_get_main_queue(), ^{ completion(job); });
}

+ (MGJob *)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict order:(MGCopyOrder *)order completion:(void (^)(MGJob *))completion {
    MGJob *job = [MGJob new];
    job.target = folder;
    job.moves = move;
    MGServerSpace *there = [MGServerSpace at:folder];
    job.title = [NSString stringWithFormat:@"%@ %@ → %@", move ? L(@"Move:") : L(@"Copy:"), paths.count == 1 ? paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items"), paths.count],
                 there ? [there titleOf:folder] : [MGSpaces of:folder] ? [[MGSpaces of:folder] titleOf:folder] : folder.lastPathComponent];
    job.action.title = job.title;
    job.moves = move;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([MGArchiveSpace at:folder]) {
            [MGArchiveChange carry:paths into:folder move:move conflict:conflict order:order job:job];
            for (NSString *p in paths) if (![MGSpaces of:p]) [MGDirectory invalidateSizeOf:p];
            Finish(job, completion);
            return;
        }
        MGCarrier *c = [MGCarrier new];
        c->job = job;
        c->conflict = conflict;
        c->order = order;
        c->source = [MGSide of:paths.firstObject];
        c->move = move && !(c->source->place && !c->source->space);   // what can only be read stays
        MGArchiveSpace *packed = move ? [MGArchiveSpace at:paths.firstObject] : nil;
        if (packed && [packed open:nil error:nil] && !packed.closed) c->leaves = packed;
        c->target = [MGSide of:folder];
        c->twins = [NSMutableDictionary dictionary];
        c->files = [NSMutableArray array];
        c->folders = [NSMutableArray array];
        c->dates = [NSMutableDictionary dictionary];
        c->emptied = [NSMutableArray array];
        c->made = [NSMutableSet set];
        c->tops = [NSMutableArray array];
        [c run:paths to:folder];
        for (NSString *p in [paths arrayByAddingObject:folder]) if (![MGSpaces of:p]) [MGDirectory invalidateSizeOf:p];
        Finish(job, completion);
    });
    return job;
}

+ (BOOL)fetch:(MGItem *)item from:(id<MGLoads>)space to:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    MGLoad *l = Load([space inside:item.path], [path stringByAppendingString:@".part"], item);
    l->mode = 0600;
    MGJob *job = [MGJob new];
    __block BOOL whole = NO;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    if (cancelled && cancelled()) return NO;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [space fetch:@[l] tally:[[MGTally alloc] initWithJob:job bytes:l->size files:1] arrived:^(MGLoad *x) { whole = YES; }];
        dispatch_semaphore_signal(done);
    });
    while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 50))) if (cancelled && cancelled()) [job cancel];
    if (whole && !rename(l->here.fileSystemRepresentation, path.fileSystemRepresentation)) return YES;
    unlink(l->here.fileSystemRepresentation);
    // Given up here, or by the user when a password was asked for.
    if (error && job.state != MGJobCancelled) { [job endWithDetail:@""]; *error = job.errorCount ? MGError(job.detail) : MGPosixError(EIO, item->name); }
    return NO;
}

+ (MGJob *)remove:(NSArray<MGItem *> *)items completion:(void (^)(MGJob *))completion {
    MGJob *job = [MGJob new];
    job.area = @"delete";
    job.title = [NSString stringWithFormat:L(@"Delete: %@"), items.count == 1 ? items[0]->name : [NSString stringWithFormat:L(@"%lu items"), items.count]];
    job.symbol = @"trash";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        MGServerSpace *space = [MGServerSpace at:items.firstObject.path];
        NSMutableArray<MGItem *> *all = [NSMutableArray array];
        for (MGItem *it in items) {
            MGItem *one = [MGItem itemWithName:it->name directory:[space inside:it->directory] folder:it->isFolder];
            one->attributes = it->attributes;
            [all addObject:one];
        }
        [space.server remove:all job:job];
        Finish(job, completion);
    });
    return job;
}
@end
