// Git in the panels and its own window, with repositories that are made here.
#import "MGProcess.h"
#import "MGGitPill.h"
#import "MGGitViews.h"
#import "MGGitPanes.h"
#import "MGGitProjects.h"
#import "MGCode.h"
#import "MGEditor.h"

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

/// Several people, branches that meet again, tags, and a server that knows more: for the history.
static NSString *MakeHistory(NSString *folder) {
    NSString *shop = P(folder, @"shop"), *server = P(folder, @"shop.git");
    [NSFileManager.defaultManager createDirectoryAtPath:server withIntermediateDirectories:YES attributes:nil error:nil];
    [NSFileManager.defaultManager createDirectoryAtPath:shop withIntermediateDirectories:YES attributes:nil error:nil];
    GitIn(server, @"init -q --bare");
    GitIn(shop, @"init -q");
    GitIn(shop, @"config user.name Alex Nowak");
    __block time_t when = time(NULL) - 40 * 86400;
    void (^as)(NSArray<NSString *> *, NSString *, NSString *) = ^(NSArray<NSString *> *words, NSString *name, NSString *mail) {
        when += 86400 + 3700;
        for (NSString *kind in @[@"AUTHOR", @"COMMITTER"]) {
            setenv([NSString stringWithFormat:@"GIT_%@_DATE", kind].UTF8String, [NSString stringWithFormat:@"%ld +0000", when].UTF8String, 1);
        }
        MGProcess *p = [MGProcess run:MGGitProgram.find.path arguments:[@[@"-c", [@"user.name=" stringByAppendingString:name], @"-c", [@"user.email=" stringByAppendingString:mail]] arrayByAddingObjectsFromArray:words] folder:shop input:nil];
        if (p.status) printf("history: %s\n", p.errorText.UTF8String);
        unsetenv("GIT_AUTHOR_DATE"); unsetenv("GIT_COMMITTER_DATE");
    };
    void (^commit)(NSString *, NSString *, NSString *, NSString *) = ^(NSString *file, NSString *text, NSString *subject, NSString *who) {
        Put(shop, file, text);
        GitIn(shop, @"add -A");
        NSDictionary *mails = @{ @"Alex Nowak": @"alex@example.com", @"Maria Kowalska": @"maria@example.com", @"Jan Zieliński": @"jan@example.org", @"Zoé Müller": @"zoe@example.org" };
        as(@[@"commit", @"-q", @"-m", subject], who, mails[who]);
    };
    NSString *alex = @"Alex Nowak", *maria = @"Maria Kowalska", *jan = @"Jan Zieliński", *zoe = @"Zoé Müller";
    commit(@"index.html", @"<h1>Shop</h1>\n", @"First page of the shop", alex);
    commit(@"css/shop.css", @"h1 { color: navy; }\n", @"Colors of the headings", maria);
    GitIn(shop, @"tag v1.0");
    GitIn(shop, @"checkout -q -b payment");
    commit(@"js/pay.js", @"export function pay(sum) {\n  return sum;\n}\n", @"Payment: the first step", jan);
    GitIn(shop, @"checkout -q main");
    commit(@"contact.html", @"<p>Write to us</p>\n", @"Contact page", zoe);
    GitIn(shop, @"checkout -q payment");
    commit(@"js/pay.js", @"export function pay(sum, currency) {\n  return `${sum} ${currency}`;\n}\n", @"Payment in several currencies", jan);
    GitIn(shop, @"checkout -q main");
    as(@[@"merge", @"-q", @"--no-ff", @"-m", @"Merge the payment", @"payment"], alex, @"alex@example.com");
    GitIn(shop, @"tag v1.1");
    GitIn(shop, @"checkout -q -b newsletter");
    commit(@"newsletter.html", @"<form></form>\n", @"Newsletter form", maria);
    commit(@"css/shop.css", @"h1 { color: teal; }\nform { margin: 0; }\n", @"Form in the colors of the shop\n\nThe old blue was hard to read on the beige ground.\nSee https://example.com/colors", maria);
    GitIn(shop, @"checkout -q main");
    commit(@"index.html", @"<h1>Shop of Alex</h1>\n<p>Open every day</p>\n", @"Żółw w logo i godziny otwarcia", alex);
    GitIn(shop, [@"remote add origin " stringByAppendingString:server]);
    GitIn(shop, @"push -q --all origin");
    GitIn(shop, @"push -q --tags origin");
    GitIn(shop, @"branch -q -u origin/main");
    GitIn(shop, @"checkout -q -b opening-hours");
    commit(@"hours.html", @"<table></table>\n", @"Table of opening hours", zoe);
    GitIn(shop, @"push -q origin opening-hours");
    GitIn(shop, @"checkout -q main");
    GitIn(shop, @"branch -q -D opening-hours");
    commit(@"index.html", @"<h1>Shop of Alex</h1>\n<p>Open every day from 9 to 17</p>\n", @"Exact hours on the first page", alex);
    return shop;
}

static MGItem *Row(MGPanel *panel, NSString *name) {
    for (MGItem *it in panel.items) if ([it->name.precomposedStringWithCanonicalMapping isEqualToString:name]) return it;
    return nil;
}
static MGGitPill *PillOf(MGPanel *panel) { return Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:MGGitPill.class]; }); }
static NSButton *ButtonIn(NSWindow *w, NSString *title) { return Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && !v.hiddenOrHasHiddenAncestor && [((NSButton *)v).title isEqualToString:title]; }); }
static NSMenuItem *GitItem(NSString *action) { for (NSMenuItem *i in app.gitMenu.itemArray) if (i.action == NSSelectorFromString(action)) return i; return nil; }
static BOOL Allowed(NSString *action) { return [app validateMenuItem:GitItem(action) ?: [[NSMenuItem alloc] initWithTitle:action action:NSSelectorFromString(action) keyEquivalent:@""]]; }

static void TestGitReasons(MGGitRepo *repo, NSWindow *w, NSString *code);
static void TestGitHistory(void);
static void TestGitProjects(NSString *blog);
static void TestGitFind(NSString *shop);
static void TestGitPeople(NSString *shop);
static void TestGitBegin(NSString *shop);
static void TestGitDaily(void);
static void TestGitJoining(void);
static void TestJoiningWords(NSString *code);
static void TestGitLine(void);
static void TestLineWords(NSString *code);
static void TestGit(void) {
    MGLanguage.current = @"en";
    [app rebuild];
    NSString *folder = P(home, @"Git"), *blog = MakeBlog(folder);
    // Outside of a repository nothing is seen of Git.
    [app.left go:left];
    [app.right go:folder];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:folder]);
    [app.left focusList];
    CHECK(!app.left.repo && PillOf(app.left).hidden);
    BOOL (^shows)(void) = ^BOOL {
        BOOL menu = NO, tool = NO;
        for (NSMenuItem *i in NSApp.mainMenu.itemArray) if (i.submenu == app.gitMenu) menu = !i.hidden;
        for (NSToolbarItem *i in app.window.toolbar.items) if ([i.itemIdentifier isEqualToString:@"gitWindow:"]) { if (@available(macOS 15, *)) tool = !i.hidden; else tool = !i.view.hidden; }
        CHECK(menu == tool);
        return menu;
    };
    CHECK(!shows());
    CHECK(!Allowed(@"gitWindow:") && !Allowed(@"gitPush:"));

    [app.left go:blog];
    UNTIL(app.left.repo.status && Row(app.left, @"index.html")->sign == MGSignChanged);
    CHECK(Row(app.left, @"newsletter.html")->sign == MGSignNew && Row(app.left, @"posts")->sign == MGSignInside && Row(app.left, @"images")->sign == MGSignInside && !Row(app.left, @"about.html")->sign);
    UNTIL(Row(app.left, @"debug.log")->ignored && Row(app.left, @"node_modules")->ignored);
    CHECK(!Row(app.left, @"index.html")->ignored && !PillOf(app.left).hidden && app.left.repo.status.ahead == 1);
    CHECK(shows());
    Shot(@"git-panel");
    [app.right focusList];   // the other panel is outside
    CHECK(!shows());
    [app.left focusList];
    CHECK(shows());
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
    if (!Locked(@"the card of Git closes")) UNTIL(!cardWindow() && !pill.open && pill.toolTip.length);

    // Only changed files
    Send(@"gitOnlyChanged:");
    UNTIL(app.left.place.changes && Row(app.left, @"december.md") && !Row(app.left, @"about.html"));
    CHECK(app.left.items.count == 5 && Row(app.left, @"december.md")->sign == MGSignChanged);
    Shot(@"git-only-changed");
    Send(@"gitOnlyChanged:");
    UNTIL(!app.left.place.found && Row(app.left, @"about.html"));

    // The window of differences: the file under the cursor
    Select(app.left, @[@"style.css"]);
    Send(@"gitDiff:");
    UNTIL(MGGitCompare.current.diff.added == 1 && MGGitCompare.current.diff.removed == 1);
    ShotOf(MGGitCompare.current.window, @"git-diff");
    CheckFits(MGGitCompare.current.window.contentView, @"window of differences");
    [MGGitCompare.current.window close];
    UNTIL(!MGGitCompare.current.window.visible);

    // Window: changes
    Send(@"gitWindow:");
    MGGitWindow *git = [MGGitWindow windowOf:repo];
    CHECK(git != nil);
    MGGitList *list = git.changes.list;
    MGDiffView *diff = Find(git.changes.right, ^BOOL(NSView *v) { return [v isKindOfClass:MGDiffView.class]; });
    UNTIL(list.count == 5);
    for (NSUInteger i = 0; i < 5; i++) if ([list.spoken(i) hasPrefix:@"index.html"]) list.selected = i;
    list.chosen();
    UNTIL(diff.added == 3 && diff.removed == 2);
    ShotOf(git.window, @"git-window");
    CheckFits(git.window.contentView, @"window of Git, changes");
    [git.window setContentSize:NSMakeSize(900, 560)];
    [git.window layoutIfNeeded];
    CHECK(git.isNarrow);
    CheckFits(git.window.contentView, @"smallest window of Git, changes");
    ShotOf(git.window, @"git-window-small");

    // Nothing is recorded without words.
    NSButton *commit = ButtonIn(git.window, @"Commit (5)");
    CHECK(commit && !commit.enabled);
    NSTextView *message = Find(git.changes.center, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
    [message insertText:@"New header" replacementRange:NSMakeRange(0, 0)];
    CHECK(commit.enabled);
    list.ticked([NSIndexSet indexSetWithIndex:0]);
    CHECK([commit.title isEqualToString:@"Commit (4)"]);
    git.page = MGGitPageHistory;   // what was written stays
    UNTIL(git.history.list.count == 3 && git.history.files.count == 5);   // the first row is what is not committed yet
    ShotOf(git.window, @"git-history-small");
    CheckFits(git.window.contentView, @"smallest window of Git, history");
    [git.window setContentSize:NSMakeSize(1240, 760)];
    [git.window layoutIfNeeded];
    CHECK(!git.isNarrow);
    CheckFits(git.window.contentView, @"window of Git, history");
    git.page = MGGitPageChanges;
    CHECK(list.count == 5 && [ButtonIn(git.window, @"Commit (4)") isEqual:commit] && commit.enabled);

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
    UNTIL(list.count == 1);

    TestGitReasons(repo, git.window, @"en");

    // Send
    [ButtonIn(git.window, @"Push 2") performClick:nil];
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

    // Ignored from the panel
    Put(blog, @"trash[1].tmp", @"1");
    UNTIL(Row(app.left, @"trash[1].tmp") && Row(app.left, @"trash[1].tmp")->sign == MGSignNew);
    Select(app.left, @[@"trash[1].tmp"]);
    Send(@"gitIgnore:");
    UNTIL(Row(app.left, @"trash[1].tmp")->sign != MGSignNew);
    CHECK([[NSString stringWithContentsOfFile:P(blog, @".gitignore") encoding:NSUTF8StringEncoding error:nil] hasSuffix:@"/trash\\[1\\].tmp\n"] && !Sheet());
    [NSFileManager.defaultManager removeItemAtPath:P(blog, @"trash[1].tmp") error:nil];
    GitIn(blog, @"status");
    if ([GitIn(blog, @"ls-files .gitignore") length]) GitIn(blog, @"checkout -q .gitignore"); else [NSFileManager.defaultManager removeItemAtPath:P(blog, @".gitignore") error:nil];
    UNTIL(!Row(app.left, @"trash[1].tmp"));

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
    TestGitHistory();
    TestGitFind(P(folder.stringByDeletingLastPathComponent, @"Past/shop"));
    TestGitBegin(P(folder.stringByDeletingLastPathComponent, @"Past/shop"));
    TestGitPeople(P(folder.stringByDeletingLastPathComponent, @"Past/shop"));
    TestGitDaily();
    TestGitJoining();
    TestGitLine();
    TestGitProjects(blog);
    [app.left go:left];
    [app.right go:right];
    UNTIL(!app.left.repo && !app.right.repo);
}

