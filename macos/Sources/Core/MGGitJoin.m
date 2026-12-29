#import "MGGitJoin.h"
#import "MGGitConflict.h"

const NSUInteger MGGitMostInOrder = 100;

@interface MGGitStanding ()
@property MGUnfinished what;
@property NSString *mine, *other;
@property NSInteger turn, turns;
@property BOOL isOwn, isForeign;
@end
@implementation MGGitStanding
@end

@implementation MGGitEntry
+ (instancetype)entry:(MGGitCommit *)commit { MGGitEntry *e = [self new]; e->_commit = commit; return e; }
@end

@implementation MGGit (Join)

/// Nothing waits for an editor, and nobody commits under a name that Git has made up.
- (MGGitCall *)quiet:(NSArray<NSString *> *)command {
    MGGitCall *call = [self act:[MGWords(@"-c user.useConfigOnly=true -c merge.autoStash=false -c rebase.autoStash=false -c rebase.updateRefs=false") arrayByAddingObjectsFromArray:command]];
    call.surroundings = @{ @"GIT_EDITOR": @":", @"GIT_SEQUENCE_EDITOR": @":" };
    return call;
}

- (BOOL)isClean {
    MGGitStatus *status = [self status:@"" error:nil];
    for (MGGitChange *c in status.changes) if (!c.isUntracked) return NO;
    return status != nil;
}

- (NSArray<NSString *> *)preview:(NSString *)other {
    if (self.program.major * 1000 + self.program.minor < 2038) return nil;
    MGGitAnswer *answer = [[self ask:[MGWords(@"merge-tree --write-tree --name-only -z --no-messages HEAD") arrayByAddingObject:other]] answer:nil];
    if (!answer || answer.code > 1 || answer.code < 0) return nil;
    NSArray *words = MGParts(answer.output);   // the first one is the tree
    return answer.code && words.count ? [words subarrayWithRange:NSMakeRange(1, words.count - 1)] : @[];
}

- (NSArray<MGGitCommit *> *)log:(NSArray<NSString *> *)what error:(NSError **)error {
    NSData *output = [[self ask:[[MGWords(@"log -z --no-show-signature --no-color --encoding=UTF-8") arrayByAddingObject:MGGitLogFormat] arrayByAddingObjectsFromArray:what]] run:error];
    return output ? [MGGitCommit parse:output] : nil;
}
- (NSArray<MGGitCommit *> *)commitsFrom:(NSString *)from to:(NSString *)to error:(NSError **)error { return [self log:@[to, @"--not", from, @"--"] error:error]; }
- (NSArray<MGGitCommit *> *)unsent:(NSError **)error {
    return [self log:@[@"--topo-order", [NSString stringWithFormat:@"--max-count=%lu", (unsigned long)MGGitMostInOrder + 1], @"HEAD", @"--not", @"--remotes", @"--"] error:error];
}

- (BOOL)likesRebase {
    for (NSString *name in @[[NSString stringWithFormat:@"branch.%@.rebase", self.branch], @"pull.rebase"]) {
        MGGitAnswer *answer = [[self ask:@[@"config", @"--get", name]] answer:nil];
        if (answer && !answer.code) return ![@[@"false", @"no", @"off", @"0", @""] containsObject:MGTrimmed(MGUTF8(answer.output)).lowercaseString];
    }
    return NO;
}

#pragma mark - Running

