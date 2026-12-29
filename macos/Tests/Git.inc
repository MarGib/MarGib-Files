// Tests of the Git core: the cases that all three systems share, then work with real repositories, all made here.
#import "MGGitParts.h"
#import "MGGitLog.h"

#pragma mark - Shared cases

static NSArray *Cases(NSString *section) {
    static NSDictionary *all;
    if (!all) all = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@"build/git-cases.json"] options:0 error:nil];
    NSArray *cases = all[section];
    CHECK(cases.count, @"%@", section);
    return cases;
}
static id Known(id value) { return value == NSNull.null ? nil : value; }
static BOOL Same(id a, id b) { a = Known(a); b = Known(b); return a == b || [a isEqual:b]; }
#define MATCH(a, b, what) do { id _a = (a), _b = (b); CHECK(Same(_a, _b), @"%@: got %@, expected %@", what, _a, _b); } while (0)
static NSData *Bytes(NSString *text) { return [text dataUsingEncoding:NSUTF8StringEncoding]; }

static NSString *Shown(MGGitAddress *a) {
    return a.kind == MGGitServerNone ? @"none" : [@{ @(MGGitServerGitHub): @"github:", @(MGGitServerOther): @"server:", @(MGGitServerFolder): @"folder:" }[@(a.kind)] stringByAppendingString:a.name];
}
static NSString *ReasonName(MGGitReason reason) {
    return @{ @(MGGitNotOwner): @"not owner", @(MGGitBusy): @"busy", @(MGGitLogin): @"login", @(MGGitServerKey): @"server key", @(MGGitUnreachable): @"unreachable",
              @(MGGitBehind): @"behind", @(MGGitBothSides): @"both sides", @(MGGitRefused): @"refused", @(MGGitNoAuthor): @"no author", @(MGGitNoServer): @"no server", @(MGGitGone): @"no server" /* one reason in the shared cases */,
              @(MGGitUnknown): @"unknown" }[@(reason)];
}
static NSArray *Described(NSArray<MGGitChange *> *changes) {
    NSMutableArray *all = [NSMutableArray array];
    for (MGGitChange *c in changes) {
        NSMutableDictionary *d = [@{ @"path": c.path, @"sign": MGSignLetter(c.sign) } mutableCopy];
        if (c.from) d[@"from"] = c.from;
        if (c.isUntracked) d[@"untracked"] = @YES;
        if (c.isFolder) d[@"folder"] = @YES;
        if (c.isPartlyPrepared) d[@"partly"] = @YES;
        [all addObject:d];
    }
    return all;
}

#define THERE(path) (!access(P(path).fileSystemRepresentation, F_OK))
/// The first commits of a history, as the window gets them.
static NSArray<MGGitCommit *> *Read1(MGGit *git, NSString *path, BOOL isFile, void (^set)(MGGitLog *), MGGitLog **kept) {
    MGGitLog *log = [[MGGitLog alloc] initWithGit:git];
    log.path = path;
    log.isFile = isFile;
    if (set) set(log);
    [log read:NSUIntegerMax];
    for (NSDate *start = NSDate.date; !log.isDone && -start.timeIntervalSinceNow < 20;) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    CHECK(log.isDone);
    if (kept) *kept = log;
    return log.problem ? nil : log.commits;
}
static NSArray<MGGitCommit *> *Past(MGGit *git, NSString *path, BOOL isFile) { return Read1(git, path, isFile, nil, NULL); }
static NSError *WhyNoPast(MGGit *git) { MGGitLog *log; Read1(git, @"", NO, nil, &log); return log.problem; }
/// What a search finds, in the order of the history.
static NSArray<NSString *> *FindIn(MGGitLog *log, NSString *text, MGGitSearch how) {
    NSMutableSet *all = [NSMutableSet set];
    __block BOOL done = NO;
    [log find:text by:how found:^(NSArray *commits, BOOL isDone, NSError *error) { [all addObjectsFromArray:commits]; done = isDone; CHECK(!error, @"%@", error.gitDetails); }];
    for (NSDate *start = NSDate.date; !done && -start.timeIntervalSinceNow < 20;) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    NSMutableArray *names = [NSMutableArray array];
    for (MGGitCommit *c in log.commits) if ([all containsObject:c.identifier]) [names addObject:c.subject];
    return names;
}
/// "0 i0 p1 o0": the column of the commit, and every line of its row.
static NSArray<NSString *> *Lanes(NSArray<MGGitCommit *> *commits, NSString *head) {
    MGGitGraph *graph = [[MGGitGraph alloc] initWithHead:head];
    NSMutableData *rows = [NSMutableData data], *lanes = [NSMutableData data];
    for (MGGitCommit *c in commits) { [graph add:c]; if (commits.count % 2) [graph take:rows lanes:lanes]; }
    [graph take:rows lanes:lanes];
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < rows.length / sizeof(MGGitRowLanes); i++) {
        MGGitRowLanes row = ((const MGGitRowLanes *)rows.bytes)[i];
        NSMutableString *text = [NSMutableString stringWithFormat:@"%d", row.column];
        for (int k = 0; k < row.count; k++) {
            MGGitLane l = ((const MGGitLane *)lanes.bytes)[row.at + k];
            [text appendFormat:@" %c%d", "pio"[l.way], l.column];
            CHECK(l.color < MGGitColors);
            for (int j = 0; j < k; j++) {
                MGGitLane other = ((const MGGitLane *)lanes.bytes)[row.at + j];
                if (other.way != l.way || abs(other.column - l.column) != 1 || l.way == MGGitIn) continue;
                CHECK(other.color != l.color, @"%@: two of color %d next to each other", text, l.color);
            }
        }
        if (row.more) [text appendString:@" …"];
        [all addObject:text];
    }
    return all;
}

