// The pictures of the window for books, with the names and the size that all systems share: 2560 × 1520 pixels, a folder for each language. The books come from MG_BOOKS, with a
// folder for Polish and one for the other languages. Part of UITests.m; `./build.sh reader-pictures BOOKS [languages]` runs it.

/// Opens a book as a person does, at a page of its own.
static void ReaderOpen(NSString *name, BOOL book, NSUInteger page) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:book forKey:@"bookView"];
    NSString *path = P(app.left.path, name);
    Select(app.left, @[name]);
    Send(@"quickLook:");
    UNTIL(Reads(path));
    PageWindow(MGRead.current.window);
    Wait(0.6);
    if (MGRead.current.doc.isLocked) return;
    UNTIL(MGRead.current.doc.plan && !MGRead.current.doc.plan->isPart);
    [MGRead.current performSelector:@selector(numberTyped:) withObject:({ NSTextField *f = [NSTextField new]; f.integerValue = (NSInteger)page; f; })];
    Wait(0.8);
}
static void ReaderClose(void) { [MGRead.current.window performClose:nil]; UNTIL(!MGRead.current.window.visible); Wait(0.3); }

/// A part of a page, from the spine or the left edge and from the top, in the window.
static NSEvent *ReaderMouse(NSEventType type, double x, double y) {
    NSView *v = MGRead.current.pages;
    NSPoint at = [v convertPoint:NSMakePoint(NSWidth(v.bounds) * x, v.isFlipped ? NSHeight(v.bounds) * y : NSHeight(v.bounds) * (1 - y)) toView:nil];
    return [NSEvent mouseEventWithType:type location:at modifierFlags:0 timestamp:0 windowNumber:v.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
}

static void ReaderPage(NSUInteger page) {
    [MGRead.current performSelector:@selector(numberTyped:) withObject:({ NSTextField *f = [NSTextField new]; f.integerValue = (NSInteger)page; f; })];
    Wait(0.5);
}

static void ReaderSet(BOOL polish, NSString *(^name)(NSString *)) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    for (NSString *key in @[@"bookColor", @"bookSize", @"bookFont", @"lookSideBook", @"lookSidePages"]) [d removeObjectForKey:key];
    [MGBookPlaces forgetAll];
    NSString *book = polish ? @"Lalka.epub" : @"Moby-Dick.epub", *locked = polish ? @"Latarnik z wyspy.epub" : @"The Lighthouse Keeper.epub";
    NSUInteger page = polish ? 14 : 4;
    ReaderOpen(book, NO, 6);
    [(MGSheets *)MGRead.current.pages byScreen:YES];
    Wait(0.6);
    PageShot(MGRead.current.window, name(@"200-book-pages"));
    ReaderPage(page);
    unichar find = 'f';
    NSString *f = [NSString stringWithCharacters:&find length:1];
    [MGRead.current key:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:MGRead.current.window.windowNumber context:nil characters:f charactersIgnoringModifiers:f isARepeat:NO keyCode:3]];
    Wait(0.3);
    NSSearchField *words = [MGRead.current valueForKey:@"words"];
    CHECK(words != nil);
    words.stringValue = polish ? @"Rzecki" : @"water";
    [MGRead.current performSelector:@selector(search)];
    Wait(1);
    PageShot(MGRead.current.window, name(@"205-book-search"));
    ReaderClose();

    ReaderOpen(book, YES, page);
    PageShot(MGRead.current.window, name(@"201-book-open"));
    MGSpread *spread = (MGSpread *)MGRead.current.pages;
    CHECK([spread isKindOfClass:MGSpread.class]);
    [spread mouseDown:ReaderMouse(NSEventTypeLeftMouseDown, 0.80, 0.93)];
    for (int i = 1; i <= 12; i++) [spread mouseDragged:ReaderMouse(NSEventTypeLeftMouseDragged, 0.80 - 0.0235 * i, 0.93 - 0.012 * i)];
    PageShot(MGRead.current.window, name(@"202-book-turn"));
    [spread mouseDragged:ReaderMouse(NSEventTypeLeftMouseDragged, 0.80, 0.93)];
    Wait(0.2);
    [spread mouseUp:ReaderMouse(NSEventTypeLeftMouseUp, 0.80, 0.93)];
    Wait(0.8);
    for (NSNumber *n in polish ? @[@4, @8, @14] : @[@2, @6, @4]) { ReaderPage(n.unsignedIntegerValue); ReadKey('d'); Wait(0.2); }
    Wait(4.2);   // "Bookmark added" has gone
    ReadKey('t');
    PageShot(MGRead.current.window, name(@"204-book-contents"));
    ReadKey('t');
    ReadKey('d');
    ReadKey('a');
    Wait(4.2);
    NSView *panel = [MGRead.current valueForKey:@"panel"];
    printf("%s: look panel %.0f of %.0f\n", MGLanguage.current.UTF8String, panel.subviews.firstObject.fittingSize.width + 32, panel.frame.size.width);
    CHECK(panel.subviews.firstObject.fittingSize.width + 32 <= panel.frame.size.width + 0.5);
    PageShot(MGRead.current.window, name(@"203-book-look"));
    ReadKey('a');
    for (int i = 0; i < 4; i++) ReadKey('c');
    CHECK([[d stringForKey:@"bookColor"] isEqualToString:@"evening"]);
    [(NSButton *)[MGRead.current valueForKey:@"dye"] performClick:nil];
    Wait(4.4);
    PageShot(MGRead.current.window, name(@"207-book-themes"));
    ReadKey(27);
    [d removeObjectForKey:@"bookColor"];
    ReaderClose();
    ReaderOpen(locked, NO, 1);
    PageShot(MGRead.current.window, name(@"206-book-locked"));
    ReaderClose();
}

