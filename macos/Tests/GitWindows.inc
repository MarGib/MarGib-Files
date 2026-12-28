// Git in the panels and its own window, with repositories that are made here.
#import "MGProcess.h"
#import "MGGitPill.h"
#import "MGGitViews.h"
#import "MGGitWindow.h"
#import "MGGitWork.h"

@interface MGMain (GitTest)
- (NSView *)gitCard:(MGGitRepo *)repo at:(NSView *)pill;
- (void)menuNeedsUpdate:(NSMenu *)menu;
- (void)menuWillOpen:(NSMenu *)menu;
@end

static NSString *GitIn(NSString *folder, NSString *words) {
    NSArray *arguments = [@[@"-c", @"user.name=Alex Nowak", @"-c", @"user.email=alex@example.com", @"-c", @"init.defaultBranch=main", @"-c", @"core.hooksPath=/dev/null"] arrayByAddingObjectsFromArray:[words componentsSeparatedByString:@" "]];
    MGProcess *p = [MGProcess run:MGGitProgram.find.path arguments:arguments folder:folder input:nil];
    if (p.status) printf("git %s: %s\n", words.UTF8String, p.errorText.UTF8String);
    return [[[NSString alloc] initWithData:p.output encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static void Put(NSString *folder, NSString *name, NSString *text) {
    NSString *path = P(folder, name);
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

/// A small web site with two commits, a server in a folder next to it, and changes of every kind.
static NSString *MakeBlog(NSString *folder) {
    NSString *blog = P(folder, @"blog"), *server = P(folder, @"server.git");
    NSMutableString *page = [NSMutableString stringWithString:@"<!doctype html>\n<html lang=\"en\">\n<head>\n  <meta charset=\"utf-8\">\n  <title>My blog</title>\n  <link rel=\"stylesheet\" href=\"style.css\">\n</head>\n\n<body>\n  <header class=\"top\">\n    <h1>My blog</h1>\n  </header>\n  <main>\n    <section id=\"posts\">\n"];
    for (int i = 1; i < 25; i++) [page appendFormat:@"      <article>Post number %d</article>\n", i];
    [page appendString:@"    </section>\n    <a href=\"contact.html\">Contact</a>\n  </main>\n  <footer>\n    <small>2026</small>\n  </footer>\n</body>\n</html>\n"];
    Put(blog, @"index.html", page);
    Put(blog, @"about.html", @"<p>About</p>\n");
    Put(blog, @"style.css", @"body { margin: 0; }\nh1 { color: navy; }\n");
    Put(blog, @"posts/december.md", @"# December\n\nSnow.\n");
    Put(blog, @"posts/zażółć gęślą.md", @"# Zażółć\n");
    Put(blog, @"images/old banner.png", @"\x01\x02");
    Put(blog, @".gitignore", @"node_modules/\n*.log\n");
    [NSFileManager.defaultManager createDirectoryAtPath:server withIntermediateDirectories:YES attributes:nil error:nil];
    GitIn(server, @"init -q --bare");
    GitIn(blog, @"init -q");
    GitIn(blog, @"add -A");
    GitIn(blog, @"commit -q -m First-page");
    GitIn(blog, [@"remote add origin " stringByAppendingString:server]);
    GitIn(blog, @"push -q -u origin main");
    GitIn(blog, @"branch spring-colors");
    Put(blog, @"about.html", @"<p>About me</p>\n");
    GitIn(blog, @"commit -q -a -m About-me");
    page = [[page stringByReplacingOccurrencesOfString:@"    <h1>My blog</h1>\n" withString:@"    <h1>Blog of Alex</h1>\n    <p class=\"lead\">Journeys, photos and notes</p>\n"] mutableCopy];
    Put(blog, @"index.html", [page stringByReplacingOccurrencesOfString:@"<a href=\"contact.html\">Contact</a>" withString:@"<a href=\"newsletter.html\">Subscribe</a>"]);
    Put(blog, @"style.css", @"body { margin: 0; }\nh1 { color: teal; }\n");
    Put(blog, @"posts/december.md", @"# December\n\nSnow and ice.\n");
    Put(blog, @"newsletter.html", @"<form>\n  <input type=\"email\">\n</form>\n");
    Put(blog, @"debug.log", @"nothing\n");
    Put(blog, @"node_modules/a/index.js", @"1\n");
    [NSFileManager.defaultManager removeItemAtPath:P(blog, @"images/old banner.png") error:nil];
    return blog;
}

static MGItem *Row(MGPanel *panel, NSString *name) {
    for (MGItem *it in panel.items) if ([it->name.precomposedStringWithCanonicalMapping isEqualToString:name]) return it;
    return nil;
}
static MGGitPill *PillOf(MGPanel *panel) { return Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:MGGitPill.class]; }); }
static NSArray<MGGitList *> *Lists(NSWindow *w) {
    NSMutableArray *all = [NSMutableArray array];
    Find(w.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:MGGitList.class]) [all addObject:v]; return NO; });
    return all;
}
static NSButton *ButtonIn(NSWindow *w, NSString *title) { return Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:title]; }); }
static NSMenuItem *GitItem(NSString *action) { for (NSMenuItem *i in app.gitMenu.itemArray) if (i.action == NSSelectorFromString(action)) return i; return nil; }
static BOOL Allowed(NSString *action) { return [app validateMenuItem:GitItem(action)]; }

