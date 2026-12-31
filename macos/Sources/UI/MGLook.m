#import "MGLook.h"
#import "MGArchiveSpace.h"
#import "MGFetched.h"
#import "MGFileOps.h"
#import "MGDirectory.h"
#import "MGGitSpace.h"
#import "MGHistory.h"
#import "MGLog.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGMediaKeys.h"
#import "MGMovie.h"
#import "MGServerSpace.h"
#import "MGSharing.h"
#import "MGVisuals.h"
#import <AVFoundation/AVFoundation.h>
#import <sys/stat.h>

@interface MGLookWindow : NSWindow
@end
@implementation MGLookWindow
- (BOOL)performKeyEquivalent:(NSEvent *)event { return (event.type == NSEventTypeKeyDown && !self.attachedSheet && [(MGLook *)self.windowController key:event]) || [super performKeyEquivalent:event]; }
- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown && !self.attachedSheet && [(MGLook *)self.windowController key:event]) return;
    // The buttons on the side of a mouse.
    if (event.type == NSEventTypeOtherMouseDown && (event.buttonNumber == 3 || event.buttonNumber == 4)) { [(MGLook *)self.windowController go:event.buttonNumber == 3 ? -1 : 1]; return; }
    [super sendEvent:event];
}
@end

/// Everything in the window. Knows when the pointer moves, for controls that go away on their own.
@interface MGLookRoot : NSView
@property (copy) MGBlock moved, arranged;
@property (copy) NSMenu *(^menuAt)(NSEvent *event);
@end
@implementation MGLookRoot { NSTrackingArea *_pointer; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return self.menuAt ? self.menuAt(event) : nil; }
- (void)mouseMoved:(NSEvent *)e { if (self.moved) self.moved(); }
- (void)layout { [super layout]; if (self.arranged) self.arranged(); }
@end

@interface MGLook ()
@property (weak, readwrite) MGPanel *panel;
@property (copy, readwrite) NSString *place, *here;
@end

@implementation MGLook {
    MGLookRoot *_root;
    NSView *_foot;                 // the controls and the bar
    NSView *_controls;
    MGLookStore *_store;
    MGMediaKeys *_keys;
    NSArray<MGItem *> *_all;       // when only the marked ones are shown
    NSUInteger _ticket;
    BOOL _aside;                   // the details of a file that is alone
    BOOL _fresh, _asked, _far, _closed, _hidden;
    float _rate;
    BOOL _muted;
    CFAbsoluteTime _movedAt;
    NSTimer *_clock;

    // Waiting for a cloud
    MGProgressBar *_progress;
    NSTextField *_amount;
    NSProgress *_download;
    id _subscriber;
    double _speedNow;
    int64_t _lastBytes;
    CFAbsoluteTime _lastTime;
}

enum { SideWide = 252, SideFrom = 760, LeastWide = 700, LeastHigh = 360 };

static MGLook *current;
static __weak MGMain *app;
+ (MGLook *)current { return current; }
+ (MGMain *)app { return app; }
+ (void)setApp:(MGMain *)a { app = a; }

+ (BOOL)shows:(MGItem *)it { return it && !it->isFolder && !it->isParent && (it->kind == MGKindImage || it->kind == MGKindVideo || it->kind == MGKindAudio); }

+ (MGLook *)open:(NSString *)path {
    // From a list of files that is not a panel: the file alone.
    MGItem *item = [MGItem itemAtPath:path] ?: [MGItem itemWithName:path.lastPathComponent directory:path.stringByDeletingLastPathComponent folder:NO];
    return [self open:item among:nil chosen:nil from:nil];
}

+ (MGLook *)open:(MGItem *)item among:(NSArray<MGItem *> *)items chosen:(NSArray<MGItem *> *)chosen from:(MGPanel *)panel {
    if (current && [current.list.current.path isEqualToString:item.path] && !current.list.current.gone && current.panel == panel && current.list.chosen == (chosen != nil)) { [current.window makeKeyAndOrderFront:nil]; return current; }
    MGLookList *list = [MGLookList items:chosen ?: items ?: @[item] at:item.path] ?: [MGLookList items:@[item] at:item.path];
    list.chosen = chosen != nil;
    MGLook *look = current ?: [self new];
    MGBlock take = ^{
        current = look;
        look.panel = panel;
        look.place = panel.path;
        look->_all = chosen ? items : nil;
        // A large file of a phone or a server comes only when that was said once more.
        look->_asked = !item->isRemote || [MGFetched.shared known:item] || [MGGitSpace at:item.path] || [[MGSpaces of:item.path] isQuick:item];
        [look take:list];
        [look.window makeKeyAndOrderFront:nil];
    };
    if (look.bar.naming) [look finishNaming:^(BOOL good) { if (good) take(); else [look.window makeKeyAndOrderFront:nil]; }]; else take();
    return look;
}

