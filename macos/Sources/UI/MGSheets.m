#import "MGSheets.h"
#import "MGVisuals.h"
#import <QuartzCore/QuartzCore.h>

static const double Gap = 14, Side = 20, Least = 0.4, Most = 4, MostPoints = 12e6;

/// One page. Its picture belongs to the layer, so that moving it costs nothing.
@interface MGSheetView : NSView {
@public
    NSUInteger page;
    size_t width;             // of the picture that is there or on its way, in points of the screen
    MGReadAsk *work, *reading;
    MGPageText *text;
    uint32_t paper;
}
@end
@implementation MGSheetView
- (BOOL)isFlipped { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {}
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drop { if (work) work->dropped = YES; if (reading) reading->dropped = YES; work = reading = nil; }
- (void)dealloc { [self drop]; }
@end

/// What is marked and found on the page below.
@interface MGSheetMarks : NSView { @public NSArray<NSValue *> *found, *now, *marked; }
@end
@implementation MGSheetMarks
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)dirty {
    void (^fill)(NSArray<NSValue *> *, NSColor *) = ^(NSArray<NSValue *> *all, NSColor *color) { [color set]; for (NSValue *v in all) if (NSIntersectsRect(v.rectValue, dirty)) NSRectFillUsingOperation(v.rectValue, NSCompositingOperationSourceOver); };
    fill(found, [NSColor colorWithSRGBRed:1 green:0.72 blue:0.1 alpha:0.32]);
    fill(now, [NSColor colorWithSRGBRed:1 green:0.55 blue:0 alpha:0.5]);
    fill(marked, [[MGTheme of:self.window].accent colorWithAlphaComponent:0.3]);
}
@end

/// A letter of a page.
typedef struct { NSUInteger page, letter; } Spot;
static BOOL SpotBefore(Spot a, Spot b) { return a.page != b.page ? a.page < b.page : a.letter < b.letter; }

@interface MGSheets ()
- (void)pressed:(NSEvent *)event;
- (void)dragged:(NSEvent *)event;
- (void)released:(NSEvent *)event;
- (void)pointed:(NSEvent *)event;
@end

/// Everything that is scrolled.
@interface MGSheetsGround : NSView
@property (weak) MGSheets *owner;
@end
@implementation MGSheetsGround { NSTrackingArea *_pointer; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect | NSTrackingCursorUpdate owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (void)cursorUpdate:(NSEvent *)e { [self.owner pointed:e]; }
- (void)mouseMoved:(NSEvent *)e { [super mouseMoved:e]; [self.owner pointed:e]; }
- (void)mouseDown:(NSEvent *)e { [self.window makeFirstResponder:self]; [self.owner pressed:e]; }
- (void)mouseDragged:(NSEvent *)e { [self.owner dragged:e]; [self autoscroll:e]; }
- (void)mouseUp:(NSEvent *)e { [self.owner released:e]; }
@end

@implementation MGSheets {
    MGReadDoc *_doc;
    MGReadPlan *_plan;
    MGSheetsGround *_ground;
    double *_tops;              // where each page begins at 100%, without the gaps, and the end of the last one
    double _usualWide, _usualHigh, _widest;
    uint32_t _paper;
    NSMutableDictionary<NSNumber *, MGSheetView *> *_live;
    // What stays where it is when the window changes: a page, how far down in it, and the place in the window.
    NSUInteger _heldPage;
    double _heldPart, _heldAt;
    double _heldAcross;         // the middle of the window, as a part of the width
    BOOL _moving;
    double _goal;               // where the window will be when it stops gliding
    NSUInteger _glides;
    NSData *_words;
    MGBookPlace _now;
    BOOL _hasNow, _hasMark, _dragging;
    Spot _from, _to;
    NSPoint _pressed;
}

- (instancetype)initWith:(MGReadDoc *)doc fit:(MGFit)fit {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 400, 400)])) return nil;
    _doc = doc;
    _fit = fit;
    _scale = 1;
    _heldAcross = 0.5;
    _goal = NAN;
    _live = [NSMutableDictionary dictionary];
    _ground = [MGSheetsGround new];
    _ground.owner = self;
    _ground.wantsLayer = YES;
    self.drawsBackground = NO;
    self.contentView.drawsBackground = NO;
    self.documentView = _ground;
    self.hasVerticalScroller = self.hasHorizontalScroller = self.autohidesScrollers = YES;
    self.automaticallyAdjustsContentInsets = NO;
    self.contentView.postsBoundsChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:self.contentView];
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; free(_tops); }
- (NSView *)ground { return _ground; }
- (BOOL)becomeFirstResponder { return [self.window makeFirstResponder:_ground]; }

