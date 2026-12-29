// Tests of the line for commands: what runs at all, what a command takes away, how it comes back, suggestions, colours.
#import "MGGitTyped.h"
#import "MGGitSuggest.h"
#import "MGGitScreen.h"

static NSString *WordsOf(NSString *text) { unichar sign; NSArray *words = MGGitWordsIn(text, &sign); return words ? [words componentsJoinedByString:@"|"] : sign ? [NSString stringWithFormat:@"sign %C", sign] : @"open"; }
static MGGitOptions *OptionsIn(NSString *command, NSString *text) { return [MGGitOptions of:MGGitWordsIn(text, NULL) command:command]; }

static void TestGitWordsOfALine(void) {
    EQUAL(WordsOf(@"git  commit -m 'a b' \"c \\\" $x\" d\\ e ''"), @"commit|-m|a b|c \" $x|d e|");
    EQUAL(WordsOf(@"log -- '*.txt' *.md"), @"log|--|*.txt|*.md");
    for (NSArray *c in @[@[@"status; touch x", @";"], @[@"log | sh", @"|"], @[@"log $(id)", @"$"], @[@"log `id`", @"`"], @[@"a & b", @"&"], @[@"log > x", @">"], @[@"a\nb", @"\n"]])
        EQUAL(WordsOf(c[0]), ([@"sign " stringByAppendingString:c[1]]));
    EQUAL(WordsOf(@"commit -m 'a"), @"open"); EQUAL(WordsOf(@"a \\"), @"open");
    for (NSString *word in @[@"a b", @"it's", @"", @"$x", @"zażółć.txt", @"-x", @"日本 語"]) EQUAL(WordsOf([@"x " stringByAppendingString:MGGitQuoted(word)]), ([@"x|" stringByAppendingString:word]));

    CHECK([OptionsIn(@"clean", @"-fdx") has:@"f" or:@"--force"] && [OptionsIn(@"clean", @"--forc") has:@"f" or:@"--force"] && ![OptionsIn(@"commit", @"-mfix") has:@"f" or:@""]);
    EQUAL([OptionsIn(@"commit", @"-am fix x") value:@"-m --message"], @"fix");
    EQUAL([OptionsIn(@"commit", @"-am fix x").plain componentsJoinedByString:@"|"], @"x");
    EQUAL([OptionsIn(@"restore", @"--source HEAD~1 a").plain componentsJoinedByString:@"|"], @"a");
    EQUAL([OptionsIn(@"restore", @"--source=HEAD~1 a") value:@"-s --source"], @"HEAD~1");
    EQUAL([OptionsIn(@"checkout", @"main -- a b").paths componentsJoinedByString:@"|"], @"a|b");

    for (NSArray *c in @[@[@"", @1, @"", @""], @[@"sw", @1, @"", @"sw"], @[@"git", @0, @"", @"git"], @[@"git sw", @1, @"", @"sw"], @[@"switch ", @3, @"switch", @""], @[@"log --al", @2, @"log", @"--al"],
                         @[@"checkout -- a", @8, @"checkout", @"a"], @[@"add 'my f", @8, @"add", @"my f"], @[@"push ", @5, @"push", @""], @[@"push origin ma", @6, @"push", @"ma"], @[@"stash pop ", @7, @"stash", @""],
                         @[@"commit -m 'a b", @0, @"commit", @"a b"]]) {
        MGGitTypingAt *t = [MGGitTypingAt in:c[0]];
        if (![c[0] hasPrefix:@"commit"]) CHECK(t.wanted == [c[1] integerValue], @"%@: %ld", c[0], (long)t.wanted);
        EQUAL(t.command, c[2]); EQUAL(t.word, c[3]);
    }
}

