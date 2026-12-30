// Websites in the windows: saving a site, "Compare and Send", its card, the panels, and sending at once. Part of UITests.m; the server is the test's own.
#import "MGWebKept.h"
#import "MGWebPill.h"
#import "MGWebWindow.h"
#import "MGWebWork.h"

static NSButton *Seen(NSWindow *w, NSString *title) { return Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && !v.hiddenOrHasHiddenAncestor && [((NSButton *)v).title hasPrefix:title]; }); }
static NSWindow *SheetOf(NSWindow *w) { NSWindow *s = w.attachedSheet; while (s.attachedSheet) s = s.attachedSheet; return s; }
static void PressIn(NSWindow *w, NSString *title) {
    NSButton *b = Seen(w, title);
    if (!b.enabled) printf("cannot press: %s\n", title.UTF8String);
    CHECK(b.enabled);
    [b performClick:nil];
}
static MGWebPill *WebPill(MGPanel *panel) { return Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:MGWebPill.class] && !v.hiddenOrHasHiddenAncestor; }); }
static NSString *Rows(MGWebWindow *w) { NSMutableArray *all = [NSMutableArray array]; for (NSUInteger i = 0; i < w.list.count; i++) [all addObject:w.list.spoken(i) ?: @"?"]; return [all componentsJoinedByString:@"\n"]; }
static NSInteger RowOf(MGWebWindow *w, NSString *text) { for (NSUInteger i = 0; i < w.list.count; i++) if ([w.list.spoken(i) hasPrefix:text]) return i; return -1; }
static void ChooseRow(MGWebWindow *w, NSString *text) { NSInteger row = RowOf(w, text); if (row < 0) printf("no row: %s in\n%s\n", text.UTF8String, Rows(w).UTF8String); CHECK(row >= 0); w.list.selected = row; w.list.chosen(); }
static void Save(NSString *path, NSString *text) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
static NSWindow *CardWindow(void) { for (NSWindow *w in NSApp.windows) if (w.visible && [w.className containsString:@"Popover"]) return w; return nil; }
static NSString *TitleOfItem(NSString *action) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) for (NSMenuItem *item in top.submenu.itemArray) if (item.action == NSSelectorFromString(action)) { [(id)app validateMenuItem:item]; return item.title; }
    return nil;
}

