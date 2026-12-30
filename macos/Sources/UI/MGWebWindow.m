#import "MGWebWindow.h"
#import "MGGitPanes.h"
#import "MGGitPill.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import "MGWebKept.h"
#import "MGWebPill.h"
#import "MGWebRun.h"
#import "MGWebWork.h"

enum { HeaderHeight = 52, Side = 12, LeastWidth = 900, LeastHeight = 560, WideFrom = 1100, Pages = 6 };
static const NSTimeInterval Fresh = 60;         // seconds for which a comparison is good enough
static const int64_t MostText = 2 << 20;     // of a file that is only looked at

#pragma mark Header

/// The site on the left, the buttons on the right. The path gives way first, then the words of the buttons.
@interface MGWebHeader : NSView
@property NSImageView *sign;
@property NSTextField *name;
@property MGWebPill *pill;
@property NSArray<MGGitButton *> *buttons;
@end
@implementation MGWebHeader
- (void)layout {
    [super layout];
    enum { Gap = 8, LeastName = 60 };
    CGFloat width = self.bounds.size.width, middle = self.bounds.size.height / 2, left = self.window.styleMask & NSWindowStyleMaskFullScreen ? 16 : 90, right = width - Side, all = 0;
    NSMutableArray<MGGitButton *> *seen = [NSMutableArray array];
    for (MGGitButton *b in self.buttons) if (!b.hidden) { [seen addObject:b]; b.imagePosition = NSImageLeading; b.title = b.accessibilityLabel; all += b.fittingSize.width + Gap; }
    CGFloat name = self.name.intrinsicContentSize.width + 6, pill = [self.pill fit:1000];
    for (int round = 0; round < 2; round++) for (MGGitButton *b in seen) {
        if (left + 28 + MIN(name, 160) + MIN(pill, 300) + all + 3 * Gap <= width || !b.title.length || b.stressed != round) continue;
        all -= b.fittingSize.width;
        b.title = @"";
        b.imagePosition = NSImageOnly;
        all += MAX(34, b.fittingSize.width);
    }
    for (MGGitButton *b in seen.reverseObjectEnumerator) {
        NSSize size = b.fittingSize;
        size.width = MAX(size.width, 34);
        b.frame = NSMakeRect(right - size.width, floor(middle - size.height / 2), size.width, size.height);
        right -= size.width + Gap;
    }
    self.sign.frame = NSMakeRect(left, floor(middle - 11), 22, 22);
    left += 28;
    CGFloat room = right - 2 * Gap - left, high = self.name.intrinsicContentSize.height;
    name = MIN(name, MAX(LeastName, room - pill - Gap));
    self.name.frame = NSMakeRect(left, floor(middle - high / 2), name, high);
    left += name + Gap;
    self.pill.frame = NSMakeRect(left, floor(middle - 12), [self.pill fit:MAX(0, right - Gap - left)], 24);
}
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end

#pragma mark Rows

/// A row of the list in the middle: a file, a sending of the history, a pattern, or a heading.
@interface MGWebLine : NSObject {
@public
    NSString *heading, *note;   // `note` stands below a file in the colour of a warning
    MGWebFile *file;
    MGWebSending *sending;
    MGWebChange *change;
    NSString *pattern;
}
@end
@implementation MGWebLine
@end

static MGSign SignOf(MGWebState s) {
    switch (s) {
        case MGWebNew: case MGWebOnlyThere: return MGSignNew;
        case MGWebDeleted: case MGWebGone: return MGSignDeleted;
        case MGWebBoth: case MGWebDeletedBoth: case MGWebGoneBoth: case MGWebAlike: case MGWebLink: return MGSignConflict;
        default: return MGSignChanged;
    }
}
static NSString *WordsOf(MGWebFile *f) {
    switch (f->state) {
        case MGWebDiffers: return [NSString stringWithFormat:L(@"They differ. Here: %@, on the server: %@"), MGFormatBytes(f->here->size), MGFormatBytes(f->there->size)];
        case MGWebUnchecked: return L(@"The same size, the contents were not checked");
        case MGWebBoth: return L(@"Changed here and on the server");
        case MGWebDeletedBoth: return L(@"Deleted here, changed on the server");
        case MGWebGone: return L(@"Deleted on the server");
        case MGWebGoneBoth: return L(@"Deleted on the server, changed here");
        case MGWebAlike: return L(@"There are names here that differ only in capital letters.");
        case MGWebLink: return L(@"There is a link in place of a folder, and nothing is written through it.");
        default: return nil;
    }
}
/// Only a tick of the user sends it: something on the server disappears, or nobody knows what it is.
static BOOL NeedsTick(MGWebFile *f) { return f->state != MGWebToSend && f->state != MGWebNew; }
static NSString *KeyOf(MGWebFile *f) { return [NSString stringWithFormat:@"%d %@", f->state, f->path]; }

@interface MGWebWindow () <NSWindowDelegate>
@end

@implementation MGWebWindow {
    __weak MGMain *_app;
    MGWebHeader *_header;
    NSView *_body, *_left, *_center, *_right;
    MGGitSplit *_split;
    NSTextField *_same, *_asked;
    MGButton *_all;
    NSTextField *_chosen, *_size, *_note;
    MGGitButton *_first, *_second, *_third, *_beside, *_back;
    MGGitHead *_head;
    NSTextField *_there, *_here;
    MGDiffStrip *_strip;
    NSTextField *_foot;
    MGProgressBar *_bar;
    MGButton *_stop;
    NSArray<MGWebLine *> *_lines;
    NSArray<NSNumber *> *_shownPages;
    NSMutableSet<NSString *> *_on, *_off;   // ticks that are not as usual
    NSString *_wanted;
    MGJob *_job;               // files are looked into
    NSUInteger _turn, _said;
    NSString *_facts;   // what the difference on the right was made of
    NSMutableDictionary<NSString *, NSString *> *_fetched;   // files of the server that were looked at
    NSString *_desk;
    NSPopover *_popover;
    NSString *_message;
    MGWebLook *_look;
    BOOL _asks;
}

static NSMutableArray<MGWebWindow *> *windows;

+ (instancetype)open:(MGWebKeeper *)keeper app:(MGMain *)app page:(MGWebPage)page path:(NSString *)path {
    if (!keeper) return nil;
    if (!windows) windows = [NSMutableArray array];
    MGWebWindow *w;
    for (MGWebWindow *one in windows) if (one.keeper == keeper) w = one;
    BOOL fresh = !w;
    if (fresh) { w = [[self alloc] initWithKeeper:keeper app:app]; [windows addObject:w]; }
    w->_wanted = path;
    w->_page = page;
    [w update];
    [w.window makeKeyAndOrderFront:nil];
    if (fresh) [w.window makeFirstResponder:w->_list.table];
    [keeper refresh];
    if (!keeper.compared || -keeper.compared.timeIntervalSinceNow > Fresh) [w compareSides];
    return w;
}
+ (NSWindow *)windowOf:(MGServer *)server {
    for (MGWebWindow *w in windows) if (w.window.visible && w.keeper.web.server == server && (w.window.keyWindow || (w->_asks && !NSApp.active))) return w.window;
    return nil;
}
+ (void)refresh {
    for (MGWebWindow *w in windows) { w.window.appearance = nil; [w build]; [w update]; }
}

