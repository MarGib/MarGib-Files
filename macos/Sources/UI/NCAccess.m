#import "NCMain.h"
#import "NCDirectory.h"
#import "NCLocalization.h"
#import "NCVisuals.h"

static NSString *const SettingsApp = @"com.apple.systempreferences";

/// The icon of this program. Dropped on the list in System Settings it adds the program there.
@interface NCProgramIcon : NSImageView <NSDraggingSource>
@end
@implementation NCProgramIcon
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
@interface NCAccessGuide : NSPanel
@end
@implementation NCAccessGuide {
    NSTimer *_timer;
    NSRect _beside;
    NSInteger _absent;
}

+ (instancetype)guide {
    NCAccessGuide *w = [[self alloc] initWithContentRect:NSMakeRect(0, 0, 440, 100) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskNonactivatingPanel | NSWindowStyleMaskUtilityWindow
                                                 backing:NSBackingStoreBuffered defer:YES];
    w.title = L(@"One permission for all folders");
    w.releasedWhenClosed = NO;
    w.level = NSFloatingWindowLevel;
    [w standardWindowButton:NSWindowMiniaturizeButton].hidden = [w standardWindowButton:NSWindowZoomButton].hidden = YES;
    w.hidesOnDeactivate = NO;   // System Settings is in front all the time
    w.becomesKeyOnlyIfNeeded = YES;
    w.collectionBehavior = NSWindowCollectionBehaviorMoveToActiveSpace | NSWindowCollectionBehaviorFullScreenAuxiliary;

    NCProgramIcon *icon = [NCProgramIcon imageViewWithImage:NSApp.applicationIconImage];
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.toolTip = icon.accessibilityLabel = L(@"Not in the list? Drag this icon into it.");
    NSTextField *first = [NSTextField wrappingLabelWithString:L(@"Turn on the switch next to MarGib Files in the list.")];
    first.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    NSTextField *second = [NSTextField wrappingLabelWithString:L(@"Not in the list? Drag this icon into it.")];
    NSTextField *third = NCNote(L(@"macOS then offers to open MarGib Files again. That is all."));
    for (NSTextField *t in @[first, second, third]) { t.selectable = NO; t.preferredMaxLayoutWidth = 320; }
    NSStackView *texts = NCColumn(@[first, second, third]);
    texts.spacing = 6;
    NSStackView *all = NCRow(@[icon, texts]);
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
        [self setFrameOrigin:[NCAccessGuide placeFor:self.frame.size beside:other on:screen.visibleFrame]];
    }
    if (!self.visible) [self orderFrontRegardless];
}

- (void)start {
    __weak NCAccessGuide *me = self;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [me follow]; }];
}
- (void)close {
    [_timer invalidate];
    _timer = nil;
    [super close];
}
@end

@implementation NCMain (Access)

/// Only the user can turn this on, in System Settings; no program may ask for it with a dialog of macOS.
- (void)fullAccess:(id)sender {
    BOOL done = NCDirectory.hasFullAccess;
    NSTextField *text = NCNote(done ? L(@"MarGib Files can open all your folders without asking.") :
        L(@"macOS would ask you about Desktop, Documents, Downloads, clouds and disks one by one. A single switch answers for all of them.\n\n1. Open Settings and turn on MarGib Files. A small window beside the list shows how.\n2. macOS offers to open MarGib Files again. Then it is done.\n\nThis lets MarGib Files read all your files, also those of Mail and Safari. Without it everything works too, macOS just asks when you open such a folder."));
    enum { Width = 480, Margins = 40 };
    text.preferredMaxLayoutWidth = Width - Margins;   // the height of the window follows from it
    __block __weak NSWindow *sheet;
    NCButton *close = [NCButton title:done ? L(@"Close") : L(@"Not Now") run:^{
        if (!done) [NSUserDefaults.standardUserDefaults setBool:YES forKey:@"accessDeclined"];   // not asked at every start
        NCEndSheet(sheet);
    }];
    NCButton *settings = [NCButton title:L(@"Open Settings") run:^{ NCEndSheet(sheet); [self openAccessSettings]; }];
    sheet = NCSheet(self.window, @"lock.open", L(@"One permission for all folders"), text, NSMakeSize(Width, 100), done ? @[close] : @[settings, close]);
}

- (void)openAccessSettings {
    static NCAccessGuide *guide;
    [guide close];
    guide = [NCAccessGuide guide];
    [guide start];
    NSURL *page = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"];
    BOOL running = [NSRunningApplication runningApplicationsWithBundleIdentifier:SettingsApp].count > 0;
    [NSWorkspace.sharedWorkspace openURL:page];
    // System Settings that has only just started sometimes forgets the page and stops one level above it. Asked again it goes there.
    if (!running) for (NSNumber *delay in @[@1.5, @3.5])
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if ([NSWorkspace.sharedWorkspace.frontmostApplication.bundleIdentifier isEqualToString:SettingsApp]) [NSWorkspace.sharedWorkspace openURL:page];
        });
}
@end