static NSString *Look(MGGitInk l) { return [NSString stringWithFormat:@"%d%@%@%@", l.color, l.isBold ? @"b" : @"", l.isDim ? @"d" : @"", l.isReversed ? @"r" : @""]; }
static NSString *Colors(NSArray<NSString *> *parts) {
    MGGitScreen *screen = [MGGitScreen new];
    for (NSString *part in parts) { NSData *d = Bytes(part); [screen add:d.bytes length:d.length]; }
    [screen finish];
    NSMutableArray *all = [NSMutableArray array];
    for (MGGitPrinted *p in [screen take:NSUIntegerMax cut:NULL]) [all addObject:[NSString stringWithFormat:@"%@(%@)", p.text, Look(p.look)]];
    return [all componentsJoinedByString:@" "];
}
static void TestGitScreen(void) {
    EQUAL(Colors(@[@"\x1b[33mab", @"c\x1b[m d\x1b[1;32me\x1b[0m\n"]), @"abc(3)  d(-1) e\n(2b)");
    EQUAL(Colors(@[@"\x1b[38;5;196mx\x1b[38;2;10;200;10my\x1b[48;5;1mz"]), @"x(1) yz(2)");
    EQUAL(Colors(@[@"a\x1b]0;title\ab\x1b]8;;http://x\x1b\\c\x1b[2Jd\x1b[10;10He\x1b" @"cf\x1b(Bg\bh\u202ei"]), @"abcdefghi(-1)");
    EQUAL(Colors(@[@"a\x1bP1;2|evil\x1b\\b\x1b]0;never ends"]), @"ab(-1)");
    EQUAL(Colors(@[@"10%\r50%\rdone\r\nnext"]), @"done\n(-1) next(-1)");
    EQUAL(Colors(@[@"To https://user:secret@example.com/x.git"]), @"To https://example.com/x.git(-1)");
    EQUAL(Colors(@[@"ż\tó"]), @"ż\tó(-1)");
    CHECK(Colors(@[[@"" stringByPaddingToLength:100000 withString:@"x" startingAtIndex:0]]).length == 4001 + 4);
    // A name whose bytes come in two parts.
    MGGitScreen *screen = [MGGitScreen new];
    [screen add:"\xc5" length:1]; [screen add:"\xbc\n" length:2];
    EQUAL([screen take:9 cut:NULL].firstObject.text, @"ż\n");
    // Only the end is kept.
    char line[128];
    BOOL cut;
    NSDate *start = NSDate.date;
    for (int i = 0; i < 1000000; i++) { int n = snprintf(line, sizeof line, "\x1b[33mline %d\x1b[m with some more words in it\n", i); [screen add:line length:n]; }
    CHECK(screen.waiting <= MGGitScreen.most && screen.waiting > MGGitScreen.most / 2);
    NSArray<MGGitPrinted *> *all = [screen take:NSUIntegerMax cut:&cut];
    CHECK(cut && !screen.waiting && [all.lastObject.text hasSuffix:@" with some more words in it\n"], @"%@", all.lastObject.text);
    printf("a million lines with colours: %.0f ms\n", -start.timeIntervalSinceNow * 1000);
}

#pragma mark - With repositories

static MGGitVerdict Judge(MGGit *git, NSString *line, MGGitTyped **typed) {
    NSError *error;
    MGGitVerdict verdict = [git judge:MGGitWordsIn(line, NULL) names:[git names:nil] typed:typed word:NULL like:NULL error:&error];
    CHECK(verdict != MGGitVerdictNone, @"%@: %@", line, error);
    return verdict;
}
static NSString *Within(MGGit *git, NSString *folder) { return folder.length ? [git.place.root stringByAppendingPathComponent:folder] : git.place.root; }
/// What the program would ask about a line.
static MGGitLoss *Lost(MGGit *git, NSString *folder, NSString *line) {
    MGGitTyped *typed;
    NSError *error;
    CHECK(Judge(git, line, &typed) == MGGitVerdictRun, @"%@ does not run", line);
    MGGitLoss *loss = [git lossOf:typed within:Within(git, folder) error:&error];
    CHECK(!error, @"%@: %@", line, error);
    return loss;
}
/// Runs a line after a yes to every question.
static int Type(MGGit *git, NSString *folder, NSString *line, NSString **said) {
    MGGitTyped *typed;
    NSError *error;
    CHECK(Judge(git, line, &typed) == MGGitVerdictRun, @"%@ does not run", line);
    NSMutableData *output = [NSMutableData data];
    MGGitLoss *loss = [git lossOf:typed within:Within(git, folder) error:nil];
    int code = [git run:typed within:Within(git, folder) agreed:loss stop:nil received:^(const char *bytes, NSUInteger length) { [output appendBytes:bytes length:length]; } error:&error];
    CHECK(code >= 0, @"%@: %@ %@", line, error, error.gitDetails);
    if (said) *said = MGUTF8(output);
    return code;
}
static NSString *FilesOf(MGGitLoss *loss) { return [loss.files componentsJoinedByString:@"|"].precomposedStringWithCanonicalMapping; }
static NSString *SubjectsOf(MGGitLoss *loss) { return [[loss.commits valueForKey:@"subject"] componentsJoinedByString:@"|"]; }
static void UndoTyped(MGGit *git, NSString *line) {
    NSError *error;
    CHECK([git undo:LastPoint(git, MGGitWayFree) message:NULL error:&error], @"%@: %@ %@", line, error, error.gitDetails);
}
static void Agree(MGGit *git) { NSError *error; if (![git check:YES error:&error]) [git trust:error.gitFound]; }
static NSString *Text(NSString *path) { return [NSString stringWithContentsOfFile:P(path) encoding:NSUTF8StringEncoding error:nil] ?: @""; }

