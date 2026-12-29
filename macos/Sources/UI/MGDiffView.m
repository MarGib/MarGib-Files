#import "MGDiffView.h"
#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGSyntax.h"
#import "MGVisuals.h"

enum { MostSigns = 2000, Margin = 10, TabWidth = 4, Around = 3, LeastFold = 2, MostHits = 10000, BoxRoom = 26, BoxSide = 14 };
static const uint32_t None = UINT32_MAX;

/// A row of the view. Below each other only `left` is used; `count` lines from `left` on are folded.
typedef struct { uint32_t left, right, count; } Row;
typedef struct { uint32_t line; NSRange range; } Hit;

/// A box for those who hear the window.
@interface MGDiffBox : NSAccessibilityElement
@property (copy) MGBlock run;
@end
@implementation MGDiffBox
- (BOOL)accessibilityPerformPress { self.run(); return YES; }
@end

@interface MGDiffLines : NSView
@property (weak) MGDiffView *view;
@end

@implementation MGDiffLines {
    @package
    MGDiff *_diff;
    MGSyntax *_syntax;
    uint32_t *_states;          // of the syntax before each line
    NSMutableData *_rows, *_hits;
    NSMutableIndexSet *_open;   // first lines of the folds that were opened
    NSMutableArray<NSNumber *> *_places;   // the first row of each change
    NSMutableDictionary<NSNumber *, id> *_words;
    NSFont *_font, *_bold;
    CGFloat _advance, _height, _numbers, _longest;
    BOOL _two, _right;          // `_right`: the side of the selection
    NSInteger _place, _hit;
    NSUInteger _anchor, _end;   // selected rows; NSNotFound for none
    NSArray<NSNumber *> *_boxes;
    NSIndexSet *_ticked;
    NSUInteger _box;            // the one for the keyboard
}

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return _diff.lines.count > 0; }
/// The numbers stay where they are, so a part that was drawn before cannot be moved.
+ (BOOL)isCompatibleWithResponsiveScrolling { return NO; }
- (void)dealloc { free(_states); }

/// What is drawn of a line. The end of a line of Windows is not shown.
static NSString *Shown(NSString *text) {
    if ([text hasSuffix:@"\r"]) text = [text substringToIndex:text.length - 1];
    if (text.length > MostSigns) text = [[text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:MostSigns].location] stringByAppendingString:@"…"];
    return text;
}

- (void)show:(MGDiff *)diff file:(NSString *)name {
    _diff = diff;
    _open = [NSMutableIndexSet indexSet];
    _words = [NSMutableDictionary dictionary];
    _hits = nil;
    _hit = -1;
    _boxes = nil;
    _font = [NSFont monospacedSystemFontOfSize:MGTheme.font.pointSize - 1 weight:NSFontWeightRegular];
    _bold = [NSFont monospacedSystemFontOfSize:_font.pointSize weight:NSFontWeightBold];
    _advance = [@"0" sizeWithAttributes:@{ NSFontAttributeName: _font }].width;
    _height = ceil((_font.ascender - _font.descender) * 1.35);
    _syntax = [MGSyntax forFile:name.lastPathComponent firstLine:diff.lines.firstObject.text];
    NSUInteger n = diff.lines.count, last = 1, longest = 0;
    free(_states);
    _states = calloc(n + 1, sizeof *_states);
    // Before and after are two texts, and each goes on with its own state.
    uint32_t before = 0, after = 0;
    for (NSUInteger i = 0; i < n; i++) {
        MGDiffLine *line = diff.lines[i];
        last = MAX(last, MAX(line.old, line.new));
        NSUInteger length = MIN(line.text.length, MostSigns);
        if (length + TabWidth * 8 > longest) longest = MAX(longest, [self widthOf:line.text]);
        if (line.kind == MGLineGap) { before = after = 0; continue; }
        _states[i] = line.kind == MGLineRemoved ? before : after;
        if (!_syntax) continue;
        unichar signs[MostSigns];
        [line.text getCharacters:signs range:NSMakeRange(0, length)];
        uint32_t next = [_syntax scan:signs length:length state:_states[i] pieces:NULL];
        if (line.kind != MGLineAdded) before = line.kind == MGLineSame && before != after ? [_syntax scan:signs length:length state:before pieces:NULL] : next;
        if (line.kind != MGLineRemoved) after = next;
    }
    _numbers = MAX(3, (int)log10(last) + 1) * _advance + Margin;
    _longest = longest * _advance + 2 * Margin;
    [self arrange];
}