static int ByNumber(const void *a, const void *b) { double x = *(const double *)a, y = *(const double *)b; return (x > y) - (x < y); }
- (void)replan:(uint32_t)paper {
    MGReadPlan *before = _plan;
    _plan = _doc.plan;
    // The page that is held may have another number now, and the pictures go with it.
    if (before && before != _plan && before->count && _plan->count && _heldPage && _heldPage < before->count) {
        NSUInteger page = [_plan pageOf:before->places[_heldPage]];
        NSInteger by = (NSInteger)page - (NSInteger)_heldPage;
        NSMutableDictionary *live = [NSMutableDictionary dictionary];
        for (NSNumber *n in _live.allKeys) {
            MGSheetView *v = _live[n];
            NSInteger to = n.integerValue ? n.integerValue + by : 0;
            if (to < (n.integerValue ? 1 : 0) || to >= (NSInteger)_plan->count) { [v drop]; [v removeFromSuperview]; continue; }
            v->page = (NSUInteger)to;
            live[@(to)] = v;
        }
        _live = live;
        _heldPage = page;
    }
    _heldPage = MIN(_heldPage, _plan->count ? _plan->count - 1 : 0);
    _paper = paper;
    NSUInteger count = _plan->count;
    _tops = reallocf(_tops, (count + 1) * sizeof *_tops);
    double *wide = malloc((count + 1) * sizeof *wide), *high = malloc((count + 1) * sizeof *high);
    _tops[0] = 0;
    for (NSUInteger i = 0; i < count; i++) { wide[i] = _plan->sizes[i].width; high[i] = _plan->sizes[i].height; _tops[i + 1] = _tops[i] + high[i]; }
    qsort(wide, count, sizeof *wide, ByNumber);
    qsort(high, count, sizeof *high, ByNumber);
    _usualWide = count ? wide[count / 2] : 1;
    _usualHigh = count ? high[count / 2] : 1;
    _widest = count ? wide[count - 1] : 1;
    free(wide);
    free(high);
    _hasMark = NO;
    for (MGSheetView *v in _live.allValues) { [v drop]; v->width = 0; v->text = nil; }
    [self arrange];
}

#pragma mark Where things are

- (NSUInteger)count { return _plan ? _plan->count : 0; }
- (double)wide { return self.contentView.bounds.size.width; }
- (double)high { return self.contentView.bounds.size.height; }
- (double)down { return self.contentView.bounds.origin.y; }
- (double)density { return self.window.backingScaleFactor ?: 2; }

