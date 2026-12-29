// Tests of what Git does every day: ways back, parts of files, changes that are put aside. Included by Git.inc.
#import "MGGitCare.h"
#import "MGGitFind.h"
#import "MGGitShelf.h"
#import "MGGitUndo.h"
#import "MGProjects.h"

/// Everything that a step back may not change: files, what is prepared, branches.
static NSString *Everything(NSString *folder) {
    NSMutableString *all = [NSMutableString string];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:P(folder) error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        NSData *bytes = [NSData dataWithContentsOfFile:[P(folder) stringByAppendingPathComponent:name]];
        if (bytes) [all appendFormat:@"%@: %@\n", name, [bytes base64EncodedStringWithOptions:0]];
    }
    return [all stringByAppendingFormat:@"%@\n%@", RunGit(folder, @[@"for-each-ref", @"--format=%(refname) %(objectname)", @"refs/heads", @"refs/tags", @"refs/remotes"]), RunGit(folder, @[@"status", @"--porcelain=v2", @"--branch"])];
}
static void ForgetTheRest(NSString *folder) { Sh(folder, @"reflog expire --expire=now --all"); Sh(folder, @"gc -q --prune=now"); }
static MGGitPoint *LastPoint(MGGit *git, MGGitWayBack expected) {
    NSError *error;
    MGGitWayBack way = MGGitWayUnknown;
    MGGitPoint *point = [git lastPoint:&way error:&error];
    CHECK(!error && way == expected, @"%ld, not %ld, %@", (long)way, (long)expected, error);
    return point;
}
/// Takes the last thing back, and gives the description of what is gone.
static NSString *UndoLast(MGGit *git) {
    NSError *error;
    NSString *message;
    MGGitPoint *point = [git lastPoint:NULL error:&error];
    BOOL done = point && [git undo:point message:&message error:&error];
    CHECK(done, @"%@ %@", error, error.gitDetails);
    return message;
}
static NSArray<MGGitChange *> *Without(NSArray<MGGitChange *> *changes, NSString *path) {
    return [changes filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"path != %@", path]];
}
static void TrustAll(MGGit *git) { NSError *error; if (![git check:YES error:&error]) [git trust:error.gitFound]; }

static void TestGitUndo(void) {
    NSString *f = @"git/undo";
    MGGit *git = Repository(f);
    CHECK(!LastPoint(git, MGGitWayUnknown));
    Write(@"git/undo/a.txt", @"changed\n");
    Write(@"git/undo/ż.txt", @"new\n");
    Write(@"git/undo/other.txt", @"prepared by another program\n");
    Sh(f, @"add other.txt");
    NSString *before = Everything(f);
    NSArray *chosen = Without(Changes(git), @"other.txt");
    Commit(git, @"Zażółć\n\nMore words", chosen);
    MGGitPoint *point = LastPoint(git, MGGitWayFree);
    CHECK(point.what == MGGitDidCommit && [point.reference isEqualToString:@"refs/heads/main"] && llabs(point.time - time(NULL)) < 60);
    ForgetTheRest(f);
    EQUAL(UndoLast(git), @"Zażółć\n\nMore words");
    EQUAL(Everything(f), before);
    CHECK(!LastPoint(git, MGGitWayUnknown));
    CHECK(![git undo:point message:NULL error:nil]);   // only the last one, and only once

    // A hook that refuses leaves nothing behind.
    Program(@"git/undo/.git/hooks/pre-commit", @"exit 1");
    TrustAll(git);
    CHECK(![git commit:chosen message:@"No" error:nil] && !LastPoint(git, MGGitWayUnknown));
    EQUAL(Everything(f), before);
    unlink(P(@"git/undo/.git/hooks/pre-commit").UTF8String);
    HasRun();

    // Another program went on, so nothing is taken back.
    Commit(git, @"Again", chosen);
    RunGit(f, @[@"commit", @"-q", @"--allow-empty", @"-m", @"By hand"]);
    point = LastPoint(git, MGGitWayChanged);
    before = Everything(f);
    CHECK(![git undo:point message:NULL error:nil]);
    EQUAL(Everything(f), before);
    // The history of the user shows nothing of all this.
    CHECK(Past(git, @"", NO).count == 3 && ![RunGit(f, @[@"log", @"--format=%an %cn"]) containsString:@"MarGib"]);
    CHECK([Sh(f, @"log -1 --format=%an,%ae refs/margib/undo") isEqualToString:@"MarGib Files,margib-files@localhost"]);

    // An entry of a kind that is not known yet ends the list.
    NSString *tree = Sh(f, @"rev-parse refs/margib/undo^{tree}");
    Sh(f, [NSString stringWithFormat:@"update-ref refs/margib/undo %@", RunGit(f, @[@"commit-tree", tree, @"-p", @"refs/margib/undo", @"-p", @"HEAD", @"-m", @"{\"v\":2,\"op\":\"later\",\"ref\":\"x\",\"before\":\"y\"}"])]);
    CHECK([git points:nil].count == 0 && !LastPoint(git, MGGitWayUnknown));
}

static void TestGitUndoServer(void) {
    MGGit *one = Repository(@"git/u1");
    Sh(@"git", @"init -q --bare undo.git");
    Sh(@"git/undo.git", @"symbolic-ref HEAD refs/heads/main");
    Sh(@"git/u1", @"remote add origin ../undo.git");
    CHECK([one push:nil progress:nil error:nil] == MGGitSentDone);
    Sh(@"git", @"clone -q undo.git u2");
    Author(@"git/u2");
    MGGit *two = Open(@"git/u2");
    Write(@"git/u1/b.txt", @"b\n");
    Commit(one, @"More", Changes(one));
    LastPoint(one, MGGitWayFree);
    CHECK([one push:nil progress:nil error:nil] == MGGitSentDone);
    CHECK(![one undo:LastPoint(one, MGGitWaySent) message:NULL error:nil]);

    // Work that is not recorded yet stays.
    Write(@"git/u2/a.txt", @"not recorded\n");
    CHECK([two fetch:nil progress:nil error:nil]);
    NSString *before = Everything(@"git/u2");
    CHECK([two pull:nil progress:nil error:nil] && LastPoint(two, MGGitWayFree).what == MGGitDidPull);
    CHECK(!UndoLast(two));
    EQUAL(Everything(@"git/u2"), before);
    // With nothing new there is nothing to take back.
    CHECK([two pull:nil progress:nil error:nil] && [two pull:nil progress:nil error:nil] && [two points:nil].count == 1);
    // A file that would be lost: Git refuses and nothing changes.
    Write(@"git/u2/b.txt", @"worked on\n");
    MGGitPoint *point = LastPoint(two, MGGitWayFree);
    before = Everything(@"git/u2");
    CHECK(![two undo:point message:NULL error:nil]);
    EQUAL(Everything(@"git/u2"), before);
    EQUAL(LastPoint(two, MGGitWayFree).identifier, point.identifier);
    // Nothing of it goes to the server.
    [two push:nil progress:nil error:nil];
    CHECK(![Sh(@"git/undo.git", @"for-each-ref") containsString:@"margib"]);
}

