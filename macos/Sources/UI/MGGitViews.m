#import "MGGitViews.h"
#import "MGGitPill.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

@implementation MGGitButton
/// Without this macOS reads out the name of the symbol.
+ (instancetype)title:(NSString *)title run:(MGBlock)run {
    MGGitButton *b = [super title:title run:run];
    b.accessibilityLabel = title;
    return b;
}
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

MGGitButton *MGGitPush(NSString *title, NSString *symbol, MGBlock run) {
    MGGitButton *b = [MGGitButton title:title run:run];
    if (symbol) { b.image = MGSymbol(symbol, nil); b.imagePosition = title.length ? NSImageLeading : NSImageOnly; }
    [b setContentCompressionResistancePriority:800 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return b;
}

@interface MGGitMenuItem : NSMenuItem
@property (copy) MGBlock run;
@end
@implementation MGGitMenuItem
- (void)go:(id)sender { self.run(); }
@end
NSMenuItem *MGGitItem(NSMenu *menu, NSString *title, NSString *symbol, MGBlock run) {
    MGGitMenuItem *item = [[MGGitMenuItem alloc] initWithTitle:title action:run ? @selector(go:) : nil keyEquivalent:@""];
    item.run = run;
    item.target = item;
    if (symbol) MGMenuImage(item, MGSymbol(symbol, nil));
    [menu addItem:item];
    return item;
}

NSView *MGGitRule(void) { NSBox *line = [NSBox new]; line.boxType = NSBoxCustom; line.borderWidth = 0; line.fillColor = MGTheme.current.border; [line.heightAnchor constraintEqualToConstant:1].active = YES; return line; }

NSView *MGGitBelow(NSArray<NSView *> *views, NSArray<NSNumber *> *sides, CGFloat top, CGFloat gap, CGFloat bottom) {
    NSView *all = [NSView new];
    NSView *last = nil;
    for (NSUInteger i = 0; i < views.count; i++) {
        NSView *v = views[i];
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [all addSubview:v];
        CGFloat side = sides[i].doubleValue;
        [NSLayoutConstraint activateConstraints:@[[v.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:side], [v.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-side],
            last ? [v.topAnchor constraintEqualToAnchor:last.bottomAnchor constant:gap] : [v.topAnchor constraintEqualToAnchor:all.topAnchor constant:top]]];
        last = v;
    }
    [last.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-bottom].active = YES;
    return all;
}

enum { Gap = 7, LeastName = 90 };
@implementation MGGitHead
- (instancetype)initWithButtons:(NSArray<MGGitButton *> *)buttons {
    self = [super initWithFrame:NSZeroRect];
    _buttons = buttons;
    _name = MGLabel(@"", MGTheme.current.text);
    _name.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    _more = MGLabel(@"", MGTheme.current.dim);
    for (NSView *v in [@[_name, _more] arrayByAddingObjectsFromArray:buttons]) [self addSubview:v];
    [self setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationVertical];
    return self;
}
- (NSSize)intrinsicContentSize { return NSMakeSize(NSViewNoIntrinsicMetric, 30); }
/// Not all of it fits in words.
- (BOOL)tight {
    CGFloat all = MIN(ceil(self.name.intrinsicContentSize.width) + 6, LeastName) + 10 + (self.more.stringValue.length ? ceil(self.more.intrinsicContentSize.width) + 6 : 0);
    for (MGGitButton *b in self.buttons) {
        if (b.hidden) continue;
        NSString *title = b.title;
        NSCellImagePosition position = b.imagePosition;
        b.title = b.accessibilityLabel;
        b.imagePosition = NSImageLeading;
        all += b.fittingSize.width + Gap;
        b.title = title;
        b.imagePosition = position;
    }
    return all > self.bounds.size.width;
}
- (void)layout {
    [super layout];
    CGFloat width = self.bounds.size.width, middle = self.bounds.size.height / 2, all = 0;
    CGFloat more = self.more.stringValue.length ? ceil(self.more.intrinsicContentSize.width) + 6 : 0, name = ceil(self.name.intrinsicContentSize.width) + 6;
    NSMutableArray<MGGitButton *> *seen = [NSMutableArray array];
    for (MGGitButton *b in self.buttons) if (!b.hidden) { [seen addObject:b]; b.title = b.accessibilityLabel; b.imagePosition = NSImageLeading; all += b.fittingSize.width + Gap; }
    // Buttons that belong together lose their words together.
    BOOL partnerTight = self.partner && !self.partner.hiddenOrHasHiddenAncestor && [self.partner tight];
    for (NSUInteger i = 0; i < seen.count; i++) {
        MGGitButton *b = seen[i];
        if (!partnerTight && !(self.areTwins && i == 1 && !seen[0].title.length) && all + MIN(name, LeastName) + more + 10 <= width) break;
        all -= b.fittingSize.width;
        b.title = @"";
        b.toolTip = b.toolTip ?: b.accessibilityLabel;
        b.imagePosition = NSImageOnly;
        all += MAX(32, b.fittingSize.width);
    }
    CGFloat right = width;
    for (MGGitButton *b in seen.reverseObjectEnumerator) {
        NSSize size = b.fittingSize;
        size.width = MAX(32, size.width);
        b.frame = NSMakeRect(right - size.width, floor(middle - size.height / 2), size.width, size.height);
        right -= size.width + Gap;
    }
    if (right - more - 10 < 40) more = 0;   // the name matters more
    self.more.hidden = !more;
    name = MIN(name, MAX(0, right - (more ? more + 10 : 0)));
    CGFloat height = self.name.intrinsicContentSize.height;
    self.name.frame = NSMakeRect(0, floor(middle - height / 2), name, height);
    self.more.frame = NSMakeRect(name + 10, floor(middle - height / 2), more, height);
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

CGFloat MGGitText(NSString *text, NSRect frame, NSFont *font, NSColor *color) { return MGGitCut(text, frame, font, color, NSLineBreakByTruncatingMiddle); }
CGFloat MGGitCut(NSString *text, NSRect frame, NSFont *font, NSColor *color, NSLineBreakMode where) {
    static NSMutableParagraphStyle *styles[2];
    int which = where == NSLineBreakByTruncatingTail;
    if (!styles[which]) { styles[which] = [NSMutableParagraphStyle new]; styles[which].lineBreakMode = where; }
    NSParagraphStyle *style = styles[which];
    if (!text.length || frame.size.width < 8) return 0;
    NSDictionary *look = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: style };
    CGFloat height = ceil(font.ascender - font.descender) + 1;
    [text drawWithRect:NSMakeRect(frame.origin.x, frame.origin.y + floor((frame.size.height - height) / 2), frame.size.width, height + 1)
               options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingTruncatesLastVisibleLine attributes:look context:nil];
    return MIN(frame.size.width, ceil([text sizeWithAttributes:look].width));
}

CGFloat MGGitMarked(NSString *text, NSIndexSet *places, NSRect frame, NSFont *font, NSColor *color) {
    CGFloat width = ceil([text sizeWithAttributes:@{ NSFontAttributeName: font }].width);
    // A name that is cut has its letters elsewhere, so there are no marks in it.
    if (places.count && width <= frame.size.width) {
        MGTheme *theme = MGTheme.current;
        CGFloat height = ceil(font.ascender - font.descender) + 2;
        [[theme mark:theme.warn part:0.35] set];
        [places enumerateRangesUsingBlock:^(NSRange r, BOOL *stop) {
            if (NSMaxRange(r) > text.length) return;
            CGFloat from = [[text substringToIndex:r.location] sizeWithAttributes:@{ NSFontAttributeName: font }].width, wide = [[text substringWithRange:r] sizeWithAttributes:@{ NSFontAttributeName: font }].width;
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(frame.origin.x + from - 0.5, NSMidY(frame) - height / 2, wide + 1, height) xRadius:3 yRadius:3] fill];
        }];
        color = theme.text;
    }
    return MGGitText(text, frame, font, color);
}

