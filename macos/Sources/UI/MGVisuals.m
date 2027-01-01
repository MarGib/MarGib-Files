#import "MGVisuals.h"
#import "MGGitPill.h"
#import "MGLocalization.h"
#import <QuartzCore/QuartzCore.h>

BOOL MGMotion(void) { return !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

NSColor *MGCompanion(NSColor *accent) {
    NSColor *c = [accent colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CGFloat hue = c.hueComponent + (c.hueComponent > 0.45 ? 0.035 : -0.035);
    return [NSColor colorWithHue:hue - floor(hue) saturation:c.saturationComponent * 0.85 brightness:MIN(1, c.brightnessComponent * 1.08 + 0.04) alpha:1];
}

double MGLuminance(NSColor *c) {
    double (^line)(double) = ^(double v) { return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4); };
    return 0.2126 * line(c.redComponent) + 0.7152 * line(c.greenComponent) + 0.0722 * line(c.blueComponent);
}

NSColor *MGVivid(NSColor *accent, BOOL dark) {
    NSColor *c = [accent colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (dark) c = [[NSColor colorWithHue:c.hueComponent saturation:c.saturationComponent brightness:MIN(1, c.brightnessComponent * 1.3) alpha:1] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    // 3 : 1 against white, or against the darkest ground of a light theme with colours of its own, and 6 : 1 against black,
    // which leaves enough on dark backgrounds that are not black.
    MGTheme *theme = MGTheme.current;
    double most = !dark && theme.dialog && !theme.dark ? MIN(0.29, (MGLuminance(theme.chrome) + 0.05) / 3.1 - 0.05) : 0.29;
    for (int i = 0; i < 14 && (dark ? MGLuminance(c) < 0.25 : MGLuminance(c) > most); i++)
        c = [[c blendedColorWithFraction:0.1 ofColor:dark ? NSColor.whiteColor : NSColor.blackColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    return c;
}

NSImage *MGNeon(NSImage *symbol, CGFloat points, NSColor *base) {
    const CGFloat Room = points > 12 ? 6 : 3;
    NSImage *shape = [symbol imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:points weight:NSFontWeightSemibold]] ?: symbol;
    NSSize size = shape.size;
    NSImage *image = [NSImage imageWithSize:NSMakeSize(ceil(size.width) + 2 * Room, ceil(size.height) + 2 * Room) flipped:NO drawingHandler:^BOOL(NSRect all) {
        BOOL dark = [[NSAppearance.currentDrawingAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
        NSColor *color = MGVivid(base, dark), *end = MGVivid(MGCompanion(color), dark);
        CGContextRef c = NSGraphicsContext.currentContext.CGContext;
        CGContextSaveGState(c);
        if (dark && !MGTheme.strong) CGContextSetShadowWithColor(c, CGSizeZero, 4 * fabs(CGContextGetUserSpaceToDeviceSpaceTransform(c).a), [color colorWithAlphaComponent:0.85].CGColor);
        CGContextBeginTransparencyLayer(c, NULL);
        NSRect inside = NSMakeRect((all.size.width - size.width) / 2, (all.size.height - size.height) / 2, size.width, size.height);
        [shape drawInRect:inside];
        CGContextSetBlendMode(c, kCGBlendModeSourceIn);
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:dark ? [color blendedColorWithFraction:0.3 ofColor:NSColor.whiteColor] : color endingColor:end];
        [g drawInRect:all angle:-90];
        CGContextEndTransparencyLayer(c);
        CGContextRestoreGState(c);
        return YES;
    }];
    image.cacheMode = NSImageCacheNever;   // the colours follow the appearance
    image.accessibilityDescription = symbol.accessibilityDescription;
    return image;
}

static void WithoutAnimation(MGBlock block) {
    [CATransaction begin];
    CATransaction.disableActions = YES;
    block();
    [CATransaction commit];
}

#pragma mark Progress

@implementation MGProgressBar { CALayer *_track, *_glow; CAGradientLayer *_fill, *_light; }

enum { BarHeight = 8, LightWidth = 90 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    _track = [CALayer layer];
    _glow = [CALayer layer];
    _fill = [CAGradientLayer layer];
    _light = [CAGradientLayer layer];
    for (CALayer *l in @[_track, _glow, _fill]) { l.cornerRadius = BarHeight / 2; [self.layer addSublayer:l]; }
    _glow.shadowOffset = CGSizeZero;
    _glow.shadowRadius = 3;
    _fill.masksToBounds = YES;
    _fill.startPoint = _light.startPoint = CGPointMake(0, 0.5);
    _fill.endPoint = _light.endPoint = CGPointMake(1, 0.5);
    _light.colors = @[(id)CGColorGetConstantColor(kCGColorClear), (id)[NSColor colorWithWhite:1 alpha:0.55].CGColor, (id)CGColorGetConstantColor(kCGColorClear)];
    [_fill addSublayer:_light];
    [self.heightAnchor constraintEqualToConstant:BarHeight].active = YES;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityProgressIndicatorRole;
    [self recolor];
    return self;
}

- (id)accessibilityValue { return @(MAX(0, _fraction)); }
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self recolor]; }

- (void)recolor {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        MGTheme *theme = MGTheme.current;
        NSColor *from = self.look == MGProgressSuccess ? theme.good : self.look == MGProgressFailure ? theme.bad
                      : self.look == MGProgressResting ? theme.warn : theme.accent;
        NSColor *to = self.look == MGProgressActive ? MGCompanion(from) : [from blendedColorWithFraction:0.25 ofColor:NSColor.whiteColor] ?: from;
        self->_track.backgroundColor = [theme.text colorWithAlphaComponent:0.12].CGColor;
        self->_fill.colors = @[(id)from.CGColor, (id)to.CGColor];
        self->_glow.backgroundColor = self->_glow.shadowColor = to.CGColor;
        self->_glow.shadowOpacity = self.look == MGProgressActive ? 0.4 : 0.15;
    }];
}

- (void)setLook:(MGProgressLook)look {
    if (_look == look) return;
    _look = look;
    [self recolor];
    [self animateLight];
}

- (void)setFraction:(double)fraction {
    BOOL kind = (fraction < 0) != (_fraction < 0);
    if (fraction == _fraction) return;
    _fraction = fraction;
    [CATransaction begin];
    CATransaction.animationDuration = MGMotion() ? 0.3 : 0;
    CATransaction.animationTimingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
    [self place];
    [CATransaction commit];
    if (kind) [self animateLight];
}

- (void)layout {
    [super layout];
    WithoutAnimation(^{ self->_track.frame = self.bounds; [self place]; });
    [self animateLight];
}

- (void)place {
    CGFloat width = self.bounds.size.width;
    // A bar that has begun is at least a dot.
    CGRect r = CGRectMake(0, 0, _fraction < 0 ? width * 0.35 : _fraction > 0 ? MAX(BarHeight, width * MIN(1, _fraction)) : 0, self.bounds.size.height);
    _fill.frame = _glow.frame = r;
    _glow.hidden = !r.size.width;
}

- (void)animateLight {
    [_light removeAllAnimations];
    [_fill removeAnimationForKey:@"sway"];
    [_glow removeAnimationForKey:@"sway"];
    CGFloat width = self.bounds.size.width;
    _light.hidden = _look != MGProgressActive || !MGMotion() || !self.window || width <= 0;
    if (_light.hidden) return;
    WithoutAnimation(^{ self->_light.frame = CGRectMake(-LightWidth, 0, LightWidth, self.bounds.size.height); });
    CABasicAnimation *run = [CABasicAnimation animationWithKeyPath:@"position.x"];
    run.fromValue = @(-LightWidth);
    run.toValue = @(width + LightWidth);
    run.duration = 1.8;
    run.repeatCount = HUGE_VALF;
    run.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    [_light addAnimation:run forKey:@"run"];
    if (_fraction >= 0) return;
    CABasicAnimation *sway = [CABasicAnimation animationWithKeyPath:@"position.x"];
    sway.fromValue = @(width * 0.175);
    sway.toValue = @(width * 0.825);
    sway.duration = 0.9;
    sway.autoreverses = YES;
    sway.repeatCount = HUGE_VALF;
    sway.timingFunction = run.timingFunction;
    [_fill addAnimation:sway forKey:@"sway"];
    [_glow addAnimation:sway forKey:@"sway"];
}

- (void)viewDidMoveToWindow { [super viewDidMoveToWindow]; [self animateLight]; }
@end

@implementation MGSpeedGraph { NSMutableArray<NSNumber *> *_values; CAShapeLayer *_line, *_area; }

enum { MostValues = 48 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.wantsLayer = YES;
    _values = [NSMutableArray array];
    _area = [CAShapeLayer layer];
    _line = [CAShapeLayer layer];
    _line.fillColor = nil;
    _line.lineWidth = 1.5;
    _line.lineJoin = kCALineJoinRound;
    [self.layer addSublayer:_area];
    [self.layer addSublayer:_line];
    self.accessibilityElement = NO;
    [self recolor];
    return self;
}

- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; [self recolor]; }
- (void)recolor {
    [self.effectiveAppearance performAsCurrentDrawingAppearance:^{
        NSColor *c = MGCompanion(MGTheme.current.accent);
        self->_line.strokeColor = c.CGColor;
        self->_area.fillColor = [c colorWithAlphaComponent:0.22].CGColor;
    }];
}