static void TestGitCases(void) {
    for (NSArray *c in Cases(@"version")) {
        int v[2];
        MATCH([MGGitProgram version:v in:c[0]] ? (@[@(v[0]), @(v[1])]) : nil, c[1], c[0]);
    }
    for (NSArray *c in Cases(@"head")) {
        BOOL detached;
        NSString *name = [MGGitPlace head:Bytes(c[0]) detached:&detached];
        MATCH(name ? [detached ? @"commit:" : @"branch:" stringByAppendingString:name] : @"unknown", c[1], c[0]);
    }
    for (NSDictionary *c in Cases(@"config")) {
        MGGitConfig *config = [MGGitConfig parse:Bytes(c[@"text"])];
        MATCH(config.unusual, c[@"unusual"], c[@"what"]);
        MATCH(config.worktree, c[@"worktree"], c[@"what"]);
        CHECK(config.isBare == [c[@"bare"] boolValue], @"%@", c[@"what"]);
        if (!c[@"branch"]) continue;
        NSString *remote, *name;
        MATCH(Shown([config addressFor:c[@"branch"]]), c[@"server"], c[@"what"]);
        MATCH(([config upstreamOf:c[@"branch"] remote:&remote name:&name] ? [NSString stringWithFormat:@"%@/%@", remote, name] : nil), c[@"upstream"], c[@"what"]);
    }
    CHECK([MGGitConfig parse:[NSData dataWithBytes:"[core]\n\tbare = \xff\n" length:16]].unusual.count == 1);
    // For Unicode a colon with an accent is another character, for Git it is a colon.
    CHECK(![MGGitAddress isPlain:@"ext::\u0301sh"] && [MGGitConfig parse:Bytes(@"[remote \"origin\"]\n\turl = ext::\u0301sh\n")].unusual.count == 1);
    for (NSDictionary *c in Cases(@"address")) {
        MATCH(Shown([MGGitAddress address:c[@"url"]]), c[@"shown"], c[@"url"]);
        MATCH([MGGitAddress address:c[@"url"]].page, c[@"page"], c[@"url"]);
    }
    for (NSArray *c in Cases(@"plain_address")) CHECK([MGGitAddress isPlain:c[0]] == [c[1] boolValue], @"%@", c[0]);
    for (NSArray *c in Cases(@"cleaned")) MATCH([MGGitAddress cleaned:c[0]], c[1], c[0]);
    for (NSDictionary *c in Cases(@"link")) MATCH([[MGGitAddress address:c[@"url"]] pageOf:c[@"path"] version:c[@"version"] folder:[c[@"folder"] boolValue]], c[@"link"], c[@"path"]);
    for (NSDictionary *c in Cases(@"status")) {
        MGGitStatus *s = [MGGitStatus parse:Bytes(c[@"output"])];
        NSString *what = c[@"what"];
        MATCH(s.branch, c[@"branch"], what); MATCH(s.commit, c[@"commit"], what); MATCH(s.upstream, c[@"upstream"], what);
        MATCH(s.ahead < 0 ? nil : @(s.ahead), c[@"ahead"], what); MATCH(s.behind < 0 ? nil : @(s.behind), c[@"behind"], what);
        MATCH(Described(s.changes), c[@"changes"], what);
        NSDictionary<NSString *, NSDictionary *> *folders = c[@"signs"];
        for (NSString *folder in folders) for (NSString *name in folders[folder])
            MATCH(MGSignLetter([[s signsIn:folder] signOf:name]), Known(folders[folder][name]) ?: @"", ([NSString stringWithFormat:@"%@/%@", folder, name]));
    }
    for (NSArray *c in Cases(@"push")) {
        MGGitReason reason = 0;
        MGGitSent sent = [MGGit parsePush:c[0] reason:&reason];
        MATCH(sent == MGGitSentDone ? @"sent" : sent == MGGitSentNothing ? @"nothing" : reason ? ReasonName(reason) : nil, c[1], c[0]);
    }
    for (NSArray *c in Cases(@"error")) MATCH(ReasonName([MGGitAnswer reason:c[0]]), c[1], c[0]);
    for (NSArray *c in Cases(@"endangered")) MATCH([MGGitAnswer endangered:c[0]], c[1], c[0]);
    for (NSArray *c in Cases(@"progress")) {
        MGGitStep step;
        int percent;
        BOOL found = [MGGitAnswer progress:c[0] step:&step percent:&percent];
        MATCH((found ? @[@"preparing", @"receiving", @"sending", @"finishing"][step] : nil), c[1], c[0]);
        MATCH(found ? @(percent) : nil, c[2], c[0]);
    }
    for (NSDictionary *c in Cases(@"diff")) {
        MGGitDiff *diff = [MGGitDiff parse:Bytes(c[@"output"])];
        NSMutableArray *lines = [NSMutableArray array];
        for (MGDiffLine *l in diff.lines) [lines addObject:@[@[@"same", @"added", @"removed", @"gap"][l.kind], l.old ? @(l.old) : NSNull.null, l.new ? @(l.new) : NSNull.null, l.text]];
        MATCH(lines, c[@"lines"], c[@"what"]);
        CHECK(diff.isBinary == [c[@"binary"] boolValue]);
    }
    for (NSDictionary *c in Cases(@"log")) {
        NSMutableArray *all = [NSMutableArray array];
        for (MGGitCommit *m in [MGGitCommit parse:Bytes(c[@"output"])]) [all addObject:@{ @"id": m.identifier, @"parents": m.parents, @"author": m.author, @"email": m.mail, @"time": @(m.time), @"subject": m.subject }];
        MATCH(all, c[@"commits"], @"log");
    }
    for (NSDictionary *c in Cases(@"files")) MATCH(Described([MGGitCommit parseFiles:Bytes(c[@"output"])]), c[@"changes"], @"files");
    for (NSDictionary *c in Cases(@"references")) {
        NSMutableArray *all = [NSMutableArray array];
        NSArray<MGGitBranch *> *found = [MGGitBranch parse:c[@"output"] remotes:c[@"remotes"]];
        for (MGGitBranch *b in found)
            [all addObject:@{ @"kind": @[@"here", @"server", @"tag"][b.kind], @"name": b.name, @"remote": b.remote ?: NSNull.null, @"commit": b.identifier, @"current": @(b.isCurrent), @"upstream": b.upstream ?: NSNull.null, @"gone": @(b.isGone),
                @"ahead": @(b.ahead), @"behind": @(b.behind), @"author": b.author, @"mail": b.mail, @"time": @(b.time), @"subject": b.subject }];
        MATCH(all, c[@"branches"], @"branches");
        MATCH([[MGGitBranch listed:found] valueForKey:@"shown"], c[@"listed"], @"listed");
        NSMutableArray *people = [NSMutableArray array];
        for (MGGitPerson *p in [MGGitPerson of:[MGGitBranch listed:found]]) [people addObject:@[p.name, p.mail, @(p.count)]];
        MATCH(people, c[@"people"], @"people");
    }
    for (NSArray *c in Cases(@"branch_search")) {
        MGGitBranch *b = [MGGitBranch parse:[NSString stringWithFormat:@"refs/heads/%@\0%@\0\0 \0\0\0a\0<a>\0%d\0x\n", c[0], @"1", 1] remotes:@[]].firstObject;
        NSMutableIndexSet *places = [NSMutableIndexSet indexSet];
        CHECK([b has:[MGGitBranch wordsOf:c[1]] places:places] == [c[2] boolValue], @"%@", c);
    }
    for (NSArray *c in Cases(@"initials")) MATCH([MGGitPerson initials:c[0]], [c[1] length] ? c[1] : @"?", c[0]);
    MATCH([MGGitPerson initials:@"Łukasz von Żak"], @"ŁV", @"three words");
    MATCH([MGGitPerson initials:@"a.nowak"], @"AN", @"a login");
    MATCH([MGGitPerson initials:@"山田 太郎"], @"山", @"wide signs");
    for (NSArray *c in Cases(@"person_color")) CHECK([MGGitPerson colorOf:c[0]] == [c[1] unsignedIntegerValue], @"%@", c);
    for (NSDictionary *c in Cases(@"branches")) {
        NSMutableDictionary *found = [@{ @"here": [NSMutableArray array], @"server": [NSMutableArray array], @"tags": [NSMutableArray array] } mutableCopy];
        NSArray<MGGitBranch *> *all = [MGGitBranch listed:[MGGitBranch parse:c[@"output"] remotes:c[@"remotes"]]];
        for (MGGitBranch *b in all)
            [found[@[@"here", @"server", @"tags"][b.kind]] addObject:b.kind == MGGitTag ? @{ @"name": b.name, @"id": b.identifier, @"time": @(b.time) } :
                @{ @"name": b.name, @"remote": b.remote ?: NSNull.null, @"current": @(b.isCurrent), @"upstream": b.upstream ?: NSNull.null, @"gone": @(b.isGone), @"ahead": @(b.ahead), @"behind": @(b.behind),
                    @"id": b.identifier, @"author": b.author, @"email": b.mail, @"time": @(b.time), @"subject": b.subject }];
        for (NSString *group in found) MATCH(found[group], c[group], group);
        NSMutableArray *people = [NSMutableArray array];
        for (MGGitPerson *p in [MGGitPerson of:[all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGGitBranch *b, id x) { return b.kind != MGGitTag; }]]]) [people addObject:@[p.name, p.mail, @(p.count)]];
        MATCH(people, c[@"people"], @"people of all systems");
    }
    for (NSDictionary *c in Cases(@"next_step")) {
        NSInteger (^number)(NSString *) = ^NSInteger(NSString *key) { return c[key] == NSNull.null ? -1 : [c[key] integerValue]; };
        MGGitNext next = MGGitNextStep([c[@"unfinished"] boolValue], number(@"conflicts"), number(@"changes"), number(@"ahead"), number(@"behind"), [c[@"server"] boolValue]);
        NSString *wanted = c[@"next"] == NSNull.null ? @"" : [[c[@"next"] componentsSeparatedByString:@" "] firstObject];
        NSString *found = @[@"", @"finish", @"pull", @"commit", @"push"][next];
        CHECK([found isEqualToString:[wanted isEqualToString:@"solve"] ? @"finish" : wanted], @"%@: %@", c[@"what"], found);
    }
    for (NSDictionary *c in Cases(@"counts")) {   // the files come before their numbers
        NSMutableData *text = [NSMutableData data];
        for (NSString *path in c[@"counts"]) { [text appendData:Bytes([@":100644 100644 1111111 2222222 M" stringByAppendingFormat:@"%C%@%C", (unichar)0, path, (unichar)0])]; }
        [text appendData:Bytes(c[@"output"])];
        NSArray<MGGitChange *> *files = [MGGitCommit parseFiles:text];
        CHECK(files.count == [c[@"counts"] count], @"numbers of files");
        for (MGGitChange *f in files) { NSArray *n = c[@"counts"][f.path]; CHECK((NSNull *)n == NSNull.null ? f.added <= 0 && f.removed <= 0 : f.added == [n[0] integerValue] && f.removed == [n[1] integerValue], @"%@", f.path); }
    }
    for (NSDictionary *c in Cases(@"lanes")) {
        MGGitGraph *graph = [[MGGitGraph alloc] initWithHead:c[@"head"]];
        NSMutableData *text = [NSMutableData data], *rows = [NSMutableData data], *lanes = [NSMutableData data];
        for (NSArray *one in c[@"commits"]) { [text appendData:Bytes([NSString stringWithFormat:@"%@\037%@\037a\037\0371\037x", one[0], [one[1] componentsJoinedByString:@" "]])]; [text appendBytes:"" length:1]; }
        for (MGGitCommit *one in [MGGitCommit parse:text]) [graph add:one];
        [graph take:rows lanes:lanes];
        NSArray<NSDictionary *> *wanted = c[@"rows"];
        CHECK(rows.length / sizeof(MGGitRowLanes) == wanted.count, @"%@", c[@"what"]);
        for (NSUInteger i = 0; i < wanted.count && i < rows.length / sizeof(MGGitRowLanes); i++) {
            MGGitRowLanes row = ((const MGGitRowLanes *)rows.bytes)[i];
            NSDictionary *parts = @{ @"past": [NSMutableSet set], @"above": [NSMutableSet set], @"below": [NSMutableSet set] };
            for (int k = 0; k < row.count; k++) { MGGitLane l = ((const MGGitLane *)lanes.bytes)[row.at + k]; [parts[@[@"past", @"above", @"below"][l.way]] addObject:@[@(l.column), @(l.color)]]; }
            CHECK(row.column == [wanted[i][@"lane"] intValue] && row.color == [wanted[i][@"color"] intValue], @"%@, row %lu: %d in color %d", c[@"what"], (unsigned long)i, row.column, row.color);
            for (NSString *part in parts) CHECK([parts[part] isEqual:[NSSet setWithArray:wanted[i][part]]], @"%@, row %lu, %@: %@", c[@"what"], (unsigned long)i, part, parts[part]);
        }
    }
    for (NSDictionary *c in Cases(@"graph")) {
        NSMutableData *text = [NSMutableData data];
        for (NSArray *one in c[@"commits"]) { [text appendData:Bytes([NSString stringWithFormat:@"%@\037%@\037a\037\0371\037x", one[0], [one[1] componentsJoinedByString:@" "]])]; [text appendBytes:"" length:1]; }
        NSArray *commits = [MGGitCommit parse:text];
        for (NSString *head in @[[commits.firstObject identifier] ?: @"", @"", [commits.lastObject identifier] ?: @""]) MATCH(Lanes(commits, head.length ? head : nil), c[@"rows"], c[@"what"]);
    }
    for (NSDictionary *c in Cases(@"words")) {
        NSIndexSet *gone, *new;
        BOOL alike = [MGGitDiff words:c[@"before"] to:c[@"after"] removed:&gone added:&new];
        NSArray *(^texts)(NSIndexSet *, NSString *) = ^(NSIndexSet *set, NSString *line) {
            NSMutableArray *all = [NSMutableArray array];
            [set enumerateRangesUsingBlock:^(NSRange r, BOOL *stop) { [all addObject:[line substringWithRange:r]]; }];
            return all;
        };
        MATCH(alike ? texts(gone, c[@"before"]) : nil, c[@"removed"], c[@"before"]);
        MATCH(alike ? texts(new, c[@"after"]) : nil, c[@"added"], c[@"after"]);
    }
    for (NSArray *c in Cases(@"secret")) CHECK([MGGit isSecret:c[0]] == [c[1] boolValue], @"%@", c[0]);
}

