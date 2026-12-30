// The window for pictures, films and music.
#import <ImageIO/ImageIO.h>

static void MakePicture(NSString *path, int w, int h, NSString *day) {
    NSBitmapImageRep *r = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:w pixelsHigh:h bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [NSGraphicsContext saveGraphicsState];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:r];
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithHue:(path.lastPathComponent.hash % 100) / 100.0 saturation:0.6 brightness:0.9 alpha:1] endingColor:NSColor.darkGrayColor] drawInRect:NSMakeRect(0, 0, w, h) angle:60];
    [NSGraphicsContext restoreGraphicsState];
    CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], [path.pathExtension isEqualToString:@"png"] ? CFSTR("public.png") : CFSTR("public.jpeg"), 1, NULL);
    NSDictionary *what = day ? @{ (id)kCGImagePropertyExifDictionary: @{ (id)kCGImagePropertyExifDateTimeOriginal: day, (id)kCGImagePropertyExifFNumber: @2.8 }, (id)kCGImagePropertyTIFFDictionary: @{ (id)kCGImagePropertyTIFFModel: @"Camera X" },
        (id)kCGImagePropertyGPSDictionary: @{ (id)kCGImagePropertyGPSLatitude: @35.3, (id)kCGImagePropertyGPSLatitudeRef: @"N", (id)kCGImagePropertyGPSLongitude: @25.1, (id)kCGImagePropertyGPSLongitudeRef: @"E" } } : @{};
    CGImageDestinationAddImage(to, r.CGImage, (__bridge CFDictionaryRef)what);
    CGImageDestinationFinalize(to);
    CFRelease(to);
}

static void LookKey(unichar c, NSEventModifierFlags flags) {
    NSWindow *w = MGLook.current.window;
    NSString *s = [NSString stringWithCharacters:&c length:1];
    NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:w.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0];
    if (flags & NSEventModifierFlagCommand) [w performKeyEquivalent:e]; else [w sendEvent:e];
}
static NSString *LookName(void) { return ({ MGItem *it = MGLook.current.list.current.item; it ? it->name : @""; }); }
static BOOL Looks(NSString *name) { return [LookName() isEqualToString:name] && MGLook.current.media != nil; }
/// The keyboard is in the field with the name.
static BOOL InName(void) { MGLook *l = MGLook.current; return l.bar.naming && l.bar.naming.field.currentEditor && l.window.firstResponder == l.bar.naming.field.currentEditor; }
/// What a person types replaces what is marked.
static void Write(NSString *text) {
    NSTextView *e = (NSTextView *)MGLook.current.bar.naming.field.currentEditor;
    [e insertText:text replacementRange:e.selectedRange];
}
static void Do(SEL command) { [(NSTextView *)MGLook.current.bar.naming.field.currentEditor doCommandBySelector:command]; }
static void CloseLook(void) {
    NSWindow *w = MGLook.current.window;
    [w performClose:nil];
    UNTIL(!w.visible && !MGLook.current);
}