- (instancetype)initWithKeeper:(MGWebKeeper *)keeper app:(MGMain *)app {
    MGGitFrame *frame = [[MGGitFrame alloc] initWithContentRect:NSMakeRect(0, 0, 1200, 740)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:frame])) return nil;
    _keeper = keeper;
    _app = app;
    _on = [NSMutableSet set];
    _off = [NSMutableSet set];
    _fetched = [NSMutableDictionary dictionary];
    frame.delegate = self;
    frame.titlebarAppearsTransparent = YES;
    frame.titleVisibility = NSWindowTitleHidden;
    frame.toolbar = [[NSToolbar alloc] initWithIdentifier:@"website"];   // empty: it only makes room for the header
    frame.toolbar.allowsUserCustomization = NO;
    frame.toolbarStyle = NSWindowToolbarStyleUnified;
    frame.tabbingMode = NSWindowTabbingModeDisallowed;
    frame.contentMinSize = NSMakeSize(LeastWidth, LeastHeight);
    __weak MGWebWindow *me = self;
    frame.pressed = ^BOOL(unichar key, NSEventModifierFlags flags) { return [me pressed:key flags:flags]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(moved:) name:MGWebMoved object:keeper];
    [frame center];
    if (![frame setFrameUsingName:@"webWindow"]) [frame center];
    frame.frameAutosaveName = windows.count ? @"" : @"webWindow";
    for (MGWebWindow *w in windows) if (NSEqualPoints(w.window.frame.origin, frame.frame.origin)) [frame setFrameOrigin:NSMakePoint(frame.frame.origin.x + 24, frame.frame.origin.y - 24)];
    [self build];
    return self;
}

- (void)windowWillClose:(NSNotification *)n {
    [_popover close];
    [_job cancel];
    if (_keeper.isComparing && !_keeper.atOnce) [_keeper stopComparing];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_desk) [NSFileManager.defaultManager removeItemAtPath:_desk error:nil];
    dispatch_async(dispatch_get_main_queue(), ^{ [windows removeObject:self]; });
}
- (void)windowDidBecomeKey:(NSNotification *)n { [_keeper refresh]; }
- (void)windowDidEnterFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)windowDidExitFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)windowDidResize:(NSNotification *)n { [self fit]; }
- (BOOL)isNarrow { return self.window.contentView.frame.size.width < WideFrom; }
- (void)fit { _split.hidesFirst = self.isNarrow; if (!self.isNarrow) [_popover close]; }

#pragma mark Keys

- (BOOL)pressed:(unichar)key flags:(NSEventModifierFlags)flags {
    BOOL isReturn = key == '\r' || key == NSEnterCharacter;
    if (!flags) {
        if (key == 27) { [self.window performClose:nil]; return YES; }
        if (key == NSF5FunctionKey) { [self compareSides]; return YES; }
        if (key == NSF6FunctionKey) { [self nextStop]; return YES; }
        if (key == NSF4FunctionKey) { [self edit]; return YES; }
        return NO;
    }
    if (flags != NSEventModifierFlagCommand) return NO;
    if (isReturn) { if (_first.enabled && !_first.hidden) _first.block(); return YES; }
    if (key >= '1' && key <= '6') { MGWebPage p = key - '1'; if ([_shownPages containsObject:@(p)]) self.page = p; return YES; }
    switch (key) {
        case 'w': [self.window performClose:nil]; return YES;
        case 'e': [self beside]; return YES;
        case 'r': [self compareSides]; return YES;
        case 'j': self.page = MGWebPageHistory; return YES;
    }
    return NO;
}
- (void)nextStop {
    NSArray<NSView *> *stops = [(self.isNarrow ? @[] : @[_pages.table]) arrayByAddingObjectsFromArray:@[_list.table, _diff.documentView]];
    NSUInteger at = [stops indexOfObject:(NSView *)self.window.firstResponder];
    [self.window makeFirstResponder:stops[at == NSNotFound ? 0 : (at + 1) % stops.count]];
}

#pragma mark Building

- (MGGitList *)listOfPages {
    __weak MGWebWindow *me = self;
    MGGitList *list = [MGGitList new];
    __weak MGGitList *it = list;
    list.table.accessibilityLabel = L(@"Website");
    list.draw = ^(NSUInteger row, MGGitRow how) { [me drawPage:row how:how]; };
    list.spoken = ^NSString *(NSUInteger row) { return [me spokenPage:row]; };
    list.gapOf = ^CGFloat(NSUInteger row) { MGWebWindow *w = me; return w && row < w->_shownPages.count && w->_shownPages[row].integerValue == MGWebPageHistory ? 13 : 0; };
    list.heightOf = ^CGFloat(NSUInteger row) { return MGTheme.rowHeight + 4 + it.gapOf(row); };
    list.chosen = ^{
        MGWebWindow *w = me;
        NSInteger row = it.selected;
        if (!w || row < 0 || row >= (NSInteger)w->_shownPages.count) return;
        w.page = w->_shownPages[row].integerValue;
        if (w->_popover.shown) [w->_popover close];
    };
    return list;
}

