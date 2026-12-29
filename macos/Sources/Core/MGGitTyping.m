// Runs a typed command, with a point to go back to where it changes something. Which one that will be is not known before, so
// all branches, tags and changes put aside are compared.
#import "MGGitTyped.h"
#import "MGGitJoin.h"
#import "MGGitShelf.h"
#import "MGGitUndo.h"
#import <sys/stat.h>

/// The last commits of branches of a server that were written over.
static NSString *const Ends = @"refs/margib/server/";
enum { MostEnds = 20 };

/// Commands that move no branch and touch no file that has changes.
static BOOL IsHarmless(NSString *name) {
    static NSSet *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        all = [NSSet setWithArray:MGWords(@"status log diff show blame annotate grep shortlog describe rev-parse rev-list ls-files ls-tree ls-remote cat-file for-each-ref show-ref show-branch "
            "name-rev merge-base whatchanged count-objects help version check-ignore check-attr check-ref-format var cherry range-diff fetch push add stage mv config remote init clone worktree notes "
            "bugreport diagnose diff-files diff-index diff-tree difftool fsck gc maintenance merge-tree pack-refs prune repack verify-commit verify-tag verify-pack archive bundle format-patch hash-object")];
    });
    return !name.length || [all containsObject:name];
}

/// Enough to notice that a file was changed again.
static NSString *StateOf(NSString *path) {
    struct stat st;
    return lstat(path.fileSystemRepresentation, &st) ? @"" : [NSString stringWithFormat:@"%lld %ld.%ld", st.st_size, st.st_mtimespec.tv_sec, st.st_mtimespec.tv_nsec];
}

#pragma mark - What an entry holds

/// Rows of four words, one after the other with a zero byte between them. The first word says what a row is:
///   how      how the present branch goes back: "soft", "mixed" or "keep"
///   ref      name, old and new
///   branch   the branch before and after, empty for none, when it is another one
///   upstream a branch, and the one of the server that it followed
///   shelf    identifier and words of a removed entry, the newest first
///   copy     a commit with the changes that got lost
///   file     a file that lost changes, with its state after the command
///   known    a server had the new commit already
@interface MGGitRows : NSObject
@end
@implementation MGGitRows {
    NSMutableArray<NSArray<NSString *> *> *_rows;
}
static NSString *Zero(void) { return [NSString stringWithFormat:@"%C", (unichar)0]; }
- (instancetype)init { self = [super init]; _rows = [NSMutableArray array]; return self; }
+ (instancetype)read:(NSString *)text {
    MGGitRows *r = [self new];
    NSArray *words = [text componentsSeparatedByString:Zero()];
    for (NSUInteger i = 0; i + 4 <= words.count; i += 4) [r->_rows addObject:[words subarrayWithRange:NSMakeRange(i, 4)]];
    return r;
}
- (NSString *)text {
    NSMutableArray *words = [NSMutableArray array];
    for (NSArray *row in _rows) [words addObjectsFromArray:row];
    return [words componentsJoinedByString:Zero()];
}
- (void)add:(NSString *)kind :(NSString *)a :(NSString *)b :(NSString *)c { [_rows addObject:@[kind, a ?: @"", b ?: @"", c ?: @""]]; }
- (NSArray<NSArray<NSString *> *> *)all:(NSString *)kind {
    NSMutableArray *found = [NSMutableArray array];
    for (NSArray<NSString *> *row in _rows) if ([row[0] isEqualToString:kind]) [found addObject:row];
    return found;
}
- (NSString *)word:(NSString *)kind { return [self all:kind].firstObject[1]; }
@end

/// Everything that a command can move.
@interface MGGitState : NSObject {
@public
    NSString *branch, *commit;   // "HEAD" and "" for none
    NSDictionary<NSString *, NSString *> *refs;
    NSArray<NSArray<NSString *> *> *shelf;
}
@end
@implementation MGGitState
@end

