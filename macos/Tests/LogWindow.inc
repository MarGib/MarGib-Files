// The window of the problem log: what it shows is what is copied, hiding names, deleting, switching off.
#import "MGLog.h"
#import "MGLogWindow.h"

static void CheckReadable(NSWindow *window, NSString *where);
static NSString *LogShown(NSWindow *w) { return ((NSTextView *)Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class] && !((NSTextView *)v).fieldEditor; })).string; }

static void LookAtLog(NSString *code) {
    MGLog.folder = P(home, @"Library/Logs/MarGib Files");
    [MGLog start];
    [MGLog lookBack:nil];
    [MGLog error:MGPosixError(EIO, P(left, @"Contracts/Lease 2026.pdf")) area:@"copy" path:nil to:right];
    [MGLog error:[NSError errorWithDomain:NSURLErrorDomain code:-1001 userInfo:@{ NSLocalizedDescriptionKey: @"The request timed out." }] area:@"server" path:@"sftp://alex:TAJNE@example.com/web/index.html" to:nil];
    Send(@"problemLog:");
    NSWindow *w = WindowTitled(L(@"Problem Log"));
    UNTIL([LogShown(w) containsString:@"index.html"]);
    [w layoutIfNeeded];
    CheckFits(w.contentView, [code stringByAppendingString:@", problem log"]);
    ShotOf(w, [code stringByAppendingString:@"-problem-log"]);
}

static void TestLogWindow(void) {
    NSInteger updates = [NSApp.helpMenu indexOfItemWithTarget:nil andAction:@selector(checkForUpdates:)];
    CHECK([NSApp.helpMenu indexOfItemWithTarget:nil andAction:@selector(problemLog:)] == updates + 1);
    LookAtLog(@"en");
    NSWindow *w = WindowTitled(@"Problem Log");
    CheckReadable(w, @"problem log");
    CHECK(w.sheetParent == nil && !NSApp.modalWindow && !Sheet());
    NSString *all = LogShown(w);
    CHECK([all hasPrefix:@"MarGib Files "] && [all containsString:@"\nSystem: macOS "] && [all containsString:@"\nLanguage: en; theme: "] && [all containsString:@"Lease 2026.pdf"] && ![all containsString:@"TAJNE"]);
    PressIn(w, @"Copy");
    EQUALS([NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString], all);
    NSButton *hide = Box(w, @"Hide names"), *record = Box(w, @"Record problems");
    CHECK(hide.state == NSControlStateValueOff && record.state == NSControlStateValueOn);
    [hide performClick:nil];
    UNTIL(![LogShown(w) containsString:@"Lease"]);
    CHECK([LogShown(w) containsString:@"path=\"<1>.pdf\" to=\"<2>\""] && ![LogShown(w) containsString:@"example.com"] && ![LogShown(w) containsString:@"timed out"]);
    ShotOf(w, @"problem-log-hidden");
    PressIn(w, @"Copy");
    EQUALS([NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString], LogShown(w));
    PressIn(w, @"Delete Log");
    UNTIL([LogShown(w) isEqualToString:@"No problems have been recorded."]);
    CHECK(!ButtonNamed(w.contentView, @"Copy").enabled && !ButtonNamed(w.contentView, @"Save As…").enabled && !ButtonNamed(w.contentView, @"Delete Log").enabled && !Sheet());
    ShotOf(w, @"problem-log-empty");
    // Switched off, nothing more is noted.
    [record performClick:nil];
    CHECK(![NSUserDefaults.standardUserDefaults boolForKey:@"problemLog"]);
    [MGLog remove];
    [MGLog error:MGError(@"not noted") area:@"other" path:nil to:nil];
    CHECK(!MGLog.text);
    [record performClick:nil];
    CHECK([NSUserDefaults.standardUserDefaults boolForKey:@"problemLog"]);
    // A window that says what went wrong leaves a note as well; the same error once.
    NSError *e = MGPosixError(EACCES, P(left, @"closed.txt"));
    MGShowError(app.window, e);
    [MGLog error:e area:@"other" path:nil to:nil];
    UNTIL([MGLog.text containsString:@"closed.txt"]);
    CHECK([MGLog.text componentsSeparatedByString:@"path="].count == 2);
    Press(@"OK");
    UNTIL(!Sheet());
    // Opened again it is fresh, and names are not hidden. Escape closes it.
    Send(@"problemLog:");
    w = WindowTitled(@"Problem Log");
    UNTIL([LogShown(w) containsString:@"closed.txt"]);
    CHECK(Box(w, @"Hide names").state == NSControlStateValueOff);
    WindowKey(w, 27, 0);
    UNTIL(!w.visible);
    [MGLog end];
    [MGLog remove];
}

static void TestLogWords(NSString *code) {
    LookAtLog(code);
    [WindowTitled(L(@"Problem Log")) close];
    [MGLog end];
    [MGLog remove];
}