static void TestOnlyGitRuns(void) {
    MGGit *git = Repository(@"git/typed");
    NSString *f = @"git/typed", *evil = Program(@"git/evil.sh", @"");
    RunGit(f, @[@"config", @"alias.st", @"status --short"]); RunGit(f, @[@"config", @"alias.twice", @"st -b"]);
    RunGit(f, @[@"config", @"alias.evil", [@"!" stringByAppendingString:evil]]); Sh(f, @"config alias.cc commit"); Sh(f, @"config alias.ring gnir"); Sh(f, @"config alias.gnir ring");
    NSError *error;
    CHECK(![git names:&error] && error.code == MGGitNotTrusted, @"%@", error);
    Agree(git);
    MGGitTyped *typed;
    CHECK(Judge(git, @"twice", &typed) == MGGitVerdictRun);
    EQUAL([typed.words componentsJoinedByString:@" "], @"status --short -b");
    CHECK(Judge(git, @"evil", NULL) == MGGitVerdictPrograms && Judge(git, @"cc", NULL) == MGGitVerdictEditor && Judge(git, @"ring", NULL) == MGGitVerdictNothing && Judge(git, @"", NULL) == MGGitVerdictNothing);
    for (NSString *line in @[@"-c core.pager=x log", @"-C /tmp status", @"--git-dir=/x status", @"--work-tree /x status", @"--exec-path=/x status"]) CHECK(Judge(git, line, NULL) == MGGitVerdictRefused, @"%@", line);
    for (NSString *line in @[@"commit", @"commit -a", @"commit --amend", @"commit -m x -e", @"rebase -i HEAD~3", @"rebase --inter", @"tag -a v1", @"config --edit", @"config -e", @"notes edit", @"branch --edit-description",
                             @"merge --edit x"]) CHECK(Judge(git, line, NULL) == MGGitVerdictEditor, @"%@", line);
    for (NSString *line in @[@"add -p", @"add -i", @"checkout -p", @"restore -p", @"reset -p", @"stash -p", @"stash push --patch", @"commit -p", @"clean -i", @"mergetool", @"difftool"])
        CHECK(Judge(git, line, NULL) == MGGitVerdictAsks, @"%@", line);
    for (NSString *line in @[@"gui", @"gitk", @"citool", @"send-email", @"instaweb", @"daemon", @"bisect run make", @"submodule foreach ls", @"rebase --exec ls x", @"rebase -x ls x", @"filter-branch", @"grep -Oless x",
                             @"fetch --upload-pack=x", @"push --receive-pack x origin", @"clone -u x y"]) CHECK(Judge(git, line, NULL) == MGGitVerdictPrograms, @"%@", line);
    for (NSString *line in @[@"commit -m x", @"commit -am x", @"commit --amend --no-edit", @"commit --help", @"rebase --continue", @"tag v1", @"tag -am x v1", @"--version", @"log -p", @"stash", @"clean -n", @"config --list"])
        CHECK(Judge(git, line, NULL) == MGGitVerdictRun, @"%@", line);
    NSString *word, *like;
    MGGitNames *names = [git names:nil];
    CHECK(([git judge:@[@"comit", @"-m", @"x"] names:names typed:NULL word:&word like:&like error:nil] == MGGitVerdictNoSuch));
    EQUAL(word, @"comit"); EQUAL(like, @"commit");
    CHECK([git judge:@[@"qqqqqqqq"] names:[git names:nil] typed:NULL word:&word like:&like error:nil] == MGGitVerdictNoSuch && !like, @"%@", like);
    CHECK(!HasRun());

    NSString *said;
    CHECK(Type(git, @"", @"status", &said) == 0 && MGHas(said, @"nothing to commit"), @"%@", said);
    Write(@"git/typed/sub/b.txt", @"x");
    CHECK(Type(git, @"sub", @"status --short .", &said) == 0 && MGHas(said, @"./") && MGHas(said, @"\x1b["), @"%@", said);
    CHECK(Type(git, @"", @"log nothing-such", &said) == 128 && MGHas(said, @"fatal:"), @"%@", said);
    // Something that asks for an editor in spite of it all fails and does not wait.
    MGGitTyped *sly;
    CHECK(Type(git, @"", @"-p revert --no-edit HEAD", NULL) == 0 && Type(git, @"", @"reset --hard HEAD~1", NULL) == 0);
    sly = [[MGGitTyped alloc] initWith:@[@"commit", @"--amend"] name:0];
    CHECK([git run:sly within:git.place.root agreed:nil stop:nil received:nil error:&error] > 0, @"%@", error);
    CHECK([git optionsOf:@"diff" names:[git names:nil]].count > 50 && ![git optionsOf:@"evil" names:[git names:nil]].count && !HasRun());
    // A wish to stop ends helpers as well.
    __block BOOL stop = NO;
    NSDate *start = NSDate.date;
    Judge(git, @"cat-file --batch-all-objects --batch", &sly);
    CHECK([git run:sly within:git.place.root agreed:nil stop:^BOOL { return stop; } received:^(const char *b, NSUInteger n) { stop = YES; usleep(200000); } error:&error] >= -1 && -start.timeIntervalSinceNow < 5);
}

