#import "MGRead.h"
#import "MGLocalization.h"
#import "MGLookList.h"
#import "MGLookSide.h"
#import "MGPanel.h"
#import "MGSheets.h"
#import "MGSpread.h"
#import "MGVisuals.h"

enum { HeadHigh = 46, FootHigh = 46, FilesWide = 252, FilesFrom = 820, PanelWide = 344, LeastWide = 640, LeastHigh = 420, Smallest = 13, Largest = 32, Usual = 18, MostHits = 500 };

static NSUserDefaults *Settings(void) { return NSUserDefaults.standardUserDefaults; }
static NSString *Number(NSUInteger n) { return [NSNumberFormatter localizedStringFromNumber:@(n) numberStyle:NSNumberFormatterDecimalStyle]; }

static NSArray<NSString *> *PaperNames(void) { return @[L(@"White|page"), L(@"Paper|page"), L(@"Sepia"), L(@"Green|page"), L(@"Evening|page"), L(@"Night")]; }

/// Also when the theme only follows macOS.
static BOOL IsDark(void) { return MGTheme.current.appearance ? MGTheme.current.dark : [[NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua]; }

#pragma mark Parts

/// A symbol without a frame. `isOn` gives it the colour of the theme.
@interface MGReadButton : MGHoverButton
@property (nonatomic) BOOL isOn;
/// The theme of the window is another.
- (void)repaint;
@end
@implementation MGReadButton
+ (instancetype)symbol:(NSString *)symbol tip:(NSString *)tip run:(MGBlock)run {
    MGReadButton *b = [super symbol:symbol tip:tip run:run];
    b.toolTip = b.accessibilityLabel = tip;
    b.refusesFirstResponder = YES;
    [b removeConstraints:b.constraints];
    b.isOn = NO;
    return b;
}
- (void)setIsOn:(BOOL)on { _isOn = on; [self repaint]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self repaint]; }
- (void)repaint { const BOOL on = _isOn; self.contentTintColor = on ? [MGTheme of:self.window].accent : [MGTheme of:self.window].text; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty {
    if (_isOn && !self.pointedAt) { [MGFade([MGTheme of:self.window].accent, 0.14) set]; [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:8 yRadius:8] fill]; }
    [self drawHover];
    [super drawRect:dirty];
}
@end

/// A page with one of the papers.
@interface MGPaperButton : MGButton
@property MGPaper paper;
@property (nonatomic) BOOL isOn;
@end
@implementation MGPaperButton
static NSColor *Of(uint32_t c) { return [NSColor colorWithSRGBRed:(c >> 16 & 255) / 255.0 green:(c >> 8 & 255) / 255.0 blue:(c & 255) / 255.0 alpha:1]; }
- (void)setIsOn:(BOOL)on { _isOn = on; self.state = on; self.needsDisplay = YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(99, 54); }
- (void)drawRect:(NSRect)dirty {
    NSRect r = NSInsetRect(self.bounds, 2, 2);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:r xRadius:8 yRadius:8];
    [Of(self.paper.back) set];
    [shape fill];
    [_isOn ? [MGTheme of:self.window].accent : [MGTheme of:self.window].border set];
    shape.lineWidth = _isOn ? 2.5 : 1;
    [shape stroke];
    NSDictionary *look = @{ NSFontAttributeName: [NSFont fontWithName:@"Georgia" size:17] ?: [NSFont systemFontOfSize:17], NSForegroundColorAttributeName: Of(self.paper.text) };
    NSSize s = [@"Aa" sizeWithAttributes:look];
    [@"Aa" drawAtPoint:NSMakePoint(round(NSMidX(r) - s.width / 2), r.origin.y + 4) withAttributes:look];
    NSMutableParagraphStyle *middle = [NSMutableParagraphStyle new];
    middle.alignment = NSTextAlignmentCenter;
    middle.lineBreakMode = NSLineBreakByTruncatingTail;
    [self.accessibilityLabel drawWithRect:NSMakeRect(r.origin.x + 4, r.origin.y + 28, r.size.width - 8, 16) options:NSStringDrawingUsesLineFragmentOrigin
                                attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:11], NSForegroundColorAttributeName: Of(self.paper.text), NSParagraphStyleAttributeName: middle } context:nil];
}
@end

/// Everything in the window, from the top.
@interface MGReadRoot : NSView
@property (copy) MGBlock moved, arranged;
@end
@implementation MGReadRoot { NSTrackingArea *_pointer; }
- (BOOL)isFlipped { return YES; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (void)mouseMoved:(NSEvent *)e { if (self.moved) self.moved(); }
- (void)layout { [super layout]; if (self.arranged) self.arranged(); }
@end

/// Lies over the pages and lets nothing through to them.
@interface MGReadPanel : NSView
@end
@implementation MGReadPanel
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    MGTheme *t = [MGTheme of:self.window];
    self.layer.backgroundColor = (t.dialog ?: t.chrome).CGColor;
    self.layer.cornerRadius = 12;
    self.layer.borderWidth = 1;
    self.layer.borderColor = t.border.CGColor;
}
- (void)mouseDown:(NSEvent *)e {}
- (void)scrollWheel:(NSEvent *)e {}
@end

@interface MGReadWindow : NSWindow
@end
@implementation MGReadWindow
- (BOOL)performKeyEquivalent:(NSEvent *)e { return (e.type == NSEventTypeKeyDown && !self.attachedSheet && [(MGRead *)self.windowController key:e]) || [super performKeyEquivalent:e]; }
- (void)sendEvent:(NSEvent *)e {
    if (e.type == NSEventTypeKeyDown && !self.attachedSheet && [(MGRead *)self.windowController key:e]) return;
    [super sendEvent:e];
}
@end

typedef NS_ENUM(uint8_t, MGPanelKind) { MGPanelNone, MGPanelContents, MGPanelFind, MGPanelLook, MGPanelColor };

/// One half has the colour of the page and the other that of its letters.
@interface MGDyeButton : MGReadButton
@property (nonatomic) MGPaper paper;
@end
@implementation MGDyeButton
- (void)setPaper:(MGPaper)paper { _paper = paper; self.needsDisplay = YES; }
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    NSRect r = NSMakeRect(round(NSMidX(self.bounds)) - 8, round(NSMidY(self.bounds)) - 8, 16, 16);
    NSBezierPath *round = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(r, 0.5, 0.5)];
    [NSGraphicsContext saveGraphicsState];
    [round addClip];
    [Of(_paper.back) set];
    NSRectFill(r);
    [Of(_paper.text) set];
    NSRectFill(NSMakeRect(NSMidX(r), r.origin.y, 8, 16));
    [NSGraphicsContext restoreGraphicsState];
    [[MGTheme of:self.window].dim set];
    [round stroke];
}
@end

#pragma mark -

@implementation MGRead {
    MGReadRoot *_root;
    MGPlate *_stage;
    NSView *_head, *_foot;
    MGLookSide *_side;
    MGLookList *_list;
    // Above
    NSTextField *_title;
    NSSegmentedControl *_views;
    MGReadButton *_back, *_contents, *_find, *_look, *_rotate, *_mark, *_files, *_more;
    MGDyeButton *_dye;
    NSArray<MGReadButton *> *_tools;
    // Below
    MGReadButton *_before, *_after, *_smaller, *_larger, *_wide, *_whole;
    NSTextField *_number, *_of, *_note;
    MGGitButton *_zoom;
    NSSlider *_slider;
    // Over the pages
    MGReadPanel *_panel;
    MGPanelKind _kind;
    MGGitList *_lines;
    NSSearchField *_words;
    NSTextField *_found;
    NSArray<MGPaperButton *> *_papers;
    NSTextField *_size;
    NSTextField *_told;              // when a book was made for one look

    NSUInteger _ticket, _said;
    int _turned;
    NSMutableArray<NSValue *> *_marks;
    NSMutableArray *_trail;            // where links were followed
    NSMutableArray<MGHit *> *_hits;
    NSInteger _hit;
    NSData *_wanted;
    MGReadAsk *_finding;
    NSPopover *_popover;
    MGTheme *_theme;                   // only while a book is open
    NSTextField *_secret;              // while the password is asked for
    MGBlock _unlock;
    NSString *_voiced;
    BOOL _closed, _hidden, _placed;
    NSMutableArray<NSEvent *> *_held;  // while a file is opening
    __weak NSWindow *_asker;
    CFAbsoluteTime _movedAt;
    NSTimer *_clock;
}

static MGRead *current;
+ (MGRead *)current { return current; }
+ (BOOL)shows:(MGItem *)it { return it && !it->isFolder && !it->isParent && (it->kind == MGKindPDF || [MGBook reads:it->name]); }

+ (void)open:(MGItem *)item among:(NSArray<MGItem *> *)items from:(MGPanel *)panel failed:(MGBlock)failed {
    // The same key closes it again.
    if (current && current.window.visible && [current.path isEqualToString:item.path]) { [current.window performClose:nil]; return; }
    NSMutableArray *own = [NSMutableArray array];
    for (MGItem *it in items) if ([self shows:it] && it->kind == item->kind) [own addObject:it];
    MGRead *r = current ?: [self new];
    current = r;
    r->_list = [MGLookList items:own.count ? own : @[item] at:item.path] ?: [MGLookList items:@[item] at:item.path];
    r->_side.base = panel.path;
    r->_side.list = r->_list;
    [r load:failed];
}

