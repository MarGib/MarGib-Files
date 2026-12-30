// The pictures and the animation of the README, from the demo folders that build.sh prepares. Part of UITests.m.

static int64_t DemoSpace(id self, SEL _cmd, NSString *path, int64_t *free) { *free = 390LL << 30; return 926LL << 30; }
static NSArray *DemoDisks(id self, SEL _cmd, NSArray *keys, NSVolumeEnumerationOptions o) { return @[[NSURL fileURLWithPath:@"/"]]; }
static void DemoNothing(id self, SEL _cmd) {}

/// Nothing of the Mac that takes the pictures is to be seen: no other disks, no real free space.
static void StayBehind(void) {
    // Under every window of whoever works at this Mac meanwhile, but drawn as if it were in sight.
    Method front = class_getInstanceMethod(NSWindow.class, @selector(makeKeyAndOrderFront:));
    void (*before)(id, SEL, id) = (void *)method_getImplementation(front);
    method_setImplementation(front, imp_implementationWithBlock(^(NSWindow *w, id sender) { w.level = NSNormalWindowLevel - 1; before(w, @selector(makeKeyAndOrderFront:), sender); }));
    app.window.level = NSNormalWindowLevel - 1;
    method_setImplementation(class_getInstanceMethod(NSWindow.class, @selector(occlusionState)), imp_implementationWithBlock(^NSWindowOcclusionState(id w) { return NSWindowOcclusionStateVisible; }));
}
static void LookLikeDemo(void) {
    // The space of the account that this Mac is signed in to is nobody's business.
    method_setImplementation(class_getInstanceMethod(MGClouds.class, NSSelectorFromString(@"askQuota")), imp_implementationWithBlock(^(id me) { }));
    Wait(2);   // an answer that is under way
    [MGClouds.shared setValue:@(-1) forKey:@"iCloud"];
    [MGClouds.shared lookAfter:0];
    Wait(0.5);
    StayBehind();
    method_setImplementation(class_getClassMethod(MGDirectory.class, @selector(spaceAt:free:)), (IMP)DemoSpace);
    method_setImplementation(class_getInstanceMethod(NSFileManager.class, @selector(mountedVolumeURLsIncludingResourceValuesForKeys:options:)), (IMP)DemoDisks);
    method_setImplementation(class_getInstanceMethod(MGPanel.class, NSSelectorFromString(@"followCloud")), (IMP)DemoNothing);
}

static void Look(NSString *theme) {
    [MGTheme use:theme];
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
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"played"];   // from the beginning, without a word about it
    [MGLook open:film];
    __block NSWindow *w;
    UNTIL((w = WindowTitled(film.lastPathComponent)) != nil);
    MGPlayer *p = PlayerOf(w);
    UNTIL([[p valueForKey:@"ready"] boolValue] && [[p valueForKey:@"cues"] count]);
    ((AVPlayer *)[p valueForKey:@"player"]).volume = 0;   // nobody has to hear it
    [p seekTo:at exact:YES];
    return w;
}

