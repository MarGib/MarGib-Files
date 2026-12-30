// A panel folded into a strip.
#import "MGFold.h"

static NSArray<NSNumber *> *Widths(void) { return @[@(round(app.left.frame.size.width)), @(round(app.right.frame.size.width)), @(app.preview.hidden ? 0 : round(app.preview.frame.size.width))]; }
static BOOL Alike(NSArray<NSNumber *> *a, NSArray<NSNumber *> *b) { for (int i = 0; i < 3; i++) if (fabs(a[i].doubleValue - b[i].doubleValue) > 1.5) return NO; return YES; }
static MGFoldStrip *StripOf(MGPanel *p) { return [p valueForKey:@"strip"]; }
static NSPopover *FoldHint(void) { return [app performSelector:@selector(hint)]; }

static void FoldedWell(MGPanel *panel) {
    MGPanel *rest = panel == app.left ? app.right : app.left;
    Wait(0.25);
    CHECK(app.foldedPanel == panel && !rest.folded && app.active == rest);
    CHECK(fabs(panel.frame.size.width - MGFoldedWidth) < 1 && !panel.hidden && !StripOf(panel).hidden);
    CHECK(fabs(NSMaxX(app.preview.hidden ? app.right.frame : app.preview.frame) - app.split.bounds.size.width) < 1.5);
    CHECK([app.window.firstResponder isKindOfClass:NSView.class] && ![(NSView *)app.window.firstResponder isDescendantOf:panel]);
    NSString *said = [NSString stringWithFormat:L(@"Expand Panel %@"), panel.place.title];
    CHECK([StripOf(panel).accessibilityLabel isEqualToString:said]);
    CHECK([StripOf(panel).toolTip containsString:@"⇧F9"]);
}