- (void)build {
    MGTheme *theme = MGTheme.current;
    __weak MGWebWindow *me = self;
    MGWeb *web = _keeper.web;
    self.window.title = [NSString stringWithFormat:L(@"Compare and Send — %@"), web.name];
    self.window.backgroundColor = theme.chrome;
    [_popover close];
    _popover = nil;

    _header = [MGWebHeader new];
    _header.sign = [NSImageView imageViewWithImage:[MGSymbol(@"globe", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightSemibold]]];
    _header.sign.contentTintColor = theme.accent;
    _header.name = MGLabel(web.name, theme.text);
    _header.name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _header.name.toolTip = [NSString stringWithFormat:@"%@\n%@", web.here, [web.server addressOf:[web insideOf:@""]]];
    _header.pill = [MGWebPill new];
    _header.pill.lead = web.server.site.host.length ? web.server.site.host : web.server.title;
    _header.pill.pressed = ^{ [me pillPressed]; };
    _header.pill.switched = ^(BOOL on) { MGWebWindow *w = me; if (w) [w->_app turnAtOnce:on of:w.keeper in:w.window]; };
    _header.buttons = @[MGGitPush(L(@"Check Server"), @"arrow.triangle.2.circlepath", ^{ [me compareSides]; }),
        MGGitPush(@"", @"arrow.down.to.line", ^{ me.page = MGWebPageNewer; }),
        MGGitPush(@"", @"arrow.up.to.line", ^{ me.page = MGWebPageSend; }),
        MGGitPush(L(@"Open Website"), @"globe", ^{ [me openWebsite]; })];
    _header.buttons[0].toolTip = [L(@"Check Server") stringByAppendingString:@" (⌘R)"];
    for (NSView *v in [@[_header.sign, _header.name, _header.pill] arrayByAddingObjectsFromArray:_header.buttons]) [_header addSubview:v];

    _pages = [self listOfPages];
    _same = MGNote(@"");
    _asked = MGNote(@"");
    for (NSTextField *f in @[_same, _asked]) { f.textColor = theme.dim; f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize]; }
    _left = MGGitBelow(@[_pages, _same, _asked], @[@0, @14, @14], 6, 3, 11);

    _all = [MGButton new];
    [_all setButtonType:NSButtonTypeSwitch];
    _all.allowsMixedState = YES;
    _all.title = @"";
    _all.accessibilityLabel = L(@"Choose all files");
    _all.block = ^{ [me tickAll]; };
    _chosen = MGLabel(@"", theme.dim);
    _size = MGLabel(@"", theme.dim);
    _size.font = MGTheme.digits;
    NSStackView *top = MGRow(@[_all, _chosen, MGSpacer(), _size]);
    top.detachesHiddenViews = YES;
    [top.heightAnchor constraintGreaterThanOrEqualToConstant:20].active = YES;
    _list = [MGGitList new];
    _list.table.allowsMultipleSelection = YES;
    _list.table.accessibilityLabel = L(@"Changed files");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me drawLine:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spokenLine:row]; };
    _list.tip = ^NSString *(NSUInteger row) { MGWebLine *l = [me lineAt:row]; return l->file ? l->note ? [NSString stringWithFormat:@"%@\n%@", l->file->path, l->note] : l->file->path : l->change ? l->change.path : nil; };
    _list.heightOf = ^CGFloat(NSUInteger row) { MGWebLine *l = [me lineAt:row]; return l->heading || l->sending ? MGTheme.rowHeight + (row ? 8 : 0) : MGTheme.rowHeight * (l->note ? 1.8 : 1); };
    _list.ticked = ^(NSIndexSet *rows) { [me tick:rows]; };
    _list.chosen = ^{ [me showFile]; [me showButtons]; };
    _list.opened = ^{ [me beside]; };
    _list.menuFor = ^NSMenu *(NSUInteger row) { return [me menuFor:row]; };
    _note = MGNote(@"");
    _note.textColor = theme.dim;
    _note.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _first = MGGitPush(@"", nil, ^{ [me firstPressed]; });
    _second = MGGitPush(@"", nil, ^{ [me secondPressed]; });
    _third = MGGitPush(@"", nil, ^{ [me thirdPressed]; });
    NSStackView *buttons = [NSStackView stackViewWithViews:@[_first, _second, _third]];
    buttons.spacing = 8;
    buttons.detachesHiddenViews = YES;
    buttons.distribution = NSStackViewDistributionFillProportionally;
    _center = MGGitBelow(@[top, _list, _note, buttons], @[@14, @0, @14, @12], 9, 7, 11);

    _back = MGGitPush(L(@"Put Back"), @"arrow.uturn.backward", ^{ [me putBack]; });
    _back.toolTip = L(@"Put the Earlier Version Back on the Server");
    _beside = MGGitPush(L(@"Side by Side"), @"rectangle.split.2x1", ^{ [me beside]; });
    _beside.toolTip = [L(@"Side by Side") stringByAppendingString:@" (⌘E)"];
    _head = [[MGGitHead alloc] initWithButtons:@[_back, _beside]];
    _there = MGLabel(@"", theme.dim);
    _here = MGLabel(@"", theme.dim);
    for (NSTextField *f in @[_there, _here]) f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _here.alignment = NSTextAlignmentRight;
    _diff = [MGDiffView new];
    _strip = [MGDiffStrip new];
    _strip.view = _diff;
    __weak MGDiffStrip *strip = _strip;
    _diff.moved = ^{ strip.needsDisplay = YES; };
    [_diff setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *text = MGRow(@[_diff, _strip]);
    text.spacing = 0;
    text.alignment = NSLayoutAttributeHeight;
    [text setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _right = MGGitBelow(@[_head, MGGitRule(), MGRow(@[_there, MGSpacer(), _here]), MGGitRule(), text], @[@14, @0, @14, @0, @0], 6, 5, 0);

    _foot = MGLabel(@"", theme.dim);
    _foot.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _bar = [MGProgressBar new];
    [_bar.widthAnchor constraintEqualToConstant:150].active = YES;
    _stop = [MGButton symbol:@"xmark.circle.fill" tip:L(@"Cancel") run:^{ MGWebWindow *w = me; if (w) { [w.keeper stopComparing]; [w->_job cancel]; } }];
    NSStackView *foot = MGRow(@[_bar, _stop, _foot, MGSpacer()]);
    foot.detachesHiddenViews = YES;
    [foot.heightAnchor constraintEqualToConstant:18].active = YES;

    _body = [NSView new];
    _split = [MGGitSplit with:@[[MGGitBox with:_left], [MGGitBox with:_center], [MGGitBox with:_right]] widths:@[@[@200, @240, @340], @[@300, @390, @560], @[@380, @0, @0]] name:@"website"];
    _split.frame = _body.bounds;
    _split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_body addSubview:_split];
    NSView *all = [NSView new];
    for (NSView *v in @[_header, _body, foot]) { v.translatesAutoresizingMaskIntoConstraints = NO; [all addSubview:v]; }
    [NSLayoutConstraint activateConstraints:@[
        [_header.topAnchor constraintEqualToAnchor:all.topAnchor], [_header.leadingAnchor constraintEqualToAnchor:all.leadingAnchor], [_header.trailingAnchor constraintEqualToAnchor:all.trailingAnchor],
        [_header.heightAnchor constraintEqualToConstant:HeaderHeight],
        [_body.topAnchor constraintEqualToAnchor:_header.bottomAnchor], [_body.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side], [_body.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side],
        [foot.topAnchor constraintEqualToAnchor:_body.bottomAnchor constant:7], [foot.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side + 6], [foot.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side - 6],
        [foot.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-8]]];
    NSSize size = self.window.contentView.frame.size;
    self.window.contentView = all;
    [self.window setContentSize:size];
    [self fit];
}

- (void)pillPressed {
    if (!self.isNarrow) { [self.window makeFirstResponder:_pages.table]; return; }
    if (_popover.shown) { [_popover close]; return; }
    MGGitList *list = [self listOfPages];
    list.frame = NSMakeRect(0, 0, 250, _shownPages.count * (MGTheme.rowHeight + 6) + 30);
    list.count = _shownPages.count;
    NSViewController *controller = [NSViewController new];
    controller.view = [MGGitBox with:list];
    controller.preferredContentSize = list.frame.size;
    _popover = [NSPopover new];
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.animates = MGMotion();
    _popover.contentViewController = controller;
    _popover.appearance = MGTheme.current.appearance;
    [_popover showRelativeToRect:_header.pill.bounds ofView:_header.pill preferredEdge:NSRectEdgeMaxY];
}

#pragma mark Comparing

- (void)compareSides {
    if (_keeper.isComparing) return;
    __weak MGWebWindow *me = self;
    _asks = YES;
    [_keeper compare:YES then:^(NSError *error) {
        MGWebWindow *w = me;
        if (!w) return;
        w->_asks = NO;
        if (error && !MGIsCancelled(error)) MGShowError(w.window, error);
        if (!error) [w lookInto:w.keeper.look.unchecked asked:NO];
        [w update];
    }];
    [self update];
}

/// Files of one size that nobody has ever sent. A few small ones are looked into without a question.
- (void)lookInto:(NSArray<MGWebFile *> *)files asked:(BOOL)asked {
    if (_job || !files.count || (!asked && ![MGWebLook isLittle:files])) return;
    MGJob *job = _job = [MGJob new];
    job.title = L(@"Check Contents");
    MGWeb *web = _keeper.web;
    __weak MGWebWindow *me = self;
    MGBackground(^{ [MGWebLook check:files of:web job:job]; }, ^{
        MGWebWindow *w = me;
        [w.keeper did:@[]];
        if (!w) return;
        w->_job = nil;
        if (job.errorCount && asked) MGShowError(w.window, MGError(job.detail));
        [w update];
    });
    [self update];
}