- (double)fitting {
    double across = MAX(80, self.wide - 2 * Side) / _usualWide, scale = 1;
    switch (_fit.kind) {
        case MGFitExact: scale = _fit.scale; break;
        case MGFitWidth: scale = across; break;
        case MGFitPage: scale = MIN(across, MAX(80, self.high - 2 * Gap) / _usualHigh); break;
        case MGFitAuto: scale = MIN(across, _doc.isBook ? 1.2 : 900 / _usualWide); break;
    }
    return MAX(0.1, MIN(8, scale));
}
- (double)top:(NSUInteger)page { return _tops[MIN(page, self.count)] * _scale + Gap * (page + 1); }
/// The page at a place from the top of everything; one in a gap belongs to the page after it.
- (NSUInteger)pageAt:(double)y {
    NSUInteger low = 0, high = self.count;
    while (low < high) { NSUInteger middle = (low + high) / 2; if (_tops[middle + 1] * _scale + Gap * (middle + 1) > y) high = middle; else low = middle + 1; }
    return MIN(low, self.count ? self.count - 1 : 0);
}
- (NSSize)whole {
    double own = _widest * _scale;
    // Without a page that is wider than the window nothing has to move aside.
    return NSMakeSize(own <= self.wide ? self.wide : own + 2 * Side, MAX([self top:self.count], self.high));
}
/// A page lies on whole points of the screen and has as many of them as its picture. Otherwise letters get blurred.
- (NSRect)rectOf:(NSUInteger)page {
    double dot = self.density, wide = MAX(1, round(_plan->sizes[page].width * _scale * dot));
    return NSMakeRect(round((_ground.frame.size.width - wide / dot) / 2 * dot) / dot, round([self top:page] * dot) / dot, wide / dot, MGSheetHigh(_plan->sizes[page], (size_t)wide) / dot);
}

- (void)setFrameSize:(NSSize)size { _moving = YES; [super setFrameSize:size]; _moving = NO; [self arrange]; }   // AppKit keeps the left side in place, not the middle
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self arrange]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self arrange]; }

- (void)arrange {
    if (!self.count || self.wide < 2 || !self.window) return;
    double old = _scale;
    _scale = self.fitting;
    NSSize whole = self.whole;
    _moving = YES;
    _goal = NAN;
    [_ground setFrameSize:whole];
    [self scrollTo:NSMakePoint(_heldAcross * whole.width - self.wide / 2, [self top:_heldPage] + _heldPart * _plan->sizes[MIN(_heldPage, self.count - 1)].height * _scale - _heldAt)];
    _moving = NO;
    [self want];
    if (fabs(old - _scale) > 1e-6 && self.zoomed) self.zoomed();
    if (self.moved) self.moved();
}
- (void)scrollTo:(NSPoint)p {
    NSSize whole = _ground.frame.size;
    p.x = MAX(0, MIN(p.x, whole.width - self.wide));
    p.y = MAX(0, MIN(p.y, whole.height - self.high));
    [self.contentView scrollToPoint:[self.contentView backingAlignedRect:(NSRect){ p, { 1, 1 } } options:NSAlignAllEdgesNearest].origin];
    [self reflectScrolledClipView:self.contentView];
}
- (void)hold:(double)at {
    double y = self.down + at;
    _heldPage = [self pageAt:y];
    _heldPart = (y - [self top:_heldPage]) / (_plan->sizes[_heldPage].height * _scale);
    _heldAt = at;
    _heldAcross = (self.contentView.bounds.origin.x + self.wide / 2) / MAX(1, _ground.frame.size.width);
}
- (void)scrolled:(NSNotification *)n {
    if (_moving || !self.count) return;
    [self hold:0];
    [self want];
    if (self.moved) self.moved();
}

#pragma mark Pages that are kept

