#import "MGGitPanes.h"
#import "MGLocalization.h"

@implementation MGGitFrame
static NSEventModifierFlags Flags(NSEvent *event) { return event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl); }
- (BOOL)take:(NSEvent *)event {
    NSString *text = event.charactersIgnoringModifiers.lowercaseString;
    return !MGIsComposing(self) && !self.attachedSheet && text.length && self.pressed && self.pressed([text characterAtIndex:0], Flags(event));
}
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    // Keys without Command come once more, as ordinary ones.
    if (Flags(event) & NSEventModifierFlagCommand && [self take:event]) return YES;
    return [super performKeyEquivalent:event];
}
- (void)sendEvent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown && !(Flags(event) & NSEventModifierFlagCommand) && [self take:event]) return;
    [super sendEvent:event];
}
@end

@implementation MGGitSplit { NSArray<NSArray<NSNumber *> *> *_widths; NSString *_name; NSMutableArray<NSNumber *> *_wanted; NSInteger _dragged; CGFloat _from, _was; }
enum { Gap = 8 };
+ (instancetype)with:(NSArray<NSView *> *)parts widths:(NSArray<NSArray<NSNumber *> *> *)widths name:(NSString *)name {
    MGGitSplit *split = [self new];
    split->_parts = parts;
    split->_widths = widths;
    split->_name = [@"gitWidths." stringByAppendingString:name];
    split->_dragged = -1;
    split->_wanted = [NSMutableArray array];
    NSArray<NSNumber *> *kept = [NSUserDefaults.standardUserDefaults arrayForKey:split->_name];
    for (NSUInteger i = 0; i < parts.count; i++) {
        BOOL good = kept.count == parts.count && [kept[i] isKindOfClass:NSNumber.class];
        [split->_wanted addObject:good && widths[i][1].doubleValue ? kept[i] : widths[i][1]];
        [split addSubview:parts[i]];
    }
    return split;
}
- (void)setHidesFirst:(BOOL)hides {
    if (_hidesFirst == hides) return;
    _hidesFirst = hides;
    self.needsLayout = YES;
    [self.window invalidateCursorRectsForView:self];
}
- (void)layout {
    [super layout];
    NSUInteger n = self.parts.count, first = self.hidesFirst;
    CGFloat width[8], room = self.bounds.size.width - Gap * (n - first - 1), sum = 0;
    for (NSUInteger i = first; i < n; i++) {
        CGFloat least = _widths[i][0].doubleValue;
        width[i] = _widths[i][1].doubleValue ? MAX(least, MIN(_wanted[i].doubleValue, _widths[i][2].doubleValue)) : least;
        sum += width[i];
    }
    // Too narrow: the ones with a width of their own give, the last one first.
    for (NSUInteger i = n; i-- > first && sum > room;) { CGFloat give = MIN(sum - room, width[i] - _widths[i][0].doubleValue); width[i] -= give; sum -= give; }
    for (NSUInteger i = first; i < n; i++) if (!_widths[i][1].doubleValue) width[i] += MAX(0, room - sum);
    CGFloat x = 0;
    for (NSUInteger i = 0; i < n; i++) {
        self.parts[i].hidden = i < first;
        if (i < first) continue;
        self.parts[i].frame = NSMakeRect(x, 0, floor(width[i]), self.bounds.size.height);
        x += floor(width[i]) + Gap;
    }
    [self.window invalidateCursorRectsForView:self];
}
/// The gap before part `i`.
- (NSRect)gap:(NSUInteger)i { return NSMakeRect(NSMinX(self.parts[i].frame) - Gap, 0, Gap, self.bounds.size.height); }
- (void)resetCursorRects { for (NSUInteger i = 1 + self.hidesFirst; i < self.parts.count; i++) [self addCursorRect:[self gap:i] cursor:NSCursor.resizeLeftRightCursor]; }
- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    _dragged = -1;
    for (NSUInteger i = 1 + self.hidesFirst; i < self.parts.count; i++) if (NSPointInRect(p, NSInsetRect([self gap:i], -1, 0))) _dragged = _widths[i - 1][1].doubleValue ? i - 1 : i;
    if (_dragged < 0) return;
    _from = p.x;
    _was = self.parts[_dragged].frame.size.width;
    if (event.clickCount == 2) { _wanted[_dragged] = _widths[_dragged][1]; self.needsLayout = YES; [self keep]; }
}
- (void)mouseDragged:(NSEvent *)event {
    if (_dragged < 0) return;
    CGFloat by = [self convertPoint:event.locationInWindow fromView:nil].x - _from;
    NSUInteger rest = 0;
    while (_widths[rest][1].doubleValue) rest++;
    CGFloat most = MIN(_widths[_dragged][2].doubleValue, self.parts[_dragged].frame.size.width + self.parts[rest].frame.size.width - _widths[rest][0].doubleValue);
    _wanted[_dragged] = @(MAX(_widths[_dragged][0].doubleValue, MIN(most, _was + ((NSUInteger)_dragged < rest ? by : -by))));
    self.needsLayout = YES;
}
- (void)mouseUp:(NSEvent *)event { if (_dragged >= 0) [self keep]; _dragged = -1; }
- (void)keep { [NSUserDefaults.standardUserDefaults setObject:_wanted forKey:_name]; }
@end

@implementation MGGitPane
- (instancetype)initWithHost:(id<MGGitHost>)host { self = [super init]; _host = host; return self; }
- (NSView *)center { return nil; }
- (NSView *)right { return nil; }
- (void)update {}
- (void)showButtons {}
- (NSArray<NSView *> *)stops { return @[]; }
- (void)compare {}
- (void)edit {}
- (BOOL)find { return NO; }
- (BOOL)enter:(BOOL)back { return NO; }
- (BOOL)escape { return NO; }
@end

