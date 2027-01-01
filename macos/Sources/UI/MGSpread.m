#import "MGSpread.h"
#import "MGHyphens.h"
#import "MGLog.h"
#import "MGVisuals.h"
#import <Metal/Metal.h>
#import <QuartzCore/QuartzCore.h>
#import <simd/simd.h>

/// As in Assets/page.metal.
typedef struct {
    vector_float2 origin, page, normal, stack;
    vector_float4 paper;
    float density, stand, radius, turned;
    int mode, isSingle, hasLeft;
} Values;

/// A leaf between two places. Its corner is at `x` and `y`, from the top of the spine.
typedef struct { NSUInteger from; double x, y, corner; } Leaf;   // `from`: the page to the right before it has turned; `corner`: where that was when it lay
typedef struct { Leaf start; double toX, toY, seconds; CFTimeInterval begun; BOOL arc, on; } Run;
typedef struct { Leaf leaf; BOOL forward, moved, on; NSPoint start; double lastX, speed; CFTimeInterval last; } Drag;

/// A narrower window shows one page.
static const double Narrow = 700;
/// A held key turns pages faster than leaves come down. Then only the pages change.
static const double Held = 0.12;
/// A notch of the wheel turns one leaf, and the rest of its movement none.
static const double Wheel = 0.35;

@interface MGSpreadPage : NSObject { @public id<MTLTexture> picture; MGReadAsk *work; size_t width; }
@end
@implementation MGSpreadPage
- (void)dealloc { if (work) work->dropped = YES; }
@end

@implementation MGSpread {
    MGReadDoc *_doc;
    MGReadPlan *_plan;
    CAMetalLayer *_metal;
    id<MTLCommandQueue> _commands;
    id<MTLTexture> _blank;
    uint32_t _paper;
    NSRect _frame;                 // the spine from the left, the top, and the size of a page
    NSUInteger _now;               // the page to the right, or the only one
    NSMutableDictionary<NSNumber *, MGSpreadPage *> *_live;
    BOOL _hasLeaf, _asked;
    Leaf _leaf;
    Run _run;
    Drag _drag;
    CFTimeInterval _wheel, _turned;
    id _link;                      // calls for each picture of the screen while something moves
    NSData *_words;
    NSTrackingArea *_pointer;
}

static id<MTLDevice> device;
static id<MTLRenderPipelineState> pipeline;
static dispatch_group_t making;

+ (BOOL)prepare {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        device = MTLCreateSystemDefaultDevice();
        if (!device) return;
        making = dispatch_group_create();
        dispatch_group_async(making, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error;
            NSString *source = [NSString stringWithContentsOfFile:MGReadingFile(@"page.metal") encoding:NSUTF8StringEncoding error:&error];
            id<MTLLibrary> library = source ? [device newLibraryWithSource:source options:nil error:&error] : nil;
            MTLRenderPipelineDescriptor *how = [MTLRenderPipelineDescriptor new];
            how.vertexFunction = [library newFunctionWithName:@"everything"];
            how.fragmentFunction = [library newFunctionWithName:@"book"];
            how.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            if (library) pipeline = [device newRenderPipelineStateWithDescriptor:how error:&error];
            if (!pipeline) NSLog(@"MarGib Files: the open book cannot be drawn: %@", error.localizedDescription);
        });
    });
    return device != nil;
}

- (instancetype)initWith:(MGReadDoc *)doc two:(BOOL)two turning:(MGTurning)turning {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 400, 400)])) return nil;
    [MGSpread prepare];
    _doc = doc;
    _two = two;
    _turning = turning;
    _live = [NSMutableDictionary dictionary];
    _commands = [device newCommandQueue];
    self.wantsLayer = YES;
    dispatch_group_notify(making, dispatch_get_main_queue(), ^{ [self redraw]; });
    return self;
}
- (CALayer *)makeBackingLayer {
    _metal = [CAMetalLayer layer];
    _metal.device = device;
    _metal.pixelFormat = MTLPixelFormatBGRA8Unorm;
    _metal.framebufferOnly = YES;
    _metal.opaque = NO;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    _metal.colorspace = space;
    CGColorSpaceRelease(space);
    return _metal;
}
- (void)close { [self rest]; [_live removeAllObjects]; _run.on = _drag.on = _hasLeaf = NO; }
- (BOOL)isFlipped { return YES; }
- (BOOL)acceptsFirstResponder { return YES; }