/// A piece of music of our own: chords, bass, a melody of plucked notes and drums, 96 beats a minute.
static void MakeSong(NSString *path) {
    enum { Rate = 44100, Beats = 32 };
    const double beat = 60.0 / 96;
    const AVAudioFrameCount count = (AVAudioFrameCount)(Rate * beat * Beats);
    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:Rate channels:1];
    AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:count];
    buffer.frameLength = count;
    float *out = buffer.floatChannelData[0];
    memset(out, 0, count * sizeof *out);
    void (^note)(double, double, int, double, int, double) = ^(double at, double length, int key, double loud, int overtones, double fall) {
        const double f = 440 * pow(2, (key - 69) / 12.0);
        for (AVAudioFrameCount i = (AVAudioFrameCount)(at * beat * Rate), n = 0; i < count && n < length * beat * Rate; i++, n++) {
            const double s = n / (double)Rate, left = length * beat - s, swell = MIN(1, MIN(s / 0.008, left / 0.05));
            double v = 0;
            for (int k = 1; k <= overtones && k * f < 16000; k++) v += sin(2 * M_PI * k * f * s) / k * exp(-s * fall * (1 + k * 0.3));
            out[i] += (float)(v * loud * swell);
        }
    };
    static const int chords[4][4] = { { 57, 60, 64, 71 }, { 53, 57, 60, 67 }, { 48, 55, 60, 64 }, { 55, 59, 62, 69 } };
    static const int tune[8] = { 0, 2, 3, 1, 2, 3, 2, 1 };
    unsigned seed = 7;
    for (int b = 0; b < Beats; b++) {
        const int *chord = chords[b / 4 % 4];
        if (b % 4 == 0) for (int k = 0; k < 4; k++) note(b, 4, chord[k], 0.05, 12, 0.4);
        note(b, 0.9, chord[0] - 24 + (b % 4 == 3 ? 7 : 0), 0.22, 5, 2.5);
        for (int half = 0; half < 2; half++) note(b + half / 2.0, 1.5, chord[tune[(b * 2 + half) % 8]] + 12 + (b % 8 > 5 ? 12 : 0), 0.12, 14, 4);
        const AVAudioFrameCount start = (AVAudioFrameCount)(b * beat * Rate);
        for (AVAudioFrameCount n = 0; n < Rate / 4 && start + n < count; n++) {   // drums: low on every beat, noise on every other one, cymbals between
            const double s = n / (double)Rate, noise = (seed = seed * 1103515245 + 12345) / 2147483648.0 - 1;
            out[start + n] += (float)(0.4 * sin(2 * M_PI * (45 * s + 8 * (1 - exp(-s * 30)))) * exp(-s * 14) + (b % 2 ? 0.13 * noise * exp(-s * 18) : 0));
            const AVAudioFrameCount off = start + (AVAudioFrameCount)(beat / 2 * Rate) + n;
            if (off < count) out[off] += (float)(0.06 * noise * exp(-s * 45));
        }
    }
    AVAudioFile *file = [[AVAudioFile alloc] initForWriting:[NSURL fileURLWithPath:path] settings:@{ AVFormatIDKey: @(kAudioFormatMPEG4AAC), AVSampleRateKey: @(Rate), AVNumberOfChannelsKey: @1, AVEncoderBitRateKey: @160000 }
                                                 commonFormat:AVAudioPCMFormatFloat32 interleaved:NO error:nil];
    CHECK([file writeFromBuffer:buffer error:nil]);
}

/// All themes with their names in one picture. System is left out: it is Light or Dark.
static void ThemesPicture(void) {
    enum { Across = 3, Width = 840, Height = 499, Gap = 30, Name = 46 };   // pixels
    NSArray<NSString *> *names = [MGTheme.names filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF != 'System'"]];
    const NSInteger rows = (NSInteger)(names.count + Across - 1) / Across, wide = Across * (Width + Gap) + Gap, high = rows * (Height + Name + Gap) + Gap;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:wide pixelsHigh:high bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext *context = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [[NSColor colorWithSRGBRed:0.11 green:0.13 blue:0.2 alpha:1] set];
    [names enumerateObjectsUsingBlock:^(NSString *name, NSUInteger i, BOOL *stop) {
        Look(name);
        Select(app.left, @[@"Mountains.jpg"]);
        Wait(0.6);
        NSBitmapImageRep *one = PictureOf(app.window);
        NSGraphicsContext.currentContext = context;
        context.imageInterpolation = NSImageInterpolationHigh;
        if (!i) { [[NSColor colorWithSRGBRed:0.11 green:0.13 blue:0.2 alpha:1] set]; NSRectFill(NSMakeRect(0, 0, wide, high)); }
        const CGFloat x = Gap + (CGFloat)(i % Across) * (Width + Gap), y = high - (CGFloat)(i / Across + 1) * (Height + Name + Gap);
        [one drawInRect:NSMakeRect(x, y + Name, Width, Height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:NO hints:@{ NSImageHintInterpolation: @(NSImageInterpolationHigh) }];
        NSAttributedString *text = [[NSAttributedString alloc] initWithString:name attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:26 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: NSColor.whiteColor }];
        [text drawAtPoint:NSMakePoint(x + (Width - text.size.width) / 2, y + 6)];
    }];
    [NSGraphicsContext restoreGraphicsState];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(NSProcessInfo.processInfo.environment[@"MG_SHOTS"], @"23-themes.png") atomically:YES];
}

/// The editor while it finds a word.
static NSWindow *DemoText(void) {
    NSString *file = P(left, @"main.swift");
    NSWindow *w = TextWindow(Exists(file) ? file : P(left, @"Projects/main.swift"), YES);
    [w setContentSize:NSMakeSize(860, 488)];
    [CodeIn(w) goToLine:8 column:1];
    MGEditor *e = w.windowController;
    [e showBar:YES];
    [[e valueForKey:@"what"] setStringValue:@"file"];
    [[e valueForKey:@"with"] setStringValue:@"item"];
    [e search:YES];
    [w makeFirstResponder:nil];
    return w;
}