/// Lines of files that Git keeps: on the disk, in a folder from the past, and from the history.
static void TestGitFind(NSString *shop) {
    MGGrid *(^grid)(void) = ^{ return (MGGrid *)Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class] && !v.hiddenOrHasHiddenAncestor; }); };
    NSArray<NSTextField *> *(^fields)(void) = ^{
        NSMutableArray *all = [NSMutableArray array];
        Find(Sheet().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).bezeled && !v.hiddenOrHasHiddenAncestor) [all addObject:v]; return NO; });
        return all;
    };
    NSWindow *(^reader)(NSString *) = ^NSWindow *(NSString *name) { for (NSWindow *w in NSApp.windows) if (w.visible && [w.windowController isKindOfClass:MGEditor.class] && [w.title containsString:name]) return w; return nil; };
    [app.left go:shop];
    UNTIL(Row(app.left, @"index.html") && app.left.repo);
    [app.left focusList];
    Put(shop, @"draft.txt", @"nothing\n   The shop is OPEN on Sunday\n");
    Send(@"search:");
    UNTIL(Sheet());
    NSButton *git = ButtonIn(Sheet(), @"Only files kept in Git");
    CHECK(git && !git.state && fields().count == 3);
    CheckFits(Sheet().contentView, @"searching in a repository");
    [git performClick:nil];
    fields()[1].stringValue = @"open";
    Press(@"Search");
    UNTIL(grid().rows.count == 2);
    CHECK([grid().rows[0][0] isEqualToString:@"draft.txt"] && [grid().rows[1][0] isEqualToString:@"index.html"]);
    CHECK([grid().rows[0][1] isEqualToString:@"2"] && [grid().rows[0][2] isEqualToString:@"The shop is OPEN on Sunday"]);
    CheckFits(Sheet().contentView, @"lines that were found");
    ShotOf(Sheet(), @"git-find");
    grid().opened(0);
    UNTIL(reader(@"draft.txt"));
    MGCode *code = Find(reader(@"draft.txt").contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGCode.class]; });
    UNTIL([[code.text substringWithRange:code.view.selectedRange] isEqualToString:@"OPEN"]);
    [reader(@"draft.txt") close];
    // Only a name: files, as in every other search.
    fields()[1].stringValue = @"";
    fields()[0].stringValue = @"*.html";
    Press(@"Search");
    UNTIL(grid().rows.count >= 2 && grid().rows[0].count == 4 && [grid().rows[0][2] hasSuffix:@"B"]);
    // Lines go to the panel as files.
    fields()[0].stringValue = @"";
    fields()[1].stringValue = @"open";
    Press(@"Search");
    UNTIL(grid().rows.count == 2);
    Press(@"Feed to panel");
    UNTIL(!Sheet() && app.left.place.found.count == 2);
    [app.left go:shop];
    UNTIL(!app.left.place.found && Row(app.left, @"draft.txt"));
    [NSFileManager.defaultManager removeItemAtPath:P(shop, @"draft.txt") error:nil];

    // From the history, in the files of the first commits.
    MGGitWindow *w = [MGGitWindow open:app.left.repo page:MGGitPageHistory path:nil];
    UNTIL(Find(w.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGitList.class] && ((MGGitList *)v).table.numberOfRows > 5; }));
    NSSearchField *search = Find(w.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSearchField.class] && [((NSSearchField *)v).placeholderString isEqualToString:@"Description or author"]; });
    NSInteger i = [search.searchMenuTemplate indexOfItemWithTitle:@"In the files of this version"];
    CHECK(i == 3);
    [search.searchMenuTemplate performActionForItemAtIndex:i];
    CHECK([search.placeholderString isEqualToString:@"In the files of this version"]);
    [w.window makeFirstResponder:search];
    search.stringValue = @"SHOP";
    CHECK([(id)[w valueForKey:@"history"] enter:NO]);
    UNTIL(w.window.attachedSheet);
    NSWindow *sheet = w.window.attachedSheet;
    MGGrid *(^lines)(void) = ^{ return (MGGrid *)Find(sheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class] && !v.hiddenOrHasHiddenAncestor; }); };
    UNTIL(lines().rows.count > 0);
    CHECK([lines().rows[0][0] isEqualToString:@"index.html"] && !ButtonIn(sheet, @"Feed to panel") && !ButtonIn(sheet, @"Only files kept in Git"));
    CheckFits(sheet.contentView, @"searching in a version");
    ShotOf(sheet, @"git-find-version");
    lines().opened(0);
    UNTIL(reader(@"index.html"));
    [reader(@"index.html") close];
    [lines().table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [ButtonIn(sheet, @"Go to file") performClick:nil];
    UNTIL([MGGitSpace at:app.active.path] && [app.active.cursor->name isEqualToString:@"index.html"]);
    [w.window performClose:nil];
    // The same from that panel.
    Send(@"search:");
    UNTIL(Sheet());
    CHECK(!ButtonIn(Sheet(), @"Only files kept in Git") && !ButtonIn(Sheet(), @"Choose…"));
    Press(@"Close");
}

