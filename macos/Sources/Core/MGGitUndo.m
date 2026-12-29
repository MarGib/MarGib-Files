#import "MGGitUndo.h"

static NSString *const Chain = @"refs/margib/undo";
NSString *const MGGitKeptTags = @"refs/margib/tags/";
enum { Kept = 20,      // so many entries are shown and kept
       Most = 40 };    // the old ones go only now and then, because the whole chain has to be written anew

static NSArray<NSString *> *Names(void) { return MGWords(@"commit amend pull merge rebase tidy revert move delete-branch delete-tag drop-stash typed"); }

@interface MGGitPoint ()
@property MGGitDid what;
@property NSString *reference, *before, *after, *kept, *more, *identifier, *earlier;
@property time_t time;
@end

@implementation MGGitPoint
/// `text` is the name of the entry, its parents and its words, with a sign between them.
+ (instancetype)read:(NSString *)text {
    NSArray<NSString *> *parts = MGSplit(MGTrimmed(text), @"\x1f", 3);
    if (parts.count < 3) return nil;
    id words = [NSJSONSerialization JSONObjectWithData:[parts[2] dataUsingEncoding:NSUTF8StringEncoding] options:0 error:nil];
    if (![words isKindOfClass:NSDictionary.class]) return nil;
    NSString *(^word)(NSString *) = ^NSString *(NSString *key) { id value = words[key]; return [value isKindOfClass:NSString.class] ? value : nil; };
    NSUInteger what = word(@"op") ? [Names() indexOfObject:word(@"op")] : NSNotFound;
    MGGitPoint *point = [self new];
    point.identifier = parts[0];
    point.earlier = MGSplit(parts[1], @" ", 2)[0];
    if (what == NSNotFound || !point.earlier.length || !word(@"ref") || !word(@"before")) return nil;
    point.what = what;
    point.reference = word(@"ref");
    point.before = word(@"before");
    point.after = word(@"after");
    point.kept = word(@"copy");
    point.more = word(@"more") ?: @"";
    point.time = [words[@"time"] isKindOfClass:NSNumber.class] ? [words[@"time"] longLongValue] : 0;
    return point;
}

- (NSData *)words {
    NSMutableDictionary *words = [@{ @"v": @1, @"op": Names()[_what], @"ref": _reference, @"before": _before, @"time": @(_time) } mutableCopy];
    words[@"after"] = _after;
    words[@"copy"] = _kept;
    if (_more.length) words[@"more"] = _more;
    return [NSJSONSerialization dataWithJSONObject:words options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:nil];
}

/// The same with its end, or in another place of the chain.
- (MGGitPoint *)after:(NSString *)after earlier:(NSString *)earlier {
    MGGitPoint *p = [MGGitPoint new];
    p.what = _what; p.reference = _reference; p.before = _before; p.after = after; p.more = _more; p.kept = _kept; p.time = _time; p.earlier = earlier;
    return p;
}
/// Whether it changed the files on the disk as well.
- (BOOL)movesFiles { return _what >= MGGitDidPull && _what <= MGGitDidMove; }
@end

NSDictionary<NSString *, NSString *> *MGGitOwnName(void) {
    return @{ @"GIT_AUTHOR_NAME": @"MarGib Files", @"GIT_AUTHOR_EMAIL": @"margib-files@localhost", @"GIT_COMMITTER_NAME": @"MarGib Files", @"GIT_COMMITTER_EMAIL": @"margib-files@localhost" };
}

@implementation MGGit (Undo)

/// The last entry; "" for none.
- (NSString *)chain:(NSError **)error { return [self targetOf:Chain error:error]; }

/// A commit without files that keeps others alive.
- (NSString *)write:(NSData *)words parents:(NSArray<NSString *> *)parents error:(NSError **)error {
    NSData *tree = [[self act:MGWords(@"hash-object -t tree -w --stdin")] run:error];
    if (!tree) return nil;
    NSMutableArray *command = [@[@"-c", @"commit.gpgsign=false", @"commit-tree", MGTrimmed(MGUTF8(tree))] mutableCopy];
    for (NSString *parent in [NSOrderedSet orderedSetWithArray:parents]) [command addObjectsFromArray:@[@"-p", parent]];
    MGGitCall *call = [self act:command];
    call.input = words;
    call.surroundings = MGGitOwnName();
    NSData *name = [call run:error];
    return name ? MGTrimmed(MGUTF8(name)) : nil;
}
/// With an empty beginning the chain never leads into the real history.
- (NSString *)beginning:(NSError **)error { return [self write:[@"{\"v\":1}" dataUsingEncoding:NSUTF8StringEncoding] parents:@[] error:error]; }

- (BOOL)add:(MGGitPoint *)point error:(NSError **)error {
    NSArray *parents = point.kept ? @[point.earlier, point.before, point.kept] : @[point.earlier, point.before];
    return (point.identifier = [self write:point.words parents:parents error:error]) != nil;
}
/// Fails when another program was faster.
- (BOOL)moveChain:(NSString *)to from:(NSString *)from error:(NSError **)error { return [[self act:@[@"update-ref", Chain, to, from]] run:error] != nil; }

