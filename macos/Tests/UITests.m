// Drives the real application through its menus and keyboard, in a throwaway home folder. Run by "./build.sh test".
// The same program takes the pictures of the README: "./build.sh screenshots".
#import "MGGitSpace.h"
#import <sys/clonefile.h>
#import "MGCode.h"
#import "MGDiffView.h"
#import "MGEditor.h"
#import "MGPanel.h"
#import "MGTabs.h"
#import "MGLook.h"
#import "MGLookSide.h"
#import "MGRead.h"
#import "MGSheets.h"
#import "MGSpread.h"
#import "MGRemote.h"
#import "MGServerWork.h"
#import <AVFoundation/AVFoundation.h>
#import "MGArchive.h"
#import "MGIcons.h"
#import "MGInstall.h"
#import "MGMovie.h"
#import "MGHelp.h"
#import "MGUpdate.h"
#import "MGUpdateBar.h"
#import "MGMain.h"
#import "MGPhoneWindow.h"
#import "MGPhotoFolder.h"
#import "MGPhotoTable.h"
#import "MGPhone.h"
#import "MGPhoneSpace.h"
#import "MGFetched.h"
#import <Quartz/Quartz.h>
#import "MGPlan.h"
#import "MGVisuals.h"
#import "MGLocalization.h"
#import "MGUI.h"
#import <DiskArbitration/DiskArbitration.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <sys/sysctl.h>
#import <sys/resource.h>
#import <mach/mach.h>
#import <sys/time.h>
#import <sys/xattr.h>

static int checks, failures;
#define CHECK(x) do { checks++; if (!(x)) { failures++; printf("FAILED %s:%d: %s\n", __FILE_NAME__, __LINE__, #x); Failed(); } } while (0)
/// With MG_STOP=n the n-th failure ends the test, with a picture of what was there.
static void Failed(void);

@interface MGMain (Test)
- (void)displayOptionsChanged:(NSNotification *)n;
- (NSArray<NSURL *> *)previewItems;
@end
@interface MGPanel (Test)
- (NSString *)longNameAt:(NSInteger)row;
- (void)followCloud;
@end
@interface MGPlayer (Test)
- (void)seekTo:(double)t exact:(BOOL)exact;
- (void)peek:(double)fraction;
- (void)note:(NSString *)text button:(NSString *)title run:(MGBlock)run;
- (void)waitForCloud;
- (void)showDownload;
- (void)stopDownload;
- (void)showCaptionsMenu;
@end
/// Behind a locked screen the windows of the system do not go away and nothing sounds, which says nothing about the program.
static BOOL Locked(NSString *what) {
    if (![((__bridge_transfer NSDictionary *)CGSessionCopyCurrentDictionary())[@"CGSSessionScreenIsLocked"] boolValue]) return NO;
    if (what) printf("skipped behind a locked screen: %s\n", what.UTF8String);
    return YES;
}
static MGMain *app;
static NSString *home, *left, *right;

static void Wait(double seconds) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]]; }

/// Runs the event loop until the condition holds, at most five seconds.
static BOOL Until(BOOL (^condition)(void)) {
    for (int i = 0; i < 250; i++) @autoreleasepool { if (condition()) return YES; Wait(0.02); }   // looking must not keep anything alive
    return condition();
}
#define UNTIL(x) CHECK(Until(^BOOL { return (BOOL)(x); }))

static NSString *P(NSString *folder, NSString *name) { return [folder stringByAppendingPathComponent:name]; }
static BOOL Exists(NSString *path) { return [MGFileOps exists:path]; }
static void Send(NSString *action) {
    if ([action isEqualToString:@"undo:"]) Wait(0.1);   // a job is over on its own thread, and the main one hears of it a moment later
    [NSApp sendAction:NSSelectorFromString(action) to:app from:nil];
}

static void Key(unichar key, NSEventModifierFlags flags) {
    NSString *s = [NSString stringWithCharacters:&key length:1];
    NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0
        windowNumber:app.window.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0];
    if (![NSApp.mainMenu performKeyEquivalent:e]) [app.window.firstResponder keyDown:e];
    Wait(0.05);
}

/// A menu shortcut as the keyboard sends it: by the key, with the letters worked out by the system. Not posted anywhere.
static BOOL Shortcut(CGKeyCode code, CGEventFlags flags) {
    CGEventRef press = CGEventCreateKeyboardEvent(NULL, code, true);
    CGEventSetFlags(press, flags);
    NSEvent *e = [NSEvent eventWithCGEvent:press];
    CFRelease(press);
    return [NSApp.mainMenu performKeyEquivalent:e];
}

static void CheckFits(NSView *v, NSString *where);
static void CheckFitsInside(NSView *v, NSString *where);

static id Find(NSView *root, BOOL (^test)(NSView *)) {
    if (test(root)) return root;
    for (NSView *v in root.subviews) { id found = Find(v, test); if (found) return found; }
    return nil;
}
static NSWindow *Sheet(void) { NSWindow *w = app.window.attachedSheet; while (w.attachedSheet) w = w.attachedSheet; return w; }

/// The window of the settings, when it is open. It is no sheet: the main window stays usable.
static NSWindow *Settings(void) { return app.settingsWindow.visible ? app.settingsWindow : nil; }
static void CloseSettings(void) { [app.settingsWindow performClose:nil]; UNTIL(!Settings()); }

static NSButton *ButtonNamed(NSView *view, NSString *title) { return Find(view, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:title]; }); }

static NSWindow *PhoneWindow(void) { for (NSWindow *w in NSApp.windows) if (w.visible && [w.windowController isKindOfClass:MGPhoneWindow.class]) return w; return nil; }
static NSString *AllTexts(NSWindow *w) {
    NSMutableString *all = [NSMutableString string];
    Find(w.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class] && !v.hiddenOrHasHiddenAncestor) [all appendFormat:@"%@\n", ((NSTextField *)v).stringValue]; return NO; });
    return all;
}

static void Press(NSString *title) {
    if (!Until(^BOOL { return Sheet() != nil; })) { printf("nothing to press %s in\n", title.UTF8String); CHECK(!"no sheet"); return; }
    NSButton *b = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:title]; });
    if (!b) printf("no button %s\n", title.UTF8String);
    CHECK(b != nil);
    NSWindow *sheet = b.window;
    [b performClick:nil];
    Until(^BOOL { return !sheet.visible || [title isEqualToString:@"Search"]; });   // the sheet slides away
    Wait(0.05);
}

static void Type(NSUInteger index, NSString *text) {   // into the n-th editable field of the sheet
    if (!Until(^BOOL { return Sheet() != nil; })) { CHECK(!"no sheet"); return; }
    __block NSUInteger n = 0;
    NSTextField *f = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable && n++ == index; });
    CHECK(f != nil);
    f.stringValue = text;
    [NSNotificationCenter.defaultCenter postNotificationName:NSControlTextDidChangeNotification object:f];
}

static void Select(MGPanel *panel, NSArray<NSString *> *names) {
    [panel focusList];
    [panel selectMatching:^BOOL(MGItem *it) { return [names containsObject:it->name.precomposedStringWithCanonicalMapping]; }];
}

static BOOL Shows(MGPanel *panel, NSString *name) {
    for (MGItem *it in panel.items) if ([it->name.precomposedStringWithCanonicalMapping isEqualToString:name]) return YES;
    return NO;
}

/// The application may always picture its own windows, so no Screen Recording permission is needed.
static NSBitmapImageRep *PictureOf(NSWindow *window) {
    CGImageRef (*capture)(CGRect, uint32_t, uint32_t, uint32_t) = dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
    CGImageRef image = capture && !Locked(nil) ? capture(CGRectNull, 1 << 3, (uint32_t)window.windowNumber, 1 << 0) : NULL;   // this window only, without its shadow
    NSBitmapImageRep *rep = image ? [[NSBitmapImageRep alloc] initWithCGImage:image] : nil;
    if (!rep) {
        NSView *frame = window.contentView.superview;
        rep = [frame bitmapImageRepForCachingDisplayInRect:frame.bounds];
        [frame cacheDisplayInRect:frame.bounds toBitmapImageRep:rep];
    }
    if (image) CGImageRelease(image);
    return rep;
}
static void ShotOf(NSWindow *window, NSString *name) {
    NSString *folder = [name hasPrefix:@"/"] ? @"/" : NSProcessInfo.processInfo.environment[@"MG_SHOTS"];
    if (!folder) return;
    Wait(0.6);
    NSBitmapImageRep *rep = PictureOf(window);
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(folder, [name stringByAppendingString:@".png"]) atomically:YES];
}
static void Shot(NSString *name) { ShotOf(Sheet() ?: Settings() ?: app.window, name); }

static void Failed(void) {
    const char *most = getenv("MG_STOP");
    if (!most || failures < atoi(most)) return;
    Shot(@"failed");
    if (Sheet()) Find(Sheet().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class]) printf("sheet: %s\n", ((NSTextField *)v).stringValue.UTF8String); return NO; });
    fflush(stdout);
    _exit(1);
}

static void TestNavigation(void) {
    UNTIL(app.left.items.count && app.right.items.count);
    CHECK([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right] && app.active == app.left);
    CHECK(app.left.items[0]->isParent && Shows(app.left, @"zażółć.txt") && !Shows(app.left, @".hidden"));
    Send(@"toggleHidden:");
    UNTIL(Shows(app.left, @".hidden"));
    Send(@"toggleHidden:");
    UNTIL(!Shows(app.left, @".hidden"));

    Select(app.left, @[@"Photos"]);
    Key('\r', 0);
    UNTIL([app.left.path isEqualToString:P(left, @"Photos")]);
    Key(NSDeleteCharacter, 0);
    UNTIL([app.left.path isEqualToString:left]);
    CHECK([app.left.cursor->name isEqualToString:@"Photos"]);   // going up lands on the folder we came from
    Send(@"goBack:");
    UNTIL([app.left.path isEqualToString:P(left, @"Photos")]);
    Send(@"goForward:");
    UNTIL([app.left.path isEqualToString:left]);

    Send(@"newTab:");
    CHECK(app.left.tabCount == 2);
    [app.left go:right];
    UNTIL([app.left.path isEqualToString:right]);
    Key(NSTabCharacter, NSEventModifierFlagControl);
    UNTIL([app.left.path isEqualToString:left]);
    Send(@"nextTab:");
    Send(@"closeTab:");
    UNTIL(app.left.tabCount == 1 && [app.left.path isEqualToString:left]);

    Key(NSTabCharacter, 0);
    CHECK(app.active == app.right);
    Key(NSTabCharacter, 0);
    CHECK(app.active == app.left);
    Key(NSEndFunctionKey, 0);
    CHECK(app.left.cursor == app.left.items.lastObject);
    Key(NSHomeFunctionKey, 0);
    CHECK(app.left.cursor == app.left.items.firstObject && !app.left.targets.count);
    Key(NSDownArrowFunctionKey, 0);
    Key(' ', NSEventModifierFlagShift);
    Key(' ', NSEventModifierFlagShift);
    CHECK(app.left.targets.count == 2);   // two marked, the cursor stands on the third

    [app.left sortBy:MGSortName];
    CHECK(app.left.items[1]->isFolder && [app.left.items.lastObject->name.precomposedStringWithCanonicalMapping isEqualToString:@"zażółć.txt"]);
    [app runCommand:@"cd Photos"];
    UNTIL([app.left.path isEqualToString:P(left, @"Photos")]);
    [app runCommand:@"cd .."];
    UNTIL([app.left.path isEqualToString:left]);
}

static void TestFiles(void) {
    Select(app.left, @[@"notes.txt"]);
    Send(@"copyToOther:");
    UNTIL(Shows(app.right, @"notes.txt"));
    CHECK(Exists(P(left, @"notes.txt")));
    // Again: now it exists.
    Send(@"copyToOther:");
    Press(@"Cancel");
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    MGGrid *both = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(ButtonNamed(Sheet().contentView, @"Cancel").keyEquivalent.UTF8String[0] == '\e');
    CHECK(both.rows.count == 1 && both.rows[0].count == 3 && ![[both.rows[0] componentsJoinedByString:@" "] containsString:@"newer"]);
    Press(@"Keep both");
    UNTIL(Shows(app.right, @"notes (1).txt"));

    Select(app.left, @[@"move me.bin"]);
    Send(@"moveToOther:");
    UNTIL(Shows(app.right, @"move me.bin") && !Shows(app.left, @"move me.bin"));

    Select(app.left, @[@"notes.txt"]);
    Send(@"rename:");
    Type(0, @"renamed.txt");
    Press(@"Rename");
    UNTIL(Shows(app.left, @"renamed.txt") && !Shows(app.left, @"notes.txt"));
    CHECK([app.left.cursor->name isEqualToString:@"renamed.txt"]);

    Send(@"newFolder:");
    Type(0, @"Fresh");
    Press(@"Create");
    UNTIL(Shows(app.left, @"Fresh"));
    Send(@"newFolder:");
    Type(0, @"a/b");
    Press(@"Create");
    Press(@"OK");   // the error message
    CHECK(!Exists(P(left, @"a")));

    Select(app.left, @[@"renamed.txt"]);
    Send(@"duplicate:");
    UNTIL(Shows(app.left, @"renamed (1).txt"));
    Select(app.left, @[@"renamed (1).txt"]);
    Send(@"deleteForever:");
    UNTIL(Sheet() != nil);
    NSButton *destroy = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:@"Delete"]; });
    CHECK(!destroy.keyEquivalent.length);   // Return destroys nothing
    Press(@"Cancel");
    CHECK(Exists(P(left, @"renamed (1).txt")));
    Send(@"deleteForever:");
    Press(@"Delete");
    UNTIL(!Shows(app.left, @"renamed (1).txt"));

    // Another program changes the folder.
    [@"x" writeToFile:P(left, @"outside.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    UNTIL(Shows(app.left, @"outside.txt"));

    Select(app.left, @[@"Photos", @"renamed.txt"]);
    Send(@"pack:");
    Type(0, @"packed");
    Press(@"Pack");
    UNTIL(Shows(app.left, @"packed.zip"));
    Select(app.left, @[@"packed.zip"]);
    Send(@"unpack:");
    UNTIL(Shows(app.right, @"packed"));   // like a copy
    UNTIL(Exists(P(right, @"packed/Photos/IMG_1.jpg")) && !app.queue.busy);
    [NSFileManager.defaultManager removeItemAtPath:P(right, @"packed") error:nil];
    UNTIL(!Shows(app.right, @"packed"));
    // Files of several folders, out of one list, become one archive in the folder that holds them all.
    [app.left goTo:({ MGPlace *p = [MGPlace path:left]; p.found = @[[MGItem itemAtPath:P(left, @"Photos/IMG_1.jpg")], [MGItem itemAtPath:P(left, @"renamed.txt")]]; p; }) select:nil];
    UNTIL(app.left.place.found && Shows(app.left, @"renamed.txt") && Shows(app.left, @"IMG_1.jpg"));
    Select(app.left, @[@"IMG_1.jpg", @"renamed.txt"]);
    Send(@"pack:");
    Type(0, @"collected");
    Press(@"Pack");
    UNTIL(Exists(P(left, @"collected.zip")));
    CHECK([[[[MGArchive open:P(left, @"collected.zip") cancelled:nil error:nil].top->inside valueForKey:@"name"] sortedArrayUsingSelector:@selector(compare:)] isEqual:(@[@"IMG_1.jpg", @"renamed.txt"])]);
    Send(@"goUp:");
    UNTIL(app.left.place.isLocalFolder && Shows(app.left, @"collected.zip"));
    [NSFileManager.defaultManager removeItemAtPath:P(left, @"collected.zip") error:nil];
    UNTIL(!Shows(app.left, @"collected.zip"));

    Select(app.left, @[@"renamed.txt"]);
    Send(@"encrypt:");
    Type(0, @"secret");
    Press(@"Continue");
    Type(0, @"secret");
    Press(@"Encrypt");
    UNTIL(Shows(app.left, @"renamed.txt.mgenc"));
    Send(@"checksums:");
    Press(@"Close");
    Send(@"metadata:");
    Press(@"Close");

    [app.left focusList];
    Select(app.left, @[@"outside.txt"]);
    Send(@"copyPath:");
    CHECK([[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] isEqualToString:P(left, @"outside.txt")]);
}

static NSArray<NSString *> *NamesOn(NSPasteboard *board) { return [[MGPathsOn(board) valueForKey:@"lastPathComponent"] sortedArrayUsingSelector:@selector(compare:)]; }

/// The key shortcut in Quick Look gives the file in sight; a picture itself has its own command.
static void TestCopyFromLook(NSString *folder) {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:300 pixelsHigh:200 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(folder, @"sight.png") atomically:NO];
    [app.left reload];
    UNTIL(Shows(app.left, @"sight.png"));
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"" action:@selector(copyImage:) keyEquivalent:@""];
    Select(app.left, @[@"table.csv"]);
    CHECK(!app.pictureToCopy && ![app validateMenuItem:item] && [[app menuForPanel:app.left] indexOfItemWithTitle:@"Copy Image"] < 0);
    Select(app.left, (@[@"table.csv", @"sight.png"]));
    CHECK(!app.pictureToCopy);
    Send(@"copy:");
    CHECK(([NamesOn(board) isEqualToArray:(@[@"sight.png", @"table.csv"])]));
    Send(@"quickLook:");
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    UNTIL(panel.visible);
    if (panel.dataSource == app) {
        Wait(0.5);
        // The app of the tests stays in the background, where no window has the keyboard.
        Method method = class_getInstanceMethod(QLPreviewPanel.class, @selector(isKeyWindow));
        IMP before = method_getImplementation(method);
        class_replaceMethod(QLPreviewPanel.class, @selector(isKeyWindow), imp_implementationWithBlock(^BOOL(id me) { return YES; }), method_getTypeEncoding(method));
        for (NSInteger i = 0; i < 2; i++) {
            panel.currentPreviewItemIndex = i;
            Wait(0.1);
            NSString *name = panel.currentPreviewItem.previewItemURL.lastPathComponent;
            BOOL picture = [name isEqualToString:@"sight.png"];
            [board clearContents];
            NSEvent *key = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:NSEventModifierFlagCommand timestamp:0 windowNumber:panel.windowNumber context:nil characters:@"c" charactersIgnoringModifiers:@"c" isARepeat:NO keyCode:8];
            // In a text Quick Look copies what is marked there.
            CHECK([app copiesFromLook:key] == picture && NamesOn(board).count == picture);
            Send(@"copy:");
            CHECK(name && ([NamesOn(board) isEqualToArray:@[name]]));
        }
        class_replaceMethod(QLPreviewPanel.class, @selector(isKeyWindow), before, method_getTypeEncoding(method));
    }
    Send(@"quickLook:");
    if (!Locked(@"Quick Look closes")) UNTIL(!panel.visible);
    Select(app.left, @[@"sight.png"]);
    CHECK([app.pictureToCopy->name isEqualToString:@"sight.png"] && [app validateMenuItem:item] && [[app menuForPanel:app.left] indexOfItemWithTitle:@"Copy Image"] > 0);
    Send(@"copyImage:");
    UNTIL([board dataForType:NSPasteboardTypePNG].length);
    CHECK([NSBitmapImageRep imageRepWithData:[board dataForType:NSPasteboardTypePNG]].pixelsWide == 300 && ![board.types containsObject:NSPasteboardTypeFileURL]);
    [NSFileManager.defaultManager removeItemAtPath:P(folder, @"sight.png") error:nil];
}

static void TestTools(void) {
    Send(@"comparePanels:");
    BOOL marked = NO;
    for (MGItem *it in app.left.items) marked |= it->compare == MGCompareUnique;
    CHECK(marked);
    Shot(@"compare-test");
    Send(@"comparePanels:");

    Send(@"syncFolders:");
    Shot(@"sync-test");
    Press(@"Cancel");

    [app.left go:P(left, @"Photos")];
    UNTIL([app.left.path hasSuffix:@"Photos"]);
    [app.left selectMatching:^BOOL(MGItem *it) { return YES; }];
    Send(@"multiRename:");
    Type(0, @"IMG_");
    Type(1, @"Trip ");
    Type(2, @"[C]-");
    Shot(@"rename-test");
    Press(@"Rename");
    UNTIL(Shows(app.left, @"01-2024") && Shows(app.left, @"07-Trip 6.jpg"));

    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    Send(@"search:");
    Type(0, @"*.jpg");
    [(NSButton *)Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGButton.class] && [((NSButton *)v).title isEqualToString:@"Search"]; }) performClick:nil];
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    UNTIL(grid.rows.count >= 6);
    Shot(@"search-test");
    // The first result is chosen and has the keyboard. A folder can be typed; one that is not there is not searched.
    UNTIL(grid.table.selectedRow == 0 && Sheet().firstResponder == grid.table);
    Type(2, @"~/no such folder");
    [ButtonNamed(Sheet().contentView, @"Search") performClick:nil];
    Wait(0.2);
    CHECK(!grid.rows.count && [AllTexts(Sheet()) containsString:@"no such folder"]);
    Type(2, P(left, @"Photos/"));
    [ButtonNamed(Sheet().contentView, @"Search") performClick:nil];
    UNTIL(grid.table.selectedRow == 0 && [grid.rows[0][1] isEqualToString:P(left, @"Photos")]);
    Type(2, left);
    [ButtonNamed(Sheet().contentView, @"Search") performClick:nil];
    UNTIL(grid.table.selectedRow == 0 && grid.rows.count >= 6);
    Press(@"Feed to panel");
    UNTIL(app.left.place.found.count >= 6 && app.left.items.count >= 7);
    Send(@"goUp:");
    UNTIL(app.left.place.isLocalFolder);

    for (NSString *action in @[@"siteManager:", @"macros:", @"shortcuts:"]) {
        Send(action);
        UNTIL(Sheet() != nil);
        Shot([action stringByAppendingString:@"test"]);
        Press([action isEqualToString:@"siteManager:"] ? @"Cancel" : @"Close");
        UNTIL(Sheet() == nil);
    }
    Send(@"togglePreview:");
    Select(app.left, @[@"renamed.txt"]);
    Wait(0.3);
    CheckFits(app.preview, @"preview");
    CHECK(app.showsSidebar && app.preview.frame.size.width < app.window.frame.size.width / 3);   // it does not push the sidebar out
    Shot(@"preview-test");
    // A file that is only in the cloud: said in the list, its tooltip and the preview. The sign goes when the file is here.
    MGItem *item = app.left.cursor;
    item->inCloud = YES;
    CHECK([[app.left longNameAt:[app.left.items indexOfObjectIdenticalTo:item]] containsString:@"Only in the cloud"]);
    [app.left redraw];
    [app.preview show:item];
    Wait(0.3);
    NSTextField *cloud = [app.preview valueForKey:@"cloud"];
    CHECK(!cloud.hidden);
    CheckFits(app.preview, @"preview, cloud");
    Shot(@"preview-cloud");
    if (app.window.occlusionState & NSWindowOcclusionStateVisible) { [app.left followCloud]; CHECK(!item->inCloud); }
    item->inCloud = NO;
    [app.preview show:item];
    CHECK(cloud.hidden);
    Send(@"togglePreview:");
    CHECK(app.preview.hidden);
    [@"a;b\n1;2\n" writeToFile:P(left, @"table.csv") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [app.left reload];
    UNTIL(Shows(app.left, @"table.csv"));
    Select(app.left, @[@"table.csv"]);
    Send(@"quickLook:");
    UNTIL(QLPreviewPanel.sharedPreviewPanel.visible);
    CHECK([app numberOfPreviewItemsInPreviewPanel:QLPreviewPanel.sharedPreviewPanel] == 1);
    if (NSApp.active) CHECK(QLPreviewPanel.sharedPreviewPanel.dataSource == app);
    printf("Quick Look source: %s\n", QLPreviewPanel.sharedPreviewPanel.dataSource == app ? "ours" : "none (window not active)");
    Send(@"quickLook:");
    if (!Locked(@"Quick Look closes")) UNTIL(!QLPreviewPanel.sharedPreviewPanel.visible);
    TestCopyFromLook(left);
    [NSFileManager.defaultManager removeItemAtPath:P(left, @"table.csv") error:nil];
    [app.left reload];
    UNTIL(!Shows(app.left, @"table.csv"));
    Send(@"folderSizes:");
    UNTIL(({ BOOL all = YES; for (MGItem *it in app.left.items) all &= it->isParent || it->sizeKnown; all; }));

    for (NSString *name in MGTheme.names) { [MGTheme use:name]; [app rebuild]; Wait(0.1); Shot([@"theme " stringByAppendingString:name]); }
    for (NSString *code in MGLanguage.codes) { MGLanguage.current = code; [app rebuild]; Wait(0.05); }
    MGLanguage.current = @"pl";
    [app rebuild];
    UNTIL([app.left.path isEqualToString:left] && app.left.items.count);
    Shot(@"polish-test");
}

/// The tests use the real Trash; what they put in is listed in the history.
static void EmptyTrash(void) {
    for (MGAction *a; (a = [app.history takeForUndo:YES] ?: [app.history takeForUndo:NO]);)
        for (MGStep *s in a.steps)
            for (NSString *path in @[s->from ?: @"", s->to ?: @""])
                if ([path containsString:@"/.Trash"]) { [NSFileManager.defaultManager removeItemAtPath:path error:nil]; CHECK(!Exists(path)); }
}

static NSString *UndoTitle(NSString *action) {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"" action:NSSelectorFromString(action) keyEquivalent:@""];
    NSTableView *list = (NSTableView *)app.window.firstResponder;
    return [list validateUserInterfaceItem:item] ? item.title : nil;
}

