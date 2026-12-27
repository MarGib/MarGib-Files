// The pictures and the animation of the README, from the demo folders that build.sh prepares. Part of UITests.m.

static NSString *DemoSpace(id self, SEL _cmd, NSString *path, double *used) { if (used) *used = 0.58; return @"417.6 GB / 994.7 GB"; }
static NSArray *DemoDisks(id self, SEL _cmd, NSArray *keys, NSVolumeEnumerationOptions o) { return @[[NSURL fileURLWithPath:@"/"]]; }
static void DemoNothing(id self, SEL _cmd) {}

/// Nothing of the Mac that takes the pictures is to be seen: no other disks, no real free space.
static void LookLikeDemo(void) {
    method_setImplementation(class_getClassMethod(NCDirectory.class, @selector(freeSpaceText:used:)), (IMP)DemoSpace);
    method_setImplementation(class_getInstanceMethod(NSFileManager.class, @selector(mountedVolumeURLsIncludingResourceValuesForKeys:options:)), (IMP)DemoDisks);
    method_setImplementation(class_getInstanceMethod(NCPanel.class, NSSelectorFromString(@"followCloud")), (IMP)DemoNothing);
}

static void Look(NSString *theme) {
    [NCTheme use:theme];
    [app rebuild];
    UNTIL(app.left.items.count > 3 && app.right.items.count > 1);
    [app.left computeSizes];
    [app.right computeSizes];
    Wait(0.4);
}
static void CloseSheet(void) {
    NSWindow *sheet = Sheet();
    NSButton *b = nil;
    for (NSString *title in @[@"Cancel", @"Close", @"Not Now"]) b = b ?: ButtonNamed(sheet.contentView, L(title));
    [b performClick:nil];
    UNTIL(!Sheet());
}
static NSWindow *DemoFilm(double at) {
    NSString *film = P(left, @"Mountains at Dawn.mp4");
    [NCPlayer open:film];
    __block NSWindow *w;
    UNTIL((w = WindowTitled(film.lastPathComponent)) != nil);
    NCPlayer *p = w.windowController;
    UNTIL([[p valueForKey:@"ready"] boolValue] && [[p valueForKey:@"cues"] count]);
    [[p valueForKey:@"note"] removeFromSuperview];
    [p seekTo:at exact:YES];
    return w;
}

static void DemoSites(void) {
    NSMutableArray *sites = [NSMutableArray array];
    for (NSArray *row in @[@[@"Company website", @"FTPS", @"ftp.example.com", @"editor", @21], @[@"Photo archive", @"FTP", @"nas.example.net", @"photos", @21], @[@"Build server", @"SFTP", @"build.example.org", @"deploy", @22]]) {
        NCSite *s = [NCSite new];
        s.name = row[0]; s.protocol = row[1]; s.host = row[2]; s.user = row[3]; s.port = [row[4] integerValue]; s.path = @"/";
        [sites addObject:s];
    }
    NCSite.saved = sites;
}

