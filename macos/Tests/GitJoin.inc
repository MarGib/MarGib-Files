// Tests of what brings two histories together: conflicts, merging, moving, order, removing. Included by Git.inc.
#import "MGGitConflict.h"
#import "MGGitJoin.h"

/// Two branches that have a conflict in a text, in a deleted file, in a file that is no text and in one that both have added.
static MGGit *TwoBranches(NSString *f) {
    MGGit *git = Repository(f);
    NSString *(^p)(NSString *) = ^(NSString *name) { return [NSString stringWithFormat:@"%@/%@", f, name]; };
    void (^record)(NSString *) = ^(NSString *words) { RunGit(f, @[@"add", @"-A"]); RunGit(f, @[@"commit", @"-qm", words]); };
    Write(p(@"both.txt"), @"1\n");
    Write(p(@"gone.txt"), @"text\nto\nstay\n");
    [[NSData dataWithBytes:"\0 first" length:7] writeToFile:P(p(@"ż ó.bin")) atomically:NO];
    record(@"Second");
    RunGit(f, @[@"switch", @"-qc", @"zdjęcia"]);
    Write(p(@"a.txt"), @"one\nTHEIRS\nthree\n");
    Write(p(@"gone.txt"), @"text\nto\nchange\n");
    [[NSData dataWithBytes:"\0 theirs" length:8] writeToFile:P(p(@"ż ó.bin")) atomically:NO];
    Write(p(@"new.txt"), @"same\ntheirs\n");
    Write(p(@"fits.txt"), @"fits\n");
    record(@"On the other branch");
    RunGit(f, @[@"switch", @"-q", @"main"]);
    Write(p(@"a.txt"), @"one\nMINE\nthree\n");
    RunGit(f, @[@"rm", @"-q", @"gone.txt"]);
    [[NSData dataWithBytes:"\0 mine" length:6] writeToFile:P(p(@"ż ó.bin")) atomically:NO];
    Write(p(@"new.txt"), @"same\nmine\n");
    record(@"On main");
    return git;
}
static MGGitClash *ClashOf(MGGit *git, NSString *name) {
    for (MGGitClash *c in [git clashes:nil]) if ([c.path.precomposedStringWithCanonicalMapping isEqualToString:name]) return c;
    CHECK(NO, @"no conflict in %@", name);
    return nil;
}
static MGGitMerged *TextOf(MGGit *git, NSString *name) { NSError *e; MGGitMerged *m = [git merged:ClashOf(git, name) error:&e]; CHECK(m != nil, @"%@ %@", name, e); return m; }
static void SolveAll(MGGit *git, MGGitWhose side) { NSError *e; for (MGGitClash *c in [git clashes:nil]) CHECK([git take:side of:c error:&e], @"%@ %@", c.path, e.gitDetails); }
static MGGitBranch *BranchOf(MGGit *git, NSString *name) { for (MGGitBranch *b in [git references:nil]) if (b.kind == MGGitHere && [b.name isEqualToString:name]) return b; return nil; }
static MGGitCommit *CommitOf(MGGit *git, NSString *what, NSString *subject) {
    for (MGGitCommit *c in [git log:@[what, @"--"] error:nil]) if ([c.subject isEqualToString:subject]) return c;
    CHECK(NO, @"no commit %@", subject);
    return nil;
}
static NSString *Pieces3(MGGitMerged *merged) {
    NSMutableArray *all = [NSMutableArray array];
    for (MGGitPiece *p in merged.pieces) [all addObject:p.same ? [@"=" stringByAppendingString:p.same] : [NSString stringWithFormat:@"<%@|%@|%@>", p.mine, p.base, p.other]];
    return [all componentsJoinedByString:@""];
}