/// The lines, and beside them the strip when there is one.
@interface MGGitDiffBody : NSView
@end
@implementation MGGitDiffBody
- (void)layout {
    [super layout];
    enum { Wide = 12 };
    NSRect all = self.bounds;
    CGFloat strip = 0;
    for (NSView *v in self.subviews) if ([v isKindOfClass:MGGitStrip.class]) { strip = Wide; v.frame = NSMakeRect(all.size.width - Wide, 0, Wide, all.size.height); }
    for (NSView *v in self.subviews) if ([v isKindOfClass:MGGitDiffView.class]) v.frame = NSMakeRect(0, 0, MAX(0, all.size.width - strip), all.size.height);
}
@end

@implementation MGGitFileView { NSUInteger _asked; NSView *_body; MGGitStrip *_strip; }
- (instancetype)initWithButtons:(NSArray<MGGitButton *> *)buttons {
    self = [super initWithFrame:NSZeroRect];
    _head = [[MGGitHead alloc] initWithButtons:buttons];
    _note = MGNote(@"");
    _note.textColor = [MGTheme.current ink:MGTheme.current.warn];
    _note.hidden = YES;
    _diff = [MGGitDiffView new];
    _body = [MGGitDiffBody new];
    [_body setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    [_body addSubview:_diff];
    NSStackView *top = MGColumn(@[_head, _note]);
    top.detachesHiddenViews = YES;
    top.spacing = 4;
    [_head.widthAnchor constraintEqualToAnchor:top.widthAnchor].active = [_note.widthAnchor constraintEqualToAnchor:top.widthAnchor].active = YES;
    NSView *all = MGGitBelow(@[top, MGGitRule(), _body], @[@14, @0, @0], 6, 6, 0);
    all.frame = self.bounds;
    all.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:all];
    return self;
}

- (void)setWithStrip:(BOOL)with {
    if (_withStrip == with) return;
    _withStrip = with;
    [_strip removeFromSuperview];
    _strip = nil;
    _body.needsLayout = YES;
    if (!with) return;
    _strip = [MGGitStrip new];
    _strip.view = _diff;
    [_body addSubview:_strip positioned:NSWindowAbove relativeTo:_diff];
}

- (void)setExtra:(NSView *)extra {
    [_extra removeFromSuperview];
    _extra = extra;
    if (!extra) return;
    extra.frame = _body.bounds;
    extra.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_body addSubview:extra];
}
- (void)setPlace:(NSString *)place { if (_place != place && ![_place isEqualToString:place]) { _place = [place copy]; [self showNumbers]; } }
- (void)showNumbers {
    MGGitDiff *diff = _diff.diff;
    MGTheme *theme = MGTheme.current;
    NSMutableAttributedString *text = [NSMutableAttributedString new];
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
    void (^add)(NSString *, NSColor *) = ^(NSString *part, NSColor *color) { [text appendAttributedString:[[NSAttributedString alloc] initWithString:part attributes:@{ NSForegroundColorAttributeName: color, NSFontAttributeName: font }]]; };
    if (diff.lines.count) {
        add([NSString stringWithFormat:@"+%@  ", MGFormatCount(_diff.added)], [theme ink:theme.good]);
        add([@"−" stringByAppendingString:MGFormatCount(_diff.removed)], [theme ink:theme.bad]);
        if (diff.isCut) add([@"  " stringByAppendingString:L(@"only the beginning")], theme.dim);
    }
    if (_place.length) add([@"   " stringByAppendingString:_place], theme.dim);
    _head.more.attributedStringValue = text;
    _strip.needsDisplay = YES;
    _head.needsLayout = YES;
}

- (void)show:(MGGitChange *)c of:(MGGitRepo *)repo with:(MGGitDiff *(^)(NSError **))read {
    NSUInteger ticket = ++_asked;
    _file = c;
    _head.name.stringValue = c.path.lastPathComponent ?: @"";
    _head.name.toolTip = c.path;
    _head.more.stringValue = @"";
    _head.needsLayout = YES;
    _place = nil;
    if (!c || c.isFolder) self.extra = nil;
    if (!c) { [_diff show:nil file:@""]; return; }
    if (c.isFolder) { [_diff say:L(@"This is a folder.") symbol:@"folder"]; return; }
    __block MGGitDiff *diff;
    __block NSError *failure;
    [repo run:^{ NSError *e; diff = read(&e); failure = e; } then:^{
        if (self->_asked != ticket) return;
        MGGitDiffView *view = self->_diff;
        self.extra = nil;
        if (diff.isBinary && self.binary && self.binary(diff)) { [view show:nil file:@""]; return; }
        if (!diff) [view say:failure.gitDetails ?: failure.localizedDescription ?: L(@"Git could not do this.") symbol:@"exclamationmark.triangle"];
        else if (diff.isBinary) [view say:[NSString stringWithFormat:L(@"This is not text. Before: %@, now: %@"), diff.sizeBefore ? MGFormatBytes(diff.sizeBefore) : @"—", diff.sizeAfter ? MGFormatBytes(diff.sizeAfter) : @"—"] symbol:@"doc"];
        else if (!diff.lines.count) [view say:c.from ? L(@"Only the name is new.") : L(@"The text is the same.") symbol:@"equal.circle"];
        else [view show:diff file:c.path];
        [self showNumbers];
        if (self.shown) self.shown();
    }];
}
@end
