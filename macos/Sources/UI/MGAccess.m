#import "MGMain.h"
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
    NSTextField *third = MGNote(L(@"macOS warns and may ask for your password. Then click Open Again in MarGib Files."));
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
    if ([path hasSuffix:@"com~apple~CloudDocs"]) return @"iCloud Drive";
    if ([path.stringByDeletingLastPathComponent.lastPathComponent isEqualToString:@"CloudStorage"]) {
        NSString *service = [path.lastPathComponent componentsSeparatedByString:@"-"].firstObject;
        return [service isEqualToString:@"GoogleDrive"] ? @"Google Drive" : service;
    }
    return [NSFileManager.defaultManager displayNameAtPath:path];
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
    for (NSURL *disk in [fm mountedVolumeURLsIncludingResourceValuesForKeys:nil options:NSVolumeEnumerationSkipHiddenVolumes]) if ([disk.path hasPrefix:@"/Volumes/"]) [all addObject:disk.path];
    return all;
}

- (BOOL)accessAnswered {
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:@"access"];
    if (![saved[@"identity"] isEqual:Identity()]) return NO;
    MGDirectory.allowedFolders = [NSSet setWithArray:saved[@"folders"] ?: @[]];
    return YES;
}

- (void)saveAccess { [NSUserDefaults.standardUserDefaults setObject:@{ @"identity": Identity(), @"folders": MGDirectory.allowedFolders.allObjects } forKey:@"access"]; }

- (void)fullAccess:(id)sender { [self askForFolders:self.guardedFolders now:NO read:nil then:nil]; }

- (void)askForFolders:(NSArray<NSString *> *)folders now:(BOOL)now read:(BOOL (^)(NSString *))read then:(void (^)(void))then {
    BOOL full = MGDirectory.hasFullAccess;
    NSString *explanation = L(@"macOS protects these folders and asks about each of them. Get it done now in one go: click the button below, then click Allow in every question of macOS.");
    NSTextField *text = MGNote(full ? L(@"MarGib Files can open all your folders without asking.") : explanation);
    enum { Width = 460, Margins = 40 };
    text.preferredMaxLayoutWidth = Width - Margins;   // the height of the window follows from it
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
    __block __weak MGButton *start, *close, *other;
    __weak MGMain *me = self;
    NSMutableArray<NSView *> *parts = [NSMutableArray arrayWithObject:text];
    if (rows.count) {
        [parts addObject:MGCard(L(@"Folders"), lines)];
        // macOS applies Full Disk Access only when the program starts, so this window stays and offers that. The way back is the same button.
        MGButton *disk = [MGButton title:L(@"Full Disk Access, the longer way…") run:^{
            if (asking) return;
            away = !away;
            [NSUserDefaults.standardUserDefaults setBool:away forKey:@"accessAway"];
            start.title = away ? L(@"Open Again") : L(@"Allow Folders");
            other.title = away ? L(@"Allow Folders One by One") : L(@"Full Disk Access, the longer way…");
            text.stringValue = away ? L(@"Is MarGib Files in the list in System Settings? Then click Open Again, because macOS applies the permission only at the start. The folders are then checked by themselves.") : explanation;
            if (away && !read) [me openDiskSettings];
        }];
        other = disk;
        disk.bezelStyle = NSBezelStyleAccessoryBarAction;
        disk.toolTip = L(@"For everything at once, also the data of Mail and Safari. Apple means it for backup and security software and makes it longer to turn on.");
        [parts addObject:disk];
    }
    NSStackView *content = MGColumn(parts);
    content.spacing = 12;
    for (NSView *part in parts) if (![part isKindOfClass:NSButton.class]) [part.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;

    MGButton *closing = [MGButton title:[[rows valueForKeyPath:@"@min.answer"] integerValue] == 2 || !rows.count ? L(@"Close") : L(@"Not Now") run:^{
        stopped = YES;        // a question of macOS that is still open is the last one
        [NSUserDefaults.standardUserDefaults removeObjectForKey:@"accessAway"];
        [me saveAccess];      // not asked at every start
        MGEndSheet(sheet);
        if (then) then();
    }];
    MGButton *starting = [MGButton title:L(@"Allow Folders") run:^{
        if (asking) return;
        if (away) { [me openAgain]; return; }
        asking = YES;
        start.enabled = other.enabled = NO;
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
                [me saveAccess];
                [me reloadBoth];
                if (stopped) return;
                other.enabled = YES;
                if ([[rows valueForKeyPath:@"@max.answer"] integerValue] == 2) {
                    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{   // the last check mark is seen
                        [close performClick:nil];
                        [me toast:L(@"All folders are open to MarGib Files.") symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
                    });
                    return;
                }
                // macOS asks only once. After a refusal the switch is in System Settings.
                text.stringValue = L(@"macOS asks about a folder only once. You can still allow the others: Open Settings, choose MarGib Files and add the folder there.");
                start.enabled = YES;
                start.title = L(@"Open Settings");
                [start setBlock:^{ MGEndSheet(sheet); [me openFolderSettings]; if (then) then(); }];
            });
        });
    }];
    start = starting;
    close = closing;
    sheet = MGSheet(self.window, @"lock.open", rows.count ? L(@"Access to your folders") : L(@"One permission for all folders"), content, NSMakeSize(Width, 100), rows.count ? @[starting, closing] : @[closing]);
    sheet.preventsApplicationTerminationWhenModal = NO;   // System Settings offers to quit and reopen the program
    if (now && rows.count) [starting performClick:nil];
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