/// ⌘Z after copying, replacing, renaming, creating and deleting; typing filters; one list of all files.
static void TestUndoAndFilter(void) {
    NSString *work = P(left, @"undo"), *there = P(right, @"undo");
    for (NSString *f in @[P(work, @"deep/er"), there]) [NSFileManager.defaultManager createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *(^read)(NSString *) = ^(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; };
    for (NSString *f in @[@"alpha.txt", @"beta.txt", @"żabka.md", @"deep/gamma.txt", @"deep/er/alpha.txt"]) [f writeToFile:P(work, f) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [@"old" writeToFile:P(there, @"alpha.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [app.left go:work];
    [app.right go:there];
    UNTIL(Shows(app.left, @"beta.txt") && [app.right.path isEqualToString:there]);

    Select(app.left, @[@"alpha.txt", @"beta.txt"]);
    Send(@"copyToOther:");
    Press(@"Replace");
    UNTIL([read(P(there, @"alpha.txt")) isEqualToString:@"alpha.txt"] && Exists(P(there, @"beta.txt")));
    UNTIL([UndoTitle(@"undo:") hasPrefix:@"Undo: Copy"]);
    Key('z', NSEventModifierFlagCommand);
    UNTIL([read(P(there, @"alpha.txt")) isEqualToString:@"old"] && !Exists(P(there, @"beta.txt")));
    UNTIL([UndoTitle(@"redo:") hasPrefix:@"Redo: Copy"]);
    CHECK(Shortcut(6, kCGEventFlagMaskCommand | kCGEventFlagMaskShift));   // ⇧⌘Z
    UNTIL([read(P(there, @"alpha.txt")) isEqualToString:@"alpha.txt"] && Exists(P(there, @"beta.txt")));
    UNTIL(!UndoTitle(@"redo:"));

    Select(app.left, @[@"beta.txt"]);
    Send(@"rename:");
    Type(0, @"renamed.txt");
    Press(@"Rename");
    UNTIL(Shows(app.left, @"renamed.txt"));
    Send(@"undo:");
    UNTIL(Shows(app.left, @"beta.txt") && !Shows(app.left, @"renamed.txt"));
    Select(app.left, @[@"beta.txt"]);
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"confirmDelete"];
    Send(@"moveToTrash:");
    Press(@"Move to Trash");
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"confirmDelete"];   // without it nothing is asked: it can be undone
    UNTIL(!Exists(P(work, @"beta.txt")) && [UndoTitle(@"undo:") hasPrefix:@"Undo: Move to Trash"]);
    Send(@"undo:");
    UNTIL([read(P(work, @"beta.txt")) isEqualToString:@"beta.txt"] && Shows(app.left, @"beta.txt"));

    [app.left focusList];
    Key('a', 0); Key('b', 0);   // finds "żabka" in the middle of the name
    CHECK([app.left.filter isEqualToString:@"ab"] && app.left.items.count == 2 && [app.left.cursor->extension isEqualToString:@"MD"]);
    CHECK([app.window.firstResponder isKindOfClass:NSTableView.class]);
    Key(NSDeleteCharacter, 0);
    CHECK([app.left.filter isEqualToString:@"a"] && [app.left.path isEqualToString:work]);
    Key(0x1b, 0);
    CHECK(!app.left.filter.length && app.left.items.count == 5);
    Key('+', 0);
    Type(0, @"*.txt");
    Press(@"Select");
    CHECK(app.left.targets.count == 2);
    Key(NSDownArrowFunctionKey, 0);
    CHECK(app.left.targets.count == 2);   // marks do not depend on the keyboard position
    Key('-', 0);
    Type(0, @"alpha*");
    Press(@"Deselect");
    CHECK(app.left.targets.count == 1 && [app.left.targets[0]->name isEqualToString:@"beta.txt"]);
    Key('*', 0);
    CHECK(app.left.targets.count == 3);

    Key('b', NSEventModifierFlagCommand);
    UNTIL(app.left.place.flat && app.left.items.count == 6);
    [app.left markWhere:^BOOL(MGItem *it) { return [it->directory hasSuffix:@"/er"]; }];
    [app.left reload];
    Wait(0.3);
    CHECK(app.left.targets.count == 1);   // two files of one name are told apart by their folder
    Shot(@"all-files");
    Send(@"comparePanels:");
    Key(NSDeleteCharacter, 0);
    UNTIL(!app.left.place.flat && app.left.items.count == 5);
    [app.left go:left];
    [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
}

/// Where the cursor, the view and the keyboard are after sorting, filtering, copying, moving, deleting and undoing.
static void TestCursor(void) {
    enum { Files = 60 };
    NSString *work = P(left, @"focus"), *there = P(right, @"focus");
    for (NSString *f in @[P(work, @"sub"), there]) [NSFileManager.defaultManager createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *(^file)(int) = ^(int i) { return [NSString stringWithFormat:@"f%02d.%@", i, i % 2 ? @"txt" : @"md"]; };
    for (int i = 0; i < Files; i++) {
        [[@"" stringByPaddingToLength:1 + (i * 37) % Files withString:@"x" startingAtIndex:0] writeToFile:P(work, file(i)) atomically:NO encoding:NSUTF8StringEncoding error:nil];
        [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1700000000 + i * 60] } ofItemAtPath:P(work, file(i)) error:nil];
        [@"y" writeToFile:P(there, [NSString stringWithFormat:@"a%02d.txt", i]) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    }
    [app.left go:work];
    [app.right go:there];
    UNTIL(Shows(app.left, file(5)) && Shows(app.right, @"a05.txt"));
    [app.left focusList];
    __block NSTableView *table = Find(app.left, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; }), *other = Find(app.right, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    BOOL (^sees)(NSTableView *, NSInteger) = ^BOOL(NSTableView *t, NSInteger row) { return row >= 0 && NSContainsRect(NSInsetRect(t.visibleRect, 0, -1), [t rectOfRow:row]); };
    BOOL (^at)(NSString *) = ^BOOL(NSString *name) { return app.left.cursor && [app.left.cursor->name isEqualToString:name] && sees(table, table.selectedRow); };
    BOOL (^typing)(void) = ^BOOL { return app.window.firstResponder == table; };
    NSTableColumn *(^column)(NSInteger) = ^(NSInteger id) { return table.tableColumns[[table columnWithIdentifier:@(id).stringValue]]; };
    void (^click)(NSInteger) = ^(NSInteger id) { [table.delegate tableView:table didClickTableColumn:column(id)]; };

    void (^pick)(NSArray<NSString *> *) = ^(NSArray<NSString *> *names) { Select(app.left, names); [table scrollRowToVisible:table.selectedRow]; };   // as a click would

    // Sorting: every column both ways, the cursor stays on its file and in sight, folders of a name sort stay on top.
    pick( @[file(3)]);
    const MGSortKey keys[] = { MGSortName, MGSortExtension, MGSortSize, MGSortModified };
    for (NSInteger c = 0; c < 4; c++) {
        BOOL ascending = NO;
        for (int turn = 0; turn < 2; turn++) {
            click(c);
            CHECK(app.left.sortKey == keys[c] && at(file(3)) && typing() && [table indicatorImageInTableColumn:column(c)]);
            CHECK(app.left.items[0]->isParent && app.left.items.count == Files + 2);
            NSMutableArray<MGItem *> *files = [NSMutableArray array];
            for (MGItem *it in app.left.items) if (!it->isFolder && !it->isParent) [files addObject:it];
            MGItem *first = files.firstObject, *last = files.lastObject;
            NSComparisonResult order = keys[c] == MGSortName ? [first->name compare:last->name] : keys[c] == MGSortExtension ? [first->extension compare:last->extension]
                : keys[c] == MGSortSize ? (first->size < last->size ? NSOrderedAscending : NSOrderedDescending) : (first->modified < last->modified ? NSOrderedAscending : NSOrderedDescending);
            CHECK(order != NSOrderedSame);
            if (!turn) ascending = order == NSOrderedAscending;
            else CHECK(ascending != (order == NSOrderedAscending));   // the second click turns the order round
        }
    }
    // The chosen order stays while walking through folders, and for each tab on its own.
    if (app.left.sortKey != MGSortName) click(0);
    CHECK([app.left.items[2]->name isEqualToString:file(0)]);
    [app.left go:P(work, @"sub")];
    UNTIL([app.left.path hasSuffix:@"/sub"] && app.left.items.count == 1);
    CHECK(app.left.sortKey == MGSortName);
    [app.left up];
    UNTIL([app.left.path isEqualToString:work] && at(@"sub"));
    CHECK(app.left.sortKey == MGSortName && [app.left.items[2]->name isEqualToString:file(0)]);
    if (app.left.sortKey != MGSortName) click(0);

    // A change of theme keeps the order and the cursor.
    pick(@[file(33)]);
    [app rebuild];
    table = Find(app.left, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    other = Find(app.right, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    UNTIL(app.left.items.count == Files + 2 && at(file(33)));
    CHECK(app.left.sortKey == MGSortName && typing());

    // Filter: clearing it leaves the cursor on the file that was found, in sight.
    [app.left focusList];
    Key('5', 0); Key('1', 0);
    CHECK(app.left.items.count == 2 && [app.left.cursor->name isEqualToString:file(51)]);
    Key(0x1b, 0);
    CHECK(app.left.items.count == Files + 2 && at(file(51)) && typing());
    Key('q', 0); Key('q', 0);
    CHECK(app.left.items.count == 1 && !app.left.cursor);
    Key('\r', 0);
    Wait(0.2);
    CHECK([app.left.path isEqualToString:work]);   // nothing was found: Return does not leave the folder
    Key(0x1b, 0);
    CHECK(app.left.items.count == Files + 2 && app.left.cursor);

    // Deleting one, several and scattered files: the cursor goes to the next one that is left.
    pick( @[file(30)]);
    Send(@"moveToTrash:");
    UNTIL(!Shows(app.left, file(30)));
    CHECK(at(file(31)) && typing());
    Send(@"undo:");
    UNTIL(Shows(app.left, file(30)));
    UNTIL(at(file(30)) && typing());   // what came back is selected
    pick( @[file(40), file(41), file(42), file(43)]);
    Send(@"moveToTrash:");
    UNTIL(!Shows(app.left, file(40)) && !Shows(app.left, file(43)));
    CHECK(at(file(44)) && table.numberOfSelectedRows == 1);
    Send(@"undo:");
    UNTIL(Shows(app.left, file(40)) && Shows(app.left, file(43)));
    UNTIL(app.left.targets.count == 4);
    pick( @[file(58), file(59)]);
    Send(@"moveToTrash:");
    Send(@"undo:");   // at once, while the files are still on their way: both come back
    Wait(0.5);
    UNTIL(Exists(P(work, file(58))) && Exists(P(work, file(59))) && Shows(app.left, file(58)) && Shows(app.left, file(59)));
    pick( @[file(58), file(59)]);
    Send(@"moveToTrash:");
    UNTIL(!Shows(app.left, file(58)) && !Shows(app.left, file(59)));
    CHECK(at(file(57)));   // at the end of the list: the one before
    Send(@"undo:");
    UNTIL(Shows(app.left, file(59)));

    // Deleting in a filtered list keeps the filter.
    [app.left focusList];
    app.left.filter = @"f1";
    pick( @[file(12)]);
    Send(@"moveToTrash:");
    UNTIL(!Shows(app.left, file(12)));
    CHECK([app.left.filter isEqualToString:@"f1"] && at(file(13)) && app.left.items.count == 10 && typing());
    app.left.filter = @"";
    CHECK(at(file(13)));
    Send(@"undo:");
    UNTIL(Shows(app.left, file(12)));

    // Moving: this side goes to the next file, the other side shows what arrived and keeps its own cursor.
    if (app.right.sortKey != MGSortName) [app.right sortBy:MGSortName];
    [app.right selectMatching:^BOOL(MGItem *it) { return [it->name isEqualToString:@"a00.txt"]; }];
    [other scrollRowToVisible:0];
    pick( @[file(20), file(21)]);
    Send(@"moveToOther:");
    UNTIL(Shows(app.right, file(20)) && Shows(app.right, file(21)) && !Shows(app.left, file(21)));
    CHECK(at(file(22)) && typing() && app.active == app.left);
    CHECK([app.right.cursor->name isEqualToString:@"a00.txt"]);
    UNTIL(sees(other, [[app.right.items valueForKey:@"path"] indexOfObject:P(there, file(20))]));
    Send(@"undo:");
    UNTIL(Shows(app.left, file(20)) && Shows(app.left, file(21)) && !Shows(app.right, file(20)));

    // Copying: this side changes nothing, marks go when their files are done.
    pick( @[file(25)]);
    Send(@"copyToOther:");
    UNTIL(Shows(app.right, file(25)));
    CHECK(at(file(25)) && typing());
    [app.left markWhere:^BOOL(MGItem *it) { return [it->name hasPrefix:@"f0"]; }];
    CHECK(app.left.targets.count == 10);
    Send(@"copyToOther:");
    UNTIL(Shows(app.right, file(9)));
    UNTIL(app.left.targets.count == 1);
    // A copy in the same folder is selected.
    pick( @[file(10)]);
    Send(@"duplicate:");
    UNTIL(Shows(app.left, @"f10 (1).md"));
    UNTIL(at(@"f10 (1).md") && typing());

    // Another program adds a file above: the cursor stays on its file.
    pick( @[file(35)]);
    [@"x" writeToFile:P(work, @"a new.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    UNTIL(Shows(app.left, @"a new.txt"));
    CHECK(at(file(35)));

    // The folder shown on the other side is deleted here.
    [app.right go:P(work, @"sub")];
    UNTIL([app.right.path hasSuffix:@"/sub"]);
    pick( @[@"sub"]);
    Send(@"moveToTrash:");
    UNTIL([app.right.path isEqualToString:work] && !Shows(app.right, @"sub"));
    CHECK(app.active == app.left && typing());
    [app.left go:left];
    [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
}

static double Milliseconds(void (^work)(void)) {
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    work();
    return (CFAbsoluteTimeGetCurrent() - start) * 1000;
}
static double Tool(NSString *path, NSArray *arguments) {
    return Milliseconds(^{
        NSTask *t = [NSTask new];
        t.launchPath = path;
        t.arguments = arguments;
        t.standardOutput = t.standardError = NSFileHandle.fileHandleWithNullDevice;
        [t launch];
        [t waitUntilExit];
    });
}
/// Waits in small steps, so that what is measured is the program and not the waiting.
static void Soon(BOOL (^condition)(void)) { while (!condition()) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.0005]]; }

/// The longest time in which the program could not have answered a key or a click.
static double stall;
static void WatchStalls(void) {
    static CFAbsoluteTime awake;
    awake = CFAbsoluteTimeGetCurrent();
    CFRunLoopObserverRef o = CFRunLoopObserverCreateWithHandler(NULL, kCFRunLoopAfterWaiting | kCFRunLoopBeforeWaiting | kCFRunLoopEntry | kCFRunLoopExit, true, 0, ^(CFRunLoopObserverRef me, CFRunLoopActivity what) {
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (what == kCFRunLoopBeforeWaiting || what == kCFRunLoopExit) stall = MAX(stall, (now - awake) * 1000);
        else awake = now;
    });
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, kCFRunLoopCommonModes);
}

/// The middle and the worst of several turns: from the key to the finished picture, and the longest block inside or after it.
static void Feel(const char *name, int turns, void (^prepare)(int), void (^act)(int), BOOL (^done)(int)) {
    NSMutableArray<NSNumber *> *all = [NSMutableArray array];
    double worstStall = 0;
    for (int i = 0; i < turns; i++) {
        if (prepare) prepare(i);
        Wait(0.05);
        stall = 0;
        __block double inside = 0;
        double took = Milliseconds(^{
            inside = Milliseconds(^{ act(i); [app.window displayIfNeeded]; });
            if (done && !done(i)) { Soon(^BOOL { return done(i); }); inside = MAX(inside, Milliseconds(^{ [app.window displayIfNeeded]; [CATransaction flush]; })); }
        });
        Wait(0.15);
        worstStall = MAX(worstStall, MAX(stall, inside));
        [all addObject:@(took)];
    }
    [all sortUsingSelector:@selector(compare:)];
    printf("%-34s%7.1f ms, worst %7.1f, longest block %7.1f\n", name, all[all.count / 2].doubleValue, all.lastObject.doubleValue, worstStall);
}

/// What the program needs while nobody touches it, a few seconds after the start.
static void MeasureRest(void) {
    Wait(5);
    struct rusage before, after;
    getrusage(RUSAGE_SELF, &before);
    Wait(10);
    getrusage(RUSAGE_SELF, &after);
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    double (^of)(struct rusage) = ^(struct rusage r) { return r.ru_utime.tv_sec + r.ru_stime.tv_sec + (r.ru_utime.tv_usec + r.ru_stime.tv_usec) / 1e6; };
    printf("at rest                       %.1f MB, %.2f %% of a processor\n", info.phys_footprint / 1048576.0, (of(after) - of(before)) * 10);
}

/// What the hand feels in everyday folders.
static void MeasureFeel(void) {
    WatchStalls();
    NSFileManager *fm = NSFileManager.defaultManager;
    MGPanel *panel = app.left;
    NSString *top = P(left, @"everyday"), *pictures = P(top, @"pictures"), *many = P(top, @"many"), *apps = P(top, @"apps");
    for (NSString *f in @[pictures, many, apps]) [fm createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 0; i < 300; i++) [[NSData dataWithBytes:"text" length:4] writeToFile:P(top, ([NSString stringWithFormat:@"note %d.%@", i, @[@"txt", @"pdf", @"swift", @"zip"][i % 4]])) atomically:NO];
    for (int i = 0; i < 20000; i++) close(open(P(many, ([NSString stringWithFormat:@"file %d.txt", i])).fileSystemRepresentation, O_CREAT | O_WRONLY, 0644));
    for (int i = 0; i < 60; i++) {   // photographs of 12 megapixels
        NSString *to = P(pictures, ([NSString stringWithFormat:@"photo %02d.jpg", i]));
        if (i) { [fm copyItemAtPath:P(pictures, @"photo 00.jpg") toPath:to error:nil]; continue; }
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:4000 pixelsHigh:3000 bitsPerSample:8 samplesPerPixel:3 hasAlpha:NO isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        for (int k = 0; k < 3000 * rep.bytesPerRow; k++) rep.bitmapData[k] = (unsigned char)(k * 31 >> 7);
        [[rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{}] writeToFile:to atomically:NO];
    }
    BOOL (^at)(NSString *) = ^BOOL(NSString *p) { return [panel.path isEqualToString:p] && ![panel valueForKey:@"going"]; };   // the list is on screen
    void (^go)(NSString *) = ^(NSString *p) { [panel go:p]; Soon(^BOOL { return at(p); }); };
    NSTableView *table = Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    void (^cursor)(NSString *) = ^(NSString *name) { [table selectRowIndexes:[NSIndexSet indexSetWithIndex:[panel.items indexOfObjectPassingTest:^BOOL(MGItem *it, NSUInteger i, BOOL *stop) { return [it->name isEqualToString:name]; }]] byExtendingSelection:NO]; };

    Feel("enter a folder of 300", 15, ^(int i) { go(left); }, ^(int i) { [panel go:top]; }, ^BOOL(int i) { return at(top); });
    Feel("leave it", 15, ^(int i) { go(top); }, ^(int i) { [panel up]; }, ^BOOL(int i) { return at(left); });
    Feel("enter a folder of 20 000", 8, ^(int i) { go(top); }, ^(int i) { [panel go:many]; }, ^BOOL(int i) { return at(many); });
    Feel("leave it", 8, ^(int i) { go(many); }, ^(int i) { [panel up]; }, ^BOOL(int i) { return at(top); });
    Feel("enter Applications", 1, ^(int i) { go(left); }, ^(int i) { [panel go:@"/Applications"]; }, ^BOOL(int i) { return at(@"/Applications"); });
    Feel("Applications again", 5, ^(int i) { go(left); }, ^(int i) { [panel go:@"/Applications"]; }, ^BOOL(int i) { return at(@"/Applications"); });
    Feel("enter /System/Library", 5, ^(int i) { go(left); }, ^(int i) { [panel go:@"/System/Library"]; }, ^BOOL(int i) { return at(@"/System/Library"); });
    Feel("back to a folder seen before", 15, ^(int i) { go(i & 1 ? top : many); go(left); }, ^(int i) { [panel back]; }, ^BOOL(int i) { return at(i & 1 ? top : many); });
    go(many);
    cursor(@"file 777.txt");
    static const MGSortKey keys[] = { MGSortSize, MGSortModified, MGSortExtension, MGSortName };
    Feel("click a column, 20 000 files", 8, nil, ^(int i) { [panel sortBy:keys[i % 4]]; }, nil);
    Feel("arrow key, 20 000 files", 30, nil, ^(int i) { [table selectRowIndexes:[NSIndexSet indexSetWithIndex:100 + i] byExtendingSelection:NO]; }, nil);
    Feel("select all, 20 000 files", 4, ^(int i) { cursor(@"file 777.txt"); }, ^(int i) { [NSApp sendAction:@selector(selectAll:) to:table from:nil]; }, nil);
    cursor(@"file 777.txt");
    Feel("a file arrives among 20 000", 5, ^(int i) { Wait(1.1); }, ^(int i) { close(open(P(many, ([NSString stringWithFormat:@"new %d", i])).fileSystemRepresentation, O_CREAT | O_WRONLY, 0644)); },
         ^BOOL(int i) { return [panel.items indexOfObjectPassingTest:^BOOL(MGItem *it, NSUInteger k, BOOL *stop) { return [it->name isEqualToString:[NSString stringWithFormat:@"new %d", i]]; }] != NSNotFound; });
    go(top);
    [panel newTab:many];
    Soon(^BOOL { return at(many); });
    Feel("change the tab", 10, nil, ^(int i) { [panel nextTab:1]; }, ^BOOL(int i) { return at(i & 1 ? many : top); });
    if (!at(top)) { [panel nextTab:1]; Soon(^BOOL { return at(top); }); }
    go(pictures);
    if (![[app valueForKeyPath:@"preview.hidden"] boolValue]) Send(@"togglePreview:");
    Feel("open the preview pane", 3, ^(int i) { if (![[app valueForKeyPath:@"preview.hidden"] boolValue]) Send(@"togglePreview:"); }, ^(int i) { Send(@"togglePreview:"); }, nil);
    Feel("arrow key with preview, photos", 20, nil, ^(int i) { [table selectRowIndexes:[NSIndexSet indexSetWithIndex:1 + i] byExtendingSelection:NO]; }, nil);
    Send(@"togglePreview:");
    Feel("change the theme", 4, nil, ^(int i) { [MGTheme use:MGTheme.names[i % MGTheme.names.count]]; [app rebuild]; }, nil);
    Feel("hidden files on and off", 4, nil, ^(int i) { Send(@"toggleHidden:"); }, nil);
    Feel("side bar on and off", 4, ^(int i) { Wait(0.4); }, ^(int i) { Send(@"toggleSidebar:"); }, nil);
    Feel("open the settings", 2, nil, ^(int i) { Send(@"settings:"); }, nil);
    Feel("open the manual", 2, nil, ^(int i) { Send(@"help:"); }, nil);
    for (NSWindow *w in NSApp.windows) if (w.visible && w != app.window) [w close];
    // A disk that sleeps or a server that does not answer.
    Method list = class_getClassMethod(MGDirectory.class, @selector(list:showHidden:error:));
    typedef NSMutableArray *(*Lister)(id, SEL, NSString *, BOOL, NSError **);
    Lister real = (Lister)method_getImplementation(list);
    method_setImplementation(list, imp_implementationWithBlock(^NSMutableArray *(id me, NSString *path, BOOL hidden, NSError **error) {
        if ([path isEqualToString:apps]) sleep(2);
        return real(me, @selector(list:showHidden:error:), path, hidden, error);
    }));
    MGPanel *now = app.left;
    Feel("leave a disk that does not answer", 2, ^(int i) { [now go:apps]; Wait(0.1); }, ^(int i) { [now go:top]; }, ^BOOL(int i) { return [now.path isEqualToString:top] && ![now valueForKey:@"going"]; });
    method_setImplementation(list, (IMP)real);
    __block NSUInteger found = 0;
    printf("%-34s%7.1f ms\n", "find a name among 20 000", Milliseconds(^{ [MGTools search:top name:@"777" text:@"" limit:NSUIntegerMax cancelled:nil found:^(NSArray *b) { found += b.count; }]; }));
    CHECK(found > 0);
    // The window while thousands of small files are copied
    [app.right go:right];
    [now go:top];
    Wait(1);
    NSTableView *names = Find(now, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    [names selectRowIndexes:[NSIndexSet indexSetWithIndex:[now.items indexOfObjectPassingTest:^BOOL(MGItem *it, NSUInteger i, BOOL *stop) { return [it->name isEqualToString:@"many"]; }]] byExtendingSelection:NO];
    [app.window makeFirstResponder:names];
    NSString *copy = P(app.right.path, @"many");
    __block CFAbsoluteTime looked = 0;
    Feel("copy 20 000 small files", 1, nil, ^(int i) { Send(@"copyToOther:"); }, ^BOOL(int i) {
        if (CFAbsoluteTimeGetCurrent() - looked < 0.1) return NO;
        looked = CFAbsoluteTimeGetCurrent();
        struct stat s;
        return !stat(copy.fileSystemRepresentation, &s) && s.st_nlink > 20000;
    });
}

/// Numbers for a release, next to the tools of macOS doing the same.
static void MeasureSpeed(void) {
    enum { Many = 100000, Small = 5000 };
    NSString *big = P(left, @"big"), *small = P(left, @"small"), *there = P(right, @"copies"), *cp = P(right, @"cp");
    for (NSString *f in @[big, small, there, cp]) [NSFileManager.defaultManager createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    static const char *types[] = { "txt", "jpg", "pdf", "zip", "mov", "swift", "xlsx" };
    dispatch_apply(Many, dispatch_get_global_queue(0, 0), ^(size_t i) {
        char path[1024];
        snprintf(path, sizeof path, "%s/file %zu.%s", big.fileSystemRepresentation, i * 7919 % Many, types[i % 7]);
        close(open(path, O_CREAT | O_WRONLY, 0644));
    });
    NSData *data = [NSMutableData dataWithLength:4096];
    for (int i = 0; i < Small; i++) [data writeToFile:P(small, [NSString stringWithFormat:@"%d.bin", i]) atomically:NO];
    [NSUserDefaults.standardUserDefaults setBool:NO forKey:@"autoSizes"];
    MGPanel *panel = app.left;
    for (int turn = 0; turn < 3; turn++) {
        [panel go:left];
        UNTIL([panel.path isEqualToString:left]);
        printf("open 100 000 files        %6.0f ms\n", Milliseconds(^{ [panel go:big]; Soon(^BOOL { return panel.items.count > Many; }); [app.window displayIfNeeded]; }));
    }
    printf("  ls -l                   %6.0f ms\n", Tool(@"/bin/ls", @[@"-l", big]));
    printf("  NSFileManager           %6.0f ms\n", Milliseconds(^{
        NSArray *keys = @[NSURLNameKey, NSURLFileSizeKey, NSURLContentModificationDateKey, NSURLIsDirectoryKey];
        for (NSURL *u in [NSFileManager.defaultManager contentsOfDirectoryAtURL:[NSURL fileURLWithPath:big] includingPropertiesForKeys:keys options:0 error:nil]) [u resourceValuesForKeys:keys error:nil];
    }));
    static const struct { const char *name; MGSortKey key; } sorts[] = { { "name", MGSortName }, { "type", MGSortExtension }, { "size", MGSortSize }, { "date", MGSortModified } };
    BOOL (^calm)(void) = ^BOOL { return ![[panel valueForKey:@"loading"] boolValue]; };
    Soon(calm);
    for (int i = 0; i < 5; i++) {
        NSArray *before = panel.items;
        __block double inside;
        double took = Milliseconds(^{ inside = Milliseconds(^{ [panel sortBy:sorts[i % 4].key]; [app.window displayIfNeeded]; }); Soon(^BOOL { return panel.items != before; }); [app.window displayIfNeeded]; });
        if (i < 4) printf("sort by %-18s%6.0f ms, of which the window waits %.0f ms\n", sorts[i].name, took, inside);
    }
    Soon(calm);
    for (NSString *f in @[@"9", @"99", @"999", @"*.jpg", @""]) printf("filter %-19s%6.0f ms\n", f.length ? f.UTF8String : "cleared", Milliseconds(^{ panel.filter = f; [app.window displayIfNeeded]; }));
    NSTableView *table = Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    __block double worst = 0;
    double all = Milliseconds(^{ for (int i = 0; i < 300; i++) worst = MAX(worst, Milliseconds(^{ [table scrollRowToVisible:i * 300 + 40]; [app.window displayIfNeeded]; [CATransaction flush]; })); });
    printf("scroll by a page          %6.1f ms, slowest %.1f ms\n", all / 300, worst);
    all = Milliseconds(^{ for (int i = 0; i < 200; i++) Milliseconds(^{ [table selectRowIndexes:[NSIndexSet indexSetWithIndex:90100 + i] byExtendingSelection:NO]; [app.window displayIfNeeded]; [CATransaction flush]; }); });
    printf("arrow key                 %6.1f ms\n", all / 200);
    printf("select all                %6.0f ms\n", Milliseconds(^{ [NSApp sendAction:@selector(selectAll:) to:table from:nil]; [app.window displayIfNeeded]; }));
    [panel go:left];
    [app.right go:there];
    UNTIL([panel.path isEqualToString:left] && [app.right.path isEqualToString:there]);
    Select(panel, @[@"small"]);
    printf("copy 5 000 small files    %6.0f ms\n", Milliseconds(^{ Send(@"copyToOther:"); Soon(^BOOL { return Exists(P(there, @"small")); }); Soon(^BOOL { return !app.queue.busy; }); }));
    printf("  cp -Rp                  %6.0f ms\n", Tool(@"/bin/cp", @[@"-Rp", small, cp]));
    printf("  cp -Rpc (clones)        %6.0f ms\n", Tool(@"/bin/cp", @[@"-Rpc", small, P(cp, @"clones")]));
    __block int64_t size = 0;
    printf("size of 105 000 files     %6.0f ms\n", Milliseconds(^{ size = [MGDirectory measure:left cancelled:nil]; }));
    CHECK(size > 0);
    printf("  du -s                   %6.0f ms\n", Tool(@"/usr/bin/du", @[@"-s", left]));
}

static NSWindow *WindowTitled(NSString *title) {
    for (NSWindow *w in NSApp.windows) if (w.visible && [w.title isEqualToString:title]) return w;
    return nil;
}

/// Whole names or none, side by side, at every width.
/// Every place of a panel makes it active, not only the list.
static void TestClicksActivate(void) {
    MGPanel *panels[2] = { app.left, app.right };
    for (int i = 0; i < 2; i++) {
        MGPanel *panel = panels[i], *other = panels[!i];
        [other focusList];
        CHECK(app.active == other);
        NSUInteger tried = 0;
        // From edge to edge: the bar with the path and its buttons, column titles, list, free space, status line.
        for (CGFloat y = 3; y < NSHeight(panel.bounds); y += 9) for (CGFloat x = 3; x < NSWidth(panel.bounds); x += 23) {
            NSPoint p = [panel convertPoint:NSMakePoint(x, y) toView:nil];
            NSView *hit = [panel.window.contentView.superview hitTest:p];
            if (![hit isDescendantOf:panel]) continue;
            [other focusList];
            ((void (^)(NSView *))[panel.window valueForKey:@"pressed"])(hit);
            CHECK(app.active == panel && [panel.window.contentView.superview hitTest:p] == hit);   // nothing moved away under the pointer
            tried++;
        }
        CHECK(tried > 200);
        [other focusList];
        [panel.window sendEvent:[NSEvent mouseEventWithType:NSEventTypeLeftMouseDown location:[panel convertPoint:NSMakePoint(NSMidX(panel.bounds), NSHeight(panel.bounds) - 3) toView:nil] modifierFlags:0
                                                  timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:panel.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
        CHECK(app.active == panel);
        // A button still does its work, in the panel that was clicked.
        [other focusList];
        NSString *before = other.path, *was = panel.path;
        NSButton *up = Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [v.toolTip isEqualToString:L(@"Parent folder (⌘↑)")]; });
        CHECK(up != nil);
        ((void (^)(NSView *))[panel.window valueForKey:@"pressed"])(up);
        [up performClick:nil];   // the mouse itself needs a window in front, which the tests never have
        UNTIL([panel.path isEqualToString:was.stringByDeletingLastPathComponent]);
        CHECK(app.active == panel && [other.path isEqualToString:before]);
        [panel go:was];
        UNTIL([panel.path isEqualToString:was]);
    }
    [app.left focusList];
}

static void TestPathBar(void) {
    MGPathBar *bar = [[MGPathBar alloc] initWithFrame:NSMakeRect(0, 0, 600, 22)];
    bar.titles = @[@"Macintosh HD", @"Users", @"zażółć gęślą jaźń", @"Projects", @"2026", @"Photographs from the mountains"];
    bar.symbols = @{ @0: @"internaldrive" };
    __block NSUInteger clicked = NSNotFound;
    bar.clicked = ^(NSUInteger i) { clicked = i; };
    [bar update];
    for (CGFloat width = 60; width <= 800; width += 7) {
        [bar setFrameSize:NSMakeSize(width, 22)];
        bar.needsLayout = YES;
        [bar layoutSubtreeIfNeeded];
        NSMutableArray<NSButton *> *shown = [NSMutableArray array];
        for (NSButton *b in bar.subviews) if (!b.hidden) [shown addObject:b];
        [shown sortUsingComparator:^(NSView *a, NSView *b) { return a.frame.origin.x < b.frame.origin.x ? NSOrderedAscending : NSOrderedDescending; }];
        CHECK([shown.lastObject.title isEqualToString:bar.titles.lastObject]);   // where one is, always
        CHECK(NSMaxX(shown.lastObject.frame) <= width + 0.5);
        for (NSUInteger i = 1; i < shown.count; i++) CHECK(NSMaxX(shown[i - 1].frame) < NSMinX(shown[i].frame));
        if (shown.count > 2) for (NSButton *b in shown) CHECK(b.attributedTitle.size.width <= b.frame.size.width);
        if (width > 700) CHECK(shown.count == bar.titles.count);   // and no menu
    }
    [bar.subviews[3] performClick:nil];
    CHECK(clicked == 3);
    // The button at the end never takes room from the last name, and never lies on anything.
    __block int pressed = 0;
    MGNeonButton *tail = [MGNeonButton symbol:@"rectangle.righthalf.inset.filled.arrow.right" tip:@"" run:^{ pressed++; }];
    bar.tail = tail;
    [bar update];
    BOOL left = NO, there = NO;
    for (CGFloat width = 60; width <= 800; width += 7) {
        [bar setFrameSize:NSMakeSize(width, 22)];
        bar.needsLayout = YES;
        [bar layoutSubtreeIfNeeded];
        if (tail.hidden) { left = YES; CHECK(!there); continue; }
        there = YES;
        CHECK(NSMaxX(tail.frame) == width);
        for (NSButton *b in bar.subviews) {
            if (b.hidden || b == tail) continue;
            CHECK(NSMaxX(b.frame) <= NSMinX(tail.frame) && b.attributedTitle.size.width <= b.frame.size.width);
        }
    }
    CHECK(left && there);
    [tail performClick:nil];
    CHECK(pressed == 1);
}

/// The button at the end of each path opens the folder of its own panel in the other one, whichever is in use.
static void TestSameFolder(void) {
    NSString *here = @"/usr/share", *beside = @"/usr/lib", *leftBefore = app.left.path, *rightBefore = app.right.path;
    for (MGPanel *from in @[app.left, app.right]) {
        MGPanel *to = from == app.left ? app.right : app.left;
        for (MGPanel *active in @[from, to]) {
            [from goTo:[MGPlace path:here] select:nil];
            [to goTo:[MGPlace path:beside] select:nil];
            UNTIL([from.path isEqualToString:here] && [to.path isEqualToString:beside]);
            [active focusList];
            MGNeonButton *tail = (id)((MGPathBar *)[from valueForKey:@"crumbs"]).tail;
            CHECK(!tail.hidden && [tail.toolTip hasPrefix:L(@"Show This Folder in the Other Panel")] && tail.accessibilityLabel.length && tail.image);
            [tail performClick:nil];
            UNTIL([to.path isEqualToString:here]);
            CHECK([from.path isEqualToString:here]);
        }
    }
    Shot(@"same-folder");
    [app.left goTo:[MGPlace path:leftBefore] select:nil];
    [app.right goTo:[MGPlace path:rightBefore] select:nil];
    UNTIL([app.left.path isEqualToString:leftBefore] && [app.right.path isEqualToString:rightBefore]);
    [app.left focusList];
}

static MGSidebar *Sidebar(void) { return [app valueForKey:@"sidebar"]; }

/// Presses the row of a place, like a click.
static void TestSidebar(void) {
    NSTableView *table = Find(Sidebar(), ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    NSArray *(^paths)(void) = ^{ return [[Sidebar() valueForKey:@"spots"] valueForKey:@"path"]; };
    CHECK([paths() containsObject:@"/"] && [paths() containsObject:NSHomeDirectory()]);
    // Under a disk: used, size, percent and what is free. The numbers follow the disk without a new row.
    NSInteger disk = [paths() indexOfObject:@"/"];
    NSArray *(^texts)(void) = ^{
        NSMutableArray *all = [NSMutableArray array];
        for (NSView *v in [table viewAtColumn:0 row:disk makeIfNecessary:YES].subviews) if ([v isKindOfClass:NSTextField.class]) [all addObject:((NSTextField *)v).stringValue];
        return all;
    };
    UNTIL(texts().count == 4);
    Method space = class_getClassMethod(MGDirectory.class, @selector(spaceAt:free:));
    IMP real = method_setImplementation(space, imp_implementationWithBlock(^int64_t(id me, NSString *path, int64_t *free) { *free = 1536LL << 20; return 15LL << 30; }));
    UNTIL([[Sidebar() valueForKeyPath:@"spots.asked"] indexOfObject:@YES] == NSNotFound);
    [Sidebar() measure];
    UNTIL([texts()[1] isEqualToString:@"13.5 / 15.0 GB"]);
    CheckFits([table viewAtColumn:0 row:disk makeIfNecessary:YES], @"sidebar, a small stick");
    CHECK([texts()[2] isEqualToString:@"90%"] && [texts()[3] isEqualToString:@"Free 1.5 GB"]);
    method_setImplementation(space, real);
    [Sidebar() measure];
    UNTIL(![texts()[3] isEqualToString:@"Free 1.5 GB"]);
    [app.left selectMatching:^BOOL(MGItem *it) { return YES; }];
    CHECK(app.left.targets.count > 0);
    for (NSString *action in @[@"cut:", @"copy:", @"paste:"]) CHECK([[app menuForPanel:app.left] indexOfItemWithTarget:nil andAction:NSSelectorFromString(action)] > 0);
    // The list of disks above a panel: the present one is marked, the numbers are fresh, the panel gets the keyboard.
    NSMenu *menu = [app disksMenuForPanel:app.right];
    CHECK(menu.numberOfItems > 0 && [menu.itemArray[0].title hasPrefix:MGDisplayName(@"/")]);
    CHECK([[menu.itemArray filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"state == 1"]] count] == 1);
    method_setImplementation(space, imp_implementationWithBlock(^int64_t(id me, NSString *path, int64_t *free) { *free = 1536LL << 20; return 15LL << 30; }));
    UNTIL([[Sidebar() valueForKeyPath:@"spots.asked"] indexOfObject:@YES] == NSNotFound);
    [app.left focusList];
    for (int side = 0; side < 2; side++) {
        MGPanel *panel = side ? app.right : app.left;
        __block BOOL seen = NO;
        __block int rounds = 0;
        // The menu keeps this thread until it is closed, so it is closed for sure, also when it opens late.
        NSTimer *look = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) {
            NSMenu *open = [Sidebar() valueForKey:@"disksMenu"];
            if (!open) return;
            if (seen || rounds++ > 20) { [open cancelTracking]; return; }
            seen = open && [open.itemArray[0].attributedTitle.string hasSuffix:@"\tFree 1.5 GB"];
            if (!seen) return;
            NSWindow *w = nil;
            for (NSWindow *x in NSApp.windows) if (x.visible && [x.className containsString:@"Menu"]) w = x;
            NSView *button = [panel valueForKey:@"disk"];
            NSRect at = [app.window convertRectToScreen:[button convertRect:button.bounds toView:nil]];
            if (w) CHECK(fabs(w.frame.origin.x - at.origin.x) < 16 && NSMaxY(w.frame) <= NSMinY(at) + 6);
            if (w && NSProcessInfo.processInfo.environment[@"MG_SHOTS"]) {
                NSBitmapImageRep *rep = PictureOf(w);
                [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(NSProcessInfo.processInfo.environment[@"MG_SHOTS"], side ? @"disks-right.png" : @"disks-left.png") atomically:YES];
            }
            [open cancelTracking];
        }];
        [NSRunLoop.mainRunLoop addTimer:look forMode:NSRunLoopCommonModes];
        Send(side ? @"rightDisk:" : @"leftDisk:");
        [look invalidate];
        CHECK(seen && app.active == panel);
    }
    method_setImplementation(space, real);
    menu = [app disksMenuForPanel:app.right];
    [menu performActionForItemAtIndex:0];
    UNTIL([app.right.path isEqualToString:@"/"] && app.active == app.right);
    [app.right back];
    UNTIL([app.right.path isEqualToString:right]);
    [app.left focusList];
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [app.left focusList];
    Send(@"toggleBookmark:");
    CHECK([paths() containsObject:left]);
    UNTIL(table.selectedRow == (NSInteger)[paths() indexOfObject:left]);
    [app.left up];
    UNTIL(![app.left.path isEqualToString:left]);
    CHECK(table.selectedRow != (NSInteger)[paths() indexOfObject:left]);
    Sidebar().opened(left, NO);
    UNTIL([app.left.path isEqualToString:left]);
    NSString *before = app.right.path;
    Sidebar().opened(NSHomeDirectory(), YES);
    UNTIL([app.right.path isEqualToString:NSHomeDirectory()]);
    [app.right go:before];
    UNTIL([app.right.path isEqualToString:before]);
    [app.left focusList];
    Send(@"toggleBookmark:");
    CHECK(![paths() containsObject:left]);

    CHECK(app.showsSidebar);
    [(NSSplitViewController *)app.window.contentViewController toggleSidebar:nil];   // what the button in the toolbar does
    UNTIL(!app.showsSidebar);
    Send(@"toggleSidebar:");
    UNTIL(app.showsSidebar);
    Wait(0.6);
    CHECK(app.showsSidebar);   // also after the first animation has ended
    CHECK(app.showsCommandLine);   // from the first start
    Send(@"toggleCommandLine:");
    CHECK(!app.showsCommandLine);
    Send(@"toggleCommandLine:");
    CHECK(app.showsCommandLine);
}

/// Contrast of two colours as WCAG 2 defines it, 1...21.
static double Contrast(NSColor *a, NSColor *b) {
    double light[2];
    NSColor *under = [b colorUsingColorSpace:NSColorSpace.sRGBColorSpace], *colors[2] = { [a colorUsingColorSpace:NSColorSpace.sRGBColorSpace], under };
    for (int i = 0; i < 2; i++) {
        double c[3] = { colors[i].redComponent, colors[i].greenComponent, colors[i].blueComponent }, base[3] = { under.redComponent, under.greenComponent, under.blueComponent }, alpha = colors[i].alphaComponent;
        for (int k = 0; k < 3; k++) {
            double v = c[k] * alpha + base[k] * (1 - alpha);
            c[k] = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
        }
        light[i] = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
    }
    return (MAX(light[0], light[1]) + 0.05) / (MIN(light[0], light[1]) + 0.05);
}

/// Every theme can be read: AA for all text (4.5), AAA for names of files (7), 3 for symbols and lines that mean something.
static void TestContrast(void) {
    NSString *before = MGTheme.current.name;
    for (int strong = 0; strong < 2; strong++) for (NSString *name in MGTheme.names) {
        [MGTheme use:name];
        [NSUserDefaults.standardUserDefaults setBool:strong forKey:@"strongContrast"];
        MGTheme *theme = [MGTheme themeNamed:name];
        for (NSString *look in theme.appearance ? @[@""] : @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua])
            [theme.appearance ?: [NSAppearance appearanceNamed:look] performAsCurrentDrawingAppearance:^{
                // The stripes of macOS are a veil over the background.
                NSColor *stripe = [theme.stripe colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                stripe = [[theme.background colorUsingColorSpace:NSColorSpace.sRGBColorSpace] blendedColorWithFraction:stripe.alphaComponent ofColor:[stripe colorWithAlphaComponent:1]];
                double text = MIN(Contrast(theme.text, theme.background), Contrast(theme.text, stripe)),
                       dim = MIN(Contrast(theme.dim, theme.background), Contrast(theme.dim, stripe)), accent = Contrast(theme.accent, theme.background);
                printf(strong ? "strong   %-16s %-24s text %4.1f  dim %4.1f  accent %4.1f\n" : "contrast %-16s %-24s text %4.1f  dim %4.1f  accent %4.1f\n", name.UTF8String, look.UTF8String, text, dim, accent);
                CHECK(text >= 7);
                double faded = MIN(Contrast([theme.text colorWithAlphaComponent:0.75], theme.background), Contrast([theme.text colorWithAlphaComponent:0.75], stripe));   // hidden files
                if (faded < 4.5) printf("hidden files %.1f\n", faded);
                CHECK(faded >= 4.5);
                // Letters and dates on the selected row and on the three colours of a comparison.
                NSColor *over, *highlight = [theme selection:&over];
                double letters = Contrast(over, highlight), date = Contrast([over colorWithAlphaComponent:0.9], highlight), colored = 99;
                for (NSColor *tint in @[theme.uniqueTint, theme.newerTint, theme.differentTint]) for (NSColor *under in @[[theme.background colorUsingColorSpace:NSColorSpace.sRGBColorSpace], stripe])
                    colored = MIN(colored, Contrast(theme.dimOnColor, [under blendedColorWithFraction:0.2 ofColor:[tint colorUsingColorSpace:NSColorSpace.sRGBColorSpace]]));
                printf("         selected %4.1f  date %4.1f  comparison %4.1f\n", letters, date, colored);
                CHECK(letters >= 4.5 && date >= 4.5 && colored >= 4.5);
                // Names of marked files, also under the mouse. The two sides of the window stand on the darker ground.
                NSColor *paper = [theme.background colorUsingColorSpace:NSColorSpace.sRGBColorSpace], *ink = [theme.text colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
                NSColor *hovered = [paper blendedColorWithFraction:0.06 * ink.alphaComponent ofColor:[ink colorWithAlphaComponent:1]];
                double marked = MIN(MIN(Contrast(theme.marked, paper), Contrast(theme.marked, stripe)), Contrast(theme.marked, hovered)), quiet = Contrast(theme.dim, theme.chrome);
                printf("         marked %4.1f  sidebar %4.1f\n", marked, quiet);
                CHECK(marked >= 4.5);
                if (theme.dialog) {
                    CHECK(Contrast(theme.text, theme.surface) >= 7 && Contrast(theme.dim, theme.surface) >= 4.5);
                    CHECK(quiet >= 4.5 && Contrast(theme.accent, theme.chrome) >= 4.5);
                    // Four older themes take the colours of macOS for the symbols of files, and symbols need 3 : 1.
                    BOOL full = ![theme.good isEqual:NSColor.systemGreenColor];
                    for (int kind = 0; kind < MGKindCount; kind++) CHECK(MIN(Contrast([theme colorForKind:kind], theme.background), Contrast([theme colorForKind:kind], stripe)) >= (full ? 4.5 : 3));
                    if (full) for (NSColor *c in @[theme.good, theme.info, theme.warn, theme.bad]) CHECK(Contrast(c, theme.background) >= 4.5 && Contrast(c, theme.chrome) >= 4.5);
                }
                // Git: the letters of the signs, and code on the green and red lines of a comparison.
                double signs = 99, code = 99;
                for (NSColor *c in @[theme.good, theme.info, theme.warn, theme.bad]) signs = MIN(signs, MIN(Contrast([theme ink:c], paper), Contrast([theme ink:c], stripe)));
                double words = 99, lanes = 99, faint = 99;
                for (NSColor *tone in @[theme.good, theme.bad]) {
                    NSColor *line = [theme mix:tone part:0.1];
                    signs = MIN(signs, Contrast([theme ink:tone], line));
                    faint = MIN(faint, Contrast(theme.dimOnColor, line));        // the numbers of the lines
                    words = MIN(words, Contrast(theme.text, [theme mark:tone part:0.28]));
                    for (MGRole r = 0; r < MGRoles; r++) code = MIN(code, Contrast(r == MGRoleComment ? theme.dimOnColor : [theme colorForRole:r], line));
                }
                words = MIN(words, Contrast(theme.text, [theme mark:theme.warn part:0.35]));   // found by a search
                // The history: lanes, initials and labels, also on the commit that is chosen.
                NSColor *chosen = [theme mix:theme.accent part:0.1];
                faint = MIN(faint, Contrast(theme.dimOnColor, chosen));
                words = MIN(words, Contrast(theme.text, chosen));
                for (NSUInteger i = 0; i < 6; i++) lanes = MIN(lanes, MIN(MIN(Contrast([theme lane:i], paper), Contrast([theme lane:i], stripe)), Contrast([theme lane:i], chosen)));
                printf("         signs of Git %4.1f  changed code %4.1f  words %4.1f  dim %4.1f  lanes %4.1f\n", signs, code, words, faint, lanes);
                CHECK(signs >= 4.5 && code >= 4.5 && words >= 4.5 && faint >= 4.5 && lanes >= 4.5);
                CHECK(dim >= (strong ? 7 : 4.5));
                CHECK(accent >= 3);
                // The symbols of the panels, whatever accent colour the user chose in System Settings.
                BOOL dark = [[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
                for (NSColor *c in @[theme.accent, NSColor.systemBlueColor, NSColor.systemPurpleColor, NSColor.systemPinkColor, NSColor.systemRedColor, NSColor.systemOrangeColor, NSColor.systemYellowColor, NSColor.systemGreenColor, NSColor.systemGrayColor])
                    for (NSColor *vivid in @[MGVivid(c, dark), MGVivid(MGCompanion(MGVivid(c, dark)), dark)]) {
                        double symbol = Contrast(vivid, theme.background);
                        if (symbol < 3) printf("symbol %s %s: %.2f\n", name.UTF8String, c.description.UTF8String, symbol);
                        CHECK(symbol >= 3);
                    }
            }];
    }
    // No white field and no window of its own colour in a theme with a full set; the others keep the fields of macOS.
    [MGTheme use:@"Bamboo"];
    MGTheme *own = MGTheme.current;
    for (NSTextField *f in @[MGField(@"", @"x", 60), MGSecretField(), MGSearchField(@"x")]) CHECK([f.backgroundColor isEqual:own.surface]);
    NSTextField *line = MGField(@"", nil, 60);
    MGColorField(line, @"x", YES);
    CHECK([line.backgroundColor isEqual:own.background]);
    [line setFrame:NSMakeRect(0, 0, 60, 24)];
    NSBitmapImageRep *drawn = [line bitmapImageRepForCachingDisplayInRect:line.bounds];
    [line cacheDisplayInRect:line.bounds toBitmapImageRep:drawn];
    CHECK(Contrast([drawn colorAtX:drawn.pixelsWide - 12 y:drawn.pixelsHigh / 2], own.background) < 1.05);
    [MGTheme use:@"Light"];
    CHECK([MGField(@"", nil, 60).backgroundColor isEqual:NSColor.textBackgroundColor]);
    [MGTheme use:before];
    [app displayOptionsChanged:nil];   // as when the user asks macOS for more contrast
    Shot(@"strong");
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"strongContrast"];
    [app displayOptionsChanged:nil];
}

static NSArray<NSMenuItem *> *Commands(NSMenu *menu) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) [all addObjectsFromArray:Commands(item.submenu)]; else if (!item.separatorItem && !item.hidden) [all addObject:item];
    }
    return all;
}

/// Every command has a symbol this macOS knows, every kind of folder, file and disk a picture.
static void OpenAll(NSMenu *menu) {
    if (menu.delegate) [menu.delegate menuWillOpen:menu];
    for (NSMenuItem *item in menu.itemArray) if (item.submenu) OpenAll(item.submenu);
}
static void TestIcons(void) {
    OpenAll(NSApp.mainMenu);
    for (NSMenuItem *item in Commands(NSApp.mainMenu)) {
        NSString *action = NSStringFromSelector(item.action);
        if ([@[@"sortBy:", @"useLanguage:"] containsObject:action] || (![app respondsToSelector:item.action] && !MGSymbolOf(action))) continue;   // macOS adds commands of its own
        if (!item.image) printf("no symbol: %s\n", action.UTF8String);
        CHECK(item.image != nil);
        if ([item respondsToSelector:NSSelectorFromString(@"preferredImageVisibility")]) CHECK([[item valueForKey:@"preferredImageVisibility"] integerValue] == 1);
    }
    for (int kind = 0; kind < MGKindCount; kind++) CHECK(MGFileIcon(kind, NSColor.redColor, nil, 20).size.width == 20);
    CHECK(MGFileIcon(MGKindPDF, NSColor.redColor, nil, 20) == MGFileIcon(MGKindPDF, NSColor.redColor, nil, 20));   // drawn once
    for (NSString *name in @[@"Desktop", @"Downloads", @"Documents", @"Pictures", @"Music", @"Movies", @"Public", @"Library", @"Applications"])
        CHECK(MGSymbol(MGFolderSymbol(NSHomeDirectory(), name), nil) != nil);
    CHECK(!MGFolderSymbol(left, @"Downloads") && MGSymbol(MGFolderSymbol(@"/", @"System"), nil));
    CHECK(MGDiskKind(@"/") == MGDiskInternal);
}

/// A document that is damaged, empty or locked by a password says so calmly, and it can go to the Trash while it is looked at and right after.
static void TestDocuments(void) {
    NSString *folder = P(left, @"documents");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    void (^make)(NSString *, NSDictionary *) = ^(NSString *name, NSDictionary *how) {
        CGRect page = CGRectMake(0, 0, 400, 300);
        CGContextRef c = CGPDFContextCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:P(folder, name)], &page, (__bridge CFDictionaryRef)how);
        for (int i = 0; i < 40; i++) { CGPDFContextBeginPage(c, NULL); CGContextSetRGBFillColor(c, 0.2, 0.4, i / 40.0, 1); CGContextFillRect(c, CGRectMake(40, 40, 200, 200)); CGPDFContextEndPage(c); }
        CGPDFContextClose(c);
        CGContextRelease(c);
    };
    make(@"1 whole.pdf", nil);
    make(@"2 locked.pdf", @{ (id)kCGPDFContextUserPassword: @"secret", (id)kCGPDFContextOwnerPassword: @"owner" });
    NSData *whole = [NSData dataWithContentsOfFile:P(folder, @"1 whole.pdf")];
    [[whole subdataWithRange:NSMakeRange(0, whole.length / 2)] writeToFile:P(folder, @"3 cut.pdf") atomically:NO];
    [[NSMutableData dataWithLength:5000] writeToFile:P(folder, @"4 damaged.pdf") atomically:NO];
    [NSData.data writeToFile:P(folder, @"5 empty.pdf") atomically:NO];
    NSArray<NSString *> *names = @[@"1 whole.pdf", @"2 locked.pdf", @"3 cut.pdf", @"4 damaged.pdf", @"5 empty.pdf"];
    [app.left go:folder];
    for (int after = 0; after < 2; after++) for (NSString *name in names) {
        NSString *path = P(folder, name);
        UNTIL([app.left.path isEqualToString:folder] && Shows(app.left, name));
        Wait(0.3);
        NSData *before = [NSData dataWithContentsOfFile:path];
        Select(app.left, @[name]);
        CHECK([app.left.targetPaths isEqual:@[path]]);
        Send(@"quickLook:");
        // Ours for a PDF file that can be read, that of macOS for the others.
        NSWindow *(^shown)(void) = ^NSWindow *{ return MGRead.current.window.visible ? MGRead.current.window : QLPreviewPanel.sharedPreviewPanel.visible ? QLPreviewPanel.sharedPreviewPanel : nil; };
        UNTIL(shown());
        Wait(after ? 0.1 : 2);
        if (!after) { printf("%s: %s\n", name.UTF8String, NSStringFromClass([shown() class]).UTF8String); ShotOf(shown(), [@"pdf " stringByAppendingString:name]); }
        CHECK([before isEqual:[NSData dataWithContentsOfFile:path]]);
        if (!after && [name hasPrefix:@"2"]) {   // the password is asked for in our window
            CHECK(MGRead.current.doc.needsPassword && !MGRead.current.doc.plan);
            for (NSString *word in @[@"wrong", @"secret"]) {
                NSTextField *field = [MGRead.current valueForKey:@"secret"];
                CHECK([field isKindOfClass:NSSecureTextField.class]);
                field.stringValue = word;
                [MGRead.current performSelector:@selector(passwordTyped:) withObject:nil];
                Wait(0.6);
                if ([word isEqualToString:@"wrong"]) { CHECK(MGRead.current.doc.needsPassword); ShotOf(MGRead.current.window, @"pdf wrong password"); }
            }
            CHECK(!MGRead.current.doc.needsPassword && MGRead.current.doc.plan && MGRead.current.doc.plan->count == 40);
            CHECK([MGRead.current.pages isKindOfClass:MGSheets.class]);
            ShotOf(MGRead.current.window, @"pdf unlocked");
        }
        if (after) { if (MGRead.current.window.visible) [MGRead.current.window performClose:nil]; else Send(@"quickLook:"); if (!Locked(@"Quick Look closes")) UNTIL(!shown()); }
        Send(@"moveToTrash:");
        UNTIL(![MGFileOps exists:path]);
        UNTIL(!Shows(app.left, name));
        CHECK(!Sheet());
        [shown() orderOut:nil];
        Send(@"undo:");
        UNTIL([MGFileOps exists:path]);
        CHECK([before isEqual:[NSData dataWithContentsOfFile:path]]);
    }
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

#include "Books.inc"

/// Opens a menu for a moment and pictures it.
static void MenuShot(NSMenu *menu, NSString *name) {
    NSString *folder = NSProcessInfo.processInfo.environment[@"MG_SHOTS"];
    NSTimer *timer = [NSTimer timerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *t) {
        CGImageRef (*capture)(CGRect, uint32_t, uint32_t, uint32_t) = dlsym(RTLD_DEFAULT, "CGWindowListCreateImage");
        for (NSDictionary *w in CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly, kCGNullWindowID))) {
            if ([w[@"kCGWindowOwnerPID"] intValue] != getpid() || [w[@"kCGWindowLayer"] intValue] < 100 || !capture) continue;
            CGImageRef image = capture(CGRectNull, 1 << 3, [w[@"kCGWindowNumber"] unsignedIntValue], 1 << 0);
            if (!image) continue;
            [[[[NSBitmapImageRep alloc] initWithCGImage:image] representationUsingType:NSBitmapImageFileTypePNG properties:@{}] writeToFile:P(folder, [name stringByAppendingString:@".png"]) atomically:YES];
            CGImageRelease(image);
        }
        [menu cancelTrackingWithoutAnimation];
    }];
    [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(200, app.window.contentView.bounds.size.height - 20) inView:app.window.contentView];
}