- (void)replan:(uint32_t)paper {
    _plan = _doc.plan;
    _paper = paper;
    _blank = nil;
    _run.on = _hasLeaf = NO;
    // What was drawn stays on the screen until the new one is there.
    [self redrawPages];
    [self arrange];
}
- (void)setTwo:(BOOL)two { NSUInteger page = self.page; _two = two; [self arrange]; [self go:page]; }
- (void)show:(NSData *)words { if (words == _words || [words isEqual:_words]) return; _words = words; [self redrawPages]; }

#pragma mark Where the book is

- (BOOL)isTwo { return _two && self.bounds.size.width >= Narrow; }
- (NSUInteger)by { return self.isTwo ? 2 : 1; }
- (NSUInteger)count { return _plan ? _plan->count : 0; }
/// The largest number of the page to the right; that page can be missing.
- (NSUInteger)last { NSUInteger last = self.count ? self.count - 1 : 0; return self.isTwo ? last + last % 2 : last; }
- (NSUInteger)page { return self.isTwo && _now ? _now - 1 : _now; }
- (NSUInteger)endPage { return MIN(_now, self.count ? self.count - 1 : 0); }
/// The pair in which a page is.
- (NSUInteger)rightOf:(NSUInteger)page { return MIN(self.isTwo ? page + page % 2 : page, self.last); }
- (double)density { return self.window.backingScaleFactor ?: 2; }

- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self arrange]; }
- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; if (self.window) [self arrange]; else [self rest]; }
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; [self arrange]; }

- (void)arrange {
    NSSize s = self.bounds.size;
    if (s.width < 2 || s.height < 2 || !self.count || !self.window) return;
    double dot = self.density, by = MAX(0.05, MIN((s.width - 56) / self.by / MGPageWide, (s.height - 40) / MGPageHigh));
    _metal.contentsScale = dot;
    _metal.drawableSize = CGSizeMake(round(s.width * dot), round(s.height * dot));
    // A page has as many points on the screen as its picture, which begins with the width. One row more or less, and the card would mix rows.
    double drawn = floor(MGPageWide * by * dot), wide = drawn / dot, high = MGSheetHigh(CGSizeMake(MGPageWide, MGPageHigh), (size_t)drawn) / dot;
    NSRect frame = NSMakeRect(round((self.isTwo ? s.width / 2 : (s.width - wide) / 2) * dot) / dot, round((s.height - high) / 2 * dot) / dot, wide, high);
    BOOL other = !NSEqualRects(frame, _frame);
    _frame = frame;
    _now = [self rightOf:_now];
    [self want];
    if (self.inLiveResize) [self paint:YES]; else [self redraw];
    if (other && self.moved) self.moved();
}

#pragma mark Pages that are kept

- (void)redrawPages { for (MGSpreadPage *p in _live.allValues) { if (p->work) p->work->dropped = YES; p->work = nil; p->width = 0; } [self want]; }

/// What is seen, and what is behind the next leaf in both directions. The rest is given back.
- (void)want {
    if (_frame.size.width < 1 || !self.count || !self.window) return;
    size_t width = (size_t)llround(_frame.size.width * self.density);
    NSInteger now = (NSInteger)_now, from = _hasLeaf ? (NSInteger)_leaf.from : now, low = MIN(now, from), high = MAX(now, from);
    for (NSNumber *n in _live.allKeys) if (n.integerValue + 3 < low || n.integerValue > high + 3) [_live removeObjectForKey:n];
    const NSInteger pages[] = { now, now - 1, now + 1, now + 2, now - 2, now - 3 };
    for (int i = 0; i < 6; i++) {
        NSInteger page = pages[i];
        if (page < 0 || page >= (NSInteger)self.count) continue;
        MGSpreadPage *p = _live[@(page)];
        if (!p) _live[@(page)] = p = [MGSpreadPage new];
        if (p->width == width) continue;
        p->width = width;
        if (p->work) p->work->dropped = YES;
        __weak MGSpreadPage *weak = p;
        __weak MGSpread *me = self;
        id<MTLDevice> card = device;
        p->work = [_doc sheet:(NSUInteger)page width:width words:_words make:^id(CGContextRef to) {
            size_t w = CGBitmapContextGetWidth(to), h = CGBitmapContextGetHeight(to);
            MTLTextureDescriptor *how = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
            id<MTLTexture> t = [card newTextureWithDescriptor:how];
            [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:CGBitmapContextGetData(to) bytesPerRow:CGBitmapContextGetBytesPerRow(to)];
            return t;
        } then:^(id<MTLTexture> t) {
            MGSpreadPage *s = weak;
            if (!s) return;
            s->work = nil;
            if (t) s->picture = t;
            [me redraw];
        }];
    }
}

