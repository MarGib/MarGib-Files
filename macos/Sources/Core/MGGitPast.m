#import "MGGitParts.h"
#import "MGGitUndo.h"
#import <sys/stat.h>

@interface MGGit (Writing)
- (BOOL)write:(MGGitCall *)call to:(NSString *)file error:(NSError **)error;
@end

/// Letters without case and accents. The Polish ł and its like have no accent that could be taken away.
static NSString *Folded(NSString *text) {
    text = [text stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch | NSWidthInsensitiveSearch locale:nil];
    return [[text stringByReplacingOccurrencesOfString:@"ł" withString:@"l"] stringByReplacingOccurrencesOfString:@"ø" withString:@"o"];
}

#pragma mark - Commits

MGGitNext MGGitNextStep(BOOL unfinished, NSUInteger conflicts, NSUInteger changes, NSInteger ahead, NSInteger behind, BOOL server) {
    return unfinished || conflicts ? MGGitNextFinish : behind > 0 ? MGGitNextGet : changes ? MGGitNextCommit : server && ahead ? MGGitNextSend : MGGitNextNothing;
}

@implementation MGGitCommit
/// There can be very many of them, so this looks at the bytes itself. The same few authors come again and again.
+ (NSArray<MGGitCommit *> *)parse:(NSData *)output {
    NSMutableArray *all = [NSMutableArray array];
    NSMutableDictionary<NSData *, NSArray<NSString *> *> *authors = [NSMutableDictionary dictionary];
    const char *at = output.bytes, *end = at + output.length;
    while (at < end) {
        const char *stop = memchr(at, 0, end - at) ?: end, *found[7] = { at }, **parts = found;
        int n = 1;
        for (const char *p = at; n < 6 && (p = memchr(p, 0x1f, stop - p)); p++) parts[n++] = p + 1;
        if (n == 6) {
            parts[6] = stop + 1;
            MGGitCommit *c = [self new];
            NSString *(^text)(int) = ^NSString *(int i) {
                const char *from = parts[i];
                NSUInteger length = parts[i + 1] - from - 1;
                return [[NSString alloc] initWithBytes:from length:length encoding:i < 2 ? NSASCIIStringEncoding : NSUTF8StringEncoding] ?: MGUTF8([NSData dataWithBytes:from length:length]);
            };
            c->_identifier = text(0);
            c->_parents = parts[2] - parts[1] > 1 ? [text(1) componentsSeparatedByString:@" "] : @[];
            NSData *name = [NSData dataWithBytes:parts[2] length:parts[4] - parts[2]];
            NSArray<NSString *> *who = authors[name];
            if (!who) who = authors[name] = @[text(2), text(3)];   // few people, many commits
            c->_author = who[0];
            c->_mail = who[1];
            c->_time = strtoll(parts[4], NULL, 10);
            c->_subject = text(5);
            [all addObject:c];
        }
        at = stop + 1;
    }
    return all;
}

- (MGGitCommit *)called:(NSString *)identifier parents:(NSArray<NSString *> *)parents {
    MGGitCommit *c = [MGGitCommit new];
    c->_identifier = identifier; c->_parents = parents; c->_author = _author; c->_mail = _mail; c->_subject = _subject; c->_time = _time;
    return c;
}
+ (instancetype)facts:(NSDictionary<NSString *, NSString *> *)facts {
    MGGitCommit *c = [self new];
    c->_identifier = facts[@"id"];
    c->_parents = @[];
    c->_author = facts[@"author"] ?: @"";
    c->_mail = [facts[@"author-mail"] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"<>"]] ?: @"";
    c->_subject = facts[@"summary"] ?: @"";
    c->_time = facts[@"author-time"].longLongValue;
    return c;
}
+ (instancetype)changesOn:(NSString *)commit {
    MGGitCommit *c = [self new];
    c->_identifier = c->_author = c->_subject = @"";
    c->_parents = commit ? @[commit] : @[];
    return c;
}