static void TestGitUndoChain(void) {
    NSString *f = @"git/chain";
    MGGit *git = Repository(f);
    for (int i = 0; i < 45; i++) {
        Write(@"git/chain/a.txt", [NSString stringWithFormat:@"%d\n", i]);
        Commit(git, [NSString stringWithFormat:@"Change %d", i], Changes(git));
    }
    CHECK([git points:nil].count == 20);
    NSInteger kept = Sh(f, @"rev-list --count --first-parent refs/margib/undo").integerValue;
    CHECK(kept >= 20 && kept <= 41, @"%ld", (long)kept);
    ForgetTheRest(f);
    for (int i = 44; i >= 25; i--) EQUAL(UndoLast(git), ([NSString stringWithFormat:@"Change %d", i]));
    EQUAL(Read(@"git/chain/a.txt"), @"44\n");
    CHECK(Past(git, @"", NO).count == 26);

    // As if the program was killed before it wrote how the operation ended.
    f = @"git/broken";
    git = Repository(f);
    Write(@"git/broken/a.txt", @"changed\n");
    NSString *before = Everything(f);
    Commit(git, @"Broken off", Changes(git));
    NSString *words = [Sh(f, @"log -1 --format=%B refs/margib/undo") stringByReplacingOccurrencesOfString:@"\"after\"" withString:@"\"none\""];
    NSArray<NSString *> *parents = [Sh(f, @"log -1 --format=%P refs/margib/undo") componentsSeparatedByString:@" "];
    NSString *entry = RunGit(f, @[@"commit-tree", Sh(f, @"rev-parse refs/margib/undo^{tree}"), @"-p", parents[0], @"-p", parents[1], @"-m", words]);
    Sh(f, [@"update-ref refs/margib/undo " stringByAppendingString:entry]);
    CHECK(!LastPoint(git, MGGitWayBroken).after);
    EQUAL(UndoLast(git), @"Broken off");
    EQUAL(Everything(f), before);
    CHECK(!LastPoint(git, MGGitWayUnknown));
}

static MGGitPatch *PatchOf(MGGit *git, NSString *path, NSArray<NSNumber *> *parts) {
    MGGitPatch *patch = [git patch:ChangeOf(Changes(git), path) error:nil];
    CHECK(patch, @"%@", path);
    NSMutableIndexSet *chosen = [NSMutableIndexSet indexSet];
    for (NSNumber *part in parts) { [chosen addIndex:part.unsignedIntegerValue]; CHECK(part.unsignedIntegerValue < patch.count); }
    patch.chosen = chosen;
    return patch;
}
/// Ninety lines that come again and again, so a part could land at a wrong place.
static NSString *Repeating(NSIndexSet *changed, BOOL more, NSString *end) {
    NSMutableArray *lines = [NSMutableArray array];
    for (int n = 0; n < 90; n++) {
        [lines addObject:[changed containsIndex:n / 30] && n % 30 == 15 ? [NSString stringWithFormat:@"żółw %d", n / 30] : @[@"a", @"b", @"c", @"d", @"e"][n % 5]];
        if (more && n == 5) [lines addObjectsFromArray:@[@"new", @"a", @"b", @"c", @"d", @"e"]];
    }
    return [lines componentsJoinedByString:end];
}

static void TestGitParts(void) {
    NSString *f = @"git/parts";
    MGGit *git = Repository(f);
    NSArray *ends = @[@[@"\n", @"\n"], @[@"\r\n", @"\r\n"], @[@"\n", @""]];
    for (NSArray<NSString *> *end in ends) {
        NSString *base = [Repeating(nil, NO, end[0]) stringByAppendingString:end[1]];
        Write(@"git/parts/ł ą.txt", base);
        Write(@"git/parts/b.txt", base);
        Sh(f, @"add -A");
        Sh(f, @"commit -q --allow-empty -m Before");
        NSMutableIndexSet *some = [NSMutableIndexSet indexSetWithIndex:1], *others = [NSMutableIndexSet indexSetWithIndex:0];
        [some addIndex:2];
        [others addIndex:2];
        NSString *after = [NSString stringWithFormat:@"%@%@end", Repeating(some, YES, end[0]), end[1]];
        Write(@"git/parts/ł ą.txt", after);
        Write(@"git/parts/b.txt", [Repeating(others, NO, end[0]) stringByAppendingString:end[1]]);
        Write(@"git/parts/new.txt", @"new\n");
        NSArray *whole = @[ChangeOf(Changes(git), @"new.txt")];
        NSString *before = Everything(f);
        CHECK(PatchOf(git, @"ł ą.txt", @[]).count == 4 && ![git patch:whole[0] error:nil]);
        NSUInteger old, new;
        [PatchOf(git, @"ł ą.txt", @[]) first:1 old:&old new:&new];
        MGGitDiff *shown = [git diff:ChangeOf(Changes(git), @"ł ą.txt") error:nil];
        NSUInteger gap = [shown.lines indexOfObjectPassingTest:^BOOL(MGDiffLine *l, NSUInteger i, BOOL *stop) { return l.kind == MGLineGap; }];
        NSUInteger first = [shown.lines indexOfObjectPassingTest:^BOOL(MGDiffLine *l, NSUInteger i, BOOL *stop) { return i > gap && l.kind != MGLineSame; }];
        CHECK(shown.lines[first].old == old && shown.lines[first].new == new, @"%lu %lu", (unsigned long)old, (unsigned long)new);
        for (NSArray *parts in @[@[@0], @[@1], @[@2], @[@3], @[@0, @2], @[@1, @3], @[@0, @1, @2, @3]]) {
            NSError *error;
            NSArray *some = @[PatchOf(git, @"ł ą.txt", parts), PatchOf(git, @"b.txt", @[@1])];
            CHECK([git commit:whole parts:some message:@"Parts" amend:NO error:&error], @"%@ %@", error, error.gitDetails);
            EQUAL(Read(@"git/parts/ł ą.txt"), after);
            // What is left is just the rest.
            NSArray<MGGitChange *> *left = Changes(git);
            CHECK(left.count == (parts.count == 4 ? 1 : 2), @"%@", left);
            for (MGGitChange *c in left) CHECK(!c.isPartlyPrepared && !c.isUntracked);
            // The same put together by hand from what is shown, line by line.
            NSString *(^version)(NSString *) = ^(NSString *name) { return MGUTF8([git content:@"ł ą.txt" in:name most:1 << 20]); };
            NSArray *signs = @[@"new", @"żółw 1", @"żółw 2", @"end"];
            for (NSUInteger n = 0; n < 4; n++) CHECK([version(@"HEAD") containsString:signs[n]] == [parts containsObject:@(n)], @"%@ %lu", parts, (unsigned long)n);
            NSArray<NSString *> *lines = MGSplit(version(@"HEAD^"), @"\n", NSUIntegerMax);
            NSMutableArray *made = [NSMutableArray array];
            NSUInteger at = 1, part = 0;
            for (MGDiffLine *line in shown.lines) {
                if (line.kind == MGLineGap) { part++; continue; }
                if (line.old) { [made addObjectsFromArray:[lines subarrayWithRange:NSMakeRange(at - 1, line.old - at)]]; at = line.old + 1; }
                BOOL isChosen = [parts containsObject:@(part)];
                if (line.kind == MGLineSame || (line.kind == MGLineAdded) == isChosen) [made addObject:line.text];
            }
            [made addObjectsFromArray:[lines subarrayWithRange:NSMakeRange(at - 1, lines.count - at + 1)]];
            NSString *(^plain)(NSString *) = ^(NSString *text) { return MGTrimmed([text stringByReplacingOccurrencesOfString:@"\r" withString:@""]); };
            EQUAL(plain(version(@"HEAD")), plain([made componentsJoinedByString:@"\n"]));
            CHECK(!THERE(@"git/parts/.git/margib-index"));
            UndoLast(git);
            EQUAL(Everything(f), before);
        }
        Sh(f, @"add -A");
        Sh(f, @"commit -q -m All");
        unlink(P(@"git/parts/new.txt").UTF8String);
    }

    // Changed after it was shown.
    Write(@"git/parts/a.txt", @"first\n");
    MGGitPatch *old = PatchOf(git, @"a.txt", @[@0]);
    Write(@"git/parts/a.txt", @"second\n");
    NSString *before = Everything(f);
    NSError *error;
    CHECK(WHY([git commit:@[] parts:@[old] message:@"No" amend:NO error:&error]) == MGGitMeanwhile);
    // A hook that refuses.
    Program(@"git/parts/.git/hooks/pre-commit", @"exit 1");
    CHECK(WHY([git commit:@[] parts:@[PatchOf(git, @"a.txt", @[@0])] message:@"No" amend:NO error:&error]) == MGGitNotTrusted);
    TrustAll(git);
    CHECK(![git commit:@[] parts:@[PatchOf(git, @"a.txt", @[@0])] message:@"No" amend:NO error:&error]);
    EQUAL(Everything(f), before);
    CHECK(!THERE(@"git/parts/.git/margib-index"));
    HasRun();
}

