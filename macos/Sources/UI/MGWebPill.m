#import "MGWebPill.h"
#import "MGGitViews.h"
#import "MGLocalization.h"

enum { Height = 24, Edge = 7, Gap = 6, SwitchWidth = 26, SwitchHeight = 14, IconWidth = 14 };

/// Draws nothing itself: the pill is one picture.
@interface MGWebSpot : MGHoverButton
@end
@implementation MGWebSpot
- (void)drawRect:(NSRect)dirty { }
- (void)mouseEntered:(NSEvent *)e { [super mouseEntered:e]; self.superview.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { [super mouseExited:e]; self.superview.needsDisplay = YES; }
@end

/// A word or a number in the pill. The higher `rank`, the earlier it goes when there is no room.
@interface MGWebWord : NSObject { @public NSString *text, *symbol; NSColor *color; NSFontWeight weight; int rank; CGFloat width; BOOL shown; }
@end
@implementation MGWebWord
@end

@implementation MGWebPill {
    MGWebSpot *_body, *_switch;
    NSArray<MGWebWord *> *_words;
    BOOL _on, _loud;
    NSString *_tip;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    __weak MGWebPill *me = self;
    _body = [MGWebSpot title:@"" run:^{ if (me.pressed) me.pressed(); }];
    _switch = [MGWebSpot title:@"" run:^{ MGWebPill *s = me; if (s.switched) s.switched(!s->_on); }];
    for (MGWebSpot *b in @[_body, _switch]) { b.bordered = NO; b.refusesFirstResponder = YES; [self addSubview:b]; }
    _switch.accessibilityRole = NSAccessibilityCheckBoxRole;
    _switch.accessibilitySubrole = NSAccessibilitySwitchSubrole;
    self.hidden = YES;
    return self;
}
- (void)mouseDown:(NSEvent *)e { }   // the window does not move

+ (NSString *)agoOf:(NSDate *)when {
    NSTimeInterval past = -when.timeIntervalSinceNow;
    if (past < 60) return L(@"just now");
    if (past < 3600) return [NSString stringWithFormat:L(@"%@ min ago"), @((int)(past / 60)).stringValue];
    return MGGitWhen((time_t)when.timeIntervalSince1970);
}

+ (NSString *)reasonOf:(MGWebKeeper *)k {
    NSString *many = [NSString stringWithFormat:L(@"Changes that wait to be sent: %@"), MGFormatCount(k.waiting)];
    switch (k.pause) {
        case MGWebGoes: return nil;
        case MGWebPauseSince: return many;
        case MGWebPauseMany: return [NSString stringWithFormat:L(@"Files changed at the same time: %@"), MGFormatCount(k.waiting)];
        case MGWebPauseBranch: return [NSString stringWithFormat:@"%@ %@", [NSString stringWithFormat:L(@"The Git branch has changed: %@ → %@."), k.before, k.now], many];
        case MGWebPauseJoining: return L(@"Git has not finished joining");
        case MGWebPauseStash: return many;
        case MGWebPauseFolder: return [NSString stringWithFormat:@"%@. %@", L(@"The folder of the website is not there"), L(@"Is its disk connected? Nothing is deleted on the server.")];
        case MGWebPauseSignIn: return k.now.length ? [NSString stringWithFormat:@"%@ %@", L(@"Sign in to go on sending."), k.now] : L(@"Sign in to go on sending.");
        case MGWebPauseLeft: return L(@"The server was disconnected.");
        case MGWebPauseDirect: return L(@"This server cannot replace a file in one step. The program can write into the file itself: if the connection breaks, half of it stays there until the next attempt. The earlier version stays on this computer.");
    }
    return nil;
}

- (void)setOpen:(BOOL)open { _open = open; _body.toolTip = open ? nil : _tip; }

- (void)show:(MGWebKeeper *)k {
    self.hidden = !k;
    if (!k) return;
    MGTheme *theme = MGTheme.current;
    NSMutableArray<MGWebWord *> *words = [NSMutableArray array];
    MGWebWord *(^add)(NSString *, NSColor *, NSFontWeight, int) = ^(NSString *text, NSColor *color, NSFontWeight weight, int rank) {
        MGWebWord *w = [MGWebWord new];
        w->text = text; w->color = color; w->weight = weight; w->rank = rank;
        [words addObject:w];
        return w;
    };
    _on = k.atOnce;
    NSUInteger up = k.up, down = k.down, odd = k.odd + k.held.count;
    NSColor *warn = [theme ink:theme.warn], *bad = [theme ink:theme.bad];
    NSMutableArray *lines = [NSMutableArray arrayWithObject:k.web.name ?: @""];
    if (k.problem) { add(L(@"No connection"), bad, NSFontWeightSemibold, 3); [lines addObject:[NSString stringWithFormat:@"%@. %@", L(@"No connection"), L(@"The program tries again by itself.")]]; }
    else if (k.pause) { add(nil, warn, 0, 0)->symbol = @"pause.fill"; add(L(@"Paused"), warn, NSFontWeightSemibold, 3); [lines addObject:[MGWebPill reasonOf:k]]; }
    else {
        add(L(@"At once"), theme.text, NSFontWeightSemibold, 3);
        if (k.compared && !up && !down && !odd) add(L(@"all sent"), theme.dim, NSFontWeightRegular, 4);
        [lines addObject:_on ? L(@"Changes are sent at once.") : L(@"Changes wait until you send them.")];
    }
    if (up) { add([@"↑" stringByAppendingString:MGFormatCount(up)], theme.text, NSFontWeightSemibold, 1); [lines addObject:[NSString stringWithFormat:L(@"To send: %@"), MGFormatCount(up)]]; }
    if (down) { add([@"↓" stringByAppendingString:MGFormatCount(down)], theme.text, NSFontWeightSemibold, 2); [lines addObject:[NSString stringWithFormat:L(@"Newer on the server: %@"), MGFormatCount(down)]]; }
    if (odd) { add([@"!" stringByAppendingString:MGFormatCount(odd)], warn, NSFontWeightBold, 0); [lines addObject:[NSString stringWithFormat:L(@"Need your decision: %@"), MGFormatCount(odd)]]; }
    if (!k.compared) [lines addObject:L(@"The server was not checked")];
    _words = words;
    _loud = up || down || odd || k.pause || k.problem;
    _tip = [lines componentsJoinedByString:@"\n"];
    _body.toolTip = _open ? nil : _tip;
    _body.accessibilityLabel = [NSString stringWithFormat:@"%@: %@", L(@"Website"), [lines componentsJoinedByString:@", "]];
    _switch.toolTip = _switch.accessibilityLabel = L(@"Send Changes at Once");
    _switch.accessibilityValue = @(_on);
    self.superview.needsLayout = YES;
    self.needsDisplay = YES;
}

static NSDictionary *Letters(NSFontWeight weight, NSColor *color) {
    return @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:weight], NSForegroundColorAttributeName: color };
}
static CGFloat Width(NSString *text, NSFontWeight weight) { return ceil([text sizeWithAttributes:Letters(weight, NSColor.blackColor)].width) + 1; }