#pragma mark - Real repositories

static NSString *gitScript;
/// Git as the user would type it. Every folder is one of these tests.
static NSString *RunGit(NSString *folder, NSArray<NSString *> *arguments) {
    MGProcess *p = [MGProcess run:gitScript arguments:[@[@"-c", @"protocol.file.allow=always"] arrayByAddingObjectsFromArray:arguments] folder:P(folder) input:nil];
    CHECK(p.status == 0, @"%@ in %@: %@", arguments, folder, p.errorText);
    return [[[NSString alloc] initWithData:p.output encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
}
static NSString *Sh(NSString *folder, NSString *line) { return RunGit(folder, [line componentsSeparatedByString:@" "]); }
static MGGit *Open(NSString *folder) {
    return [[MGGit alloc] initWithPlace:[MGGitPlace find:P(folder)] program:[MGGitProgram at:gitScript] trust:[[MGGitTrust alloc] initWithKey:nil]];
}
static void Author(NSString *folder) { RunGit(folder, @[@"config", @"user.name", @"Żaneta Test"]); Sh(folder, @"config user.email test@example.org"); }
static MGGit *Empty(NSString *folder) {
    MakeFolder(folder);
    Sh(folder, @"init -q");
    Sh(folder, @"symbolic-ref HEAD refs/heads/main");
    Author(folder);
    return Open(folder);
}
/// With one commit of the file "a.txt".
static MGGit *Repository(NSString *folder) {
    MGGit *git = Empty(folder);
    Write([folder stringByAppendingString:@"/a.txt"], @"one\ntwo\nthree\n");
    Sh(folder, @"add .");
    Sh(folder, @"commit -qm First");
    return git;
}
/// A program that leaves the file "ran" behind.
static NSString *Program(NSString *path, NSString *more) {
    Write(path, [NSString stringWithFormat:@"#!/bin/sh\necho x >> '%@'\n%@\n", P(@"ran"), more]);
    chmod(P(path).fileSystemRepresentation, 0755);
    return P(path);
}
static BOOL HasRun(void) { return !unlink(P(@"ran").fileSystemRepresentation); }
static MGGitStatus *StatusOf(MGGit *git) {
    NSError *error;
    MGGitStatus *status = [git status:@"" error:&error];
    CHECK(status, @"%@", error);
    return status;
}
static NSArray<MGGitChange *> *Changes(MGGit *git) { return StatusOf(git).changes; }
/// "N new.txt, M old.txt"
static NSString *Listed(NSArray<MGGitChange *> *changes) { return [[changes valueForKey:@"description"] componentsJoinedByString:@", "]; }
static BOOL Commit(MGGit *git, NSString *message, NSArray *changes) {
    NSError *error;
    BOOL done = [git commit:changes message:message error:&error];
    CHECK(done, @"%@: %@", message, error);
    return done;
}
static NSArray *What(NSError *error) { return [error.gitFound valueForKey:@"what"] ?: @[]; }
/// The reason why `call` failed; 0 when it worked.
#define WHY(call) ({ NSError *error = nil; (void)(call); error.code; })
#define FOUND(call) ({ NSError *error = nil; (void)(call); What(error); })
static MGGitChange *ChangeOf(NSArray<MGGitChange *> *changes, NSString *path) {
    for (MGGitChange *c in changes) if ([c.path isEqualToString:path]) return c;
    CHECK(NO, @"no change of %@ in %@", path, changes);
    return nil;
}
static NSString *Head(MGGitPlace *place) { BOOL detached; NSString *name = [place head:&detached]; return name ? [detached ? @"commit:" : @"branch:" stringByAppendingString:name] : @"unknown"; }

static void TestGitPlaces(void) {
    Repository(@"git/main");
    Sh(@"git/main", @"remote add origin https://me:secret@github.com/Owner/project.git");
    MakeFolder(@"git/main/docs/deep");
    MGGitPlace *place = [MGGitPlace find:P(@"git/main/docs/deep")];
    EQUAL(place.root, P(@"git/main"));
    EQUAL(Head(place), @"branch:main");
    EQUAL(Shown([place.config addressFor:@"main"]), @"github:Owner/project");
    EQUAL([place relative:P(@"git/main/docs/x y")], @"docs/x y");
    EQUAL([place relative:P(@"git/main")], @"");
    CHECK(![place relative:P(@"git")] && ![MGGitPlace find:P(@"git")] && ![MGGitPlace find:P(@"git/main/.git")] && ![MGGitPlace find:P(@"git/main/.git/refs/heads")]);
    CHECK(![MGGitPlace find:@"/"] && ![MGGitPlace find:P(@"git/not there")] && ![MGGitPlace find:@""]);
    // The way through a link, or with other capitals, leads to the same place.
    symlink(P(@"git/main").UTF8String, P(@"git/link").UTF8String);
    EQUAL([MGGitPlace find:P(@"git/link/docs")], place);
    if ([MGFileOps exists:P(@"GIT/MAIN")]) EQUAL([MGGitPlace find:P(@"GIT/Main/docs")], place);
    // A link to a folder elsewhere is a file of the repository.
    symlink(P(@"git").UTF8String, P(@"git/main/out").UTF8String);
    EQUAL([place relative:P(@"git/main/out")], @"out");
    unlink(P(@"git/main/out").UTF8String);

    // Another folder of the same repository, and one without a branch.
    RunGit(@"git/main", @[@"worktree", @"add", @"-q", @"../second", @"-b", @"fix/ą"]);
    MGGitPlace *second = [MGGitPlace find:P(@"git/second")];
    EQUAL(Head(second), @"branch:fix/ą");
    CHECK([MGFileOps isSameFile:second.common as:P(@"git/main/.git")]);
    EQUAL(Shown([second.config addressFor:@"fix/ą"]), @"github:Owner/project");
    EQUAL(StatusOf(Open(@"git/second")).branch, @"fix/ą");
    Sh(@"git/second", @"switch -q --detach");
    EQUAL(Head(second), ([@"commit:" stringByAppendingString:[Sh(@"git/main", @"rev-parse HEAD") substringToIndex:7]]));
    CHECK(!StatusOf(Open(@"git/second")).branch);

    // A repository inside of another one.
    Repository(@"git/library");
    RunGit(@"git/main", @[@"submodule", @"--quiet", @"add", P(@"git/library"), @"lib"]);
    MGGit *inside = Open(@"git/main/lib");
    EQUAL(inside.place.root, P(@"git/main/lib"));
    EQUAL(Listed(Changes(inside)), @"");
    NSString *config = @"git/main/.git/modules/lib/config";
    Write(config, [Read(config) stringByAppendingString:@"[core]\n\tworktree = ../../../../elsewhere\n"]);
    EQUAL(FOUND([inside status:@"" error:&error]), @[@"core.worktree = ../../../../elsewhere"]);

    // Something that only looks like a repository, and a file that is too large to be read.
    Write(@"git/fake/.git", @"gitdir: nowhere\n");
    MakeFolder(@"git/fake2/.git/objects");
    Write(@"git/fake3/.git", [@"" stringByPaddingToLength:2 << 20 withString:@"x" startingAtIndex:0]);
    for (NSString *name in @[@"git/fake", @"git/fake2", @"git/fake3"]) CHECK(![MGGitPlace find:P(name)], @"%@", name);
}

static void TestGitTrust(void) {
    NSString *program = Program(@"git/evil.sh", @"cat");
    NSArray<NSArray *> *settings = @[@[@"core.fsmonitor", program], @[@"filter.x.clean", program], @[@"diff.external", program], @[@"diff.x.textconv", program],
        @[@"core.hooksPath", root], @[@"core.sshCommand", program], @[@"include.path", @"../other"]];
    for (NSUInteger i = 0; i < settings.count; i++) {
        NSString *name = [NSString stringWithFormat:@"git/r%lu", i];
        MGGit *git = Repository(name);
        RunGit(name, @[@"config", settings[i][0], settings[i][1]]);
        Write([name stringByAppendingString:@"/.gitattributes"], @"* filter=x diff=x\n");
        Write([name stringByAppendingString:@"/a.txt"], @"ONE\nTWO\nTHREE\n");   // as long as before, so Git has to read it
        CHECK(FOUND([git status:@"" error:&error]).count == 1 && WhyNoPast(git).gitFound.count == 1
              && FOUND([git ignoredIn:@"" names:@[@"a.txt"] error:&error]).count == 1, @"%@", settings[i][0]);
        CHECK(!HasRun(), @"%@", settings[i][0]);
        EQUAL(Head(git.place), @"branch:main");
    }
    // The same settings do run when the user agrees, so the check above means something.
    NSError *error;
    MGGit *git = Open(@"git/r1");
    [git status:@"" error:&error];
    [git trust:error.gitFound];
    StatusOf(git);
    CHECK(HasRun());
    RunGit(@"git/r1", @[@"config", @"filter.y.clean", program]);   // one more setting means a new question
    CHECK(FOUND([git status:@"" error:&error]).count == 2);

    // Settings of a repository inside of this one, and of one that is only a folder in it.
    Repository(@"git/library2");
    MGGit *outer = Repository(@"git/outer");
    Sh(@"git/outer", @"submodule --quiet add ../library2 lib");
    Sh(@"git/outer", @"commit -qm Library");
    RunGit(@"git/outer/lib", @[@"config", @"filter.x.clean", program]);
    RunGit(@"git/outer/lib", @[@"config", @"core.fsmonitor", program]);
    Write(@"git/outer/lib/.gitattributes", @"* filter=x\n");
    Write(@"git/outer/lib/a.txt", @"changed\n");
    Sh(@"git/outer", @"init -q --bare buried");
    RunGit(@"git/outer/buried", @[@"config", @"core.fsmonitor", program]);
    NSArray *changes = Changes(outer);
    EQUAL(Listed(changes), @"N buried");
    CHECK([outer diff:changes[0] error:nil] && !HasRun());
    NSArray<NSString *> *asked = [FOUND([outer commit:changes message:@"x" error:&error]) sortedArrayUsingSelector:@selector(compare:)];
    CHECK(asked.count == 2 && [asked[0] hasPrefix:@"core.fsmonitor"] && [asked[1] hasPrefix:@"filter.x.clean"] && !HasRun(), @"%@", asked);

    // What the user allowed stays in the settings, until it is taken back.
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"gitTest"];
    MGGitTrust *trust = [[MGGitTrust alloc] initWithKey:@"gitTest"];
    NSArray *found = git.place.unusual;
    [trust add:git.place found:found];
    [trust add:git.place found:found];
    trust = [[MGGitTrust alloc] initWithKey:@"gitTest"];
    CHECK([trust has:git.place found:found] && ![trust has:git.place found:@[]] && ![trust has:outer.place found:found]);
    EQUAL(trust.folders, @[git.place.root]);
    [trust remove:git.place.root];
    CHECK(![[[MGGitTrust alloc] initWithKey:@"gitTest"] has:git.place found:found]);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"gitTest"];
}