/// Which rows there are. The present place stays the same one.
- (void)arrange {
    NSArray<MGDiffLine *> *lines = _diff.lines;
    NSUInteger n = lines.count;
    NSMutableData *rows = [NSMutableData dataWithCapacity:MIN(n, 5000u) * sizeof(Row)];
    void (^add)(NSUInteger, NSUInteger, NSUInteger) = ^(NSUInteger left, NSUInteger right, NSUInteger count) {
        Row row = { (uint32_t)left, (uint32_t)right, (uint32_t)count };
        [rows appendBytes:&row length:sizeof row];
    };
    _places = [NSMutableArray array];
    for (NSUInteger i = 0; i < n;) {
        MGLineKind kind = lines[i].kind;
        if (kind == MGLineGap) { add(i, i, 0); i++; continue; }
        NSUInteger to = i;
        if (kind == MGLineSame) {
            while (to < n && lines[to].kind == MGLineSame) to++;
            NSUInteger from = i + (i ? Around : 0), until = to < n ? to - MIN(to, (NSUInteger)Around) : to;
            BOOL fold = until >= from + LeastFold && until > from && !(i == 0 && to == n) && ![_open containsIndex:from];
            for (NSUInteger k = i; k < to; k++) {
                if (fold && k == from) { add(from, from, until - from); k = until; if (k >= to) break; }
                add(k, k, 0);
            }
            i = to;
            continue;
        }
        [_places addObject:@(rows.length / sizeof(Row))];
        NSUInteger middle = i;
        while (middle < n && lines[middle].kind == MGLineRemoved) middle++;
        to = middle;
        while (to < n && lines[to].kind == MGLineAdded) to++;
        if (_two) for (NSUInteger k = 0; k < MAX(middle - i, to - middle); k++) add(i + k < middle ? i + k : None, middle + k < to ? middle + k : None, 0);
        else for (NSUInteger k = i; k < to; k++) add(k, None, 0);
        i = to;
    }
    _rows = rows;
    _anchor = _end = NSNotFound;
    if (_place >= (NSInteger)_places.count) _place = -1;
    self.needsDisplay = YES;
}
- (NSUInteger)count { return _rows.length / sizeof(Row); }
- (Row)row:(NSUInteger)i { return ((const Row *)_rows.bytes)[i]; }

/// In columns.
- (NSUInteger)widthOf:(NSString *)text {
    NSUInteger tabs = 0, n = MIN(text.length, MostSigns);
    BOOL plain = YES;
    for (NSUInteger i = 0; i < n; i++) { unichar c = [text characterAtIndex:i]; tabs += c == '\t'; plain &= c < 0x300; }
    return plain ? n + tabs * TabWidth : (NSUInteger)ceil([Shown(text) sizeWithAttributes:@{ NSFontAttributeName: _font }].width / _advance) + tabs * TabWidth;
}
- (CGFloat)wholeHeight { return self.count * _height + 2 * Margin; }
- (CGFloat)gutter { return self.boxRoom + (_two ? 1 : 2) * _numbers + 3 * _advance + Margin; }
- (CGFloat)boxRoom { return _boxes && !_two ? BoxRoom : 0; }
/// How wide this has to be for all of the longest line to be reached.
- (CGFloat)widthIn:(CGFloat)room { return room + MAX(0, _longest + self.gutter - (_two ? floor(room / 2) : room)); }

- (NSRange)selection { return _anchor == NSNotFound ? NSMakeRange(0, 0) : NSMakeRange(MIN(_anchor, _end), MAX(_anchor, _end) - MIN(_anchor, _end) + 1); }