- (instancetype)init {
    MGReadWindow *w = [[MGReadWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1080, 860)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    __weak MGRead *me = self;
    w.delegate = self;
    w.titlebarAppearsTransparent = YES;
    w.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;
    w.contentMinSize = NSMakeSize(LeastWide, LeastHigh);
    w.releasedWhenClosed = NO;
    _trail = [NSMutableArray array];
    _root = [MGReadRoot new];
    _root.moved = ^{ [me showBars]; };
    _root.arranged = ^{ [me arrange]; };
    _stage = [MGPlate color:nil radius:0];
    _stage.layer.masksToBounds = YES;
    _side = [MGLookSide new];
    _side.picked = ^(NSUInteger index) { [me goTo:index]; };
    [self makeHead];
    [self makeFoot];
    for (NSView *v in @[_stage, _side, _head, _foot]) [_root addSubview:v];
    w.contentView = _root;
    [self repaint];
    NSRect screen = (NSScreen.mainScreen ?: NSScreen.screens.firstObject).visibleFrame;
    [w setContentSize:NSMakeSize(MIN(1080, screen.size.width * 0.9), MIN(900, screen.size.height * 0.9))];
    [w center];
    _clock = [NSTimer timerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) { [me tick]; }];
    [NSRunLoop.mainRunLoop addTimer:_clock forMode:NSRunLoopCommonModes];
    return self;
}

- (void)makeHead {
    __weak MGRead *me = self;
    _head = [NSView new];
    _head.wantsLayer = YES;
    _title = MGLabel(@"", self.theme.dim);
    _title.lineBreakMode = NSLineBreakByTruncatingTail;
    _views = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Pages|book"), L(@"Book|view")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(chooseView:)];
    [_views setToolTip:L(@"Pages one under another (K)") forSegment:0];
    [_views setToolTip:L(@"An open book with pages that turn (K)") forSegment:1];
    _views.refusesFirstResponder = YES;
    _back = [MGReadButton symbol:@"arrow.uturn.backward" tip:L(@"Back to where the link was (⌘[)") run:^{ [me goBack]; }];
    _contents = [MGReadButton symbol:@"list.bullet" tip:L(@"Contents and bookmarks (T)") run:^{ [me toggle:MGPanelContents]; }];
    _find = [MGReadButton symbol:@"magnifyingglass" tip:L(@"Find (⌘F)") run:^{ [me toggle:MGPanelFind]; }];
    _look = [MGReadButton symbol:@"textformat.size" tip:L(@"Look of the page (A)") run:^{ [me toggle:MGPanelLook]; }];
    _rotate = [MGReadButton symbol:@"rotate.right" tip:L(@"Rotate (R, ⇧R)") run:^{ [me rotate:1]; }];
    _mark = [MGReadButton symbol:@"bookmark" tip:L(@"Bookmark (D)") run:^{ [me toggleMark]; }];
    _files = [MGReadButton symbol:@"sidebar.right" tip:[L(@"List of files") stringByAppendingString:@" (L)"] run:^{ [me toggleFiles]; }];
    _more = [MGReadButton symbol:@"ellipsis.circle" tip:L(@"More") run:^{ [me showMore]; }];
    _dye = [MGDyeButton symbol:@"circle" tip:L(@"Color of the page (C)") run:^{ [me toggle:MGPanelColor]; }];
    _dye.image = nil;
    _tools = @[_back, _contents, _find, _look, _dye, _rotate, _mark, _files, _more];
    for (NSView *v in [@[_title, _views] arrayByAddingObjectsFromArray:_tools]) [_head addSubview:v];
}

- (void)makeFoot {
    __weak MGRead *me = self;
    _foot = [NSView new];
    _foot.wantsLayer = YES;
    _before = [MGReadButton symbol:@"chevron.left" tip:L(@"Previous page (←)") run:^{ [me turn:NO]; }];
    _after = [MGReadButton symbol:@"chevron.right" tip:L(@"Next page (→)") run:^{ [me turn:YES]; }];
    _number = MGField(@"", nil, 46);
    [_number removeConstraints:_number.constraints];
    _number.alignment = NSTextAlignmentCenter;
    _number.toolTip = _number.accessibilityLabel = L(@"Page number (⌘G)");
    _number.delegate = self;
    _number.target = self;
    _number.action = @selector(numberTyped:);
    _of = MGLabel(@"", self.theme.dim);
    _note = MGLabel(@"", self.theme.dim);
    _smaller = [MGReadButton symbol:@"minus" tip:L(@"Smaller (⌘−)") run:^{ [me.sheets step:NO]; }];
    _larger = [MGReadButton symbol:@"plus" tip:L(@"Larger (⌘+)") run:^{ [me.sheets step:YES]; }];
    _zoom = MGGitPush(@"100%", nil, ^{ [me showZooms]; });
    _zoom.toolTip = _zoom.accessibilityLabel = L(@"Size of the page");
    _zoom.refusesFirstResponder = YES;
    _wide = [MGReadButton symbol:@"arrow.left.and.right" tip:L(@"Width of the window (W)") run:^{ [me fit:MGFitWidth scale:0]; }];
    _whole = [MGReadButton symbol:@"rectangle.portrait" tip:L(@"Whole page (P)") run:^{ [me fit:MGFitPage scale:0]; }];
    _slider = [NSSlider sliderWithValue:0 minValue:0 maxValue:1 target:self action:@selector(slid:)];
    _slider.controlSize = NSControlSizeSmall;
    _slider.refusesFirstResponder = YES;
    _slider.toolTip = _slider.accessibilityLabel = L(@"Place in the book");
    for (NSView *v in @[_before, _number, _of, _after, _note, _slider, _smaller, _zoom, _larger, _wide, _whole]) [_foot addSubview:v];
}

#pragma mark Settings

- (BOOL)wantsBook { return [Settings() boolForKey:@"bookView"]; }
- (BOOL)isBookView { return [_pages isKindOfClass:MGSpread.class]; }
- (MGSheets *)sheets { return [_pages isKindOfClass:MGSheets.class] ? (MGSheets *)_pages : nil; }
- (MGSpread *)spread { return self.isBookView ? (MGSpread *)_pages : nil; }

- (MGDress)dress {
    NSUserDefaults *s = Settings();
    NSInteger size = [s integerForKey:@"bookSize"], face = [s integerForKey:@"bookFont"];
    return (MGDress){ .look = { size ? MAX(Smallest, MIN(Largest, size)) : Usual, face >= 0 && face < MGFaceCount ? (MGFace)face : MGFaceSerif, [s objectForKey:@"bookJustify"] ? [s boolForKey:@"bookJustify"] : YES },
        .paper = MGPapers[self.paper], .turned = _turned };
}
- (MGTheme *)theme { return _theme ?: MGTheme.current; }
/// Everything around the pages in the colours of the page.
- (void)repaint {
    BOOL book = [MGBook reads:self.path];   // before it is open, so that nothing bright flashes
    _theme = book ? [MGTheme themeOfPage:MGPapers[self.paper]] : nil;
    MGTheme *t = self.theme;
    self.window.appearance = _theme.appearance;
    self.window.backgroundColor = t.chrome;
    _stage.color = self.isFull ? Of(0x101012) : MGFade(t.text, (_theme ? _theme.dark : IsDark()) ? 0.04 : 0.1);
    _dye.paper = MGPapers[self.paper];
    for (NSTextField *f in @[_title, _of, _note]) f.textColor = t.dim;
    _views.selectedSegmentBezelColor = _slider.trackFillColor = t.chosen;
    for (MGReadButton *b in [_tools arrayByAddingObjectsFromArray:@[_before, _after, _smaller, _larger, _wide, _whole]]) [b repaint];
    [_side repaint];
    _root.needsLayout = YES;
    if (!_panel) return;
    _panel.needsDisplay = YES;
    _found.textColor = t.dim;
    [_lines.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; }];
    if (_kind == MGPanelLook || _kind == MGPanelColor) { MGPanelKind kind = _kind; [self closePanel]; [self openPanel:kind]; }
}
- (void)usePaper:(NSInteger)paper {
    [Settings() setObject:MGPapers[paper].name forKey:@"bookColor"];
    [self repaint];
    [self dressAgain];
    [self say:[NSString stringWithFormat:L(@"Color of the page: %@"), PaperNames()[(NSUInteger)paper]]];
}
- (void)nextPaper:(BOOL)forward { [self usePaper:(self.paper + (forward ? 1 : MGPaperCount - 1)) % MGPaperCount]; }
- (NSInteger)paper {
    NSString *chosen = [Settings() stringForKey:@"bookColor"];
    for (NSInteger i = 0; i < MGPaperCount; i++) if ([chosen isEqualToString:MGPapers[i].name]) return i;
    return IsDark() ? MGPaperNight : MGPaperWhite;
}
- (uint32_t)ground { return _doc.isBook ? MGPapers[self.paper].back : 0xffffff; }
- (MGTurning)turning { NSInteger t = [Settings() integerForKey:@"bookTurn"]; return t >= 0 && t <= MGTurnNone ? (MGTurning)t : MGTurnLeaf; }
- (BOOL)two { return [Settings() objectForKey:@"bookTwo"] ? [Settings() boolForKey:@"bookTwo"] : YES; }
- (NSString *)zoomKey { return _doc.isBook ? @"bookZoom" : @"pdfZoom"; }
- (MGFit)savedFit {
    NSString *z = [Settings() stringForKey:self.zoomKey];
    if ([z isEqualToString:@"width"]) return (MGFit){ MGFitWidth, 0 };
    if ([z isEqualToString:@"page"]) return (MGFit){ MGFitPage, 0 };
    double by = z.doubleValue;
    return by >= 0.4 && by <= 4 ? (MGFit){ MGFitExact, by } : (MGFit){ MGFitAuto, 0 };
}
- (void)saveFit:(MGFit)fit {
    [Settings() setObject:fit.kind == MGFitAuto ? @"auto" : fit.kind == MGFitWidth ? @"width" : fit.kind == MGFitPage ? @"page" : [NSString stringWithFormat:@"%.3f", fit.scale] forKey:self.zoomKey];
}

#pragma mark Opening