- (void)add:(double)value {
    double last = _values.lastObject.doubleValue;
    [_values addObject:@(_values.count ? last + (value - last) * 0.4 : value)];   // smooth, disks work in bursts
    if (_values.count > MostValues) [_values removeObjectAtIndex:0];
    [self draw];
}

- (void)layout { [super layout]; [self draw]; }

- (void)draw {
    NSArray<NSNumber *> *values = _values;
    if (values.count < 2) return;
    double top = 1;
    for (NSNumber *n in values) top = MAX(top, n.doubleValue);
    CGFloat step = self.bounds.size.width / (values.count - 1), height = self.bounds.size.height - 3, x = 0, first = 0;   // always the whole width
    CGMutablePathRef line = CGPathCreateMutable();
    for (NSUInteger i = 0; i < values.count; i++, x += step) {
        CGFloat y = 1 + height * values[i].doubleValue / top;
        if (i) CGPathAddLineToPoint(line, NULL, x, y); else CGPathMoveToPoint(line, NULL, x, y);
    }
    CGMutablePathRef area = CGPathCreateMutableCopy(line);
    CGPathAddLineToPoint(area, NULL, x - step, 0);
    CGPathAddLineToPoint(area, NULL, first, 0);
    CGPathCloseSubpath(area);
    WithoutAnimation(^{ self->_line.path = line; self->_area.path = area; });
    CGPathRelease(line);
    CGPathRelease(area);
}
@end