/// Those on the screen, and those that come next in both directions.
- (void)want {
    if (!self.count || !self.window) return;
    double top = self.down, high = self.high, dot = self.density;
    NSUInteger from = [self pageAt:top - high * 0.6], to = [self pageAt:top + high * 1.6], first = [self pageAt:top], last = [self pageAt:top + high];
    for (NSNumber *n in _live.allKeys) if (n.unsignedIntegerValue < from || n.unsignedIntegerValue > to) { [_live[n] drop]; [_live[n] removeFromSuperview]; [_live removeObjectForKey:n]; }
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    // First those that are looked at.
    for (int round = 0; round < 2; round++) for (NSUInteger page = from; page <= to; page++) {
        if ((page >= first && page <= last) == (round != 0)) continue;
        NSRect r = [self rectOf:page];
        MGSheetView *v = _live[@(page)];
        if (!v) {
            v = [[MGSheetView alloc] initWithFrame:r];
            v->page = page;
            v.wantsLayer = YES;
            v.layer.contentsGravity = kCAGravityResize;
            v.layer.minificationFilter = kCAFilterTrilinear;
            v.layer.shadowOpacity = 0.24;
            v.layer.shadowRadius = 4;
            v.layer.shadowOffset = CGSizeMake(0, -1);
            _live[@(page)] = v;
            [_ground addSubview:v];
        }
        if (v->paper != _paper || !v.layer.backgroundColor) { v->paper = _paper; v.layer.backgroundColor = [NSColor colorWithSRGBRed:(_paper >> 16 & 255) / 255.0 green:(_paper >> 8 & 255) / 255.0 blue:(_paper & 255) / 255.0 alpha:1].CGColor; }
        if (!NSEqualRects(v.frame, r)) { v.frame = r; }
        CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, r.size.width, r.size.height), NULL);
        v.layer.shadowPath = path;
        CGPathRelease(path);
        double points = r.size.width * dot * r.size.height * dot;
        size_t width = (size_t)llround(r.size.width * dot * MIN(1, sqrt(MostPoints / points)));
        if (v->width != width) {
            v->width = width;
            if (v->work) v->work->dropped = YES;
            __weak MGSheetView *weak = v;
            v->work = [_doc sheet:page width:width words:nil make:^id(CGContextRef to) { return CFBridgingRelease(CGBitmapContextCreateImage(to)); } then:^(id image) {
                MGSheetView *s = weak;
                if (!s) return;
                s->work = nil;
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                s.layer.contents = image;
                [CATransaction commit];
            }];
        }
        if (!v->text && !v->reading) {
            __weak MGSheetView *weak = v;
            __weak MGSheets *me = self;
            v->reading = [_doc text:page then:^(MGPageText *text) { MGSheetView *s = weak; if (!s) return; s->reading = nil; s->text = text; [me showMarks:s]; }];
        }
        [self showMarks:v];
    }
    [CATransaction commit];
}

- (NSUInteger)letterOf:(MGPageText *)text page:(NSUInteger)page place:(MGBookPlace)place hit:(BOOL)hit {
    return _doc.isBook || (hit && place.block == page) ? [text letterOf:place] : NSNotFound;
}

- (NSRange)markedOn:(NSUInteger)page length:(NSUInteger)length {
    if (!_hasMark) return NSMakeRange(0, 0);
    Spot a = SpotBefore(_from, _to) ? _from : _to, b = SpotBefore(_from, _to) ? _to : _from;
    if (page < a.page || page > b.page) return NSMakeRange(0, 0);
    NSUInteger from = page == a.page ? a.letter : 0, to = MIN(length, page == b.page ? b.letter : length);
    return from < to ? NSMakeRange(from, to - from) : NSMakeRange(0, 0);
}

- (void)showMarks:(MGSheetView *)v {
    MGPageText *text = v->text;
    NSRange marked = text ? [self markedOn:v->page length:text->text.length] : NSMakeRange(0, 0);
    MGSheetMarks *marks = v.subviews.firstObject;
    if (!text || (!marked.length && !_words.length)) { [marks removeFromSuperview]; return; }
    double by = v.bounds.size.width / _plan->sizes[v->page].width;
    NSMutableArray *(^rects)(NSRange) = ^(NSRange r) {
        NSMutableArray *all = [NSMutableArray array];
        for (NSValue *b in [text bands:r]) { NSRect q = b.rectValue; [all addObject:[NSValue valueWithRect:NSMakeRect(q.origin.x * by, q.origin.y * by, q.size.width * by, q.size.height * by)]]; }
        return all;
    };
    NSMutableArray *found = [NSMutableArray array];
    NSArray *now;
    if (_words.length) {
        NSUInteger at = _hasNow ? [self letterOf:text page:v->page place:_now hit:YES] : NSNotFound;
        for (NSValue *r in [text find:_words]) { if (r.rangeValue.location == at) now = rects(r.rangeValue); else [found addObjectsFromArray:rects(r.rangeValue)]; }
    }
    if (!marks) { marks = [[MGSheetMarks alloc] initWithFrame:v.bounds]; marks.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable; [v addSubview:marks]; }
    marks->found = found;
    marks->now = now;
    marks->marked = rects(marked);
    marks.needsDisplay = YES;
}
- (void)showAllMarks { for (MGSheetView *v in _live.allValues) [self showMarks:v]; }