- (void)moved:(NSNotification *)n {
    if (_keeper.look != _look) [self update]; else { [self showHeader]; [self showFoot]; }
}

#pragma mark Showing

- (void)setPage:(MGWebPage)page {
    if (_page == page) return;
    _page = page;
    _list.selected = -1;
    [self update];
}

- (NSUInteger)countOf:(MGWebPage)page {
    return page < MGWebPageHistory ? [_look in:(MGWebGroup)page].count : page == MGWebPageSkipped ? _keeper.web.skipped.count : 0;
}

- (void)update {
    _look = _keeper.look;
    NSMutableArray *pages = [NSMutableArray array];
    for (MGWebPage p = 0; p < Pages; p++) if (p == MGWebPageSend || p >= MGWebPageHistory || p == _page || [self countOf:p]) [pages addObject:@(p)];
    _shownPages = pages;
    _pages.count = pages.count;
    _pages.selected = [pages indexOfObject:@(_page)];
    _same.stringValue = _look && _keeper.compared ? [NSString stringWithFormat:L(@"The same files: %@"), MGFormatCount(_look.same)] : @"";
    [self showHeader];
    [self makeLines];
    [self showFoot];
}

- (void)showHeader {
    [_header.pill show:_keeper];
    NSUInteger up = [self countOf:MGWebPageSend], down = [self countOf:MGWebPageNewer];
    _header.buttons[0].enabled = !_keeper.isComparing;
    void (^name)(NSUInteger, NSString *, NSUInteger, MGWebPage) = ^(NSUInteger at, NSString *words, NSUInteger count, MGWebPage page) {
        MGGitButton *b = self->_header.buttons[at];
        b.hidden = !count || self->_page == page;
        b.title = b.accessibilityLabel = [NSString stringWithFormat:words, MGFormatCount(count)];
    };
    name(1, L(@"Download files: %@"), down, MGWebPageNewer);
    name(2, L(@"Send files: %@"), up, MGWebPageSend);
    _header.buttons[2].stressed = YES;
    _header.needsLayout = YES;
    _asked.stringValue = _keeper.isComparing ? [NSString stringWithFormat:L(@"Checking the server… files: %@"), MGFormatCount(_keeper.seen)] : [MGGitPill askedText:_keeper.compared];
}

- (void)showFoot {
    MGJob *job = _job ?: _keeper.job;
    BOOL busy = job || _keeper.isComparing;
    _bar.hidden = !busy;
    _stop.hidden = !_job && !_keeper.isComparing;
    _bar.fraction = job && job.fraction > 0 ? job.fraction : -1;
    NSString *text = _keeper.isComparing ? [NSString stringWithFormat:L(@"Checking the server… files: %@"), MGFormatCount(_keeper.seen)]
        : _job ? _job.current ?: _job.title : _keeper.isSending && job.current ? [NSString stringWithFormat:L(@"Sending %@…"), job.current]
        : _keeper.pause ? [MGWebPill reasonOf:_keeper] : _keeper.problem ? L(@"No connection") : @"";
    _foot.stringValue = text;
    _foot.textColor = _keeper.pause || _keeper.problem ? [MGTheme.current ink:MGTheme.current.warn] : MGTheme.current.dim;
}

- (MGWebLine *)lineAt:(NSUInteger)row { return row < _lines.count ? _lines[row] : [MGWebLine new]; }

- (void)makeLines {
    MGWebLine *now = [self lineAt:_list.selected < 0 ? NSNotFound : _list.selected];
    NSString *path = _wanted ?: (now->file ? now->file->path : nil);
    NSMutableArray<MGWebLine *> *lines = [NSMutableArray array];
    void (^head)(NSString *) = ^(NSString *text) { MGWebLine *l = [MGWebLine new]; l->heading = text; [lines addObject:l]; };
    void (^add)(MGWebFile *, NSString *) = ^(MGWebFile *f, NSString *note) { MGWebLine *l = [MGWebLine new]; l->file = f; l->note = note; [lines addObject:l]; };
    if (_page < MGWebPageHistory) {
        NSArray<MGWebFile *> *all = [_look in:(MGWebGroup)_page];
        if (_page != MGWebPageSend) for (MGWebFile *f in all) add(f, _page == MGWebPageBoth ? WordsOf(f) : nil);
        else {
            NSMutableArray<MGWebFile *> *differ = [NSMutableArray array], *gone = [NSMutableArray array];
            for (MGWebFile *f in all) if (!NeedsTick(f)) add(f, _keeper.held[f->path]); else [f->state == MGWebDeleted ? gone : differ addObject:f];
            if (differ.count) head([NSString stringWithFormat:L(@"Files that differ: %@"), MGFormatCount(differ.count)]);
            for (MGWebFile *f in differ) add(f, WordsOf(f));
            if (gone.count) head(L(@"Deleted here, still on the server"));
            for (MGWebFile *f in gone) add(f, L(@"Check it if it should disappear from the server too"));
        }
    } else if (_page == MGWebPageHistory) {
        for (MGWebSending *s in [MGWebKept of:_keeper.web].history) {
            MGWebLine *l = [MGWebLine new];
            l->sending = s;
            [lines addObject:l];
            for (MGWebChange *c in s.changes) { MGWebLine *one = [MGWebLine new]; one->change = c; [lines addObject:one]; }
        }
    } else for (NSString *p in _keeper.web.skipped) { MGWebLine *l = [MGWebLine new]; l->pattern = p; [lines addObject:l]; }
    NSInteger old = _list.selected, row = -1;
    _lines = lines;
    _list.count = lines.count;
    if (path) for (NSUInteger i = 0; i < lines.count; i++) if ((lines[i]->file && [lines[i]->file->path isEqualToString:path]) || (_wanted && lines[i]->change && [lines[i]->change.path isEqualToString:path])) { row = i; break; }
    if (row < 0) { row = MIN(MAX(old, 0), (NSInteger)lines.count - 1); while (row >= 0 && row < (NSInteger)lines.count && (lines[row]->heading || lines[row]->sending)) row++; if (row >= (NSInteger)lines.count) row = -1; }
    if (_list.table.selectedRowIndexes.count < 2 || _wanted) _list.selected = row;
    if (_look) _wanted = nil;
    NSString *empty = _page == MGWebPageHistory ? L(@"Nothing was sent yet.") : _page == MGWebPageSkipped ? L(@"No file is left out.") : _page != MGWebPageSend ? L(@"There is nothing here.")
        : _keeper.isComparing || !_look ? L(@"Checking the server…") : _keeper.pause == MGWebPauseFolder ? L(@"The folder of the website is not there") : _keeper.compared ? L(@"Everything is on the server.") : L(@"The server was not checked");
    [_list say:empty symbol:_page == MGWebPageHistory ? @"clock" : _keeper.isComparing || !_look ? @"hourglass" : @"checkmark.circle"];
    _list.ticked = _page == MGWebPageSend ? _list.ticked ?: [self ticker] : nil;
    [self showButtons];
    [self showFile];
}
- (void (^)(NSIndexSet *))ticker { __weak MGWebWindow *me = self; return ^(NSIndexSet *rows) { [me tick:rows]; }; }

