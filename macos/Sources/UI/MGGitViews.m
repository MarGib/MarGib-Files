#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

@implementation MGGitButton
- (void)setStressed:(BOOL)on { _stressed = on; self.needsDisplay = YES; }
- (NSSize)intrinsicContentSize {
    NSSize size = super.intrinsicContentSize;
    if (self.image && self.title.length && self.imagePosition != NSImageOnly) size.width += 8;   // the picture must not touch the words
    return size;
}
- (void)drawRect:(NSRect)dirty {
    if (!_stressed || !self.enabled) { [super drawRect:dirty]; return; }
    NSColor *letters, *ground = [MGTheme.current selection:&letters];
    NSRect r = [self alignmentRectForFrame:self.bounds];
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:r xRadius:6 yRadius:6];
    [ground set];
    [shape fill];
    if (self.highlighted) { [[letters colorWithAlphaComponent:0.2] set]; [shape fill]; }
    NSDictionary *look = @{ NSFontAttributeName: self.font, NSForegroundColorAttributeName: letters };
    BOOL words = self.title.length && self.imagePosition != NSImageOnly;
    NSSize text = words ? [self.title sizeWithAttributes:look] : NSZeroSize;
    NSImage *image = [self.image imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:self.font.pointSize weight:NSFontWeightRegular]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[letters]]]];
    CGFloat between = image && words ? 6 : 0, x = NSMidX(r) - (image.size.width + between + text.width) / 2;
    [image drawInRect:[self backingAlignedRect:NSMakeRect(x, NSMidY(r) - image.size.height / 2, image.size.width, image.size.height) options:NSAlignAllEdgesNearest]
             fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    if (words) [self.title drawAtPoint:NSMakePoint(round(x + image.size.width + between), floor(NSMidY(r) - text.height / 2)) withAttributes:look];
}
@end

@implementation MGGitBox
+ (instancetype)with:(NSView *)content {
    MGGitBox *box = [self new];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    [box addSubview:content];
    [NSLayoutConstraint activateConstraints:@[
        [content.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:1], [content.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-1],
        [content.topAnchor constraintEqualToAnchor:box.topAnchor constant:1], [content.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-1]]];
    return box;
}
- (BOOL)wantsUpdateLayer { return YES; }
- (void)updateLayer {
    self.layer.cornerRadius = 12;
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 1;
    self.layer.borderColor = MGTheme.current.border.CGColor;
    self.layer.backgroundColor = MGTheme.current.background.CGColor;
}
- (void)viewDidChangeEffectiveAppearance { [super viewDidChangeEffectiveAppearance]; self.needsDisplay = YES; }
@end

CGFloat MGGitText(NSString *text, NSRect frame, NSFont *font, NSColor *color) {
    static NSMutableParagraphStyle *style;
    if (!style) { style = [NSMutableParagraphStyle new]; style.lineBreakMode = NSLineBreakByTruncatingMiddle; }
    if (!text.length || frame.size.width < 8) return 0;
    NSDictionary *look = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: style };
    CGFloat height = ceil(font.ascender - font.descender) + 1;
    [text drawWithRect:NSMakeRect(frame.origin.x, frame.origin.y + floor((frame.size.height - height) / 2), frame.size.width, height + 1)
               options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine attributes:look context:nil];
    return MIN(frame.size.width, ceil([text sizeWithAttributes:look].width));
}

void MGGitTick(NSRect r, NSControlStateValue state, NSColor *letters) {
    MGTheme *theme = MGTheme.current;
    NSBezierPath *box = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(r, 0.5, 0.5) xRadius:4 yRadius:4];
    if (!state) {
        [letters ?: theme.dim set];
        box.lineWidth = 1.2;
        [box stroke];
        return;
    }
    NSColor *over, *ground = [theme selection:&over];
    if (letters) { over = ground; ground = letters; }
    [ground set];
    [box fill];
    NSBezierPath *sign = [NSBezierPath bezierPath];
    CGFloat x = r.origin.x, y = r.origin.y, s = r.size.width;
    if (state == NSControlStateValueMixed) { [sign moveToPoint:NSMakePoint(x + s * 0.27, y + s * 0.5)]; [sign lineToPoint:NSMakePoint(x + s * 0.73, y + s * 0.5)]; }
    else { [sign moveToPoint:NSMakePoint(x + s * 0.25, y + s * 0.52)]; [sign lineToPoint:NSMakePoint(x + s * 0.43, y + s * 0.7)]; [sign lineToPoint:NSMakePoint(x + s * 0.76, y + s * 0.32)]; }
    sign.lineWidth = 1.7;
    sign.lineCapStyle = NSLineCapStyleRound;
    sign.lineJoinStyle = NSLineJoinStyleRound;
    [over set];
    [sign stroke];
}