static id Labelled(NSView *root, Class kind, NSString *name) {
    return Find(root, ^BOOL(NSView *v) { return [v isKindOfClass:kind] && [v.accessibilityLabel isEqualToString:name]; });
}

/// Settings apply at once, in a window that blocks nothing; the list of shortcuts can be searched; empty lists explain themselves.
/// Stands in for a phone; the difficult ones are in CoreTests.m.
@interface MGDemoPhone : NSObject <MGPhotoSource> {
@public
    MGPhoneState now;
    BOOL cloud, broken, android, refuses;
    int opened, removed;
    NSMutableArray<MGPhoto *> *list;
    NSMutableDictionary<NSString *, NSData *> *contents;   // of files that are more than zeros, by path
}
@end
@implementation MGDemoPhone
- (instancetype)init {
    if (!(self = [super init])) return nil;
    now = MGPhoneReady;
    list = [NSMutableArray array];
    for (int i = 1; i <= 30; i++) {
        [list addObject:[MGPhoto path:[NSString stringWithFormat:@"DCIM/100APPLE/IMG_%04d.HEIC", i] size:100000 + i date:1780000000 + i * 86400]];
    }
    return self;
}
/// As an Android phone of three years looks on a Mac: photos and films from two folders. Nothing of it can be read.
- (void)fill {
    now = MGPhoneReady;
    [list removeAllObjects];
    const struct { const char *folder, *name, *ending; int count; int64_t size; } sorts[] = {
        { "DCIM/Camera", "", "jpg", 6200, 4100000 }, { "DCIM/Camera", "", "mp4", 310, 390000000 }, { "DCIM/Screenshots", "Screenshot_", "png", 840, 900000 },
        { "Pictures/Messages", "IMG_", "jpg", 2100, 260000 }, { "Pictures/Scans", "Scan_", "jpg", 47, 1700000 } };
    NSDateFormatter *stamp = [NSDateFormatter new];
    stamp.dateFormat = @"yyyyMMdd_HHmmss";
    for (int s = 0; s < 5; s++) for (int i = 0; i < sorts[s].count; i++) {
        time_t date = 1700000000 + (time_t)(i + 1) * 80000000 / sorts[s].count - s * 7000;
        NSString *name = [NSString stringWithFormat:@"%s/%s%@.%s", sorts[s].folder, sorts[s].name, [stamp stringFromDate:[NSDate dateWithTimeIntervalSince1970:date]], sorts[s].ending];
        [list addObject:[MGPhoto path:name size:sorts[s].size + i * 977 % 300000 date:date]];
    }
    list = list.mutableCopy;   // another list, as after another look
}
- (NSString *)identity { return @"demo"; }
- (NSUInteger)found { return now == MGPhoneListing ? 1840 : list.count; }
- (NSArray<MGPhoto *> *)at:(NSString *)path {
    for (MGPhoto *p in list) if ([p->path isEqualToString:path]) return @[p];
    return @[];
}
- (NSString *)name { return @"Alex’s phone"; }
- (MGPhoneState)state { return now; }
- (NSArray *)photos { return list; }
- (BOOL)usesCloud { return cloud; }
- (BOOL)mayDelete { return android; }
- (BOOL)remove:(MGPhoto *)p error:(NSError **)error {
    usleep(3000);
    if (refuses && removed++ % 2) { *error = MGError(@"no"); return NO; }
    for (MGPhoto *q in [self at:p->path]) [list removeObjectIdenticalTo:q];
    return YES;
}
- (void)open { opened++; }
- (void)close { opened--; }
- (void)reconnect { list = list.mutableCopy; }
- (NSData *)read:(MGPhoto *)p at:(int64_t)offset length:(int64_t)length error:(NSError **)error {
    usleep(8000);
    if (contents[p->path]) return [contents[p->path] subdataWithRange:NSMakeRange(offset, length)];
    return broken && [p->name hasSuffix:@"7.HEIC"] ? nil : [NSMutableData dataWithLength:length];
}
- (BOOL)fetch:(MGPhoto *)p to:(NSString *)path progress:(void (^)(int64_t))progress error:(NSError **)error { return NO; }
@end
static BOOL Says(NSWindow *w, NSString *text) { return [AllTexts(w) containsString:text]; }

/// The pictures must not depend on the disk of this Mac.
static void ShowRoom(int64_t room) {
    UNTIL([PhoneWindow().windowController valueForKey:@"plan"] != nil);
    ((MGTarget *)[PhoneWindow().windowController valueForKey:@"target"]).room = (MGRoom){ room, 4096, INT64_MAX, 10LL << 30 };
    [PhoneWindow().windowController performSelector:@selector(count)];
}

@interface MGPhoneWindow (Pages)
- (void)usePhone:(id<MGPhotoSource>)phone;
- (void)buildWork:(NSString *)problem paused:(BOOL)paused checking:(BOOL)checking;
@end

/// Copies everything into an empty folder and gives back the window with the result.
static NSWindow *CopiedAll(MGDemoPhone *phone) {
    [app photosFrom:phone];
    NSString *copy = L(@"Copy and verify");
    UNTIL(ButtonNamed(PhoneWindow().contentView, copy).enabled);
    [ButtonNamed(PhoneWindow().contentView, copy) performClick:nil];
    UNTIL(ButtonNamed(PhoneWindow().contentView, L(@"Show the report")) != nil && !MGPhoneWork.shared.running.count);
    return PhoneWindow();
}
static void PressKey(NSWindow *w, NSString *key) {
    NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:w.windowNumber context:nil characters:key charactersIgnoringModifiers:key isARepeat:NO keyCode:[key isEqualToString:@"\r"] ? 36 : 53];
    if (![w performKeyEquivalent:e]) [w keyDown:e];
}

/// The files leave the phone: the choice, the question, the work and its result.
static void EachErasePage(MGDemoPhone *phone, void (^look)(NSWindow *w, NSString *name)) {
    phone->android = YES;
    phone->broken = NO;
    phone->now = MGPhoneReady;
    MGImport.patience = 0.01;
    [phone->list removeAllObjects];
    for (int i = 0; i < 40; i++) [phone->list addObject:[MGPhoto path:[NSString stringWithFormat:@"DCIM/101APPLE/IMG_%04d.%@", 2000 + i, i % 5 ? @"HEIC" : @"MOV"] size:300000 + i * 1000 date:1782000000 + i * 90000]];
    NSWindow *w = CopiedAll(phone);
    NSString *deletes = L(@"Delete files with a verified copy from the phone"), *on = L(@"Continue…");
    UNTIL(Says(w, L(@"You have one copy now.")));
    CHECK(ButtonNamed(w.contentView, L(@"Keep on the phone")).state && !ButtonNamed(w.contentView, deletes).state && ButtonNamed(w.contentView, L(@"Done")));
    look(w, @"phone-next");
    NSUInteger all = phone->list.count;
    // Return and Escape say no, and then the choice begins anew.
    for (NSString *key in @[@"\r", @"\e"]) {
        [ButtonNamed(w.contentView, deletes) performClick:nil];
        CHECK(!ButtonNamed(w.contentView, L(@"Keep on the phone")).state && ButtonNamed(w.contentView, on));
        [ButtonNamed(w.contentView, on) performClick:nil];
        UNTIL(w.attachedSheet != nil);
        if ([key isEqualToString:@"\r"]) look(w.attachedSheet, @"phone-question");
        PressKey(w.attachedSheet, key);
        UNTIL(!w.attachedSheet);
        UNTIL(ButtonNamed(w.contentView, L(@"Keep on the phone")).state);
        CHECK(phone->list.count == all);
    }
    phone->refuses = YES;
    [ButtonNamed(w.contentView, deletes) performClick:nil];
    [ButtonNamed(w.contentView, on) performClick:nil];
    UNTIL(w.attachedSheet != nil);
    [ButtonNamed(w.attachedSheet.contentView, [NSString stringWithFormat:L(@"Delete from the phone: %@"), MGFormatCount(all)]) performClick:nil];
    UNTIL(Says(w, L(@"Deleting from the phone…")));
    look(w, @"phone-erases");
    UNTIL(ButtonNamed(w.contentView, L(@"Show the report")) != nil);
    CHECK(phone->list.count == all / 2 && !ButtonNamed(w.contentView, deletes));
    look(w, @"phone-erased");
    [ButtonNamed(w.contentView, L(@"Show the report")) performClick:nil];
    UNTIL(w.attachedSheet != nil);
    look(w.attachedSheet, @"phone-stays");
    [ButtonNamed(w.attachedSheet.contentView, L(@"Close")) performClick:nil];
    UNTIL(!w.attachedSheet);
    [w performClose:nil];
    phone->refuses = phone->android = NO;
}

/// Every page of the window that copies from a phone.
static void EachPhonePage(MGDemoPhone *phone, void (^look)(NSWindow *w, NSString *name)) {
    for (NSNumber *state in @[@(MGPhoneAway), @(MGPhoneLocked), @(MGPhoneSilent), @(MGPhoneBusy), @(MGPhoneEmpty), @(MGPhoneListing)]) {
        phone->now = state.integerValue;
        [app photosFrom:phone];
        UNTIL(PhoneWindow() != nil);
        look(PhoneWindow(), [NSString stringWithFormat:@"phone-%@", state]);
        [PhoneWindow() performClose:nil];
    }
    // The work itself: the phone goes away, three files do not come
    MGImport.patience = 0.01;
    phone->now = MGPhoneReady;
    phone->broken = YES;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"phones"];
    [app photosFrom:phone];
    NSString *copy = L(@"Copy and verify");
    UNTIL(ButtonNamed(PhoneWindow().contentView, copy).enabled);
    [ButtonNamed(PhoneWindow().contentView, copy) performClick:nil];
    UNTIL(MGPhoneWork.shared.running.firstObject.doneFiles > 5);
    phone->now = MGPhoneAway;
    UNTIL(MGPhoneWork.shared.running.firstObject.problem != nil);
    Wait(0.3);
    look(PhoneWindow(), @"phone-problem");
    [ButtonNamed(PhoneWindow().contentView, L(@"Pause")) performClick:nil];
    phone->now = MGPhoneReady;
    UNTIL(Says(PhoneWindow(), L(@"Paused")));
    look(PhoneWindow(), @"phone-paused");
    [(MGPhoneWindow *)PhoneWindow().windowController buildWork:nil paused:NO checking:YES];   // too short to be met by chance
    look(PhoneWindow(), @"phone-checks");
    [(MGPhoneWindow *)PhoneWindow().windowController buildWork:nil paused:YES checking:NO];
    [ButtonNamed(PhoneWindow().contentView, L(@"Resume")) performClick:nil];
    UNTIL(ButtonNamed(PhoneWindow().contentView, L(@"Show the list")) != nil);
    look(PhoneWindow(), @"phone-end");
    [ButtonNamed(PhoneWindow().contentView, L(@"Show the report")) performClick:nil];
    UNTIL(PhoneWindow().attachedSheet != nil);
    look(PhoneWindow().attachedSheet, @"phone-report");
    [ButtonNamed(PhoneWindow().attachedSheet.contentView, L(@"Close")) performClick:nil];
    UNTIL(!PhoneWindow().attachedSheet);
    [PhoneWindow() performClose:nil];
    EachErasePage(phone, look);
    [phone fill];
    phone->cloud = YES;
    [app photosFrom:phone];
    ShowRoom(900LL << 30);
    look(PhoneWindow(), @"phone-choice");
    NSSegmentedControl *views = Labelled(PhoneWindow().contentView, NSSegmentedControl.class, L(@"View"));
    views.selectedSegment = 1;
    [views sendAction:views.action to:views.target];
    look(PhoneWindow(), @"phone-table");
    views = Labelled(PhoneWindow().contentView, NSSegmentedControl.class, L(@"View"));
    views.selectedSegment = 0;
    [views sendAction:views.action to:views.target];
    // Room for only a part, and another disk for all
    MGTarget *target = [PhoneWindow().windowController valueForKey:@"target"];
    target.room = (MGRoom){ 60LL << 30, 4096, INT64_MAX, 10LL << 30 };
    MGOtherDisk *other = [MGOtherDisk new];
    other->path = @"/Volumes/Photos";
    other->name = @"Photos";
    other->free = 900LL << 30;
    [PhoneWindow().windowController setValue:@[other] forKey:@"others"];
    [PhoneWindow().windowController performSelector:@selector(count)];
    look(PhoneWindow(), @"phone-room");
    [PhoneWindow() performClose:nil];
}

static NSString *Tip(NSString *action) {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:@"x" action:NSSelectorFromString(action) keyEquivalent:@""];
    return [app validateMenuItem:item] ? nil : item.toolTip ?: @"";
}

/// A phone as a disk in a panel.
static void TestPhonePanel(void) {
    MGDemoPhone *phone = [MGDemoPhone new];
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:300 pixelsHigh:200 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    memset(rep.bitmapData, 0x99, rep.bytesPerRow * 200);
    NSData *picture = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    phone->contents = [@{ @"DCIM/200/Real.png": picture } mutableCopy];
    [phone->list addObject:[MGPhoto path:@"DCIM/200/Real.png" size:picture.length date:1780000000]];
    [phone->list addObject:[MGPhoto path:@"DCIM/200/Film.mov" size:40 << 20 date:1780000001]];
    [phone->list addObject:[MGPhoto path:@"DCIM/200/Long.mov" size:2LL << 30 date:1780000002]];
    MGPhoneSpace *space = [[MGPhoneSpace alloc] initWithSource:phone];
    [MGSpaces add:space];
    MGSidebar *bar = [app valueForKey:@"sidebar"];
    bar.phones = @[phone];
    NSString *left = app.left.path, *right = app.right.path, *into = P(right, @"From phone"), *key = space.key;
    NSString *(^in)(NSString *) = ^(NSString *path) { return P(key, path); };
    [NSFileManager.defaultManager createDirectoryAtPath:into withIntermediateDirectories:YES attributes:nil error:nil];
    void (^changed)(void) = ^{ [NSNotificationCenter.defaultCenter postNotificationName:MGSpaceChanged object:space]; };
    NSArray<NSString *> *(^names)(void) = ^{ return (NSArray *)[app.left.items valueForKey:@"name"]; };

    // Before the phone is ready the panel says what it waits for, then the folder opens by itself.
    phone->now = MGPhoneAway;
    [app.left focusList];
    bar.opened(key, NO);
    UNTIL([app.left.path isEqualToString:key] && !app.left.items.count);
    NSView *hint = [app.left valueForKey:@"hint"];
    CHECK(!hint.hidden && Find(hint, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue containsString:@"Connect the phone “Alex’s phone”"]; }));
    phone->now = MGPhoneReady;
    changed();
    UNTIL(app.left.items.count == 2);
    CHECK(hint.hidden && [names() isEqual:(@[@"All photos and videos", @"DCIM"])] && phone->opened == 1);
    CHECK([app.window.title isEqualToString:@"Alex’s phone"] && [[[bar valueForKey:@"spots"] objectAtIndex:Find(bar, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; }) ? ((NSTableView *)Find(bar, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; })).selectedRow : 0] valueForKey:@"phone"] == phone);
    CHECK([app.left.tabPaths containsObject:key]);
    [app.left up];
    Wait(0.1);
    CHECK([app.left.path isEqualToString:key]);   // the top

    // All photos with their filters
    CHECK(![app.left valueForKey:@"chipRow"]);   // made when it is needed
    Select(app.left, @[@"All photos and videos"]);
    Key(NSCarriageReturnCharacter, 0);
    UNTIL(app.left.items.count == 34 && [app.left valueForKey:@"chipRow"]);
    NSArray<NSButton *> *chips = [app.left valueForKey:@"chips"];
    NSView *chipRow = [app.left valueForKey:@"chipRow"];
    CHECK(!chipRow.hidden && chipRow.frame.size.width > 200);
    CHECK([app.window.title isEqualToString:@"All photos and videos"]);
    [chips[1] performClick:nil];
    CHECK(app.left.items.count == 3 && [app.left.cursor->name hasSuffix:@".mov"]);
    [chips[2] performClick:nil];
    CHECK(app.left.items.count == 2 && [app.left.cursor->name isEqualToString:@"Long.mov"]);
    app.left.filter = @"real";
    CHECK(app.left.items.count == 1);
    [app.left focusList];
    Key(0x1b, 0);
    CHECK(app.left.items.count == 34 && !chips[1].state && !chips[2].state);
    ShotOf(app.window, @"phone-album");
    [app.left up];
    UNTIL([app.left.path isEqualToString:key] && chipRow.hidden && [app.left.cursor->name isEqualToString:@"All photos and videos"]);

    // Looking
    [app.left go:in(@"DCIM/200")];
    UNTIL(app.left.items.count == 4);
    BOOL hidden = app.preview.hidden;
    if (hidden) Send(@"togglePreview:");
    Select(app.left, @[@"Real.png"]);
    NSImageView *image = [app.preview valueForKey:@"image"];
    UNTIL([MGFetched.shared known:app.left.cursor] && fabs(image.image.size.width / image.image.size.height - 1.5) < 0.02);
    NSString *seen = [MGFetched.shared known:app.left.cursor];
    CHECK([[NSData dataWithContentsOfFile:seen] isEqual:picture]);
    if (hidden) Send(@"togglePreview:");
    Send(@"quickLook:");
    UNTIL([MGLook.current.here isEqualToString:seen] && !MGLook.current.message);
    // What is large asks first, and what is very large has to be copied.
    Select(app.left, @[@"Film.mov"]);
    MGItem *film = app.left.cursor;
    Send(@"quickLook:");
    UNTIL([MGLook.current.list.current.path isEqualToString:film.path] && MGLook.current.message != nil);
    CHECK(Says(MGLook.current.window, [NSString stringWithFormat:@"This file has %@ and is not on this Mac.", MGFormatBytes(40 << 20)]) && ButtonNamed(MGLook.current.message, @"Fetch and Open"));
    Wait(0.5);
    CHECK(![MGFetched.shared known:film] && !MGLook.current.here);
    Select(app.left, @[@"Long.mov"]);
    Send(@"view:");
    UNTIL([MGLook.current.list.current.item->name isEqualToString:@"Long.mov"] && MGLook.current.message != nil);
    CHECK(Says(MGLook.current.window, @"Copy it to the computer first (F5).") && !ButtonNamed(MGLook.current.message, @"Fetch and Open"));
    CheckFits(MGLook.current.window.contentView, @"a film of the phone");
    [MGLook.current.window performClose:nil];
    UNTIL(!MGLook.current);

    // What cannot be done says why.
    for (NSString *a in @[@"rename:", @"newFolder:", @"paste:"]) CHECK([Tip(a) containsString:@"cannot be changed"]);
    CHECK([Tip(@"setTag:") containsString:@"only with files on the computer"]);
    for (NSString *a in @[@"moveToTrash:", @"deleteForever:", @"moveToOther:", @"cut:"]) CHECK([Tip(a) containsString:@"cannot be deleted"]);
    for (NSString *a in @[@"checksums:", @"copy:", @"search:", @"revealInFinder:"]) CHECK([Tip(a) containsString:@"only with files on the computer"]);
    for (NSString *a in @[@"copyToOther:", @"quickLook:", @"view:", @"toggleFlat:", @"refresh:", @"toggleBookmark:"]) CHECK(!Tip(a));
    for (NSString *a in @[@"moveToTrash:", @"deleteForever:", @"moveToOther:", @"rename:", @"newFolder:", @"cut:", @"paste:", @"checksums:", @"edit:", @"multiRename:"]) {
        Send(a);
        CHECK(!Sheet() && app.left.items.count == 4);
    }
    phone->android = YES;   // F6 works where the phone lets its files go; F8 does not yet
    CHECK(!Tip(@"moveToOther:") && [Tip(@"cut:") containsString:@"cannot be deleted"]);
    phone->android = NO;

    // F5 with folders, and again with a question
    [app.right go:into];
    UNTIL([app.right.path isEqualToString:into]);
    [app.left go:in(@"DCIM")];
    UNTIL(app.left.items.count == 3);
    Select(app.left, @[@"100APPLE"]);
    NSString *copies = P(into, @"100APPLE");
    NSUInteger (^count)(void) = ^{ return [NSFileManager.defaultManager contentsOfDirectoryAtPath:copies error:nil].count; };
    MGImport.patience = 0.01;
    Send(@"copyToOther:");
    UNTIL(count() == 30 && !MGPhoneWork.shared.running.count);
    CHECK(!PhoneWindow() && Exists(P(copies, @"IMG_0007.HEIC")));
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    CHECK(((MGGrid *)Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; })).rows.count == 30);
    [ButtonNamed(Sheet().contentView, @"Skip these") performClick:nil];
    UNTIL(!Sheet());
    Wait(0.3);
    CHECK(count() == 30 && !MGPhoneWork.shared.running.count);
    [app.left go:in(@"DCIM/100APPLE")];
    UNTIL(app.left.items.count == 31);
    CHECK([app.left allItems][5]->copied);
    Select(app.left, @[@"IMG_0007.HEIC"]);
    ShotOf(app.window, @"phone-folder");

    // F6 copies, checks and asks; only then the files go. Undoing the copy would destroy the only one, so it is not offered.
    phone->android = YES;
    NSUInteger before = phone->list.count;
    [app.left go:in(@"DCIM/200")];
    UNTIL(app.left.items.count == 4);
    MGAction *undoable = app.history.undoable;
    for (int yes = 0; yes < 2; yes++) {
        Select(app.left, @[@"Real.png"]);
        Send(@"moveToOther:");
        if (yes) {   // it is there already
            UNTIL(Sheet() != nil);
            [ButtonNamed(Sheet().contentView, @"Replace") performClick:nil];
        }
        UNTIL([Sheet().title containsString:@"Delete files from the phone"]);
        CHECK(phone->list.count == before && Exists(P(into, @"Real.png")));
        [ButtonNamed(Sheet().contentView, yes ? @"Delete from the phone: 1" : @"Cancel") performClick:nil];
        UNTIL(!Sheet());
        if (!yes) { Wait(0.2); CHECK(phone->list.count == before && !PhoneWindow() && app.history.undoable != undoable); undoable = app.history.undoable; }
    }
    UNTIL(phone->list.count == before - 1);
    Wait(0.3);
    CHECK(!PhoneWindow() && [[NSData dataWithContentsOfFile:P(into, @"Real.png")] isEqual:picture] && app.history.undoable == undoable);
    changed();
    UNTIL(app.left.items.count == 3);
    [phone->list addObject:[MGPhoto path:@"DCIM/200/Real.png" size:picture.length date:1780000000]];
    phone->list = phone->list.mutableCopy;
    phone->android = NO;
    [app.left go:in(@"DCIM/100APPLE")];
    UNTIL(app.left.items.count == 31);
    Select(app.left, @[@"IMG_0007.HEIC"]);

    // The cursor comes back with the phone.
    phone->now = MGPhoneAway;
    changed();
    UNTIL(app.left.items.count == 1);
    ShotOf(app.window, @"phone-gone");
    phone->now = MGPhoneReady;
    changed();
    UNTIL(app.left.items.count == 31 && [app.left.cursor->name isEqualToString:@"IMG_0007.HEIC"]);

    // Nothing goes to the phone, a bookmark leads to it, and the list of disks has it at the end.
    [app.right focusList];
    [app.right selectMatching:^BOOL(MGItem *it) { return YES; }];
    Send(@"copyToOther:");
    CHECK(!Sheet() && !app.queue.busy);
    [app.left focusList];
    Send(@"toggleBookmark:");
    CHECK([[bar valueForKeyPath:@"spots.title"] containsObject:@"100APPLE"]);
    Send(@"toggleBookmark:");
    NSMenu *disks = [app disksMenuForPanel:app.left];
    CHECK([disks.itemArray.lastObject.title isEqualToString:@"Alex’s phone"] && disks.itemArray.lastObject.state && disks.itemArray[disks.numberOfItems - 2].separatorItem);
    [app.left newTab:app.left.path];
    UNTIL(app.left.tabCount == 2 && app.left.items.count == 31);
    [app.left closeTab];
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [app.right go:right];
    UNTIL([app.right.path isEqualToString:right]);
    [NSFileManager.defaultManager removeItemAtPath:into error:nil];
    [MGFetched.shared forget];
    CHECK(!Exists(seen));
    bar.phones = @[];
}

/// Every file in one table: one choice in two views, filters that hide and never drop, and single photos.
static void TestPhotoTable(MGDemoPhone *phone) {
    __block MGPhoneWindow *w = PhoneWindow().windowController;
    NSUInteger (^chosen)(void) = ^NSUInteger { return ((MGPlan *)[w valueForKey:@"plan"]).chosen.count; };
    void (^view)(NSInteger) = ^(NSInteger n) {
        NSSegmentedControl *c = Labelled(w.window.contentView, NSSegmentedControl.class, @"View");
        c.selectedSegment = n;
        [c sendAction:c.action to:c.target];
    };
    CHECK(chosen() == 30);
    view(1);
    MGPhotoTable *table = [w valueForKey:@"table"];
    NSTableView *list = table.table;
    NSString *(^name)(NSInteger) = ^(NSInteger row) { return ((NSTableCellView *)[list viewAtColumn:1 row:row makeIfNecessary:YES]).textField.stringValue; };
    CHECK(table && list.numberOfRows == 30 && chosen() == 30 && [name(0) isEqualToString:@"IMG_0030.HEIC"]);   // the largest on top
    ShotOf(w.window, @"phone-table");
    // The box of a line, and all boxes of a selection.
    [(NSButton *)[list viewAtColumn:0 row:0 makeIfNecessary:YES] performClick:nil];
    CHECK(chosen() == 29 && ![table.chosen containsIndex:29]);
    [list selectRowIndexes:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, 3)] byExtendingSelection:NO];
    [(NSButton *)[list viewAtColumn:0 row:2 makeIfNecessary:YES] performClick:nil];
    CHECK(chosen() == 26);
    // What a filter hides stays chosen, and the window says so.
    NSSearchField *search = Labelled(table, NSSearchField.class, @"Search in names");
    search.stringValue = @"img_000";
    [search sendAction:search.action to:search.target];
    CHECK(list.numberOfRows == 9 && chosen() == 26 && Says(w.window, @"Chosen but not shown now: 17."));
    [list selectAll:nil];   // all of them are chosen, so none is any more
    CHECK(chosen() == 17);
    [list selectAll:nil];
    CHECK(chosen() == 26);
    search.stringValue = @"";
    [search sendAction:search.action to:search.target];
    NSButton *films = ButtonNamed(table, @"Videos"), *photos = ButtonNamed(table, @"Photos"), *without = ButtonNamed(table, @"Without a copy");
    [films performClick:nil];
    CHECK(!list.numberOfRows);
    [photos performClick:nil];   // both are the same as none
    CHECK(list.numberOfRows == 30);
    [films performClick:nil];
    [photos performClick:nil];
    [without performClick:nil];
    CHECK(list.numberOfRows == 30);
    [without performClick:nil];
    NSPopUpButton *sizes = Labelled(table, NSPopUpButton.class, @"Size"), *places = Labelled(table, NSPopUpButton.class, @"Folder");
    [sizes selectItemAtIndex:1];
    [sizes sendAction:sizes.action to:sizes.target];
    CHECK(!list.numberOfRows && chosen() == 26);
    [sizes selectItemAtIndex:0];
    [sizes sendAction:sizes.action to:sizes.target];
    CHECK(places.numberOfItems == 2);
    [places selectItemAtIndex:1];
    [places sendAction:places.action to:places.target];
    CHECK(list.numberOfRows == 30);
    // A click on a heading sorts.
    list.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]];
    CHECK([name(0) isEqualToString:@"IMG_0001.HEIC"] && [name(29) isEqualToString:@"IMG_0030.HEIC"]);
    // The other view shows the folders, and what was chosen here is still there.
    view(0);
    CHECK(![w valueForKey:@"table"] && chosen() == 30);
    view(1);
    CHECK(chosen() == 26);
    view(0);
    // A folder is a source as well. Its copies may not go into itself.
    NSString *card = P(NSTemporaryDirectory(), NSUUID.UUID.UUIDString);
    [NSFileManager.defaultManager createDirectoryAtPath:P(card, @"DCIM/100CARD") withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 0; i < 3; i++) [[NSMutableData dataWithLength:5000 + i] writeToFile:P(card, ([NSString stringWithFormat:@"DCIM/100CARD/P%d.JPG", i])) atomically:NO];
    [@"x" writeToFile:P(card, @"notes.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [w usePhone:[MGPhotoFolder at:card]];
    UNTIL(chosen() == 3);
    [w setValue:P(card, @"copies") forKey:@"folder"];
    [w performSelector:@selector(count)];
    CHECK(!ButtonNamed(w.window.contentView, @"Copy and verify").enabled && Says(w.window, @"The copies cannot go into the folder that they come from."));
    NSString *to = P(NSTemporaryDirectory(), NSUUID.UUID.UUIDString);
    [w setValue:to forKey:@"folder"];
    [w setValue:@(MGLayoutNone) forKey:@"layout"];
    [w performSelector:@selector(readFolder)];
    UNTIL([w valueForKey:@"target"] && ButtonNamed(w.window.contentView, @"Copy and verify").enabled);
    MGPlan *plan = [w valueForKey:@"plan"];
    CHECK(plan.chosen.count == 3);
    [ButtonNamed(w.window.contentView, @"Copy and verify") performClick:nil];
    UNTIL(Exists(P(to, @"P0.JPG")) && Exists(P(to, @"P2.JPG")) && !MGPhoneWork.shared.running.count);
    CHECK([[NSData dataWithContentsOfFile:P(to, @"P1.JPG")] isEqualToData:[NSData dataWithContentsOfFile:P(card, @"DCIM/100CARD/P1.JPG")]] && Exists(P(card, @"DCIM/100CARD/P1.JPG")));
    [PhoneWindow() performClose:nil];
    UNTIL(!PhoneWindow());
    // The next time the table says which ones have a copy that was verified, and which only lie there.
    [NSFileManager.defaultManager removeItemAtPath:P(to, @"P2.JPG") error:nil];
    [[NSMutableData dataWithLength:6000] writeToFile:P(card, @"DCIM/100CARD/P3.JPG") atomically:NO];
    [NSFileManager.defaultManager copyItemAtPath:P(card, @"DCIM/100CARD/P3.JPG") toPath:P(to, @"P3.JPG") error:nil];
    [app photosFrom:[MGPhotoFolder at:card]];
    w = PhoneWindow().windowController;
    [w setValue:to forKey:@"folder"];
    [w setValue:@(MGLayoutNone) forKey:@"layout"];
    [w performSelector:@selector(readFolder)];
    UNTIL([w valueForKey:@"target"] && ButtonNamed(w.window.contentView, @"Copy and verify").enabled);
    CHECK(chosen() == 4 && Says(w.window, @"To copy: files: 1, 4.9 KB"));
    view(1);
    list = ((MGPhotoTable *)[w valueForKey:@"table"]).table;
    list.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]];
    NSString *(^state)(NSInteger) = ^(NSInteger row) { return ((NSTableCellView *)[list viewAtColumn:list.numberOfColumns - 1 row:row makeIfNecessary:YES]).textField.stringValue; };
    CHECK(list.numberOfRows == 4 && [state(0) isEqualToString:@"verified"] && [state(1) isEqualToString:@"verified"] && !state(2).length && [state(3) isEqualToString:@"copied"]);
    if (list.numberOfRows == 4) printf("states: %s, %s, %s, %s\n", state(0).UTF8String, state(1).UTF8String, state(2).UTF8String, state(3).UTF8String);
    ShotOf(w.window, @"phone-table-copied");
    [PhoneWindow() performClose:nil];
    UNTIL(!PhoneWindow());
    [NSFileManager.defaultManager removeItemAtPath:card error:nil];
    [NSFileManager.defaultManager removeItemAtPath:to error:nil];
    [NSFileManager.defaultManager removeItemAtPath:MGJournal.folder error:nil];
    [app photosFrom:phone];
    UNTIL(ButtonNamed(PhoneWindow().contentView, @"Copy and verify").enabled);
    [(NSPopUpButton *)[PhoneWindow().windowController valueForKey:@"layouts"] selectItemWithTag:MGLayoutNone];
    [PhoneWindow().windowController setValue:@(MGLayoutNone) forKey:@"layout"];
}

