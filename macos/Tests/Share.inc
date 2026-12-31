// Sharing: the card, the places, the note in the corner. Nothing is opened for real; what would be is noted instead.
#import "MGSharing.h"

static void MakePlaced(NSString *path, int wide, int high) {
    CGContextRef c = CGBitmapContextCreate(NULL, wide, high, 8, 0, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(c, 0.2, 0.6, 0.8, 1); CGContextFillRect(c, CGRectMake(0, 0, wide, high));
    CGContextSetRGBFillColor(c, 1, 0.85, 0.5, 1); CGContextFillRect(c, CGRectMake(0, 0, wide, high / 3));
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFStringRef)UTTypeJPEG.identifier, 1, NULL);
    CGImageDestinationAddImage(to, image, (__bridge CFDictionaryRef)@{ (id)kCGImagePropertyGPSDictionary: @{ (id)kCGImagePropertyGPSLatitude: @35.27, (id)kCGImagePropertyGPSLatitudeRef: @"N", (id)kCGImagePropertyGPSLongitude: @23.54, (id)kCGImagePropertyGPSLongitudeRef: @"E" } });
    CHECK(CGImageDestinationFinalize(to));
}
static NSButton *Tile(NSString *title) { return ButtonNamed(MGSharing.current.popover.contentViewController.view, title); }
static NSArray<NSString *> *Pasted(void) { return [[NSPasteboard.generalPasteboard readObjectsForClasses:@[NSURL.class] options:nil] valueForKey:@"path"]; }