@implementation MGGit (Typing)

- (NSString *)presentReference { NSString *name = self.branch; return name.length ? [@"refs/heads/" stringByAppendingString:name] : @"HEAD"; }

- (MGGitState *)state:(NSError **)error {
    MGGitState *s = [MGGitState new];
    NSData *output = [[self ask:@[@"for-each-ref", @"--format=%(refname) %(objectname)", @"refs/heads", @"refs/tags"]] run:error];
    NSArray<MGGitShelved *> *shelf = output ? [self shelved:error] : nil;
    s->commit = shelf ? [self targetOf:@"HEAD^{commit}" error:error] : nil;
    if (!s->commit) return nil;
    NSMutableDictionary *refs = [NSMutableDictionary dictionary];
    NSMutableArray *entries = [NSMutableArray array];
    for (NSString *line in MGSplit(MGUTF8(output), @"\n", NSUIntegerMax)) {
        NSString *name, *identifier;
        if (MGCut(line, @" ", YES, &name, &identifier)) refs[name] = identifier;
    }
    for (MGGitShelved *one in shelf) [entries addObject:@[one.commit.identifier, one.commit.subject]];
    s->refs = refs; s->shelf = entries; s->branch = self.presentReference;
    return s;
}

#pragma mark - Running

- (int)start:(MGGitTyped *)typed within:(NSString *)folder stop:(MGGitStop)stop received:(void (^)(const char *, NSUInteger))received error:(NSError **)error {
    // The same settings as in a terminal, only the colours are asked for and nothing can wait for an answer.
    MGGitCall *call = [self call:[MGWords(@"-c color.ui=always -c core.pager=cat") arrayByAddingObjectsFromArray:typed.words] within:folder];
    call.changes = YES;
    call.stop = stop;
    call.received = received;
    call.joinsErrors = YES;
    call.surroundings = @{ @"GIT_EDITOR": @"false", @"GIT_SEQUENCE_EDITOR": @"false", @"GIT_PAGER": @"cat", @"TERM": @"xterm-256color" };
    MGGitAnswer *answer = [call answer:error];
    return !answer ? -1 : answer.code < 0 ? 255 : answer.code;
}

- (int)run:(MGGitTyped *)typed within:(NSString *)folder agreed:(MGGitLoss *)agreed stop:(MGGitStop)stop received:(void (^)(const char *, NSUInteger))received error:(NSError **)error {
    if (![self check:YES error:error]) return -1;
    NSError *problem;
    MGGitLoss *loss = [self lossOf:typed within:folder error:&problem];
    if (!problem && loss != agreed && ![loss isEqual:agreed]) problem = MGGitError(MGGitMeanwhile, nil);
    // Files that a command writes over or deletes go to the Trash before.
    NSMutableArray<NSArray<NSString *> *> *moved = [NSMutableArray array];
    if (!problem) for (NSString *file in loss.danger == MGGitDangerRemove ? [loss.covered arrayByAddingObjectsFromArray:loss.files] : loss.covered) {
        NSString *path = MGJoined(self.place.root, file), *place = [MGFileOps trash:path error:&problem];
        if (!place) break;
        [moved addObject:@[place, path]];
    }
    __block NSError *why = problem;
    int code = problem ? -1 : [self point:typed loss:loss error:&why by:^int(NSError **e) { return [self start:typed within:folder stop:stop received:received error:e]; }];
    if (code) for (NSArray<NSString *> *pair in moved) if (![MGFileOps exists:pair[1]]) [MGFileOps rename:pair[0] to:pair[1] error:nil];
    if (code < 0 && error) *error = why;
    return code;
}

