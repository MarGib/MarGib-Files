// Commands and buttons that the other tests pass by. Files and clouds are folders in the home of the test, and no other program opens.

#import "MGChips.h"
@interface MGPackSheet : NSObject
+ (void)ask:(NSString *)name title:(NSString *)title about:(NSString *)about in:(NSWindow *)window then:(void (^)(NSString *, NSInteger, NSInteger, NSString *))then;
@end
static NSMenu *poppedUp;
static NSArray<NSURL *> *sentAway;
static NSString *FolderNow(void) { NSDateFormatter *f = [NSDateFormatter new]; f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]; f.dateFormat = @"yyyy-MM-dd HH-mm-ss"; return [f stringFromDate:NSDate.date]; }
/// Panels of the system answer with this place at once, and menus are kept instead of shown, while `run` lasts.
static void Answered(NSString *place, MGBlock run) {
    Method ask = class_getInstanceMethod(NSSavePanel.class, @selector(beginSheetModalForWindow:completionHandler:)), url = class_getInstanceMethod(NSSavePanel.class, @selector(URL)), urls = class_getInstanceMethod(NSOpenPanel.class, @selector(URLs));
    Method pop = class_getInstanceMethod(NSMenu.class, @selector(popUpMenuPositioningItem:atLocation:inView:)), reveal = class_getInstanceMethod(NSWorkspace.class, @selector(activateFileViewerSelectingURLs:));
    IMP a = method_setImplementation(ask, imp_implementationWithBlock(^(id me, NSWindow *w, void (^then)(NSModalResponse)) { then(NSModalResponseOK); }));
    IMP u = method_setImplementation(url, imp_implementationWithBlock(^NSURL *(id me) { return [NSURL fileURLWithPath:place]; }));
    IMP s = method_setImplementation(urls, imp_implementationWithBlock(^NSArray *(id me) { return @[[NSURL fileURLWithPath:place]]; }));
    IMP p = method_setImplementation(pop, imp_implementationWithBlock(^BOOL(NSMenu *me, NSMenuItem *i, NSPoint at, NSView *v) { poppedUp = me; return YES; }));
    IMP r = method_setImplementation(reveal, imp_implementationWithBlock(^(id me, NSArray *files) { }));
    Method open = class_getInstanceMethod(NSWorkspace.class, @selector(openURL:configuration:completionHandler:)), plain = class_getInstanceMethod(NSWorkspace.class, @selector(openURL:));
    IMP o = method_setImplementation(open, imp_implementationWithBlock(^(id me, NSURL *u, id how, id then) { sentAway = @[u]; }));
    IMP o2 = method_setImplementation(plain, imp_implementationWithBlock(^BOOL(id me, NSURL *u) { sentAway = @[u]; return YES; }));
    run();
    method_setImplementation(open, o); method_setImplementation(plain, o2);
    method_setImplementation(ask, a); method_setImplementation(url, u); method_setImplementation(urls, s); method_setImplementation(pop, p); method_setImplementation(reveal, r);
}
static void ChooseTag(MGEditor *e, SEL command, NSInteger tag) {
    NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:@"x" action:command keyEquivalent:@""];
    i.tag = tag;
    [NSApp sendAction:command to:e from:i];
}