- (BOOL)record:(MGGitDid)what more:(NSString *)more error:(NSError **)error by:(BOOL (^)(NSError **))work {
    NSString *before = [self targetOf:@"HEAD^{commit}" error:error], *branch = self.branch;
    if (!before) return NO;
    // Before the first commit there is nothing to go back to.
    if (!before.length) return work(error);
    return [self record:what at:branch.length ? [@"refs/heads/" stringByAppendingString:branch] : @"HEAD" before:before copy:nil more:more error:error by:work];
}

- (BOOL)record:(MGGitDid)what at:(NSString *)reference before:(NSString *)before copy:(NSString *)copy more:(NSString *)more error:(NSError **)error by:(BOOL (^)(NSError **))work {
    NSString *last = [self chain:error], *earlier = last.length ? last : last ? [self beginning:error] : nil;
    if (!earlier) return NO;
    MGGitPoint *point = [MGGitPoint new];
    point.what = what; point.reference = reference; point.before = before; point.kept = copy; point.more = more ?: @""; point.earlier = earlier;
    point.time = time(NULL);
    if (![self add:point error:error] || ![self moveChain:point.identifier from:last error:error]) return NO;
    BOOL done = work(error);
    // The operation counts, and not whether its entry could be finished.
    NSString *after = [self targetOf:reference error:nil] ?: @"";
    if ([after isEqualToString:before] && !copy && (done || !self.place.unfinished)) [self moveChain:earlier from:point.identifier error:nil];
    else if (done) [self end:point after:after error:nil];
    return done;
}

- (int)recordTyped:(NSString *)reference before:(NSString *)before copy:(NSString *)copy error:(NSError **)error by:(int (^)(void))work ending:(BOOL (^)(NSString **after, NSString **kept, NSString **more))ending {
    NSString *last = [self chain:error], *earlier = last.length ? last : last ? [self beginning:error] : nil;
    if (!earlier) return -1;
    MGGitPoint *point = [MGGitPoint new];
    point.what = MGGitDidTyped; point.reference = reference; point.before = before; point.kept = copy; point.more = @""; point.earlier = earlier;
    point.time = time(NULL);
    if (![self add:point error:error] || ![self moveChain:point.identifier from:last error:error]) return -1;
    int code = work();
    // Whatever the command has said, something may have changed.
    NSString *after = nil, *kept = copy, *more = @"", *identifier = point.identifier;
    if (!ending(&after, &kept, &more)) return code;
    if (!after) { [self moveChain:earlier from:identifier error:nil]; return code; }
    point.kept = kept; point.more = more;
    [self end:point after:after error:nil];
    return code;
}

- (BOOL)end:(MGGitPoint *)point after:(NSString *)after error:(NSError **)error {
    MGGitPoint *whole = [point after:after earlier:point.earlier];
    return [self add:whole error:error] && [self moveChain:whole.identifier from:point.identifier error:error] && [self shorten:error];
}

- (BOOL)closePoint:(MGGitPoint *)point error:(NSError **)error {
    NSString *after = [self targetOf:point.reference error:error];
    if (!after) return NO;
    return [after isEqualToString:point.before] ? [self moveChain:point.earlier from:point.identifier error:error] : [self end:point after:after error:error];
}

- (NSArray<MGGitPoint *> *)points:(NSError **)error {
    NSString *last = [self chain:error];
    if (!last.length) return last ? @[] : nil;
    NSData *output = [[self ask:@[@"log", @"-z", @"--first-parent", @"--no-show-signature", [NSString stringWithFormat:@"--max-count=%d", Kept], @"--format=%H%x1f%P%x1f%B", last, @"--"]] run:error];
    if (!output) return nil;
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *text in MGParts(output)) {
        MGGitPoint *point = [MGGitPoint read:text];
        if (!point) break;   // what another version of the program wrote and this one does not know ends the list
        [all addObject:point];
    }
    return all;
}

- (BOOL)shorten:(NSError **)error {
    NSData *count = [[self ask:@[@"rev-list", @"--count", @"--first-parent", Chain, @"--"]] run:error];
    if (!count || MGUTF8(count).integerValue <= Most) return count != nil;
    NSArray<MGGitPoint *> *points = [self points:error];
    NSString *earlier = points.count ? [self beginning:error] : nil;
    if (!earlier) return NO;
    for (MGGitPoint *old in points.reverseObjectEnumerator) {
        MGGitPoint *point = [old after:old.after earlier:earlier];
        if (![self add:point error:error]) return NO;
        earlier = point.identifier;
    }
    if (![self moveChain:earlier from:points[0].identifier error:error]) return NO;
    NSData *tags = [[self ask:@[@"for-each-ref", @"--format=%(refname)", MGGitKeptTags]] run:error];
    NSString *needed = [[points valueForKey:@"more"] componentsJoinedByString:@"\n"];
    for (NSString *name in MGSplit(MGTrimmed(MGUTF8(tags)), @"\n", NSUIntegerMax))
        if (name.length && !MGHas(needed, name.lastPathComponent)) [[self act:@[@"update-ref", @"-d", name]] run:nil];
    return YES;
}

