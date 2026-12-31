// What came with 3.3.3: clouds, choosing by patterns, going to a folder, copying to one, and moving from Total Commander.
#import "MGCloud.h"
#import "MGCommander.h"
#import "MGCommanderWork.h"
#import "MGCopyTo.h"
#import "MGGoTo.h"
#import "MGGoToWork.h"
#import "MGPick.h"

static BOOL Holds(NSView *view, NSString *words);
static void CloseSheet(void);

@interface MGMain (HandyTests)
- (void)addCloud:(NSString *)path service:(NSString *)service;
@end
@interface MGPanel (HandyTests)
- (void)crumbClicked:(NSUInteger)index;
- (void)plainClick;
@end

static NSArray *Spots(NSString *key) { return [[Sidebar() valueForKey:@"spots"] valueForKey:key]; }
static NSTableView *SpotTable(void) { return Find(Sidebar(), ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; }); }

/// The menu of the right mouse button for a row of the sidebar.
static NSMenu *SpotMenu(NSString *title) {
    NSUInteger row = [Spots(@"title") indexOfObject:title];
    if (row == NSNotFound) return nil;
    NSTableView *table = SpotTable();
    Method clicked = class_getInstanceMethod(NSTableView.class, @selector(clickedRow));
    IMP real = method_setImplementation(clicked, imp_implementationWithBlock(^NSInteger(id me) { return row; }));
    [table.menu.delegate menuNeedsUpdate:table.menu];
    method_setImplementation(clicked, real);
    return table.menu;
}
static void Choose(NSMenu *menu, NSString *title) {
    NSInteger i = [menu indexOfItemWithTitle:title];
    CHECK(i >= 0);
    if (i >= 0) [menu performActionForItemAtIndex:i];
}

#define EQUALS(a, b) do { NSString *_x = (a), *_y = (b); if (![_x isEqualToString:_y]) printf("got %s\n", _x.UTF8String); CHECK([_x isEqualToString:_y]); } while (0)
static NSArray<NSString *> *AllTextsIn(NSView *view) {
    NSMutableArray *all = [NSMutableArray array];
    Find(view, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class]) [all addObject:((NSTextField *)v).stringValue]; return NO; });
    return all;
}