#pragma mark Drawing

/// Which signs of a changed line are other ones.
- (NSIndexSet *)wordsOf:(NSUInteger)line {
    id known = _words[@(line)];
    if (!known) {
        NSUInteger other = [_diff partnerOf:line];
        NSIndexSet *gone, *new;
        BOOL removed = _diff.lines[line].kind == MGLineRemoved;
        if (other != NSNotFound) {
            NSUInteger a = removed ? line : other, b = removed ? other : line;
            BOOL alike = [MGDiff words:_diff.lines[a].text to:_diff.lines[b].text removed:&gone added:&new];
            _words[@(a)] = alike ? gone : NSNull.null;
            _words[@(b)] = alike ? new : NSNull.null;
        } else _words[@(line)] = NSNull.null;
        known = _words[@(line)];
    }
    return known == NSNull.null ? nil : known;
}

- (NSRange)hitsOf:(NSUInteger)line {
    const Hit *hits = _hits.bytes;
    NSUInteger n = _hits.length / sizeof(Hit), from = 0, to = n;
    while (from < to) { NSUInteger middle = (from + to) / 2; if (hits[middle].line < line) from = middle + 1; else to = middle; }
    while (to < n && hits[to].line == line) to++;
    return NSMakeRange(from, to - from);
}

- (void)drawLine:(NSUInteger)index in:(NSRect)frame shift:(CGFloat)shift right:(BOOL)right {
    MGTheme *theme = MGTheme.current;
    static NSMutableParagraphStyle *toRight;
    if (!toRight) { toRight = [NSMutableParagraphStyle new]; toRight.alignment = NSTextAlignmentRight; }
    if (index == None) { [theme.stripe set]; NSRectFillUsingOperation(frame, NSCompositingOperationSourceOver); return; }
    MGDiffLine *line = _diff.lines[index];
    NSColor *tone = line.kind == MGLineAdded ? theme.good : line.kind == MGLineRemoved ? theme.bad : nil;
    if (tone) { [[theme mix:tone part:0.1] set]; NSRectFill(frame); }
    CGFloat y = frame.origin.y + floor((_height - (_font.ascender - _font.descender)) / 2), x = frame.origin.x;
    NSColor *dim = tone ? theme.dimOnColor : theme.dim;
    NSDictionary *quiet = @{ NSFontAttributeName: _font, NSForegroundColorAttributeName: dim, NSParagraphStyleAttributeName: toRight };
    if (self.boxRoom) {
        NSUInteger box = [_boxes indexOfObject:@(index)];
        if (box != NSNotFound) {
            NSRect r = NSMakeRect(x + 8, frame.origin.y + floor((_height - BoxSide) / 2), BoxSide, BoxSide);
            MGGitTick(r, [_ticked containsIndex:box], nil);
            if (box == _box && self.window.firstResponder == self) {
                NSBezierPath *ring = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, -2, -2) xRadius:5.5 yRadius:5.5];
                ring.lineWidth = 2;
                [[theme.accent colorWithAlphaComponent:0.7] set];
                [ring stroke];
            }
        }
        x += BoxRoom;
    }
    if (!_two || !right) { if (line.old) [@(line.old).stringValue drawInRect:NSMakeRect(x, y, _numbers, _height) withAttributes:quiet]; x += _numbers; }
    if (!_two || right) { if (line.new) [@(line.new).stringValue drawInRect:NSMakeRect(x, y, _numbers, _height) withAttributes:quiet]; x += _numbers; }
    if (tone) [line.kind == MGLineAdded ? @"+" : @"−" drawAtPoint:NSMakePoint(x + _advance, y) withAttributes:@{ NSFontAttributeName: _bold, NSForegroundColorAttributeName: [theme ink:tone] }];

    NSString *shown = Shown(line.text);
    if (!shown.length) return;
    NSMutableParagraphStyle *plain = [NSMutableParagraphStyle new];
    plain.tabStops = @[];
    plain.defaultTabInterval = TabWidth * _advance;
    plain.lineBreakMode = NSLineBreakByClipping;
    NSMutableAttributedString *letters = [[NSMutableAttributedString alloc] initWithString:shown attributes:@{ NSFontAttributeName: _font, NSForegroundColorAttributeName: theme.text, NSParagraphStyleAttributeName: plain }];
    if (_syntax) {
        MGPieces pieces = { 0 };
        unichar signs[MostSigns + 8];
        NSUInteger length = MIN(shown.length, (NSUInteger)MostSigns);
        [shown getCharacters:signs range:NSMakeRange(0, length)];
        [_syntax scan:signs length:length state:_states[index] pieces:&pieces];
        for (NSUInteger p = 0; p < pieces.count; p++) {
            MGPiece piece = pieces.list[p];
            if (piece.role && piece.start + piece.length <= shown.length) [letters addAttribute:NSForegroundColorAttributeName value:piece.role == MGRoleComment ? dim : [theme colorForRole:piece.role] range:NSMakeRange(piece.start, piece.length)];
        }
        free(pieces.list);
    }
    NSRange (^inside)(NSRange) = ^(NSRange r) { return NSIntersectionRange(r, NSMakeRange(0, shown.length)); };
    if (tone) [[self wordsOf:index] enumerateRangesUsingBlock:^(NSRange r, BOOL *stop) {
        [letters addAttributes:@{ NSBackgroundColorAttributeName: [theme mark:tone part:0.28], NSForegroundColorAttributeName: theme.text } range:inside(r)];
    }];
    NSRange hits = [self hitsOf:index];
    for (NSUInteger h = hits.location; h < NSMaxRange(hits); h++)
        [letters addAttributes:@{ NSBackgroundColorAttributeName: [theme mark:theme.warn part:0.35], NSForegroundColorAttributeName: theme.text } range:inside(((const Hit *)_hits.bytes)[h].range)];
    CGFloat from = frame.origin.x + self.gutter;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(from, frame.origin.y, NSMaxX(frame) - from, _height));
    [letters drawAtPoint:NSMakePoint(from - shift, y)];
    if (_hit >= 0 && NSLocationInRange(_hit, hits)) {
        NSRange r = inside(((const Hit *)_hits.bytes)[_hit].range);
        CGFloat a = [letters attributedSubstringFromRange:NSMakeRange(0, r.location)].size.width, b = [letters attributedSubstringFromRange:NSMakeRange(0, NSMaxRange(r))].size.width;
        NSBezierPath *around = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(from - shift + a - 1, frame.origin.y + 1, b - a + 2, _height - 2) xRadius:3 yRadius:3];
        around.lineWidth = 2;
        [theme.accent set];
        [around stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
}

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    [theme.background set];
    NSRectFill(dirty);
    NSUInteger n = self.count;
    if (!n) return;
    NSRect seen = self.visibleRect;
    CGFloat shift = seen.origin.x, room = self.enclosingScrollView.contentSize.width, half = floor(room / 2);
    NSUInteger from = MAX(0, floor((NSMinY(dirty) - Margin) / _height)), to = MIN(n, (NSUInteger)MAX(0, ceil((NSMaxY(dirty) - Margin) / _height)));
    NSRange selection = self.selection;
    for (NSUInteger i = from; i < to; i++) {
        Row row = [self row:i];
        NSRect all = NSMakeRect(shift, Margin + i * _height, room, _height);
        if (row.count || _diff.lines[row.left == None ? row.right : row.left].kind == MGLineGap) {
            [theme.stripe set];
            NSRectFillUsingOperation(all, NSCompositingOperationSourceOver);
            NSUInteger next = row.left + 1 < _diff.lines.count ? MAX(_diff.lines[row.left + 1].old, _diff.lines[row.left + 1].new) : 0;
            NSString *text = row.count ? [NSString stringWithFormat:L(@"Show equal lines: %lu"), (unsigned long)row.count] : [NSString stringWithFormat:L(@"further on: line %lu"), (unsigned long)next];
            NSDictionary *look = @{ NSFontAttributeName: [NSFont systemFontOfSize:_font.pointSize], NSForegroundColorAttributeName: theme.dim };
            CGFloat height = [text sizeWithAttributes:look].height;
            [text drawAtPoint:NSMakePoint(shift + self.gutter, NSMidY(all) - ceil(height / 2)) withAttributes:look];
        } else if (_two) {
            [self drawLine:row.left in:NSMakeRect(shift, all.origin.y, half, _height) shift:shift right:NO];
            [self drawLine:row.right in:NSMakeRect(shift + half, all.origin.y, room - half, _height) shift:shift right:YES];
            [theme.border set];
            NSRectFillUsingOperation(NSMakeRect(shift + half, all.origin.y, 1, _height), NSCompositingOperationSourceOver);
        } else [self drawLine:row.left in:all shift:shift right:NO];
        if (NSLocationInRange(i, selection)) {
            [[theme.accent colorWithAlphaComponent:0.18] set];
            NSRectFillUsingOperation(!_two ? all : NSMakeRect(shift + (_right ? half : 0), all.origin.y, _right ? room - half : half, _height), NSCompositingOperationSourceOver);
        }
    }
    // A bar at the difference that the counter speaks of.
    if (_place >= 0 && self.view.places > 1) {
        NSUInteger first = _places[_place].unsignedIntegerValue, last = first;
        while (last < n && ![self isSame:last]) last++;
        [theme.accent set];
        NSRectFill(NSMakeRect(shift, Margin + first * _height, 3, (last - first) * _height));
    }
}
- (BOOL)isSame:(NSUInteger)i {
    Row row = [self row:i];
    MGLineKind kind = _diff.lines[row.left == None ? row.right : row.left].kind;
    return kind == MGLineSame || kind == MGLineGap;
}

