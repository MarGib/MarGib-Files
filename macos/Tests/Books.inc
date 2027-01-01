// The window for books and PDF files, opened from the panels as a person does it. Every file is a copy of the samples of shared/archives/books.
static BOOL Reads(NSString *path) { return MGRead.current.window.visible && [MGRead.current.path isEqualToString:path]; }
static NSInteger BookPage(void) { return [[MGRead.current valueForKey:@"page"] integerValue] + 1; }

static void ReadKey(unichar key) {
    NSString *s = [NSString stringWithCharacters:&key length:1];
    [MGRead.current key:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:MGRead.current.window.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
    Wait(0.05);
}

static void TestBooks(void) {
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
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [fm removeItemAtPath:folder error:nil];
}