static void TestCloudPlaces(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    // The question about the account goes to a tool of macOS, and its answer would be that of whoever runs this.
    Method ask = class_getInstanceMethod(MGClouds.class, NSSelectorFromString(@"askQuota"));
    method_setImplementation(ask, imp_implementationWithBlock(^(id me) {}));
    NSString *(^at)(NSString *) = ^(NSString *f) { return [home stringByAppendingPathComponent:f]; };
    for (NSString *f in @[@"Library/Mobile Documents/com~apple~CloudDocs/Letters", @"Library/CloudStorage/GoogleDrive-alex@example.com/My Drive", @"Library/CloudStorage/OneDrive-Personal", @"Library/CloudStorage/OneDrive-Example/Invoices/2026", @"Library/CloudStorage/Dropbox"])
        [fm createDirectoryAtPath:at(f) withIntermediateDirectories:YES attributes:nil error:nil];
    [MGClouds.shared setValue:@(412LL << 30) forKey:@"iCloud"];
    [MGClouds.shared lookAfter:0];
    UNTIL([Spots(@"title") containsObject:@"iCloud Drive"]);
    NSUInteger row = [Spots(@"title") indexOfObject:@"Clouds"];
    CHECK(row != NSNotFound);
    EQUALS([[Spots(@"title") subarrayWithRange:NSMakeRange(row + 1, 5)] componentsJoinedByString:@"|"], @"iCloud Drive|Google Drive|OneDrive|OneDrive, Example|Dropbox");
    NSTableView *table = SpotTable();
    NSView *(^cell)(NSUInteger) = ^(NSUInteger r) { return [table viewAtColumn:0 row:r makeIfNecessary:YES]; };
    CHECK([AllTextsIn(cell(row + 1)) containsObject:@"Free 412 GB"] && AllTextsIn(cell(row + 2)).count == 1);
    for (NSUInteger r = row; r < row + 6; r++) CheckFits(cell(r), @"clouds in the sidebar");
    NSString *(^tip)(NSUInteger) = ^(NSUInteger r) { return [(id<NSViewToolTipOwner>)cell(r) view:cell(r) stringForToolTip:0 point:NSZeroPoint userData:NULL]; };
    CHECK([tip(row + 2) containsString:@"alex@example.com"] && [tip(row + 2) containsString:@"not known"] && [tip(row + 2) containsString:@"On this computer"]);
    CHECK([tip(row + 1) containsString:@"412 GB free in the account"]);

    // A disk that is an account has a gauge, and is not among the disks.
    Method disks = class_getClassMethod(MGClouds.class, @selector(disks));
    NSString *drive = at(@"pCloud Drive");
    [fm createDirectoryAtPath:drive withIntermediateDirectories:YES attributes:nil error:nil];
    IMP real = method_setImplementation(disks, imp_implementationWithBlock(^(id me) { return @[@{ @"path": drive, @"kind": @"pcloudfs", @"size": @(500LL << 30), @"free": @(12LL << 30) }]; }));
    [MGClouds.shared lookAfter:0];
    UNTIL([Spots(@"title") containsObject:@"pCloud"]);
    NSUInteger account = [Spots(@"title") indexOfObject:@"pCloud"];
    CHECK([AllTextsIn(cell(account)) containsObject:@"98%"] && [table rectOfRow:account].size.height > [table rectOfRow:row + 2].size.height + 20);
    CheckFits(cell(account), @"an account in the sidebar");
    NSMenu *menu = [app disksMenuForPanel:app.left];
    CHECK([[[menu.itemArray valueForKey:@"title"] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'pCloud'"]] count] == 1);
    Shot(@"clouds");

    // The path begins with the name of the cloud, and below is what is free in the account or nothing.
    NSString *before = app.left.path;
    [app.left go:at(@"Library/CloudStorage/OneDrive-Example/Invoices/2026")];
    UNTIL([app.left.path hasSuffix:@"/2026"]);
    MGPathBar *crumbs = (id)app.left.pathBar;
    EQUALS([crumbs.titles componentsJoinedByString:@"|"], @"OneDrive, Example|Invoices|2026");
    UNTIL(![[app.left valueForKeyPath:@"free.stringValue"] length]);
    [app.left crumbClicked:0];
    UNTIL([app.left.path hasSuffix:@"OneDrive-Example"]);
    [app.left go:at(@"Library/Mobile Documents/com~apple~CloudDocs/Letters")];
    UNTIL([[app.left valueForKeyPath:@"free.stringValue"] isEqualToString:@"412 GB free in the account"]);
    EQUALS([((MGPathBar *)app.left.pathBar).titles componentsJoinedByString:@"|"], @"iCloud Drive|Letters");
    CHECK(SpotTable().selectedRow == (NSInteger)row + 1);
    CheckFits(app.left, @"a panel in a cloud");
    Shot(@"clouds-panel");

    // Deleting there is something else than on this Mac. Asked once for a cloud.
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"confirmDelete"];
    for (NSString *n in @[@"a.txt", @"b.txt"]) [n writeToFile:P(app.left.path, n) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [app.left reload];
    UNTIL(Shows(app.left, @"b.txt"));
    [app deletePaths:@[P(app.left.path, @"a.txt")] permanently:NO];
    UNTIL(Sheet());
    CHECK(Says(Sheet(), @"other devices"));
    CheckFits(Sheet().contentView, @"deleting in a cloud");
    Press(@"Cancel");
    UNTIL(!Sheet());
    CHECK([fm fileExistsAtPath:P(app.left.path, @"a.txt")]);
    [app deletePaths:@[P(app.left.path, @"a.txt")] permanently:NO];
    UNTIL(Sheet());
    Press(@"Move to Trash");
    UNTIL(!Shows(app.left, @"a.txt"));
    [app deletePaths:@[P(app.left.path, @"b.txt")] permanently:NO];
    UNTIL(!Shows(app.left, @"b.txt"));
    CHECK(!Sheet());

    // More than the account can take: said before, and the user decides.
    [@"0123456789" writeToFile:P(before, @"ten.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [MGClouds.shared setValue:@5 forKey:@"iCloud"];
    [MGClouds.shared lookAfter:0];
    UNTIL([MGClouds.shared cloudOf:app.left.path].free == 5);
    [app transfer:@[P(before, @"ten.txt")] to:app.left.path move:NO];
    UNTIL(Sheet());
    CHECK(Says(Sheet(), @"Not enough space") && Says(Sheet(), @"iCloud Drive"));
    Press(@"Cancel");
    UNTIL(!Sheet());
    CHECK(![fm fileExistsAtPath:P(app.left.path, @"ten.txt")]);
    [app transfer:@[P(before, @"ten.txt")] to:app.left.path move:NO];
    UNTIL(Sheet());
    Press(@"Copy");
    UNTIL([fm fileExistsAtPath:P(app.left.path, @"ten.txt")]);
    [fm removeItemAtPath:P(before, @"ten.txt") error:nil];

    // Hidden, brought back in the settings, and one that was not found.
    Choose(SpotMenu(@"Dropbox"), @"Hide in the Sidebar");
    CHECK(![Spots(@"title") containsObject:@"Dropbox"]);
    Send(@"settings:");
    UNTIL(Settings());
    NSPopUpButton *list = Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSPopUpButton.class] && [(NSPopUpButton *)v itemWithTitle:@"Add a Cloud Folder…"]; });
    CHECK(list && [list.itemArray[0].title isEqualToString:@"5"] && [list itemWithTitle:@"Dropbox"].state == NSControlStateValueOff);
    CheckFits(Settings().contentView, @"settings with clouds");
    Shot(@"settings");
    NSMenuItem *item = [list itemWithTitle:@"Dropbox"];
    [NSApp sendAction:item.action to:item.target from:item];
    CHECK([Spots(@"title") containsObject:@"Dropbox"] && [list.itemArray[0].title isEqualToString:@"6"]);
    [Settings() performClose:nil];
    NSString *own = at(@"mega-firm");
    [fm createDirectoryAtPath:own withIntermediateDirectories:YES attributes:nil error:nil];
    [app addCloud:own service:@"MEGA"];
    UNTIL([Spots(@"title") containsObject:@"MEGA"]);
    Choose(SpotMenu(@"MEGA"), @"Remove from the Sidebar");
    UNTIL(![Spots(@"title") containsObject:@"MEGA"]);
    CHECK([fm fileExistsAtPath:own]);
    CHECK([SpotMenu(@"Clouds") indexOfItemWithTitle:@"Add a Cloud Folder…"] >= 0);

    // The panel that asks for a folder offers every service, and "Other" at the end.
    [app addCloud:nil];
    UNTIL([Sheet() isKindOfClass:NSOpenPanel.class]);
    NSOpenPanel *chooser = (id)Sheet();
    NSPopUpButton *offered = (id)Find(chooser.accessoryView, ^BOOL(NSView *v) { return [v isKindOfClass:NSPopUpButton.class]; });
    CHECK([offered itemWithTitle:@"MEGA"] && [offered itemWithTitle:@"pCloud"] && [offered itemWithTitle:@"Dropbox"] && ![offered itemWithTitle:@"iCloud Drive"] && [offered.lastItem.title isEqualToString:@"Other…"]);
    [chooser cancel:nil];
    UNTIL(!Sheet());

    // The program of MEGA without its folder: a row that asks for it, until it is known or hidden.
    [fm createDirectoryAtPath:at(@"Applications/MEGAsync.app") withIntermediateDirectories:YES attributes:nil error:nil];
    [MGClouds.shared lookAfter:0];
    NSString *asks = @"MEGA: Choose a Folder…";
    UNTIL([Spots(@"title") containsObject:asks]);
    CHECK(Holds(cell([Spots(@"title") indexOfObject:asks]), @"Add a Cloud Folder…"));
    CheckFits(cell([Spots(@"title") indexOfObject:asks]), @"a cloud without its folder");
    Shot(@"clouds-lost");
    [app addCloud:own service:@"MEGA"];
    UNTIL([Spots(@"title") containsObject:@"MEGA"] && ![Spots(@"title") containsObject:asks]);
    Choose(SpotMenu(@"MEGA"), @"Remove from the Sidebar");
    UNTIL([Spots(@"title") containsObject:asks]);
    Choose(SpotMenu(asks), @"Hide in the Sidebar");
    CHECK(![Spots(@"title") containsObject:asks] && ![Spots(@"title") containsObject:@"MEGA"]);
    [fm removeItemAtPath:at(@"Applications") error:nil];

    method_setImplementation(disks, real);
    [app.left go:before];
    UNTIL([app.left.path isEqualToString:before]);
    for (NSString *f in @[@"Library/Mobile Documents", @"Library/CloudStorage", @"pCloud Drive", @"mega-firm"]) [fm removeItemAtPath:at(f) error:nil];
    [MGClouds.shared lookAfter:0];
    UNTIL(![Spots(@"title") containsObject:@"Clouds"]);
}

/// Choosing by a pattern, by type, and going back to what was chosen. Handing files to programs, which are all pretended here.
static void TestPicking(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *before = app.left.path, *work = P(before, @"picking");
    [fm createDirectoryAtPath:P(work, @"sub") withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *n in @[@"a.jpg", @"b.JPG", @"c.png", @"copy of a.jpg", @"-x.txt", @"Makefile", @"README"]) [@"text" writeToFile:P(work, n) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [app.left go:work];
    [app.left focusList];
    UNTIL([app.left.path isEqualToString:work] && app.left.items.count == 9);
    NSSet *(^names)(void) = ^{ return [NSSet setWithArray:[app.left.targets valueForKey:@"path"]]; };
    NSUInteger (^chosen)(void) = ^{ return app.left.targets.count; };

    Key('+', 0);
    UNTIL(Sheet());
    CHECK(Says(Sheet(), @"8 of 8 fit"));   // *.* is everything, names without a dot too
    CheckFits(Sheet().contentView, @"pattern");
    Type(0, @"*.jpg; *.png; !copy*");
    CHECK(Says(Sheet(), @"3 of 8 fit"));
    Shot(@"pattern");
    Type(0, @">abc");
    CHECK(Says(Sheet(), @"I do not understand: >abc") && !((NSButton *)ButtonNamed(Sheet().contentView, @"Select")).enabled);
    Type(0, @"*.jpg; *.png; !copy*");
    Press(@"Select");
    UNTIL(!Sheet());
    CHECK(chosen() == 3);
    NSSet *three = names();
    EQUALS([NSUserDefaults.standardUserDefaults stringArrayForKey:@"patterns"].firstObject, @"*.jpg; *.png; !copy*");
    Key('-', 0);
    UNTIL(Sheet());
    NSComboBox *box = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSComboBox.class]; });
    CHECK(box.numberOfItems >= 1);
    [box selectItemAtIndex:0];
    CHECK([box.stringValue isEqualToString:@"*.jpg; *.png; !copy*"] && Says(Sheet(), @"3 of 8 fit"));
    Type(0, @"*.png");
    Press(@"Deselect");
    UNTIL(!Sheet());
    CHECK(chosen() == 2);
    for (int i = 0; i < 14; i++) MGKeepPattern([NSString stringWithFormat:@"*.%d", i]);
    CHECK([NSUserDefaults.standardUserDefaults stringArrayForKey:@"patterns"].count == 10);

    // Back to what was chosen, one step at a time.
    Key('/', 0);
    CHECK([names() isEqual:three]);
    Select(app.left, @[@"a.jpg"]);
    Key('+', NSEventModifierFlagOption);
    CHECK(chosen() == 3);   // b.JPG and the copy as well
    Key('-', NSEventModifierFlagOption);
    CHECK(chosen() < 2);
    Key('/', 0);
    CHECK(chosen() == 3);
    [fm removeItemAtPath:P(work, @"b.JPG") error:nil];
    [app.left reload];
    UNTIL(!Shows(app.left, @"b.JPG"));
    Send(@"invertSelection:");
    Key('/', 0);
    CHECK(chosen() == 2);
    Select(app.left, @[@"Makefile"]);
    Key('+', NSEventModifierFlagOption);
    CHECK(chosen() == 2);   // with README
    Select(app.left, @[@"sub"]);
    [app.left plainClick];
    Key('+', NSEventModifierFlagOption);
    CHECK(chosen() == 1 && app.left.targets[0]->isFolder);
    [app.left plainClick];

    // The filter speaks the same language, and an unfinished piece hides nothing.
    app.left.filter = @"jpg; !copy";
    CHECK(app.left.items.count == 2 && Shows(app.left, @"a.jpg"));
    app.left.filter = @"*.jpg; >";
    CHECK(app.left.items.count == 3);
    Key('/', 0);
    CHECK([app.left.filter hasSuffix:@"/"]);
    app.left.filter = @"";

    // Programs.
    __block NSArray<NSURL *> *given;
    __block NSURL *to;
    MGOutside.open = ^(NSArray<NSURL *> *files, NSURL *program) { given = files; to = program; };
    MGOutside.info = ^BOOL(NSArray<NSURL *> *files) { given = files; return YES; };
    Select(app.left, @[@"-x.txt"]);
    NSMenu *menu = [app contextMenuForPanel:app.left];
    CHECK([menu indexOfItemWithTitle:@"Open With"] == 1);
    EQUALS(menu.itemArray.lastObject.title, @"Info in Finder");
    NSMenu *with = menu.itemArray[1].submenu;
    [with.delegate menuNeedsUpdate:with];
    EQUALS(with.itemArray[0].title, @"Looking for programs…");
    UNTIL([with indexOfItemWithTitle:@"Other Program…"] > 1);
    CHECK([with.itemArray[0].title hasSuffix:@"(default)"] && with.itemArray[0].image && with.numberOfItems <= 13);
    [NSApp sendAction:with.itemArray[0].action to:with.itemArray[0].target from:with.itemArray[0]];
    CHECK(given.count == 1 && [given[0].path isEqualToString:P(work, @"-x.txt")] && [to.pathExtension isEqualToString:@"app"]);
    Select(app.left, @[@"a.jpg", @"-x.txt", @"Makefile"]);
    [with.delegate menuNeedsUpdate:with];
    UNTIL([with indexOfItemWithTitle:@"Other Program…"] >= 0);
    given = nil;
    Key('\r', NSEventModifierFlagOption);
    CHECK(given.count == 3);
    [app.left goTo:[MGPlace path:work] select:nil];
    [app.left plainClick];
    MGOutside.open = nil;
    MGOutside.info = nil;
    [app.left go:before];
    UNTIL([app.left.path isEqualToString:before]);
    [fm removeItemAtPath:work error:nil];
}

