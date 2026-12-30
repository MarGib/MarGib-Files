// The pictures of the handbook that Pictures.inc does not take. One run is one language: `./build.sh manual-pictures`. Part of UITests.m.

static NSString *manualCode;
static NSString *Named(NSString *name) { return [NSString stringWithFormat:@"macos-%@%@", name, [manualCode isEqualToString:@"en"] ? @" (en)" : @""]; }
static void Page(NSString *name) { Shot(Named(name)); }
/// A small window in front of the program, as the user sees both.
static void PageOver(NSWindow *w, NSString *name) {
    Wait(1.2);
    NSBitmapImageRep *below = PictureOf(app.window), *above = PictureOf(w);
    const CGFloat scale = below.pixelsWide / app.window.frame.size.width;
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:below];
    CGContextRef c = NSGraphicsContext.currentContext.CGContext;
    CGContextSetShadowWithColor(c, CGSizeMake(0, -8 * scale), 24 * scale, [NSColor colorWithWhite:0 alpha:0.35].CGColor);
    const NSRect f = w.frame, main = app.window.frame;
    CGContextDrawImage(c, CGRectMake((f.origin.x - main.origin.x) * scale, (f.origin.y - main.origin.y) * scale, f.size.width * scale, f.size.height * scale), above.CGImage);
    [NSGraphicsContext restoreGraphicsState];
    [[below representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(NSProcessInfo.processInfo.environment[@"MG_SHOTS"], [Named(name) stringByAppendingString:@".png"]) atomically:YES];
}
static void PageOf(NSWindow *w, NSString *name) { [w displayIfNeeded]; ShotOf(w, Named(name)); }
static void BothHome(void) {
    [app.left go:left]; [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right] && Shows(app.left, @"Notes.md") && Shows(app.right, @"Notes.md"));
    [app.left focusList];
}
static BOOL Wanted(NSString *group) {
    NSString *only = NSProcessInfo.processInfo.environment[@"MG_MANUAL_ONLY"];
    return !only.length || [[only componentsSeparatedByString:@","] containsObject:group];
}
/// Gives a photo a camera and a place in the middle of a lake. The camera does not exist.
static void Placed(NSString *path) {
    NSDictionary *old = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    CGImageSourceRef from = CGImageSourceCreateWithData((__bridge CFDataRef)[NSData dataWithContentsOfFile:path], NULL);
    CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImageFromSource(to, from, 0, (__bridge CFDictionaryRef)@{
        (id)kCGImagePropertyGPSDictionary: @{ (id)kCGImagePropertyGPSLatitude: @46.45, (id)kCGImagePropertyGPSLatitudeRef: @"N", (id)kCGImagePropertyGPSLongitude: @6.6, (id)kCGImagePropertyGPSLongitudeRef: @"E" },
        (id)kCGImagePropertyTIFFDictionary: @{ (id)kCGImagePropertyTIFFMake: @"Example", (id)kCGImagePropertyTIFFModel: @"Example Camera 5" },
        (id)kCGImagePropertyExifDictionary: @{ (id)kCGImagePropertyExifDateTimeOriginal: @"2026:06:12 08:24:31", (id)kCGImagePropertyExifFNumber: @8, (id)kCGImagePropertyExifExposureTime: @0.004,
                                               (id)kCGImagePropertyExifISOSpeedRatings: @[@100], (id)kCGImagePropertyExifFocalLength: @35, (id)kCGImagePropertyExifLensModel: @"35 mm f/2" } });
    CHECK(CGImageDestinationFinalize(to));
    CFRelease(to); CFRelease(from);
    [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: old.fileModificationDate } ofItemAtPath:path error:nil];
}