static void TestGitReasons(MGGitRepo *repo, NSWindow *w, NSString *code);
static void TestGit(void) {
    MGLanguage.current = @"en";
    [app rebuild];
    NSString *folder = P(home, @"Git"), *blog = MakeBlog(folder);
    // Outside of a repository nothing changes, and every command is grey.
    [app.left go:left];
    [app.right go:folder];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:folder]);
    [app.left focusList];
    CHECK(!app.left.repo && PillOf(app.left).hidden);
    for (NSMenuItem *i in app.gitMenu.itemArray) if (i.action && !i.submenu && i.action != NSSelectorFromString(@"terminalHere:") && !i.hidden) CHECK(![app validateMenuItem:i]);

    [app.left go:blog];
    UNTIL(app.left.repo.status && Row(app.left, @"index.html")->sign == MGSignChanged);
    CHECK(Row(app.left, @"newsletter.html")->sign == MGSignNew && Row(app.left, @"posts")->sign == MGSignInside && Row(app.left, @"images")->sign == MGSignInside && !Row(app.left, @"about.html")->sign);
    UNTIL(Row(app.left, @"debug.log")->ignored && Row(app.left, @"node_modules")->ignored);
    CHECK(!Row(app.left, @"index.html")->ignored && !PillOf(app.left).hidden && app.left.repo.status.ahead == 1);
    Shot(@"git-panel");
    MGGitRepo *repo = app.left.repo;
    [app.right go:P(blog, @"posts")];   // both panels share what is known
    UNTIL([app.right.path isEqualToString:P(blog, @"posts")] && app.right.repo == repo && Row(app.right, @"december.md")->sign == MGSignChanged);
    [app.left focusList];

    // Another program changes something.
    GitIn(blog, @"checkout -q -b side");
    UNTIL([repo.branch isEqualToString:@"side"]);
    GitIn(blog, @"checkout -q main");
    UNTIL([repo.branch isEqualToString:@"main"]);
    Put(blog, @"about.html", @"<p>About us</p>\n");
    UNTIL(Row(app.left, @"about.html")->sign == MGSignChanged);
    GitIn(blog, @"checkout -q -- about.html");
    UNTIL(!Row(app.left, @"about.html")->sign);

    // Menu
    Select(app.left, @[@"index.html"]);
    CHECK(Allowed(@"gitWindow:") && Allowed(@"gitDiff:") && Allowed(@"gitPush:") && !Allowed(@"gitPull:") && !Allowed(@"gitWeb:") && Allowed(@"gitHistory:"));
    CHECK([GitItem(@"gitHistory:").title isEqualToString:@"History of This File"] && GitItem(@"gitInstall:").hidden);
    NSMenu *branches;
    for (NSMenuItem *i in app.gitMenu.itemArray) if (i.submenu) branches = i.submenu;
    [app menuNeedsUpdate:branches];
    [app menuWillOpen:branches];
    UNTIL(repo.branches.count == 3 && [branches itemWithTitle:@"spring-colors"].enabled && [branches itemWithTitle:@"main"].state && ![branches itemWithTitle:@"main"].enabled);

    // Card
    MGGitPill *pill = PillOf(app.left);
    [pill performClick:nil];
    NSWindow *(^cardWindow)(void) = ^NSWindow *{ for (NSWindow *w in NSApp.windows) if (w.visible && [w.className containsString:@"Popover"]) return w; return nil; };
    UNTIL(cardWindow() != nil);
    Wait(0.4);
    CheckFits(cardWindow().contentView, @"card of Git");
    CHECK(pill.open && !pill.toolTip);
    ShotOf(cardWindow(), @"git-card");
    [app showGitCard:app.left at:pill];
    UNTIL(!cardWindow() && !pill.open && pill.toolTip.length);

    // Only changed files
    Send(@"gitOnlyChanged:");
    UNTIL(app.left.place.changes && Row(app.left, @"december.md") && !Row(app.left, @"about.html"));
    CHECK(app.left.items.count == 5 && Row(app.left, @"december.md")->sign == MGSignChanged);
    Shot(@"git-only-changed");
    Send(@"gitOnlyChanged:");
    UNTIL(!app.left.place.found && Row(app.left, @"about.html"));

    // Window: the file under the cursor
    Select(app.left, @[@"style.css"]);
    Send(@"gitDiff:");
    MGGitWindow *git = [MGGitWindow windowOf:repo];
    CHECK(git != nil);
    MGGitDiffView *diff = Find(git.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGitDiffView.class]; });
    UNTIL(Lists(git.window)[0].count == 5 && diff.added == 1 && diff.removed == 1);
    Lists(git.window)[0].selected = 1;
    Lists(git.window)[0].chosen();
    UNTIL(diff.added == 3 && diff.removed == 2);
    ShotOf(git.window, @"git-window");
    CheckFits(git.window.contentView, @"window of Git, changes");
    [git.window setContentSize:NSMakeSize(900, 560)];
    [git.window layoutIfNeeded];
    CheckFits(git.window.contentView, @"smallest window of Git, changes");
    ShotOf(git.window, @"git-window-small");

    // Nothing is recorded without words.
    MGGitList *list = Lists(git.window)[0];
    NSButton *commit = ButtonIn(git.window, @"Commit (5)");
    CHECK(commit && !commit.enabled);
    NSTextView *message = Find(git.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
    [message insertText:@"New header" replacementRange:NSMakeRange(0, 0)];
    CHECK(commit.enabled);
    list.ticked([NSIndexSet indexSetWithIndex:0]);
    CHECK([commit.title isEqualToString:@"Commit (4)"]);
    git.page = MGGitPageHistory;   // what was written stays
    UNTIL(Lists(git.window).count == 2 && Lists(git.window)[0].count == 2 && Lists(git.window)[1].count == 1);
    ShotOf(git.window, @"git-history");
    CheckFits(git.window.contentView, @"window of Git, history");
    git.page = MGGitPageBranches;
    UNTIL(Lists(git.window).count == 1 && Lists(git.window)[0].count == 3);
    ShotOf(git.window, @"git-branches");
    CheckFits(git.window.contentView, @"window of Git, branches");
    git.page = MGGitPageChanges;
    UNTIL(Lists(git.window)[0].count == 5);
    commit = ButtonIn(git.window, @"Commit (4)");
    CHECK(commit.enabled);

    // Who commits is asked once, only for this repository.
    [commit performClick:nil];
    UNTIL(git.window.attachedSheet != nil);
    ShotOf(git.window.attachedSheet, @"git-author");
    __block NSUInteger n = 0;
    NSTextField *(^field)(NSUInteger) = ^NSTextField *(NSUInteger wanted) { n = 0; return Find(git.window.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable && n++ == wanted; }); };
    field(0).stringValue = @"Alex Nowak";
    field(1).stringValue = @"alex@example.com";
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:field(1)];
    [ButtonIn(git.window.attachedSheet, @"Save") performClick:nil];
    UNTIL(repo.status.changes.count == 1 && repo.status.ahead == 2);
    CHECK([GitIn(blog, @"log -1 --format=%an/%s") isEqualToString:@"Alex Nowak/New header"]);
    UNTIL(Lists(git.window)[0].count == 1);

    TestGitReasons(repo, git.window, @"en");

    // Send
    [ButtonIn(git.window, @"Send 2") performClick:nil];
    UNTIL(repo.status.ahead == 0 && !repo.work);
    CHECK([GitIn(P(folder, @"server.git"), @"log -1 --format=%s main") isEqualToString:@"New header"]);

    // Restore a deleted file, and take it back.
    [app.window makeKeyWindow];
    Put(blog, @"about.html", @"<p>Wrong</p>\n");
    UNTIL(Row(app.left, @"about.html")->sign == MGSignChanged);
    Select(app.left, @[@"about.html"]);
    Send(@"gitRestore:");
    UNTIL(Sheet() != nil);
    Shot(@"git-restore");
    Press(@"Restore");
    UNTIL([[NSString stringWithContentsOfFile:P(blog, @"about.html") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"<p>About me</p>\n"]);
    UNTIL(app.history.undoable != nil && [app.history.undoable.title hasPrefix:@"Restore last version"]);
    Send(@"undo:");
    UNTIL([[NSString stringWithContentsOfFile:P(blog, @"about.html") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"<p>Wrong</p>\n"]);

    // Programs of a repository do not run before the user agrees.
    GitIn(blog, @"config core.fsmonitor /usr/bin/false");
    UNTIL(repo.problem.code == MGGitNotTrusted && !repo.status);
    Shot(@"git-untrusted");
    [git.window close];
    Send(@"gitWindow:");
    UNTIL(Sheet() != nil);
    Shot(@"git-trust");
    Press(@"I Do Not Trust It");
    CHECK(repo.problem.code == MGGitNotTrusted && ![MGGitWindow windowOf:repo]);
    GitIn(blog, @"config --unset core.fsmonitor");
    UNTIL(repo.status != nil);

    // Switched off
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"git"];
    [app reloadBoth];
    UNTIL(!app.left.repo && PillOf(app.left).hidden && !Row(app.left, @"about.html")->sign);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"git"];
    [app reloadBoth];
    UNTIL(app.left.repo && Row(app.left, @"about.html")->sign);
    [app.left go:left];
    [app.right go:right];
    UNTIL(!app.left.repo && !app.right.repo);
}