- (instancetype)init {
    MGLookWindow *w = [[MGLookWindow alloc] initWithContentRect:NSMakeRect(0, 0, 960, 640)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    MGTheme *theme = MGTheme.current;
    __weak MGLook *me = self;
    w.delegate = self;
    w.backgroundColor = theme.chrome;
    w.titlebarAppearsTransparent = YES;
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    w.contentMinSize = NSMakeSize(LeastWide, LeastHigh);
    w.releasedWhenClosed = NO;
    _fresh = YES;
    _rate = 1;
    _store = [MGLookStore new];
    _root = [MGLookRoot new];
    _root.moved = ^{ [me showControls]; };
    _root.arranged = ^{ [me arrange]; };
    _root.menuAt = ^NSMenu *(NSEvent *event) { MGLook *s = me; return s.bar.naming || !s.list.current ? nil : s.moreMenu; };
    _stage = [NSView new];
    _stage.wantsLayer = YES;
    _stage.layer.masksToBounds = YES;
    _stage.layer.backgroundColor = MGFade(theme.text, 0.05).CGColor;
    _picture = [MGLookPicture new];
    _picture.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _picture.wantsMore = ^{ [me sharpen]; };
    [_stage addSubview:_picture];
    _side = [MGLookSide new];
    _side.picked = ^(NSUInteger index) { [me goTo:index]; };
    _side.menuFor = ^NSMenu *{ return me.moreMenu; };
    _side.wantsAll = ^{ [me showAll]; };
    _bar = [MGLookBar new];
    _bar.back.block = ^{ [me go:-1]; };
    _bar.next.block = ^{ [me go:1]; };
    _bar.list.block = ^{ [me toggleSide]; };
    _bar.list.toolTip = [L(@"List of files") stringByAppendingString:@" (L)"];
    _bar.open.block = ^{ [me openOutside:nil]; };
    _bar.trash.block = ^{ [me trash]; };
    _bar.trash.toolTip = [L(@"Move to Trash") stringByAppendingString:@" (⌘⌫)"];
    _bar.other.block = ^{ [me toOther:YES]; };
    _bar.share.block = ^{ [me shareFiles:nil]; };
    _bar.share.toolTip = [L(@"Share…") stringByAppendingString:@" (S)"];
    _bar.wantsName = ^{ [me startNaming]; };
    _bar.more.block = ^{ MGLook *s = me; [s.moreMenu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, -4) inView:s.bar.more]; };
    for (MGButton *b in @[_bar.trash, _bar.other, _bar.share, _bar.list, _bar.more, _bar.back, _bar.next]) b.accessibilityLabel = b.toolTip;
    _foot = [MGPlate color:MGFade(theme.chrome, 0.96) radius:0];
    [_foot addSubview:_bar];
    for (NSView *v in @[_stage, _side, _foot]) [_root addSubview:v];
    w.contentView = _root;
    w.initialFirstResponder = _picture;
    _clock = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [me tick]; }];
    [NSRunLoop.mainRunLoop addTimer:_clock forMode:NSRunLoopCommonModes];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(filesMoved:) name:MGFilesMoved object:nil];
    return self;
}

#pragma mark Window

- (BOOL)isFull { return (self.window.styleMask & NSWindowStyleMaskFullScreen) != 0; }
- (BOOL)isFilm { return _list.kind == MGKindVideo; }
- (BOOL)isPicture { return _list.kind == MGKindImage; }
- (NSString *)sideKey { return self.isPicture ? @"lookSidePictures" : self.isFilm ? @"lookSideFilms" : @"lookSideMusic"; }

/// The column belongs to several files, and is remembered for each kind.
- (BOOL)showsSide {
    if (_list.files.count < 2) return _aside;
    NSNumber *said = [NSUserDefaults.standardUserDefaults objectForKey:self.sideKey];
    return said ? said.boolValue : _list.files.count > 1;
}
- (void)setShowsSide:(BOOL)shows {
    if (_list.files.count < 2) _aside = shows; else [NSUserDefaults.standardUserDefaults setBool:shows forKey:self.sideKey];
    _root.needsLayout = YES;
}
- (BOOL)seesSide { return self.showsSide && !self.isFull && _root.bounds.size.width >= SideFrom; }
- (void)toggleSide {
    if (self.isFull) return;
    if (self.seesSide) { self.showsSide = NO; return; }
    self.showsSide = YES;
    if (_root.bounds.size.width < SideFrom) [self widenTo:SideFrom + 40];
}
- (void)widenTo:(CGFloat)wide {
    NSRect f = self.window.frame, screen = (self.window.screen ?: NSScreen.mainScreen).visibleFrame;
    f.origin.x -= (wide - f.size.width) / 2;
    f.size.width = wide;
    f.origin.x = MAX(NSMinX(screen), MIN(f.origin.x, NSMaxX(screen) - wide));
    [self.window setFrame:f display:YES animate:NO];
}

- (void)arrange {
    NSRect all = _root.bounds;
    CGFloat bar = _bar.height, controls = _controls && !_controls.hidden ? ceil(_controls.fittingSize.height) : 0, foot = bar + controls, side = self.seesSide ? SideWide : 0;
    _side.hidden = !side;
    _foot.frame = NSMakeRect(0, 0, all.size.width, foot);
    _controls.frame = NSMakeRect(0, bar, all.size.width, controls);
    _bar.frame = NSMakeRect(0, 0, all.size.width, bar);
    CGFloat low = self.isFull ? 0 : foot;
    _side.frame = NSMakeRect(all.size.width - SideWide, low, SideWide, all.size.height - low);
    _stage.frame = NSMakeRect(0, low, all.size.width - side, all.size.height - low);
    _picture.frame = _player.view.frame = _stage.bounds;
    _player.floor = self.isFull && !_hidden ? foot : 0;
    _bar.list.contentTintColor = side ? MGTheme.current.accent : MGTheme.current.dim;
    _bar.list.enabled = !self.isFull && _list.files.count > 1;
    NSSize m = _message.fittingSize;
    CGFloat from = self.isFull && !_hidden ? foot : 0;
    _message.frame = NSMakeRect(round((_stage.bounds.size.width - m.width) / 2), round(from + (_stage.bounds.size.height - from - m.height) / 2), m.width, m.height);
}

- (void)size {
    NSSize s = self.isPicture ? NSMakeSize(1120, 760) : self.isFilm ? NSMakeSize(960, 660) : self.showsSide ? NSMakeSize(900, 460) : NSMakeSize(760, 400);
    [self resizeTo:s];
}
- (void)resizeTo:(NSSize)s {
    NSRect screen = (self.window.screen ?: NSScreen.mainScreen).visibleFrame;
    [self.window setContentSize:NSMakeSize(MAX(LeastWide, MIN(s.width, screen.size.width * 0.9)), MAX(LeastHigh, MIN(s.height, screen.size.height * 0.88)))];
    [self.window center];
}