static void DemoSites(void) {
    NSMutableArray *sites = [NSMutableArray array];
    for (NSArray *row in @[@[@"Company website", @"FTPS", @"ftp.example.com", @"editor", @21], @[@"Photo archive", @"FTP", @"nas.example.net", @"photos", @21], @[@"Web server", @"SFTP", @"www.example.org", @"alex", @22]]) {
        MGSite *s = [MGSite new];
        s.name = row[0]; s.protocol = row[1]; s.host = row[2]; s.user = row[3]; s.port = [row[4] integerValue]; s.path = @"/";
        [sites addObject:s];
    }
    MGSite.saved = sites;
}

/// The window for servers offers the name of whoever uses the Mac; a picture shows somebody else's.
static void OpenSites(void) {
    Send(@"siteManager:");
    UNTIL(Sheet() != nil);
    NSTextField *user = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).placeholderString isEqualToString:NSUserName()]; });
    CHECK(user != nil);
    user.placeholderString = @"alex";
    CHECK(!Holds(Sheet().contentView, NSUserName()));
}

/// A server in a panel: the real SFTP of this Mac, which sees only the folder "Server" beside the demo folders.
static void ServerShot(void (^shoot)(void)) {
    NSString *home = P(left.stringByDeletingLastPathComponent, @"Server"), *tool = P(home, @"sftp");
    NSFileManager *fm = NSFileManager.defaultManager;
    for (NSString *name in @[@"www/assets", @"www/blog", @"www/images"]) [fm createDirectoryAtPath:P(home, name) withIntermediateDirectories:YES attributes:nil error:nil];
    NSArray *files = @[@[@"404.html", @1840, @61], @[@"about.html", @7312, @40], @[@"contact.html", @5120, @40], @[@"favicon.ico", @15086, @200], @[@"index.html", @11264, @2], @[@"logo.png", @48210, @200],
                       @[@"prices.html", @9032, @9], @[@"robots.txt", @68, @200], @[@"script.js", @23914, @9], @[@"sitemap.xml", @2210, @2], @[@"style.css", @18432, @9]];
    for (NSArray *f in files) {
        NSString *file = P(home, [@"www/" stringByAppendingString:f[0]]);
        [[NSMutableData dataWithLength:[f[1] unsignedIntegerValue]] writeToFile:file atomically:NO];
        [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1798196400 - 86400 * [f[2] doubleValue]] } ofItemAtPath:file error:nil];
    }
    for (NSString *name in @[@"assets", @"blog", @"images"]) [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1798196400 - 86400 * 9] } ofItemAtPath:P(home, [@"www/" stringByAppendingString:name]) error:nil];
    [@"#!/bin/sh\nexec /usr/libexec/sftp-server\n" writeToFile:tool atomically:NO encoding:NSUTF8StringEncoding error:nil];
    chmod(tool.fileSystemRepresentation, 0755);
    MGSsh.tool = tool;
    Class kind = NSClassFromString(@"MGSftpServer");
    Method list = class_getInstanceMethod(kind, @selector(list:cancelled:error:));
    NSMutableArray *(*real)(id, SEL, NSString *, id, NSError **) = (void *)method_getImplementation(list);
    method_setImplementation(list, imp_implementationWithBlock(^NSMutableArray *(id s, NSString *path, id cancelled, NSError **error) {
        NSMutableArray<MGItem *> *items = real(s, @selector(list:cancelled:error:), P(home, path), cancelled, error);
        for (MGItem *it in items) it->directory = path;
        return items;
    }));
    method_setImplementation(class_getInstanceMethod(kind, @selector(freeAt:)), imp_implementationWithBlock(^int64_t(id s, NSString *path) { return 212LL << 30; }));
    MGServerSpace *space;
    for (MGSite *site in MGSite.saved) if ([site.protocol isEqualToString:@"SFTP"]) space = [MGServerSpace of:[MGServer of:site]];
    CHECK(space != nil);
    NSString *before = app.right.path;
    [app.right go:[space outside:@"/www"]];
    UNTIL(Shows(app.right, @"index.html") && [[[app valueForKey:@"sidebar"] valueForKey:@"servers"] count]);
    Select(app.right, @[@"index.html"]);
    Wait(1);
    shoot();
    Send(@"disconnect:");
    [app.right go:before];
    UNTIL([app.right.path isEqualToString:before]);
    MGSsh.tool = nil;
}

static void WindowShots(NSString *theme);
static void CompareShots(void);

static void GitShots(void);