/// What makes a day with the window of Git: warnings, parts of files, the last commit once more, the way back, and what waits aside.
static void TestGitDaily(void) {
    NSString *folder = P(home, @"Daily/garden"), *server = P(home, @"Daily/server.git");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    GitIn(folder, @"init -q -b main");
    GitIn(folder, @"config user.name Alex");
    GitIn(folder, @"config user.email alex@example.com");
    NSMutableString *text = [NSMutableString string];
    for (int i = 1; i <= 40; i++) [text appendFormat:@"line %d\n", i];
    Put(folder, @"plan.txt", text);
    Put(folder, @"notes.txt", @"one\n");
    GitIn(folder, @"add .");
    GitIn(folder, @"commit -q -m Begin");
    GitIn(folder, [NSString stringWithFormat:@"clone -q --bare %@ %@", folder, server]);
    GitIn(folder, [@"remote add origin " stringByAppendingString:server]);
    GitIn(folder, @"fetch -q");
    GitIn(folder, @"branch -q -u origin/main");
    Put(folder, @"plan.txt", [[[text stringByReplacingOccurrencesOfString:@"line 3\n" withString:@"third line\n"] stringByReplacingOccurrencesOfString:@"line 20\n" withString:@"line 20\nline 20 and a half\n"] stringByReplacingOccurrencesOfString:@"line 38\n" withString:@""]);
    Put(folder, @"notes.txt", @"one\ntwo\n");
    Put(folder, @"access.txt", [@"AKIA" stringByAppendingString:@"ABCDEFGHIJKLMNOP\n"]);
    Put(folder, @"server.pem", @"x\n");
    Put(folder, @"debug.log", @"x\n");
    [app.left go:folder];
    UNTIL(app.left.repo.status.changes.count == 5 && Row(app.left, @"plan.txt"));
    MGGitRepo *repo = app.left.repo;
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageChanges path:@"plan.txt"];
    [git.window setContentSize:NSMakeSize(1240, 760)];
    MGGitList *list = git.changes.list;
    MGDiffView *diff = Find(git.changes.right, ^BOOL(NSView *v) { return [v isKindOfClass:MGDiffView.class]; });
    NSTextView *message = Find(git.changes.center, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
    NSInteger (^row)(NSString *) = ^NSInteger(NSString *name) { for (NSUInteger i = 0; i < list.count; i++) if ([list.spoken(i) hasPrefix:name]) return i; return -1; };
    void (^type)(NSString *) = ^(NSString *words) { [message insertText:words replacementRange:NSMakeRange(0, message.string.length)]; };
    NSArray *(^boxes)(void) = ^{ return [diff.documentView accessibilityChildren]; };
    UNTIL(list.count == 5 && row(@"plan.txt") >= 0 && boxes().count == 3);
    CHECK([list.tip(row(@"access.txt")) containsString:@"looks like a key"] && [list.spoken(row(@"access.txt")) containsString:@"not chosen"] && [list.spoken(row(@"server.pem")) containsString:@"not chosen"]);
    CHECK(ButtonIn(git.window, @"Commit (3)") && list.heightOf(row(@"access.txt")) > list.heightOf(row(@"plan.txt")));

    // Parts
    CHECK([[boxes()[0] accessibilityLabel] isEqualToString:@"Part 1 of 3"] && [[boxes()[1] accessibilityValue] boolValue]);
    [boxes()[1] accessibilityPerformPress];
    CHECK(![[boxes()[1] accessibilityValue] boolValue] && [[boxes()[0] accessibilityValue] boolValue] && [list.spoken(row(@"plan.txt")) containsString:@"chosen in part"]);
    type(@"Only two of three");
    ShotOf(git.window, @"git-parts");
    CheckFits(git.window.contentView, @"window of Git, parts and warnings");
    [git.window setContentSize:NSMakeSize(900, 560)];
    [git.window layoutIfNeeded];
    CheckFits(git.window.contentView, @"smallest window of Git, parts and warnings");
    ShotOf(git.window, @"git-parts-small");
    [git.window setContentSize:NSMakeSize(1240, 760)];
    list.ticked([NSIndexSet indexSetWithIndex:row(@"notes.txt")]);
    list.ticked([NSIndexSet indexSetWithIndex:row(@"debug.log")]);
    [ButtonIn(git.window, @"Commit (1)") performClick:nil];
    UNTIL(repo.status.ahead == 1 && ButtonIn(git.window, @"Undo"));
    NSString *kept = GitIn(folder, @"show HEAD:plan.txt");
    CHECK([kept containsString:@"third line"] && ![kept containsString:@"half"] && ![kept containsString:@"line 38"] && !message.string.length);
    UNTIL(boxes().count == 1);
    CHECK(![[boxes()[0] accessibilityValue] boolValue] && [list.spoken(row(@"plan.txt")) containsString:@"not chosen"]);   // what was left out stays out
    ShotOf(git.window, @"git-undo");
    CheckFits(git.window.contentView, @"window of Git, a way back");

    // Back again: the description returns, and the files are as they were.
    [ButtonIn(git.window, @"Undo") performClick:nil];
    UNTIL(repo.status.ahead == 0 && [message.string isEqualToString:@"Only two of three"] && boxes().count == 3);
    CHECK([[NSString stringWithContentsOfFile:P(folder, @"plan.txt") encoding:NSUTF8StringEncoding error:nil] containsString:@"half"]);

    // A file that changes after its parts were chosen
    [boxes()[0] accessibilityPerformPress];
    UNTIL([list.spoken(row(@"plan.txt")) containsString:@"chosen in part"] || [list.spoken(row(@"plan.txt")) containsString:@", chosen"]);
    [boxes()[1] accessibilityPerformPress];
    if (![list.spoken(row(@"plan.txt")) containsString:@"chosen in part"]) [boxes()[2] accessibilityPerformPress];
    CHECK([list.spoken(row(@"plan.txt")) containsString:@"chosen in part"]);
    Put(folder, @"plan.txt", [text stringByReplacingOccurrencesOfString:@"line 9\n" withString:@"line nine\n"]);
    UNTIL([list.spoken(row(@"plan.txt")) containsString:@"not chosen"] && boxes().count == 1);
    CHECK(Holds(git.window.contentView, @"has changed in the meantime"));

    // The last commit once more. One that a server has cannot be corrected.
    NSButton *amend = ButtonIn(git.window, @"Correct the last commit");
    CHECK(amend && !amend.enabled && [amend.toolTip containsString:@"already on the server"]);
    for (NSString *name in @[@"plan.txt", @"notes.txt"]) if ([list.spoken(row(name)) containsString:@"not chosen"]) list.ticked([NSIndexSet indexSetWithIndex:row(name)]);
    type([@"" stringByPaddingToLength:80 withString:@"long " startingAtIndex:0]);
    CHECK(Holds(git.window.contentView, @"80"));
    type(@"Lines of the plan");
    [ButtonIn(git.window, @"Commit (2)") performClick:nil];
    UNTIL(repo.status.ahead == 1 && amend.enabled);
    type(@"next idea");
    [amend performClick:nil];
    CHECK([message.string isEqualToString:@"Lines of the plan"] && ButtonIn(git.window, @"Correct Commit").enabled);
    ShotOf(git.window, @"git-correct");
    type(@"Lines of the garden plan");
    [ButtonIn(git.window, @"Correct Commit") performClick:nil];
    UNTIL([GitIn(folder, @"log -1 --format=%s") isEqualToString:@"Lines of the garden plan"] && !amend.state);
    CHECK([message.string isEqualToString:@"next idea"] && [GitIn(folder, @"rev-list --count HEAD") isEqualToString:@"2"]);
    UNTIL(!git.isBusy);
    [git.window makeFirstResponder:list.table];
    [git undo];
    UNTIL([GitIn(folder, @"log -1 --format=%s") isEqualToString:@"Lines of the plan"] && !git.isBusy);
    type(@"");

    // Risky files are asked about.
    UNTIL(row(@"access.txt") >= 0);
    list.ticked([NSIndexSet indexSetWithIndex:row(@"access.txt")]);
    type(@"Access");
    [ButtonIn(git.window, @"Commit (1)") performClick:nil];
    UNTIL(git.window.attachedSheet != nil);
    CHECK(Holds(git.window.attachedSheet.contentView, @"looks like a key"));
    [ButtonIn(git.window.attachedSheet, @"Cancel") performClick:nil];
    UNTIL(!git.window.attachedSheet);
    CHECK(repo.status.ahead == 1);
    type(@"");

    // Ignored
    NSUInteger at = row(@"access.txt");
    NSRect r = [list.table rectOfRow:at];
    CHECK(!list.touched(at, NSMakePoint(60, 5), r.size));
    CHECK(list.touched(at, NSMakePoint(r.size.width - 20, 12), r.size));
    UNTIL(row(@"access.txt") < 0 && row(@".gitignore") >= 0);
    CHECK([[NSString stringWithContentsOfFile:P(folder, @".gitignore") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"/access.txt\n"]);
    NSMenu *menu = list.menuFor(row(@"debug.log"));
    [menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Ignore All *.log"]];
    UNTIL(row(@"debug.log") < 0);
    Put(folder, @"notes.txt", @"one\ntwo\nthree\n");
    UNTIL(row(@"notes.txt") >= 0);
    menu = list.menuFor(row(@"notes.txt"));
    [menu performActionForItemAtIndex:[menu indexOfItemWithTitle:@"Ignore"]];
    UNTIL(git.window.attachedSheet != nil);
    [ButtonIn(git.window.attachedSheet, @"Cancel") performClick:nil];
    UNTIL(!git.window.attachedSheet);

    // Put aside, look at it, delete it, take that back, and bring it back.
    [ButtonIn(git.window, @"Put Aside") performClick:nil];
    UNTIL(git.window.attachedSheet != nil);
    ShotOf(git.window.attachedSheet, @"git-put-aside");
    CheckFits(git.window.attachedSheet.contentView, @"putting aside");
    NSTextField *name = Find(git.window.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable; });
    name.stringValue = @"Third line";
    NSButton *every = ButtonIn(git.window.attachedSheet, [NSString stringWithFormat:@"All changes (%lu)", (unsigned long)list.count]);
    [every performClick:nil];
    [ButtonIn(git.window.attachedSheet, @"Put Aside") performClick:nil];
    UNTIL(row(@".gitignore") < 0 && row(@"debug.log") >= 0 && git.shelved.count == 1);   // the list of ignored files waits too
    CHECK([[NSString stringWithContentsOfFile:P(folder, @"notes.txt") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"one\ntwo\n"]);
    CHECK(ButtonIn(git.window, @"Put Aside|git") == nil);
    git.page = MGGitPageAside;
    UNTIL(git.aside.list.count == 1 && git.aside.files.count == 3 && [git.aside.list.spoken(0) hasPrefix:@"Third line"]);
    Wait(0.3);
    ShotOf(git.window, @"git-aside");
    CheckFits(git.window.contentView, @"window of Git, put aside");
    [ButtonIn(git.window, @"Delete…") performClick:nil];
    UNTIL(git.window.attachedSheet != nil);
    [ButtonIn(git.window.attachedSheet, @"Delete") performClick:nil];
    UNTIL(git.shelved.count == 0 && git.page == MGGitPageChanges && ButtonIn(git.window, @"Undo"));
    [git undo];
    UNTIL(git.shelved.count == 1);
    git.page = MGGitPageAside;
    UNTIL(git.aside.files.count == 3);
    [ButtonIn(git.window, @"Bring Back") performClick:nil];
    UNTIL(git.shelved.count == 0 && list.count == 3 && git.page == MGGitPageChanges);

    // A branch that would overwrite something
    GitIn(folder, @"branch -q old HEAD~1");
    [git.changes update];
    UNTIL([git.references filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name = 'old'"]].count == 1);
    [git switchTo:[git.references filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"name = 'old'"]].firstObject];
    UNTIL(git.window.attachedSheet != nil);
    [ButtonIn(git.window.attachedSheet, @"Put Aside and Switch") performClick:nil];
    UNTIL([repo.branch isEqualToString:@"old"] && git.shelved.count == 1);
    CHECK(Holds(git.window.contentView, @"put aside in the Git window"));
    [git.window close];
    [MGProjects.shared remove:repo.place.root];
}

/// Cloning, and beginning a repository.
static void TestGitBegin(NSString *shop) {
    NSString *folder = P(NSHomeDirectory(), @"Clones"), *tools = P(NSHomeDirectory(), @"CloneTools"), *path = NSProcessInfo.processInfo.environment[@"PATH"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    Put(tools, @"ssh", [NSString stringWithFormat:@"#!/bin/sh\nfor last; do :; done\ncase \"$*\" in *denied*) echo 'Permission denied (publickey).' >&2; exit 255;; esac\neval \"exec %@/$last\"\n", MGGitProgram.find.path.stringByDeletingLastPathComponent]);
    chmod(P(tools, @"ssh").fileSystemRepresentation, 0755);
    setenv("PATH", [NSString stringWithFormat:@"%@:%@", tools, path].UTF8String, 1);
    NSArray<NSTextField *> *(^fields)(void) = ^{
        NSMutableArray *all = [NSMutableArray array];
        Find(Sheet().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).bezeled) [all addObject:v]; return NO; });
        return all;
    };
    void (^type)(NSUInteger, NSString *) = ^(NSUInteger i, NSString *text) { fields()[i].stringValue = text; [fields()[i].delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:fields()[i]]]; };
    // Beside the repository of the panel, not inside of it.
    [app.left go:shop];
    UNTIL(app.left.repo && Row(app.left, @"index.html"));
    [app.left focusList];
    Send(@"cloneRepository:");
    UNTIL(Sheet());
    CHECK([fields()[1].stringValue.stringByExpandingTildeInPath.lastPathComponent isEqualToString:@"Past"]);
    Press(@"Cancel");
    UNTIL(!Sheet());
    [app.left go:folder];
    UNTIL([app.left.path isEqualToString:folder] && !app.left.repo);
    Send(@"cloneRepository:");
    UNTIL(Sheet());
    CHECK(fields().count == 3 && [fields()[1].stringValue.stringByExpandingTildeInPath isEqualToString:folder]);
    CheckFits(Sheet().contentView, @"cloning");
    // What cannot work is said in the window.
    Press(@"Clone");
    CHECK(Holds(Sheet().contentView, @"https:// or ssh://"));
    type(0, @"https://me:secret@example.com/x");
    Press(@"Clone");
    CHECK(Holds(Sheet().contentView, @"Take the password out"));
    CheckFits(Sheet().contentView, @"cloning, with a long message");
    // The name follows the address, until there is another one.
    type(0, @"https://github.com/alex/shop.git");
    CHECK([fields()[2].stringValue isEqualToString:@"shop"] && !Holds(Sheet().contentView, @"Take the password out"));
    ShotOf(Sheet(), @"git-clone");
    fields()[2].stringValue = @"";
    Press(@"Clone");
    CHECK(Holds(Sheet().contentView, @"Enter a name."));
    fields()[2].stringValue = @"my shop";
    type(0, [@"git clone me@test:" stringByAppendingString:shop]);
    CHECK([fields()[2].stringValue isEqualToString:@"my shop"]);
    Press(@"Clone");
    UNTIL([app.left.path.lastPathComponent isEqualToString:@"my shop"] && Row(app.left, @"index.html") && app.left.repo);
    CHECK(!Sheet());
    // Its name is taken now.
    [app.left go:folder];
    UNTIL([app.left.path isEqualToString:folder] && Row(app.left, @"my shop"));
    Send(@"cloneRepository:");
    UNTIL(Sheet());
    type(0, [@"me@test:" stringByAppendingString:shop]);
    fields()[2].stringValue = @"my shop";
    Press(@"Clone");
    CHECK(Holds(Sheet().contentView, @"already exists"));
    // The server says no: nothing is left, and the command for Terminal is there.
    type(0, @"me@denied:x/other.git");
    fields()[2].stringValue = @"other";
    Press(@"Clone");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"git ls-remote"));
    CHECK(![MGFileOps exists:P(folder, @"other")]);
    Press(@"Close");
    UNTIL(!Sheet());
    // A new one, where files are already.
    Put(folder, @"notes/a.txt", @"a");
    [app.left go:P(folder, @"notes")];
    UNTIL([app.left.path.lastPathComponent isEqualToString:@"notes"] && Row(app.left, @"a.txt"));
    Send(@"cloneRepository:");
    UNTIL(Sheet());
    Press(@"Create Here");
    UNTIL(app.left.repo && [app.left.repo.branch isEqualToString:@"main"]);
    CHECK(Row(app.left, @"a.txt"));
    Send(@"cloneRepository:");
    UNTIL(Sheet());
    type(1, P(folder, @"notes"));
    Press(@"Create Here");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"already belongs"));
    Press(@"OK");
    UNTIL(!Sheet());
    setenv("PATH", path.UTF8String, 1);
    [app.left go:shop];
    UNTIL(app.left.repo && Row(app.left, @"index.html"));
}