static void TestLostChanges(void) {
    MGGit *git = Repository(@"git/discard");
    NSString *f = @"git/discard", *a = @"git/discard/a.txt", *b = @"git/discard/sub/b.txt";
    NSString *old = Text(a);
    Write(b, @"b\n");
    Sh(f, @"add ."); Sh(f, @"commit -qm Second");
    void (^change)(void) = ^{ Write(a, @"changed\n"); Write(b, @"prepared\n"); Sh(f, @"add sub/b.txt"); Write(b, @"prepared and changed\n"); };
    change();
    RunGit(f, @[@"config", @"alias.back", @"reset --hard"]);
    Agree(git);
    for (NSString *line in @[@"reset --hard", @"reset --har", @"back", @"checkout -f", @"switch -f main", @"switch --discard-changes main", @"checkout --force main"]) {
        MGGitLoss *loss = Lost(git, @"", line);
        EQUAL(FilesOf(loss), @"a.txt|sub/b.txt");
        CHECK(loss.canUndo && loss.danger == MGGitDangerDiscard, @"%@", line);
        CHECK(Type(git, @"", line, NULL) == 0, @"%@", line);
        CHECK([Text(a) isEqualToString:old] && [Text(b) isEqualToString:@"b\n"], @"%@", line);
        UndoTyped(git, line);
        CHECK([Text(a) isEqualToString:@"changed\n"] && [Text(b) isEqualToString:@"prepared and changed\n"], @"%@: %@ %@", line, Text(a), Text(b));
        EQUAL(RunGit(f, @[@"show", @":sub/b.txt"]), @"prepared");
    }
    for (NSArray<NSString *> *c in @[@[@"", @"checkout -- a.txt", @"a.txt"], @[@"", @"checkout a.txt", @"a.txt"], @[@"", @"checkout .", @"a.txt|sub/b.txt"], @[@"sub", @"checkout .", @"sub/b.txt"], @[@"sub", @"restore b.txt", @"sub/b.txt"],
                                      @[@"", @"restore '*.txt'", @"a.txt|sub/b.txt"], @[@"", @"restore --source HEAD~1 a.txt", @"a.txt"], @[@"", @"restore -SW .", @"a.txt|sub/b.txt"], @[@"", @"checkout HEAD -- sub", @"sub/b.txt"]]) {
        EQUAL(FilesOf(Lost(git, c[0], c[1])), c[2]);
        NSString *x = Text(a), *y = Text(b);
        CHECK(Type(git, c[0], c[1], NULL) == 0, @"%@", c[1]);
        CHECK(![x isEqualToString:Text(a)] || ![y isEqualToString:Text(b)], @"%@", c[1]);
        UndoTyped(git, c[1]);
        CHECK([x isEqualToString:Text(a)] && [y isEqualToString:Text(b)], @"%@", c[1]);
        EQUAL(RunGit(f, @[@"show", @":sub/b.txt"]), @"prepared");
    }
    for (NSString *line in @[@"restore --staged a.txt", @"status", @"checkout main", @"switch main", @"reset", @"reset -- a.txt", @"checkout -b other", @"diff", @"stash list"]) CHECK(!Lost(git, @"", line), @"%@", line);
    // Commits that leave the branch.
    MGGitLoss *loss = Lost(git, @"", @"reset --hard HEAD~1");
    EQUAL(SubjectsOf(loss), @"Second"); EQUAL(FilesOf(loss), @"a.txt|sub/b.txt");
    Type(git, @"", @"reset --hard HEAD~1", NULL);
    CHECK(!THERE(b));
    UndoTyped(git, @"reset --hard HEAD~1");
    CHECK([Text(a) isEqualToString:@"changed\n"] && [Text(b) isEqualToString:@"prepared and changed\n"]);
    // A file that Git does not know and would write over goes to the Trash, and comes back when the command fails.
    Sh(f, @"stash -q"); Sh(f, @"switch -qc bare"); Sh(f, @"rm -q sub/b.txt"); Sh(f, @"commit -qm Without");
    Write(b, @"not known\n");
    EQUAL([Lost(git, @"", @"checkout main -- sub").covered componentsJoinedByString:@"|"], @"sub/b.txt");
    EQUAL([Lost(git, @"", @"reset --hard main").covered componentsJoinedByString:@"|"], @"sub/b.txt");
    Type(git, @"", @"checkout main -- sub", NULL);
    EQUAL(Text(b), @"b\n");
    Sh(f, @"reset -q --hard"); Sh(f, @"switch -q main"); Sh(f, @"stash pop -q --index");
    // Something else was written there since then.
    Type(git, @"", @"reset --hard", NULL);
    Write(a, @"newer\n");
    LastPoint(git, MGGitWayChanged);
    // A yes is only good for what was shown.
    MGGitTyped *typed;
    Judge(git, @"reset --hard", &typed);
    MGGitLoss *seen = Lost(git, @"", @"reset --hard");
    Write(b, @"more\n");
    NSError *error;
    CHECK([git run:typed within:git.place.root agreed:seen stop:nil received:nil error:&error] == -1 && error.code == MGGitMeanwhile, @"%@", error);
    CHECK([git run:typed within:git.place.root agreed:nil stop:nil received:nil error:&error] == -1);
    EQUAL(Text(a), @"newer\n");
}