static void ManualLook(void) {
    NSString *trip = P(left, @"Trip"), *lake = [manualCode isEqualToString:@"pl"] ? @"Jezioro 01" : @"Lake 01";
    for (NSString *n in @[@"DSC_1043.jpg", @"DSC_1041.jpg"]) Placed(P(trip, n));
    [app.left go:trip]; [app.right go:P(right, @"Trip")];
    UNTIL(Shows(app.left, @"DSC_1043.jpg") && Shows(app.right, @"DSC_1041.jpg"));
    [app.left sortBy:MGSortName];
    if (![app.left.items[1]->name isEqualToString:@"DSC_1041.jpg"]) [app.left sortBy:MGSortName];
    Select(app.left, @[@"DSC_1043.jpg"]);
    Send(@"view:");
    UNTIL(Looks(@"DSC_1043.jpg"));
    MGLook *look = MGLook.current;
    [look.window setContentSize:NSMakeSize(1160, 680)];
    if (look.side.hidden) LookKey('l', 0);
    UNTIL([look.side pictureOf:P(trip, @"DSC_1045.jpg")] != NULL);
    PageOf(look.window, @"170-sort-photos");
    LookKey('i', NSEventModifierFlagCommand);
    UNTIL(look.side.showsDetails);
    Wait(0.5);
    for (int i = 0; i < 20 && ButtonNamed(look.side, L(@"Show|place")); i++) { [ButtonNamed(look.side, L(@"Show|place")) performClick:nil]; Wait(0.3); }
    CHECK(!ButtonNamed(look.side, L(@"Show|place")));
    PageOf(look.window, @"172-sort-details");
    look.side.showsDetails = NO;
    [look goTo:0];
    UNTIL(Looks(@"DSC_1041.jpg"));
    LookKey(NSF2FunctionKey, 0);
    UNTIL(InName());
    Write(lake);
    int number = 2;
    for (NSString *next in @[@"DSC_1042.jpg", @"DSC_1043.jpg"]) {
        Do(@selector(insertTab:));
        UNTIL(Looks(next) && InName());
        Wait(0.3);
        Write([lake stringByReplacingOccurrencesOfString:@"01" withString:[NSString stringWithFormat:@"%02d", number++]]);   // as after a click on the suggestion
    }
    PageOf(look.window, @"171-sort-rename");
    Do(@selector(cancelOperation:));
    Wait(0.3);
    CloseLook();
    for (int i = 0; i < 2; i++) { Send(@"undo:"); Wait(0.6); }
    UNTIL(Shows(app.left, @"DSC_1041.jpg") && Shows(app.left, @"DSC_1042.jpg"));
    [app.left sortBy:MGSortModified];
    BothHome();
}

static void ManualPanels(void) {
    NSString *scans = P(home, @"Documents/Scans");
    for (NSString *n in @[@"2026-01-14 Rental agreement for the cabin at the lake, signed copy.pdf", @"2026-02-03 Insurance of the car, all pages with the attachments.pdf", @"2026-02-20 Invoice for the new roof, second part of the payment.pdf",
                          @"2026-03-11 Certificate of the language course, level B2, English.pdf", @"2026-04-02 Letter from the school about the trip to the mountains.pdf", @"2026-05-19 Warranty of the washing machine and the receipt.pdf"]) Save(P(scans, n), n);
    int day = 0;
    for (NSString *n in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:scans error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        truncate(P(scans, n).fileSystemRepresentation, 410000 + 377000 * (day * 5 % 7));
        [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1768380000 + 25.3 * 86400 * day++] } ofItemAtPath:P(scans, n) error:nil];
    }
    [app.left go:scans];
    UNTIL(app.left.items.count > 5);
    Wait(4);   // the message about a backup leaves
    [app.left focusList];
    Send(@"toggleFold:");
    UNTIL(app.foldedPanel == app.right);
    Wait(0.8);
    Page(@"173-folded-panel");
    Send(@"toggleFold:");
    UNTIL(!app.foldedPanel);
    BothHome();

    // Go to a folder, and where one has been lately.
    [MGRecent.shared clear];
    NSTimeInterval now = time(NULL);
    NSArray *been = @[P(right, @"Trip"), P(home, @"Pictures/Mountain trip 2025"), scans, P(left, @"Music"), P(home, @"Pictures/Family"), P(home, @"Documents/Invoices"), P(left, @"Website"), P(home, @"Downloads")];
    [been enumerateObjectsUsingBlock:^(NSString *f, NSUInteger i, BOOL *stop) {
        [NSFileManager.defaultManager createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSUInteger n = 0; n < been.count - i; n++) [MGRecent.shared visit:f at:now - 3000 * (i + 1)];
    }];
    [app placesChanged];
    Send(@"goTo:");
    UNTIL(MGGoToWindow.current != nil);
    GoType(@"trip");
    PageOver((NSWindow *)MGGoToWindow.current, @"175-goto");
    GoKey(0x1b, 0);
    Send(@"recentFolders:");
    UNTIL(MGGoToWindow.current != nil);
    PageOver((NSWindow *)MGGoToWindow.current, @"176-recent-folders");
    GoKey(0x1b, 0);
}