- (void)windowDidEnterFullScreen:(NSNotification *)n { _root.needsLayout = YES; [self showControls]; }
- (void)windowDidExitFullScreen:(NSNotification *)n { [self hideControls:NO]; _root.needsLayout = YES; }
- (void)windowDidResize:(NSNotification *)n { _root.needsLayout = YES; }
- (BOOL)windowShouldClose:(NSWindow *)w {
    if (!_bar.naming) return YES;
    [self finishNaming:^(BOOL good) { if (good) [w close]; }];
    return NO;
}
- (void)windowWillClose:(NSNotification *)n {
    _closed = YES;
    [self letGo];
    [_keys end];
    [_clock invalidate];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (current == self) current = nil;
    __strong MGLook *me = self;
    dispatch_async(dispatch_get_main_queue(), ^{ (void)me; });
}
- (void)closeTab:(id)sender { [self.window performClose:sender]; }

#pragma mark Controls that go away

- (void)showControls { _movedAt = CFAbsoluteTimeGetCurrent(); [self hideControls:NO]; }
- (void)hideControls:(BOOL)hide {
    if (_hidden == hide) return;
    _hidden = hide;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = MGMotion() ? 0.2 : 0;
        self->_foot.animator.alphaValue = hide ? 0 : 1;
    }];
    _root.needsLayout = YES;
    if (hide) [NSCursor setHiddenUntilMouseMoves:YES];
}
- (void)tick {
    if (_progress && _subscriber) { [self checkCloud]; return; }
    if (!self.isFull || _bar.naming || _bar.isSaying || _message || self.window.attachedSheet) { [self hideControls:NO]; return; }
    if (_player && !_player.playing) { [self hideControls:NO]; return; }
    if (CFAbsoluteTimeGetCurrent() - _movedAt < 2.5) return;
    if (!_hidden && !NSPointInRect([_foot convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil], _foot.bounds)) [self hideControls:YES];
}

#pragma mark Going through

- (void)take:(MGLookList *)list {
    BOOL other = _list && _list.kind != list.kind;
    [self letGo];
    if (other) [_picture show:NULL size:NSZeroSize];
    _list = list;
    _aside = NO;
    _side.base = _place;
    if (_side.showsDetails != (list.files.count < 2)) _side.showsDetails = list.files.count < 2;
    _side.list = list;
    if (_fresh) [self size];
    [self show];
}

- (void)showAll {
    MGLookList *all = [MGLookList items:_all at:_list.current.path];
    if (!all) return;
    _all = nil;
    // The file goes on; only the list is longer.
    _list = all;
    _side.list = all;
    [self tellName];
    [self tellSteps];
}

- (void)go:(NSInteger)by {
    NSInteger to = (NSInteger)_list.index + by;
    if (to < 0 || to >= (NSInteger)_list.files.count) { [self showControls]; return; }
    [self goTo:to];
}
- (void)goTo:(NSUInteger)index {
    if (index >= _list.files.count || index == _list.index) { [_side point]; return; }
    if (_bar.naming) {
        MGLookFile *wanted = _list.files[index];
        [self finishNaming:^(BOOL good) {
            NSUInteger at = [self.list.files indexOfObjectIdenticalTo:wanted];
            if (good && at != NSNotFound) [self goTo:at]; else [self->_side point];
        }];
        return;
    }
    [self letGo];
    NSUInteger before = _list.files.count;
    _list.index = index;
    if (_list.files.count != before) [_side refresh];
    _asked = NO;
    [self show];
    if (self.isFull) [self showControls];
}

- (void)letGo {
    _ticket++;
    _isLost = NO;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(load) object:nil];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(ahead) object:nil];
    [self endCloud];
    if (_player) { _rate = _player.rate; _muted = _player.muted; }
    [_player finish];
    [_player.view removeFromSuperview];
    [_controls removeFromSuperview];
    _player = nil;
    _controls = nil;
    _here = nil;
    _media = nil;
    [self clearMessage];
}

- (void)tellSteps {
    BOOL many = _list.files.count > 1, playing = _player && !_message;
    NSUInteger i = _list.index;
    _bar.steps = many && !playing;
    _bar.back.enabled = i > 0;
    _bar.next.enabled = i + 1 < _list.files.count;
    [_player canGoBack:i > 0 next:i + 1 < _list.files.count];
    if (!many) return;
    BOOL still = self.isPicture, film = self.isFilm;
    _bar.back.toolTip = _bar.back.accessibilityLabel = still ? L(@"Previous picture (B)") : film ? L(@"Previous film (B)") : L(@"Previous track (B)");
    _bar.next.toolTip = _bar.next.accessibilityLabel = still ? L(@"Next picture (N)") : film ? L(@"Next film (N)") : L(@"Next track (N)");
}

- (void)tellName {
    MGItem *it = _list.current.item;
    self.window.title = it->name;
    self.window.representedURL = it->isRemote ? nil : [NSURL fileURLWithPath:it.path];
    _bar.name.stringValue = it->name;
    _bar.counter.stringValue = _list.files.count > 1 ? [NSString stringWithFormat:L(@"%@ of %@"), MGFormatCount(_list.index + 1), MGFormatCount(_list.files.count)] : @"";
    _bar.canName = self.canName;
    _bar.share.enabled = !_list.current.gone;
    _bar.trash.enabled = _bar.other.enabled = !it->isRemote && !_list.current.gone && app;
    NSString *folder = self.otherFolder;
    _bar.other.enabled &= folder != nil;
    _bar.other.toolTip = _bar.other.accessibilityLabel = folder ? [NSString stringWithFormat:L(@"Move to %@ (F6)"), folder.lastPathComponent] : @"";
    _bar.needsLayout = YES;
}
/// What is known from the list, until the file itself was read.
- (void)tellLine {
    MGItem *it = _list.current.item;
    _bar.facts = _media.line ?: @[it->extension, it.sizeText];
    [_side tell:_media of:it];
}