static void TestPhotos(void) {
    MGDemoPhone *phone = [MGDemoPhone new];
    MGSidebar *bar = [app valueForKey:@"sidebar"];
    bar.phones = @[phone];
    NSTableView *table = Find(bar, ^BOOL(NSView *v) { return [v isKindOfClass:NSTableView.class]; });
    NSInteger row = -1;
    for (NSInteger i = 0; i < table.numberOfRows; i++) if (Find([table viewAtColumn:0 row:i makeIfNecessary:YES], ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue isEqualToString:phone.name]; })) row = i;
    CHECK(row > 0 && [bar tableView:table shouldSelectRow:row] && ![bar tableView:table shouldSelectRow:row - 2]);
    // The window follows the phone: locked, reading, ready.
    phone->now = MGPhoneLocked;
    MGImport.patience = 0.01;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"phones"];
    NSString *to = P(app.active.path, phone.name);
    [NSUserDefaults.standardUserDefaults setObject:to forKey:[@"photos of " stringByAppendingString:phone.name]];   // as an older version has kept it
    bar.phoneChosen(phone);
    UNTIL(PhoneWindow() != nil && phone->opened == 1);
    CHECK(!ButtonNamed(PhoneWindow().contentView, @"Copy and verify") && !Sheet() && Says(PhoneWindow(), @"Then enter the code of the phone."));
    phone->now = MGPhoneListing;
    UNTIL(Says(PhoneWindow(), [NSString stringWithFormat:@"Reading the list: %@ files", MGFormatCount(1840)]));
    CHECK(!ButtonNamed(PhoneWindow().contentView, @"Copy and verify").enabled);
    phone->now = MGPhoneReady;
    __block NSButton *copy = ButtonNamed(PhoneWindow().contentView, @"Copy and verify");
    UNTIL(copy.enabled);
    [(NSPopUpButton *)[PhoneWindow().windowController valueForKey:@"layouts"] selectItemWithTag:MGLayoutNone];
    [PhoneWindow().windowController setValue:@(MGLayoutNone) forKey:@"layout"];
    // Without a folder there is nothing to copy, and the numbers follow every click.
    MGGrid *folders = [PhoneWindow().windowController valueForKey:@"folders"];
    NSButton *check = (NSButton *)[folders.table viewAtColumn:0 row:0 makeIfNecessary:YES];
    [check performClick:nil];
    CHECK(!copy.enabled && Says(PhoneWindow(), @"Choose at least one folder."));
    [check performClick:nil];
    CHECK(copy.enabled);
    TestPhotoTable(phone);
    copy = ButtonNamed(PhoneWindow().contentView, @"Copy and verify");
    CHECK(copy.enabled);
    NSUInteger (^count)(void) = ^NSUInteger { NSUInteger n = 0; for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:to]) n += [f hasSuffix:@".HEIC"]; return n; };
    [copy performClick:nil];
    UNTIL(ButtonNamed(PhoneWindow().contentView, @"Hide the window") != nil);
    [ButtonNamed(PhoneWindow().contentView, @"Pause") performClick:nil];
    UNTIL(ButtonNamed(PhoneWindow().contentView, @"Resume") != nil && Says(PhoneWindow(), @"Paused"));
    [ButtonNamed(PhoneWindow().contentView, @"Resume") performClick:nil];
    [PhoneWindow() performClose:nil];
    UNTIL(!PhoneWindow());
    UNTIL(PhoneWindow() != nil && count() == 30);   // it comes back with the result
    CHECK(Says(PhoneWindow(), [NSString stringWithFormat:@"%@ files have a verified copy (%@)", @"30", MGFormatBytes(3000465)]));
    [ButtonNamed(PhoneWindow().contentView, @"Show the report") performClick:nil];
    UNTIL(PhoneWindow().attachedSheet != nil);
    CHECK(((MGGrid *)Find(PhoneWindow().attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; })).rows.count == 30);
    [ButtonNamed(PhoneWindow().attachedSheet.contentView, @"Close") performClick:nil];
    [PhoneWindow() performClose:nil];
    UNTIL(phone->opened == 0);   // nobody holds the phone any more
    UNTIL([app.history.undoable.title containsString:phone.name]);
    Send(@"undo:");
    UNTIL(count() == 0);
    // What did not come is listed, and can be tried again. The folder and its order are those of the last time.
    phone->broken = YES;
    [app photosFrom:phone];
    // A folder for the videos that is there already goes on being used, whoever has made it.
    NSString *place = P(NSTemporaryDirectory(), NSUUID.UUID.UUIDString);
    MGPhoneWindow *photos = PhoneWindow().windowController;
    id kept = [photos valueForKey:@"folder"];
    [photos setValue:place forKey:@"folder"];
    CHECK([[photos valueForKey:@"filmsFolder"] isEqualToString:@"Videos"]);
    [NSFileManager.defaultManager createDirectoryAtPath:P(place, @"Wideo") withIntermediateDirectories:YES attributes:nil error:nil];
    CHECK([[photos valueForKey:@"filmsFolder"] isEqualToString:@"Wideo"]);
    [NSFileManager.defaultManager removeItemAtPath:place error:nil];
    [photos setValue:kept forKey:@"folder"];
    UNTIL((copy = ButtonNamed(PhoneWindow().contentView, @"Copy and verify")).enabled);
    CHECK([[PhoneWindow().windowController valueForKey:@"layout"] intValue] == MGLayoutNone && [[PhoneWindow().windowController valueForKey:@"folder"] isEqualToString:to]);
    [copy performClick:nil];
    UNTIL(ButtonNamed(PhoneWindow().contentView, @"Show the list") != nil);
    CHECK(Says(PhoneWindow(), @"Not copied: 3") && count() == 27);
    Shot(@"missed");
    [ButtonNamed(PhoneWindow().contentView, @"Show the list") performClick:nil];
    UNTIL(PhoneWindow().attachedSheet != nil);
    MGGrid *list = Find(PhoneWindow().attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(list.rows.count == 3 && [list.rows[1][0] hasSuffix:@"IMG_0017.HEIC"]);
    [ButtonNamed(PhoneWindow().attachedSheet.contentView, @"Close") performClick:nil];
    phone->broken = NO;
    [ButtonNamed(PhoneWindow().contentView, @"Retry failed") performClick:nil];
    UNTIL(count() == 30 && ButtonNamed(PhoneWindow().contentView, @"Done") != nil && !ButtonNamed(PhoneWindow().contentView, @"Retry failed"));
    [PhoneWindow() performClose:nil];
    // Ended by the user it stays in the sidebar, and goes on from there.
    [NSFileManager.defaultManager removeItemAtPath:to error:nil];
    [NSFileManager.defaultManager removeItemAtPath:MGJournal.folder error:nil];
    [app photosFrom:phone];
    UNTIL((copy = ButtonNamed(PhoneWindow().contentView, @"Copy and verify")).enabled);
    if (!copy.enabled) printf("the window says: %s\n", AllTexts(PhoneWindow()).UTF8String);
    [copy performClick:nil];
    UNTIL(count() > 3);
    [ButtonNamed(PhoneWindow().contentView, @"Stop") performClick:nil];
    UNTIL(Says(PhoneWindow(), @"Stopped. You can finish it later.") && bar.unfinished.count == 1);
    CHECK(count() < 30 && ButtonNamed(PhoneWindow().contentView, @"Finish"));
    [PhoneWindow() performClose:nil];
    [MGPhoneWork.shared goOn:MGPhoneWork.shared.unfinished[0] from:phone];
    CHECK(!bar.unfinished.count);
    UNTIL(count() == 30 && PhoneWindow() != nil);
    [PhoneWindow() performClose:nil];
    UNTIL(phone->opened == 0 && !PhoneWindow());
    bar.phones = @[];
    [NSFileManager.defaultManager removeItemAtPath:to error:nil];
    [app reloadBoth];
}

static void TestSticks(void) {
    NSDictionary *(^disk)(NSString *, BOOL, BOOL) = ^(NSString *protocol, BOOL removable, BOOL internal) {
        return @{ (__bridge NSString *)kDADiskDescriptionDeviceProtocolKey: protocol, (__bridge NSString *)kDADiskDescriptionMediaRemovableKey: @(removable), (__bridge NSString *)kDADiskDescriptionDeviceInternalKey: @(internal) };
    };
    CHECK(MGDiskKindOf(disk(@"USB", YES, NO)) == MGDiskStick && MGDiskKindOf(disk(@"USB", NO, NO)) == MGDiskExternal && MGDiskKindOf(disk(@"Secure Digital", YES, YES)) == MGDiskCard);
    CHECK(MGDiskKindOf(disk(@"Disk Image", YES, NO)) == MGDiskImage && MGDiskKindOf(disk(@"Apple Fabric", NO, YES)) == MGDiskInternal);
}

@interface MGAccessGuide : NSPanel
+ (instancetype)guide;
+ (NSPoint)placeFor:(NSSize)size beside:(NSRect)other on:(NSRect)screen;
@end

/// Folders as on a real Mac. Nothing is read, so macOS asks nothing.
static NSArray<NSString *> *DemoFolders(void) {
    NSString *home = NSHomeDirectory();
    return @[P(home, @"Desktop"), P(home, @"Documents"), P(home, @"Downloads"), P(home, @"Library/Mobile Documents/com~apple~CloudDocs"), P(home, @"Library/CloudStorage/GoogleDrive-a@example.com")];
}

/// One button, one question after the other, and what happens after a refusal.
static void TestAccess(void) {
    if (MGDirectory.hasFullAccess) return;
    NSSet *before = MGDirectory.allowedFolders;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"access"];
    [NSFileManager.defaultManager createDirectoryAtPath:DemoFolders()[1] withIntermediateDirectories:YES attributes:nil error:nil];
    NSMutableArray *asked = [NSMutableArray array];
    dispatch_semaphore_t answer = dispatch_semaphore_create(0);
    __block BOOL ended = NO;
    BOOL (^yes)(NSString *) = ^BOOL(NSString *path) { @synchronized (asked) { [asked addObject:path]; } dispatch_semaphore_wait(answer, DISPATCH_TIME_FOREVER); return YES; };
    [app askForFolders:DemoFolders() now:NO read:yes then:^{ ended = YES; }];
    UNTIL(Sheet() != nil);
    NSButton *start = ButtonNamed(Sheet().contentView, @"Allow Folders");
    CHECK(start && asked.count == 0);   // nothing is asked before the click
    CHECK([Sheet().defaultButtonCell.title isEqualToString:@"Open Settings"]);   // the most convenient way is one key away
    CHECK(!Sheet().preventsApplicationTerminationWhenModal);
    CHECK([app.missingFolders isEqualToArray:app.guardedFolders]);
    [start performClick:nil];
    for (NSUInteger i = 1; i <= DemoFolders().count; i++) {
        UNTIL(asked.count == i);        // one at a time
        CHECK(Sheet() && !start.enabled);
        dispatch_semaphore_signal(answer);
    }
    UNTIL(Sheet() == nil && ended);
    CHECK([asked isEqualToArray:DemoFolders()] && [MGDirectory.allowedFolders isEqualToSet:[NSSet setWithArray:DemoFolders()]]);
    CHECK(![MGDirectory isGuarded:P(DemoFolders()[1], @"a")] && [[NSUserDefaults.standardUserDefaults dictionaryForKey:@"access"][@"answered"] count] == DemoFolders().count);

    MGDirectory.allowedFolders = NSSet.set;
    [app askForFolders:DemoFolders() now:NO read:^BOOL(NSString *path) { return ![path hasSuffix:@"Documents"]; } then:nil];
    UNTIL(Sheet() != nil);
    [ButtonNamed(Sheet().contentView, @"Allow Folders") performClick:nil];
    UNTIL(!ButtonNamed(Sheet().contentView, @"Allow Folders"));
    CHECK(MGDirectory.allowedFolders.count == DemoFolders().count - 1 && [MGDirectory isGuarded:DemoFolders()[1]]);
    Press(@"Close");
    UNTIL(Sheet() == nil);
    // To System Settings: the window stays, looks by itself whether the switch is on, and the folders one by one still work.
    MGDirectory.allowedFolders = NSSet.set;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    for (int way = 0; way < 2; way++) {
        __block _Atomic int looks = 0;
        [app askForFolders:DemoFolders() now:NO read:^BOOL(NSString *path) { return ![path isEqualToString:@"/"] || ++looks > (way ? 1000000 : 3); } then:nil];
        UNTIL(Sheet() != nil);
        [ButtonNamed(Sheet().contentView, @"Open Settings") performClick:nil];
        CHECK(ButtonNamed(Sheet().contentView, @"Open Again") && ButtonNamed(Sheet().contentView, @"Allow Folders") && [d boolForKey:@"accessAway"]);
        UNTIL(looks > 1);
        CHECK(Sheet() != nil && !MGDirectory.allowedFolders.count);
        if (way) [ButtonNamed(Sheet().contentView, @"Allow Folders") performClick:nil];
        UNTIL(Sheet() == nil);
        CHECK(![d boolForKey:@"accessAway"] && MGDirectory.allowedFolders.count == (way ? DemoFolders().count : 0));
        int before = looks;
        Wait(0.2);
        CHECK(looks <= before + 1);     // and does not look any more
    }

    // Closing works while macOS asks, and is the end of the questions.
    [asked removeAllObjects];
    [app askForFolders:DemoFolders() now:YES read:yes then:nil];
    UNTIL(asked.count == 1);
    Press(@"Close");
    UNTIL(Sheet() == nil);
    dispatch_semaphore_signal(answer);
    Wait(0.3);
    CHECK(asked.count == 1);

    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"access"];
    CHECK([app.missingFolders isEqualToArray:app.guardedFolders]);   // asked again by a build that macOS does not know
    // The same signature: only what is new is missing, and a refusal is an answer as well.
    [app askForFolders:app.guardedFolders now:NO read:^BOOL(NSString *path) { return YES; } then:nil];
    UNTIL(Sheet() != nil);
    Press(@"Not Now");
    UNTIL(Sheet() == nil);
    CHECK(!app.missingFolders.count);
    NSMutableDictionary *saved = [[d dictionaryForKey:@"access"] mutableCopy];
    saved[@"folders"] = @[DemoFolders()[0]];
    [d setObject:saved forKey:@"access"];
    MGDirectory.allowedFolders = NSSet.set;
    [app readAccess];
    CHECK([MGDirectory.allowedFolders isEqualToSet:[NSSet setWithObject:DemoFolders()[0]]]);
    NSMutableArray *fewer = [saved[@"answered"] mutableCopy];
    [fewer removeObject:DemoFolders()[1]];
    saved[@"answered"] = fewer;
    [d setObject:saved forKey:@"access"];
    CHECK([app.missingFolders isEqualToArray:@[DemoFolders()[1]]]);
    saved[@"identity"] = @"another certificate";
    [d setObject:saved forKey:@"access"];
    [app readAccess];
    CHECK(!MGDirectory.allowedFolders.count && app.missingFolders.count == app.guardedFolders.count);
    // A disk image is no reason to ask about disks. Once they are allowed it is as open as they are.
    [d removeObjectForKey:@"access"];
    [app askForFolders:@[@"/Volumes/MarGib Test"] now:YES read:^BOOL(NSString *path) { return YES; } then:nil];
    UNTIL([[d dictionaryForKey:@"access"][@"folders"] isEqualToArray:@[@"disks"]] && Sheet() == nil);
    [app readAccess];
    for (NSURL *disk in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:nil options:NSVolumeEnumerationSkipHiddenVolumes]) {
        if (![disk.path hasPrefix:@"/Volumes/"] || MGDiskKind(disk.path) == MGDiskNetwork) continue;
        CHECK([app.guardedFolders containsObject:disk.path] == (MGDiskKind(disk.path) != MGDiskImage) && ![MGDirectory isGuarded:disk.path]);
        if (MGDiskKind(disk.path) == MGDiskImage) fprintf(stderr, "a disk image was looked at\n");
    }
    [d removeObjectForKey:@"access"];
    MGDirectory.allowedFolders = before;
}

/// The small window that helps in System Settings never covers the list there while there is room elsewhere.
static void TestAccessGuide(void) {
    NSSize size = [MGAccessGuide guide].frame.size;
    CHECK(size.width > 300 && size.height > 90 && size.height < 240);
    NSRect screen = NSMakeRect(0, 60, 1512, 860);
    for (NSValue *v in @[@(NSMakeRect(400, 300, 720, 600)), @(NSMakeRect(20, 70, 720, 850)), @(NSMakeRect(780, 70, 720, 850)), @(NSMakeRect(1300, 400, 720, 500)), @(NSMakeRect(300, 60, 900, 860))]) {
        NSRect r = { [MGAccessGuide placeFor:size beside:v.rectValue on:screen], size };
        CHECK(NSContainsRect(screen, r));
        CHECK(!NSIntersectsRect(r, v.rectValue) || v.rectValue.size.width == 900);
    }
}

/// Icons are seen on every theme in every colour, and a command that is switched on shows it.
static void TestToolbar(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *before = MGTheme.current.name;
    NSMutableArray<MGToolButton *> *buttons = [NSMutableArray array];
    for (NSString *identifier in [app toolbarAllowedItemIdentifiers:app.window.toolbar]) {
        NSToolbarItem *item = [app toolbar:app.window.toolbar itemForItemIdentifier:identifier willBeInsertedIntoToolbar:NO];
        if ([item.view isKindOfClass:MGToolButton.class]) [buttons addObject:(MGToolButton *)item.view];
    }
    CHECK(buttons.count == 16);
    NSUInteger shown = 0;   // all of them are there without customizing
    for (NSString *identifier in [app toolbarDefaultItemIdentifiers:app.window.toolbar]) if ([identifier hasSuffix:@":"]) shown++;
    CHECK(shown == 16);
    __block double least = 99;
    for (NSString *name in MGTheme.names) {
        [MGTheme use:name];
        MGTheme *theme = MGTheme.current;
        for (NSString *look in theme.appearance ? @[@""] : @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua])
            [theme.appearance ?: [NSAppearance appearanceNamed:look] performAsCurrentDrawingAppearance:^{
                BOOL dark = [[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
                for (MGToolColor *choice in MGToolColors()) {
                    [d setObject:choice.name forKey:@"toolbarColor"];
                    for (MGToolButton *b in buttons) {
                        double contrast = Contrast(b.color ? MGVivid(b.color, dark) : theme.text, theme.background);
                        least = MIN(least, contrast);
                        if (contrast < 3) printf("%s, %s, %s: %.2f\n", name.UTF8String, choice.name.UTF8String, b.toolTip.UTF8String, contrast);
                        CHECK(contrast >= 3 && b.image && b.toolTip.length && b.accessibilityLabel.length);
                    }
                }
            }];
    }
    printf("least contrast of a toolbar icon %.1f\n", least);
    [d removeObjectForKey:@"toolbarColor"];
    [MGTheme use:before];
    [app rebuild];
    NSMenuItem *choice = [NSMenuItem new];
    choice.representedObject = @"each";
    [NSApp sendAction:@selector(useToolbarColor:) to:app from:choice];
    CHECK([[d stringForKey:@"toolbarColor"] isEqualToString:@"each"]);
    [d removeObjectForKey:@"toolbarColor"];
    [app rebuild];
    MGToolButton *hidden = nil;
    for (NSToolbarItem *i in app.window.toolbar.items) if ([i.itemIdentifier isEqualToString:@"toggleHidden:"]) hidden = (MGToolButton *)i.view;
    CHECK(hidden && !hidden.on);
    [hidden performClick:nil];
    CHECK(hidden.on && [d boolForKey:@"showHidden"]);
    [hidden performClick:nil];
    CHECK(!hidden.on);
}

static void PretendUpdate(MGUpdateState state);
static void TestDialogs(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *before = MGTheme.current.name;
    Send(@"settings:");
    UNTIL(Settings() != nil);
    CHECK(!Sheet() && !(Settings().styleMask & (NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)));
    MGThemePicker *picker = Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGThemePicker.class]; });
    CHECK([picker.selected isEqualToString:before] && picker.tiles.count == MGTheme.names.count);
    NSUInteger dracula = [MGTheme.names indexOfObject:@"Dracula"];
    // Only the chosen theme can have the focus, also right after opening. The arrows and a click take it along.
    BOOL (^oneStop)(void) = ^BOOL {
        BOOL keys = [Labelled(Settings().contentView, NSSwitch.class, @"Show hidden files") canBecomeKeyView];
        for (NSButton *b in picker.tiles) if (b.canBecomeKeyView != (b.state && keys) || [b.accessibilityValue boolValue] != (b.state != 0)) return NO;
        return YES;
    };
    CHECK(oneStop());
    NSResponder *first = Settings().firstResponder;
    CHECK(![picker.tiles containsObject:(NSButton *)first] || ((NSButton *)first).state);
    [picker.tiles[dracula] performClick:nil];
    CHECK([MGTheme.current.name isEqualToString:@"Dracula"] && Settings() != nil && oneStop());
    if ([Settings() makeFirstResponder:picker.tiles[dracula]] && Settings().firstResponder == picker.tiles[dracula]) {
        void (^press)(unichar) = ^(unichar key) {
            NSString *s = [NSString stringWithCharacters:&key length:1];
            [Settings().firstResponder keyDown:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:Settings().windowNumber
                                                                 context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
        };
        press(NSLeftArrowFunctionKey);
        CHECK(Settings().firstResponder == picker.tiles[dracula - 1] && [MGTheme.current.name isEqualToString:MGTheme.names[dracula - 1]] && oneStop());
        press(NSRightArrowFunctionKey);
        CHECK(Settings().firstResponder == picker.tiles[dracula] && [MGTheme.current.name isEqualToString:@"Dracula"]);
        [picker.tiles[0] performClick:nil];
        press(NSLeftArrowFunctionKey);   // nothing before the first one
        CHECK(Settings().firstResponder == picker.tiles[0] && [picker.selected isEqualToString:MGTheme.names[0]]);
        press(NSDownArrowFunctionKey);   // the first dark one is under the first light one
        CHECK([picker.selected isEqualToString:@"Dark"] && oneStop());
        press(NSUpArrowFunctionKey);
        CHECK([picker.selected isEqualToString:@"System"]);
        NSArray<NSStackView *> *rows = (NSArray<NSStackView *> *)picker.arrangedSubviews;
        CHECK(rows.count == 2 && rows[0].arrangedSubviews.count == 8 && rows[1].arrangedSubviews.count == 8);
        [picker.tiles[dracula] performClick:nil];
    }
    Shot(@"settings-live");
    [picker.tiles[[MGTheme.names indexOfObject:before]] performClick:nil];
    CHECK([MGTheme.current.name isEqualToString:before]);
    // The row of keys says what to press on this keyboard, also after a change in System Settings.
    NSString *fnState = @"com.apple.keyboard.fnState";
    for (NSNumber *plain in @[@YES, @NO]) {
        [d setBool:plain.boolValue forKey:fnState];
        [app applicationDidBecomeActive:[NSNotification notificationWithName:@"test" object:nil]];
        NSButton *key = Find(app.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGKeyButton.class] && [v.accessibilityLabel isEqualToString:@"Delete"]; });
        CHECK([key.title hasPrefix:plain.boolValue ? @"F8" : @"fn F8"] && [key.toolTip isEqualToString:plain.boolValue ? @"Delete (F8)" : @"Delete (fn F8)"]);
    }
    [d removeObjectForKey:fnState];
    NSSwitch *hidden = Labelled(Settings().contentView, NSSwitch.class, @"Show hidden files");
    CHECK(hidden && !hidden.state);
    [hidden performClick:nil];
    CHECK([d boolForKey:@"showHidden"]);
    UNTIL(Shows(app.left, @".hidden"));
    [hidden performClick:nil];
    UNTIL(![d boolForKey:@"showHidden"] && !Shows(app.left, @".hidden"));
    NSPopUpButton *language = Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSPopUpButton.class] && [((NSPopUpButton *)v).itemTitles containsObject:@"Polski"]; });
    [language selectItemWithTitle:@"Polski"];
    [language sendAction:language.action to:language.target];
    UNTIL([Settings().title isEqualToString:@"Ustawienia MarGib Files"]);
    MGLanguage.current = @"en";
    [app rebuild];
    Send(@"settings:");
    CloseSettings();   // this one is Polish still
    Send(@"settings:");
    // Where new versions are looked for. Without any place the window says so, there and in the answer to the command.
    NSButton *(^box)(NSString *) = ^NSButton *(NSString *title) { return Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:title]; }); };
    NSTextField *nowhere = Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue hasPrefix:@"No place is selected"]; });
    CHECK(box(@"Author’s server").state && !box(@"GitHub").state && nowhere && nowhere.hidden);
    CGFloat high = Settings().frame.size.height;
    [app performSelector:@selector(followUpdates)];
    PretendUpdate(MGUpdateAvailable);
    [box(@"Author’s server") performClick:nil];
    CHECK(!nowhere.hidden && ![d boolForKey:@"updateFromServer"] && (Settings().frame.size.height > high || Settings().contentView != nowhere.superview) && [[app valueForKey:@"updateBar"] isHidden]);
    [Settings() layoutIfNeeded];
    CheckFits(Settings().contentView, @"settings without places");
    ShotOf(Settings(), @"settings-no-places");
    CloseSettings();
    Send(@"checkForUpdates:");
    UNTIL(Sheet() != nil);
    CHECK(Says(Sheet(), @"No place is selected") && !Says(Sheet(), @"internet connection"));
    Press(@"OK");
    UNTIL(!Sheet());
    Send(@"settings:");
    // An own place: here a folder. The field waits for its box, takes only what can be used, and Check asks only there.
    NSTextField *place = Labelled(Settings().contentView, NSTextField.class, @"Own server");
    NSButton *look = box(@"Check");
    NSTextField *(^note)(NSString *) = ^NSTextField *(NSString *start) { return Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && !v.hidden && [((NSTextField *)v).stringValue hasPrefix:start]; }); };
    nowhere = Find(Settings().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue hasPrefix:@"No place is selected"]; });
    CHECK(place && look && !place.enabled && !look.enabled && nowhere && !nowhere.hidden);
    [box(@"Own server") performClick:nil];
    CHECK(place.enabled && look.enabled && place.currentEditor && [d boolForKey:@"updateFromOwnServer"] && nowhere.hidden);
    for (NSString *bad in @[@"http://example.org", @"https://ola:secret@example.org", @"nas"]) {
        place.stringValue = bad;
        [look performClick:nil];
        CHECK(note(@"Enter an address that begins with https://") && ![d stringForKey:@"updateOwnServer"].length);
    }
    NSString *mirror = P(NSTemporaryDirectory(), [@"margib mirror " stringByAppendingString:NSUUID.UUID.UUIDString]);
    [NSFileManager.defaultManager createDirectoryAtPath:mirror withIntermediateDirectories:YES attributes:nil error:nil];
    place.stringValue = [mirror stringByAppendingString:@"/"];
    [look performClick:nil];
    CHECK([place.stringValue isEqualToString:mirror] && [[d stringForKey:@"updateOwnServer"] isEqualToString:mirror]);
    UNTIL(note(@"No list of versions can be read at this address."));
    void (^list)(NSString *) = ^(NSString *text) { [text writeToFile:P(mirror, @"releases.json") atomically:YES encoding:NSUTF8StringEncoding error:nil]; };
    list(@"[]");
    [look performClick:nil];
    UNTIL(note(@"There is no version for this system at this address."));
    list(@"[{\"tag_name\":\"v1.5.0\",\"assets\":[{\"name\":\"MarGibFiles-macOS.dmg\"},{\"name\":\"MarGibFiles-macOS.dmg.sig\"}]}]");
    [look performClick:nil];
    UNTIL(note(@"Newest version there: 1.5"));
    [Settings() layoutIfNeeded];
    CheckFits(Settings().contentView, @"settings with an own place");
    ShotOf(Settings(), @"settings-own-place");
    // Typed and not finished with Return: closing the window counts.
    [Settings() makeFirstResponder:place];
    place.currentEditor.string = @"https://files.example.org/margib/";
    [[NSNotificationCenter defaultCenter] postNotificationName:NSTextDidChangeNotification object:place.currentEditor];
    CloseSettings();
    CHECK([[d stringForKey:@"updateOwnServer"] isEqualToString:@"https://files.example.org/margib"]);
    for (NSString *key in @[@"updateFromServer", @"updateFromGitHub", @"updateFromOwnServer", @"updateOwnServer"]) [d removeObjectForKey:key];
    [NSFileManager.defaultManager removeItemAtPath:mirror error:nil];

    // The View menu says what each command will do now.
    NSString *(^titleOf)(NSString *) = ^NSString *(NSString *action) {
        for (NSMenuItem *item in Commands(NSApp.mainMenu)) if (item.action == NSSelectorFromString(action)) { [app validateMenuItem:item]; return item.title; }
        return nil;
    };
    CHECK([titleOf(@"toggleSidebar:") isEqualToString:@"Hide Sidebar"] && [titleOf(@"togglePreview:") isEqualToString:@"Show Preview"]);
    CHECK([titleOf(@"switchToolbar:") isEqualToString:@"Hide Toolbar"] && [titleOf(@"switchFullScreen:") isEqualToString:@"Enter Full Screen"]);
    CHECK([titleOf(@"toggleKeyBar:") isEqualToString:@"Hide Function Keys"]);
    Send(@"toggleKeyBar:");
    CHECK(!app.showsKeyBar && [titleOf(@"toggleKeyBar:") isEqualToString:@"Show Function Keys"]);
    [app.window layoutIfNeeded];
    CheckFits(app.window.contentView, @"without function keys");
    Shot(@"no-key-bar");
    Send(@"toggleKeyBar:");
    CHECK(app.showsKeyBar);
    // Every button of the toolbar is in the menus as well.
    for (NSToolbarItem *item in app.window.toolbar.items) if (item.target == app) CHECK(titleOf(NSStringFromSelector(item.action)));
    CHECK([app.window.title isEqualToString:[NSFileManager.defaultManager displayNameAtPath:app.active.path]]);

    Send(@"shortcuts:");
    UNTIL(Sheet() != nil);
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    NSUInteger all = grid.rows.count;
    Type(0, @"undo");
    CHECK(grid.rows.count && grid.rows.count < all);
    Type(0, @"qqqq");
    CHECK(!grid.rows.count);
    Press(@"Close");
    UNTIL(Sheet() == nil);

    NSString *empty = P(left, @"nothing here");
    [NSFileManager.defaultManager createDirectoryAtPath:empty withIntermediateDirectories:YES attributes:nil error:nil];
    NSView *(^hint)(void) = ^NSView * { return Find(app.left, ^BOOL(NSView *v) { return [v isKindOfClass:MGHint.class]; }); };
    CHECK(hint().hidden);
    [app.left go:empty];
    UNTIL([app.left.path isEqualToString:empty] && !hint().hidden);
    CHECK(app.showsSidebar);
    Shot(@"empty-folder");
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left] && hint().hidden);
    [NSFileManager.defaultManager removeItemAtPath:empty error:nil];
    UNTIL(!Shows(app.left, @"nothing here"));
}

static void TestArrivals(void) {
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left] && app.left.items.count > 1 && ![[app.left valueForKey:@"loading"] boolValue]);
    [@"new" writeToFile:P(left, @"arrived.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    UNTIL(Shows(app.left, @"arrived.txt"));
    NSDictionary *arrived = [app.left valueForKey:@"arrived"];
    CHECK(arrived.count == 1 && arrived[P(left, @"arrived.txt")]);
    [NSFileManager.defaultManager removeItemAtPath:P(left, @"arrived.txt") error:nil];
    UNTIL(!Shows(app.left, @"arrived.txt"));
}

@interface MGEditor (Tests)
- (void)showBar:(BOOL)replace;
- (void)search:(BOOL)jump;
- (void)replaceOne;
- (void)replaceAll;
- (void)tidy:(NSMenuItem *)item;
- (void)edit:(id)sender;
- (void)note:(NSString *)text bad:(BOOL)bad;
- (NSMenu *)lookMenu;
- (NSMenu *)tidyMenu;
- (NSMenu *)encodingMenu;
@end

static void WindowKey(NSWindow *w, unichar key, NSEventModifierFlags flags) {
    NSString *s = [NSString stringWithCharacters:&key length:1];
    [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:w.windowNumber context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
    Wait(0.01);   // one step for Undo
}

static MGCode *CodeIn(NSWindow *w) { return Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGCode.class]; }); }
static NSWindow *TextWindow(NSString *path, BOOL editing) {
    [MGEditor open:path editing:editing failed:nil];
    __block NSWindow *w;
    UNTIL((w = WindowTitled(path.lastPathComponent)) != nil);
    return w;
}
/// Answers the question of a window with its last button.
static void Refuse(NSWindow *w) {
    UNTIL(w.attachedSheet != nil);
    [w endSheet:w.attachedSheet returnCode:NSAlertSecondButtonReturn];
    UNTIL(!w.attachedSheet);
}
static void Drop(NSWindow *w) { w.documentEdited = NO; [w close]; UNTIL(!w.visible); }

static void TestEditor(void) {
    const NSEventModifierFlags cmd = NSEventModifierFlagCommand, shift = NSEventModifierFlagShift, option = NSEventModifierFlagOption;
    // Space reads, F4 writes, in the same window.
    Select(app.left, @[@"zażółć.txt"]);
    Send(@"quickLook:");
    __block NSWindow *w;
    UNTIL((w = WindowTitled(app.left.cursor->name)) != nil);
    CHECK(!CodeIn(w).editable && !QLPreviewPanel.sharedPreviewPanelExists);
    WindowKey(w, 'x', 0);
    CHECK([CodeIn(w).text hasPrefix:@"zażółć"]);
    Send(@"edit:");
    CHECK(WindowTitled(app.left.cursor->name) == w && CodeIn(w).editable);
    NSTextView *text = CodeIn(w).view;
    [text insertText:@"Ala: " replacementRange:NSMakeRange(0, 0)];
    CHECK(w.documentEdited);
    [w.windowController performSelector:@selector(saveDocument:) withObject:nil];
    CHECK(!w.documentEdited && [[NSString stringWithContentsOfFile:P(left, @"zażółć.txt") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"Ala: zażółć gęślą jaźń\n"]);
    [w performClose:nil];
    UNTIL(!w.visible);
    Send(@"view:");
    UNTIL((w = WindowTitled(app.left.cursor->name)) != nil);
    WindowKey(w, ' ', 0);
    UNTIL(!w.visible);

    NSString *folder = P(home, @"texts");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *before = @"def f(x):\n    return x\n\nprint(f(1))\nprint(f(2))\nprint(f(3))\n", *file = P(folder, @"a.py");
    [before writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:nil];
    w = TextWindow(file, NO);
    MGEditor *e = w.windowController;
    MGCode *c = CodeIn(w);
    text = c.view;
    WindowKey(w, NSF4FunctionKey, 0);
    WindowKey(w, 'x', 0);
    CHECK([c.text hasPrefix:@"xdef"] && w.documentEdited);
    [text.undoManager undo];
    CHECK([c.text isEqualToString:before] && !w.documentEdited);

    // Find and replace.
    NSUInteger (^found)(void) = ^{ return [(MGRanges *)[e valueForKey:@"found"] count]; };
    void (^find)(NSString *, NSString *) = ^(NSString *what, NSString *with) { [[e valueForKey:@"what"] setStringValue:what]; [[e valueForKey:@"with"] setStringValue:with]; [e search:YES]; };
    WindowKey(w, 'f', cmd | option);
    find(@"print", @"show");
    CHECK(found() == 3);
    [e replaceOne];
    CHECK([c.text containsString:@"show(f(1))\nprint(f(2))"] && found() == 2);
    [text.undoManager undo]; Wait(0.01);
    CHECK([c.text isEqualToString:before] && found() == 3);
    [e replaceAll];
    CHECK(![c.text containsString:@"print"] && [c.text containsString:@"show(f(3))"] && !found());
    [text.undoManager undo]; Wait(0.01);
    CHECK([c.text isEqualToString:before]);
    [[e valueForKey:@"pattern"] setState:NSControlStateValueOn];
    find(@"f\\((\\d)\\)", @"g[$1]");
    [e replaceAll]; Wait(0.01);
    CHECK([c.text containsString:@"print(g[3])"]);
    [text.undoManager undo]; Wait(0.01);
    find(@"(", @"");
    CHECK(!found() && [[[e valueForKey:@"count"] stringValue] isEqualToString:L(@"Not a valid pattern")]);
    WindowKey(w, 27, 0);
    CHECK([[e valueForKey:@"bar"] isHidden] && w.visible && w.firstResponder == text);

    // Whole lines.
    text.selectedRange = NSMakeRange(0, 0);
    WindowKey(w, 'd', cmd);
    CHECK([c.text hasPrefix:@"def f(x):\ndef f(x):\n"]);
    WindowKey(w, 'k', cmd | shift);
    CHECK([c.text isEqualToString:before]);
    text.selectedRange = NSMakeRange(0, 0);
    WindowKey(w, '/', cmd);
    CHECK([c.text hasPrefix:@"# def f"]);
    WindowKey(w, '/', cmd);
    WindowKey(w, NSDownArrowFunctionKey, option);
    CHECK([c.text hasPrefix:@"    return x\ndef f"]);
    WindowKey(w, NSUpArrowFunctionKey, option);
    CHECK([c.text isEqualToString:before]);
    text.selectedRange = NSMakeRange(9, 0);
    [text insertNewline:nil];
    CHECK([c.text hasPrefix:@"def f(x):\n    \n"]);
    Drop(w);

    // Encoding and line ends stay as they were. A character that does not fit is never lost.
    file = P(folder, @"windows.txt");
    [[@"zażółć\r\ngęślą\r\n" dataUsingEncoding:NSWindowsCP1250StringEncoding] writeToFile:file atomically:NO];
    w = TextWindow(file, YES);
    c = CodeIn(w);
    CHECK([c.text isEqualToString:@"zażółć\ngęślą\n"]);
    [c.view insertText:@"ą" replacementRange:NSMakeRange(0, 0)];
    WindowKey(w, 's', cmd);
    NSData *saved = [@"ązażółć\r\ngęślą\r\n" dataUsingEncoding:NSWindowsCP1250StringEncoding];
    CHECK([[NSData dataWithContentsOfFile:file] isEqualToData:saved]);
    [c.view insertText:@"→" replacementRange:NSMakeRange(0, 0)];
    WindowKey(w, 's', cmd);
    Refuse(w);
    CHECK(w.documentEdited && [[NSData dataWithContentsOfFile:file] isEqualToData:saved]);
    Drop(w);
    file = P(folder, @"mixed.txt");
    [@"one\r\ntwo\nthree\r\n" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:nil];
    w = TextWindow(file, YES);
    [CodeIn(w).view insertText:@"0" replacementRange:NSMakeRange(0, 0)];
    WindowKey(w, 's', cmd);
    Refuse(w);
    CHECK([[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] hasPrefix:@"one\r\ntwo\n"]);
    Drop(w);

    // Another program changed the file: asked before saving over it, read again when nothing is lost.
    file = P(folder, @"both.txt");
    [@"mine\n" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:nil];
    w = TextWindow(file, YES);
    [@"theirs\n" writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:60] } ofItemAtPath:file error:nil];
    [CodeIn(w).view insertText:@"0" replacementRange:NSMakeRange(0, 0)];
    WindowKey(w, 's', cmd);
    UNTIL(w.attachedSheet != nil);
    if (w.attachedSheet) WindowKey(w.attachedSheet, '\r', 0);   // Return never writes over the work of others
    CHECK(w.attachedSheet && !w.attachedSheet.defaultButtonCell);
    Refuse(w);
    CHECK([[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"theirs\n"]);
    [CodeIn(w).view.undoManager undo];
    CHECK(!w.documentEdited);
    [(id<NSWindowDelegate>)w.windowController windowDidBecomeKey:[NSNotification notificationWithName:NSWindowDidBecomeKeyNotification object:w]];
    CHECK([CodeIn(w).text isEqualToString:@"theirs\n"]);

    // Tidying, and the place of a fault in JSON.
    c = CodeIn(w);
    NSMenuItem *json = [NSMenuItem new];
    json.tag = 11; json.title = L(@"Format JSON");
    [c change:NSMakeRange(0, c.text.length) to:@"{\"a\":[1,2]}" select:NSMakeRange(0, 0) name:@""];
    [(MGEditor *)w.windowController tidy:json];
    CHECK([c.text containsString:@"\n"] && [c.text containsString:@"\"a\": ["]);
    [c change:NSMakeRange(0, c.text.length) to:@"{\"a\": 1,\n \"b\": }" select:NSMakeRange(0, 0) name:@""];
    [(MGEditor *)w.windowController tidy:json];
    NSString *fault = [NSString stringWithFormat:L(@"This is not correct JSON: line %lu, column %lu."), 2ul, 7ul];
    CHECK([[[w.windowController valueForKey:@"note"] stringValue] isEqualToString:fault]);
    Drop(w);

    // Only one window for reading; what is no text stays with Quick Look.
    NSWindow *first = TextWindow(P(folder, @"a.py"), NO), *second = TextWindow(P(folder, @"mixed.txt"), NO);
    CHECK(!first.visible && second.visible);
    Drop(second);
    [[NSMutableData dataWithLength:5000] writeToFile:P(folder, @"zeros.txt") atomically:NO];
    CHECK(![MGTextFile isText:P(folder, @"zeros.txt")] && [MGTextFile isText:P(folder, @"a.py")]);
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

/// Two seconds of a very quiet tone.
static void WriteTone(NSString *path) {
    enum { Rate = 44100, Count = Rate * 2 };
    struct { char riff[4]; uint32_t size; char wave[8]; uint32_t length; uint16_t format, channels; uint32_t rate, bytes; uint16_t block, bits; char data[4]; uint32_t count; } header =
        { {'R','I','F','F'}, 36 + Count * 2, {'W','A','V','E','f','m','t',' '}, 16, 1, 1, Rate, Rate * 2, 2, 16, {'d','a','t','a'}, Count * 2 };
    NSMutableData *d = [NSMutableData dataWithBytes:&header length:44];
    for (int i = 0; i < Count; i++) { int16_t v = (int16_t)(60 * sin(i * 2 * M_PI * 440 / Rate)); [d appendBytes:&v length:2]; }
    [d writeToFile:path atomically:NO];
}

/// A film of plain pictures whose brightness grows with time, one per second, with few complete ones, like films from the net.
static void MakeFilm(NSString *path, int seconds) {
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:path] fileType:AVFileTypeMPEG4 error:nil];
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{ AVVideoCodecKey: AVVideoCodecTypeH264, AVVideoWidthKey: @320, AVVideoHeightKey: @180,
        AVVideoCompressionPropertiesKey: @{ AVVideoMaxKeyFrameIntervalKey: @60, AVVideoAverageBitRateKey: @100000 } }];
    in.expectsMediaDataInRealTime = NO;
    AVAssetWriterInputPixelBufferAdaptor *a = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:in sourcePixelBufferAttributes:
        @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey: @320, (id)kCVPixelBufferHeightKey: @180 }];
    [w addInput:in];
    [w startWriting];
    [w startSessionAtSourceTime:kCMTimeZero];
    for (int i = 0; i < seconds; i++) {
        while (!in.readyForMoreMediaData) usleep(500);
        CVPixelBufferRef b = NULL;
        CVPixelBufferPoolRef pool = CVPixelBufferPoolRetain(a.pixelBufferPool);   // the writer may change it from its own thread
        CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &b);
        CVPixelBufferPoolRelease(pool);
        CVPixelBufferLockBaseAddress(b, 0);
        memset(CVPixelBufferGetBaseAddress(b), 20 + i * 200 / seconds, CVPixelBufferGetBytesPerRow(b) * 180);
        CVPixelBufferUnlockBaseAddress(b, 0);
        [a appendPixelBuffer:b withPresentationTime:CMTimeMake(i, 1)];
        CVPixelBufferRelease(b);
    }
    [in markAsFinished];
    __block BOOL done = NO;
    [w endSessionAtSourceTime:CMTimeMake(seconds, 1)];
    [w finishWritingWithCompletionHandler:^{ done = YES; }];
    UNTIL(done);
}