/// `error` has the reason `MGGitConflict` when files have to be solved.
- (MGGitJoined)join:(MGGitDid)what name:(NSString *)name aside:(BOOL)aside error:(NSError **)error by:(BOOL (^)(NSError **))work {
    if (![self checkFinished:error]) return MGGitJoinedNot;
    NSArray *open = [self conflicts:error];
    if (!open || open.count) { if (open && error) *error = [self errorFor:MGGitConflicted details:nil]; return MGGitJoinedNot; }
    NSString *shelf = nil;
    if (aside) {
        BOOL none = NO;
        if (![self shelve:nil message:nil none:&none error:error]) return MGGitJoinedNot;
        if (!none) shelf = [self shelved:nil].firstObject.commit.identifier;
    }
    __block NSError *problem;
    BOOL done = [self record:what more:shelf ? [NSString stringWithFormat:@"%@\n%@", name, shelf] : name error:&problem by:^BOOL(NSError **e) {
        NSError *why;
        if (work(&why)) return YES;
        if (!(why = [self stopped:why])) return YES;
        if (e) *e = why;
        return NO;
    }];
    if (!done && error) *error = problem;
    if (!done && self.place.unfinished) return MGGitJoinedStopped;   // what waits aside goes on waiting
    MGGitJoined back = [self bringBackShelf:shelf];
    return done ? back : MGGitJoinedNot;
}

/// What an operation that has ended with an error really means; nil when it is done after all.
- (NSError *)stopped:(NSError *)problem {
    // A commit whose changes are here already is passed over, as Git itself does it when branches are moved.
    MGUnfinished now;
    while (((now = self.place.unfinished) == MGUnfinishedCherryPick || now == MGUnfinishedRevert) && [self conflicts:nil] && ![self conflicts:nil].count) {
        MGGitAnswer *differs = [[self ask:MGWords(@"diff --cached --quiet HEAD --")] answer:nil];
        if (!differs || differs.code) return problem;
        MGGitAnswer *skipped = [[self quiet:@[now == MGUnfinishedRevert ? @"revert" : @"cherry-pick", @"--skip"]] answer:nil];
        if (skipped && !skipped.code) return nil;
        if (!skipped || self.place.unfinished == MGUnfinishedNone) return problem;
    }
    // Git says nothing at all when there is nothing left to revert.
    if (problem.code == MGGitUnknown && !problem.gitDetails.length && !self.place.unfinished && self.isClean) return nil;
    return [self conflicts:nil].count ? [self errorFor:MGGitConflicted details:nil] : problem;
}

/// Whatever goes wrong here, the changes are still aside.
- (MGGitJoined)bringBackShelf:(NSString *)identifier {
    if (identifier.length) for (MGGitShelved *s in [self shelved:nil]) {
        if (![s.commit.identifier isEqualToString:identifier]) continue;
        MGGitUnshelved back = [self unshelveUnseen:s];
        return back == MGGitUnshelvedWhole ? MGGitJoinedWhole : back == MGGitUnshelvedConflict ? MGGitJoinedAsideConflict : MGGitJoinedAsideWaits;
    }
    return MGGitJoinedWhole;
}

- (BOOL)has:(NSString *)reference { MGGitAnswer *a = [[self ask:@[@"show-ref", @"--verify", @"--quiet", reference]] answer:nil]; return a && !a.code; }

- (MGGitJoined)merge:(NSString *)name aside:(BOOL)aside error:(NSError **)error {
    // A tag of the same name would be taken before the branch.
    NSString *exact = name;
    if ([self has:[@"refs/tags/" stringByAppendingString:name]]) exact = [([self has:[@"refs/heads/" stringByAppendingString:name]] ? @"heads/" : @"remotes/") stringByAppendingString:name];
    return [self join:MGGitDidMerge name:name aside:aside error:error by:^BOOL(NSError **e) {
        return [[self quiet:[MGWords(@"merge --quiet --ff --no-edit --no-stat") arrayByAddingObject:exact]] run:e] != nil;
    }];
}

- (BOOL)mayRebase:(NSString *)onto error:(NSError **)error {
    NSString *range = [onto stringByAppendingString:@"..HEAD"];
    __block NSError *problem;
    NSInteger (^count)(NSArray *) = ^NSInteger(NSArray *what) {
        NSError *e;
        NSData *output = [[self ask:[@[@"rev-list", @"--count"] arrayByAddingObjectsFromArray:what]] run:&e];
        if (!output) problem = e;
        return output ? MGUTF8(output).integerValue : -1;
    };
    NSInteger merges = count(@[@"--merges", range, @"--"]), all = merges < 0 ? -1 : count(@[range, @"--"]), unsent = all < 0 ? -1 : count(@[range, @"--not", @"--remotes", @"--"]);
    if (unsent < 0) { if (error) *error = problem; return NO; }
    if (!merges && unsent == all) return YES;
    if (error) *error = [self errorFor:merges ? MGGitHasMerges : MGGitSentAlready details:nil];
    return NO;
}