static void TestEditorRest(void) {
    NSString *file = P(home, @"rest/code.py"), *before = @"def f(x):\n    return x\n\nprint(f(1))\nprint(f(2))\nprint(f(3))\n";
    Save(file, before);
    NSWindow *w = TextWindow(file, YES);
    MGEditor *e = w.windowController;
    MGCode *c = CodeIn(w);
    NSTextView *text = c.view;
    // Tab and Shift Tab, for a place and for lines.
    text.selectedRange = NSMakeRange(0, 0);
    [text insertTab:nil];
    CHECK([c.text hasPrefix:@"    def f"]);
    [text insertBacktab:nil];
    EQUALS(c.text, before);
    text.selectedRange = NSMakeRange(0, 15);
    [text insertTab:nil];
    CHECK([c.text hasPrefix:@"    def f(x):\n        return x\n"]);
    [text insertBacktab:nil];
    EQUALS(c.text, before);
    // Every command of the menu for tidying, and what it says when there is nothing to do.
    for (NSInteger tag = 0; tag < 15; tag++) for (int part = 0; part < 3; part++) {
        text.selectedRange = part == 0 ? NSMakeRange(0, 0) : part == 1 ? NSMakeRange(4, 30) : NSMakeRange(c.text.length, 0);
        ChooseTag(e, @selector(tidy:), tag);
        while (text.undoManager.canUndo && ![c.text isEqualToString:before]) [text.undoManager undo];
        EQUALS(c.text, before);
    }
    text.selectedRange = NSMakeRange(0, 0);
    ChooseTag(e, @selector(tidy:), 5);
    CHECK([c.text hasPrefix:@"def f(x): return x\n"]);
    [text.undoManager undo];
    text.selectedRange = NSMakeRange(4, 0);
    ChooseTag(e, @selector(tidy:), 6);
    CHECK([c.text hasPrefix:@"def F(x)"] || [c.text hasPrefix:@"DEF"]);
    [text.undoManager undo];
    // How it looks. Everything goes back to where it was.
    for (NSInteger tag = 0; tag < 4; tag++) { ChooseTag(e, @selector(toggle:), tag); Wait(0.02); ChooseTag(e, @selector(toggle:), tag); }
    CGFloat size = c.size;
    WindowKey(w, '+', NSEventModifierFlagCommand); CHECK(c.size == size + 1);
    WindowKey(w, '-', NSEventModifierFlagCommand); CHECK(c.size == size);
    WindowKey(w, '0', NSEventModifierFlagCommand);
    // The buttons of the bottom row have menus.
    Answered(home, ^{
        [(MGButton *)[e valueForKey:@"language"] performClick:nil];
        CHECK(poppedUp.numberOfItems > 20);
        Choose(poppedUp, L(@"Plain text"));
        CHECK(!c.syntax);
        [(MGButton *)[e valueForKey:@"language"] performClick:nil];
        Choose(poppedUp, @"Python");
        EQUALS(c.syntax.name, @"Python");
        [(MGButton *)[e valueForKey:@"ends"] performClick:nil];
        Choose(poppedUp, L(@"CRLF: Windows"));
        CHECK(w.documentEdited);
        Choose(poppedUp, L(@"LF: macOS, Linux"));
        CHECK(!w.documentEdited);
        [(MGButton *)[e valueForKey:@"encoding"] performClick:nil];
        CHECK(poppedUp.numberOfItems > 10);
        for (NSMenuItem *i in poppedUp.itemArray.copy) if (i.action && [NSStringFromSelector(i.action) isEqualToString:@"readAs:"]) { [NSApp sendAction:i.action to:i.target from:i]; Wait(0.01); if (Sheet() || w.attachedSheet) Refuse(w); }
        ChooseTag(e, NSSelectorFromString(@"readAs:"), 0);
        EQUALS(c.text, before);
        poppedUp = nil;
    });
    c = CodeIn(w); text = c.view;
    WindowKey(w, 'l', NSEventModifierFlagCommand);
    CHECK(w.attachedSheet && Says(w.attachedSheet, @"A number from 1 to 7."));
    NSTextField *line = Find(w.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable; });
    line.stringValue = @"4:6";
    PressIn(w.attachedSheet, @"Go");
    UNTIL(!w.attachedSheet);
    UNTIL(text.selectedRange.location == [before rangeOfString:@"(f(1))"].location);
    text.selectedRange = NSMakeRange(0, 9);
    [e performSelector:NSSelectorFromString(@"statistics:") withObject:nil];
    CHECK(w.attachedSheet && Says(w.attachedSheet, @"Selection:") && Says(w.attachedSheet, @"Characters: 9"));
    Refuse(w);
    // Going from place to place, inside a selection, with the list.
    WindowKey(w, 'f', NSEventModifierFlagCommand);
    NSTextField *what = [e valueForKey:@"what"];
    what.stringValue = @"print";
    [(id<NSTextFieldDelegate>)e controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:what]];
    NSString *(^count)(void) = ^{ return [[e valueForKey:@"count"] stringValue]; };
    EQUALS(count(), @"1 of 3");
    [(id<NSControlTextEditingDelegate>)e control:what textView:text doCommandBySelector:@selector(insertNewline:)];
    EQUALS(count(), @"2 of 3");
    WindowKey(w, 'g', NSEventModifierFlagCommand | NSEventModifierFlagShift);
    EQUALS(count(), @"1 of 3");
    WindowKey(w, 'g', NSEventModifierFlagCommand | NSEventModifierFlagShift);
    EQUALS(count(), @"3 of 3");
    WindowKey(w, 'g', NSEventModifierFlagCommand);
    EQUALS(count(), @"1 of 3");
    NSButton *listed = [e valueForKey:@"listed"], *inside = [e valueForKey:@"inside"];
    [listed performClick:nil];
    MGGrid *list = [e valueForKey:@"list"];
    CHECK(!list.hidden && list.rows.count == 3);
    [list.table selectRowIndexes:[NSIndexSet indexSetWithIndex:2] byExtendingSelection:NO];
    UNTIL([count() isEqualToString:@"3 of 3"]);
    text.selectedRange = [before rangeOfString:@"print(f(2))"];
    [inside performClick:nil];
    EQUALS(count(), @"1 of 1");
    [inside performClick:nil];
    [listed performClick:nil];
    CHECK(list.hidden);
    [(id<NSControlTextEditingDelegate>)e control:what textView:text doCommandBySelector:@selector(cancelOperation:)];
    CHECK([[e valueForKey:@"bar"] isHidden]);
    Drop(w);
    [NSFileManager.defaultManager removeItemAtPath:P(home, @"rest") error:nil];
}