/// Everything that can go wrong is said in a window of its own, with and without the words of Git.
static void TestGitReasons(MGGitRepo *repo, NSWindow *w, NSString *code) {
    NSMutableArray *names = [NSMutableArray array];
    for (int i = 0; i < 12; i++) [names addObject:[NSString stringWithFormat:@"posts/a rather long name of a file %d.md", i]];
    for (NSInteger reason = MGGitUnknown; reason <= MGGitNoServer; reason++) {
        if (reason == MGGitCancelled || reason == MGGitNotTrusted || reason == MGGitNoAuthor) continue;   // silent, or with sheets of their own
        for (int words = 0; words < 2; words++) {
            NSMutableDictionary *info = [NSMutableDictionary dictionary];
            if (reason == MGGitWouldOverwrite) info[@"files"] = words ? names : [names subarrayWithRange:NSMakeRange(0, 2)];
            if (words) info[@"details"] = @"fatal: something";
            [MGGitWork explain:[NSError errorWithDomain:MGGitDomain code:reason userInfo:info] of:repo in:w again:^{}];
            UNTIL(w.attachedSheet != nil);
            NSWindow *sheet = w.attachedSheet;
            if (!sheet) { printf("%s: reason %ld is not explained\n", code.UTF8String, (long)reason); continue; }
            [sheet layoutIfNeeded];
            CheckFits(sheet.contentView, [NSString stringWithFormat:@"%@, Git, reason %ld", code, (long)reason]);
            CHECK((ButtonIn(sheet, L(@"Show Details")) != nil) == words);
            ShotOf(sheet, [NSString stringWithFormat:@"%@-git-reason-%ld-%d", code, (long)reason, words]);
            [ButtonIn(sheet, L(@"Close")) performClick:nil];
            UNTIL(!w.attachedSheet);
        }
    }
}