- (MGGitJoined)rebase:(NSString *)name onto:(NSString *)onto aside:(BOOL)aside error:(NSError **)error {
    if (![self mayRebase:onto error:error]) return MGGitJoinedNot;
    return [self join:MGGitDidRebase name:name aside:aside error:error by:^BOOL(NSError **e) {
        return [[self quiet:[MGWords(@"rebase --quiet --no-autosquash --no-stat --empty=drop") arrayByAddingObject:onto]] run:e] != nil;
    }];
}

- (MGGitJoined)pick:(NSArray<MGGitCommit *> *)commits aside:(BOOL)aside error:(NSError **)error {
    if (!commits.count) return MGGitJoinedWhole;
    return [self join:MGGitDidMove name:commits[0].subject aside:aside error:error by:^BOOL(NSError **e) {
        return [[self quiet:[@[@"cherry-pick", @"-x"] arrayByAddingObjectsFromArray:[commits valueForKey:@"identifier"]]] run:e] != nil;
    }];
}

- (MGGitJoined)revert:(MGGitCommit *)commit aside:(BOOL)aside error:(NSError **)error {
    NSArray *command = commit.parents.count > 1 ? @[@"revert", @"--no-edit", @"-m", @"1", commit.identifier] : @[@"revert", @"--no-edit", commit.identifier];
    return [self join:MGGitDidRevert name:commit.subject aside:aside error:error by:^BOOL(NSError **e) { return [[self quiet:command] run:e] != nil; }];
}

#pragma mark - Order