static void TestWebWindows(void) {
    NSString *port = NSProcessInfo.processInfo.environment[@"MG_FTP_PORT"];
    if (!port.length) { puts("skipped: no FTP server"); return; }
    NSFileManager *fm = NSFileManager.defaultManager;
    MGSite *site = [MGSite new];
    site.name = @"Hosting"; site.protocol = @"FTP"; site.host = @"127.0.0.1"; site.port = port.integerValue; site.user = @"user"; site.password = @"p\"a\\ss";
    MGServer *server = [MGServer of:site];
    MGServerSpace *space = [MGServerSpace of:server];
    NSString *here = P(left, @"Site"), *there = [space.key stringByAppendingString:@"/website"];
    Save(P(here, @"index.html"), @"<h1>Trips</h1>\n<p>Short</p>\n");
    Save(P(here, @"css/style.css"), @"body { color: black }\n");
    Save(P(here, @"about.html"), @"<h1>About</h1>\n");
    Save(P(here, @".env"), @"DB=secret\n");
    [app.right go:space.key];
    UNTIL(app.right.place.server == space && server.isConnected);
    CHECK([server makeFolder:@"/website" error:nil]);
    Elsewhere(port, @"website/index.html", @"<h1>Old trips</h1>\n");
    Elsewhere(port, @"website/visitors.txt", @"12\n");

    // Before it is saved: a pair of folders, and no sign in the panel.
    [app.left go:here]; [app.right go:there];
    UNTIL([app.left.path isEqualToString:here] && Shows(app.left, @"index.html") && [app.right.path isEqualToString:there] && Shows(app.right, @"visitors.txt"));
    CHECK(!app.website && !WebPill(app.right));
    EQUALS(TitleOfItem(@"syncFolders:"), @"Compare and Send…");
    Send(@"saveAsWebsite:");
    NSWindow *sheet = Sheet();
    CHECK(sheet && Says(sheet, @"New Website") && Says(sheet, @"without encryption") && Says(sheet, @"Nothing is sent or deleted now."));
    Shot(@"web-new");
    CheckFits(sheet.contentView, @"new website");
    NSTextField *name = Labelled(sheet.contentView, NSTextField.class, @"Name"), *address = Labelled(sheet.contentView, NSTextField.class, @"Address for visitors, for “Open Website”"), *pattern = Labelled(sheet.contentView, NSTextField.class, @"Never send these files");
    EQUALS(name.stringValue, @"Site");
    name.stringValue = @"Trips"; address.stringValue = @"ftp://example.org"; pattern.stringValue = @"*.log";
    PressIn(sheet, @"Add");
    CHECK(Find(sheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:@"*.log"]; }) && !pattern.stringValue.length);
    // Files with passwords do not lose their guard without a question.
    PressIn(sheet, @".env*");
    CHECK(SheetOf(sheet) && Says(SheetOf(sheet), @"passwords"));
    PressIn(SheetOf(sheet), @"Cancel");
    PressIn(sheet, @"Save and Compare");
    CHECK(SheetOf(sheet) && Says(SheetOf(sheet), @"http://"));
    PressIn(SheetOf(sheet), @"OK");
    CHECK(!app.website);
    address.stringValue = @"example.org";
    PressIn(sheet, @"Save and Compare");
    UNTIL(!Sheet() && app.website);
    MGWebKeeper *k = app.website;
    MGWeb *web = k.web;
    CHECK(web.isSaved && [web.name isEqualToString:@"Trips"] && [web.address isEqualToString:@"https://example.org"] && [web.skipped containsObject:@"*.log"] && !web.atOnce);

    // The window compares by itself. What nobody has ever sent is not chosen, and nothing of passwords is there.
    MGWebWindow *w = (id)WindowTitled(@"Compare and Send — Trips").windowController;
    CHECK(w && w.window.minSize.width <= 900);
    UNTIL(k.compared && !k.isComparing && w.list.count == 4);
    CHECK([w.chosen isEqual:(@[@"about.html", @"css/style.css"])] && RowOf(w, @".env") < 0 && Says(w.window, @"Chosen: 2 of 3") && Seen(w.window, @"Send files: 2"));
    if (w.list.count != 4) puts(Rows(w).UTF8String);
    CHECK([Rows(w) containsString:@"They differ. Here:"]);
    ChooseRow(w, @"index.html");
    UNTIL(w.diff.added == 2 && w.diff.removed == 1);
    CHECK([Labelled(w.window.contentView, NSButton.class, @"Side by Side") isEnabled]);
    NSButton *all = Labelled(w.window.contentView, NSButton.class, @"Choose all files");
    CHECK(all.state == NSControlStateValueOn);
    [all performClick:nil];
    CHECK(!w.chosen.count && !Seen(w.window, @"Send files: 0").enabled);
    [all performClick:nil];
    CHECK(w.chosen.count == 2);
    ShotOf(w.window, @"web-compare");
    CheckFits(w.window.contentView, @"compare and send");
    for (NSValue *size in @[@(NSMakeSize(900, 560)), @(NSMakeSize(1200, 740))]) {
        [w.window setContentSize:size.sizeValue];
        [w.window layoutIfNeeded];
        CheckFits(w.window.contentView, @"compare and send, another size");
        ShotOf(w.window, [NSString stringWithFormat:@"web-compare-%.0f", size.sizeValue.width]);
    }
    WindowKey(w.window, 'e', NSEventModifierFlagCommand);
    UNTIL(SheetOf(w.window));
    PressIn(SheetOf(w.window), @"Close");
    // Tab leaves the list, and leads to the buttons when macOS lets it stop there.
    [w.window makeFirstResponder:w.list.table];
    [w.window selectNextKeyView:nil];   // what Tab does; macOS lets the key itself through only in the window in front
    CHECK(w.window.firstResponder != w.list.table);
    NSMutableSet<NSString *> *stops = [NSMutableSet set];
    NSUserDefaults *wide = NSUserDefaults.standardUserDefaults;
    id keyboard = [wide objectForKey:@"AppleKeyboardUIMode"];
    [wide setInteger:2 forKey:@"AppleKeyboardUIMode"];
    NSView *stop = w.list.table;
    for (int i = 0; i < 60 && (stop = stop.nextValidKeyView) && stop != w.list.table; i++) if ([stop isKindOfClass:NSButton.class]) [stops addObject:((NSButton *)stop).title];
    [wide setObject:keyboard forKey:@"AppleKeyboardUIMode"];
    if (NSApp.isFullKeyboardAccessEnabled || stops.count) CHECK([stops containsObject:@"Send files: 2"]);
    else puts("skipped: buttons in the chain of keys, macOS does not let the keyboard stop there");
    PressIn(w.window, @"Send files: 2");
    UNTIL([OnServer(server, @"/website/css/style.css") isEqualToString:@"body { color: black }\n"] && !app.queue.busy && w.list.count == 2);
    CHECK([OnServer(server, @"/website/index.html") hasPrefix:@"<h1>Old"] && ![server itemAt:@"/website/.env" error:nil]);
    // The one that differs, with a tick.
    ChooseRow(w, @"index.html");
    w.list.ticked([NSIndexSet indexSetWithIndex:RowOf(w, @"index.html")]);
    EQUALS([w.chosen componentsJoinedByString:@" "], @"index.html");
    WindowKey(w.window, '\r', NSEventModifierFlagCommand);
    UNTIL([OnServer(server, @"/website/index.html") hasPrefix:@"<h1>Trips"] && !w.list.count);
    CHECK(Says(w.window, @"Everything is on the server.") && Says(w.window, @"The same files: 3"));

    // Files of others are only offered for downloading.
    w.page = MGWebPageOnlyThere;
    CHECK(w.list.count == 1 && RowOf(w, @"visitors.txt") == 0 && !Seen(w.window, @"Delete") && Says(w.window, @"never offers to delete"));
    ShotOf(w.window, @"web-only-there");

    // The history, and back to the version from before.
    w.page = MGWebPageHistory;
    CHECK(w.list.count >= 4 && [w.list.spoken(0) containsString:@"sent by hand"] && [w.list.spoken(1) hasPrefix:@"index.html"]);
    w.list.selected = 1; w.list.chosen();
    UNTIL(w.diff.added == 2 && w.diff.removed == 1);
    ShotOf(w.window, @"web-history");
    CheckFits(w.window.contentView, @"history of sending");
    PressIn(w.window, @"Put Back");
    PressIn(SheetOf(w.window), @"Put Back");
    UNTIL([OnServer(server, @"/website/index.html") hasPrefix:@"<h1>Old"] && !app.queue.busy);
    UNTIL([w.list.spoken(0) containsString:@"earlier version put back"]);
    w.page = MGWebPageSend;
    UNTIL(RowOf(w, @"index.html") >= 0);
    CHECK([[NSString stringWithContentsOfFile:P(here, @"index.html") encoding:NSUTF8StringEncoding error:nil] hasPrefix:@"<h1>Trips"]);

    // Somebody else changes a file: newer there, then on both sides.
    if (!w.chosen.count) w.list.ticked([NSIndexSet indexSetWithIndex:RowOf(w, @"index.html")]);
    WindowKey(w.window, '\r', NSEventModifierFlagCommand);
    UNTIL([OnServer(server, @"/website/index.html") hasPrefix:@"<h1>Trips"] && !app.queue.busy && !w.list.count);
    Elsewhere(port, @"website/about.html", @"<h1>About us</h1>\n<p>New</p>\n");
    Elsewhere(port, @"website/index.html", @"<h1>Trips</h1>\n<p>Of somebody else</p>\n");
    Save(P(here, @"index.html"), @"<h1>Trips</h1>\n<p>Mine and longer than that one</p>\n");
    WindowKey(w.window, 'r', NSEventModifierFlagCommand);
    UNTIL(!k.isComparing && k.down == 1 && k.odd == 1);
    w.page = MGWebPageBoth;
    CHECK([w.list.spoken(0) containsString:@"Changed here and on the server"] && Seen(w.window, @"Keep Mine").enabled && Seen(w.window, @"Take from Server").enabled);
    ShotOf(w.window, @"web-both");
    CheckFits(w.window.contentView, @"changed on both sides");
    PressIn(w.window, @"Keep Mine");
    UNTIL([OnServer(server, @"/website/index.html") containsString:@"Mine"] && !app.queue.busy && !k.odd);
    w.page = MGWebPageNewer;
    PressIn(w.window, @"Download files: 1");
    UNTIL([[NSString stringWithContentsOfFile:P(here, @"about.html") encoding:NSUTF8StringEncoding error:nil] hasPrefix:@"<h1>About us"] && !k.down);

    // Deleted here: never ticked by itself, and a question before it disappears.
    [fm removeItemAtPath:P(here, @"css/style.css") error:nil];
    w.page = MGWebPageSend;
    [k refresh];
    UNTIL(RowOf(w, @"css/style.css") >= 0);
    CHECK(!w.chosen.count && [w.list.spoken(0) isEqualToString:@"Deleted here, still on the server"]);
    w.list.ticked([NSIndexSet indexSetWithIndex:RowOf(w, @"css/style.css")]);
    ShotOf(w.window, @"web-deleted");
    PressIn(w.window, @"Delete on the server: 1");
    CHECK(Says(SheetOf(w.window), @"A server has no Trash") && Says(SheetOf(w.window), @"css/style.css"));
    CHECK(OnServer(server, @"/website/css/style.css") != nil);
    // The settings change while the question is open, and again while the file is being deleted.
    void (^settings)(NSArray *) = ^(NSArray *skipped) { web.skipped = skipped; [web save]; [k did:@[]]; [MGWebWindow refresh]; };
    NSArray *usual = web.skipped;
    settings([usual arrayByAddingObject:@"/css"]);
    UNTIL(!k.isComparing);
    PressIn(SheetOf(w.window), @"Delete");
    settings([usual arrayByAddingObject:@"*.xyz"]);
    settings(usual);
    UNTIL(![server itemAt:@"/website/css/style.css" error:nil] && !app.queue.busy && !w.list.count);

    // Leaving out.
    Save(P(here, @"drafts/plan.html"), @"plan");
    [k refresh];
    UNTIL(RowOf(w, @"drafts/plan.html") >= 0);
    NSMenu *menu = w.list.menuFor(RowOf(w, @"drafts/plan.html"));
    Choose(menu, @"Leave Out This Folder: drafts");
    UNTIL(RowOf(w, @"drafts/plan.html") < 0);
    CHECK([web.skipped containsObject:@"/drafts"]);
    w.page = MGWebPageSkipped;
    CHECK(RowOf(w, @"/drafts") >= 0);
    ShotOf(w.window, @"web-skipped");
    [w.window performClose:nil];
    UNTIL(!w.window.visible);

    // In the panels: the sign, F5, and a file with passwords.
    [app reloadBoth];
    UNTIL(WebPill(app.right) && Shows(app.left, @"index.html"));
    Save(P(here, @"index.html"), @"<h1>Trips</h1>\n<p>From the panel</p>\n");
    [k refresh];
    UNTIL(k.up == 1);
    Shot(@"web-panels");
    CheckFits(app.window.contentView, @"panels of a website");
    [app panelBecameActive:app.left];
    Select(app.left, @[@"index.html"]);
    Send(@"copyToOther:");
    UNTIL([OnServer(server, @"/website/index.html") containsString:@"From the panel"] && !Sheet() && !k.up);
    CHECK([[MGWebKept of:web].history.firstObject.changes.firstObject.path isEqualToString:@"index.html"]);
    BOOL hidden = [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"];
    if (!hidden) Send(@"toggleHidden:");
    UNTIL(Shows(app.left, @".env"));
    Select(app.left, @[@".env"]);
    Send(@"copyToOther:");
    CHECK(Sheet() && Says(Sheet(), @".env") && Says(Sheet(), @"passwords"));
    PressIn(Sheet(), @"Cancel");
    Wait(0.5);
    CHECK(![server itemAt:@"/website/.env" error:nil]);
    if (!hidden) Send(@"toggleHidden:");

    // Both panels walk together, also to a folder that is only on one side.
    [fm createDirectoryAtPath:P(here, @"img/large") withIntermediateDirectories:YES attributes:nil error:nil];
    [app.left go:P(here, @"img/large")];
    UNTIL([app.right.folderInWebsite isEqualToString:@"img/large"]);
    UNTIL(Holds(app.right, @"This folder is not on the server"));
    Shot(@"web-missing");
    PressIn(app.window, @"Create Folder");
    UNTIL([server itemAt:@"/website/img/large" error:nil] && !Holds(app.right, @"This folder is not on the server"));
    [app.right go:there];
    UNTIL([app.left.path isEqualToString:here]);

    // The card.
    [app showWebCard:app.right at:WebPill(app.right)];
    NSView *inside = CardWindow().contentView;
    CHECK(inside);
    CHECK(Holds(inside, @"Trips") && Holds(inside, @"on Hosting") && Holds(inside, @"Last sent:") && !ButtonNamed(inside, @"Terminal on the Server").enabled);
    CheckFits(inside, @"card of a website");
    ShotOf(CardWindow(), @"web-card");
    [app closeCard];

    // The page of a file in the browser of this Mac, which the test only pretends to open.
    NSMutableArray<NSString *> *opened = [NSMutableArray array];
    MGOutside.open = ^(NSArray<NSURL *> *urls, NSURL *program) { [opened addObject:urls[0].absoluteString]; };
    [app panelBecameActive:app.left];
    UNTIL(Shows(app.left, @"about.html"));
    Select(app.left, @[@"about.html"]);
    Send(@"openWebsite:");
    EQUALS(opened.firstObject, @"https://example.org/about.html");
    MGOutside.open = nil;

    // Rights of a file, with ticks and as a number.
    [app panelBecameActive:app.right];
    Select(app.right, @[@"about.html"]);
    Send(@"rights:");
    sheet = Sheet();
    CHECK(sheet && Says(sheet, @"about.html"));
    NSTextField *number = Labelled(sheet.contentView, NSTextField.class, @"The same as a number");
    NSButton *all3 = Labelled(sheet.contentView, NSButton.class, @"Everybody else, Write");
    CHECK(number.stringValue.length == 3 && all3 && !all3.state);
    [all3 performClick:nil];
    CHECK([number.stringValue characterAtIndex:2] == '6');
    CheckFits(sheet.contentView, @"rights");
    Shot(@"web-rights");
    [sheet makeFirstResponder:number];
    number.currentEditor.string = @"600";
    [number.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:number]];
    CHECK(!all3.state && !((NSButton *)Labelled(sheet.contentView, NSButton.class, @"Group, Read")).state);
    PressIn(sheet, @"Change");
    UNTIL(([server itemAt:@"/website/about.html" error:nil]->mode & 0777) == 0600);

    // At once: from saving to the server without a click, and not over the work of somebody else.
    [app turnAtOnce:YES of:k in:app.window];
    if (!k.atOnce) printf("at once: %s\n", (k.refusal ?: @"no reason").UTF8String);
    CHECK(k.atOnce);
    UNTIL(!k.pause);
    Wait(1);
    CFAbsoluteTime saved = CFAbsoluteTimeGetCurrent();
    NSString *sent = @"<h1>Saved and sent</h1>\n";
    Save(P(here, @"about.html"), sent);
    UNTIL([OnServer(server, @"/website/about.html") containsString:@"Saved and sent"]);
    printf("from saving to the server: %.2f s\n", CFAbsoluteTimeGetCurrent() - saved);
    UNTIL([k.lastSent isEqualToString:@"about.html"]);
    // The panel of the server shows the file as it is there now, without F5.
    CHECK(app.right.place.server != nil);
    UNTIL(({ BOOL fits = NO; for (MGItem *it in app.right.items) fits |= [it->name isEqualToString:@"about.html"] && it->size == (int64_t)sent.length; fits; }));
    Shot(@"web-at-once");
    Elsewhere(port, @"website/about.html", @"<h1>Of somebody else, and longer</h1>\n");
    Save(P(here, @"about.html"), @"<h1>Mine again</h1>\n");
    saved = CFAbsoluteTimeGetCurrent();
    UNTIL(k.odd + k.held.count == 1);
    printf("until somebody has to decide: %.2f s\n", CFAbsoluteTimeGetCurrent() - saved);
    CHECK([OnServer(server, @"/website/about.html") containsString:@"somebody else"]);
    [app showWebCard:app.right at:WebPill(app.right)];
    CHECK(Holds(CardWindow().contentView, @"Files that wait for your decision: 1"));
    CheckFits(CardWindow().contentView, @"card with a question");
    ShotOf(CardWindow(), @"web-card-held");
    [app closeCard];
    [app turnAtOnce:NO of:k in:app.window];
    CHECK(!k.atOnce);

    // Its settings later, and out of the list. The files stay.
    Send(@"websiteSettings:");
    sheet = Sheet();
    CHECK(sheet && Says(sheet, @"Settings of the Website"));
    CheckFits(sheet.contentView, @"settings of a website");
    PressIn(sheet, @"Remove from List");
    PressIn(SheetOf(sheet) ?: Sheet(), @"Remove");
    UNTIL(!Sheet() && !app.website);
    CHECK(!MGWeb.all.count && Exists(P(here, @"index.html")) && OnServer(server, @"/website/index.html"));
    [server disconnect];
    [app leaveServer:space.key];
    UNTIL(!app.right.place.server);
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
}