/// Every text about Git fits, also in the smallest windows. With MG_READ the colours are looked at as well.
static void TestGitWords(NSString *code) {
    NSString *folder = P(home, @"Words"), *blog = P(folder, @"blog");
    if (!Exists(blog)) {
        MakeBlog(folder);
        Put(blog, @".env", @"KEY=1\n");   // not chosen by itself, which is explained
        GitIn(blog, @"config user.name Aleksandra-Konstancja-Nowakowska");
        GitIn(blog, @"config user.email alex@example.com");
    }
    [app.window setContentSize:NSMakeSize(1240, 640)];
    [app.left go:blog];
    UNTIL(app.left.repo.status && Row(app.left, @"index.html")->sign);
    UNTIL(Row(app.left, @"debug.log")->ignored);
    [app.window layoutIfNeeded];
    CheckFits(app.window.contentView, [code stringByAppendingString:@", panel with Git"]);
    Shot([code stringByAppendingString:@"-git-panel"]);
    Select(app.left, @[@"index.html"]);
    MGGitRepo *repo = app.left.repo;
    [app showGitCard:app.left at:PillOf(app.left)];
    NSWindow *(^cardWindow)(void) = ^NSWindow *{ for (NSWindow *w in NSApp.windows) if (w.visible && [w.className containsString:@"Popover"]) return w; return nil; };
    UNTIL(cardWindow() != nil);
    Wait(0.4);
    CheckFits(cardWindow().contentView, [code stringByAppendingString:@", card of Git"]);
    ShotOf(cardWindow(), [code stringByAppendingString:@"-git-card"]);
    [app showGitCard:app.left at:PillOf(app.left)];
    UNTIL(!cardWindow());
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageChanges path:@"index.html"];
    NSWindow *w = git.window;
    [w setContentSize:NSMakeSize(900, 560)];
    MGGitDiffView *diff = Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGitDiffView.class]; });
    UNTIL(Lists(w)[0].count == 6 && diff.added == 3);
    NSTextView *message = Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
    [message insertText:@"-" replacementRange:NSMakeRange(0, message.string.length)];
    [w layoutIfNeeded];
    CHECK(NSEqualSizes(w.contentView.frame.size, NSMakeSize(900, 560)));
    CheckFits(w.contentView, [code stringByAppendingString:@", Git, changes"]);
    ShotOf(w, [code stringByAppendingString:@"-git-changes"]);
    git.page = MGGitPageHistory;
    UNTIL(Lists(w).count == 2 && Lists(w)[1].count == 1);
    [w layoutIfNeeded];
    CheckFits(w.contentView, [code stringByAppendingString:@", Git, history"]);
    ShotOf(w, [code stringByAppendingString:@"-git-history"]);
    git.page = MGGitPageBranches;
    UNTIL(Lists(w).count == 1 && Lists(w)[0].count == 2);
    Lists(w)[0].selected = 1;
    Lists(w)[0].chosen();
    [w layoutIfNeeded];
    CheckFits(w.contentView, [code stringByAppendingString:@", Git, branches"]);
    ShotOf(w, [code stringByAppendingString:@"-git-branches"]);
    TestGitReasons(repo, w, code);
    [w close];
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left] && !app.left.repo);
}