static void TestGitAmend(void) {
    NSString *message, *f = @"git/amend";
    CHECK([Empty(@"git/nothing") last:&message error:nil] == MGGitLastNone);
    MGGit *git = Repository(f);
    Write(@"git/amend/a.txt", @"one\n");
    Commit(git, @"Frist words", Changes(git));
    CHECK([git last:&message error:nil] == MGGitLastFree);
    EQUAL(message, @"Frist words");
    Write(@"git/amend/a.txt", @"two\n");
    Write(@"git/amend/b.txt", @"forgotten\n");
    NSString *before = Everything(f);
    // Only the words.
    CHECK([git commit:@[] parts:@[] message:@"First words" amend:YES error:nil]);
    EQUAL(Sh(f, @"show HEAD:a.txt"), @"one");
    EQUAL(UndoLast(git), @"First words");
    EQUAL(Everything(f), before);
    // With a file, and with a part of another one.
    NSArray *new = @[ChangeOf(Changes(git), @"b.txt")];
    CHECK([git commit:new parts:@[PatchOf(git, @"a.txt", @[@0])] message:@"First words" amend:YES error:nil]);
    CHECK(!Changes(git).count && Past(git, @"", NO).count == 2);
    UndoLast(git);
    EQUAL(Everything(f), before);
    // What a server has stays as it is.
    Sh(@"git", @"init -q --bare amend.git");
    Sh(f, @"remote add origin ../amend.git");
    CHECK([git push:nil progress:nil error:nil] == MGGitSentDone && [git last:NULL error:nil] == MGGitLastSent);
    CHECK(WHY([git commit:new parts:@[] message:@"No" amend:YES error:&error]) == MGGitSentAlready);
}

static void TestGitCare(void) {
    NSString *f = @"git/care", *key = [@"ghp_" stringByAppendingString:[@"" stringByPaddingToLength:36 withString:@"x1" startingAtIndex:0]];
    for (NSString *line in @[@"-----BEGIN PRIVATE KEY-----", @"  -----BEGIN OPENSSH PRIVATE KEY-----", [@"token = " stringByAppendingString:key], @"github_pat_11ABC", @"id=AKIAABCDEFGHIJKLMNOP"]) CHECK([MGGit hasKey:line], @"%@", line);
    for (NSString *line in @[@"password = secret", @"-----BEGIN PUBLIC KEY-----", @"ghp_short", @"AKIAabcdefghijklmnop", @"github_pat_", @""]) CHECK(![MGGit hasKey:line], @"%@", line);
    MGGit *git = Repository(f);
    Write(@"git/care/old key.txt", [key stringByAppendingString:@"\nrest\n"]);
    Write(@"git/care/ż.txt", @"text\n");
    Commit(git, @"More", Changes(git));
    Write(@"git/care/old key.txt", @"rest\n");   // removed is not added
    Write(@"git/care/ż.txt", [NSString stringWithFormat:@"text\n%@\n", key]);
    Write(@"git/care/new.txt", @"-----BEGIN RSA PRIVATE KEY-----\n");
    Write(@"git/care/fine.txt", @"password = 1\n");
    Write(@"git/care/large.txt", [NSString stringWithFormat:@"%@\n%@\n", [@"" stringByPaddingToLength:5 << 20 withString:@"x" startingAtIndex:0], key]);
    NSMutableData *binary = [NSMutableData dataWithLength:1];
    [binary appendData:Bytes(key)];
    [binary writeToFile:P(@"git/care/binary") atomically:NO];
    EQUAL([git withKeys:Changes(git) error:nil], ([NSSet setWithArray:@[@"new.txt", @"ż.txt"]]));

    // Names that mean something else in the list of ignored files.
    Write(@"git/care/.gitignore", @"first");
    MakeFolder(@"git/care/sub");
    for (NSString *name in @[@"#a", @"!b", @"c*?.txt", @"d[1].txt", @"e\\f", @"g ", @"sub/h.txt", @"ż ó.txt"]) {
        Write([@"git/care/" stringByAppendingString:name], @"x");
        CHECK([git ignore:[MGGit patternFor:name] error:nil] && [git ignore:[MGGit patternFor:name] error:nil]);
        for (MGGitChange *c in Changes(git)) CHECK(![c.path isEqualToString:name], @"%@", name);
    }
    Write(@"git/care/c12.txt", @"not this one");
    ChangeOf(Changes(git), @"c12.txt");
    NSString *list = Read(@"git/care/.gitignore");
    CHECK([list hasPrefix:@"first\n/#a\n"] && [list componentsSeparatedByString:@"\n"].count == 10, @"%@", list);
    CHECK(![git ignore:@"a\nb" error:nil] && ![MGGit patternForEndingOf:@"Makefile"]);
    Write(@"git/care/x.log", @"");
    CHECK([git ignore:[MGGit patternForEndingOf:@"x.log"] error:nil] && Without(Changes(git), @"x.log").count == Changes(git).count);
    Write(@"git/care/.gitignore", @"a\r\nb");
    CHECK([git ignore:@"/c" error:nil]);
    EQUAL(Read(@"git/care/.gitignore"), @"a\r\nb\r\n/c\r\n");

    // One that Git keeps already: it stays on the disk and leaves the repository.
    CHECK([git ignore:@"/a.txt" error:nil] && [git stopKeeping:@[@"a.txt"] error:nil]);
    MGGitChange *gone = ChangeOf(Changes(git), @"a.txt");
    CHECK(gone.sign == MGSignDeleted && [git commit:@[gone] parts:@[] message:@"Not kept any more" amend:NO error:nil]);
    CHECK(THERE(@"git/care/a.txt") && ![Sh(f, @"ls-tree --name-only HEAD") containsString:@"a.txt"] && Without(Changes(git), @"a.txt").count == Changes(git).count);
    UndoLast(git);
    CHECK(THERE(@"git/care/a.txt") && [Sh(f, @"ls-tree --name-only HEAD") containsString:@"a.txt"]);

    EQUAL([git messages:nil], (@[@"More", @"First"]));
    CHECK(![git template:nil]);
    Write(@"git/care/template", @"What:\n# explains\n");
    Sh(f, @"config commit.template template");
    TrustAll(git);
    EQUAL([MGGit withoutComments:[git template:nil]], @"What:");
}

