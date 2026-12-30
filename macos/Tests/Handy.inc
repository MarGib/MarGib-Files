// What came with 3.3.3: clouds, choosing by patterns, going to a folder, copying to one, and moving from Total Commander.
#import "MGCloud.h"
#import "MGCommander.h"
#import "MGGoTo.h"
#import "MGPick.h"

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

static void TestHandy(void) {
    TestPicking();
    TestCloudPlaces();
}