static void TestGitSides(void) {
    for (int aside = 0; aside < 2; aside++) for (NSString *what in @[@"merge", @"rebase", @"pick"]) {
        NSString *f = [NSString stringWithFormat:@"git/%@%d", what, aside];
        MGGit *git = TwoBranches(f);
        if (aside) {
            Write([f stringByAppendingString:@"/both.txt"], @"not recorded\n");
            Write([f stringByAppendingString:@"/unknown.txt"], @"new\n");
        }
        CHECK(git.isClean == !aside);
        NSString *before = Everything(f);
        MGGitCommit *commit = CommitOf(git, @"zdjęcia", @"On the other branch");
        CHECK([git preview:@"refs/heads/zdjęcia"].count == 4, @"%@", [git preview:@"refs/heads/zdjęcia"]);
        MGGitJoined (^run)(NSError **) = ^(NSError **e) {
            return [what isEqual:@"merge"] ? [git merge:@"zdjęcia" aside:aside error:e] : [what isEqual:@"rebase"] ? [git rebase:@"zdjęcia" onto:@"refs/heads/zdjęcia" aside:aside error:e] : [git pick:@[commit] aside:aside error:e];
        };
        NSError *error;
        CHECK(run(&error) == MGGitJoinedStopped && error.code == MGGitConflicted, @"%@ %@ %@", f, error, error.gitDetails);
        MGGitStanding *now = [git standing:nil];
        EQUAL(now.mine, @"main");
        EQUAL(now.other, [what isEqual:@"pick"] ? @"On the other branch" : @"zdjęcia");
        CHECK(now.isOwn && !now.isForeign && now.turn == [what isEqual:@"rebase"] && now.turns == [what isEqual:@"rebase"]);
        EQUAL(Pieces3(TextOf(git, @"a.txt")), @"=one\n<MINE\n|two\n|THEIRS\n>=three\n");
        EQUAL(Pieces3(TextOf(git, @"new.txt")), @"=same\n<mine\n||theirs\n>");
        MGGitClash *gone = ClashOf(git, @"gone.txt"), *binary = ClashOf(git, @"ż ó.bin");
        CHECK(![gone has:MGGitMine] && [gone has:MGGitOther] && ![git merged:gone error:nil] && ![git merged:binary error:nil]);
        CHECK([[git contentsOf:binary side:MGGitMine error:nil] isEqual:[NSData dataWithBytes:"\0 mine" length:6]]);

        // All the way back
        CHECK([git abort:&error] == MGGitJoinedWhole, @"%@", error.gitDetails);
        EQUAL(Everything(f), before);
        CHECK(![git lastPoint:NULL error:nil] && ![git standing:nil]);

        // And to the end
        CHECK(run(nil) == MGGitJoinedStopped && [git finish:nil] == MGGitJoinedStopped);
        SolveAll(git, MGGitMine);
        CHECK(!Read([f stringByAppendingString:@"/gone.txt"]));
        error = nil;
        CHECK([git finish:&error] == MGGitJoinedWhole, @"%@ %@ %@", f, error, error.gitDetails);
        EQUAL(Read([f stringByAppendingString:@"/a.txt"]), @"one\nMINE\nthree\n");
        EQUAL(Read([f stringByAppendingString:@"/fits.txt"]), @"fits\n");
        EQUAL(Listed(Changes(git)), aside ? @"M both.txt, N unknown.txt" : @"");
        CHECK(![git shelved:nil].count && ![git standing:nil]);
        if ([what isEqual:@"merge"]) EQUAL(RunGit(f, @[@"log", @"-1", @"--format=%s"]).precomposedStringWithCanonicalMapping, @"Merge branch 'zdjęcia'");
        LastPoint(git, MGGitWayFree);
        UndoLast(git);
        EQUAL(RunGit(f, @[@"log", @"-1", @"--format=%s"]), @"On main");
    }
}