static void TestGitHooks(void) {
    MGGit *git = Repository(@"git/hooks");
    Write(@"git/hooks/a.txt", @"changed\n");
    Write(@"git/hooks/.git/hooks/pre-push", @"not a program");
    Program(@"git/hooks/.git/hooks/pre-commit.sample", @"");
    NSArray *changes = Changes(git);
    CHECK([git check:YES error:nil]);
    for (NSString *hook in @[@"pre-commit", @"post-checkout", @"post-index-change"]) Program([@"git/hooks/.git/hooks/" stringByAppendingString:hook], @"");
    EQUAL(Listed(Changes(git)), @"M a.txt");
    CHECK(!HasRun());
    NSError *error;
    CHECK(![git commit:changes message:@"Second" error:&error]);
    EQUAL(What(error), (@[@"post-checkout", @"post-index-change", @"pre-commit"]));
    CHECK(FOUND([git refresh:&error]).count == 3 && !HasRun());
    [git trust:error.gitFound];
    Commit(git, @"Second", changes);
    CHECK(HasRun());
    Program(@"git/hooks/.git/hooks/pre-commit", @"exit 0");   // another content is another program
    CHECK(FOUND([git createBranch:@"x" at:nil error:&error]).count == 3);

    // A broken repository does not lead to the one above. With a colon in the path Git cannot be told where to stop.
    NSString *program = Program(@"git/evil.sh", @"cat");
    HasRun();
    Repository(@"git/above");
    RunGit(@"git/above", @[@"config", @"core.fsmonitor", program]);
    for (NSString *name in @[@"git/above/in", @"git/above/a:b/in"]) {
        MGGit *inner = Repository(name);
        Write([name stringByAppendingString:@"/.git/HEAD"], @"ref: refs/\0\n");
        [NSFileManager.defaultManager removeItemAtPath:P([name stringByAppendingString:@"/.git/objects"]) error:nil];
        EQUAL([MGGitPlace find:P(name)].root, P(@"git/above"));
        CHECK(![inner status:@"" error:nil] && !HasRun(), @"%@", name);
    }
    EQUAL(Listed(Changes(Repository(@"git/above/c:d/in"))), @"");
}