@implementation MGGauge

- (NSSize)intrinsicContentSize { return NSMakeSize(46, 5); }
- (void)setFraction:(double)fraction { _fraction = fraction; self.needsDisplay = YES; }

- (void)drawRect:(NSRect)dirty {
    NSRect r = self.bounds;
    CGFloat radius = r.size.height / 2;
    [[MGTheme.current.text colorWithAlphaComponent:0.13] set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    r.size.width = MAX(r.size.height, r.size.width * MIN(1, _fraction));
    NSColor *from = _fraction > 0.97 ? MGTheme.current.bad : _fraction > 0.9 ? MGTheme.current.warn : MGTheme.current.accent;
    [[[NSGradient alloc] initWithStartingColor:from endingColor:_fraction > 0.9 ? from : MGCompanion(from)]
        drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] angle:0];
}
@end

#pragma mark Path

@interface MGCrumb : MGButton
@property BOOL last, isFile;
@property (copy) NSString *symbol;
@end

@implementation MGCrumb { BOOL _hover; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas.copy) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }

- (void)drawRect:(NSRect)dirty {
    if (_hover || self.highlighted) {
        [[MGTheme.current.accent colorWithAlphaComponent:self.highlighted ? 0.35 : 0.18] set];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:5 yRadius:5] fill];
    }
    [super drawRect:dirty];
}
@end

@implementation MGPathBar { NSArray<MGCrumb *> *_crumbs; MGCrumb *_more; NSMutableArray<NSNumber *> *_arrows; NSUInteger _firstShown; }

enum { CrumbPadding = 10, ArrowWidth = 11, SymbolGap = 0, CrumbHeight = 20 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _arrows = [NSMutableArray array];
    [self.heightAnchor constraintEqualToConstant:24].active = YES;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return self;
}