- (NSString *)path { return _list.current.path; }

- (void)load:(MGBlock)failed {
    [self letGo];
    NSUInteger ticket = ++_ticket;
    NSString *path = self.path;
    BOOL isBook = [MGBook reads:path];
    self.window.title = path.lastPathComponent;
    self.window.representedURL = [NSURL fileURLWithPath:path];
    _turned = 0;
    [self repaint];
    [_side point];
    [self hold];
    // A slow disk: the window comes before the file.
    if (!self.window.visible) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 4), dispatch_get_main_queue(), ^{
        if (ticket != self->_ticket || self->_closed || self.window.visible) return;
        [self showInstead:@[MGNote(L(@"Opening…"))]];
        [self showWindow:nil];
        [self.window makeKeyAndOrderFront:nil];
    });
    [MGReadDoc open:path dress:self.dress asBook:isBook && self.wantsBook then:^(MGReadDoc *doc, NSString *problem) {
        if (ticket != self->_ticket || self->_closed) { [doc close]; return; }
        if (!doc && !problem.length && failed) { failed(); [self.window close]; return; }
        if (doc) [self take:doc]; else [self say:problem.length ? problem : L(@"There is no preview for this kind of file.") title:nil cover:nil];
        if (!self.window.visible) [self showWindow:nil];
        [self.window makeKeyAndOrderFront:nil];
        [self focus];
        [self giveHeld];
    }];
}

/// Nothing typed after the key that opens a book may act on the files behind it, and nothing of it is lost: the keys wait here until there are pages to give them to.
- (void)hold {
    if (!_held) _asker = NSApp.keyWindow;
    _held = [NSMutableArray array];
}
+ (BOOL)holds:(NSEvent *)e { return current && current->_held && [current holds:e]; }
- (BOOL)holds:(NSEvent *)e {
    NSWindow *w = self.window;
    BOOL ours = e.window == w;
    if (w.attachedSheet || (!ours && (w.visible || (_asker && e.window != _asker)))) return NO;
    NSEventModifierFlags flags = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
    BOOL cmd = flags == NSEventModifierFlagCommand;
    NSString *text = e.charactersIgnoringModifiers.lowercaseString;
    unichar c = text.length ? [text characterAtIndex:0] : 0;
    if (cmd && (c == 'q' || c == 'h' || c == 'm')) return NO;
    BOOL first = !_held.count, pages = self.sheets || self.spread;
    // The first pages are there and the rest is counted: only what needs the number of a page waits.
    if (pages && first && !(cmd && c == 'g') && c != NSEndFunctionKey) return NO;
    if ((c == 27 && !flags) || (cmd && c == 'w') || (first && c == ' ' && !e.isARepeat)) { [_held removeAllObjects]; [w close]; return YES; }
    if (first && c == ' ') return YES;
    if (first && ours && !flags && (c == 'n' || c == 'b' || c == 'l')) return NO;
    [_held addObject:e];
    return YES;
}
/// In the order in which they were typed.
- (void)giveHeld {
    BOOL pages = self.sheets || self.spread;
    if (pages && _doc.plan->isPart) return;
    NSArray<NSEvent *> *held = pages ? _held : nil;
    _held = nil;
    for (NSUInteger i = 0; i < held.count && !_closed; i++) {
        if (_held) { [_held addObjectsFromArray:[held subarrayWithRange:NSMakeRange(i, held.count - i)]]; return; }   // one of them went to another file
        NSEvent *e = held[i];
        e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:e.modifierFlags timestamp:e.timestamp windowNumber:self.window.windowNumber context:nil characters:e.characters charactersIgnoringModifiers:e.charactersIgnoringModifiers isARepeat:e.isARepeat keyCode:e.keyCode];
        if (!(e.modifierFlags & NSEventModifierFlagCommand)) [self.window sendEvent:e];
        else if (![self.window performKeyEquivalent:e] && self.window.keyWindow) [NSApp.mainMenu performKeyEquivalent:e];
    }
}

- (void)take:(MGReadDoc *)doc {
    _doc = doc;
    MGBookPlace place = { 0, 0 };
    BOOL known;
    NSArray<NSValue *> *marks;
    [MGBookPlaces of:doc.key place:&place known:&known marks:&marks];
    _marks = [marks mutableCopy];
    if (doc.isLocked) { [self showLocked]; return; }
    if (doc.needsPassword) { [self askPassword]; return; }
    [self makePages];
    if (known) [self reveal:MGToPlace(place)];
    _placed = YES;
    if (doc.plan->isPart) {
        __weak MGRead *me = self;
        [doc dress:self.dress then:^{ [me replanned]; }];
    }
    [self tell];
    [self tellDetails];
}

- (void)letGo {
    [self keepPlace];
    [self closePanel];
    [_popover close];
    if (_finding) _finding->dropped = YES;
    _finding = nil;
    _wanted = nil;
    [_trail removeAllObjects];
    [self dropPages];
    [_doc close];
    _doc = nil;
    _placed = NO;
    _marks = nil;
    _hits = nil;
}
- (void)dropPages { _secret = nil; _unlock = nil; [self.spread close]; [_pages removeFromSuperview]; _pages = nil; [_told removeFromSuperview]; _told = nil; }

/// The view that is chosen, for the same file.
- (void)makePages {
    [self dropPages];
    __weak MGRead *me = self;
    BOOL asBook = _doc.isBook && self.wantsBook && [MGSpread prepare];
    if (asBook) {
        MGSpread *s = [[MGSpread alloc] initWith:_doc two:self.two turning:self.turning];
        s.moved = ^{ [me moved]; };
        s.followed = ^(MGBookLink *link, NSString *words) { [me follow:link words:words]; };
        _pages = s;
    } else {
        MGSheets *s = [[MGSheets alloc] initWith:_doc fit:self.savedFit];
        s.moved = ^{ [me moved]; };
        s.zoomed = ^{ [me tellZoom]; };
        s.followed = ^(MGBookLink *link, NSString *words) { [me follow:link words:words]; };
        _pages = s;
    }
    _pages.frame = _stage.bounds;
    _pages.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_stage addSubview:_pages positioned:NSWindowBelow relativeTo:_panel];
    if (_doc.isFixed) [self tellFixed];
    [(id)_pages replan:self.ground];
    [self showWords];
    _root.needsLayout = YES;
    [_root layoutSubtreeIfNeeded];
}

/// The same pages, or others, of the same file.
- (void)replanned { [(id)_pages replan:self.ground]; [self tell]; [self tellDetails]; if (_kind == MGPanelContents) _lines.count = self.lineCount; [self giveHeld]; }

- (void)dressAgain {
    MGBookPlace place;
    BOOL known = [self place:&place];
    __weak MGRead *me = self;
    [_doc dress:self.dress then:^{
        MGRead *s = me;
        if (!s || !s->_doc) return;
        [s replanned];
        if (known) [s reveal:MGToPlace(place)];
    }];
}

- (BOOL)place:(MGBookPlace *)place {
    if (self.sheets) return [self.sheets place:place];
    NSUInteger page = self.spread.page;
    if (!self.spread || !page || page >= _doc.plan->count) return NO;
    *place = _doc.plan->places[page];
    return YES;
}
- (void)reveal:(MGGoal)goal {
    if (self.sheets) { [self.sheets reveal:goal]; return; }
    [self.spread go:goal.kind == MGGoalPage ? goal.page : [_doc.plan pageOf:goal.place]];
}
- (void)keepPlace {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(keepPlace) object:nil];
    if (!_doc.key || !_pages || !_placed || _doc.isLocked || _doc.needsPassword) return;
    MGBookPlace place;
    BOOL known = [self place:&place];
    [MGBookPlaces keep:_doc.key place:known ? &place : NULL marks:_marks];
}

- (void)goTo:(NSUInteger)index {
    if (index >= _list.files.count || index == _list.index) { [_side point]; return; }
    [self letGo];
    _list.index = index;
    [self load:nil];
}
- (void)goFile:(NSInteger)by { NSInteger to = (NSInteger)_list.index + by; if (to >= 0 && to < (NSInteger)_list.files.count) [self goTo:(NSUInteger)to]; }

#pragma mark Instead of pages

- (NSTextField *)heading:(NSString *)text {
    NSTextField *f = MGNote(text);
    f.textColor = self.theme.text;
    f.font = [NSFont systemFontOfSize:17 weight:NSFontWeightSemibold];
    f.alignment = NSTextAlignmentCenter;
    f.maximumNumberOfLines = 4;
    f.preferredMaxLayoutWidth = 420;
    [f.widthAnchor constraintEqualToConstant:420].active = YES;
    return f;
}

- (void)say:(NSString *)text title:(NSString *)title cover:(NSImage *)cover {
    [self dropPages];
    __weak MGRead *me = self;
    NSMutableArray<NSView *> *views = [NSMutableArray array];
    if (cover) {
        NSImageView *image = [NSImageView imageViewWithImage:cover];
        image.imageScaling = NSImageScaleProportionallyUpOrDown;
        [image.widthAnchor constraintEqualToConstant:220].active = YES;
        [image.heightAnchor constraintEqualToConstant:round(220 * cover.size.height / MAX(1, cover.size.width))].active = YES;
        [views addObject:image];
    }
    if (title.length) [views addObject:[self heading:title]];
    NSTextField *words = MGNote(text);
    words.alignment = NSTextAlignmentCenter;
    words.preferredMaxLayoutWidth = 420;
    [words.widthAnchor constraintEqualToConstant:420].active = YES;
    [views addObject:words];
    [views addObject:MGGitPush(L(@"Open in another program"), nil, ^{ [me openOutside]; })];
    [self showInstead:views];
}