static void TestGitNames(void) {
    MGGit *git = Empty(@"git/names");
    // The third one is in the form that some programs and older disks use for names with accents.
    NSArray<NSString *> *odd = @[@"zażółć gęślą.txt", @"a*", @"Żo\u0301łw", @"ab", @":(glob)x", @"-x", @"\"q\"", @"new\nline", @" space", @"tab\t"];
    NSString *(^at)(NSString *) = ^(NSString *name) { return [@"git/names/" stringByAppendingString:name]; };
    for (NSString *name in odd) Write(at(name), [NSString stringWithFormat:@"text of %@\n", [name stringByReplacingOccurrencesOfString:@"\n" withString:@""]]);
    MGGitStatus *status = StatusOf(git);
    CHECK(!status.commit && [status.branch isEqualToString:@"main"] && status.changes.count == odd.count);
    MGGitSigns *signs = [status signsIn:@""];
    for (MGItem *it in [MGDirectory list:P(@"git/names") showHidden:NO error:nil]) if (!it->isParent) CHECK([signs signOf:it->name] == MGSignNew, @"%@", it->name);

    // Before the first commit, and with a name that would mean more files for Git.
    MGGitChange *star = ChangeOf(status.changes, @"a*");
    CHECK([git diff:star error:nil].lines.count == 1);
    Commit(git, @"Only the star", @[star]);
    EQUAL(Sh(@"git/names", @"ls-files"), @"a*");
    Commit(git, @"The rest", Changes(git));
    EQUAL(Listed(Changes(git)), @"");
    for (NSString *name in odd) Write(at(name), @"other\n");
    CHECK(Changes(git).count == odd.count);
    for (MGGitChange *c in Changes(git)) {
        EQUAL([[git diff:c error:nil].lines valueForKey:@"kind"], (@[@(MGLineRemoved), @(MGLineAdded)]));
        CHECK(Past(git, c.path, YES).count == 1, @"%@", c);
        CHECK(Past(git, [git.place relative:P(at(c.path))], YES).count == 1, @"%@", c);
    }
    EQUAL(StatusOf(git).commit, Sh(@"git/names", @"rev-parse HEAD"));

    Write(at(@".gitignore"), @"*.log\nbuild/\nżó*\n");
    Write(at(@"sub/x.log"), @"");
    Write(at(@"build/y"), @"");
    EQUAL(([git ignoredIn:@"sub" names:@[@"x.log", @"z.txt"] error:nil]), [NSSet setWithObject:@"x.log"]);
    EQUAL(([git ignoredIn:@"" names:@[@"build", @"ab", @"a*", @"z\u0307o\u0301ł"] error:nil]), ([NSSet setWithArray:@[@"build", @"żół"]]));
    Write(at(@"known.log"), @"");
    Sh(@"git/names", @"add -f known.log");
    CHECK([git ignoredIn:@"" names:@[@"known.log"] error:nil].count == 0);   // a rule fits, but Git keeps the file
    CHECK([git ignoredIn:@"" names:odd error:nil].count == 0 && [[git ignoredIn:@"" names:@[] error:nil] isEqual:NSSet.set]);
}

static void TestGitCommit(void) {
    MGGit *git = Repository(@"git/commit");
    Write(@"git/commit/old name", [@"" stringByPaddingToLength:100 withString:@"same\n" startingAtIndex:0]);
    Write(@"git/commit/gone", @"x");
    Commit(git, @"Second", Changes(git));
    RunGit(@"git/commit", @[@"mv", @"old name", @"new name"]);
    unlink(P(@"git/commit/gone").UTF8String);
    Write(@"git/commit/a.txt", @"one\nTWO\nthree\n");
    Write(@"git/commit/new/deep/b.txt", @"b");
    Write(@"git/commit/new/.env", @"PASSWORD=x");
    Write(@"git/commit/prepared", @"p");
    Sh(@"git/commit", @"add prepared");
    Write(@"git/commit/new/film", @"");
    truncate(P(@"git/commit/new/film").UTF8String, 60 << 20);
    Repository(@"git/commit/other");
    NSArray<MGGitChange *> *(^all)(void) = ^{ return [git withNewFiles:StatusOf(git) error:nil].changes; };
    NSString *before = Listed(all());
    EQUAL(before, @"M a.txt, D gone, N new/.env, N new/deep/b.txt, N new/film, R new name, N other, N prepared");
    NSMutableArray *doubts = [NSMutableArray array], *chosen = [NSMutableArray array];
    for (MGGitChange *c in all()) {
        MGGitDoubt doubt = [git doubt:c];
        if (doubt) [doubts addObject:@(doubt)];
        else if (![c.path isEqualToString:@"prepared"]) [chosen addObject:c];
    }
    EQUAL(doubts, (@[@(MGGitDoubtSecret), @(MGGitDoubtLarge), @(MGGitDoubtFolder)]));

    // A hook that says no leaves everything as it was.
    Program(@"git/commit/.git/hooks/pre-commit", @"echo no >&2\nexit 1");
    NSError *error;
    CHECK(![git commit:chosen message:@"x" error:&error] && error.code == MGGitNotTrusted);
    [git trust:error.gitFound];
    CHECK(![git commit:chosen message:@"x" error:&error] && error.code == MGGitUnknown && [error.gitDetails isEqualToString:@"no"], @"%@", error);
    EQUAL(Listed(all()), before);
    CHECK(ChangeOf(all(), @"new/deep/b.txt").isUntracked);
    unlink(P(@"git/commit/.git/hooks/pre-commit").UTF8String);

    Commit(git, @"# Zażółć\n\n-- text  \n", chosen);
    EQUAL(Listed(all()), @"N new/.env, N new/film, N other, N prepared");
    EQUAL(Sh(@"git/commit", @"diff --cached --name-only"), @"prepared");
    NSArray<MGGitCommit *> *log = Past(git, @"", NO);
    CHECK(log.count == 3 && [log[0].subject isEqualToString:@"# Zażółć"] && [log[0].author isEqualToString:@"Żaneta Test"]);
    EQUAL([git messageOf:log[0] mail:NULL error:nil], @"# Zażółć\n\n-- text");
    NSArray<MGGitChange *> *files = [git filesOf:log[0] error:nil];
    EQUAL(Listed(files), @"M a.txt, D gone, R new name, N new/deep/b.txt");
    NSMutableArray *added = [NSMutableArray array];
    for (MGDiffLine *l in [git diff:files[0] in:log[0] error:nil].lines) if (l.kind == MGLineAdded) [added addObject:l.text];
    EQUAL(added, @[@"TWO"]);
    // The first commit has nothing before it, and a file keeps its past under a new name.
    CHECK([git filesOf:log[2] error:nil][0].sign == MGSignNew);
    CHECK(Past(git, @"new name", YES).count == 2 && Past(git, @"new", NO).count == 1);
    CHECK(![git commit:@[] message:@"x" error:nil] && ![git commit:all() message:@"  \n" error:nil]);

    // An author is needed.
    MakeFolder(@"git/author");
    Sh(@"git/author", @"init -q");
    git = Open(@"git/author");
    Write(@"git/author/a", @"x");
    NSArray *none = Past(git, @"", NO);
    CHECK(none && !none.count && !git.hasAuthor && WHY([git commit:Changes(git) message:@"x" error:&error]) == MGGitNoAuthor);
    EQUAL(Listed(Changes(git)), @"N a");
    CHECK(Changes(git)[0].isUntracked && [git setAuthor:@"Zażółć Gęślą" email:@"z@example.org" error:nil]);
    EQUAL(git.authorName, @"Zażółć Gęślą");
    CHECK([git.author hasPrefix:@"Zażółć Gęślą, "] && [git.author containsString:@"@"] && ![git.author containsString:@">"]);
    Commit(git, @"x", Changes(git));
}

static void TestGitDiff(void) {
    MGGit *git = Repository(@"git/diff");
    [[NSData dataWithBytes:"\0\1\2" length:3] writeToFile:P(@"git/diff/image") atomically:NO];
    Write(@"git/diff/long", @"");
    Commit(git, @"Second", Changes(git));
    [[NSData dataWithBytes:"\0\1\2\3\4" length:5] writeToFile:P(@"git/diff/image") atomically:NO];
    Write(@"git/diff/long", [@"" stringByPaddingToLength:30000 withString:@"line\n" startingAtIndex:0]);
    Write(@"git/diff/wide", [@"" stringByPaddingToLength:3 << 20 withString:@"x" startingAtIndex:0]);
    symlink("a.txt", P(@"git/diff/link").UTF8String);
    EQUAL(Listed(Changes(git)), @"M image, M long, N link, N wide");
    NSMutableArray<MGGitDiff *> *diffs = [NSMutableArray array];
    for (MGGitChange *c in Changes(git)) [diffs addObject:[git diff:c error:nil]];
    CHECK(diffs[0].isBinary && diffs[0].sizeBefore == 3 && diffs[0].sizeAfter == 5);
    CHECK(diffs[1].lines.count == 5000 && diffs[1].isCut);
    CHECK([diffs[2].lines[0].text isEqualToString:@"a.txt"] && !diffs[2].isCut);
    CHECK(diffs[3].lines[0].text.length == 2 << 20 && diffs[3].isCut);
    Sh(@"git/diff", @"add wide");   // Git itself is stopped when more comes than is shown
    CHECK([git diff:ChangeOf(Changes(git), @"wide") error:nil].isCut);
    MGGitCommit *image = Past(git, @"image", YES)[0];
    MGGitDiff *diff = [git diff:[git filesOf:image error:nil][0] in:image error:nil];
    CHECK(diff.isBinary && diff.sizeBefore == 0 && diff.sizeAfter == 3);
}