- (void)mouseDown:(NSEvent *)e { }   // the window does not move
- (void)mouseUp:(NSEvent *)e { if (self.emptyClicked && NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) self.emptyClicked(); }

- (MGCrumb *)crumb:(NSString *)title symbol:(NSString *)symbol last:(BOOL)last file:(BOOL)file run:(MGBlock)run {
    MGCrumb *b = [MGCrumb title:title run:run];
    b.bordered = NO;
    b.last = last;
    b.isFile = file;
    b.refusesFirstResponder = YES;
    b.font = [NSFont systemFontOfSize:12 weight:last ? NSFontWeightSemibold : NSFontWeightRegular];
    b.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSColor *color = file ? MGReadable(MGTheme.current.accent, MGTheme.current.chrome) : last ? MGTheme.current.text : MGTheme.current.dim;
    b.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{ NSFontAttributeName: b.font, NSForegroundColorAttributeName: color }];
    if (symbol) {
        b.image = MGNeon(MGSymbol(symbol, nil), 11, MGTheme.current.accent);
        b.imagePosition = title.length ? NSImageLeading : NSImageOnly;
    }
    return b;
}

- (void)update {
    __weak MGPathBar *me = self;
    NSMutableArray *crumbs = [NSMutableArray array];
    for (NSUInteger i = 0; i < _titles.count; i++) {
        // The way there is mostly the same as before, and only its end is new.
        MGCrumb *old = i < _crumbs.count ? _crumbs[i] : nil;
        NSString *symbol = _symbols[@(i)];
        BOOL file = [_files containsIndex:i];
        if (old && old.isFile == file && old.last == (i + 1 == _titles.count) && [old.accessibilityLabel isEqualToString:_titles[i]] && (old.symbol == symbol || [old.symbol isEqualToString:symbol])) { [crumbs addObject:old]; continue; }
        MGCrumb *b = [self crumb:_titles[i] symbol:_symbols[@(i)] last:i + 1 == _titles.count file:file run:^{ if (me.clicked) me.clicked(i); }];
        b.accessibilityLabel = _titles[i];
        b.symbol = symbol;
        [crumbs addObject:b];
    }
    if (!_more) _more = [self crumb:@"" symbol:@"ellipsis" last:NO file:NO run:^{ [me showHidden]; }];
    _more.toolTip = _more.accessibilityLabel = L(@"Folders above");
    _crumbs = crumbs;
    NSMutableArray *views = crumbs.mutableCopy;
    [views addObject:_more];
    if (_pill) [views addObject:_pill];
    if (_tail) [views addObject:_tail];
    if (![views isEqualToArray:self.subviews]) self.subviews = views;
    self.needsLayout = YES;
}

- (void)showHidden {
    NSMenu *menu = [NSMenu new];
    for (NSUInteger i = 0; i < _firstShown; i++) {
        NSMenuItem *item = [menu addItemWithTitle:_titles[i] action:@selector(chosen:) keyEquivalent:@""];
        item.target = self;
        item.tag = i;
        MGMenuImage(item, MGSymbol(_symbols[@(i)] ?: @"folder", nil));
    }
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(_more.frame), 0) inView:self];
}
- (void)chosen:(NSMenuItem *)item { if (self.clicked) self.clicked(item.tag); }