/// In the middle, where the pages would be.
- (void)showInstead:(NSArray<NSView *> *)views {
    NSStackView *all = MGColumn(views);
    all.alignment = NSLayoutAttributeCenterX;
    all.spacing = 14;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *page = [[NSView alloc] initWithFrame:_stage.bounds];
    page.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [page addSubview:all];
    [NSLayoutConstraint activateConstraints:@[[all.centerXAnchor constraintEqualToAnchor:page.centerXAnchor], [all.centerYAnchor constraintEqualToAnchor:page.centerYAnchor], [all.widthAnchor constraintLessThanOrEqualToConstant:460]]];
    _pages = page;
    [_stage addSubview:page positioned:NSWindowBelow relativeTo:_panel];
    [self tell];
    _root.needsLayout = YES;
}

/// The password is nowhere kept: not in the settings, not in the log.
- (void)askPassword {
    [self dropPages];
    MGReadDoc *doc = _doc;
    NSTextField *title = [self heading:[NSString stringWithFormat:L(@"“%@” is protected with a password"), self.path.lastPathComponent]], *wrong = MGLabel(@"", self.theme.bad);
    _secret = MGSecretField();
    _secret.accessibilityLabel = L(@"Password");
    _secret.target = self;
    [_secret.widthAnchor constraintEqualToConstant:260].active = YES;
    __weak MGRead *me = self;
    MGBlock open = ^{
        MGRead *s = me;
        NSString *password = s->_secret.stringValue;
        if (!password.length || s->_doc != doc) return;
        [doc unlock:password then:^(BOOL fits) {
            MGRead *r = me;
            if (!r || r->_doc != doc || !r->_secret) return;
            if (fits) { [r take:doc]; [r focus]; return; }
            wrong.stringValue = L(@"This password does not fit. Try again.");
            NSAccessibilityPostNotificationWithUserInfo(r.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: wrong.stringValue, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh) });
            [r.window makeFirstResponder:r->_secret];
            [r->_secret selectText:nil];
        }];
    };
    _unlock = open;
    _secret.action = @selector(passwordTyped:);
    [(NSTextFieldCell *)_secret.cell setSendsActionOnEndEditing:NO];
    [self showInstead:@[title, _secret, wrong, MGGitPush(L(@"Open"), nil, open)]];
}
- (void)passwordTyped:(id)sender { if (_unlock) _unlock(); }

- (void)showLocked {
    MGReadDoc *doc = _doc;
    NSString *title = doc.authors.length ? [NSString stringWithFormat:@"%@\n%@", doc.title, doc.authors] : doc.title;
    NSString *why = L(@"This book cannot be opened here: its shop has locked it against other programs (DRM). You can open it in the program of that shop.");
    [self say:why title:title cover:nil];
    [doc sheet:0 width:440 words:nil make:^id(CGContextRef to) { return CFBridgingRelease(CGBitmapContextCreateImage(to)); } then:^(id image) {
        if (image && self->_doc == doc) [self say:why title:title cover:[[NSImage alloc] initWithCGImage:(__bridge CGImageRef)image size:NSMakeSize(220, 330)]];
    }];
}

/// Books with a layout of their own for each page lose it here, and that is said.
- (void)tellFixed {
    _told = MGNote(L(@"Every page of this book has its own layout. Here you see its text and pictures, not the look from print."));
    _told.alignment = NSTextAlignmentCenter;
    [_root addSubview:_told];
}

#pragma mark Layout

- (BOOL)isFull { return (self.window.styleMask & NSWindowStyleMaskFullScreen) != 0; }
- (NSString *)sideKey { return self.wantsBook && _doc.isBook ? @"lookSideBook" : @"lookSidePages"; }
- (BOOL)seesFiles {
    NSNumber *said = [Settings() objectForKey:self.sideKey];
    return _list.files.count > 1 && !self.isFull && (said ? said.boolValue : !(self.wantsBook && _doc.isBook)) && _root.bounds.size.width >= FilesFrom;
}
- (void)toggleFiles {
    if (_list.files.count < 2 || self.isFull) return;
    BOOL show = !self.seesFiles;
    [Settings() setBool:show forKey:self.sideKey];
    if (show && _root.bounds.size.width < FilesFrom) {
        NSRect f = self.window.frame;
        f.size.width = FilesFrom + 40;
        [self.window setFrame:[self.window constrainFrameRect:f toScreen:self.window.screen] display:YES];
    }
    _root.needsLayout = YES;
}

- (void)arrange {
    CGFloat wide = _root.bounds.size.width, high = _root.bounds.size.height;
    BOOL full = self.isFull, files = self.seesFiles;
    CGFloat side = files ? FilesWide : 0, note = 0, panel = _panel ? MIN(PanelWide, wide - 24) + 10 : 0, least = self.isBookView ? 700 : 560;
    // The pages move aside for a panel where there is room. An open book does that only for what was found, as it gets smaller.
    if (_panel && !full && wide - panel >= least && (_kind == MGPanelFind || !self.isBookView)) side = MAX(side, panel);
    _head.frame = NSMakeRect(0, 0, wide, HeadHigh);
    _foot.frame = NSMakeRect(0, high - FootHigh, wide, FootHigh);
    _side.hidden = !files;
    _side.frame = NSMakeRect(wide - FilesWide, HeadHigh, FilesWide, high - HeadHigh - FootHigh);
    _told.hidden = full;
    if (_told && !full) {
        note = ceil([_told.cell cellSizeForBounds:NSMakeRect(0, 0, wide - side - 40, 1000)].height) + 12;
        _told.frame = NSMakeRect(20, HeadHigh + 4, wide - side - 40, note - 8);
    }
    // In full screen the bars lie over the pages, so that nothing moves when they go.
    NSRect stage = full ? _root.bounds : NSMakeRect(0, HeadHigh + note, wide - side, high - HeadHigh - FootHigh - note);
    if (!NSEqualRects(_stage.frame, stage)) _stage.frame = stage;
    _head.layer.backgroundColor = _foot.layer.backgroundColor = full ? self.theme.chrome.CGColor : NULL;
    [self arrangeHead:wide];
    [self arrangeFoot:wide];
    [self arrangePanel];
}

- (void)arrangeHead:(CGFloat)wide {
    enum { Button = 32, Tall = 28 };
    BOOL pages = self.sheets || self.spread, book = pages && _doc.isBook;
    _views.hidden = !book;
    _back.hidden = !pages || !_trail.count;
    _contents.hidden = _find.hidden = _mark.hidden = !pages;
    _look.hidden = _dye.hidden = !book;
    _rotate.hidden = !pages || _doc.isBook;
    _files.hidden = _list.files.count < 2 || self.isFull;
    _files.isOn = self.seesFiles;
    CGFloat x = wide - 12;
    for (MGReadButton *b in _tools.reverseObjectEnumerator) if (!b.hidden) { x -= Button; b.frame = NSMakeRect(x, (HeadHigh - Tall) / 2, Button, Tall); x -= 2; }
    if (book) {
        NSSize s = _views.fittingSize;
        x -= 12 + s.width;
        _views.frame = NSMakeRect(x, round((HeadHigh - s.height) / 2), s.width, s.height);
    }
    CGFloat t = ceil(_title.fittingSize.height);
    _title.frame = NSMakeRect(18, round((HeadHigh - t) / 2), MAX(0, x - 18 - 14), t);
}

- (void)arrangeFoot:(CGFloat)wide {
    enum { Button = 32, Tall = 28, Field = 52, Zoom = 74, Gap = 6 };
    BOOL pages = self.sheets || self.spread, book = self.isBookView;
    _foot.hidden = !pages;
    if (!pages) return;
    for (NSView *v in @[_smaller, _larger, _zoom, _wide, _whole]) v.hidden = book;
    _slider.hidden = !book;
    void (^put)(NSView *, CGFloat, CGFloat, CGFloat) = ^(NSView *v, CGFloat x, CGFloat w, CGFloat h) { v.frame = NSMakeRect(x, round((FootHigh - h) / 2), w, h); };
    CGFloat number = ceil(_number.fittingSize.height), label = ceil(_of.fittingSize.height), of = ceil([_of.cell cellSize].width);
    CGFloat x = 12;
    put(_before, x, Button, Tall); x += Button + Gap;
    put(_number, x, Field, number); x += Field + Gap;
    put(_of, x, of, label); x += of + Gap;
    put(_after, x, Button, Tall); x += Button + 10;
    CGFloat right = wide - 12;
    if (!book) {
        for (NSView *v in @[_whole, _wide, _larger, _zoom, _smaller]) { CGFloat w = v == _zoom ? Zoom : Button; right -= w; put(v, right, w, v == _zoom ? ceil(_zoom.intrinsicContentSize.height) : Tall); right -= v == _wide ? 10 : 4; }
    } else {
        CGFloat w = MAX(120, (right - x) * 0.55), h = ceil(_slider.intrinsicContentSize.height);
        right -= w;
        put(_slider, right, w, h);
    }
    put(_note, x, MAX(0, right - x - 12), label);
}

- (void)windowDidEnterFullScreen:(NSNotification *)n { [self repaint]; _root.needsLayout = YES; [self showBars]; }
- (void)windowDidExitFullScreen:(NSNotification *)n { [self repaint]; [self hideBars:NO]; _root.needsLayout = YES; }
- (void)windowDidResize:(NSNotification *)n { _root.needsLayout = YES; }
- (void)windowWillClose:(NSNotification *)n {
    _ticket++;
    _held = nil;
    [self letGo];
    _closed = YES;
    [_clock invalidate];
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (current == self) current = nil;
    __strong MGRead *me = self;
    dispatch_async(dispatch_get_main_queue(), ^{ (void)me; });
}
- (void)closeTab:(id)sender { [self.window performClose:sender]; }
- (void)focus { [self.window makeFirstResponder:_secret ?: self.sheets ? self.sheets.documentView : _pages]; }