static void TestGitRestore(void) {
    MGGit *git = Repository(@"git/restore");
    Write(@"git/restore/gone", @"x");
    Write(@"git/restore/old", [@"" stringByPaddingToLength:100 withString:@"same\n" startingAtIndex:0]);
    Commit(git, @"Second", Changes(git));
    Write(@"git/restore/a.txt", @"work of a day");
    Sh(@"git/restore", @"add a.txt");
    unlink(P(@"git/restore/gone").UTF8String);
    Sh(@"git/restore", @"mv old fresh");
    Write(@"git/restore/new", @"stays");
    NSArray<NSArray<NSString *> *> *moved = [git restore:Changes(git) error:nil];
    EQUAL(Listed(Changes(git)), @"N new");
    EQUAL(Read(@"git/restore/a.txt"), @"one\ntwo\nthree\n");
    CHECK([MGFileOps exists:P(@"git/restore/gone")] && [MGFileOps exists:P(@"git/restore/old")] && ![MGFileOps exists:P(@"git/restore/fresh")]);
    CHECK(moved.count == 2);
    for (NSArray<NSString *> *pair in moved) {   // out of the Trash again
        CHECK([pair[0] containsString:@"/.Trash"]);
        unlink(pair[1].fileSystemRepresentation);
        CHECK([MGFileOps rename:pair[0] to:pair[1] error:nil]);
    }
    EQUAL(Read(@"git/restore/a.txt"), @"work of a day");
    // Git fails, so the file comes back.
    Write(@"git/restore/.git/index.lock", @"");
    CHECK(WHY([git restore:Changes(git) error:&error]) == MGGitBusy);
    EQUAL(Read(@"git/restore/a.txt"), @"work of a day");
    CHECK([MGFileOps exists:P(@"git/restore/.git/index.lock")]);
}

/// The names of the files are said at once; only when there are many, the rest is under the details.
static void TestGitManyInTheWay(void) {
    MGGit *git = Repository(@"git/many");
    for (int i = 0; i < 12; i++) Write([NSString stringWithFormat:@"git/many/f%02d.txt", i], @"one\n");
    Commit(git, @"Many", Changes(git));
    CHECK([git createBranch:@"other" at:nil error:nil]);
    for (int i = 0; i < 12; i++) Write([NSString stringWithFormat:@"git/many/f%02d.txt", i], @"two\n");
    Commit(git, @"All", Changes(git));
    for (int i = 0; i < 12; i++) Write([NSString stringWithFormat:@"git/many/f%02d.txt", i], @"three\n");
    NSError *error;
    for (MGGitBranch *b in [git branches:nil]) if ([b.name isEqualToString:@"main"]) CHECK(![git switchTo:b error:&error]);
    CHECK(error.code == MGGitWouldOverwrite && error.gitFiles.count == 12 && [error.gitDetails containsString:@"f11.txt"]);
}

static void TestGitBranches(void) {
    MGGit *git = Repository(@"git/branches");
    CHECK([git isBranchName:@"fix/ą"]);
    for (NSString *name in @[@"", @"a b", @"-x", @"a..b", @"@{-1}", @"x.lock"]) CHECK(![git isBranchName:name] && ![git createBranch:name at:nil error:nil], @"%@", name);
    CHECK([git createBranch:@"fix/ą" at:nil error:nil]);
    Write(@"git/branches/a.txt", @"other\n");
    Commit(git, @"On the branch", Changes(git));
    NSArray<MGGitBranch *> *all = [git branches:nil];
    CHECK(all.count == 2);
    MGGitBranch *main = [all[0].name isEqualToString:@"main"] ? all[0] : all[1];
    Write(@"git/branches/a.txt", @"not recorded\n");
    NSError *error;
    CHECK(![git switchTo:main error:&error] && error.code == MGGitWouldOverwrite);
    EQUAL(error.gitFiles, @[@"a.txt"]);
    CHECK(!error.gitDetails);
    EQUAL(Read(@"git/branches/a.txt"), @"not recorded\n");
    Commit(git, @"Again", Changes(git));
    CHECK([git switchTo:main error:nil] && [StatusOf(git).branch isEqualToString:@"main"] && ![git createBranch:@"fix/ą" at:nil error:nil]);
    // In the middle of a merge.
    Write(@"git/branches/a.txt", @"third\n");
    Commit(git, @"Third", Changes(git));
    CHECK(([MGProcess run:gitScript arguments:@[@"merge", @"-q", @"fix/ą"] folder:P(@"git/branches") input:nil].status));
    EQUAL(Listed(Changes(git)), @"! a.txt");
    CHECK(git.place.unfinished == MGUnfinishedMerge && WHY([git commit:Changes(git) message:@"x" error:&error]) == MGGitUnfinished && WHY([git switchTo:main error:&error]) == MGGitUnfinished);

    // Newer versions can keep branches in a way that only Git reads.
    MGGitProgram *program = git.program;
    if (program.major * 1000 + program.minor < 2045) return;
    MakeFolder(@"git/tables");
    Sh(@"git/tables", @"init -q -b main --ref-format=reftable");
    Author(@"git/tables");
    Sh(@"git/tables", @"remote add origin https://github.com/a/b");
    git = Open(@"git/tables");
    EQUAL(Head(git.place), @"unknown");
    Write(@"git/tables/a.txt", @"x");
    Commit(git, @"First", Changes(git));
    NSString *branch;
    CHECK([git createBranch:@"fix" at:nil error:nil] && [StatusOf(git).branch isEqualToString:@"fix"] && [git target:NULL branch:&branch isNew:NULL] && [branch isEqualToString:@"fix"] && [git branches:nil].count == 2);
}

/// The side of a merge that was not taken belongs to the history of a folder too.
static void TestSideThatGaveWay(void) {
    MGGit *git = Repository(@"git/gave-way");
    void (^step)(NSString *, NSString *) = ^(NSString *text, NSString *subject) {
        Write(@"git/gave-way/texts/a.txt", text);
        Sh(@"git/gave-way", @"add -A");
        Sh(@"git/gave-way", [@"commit -qm " stringByAppendingString:subject]);
    };
    MakeFolder(@"git/gave-way/texts");
    step(@"1\n", @"Start");
    Sh(@"git/gave-way", @"switch -qc side");
    step(@"2\n", @"Side");
    Sh(@"git/gave-way", @"switch -q -");
    step(@"3\n", @"Mine");
    Sh(@"git/gave-way", @"merge -q -s ours side -m Together");
    NSSet *there = [NSSet setWithArray:[Past(git, @"texts", NO) valueForKey:@"subject"]];
    NSSet *all = [NSSet setWithArray:@[@"Start", @"Side", @"Mine"]];
    CHECK([all isSubsetOfSet:there], @"%@", there);
}

