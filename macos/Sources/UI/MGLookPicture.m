#import "MGLookPicture.h"
#import "MGVisuals.h"
#import <ImageIO/ImageIO.h>
#import <QuartzCore/QuartzCore.h>

@implementation MGLookPicture {
    CALayer *_layer;
    NSSize _size;
    CGFloat _zoom;                // 1 shows all of it
    NSPoint _middle;              // of the view, in the picture from 0 to 1
    CGFloat _loaded;              // width of the copy
    NSUInteger _ticket;
    BOOL _left;
    NSTrackingArea *_pointer;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    self.layer.masksToBounds = YES;
    _layer = [CALayer layer];
    _layer.contentsGravity = kCAGravityResize;
    _layer.minificationFilter = kCAFilterTrilinear;
    _layer.actions = @{ @"contents": NSNull.null, @"bounds": NSNull.null, @"position": NSNull.null, @"transform": NSNull.null, @"hidden": NSNull.null };
    [self.layer addSublayer:_layer];
    _zoom = 1;
    _middle = NSMakePoint(0.5, 0.5);
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityImageRole;
    return self;
}

- (BOOL)hasPicture { return _layer.contents != nil && !_left; }

- (void)show:(CGImageRef)image size:(NSSize)size {
    _ticket++;
    _left = NO;
    _layer.contents = (__bridge id)image;
    _layer.hidden = !image;
    _size = size;
    _loaded = image ? MAX(CGImageGetWidth(image), CGImageGetHeight(image)) : 0;
    _turns = 0;
    [self fit];
}
- (void)leave { _ticket++; _left = _layer.contents != nil; }
- (void)clear { if (_left) [self show:NULL size:NSZeroSize]; }
- (void)fill:(CGImageRef)image size:(NSSize)size {
    if (_left) { [self show:image size:size]; return; }
    int turns = _turns;
    CGFloat zoom = _zoom;
    NSPoint middle = _middle;
    [self show:image size:size];
    _turns = turns;
    _zoom = zoom;
    _middle = middle;
}
- (void)sharpen:(CGImageRef)image {
    if (!image) return;
    _layer.contents = (__bridge id)image;
    _loaded = MAX(CGImageGetWidth(image), CGImageGetHeight(image));
}

- (void)animate:(NSURL *)url {
    if (!MGMotion()) return;
    NSUInteger ticket = _ticket;
    __weak MGLookPicture *me = self;
    CGAnimateImageAtURLWithBlock((__bridge CFURLRef)url, NULL, ^(size_t index, CGImageRef image, bool *stop) {
        MGLookPicture *s = me;
        if (!s || s->_ticket != ticket) { *stop = true; return; }
        if (s.window.occlusionState & NSWindowOcclusionStateVisible) s->_layer.contents = (__bridge id)image;
    });
}

- (NSSize)turned { return _turns & 1 ? NSMakeSize(_size.height, _size.width) : _size; }
/// Small pictures are not blown up: one point of theirs is one of the screen.
- (CGFloat)least {
    NSSize s = self.turned, b = self.bounds.size;
    if (s.width < 1 || s.height < 1 || b.width < 1 || b.height < 1) return 1;
    return MIN(1 / (self.window.backingScaleFactor ?: 2), MIN(b.width / s.width, b.height / s.height));
}
- (CGFloat)scale { return self.least * _zoom; }
- (BOOL)fitted { return _zoom <= 1.0001; }

- (void)layout {
    [super layout];
    CGFloat scale = self.scale;
    NSSize s = self.turned, b = self.bounds.size;
    CGFloat w = s.width * scale, h = s.height * scale;
    // Nothing beside the picture as long as it is larger than the window.
    CGFloat fx = w > b.width ? b.width / w / 2 : 0.5, fy = h > b.height ? b.height / h / 2 : 0.5;
    _middle.x = MIN(1 - fx, MAX(fx, _middle.x));
    _middle.y = MIN(1 - fy, MAX(fy, _middle.y));
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _layer.affineTransform = CGAffineTransformIdentity;
    _layer.bounds = NSMakeRect(0, 0, _size.width * scale, _size.height * scale);
    _layer.position = NSMakePoint(b.width / 2 + (0.5 - _middle.x) * w, b.height / 2 + (0.5 - _middle.y) * h);
    _layer.affineTransform = CGAffineTransformMakeRotation(-_turns * M_PI_2);
    // Single points of a small picture stay sharp when it is made large.
    _layer.magnificationFilter = scale * (self.window.backingScaleFactor ?: 2) > 4 ? kCAFilterNearest : kCAFilterLinear;
    [CATransaction commit];
    CGFloat longer = MAX(_size.width, _size.height);
    if (_loaded && _loaded < longer - 1 && longer * scale * (self.window.backingScaleFactor ?: 2) > _loaded * 1.05 && self.wantsMore) self.wantsMore();
}
- (void)viewDidChangeBackingProperties { [super viewDidChangeBackingProperties]; self.needsLayout = YES; }