static void TestGitSolve(void) {
    NSString *f = @"git/solve";
    MGGit *git = TwoBranches(f);
    NSError *error;
    CHECK([git merge:@"zdjęcia" aside:NO error:nil] == MGGitJoinedStopped);
    MGGitClash *file = ClashOf(git, @"a.txt");
    MGGitMerged *merged = [git merged:file error:nil];
    chmod(P(@"git/solve/a.txt").UTF8String, 0755);
    // Somebody has saved it in the meantime, and has solved it there.
    usleep(20000);
    Write(@"git/solve/a.txt", @"by hand\n");
    CHECK(![git solve:file merged:merged text:@"x\n" error:&error] && error.code == MGGitMeanwhile);
    merged = [git merged:file error:nil];
    EQUAL(Pieces3(merged), @"=by hand\n");
    struct stat st;
    stat(P(@"git/solve/a.txt").UTF8String, &st);
    CHECK([git solve:file merged:merged text:@"one\nBOTH ż\n" error:&error], @"%@", error);
    mode_t mode = st.st_mode;
    stat(P(@"git/solve/a.txt").UTF8String, &st);
    CHECK(st.st_mode == mode);
    EQUAL(Read(@"git/solve/a.txt"), @"one\nBOTH ż\n");
    CHECK([git clashes:nil].count == 3);
    SolveAll(git, MGGitOther);
    CHECK([[NSData dataWithContentsOfFile:P(@"git/solve/ż ó.bin")] isEqual:[NSData dataWithBytes:"\0 theirs" length:8]] && Read(@"git/solve/gone.txt"));
    CHECK([git finish:nil] == MGGitJoinedWhole && !Changes(git).count);

    // Ends of lines and own marks stay.
    f = @"git/ends";
    git = Repository(f);
    NSString *line = [@"" stringByPaddingToLength:40 withString:@"=" startingAtIndex:0];
    void (^write)(NSString *) = ^(NSString *middle) { Write(@"git/ends/a.txt", [NSString stringWithFormat:@"\uFEFF<<<<<<< not a mark\r\n%@\r\n%@\r\nend", line, middle]); RunGit(f, @[@"commit", @"-qam", middle]); };
    write(@"first");
    Sh(f, @"switch -qc other");
    write(@"other");
    Sh(f, @"switch -q main");
    write(@"mine");
    CHECK([git merge:@"other" aside:NO error:nil] == MGGitJoinedStopped);
    file = ClashOf(git, @"a.txt");
    merged = [git merged:file error:nil];
    NSString *start = [NSString stringWithFormat:@"<<<<<<< not a mark\n%@\n", line];
    EQUAL(Pieces3(merged), ([NSString stringWithFormat:@"=%@<mine\n|first\n|other\n>=end", start]));
    CHECK(merged.pieces.count == 3 && [merged.pieces[1].both isEqualToString:@"mine\nother\n"]);
    CHECK([git solve:file merged:merged text:[start stringByAppendingString:@"mine\nother\nend"] error:nil]);
    NSData *now = [NSData dataWithContentsOfFile:P(@"git/ends/a.txt")];
    CHECK(([now isEqual:[[NSString stringWithFormat:@"\uFEFF<<<<<<< not a mark\r\n%@\r\nmine\r\nother\r\nend", line] dataUsingEncoding:NSUTF8StringEncoding]]));
    CHECK([git finish:nil] == MGGitJoinedWhole);
    // The last line without an end
    for (NSString *side in @[@"other", @"main"]) { RunGit(f, @[@"switch", @"-q", side]); Write(@"git/ends/last.txt", side); RunGit(f, @[@"add", @"-A"]); RunGit(f, @[@"commit", @"-qm", side]); }
    CHECK([git merge:@"other" aside:NO error:nil] == MGGitJoinedStopped);
    merged = TextOf(git, @"last.txt");
    EQUAL(Pieces3(merged), @"<main||other>");
    EQUAL(merged.pieces[0].both, @"main\nother");
    CHECK([git abort:nil] == MGGitJoinedWhole);
}

static void TestGitRevert(void) {
    NSString *f = @"git/revert";
    MGGit *git = Repository(f);
    NSInteger (^count)(void) = ^{ return RunGit(f, @[@"rev-list", @"--count", @"HEAD"]).integerValue; };
    Write(@"git/revert/a.txt", @"one\nTWO\nthree\n");
    Commit(git, @"Changed", Changes(git));
    MGGitCommit *changed = CommitOf(git, @"HEAD", @"Changed");
    Write(@"git/revert/b.txt", @"b\n");
    Commit(git, @"Later", Changes(git));
    CHECK([git revert:changed aside:NO error:nil] == MGGitJoinedWhole);
    EQUAL(Read(@"git/revert/a.txt"), @"one\ntwo\nthree\n");
    EQUAL(RunGit(f, @[@"log", @"-1", @"--format=%s"]), @"Revert \"Changed\"");
    // Nothing is left to revert, so nothing is recorded and nothing is open.
    NSInteger before = count();
    NSError *error;
    CHECK([git revert:changed aside:NO error:&error] == MGGitJoinedWhole && count() == before && ![git standing:nil], @"%@", error.gitDetails);
    Write(@"git/revert/a.txt", @"one\nother\nthree\n");
    Commit(git, @"Other", Changes(git));
    NSString *all = Everything(f);
    CHECK([git revert:changed aside:NO error:nil] == MGGitJoinedStopped);
    CHECK([git standing:nil].what == MGUnfinishedRevert && [[git standing:nil].other isEqualToString:@"Changed"]);
    CHECK([git abort:nil] == MGGitJoinedWhole);
    EQUAL(Everything(f), all);
    // A joined branch as a whole
    f = @"git/revert2";
    git = TwoBranches(f);
    [git merge:@"zdjęcia" aside:NO error:nil];
    SolveAll(git, MGGitMine);
    [git finish:nil];
    MGGitCommit *merge = [git log:@[@"--max-count=1", @"HEAD", @"--"] error:nil][0];
    CHECK(merge.parents.count == 2 && Read(@"git/revert2/fits.txt"));
    CHECK([git revert:merge aside:NO error:nil] == MGGitJoinedWhole && !Read(@"git/revert2/fits.txt") && ![git standing:nil]);
    CHECK([git mayRebase:@"zdjęcia~1" error:&error] == NO && error.code == MGGitHasMerges);
}