/// The graph, the search, and two versions next to each other.
static void TestGitPast(void) {
    TestSideThatGaveWay();
    MGGit *git = Repository(@"git/past");
    NSString *f = @"git/past";
    MGGitLog *log;
    NSError *error;
    CHECK([Past(git, @"", NO) count] == 1);
    Write(@"git/past/żółw.txt", @"raz\ndwa\ntrzy\ncztery\npięć\nsześć\nsiedem\nosiem\ndziewięć\nbez końca");
    [Bytes(@"\0bin") writeToFile:P(@"git/past/obraz.bin") atomically:NO];
    Commit(git, @"Second [x] (y)", Changes(git));
    NSString *second = Past(git, @"", NO)[0].identifier;
    CHECK([git createTag:@"v1" at:second message:@"" error:nil] && [git createTag:@"v2" at:second message:@"Zażółć\nnotes" error:nil] && ![git createTag:@"v2" at:second message:@"" error:&error]);
    for (NSString *name in @[@"", @"-d", @"a b", @"a..b"]) CHECK(![git isTagName:name] && ![git createTag:name at:second message:nil error:nil], @"%@", name);
    CHECK([git createBranch:@"side" at:Past(git, @"", NO)[1].identifier error:nil] && [Listed(Changes(git)) isEqualToString:@""] && !THERE(@"git/past/obraz.bin"));
    Write(@"git/past/b.txt", @"side\n");
    Commit(git, @"On the side", Changes(git));
    CHECK([git createBranch:@"third" at:second error:nil]);
    Write(@"git/past/c.txt", @"needle.*\n");
    Commit(git, @"Third", Changes(git));
    Sh(f, @"switch -q main");
    Sh(f, @"-c user.name=Ola -c user.email=ola@example.org merge -q --no-edit side third");
    Write(@"git/past/a.txt", @"one\n");
    Sh(f, @"stash -q");

    // The stash is nobody's history, and the lanes come out as in the shared cases.
    NSArray<MGGitCommit *> *all = Read1(git, @"", NO, ^(MGGitLog *l) { l.hasChanges = YES; }, &log);
    CHECK(all.count == 6 && !all[0].identifier.length && all[1].parents.count == 2 && log.hasGraph, @"%@", [all valueForKey:@"subject"]);
    const MGGitLane *lanes;
    MGGitRowLanes row = [log row:0 lanes:&lanes];
    CHECK(row.count == 1 && !row.column && !row.color && lanes[0].way == MGGitOut);
    row = [log row:1 lanes:&lanes];
    CHECK(row.count == 3 && lanes[0].way == MGGitIn && lanes[2].column == 1);
    CHECK([log row:99 lanes:&lanes].count == 0);
    EQUAL([FindIn(log, @"side", MGGitSearchWords) firstObject], all[1].subject);
    CHECK(FindIn(log, @"SECOND [X] (y)", MGGitSearchWords).count == 1 && FindIn(log, @"ola", MGGitSearchWords).count == 1 && !FindIn(log, @"nothing", MGGitSearchWords).count);
    EQUAL(FindIn(log, @"NEEDLE.*", MGGitSearchChanges), @[@"Third"]);
    CHECK(!FindIn(log, @"needleX", MGGitSearchChanges).count);
    for (NSString *name in @[@"v2", @"v1", [second substringToIndex:8]]) EQUAL(FindIn(log, name, MGGitSearchName), @[@"Second [x] (y)"]);
    CHECK(!FindIn(log, @"--all", MGGitSearchName).count && !FindIn(log, @"nope", MGGitSearchName).count);
    CHECK(Read1(git, @"", NO, ^(MGGitLog *l) { l.from = @"refs/heads/third"; }, NULL).count == 3);
    CHECK(Read1(git, @"", NO, ^(MGGitLog *l) { l.mail = @"OLA@example.org"; }, &log).count == 1 && !log.hasGraph);
    CHECK(FindIn(log, @"side", MGGitSearchWords).count == 1);
    CHECK(Past(git, @"żółw.txt", YES).count == 1);

    // Two versions, in both directions.
    NSString *(^between)(NSString *, NSString *) = ^(NSString *a, NSString *b) {
        NSMutableArray *list = [NSMutableArray array];
        NSArray *files = [git changesFrom:a to:b paths:nil error:nil];
        CHECK(files);
        for (MGGitChange *c in files) [list addObject:[NSString stringWithFormat:@"%@ %@ %ld %ld", MGSignLetter(c.sign), c.path, (long)c.added, (long)c.removed]];
        return [list componentsJoinedByString:@", "];
    };
    EQUAL(between(second, @"refs/heads/third"), @"N c.txt 1 0");
    EQUAL(between(@"refs/heads/third", second), @"D c.txt 0 1");
    EQUAL(between(@"refs/heads/side", @"refs/tags/v2"), @"D b.txt 0 1, N obraz.bin -1 -1, N żółw.txt 10 0");
    rename(P(@"git/past/żółw.txt").UTF8String, P(@"git/past/żaba.txt").UTF8String);
    Sh(f, @"add -A");
    Write(@"git/past/a.txt", @"one\n  two\nthree\n");
    Write(@"git/past/new", @"x\ny\n");
    EQUAL(between(@"HEAD", nil), @"M a.txt 1 1, N new -1 -1, R żaba.txt 0 0");
    EQUAL(between(nil, @"HEAD"), @"M a.txt 1 1, D new -1 -1, R żółw.txt 0 0");
    NSArray<MGGitChange *> *files = [git changesFrom:@"HEAD" to:nil paths:nil error:nil];
    MGGitDiff *diff = [git diff:files[0] from:@"HEAD" to:nil whole:YES ignoreSpaces:NO error:nil];
    CHECK(diff.lines.count == 4 && [diff partnerOf:1] == 2 && [diff partnerOf:2] == 1 && [diff partnerOf:0] == NSNotFound);
    CHECK([git diff:files[0] from:@"HEAD" to:nil whole:YES ignoreSpaces:YES error:nil].lines.count == 0);
    diff = [git diff:[git changesFrom:nil to:@"HEAD" paths:nil error:nil][1] from:nil to:@"HEAD" whole:NO ignoreSpaces:NO error:nil];
    CHECK(diff.lines.count == 2 && diff.lines[0].kind == MGLineRemoved && diff.lines[1].old == 2);
    EQUAL(([[git changesFrom:@"HEAD" to:nil paths:@[@"new"] error:nil] valueForKey:@"path"]), @[@"new"]);
    diff = [git diff:[git changesFrom:@"refs/heads/side" to:@"v2" paths:@[@"obraz.bin"] error:nil][0] from:@"refs/heads/side" to:@"v2" whole:YES ignoreSpaces:NO error:nil];
    CHECK(diff.isBinary && diff.sizeAfter == 4 && !diff.sizeBefore);
    CHECK([git content:@"obraz.bin" in:@"v2" most:100].length == 4 && ![git content:@"obraz.bin" in:@"v2" most:3] && ![git content:@"obraz.bin" in:@"refs/heads/side" most:100] && [git content:@"new" in:nil most:4].length == 4);
    CHECK([git save:@"żółw.txt" in:@"v2" to:P(@"git/copy.txt") error:nil] && [Read(@"git/copy.txt") hasSuffix:@"bez końca"]);
    CHECK(![git save:@"nothing" in:@"v2" to:P(@"git/none.txt") error:&error] && !THERE(@"git/none.txt") && ![git save:@"a.txt" in:@"v2" to:P(@"git/no folder/x") error:&error]);
    CHECK([git savePatch:second to:P(@"git/second.patch") error:nil] && [Read(@"git/second.patch") hasPrefix:@"From "] && [Read(@"git/second.patch") containsString:@"+raz"]);
    NSInteger before, after;
    CHECK([git count:&before :&after from:@"refs/heads/side" to:@"refs/heads/third"] && before == 1 && after == 2);
    EQUAL([git commonOf:@"refs/heads/side" and:@"refs/heads/third" error:nil], all.lastObject.identifier);

    // A repository that names programs for comparing: none of them may run, not even after the user agreed.
    Write(@"git/past/.gitattributes", @"* diff=evil\n");
    Sh(f, @"add .");
    Sh(f, @"commit -qm Evil");
    Sh(f, [NSString stringWithFormat:@"config diff.evil.textconv %@", P(@"evil")]);
    Program(@"evil", @"cat \"$1\"");
    HasRun();
    CHECK(![git changesFrom:second to:nil paths:nil error:&error] && error.gitFound.count);
    [git trust:error.gitFound];
    Read1(git, @"", NO, nil, &log);
    CHECK(FindIn(log, @"needle", MGGitSearchChanges).count == 1);
    for (MGGitChange *c in [git changesFrom:second to:nil paths:nil error:nil]) [git diff:c from:second to:nil whole:YES ignoreSpaces:NO error:nil];
    CHECK([git savePatch:@"HEAD" to:P(@"git/evil.patch") error:nil]);
    CHECK(!HasRun());

    // Two beginnings, and nothing in common.
    Sh(f, @"switch -q --orphan alone");
    Write(@"git/past/z", @"z");
    Sh(f, @"add z");
    Sh(f, @"commit -qm Alone");
    CHECK(![git commonOf:@"alone" and:@"main" error:&error] && Past(git, @"", NO).count == 7);

    // Commits of a server, and the branch that others are compared with.
    CHECK(![git isSent:second]);
    Sh(f, @"config --remove-section diff.evil");
    Sh(@"git", @"init -q --bare past.git");
    Sh(f, @"remote add origin ../past.git");
    Sh(f, @"push -q origin third main:trunk");
    git = Open(@"git/past");
    CHECK([git isSent:second] && ![git isSent:@"alone"]);
    EQUAL([git mainOf:[git references:nil]].name, @"main");
    Sh(f, @"symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/trunk");
    EQUAL([git mainOf:[git references:nil]].reference, @"refs/remotes/origin/trunk");
    Sh(f, @"symbolic-ref -d refs/remotes/origin/HEAD");
    Sh(f, @"branch -m main old");
    CHECK(![git mainOf:[git references:nil]]);

    // Git waits as long as nobody looks further, and stops when nobody looks at all.
    MGGit *many = Repository(@"git/many");
    NSMutableString *import = [NSMutableString stringWithString:@"reset refs/heads/main\n"];
    for (int i = 1; i <= 9000; i++) [import appendFormat:@"commit refs/heads/main\nauthor A <a@b> %d +0000\ncommitter A <a@b> %d +0000\ndata 40\n%040d\n\n", i, i, i];
    [MGProcess run:gitScript arguments:@[@"fast-import", @"--quiet", @"--force"] folder:P(@"git/many") input:Bytes(import)];
    log = [[MGGitLog alloc] initWithGit:many];
    __block int calls = 0;
    log.changed = ^{ calls++; };
    [log read:100];
    void (^wait)(double) = ^(double seconds) { [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; };
    for (int i = 0; i < 200 && !log.commits.count; i++) wait(0.01);
    wait(0.2);
    NSUInteger first = log.commits.count;
    CHECK(first >= 100 && first < 3000 && !log.isDone, @"%lu", first);
    [log read:first + 1];
    for (int i = 0; i < 200 && log.commits.count == first; i++) wait(0.01);
    CHECK(log.commits.count > first && !log.isDone);
    [log stop];
    int were = calls;
    wait(0.2);
    CHECK(calls == were);
    NSArray<MGGitCommit *> *whole = Past(many, @"", NO);
    EQUAL(([NSString stringWithFormat:@"%lu", whole.count]), Sh(@"git/many", @"rev-list --count --branches --remotes --tags HEAD"));
    CHECK([NSSet setWithArray:[whole valueForKey:@"identifier"]].count == whole.count);
}

static void TestGitServer(void) {
    MGGit *one = Repository(@"git/one");
    __block int last = 0;
    MGGitProgress count = ^(MGGitStep step, int percent) { last = MAX(last, percent); };
    CHECK(WHY([one push:nil progress:nil error:&error]) == MGGitNoServer && WHY([one fetch:nil progress:nil error:&error]) == MGGitNoServer);
    Sh(@"git", @"init -q --bare server.git");
    Sh(@"git/server.git", @"symbolic-ref HEAD refs/heads/main");
    Sh(@"git/one", @"remote add origin ../server.git");
    BOOL isNew = NO;
    CHECK([one target:NULL branch:NULL isNew:&isNew] && isNew && WHY([one pull:nil progress:nil error:&error]) == MGGitNoServer);
    CHECK([one push:nil progress:count error:nil] == MGGitSentDone && last == 100);
    CHECK([one push:nil progress:nil error:nil] == MGGitSentNothing);
    CHECK([StatusOf(one).upstream isEqualToString:@"origin/main"] && !StatusOf(one).ahead && !StatusOf(one).behind);

    Sh(@"git", @"clone -q server.git two");
    Author(@"git/two");
    MGGit *two = Open(@"git/two");
    Write(@"git/two/b.txt", @"b");
    Commit(two, @"From the other", Changes(two));
    CHECK([two push:nil progress:nil error:nil] == MGGitSentDone);
    // Both have something new: nothing is overwritten on either side.
    Write(@"git/one/a.txt", @"mine\n");
    Commit(one, @"Mine", Changes(one));
    CHECK(WHY([one push:nil progress:nil error:&error]) == MGGitBehind && WHY([one pull:nil progress:nil error:&error]) == MGGitBothSides);
    CHECK(StatusOf(one).ahead == 1 && StatusOf(one).behind == 1 && one.place.lastFetch && ![MGFileOps exists:P(@"git/one/b.txt")]);
    Sh(@"git/one", @"merge -q --no-edit origin/main");
    CHECK([one push:nil progress:nil error:nil] == MGGitSentDone);
    // Getting refuses to overwrite a changed file.
    Write(@"git/two/a.txt", @"not recorded\n");
    NSError *error;
    CHECK(![two pull:nil progress:nil error:&error] && [error.gitFiles isEqual:@[@"a.txt"]], @"%@", error);
    Sh(@"git/two", @"checkout -q a.txt");
    CHECK([two pull:nil progress:nil error:nil]);
    EQUAL(Read(@"git/two/a.txt"), @"mine\n");
    MGGitCommit *merge = Past(two, @"", NO)[0];
    CHECK(merge.parents.count == 2 && [two filesOf:merge error:nil].count == 1);

    // A branch that is only on the server, then gone from it.
    CHECK([one createBranch:@"extra" at:nil error:nil] && [one push:nil progress:nil error:nil] == MGGitSentDone && [two fetch:nil progress:nil error:nil]);
    MGGitBranch *extra = nil;
    for (MGGitBranch *b in [two branches:nil]) if ([b.name isEqualToString:@"extra"]) extra = b;
    CHECK([extra.remote isEqualToString:@"origin"] && [two switchTo:extra error:nil] && [StatusOf(two).upstream isEqualToString:@"origin/extra"]);
    Sh(@"git/one", @"push -q origin :extra");
    Sh(@"git/two", @"fetch -q --prune");
    CHECK(StatusOf(two).ahead == -1);
    for (MGGitBranch *b in [two branches:nil]) if ([b.name isEqualToString:@"extra"]) CHECK(b.isGone);

    HasRun();
    // The folder that stands in for a server can bring programs too.
    Program(@"git/server.git/hooks/pre-receive", @"echo not today >&2; exit 1");
    CHECK(![one push:nil progress:nil error:&error]);
    EQUAL(What(error), @[@"pre-receive"]);
    CHECK(!HasRun());
    [one trust:error.gitFound];
    CHECK( ![one push:nil progress:nil error:&error] && error.code == MGGitRefused && [error.gitDetails containsString:@"not today"], @"%@", error);
    Sh(@"git/one", @"remote set-url origin ../nowhere.git");
    CHECK(WHY([one fetch:nil progress:nil error:&error]) == MGGitGone);
    // Not to sign is no reason for a question; to sign, and a word of one's own for a command, is.
    for (NSArray<NSString *> *setting in @[@[@"commit.gpgsign", @"false", @"0"], @[@"tag.gpgSign", @"off", @"0"], @[@"commit.gpgsign", @"true", @"1"], @[@"alias.st", @"status", @"1"]]) {
        MGGit *signs = Repository(@"git/signs");
        RunGit(@"git/signs", @[@"config", setting[0], setting[1]]);
        signs = Open(@"git/signs");
        CHECK(signs.place.unusual.count == (NSUInteger)setting[2].integerValue, @"%@ = %@", setting[0], setting[1]);
        [NSFileManager.defaultManager removeItemAtPath:P(@"git/signs") error:nil];
    }
    HasRun();

    // Links lead to what the server has.
    MGGit *git = Repository(@"git/links");
    BOOL sent = YES;
    CHECK(![git linkTo:@"a.txt" folder:NO sent:&sent error:nil]);
    Sh(@"git/links", @"remote add origin git@github.com:Owner/project.git");
    EQUAL([git linkTo:@"a b" folder:NO sent:&sent error:nil], @"https://github.com/Owner/project/blob/main/a%20b");
    CHECK(!sent);
    Sh(@"git/links", @"update-ref refs/remotes/origin/main HEAD");
    EQUAL([git linkTo:@"a.txt" folder:NO sent:&sent error:nil], ([NSString stringWithFormat:@"https://github.com/Owner/project/blob/%@/a.txt", Sh(@"git/links", @"rev-parse HEAD")]));
    CHECK(sent);
}

static void TestGitStop(void) {
    MGGit *git = Repository(@"git/stop");
    Sh(@"git", @"init -q --bare stop.git");
    Sh(@"git/stop", @"remote add origin ../stop.git");
    Program(@"git/stop/.git/hooks/pre-push", @"exec sleep 30");
    NSError *error;
    [git check:YES error:&error];
    [git trust:error.gitFound];
    NSDate *start = NSDate.date;
    CHECK(WHY([git push:^{ return (BOOL)(-start.timeIntervalSinceNow > 0.4); } progress:nil error:&error]) == MGGitCancelled);
    CHECK(-start.timeIntervalSinceNow < 4 && HasRun(), @"%.1f s", -start.timeIntervalSinceNow);
    CHECK(WHY([git fetch:^{ return YES; } progress:nil error:&error]) == MGGitCancelled);
    // Something that a hook leaves behind does not hold the program.
    Program(@"git/stop/.git/hooks/pre-push", @"sleep 7 &");
    [git check:YES error:&error];
    [git trust:error.gitFound];
    start = NSDate.date;
    CHECK([git push:nil progress:nil error:nil] == MGGitSentDone && -start.timeIntervalSinceNow < 5, @"%.1f s", -start.timeIntervalSinceNow);
    HasRun();
    CHECK(![MGGitProgram at:@"/nonexistent/git"] && ![MGGitProgram at:@"/usr/bin/true"]);
    // Nothing of this may leave open files behind, or a day of work would end without any.
    int before = 0, after = 0;
    for (int fd = 0; fd < 512; fd++) before += fcntl(fd, F_GETFD) != -1;
    for (int i = 0; i < 20; i++) StatusOf(git);
    for (int fd = 0; fd < 512; fd++) after += fcntl(fd, F_GETFD) != -1;
    CHECK(before == after, @"%d, %d", before, after);
}

#include "GitDaily.inc"
#include "GitJoin.inc"
#include "GitTyped.inc"

static void TestGit(void) {
    gitScript = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"Tests/git-alone.sh"];
    TestGitCases();
    if (![MGGitProgram at:gitScript]) { printf("skipped: work with repositories needs Git\n"); return; }
    TestGitPlaces(); TestGitTrust(); TestGitHooks(); TestGitNames(); TestGitCommit(); TestGitDiff(); TestGitRestore(); TestGitBranches(); TestGitManyInTheWay(); TestGitPast(); TestGitServer(); TestGitStop();
    TestGitJoin();
    TestGitTyped();
    TestGitDaily();
}
