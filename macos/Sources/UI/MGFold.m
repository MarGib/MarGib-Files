#import "MGFold.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import <objc/runtime.h>

@implementation MGFoldStrip { NSTrackingArea *_pointer; BOOL _over, _aimed; }

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    [self registerForDraggedTypes:@[NSPasteboardTypeFileURL, MGServerPaths]];
    self.wantsLayer = YES;
    self.accessibilityElement = YES;
    self.accessibilityRole = NSAccessibilityButtonRole;
    return self;
}

- (NSString *)title { return self.panel.place.title; }
- (NSString *)accessibilityLabel { return [NSString stringWithFormat:L(@"Expand Panel %@"), self.title]; }
- (BOOL)accessibilityPerformPress { self.pressed(); return YES; }
- (NSString *)toolTip { return [NSString stringWithFormat:@"%@\n%@ (⇧F9)", self.panel.place.found ? self.title : self.panel.path, L(@"Expand Panel")]; }

/// The disk or the server, told from the path alone: a disk that sleeps is not asked.
- (NSString *)disk {
    MGPlace *place = self.panel.place;
    if (place.found) return @"";
    NSArray<NSString *> *parts = place.path.pathComponents;
    if (place.space) return [place.space titleOf:[NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, MIN(parts.count, 1u))]]] ?: @"";
    return parts.count > 2 && [parts[1] isEqualToString:@"Volumes"] ? parts[2] : MGDisplayName(@"/");
}
- (NSString *)symbol {
    MGPlace *place = self.panel.place;
    if (place.found) return @"magnifyingglass";
    return place.space ? place.space.symbol : [place.path isEqualToString:NSHomeDirectory()] ? @"house" : [place.path hasPrefix:@"/Volumes/"] ? @"externaldrive" : @"internaldrive";
}

static NSString *Shortened(NSString *text, NSDictionary *look, CGFloat space) {
    if ([text sizeWithAttributes:look].width <= space) return text;
    for (NSUInteger keep = text.length; keep > 2; keep--) {
        NSUInteger front = NSMaxRange([text rangeOfComposedCharacterSequenceAtIndex:(keep + 1) / 2 - 1]), back = [text rangeOfComposedCharacterSequenceAtIndex:text.length - keep / 2].location;
        NSString *s = [NSString stringWithFormat:@"%@…%@", [text substringToIndex:front], [text substringFromIndex:back]];
        if ([s sizeWithAttributes:look].width <= space) return s;
    }
    return @"…";
}

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    NSRect box = NSInsetRect(self.bounds, 3.5, 0.5);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:box xRadius:12 yRadius:12];
    [theme.background set];
    [shape fill];
    if (_over || _aimed) { [MGFade(_aimed ? theme.accent : theme.text, 0.09) set]; [shape fill]; }
    [_aimed ? theme.accent : theme.border set];
    shape.lineWidth = _aimed ? 2 : 1;
    [shape stroke];

    CGFloat y = NSMaxY(box) - 12, middle = NSMidX(box);
    for (NSString *name in @[self.opensLeft ? @"chevron.left" : @"chevron.right", self.symbol]) {
        NSImage *image = [MGSymbol(name, nil) imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightMedium]
            configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:theme.accent]]];
        NSSize s = image.size;
        [image drawInRect:NSMakeRect(round(middle - s.width / 2), round(y - s.height), s.width, s.height)];
        y -= s.height + 14;
    }
    // From the top down.
    NSMutableDictionary *strong = [@{ NSFontAttributeName: [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSForegroundColorAttributeName: theme.text } mutableCopy];
    NSDictionary *quiet = @{ NSFontAttributeName: [NSFont systemFontOfSize:11], NSForegroundColorAttributeName: theme.dim };
    NSString *tabs = self.panel.tabCount > 1 ? [NSString stringWithFormat:L(@"Tabs: %ld"), (long)self.panel.tabCount] : @"", *disk = self.disk;
    if ([disk isEqualToString:self.title]) disk = @"";
    CGFloat space = y - 14, end = tabs.length ? [tabs sizeWithAttributes:quiet].width + 16 : 0, small = disk.length ? MIN([disk sizeWithAttributes:quiet].width, space / 3) + 12 : 0;
    if (space < 40) return;
    if (space - end - small < 60) { end = small = 0; tabs = disk = @""; }
    [NSGraphicsContext saveGraphicsState];
    NSAffineTransform *turn = [NSAffineTransform transform];
    [turn translateXBy:middle yBy:y];
    [turn rotateByDegrees:-90];
    [turn concat];
    __block CGFloat x = 0;
    void (^put)(NSString *, NSDictionary *, CGFloat) = ^(NSString *text, NSDictionary *look, CGFloat most) {
        NSString *s = Shortened(text, look, most);
        [s drawAtPoint:NSMakePoint(x, -round([s sizeWithAttributes:look].height / 2)) withAttributes:look];
    };
    NSString *title = self.title;
    CGFloat wide = MIN([title sizeWithAttributes:strong].width, space - end - small);
    put(title, strong, space - end - small);
    x = wide + 12;
    if (small) put(disk, quiet, small - 12);
    x = space - end + 16;
    if (end) put(tabs, quiet, end);
    [NSGraphicsContext restoreGraphicsState];
}