- (void)layout {
    [super layout];
    NSUInteger n = _crumbs.count;
    [_arrows removeAllObjects];
    if (!n) return;
    CGFloat space = self.bounds.size.width, widths[n], used = 0;
    for (NSUInteger i = 0; i < n; i++) widths[i] = ceil(_crumbs[i].attributedTitle.size.width) + CrumbPadding + (_symbols[@(i)] ? ceil(_crumbs[i].image.size.width) + SymbolGap : 0);
    const CGFloat more = 24 + ArrowWidth, PillGap = 6;
    NSSize tail = _tail ? _tail.intrinsicContentSize : NSZeroSize;
    enum { LeastPill = 60 };
    _tail.hidden = space - tail.width < widths[n - 1] + (n > 1 ? more : 0) + (_pill.hidden || !_pill ? 0 : LeastPill + PillGap);
    if (_tail && !_tail.hidden) {
        space -= tail.width;
        _tail.frame = NSMakeRect(space, floor((self.bounds.size.height - tail.height) / 2), tail.width, tail.height);
    }
    CGFloat pill = _pill.hidden || !_pill ? 0 : [_pill fit:MAX(0, space - widths[n - 1] - (n > 1 ? more : 0) - PillGap)];
    if (pill) space = MAX(0, space - pill - PillGap);
    _firstShown = n;
    while (_firstShown > 0) {
        CGFloat next = used + widths[_firstShown - 1] + (_firstShown < n ? ArrowWidth : 0);
        if (next + (_firstShown > 1 ? more : 0) > space && _firstShown < n) break;
        used = next;
        _firstShown--;
    }
    _more.hidden = _firstShown == 0;
    CGFloat x = 0, y = floor((self.bounds.size.height - CrumbHeight) / 2);
    if (!_more.hidden) {
        _more.frame = NSMakeRect(0, y, 24, CrumbHeight);
        [_arrows addObject:@24];
        x = more;
    }
    for (NSUInteger i = 0; i < n; i++) {
        _crumbs[i].hidden = i < _firstShown;
        if (i < _firstShown) continue;
        CGFloat w = MIN(widths[i], MAX(0, space - x));
        _crumbs[i].frame = NSMakeRect(x, y, w, CrumbHeight);
        _crumbs[i].toolTip = w < widths[i] ? _titles[i] : nil;
        x += w;
        if (i + 1 < n) { [_arrows addObject:@(x)]; x += ArrowWidth; }
    }
    if (pill) _pill.frame = NSMakeRect(x + PillGap, 0, pill, self.bounds.size.height);
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty {
    [[MGTheme.current.dim colorWithAlphaComponent:0.7] set];
    for (NSNumber *x in _arrows) {
        NSBezierPath *p = [NSBezierPath bezierPath];
        CGFloat left = x.doubleValue + 4, middle = NSMidY(self.bounds);
        [p moveToPoint:NSMakePoint(left, middle - 3.5)];
        [p lineToPoint:NSMakePoint(left + 3.5, middle)];
        [p lineToPoint:NSMakePoint(left, middle + 3.5)];
        p.lineWidth = 1.2;
        p.lineCapStyle = NSLineCapStyleRound;
        [p stroke];
    }
}
@end

@implementation MGPathLabel { NSString *_path, *_prefix; }

+ (instancetype)path:(NSString *)path prefix:(NSString *)prefix {
    MGPathLabel *f = [self labelWithString:@""];
    f->_prefix = prefix ?: @"";
    f.path = path;
    f.textColor = MGTheme.quiet;
    f.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [f setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [f setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return f;
}

+ (instancetype)tight:(NSString *)path {
    enum { Enough = 380 };
    MGPathLabel *f = [self path:path prefix:nil];
    CGFloat whole = ceil([f->_path sizeWithAttributes:@{ NSFontAttributeName: f.font }].width) + 8;
    NSLayoutConstraint *wish = [f.widthAnchor constraintEqualToConstant:whole], *least = [f.widthAnchor constraintGreaterThanOrEqualToConstant:MIN(whole, Enough)];
    wish.priority = 240;
    least.priority = 490;   // the window may be made smaller
    [NSLayoutConstraint activateConstraints:@[wish, least, [f.widthAnchor constraintLessThanOrEqualToConstant:whole]]];
    return f;
}

- (NSString *)path { return self.accessibilityLabel; }
- (void)setPath:(NSString *)path {
    _path = path.stringByAbbreviatingWithTildeInPath;
    self.stringValue = [_prefix stringByAppendingString:_path];
    self.toolTip = path;
    self.accessibilityLabel = path;
    self.needsLayout = YES;
}

- (NSSize)intrinsicContentSize { return NSMakeSize(NSViewNoIntrinsicMetric, super.intrinsicContentSize.height); }

- (void)layout {
    [super layout];
    NSArray<NSString *> *parts = _path.pathComponents;
    NSString *text = _path;
    for (NSUInteger skip = 1; skip < parts.count; skip++) {
        if ([[_prefix stringByAppendingString:text] sizeWithAttributes:@{ NSFontAttributeName: self.font }].width + 6 <= self.bounds.size.width) break;
        text = [@"…/" stringByAppendingString:[NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(skip, parts.count - skip)]]];
    }
    text = [_prefix stringByAppendingString:text];
    if (![self.stringValue isEqualToString:text]) self.stringValue = text;
}
@end

#pragma mark Dialogs

@implementation MGTile { NSImage *_symbol; }
+ (instancetype)symbol:(NSString *)symbol {
    enum { Side = 30 };
    MGTile *t = [self new];
    t->_symbol = [MGSymbol(symbol, nil) imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:NSColor.whiteColor]]];
    [t.widthAnchor constraintEqualToConstant:Side].active = [t.heightAnchor constraintEqualToConstant:Side].active = YES;
    return t;
}
- (void)drawRect:(NSRect)dirty {
    // Darkened, so that the white symbol is clear on yellow and cyan too.
    NSColor *(^deep)(NSColor *) = ^(NSColor *c) { return [[c colorUsingColorSpace:NSColorSpace.sRGBColorSpace] blendedColorWithFraction:0.25 ofColor:NSColor.blackColor]; };
    NSColor *accent = MGTheme.current.accent;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:8 yRadius:8];
    [[[NSGradient alloc] initWithStartingColor:deep(accent) endingColor:deep(MGCompanion(accent))] drawInBezierPath:shape angle:-90];
    NSSize size = _symbol.size;
    [_symbol drawInRect:NSMakeRect((self.bounds.size.width - size.width) / 2, (self.bounds.size.height - size.height) / 2, size.width, size.height)];
}
@end

