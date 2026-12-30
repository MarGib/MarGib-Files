// The windows of pictures, sharing and the folded panel in one language: everything fits, also where words are long.
static void TestLookWords(NSString *code) {
    NSString *folder = P(home, @"words"), *desk = P(home, @"words to send");
    [NSFileManager.defaultManager createDirectoryAtPath:P(folder, @"Trip") withIntermediateDirectories:YES attributes:nil error:nil];
    MGShareDesk.path = desk;
    MakePicture(P(folder, @"IMG_4711.jpg"), 1600, 1000, @"2026:07:04 10:20:30");
    MakePlaced(P(folder, @"IMG_4712.jpg"), 900, 600);
    [@"x" writeToFile:P(folder, @"IMG_4711.xmp") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSString *(^named)(NSString *) = ^(NSString *what) { return [NSString stringWithFormat:@"%@, %@", code, what]; };
    MGSharing.open = ^(NSString *how, NSURL *target, NSArray<NSURL *> *files) {};
    MGSharing.programFor = ^NSURL *(NSString *scheme) { return nil; };
    NSString *before = app.left.path;
    [app.left go:folder];
    UNTIL(Shows(app.left, @"IMG_4712.jpg"));

    Select(app.left, @[@"IMG_4711.jpg"]);
    Send(@"view:");
    UNTIL(Looks(@"IMG_4711.jpg"));
    MGLook *look = MGLook.current;
    void (^fits)(NSString *) = ^(NSString *what) {
        [look.window setContentSize:look.window.contentMinSize];
        [look.window layoutIfNeeded];
        Wait(0.1);
        CheckFits(look.window.contentView, named(what));
    };
    fits(@"a picture");
    look.side.showsDetails = YES;
    [look.window setContentSize:NSMakeSize(1000, 700)];
    [look.window layoutIfNeeded];
    UNTIL([AllTexts(look.window) containsString:@"Camera X"]);
    CheckFits(look.window.contentView, named(@"details of a picture"));
    ShotOf(look.window, [code stringByAppendingString:@"-look-details"]);
    look.side.showsDetails = NO;
    LookKey(NSF2FunctionKey, 0);
    UNTIL(InName());
    fits(@"a new name");
    ShotOf(look.window, [code stringByAppendingString:@"-look-name"]);
    Do(@selector(cancelOperation:));
    [look.window performClose:nil];
    UNTIL(!MGLook.current);

    NSArray *cases = @[@[@"IMG_4712.jpg"], @[@"IMG_4711.jpg", @"IMG_4712.jpg"], @[@"Trip"]];
    for (NSArray *names in cases) {
        Select(app.left, names);
        Send(@"shareFiles:");
        NSView *card = MGSharing.current.popover.contentViewController.view;
        Wait(0.4);
        CheckFits(card, named([@"sharing " stringByAppendingString:names[0]]));
        if (names.count == 2) ShotOf(card.window, [code stringByAppendingString:@"-share"]);
        [MGSharing.current leave];
        UNTIL(!MGSharing.current);
    }
    NSScreen *screen = NSScreen.mainScreen;
    [MGShareCard ready:@[P(folder, @"IMG_4711.jpg"), P(folder, @"IMG_4712.jpg")] place:@"Google Keep" note:L(@"The copy contains the place where it was taken") warns:YES on:screen];
    CheckFits(MGShareCard.shown.contentView, named(@"the note"));
    ShotOf(MGShareCard.shown, [code stringByAppendingString:@"-share-note"]);
    [MGShareCard close];
    [NSUserDefaults.standardUserDefaults setObject:@{ @"name": @"Outlook.com", @"address": @"https://outlook.live.com/mail/" } forKey:@"shareMail"];
    Select(app.left, @[@"IMG_4712.jpg"]);
    Send(@"shareFiles:");
    [Tile(L(@"More Places…")) performClick:nil];
    UNTIL(Sheet() != nil);
    NSWindow *sheet = Sheet();
    Wait(0.2);
    CheckFits(sheet.contentView, named(@"places"));
    ShotOf(sheet, [code stringByAppendingString:@"-share-places"]);
    [ButtonNamed(sheet.contentView, L(@"Add Your Own…")) performClick:nil];
    UNTIL(sheet.attachedSheet != nil);
    Wait(0.1);
    CheckFits(sheet.attachedSheet.contentView, named(@"an own place"));
    ShotOf(sheet.attachedSheet, [code stringByAppendingString:@"-share-own"]);
    [ButtonNamed(sheet.attachedSheet.contentView, L(@"Cancel")) performClick:nil];
    UNTIL(!sheet.attachedSheet);
    [ButtonNamed(sheet.contentView, L(@"Done")) performClick:nil];
    UNTIL(!Sheet());
    [MGSharing.current leave];

    // Every question of sharing
    for (NSArray *q in @[@[L(@"This message may not arrive"), [NSString stringWithFormat:L(@"The files have %@. Mailboxes usually take up to 25 MB, and an attachment grows by a third on its way."), @"188.8 MB"], @[L(@"Make Smaller"), L(@"Continue Anyway"), L(@"Cancel")]],
                         @[[NSString stringWithFormat:L(@"Could not remove the data from %@"), @"IMG_4711.jpg"], L(@"The file may be damaged. It is not shared as it is."), @[L(@"Skip"), L(@"Cancel")]],
                         @[L(@"What do you use for e-mail?"), L(@"The choice is remembered and can be changed under “More Places…”."), @[@"Gmail", @"Outlook.com", L(@"Other…"), L(@"Cancel")]]]) {
        MGAsk(app.window, q[0], q[1], q[2], NO, ^(NSInteger i) {});
        UNTIL(Sheet() != nil);
        CheckFits(Sheet().contentView, named(q[0]));
        Press(L(@"Cancel"));
        UNTIL(!Sheet());
    }

    Send(@"toggleFold:");
    Wait(0.3);
    [app.window layoutIfNeeded];
    CheckFits(app.window.contentView, named(@"a folded panel"));
    Shot([code stringByAppendingString:@"-fold"]);
    Send(@"toggleFold:");
    Wait(0.3);
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"shareMail"];
    MGSharing.open = nil;
    MGSharing.programFor = nil;
    MGShareDesk.path = nil;
    [app.left go:before];
    UNTIL([app.left.path isEqualToString:before]);
}