static void Draw(NSImage *image, NSRect frame) {
    [image drawInRect:NSMakeRect(round(NSMidX(frame) - image.size.width / 2), round(NSMidY(frame) - image.size.height / 2), image.size.width, image.size.height)
             fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
void MGGitSymbolOf(NSImage *image, NSRect frame, NSColor *color) {
    Draw([image imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:12.5 weight:NSFontWeightMedium]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[color]]]], frame);
}

void MGGitSymbol(NSString *symbol, NSRect frame, CGFloat points, NSColor *color) {
    static NSCache *images;
    if (!images) images = [NSCache new];
    NSColor *now = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    NSString *key = [NSString stringWithFormat:@"%@ %g %@", symbol, points, now];
    NSImage *image = [images objectForKey:key];
    if (!image) {
        image = [MGSymbol(symbol, nil) imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:points weight:NSFontWeightSemibold]
            configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[now]]]];
        if (image) [images setObject:image forKey:key];
    }
    Draw(image, frame);
}

NSString *MGGitSpoken(MGGitChange *c) {
    NSString *text = [NSString stringWithFormat:@"%@, %@", c.path, [MGGitPill wordFor:c.sign]];
    return c.added > 0 || c.removed > 0 ? [text stringByAppendingFormat:@", %@ %ld, %@ %ld", L(@"added|line"), (long)c.added, L(@"removed|line"), (long)c.removed] : text;
}