- (void)zoom:(CGFloat)by at:(NSPoint)p {
    if (!self.hasPicture) return;
    CGFloat before = self.scale, most = MAX(8, 8 * 1 / self.least);
    _zoom = MIN(most, MAX(1, _zoom * by));
    if (fabs(_zoom - 1) < 0.02) _zoom = 1;
    CGFloat after = self.scale;
    NSSize s = self.turned, b = self.bounds.size;
    // The place below the pointer stays below it.
    _middle.x += (p.x - b.width / 2) * (1 / before - 1 / after) / s.width;
    _middle.y += (p.y - b.height / 2) * (1 / before - 1 / after) / s.height;
    self.needsLayout = YES;
}
- (void)zoomBy:(CGFloat)by { [self zoom:by at:NSMakePoint(NSMidX(self.bounds), NSMidY(self.bounds))]; }
- (void)fit { _zoom = 1; _middle = NSMakePoint(0.5, 0.5); self.needsLayout = YES; }
- (void)setTurns:(int)turns { _turns = turns & 3; [self fit]; }

- (void)pan:(NSSize)by {
    NSSize s = self.turned;
    CGFloat scale = self.scale;
    if (self.fitted || s.width < 1) return;
    _middle.x -= by.width / (s.width * scale);
    _middle.y -= by.height / (s.height * scale);
    self.needsLayout = YES;
}

- (void)mouseDown:(NSEvent *)e {
    if (e.clickCount == 2) {
        CGFloat whole = 1 / (self.window.backingScaleFactor ?: 2) / self.least;
        if (!self.fitted) [self fit]; else [self zoom:whole > 1.05 ? whole : 2 at:[self convertPoint:e.locationInWindow fromView:nil]];
    } else if (!self.fitted) [NSCursor.closedHandCursor push];
}
- (void)mouseUp:(NSEvent *)e { [NSCursor.closedHandCursor pop]; }
- (void)mouseDragged:(NSEvent *)e { [self pan:NSMakeSize(e.deltaX, -e.deltaY)]; }
- (void)scrollWheel:(NSEvent *)e {
    // Two fingers move a large picture; a wheel makes it larger and smaller.
    if (e.hasPreciseScrollingDeltas) [self pan:NSMakeSize(e.scrollingDeltaX, -e.scrollingDeltaY)];
    else if (e.scrollingDeltaY) [self zoom:pow(1.15, MAX(-4, MIN(4, e.scrollingDeltaY))) at:[self convertPoint:e.locationInWindow fromView:nil]];
}
- (void)magnifyWithEvent:(NSEvent *)e { [self zoom:1 + e.magnification at:[self convertPoint:e.locationInWindow fromView:nil]]; }
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (void)mouseMoved:(NSEvent *)e { if (self.moved) self.moved(); }
@end

#pragma mark Reading

@interface MGLookKept : NSObject { @public NSString *key; CGImageRef image; NSSize size; CGFloat side; BOOL moves; }
@end
@implementation MGLookKept
- (void)dealloc { CGImageRelease(image); }
@end

@implementation MGLookStore {
    NSMutableArray<MGLookKept *> *_kept;    // the last used at the end
    dispatch_queue_t _first, _later;
    _Atomic(NSUInteger) _ticket;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _kept = [NSMutableArray array];
    _first = dispatch_queue_create("look", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, 0));
    _later = dispatch_queue_create("look ahead", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    return self;
}

- (NSUInteger)kept { return _kept.count; }
- (void)forget { [_kept removeAllObjects]; _ticket++; }