static void TakeScreenshots(void) {
    LookLikeDemo();
    LookActive();
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [app.window setFrame:NSMakeRect(80, 80, 1280, 760) display:YES];
    [d setObject:@"each" forKey:@"toolbarColor"];
    [d setObject:@[P(left, @"Trip"), P(left, @"Website")] forKey:@"bookmarks"];
    Look(@"Dark Ocean");
    if (NSProcessInfo.processInfo.environment[@"MG_MENUS"]) { MenuShots(); return; }
    if (NSProcessInfo.processInfo.environment[@"MG_GIT"]) { GitShots(); return; }
    if (NSProcessInfo.processInfo.environment[@"MG_COMPARE"]) { CompareShots(); return; }
    if (NSProcessInfo.processInfo.environment[@"MG_SERVERS"]) {   // only the pictures of servers
        DemoSites(); OpenSites(); Shot(@"15-ftp-sites"); CloseSheet(); ServerShot(^{ Shot(@"28-server-panel"); });
        return;
    }
    NSString *windows = NSProcessInfo.processInfo.environment[@"MG_WINDOWS"];
    if (windows) { DemoSites(); for (NSString *theme in [windows componentsSeparatedByString:@","]) WindowShots(theme); return; }
    Select(app.left, @[@"Report 2026.pdf"]);
    Shot(@"01-dual-pane");
    Send(@"comparePanels:");
    Shot(@"02-compare");
    Send(@"comparePanels:");
    Wait(3.5);   // the message about the comparison leaves
    NSArray<MGJob *> *jobs = ShowTransfers();
    Shot(@"03-transfers");
    EndTransfers(jobs);

    // Search, synchronization, conflict, sites, duplicates, differences
    [app.left focusList];
    Send(@"search:");
    Type(0, @"*.jpg");
    [ButtonNamed(Sheet().contentView, @"Search") performClick:nil];
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    UNTIL(grid.rows.count >= 8);
    Shot(@"10-search");
    CloseSheet();
    Send(@"syncFolders:");
    UNTIL(Sheet() != nil);
    Wait(0.6);
    Shot(@"11-sync");
    CloseSheet();
    Select(app.left, @[@"Trip", @"Budget.xlsx", @"Notes.md"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    Shot(@"12-conflict");
    CloseSheet();
    DemoSites();
    OpenSites();
    Shot(@"15-ftp-sites");
    CloseSheet();
    ServerShot(^{ Shot(@"28-server-panel"); });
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
    __block NSWindow *w = DemoText();
    ShotOf(w, @"14-editor");
    Drop(w);
    w = DemoFilm(21);
    [w setContentSize:NSMakeSize(1120, 630)];
    [PlayerOf(w) togglePlay];
    [PlayerOf(w) peek:0.7];
    Wait(0.8);
    ShotOf(w, @"09-player");
    [w performClose:nil];
    UNTIL(!w.visible);

    // The first start
    NSSet *before = MGDirectory.allowedFolders;
    MGDirectory.allowedFolders = NSSet.set;
    [app askForFolders:DemoFolders() now:NO read:^BOOL(NSString *path) { return YES; } then:nil];
    UNTIL(Sheet() != nil);
    Shot(@"13-folder-access");
    CloseSheet();
    MGDirectory.allowedFolders = before;

    Look(@"Light");
    Send(@"togglePreview:");
    Select(app.left, @[@"Mountains.jpg"]);
    Wait(1);
    Shot(@"04-light-preview");
    // Files that are only in the cloud
    for (MGItem *it in app.left.items) it->inCloud = [@[@"Interview.mov", @"release.zip", @"Podcast.mp3"] containsObject:it->name];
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
    MGDemoPhone *phone = [MGDemoPhone new];
    [phone fill];
    ((MGSidebar *)[app valueForKey:@"sidebar"]).phones = @[phone];
    NSArray<MGJob *> *copies = ShowTransfers();
    for (MGJob *job in copies) { job.symbol = @"iphone"; job.moves = NO; }
    ((NSTextField *)Find(app.queue, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue hasPrefix:@"Move: "]; })).stringValue = @"Copy: Photos → Backup";
    copies[0].problem = MGPhoneMessage(MGPhoneAway);
    Wait(0.4);
    Shot(@"08-phone-away");
    EndTransfers(copies);
    [app photosFrom:phone];
    ShowRoom(300LL << 30);
    ShotOf(PhoneWindow(), @"07-phone");
    [PhoneWindow() performClose:nil];
    // The same phone in a panel
    MGPhoneSpace *space = [[MGPhoneSpace alloc] initWithSource:phone];
    [MGSpaces add:space];
    NSString *folder = app.left.path;
    [app.left go:P(space.key, @"DCIM/Camera")];
    UNTIL(app.left.items.count > 1000);
    [app.left focusList];
    Wait(0.5);
    Shot(@"27-phone-panel");
    [app.left go:folder];
    Wait(0.3);
    ((MGSidebar *)[app valueForKey:@"sidebar"]).phones = @[];

    [app.left go:P(left, @"Trip")];
    UNTIL([app.left.path hasSuffix:@"Trip"]);
    [app.left selectMatching:^BOOL(MGItem *it) { return YES; }];
    Send(@"multiRename:");
    Type(0, @"DSC_");
    Type(1, @"");
    Type(2, @"Alps_[C]_");
    Shot(@"05-multi-rename");
    Press(@"Cancel");
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    Send(@"help:");
    [MGHelp open:@"editor"];
    Wait(0.5);   // a new window is empty until it has been drawn
    ShotOf(WindowTitled(@"MarGib Files Help"), @"24-help");
    [WindowTitled(@"MarGib Files Help") performClose:nil];

    // Music, with the sound off but the bars of the real player. Written now, so that it is in no list of the other pictures.
    NSString *song = [left.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Alex/Evening Tide.m4a"];
    MakeSong(song);
    [MGLook open:song];
    UNTIL((w = WindowTitled(song.lastPathComponent)) != nil);
    MGPlayer *music = PlayerOf(w);
    ((AVPlayer *)[music valueForKey:@"player"]).volume = 0;
    UNTIL([[music valueForKey:@"ready"] boolValue]);
    [w setContentSize:NSMakeSize(860, 484)];
    Wait(9.4);   // the bars need music before them, and the end of the piece is quiet
    ShotOf(w, @"26-sound");
    [w performClose:nil];
    UNTIL(!w.visible);
    [NSFileManager.defaultManager removeItemAtPath:song error:nil];
    if (NSProcessInfo.processInfo.environment[@"MG_SHOTS"]) ThemesPicture();
    if (NSProcessInfo.processInfo.environment[@"MG_THEMES"]) for (NSString *theme in MGTheme.names) {
        Look(theme);
        Select(app.left, @[@"Mountains.jpg"]);
        Shot([@"theme-" stringByAppendingString:theme]);
        for (MGItem *it in app.left.items) it->marked = [@[@"Budget.xlsx", @"backup.sh"] containsObject:it->name];
        Send(@"comparePanels:"); Wait(0.3);
        Shot([NSString stringWithFormat:@"theme-%@-compare", theme]);
        Send(@"comparePanels:");
        for (MGItem *it in app.left.items) it->marked = NO;
        Send(@"settings:"); Wait(0.3);
        ShotOf(app.settingsWindow, [NSString stringWithFormat:@"theme-%@-settings", theme]);
        [app.settingsWindow performClose:nil];
        Send(@"multiRename:"); Wait(0.3);
        Shot([NSString stringWithFormat:@"theme-%@-sheet", theme]);
        CloseSheet();
    }
    Look(@"Dark Ocean");
}

/// Every window and dialog in one theme, to look through them.
static void WindowShots(NSString *theme) {
    Look(theme);
    __block int number = 0;
    void (^shot)(NSWindow *) = ^(NSWindow *w) { Wait(0.4); ShotOf(w, [NSString stringWithFormat:@"%@-%02d", theme, ++number]); };
    void (^sheet)(NSString *) = ^(NSString *command) {
        [app.left focusList];
        Send(command);
        UNTIL(Sheet() != nil);
        shot(Sheet());
        CloseSheet();
    };
    [app setValue:@NO forKeyPath:@"commandRow.hidden"];
    Select(app.left, @[@"Mountains.jpg"]);
    Send(@"togglePreview:");
    Key('m', 0);
    shot(app.window);
    Key(27, 0);
    Select(app.left, @[@"Notes.md"]);
    shot(app.window);
    Send(@"togglePreview:");
    [app setValue:@YES forKeyPath:@"commandRow.hidden"];
    for (NSString *command in @[@"search:", @"syncFolders:", @"siteManager:", @"findDuplicates:", @"multiRename:", @"shortcuts:"]) sheet(command);
    Select(app.left, @[@"Notes.md"]);
    Select(app.right, @[@"Notes.md"]);
    for (NSString *command in @[@"diffFiles:", @"copyToOther:", @"newFolder:", @"rename:", @"pack:"]) {
        if (![NSApp targetForAction:NSSelectorFromString(command)] && ![app respondsToSelector:NSSelectorFromString(command)]) { printf("no %s\n", command.UTF8String); continue; }
        [app.left focusList];
        Send(command);
        Wait(0.5);
        if (!Sheet()) { printf("no sheet for %s\n", command.UTF8String); Key(27, 0); continue; }
        shot(Sheet());
        CloseSheet();
    }
    MGAsk(app.window, @"Delete 3 items?", @"This cannot be undone.", @[@"Delete", L(@"Cancel")], YES, nil);
    shot(Sheet());
    CloseSheet();
    __block NSWindow *w = DemoText();
    shot(w);
    [w performClose:nil];
    w = DemoFilm(21);
    [(MGLook *)w.windowController say:@"Continued at 0:21" button:@"From the Beginning" run:^{}];
    [PlayerOf(w) peek:0.7];
    shot(w);
    [w performClose:nil];
    [MGLook open:P(left, @"Podcast.mp3")];
    UNTIL((w = WindowTitled(@"Podcast.mp3")) != nil);
    shot(w);
    [w performClose:nil];
    Send(@"help:");
    shot(WindowTitled(@"MarGib Files Help"));
    [WindowTitled(@"MarGib Files Help") performClose:nil];
}

/// The windows that are compared with those of Windows and Ubuntu, with their sizes in points.
static void CompareShots(void) {
    MGLanguage.current = @"pl";
    NSMutableArray *sites = [NSMutableArray array];
    for (NSArray *row in @[@[@"Build server", @"SFTP", @"build.example.com", @22], @[@"Company website", @"FTP", @"ftp.example.com", @21], @[@"Photo archive", @"SFTP", @"files.example.com", @22]]) {
        MGSite *s = [MGSite new];
        s.name = row[0]; s.protocol = row[1]; s.host = row[2]; s.port = [row[3] integerValue]; s.user = @"alex"; s.path = @"/";
        [sites addObject:s];
    }
    MGSite.saved = sites;
    app.showsCommandLine = YES;
    for (NSArray *look in @[@[@"Light", @"light"], @[@"Dark Ocean", @"ocean"]]) {
        Look(look[0]);
        __block int number = 0;
        void (^shot)(NSWindow *, NSString *) = ^(NSWindow *w, NSString *name) {
            ShotOf(w, [NSString stringWithFormat:@"mac-%@-%d-%@", look[1], ++number, name]);
            printf("size %s %.0f × %.0f\n", name.UTF8String, w.frame.size.width, w.frame.size.height);
        };
        void (^sheet)(NSString *, NSString *) = ^(NSString *command, NSString *name) { Send(command); UNTIL(Sheet() != nil); shot(Sheet(), name); CloseSheet(); };
        Select(app.left, @[@"Report 2026.pdf"]);
        shot(app.window, @"okno");
        Send(@"settings:");
        shot(Settings(), @"ustawienia");
        CloseSettings();
        Select(app.left, @[@"Trip", @"Budget.xlsx", @"Notes.md"]);
        sheet(@"copyToOther:", @"konflikty");
        [app.left focusList];
        Send(@"search:");
        Type(0, @"*.jpg");
        [ButtonNamed(Sheet().contentView, L(@"Search")) performClick:nil];
        MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
        UNTIL(grid.rows.count >= 9);
        shot(Sheet(), @"szukanie");
        CloseSheet();
        [app.left go:P(left, @"Trip")];
        UNTIL([app.left.path hasSuffix:@"Trip"] && app.left.items.count > 8);
        [app.left selectMatching:^BOOL(MGItem *it) { return YES; }];
        Send(@"multiRename:");
        Type(0, @"DSC_"); Type(2, @"Alps_[C]_");
        shot(Sheet(), @"wiele-nazw");
        CloseSheet();
        [app.left go:left];
        UNTIL([app.left.path isEqualToString:left] && Shows(app.left, @"Notes.md"));
        [app.left focusList];
        sheet(@"syncFolders:", @"synchronizacja");
        sheet(@"findDuplicates:", @"duplikaty");
        Send(@"siteManager:");
        UNTIL(Sheet() != nil);
        grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
        [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        shot(Sheet(), @"serwery");
        CloseSheet();
    }
    MGLanguage.current = @"en";
}

#pragma mark Pictures of the manual

/// The next picture of the series `name`: the upper part of `view`, or the whole window. All pictures of a
/// series are `size` large; what is round or missing at the edges gets the colour of the window.
static void HelpShot(NSWindow *window, NSView *view, NSSize size, NSString *name) {
    NSString *folder = P(NSProcessInfo.processInfo.environment[@"MG_HELP"], name);
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *file = [NSString stringWithFormat:@"%@/%lu", folder, (unsigned long)[MGLanguage.codes indexOfObject:MGLanguage.current]];
    ShotOf(window, file);
    file = [file stringByAppendingString:@".png"];
    NSBitmapImageRep *all = (NSBitmapImageRep *)[NSBitmapImageRep imageRepWithContentsOfFile:file];
    CGFloat scale = all.pixelsWide / window.frame.size.width;
    NSRect from = view ? [view convertRect:view.bounds toView:nil] : (NSRect){ NSZeroPoint, window.frame.size };
    if (from.size.width > size.width) printf("%s %s: %.0f wide\n", MGLanguage.current.UTF8String, name.UTF8String, from.size.width);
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

/// The changes of a web site.
static NSWindow *DemoGit(void) {
    NSString *blog = P(home, @"Sites/blog");
    if (!Exists(blog)) {
        MakeBlog(blog.stringByDeletingLastPathComponent);
        GitIn(blog, @"remote set-url origin https://github.com/alex/blog.git");
        GitIn(blog, @"config user.name Alex");
        GitIn(blog, @"config user.email alex@example.com");
    }
    MGGitRepo *repo = [MGGitRepo with:[MGGitLook at:blog]];
    [repo refresh:nil];
    UNTIL(repo.status.changes.count == 5);
    NSWindow *w = [MGGitWindow open:repo page:MGGitPageChanges path:@"index.html"].window;
    [w setContentSize:NSMakeSize(1160, 640)];
    MGDiffView *diff = Find([MGGitWindow windowOf:repo].changes.right, ^BOOL(NSView *v) { return [v isKindOfClass:MGDiffView.class]; });
    UNTIL(diff.added == 3);
    return w;
}

/// Two versions of a menu that Git could not join.
static NSWindow *DemoConflict(void) {
    NSString *book = P(home, @"Sites/cookbook");
    if (!Exists(book)) {
        MakeCookbook(book.stringByDeletingLastPathComponent);
        GitIn(book, @"merge -q summer");
    }
    MGGitRepo *repo = [MGGitRepo with:[MGGitLook at:book]];
    [repo refresh:nil];
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageConflicts path:@"menu.js"];
    [git.window setContentSize:NSMakeSize(1160, 640)];
    UNTIL(git.page == MGGitPageConflicts && git.conflicts.open == 3 && !git.isBusy);
    git.conflicts.list.selected = 1;
    git.conflicts.list.chosen();
    UNTIL(git.conflicts.result != nil);
    Wait(0.5);
    return git.window;
}

/// Every picture in one language.
static void ServersHelpShot(void) {
    OpenSites();
    HelpShot(Sheet(), nil, NSMakeSize(740, 450), @"servers");
    CloseSheet();
}
/// A folder of a repository, its changes, its history and a conflict.
static void GitShots(void) {
    NSWindow *w = DemoGit();
    ShotOf(w, @"30-git-changes");
    [w close];
    [app.left go:P(home, @"Sites/blog")];
    UNTIL([app.left.path hasSuffix:@"blog"] && Row(app.left, @"index.html") && Row(app.left, @"index.html")->sign);
    Select(app.left, @[@"index.html"]);
    Wait(0.5);
    Shot(@"29-git-folder");
    NSString *shop = P(home, @"Sites/shop");
    if (!Exists(shop)) MakeHistory(shop.stringByDeletingLastPathComponent);
    MGGitRepo *repo = [MGGitRepo with:[MGGitLook at:shop]];
    [repo refresh:nil];
    UNTIL(repo.status);
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageHistory path:nil];
    [git.window setContentSize:NSMakeSize(1160, 640)];
    UNTIL(git.history.list.count > 5);
    git.history.list.selected = 3;
    git.history.list.chosen();
    Wait(1);
    ShotOf(git.window, @"31-git-history");
    [git.window close];
    w = DemoConflict();
    ShotOf(w, @"32-git-conflict");
    [w close];
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
}

static void ConflictHelpShot(void) {
    NSWindow *w = DemoConflict();
    HelpShot(w, nil, NSMakeSize(1160, 640), @"merge");
    [w close];
}

static void GitHelpShots(void) {
    NSWindow *w = DemoGit();
    HelpShot(w, nil, NSMakeSize(1160, 640), @"git");
    [w close];
    ConflictHelpShot();
}
static void TakeHelpPictures(NSString *code) {
    MGLanguage.current = code;
    Look(@"Dark");
    if (NSProcessInfo.processInfo.environment[@"MG_SERVERS"]) { ServersHelpShot(); return; }
    if (NSProcessInfo.processInfo.environment[@"MG_GIT"]) { GitHelpShots(); return; }
    Select(app.left, @[@"Report 2026.pdf"]);
    HelpShot(app.window, nil, NSMakeSize(1120, 640), @"window");
    PretendUpdate(MGUpdateAvailable);
    HelpShot(app.window, app.left.superview.superview, NSMakeSize(950, 150), @"update");
    PretendUpdate(MGUpdateNone);
    Send(@"comparePanels:");
    Wait(3.5);
    HelpShot(app.window, app.left.superview, NSMakeSize(942, 542), @"compare");
    Send(@"comparePanels:");
    Wait(3.5);
    NSArray<MGJob *> *jobs = ShowTransfers();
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
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    UNTIL(grid.rows.count >= 8);
    HelpShot(Sheet(), nil, NSMakeSize(920, 600), @"search");
    CloseSheet();
    Select(app.left, @[@"Trip", @"Budget.xlsx", @"Notes.md"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    HelpShot(Sheet(), nil, NSMakeSize(820, 392), @"conflict");
    CloseSheet();
    ServersHelpShot();
    MGDemoPhone *phone = [MGDemoPhone new];
    [phone fill];
    [app photosFrom:phone];
    ShowRoom(300LL << 30);
    HelpShot(PhoneWindow(), nil, NSMakeSize(720, 566), @"phone");
    [PhoneWindow() performClose:nil];
    [app.left go:P(left, @"Trip")];
    UNTIL([app.left.path hasSuffix:@"Trip"]);
    [app.left selectMatching:^BOOL(MGItem *it) { return YES; }];
    Send(@"multiRename:");
    Type(0, @"DSC_");
    Type(1, @"");
    Type(2, @"Alps_[C]_");
    HelpShot(Sheet(), nil, NSMakeSize(920, 600), @"rename");
    CloseSheet();
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    Send(@"settings:");
    CHECK(Settings().frame.size.width == 820);   // in every language
    HelpShot(Settings(), nil, NSMakeSize(820, 760), @"settings");
    CloseSettings();
    GitHelpShots();
    NSWindow *w = DemoText();
    HelpShot(w, nil, NSMakeSize(860, 520), @"editor");
    Drop(w);
    w = DemoFilm(21);
    [w setContentSize:NSMakeSize(860, 484)];
    [PlayerOf(w) togglePlay];
    [PlayerOf(w) seekTo:21 exact:YES];
    [PlayerOf(w) peek:0.7];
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
    for (NSString *code in MGLanguage.codes) TakeHelpPictures(code);
}

#pragma mark Animation

enum { FilmWidth = 1200, FilmHeight = 800 };
static NSString *caption, *captionKey;
static NSMutableString *filmList;
static int filmCount;
static double filmLast;
static BOOL filmHeld;   // the last picture stays while a window gets ready

static NSDictionary *Written(CGFloat size, NSFontWeight weight, NSColor *color) { return @{ NSFontAttributeName: [NSFont systemFontOfSize:size weight:weight], NSForegroundColorAttributeName: color }; }

/// One picture: the window with its sheets on a quiet background, below it what is being shown and the key for it.
static void Frame(NSString *folder) {
    if (filmHeld) return;
    CGImageRef (*capture)(CGRect, CFArrayRef, uint32_t) = dlsym(RTLD_DEFAULT, "CGWindowListCreateImageFromArray");
    NSMutableArray<NSNumber *> *mine = [NSMutableArray array];
    for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID)))
        if ([w[@"kCGWindowOwnerPID"] intValue] == getpid() && [w[@"kCGWindowLayer"] intValue] <= 0) [mine addObject:w[@"kCGWindowNumber"]];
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
    NSString *folder = NSProcessInfo.processInfo.environment[@"MG_FILM"];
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
    Select(app.left, @[@"Trip", @"Budget.xlsx", @"Notes.md"]);
    Send(@"copyToOther:"); Wait(2.2);
    CloseSheet();
    Say(nil, @"Transfers with speed and time left");
    NSArray<MGJob *> *jobs = ShowTransfers(); Wait(0.6);
    EndTransfers(jobs);
    Say(@"⇧⌘M", @"Rename many files, with a preview");
    [app.left go:P(left, @"Trip")]; Wait(0.4);
    [app.left selectMatching:^BOOL(MGItem *it) { return YES; }];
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
    filmHeld = YES;   // black until the first picture of the film is there
    NSWindow *w = DemoFilm(20);
    [w setContentSize:NSMakeSize(860, 484)];
    [w setFrameOrigin:NSMakePoint(NSMidX(app.window.frame) - w.frame.size.width / 2, NSMidY(app.window.frame) - w.frame.size.height / 2)];
    Wait(0.8);
    filmHeld = NO;
    Wait(2.6);
    [w performClose:nil]; Wait(0.4);
    Say(@"F4", @"Code in colours, find and replace");
    w = DemoText();
    [w setFrameOrigin:NSMakePoint(NSMidX(app.window.frame) - w.frame.size.width / 2, NSMidY(app.window.frame) - w.frame.size.height / 2)];
    Wait(1.4);
    [(MGEditor *)w.windowController replaceAll]; Wait(1.4);
    Drop(w); Wait(0.3);
    Say(nil, @"Fifteen themes, light and dark");
    for (NSString *theme in @[@"Samurai", @"Sakura", @"Sahara", @"Matrix", @"Dark Ocean"]) {
        [MGTheme use:theme]; [app rebuild];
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
