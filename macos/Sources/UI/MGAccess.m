#import "MGMain.h"
#import "MGCloud.h"
#import "MGDirectory.h"
#import "MGUpdate.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import "MGIcons.h"
#import <Security/Security.h>
#import <dirent.h>

static NSString *const SettingsApp = @"com.apple.systempreferences";

/// The icon of this program. Dropped on the list in System Settings it adds the program there.
@interface MGProgramIcon : NSImageView <NSDraggingSource>
@end
@implementation MGProgramIcon
- (NSDragOperation)draggingSession:(NSDraggingSession *)s sourceOperationMaskForDraggingContext:(NSDraggingContext)c { return NSDragOperationCopy | NSDragOperationGeneric | NSDragOperationLink; }
- (BOOL)acceptsFirstMouse:(NSEvent *)e { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:NSCursor.openHandCursor]; }
- (void)mouseDown:(NSEvent *)e {
    NSDraggingItem *item = [[NSDraggingItem alloc] initWithPasteboardWriter:NSBundle.mainBundle.bundleURL];
    [item setDraggingFrame:self.bounds contents:self.image];
    [self beginDraggingSessionWithItems:@[item] event:e source:self];
}
@end

/// A small window that stays next to System Settings and says what to do there. It goes away together with System Settings.
@interface MGAccessGuide : NSPanel
@end
@implementation MGAccessGuide {
    NSTimer *_timer;
    NSRect _beside;
    NSInteger _absent;
}

+ (instancetype)guide {
    MGAccessGuide *w = [[self alloc] initWithContentRect:NSMakeRect(0, 0, 440, 100) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskNonactivatingPanel | NSWindowStyleMaskUtilityWindow
                                                 backing:NSBackingStoreBuffered defer:YES];
    w.title = L(@"Full Disk Access");
    w.releasedWhenClosed = NO;
    w.level = NSFloatingWindowLevel;
    [w standardWindowButton:NSWindowMiniaturizeButton].hidden = [w standardWindowButton:NSWindowZoomButton].hidden = YES;
    w.hidesOnDeactivate = NO;   // System Settings is in front all the time
    w.becomesKeyOnlyIfNeeded = YES;
    w.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;

    MGProgramIcon *icon = [MGProgramIcon imageViewWithImage:NSApp.applicationIconImage];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.toolTip = icon.accessibilityLabel = L(@"Drag this icon into the window that opens.");
    NSTextField *first = [NSTextField wrappingLabelWithString:L(@"1. Click the line “Full Disk Access” in the list, the one with the grey disk.")];
    NSTextField *second = [NSTextField wrappingLabelWithString:L(@"2. Click the small + below the next list.")];
    NSTextField *last = [NSTextField wrappingLabelWithString:L(@"3. Drag this icon into the window that opens and click Open.")];
    first.font = second.font = last.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    NSTextField *third = MGNote(L(@"macOS warns and may ask for your password. MarGib Files then opens again by itself."));
    for (NSTextField *t in @[first, second, last, third]) { t.selectable = NO; t.preferredMaxLayoutWidth = 320; }
    NSStackView *texts = MGColumn(@[first, second, last, third]);
    texts.spacing = 6;
    NSStackView *all = MGRow(@[icon, texts]);
    all.spacing = 16;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [w.contentView addSubview:all];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:72], [icon.heightAnchor constraintEqualToConstant:72],
        [texts.widthAnchor constraintEqualToConstant:320],
        [all.leadingAnchor constraintEqualToAnchor:w.contentView.leadingAnchor constant:16], [all.trailingAnchor constraintEqualToAnchor:w.contentView.trailingAnchor constant:-16],
        [all.topAnchor constraintEqualToAnchor:w.contentView.topAnchor constant:14], [all.bottomAnchor constraintEqualToAnchor:w.contentView.bottomAnchor constant:-16],
    ]];
    [w setContentSize:w.contentView.fittingSize];
    return w;
}