/// The file is looked for in the background before the player has it.
static MGPlayer *PlayerOf(NSWindow *w) {
    MGLook *look = w.windowController;
    for (int i = 0; i < 100 && !look.player; i++) Wait(0.05);
    return look.player;
}
static void PlayerKey(MGPlayer *p, unichar c, NSEventModifierFlags flags) {
    NSString *s = [NSString stringWithCharacters:&c length:1];
    [p performSelector:@selector(handleKey:) withObject:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:flags timestamp:0 windowNumber:0 context:nil characters:s charactersIgnoringModifiers:s isARepeat:NO keyCode:0]];
}

/// An element of Matroska. Its number has its length in its first byte already.
static NSData *Ebml(uint32_t ident, NSData *body) {
    NSMutableData *d = [NSMutableData data];
    for (int s = 24; s >= 0; s -= 8) if (ident >> s) { uint8_t b = (uint8_t)(ident >> s); [d appendBytes:&b length:1]; }
    uint64_t size = CFSwapInt64HostToBig(body.length | 1ULL << 56);
    [d appendBytes:&size length:8];
    [d appendData:body];
    return d;
}
static NSData *EbmlInt(uint32_t ident, uint64_t v) { v = CFSwapInt64HostToBig(v); return Ebml(ident, [NSData dataWithBytes:&v length:8]); }
static NSData *EbmlText(uint32_t ident, NSString *s) { return Ebml(ident, [s dataUsingEncoding:NSUTF8StringEncoding]); }
static NSData *Joined(NSArray<NSData *> *parts) { NSMutableData *d = [NSMutableData data]; for (NSData *p in parts) [d appendData:p]; return d; }
static NSData *Block(int track, int time, BOOL key, NSData *body) {
    const uint8_t head[] = { 0x80 | track, (uint8_t)(time >> 8), (uint8_t)time, key ? 0x80 : 0 };
    return Joined(@[[NSData dataWithBytes:head length:4], body]);
}

/// The pictures of an MP4 as MKV, with subtitles and a sound that nobody can play when `sound` says so.
static void MakeMatroska(NSString *mp4, NSString *mkv, NSString *sound) {
    AVURLAsset *asset = [AVURLAsset assetWithURL:[NSURL fileURLWithPath:mp4]];
    __block AVAssetTrack *track;
    [asset loadTracksWithMediaType:AVMediaTypeVideo completionHandler:^(NSArray<AVAssetTrack *> *t, NSError *e) { dispatch_async(dispatch_get_main_queue(), ^{ track = t.firstObject; }); }];
    UNTIL(track != nil);
    NSDictionary *atoms = CMFormatDescriptionGetExtension((__bridge CMFormatDescriptionRef)track.formatDescriptions.firstObject, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
    NSMutableArray *tracks = [NSMutableArray arrayWithObjects:
        Ebml(0xAE, Joined(@[EbmlInt(0xD7, 1), EbmlInt(0x83, 1), EbmlText(0x86, @"V_MPEG4/ISO/AVC"), Ebml(0x63A2, atoms[@"avcC"]), Ebml(0xE0, Joined(@[EbmlInt(0xB0, 320), EbmlInt(0xBA, 180)]))])),
        Ebml(0xAE, Joined(@[EbmlInt(0xD7, 2), EbmlInt(0x83, 17), EbmlText(0x86, @"S_TEXT/UTF8"), EbmlText(0x22B59C, @"ger"), EbmlText(0x536E, @"Voll")])), nil];
    if (sound) [tracks addObject:Ebml(0xAE, Joined(@[EbmlInt(0xD7, 3), EbmlInt(0x83, 2), EbmlText(0x86, sound)]))];
    NSMutableData *segment = [Joined(@[Ebml(0x1549A966, EbmlInt(0x2AD7B1, 1000000)), Ebml(0x1654AE6B, Joined(tracks))]) mutableCopy];
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:nil];
    [reader addOutput:out];
    [reader startReading];
    NSMutableData *cluster = nil;
    int start = 0, n = 0, early = 0;
    CMSampleBufferRef s;
    while ((s = [out copyNextSampleBuffer])) {
        CMBlockBufferRef b = CMSampleBufferGetDataBuffer(s);
        if (b) {
            NSMutableData *d = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(b)];
            CMBlockBufferCopyDataBytes(b, 0, d.length, d.mutableBytes);
            int time = (int)(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(s)) * 1000) - early;
            if (!n) { early = time; time = 0; }   // the times of an MP4 may begin later than the film
            CFArrayRef notes = CMSampleBufferGetSampleAttachmentsArray(s, NO);
            BOOL key = !notes || !CFDictionaryContainsKey(CFArrayGetValueAtIndex(notes, 0), kCMSampleAttachmentKey_NotSync);
            if (n++ % 5 == 0) {
                if (cluster) [segment appendData:Ebml(0x1F43B675, cluster)];
                start = time;
                cluster = [EbmlInt(0xE7, (uint64_t)time) mutableCopy];
                if (n == 11) [cluster appendData:Ebml(0xA0, Joined(@[Ebml(0xA1, Block(2, 0, YES, [@"Schöne <i>Grüße</i>" dataUsingEncoding:NSUTF8StringEncoding])), EbmlInt(0x9B, 3000)]))];
                if (sound) [cluster appendData:Ebml(0xA3, Block(3, 0, YES, [@"sound" dataUsingEncoding:NSUTF8StringEncoding]))];
            }
            [cluster appendData:Ebml(0xA3, Block(1, time - start, key, d))];
        }
        CFRelease(s);
    }
    [segment appendData:Ebml(0x1F43B675, cluster)];
    [Joined(@[Ebml(0x1A45DFA3, EbmlText(0x4282, @"matroska")), Ebml(0x18538067, segment)]) writeToFile:mkv atomically:YES];
}

/// How bright the film is at a time, 0 to 255; MakeFilm makes it brighter from second to second.
static double Brightness(NSURL *film, double at) {
    AVAssetImageGenerator *g = [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset assetWithURL:film]];
    g.requestedTimeToleranceBefore = g.requestedTimeToleranceAfter = kCMTimeZero;
    __block double value = -1;
    __block BOOL done = NO;
    [g generateCGImageAsynchronouslyForTime:CMTimeMakeWithSeconds(at, 600) completionHandler:^(CGImageRef image, CMTime actual, NSError *e) {
        if (image) value = [[[NSBitmapImageRep alloc] initWithCGImage:image] colorAtX:100 y:90].greenComponent * 255;
        dispatch_async(dispatch_get_main_queue(), ^{ done = YES; });
    }];
    UNTIL(done);
    return value;
}

static void TestMatroska(void) {
    NSString *folder = P(left, @"film"), *mp4 = P(folder, @"Short.mp4"), *mkv = P(folder, @"Short.mkv"), *deaf = P(folder, @"Deaf.mkv");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    MakeFilm(mp4, 60);
    MakeMatroska(mp4, mkv, nil);
    MakeMatroska(mp4, deaf, @"A_DTS");
    NSError *error = nil;
    NSURL *small;
    @autoreleasepool {
        MGMovie *film = [MGMovie open:mkv progress:nil cancelled:nil error:&error];
        CHECK(film && !error && film.texts.count == 1);
        small = film.url;
        CHECK([[NSFileManager.defaultManager attributesOfItemAtPath:small.path error:nil] fileSize] < 8000);   // where things are, not what they are
        for (NSNumber *at in @[@0.5, @7.5, @31.5, @58.5]) CHECK(fabs(Brightness(film.url, at.doubleValue) - Brightness([NSURL fileURLWithPath:mp4], at.doubleValue)) < 2);
        CHECK(Brightness(film.url, 58.5) > Brightness(film.url, 7.5) + 100);
        film = nil;
    }
    UNTIL(!Exists(small.path));
    CHECK(![MGMovie open:deaf progress:nil cancelled:nil error:&error] && [error.localizedDescription containsString:@"DTS"]);
    CHECK(![MGMovie open:mkv progress:nil cancelled:^BOOL { return YES; } error:&error] && error.code == NSUserCancelledError);
    CHECK(![MGMovie open:mp4 progress:nil cancelled:nil error:&error]);
    // Broken files are refused or played in part, but never do harm.
    NSData *whole = [NSData dataWithContentsOfFile:mkv];
    NSString *broken = P(folder, @"Broken.mkv");
    srandom(7);
    for (int i = 0; i < 60; i++) @autoreleasepool {
        NSMutableData *d = [whole mutableCopy];
        if (i % 2) d.length = (NSUInteger)random() % d.length;
        else for (int k = 0; k < 20; k++) ((uint8_t *)d.mutableBytes)[(NSUInteger)random() % (i % 4 ? 700 : d.length)] = (uint8_t)random();
        [d writeToFile:broken atomically:NO];
        MGMovie *some = [MGMovie open:broken progress:nil cancelled:nil error:&error];
        CHECK(some || error);
    }
    [NSFileManager.defaultManager removeItemAtPath:broken error:nil];

    // In the window: its own subtitles are in the menu, and those in the language of the user are shown at once.
    NSString *language = MGLanguage.current;
    MGLanguage.current = @"de";
    [MGLook open:mkv];
    __block NSWindow *w;
    UNTIL((w = WindowTitled(@"Short.mkv")) != nil);
    MGPlayer *p = PlayerOf(w);
    UNTIL([[p valueForKey:@"ready"] boolValue] && [p valueForKey:@"inside"]);
    [p seekTo:11 exact:YES];
    UNTIL([[[p valueForKey:@"subtitle"] stringValue] isEqualToString:@"Schöne Grüße"]);
    Wait(0.3);
    ShotOf(w, @"film inside mkv");
    CHECK([[[p performSelector:@selector(captionsMenu)] itemAtIndex:1].title containsString:@"Voll"] && [[p performSelector:@selector(captionsMenu)] itemAtIndex:1].state == NSControlStateValueOn);
    [w performClose:nil];
    UNTIL(!w.visible);
    MGLanguage.current = language;
    [MGLook open:deaf];
    UNTIL((w = WindowTitled(@"Deaf.mkv")) != nil && [w.windowController valueForKey:@"message"]);
    Wait(0.3);
    [w makeKeyAndOrderFront:nil];
    ShotOf(w, @"film cannot play");
    CheckFits(w.contentView, @"film that cannot be played");
    [w performClose:nil];
    UNTIL(!w.visible);
}

static void TestFilm(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d removeObjectForKey:@"played"];
    NSString *folder = P(left, @"film"), *film = P(folder, @"Film.mp4");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    MakeFilm(film, 600);
    [@"1\n00:01:40,000 --> 00:01:50,000\nZażółć gęślą jaźń\n" writeToFile:P(folder, @"Film.pl.srt") atomically:YES encoding:NSWindowsCP1250StringEncoding error:nil];
    [MGLook open:film];
    __block NSWindow *w;
    UNTIL((w = WindowTitled(@"Film.mp4")) != nil);
    __block MGPlayer *p = PlayerOf(w);
    double (^at)(void) = ^{ return [[p valueForKey:@"position"] doubleValue]; };
    AVPlayer *player;
    UNTIL([[p valueForKey:@"ready"] boolValue]);
    player = [p valueForKey:@"player"];
    CHECK(player.rate > 0);
    [MGLook open:film];                                   // no second window
    NSUInteger open = 0;
    for (NSWindow *x in NSApp.windows) open += x.visible && [x.title isEqualToString:@"Film.mp4"];
    CHECK(open == 1);
    PlayerKey(p, ' ', 0);
    CHECK(player.rate == 0);

    // The knob, the keys and many jumps at once all end in the exact place.
    NSSlider *seek = [p valueForKey:@"seek"];
    seek.doubleValue = 0.5;
    [seek sendAction:seek.action to:seek.target];
    UNTIL(fabs(CMTimeGetSeconds(player.currentTime) - 300) < 0.1 && ![[p valueForKey:@"seeking"] boolValue]);
    PlayerKey(p, NSRightArrowFunctionKey, 0); PlayerKey(p, NSRightArrowFunctionKey, NSEventModifierFlagShift); PlayerKey(p, NSLeftArrowFunctionKey, 0);
    UNTIL(fabs(CMTimeGetSeconds(player.currentTime) - 360) < 0.1);
    for (int i = 0; i < 200; i++) { seek.doubleValue = i / 200.0; [seek sendAction:seek.action to:seek.target]; }
    PlayerKey(p, '7', 0);
    UNTIL(fabs(CMTimeGetSeconds(player.currentTime) - 420) < 0.1 && ![[p valueForKey:@"seeking"] boolValue]);
    PlayerKey(p, NSEndFunctionKey, 0);
    CHECK(fabs(at() - 595) < 0.1);
    PlayerKey(p, NSRightArrowFunctionKey, 0);                     // never past the end
    CHECK(at() < 600);
    PlayerKey(p, NSHomeFunctionKey, 0);
    CHECK(at() == 0);

    // Subtitles come from the folder, in the encoding of old Windows files, and can be moved.
    UNTIL([[p valueForKey:@"cues"] count] == 1);
    NSTextField *text = [p valueForKey:@"subtitle"];
    [p seekTo:105 exact:YES];
    CHECK([text.stringValue isEqualToString:@"Zażółć gęślą jaźń"]);
    [p seekTo:111 exact:YES];
    CHECK(!text.stringValue.length);
    PlayerKey(p, 'h', 0); PlayerKey(p, 'h', 0); PlayerKey(p, 'h', 0);         // 1.5 s later
    [p seekTo:111 exact:YES];
    CHECK(text.stringValue.length > 0);
    NSMenu *menu = [p valueForKey:@"captionsMenu"];
    CHECK([menu itemWithTitle:@"Film.pl.srt"].state == NSControlStateValueOn && [menu itemWithTitle:@"No Subtitles"].state == NSControlStateValueOff);
    [p performSelector:@selector(noSubtitles)];
    [p seekTo:105 exact:YES];
    CHECK(!text.stringValue.length);

    // The picture above the position bar.
    NSView *peek = [p valueForKey:@"peek"];
    [p peek:0.25];
    UNTIL(((NSImage *)[p valueForKeyPath:@"peek.picture.image"]).size.width > 10);
    CHECK(!peek.hidden && [[p valueForKeyPath:@"peek.time.stringValue"] isEqualToString:@"2:30"]);
    CHECK(NSContainsRect(w.contentView.bounds, peek.frame));
    [p peek:1]; CHECK(NSContainsRect(w.contentView.bounds, peek.frame));
    [p peek:0]; CHECK(NSContainsRect(w.contentView.bounds, peek.frame));
    [p peek:-1]; CHECK(peek.hidden);

    // Left in the middle, continued there. Seen to the end, started again.
    [p seekTo:200 exact:YES];
    [w performClose:nil];
    UNTIL(!w.visible);
    CHECK(fabs([[d dictionaryForKey:@"played"][film] doubleValue] - 200) < 0.1);
    Wait(0.1);
    [MGLook open:film];
    UNTIL((w = WindowTitled(@"Film.mp4")) != nil && [[PlayerOf(w) valueForKey:@"ready"] boolValue]);
    p = PlayerOf(w);
    UNTIL(at() >= 200 && at() < 210);
    CHECK(ButtonNamed(w.contentView, @"From the Beginning") != nil);
    [p seekTo:590 exact:YES];
    [w performClose:nil];
    UNTIL(!w.visible);
    CHECK(![d dictionaryForKey:@"played"][film]);

    // A file macOS cannot play says so instead of showing nothing.
    [@"not a film" writeToFile:P(folder, @"Bad.mkv") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [MGLook open:P(folder, @"Bad.mkv")];
    UNTIL((w = WindowTitled(@"Bad.mkv")) != nil && [w.windowController valueForKey:@"message"] != nil);
    CHECK(PlayerOf(w).controls.hidden);
    [w performClose:nil];
    UNTIL(!w.visible);
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

#include "Look.inc"
#include "Share.inc"
#include "ShareWords.inc"
#include "Fold.inc"
#include "Packed.inc"
#include "Handy.inc"

/// Everything is where it was after the next start: folders, tabs, order and the file under the cursor.
static void TestSession(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [app.left go:P(left, @"Photos")];
    [app.left reload];   // a refresh right after going does not call back
    UNTIL([[d stringArrayForKey:@"leftTabs"] isEqualToArray:@[P(left, @"Photos")]]);   // at once, not only when quitting
    [app.left sortBy:MGSortSize];
    Select(app.left, @[@"IMG_4.jpg"]);
    [app performSelector:@selector(saveSession)];
    MGPanel *next = [[MGPanel alloc] initWithOwner:nil name:@"x" key:@"left" tabs:[d stringArrayForKey:@"leftTabs"] selected:[d integerForKey:@"leftTab"]];
    UNTIL(next.cursor && [next.cursor->name isEqualToString:@"IMG_4.jpg"]);
    CHECK(next.sortKey == MGSortSize && [next.path isEqualToString:P(left, @"Photos")]);
    CHECK([[next.items valueForKey:@"path"] isEqualToArray:[app.left.items valueForKey:@"path"]]);
    [app.left sortBy:MGSortName];
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
}

static void TestInstall(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *from = P(home, @"Downloads/Test.app"), *into = P(home, @"Programs"), *inside = @"Contents/Info.plist";
    CHECK(![MGInstall isTemporary:@"/Applications/Test.app"] && ![MGInstall isTemporary:P(home, @"Test.app")]);
    [fm createDirectoryAtPath:P(from, @"Contents") withIntermediateDirectories:YES attributes:nil error:nil];
    CHECK([MGInstall isTemporary:from] && ![MGInstall isTemporary:P(home, @"Downloads")]);
    for (NSString *version in @[@"one", @"two"]) {
        [version writeToFile:P(from, inside) atomically:YES encoding:NSUTF8StringEncoding error:nil];
        setxattr(P(from, inside).fileSystemRepresentation, "com.apple.quarantine", "x", 1, 0, 0);
        NSURL *old = nil;
        NSError *error = nil;
        NSString *target = [MGInstall install:from into:into old:&old error:&error];
        CHECK([target isEqualToString:P(into, @"Test.app")] && !error && Exists(from));
        CHECK([[NSString stringWithContentsOfFile:P(target, inside) encoding:NSUTF8StringEncoding error:nil] isEqualToString:version]);
        CHECK(getxattr(P(target, inside).fileSystemRepresentation, "com.apple.quarantine", NULL, 0, 0, 0) < 0);
        CHECK(!old == [version isEqualToString:@"one"]);
        if (old) CHECK([[NSString stringWithContentsOfFile:P(old.path, inside) encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"one"] && [fm removeItemAtURL:old error:nil]);
        CHECK([fm contentsOfDirectoryAtPath:into error:nil].count == 1);   // nothing half done stays
    }
    NSError *error = nil;
    CHECK(![MGInstall install:P(home, @"none.app") into:into old:nil error:&error] && error && [fm contentsOfDirectoryAtPath:into error:nil].count == 1);
    [fm removeItemAtPath:from error:nil];
    [fm removeItemAtPath:into error:nil];
}

static void TestPlayer(void) {
    WriteTone(P(left, @"tone.wav"));
    UNTIL(Shows(app.left, @"tone.wav"));
    Select(app.left, @[@"tone.wav"]);
    Send(@"view:");
    __block NSWindow *w;
    UNTIL((w = WindowTitled(@"tone.wav")) != nil && PlayerOf(w));
    NSSlider *seek = Find(w.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSlider.class]; });
    if (w.occlusionState & NSWindowOcclusionStateVisible && !Locked(@"the film moves on")) UNTIL(seek.doubleValue > 0.1);
    NSView *spectrum = Find(w.contentView, ^BOOL(NSView *v) { return [NSStringFromClass(v.class) isEqualToString:@"MGSpectrum"]; });
    __block id samples;
    UNTIL((samples = [spectrum valueForKey:@"samples"]) != nil);
    if (!samples) return;
    Ivar ring = class_getInstanceVariable([samples class], "ring");
    float *level = (float *)((char *)(__bridge void *)samples + ivar_getOffset(ring));
    if (!Locked(@"sound")) UNTIL(({ BOOL sound = NO; for (int i = 0; i < 4096; i++) sound |= level[i] != 0; sound; }));
    [w performClose:nil];
    UNTIL(!w.visible);
}

/// The server as somebody else changes it.
static void Elsewhere(NSString *port, NSString *name, NSString *text) {
    NSString *file = P(NSTemporaryDirectory(), @"elsewhere");
    [text writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
    NSTask *curl = [NSTask new];
    curl.executableURL = [NSURL fileURLWithPath:@"/usr/bin/curl"];
    curl.arguments = @[@"-s", @"-T", file, @"-u", @"user:p\"a\\ss", [NSString stringWithFormat:@"ftp://127.0.0.1:%@/%@", port, name]];
    [curl launchAndReturnError:nil];
    [curl waitUntilExit];
    CHECK(!curl.terminationStatus);
}
static NSString *OnServer(MGServer *server, NSString *path) {
    NSData *data = [server start:path length:1 << 20 error:nil];
    return data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
}
/// Some label or text in a window has these words.
static BOOL Holds(NSView *view, NSString *words) {
    return Find(view, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue containsString:words]; }) != nil;
}
static MGItem *Item(MGPanel *panel, NSString *name) { for (MGItem *it in panel.items) if ([it->name isEqualToString:name]) return it; return nil; }