void MGGitFile(MGGitChange *c, MGGitRow how) {
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame;
    MGGitText(MGSignLetter(c.sign), NSMakeRect(r.origin.x, r.origin.y, 16, r.size.height), MGTheme.signs, how.letters ?: [MGGitPill colorFor:c.sign]);
    r.origin.x += 19;
    r.size.width -= 19;
    for (int k = 0; k < 2; k++) {
        NSInteger n = k ? c.added : c.removed;
        if (n <= 0) continue;
        NSString *text = [k ? @"+" : @"−" stringByAppendingString:MGFormatCount(n)];
        CGFloat wide = ceil([text sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2;
        MGGitText(text, NSMakeRect(NSMaxX(r) - wide, r.origin.y, wide, r.size.height), MGTheme.digits, how.letters ?: [theme ink:k ? theme.good : theme.bad]);
        r.size.width -= MAX(wide, 34) + 8;
    }
    NSString *folder = c.path.stringByDeletingLastPathComponent, *before = c.from ? [c.from.stringByDeletingLastPathComponent isEqualToString:folder] ? c.from.lastPathComponent : c.from : nil;
    CGFloat used = MGGitText([c.path.lastPathComponent stringByAppendingString:c.isFolder ? @"/" : @""], r, MGTheme.font, how.letters ?: theme.text) + 9;
    r.origin.x += used;
    r.size.width -= used;
    if (before) folder = [NSString stringWithFormat:@"← %@%@", before, folder.length ? [@"  " stringByAppendingString:folder] : @""];
    if (r.size.width > 30) MGGitText(folder, r, MGTheme.digits, how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim);
}

NSString *MGGitWhen(time_t time) {
    static NSDateFormatter *near, *year, *old;
    static NSString *language;
    static NSDate *today, *january;
    static CFAbsoluteTime until;
    if (![language isEqualToString:MGLanguage.current] || CFAbsoluteTimeGetCurrent() > until) {
        language = MGLanguage.current;
        NSLocale *locale = [NSLocale localeWithLocaleIdentifier:language];
        near = [NSDateFormatter new]; year = [NSDateFormatter new]; old = [NSDateFormatter new];
        for (NSDateFormatter *f in @[near, year, old]) f.locale = locale;
        near.dateStyle = NSDateFormatterShortStyle;
        near.timeStyle = NSDateFormatterShortStyle;
        near.doesRelativeDateFormatting = YES;
        [year setLocalizedDateFormatFromTemplate:@"dMMMjmm"];
        [old setLocalizedDateFormatFromTemplate:@"dMMMyyyy"];
        NSCalendar *calendar = NSCalendar.currentCalendar;
        NSDate *now = NSDate.date;
        today = [calendar startOfDayForDate:now];
        january = [calendar dateFromComponents:[calendar components:NSCalendarUnitYear fromDate:now]];
        until = [calendar dateByAddingUnit:NSCalendarUnitDay value:1 toDate:today options:0].timeIntervalSinceReferenceDate;
    }
    NSDate *date = [NSDate dateWithTimeIntervalSince1970:time];
    NSTimeInterval ago = [today timeIntervalSinceDate:date];
    return [ago <= 86400 && ago > -86400 ? near : [date compare:january] == NSOrderedAscending || ago < 0 ? old : year stringFromDate:date];
}

CGFloat MGGitInitials(NSString *name, NSString *mail, NSRect r, NSColor *letters) {
    NSString *text = [MGGitPerson initials:name];
    NSFont *font = [NSFont systemFontOfSize:MGTheme.font.pointSize - 2 weight:NSFontWeightSemibold];
    CGFloat wide = MIN(r.size.width, ceil([text sizeWithAttributes:@{ NSFontAttributeName: font }].width) + 1);
    return MGGitText(text, NSMakeRect(NSMaxX(r) - wide, r.origin.y, wide, r.size.height), font, letters ?: [MGTheme.current lane:[MGGitPerson colorOf:mail]]);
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
- (NSMenu *)menuOf:(NSInteger)row;
- (void)tick:(NSIndexSet *)rows;
@end

@interface MGGitTable : NSTableView
@property (weak) MGGitList *list;
@end
@implementation MGGitTable
- (void)keyDown:(NSEvent *)event {
    NSString *text = event.charactersIgnoringModifiers;
    if (text.length && [text characterAtIndex:0] == '\r' && event.modifierFlags & NSEventModifierFlagControl && self.selectedRow >= 0) {   // the menu, without a mouse
        NSRect row = [self rectOfRow:self.selectedRow];
        [[self.list menuOf:self.selectedRow] popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(row) + 30, NSMaxY(row)) inView:self];
        return;
    }
    unichar arrow = text.length && self.list.moved && event.modifierFlags & NSEventModifierFlagOption ? [text characterAtIndex:0] : 0;
    if ((arrow == NSUpArrowFunctionKey || arrow == NSDownArrowFunctionKey) && self.selectedRow >= 0) {
        NSInteger to = self.selectedRow + (arrow == NSUpArrowFunctionKey ? -1 : 1);
        if (to >= 0 && to < self.numberOfRows) self.list.moved(self.selectedRow, to); else NSBeep();
        return;
    }
    BOOL plain = !(event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption));
    if (!plain || !text.length || ![self.list key:[text characterAtIndex:0]]) [super keyDown:event];
}
- (void)mouseDown:(NSEvent *)event {
    NSPoint at = [self convertPoint:event.locationInWindow fromView:nil];
    NSInteger row = [self rowAtPoint:at];
    if (row >= 0 && self.list.ticked && (self.list.ticksAtEnd ? at.x > NSMaxX(self.bounds) - 40 : at.x < 34)) { [self.list tick:[NSIndexSet indexSetWithIndex:row]]; return; }
    if (row >= 0 && self.list.touched) {
        NSRect r = [self rectOfRow:row];
        if (self.list.touched(row, NSMakePoint(at.x - r.origin.x, at.y - r.origin.y), r.size)) return;
    }
    [super mouseDown:event];
}
- (NSMenu *)menuForEvent:(NSEvent *)event { return [self.list menuOf:[self rowAtPoint:[self convertPoint:event.locationInWindow fromView:nil]]]; }
@end

@interface MGGitRowView : NSTableRowView
@property (weak) MGGitList *list;
@end
@implementation MGGitRowView
- (void)drawRect:(NSRect)dirty {
    NSTableView *table = self.list.table;
    NSInteger row = [table rowForView:self];
    if (row < 0 || row >= (NSInteger)self.list.count) return;
    MGTheme *theme = [MGTheme of:self.window];
    CGFloat gap = self.list.gapOf ? self.list.gapOf(row) : 0;
    if (self.list.drawsBackground) { [row & 1 && !self.list.gapOf ? theme.stripe : theme.background set]; NSRectFill(self.bounds); }
    BOOL strong = self.selected && self.emphasized;
    NSColor *over, *highlight = [theme selection:&over];
    if (self.selected && self.list.isSoft) {
        [[theme mix:theme.accent part:0.1] set];
        NSRectFill(self.bounds);
        [theme.accent set];
        NSRectFill(NSMakeRect(0, 0, 3, self.bounds.size.height));
        strong = NO;
    } else if (self.selected) {
        [strong ? highlight : [theme.text colorWithAlphaComponent:0.1] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(NSMakeRect(0, gap, self.bounds.size.width, self.bounds.size.height - gap), 5, 0.5) xRadius:6 yRadius:6] fill];
    }
    self.list.draw(row, (MGGitRow){ NSInsetRect(self.bounds, 12, 0), self.selected, strong ? over : nil });
}
- (NSString *)accessibilityLabel {
    NSInteger row = [self.list.table rowForView:self];
    return row >= 0 && self.list.spoken ? self.list.spoken(row) : nil;
}
@end