static void TestDeletedFiles(void) {
    MGGit *git = Repository(@"git/clean");
    NSString *f = @"git/clean";
    Write(@"git/clean/.gitignore", @"*.tmp\n");
    Sh(f, @"add ."); Sh(f, @"commit -qm Ignore");
    Write(@"git/clean/sub/new file.txt", @"x"); Write(@"git/clean/zażółć \"x\".txt", @"x"); Write(@"git/clean/x.tmp", @"x");
    RunGit(f, @[@"config", @"alias.wipe", @"clean -fd"]);
    Agree(git);
    for (NSString *line in @[@"clean -fd", @"clean -df", @"clean --force -d", @"clean --forc -d", @"wipe"]) {
        MGGitLoss *loss = Lost(git, @"", line);
        EQUAL(FilesOf(loss), @"sub|zażółć \"x\".txt");
        CHECK(!loss.canUndo && !loss.isUnknown && loss.danger == MGGitDangerClean, @"%@", line);
    }
    EQUAL(FilesOf(Lost(git, @"", @"clean -fdx")), @"sub|x.tmp|zażółć \"x\".txt");
    EQUAL(FilesOf(Lost(git, @"sub", @"clean -fd")), @"sub/new file.txt");
    CHECK(!Lost(git, @"", @"clean -nfd") && !Lost(git, @"", @"clean -d") && Lost(git, @"", @"clean -fdq").isUnknown);
    CHECK(Type(git, @"", @"clean -fdq", NULL) == 0 && !THERE(@"git/clean/sub") && THERE(@"git/clean/x.tmp"));
    MGGitLoss *loss = Lost(git, @"", @"rm a.txt");
    CHECK(loss.danger == MGGitDangerRemove && !Lost(git, @"", @"rm --cached a.txt") && !Lost(git, @"", @"rm none.txt"));
    EQUAL(FilesOf(loss), @"a.txt");
    for (NSString *line in @[@"reflog expire --expire=now --all", @"gc --prune=now", @"prune", @"update-ref -d refs/heads/x"]) CHECK(Lost(git, @"", line).danger == MGGitDangerRescue, @"%@", line);
    CHECK(!Lost(git, @"", @"gc") && Lost(git, @"", @"checkout --pathspec-from-file=x").isUnknown);
}