/// How much later a folder opens because it is a repository: 20 000 files, by turns with Git and without it.
static void MeasureGit(void) {
    enum { Many = 20000, Turns = 21 };
    NSString *folder = P(left, @"many");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 0; i < Many; i++) [@"x\n" writeToFile:P(folder, ([NSString stringWithFormat:@"file %d.txt", i * 7919 % Many])) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    GitIn(folder, @"init -q"); GitIn(folder, @"add ."); GitIn(folder, @"commit -q -m Many");
    for (int i = 0; i < 300; i++) [@"changed\n" writeToFile:P(folder, ([NSString stringWithFormat:@"file %d.txt", i * 60])) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    MGPanel *panel = app.left;
    NSMutableArray *took[2] = { [NSMutableArray array], [NSMutableArray array] }, *signs = [NSMutableArray array];
    for (int turn = 0; turn < 2 * Turns; turn++) {
        BOOL git = turn & 1;
        [NSUserDefaults.standardUserDefaults setBool:git forKey:@"git"];
        [panel go:left];
        UNTIL([panel.path isEqualToString:left]);
        Wait(0.15);
        __block double opened = 0;
        double all = Milliseconds(^{
            opened = Milliseconds(^{ [panel go:folder]; Soon(^BOOL { return panel.items.count > Many; }); [app.window displayIfNeeded]; });
            if (git) Soon(^BOOL { return Row(panel, @"file 60.txt")->sign != 0; });
        });
        [took[git] addObject:@(opened)];
        if (git) [signs addObject:@(all)];
    }
    double (^middle)(NSMutableArray *) = ^double(NSMutableArray *list) { [list sortUsingSelector:@selector(compare:)]; return [list[list.count / 2] doubleValue]; };
    double plain = middle(took[0]), with = middle(took[1]);
    printf("open 20 000 files         %6.1f ms, as a repository %.1f ms, signs after %.0f ms\n", plain, with, middle(signs));
    CHECK(with - plain <= 5);
}

/// By hand, with a real server: MG_LIVE is a repository with one commit that was never sent, MG_LIVE_HOME the home folder whose
/// login Git takes. Everything is done with the buttons and menus of the application.
static void TestLive(NSString *mine, NSString *owner) {
    MGLanguage.current = @"en";
    [app rebuild];
    NSString *other = P(home, @"other");
    setenv("HOME", owner.fileSystemRepresentation, 1);
    [app.window setContentSize:NSMakeSize(1240, 780)];
    [app.left go:mine];
    BOOL (^wait)(double, BOOL (^)(void)) = ^BOOL(double seconds, BOOL (^good)(void)) { NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds]; while (!good() && end.timeIntervalSinceNow > 0) Wait(0.05); return good(); };
    CHECK(wait(10, ^BOOL { return app.left.repo.status != nil; }));
    MGGitRepo *repo = app.left.repo;
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageChanges path:nil];
    NSWindow *w = git.window;
    NSButton *(^starts)(NSString *) = ^NSButton *(NSString *words) { return Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGitButton.class] && [((NSButton *)v).title hasPrefix:words]; }); };
    NSString *(^said)(void) = ^NSString *{
        NSMutableArray *all = [NSMutableArray array];
        if (w.attachedSheet) Find(w.attachedSheet.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class]) [all addObject:((NSTextField *)v).stringValue]; return NO; });
        return [all componentsJoinedByString:@" | "];
    };
    void (^commit)(NSString *, NSString *, NSString *) = ^(NSString *file, NSString *text, NSString *words) {
        Put(mine, file, text);
        [repo refresh];
        CHECK(wait(10, ^BOOL { return repo.status.changes.count > 0 && Lists(w)[0].count > 0; }));
        NSTextView *message = Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
        [message insertText:words replacementRange:NSMakeRange(0, message.string.length)];
        [starts(@"Commit (") performClick:nil];
        CHECK(wait(10, ^BOOL { return repo.status && !repo.status.changes.count; }));
    };
    // 1. The first sending.
    printf("before: branch %s, to send %ld, upstream %s\n", repo.branch.UTF8String, (long)repo.status.ahead, repo.status.upstream.UTF8String ?: "none");
    if (!repo.status.upstream) {
        [starts(@"Send") performClick:nil];
        CHECK(wait(40, ^BOOL { return (repo.status.upstream && !repo.work) || w.attachedSheet; }));
        printf("1. first sending: upstream %s, to send %ld %s\n", repo.status.upstream.UTF8String ?: "none", (long)repo.status.ahead, said().UTF8String);
        ShotOf(w, @"live-1-sent");
        if (w.attachedSheet) { ShotOf(w.attachedSheet, @"live-1-sheet"); exit(1); }
    }
    // 2. A new branch.
    if ([repo.branch isEqualToString:@"main"]) {
        [MGGitWork newBranchOf:repo in:w then:^(BOOL done) { printf("branch made: %d\n", done); }];
        CHECK(wait(5, ^BOOL { return w.attachedSheet != nil; }));
        NSTextField *field = Find(w.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable; });
        field.stringValue = @"mac";
        [ButtonIn(w.attachedSheet, @"Create") performClick:nil];
        CHECK(wait(10, ^BOOL { return [repo.branch isEqualToString:@"mac"] && !w.attachedSheet; }));
        commit(@"mac.txt", @"Written on the Mac.\n", @"File from the Mac");
        [starts(@"Send") performClick:nil];
        CHECK(wait(40, ^BOOL { return ([repo.status.upstream isEqualToString:@"origin/mac"] && !repo.work) || w.attachedSheet; }));
        printf("2. new branch: upstream %s, to send %ld %s\n", repo.status.upstream.UTF8String ?: "none", (long)repo.status.ahead, said().UTF8String);
        ShotOf(w, @"live-2-branch");
    }
    // 3. Somebody else sends something, which is got.
    GitIn(home, [NSString stringWithFormat:@"clone -q -b mac %@ %@", GitIn(mine, @"remote get-url origin"), other]);
    void (^elsewhere)(NSString *) = ^(NSString *file) { Put(other, file, @"Written elsewhere.\n"); GitIn(other, @"add ."); GitIn(other, [@"commit -q -m " stringByAppendingString:file]); GitIn(other, @"push -q origin mac"); };
    elsewhere([NSString stringWithFormat:@"elsewhere-%d.txt", (int)(time(NULL) % 100000)]);
    [starts(@"Ask") performClick:nil];
    CHECK(wait(40, ^BOOL { return repo.status.behind == 1 && !repo.work; }));
    printf("3. asked: to get %ld\n", (long)repo.status.behind);
    ShotOf(w, @"live-3-asked");
    [starts(@"Get") performClick:nil];
    CHECK(wait(40, ^BOOL { return repo.status.behind == 0 && !repo.work; }));
    NSString *here = GitIn(mine, @"rev-parse HEAD"), *there = GitIn(other, @"rev-parse HEAD");
    CHECK([here isEqualToString:there]);
    printf("   got: to get %ld, same commit %d %s\n", (long)repo.status.behind, [here isEqualToString:there], said().UTF8String);
    // 4. The server has something newer, which this Mac does not know of.
    elsewhere([NSString stringWithFormat:@"newer-%d.txt", (int)(time(NULL) % 100000)]);
    commit(@"mac.txt", [NSString stringWithFormat:@"Written on the Mac, %ld.\n", time(NULL)], @"Changed on the Mac");
    [starts(@"Send") performClick:nil];
    CHECK(wait(40, ^BOOL { return w.attachedSheet != nil; }));
    printf("4. refused: %s\n", said().UTF8String);
    if (w.attachedSheet) { ShotOf(w.attachedSheet, @"live-4-refused"); [ButtonIn(w.attachedSheet, @"Close") performClick:nil]; Wait(0.5); }
    CHECK(repo.status.ahead == 1);
    // 5. Nobody is signed in: a home folder whose settings name no helper for passwords. Nothing that is saved is touched.
    [@"[credential]\n\thelper =\n" writeToFile:P(home, @".gitconfig") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    setenv("HOME", home.fileSystemRepresentation, 1);
    [starts(@"Ask") performClick:nil];
    CHECK(wait(40, ^BOOL { return w.attachedSheet != nil; }));
    printf("5. not signed in: %s\n", said().UTF8String);
    if (w.attachedSheet) { ShotOf(w.attachedSheet, @"live-5-login"); [ButtonIn(w.attachedSheet, @"Close") performClick:nil]; Wait(0.5); }
    [w close];
}