static NSString *Quoted(NSString *path) { return [NSString stringWithFormat:@"'%@'", [path stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''" options:NSLiteralSearch range:NSMakeRange(0, path.length)]]; }

- (MGGitJoined)tidy:(NSArray<MGGitEntry *> *)entries aside:(BOOL)aside same:(BOOL *)same error:(NSError **)error {
    if (same) *same = YES;
    NSArray<MGGitCommit *> *unsent = [self unsent:error];
    if (!unsent) return MGGitJoinedNot;
    BOOL fits = entries.count == unsent.count && unsent.count <= MGGitMostInOrder && [[NSSet setWithArray:[entries valueForKeyPath:@"commit.identifier"]] isEqual:[NSSet setWithArray:[unsent valueForKey:@"identifier"]]];
    for (MGGitCommit *c in unsent) fits &= c.parents.count < 2;
    if (!fits) { if (error) *error = [self errorFor:MGGitSentAlready details:nil]; return MGGitJoinedNot; }
    if (!unsent.count) return MGGitJoinedWhole;
    NSString *folder = [self ownFolder:error];
    if (!folder) return MGGitJoinedNot;

    NSMutableString *list = [NSMutableString string];
    __block NSString *words;
    __block NSUInteger files = 0;
    __block BOOL written = YES;
    __block NSError *problem;
    void (^close)(void) = ^{
        if (!words) return;
        NSString *file = MGJoined(folder, [NSString stringWithFormat:@"words-%lu", (unsigned long)files++]);
        NSError *e;
        if (![words writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:&e]) { written = NO; problem = e; }
        [list appendFormat:@"exec git commit --quiet --amend --only --allow-empty --no-verify --cleanup=whitespace -F %@\n", Quoted(file)];
        words = nil;
    };
    BOOL first = YES, leaves = NO;
    for (MGGitEntry *e in entries) {
        if (e.fate == MGGitFateLeave) { leaves = YES; continue; }
        // Without one before it there is nothing to become a part of.
        BOOL part = e.fate == MGGitFateJoin && !first;
        if (!part) { close(); words = e.words; }
        [list appendFormat:@"%@ %@\n", part ? @"fixup" : @"pick", e.commit.identifier];
        first = NO;
    }
    close();
    NSString *order = MGJoined(folder, @"order"), *tree = [self targetOf:@"HEAD^{tree}" error:error];
    if (!written) { if (error) *error = problem; return MGGitJoinedNot; }
    if (!tree.length || ![list.length ? list : @"noop\n" writeToFile:order atomically:NO encoding:NSUTF8StringEncoding error:error]) return MGGitJoinedNot;
    NSArray *command = [MGWords(@"-c rebase.missingCommitsCheck=ignore -c rebase.abbreviateCommands=false rebase --quiet -i --empty=keep --no-autosquash --no-stat") arrayByAddingObject:unsent.lastObject.parents.firstObject ?: @"--root"];
    MGGitJoined done = [self join:MGGitDidTidy name:@"" aside:aside error:error by:^BOOL(NSError **e) {
        MGGitCall *call = [self quiet:command];
        call.surroundings = @{ @"GIT_EDITOR": @":", @"GIT_SEQUENCE_EDITOR": [@"cp " stringByAppendingString:Quoted(order)] };
        return [call run:e] != nil;
    }];
    if (same && done >= MGGitJoinedWhole && !leaves) *same = [[self targetOf:@"HEAD^{tree}" error:nil] isEqualToString:tree];
    return done;
}

#pragma mark - Half way

/// The operation of this program that is still open. After a break an older one can be there, so it has to have begun at the same commit.
- (MGGitPoint *)openPoint {
    MGGitPoint *point = [self points:nil].firstObject;
    if (!point || point.after) return nil;
    NSData *begun = MGSmallFile(MGJoined(self.place.own, @"rebase-merge/orig-head")) ?: MGSmallFile(MGJoined(self.place.own, @"sequencer/head"));
    NSString *commit = begun ? MGTrimmed(MGUTF8(begun)) : [self targetOf:@"HEAD^{commit}" error:nil];
    return [commit isEqualToString:point.before] ? point : nil;
}

- (NSString *)subjectOf:(NSString *)commit {
    return MGTrimmed(MGUTF8([[self ask:@[@"log", @"--max-count=1", @"--no-show-signature", @"--encoding=UTF-8", @"--format=%s", commit, @"--"]] run:nil]) ?: @"");
}
/// The branch that stands at a commit, or its words.
- (NSString *)titleOf:(NSString *)commit {
    NSData *output = [[self ask:@[@"for-each-ref", [@"--points-at=" stringByAppendingString:commit], @"--format=%(refname)", @"refs/heads", @"refs/remotes"]] run:nil];
    for (NSString *line in MGSplit(MGUTF8(output) ?: @"", @"\n", NSUIntegerMax)) {
        NSString *name = MGAfter(line, @"refs/heads/") ?: MGAfter(line, @"refs/remotes/");
        if (name && !MGBefore(name, @"/HEAD")) return name;
    }
    return [self subjectOf:commit];
}

- (MGGitStanding *)standing:(NSError **)error {
    MGGitStanding *s = [MGGitStanding new];
    s.what = self.place.unfinished;
    s.mine = s.other = @"";
    NSString *(^own)(NSString *) = ^NSString *(NSString *name) { return MGTrimmed(MGUTF8(MGSmallFile(MGJoined(self.place.own, name))) ?: @""); };
    NSString *(^present)(void) = ^NSString *{ return [self.place head:NULL] ?: self.branch; };
    switch (s.what) {
        case MGUnfinishedNone:
            if (![self conflicts:error].count) return nil;
            s.other = present();
            return s;
        case MGUnfinishedRebase: {
            s.isForeign = [MGFileOps exists:MGJoined(self.place.own, @"rebase-apply")];
            NSString *branch = own(@"rebase-merge/head-name"), *begun = own(@"rebase-merge/orig-head"), *onto = own(@"rebase-merge/onto");
            s.mine = MGAfter(branch, @"refs/heads/") ?: [begun substringToIndex:MIN(begun.length, 7u)];
            if (onto.length) s.other = [self titleOf:onto];
            s.turn = own(@"rebase-merge/msgnum").integerValue;
            s.turns = own(@"rebase-merge/end").integerValue;
            break;
        }
        case MGUnfinishedMerge: s.mine = present(); s.other = [self titleOf:@"MERGE_HEAD"]; break;
        case MGUnfinishedCherryPick: s.mine = present(); s.other = [self subjectOf:@"CHERRY_PICK_HEAD"]; break;
        case MGUnfinishedRevert: s.mine = present(); s.other = [self subjectOf:@"REVERT_HEAD"]; break;
        case MGUnfinishedBisect: s.mine = present(); s.isForeign = YES; break;
    }
    MGGitPoint *point = [self openPoint];
    if (point) {
        s.isOwn = YES;
        NSString *name = MGSplit(point.more, @"\n", 2)[0];
        if (point.what == MGGitDidTidy || (name.length && (s.what == MGUnfinishedMerge || s.what == MGUnfinishedRebase))) s.other = name;
    }
    return s;
}

- (NSString *)commandOf:(MGUnfinished)what error:(NSError **)error {
    if (what == MGUnfinishedMerge) return @"merge";
    if (what == MGUnfinishedRebase && ![MGFileOps exists:MGJoined(self.place.own, @"rebase-apply")]) return @"rebase";
    if (what == MGUnfinishedCherryPick) return @"cherry-pick";
    if (what == MGUnfinishedRevert) return @"revert";
    if (error) *error = [self errorFor:MGGitUnfinished details:nil];
    return nil;
}

- (MGGitJoined)afterAll:(MGGitPoint *)point {
    if (!point) return MGGitJoinedWhole;
    [self closePoint:point error:nil];
    NSArray *more = MGSplit(point.more, @"\n", 2);
    return [self bringBackShelf:more.count > 1 ? more[1] : nil];
}

- (MGGitJoined)finish:(NSError **)error {
    NSArray *open = [self conflicts:error];
    if (!open || open.count) { if (open && error) *error = [self errorFor:MGGitConflicted details:nil]; return open ? MGGitJoinedStopped : MGGitJoinedNot; }
    MGUnfinished what = self.place.unfinished;
    if (!what) return [self finishShelf:error] ? MGGitJoinedWhole : MGGitJoinedNot;
    NSString *command = [self commandOf:what error:error];
    if (!command) return MGGitJoinedNot;
    MGGitPoint *point = [self openPoint];
    NSError *problem;
    MGGitCall *call = [self quiet:what == MGUnfinishedMerge ? MGWords(@"commit --quiet --no-edit --cleanup=strip") : @[command, @"--continue"]];
    if (![call run:&problem] && (problem = [self stopped:problem])) {
        if (error) *error = problem;
        return problem.code == MGGitConflicted ? MGGitJoinedStopped : MGGitJoinedNot;
    }
    if (self.place.unfinished) { if (error) *error = [self errorFor:MGGitConflicted details:nil]; return MGGitJoinedStopped; }
    return [self afterAll:point];
}

- (MGGitJoined)abort:(NSError **)error {
    MGUnfinished what = self.place.unfinished;
    if (!what) return [self abortShelf:error] ? MGGitJoinedWhole : MGGitJoinedNot;
    NSString *command = [self commandOf:what error:error];
    if (!command) return MGGitJoinedNot;
    MGGitPoint *point = [self openPoint];
    return [[self quiet:@[command, @"--abort"]] run:error] ? [self afterAll:point] : MGGitJoinedNot;
}

- (NSString *)ownFolder:(NSError **)error {
    NSString *folder = MGJoined(self.place.own, @"margib");
    return [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:error] ? folder : nil;
}
@end

@implementation MGGit (Remove)

- (NSArray<MGGitCommit *> *)onlyIn:(MGGitBranch *)branch error:(NSError **)error {
    return [self log:@[branch.reference, @"--not", [@"--exclude=" stringByAppendingString:branch.reference], @"--glob=refs/heads/*", @"--remotes", @"--tags", @"HEAD", @"--"] error:error];
}

- (BOOL)deleteBranch:(MGGitBranch *)branch error:(NSError **)error {
    NSString *name = branch.reference, *before = [self checkFinished:error] ? [self targetOf:name error:error] : nil, *remote, *there;
    if (!before) return NO;
    if (branch.kind != MGGitHere || branch.isCurrent || ![before isEqualToString:branch.identifier]) { if (error) *error = [self errorFor:MGGitUnknown details:nil]; return NO; }
    NSString *more = [self.place.config upstreamOf:branch.name remote:&remote name:&there] ? [NSString stringWithFormat:@"%@\nrefs/heads/%@", remote, there] : nil;
    return [self record:MGGitDidDeleteBranch at:name before:before copy:nil more:more error:error by:^BOOL(NSError **e) { return [[self act:@[@"branch", @"--quiet", @"-D", branch.name]] run:e] != nil; }];
}

- (BOOL)deleteTag:(MGGitBranch *)tag error:(NSError **)error {
    NSString *name = [@"refs/tags/" stringByAppendingString:tag.name], *target = [self targetOf:name error:error], *before = target ? [self targetOf:[name stringByAppendingString:@"^{commit}"] error:error] : nil;
    if (!before.length) { if (before && error) *error = [self errorFor:MGGitUnknown details:nil]; return NO; }
    // A tag with words is a thing of its own, which Git would throw away.
    NSString *more = [target isEqualToString:before] ? nil : target;
    if (more && ![[self act:@[@"update-ref", [MGGitKeptTags stringByAppendingString:more], more]] run:error]) return NO;
    return [self record:MGGitDidDeleteTag at:name before:before copy:nil more:more error:error by:^BOOL(NSError **e) { return [[self act:@[@"tag", @"--delete", tag.name]] run:e] != nil; }];
}

- (NSArray<MGGitBranch *> *)oldBranches:(NSSet<NSString *> **)merged error:(NSError **)error {
    NSArray<MGGitBranch *> *all = [self references:error];
    MGGitBranch *main = [self mainOf:all];
    if (!main) return all ? @[] : nil;
    NSData *inside = [[self ask:@[@"for-each-ref", [@"--merged=" stringByAppendingString:main.reference], @"--format=%(refname)", @"refs/heads"]] run:error];
    // Those that are open in another folder.
    NSData *open = inside ? [[self ask:@[@"for-each-ref", @"--format=%(if)%(worktreepath)%(then)%(refname)%(end)", @"refs/heads"]] run:error] : nil;
    if (!open) return nil;
    NSSet *in = [NSSet setWithArray:MGSplit(MGUTF8(inside), @"\n", NSUIntegerMax)], *used = [NSSet setWithArray:MGSplit(MGUTF8(open), @"\n", NSUIntegerMax)];
    NSMutableArray *old = [NSMutableArray array];
    NSMutableSet *names = [NSMutableSet set];
    for (MGGitBranch *b in all) {
        if (b.kind != MGGitHere || b.isCurrent || [b.name isEqualToString:main.name] || [used containsObject:b.reference]) continue;
        BOOL isIn = [in containsObject:b.reference];
        if (isIn) [names addObject:b.name];
        if (isIn || b.isGone) [old addObject:b];
    }
    if (merged) *merged = names;
    return old;
}

- (BOOL)deleteOnServer:(MGGitBranch *)branch stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    return [self send:@[@"--delete", @"--", branch.remote ?: @"", [@"refs/heads/" stringByAppendingString:branch.name]] stop:stop progress:progress error:error] != MGGitSentNo;
}
- (MGGitSent)sendTag:(MGGitBranch *)tag stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    NSString *remote = [self.place.config remoteFor:self.branch];
    if (!remote) { if (error) *error = [self errorFor:MGGitNoServer details:nil]; return MGGitSentNo; }
    return [self send:@[@"--", remote, [NSString stringWithFormat:@"refs/tags/%1$@:refs/tags/%1$@", tag.name]] stop:stop progress:progress error:error];
}
@end