/// A key for the window "Go To…", as macOS gives it to the field or to the list.
static void GoKey(unichar key, NSEventModifierFlags flags) {
    MGGoToWindow *w = MGGoToWindow.current;
    NSString *s = [NSString stringWithCharacters:&key length:1];
    NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:w.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0];
    if (!(flags & NSEventModifierFlagCommand) || ![w performKeyEquivalent:e]) [w.firstResponder keyDown:e];
    Wait(0.02);
}
static void GoType(NSString *text) {
    NSTextView *v = (NSTextView *)MGGoToWindow.current.field.currentEditor;
    CHECK(v != nil);
    [v insertText:text replacementRange:NSMakeRange(0, v.string.length)];
}

static void TestGoTo(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *work = P(home, @"GoTo"), *before = app.left.path;
    for (NSString *f in @[@"Projekty/Kredyt łatwy", @"Projekty/Kredki", @"Projekty/.hidden", @"Klienci", @"Umowy 2026"]) [fm createDirectoryAtPath:P(work, f) withIntermediateDirectories:YES attributes:nil error:nil];
    [@"x" writeToFile:P(work, @"Projekty/list.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSArray *savedBookmarks = MGBookmarks.paths;
    MGBookmarks.paths = @[P(work, @"Klienci"), P(work, @"Projekty")];
    [MGBookmarks set:P(work, @"Klienci") name:@"Moi klienci" letter:@"k"];
    [MGRecent.shared clear];
    NSTimeInterval now = time(NULL);
    [MGRecent.shared visit:P(work, @"Projekty") at:now - 86400 * 40];
    for (int i = 0; i < 14; i++) [MGRecent.shared visit:P(work, @"Umowy 2026") at:now - 86400 * 9];
    [MGRecent.shared visit:P(work, @"Gone") at:now - 60];
    [MGRecent.shared visit:@"/Volumes/No such disk/Folder" at:now - 120];
    for (int i = 0; i < 190; i++) [MGRecent.shared visit:[NSString stringWithFormat:@"/tmp/old %d/folder", i] at:now - 86400 * 100 - i];
    [app placesChanged];
    CHECK([Spots(@"title") containsObject:@"Moi klienci"]);
    [app.left go:work];
    UNTIL([app.left.path isEqualToString:work] && Shows(app.left, @"Klienci"));
    [app.left focusList];

    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    Send(@"goTo:");
    MGGoToWindow *w = MGGoToWindow.current;
    [w display];
    double opened = (CFAbsoluteTimeGetCurrent() - start) * 1000;
    CHECK(w.visible && w.parentWindow == app.window);
    CHECK([w.shown[0].name isEqualToString:@"Moi klienci"] && w.shown[1].way == MGWayBookmark);
    CHECK(![[w.shown valueForKey:@"path"] containsObject:work]);
    EQUALS([MGGoToWindow kindOf:w.shown[0]], @"bookmark · K");
    for (MGWayTo *t in w.shown) CHECK(t.way != MGWayCommand);
    ShotOf(w, @"go-to");
    CheckFits(w.contentView, @"Go To");
    double slowest = 0;
    for (NSString *text in @[@"k", @"kr", @"kre", @"u", @"um", @"umo", @"umow", @"o", @"ol"]) {
        start = CFAbsoluteTimeGetCurrent();
        GoType(text);
        [w display];
        slowest = MAX(slowest, (CFAbsoluteTimeGetCurrent() - start) * 1000);
        if ([text isEqualToString:@"k"]) CHECK([w.shown[0].name isEqualToString:@"Moi klienci"]);
    }
    printf("Go To: opened in %.0f ms, slowest letter %.1f ms, %lu ways\n", opened, slowest, app.waysToGo.count);
    CHECK(opened < 200 && slowest < 60);
    GoType(@"umowy");
    EQUALS([MGGoToWindow kindOf:w.shown[0]], @"often, 14 times");
    GoType(@"compare");
    CHECK([[w.shown valueForKey:@"name"] containsObject:@"Compare Panels"]);
    MGWayTo *command = w.shown[[[w.shown valueForKey:@"name"] indexOfObject:@"Compare Panels"]];
    EQUALS([MGGoToWindow kindOf:command], @"⌘K");
    ShotOf(w, @"go-to-command");
    GoType(@"no such thing at all");
    CHECK(!w.shown.count && [AllTextsIn(w.contentView) containsObject:@"Nothing found"]);
    ShotOf(w, @"go-to-nothing");
    // Enter goes there, and the window is gone.
    GoType(@"umowy");
    GoKey('\r', 0);
    CHECK(!MGGoToWindow.current);
    UNTIL([app.left.path isEqualToString:P(work, @"Umowy 2026")]);
    // In the other panel; the bookmarks open with one letter.
    Send(@"goTo:");
    w = MGGoToWindow.current;
    GoKey('p', NSEventModifierFlagCommand);
    CHECK(w.mode == MGGoingBookmarks && w.shown.count == 2);
    ShotOf(w, @"go-to-bookmarks");
    GoKey('z', 0);
    CHECK(MGGoToWindow.current == w);
    GoKey('k', 0);
    CHECK(!MGGoToWindow.current);
    UNTIL([app.left.path isEqualToString:P(work, @"Klienci")]);
    Send(@"goTo:");
    GoType(@"umowy");
    NSString *other = app.right.path;
    GoKey('\r', NSEventModifierFlagCommand);
    UNTIL([app.right.path isEqualToString:P(work, @"Umowy 2026")]);
    CHECK([app.left.path isEqualToString:P(work, @"Klienci")] && app.active == app.right);   // like Option with a place of the sidebar
    [app.right go:other];

    // The recent ones: the latest first, and what is gone can leave the list.
    [app.left focusList];
    Key(NSDownArrowFunctionKey, NSEventModifierFlagOption);
    w = MGGoToWindow.current;
    CHECK(w.mode == MGGoingRecent && w.shown[0].last >= w.shown[1].last);
    ShotOf(w, @"go-to-recent");
    GoType(@"gone");
    CHECK(w.shown.count == 1);
    GoKey('\r', 0);
    UNTIL(Sheet() && Holds(Sheet().contentView, @"no longer there"));
    Press(@"Remove from the list");
    UNTIL(!Sheet());
    CHECK(![[MGRecent.shared.all valueForKey:@"path"] containsObject:P(work, @"Gone")]);
    Send(@"recentFolders:");
    GoType(@"such disk");
    GoKey('\r', 0);
    UNTIL(Sheet() && Holds(Sheet().contentView, @"not connected"));
    Press(@"OK");
    UNTIL(!Sheet());
    Send(@"recentFolders:");
    w = MGGoToWindow.current;
    NSUInteger count = w.shown.count;
    while (w.shown[w.table.selectedRow].way != MGWayRecent) GoKey(NSDownArrowFunctionKey, 0);
    NSString *gone = w.shown[w.table.selectedRow].path;
    GoKey(NSDeleteFunctionKey, 0);
    CHECK(w.shown.count == count - 1 && ![[MGRecent.shared.all valueForKey:@"path"] containsObject:gone]);   // a folder where a panel stays may be noted meanwhile
    GoKey(0x1b, 0);
    CHECK(!MGGoToWindow.current);

    // A path with Tab.
    Send(@"goTo:");
    w = MGGoToWindow.current;
    GoType([work stringByAppendingString:@"/proj"]);
    GoKey('\t', 0);
    EQUALS(w.field.stringValue, [work stringByAppendingString:@"/Projekty/"]);
    UNTIL(w.shown.count == 2);
    GoKey('k', 0);
    GoKey('\t', 0);
    EQUALS(w.field.stringValue, [work stringByAppendingString:@"/Projekty/Kred"]);
    ShotOf(w, @"go-to-path");
    GoKey('\t', 0);
    EQUALS(w.field.stringValue, [work stringByAppendingString:@"/Projekty/Kredki"]);
    GoKey(NSDownArrowFunctionKey, 0);
    EQUALS(w.field.stringValue, [work stringByAppendingString:@"/Projekty/Kredyt łatwy"]);
    GoKey(NSBackTabCharacter, NSEventModifierFlagShift);
    EQUALS(w.field.stringValue, [work stringByAppendingString:@"/Projekty/Kredki"]);
    GoType([work stringByAppendingString:@"/Projekty/list.txt"]);
    GoKey('\r', 0);
    UNTIL([app.left.path isEqualToString:P(work, @"Projekty")] && [app.left.cursor->name isEqualToString:@"list.txt"]);

    // The same in the path of a panel, with a list of its own.
    [app.left editPath];
    NSTextField *field = [app.left valueForKey:@"pathField"];
    MGCompleter *completer = [app.left valueForKey:@"completer"];
    void (^path)(NSString *) = ^(NSString *text) { [(NSTextView *)field.currentEditor insertText:text replacementRange:NSMakeRange(0, field.stringValue.length)]; };
    CHECK(![completer command:@selector(insertTab:)]);   // nothing was typed yet
    path([work stringByAppendingString:@"/Projekty/kr"]);
    CHECK([completer command:@selector(insertTab:)]);
    UNTIL(completer.list && completer.names.count == 2);
    EQUALS(field.stringValue, [work stringByAppendingString:@"/Projekty/Kred"]);
    ShotOf(completer.list, @"path-list");
    CHECK([completer command:@selector(insertTab:)]);
    EQUALS(field.stringValue, [work stringByAppendingString:@"/Projekty/Kredki"]);
    // The list gets shorter, or goes, while its window has still to be laid out: it never asks for a folder that is gone.
    NSWindow *names = completer.list;
    NSTableView *rows = Labelled(names.contentView, NSTableView.class, @"Folders");
    NSArray *two = completer.names;
    for (NSArray *next in @[@[@"1", @"2", @"3", @"4", @"5", @"6", @"7", @"8"], @[@"1"], two, @[], two]) {
        _Pragma("clang diagnostic push") _Pragma("clang diagnostic ignored \"-Wundeclared-selector\"")
        [completer performSelector:@selector(show:) withObject:next];
        _Pragma("clang diagnostic pop")
        rows.needsLayout = YES;
        [names layoutIfNeeded];
        CHECK(rows.numberOfRows == (NSInteger)next.count);
    }
    CHECK([completer command:@selector(cancelOperation:)] && !completer.list);
    CHECK(![completer command:@selector(insertTab:)]);
    path(@"../umo");
    [completer command:@selector(insertTab:)];
    UNTIL([field.stringValue isEqualToString:@"../Umowy 2026/"]);
    [app.left performSelector:@selector(pathEntered:) withObject:nil];
    UNTIL([app.left.path isEqualToString:P(work, @"Umowy 2026")]);
    CHECK(field.hidden);

    // A folder counts after two seconds, and once.
    [MGRecent.shared clear];
    [app.left go:P(work, @"Klienci")];
    UNTIL([app.left.path isEqualToString:P(work, @"Klienci")]);
    CHECK(!MGRecent.shared.all.count);
    UNTIL(MGRecent.shared.all.count == 1);
    [app.left reload];
    Wait(0.2);
    CHECK(MGRecent.shared.all[0].visits == 1);
    [MGRecent.shared save];
    NSString *file = [MGRecent.shared valueForKey:@"file"];
    CHECK([file hasPrefix:NSHomeDirectory()] && [[fm attributesOfItemAtPath:file error:nil][NSFilePosixPermissions] intValue] == 0600);
    MGRecent.shared.isOn = NO;
    [MGRecent.shared save];
    CHECK(![fm fileExistsAtPath:file]);
    MGRecent.shared.isOn = YES;

    // The name and the letter of a bookmark.
    NSMenu *menu = SpotMenu(@"Projekty");
    Choose(menu, @"Rename Bookmark…");
    UNTIL(Sheet() != nil);
    Type(0, @"Prace"); Type(1, @"xk");
    UNTIL(Holds(Sheet().contentView, @"This letter belongs to: Moi klienci"));
    ShotOf(Sheet(), @"bookmark-name");
    CheckFits(Sheet().contentView, @"name of a bookmark");
    Press(@"Move It Here");
    UNTIL(!Sheet());
    CHECK([Spots(@"title") containsObject:@"Prace"] && [[MGBookmarks letterOf:P(work, @"Projekty")] isEqualToString:@"K"] && ![MGBookmarks letterOf:P(work, @"Klienci")]);

    MGBookmarks.paths = savedBookmarks;
    [app placesChanged];
    [app.left go:before];
    UNTIL([app.left.path isEqualToString:before]);
    [fm removeItemAtPath:work error:nil];
}

/// A control of the sheet by its title or by the name that VoiceOver says.
static id SheetPart(Class kind, NSString *name) {
    return Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:kind] && ([v.accessibilityLabel isEqualToString:name] || ([v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:name])); });
}
static MGGrid *SheetGrid(void) { return Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; }); }
static void PutAged(NSString *path, NSString *text, NSTimeInterval ago) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-ago] } ofItemAtPath:path error:nil];
}
static void FillIn(NSTextField *field, NSString *text) {
    field.stringValue = text;
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:field];
}