- (int)point:(MGGitTyped *)typed loss:(MGGitLoss *)loss error:(NSError **)error by:(int (^)(NSError **))run {
    MGGitOptions *o = typed.options;
    NSString *name = typed.name;
    if (typed.isHelp || IsHarmless(name)) {
        for (NSString *end in loss.ends) if (![self keepEnd:end error:error]) return -1;
        return run(error);
    }
    // These have a way back of their own.
    NSNumber *known = @{ @"commit": @([o has:@"" or:@"--amend"] ? MGGitDidAmend : MGGitDidCommit), @"pull": @(MGGitDidPull), @"merge": @(MGGitDidMerge), @"rebase": @(MGGitDidRebase),
                         @"revert": @(MGGitDidRevert), @"cherry-pick": @(MGGitDidMove) }[name];
    if (!known) return [self notes:typed loss:loss error:error by:run];
    if (self.place.unfinished || [o has:@"" or:@"--continue --abort --skip --quit"]) {
        MGGitPoint *point = self.openPoint;
        int code = run(error);
        if (code >= 0 && !self.place.unfinished) [self afterAll:point];
        return code;
    }
    __block int code = -1;
    __block NSError *why;
    BOOL done = [self record:known.integerValue more:@"" error:&why by:^BOOL(NSError **e) {
        NSError *problem;
        code = run(&problem);
        if (code && e) *e = problem;
        return !code;
    }];
    // The command is what counts, and not whether its entry could be written; without an entry it did not run.
    if (!done && code <= 0) { if (error) *error = why; return -1; }
    return code;
}

- (int)notes:(MGGitTyped *)typed loss:(MGGitLoss *)loss error:(NSError **)error by:(int (^)(NSError **))run {
    MGGitState *before = [self state:error];
    if (!before) return -1;
    // Before the first commit there is nothing to go back to.
    if (!before->commit.length) return run(error);
    NSArray<NSString *> *lost = loss.danger == MGGitDangerDiscard && loss.canUndo ? loss.files : @[];
    NSString *copy = lost.count ? self.copyOfChanges : nil;
    if (lost.count && !copy) { if (error) *error = MGGitError(MGGitMeanwhile, nil); return -1; }
    MGGitConfig *config = self.place.config;
    __block NSError *why;
    int code = [self recordTyped:before->branch before:before->commit copy:copy error:&why by:^int { return run(&why); } ending:^BOOL(NSString **after, NSString **kept, NSString **more) {
        return [self end:typed before:before lost:lost copy:copy config:config after:after kept:kept more:more];
    }];
    if (code < 0 && error) *error = why;
    return code;
}