static void TestBackupRest(void) {
    Room(0);
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *cloud = P(NSHomeDirectory(), @"Library/CloudStorage"), *docs = P(left, @"Papers"), *more = P(right, @"Pictures of 2026");
    NSArray *folders = @[P(cloud, @"Dropbox"), P(cloud, @"OneDrive-Personal")];
    for (NSString *f in folders) [fm createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    Method ask = class_getInstanceMethod(MGClouds.class, NSSelectorFromString(@"askQuota"));
    IMP asked = method_setImplementation(ask, imp_implementationWithBlock(^(id me) { }));
    [MGClouds.shared lookAfter:0];
    UNTIL(MGClouds.shared.shown.count >= 2);
    for (int i = 0; i < 6; i++) Save([docs stringByAppendingFormat:@"/%d.txt", i], [NSString stringWithFormat:@"text %d", i]);
    Save(P(more, @"a.jpg"), @"-");

    // A new one: a folder more from the panel, one that is there already, and one less.
    [app settingsOfBackup:nil sources:@[docs] in:app.window then:nil];
    NSWindow *sheet = Sheet();
    Answered(more, ^{ PressIn(sheet, @"Add a Folder…"); });
    CHECK(Box(sheet, @"Pictures of 2026") || Says(sheet, @"Pictures of 2026"));
    UNTIL(Says(sheet, @"files: 7,"));
    Answered(more, ^{ PressIn(sheet, @"Add a Folder…"); });
    UNTIL(SheetOf(sheet) != nil && SheetOf(sheet) != sheet);
    PressIn(SheetOf(sheet), @"OK");
    UNTIL(!sheet.attachedSheet);
    MGChips *chips = Find(sheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGChips.class]; });
    CHECK(chips.words.count == 2);
    chips.removed(more);
    CHECK(chips.words.count == 1);
    for (NSButton *b in @[Box(sheet, L(@"All with enough space")) ?: NSNull.null]) if ([b isKindOfClass:NSButton.class]) { [b performClick:nil]; [b performClick:nil]; }
    PressIn(sheet, @"Cancel");
    UNTIL(!Sheet());

    MGBackup *b = [MGBackup named:@"Papers" sources:@[docs] clouds:[MGClouds.shared.shown filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"path IN %@", folders]]];
    b.when = MGBackupByHand;
    [b save];
    [MGBackupKeeper refresh];
    MGBackupKeeper *k = [MGBackupKeeper of:b];
    UNTIL(app.sidebar.backups.count == 1);
    NSMenu *(^commands)(void) = ^{ NSMenu *m = [NSMenu new]; app.sidebar.backups[0].commands(m); return m; };
    NSString *(^in)(NSUInteger, NSString *) = ^(NSUInteger i, NSString *name) { return [b.places[i].folder stringByAppendingPathComponent:name]; };
    // Nobody has agreed yet, so "Copy Now" shows what would go.
    Choose(commands(), @"Copy Now");
    __block MGBackupWindow *w;
    UNTIL((w = (id)WindowTitled(@"Backup “Papers”").windowController) && w.list.count == 6);
    // Boxes, all and none, keys, the menu of a row and the pattern that it makes.
    MGButton *all = [w valueForKey:@"all"];
    [all performClick:nil];
    CHECK(Says(w.window, @"Selected: 0 of 6"));
    [all performClick:nil];
    CHECK(Says(w.window, @"Selected: 6 of 6"));
    ChooseLine(w, @"Papers/5.txt");
    CHECK(w.list.menuFor(5).numberOfItems == 2);
    Choose(w.list.menuFor(5), @"Leave Out…");
    UNTIL(w.window.attachedSheet != nil);
    PressIn(w.window.attachedSheet, @"Leave Out");
    UNTIL(!k.isLooking && w.list.count == 5);
    EQUALS(b.skipped.lastObject, @"/Papers/5.txt");
    Room(1LL << 60);   // the disk is full, and copies that share their blocks go all the same
    WindowKey(w.window, '\r', NSEventModifierFlagCommand);
    UNTIL(!k.isCopying && !k.isLooking && b.last && !w.list.count);
    CHECK(!w.window.attachedSheet);
    Room(0);
    CHECK(Exists(in(1, @"Papers/4.txt")) && !Exists(in(0, @"Papers/5.txt")));
    for (unichar key = '1'; key <= '9'; key++) { WindowKey(w.window, key, NSEventModifierFlagCommand); Wait(0.02); }
    WindowKey(w.window, NSF6FunctionKey, 0); WindowKey(w.window, NSF6FunctionKey, 0);
    WindowKey(w.window, NSF5FunctionKey, 0);
    UNTIL(!k.isLooking);
    // Left as it is there, and no longer spoken of; an old version that goes away.
    Save(in(0, @"Papers/1.txt"), @"somebody else");
    [k look:YES then:nil];
    UNTIL(!k.isLooking && PageShown(w, @"Changed There, 1"));
    w.page = MGBackupPageThere;
    w.list.selected = 0; w.list.chosen();
    CHECK(w.list.menuFor(0).numberOfItems == 2);
    Tick(w, 0);
    [(MGButton *)[w valueForKey:@"second"] performClick:nil];
    UNTIL(!k.isLooking && !w.list.count && !PageShown(w, @"Changed There, 1"));
    EQUALS([NSString stringWithContentsOfFile:in(0, @"Papers/1.txt") encoding:NSUTF8StringEncoding error:nil], @"somebody else");
    NSString *old = [[b.places[1].folder stringByAppendingPathComponent:b.earlier] stringByAppendingPathComponent:@"2026-01-02 03-04-05"], *young = [old.stringByDeletingLastPathComponent stringByAppendingPathComponent:FolderNow()];
    Save(P(old, @"Papers/2.txt"), @"from January"); Save(P(young, @"Papers/2.txt"), @"from now");
    w.page = MGBackupPageCopy; w.page = MGBackupPageVersions;
    UNTIL(w.list.count == 3 && Seen(w.window, @"Free up"));   // a heading and two versions
    w.list.selected = 2; w.list.chosen();
    CHECK(w.list.menuFor(2).numberOfItems == 1);
    // One version, brought back into another place.
    w.list.opened();
    UNTIL(SheetOf(w.window) != nil);
    sheet = SheetOf(w.window);
    UNTIL(Says(sheet, @"files: 1,"));
    Answered(right, ^{ PressIn(sheet, @"Choose…"); });
    NSPopUpButton *from = Labelled(sheet.contentView, NSPopUpButton.class, @"Cloud");
    if (from) { [from selectItemAtIndex:0]; [from sendAction:from.action to:from.target]; Wait(0.1); [from selectItemAtIndex:1]; [from sendAction:from.action to:from.target]; }
    UNTIL(Says(sheet, @"files: 5,") || Says(sheet, @"files: 1,"));
    PressIn(sheet, @"Restore");
    __block NSString *back;
    UNTIL((back = [[fm contentsOfDirectoryAtPath:right error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"self BEGINSWITH 'Restored '"]].firstObject) && Exists(P(P(right, back), @"Papers/2.txt")));
    Wait(0.2);
    [fm removeItemAtPath:P(right, back) error:nil];
    w.list.selected = 2; w.list.chosen();
    PressIn(w.window, @"Free up");
    UNTIL(w.window.attachedSheet != nil);
    CHECK(Says(w.window.attachedSheet, @"cannot be brought back any more"));
    PressIn(w.window.attachedSheet, @"Delete");
    UNTIL(!Exists(old) && Exists(young));
    // Pausing, and the settings: a pattern more, a pattern less, another password twice.
    Choose(commands(), @"Pause"); CHECK(b.paused);
    Choose(commands(), @"Resume"); CHECK(!b.paused);
    NSMutableSet *sets = [NSMutableSet setWithObject:b.places[0].folder];
    for (int turn = 0; turn < 3; turn++) {
        Choose(commands(), @"Settings of the Backup…");
        sheet = Sheet();
        CHECK(sheet != nil);
        NSTextField *pattern = Labelled(sheet.contentView, NSTextField.class, @"Never copy these files");
        pattern.stringValue = [NSString stringWithFormat:@"*.%d/", turn];
        [Box(sheet, @"Add") performClick:nil];
        EQUALS(pattern.stringValue, @"");
        if (!turn) [(NSSwitch *)Labelled(sheet.contentView, NSSwitch.class, @"Encrypt with a password (.mgenc)") performClick:nil]; else PressIn(sheet, @"Change the Password…");
        for (NSString *n in @[@"Password", @"Again"]) ((NSTextField *)Labelled(sheet.contentView, NSTextField.class, n)).stringValue = [NSString stringWithFormat:@"word %d", turn];
        PressIn(sheet, @"Save");
        UNTIL(!Sheet() && b.isEncrypted && ![sets containsObject:b.places[0].folder]);
        CHECK([b.skipped containsObject:([NSString stringWithFormat:@"*.%d", turn])]);
        [sets addObject:b.places[0].folder];
        UNTIL(!k.isLooking && w.list.count == 5);
        w.page = MGBackupPageCopy;
        WindowKey(w.window, '\r', NSEventModifierFlagCommand);
        UNTIL(!k.isCopying && !k.isLooking && Exists(in(0, @"Papers/4.txt.mgenc")) && Exists(in(1, @"Papers/0.txt.mgenc")) && !w.list.count);
        NSString *out = P(home, @"opened.txt");
        BOOL opens = [MGTools decrypt:in(1, @"Papers/3.txt.mgenc") to:out password:[NSString stringWithFormat:@"word %d", turn] error:nil];
        CHECK(opens);
        [fm removeItemAtPath:out error:nil];
    }
    CHECK(sets.count == 4);
    for (NSString *set in sets) CHECK(Exists(set));
    // After a new start somebody has to give the password; a wrong one is said.
    [b setValue:nil forKey:@"secret"];
    CHECK(!b.secret);
    Save(P(docs, @"0.txt"), @"text changed");
    Choose(commands(), @"Copy Now");
    UNTIL(Sheet() != nil);
    Type(0, @"word 1");
    PressIn(Sheet(), @"Continue");
    UNTIL(Sheet() && Says(Sheet(), @"This password does not fit. Try again."));
    Type(0, @"word 2");
    PressIn(Sheet(), @"Continue");
    UNTIL(!Sheet() && b.secret && !k.isCopying && !k.isLooking && [b.last timeIntervalSinceNow] > -2);
    Choose(commands(), @"Restore…");
    UNTIL(Sheet() && Says(Sheet(), @"files: 5,"));
    PressIn(Sheet(), @"Cancel");
    UNTIL(!Sheet());
    Choose(commands(), @"Preview…");
    WindowKey(w.window, 27, 0);
    UNTIL(!w.window.visible);
    Choose(commands(), @"Remove from List");
    PressIn(Sheet(), @"Remove");
    UNTIL(!MGBackup.all.count);
    CloseSheet();
    method_setImplementation(ask, asked);
    for (NSString *f in [folders arrayByAddingObjectsFromArray:@[docs, more]]) [fm removeItemAtPath:f error:nil];
}