@implementation MGPlate { CGFloat _radius; }
- (void)setColor:(NSColor *)color { _color = color; self.needsDisplay = YES; }
+ (instancetype)color:(NSColor *)color radius:(CGFloat)radius {
    MGPlate *p = [self new];
    p->_color = color;
    p->_radius = radius;
    p.wantsLayer = YES;
    return p;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    self.layer.backgroundColor = _color.CGColor;
    self.layer.cornerRadius = _radius;
}
- (void)viewDidChangeEffectiveAppearance { self.needsDisplay = YES; }
@end

@implementation MGHint { NSImageView *_image; NSTextField *_text; }
+ (instancetype)in:(NSView *)view {
    MGHint *h = [self new];
    h->_image = [NSImageView new];
    h->_image.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:30 weight:NSFontWeightRegular];
    h->_text = MGNote(@"");
    h->_text.alignment = NSTextAlignmentCenter;
    h->_text.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
    h->_image.contentTintColor = MGFade(MGTheme.current.dim, 0.6);
    h->_text.textColor = MGTheme.current.dim;
    h.hidden = YES;
    h.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:h];
    for (NSView *v in @[h->_image, h->_text]) { v.translatesAutoresizingMaskIntoConstraints = NO; [h addSubview:v]; }
    NSLayoutConstraint *wide = [h.widthAnchor constraintEqualToConstant:340];
    wide.priority = 240;   // below what holds the panes of a split view: a hint never makes its list wider
    [NSLayoutConstraint activateConstraints:@[
        [h.centerXAnchor constraintEqualToAnchor:view.centerXAnchor], [h.centerYAnchor constraintEqualToAnchor:view.centerYAnchor constant:10],
        wide, [h.widthAnchor constraintLessThanOrEqualToAnchor:view.widthAnchor constant:-32],
        [h->_image.topAnchor constraintEqualToAnchor:h.topAnchor], [h->_image.centerXAnchor constraintEqualToAnchor:h.centerXAnchor],
        [h->_text.topAnchor constraintEqualToAnchor:h->_image.bottomAnchor constant:10], [h->_text.bottomAnchor constraintEqualToAnchor:h.bottomAnchor],
        [h->_text.leadingAnchor constraintEqualToAnchor:h.leadingAnchor], [h->_text.trailingAnchor constraintEqualToAnchor:h.trailingAnchor]]];
    return h;
}
- (NSView *)hitTest:(NSPoint)point { return nil; }
- (void)symbol:(NSString *)symbol text:(NSString *)text { _image.image = MGSymbol(symbol, nil); _text.stringValue = text; }
@end

/// One theme of the picker with its name. The themes are one stop for the Tab key, as radio buttons are: the chosen one. The arrows choose another.
@interface MGSwatch : MGButton
@property MGTheme *theme;
@property (weak) MGThemePicker *picker;
@property (copy) NSString *name;
@end