/// Who wrote the lines, in the window of a text.
static void TestGitPeople(NSString *shop) {
    [app.left go:shop];
    UNTIL(Row(app.left, @"index.html") && app.left.repo);
    Select(app.left, @[@"index.html"]);
    CHECK([app canGit:@"gitPeople:"]);
    Send(@"gitPeople:");
    __block NSWindow *w;
    UNTIL((w = WindowTitled(@"index.html")) && CodeIn(w).people);
    MGCode *c = CodeIn(w);
    NSUInteger lines = [c.text componentsSeparatedByString:@"\n"].count - 1;
    CHECK(c.people.count == lines && [c.people commitOf:0].author.length);
    NSButton *(^button)(void) = ^NSButton * {
        for (NSTitlebarAccessoryViewController *t in w.titlebarAccessoryViewControllers) { id b = Find(t.view, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [v.toolTip isEqualToString:@"Who Changed the Lines"]; }); if (b) return b; }
        return nil;
    };
    CHECK([button() state] == NSControlStateValueOn);
    NSView *side = [c valueForKey:@"numbersView"];
    CGFloat wide = side.frame.size.width;
    CHECK([[side performSelector:@selector(personAt:) withObject:0] containsString:[c.people commitOf:0].subject]);
    // A new line belongs to nobody, and what is typed makes the column pale until it is saved.
    [w.windowController performSelector:@selector(edit:) withObject:nil];
    [c.view insertText:@"<!-- new -->\n" replacementRange:NSMakeRange(0, 0)];
    CHECK(c.peopleAreOld && c.people.count == lines);
    [w.windowController performSelector:@selector(saveDocument:) withObject:nil];
    UNTIL(c.people.count == lines + 1);
    CHECK(!c.peopleAreOld && ![c.people commitOf:0] && [c.people commitOf:1]);
    ShotOf(w, @"git-people");
    // Without numbers only the people.
    c.numbers = NO;
    [c layoutSubtreeIfNeeded];
    CHECK(side.frame.size.width < wide && !side.hidden);
    c.numbers = YES;
    // A click goes to the commit.
    [c layoutSubtreeIfNeeded];
    CGFloat height = c.view.layoutManager.numberOfGlyphs ? [c.view.layoutManager lineFragmentRectForGlyphAtIndex:0 effectiveRange:NULL].size.height : 0;
    NSPoint p = [side convertPoint:NSMakePoint(12, c.view.textContainerOrigin.y + height * 1.5) toView:nil];
    NSString *wanted = [c.people commitOf:1].identifier;
    [side mouseDown:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:p modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
    MGGitWindow *g = [MGGitWindow windowOf:app.left.repo];
    CHECK(g && g.page == MGGitPageHistory);
    UNTIL([[[g valueForKey:@"history"] valueForKeyPath:@"shown.identifier"] isEqual:wanted]);
    [g.window performClose:nil];
    [button() performClick:nil];
    CHECK(!c.people && [button() state] == NSControlStateValueOff);
    [w close];
    GitIn(shop, @"checkout -q -- index.html");
    // A new file has nobody, and a folder outside has no such button.
    Put(shop, @"fresh.txt", @"x\n");
    [MGEditor openPeople:P(shop, @"fresh.txt") failed:nil];
    UNTIL((w = WindowTitled(@"fresh.txt")) && [[[w.windowController valueForKey:@"note"] stringValue] isEqualToString:@"Git does not keep any version of this file yet."]);
    [w close];
    [NSFileManager.defaultManager removeItemAtPath:P(shop, @"fresh.txt") error:nil];
    // The same for a version from the past.
    NSString *first = [[GitIn(shop, @"rev-list --max-parents=0 HEAD") componentsSeparatedByString:@"\n"] firstObject];
    [app.left go:[MGGitSpace pathOf:@"" in:app.left.repo.place.root commit:first called:nil]];
    UNTIL([MGGitSpace at:app.left.path] && Row(app.left, @"index.html"));
    Select(app.left, @[@"index.html"]);
    CHECK([app canGit:@"gitPeople:"]);
    Send(@"gitPeople:");
    UNTIL((w = WindowTitled(@"index.html")) && CodeIn(w).people);
    CHECK([[CodeIn(w).people commitOf:0].identifier isEqualToString:first]);
    [w close];
    [app.left go:shop];
    UNTIL(app.left.repo);
}

/// "My Projects" in the sidebar.
static void TestGitProjects(NSString *blog) {
    NSTableView *table = Find(Sidebar(), ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    NSArray *(^titles)(void) = ^{ return [[Sidebar() valueForKey:@"spots"] valueForKey:@"title"]; };
    NSView *(^cell)(NSString *) = ^NSView *(NSString *title) { NSUInteger row = [titles() indexOfObject:title]; return row == NSNotFound ? nil : [table viewAtColumn:0 row:row makeIfNecessary:YES]; };
    NSMenu *(^menuOf)(NSString *) = ^(NSString *title) {
        Method clicked = class_getInstanceMethod(NSTableView.class, @selector(clickedRow));
        NSInteger row = [titles() indexOfObject:title];
        IMP real = method_setImplementation(clicked, imp_implementationWithBlock(^NSInteger(id t) { return row; }));
        [table.menu.delegate menuNeedsUpdate:table.menu];
        method_setImplementation(clicked, real);
        return table.menu;
    };
    void (^choose)(NSString *, NSString *) = ^(NSString *title, NSString *command) {
        NSMenu *menu = menuOf(title);
        NSInteger i = [menu indexOfItemWithTitle:command];
        CHECK(i >= 0);
        if (i >= 0) [menu performActionForItemAtIndex:i];
    };
    NSString *shop = P(blog.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent, @"Past/shop");
    // Who has had a window of Git is there, with what waits in it.
    CHECK([titles() containsObject:@"My Projects"] && cell(@"blog") && cell(@"shop"));
    UNTIL(Holds(cell(@"blog"), @"●") && Holds(cell(@"shop"), @"↑1"));
    CHECK([cell(@"shop").toolTip containsString:@"Commits to send: 1"] && [cell(@"blog").toolTip containsString:@"Changed files: "]);
    [app.window layoutIfNeeded];
    for (NSString *name in @[@"blog", @"shop"]) CheckFitsInside(cell(name), @"a project");
    ShotOf(app.window, @"git-projects");
    Put(shop, @"one more.txt", @"1");
    choose(@"My Projects", @"Check All Servers");
    UNTIL(Holds(cell(@"shop"), @"● 1"));
    UNTIL(!app.queue.busy);
    // A folder that was moved.
    [app.left go:left]; [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
    NSString *root = nil;
    for (MGProject *p in MGProjects.shared.repositories) if ([p.name isEqualToString:@"shop"]) root = p.path;
    [NSFileManager.defaultManager moveItemAtPath:root toPath:[root stringByAppendingString:@"2"] error:nil];
    choose(@"My Projects", @"Check All Servers");
    UNTIL([cell(@"shop").toolTip containsString:@"not there now"]);
    [NSFileManager.defaultManager moveItemAtPath:[root stringByAppendingString:@"2"] toPath:root error:nil];
    choose(@"shop", @"Remove from List");
    CHECK(!cell(@"shop") && [MGFileOps exists:root]);
    // More than eight
    for (int i = 0; i < 9; i++) [MGProjects.shared add:[NSString stringWithFormat:@"/nowhere/number %d", i]];
    CHECK(cell(@"number 6") && !cell(@"number 7") && cell(@"More…"));
    for (MGProjectRow *r in Sidebar().projects.copy) if (r.run) r.run();
    CHECK(cell(@"number 8") && cell(@"Fewer"));
    // Fifty of them cost the window nothing that could be felt.
    for (int i = 9; i < 50; i++) [MGProjects.shared add:[NSString stringWithFormat:@"/nowhere/number %d", i]];
    double took = Milliseconds(^{ [NSNotificationCenter.defaultCenter postNotificationName:MGProjectsChanged object:MGProjects.shared]; });
    printf("fifty projects shown in %.1f ms\n", took);
    CHECK(took < 30);
    for (int i = 9; i < 50; i++) [MGProjects.shared remove:[NSString stringWithFormat:@"/nowhere/number %d", i]];
    for (int i = 0; i < 9; i++) [MGProjects.shared remove:[NSString stringWithFormat:@"/nowhere/number %d", i]];
    CHECK(!cell(@"Fewer"));
    // Without Git there are none; the list stays.
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"git"];
    Sidebar().seen();
    CHECK(!cell(@"blog") && ![titles() containsObject:@"My Projects"]);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"git"];
    Sidebar().seen();
    CHECK(cell(@"blog") != nil);
    // By hand
    [app.left go:blog];
    UNTIL(app.left.repo != nil);
    [app.left focusList];
    [app menuNeedsUpdate:app.gitMenu];
    NSMenuItem *item = GitItem(@"gitProject:");
    CHECK(Allowed(@"gitProject:"));
    CHECK([item.title isEqualToString:@"Remove from My Projects"]);
    Send(@"gitProject:");
    CHECK(!cell(@"blog") && Allowed(@"gitProject:") && [item.title isEqualToString:@"Add to My Projects"]);
    Send(@"gitProject:");
    CHECK(cell(@"blog") != nil);
    [MGProjects.shared remove:MGProjects.shared.repositories.firstObject.path];
}