static void PressRow(NSView *root, NSString *title) {
    NSButton *b = Find(root, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && ([((NSButton *)v).title hasPrefix:title] || [v.accessibilityLabel hasPrefix:title]); });
    if (!b.enabled) printf("cannot press: %s\n", title.UTF8String);
    CHECK(b.enabled);
    [b performClick:nil];
}

static void TestArchiveRest(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *room = P(left, @"rest"), *out = P(right, @"rest");
    [fm createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil];
    Save(P(room, @"Trip/plan.txt"), @"plan"); Save(P(room, @"Trip/day.txt"), @"day");
    Zip(room, @[@"-qr", @"trip.zip", @"Trip"]);
    NSString *script = @"import zipfile\nz=zipfile.ZipFile('old.zip','w')\nclass I(zipfile.ZipInfo):\n def _encodeFilenameFlags(s): return s.raw,0\ni=I('a'); i.create_system=0; i.raw='Рахунки.txt'.encode('cp866'); z.writestr(i,'text'); z.close()";
    CHECK(([MGProcess run:@"/usr/bin/python3" arguments:@[@"-c", script] folder:room input:nil].status == 0));
    // The eye beside the password of a new archive shows what was typed, and takes it back.
    Save(P(room, @"plan.txt.mgenc"), @"locked");
    [app.left go:room]; [app.right go:out];
    UNTIL(Shows(app.left, @"plan.txt.mgenc"));
    [app.left point:P(room, @"plan.txt.mgenc")];
    CHECK([[app menuForPanel:app.left] indexOfItemWithTitle:@"Decrypt (.mgenc)…"] >= 0);
    [app.left point:P(room, @"old.zip")];
    CHECK([[app menuForPanel:app.left] indexOfItemWithTitle:@"Decrypt (.mgenc)…"] < 0);
    UNTIL(Shows(app.left, @"old.zip") && [app.right.path isEqualToString:out]);
    [MGPackSheet ask:@"x.zip" title:@"Pack" about:@"about" in:app.window then:^(NSString *n, NSInteger f, NSInteger s, NSString *key) { }];
    NSWindow *sheet = Sheet();
    CHECK(sheet != nil);
    [(NSButton *)ButtonIn(sheet, @"Password and speed") performClick:nil];
    NSTextField *key = Labelled(sheet.contentView, NSSecureTextField.class, @"Password");
    NSButton *eye = Find(sheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [v.toolTip isEqualToString:@"Show the password"]; });
    if (key && eye) {
        key.stringValue = @"seen word";
        [eye performClick:nil];
        CHECK(Find(sheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ![v isKindOfClass:NSSecureTextField.class] && ((NSTextField *)v).editable && [((NSTextField *)v).stringValue isEqualToString:@"seen word"] && !v.hiddenOrHasHiddenAncestor; }) != nil);
        CheckFits(sheet.contentView, @"a password that is seen");
        [eye performClick:nil];
        EQUALS(key.stringValue, @"seen word");
    } else CHECK(key && eye);
    PressIn(sheet, @"Cancel");
    UNTIL(!Sheet());

    // The card of an archive: a new folder here, a folder from the panel, another program.
    [app.left go:In(P(room, @"trip.zip"), nil)];
    UNTIL(Shows(app.left, @"Trip") && !Pill(app.left).hidden);
    Wait(0.3);
    PressRow(OpenCard(), @"Unpack to…");   // a real panel, closed again
    UNTIL([Sheet() isKindOfClass:NSOpenPanel.class]);
    [(NSOpenPanel *)Sheet() cancel:nil];
    UNTIL(!Sheet());
    CHECK(![fm contentsOfDirectoryAtPath:out error:nil].count);
    Answered(out, ^{ PressRow(OpenCard(), @"Unpack to…"); UNTIL(Exists(P(out, @"trip/plan.txt")) || Exists(P(out, @"Trip/plan.txt"))); });
    [fm removeItemAtPath:P(room, @"Trip") error:nil];
    PressRow(OpenCard(), @"Unpack to a New Folder Here");
    UNTIL(Exists(P(room, @"trip/plan.txt")));
    Wait(0.2);
    sentAway = nil;
    Answered(out, ^{ PressRow(OpenCard(), @"Open in Another Program"); UNTIL(sentAway != nil); });
    EQUALS(sentAway.firstObject.path, P(room, @"trip.zip"));

    // Names in the letters of another language.
    [app.left go:In(P(room, @"old.zip"), nil)];
    UNTIL(!Pill(app.left).hidden && [app.left.path isEqualToString:In(P(room, @"old.zip"), nil)]);
    poppedUp = nil;
    Answered(out, ^{ PressRow(OpenCard(), @"Letters in Names"); UNTIL(poppedUp != nil); });
    CHECK(poppedUp.numberOfItems == (NSInteger)MGLanguage.codes.count);
    Choose(poppedUp, [MGLanguage nameOf:@"uk"]);
    UNTIL(Shows(app.left, @"Рахунки.txt"));
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [fm removeItemAtPath:room error:nil]; [fm removeItemAtPath:out error:nil];
}