static void TestShare(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *folder = P(left, @"share"), *desk = P(home, @"copies to send");
    [fm createDirectoryAtPath:P(folder, @"Trip") withIntermediateDirectories:YES attributes:nil error:nil];
    MGShareDesk.path = desk;
    MakePlaced(P(folder, @"Beach.jpg"), 3000, 2000);
    MakePlaced(P(folder, @"Harbour.jpg"), 900, 600);
    MakePicture(P(folder, @"Castle.jpg"), 800, 600, nil);
    [@"notes" writeToFile:P(folder, @"Notes.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [[NSData dataWithBytes:"\xFF\xD8\xFF broken" length:10] writeToFile:P(folder, @"Broken.jpg") atomically:YES];
    [@"inside" writeToFile:P(folder, @"Trip/plan.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSData *beach = [NSData dataWithContentsOfFile:P(folder, @"Beach.jpg")];

    __block NSString *how, *mailer = nil;
    __block NSURL *target;
    __block NSArray<NSURL *> *given;
    __block NSArray<NSString *> *pasted;
    __block NSUInteger opened = 0;
    MGSharing.open = ^(NSString *h, NSURL *t, NSArray<NSURL *> *f) { how = h; target = t; given = f; pasted = Pasted(); opened++; };
    MGSharing.programFor = ^NSURL *(NSString *scheme) {
        if ([scheme isEqualToString:@"whatsapp"]) return [NSURL fileURLWithPath:@"/Applications/Talk.app"];
        if ([scheme isEqualToString:@"https"]) return [NSURL fileURLWithPath:@"/Applications/Web.app"];
        return [scheme isEqualToString:@"mailto"] && mailer ? [NSURL fileURLWithPath:mailer] : nil;
    };
    BOOL (^empty)(void) = ^BOOL { return ![fm fileExistsAtPath:desk]; };

    [app.left go:folder];
    UNTIL(Shows(app.left, @"Beach.jpg"));
    Select(app.left, @[@"Beach.jpg"]);
    CFAbsoluteTime begin = CFAbsoluteTimeGetCurrent();
    Send(@"shareFiles:");
    double took = CFAbsoluteTimeGetCurrent() - begin;
    printf("the card of sharing: %.0f ms\n", took * 1000);
    CHECK(took < 0.1 && MGSharing.current.popover.shown);
    NSView *card = MGSharing.current.popover.contentViewController.view;
    UNTIL([AllTexts(card.window) containsString:@"This photo records where it was taken"]);
    NSButton *box = ButtonNamed(card, @"Remove place and camera data");
    NSSegmentedControl *sizes = (NSSegmentedControl *)Find(card, ^BOOL(NSView *v) { return [v isKindOfClass:NSSegmentedControl.class]; });
    CHECK(box.state && box.enabled && !sizes.selectedSegment);
    UNTIL(![[sizes labelForSegment:0] containsString:@"counting"] && ![[sizes labelForSegment:1] containsString:@"counting"]);
    CheckFits(card, @"sharing");
    ShotOf(card.window, @"share card");
    CHECK(Tile(@"Copy") && Tile(@"E-mail") && Tile(@"macOS Sharing") && Tile(@"Messenger") && Tile(@"Google Keep") && !Find(card, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title hasPrefix:@"Last:"]; }));

    // With the keyboard alone
    NSArray *tiles = [card valueForKey:@"tiles"];
    void (^press)(unichar, NSEventModifierFlags) = ^(unichar key, NSEventModifierFlags flags) {
        NSString *s = [NSString stringWithCharacters:&key length:1];
        [card.window.firstResponder keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:card.window.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
    };
    press(NSRightArrowFunctionKey, 0); CHECK(card.window.firstResponder == tiles[0]);
    press(NSRightArrowFunctionKey, 0); CHECK(card.window.firstResponder == tiles[1]);
    press(NSDownArrowFunctionKey, 0); CHECK(([@[@"Messenger", @"WhatsApp"] containsObject:((NSButton *)card.window.firstResponder).title]));
    press(NSDownArrowFunctionKey, 0); press(NSUpArrowFunctionKey, 0); press(NSUpArrowFunctionKey, 0); CHECK([tiles indexOfObject:card.window.firstResponder] < 4);
    press('\t', 0); CHECK([((NSButton *)card.window.firstResponder).title isEqualToString:@"More Places…"]);
    press('\t', 0); CHECK(card.window.firstResponder == box);
    press('\t', 0); CHECK(card.window.firstResponder == sizes);
    press('\t', 0); CHECK(card.window.firstResponder == tiles[0]);
    press(25, NSEventModifierFlagShift); CHECK(card.window.firstResponder == sizes);
    press(27, 0);
    UNTIL(!MGSharing.current && empty());

    // The copy, not the original
    Send(@"shareFiles:");
    [Tile(@"Copy") performClick:nil];
    UNTIL(Pasted().count == 1 && !MGSharing.current);
    NSString *copy = Pasted()[0];
    CHECK([copy.lastPathComponent isEqualToString:@"Beach.jpg"] && ![copy hasPrefix:folder] && !MGTellsPlace(copy) && [NSData dataWithContentsOfFile:copy].length < beach.length);
    CHECK(MGTellsPlace(P(folder, @"Beach.jpg")) && [[NSData dataWithContentsOfFile:P(folder, @"Beach.jpg")] isEqual:beach]);
    CHECK([fm contentsOfDirectoryAtPath:desk error:nil].count == 1 && !opened);

    // A page: first the clipboard, then the card, then the page.
    Send(@"shareFiles:");
    [Tile(@"Facebook") performClick:nil];
    UNTIL(opened == 1);
    CHECK([how isEqualToString:@"page"] && [target.absoluteString isEqualToString:@"https://www.facebook.com/"] && pasted.count == 1 && !MGTellsPlace(pasted[0]));
    NSPanel *note = MGShareCard.shown;
    CHECK(note.visible && !note.canBecomeKeyWindow && note.styleMask & NSWindowStyleMaskNonactivatingPanel && NSApp.keyWindow != note);
    CHECK([AllTexts(note) containsString:@"Your photo is ready to paste"] && [AllTexts(note) containsString:@"Paste in Facebook: ⌘V"] && [AllTexts(note) containsString:@"Copy without place and camera data"]);
    CheckFits(note.contentView, @"the note about pasting");
    ShotOf(note, @"share note");
    MGShareFace *face = (MGShareFace *)Find(note.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGShareFace.class]; });
    CHECK([[face.files.firstObject stringByResolvingSymlinksInPath] isEqualToString:[pasted[0] stringByResolvingSymlinksInPath]]);
    face.dropped();
    CHECK(!MGShareCard.shown);

    // A program that is there, and the place stays in the copy when that is wanted.
    Send(@"shareFiles:");
    card = MGSharing.current.popover.contentViewController.view;
    box = ButtonNamed(card, @"Remove place and camera data");
    [box performClick:nil];
    [Tile(@"WhatsApp") performClick:nil];
    UNTIL(opened == 2);
    CHECK([how isEqualToString:@"program"] && [target.path isEqualToString:@"/Applications/Talk.app"] && MGTellsPlace(pasted[0]));
    CHECK([AllTexts(MGShareCard.shown) containsString:@"The copy contains the place where it was taken"]);
    Send(@"shareFiles:");
    CHECK(ButtonNamed(MGSharing.current.popover.contentViewController.view, @"Remove place and camera data").state);   // on again
    [MGSharing.current leave];

    // Several files, one of them damaged
    Select(app.left, @[@"Beach.jpg", @"Broken.jpg", @"Castle.jpg", @"Harbour.jpg"]);
    Send(@"shareFiles:");
    card = MGSharing.current.popover.contentViewController.view;
    UNTIL([AllTexts(card.window) containsString:@"The place is recorded in 2 of 4 photos"]);
    ShotOf(card.window, @"share several");
    [Tile(@"X") performClick:nil];
    UNTIL(Sheet() && Says(Sheet(), @"Could not remove the data from Broken.jpg"));
    CHECK(opened == 2);
    Press(@"Skip");
    UNTIL(opened == 3 && pasted.count == 3);
    CHECK([AllTexts(MGShareCard.shown) containsString:@"Your photos are ready to paste"]);
    for (NSString *p in pasted) CHECK(!MGTellsPlace(p));

    // A folder becomes an archive; given up, nothing is left.
    [MGShareCard close];
    [fm removeItemAtPath:desk error:nil];
    NSMutableData *noise = [NSMutableData dataWithLength:4 << 20];   // clones of one file: much to do, little on the disk
    arc4random_buf(noise.mutableBytes, noise.length);
    [noise writeToFile:P(folder, @"Trip/0.bin") atomically:NO];
    for (int i = 1; i < 1000; i++) clonefile(P(folder, @"Trip/0.bin").fileSystemRepresentation, P(folder, ([NSString stringWithFormat:@"Trip/%d.bin", i])).fileSystemRepresentation, 0);
    Select(app.left, @[@"Trip"]);
    Send(@"shareFiles:");
    card = MGSharing.current.popover.contentViewController.view;
    CHECK(!ButtonNamed(card, @"Remove place and camera data") && [AllTexts(card.window) containsString:@"becomes a ZIP archive"] && empty());
    CheckFits(card, @"sharing a folder");
    [Tile(@"Facebook") performClick:nil];
    UNTIL(MGShareCard.shown && [AllTexts(MGShareCard.shown) containsString:@"Preparing the copy…"]);
    CheckFits(MGShareCard.shown.contentView, @"the note about copying");
    ShotOf(MGShareCard.shown, @"share preparing");
    CHECK(!empty());
    [ButtonNamed(MGShareCard.shown.contentView, @"Cancel") performClick:nil];
    CHECK(!MGShareCard.shown && !MGSharing.current);
    UNTIL(empty());
    CHECK(opened == 3);
    for (int i = 3; i < 1000; i++) [fm removeItemAtPath:P(folder, ([NSString stringWithFormat:@"Trip/%d.bin", i])) error:nil];
    Send(@"shareFiles:");
    [Tile(@"macOS Sharing") performClick:nil];
    UNTIL(opened == 4);
    CHECK([how isEqualToString:@"system"] && [given[0].lastPathComponent isEqualToString:@"Trip.zip"]);

    // One of them cannot be read: that is said before anything goes out.
    NSUInteger (^kept)(void) = ^{ return [fm contentsOfDirectoryAtPath:MGShareDesk.path error:nil].count; };
    NSUInteger had = kept();
    chmod(P(folder, @"Trip/2.bin").fileSystemRepresentation, 0);
    Send(@"shareFiles:");
    [Tile(@"macOS Sharing") performClick:nil];
    UNTIL(app.window.attachedSheet);
    CHECK(opened == 4 && [AllTexts(app.window.attachedSheet) containsString:@"Not everything could be packed"] && [AllTexts(app.window.attachedSheet) containsString:@"2.bin: "]);
    Wait(0.6);   // the note about copying comes after 0.3 s, and never once there is a question
    CHECK(app.window.attachedSheet && !MGShareCard.shown);
    [ButtonNamed(app.window.attachedSheet.contentView, @"Cancel") performClick:nil];
    UNTIL(!app.window.attachedSheet && kept() == had);
    CHECK(opened == 4 && !MGSharing.current);
    Send(@"shareFiles:");
    [Tile(@"macOS Sharing") performClick:nil];
    UNTIL(app.window.attachedSheet);
    [ButtonNamed(app.window.attachedSheet.contentView, @"Continue") performClick:nil];
    UNTIL(opened == 5);
    opened = 4;
    chmod(P(folder, @"Trip/2.bin").fileSystemRepresentation, 0600);

    // E-mail
    mailer = @"/System/Applications/Mail.app";
    Select(app.left, @[@"Notes.txt"]);
    Send(@"shareFiles:");
    CHECK([AllTexts(MGSharing.current.popover.contentViewController.view.window) containsString:@"A document may contain the name of its author"]);
    [Tile(@"E-mail") performClick:nil];
    UNTIL(opened == 5);
    CHECK([how isEqualToString:@"mail"] && [given[0].lastPathComponent isEqualToString:@"Notes.txt"]);
    mailer = @"/Applications/Web.app";
    Send(@"shareFiles:");
    [Tile(@"E-mail") performClick:nil];
    UNTIL(Sheet() && Says(Sheet(), @"What do you use for e-mail?"));
    Press(@"Gmail");
    UNTIL(opened == 6);
    CHECK([target.host isEqualToString:@"mail.google.com"] && [AllTexts(MGShareCard.shown) containsString:@"Paste in Gmail: ⌘V"]);
    NSMutableData *much = [NSMutableData dataWithLength:19 << 20];
    [much writeToFile:P(folder, @"Large.dat") atomically:YES];
    [app.left reload];
    UNTIL(Shows(app.left, @"Large.dat"));
    Select(app.left, @[@"Large.dat"]);
    Send(@"shareFiles:");
    [Tile(@"E-mail") performClick:nil];
    UNTIL(Sheet() && Says(Sheet(), @"This message may not arrive"));
    CHECK(!ButtonNamed(Sheet().contentView, @"Make Smaller"));
    Press(@"Cancel");
    UNTIL(!Sheet() && !MGSharing.current);
    CHECK(opened == 6);

    // All places
    Select(app.left, @[@"Castle.jpg"]);
    Send(@"shareFiles:");
    [Tile(@"More Places…") performClick:nil];
    UNTIL(Sheet() != nil);
    NSWindow *sheet = Sheet();
    Wait(0.2);
    CheckFits(sheet.contentView, @"places");
    ShotOf(sheet, @"share places");
    NSMutableArray<MGGitList *> *lists = [NSMutableArray array];
    Find(sheet.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:MGGitList.class]) [lists addObject:(MGGitList *)v]; return NO; });
    CHECK(lists.count == 2 && lists[0].count == 6 && lists[1].count == 10 + 3);
    CHECK([lists[0].spoken(1) isEqualToString:@"WhatsApp, program, 2 of 6"] && [lists[1].spoken(0) isEqualToString:@"Messengers"]);
    lists[1].ticked([NSIndexSet indexSetWithIndex:1]);
    CHECK(MGSharePlace.chosen.count == 6 && Says(sheet, @"There are six already. Take one away first."));
    lists[0].moved(5, 0);
    CHECK([MGSharePlace.chosen[0].ident isEqualToString:@"keep"]);
    lists[0].ticked([NSIndexSet indexSetWithIndex:5]);
    CHECK(MGSharePlace.chosen.count == 5 && lists[0].count == 5);
    [ButtonNamed(sheet.contentView, @"Add Your Own…") performClick:nil];
    UNTIL(sheet.attachedSheet != nil);
    NSWindow *own = sheet.attachedSheet;
    Wait(0.2);
    CheckFits(own.contentView, @"an own place");
    ShotOf(own, @"share own");
    NSMutableArray<NSTextField *> *fields = [NSMutableArray array];
    Find(own.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable) [fields addObject:(NSTextField *)v]; return NO; });
    CHECK(fields.count == 2);
    fields[0].stringValue = @"Our album"; fields[1].stringValue = @"http://album.example";
    [ButtonNamed(own.contentView, @"Add") performClick:nil];
    CHECK(sheet.attachedSheet == own);   // not without https
    fields[1].stringValue = @"https://album.example/new";
    [ButtonNamed(own.contentView, @"Add") performClick:nil];
    UNTIL(!sheet.attachedSheet);
    CHECK(MGSharePlace.chosen.count == 6 && [MGSharePlace.chosen[5].name isEqualToString:@"Our album"]);
    // Telegram has no program here, so its page opens. It is remembered as the last one.
    lists[1].pressed(1);
    UNTIL(opened == 7);
    CHECK([target.host isEqualToString:@"web.telegram.org"] && !Sheet());
    Send(@"shareFiles:");
    CHECK(Tile(@"Last: Telegram") && Tile(@"Our album"));
    CheckFits(MGSharing.current.popover.contentViewController.view, @"sharing with the last place");
    [MGSharing.current leave];

    // From the window of pictures
    Send(@"view:");
    UNTIL(Looks(@"Castle.jpg"));
    MGLook *look = MGLook.current;
    LookKey('s', 0);
    CHECK(MGSharing.current.popover.shown);
    [Tile(@"Copy") performClick:nil];
    UNTIL(!MGSharing.current && [look.bar.said isEqualToString:@"Copied. Paste with ⌘V"]);
    [(id)look performSelector:@selector(copy:) withObject:nil];
    CHECK([Pasted()[0] isEqualToString:P(folder, @"Castle.jpg")]);
    NSArray *titles = [look.moreMenu.itemArray valueForKey:@"title"];
    for (NSString *t in @[@"Copy", @"Copy Image", @"Share…", @"Send by E-mail…"]) CHECK([titles containsObject:t]);
    LookKey(NSF3FunctionKey, 0);
    UNTIL(!MGLook.current);

    for (NSString *key in @[@"sharePlaces", @"shareOwn", @"shareLast", @"shareMail", @"shareOriginal"]) [d removeObjectForKey:key];
    [MGShareCard close];
    MGSharing.open = nil;
    MGSharing.programFor = nil;
    MGShareDesk.path = nil;
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
}