- (void)showBars { _movedAt = CFAbsoluteTimeGetCurrent(); [self hideBars:NO]; }
- (void)hideBars:(BOOL)hide {
    if (_hidden == hide) return;
    _hidden = hide;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = MGMotion() ? 0.2 : 0; self->_head.animator.alphaValue = self->_foot.animator.alphaValue = hide ? 0 : 1; }];
    if (hide) [NSCursor setHiddenUntilMouseMoves:YES];
}
/// The text of the pages that are open, for VoiceOver. It is only read when somebody listens.
- (void)voice {
    NSView *view = self.sheets ? self.sheets.documentView : self.spread;
    MGReadPlan *plan = _doc.plan;
    if (!view || !plan->count) return;
    NSUInteger page = self.page, end = self.spread ? self.spread.endPage : page;
    NSString *now = [NSString stringWithFormat:@"%p %p %lu %lu", view, plan, page, end];
    if ([now isEqualToString:_voiced]) return;
    BOOL first = !_voiced || ![_voiced hasPrefix:[NSString stringWithFormat:@"%p", view]];
    _voiced = now;
    NSMutableString *all = [NSMutableString string];
    for (NSUInteger n = page; n <= end; n++) [_doc text:n then:^(MGPageText *text) {
        if (text->text.length) [all appendFormat:@"%@%@", all.length ? @"\n" : @"", text->text];
        if (n < end || ![self->_voiced isEqualToString:now]) return;
        for (NSString *sign in @[@"\uFFFC", @"\u00AD"]) [all replaceOccurrencesOfString:sign withString:@"" options:0 range:NSMakeRange(0, all.length)];
        NSString *name = plan->isPart ? self->_doc.title : [NSString stringWithFormat:L(@"Page %@ of %@"), Number(page + 1), Number(plan->count)];
        view.accessibilityElement = YES;
        view.accessibilityRole = NSAccessibilityStaticTextRole;
        view.accessibilityLabel = name;
        view.accessibilityValue = all.length ? all : self->_doc.title;
        NSAccessibilityPostNotification(view, NSAccessibilityValueChangedNotification);
        if (!first) NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: name, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityMedium) });
    }];
}

- (void)tick {
    if (NSWorkspace.sharedWorkspace.voiceOverEnabled) [self voice];
    if (!self.isFull || _panel || self.isTyping) { [self hideBars:NO]; return; }
    NSPoint p = self.window.mouseLocationOutsideOfEventStream;
    if (CFAbsoluteTimeGetCurrent() - _movedAt < 2.5 || NSPointInRect([_foot convertPoint:p fromView:nil], _foot.bounds) || NSPointInRect([_head convertPoint:p fromView:nil], _head.bounds)) return;
    [self hideBars:YES];
}

#pragma mark What the bars say

- (NSUInteger)page { return self.sheets ? self.sheets.page : self.spread.page; }

- (void)moved {
    [self tellPage];
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(keepPlace) object:nil];
    if (_placed) [self performSelector:@selector(keepPlace) withObject:nil afterDelay:2 inModes:@[NSRunLoopCommonModes]];
}

- (void)tell {
    NSString *name = _doc.title.length ? _doc.title : @"";
    _title.stringValue = name.length && _doc.authors.length ? [NSString stringWithFormat:@"%@, %@", name, _doc.authors] : name;
    _title.toolTip = _title.stringValue;
    _views.selectedSegment = self.isBookView;
    [self tellPage];
    [self tellZoom];
    _root.needsLayout = YES;
}

- (void)tellPage {
    MGReadPlan *plan = _doc.plan;
    if (!plan || !plan->count || (!self.sheets && !self.spread)) return;
    NSUInteger page = self.page, end = self.spread ? self.spread.endPage : page;
    // In a part of the book the numbers are not known yet.
    NSString *number = plan->isPart ? @"" : [NSString stringWithFormat:@"%lu", page + 1], *of = plan->isPart ? @"" : [NSString stringWithFormat:L(@"of %@"), Number(plan->count)];
    if (!_number.currentEditor) _number.stringValue = number;
    if (![_of.stringValue isEqualToString:of]) { _of.stringValue = of; _root.needsLayout = YES; }
    _before.enabled = page > 0;
    _after.enabled = end + 1 < plan->count;
    _slider.maxValue = MAX(1, plan->count - 1);
    if (!_slider.cell.isHighlighted) _slider.doubleValue = page;
    BOOL marked = [self markOn:page to:end] != NSNotFound;
    if (_mark.isOn != marked) { _mark.isOn = marked; _mark.image = MGSymbol(marked ? @"bookmark.fill" : @"bookmark", L(@"Bookmark (D)")); }
    if (!_said) _note.stringValue = plan->isPart ? @"" : [self left:end];
    if (_kind == MGPanelContents) _lines.table.needsDisplay = YES;
}
- (void)tellDetails {
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    if (_doc.title.length) [rows addObject:@[L(@"Title"), _doc.title]];
    if (_doc.authors.length) [rows addObject:@[L(@"Author"), _doc.authors]];
    if (_doc.plan && !_doc.plan->isPart && !_doc.isLocked) [rows addObject:@[L(@"Pages|count"), Number(_doc.plan->count)]];
    MGItem *item = _list.current.item;
    [_side tell:rows heading:_doc.isBook ? L(@"Book|view") : @"PDF" of:item];
}

/// How many pages until the next chapter.
- (NSString *)left:(NSUInteger)page {
    MGReadPlan *plan = _doc.plan;
    NSUInteger chapter = [plan chapterOf:page];
    if (chapter == NSNotFound) return @"";
    NSUInteger next = plan->count;
    for (NSUInteger i = chapter + 1; i < plan->chapters.count; i++) { NSUInteger p = [plan pageOf:plan->chapters[i]->place]; if (p > page) { next = p; break; } }
    return next > page + 1 ? [NSString stringWithFormat:L(@"Left in the chapter: %@"), Number(next - page - 1)] : @"";
}
- (void)tellZoom {
    if (!self.sheets) return;
    _zoom.title = [NSNumberFormatter localizedStringFromNumber:@(round(self.sheets.scale * 100) / 100) numberStyle:NSNumberFormatterPercentStyle];
    MGFit fit = self.sheets.fit;
    _wide.isOn = fit.kind == MGFitWidth;
    _whole.isOn = fit.kind == MGFitPage;
    if (_placed) [self saveFit:fit];
}

/// Something short at the place of the pages that are left.
- (void)say:(NSString *)text {
    NSUInteger said = ++_said;
    _note.stringValue = text;
    NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text, NSAccessibilityPriorityKey: @(NSAccessibilityPriorityHigh) });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 4 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (self->_said == said) { self->_said = 0; [self tellPage]; } });
}

#pragma mark Commands

- (void)turn:(BOOL)forward { if (self.sheets) [self.sheets turn:forward]; else [self.spread turn:forward]; }
- (void)numberTyped:(NSTextField *)sender {
    NSInteger n = sender.stringValue.integerValue;
    [self focus];
    if (n > 0 && _doc && !_doc.plan->isPart) [self reveal:MGToPage(MIN((NSUInteger)n, _doc.plan->count) - 1)];
    [self tellPage];
}
- (void)slid:(NSSlider *)sender { NSUInteger page = (NSUInteger)llround(sender.doubleValue); if (page != self.page) [self reveal:MGToPage(page)]; }
- (void)fit:(MGFitKind)kind scale:(double)scale { self.sheets.fit = (MGFit){ kind, scale }; [self tellZoom]; }
- (void)showZooms {
    __weak MGRead *me = self;
    NSMenu *m = [NSMenu new];
    MGFit now = self.sheets.fit;
    void (^add)(NSString *, MGFitKind, double, BOOL) = ^(NSString *title, MGFitKind kind, double scale, BOOL on) { MGGitItem(m, title, nil, ^{ [me fit:kind scale:scale]; }).state = on; };
    add([L(@"Automatic") stringByAppendingString:@"  ⌘0"], MGFitAuto, 0, now.kind == MGFitAuto);
    add(L(@"Width of the window (W)"), MGFitWidth, 0, now.kind == MGFitWidth);
    add(L(@"Whole page (P)"), MGFitPage, 0, now.kind == MGFitPage);
    [m addItem:NSMenuItem.separatorItem];
    const double sizes[] = { 0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4 };
    for (int i = 0; i < 8; i++) add([NSNumberFormatter localizedStringFromNumber:@(sizes[i]) numberStyle:NSNumberFormatterPercentStyle], MGFitExact, sizes[i], now.kind == MGFitExact && fabs(now.scale - sizes[i]) < 0.005);
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, -4) inView:_zoom];
}
- (void)chooseView:(NSSegmentedControl *)sender { [self useBook:sender.selectedSegment == 1]; }
- (void)useBook:(BOOL)book {
    if (!_doc.isBook || _doc.isLocked || book == self.isBookView) return;
    MGBookPlace place;
    BOOL known = [self place:&place];
    [Settings() setBool:book forKey:@"bookView"];
    _placed = NO;
    if (_kind == MGPanelLook) [self closePanel];   // its lines are others
    [self makePages];
    if (known) [self reveal:MGToPlace(place)];
    _placed = YES;
    [self tell];
    [self focus];
}
- (void)rotate:(int)by { if (!_doc || _doc.isBook) return; _turned = (_turned + by + 4) % 4; [self dressAgain]; }
- (void)resize:(int)by {
    if (!_doc.isBook) return;
    double size = MAX(Smallest, MIN(Largest, self.dress.look.size + by));
    if (size == self.dress.look.size) return;
    [Settings() setInteger:(NSInteger)size forKey:@"bookSize"];
    [self say:[NSString stringWithFormat:L(@"Size of letters: %@"), Number((NSUInteger)size)]];
    [self tellLook];
    [self dressAgain];
}
- (void)openOutside { [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:self.path]]; }
- (void)showMore {
    __weak MGRead *me = self;
    NSMenu *m = [NSMenu new];
    NSString *path = self.path;
    MGGitItem(m, L(@"Open in another program"), @"arrow.up.forward.square", ^{ [me openOutside]; });
    MGGitItem(m, L(@"Show in Finder"), @"folder", ^{ [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:path]]]; });
    MGGitItem(m, L(@"Copy Path"), @"doc.on.doc", ^{ MGCopyText(path); });
    [m addItem:NSMenuItem.separatorItem];
    MGGitItem(m, L(@"Full screen (F)"), @"arrow.up.left.and.arrow.down.right", ^{ [me.window toggleFullScreen:nil]; });
    [m popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, -4) inView:_more];
}