static void ManualCopies(void) {
    [app.left go:P(left, @"Trip")];
    UNTIL(Shows(app.left, @"DSC_1048.jpg"));
    [app.left selectMatching:^BOOL(MGItem *it) { return YES; }];
    Send(@"copyTo:");
    UNTIL(Sheet() != nil);
    FillIn(SheetPart(NSTextField.class, L(@"Where to")), P(right, @"Trip"));
    FillIn(SheetPart(NSTextField.class, L(@"New name (optional)")), [manualCode isEqualToString:@"pl"] ? @"Lato [C]" : @"Summer [C]");
    FillIn(SheetPart(NSComboBox.class, L(@"Only files")), @"*.jpg");
    UNTIL(ButtonNamed(Sheet().contentView, L(@"Copy")).enabled);
    Wait(0.5);
    Page(@"177-copy-to");
    CloseSheet();
    BothHome();
    // Four files that exist: two older there, two newer.
    NSArray *names = @[@"Budget.xlsx", @"Contract.docx", @"Notes.md", @"Report 2026.pdf"];
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *made = [NSMutableArray array];
    [names enumerateObjectsUsingBlock:^(NSString *n, NSUInteger i, BOOL *stop) {
        NSString *there = P(right, n);
        if (![fm fileExistsAtPath:there]) [made addObject:there];
        NSDate *mine = [fm attributesOfItemAtPath:P(left, n) error:nil].fileModificationDate;
        [[NSMutableData dataWithLength:180000 + 70000 * i] writeToFile:there atomically:NO];
        [fm setAttributes:@{ NSFileModificationDate: [mine dateByAddingTimeInterval:i % 2 ? 86400 * 2 + 5000 : -86400 * 9 - 4000] } ofItemAtPath:there error:nil];
    }];
    [app.right reload];
    UNTIL(Shows(app.right, @"Contract.docx") && Shows(app.right, @"Report 2026.pdf"));
    Select(app.left, names);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    Press(L(@"Decide one by one"));
    [SheetGrid().table selectRowIndexes:[NSIndexSet indexSetWithIndex:3] byExtendingSelection:NO];
    WindowKey(Sheet(), ' ', 0);
    Page(@"178-conflict-one-by-one");
    CloseSheet();
    for (NSString *f in made) [fm removeItemAtPath:f error:nil];
    [app.right reload];
}

static void ManualShare(void) {
    MGShareDesk.path = P(home, @"Pictures/To Send");
    MGSharing.open = ^(NSString *how, NSURL *target, NSArray<NSURL *> *files) { };
    MGSharing.programFor = ^NSURL *(NSString *scheme) { return [scheme isEqualToString:@"https"] ? [NSURL fileURLWithPath:@"/Applications/Web.app"] : nil; };
    Placed(P(left, @"Trip/DSC_1043.jpg"));
    [app.left go:P(left, @"Trip")];
    UNTIL(Shows(app.left, @"DSC_1043.jpg"));
    Select(app.left, @[@"DSC_1043.jpg"]);
    Send(@"shareFiles:");
    UNTIL(MGSharing.current.popover.shown);
    Wait(1.5);
    PageOver(MGSharing.current.popover.contentViewController.view.window, @"180-share");
    [Tile(@"Facebook") performClick:nil];
    UNTIL(MGShareCard.shown != nil);
    Wait(1);
    PageOf(MGShareCard.shown, @"181-share-paste");
    [MGShareCard close];
    Send(@"shareFiles:");
    [Tile(L(@"More Places…")) performClick:nil];
    UNTIL(Sheet() != nil);
    NSWindow *sheet = Sheet();
    NSMutableArray<MGGitList *> *lists = [NSMutableArray array];
    Find(sheet.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:MGGitList.class]) [lists addObject:(MGGitList *)v]; return NO; });
    lists[0].ticked([NSIndexSet indexSetWithIndex:lists[0].count - 1]);   // room for an own one
    [ButtonNamed(sheet.contentView, L(@"Add Your Own…")) performClick:nil];
    UNTIL(sheet.attachedSheet != nil);
    NSMutableArray<NSTextField *> *fields = [NSMutableArray array];
    Find(sheet.attachedSheet.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable) [fields addObject:(NSTextField *)v]; return NO; });
    fields[0].stringValue = [manualCode isEqualToString:@"pl"] ? @"Nasz album" : @"Our album"; fields[1].stringValue = @"https://album.example.com";
    [ButtonNamed(sheet.attachedSheet.contentView, L(@"Add")) performClick:nil];
    UNTIL(!sheet.attachedSheet);
    PageOf(sheet, @"182-share-places");
    Press(L(@"Done"));
    UNTIL(!Sheet());
    [MGSharing.current leave];
    BothHome();
}

