#import "MGTabs.h"
#import "MGLocalization.h"
#import "MGPanel.h"
#import "MGTheme.h"

enum { Height = 24, Gap = 3, Cross = 16, Widest = 220, Least = 90 };

/// One tab for VoiceOver.
@interface MGSpokenTab : NSAccessibilityElement
@property (weak) MGTabs *tabs;
@property NSInteger index;
@end
@implementation MGSpokenTab
- (BOOL)accessibilityPerformPress { self.tabs.chosen(self.index); return YES; }
@end

@implementation MGTabs {
    NSInteger _pointed;      // -1 when the mouse is elsewhere
    BOOL _onCross;
    NSInteger _pressed;      // the cross under the button that is held down, -1 for none
    NSInteger _waiting;      // files are held over this tab, -1 for none
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _pointed = _pressed = _waiting = -1;
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, MGServerPaths]];
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityTabGroupRole;
    self.accessibilityLabel = L(@"Tabs");
    return self;
}

- (BOOL)isFlipped { return YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(NSViewNoIntrinsicMetric, Height); }

- (void)setTitles:(NSArray<NSString *> *)titles { _titles = [titles copy]; [self changed]; }
- (void)setPaths:(NSArray<NSString *> *)paths { _paths = [paths copy]; [self changed]; }
- (void)setSelected:(NSInteger)selected { _selected = selected; [self changed]; }
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; [self changed]; }

- (void)changed {
    self.needsDisplay = YES;
    [self removeAllToolTips];
    if (_paths.count != _titles.count) return;
    for (NSUInteger i = 0; i < _titles.count; i++) {
        NSRect all = [self rectOfTab:i], cross = [self crossOfTab:i];
        [self addToolTipRect:NSMakeRect(NSMinX(all), 0, NSMinX(cross) - NSMinX(all), Height) owner:_paths[i] userData:NULL];
        [self addToolTipRect:cross owner:L(@"Close tab (⌘W)") userData:NULL];
    }
}

/// All of one width. When there are many, the open one keeps room for its name and its cross.
- (NSRect)rectOfTab:(NSInteger)tab {
    CGFloat all = self.bounds.size.width + Gap, count = MAX(1, _titles.count), width = MIN(Widest, all / count), open = width;
    if (width < Least && count > 1) { open = MAX(width, MIN(Least, all / 3)); width = (all - open) / (count - 1); }
    return NSMakeRect(tab * width + (tab > _selected ? open - width : 0), 0, (tab == _selected ? open : width) - Gap, Height);
}

/// Where there is no room for a name and a cross, the name matters more.
- (NSRect)crossOfTab:(NSInteger)tab {
    NSRect r = [self rectOfTab:tab];
    if (r.size.width < 3 * Cross && tab != _selected) return NSMakeRect(NSMaxX(r), 0, 0, 0);
    return NSMakeRect(NSMaxX(r) - Cross - 4, (Height - Cross) / 2, Cross, Cross);
}

- (NSInteger)tabAt:(NSEvent *)event cross:(BOOL *)cross {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    for (NSUInteger i = 0; i < _titles.count; i++) if (NSPointInRect(p, [self rectOfTab:i])) {
        if (cross) *cross = NSPointInRect(p, [self crossOfTab:i]);
        return i;
    }
    if (cross) *cross = NO;
    return -1;
}

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.lineBreakMode = NSLineBreakByTruncatingMiddle;
    style.alignment = NSTextAlignmentCenter;
    for (NSUInteger i = 0; i < _titles.count; i++) {
        NSRect r = [self rectOfTab:i], cross = [self crossOfTab:i];
        BOOL open = (NSInteger)i == _selected, pointed = (NSInteger)i == _pointed || (NSInteger)i == _waiting;
        NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:6 yRadius:6];
        [MGFade(theme.text, open ? 0.13 : pointed ? 0.08 : 0.04) setFill];
        [shape fill];
        if (open) { [theme.border setStroke]; [shape stroke]; }
        NSColor *color = open || pointed ? theme.text : theme.dim;
        NSDictionary *look = @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:open ? NSFontWeightSemibold : NSFontWeightRegular], NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: style };
        CGFloat side = cross.size.width ? Cross + 6 : 4, high = ceil([_titles[i] sizeWithAttributes:look].height);
        [_titles[i] drawInRect:NSMakeRect(NSMinX(r) + side, floor((Height - high) / 2), r.size.width - 2 * side, high) withAttributes:look];
        if (!cross.size.width) continue;
        if ((NSInteger)i == _pointed && _onCross) {
            [MGFade(theme.text, _pressed == (NSInteger)i ? 0.28 : 0.16) setFill];
            [[NSBezierPath bezierPathWithRoundedRect:cross xRadius:4 yRadius:4] fill];
        }
        NSBezierPath *lines = [NSBezierPath bezierPath];
        NSRect x = NSInsetRect(cross, 5, 5);
        [lines moveToPoint:x.origin]; [lines lineToPoint:NSMakePoint(NSMaxX(x), NSMaxY(x))];
        [lines moveToPoint:NSMakePoint(NSMaxX(x), NSMinY(x))]; [lines lineToPoint:NSMakePoint(NSMinX(x), NSMaxY(x))];
        lines.lineWidth = 1.3;
        lines.lineCapStyle = NSLineCapStyleRound;
        [color setStroke];
        [lines stroke];
    }
}