static void TestFold(void) {
    NSString *many = P(home, @"fold many"), *beside = P(home, @"fold beside"), *from = P(home, @"fold from");
    for (NSString *f in @[many, beside, from]) [NSFileManager.defaultManager createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 0; i < 120; i++) [@"x" writeToFile:P(many, [NSString stringWithFormat:@"%03d.txt", i]) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    for (NSString *n in @[@"one.txt", @"two.txt", @"three.txt"]) [n writeToFile:P(from, n) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSString *leftBefore = app.left.path, *rightBefore = app.right.path;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d removeObjectForKey:@"fold"];
    if (!app.preview.hidden) Send(@"togglePreview:");
    [app.left focusList];

    // Every way there and back, on both sides: everything in the panel is as it was.
    for (MGPanel *panel in @[app.right, app.left]) {
        MGPanel *rest = panel == app.left ? app.right : app.left;
        [d removeObjectForKey:@"fold"];
        [rest go:from];
        [panel go:many];
        UNTIL(Shows(panel, @"100.txt") && Shows(rest, @"two.txt"));
        [panel newTab:beside];
        [panel nextTab:1];
        UNTIL(Shows(panel, @"100.txt"));
        Wait(0.5);
        Select(panel, @[@"095.txt", @"097.txt"]);
        NSTableView *table = [panel valueForKey:@"table"];
        [table scrollRowToVisible:100];
        [app.split setPosition:round(app.split.bounds.size.width * 0.44) ofDividerAtIndex:0];
        [app.window layoutIfNeeded];
        NSArray *before = Widths(), *chosen = panel.targetPaths;
        NSPoint seen = table.enclosingScrollView.contentView.bounds.origin;
        for (int way = 0; way < 4; way++) {
            [rest focusList];
            if (way == 0) Send(@"toggleFold:");
            else if (way == 1) [((NSButton *)[panel valueForKey:@"foldButton"]) performClick:nil];
            else if (way == 2) { [panel focusList]; [((NSButton *)[panel valueForKey:@"foldButton"]) performClick:nil]; }   // the active one gives the keyboard away
            else CHECK(Shortcut(0x65, kCGEventFlagMaskShift | kCGEventFlagMaskSecondaryFn));
            FoldedWell(panel);
            CHECK(((NSButton *)[rest valueForKey:@"foldButton"]).hidden);
            NSTableView *other = [rest valueForKey:@"table"];
            [app.window layoutIfNeeded];
            CGFloat end = 0, room = other.enclosingScrollView.contentView.bounds.size.width;
            for (NSInteger c = 0; c < other.numberOfColumns; c++) end = MAX(end, NSMaxX([other rectOfColumn:c]));
            CHECK(fabs(end - room) < 2 && rest.frame.size.width - room < 20);
            if (way == 0) {
                Shot(panel == app.left ? @"fold left" : @"fold right");
                CHECK(FoldHint().shown);
                printf("hint %s in %s\n", NSStringFromRect(FoldHint().contentViewController.view.frame).UTF8String, NSStringFromRect(FoldHint().contentViewController.view.window.frame).UTF8String);
                CheckFits(FoldHint().contentViewController.view, @"hint of a folded panel");
            }
            if (way == 0) Send(@"toggleFold:");
            else if (way == 1) StripOf(panel).pressed();
            else if (way == 2) [app focusOther];
            else CHECK(Shortcut(0x1d, kCGEventFlagMaskCommand | kCGEventFlagMaskAlternate));
            Wait(0.25);
            CHECK(!app.foldedPanel);
            CHECK(!FoldHint());
            if (!Alike(Widths(), before)) printf("widths %s, were %s\n", Widths().description.UTF8String, before.description.UTF8String);
            CHECK(Alike(Widths(), before));
            CHECK(app.active == (way == 1 || way == 2 ? panel : rest));
            CHECK([panel.path isEqualToString:many] && panel.tabCount == 2 && [panel.targetPaths isEqualToArray:chosen]);
            CHECK(fabs(table.enclosingScrollView.contentView.bounds.origin.y - seen.y) < 1);
        }
        [app.split setPosition:round(app.split.bounds.size.width * 0.5) ofDividerAtIndex:0];
        [rest focusList];
    }
    CHECK([[d dictionaryForKey:@"fold"][@"seen"] integerValue] == 3);   // after that the hint stays away

    // Copy goes to the strip. The keys name the folder.
    [app.left go:from];
    [app.right go:beside];
    [app.right closeTabsExcept:app.right.selectedTab];
    UNTIL(Shows(app.left, @"two.txt") && [app.right.path isEqualToString:beside]);
    [app.left focusList];
    Send(@"toggleFold:");
    FoldedWell(app.right);
    NSArray<NSButton *> *keys = [app.keyRow valueForKey:@"buttons"];
    [app.window layoutIfNeeded];
    CHECK([keys[3].title hasSuffix:@"→ fold beside"] && [keys[4].title hasSuffix:@"→ fold beside"] && ![keys[0].title containsString:@"→"]);
    CheckFits(app.keyRow, @"keys with a folded panel");
    Select(app.left, @[@"two.txt"]);
    Send(@"copyToOther:");
    UNTIL(Exists(P(beside, @"two.txt")));
    CHECK(app.foldedPanel == app.right);
    Send(@"sameFolder:");
    UNTIL([app.right.path isEqualToString:from]);
    CHECK(app.foldedPanel == app.right && [keys[3].title hasSuffix:@"→ fold from"]);
    Send(@"swapPanels:");
    CHECK(app.foldedPanel == app.right);
    [app.right go:beside];
    UNTIL([app.right.path isEqualToString:beside]);
    Send(@"undo:");
    UNTIL(!Exists(P(beside, @"two.txt")));
    CHECK(app.foldedPanel == app.right);

    // With a preview: the list keeps its width, the preview gets the room.
    Send(@"toggleFold:");
    Wait(0.25);
    CHECK(![keys[3].title containsString:@"→"]);
    Send(@"togglePreview:");
    Wait(0.1);
    NSArray<NSNumber *> *three = Widths();
    Send(@"toggleFold:");
    FoldedWell(app.right);
    CHECK(fabs(app.left.frame.size.width - MAX(320, three[0].doubleValue)) < 1.5);
    CHECK(fabs(app.preview.frame.size.width - (three[1].doubleValue + three[2].doubleValue - MGFoldedWidth - (app.left.frame.size.width - three[0].doubleValue))) < 2.5);
    Shot(@"fold with preview");
    CGFloat list = app.left.frame.size.width;
    [app.left go:many];
    UNTIL(Shows(app.left, @"100.txt"));
    [app.left focusList];
    for (int i = 0; i < 12; i++) Key(NSDownArrowFunctionKey, 0);
    CHECK(fabs(app.left.frame.size.width - list) < 1 && app.foldedPanel);
    // The edge of the preview can be dragged, and that width is remembered on its own.
    MGPanelSplit *split = (id)app.split;
    BOOL stop = NO;
    split.dragged(1, 400 + MGFoldedWidth, &stop);
    [app.window layoutIfNeeded];
    CHECK(!stop && fabs(app.left.frame.size.width - 400) < 3);
    split.dragged(1, 100, &stop);
    [app.window layoutIfNeeded];
    CHECK(app.left.frame.size.width >= 319);
    split.dragged(1, 420 + MGFoldedWidth, &stop);

    // The same after the window was built again, as after a start.
    [app rebuild];
    Wait(0.3);
    FoldedWell(app.right);
    CHECK(fabs(app.left.frame.size.width - 420) < 3);
    CHECK([app.left.path isEqualToString:many]);
    // Smaller window, larger window.
    NSRect frame = app.window.frame;
    [app.window setContentSize:NSMakeSize(760, 420)];
    Wait(0.1);
    CheckFits(app.window.contentView, @"small window with a folded panel");
    Shot(@"fold small");
    CHECK(fabs(app.right.frame.size.width - MGFoldedWidth) < 1 && app.left.frame.size.width >= 300);
    [app.window setFrame:frame display:YES];
    Send(@"toggleFold:");
    Wait(0.25);
    if (!Alike(Widths(), three)) printf("widths %s, were %s\n", Widths().description.UTF8String, three.description.UTF8String);
    CHECK(!app.foldedPanel && Alike(Widths(), three));
    Send(@"togglePreview:");

    // The line: a double click makes both alike, dragged past the end the panel folds, and the message can undo it.
    split = (id)app.split;
    [app.split setPosition:round(app.split.bounds.size.width * 0.4) ofDividerAtIndex:0];
    three = Widths();
    for (MGPanel *panel in @[app.right, app.left]) {
        MGPanel *rest = panel == app.left ? app.right : app.left;
        [panel focusList];
        CGFloat all = app.split.bounds.size.width;
        stop = NO;
        split.grabbed();
        for (int step = 0; step <= 20 && !stop; step++) split.dragged(0, panel == app.right ? all * 0.4 + step * (all * 0.6) / 20 : all * 0.4 - step * (all * 0.4) / 20, &stop);
        CHECK(stop);
        FoldedWell(panel);
        CHECK(app.active == rest && FoldHint().shown);
        NSButton *undo = ButtonNamed(FoldHint().contentViewController.view, L(@"Undo"));
        CHECK(undo != nil);
        CheckFits(FoldHint().contentViewController.view, @"hint with Undo");
        [undo performClick:nil];
        Wait(0.25);
        CHECK(!app.foldedPanel && !app.left.folded && !app.right.folded);
        if (!Alike(Widths(), three)) printf("widths %s, were %s\n", Widths().description.UTF8String, three.description.UTF8String);
        CHECK(Alike(Widths(), three));
    }
    split.doubled(0);
    CHECK(fabs(app.left.frame.size.width - app.right.frame.size.width) < 2);
    CHECK(!app.foldedPanel);
    // Pulling the edge of the strip opens it.
    [app.left focusList];
    Send(@"toggleFold:");
    FoldedWell(app.right);
    stop = NO;
    split.dragged(0, app.split.bounds.size.width - 200, &stop);
    Wait(0.25);
    CHECK(stop && !app.foldedPanel);

    // What shows the content of the other panel opens it.
    Send(@"toggleFold:");
    Send(@"comparePanels:");
    CHECK(!app.foldedPanel);
    Wait(0.3);
    [app.left focusList];
    Send(@"toggleFold:");
    Key(NSTabCharacter, 0);
    Wait(0.2);
    CHECK(!app.foldedPanel && app.active == app.right);
    [app.left focusList];
    // The folder of the strip goes away.
    NSString *gone = P(home, @"fold gone");
    [NSFileManager.defaultManager createDirectoryAtPath:gone withIntermediateDirectories:YES attributes:nil error:nil];
    [app.right go:gone];
    UNTIL([app.right.path isEqualToString:gone]);
    Send(@"toggleFold:");
    [NSFileManager.defaultManager removeItemAtPath:gone error:nil];
    UNTIL(![app.right.path isEqualToString:gone]);
    CHECK(app.foldedPanel == app.right && [keys count]);
    CHECK([((NSButton *)[app.keyRow valueForKey:@"buttons"][3]).title containsString:@"→"]);
    Send(@"toggleFold:");
    Wait(0.25);
    [app.left go:leftBefore];
    [app.right go:rightBefore];
    UNTIL([app.left.path isEqualToString:leftBefore] && [app.right.path isEqualToString:rightBefore]);
    [app.left focusList];
}