static void TestGitAsideConflict(void) {
    NSString *f = @"git/back";
    MGGit *git = Repository(f);
    Write(@"git/back/fits.txt", @"fits\n");
    Commit(git, @"Second", Changes(git));
    Write(@"git/back/a.txt", @"one\nASIDE\nthree\n");
    Write(@"git/back/fits.txt", @"changed\n");
    Write(@"git/back/new.txt", @"new\n");
    CHECK([git shelve:nil message:@"mine" none:NULL error:nil]);
    Write(@"git/back/a.txt", @"one\nNOW\nthree\n");
    Commit(git, @"Third", Changes(git));
    Write(@"git/back/later.txt", @"other work\n");
    NSString *before = Everything(f);
    MGGitShelved *entry = [git shelved:nil][0];
    for (int turn = 0; turn < 2; turn++) {
        CHECK([git unshelve:entry keep:NO error:nil] == MGGitUnshelvedConflict);
        MGGitStanding *now = [git standing:nil];
        CHECK(now && !now.what && !now.mine.length && [now.other isEqualToString:@"main"]);
        EQUAL(Pieces3(TextOf(git, @"a.txt")), @"=one\n<ASIDE\n|two\n|NOW\n>=three\n");
        NSError *error;
        if (!turn) {
            CHECK([git abort:&error] == MGGitJoinedWhole, @"%@ %@", error, error.gitDetails);
            EQUAL(Everything(f), before);
            CHECK([git shelved:nil].count == 1 && ![git standing:nil]);
        }
    }
    SolveAll(git, MGGitMine);
    CHECK([git finish:nil] == MGGitJoinedWhole);
    EQUAL(Read(@"git/back/a.txt"), @"one\nASIDE\nthree\n");
    EQUAL(Listed(Changes(git)), @"M a.txt, M fits.txt, N later.txt, N new.txt");
    EQUAL(RunGit(f, @[@"diff", @"--cached", @"--name-only"]), @"");

    // A merge is done, and the changes that waited do not fit.
    f = @"git/back2";
    git = Repository(f);
    Sh(f, @"switch -qc other");
    Write(@"git/back2/a.txt", @"one\nOTHER\nthree\n");
    Commit(git, @"Other", Changes(git));
    Sh(f, @"switch -q main");
    Write(@"git/back2/a.txt", @"one\nWORK\nthree\n");
    CHECK([git merge:@"other" aside:YES error:nil] == MGGitJoinedAsideConflict && [git shelved:nil].count == 1);
    EQUAL(Pieces3(TextOf(git, @"a.txt")), @"=one\n<WORK\n|two\n|OTHER\n>=three\n");
    CHECK([git abort:nil] == MGGitJoinedWhole && [git shelved:nil].count == 1 && !Changes(git).count);
}