- (BOOL)isReady:(NSUInteger)right {
    for (NSUInteger p = right + 1 >= self.by ? right + 1 - self.by : 0; p <= right; p++) if (p < self.count && !(_live[@(p)] && _live[@(p)]->picture)) return NO;
    return YES;
}

- (id<MTLTexture>)pictureOf:(NSInteger)page {
    MGSpreadPage *p = page >= 0 ? _live[@(page)] : nil;
    if (p && p->picture) return p->picture;
    if (!_blank) {
        _blank = [device newTextureWithDescriptor:[MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:1 height:1 mipmapped:NO]];
        uint32_t point = _paper | 0xff000000;
        [_blank replaceRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0 withBytes:&point bytesPerRow:4];
    }
    return _blank;
}

#pragma mark Drawing

/// Several changes of one moment are one picture. A layer of Metal is never asked to draw by the window.
- (void)redraw {
    if (_link || _asked) return;
    _asked = YES;
    [self performSelector:@selector(drawNow) withObject:nil afterDelay:0 inModes:@[NSRunLoopCommonModes]];
}
- (void)drawNow { _asked = NO; [self paint:NO]; }

- (void)paint:(BOOL)withWindow {
    if (!pipeline || !_plan || _frame.size.width < 1) return;
    _metal.presentsWithTransaction = withWindow;
    id<CAMetalDrawable> drawable = [_metal nextDrawable];
    if (!drawable) return;
    BOOL two = self.isTwo, leaf = _hasLeaf && _leaf.from + self.by <= self.last;
    NSInteger from = leaf ? (NSInteger)_leaf.from : (NSInteger)_now, by = (NSInteger)self.by;
    NSInteger pages[] = { two ? from - 1 : -1, leaf ? from + by : from, from, leaf && two ? from + 1 : -1 };
    double part = (double)from / MAX(1u, self.last), wide = _frame.size.width, high = _frame.size.height;
    Values v = {
        .origin = { (float)_frame.origin.x, (float)_frame.origin.y }, .page = { (float)wide, (float)high },
        .stack = { from ? (float)(2 + 7 * part) : 0, (NSUInteger)from < self.last ? (float)(2 + 7 * (1 - part)) : 0 },
        .paper = { (_paper >> 16 & 255) / 255.f, (_paper >> 8 & 255) / 255.f, (_paper & 255) / 255.f, 1 },
        .density = (float)self.density, .isSingle = !two, .hasLeft = from > 0, .radius = 1, .normal = { 1, 0 },
        .mode = !leaf ? 0 : _turning == MGTurnLeaf ? 1 : 2,
    };
    if (leaf) {
        double turned = MAX(0, MIN(1, (wide - _leaf.x) / (2 * wide))), radius = MAX(0.6, wide * 0.115 * MIN(1, turned * 5) * MIN(1, (1 - turned) * 3.2));
        double aside = wide - _leaf.x, down = _leaf.corner - _leaf.y, length = MAX(1, hypot(aside, down)), angle = atan2(down, MAX(1, aside));
        // A steeper leaf would come off the spine.
        double limit = M_PI / 5, corner = _leaf.corner;
        double (^need)(double) = ^(double a) { return a > 0 ? high * sin(a) : 0; };
        double (^stand)(double) = ^(double a) { return wide * cos(a) + corner * sin(a) - (length + M_PI * radius) / 2; };
        for (int i = 0; i < 6; i++) { angle = MAX(-limit, MIN(limit, angle)); if (stand(angle) >= need(angle) || stand(angle) < 0) break; limit *= 0.7; }
        v.normal = (vector_float2){ (float)cos(angle), (float)sin(angle) };
        v.stand = (float)MAX(stand(angle), need(angle) - M_PI * radius / 2);
        v.radius = (float)radius;
        v.turned = (float)turned;
    }
    MTLRenderPassDescriptor *pass = [MTLRenderPassDescriptor renderPassDescriptor];
    pass.colorAttachments[0].texture = drawable.texture;
    pass.colorAttachments[0].loadAction = MTLLoadActionDontCare;
    pass.colorAttachments[0].storeAction = MTLStoreActionStore;
    id<MTLCommandBuffer> commands = [_commands commandBuffer];
    id<MTLRenderCommandEncoder> to = [commands renderCommandEncoderWithDescriptor:pass];
    [to setRenderPipelineState:pipeline];
    [to setFragmentBytes:&v length:sizeof v atIndex:0];
    for (int i = 0; i < 4; i++) [to setFragmentTexture:[self pictureOf:pages[i] < (NSInteger)self.count ? pages[i] : -1] atIndex:(NSUInteger)i];
    [to drawPrimitives:MTLPrimitiveTypeTriangle vertexStart:0 vertexCount:3];
    [to endEncoding];
    if (withWindow) { [commands commit]; [commands waitUntilScheduled]; [drawable present]; }
    else { [commands presentDrawable:drawable]; [commands commit]; }
}

