// The window for books and PDF files, opened from the panels as a person does it. Every file is a copy of the samples of shared/archives/books.
static BOOL Reads(NSString *path) { return MGRead.current.window.visible && [MGRead.current.path isEqualToString:path]; }
static NSInteger BookPage(void) { return [[MGRead.current valueForKey:@"page"] integerValue] + 1; }

static void ReadKey(unichar key) {
    NSString *s = [NSString stringWithCharacters:&key length:1];
    [MGRead.current key:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:key >= 'A' && key <= 'Z' ? NSEventModifierFlagShift : 0 timestamp:0 windowNumber:MGRead.current.window.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
    Wait(0.05);
}

/// Every page can be read, and everything in the window around it.
static void TestPageColors(void) {
    for (int i = 0; i < MGPaperCount; i++) {
        MGPaper p = MGPapers[i];
        MGTheme *theme = [MGTheme themeOfPage:p];
        NSColor *(^of)(uint32_t) = ^(uint32_t c) { return [NSColor colorWithSRGBRed:(c >> 16 & 255) / 255.0 green:(c >> 8 & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; };
        NSColor *page = of(p.back);
        __block double least = MIN(MIN(Contrast(of(p.text), page), Contrast(of(p.dim), page)), Contrast(of(p.link), page)), around = 99, chosen = 99;
        [theme.appearance ?: NSApp.effectiveAppearance performAsCurrentDrawingAppearance:^{
            NSColor *bar = [theme.chrome colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            around = MIN(Contrast(theme.text, bar), Contrast(theme.dim, bar));
            if (theme.chosen) chosen = Contrast(NSColor.whiteColor, [theme.chosen colorUsingColorSpace:NSColorSpace.sRGBColorSpace]);
            NSColor *over, *highlight = [theme selection:&over];
            chosen = MIN(chosen, Contrast(over, highlight));
        }];
        printf("page %-8s least %.1f  bars %.1f  chosen %.1f\n", p.name.UTF8String, least, around, chosen);
        CHECK(least >= 4.5 && around >= 4.5 && chosen >= 4.5);
        CHECK(Contrast(of(p.text), page) >= 7);
    }
}

static void TestBooks(void) {
    TestPageColors();
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *folder = P(left, @"books"), *samples = P([NSString stringWithUTF8String:__FILE__].stringByDeletingLastPathComponent.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent, @"shared/archives/books");
    if (![fm fileExistsAtPath:samples]) samples = P(fm.currentDirectoryPath, @"../shared/archives/books");
    [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray<NSString *> *names = @[@"everything.epub", @"fixed.epub", @"harmful.epub", @"locked.epub", @"locked.mobi", @"not-a-book.epub", @"old.epub", @"plain.mobi"];
    for (NSString *name in names) CHECK([fm copyItemAtPath:P(samples, name) toPath:P(folder, name) error:nil]);
    [app.left go:folder];
    UNTIL([app.left.path isEqualToString:folder] && Shows(app.left, @"plain.mobi"));
    for (NSString *name in names) {
        NSString *path = P(folder, name);
        NSData *before = [NSData dataWithContentsOfFile:path];
        Select(app.left, @[name]);
        Send(@"quickLook:");
        UNTIL(Reads(path) || (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible));
        Wait(0.5);
        printf("%s: %s, %ld pages\n", name.UTF8String, Reads(path) ? NSStringFromClass(MGRead.current.pages.class).UTF8String : "the panel of macOS", (long)(MGRead.current.doc.plan ? MGRead.current.doc.plan->count : 0));
        if (Reads(path)) { ShotOf(MGRead.current.window, [@"book " stringByAppendingString:name]); [MGRead.current.window performClose:nil]; }
        else [QLPreviewPanel.sharedPreviewPanel orderOut:nil];
        UNTIL(!MGRead.current.window.visible);
        CHECK(!Sheet());
        CHECK([before isEqual:[NSData dataWithContentsOfFile:path]]);
    }
    // The place stays, in both views, and the book can be deleted while it is open.
    NSString *path = P(folder, @"everything.epub");
    Select(app.left, @[@"everything.epub"]);
    Send(@"quickLook:");
    UNTIL(Reads(path) && MGRead.current.doc.plan && MGRead.current.doc.plan->count > 4);
    CHECK([MGRead.current.pages isKindOfClass:MGSheets.class]);
    // Nothing typed right after Space reaches the list behind: the keys wait for the book.
    void (^press)(unichar, unsigned short, NSEventModifierFlags) = ^(unichar c, unsigned short code, NSEventModifierFlags flags) {
        NSString *s = [NSString stringWithCharacters:&c length:1];
        NSWindow *w = MGRead.current.window.visible ? MGRead.current.window : app.window;
        NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:w.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:code];
        // The program of the tests is not in front and has no key window: a window that is there gets its keys from here.
        if ([MGRead holds:e]) return;
        CHECK(MGRead.current.window.visible);
        if (!(flags & NSEventModifierFlagCommand)) [w sendEvent:e]; else CHECK([w performKeyEquivalent:e]);
    };
    void (^again)(void) = ^{
        for (int i = 0; i < 3 && MGRead.current.window.visible; i++) ReadKey(27);
        UNTIL(!MGRead.current.window.visible);
        Send(@"quickLook:");
        CHECK(!MGRead.current.window.visible);
    };
    BOOL (^calm)(void) = ^BOOL { return [app.left.cursor->name isEqualToString:@"everything.epub"] && [fm fileExistsAtPath:path] && !Sheet() && ![app.window.firstResponder isKindOfClass:NSTextView.class]; };
    BOOL (^ready)(void) = ^BOOL { return Reads(path) && MGRead.current.doc.plan && MGRead.current.doc.plan->count > 4 && !MGRead.current.doc.plan->isPart; };
    for (int late = 0; late < 2; late++) {
        again();
        if (late) UNTIL(MGRead.current.window.visible);
        press('g', 5, NSEventModifierFlagCommand);
        press('1', 18, 0);
        press('9', 25, 0);
        press(NSDeleteCharacter, 51, 0);
        press(NSDeleteCharacter, 51, 0);
        press('4', 21, 0);
        CHECK(calm());
        press(NSCarriageReturnCharacter, 36, 0);
        UNTIL(ready());
        Wait(0.3);
        CHECK(calm() && BookPage() == 4);
        again();
        if (late) UNTIL(MGRead.current.window.visible);
        press('f', 3, NSEventModifierFlagCommand);
        press('s', 1, 0);
        press('e', 14, 0);
        press('n', 45, 0);
        UNTIL(ready());
        Wait(0.3);
        CHECK(calm() && [[(NSSearchField *)[MGRead.current valueForKey:@"words"] stringValue] isEqualToString:@"sen"]);
        again();
        if (late) UNTIL(MGRead.current.window.visible);
        press(NSEndFunctionKey, 119, NSEventModifierFlagFunction);
        UNTIL(ready());
        Wait(0.3);
        CHECK(calm() && BookPage() > 4);
    }
    // Esc forgets them and the book.
    again();
    press('g', 5, NSEventModifierFlagCommand);
    press(27, 53, 0);
    Wait(0.6);
    CHECK(!MGRead.current && calm());
    Send(@"quickLook:");
    UNTIL(ready());
    ReadKey(NSHomeFunctionKey);
    ReadKey(NSRightArrowFunctionKey);
    ReadKey(NSRightArrowFunctionKey);
    Wait(0.6);
    NSInteger page = BookPage();
    CHECK(page == 3);
    ReadKey('k');
    Wait(0.4);
    CHECK([MGRead.current.pages isKindOfClass:MGSpread.class]);
    CHECK(BookPage() / 2 == page / 2);
    ShotOf(MGRead.current.window, @"book open");
    // Every press turns a leaf, also while the one before is still on its way; a key held down only changes the pages.
    BOOL (^turns)(void) = ^{ return [[(MGSpread *)MGRead.current.pages valueForKey:@"hasLeaf"] boolValue]; };
    ReadKey(NSHomeFunctionKey);
    Wait(0.3);
    for (NSNumber *pause in @[@0.2, @0.6, @1.0]) {
        int moved[2] = { 0, 0 };
        for (int way = 0; way < 2; way++) for (int i = 0; i < 5; i++) {
            NSInteger was = BookPage();
            ReadKey(way ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey);
            if (BookPage() != was) { moved[way]++; CHECK(turns() == MGMotion()); }
            Wait(pause.doubleValue - 0.05);
        }
        CHECK(moved[0] >= 2 && moved[0] == moved[1] && BookPage() == 1);
    }
    // The same with a panel open and after it was closed, with the files at the side, and after another window had the keyboard.
    for (int i = 0; i < 4; i++) {
        if (i == 0) [(NSButton *)[MGRead.current valueForKey:@"dye"] performClick:nil];
        if (i == 1) ReadKey(27);
        if (i == 2) ReadKey('l');
        if (i == 3) { ReadKey('l'); [app.window makeKeyAndOrderFront:nil]; Wait(0.1); [MGRead.current.window makeKeyAndOrderFront:nil]; }
        Wait(0.7);
        ReadKey(i % 2 ? NSLeftArrowFunctionKey : NSRightArrowFunctionKey);
        CHECK(turns() == MGMotion());
    }
    Wait(0.7);
    ReadKey(NSHomeFunctionKey);
    ReadKey(NSRightArrowFunctionKey);
    Wait(0.8);
    ReadKey(27);
    UNTIL(!MGRead.current.window.visible);
    Send(@"quickLook:");
    UNTIL(Reads(path) && MGRead.current.doc.plan && MGRead.current.doc.plan->count > 4);
    Wait(0.3);
    CHECK([MGRead.current.pages isKindOfClass:MGSpread.class]);
    CHECK(BookPage() / 2 == page / 2);
    ReadKey('k');
    Wait(0.3);
    CHECK([MGRead.current.pages isKindOfClass:MGSheets.class]);
    // The color of the page: C and Shift+C go round, it is remembered, and the program around keeps its own.
    NSUserDefaults *settings = NSUserDefaults.standardUserDefaults;
    NSString *(^color)(void) = ^{ return [settings stringForKey:@"bookColor"]; };
    MGTheme *own = MGTheme.current;
    [settings setObject:@"white" forKey:@"bookColor"];
    for (int i = 1; i <= MGPaperCount; i++) { ReadKey('c'); CHECK([color() isEqualToString:MGPapers[i % MGPaperCount].name]); }
    ReadKey('C');
    CHECK([color() isEqualToString:@"night"]);
    CHECK([MGTheme of:MGRead.current.window].dark && MGTheme.current == own && [MGTheme of:app.window] == own);
    CHECK(([[MGRead.current.window.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua]));
    CHECK(BookPage() / 2 == page / 2);
    ReadKey('n');
    UNTIL(Reads(P(folder, @"fixed.epub")));
    CHECK([color() isEqualToString:@"night"] && [MGTheme of:MGRead.current.window].dark);
    ReadKey('b');
    UNTIL(Reads(path) && MGRead.current.doc.plan && MGRead.current.doc.plan->count > 4);
    [(NSButton *)[MGRead.current valueForKey:@"dye"] performClick:nil];
    Wait(0.3);
    NSArray<NSButton *> *cards = [MGRead.current valueForKey:@"papers"];
    CHECK(cards.count == MGPaperCount);
    ShotOf(MGRead.current.window, @"book colors");
    [cards[MGPaperGrain] performClick:nil];
    Wait(0.3);
    CHECK([color() isEqualToString:@"paper"]);
    ReadKey(27);
    CHECK(MGRead.current.window.visible);
    // Who has not chosen gets a white page, or a dark one in a dark program.
    [settings removeObjectForKey:@"bookColor"];
    BOOL isDark = [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
    CHECK([[MGRead.current valueForKey:@"paper"] integerValue] == (own.dark || (!own.appearance && isDark) ? MGPaperNight : MGPaperWhite));
    [settings setObject:@"white" forKey:@"bookColor"];
    // What VoiceOver says.
    [MGRead.current performSelector:@selector(voice)];
    Wait(0.4);
    NSView *ground = ((MGSheets *)MGRead.current.pages).documentView;
    CHECK([ground.accessibilityRole isEqualToString:NSAccessibilityStaticTextRole]);
    CHECK([ground.accessibilityValue length] > 20 && ![ground.accessibilityValue containsString:@"\uFFFC"]);
    CHECK(([ground.accessibilityLabel containsString:@(BookPage()).stringValue]));
    // Marking with the mouse and copying, over the end of a line.
    MGSheets *sheets = (MGSheets *)MGRead.current.pages;
    [sheets reveal:MGToPage(1)];
    Wait(0.5);
    void (^mouse)(NSEventType, double, double) = ^(NSEventType type, double x, double y) {
        NSPoint at = [ground convertPoint:NSMakePoint(NSMinX(ground.visibleRect) + NSWidth(ground.visibleRect) * x, NSMinY(ground.visibleRect) + NSHeight(ground.visibleRect) * y) toView:nil];
        NSEvent *e = [NSEvent mouseEventWithType:type location:at modifierFlags:0 timestamp:0 windowNumber:MGRead.current.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
        if (type == NSEventTypeLeftMouseDown) [ground mouseDown:e]; else if (type == NSEventTypeLeftMouseUp) [ground mouseUp:e]; else [ground mouseDragged:e];
    };
    mouse(NSEventTypeLeftMouseDown, 0.45, 0.2);
    for (int i = 1; i <= 10; i++) mouse(NSEventTypeLeftMouseDragged, 0.45 + 0.01 * i, 0.2 + 0.05 * i);
    mouse(NSEventTypeLeftMouseUp, 0.55, 0.7);
    CHECK(sheets.hasMarked);
    ShotOf(MGRead.current.window, @"book marked");
    __block NSString *copied;
    [sheets marked:^(NSString *text) { copied = text; }];
    UNTIL(copied);
    printf("marked: %s\n", [copied stringByReplacingOccurrencesOfString:@"\n" withString:@" / "].UTF8String);
    CHECK(copied.length > 20);
    [MGRead.current performSelector:@selector(copy:) withObject:nil];
    UNTIL([[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] isEqualToString:copied]);
    ReadKey(27);
    CHECK(!sheets.hasMarked && MGRead.current.window.visible);
    // Names, author and pages at the side, and covers in the list.
    UNTIL([(NSView *)[MGRead.current valueForKey:@"side"] superview]);
    Wait(1);
    CHECK([(MGLookSide *)[MGRead.current valueForKey:@"side"] pictureOf:path]);
    ((MGLookSide *)[MGRead.current valueForKey:@"side"]).showsDetails = YES;
    Wait(0.3);
    ShotOf(MGRead.current.window, @"book details");
    ((MGLookSide *)[MGRead.current valueForKey:@"side"]).showsDetails = NO;
    ReadKey('n');
    UNTIL(Reads(P(folder, @"fixed.epub")));
    ReadKey('b');
    UNTIL(Reads(path));
    [app.window makeKeyAndOrderFront:nil];
    Select(app.left, @[@"everything.epub"]);
    Send(@"moveToTrash:");
    UNTIL(![MGFileOps exists:path]);
    Send(@"undo:");
    UNTIL([MGFileOps exists:path]);
    if (MGRead.current.window.visible) [MGRead.current.window performClose:nil];
    UNTIL(!MGRead.current.window.visible);
    // Who does not want it is not remembered, but the bookmarks stay.
    MGBookPlace place = { 3, 5 };
    BOOL known;
    NSArray *marks;
    [MGBookPlaces keep:@"test" place:&place marks:@[MGBookPlaceValue(place)]];
    [MGBookPlaces of:@"test" place:&place known:&known marks:&marks];
    CHECK(known && marks.count == 1);
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"bookPlaces"];
    [MGBookPlaces of:@"test" place:&place known:&known marks:&marks];
    CHECK(!known && marks.count == 1);
    [MGBookPlaces keep:@"test" place:&place marks:marks];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"bookPlaces"];
    [MGBookPlaces of:@"test" place:&place known:&known marks:&marks];
    CHECK(!known && marks.count == 1);
    [MGBookPlaces forgetAll];
    [MGBookPlaces of:@"test" place:&place known:&known marks:&marks];
    CHECK(!known && !marks.count);
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [fm removeItemAtPath:folder error:nil];
}