/// People, branches, search and comparing in a repository with a past.
/// A folder as it was: shown, copied, compared, and never changed.
static void TestGitPast(MGGitRepo *repo) {
    NSString *root = repo.place.root, *here = P(home, @"PastCopies");
    [NSFileManager.defaultManager createDirectoryAtPath:here withIntermediateDirectories:YES attributes:nil error:nil];
    MGGitWindow.visit(repo, [MGGitVersion named:@"HEAD~1" reference:@"HEAD~1"]);
    UNTIL([MGGitSpace at:app.left.path] || [MGGitSpace at:app.right.path]);
    MGPanel *past = [MGGitSpace at:app.right.path] ? app.right : app.left, *now = past == app.right ? app.left : app.right;
    UNTIL(past.items.count > 1);
    CHECK(app.active == past);
    CHECK(!past.repo);
    CHECK(!Allowed(@"newFolder:"));
    CHECK(!Allowed(@"rename:") && !Allowed(@"moveToTrash:"));
    CHECK(!Allowed(@"moveToOther:"));
    CHECK(Allowed(@"gitPast:") && !Allowed(@"gitPush:"));
    [app.window layoutIfNeeded];
    CheckFits(app.window.contentView, @"a folder from the past");
    ShotOf(app.window, @"git-folder-past");
    MGItem *file;
    for (MGItem *it in past.items) if (!it->isFolder && !it->isParent) { file = it; break; }
    CHECK(file != nil);
    if (!file) return;
    [past goTo:past.place select:file->name];
    UNTIL([past.cursor->name isEqualToString:file->name]);
    CHECK(Allowed(@"copyToOther:") && Allowed(@"gitDiff:") && Allowed(@"copy:"));
    // Its text is only for reading: what somebody would write into the copy would be lost.
    Send(@"quickLook:");
    __block NSWindow *text;
    UNTIL((text = WindowTitled(file->name)) != nil);
    CHECK(!ButtonNamed(text.contentView.superview, @"Edit"));
    [(MGEditor *)text.windowController edit:nil];
    CHECK(!CodeIn(text).editable && Holds(text.contentView, @"can only be read"));
    [text close];
    [past focusList];
    [now go:here];
    UNTIL([now.path isEqualToString:here]);
    [app panelBecameActive:past];
    [NSApp sendAction:@selector(copyToOther:) to:app from:nil];
    NSString *copied = P(here, file->name);
    UNTIL([MGFileOps exists:copied]);
    NSData *is = [NSData dataWithContentsOfFile:copied], *was = [MGProcess run:MGGitProgram.find.path arguments:@[@"show", [@"HEAD~1:" stringByAppendingString:file->name]] folder:root input:nil].output;
    CHECK([is isEqual:was]);
    // The same content counts as the same, though the dates differ.
    UNTIL(now.items.count == 2);
    [NSApp sendAction:@selector(comparePanels:) to:app from:nil];
    __block MGItem *twin;
    UNTIL((twin = Row(past, file->name)) && twin->compare == MGCompareNone);
    [@"other" writeToFile:copied atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [now reload];
    UNTIL(Row(now, file->name)->size == 5);
    [NSApp sendAction:@selector(comparePanels:) to:app from:nil];   // the old signs go
    [NSApp sendAction:@selector(comparePanels:) to:app from:nil];
    UNTIL(Row(past, file->name)->compare == MGCompareDifferent);
    // A version that is gone leads to the folder of today.
    [now newTab:[MGGitSpace pathOf:@"" in:root commit:@"0123456789012345678901234567890123456789" called:@"gone"]];
    UNTIL([now.path isEqualToString:root]);
    [app panelBecameActive:now];
    [NSApp sendAction:@selector(closeTab:) to:app from:nil];
    [past go:root];
    UNTIL([past.path isEqualToString:root.stringByStandardizingPath]);
}

static void TestGitHistory(void) {
    NSString *shop = MakeHistory(P(home, @"Past"));
    [app.left go:shop];
    UNTIL([app.left.repo.place.root.lastPathComponent isEqualToString:@"shop"] && app.left.repo.status.ahead == 1);
    MGGitRepo *repo = app.left.repo;
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageHistory path:nil];
    NSWindow *w = git.window;
    [w setContentSize:NSMakeSize(1240, 760)];
    MGGitHistory *history = git.history;
    UNTIL(history.list.count == 11 && git.side.list.count > 5);
    [w layoutIfNeeded];
    ShotOf(w, @"git-past");
    CheckFits(w.contentView, @"window of Git with a past");
    for (NSNumber *width in @[@1100, @1099, @900]) {
        [w setContentSize:NSMakeSize(width.doubleValue, 640)];
        [w layoutIfNeeded];
        CHECK(git.isNarrow == (width.intValue < 1100));
        CheckFits(w.contentView, [NSString stringWithFormat:@"window of Git, %@ wide", width]);
        ShotOf(w, [NSString stringWithFormat:@"git-past-%@", width]);
    }
    [w setContentSize:NSMakeSize(1240, 760)];

    // Search: small and capital letters are the same, also those that only some languages have.
    void (^search)(NSString *) = ^(NSString *text) { history.field.stringValue = text; [history.field sendAction:history.field.action to:history.field.target]; [history.field.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:history.field]]; };
    search(@"ŻÓŁW");
    UNTIL(history.list.selected >= 0 && [history.list.spoken(history.list.selected) containsString:@"Żółw"]);
    ShotOf(w, @"git-past-found");
    search(@"");

    // One person
    [history showPerson:@"Maria Kowalska" mail:@"maria@example.com"];
    UNTIL(history.list.count == 3);
    ShotOf(w, @"git-past-person");
    [history showPerson:nil mail:nil];
    UNTIL(history.list.count == 11);

    // One branch
    MGGitBranch *payment, *newsletter;
    for (MGGitBranch *b in ((id<MGGitHost>)git).references) if (b.kind == MGGitHere) { if ([b.name isEqualToString:@"payment"]) payment = b; else if ([b.name isEqualToString:@"newsletter"]) newsletter = b; }
    CHECK(payment && newsletter);
    if (!payment || !newsletter) return;
    [history showBranch:payment];
    UNTIL(history.list.count == 4);
    [history showBranch:nil];
    UNTIL(history.list.count == 11);

    // A branch against the main one
    [(id<MGGitHost>)git compareWithMain:newsletter];
    UNTIL(MGGitCompare.current.window.visible && MGGitCompare.current.diff.places > 0);
    Wait(0.3);
    ShotOf(MGGitCompare.current.window, @"git-against-main");
    CheckFits(MGGitCompare.current.window.contentView, @"branch against the main one");
    [MGGitCompare.current.window close];

    // The column on the left in a narrow window
    [w setContentSize:NSMakeSize(900, 560)];
    [git findBranch];
    NSWindow *(^column)(void) = ^NSWindow *{ for (NSWindow *p in NSApp.windows) if (p.visible && [p.className containsString:@"Popover"]) return p; return nil; };
    UNTIL(column() != nil);
    Wait(0.4);
    CheckFits(column().contentView, @"branches of a narrow window");
    ShotOf(column(), @"git-past-column");
    [w close];
    UNTIL(!column());
    TestGitPast(repo);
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
    MGDiffView *diff = Find(git.changes.right, ^BOOL(NSView *v) { return [v isKindOfClass:MGDiffView.class]; });
    UNTIL(git.changes.list.count == 6 && diff.added == 3);
    NSTextView *message = Find(git.changes.center, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
    [message insertText:@"-" replacementRange:NSMakeRange(0, message.string.length)];
    [w layoutIfNeeded];
    CHECK(NSEqualSizes(w.contentView.frame.size, NSMakeSize(900, 560)));
    git.page = MGGitPageHistory;
    UNTIL(git.history.list.count == 3 && git.history.files.count == 6);
    for (NSNumber *width in @[@900, @1240]) {
        for (MGGitSheet page = MGGitPageChanges; page <= MGGitPageHistory; page++) {
            [w setContentSize:NSMakeSize(width.doubleValue, width.intValue == 900 ? 560 : 760)];
            git.page = page;
            [w layoutIfNeeded];
            CheckFits(w.contentView, [NSString stringWithFormat:@"%@, Git, page %ld, %@ wide", code, (long)page, width]);
            ShotOf(w, [NSString stringWithFormat:@"%@-git-%@-%@", code, page ? @"history" : @"changes", width]);
        }
    }
    // Warnings, a long description, and what waits aside
    Put(app.left.path, @"later.txt", @"1");
    GitIn(app.left.path, @"stash push -q -u -m Later -- later.txt");
    Put(app.left.path, @"access.txt", [@"AKIA" stringByAppendingString:@"ABCDEFGHIJKLMNOP\n"]);
    Put(app.left.path, @"server.pem", @"1");
    [NSFileManager.defaultManager createFileAtPath:P(app.left.path, @"film.mov") contents:nil attributes:nil];
    truncate(P(app.left.path, @"film.mov").fileSystemRepresentation, 120 * 1000 * 1000);
    git.page = MGGitPageChanges;
    UNTIL(git.changes.list.count == 9 && git.shelved.count == 1);
    [message insertText:[@"" stringByPaddingToLength:75 withString:@"long " startingAtIndex:0] replacementRange:NSMakeRange(0, message.string.length)];
    for (NSNumber *width in @[@900, @1240]) {
        [w setContentSize:NSMakeSize(width.doubleValue, width.intValue == 900 ? 560 : 760)];
        for (MGGitSheet page = MGGitPageChanges; page <= MGGitPageAside; page += 2) {
            git.page = page;
            UNTIL(page == MGGitPageChanges || git.aside.files.count == 1);
            [git sayDone:L(@"The commit is corrected.")];
            [w layoutIfNeeded];
            CheckFits(w.contentView, [NSString stringWithFormat:@"%@, Git, %@, %@ wide", code, page ? @"put aside" : @"warnings", width]);
            ShotOf(w, [NSString stringWithFormat:@"%@-git-%@-%@", code, page ? @"aside" : @"warnings", width]);
        }
    }
    git.page = MGGitPageChanges;
    [(NSButton *)Find(git.changes.center, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:L(@"Put Aside")]; }) performClick:nil];
    UNTIL(w.attachedSheet != nil);
    CheckFits(w.attachedSheet.contentView, [code stringByAppendingString:@", putting aside"]);
    ShotOf(w.attachedSheet, [code stringByAppendingString:@"-git-put-aside"]);
    [ButtonIn(w.attachedSheet, L(@"Cancel")) performClick:nil];
    UNTIL(!w.attachedSheet);
    for (NSString *name in @[@"access.txt", @"server.pem", @"film.mov"]) [NSFileManager.defaultManager removeItemAtPath:P(app.left.path, name) error:nil];
    GitIn(app.left.path, @"stash drop -q");
    UNTIL(git.changes.list.count == 6 && !git.shelved.count);
    [MGGitCompare open:repo from:MGGitVersion.last to:MGGitVersion.disk paths:nil file:@"index.html"];
    UNTIL(MGGitCompare.current.diff.added == 3);
    NSWindow *differences = MGGitCompare.current.window;
    [differences setContentSize:differences.contentMinSize];
    [differences layoutIfNeeded];
    CheckFits(differences.contentView, [code stringByAppendingString:@", window of differences"]);
    ShotOf(differences, [code stringByAppendingString:@"-git-differences"]);
    [differences close];
    TestGitReasons(repo, w, code);
    [w close];
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left] && !app.left.repo);
    TestJoiningWords(code);
    TestLineWords(code);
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