+ (NSArray<MGGitChange *> *)parseFiles:(NSData *)output {
    NSMutableArray<MGGitChange *> *files = [NSMutableArray array];
    NSMutableDictionary<NSString *, MGGitChange *> *known = [NSMutableDictionary dictionary];
    NSArray<NSString *> *words = MGParts(output);
    for (NSUInteger i = 0; i + 1 < words.count || (i < words.count && MGHas(words[i], @"\t"));) {
        NSString *letter = words[i++];
        if (MGHas(letter, @"\t")) {   // "12\t3\tpath", or with two more words for the names when they are not the same
            NSArray<NSString *> *parts = MGSplit(letter, @"\t", 3);
            NSString *path = parts.count == 3 ? parts[2] : @"";
            if (!path.length) { path = i + 1 < words.count ? words[i + 1] : @""; i += 2; }
            MGGitChange *file = known[path];
            if (file && parts.count == 3 && ![parts[0] isEqualToString:@"-"]) { file.added = parts[0].integerValue; file.removed = parts[1].integerValue; }
            continue;
        }
        NSString *raw;
        if (MGCut(letter, @" ", YES, NULL, &raw)) letter = raw;   // ":100644 100644 1234567 89abcde M"
        unichar kind = letter.length ? [letter characterAtIndex:0] : 0;
        NSString *from = (kind == 'R' || kind == 'C') ? words[i++] : nil;
        if (i >= words.count) break;
        NSString *code = @{ @"A": @"A.", @"C": @"C.", @"D": @"D.", @"R": @"R." }[[letter substringToIndex:MIN(1u, letter.length)]] ?: @"M.";
        MGGitChange *file = [MGGitChange code:code link:NO path:words[i++] from:kind == 'R' ? from : nil];
        [files addObject:file];
        known[file.path] = file;
    }
    return files;
}
@end

#pragma mark - Branches, tags and people

@implementation MGGitBranch { NSString *_folded; }
+ (NSArray<MGGitBranch *> *)parse:(NSString *)output remotes:(NSArray<NSString *> *)remotes {
    NSMutableArray *all = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *people = [NSMutableDictionary dictionary];
    for (NSString *line in MGSplit(output, @"\n", NSUIntegerMax)) {
        NSArray<NSString *> *l = MGSplit(line, @"\0", NSUIntegerMax);
        if (l.count != 10) continue;
        MGGitBranch *b = [self new];
        b->_name = MGAfter(l[0], @"refs/heads/");
        if (!b->_name && (b->_name = MGAfter(l[0], @"refs/tags/"))) b->_kind = MGGitTag;
        if (!b->_name) {
            NSString *there = MGAfter(l[0], @"refs/remotes/");
            for (NSString *remote in remotes) {
                NSString *name = MGAfter(there, [remote stringByAppendingString:@"/"]);
                if (name && remote.length > b->_remote.length) { b->_remote = remote; b->_name = name; }
            }
            // "origin/HEAD" is only another name of a branch.
            if (!b->_name || [b->_name isEqualToString:@"HEAD"]) continue;
            b->_kind = MGGitThere;
        }
        b->_identifier = l[2].length ? l[2] : l[1];   // a tag with a message has a name of its own
        b->_isCurrent = [l[3] isEqualToString:@"*"];
        b->_upstream = l[4].length ? MGAfter(l[4], @"refs/remotes/") ?: MGAfter(l[4], @"refs/heads/") ?: l[4] : nil;
        b->_isGone = [l[5] isEqualToString:@"gone"];
        for (NSString *part in MGSplit(l[5], @", ", 2)) {
            b->_ahead += MGAfter(part, @"ahead ").integerValue;
            b->_behind += MGAfter(part, @"behind ").integerValue;
        }
        b->_author = people[l[6]] ?: (people[l[6]] = l[6]);
        NSString *mail = MGAfter(MGBefore(l[7], @">") ?: @"", @"<") ?: l[7];
        b->_mail = people[mail] ?: (people[mail] = mail);
        b->_time = l[8].longLongValue;
        b->_subject = l[9];
        [all addObject:b];
    }
    return all;
}
- (NSString *)shown { return _remote ? [NSString stringWithFormat:@"%@/%@", _remote, _name] : _name; }
- (NSString *)reference { return [@[@"refs/heads/", @"refs/remotes/", @"refs/tags/"][_kind] stringByAppendingString:self.shown]; }