#pragma mark Going to a place

- (NSUInteger)page {
    double top = self.down, high = self.high;
    if (!self.count) return 0;
    return top + high >= _ground.frame.size.height - 2 && top > 2 ? self.count - 1 : [self pageAt:top + high / 2];
}

- (BOOL)place:(MGBookPlace *)place {
    if (!self.count) return NO;
    NSUInteger page = MIN(_heldPage, self.count - 1);
    double y = _heldPart * _plan->sizes[page].height - _heldAt / MAX(0.01, _scale);
    if (!page && (_doc.isBook || y < 8)) return NO;
    if (!_doc.isBook) { *place = (MGBookPlace){ (uint32_t)page, (uint32_t)MAX(0, y) }; return YES; }
    *place = _plan->places[page];
    MGPageText *text = _live[@(page)] ? _live[@(page)]->text : nil;
    if (!text || y <= 60) return YES;
    // The line at the top of the window, and after the last one the next page.
    for (NSUInteger i = 0; i < text->text.length; i++) if (text->rects[i].size.width > 0 && CGRectGetMidY(text->rects[i]) >= y) { [text place:place of:i]; return YES; }
    if (page + 1 < self.count) *place = _plan->places[page + 1];
    return YES;
}

- (void)reveal:(MGGoal)goal {
    if (!self.count) return;
    if (goal.kind == MGGoalPage) { [self stand:MIN(goal.page, self.count - 1) at:0 more:-Gap]; return; }
    NSUInteger page = [_plan pageOf:goal.place];
    BOOL hit = goal.kind == MGGoalHit;
    if (!hit && (!_doc.isBook || MGBookPlaceSame(_plan->places[page], goal.place))) { [self stand:page at:_doc.isBook ? 0 : goal.place.at more:-Gap]; return; }
    __weak MGSheets *me = self;
    [_doc text:page then:^(MGPageText *text) {
        MGSheets *s = me;
        if (!s || page >= s.count) return;
        NSUInteger letter = [s letterOf:text page:page place:goal.place hit:YES];
        [s stand:page at:letter == NSNotFound ? 0 : text->rects[letter].origin.y more:hit ? -s.high * 0.3 : -6];
    }];
}
/// `y` is in the page at 100%, `more` in points of the window.
- (void)stand:(NSUInteger)page at:(double)y more:(double)more {
    _heldPage = page;
    _heldPart = y / _plan->sizes[page].height;
    _heldAt = -more;
    [self arrange];
}

- (void)glideTo:(double)to {
    to = MAX(0, MIN(to, _ground.frame.size.height - self.high));
    if (!MGMotion()) { [self scrollTo:NSMakePoint(self.contentView.bounds.origin.x, to)]; return; }
    to = round(to * self.density) / self.density;
    _goal = to;
    NSUInteger glide = ++_glides;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.2;
        c.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [self.contentView.animator setBoundsOrigin:NSMakePoint(self.contentView.bounds.origin.x, to)];
    } completionHandler:^{ if (self->_glides != glide) return; self->_goal = NAN; [self reflectScrolledClipView:self.contentView]; }];
}
- (double)goal { return isnan(_goal) ? self.down : _goal; }