/// A project of many years: 95 000 commits with branches that come back, and 2000 branches that are still there.
static void MeasureHistory(void) {
    enum { Commits = 95000, Branches = 2000, Alone = 4 };   // the first side branch never comes back
    NSString *folder = P(left, @"years");
    GitIn(left, @"init -q years");
    NSMutableString *all = [NSMutableString string];
    for (int i = 1; i <= Commits; i++) {
        BOOL side = i % 20 > 10 && i % 20 < 15, merge = i % 20 == 15 && i > 20;
        [all appendFormat:@"commit refs/heads/%@\nmark :%d\ncommitter Person %d <p%d@example.com> %d +0100\ndata <<E\nChange number %d of the shop\nE\n", side ? @"topic" : @"main", i, i % 40, i % 40, 1100000000 + i * 5000, i];
        if (i > 1) [all appendFormat:@"from :%d\n", i % 20 == 15 ? i - 5 : i - 1];
        if (merge) [all appendFormat:@"merge :%d\n", i - 1];
        if (i % 100 == 1) [all appendFormat:@"M 100644 inline file%d.txt\ndata <<E\n%d\nE\n", i % 7, i];
        [all appendString:@"\n"];
    }
    for (int i = 0; i < Branches; i++) [all appendFormat:@"reset refs/heads/work/task-%d\nfrom :%d\n\n", i, Commits - i * 40];
    MGProcess *made = [MGProcess run:MGGitProgram.find.path arguments:@[@"fast-import", @"--quiet"] folder:folder input:[all dataUsingEncoding:NSUTF8StringEncoding]];
    CHECK(made.status == 0);
    GitIn(folder, @"reset -q --hard main");
    WatchStalls();
    [app.left go:folder];
    UNTIL([app.left.path isEqualToString:folder] && app.left.repo.status);
    __block MGGitWindow *git;
    stall = 0;
    double first = Milliseconds(^{ git = [MGGitWindow open:app.left.repo page:MGGitPageHistory path:nil]; UNTIL(git.history.list.count > 100); [git.window displayIfNeeded]; });
    printf("history of 95 000          first page %6.0f ms, longest block %.1f\n", first, stall);
    CHECK(first < 1000);
    MGGitList *list = git.history.list;
    stall = 0;
    double whole = Milliseconds(^{
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:60];
        while (list.count < Commits - Alone && end.timeIntervalSinceNow > 0) {
            [list.table scrollRowToVisible:list.table.numberOfRows - 1];
            [git.window displayIfNeeded];
            [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
        }
    });
    printf("                           to its end %6.0f ms, %ld rows, longest block %.1f\n", whole, (long)list.count, stall);
    CHECK(list.count == Commits - Alone);
    MGGitSide *side = git.side;
    UNTIL(side.list.count > Branches / 2 || side.field.window);
    double worst = 0;
    for (NSString *text in @[@"t", @"ta", @"tas", @"task", @"task-1", @"task-19", @"task-199", @""]) {
        stall = 0;
        double took = Milliseconds(^{
            side.field.stringValue = text;
            [side.field sendAction:side.field.action to:side.field.target];
            if ([side.field.delegate respondsToSelector:@selector(controlTextDidChange:)]) [side.field.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:side.field]];
            [git.window displayIfNeeded];
        });
        Wait(0.2);
        worst = MAX(worst, MAX(took, stall));
    }
    printf("search in 2000 branches    worst %6.1f ms a letter\n", worst);
    CHECK(worst < 50);
    [git close];
}

#pragma mark - Bringing together

/// A cookbook with a branch that changes the same lines, deletes a file that is changed here, and has another picture.
static NSString *MakeCookbook(NSString *folder) {
    NSString *book = P(folder, @"cookbook");
    [NSFileManager.defaultManager createDirectoryAtPath:book withIntermediateDirectories:YES attributes:nil error:nil];
    NSData *(^picture)(NSColor *) = ^(NSColor *color) {
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:240 pixelsHigh:160 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [color set];
        NSRectFill(NSMakeRect(0, 0, 240, 160));
        [NSGraphicsContext restoreGraphicsState];
        return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    };
    NSString *(^menu)(NSString *, NSString *, NSString *) = ^(NSString *title, NSString *soup, NSString *price) {
        NSMutableString *text = [NSMutableString stringWithFormat:@"/* Menu of the week */\nconst title = \"%@\";\n\nfunction menu() {\n    const soups = [];\n", title];
        [text appendString:soup];
        [text appendString:@"    return soups;\n}\n"];
        for (int i = 1; i <= 30; i++) [text appendFormat:@"add(\"Dish number %d\", %d);\n", i, 10 + i];
        [text appendFormat:@"const price = %@;\nshow(menu(), price);\n", price];
        return text;
    };
    GitIn(book, @"init -q -b main");
    GitIn(book, @"config user.name Alex");
    GitIn(book, @"config user.email alex@example.com");
    Put(book, @"menu.js", menu(@"Menu", @"    soups.push(\"tomato\");\n", @"20"));
    Put(book, @"notes.txt", @"Buy flour.\n");
    [picture(NSColor.systemOrangeColor) writeToFile:P(book, @"cover.png") atomically:YES];
    GitIn(book, @"add .");
    GitIn(book, @"commit -q -m First-recipes");
    GitIn(book, @"checkout -q -b summer");
    Put(book, @"menu.js", menu(@"Summer menu", @"    soups.push(\"gazpacho\");\n    soups.push(\"cold beetroot\");\n", @"24"));
    GitIn(book, @"rm -q notes.txt");
    [picture(NSColor.systemGreenColor) writeToFile:P(book, @"cover.png") atomically:YES];
    GitIn(book, @"commit -q -a -m Summer-dishes");
    GitIn(book, @"checkout -q main");
    Put(book, @"menu.js", menu(@"Menu of Alex", @"    soups.push(\"tomato with basil\");\n", @"22"));
    Put(book, @"notes.txt", @"Buy flour and yeast.\n");
    [picture(NSColor.systemRedColor) writeToFile:P(book, @"cover.png") atomically:YES];
    GitIn(book, @"commit -q -a -m Basil");
    return book;
}

static MGGitBranch *BranchOf(MGGitWindow *git, NSString *name) { for (MGGitBranch *b in git.references) if ([b.shown isEqualToString:name]) return b; return nil; }
/// Presses a command in the menu of a branch.
static BOOL PressBranch(MGGitWindow *git, NSString *name, NSString *title) {
    for (NSUInteger i = 0; i < git.side.list.count; i++) {
        if (![git.side.list.spoken(i) hasPrefix:name]) continue;
        NSMenu *menu = git.side.list.menuFor(i);
        NSInteger at = [menu indexOfItemWithTitle:title];
        if (at < 0 || ![menu itemAtIndex:at].enabled) continue;
        [menu performActionForItemAtIndex:at];
        return YES;
    }
    return NO;
}
static NSMenuItem *CommitItem(MGGitWindow *git, NSUInteger row, NSString *title) { return [git.history.list.menuFor(row) itemWithTitle:title]; }
/// The menu offers it only when nothing is going on, and the window may just be reading what another program has done.
static void PressCommit(MGGitWindow *git, NSUInteger row, NSString *title) {
    UNTIL(CommitItem(git, row, title).enabled);
    NSMenuItem *item = CommitItem(git, row, title);
    [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]];
}
static void PressItem(NSMenuItem *item) { [item.menu performActionForItemAtIndex:[item.menu indexOfItem:item]]; }

@interface MGGitWindow (Tests)
- (void)join:(void (^)(MGGitSaid said))work;
@end

/// The questions and pages for bringing together, in one language.
static void TestJoiningWords(NSString *code) {
    NSString *folder = P(home, @"JoinWords"), *book = P(folder, @"cookbook");
    if (!Exists(book)) {
        MakeCookbook(folder);
        for (NSString *name in @[@"bread", @"cake"]) { Put(book, [name stringByAppendingString:@".txt"], @"1\n"); GitIn(book, @"add ."); GitIn(book, [@"commit -q -m Recipe-for-" stringByAppendingString:name]); }
        GitIn(book, @"branch old HEAD~1");
        Put(book, @"notes.txt", @"Buy flour, yeast and salt.\n");
    }
    NSString *was = app.left.path;
    [app.left go:book];
    UNTIL(app.left.repo.status && Row(app.left, @"menu.js"));
    MGGitRepo *repo = app.left.repo;
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageHistory path:nil];
    NSWindow *w = git.window;
    [w setContentSize:NSMakeSize(900, 560)];
    UNTIL(BranchOf(git, @"summer") && Holds(w.contentView, [L(@"Commits not sent yet: %@") substringToIndex:6]));
    [w layoutIfNeeded];
    CheckFits(w.contentView, [code stringByAppendingString:@", Git, commits to be sent"]);
    void (^look)(NSString *, NSString *, void (^)(MGGitSaid)) = ^(NSString *what, NSString *button, void (^ask)(MGGitSaid)) {
        [git join:ask];
        UNTIL(w.attachedSheet != nil);
        [w.attachedSheet layoutIfNeeded];
        CheckFits(w.attachedSheet.contentView, [NSString stringWithFormat:@"%@, Git, %@", code, what]);
        ShotOf(w.attachedSheet, [NSString stringWithFormat:@"%@-git-%@", code, what]);
        [ButtonIn(w.attachedSheet, button) performClick:nil];
        UNTIL(!w.attachedSheet && !git.isBusy);
    };
    NSString *cancel = L(@"Cancel");
    MGGitCommit *last = [repo.git unsent:nil].firstObject;
    look(@"move", cancel, ^(MGGitSaid said) { [MGGitWork moveOnto:BranchOf(git, @"summer") of:repo in:w then:said]; });
    look(@"order", cancel, ^(MGGitSaid said) { [MGGitWork orderOf:repo in:w then:said]; });
    look(@"clean", cancel, ^(MGGitSaid said) { [MGGitWork cleanUp:repo in:w then:said]; });
    look(@"remove", cancel, ^(MGGitSaid said) { [MGGitWork remove:BranchOf(git, @"summer") of:repo in:w then:said]; });
    look(@"revert", cancel, ^(MGGitSaid said) { [MGGitWork revert:last of:repo in:w then:said]; });
    look(@"take", cancel, ^(MGGitSaid said) { [MGGitWork takeOver:@[last] of:repo in:w then:said]; });
    [git join:^(MGGitSaid said) { [MGGitWork merge:BranchOf(git, @"summer") of:repo in:w then:said]; }];
    UNTIL(w.attachedSheet != nil);
    CheckFits(w.attachedSheet.contentView, [code stringByAppendingString:@", Git, merging"]);
    ShotOf(w.attachedSheet, [code stringByAppendingString:@"-git-merge"]);
    [ButtonIn(w.attachedSheet, L(@"Merge")) performClick:nil];
    UNTIL(git.page == MGGitPageConflicts && git.conflicts.open == 3 && !git.isBusy);
    for (NSNumber *width in @[@900, @1240]) for (NSUInteger i = 0; i < 3; i++) {
        [w setContentSize:NSMakeSize(width.doubleValue, width.intValue == 900 ? 560 : 760)];
        git.conflicts.list.selected = i;
        git.conflicts.list.chosen();
        UNTIL((git.conflicts.result != nil) == (i == 1) && Holds(git.conflicts.right, @[@"cover", @"menu", @"notes"][i]));
        [w layoutIfNeeded];
        CheckFits(w.contentView, [NSString stringWithFormat:@"%@, Git, conflict %lu, %@ wide", code, (unsigned long)i, width]);
        ShotOf(w, [NSString stringWithFormat:@"%@-git-conflict-%lu-%@", code, (unsigned long)i, width]);
    }
    git.conflicts.list.selected = 1;
    git.conflicts.list.chosen();
    UNTIL(git.conflicts.result != nil);
    [ButtonIn(w, L(@"Mine Everywhere")) performClick:nil];
    [git.conflicts finishFile];
    UNTIL(git.conflicts.open == 2 && !git.isBusy);
    [ButtonIn(w, L(@"Abort and Return")) performClick:nil];
    UNTIL(w.attachedSheet != nil);
    [ButtonIn(w.attachedSheet, L(@"Abort and Return")) performClick:nil];
    UNTIL(!git.standing && !git.isBusy && [[NSString stringWithContentsOfFile:P(book, @"notes.txt") encoding:NSUTF8StringEncoding error:nil] hasSuffix:@"salt.\n"]);
    [git.window close];
    [MGProjects.shared remove:repo.place.root];
    [app.left go:was];
    UNTIL([app.left.path isEqualToString:was] && app.left.items.count);
}