static void TestLostCommits(void) {
    Sh(@"git", @"init -q --bare lines.git");
    MGGit *git = Repository(@"git/commits");
    NSString *f = @"git/commits", *a = @"git/commits/a.txt";
    Sh(f, @"remote add origin ../lines.git"); Sh(f, @"push -qu origin main");
    void (^record)(NSString *) = ^(NSString *text) { Write(a, text); RunGit(f, @[@"commit", @"-qam", text]); };
    NSString *(^at)(NSString *) = ^(NSString *name) { return RunGit(f, @[@"rev-parse", name]); };
    Sh(f, @"switch -qc side"); record(@"Only here"); Sh(f, @"tag -am Words v1"); record(@"Newest"); Sh(f, @"push -qu origin side"); record(@"Not sent");
    NSString *side = at(@"side");
    Sh(f, @"switch -q main");
    Agree(git);
    for (NSString *line in @[@"branch -D side", @"branch -d -f side", @"branch --delete --force side", @"branch -df side"]) {
        MGGitLoss *loss = Lost(git, @"", line);
        EQUAL(SubjectsOf(loss), @"Not sent");
        CHECK(loss.danger == MGGitDangerBranch && Type(git, @"", line, NULL) == 0, @"%@", line);
        CHECK(![git.place.config upstreamOf:@"side" remote:NULL name:NULL]);
        UndoTyped(git, line);
        NSString *remote, *name;
        EQUAL(at(@"side"), side);
        CHECK([git.place.config upstreamOf:@"side" remote:&remote name:&name] && [remote isEqualToString:@"origin"] && [name isEqualToString:@"side"]);
    }
    for (NSString *line in @[@"branch -f side main", @"branch -M main side", @"checkout -B side", @"switch -C side"]) {
        EQUAL(SubjectsOf(Lost(git, @"", line)), @"Not sent");
        CHECK(Type(git, @"", line, NULL) == 0, @"%@", line);
        UndoTyped(git, line);
        EQUAL(at(@"side"), side); EQUAL(RunGit(f, @[@"branch", @"--show-current"]), @"main");
    }
    NSString *tag = at(@"v1");
    EQUAL([Lost(git, @"", @"tag -d v1").names componentsJoinedByString:@"|"], @"v1");
    Type(git, @"", @"tag -d v1", NULL);
    ForgetTheRest(f);
    UndoTyped(git, @"tag -d v1");
    EQUAL(at(@"v1"), tag);
    // Changes put aside.
    for (NSString *text in @[@"first", @"second"]) { Write(a, text); RunGit(f, @[@"stash", @"push", @"-qm", text]); }
    NSString *list = Sh(f, @"stash list");
    EQUAL([Lost(git, @"", @"stash drop 1").names componentsJoinedByString:@"|"], @"On main: first");
    for (NSString *line in @[@"stash drop", @"stash drop stash@{1}", @"stash clear"]) {
        CHECK(Lost(git, @"", line).danger == MGGitDangerStash, @"%@", line);
        Type(git, @"", line, NULL);
        CHECK(![Sh(f, @"stash list") isEqualToString:list], @"%@", line);
        Sh(f, @"gc -q --prune=now");
        UndoTyped(git, line);
    }
    CHECK([Sh(f, @"stash list") componentsSeparatedByString:@"\n"].count == 2);
    // Commits that a server has.
    Sh(f, @"switch -q side");
    CHECK(!Lost(git, @"", @"commit --amend -m x") && !Lost(git, @"", @"reset HEAD~1"));
    for (NSString *line in @[@"reset HEAD~2", @"reset --soft HEAD~2", @"rebase --onto main main~0", @"rebase -f main"]) CHECK(Lost(git, @"", line).danger == MGGitDangerRewrite, @"%@", line);
    CHECK(Lost(git, @"", @"reset HEAD~2").sent == 1);
    for (NSString *line in @[@"reset --soft HEAD~2", @"reset HEAD~2"]) {
        Type(git, @"", line, NULL);
        UndoTyped(git, line);
        EQUAL(at(@"HEAD"), side); EQUAL(Sh(f, @"status --porcelain"), @"");
    }
    // A commit from the line has the same way back as one from the window.
    Write(a, @"typed");
    Type(git, @"", @"commit -am 'From the line'", NULL);
    MGGitPoint *point = LastPoint(git, MGGitWayFree);
    NSString *message;
    CHECK(point.what == MGGitDidCommit && [git undo:point message:&message error:nil]);
    EQUAL(message, @"From the line");
    // The server.
    Sh(f, @"checkout -q -- .");
    NSString *end = at(@"origin/side");
    for (NSString *line in @[@"push --force origin main:side", @"push -f origin main:side", @"push origin +main:side", @"push --forc origin main:side", @"push --force-with-lease origin main:side"]) {
        MGGitLoss *loss = Lost(git, @"", line);
        EQUAL(SubjectsOf(loss), @"Newest|Only here");
        CHECK(loss.danger == MGGitDangerForce && !loss.canUndo, @"%@", line);
    }
    for (NSString *line in @[@"push origin --delete side", @"push origin :side", @"push -d origin side"]) {
        MGGitLoss *loss = Lost(git, @"", line);
        CHECK(loss.danger == MGGitDangerServerDelete && loss.commits.count == 2 && [loss.names isEqual:@[@"side"]], @"%@", line);
    }
    Sh(f, @"branch -qm side renamed");
    for (NSString *line in @[@"push --mirror", @"push --prune origin 'refs/heads/*:refs/heads/*'"]) EQUAL([Lost(git, @"", line).names componentsJoinedByString:@"|"], @"side");
    CHECK(!Lost(git, @"", @"push") && !Lost(git, @"", @"push --dry-run -f origin main:side"));
    CHECK(Type(git, @"", @"push -f origin main:side", NULL) == 0 && MGHas(RunGit(f, @[@"for-each-ref", @"--format=%(objectname)", @"refs/margib/server"]), MGTrimmed(end)));
}