- (void)turn:(BOOL)forward {
    if (!self.count) return;
    double at = self.goal + Gap;
    NSUInteger page = [self pageAt:at + 2], to;
    BOOL after = [self top:page] > at + 3, begins = after || fabs([self top:page] - at) < 3;
    if (forward) to = after ? page : page + 1; else to = begins ? (page ? page - 1 : 0) : page;
    [self glideTo:to >= self.count ? 1e12 : [self top:to] - Gap];
}
- (void)byScreen:(BOOL)forward { double by = MAX(60, self.high - 48); [self glideTo:self.goal + (forward ? by : -by)]; }
- (void)byLine:(BOOL)forward { [self glideTo:self.goal + (forward ? 60 : -60)]; }
- (void)toEnd:(BOOL)last { [self stopGliding]; [self scrollTo:NSMakePoint(self.contentView.bounds.origin.x, last ? 1e12 : 0)]; }
- (void)stopGliding {
    if (isnan(_goal)) return;
    _goal = NAN;
    _glides++;
    NSPoint now = self.contentView.bounds.origin;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { c.duration = 0; [self.contentView.animator setBoundsOrigin:now]; }];
}

#pragma mark Zoom

/// `at` stays in its place in the window.
- (void)zoomTo:(MGFit)fit at:(NSPoint)at {
    if (!self.count) return;
    [self stopGliding];
    [self hold:at.y];
    double old = _scale, x = self.contentView.bounds.origin.x + at.x - _ground.frame.size.width / 2;
    _fit = fit;
    [self arrange];
    _moving = YES;
    [self scrollTo:NSMakePoint(x * _scale / old + _ground.frame.size.width / 2 - at.x, self.down)];
    _moving = NO;
    // The same page stays at the top when the next change comes from the window.
    [self hold:0];
    [self want];
}
- (void)setFit:(MGFit)fit {
    // From its beginning on, a whole page shows itself.
    NSUInteger page = self.page;
    [self zoomTo:fit at:NSMakePoint(self.wide / 2, 0)];
    if (fit.kind == MGFitPage && self.count) [self stand:page at:0 more:-Gap];
}
- (void)step:(BOOL)larger {
    static const double steps[] = { 0.4, 0.5, 0.75, 0.9, 1, 1.1, 1.25, 1.5, 1.75, 2, 2.5, 3, 4 };
    double next = larger ? Most : Least;
    int count = sizeof steps / sizeof *steps;
    if (larger) { for (int i = 0; i < count; i++) if (steps[i] > _scale + 0.01) { next = steps[i]; break; } }
    else for (int i = count; i--;) if (steps[i] < _scale - 0.01) { next = steps[i]; break; }
    [self zoomTo:(MGFit){ MGFitExact, next } at:NSMakePoint(self.wide / 2, self.high / 2)];
}
- (NSPoint)inWindow:(NSEvent *)e { NSPoint p = [_ground convertPoint:e.locationInWindow fromView:nil], o = self.contentView.bounds.origin; return NSMakePoint(p.x - o.x, p.y - o.y); }
- (void)zoomBy:(double)by at:(NSEvent *)e { [self zoomTo:(MGFit){ MGFitExact, MAX(Least, MIN(Most, _scale * by)) } at:[self inWindow:e]]; }
- (void)magnifyWithEvent:(NSEvent *)e { [self zoomBy:1 + e.magnification at:e]; }
- (void)smartMagnifyWithEvent:(NSEvent *)e { if (_fit.kind == MGFitWidth) [self zoomTo:(MGFit){ MGFitAuto, 0 } at:[self inWindow:e]]; else [self zoomTo:(MGFit){ MGFitWidth, 0 } at:[self inWindow:e]]; }
- (void)scrollWheel:(NSEvent *)e {
    if (!(e.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl))) { [self stopGliding]; [super scrollWheel:e]; return; }
    double by = -e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.12);
    if (by) [self zoomBy:exp(MAX(-0.5, MIN(0.5, -by))) at:e];
}