- (void)show {
    MGLookFile *file = _list.current;
    if (!file) return;
    _isLost = NO;
    [_bar hush];
    [self tellName];
    [self tellLine];
    [_side point];
    [self tellSteps];
    if (_list.files.count > 1) {
        NSString *words = [NSString stringWithFormat:@"%@, %@", file.item->name, _bar.counter.stringValue];
        NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: words, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh) });
    }
    if (_panel && [_panel.path isEqualToString:_place]) [_panel point:file.path];
    if (file.gone) { [self lost]; return; }
    // The small picture from the list, until the large one is there.
    _picture.hidden = !self.isPicture;
    _picture.accessibilityLabel = file.item->name;
    CGImageRef small = self.isPicture ? [_side pictureOf:file.path] : NULL;
    if (small && file.item->size > 400000) [_picture show:small size:NSMakeSize(CGImageGetWidth(small) * 100.0, CGImageGetHeight(small) * 100.0)];
    else if (!_asked) [_picture leave];
    _root.needsLayout = YES;
    if (_asked) [self load]; else [self performSelector:@selector(load) withObject:nil afterDelay:self.isPicture ? 0.08 : 0.25 inModes:@[NSRunLoopCommonModes]];
}

- (void)lost {
    [self letGo];
    _isLost = YES;
    [_picture show:NULL size:NSZeroSize];
    [self message:@"questionmark.folder" text:L(@"This file is not here any more.") views:@[]];
}

#pragma mark Opening

- (void)load {
    MGItem *it = _list.current.item;
    NSUInteger ticket = ++_ticket;
    BOOL asked = _asked;
    _asked = NO;
    if (it->isRemote) { [self bring:it asked:asked]; return; }
    NSString *path = it.path;
    if (it->inCloud && !asked) { [self offerCloud:it]; return; }
    // A disk that does not answer must not stop the window.
    __block BOOL there, cloud, far;
    __block BOOL known = NO;
    MGBackground(^{
        struct stat st;
        there = !lstat(path.fileSystemRepresentation, &st);
        cloud = there && (st.st_flags & SF_DATALESS);
        far = [MGFileOps isFar:path.stringByDeletingLastPathComponent];
    }, ^{
        known = YES;
        if (self->_ticket != ticket) return;
        self->_far = self->_side.isFar = far;
        if (!there && ![path isEqualToString:self->_list.current.path]) [self show];   // renamed in the meantime
        else if (!there) [self lost];
        else if (cloud) { if (asked) [self waitForCloud]; else [self offerCloud:it]; }
        else [self open:path];
    });
    [self waitingAfter:0.4 ticket:ticket unless:^BOOL{ return known; }];
}
- (void)waitingAfter:(double)time ticket:(NSUInteger)ticket unless:(BOOL (^)(void))over {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(time * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self->_ticket == ticket && !over() && !self->_message) [self message:@"hourglass" text:L(@"Opening…") views:@[]];
    });
}

/// From a phone, a server or an archive.
- (void)bring:(MGItem *)it asked:(BOOL)asked {
    MGFetched *fetched = MGFetched.shared;
    NSString *known = [fetched known:it];
    if (known) { [self open:known]; return; }
    __weak MGLook *me = self;
    BOOL phone = ![MGSpaces canCopy:it.path];
    if (phone && (it->size > 500 << 20 || !it->sizeKnown)) {
        [self message:[MGSpaces of:it.path].symbol text:[NSString stringWithFormat:L(@"This file has %@. Copy it to the computer first (F5)."), it.sizeText] views:@[]];
        return;
    }
    if (!asked && ![[MGSpaces of:it.path] isQuick:it]) {
        BOOL packed = [MGArchiveSpace at:it.path] != nil;
        [self message:[MGSpaces of:it.path].symbol text:[NSString stringWithFormat:packed ? L(@"%@ after unpacking") : L(@"This file has %@ and is not on this Mac."), it.sizeText] views:@[[MGButton title:packed ? L(@"Open") : L(@"Fetch and Open") run:^{ MGLook *s = me; if (s) { s->_asked = YES; [s clearMessage]; [s load]; } }]]];
        return;
    }
    NSUInteger ticket = _ticket;
    __block BOOL over = NO;
    __block int64_t room = 0;
    MGBackground(^{ [MGDirectory spaceAt:NSTemporaryDirectory() free:&room]; }, ^{
        if (self->_ticket != ticket) return;
        if (room && it->size + (100 << 20) > room) {
            over = YES;
            [self message:@"externaldrive.badge.exclamationmark" text:[NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(it->size), MGFormatBytes(room)] views:@[]];
            return;
        }
        [fetched bring:it asked:YES then:^(NSString *path, NSError *error) {
            over = YES;
            if (self->_ticket != ticket) return;
            if (path) [self open:path];
            else if (error) [self message:@"exclamationmark.triangle" text:error.localizedDescription views:@[]];
        }];
    });
    [self waitingAfter:0.4 ticket:ticket unless:^BOOL{ return over; }];
}

- (void)open:(NSString *)path {
    _here = [path copy];
    [self clearMessage];
    if (self.isPicture) { [self openPicture:path]; return; }
    [self readMedia:nil];
    _player = [[MGPlayer alloc] initWithPath:path host:self];
    _player.rate = _rate;
    _player.muted = _muted;
    _player.view.frame = _stage.bounds;
    [_stage addSubview:_player.view];
    _controls = _player.controls;
    _controls.translatesAutoresizingMaskIntoConstraints = YES;
    [_foot addSubview:_controls];
    [self tellSteps];
    // The volume gives up 36 points in a small window. Long words of some languages need more than that.
    CGFloat least = MAX(LeastWide, ceil(_controls.fittingSize.width) - 36);
    self.window.contentMinSize = NSMakeSize(least, LeastHigh);
    if (!self.isFull && _root.bounds.size.width < least) [self widenTo:least];
    [self arrange];
    [_player load];
    if (!_keys) { __weak MGLook *me = self; _keys = [MGMediaKeys new]; _keys.pressed = ^(NSInteger what) { if (what) [me go:what]; else [me.player togglePlay]; }; }
    [_keys begin];
}

- (CGFloat)screenSide { NSSize s = (self.window.screen ?: NSScreen.mainScreen).frame.size; return MAX(s.width, s.height) * (self.window.backingScaleFactor ?: 2); }