static NSArray<NSString *> *Lines(MGGitSuggester *s, NSString *folder, NSString *text) { return [[s suggest:text within:folder] valueForKey:@"line"]; }
static void TestSuggestions(void) {
    MGGit *git = Repository(@"git/suggest");
    NSString *f = @"git/suggest", *root = git.place.root, *sub = [root stringByAppendingPathComponent:@"sub"];
    Write(@"git/suggest/sub/my file.txt", @"x"); Write(@"git/suggest/-strange.txt", @"x"); Write(@"git/suggest/ŻÓŁW.txt", @"x");
    Sh(f, @"add ."); Sh(f, @"commit -qm Files"); Sh(f, @"branch pictures"); Sh(f, @"branch old-pictures"); Sh(f, @"tag v1");
    Write(@"git/suggest/a.txt", @"changed"); Write(@"git/suggest/new.txt", @"new");
    Agree(git);
    MGGitSuggester *s = [[MGGitSuggester alloc] initWithGit:git];
    s.references = [git references:nil];
    s.changed = [Changes(git) valueForKey:@"path"];
    #define FIRST(text, ...) do { NSArray *_l = Lines(s, root, text), *_e = @[__VA_ARGS__]; CHECK(_l.count >= _e.count && [[_l subarrayWithRange:NSMakeRange(0, _e.count)] isEqual:_e], @"%@: %@", text, _l); } while (0)
    FIRST(@"sw", @"switch "); FIRST(@"git comm", @"git commit "); FIRST(@"switch pict", @"switch pictures ", @"switch old-pictures ", @"switch --create pict"); FIRST(@"log v", @"log v1 ");
    CHECK([Lines(s, root, @"log --auth") isEqual:@[@"log --author="]] && [Lines(s, root, @"commit --am") containsObject:@"commit --amend "]);
    for (NSString *line in Lines(s, root, @"diff --")) CHECK(!MGHas(line, @"--no-"), @"%@", line);
    CHECK([Lines(s, root, @"diff --no-ind") isEqual:@[@"diff --no-indent-heuristic "]], @"%@", Lines(s, root, @"diff --no-ind"));
    // Changed files come first, and names are written so that Git gets exactly them.
    MGGitSuggestion *one = [s suggest:@"add " within:root].firstObject;
    CHECK([one.name isEqualToString:@"a.txt"] && one.sort == MGGitSortFile && one.about.length, @"%@", one.name);
    CHECK([Lines(s, root, @"add my") isEqual:@[@"add 'sub/my file.txt' "]] && [Lines(s, sub, @"add 'my f") isEqual:@[@"add 'my file.txt' "]] && [Lines(s, root, @"add żół").firstObject.precomposedStringWithCanonicalMapping isEqual:@"add ŻÓŁW.txt "]);
    CHECK([Lines(s, root, @"add stran") isEqual:@[@"add -- -strange.txt "]] && [Lines(s, root, @"add -- -str") isEqual:@[@"add -- -strange.txt "]] && [Lines(s, sub, @"add a.") isEqual:@[@"add ../a.txt "]]);
    CHECK(Lines(s, root, @"").count == 8 && !Lines(s, root, @"git").count && !Lines(s, root, @"clone x").count);
    s.counts = @{ @"worktree": @5, @"push": @3 };
    FIRST(@"", @"worktree ", @"push ", @"status ");
    CHECK([s suggest:@"switch pict" within:root].lastObject.sort == MGGitSortOption && NSEqualRanges([s suggest:@"switch PICT" within:root][1].found, NSMakeRange(4, 4)));

    // A large repository.
    MGGit *large = Empty(@"git/large");
    NSMutableString *files = [NSMutableString string];
    NSString *empty = MGTrimmed(RunGit(@"git/large", @[@"hash-object", @"-w", @"-t", @"blob", @"/dev/null"]));
    for (int i = 0; i < 100000; i++) [files appendFormat:@"100644 %@\tfolder %d/sub/picture %d.jpeg\n", empty, i / 100, i];
    MGGitCall *index = [large act:MGWords(@"update-index --index-info")];
    index.input = Bytes(files);
    CHECK([index run:nil]);
    Sh(@"git/large", @"commit -qm Large");
    NSString *head = MGTrimmed(Sh(@"git/large", @"rev-parse HEAD"));
    NSMutableString *many = [NSMutableString string];
    for (int i = 0; i < 2000; i++) [many appendFormat:@"create refs/heads/work/branch-%d %@\n", i, head];
    MGGitCall *create = [large act:MGWords(@"update-ref --stdin")];
    create.input = Bytes(many);
    CHECK([create run:nil]);
    s = [[MGGitSuggester alloc] initWithGit:large];
    s.references = [large references:nil];
    [s readFilesIn:large.place.root];
    (void)s.names;
    double worst = 0;
    for (NSString *line in @[@"", @"s", @"switch ", @"switch h-1999", @"checkout nothing-like-it", @"log 99", @"add ", @"add picture 99999", @"add zzz", @"add 9", @"add jpeg", @"push origin br"]) {
        CFAbsoluteTime begin = CFAbsoluteTimeGetCurrent();
        [s suggest:line within:large.place.root];
        double time = (CFAbsoluteTimeGetCurrent() - begin) * 1000;
        worst = MAX(worst, time);
        CHECK(time < 50 * 4, @"%@: %.1f ms", line, time);   // with checks of memory it is several times slower
    }
    CHECK([Lines(s, large.place.root, @"add picture\\ 99999") isEqual:@[@"add 'folder 999/sub/picture 99999.jpeg' "]], @"%@", Lines(s, large.place.root, @"add picture\\ 99999"));
    printf("suggestions among 100 000 files and 2000 branches: at most %.1f ms\n", worst);
}

static void TestGitTyped(void) { TestGitWordsOfALine(); TestGitScreen(); TestOnlyGitRuns(); TestLostChanges(); TestDeletedFiles(); TestLostCommits(); TestSuggestions(); }