#pragma mark Turning

- (void)start {
    if (_link) return;
    if (@available(macOS 14.0, *)) {
        CADisplayLink *link = [self displayLinkWithTarget:self selector:@selector(step:)];
        [link addToRunLoop:NSRunLoop.mainRunLoop forMode:NSRunLoopCommonModes];
        _link = link;
    } else {
        __weak MGSpread *me = self;
        NSTimer *timer = [NSTimer timerWithTimeInterval:1 / 60.0 repeats:YES block:^(NSTimer *t) { if (me) [me step:nil]; else [t invalidate]; }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
        _link = timer;
    }
}
- (void)rest { [_link invalidate]; _link = nil; }

- (void)step:(id)link {
    CFTimeInterval now = CACurrentMediaTime();
    if (@available(macOS 14.0, *)) if (link) now = ((CADisplayLink *)link).targetTimestamp;
    if (_run.on) {
        double part = MAX(0, MIN(1, (now - _run.begun) / _run.seconds));
        if (part >= 1) { _run.on = _hasLeaf = NO; [self rest]; [self want]; [self redraw]; return; }
        double by = part < 0.5 ? 4 * part * part * part : 1 - pow(-2 * part + 2, 3) / 2;
        _leaf = _run.start;
        _leaf.x += (_run.toX - _leaf.x) * by;
        _leaf.y += (_run.toY - _leaf.y) * by;
        if (_run.arc) _leaf.y -= sin(M_PI * by) * _frame.size.height * 0.16;
    } else if (!_drag.on) { [self rest]; [self redraw]; return; }
    [self paint:NO];
}

- (void)go:(NSUInteger)page {
    _run.on = _hasLeaf = NO;
    _now = [self rightOf:page];
    [self want];
    [self redraw];
    if (self.moved) self.moved();
}

- (void)turn:(BOOL)forward {
    NSUInteger step = self.by;
    if (_drag.on || !self.count || (forward ? _now + step > self.last : _now < step)) return;
    NSUInteger to = forward ? _now + step : _now - step;
    CFTimeInterval time = CACurrentMediaTime();
    BOOL held = time - _turned < Held;
    // The next one comes at once, and nobody sees pages without text.
    if (held && ![self isReady:to]) return;
    _turned = time;
    // The next key does not wait until the leaf has come down: that one lies at once, and another one rises. A key held down only changes the pages.
    NSEvent *e = NSApp.currentEvent;
    if (held || (_run.on && e.type == NSEventTypeKeyDown && e.isARepeat) || !MGMotion() || _turning == MGTurnNone || !pipeline) { [self go:to]; return; }
    double wide = _frame.size.width, corner = _frame.size.height * 0.9;
    [self settle:(Leaf){ forward ? _now : to, forward ? wide : -wide, corner, corner } forward:forward arc:YES seconds:_turning == MGTurnSlide ? 0.26 : 0.62];
}

/// The leaf comes down on one of the sides.
- (void)settle:(Leaf)leaf forward:(BOOL)forward arc:(BOOL)arc seconds:(double)seconds {
    double wide = _frame.size.width;
    _now = forward ? leaf.from + self.by : leaf.from;
    _leaf = leaf;
    _hasLeaf = YES;
    _run = (Run){ .start = leaf, .toX = forward ? -wide : wide, .toY = leaf.corner, .seconds = seconds, .begun = CACurrentMediaTime(), .arc = arc, .on = YES };
    [self want];
    [self start];
    if (self.moved) self.moved();
}

#pragma mark Mouse

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
/// From the top of the spine.
- (NSPoint)at:(NSEvent *)e { NSPoint p = [self convertPoint:e.locationInWindow fromView:nil]; return NSMakePoint(p.x - _frame.origin.x, p.y - _frame.origin.y); }
- (void)mouseMoved:(NSEvent *)e {
    [super mouseMoved:e];
    NSPoint p = [self at:e];
    double wide = _frame.size.width;
    BOOL edge = p.y > 0 && p.y < _frame.size.height && fabs(p.x) < wide && fabs(p.x) > wide * 0.82;
    [(edge ? NSCursor.openHandCursor : NSCursor.arrowCursor) set];
}
- (void)mouseDown:(NSEvent *)e {
    [self.window makeFirstResponder:self];
    if (_run.on || !self.count) return;
    NSPoint p = [self at:e];
    double wide = _frame.size.width, high = _frame.size.height;
    NSUInteger step = self.by;
    BOOL forward = step == 2 ? p.x > 0 : p.x > wide * 0.35;
    if (forward ? _now + step > self.last : _now < step) return;
    double corner = p.y > high / 2 ? high : 0;
    _drag = (Drag){ .leaf = { forward ? _now : _now - step, forward ? wide : -wide, corner, corner }, .forward = forward, .on = YES, .start = p, .last = CACurrentMediaTime() };
}
- (void)mouseDragged:(NSEvent *)e {
    if (!_drag.on) return;
    NSPoint p = [self at:e];
    double x = p.x - _drag.start.x, y = p.y - _drag.start.y, wide = _frame.size.width, high = _frame.size.height, reach = 1.9 * wide, begun = _drag.start.x;
    _drag.moved |= fabs(x) > 4;
    if (!_drag.moved || _turning == MGTurnNone) return;
    Leaf *l = &_drag.leaf;
    l->x = MAX(-wide, MIN(wide, _drag.forward ? wide + x * reach / MAX(1, begun + wide * 0.9) : -wide + x * reach / MAX(1, wide * 0.9 - begun)));
    double lift = MIN(high * 0.12, fabs(l->x - (_drag.forward ? wide : -wide)) * 0.15);
    l->y = l->corner + y * 0.8 - (l->corner > 0 ? lift : -lift);
    CFTimeInterval now = CACurrentMediaTime();
    _drag.speed = (x - _drag.lastX) / MAX(0.001, now - _drag.last);
    _drag.lastX = x;
    _drag.last = now;
    _leaf = *l;
    _hasLeaf = YES;
    [NSCursor.closedHandCursor set];
    [self start];
}
/// Before the middle the leaf goes back, unless it was thrown.
- (void)mouseUp:(NSEvent *)e {
    if (!_drag.on) return;
    Drag d = _drag;
    _drag.on = NO;
    [NSCursor.arrowCursor set];
    if (!d.moved || _turning == MGTurnNone) { _hasLeaf = NO; [self click:d]; return; }
    double speed = CACurrentMediaTime() - d.last < 0.08 ? d.speed : 0;
    [self settle:d.leaf forward:fabs(speed) > 600 ? speed < 0 : d.leaf.x < 0 arc:NO seconds:0.42];
}
/// A click follows a link, or turns the page.
- (void)click:(Drag)d {
    double wide = _frame.size.width, by = MGPageWide / wide;
    NSInteger page = d.start.x < 0 ? (NSInteger)_now - 1 : (NSInteger)_now;
    if (page < 0 || page >= (NSInteger)self.count) { [self turn:d.forward]; return; }
    CGPoint p = CGPointMake((d.start.x < 0 ? d.start.x + wide : d.start.x) * by, d.start.y * by);
    __weak MGSpread *me = self;
    [_doc text:(NSUInteger)page then:^(MGPageText *text) {
        NSString *words;
        MGBookLink *link = [text linkAt:p words:&words];
        if (link && me.followed) me.followed(link, words); else [me turn:d.forward];
    }];
}
- (void)scrollWheel:(NSEvent *)e {
    double x = e.scrollingDeltaX, y = e.scrollingDeltaY, by = fabs(x) > fabs(y) ? x : y;
    // What a swipe still moves after the fingers have gone turns nothing.
    if (e.momentumPhase != NSEventPhaseNone || fabs(by) < (e.hasPreciseScrollingDeltas ? 4 : 0.1)) return;
    CFTimeInterval now = CACurrentMediaTime();
    BOOL again = now - _wheel < Wheel;
    if (!again || e.hasPreciseScrollingDeltas) _wheel = now;   // one swipe is one leaf, however long it is
    if (!again) [self turn:by < 0];
}
@end