#pragma mark - List

@class MGGitTable;
@interface MGGitList ()
- (BOOL)key:(unichar)key;
- (void)tick:(NSIndexSet *)rows;
@end

@interface MGGitTable : NSTableView
@property (weak) MGGitList *list;
@end
@implementation MGGitTable
- (void)keyDown:(NSEvent *)event {
    NSString *text = event.charactersIgnoringModifiers;
    BOOL plain = !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption));
    if (!plain || !text.length || ![self.list key:[text characterAtIndex:0]]) [super keyDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint at = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger row = [self rowAtPoint:at];
    if (row >= 0 && self.list.ticked && at.x < 34) { [self.list tick:[NSIndexSet indexSetWithIndex:row]]; return; }
    [super mouseDown:event];
}
@end

@interface MGGitRowView : NSTableRowView
@property (weak) MGGitList *list;
@end
@implementation MGGitRowView
- (void)drawRect:(NSRect)dirty {
    NSTableView *table = self.list.table;
    NSInteger row = [table rowForView:self];
    if (row < 0 || row >= (NSInteger)self.list.count) return;
    MGTheme *theme = MGTheme.current;
    [row & 1 ? theme.stripe : theme.background set];
    NSRectFill(self.bounds);
    BOOL strong = self.selected && self.emphasized;
    NSColor *over, *highlight = [theme selection:&over];
    if (self.selected) {
        [strong ? highlight : [theme.text colorWithAlphaComponent:0.1] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 5, 0.5) xRadius:6 yRadius:6] fill];
    }
    self.list.draw(row, (MGGitRow){ NSInsetRect(self.bounds, 12, 0), self.selected, strong ? over : nil });
}
- (NSString *)accessibilityLabel {
    NSInteger row = [self.list.table rowForView:self];
    return row >= 0 && self.list.spoken ? self.list.spoken(row) : nil;
}
@end

@implementation MGGitList { MGHint *_hint; BOOL _quiet; }
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    MGGitTable *table = [MGGitTable new];
    table.list = self;
    _table = table;
    [table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"all"]];
    table.headerView = nil;
    table.style = NSTableViewStylePlain;
    table.intercellSpacing = NSZeroSize;
    table.rowHeight = MGTheme.rowHeight;
    table.backgroundColor = MGTheme.current.background;
    table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    table.dataSource = self;
    table.delegate = self;
    table.target = self;
    table.doubleAction = @selector(doubleClicked:);
    self.documentView = table;
    self.hasVerticalScroller = YES;
    self.autohidesScrollers = YES;
    self.borderType = NSNoBorder;
    self.backgroundColor = MGTheme.current.background;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _hint = [MGHint in:table];
    _hint.hidden = YES;
    self.contentView.postsBoundsChangedNotifications = YES;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:self.contentView];
    return self;
}
- (void)setRowHeight:(CGFloat)height { _table.rowHeight = height; }
- (CGFloat)rowHeight { return _table.rowHeight; }
- (void)setCount:(NSUInteger)count {
    _count = count;
    NSIndexSet *rows = [_table.selectedRowIndexes indexesPassingTest:^BOOL(NSUInteger i, BOOL *stop) { return i < count; }];
    _quiet = YES;
    [_table reloadData];
    [_table selectRowIndexes:rows byExtendingSelection:NO];
    _quiet = NO;
    if (count) _hint.hidden = YES;
}
- (NSInteger)selected { return _table.selectedRow; }
- (void)setSelected:(NSInteger)row {
    _quiet = YES;
    if (row < 0 || row >= (NSInteger)_count) [_table deselectAll:nil];
    else { [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO]; [_table scrollRowToVisible:row]; }
    _quiet = NO;
}
- (void)say:(NSString *)text symbol:(NSString *)symbol { [_hint symbol:symbol text:text]; _hint.hidden = _count > 0; }
- (void)scrolled:(NSNotification *)n { if (self.reachedEnd && _count && NSMaxY(_table.visibleRect) > NSMaxY(_table.bounds) - 20 * _table.rowHeight) self.reachedEnd(); }