#pragma mark Ticks

- (BOOL)isTicked:(MGWebFile *)f { return NeedsTick(f) ? [_on containsObject:KeyOf(f)] : ![_off containsObject:KeyOf(f)]; }
- (void)set:(MGWebFile *)f ticked:(BOOL)on {
    NSMutableSet *set = NeedsTick(f) ? _on : _off;
    if (on == NeedsTick(f)) [set addObject:KeyOf(f)]; else [set removeObject:KeyOf(f)];
}
- (NSArray<MGWebFile *> *)tickedFiles {
    NSMutableArray *all = [NSMutableArray array];
    for (MGWebFile *f in [_look in:MGWebGroupSend]) if ([self isTicked:f]) [all addObject:f];
    return all;
}
- (NSArray<NSString *> *)chosen { NSMutableArray *all = [NSMutableArray array]; for (MGWebFile *f in self.tickedFiles) [all addObject:f->path]; return all; }
- (void)tick:(NSIndexSet *)rows {
    __block BOOL on = NO;
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { MGWebFile *f = [self lineAt:i]->file; if (f && ![self isTicked:f]) on = YES; }];
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { MGWebFile *f = [self lineAt:i]->file; if (f) [self set:f ticked:on]; }];
    [self ticksChanged];
}
/// Never what has to be decided one by one: files that disappear on the server, or that nobody knows.
- (void)tickAll {
    NSArray<MGWebFile *> *all = [_look in:MGWebGroupSend];
    BOOL on = NO;
    for (MGWebFile *f in all) if (!NeedsTick(f) && ![self isTicked:f]) on = YES;
    for (MGWebFile *f in all) if (!NeedsTick(f)) [self set:f ticked:on]; else if (!on) [self set:f ticked:NO];
    [self ticksChanged];
}
- (void)ticksChanged { _list.table.needsDisplay = YES; [_list.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; for (NSView *s in v.subviews) s.needsDisplay = YES; }]; [self showButtons]; }

- (NSArray<MGWebFile *> *)selectedFiles {
    NSMutableArray *all = [NSMutableArray array];
    [_list.table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { MGWebFile *f = [self lineAt:i]->file; if (f) [all addObject:f]; }];
    return all;
}

- (void)showButtons {
    NSArray<MGWebFile *> *all = _page < MGWebPageHistory ? [_look in:(MGWebGroup)_page] : @[], *ticked = _page == MGWebPageSend ? self.tickedFiles : @[], *selected = self.selectedFiles;
    BOOL busy = _keeper.isComparing || [MGWebRun works:_keeper];
    int64_t size = 0;
    NSUInteger away = 0, usual = 0, usualOn = 0, open = 0;
    for (MGWebFile *f in ticked) { if (f->state == MGWebDeleted) away++; else size += f->here->size; }
    for (MGWebFile *f in all) { if (!NeedsTick(f)) { usual++; usualOn += [self isTicked:f]; } open += f->state == MGWebUnchecked; }
    if (_page == MGWebPageNewer || _page == MGWebPageOnlyThere) for (MGWebFile *f in all) size += f->there->size;
    _all.hidden = _page != MGWebPageSend || !usual;
    _all.state = !usualOn ? NSControlStateValueOff : usualOn == usual ? NSControlStateValueOn : NSControlStateValueMixed;
    _chosen.stringValue = _page == MGWebPageSend ? all.count ? [NSString stringWithFormat:L(@"Chosen: %@ of %@"), MGFormatCount(ticked.count), MGFormatCount(all.count)] : L(@"To Send")
        : _page < MGWebPageHistory ? [NSString stringWithFormat:L(@"Files: %@"), MGFormatCount(all.count)] : [self titleOf:_page];
    _size.stringValue = size ? MGFormatBytes(size) : @"";
    void (^set)(MGGitButton *, NSString *, BOOL) = ^(MGGitButton *b, NSString *title, BOOL enabled) {
        b.hidden = !title;
        b.title = b.accessibilityLabel = title ?: @"";
        b.enabled = enabled && !busy;
    };
    NSString *note = nil;
    _first.stressed = _page != MGWebPageBoth && _page < MGWebPageHistory;
    switch (_page) {
        case MGWebPageSend: {
            NSUInteger up = ticked.count - away;
            set(_first, all.count ? up && away ? [NSString stringWithFormat:L(@"Send: %@, delete on the server: %@"), MGFormatCount(up), MGFormatCount(away)] : away ? [NSString stringWithFormat:L(@"Delete on the server: %@"), MGFormatCount(away)] : [NSString stringWithFormat:L(@"Send files: %@"), MGFormatCount(up)] : nil, ticked.count);
            set(_second, all.count ? L(@"Leave Out…") : nil, selected.count);
            set(_third, open ? L(@"Check Contents") : nil, !_job);
            if (all.count) note = L(@"Images, styles and scripts go first, and HTML and PHP pages last. Earlier versions from the server stay on this computer.");
            break;
        }
        case MGWebPageNewer: case MGWebPageOnlyThere: {
            NSUInteger count = selected.count > 1 || _page == MGWebPageOnlyThere ? selected.count : all.count;
            set(_first, all.count ? [NSString stringWithFormat:L(@"Download files: %@"), MGFormatCount(count)] : nil, count);
            set(_second, all.count ? L(@"Leave Out…") : nil, selected.count);
            set(_third, nil, NO);
            if (all.count) note = _page == MGWebPageNewer ? L(@"The files that are here now go to the Trash.") : L(@"Somebody else may have put them there, for example visitors of the website. The program never offers to delete them.");
            break;
        }
        case MGWebPageBoth: {
            BOOL can = selected.count;
            for (MGWebFile *f in selected) can &= f->state != MGWebAlike && f->state != MGWebLink;
            set(_first, all.count ? L(@"Keep Mine") : nil, can);
            set(_second, all.count ? L(@"Take from Server") : nil, can);
            set(_third, nil, NO);
            if (all.count) note = L(@"The other version is not lost: the one from the server stays in the history, and the one from here goes to the Trash.");
            break;
        }
        case MGWebPageHistory:
            set(_first, _lines.count ? L(@"Clear Earlier Versions…") : nil, YES);
            set(_second, nil, NO);
            set(_third, nil, NO);
            note = L(@"Earlier versions stay on this computer for 30 days.");
            break;
        case MGWebPageSkipped:
            set(_first, L(@"Change the List…"), YES);
            set(_second, nil, NO);
            set(_third, nil, NO);
            note = L(@"These files stay where they are, on both sides.");
            break;
    }
    _note.stringValue = note ?: @"";
}

#pragma mark Drawing