static void TestCopyTo(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *work = P(home, @"CopyTo"), *from = P(work, @"Card"), *to = P(work, @"Photos"), *left = app.left.path, *right = app.right.path;
    for (NSString *n in @[@"IMG_1.jpg", @"IMG_2.jpg", @"IMG_3.jpg", @"list.txt"]) PutAged(P(from, n), n, 100);
    PutAged(P(from, @"Day/a.jpg"), @"a", 100);
    PutAged(P(from, @"Day/b.txt"), @"b", 100);
    [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
    [app.left go:from];
    [app.right go:to];
    UNTIL([app.left.path isEqualToString:from] && Shows(app.left, @"Day") && [app.right.path isEqualToString:to]);

    // Nothing under the cursor, nothing to copy: the command is grey.
    NSMenuItem *(^item)(NSString *) = ^(NSString *action) { return [[NSMenuItem alloc] initWithTitle:@"" action:NSSelectorFromString(action) keyEquivalent:@""]; };
    Select(app.left, @[@"IMG_1.jpg"]);
    CHECK([app validateMenuItem:item(@"copyTo:")] && [app validateMenuItem:item(@"moveTo:")]);

    // One file: its whole name, and a folder that is not there yet.
    CHECK(Shortcut(96, kCGEventFlagMaskShift | kCGEventFlagMaskSecondaryFn));
    UNTIL(Sheet() != nil);
    NSTextField *where = SheetPart(NSTextField.class, @"Where to"), *name = SheetPart(NSTextField.class, @"New name");
    CHECK(where && name && [where.stringValue hasSuffix:@"CopyTo/Photos/"]);
    EQUALS(name.stringValue, @"IMG_1.jpg");
    CHECK([Sheet() makeFirstResponder:name] && NSEqualRanges(name.currentEditor.selectedRange, NSMakeRange(0, 5)));
    NSButton *go = ButtonNamed(Sheet().contentView, @"Copy");
    CHECK(go.enabled);
    FillIn(name, @"a/b.jpg");
    CHECK(!go.enabled);
    FillIn(name, @"");
    CHECK(!go.enabled);
    FillIn(name, @"Crete.jpg");
    FillIn(where, @"../Photos/2026/Crete");
    UNTIL(go.enabled && Holds(Sheet().contentView, @"The folder “Crete” will be created"));
    UNTIL(Holds(Sheet().contentView, @"IMG_1.jpg → Crete.jpg") && Holds(Sheet().contentView, @"files: 1"));
    ShotOf(Sheet(), @"copy-to-one");
    CheckFits(Sheet().contentView, @"Copy To");
    Press(@"Copy");
    UNTIL(Exists(P(to, @"2026/Crete/Crete.jpg")) && !app.queue.busy);
    Send(@"undo:");
    UNTIL(!Exists(P(to, @"2026")));

    // Several with a counter and a pattern: only what fits is counted.
    Select(app.left, @[@"IMG_1.jpg", @"IMG_2.jpg", @"IMG_3.jpg", @"list.txt", @"Day"]);
    Send(@"copyTo:");
    UNTIL(Sheet() != nil);
    where = SheetPart(NSTextField.class, @"Where to");
    name = SheetPart(NSTextField.class, @"New name (optional)");
    NSComboBox *only = SheetPart(NSComboBox.class, @"Only files");
    go = ButtonNamed(Sheet().contentView, @"Copy");
    CHECK(where && name && only && !name.stringValue.length);
    FillIn(name, @"Summer");
    UNTIL(!go.enabled && Holds(Sheet().contentView, @"Add [C] so that the names differ"));
    ShotOf(Sheet(), @"copy-to-mistake");
    FillIn(name, @"Summer [C]");
    FillIn(only, @"*.jpg");
    UNTIL(go.enabled && Holds(Sheet().contentView, @"IMG_1.jpg → Summer 01.jpg") && Holds(Sheet().contentView, @"files: 4"));
    CHECK(Holds(Sheet().contentView, @"and 3 more"));
    ShotOf(Sheet(), @"copy-to");
    CheckFits(Sheet().contentView, @"Copy To, several");
    Press(@"Copy");
    UNTIL(Exists(P(to, @"Summer 03.jpg")) && Exists(P(to, @"Summer 04/a.jpg")) && !app.queue.busy);
    CHECK(!Exists(P(to, @"Summer 04/b.txt")) && ![fm fileExistsAtPath:P(to, @"list.txt")]);
    Send(@"undo:");
    UNTIL(![fm contentsOfDirectoryAtPath:to error:nil].count);
    // A folder does not go into itself, and nothing fits.
    Select(app.left, @[@"Day"]);
    Send(@"copyTo:");
    UNTIL(Sheet() != nil);
    go = ButtonNamed(Sheet().contentView, @"Copy");
    FillIn(SheetPart(NSTextField.class, @"Where to"), P(from, @"Day/deeper"));
    UNTIL(!go.enabled && Holds(Sheet().contentView, @"cannot copy a folder into itself"));
    FillIn(SheetPart(NSTextField.class, @"Where to"), to);
    UNTIL(go.enabled);
    FillIn(SheetPart(NSComboBox.class, @"Only files"), @"*.zip");
    UNTIL(!go.enabled && Holds(Sheet().contentView, @"No file fits the pattern"));
    Press(@"Cancel");
    // Moving changes the words, and Move To… begins with it.
    Select(app.left, @[@"list.txt"]);
    Send(@"moveTo:");
    UNTIL(Sheet() != nil);
    CHECK(ButtonNamed(Sheet().contentView, @"Move") && ((NSButton *)SheetPart(NSButton.class, @"Move instead of copying")).state);
    FillIn(SheetPart(NSTextField.class, @"New name"), @"moved.txt");
    Press(@"Move");
    UNTIL(Exists(P(to, @"moved.txt")) && !Exists(P(from, @"list.txt")) && !app.queue.busy);
    Send(@"undo:");
    UNTIL(Exists(P(from, @"list.txt")));

    // One question for everything, and an answer for each.
    PutAged(P(to, @"IMG_1.jpg"), @"older", 900);
    PutAged(P(to, @"IMG_2.jpg"), @"newer", 10);
    PutAged(P(to, @"IMG_3.jpg"), @"same", 100);
    NSDate *arrives = [fm attributesOfItemAtPath:P(from, @"IMG_3.jpg") error:nil].fileModificationDate;
    [fm setAttributes:@{ NSFileModificationDate: [arrives dateByAddingTimeInterval:-2] } ofItemAtPath:P(to, @"IMG_3.jpg") error:nil];   // no difference
    PutAged(P(to, @"Day/a.jpg"), @"older a", 900);
    PutAged(P(to, @"list.txt/inside.txt"), @"folder", 10); // a folder where a file arrives
    [app.right reload];
    UNTIL(Shows(app.right, @"IMG_3.jpg"));
    NSArray *all = @[@"IMG_1.jpg", @"IMG_2.jpg", @"IMG_3.jpg", @"list.txt", @"Day"];
    Select(app.left, all);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    CHECK(SheetGrid().rows.count == 5);
    ShotOf(Sheet(), @"conflicts");
    CheckFits(Sheet().contentView, @"files that exist");
    Press(@"Decide one by one");
    MGGrid *grid = SheetGrid();
    NSString *(^said)(NSString *) = ^NSString *(NSString *file) {
        for (NSArray *r in grid.rows) if ([r[0] isEqualToString:file]) return [r[3] componentsSeparatedByString:@"  "][0];
        return nil;
    };
    NSUInteger (^row)(NSString *) = ^(NSString *file) { return [grid.rows indexOfObjectPassingTest:^BOOL(NSArray *r, NSUInteger i, BOOL *stop) { return [r[0] isEqualToString:file]; }]; };
    EQUALS(said(@"IMG_1.jpg"), @"Replace");
    EQUALS(said(@"IMG_2.jpg"), @"Keep both");
    EQUALS(said(@"IMG_3.jpg"), @"Keep both");
    EQUALS(said(@"Day/a.jpg"), @"Replace");
    EQUALS(said(@"list.txt"), @"Keep both");
    CHECK(Sheet().firstResponder == grid.table);
    CHECK(ButtonNamed(Sheet().contentView, @"Replace").hidden && [ButtonNamed(Sheet().contentView, @"Continue").keyEquivalent isEqualToString:@"\r"]);
    ShotOf(Sheet(), @"conflicts-each");
    CheckFits(Sheet().contentView, @"one by one");
    // Space goes through the answers; several rows change together; what cannot replace, does not.
    NSMutableIndexSet *two = [NSMutableIndexSet indexSetWithIndex:row(@"IMG_2.jpg")];
    [two addIndex:row(@"IMG_3.jpg")];
    // F3 shows both files. Afterwards the keyboard belongs to the question again, and the panels below it hear nothing.
    NSWindow *question = Sheet();
    [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row(@"IMG_1.jpg")] byExtendingSelection:NO];
    NSRunningApplication *front = NSWorkspace.sharedWorkspace.frontmostApplication;
    [NSApp activateIgnoringOtherApps:YES];   // only the program in front has a key window
    Wait(0.5);
    BOOL inFront = NSApp.active;   // macOS may leave it to the user
    if (!inFront) printf("skipped, because another program is in front: the key window after F3\n");
    WindowKey(question, NSF3FunctionKey, 0);
    UNTIL(MGLook.current.window.visible && (MGLook.current.window.keyWindow || !inFront));
    NSWindow *both = MGLook.current.window;
    ShotOf(both, @"conflicts-both");
    WindowKey(both, 27, 0);
    UNTIL(!both.visible);
    UNTIL(NSApp.keyWindow == question || !inFront);
    CHECK(question.visible && app.window.attachedSheet == question && question.firstResponder == grid.table);
    for (NSNumber *flags in @[@0, @(NSEventModifierFlagCommand), @(NSEventModifierFlagFunction)]) for (NSNumber *key in @[@(NSF8FunctionKey), @(NSDeleteFunctionKey), @127, @(NSF6FunctionKey)]) {
        unichar c = key.unsignedShortValue;
        NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags.unsignedIntegerValue timestamp:0 windowNumber:app.window.windowNumber
            context:nil characters:[NSString stringWithCharacters:&c length:1] charactersIgnoringModifiers:[NSString stringWithCharacters:&c length:1] isARepeat:NO keyCode:0];
        [NSApp.mainMenu performKeyEquivalent:e];
        [app.window sendEvent:e];   // even if the window below should get it
    }
    for (NSString *action in @[@"moveToTrash:", @"deleteForever:", @"moveToOther:", @"rename:"]) {
        NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"" action:NSSelectorFromString(action) keyEquivalent:@""];
        CHECK(![app validateMenuItem:item]);
    }
    Wait(0.3);
    CHECK(app.window.attachedSheet == question && !question.attachedSheet && !app.queue.busy);
    for (NSString *n in all) CHECK(Exists(P(from, n)));
    [front activateWithOptions:0];
    [grid.table selectRowIndexes:two byExtendingSelection:NO];
    WindowKey(Sheet(), ' ', 0);
    EQUALS(said(@"IMG_2.jpg"), @"Skip");
    EQUALS(said(@"IMG_3.jpg"), @"Skip");
    CHECK([grid.table.selectedRowIndexes isEqual:two]);
    [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row(@"list.txt")] byExtendingSelection:NO];
    WindowKey(Sheet(), ' ', 0);
    EQUALS(said(@"list.txt"), @"Skip");
    WindowKey(Sheet(), ' ', 0);
    EQUALS(said(@"list.txt"), @"Keep both");
    // One that appears after the question keeps both.
    PutAged(P(from, @"Day/late.jpg"), @"arrives", 100);
    PutAged(P(to, @"Day/late.jpg"), @"was first", 5);
    Press(@"Continue");
    UNTIL([Text(P(to, @"IMG_1.jpg")) isEqualToString:@"IMG_1.jpg"] && !app.queue.busy);
    EQUALS(Text(P(to, @"IMG_2.jpg")), @"newer");
    EQUALS(Text(P(to, @"IMG_3.jpg")), @"same");
    EQUALS(Text(P(to, @"Day/a.jpg")), @"a");
    EQUALS(Text(P(to, @"Day/late.jpg")), @"was first");
    EQUALS(Text(P(to, @"Day/late (1).jpg")), @"arrives");
    CHECK(Exists(P(to, @"list.txt/inside.txt")) && Exists(P(to, @"list (1).txt")) && !Exists(P(to, @"IMG_2 (1).jpg")));
    Send(@"undo:");
    UNTIL([Text(P(to, @"IMG_1.jpg")) isEqualToString:@"older"] && !Exists(P(to, @"list (1).txt")));
    EQUALS(Text(P(to, @"Day/a.jpg")), @"older a");
    EQUALS(Text(P(to, @"Day/late.jpg")), @"was first");
    UNTIL(!app.queue.busy);

    // Only older ones, decided in the window before.
    Select(app.left, @[@"IMG_1.jpg", @"IMG_2.jpg"]);
    Send(@"copyTo:");
    UNTIL(Sheet() != nil);
    NSSegmentedControl *exists = SheetPart(NSSegmentedControl.class, @"When a file already exists");
    CHECK(exists.selectedSegment == 0 && [exists isEnabledForSegment:1]);
    exists.selectedSegment = 1;
    Press(@"Copy");
    UNTIL([Text(P(to, @"IMG_1.jpg")) isEqualToString:@"IMG_1.jpg"] && !app.queue.busy);
    CHECK(!Sheet());
    EQUALS(Text(P(to, @"IMG_2.jpg")), @"newer");

    [app.left go:left];
    [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
    [fm removeItemAtPath:work error:nil];
}

