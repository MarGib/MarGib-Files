#import "NCVisuals.h"
#import "NCLocalization.h"
#import <QuartzCore/QuartzCore.h>

BOOL NCMotion(void) { return !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion; }

NSColor *NCCompanion(NSColor *accent) {
    NSColor *c = [accent colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    CGFloat hue = c.hueComponent + (c.hueComponent > 0.45 && c.hueComponent < 0.62 ? 0.14 : c.hueComponent >= 0.62 ? 0.12 : -0.07);
    return [NSColor colorWithHue:hue - floor(hue) saturation:MIN(1, c.saturationComponent * 0.75) brightness:MIN(1, c.brightnessComponent * 1.1 + 0.05) alpha:1];
}

static void WithoutAnimation(NCBlock block) {
    [CATransaction begin];
    CATransaction.disableActions = YES;
    block();
    [CATransaction commit];
}

#pragma mark Progress

@implementation NCProgressBar { CALayer *_track, *_glow; CAGradientLayer *_fill, *_light; }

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
    _glow.shadowRadius = 5;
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
        NCTheme *theme = NCTheme.current;
        NSColor *from = self.look == NCProgressSuccess ? NSColor.systemGreenColor : self.look == NCProgressFailure ? NSColor.systemRedColor
                      : self.look == NCProgressResting ? NSColor.systemOrangeColor : theme.accent;
        NSColor *to = self.look == NCProgressActive ? NCCompanion(from) : [from blendedColorWithFraction:0.25 ofColor:NSColor.whiteColor] ?: from;
        self->_track.backgroundColor = [theme.text colorWithAlphaComponent:0.12].CGColor;
        self->_fill.colors = @[(id)from.CGColor, (id)to.CGColor];
        self->_glow.backgroundColor = self->_glow.shadowColor = to.CGColor;
        self->_glow.shadowOpacity = self.look == NCProgressActive ? 0.7 : 0.25;
    }];
}

- (void)setLook:(NCProgressLook)look {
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
    CATransaction.animationDuration = NCMotion() ? 0.3 : 0;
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
    _light.hidden = _look != NCProgressActive || !NCMotion() || !self.window || width <= 0;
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

@implementation NCSpeedGraph { NSMutableArray<NSNumber *> *_values; CAShapeLayer *_line, *_area; }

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
        NSColor *c = NCCompanion(NCTheme.current.accent);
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
    if (_values.count < 2) return;
    double top = 1;
    for (NSNumber *n in _values) top = MAX(top, n.doubleValue);
    CGFloat step = self.bounds.size.width / (MostValues - 1), height = self.bounds.size.height - 3;
    CGFloat x = self.bounds.size.width - step * (_values.count - 1), first = x;
    CGMutablePathRef line = CGPathCreateMutable();
    for (NSUInteger i = 0; i < _values.count; i++, x += step) {
        CGFloat y = 1 + height * _values[i].doubleValue / top;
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

@implementation NCGauge

- (NSSize)intrinsicContentSize { return NSMakeSize(46, 5); }
- (void)setFraction:(double)fraction { _fraction = fraction; self.needsDisplay = YES; }

- (void)drawRect:(NSRect)dirty {
    NSRect r = self.bounds;
    CGFloat radius = r.size.height / 2;
    [[NCTheme.current.text colorWithAlphaComponent:0.13] set];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
    r.size.width = MAX(r.size.height, r.size.width * MIN(1, _fraction));
    NSColor *from = _fraction > 0.97 ? NSColor.systemRedColor : _fraction > 0.9 ? NSColor.systemOrangeColor : NCTheme.current.accent;
    [[[NSGradient alloc] initWithStartingColor:from endingColor:_fraction > 0.9 ? from : NCCompanion(from)]
        drawInBezierPath:[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] angle:0];
}
@end

#pragma mark Path

@interface NCCrumb : NCButton
@property BOOL last;
@property (copy) NCBlock doubleBlock;
@end

@implementation NCCrumb { BOOL _hover; }

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas.copy) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInActiveApp | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)e { if (e.clickCount == 2 && self.doubleBlock) self.doubleBlock(); else [super mouseDown:e]; }