- (void)flash {
    CALayer *light = [CALayer layer];
    light.frame = NSInsetRect(self.bounds, 3, 0);
    light.cornerRadius = 12;
    light.backgroundColor = MGTheme.current.accent.CGColor;
    light.opacity = 0;
    [self.layer addSublayer:light];
    CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    fade.fromValue = @0.45;
    fade.toValue = @0;
    fade.duration = 0.9;
    [light addAnimation:fade forKey:nil];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [light removeFromSuperlayer]; });
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (void)mouseEntered:(NSEvent *)e { _over = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _over = NO; self.needsDisplay = YES; }
- (void)mouseDown:(NSEvent *)e { }
- (void)mouseUp:(NSEvent *)e { if (NSPointInRect([self convertPoint:e.locationInWindow fromView:nil], self.bounds)) self.pressed(); }
- (NSMenu *)menuForEvent:(NSEvent *)e {
    NSMenu *m = [NSMenu new];
    NSMenuItem *open = [m addItemWithTitle:L(@"Expand Panel") action:@selector(press:) keyEquivalent:@""];
    open.target = self;
    [m addItemWithTitle:L(@"Swap Panels") action:@selector(swapPanels:) keyEquivalent:@""];
    NSMenuItem *copy = [m addItemWithTitle:L(@"Copy Path") action:@selector(copyOwnPath:) keyEquivalent:@""];
    copy.target = self;
    return m;
}
- (void)press:(id)sender { self.pressed(); }
- (void)copyOwnPath:(id)sender { MGCopyText(self.panel.path); }

- (NSDragOperation)aim:(id<NSDraggingInfo>)info {
    NSDragOperation how = self.dropped(info, NO);
    if (_aimed != (how != NSDragOperationNone)) { _aimed = !_aimed; self.needsDisplay = YES; }
    return how;
}
- (NSDragOperation)draggingEntered:(id<NSDraggingInfo>)info { return [self aim:info]; }
- (NSDragOperation)draggingUpdated:(id<NSDraggingInfo>)info { return [self aim:info]; }
- (void)draggingExited:(id<NSDraggingInfo>)info { _aimed = NO; self.needsDisplay = YES; }
- (void)draggingEnded:(id<NSDraggingInfo>)info { _aimed = NO; self.needsDisplay = YES; }
- (BOOL)performDragOperation:(id<NSDraggingInfo>)info { return self.dropped(info, YES) != NSDragOperationNone; }
@end

#pragma mark -

@implementation MGPanelSplit
// The panels have frames of their own, so the gap between them needs no line.
- (NSColor *)dividerColor { return NSColor.clearColor; }

- (NSInteger)dividerAt:(NSPoint)p {
    NSArray<NSView *> *views = self.arrangedSubviews;
    NSInteger best = -1;
    CGFloat near = 8;
    for (NSUInteger i = 0; i + 1 < views.count; i++) {
        if (views[i + 1].hidden) continue;
        CGFloat away = fabs(p.x - (NSMaxX(views[i].frame) + self.dividerThickness / 2));
        if (away < near) { near = away; best = i; }
    }
    return best;
}