- (void)copyMarked {
    __weak MGRead *me = self;
    [self.sheets marked:^(NSString *text) { if (!text.length) return; MGCopyText(text); [me say:L(@"Text copied.")]; }];
}
- (void)copy:(id)sender { [self copyMarked]; }

#pragma mark Bookmarks

- (NSUInteger)markOn:(NSUInteger)page to:(NSUInteger)end {
    return [_marks indexOfObjectPassingTest:^BOOL(NSValue *v, NSUInteger i, BOOL *stop) { NSUInteger p = [self->_doc.plan pageOf:MGBookPlaceOf(v)]; return p >= page && p <= end; }];
}
- (void)toggleMark {
    if (!_marks || !_pages || !_doc.plan->count) return;
    NSUInteger page = self.page, end = self.spread ? self.spread.endPage : page, at = [self markOn:page to:end];
    if (at != NSNotFound) { [_marks removeObjectAtIndex:at]; [self say:L(@"Bookmark removed.")]; }
    else {
        if (!page && end) page = end;
        [_marks addObject:MGBookPlaceValue(_doc.plan->places[page])];
        [_marks sortUsingComparator:^NSComparisonResult(NSValue *a, NSValue *b) { return MGBookPlaceBefore(MGBookPlaceOf(a), MGBookPlaceOf(b)) ? NSOrderedAscending : NSOrderedDescending; }];
        [self say:L(@"Bookmark added. You will find it in the contents (T).")];
    }
    [self keepPlace];
    [self tellPage];
    if (_kind == MGPanelContents) [self fillContents];
}

#pragma mark Links