static void TestGitJoining(void) {
    NSString *book = MakeCookbook(P(home, @"Joins")), *server = P(home, @"Joins/server.git");
    [app.left go:book];
    UNTIL(app.left.repo.status && Row(app.left, @"menu.js"));
    MGGitRepo *repo = app.left.repo;
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageHistory path:nil];
    NSWindow *w = git.window;
    [w setContentSize:NSMakeSize(1240, 760)];
    NSWindow *(^sheet)(void) = ^{ return w.attachedSheet; };
    NSString *(^file)(NSString *) = ^NSString *(NSString *name) { return [NSString stringWithContentsOfFile:P(book, name) encoding:NSUTF8StringEncoding error:nil]; };
    MGGitList *files = git.conflicts.list;
    NSInteger (^row)(NSString *) = ^NSInteger(NSString *name) { for (NSUInteger i = 0; i < files.count; i++) if ([files.spoken(i) hasPrefix:name]) return i; return -1; };
    void (^choose)(NSString *) = ^(NSString *name) { files.selected = row(name); files.chosen(); };
    UNTIL(BranchOf(git, @"summer") != nil && git.side.list.count > 2);

    // The question says beforehand what will not fit.
    CHECK(PressBranch(git, @"summer", @"Merge into main…"));
    UNTIL(sheet() != nil);
    CHECK(Holds(sheet().contentView, @"From summer into main come commits: 1") && Holds(sheet().contentView, @"Files with a conflict: 3") && Holds(sheet().contentView, @"menu.js"));
    [ButtonIn(sheet(), @"Merge") performClick:nil];
    UNTIL(git.page == MGGitPageConflicts && files.count == 3 && git.conflicts.open == 3);
    CHECK(Holds(w.contentView, @"The branch summer is being merged into main.") && !git.conflicts.isReady);
    // Its picture
    choose(@"cover.png");
    UNTIL(Find(git.conflicts.right, ^BOOL(NSView *v) { return [v isKindOfClass:NSImageView.class] && ((NSImageView *)v).image.size.width == 240; }));
    CHECK(ButtonIn(w, @"Take the Other") && !git.conflicts.result);
    ShotOf(w, @"git-conflict-picture");
    CheckFits(w.contentView, @"window of Git, conflict of pictures");
    // The text: two places from the title to the soup, and the price
    choose(@"menu.js");
    UNTIL(git.conflicts.result != nil);
    NSTextView *result = git.conflicts.result;
    NSButton *done = ButtonIn(w, @"Done, Next File");
    CHECK(done && !done.enabled && Holds(w.contentView, @"conflict 1 of 3") && [result.string containsString:@"Menu of Alex"] && [result.string containsString:@"Summer menu"]);
    ShotOf(w, @"git-conflict");
    CheckFits(w.contentView, @"window of Git, conflict");
    [ButtonIn(w, @"Take Mine") performClick:nil];
    CHECK(![result.string containsString:@"Summer menu"] && [result.string containsString:@"Menu of Alex"] && !done.enabled);
    [result.undoManager undo];
    CHECK([result.string containsString:@"Summer menu"]);
    [ButtonIn(w, @"Take the Other") performClick:nil];
    CHECK([result.string containsString:@"Summer menu"] && ![result.string containsString:@"Menu of Alex"]);
    [ButtonIn(w, @"Next Conflict") performClick:nil];
    CHECK(Holds(w.contentView, @"conflict 2 of 3"));
    [ButtonIn(w, @"Take Both") performClick:nil];
    NSRange basil = [result.string rangeOfString:@"tomato with basil"];
    CHECK(basil.length && [result.string containsString:@"gazpacho"]);
    [git.conflicts goToNext];
    CHECK(Holds(w.contentView, @"conflict 3 of 3") && !done.enabled);
    // Written by hand, which is a choice as well
    [result insertText:@"const price = 23;" replacementRange:[result.string rangeOfString:@"const price = 22;\nconst price = 24;"]];
    CHECK(done.enabled);
    [result insertText:@"basil and cream" replacementRange:[result.string rangeOfString:@"basil"]];
    CHECK(done.enabled);
    ShotOf(w, @"git-conflict-chosen");
    // Another program may look at the repository in the meantime: what is chosen stays.
    [repo refresh];
    Wait(0.4);
    CHECK(git.conflicts.result == result && [result.string containsString:@"basil and cream"]);
    [w setContentSize:NSMakeSize(900, 560)];
    [w layoutIfNeeded];
    CheckFits(w.contentView, @"smallest window of Git, conflict");
    ShotOf(w, @"git-conflict-small");
    [w setContentSize:NSMakeSize(1240, 760)];
    [done performClick:nil];
    UNTIL(git.conflicts.open == 2 && files.count == 3);
    CHECK([file(@"menu.js") containsString:@"const price = 23;"] && [file(@"menu.js") containsString:@"basil and cream"] && ![file(@"menu.js") containsString:@"<<<<"]);
    CHECK([files.spoken(row(@"menu.js")) hasSuffix:@", solved"] && Holds(w.contentView, @"Solved files: 1 of 3"));

    // Breaking off asks, because something is solved.
    [ButtonIn(w, @"Abort and Return") performClick:nil];
    UNTIL(sheet() != nil);
    [ButtonIn(sheet(), @"Abort and Return") performClick:nil];
    UNTIL(git.page == MGGitPageChanges && !git.standing && !git.isBusy);
    UNTIL(!repo.status.changes.count);
    CHECK([file(@"menu.js") containsString:@"Menu of Alex"] && Holds(w.contentView, @"Everything is as it was before."));

    // Once more, to the end
    CHECK(PressBranch(git, @"summer", @"Merge into main…"));
    UNTIL(sheet() != nil);
    [ButtonIn(sheet(), @"Merge") performClick:nil];
    UNTIL(git.page == MGGitPageConflicts && git.conflicts.open == 3 && !git.isBusy);
    choose(@"menu.js");
    UNTIL(git.conflicts.result != nil);
    [ButtonIn(w, @"Mine Everywhere") performClick:nil];
    [git.conflicts finishFile];
    UNTIL(git.conflicts.open == 2 && !git.isBusy);
    choose(@"notes.txt");
    UNTIL(ButtonIn(w, @"Delete the File") != nil);
    CHECK(Holds(w.contentView, @"One side has deleted the file") && ButtonIn(w, @"Keep the File"));
    ShotOf(w, @"git-conflict-deleted");
    CheckFits(w.contentView, @"window of Git, a deleted file");
    [ButtonIn(w, @"Keep the File") performClick:nil];
    UNTIL(git.conflicts.open == 1 && !git.isBusy);
    choose(@"cover.png");
    UNTIL(ButtonIn(w, @"Take the Other") != nil);
    [ButtonIn(w, @"Take the Other") performClick:nil];
    UNTIL(git.conflicts.isReady && !git.isBusy && ButtonIn(w, @"Finish").enabled && ButtonIn(w, @"Finish…").enabled);
    CHECK(!Holds(w.contentView, @"was interrupted"));
    ShotOf(w, @"git-conflict-solved");
    CheckFits(w.contentView, @"window of Git, everything solved");
    [ButtonIn(w, @"Finish") performClick:nil];
    UNTIL(!git.standing && git.page == MGGitPageChanges && !git.isBusy && ButtonIn(w, @"Undo"));
    CHECK([GitIn(book, @"log -1 --format=%s") isEqualToString:@"Merge branch 'summer'"] && [file(@"notes.txt") isEqualToString:@"Buy flour and yeast.\n"]);

    // All of it is in main now, so the branch can go without a loss, and come back.
    UNTIL(PressBranch(git, @"summer", @"Delete Branch…"));
    UNTIL(sheet() != nil);
    CHECK(Holds(sheet().contentView, @"on other branches as well"));
    [ButtonIn(sheet(), @"Delete") performClick:nil];
    UNTIL(!BranchOf(git, @"summer") && !git.isBusy);
    [git undo];
    UNTIL(BranchOf(git, @"summer") && !git.isBusy);
    UNTIL(PressBranch(git, @"summer", @"Clean Up Merged Branches…"));
    UNTIL(sheet() != nil);
    CHECK(ButtonIn(sheet(), @"Delete Checked").enabled);
    CheckFits(sheet().contentView, @"cleaning up branches");
    ShotOf(sheet(), @"git-clean-up");
    [ButtonIn(sheet(), @"Delete Checked") performClick:nil];
    UNTIL(!BranchOf(git, @"summer") && !git.isBusy);

    // A server, and commits that it does not know
    GitIn(book, [NSString stringWithFormat:@"clone -q --bare %@ %@", book, server]);
    GitIn(book, [@"remote add origin " stringByAppendingString:server]);
    GitIn(book, @"fetch -q");
    GitIn(book, @"branch -q -u origin/main");
    for (NSString *name in @[@"bread", @"cake", @"typo", @"pie"]) { Put(book, [name stringByAppendingString:@".txt"], @"1\n"); GitIn(book, @"add ."); GitIn(book, [@"commit -q -m Recipe-for-" stringByAppendingString:name]); }
    git.page = MGGitPageHistory;
    NSButton *order = ButtonIn(w, @"Put in Order…");
    UNTIL(ButtonIn(w, @"Put in Order…") != nil && Holds(w.contentView, @"Commits not sent yet: 4") && !git.isBusy);
    order = ButtonIn(w, @"Put in Order…");
    CheckFits(w.contentView, @"window of Git, commits to be sent");
    [order performClick:nil];
    UNTIL(sheet() != nil);
    NSWindow *tidy = sheet();
    MGGitList *(^lists)(NSUInteger) = ^MGGitList *(NSUInteger wanted) { __block NSUInteger n = 0; return Find(tidy.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGitList.class] && n++ == wanted; }); };
    MGGitList *commits = lists(0), *outcome = lists(1);
    NSButton *go = ButtonIn(tidy, @"Put in Order");
    CHECK(commits.count == 5 && outcome.count == 5 && !go.enabled && [commits.spoken(4) hasSuffix:@"already on the server"] && [commits.spoken(0) isEqualToString:@"Recipe-for-pie"]);
    commits.selected = 1;   // "typo" becomes a part of "cake"
    commits.chosen();
    [ButtonIn(tidy, @"Join with Previous") performClick:nil];
    CHECK(outcome.count == 4 && [commits.spoken(1) hasSuffix:@"Joined with Previous"] && go.enabled && ButtonIn(tidy, @"Keep Separate") && [outcome.spoken(1) containsString:@"together with “Recipe-for-typo”"]);
    commits.moved(0, 3);
    CHECK([commits.spoken(3) isEqualToString:@"Recipe-for-pie"] && commits.selected == 3 && Holds(tidy.contentView, @"3 instead of 4"));
    commits.selected = 1;
    commits.chosen();
    [ButtonIn(tidy, @"Reword…") performClick:nil];
    UNTIL(tidy.attachedSheet != nil);
    NSTextView *words = Find(tidy.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
    [words insertText:@"Cake without a mistake" replacementRange:NSMakeRange(0, words.string.length)];
    ShotOf(tidy.attachedSheet, @"git-reword");
    CheckFits(tidy.attachedSheet.contentView, @"rewording a commit");
    [ButtonIn(tidy.attachedSheet, @"Change") performClick:nil];
    UNTIL(!tidy.attachedSheet);
    commits.selected = 2;
    commits.chosen();
    [ButtonIn(tidy, @"Leave Out") performClick:nil];
    CHECK(Holds(tidy.contentView, @"The changes from “Recipe-for-bread” will be gone from the files."));
    ShotOf(tidy, @"git-order");
    CheckFits(tidy.contentView, @"putting commits in order");
    [ButtonIn(tidy, @"Bring Back") performClick:nil];
    [go performClick:nil];
    UNTIL(!git.isBusy && repo.status.ahead == 3 && ButtonIn(w, @"Undo"));
    CHECK([GitIn(book, @"log -3 --format=%s") isEqualToString:@"Cake without a mistake\nRecipe-for-bread\nRecipe-for-pie"] && file(@"typo.txt"));

    // Taken back by a new commit, and taken over from another branch
    UNTIL([git.history.list.spoken(0) containsString:@"Cake without"]);
    PressCommit(git, 0, @"Revert Safely…");
    UNTIL(sheet() != nil);
    [ButtonIn(sheet(), @"Revert") performClick:nil];
    UNTIL(!git.isBusy && !file(@"cake.txt") && repo.status.ahead == 4 && ButtonIn(w, @"Undo"));
    GitIn(book, @"checkout -q -b winter HEAD~1");
    UNTIL([repo.branch isEqualToString:@"winter"] && !git.isBusy && [git.history.list.spoken(0) containsString:@"Revert"]);
    GitIn(book, @"checkout -q main");
    GitIn(book, @"checkout -q -b autumn HEAD~3");
    UNTIL([repo.branch isEqualToString:@"autumn"] && !git.isBusy);
    Wait(0.4);
    [git.history.list.table selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, 2)] byExtendingSelection:NO];
    PressCommit(git, 1, @"Take Over to the Current Branch…");
    UNTIL(sheet() != nil);
    CHECK(Holds(sheet().contentView, @"once more on the branch autumn"));
    [ButtonIn(sheet(), @"Take Over") performClick:nil];
    UNTIL(!git.isBusy && file(@"cake.txt") && ButtonIn(w, @"Undo"));
    CHECK([GitIn(book, @"log -2 --format=%s") isEqualToString:@"Cake without a mistake\nRecipe-for-bread"]);

    // Both sides have something new, and changes that wait aside do not fit in the end.
    GitIn(book, @"checkout -q -f main");
    GitIn(book, @"reset -q --hard origin/main");
    NSString *other = P(home, @"Joins/other");
    GitIn(book, [NSString stringWithFormat:@"clone -q %@ %@", server, other]);
    Put(other, @"notes.txt", @"Buy rye flour.\n");
    GitIn(other, @"commit -q -a -m Rye");
    GitIn(other, @"push -q");
    Put(book, @"bread.txt", @"2\n");
    GitIn(book, @"add .");
    GitIn(book, @"commit -q -m Bread");
    Put(book, @"notes.txt", @"Buy nothing.\n");
    UNTIL([repo.branch isEqualToString:@"main"] && repo.status.ahead == 1 && repo.status.changes.count == 1 && !git.isBusy);
    [MGGitWork server:MGGitGet of:repo in:w then:^(NSString *result) { [git sayDone:result ?: @""]; }];
    UNTIL(sheet() != nil);
    CHECK(Holds(sheet().contentView, @"Commits there: 1, here: 1.") && Holds(sheet().contentView, @"put aside for this time") && ButtonIn(sheet(), @"Mine on Top") && ButtonIn(sheet(), @"Merge"));
    [ButtonIn(sheet(), @"Mine on Top") performClick:nil];
    UNTIL(git.page == MGGitPageConflicts && files.count == 1 && git.conflicts.result && !git.isBusy);
    CHECK(Holds(w.contentView, @"Changes that were put aside are coming back.") && [GitIn(book, @"log -2 --format=%s") isEqualToString:@"Bread\nRye"]);
    ShotOf(w, @"git-conflict-aside");
    CheckFits(w.contentView, @"window of Git, changes that come back");
    [ButtonIn(w, @"Take Mine") performClick:nil];
    [git.conflicts finishFile];
    UNTIL(!git.standing && !git.isBusy && git.page == MGGitPageChanges);   // nothing has to be pressed after the last file
    CHECK([file(@"notes.txt") isEqualToString:@"Buy nothing.\n"] && repo.status.changes.count == 1);

    // Tags, there and here
    GitIn(book, @"tag v1");
    [git.changes update];
    UNTIL(BranchOf(git, @"v1") != nil && PressBranch(git, @"v1", @"Push Tag"));
    UNTIL([GitIn(server, @"tag") isEqualToString:@"v1"] && !git.isBusy);
    UNTIL(PressBranch(git, @"v1", @"Delete Tag"));
    UNTIL(!BranchOf(git, @"v1") && !git.isBusy);
    // A branch of the server
    GitIn(book, @"push -q origin winter");
    UNTIL(BranchOf(git, @"origin/winter") != nil);
    UNTIL(PressBranch(git, @"winter", @"Delete Branch on the Server…"));
    UNTIL(sheet() != nil);
    [ButtonIn(sheet(), @"Delete on the Server") performClick:nil];
    UNTIL(!git.isBusy && ![GitIn(server, @"branch") containsString:@"winter"]);

    // Begun by another program: breaking off asks.
    GitIn(book, @"checkout -q -f -b mine");
    Put(book, @"notes.txt", @"Buy sugar.\n");
    GitIn(book, @"commit -q -a -m Sugar");
    GitIn(book, @"checkout -q main");
    Put(book, @"notes.txt", @"Buy salt.\n");
    GitIn(book, @"commit -q -a -m Salt");
    GitIn(book, @"merge -q mine");
    UNTIL(git.standing && !git.isBusy);
    CHECK(git.page == MGGitPageChanges && ButtonIn(w, @"Finish…") && Holds(w.contentView, @"The branch mine is being merged into main."));
    ShotOf(w, @"git-stuck");
    CheckFits(w.contentView, @"window of Git, something half way");
    [ButtonIn(w, @"Finish…") performClick:nil];
    UNTIL(git.page == MGGitPageConflicts && git.conflicts.result);
    [ButtonIn(w, @"Abort and Return") performClick:nil];
    UNTIL(sheet() != nil);
    CHECK(Holds(sheet().contentView, @"Another program has begun this."));
    [ButtonIn(sheet(), @"Abort and Return") performClick:nil];
    UNTIL(!git.standing && !git.isBusy);
    [w close];
    [MGProjects.shared remove:repo.place.root];
}