static void TestGitTidy(void) {
    NSString *f = @"git/it's a ż repo";
    MGGit *git = Repository(f);
    NSMutableArray<MGGitCommit *> *all = [NSMutableArray array];
    for (NSString *n in @[@"a", @"b", @"c", @"d", @"e"]) {
        Write([NSString stringWithFormat:@"%@/%@.new", f, n], n);
        Commit(git, [NSString stringWithFormat:@"File %@\n\nWords of %@", n, n], Changes(git));
        [all addObject:[git log:@[@"--max-count=1", @"HEAD", @"--"] error:nil][0]];
    }
    MGGitCommit *first = [git unsent:nil].lastObject;
    MGGitEntry *(^entry)(MGGitCommit *, MGGitFate, NSString *) = ^(MGGitCommit *c, MGGitFate fate, NSString *words) { MGGitEntry *e = [MGGitEntry entry:c]; e.fate = fate; e.words = words; return e; };
    NSString *before = Everything(f), *words = @"It's \"new\" & $HOME `x` żółć\n\n# not a comment";
    BOOL same = NO;
    NSError *error;
    NSArray *list = @[entry(first, MGGitFateKeep, nil), entry(all[2], MGGitFateKeep, words), entry(all[0], MGGitFateJoin, nil), entry(all[4], MGGitFateJoin, nil), entry(all[1], MGGitFateKeep, nil), entry(all[3], MGGitFateKeep, @"Last")];
    CHECK([git tidy:list aside:NO same:&same error:&error] == MGGitJoinedWhole && same, @"%@ %@", error, error.gitDetails);
    EQUAL(RunGit(f, @[@"log", @"--format=%B|"]), ([NSString stringWithFormat:@"Last\n|\nFile b\n\nWords of b\n|\n%@\n|\nFirst\n|", words]));
    CHECK(LastPoint(git, MGGitWayFree).what == MGGitDidTidy);
    UndoLast(git);
    EQUAL(Everything(f), before);
    // One is left out, with changes that wait aside.
    Write([f stringByAppendingString:@"/a.txt"], @"not recorded\n");
    NSMutableArray *some = [NSMutableArray arrayWithObject:entry(first, MGGitFateKeep, nil)];
    for (MGGitCommit *c in all) [some addObject:entry(c, c == all[1] ? MGGitFateLeave : MGGitFateKeep, nil)];
    CHECK([git tidy:some aside:YES same:&same error:nil] == MGGitJoinedWhole && same);
    CHECK(!Read([f stringByAppendingString:@"/b.new"]) && Read([f stringByAppendingString:@"/c.new"]));
    EQUAL(Listed(Changes(git)), @"M a.txt");
    // What a server has cannot be changed.
    Sh(@"git", @"init -q --bare tidy-server.git");
    Sh(f, @"remote add origin ../tidy-server.git");
    CHECK([git push:nil progress:nil error:&error] == MGGitSentDone, @"%@", error.gitDetails);
    CHECK([git unsent:nil] && ![git unsent:nil].count && [git tidy:some aside:YES same:NULL error:nil] == MGGitJoinedNot);
    CHECK([git rebase:@"x" onto:@"HEAD~2" aside:YES error:&error] == MGGitJoinedNot && error.code == MGGitSentAlready);
}

static void TestGitRemove(void) {
    NSString *f = @"git/remove";
    MGGit *git = TwoBranches(f);
    Sh(f, @"branch done");
    MGGitBranch *other = BranchOf(git, @"zdjęcia");
    NSArray *only = [git onlyIn:other error:nil];
    CHECK(only.count == 1 && [[only[0] subject] isEqualToString:@"On the other branch"] && [git onlyIn:BranchOf(git, @"done") error:nil] && ![git onlyIn:BranchOf(git, @"done") error:nil].count);
    NSSet *merged;
    NSArray<MGGitBranch *> *old = [git oldBranches:&merged error:nil];
    CHECK(old.count == 1 && [old[0].name isEqualToString:@"done"] && [merged isEqual:[NSSet setWithObject:@"done"]]);
    NSError *error;
    CHECK(![git deleteBranch:BranchOf(git, @"main") error:nil] && [git deleteBranch:other error:&error], @"%@", error.gitDetails);
    CHECK(!BranchOf(git, @"zdjęcia"));
    ForgetTheRest(f);
    UndoLast(git);
    EQUAL(BranchOf(git, @"zdjęcia").identifier, other.identifier);

    CHECK([git createTag:@"v1" at:@"HEAD" message:@"Words of the tag" error:nil]);
    NSString *words = Sh(f, @"cat-file -p v1");
    MGGitBranch *tag = [[git references:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"kind = %d", MGGitTag]][0];
    CHECK([git deleteTag:tag error:&error], @"%@", error.gitDetails);
    EQUAL(Sh(f, @"tag"), @"");
    ForgetTheRest(f);
    UndoLast(git);
    EQUAL(Sh(f, @"cat-file -p v1"), words);
    EQUAL(Sh(f, @"for-each-ref refs/margib/tags"), @"");

    Sh(@"git", @"init -q --bare remove-server.git");
    Sh(f, @"remote add origin ../remove-server.git");
    CHECK([git sendTag:tag stop:nil progress:nil error:&error] == MGGitSentDone, @"%@ %@", error, error.gitDetails);
    RunGit(f, @[@"push", @"-q", @"origin", @"zdjęcia"]);
    Sh(f, @"fetch -q");
    MGGitBranch *there = nil;
    for (MGGitBranch *b in [git references:nil]) if (b.kind == MGGitThere) there = b;
    CHECK([git deleteOnServer:there stop:nil progress:nil error:&error], @"%@ %@", error, error.gitDetails);
    EQUAL(Sh(@"git/remove-server.git", @"for-each-ref --format=%(refname)"), @"refs/tags/v1");
}