static void ManualArchives(void) {
    NSString *zip = P(left, @"release.zip"), *room = P(home, @"Library/pack");
    NSDate *date = [NSFileManager.defaultManager attributesOfItemAtPath:zip error:nil].fileModificationDate;
    Save(P(room, @"README.txt"), @"Mountain trips\n");
    Save(P(room, @"index.html"), @"<h1>Mountain trips</h1>\n");
    Save(P(room, @"css/style.css"), @"body { margin: 0 }\n");
    Save(P(room, @"js/map.js"), @"export const zoom = 9;\n");
    [NSFileManager.defaultManager createDirectoryAtPath:P(room, @"images") withIntermediateDirectories:YES attributes:nil error:nil];
    [NSFileManager.defaultManager copyItemAtPath:P(left, @"Mountains.jpg") toPath:P(room, @"images/Mountains.jpg") error:nil];
    [NSFileManager.defaultManager copyItemAtPath:P(left, @"Report 2026.pdf") toPath:P(room, @"Guide.pdf") error:nil];
    [NSFileManager.defaultManager removeItemAtPath:zip error:nil];
    Zip(room, @[@"-qr", zip, @"."]);
    [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: date } ofItemAtPath:zip error:nil];
    [app.left reload];
    Wait(0.5);
    [app.left go:In(zip, nil)];
    UNTIL(Shows(app.left, @"Guide.pdf"));
    [app.left focusList];
    Select(app.left, @[@"Guide.pdf"]);
    Page(@"183-archive-panel");
    PageOver(OpenCard().window, @"184-archive-menu");
    [app closeCard];
    BothHome();
    Select(app.left, @[@"Trip", @"Notes.md"]);
    Send(@"pack:");
    UNTIL(Sheet() != nil);
    NSSegmentedControl *format = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSegmentedControl.class] && ((NSSegmentedControl *)v).segmentCount == 5; });
    format.selectedSegment = 1;
    [format sendAction:format.action to:format.target];
    [ButtonNamed(Sheet().contentView, L(@"Password and speed")) performClick:nil];
    Wait(0.3);
    Find(Sheet().contentView, ^BOOL(NSView *v) {
        if ([v isKindOfClass:NSSecureTextField.class] && !v.hiddenOrHasHiddenAncestor) { ((NSTextField *)v).stringValue = @"example"; [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:v]; }
        return NO;
    });
    Page(@"185-pack");
    CloseSheet();
}