/// By hand, with a real server: MG_LIVE is a repository with one commit that was never sent, MG_LIVE_HOME the home folder whose
/// login Git takes. Everything is done with the buttons and menus of the application.
#include "GitLine.inc"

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
        CHECK(wait(10, ^BOOL { return repo.status.changes.count > 0 && git.changes.list.count > 0; }));
        NSTextView *message = Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; });
        [message insertText:words replacementRange:NSMakeRange(0, message.string.length)];
        [starts(@"Commit (") performClick:nil];
        CHECK(wait(10, ^BOOL { return repo.status && !repo.status.changes.count; }));
    };
    // 1. The first sending.
    printf("before: branch %s, to send %ld, upstream %s\n", repo.branch.UTF8String, (long)repo.status.ahead, repo.status.upstream.UTF8String ?: "none");
    if (!repo.status.upstream) {
        [starts(@"Push") performClick:nil];
        CHECK(wait(40, ^BOOL { return (repo.status.upstream && !repo.work) || w.attachedSheet; }));
        printf("1. first sending: upstream %s, to send %ld %s\n", repo.status.upstream.UTF8String ?: "none", (long)repo.status.ahead, said().UTF8String);
        ShotOf(w, @"live-1-sent");
        if (w.attachedSheet) { ShotOf(w.attachedSheet, @"live-1-sheet"); exit(1); }
    }
    // 2. A new branch.
    if ([repo.branch isEqualToString:@"main"]) {
        [MGGitWork newBranchAt:nil called:nil of:repo in:w then:^(BOOL done) { printf("branch made: %d\n", done); }];
        CHECK(wait(5, ^BOOL { return w.attachedSheet != nil; }));
        NSTextField *field = Find(w.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable; });
        field.stringValue = @"mac";
        [ButtonIn(w.attachedSheet, @"Create") performClick:nil];
        CHECK(wait(10, ^BOOL { return [repo.branch isEqualToString:@"mac"] && !w.attachedSheet; }));
        commit(@"mac.txt", @"Written on the Mac.\n", @"File from the Mac");
        [starts(@"Push") performClick:nil];
        CHECK(wait(40, ^BOOL { return ([repo.status.upstream isEqualToString:@"origin/mac"] && !repo.work) || w.attachedSheet; }));
        printf("2. new branch: upstream %s, to send %ld %s\n", repo.status.upstream.UTF8String ?: "none", (long)repo.status.ahead, said().UTF8String);
        ShotOf(w, @"live-2-branch");
    }
    // 3. Somebody else sends something, which is got.
    GitIn(home, [NSString stringWithFormat:@"clone -q -b mac %@ %@", GitIn(mine, @"remote get-url origin"), other]);
    void (^elsewhere)(NSString *) = ^(NSString *file) { Put(other, file, @"Written elsewhere.\n"); GitIn(other, @"add ."); GitIn(other, [@"commit -q -m " stringByAppendingString:file]); GitIn(other, @"push -q origin mac"); };
    elsewhere([NSString stringWithFormat:@"elsewhere-%d.txt", (int)(time(NULL) % 100000)]);
    [starts(@"Check Server") performClick:nil];
    CHECK(wait(40, ^BOOL { return repo.status.behind == 1 && !repo.work; }));
    printf("3. asked: to get %ld\n", (long)repo.status.behind);
    ShotOf(w, @"live-3-asked");
    [starts(@"Pull") performClick:nil];
    CHECK(wait(40, ^BOOL { return repo.status.behind == 0 && !repo.work; }));
    NSString *here = GitIn(mine, @"rev-parse HEAD"), *there = GitIn(other, @"rev-parse HEAD");
    CHECK([here isEqualToString:there]);
    printf("   got: to get %ld, same commit %d %s\n", (long)repo.status.behind, [here isEqualToString:there], said().UTF8String);
    // 4. The server has something newer, which this Mac does not know of.
    elsewhere([NSString stringWithFormat:@"newer-%d.txt", (int)(time(NULL) % 100000)]);
    commit(@"mac.txt", [NSString stringWithFormat:@"Written on the Mac, %ld.\n", time(NULL)], @"Changed on the Mac");
    [starts(@"Push") performClick:nil];
    CHECK(wait(40, ^BOOL { return w.attachedSheet != nil; }));
    printf("4. refused: %s\n", said().UTF8String);
    if (w.attachedSheet) { ShotOf(w.attachedSheet, @"live-4-refused"); [ButtonIn(w.attachedSheet, @"Close") performClick:nil]; Wait(0.5); }
    CHECK(repo.status.ahead == 1);
    // 5. Nobody is signed in: a home folder whose settings name no helper for passwords. Nothing that is saved is touched.
    [@"[credential]\n\thelper =\n" writeToFile:P(home, @".gitconfig") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    setenv("HOME", home.fileSystemRepresentation, 1);
    [starts(@"Check Server") performClick:nil];
    CHECK(wait(40, ^BOOL { return w.attachedSheet != nil; }));
    printf("5. not signed in: %s\n", said().UTF8String);
    if (w.attachedSheet) { ShotOf(w.attachedSheet, @"live-5-login"); [ButtonIn(w.attachedSheet, @"Close") performClick:nil]; Wait(0.5); }
    [w close];
}