- (BOOL)end:(MGGitTyped *)typed before:(MGGitState *)before lost:(NSArray<NSString *> *)lost copy:(NSString *)copy config:(MGGitConfig *)config after:(NSString **)end kept:(NSString **)bundle more:(NSString **)more {
    MGGitState *after = [self state:nil];
    if (!after) return NO;
    MGGitRows *rows = [MGGitRows new];
    MGGitOptions *o = typed.options;
    NSMutableArray<NSString *> *kept = [NSMutableArray array];
    BOOL isSameBranch = [after->branch isEqualToString:before->branch], hasMoved = isSameBranch && ![after->commit isEqualToString:before->commit];
    if (hasMoved) {
        BOOL isReset = [typed.name isEqualToString:@"reset"];
        BOOL isSoft = [typed.name isEqualToString:@"update-ref"] || (isReset && [o has:@"" or:@"--soft"]);
        [rows add:@"how" :isSoft ? @"soft" : isReset && ![o has:@"" or:@"--hard --keep --merge"] ? @"mixed" : @"keep" :nil :nil];
    }
    if (copy) { [rows add:@"copy" :copy :nil :nil]; [kept addObject:copy]; }
    BOOL counts = hasMoved || lost.count;
    for (NSString *name in [before->refs.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *old = before->refs[name], *new = after->refs[name] ?: @"";
        // The present branch goes back in its own way.
        if ([new isEqualToString:old] || (isSameBranch && [name isEqualToString:before->branch])) continue;
        [rows add:@"ref" :name :old :new];
        counts = YES;
        NSString *branch = MGAfter(name, @"refs/heads/"), *remote, *to;
        if (branch && !new.length && [config upstreamOf:branch remote:&remote name:&to]) [rows add:@"upstream" :branch :remote :to];
        // Everything that nothing leads to any more hangs on the entry. A tag with words of its own is no commit.
        NSString *commit = [self commitOf:old error:nil];
        if (![commit isEqualToString:old]) [[self act:@[@"update-ref", [MGGitKeptTags stringByAppendingString:old], old]] run:nil];
        if (commit) [kept addObject:commit];
    }
    if ([typed.name isEqualToString:@"stash"] && [@[@"drop", @"clear"] containsObject:o.plain.firstObject ?: @""])
        for (NSArray<NSString *> *one in before->shelf) if (![after->shelf containsObject:one]) { [rows add:@"shelf" :one[0] :one[1] :nil]; [kept addObject:one[0]]; counts = YES; }
    if (!counts) return YES;
    for (NSString *file in lost) [rows add:@"file" :file :StateOf(MGJoined(self.place.root, file)) :nil];
    if (!isSameBranch) {
        NSString *(^named)(NSString *) = ^(NSString *name) { return [name isEqualToString:@"HEAD"] ? @"" : name; };
        [rows add:@"branch" :named(before->branch) :named(after->branch) :nil];
    }
    if (after->commit.length && [self isSent:after->commit]) [rows add:@"known" :nil :nil :nil];
    if (kept.count > 1) *bundle = [self write:NSData.data parents:kept error:nil];
    else *bundle = kept.firstObject;
    if (kept.count && !*bundle) return NO;
    *end = after->commit;
    *more = rows.text;
    return YES;
}

/// The commit at which a server stood, before it is written over.
- (BOOL)keepEnd:(NSString *)commit error:(NSError **)error {
    NSString *name = [NSString stringWithFormat:@"%@%ld-%@", Ends, time(NULL), [commit substringToIndex:MIN(commit.length, 10u)]];
    if (![[self act:@[@"update-ref", name, commit]] run:error]) return NO;
    NSArray *all = MGSplit(MGTrimmed(MGUTF8([[self ask:@[@"for-each-ref", @"--sort=-refname", @"--format=%(refname)", Ends]] run:nil]) ?: @""), @"\n", NSUIntegerMax);
    for (NSUInteger i = MostEnds; i < all.count; i++) [[self act:@[@"update-ref", @"-d", all[i]]] run:nil];
    return YES;
}

#pragma mark - Going back

- (NSInteger)wayBeforeTyped:(MGGitPoint *)point error:(NSError **)error {
    MGGitRows *rows = [MGGitRows read:point.more];
    NSArray<NSArray<NSString *> *> *files = [rows all:@"file"];
    NSArray<NSString *> *branch = [rows all:@"branch"].firstObject;
    NSString *how = [rows word:@"how"];
    if (how || branch || files.count) {
        NSString *expected = branch ? branch[2] : point.reference, *head = [self targetOf:@"HEAD^{commit}" error:error];
        if (!head) return MGGitWayUnknown;
        if (![self.presentReference isEqualToString:expected.length ? expected : @"HEAD"] || ![head isEqualToString:point.after]) return MGGitWayChanged;
    }
    for (NSArray<NSString *> *ref in [rows all:@"ref"]) {
        NSString *now = [self targetOf:ref[1] error:error];
        if (!now) return MGGitWayUnknown;
        if (![now isEqualToString:ref[3]]) return MGGitWayChanged;
    }
    for (NSArray<NSString *> *file in files) if (![StateOf(MGJoined(self.place.root, file[1])) isEqualToString:file[2]]) return MGGitWayChanged;
    return how && ![rows all:@"known"].count && [self isSent:point.after] ? MGGitWaySent : MGGitWayFree;
}

- (BOOL)goBeforeTyped:(MGGitPoint *)point error:(NSError **)error {
    MGGitRows *rows = [MGGitRows read:point.more];
    __block NSError *why;
    BOOL (^act)(NSArray *) = ^BOOL(NSArray *words) { NSError *e; NSData *done = [[self act:words] run:&e]; if (!done) why = e; return done != nil; };
    #define TRY(...) do { if (!act(__VA_ARGS__)) { if (error) *error = why; return NO; } } while (0)
    NSArray<NSArray<NSString *> *> *refs = [rows all:@"ref"], *files = [rows all:@"file"], *shelf = [rows all:@"shelf"];
    // Deleted ones first, because the present branch can be among them.
    for (NSArray<NSString *> *ref in refs) if (!ref[3].length) TRY(@[@"update-ref", ref[1], ref[2], @""]);
    for (NSArray<NSString *> *row in [rows all:@"upstream"]) {
        NSString *key = [NSString stringWithFormat:@"branch.%@.", row[1]];
        TRY(@[@"config", @"--local", [key stringByAppendingString:@"remote"], row[2]]);
        TRY(@[@"config", @"--local", [key stringByAppendingString:@"merge"], [@"refs/heads/" stringByAppendingString:row[3]]]);
    }
    NSArray<NSString *> *branch = [rows all:@"branch"].firstObject;
    if (branch) {
        NSString *name = MGAfter(branch[1], @"refs/heads/");
        TRY(!name ? @[@"switch", @"--quiet", @"--detach", point.before]
            : [point.after isEqualToString:point.before] ? @[@"symbolic-ref", @"HEAD", branch[1]] : @[@"switch", @"--quiet", @"--no-guess", name]);
    }
    for (NSArray<NSString *> *ref in refs) if (ref[3].length) TRY(@[@"update-ref", ref[1], ref[2], ref[3]]);
    NSString *how = [rows word:@"how"], *copy = [rows word:@"copy"];
    if (how) TRY(@[@"reset", @"--quiet", [@"--" stringByAppendingString:how], point.before, @"--"]);
    if (copy && files.count) {
        NSMutableArray *names = [NSMutableArray array];
        for (NSArray<NSString *> *file in files) [names addObject:file[1]];
        // The second parent of the copy is what was prepared.
        if (![self bring:names from:copy to:@"--worktree" error:error] || ![self bring:names from:[copy stringByAppendingString:@"^2"] to:@"--staged" error:error]) return NO;
    }
    for (NSArray<NSString *> *one in shelf.reverseObjectEnumerator) TRY(@[@"stash", @"store", @"--quiet", @"-m", one[2], one[1]]);
    for (NSArray<NSString *> *ref in refs) {
        NSString *name = [MGGitKeptTags stringByAppendingString:ref[2]];
        if ([self targetOf:name error:nil].length) [[self act:@[@"update-ref", @"-d", name]] run:nil];
    }
    #undef TRY
    return YES;
}

/// Files as they are in a commit. One that is neither there nor known here is passed over.
- (BOOL)bring:(NSArray<NSString *> *)names from:(NSString *)commit to:(NSString *)where error:(NSError **)error {
    NSData *there = [[self ask:@[@"ls-tree", @"-r", @"-z", @"--name-only", @"--full-tree", commit]] run:error], *here = there ? [[self ask:MGWords(@"ls-files -z --full-name")] run:error] : nil;
    if (!here) return NO;
    NSMutableSet *known = [NSMutableSet setWithArray:MGParts(there)];
    [known addObjectsFromArray:MGParts(here)];
    NSMutableArray *some = [NSMutableArray array];
    for (NSString *name in names) if ([known containsObject:name]) [some addObject:name];
    return !some.count || [[self act:[NSString stringWithFormat:@"restore --quiet --source=%@ %@", commit, where] on:some] run:error];
}
@end