- (void)tick:(NSIndexSet *)rows { if (self.ticked && rows.count) self.ticked(rows); }
- (BOOL)key:(unichar)key {
    if (key == ' ' && self.ticked) { [self tick:_table.selectedRowIndexes]; return YES; }
    if ((key == NSCarriageReturnCharacter || key == NSEnterCharacter) && self.opened && self.selected >= 0) { self.opened(); return YES; }
    return NO;
}
- (void)doubleClicked:(id)sender { if (_table.clickedRow >= 0 && self.opened) self.opened(); }

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row { return nil; }
- (NSTableRowView *)tableView:(NSTableView *)t rowViewForRow:(NSInteger)row {
    MGGitRowView *v = [t makeViewWithIdentifier:@"row" owner:nil];
    if (!v) { v = [MGGitRowView new]; v.identifier = @"row"; v.list = self; }
    v.toolTip = self.tip ? self.tip(row) : nil;
    v.needsDisplay = YES;
    return v;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n { if (!_quiet && self.chosen) self.chosen(); }
@end

#pragma mark - Differences

@interface MGGitLines : NSView
- (void)show:(MGGitDiff *)diff file:(NSString *)name;
@property (readonly) NSString *selectedText;
@property (readonly) CGFloat least;
@end

@implementation MGGitLines {
    MGGitDiff *_diff;
    MGSyntax *_syntax;
    uint32_t *_states;   // of the syntax before each line
    NSFont *_font;
    CGFloat _advance, _height, _numbers;
    NSUInteger _anchor, _end;   // selected lines; NSNotFound for none
}
enum { MostSigns = 2000, Margin = 10, TabWidth = 4 };

- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (BOOL)acceptsFirstResponder { return _diff.lines.count > 0; }
- (void)dealloc { free(_states); }

/// What is drawn of a line. The end of a line of Windows is not shown.
static NSString *Shown(NSString *text) {
    if ([text hasSuffix:@"\r"]) text = [text substringToIndex:text.length - 1];
    if (text.length > MostSigns) text = [[text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:MostSigns].location] stringByAppendingString:@"…"];
    return text;
}

- (void)show:(MGGitDiff *)diff file:(NSString *)name {
    _diff = diff;
    _anchor = _end = NSNotFound;
    _font = [NSFont monospacedSystemFontOfSize:MGTheme.font.pointSize - 1 weight:NSFontWeightRegular];
    _advance = [@"0" sizeWithAttributes:@{ NSFontAttributeName: _font }].width;
    _height = ceil((_font.ascender - _font.descender) * 1.35);
    _syntax = [MGSyntax forFile:name.lastPathComponent firstLine:diff.lines.firstObject.text];
    NSUInteger n = diff.lines.count, last = 1, longest = 0;
    free(_states);
    _states = calloc(n + 1, sizeof *_states);
    // Before and after are two texts, and each goes on with its own state.
    uint32_t before = 0, after = 0;
    for (NSUInteger i = 0; i < n; i++) {
        MGGitLine *line = diff.lines[i];
        last = MAX(last, MAX(line.old, line.new));
        NSUInteger length = MIN(line.text.length, MostSigns);
        if (length + TabWidth * 8 > longest) longest = MAX(longest, [self widthOf:line.text]);
        if (line.kind == MGGitGap) { before = after = 0; continue; }
        _states[i] = line.kind == MGGitRemoved ? before : after;
        if (!_syntax) continue;
        unichar signs[MostSigns];
        [line.text getCharacters:signs range:NSMakeRange(0, length)];
        uint32_t next = [_syntax scan:signs length:length state:_states[i] pieces:NULL];
        if (line.kind != MGGitAdded) before = line.kind == MGGitSame && before != after ? [_syntax scan:signs length:length state:before pieces:NULL] : next;
        if (line.kind != MGGitRemoved) after = next;
    }
    _numbers = MAX(3, (int)log10(last) + 1) * _advance + Margin;
    _least = 2 * _numbers + 3 * _advance + longest * _advance + 2 * Margin;
    self.needsDisplay = YES;
}