static void CloseSheet(void);
static void TestServer(void) {
    NSString *port = NSProcessInfo.processInfo.environment[@"MG_FTP_PORT"];
    if (!port.length) { puts("skipped: no FTP server"); return; }
    NSFileManager *fm = NSFileManager.defaultManager;
    MGAway.folder = P(NSHomeDirectory(), @"Away");
    [fm createDirectoryAtPath:P(left, @"Fresh") withIntermediateDirectories:YES attributes:nil error:nil];
    MGSite *site = [MGSite new];
    site.name = @"Test"; site.protocol = @"FTP"; site.host = @"127.0.0.1"; site.port = port.integerValue; site.user = @"user"; site.password = @"p\"a\\ss";
    MGServer *server = [MGServer of:site];
    WriteTone(P(left, @"tone.wav"));
    UNTIL(Shows(app.left, @"tone.wav"));
    MGServerSpace *space = [MGServerSpace of:server];
    [app.right go:space.key];
    UNTIL(app.right.place.server == space && server.isConnected);
    CHECK([[space titleOf:space.key] isEqualToString:@"Test"] && !Item(app.right, @".."));
    Select(app.left, @[@"tone.wav"]);
    Send(@"copyToOther:");
    UNTIL(Shows(app.right, @"tone.wav"));
    [app.left go:P(left, @"Fresh")];
    UNTIL([app.left.path hasSuffix:@"Fresh"]);
    Select(app.right, @[@"tone.wav"]);
    Send(@"copyToOther:");
    UNTIL(Shows(app.left, @"tone.wav"));
    CHECK([[NSData dataWithContentsOfFile:P(left, @"Fresh/tone.wav")] isEqualToData:[NSData dataWithContentsOfFile:P(left, @"tone.wav")]]);
    // Whole folders in both directions, and a question before anything on the server is replaced.
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left] && Shows(app.left, @"Photos"));
    NSArray *photos = [[fm contentsOfDirectoryAtPath:P(left, @"Photos") error:nil] sortedArrayUsingSelector:@selector(compare:)];
    Select(app.left, @[@"Photos"]);
    Send(@"copyToOther:");
    UNTIL(Shows(app.right, @"Photos"));
    UNTIL(!app.queue.busy);
    Select(app.left, @[@"Photos"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    NSButton *older = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title hasPrefix:@"Replace only"]; });
    CHECK(older && !older.enabled && Holds(Sheet().contentView, @"A server has no Trash"));
    Press(@"Cancel");
    // "Skip these" sends only what is not there yet.
    [@"new" writeToFile:P(left, @"extra.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    UNTIL(Shows(app.left, @"extra.txt"));
    Select(app.left, @[@"Photos", @"extra.txt"]);
    Send(@"copyToOther:");
    UNTIL(Sheet() != nil);
    Press(@"Skip these");
    UNTIL(Shows(app.right, @"extra.txt") && !app.queue.busy);
    [fm removeItemAtPath:P(left, @"extra.txt") error:nil];
    [app.left go:P(left, @"Fresh")];
    UNTIL([app.left.path hasSuffix:@"Fresh"]);
    Select(app.right, @[@"Photos"]);
    Send(@"copyToOther:");
    UNTIL(Shows(app.left, @"Photos"));
    UNTIL([[[fm contentsOfDirectoryAtPath:P(left, @"Fresh/Photos") error:nil] sortedArrayUsingSelector:@selector(compare:)] isEqualToArray:photos]);

    // The panel is a folder like any other: a new folder, a new file, another name, and Undo.
    [app.right focusList];
    Send(@"newFolder:");
    Type(0, @"Łąka i las");
    Press(@"Create");
    UNTIL(Shows(app.right, @"Łąka i las"));
    Send(@"newFile:");
    Type(0, @"page.html");
    Press(@"Create");
    UNTIL(Shows(app.right, @"page.html"));
    Select(app.right, @[@"page.html"]);
    Send(@"rename:");
    Type(0, @"index.html");
    Press(@"Rename");
    UNTIL(Shows(app.right, @"index.html") && !Shows(app.right, @"page.html"));
    Send(@"undo:");
    UNTIL(Shows(app.right, @"page.html") && !Shows(app.right, @"index.html"));
    Send(@"redo:");
    UNTIL(Shows(app.right, @"index.html"));
    Send(@"newFile:");
    Type(0, @"index.html");
    Press(@"Create");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"index.html"));
    Press(@"OK");
    UNTIL(!Sheet());
    // In a folder, there and back, and a path that is typed.
    [app.right go:[space outside:@"/Łąka i las"]];
    UNTIL([app.right.path hasSuffix:@"/Łąka i las"] && app.right.items.count == 1);
    Send(@"copyPath:");
    CHECK(([[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] isEqualToString:[NSString stringWithFormat:@"ftp://user@127.0.0.1:%@/%%C5%%81%%C4%%85ka%%20i%%20las", port]]));
    Send(@"goUp:");
    UNTIL([app.right.path isEqualToString:space.key]);
    [app runCommand:@"cd Łąka i las"];
    UNTIL([app.right.path hasSuffix:@"/Łąka i las"]);
    [app runCommand:[NSString stringWithFormat:@"cd ftp://user@127.0.0.1:%@/", port]];
    UNTIL([app.right.path isEqualToString:space.key]);
    // Copy and Paste inside of the server, and Duplicate.
    Select(app.right, @[@"extra.txt"]);
    Send(@"copy:");
    CHECK(MGPathsOn(NSPasteboard.generalPasteboard).count == 1);
    [app.right go:[space outside:@"/Łąka i las"]];
    UNTIL([app.right.path hasSuffix:@"/Łąka i las"]);
    Send(@"paste:");
    UNTIL(Shows(app.right, @"extra.txt"));
    Select(app.right, @[@"extra.txt"]);
    Send(@"duplicate:");
    UNTIL(Shows(app.right, @"extra (1).txt"));
    // Many names at once, and back.
    Select(app.right, @[@"extra.txt", @"extra (1).txt"]);
    Send(@"multiRename:");
    Type(0, @"extra"); Type(1, @"spare");
    Press(@"Rename");
    UNTIL(Shows(app.right, @"spare.txt") && Shows(app.right, @"spare (1).txt") && !Shows(app.right, @"extra.txt"));
    // Deleting asks and is for good, also with the key that means the Trash elsewhere.
    Select(app.right, @[@"spare (1).txt"]);
    Send(@"moveToTrash:");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"cannot be undone"));
    Press(@"Cancel");
    CHECK(Shows(app.right, @"spare (1).txt"));
    Send(@"moveToTrash:");
    Press(@"Delete");
    UNTIL(!Shows(app.right, @"spare (1).txt") && Shows(app.right, @"spare.txt"));
    // Moving to this Mac takes the file away there only when it is here.
    Select(app.right, @[@"spare.txt"]);
    Send(@"moveToOther:");
    UNTIL(Shows(app.left, @"spare.txt") && !Shows(app.right, @"spare.txt"));
    CHECK([[NSString stringWithContentsOfFile:P(left, @"Fresh/spare.txt") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"new"]);

    // What only works on a disk is grey and says why.
    NSMenuItem *(^item)(NSString *) = ^(NSString *action) { return [[NSMenuItem alloc] initWithTitle:@"x" action:NSSelectorFromString(action) keyEquivalent:@""]; };
    Send(@"goUp:");
    UNTIL([app.right.path isEqualToString:space.key]);
    Select(app.right, @[@"index.html"]);
    for (NSString *action in @[@"terminalHere:", @"macros:", @"revealInFinder:"]) { NSMenuItem *i = item(action); CHECK(![app validateMenuItem:i] && [i.toolTip containsString:@"this computer"]); }
    for (NSString *action in @[@"rename:", @"edit:", @"pack:", @"checksums:", @"search:", @"disconnect:", @"moveToTrash:", @"copy:", @"toggleFlat:", @"folderSizes:"]) CHECK([app validateMenuItem:item(action)]);

    // Tools get a copy, and what they make goes where it would be on a disk.
    [app.left go:space.key];
    UNTIL([app.left.path isEqualToString:space.key]);
    [app.right focusList];
    Select(app.right, @[@"extra.txt", @"Photos"]);
    Send(@"pack:");
    Type(0, @"packed.zip");
    Press(@"Pack");
    UNTIL(Shows(app.right, @"packed.zip") && !app.queue.busy);
    Select(app.right, @[@"packed.zip"]);
    Send(@"unpack:");
    UNTIL(Shows(app.right, @"packed") && !app.queue.busy);
    CHECK([OnServer(server, @"/packed/extra.txt") isEqualToString:@"new"]);
    Select(app.right, @[@"extra.txt"]);
    Send(@"checksums:");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"11507a0e2f5e69d5dfa40a62a1bd7b6ee57e6bcd85c67c9b8431b36fff21c437"));
    CloseSheet();
    Send(@"splitFile:");
    Type(0, @"0.000001");
    Press(@"Split");
    UNTIL(Shows(app.right, @"extra.txt.001") && Shows(app.right, @"extra.txt.003") && !app.queue.busy);
    // Search by name and by text, and the list of all files.
    Send(@"search:");
    UNTIL(Sheet() != nil);
    MGGrid *hits = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    Type(0, @"*.txt"); Type(1, @"new");
    Press(@"Search");
    UNTIL(hits.rows.count == 2);
    for (NSArray *row in hits.rows) CHECK([row[0] isEqualToString:@"extra.txt"]);
    Press(@"Feed to panel");
    UNTIL(app.right.place.found.count == 2);
    Send(@"goUp:");
    UNTIL(!app.right.place.found);
    Send(@"toggleFlat:");
    UNTIL(app.right.place.flat && Shows(app.right, @"IMG_1.jpg"));
    Send(@"toggleFlat:");
    UNTIL(!app.right.place.flat && Shows(app.right, @"Photos"));
    Send(@"folderSizes:");
    UNTIL(Item(app.right, @"Photos")->size > 1000000);

    // The editor: what is saved goes back, unless somebody else has changed the file meanwhile.
    Elsewhere(port, @"index.html", @"<p>one</p>");
    [app.right reload];
    UNTIL(Item(app.right, @"index.html")->size == 10);
    Select(app.right, @[@"index.html"]);
    __block NSWindow *w;
    // A look brings only a copy. Writing in it would be lost, so Edit opens the file of the server itself.
    Send(@"quickLook:");
    UNTIL((w = WindowTitled(@"index.html")) != nil);
    CHECK(!CodeIn(w).editable);
    [(MGEditor *)w.windowController edit:nil];
    UNTIL((w = WindowTitled(@"index.html on Test")) != nil && CodeIn(w).editable);
    CHECK(!WindowTitled(@"index.html"));
    UNTIL((w = WindowTitled(@"index.html on Test")) != nil);
    MGAway *away = MGAway.all.lastObject;
    CHECK(MGAway.all.count == 1 && [away.here.lastPathComponent isEqualToString:@"index.html"]);
    MGEditor *e = (MGEditor *)w.windowController;
    void (^write)(NSString *) = ^(NSString *text) {
        NSTextView *v = [[e valueForKey:@"code"] valueForKey:@"view"];
        [v insertText:text replacementRange:NSMakeRange(0, v.string.length)];
        [(id)e performSelector:@selector(saveDocument:) withObject:nil];
    };
    write(@"<p>two</p>");
    UNTIL([OnServer(server, @"/index.html") isEqualToString:@"<p>two</p>"]);
    UNTIL(Holds(w.contentView, @"Saved on the server"));
    Elsewhere(port, @"index.html", @"<p>six</p>");   // of the same size: only the content tells
    write(@"<p>three</p>");
    UNTIL(w.attachedSheet != nil);
    CHECK(Holds(w.attachedSheet.contentView, @"Somebody has changed this file"));
    [ButtonNamed(w.attachedSheet.contentView, @"Cancel") performClick:nil];
    UNTIL(!w.attachedSheet);
    CHECK([OnServer(server, @"/index.html") isEqualToString:@"<p>six</p>"] && away.changed);
    write(@"<p>four</p>");
    UNTIL(w.attachedSheet != nil);
    [ButtonNamed(w.attachedSheet.contentView, @"Overwrite") performClick:nil];
    UNTIL([OnServer(server, @"/index.html") isEqualToString:@"<p>four</p>"]);
    UNTIL(!away.changed && Holds(w.contentView, @"Saved on the server"));
    [w performClose:nil];
    // Another program, one that writes a new file in the place of the old one.
    for (NSString *text in @[@"five", @"six and more", @"7"]) {
        [text writeToFile:away.here atomically:YES encoding:NSUTF8StringEncoding error:nil];
        UNTIL([OnServer(server, @"/index.html") isEqualToString:text]);
        UNTIL(!away.changed);
    }
    [MGAway finish];
    CHECK(!MGAway.all.count && ![fm contentsOfDirectoryAtPath:MGAway.folder error:nil].count);

    // The space bar and F3 show a copy.
    Select(app.right, @[@"extra.txt"]);
    Send(@"view:");
    UNTIL((w = WindowTitled(@"extra.txt")) != nil);
    [w performClose:nil];

    // The panel with the preview fetches only the beginning of a text, and a picture that is not large.
    BOOL previews = [[app valueForKey:@"preview"] window] && ![[app valueForKey:@"preview"] isHiddenOrHasHiddenAncestor];
    if (!previews) Send(@"togglePreview:");
    Select(app.right, @[@"extra.txt"]);
    UNTIL(({ NSTextView *v = Find([app valueForKey:@"preview"], ^BOOL(NSView *v) { return [v isKindOfClass:NSTextView.class]; }); [v.string isEqualToString:@"new"]; }));
    Select(app.right, @[@"tone.wav"]);
    UNTIL(Holds([app valueForKey:@"preview"], @"space bar"));
    if (!previews) Send(@"togglePreview:");

    // What could not be sent waits for the next start.
    __block MGAway *left_;
    Select(app.right, @[@"index.html"]);
    Send(@"edit:");
    UNTIL((w = WindowTitled(@"index.html on Test")) != nil);
    left_ = MGAway.all.lastObject;
    NSString *root = left_.here.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    NSMutableDictionary *about = [NSMutableDictionary dictionaryWithContentsOfFile:P(root, @"about.plist")];
    [w performClose:nil];
    NSString *aside = P(NSHomeDirectory(), @"Aside");
    [fm copyItemAtPath:root toPath:aside error:nil];
    [MGAway finish];
    CHECK(!Exists(root));
    about[@"pid"] = @99999999;   // a run that is over
    [fm moveItemAtPath:aside toPath:root error:nil];
    [about writeToFile:P(root, @"about.plist") atomically:YES];
    [MGAway offerLeft:app];
    UNTIL(!Exists(root));   // nothing had been changed
    CHECK(!Sheet());
    [fm createDirectoryAtPath:P(root, @"file") withIntermediateDirectories:YES attributes:nil error:nil];
    [about writeToFile:P(root, @"about.plist") atomically:YES];
    [@"written offline" writeToFile:P(root, @"file/index.html") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    [MGAway offerLeft:app];
    UNTIL(Sheet() && Holds(Sheet().contentView, @"index.html"));
    CHECK(Holds(Sheet().contentView, @"the server Test"));
    Press(@"Later");
    UNTIL(!Sheet());
    CHECK(Exists(root) && !MGAway.all.count);
    // Given up only after a second question, where Return does nothing and Escape comes back to the first one. Every file is asked about.
    NSString *root2 = [root stringByAppendingString:@"-2"], *there = OnServer(server, @"/index.html");
    [fm copyItemAtPath:root toPath:root2 error:nil];
    [MGAway offerLeft:app];
    for (int round = 0; round < 2; round++) {
        UNTIL(Sheet() && ButtonNamed(Sheet().contentView, @"Discard Changes…"));
        Press(@"Discard Changes…");
        UNTIL(Sheet() && ButtonNamed(Sheet().contentView, @"Discard Changes"));
        CHECK(!ButtonNamed(Sheet().contentView, @"Discard Changes").keyEquivalent.length && [ButtonNamed(Sheet().contentView, @"Cancel").keyEquivalent isEqualToString:@"\e"]);
        CHECK(Exists(root) && Exists(root2));
        Press(round ? @"Discard Changes" : @"Cancel");
    }
    UNTIL(Sheet() && ButtonNamed(Sheet().contentView, @"Later"));
    CHECK(Exists(root) != Exists(root2));
    Press(@"Later");
    UNTIL(!Sheet());
    CHECK([OnServer(server, @"/index.html") isEqualToString:there]);
    if (!Exists(root)) [fm moveItemAtPath:root2 toPath:root error:nil];
    [MGAway offerLeft:app];
    UNTIL(Sheet() != nil);
    Press(@"Send");
    UNTIL([OnServer(server, @"/index.html") isEqualToString:@"written offline"]);
    UNTIL(!MGAway.all.lastObject.changed);
    [MGAway finish];
    CHECK(!Exists(root));

    // A server without a command for rights keeps its own, and the text is saved all the same.
    Elsewhere(port, @"plain/rights.txt", @"first");
    [app.right go:[space outside:@"/plain"]];
    UNTIL(Shows(app.right, @"rights.txt"));
    Select(app.right, @[@"rights.txt"]);
    Send(@"edit:");
    UNTIL((w = WindowTitled(@"rights.txt on Test")) != nil);
    left_ = MGAway.all.lastObject;
    [@"second" writeToFile:left_.here atomically:YES encoding:NSUTF8StringEncoding error:nil];
    UNTIL([OnServer(server, @"/plain/rights.txt") isEqualToString:@"second"]);
    UNTIL(!left_.changed);
    CHECK(!w.attachedSheet);
    [w performClose:nil];
    UNTIL(!w.visible);

    // A server that does not let a file be replaced safely: the version from before comes here first.
    Elsewhere(port, @"fixed/note.txt", @"first");
    [app.right go:[space outside:@"/fixed"]];
    UNTIL(Shows(app.right, @"note.txt"));
    Select(app.right, @[@"note.txt"]);
    Send(@"edit:");
    UNTIL((w = WindowTitled(@"note.txt on Test")) != nil);
    left_ = MGAway.all.lastObject;
    [@"second" writeToFile:left_.here atomically:YES encoding:NSUTF8StringEncoding error:nil];
    UNTIL(w.attachedSheet && Holds(w.attachedSheet.contentView, @"replaced safely"));
    CHECK([OnServer(server, @"/fixed/note.txt") isEqualToString:@"first"]);
    [ButtonNamed(w.attachedSheet.contentView, @"Write") performClick:nil];
    UNTIL([OnServer(server, @"/fixed/note.txt") isEqualToString:@"second"]);
    UNTIL(w.attachedSheet && Holds(w.attachedSheet.contentView, @"Old Versions"));
    NSString *olds = P(NSHomeDirectory(), @"Old Versions/note.txt");
    CHECK([[NSString stringWithContentsOfFile:olds encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"first"]);
    [ButtonNamed(w.attachedSheet.contentView, @"OK") performClick:nil];
    UNTIL(!w.attachedSheet && !left_.changed);
    // Save As leaves the other version alone.
    Elsewhere(port, @"fixed/note.txt", @"theirs");
    [@"mine" writeToFile:left_.here atomically:YES encoding:NSUTF8StringEncoding error:nil];
    UNTIL(w.attachedSheet && Holds(w.attachedSheet.contentView, @"Somebody has changed"));
    [ButtonNamed(w.attachedSheet.contentView, @"Save As…") performClick:nil];
    UNTIL(w.attachedSheet && Holds(w.attachedSheet.contentView, @"In the same folder"));
    NSTextField *as = Find(w.attachedSheet.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable; });
    CHECK([as.stringValue isEqualToString:@"note (1).txt"]);
    [ButtonNamed(w.attachedSheet.contentView, @"Save") performClick:nil];
    UNTIL([OnServer(server, @"/fixed/note (1).txt") isEqualToString:@"mine"]);
    UNTIL(!left_.changed);
    CHECK([OnServer(server, @"/fixed/note.txt") isEqualToString:@"theirs"]);
    [w performClose:nil];
    [MGAway finish];

    // Synchronizing two folders of a server; what is inside of folders is only counted. With one of this Mac it is "Compare and Send".
    NSString *ours = P(left, @"Sync");
    for (NSString *f in @[ours, P(ours, @"inner")]) [fm createDirectoryAtPath:f withIntermediateDirectories:YES attributes:nil error:nil];
    [@"here" writeToFile:P(ours, @"ours.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [server makeFolder:@"/both" error:nil]; [server makeFolder:@"/both/inner" error:nil];
    Elsewhere(port, @"both/theirs.txt", @"there");
    Elsewhere(port, @"both/same.txt", @"same");
    [@"same" writeToFile:P(ours, @"same.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1704067200] } ofItemAtPath:P(ours, @"same.txt") error:nil];
    [server makeFolder:@"/mine" error:nil]; [server makeFolder:@"/mine/inner" error:nil];
    Elsewhere(port, @"mine/ours.txt", @"here");
    Elsewhere(port, @"mine/same.txt", @"same");
    [app.left go:[space outside:@"/mine"]]; [app.right go:[space outside:@"/both"]];
    UNTIL(Shows(app.left, @"ours.txt") && Shows(app.right, @"theirs.txt"));
    Send(@"syncFolders:");
    UNTIL(Sheet() != nil);
    MGGrid *sync = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(sync.rows.count == 2 && Holds(Sheet().contentView, @"was not compared: 1") && Holds(Sheet().contentView, @"A server has no Trash"));
    Press(@"Copy selected");
    UNTIL([OnServer(server, @"/both/ours.txt") isEqualToString:@"here"] && [OnServer(server, @"/mine/theirs.txt") isEqualToString:@"there"] && !app.queue.busy);
    UNTIL(Shows(app.left, @"theirs.txt") && Shows(app.right, @"ours.txt"));
    [@"there" writeToFile:P(ours, @"theirs.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [app.left go:ours];
    UNTIL(Shows(app.left, @"theirs.txt"));
    // Duplicates: only files of one size are fetched, and deleting there asks.
    Send(@"findDuplicates:");
    UNTIL(Sheet() != nil);
    MGGrid *twins = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(twins.rows.count == 6 && twins.checked.count == 3 && ButtonNamed(Sheet().contentView, @"Delete checked…"));
    Press(@"Close");
    // A look into an archive that is on the server.
    [app.right go:space.key];
    UNTIL(Shows(app.right, @"packed.zip"));
    [app.right focusList];
    Select(app.right, @[@"packed.zip"]);
    Send(@"browseArchive:");
    UNTIL([MGArchiveSpace at:app.right.path] && Shows(app.right, @"extra.txt") && Shows(app.right, @"Photos"));
    Send(@"unpack:");
    UNTIL(Exists(P(ours, @"packed/extra.txt")) && !app.queue.busy);
    Send(@"goUp:");
    UNTIL([app.right.path isEqualToString:space.key] && [app.right.cursor->name isEqualToString:@"packed.zip"]);
    [app.left go:left];
    UNTIL([app.left.path isEqualToString:left]);
    [app.right focusList];
    Shot(@"server-panel");
    // Without a connection the last list stays, in grey, with a way back.
    [server disconnect];
    site.port = 1; site.password = @"p\"a\\ss";
    NSUInteger before = app.right.items.count;
    [app.right reload];
    __block NSButton *again;
    UNTIL((again = ButtonNamed(app.right, @"Connect Again")) && !again.hiddenOrHasHiddenAncestor);
    CHECK(!Sheet() && app.right.items.count == before && app.right.place.server);
    Shot(@"server-lost");
    site.port = port.integerValue;
    [again performClick:nil];
    UNTIL(again.hiddenOrHasHiddenAncestor && server.isConnected);

    // The sidebar and the list of disks know the server; leaving it sends the panels home.
    UNTIL([[[Sidebar() valueForKey:@"servers"] valueForKey:@"key"] isEqual:@[space.key]]);
    NSMenu *disks = [app disksMenuForPanel:app.right];
    CHECK([disks.itemArray.lastObject.title hasPrefix:@"Test"] && disks.itemArray.lastObject.state == NSControlStateValueOn);
    Send(@"disconnect:");
    UNTIL(!app.right.place.server && !app.left.place.server && !server.isConnected);
    CHECK(![[Sidebar() valueForKey:@"servers"] count]);
    // A bookmark connects again and asks for the password, which is forgotten by now.
    [app.right go:[space outside:@"/Photos"]];
    UNTIL(Sheet() && Holds(Sheet().contentView, @"Password for Test"));
    Type(0, @"p\"a\\ss");
    Press(@"Continue");
    UNTIL([app.right.path hasSuffix:@"/Photos"] && Shows(app.right, @"IMG_1.jpg"));
    [app.right focusList];
    Send(@"disconnect:");
    UNTIL(!app.right.place.server);

    // The questions of ssh.
    __block NSString *said = @"nothing";
    MGQuestion *(^ask)(NSString *) = ^(NSString *text) {
        said = @"nothing";
        MGQuestion *q = [[MGQuestion alloc] initWithText:text];
        [q onAnswer:^(NSString *a) { said = a ?: @"refused"; }];
        [app server:server asks:q];
        return q;
    };
    ask(@"The authenticity of host 'example.org (192.0.2.1)' can't be established.\nED25519 key fingerprint is SHA256:abcDEF123.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? ");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"First connection to example.org") && Holds(Sheet().contentView, @"SHA256:abcDEF123"));
    Shot(@"server-key");
    CHECK(![ButtonNamed(Sheet().contentView, @"Connect").keyEquivalent isEqualToString:@"\r"]);
    Press(@"Cancel");
    UNTIL([said isEqualToString:@"refused"]);
    ask(@"The authenticity of host 'example.org (192.0.2.1)' can't be established.\nED25519 key fingerprint is SHA256:abcDEF123.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? ");
    Press(@"Connect");
    UNTIL([said isEqualToString:@"yes"]);
    // A certificate for FTPS that nobody knows, and one in the place of another. Return accepts neither.
    for (int changed = 0; changed < 2; changed++) {
        said = @"nothing";
        MGQuestion *c = [[MGQuestion alloc] initWithCertificate:@"AA:BB:CC" of:@"ftp.example.org" text:@"Issued to: nobody" changed:changed];
        [c onAnswer:^(NSString *a) { said = a ?: @"refused"; }];
        [app server:server asks:c];
        UNTIL(Sheet() && Holds(Sheet().contentView, changed ? @"not the one you accepted before" : @"cannot verify the certificate of ftp.example.org"));
        CHECK(Holds(Sheet().contentView, @"AA:BB:CC") && Holds(Sheet().contentView, @"Issued to: nobody"));
        CHECK(![ButtonNamed(Sheet().contentView, @"Trust this certificate").keyEquivalent isEqualToString:@"\r"]);
        Shot(@"server-certificate");
        Press(changed ? @"Trust this certificate" : @"Cancel");
        UNTIL([said isEqualToString:changed ? @"yes" : @"refused"]);
    }
    ask(@"Enter passphrase for key '/Users/somebody/.ssh/id_ed25519': ");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"id_ed25519"));
    Type(0, @"open sesame");
    Press(@"Continue");
    UNTIL([said isEqualToString:@"open sesame"]);
    MGQuestion *q = ask(@"Verification code: ");
    UNTIL(Sheet() && Holds(Sheet().contentView, @"Verification code"));
    q.over();
    UNTIL(!Sheet());

    // The password is kept only when asked for, comes back into the form, and goes with the site.
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];   // instead of the Keychain of whoever runs this
    Method keep = class_getInstanceMethod(MGSite.class, @selector(keepPassword:)), forget = class_getInstanceMethod(MGSite.class, @selector(forgetPassword)), get = class_getInstanceMethod(MGSite.class, @selector(keptPassword));
    IMP keeps = method_setImplementation(keep, imp_implementationWithBlock(^BOOL(MGSite *me, NSError **e) { kept[me.host] = me.password; return YES; }));
    IMP forgets = method_setImplementation(forget, imp_implementationWithBlock(^(MGSite *me) { [kept removeObjectForKey:me.host]; }));
    IMP gets = method_setImplementation(get, imp_implementationWithBlock(^NSString *(MGSite *me) { return kept[me.host]; }));
    Send(@"siteManager:");
    UNTIL(Sheet() != nil);
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    NSSecureTextField *secret = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSSecureTextField.class]; });
    NSButton *remember = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:@"Remember in the Keychain"]; });
    CHECK(remember && !remember.state);
    Type(1, @"one.example");
    secret.stringValue = @"first";
    [ButtonNamed(Sheet().contentView, @"Save") performClick:nil];
    CHECK(!kept.count && grid.rows.count == 1 && ![[[NSUserDefaults.standardUserDefaults arrayForKey:@"sites"] description] containsString:@"first"]);
    remember.state = YES;
    [ButtonNamed(Sheet().contentView, @"Save") performClick:nil];
    CHECK([kept isEqual:@{ @"one.example": @"first" }]);
    CHECK(grid.rows.count == 1 && ![[[NSUserDefaults.standardUserDefaults arrayForKey:@"sites"] description] containsString:@"first"]);
    secret.stringValue = @"";
    [grid.table deselectAll:nil];
    [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];   // one click fills the form
    UNTIL([secret.stringValue isEqualToString:@"first"] && remember.state);
    [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [ButtonNamed(Sheet().contentView, @"Remove") performClick:nil];
    CHECK(!kept.count && !grid.rows.count);
    // A double click connects; without a password it asks for it first.
    [((NSPopUpButton *)Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSPopUpButton.class]; })) selectItemWithTitle:@"FTP"];
    Type(0, @"Here"); Type(1, @"127.0.0.1"); Type(2, port); Type(3, @"user");
    secret.stringValue = @"";
    remember.state = NO;
    [ButtonNamed(Sheet().contentView, @"Save") performClick:nil];
    CHECK(grid.rows.count == 1);
    grid.opened(0);
    CHECK(Sheet() && secret.currentEditor != nil);
    // What goes wrong is said in the window, which stays with everything that was typed.
    secret.stringValue = @"wrong";
    grid.opened(0);
    UNTIL(Holds(Sheet().contentView, @"did not accept the user name"));
    Shot(@"server-window");
    CHECK([secret.stringValue isEqualToString:@"wrong"] && ButtonNamed(Sheet().contentView, @"Connect").enabled);
    secret.stringValue = @"p\"a\\ss";
    grid.opened(0);
    UNTIL(!Sheet() && app.active.place.server && Shows(app.active, @"tone.wav"));
    Send(@"disconnect:");
    UNTIL(!app.active.place.server);
    Send(@"siteManager:");
    UNTIL(Sheet() != nil);
    CHECK([((NSPopUpButton *)Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSPopUpButton.class]; })).titleOfSelectedItem isEqualToString:@"SFTP"]);
    grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [ButtonNamed(Sheet().contentView, @"Remove") performClick:nil];
    Press(@"Cancel");
    method_setImplementation(keep, keeps); method_setImplementation(forget, forgets); method_setImplementation(get, gets);
    [app.right go:right];
    [app.left go:left];
    UNTIL([app.right.path isEqualToString:right] && [app.left.path isEqualToString:left]);
    [app.left focusList];
}

@interface MGMain (Quietly)
- (void)syncQuietly:(BOOL)quietly;
- (void (^)(void))syncProgress:(NSUInteger (^)(void))seen;
@end

/// The middle button. AppKit makes such an event only for a real mouse.
@interface MGMiddleClick : NSEvent
@property NSPoint at;
@end
@implementation MGMiddleClick
- (NSPoint)locationInWindow { return self.at; }
- (NSInteger)buttonNumber { return 2; }
- (NSEventType)type { return NSEventTypeOtherMouseUp; }
@end

/// Files over a view, without a mouse.
@interface MGPretendDrag : NSObject
@property NSPasteboard *board;
@property NSPoint at;
@property NSInteger number;
@end
@implementation MGPretendDrag
- (NSPasteboard *)draggingPasteboard { return self.board; }
- (NSPoint)draggingLocation { return self.at; }
- (NSInteger)draggingSequenceNumber { return self.number; }
- (NSDragOperation)draggingSourceOperationMask { return NSDragOperationEvery; }
@end

/// Tabs with the mouse: a click opens, the cross and the middle button close, the menu brings the last one back.
static void TestTabs(NSString *folder) {
    MGPanel *panel = app.left;
    MGTabs *tabs = Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:MGTabs.class]; });
    NSArray *names = @[@"one", @"two", @"three", @"four"];
    for (NSString *n in names) [NSFileManager.defaultManager createDirectoryAtPath:P(folder, n) withIntermediateDirectories:YES attributes:nil error:nil];
    CHECK(tabs.hiddenOrHasHiddenAncestor);
    [panel go:P(folder, @"one")];
    UNTIL([panel.path.lastPathComponent isEqualToString:@"one"]);
    for (NSString *n in @[@"two", @"three", @"four"]) [panel newTab:P(folder, n)];
    UNTIL([panel.path.lastPathComponent isEqualToString:@"four"]);
    [app.window layoutIfNeeded];
    NSString *(^all)(void) = ^{ return [[tabs.titles componentsJoinedByString:@" "] stringByAppendingFormat:@" %ld", (long)tabs.selected]; };
    CHECK(!tabs.hidden && [all() isEqualToString:@"one two three four 3"]);
    void (^mouse)(NSEventType, NSRect) = ^(NSEventType type, NSRect at) {
        NSEvent *e = [NSEvent mouseEventWithType:type location:[tabs convertPoint:NSMakePoint(NSMidX(at), NSMidY(at)) toView:nil] modifierFlags:0
                                       timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:tabs.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1];
        if (type == NSEventTypeOtherMouseUp) { MGMiddleClick *middle = [MGMiddleClick new]; middle.at = e.locationInWindow; [tabs otherMouseUp:middle]; return; }
        [tabs.window sendEvent:e];
    };
    void (^click)(NSRect) = ^(NSRect at) { mouse(NSEventTypeLeftMouseDown, at); mouse(NSEventTypeLeftMouseUp, at); };
    NSRect (^name)(NSInteger) = ^(NSInteger i) { NSRect r = [tabs rectOfTab:i]; r.size.width = 40; return r; };
    ShotOf(app.window, @"tabs");
    click(name(1));
    UNTIL([panel.path.lastPathComponent isEqualToString:@"two"] && tabs.selected == 1);
    // One that is not open goes away without a change in the list; the one that is open gives its place to the next.
    click([tabs crossOfTab:0]);
    CHECK([all() isEqualToString:@"two three four 0"] && [panel.path.lastPathComponent isEqualToString:@"two"]);
    click([tabs crossOfTab:0]);
    UNTIL([panel.path.lastPathComponent isEqualToString:@"three"]);
    CHECK([all() isEqualToString:@"three four 0"]);
    // Let go somewhere else, the cross does nothing.
    mouse(NSEventTypeLeftMouseDown, [tabs crossOfTab:1]); mouse(NSEventTypeLeftMouseUp, name(0));
    CHECK(panel.tabCount == 2);
    // Back again, each where it was.
    Send(@"reopenTab:");
    UNTIL([panel.path.lastPathComponent isEqualToString:@"two"]);
    Send(@"reopenTab:");
    UNTIL([panel.path.lastPathComponent isEqualToString:@"one"]);
    CHECK([all() isEqualToString:@"one two three four 0"]);
    mouse(NSEventTypeOtherMouseUp, name(3));
    CHECK([all() isEqualToString:@"one two three 0"]);
    // The menu
    NSMenu *menu = tabs.menuFor(1);
    CHECK(menu.numberOfItems == 4 && menu.itemArray[3].enabled);
    [menu performActionForItemAtIndex:1];
    UNTIL([panel.path.lastPathComponent isEqualToString:@"two"]);
    CHECK(panel.tabCount == 1 && tabs.hidden);
    [panel closeTab];   // the last one stays
    CHECK(panel.tabCount == 1);
    for (int i = 0; i < 3; i++) Send(@"reopenTab:");
    UNTIL(!tabs.hidden && panel.tabCount == 4);
    CHECK([[tabs.titles sortedArrayUsingSelector:@selector(compare:)] isEqual:[names sortedArrayUsingSelector:@selector(compare:)]]);
    // VoiceOver
    NSArray *spoken = tabs.accessibilityChildren;
    CHECK(spoken.count == 4 && [[spoken[2] accessibilityLabel] isEqualToString:tabs.titles[2]]);
    NSString *third = tabs.titles[2];
    [spoken[2] accessibilityPerformPress];
    UNTIL([panel.path.lastPathComponent isEqualToString:third]);
    // Files let go over a tab go to its folder; Shift or Command moves them. Its own files stay.
    [@"drop" writeToFile:P(folder, @"dropped.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    MGPretendDrag *drag = [MGPretendDrag new];
    drag.board = [NSPasteboard pasteboardWithUniqueName];
    [drag.board writeObjects:@[[NSURL fileURLWithPath:P(folder, @"dropped.txt")]]];
    NSInteger to = [tabs.titles indexOfObject:@"one"];
    NSRect target = name(to);
    drag.at = [tabs convertPoint:NSMakePoint(NSMidX(target), NSMidY(target)) toView:nil];
    CHECK([tabs draggingUpdated:(id)drag] == NSDragOperationCopy);
    CHECK([tabs performDragOperation:(id)drag]);
    UNTIL(Exists(P(folder, @"one/dropped.txt")) && !app.queue.busy && Exists(P(folder, @"dropped.txt")));
    [drag.board clearContents];
    [drag.board writeObjects:@[[NSURL fileURLWithPath:P(folder, @"one/dropped.txt")]]];
    drag.number = 2;
    CHECK([tabs draggingUpdated:(id)drag] == NSDragOperationNone);
    [tabs draggingExited:(id)drag];
    [NSFileManager.defaultManager removeItemAtPath:P(folder, @"dropped.txt") error:nil];
    // Very many of them: nothing lies over anything else.
    for (int i = 0; i < 26; i++) [panel newTab:P(folder, names[i % 4])];
    [app.window layoutIfNeeded];
    for (NSInteger i = 0; i < 30; i++) {
        NSRect r = [tabs rectOfTab:i], cross = [tabs crossOfTab:i];
        CHECK(NSMaxX(r) <= NSWidth(tabs.bounds) + 0.5 && (!cross.size.width || NSContainsRect(NSInsetRect(r, -0.5, 0), cross)) && (!i || NSMinX(r) >= NSMaxX([tabs rectOfTab:i - 1])));
    }
    ShotOf(app.window, @"tabs-many");
    [panel closeTabsExcept:0];
    CHECK(panel.tabCount == 1);
}

static NSString *Asked(NSString *action, NSUInteger field) {
    Send(action);
    if (!Until(^BOOL { return Sheet() != nil; })) return nil;
    __block NSUInteger n = 0;
    NSTextField *f = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && ((NSTextField *)v).editable && n++ == field; });
    NSString *value = f.stringValue;
    Press(@"Cancel");
    return value;
}

/// What a new user finds, as the table for the three systems says.
static void TestStartValues(void) {
    NSDictionary *table = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@"../shared/start-values.json"] ?: NSData.data options:0 error:nil];
    CHECK([table[@"values"] count] >= 40);
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSDictionary *start = [d volatileDomainForName:NSRegistrationDomain];
    [app.left go:left];
    [app.left focusList];
    UNTIL([app.left.path isEqualToString:left] && Shows(app.left, @"notes.txt"));
    Select(app.left, @[@"notes.txt"]);
    // What is not kept in a setting, as the program shows it.
    NSMutableArray *places = [NSMutableArray array];
    for (NSString *e in @[@"home", @"desktop", @"downloads", @"documents", @"pictures", @"music", @"videos", @"applications"]) [places addObject:e];
    NSMutableArray *keys = [NSMutableArray array];
    NSDictionary *ids = @{ @"Rename": @"rename", @"View": @"view", @"Edit": @"edit", @"Copy": @"copyToOther", @"Move": @"moveToOther", @"New Folder": @"newFolder", @"Delete": @"moveToTrash", @"Sidebar": @"toggleSidebar", @"Quick Look": @"quickLook" };
    Find(app.window.contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:MGKeyButton.class]) [keys addObject:ids[v.accessibilityLabel] ?: v.accessibilityLabel ?: @""]; return NO; });
    NSString *newFile = Asked(@"newFile:", 0), *newFolder = Asked(@"newFolder:", 0), *pattern = Asked(@"selectPattern:", 0);
    Select(app.left, @[@"notes.txt"]);
    NSString *part = Asked(@"splitFile:", 0);
    Send(@"siteManager:");
    UNTIL(Sheet() != nil);
    NSString *protocol = ((NSPopUpButton *)Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSPopUpButton.class]; })).titleOfSelectedItem;
    Press(@"Cancel");
    NSSize size = MGMain.startSize;
    [NSFileManager.defaultManager createDirectoryAtPath:P(NSHomeDirectory(), @"Downloads") withIntermediateDirectories:YES attributes:nil error:nil];
    NSDictionary *seen = @{
        @"toolbarShown": @(app.window.toolbar.visible), @"sidebarShown": @(app.showsSidebar), @"windowWidth": @(size.width), @"windowHeight": @(size.height),
        @"leftFolder": [[MGMain startFolder:NO] isEqualToString:NSHomeDirectory()] ? @"home" : @"", @"rightFolder": [[MGMain startFolder:YES] hasSuffix:@"/Downloads"] ? @"downloads" : @"",
        @"activePanel": [d boolForKey:@"rightActive"] ? @"right" : @"left", @"tabsPerPanel": @1, @"newFileName": newFile ?: @"", @"newFolderName": newFolder ?: @"",
        @"selectPattern": pattern ?: @"", @"splitSizeMB": @(part.integerValue), @"serverProtocol": protocol ?: @"", @"playerSpeed": @1, @"sidebarPlaces": places, @"keyBar": keys,
    };
    for (NSDictionary *v in table[@"values"]) {
        NSString *name = v[@"id"];
        if ([v[@"since"] compare:@MG_VERSION options:NSNumericSearch] == NSOrderedDescending) continue;
        id want = v[@"perSystem"][@"macos"] ?: v[@"value"], stored = v[@"stored"][@"macos"], is;
        if ([stored isKindOfClass:NSDictionary.class]) {
            is = start[stored[@"key"]];
            want = stored[@"value"] ?: want;
            if ([want isEqual:@"MGSortModified"]) want = @(MGSortModified);
        } else is = seen[name];
        if ([name isEqualToString:@"newFileName"]) want = [want[@"text"] stringByAppendingString:want[@"extension"]];
        if ([name isEqualToString:@"newFolderName"]) want = want[@"text"];
        if (![is isEqual:want]) printf("%s is %s, not %s\n", name.UTF8String, [is description].UTF8String, [want description].UTF8String);
        CHECK(is && [is isEqual:want]);
    }
    // Every choice of the table is there, and "Save" writes nothing that was not changed.
    Send(@"settings:");
    UNTIL(Settings() != nil);
    NSMutableSet *titles = [NSMutableSet set];
    Find(Settings().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSPopUpButton.class]) [titles addObject:[((NSPopUpButton *)v).itemTitles componentsJoinedByString:@"|"]]; return NO; });
    CHECK([titles containsObject:@"No limit|1 MB/s|5 MB/s|10 MB/s|25 MB/s|50 MB/s|100 MB/s|200 MB/s"] && [titles containsObject:@"Date, newest first|Date, oldest first|Name|Ext|Size"]);
    CloseSettings();
    // An older version: only the look with which it started changes, and only once.
    NSString *suite = @"com.margib.files.test-start";
    NSUserDefaults *old = [[NSUserDefaults alloc] initWithSuiteName:suite];
    for (NSArray *c in @[@[@"neutral", @"-"], @[@"accent", @"accent"]]) {
        [old removePersistentDomainForName:suite];
        [old setObject:c[0] forKey:@"toolbarColor"];
        [MGMain takeNewStart:old];
        NSDictionary *now = [old persistentDomainForName:suite];
        CHECK([now[@"toolbarColor"] ?: @"-" isEqual:c[1]] && [now[@"startValues"] isEqual:@2]);
        [old setObject:@"neutral" forKey:@"toolbarColor"];
        [MGMain takeNewStart:old];
        CHECK([[old persistentDomainForName:suite][@"toolbarColor"] isEqual:@"neutral"]);
    }
    NSString *frames = @"NSSplitView Subview Frames sidebar";
    for (NSString *width in @[@"170", @"171", @"240"]) {   // as narrow as it began, or as wide as the user made it
        [old removePersistentDomainForName:suite];
        [old setObject:@1 forKey:@"startValues"];
        [old setObject:@[[NSString stringWithFormat:@"0.000000, 0.000000, %@.000000, 897.000000, NO, NO", width], @"200.000000, 0.000000, 1342.000000, 897.000000, NO, NO"] forKey:frames];
        [MGMain takeNewStart:old];
        CHECK(([old persistentDomainForName:suite][frames] == nil) == [width isEqualToString:@"170"]);
    }
    [old removePersistentDomainForName:suite];
}

/// The window of checksums: one file, many files, and a sum that is pasted. And the table of metadata.
static void TestSums(NSString *a) {
    NSString *same = @"0967115f2813a3541eaef77de9d9d5773f1c0c04314b0bbfe4ff3b3b1c55b5d5";
    [app.left reload];
    UNTIL(Shows(app.left, @"one.txt") && Shows(app.left, @"two.txt"));
    Select(app.left, @[@"one.txt"]);
    Send(@"checksums:");
    UNTIL(Sheet() != nil);
    CHECK([AllTexts(Sheet()) containsString:same] && [AllTexts(Sheet()) containsString:@"51037a4a37730f52c8732586d3aaa316"]);
    Type(0, [NSString stringWithFormat:@"  %@\n", same.uppercaseString]);
    CHECK([AllTexts(Sheet()) containsString:@"The checksums match."]);
    Type(0, @"0967");
    CHECK([AllTexts(Sheet()) containsString:@"The checksums differ."]);
    Type(0, @"");
    CHECK(![AllTexts(Sheet()) containsString:@"The checksums"]);
    Shot(@"sums-one");
    Press(@"Close");
    Select(app.left, @[@"one.txt", @"two.txt", @"deep"]);
    Send(@"checksums:");
    UNTIL(Sheet() != nil);
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(grid.rows.count == 2);
    Type(0, @"51037a4a37730f52c8732586d3aaa316");
    CHECK([AllTexts(Sheet()) containsString:@"The checksums match. one.txt"] && [grid.rows[grid.table.selectedRow][0] isEqualToString:@"one.txt"]);
    Shot(@"sums-many");
    Press(@"Close");
    Select(app.left, @[@"one.txt"]);
    Send(@"metadata:");
    UNTIL(Sheet() != nil);
    CHECK([AllTexts(Sheet()) containsString:@"one.txt"] && [AllTexts(Sheet()) containsString:@"4 B"] && [AllTexts(Sheet()) containsString:@"-rw"]);
    Press(@"Close");
}

/// Two texts side by side, from one difference to the next and around.
static void TestDifferences(NSString *a, NSString *b) {
    NSMutableString *l = [NSMutableString string], *r = [NSMutableString string];
    for (int i = 0; i < 400; i++) {
        [l appendFormat:@"    int value_%d = %d;\n", i, i];
        if (i == 20 || i == 200) [r appendFormat:@"    long value_%d = %d;\n", i, i + 1]; else if (i != 300) [r appendFormat:@"    int value_%d = %d;\n", i, i];
    }
    [l writeToFile:P(a, @"long.c") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [r writeToFile:P(b, @"long.c") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    UNTIL(Shows(app.left, @"long.c") && Shows(app.right, @"long.c"));
    Select(app.right, @[@"long.c"]);
    Select(app.left, @[@"long.c"]);
    Send(@"diffFiles:");
    UNTIL(Sheet() != nil);
    MGDiffView *diff = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGDiffView.class]; });
    UNTIL(diff.places == 3 && diff.place == 0);
    CHECK([AllTexts(Sheet()) containsString:@"Lines that differ: 3"]);
    Shot(@"diff");
    for (NSNumber *place in @[@1, @2, @0]) { [ButtonNamed(Sheet().contentView, @"Next difference") performClick:nil]; CHECK(diff.place == place.integerValue); }
    [ButtonNamed(Sheet().contentView, @"Previous difference") performClick:nil];
    CHECK(diff.place == 2);
    Press(@"Close");
    for (NSString *folder in @[a, b]) [NSFileManager.defaultManager removeItemAtPath:P(folder, @"long.c") error:nil];
}

/// Of one date but another size: shown, and not checked. Hidden files are counted. The check every minute says things once.
static void TestSync(NSString *a, NSString *b, NSString *(^said)(void)) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *l = P(a, @"SyncL"), *r = P(b, @"SyncR");
    for (NSString *folder in @[l, r]) [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    void (^put)(NSString *, NSString *, NSTimeInterval) = ^(NSString *path, NSString *text, NSTimeInterval ago) {
        [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
        [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1700000000 - ago] } ofItemAtPath:path error:nil];
    };
    put(P(l, @"odd.txt"), @"12345", 0); put(P(r, @"odd.txt"), @"1", 0);
    put(P(l, @"newer.txt"), @"new", 0); put(P(r, @"newer.txt"), @"old", 500);
    put(P(l, @"same.txt"), @"x", 0); put(P(r, @"same.txt"), @"x", 0);
    put(P(l, @".hidden"), @"1", 0); put(P(l, @".both"), @"1", 0); put(P(r, @".both"), @"1", 0);
    [app.left go:l]; [app.right go:r];
    UNTIL(Shows(app.left, @"odd.txt") && Shows(app.right, @"odd.txt"));
    Send(@"syncFolders:");
    UNTIL(Sheet() != nil);
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    NSUInteger odd = [grid.rows indexOfObjectPassingTest:^BOOL(NSArray *row, NSUInteger i, BOOL *stop) { return [row[0] isEqualToString:@"odd.txt"]; }];
    CHECK(grid.rows.count == 2 && odd != NSNotFound && [grid.rows[odd][2] isEqualToString:@"same date, other size"] && grid.checked.count == 1 && ![grid.checked containsIndex:odd]);
    CHECK([AllTexts(Sheet()) containsString:@"Hidden files that differ and were skipped: 1"] && ![AllTexts(Sheet()) containsString:@"no Trash"]);
    Shot(@"sync-odd");
    Press(@"Cancel");
    // By itself it does not show the same again, but something new.
    [app syncQuietly:YES];
    Wait(0.5);
    CHECK(!Sheet());
    put(P(r, @"fresh.txt"), @"1", 0);
    [app syncQuietly:YES];
    UNTIL(Sheet() != nil);
    Press(@"Copy selected");
    UNTIL(Exists(P(l, @"fresh.txt")) && !app.queue.busy);
    CHECK([[NSString stringWithContentsOfFile:P(r, @"newer.txt") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"new"] && [[NSString stringWithContentsOfFile:P(r, @"odd.txt") encoding:NSUTF8StringEncoding error:nil] isEqualToString:@"1"]);
    [fm removeItemAtPath:P(r, @"odd.txt") error:nil]; [fm removeItemAtPath:P(l, @"odd.txt") error:nil];
    Send(@"syncFolders:");
    UNTIL(Sheet() && [AllTexts(Sheet()) containsString:@"In what was checked there are no differences."] && [AllTexts(Sheet()) containsString:@"Hidden files that differ and were skipped: 1"]);
    Press(@"OK");
    [fm removeItemAtPath:P(l, @".hidden") error:nil];
    Send(@"syncFolders:");
    UNTIL([said() isEqualToString:@"Both folders hold the same files."]);
    // Folders that differ only inside: a row of their own without a box, and a way in.
    for (NSString *side in @[l, r]) for (NSString *f in @[@"Trip/Day/one.jpg", @"Same/x.txt"]) {
        [fm createDirectoryAtPath:P(side, f).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        put(P(side, f), @"1", 0);
    }
    Send(@"syncFolders:");
    UNTIL([said() isEqualToString:@"Both folders hold the same files."] && !Sheet());
    put(P(l, @"Trip/Day/two.jpg"), @"1", 0); put(P(l, @"Trip/Day/three.jpg"), @"1", 0);
    UNTIL(Shows(app.left, @"Trip") && Shows(app.right, @"Trip"));
    Send(@"comparePanels:");
    UNTIL([said() isEqualToString:@"What is inside the folders on both sides (2) was not compared. Synchronizing does that."]);
    Send(@"comparePanels:");
    [app syncQuietly:YES];   // also by itself
    UNTIL(Sheet() != nil);
    grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(grid.rows.count == 1 && !grid.checked.count && [grid.told containsIndex:0]);
    CHECK([grid.rows[0] isEqual:(@[@"Trip", @"", @"differs inside: 2", @"folder", @""])] && !ButtonNamed(Sheet().contentView, @"Copy selected").enabled);
    CHECK([AllTexts(Sheet()) containsString:@"open with a double click"]);
    Shot(@"sync-inside");
    grid.opened(0);
    UNTIL([app.left.path isEqualToString:P(l, @"Trip")] && [app.right.path isEqualToString:P(r, @"Trip")] && Sheet() && ![AllTexts(Sheet()) containsString:@"Folders checked"]);
    grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(grid.rows.count == 1 && [grid.rows[0][0] isEqualToString:@"Day"]);
    grid.opened(0);
    UNTIL([app.left.path isEqualToString:P(l, @"Trip/Day")] && Sheet() && Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class] && ((MGGrid *)v).checked.count == 2; }));
    Press(@"Copy selected");
    UNTIL(Exists(P(r, @"Trip/Day/two.jpg")) && Exists(P(r, @"Trip/Day/three.jpg")) && !app.queue.busy);
    [app.left go:l]; [app.right go:r];
    UNTIL(Shows(app.left, @"Trip") && Shows(app.right, @"Trip"));
    Send(@"syncFolders:");
    UNTIL([said() isEqualToString:@"Both folders hold the same files."] && !Sheet());
    // A folder nobody may read, a link to the folder above, and one name for a file and a folder.
    chmod(P(r, @"Same").fileSystemRepresentation, 0);
    Send(@"syncFolders:");
    UNTIL(Sheet() != nil);
    grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK([grid.rows isEqual:(@[@[@"Same", @"", @"could not be checked", @"folder", @""]])]);
    CHECK(![AllTexts(Sheet()) containsString:@"open with a double click"]);
    grid.opened(0);
    CHECK(Sheet() != nil && [app.left.path isEqualToString:l]);
    Press(@"Cancel");
    chmod(P(r, @"Same").fileSystemRepresentation, 0755);
    for (NSString *side in @[l, r]) symlink("..", P(side, @"Same/up").fileSystemRepresentation);
    Send(@"syncFolders:");
    UNTIL(Sheet() && [AllTexts(Sheet()) containsString:@"In what was checked there are no differences."] && [AllTexts(Sheet()) containsString:@"Links to folders that were skipped: 1"]);
    Press(@"OK");
    put(P(l, @"kind"), @"1", 0);
    [fm createDirectoryAtPath:P(r, @"kind") withIntermediateDirectories:YES attributes:nil error:nil];
    Send(@"syncFolders:");
    UNTIL(Sheet() != nil);
    grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(grid.rows.count == 1 && [grid.rows[0][2] isEqualToString:@"a file on one side, a folder on the other"] && [grid.told containsIndex:0] && !grid.checked.count);
    CHECK([AllTexts(Sheet()) containsString:@"Links to folders that were skipped: 1"]);
    Press(@"Cancel");
    for (NSString *side in @[l, r]) { [fm removeItemAtPath:P(side, @"kind") error:nil]; [fm removeItemAtPath:P(side, @"Same/up") error:nil]; }
    // A long comparison shows how far it is, gives way to the result, and can be stopped.
    void (^over)(void) = [app syncProgress:^NSUInteger { return 1234; }];
    CHECK(!Sheet());
    UNTIL(Sheet() && [AllTexts(Sheet()) containsString:@"Folders checked: "]);
    Shot(@"sync-progress");
    over();
    UNTIL(!Sheet());
    over = [app syncProgress:^NSUInteger { return 1; }];
    UNTIL(Sheet() != nil);
    NSUInteger turn = app.syncTurn;
    Press(@"Cancel");
    UNTIL(!Sheet());
    CHECK(app.syncTurn == turn + 1 && !app.syncing);
    over();
    over = [app syncProgress:^NSUInteger { return 1; }];
    over();   // quicker than half a second: no window at all
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.7]];
    CHECK(!Sheet());
    [app.right go:b]; [app.left go:a];
    UNTIL(Shows(app.left, @"SyncL") && Shows(app.right, @"SyncR"));
    [fm removeItemAtPath:l error:nil]; [fm removeItemAtPath:r error:nil];
    UNTIL(!Shows(app.left, @"SyncL") && !Shows(app.right, @"SyncR"));
    [app.left focusList];
}

