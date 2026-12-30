// The pictures of the page "See how it looks": four windows in every theme and language, all 2560 × 1520 pixels. The other systems make the
// same ones with the same files. Part of UITests.m; `./build.sh page-pictures [languages] [themes] [windows]` runs it.

static NSString *PageTheme(NSString *slug) {   // "ocean" for "Dark Ocean"
    NSDictionary *others = @{ @"ocean": @"Dark Ocean", @"contrast": @"High Contrast" };
    for (NSString *n in MGTheme.names) if ([n caseInsensitiveCompare:others[slug] ?: slug] == NSOrderedSame) return n;
    for (NSString *n in MGTheme.names) if ([n.lowercaseString containsString:slug]) return n;
    return nil;
}

/// What is round at the corners gets the colour of the window beside it.
static void PageShot(NSWindow *w, NSString *name) {
    [w displayIfNeeded];
    Wait(0.7);
    NSBitmapImageRep *all = PictureOf(w);
    CHECK(all.pixelsWide == 2560 && all.pixelsHigh == 1520);
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:all.pixelsWide pixelsHigh:all.pixelsHigh bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep = [rep bitmapImageRepByRetaggingWithColorSpace:NSColorSpace.sRGBColorSpace];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    const NSInteger wide = all.pixelsWide, high = all.pixelsHigh, r = 60;
    for (int right = 0; right < 2; right++) for (int low = 0; low < 2; low++) {
        [[all colorAtX:right ? wide - r : r y:low ? high - 8 : 8] set];
        NSRectFill(NSMakeRect(right ? wide / 2 : 0, low ? 0 : high / 2, wide / 2, high / 2));
    }
    CGContextDrawImage(NSGraphicsContext.currentContext.CGContext, CGRectMake(0, 0, wide, high), all.CGImage);
    [NSGraphicsContext restoreGraphicsState];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(NSProcessInfo.processInfo.environment[@"MG_SHOTS"], [name stringByAppendingString:@".png"]) atomically:YES];
}

static void PageWindow(NSWindow *w) { [w setFrame:NSMakeRect(80, 80, 1280, 760) display:YES]; }

/// The kind of a file comes from macOS in the language of the Mac; the tests have only English. These are its own words.
static NSString *PageKind(void) {
    return @{ @"pl": @"Obraz JPEG", @"de": @"JPEG-Bild", @"fr": @"Image JPEG", @"es": @"Imagen JPEG", @"it": @"Immagine JPEG", @"pt": @"Imagem JPEG", @"nl": @"JPEG-afbeelding", @"cs": @"Obrázek JPEG",
              @"uk": @"Зображення JPEG", @"ja": @"JPEGイメージ", @"zh-Hans": @"JPEG图像", @"ko": @"JPEG 이미지" }[MGLanguage.current] ?: @"JPEG image";
}
/// The pages show the pictures longer than this version is the newest one.
static void NoVersion(void) {
    NSView *version = Find(app.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title hasPrefix:@"MarGib Files "]; });
    CHECK(version != nil);
    version.hidden = YES;
}
static void PageMain(NSString *name) {
    [app.left focusList];
    Select(app.left, @[@"Mountains.jpg"]);
    __block NSTextField *kind;
    UNTIL((kind = Find(app.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue isEqualToString:@"JPEG image"]; })) != nil);
    kind.stringValue = PageKind();
    NoVersion();
    PageShot(app.window, name);
}
static void PageGit(NSString *name) {
    MGGitRepo *repo = [MGGitRepo with:[MGGitLook at:P(home, @"Documents/Website")]];
    [repo refresh:nil];
    UNTIL(repo.status.changes.count == 3);
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageChanges path:@"style.css"];
    PageWindow(git.window);
    MGDiffView *diff = Find(git.changes.right, ^BOOL(NSView *v) { return [v isKindOfClass:MGDiffView.class]; });
    UNTIL(diff.added > 3 && !git.isBusy);
    PageShot(git.window, name);
    [git.window close];
}
static void PageEditor(NSString *name) {
    NSWindow *w = TextWindow(P(home, @"Documents/Code/report.py"), YES);
    PageWindow(w);
    MGEditor *e = w.windowController;
    [e showBar:NO];
    [[e valueForKey:@"what"] setStringValue:@"total"];
    [e search:YES];
    [w makeFirstResponder:nil];
    PageShot(w, name);
    Drop(w);
}
static void PageMedia(NSString *name) {
    NSWindow *w = DemoFilm(42);
    PageWindow(w);
    if (((AVPlayer *)[PlayerOf(w) valueForKey:@"player"]).rate) [PlayerOf(w) togglePlay];
    [PlayerOf(w) seekTo:42 exact:YES];
    Wait(0.8);
    PageShot(w, name);
    [w performClose:nil];
    UNTIL(!w.visible);
}

static void TakePagePictures(void) {
    LookLikeDemo();
    LookActive();
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:@"each" forKey:@"toolbarColor"];
    PageWindow(app.window);
    NSArray<NSString *> *(^words)(NSString *, NSString *) = ^(NSString *key, NSString *usual) {
        NSString *given = NSProcessInfo.processInfo.environment[key];
        return [given.length ? given : usual componentsSeparatedByString:@","];
    };
    NSArray *themes = words(@"MG_PAGE_THEMES", @"light,samurai,bamboo,sakura,sepia,fjord,lavender,dark,ocean,dracula,solarized,contrast,matrix,orange,sahara");
    NSArray *windows = words(@"MG_PAGE_WINDOWS", @"main,git,editor,media");
    NSArray *languages = words(@"MG_PAGE_LANGUAGES", @"pl,en,de,fr,es,it,pt,nl,cs,uk,ja,zh,ko");
    if ([windows containsObject:@"server"]) {   // for the front page, in one theme
        DemoSites();
        ServerShot(^{
            for (NSString *code in languages) {
                MGLanguage.current = [code isEqualToString:@"zh"] ? @"zh-Hans" : code;
                Look(@"Dark Ocean");
                [app.right focusList];
                NoVersion();
                PageShot(app.window, [@"server-" stringByAppendingString:code]);
            }
        });
        MGSite.saved = @[];
    }
    BOOL preview = NO;
    [MGProjects.shared add:P(home, @"Documents/Website")];   // in the sidebar of the first picture too
    Wait(1.5);
    for (NSString *code in languages) {
        MGLanguage.current = [code isEqualToString:@"zh"] ? @"zh-Hans" : code;
        for (NSString *slug in themes) @autoreleasepool {
            NSString *theme = PageTheme(slug);
            CHECK(theme != nil);
            Look(theme);
            if (!preview) { Send(@"togglePreview:"); preview = YES; }
            for (NSString *what in windows) {
                NSString *name = [NSString stringWithFormat:@"macos-%@-%@-%@", what, slug, code];
                if ([what isEqualToString:@"main"]) PageMain(name);
                else if ([what isEqualToString:@"git"]) PageGit(name);
                else if ([what isEqualToString:@"editor"]) PageEditor(name);
                else if ([what isEqualToString:@"media"] && [slug isEqualToString:@"dark"]) PageMedia(name);   // a film is dark in every theme
            }
        }
    }
}