- (void)openPicture:(NSString *)path {
    NSUInteger ticket = _ticket;
    __block BOOL over = NO;
    [_store want:path side:self.screenSide then:^(CGImageRef image, NSSize size, BOOL moves) {
        over = YES;
        if (self->_ticket != ticket) return;
        MGLookFile *now = self->_list.current;
        if (!image && !now.item->isRemote && !now.gone && ![path isEqualToString:now.path]) { [self show]; return; }   // renamed in the meantime
        [self clearMessage];
        [self->_picture fill:image size:size];
        if (!image) [MGLog error:MGError(L(@"This picture cannot be shown here. The file may be damaged, or another program is needed for it.")) area:@"preview" path:path to:nil more:@[@"format", path.pathExtension.lowercaseString ?: @""]];
        if (!image) [self cannot:L(@"This picture cannot be shown here. The file may be damaged, or another program is needed for it.")];
        if (moves) [self->_picture animate:[NSURL fileURLWithPath:path]];
        [self readMedia:nil];
        [self performSelector:@selector(ahead) withObject:nil afterDelay:0.25 inModes:@[NSRunLoopCommonModes]];
    }];
    [self waitingAfter:0.4 ticket:ticket unless:^BOOL{ return over; }];
}
/// All points of the picture, when it is made larger than the screen.
- (void)sharpen {
    NSUInteger ticket = _ticket;
    if (!_here || !self.isPicture) return;
    [_store want:_here side:0 then:^(CGImageRef image, NSSize size, BOOL moves) { if (self->_ticket == ticket && !moves) [self->_picture sharpen:image]; }];
}
/// The neighbours wait already when the user comes to them.
- (void)ahead {
    if (_far || !self.isPicture || !_picture.fitted) return;
    for (NSInteger by = 1; by >= -1; by -= 2) {
        NSInteger i = (NSInteger)_list.index + by;
        if (i < 0 || i >= (NSInteger)_list.files.count) continue;
        MGItem *it = _list.files[i].item;
        if (!it->isRemote && !it->inCloud) [_store ahead:it.path side:self.screenSide];
    }
}

- (void)readMedia:(AVURLAsset *)asset {
    NSUInteger ticket = _ticket;
    MGItem *it = _list.current.item;
    NSString *path = _here;
    __block MGMedia *media;
    MGBackground(^{ media = [MGMedia of:it at:path asset:asset]; }, ^{
        if (self->_ticket != ticket) return;
        self->_media = media;
        [self tellLine];
        if (self->_bar.naming) [self suggest];
    });
}

#pragma mark The player

- (void)player:(MGPlayer *)player opened:(NSSize)size {
    if (player != _player) return;
    if (player.asset && [MGMovie reads:_here]) [self readMedia:player.asset];
    if (!_fresh) return;
    _fresh = NO;
    if (!self.isFilm || size.width < 2 || size.height < 2 || self.isFull) return;
    NSRect screen = (self.window.screen ?: NSScreen.mainScreen).visibleFrame;
    CGFloat side = self.showsSide ? SideWide : 0, foot = _foot.frame.size.height;
    CGFloat scale = MIN(1, MIN((screen.size.width * 0.8 - side) / size.width, (screen.size.height * 0.8 - foot) / size.height));
    [self resizeTo:NSMakeSize(size.width * scale + side, size.height * scale + foot)];
}
- (void)player:(MGPlayer *)player cannot:(NSString *)why { if (player == _player) [self cannot:why]; }
- (void)cannot:(NSString *)why {
    __weak MGLook *me = self;
    NSURL *app = _here ? [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL fileURLWithPath:_here]] : nil;
    NSMutableArray *views = [NSMutableArray array];
    if (app && ![app isEqual:NSBundle.mainBundle.bundleURL])
        [views addObject:[MGButton title:[NSString stringWithFormat:L(@"Open in %@"), [NSFileManager.defaultManager displayNameAtPath:app.path].stringByDeletingPathExtension] run:^{ [me openOutside:nil]; }]];
    [self message:self.isPicture ? @"photo" : @"film" text:why views:views];
}
- (void)playerFinds:(double)part {
    if (part < 0) { _progress = nil; [self clearMessage]; return; }
    if (!_progress) {
        _progress = [self progressBar];
        [self message:@"film" text:L(@"Finding every picture of the video…") views:@[_progress]];
    }
    _progress.fraction = part;
}
- (void)playerEnded {
    if (!self.isPicture && !self.isFilm && [NSUserDefaults.standardUserDefaults boolForKey:@"playOn"] && _list.index + 1 < _list.files.count && !_bar.naming) [self go:1];
}
- (void)playerMoved { [self showControls]; }

- (void)say:(NSString *)text button:(NSString *)title run:(MGBlock)run {
    [_bar say:text button:title run:run];
    if (self.isFull) [self showControls];
}

#pragma mark Messages in the middle

- (MGProgressBar *)progressBar {
    MGProgressBar *bar = [MGProgressBar new];
    [bar.widthAnchor constraintEqualToConstant:360].active = YES;
    [bar.heightAnchor constraintEqualToConstant:8].active = YES;
    return bar;
}

- (void)clearMessage {
    [_message removeFromSuperview];
    _message = nil;
    if (_controls.hidden) { _controls.hidden = NO; [self tellSteps]; }
    _root.needsLayout = YES;
}