- (void)drawRect:(NSRect)dirty {
    if (_hover || self.highlighted) {
        [[NCTheme.current.accent colorWithAlphaComponent:self.highlighted ? 0.35 : 0.18] set];
        [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:5 yRadius:5] fill];
    }
    [super drawRect:dirty];
}
@end

@implementation NCPathBar { NSArray<NCCrumb *> *_crumbs; NCCrumb *_more; NSMutableArray<NSNumber *> *_arrows; NSUInteger _firstShown; }

enum { CrumbPadding = 10, ArrowWidth = 11, SymbolGap = 5, CrumbHeight = 20 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _arrows = [NSMutableArray array];
    [self.heightAnchor constraintEqualToConstant:22].active = YES;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return self;
}

- (NCCrumb *)crumb:(NSString *)title symbol:(NSString *)symbol last:(BOOL)last run:(NCBlock)run {
    NCCrumb *b = [NCCrumb title:title run:run];
    b.bordered = NO;
    b.last = last;
    b.refusesFirstResponder = YES;
    b.font = [NSFont systemFontOfSize:12 weight:last ? NSFontWeightSemibold : NSFontWeightRegular];
    b.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSColor *color = last ? NCTheme.current.text : NCTheme.current.dim;
    b.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{ NSFontAttributeName: b.font, NSForegroundColorAttributeName: color }];
    if (symbol) {
        b.image = [NCSymbol(symbol, nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightMedium]];
        b.imagePosition = title.length ? NSImageLeading : NSImageOnly;
        b.contentTintColor = last ? NCTheme.current.accent : NCTheme.current.dim;
    }
    __weak NCPathBar *me = self;
    b.doubleBlock = ^{ if (me.doubleClicked) me.doubleClicked(); };
    return b;
}

- (void)update {
    __weak NCPathBar *me = self;
    NSMutableArray *crumbs = [NSMutableArray array];
    for (NSUInteger i = 0; i < _titles.count; i++) {
        NCCrumb *b = [self crumb:_titles[i] symbol:_symbols[@(i)] last:i + 1 == _titles.count run:^{ if (me.clicked) me.clicked(i); }];
        b.accessibilityLabel = _titles[i];
        [crumbs addObject:b];
    }
    _more = [self crumb:@"" symbol:@"ellipsis" last:NO run:^{ [me showHidden]; }];
    _more.toolTip = _more.accessibilityLabel = L(@"Folders above");
    _crumbs = crumbs;
    self.subviews = [crumbs arrayByAddingObject:_more];
    self.needsLayout = YES;
}

- (void)showHidden {
    NSMenu *menu = [NSMenu new];
    for (NSUInteger i = 0; i < _firstShown; i++) {
        NSMenuItem *item = [menu addItemWithTitle:_titles[i] action:@selector(chosen:) keyEquivalent:@""];
        item.target = self;
        item.tag = i;
        item.image = NCSymbol(_symbols[@(i)] ?: @"folder", nil);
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
    const CGFloat more = 24 + ArrowWidth;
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
    self.needsDisplay = YES;
}

- (void)drawRect:(NSRect)dirty {
    [[NCTheme.current.dim colorWithAlphaComponent:0.7] set];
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

@implementation NCPathLabel { NSString *_path, *_prefix; }

+ (instancetype)path:(NSString *)path prefix:(NSString *)prefix {
    NCPathLabel *f = [self labelWithString:@""];
    f->_path = path.stringByAbbreviatingWithTildeInPath;
    f->_prefix = prefix ?: @"";
    f.stringValue = [f->_prefix stringByAppendingString:f->_path];
    f.toolTip = path;
    f.accessibilityLabel = path;
    f.textColor = NSColor.secondaryLabelColor;
    f.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [f setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [f setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return f;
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