/// The keys of Windows and Linux, what a copy into the same folder makes, and files that a disk without a Trash keeps.
static void TestHabits(NSString *a) {
    NSFileManager *fm = NSFileManager.defaultManager;
    MGPanel *panel = app.left;
    [panel go:a];
    UNTIL([panel.path isEqualToString:a] && Shows(panel, @"one.txt"));
    [panel focusList];
    // Escape goes back from the list of all subfolders.
    Key('b', NSEventModifierFlagControl);
    UNTIL(panel.place.flat && Shows(panel, @"three.txt"));
    Key(27, 0);
    UNTIL(!panel.place.flat && !Shows(panel, @"three.txt"));
    Key('2', NSEventModifierFlagControl);
    CHECK(panel.sortKey == MGSortExtension);
    Key('1', NSEventModifierFlagControl);
    CHECK(panel.sortKey == MGSortName);
    NSInteger tabs = panel.tabCount;
    Key('t', NSEventModifierFlagControl);
    UNTIL(panel.tabCount == tabs + 1);
    Key('w', NSEventModifierFlagControl);
    UNTIL(panel.tabCount == tabs);
    Key('t', NSEventModifierFlagControl | NSEventModifierFlagShift);
    UNTIL(panel.tabCount == tabs + 1);
    [panel closeTabsExcept:0];
    for (NSArray *k in @[@[@"m", @YES, @"Rename many files"], @[@"f", @YES, @"Search files"], @[@"i", @NO, @"one.txt"]]) {
        [panel go:a];
        Select(panel, @[@"one.txt"]);
        Key([k[0] characterAtIndex:0], NSEventModifierFlagControl | ([k[1] boolValue] ? NSEventModifierFlagShift : 0));
        UNTIL([Sheet().title isEqualToString:k[2]]);
        Press([k[0] isEqualToString:@"m"] ? @"Cancel" : @"Close");
    }
    Key('m', NSEventModifierFlagControl);   // as in Total Commander
    UNTIL([Sheet().title isEqualToString:@"Rename many files"]);
    Press(@"Cancel");
    UNTIL(!Sheet());
    // One click beside the names of the path opens the field.
    [panel go:@"/usr"];
    UNTIL([panel.path isEqualToString:@"/usr"] && Shows(panel, @"lib"));
    MGPathBar *path = Find(panel, ^BOOL(NSView *v) { return [v isKindOfClass:MGPathBar.class]; });
    [app.window layoutIfNeeded];
    NSPoint at = [path convertPoint:NSMakePoint(NSMidX(path.bounds), NSMidY(path.bounds)) toView:nil];
    CHECK([app.window.contentView.superview hitTest:at] == path);
    // Straight to the view: a window that is not in front would take the click for itself.
    [path mouseUp:[NSEvent mouseEventWithType:NSEventTypeLeftMouseUp location:at modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime windowNumber:app.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:1]];
    CHECK([app.window.firstResponder isKindOfClass:NSText.class] && [((NSText *)app.window.firstResponder).string isEqualToString:@"/usr"]);
    [panel go:a];
    UNTIL([panel.path isEqualToString:a] && Shows(panel, @"one.txt"));
    [panel focusList];
    // Into the same folder: a copy with a number.
    [app transfer:@[P(a, @"one.txt")] to:a move:NO];
    UNTIL(Exists(P(a, @"one (1).txt")) && !app.queue.busy);
    // A new file does not hide behind one that is there.
    CHECK([Asked(@"newFile:", 0) isEqualToString:@"New file.txt"]);
    [@"" writeToFile:P(a, @"New file.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CHECK([Asked(@"newFile:", 0) isEqualToString:@"New file (1).txt"]);
    // Copies of what a search has found lie beside each original.
    MGPlace *found = [MGPlace path:a];
    found.found = @[[MGItem itemAtPath:P(a, @"one.txt")], [MGItem itemAtPath:P(a, @"deep/er/three.txt")]];
    [panel goTo:found select:nil];
    UNTIL(panel.place.found && Shows(panel, @"three.txt"));
    [panel selectMatching:^BOOL(MGItem *it) { return YES; }];
    Send(@"duplicate:");
    UNTIL(Exists(P(a, @"deep/er/three (1).txt")) && Exists(P(a, @"one (2).txt")));
    [fm removeItemAtPath:P(a, @"deep/er/three (1).txt") error:nil];
    [panel go:a];
    UNTIL(!panel.place.found && Shows(panel, @"one (2).txt"));
    // A disk without a Trash: a question, and only a yes deletes.
    Method trash = class_getClassMethod(MGFileOps.class, @selector(trash:error:)), has = class_getClassMethod(MGFileOps.class, @selector(hasTrash:));
    IMP trashes = method_setImplementation(trash, imp_implementationWithBlock(^NSString *(id me, NSString *p, NSError **e) { if (e) *e = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil]; return nil; }));
    IMP hases = method_setImplementation(has, imp_implementationWithBlock(^BOOL(id me, NSString *p) { return NO; }));
    for (NSString *answer in @[@"Cancel", @"Delete"]) {
        [panel focusList];
        Select(panel, @[@"one (1).txt", @"one (2).txt"]);
        Send(@"moveToTrash:");
        UNTIL(Sheet() != nil && ButtonNamed(Sheet().contentView, answer));
        CHECK(Exists(P(a, @"one (1).txt")) && [AllTexts(Sheet()) containsString:@"Trash"]);
        Press(answer);
        UNTIL(!Sheet());
    }
    UNTIL(!Exists(P(a, @"one (1).txt")) && !Exists(P(a, @"one (2).txt")));
    method_setImplementation(trash, trashes); method_setImplementation(has, hases);
    [fm removeItemAtPath:P(a, @"New file.txt") error:nil];
    UNTIL(!Shows(panel, @"New file.txt"));
}

/// The commands that no other test uses, each with its effect.
static void TestOtherCommands(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *a = P(left, @"Every"), *b = P(right, @"Every");
    void (^write)(NSString *, NSString *) = ^(NSString *path, NSString *text) { [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]; };
    NSString *(^read)(NSString *) = ^(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; };
    for (NSString *folder in @[P(a, @"deep/er"), P(a, @"Thing.app/Contents"), b]) [fm createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    write(P(a, @"one.txt"), @"same"); write(P(a, @"two.txt"), @"second"); write(P(a, @"deep/er/three.txt"), @"third");
    write(P(b, @"copy.txt"), @"same"); write(P(b, @"two.txt"), @"changed");
    void (^at)(NSString *, NSString *) = ^(NSString *l, NSString *r) {
        [app.right go:r]; [app.left go:l];
        [app.left focusList];
        UNTIL([app.left.path isEqualToString:l] && [app.right.path isEqualToString:r] && app.left.items.count > 1 && app.active == app.left);
    };
    __block NSString *said = @"";
    Method toast = class_getInstanceMethod(MGMain.class, @selector(toast:symbol:color:busy:));
    void (*speak)(id, SEL, NSString *, NSString *, NSColor *, BOOL) = (void *)method_getImplementation(toast);
    method_setImplementation(toast, imp_implementationWithBlock(^(id me, NSString *text, NSString *symbol, NSColor *color, BOOL busy) { said = text; speak(me, @selector(toast:symbol:color:busy:), text, symbol, color, busy); }));

    // Going around.
    at(a, b);
    Send(@"swapPanels:");
    UNTIL([app.left.path isEqualToString:b] && [app.right.path isEqualToString:a]);
    Send(@"swapPanels:");
    UNTIL([app.left.path isEqualToString:a] && [app.right.path isEqualToString:b]);
    Send(@"switchPanel:");
    CHECK(app.active == app.right);
    Send(@"switchPanel:");
    CHECK(app.active == app.left);
    Send(@"sameFolder:");
    UNTIL([app.right.path isEqualToString:a]);
    at(a, b);
    Select(app.left, @[@"deep"]);
    Send(@"openSelected:");
    UNTIL([app.left.path isEqualToString:P(a, @"deep")]);
    Send(@"goHome:");
    UNTIL([app.left.path isEqualToString:NSHomeDirectory()]);
    at(a, b);
    Select(app.left, @[@"Thing.app"]);
    Send(@"openPackage:");
    UNTIL([app.left.path isEqualToString:P(a, @"Thing.app")]);
    at(a, b);
    Send(@"newTab:");
    Send(@"previousTab:");
    CHECK(app.left.tabCount == 2);
    Send(@"nextTab:");
    Send(@"closeTab:");
    CHECK(app.left.tabCount == 1);
    TestTabs(a);
    at(a, b);
    Send(@"editPath:");
    NSText *typed = (NSText *)app.window.firstResponder;
    CHECK([typed isKindOfClass:NSText.class] && [typed.string isEqualToString:a]);
    [app.left focusList];
    Send(@"focusFilter:");
    CHECK([app.window.firstResponder isKindOfClass:NSText.class]);
    [app.left focusList];
    Send(@"toggleFlat:");
    UNTIL(Shows(app.left, @"three.txt"));
    Send(@"toggleFlat:");
    UNTIL(!Shows(app.left, @"three.txt"));
    Select(app.left, @[@"one.txt"]);
    Send(@"invertSelection:");
    CHECK(![[app.left.targets valueForKey:@"name"] containsObject:@"one.txt"] && [[app.left.targets valueForKey:@"name"] containsObject:@"two.txt"]);
    Send(@"refresh:");
    UNTIL(Shows(app.left, @"one.txt"));
    NSMenuItem *bookmark = [NSMenuItem new];
    bookmark.representedObject = b;
    [app performSelector:@selector(goBookmark:) withObject:bookmark];
    UNTIL([app.left.path isEqualToString:b]);

    // The clipboard. The tests have one of their own.
    at(a, b);
    Select(app.left, @[@"one.txt"]);
    Send(@"copy:");
    Send(@"switchPanel:");
    Send(@"paste:");
    UNTIL(Shows(app.right, @"one.txt") && Exists(P(a, @"one.txt")));
    Send(@"switchPanel:");
    Select(app.left, @[@"deep"]);
    Send(@"cut:");
    CHECK(Exists(P(a, @"deep")));
    Send(@"switchPanel:");
    Send(@"paste:");
    UNTIL(Exists(P(b, @"deep/er/three.txt")) && !Exists(P(a, @"deep")));
    UNTIL(Shows(app.right, @"deep") && !app.queue.busy);
    Select(app.right, @[@"deep"]);
    Send(@"copy:");
    Send(@"switchPanel:");
    Send(@"pasteMove:");
    UNTIL(Exists(P(a, @"deep/er/three.txt")) && !Exists(P(b, @"deep")));
    UNTIL(Shows(app.left, @"deep") && !app.queue.busy);

    // Tags are those of the Finder.
    Select(app.left, @[@"one.txt"]);
    NSMenuItem *tag = [NSMenuItem new];
    tag.tag = MGTagGreen;
    [app performSelector:@selector(setTag:) withObject:tag];
    NSNumber *label;
    [[NSURL fileURLWithPath:P(a, @"one.txt")] getResourceValue:&label forKey:NSURLLabelNumberKey error:nil];
    CHECK(label.integerValue == MGTagGreen);

    // A new file opens in the editor.
    Send(@"newFile:");
    Type(0, @"fresh.txt");
    Press(@"Create");
    UNTIL(Exists(P(a, @"fresh.txt")));
    NSWindow *(^editor)(void) = ^NSWindow * { for (NSWindow *w in NSApp.windows) if (w.visible && w != app.window && [w.title containsString:@"fresh.txt"]) return w; return nil; };
    UNTIL(editor() != nil);
    [editor() performClose:nil];
    UNTIL(!editor());
    [app.left focusList];

    // Parts, encryption, checksums.
    NSData *whole = [[@"" stringByPaddingToLength:3000000 withString:@"0123456789" startingAtIndex:0] dataUsingEncoding:NSUTF8StringEncoding];
    [whole writeToFile:P(a, @"whole.bin") atomically:NO];
    UNTIL(Shows(app.left, @"whole.bin"));
    Select(app.left, @[@"whole.bin"]);
    Send(@"splitFile:");
    Type(0, @"1");
    [((NSButton *)[Sheet() defaultButtonCell].controlView) performClick:nil];
    UNTIL(Shows(app.right, @"whole.bin.003"));   // the parts are in the other panel
    for (NSString *n in @[@"001", @"002", @"003"]) [fm moveItemAtPath:P(b, [@"whole.bin." stringByAppendingString:n]) toPath:P(a, [@"whole.bin." stringByAppendingString:n]) error:nil];
    UNTIL(Shows(app.left, @"whole.bin.003") && !Shows(app.right, @"whole.bin.001"));
    [fm removeItemAtPath:P(a, @"whole.bin") error:nil];
    UNTIL(!Shows(app.left, @"whole.bin"));
    Select(app.left, @[@"whole.bin.001"]);
    Send(@"joinFiles:");
    UNTIL([[NSData dataWithContentsOfFile:P(b, @"whole.bin")] isEqualToData:whole]);
    [fm removeItemAtPath:P(b, @"whole.bin") error:nil];
    [fm removeItemAtPath:P(a, @"whole.bin.002") error:nil];
    UNTIL(!Shows(app.left, @"whole.bin") && !Shows(app.left, @"whole.bin.002"));
    Select(app.left, @[@"whole.bin.001"]);
    Send(@"joinFiles:");
    UNTIL([said containsString:@"whole.bin.002"] || Sheet() != nil);
    if (Sheet()) { CHECK(Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue containsString:@"whole.bin.002"]; }) != nil); Press(@"OK"); }
    CHECK(!Exists(P(a, @"whole.bin")) && !Exists(P(b, @"whole.bin")));
    for (NSString *part in @[@"001", @"003"]) [fm removeItemAtPath:P(a, [@"whole.bin." stringByAppendingString:part]) error:nil];
    Select(app.left, @[@"two.txt"]);
    Send(@"encrypt:");
    Type(0, @"pass"); Press(@"Continue");
    Type(0, @"pass"); Press(@"Encrypt");
    UNTIL(Shows(app.left, @"two.txt.mgenc"));
    [fm removeItemAtPath:P(a, @"two.txt") error:nil];
    UNTIL(!Shows(app.left, @"two.txt"));
    Select(app.left, @[@"two.txt.mgenc"]);
    Send(@"decrypt:");
    Type(0, @"wrong"); Press(@"Decrypt");
    UNTIL([said containsString:@"Wrong password"] || Sheet() != nil);
    if (Sheet()) Press(@"OK");
    CHECK(!Exists(P(a, @"two.txt")));
    Select(app.left, @[@"two.txt.mgenc"]);
    Send(@"decrypt:");
    Type(0, @"pass"); Press(@"Decrypt");
    UNTIL([read(P(a, @"two.txt")) isEqualToString:@"second"]);
    Send(@"createManifest:");
    UNTIL(Shows(app.left, @"checksums.sha256"));
    for (NSString *answer in @[@"All files are intact.", @"Some files differ."]) {
        Select(app.left, @[@"checksums.sha256"]);
        Send(@"verifyManifest:");
        UNTIL(Sheet() != nil);
        CHECK(Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class] && [((NSTextField *)v).stringValue isEqualToString:answer]; }) != nil);
        if ([answer hasPrefix:@"Some"]) {   // which ones they are
            MGGrid *names = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
            CHECK(([names.rows isEqual:@[@[@"one.txt", @"changed"], @[@"fresh.txt", @"missing"]]]));
            Press(@"Copy");
            CHECK([[NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString] isEqualToString:@"one.txt\nfresh.txt"]);
        }
        Press([answer hasPrefix:@"Some"] ? @"Close" : @"OK");
        write(P(a, @"one.txt"), @"SAME");
        [fm removeItemAtPath:P(a, @"fresh.txt") error:nil];
    }
    write(P(a, @"one.txt"), @"same");
    TestSums(a);

    // Comparing.
    [app.left reload];
    UNTIL(Shows(app.left, @"two.txt") && Shows(app.right, @"two.txt"));
    Select(app.right, @[@"two.txt"]);
    Select(app.left, @[@"two.txt"]);
    Send(@"diffFiles:");
    UNTIL(Sheet() != nil);
    MGDiffView *diff = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGDiffView.class]; });
    UNTIL(diff.places == 1 && diff.place == 0);
    CHECK(diff.sideBySide && diff.removed == 1 && diff.added == 1 && [AllTexts(Sheet()) containsString:@"Lines that differ: 1"]);
    Press(@"Close");
    TestDifferences(a, b);
    TestSync(a, b, ^NSString * { return said; });
    Send(@"findDuplicates:");
    UNTIL(Sheet() != nil);
    MGGrid *grid = Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGGrid.class]; });
    CHECK(grid.rows.count == 3 && grid.checked.count == 2 && [grid.rows[0] count] == 5);   // one.txt here, one.txt and copy.txt there; the first one stays
    CHECK([AllTexts(Sheet()) containsString:@"Will be freed: 8 B"] && ButtonNamed(Sheet().contentView, @"Move checked to Trash").enabled);
    [grid.checked addIndexesInRange:NSMakeRange(0, 3)];
    grid.checkChanged();
    CHECK([AllTexts(Sheet()) containsString:@"Leave one copy"] && !ButtonNamed(Sheet().contentView, @"Move checked to Trash").enabled);
    Press(@"Close");
    Send(@"toggleAutoSync:");
    CHECK([app valueForKey:@"autoSync"] != nil);
    Send(@"toggleAutoSync:");
    CHECK([app valueForKey:@"autoSync"] == nil && [said isEqualToString:@"Automatic checking is off."]);

    TestHabits(a);
    at(a, b);
    // The list of files, in the place that the panel of macOS would name.
    Method ask = class_getInstanceMethod(NSSavePanel.class, @selector(beginSheetModalForWindow:completionHandler:)), url = class_getInstanceMethod(NSSavePanel.class, @selector(URL));
    IMP asks = method_setImplementation(ask, imp_implementationWithBlock(^(id me, NSWindow *w, void (^then)(NSModalResponse)) { then(NSModalResponseOK); }));
    IMP names = method_setImplementation(url, imp_implementationWithBlock(^NSURL *(id me) { return [NSURL fileURLWithPath:P(a, @"list.csv")]; }));
    Select(app.left, @[]);
    Send(@"exportList:");
    UNTIL([read(P(a, @"list.csv")) containsString:@"one.txt"]);
    method_setImplementation(ask, asks);
    method_setImplementation(url, names);

    // What other programs are asked for.
    __block NSArray *shown, *opened;
    Method reveal = class_getInstanceMethod(NSWorkspace.class, @selector(activateFileViewerSelectingURLs:));
    Method open = class_getInstanceMethod(NSWorkspace.class, @selector(openURLs:withApplicationAtURL:configuration:completionHandler:));
    IMP reveals = method_setImplementation(reveal, imp_implementationWithBlock(^(id me, NSArray *urls) { shown = urls; }));
    IMP opens = method_setImplementation(open, imp_implementationWithBlock(^(id me, NSArray *urls, NSURL *with, id how, id then) { opened = @[urls, with]; }));
    UNTIL(Shows(app.left, @"one.txt"));
    Select(app.left, @[@"one.txt"]);
    Send(@"revealInFinder:");
    CHECK([[shown.firstObject path] isEqualToString:P(a, @"one.txt")]);
    Send(@"terminalHere:");
    CHECK([[[opened.firstObject firstObject] path] isEqualToString:a] && [[opened.lastObject lastPathComponent] isEqualToString:@"Terminal.app"] && Exists([opened.lastObject path]));
    method_setImplementation(reveal, reveals);
    method_setImplementation(open, opens);

    // Themes: every one, and the switch between light and dark.
    NSString *before = MGTheme.current.name;
    for (NSString *name in MGTheme.names) {
        NSMenuItem *item = [NSMenuItem new];
        item.representedObject = name;
        [app performSelector:@selector(useTheme:) withObject:item];
        CHECK([MGTheme.current.name isEqualToString:name]);
    }
    // Back and forth between the last light and the last dark theme.
    [MGTheme use:@"Sepia"];
    [MGTheme use:@"Matrix"];
    Send(@"toggleDark:");
    CHECK([MGTheme.current.name isEqualToString:@"Sepia"]);
    Send(@"toggleDark:");
    CHECK([MGTheme.current.name isEqualToString:@"Matrix"]);
    for (NSString *key in @[@"lightTheme", @"darkTheme"]) [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
    Send(@"toggleDark:");
    CHECK([MGTheme.current.name isEqualToString:@"Light"]);
    [MGTheme use:before];
    // The panels are made anew. The way to another folder goes on, and the old panel has no say any more.
    @autoreleasepool {
        MGPanel *old = app.left;
        [old goTo:[MGPlace path:P(a, @"deep")] select:nil];
        [app rebuild];
        CHECK(app.left != old);
        [old reload];
        UNTIL([app.left.path isEqualToString:P(a, @"deep")]);
        [app.left go:b];
        UNTIL([app.left.path isEqualToString:b]);
        write(P(a, @"noise.txt"), @"x"); write(P(a, @"deep/noise.txt"), @"x");
        [old reload];
        Wait(0.5);
        CHECK([app.left.path isEqualToString:b]);
    }
    NSHashTable *panels = [NSHashTable weakObjectsHashTable];
    for (int i = 0; i < 5; i++) @autoreleasepool { [panels addObject:app.left]; [panels addObject:app.right]; [app rebuild]; Wait(0.1); }
    UNTIL(!panels.allObjects.count);   // nothing piles up in memory

    method_setImplementation(toast, (IMP)speak);
    [app.left go:left]; [app.right go:right];
    UNTIL([app.left.path isEqualToString:left] && [app.right.path isEqualToString:right]);
    [fm removeItemAtPath:a error:nil];
    [fm removeItemAtPath:b error:nil];
    UNTIL(!Shows(app.left, @"Every") && !Shows(app.right, @"Every"));
    [app.left focusList];
}

/// Every menu command has a method behind it.
static void TestMenus(NSMenu *menu) {
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) { TestMenus(item.submenu); continue; }
        if (!item.action) continue;
        BOOL ok = [app respondsToSelector:item.action] || [NSApp respondsToSelector:item.action] || [app.window respondsToSelector:item.action]
               || [NSTextView instancesRespondToSelector:item.action] || [@[@"saveDocument:", @"undo:", @"redo:"] containsObject:NSStringFromSelector(item.action)];
        if (!ok) printf("no method for %s\n", sel_getName(item.action));
        CHECK(ok);
    }
}

/// The colours of an active window, without taking the keyboard away from whoever is using the Mac.
static void LookActive(void) {
    IMP yes = imp_implementationWithBlock(^BOOL(id self) { return YES; });
    for (NSString *name in @[@"isKeyWindow", @"isMainWindow", @"hasKeyAppearance", @"hasMainAppearance", @"_hasActiveAppearance", @"_hasActiveControls"]) {
        Method m = class_getInstanceMethod(NSWindow.class, NSSelectorFromString(name));
        if (m) method_setImplementation(m, yes);
    }
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeMainNotification object:app.window];
    [NSNotificationCenter.defaultCenter postNotificationName:NSWindowDidBecomeKeyNotification object:app.window];
}

#include "GitWindows.inc"
#include "WebWindows.inc"
#include "Backups.inc"
#include "LogWindow.inc"

#pragma mark Languages

static NSTableView *TableIn(NSView *v) {
    if ([v isKindOfClass:NSTableView.class]) return (NSTableView *)v;
    for (NSView *child in v.subviews) { NSTableView *t = TableIn(child); if (t) return t; }
    return nil;
}

/// Reports every text under `v` that is cut, and every control that leaves its container.
static void CollectBarEnds(NSView *v, NSMutableSet *ends) {
    if (v.hiddenOrHasHiddenAncestor) return;
    if ([v isKindOfClass:MGProgressBar.class] && v.bounds.size.width > 100) [ends addObject:@(round(NSMaxX([v convertRect:v.bounds toView:nil])))];
    for (NSView *child in v.subviews) CollectBarEnds(child, ends);
}

static double Light(double v) { return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4); }

/// Every text of a window as it really appears on the screen: its letters against what is behind them.
/// The commonest colour is the background, and the one that differs most from it is the middle of a letter.
static void ReadTexts(NSView *v, NSBitmapImageRep *picture, NSMutableSet<NSString *> *seen, NSString *where) {
    if (v.hidden || v.alphaValue < 0.9) return;
    for (NSView *child in v.subviews) ReadTexts(child, picture, seen, where);
    NSString *text;
    NSRect place = v.bounds;
    if ([v isKindOfClass:NSTextField.class]) {
        NSTextField *f = (NSTextField *)v;
        text = f.stringValue;
        if (!f.enabled) return;
        place = [f.cell titleRectForBounds:place];
    } else if ([v isKindOfClass:NSTextView.class]) { text = ((NSTextView *)v).string; place = v.visibleRect; }
    else if ([v isKindOfClass:NSButton.class]) {
        NSButton *b = (NSButton *)v;
        if (!b.enabled) return;
        text = b.title;
        place = [b.cell titleRectForBounds:place];
    } else if ([v isKindOfClass:NSSegmentedControl.class] && ((NSControl *)v).enabled) text = [((NSSegmentedControl *)v) labelForSegment:0];
    else if ([v isKindOfClass:NSTableHeaderView.class]) text = @"column titles";
    if (![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) return;
    place = NSIntersectionRect(place, v.visibleRect);
    if (place.size.width < 6 || place.size.height < 6) return;
    NSRect r = [v convertRect:place toView:nil];
    double scale = picture.pixelsWide / v.window.frame.size.width;
    NSInteger x0 = MAX(0, (NSInteger)(r.origin.x * scale)), x1 = MIN(picture.pixelsWide, (NSInteger)(NSMaxX(r) * scale));
    NSInteger y0 = MAX(0, (NSInteger)((v.window.frame.size.height - NSMaxY(r)) * scale)), y1 = MIN(picture.pixelsHigh, (NSInteger)((v.window.frame.size.height - r.origin.y) * scale));
    // Messages of macOS are glass: what is behind them is the colour of a window.
    __block NSColor *glass;
    [v.effectiveAppearance performAsCurrentDrawingAppearance:^{ glass = [NSColor.windowBackgroundColor colorUsingColorSpace:NSColorSpace.sRGBColorSpace]; }];
    const double behind[3] = { glass.redComponent, glass.greenComponent, glass.blueComponent };
    NSCountedSet<NSNumber *> *colors = [NSCountedSet set];
    for (NSInteger y = y0; y < y1; y++) for (NSInteger x = x0; x < x1; x++) {
        NSUInteger p[5] = { 0 };
        [picture getPixel:p atX:x y:y];
        int first = picture.bitmapFormat & NSBitmapFormatAlphaFirst ? 1 : 0;
        NSUInteger alpha = picture.hasAlpha ? p[first ? 0 : 3] : 255;
        if (alpha < 255) for (int k = 0; k < 3; k++) p[first + k] = MIN(255, p[first + k] + (NSUInteger)((255 - alpha) * behind[k]));
        [colors addObject:@(p[first] >> 1 << 17 | p[first + 1] >> 1 << 9 | p[first + 2] >> 1 << 1)];
    }
    NSNumber *back;
    for (NSNumber *c in colors) if (!back || [colors countForObject:c] > [colors countForObject:back]) back = c;
    double (^luminance)(NSNumber *) = ^(NSNumber *c) { uint32_t k = c.unsignedIntValue; return 0.2126 * Light((k >> 16 & 255) / 255.0) + 0.7152 * Light((k >> 8 & 255) / 255.0) + 0.0722 * Light((k & 255) / 255.0); };
    double under = luminance(back), best = 1;
    for (NSNumber *c in colors) {
        double l = luminance(c);
        best = MAX(best, (MAX(l, under) + 0.05) / (MIN(l, under) + 0.05));
    }
    checks++;
    // Large letters need 3, all others 4.5.
    NSFont *font = [v respondsToSelector:@selector(font)] ? [(id)v font] : nil;
    double needs = font.pointSize >= 18 ? 3 : 4.5;
    if (best >= needs) return;
    failures++;
    NSString *line = [NSString stringWithFormat:@"%.1f  %s “%@” on %06x", best, object_getClassName(v), text.length > 60 ? [text substringToIndex:60] : text, back.unsignedIntValue];
    if ([seen containsObject:line]) return;
    [seen addObject:line];
    printf("UNREADABLE %s: %s\n", where.UTF8String, line.UTF8String);
}

static void CheckReadable(NSWindow *window, NSString *where) {
    static NSMutableSet<NSString *> *seen;
    seen = seen ?: [NSMutableSet set];
    Wait(0.35);   // the sheet has arrived
    [window displayIfNeeded];
    // A picture may be taken between two drawings, with a list still empty. A real fault is there the second time too.
    int before = failures;
    NSMutableSet *known = [seen mutableCopy];
    ReadTexts(window.contentView, PictureOf(window), seen, where);
    if (failures == before) return;
    failures = before;
    seen = known;
    puts("once more:");
    Wait(0.5);
    ReadTexts(window.contentView, PictureOf(window), seen, where);
}

/// What a screen reader says about a control. Nothing means that it can only be guessed.
static NSString *SpokenName(NSView *v) {
    id<NSAccessibility> e = [v isKindOfClass:NSControl.class] && ((NSControl *)v).cell ? (id)((NSControl *)v).cell : v;
    for (id one in @[v, e]) {
        id title = [one accessibilityTitleUIElement];
        for (NSString *name in @[[one accessibilityLabel] ?: @"", [one accessibilityTitle] ?: @"", [title respondsToSelector:@selector(stringValue)] ? [title stringValue] : @""]) if (name.length) return name;
    }
    return [e respondsToSelector:@selector(accessibilityPlaceholderValue)] ? [e accessibilityPlaceholderValue] : nil;
}

/// Everything that can be pressed, typed in or chosen from has a name for a screen reader.
static void CheckNames(NSView *v, NSString *where) {
    static NSMutableSet<NSString *> *seen;
    seen = seen ?: [NSMutableSet set];
    if (v.hidden) return;
    BOOL text = [v isKindOfClass:NSTextField.class], list = [v isKindOfClass:NSTableView.class], button = [v isKindOfClass:NSButton.class];
    // The bar between two panes, the numbers of lines and the strip of differences only help the mouse: keys do the same.
    static NSSet *aids;
    aids = aids ?: [NSSet setWithArray:MGWords(@"MGPanelSplit MGGitSplit MGGitBar MGNumbers MGDiffStrip MGWebPill")];
    BOOL own = [NSStringFromClass(v.class) hasPrefix:@"MG"] && ![aids containsObject:NSStringFromClass(v.class)] && ![v isKindOfClass:NSControl.class] && ![v isKindOfClass:NSText.class]
        && class_getMethodImplementation(v.class, @selector(mouseDown:)) != class_getMethodImplementation(NSView.class, @selector(mouseDown:));
    BOOL counts = button || list || own || (text && ((NSTextField *)v).editable) || [v isKindOfClass:NSSegmentedControl.class] || [v isKindOfClass:NSSlider.class] || [v isKindOfClass:NSStepper.class]
        || ([v isKindOfClass:NSTextView.class] && !((NSTextView *)v).fieldEditor) || [v isKindOfClass:NSProgressIndicator.class];
    if (counts) {
        checks++;
        NSString *name = SpokenName(v), *tip = v.toolTip ?: @"";
        // A name that macOS gives to a symbol by itself says what is drawn, not what it does.
        BOOL drawn = button && !((NSButton *)v).title.length && ![v isKindOfClass:NSPopUpButton.class];
        NSString *line = [NSString stringWithFormat:@"%s “%@”%@ tip “%@” %@%@", object_getClassName(v), name ?: @"", drawn ? @" (drawn)" : @"", tip, NSStringFromSize(v.frame.size), text ? [NSString stringWithFormat:@" value “%@”", ((NSTextField *)v).stringValue] : @""];
        if (getenv("MG_NAMES") && ![seen containsObject:line]) { [seen addObject:line]; printf("NAME %s: %s\n", where.UTF8String, line.UTF8String); }
        if (!name.length) { failures++; if (![seen containsObject:[line stringByAppendingString:@"!"]]) { [seen addObject:[line stringByAppendingString:@"!"]]; printf("NAMELESS %s: %s in %s\n", where.UTF8String, line.UTF8String, object_getClassName(v.superview)); } }
    }
    if (!list) for (NSView *sub in v.subviews) CheckNames(sub, where);
}

static void CheckFits(NSView *v, NSString *where) {
    static int depth;
    if (!depth) CheckNames(v, where);
    if (!depth) [v.window layoutIfNeeded];
    if (!depth && v == v.window.contentView && NSProcessInfo.processInfo.environment[@"MG_READ"]) CheckReadable(v.window, where);
    depth++;
    CheckFitsInside(v, where);
    depth--;
}
static void CheckFitsInside(NSView *v, NSString *where) {
    if (v.hidden || [v isKindOfClass:NSTextView.class]) return;
    CGFloat width = v.bounds.size.width, needs = 0;
    NSString *text;
    if ([v isKindOfClass:NSTableView.class]) {
        for (NSTableColumn *c in ((NSTableView *)v).tableColumns) {
            checks++;
            if (MGTitleWidth(c) - 6 > c.width + 1) { failures++; printf("CUT %s: column “%s”\n", where.UTF8String, c.title.UTF8String); }
        }
        NSTableView *t = (NSTableView *)v;
        if ([t.delegate isKindOfClass:MGSidebar.class])
            for (NSInteger row = 0; row < t.numberOfRows; row++) {
                NSView *cell = [t viewAtColumn:0 row:row makeIfNecessary:YES];
                [cell.superview layoutSubtreeIfNeeded];
                CheckFitsInside(cell, [where stringByAppendingString:@", sidebar"]);
            }
        if (![t.dataSource isKindOfClass:MGGrid.class]) return;   // a panel, whose file names may be long
        for (NSInteger row = 0; row < MIN(t.numberOfRows, 40); row++)
            for (NSInteger column = 0; column < t.numberOfColumns; column++) {
                NSTextField *f = [t viewAtColumn:column row:row makeIfNecessary:YES];
                if (![f isKindOfClass:NSTextField.class] || [f.stringValue containsString:@"/"] || f.stringValue.length == 64) continue;   // a path or a checksum may be shortened
                [f.superview layoutSubtreeIfNeeded];
                checks++;
                if (f.cell.cellSize.width > f.frame.size.width + 1) { failures++; printf("CUT %s: “%s” needs %.0f, has %.0f\n", where.UTF8String, f.stringValue.UTF8String, f.cell.cellSize.width, f.frame.size.width); }
            }
        return;
    }
    if ([v isKindOfClass:NSTextField.class]) {
        NSTextField *f = (NSTextField *)v;
        text = f.stringValue;
        if (f.editable) {
            text = f.placeholderString ?: @"";
            needs = [text sizeWithAttributes:@{ NSFontAttributeName: f.font }].width + 8;
            if ([v isKindOfClass:NSSearchField.class]) needs += 24;
        } else if (f.cell.wraps) {
            if ([f.cell cellSizeForBounds:NSMakeRect(0, 0, width, 1e4)].height > f.bounds.size.height + 1) needs = 1e4;
        } else needs = f.cell.cellSize.width;
    } else if ([v isKindOfClass:NSButton.class]) {
        text = ((NSButton *)v).title;
        if (text.length) needs = [v.superview isKindOfClass:MGButtonBar.class] ? ((NSButton *)v).attributedTitle.size.width + 6 : v.intrinsicContentSize.width;
    } else if ([v isKindOfClass:NSSegmentedControl.class]) {
        text = @"segments";
        if (((NSSegmentedControl *)v).segmentCount) needs = v.intrinsicContentSize.width;
    }
    if (text.length) {
        checks++;
        NSRect inWindow = [v convertRect:v.bounds toView:nil];
        NSRect room = v.window.contentView.frame;
        BOOL outside = NSMinX(inWindow) < NSMinX(room) - 1 || NSMaxX(inWindow) > NSMaxX(room) + 1;
        if (needs > width + 1 || outside) {
            failures++;
            printf("CUT %s: “%s” needs %.0f, has %.0f%s\n", where.UTF8String, text.UTF8String, needs, width, outside ? ", outside the window" : "");
        }
    }
    for (NSView *child in v.subviews) CheckFitsInside(child, where);
}

/// Lines of the transfer queue in every state, with invented jobs.
static NSArray<MGJob *> *ShowTransfers(void);
static void EndTransfers(NSArray<MGJob *> *jobs);

/// The bar about a new version, without a server.
static void PretendUpdate(MGUpdateState state) {
    MGRelease *r = [MGRelease new];
    [r setValue:@"3.2" forKey:@"version"];
    [r setValue:[NSURL URLWithString:@"https://github.com/MarGib/MarGib-Files/releases"] forKey:@"page"];
    [MGUpdate.shared setValue:r forKey:@"found"];
    [MGUpdate.shared setValue:@(state) forKey:@"state"];
    [MGUpdate.shared setValue:@0.42 forKey:@"fraction"];
    [(MGUpdateBar *)[app valueForKey:@"updateBar"] update];
    [app.window layoutIfNeeded];
}

/// The bar stays until it is used, and a restart waits for copying, tasks and open questions.
static void TestUpdate(void) {
    MGUpdate *update = MGUpdate.shared;
    MGUpdateBar *bar = [app valueForKey:@"updateBar"];
    [app performSelector:@selector(followUpdates)];
    CHECK(bar.hidden);
    PretendUpdate(MGUpdateAvailable);
    CHECK(!bar.hidden && !ButtonNamed(bar, @"Update and Restart").hidden);
    [app rebuild];   // another theme or language
    bar = [app valueForKey:@"updateBar"];
    CHECK(!bar.hidden && !ButtonNamed(bar, @"Update and Restart").hidden && ButtonNamed(bar, @"Cancel").hidden);
    // Asked from the Help menu: newest, a newer one, no network. Each has a clear answer, and only one at a time.
    CHECK([NSApp.helpMenu indexOfItemWithTarget:nil andAction:@selector(checkForUpdates:)] >= 0);
    __block NSError *trouble;
    __block MGUpdateState answer = MGUpdateNone;
    __block int asked = 0, installed = 0;
    Method look = class_getInstanceMethod(MGUpdate.class, @selector(check:)), take = class_getInstanceMethod(MGUpdate.class, @selector(install));
    IMP looks = method_setImplementation(look, imp_implementationWithBlock(^(id me, void (^done)(NSError *)) {
        asked++;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_main_queue(), ^{
            PretendUpdate(answer);
            if (answer == MGUpdateNone) [me setValue:nil forKey:@"found"];
            done(trouble);
        });
    }));
    IMP takes = method_setImplementation(take, imp_implementationWithBlock(^(id me) { installed++; }));
    NSString *(^says)(void) = ^{ UNTIL(Sheet() != nil); NSMutableString *all = [NSMutableString string]; Find(Sheet().contentView, ^BOOL(NSView *v) { if ([v isKindOfClass:NSTextField.class]) [all appendFormat:@"%@|", ((NSTextField *)v).stringValue]; return NO; }); return (NSString *)all; };
    Send(@"checkForUpdates:"); Send(@"checkForUpdates:");
    CHECK([says() containsString:@"You have the newest version, "] && asked == 1);
    Press(@"OK"); UNTIL(!Sheet());
    answer = MGUpdateAvailable;
    Send(@"checkForUpdates:");
    CHECK([says() containsString:@"MarGib Files 3.2 is available."]);
    Press(@"Not Now"); UNTIL(!Sheet());
    CHECK(!installed && ![[app valueForKey:@"updateBar"] isHidden]);
    Send(@"checkForUpdates:");
    says();
    Press(@"Update and Restart");
    UNTIL(installed == 1);
    trouble = [NSError errorWithDomain:@"test" code:1 userInfo:@{ NSLocalizedDescriptionKey: L(@"New versions cannot be checked now. Try again later.") }];
    Send(@"checkForUpdates:");
    CHECK([says() containsString:@"New versions cannot be checked now"] && [says() containsString:@"Check the internet connection."]);
    Press(@"OK"); UNTIL(!Sheet());
    method_setImplementation(look, looks);
    // Several places: a window at once, a line for each, the highest version chosen until the user takes another one.
    trouble = nil;
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"updateFromGitHub"];
    MGUpdateOffer *(^offer)(NSString *, BOOL, BOOL, NSString *) = ^(NSString *name, BOOL waiting, BOOL answered, NSString *version) {
        MGUpdateOffer *o = [MGUpdateOffer new];
        MGUpdatePlace *p = [MGUpdatePlace own:@"/nowhere"];
        MGRelease *r = version ? [MGRelease new] : nil;
        [p setValue:name forKey:@"name"];
        [r setValue:version forKey:@"version"];
        [o setValue:p forKey:@"place"]; [o setValue:@(waiting) forKey:@"waiting"]; [o setValue:@(answered) forKey:@"answered"]; [o setValue:r forKey:@"newest"];
        return o;
    };
    __block void (^step)(NSArray *);
    Method many = class_getInstanceMethod(MGUpdate.class, @selector(checkEach:then:)), choose = class_getInstanceMethod(MGUpdate.class, @selector(install:of:));
    IMP manys = method_setImplementation(many, imp_implementationWithBlock(^(id me, void (^each)(NSArray *), id then) { step = each; each(@[offer(@"Own server", YES, NO, nil), offer(@"Author’s server", YES, NO, nil), offer(@"GitHub", YES, NO, nil)]); }));
    __block NSString *took;
    IMP chooses = method_setImplementation(choose, imp_implementationWithBlock(^(id me, MGRelease *r, NSArray *offers) { took = r.version; }));
    NSButton *(^line)(NSString *) = ^NSButton *(NSString *part) { return Find(Sheet().contentView, ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title containsString:part]; }); };
    Send(@"checkForUpdates:"); Send(@"checkForUpdates:");
    CHECK([says() containsString:@"Looking for a new version…"] && !ButtonNamed(Sheet().contentView, @"Update and Restart").enabled && line(@"GitHub: …"));
    NSArray *two = @[offer(@"Own server", NO, YES, @"98.0"), offer(@"Author’s server", YES, NO, nil), offer(@"GitHub", NO, NO, nil)];
    step(two);
    CHECK([says() containsString:@"Choose the version to install:"] && line(@"98.0   Own server").state && ButtonNamed(Sheet().contentView, @"Update and Restart").enabled && !line(@"GitHub: no answer").enabled);
    two = @[two[0], offer(@"Author’s server", NO, YES, @"99.1"), offer(@"GitHub", NO, YES, @"1.0")];
    step(two);   // a higher one comes later
    CHECK(line(@"99.1   Author’s server").state && !line(@"98.0").state && !line(@"1.0   GitHub: not newer than yours").enabled);
    CheckFits(Sheet().contentView, @"choice of versions");
    ShotOf(Sheet(), @"update-choice");
    [line(@"98.0") performClick:nil];
    step(two);   // the choice of the user stays
    CHECK(line(@"98.0").state && !line(@"99.1").state);
    Press(@"Update and Restart"); UNTIL(!Sheet());
    CHECK([took isEqualToString:@"98.0"]);
    Send(@"checkForUpdates:");
    step(@[offer(@"Own server", NO, YES, @"1.0"), offer(@"GitHub", NO, YES, nil)]);
    CHECK([says() containsString:@"You have the newest version, "] && !ButtonNamed(Sheet().contentView, @"Update and Restart").enabled);
    step(@[offer(@"Own server", NO, NO, nil), offer(@"GitHub", NO, NO, nil)]);
    CHECK([says() containsString:@"New versions cannot be checked now"]);
    Press(@"Not Now"); UNTIL(!Sheet());
    // The bar opens it only when there is something to choose.
    installed = 0;
    PretendUpdate(MGUpdateAvailable);
    bar = [app valueForKey:@"updateBar"];
    [update setValue:@[offer(@"Own server", NO, YES, @"98.0"), offer(@"GitHub", NO, YES, @"98.0")] forKey:@"offers"];
    [ButtonNamed(bar, @"Update and Restart") performClick:nil];
    CHECK(installed == 1 && !Sheet());
    [update setValue:two forKey:@"offers"];
    [ButtonNamed(bar, @"Update and Restart") performClick:nil];
    CHECK([says() containsString:@"Choose the version to install:"] && installed == 1 && line(@"99.1").state);
    Press(@"Not Now"); UNTIL(!Sheet());
    [update setValue:nil forKey:@"offers"];
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"updateFromGitHub"];
    method_setImplementation(many, manys);
    method_setImplementation(choose, chooses);
    method_setImplementation(take, takes);
    PretendUpdate(MGUpdateAvailable);
    __block int ended = 0;
    void (^quit)(void) = update.quit;
    update.quit = ^{ ended++; };
    // Here the program is no .app, so replacing it is refused with an explanation.
    [ButtonNamed(bar, @"Update and Restart") performClick:nil];
    UNTIL(Sheet() != nil);
    CHECK(update.state == MGUpdateAvailable && !ended && ![[app valueForKey:@"idle"] boolValue]);
    [update performSelector:@selector(restartWhenIdle)];
    CHECK(update.state == MGUpdateWaiting && !ButtonNamed(bar, @"Cancel").hidden);
    Wait(0.8);
    CHECK(!ended);
    MGEndSheet(Sheet());
    UNTIL(Sheet() == nil);
    NSArray<MGJob *> *jobs = ShowTransfers();
    ended = 0;
    [update performSelector:@selector(restartWhenIdle)];
    Wait(1.2);
    CHECK(!ended && update.state == MGUpdateWaiting);
    EndTransfers(jobs);
    UNTIL(ended == 1);
    CHECK(update.state == MGUpdateReady);
    ended = 0;
    [app run:@"Task" work:^NSString *(NSError **e) { [NSThread sleepForTimeInterval:1]; return @"Done"; }];
    [update performSelector:@selector(restartWhenIdle)];
    CHECK(!ended && update.state == MGUpdateWaiting);
    [ButtonNamed(bar, @"Cancel") performClick:nil];
    Wait(1.5);
    CHECK(!ended && update.state == MGUpdateAvailable);
    update.quit = quit;
    PretendUpdate(MGUpdateNone);
    CHECK(bar.hidden);
}