+ (NSArray<NSString *> *)wordsOf:(NSString *)text {
    NSMutableArray *words = [NSMutableArray array];
    for (NSString *word in [Folded(text) componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) if (word.length) [words addObject:word];
    return words;
}
- (BOOL)has:(NSArray<NSString *> *)words places:(NSMutableIndexSet *)places {
    if (!_folded) _folded = Folded(self.shown);
    for (NSString *word in words) {
        NSRange hit = MGAt(_folded, word);
        if (hit.location == NSNotFound) return NO;
        if (_folded.length == self.shown.length) [places addIndexesInRange:hit];
    }
    return YES;
}

+ (NSArray<MGGitBranch *> *)listed:(NSArray<MGGitBranch *> *)all {
    NSMutableSet *here = [NSMutableSet set];
    NSMutableArray<MGGitBranch *> *shown = [NSMutableArray array];
    for (MGGitBranch *b in all) if (b.kind == MGGitHere) {
        if (b.upstream) [here addObject:b.upstream];
        [here addObject:[@"\t" stringByAppendingString:b.name]];   // no branch has a tab in its name
    }
    for (MGGitBranch *b in all) {
        if (b.kind == MGGitThere && ([here containsObject:b.shown] || [here containsObject:[@"\t" stringByAppendingString:b.name]])) continue;
        [shown insertObject:b atIndex:b.isCurrent ? 0 : shown.count];
    }
    return shown;
}
@end

@implementation MGGitPerson
+ (NSArray<MGGitPerson *> *)of:(NSArray<MGGitBranch *> *)branches {
    NSMutableDictionary<NSString *, MGGitPerson *> *known = [NSMutableDictionary dictionary];
    NSMutableArray<MGGitPerson *> *all = [NSMutableArray array];
    for (MGGitBranch *b in branches) {
        if (b.kind == MGGitTag || !(b.author.length || b.mail.length)) continue;
        NSString *key = b.mail.lowercaseString;
        MGGitPerson *p = known[key];
        if (!p) {
            p = known[key] = [self new];
            p->_name = b.author.length ? b.author : b.mail;   // the latest name comes first
            p->_mail = b.mail;
            [all addObject:p];
        }
        p->_count++;
    }
    [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MGGitPerson *a, MGGitPerson *b) { return a.count > b.count ? NSOrderedAscending : a.count < b.count ? NSOrderedDescending : [a.name localizedStandardCompare:b.name]; }];
    return all;
}
+ (NSString *)initials:(NSString *)name {
    NSMutableString *letters = [NSMutableString string];
    for (NSString *word in [name componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet]) {
        if (!word.length) continue;
        [letters appendString:[word substringWithRange:[word rangeOfComposedCharacterSequenceAtIndex:0]].uppercaseString];
        if (letters.length >= 2 || [letters characterAtIndex:0] >= 0x2E80) break;   // Chinese, Japanese and Korean signs are twice as wide
    }
    return letters.length ? letters : @"?";
}
+ (NSUInteger)colorOf:(NSString *)mail {
    NSUInteger sum = 0;
    for (const char *c = mail.lowercaseString.UTF8String; c && *c; c++) sum += (uint8_t)*c;
    return sum % 6;
}
@end

@implementation MGGit (Past)

- (NSString *)messageOf:(MGGitCommit *)commit mail:(NSString **)mail error:(NSError **)error {
    NSData *text = [[self ask:@[@"log", @"--no-show-signature", @"--no-color", @"--no-decorate", @"--encoding=UTF-8", @"--max-count=1", @"--format=%ae%n%B", commit.identifier]] run:error];
    NSString *all = nil;
    return text && MGCut(MGUTF8(text), @"\n", NO, mail, &all) ? MGTrimmed(all) : text ? @"" : nil;
}