static void TakeScreenshots(void) {
    LookLikeDemo();
    LookActive();
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [app.window setFrame:NSMakeRect(80, 80, 1280, 760) display:YES];
    [d setObject:@"each" forKey:@"toolbarColor"];
    [d setObject:@[P(left, @"Trip"), P(left, @"Website")] forKey:@"bookmarks"];
    Look(@"Dark Ocean");
    if (NSProcessInfo.processInfo.environment[@"NC_MENUS"]) { MenuShots(); return; }
    Select(app.left, @[@"Report 2026.pdf"]);
    Shot(@"01-dual-pane");
    Send(@"comparePanels:");
    Shot(@"02-compare");
    Send(@"comparePanels:");
    Wait(3.5);   // the message about the comparison leaves
    NSArray<NCJob *> *jobs = ShowTransfers();
    Shot(@"03-transfers");
    EndTransfers(jobs);

    // Search, synchronization, conflict, sites, duplicates, differences
    [app.left focusList];
    Send(@"search:");
    Type(0, @"*.jpg");
    [ButtonNamed(Sheet().contentView, @"Search") performClick:nil];
    NCGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NCGrid.class]; });
    UNTIL(grid.rows.count >= 8);
    Shot(@"10-search");
    CloseSheet();
    Send(@"syncFolders:");
    UNTIL(Sheet() != nil);
    Wait(0.6);
    Shot(@"11-sync");
    CloseSheet();
    Select(app.left, @[@"Budget.xlsx", @"Notes.md"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    Shot(@"12-conflict");
    CloseSheet();
    DemoSites();
    Send(@"siteManager:");
    UNTIL(Sheet() != nil);
    Shot(@"15-ftp-sites");
    CloseSheet();
    Send(@"findDuplicates:");
    UNTIL(Sheet() != nil);
    Shot(@"16-duplicates");
    CloseSheet();
    Select(app.left, @[@"Notes.md"]);
    Select(app.right, @[@"Notes.md"]);
    Send(@"diffFiles:");
    UNTIL(Sheet() != nil);
    Shot(@"17-text-compare");
    CloseSheet();
    [app.left focusList];

    // Typing filters, one list of all subfolders
    Select(app.left, @[@"Report 2026.pdf"]);
    for (NSString *c in @[@"m", @"o"]) Key([c characterAtIndex:0], 0);
    Wait(0.4);
    Shot(@"21-filter");
    Key(27, 0);
    Wait(0.3);
    Send(@"toggleFlat:");
    UNTIL(app.left.place.flat && app.left.items.count > 15);
    Shot(@"22-subfolders");
    Send(@"toggleFlat:");
    UNTIL(!app.left.place.flat && app.left.items.count > 3);

    // Editor and player
    Select(app.left, @[@"main.swift"]);
    Send(@"edit:");
    __block NSWindow *w;
    UNTIL((w = WindowTitled(@"main.swift")) != nil);
    [w setContentSize:NSMakeSize(860, 520)];
    ShotOf(w, @"14-editor");
    [w performClose:nil];
    UNTIL(!w.visible);
    w = DemoFilm(21);
    [w setContentSize:NSMakeSize(1120, 630)];
    [w.windowController performSelector:@selector(togglePlay)];
    [(NCPlayer *)w.windowController peek:0.7];
    Wait(0.8);
    ShotOf(w, @"09-player");
    [w performClose:nil];
    UNTIL(!w.visible);

    // The first start
    NSSet *before = NCDirectory.allowedFolders;
    NCDirectory.allowedFolders = NSSet.set;
    [app askForFolders:DemoFolders() now:NO read:^BOOL(NSString *path) { return YES; } then:nil];
    UNTIL(Sheet() != nil);
    Shot(@"13-folder-access");
    CloseSheet();
    NCDirectory.allowedFolders = before;

    Look(@"Light");
    Send(@"togglePreview:");
    Select(app.left, @[@"Mountains.jpg"]);
    Wait(1);
    Shot(@"04-light-preview");
    // Files that are only in the cloud
    for (NCItem *it in app.left.items) it->inCloud = [@[@"Interview.mov", @"release.zip", @"Podcast.mp3"] containsObject:it->name];
    Select(app.left, @[@"Interview.mov"]);
    [app.left redraw];
    Wait(0.5);
    Shot(@"18-cloud-files");
    Send(@"togglePreview:");
    Send(@"settings:");
    Shot(@"06-settings");
    CloseSettings();

    // Photos coming from a phone
    Look(@"Dark Ocean");
    NCDemoPhone *phone = [NCDemoPhone new];
    for (NCPhoto *p in phone->list) p->size = 2600000 + p->size * 37 % 900000;
    ((NCSidebar *)[app valueForKey:@"sidebar"]).phones = @[phone];
    NSArray<NCJob *> *copies = ShowTransfers();
    for (NCJob *job in copies) { job.symbol = @"iphone"; job.moves = NO; }
    copies[0].problem = NCPhoneMessage(NCPhoneAway);
    Wait(0.4);
    Shot(@"08-phone-away");
    EndTransfers(copies);
    [app photosFrom:phone];
    Shot(@"07-phone");
    Press(@"Close");
    ((NCSidebar *)[app valueForKey:@"sidebar"]).phones = @[];

    [app.left go:P(left, @"Trip")];
    UNTIL([app.left.path hasSuffix:@"Trip"]);
    [app.left selectMatching:^BOOL(NCItem *it) { return YES; }];
    Send(@"multiRename:");
    Type(0, @"DSC_");
    Type(1, @"");
    Type(2, @"Alps_[C]_");
    Shot(@"05-multi-rename");
    Press(@"Cancel");
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    Send(@"help:");
    [NCHelp open:@"buttons"];
    Wait(0.5);   // a new window is empty until it has been drawn
    ShotOf(WindowTitled(@"MarGib Files Help"), @"24-help");
    [WindowTitled(@"MarGib Files Help") performClose:nil];
    if (NSProcessInfo.processInfo.environment[@"NC_THEMES"]) for (NSString *theme in NCTheme.names) {
        Look(theme);
        Select(app.left, @[@"Mountains.jpg"]);
        Shot([@"theme-" stringByAppendingString:theme]);
    }
    Look(@"Dark Ocean");
}

#pragma mark Pictures of the manual

/// The next picture of the series `name`: the upper part of `view`, or the whole window. All pictures of a
/// series are `size` large; what is round or missing at the edges gets the colour of the window.
static void HelpShot(NSWindow *window, NSView *view, NSSize size, NSString *name) {
    NSString *folder = P(NSProcessInfo.processInfo.environment[@"NC_HELP"], name);
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *file = [NSString stringWithFormat:@"%@/%lu", folder, (unsigned long)[NCLanguage.codes indexOfObject:NCLanguage.current]];
    ShotOf(window, file);
    file = [file stringByAppendingString:@".png"];
    NSBitmapImageRep *all = (NSBitmapImageRep *)[NSBitmapImageRep imageRepWithContentsOfFile:file];
    CGFloat scale = all.pixelsWide / window.frame.size.width;
    NSRect from = view ? [view convertRect:view.bounds toView:nil] : (NSRect){ NSZeroPoint, window.frame.size };
    CHECK(from.size.width <= size.width);
    CGFloat height = MIN(from.size.height, size.height);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:size.width * scale pixelsHigh:size.height * scale bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [[all colorAtX:all.pixelsWide / 2 y:6 * scale] set];
    NSRectFill(NSMakeRect(0, 0, rep.pixelsWide, rep.pixelsHigh));
    CGImageRef part = CGImageCreateWithImageInRect(all.CGImage, CGRectMake(from.origin.x * scale, all.pixelsHigh - NSMaxY(from) * scale, from.size.width * scale, height * scale));
    CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, CGRectMake(floor((size.width - from.size.width) / 2) * scale, (size.height - height) * scale, from.size.width * scale, height * scale), part);
    CGImageRelease(part);
    [NSGraphicsContext restoreGraphicsState];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:file atomically:YES];
}

