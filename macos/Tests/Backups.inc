// Backups to clouds in the windows: a new one, the preview, the row in the sidebar with its card, and bringing files back. The clouds are folders in the home of the test.
#import "MGBackupKeeper.h"
#import "MGBackupWindow.h"
#import "MGBackupWork.h"

/// How much has to stay free on the disk: whether these tests pass is not to depend on how full the Mac is.
static void Room(int64_t stays) { method_setImplementation(class_getClassMethod(MGBackupRun.class, @selector(reserveAt:)), imp_implementationWithBlock(^int64_t(id me, NSString *path) { return stays; })); }
static NSString *Lines(MGBackupWindow *w) { NSMutableArray *all = [NSMutableArray array]; for (NSUInteger i = 0; i < w.list.count; i++) [all addObject:w.list.spoken(i) ?: @"?"]; return [all componentsJoinedByString:@"\n"]; }
static void ChooseLine(MGBackupWindow *w, NSString *text) {
    for (NSUInteger i = 0; i < w.list.count; i++) if ([w.list.spoken(i) hasPrefix:text]) { w.list.selected = i; w.list.chosen(); return; }
    printf("no line: %s in\n%s\n", text.UTF8String, Lines(w).UTF8String);
    CHECK(NO);
}
static BOOL PageShown(MGBackupWindow *w, NSString *title) { for (NSUInteger i = 0; i < w.pages.count; i++) if ([w.pages.spoken(i) hasPrefix:title]) return YES; return NO; }
static void Tick(MGBackupWindow *w, NSUInteger row) { w.list.ticked([NSIndexSet indexSetWithIndex:row]); }
static NSButton *Box(NSWindow *sheet, NSString *title) { return Find(sheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:title]; }); }