static MGLookKept *Read(NSString *path, CGFloat side) {
    enum { Most = 60000000 };   // points in memory at once: 240 MB
    MGLookKept *k = [MGLookKept new];
    NSURL *url = [NSURL fileURLWithPath:path];
    if ([path.pathExtension.lowercaseString isEqualToString:@"svg"]) {
        NSImage *drawing = [[NSImage alloc] initWithContentsOfURL:url];
        NSSize s = drawing.size;
        if (s.width < 1 || s.height < 1) return nil;
        // Lines have no size of their own: sharp at any, so it is drawn as large as the window.
        CGFloat by = (side > 0 ? MIN(side, 8192) : 8192) / MAX(s.width, s.height);
        k->size = NSMakeSize(ceil(s.width * by), ceil(s.height * by));
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)k->size.width pixelsHigh:(NSInteger)k->size.height bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState];
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
        [drawing drawInRect:(NSRect){ .size = k->size }];
        [NSGraphicsContext restoreGraphicsState];
        k->image = CGImageRetain(rep.CGImage);
        k->side = MAX(k->size.width, k->size.height);
        return k->image ? k : nil;
    }
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return nil;
    size_t at = CGImageSourceGetPrimaryImageIndex(source), count = CGImageSourceGetCount(source);
    NSString *type = (__bridge NSString *)CGImageSourceGetType(source);
    // The largest one of an icon.
    if ([type isEqualToString:@"com.apple.icns"] || [type isEqualToString:@"com.microsoft.ico"]) {
        double best = 0;
        for (size_t i = 0; i < count; i++) {
            NSDictionary *d = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, i, NULL));
            double w = [d[(id)kCGImagePropertyPixelWidth] doubleValue];
            if (w > best) { best = w; at = i; }
        }
    } else k->moves = count > 1 && ([type isEqualToString:@"com.compuserve.gif"] || [type isEqualToString:@"public.png"] || [type isEqualToString:@"org.webmproject.webp"]);
    NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, at, NULL));
    double w = [about[(id)kCGImagePropertyPixelWidth] doubleValue], h = [about[(id)kCGImagePropertyPixelHeight] doubleValue];
    if (w < 1 || h < 1) { CFRelease(source); return nil; }
    k->size = [about[(id)kCGImagePropertyOrientation] intValue] >= 5 ? NSMakeSize(h, w) : NSMakeSize(w, h);
    double longer = MAX(w, h);
    if (side > 0) longer = MIN(longer, side);
    double area = w * h * pow(longer / MAX(w, h), 2);
    if (area > Most) longer = floor(longer * sqrt(Most / area));
    k->side = longer;
    k->image = CGImageSourceCreateThumbnailAtIndex(source, at, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(longer), (id)kCGImageSourceShouldCacheImmediately: @YES });
    CFRelease(source);
    return k->image ? k : nil;
}

/// A file that was changed is another one.
static NSString *KeyOf(NSString *path) {
    NSDictionary *d = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil];
    return [NSString stringWithFormat:@"%@\n%@\n%@", path, d[NSFileSize], d[NSFileModificationDate]];
}

- (MGLookKept *)find:(NSString *)key side:(CGFloat)side {
    for (MGLookKept *k in _kept) if ([k->key isEqualToString:key] && (k->side >= MAX(k->size.width, k->size.height) - 1 || (side > 0 && k->side >= side - 1))) {
        MGLookKept *held = k;   // the list was the only one to have it
        [_kept removeObjectIdenticalTo:held];
        [_kept addObject:held];
        return held;
    }
    return nil;
}
- (void)keep:(MGLookKept *)k {
    if (!k) return;
    enum { Kept = 3 };
    for (MGLookKept *old in [_kept copy]) if ([old->key isEqualToString:k->key]) [_kept removeObjectIdenticalTo:old];
    [_kept addObject:k];
    if (_kept.count > Kept) [_kept removeObjectAtIndex:0];
}

- (void)want:(NSString *)path side:(CGFloat)side then:(void (^)(CGImageRef, NSSize, BOOL))then {
    NSUInteger ticket = ++_ticket;
    dispatch_async(_first, ^{
        if (self->_ticket != ticket) return;
        NSString *key = KeyOf(path);
        __block MGLookKept *k;
        dispatch_sync(dispatch_get_main_queue(), ^{ k = [self find:key side:side]; });
        BOOL fresh = !k;
        if (fresh && self->_ticket == ticket) { k = Read(path, side); if (k) k->key = key; }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (fresh) [self keep:k];
            if (self->_ticket == ticket) then(k ? k->image : NULL, k ? k->size : NSZeroSize, k && k->moves);
        });
    });
}

- (void)ahead:(NSString *)path side:(CGFloat)side {
    NSUInteger ticket = _ticket;
    dispatch_async(_later, ^{
        if (self->_ticket != ticket) return;
        NSString *key = KeyOf(path);
        __block BOOL here;
        dispatch_sync(dispatch_get_main_queue(), ^{ here = [self find:key side:side] != nil; });
        if (here || self->_ticket != ticket) return;
        MGLookKept *k = Read(path, side);
        if (k) k->key = key;
        dispatch_async(dispatch_get_main_queue(), ^{ if (self->_ticket == ticket) [self keep:k]; });
    });
}
@end