enum { SwatchWidth = 60, SwatchHeight = 44, SwatchLeast = 74, NameHeight = 14, NameGap = 2 };

@implementation MGSwatch
- (NSDictionary *)letters {
    NSMutableParagraphStyle *middle = [NSMutableParagraphStyle new];
    middle.alignment = NSTextAlignmentCenter;
    return @{ NSFontAttributeName: [NSFont systemFontOfSize:10.5 weight:self.state ? NSFontWeightSemibold : NSFontWeightRegular], NSParagraphStyleAttributeName: middle,
              NSForegroundColorAttributeName: self.state ? NSColor.labelColor : MGTheme.quiet };
}
- (NSSize)intrinsicContentSize {
    NSFont *widest = [NSFont systemFontOfSize:10.5 weight:NSFontWeightSemibold];
    return NSMakeSize(MAX(SwatchLeast, ceil([self.name sizeWithAttributes:@{ NSFontAttributeName: widest }].width) + 8), SwatchHeight + NameGap + NameHeight);
}
- (NSEdgeInsets)alignmentRectInsets { return NSEdgeInsetsZero; }
- (NSRect)picture { return NSMakeRect(floor((self.bounds.size.width - SwatchWidth) / 2), 0, SwatchWidth, SwatchHeight); }
- (NSRect)focusRingMaskBounds { return self.picture; }
- (void)drawFocusRingMask { [[NSBezierPath bezierPathWithRoundedRect:self.picture xRadius:9 yRadius:9] fill]; }
- (BOOL)canBecomeKeyView { return self.state && super.canBecomeKeyView; }
- (id)accessibilityValue { return @(self.state); }
- (void)keyDown:(NSEvent *)event {
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    NSArray<NSButton *> *all = self.picker.tiles;
    NSInteger wide = ((NSStackView *)self.picker.arrangedSubviews.firstObject).arrangedSubviews.count, at = (NSInteger)[all indexOfObject:self], last = (NSInteger)all.count - 1, next = at;
    switch (key) {
        case NSRightArrowFunctionKey: next = at + 1; break;
        case NSLeftArrowFunctionKey: next = at - 1; break;
        case NSDownArrowFunctionKey: if (at < wide) next = MIN(at + wide, last); break;
        case NSUpArrowFunctionKey: if (at >= wide) next = at - wide; break;
        default: [super keyDown:event]; return;
    }
    if (next != at && next >= 0 && next <= last) [all[next] performClick:nil];
}

static void DrawWindow(MGTheme *theme, NSRect r) {
    [theme.background set];
    NSRectFill(r);
    NSRect side = NSMakeRect(NSMinX(r), NSMinY(r), 14, r.size.height);
    [theme.chrome set];
    NSRectFill(side);
    for (int i = 0; i < 4; i++) {
        [i == 1 ? theme.accent : [theme.text colorWithAlphaComponent:0.55] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(NSMaxX(side) + 5, NSMinY(r) + 7 + i * 7, i == 1 ? 28 : 24 - i * 4, 3.5) xRadius:1.75 yRadius:1.75] fill];
        if (i < 3) [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMinX(r) + 5, NSMinY(r) + 7 + i * 7, 4, 4)] fill];
    }
}

- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    [self.name drawInRect:NSMakeRect(0, SwatchHeight + NameGap, self.bounds.size.width, NameHeight) withAttributes:self.letters];
    NSRect r = NSInsetRect(self.picture, 4, 4);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6] addClip];
    if (self.theme.appearance) [self.theme.appearance performAsCurrentDrawingAppearance:^{ DrawWindow(self.theme, r); }];
    else for (int half = 0; half < 2; half++) {   // what follows the system is half light, half dark
        [NSGraphicsContext saveGraphicsState];
        NSRectClip(NSMakeRect(half ? NSMidX(r) : NSMinX(r), NSMinY(r), r.size.width / 2, r.size.height));
        [[NSAppearance appearanceNamed:half ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua] performAsCurrentDrawingAppearance:^{ DrawWindow(self.theme, r); }];
        [NSGraphicsContext restoreGraphicsState];
    }
    [NSGraphicsContext restoreGraphicsState];
    [self.state ? MGTheme.current.accent : NSColor.separatorColor set];
    NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, self.state ? -2.5 : 0, self.state ? -2.5 : 0) xRadius:self.state ? 8 : 6 yRadius:self.state ? 8 : 6];
    ring.lineWidth = self.state ? 2 : 1;
    [ring stroke];
}
@end