static void ManualBackups(void) {
    Room(0);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *clouds = P(home, @"Library/CloudStorage"), *drive = P(clouds, @"GoogleDrive-alex@example.com"), *box = P(clouds, @"Dropbox"), *mega = P(home, @"MEGA"), *pcloud = P(home, @"pCloud Drive");
    for (NSString *f in @[P(drive, @"My Drive"), box, mega, pcloud]) [fm createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    [NSUserDefaults.standardUserDefaults setObject:@[@{ @"service": @"pCloud", @"path": pcloud }] forKey:@"clouds"];
    [MGClouds.shared lookAfter:0];
    UNTIL(MGClouds.shared.shown.count >= 4);
    [app placesChanged];
    Wait(0.5);
    Page(@"140-clouds-sidebar");
    if (MGClouds.shared.shown.count < 4) return;
    Select(app.left, @[@"Trip", @"Website"]);
    Send(@"backup:");
    NSWindow *sheet = Sheet();
    CHECK(sheet != nil);
    for (MGCloud *c in MGClouds.shared.shown) if ([@[drive, box] containsObject:c.path]) [Box(sheet, c.title) performClick:nil];
    ((NSTextField *)Labelled(sheet.contentView, NSTextField.class, L(@"Name"))).stringValue = [manualCode isEqualToString:@"pl"] ? @"Wycieczki" : @"Trips";
    Wait(0.8);
    Page(@"141-backup-new");
    PressIn(sheet, L(@"Save and Show Preview"));
    UNTIL(!Sheet() && MGBackup.all.count == 1);
    MGBackup *b = MGBackup.all.firstObject;
    MGBackupKeeper *k = [MGBackupKeeper of:b];
    MGBackupWindow *w = [MGBackupWindow open:b app:app page:MGBackupPageCopy];
    [w.window setContentSize:NSMakeSize(1100, 640)];
    UNTIL(w.list.count >= 9 && !k.isLooking);
    PageOf(w.window, @"142-backup-preview");
    PressIn(w.window, [NSString stringWithFormat:L(@"Copy files: %@"), @(w.list.count)]);
    UNTIL(!k.isCopying && b.last && !k.isLooking);
    // The programs of the clouds answer for themselves; here one has sent everything and the other has not.
    Method stand = class_getInstanceMethod(MGBackupKeeper.class, @selector(standIn:)), sending = class_getInstanceMethod(MGBackupKeeper.class, NSSelectorFromString(@"sendingIn:"));
    IMP stands = method_setImplementation(stand, imp_implementationWithBlock(^MGBackupStand(id me, NSUInteger i) { return i ? MGBackupStandSending : MGBackupStandSent; }));
    IMP sends = method_setImplementation(sending, imp_implementationWithBlock(^NSUInteger(id me, NSUInteger i) { return i ? 3 : 0; }));
    [app placesChanged];
    [w.window orderOut:nil];
    UNTIL(app.sidebar.backups.count == 1);
    app.sidebar.backups[0].run();
    UNTIL(CardWindow() != nil);
    Wait(4);   // the message about the end of copying leaves, the card stays
    PageOver(CardWindow(), @"143-backup-state");
    app.sidebar.backups[0].run();
    Wait(0.4);
    method_setImplementation(stand, stands);
    method_setImplementation(sending, sends);
    // An earlier version, by changing a file.
    Save(P(left, @"Website/index.html"), @"<h1>Hello again</h1>\n");
    for (NSString *n in @[@"DSC_1042.jpg", @"DSC_1045.jpg", @"DSC_1047.jpg"]) Placed(P(P(left, @"Trip"), n));
    [k copyNow:nil];
    UNTIL(!k.isCopying && !k.isLooking && [[MGBackupRun versionsIn:b.places[0] of:b] count]);
    [app.left focusList];
    [app restoreBackup:b place:0 version:[MGBackupRun versionsIn:b.places[0] of:b].firstObject in:app.window];
    UNTIL(Sheet() && SheetGrid().rows.count);
    Find(Sheet().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:MGPathLabel.class]) ((MGPathLabel *)v).path = P(left, @"Restored"); return NO; });
    Page(@"144-backup-restore");
    CloseSheet();
    [app forgetBackup:b in:app.window then:nil];
    PressIn(Sheet(), L(@"Remove"));
    UNTIL(!MGBackup.all.count);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"clouds"];
    for (NSString *f in @[drive, box, mega, pcloud]) [fm removeItemAtPath:f error:nil];
    [MGClouds.shared lookAfter:0];
}