#pragma mark Moving

- (void)show:(NSUInteger)row middle:(BOOL)middle {
    NSClipView *clip = self.enclosingScrollView.contentView;
    CGFloat seen = clip.bounds.size.height, y = Margin + row * _height, top = clip.bounds.origin.y;
    if (!middle && y >= top + _height && y + 2 * _height <= top + seen) return;
    [clip scrollToPoint:NSMakePoint(clip.bounds.origin.x, MAX(0, MIN(y - floor(seen / 4), self.frame.size.height - seen)))];
    [self.enclosingScrollView reflectScrolledClipView:clip];
}

- (void)open:(NSUInteger)row {
    [_open addIndex:[self row:row].left];
    [self arrange];
    [self.view tile];
}

/// Makes a line visible that may be folded.
- (void)showLine:(NSUInteger)line {
    for (int turn = 0; turn < 2; turn++) for (NSUInteger i = 0; i < self.count; i++) {
        Row row = [self row:i];
        if (row.count && line >= row.left && line < row.left + row.count) { [self open:i]; break; }
        if (!row.count && (row.left == line || row.right == line)) { [self show:i middle:NO]; return; }
    }
}

- (NSUInteger)rowAt:(NSEvent *)event {
    CGFloat y = [self convertPoint:event.locationInWindow fromView:nil].y - Margin;
    return MIN(self.count - 1, (NSUInteger)MAX(0, floor(y / _height)));
}
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    if (!self.count) return;
    NSUInteger row = [self rowAt:event];
    if ([self row:row].count) { [self open:row]; return; }
    if (self.boxRoom && [self convertPoint:event.locationInWindow fromView:nil].x - self.visibleRect.origin.x < BoxRoom) {
        NSUInteger box = [_boxes indexOfObject:@([self row:row].left)];
        if (box != NSNotFound) [self press:box];
        return;
    }
    _end = row;
    if (!(event.modifierFlags & NSEventModifierFlagShift) || _anchor == NSNotFound) {
        _anchor = row;
        _right = _two && [self convertPoint:event.locationInWindow fromView:nil].x - self.visibleRect.origin.x > self.visibleRect.size.width / 2;
    }
    self.needsDisplay = YES;
}
- (void)mouseDragged:(NSEvent *)event {
    if (_anchor == NSNotFound) return;
    [self autoscroll:event];
    _end = [self rowAt:event];
    self.needsDisplay = YES;
}
- (void)selectAll:(id)sender { if (self.count) { _anchor = 0; _end = self.count - 1; self.needsDisplay = YES; } }
- (NSString *)selectedText {
    NSMutableArray *lines = [NSMutableArray array];
    NSRange selection = self.selection;
    for (NSUInteger i = selection.location; i < NSMaxRange(selection); i++) {
        Row row = [self row:i];
        uint32_t line = _two && _right ? row.right : row.left;
        if (line == None || _diff.lines[line].kind == MGLineGap) continue;
        for (NSUInteger k = 0; k < MAX(1u, row.count); k++) [lines addObject:_diff.lines[line + k].text];
    }
    return [lines componentsJoinedByString:@"\n"];
}
- (void)copy:(id)sender { NSString *text = self.selectedText; if (text.length) MGCopyText(text); }
- (void)keyDown:(NSEvent *)event {
    NSScrollView *scroll = self.enclosingScrollView;
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    NSPoint at = scroll.contentView.bounds.origin;
    if (_boxes.count && (key == ' ' || key == '\r' || key == NSEnterCharacter)) {
        NSInteger next = key == ' ' ? (NSInteger)_box : (NSInteger)_box + (event.modifierFlags & NSEventModifierFlagShift ? -1 : 1);
        _box = (next + _boxes.count) % _boxes.count;
        [self showLine:_boxes[_box].unsignedIntegerValue];
        if (key == ' ') [self press:_box];
        self.needsDisplay = YES;
        return;
    }
    if (key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey) {
        at.y = MAX(0, MIN(at.y + (key == NSUpArrowFunctionKey ? -3 : 3) * _height, MAX(0, self.frame.size.height - scroll.contentView.bounds.size.height)));
        [self scrollPoint:at];
    } else if (key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey) {
        at.x = MAX(0, MIN(at.x + (key == NSLeftArrowFunctionKey ? -8 : 8) * _advance, MAX(0, self.frame.size.width - scroll.contentView.bounds.size.width)));
        [self scrollPoint:at];
    } else if (key == ' ' || key == NSPageDownFunctionKey) [scroll pageDown:nil];
    else if (key == NSPageUpFunctionKey) [scroll pageUp:nil];
    else if (key == NSHomeFunctionKey) [self scrollPoint:NSZeroPoint];
    else if (key == NSEndFunctionKey) [self scrollPoint:NSMakePoint(at.x, NSMaxY(self.bounds))];
    else [super keyDown:event];
}