/// The commit and what was before it. A merge is shown against the branch that it was made on.
- (NSArray<NSString *> *)versionsOf:(MGGitCommit *)commit error:(NSError **)error {
    NSString *before = commit.parents.firstObject ?: [self nothing:error];
    return before ? @[before, commit.identifier] : nil;
}
- (NSArray<MGGitChange *> *)filesOf:(MGGitCommit *)commit error:(NSError **)error {
    NSArray *versions = [self versionsOf:commit error:error];
    return versions ? [self changesFrom:versions[0] to:versions[1] paths:nil error:error] : nil;
}
- (MGGitDiff *)diff:(MGGitChange *)file in:(MGGitCommit *)commit error:(NSError **)error {
    NSArray *versions = [self versionsOf:commit error:error];
    return versions ? [self diff:file from:versions[0] to:versions[1] whole:YES ignoreSpaces:NO error:error] : nil;
}
- (BOOL)isSent:(NSString *)commit {
    NSData *mine = [[self ask:@[@"rev-list", @"--max-count=1", commit, @"--not", @"--remotes"]] run:nil];
    return mine && !mine.length;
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

- (NSArray<MGGitBranch *> *)references:(NSError **)error {
    // A tag with a message has a date of its own, and no author.
    NSData *output = [[self ask:@[@"for-each-ref", @"--sort=-creatordate",
        @"--format=%(refname)%00%(objectname)%00%(*objectname)%00%(HEAD)%00%(upstream)%00%(upstream:track,nobracket)%00%(authorname)%00%(authoremail)%00%(creatordate:unix)%00%(contents:subject)",
        @"refs/heads", @"refs/remotes", @"refs/tags"]] run:error];
    return output ? [MGGitBranch parse:MGUTF8(output) remotes:self.place.config.remotes] : nil;
}
- (NSArray<MGGitBranch *> *)branches:(NSError **)error {
    NSArray *all = [self references:error];
    return all ? [[MGGitBranch listed:all] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGGitBranch *b, id x) { return b.kind != MGGitTag; }]] : nil;
}

- (MGGitBranch *)mainOf:(NSArray<MGGitBranch *> *)all {
    NSString *remote = [self.place.config remoteFor:self.branch];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    if (remote) {
        MGGitAnswer *answer = [[self ask:@[@"symbolic-ref", @"--quiet", [NSString stringWithFormat:@"refs/remotes/%@/HEAD", remote]]] answer:nil];
        NSString *there = answer && !answer.code ? MGAfter(MGTrimmed(MGUTF8(answer.output)), [NSString stringWithFormat:@"refs/remotes/%@/", remote]) : nil;
        if (there) [names addObject:there];
    }
    for (NSString *name in [names arrayByAddingObjectsFromArray:@[@"main", @"master"]])
        for (int kind = MGGitHere; kind <= MGGitThere; kind++)   // the one of this Mac, when there is one
            for (MGGitBranch *b in all) if (b.kind == kind && [b.name isEqualToString:name] && (kind == MGGitHere || [b.remote isEqualToString:remote ?: b.remote])) return b;
    return nil;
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

- (BOOL)isTagName:(NSString *)name {
    if (!name.length || [name hasPrefix:@"-"]) return NO;
    MGGitAnswer *answer = [[self ask:@[@"check-ref-format", [@"refs/tags/" stringByAppendingString:name]]] answer:nil];
    return answer && !answer.code;
}

- (BOOL)createBranch:(NSString *)name at:(NSString *)commit error:(NSError **)error {
    if (![self checkFinished:error]) return NO;
    if (![self isBranchName:name]) { if (error) *error = MGGitError(MGGitUnknown, nil); return NO; }
    NSArray *command = @[@"switch", @"--quiet", @"--no-guess", @"--no-track", @"--create", name];
    return [[self act:commit ? [command arrayByAddingObject:commit] : command] run:error] != nil;
}

- (BOOL)createTag:(NSString *)name at:(NSString *)commit message:(NSString *)message error:(NSError **)error {
    if (![self isTagName:name]) { if (error) *error = MGGitError(MGGitUnknown, nil); return NO; }
    NSArray *how = MGTrimmed(message ?: @"").length ? @[@"--annotate", [@"--message=" stringByAppendingString:message]] : @[];
    return [[self act:[[@[@"tag"] arrayByAddingObjectsFromArray:how] arrayByAddingObjectsFromArray:@[@"--", name, commit]]] run:error] != nil;
}

- (BOOL)savePatch:(NSString *)commit to:(NSString *)file error:(NSError **)error {
    return [self write:[self ask:@[@"format-patch", @"-1", @"--stdout", @"--no-ext-diff", @"--no-textconv", @"--no-color", @"--no-signature", commit]] to:file error:error];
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
    return [self record:MGGitDidPull more:nil error:error by:^BOOL(NSError **e) { return [[self act:@[@"merge", @"--quiet", @"--ff-only", @"--no-stat", @"@{upstream}"]] run:e] != nil; }];
}

+ (MGGitSent)parsePush:(NSString *)output reason:(MGGitReason *)reason {
    for (NSString *line in MGSplit(output, @"\n", NSUIntegerMax)) {
        NSArray<NSString *> *parts = MGSplit(line, @"\t", NSUIntegerMax);
        if (parts.count < 3) continue;
        if ([parts[0] isEqualToString:@"!"]) { *reason = MGHas(parts[2], @"(fetch first)") || MGHas(parts[2], @"(non-fast-forward)") ? MGGitBehind : MGGitRefused; return MGGitSentNo; }
        if ([parts[0] isEqualToString:@"="]) return MGGitSentNothing;
        if ([@[@" ", @"*", @"+", @"-"] containsObject:parts[0]]) return MGGitSentDone;
    }
    *reason = 0;
    return MGGitSentNo;
}

- (MGGitSent)push:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    NSString *remote, *branch;
    BOOL isNew;
    if (![self target:&remote branch:&branch isNew:&isNew]) { if (error) *error = MGGitError(MGGitNoServer, nil); return MGGitSentNo; }
    NSArray *what = @[@"--", remote, [@"HEAD:refs/heads/" stringByAppendingString:branch]];
    return [self send:isNew ? [@[@"--set-upstream"] arrayByAddingObjectsFromArray:what] : what stop:stop progress:progress error:error];
}
- (MGGitSent)send:(NSArray<NSString *> *)what stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    MGGitCall *call = [self act:[@[@"push", @"--porcelain", @"--progress", @"--no-recurse-submodules"] arrayByAddingObjectsFromArray:what]];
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