/// In columns.
- (NSUInteger)widthOf:(NSString *)text {
    NSUInteger tabs = 0, n = MIN(text.length, MostSigns);
    BOOL plain = YES;
    for (NSUInteger i = 0; i < n; i++) { unichar c = [text characterAtIndex:i]; tabs += c == '\t'; plain &= c < 0x300; }
    return plain ? n + tabs * TabWidth : (NSUInteger)ceil([Shown(text) sizeWithAttributes:@{ NSFontAttributeName: _font }].width / _advance) + tabs * TabWidth;
}
- (CGFloat)wholeHeight { return _diff.lines.count * _height + 2 * Margin; }

- (NSRange)selection { return _anchor == NSNotFound ? NSMakeRange(0, 0) : NSMakeRange(MIN(_anchor, _end), MAX(_anchor, _end) - MIN(_anchor, _end) + 1); }

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    [theme.background set];
    NSRectFill(dirty);
    NSUInteger n = _diff.lines.count;
    if (!n) return;
    NSUInteger from = MAX(0, floor((NSMinY(dirty) - Margin) / _height)), to = MIN(n, (NSUInteger)MAX(0, ceil((NSMaxY(dirty) - Margin) / _height)));
    CGFloat width = self.bounds.size.width, text = 2 * _numbers + 3 * _advance + Margin, base = floor((_height - (_font.ascender - _font.descender)) / 2);
    static NSMutableParagraphStyle *right, *plain;
    if (!right) { right = [NSMutableParagraphStyle new]; right.alignment = NSTextAlignmentRight; }
    plain = [NSMutableParagraphStyle new];
    plain.tabStops = @[];
    plain.defaultTabInterval = TabWidth * _advance;
    plain.lineBreakMode = NSLineBreakByClipping;
    NSDictionary *quiet = @{ NSFontAttributeName: _font, NSForegroundColorAttributeName: theme.dim, NSParagraphStyleAttributeName: right };
    NSRange selection = self.selection;
    MGPieces pieces = { 0 };
    for (NSUInteger i = from; i < to; i++) {
        MGGitLine *line = _diff.lines[i];
        CGFloat y = Margin + i * _height;
        NSRect row = NSMakeRect(0, y, width, _height);
        NSColor *tone = line.kind == MGGitAdded ? theme.good : line.kind == MGGitRemoved ? theme.bad : nil;
        if (tone) { [[tone colorWithAlphaComponent:theme.dark ? 0.16 : 0.1] set]; NSRectFillUsingOperation(row, NSCompositingOperationSourceOver); }
        else if (line.kind == MGGitGap) { [theme.stripe set]; NSRectFill(row); }
        if (NSLocationInRange(i, selection)) { [[theme.accent colorWithAlphaComponent:0.22] set]; NSRectFillUsingOperation(row, NSCompositingOperationSourceOver); }
        y += base;
        if (line.kind == MGGitGap) {
            NSUInteger next = i + 1 < n ? MAX(_diff.lines[i + 1].old, _diff.lines[i + 1].new) : 0;
            [[NSString stringWithFormat:L(@"further on: line %lu"), (unsigned long)next] drawAtPoint:NSMakePoint(text, y) withAttributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:_font.pointSize], NSForegroundColorAttributeName: theme.dim }];
            continue;
        }
        if (line.old) [@(line.old).stringValue drawInRect:NSMakeRect(0, y, _numbers, _height) withAttributes:quiet];
        if (line.new) [@(line.new).stringValue drawInRect:NSMakeRect(_numbers, y, _numbers, _height) withAttributes:quiet];
        if (tone) [line.kind == MGGitAdded ? @"+" : @"−" drawAtPoint:NSMakePoint(2 * _numbers + _advance, y) withAttributes:@{ NSFontAttributeName: [NSFont monospacedSystemFontOfSize:_font.pointSize weight:NSFontWeightBold], NSForegroundColorAttributeName: [theme ink:tone] }];
        NSString *shown = Shown(line.text);
        NSMutableAttributedString *letters = [[NSMutableAttributedString alloc] initWithString:shown attributes:@{ NSFontAttributeName: _font, NSForegroundColorAttributeName: theme.text, NSParagraphStyleAttributeName: plain }];
        if (_syntax && shown.length) {
            unichar signs[MostSigns + 8];
            NSUInteger length = MIN(shown.length, (NSUInteger)MostSigns);
            [shown getCharacters:signs range:NSMakeRange(0, length)];
            pieces.count = 0;
            [_syntax scan:signs length:length state:_states[i] pieces:&pieces];
            for (NSUInteger p = 0; p < pieces.count; p++) {
                MGPiece piece = pieces.list[p];
                if (piece.role && piece.start + piece.length <= shown.length) [letters addAttribute:NSForegroundColorAttributeName value:tone ? [theme colorOnTone:piece.role] : [theme colorForRole:piece.role] range:NSMakeRange(piece.start, piece.length)];
            }
        }
        [letters drawAtPoint:NSMakePoint(text, y)];
    }
    free(pieces.list);
}