static void TestGitRest(void) {
    if (!MGGitProgram.find) { puts("skipped: no Git"); return; }
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *shop = MakeHistory(P(home, @"RestPast")), *patch = P(home, @"one.patch");
    Put(shop, @"index.html", @"<h1>Shop of Alex</h1>\n<p>Open every day from 8 to 17</p>\n");
    [app.left go:shop]; [app.right go:right];
    UNTIL([app.left.repo.place.root.lastPathComponent isEqualToString:@"shop"] && app.left.repo.status.ahead == 1);
    MGGitRepo *repo = app.left.repo;
    MGGitWindow *git = [MGGitWindow open:repo page:MGGitPageHistory path:nil];
    NSWindow *w = git.window;
    MGGitHistory *h = git.history;
    UNTIL(h.list.count == 12 && !git.isBusy);
    // Only the current branch, one branch, all of them.
    NSPopUpButton *filter = [h valueForKey:@"filter"];
    [filter.menu performActionForItemAtIndex:1];
    UNTIL(h.list.count == 9 || h.list.count == 10);
    [filter.menu performActionForItemAtIndex:0];
    UNTIL(h.list.count == 12);
    // Return on a commit opens the window of differences; two of them are compared with each other.
    h.list.selected = 2; h.list.chosen(); h.list.opened();
    UNTIL(MGGitCompare.current.window.visible && MGGitCompare.current.diff.places > 0);
    MGGitCompare *c = MGGitCompare.current;
    MGGitList *(^files)(void) = ^MGGitList *{ return [c valueForKey:@"list"]; };   // the window builds it again
    [h.list.table selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, 2)] byExtendingSelection:NO];
    PressItem(CommitItem(git, 1, @"Compare the Selected Ones"));
    UNTIL(files().count == 2 && c.diff.added + c.diff.removed > 0);
    // Marked, and compared with the files on disk.
    PressItem(CommitItem(git, 5, @"Mark as First for Comparing"));
    CHECK(MGGitCompare.marked != nil);
    PressItem(CommitItem(git, 1, [@"Compare with " stringByAppendingString:MGGitCompare.marked.name]));
    UNTIL(files().count >= 1 && c.diff.places > 0);
    PressItem(CommitItem(git, 1, @"Compare with the Files on Disk"));
    UNTIL(files().count == 1 && c.diff.added == 1 && c.diff.removed == 1);
    // Changed over: what was added is removed now.
    Put(shop, @"index.html", @"<h1>Shop of Alex</h1>\n");
    WindowKey(c.window, 'r', NSEventModifierFlagCommand);
    UNTIL(c.diff.added == 0 && c.diff.removed == 1);
    [(NSButton *)Find(c.window.contentView.superview, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [v.toolTip isEqualToString:@"Swap"]; }) performClick:nil];
    UNTIL(c.diff.added == 1 && c.diff.removed == 0);
    // Another version from the menu, one that does not exist, and one by its name.
    __block NSMenu *menu;
    poppedUp = nil;
    Answered(home, ^{ [c performSelector:NSSelectorFromString(@"choose:") withObject:nil]; menu = poppedUp; });
    CHECK(menu != nil);
    UNTIL([menu itemWithTitle:@"Latest Commits"].submenu.numberOfItems > 5);
    CHECK([menu itemWithTitle:@"Tags"].submenu.numberOfItems == 2 && [menu itemWithTitle:@"Branches"].submenu.numberOfItems >= 3);
    Choose(menu, @"Another Version…");
    UNTIL(c.window.attachedSheet != nil);
    NSTextField *(^field)(void) = ^NSTextField *{ return Find(c.window.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable; }); };
    field().stringValue = @"v7";
    PressIn(c.window.attachedSheet, @"Compare");
    UNTIL(c.window.attachedSheet && Says(c.window.attachedSheet, @"There is no version “v7”."));
    PressIn(c.window.attachedSheet, @"OK");
    UNTIL(!c.window.attachedSheet);
    Choose(menu, @"Another Version…");
    UNTIL(field() != nil);
    field().stringValue = @"v1.0";
    PressIn(c.window.attachedSheet, @"Compare");
    UNTIL(!c.window.attachedSheet && files().count > 2);
    // From difference to difference through all files, the search, the spaces and the keys.
    for (int i = 0; i < 12; i++) WindowKey(c.window, '\r', 0);
    CHECK(files().selected == (NSInteger)files().count - 1);
    for (int i = 0; i < 12; i++) { WindowKey(c.window, '\r', NSEventModifierFlagShift); Wait(0.03); }
    CHECK(files().selected == 0);
    PressRow(c.window.contentView.superview, @"Ignore Spaces"); PressRow(c.window.contentView.superview, @"Ignore Spaces");
    WindowKey(c.window, 'f', NSEventModifierFlagCommand);
    WindowKey(c.window, NSF6FunctionKey, 0);
    WindowKey(c.window, 27, 0);
    if (c.window.visible) WindowKey(c.window, 'w', NSEventModifierFlagCommand);
    UNTIL(!c.window.visible);
    MGGitCompare.marked = nil;
    // The changes of one commit as a file, its number, and its file from the menu of the list.
    Answered(patch, ^{ PressItem(CommitItem(git, 1, @"Save Changes as a Patch…")); UNTIL(Exists(patch)); });
    CHECK([Text(patch) containsString:@"9 to 17"]);
    PressItem(CommitItem(git, 1, @"Copy Number"));
    CHECK([NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString].length == 40);
    PressItem(CommitItem(git, 0, @"Go to the changes"));
    CHECK(git.page == MGGitPageChanges);
    [w close];
    UNTIL(!w.visible);
    // The past of the folder in the panel, chosen from the same menu.
    poppedUp = nil;
    [app panelBecameActive:app.left];
    Answered(home, ^{ Send(@"gitPast:"); UNTIL(poppedUp != nil); });
    UNTIL([poppedUp itemWithTitle:@"Tags"].submenu.numberOfItems == 2);
    Choose([poppedUp itemWithTitle:@"Tags"].submenu, @"v1.0");
    UNTIL(Shows(app.left, @"index.html") && !Shows(app.left, @"contact.html"));
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [fm removeItemAtPath:P(home, @"RestPast") error:nil]; [fm removeItemAtPath:patch error:nil];
}

static void TestRest(void) {
    TestArchiveRest();
    TestGitRest();
    TestEditorRest();
    TestBackupRest();
}