- (void)press:(NSUInteger)box { _box = box; self.needsDisplay = YES; if (self.view.boxPressed) self.view.boxPressed(box); }
- (BOOL)becomeFirstResponder { self.needsDisplay = YES; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { self.needsDisplay = YES; return [super resignFirstResponder]; }

- (NSArray *)accessibilityChildren {
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < (self.boxRoom ? _boxes.count : 0); i++) {
        MGDiffBox *box = [MGDiffBox new];
        NSUInteger row = [self rowOfLine:_boxes[i].unsignedIntegerValue];
        box.accessibilityParent = self;
        box.accessibilityRole = NSAccessibilityCheckBoxRole;
        box.accessibilityLabel = [NSString stringWithFormat:L(@"Part %lu of %lu"), (unsigned long)i + 1, (unsigned long)_boxes.count];
        box.accessibilityValue = @([_ticked containsIndex:i]);
        box.accessibilityFrame = [self.window convertRectToScreen:[self convertRect:NSMakeRect(self.visibleRect.origin.x, Margin + row * _height, BoxRoom, _height) toView:nil]];
        __weak MGDiffLines *me = self;
        box.run = ^{ [me press:i]; };
        [all addObject:box];
    }
    return all;
}
- (NSUInteger)rowOfLine:(NSUInteger)line {
    for (NSUInteger i = 0; i < self.count; i++) if (![self row:i].count && [self row:i].left == line) return i;
    return 0;
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return self.boxRoom ? NSAccessibilityGroupRole : NSAccessibilityStaticTextRole; }
- (NSString *)accessibilityLabel { return L(@"Changes of the file"); }
- (id)accessibilityValue {
    NSMutableString *all = [NSMutableString string];
    for (MGDiffLine *line in _diff.lines) if (line.kind == MGLineAdded || line.kind == MGLineRemoved) [all appendFormat:@"%@ %@\n", line.kind == MGLineAdded ? L(@"added|line") : L(@"removed|line"), Shown(line.text)];
    return all;
}
@end