#pragma mark - Two versions

@implementation MGGit (Compare)

/// Writes what a command says into a file, which appears only when it is whole.
- (BOOL)write:(MGGitCall *)call to:(NSString *)file error:(NSError **)error {
    NSString *part = [file.stringByDeletingLastPathComponent stringByAppendingPathComponent:[NSString stringWithFormat:@".%@", NSUUID.UUID.UUIDString]];
    int fd = open(part.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0644);
    __block int problem = fd < 0 ? errno : 0;
    call.received = ^(const char *bytes, NSUInteger length) {
        for (NSUInteger done = 0; !problem && done < length;) {
            ssize_t size = write(fd, bytes + done, length - done);
            if (size < 0 && errno != EINTR) problem = errno;
            if (size > 0) done += size;
        }
    };
    BOOL good = !problem && [call run:error];
    if (fd >= 0 && close(fd) && !problem) problem = errno;
    if (good && !problem && rename(part.fileSystemRepresentation, file.fileSystemRepresentation)) problem = errno;
    if (problem && error) *error = MGPosixError(problem, file);
    if (!good || problem) unlink(part.fileSystemRepresentation);
    return good && !problem;
}

- (NSString *)commitOf:(NSString *)text error:(NSError **)error {
    text = MGTrimmed(text);
    if (!text.length || [text hasPrefix:@"-"]) return nil;
    MGGitAnswer *answer = [[self ask:@[@"rev-parse", @"--verify", @"--quiet", [text stringByAppendingString:@"^{commit}"]]] answer:error];
    return answer && !answer.code ? MGTrimmed(MGUTF8(answer.output)) : nil;
}

- (NSString *)commonOf:(NSString *)one and:(NSString *)other error:(NSError **)error {
    MGGitAnswer *answer = [[self ask:@[@"merge-base", one, other]] answer:error];
    if (answer.code > 1 && error) *error = answer.problem;
    return answer && !answer.code ? MGTrimmed(MGUTF8(answer.output)) : nil;
}

- (BOOL)count:(NSInteger *)before :(NSInteger *)after from:(NSString *)from to:(NSString *)to {
    NSData *output = [[self ask:@[@"rev-list", @"--left-right", @"--count", [NSString stringWithFormat:@"%@...%@", from, to]]] run:nil];
    long left, right;
    if (!output || sscanf(MGUTF8(output).UTF8String, "%ld %ld", &left, &right) != 2) return NO;
    *before = left;
    *after = right;
    return YES;
}

/// Git compares a commit with the disk; the other way round is the same turned over.
static NSArray<NSString *> *Between(NSString *from, NSString *to) { return from && to ? @[from, to] : from ? @[from] : @[@"-R", to]; }