- (NSString *)titleOf:(MGWebPage)page { return @[L(@"To Send"), L(@"Newer on the Server"), L(@"Changed Here and There"), L(@"Only on the Server"), L(@"History of Sending"), L(@"Left Out")][page]; }
- (NSString *)spokenPage:(NSUInteger)row {
    if (row >= _shownPages.count) return nil;
    MGWebPage p = _shownPages[row].integerValue;
    NSUInteger n = [self countOf:p];
    return n ? [NSString stringWithFormat:@"%@, %@", [self titleOf:p], MGFormatCount(n)] : [self titleOf:p];
}
- (void)drawPage:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _shownPages.count) return;
    MGTheme *theme = MGTheme.current;
    MGWebPage p = _shownPages[row].integerValue;
    NSRect r = how.frame;
    if (p == MGWebPageHistory) {   // the line above it stands outside of the highlight
        CGFloat high = MGTheme.rowHeight + 4;
        [theme.border set]; NSRectFill(NSMakeRect(r.origin.x, r.origin.y + 6, r.size.width, 1));
        r.origin.y = NSMaxY(r) - high;
        r.size.height = high;
    }
    NSString *symbol = @[@"arrow.up.to.line", @"arrow.down.to.line", @"exclamationmark.triangle", @"cloud", @"clock", @"line.3.horizontal.decrease"][p];
    MGGitSymbol(symbol, NSMakeRect(r.origin.x, r.origin.y, 20, r.size.height), 12, how.letters ?: theme.accent);
    NSUInteger n = [self countOf:p];
    CGFloat wide = 0;
    if (n) {
        NSString *text = MGFormatCount(n);
        NSFont *font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold];
        wide = ceil([text sizeWithAttributes:@{ NSFontAttributeName: font }].width) + 2;
        MGGitText(text, NSMakeRect(NSMaxX(r) - wide, r.origin.y, wide, r.size.height), font, how.letters ?: p == MGWebPageBoth ? [theme ink:theme.bad] : p == MGWebPageSend ? [theme ink:theme.warn] : p == MGWebPageNewer ? [theme ink:theme.info] : theme.dim);
    }
    MGGitCut([self titleOf:p], NSMakeRect(r.origin.x + 28, r.origin.y, r.size.width - 28 - wide - 6, r.size.height), MGTheme.font, how.letters ?: theme.text, NSLineBreakByTruncatingTail);
}

- (NSString *)kindOf:(MGWebSending *)s { return s.kind == MGWebByItself ? L(@"sent at once") : s.kind == MGWebRestored ? L(@"earlier version put back") : s.kind == MGWebRemoved ? L(@"deleted on the server") : L(@"sent by hand"); }
- (NSString *)spokenLine:(NSUInteger)row {
    MGWebLine *l = [self lineAt:row];
    if (l->heading) return l->heading;
    if (l->pattern) return l->pattern;
    if (l->sending) return [NSString stringWithFormat:@"%@, %@, %@", MGGitWhen(l->sending.when.timeIntervalSince1970), [self kindOf:l->sending], [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(l->sending.changes.count)]];
    if (l->change) return l->change.path;
    if (!l->file) return nil;
    NSString *text = l->file->path;
    if (_page == MGWebPageSend) text = [NSString stringWithFormat:@"%@, %@", text, [self isTicked:l->file] ? L(@"chosen|file") : L(@"not chosen|file")];
    return [NSString stringWithFormat:@"%@, %@", text, l->note ?: [MGGitPill wordFor:SignOf(l->file->state)]];
}