/// Text, an optional bar and buttons in the middle instead of the picture.
- (void)message:(NSString *)symbol text:(NSString *)text views:(NSArray<NSView *> *)views {
    [_message removeFromSuperview];
    [_picture clear];
    NSImageView *image = [NSImageView imageViewWithImage:MGSymbol(symbol, nil) ?: MGSymbol(@"info.circle", nil)];
    image.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:40 weight:NSFontWeightLight];
    image.contentTintColor = MGTheme.current.dim;
    NSTextField *label = [NSTextField wrappingLabelWithString:text];
    label.selectable = NO;
    label.font = [NSFont systemFontOfSize:14];
    label.textColor = MGTheme.current.text;
    label.alignment = NSTextAlignmentCenter;
    label.preferredMaxLayoutWidth = 380;
    NSStackView *all = [NSStackView stackViewWithViews:[@[image, label] arrayByAddingObjectsFromArray:views]];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.spacing = 14;
    all.edgeInsets = NSEdgeInsetsMake(18, 18, 18, 18);
    [all.widthAnchor constraintEqualToConstant:420].active = YES;
    MGPlate *plate = [MGPlate color:MGFade(MGTheme.current.chrome, 0.96) radius:14];
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [plate addSubview:all];
    [NSLayoutConstraint activateConstraints:@[[all.leadingAnchor constraintEqualToAnchor:plate.leadingAnchor], [all.trailingAnchor constraintEqualToAnchor:plate.trailingAnchor],
        [all.topAnchor constraintEqualToAnchor:plate.topAnchor], [all.bottomAnchor constraintEqualToAnchor:plate.bottomAnchor]]];
    _message = plate;
    [_stage addSubview:plate];
    _controls.hidden = YES;
    [self tellSteps];
    [self hideControls:NO];
    _root.needsLayout = YES;
}

#pragma mark Cloud

/// Nothing is downloaded only because somebody goes past.
- (void)offerCloud:(MGItem *)it {
    __weak MGLook *me = self;
    [_picture show:NULL size:NSZeroSize];
    [self message:@"icloud" text:[NSString stringWithFormat:L(@"This file is only in the cloud. It has %@."), it.sizeText]
            views:@[[MGButton title:L(@"Download and Open") run:^{ MGLook *s = me; if (s) { s->_asked = YES; [s clearMessage]; [s load]; } }]]];
}

- (BOOL)inCloud {
    struct stat st;
    return !lstat(_list.current.path.fileSystemRepresentation, &st) && (st.st_flags & SF_DATALESS);
}

- (void)waitForCloud {
    NSURL *url = [NSURL fileURLWithPath:_list.current.path];
    int64_t size = _list.current.item->size;
    NSNumber *free = nil;
    [[NSURL fileURLWithPath:NSHomeDirectory()] getResourceValue:&free forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    if (free && free.longLongValue < size) {
        [self message:@"externaldrive.badge.exclamationmark" text:[NSString stringWithFormat:L(@"This file is only in the cloud and needs %@ on this Mac. Only %@ are free."), MGFormatBytes(size), MGFormatBytes(free.longLongValue)] views:@[]];
        return;
    }
    _progress = [self progressBar];
    _progress.fraction = -1;
    _amount = [NSTextField labelWithString:MGFormatBytes(size)];
    _amount.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    _amount.textColor = MGTheme.current.dim;
    __weak MGLook *me = self;
    [self message:@"icloud.and.arrow.down" text:L(@"This file is only in the cloud, to save space on this Mac. macOS downloads all of it before it can be opened. You can go on working meanwhile.")
            views:@[_progress, _amount, [MGButton title:L(@"Stop Download") run:^{ [me stopDownload]; }]]];
    _lastTime = _speedNow = 0;
    _lastBytes = 0;
    _subscriber = [NSProgress addSubscriberForFileURL:url withPublishingHandler:^NSProgressUnpublishingHandler(NSProgress *p) {
        dispatch_async(dispatch_get_main_queue(), ^{ MGLook *s = me; if (s) s->_download = p; });
        return nil;
    }];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if ([NSFileManager.defaultManager startDownloadingUbiquitousItemAtURL:url error:nil]) return;
        // Clouds of other makers: a coordinated reading makes them bring the file.
        [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateReadingItemAtURL:url options:0 error:nil byAccessor:^(NSURL *u) {}];
    });
}

/// Called again and again while the window is open, also when it is covered.
- (void)checkCloud {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - _lastTime < 0.5) return;
    if (!self.inCloud) {
        _list.current.item->inCloud = NO;
        [self endCloud];
        [self clearMessage];
        [self open:_list.current.path];
        [_side refresh];
        return;
    }
    NSError *problem = nil;
    NSURL *fresh = [NSURL fileURLWithPath:_list.current.path];
    [fresh getResourceValue:&problem forKey:NSURLUbiquitousItemDownloadingErrorKey error:nil];
    int64_t done = _download.completedUnitCount;
    if (_lastTime && _lastBytes && done > _lastBytes) {
        double speed = (done - _lastBytes) / (now - _lastTime);
        _speedNow = _speedNow ? _speedNow * 0.85 + speed * 0.15 : speed;
    }
    _lastTime = now;
    if (done > _lastBytes) _lastBytes = done;
    if (problem) _amount.stringValue = problem.localizedDescription; else [self showDownload];
}

- (void)showDownload {
    int64_t done = _download.completedUnitCount, all = _download.totalUnitCount;
    if (all <= 0 || done <= 0) return;
    _progress.fraction = (double)done / all;
    NSString *text = [NSString stringWithFormat:@"%.0f%%  ·  %@ / %@", 100.0 * done / all, MGFormatBytes(done), MGFormatBytes(all)];
    if (_speedNow > 1) text = [text stringByAppendingFormat:@"  ·  %@/s  ·  %@", MGFormatBytes((int64_t)_speedNow), [NSString stringWithFormat:L(@"%@ left|time"), [MGMedia clock:(all - done) / _speedNow]]];
    _amount.stringValue = text;
}

- (void)endCloud {
    if (_subscriber) [NSProgress removeSubscriber:_subscriber];
    _subscriber = nil;
    _download = nil;
    _progress = nil;
    _amount = nil;
}

- (void)stopDownload {
    [_download cancel];
    [self endCloud];
    [self offerCloud:_list.current.item];
}

#pragma mark Keys