- (void)follow:(MGBookLink *)link words:(NSString *)words {
    __weak MGRead *me = self;
    if (link->address.length) {
        // The address is seen before anything is opened.
        NSURL *url = [NSURL URLWithString:link->address];
        NSString *kind = url.scheme.lowercaseString;
        if (![@[@"http", @"https", @"mailto"] containsObject:kind ?: @""]) return;
        NSMenu *m = [NSMenu new];
        NSString *shown = link->address.length > 90 ? [[link->address substringToIndex:88] stringByAppendingString:@"…"] : link->address;
        MGGitItem(m, shown, nil, nil);
        MGGitItem(m, L(@"Open in the Browser"), @"safari", ^{ [NSWorkspace.sharedWorkspace openURL:url]; });
        MGGitItem(m, L(@"Copy Address"), @"doc.on.doc", ^{ MGCopyText(url.absoluteString); });
        [m popUpMenuPositioningItem:nil atLocation:NSEvent.mouseLocation inView:nil];
        return;
    }
    if (!link->hasPlace) return;
    MGBookPlace place = link->place;
    words = [words stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL sign = words.length && words.length <= 5 && ![words containsString:@" "] && [words rangeOfCharacterFromSet:NSCharacterSet.letterCharacterSet.invertedSet].length;
    if (!_doc.isBook || !(link->isNote || sign)) { [self goLink:place]; return; }
    NSPoint at = [_stage convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    [_doc note:place then:^(NSString *text) { if (text.length) [me showNote:text at:at place:place]; else [me goLink:place]; }];
}
- (void)goLink:(MGBookPlace)place {
    MGBookPlace here;
    [_trail addObject:[self place:&here] ? MGBookPlaceValue(here) : NSNull.null];
    [self reveal:MGToPlace(place)];
    _root.needsLayout = YES;
}
- (void)goBack {
    id last = _trail.lastObject;
    if (!last) return;
    [_trail removeLastObject];
    [self reveal:last == NSNull.null ? MGToPage(0) : MGToPlace(MGBookPlaceOf(last))];
    _root.needsLayout = YES;
}
- (void)showNote:(NSString *)text at:(NSPoint)at place:(MGBookPlace)place {
    __weak MGRead *me = self;
    [_popover close];
    NSTextField *words = MGNote(text);
    words.selectable = YES;
    words.textColor = self.theme.text;
    words.preferredMaxLayoutWidth = 340;
    MGGitButton *go = MGGitPush(L(@"Go to the Note"), nil, ^{ MGRead *s = me; [s->_popover close]; [s goLink:place]; });
    NSStackView *all = MGColumn(@[words, go]);
    all.spacing = 12;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    MGPopCard *card = [MGPopCard new];
    card.stops = @[go];
    [card addSubview:all];
    [NSLayoutConstraint activateConstraints:@[[all.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16], [all.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [all.topAnchor constraintEqualToAnchor:card.topAnchor constant:14], [all.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14], [all.widthAnchor constraintLessThanOrEqualToConstant:340]]];
    NSViewController *c = [NSViewController new];
    c.view = card;
    _popover = [NSPopover new];
    _popover.contentViewController = c;
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.animates = MGMotion();
    _popover.appearance = self.theme.appearance;
    [_popover showRelativeToRect:NSMakeRect(at.x - 1, at.y - 6, 2, 12) ofView:_stage preferredEdge:NSRectEdgeMaxY];
}

#pragma mark Panels

- (void)toggle:(MGPanelKind)kind {
    BOOL same = _kind == kind;
    [self closePanel];
    if (!same && (self.sheets || self.spread)) [self openPanel:kind];
}
- (void)closePanel {
    if (!_panel) return;
    BOOL typed = self.isTyping;
    [_panel removeFromSuperview];
    _panel = nil;
    _kind = MGPanelNone;
    _lines = nil;
    _words = nil;
    _found = _size = nil;
    _papers = nil;
    _contents.isOn = _find.isOn = _look.isOn = _dye.isOn = NO;
    _root.needsLayout = YES;
    if (typed || self.window.firstResponder == self.window) [self focus];
}
- (void)openPanel:(MGPanelKind)kind {
    if ((kind == MGPanelLook || kind == MGPanelColor) && !_doc.isBook) return;
    _kind = kind;
    _panel = [MGReadPanel new];
    _panel.wantsLayer = YES;
    NSShadow *shadow = [NSShadow new];
    shadow.shadowBlurRadius = 18;
    shadow.shadowOffset = NSMakeSize(0, -4);
    shadow.shadowColor = [NSColor colorWithWhite:0 alpha:0.3];
    _panel.shadow = shadow;
    [_root addSubview:_panel];
    if (kind == MGPanelContents) { _contents.isOn = YES; [self makeContents]; }
    else if (kind == MGPanelFind) { _find.isOn = YES; [self makeFind]; }
    else if (kind == MGPanelLook) { _look.isOn = YES; [self makeLook]; }
    else { _dye.isOn = YES; [self makeColors]; }
    _root.needsLayout = YES;
    [_root layoutSubtreeIfNeeded];
    // The present chapter, with some of those around it.
    if (kind == MGPanelContents && _lines.selected >= 0) { NSInteger at = _lines.selected, last = (NSInteger)_lines.count - 1; [_lines.table scrollRowToVisible:0]; [_lines.table scrollRowToVisible:MIN(last, at + 8)]; [_lines.table scrollRowToVisible:at]; }
    if (kind == MGPanelFind) [self.window makeFirstResponder:_words];
}
- (void)arrangePanel {
    if (!_panel) return;
    NSRect all = _root.bounds;
    CGFloat most = all.size.height - HeadHigh - FootHigh - 20, high = most, wide = MIN(PanelWide, all.size.width - 24);
    if (_kind == MGPanelLook || _kind == MGPanelColor) {   // as wide as the words of the language need
        NSSize fits = _panel.subviews.firstObject.fittingSize;
        high = MIN(most, ceil(fits.height) + 32);
        wide = MIN(MAX(PanelWide, ceil(fits.width) + 32), all.size.width - 24);
    }
    _panel.frame = NSMakeRect(all.size.width - wide - 10, HeadHigh + 4, wide, high);
    if (_kind == MGPanelContents) _lines.frame = NSMakeRect(6, 8, wide - 12, high - 16);
    else if (_kind == MGPanelFind) {
        _words.frame = NSMakeRect(14, 14, wide - 28, 28);
        _found.frame = NSMakeRect(16, 48, wide - 32, 18);
        _lines.frame = NSMakeRect(6, 72, wide - 12, high - 80);
    } else { NSView *v = _panel.subviews.firstObject; v.frame = NSMakeRect(16, 16, wide - 32, high - 32); }
}

- (MGGitList *)listIn:(NSView *)panel {
    MGGitList *l = [MGGitList new];
    l.drawsBackground = NO;
    l.table.backgroundColor = NSColor.clearColor;
    l.table.usesAlternatingRowBackgroundColors = NO;
    l.isSoft = YES;
    l.gapOf = ^CGFloat(NSUInteger row) { return 0; };
    [panel addSubview:l];
    return l;
}

// The chapters, then the bookmarks below a heading of their own.
- (NSUInteger)lineCount { NSUInteger c = _doc.plan->chapters.count; return c + (_marks.count ? _marks.count + 1 : 0); }
- (void)makeContents {
    __weak MGRead *me = self;
    _lines = [self listIn:_panel];
    _lines.rowHeight = 30;
    _lines.table.accessibilityLabel = L(@"Contents");
    _lines.heightOf = ^CGFloat(NSUInteger row) { return [me heightOfLine:row]; };
    _lines.draw = ^(NSUInteger row, MGGitRow how) { [me drawLine:row how:how]; };
    _lines.spoken = ^NSString *(NSUInteger row) { return [me titleOfLine:row]; };
    _lines.tip = ^NSString *(NSUInteger row) { return [me titleOfLine:row]; };
    _lines.pressed = ^(NSUInteger row) { [me goLine:row]; };
    _lines.opened = ^{ MGRead *s = me; if (s->_lines.selected >= 0) [s goLine:(NSUInteger)s->_lines.selected]; };
    [self fillContents];
}
- (void)fillContents {
    NSUInteger count = self.lineCount, chapter = [_doc.plan chapterOf:self.page];
    _lines.count = count;
    if (!count) { [_lines say:L(@"This file has no contents. Mark a page with D to find it here.") symbol:@"list.bullet"]; return; }
    if (chapter != NSNotFound) _lines.selected = (NSInteger)chapter;
}
- (NSString *)titleOfLine:(NSUInteger)row {
    NSArray<MGChapter *> *chapters = _doc.plan->chapters;
    if (row < chapters.count) return chapters[row]->title;
    if (row == chapters.count) return L(@"Bookmarks");
    NSUInteger page = [self pageOfLine:row], chapter = [_doc.plan chapterOf:page];
    return chapter != NSNotFound ? chapters[chapter]->title : [NSString stringWithFormat:L(@"Page %@"), Number(page + 1)];
}
- (NSUInteger)pageOfLine:(NSUInteger)row {
    NSArray<MGChapter *> *chapters = _doc.plan->chapters;
    return [_doc.plan pageOf:row < chapters.count ? chapters[row]->place : MGBookPlaceOf(_marks[MIN(row - chapters.count - 1, _marks.count - 1)])];
}
/// The name of a line, in two rows when it is long.
- (NSAttributedString *)wordsOfLine:(NSUInteger)row here:(BOOL)here {
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByWordWrapping;
    return [[NSAttributedString alloc] initWithString:[self titleOfLine:row] ?: @"" attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:13 weight:here ? NSFontWeightSemibold : NSFontWeightRegular], NSForegroundColorAttributeName: self.theme.text, NSParagraphStyleAttributeName: style }];
}
- (NSRect)placeOfLine:(NSUInteger)row in:(NSRect)r {
    NSArray<MGChapter *> *chapters = _doc.plan->chapters;
    CGFloat in = row < chapters.count ? 14 * (MAX(1, MIN(5, chapters[row]->level)) - 1) : 22;
    return NSMakeRect(r.origin.x + in, r.origin.y, r.size.width - in - 40, r.size.height);
}
- (CGFloat)heightOfLine:(NSUInteger)row {
    if (row >= self.lineCount || row == _doc.plan->chapters.count) return 30;
    CGFloat wide = [self placeOfLine:row in:NSMakeRect(0, 0, MIN(PanelWide, _root.bounds.size.width - 24) - 12 - 24, 30)].size.width;
    return [[self wordsOfLine:row here:YES] size].width > wide ? 46 : 30;
}
- (void)drawLine:(NSUInteger)row how:(MGGitRow)how {
    MGTheme *t = self.theme;
    MGReadPlan *plan = _doc.plan;
    if (row >= self.lineCount) return;
    BOOL chapter = row < plan->chapters.count, heading = row == plan->chapters.count, here = chapter && [plan chapterOf:self.page] == row;
    NSRect r = NSInsetRect(how.frame, 12, 0);
    if (heading) { MGGitText(L(@"Bookmarks"), r, [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold], t.dim); return; }
    if (!chapter) MGGitSymbol(@"bookmark.fill", NSMakeRect(r.origin.x, r.origin.y, 14, 30), 11, t.accent);
    NSFont *digits = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    NSString *number = plan->isPart ? @"" : Number([self pageOfLine:row] + 1);
    CGFloat w = ceil([number sizeWithAttributes:@{ NSFontAttributeName: digits }].width);
    MGGitText(number, NSMakeRect(NSMaxX(r) - w, r.origin.y, w + 2, 30), digits, t.dim);
    NSAttributedString *words = [self wordsOfLine:row here:here];
    NSRect place = NSInsetRect([self placeOfLine:row in:r], 0, 7);
    [words drawWithRect:place options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine context:nil];
}
- (void)goLine:(NSUInteger)row {
    NSArray<MGChapter *> *chapters = _doc.plan->chapters;
    if (row >= self.lineCount || row == chapters.count) return;
    [self reveal:MGToPlace(row < chapters.count ? chapters[row]->place : MGBookPlaceOf(_marks[row - chapters.count - 1]))];
    if (_root.bounds.size.width < 900) [self closePanel];
}

- (void)makeFind {
    __weak MGRead *me = self;
    _words = MGSearchField(L(@"Find in the text"));
    _words.delegate = self;
    _found = MGLabel(@"", self.theme.dim);
    _found.font = [NSFont systemFontOfSize:11];
    [_panel addSubview:_words];
    [_panel addSubview:_found];
    _lines = [self listIn:_panel];
    _lines.rowHeight = 50;
    _lines.table.accessibilityLabel = L(@"Search results");
    _lines.draw = ^(NSUInteger row, MGGitRow how) { [me drawHit:row how:how]; };
    _lines.spoken = ^NSString *(NSUInteger row) { MGRead *s = me; if (row >= s->_hits.count) return nil; MGHit *h = s->_hits[row]; return [NSString stringWithFormat:@"%@%@%@", h->before, h->words, h->after]; };
    _lines.pressed = ^(NSUInteger row) { [me goHit:(NSInteger)row]; };
    _lines.chosen = ^{ MGRead *s = me; NSInteger row = s->_lines.selected; if (row >= 0 && row != s->_hit) [s goHit:row]; };
}
- (void)drawHit:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _hits.count) return;
    MGTheme *t = self.theme;
    MGHit *h = _hits[row];
    NSRect r = NSInsetRect(how.frame, 12, 5);
    NSFont *font = [NSFont systemFontOfSize:12];
    NSMutableParagraphStyle *lines = [NSMutableParagraphStyle new];
    lines.lineBreakMode = NSLineBreakByWordWrapping;
    NSMutableAttributedString *all = [NSMutableAttributedString new];
    [all appendAttributedString:[[NSAttributedString alloc] initWithString:h->before attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: t.text }]];
    [all appendAttributedString:[[NSAttributedString alloc] initWithString:h->words attributes:@{ NSFontAttributeName: [NSFont boldSystemFontOfSize:12], NSForegroundColorAttributeName: t.text, NSBackgroundColorAttributeName: [t mark:t.warn part:0.35] }]];
    [all appendAttributedString:[[NSAttributedString alloc] initWithString:h->after attributes:@{ NSFontAttributeName: font, NSForegroundColorAttributeName: t.text }]];
    [all addAttribute:NSParagraphStyleAttributeName value:lines range:NSMakeRange(0, all.length)];
    NSFont *digits = [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular];
    NSString *number = _doc.plan->isPart ? @"" : Number([_doc.plan pageOf:h->place] + 1);
    CGFloat w = ceil([number sizeWithAttributes:@{ NSFontAttributeName: digits }].width);
    [number drawAtPoint:NSMakePoint(NSMaxX(r) - w, r.origin.y + 1) withAttributes:@{ NSFontAttributeName: digits, NSForegroundColorAttributeName: t.dim }];
    r.size.width -= w + 10;
    [all drawWithRect:r options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine context:nil];
}

- (void)controlTextDidChange:(NSNotification *)n {
    if (n.object != _words) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(search) object:nil];
    [self performSelector:@selector(search) withObject:nil afterDelay:0.12];
}
- (void)search {
    if (_finding) _finding->dropped = YES;
    NSString *text = [_words.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL dense = NO;   // a Chinese or Japanese sign is a word already
    for (NSUInteger i = 0; i < text.length; i++) dense |= [text characterAtIndex:i] >= 0x2e80;
    NSMutableArray *hits = _hits = [NSMutableArray array];
    _hit = -1;
    _wanted = text.length >= (dense ? 1 : 3) ? MGPlain(text) : nil;
    _lines.count = 0;
    _found.stringValue = @"";
    [self showWords];
    if (!_wanted) return;
    __weak MGRead *me = self;
    _finding = [_doc find:_wanted found:^(NSArray<MGHit *> *more, BOOL over) {
        MGRead *s = me;
        if (!s || s->_hits != hits) return;
        BOOL full = hits.count + more.count >= MostHits;
        [hits addObjectsFromArray:[more subarrayWithRange:NSMakeRange(0, MIN(more.count, MostHits - hits.count))]];
        if (full) s->_finding->dropped = YES;
        if (more.count) { NSInteger selected = s->_lines.selected; s->_lines.count = hits.count; if (selected >= 0) s->_lines.selected = selected; }
        s->_found.stringValue = full ? [NSString stringWithFormat:L(@"First %@ results"), Number(hits.count)] : hits.count ? [NSString stringWithFormat:L(@"Found: %@"), Number(hits.count)] : over ? L(@"Nothing found") : @"";
    }];
}
- (void)showWords {
    if (self.sheets) { MGBookPlace now = _hit >= 0 && _hit < (NSInteger)_hits.count ? _hits[_hit]->place : (MGBookPlace){ 0, 0 }; [self.sheets show:_wanted now:_wanted && _hit >= 0 && _hits.count ? &now : NULL]; }
    else [self.spread show:_wanted];
}
- (void)goHit:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)_hits.count) return;
    _hit = row;
    if (_lines.selected != row) _lines.selected = row;
    [_lines.table scrollRowToVisible:row];
    [self showWords];
    [self reveal:(MGGoal){ MGGoalHit, 0, _hits[row]->place }];
}