- (NSUInteger)lineAt:(NSEvent *)event {
    CGFloat y = [self convertPoint:event.locationInWindow fromView:nil].y - Margin;
    return MIN(_diff.lines.count - 1, (NSUInteger)MAX(0, floor(y / _height)));
}
- (void)mouseDown:(NSEvent *)event {
    [self.window makeFirstResponder:self];
    if (!_diff.lines.count) return;
    _end = [self lineAt:event];
    if (!(event.modifierFlags & NSEventModifierFlagShift) || _anchor == NSNotFound) _anchor = _end;
    self.needsDisplay = YES;
}
- (void)mouseDragged:(NSEvent *)event {
    if (_anchor == NSNotFound) return;
    [self autoscroll:event];
    _end = [self lineAt:event];
    self.needsDisplay = YES;
}
- (void)selectAll:(id)sender { if (_diff.lines.count) { _anchor = 0; _end = _diff.lines.count - 1; self.needsDisplay = YES; } }
- (NSString *)selectedText {
    NSMutableArray *lines = [NSMutableArray array];
    for (MGGitLine *line in [_diff.lines subarrayWithRange:self.selection]) if (line.kind != MGGitGap) [lines addObject:line.text];
    return [lines componentsJoinedByString:@"\n"];
}
- (void)copy:(id)sender { NSString *text = self.selectedText; if (text.length) MGCopyText(text); }
- (void)keyDown:(NSEvent *)event {
    NSScrollView *scroll = self.enclosingScrollView;
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    if (key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey) {
        NSPoint at = scroll.contentView.bounds.origin;
        at.y = MAX(0, MIN(at.y + (key == NSUpArrowFunctionKey ? -3 : 3) * _height, MAX(0, self.frame.size.height - scroll.contentView.bounds.size.height)));
        [self scrollPoint:at];
    } else if (key == ' ' || key == NSPageDownFunctionKey) [scroll pageDown:nil];
    else if (key == NSPageUpFunctionKey) [scroll pageUp:nil];
    else [super keyDown:event];
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityStaticTextRole; }
- (NSString *)accessibilityLabel { return L(@"Changes of the file"); }
- (id)accessibilityValue {
    NSMutableString *all = [NSMutableString string];
    for (MGGitLine *line in _diff.lines) if (line.kind == MGGitAdded || line.kind == MGGitRemoved) [all appendFormat:@"%@ %@\n", line.kind == MGGitAdded ? L(@"added|line") : L(@"removed|line"), Shown(line.text)];
    return all;
}
@end

@implementation MGGitDiffView { MGGitLines *_lines; MGHint *_hint; }
- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _lines = [MGGitLines new];
    self.documentView = _lines;
    self.hasVerticalScroller = self.hasHorizontalScroller = YES;
    self.autohidesScrollers = YES;
    self.borderType = NSNoBorder;
    self.backgroundColor = MGTheme.current.background;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _hint = [MGHint in:_lines];
    _hint.hidden = YES;
    return self;
}
- (void)place {
    NSSize room = self.contentSize;
    [_lines setFrameSize:NSMakeSize(MAX(room.width, _lines.least), MAX(room.height, _lines.wholeHeight))];
}
- (void)tile { [super tile]; [self place]; }
- (void)show:(MGGitDiff *)diff file:(NSString *)name {
    BOOL same = _diff && diff.lines.count == _diff.lines.count;
    _diff = diff;
    _added = _removed = 0;
    for (MGGitLine *line in diff.lines) { _added += line.kind == MGGitAdded; _removed += line.kind == MGGitRemoved; }
    _hint.hidden = YES;
    [_lines show:diff file:name];
    [self place];
    if (!same) [_lines scrollPoint:NSZeroPoint];
}
- (void)say:(NSString *)text symbol:(NSString *)symbol {
    [self show:nil file:@""];
    [_hint symbol:symbol text:text];
    _hint.hidden = NO;
}
- (NSString *)selectedText { return _lines.selectedText; }
@end