unichar MGKeyOf(NSEvent *event) {
    NSString *text = event.charactersIgnoringModifiers;
    unichar c = text.length ? [text characterAtIndex:0] : 0;
    if (c < 128 || c >= 0xF700) return c;
    // Another alphabet: the letter that stands on this key with the Latin one.
    static const char keys[] = "asdfhgzxcv\0bqweryt123465=97-80]ou[ip\rlj'k;\\,/nm.";
    if (event.keyCode >= sizeof keys - 1 || !keys[event.keyCode]) return c;
    c = keys[event.keyCode];
    return event.modifierFlags & NSEventModifierFlagShift && c >= 'a' && c <= 'z' ? c - 32 : c;
}

- (BOOL)key:(NSEvent *)event {
    NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
    unichar key = MGKeyOf(event);
    NSResponder *focus = self.window.firstResponder;
    if ([focus isKindOfClass:NSText.class]) return NO;   // the name, or a value that is marked
    if (_bar.naming) {
        if (key == 27) { [self.window makeFirstResponder:_bar.naming.field]; return YES; }
        return NO;
    }
    if (flags & (NSEventModifierFlagControl | NSEventModifierFlagOption)) return NO;
    if (flags & NSEventModifierFlagCommand) {
        BOOL shift = flags & NSEventModifierFlagShift;
        if (key == 'z' || key == 'Z') { [self takeBack:!shift]; return YES; }
        if (shift) return NO;
        switch (key) {
            case NSRightArrowFunctionKey: [self go:1]; return YES;
            case NSLeftArrowFunctionKey: [self go:-1]; return YES;
            case 'i': [self details]; return YES;
            case 'w': [self.window performClose:nil]; return YES;
            case 127: case '\b': [self trash]; return YES;
        }
        return NO;
    }
    BOOL inList = [focus isKindOfClass:NSTableView.class], onButton = [focus isKindOfClass:NSControl.class] && !inList;
    if (onButton && (key == ' ' || key == '\r')) return NO;
    if (inList && (key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey)) return NO;
    switch (key) {
        case 'n': case 'N': case NSPageDownFunctionKey: [self go:1]; return YES;
        case 'b': case 'B': case NSPageUpFunctionKey: [self go:-1]; return YES;
        case 'l': case 'L': if (_list.files.count > 1) [self toggleSide]; return YES;
        case 's': case 'S': [self shareFiles:nil]; return YES;
        case '\r': case NSEnterCharacter: case NSF2FunctionKey: [self startNaming]; return YES;
        case NSDeleteFunctionKey: case NSF8FunctionKey: [self trash]; return YES;
        case NSF5FunctionKey: case NSF6FunctionKey: [self toOther:key == NSF6FunctionKey]; return YES;
        case NSF3FunctionKey: [self.window performClose:nil]; return YES;
        case 27: if (self.isFull) [self.window toggleFullScreen:nil]; else [self.window performClose:nil]; return YES;
    }
    if (!self.isPicture) return [_player handleKey:event] != nil;
    switch (key) {
        case NSRightArrowFunctionKey: case NSDownArrowFunctionKey: [self go:1]; return YES;
        case NSLeftArrowFunctionKey: case NSUpArrowFunctionKey: [self go:-1]; return YES;
        case NSHomeFunctionKey: [self goTo:0]; return YES;
        case NSEndFunctionKey: [self goTo:_list.files.count - 1]; return YES;
        case ' ': [self.window performClose:nil]; return YES;
        case '+': case '=': [_picture zoomBy:1.25]; return YES;
        case '-': case '_': [_picture zoomBy:0.8]; return YES;
        case '0': [_picture fit]; return YES;
        case 'f': case 'F': [self.window toggleFullScreen:nil]; return YES;
        case 'r': _picture.turns++; return YES;
        case 'R': _picture.turns--; return YES;
    }
    return NO;
}

- (void)details {
    if (self.isFull) return;
    if (_list.files.count < 2) { [self toggleSide]; return; }
    if (self.seesSide && _side.showsDetails) { _side.showsDetails = NO; return; }
    _side.showsDetails = YES;
    if (!self.seesSide) [self toggleSide];
}
#pragma mark Commands of the menus

- (void)openOutside:(id)sender { if (_here) { [_player isKindOfClass:MGPlayer.class] && _player.playing ? [_player togglePlay] : (void)0; [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:_here]]; } }
- (void)revealInFinder:(id)sender { if (_here) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:_here]]]; }
- (void)copyPath:(id)sender { MGCopyText(_list.current.path); [self say:L(@"The path was copied.") button:nil run:nil]; }