- (NSSegmentedControl *)choice:(NSArray<NSString *> *)titles of:(NSString *)key now:(NSInteger)now {
    NSSegmentedControl *c = [NSSegmentedControl segmentedControlWithLabels:titles trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(chosen:)];
    c.selectedSegment = now;
    c.identifier = key;
    c.segmentDistribution = NSSegmentDistributionFillEqually;
    c.refusesFirstResponder = YES;
    c.selectedSegmentBezelColor = self.theme.chosen;
    return c;
}
- (void)makeColors {
    __weak MGRead *me = self;
    NSMutableArray<MGPaperButton *> *papers = [NSMutableArray array];
    NSArray<NSString *> *names = PaperNames();
    for (NSInteger i = 0; i < MGPaperCount; i++) {
        MGPaperButton *b = [MGPaperButton title:@"" run:^{ [me usePaper:i]; }];
        b.paper = MGPapers[i];
        b.toolTip = b.accessibilityLabel = names[(NSUInteger)i];
        b.refusesFirstResponder = YES;
        [papers addObject:b];
    }
    _papers = papers;
    NSStackView *colors = MGColumn(@[MGRow([papers subarrayWithRange:NSMakeRange(0, 3)]), MGRow([papers subarrayWithRange:NSMakeRange(3, papers.count - 3)])]);
    colors.spacing = 6;
    NSTextField *title = MGLabel(L(@"Color of the page"), self.theme.text);
    title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    NSStackView *all = MGColumn(@[title, colors]);
    all.spacing = 12;
    [_panel addSubview:all];
    for (NSUInteger i = 0; i < _papers.count; i++) _papers[i].isOn = (NSInteger)i == self.paper;
}
- (void)makeLook {
    __weak MGRead *me = self;
    MGBookLook look = self.dress.look;
    _size = MGLabel(@"", self.theme.text);
    _size.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightMedium];
    MGReadButton *less = [MGReadButton symbol:@"textformat.size.smaller" tip:L(@"Smaller letters (−)") run:^{ [me resize:-1]; }], *more = [MGReadButton symbol:@"textformat.size.larger" tip:L(@"Larger letters (+)") run:^{ [me resize:1]; }];
    for (NSView *b in @[less, more]) { [b.widthAnchor constraintEqualToConstant:40].active = YES; [b.heightAnchor constraintEqualToConstant:28].active = YES; }
    NSMutableArray<NSView *> *rows = [NSMutableArray arrayWithArray:@[
        MGRow(@[_size, MGSpacer(), less, more]),
        MGNamed(L(@"Typeface"), [self choice:@[L(@"With serifs"), L(@"Humanist"), L(@"Without serifs")] of:@"bookFont" now:look.face]),
        MGNamed(L(@"Edge of the text"), [self choice:@[L(@"To the left"), L(@"Even")] of:@"bookJustify" now:look.isEven])]];
    if (self.isBookView) {
        [rows addObject:MGNamed(L(@"Turning pages"), [self choice:@[L(@"Leaf"), L(@"Slide"), L(@"No movement")] of:@"bookTurn" now:self.turning])];
        [rows addObject:MGNamed(L(@"Layout"), [self choice:@[L(@"One page"), L(@"Two pages")] of:@"bookTwo" now:self.two])];
    }
    NSStackView *all = MGColumn(rows);
    all.spacing = 16;
    [all.widthAnchor constraintGreaterThanOrEqualToConstant:PanelWide - 32].active = YES;
    for (NSView *v in rows) {
        [v.widthAnchor constraintEqualToAnchor:all.widthAnchor].active = YES;
        for (NSView *c in v.subviews) if ([c isKindOfClass:NSSegmentedControl.class]) [c.widthAnchor constraintEqualToAnchor:v.widthAnchor].active = YES;
    }
    [_panel addSubview:all];
    [self tellLook];
}
- (void)tellLook {
    _size.stringValue = [NSString stringWithFormat:L(@"Size of letters: %@"), Number((NSUInteger)self.dress.look.size)];
}
- (void)chosen:(NSSegmentedControl *)sender {
    NSString *key = sender.identifier;
    [Settings() setInteger:sender.selectedSegment forKey:key];
    if ([key isEqualToString:@"bookTurn"]) self.spread.turning = self.turning;
    else if ([key isEqualToString:@"bookTwo"]) self.spread.two = self.two;
    else [self dressAgain];
}

#pragma mark Keys

- (BOOL)isTyping { return [self.window.firstResponder isKindOfClass:NSTextView.class]; }

- (BOOL)key:(NSEvent *)e {
    NSEventModifierFlags flags = e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
    BOOL cmd = flags == NSEventModifierFlagCommand, shift = flags == NSEventModifierFlagShift, plain = !flags;
    NSString *text = e.charactersIgnoringModifiers.lowercaseString;
    unichar c = text.length ? [text characterAtIndex:0] : 0;
    if (MGIsComposing(self.window)) return NO;
    BOOL pages = self.sheets || self.spread;
    if (pages && (flags & NSEventModifierFlagCommand) && !(flags & (NSEventModifierFlagOption | NSEventModifierFlagControl))) {
        if (c == '+' || c == '=') { [self.sheets step:YES]; return YES; }
        if (c == '-') { [self.sheets step:NO]; return YES; }
        if (c == '0' && cmd) { [self fit:MGFitAuto scale:0]; return YES; }
        if (c == 'f' && cmd) { if (_kind != MGPanelFind) [self toggle:MGPanelFind]; else [self.window makeFirstResponder:_words]; [_words selectText:nil]; return YES; }
        if (c == 'g' && cmd) { [self.window makeFirstResponder:_number]; [_number selectText:nil]; return YES; }
        if (c == '[' && cmd) { [self goBack]; return YES; }
        if (c == 'c' && cmd && !self.isTyping && self.sheets.hasMarked) { [self copyMarked]; return YES; }
    }
    if (self.isTyping) {
        BOOL find = _words && _words.currentEditor;
        if (c == 27) { if (find) [self closePanel]; else { [self focus]; [self tellPage]; } return YES; }
        if (find && (plain || shift || flags == NSEventModifierFlagNumericPad)) {
            if (c == NSCarriageReturnCharacter || c == NSEnterCharacter) { NSInteger n = (NSInteger)_hits.count; if (n) [self goHit:_hit < 0 ? 0 : (_hit + (shift ? n - 1 : 1)) % n]; return YES; }
            if (c == NSDownArrowFunctionKey) { [self goHit:MIN(_hit + 1, (NSInteger)_hits.count - 1)]; return YES; }
            if (c == NSUpArrowFunctionKey) { [self goHit:MAX(_hit - 1, 0)]; return YES; }
        }
        return NO;
    }
    if (c == 27 && plain) {
        if (_panel) [self closePanel];
        else if (self.sheets.hasMarked) [self.sheets unmark];
        else if (_wanted) { if (_finding) _finding->dropped = YES; _wanted = nil; _hit = -1; [self showWords]; }
        else if (self.isFull) [self.window toggleFullScreen:nil];
        else [self.window performClose:nil];
        return YES;
    }
    if (flags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption)) return NO;
    // The list of a panel keeps its arrows while it has the keyboard.
    BOOL inList = _lines && self.window.firstResponder == _lines.table;
    if (inList && (c == NSUpArrowFunctionKey || c == NSDownArrowFunctionKey || c == NSCarriageReturnCharacter)) return NO;
    switch (c) {
        case 'f': if (!shift) { [self.window toggleFullScreen:nil]; return YES; } break;
        case 'l': [self toggleFiles]; return YES;
        case 'n': [self goFile:1]; return YES;
        case 'b': [self goFile:-1]; return YES;
    }
    if (!pages) { if (c == ' ') { [self.window performClose:nil]; return YES; } return NO; }
    BOOL book = self.isBookView;
    switch (c) {
        case NSRightArrowFunctionKey: [self turn:YES]; return YES;
        case NSLeftArrowFunctionKey: [self turn:NO]; return YES;
        case NSDownArrowFunctionKey: if (book) [self turn:YES]; else [self.sheets byLine:YES]; return YES;
        case NSUpArrowFunctionKey: if (book) [self turn:NO]; else [self.sheets byLine:NO]; return YES;
        case NSPageDownFunctionKey: if (book) [self turn:YES]; else [self.sheets byScreen:YES]; return YES;
        case NSPageUpFunctionKey: if (book) [self turn:NO]; else [self.sheets byScreen:NO]; return YES;
        case ' ': if (book) [self turn:!shift]; else [self.sheets byScreen:!shift]; return YES;
        case NSHomeFunctionKey: if (book) [self.spread go:0]; else [self.sheets toEnd:NO]; return YES;
        case NSEndFunctionKey: if (book) [self.spread go:_doc.plan->count - 1]; else [self.sheets toEnd:YES]; return YES;
        case '+': case '=': if (_doc.isBook) [self resize:1]; else [self.sheets step:YES]; return YES;
        case '-': if (_doc.isBook) [self resize:-1]; else [self.sheets step:NO]; return YES;
        case 'k': [self useBook:!book]; return YES;
        case 'c': if (_doc.isBook) [self nextPaper:!shift]; return YES;
        case 'a': if (_doc.isBook) [self toggle:MGPanelLook]; return YES;
        case 't': [self toggle:MGPanelContents]; return YES;
        case 'd': [self toggleMark]; return YES;
        case 'r': [self rotate:shift ? -1 : 1]; return YES;
        case 'w': if (!book) [self fit:MGFitWidth scale:0]; return YES;
        case 'p': if (!book) [self fit:MGFitPage scale:0]; return YES;
    }
    return NO;
}
@end