@implementation MGDiffView { MGDiffLines *_lines; MGHint *_hint; NSString *_name; NSPoint _seen; }
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _lines = [MGDiffLines new];
    _lines.view = self;
    _lines->_place = _lines->_hit = -1;
    self.documentView = _lines;
    self.hasVerticalScroller = self.hasHorizontalScroller = YES;
    self.autohidesScrollers = YES;
    self.borderType = NSNoBorder;
    self.backgroundColor = MGTheme.current.background;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _hint = [MGHint in:_lines];
    _hint.hidden = YES;
    self.contentView.postsBoundsChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:self.contentView];
    return self;
}
- (void)scrolled:(NSNotification *)n {
    NSPoint now = self.contentView.bounds.origin;
    if (now.x != _seen.x) _lines.needsDisplay = YES;
    _seen = now;
    if (self.moved) self.moved();
}
- (void)tile {
    [super tile];
    NSSize room = self.contentSize;
    [_lines setFrameSize:NSMakeSize(_diff.lines.count ? [_lines widthIn:room.width] : room.width, MAX(room.height, _lines.wholeHeight))];
    // Lines that fit stand at the left edge, also after the window was smaller.
    NSPoint at = self.contentView.bounds.origin;
    CGFloat most = MAX(0, _lines.frame.size.width - room.width);
    if (at.x > most || at.x < 0) [self.contentView scrollToPoint:NSMakePoint(MAX(0, MIN(at.x, most)), at.y)];
}
- (void)show:(MGDiff *)diff file:(NSString *)name {
    BOOL same = _diff && [name isEqualToString:_name] && diff.lines.count == _diff.lines.count;
    _diff = diff;
    _name = name;
    _added = _removed = 0;
    for (MGDiffLine *line in diff.lines) { _added += line.kind == MGLineAdded; _removed += line.kind == MGLineRemoved; }
    _hint.hidden = YES;
    if (!same) { _lines->_place = -1; _lines->_box = 0; }
    [_lines show:diff file:name];
    [self tile];
    if (!same) [_lines scrollPoint:NSZeroPoint];
}
- (void)say:(NSString *)text symbol:(NSString *)symbol {
    [self show:nil file:@""];
    [_hint symbol:symbol text:text];
    _hint.hidden = NO;
}
- (void)setBoxes:(NSArray<NSNumber *> *)lines ticked:(NSIndexSet *)ticked {
    BOOL other = lines.count != _lines->_boxes.count;
    _lines->_boxes = lines.count ? [lines copy] : nil;
    _lines->_ticked = [ticked copy];
    if (_lines->_box >= lines.count) _lines->_box = 0;
    _lines.needsDisplay = YES;
    if (other) [self tile];
}
- (NSString *)selectedText { return _lines.selectedText; }
- (void)setSideBySide:(BOOL)on {
    if (_sideBySide == on) return;
    _sideBySide = _lines->_two = on;
    [_lines arrange];
    [self tile];
    if (_lines->_place >= 0) [self goToPlace:_lines->_place];
}