- (void)copy:(id)sender {
    if (!_here) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:@[[NSURL fileURLWithPath:_here]]];
    [self say:_media.place ? L(@"Copied the original, with the place where it was taken. Without it: Share") : [NSString stringWithFormat:L(@"Copied. Paste with %@"), @"⌘V"] button:nil run:nil];
}
/// Those that were chosen in the panel.
- (NSArray<NSURL *> *)allChosen {
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    if (_list.chosen) for (MGLookFile *f in _list.files) if (!f.gone && !f.item->isRemote) [urls addObject:[NSURL fileURLWithPath:f.path]];
    return urls.count > 1 ? urls : nil;
}
- (void)copyAll:(id)sender {
    NSArray *urls = self.allChosen;
    if (!urls) return;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:urls];
    [self say:[NSString stringWithFormat:L(@"Copied. Paste with %@"), @"⌘V"] button:nil run:nil];
}
- (void)copyImage:(id)sender {
    __weak MGLook *me = self;
    if (_here && self.isPicture) [MGSharing copyPicture:_here say:^(NSString *text) { if (text) [me say:text button:nil run:nil]; }];
}
- (void)share:(BOOL)mail {
    if (_list.current.gone || _bar.naming) return;
    if (_player.playing) [_player togglePlay];
    // In a window that is too narrow for the button it points at the one with the other commands.
    NSView *view = [_bar leavesOut:_bar.share] ? _bar.more : _bar.share;
    __weak MGLook *me = self;
    [self hideControls:NO];
    [MGSharing share:@[_list.current.item] mail:mail at:view rect:view.bounds say:^(NSString *text) { [me say:text button:nil run:nil]; }];
}
- (void)shareFiles:(id)sender { [self share:NO]; }
- (void)shareByMail:(id)sender { [self share:YES]; }
- (void)metadata:(id)sender { [self details]; }
- (void)undo:(id)sender { [self takeBack:YES]; }
- (void)redo:(id)sender { [self takeBack:NO]; }
- (void)rename:(id)sender { [self startNaming]; }
- (void)moveToTrash:(id)sender { [self trash]; }
- (void)copyToOther:(id)sender { [self toOther:NO]; }
- (void)moveToOther:(id)sender { [self toOther:YES]; }
- (void)setTag:(NSMenuItem *)sender {
    MGItem *it = _list.current.item;
    NSError *error = nil;
    if (it->isRemote) return;
    if (![[NSURL fileURLWithPath:it.path] setResourceValue:@(sender.tag) forKey:NSURLLabelNumberKey error:&error]) { [self say:error.localizedDescription button:nil run:nil]; return; }
    it->tag = (MGTag)sender.tag;
    [_side tell:_media of:it];
    [app reloadBoth];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    MGItem *it = _list.current.item;
    SEL a = item.action;
    if (a == @selector(rename:)) return self.canName;
    if (a == @selector(copy:)) return _here != nil;
    if (a == @selector(copyImage:)) return _here && self.isPicture;
    if (a == @selector(shareFiles:) || a == @selector(shareByMail:)) return !_list.current.gone && !_bar.naming;
    if (a == @selector(setTag:)) { item.state = it->tag == item.tag ? NSControlStateValueOn : NSControlStateValueOff; return !it->isRemote; }
    if (a == @selector(moveToTrash:)) return _bar.trash.enabled;
    if (a == @selector(moveToOther:) || a == @selector(copyToOther:)) return _bar.other.enabled;
    if (a == @selector(openOutside:) || a == @selector(revealInFinder:)) return _here != nil;
    return YES;
}

- (void)renamedTo:(NSString *)path from:(NSString *)old {
    if ([_here isEqualToString:old]) _here = [path copy];
    [_player renamed:path];
    [self tellName];
    [self tellLine];
    if (_panel && [_panel.path isEqualToString:_place]) [_panel point:path];
}

/// What can be done with the file and has no button, or no room for it.
- (NSMenu *)moreMenu {
    NSMenu *m = [NSMenu new];
    __weak MGLook *me = self;
    void (^add)(NSString *, SEL, NSString *) = ^(NSString *title, SEL action, NSString *symbol) {
        NSMenuItem *i = [m addItemWithTitle:title action:action keyEquivalent:@""];
        i.target = me;
        MGMenuImage(i, MGSymbol(symbol, nil));
    };
    if (_here) add(L(@"Copy"), @selector(copy:), @"doc.on.doc");
    if (_here && self.isPicture) add(L(@"Copy Image"), @selector(copyImage:), @"photo.on.rectangle");
    NSUInteger chosen = self.allChosen.count;
    if (chosen) add([NSString stringWithFormat:L(@"Copy All (%@)"), MGFormatCount(chosen)], @selector(copyAll:), @"square.on.square");
    if (m.numberOfItems) [m addItem:NSMenuItem.separatorItem];
    if (!_list.current.gone) {
        add(L(@"Share…"), @selector(shareFiles:), @"square.and.arrow.up");
        add(L(@"Send by E-mail…"), @selector(shareByMail:), @"envelope");
        [m addItem:NSMenuItem.separatorItem];
    }
    if ([_bar leavesOut:_bar.open]) add(L(@"Open"), @selector(openOutside:), @"arrow.up.forward.app");
    if (self.canName) add(L(@"Rename"), @selector(rename:), @"pencil");
    if (_bar.other.enabled) {
        add([NSString stringWithFormat:L(@"Copy to %@ (F5)"), self.otherFolder.lastPathComponent], @selector(copyToOther:), @"doc.on.doc");
        add([NSString stringWithFormat:L(@"Move to %@ (F6)"), self.otherFolder.lastPathComponent], @selector(moveToOther:), @"arrow.right.square");
    }
    if (_bar.trash.enabled) add(L(@"Move to Trash"), @selector(moveToTrash:), @"trash");
    if (m.numberOfItems && !m.itemArray.lastObject.separatorItem) [m addItem:NSMenuItem.separatorItem];
    if (_here) add(L(@"Show in Finder"), @selector(revealInFinder:), @"macwindow");
    add(L(@"Copy Path"), @selector(copyPath:), @"point.topleft.down.curvedto.point.bottomright.up");
    if (!self.isFull) add(L(@"Metadata and EXIF…"), @selector(metadata:), @"info.circle");
    if (!_list.current.item->isRemote) { MGAddTags(m); for (NSMenuItem *i in m.itemArray.lastObject.submenu.itemArray) i.target = self; }
    if (!self.isPicture && !self.isFilm) {
        [m addItem:NSMenuItem.separatorItem];
        add(L(@"Play One After the Other"), @selector(togglePlayOn:), @"repeat");
        m.itemArray.lastObject.state = [NSUserDefaults.standardUserDefaults boolForKey:@"playOn"];
    }
    return m;
}
- (void)togglePlayOn:(id)sender { NSUserDefaults *d = NSUserDefaults.standardUserDefaults; [d setBool:![d boolForKey:@"playOn"] forKey:@"playOn"]; }

#pragma mark The panel

- (void)panelListed:(MGPanel *)panel {
    if (panel != _panel || ![panel.path isEqualToString:_place] || _closed) return;
    NSString *before = _list.current.path;
    if (_all) _all = panel.items;
    if (![_list take:panel.items all:panel.allItems] && !_isLost) return;
    if ([_here isEqualToString:before]) _here = _list.current.path;
    [_side refresh];
    [self tellName];
    [self tellSteps];
    if (_list.current.gone && !_isLost) [self lost];
    else if (_isLost && !_list.current.gone) [self show];
}
@end