/// Every picture in one language.
static void TakeHelpPictures(NSString *code) {
    NCLanguage.current = code;
    Look(@"Dark");
    Select(app.left, @[@"Report 2026.pdf"]);
    HelpShot(app.window, nil, NSMakeSize(1120, 640), @"window");
    PretendUpdate(NCUpdateAvailable);
    HelpShot(app.window, app.left.superview.superview, NSMakeSize(950, 150), @"update");
    PretendUpdate(NCUpdateNone);
    Send(@"comparePanels:");
    Wait(3.5);
    HelpShot(app.window, app.left.superview, NSMakeSize(942, 542), @"compare");
    Send(@"comparePanels:");
    Wait(3.5);
    NSArray<NCJob *> *jobs = ShowTransfers();
    HelpShot(app.window, app.queue, NSMakeSize(950, 232), @"transfers");
    EndTransfers(jobs);
    [app.left focusList];
    Key('m', 0); Key('o', 0);
    Wait(0.4);
    HelpShot(app.window, app.left, NSMakeSize(470, 210), @"filter");
    Key(27, 0);
    Send(@"search:");
    Type(0, @"*.jpg");
    [ButtonNamed(Sheet().contentView, L(@"Search")) performClick:nil];
    NCGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NCGrid.class]; });
    UNTIL(grid.rows.count >= 8);
    HelpShot(Sheet(), nil, NSMakeSize(780, 480), @"search");
    CloseSheet();
    Select(app.left, @[@"Budget.xlsx", @"Notes.md"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    HelpShot(Sheet(), nil, NSMakeSize(714, 340), @"conflict");
    CloseSheet();
    Send(@"siteManager:");
    UNTIL(Sheet() != nil);
    HelpShot(Sheet(), nil, NSMakeSize(620, 530), @"servers");
    CloseSheet();
    NCDemoPhone *phone = [NCDemoPhone new];
    for (NCPhoto *p in phone->list) p->size = 2600000 + p->size * 37 % 900000;
    [app photosFrom:phone];
    UNTIL(Sheet() != nil);
    HelpShot(Sheet(), nil, NSMakeSize(540, 337), @"phone");
    CloseSheet();
    [app.left go:P(left, @"Trip")];
    UNTIL([app.left.path hasSuffix:@"Trip"]);
    [app.left selectMatching:^BOOL(NCItem *it) { return YES; }];
    Send(@"multiRename:");
    Type(0, @"DSC_");
    Type(1, @"");
    Type(2, @"Alps_[C]_");
    HelpShot(Sheet(), nil, NSMakeSize(680, 480), @"rename");
    CloseSheet();
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    Send(@"settings:");
    HelpShot(Settings(), nil, NSMakeSize(586, 614), @"settings");
    CloseSettings();
    NSWindow *w = DemoFilm(21);
    [w setContentSize:NSMakeSize(860, 484)];
    [w.windowController performSelector:@selector(togglePlay)];
    [(NCPlayer *)w.windowController seekTo:21 exact:YES];
    [(NCPlayer *)w.windowController peek:0.7];
    Wait(0.8);
    HelpShot(w, nil, NSMakeSize(860, 516), @"player");
    [w performClose:nil];
    UNTIL(!w.visible);
}

static void TakeAllHelpPictures(void) {
    LookLikeDemo();
    LookActive();
    [app.window setFrame:NSMakeRect(80, 80, 1120, 640) display:YES];
    [NSUserDefaults.standardUserDefaults setObject:@"each" forKey:@"toolbarColor"];
    DemoSites();
    for (NSString *code in NCLanguage.codes) TakeHelpPictures(code);
}

#pragma mark Animation

enum { FilmWidth = 1200, FilmHeight = 800 };
static NSString *caption, *captionKey;
static NSMutableString *filmList;
static int filmCount;
static double filmLast;

static NSDictionary *Written(CGFloat size, NSFontWeight weight, NSColor *color) { return @{ NSFontAttributeName: [NSFont systemFontOfSize:size weight:weight], NSForegroundColorAttributeName: color }; }

/// One picture: the window with its sheets on a quiet background, below it what is being shown and the key for it.
static void Frame(NSString *folder) {
    CGImageRef (*capture)(CGRect, CFArrayRef, uint32_t) = dlsym(RTLD_DEFAULT, "CGWindowListCreateImageFromArray");
    NSMutableArray<NSNumber *> *mine = [NSMutableArray array];
    for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID)))
        if ([w[@"kCGWindowOwnerPID"] intValue] == getpid() && [w[@"kCGWindowLayer"] intValue] == 0) [mine addObject:w[@"kCGWindowNumber"]];
    const void *ids[64];
    CFIndex n = 0;
    for (NSNumber *w in mine) if (n < 64) ids[n++] = (void *)(uintptr_t)w.unsignedIntValue;
    CFArrayRef list = CFArrayCreate(NULL, ids, n, NULL);
    NSRect f = NSInsetRect(app.window.frame, -24, -24);
    f.origin.y = NSMaxY(NSScreen.screens[0].frame) - NSMaxY(f);
    CGImageRef image = capture ? capture(f, list, 0) : NULL;
    CFRelease(list);
    if (!image) return;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:FilmWidth pixelsHigh:FilmHeight bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    [[NSColor colorWithSRGBRed:0.11 green:0.13 blue:0.2 alpha:1] set];
    NSRectFill(NSMakeRect(0, 0, FilmWidth, FilmHeight));
    CGFloat height = FilmWidth * f.size.height / f.size.width;
    CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, CGRectMake(0, FilmHeight - height, FilmWidth, height), image);
    CGImageRelease(image);
    NSAttributedString *text = [[NSAttributedString alloc] initWithString:caption ?: @"" attributes:Written(24, NSFontWeightSemibold, NSColor.whiteColor)];
    NSAttributedString *key = [[NSAttributedString alloc] initWithString:captionKey ?: @"" attributes:Written(20, NSFontWeightSemibold, [NSColor colorWithSRGBRed:0.08 green:0.1 blue:0.16 alpha:1])];
    CGFloat cap = captionKey ? key.size.width + 24 : 0, gap = captionKey ? 14 : 0, x = (FilmWidth - cap - gap - text.size.width) / 2, middle = (FilmHeight - height) / 2 + 8;
    if (captionKey) {
        [[NSColor colorWithSRGBRed:0.56 green:0.79 blue:1 alpha:1] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, middle - 17, cap, 34) xRadius:8 yRadius:8] fill];
        [key drawAtPoint:NSMakePoint(x + 12, middle - key.size.height / 2)];
    }
    [text drawAtPoint:NSMakePoint(x + cap + gap, middle - text.size.height / 2)];
    [NSGraphicsContext restoreGraphicsState];
    rep = [rep bitmapImageRepByConvertingToColorSpace:NSColorSpace.sRGBColorSpace renderingIntent:NSColorRenderingIntentDefault];
    double now = CFAbsoluteTimeGetCurrent();
    if (filmCount) [filmList appendFormat:@"duration %.3f\n", now - filmLast];
    filmLast = now;
    NSString *name = [NSString stringWithFormat:@"frame-%04d.png", filmCount++];
    [filmList appendFormat:@"file '%@'\n", name];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(folder, name) atomically:NO]; });
}
static void Say(NSString *key, NSString *text) { captionKey = key; caption = text; }