#pragma mark Marking and links

- (void)show:(NSData *)words now:(const MGBookPlace *)now {
    _words = words;
    _hasNow = now != NULL;
    if (now) _now = *now;
    [self showAllMarks];
}

/// The page under the pointer, and the place in it at 100%.
- (MGSheetView *)at:(NSEvent *)e point:(CGPoint *)point {
    if (!self.count) return nil;
    NSPoint p = [_ground convertPoint:e.locationInWindow fromView:nil];
    MGSheetView *v = _live[@([self pageAt:p.y])];
    if (!v) return nil;
    double by = _plan->sizes[v->page].width / v.frame.size.width;
    *point = CGPointMake((p.x - v.frame.origin.x) * by, (p.y - v.frame.origin.y) * by);
    return v;
}
- (void)pointed:(NSEvent *)e {
    CGPoint p;
    MGSheetView *v = [self at:e point:&p];
    MGPageText *t = v ? v->text : nil;
    [([t linkAt:p words:NULL] ? NSCursor.pointingHandCursor : _dragging || [t has:p] ? NSCursor.IBeamCursor : NSCursor.arrowCursor) set];
}
- (void)pressed:(NSEvent *)e {
    [self stopGliding];
    CGPoint p;
    MGSheetView *v = [self at:e point:&p];
    _pressed = e.locationInWindow;
    _dragging = NO;
    if (!v || !v->text) { [self unmark]; return; }
    Spot here = { v->page, [v->text nearest:p] };
    if (e.modifierFlags & NSEventModifierFlagShift && _hasMark) { _to = here; [self showAllMarks]; return; }
    _hasMark = NO;
    _from = _to = here;
    if (e.clickCount == 2) {
        NSRange word = [v->text wordAt:here.letter];
        _from.letter = word.location;
        _to.letter = NSMaxRange(word);
        _hasMark = word.length > 0;
    } else if (e.clickCount == 3) {
        // The paragraph. In PDF lines end with the same sign, so there it is the line.
        NSRange all = [v->text->text lineRangeForRange:NSMakeRange(MIN(here.letter, v->text->text.length), 0)];
        _from.letter = all.location;
        _to.letter = NSMaxRange(all);
        _hasMark = all.length > 0;
    }
    [self showAllMarks];
}
- (void)dragged:(NSEvent *)e {
    if (!_dragging && hypot(e.locationInWindow.x - _pressed.x, e.locationInWindow.y - _pressed.y) < 4) return;
    CGPoint p;
    MGSheetView *v = [self at:e point:&p];
    if (!v || !v->text) return;
    _dragging = YES;
    _to = (Spot){ v->page, [v->text nearest:p] };
    _hasMark = _from.page != _to.page || _from.letter != _to.letter;
    [self showAllMarks];
}
- (void)released:(NSEvent *)e {
    BOOL dragged = _dragging;
    _dragging = NO;
    CGPoint p;
    MGSheetView *v = [self at:e point:&p];
    NSString *words;
    MGBookLink *link = dragged || _hasMark || e.clickCount != 1 || !v ? nil : [v->text linkAt:p words:&words];
    if (link && self.followed) self.followed(link, words);
}
- (BOOL)hasMarked { return _hasMark; }
- (void)unmark { _hasMark = NO; [self showAllMarks]; }
- (void)marked:(void (^)(NSString *))then {
    if (!_hasMark) { then(@""); return; }
    NSUInteger from = MIN(_from.page, _to.page), to = MAX(_from.page, _to.page);
    NSMutableString *all = [NSMutableString string];
    for (NSUInteger page = from; page <= to; page++) [_doc text:page then:^(MGPageText *text) {
        NSRange r = [self markedOn:page length:text->text.length];
        if (r.length) { if (all.length && !self->_doc.isBook) [all appendString:@"\n"]; [all appendString:[text->text substringWithRange:r]]; }
        if (page == to) then([[all stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]);
    }];
}
@end