- (NSUInteger)places { return _lines->_places.count; }
- (NSInteger)place { return _lines->_place; }
- (void)goToPlace:(NSUInteger)place {
    if (place >= self.places) return;
    _lines->_place = place;
    [_lines show:_lines->_places[place].unsignedIntegerValue middle:NO];
    _lines.needsDisplay = YES;
    if (self.moved) self.moved();
}
- (BOOL)step:(NSInteger)by {
    NSInteger next = _lines->_place < 0 && by < 0 ? (NSInteger)self.places - 1 : _lines->_place + by;
    if (next < 0 || next >= (NSInteger)self.places) return NO;
    [self goToPlace:next];
    return YES;
}

- (NSUInteger)find:(NSString *)text {
    NSMutableData *hits = text.length ? [NSMutableData data] : nil;
    NSUInteger n = _diff.lines.count, count = 0;
    for (NSUInteger i = 0; hits && i < n && count < MostHits; i++) {
        NSString *line = _diff.lines[i].text;
        if (_diff.lines[i].kind == MGLineGap) continue;
        for (NSUInteger from = 0; from < line.length && count < MostHits; count++) {
            NSRange r = [line rangeOfString:text options:NSCaseInsensitiveSearch range:NSMakeRange(from, line.length - from)];
            if (!r.length) break;
            Hit hit = { (uint32_t)i, r };
            [hits appendBytes:&hit length:sizeof hit];
            from = NSMaxRange(r);
        }
    }
    _lines->_hits = hits;
    _lines->_hit = -1;
    _lines.needsDisplay = YES;
    if (count) [self stepHit:1];
    return count;
}
- (NSInteger)hit { return _lines->_hit; }
- (void)stepHit:(NSInteger)by {
    NSInteger n = _lines->_hits.length / sizeof(Hit);
    if (!n) return;
    _lines->_hit = _lines->_hit < 0 ? (by > 0 ? 0 : n - 1) : (_lines->_hit + by + n) % n;
    [_lines showLine:((const Hit *)_lines->_hits.bytes)[_lines->_hit].line];
    _lines.needsDisplay = YES;
    if (self.moved) self.moved();
}

