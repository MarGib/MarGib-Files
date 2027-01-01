// The pictures of the window for books, with the names and the size that all systems share: 2560 × 1520 pixels. The books come from MG_BOOKS, with a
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

static void ReaderSet(BOOL polish, BOOL dark, NSString *(^name)(NSString *)) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    for (NSString *key in @[@"bookPaper", @"bookSize", @"bookFont", @"lookSideBook", @"lookSidePages"]) [d removeObjectForKey:key];
    [MGBookPlaces forgetAll];
    NSString *book = polish ? @"Lalka.epub" : @"Moby-Dick.epub", *locked = polish ? @"Latarnik z wyspy.epub" : @"The Lighthouse Keeper.epub";
    NSUInteger page = polish ? 14 : 4;
    ReaderOpen(book, NO, 6);
    [(MGSheets *)MGRead.current.pages byScreen:YES];
    Wait(0.6);
    PageShot(MGRead.current.window, name(@"pages"));
    unichar find = 'f';
    NSString *f = [NSString stringWithCharacters:&find length:1];
    [MGRead.current key:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:MGRead.current.window.windowNumber context:nil characters:f charactersIgnoringModifiers:f isARepeat:NO keyCode:3]];
    Wait(0.3);
    NSSearchField *words = [MGRead.current valueForKey:@"words"];
    CHECK(words != nil);
    words.stringValue = polish ? @"Rzecki" : @"ocean";
    [MGRead.current performSelector:@selector(search)];
    Wait(1);
    PageShot(MGRead.current.window, name(@"search"));
    ReaderClose();

    ReaderOpen(book, YES, page);
    if (dark) PageShot(MGRead.current.window, name(@"open"));
    ReadKey('d');   // a bookmark
    Wait(0.3);
    MGSpread *spread = (MGSpread *)MGRead.current.pages;
    CHECK([spread isKindOfClass:MGSpread.class]);
    [spread mouseDown:ReaderMouse(NSEventTypeLeftMouseDown, 0.80, 0.93)];
    for (int i = 1; i <= 12; i++) [spread mouseDragged:ReaderMouse(NSEventTypeLeftMouseDragged, 0.80 - 0.0235 * i, 0.93 - 0.012 * i)];
    PageShot(MGRead.current.window, name(@"book"));
    [spread mouseDragged:ReaderMouse(NSEventTypeLeftMouseDragged, 0.80, 0.93)];
    Wait(0.2);
    [spread mouseUp:ReaderMouse(NSEventTypeLeftMouseUp, 0.80, 0.93)];
    Wait(0.8);
    ReadKey('t');
    PageShot(MGRead.current.window, name(@"contents"));
    ReadKey('t');
    ReadKey('a');
    PageShot(MGRead.current.window, name(@"look"));
    ReadKey('a');
    if (!dark) {
        [d setInteger:MGPaperNight forKey:@"bookPaper"];
        ReaderClose();
        ReaderOpen(book, YES, page);
        PageShot(MGRead.current.window, name(@"night"));
        [d removeObjectForKey:@"bookPaper"];
    }
    ReaderClose();
    ReaderOpen(locked, NO, 1);
    PageShot(MGRead.current.window, name(@"locked"));
    ReaderClose();
}

static void TakeReaderPictures(void) {
    LookLikeDemo();
    LookActive();
    NSDictionary *environment = NSProcessInfo.processInfo.environment;
    NSString *books = environment[@"MG_BOOKS"], *given = environment[@"MG_READER_LANGUAGES"];
    NSFileManager *fm = NSFileManager.defaultManager;
    PageWindow(app.window);
    for (NSString *code in [given.length ? given : @"pl,en,de,fr,es,it,pt,nl,cs,uk,ja,zh,ko" componentsSeparatedByString:@","]) for (int dark = 0; dark < 2; dark++) @autoreleasepool {
        if (dark && ![@[@"pl", @"en"] containsObject:code]) continue;
        BOOL polish = [code isEqualToString:@"pl"];
        MGLanguage.current = [code isEqualToString:@"zh"] ? @"zh-Hans" : code;
        Look(dark ? @"Dark" : @"Light");
        NSString *(^name)(NSString *) = ^(NSString *what) { return [NSString stringWithFormat:@"reader-%@%@-%@", what, dark ? @"-dark" : @"", code]; };
        // A PDF file has a folder of its own, so that the list shows what belongs together.
        NSString *from = P(books, polish ? @"pl" : @"en"), *to = P(home, polish ? @"Documents/Książki" : @"Documents/Books"), *pdf = P(home, @"Documents/Trips");
        [fm removeItemAtPath:to error:nil];
        [fm createDirectoryAtPath:to withIntermediateDirectories:YES attributes:nil error:nil];
        [fm createDirectoryAtPath:pdf withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSString *n in [fm contentsOfDirectoryAtPath:from error:nil]) if ([n hasSuffix:@".epub"]) [fm copyItemAtPath:P(from, n) toPath:P(to, n) error:nil];
        [fm copyItemAtPath:P(books, @"en/Mountain trips.pdf") toPath:P(pdf, @"Mountain trips.pdf") error:nil];
        [app.left go:to];
        UNTIL([app.left.path isEqualToString:to] && app.left.items.count > 3);
        ReaderSet(polish, dark, name);
        [app.left go:pdf];
        UNTIL([app.left.path isEqualToString:pdf] && Shows(app.left, @"Mountain trips.pdf"));
        ReaderOpen(@"Mountain trips.pdf", NO, 2);
        PageShot(MGRead.current.window, name(@"pdf"));
        ReaderClose();
    }
}