/// Where the window of System Settings is, from the bottom left like every window here. Empty when there is none.
static NSRect SettingsFrame(void) {
    pid_t pid = [NSRunningApplication runningApplicationsWithBundleIdentifier:SettingsApp].firstObject.processIdentifier;
    if (!pid) return NSZeroRect;
    NSArray<NSDictionary *> *windows = CFBridgingRelease(CGWindowListCopyWindowInfo(kCGWindowListOptionOnScreenOnly | kCGWindowListExcludeDesktopElements, kCGNullWindowID));
    for (NSDictionary *i in windows) {
        CGRect r;
        if ([i[(__bridge NSString *)kCGWindowOwnerPID] intValue] != pid || !CGRectMakeWithDictionaryRepresentation((__bridge CFDictionaryRef)i[(__bridge NSString *)kCGWindowBounds], &r) || r.size.height < 200) continue;
        r.origin.y = NSMaxY(NSScreen.screens.firstObject.frame) - CGRectGetMaxY(r);
        return r;
    }
    return NSZeroRect;
}

/// Below the window, or beside it, or over its lower edge: wherever the list stays free.
+ (NSPoint)placeFor:(NSSize)size beside:(NSRect)other on:(NSRect)screen {
    CGFloat gap = 10, x = MIN(MAX(NSMidX(other) - size.width / 2, NSMinX(screen)), NSMaxX(screen) - size.width);
    CGFloat y = MIN(MAX(NSMidY(other) - size.height / 2, NSMinY(screen)), NSMaxY(screen) - size.height);
    if (NSMinY(other) - gap - size.height >= NSMinY(screen)) return NSMakePoint(x, NSMinY(other) - gap - size.height);
    if (NSMaxX(other) + gap + size.width <= NSMaxX(screen)) return NSMakePoint(NSMaxX(other) + gap, y);
    if (NSMinX(other) - gap - size.width >= NSMinX(screen)) return NSMakePoint(NSMinX(other) - gap - size.width, y);
    return NSMakePoint(x, NSMinY(screen) + gap);
}

- (void)follow {
    NSRect other = SettingsFrame();
    if (NSIsEmptyRect(other)) {
        if (++_absent > (self.visible ? 4 : 40)) [self close];   // closed, or never came
        return;
    }
    _absent = 0;
    if (!NSEqualRects(other, _beside)) {
        _beside = other;
        NSScreen *screen = NSScreen.mainScreen;
        for (NSScreen *s in NSScreen.screens) if (NSPointInRect(NSMakePoint(NSMidX(other), NSMidY(other)), s.frame)) screen = s;
        [self setFrameOrigin:[MGAccessGuide placeFor:self.frame.size beside:other on:screen.visibleFrame]];
    }
    if (!self.visible) [self orderFrontRegardless];
}

- (void)start {
    __weak MGAccessGuide *me = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [me follow]; }];
}
- (void)close {
    [_timer invalidate];
    _timer = nil;
    [super close];
}
@end

/// What macOS ties permissions to. Without a certificate it is different in every build.
static NSString *Identity(void) {
    SecCodeRef code = NULL;
    SecStaticCodeRef file = NULL;
    SecRequirementRef rule = NULL;
    CFStringRef text = NULL;
    if (SecCodeCopySelf(kSecCSDefaultFlags, &code) == errSecSuccess && SecCodeCopyStaticCode(code, kSecCSDefaultFlags, &file) == errSecSuccess
        && SecCodeCopyDesignatedRequirement(file, kSecCSDefaultFlags, &rule) == errSecSuccess) SecRequirementCopyString(rule, kSecCSDefaultFlags, &text);
    if (code) CFRelease(code);
    if (file) CFRelease(file);
    if (rule) CFRelease(rule);
    return CFBridgingRelease(text) ?: @"";
}

/// Reading a folder is the only way to make macOS ask. It waits for the answer, so this never runs on the main thread.
static BOOL ReadFolder(NSString *path) {
    setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF);
    DIR *d = opendir(path.fileSystemRepresentation);
    if (!d) return errno != EPERM && errno != EACCES;
    readdir(d);
    closedir(d);
    return YES;
}