static void TestBackupWindows(void) {
    Room(0);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *home = NSHomeDirectory(), *cloud = P(home, @"Library/CloudStorage"), *box = P(cloud, @"Dropbox"), *one = P(cloud, @"OneDrive-Personal"), *drive = P(cloud, @"GoogleDrive-alex@example.com");
    for (NSString *f in @[box, one, P(drive, @"My Drive")]) CHECK([fm createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil]);
    Method ask = class_getInstanceMethod(MGClouds.class, NSSelectorFromString(@"askQuota"));
    IMP asked = method_setImplementation(ask, imp_implementationWithBlock(^(id me) { }));
    [MGClouds.shared lookAfter:0];
    UNTIL(MGClouds.shared.shown.count >= 3);
    NSString *docs = P(left, @"Contracts");
    Save(P(docs, @"Lease 2026.txt"), @"a lease\n");
    Save(P(docs, @"Offers/Kitchen.txt"), @"an offer\n");
    Save(P(docs, @"Offers/Garden.txt"), @"another offer\n");
    Save(P(docs, @"Notes.txt"), @"one\ntwo\nthree\n");
    Save(P(docs, @".env"), @"KEY=1\n");

    // From the menu, for the selected folder.
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left] && Shows(app.left, @"Contracts"));
    Select(app.left, @[@"Contracts"]);
    CHECK(!app.sidebar.backups.count);
    Send(@"backup:");
    NSWindow *sheet = Sheet();
    CHECK(sheet && Says(sheet, @"New backup to clouds") && Says(sheet, @"The backup deletes nothing in the clouds."));
    if (!sheet) return;
    CHECK(Box(sheet, @"Contracts"));
    EQUALS(((NSTextField *)Labelled(sheet.contentView, NSTextField.class, @"Name")).stringValue, @"Contracts");
    UNTIL(Says(sheet, @"files: 5,"));
    // Without a cloud nothing is saved.
    PressIn(sheet, @"Save and Show Preview");
    CHECK(SheetOf(sheet) != sheet && Says(SheetOf(sheet), @"Choose at least one cloud."));
    PressIn(SheetOf(sheet), @"OK");
    for (MGCloud *c in MGClouds.shared.shown) if ([@[box, one, drive] containsObject:c.path]) [Box(sheet, c.title) performClick:nil];
    CHECK(Says(sheet, @"on this computer. Free:"));
    // The fields for a password come with the switch, and stay inside.
    NSSwitch *lock = Labelled(sheet.contentView, NSSwitch.class, @"Encrypt with a password (.mgenc)");
    NSTextField *password = Labelled(sheet.contentView, NSTextField.class, @"Password"), *again = Labelled(sheet.contentView, NSTextField.class, @"Again");
    CHECK(password.hiddenOrHasHiddenAncestor);
    [lock performClick:nil];
    CHECK(!password.hiddenOrHasHiddenAncestor && !again.hiddenOrHasHiddenAncestor);
    Wait(0.1);
    CheckFits(sheet.contentView, @"new backup, encrypted");
    Shot(@"backup-new-locked");
    PressIn(sheet, @"Save and Show Preview");
    CHECK(Says(SheetOf(sheet), @"Enter a password."));
    PressIn(SheetOf(sheet), @"OK");
    password.stringValue = @"one"; again.stringValue = @"two";
    PressIn(sheet, @"Save and Show Preview");
    CHECK(Says(SheetOf(sheet), @"The passwords differ."));
    PressIn(SheetOf(sheet), @"OK");
    [lock performClick:nil];
    CHECK(password.hiddenOrHasHiddenAncestor && !MGBackup.all.count);
    Shot(@"backup-new");
    CheckFits(sheet.contentView, @"new backup");
    PressIn(sheet, @"Save and Show Preview");
    UNTIL(!Sheet() && MGBackup.all.count == 1);
    MGBackup *b = MGBackup.all.firstObject;
    MGBackupKeeper *k = [MGBackupKeeper of:b];
    CHECK(b.places.count == 3 && b.when == MGBackupDaily && !b.seen && !b.isEncrypted);

    // The preview. Nothing was copied before somebody agreed.
    MGBackupWindow *w = [MGBackupWindow open:b app:app page:MGBackupPageCopy];
    UNTIL(w.list.count == 5);
    CHECK(![fm fileExistsAtPath:b.places[0].folder]);
    CHECK([Lines(w) containsString:@"Offers/Kitchen.txt"] && [Lines(w) containsString:@"Dropbox: new"] && Says(w.window, @"Selected: 5 of 5"));
    CHECK(!PageShown(w, @"Changed There") && !PageShown(w, @"Deleted Here"));
    CheckFits(w.window.contentView, @"backup preview");
    ShotOf(w.window, @"backup-preview");
    // Files with passwords are asked about.
    PressIn(w.window, @"Copy files: 5");
    CHECK(Says(SheetOf(w.window), @".env") && Says(SheetOf(w.window), @"everybody who gets into the account"));
    PressIn(SheetOf(w.window), @"Leave Them Out");
    UNTIL(!k.isCopying && b.last && !k.isLooking && [fm fileExistsAtPath:[b.places[2].folder stringByAppendingPathComponent:@"Contracts/Notes.txt"]]);
    for (MGBackupPlace *p in b.places) CHECK([fm fileExistsAtPath:[p.folder stringByAppendingPathComponent:@"Contracts/Offers/Kitchen.txt"]] && ![fm fileExistsAtPath:[p.folder stringByAppendingPathComponent:@"Contracts/.env"]]);
    CHECK(b.seen && b.secrets == MGBackupSecretsLeftOut);
    UNTIL(!w.list.count && Says(w.window, @"Files without changes: 4"));
    ShotOf(w.window, @"backup-done");

    // The sidebar.
    UNTIL(app.sidebar.backups.count == 1);
    EQUALS(app.sidebar.backups[0].name, @"Contracts");
    UNTIL([app.sidebar.backups[0].tip containsString:@"Last copy:"] && [app.sidebar.backups[0].tip containsString:@"Dropbox:"]);
    NSRect row = NSZeroRect;
    CHECK([app.sidebar viewOf:b.ident rect:&row] != nil && row.size.height > 10 && ![app.sidebar viewOf:@"other" rect:&row]);
    NSMenu *menu = [NSMenu new];
    app.sidebar.backups[0].commands(menu);
    CHECK(menu.numberOfItems >= 6);
    [w.window orderOut:nil];
    app.sidebar.backups[0].run();
    Wait(0.2);
    if (!Locked(@"the card of a backup")) {
        NSWindow *card = CardWindow();
        CHECK(card && Seen(card, @"Copy Now") && Says(card, @"Dropbox"));
        CheckFits(card.contentView, @"card of a backup");
        ShotOf(card, @"backup-card");
        // What it tells changes while it is open, and so does its row; the card stays.
        Method sending = class_getInstanceMethod(MGBackupKeeper.class, NSSelectorFromString(@"sendingIn:")), stand = class_getInstanceMethod(MGBackupKeeper.class, @selector(standIn:));
        __block NSUInteger left = 0;
        IMP sends = method_setImplementation(sending, imp_implementationWithBlock(^NSUInteger(id me, NSUInteger i) { return left; }));
        IMP stands = method_setImplementation(stand, imp_implementationWithBlock(^MGBackupStand(id me, NSUInteger i) { return left ? MGBackupStandSending : MGBackupStandSent; }));
        for (NSNumber *n in @[@7, @4, @0]) {
            left = n.unsignedIntegerValue;
            [NSNotificationCenter.defaultCenter postNotificationName:MGBackupMoved object:nil];
            Wait(0.6);
            CHECK(card.visible && CardWindow() == card);
            CHECK(!left || Says(card, n.stringValue));
        }
        method_setImplementation(sending, sends);
        method_setImplementation(stand, stands);
        [app.sidebar reload];
        Wait(0.3);
        CHECK(CardWindow() == card);
        app.sidebar.backups[0].run();
        UNTIL(!CardWindow());
    }

    // Changes on both sides, and a file that is gone here.
    NSString *there = [b.places[0].folder stringByAppendingPathComponent:@"Contracts/Notes.txt"];
    Save(there, @"one\nsomebody else\nthree\n");
    Save(P(docs, @"Lease 2026.txt"), @"a longer lease\n");
    CHECK([fm removeItemAtPath:P(docs, @"Offers/Garden.txt") error:nil]);
    [MGBackupWindow open:b app:app page:MGBackupPageCopy];
    UNTIL(w.list.count == 1 && !k.isLooking);
    CHECK([Lines(w) hasPrefix:@"Contracts/Lease 2026.txt"] && [Lines(w) containsString:@"changed"]);
    CHECK(PageShown(w, @"Changed There, 1") && PageShown(w, @"Deleted Here, 1"));
    w.page = MGBackupPageThere;
    CHECK(w.list.count == 1 && Says(w.window, @"Selected: 0 of 1") && !Seen(w.window, @"Replace with Mine").enabled);
    ChooseLine(w, @"Contracts/Notes.txt");
    ShotOf(w.window, @"backup-there");
    CheckFits(w.window.contentView, @"changed there");
    PressIn(w.window, @"Show Differences");
    UNTIL(SheetOf(w.window) || Says(NSApp.keyWindow, @"somebody else") || WindowTitled(@"Notes.txt"));
    for (NSWindow *d in NSApp.windows) if (d.visible && d != w.window && d != app.window && [d.title containsString:@"Notes.txt"]) [d close];
    if (w.window.attachedSheet) MGEndSheet(w.window.attachedSheet);
    [w.window makeKeyAndOrderFront:nil];
    Tick(w, 0);
    CHECK(Says(w.window, @"Selected: 1 of 1"));
    PressIn(w.window, @"Replace with Mine");
    UNTIL(!k.isCopying && !k.isLooking && [[NSString stringWithContentsOfFile:there encoding:NSUTF8StringEncoding error:nil] containsString:@"two"]);
    // What somebody else wrote is not lost.
    w.page = MGBackupPageVersions;
    CHECK(w.list.count == 2);
    UNTIL([Lines(w) containsString:@"files: 1"]);
    ShotOf(w.window, @"backup-versions");
    CHECK(!Seen(w.window, @"Free up"));   // nothing is old enough
    w.page = MGBackupPageDeleted;
    CHECK(w.list.count == 1 && Says(w.window, @"Selected: 0 of 1"));
    NSString *garden = [b.places[1].folder stringByAppendingPathComponent:@"Contracts/Offers/Garden.txt"];
    CHECK([fm fileExistsAtPath:garden]);
    Tick(w, 0);
    PressIn(w.window, @"Move to earlier versions: 1");
    UNTIL(!k.isCopying && !k.isLooking && ![fm fileExistsAtPath:garden]);
    w.page = MGBackupPageCopy;
    UNTIL(w.list.count == 1);
    PressIn(w.window, @"Copy files: 1");
    UNTIL(!k.isCopying && !k.isLooking && !w.list.count);

    // Bringing back.
    [app.left go:left];
    [app restoreBackup:b place:0 version:nil in:app.window];
    sheet = Sheet();
    CHECK(sheet && Says(sheet, @"Into a new folder"));
    UNTIL(Says(sheet, @"files: 3,"));
    Shot(@"backup-restore");
    CheckFits(sheet.contentView, @"restore");
    PressIn(sheet, @"Restore");
    __block NSString *back = nil;
    UNTIL((back = [[fm contentsOfDirectoryAtPath:left error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self BEGINSWITH 'Restored '"]].firstObject) && [fm fileExistsAtPath:P(P(left, back), @"Contracts/Lease 2026.txt")] && [fm fileExistsAtPath:P(P(left, back), @"Contracts/Notes.txt")]);
    [fm removeItemAtPath:P(left, back) error:nil];

    // A cloud that is away waits, and the others go on.
    NSString *hidden = P(home, @"away");
    CHECK([fm moveItemAtPath:one toPath:hidden error:nil]);
    Save(P(docs, @"New.txt"), @"new\n");
    __block BOOL went = NO;
    [k copyNow:^(BOOL y) { went = y; }];
    UNTIL(!k.isCopying && !k.isLooking && [fm fileExistsAtPath:[b.places[0].folder stringByAppendingPathComponent:@"Contracts/New.txt"]]);
    NSUInteger away = [[b.places valueForKey:@"root"] indexOfObject:one];
    CHECK(went && away != NSNotFound && [k standIn:away] == MGBackupStandWaits && ![fm fileExistsAtPath:one]);
    w.page = MGBackupPageCopy;
    // Nothing to copy that is seen: still not everything, as this cloud lacks it.
    Method files = class_getInstanceMethod(MGBackupWindow.class, NSSelectorFromString(@"filesOf:"));
    IMP real = method_setImplementation(files, imp_implementationWithBlock(^NSArray *(id me, NSInteger page) { return @[]; }));
    [w performSelectorOnMainThread:NSSelectorFromString(@"makeLines") withObject:nil waitUntilDone:YES];
    CHECK(!w.list.count && !Says(w.window, @"Everything is copied.") && Says(w.window, @"the copy waits."));
    method_setImplementation(files, real);
    w.page = MGBackupPageCloud + away;
    CHECK(Says(w.window, @"waits") || [w.pages.spoken(w.pages.selected) containsString:@"waits"]);
    ShotOf(w.window, @"backup-away");
    CHECK([fm moveItemAtPath:hidden toPath:one error:nil]);

    // The smallest window, and a dark theme.
    w.page = MGBackupPageCopy;
    Save(P(docs, @"A name that is rather long, as names of scanned documents often are.txt"), @"x\n");
    [w.window setContentSize:NSMakeSize(900, 560)];
    [k look:YES then:nil];
    UNTIL(!k.isLooking && w.list.count);
    CheckFits(w.window.contentView, @"small preview");
    ShotOf(w.window, @"backup-small");

    // Settings, with a password: the first copy is looked at again, and the old files stay.
    [app settingsOfBackup:b sources:nil in:app.window then:nil];
    sheet = Sheet();
    CHECK(sheet && Says(sheet, @"Never copy these files") && !((NSTextField *)Labelled(sheet.contentView, NSTextField.class, @"Name")).enabled);
    lock = Labelled(sheet.contentView, NSSwitch.class, @"Encrypt with a password (.mgenc)");
    [lock performClick:nil];
    CHECK(Says(sheet, @"A new copy begins next to the old one."));
    Wait(0.1);
    Shot(@"backup-settings");
    CheckFits(sheet.contentView, @"settings of a backup");
    ((NSTextField *)Labelled(sheet.contentView, NSTextField.class, @"Password")).stringValue = @"a b c";
    ((NSTextField *)Labelled(sheet.contentView, NSTextField.class, @"Again")).stringValue = @"a b c";
    NSString *old = b.places[0].folder;
    PressIn(sheet, @"Save");
    UNTIL(!Sheet() && b.isEncrypted);
    CHECK(!b.seen && ![b.places[0].folder isEqualToString:old] && [fm fileExistsAtPath:old]);
    [k look:YES then:nil];
    UNTIL(!k.isLooking && w.list.count > 3);
    PressIn(w.window, @"Copy files:");
    if (SheetOf(w.window) != w.window && Says(SheetOf(w.window), @"encrypted")) PressIn(SheetOf(w.window), @"Copy Them");
    UNTIL(!k.isCopying && !k.isLooking && [fm fileExistsAtPath:[b.places[0].folder stringByAppendingPathComponent:@"Contracts/Notes.txt.mgenc"]]);

    // Taken off the list; the copies stay.
    old = b.places[0].folder;
    [app forgetBackup:b in:app.window then:nil];
    CHECK(Says(Sheet(), @"The copies stay in the clouds."));
    PressIn(Sheet(), @"Remove");
    UNTIL(!MGBackup.all.count && !app.sidebar.backups.count);
    CHECK([fm fileExistsAtPath:old] && !w.window.visible);
    CloseSheet();
    method_setImplementation(ask, asked);
    for (NSString *f in @[docs, box, one, drive]) [fm removeItemAtPath:f error:nil];
}

/// Every window about backups in one language: no text is cut, in the smallest size.
static void TestBackupWords(NSString *code) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *cloud = P(NSHomeDirectory(), @"Library/CloudStorage"), *docs = P(left, @"Contracts");
    NSArray *folders = @[P(cloud, @"Dropbox"), P(cloud, @"OneDrive-Personal"), P(cloud, @"GoogleDrive-alex@example.com/My Drive")];
    for (NSString *f in folders) [fm createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    Method ask = class_getInstanceMethod(MGClouds.class, NSSelectorFromString(@"askQuota"));
    IMP asked = method_setImplementation(ask, imp_implementationWithBlock(^(id me) { }));
    [MGClouds.shared lookAfter:0];
    UNTIL(MGClouds.shared.shown.count >= 3);
    for (NSString *f in @[@"Lease 2026.txt", @"Offers/Kitchen.txt", @"Offers/Garden.txt", @"Notes.txt", @"New.txt"]) Save(P(docs, f), f);
    void (^look)(NSWindow *, NSString *) = ^(NSWindow *w, NSString *name) {
        [w layoutIfNeeded];
        CheckFits(w.contentView, [NSString stringWithFormat:@"%@, %@", code, name]);
        ShotOf(w, [NSString stringWithFormat:@"%@-%@", code, name]);
    };
    void (^lock)(void) = ^{ [(NSSwitch *)Labelled(Sheet().contentView, NSSwitch.class, L(@"Encrypt with a password (.mgenc)")) performClick:nil]; Wait(0.1); };
    [app settingsOfBackup:nil sources:@[docs] in:app.window then:nil];
    lock();
    look(Sheet(), @"backup new");
    [ButtonNamed(Sheet().contentView, L(@"Cancel")) performClick:nil];
    UNTIL(!Sheet());

    MGBackup *b = [MGBackup named:@"Contracts" sources:@[docs] clouds:MGClouds.shared.shown];
    b.seen = YES;
    [b save];
    MGBackupKeeper *k = [MGBackupKeeper of:b];
    __block BOOL done = NO;
    [k copy:nil goes:nil away:nil then:^(NSArray *r) { done = YES; }];
    UNTIL(done && !k.isCopying);
    Save([b.places[0].folder stringByAppendingPathComponent:@"Contracts/Notes.txt"], @"somebody else");
    Save([b.places[1].folder stringByAppendingPathComponent:@"Contracts/Lease 2026.txt"], @"and here too");
    [fm removeItemAtPath:P(docs, @"Offers/Garden.txt") error:nil];
    Save(P(docs, @"New.txt"), @"newer than the copy");
    Save(P(docs, @"Another.txt"), @"new");
    Save(P(docs, @"Thumbs.db"), @"-");
    Save([[[b.places[0].folder stringByAppendingPathComponent:b.earlier] stringByAppendingPathComponent:@"2026-01-02 03-04-05"] stringByAppendingPathComponent:@"Contracts/Old.txt"], @"old");
    MGBackupWindow *w = [MGBackupWindow open:b app:app page:MGBackupPageCopy];
    UNTIL(!k.isLooking && w.list.count >= 2);
    for (NSValue *size in @[@(NSMakeSize(900, 560)), @(NSMakeSize(1180, 700))]) {
        [w.window setContentSize:size.sizeValue];
        for (NSInteger page = 0; page <= MGBackupPageCloud; page++) {
            w.page = page;
            Wait(page == MGBackupPageVersions ? 0.2 : 0.02);
            if (w.list.count) { w.list.selected = w.list.count - 1; w.list.chosen(); }
            look(w.window, [NSString stringWithFormat:@"backup page %ld %.0f", (long)page, size.sizeValue.width]);
        }
    }
    [w.window performClose:nil];
    [app settingsOfBackup:b sources:nil in:app.window then:nil];
    lock();
    look(Sheet(), @"backup settings");
    [ButtonNamed(Sheet().contentView, L(@"Cancel")) performClick:nil];
    UNTIL(!Sheet());
    [app restoreBackup:b place:0 version:nil in:app.window];
    Wait(0.1);
    look(Sheet(), @"backup restore");
    [ButtonNamed(Sheet().contentView, L(@"Cancel")) performClick:nil];
    UNTIL(!Sheet());
    [app showBackupCard:b];
    Wait(0.2);
    if (CardWindow()) { look(CardWindow(), @"backup card"); [app showBackupCard:b]; }
    [b forget];
    [MGBackupKeeper refresh];
    method_setImplementation(ask, asked);
    for (NSString *f in [folders arrayByAddingObject:docs]) [fm removeItemAtPath:f error:nil];
    [MGClouds.shared lookAfter:0];
}