static void ManualWebsite(void) {
    NSString *port = NSProcessInfo.processInfo.environment[@"MG_FTP_PORT"];
    if (!port.length) { puts("skipped: no FTP server"); return; }
    MGSite *site = [MGSite new];
    site.name = @"Hosting"; site.protocol = @"FTP"; site.host = @"127.0.0.1"; site.port = port.integerValue; site.user = @"user"; site.password = @"p\"a\\ss";
    MGServer *server = [MGServer of:site];
    MGServerSpace *space = [MGServerSpace of:server];
    NSString *here = P(left, @"Website"), *there = [space.key stringByAppendingString:@"/www"];
    NSString *(^index)(NSString *, NSString *) = ^(NSString *title, NSString *more) {
        return [NSString stringWithFormat:@"<!DOCTYPE html>\n<html lang=\"en\">\n  <head><title>Mountain trips</title></head>\n  <body>\n    <h1>%@</h1>\n    <p>Six trips for a weekend.</p>\n%@    <a href=\"trips.html\">See all trips</a>\n  </body>\n</html>\n", title, more];
    };
    NSDictionary *files = @{ @"index.html": index(@"Trips", @""), @"about.html": @"<h1>About us</h1>\n<p>Two people and a map.</p>\n", @"trips.html": @"<h1>All trips</h1>\n<ul>\n  <li>The lake</li>\n  <li>The ridge</li>\n</ul>\n",
                             @"style.css": @"body { font: 16px system-ui; }\nh1 { color: navy; }\n", @"contact.html": @"<h1>Contact</h1>\n<p>hello@example.com</p>\n" };
    [app.right go:space.key];
    UNTIL(app.right.place.server == space && server.isConnected);
    [server makeFolder:@"/www" error:nil];
    for (NSString *n in files) { Save(P(here, n), files[n]); Elsewhere(port, [@"www/" stringByAppendingString:n], files[n]); }
    [app.left go:here]; [app.right go:there];
    UNTIL([app.left.path isEqualToString:here] && Shows(app.left, @"trips.html") && [app.right.path isEqualToString:there] && Shows(app.right, @"trips.html"));
    [app.left focusList];
    site.protocol = @"SFTP";   // the window warns about FTP, which nobody should use
    site.host = @"example.com"; site.user = @"alex"; site.port = 22;
    Send(@"saveAsWebsite:");
    NSWindow *sheet = Sheet();
    ((NSTextField *)Labelled(sheet.contentView, NSTextField.class, L(@"Name"))).stringValue = @"Mountain trips";
    ((NSTextField *)Labelled(sheet.contentView, NSTextField.class, L(@"Address for visitors, for “Open Website”"))).stringValue = @"https://www.example.com";
    Page(@"150-website-save");
    site.protocol = @"FTP";
    site.host = @"127.0.0.1"; site.user = @"user"; site.port = port.integerValue;
    PressIn(sheet, L(@"Save and Compare"));
    UNTIL(!Sheet() && app.website);
    MGWebKeeper *k = app.website;
    MGWebWindow *w = nil;
    for (NSWindow *each in NSApp.windows) if (each.visible && [each.windowController isKindOfClass:MGWebWindow.class]) w = each.windowController;
    CHECK(w != nil);
    [w.window setContentSize:NSMakeSize(1160, 640)];
    UNTIL(k.compared && !k.isComparing);
    // Three times something was sent.
    void (^send)(NSArray<NSArray *> *) = ^(NSArray<NSArray *> *changes) {
        for (NSArray *c in changes) Save(P(here, c[0]), c[1]);
        [k refresh];
        UNTIL(!k.isComparing && w.list.count == changes.count);
        if (w.chosen.count < changes.count) w.list.ticked([NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, w.list.count)]);
        WindowKey(w.window, '\r', NSEventModifierFlagCommand);
        UNTIL(!w.list.count && !app.queue.busy && !k.isComparing);
    };
    send(@[@[@"style.css", @"body { font: 17px system-ui; }\nh1 { color: teal; }\n"]]);
    send(@[@[@"about.html", @"<h1>About us</h1>\n<p>Two people, a dog and a map.</p>\n"], @[@"contact.html", @"<h1>Contact</h1>\n<p>hello@example.com</p>\n<p>We answer within a day.</p>\n"]]);
    send(@[@[@"index.html", index(@"Mountain trips", @"")]]);
    w.page = MGWebPageHistory;
    w.list.selected = 1; w.list.chosen();
    UNTIL(w.diff.added > 0);
    [[w valueForKey:@"pill"] setValue:@"example.com" forKey:@"lead"];
    [(NSView *)[w valueForKey:@"pill"] invalidateIntrinsicContentSize];
    ((NSView *)[w valueForKey:@"pill"]).superview.needsLayout = YES;
    [[w valueForKey:@"pill"] setNeedsDisplay:YES];
    PageOf(w.window, @"152-website-history");
    // Three to send, and one that was changed in both places.
    Save(P(here, @"index.html"), index(@"Mountain trips", @"    <p>New: the lake at dawn.</p>\n"));
    Save(P(here, @"style.css"), @"body { font: 17px system-ui; }\nh1 { color: teal; }\np { max-width: 40em; }\n");
    Save(P(here, @"about.html"), @"<h1>About us</h1>\n<p>Two people, a dog and three maps.</p>\n");
    Save(P(here, @"trips.html"), @"<h1>All trips</h1>\n<ul>\n  <li>The lake</li>\n  <li>The ridge</li>\n  <li>The valley</li>\n</ul>\n");
    Elsewhere(port, @"www/trips.html", @"<h1>All trips</h1>\n<ul>\n  <li>The lake at dawn</li>\n  <li>The ridge</li>\n</ul>\n");
    WindowKey(w.window, 'r', NSEventModifierFlagCommand);
    w.page = MGWebPageSend;
    UNTIL(!k.isComparing && k.odd == 1 && w.list.count == 3);
    ChooseRow(w, @"index.html");
    UNTIL(w.diff.added > 0);
    [[w valueForKey:@"pill"] setValue:@"example.com" forKey:@"lead"];
    [(NSView *)[w valueForKey:@"pill"] invalidateIntrinsicContentSize];
    ((NSView *)[w valueForKey:@"pill"]).superview.needsLayout = YES;
    [[w valueForKey:@"pill"] setNeedsDisplay:YES];
    PageOf(w.window, @"151-website-compare");
    [w.window performClose:nil];
    [k.web forget];
    [server disconnect];
    [app leaveServer:space.key];
    BothHome();
}