- (void)drawLine:(NSUInteger)row how:(MGGitRow)how {
    enum { Box = 14 };
    MGWebLine *l = [self lineAt:row];
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame, whole = r;
    if (l->heading || l->sending) {
        NSRect low = NSMakeRect(r.origin.x + 3, NSMaxY(r) - MGTheme.rowHeight, r.size.width - 3, MGTheme.rowHeight);
        if (l->heading) { MGGitCut(l->heading, low, MGTheme.digits, how.letters ?: theme.dim, NSLineBreakByTruncatingTail); return; }
        NSFont *strong = [NSFont systemFontOfSize:MGTheme.font.pointSize weight:NSFontWeightSemibold];
        CGFloat used = MGGitText(MGGitWhen(l->sending.when.timeIntervalSince1970), low, strong, how.letters ?: theme.text) + 9;
        NSString *count = MGFormatCount(l->sending.changes.count);
        CGFloat wide = ceil([count sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2;
        MGGitText(count, NSMakeRect(NSMaxX(low) - wide, low.origin.y, wide, low.size.height), MGTheme.digits, how.letters ?: theme.dim);
        MGGitCut([self kindOf:l->sending], NSMakeRect(low.origin.x + used, low.origin.y, low.size.width - used - wide - 8, low.size.height), MGTheme.digits, how.letters ?: theme.dim, NSLineBreakByTruncatingTail);
        return;
    }
    if (l->pattern) { MGGitCut(l->pattern, NSMakeRect(r.origin.x + 3, r.origin.y, r.size.width - 6, r.size.height), MGTheme.font, how.letters ?: theme.text, NSLineBreakByTruncatingMiddle); return; }
    if (l->note) r.size.height = MGTheme.rowHeight;
    NSString *path = l->change ? l->change.path : l->file->path;
    MGSign sign = l->change ? !l->change.after ? MGSignDeleted : !l->change.before && !l->change.lost ? MGSignNew : MGSignChanged : SignOf(l->file->state);
    CGFloat left = l->change ? 14 : 3;
    if (_page == MGWebPageSend) { MGGitTick(NSMakeRect(r.origin.x + 3, floor(NSMidY(r) - Box / 2), Box, Box), [self isTicked:l->file], how.letters); left = 27; }
    r.origin.x += left;
    r.size.width -= left;
    MGGitText(MGSignLetter(sign), NSMakeRect(r.origin.x, r.origin.y, 16, r.size.height), MGTheme.signs, how.letters ?: [MGGitPill colorFor:sign]);
    r.origin.x += 19;
    r.size.width -= 19;
    MGWebSide *side = l->file ? l->file->here ?: l->file->there : nil;
    if (side) {
        NSString *size = MGFormatBytes(side->size);
        CGFloat wide = ceil([size sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2;
        MGGitText(size, NSMakeRect(NSMaxX(r) - wide, r.origin.y, wide, r.size.height), MGTheme.digits, how.letters ?: theme.dim);
        r.size.width -= wide + 8;
    }
    CGFloat used = MGGitText(path.lastPathComponent, r, MGTheme.font, how.letters ?: theme.text) + 9;
    if (r.size.width - used > 30) MGGitText(path.stringByDeletingLastPathComponent, NSMakeRect(r.origin.x + used, r.origin.y, r.size.width - used, r.size.height), MGTheme.digits, how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim);
    if (!l->note) return;
    NSColor *tone = how.letters ?: [theme ink:theme.warn];
    NSRect line = NSMakeRect(whole.origin.x + left, NSMaxY(r) - 2, whole.size.width - left, NSMaxY(whole) - NSMaxY(r) - 2);
    MGGitSymbol(@"exclamationmark.triangle", NSMakeRect(line.origin.x - 1, line.origin.y, 14, line.size.height), 10, tone);
    MGGitCut(l->note, NSMakeRect(line.origin.x + 19, line.origin.y, line.size.width - 19, line.size.height), MGTheme.digits, tone, NSLineBreakByTruncatingTail);
}

#pragma mark Differences

/// What the server has, or had, as a file of this Mac. In the background. nil without an error: there is nothing.
- (NSString *)serverFile:(MGWebFile *)f error:(NSError **)error {
    if (!f->there || f->there->link) return nil;
    MGWeb *web = _keeper.web;
    // As it was sent the last time, so it may be here still.
    NSString *kept = f->entry && MGWebSameThere(f->there->size, f->there->time, f->entry->thereSize, f->entry->thereTime, web.server.exactDates) ? [[MGWebKept of:web] fileOf:f->entry->sum] : nil;
    if (kept) return kept;
    NSString *key = [NSString stringWithFormat:@"%@ %lld %lld", f->path, f->there->size, f->there->time];
    @synchronized (_fetched) { if (_fetched[key]) return _fetched[key]; }
    __block NSError *e;
    __block NSData *data;
    [MGServer quietly:^{ NSError *x; data = [web.server start:[web insideOf:f->there->name] length:MostText error:&x]; e = x; }];
    if (!data) { if (error) *error = e ?: MGError(L(@"No connection")); return nil; }
    NSString *path = [[self desk] stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![data writeToFile:path options:NSDataWritingAtomic error:error]) return nil;
    @synchronized (_fetched) { _fetched[key] = path; }
    return path;
}
/// Only this user may read it, and it is gone with the window.
- (NSString *)desk {
    @synchronized (_fetched) {
        if (!_desk) {
            _desk = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"margib-site-" stringByAppendingString:NSUUID.UUID.UUIDString]];
            [NSFileManager.defaultManager createDirectoryAtPath:_desk withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
            [NSData.data writeToFile:[_desk stringByAppendingPathComponent:@"empty"] atomically:NO];
        }
        return _desk;
    }
}
static BOOL IsText(NSString *path) {
    NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
    NSData *data = [file readDataUpToLength:8000 error:nil];
    return data && !memchr(data.bytes, 0, data.length);
}
static NSString *SideText(NSString *sign, NSString *words, NSDate *when) { return [NSString stringWithFormat:@"%@ %@%@", sign, words, when ? [@", " stringByAppendingString:MGGitWhen(when.timeIntervalSince1970)] : @""]; }

- (void)showFile {
    NSInteger row = _list.selected;
    MGWebLine *l = row < 0 ? [MGWebLine new] : [self lineAt:row];
    MGWebFile *f = l->file;
    MGWebChange *c = l->change;
    NSString *path = f ? f->path : c.path;
    // What is on the screen stays when nothing has changed: a refresh does not blink.
    NSString *same = !path ? nil : f ? [NSString stringWithFormat:@"%@|%@", path, @[@(f->here ? f->here->size : -1), @(f->here ? f->here->time : 0), @(f->there ? f->there->size : -1), @(f->there ? f->there->time : 0)]]
        : [NSString stringWithFormat:@"%@|%@|%@|%@", path, c.before, c.after, l->sending.when];
    if (same && [same isEqualToString:_facts]) return;
    _facts = same;
    NSUInteger turn = ++_turn;
    _head.name.stringValue = path.lastPathComponent ?: @"";
    _head.name.toolTip = path;
    _head.more.stringValue = @"";
    _back.hidden = !c.before;
    _beside.hidden = !path;
    _beside.enabled = NO;
    _head.needsLayout = YES;
    MGWeb *web = _keeper.web;
    MGWebKept *kept = [MGWebKept of:web];
    if (!path) { _there.stringValue = _here.stringValue = @""; [_diff show:nil file:@""]; return; }
    NSString *here = [web hereOf:f && f->here ? f->here->name : path];
    if (f) {
        _there.stringValue = f->there ? SideText(@"−", L(@"on the server"), [NSDate dateWithTimeIntervalSince1970:f->there->time]) : @"";
        _here.stringValue = f->here ? SideText(@"+", L(@"here"), [NSDate dateWithTimeIntervalSince1970:f->here->time / 1e9]) : @"";
    } else {
        _there.stringValue = c.before ? SideText(@"−", L(@"before"), nil) : @"";
        _here.stringValue = SideText(@"+", c.after ? L(@"sent") : L(@"deleted on the server"), l->sending.when);
    }
    // A long look at the server says that it is under way.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ if (self->_turn == turn && self->_message) [self->_diff say:self->_message symbol:@"hourglass"]; });
    _message = L(@"Downloading from the server…");
    __block MGDiff *diff;
    __block NSError *error;
    __block NSString *say;
    MGBackground(^{
        NSString *none = [[self desk] stringByAppendingPathComponent:@"empty"], *a, *b;
        NSError *e;
        if (f) {
            if ((f->there && f->there->size > MostText) || (f->here && f->here->size > MostText)) { say = L(@"This is not a text, so the contents cannot be shown side by side."); return; }
            a = [self serverFile:f error:&e];
            b = f->here ? here : nil;
        } else {
            a = c.before ? [kept fileOf:c.before] : nil;
            b = c.after ? [kept fileOf:c.after] : nil;
            // The present file is what was sent, as long as nobody has changed it.
            if (c.after && !b && [MGWebSum(here) isEqualToString:c.after]) b = here;
            if ((c.before && !a) || c.lost) { say = L(@"The earlier version is not kept any more."); return; }
            if (c.after && !b) b = nil;
        }
        if (e) { error = e; return; }
        if ((a && !IsText(a)) || (b && !IsText(b))) { say = L(@"This is not a text, so the contents cannot be shown side by side."); return; }
        diff = [MGDiff from:a ?: none to:b ?: none error:&e];
        error = e;
        if (!diff && !e) say = L(@"The text is the same.");
    }, ^{
        if (self->_turn != turn) return;
        self->_message = nil;
        if (diff) [self->_diff show:diff file:path]; else [self->_diff say:say ?: error.localizedDescription ?: L(@"No connection") symbol:error ? @"exclamationmark.triangle" : @"doc"];
        self->_beside.enabled = diff != nil;
        if (error) self->_facts = nil;   // another try next time
        [self showNumbers];
    });
}
- (void)showNumbers {
    MGTheme *theme = MGTheme.current;
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
    void (^add)(NSString *, NSColor *) = ^(NSString *part, NSColor *color) { [text appendAttributedString:[[NSAttributedString alloc] initWithString:part attributes:@{ NSForegroundColorAttributeName: color, NSFontAttributeName: font }]]; };
    if (_diff.diff.lines.count) {
        add([NSString stringWithFormat:@"+%@  ", MGFormatCount(_diff.added)], [theme ink:theme.good]);
        add([@"−" stringByAppendingString:MGFormatCount(_diff.removed)], [theme ink:theme.bad]);
    }
    _head.more.attributedStringValue = text;
    _head.needsLayout = YES;
    _strip.needsDisplay = YES;
}
- (void)beside {
    if (!_diff.diff || !_beside.enabled) return;
    NSString *path = _head.name.toolTip;
    [_app showDiff:_diff.diff from:[NSString stringWithFormat:@"%@ — %@", path, _there.stringValue.length > 2 ? [_there.stringValue substringFromIndex:2] : L(@"on the server")]
                to:[NSString stringWithFormat:@"%@ — %@", path, _here.stringValue.length > 2 ? [_here.stringValue substringFromIndex:2] : L(@"here")] on:self.window];
}

#pragma mark Work

- (void)firstPressed {
    switch (_page) {
        case MGWebPageSend: [self send]; return;
        case MGWebPageNewer: case MGWebPageOnlyThere: {
            NSArray<MGWebFile *> *some = self.selectedFiles;
            [self run:@[] remove:@[] fetch:some.count > 1 || _page == MGWebPageOnlyThere ? some : [_look in:(MGWebGroup)_page]];
            return;
        }
        case MGWebPageBoth: [self keepMine:self.selectedFiles]; return;
        case MGWebPageHistory: [self clear]; return;
        case MGWebPageSkipped: { __weak MGWebWindow *me = self; [_app settingsOf:_keeper.web in:self.window then:^{ [me update]; }]; return; }
    }
}
- (void)secondPressed {
    if (_page == MGWebPageBoth) { [self run:@[] remove:@[] fetch:self.selectedFiles]; return; }
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    [self addSkips:menu];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, _second.flipped ? NSMaxY(_second.bounds) + 4 : -4) inView:_second];
}
- (void)thirdPressed {
    NSMutableArray *open = [NSMutableArray array];
    for (MGWebFile *f in [_look in:MGWebGroupSend]) if (f->state == MGWebUnchecked) [open addObject:f];
    [self lookInto:open asked:YES];
}

- (void)run:(NSArray<MGWebFile *> *)up remove:(NSArray<MGWebFile *> *)away fetch:(NSArray<MGWebFile *> *)down {
    __weak MGWebWindow *me = self;
    MGBlock go = ^{ MGWebWindow *w = me; if (w) [MGWebRun send:up remove:away fetch:down of:w.keeper app:w->_app in:w.window then:^{ [me update]; }]; [me showButtons]; };
    if (!away.count) { go(); return; }
    MGAsk(self.window, [NSString stringWithFormat:L(@"Delete on the server: %@"), away.count == 1 ? away[0]->path.lastPathComponent : MGFormatCount(away.count)],
          [NSString stringWithFormat:@"%@\n\n%@", L(@"A server has no Trash. The last versions stay in the history on this computer for 30 days."), [MGWebRun namesOf:away]],
          @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) go(); });
}
- (void)send {
    NSMutableArray *up = [NSMutableArray array], *away = [NSMutableArray array];
    for (MGWebFile *f in self.tickedFiles) [f->state == MGWebDeleted ? away : up addObject:f];
    [self run:up remove:away fetch:@[]];
}
- (void)keepMine:(NSArray<MGWebFile *> *)files {
    NSMutableArray *up = [NSMutableArray array], *away = [NSMutableArray array];
    for (MGWebFile *f in files) [f->here ? up : away addObject:f];
    [self run:up remove:away fetch:@[]];
}