@interface MGLook (Lost)
- (void)lost;
@end
static void TestLook(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *folder = P(left, @"look"), *other = P(right, @"kept");
    for (NSString *p in @[folder, other]) [fm createDirectoryAtPath:p withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 1; i <= 6; i++) MakePicture(P(folder, ([NSString stringWithFormat:@"img%d.jpg", i])), 1600, 1000 + i, @"2026:07:04 10:20:30");
    MakePicture(P(folder, @"z.png"), 300, 200, nil);
    [@"x" writeToFile:P(folder, @"a notes.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"changes" writeToFile:P(folder, @"img2.xmp") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [app.right go:other];
    [app.left go:folder];
    UNTIL(Shows(app.left, @"z.png") && [app.right.path isEqualToString:other]);
    [app.left sortBy:MGSortName];
    if (![app.left.items[2]->name isEqualToString:@"img1.jpg"]) [app.left sortBy:MGSortName];

    // Space opens the picture with the others of its kind, in the order of the panel.
    Select(app.left, @[@"img1.jpg"]);
    Send(@"view:");
    UNTIL(Looks(@"img1.jpg"));
    __block MGLook *look = MGLook.current;
    CHECK(look.list.files.count == 7 && look.list.kind == MGKindImage);
    CHECK([look.bar.counter.stringValue isEqualToString:@"1 of 7"] && look.bar.steps && !look.bar.back.enabled);
    CHECK(look.showsSide && !look.side.hidden && look.side.frame.size.width == 252);
    CHECK([look.bar.facts[0] isEqualToString:@"1600 × 1001"]);
    UNTIL([look.side pictureOf:P(folder, @"img3.jpg")] != NULL);
    [look.window layoutIfNeeded];
    CheckFits(look.window.contentView, @"pictures");
    ShotOf(look.window, @"look pictures");

    // Every way to go on. The panel follows, and its marks stay as they were.
    LookKey('n', 0);
    UNTIL(Looks(@"img2.jpg") && [app.left.cursor->name isEqualToString:@"img2.jpg"]);
    LookKey(NSRightArrowFunctionKey, 0); CHECK([LookName() isEqualToString:@"img3.jpg"]);
    LookKey(NSRightArrowFunctionKey, NSEventModifierFlagCommand); CHECK([LookName() isEqualToString:@"img4.jpg"]);
    LookKey('b', 0); LookKey(NSPageUpFunctionKey, 0); CHECK([LookName() isEqualToString:@"img2.jpg"]);
    LookKey(NSEndFunctionKey, 0); CHECK([LookName() isEqualToString:@"z.png"] && !look.bar.next.enabled);
    LookKey('n', 0); CHECK([LookName() isEqualToString:@"z.png"]);
    LookKey(NSHomeFunctionKey, 0); CHECK([LookName() isEqualToString:@"img1.jpg"]);
    [look.bar.next performClick:nil]; UNTIL(Looks(@"img2.jpg"));
    {   // the keys of another alphabet
        NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"т" charactersIgnoringModifiers:@"т" isARepeat:NO keyCode:45];
        CHECK([look key:e] && [LookName() isEqualToString:@"img3.jpg"]);
        e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil characters:@"и" charactersIgnoringModifiers:@"и" isARepeat:NO keyCode:11];
        CHECK([look key:e] && [LookName() isEqualToString:@"img2.jpg"]);
    }
    // Going past many files opens only the last.
    for (int i = 0; i < 4; i++) LookKey('n', 0);
    CHECK([LookName() isEqualToString:@"img6.jpg"] && !look.here);
    UNTIL(Looks(@"img6.jpg"));
    look.side.table.selected = 3;
    look.side.picked(3);
    UNTIL(Looks(@"img4.jpg"));

    // Larger, smaller, turned.
    double fits = look.picture.scale;
    LookKey('+', 0); CHECK(look.picture.scale > fits && !look.picture.fitted);
    LookKey('0', 0); CHECK(fabs(look.picture.scale - fits) < 0.001 && look.picture.fitted);
    LookKey('r', 0); CHECK(look.picture.turns % 4 == 1);
    LookKey('n', 0); UNTIL(Looks(@"img5.jpg")); CHECK(look.picture.turns == 0);

    // The column, and the details with the place only when it is asked for.
    LookKey('l', 0); [look.window layoutIfNeeded]; CHECK(look.side.hidden && [d objectForKey:@"lookSidePictures"] && !look.showsSide);
    LookKey('i', NSEventModifierFlagCommand); [look.window layoutIfNeeded];
    CHECK(!look.side.hidden && look.side.showsDetails);
    UNTIL(look.media != nil);
    NSString *(^words)(void) = ^{ return AllTexts(look.window); };
    CHECK([words() containsString:@"Camera X"] && ![words() containsString:@"25."]);
    [ButtonNamed(look.side, @"Show") performClick:nil];
    CHECK([words() containsString:@"25."]);
    Wait(0.1);
    [look.window layoutIfNeeded];
    CheckFits(look.window.contentView, @"details");
    ShotOf(look.window, @"look details");
    look.side.showsDetails = NO;

    // Files that come go to the end, those that go disappear.
    MakePicture(P(folder, @"a new.jpg"), 200, 200, nil);
    [fm removeItemAtPath:P(folder, @"z.png") error:nil];
    UNTIL(look.list.files.count == 7 && [look.list.files.lastObject.item->name isEqualToString:@"a new.jpg"]);
    CHECK([LookName() isEqualToString:@"img5.jpg"]);
    [fm removeItemAtPath:P(folder, @"img5.jpg") error:nil];
    UNTIL(look.message && [words() containsString:@"This file is not here any more."]);
    LookKey('n', 0);
    UNTIL(Looks(@"img6.jpg")); CHECK(look.list.files.count == 6 && !look.message);
    [fm removeItemAtPath:P(folder, @"a new.jpg") error:nil];
    UNTIL(look.list.files.count == 5);

    // A new name: the ending is not in the field, the companion goes along, and one Undo brings both back.
    [look goTo:1];
    UNTIL(Looks(@"img2.jpg"));
    LookKey(NSF2FunctionKey, 0);
    CHECK(InName() && [look.bar.naming.field.stringValue isEqualToString:@"img2"] && look.bar.naming.field.currentEditor.selectedRange.length == 4);
    UNTIL(!look.bar.naming.along.hidden);
    CHECK(InName() && look.bar.naming.along.state == NSControlStateValueOn);
    [look.window layoutIfNeeded];
    CheckFits(look.window.contentView, @"new name");
    ShotOf(look.window, @"look new name");
    Write(@"Kreta");
    Do(@selector(insertNewline:));
    UNTIL([LookName() isEqualToString:@"Kreta.jpg"] && !look.bar.naming);
    CHECK(Exists(P(folder, @"Kreta.jpg")) && Exists(P(folder, @"Kreta.xmp")) && !Exists(P(folder, @"img2.jpg")));
    CHECK(look.list.index == 1 && look.picture.scale > 0 && [look.bar.said isEqualToString:@"Renamed: Kreta.jpg"]);
    UNTIL([app.left.cursor->name isEqualToString:@"Kreta.jpg"]);
    CHECK(look.list.index == 1 && look.list.files.count == 5);           // it stays where it was, whatever the order in the panel
    LookKey('n', 0);
    LookKey('z', NSEventModifierFlagCommand);
    UNTIL([LookName() isEqualToString:@"img2.jpg"] && Exists(P(folder, @"img2.xmp")) && !Exists(P(folder, @"Kreta.jpg")));   // and shows the file it is about
    LookKey('z', NSEventModifierFlagCommand | NSEventModifierFlagShift);
    UNTIL([LookName() isEqualToString:@"Kreta.jpg"] && Exists(P(folder, @"Kreta.xmp")));
    LookKey('z', NSEventModifierFlagCommand);
    UNTIL([LookName() isEqualToString:@"img2.jpg"]);

    // Letters that the disk may write in two ways: the same file, once, also after Undo and out of the Trash.
    BOOL (^whole)(void) = ^{ return (BOOL)(look.list.files.count == 5 && !look.message && !look.list.current.gone && look.picture.hasPicture); };
    BOOL (^named)(NSString *) = ^(NSString *n) { return (BOOL)([LookName() compare:n] == NSOrderedSame); };
    LookKey(NSF2FunctionKey, 0);
    Write(@"Wzgórza o świcie");
    // The panel is faster than the window: the old name is gone already, and the new one is not known yet.
    [look lost];
    CHECK(look.message && !look.picture.hasPicture);
    Do(@selector(insertNewline:));
    UNTIL(named(@"Wzgórza o świcie.jpg") && !look.bar.naming);
    UNTIL([app.left.cursor->name compare:@"Wzgórza o świcie.jpg"] == NSOrderedSame);
    UNTIL(whole());
    Wait(0.6);
    CHECK(whole() && look.list.index == 1);
    LookKey(NSF8FunctionKey, 0);
    UNTIL([LookName() isEqualToString:@"img3.jpg"] && look.list.files.count == 4);
    LookKey('z', NSEventModifierFlagCommand);
    UNTIL(named(@"Wzgórza o świcie.jpg") && look.picture.hasPicture);
    Wait(0.6);
    CHECK(whole() && look.list.index == 1);
    LookKey('z', NSEventModifierFlagCommand);
    UNTIL([LookName() isEqualToString:@"img2.jpg"]);
    Wait(0.6);
    CHECK(whole());

    // The way on never shows an empty window: the picture before stays until the next one is there.
    [look goTo:0];
    UNTIL(Looks(@"img1.jpg") && look.picture.hasPicture);
    CALayer *drawn = look.picture.layer.sublayers.firstObject;
    int bare = 0;
    for (int i = 0; i < 4; i++) {
        LookKey('n', 0);
        CHECK(!look.picture.hasPicture || look.list.current.item->size > 400000);
        for (int t = 0; t < 40; t++) { bare += drawn.hidden || !drawn.contents; Wait(0.01); }
        UNTIL(look.here && look.picture.hasPicture);
    }
    CHECK(!bare);
    [look goTo:1];
    UNTIL(Looks(@"img2.jpg"));

    // A name that is taken: the reason, a free one, and nothing is lost.
    LookKey('\r', 0);
    Write(@"img3");
    UNTIL([look.bar.naming.problem isEqualToString:@"There is already a file with this name."]);
    [look.window layoutIfNeeded];
    CheckFits(look.window.contentView, @"name that is taken");
    ShotOf(look.window, @"look taken name");
    Do(@selector(insertNewline:));
    Wait(0.2);
    CHECK(InName() && Exists(P(folder, @"img2.jpg")));
    LookKey('n', 0);                                                       // a letter for the name, not a key of the window
    CHECK(look.bar.naming && look.list.index == 1);
    Do(@selector(cancelOperation:));
    CHECK(!look.bar.naming && [LookName() isEqualToString:@"img2.jpg"]);
    LookKey(NSF2FunctionKey, 0); Write(@"a/b"); CHECK(look.bar.naming.problem.length > 0);
    Do(@selector(cancelOperation:));

    // Tab names one file after the other. The keyboard stays in the name, none is left out, and the last one ends it.
    [look goTo:0];
    UNTIL(Looks(@"img1.jpg"));
    LookKey(NSF2FunctionKey, 0);
    NSUInteger all = look.list.files.count;
    for (NSUInteger i = 0; i < all; i++) {
        CHECK(InName() && look.list.index == i);
        Write([NSString stringWithFormat:@"Trip %lu", i + 1]);
        if (i == 2) [look.bar.naming.saveNext performClick:nil]; else Do(@selector(insertTab:));     // the button does the same
        UNTIL(Exists(P(folder, ([NSString stringWithFormat:@"Trip %lu.jpg", i + 1]))) && (i + 1 == all ? !look.bar.naming : look.list.index == i + 1 && look.bar.naming));
    }
    CHECK(look.list.files.count == all && !look.bar.naming);
    LookKey(NSF2FunctionKey, 0);
    CHECK(look.list.index == all - 1);
    Do(@selector(insertBacktab:));
    UNTIL(InName() && look.list.index == all - 2);                         // Shift and Tab: back, without a change
    Do(@selector(cancelOperation:));
    // Going on with the mouse saves what was written.
    LookKey(NSF2FunctionKey, 0);
    Write(@"Trip four");
    [look goTo:0];
    UNTIL(look.list.index == 0 && Exists(P(folder, @"Trip four.jpg")) && !look.bar.naming);
    for (NSUInteger i = 0; i <= all; i++) { LookKey('z', NSEventModifierFlagCommand); Wait(0.25); }
    UNTIL(Exists(P(folder, @"img1.jpg")) && Exists(P(folder, @"img6.jpg")) && Exists(P(folder, @"img2.xmp")));

    // The Trash, and back to the same place.
    [look goTo:2];
    UNTIL(Looks(@"img3.jpg"));
    LookKey(NSF8FunctionKey, 0);
    UNTIL([LookName() isEqualToString:@"img4.jpg"] && !Exists(P(folder, @"img3.jpg")));
    CHECK(look.list.files.count == all - 1 && [look.bar.said isEqualToString:@"In the Trash: img3.jpg"]);
    LookKey('z', NSEventModifierFlagCommand);
    UNTIL(Looks(@"img3.jpg") && look.list.index == 2 && look.list.files.count == all);

    // Into the other panel, with the companion.
    CHECK([look.bar.other.toolTip containsString:@"kept"]);
    [look goTo:1];
    LookKey(NSF5FunctionKey, 0);
    UNTIL(Exists(P(other, @"img2.jpg")) && Exists(P(other, @"img2.xmp")) && look.bar.said);
    CHECK([LookName() isEqualToString:@"img2.jpg"] && Exists(P(folder, @"img2.jpg")));
    [look goTo:3];
    UNTIL(Looks(@"img4.jpg"));
    LookKey(NSF6FunctionKey, 0);
    UNTIL(Exists(P(other, @"img4.jpg")) && !Exists(P(folder, @"img4.jpg")) && [LookName() isEqualToString:@"img6.jpg"]);
    UNTIL(look.bar.said);
    LookKey('z', NSEventModifierFlagCommand);
    UNTIL(Exists(P(folder, @"img4.jpg")) && [LookName() isEqualToString:@"img4.jpg"] && look.list.index == 3);
    // A question is asked where the user is.
    [look goTo:1];
    UNTIL(Looks(@"img2.jpg"));
    LookKey(NSF6FunctionKey, 0);
    UNTIL(look.window.attachedSheet != nil);
    CHECK(!app.window.attachedSheet);
    [ButtonNamed(look.window.attachedSheet.contentView, @"Cancel") performClick:nil];
    UNTIL(!look.window.attachedSheet && Looks(@"img2.jpg"));

    // A change made elsewhere is not taken back here.
    [app.history record:({ MGAction *a = [MGAction title:@"else"]; [a moved:P(right, @"p") to:P(right, @"q")]; a; })];
    LookKey('z', NSEventModifierFlagCommand);
    CHECK([look.bar.said isEqualToString:@"The last change was made elsewhere. Undo it in the panel."]);

    // The smallest window.
    [look.window setContentSize:look.window.contentMinSize];
    look.showsSide = YES;
    [look.window layoutIfNeeded];
    Wait(0.1);
    CHECK(look.side.hidden);
    CheckFits(look.window.contentView, @"smallest look");
    ShotOf(look.window, @"look small");
    LookKey('l', 0); [look.window layoutIfNeeded];
    CHECK(!look.side.hidden && look.window.frame.size.width >= 760);

    // The same key closes a picture.
    LookKey(' ', 0);
    UNTIL(!MGLook.current);

    // Only the marked ones.
    Select(app.left, @[@"img1.jpg", @"img3.jpg", @"a notes.txt"]);
    Send(@"view:");
    UNTIL(Looks(@"img3.jpg"));                                             // the cursor is on the last one
    look = MGLook.current;
    [look.window layoutIfNeeded];
    CHECK(look.list.files.count == 2 && look.list.chosen && [words() containsString:@"Marked: 2"]);
    LookKey('b', 0); UNTIL(Looks(@"img1.jpg"));
    CHECK(app.left.targets.count == 3);                                     // the marks stay
    [ButtonNamed(look.side, @"Show All") performClick:nil];
    CHECK(look.list.files.count == all && [LookName() isEqualToString:@"img1.jpg"]);
    CloseLook();

    // Films and music. A film that plays goes on under its new name, with its subtitles.
    NSString *film = P(folder, @"Film.mp4");
    MakeFilm(film, 400);
    [@"1\n00:01:40,000 --> 00:01:50,000\nTekst\n" writeToFile:P(folder, @"Film.pl.srt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [fm copyItemAtPath:film toPath:P(folder, @"Later.mp4") error:nil];
    WriteTone(P(folder, @"one.wav"));
    [fm copyItemAtPath:P(folder, @"one.wav") toPath:P(folder, @"two.wav") error:nil];
    UNTIL(Shows(app.left, @"two.wav") && Shows(app.left, @"Later.mp4") && Shows(app.left, @"Film.pl.srt"));
    Select(app.left, @[@"Film.mp4"]);
    Send(@"view:");
    UNTIL(MGLook.current.player.ready);
    look = MGLook.current;
    CHECK(look.list.files.count == 2 && !look.bar.steps && look.player.playing);
    look.player.rate = 1.5; look.player.muted = YES;
    [look.player seekTo:150 exact:YES];
    LookKey(NSF2FunctionKey, 0);
    UNTIL(!look.bar.naming.along.hidden);
    Write(@"Urlop"); Do(@selector(insertNewline:));
    UNTIL(Exists(P(folder, @"Urlop.mp4")) && Exists(P(folder, @"Urlop.pl.srt")) && !look.bar.naming);
    CHECK(look.player.playing && [LookName() isEqualToString:@"Urlop.mp4"]);
    CHECK([[look.player valueForKey:@"position"] doubleValue] >= 149);
    [look.window layoutIfNeeded];
    CheckFits(look.window.contentView, @"film with others");
    ShotOf(look.window, @"look film");
    MGPlayer *before = look.player;
    LookKey('n', 0);
    CHECK(!before.playing && !look.player && [LookName() isEqualToString:@"Later.mp4"]);              // silent at once
    UNTIL(look.player.ready && look.player.playing);
    CHECK(look.player.rate == 1.5 && look.player.muted);
    CHECK([[d dictionaryForKey:@"played"][P(folder, @"Urlop.mp4")] doubleValue] > 149);
    LookKey('b', 0); [look goTo:0];
    LookKey('z', NSEventModifierFlagCommand);
    UNTIL(Exists(film) && [LookName() isEqualToString:@"Film.mp4"]);
    CHECK([[d dictionaryForKey:@"played"][film] doubleValue] > 149);
    Select(app.left, @[@"one.wav"]);
    Send(@"view:");                                                          // the same window
    UNTIL(MGLook.current == look && [LookName() isEqualToString:@"one.wav"] && look.player.ready);
    CHECK(look.list.kind == MGKindAudio && look.list.files.count == 2);
    [look.window setContentSize:NSMakeSize(900, 460)];
    [look.window layoutIfNeeded];
    Wait(0.3);
    CheckFits(look.window.contentView, @"music with others");
    ShotOf(look.window, @"look music");
    NSMenu *more = look.moreMenu;
    CHECK([more itemWithTitle:@"Play One After the Other"] && [more itemWithTitle:@"Copy Path"]);
    [d setBool:YES forKey:@"playOn"];
    [look playerEnded];
    CHECK([LookName() isEqualToString:@"two.wav"]);
    [look playerEnded]; CHECK([LookName() isEqualToString:@"two.wav"]);      // and stops at the end
    [d removeObjectForKey:@"playOn"];

    // A file that is alone has neither a list nor a counter.
    CloseLook();
    [MGLook open:P(folder, @"img1.jpg")];
    UNTIL(Looks(@"img1.jpg"));
    look = MGLook.current;
    [look.window layoutIfNeeded];
    CHECK(look.side.hidden && !look.bar.steps && !look.bar.counter.stringValue.length && look.bar.list.hidden);
    LookKey('i', NSEventModifierFlagCommand); [look.window layoutIfNeeded];
    CHECK(!look.side.hidden && look.side.showsDetails);
    CloseLook();

    // The keyboard is not taken from an empty file or one that is damaged.
    [@"broken" writeToFile:P(folder, @"img0.jpg") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [MGLook open:P(folder, @"img0.jpg")];
    UNTIL(MGLook.current.message != nil);
    LookKey(27, 0);
    UNTIL(!MGLook.current);
    for (NSString *key in @[@"lookSidePictures", @"lookSideFilms", @"lookSideMusic", @"played"]) [d removeObjectForKey:key];
    [app.left go:left]; [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
    [fm removeItemAtPath:folder error:nil];
    [fm removeItemAtPath:other error:nil];
}
