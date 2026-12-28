#import "MGGitParts.h"

const NSUInteger MGGitPage = 200;

#pragma mark - Commits

@implementation MGGitCommit
+ (NSArray<MGGitCommit *> *)parse:(NSData *)output {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *line in MGParts(output)) {
        NSArray<NSString *> *parts = MGSplit(line, @"\x1f", 5);
        if (parts.count < 5) continue;
        MGGitCommit *c = [self new];
        c->_identifier = parts[0];
        c->_parents = parts[1].length ? [parts[1] componentsSeparatedByString:@" "] : @[];
        c->_author = parts[2];
        c->_time = parts[3].longLongValue;
        c->_subject = parts[4];
        [all addObject:c];
    }
    return all;
}

+ (NSArray<MGGitChange *> *)parseFiles:(NSData *)output {
    NSMutableArray *files = [NSMutableArray array];
    NSArray<NSString *> *words = MGParts(output);
    for (NSUInteger i = 0; i + 1 < words.count;) {
        NSString *letter = words[i++];
        unichar kind = letter.length ? [letter characterAtIndex:0] : 0;
        NSString *from = (kind == 'R' || kind == 'C') ? words[i++] : nil;
        if (i >= words.count) break;
        NSString *code = @{ @"A": @"A.", @"C": @"C.", @"D": @"D.", @"R": @"R." }[[letter substringToIndex:MIN(1u, letter.length)]] ?: @"M.";
        [files addObject:[MGGitChange code:code link:NO path:words[i++] from:kind == 'R' ? from : nil]];
    }
    return files;
}
@end

@implementation MGGitBranch
+ (NSArray<MGGitBranch *> *)parse:(NSString *)output remotes:(NSArray<NSString *> *)remotes {
    NSMutableArray<NSArray<NSString *> *> *lines = [NSMutableArray array];
    NSMutableSet *names = [NSMutableSet set];
    for (NSString *line in MGSplit(output, @"\n", NSUIntegerMax)) {
        NSArray *parts = MGSplit(line, @"\0", NSUIntegerMax);
        if (parts.count == 5) { [lines addObject:parts]; [names addObject:parts[0]]; }
    }
    NSMutableArray *all = [NSMutableArray array];
    for (NSArray<NSString *> *l in lines) {
        MGGitBranch *b = [self new];
        b->_name = MGAfter(l[0], @"refs/heads/");
        if (!b->_name) {
            NSString *there = MGAfter(l[0], @"refs/remotes/");
            for (NSString *remote in l[3].length ? nil : remotes) {   // "origin/HEAD" is only another name of a branch
                NSString *name = MGAfter(there, [remote stringByAppendingString:@"/"]);
                if (name && remote.length > b->_remote.length) { b->_remote = remote; b->_name = name; }
            }
            if (!b->_name) continue;
        }
        b->_isCurrent = [l[1] isEqualToString:@"*"];
        b->_upstream = l[2].length ? MGAfter(l[2], @"refs/remotes/") ?: MGAfter(l[2], @"refs/heads/") ?: l[2] : nil;
        b->_isGone = l[2].length && ![names containsObject:l[2]];
        b->_time = l[4].longLongValue;
        [all addObject:b];
    }
    return all;
}
@end

@implementation MGGit (Past)

- (NSArray<MGGitCommit *> *)log:(NSString *)path file:(BOOL)isFile skip:(NSUInteger)skip error:(NSError **)error {
    // With --skip Git does not notice a new name among the commits that it passes over, so a file is read from the start.
    NSUInteger passed = isFile ? skip : 0;
    NSError *problem;
    NSData *output = [[self ask:@[@"log", @"--no-show-signature", @"--no-color", @"--encoding=UTF-8", @"-z", @"--format=%H%x1f%P%x1f%an%x1f%at%x1f%s",
        [NSString stringWithFormat:@"--max-count=%lu", passed + MGGitPage], [NSString stringWithFormat:@"--skip=%lu", skip - passed],
        isFile ? @"--follow" : @"--no-follow", @"--", path.length ? path : @"."]] run:&problem];
    if (!output && MGHas(problem.gitDetails, @"does not have any commits yet")) return @[];
    if (!output) { if (error) *error = problem; return nil; }
    NSArray *all = [MGGitCommit parse:output];
    return passed >= all.count && passed ? @[] : [all subarrayWithRange:NSMakeRange(passed, all.count - passed)];
}