#pragma mark Mouse

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }

- (void)mouseMoved:(NSEvent *)event {
    BOOL cross;
    NSInteger tab = [self tabAt:event cross:&cross];
    if (tab == _pointed && cross == _onCross) return;
    _pointed = tab;
    _onCross = cross;
    self.needsDisplay = YES;
}
- (void)mouseEntered:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseExited:(NSEvent *)event { _pointed = -1; _onCross = NO; self.needsDisplay = YES; }

- (void)mouseDown:(NSEvent *)event {
    [self mouseMoved:event];
    if (_pointed < 0) return;
    if (_onCross) { _pressed = _pointed; self.needsDisplay = YES; }
    else self.chosen(_pointed);
}
- (void)mouseDragged:(NSEvent *)event { [self mouseMoved:event]; }
- (void)mouseUp:(NSEvent *)event {
    [self mouseMoved:event];
    NSInteger pressed = _pressed;
    _pressed = -1;
    self.needsDisplay = YES;
    if (pressed >= 0 && _onCross && _pointed == pressed) self.closed(pressed);
}

- (void)otherMouseUp:(NSEvent *)event {
    NSInteger tab = [self tabAt:event cross:NULL];
    if (event.buttonNumber == 2 && tab >= 0) self.closed(tab); else [super otherMouseUp:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event {
    NSInteger tab = [self tabAt:event cross:NULL];
    return tab < 0 ? nil : self.menuFor(tab);
}

#pragma mark Files let go over a tab go to its folder, and held over it they open it

- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info {
    NSPoint p = [self convertPoint:info.draggingLocation fromView:nil];
    NSInteger tab = -1;
    for (NSUInteger i = 0; i < _titles.count; i++) if (NSPointInRect(p, [self rectOfTab:i])) tab = i;
    NSDragOperation what = tab < 0 ? NSDragOperationNone : self.dropped(tab, info, NO);
    if (tab == _waiting) return what;
    _waiting = tab;
    self.needsDisplay = YES;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(openWaiting) object:nil];
    if (tab >= 0 && tab != _selected) [self performSelector:@selector(openWaiting) withObject:nil afterDelay:0.5 inModes:@[NSRunLoopCommonModes]];
    return what;
}
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info {
    NSInteger tab = _waiting;
    [self draggingExited:info];
    return tab >= 0 && self.dropped(tab, info, YES) != NSDragOperationNone;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self draggingUpdated:info]; }
- (void)draggingExited:(id<NSDraggingInfo>)info { _waiting = -1; self.needsDisplay = YES; [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(openWaiting) object:nil]; }
- (void)openWaiting { if (_waiting >= 0 && _waiting < (NSInteger)_titles.count) self.chosen(_waiting); }

#pragma mark VoiceOver

- (NSArray *)accessibilityChildren {
    NSMutableArray *all = [NSMutableArray array];
    __weak MGTabs *me = self;
    for (NSUInteger i = 0; i < _titles.count; i++) {
        MGSpokenTab *tab = [MGSpokenTab new];
        tab.tabs = self;
        tab.index = i;
        tab.accessibilityParent = self;
        tab.accessibilityRole = NSAccessibilityRadioButtonRole;
        tab.accessibilitySubrole = NSAccessibilityTabButtonSubrole;
        tab.accessibilityLabel = _titles[i];
        tab.accessibilityValue = @((NSInteger)i == _selected);
        tab.accessibilityFrameInParentSpace = [self rectOfTab:i];
        tab.accessibilityCustomActions = @[[[NSAccessibilityCustomAction alloc] initWithName:L(@"Close Tab") handler:^BOOL { me.closed(i); return YES; }]];
        [all addObject:tab];
    }
    return all;
}
@end