static void RecordPreview(void) {
    NSString *folder = NSProcessInfo.processInfo.environment[@"NC_FILM"];
    if (!folder) return;
    filmList = [NSMutableString string];
    [app.left focusList];
    Select(app.left, @[@"Report 2026.pdf"]);
    Say(nil, @"MarGib Files: two panels, all from the keyboard");
    Wait(0.5);
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) { Frame(folder); }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    Wait(1.8);
    for (int i = 0; i < 3; i++) { Key(NSDownArrowFunctionKey, NSEventModifierFlagShift); Wait(0.25); }
    Wait(0.4);
    Say(@"a–z", @"Type and the list gets shorter");
    Select(app.left, @[@"Report 2026.pdf"]);
    Key('m', 0); Wait(0.5); Key('o', 0); Wait(1.4);
    Key(27, 0); Wait(0.3);
    Say(@"⌘B", @"All files of the subfolders in one list");
    Send(@"toggleFlat:"); Wait(1.9);
    Send(@"toggleFlat:"); Wait(0.4);
    Say(@"⌘K", @"Compare both panels at a glance");
    Send(@"comparePanels:"); Wait(2.2);
    Send(@"comparePanels:");
    Say(@"F5", @"Copy: nothing is replaced without asking");
    Select(app.left, @[@"Budget.xlsx", @"Notes.md"]);
    Send(@"copyToOther:"); Wait(2.2);
    CloseSheet();
    Say(nil, @"Transfers with speed and time left");
    NSArray<NCJob *> *jobs = ShowTransfers(); Wait(0.6);
    EndTransfers(jobs);
    Say(@"⇧⌘M", @"Rename many files, with a preview");
    [app.left go:P(left, @"Trip")]; Wait(0.4);
    [app.left selectMatching:^BOOL(NCItem *it) { return YES; }];
    Send(@"multiRename:"); Wait(0.6);
    Type(0, @"DSC_"); Type(1, @""); Wait(0.3);
    for (NSString *part in @[@"Al", @"Alps", @"Alps_", @"Alps_[C]_"]) { Type(2, part); Wait(0.25); }
    Wait(1.2);
    CloseSheet();
    [app.left go:left]; Wait(0.4);
    Say(@"⌥⌘P", @"Preview beside the list");
    Send(@"togglePreview:");
    Select(app.left, @[@"Mountains.jpg"]); Wait(1.9);
    Send(@"togglePreview:");
    Say(@"Space", @"Films with subtitles, MKV as well");
    NSWindow *w = DemoFilm(20);
    [w setContentSize:NSMakeSize(860, 484)];
    [w setFrameOrigin:NSMakePoint(NSMidX(app.window.frame) - w.frame.size.width / 2, NSMidY(app.window.frame) - w.frame.size.height / 2)];
    Wait(2.6);
    [w performClose:nil]; Wait(0.4);
    Say(nil, @"Seven themes, light and dark");
    for (NSString *theme in @[@"Light", @"Dracula", @"Solarized Dark", @"Dark Ocean"]) {
        [NCTheme use:theme]; [app rebuild];
        UNTIL(app.left.items.count > 3);
        Select(app.left, @[@"Mountains.jpg"]);
        Wait(0.9);
    }
    Say(nil, @"MarGib Files: free, small and fast");
    Select(app.left, @[@"Report 2026.pdf"]);
    Wait(1.8);
    [timer invalidate];
    [filmList appendFormat:@"duration 0.1\n"];
    [filmList writeToFile:P(folder, @"list.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Wait(1.5);
}