- (void)putBack {
    MGWebChange *c = [self lineAt:_list.selected]->change;
    NSString *file = c.before ? [[MGWebKept of:_keeper.web] fileOf:c.before] : nil;
    if (!file) return;
    __weak MGWebWindow *me = self;
    MGAsk(self.window, [NSString stringWithFormat:L(@"Put the earlier version of %@ back on the server?"), c.path.lastPathComponent], L(@"The file on this computer stays as it is. What is on the server now can be put back from the history."),
          @[L(@"Put Back"), L(@"Cancel")], NO, ^(NSInteger i) {
        MGWebWindow *w = me;
        if (i || !w) return;
        [w.keeper lookAt:@[c.path] then:^(NSArray<MGWebFile *> *files, NSError *error) {
            if (error) { MGShowError(w.window, error); return; }
            MGWebFile *f = files.firstObject;
            if (!f) { f = [MGWebFile new]; f->path = c.path; f->state = MGWebNew; }
            [MGWebRun restore:file as:f of:w.keeper app:w->_app in:w.window then:^{ [me update]; }];
        }];
    });
}
- (void)clear {
    MGWeb *web = _keeper.web;
    __weak MGWebWindow *me = self;
    MGAsk(self.window, L(@"Clear the earlier versions of this website?"), L(@"Files on both sides stay as they are, but replaced and deleted versions from the server cannot be brought back any more."), @[L(@"Clear"), L(@"Cancel")], YES, ^(NSInteger i) {
        if (!i) MGBackground(^{ [[MGWebKept of:web] clear]; }, ^{ [me update]; });
    });
}

#pragma mark Leaving out

- (void)addSkips:(NSMenu *)menu {
    MGWebFile *f = self.selectedFiles.firstObject;
    if (!f) return;
    __weak MGWebWindow *me = self;
    NSString *path = f->path, *folder = path.stringByDeletingLastPathComponent, *ending = path.pathExtension;
    MGGitItem(menu, [NSString stringWithFormat:L(@"Leave Out This File: %@"), path.lastPathComponent], @"doc", ^{ [me leaveOut:[@"/" stringByAppendingString:path]]; });
    if (folder.length) MGGitItem(menu, [NSString stringWithFormat:L(@"Leave Out This Folder: %@"), folder.lastPathComponent], @"folder", ^{ [me leaveOut:[@"/" stringByAppendingString:folder]]; });
    if (ending.length) MGGitItem(menu, [NSString stringWithFormat:L(@"Leave Out All: %@"), [@"*." stringByAppendingString:ending]], @"doc.on.doc", ^{ [me leaveOut:[@"*." stringByAppendingString:ending]]; });
}
- (void)leaveOut:(NSString *)pattern {
    MGWeb *web = _keeper.web;
    if (![web.skipped containsObject:pattern]) web.skipped = [web.skipped arrayByAddingObject:pattern];
    if (web.isSaved) [web save];
    [_keeper did:@[]];
    [_app reloadBoth];
    [self update];
}

- (NSMenu *)menuFor:(NSUInteger)row {
    if (![_list.table.selectedRowIndexes containsIndex:row]) { _list.selected = row; [self showFile]; [self showButtons]; }
    MGWebLine *l = [self lineAt:row];
    if (!l->file && !l->change) return nil;
    __weak MGWebWindow *me = self;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    MGGitItem(menu, L(@"Open in the Window of Differences"), @"rectangle.split.2x1", ^{ [me beside]; });
    if (l->change) { MGGitItem(menu, L(@"Put the Earlier Version Back on the Server"), @"arrow.uturn.backward", l->change.before ? ^{ [me putBack]; } : nil); return menu; }
    MGWebFile *f = l->file;
    NSArray<MGWebFile *> *some = self.selectedFiles;
    MGGitItem(menu, L(@"Edit"), @"pencil", f->here ? ^{ [me edit]; } : nil);
    if (f->there && f->state != MGWebLink && f->state != MGWebAlike && f->state != MGWebToSend) MGGitItem(menu, L(@"Take from Server"), @"arrow.down.to.line", ^{ [me run:@[] remove:@[] fetch:some]; });
    MGGitItem(menu, L(@"Copy Path"), @"doc.on.clipboard", ^{ MGWebWindow *w = me; MGCopyText([w.keeper.web hereOf:f->path]); });
    [menu addItem:NSMenuItem.separatorItem];
    [self addSkips:menu];
    return menu;
}

- (void)edit {
    MGWebFile *f = [self lineAt:_list.selected < 0 ? NSNotFound : _list.selected]->file;
    if (f && f->here) [_app editFile:[_keeper.web hereOf:f->here->name]];
}
- (void)openWebsite { MGWebFile *f = self.selectedFiles.firstObject; [_app openPageOf:_keeper at:f ? f->path : @"" in:self.window]; }
@end