static NSPasteboardType const RowType = @"com.margib.git.row";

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
    table.action = @selector(clicked:);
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
    if (key == ' ' && self.pressed && self.selected >= 0) { self.pressed(self.selected); return YES; }
    if ((key == NSCarriageReturnCharacter || key == NSEnterCharacter) && self.opened && self.selected >= 0) { self.opened(); return YES; }
    return NO;
}
- (NSMenu *)menuOf:(NSInteger)row { return row >= 0 && row < (NSInteger)_count && self.menuFor ? self.menuFor(row) : nil; }
- (void)clicked:(id)sender { if (_table.clickedRow >= 0 && self.pressed) self.pressed(_table.clickedRow); }
- (void)doubleClicked:(id)sender { if (_table.clickedRow >= 0 && self.opened) self.opened(); }

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _count; }
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)row { return self.heightOf ? self.heightOf(row) : t.rowHeight; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row { return nil; }
- (NSTableRowView *)tableView:(NSTableView *)t rowViewForRow:(NSInteger)row {
    MGGitRowView *v = [t makeViewWithIdentifier:@"row" owner:nil];
    if (!v) { v = [MGGitRowView new]; v.identifier = @"row"; v.list = self; }
    v.toolTip = self.tip ? self.tip(row) : nil;
    v.needsDisplay = YES;
    return v;
}
- (void)setMoved:(void (^)(NSUInteger, NSUInteger))moved {
    _moved = [moved copy];
    [_table registerForDraggedTypes:moved ? @[RowType] : @[]];
    [_table setDraggingSourceOperationMask:NSDragOperationMove forLocal:YES];
}
- (id<NSPasteboardWriting>)tableView:(NSTableView *)t pasteboardWriterForRow:(NSInteger)row {
    if (!self.moved) return nil;
    NSPasteboardItem *item = [NSPasteboardItem new];
    [item setString:@(row).stringValue forType:RowType];
    return item;
}
- (NSDragOperation)tableView:(NSTableView *)t validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)how {
    if (info.draggingSource != t) return NSDragOperationNone;
    [t setDropRow:row dropOperation:NSTableViewDropAbove];
    return NSDragOperationMove;
}
- (BOOL)tableView:(NSTableView *)t acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)how {
    NSInteger from = [info.draggingPasteboard stringForType:RowType].integerValue;
    if (info.draggingSource != t || !self.moved) return NO;
    if (row > from) row--;
    if (row != from) self.moved(from, row);
    return YES;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n { if (!_quiet && self.chosen) self.chosen(); }
@end