- (void)mouseDown:(NSEvent *)event {
    NSPoint p = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger divider = [self dividerAt:p];
    if (divider < 0 || !self.dragged) { [super mouseDown:event]; return; }
    if (event.clickCount == 2) { self.doubled(divider); return; }
    self.grabbed();
    CGFloat off = p.x - NSMaxX(self.arrangedSubviews[divider].frame);
    BOOL stop = NO;
    while (!stop) {
        NSEvent *e = [self.window nextEventMatchingMask:NSEventMaskLeftMouseDragged | NSEventMaskLeftMouseUp];
        if (e.type == NSEventTypeLeftMouseUp) break;
        self.dragged(divider, [self convertPoint:e.locationInWindow fromView:nil].x - off, &stop);
    }
}
@end

#pragma mark -

static NSString *const FoldKey = @"fold";
enum { LeastList = 320, LeastPreview = 225, LeastPanel = 300 };

@implementation MGMain (Fold)

- (MGPanel *)foldedPanel { return self.left.folded ? self.left : self.right.folded ? self.right : nil; }

/// The list keeps its width beside a preview, and the preview gets the rest.
- (NSLayoutConstraint *)listWidth { return objc_getAssociatedObject(self.split, "list"); }
- (void)setListWidth:(NSLayoutConstraint *)c {
    self.listWidth.active = NO;
    objc_setAssociatedObject(self.split, "list", c, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    c.active = YES;
}

- (void)keep:(NSDictionary *)more {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *all = [[d dictionaryForKey:FoldKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    [all addEntriesFromDictionary:more];
    [d setObject:all forKey:FoldKey];
}
- (NSDictionary *)kept { return [NSUserDefaults.standardUserDefaults dictionaryForKey:FoldKey]; }

/// Everything is in its new place at once; only what is seen slides there, which costs no layout on the way.
- (void)move:(MGBlock)change {
    NSArray<NSView *> *views = self.split.arrangedSubviews;
    [self.split.superview layoutSubtreeIfNeeded];
    NSArray<NSValue *> *before = [views valueForKeyPath:@"frame"];
    change();
    [self.split.superview layoutSubtreeIfNeeded];
    if (!MGMotion() || !self.window.visible) return;
    [views enumerateObjectsUsingBlock:^(NSView *v, NSUInteger i, BOOL *stop) {
        CGFloat away = before[i].rectValue.origin.x - v.frame.origin.x;
        if (v.hidden || fabs(away) < 1) return;
        CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"transform.translation.x"];
        slide.additive = YES;
        slide.fromValue = @(away);
        slide.toValue = @0;
        slide.duration = 0.15;
        slide.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
        [v.layer addAnimation:slide forKey:@"fold"];
    }];
}

- (NSArray<NSNumber *> *)widths {
    NSMutableArray *all = [NSMutableArray array];
    for (NSView *v in self.split.arrangedSubviews) [all addObject:@(v.hidden ? 0 : v.frame.size.width)];
    return all;
}

- (void)fold:(MGPanel *)panel dragged:(BOOL)dragged {
    if (self.foldedPanel || self.window.attachedSheet) return;
    MGPanel *rest = panel == self.left ? self.right : self.left;
    CGFloat all = self.split.bounds.size.width, list = rest.frame.size.width;
    NSArray *widths = self.widths;
    // Dragging has made it narrow on the way.
    if (dragged) {
        widths = self.kept[@"grabbed"];
        list = [widths[panel == self.left ? 1 : 0] doubleValue];
    }
    if (self.active == panel) { [rest focusList]; [self panelBecameActive:rest]; }
    [self keep:@{ @"side": panel == self.left ? @"left" : @"right", @"widths": widths, @"all": @(all), @"list": self.kept[@"chosen"] ?: @(list) }];
    ((NSSplitView *)self.split).autosaveName = nil;   // the strip is no width to remember
    [self move:^{ panel.folded = YES; [self share]; }];
    [self foldChanged];
    [self explain:panel undo:dragged];
}

- (void)share {
    MGPanel *folded = self.foldedPanel;
    if (!folded || self.preview.hidden) { self.listWidth = nil; return; }
    MGPanel *rest = folded == self.left ? self.right : self.left;
    CGFloat room = self.split.bounds.size.width - MGFoldedWidth - 2 * self.split.dividerThickness - LeastPreview;
    NSLayoutConstraint *c = [rest.widthAnchor constraintEqualToConstant:MAX(LeastList, MIN([self.kept[@"list"] doubleValue], room))];
    c.priority = 480;
    self.listWidth = c;
}
- (void)shareFolded { if (self.foldedPanel) [self share]; }

- (void)unfold {
    MGPanel *panel = self.foldedPanel;
    if (!panel) return;
    NSDictionary *kept = self.kept;
    NSArray<NSNumber *> *widths = kept[@"widths"];
    [self hideHint];
    [self move:^{
        self.listWidth = nil;
        panel.folded = NO;
        BOOL hidden = self.preview.hidden;
        self.split.autosaveName = @"panels";   // brings back what it has saved, a closed preview too
        self.preview.hidden = hidden;
        [self place:widths of:[kept[@"all"] doubleValue]];
    }];
    [self keep:@{ @"side": @"" }];
    [self foldChanged];
}

/// The same widths again, or the same parts of a window that has another size now.
- (void)place:(NSArray<NSNumber *> *)widths of:(CGFloat)all {
    NSSplitView *split = self.split;
    CGFloat now = split.bounds.size.width, t = split.dividerThickness;
    if (widths.count < 3 || all < 1) return;
    CGFloat preview = self.preview.hidden ? 0 : widths[2].doubleValue >= LeastPreview ? widths[2].doubleValue : 300;
    CGFloat both = now - (preview ? preview + 2 * t : t), before = widths[0].doubleValue + widths[1].doubleValue;
    if (before < 1) return;
    CGFloat left = MAX(LeastPanel, MIN(both - LeastPanel, both * widths[0].doubleValue / before));
    if (preview) [split setPosition:now - preview - t ofDividerAtIndex:1];
    [split setPosition:round(left) ofDividerAtIndex:0];
}

- (void)foldChanged {
    self.left.canFold = self.right.canFold = !self.foldedPanel;
    [self nameFoldedTarget];
    [self recolorToolbar];
}

- (void)foldAsBefore {
    NSString *side = self.kept[@"side"];
    MGPanel *panel = [side isEqualToString:@"left"] ? self.left : [side isEqualToString:@"right"] ? self.right : nil;
    if (panel && panel != self.active) {
        [self.window layoutIfNeeded];
        self.split.autosaveName = nil;
        panel.folded = YES;
        [self share];
    } else if (panel) [self keep:@{ @"side": @"" }];
    [self foldChanged];
}

- (void)toggleFold:(id)sender {
    if (self.foldedPanel) [self unfold]; else [self fold:self.other dragged:NO];
}

#pragma mark The lines

- (void)connectSplit {
    __weak MGMain *me = self;
    MGPanelSplit *split = (MGPanelSplit *)self.split;
    split.doubled = ^(NSInteger divider) {
        MGMain *s = me;
        if (divider || s.foldedPanel) return;
        CGFloat all = s.split.bounds.size.width - (s.preview.hidden ? 0 : s.preview.frame.size.width + s.split.dividerThickness);
        [s.split setPosition:round((all - s.split.dividerThickness) / 2) ofDividerAtIndex:0];
    };
    split.grabbed = ^{ MGMain *s = me; if (!s.foldedPanel) [s keep:@{ @"grabbed": s.widths }]; };
    split.dragged = ^(NSInteger divider, CGFloat x, BOOL *stop) { [me drag:divider to:x stop:stop]; };
}

- (void)drag:(NSInteger)divider to:(CGFloat)x stop:(BOOL *)stop {
    enum { Gone = 160, Pulled = 60 };
    NSSplitView *split = self.split;
    CGFloat t = split.dividerThickness, all = split.bounds.size.width, end = self.preview.hidden ? all : NSMinX(self.preview.frame) - t;
    MGPanel *folded = self.foldedPanel;
    if (divider == 1 && all - x < LeastPreview / 2) { [self togglePreview:nil]; *stop = YES; return; }
    if (!folded) {
        if (divider == 0) {
            MGPanel *narrow = x < Gone ? self.left : end - x < Gone ? self.right : nil;
            if (narrow) { [self fold:narrow dragged:YES]; *stop = YES; return; }
        }
        [split setPosition:x ofDividerAtIndex:divider];
        return;
    }
    // The edge of the strip on the side of the list opens it.
    if (divider == 0) {
        CGFloat edge = folded == self.left ? NSMaxX(self.left.frame) : NSMinX(self.right.frame);
        if (fabs(x - edge) > Pulled && (x > edge) == (folded == self.left)) { [self unfold]; *stop = YES; }
        return;
    }
    CGFloat list = MAX(LeastList, folded == self.left ? x - NSMinX(self.right.frame) : x - MGFoldedWidth - t);
    list = MIN(list, all - MGFoldedWidth - 2 * t - LeastPreview);
    self.listWidth.constant = list;
    [self keep:@{ @"list": @(list), @"chosen": @(list) }];
}

#pragma mark Telling

- (NSPopover *)hint { return objc_getAssociatedObject(self, "foldHint"); }
- (void)hideHint {
    [[self hint] close];
    objc_setAssociatedObject(self, "foldHint", nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

/// The first times, and whenever it may have been an accident.
- (void)explain:(MGPanel *)panel undo:(BOOL)undo {
    NSInteger seen = [self.kept[@"seen"] integerValue];
    [self hideHint];
    if (seen >= 3 && !undo) return;
    [self keep:@{ @"seen": @(seen + 1) }];
    NSTextField *text = MGNote([NSString stringWithFormat:L(@"The panel “%@” is folded into this strip. Click the strip or press ⇧F9 to bring it back."), panel.place.title]);
    text.textColor = MGTheme.current.text;
    text.preferredMaxLayoutWidth = 240;
    [text.widthAnchor constraintEqualToConstant:240].active = YES;
    __weak MGMain *me = self;
    NSStackView *all = [NSStackView stackViewWithViews:undo ? @[text, [MGButton title:L(@"Undo") run:^{ [me unfold]; }]] : @[text]];
    all.orientation = NSUserInterfaceLayoutOrientationVertical;
    all.alignment = NSLayoutAttributeLeading;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *room = [NSView new];
    [room addSubview:all];
    [NSLayoutConstraint activateConstraints:@[[all.leadingAnchor constraintEqualToAnchor:room.leadingAnchor constant:14], [all.trailingAnchor constraintEqualToAnchor:room.trailingAnchor constant:-14],
        [all.topAnchor constraintEqualToAnchor:room.topAnchor constant:12], [all.bottomAnchor constraintEqualToAnchor:room.bottomAnchor constant:-12]]];
    NSPopover *hint = [NSPopover new];
    hint.contentViewController = [NSViewController new];
    hint.contentViewController.view = room;
    hint.behavior = NSPopoverBehaviorApplicationDefined;   // it takes neither the keyboard nor a click away
    hint.animates = MGMotion();
    objc_setAssociatedObject(self, "foldHint", hint, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    [hint showRelativeToRect:NSMakeRect(0, panel.bounds.size.height - 90, MGFoldedWidth, 40) ofView:panel preferredEdge:panel == self.left ? NSRectEdgeMaxX : NSRectEdgeMinX];
    __weak NSPopover *shown = hint;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [shown close]; });
}

- (void)nameFoldedTarget {
    MGPanel *folded = self.foldedPanel;
    NSString *name = folded && !folded.place.found ? folded.place.title : nil;
    if (name.length > 18) name = [NSString stringWithFormat:@"%@…%@", [name substringToIndex:NSMaxRange([name rangeOfComposedCharacterSequenceAtIndex:8])], [name substringFromIndex:[name rangeOfComposedCharacterSequenceAtIndex:name.length - 8].location]];
    [self.keyRow add:name ? [@" → " stringByAppendingString:name] : nil to:@[@3, @4]];
}
@end