static void TestGitShelf(void) {
    NSString *f = @"git/shelf";
    MGGit *git = Repository(f);
    BOOL none = NO;
    Write(@"git/shelf/gone", @"x\n");
    Write(@"git/shelf/old name", [@"" stringByPaddingToLength:100 withString:@"same\n" startingAtIndex:0]);
    Commit(git, @"Second", Changes(git));
    CHECK([git shelved:nil] && ![git shelved:nil].count && [git shelve:nil message:@"nothing" none:&none error:nil] && none);

    // Changed, deleted, renamed and new ones, of which one stays.
    Write(@"git/shelf/a.txt", @"one\nTWO\nthree\n");
    Sh(f, @"rm -q gone");
    RunGit(f, @[@"mv", @"old name", @"new name"]);
    Write(@"git/shelf/ż new/b.txt", @"b\n");
    Write(@"git/shelf/stays", @"s\n");
    NSArray<MGGitChange *> *(^all)(void) = ^{ return [git withNewFiles:StatusOf(git) error:nil].changes; };
    NSArray *chosen = Without(all(), @"stays");
    CHECK(chosen.count == 4 && ![git isMorePrepared:chosen]);
    Sh(f, @"add stays");
    CHECK([git isMorePrepared:chosen]);
    Sh(f, @"reset -q stays");
    CHECK([git shelve:chosen message:@"Half: of it" none:&none error:nil] && !none);
    EQUAL(Listed(all()), @"N stays");
    MGGitShelved *entry = [git shelved:nil][0];
    CHECK([entry.message isEqualToString:@"Half: of it"] && [entry.branch isEqualToString:@"main"]);
    NSArray<MGGitChange *> *files = [git filesOfShelved:entry error:nil];
    EQUAL(Listed(files), @"M a.txt, D gone, N new name, D old name, N ż new/b.txt");
    if (files.count < 5) return;
    NSArray<MGDiffLine *> *lines = [git diff:files[4] inShelved:entry error:nil].lines;
    CHECK(lines.count == 1 && lines[0].kind == MGLineAdded && [lines[0].text isEqualToString:@"b"]);
    CHECK([git diff:files[0] inShelved:entry error:nil].lines.count);

    // A new file in the way: nothing is touched.
    Write(@"git/shelf/ż new/b.txt", @"other\n");
    NSError *error;
    CHECK([git unshelve:entry keep:NO error:&error] == MGGitUnshelvedNot && [error.gitFiles isEqual:@[@"ż new/b.txt"]]);
    EQUAL(Read(@"git/shelf/a.txt"), @"one\ntwo\nthree\n");
    [NSFileManager.defaultManager removeItemAtPath:P(@"git/shelf/ż new") error:nil];

    // Another program adds one in between, and the right one goes away.
    Write(@"git/shelf/a.txt", @"one\ntwo\nthree\nfour\n");
    Sh(f, @"stash push -q -- a.txt");
    error = nil;
    CHECK([git unshelve:entry keep:NO error:&error] == MGGitUnshelvedWhole, @"%@", error.gitDetails);
    CHECK(all().count >= 5);
    EQUAL(Read(@"git/shelf/ż new/b.txt"), @"b\n");
    NSArray<MGGitShelved *> *left = [git shelved:nil];
    CHECK(left.count == 1 && !left[0].message.length && [left[0].branch isEqualToString:@"main"]);
    // The entry itself can be had back.
    CHECK(LastPoint(git, MGGitWayFree).what == MGGitDidDropShelved);
    ForgetTheRest(f);
    UndoLast(git);
    NSArray<MGGitShelved *> *back = [git shelved:nil];
    CHECK(back.count >= 1 && [back[0].commit.identifier isEqualToString:entry.commit.identifier] && [back[0].message isEqualToString:@"Half: of it"]);

    // Changes that do not fit together.
    Commit(git, @"Third", all());
    Write(@"git/shelf/a.txt", @"one\ntwo\nthree\nfour\n");
    Sh(f, @"stash push -q -- a.txt");
    Write(@"git/shelf/a.txt", @"one\nother\nthree\nfive\n");
    Commit(git, @"Fourth", Changes(git));
    MGGitShelved *four = [git shelved:nil][0];
    NSUInteger count = [git shelved:nil].count;
    CHECK([git unshelve:four keep:NO error:nil] == MGGitUnshelvedConflict && [[git conflicts:nil] isEqual:@[@"a.txt"]]);
    CHECK([git shelved:nil].count == count && [git unshelve:four keep:NO error:nil] == MGGitUnshelvedNot);
    Sh(f, @"checkout -q HEAD -- a.txt");
    unlink(P(@"git/shelf/.git/margib-coming-back").UTF8String);

    // Everything, and the branch is clean; kept entries stay.
    Write(@"git/shelf/new", @"n");
    CHECK([git shelve:nil message:nil none:&none error:nil] && !none && !Changes(git).count);
    CHECK([git unshelve:[git shelved:nil][0] keep:YES error:nil] == MGGitUnshelvedWhole && [git shelved:nil].count == count + 1);
    EQUAL(Listed(Changes(git)), @"N new");

    // A branch is changed with changes put aside.
    f = @"git/aside";
    git = Repository(f);
    Sh(f, @"switch -qc other");
    Write(@"git/aside/a.txt", @"of the other\n");
    Commit(git, @"Other", Changes(git));
    Sh(f, @"switch -q main");
    Write(@"git/aside/a.txt", @"mine\n");
    MGGitBranch *other = [[git branches:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name = 'other'"]][0];
    CHECK(WHY([git switchTo:other error:&error]) == MGGitWouldOverwrite && [git shelveAndSwitchTo:other error:nil]);
    EQUAL(Read(@"git/aside/a.txt"), @"of the other\n");
    EQUAL([git shelved:nil][0].branch, @"main");
    // When the branch cannot be had after all, nothing waits aside.
    Sh(f, @"switch -q main");
    Sh(f, @"branch -qD other");
    Write(@"git/aside/a.txt", @"again\n");
    CHECK(![git shelveAndSwitchTo:other error:nil] && [git shelved:nil].count == 1);
    EQUAL(Read(@"git/aside/a.txt"), @"again\n");
}

static NSArray<NSString *> *NamesOf(NSArray<MGItem *> *items) {
    NSMutableArray *names = [NSMutableArray array];
    for (MGItem *it in items) if (!it->isParent) [names addObject:it->name];
    return [names sortedArrayUsingSelector:@selector(compare:)];
}
static MGItem *Named(NSArray<MGItem *> *items, NSString *name) { for (MGItem *it in items) if ([it->name isEqualToString:name]) return it; return nil; }
static NSString *ObjectOf(NSString *folder, NSString *kind, NSString *text) {
    MGProcess *p = [MGProcess run:gitScript arguments:[kind isEqualToString:@"blob"] ? @[@"hash-object", @"-w", @"--stdin"] : @[@"mktree"] folder:P(folder) input:Bytes(text)];
    CHECK(p.status == 0, @"%@", p.errorText);
    return [MGUTF8(p.output) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
}

/// Out of a version, whose paths are not of this disk.
static MGJob *Bring(NSArray<NSString *> *paths, NSString *to, BOOL move, MGConflict conflict) {
    __block BOOL done = NO;
    MGJob *job = [MGTransfer transfer:paths to:P(to) move:move conflict:conflict completion:^(MGJob *j) { done = YES; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return job;
}

static void TestGitSpace(void) {
    [MGSpaces kind:@"git:" made:^id<MGSpace>(NSString *key) { return [MGGitSpace new:key]; }];
    MGGitSpace.opens = ^MGGit *(NSString *root) { MGGitPlace *place = [MGGitPlace find:root]; return place ? [[MGGit alloc] initWithPlace:place program:[MGGitProgram at:gitScript] trust:[[MGGitTrust alloc] initWithKey:nil]] : nil; };
    NSString *f = @"git/space";
    MGGit *git = Repository(f);
    MakeFolder(@"git/space/posts/deep");
    Write(@"git/space/posts/ż ó.md", @"old\n");
    Write(@"git/space/posts/deep/x.txt", @"x");
    Write(@"git/space/run.sh", @"#!/bin/sh\n");
    chmod(P(@"git/space/run.sh").fileSystemRepresentation, 0755);
    symlink("posts/ż ó.md", P(@"git/space/link").fileSystemRepresentation);
    Write(@"git/space/lfs.bin", @"version https://git-lfs.github.com/spec/v1\noid sha256:00\nsize 5\n");
    Write(@"git/space/empty", @"");
    Write(@"git/space/large", [@"" stringByPaddingToLength:3 << 20 withString:@"0123456789\n" startingAtIndex:0]);
    Sh(f, @"add .");
    Sh(f, @"commit -qm Second");
    NSString *commit = Sh(f, @"rev-parse HEAD"), *root = git.place.root;
    time_t time = Sh(f, @"log -1 --format=%at").longLongValue;
    [NSFileManager.defaultManager removeItemAtPath:P(@"git/space/posts") error:nil];
    Write(@"git/space/a.txt", @"one\r\ntwo\r\nthree\r\n");

    NSString *top = [MGGitSpace pathOf:@"" in:root commit:commit called:@"v 1/x:ż"], *posts = [top stringByAppendingPathComponent:@"posts"];
    MGGitSpace *space = [MGGitSpace at:top];
    CHECK(space && [MGGitSpace at:posts] == space);
    EQUAL(space.root, root);
    EQUAL(space.name, @"v 1/x:ż");
    EQUAL([space inside:posts], @"posts");
    EQUAL([MGGitSpace pathOf:@"posts" in:root commit:commit called:@"v 1/x:ż"], posts);
    NSError *error;
    NSArray<MGItem *> *list = [space list:top flat:NO cancelled:nil error:&error];
    NSArray *all = @[@"a.txt", @"empty", @"large", @"lfs.bin", @"link", @"posts", @"run.sh"];
    EQUAL(NamesOf(list), all);
    for (MGItem *it in list) CHECK(it->isParent || it->isFolder || (it->modified == time && it->sizeKnown), @"%@", it->name);
    EQUAL(list[0].path, root);
    EQUAL([space titleOf:top], @"space @ v 1/x:ż");
    EQUAL([space titleOf:posts], @"posts");
    EQUAL([space above:posts], top);
    EQUAL(space.facts.subject, @"Second");
    NSArray<MGItem *> *below = [space list:posts flat:NO cancelled:nil error:nil];
    EQUAL(NamesOf(below), (@[@"deep", @"ż ó.md"]));
    EQUAL(below[0].path, top);
    EQUAL(NamesOf([space list:Named(below, @"deep").path flat:NO cancelled:nil error:nil]), @[@"x.txt"]);
    NSArray *flat = NamesOf([space list:top flat:YES cancelled:nil error:nil]);
    CHECK(flat.count == 8 && [flat containsObject:@"x.txt"], @"%@", flat);
    CHECK([space measure:posts cancelled:nil] == 5);
    CHECK(![space list:[top stringByAppendingPathComponent:@"none"] flat:NO cancelled:nil error:&error] && error.localizedDescription.length);
    CHECK([space refuses:MGNeedWrite] && [space refuses:MGNeedDelete] && [space refuses:MGNeedMove] && [space refuses:MGNeedRealPath] && ![space refuses:MGNeedCopy]);
    CHECK(![space instead:posts]);
    for (NSString *key in @[@"git:", @"git:%2Fx:12:x", @"git:x:0000000000000000000000000000000000000000:x", @"git:%2Fx:000000000000000000000000000000000000000g:x"]) CHECK(![MGGitSpace new:key], @"%@", key);

    // Copying gives exactly what Git has.
    MakeFolder(@"git/to");
    NSArray *chosen = @[posts, [top stringByAppendingPathComponent:@"run.sh"], [top stringByAppendingPathComponent:@"link"], [top stringByAppendingPathComponent:@"lfs.bin"], [top stringByAppendingPathComponent:@"empty"], [top stringByAppendingPathComponent:@"large"], [top stringByAppendingPathComponent:@"a.txt"]];
    MGJob *job = Bring(chosen, @"git/to", NO, MGConflictReplace);
    CHECK(job.errorCount == 1 && [job.detail containsString:@"LFS"], @"%@", job.detail);
    EQUAL(Read(@"git/to/posts/ż ó.md"), @"old\n");
    EQUAL(Read(@"git/to/posts/deep/x.txt"), @"x");
    EQUAL(Read(@"git/to/empty"), @"");
    EQUAL(Read(@"git/to/a.txt"), @"one\ntwo\nthree\n");
    CHECK([Read(@"git/to/large") isEqualToString:Read(@"git/space/large")]);
    EQUAL([NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:P(@"git/to/link") error:nil].precomposedStringWithCanonicalMapping, @"posts/ż ó.md");
    struct stat st;
    CHECK(!stat(P(@"git/to/run.sh").fileSystemRepresentation, &st) && st.st_mode & 0100 && st.st_mtime == time);
    CHECK(!stat(P(@"git/to/a.txt").fileSystemRepresentation, &st) && !(st.st_mode & 0111));
    Write(@"git/to/run.sh", @"mine");
    job = Bring(@[chosen[1]], @"git/to", YES, MGConflictKeepBoth);   // moving is copying here
    CHECK(!job.errorCount, @"%@", job.detail);
    EQUAL(Read(@"git/to/run.sh"), @"mine");
    EQUAL(Read(@"git/to/run (1).sh"), @"#!/bin/sh\n");
    EQUAL(NamesOf([MGDirectory list:P(@"git/to") showHidden:YES error:nil]), (@[@"a.txt", @"empty", @"large", @"link", @"posts", @"run (1).sh", @"run.sh"]));
    NSString *one = P(@"git/one/run.sh");
    CHECK([space fetch:Named(list, @"run.sh") to:one cancelled:nil error:&error], @"%@", error);
    EQUAL(Read(@"git/one/run.sh"), @"#!/bin/sh\n");
    CHECK([space fetch:Named(list, @"link") to:P(@"git/one/link") cancelled:nil error:&error], @"%@", error);
    EQUAL(Read(@"git/one/link"), @"posts/ż ó.md");
    CHECK(![space fetch:Named(list, @"lfs.bin") to:P(@"git/one/lfs") cancelled:nil error:&error] && [error.localizedDescription containsString:@"LFS"], @"%@", error);
    CHECK(![MGFileOps exists:P(@"git/one/lfs")] && ![MGFileOps exists:P(@"git/one/lfs.part")]);

    // By what is in them, whatever their dates.
    MGLikeness (^like)(NSString *, NSString *) = ^(NSString *name, NSString *file) { return [space item:Named(list, name) like:P(file) cancelled:nil]; };
    CHECK(like(@"a.txt", @"git/space/a.txt") == MGLikeLineEnds && like(@"a.txt", @"git/to/a.txt") == MGLikeSame && like(@"run.sh", @"git/to/run.sh") == MGLikeDifferent);
    CHECK(like(@"link", @"git/space/link") == MGLikeSame && like(@"large", @"git/space/large") == MGLikeSame && like(@"empty", @"git/to/empty") == MGLikeSame && like(@"posts", @"git/to/posts") == MGLikeDifferent);

    // The branch goes on, and the version stays.
    Sh(f, @"commit -qam Third");
    EQUAL(NamesOf([space list:top flat:NO cancelled:nil error:nil]), all);
    NSString *gone = [MGGitSpace pathOf:@"posts" in:root commit:[@"" stringByPaddingToLength:40 withString:@"0" startingAtIndex:0] called:@"x"];
    CHECK(![[MGGitSpace at:gone] list:gone flat:NO cancelled:nil error:&error]);
    EQUAL([[MGGitSpace at:gone] instead:gone], [root stringByAppendingPathComponent:@"posts"]);
}

/// Names and links that no program should follow. Git itself makes no such commit, but a server can send one.
static void TestGitSpaceTraps(void) {
    NSString *f = @"git/traps";
    MGGit *git = Repository(f);
    NSString *bad = ObjectOf(f, @"blob", @"bad"), *good = ObjectOf(f, @"blob", @"good"), *away = ObjectOf(f, @"blob", @"../../outside"), *near = ObjectOf(f, @"blob", @"../good.txt");
    NSString *(^tree)(NSArray *) = ^(NSArray *lines) { return ObjectOf(f, @"tree", [[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"]); };
    NSString *(^file)(NSString *, NSString *, NSString *) = ^(NSString *mode, NSString *object, NSString *name) { return [NSString stringWithFormat:@"%@ %@ %@\t%@", mode, [mode isEqualToString:@"040000"] ? @"tree" : [mode isEqualToString:@"160000"] ? @"commit" : @"blob", object, name]; };
    NSString *inner = tree(@[file(@"100644", bad, @"caught.txt")]);
    NSString *below = tree(@[file(@"040000", inner, @".."), file(@"120000", near, @"near")]);
    NSString *whole = tree(@[file(@"040000", inner, @".."), file(@"040000", inner, @".GIT"), file(@"040000", inner, @".g\u200cit"), file(@"120000", away, @"away"), file(@"100644", good, @"good.txt"), file(@"160000", Sh(f, @"rev-parse HEAD"), @"module"), file(@"040000", below, @"sub")]);
    NSString *commit = RunGit(f, @[@"commit-tree", whole, @"-m", @"Trap"]), *top = [MGGitSpace pathOf:@"" in:git.place.root commit:commit called:@"trap"];
    MGGitSpace *space = [MGGitSpace at:top];
    NSError *error;
    NSArray<MGItem *> *list = [space list:top flat:NO cancelled:nil error:&error];
    EQUAL(NamesOf(list), (@[@"away", @"good.txt", @"module", @"sub"]));
    CHECK(Named(list, @"module")->ignored && ![space list:[top stringByAppendingPathComponent:@"module"] flat:NO cancelled:nil error:&error] && error);
    for (MGItem *it in [space list:top flat:YES cancelled:nil error:nil]) CHECK(![it->name isEqualToString:@"caught.txt"]);
    MakeFolder(@"git/deep/to");
    MakeFolder(@"git/outside");
    MGJob *job = Bring(@[[top stringByAppendingPathComponent:@"sub"], [top stringByAppendingPathComponent:@"away"], [top stringByAppendingPathComponent:@"good.txt"], [top stringByAppendingPathComponent:@".GIT"]], @"git/deep/to", NO, MGConflictReplace);
    CHECK(job.errorCount == 2, @"%lu: %@", job.errorCount, job.detail);   // "near" stays inside of what was copied
    EQUAL(NamesOf([MGDirectory list:P(@"git/deep/to") showHidden:YES error:nil]), (@[@"good.txt", @"sub"]));
    EQUAL(NamesOf([MGDirectory list:P(@"git/deep") showHidden:YES error:nil]), @[@"to"]);
    // A link in the way of a folder is not followed.
    [NSFileManager.defaultManager removeItemAtPath:P(@"git/deep/to/sub") error:nil];
    symlink(P(@"git/outside").fileSystemRepresentation, P(@"git/deep/to/sub").fileSystemRepresentation);
    job = Bring(@[[top stringByAppendingPathComponent:@"sub"]], @"git/deep/to", NO, MGConflictReplace);
    CHECK(job.errorCount == 1, @"%@", job.detail);
    CHECK(NamesOf([MGDirectory list:P(@"git/outside") showHidden:YES error:nil]).count == 0);
}

static void TestGitProjects(void) {
    NSString *key = @"testProjects", *f = @"git/project", *home = [P(@"git") stringByResolvingSymlinksInPath];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    MGProjects *mine = [[MGProjects alloc] initWithKey:key];
    NSArray *strange = @[@{ @"kind": @"site", @"server": @"x", @"path": @"/s" }, @"nonsense", @{ @"kind": @"git" }, @{ @"kind": @"git", @"path": @"relative" }, @{ @"kind": @"git", @"path": @"/b" }];
    [d setObject:strange forKey:key];
    CHECK(mine.repositories.count == 1 && [mine.repositories[0].name isEqualToString:@"b"]);
    [mine add:@"/a/blog"]; [mine add:@"/a/blog"];
    CHECK(mine.repositories.count == 2 && [mine has:@"/a/blog"] && ![mine has:@"/s"]);
    [mine remove:@"/b"]; [mine remove:@"/a/blog"]; [mine remove:@"/s"];
    EQUAL([d arrayForKey:key], [strange subarrayWithRange:NSMakeRange(0, 4)]);
    [d removeObjectForKey:key];

    MGGit *git = Repository(f);
    MGGitProgram *program = git.program;
    MGProjectState *(^state)(void) = ^{ return [MGProjectState of:git.place.root program:program]; };
    CHECK(state().kind == MGProjectKnown && !state().changes && !state().hasServer);
    Write(@"git/project/new.txt", @"1");
    CHECK(state().changes == 1);
    Program(@"git/project/.git/hooks/fsmonitor-watchman", @"exit 0");
    Sh(f, @"config core.fsmonitor .git/hooks/fsmonitor-watchman");
    CHECK(state().kind == MGProjectQuiet);   // nobody has trusted that yet, and nothing asks
    CHECK([MGProjectState of:home program:program].kind == MGProjectQuiet && [MGProjectState of:[home stringByAppendingPathComponent:@"moved"] program:program].kind == MGProjectGone);
}

static void TestGitFind(void) {
    NSString *f = @"git/find", *tiny = @"git/find/docs/x:y.txt";
    MGGit *git = Repository(f);
    NSString *root = git.place.root;
    [NSFileManager.defaultManager createDirectoryAtPath:P(@"git/find/docs") withIntermediateDirectories:YES attributes:nil error:nil];
    Write(tiny, @"Żółw idzie\nnic\n  a żÓŁW stoi\n");
    Write(@"git/find/.gitignore", @"*.log\n");
    Sh(f, @"add .");
    Sh(f, @"commit -qm Second");
    Write(@"git/find/docs/new.txt", @"żółw\n");
    Write(@"git/find/passed.log", @"żółw\n");
    Write(tiny, @"żółw\n");
    NSString *past = [MGGitSpace pathOf:@"" in:root commit:[RunGit(f, @[@"rev-parse", @"HEAD"]) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] called:@"main"];
    [MGSpaces kind:@"git:" made:^id<MGSpace>(NSString *key) { return [MGGitSpace new:key]; }];
    MGGitSpace.opens = ^MGGit *(NSString *r) { return git; };
    __block NSError *error;
    NSString *(^ask)(NSString *, NSString *, NSString *, NSUInteger) = ^(NSString *text, NSString *name, NSString *in, NSUInteger most) {
        NSMutableArray *all = [NSMutableArray array];
        NSError *e;
        BOOL good = [MGGitFind find:text name:name in:in git:git most:most stop:nil found:^(NSArray<MGGitHit *> *hits) {
            for (MGGitHit *h in hits) {
                NSString *path = [h.item.path substringFromIndex:in.length + 1];
                [all addObject:h.line ? [NSString stringWithFormat:@"%@:%lu:%lu:%@[%@]", path, h.line, h.column, h.text, [h.text substringWithRange:h.found]] : path];
            }
        } error:&e];
        error = e;
        return good ? [all componentsJoinedByString:@"|"] : [@"error " stringByAppendingFormat:@"%@ %@", e.localizedDescription, e.gitDetails];
    };
    NSString *docs = [root stringByAppendingPathComponent:@"docs"], *pastDocs = [past stringByAppendingPathComponent:@"docs"];
    EQUAL(ask(@"żółw", @"", root, 99), @"docs/new.txt:1:1:żółw[żółw]|docs/x:y.txt:1:1:żółw[żółw]");
    EQUAL(ask(@"żółw", @"", past, 99), @"docs/x:y.txt:1:1:Żółw idzie[Żółw]|docs/x:y.txt:3:5:a żÓŁW stoi[żÓŁW]");
    EQUAL(ask(@"żółw", @"", past, 1), @"docs/x:y.txt:1:1:Żółw idzie[Żółw]");
    EQUAL(ask(@"nic", @"", pastDocs, 99), @"x:y.txt:2:1:nic[nic]");
    EQUAL(ask(@"żółw", @"new", docs, 99), @"new.txt:1:1:żółw[żółw]");
    EQUAL(ask(@"--not-there", @"", root, 99), @"");
    EQUAL(ask(@"", @"*.txt", docs, 99), @"new.txt|x:y.txt");
    EQUAL(ask(@"", @"log", root, 99), @"");
    EQUAL(ask(@"", @"*.txt", past, 99), @"a.txt|docs/x:y.txt");
    EQUAL(ask(@"", @"", root, 2), @"docs/new.txt|.gitignore");
    // Signs that mean something to a search are only signs here.
    Write(@"git/find/signs.txt", @"a.*[b]+(c|d)\\{2}^$ straße\nabbbc\n");
    for (NSString *part in @[@"a.*[b]+(c|D)\\{2}^$", @"[B]", @"\\{2}", @"^$", @"STRAßE", @".*"]) EQUAL([ask(part, @"signs", root, 99) componentsSeparatedByString:@":"][1], @"1");
    CHECK([ask(@"b+", @"signs", root, 99) length] == 0);
    // What was deleted is not found, and neither is what is no text.
    [NSFileManager.defaultManager removeItemAtPath:P(tiny) error:nil];
    EQUAL(ask(@"", @"x:y", root, 99), @"");
    [[NSData dataWithBytes:"needle\0needle" length:13] writeToFile:P(@"git/find/raw.bin") atomically:NO];
    EQUAL(ask(@"needle", @"", root, 99), @"");
    // Only a part of a long line is shown.
    NSString *much = [@"" stringByPaddingToLength:3 << 20 withString:@"ab " startingAtIndex:0];
    Write(@"git/find/long.txt", [NSString stringWithFormat:@"\t%@needle%@\nneedle\n", [much substringToIndex:900], much]);
    __block NSArray<MGGitHit *> *hits = @[];
    CHECK([MGGitFind find:@"NEEDLE" name:nil in:root git:git most:99 stop:nil found:^(NSArray *some) { hits = [hits arrayByAddingObjectsFromArray:some]; } error:nil]);
    CHECK(hits.count == 2 && hits[0].text.length == 301 && [hits[0].text hasPrefix:@"…"] && [[hits[0].text substringWithRange:hits[0].found] isEqualToString:@"needle"] && hits[0].column == 902 && hits[1].line == 2);
    // Many, and an end in the middle.
    Write(@"git/find/many.txt", [@"" stringByPaddingToLength:9 * 200000 withString:@"one line\n" startingAtIndex:0]);
    __block NSUInteger count = 0;
    CFAbsoluteTime begun = CFAbsoluteTimeGetCurrent();
    CHECK([MGGitFind find:@"line" name:nil in:root git:git most:5000 stop:nil found:^(NSArray *some) { count += some.count; } error:nil] && count == 5000);
    printf("5000 of 200000 lines: %.0f ms\n", (CFAbsoluteTimeGetCurrent() - begun) * 1000);
    CHECK(CFAbsoluteTimeGetCurrent() - begun < 2);
    CHECK(![MGGitFind find:@"line" name:nil in:root git:git most:5000 stop:^{ return YES; } found:^(NSArray *some) {} error:&error] && error);
    MGGitSpace.opens = nil;
    CHECK(![MGGitFind find:@"line" name:nil in:P(@"git") git:nil most:5000 stop:nil found:^(NSArray *some) {} error:&error] && error);
}

static void TestGitBlame(void) {
    NSString *f = @"git/blame", *file = @"git/blame/a b.txt";
    MGGit *git = Repository(f);
    NSString *root = git.place.root;
    Write(file, @"one\ntwo\n");
    Sh(f, @"add .");
    RunGit(f, @[@"commit", @"-qm", @"Żółw: first"]);
    NSString *first = [RunGit(f, @[@"rev-parse", @"HEAD"]) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    // Another person; a line with other spaces stays with the first one.
    Write(file, @"one\n  two\n\tthree\nfour\n");
    RunGit(f, @[@"-c", @"user.name=Ola Żak", @"-c", @"user.email=ola@example.com", @"commit", @"-qam", @"Second"]);
    Write(file, @"zero\none\n  two\n\tthree\nfour");
    NSString *path = [root stringByAppendingPathComponent:@"a b.txt"];
    NSError *error;
    MGGitBlame *b = [MGGitBlame of:path git:git error:&error];
    CHECK(b.count == 5 && ![b commitOf:0] && ![b commitOf:5] && ![b commitOf:NSNotFound]);
    EQUAL([b commitOf:1].identifier, first);
    EQUAL([b commitOf:1].subject, @"Żółw: first");
    CHECK([b commitOf:1] == [b commitOf:2] && [b commitOf:3] == [b commitOf:4] && [b commitOf:1].time > 1000000000);
    EQUAL([b commitOf:3].author.precomposedStringWithCanonicalMapping, @"Ola Żak");
    EQUAL([b commitOf:3].mail, @"ola@example.com");
    // As it was in the past.
    MGGitSpace.opens = ^MGGit *(NSString *r) { return git; };
    b = [MGGitBlame of:[MGJoined([MGGitSpace pathOf:@"" in:root commit:first called:@"main"], @"a b.txt") copy] git:nil error:&error];
    CHECK(b.count == 2 && [[b commitOf:1].identifier isEqualToString:first]);
    MGGitSpace.opens = nil;
    // What Git does not know.
    Write(@"git/blame/new.txt", @"new\n");
    CHECK(![MGGitBlame of:[root stringByAppendingPathComponent:@"new.txt"] git:git error:&error]);
    EQUAL(error.localizedDescription, L(@"Git does not keep any version of this file yet."));
    CHECK(![MGGitBlame of:P(@"git/elsewhere.txt") git:git error:&error] && error);
    MGGit *empty = Repository(@"git/blame-empty");
    (void)empty;
    CHECK([MGGitBlame parse:[NSData data]].count == 0 && [MGGitBlame parse:[@"\tx\n\n\n000 1" dataUsingEncoding:NSUTF8StringEncoding]].count == 1);
}

static void TestGitClone(void) {
    MGGitWrong wrong;
    for (NSString *good in @[@"https://github.com/a/b.git", @"https://me@example.com/b", @"ssh://git@host:22/a/b", @"git@github.com:a/b.git"]) { EQUAL([MGGitClone address:good wrong:&wrong], good); CHECK(!wrong); }
    EQUAL([MGGitClone address:@" git clone 'https://github.com/a/b' \n" wrong:NULL], @"https://github.com/a/b");
    for (NSString *bad in @[@"", @"ext::sh -c touch", @"--upload-pack=x", @"-u", @"file:///etc", @"/tmp/x", @"http://a/b", @"git://a/b", @"https://a", @"https://-x/b", @"me@-oProxy:b", @"a:b", @"https://a/b c", @"fd::17/foo", @"https://a/x::y", @"@h:x", @"https:///x"])
        CHECK(![MGGitClone address:bad wrong:&wrong] && wrong == MGGitNoAddress, @"%@", bad);
    for (NSString *open in @[@"https://me:secret@example.com/b", [NSString stringWithFormat:@"https://ghp_%@@github.com/a/b", [@"" stringByPaddingToLength:36 withString:@"a1B2" startingAtIndex:0]]])
        CHECK(![MGGitClone address:open wrong:&wrong] && wrong == MGGitHasPassword, @"%@", open);
    EQUAL([MGGitClone nameOf:@"https://github.com/a/b.git/"], @"b");
    EQUAL([MGGitClone nameOf:@"git@h:b.git"], @"b");
    EQUAL([MGGitClone nameOf:@"https://h/a/.."], @"");
    CHECK([MGGitClone isLikely:@"https://github.com/a/b"] && [MGGitClone isLikely:@"git@h:b"] && ![MGGitClone isLikely:@"https://github.com/a/b/issues"] && ![MGGitClone isLikely:@"https://example.com/a/b"] && ![MGGitClone isLikely:nil]);

    // A server on this Mac: a program called ssh that starts what Git asks for right here.
    NSString *source = Repository(@"git/clone/source").place.root, *tools = P(@"git/clone/tools"), *path = NSProcessInfo.processInfo.environment[@"PATH"];
    MGGitProgram *program = MGGitProgram.find;
    Write(@"git/clone/tools/ssh", [NSString stringWithFormat:@"#!/bin/sh\nfor last; do :; done\ncase \"$*\" in *denied*) echo 'me@denied: Permission denied (publickey).' >&2; exit 255;; *slow*) exec sleep 20;; esac\neval \"exec %@/$last\"\n", program.path.stringByDeletingLastPathComponent]);
    chmod(P(@"git/clone/tools/ssh").fileSystemRepresentation, 0755);
    setenv("PATH", [NSString stringWithFormat:@"%@:%@", tools, path].UTF8String, 1);
    NSString *to = P(@"git/clone/new: ż");
    NSError *error;
    __block NSUInteger steps = 0;
    __block NSError *failure;
    BOOL (^get)(NSString *, MGGitStop) = ^BOOL(NSString *address, MGGitStop stop) {
        NSError *e;
        BOOL done = [MGGitClone clone:address to:to program:program stop:stop progress:^(MGGitStep step, int percent) { steps++; } error:&e];
        failure = e;
        return done;
    };
    CHECK(get([@"me@test:" stringByAppendingString:source], nil), @"%@", failure.gitDetails);
    CHECK(steps > 0);
    EQUAL([MGGitPlace find:to].root.stringByStandardizingPath.precomposedStringWithCanonicalMapping, to.stringByStandardizingPath.precomposedStringWithCanonicalMapping);
    EQUAL(Sh(@"git/clone/new: ż", @"rev-parse HEAD"), Sh(@"git/clone/source", @"rev-parse HEAD"));
    // What is there stays as it is.
    CHECK(!get([@"me@test:" stringByAppendingString:source], nil) && [MGGitPlace find:to]);
    [NSFileManager.defaultManager removeItemAtPath:to error:nil];
    // When it does not work out nothing is left.
    CHECK(!get(@"me@denied:/x", nil) && failure.code == MGGitLogin && ![MGFileOps exists:to], @"%@", failure);
    CHECK(!get(source, nil) && ![MGFileOps exists:to]);   // a folder of this Mac is no server
    CHECK(!get(@"ext::touch %GMARK", nil) && ![MGFileOps exists:to]);
    CFAbsoluteTime begun = CFAbsoluteTimeGetCurrent();
    CHECK(!get(@"me@slow:/x", ^BOOL { return CFAbsoluteTimeGetCurrent() - begun > 0.3; }) && failure.code == MGGitCancelled && ![MGFileOps exists:to]);
    CHECK(CFAbsoluteTimeGetCurrent() - begun < 6);

    // Submodules are not brought by themselves, and only from servers.
    Sh(@"git/clone/source", [NSString stringWithFormat:@"-c protocol.file.allow=always submodule --quiet add me@test:%@ inside", Repository(@"git/clone/part").place.root]);
    Sh(@"git/clone/source", @"commit -qm Parts");
    CHECK(get([@"me@test:" stringByAppendingString:source], nil), @"%@", failure.gitDetails);
    MGGit *git = [[MGGit alloc] initWithPlace:[MGGitPlace find:to] program:program trust:MGGitTrust.shared];
    CHECK(git.hasSubmodules && ![[NSFileManager.defaultManager contentsOfDirectoryAtPath:[to stringByAppendingPathComponent:@"inside"] error:nil] count]);
    CHECK([git getSubmodules:nil progress:nil error:&error], @"%@", error.gitDetails);
    CHECK([[NSFileManager.defaultManager contentsOfDirectoryAtPath:[to stringByAppendingPathComponent:@"inside"] error:nil] count] > 1);
    setenv("PATH", path.UTF8String, 1);

    // A new one, with the files that are there.
    Write(@"git/clone/begun: ż/file", @"mine");
    NSString *folder = P(@"git/clone/begun: ż"), *taken;
    CHECK([MGGitClone create:folder program:program taken:&taken error:&error] && !taken, @"%@", error.gitDetails);
    BOOL detached;
    EQUAL([[MGGitPlace find:folder] head:&detached], @"main");
    EQUAL(Read(@"git/clone/begun: ż/file"), @"mine");
    CHECK(![MGGitClone create:folder program:program taken:&taken error:&error] && [taken isEqualToString:[MGGitPlace find:folder].root]);
    CHECK(![[[MGGit alloc] initWithPlace:[MGGitPlace find:folder] program:program trust:MGGitTrust.shared] hasSubmodules]);
}

static void TestGitDaily(void) {
    TestGitClone();
    TestGitFind();
    TestGitBlame();
    TestGitProjects();
    TestGitUndo(); TestGitUndoServer(); TestGitUndoChain(); TestGitParts(); TestGitAmend(); TestGitCare(); TestGitShelf(); TestGitSpace(); TestGitSpaceTraps();
}
