// Archives in the window: a folder of the panel, its card, copying out, passwords, packing, comparing and searching.
#import "MGArchiveWork.h"
#import "MGGitPill.h"
#import "MGPack.h"
#import "MGReader.h"
#import "MGProcess.h"

static NSString *In(NSString *archive, NSString *inside) { NSString *key = [MGArchiveSpace pathInto:archive]; return inside.length ? P(key, inside) : key; }
static NSString *Text(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; }
static void Zip(NSString *folder, NSArray<NSString *> *arguments) { CHECK([MGProcess run:@"/usr/bin/zip" arguments:arguments folder:folder input:nil].status == 0); }
static MGGitPill *Pill(MGPanel *p) { return [p valueForKey:@"pill"]; }
static MGPathBar *Crumbs(MGPanel *p) { return (MGPathBar *)p.pathBar; }
static NSView *ArchiveCard(void) {
    for (NSWindow *w in NSApp.windows) { NSView *card = w.visible && w.contentView ? Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGPopCard.class]; }) : nil; if (card) return card; }
    return nil;
}
static NSView *OpenCard(void) {
    [app panel:app.left showsCardAt:Pill(app.left)];
    if (!ArchiveCard()) [app panel:app.left showsCardAt:Pill(app.left)];   // the last one was still there
    UNTIL(ArchiveCard() != nil);
    return ArchiveCard();
}