/// One folder and the answer for it.
@interface MGAccessRow : NSStackView
@property (nonatomic, copy) NSString *path;
/// 0 not asked yet, 1 macOS asks now, 2 allowed, 3 refused
@property (nonatomic) NSInteger answer;
@end
@implementation MGAccessRow {
    NSImageView *_mark;
    NSTextField *_text;
}
+ (instancetype)path:(NSString *)path {
    MGAccessRow *r = [self new];
    r.path = path;
    r->_mark = [NSImageView new];
    r->_text = MGLabel(@"", MGTheme.quiet);
    r.spacing = 6;
    [r addArrangedSubview:r->_text];
    [r addArrangedSubview:r->_mark];
    [r->_mark.widthAnchor constraintEqualToConstant:18].active = YES;
    r.answer = 0;
    return r;
}
- (void)setAnswer:(NSInteger)answer {
    _answer = answer;
    NSArray *symbols = @[@"circle.dotted", @"hand.point.up.left.fill", @"checkmark.circle.fill", @"xmark.circle.fill"];
    NSArray *colors = @[NSColor.tertiaryLabelColor, MGTheme.current.accent, MGTheme.current.good, MGTheme.current.warn];
    NSArray *texts = @[@"", L(@"Click Allow"), L(@"Allowed"), L(@"Not allowed")];
    _mark.image = MGSymbol(symbols[answer], texts[answer]);
    _mark.contentTintColor = colors[answer];
    _text.stringValue = texts[answer];
}
@end

static NSString *FolderName(NSString *path) {
    MGCloud *cloud = [MGClouds.shared cloudOf:path];
    return [cloud.path isEqualToString:path] ? cloud.title : [NSFileManager.defaultManager displayNameAtPath:path];
}

static NSArray<NSString *> *Disks(void) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSURL *disk in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:nil options:NSVolumeEnumerationSkipHiddenVolumes])
        if ([disk.path hasPrefix:@"/Volumes/"]) [all addObject:disk.path];
    return all;
}

@implementation MGMain (Access)

- (NSArray<NSString *> *)guardedFolders {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in @[@"Desktop", @"Documents", @"Downloads", @"Library/Mobile Documents/com~apple~CloudDocs"]) {
        NSString *path = [NSHomeDirectory() stringByAppendingPathComponent:name];
        if ([fm fileExistsAtPath:path]) [all addObject:path];
    }
    NSString *clouds = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/CloudStorage"];
    for (NSString *name in [fm contentsOfDirectoryAtPath:clouds error:nil]) if (![name hasPrefix:@"."]) [all addObject:[clouds stringByAppendingPathComponent:name]];
    // A disk image is there for a moment, often the one that this app came on. It gives no reason to ask about all disks.
    for (NSString *disk in Disks()) if (MGDiskKind(disk) != MGDiskImage) [all addObject:disk];
    return all;
}

/// What macOS asks about: every folder by itself, but only once for all disks of a kind.
static NSString *Permission(NSString *path) {
    if (![path hasPrefix:@"/Volumes/"]) return path;
    return MGDiskKind(path) == MGDiskNetwork ? @"network" : @"disks";
}

/// The answers so far. Another signature means that macOS has forgotten them.
static NSDictionary *Answers(void) {
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"access"];
    return [saved[@"identity"] isEqual:Identity()] ? saved : nil;
}

- (NSArray<NSString *> *)missingFolders {
    NSArray *answered = Answers()[@"answered"];
    return [self.guardedFolders filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *path, id b) { return ![answered containsObject:Permission(path)]; }]];
}

- (void)readAccess {
    NSArray<NSString *> *known = Answers()[@"folders"];
    NSMutableSet *folders = [NSMutableSet set];
    for (NSString *path in known) if (path.isAbsolutePath) [folders addObject:path];
    for (NSString *path in [self.guardedFolders arrayByAddingObjectsFromArray:Disks()]) if ([known containsObject:Permission(path)]) [folders addObject:path];
    MGDirectory.allowedFolders = folders;
}

