// Tests of the Git core: the cases that all three systems share, then work with real repositories, all made here.
#import "MGGitParts.h"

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
    return a.kind == MGServerNone ? @"none" : [@{ @(MGServerGitHub): @"github:", @(MGServerOther): @"server:", @(MGServerFolder): @"folder:" }[@(a.kind)] stringByAppendingString:a.name];
}
static NSString *ReasonName(MGGitReason reason) {
    return @{ @(MGGitNotOwner): @"not owner", @(MGGitBusy): @"busy", @(MGGitLogin): @"login", @(MGGitServerKey): @"server key", @(MGGitUnreachable): @"unreachable",
              @(MGGitBehind): @"behind", @(MGGitBothSides): @"both sides", @(MGGitRefused): @"refused", @(MGGitNoAuthor): @"no author", @(MGGitNoServer): @"no server",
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
        for (MGGitLine *l in diff.lines) [lines addObject:@[@[@"same", @"added", @"removed", @"gap"][l.kind], l.old ? @(l.old) : NSNull.null, l.new ? @(l.new) : NSNull.null, l.text]];
        MATCH(lines, c[@"lines"], c[@"what"]);
        CHECK(diff.isBinary == [c[@"binary"] boolValue]);
    }
    for (NSDictionary *c in Cases(@"log")) {
        NSMutableArray *all = [NSMutableArray array];
        for (MGGitCommit *m in [MGGitCommit parse:Bytes(c[@"output"])]) [all addObject:@{ @"id": m.identifier, @"parents": m.parents, @"author": m.author, @"time": @(m.time), @"subject": m.subject }];
        MATCH(all, c[@"commits"], @"log");
    }
    for (NSDictionary *c in Cases(@"files")) MATCH(Described([MGGitCommit parseFiles:Bytes(c[@"output"])]), c[@"changes"], @"files");
    for (NSDictionary *c in Cases(@"branches")) {
        NSMutableArray *all = [NSMutableArray array];
        for (MGGitBranch *b in [MGGitBranch parse:c[@"output"] remotes:c[@"remotes"]])
            [all addObject:@{ @"name": b.name, @"remote": b.remote ?: NSNull.null, @"current": @(b.isCurrent), @"upstream": b.upstream ?: NSNull.null, @"gone": @(b.isGone), @"time": @(b.time) }];
        MATCH(all, c[@"branches"], @"branches");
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
        CHECK(FOUND([git status:@"" error:&error]).count == 1 && FOUND([git log:@"" file:NO skip:0 error:&error]).count == 1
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
    CHECK(FOUND([git createBranch:@"x" error:&error]).count == 3);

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
        EQUAL([[git diff:c error:nil].lines valueForKey:@"kind"], (@[@(MGGitRemoved), @(MGGitAdded)]));
        CHECK([git log:c.path file:YES skip:0 error:nil].count == 1, @"%@", c);
        CHECK([git log:[git.place relative:P(at(c.path))] file:YES skip:0 error:nil].count == 1, @"%@", c);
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
    NSArray<MGGitCommit *> *log = [git log:@"" file:NO skip:0 error:nil];
    CHECK(log.count == 3 && [log[0].subject isEqualToString:@"# Zażółć"] && [log[0].author isEqualToString:@"Żaneta Test"]);
    EQUAL([git messageOf:log[0] error:nil], @"# Zażółć\n\n-- text");
    NSArray<MGGitChange *> *files = [git filesOf:log[0] error:nil];
    EQUAL(Listed(files), @"M a.txt, D gone, R new name, N new/deep/b.txt");
    NSMutableArray *added = [NSMutableArray array];
    for (MGGitLine *l in [git diff:files[0] in:log[0] error:nil].lines) if (l.kind == MGGitAdded) [added addObject:l.text];
    EQUAL(added, @[@"TWO"]);
    // The first commit has nothing before it, and a file keeps its past under a new name.
    CHECK([git filesOf:log[2] error:nil][0].sign == MGSignNew);
    EQUAL([[git log:@"" file:NO skip:2 error:nil] valueForKey:@"identifier"], @[log[2].identifier]);
    CHECK([git log:@"new name" file:YES skip:0 error:nil].count == 2 && [git log:@"new name" file:YES skip:1 error:nil].count == 1
          && [git log:@"new name" file:YES skip:9 error:nil].count == 0 && [git log:@"new" file:NO skip:0 error:nil].count == 1);
    CHECK(![git commit:@[] message:@"x" error:nil] && ![git commit:all() message:@"  \n" error:nil]);

    // An author is needed.
    MakeFolder(@"git/author");
    Sh(@"git/author", @"init -q");
    git = Open(@"git/author");
    Write(@"git/author/a", @"x");
    NSArray *none = [git log:@"" file:NO skip:0 error:nil];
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
    MGGitCommit *image = [git log:@"image" file:YES skip:0 error:nil][0];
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
    CHECK([git createBranch:@"other" error:nil]);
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
    for (NSString *name in @[@"", @"a b", @"-x", @"a..b", @"@{-1}", @"x.lock"]) CHECK(![git isBranchName:name] && ![git createBranch:name error:nil], @"%@", name);
    CHECK([git createBranch:@"fix/ą" error:nil]);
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
    CHECK([git switchTo:main error:nil] && [StatusOf(git).branch isEqualToString:@"main"] && ![git createBranch:@"fix/ą" error:nil]);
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
    CHECK([git createBranch:@"fix" error:nil] && [StatusOf(git).branch isEqualToString:@"fix"] && [git target:NULL branch:&branch isNew:NULL] && [branch isEqualToString:@"fix"] && [git branches:nil].count == 2);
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
    MGGitCommit *merge = [two log:@"" file:NO skip:0 error:nil][0];
    CHECK(merge.parents.count == 2 && [two filesOf:merge error:nil].count == 1);

    // A branch that is only on the server, then gone from it.
    CHECK([one createBranch:@"extra" error:nil] && [one push:nil progress:nil error:nil] == MGGitSentDone && [two fetch:nil progress:nil error:nil]);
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
    CHECK(WHY([one fetch:nil progress:nil error:&error]) == MGGitNoServer);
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

static void TestGit(void) {
    gitScript = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"Tests/git-alone.sh"];
    TestGitCases();
    if (![MGGitProgram at:gitScript]) { printf("skipped: work with repositories needs Git\n"); return; }
    TestGitPlaces(); TestGitTrust(); TestGitHooks(); TestGitNames(); TestGitCommit(); TestGitDiff(); TestGitRestore(); TestGitBranches(); TestGitManyInTheWay(); TestGitServer(); TestGitStop();
}