/// What Git understands for "nothing" and for "HEAD" before the first commit. NO for an error.
- (BOOL)known:(NSString **)version error:(NSError **)error {
    if (!*version || ((*version).length && (![*version isEqualToString:@"HEAD"] || [self commitOf:@"HEAD" error:nil]))) return YES;
    return (*version = [self nothing:error]) != nil;
}

- (NSArray<MGGitChange *> *)changesFrom:(NSString *)from to:(NSString *)to paths:(NSArray<NSString *> *)paths error:(NSError **)error {
    if (![self known:&from error:error] || ![self known:&to error:error]) return nil;
    NSArray *command = [MGWords([MGGitDiffOptions stringByAppendingString:@" --raw --numstat -z"]) arrayByAddingObjectsFromArray:Between(from, to)];
    NSData *output = [[self ask:[[command arrayByAddingObject:@"--"] arrayByAddingObjectsFromArray:paths ?: @[]]] run:error];
    if (!output) return nil;
    NSArray *files = [MGGitCommit parseFiles:output];
    if (from && to) return files;
    // Files that Git does not know yet are on the disk as well.
    NSData *new = [[self ask:[@[@"ls-files", @"--others", @"--exclude-standard", @"-z", @"--"] arrayByAddingObjectsFromArray:paths ?: @[]]] run:error];
    if (!new) return nil;
    NSMutableArray *all = files.mutableCopy;
    for (NSString *path in MGParts(new)) {
        if ([path hasSuffix:@"/"]) continue;   // a repository of its own
        MGGitChange *file = [MGGitChange code:from ? @"?" : @"D." link:NO path:path from:nil];
        file.isUntracked = YES;
        [all addObject:file];
    }
    return [all sortedArrayUsingComparator:^NSComparisonResult(MGGitChange *a, MGGitChange *b) { return [a.path compare:b.path options:NSLiteralSearch]; }];
}

- (MGGitDiff *)diff:(MGGitChange *)file from:(NSString *)from to:(NSString *)to whole:(BOOL)whole ignoreSpaces:(BOOL)ignore error:(NSError **)error {
    if (![self known:&from error:error] || ![self known:&to error:error]) return nil;
    NSString *disk = MGJoined(self.place.root, file.path);
    if (file.isUntracked) {
        MGGitDiff *diff = [MGGitDiff added:disk error:error];
        if (!diff || from) return diff;
        NSMutableArray *lines = [NSMutableArray array];
        for (MGDiffLine *line in diff.lines) [lines addObject:[MGDiffLine kind:MGLineRemoved old:line.new new:0 text:line.text]];
        diff.lines = lines;
        diff.sizeBefore = diff.sizeAfter;
        diff.sizeAfter = 0;
        return diff;
    }
    NSMutableArray *options = [NSMutableArray array];
    if (whole) [options addObject:@"--unified=1000000"];
    if (ignore) [options addObject:@"--ignore-all-space"];
    MGGitDiff *diff = [self diff:file options:options versions:Between(from, to) error:error];
    if (diff.isBinary) {
        struct stat st;
        int64_t size = lstat(disk.fileSystemRepresentation, &st) ? 0 : st.st_size;
        diff.sizeBefore = from ? [self sizeOf:file.from ?: file.path in:from] : size;
        diff.sizeAfter = to ? [self sizeOf:file.path in:to] : size;
    }
    return diff;
}

- (NSData *)content:(NSString *)path in:(NSString *)version most:(NSUInteger)most {
    if (!version) {
        NSString *disk = MGJoined(self.place.root, path);
        struct stat st;
        // Reading what is only in the cloud would download it.
        if (lstat(disk.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_size > (off_t)most || st.st_flags & SF_DATALESS) return nil;
        return [NSData dataWithContentsOfFile:disk options:NSDataReadingMappedIfSafe error:nil];
    }
    if (!version.length) return nil;
    MGGitCall *call = [self ask:@[@"cat-file", @"blob", [NSString stringWithFormat:@"%@:%@", version, path]]];
    call.most = most;
    MGGitAnswer *answer = [call answer:nil];
    return answer && !answer.code && !answer.isCut ? answer.output : nil;
}
- (BOOL)save:(NSString *)path in:(NSString *)version to:(NSString *)file error:(NSError **)error {
    return [self write:[self ask:@[@"cat-file", @"blob", [NSString stringWithFormat:@"%@:%@", version, path]]] to:file error:error];
}
@end