static void TestGitBothSides(void) {
    MGGit *one = Repository(@"git/bone");
    Sh(@"git", @"init -q --bare -b main both-server.git");
    Sh(@"git/bone", @"remote add origin ../both-server.git");
    CHECK([one push:nil progress:nil error:nil] == MGGitSentDone);
    Sh(@"git", @"clone -q both-server.git btwo");
    Sh(@"git/btwo", @"config user.name Alex");
    Sh(@"git/btwo", @"config user.email alex@example.com");
    MGGit *two = [[MGGit alloc] initWithPlace:[MGGitPlace find:P(@"git/btwo")] program:MGGitProgram.find trust:[[MGGitTrust alloc] initWithKey:nil]];
    TrustAll(one); TrustAll(two);
    Write(@"git/bone/b.txt", @"b\n");
    Commit(one, @"One", Changes(one));
    [one push:nil progress:nil error:nil];
    Write(@"git/btwo/c.txt", @"c\n");
    Commit(two, @"Two", Changes(two));
    NSError *error;
    CHECK(![two pull:nil progress:nil error:&error] && error.code == MGGitBothSides && !two.likesRebase);
    Sh(@"git/btwo", @"config pull.rebase merges");
    CHECK(two.likesRebase);
    CHECK([two merge:@"origin/main" aside:NO error:&error] == MGGitJoinedWhole, @"%@", error.gitDetails);
    EQUAL(RunGit(@"git/btwo", @[@"log", @"-1", @"--format=%s"]), @"Merge remote-tracking branch 'origin/main'");
    UndoLast(two);
    CHECK([two commitsFrom:@"HEAD" to:@"refs/remotes/origin/main" error:nil].count == 1);
    CHECK([two rebase:@"origin/main" onto:@"refs/remotes/origin/main" aside:NO error:&error] == MGGitJoinedWhole, @"%@", error.gitDetails);
    EQUAL(Sh(@"git/btwo", @"log --format=%s"), @"Two\nOne\nFirst");
    // A hook that says no leaves everything as it was.
    UndoLast(two);
    Write(@"git/btwo/.git/hooks/pre-rebase", @"#!/bin/sh\nexit 1\n");
    chmod(P(@"git/btwo/.git/hooks/pre-rebase").UTF8String, 0755);
    NSString *before = Everything(@"git/btwo");
    error = nil;
    CHECK([two rebase:@"origin/main" onto:@"refs/remotes/origin/main" aside:NO error:&error] == MGGitJoinedNot && error.code == MGGitNotTrusted);
    [two trust:error.gitFound];
    CHECK([two rebase:@"origin/main" onto:@"refs/remotes/origin/main" aside:NO error:nil] == MGGitJoinedNot && ![two standing:nil]);
    EQUAL(Everything(@"git/btwo"), before);
}

static void TestGitForeign(void) {
    NSString *f = @"git/foreign";
    MGGit *git = TwoBranches(f);
    NSString *before = Everything(f);
    for (NSString *what in @[@"merge", @"rebase"]) {
        NSTask *task = [NSTask new];
        task.launchPath = MGGitProgram.find.path;
        task.arguments = @[what, @"zdjęcia".precomposedStringWithCanonicalMapping];
        task.currentDirectoryPath = P(f);
        task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
        [task launch];
        [task waitUntilExit];
        MGGitStanding *now = [git standing:nil];
        CHECK(task.terminationStatus && now && !now.isOwn && [now.mine isEqualToString:@"main"] && [now.other isEqualToString:@"zdjęcia"] && now.turns == [what isEqual:@"rebase"], @"%@ %@ %@", what, now.mine, now.other);
        CHECK([git abort:nil] == MGGitJoinedWhole);
        EQUAL(Everything(f), before);
    }
    Sh(f, @"bisect start");
    CHECK([git standing:nil].isForeign && [git abort:nil] == MGGitJoinedNot);
}

static void TestGitJoin(void) {
    TestGitSides();
    TestGitSolve();
    TestGitRevert();
    TestGitAsideConflict();
    TestGitTidy();
    TestGitRemove();
    TestGitBothSides();
    TestGitForeign();
}