- (NSString *)messageOf:(MGGitCommit *)commit error:(NSError **)error {
    NSData *text = [[self ask:@[@"log", @"--no-show-signature", @"--no-color", @"--encoding=UTF-8", @"--max-count=1", @"--format=%B", commit.identifier]] run:error];
    return text ? MGTrimmed(MGUTF8(text)) : nil;
}

/// The commit and what was before it. A merge is shown against the branch that it was made on.
- (NSArray<NSString *> *)versionsOf:(MGGitCommit *)commit error:(NSError **)error {
    NSString *before = commit.parents.firstObject ?: [self nothing:error];
    return before ? @[before, commit.identifier] : nil;
}

- (NSArray<MGGitChange *> *)filesOf:(MGGitCommit *)commit error:(NSError **)error {
    NSArray *versions = [self versionsOf:commit error:error];
    NSData *output = versions ? [[self ask:[[[MGGitDiffOptions stringByAppendingString:@" --name-status -z"] componentsSeparatedByString:@" "] arrayByAddingObjectsFromArray:versions]] run:error] : nil;
    return output ? [MGGitCommit parseFiles:output] : nil;
}

- (MGGitDiff *)diff:(MGGitChange *)file in:(MGGitCommit *)commit error:(NSError **)error {
    NSArray *versions = [self versionsOf:commit error:error];
    MGGitDiff *diff = versions ? [self diff:file versions:versions error:error] : nil;
    if (diff.isBinary) {
        diff.sizeBefore = [self sizeOf:file.from ?: file.path in:versions[0]];
        diff.sizeAfter = [self sizeOf:file.path in:versions[1]];
    }
    return diff;
}

- (NSString *)linkTo:(NSString *)path folder:(BOOL)isFolder sent:(BOOL *)isSent error:(NSError **)error {
    MGGitConfig *config = self.place.config;
    NSString *branch = self.branch, *remote = [config remoteFor:branch], *there = nil;
    if (!remote) return nil;
    NSData *commit = [[self ask:@[@"rev-parse", @"--verify", @"HEAD^{commit}"]] run:error];
    if (!commit) return nil;
    NSString *identifier = MGTrimmed(MGUTF8(commit));
    NSData *known = [[self ask:@[@"for-each-ref", @"--count=1", @"--format=%(refname)", @"--contains", identifier, [NSString stringWithFormat:@"refs/remotes/%@/", remote]]] run:error];
    if (!known) return nil;
    if (isSent) *isSent = known.length > 0;
    [config upstreamOf:branch remote:NULL name:&there];
    return [[config addressFor:branch] pageOf:path version:known.length ? identifier : there ?: branch folder:isFolder];
}

#pragma mark - Branches

- (NSArray<MGGitBranch *> *)branches:(NSError **)error {
    NSData *output = [[self ask:@[@"for-each-ref", @"--sort=-committerdate", @"--format=%(refname)%00%(HEAD)%00%(upstream)%00%(symref)%00%(committerdate:unix)", @"refs/heads", @"refs/remotes"]] run:error];
    if (!output) return nil;
    NSMutableArray *here = [NSMutableArray array], *there = [NSMutableArray array];
    NSMutableSet *names = [NSMutableSet set];
    for (MGGitBranch *b in [MGGitBranch parse:MGUTF8(output) remotes:self.place.config.remotes]) {
        [b.remote ? there : here addObject:b];
        if (!b.remote) [names addObject:b.name];
    }
    for (MGGitBranch *b in there) if (![names containsObject:b.name]) [here addObject:b];
    return here;
}

- (BOOL)switchTo:(MGGitBranch *)branch error:(NSError **)error {
    if (![self checkFinished:error]) return NO;
    NSArray *command = @[@"switch", @"--quiet", @"--no-guess"];
    return [[self act:[command arrayByAddingObjectsFromArray:!branch.remote ? @[branch.name]
        : @[@"--track", @"--create", branch.name, [NSString stringWithFormat:@"refs/remotes/%@/%@", branch.remote, branch.name]]]] run:error] != nil;
}

- (BOOL)isBranchName:(NSString *)name {
    // The other form stands for a branch that was used before.
    if (!name.length || MGHas(name, @"@{")) return NO;
    MGGitAnswer *answer = [[self ask:@[@"check-ref-format", @"--branch", name]] answer:nil];
    return answer && !answer.code;
}