/// The lower end of the sidebar.
static void ShotVersion(NSString *name) {
    NSView *version = Find(app.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title hasPrefix:@"MarGib Files "]; });
    CHECK(version && !version.hidden);
    Wait(0.6);
    NSBitmapImageRep *all = PictureOf(app.window);
    const double scale = all.pixelsWide / app.window.frame.size.width;
    CGImageRef part = CGImageCreateWithImageInRect(all.CGImage, CGRectMake(0, all.pixelsHigh - 260 * scale, 420 * scale, 260 * scale));
    [[[[NSBitmapImageRep alloc] initWithCGImage:part] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(NSProcessInfo.processInfo.environment[@"MG_SHOTS"], [name stringByAppendingString:@".png"]) atomically:YES];
    CGImageRelease(part);
}

static void TakeReaderPictures(void) {
    LookLikeDemo();
    LookActive();
    NSDictionary *environment = NSProcessInfo.processInfo.environment;
    NSString *books = environment[@"MG_BOOKS"], *wanted = environment[@"MG_READER_LANGUAGES"];
    NSFileManager *fm = NSFileManager.defaultManager;
    PageWindow(app.window);
    for (NSString *given in [wanted.length ? wanted : @"pl,en,de,fr,es,it,pt,nl,cs,uk,ja,zh-Hans,ko" componentsSeparatedByString:@","]) @autoreleasepool {
        BOOL polish = [given isEqualToString:@"pl"];
        [app.left go:left];
        UNTIL([app.left.path isEqualToString:left] && app.left.items.count > 3);
        MGLanguage.current = given;
        Look(@"Light");
        [fm createDirectoryAtPath:P(environment[@"MG_SHOTS"], given) withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *(^name)(NSString *) = ^(NSString *what) { return [NSString stringWithFormat:@"%@/macos-%@", given, what]; };
        // A PDF file has a folder of its own, so that the list shows what belongs together.
        NSString *from = P(books, polish ? @"pl" : @"en"), *to = P(home, polish ? @"Documents/Książki" : @"Documents/Books"), *pdf = P(home, @"Documents/Trips");
        [fm removeItemAtPath:to error:nil];
        [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:pdf withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSString *n in [fm contentsOfDirectoryAtPath:from error:nil]) if ([n hasSuffix:@".epub"]) [fm copyItemAtPath:P(from, n) toPath:P(to, n) error:nil];
        [fm copyItemAtPath:P(books, @"en/Mountain trips.pdf") toPath:P(pdf, @"Mountain trips.pdf") error:nil];
        [app.left go:to];
        UNTIL([app.left.path isEqualToString:to] && app.left.items.count > 3);
        ReaderSet(polish, name);
        [app.left go:pdf];
        UNTIL([app.left.path isEqualToString:pdf] && Shows(app.left, @"Mountain trips.pdf"));
        ReaderOpen(@"Mountain trips.pdf", NO, 2);
        PageShot(MGRead.current.window, name(@"25-pdf"));
        ReaderClose();
        Send(@"help:");
        [MGHelp open:@"books"];
        Wait(0.8);
        NSWindow *help = WindowTitled(L(@"MarGib Files Help"));
        CHECK(help != nil);
        ShotOf(help, name(@"24-help"));
        [help performClose:nil];
        ShotVersion(name(@"162-version"));
    }
}