@implementation MGThemePicker
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.alignment = NSLayoutAttributeLeading;
    self.spacing = 8;
    self.edgeInsets = NSEdgeInsetsMake(8, 0, 6, 0);
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityRadioGroupRole;
    self.accessibilityLabel = [L(@"Theme:") stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" :"]];
    NSArray *names = MGTheme.names, *titles = MGTheme.titles;
    __weak MGThemePicker *me = self;
    NSMutableArray<MGSwatch *> *tiles = [NSMutableArray array], *rows[2] = { [NSMutableArray array], [NSMutableArray array] };   // light above, dark below
    for (NSUInteger i = 0; i < names.count; i++) {
        NSString *name = names[i];
        MGSwatch *s = [MGSwatch title:@"" run:^{ me.selected = name; if (me.changed) me.changed(name); }];
        s.theme = [MGTheme themeNamed:name];
        s.picker = self;
        s.bordered = NO;
        s.name = s.toolTip = s.accessibilityLabel = titles[i];
        s.accessibilityRole = NSAccessibilityRadioButtonRole;
        [tiles addObject:s];
        [rows[s.theme.dark || rows[1].count] addObject:s];
    }
    for (int i = 0; i < 2; i++) {
        NSStackView *row = [NSStackView stackViewWithViews:rows[i]];
        row.spacing = 1;
        row.distribution = NSStackViewDistributionEqualSpacing;
        [self addArrangedSubview:row];
        [row.widthAnchor constraintEqualToAnchor:self.widthAnchor].active = YES;
    }
    // A long name makes its own column wider, not all of them.
    for (NSUInteger i = 0; i < MIN(rows[0].count, rows[1].count); i++) [rows[0][i].widthAnchor constraintEqualToAnchor:rows[1][i].widthAnchor].active = YES;
    _tiles = tiles;
    return self;
}
- (void)setSelected:(NSString *)selected {
    _selected = [selected copy];
    MGSwatch *chosen = nil;
    for (MGSwatch *s in _tiles) {
        s.state = [s.theme.name isEqualToString:selected];
        s.needsDisplay = YES;
        if (s.state) chosen = s;
    }
    NSResponder *focus = self.window.firstResponder;   // goes along, so that never two themes are marked
    if (chosen && focus != chosen && [focus isKindOfClass:MGSwatch.class]) [self.window makeFirstResponder:chosen];
}
@end

#pragma mark - Popover

/// The same colour behind the card, where it reaches into the arrow.
@interface MGPopGround : NSView
@end
@implementation MGPopGround
- (void)drawRect:(NSRect)dirty { [MGTheme.current.dialog ?: MGTheme.current.background set]; NSRectFill(self.bounds); }
@end
@implementation MGPopCard
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSView *frame = self.superview;
    if (!self.window || !frame) return;
    MGPopGround *ground = [[MGPopGround alloc] initWithFrame:frame.bounds];
    ground.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [frame addSubview:ground positioned:NSWindowBelow relativeTo:self];
}
- (BOOL)step:(NSInteger)by {
    NSMutableArray<NSView *> *open = [NSMutableArray array];
    for (NSButton *b in self.stops) if (b.enabled) [open addObject:b];
    if (!open.count) return NO;
    NSUInteger at = [open indexOfObject:(NSView *)self.window.firstResponder];
    NSUInteger next = at == NSNotFound ? (by > 0 ? 0 : open.count - 1) : (at + open.count + by) % open.count;
    return [self.window makeFirstResponder:open[next]];
}
- (void)keyDown:(NSEvent *)event {
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    if (key == NSUpArrowFunctionKey) [self step:-1];
    else if (key == NSDownArrowFunctionKey) [self step:1];
    else if (key == NSCarriageReturnCharacter && [self.window.firstResponder isKindOfClass:NSButton.class]) [(NSButton *)self.window.firstResponder performClick:nil];
    else [super keyDown:event];
}
@end