- (void)saveAccess:(NSArray<NSString *> *)asked {
    NSMutableSet *answered = [NSMutableSet setWithArray:Answers()[@"answered"] ?: @[]], *folders = [NSMutableSet set];
    for (NSString *path in asked) [answered addObject:Permission(path)];
    for (NSString *path in MGDirectory.allowedFolders) [folders addObject:Permission(path)];
    [NSUserDefaults.standardUserDefaults setObject:@{ @"identity": Identity(), @"answered": answered.allObjects, @"folders": folders.allObjects } forKey:@"access"];
}

- (void)fullAccess:(id)sender { [self askForFolders:self.guardedFolders now:NO read:nil then:nil]; }

/// Whether Full Disk Access is on by now. macOS may tell that only to a program that starts, so a second one looks too.
static BOOL DiskIsOpen(void) {
    if ([MGDirectory lookForFullAccess]) return YES;
    NSTask *task = [NSTask new];
    task.executableURL = NSBundle.mainBundle.executableURL;
    task.arguments = @[@MG_LOOK];
    if (![task launchAndReturnError:nil]) return NO;
    [task waitUntilExit];
    return task.terminationStatus == 0;
}

- (void)askForFolders:(NSArray<NSString *> *)folders now:(BOOL)now read:(BOOL (^)(NSString *))read then:(void (^)(void))then {
    BOOL full = MGDirectory.hasFullAccess;
    enum { Width = 480, Margins = 40, Inside = 24 };
    NSTextField *(^note)(NSString *) = ^(NSString *text) {
        NSTextField *t = MGNote(text);
        t.preferredMaxLayoutWidth = Width - Margins - Inside;   // the height of the window follows from it
        return t;
    };
    NSMutableArray<MGAccessRow *> *rows = [NSMutableArray array];
    NSMutableArray *lines = [NSMutableArray array];
    for (NSString *path in full ? @[] : folders) {
        MGAccessRow *row = [MGAccessRow path:path];
        if ([MGDirectory.allowedFolders containsObject:path]) row.answer = 2;
        [rows addObject:row];
        [lines addObject:@[FolderName(path), row]];
    }
    __block __weak NSWindow *sheet;
    __block BOOL asking = NO, stopped = NO, away = NO;   // away: to System Settings, for Full Disk Access
    __block __weak MGButton *start, *close, *single;
    __weak MGMain *me = self;
    __block __weak NSTimer *looking;
    MGButton *closing = [MGButton title:full || !rows.count ? L(@"Close") : L(@"Not Now") run:^{
        stopped = YES;
        [looking invalidate];
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"accessAway"];
        MGEndSheet(sheet);
        [me saveAccess:folders];
        if (then) then();
    }];
    close = closing;
    void (^finish)(void) = ^{
        [close performClick:nil];
        [me toast:L(@"All folders are open to MarGib Files.") symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
    };
    NSView *content;
    MGButton *starting;
    if (rows.count) {
        // The switch that answers everything comes first. Until it is on this window stays, and notices it by itself.
        NSTextField *whole = note(L(@"The most convenient way: you turn it on once in System Settings, and a small window shows what to click. It opens all folders, disks and clouds, also those that you connect later, and the data of Mail and Safari."));
        NSTextField *each = note(L(@"macOS asks about each of these folders, and you click Allow every time. MarGib Files then sees only what you have allowed."));
        starting = [MGButton title:L(@"Open Settings") run:^{
            if (asking) return;
            if (away) { [me openAgain]; return; }
            away = YES;
            [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"accessAway"];
            start.title = L(@"Open Again");
            whole.stringValue = L(@"Waiting until MarGib Files is turned on in System Settings. It then opens again by itself.");
            if (!read) [me openDiskSettings];
            __block BOOL busy = NO;
            looking = [NSTimer scheduledTimerWithTimeInterval:read ? 0.05 : 1 repeats:YES block:^(NSTimer *timer) {
                if (busy || asking) return;
                busy = YES;
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                    BOOL open = read ? read(@"/") : DiskIsOpen();
                    dispatch_async(dispatch_get_main_queue(), ^{
                        busy = NO;
                        if (!open || stopped || asking) return;
                        [timer invalidate];
                        if (!read && !MGDirectory.hasFullAccess) { [me openAgain]; return; }   // does not come back, unless an unsaved text stops it
                        finish();
                        [me reloadBoth];
                    });
                });
            }];
        }];
        MGButton *folderWay = [MGButton title:L(@"Allow Folders") run:^{
            if (asking) return;
            asking = YES;
            start.enabled = single.enabled = NO;
            close.title = L(@"Close");
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                for (MGAccessRow *row in rows) {
                    __block BOOL enough;
                    dispatch_sync(dispatch_get_main_queue(), ^{ if (!(enough = stopped)) row.answer = 1; });
                    if (enough) break;
                    NSString *path = row.path;
                    BOOL ok = read ? read(path) : ReadFolder(path);
                    dispatch_sync(dispatch_get_main_queue(), ^{
                        row.answer = ok ? 2 : 3;
                        NSMutableSet *known = [MGDirectory.allowedFolders mutableCopy];
                        ok ? [known addObject:path] : [known removeObject:path];
                        MGDirectory.allowedFolders = known;
                    });
                }
                dispatch_async(dispatch_get_main_queue(), ^{
                    asking = NO;
                    [me saveAccess:folders];
                    [me reloadBoth];
                    if (stopped) return;
                    start.enabled = single.enabled = YES;
                    if ([[rows valueForKeyPath:@"@max.answer"] integerValue] == 2) {
                        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), finish);   // the last check mark is seen
                        return;
                    }
                    // macOS asks only once. After a refusal the switch is in System Settings.
                    each.stringValue = L(@"macOS asks about a folder only once. You can still allow the others: Open Settings, choose MarGib Files and add the folder there.");
                    single.title = L(@"Open Settings");
                    [single setBlock:^{ [close performClick:nil]; [me openFolderSettings]; }];
                });
            });
        }];
        single = folderWay;
        // What a way gives, with its button below.
        NSView *(^told)(NSTextField *, MGButton *) = ^NSView *(NSTextField *t, MGButton *button) {
            NSStackView *box = MGColumn(@[t, MGRow(@[MGSpacer(), button])]);
            box.spacing = 8;
            box.edgeInsets = NSEdgeInsetsMake(10, 0, 6, 0);
            return box;
        };
        starting.keyEquivalent = @"\r";
        if (MGTheme.current.dialog && !MGTheme.current.dark) starting.bezelColor = [MGTheme.current selection:NULL];   // as in every sheet
        [lines insertObject:@[told(each, folderWay)] atIndex:0];
        content = MGColumn(@[MGCard(L(@"Full Disk Access"), @[@[told(whole, starting)]]), MGCard(L(@"Folder by folder"), lines)]);
        ((NSStackView *)content).spacing = 14;
    } else content = note(L(@"MarGib Files can open all your folders without asking."));
    start = starting;
    sheet = MGSheet(self.window, @"lock.open", rows.count ? L(@"Access to your folders") : L(@"One permission for all folders"), content, NSMakeSize(Width, 100), @[closing]);
    sheet.preventsApplicationTerminationWhenModal = NO;   // System Settings offers to quit and reopen the program
    if (now && rows.count) [single performClick:nil];
}

/// Quits and starts again. Unsaved texts and transfers can still stop it.
- (void)openAgain {
    id ending = [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillTerminateNotification object:nil queue:nil usingBlock:^(NSNotification *n) {
        NSTask *task = [NSTask new];
        task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
        task.arguments = @[@"-c", @"while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done; open \"$1\"", @(getpid()).stringValue, MGUpdate.home];
        [task launchAndReturnError:nil];
    }];
    [NSApp terminate:nil];
    [NSNotificationCenter.defaultCenter removeObserver:ending];   // still here, so somebody said no
}

- (void)openFolderSettings { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders"]]; }

/// The way of macOS 27.3: programs are no longer in the list by themselves, and the address leads only to the line “Full Disk Access”.
- (void)openDiskSettings {
    static MGAccessGuide *guide;
    [guide close];
    guide = [MGAccessGuide guide];
    [guide start];
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"]];
}
@end