- (BOOL)createBranch:(NSString *)name error:(NSError **)error {
    if (![self checkFinished:error]) return NO;
    if (![self isBranchName:name]) { if (error) *error = MGGitError(MGGitUnknown, nil); return NO; }
    return [[self act:@[@"switch", @"--quiet", @"--no-guess", @"--create", name]] run:error] != nil;
}

#pragma mark - Server

- (BOOL)target:(NSString **)remote branch:(NSString **)branch isNew:(BOOL *)isNew {
    MGGitConfig *config = self.place.config;
    NSString *here = self.branch, *server = nil, *there = nil;
    if (!here.length) return NO;
    BOOL known = [config upstreamOf:here remote:&server name:&there];
    if (!known) { server = [config remoteFor:here]; there = here; }
    if (!server) return NO;
    if (remote) *remote = server;
    if (branch) *branch = there;
    if (isNew) *isNew = !known;
    return YES;
}

- (BOOL)fetch:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    NSString *remote = [self.place.config remoteFor:self.branch];
    if (!remote) { if (error) *error = MGGitError(MGGitNoServer, nil); return NO; }
    MGGitCall *call = [self act:@[@"fetch", @"--progress", @"--no-recurse-submodules", @"--", remote]];
    call.stop = stop;
    call.progress = progress;
    return [call run:error] != nil;
}

- (BOOL)pull:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    BOOL isNew = NO;
    if (![self checkFinished:error]) return NO;
    if (![self target:NULL branch:NULL isNew:&isNew] || isNew) { if (error) *error = MGGitError(MGGitNoServer, nil); return NO; }
    if (![self fetch:stop progress:progress error:error]) return NO;
    if (stop && stop()) { if (error) *error = MGGitError(MGGitCancelled, nil); return NO; }
    // From here on it is not stopped, so files are never left half changed.
    return [[self act:@[@"merge", @"--quiet", @"--ff-only", @"--no-stat", @"@{upstream}"]] run:error] != nil;
}

+ (MGGitSent)parsePush:(NSString *)output reason:(MGGitReason *)reason {
    for (NSString *line in MGSplit(output, @"\n", NSUIntegerMax)) {
        NSArray<NSString *> *parts = MGSplit(line, @"\t", NSUIntegerMax);
        if (parts.count < 3) continue;
        if ([parts[0] isEqualToString:@"!"]) { *reason = MGHas(parts[2], @"(fetch first)") || MGHas(parts[2], @"(non-fast-forward)") ? MGGitBehind : MGGitRefused; return MGGitSentNo; }
        if ([parts[0] isEqualToString:@"="]) return MGGitSentNothing;
        if ([@[@" ", @"*", @"+"] containsObject:parts[0]]) return MGGitSentDone;
    }
    *reason = 0;
    return MGGitSentNo;
}

- (MGGitSent)push:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    NSString *remote, *branch;
    BOOL isNew;
    if (![self target:&remote branch:&branch isNew:&isNew]) { if (error) *error = MGGitError(MGGitNoServer, nil); return MGGitSentNo; }
    NSMutableArray *command = [NSMutableArray arrayWithObjects:@"push", @"--porcelain", @"--progress", @"--no-recurse-submodules", nil];
    if (isNew) [command addObject:@"--set-upstream"];
    [command addObjectsFromArray:@[@"--", remote, [@"HEAD:refs/heads/" stringByAppendingString:branch]]];
    MGGitCall *call = [self act:command];
    call.stop = stop;
    call.progress = progress;
    MGGitAnswer *answer = [call answer:error];
    if (!answer) return MGGitSentNo;
    MGGitReason reason = 0;
    MGGitSent sent = [MGGit parsePush:MGUTF8(answer.output) reason:&reason];
    if (sent && !answer.code) return sent;
    // A hook on this Mac says no before there is any answer.
    if (!reason && [MGGitAnswer reason:answer.errors] == MGGitUnknown && MGHas(answer.errors, @"failed to push some refs")) reason = MGGitRefused;
    if (error) *error = reason ? MGGitError(reason, MGTrimmed([MGUTF8(answer.output) stringByAppendingFormat:@"\n%@", answer.errors])) : answer.problem;
    return MGGitSentNo;
}
@end