static void TestCommander(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *work = P(home, @"Commander"), *left = app.left.path;
    [fm createDirectoryAtPath:P(work, @"Big") withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSMutableData dataWithLength:5000] writeToFile:P(work, @"Big/file.bin") atomically:NO];
    [fm createDirectoryAtPath:P(work, @"Weighed") withIntermediateDirectories:YES attributes:nil error:nil];
    [[NSMutableData dataWithLength:300] writeToFile:P(work, @"Weighed/one.bin") atomically:NO];
    PutAged(P(work, @"one.txt"), @"1", 9);
    NSArray<MGSite *> *sites = MGSite.saved;
    MGSite *known = [MGSite new];
    known.name = @"Shop"; known.protocol = @"SFTP"; known.host = @"shop.example.com"; known.port = 22; known.user = @"alex"; known.path = @"/www";
    MGSite.saved = @[known];
    // As Windows writes them: another alphabet, the servers in a file of their own, and passwords.
    NSData *(^old)(NSString *) = ^(NSString *text) { return [[text stringByReplacingOccurrencesOfString:@"\n" withString:@"\r\n"] dataUsingEncoding:NSWindowsCP1250StringEncoding]; };
    [old(@"[Configuration]\nx=1\n[DirMenu]\nmenu1=&Umowy łódzkie\ncmd1=cd D:\\Umowy\nmenu2=Notatnik\ncmd2=notepad.exe\n") writeToFile:P(work, @"wincmd.ini") atomically:NO];
    [old(@"[connections]\n1=Shop\n2=Blog\n3=Galeria źródeł\n[Shop]\nhost=ftp.example.com\nusername=shop\npassword=A1B2C3SECRET\ndirectory=/public\n"
          "[Blog]\nhost=sftp://shop.example.com\nusername=alex\npassword=99SECRET\ndirectory=/www\n[Galeria źródeł]\nhost=ftpes://img.example.com:2121\nusername=alex\n") writeToFile:P(work, @"WCX_FTP.INI") atomically:NO];
    NSData *before = [NSData dataWithContentsOfFile:P(work, @"WCX_FTP.INI")];
    NSDate *date = [fm attributesOfItemAtPath:P(work, @"WCX_FTP.INI") error:nil].fileModificationDate;

    CHECK([app validateMenuItem:[[NSMenuItem alloc] initWithTitle:@"" action:@selector(fromCommander:) keyEquivalent:@""]]);
    Send(@"fromCommander:");
    UNTIL(Sheet() != nil);
    CHECK(!ButtonNamed(Sheet().contentView, @"Bring Over").enabled && ButtonNamed(Sheet().contentView, @"Choose File…"));
    ShotOf(Sheet(), @"commander-empty");
    CheckFits(Sheet().contentView, @"Total Commander");
    Press(@"Close");
    UNTIL(!Sheet());
    [app bringFrom:P(work, @"wincmd.ini")];
    UNTIL(Sheet() && ButtonNamed(Sheet().contentView, @"Bring Over").enabled);
    CHECK(Holds(Sheet().contentView, @"Settings: wincmd.ini") && Holds(Sheet().contentView, @"Favourite folders (1)") && Holds(Sheet().contentView, @"left out here: 1"));
    CHECK(ButtonNamed(Sheet().contentView, @"FTP servers (2)").state);
    ShotOf(Sheet(), @"commander");
    CheckFits(Sheet().contentView, @"Total Commander, read");
    NSMutableArray<NSButton *> *lists = [NSMutableArray array];
    Find(Sheet().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:@"Show List"]) [lists addObject:(id)v]; return NO; });
    CHECK(lists.count == 2);
    NSWindow *window = Sheet();
    [lists[1] performClick:nil];
    UNTIL(Sheet() != window);
    MGGrid *grid = SheetGrid();
    CHECK(grid.rows.count == 3 && grid.checked.count == 2 && [grid.rows[1][2] isEqualToString:@"already here"] && [grid.rows[0][2] isEqualToString:@"without encryption"]);
    EQUALS(grid.rows[2][1], @"ftps://alex@img.example.com:2121");
    CHECK(![grid.rows[2][0] isEqualToString:@"Galeria źródeł"]);
    NSPopUpButton *letters = SheetPart(NSPopUpButton.class, @"Letters look wrong? The file is in:");
    [letters selectItemWithTag:1250];
    [letters sendAction:letters.action to:letters.target];
    UNTIL([grid.rows[2][0] isEqualToString:@"Galeria źródeł"]);
    ShotOf(Sheet(), @"commander-servers");
    CheckFits(Sheet().contentView, @"servers of Total Commander");
    for (NSString *text in AllTextsIn(app.window.attachedSheet.contentView)) CHECK(![text containsString:@"SECRET"]);
    Press(@"Close");
    [lists[0] performClick:nil];
    UNTIL(Sheet() != window);
    CHECK(SheetGrid().rows.count == 2);
    EQUALS(SheetGrid().rows[0][0], @"Umowy łódzkie");
    ShotOf(Sheet(), @"commander-folders");
    Press(@"Close");
    UNTIL(Sheet() == window);
    [ButtonNamed(window.contentView, @"Bring Over") performClick:nil];
    CHECK(MGSite.saved.count == 3 && Holds(window.contentView, @"servers: 2"));
    EQUALS(MGSite.saved[1].name, @"Shop (2)");
    CHECK([MGSite.saved[1].protocol isEqualToString:@"FTP"] && !MGSite.saved[1].password.length && MGSite.saved[2].port == 2121);
    CHECK(![[[NSUserDefaults.standardUserDefaults dictionaryRepresentation] description] containsString:@"SECRET"]);
    ShotOf(window, @"commander-done");
    CheckFits(window.contentView, @"Total Commander, done");
    [ButtonNamed(window.contentView, @"Undo") performClick:nil];
    CHECK(MGSite.saved.count == 1 && ButtonNamed(window.contentView, @"Bring Over").enabled);
    CHECK([before isEqualToData:[NSData dataWithContentsOfFile:P(work, @"WCX_FTP.INI")]] && [date isEqualToDate:[fm attributesOfItemAtPath:P(work, @"WCX_FTP.INI") error:nil].fileModificationDate]);

    // The three keys.
    NSSegmentedControl *keys = SheetPart(NSSegmentedControl.class, @"Keys");
    keys.selectedSegment = 1;
    [keys sendAction:keys.action to:keys.target];
    CHECK(MGCommanderKeys() && Sheet() == window);
    Press(@"Close");
    UNTIL(!Sheet());
    [app.left go:work];
    UNTIL([app.left.path isEqualToString:work] && Shows(app.left, @"Big"));
    [app.left point:P(work, @"Big")];
    [app.left focusList];
    Key(' ', 0);
    CHECK([app.left.cursor->name isEqualToString:@"Big"] && app.left.cursor->marked);
    UNTIL(app.left.cursor->sizeKnown && app.left.cursor->size >= 5000);
    Key(' ', 0);
    CHECK(!app.left.cursor->marked);
    BOOL (^summed)(void) = ^BOOL { for (MGItem *it in app.left.items) if ([it->name isEqualToString:@"Weighed"]) return it->sizeKnown; return NO; };
    for (MGItem *it in app.left.items) if ([it->name isEqualToString:@"Weighed"]) it->sizeKnown = NO;
    Key('l', NSEventModifierFlagControl);
    UNTIL(summed());
    Key('d', NSEventModifierFlagControl);
    CHECK(MGGoToWindow.current.mode == MGGoingBookmarks);
    GoKey(0x1b, 0);
    CHECK(!MGGoToWindow.current && !Exists(P(work, @"Big 2")));
    NSArray *first = app.shortcutGroups[0][1];
    CHECK([[first valueForKeyPath:@"@unionOfArrays.self"] containsObject:@"Mark and stay"] && !ButtonNamed(app.window.contentView, @"Quick Look"));
    ShotOf(app.window, @"commander-keys");
    MGUseCommanderKeys(NO);
    CHECK(!MGCommanderKeys());
    // Those that work in both.
    CGEventFlags fn = kCGEventFlagMaskSecondaryFn;
    [app.left point:P(work, @"one.txt")];
    [app.left focusList];
    CHECK(Shortcut(97, kCGEventFlagMaskShift | fn));   // ⇧F6
    UNTIL(Sheet() && Holds(Sheet().contentView, @"one.txt"));
    Press(@"Cancel");
    CHECK(Shortcut(96, kCGEventFlagMaskAlternate | fn));   // ⌥F5
    UNTIL(Sheet() != nil);
    Press(@"Cancel");
    CHECK(Shortcut(98, kCGEventFlagMaskAlternate | fn));   // ⌥F7
    UNTIL(Sheet() != nil);
    CloseSheet();

    // Empty, damaged and huge files, and settings that are somewhere else.
    PutAged(P(work, @"Other/empty.ini"), @"", 1);
    [[NSMutableData dataWithLength:5 << 20] writeToFile:P(work, @"Other/huge.ini") atomically:NO];
    PutAged(P(work, @"Other/away.ini"), @"[DirMenu]\nRedirectSection=%COMMANDER_PATH%\\menu.ini\n", 1);
    MGCommanderFile *f = [MGCommanderFile read:P(work, @"Other/empty.ini") page:1252 error:nil];
    CHECK(f && !f.folders.count && !f.servers.count && !f.missing);
    f = [MGCommanderFile read:P(work, @"Other/huge.ini") page:1252 error:nil];
    CHECK(f && !f.folders.count && !f.servers.count);
    f = [MGCommanderFile read:P(work, @"Other/away.ini") page:1252 error:nil];
    EQUALS(f.missing, @"menu.ini");
    PutAged(P(work, @"Other/Menu.ini"), @"[DirMenu]\nmenu1=A\ncmd1=cd C:\\A\n", 1);
    f = [MGCommanderFile read:P(work, @"Other/away.ini") page:1252 error:nil];
    CHECK(f.folders.count == 1 && !f.missing);
    NSError *error;
    CHECK(![MGCommanderFile read:P(work, @"Other/none.ini") page:1252 error:&error] && error);

    MGSite.saved = sites;
    [app placesChanged];
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [fm removeItemAtPath:work error:nil];
}