static void TestPacked(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *room = P(left, @"packed"), *out = P(right, @"taken");
    [fm createDirectoryAtPath:P(room, @"Trip/2026/July") withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:out withIntermediateDirectories:YES attributes:nil error:nil];
    [@"plan of the trip" writeToFile:P(room, @"Trip/plan.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"first day" writeToFile:P(room, @"Trip/2026/day.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"warm" writeToFile:P(room, @"Trip/2026/July/weather.md") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"#!/bin/sh\n" writeToFile:P(room, @"Trip/run.sh") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"beside" writeToFile:P(room, @"beside.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    MakePicture(P(room, @"Trip/beach.jpg"), 400, 300, nil);
    Zip(room, @[@"-qr", @"one.zip", @"Trip"]);
    Zip(room, @[@"-qr", @"many.zip", @"Trip", @"beside.txt"]);
    Zip(room, @[@"-qr", @"-P", @"right", @"locked.zip", @"beside.txt"]);
    Zip(room, @[@"-qr", @"outer.zip", @"one.zip"]);
    CHECK(([MGProcess run:@"/usr/bin/tar" arguments:@[@"-cf", @"many.tar", @"Trip", @"beside.txt"] folder:room input:nil].status == 0));
    [fm copyItemAtPath:P(room, @"one.zip") toPath:P(room, @"paper.docx") error:nil];
    [@"no archive at all" writeToFile:P(room, @"broken.zip") atomically:YES encoding:NSUTF8StringEncoding error:nil];

    [app.left go:room];
    [app.right go:out];
    UNTIL(Shows(app.left, @"many.zip") && [app.right.path isEqualToString:out]);

    // Open like a folder, and out again with the cursor on the archive.
    Select(app.left, @[@"many.zip"]);
    Send(@"openSelected:");
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), nil)] && Shows(app.left, @"Trip"));
    CHECK(Shows(app.left, @"beside.txt"));
    NSArray<NSString *> *titles = Crumbs(app.left).titles;
    CHECK([titles.lastObject isEqualToString:@"many.zip"] && [titles[titles.count - 2] isEqualToString:@"packed"]);
    CHECK([Crumbs(app.left).files containsIndex:titles.count - 1] && Crumbs(app.left).files.count == 1);
    CHECK(!Pill(app.left).hidden && [Pill(app.left).accessibilityLabel hasPrefix:@"ZIP, files: 6"]);
    CHECK([AllTexts(app.window) containsString:@"after unpacking"]);
    CheckFits(app.window.contentView, @"archive");
    Shot(@"archive");
    [app.left go:In(P(room, @"many.zip"), @"Trip/2026")];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), @"Trip/2026")] && Shows(app.left, @"day.txt"));
    titles = Crumbs(app.left).titles;
    CHECK(([[titles subarrayWithRange:NSMakeRange(titles.count - 4, 4)] isEqual:@[@"packed", @"many.zip", @"Trip", @"2026"]]));
    Send(@"goUp:");
    UNTIL([app.left.cursor->name isEqualToString:@"2026"]);
    Crumbs(app.left).clicked(titles.count - 3);   // the archive itself
    UNTIL([app.left.cursor->name isEqualToString:@"Trip"] && [app.left.path isEqualToString:In(P(room, @"many.zip"), nil)]);
    Send(@"goUp:");
    UNTIL([app.left.path isEqualToString:room] && [app.left.cursor->name isEqualToString:@"many.zip"]);

    // Dragged to Finder or another program: that says where it wants the file, and the file comes there.
    NSError *(^drag)(NSString *, NSString *, void (^)(void)) = ^NSError *(NSString *name, NSString *to, void (^meanwhile)(void)) {
        NSUInteger row = [[app.left.items valueForKey:@"path"] indexOfObject:P(app.left.path, name)];
        NSFilePromiseProvider *file = (id)[(id<NSTableViewDataSource>)app.left tableView:[NSTableView new] pasteboardWriterForRow:row];
        CHECK([file isKindOfClass:NSFilePromiseProvider.class]);
        CHECK([[file.delegate filePromiseProvider:file fileNameForType:file.fileType] isEqualToString:name]);
        __block NSError *problem;
        __block BOOL done = NO;
        [file.delegate filePromiseProvider:file writePromiseToURL:[NSURL fileURLWithPath:P(to, name)] completionHandler:^(NSError *e) { problem = e; done = YES; }];
        if (meanwhile) meanwhile();
        UNTIL(done && !app.queue.busy);
        return problem;
    };
    NSString *desk = P(right, @"desk");
    [fm createDirectoryAtPath:desk withIntermediateDirectories:YES attributes:nil error:nil];
    [app.left go:In(P(room, @"many.zip"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), nil)] && Shows(app.left, @"Trip") && Shows(app.left, @"beside.txt"));
    CHECK(!drag(@"beside.txt", desk, nil) && [Text(P(desk, @"beside.txt")) isEqualToString:@"beside"]);
    CHECK(!drag(@"Trip", desk, nil) && [Text(P(desk, @"Trip/2026/July/weather.md")) isEqualToString:@"warm"] && Exists(P(desk, @"Trip/beach.jpg")));
    [app.left go:In(P(room, @"many.tar"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.tar"), nil)] && Shows(app.left, @"beside.txt"));
    [fm removeItemAtPath:P(desk, @"beside.txt") error:nil];
    CHECK(!drag(@"beside.txt", desk, nil) && [Text(P(desk, @"beside.txt")) isEqualToString:@"beside"]);
    CHECK([fm contentsOfDirectoryAtPath:desk error:nil].count == 2);
    [fm removeItemAtPath:desk error:nil];
    [app.left go:room];
    UNTIL([app.left.path isEqualToString:room] && Shows(app.left, @"many.zip"));

    // An address leads into it, and is copied as one.
    [app.left find:P(room, @"many.zip/Trip/2026")];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), @"Trip/2026")] && Shows(app.left, @"day.txt"));
    Select(app.left, @[@"day.txt"]);
    Send(@"copyPath:");
    CHECK([[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] isEqualToString:P(room, @"many.zip/Trip/2026/day.txt")]);
    [app runCommand:@"cd July"];
    UNTIL(Shows(app.left, @"weather.md"));
    [app runCommand:@"cd .."];
    UNTIL(Shows(app.left, @"day.txt"));
    [app.left find:P(room, @"beside.txt")];
    UNTIL([app.left.path isEqualToString:room] && [app.left.cursor->name isEqualToString:@"beside.txt"]);

    // What cannot be done is grey and says why; copying out is called what it is.
    [app.left go:In(P(room, @"many.tar"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.tar"), nil)] && Shows(app.left, @"Trip"));
    [app.left focusList];
    Select(app.left, @[@"beside.txt"]);
    NSMenuItem *(^item)(NSString *) = ^(NSString *action) { return [[NSMenuItem alloc] initWithTitle:@"x" action:NSSelectorFromString(action) keyEquivalent:@""]; };
    for (NSString *action in @[@"rename:", @"newFolder:", @"moveToTrash:", @"moveToOther:", @"edit:", @"setTag:", @"terminalHere:"]) { NSMenuItem *i = item(action); CHECK(![app validateMenuItem:i] && i.toolTip.length); }
    for (NSString *action in @[@"copyToOther:", @"copy:", @"view:", @"quickLook:", @"unpack:", @"pack:", @"checksums:", @"search:", @"copyPath:"]) CHECK([app validateMenuItem:item(action)]);
    NSArray<NSButton *> *keys = (NSArray *)app.keyRow.subviews;
    CHECK([keys[3].accessibilityLabel isEqualToString:@"Extract"] && [keys[3].attributedTitle.string hasSuffix:@"Extract"] && keys[3].enabled);
    for (NSNumber *i in @[@0, @2, @4, @5, @6]) CHECK(!keys[i.unsignedIntegerValue].enabled && keys[i.unsignedIntegerValue].toolTip.length > 20);

    // F5 takes out what is selected.
    Send(@"copyToOther:");
    UNTIL([Text(P(out, @"beside.txt")) isEqualToString:@"beside"] && !app.queue.busy);
    Select(app.left, @[@"Trip"]);
    Send(@"copyToOther:");
    UNTIL([Text(P(out, @"Trip/2026/July/weather.md")) isEqualToString:@"warm"] && !app.queue.busy);
    Send(@"undo:");
    UNTIL(!Exists(P(out, @"Trip")));
    // F5 the other way is refused.
    [app.right focusList];
    UNTIL(app.active == app.right);
    Select(app.right, @[@"beside.txt"]);
    CHECK([keys[3].accessibilityLabel isEqualToString:@"Copy"] && keys[0].enabled && keys[6].enabled);
    Send(@"copyToOther:");
    CHECK(!Sheet() && !app.queue.busy && [AllTexts(app.window) containsString:@"This archive can only be read."]);
    [app.left focusList];
    NSView *closed = OpenCard();
    CHECK([AllTexts(closed.window) containsString:@"Read only"]);
    [app closeCard];

    // Programs do not start; other files open as a copy that nobody can change by mistake.
    [app.left go:In(P(room, @"many.zip"), @"Trip")];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), @"Trip")] && Shows(app.left, @"run.sh"));
    Select(app.left, @[@"run.sh"]);
    Send(@"openSelected:");
    UNTIL(Sheet() && Says(Sheet(), @"Programs are not started from inside an archive"));
    Press(@"Cancel");
    // The preview beside the panels.
    Select(app.left, @[@"plan.txt"]);
    __block NSString *seen;
    __block NSError *problem;
    [MGFetched.shared bring:app.left.cursor asked:YES then:^(NSString *path, NSError *error) { seen = path; problem = error; }];
    UNTIL(seen != nil);
    CHECK(!problem && [Text(seen) isEqualToString:@"plan of the trip"]);

    // The card.
    [app.left go:In(P(room, @"many.zip"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), nil)] && Shows(app.left, @"Trip"));
    NSView *card = OpenCard();
    CHECK([AllTexts(card.window) containsString:@"files: 6, folders: 3"] && ![AllTexts(card.window) containsString:@"Read only"]);
    for (NSString *title in @[@"Unpack to taken", @"Unpack to a New Folder Here", @"Unpack to…", @"Check Whether the Archive Is Whole", @"Compare with the Other Panel", @"Open in Another Program"]) CHECK(ButtonNamed(card, title).enabled);
    CHECK(!ButtonNamed(card, @"Letters in Names"));
    CheckFits(card, @"archive card");
    ShotOf(card.window, @"archive card");
    [ButtonNamed(card, @"Unpack to taken") performClick:nil];
    UNTIL([Text(P(out, @"many/Trip/plan.txt")) isEqualToString:@"plan of the trip"] && Exists(P(out, @"many/beside.txt")) && !app.queue.busy);
    UNTIL([app.history.undoable.title isEqualToString:@"Unpacked to: many"]);
    Send(@"undo:");
    UNTIL(!Exists(P(out, @"many")));
    [ButtonNamed(OpenCard(), @"Check Whether the Archive Is Whole") performClick:nil];
    UNTIL(Sheet() && Says(Sheet(), @"The archive is whole. Files: 6"));
    Press(@"OK");
    // One folder inside is not put into another one.
    [app.left go:room];
    UNTIL(Shows(app.left, @"one.zip"));
    Select(app.left, @[@"one.zip"]);
    Send(@"unpack:");
    UNTIL([Text(P(out, @"Trip/2026/day.txt")) isEqualToString:@"first day"] && !app.queue.busy);
    CHECK(!Exists(P(out, @"one")));
    Send(@"unpack:");   // nothing is overwritten
    UNTIL(Exists(P(out, @"Trip (1)/2026/day.txt")) && !app.queue.busy);

    // The same files on both sides, then one that differs.
    [fm removeItemAtPath:P(out, @"Trip (1)") error:nil];
    [@"beach?" writeToFile:P(out, @"Trip/beach.jpg") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-9e6] } ofItemAtPath:P(out, @"Trip/plan.txt") error:nil];
    [app.left go:In(P(room, @"one.zip"), @"Trip")];
    [app.right go:P(out, @"Trip")];
    UNTIL(Shows(app.left, @"plan.txt") && Shows(app.right, @"plan.txt"));
    Send(@"comparePanels:");
    MGItem *(^row)(MGPanel *, NSString *) = ^MGItem *(MGPanel *p, NSString *name) { for (MGItem *it in p.items) if ([it->name isEqualToString:name]) return it; return nil; };
    UNTIL(row(app.left, @"beach.jpg")->compare == MGCompareDifferent && row(app.left, @"plan.txt")->compare == MGCompareNone);
    CHECK(row(app.right, @"beach.jpg")->compare == MGCompareDifferent && row(app.right, @"run.sh")->compare == MGCompareNone);
    Send(@"comparePanels:");
    [app.right go:In(P(room, @"many.zip"), @"Trip")];
    UNTIL([app.right.path isEqualToString:In(P(room, @"many.zip"), @"Trip")] && [MGArchiveSpace at:app.right.path] && Shows(app.right, @"plan.txt"));
    Send(@"comparePanels:");
    UNTIL([AllTexts(app.window) containsString:@"The files have the same content."]);
    Send(@"comparePanels:");
    [app.right go:out];
    UNTIL([app.right.path isEqualToString:out]);

    // Names are looked for in the whole archive.
    [app.left go:In(P(room, @"many.zip"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), nil)] && Shows(app.left, @"Trip"));
    Send(@"search:");
    UNTIL(Sheet() != nil);
    Type(0, @"*.md");
    Press(@"Search");
    MGGrid *found = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class] && !v.hidden; });
    UNTIL(found.rows.count == 1 && [found.rows[0][0] isEqualToString:@"weather.md"] && [found.rows[0][1] isEqualToString:@"Trip/2026/July"]);
    CheckFits(Sheet().contentView, @"search in an archive");
    Press(@"Go to file");
    UNTIL([app.left.path isEqualToString:In(P(room, @"many.zip"), @"Trip/2026/July")] && [app.left.cursor->name isEqualToString:@"weather.md"]);

    // An archive in an archive, and the way back.
    [app.left go:In(P(room, @"outer.zip"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"outer.zip"), nil)] && Shows(app.left, @"one.zip"));
    Select(app.left, @[@"one.zip"]);
    Send(@"openSelected:");
    UNTIL(Shows(app.left, @"Trip"));
    titles = Crumbs(app.left).titles;
    CHECK([titles.lastObject isEqualToString:@"one.zip"] && [titles[titles.count - 2] isEqualToString:@"outer.zip"] && Crumbs(app.left).files.count == 2);
    Send(@"goUp:");
    UNTIL(Shows(app.left, @"one.zip") && [app.left.cursor->name isEqualToString:@"one.zip"]);

    // A document that is an archive inside opens as one only when asked; what is none says so.
    [app.left go:room];
    UNTIL(Shows(app.left, @"paper.docx"));
    Select(app.left, @[@"paper.docx"]);
    CHECK([[app menuForPanel:app.left] indexOfItemWithTitle:@"Open as Archive"] >= 0);
    Send(@"browseArchive:");
    UNTIL([app.left.path isEqualToString:In(P(room, @"paper.docx"), nil)] && Shows(app.left, @"Trip"));
    Send(@"goUp:");
    UNTIL(Shows(app.left, @"broken.zip"));
    Select(app.left, @[@"beside.txt"]);
    CHECK([[app menuForPanel:app.left] indexOfItemWithTitle:@"Open as Archive"] < 0);
    Send(@"browseArchive:");
    UNTIL(Sheet() && Says(Sheet(), @"This is not an archive that can be opened here."));
    Press(@"OK");
    Select(app.left, @[@"broken.zip"]);
    Send(@"openSelected:");
    Press(@"OK");
    UNTIL([app.left.path isEqualToString:room]);

    // A password is asked for only when something is to come out, and again when it does not fit.
    [app.left go:In(P(room, @"locked.zip"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"locked.zip"), nil)] && Shows(app.left, @"beside.txt"));
    CHECK(!Sheet() && [Pill(app.left).accessibilityLabel containsString:@"Protected with a password"]);
    [fm removeItemAtPath:P(out, @"beside.txt") error:nil];
    UNTIL(!Shows(app.right, @"beside.txt"));
    Select(app.left, @[@"beside.txt"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() && Says(Sheet(), @"is protected with a password"));
    CHECK(Says(Sheet(), @"The program remembers it only while the archive is open."));
    Shot(@"archive password");
    Type(0, @"wrong");
    Press(@"Continue");
    UNTIL(Sheet() && Says(Sheet(), @"This password does not fit. Try again."));
    CHECK(!Exists(P(out, @"beside.txt")));
    Type(0, @"right");
    Press(@"Continue");
    UNTIL([Text(P(out, @"beside.txt")) isEqualToString:@"beside"] && !app.queue.busy);
    [fm removeItemAtPath:P(out, @"beside.txt") error:nil];
    UNTIL(!Shows(app.right, @"beside.txt"));
    Select(app.left, @[@"beside.txt"]);
    Send(@"copyToOther:");   // known now
    UNTIL([Text(P(out, @"beside.txt")) isEqualToString:@"beside"] && !app.queue.busy);
    CHECK(!Sheet());

    // Packing: the name follows the format, and what is there stays.
    [app.left go:room];
    UNTIL(Shows(app.left, @"Trip"));
    Select(app.left, @[@"Trip", @"beside.txt"]);
    Send(@"pack:");
    UNTIL(Sheet() != nil);
    NSSegmentedControl *format = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSegmentedControl.class] && ((NSSegmentedControl *)v).segmentCount == 5; });
    NSTextField *name = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable; });
    CHECK(format && !format.selectedSegment && [name.stringValue isEqualToString:@"packed.zip"] && Says(Sheet(), @"Opens on every computer."));
    CHECK(name.currentEditor && NSEqualRanges(name.currentEditor.selectedRange, NSMakeRange(0, 6)));
    CheckFits(Sheet().contentView, @"pack");
    Shot(@"pack");
    for (NSInteger i = 1; i <= 5; i++) {
        format.selectedSegment = i % 5;
        [format sendAction:format.action to:format.target];
        CHECK(([name.stringValue isEqualToString:@[@"packed.zip", @"packed.7z", @"packed.tar.gz", @"packed.tar.xz", @"packed.tar.zst"][i % 5]]));
    }
    CGFloat low = Sheet().frame.size.height;
    [ButtonNamed(Sheet().contentView, @"Password and speed") performClick:nil];
    Wait(0.1);
    CHECK(Sheet().frame.size.height > low + 60);
    NSSecureTextField *secret = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSecureTextField.class] && !v.hiddenOrHasHiddenAncestor; });
    secret.stringValue = @"safe";
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:secret];
    CHECK(Says(Sheet(), @"A lost password cannot be recovered.") && !ButtonNamed(Sheet().contentView, @"Pack").enabled);
    CheckFits(Sheet().contentView, @"pack with a password");
    Shot(@"pack password");
    secret.stringValue = @"";
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:secret];
    CHECK(ButtonNamed(Sheet().contentView, @"Pack").enabled);
    Type(0, @"both");
    Press(@"Pack");
    UNTIL(Shows(app.left, @"both.zip") && !app.queue.busy);
    [app.left go:In(P(room, @"both.zip"), nil)];
    UNTIL([app.left.path isEqualToString:In(P(room, @"both.zip"), nil)] && Shows(app.left, @"Trip") && Shows(app.left, @"beside.txt"));
    // Files of an archive can be packed again; the new one goes where something can be written.
    Select(app.left, @[@"beside.txt"]);
    Send(@"pack:");
    Type(0, @"again");
    Press(@"Pack");
    UNTIL(Exists(P(out, @"again.zip")) && !app.queue.busy);

    // A 7Z whose names are secret too asks before it shows anything.
    NSString *cases = [fm.currentDirectoryPath stringByAppendingPathComponent:@"../shared/archives/cases"];
    [fm copyItemAtPath:P(cases, @"hidden-names.7z") toPath:P(room, @"secret.7z") error:nil];
    [app.left go:In(P(room, @"secret.7z"), nil)];
    UNTIL(Sheet() && Says(Sheet(), @"is protected with a password"));
    Type(0, @"wrong");
    Press(@"Continue");
    UNTIL(Sheet() && Says(Sheet(), @"This password does not fit. Try again."));
    Type(0, @"Zażółć 7!");
    Press(@"Continue");
    UNTIL([app.left.path isEqualToString:In(P(room, @"secret.7z"), nil)] && Shows(app.left, @"photos"));
    Select(app.left, @[@"photos"]);
    Send(@"copyToOther:");
    UNTIL(Exists(P(out, @"photos")) && !app.queue.busy);
    CHECK(!Sheet() && [fm subpathsOfDirectoryAtPath:P(out, @"photos") error:nil].count > 1);

    // RAR in parts: the last part opens the whole.
    for (int i = 1; i <= 9; i++) [fm copyItemAtPath:P(cases, ([NSString stringWithFormat:@"parts5.part%d.rar", i])) toPath:P(room, ([NSString stringWithFormat:@"parts5.part%d.rar", i])) error:nil];
    NSArray<NSString *> *parts = [[fm contentsOfDirectoryAtPath:room error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'parts5'"]];
    parts = [parts sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    CHECK(parts.count > 2);
    [app.left go:room];
    UNTIL(Shows(app.left, parts.lastObject));
    Select(app.left, @[parts.lastObject]);
    Send(@"openSelected:");
    UNTIL(Shows(app.left, @"photos"));
    CHECK([Pill(app.left).accessibilityLabel hasPrefix:@"RAR"]);
    Send(@"goUp:");
    UNTIL([app.left.path isEqualToString:room] && Shows(app.left, parts[1]));

    // The archive goes away while it is shown.
    [fm removeItemAtPath:P(room, @"both.zip") error:nil];
    Send(@"refresh:");
    UNTIL([app.left.path isEqualToString:room]);
    if (Sheet()) Press(@"OK");
    [app.left go:left];
    [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
    [fm removeItemAtPath:room error:nil];
    [fm removeItemAtPath:out error:nil];
}

static NSString *Inside(NSString *archive, NSString *file) {
    MGProcess *r = [MGProcess run:@"/usr/bin/unzip" arguments:@[@"-p", archive, file] folder:nil input:nil];
    return r.status ? nil : [[NSString alloc] initWithData:r.output encoding:NSUTF8StringEncoding];
}

/// A ZIP is changed like a folder, and everything can be taken back.
static void TestPackedChanges(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *room = P(left, @"changed"), *out = P(right, @"beside"), *zip = P(room, @"box.zip"), *key = In(zip, nil);
    [fm createDirectoryAtPath:P(room, @"d/e") withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:P(out, @"set") withIntermediateDirectories:YES attributes:nil error:nil];
    [@"one" writeToFile:P(room, @"d/one.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"two words" writeToFile:P(room, @"d/e/two.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"top" writeToFile:P(room, @"top.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"new" writeToFile:P(out, @"set/new.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"other top" writeToFile:P(out, @"top.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"goes in" writeToFile:P(out, @"mover.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Zip(room, @[@"-qr", @"box.zip", @"d", @"top.txt"]);
    NSData *first = [NSData dataWithContentsOfFile:zip];
    [app.left go:key];
    [app.right go:out];
    UNTIL([app.left.path isEqualToString:key] && Shows(app.left, @"top.txt") && [app.right.path isEqualToString:out] && Shows(app.right, @"set"));
    [app.left focusList];
    Select(app.left, @[@"top.txt"]);
    NSMenuItem *(^item)(NSString *) = ^(NSString *action) { return [[NSMenuItem alloc] initWithTitle:@"x" action:NSSelectorFromString(action) keyEquivalent:@""]; };
    for (NSString *action in @[@"rename:", @"newFolder:", @"newFile:", @"moveToTrash:", @"moveToOther:", @"edit:"]) CHECK([app validateMenuItem:item(action)]);
    for (NSString *action in @[@"multiRename:", @"setTag:", @"terminalHere:"]) CHECK(![app validateMenuItem:item(action)]);
    for (NSButton *b in app.keyRow.subviews) CHECK(b.enabled);
    CHECK([[app menuForPanel:app.left] indexOfItemWithTitle:@"Remove from the archive"] >= 0);

    // F7, F2 and F8.
    Send(@"newFolder:");
    UNTIL(Sheet() != nil);
    Type(0, @"fresh");
    Press(@"Create");
    UNTIL(Shows(app.left, @"fresh") && [app.left.cursor->name isEqualToString:@"fresh"]);
    Send(@"newFile:");
    UNTIL(Sheet() != nil);
    Type(0, @"empty.txt");
    Press(@"Create");
    UNTIL(Shows(app.left, @"empty.txt") && [Inside(zip, @"empty.txt") isEqualToString:@""]);
    Select(app.left, @[@"d"]);
    Send(@"renameOne:");
    UNTIL(Sheet() != nil);
    Type(0, @"dir");
    Press(@"Rename");
    UNTIL(Shows(app.left, @"dir") && !Shows(app.left, @"d") && [Inside(zip, @"dir/e/two.txt") isEqualToString:@"two words"]);
    Select(app.left, @[@"dir", @"top.txt"]);
    Send(@"moveToTrash:");
    UNTIL(Sheet() && Says(Sheet(), @"Remove from the archive: 2 items?") && Says(Sheet(), @"This can be undone as long as the archive is open."));
    CheckFits(Sheet().contentView, @"removing from an archive");
    Shot(@"archive remove");
    Press(@"Remove");
    UNTIL(!Shows(app.left, @"dir") && !Shows(app.left, @"top.txt") && Shows(app.left, @"fresh"));
    for (int i = 0; i < 4; i++) Send(@"undo:");   // faster than they can be carried out
    UNTIL([[NSData dataWithContentsOfFile:zip] isEqualToData:first] && Shows(app.left, @"d") && !Shows(app.left, @"fresh"));
    Send(@"redo:");
    UNTIL(Shows(app.left, @"fresh"));
    Send(@"undo:");
    UNTIL(!Shows(app.left, @"fresh"));

    // F5 into it, with a name that is there already.
    [app.right focusList];
    UNTIL(app.active == app.right);
    Select(app.right, @[@"set", @"top.txt"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() && [AllTexts(Sheet()) containsString:@"⌘Z brings replaced files back as long as the archive is open."]);
    CheckFits(Sheet().contentView, @"same names in an archive");
    Shot(@"archive clash");
    Press(@"Replace");
    UNTIL(!app.queue.busy && [Inside(zip, @"top.txt") isEqualToString:@"other top"] && [Inside(zip, @"set/new.txt") isEqualToString:@"new"] && Shows(app.left, @"set"));
    Send(@"undo:");
    UNTIL([[NSData dataWithContentsOfFile:zip] isEqualToData:first] && !Shows(app.left, @"set"));
    CHECK(Exists(P(out, @"set/new.txt")));
    // F6 into it and out of it.
    Select(app.right, @[@"mover.txt"]);
    Send(@"moveToOther:");
    UNTIL(!app.queue.busy && [Inside(zip, @"mover.txt") isEqualToString:@"goes in"] && !Exists(P(out, @"mover.txt")) && Shows(app.left, @"mover.txt"));
    [app.left focusList];
    UNTIL(app.active == app.left);
    Select(app.left, @[@"d"]);
    Send(@"moveToOther:");
    UNTIL(!app.queue.busy && [Text(P(out, @"d/e/two.txt")) isEqualToString:@"two words"] && !Shows(app.left, @"d"));
    CHECK(!Inside(zip, @"d/one.txt"));
    Send(@"undo:");
    UNTIL(Shows(app.left, @"d") && !Exists(P(out, @"d")) && [Inside(zip, @"d/one.txt") isEqualToString:@"one"]);
    Send(@"undo:");
    UNTIL([Text(P(out, @"mover.txt")) isEqualToString:@"goes in"] && !Shows(app.left, @"mover.txt"));

    // F4: what is saved goes back into the archive, and can be taken back.
    Select(app.left, @[@"top.txt"]);
    Send(@"edit:");
    __block NSWindow *w;
    UNTIL((w = WindowTitled(@"top.txt – box.zip")) != nil && CodeIn(w).editable);
    void (^write)(NSString *) = ^(NSString *text) {
        [CodeIn(w).view insertText:text replacementRange:NSMakeRange(0, 0)];
        [w.windowController performSelector:@selector(saveDocument:) withObject:nil];
    };
    write(@"edited ");
    UNTIL([Inside(zip, @"top.txt") isEqualToString:@"edited top"] && !app.queue.busy);
    UNTIL([AllTexts(app.window) containsString:@"Saved in the archive: top.txt"] || [AllTexts(w) containsString:@"Saved in the archive: top.txt"]);
    ShotOf(w, @"archive editor");
    // Somebody else changes the file there in the meantime.
    [@"from outside" writeToFile:P(room, @"top.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Wait(1.1);
    Zip(room, @[@"-q", @"box.zip", @"top.txt"]);
    write(@"again ");
    UNTIL(w.attachedSheet && Says(w.attachedSheet, @"This file in the archive was changed in the meantime."));
    CheckFits(w.attachedSheet.contentView, @"a file changed in the archive");
    CHECK([Inside(zip, @"top.txt") isEqualToString:@"from outside"]);
    [ButtonNamed(w.attachedSheet.contentView, @"Overwrite") performClick:nil];
    UNTIL([Inside(zip, @"top.txt") isEqualToString:@"again edited top"] && !app.queue.busy);
    [w performClose:nil];
    UNTIL(!w.visible);

    // A text inside is found.
    [app.window makeKeyAndOrderFront:nil];
    [app.left focusList];
    Send(@"search:");
    UNTIL(Sheet() != nil);
    Type(1, @"two WORDS");
    Press(@"Search");
    MGGrid *found = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class] && !v.hidden; });
    UNTIL(found.rows.count == 1 && [found.rows[0][0] isEqualToString:@"two.txt"] && [found.rows[0][1] isEqualToString:@"d/e"]);
    Press(@"Close");
    UNTIL(!Sheet());

    // When no panel shows it any more, there is nothing left to undo in it.
    [app.left go:room];
    UNTIL([app.left.path isEqualToString:room] && Shows(app.left, @"box.zip"));
    for (int i = 0; i < 60 && [app.history.undoable.title length] && [MGArchiveSpace at:key]; i++) Wait(0.1);
    [app.left go:left];
    [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
    [fm removeItemAtPath:room error:nil];
    [fm removeItemAtPath:out error:nil];
}

/// The windows for archives in one language: everything fits, also where words are long.
static void TestPackedWords(NSString *code) {
    NSString *room = P(home, @"packed words");
    NSString *(^named)(NSString *) = ^(NSString *what) { return [NSString stringWithFormat:@"%@, %@", code, what]; };
    [NSFileManager.defaultManager createDirectoryAtPath:P(room, @"Trip") withIntermediateDirectories:YES attributes:nil error:nil];
    [@"beside" writeToFile:P(room, @"beside.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [@"plan" writeToFile:P(room, @"Trip/plan.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    Zip(room, @[@"-qr", @"-P", @"right", @"Trip.zip", @"Trip", @"beside.txt"]);
    NSString *before = app.left.path;
    NSRect frame = app.window.frame;
    [app.window setContentSize:NSMakeSize(900, 560)];
    NSString *key = In(P(room, @"Trip.zip"), nil);
    [app.left go:key];
    UNTIL([app.left.path isEqualToString:key] && Shows(app.left, @"beside.txt"));
    [app.left focusList];
    [app.window layoutIfNeeded];
    CheckFits(app.window.contentView, named(@"an archive"));
    ShotOf(app.window, [code stringByAppendingString:@"-archive"]);
    NSView *card = OpenCard();
    CheckFits(card, named(@"card of an archive"));
    ShotOf(card.window, [code stringByAppendingString:@"-archive-card"]);
    [app closeCard];
    [app.window setFrame:frame display:YES];

    Select(app.left, @[@"beside.txt"]);
    Send(@"checksums:");   // needs the file itself
    UNTIL(Sheet() && Says(Sheet(), L(@"The program remembers it only while the archive is open.")));
    CheckFits(Sheet().contentView, named(@"password of an archive"));
    Press(L(@"Cancel"));
    UNTIL(!Sheet());

    [app.left go:room];
    UNTIL([app.left.path isEqualToString:room] && Shows(app.left, @"Trip"));
    Select(app.left, @[@"Trip", @"beside.txt"]);
    Send(@"pack:");
    UNTIL(Sheet() != nil);
    [ButtonNamed(Sheet().contentView, L(@"Password and speed")) performClick:nil];
    NSSecureTextField *secret = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSecureTextField.class] && !v.hiddenOrHasHiddenAncestor; });
    secret.stringValue = @"safe";
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:secret];
    CheckFits(Sheet().contentView, named(@"packing"));
    ShotOf(Sheet(), [code stringByAppendingString:@"-pack"]);
    NSSegmentedControl *format = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSegmentedControl.class] && ((NSSegmentedControl *)v).segmentCount == 5; });
    for (NSInteger i = 1; i < 5; i++) {
        format.selectedSegment = i;
        [format sendAction:format.action to:format.target];
        CheckFits(Sheet().contentView, named(@"packing in another format"));
    }
    Press(L(@"Cancel"));
    UNTIL(!Sheet());
    [app.left go:before];
    UNTIL([app.left.path isEqualToString:before]);
    [NSFileManager.defaultManager removeItemAtPath:room error:nil];
}