static void ManualProgram(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:YES forKey:@"updateFromGitHub"];
    Send(@"settings:");
    UNTIL(Settings() != nil);
    NSButton *box = Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:L(@"Author’s server")]; });
    [box scrollRectToVisible:NSInsetRect(box.bounds, 0, -160)];
    PageOf(Settings(), @"160-update-places");
    CloseSettings();
    MGUpdateOffer *(^offer)(NSString *, NSString *) = ^(NSString *name, NSString *version) {
        MGUpdateOffer *o = [MGUpdateOffer new];
        MGUpdatePlace *p = [MGUpdatePlace own:@"/nowhere"];
        MGRelease *r = [MGRelease new];
        [p setValue:name forKey:@"name"]; [r setValue:version forKey:@"version"];
        [o setValue:p forKey:@"place"]; [o setValue:@YES forKey:@"answered"]; [o setValue:r forKey:@"newest"];
        return o;
    };
    Method many = class_getInstanceMethod(MGUpdate.class, @selector(checkEach:then:));
    IMP manys = method_setImplementation(many, imp_implementationWithBlock(^(id me, void (^each)(NSArray *), id then) { each(@[offer(L(@"Author’s server"), @"3.7.0"), offer(@"GitHub", @"3.6.1")]); }));
    Send(@"checkForUpdates:");
    UNTIL(Sheet() != nil);
    Page(@"161-update-choose");
    CloseSheet();
    method_setImplementation(many, manys);
    [d removeObjectForKey:@"updateFromGitHub"];

    // The lower end of the sidebar.
    NSView *version = Find(app.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title hasPrefix:@"MarGib Files "]; });
    CHECK(version && !version.hidden);
    Wait(0.6);
    NSBitmapImageRep *all = PictureOf(app.window);
    const double scale = all.pixelsWide / app.window.frame.size.width;
    CGImageRef part = CGImageCreateWithImageInRect(all.CGImage, CGRectMake(0, all.pixelsHigh - 260 * scale, 420 * scale, 260 * scale));
    [[[[NSBitmapImageRep alloc] initWithCGImage:part] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(NSProcessInfo.processInfo.environment[@"MG_SHOTS"], [Named(@"162-version") stringByAppendingString:@".png"]) atomically:YES];
    CGImageRelease(part);

    MGLog.folder = P(home, @"Library/Logs/MarGib Files");
    [MGLog start];
    [MGLog lookBack:nil];
    [MGLog error:MGPosixError(EACCES, P(left, @"Contract.docx")) area:@"copy" path:nil to:right];
    [MGLog error:[NSError errorWithDomain:NSURLErrorDomain code:-1001 userInfo:@{ NSLocalizedDescriptionKey: @"The request timed out." }] area:@"server" path:@"sftp://alex@files.example.com/www/index.html" to:nil];
    Send(@"problemLog:");
    NSWindow *w = WindowTitled(L(@"Problem Log"));
    UNTIL([LogShown(w) containsString:@"index.html"]);
    [Box(w, L(@"Hide names")) performClick:nil];
    UNTIL(![LogShown(w) containsString:@"index.html"]);
    PageOf(w, @"163-problem-log");
    [w close];
    [MGLog end];
    [MGLog remove];

    // Bringing folders and servers over from another program.
    NSString *ini = P(home, @"Documents/wincmd.ini");
    Save(ini, @"[DirMenu]\nmenu1=Projects\ncmd1=cd D:\\Projects\nmenu2=Photos\ncmd2=cd D:\\Photos\nmenu3=Backup\ncmd3=cd E:\\Backup\n");
    Save(P(home, @"Documents/wcx_ftp.ini"), @"[connections]\n1=Company website\n[Company website]\nhost=ftp.example.com\nusername=alex\n");
    [app bringFrom:ini];
    UNTIL(Sheet() && ButtonNamed(Sheet().contentView, L(@"Bring Over")).enabled);
    Page(@"174-commander");
    CloseSheet();
}