static NSArray<MGJob *> *ShowTransfers(void) {
    NSArray<MGJob *> *jobs = @[[MGJob new], [MGJob new], [MGJob new]];
    MGQueue *queue = [app valueForKey:@"queue"];
    for (NSUInteger i = 0; i < jobs.count; i++) {
        MGJob *job = jobs[i];
        job.title = [NSString stringWithFormat:@"%@ %@ → %@", i ? L(@"Copy:") : L(@"Move:"), @[@"Photos", @"Interview.mov", @"Music"][i], @"Backup"];
        job.moves = !i;
        job.current = @[@"IMG_4.jpg", @"Interview.mov", @"Theme.m4a"][i];
        job.totalBytes = (int64_t[]){ 9663676416, 1610612736, 268435456 }[i];
        job.doneBytes = (int64_t[]){ 0, 499289948, 268435456 }[i];
        job.totalFiles = (NSInteger[]){ 4312, 1, 38 }[i];
        job.doneFiles = i == 2 ? 38 : 0;
        [queue add:job];
    }
    Wait(0.5);
    jobs[1].fraction = 0.31;
    [jobs[1] togglePause];
    jobs[2].state = MGJobDone;
    for (int i = 1; i <= 24; i++) {
        jobs[0].doneBytes = (int64_t)((i * 1.3 + sin(i * 0.8)) * 201326592);
        jobs[0].doneFiles = 4312 * jobs[0].doneBytes / jobs[0].totalBytes;
        jobs[0].fraction = (double)jobs[0].doneBytes / jobs[0].totalBytes;
        Wait(0.08);
    }
    return jobs;
}

static void EndTransfers(NSArray<MGJob *> *jobs) {
    for (MGJob *job in jobs) { [job cancel]; job.state = MGJobCancelled; }
    NSButton *clear = Find([app valueForKey:@"queue"], ^BOOL(NSView *v) { return [v isKindOfClass:NSButton.class] && [((NSButton *)v).title isEqualToString:L(@"Clear finished")]; });
    Wait(0.3);
    [clear performClick:nil];
    UNTIL([[app valueForKey:@"queue"] isHidden]);
}

/// Opens every window in one language and looks for texts that do not fit.
/// Every page of the manual: all commands and pictures exist, no title is cut, nothing is wider than the page.
/// The title of the page is not under the title bar of the window.
static BOOL AtTop(MGHelp *help) {
    NSRect page = [help.text convertRect:help.text.bounds toView:nil];
    return fabs(NSMaxY(page) - NSMaxY(help.window.contentLayoutRect)) < 1;
}

static void TestHelp(NSString *code) {
    Send(@"help:");
    NSWindow *w = WindowTitled(L(@"MarGib Files Help"));
    MGHelp *help = w.windowController;
    CHECK(w.visible && help.found.count > 20 && help.found.count == MGHelp.topics.count);
    NSClipView *clip = help.text.enclosingScrollView.contentView;
    CHECK(clip.contentInsets.top > 20 && AtTop(help));
    Wait(0.3);
    CHECK(AtTop(help));
    [w setContentSize:NSMakeSize(1040, 720)];
    NSTableView *table = TableIn(w.contentView);
    for (MGTopic *t in help.found) {
        help.shown = t;
        for (NSString *name in t.unknown) printf("%s, help %s: unknown %s\n", code.UTF8String, t.ident.UTF8String, name.UTF8String);
        CHECK(!t.unknown.count && t.lines.count > 1 && MGSymbol(t.symbol, nil));
        CHECK(![help.text.string containsString:@"**"] && ![help.text.string containsString:@"`"]);
        NSLayoutManager *layout = help.text.layoutManager;
        [layout ensureLayoutForTextContainer:help.text.textContainer];
        CHECK([layout usedRectForTextContainer:help.text.textContainer].size.width <= help.text.textContainer.size.width + 1);
        CHECK(help.text.frame.size.height > 300 && AtTop(help));
        if (NSProcessInfo.processInfo.environment[@"MG_SHOTS"]) for (int part = 0; part < 6; part++) {
            [help.text scrollPoint:NSMakePoint(0, part * 660)];
            ShotOf(w, [NSString stringWithFormat:@"%@-help-%@-%d", code, t.ident, part]);
            if ((part + 1) * 660 > help.text.frame.size.height) break;
        }
    }
    for (NSInteger row = 0; row < table.numberOfRows; row++) {
        NSView *cell = [table viewAtColumn:0 row:row makeIfNecessary:YES];
        [cell layoutSubtreeIfNeeded];
        NSTextField *f = Find(cell, ^BOOL(NSView *v) { return [v isKindOfClass:NSTextField.class]; });
        checks++;
        if (f.cell.cellSize.width > f.frame.size.width + 1) { failures++; printf("CUT %s, help: “%s” needs %.0f, has %.0f\n", code.UTF8String, f.stringValue.UTF8String, f.cell.cellSize.width, f.frame.size.width); }
    }
    help.search.stringValue = @"zip";
    [(id<NSControlTextEditingDelegate>)help controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:help.search]];
    CHECK(help.found.count && help.found.count < 15 && [help.shown.ident isEqualToString:@"zip"]);
    help.search.stringValue = @"qqqq";
    [(id<NSControlTextEditingDelegate>)help controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:help.search]];
    CHECK(help.found.count == 0);
    [MGHelp open:@"about"];
    CHECK(help.search.stringValue.length == 0 && [help.shown.ident isEqualToString:@"about"] && [help.text.string containsString:@"Mariusz Gibki"]);
    [w performClose:nil];
    UNTIL(!w.visible);
}

static void TestLanguage(NSString *code) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm copyItemAtPath:P(left, @"notes.txt") toPath:P(right, @"notes.txt") error:nil];
    [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-1e5] } ofItemAtPath:P(right, @"notes.txt") error:nil];
    [MGPack pack:@[P(left, @"Photos")] to:P(left, @"photos.zip") format:MGPackZip strength:MGPackNormal password:nil moved:nil skipped:nil error:nil];
    WriteTone(P(left, @"tone.wav"));
    // Everything that these windows can say: a file of the same date but another size, a hidden one, texts that differ.
    [@"one\ntwo\nthree\n" writeToFile:P(left, @"aaa.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [@"one\n2\nthree\n" writeToFile:P(right, @"aaa.txt") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [@"." writeToFile:P(left, @".hidden") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    for (NSString *folder in @[left, right]) [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSinceNow:-2e5] } ofItemAtPath:P(folder, @"aaa.txt") error:nil];
    MGSite *site = [MGSite new];
    site.name = @"Build server"; site.protocol = @"SFTP"; site.host = @"build.example.com"; site.user = @"alex"; site.path = @"/"; site.port = 22;
    MGSite.saved = @[site];
    // Files selected in the left panel, command, key of the button that closes its window.
    NSArray<NSArray *> *dialogs = @[
        @[@[], @"siteManager:", @"Cancel"], @[@[], @"macros:", @"Close"], @[@[], @"shortcuts:", @"Close"], @[@[], @"search:", @"Close"],
        @[@[@"notes.txt", @"zażółć.txt"], @"multiRename:", @"Cancel"], @[@[], @"syncFolders:", @"Cancel"], @[@[@"photos.zip", @"notes.txt"], @"pack:", @"Cancel"],
        @[@[@"notes.txt"], @"copyToOther:", @"Cancel"], @[@[@"notes.txt"], @"deleteForever:", @"Cancel"], @[@[@"notes.txt"], @"rename:", @"Cancel"],
        @[@[@"notes.txt"], @"encrypt:", @"Cancel"], @[@[@"notes.txt"], @"splitFile:", @"Cancel"], @[@[], @"selectPattern:", @"Cancel"], @[@[], @"deselectPattern:", @"Cancel"], @[@[], @"connectSMB:", @"Cancel"],
        @[@[@"aaa.txt"], @"diffFiles:", @"Close"], @[@[@"aaa.txt"], @"checksums:", @"Close"], @[@[@"aaa.txt", @"zażółć.txt"], @"checksums:", @"Close"], @[@[@"aaa.txt"], @"metadata:", @"Close"], @[@[], @"findDuplicates:", @"Close"],
    ];
    MGLanguage.current = code;
    NSString *theme = NSProcessInfo.processInfo.environment[@"MG_READ"];
    if (theme) {
        [MGTheme use:theme];
        [app rebuild];
        if ([theme isEqualToString:@"System"]) printf("the Mac is %s\n", [app.window.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] == NSAppearanceNameAqua ? "light" : "dark");
    }
    if (NSProcessInfo.processInfo.environment[@"MG_HELP_THEME"]) { [MGTheme use:NSProcessInfo.processInfo.environment[@"MG_HELP_THEME"]]; [app rebuild]; LookActive(); TestHelp(code); return; }   // only the manual, in this theme
    CHECK([MGLanguage.current isEqualToString:code] && ([code isEqualToString:@"en"] || ![L(@"Cancel") isEqualToString:@"Cancel"]));
    for (NSNumber *width in @[@(app.window.contentMinSize.width), @960, @1240]) {
        NSString *where = [NSString stringWithFormat:@"%@, main window %@", code, width];
        [app.window setContentSize:NSMakeSize(width.doubleValue, 640)];
        [app rebuild];
        app.showsCommandLine = width.intValue != 960;
        UNTIL([app.left.path isEqualToString:left] && Shows(app.left, @"tone.wav") && app.right.items.count > 1);
        Wait(0.1);
        [app.window layoutIfNeeded];   // a path that has just been replaced gets its sizes before it is drawn
        CheckFits(app.window.contentView, where);
        Shot([NSString stringWithFormat:@"%@-main-%@", code, width]);
        NSArray<MGJob *> *jobs = ShowTransfers();
        [app.window layoutIfNeeded];
        CheckFits(app.window.contentView, [where stringByAppendingString:@", transfers"]);
        NSMutableSet *ends = [NSMutableSet set];   // the bars of running, paused and finished jobs end at one line
        CollectBarEnds(app.window.contentView, ends);
        CHECK(ends.count == 1);
        Shot([NSString stringWithFormat:@"%@-transfers-%@", code, width]);
        EndTransfers(jobs);
        for (MGUpdateState state = MGUpdateReady; state > MGUpdateNone; state--) {
            PretendUpdate(state);
            CheckFits(app.window.contentView, [where stringByAppendingFormat:@", update %ld", state]);
            NSButton *press = ButtonNamed([app valueForKey:@"updateBar"], state == MGUpdateAvailable || state == MGUpdateReady ? L(@"Update and Restart") : L(@"Cancel"));
            CHECK(press && !press.hiddenOrHasHiddenAncestor);
        }
        Shot([NSString stringWithFormat:@"%@-update-%@", code, width]);
        PretendUpdate(MGUpdateNone);
        NSString *longest = L(@"Every 60 s the panels are compared; copying always waits for your decision.");
        [app toast:longest];
        [app.window layoutIfNeeded];
        CheckFits(app.window.contentView, [where stringByAppendingString:@", message"]);
        if (width.intValue == 960) Shot([code stringByAppendingString:@"-message"]);
        for (NSString *key in @[@"Copy", @"Move", @"Delete"]) {
            NSButton *button = Find(app.window.contentView, ^BOOL(NSView *v) { return [v isKindOfClass:MGKeyButton.class] && [v.accessibilityLabel isEqualToString:L(key)]; });
            CHECK(button && !button.hidden);
        }
        for (MGPanel *panel in @[app.left, app.right]) {   // names, types, sizes and dates are visible even in the smallest window
            NSTableView *table = TableIn(panel);
            CHECK(table && NSMaxX([table rectOfColumn:3]) <= table.enclosingScrollView.contentView.bounds.size.width + 1);
        }
    }
    if (!MGDirectory.hasFullAccess) {
        [NSFileManager.defaultManager createDirectoryAtPath:P(NSHomeDirectory(), @"Desktop") withIntermediateDirectories:YES attributes:nil error:nil];
        dispatch_semaphore_t stop = dispatch_semaphore_create(0);
        [app askForFolders:DemoFolders() now:NO read:^BOOL(NSString *path) {   // `read` also keeps System Settings closed
            if ([path hasSuffix:@"Downloads"]) dispatch_semaphore_wait(stop, DISPATCH_TIME_FOREVER);
            return path.length > 1 && ![path hasSuffix:@"Documents"];
        } then:nil];
        UNTIL(Sheet() != nil);
        [Sheet() layoutIfNeeded];
        CheckFits(Sheet().contentView, [code stringByAppendingString:@", access"]);
        [ButtonNamed(Sheet().contentView, L(@"Open Settings")) performClick:nil];
        [Sheet() layoutIfNeeded];
        CheckFits(Sheet().contentView, [code stringByAppendingString:@", access away"]);
        Shot([code stringByAppendingString:@"-access-away"]);
        [ButtonNamed(Sheet().contentView, L(@"Allow Folders")) performClick:nil];
        Wait(0.3);
        [Sheet() layoutIfNeeded];
        CheckFits(Sheet().contentView, [code stringByAppendingString:@", access asking"]);
        Shot([code stringByAppendingString:@"-access"]);
        dispatch_semaphore_signal(stop);
        UNTIL(!ButtonNamed(Sheet().contentView, L(@"Allow Folders")));
        [Sheet() layoutIfNeeded];
        CheckFits(Sheet().contentView, [code stringByAppendingString:@", access refused"]);
        Shot([code stringByAppendingString:@"-access-refused"]);
        Press(L(@"Close"));
        UNTIL(Sheet() == nil);
        MGDirectory.allowedFolders = NSSet.set;
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"access"];
    }
    NSPanel *guide = [MGAccessGuide guide];
    [guide.contentView layoutSubtreeIfNeeded];
    CheckFits(guide.contentView, [code stringByAppendingString:@", access guide"]);
    if (NSProcessInfo.processInfo.environment[@"MG_SHOTS"]) {
        [guide orderFrontRegardless];
        ShotOf(guide, [code stringByAppendingString:@"-guide"]);
    }
    [guide close];
    MGDemoPhone *phone = [MGDemoPhone new];
    EachPhonePage(phone, ^(NSWindow *w, NSString *name) {
        [w layoutIfNeeded];
        CheckFits(w.contentView, [NSString stringWithFormat:@"%@, %@", code, name]);
        CHECK(w.frame.size.height < 760);
        if (NSProcessInfo.processInfo.environment[@"MG_SHOTS"]) ShotOf(w, [NSString stringWithFormat:@"%@-%@", code, name]);
    });
    // The smallest text window: reading, then writing with everything open.
    NSWindow *reader = TextWindow(P(left, @"notes.txt"), NO);
    [reader setContentSize:reader.contentMinSize];
    [reader layoutIfNeeded];
    CheckFits(reader.contentView, [code stringByAppendingString:@", text"]);
    CheckFits(reader.titlebarAccessoryViewControllers.firstObject.view, [code stringByAppendingString:@", text title"]);
    [(MGEditor *)reader.windowController edit:nil];
    [(MGEditor *)reader.windowController showBar:YES];
    [[reader.windowController valueForKey:@"what"] setStringValue:@"e"];
    [(MGEditor *)reader.windowController search:YES];
    [[reader.windowController valueForKey:@"listed"] performClick:nil];
    [reader.windowController note:[NSString stringWithFormat:L(@"This is not correct JSON: line %lu, column %lu."), 12345ul, 100ul] bad:YES];
    [reader layoutIfNeeded];
    CheckFits(reader.contentView, [code stringByAppendingString:@", editor"]);
    CheckFits(reader.titlebarAccessoryViewControllers.firstObject.view, [code stringByAppendingString:@", editor title"]);
    ShotOf(reader, [code stringByAppendingString:@"-editor"]);
    for (NSMenu *menu in @[[reader.windowController lookMenu], [reader.windowController tidyMenu], [reader.windowController encodingMenu]])
        for (NSMenuItem *item in menu.itemArray) CHECK(item.separatorItem || item.title.length > 1);
    Drop(reader);
    for (NSArray *d in dialogs) {
        if ([d[1] isEqualToString:@"diffFiles:"]) Select(app.right, d[0]);
        [d[0] count] ? Select(app.left, d[0]) : [app.left focusList];
        Send(d[1]);
        UNTIL(Sheet() != nil);
        [Sheet() layoutIfNeeded];
        NSString *where = [NSString stringWithFormat:@"%@, %@", code, d[1]];
        CheckFits(Sheet().contentView, where);
        CHECK(Sheet().frame.size.width <= app.window.frame.size.width);
        Shot([[where stringByReplacingOccurrencesOfString:@", " withString:@"-"] stringByReplacingOccurrencesOfString:@":" withString:@""]);
        Press(L(d[2]));
        UNTIL(Sheet() == nil);
    }
    TestLookWords(code);
    TestPackedWords(code);
    TestGitWords(code);
    TestHandyWords(code);
    TestBackupWords(code);
    TestLogWords(code);
    TestHelp(code);
    Send(@"settings:");
    [Settings() layoutIfNeeded];
    CheckFits(Settings().contentView, [code stringByAppendingString:@", settings"]);
    CHECK(Settings().contentView.fittingSize.height <= Settings().contentView.frame.size.height + 1);
    Shot([code stringByAppendingString:@"-settings"]);
    CloseSettings();
    NSString *film = P(home, @"Film.mp4");
    if (!Exists(film)) {
        MakeFilm(film, 400);
        [[NSString stringWithFormat:@"{0}{99999}%@", @"Pierwsza linijka napisów|i druga, trochę dłuższa od pierwszej"] writeToFile:P(home, @"Film.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    }
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"played"];
    for (NSString *state in @[@"playing", @"cloud", @"refused"]) {
        NSString *path = [state isEqualToString:@"refused"] ? P(home, @"Bad.mkv") : film;
        if (!Exists(path)) [@"-" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [MGLook open:path];
        __block NSWindow *window;
        UNTIL((window = WindowTitled(path.lastPathComponent)) != nil);
        MGLook *look = window.windowController;
        MGPlayer *p = PlayerOf(window);
        if (path != film) UNTIL(look.message != nil);
        else UNTIL([[p valueForKey:@"ready"] boolValue] && [[p valueForKey:@"cues"] count]);
        if ([state isEqualToString:@"playing"]) { [p seekTo:150 exact:YES]; [p peek:0.3]; }
        if ([state isEqualToString:@"cloud"]) {
            [look performSelector:@selector(waitForCloud)];
            [look setValue:@(CFAbsoluteTimeGetCurrent() + 1000) forKey:@"lastTime"];   // no look at the file, which is here
            NSProgress *fake = [NSProgress progressWithTotalUnitCount:10134013883];
            fake.completedUnitCount = 5930000000;
            [look setValue:fake forKey:@"download"];
            [look setValue:@31457280 forKey:@"speedNow"];
            [look performSelector:@selector(showDownload)];
        }
        [window setContentSize:NSMakeSize(760, 480)];
        [window layoutIfNeeded];
        Wait(0.2);
        CheckFits(window.contentView, [NSString stringWithFormat:@"%@, film %@", code, state]);
        ShotOf(window, [NSString stringWithFormat:@"%@-film-%@", code, state]);
        [window performClose:nil];
        UNTIL(!window.visible);
    }
    for (NSArray *w in @[@[@"zażółć.txt", @"edit:"], @[@"tone.wav", @"view:"]]) {
        Select(app.left, @[w[0]]);
        Send(w[1]);
        __block NSWindow *window;
        UNTIL((window = WindowTitled(app.left.cursor->name)) != nil);
        [window setContentSize:NSMakeSize(MAX(620, window.contentMinSize.width), 420)];
        [window layoutIfNeeded];
        CheckFits(window.contentView, [NSString stringWithFormat:@"%@, %@", code, w[1]]);
        [window performClose:nil];
        UNTIL(!window.visible);
    }
}

static void MenuShots(void) {
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        MenuShot(top.submenu, [@"menu-" stringByAppendingString:top.title]);
        for (NSMenuItem *item in top.submenu.itemArray) if (item.submenu.numberOfItems) MenuShot(item.submenu, [NSString stringWithFormat:@"menu-%@-%@", top.title, item.title]);
    }
    MenuShot([app menuForPanel:app.left], @"menu-context");
}

#include "Pictures.inc"
#include "PagePictures.inc"
#include "ReaderPictures.inc"
#include "ManualPictures.inc"

@interface MGUITests : NSObject
@end
#import "Rest.inc"

static void RunTests(NSString *domain) {
    setvbuf(stdout, NULL, _IOLBF, 0);
    [app rebuild];
    const char *reader = getenv("MG_READER");   // instead of the one in the application
    if (reader) MGReader.program = @(reader);
    if (NSProcessInfo.processInfo.environment[@"MG_SPEED"]) {
        if ([NSProcessInfo.processInfo.environment[@"MG_SPEED"] isEqual:@"rest"]) { MeasureRest(); exit(0); }
        MeasureFeel();
        if ([NSProcessInfo.processInfo.environment[@"MG_SPEED"] isEqual:@"git"]) { MeasureGit(); MeasureHistory(); exit(failures != 0); }
        if (![NSProcessInfo.processInfo.environment[@"MG_SPEED"] isEqual:@"feel"]) MeasureSpeed();
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:domain];
        exit(0);
    }
    if (NSProcessInfo.processInfo.environment[@"MG_DEMO"]) {
        if (NSProcessInfo.processInfo.environment[@"MG_MANUAL"]) TakeManualPictures(NSProcessInfo.processInfo.environment[@"MG_MANUAL"]); else if (NSProcessInfo.processInfo.environment[@"MG_BOOKS"]) TakeReaderPictures(); else if (NSProcessInfo.processInfo.environment[@"MG_PAGE"]) TakePagePictures(); else if (NSProcessInfo.processInfo.environment[@"MG_HELP"]) TakeAllHelpPictures(); else { TakeScreenshots(); RecordPreview(); }
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:domain];
        exit(failures != 0);
    }
    NSString *language = NSProcessInfo.processInfo.environment[@"MG_LANGUAGE"];
    if (language) {
        TestLanguage(language);
        printf("%s: %d layout checks, %d failed\n", language.UTF8String, checks, failures);
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:domain];
        exit(failures != 0);
    }
    Shot(@"start");
    // Whoever works on this Mac meanwhile keeps the clipboard.
    NSPasteboard *own = [NSPasteboard pasteboardWithUniqueName];
    method_setImplementation(class_getClassMethod(NSPasteboard.class, @selector(generalPasteboard)), imp_implementationWithBlock(^(id me) { return own; }));
    NSString *live = NSProcessInfo.processInfo.environment[@"MG_LIVE"];
    if (live) { TestLive(live, NSProcessInfo.processInfo.environment[@"MG_LIVE_HOME"]); printf("%d live checks, %d failed\n", checks, failures); exit(failures != 0); }
    if ([NSProcessInfo.processInfo.environment[@"MG_ONLY"] isEqual:@"documents"]) {
        TestDocuments();
        TestBooks();
        printf("%d checks of documents, %d failed\n", checks, failures);
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:domain];
        exit(failures != 0);
    }
    if ([NSProcessInfo.processInfo.environment[@"MG_ONLY"] isEqual:@"git"]) {
        TestContrast();
        TestGit();
        printf("%d checks of Git, %d failed\n", checks, failures);
        [NSUserDefaults.standardUserDefaults removePersistentDomainForName:domain];
        exit(failures != 0);
    }
    TestMenus(NSApp.mainMenu);
    NSMutableSet *keys = [NSMutableSet set];
    for (NSMenuItem *item in Commands(NSApp.mainMenu)) {   // a second command with the same shortcut would never hear it
        if (!item.keyEquivalent.length || ![app respondsToSelector:item.action]) continue;
        NSString *key = [NSString stringWithFormat:@"%@ %lu", item.keyEquivalent, (unsigned long)item.keyEquivalentModifierMask];
        if ([keys containsObject:key]) printf("shortcut used twice: %s\n", sel_getName(item.action));
        CHECK(![keys containsObject:key]);
        [keys addObject:key];
    }
    // Groups that do not need each other, so that build.sh can run them at the same time. Within one the order matters.
    // AppKit ends the program for an exception while it lays out a window, and says neither why nor where.
    Method end = class_getClassMethod(NSApplication.class, NSSelectorFromString(@"_crashOnException:"));
    if (end) {
        IMP real = method_getImplementation(end);
        method_setImplementation(end, imp_implementationWithBlock(^(id me, NSException *e) {
            printf("EXCEPTION %s: %s\n%s\n", e.name.UTF8String, e.reason.UTF8String, [e.callStackSymbols componentsJoinedByString:@"\n"].UTF8String);
            fflush(stdout);
            ((void (*)(id, SEL, NSException *))real)(me, NSSelectorFromString(@"_crashOnException:"), e);
        }));
    }
    NSInteger part = NSProcessInfo.processInfo.environment[@"MG_PART"].integerValue;   // 0 is everything
    if (!part || part == 1) {
        TestNavigation();
        Shot(@"after-navigation");
        TestFiles();
        Shot(@"after-files");
        TestUndoAndFilter();
        TestCursor();
        TestPathBar();
        TestSameFolder();
        TestFold();
        TestArrivals();
        TestSidebar();
        TestContrast();
        TestIcons();
        TestDialogs();
        TestSticks();
        TestToolbar();
        TestTools();
    }
    if (!part || part == 2) {
        TestAccessGuide();
        TestAccess();
        TestClicksActivate();
        TestPhotos();
        TestEditor();
        TestSession();
        TestInstall();
        TestUpdate();
        TestPhonePanel();   // opens Quick Look, which the editor must not
    }
    if (!part || part == 3) {
        TestPlayer();
        TestFilm();
        TestLook(); TestShare();
        TestMatroska();
    }
    if (!part || part == 5) TestServer();
    if (!part || part == 4) {
        TestStartValues();
        TestOtherCommands();
        TestLogWindow();
    }
    if (!part || part == 6) TestGit();
    if (!part || part == 7) { TestPacked(); TestPackedChanges(); }
    if (!part || part == 8) TestHandy();
    if (!part || part == 9) TestWebWindows();
    if (!part || part == 10) TestBackupWindows();
    if (!part || part == 11) TestRest();
    EmptyTrash();
    printf("%d interface checks, %d failed\n", checks, failures);
    [NSUserDefaults.standardUserDefaults removePersistentDomainForName:domain];
    [NSUserDefaults.standardUserDefaults synchronize];
    exit(failures != 0);
}

/// From the start of the process to the files on the screen.
static void MeasureStart(void) {
    struct kinfo_proc me;
    size_t size = sizeof me;
    int name[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid() };
    if (sysctl(name, 4, &me, &size, NULL, 0)) return;
    struct timeval born = me.kp_proc.p_un.__p_starttime;
    [NSTimer scheduledTimerWithTimeInterval:0.001 repeats:YES block:^(NSTimer *t) {
        MGMain *main = (MGMain *)NSApp.delegate;
        if (!main.window.visible || !main.left.items.count) return;
        [t invalidate];
        [main.window displayIfNeeded];
        [CATransaction flush];
        struct timeval now;
        gettimeofday(&now, NULL);
        printf("start, until the files show   %.0f ms\n", (now.tv_sec - born.tv_sec) * 1000.0 + (now.tv_usec - born.tv_usec) / 1000.0);
        fflush(stdout);
        if ([NSProcessInfo.processInfo.environment[@"MG_SPEED"] isEqual:@"start"]) exit(0);
    }];
}

@implementation MGUITests
+ (void)load {
    if (NSProcessInfo.processInfo.environment[@"MG_SPEED"]) [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) { MeasureStart(); }];
    [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10), dispatch_get_main_queue(), ^{
            // A timer, not the main queue: nested event loops could not serve the queue from inside one of its blocks.
            [NSTimer scheduledTimerWithTimeInterval:0.01 repeats:NO block:^(NSTimer *t) { [self run]; }];
        });
    }];
}

+ (void)run {
    app = (MGMain *)NSApp.delegate;
    home = NSHomeDirectory();
    left = NSProcessInfo.processInfo.environment[@"MG_LEFT"];
    right = NSProcessInfo.processInfo.environment[@"MG_RIGHT"];
    if (!left || ![home hasPrefix:NSProcessInfo.processInfo.environment[@"CFFIXED_USER_HOME"] ?: @"?"]) { puts("run through build.sh"); exit(2); }
    setenv("HOME", home.fileSystemRepresentation, 1);   // Git must not see the settings of whoever runs this
    // Preferences do not follow the throwaway home folder; this domain belongs to the test alone.
    NSString *domain = NSProcessInfo.processInfo.processName;
    [NSUserDefaults.standardUserDefaults removePersistentDomainForName:domain];
    MGLanguage.current = @"en";
    StayBehind();
    // Without this an exception would only end the test silently, and the program would go on waiting for the user.
    @try { RunTests(domain); }
    @catch (NSException *e) { printf("FAILED, exception: %s\n%s\n", e.description.UTF8String, [e.callStackSymbols componentsJoinedByString:@"\n"].UTF8String); exit(1); }
}
@end