- (MGGitPoint *)lastPoint:(MGGitWayBack *)way error:(NSError **)error {
    for (MGGitPoint *point in [self points:error]) {
        if (!point.after && !self.place.unfinished) {
            NSString *now = [self targetOf:point.reference error:error];
            if (!now) return nil;
            if ([now isEqualToString:point.before]) continue;
        }
        MGGitWayBack found = [self wayBack:point error:error];
        if (way) *way = found;
        return found ? point : nil;
    }
    return nil;
}

- (MGGitWayBack)wayBack:(MGGitPoint *)point error:(NSError **)error {
    if (point.what == MGGitDidDropShelved) return MGGitWayFree;
    if (point.what == MGGitDidTyped && point.after) return [self wayBeforeTyped:point error:error];
    NSString *branch = self.branch, *now = [self targetOf:point.reference error:error];
    if (!now) return MGGitWayUnknown;
    BOOL isHere = [point.reference isEqualToString:branch.length ? [@"refs/heads/" stringByAppendingString:branch] : @"HEAD"];
    // After a break the branch can stand anywhere, so only what no server has may go.
    if (!point.after) return !now.length || (isHere && ([now isEqualToString:point.before] || ![self isSent:now])) ? MGGitWayBroken : MGGitWayChanged;
    if (![now isEqualToString:point.after] || (!isHere && (point.what <= MGGitDidAmend || point.movesFiles))) return MGGitWayChanged;
    // What came from the server is there in any case, and going back takes nothing from it.
    if (now.length && point.what != MGGitDidPull && [self isSent:now]) return MGGitWaySent;
    return MGGitWayFree;
}

- (BOOL)undo:(MGGitPoint *)point message:(NSString **)message error:(NSError **)error {
    // An unfinished operation has its own way back, unless this very one was broken off.
    if (point.after && ![self checkFinished:error]) return NO;
    MGGitWayBack way = MGGitWayUnknown;
    NSString *last = [self chain:error];
    if (!last || ![[self lastPoint:&way error:error].identifier isEqualToString:point.identifier] || (way != MGGitWayFree && way != MGGitWayBroken)) {
        if (error && !*error) *error = [self errorFor:MGGitUnknown details:nil];
        return NO;
    }
    BOOL done = YES;
    switch (point.what) {
        case MGGitDidCommit: case MGGitDidAmend: {
            NSString *after = point.after ?: [self targetOf:@"HEAD^{commit}" error:error];
            if (!after.length) return NO;
            if ([after isEqualToString:point.before]) break;
            NSData *files = [[self ask:@[@"diff-tree", @"-r", @"-z", @"--no-renames", @"--name-only", point.before, after, @"--"]] run:error];
            NSData *words = files ? [[self ask:@[@"log", @"--max-count=1", @"--no-show-signature", @"--encoding=UTF-8", @"--format=%B", after, @"--"]] run:error] : nil;
            if (!words) return NO;
            done = [[self act:@[@"reset", @"--quiet", @"--soft", point.before, @"--"]] run:error] && (!files.length || [[self act:@"reset --quiet" on:MGParts(files)] run:error]);
            if (message) *message = MGTrimmed(MGUTF8(words));
            break;
        }
        case MGGitDidDeleteBranch: case MGGitDidDeleteTag: {
            BOOL isTag = point.what == MGGitDidDeleteTag && point.more.length;
            done = [[self act:@[@"update-ref", point.reference, isTag ? point.more : point.before, @""]] run:error] != nil;
            if (done && isTag) [[self act:@[@"update-ref", @"-d", [MGGitKeptTags stringByAppendingString:point.more]]] run:nil];
            NSString *name = MGAfter(point.reference, @"refs/heads/"), *remote, *branch;
            if (done && name && MGCut(point.more, @"\n", NO, &remote, &branch))
                done = [[self act:@[@"config", @"--local", [NSString stringWithFormat:@"branch.%@.remote", name], remote]] run:error]
                    && [[self act:@[@"config", @"--local", [NSString stringWithFormat:@"branch.%@.merge", name], branch]] run:error];
            break;
        }
        case MGGitDidTyped: done = point.after ? [self goBeforeTyped:point error:error] : [[self act:@[@"reset", @"--quiet", @"--keep", point.before, @"--"]] run:error] != nil; break;
        case MGGitDidDropShelved: done = point.kept && [[self act:@[@"stash", @"store", @"--quiet", @"-m", point.more, point.kept]] run:error]; break;
        // Keeps changes that are not recorded, or refuses and touches nothing.
        default: done = [[self act:@[@"reset", @"--quiet", @"--keep", point.before, @"--"]] run:error] != nil;
    }
    return done && [self moveChain:point.earlier from:last error:error];
}
@end