static void ManualExtra(void) {
    MGDemoPhone *phone = [MGDemoPhone new];
    [phone fill];
    static const double sizes[] = { 3.82, 2.94, 2.37, 1.96, 1.71, 1.48, 1.33, 1.21, 1.08 };
    for (int i = 0; i < 9; i++) [phone->list addObject:[MGPhoto path:[NSString stringWithFormat:@"DCIM/Camera/202606%02d_1%d2408.mp4", 3 + i * 2, i % 9] size:(int64_t)(sizes[i] * (1LL << 30)) date:1780500000 + i * 172800]];
    [app photosFrom:phone];
    ShowRoom(300LL << 30);
    MGPhoneWindow *w = PhoneWindow().windowController;
    NSSegmentedControl *view = Labelled(w.window.contentView, NSSegmentedControl.class, L(@"View"));
    view.selectedSegment = 1;
    [view sendAction:view.action to:view.target];
    MGPhotoTable *table = [w valueForKey:@"table"];
    NSTableView *list = table.table;
    for (int i = 0; i < 2 && table.chosen.count; i++) [list selectAll:nil];   // none is chosen now
    [ButtonNamed(table, L(@"Videos")) performClick:nil];
    NSPopUpButton *size = Labelled(table, NSPopUpButton.class, L(@"Size"));
    for (NSMenuItem *i in size.itemArray) if ([i.representedObject longLongValue] == 1LL << 30) [size selectItem:i];
    [size sendAction:size.action to:size.target];
    CHECK(list.numberOfRows == 9);
    [list deselectAll:nil];
    if (table.chosen.count) printf("still chosen: %lu\n", table.chosen.count);
    for (int i = 0; i < 5; i++) [(NSButton *)[list viewAtColumn:0 row:i makeIfNecessary:YES] performClick:nil];
    PageOf(w.window, @"127-phone-table");
    [w.window performClose:nil];

    NSString *shop = P(home, @"Sites/shop");
    [NSFileManager.defaultManager createDirectoryAtPath:shop.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    MakeHistory(shop.stringByDeletingLastPathComponent);
    Put(shop, @"index.html", @"<!DOCTYPE html>\n<html lang=\"en\">\n  <head><title>Shop of Alex</title></head>\n  <body>\n    <h1>Shop of Alex</h1>\n    <p>Open every day from 9 to 17</p>\n    <a href=\"contact.html\">Contact</a>\n  </body>\n</html>\n");
    GitIn(shop, @"commit -qam Navigation");
    Put(shop, @"index.html", @"<!DOCTYPE html>\n<html lang=\"en\">\n  <head><title>Shop of Alex</title></head>\n  <body>\n    <h1>The little shop of Alex</h1>\n    <p>Open every day from 8 to 18</p>\n    <a href=\"map.html\">How to find us</a>\n    <a href=\"contact.html\">Contact</a>\n  </body>\n</html>\n");
    MGGitRepo *repo = [MGGitRepo with:[MGGitLook at:shop]];
    [repo refresh:nil];
    UNTIL(repo.status);
    [MGGitCompare open:repo from:MGGitVersion.last to:MGGitVersion.disk paths:nil file:@"index.html"];
    UNTIL(MGGitCompare.current.diff.added > 0);
    MGGitCompare.current.diff.sideBySide = YES;
    [MGGitCompare.current.window setContentSize:NSMakeSize(1160, 520)];
    PageOf(MGGitCompare.current.window, @"33-git-compare");
    [MGGitCompare.current.window close];
}

static void TakeManualPictures(NSString *code) {
    manualCode = code;
    MGLanguage.current = code;
    LookLikeDemo();
    LookActive();
    [app.window setFrame:NSMakeRect(80, 80, 1280, 760) display:YES];
    [NSUserDefaults.standardUserDefaults setObject:@"each" forKey:@"toolbarColor"];
    [NSUserDefaults.standardUserDefaults setObject:@[P(left, @"Trip"), P(left, @"Website")] forKey:@"bookmarks"];
    Look(@"Light");
    Select(app.left, @[@"Report 2026.pdf"]);
    if (Wanted(@"program")) ManualProgram();
    if (Wanted(@"backups")) ManualBackups();
    if (Wanted(@"panels")) ManualPanels();
    if (Wanted(@"copies")) ManualCopies();
    if (Wanted(@"share")) ManualShare();
    if (Wanted(@"archives")) ManualArchives();
    if (Wanted(@"website")) ManualWebsite();
    if (Wanted(@"extra")) ManualExtra();
    if (Wanted(@"look")) ManualLook();   // last: it gives files other names
}