- (CGFloat)leadWidth { return _lead ? Width(_lead, NSFontWeightSemibold) + 2 * Gap + 1 : 0; }

- (CGFloat)fit:(CGFloat)space {
    CGFloat used = 2 * Edge + self.leadWidth + SwitchWidth;
    for (int rank = 0; rank <= 4; rank++) for (MGWebWord *w in _words) {
        if (w->rank != rank) continue;
        w->width = w->symbol ? IconWidth : Width(w->text, w->weight);
        w->shown = !rank || used + Gap + w->width <= space;
        if (w->shown) used += Gap + w->width;
    }
    self.needsDisplay = YES;
    return used;
}
- (void)layout {
    [super layout];
    _body.frame = self.bounds;
    _switch.frame = NSMakeRect(self.leadWidth, 0, Edge + SwitchWidth + Gap / 2, self.bounds.size.height);
}
- (void)setFrameSize:(NSSize)size { [super setFrameSize:size]; self.needsLayout = YES; }

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    NSRect all = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:all xRadius:all.size.height / 2 yRadius:all.size.height / 2];
    BOOL strong = _loud || _on;
    NSColor *tone = strong ? theme.accent : theme.text;
    [[tone colorWithAlphaComponent:(strong ? 0.1 : 0.05) + (_body.highlighted ? 0.16 : _body.pointedAt ? 0.08 : 0)] set];
    [shape fill];
    [[tone colorWithAlphaComponent:strong ? 0.55 : 0.22] set];
    [shape stroke];
    CGFloat x = Edge, height = self.bounds.size.height;
    void (^write)(NSString *, CGFloat, CGFloat, NSFontWeight, NSColor *) = ^(NSString *text, CGFloat at, CGFloat width, NSFontWeight weight, NSColor *color) {
        NSDictionary *letters = Letters(weight, color);
        CGFloat high = ceil([text sizeWithAttributes:letters].height);
        [text drawInRect:NSMakeRect(at, floor((height - high) / 2), width, high) withAttributes:letters];
    };
    if (_lead) {
        CGFloat wide = Width(_lead, NSFontWeightSemibold);
        write(_lead, x, wide, NSFontWeightSemibold, theme.text);
        [[tone colorWithAlphaComponent:0.35] set];
        NSRectFillUsingOperation(NSMakeRect(x + wide + Gap, 6, 1, height - 12), NSCompositingOperationSourceOver);
        x += self.leadWidth;
    }
    // The state is told by the place of the knob, too, and not by the colour alone.
    NSRect way = NSMakeRect(x, floor((height - SwitchHeight) / 2), SwitchWidth, SwitchHeight);
    [_on ? theme.good : [theme.text colorWithAlphaComponent:_switch.pointedAt ? 0.45 : 0.35] set];
    [[NSBezierPath bezierPathWithRoundedRect:way xRadius:SwitchHeight / 2 yRadius:SwitchHeight / 2] fill];
    [NSColor.whiteColor set];
    CGFloat knob = SwitchHeight - 4;
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(_on ? NSMaxX(way) - knob - 2 : x + 2, way.origin.y + 2, knob, knob)] fill];
    x += SwitchWidth;
    for (MGWebWord *w in _words) if (w->shown) {
        x += Gap;
        if (w->symbol) MGGitSymbol(w->symbol, NSMakeRect(x, 0, IconWidth, height), 10, w->color); else write(w->text, x, w->width, w->weight, w->color);
        x += w->width;
    }
}
@end