static void TestHandy(void) {
    TestCommander();
    TestCopyTo();
    TestGoTo();
    TestPicking();
    TestCloudPlaces();
}

/// The windows of this part in another language.
static void TestHandyWords(NSString *code) {
    NSString *(^named)(NSString *) = ^(NSString *what) { return [NSString stringWithFormat:@"%@, %@", code, what]; };
    void (^look)(NSString *) = ^(NSString *what) {
        [Sheet() layoutIfNeeded];
        CheckFits(Sheet().contentView, named(what));
        CHECK(Sheet().frame.size.width <= app.window.frame.size.width);
        ShotOf(Sheet(), [NSString stringWithFormat:@"%@-%@", code, what]);
    };
    NSString *work = P(home, @"handy words"), *from = P(work, @"Card"), *to = P(work, @"Photos"), *left = app.left.path, *right = app.right.path;
    for (NSString *n in @[@"IMG_1.jpg", @"list.txt"]) { PutAged(P(from, n), n, 100); PutAged(P(to, n), @"-", [n hasSuffix:@"jpg"] ? 900 : 10); }
    PutAged(P(to, @"both/x.txt"), @"x", 10);
    PutAged(P(from, @"both"), @"x", 10);
    [app.left go:from];
    [app.right go:to];
    UNTIL([app.left.path isEqualToString:from] && Shows(app.left, @"list.txt") && [app.right.path isEqualToString:to]);
    NSArray *all = @[@"IMG_1.jpg", @"list.txt", @"both"];
    Select(app.left, all);
    Send(@"copyTo:");
    UNTIL(Sheet() != nil);
    look(@"copy to");
    FillIn(SheetPart(NSTextField.class, L(@"New name (optional)")), @"Summer");
    UNTIL(Holds(Sheet().contentView, L(@"Add [C] so that the names differ")));
    look(@"copy to, mistake");
    FillIn(SheetPart(NSTextField.class, L(@"New name (optional)")), @"Summer [C]");
    FillIn(SheetPart(NSTextField.class, L(@"Where to")), @"../A new one");
    UNTIL(Holds(Sheet().contentView, [NSString stringWithFormat:L(@"The folder “%@” will be created"), @"A new one"]));
    look(@"copy to, new folder");
    Press(L(@"Cancel"));
    UNTIL(!Sheet());
    Select(app.left, all);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    look(@"conflicts");
    Press(L(@"Decide one by one"));
    look(@"conflicts, one by one");
    CloseSheet();

    [app renameBookmark:from];
    UNTIL(Sheet() != nil);
    look(@"bookmark");
    CloseSheet();
    for (NSString *mode in @[@"goTo:", @"recentFolders:", @"bookmarks:"]) {
        Send(mode);
        UNTIL(MGGoToWindow.current != nil);
        NSWindow *w = (NSWindow *)MGGoToWindow.current;
        [w layoutIfNeeded];
        CheckFits(w.contentView, named([@"go to " stringByAppendingString:mode]));
        ShotOf(w, [NSString stringWithFormat:@"%@-go-%@", code, mode]);
        GoKey(0x1b, 0);
    }

    PutAged(P(work, @"TC/wincmd.ini"), @"[DirMenu]\nmenu1=Photos\ncmd1=cd D:\\Photos\nmenu2=Notes\ncmd2=notepad.exe\n", 1);
    PutAged(P(work, @"TC/wcx_ftp.ini"), @"[connections]\n1=Blog\n[Blog]\nhost=ftp.example.com\nusername=alex\n", 1);
    [app bringFrom:nil];
    UNTIL(Sheet() != nil);
    look(@"commander, empty");
    Press(L(@"Close"));
    UNTIL(!Sheet());
    [app bringFrom:P(work, @"TC/wincmd.ini")];
    UNTIL(Sheet() && ButtonNamed(Sheet().contentView, L(@"Bring Over")).enabled);
    look(@"commander");
    NSMutableArray<NSButton *> *lists = [NSMutableArray array];
    Find(Sheet().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:L(@"Show List")]) [lists addObject:(id)v]; return NO; });
    NSWindow *window = Sheet();
    for (NSButton *b in lists) {
        [b performClick:nil];
        UNTIL(Sheet() != window);
        look([NSString stringWithFormat:@"commander, list %lu", [lists indexOfObject:b]]);
        Press(L(@"Close"));
        UNTIL(Sheet() == window);
    }
    Press(L(@"Close"));
    UNTIL(!Sheet());
    [app.left go:left];
    [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right] && Shows(app.left, @"notes.txt"));
    [NSFileManager.defaultManager removeItemAtPath:work error:nil];
}