/// Each run of changes in the whole, from 0 to 1, with its colour.
- (void)eachChange:(void (^)(double from, double to, BOOL added))block {
    double n = MAX(1u, _lines.count) * MAX(1, _lines.frame.size.height / MAX(1, _lines.wholeHeight));   // a short file does not fill the strip
    for (NSUInteger i = 0; i < _lines.count; i++) {
        if ([_lines isSame:i]) continue;
        Row row = [_lines row:i];
        if (row.left != None) block(i / n, (i + 1) / n, _diff.lines[row.left].kind == MGLineAdded);
        if (_lines->_two && row.right != None) block(i / n, (i + 1) / n, YES);
    }
}
@end

@implementation MGDiffStrip
- (BOOL)isFlipped { return YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(12, NSViewNoIntrinsicMetric); }
- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    CGFloat height = self.bounds.size.height;
    [theme.background set];
    NSRectFill(self.bounds);
    NSRect seen = self.view.contentView.bounds;
    CGFloat all = MAX(1, self.view.documentView.frame.size.height);
    if (seen.size.height < all) {
        [[theme.text colorWithAlphaComponent:0.12] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(1, seen.origin.y / all * height, 10, MAX(8, seen.size.height / all * height)) xRadius:3 yRadius:3] fill];
    }
    __block struct { CGFloat at[2]; } last = {{ -9, -9 }};
    [self.view eachChange:^(double from, double to, BOOL added) {
        CGFloat y = floor(from * height), end = MAX(y + 2, to * height);
        if (end <= last.at[added]) return;   // thousands of lines share a few points
        last.at[added] = end;
        [added ? theme.good : theme.bad set];
        NSRectFill(NSMakeRect(added ? 6 : 2, y, 4, end - y));
    }];
}
- (void)go:(NSEvent *)event {
    CGFloat y = [self convertPoint:event.locationInWindow fromView:nil].y / MAX(1, self.bounds.size.height);
    NSClipView *clip = self.view.contentView;
    CGFloat all = self.view.documentView.frame.size.height, seen = clip.bounds.size.height;
    [clip scrollToPoint:NSMakePoint(clip.bounds.origin.x, MAX(0, MIN(y * all - seen / 2, all - seen)))];
    [self.view reflectScrolledClipView:clip];
}
- (void)mouseDown:(NSEvent *)event { [self go:event]; }
- (void)mouseDragged:(NSEvent *)event { [self go:event]; }
@end
