#import "MGCode.h"
#import "MGGitViews.h"
#import "MGLocalization.h"

@class MGCodeText;
@interface MGCode ()
- (void)drawLineIn:(NSRect)dirty;
- (void)newLine;
- (BOOL)indentLines:(BOOL)deeper;
- (void)insertStep;
- (BOOL)closes:(NSString *)bracket;
- (void)paint;
@property (readonly) NSRange lineShown;
@end

static const CGFloat MGCodeSpacing = 1.15;

@implementation MGCodeBand
+ (instancetype)band:(NSRange)range color:(NSColor *)color { MGCodeBand *b = [self new]; b->_range = range; b->_color = color; return b; }
@end

#pragma mark Text view

/// The rest of a long line starts under its text, not at the left edge.
@interface MGCodeSetter : NSATSTypesetter
@end
@implementation MGCodeSetter { NSUInteger _paragraph; CGFloat _indent; }
- (void)getLineFragmentRect:(NSRectPointer)line usedRect:(NSRectPointer)used remainingRect:(NSRectPointer)rest forStartingGlyphAtIndex:(NSUInteger)glyph proposedRect:(NSRect)proposed
                lineSpacing:(CGFloat)spacing paragraphSpacingBefore:(CGFloat)before paragraphSpacingAfter:(CGFloat)after {
    NSRange r = self.paragraphCharacterRange;
    CGFloat width = self.currentTextContainer.size.width;   // the proposed one is endless, also when lines are wrapped
    if (width < 100000 && [self.layoutManager characterIndexForGlyphAtIndex:glyph] > r.location) {
        if (_paragraph != r.location || !_indent) {
            NSString *text = self.attributedString.string;
            NSUInteger columns = 0;
            for (NSUInteger i = r.location; i < NSMaxRange(r) && columns < 200; i++) {
                unichar c = [text characterAtIndex:i];
                if (c == '\t') columns = (columns / 4 + 1) * 4; else if (c == ' ') columns++; else break;
            }
            _paragraph = r.location;
            _indent = (columns + 2) * self.currentParagraphStyle.defaultTabInterval / 4;
        }
        CGFloat indent = MIN(_indent, width / 2);
        proposed.origin.x += indent;
        proposed.size.width -= indent;
    } else _indent = 0;
    [super getLineFragmentRect:line usedRect:used remainingRect:rest forStartingGlyphAtIndex:glyph proposedRect:proposed lineSpacing:spacing paragraphSpacingBefore:before paragraphSpacingAfter:after];
}
@end
/// Shows spaces, tabs and line ends when asked to.
@interface MGCodeLayout : NSLayoutManager
@property BOOL invisibles;
@end
@implementation MGCodeLayout
- (void)drawGlyphsForGlyphRange:(NSRange)glyphs atPoint:(NSPoint)origin {
    if (self.invisibles) {
        NSString *text = self.textStorage.string;
        NSRange chars = [self characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
        NSFont *font = self.textStorage.length ? [self.textStorage attribute:NSFontAttributeName atIndex:0 effectiveRange:NULL] : nil;
        NSDictionary *look = @{ NSFontAttributeName: font ?: [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular], NSForegroundColorAttributeName: MGFade(MGTheme.current.dim, 0.7) };
        for (NSUInteger i = chars.location; i < NSMaxRange(chars); i++) {
            unichar c = [text characterAtIndex:i];
            NSString *sign = c == ' ' ? @"·" : c == '\t' ? @"→" : c == '\n' ? @"¬" : c == 0xA0 ? @"⍽" : nil;
            if (!sign) continue;
            NSUInteger g = [self glyphIndexForCharacterAtIndex:i];
            NSRect line = [self lineFragmentRectForGlyphAtIndex:g effectiveRange:NULL];
            [sign drawAtPoint:NSMakePoint(origin.x + line.origin.x + [self locationForGlyphAtIndex:g].x, origin.y + line.origin.y) withAttributes:look];
        }
    }
    [super drawGlyphsForGlyphRange:glyphs atPoint:origin];
}
@end

@interface MGCodeText : NSTextView
@property (weak) MGCode *code;
@end
@implementation MGCodeText
- (void)drawViewBackgroundInRect:(NSRect)rect { [super drawViewBackgroundInRect:rect]; [self.code drawLineIn:rect]; }
- (void)insertNewline:(id)sender { if (self.editable) [self.code newLine]; }
- (void)insertTab:(id)sender { if (self.editable && ![self.code indentLines:YES]) [self.code insertStep]; }
- (void)insertBacktab:(id)sender { if (self.editable) [self.code indentLines:NO]; }
- (void)insertText:(id)text replacementRange:(NSRange)range {
    if (range.location == NSNotFound && [text isKindOfClass:NSString.class] && [text length] == 1 && [self.code closes:text]) return;
    [super insertText:text replacementRange:range];
}
/// Reading: the arrows scroll, there is no insertion point that could move.
- (void)moveUp:(id)sender { if (self.editable) [super moveUp:sender]; else [self scrollLineUp:sender]; }
- (void)moveDown:(id)sender { if (self.editable) [super moveDown:sender]; else [self scrollLineDown:sender]; }
- (void)setSelectedRanges:(NSArray<NSValue *> *)ranges affinity:(NSSelectionAffinity)affinity stillSelecting:(BOOL)still {
    [super setSelectedRanges:ranges affinity:affinity stillSelecting:still];
    self.needsDisplay = YES;   // the current line
}
@end

#pragma mark Numbers

@interface MGNumbers : NSView
@property (weak) MGCode *code;
- (CGFloat)width;
/// The part of it that has the people.
- (CGFloat)peopleWidth;
/// What the tooltip says there.
- (NSString *)personAt:(NSUInteger)line;
@end
@implementation MGNumbers { NSUInteger _from; }
- (BOOL)isFlipped { return YES; }
- (BOOL)isOpaque { return YES; }
- (NSDictionary *)look:(BOOL)current {
    return @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:self.code.size - 1 weight:current ? NSFontWeightSemibold : NSFontWeightRegular],
              NSForegroundColorAttributeName: current ? MGTheme.current.text : MGTheme.current.dim };
}
- (CGFloat)width {
    NSUInteger digits = 2;
    for (NSUInteger n = self.code.lines.count; n > 99; n /= 10) digits++;
    return (self.code.numbers ? ceil([@"0" sizeWithAttributes:[self look:YES]].width * digits) + 24 : 1) + self.peopleWidth;
}

#pragma mark People

enum { PeopleGap = 10, PeopleBar = 3 };
- (NSDictionary *)peopleLook { return @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:MAX(9, self.code.size - 2) weight:NSFontWeightRegular], NSForegroundColorAttributeName: MGTheme.current.dim }; }
- (NSDictionary *)initialsLook:(NSColor *)color { return @{ NSFontAttributeName: [NSFont systemFontOfSize:MAX(9, self.code.size - 2) weight:NSFontWeightSemibold], NSForegroundColorAttributeName: color }; }
/// Only the day, always equally wide.
static NSString *Day(time_t time) {
    static NSDateFormatter *day;
    static NSString *language;
    if (![language isEqualToString:MGLanguage.current]) {
        language = MGLanguage.current;
        day = [NSDateFormatter new];
        day.locale = [NSLocale localeWithLocaleIdentifier:language];
        [day setLocalizedDateFormatFromTemplate:@"ddMMyyyy"];
    }
    return [day stringFromDate:[NSDate dateWithTimeIntervalSince1970:time]];
}
- (CGFloat)initialsWidth { return ceil([@"WW" sizeWithAttributes:[self initialsLook:NSColor.textColor]].width); }
- (CGFloat)peopleWidth { return self.code.people ? PeopleBar + PeopleGap + self.initialsWidth + 6 + ceil([Day(0) sizeWithAttributes:self.peopleLook].width) + PeopleGap : 0; }
- (NSString *)personAt:(NSUInteger)line {
    MGGitCommit *c = [self.code.people commitOf:line];
    if (c) return [NSString stringWithFormat:@"%@\n%@, %@", c.subject, c.author, MGGitWhen(c.time)];
    return line < self.code.people.count ? L(@"Not committed yet") : nil;
}
/// A bar in the colour of the person along all lines, the words only where another commit begins.
- (void)drawPeople:(CGFloat)base {
    MGGitBlame *people = self.code.people;
    MGTheme *theme = MGTheme.current;
    CGFloat faded = self.code.peopleAreOld ? 0.35 : 1;
    __block MGGitCommit *before;
    __block BOOL first = YES;
    [self visible:^(NSUInteger line, NSRect row, NSRect all) {
        if (line >= people.count) return;
        MGGitCommit *c = [people commitOf:line];
        NSColor *color = c ? [theme lane:[MGGitPerson colorOf:c.mail]] : theme.warn;
        [[color colorWithAlphaComponent:faded * (c ? 0.75 : 1)] set];
        NSRectFillUsingOperation(NSMakeRect(4, all.origin.y, PeopleBar, all.size.height), NSCompositingOperationSourceOver);
        if (c && (first || c != before)) {
            NSString *letters = [MGGitPerson initials:c.author];
            NSDictionary *look = [self initialsLook:[color colorWithAlphaComponent:faded]], *plain = self.peopleLook;
            CGFloat left = PeopleBar + PeopleGap;
            [letters drawAtPoint:NSMakePoint(left, row.origin.y + base - [look[NSFontAttributeName] ascender]) withAttributes:look];
            NSMutableDictionary *pale = [plain mutableCopy];
            pale[NSForegroundColorAttributeName] = [theme.dim colorWithAlphaComponent:theme.dim.alphaComponent * faded];
            [Day(c.time) drawAtPoint:NSMakePoint(left + self.initialsWidth + 6, row.origin.y + base - [plain[NSFontAttributeName] ascender]) withAttributes:pale];
        }
        before = c;
        first = NO;
    }];
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas.copy) [self removeTrackingArea:a];
    if (self.code.people) [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseMoved | NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (BOOL)isOnPeople:(NSEvent *)event { return [self convertPoint:event.locationInWindow fromView:nil].x < self.peopleWidth; }
- (void)mouseMoved:(NSEvent *)event {
    NSUInteger line = [self isOnPeople:event] ? [self lineAt:event] : NSNotFound;
    NSString *tip = line == NSNotFound ? nil : [self personAt:line];
    if (tip != self.toolTip && ![tip isEqualToString:self.toolTip]) self.toolTip = tip;
}
- (void)mouseExited:(NSEvent *)event { self.toolTip = nil; }
- (void)resetCursorRects { if (self.code.people) [self addCursorRect:NSMakeRect(0, 0, self.peopleWidth, self.bounds.size.height) cursor:NSCursor.pointingHandCursor]; }
/// Calls `block` for every line that can be seen, with the place of its first row.
- (void)visible:(void (^)(NSUInteger line, NSRect row, NSRect all))block {
    MGCode *code = self.code;
    NSTextView *view = code.view;
    NSLayoutManager *layout = view.layoutManager;
    CGFloat top = [self convertPoint:NSZeroPoint fromView:view].y + view.textContainerOrigin.y;
    NSRange glyphs = [layout glyphRangeForBoundingRect:view.visibleRect inTextContainer:view.textContainer];
    NSRange chars = [layout characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    NSUInteger length = code.text.length, last = [code.lines lineAt:NSMaxRange(chars)];
    for (NSUInteger line = [code.lines lineAt:chars.location]; line <= last; line++) {
        NSRange r = [code.lines rangeOf:line];
        NSRect row, all;
        if (r.location >= length) row = all = layout.extraLineFragmentRect;
        else {
            row = [layout lineFragmentRectForGlyphAtIndex:[layout glyphIndexForCharacterAtIndex:r.location] effectiveRange:NULL];
            NSUInteger end = MIN(MAX(NSMaxRange(r), r.location + 1), length) - 1;
            all = NSUnionRect(row, [layout lineFragmentRectForGlyphAtIndex:[layout glyphIndexForCharacterAtIndex:end] effectiveRange:NULL]);
        }
        if (row.size.height > 0) block(line, NSOffsetRect(row, 0, top), NSOffsetRect(all, 0, top));
    }
}
- (void)drawRect:(NSRect)dirty {
    [MGTheme.current.background set];
    NSRectFill(self.bounds);
    NSDictionary *plain = [self look:NO], *strong = [self look:YES];
    NSUInteger here = self.code.numberOf ? NSNotFound : [self.code.lines lineAt:self.code.lineShown.location];
    CGFloat right = self.bounds.size.width - 12;
    // On the same base line as the text.
    NSFont *font = [NSFont monospacedSystemFontOfSize:self.code.size weight:NSFontWeightRegular];
    CGFloat height = [self.code.view.layoutManager defaultLineHeightForFont:font] * MGCodeSpacing, base = height + font.descender - font.leading;
    [self visible:^(NSUInteger line, NSRect row, NSRect all) {
        if (line == here) { [MGTheme.current.stripe set]; NSRectFillUsingOperation(NSMakeRect(0, all.origin.y, self.bounds.size.width, all.size.height), NSCompositingOperationSourceOver); }
        if (!self.code.numbers) return;
        NSUInteger shown = self.code.numberOf ? self.code.numberOf(line) : line + 1;
        if (!shown) return;
        NSString *number = @(shown).stringValue;
        NSDictionary *look = line == here ? strong : plain;
        NSSize size = [number sizeWithAttributes:look];
        [number drawAtPoint:NSMakePoint(right - size.width, row.origin.y + base - [look[NSFontAttributeName] ascender]) withAttributes:look];
    }];
    if (self.code.people) [self drawPeople:base];
    [MGTheme.current.border set];
    NSRectFillUsingOperation(NSMakeRect(self.bounds.size.width - 1, 0, 1, self.bounds.size.height), NSCompositingOperationSourceOver);
}
- (NSUInteger)lineAt:(NSEvent *)event {
    CGFloat y = [self convertPoint:event.locationInWindow fromView:nil].y;
    __block NSUInteger found = NSNotFound;
    [self visible:^(NSUInteger line, NSRect row, NSRect all) { if (found == NSNotFound || y >= all.origin.y) found = line; }];
    return found;
}
/// A click selects the line, dragging selects more.
- (void)select:(NSEvent *)event first:(BOOL)first {
    NSUInteger line = [self lineAt:event];
    if (line == NSNotFound) return;
    MGLines *lines = self.code.lines;
    if (first) _from = event.modifierFlags & NSEventModifierFlagShift ? [lines lineAt:self.code.view.selectedRange.location] : line;
    NSUInteger a = MIN(_from, line), b = MAX(_from, line), start = [lines startOf:a];
    self.code.view.selectedRange = NSMakeRange(start, [lines startOf:b + 1] - start);
    [self.window makeFirstResponder:self.code.view];
}
- (void)mouseDown:(NSEvent *)event {
    if (![self isOnPeople:event]) { [self select:event first:YES]; return; }
    _from = NSNotFound;
    NSUInteger line = [self lineAt:event];
    MGGitCommit *c = line == NSNotFound ? nil : [self.code.people commitOf:line];
    if (c && self.code.person) self.code.person(c);
}
- (void)mouseDragged:(NSEvent *)event { if (_from == NSNotFound) return; [self.code.view autoscroll:event]; [self select:event first:NO]; }
- (BOOL)isAccessibilityElement { return NO; }
@end

#pragma mark Marks beside the scroll bar

@interface MGMarks : NSView
@property (weak) MGCode *code;
@end
@implementation MGMarks
- (BOOL)isFlipped { return YES; }
- (NSView *)hitTest:(NSPoint)p { return nil; }
- (void)drawRect:(NSRect)dirty {
    MGRanges *found = self.code.found.count ? self.code.found : self.code.same;
    MGLines *lines = self.code.lines;
    CGFloat height = self.bounds.size.height;
    if (!found.count || height < 1) return;
    [(self.code.found.count ? MGTheme.current.warn : MGTheme.current.accent) set];
    // Asks for every point of the height instead of going through what may be a million places.
    NSUInteger rows = (NSUInteger)(height / 2), before = NSNotFound;
    for (NSUInteger y = 0; y < rows; y++) {
        NSUInteger from = [lines startOf:lines.count * y / rows], to = MAX([lines startOf:lines.count * (y + 1) / rows], from + 1);
        if (lines.count < rows) { NSUInteger line = lines.count * y / rows; if (line == before) continue; before = line; to = NSMaxRange([lines rangeOf:line]) + 1; }
        NSUInteger i = [found indexAfter:from];
        if (i < found.count && found.list[i].location < to) NSRectFill(NSMakeRect(0, y * 2, self.bounds.size.width, 2));
    }
}
- (BOOL)isAccessibilityElement { return NO; }
@end

#pragma mark Everything together

enum { LongLine = 20000 };   // such a line is coloured only where it can be seen

@implementation MGCode {
    NSScrollView *_scroll;
    MGCodeText *_view;
    MGCodeLayout *_layout;
    MGNumbers *_numbersView;
    MGMarks *_marks;
    NSMutableIndexSet *_painted;          // lines that have their colours
    MGPieces _pieces;
    NSColor *_roles[MGRoles];
    NSUInteger _current;
    NSRange _scope, _pair[2];
    NSUInteger _turn;                     // of the search for the selected word
    BOOL _changing;
    NSUndoManager *_undo;
}

- (instancetype)initWithText:(NSString *)text syntax:(MGSyntax *)syntax editable:(BOOL)editable {
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 800, 500)])) return nil;
    MGTheme *theme = MGTheme.current;
    _size = NSFont.systemFontSize - 1;
    _numbers = _colors = _wraps = YES;
    _current = NSNotFound;
    _painted = [NSMutableIndexSet indexSet];
    _lines = [[MGLines alloc] initWithText:text];
    _lines.syntax = _syntax = syntax;
    for (MGRole r = 0; r < MGRoles; r++) _roles[r] = [theme colorForRole:r];

    // The older text system of macOS: it lays out only what is seen, also in the middle of a long text, and colours without touching the text.
    NSTextStorage *storage = [NSTextStorage new];
    _layout = [MGCodeLayout new];
    _layout.allowsNonContiguousLayout = YES;
    _layout.typesetter = [MGCodeSetter new];
    [storage addLayoutManager:_layout];
    NSTextContainer *container = [[NSTextContainer alloc] initWithContainerSize:NSMakeSize(800, CGFLOAT_MAX)];
    container.widthTracksTextView = YES;
    [_layout addTextContainer:container];
    _view = [[MGCodeText alloc] initWithFrame:NSMakeRect(0, 0, 800, 500) textContainer:container];
    _view.code = self;
    _view.minSize = NSZeroSize;
    _view.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _view.verticallyResizable = YES;
    _view.autoresizingMask = NSViewWidthSizable;
    _view.richText = NO;
    _view.textContainerInset = NSMakeSize(4, 6);
    _view.automaticQuoteSubstitutionEnabled = _view.automaticDashSubstitutionEnabled = NO;
    _view.automaticTextReplacementEnabled = _view.automaticSpellingCorrectionEnabled = _view.continuousSpellCheckingEnabled = NO;
    _view.automaticLinkDetectionEnabled = _view.automaticDataDetectionEnabled = _view.smartInsertDeleteEnabled = NO;
    if (@available(macOS 14, *)) _view.inlinePredictionType = NSTextInputTraitTypeNo;
    _view.textColor = _view.insertionPointColor = theme.text;
    _view.backgroundColor = theme.background;
    NSColor *letters, *ground = [theme selection:&letters];
    _view.selectedTextAttributes = @{ NSBackgroundColorAttributeName: ground, NSForegroundColorAttributeName: letters };
    _view.delegate = self;
    [storage replaceCharactersInRange:NSMakeRange(0, 0) withString:text];
    [self dress:NSMakeRange(0, storage.length)];
    storage.delegate = self;
    _view.selectedRange = NSMakeRange(0, 0);

    _scroll = [[NSScrollView alloc] initWithFrame:self.bounds];
    _scroll.hasVerticalScroller = YES;
    _scroll.drawsBackground = YES;
    _scroll.backgroundColor = theme.background;
    _scroll.documentView = _view;
    _scroll.contentView.postsBoundsChangedNotifications = YES;
    _numbersView = [MGNumbers new];
    _numbersView.code = self;
    _numbersView.clipsToBounds = YES;
    _marks = [MGMarks new];
    _marks.code = self;
    self.subviews = @[_scroll, _numbersView, _marks];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:_scroll.contentView];
    self.editable = editable;
    return self;
}
- (void)dealloc { free(_pieces.list); }

- (NSTextView *)view { return _view; }
- (NSScrollView *)scroll { return _scroll; }
- (void)setBands:(NSArray<MGCodeBand *> *)bands { _bands = [bands copy]; _view.needsDisplay = YES; }
- (NSString *)text { return _view.textStorage.string; }
- (BOOL)isFlipped { return YES; }

- (void)layout {
    [super layout];
    BOOL shown = _numbers || _people;
    CGFloat side = shown ? _numbersView.width : 0;
    _numbersView.hidden = !shown;
    _numbersView.frame = NSMakeRect(0, 0, side, self.bounds.size.height);
    _scroll.frame = NSMakeRect(side, 0, self.bounds.size.width - side, self.bounds.size.height);
    _marks.frame = NSMakeRect(self.bounds.size.width - 5, 0, 5, self.bounds.size.height);
    [self paint];
}

- (void)scrolled:(NSNotification *)n { _numbersView.needsDisplay = YES; [self paint]; }

#pragma mark Look

- (NSDictionary *)base {
    NSFont *font = [NSFont monospacedSystemFontOfSize:_size weight:NSFontWeightRegular];
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.tabStops = @[];
    style.defaultTabInterval = [@"    " sizeWithAttributes:@{ NSFontAttributeName: font }].width;
    style.lineHeightMultiple = MGCodeSpacing;
    return @{ NSFontAttributeName: font, NSForegroundColorAttributeName: MGTheme.current.text, NSParagraphStyleAttributeName: style };
}
- (void)dress:(NSRange)range {
    NSDictionary *base = [self base];
    _view.typingAttributes = base;
    _view.defaultParagraphStyle = base[NSParagraphStyleAttributeName];
    if (range.length) [_view.textStorage setAttributes:base range:range];
}

- (void)setSize:(CGFloat)size {
    size = MIN(36, MAX(8, size));
    if (size == _size) return;
    NSUInteger top = self.firstVisible;
    _size = size;
    [self dress:NSMakeRange(0, self.text.length)];
    [self scrollToTop:top];
    [self refresh];
}
- (void)setNumbers:(BOOL)on { _numbers = on; [self refresh]; }
- (void)setPeople:(MGGitBlame *)people {
    BOOL same = !people == !_people;
    _people = people;
    if (same) { _numbersView.needsDisplay = YES; return; }
    [self refresh];
    [self layoutSubtreeIfNeeded];
    [_numbersView updateTrackingAreas];
    [self.window invalidateCursorRectsForView:_numbersView];
}
- (void)setPeopleAreOld:(BOOL)old { if (old != _peopleAreOld) { _peopleAreOld = old; _numbersView.needsDisplay = YES; } }
- (void)setColors:(BOOL)on { _colors = on; [self refresh]; }
- (void)setSyntax:(MGSyntax *)syntax { _syntax = _lines.syntax = syntax; [self refresh]; }
- (void)setInvisibles:(BOOL)on { _invisibles = _layout.invisibles = on; _view.needsDisplay = YES; }
- (void)setEditable:(BOOL)on { _editable = _view.editable = _view.allowsUndo = on; [self pairs]; }

- (void)setWraps:(BOOL)on {
    if (on == _wraps) return;
    NSUInteger top = self.firstVisible;
    _wraps = on;
    _scroll.hasHorizontalScroller = !on;
    _view.horizontallyResizable = !on;
    _view.autoresizingMask = on ? NSViewWidthSizable : NSViewNotSizable;
    _view.textContainer.widthTracksTextView = on;
    _view.textContainer.containerSize = NSMakeSize(on ? _scroll.contentSize.width : CGFLOAT_MAX, CGFLOAT_MAX);
    if (on) [_view setFrameSize:NSMakeSize(_scroll.contentSize.width, _view.frame.size.height)];
    [self scrollToTop:top];
    [self refresh];
}

/// The first character that can be seen.
- (NSUInteger)firstVisible {
    NSRange glyphs = [_layout glyphRangeForBoundingRect:_view.visibleRect inTextContainer:_view.textContainer];
    return _view.visibleRect.origin.y < 1 ? 0 : [_layout characterIndexForGlyphAtIndex:glyphs.location];
}
- (void)scrollToTop:(NSUInteger)character {
    if (!character || character >= self.text.length) { [_view scrollPoint:NSZeroPoint]; return; }
    NSRect line = [_layout lineFragmentRectForGlyphAtIndex:[_layout glyphIndexForCharacterAtIndex:character] effectiveRange:NULL];
    [_view scrollPoint:NSMakePoint(0, line.origin.y + _view.textContainerOrigin.y)];
}

/// Paints everything that can be seen again.
- (void)refresh {
    [_painted removeAllIndexes];
    self.needsLayout = _view.needsDisplay = _numbersView.needsDisplay = _marks.needsDisplay = YES;
    [self paint];
}

- (NSRange)lineShown { return [_lines rangeOf:[_lines lineAt:MIN(_view.selectedRange.location, self.text.length)]]; }

- (void)drawBandsIn:(NSRect)dirty {
    if (!_bands.count) return;
    CGFloat top = _view.textContainerOrigin.y;
    NSRange seen = [_layout characterRangeForGlyphRange:[_layout glyphRangeForBoundingRect:NSOffsetRect(dirty, 0, -top) inTextContainer:_view.textContainer] actualGlyphRange:NULL];
    NSUInteger length = self.text.length;
    for (MGCodeBand *band in _bands) {
        NSRange r = band.range;
        if (NSMaxRange(r) > length || r.location > NSMaxRange(seen) || NSMaxRange(r) < seen.location) continue;
        NSRange part = NSIntersectionRange(r, seen);
        NSRect box = !r.length ? r.location >= length ? _layout.extraLineFragmentRect : [_layout lineFragmentRectForGlyphAtIndex:[_layout glyphIndexForCharacterAtIndex:r.location] effectiveRange:NULL]
            : !part.length ? NSZeroRect : [_layout boundingRectForGlyphRange:[_layout glyphRangeForCharacterRange:part actualCharacterRange:NULL] inTextContainer:_view.textContainer];
        if (r.length && box.size.height <= 0) continue;
        [band.color set];
        NSRectFillUsingOperation(NSMakeRect(0, box.origin.y + top - (r.length ? 0 : 1), _view.bounds.size.width, r.length ? box.size.height : 2), NSCompositingOperationSourceOver);
    }
}
- (void)drawLineIn:(NSRect)dirty {
    if (!self.numberOf) [self drawHereIn:dirty];
    [self drawBandsIn:dirty];
}
/// The line with the cursor.
- (void)drawHereIn:(NSRect)dirty {
    if (_view.selectedRange.length && NSMaxRange(_view.selectedRange) > NSMaxRange(self.lineShown)) return;   // several lines
    NSRange r = self.lineShown;
    NSRect box;
    if (r.location >= self.text.length) box = _layout.extraLineFragmentRect;
    else {
        r.length = MAX(r.length, 1u);
        box = [_layout boundingRectForGlyphRange:[_layout glyphRangeForCharacterRange:r actualCharacterRange:NULL] inTextContainer:_view.textContainer];
    }
    if (box.size.height <= 0) return;
    box = NSMakeRect(0, box.origin.y + _view.textContainerOrigin.y, _view.bounds.size.width, box.size.height);
    [MGTheme.current.stripe set];
    NSRectFillUsingOperation(NSIntersectionRect(box, dirty), NSCompositingOperationSourceOver);
}

#pragma mark Colours

- (void)paint {
    NSUInteger length = self.text.length;
    if (!length || !self.window) return;
    NSRect seen = NSInsetRect(_view.visibleRect, 0, -_view.visibleRect.size.height / 3);
    NSRange chars = [_layout characterRangeForGlyphRange:[_layout glyphRangeForBoundingRect:seen inTextContainer:_view.textContainer] actualGlyphRange:NULL];
    NSUInteger last = [_lines lineAt:MIN(NSMaxRange(chars), length)];
    for (NSUInteger line = [_lines lineAt:chars.location]; line <= last; line++) {
        if ([_painted containsIndex:line]) continue;
        NSRange r = [_lines rangeOf:line], part = r.length > LongLine ? NSIntersectionRange(r, chars) : r;
        if (r.length <= LongLine) [_painted addIndex:line];
        if (part.length) [self paint:part line:r number:line];
    }
}

static NSRange Within(NSRange a, NSRange b) { NSRange r = NSIntersectionRange(a, b); return r.length ? r : NSMakeRange(b.location, 0); }

- (void)paint:(NSRange)part line:(NSRange)line number:(NSUInteger)number {
    [_layout setTemporaryAttributes:@{} forCharacterRange:part];
    if (_colors && _syntax) {
        [_lines pieces:&_pieces ofLine:number in:self.text];
        for (NSUInteger i = 0; i < _pieces.count; i++) {
            NSRange r = Within(NSMakeRange(line.location + _pieces.list[i].start, _pieces.list[i].length), part);
            if (r.length) [_layout addTemporaryAttribute:NSForegroundColorAttributeName value:_roles[_pieces.list[i].role] forCharacterRange:r];
        }
    }
    MGTheme *theme = MGTheme.current;
    [self ground:MGFade(theme.accent, 0.12) letters:nil in:Within(_scope, part)];
    if (!_found.count) [self places:_same ground:MGFade(theme.accent, 0.25) in:part];
    [self places:_found ground:MGFade(theme.warn, 0.26) in:part];
    if (_current < _found.count) {
        NSColor *letters, *ground = [theme selection:&letters];
        [self ground:ground letters:letters in:Within(_found.list[_current], part)];
    }
    for (int i = 0; i < 2; i++) [self ground:MGFade(theme.accent, 0.35) letters:theme.text in:Within(_pair[i], part)];
}
- (void)places:(MGRanges *)places ground:(NSColor *)ground in:(NSRange)part {
    for (NSUInteger i = [places indexAfter:part.location]; i < places.count && places.list[i].location < NSMaxRange(part); i++)
        [self ground:ground letters:MGTheme.current.text in:Within(places.list[i], part)];   // plain letters: not every colour of the code can be read on it
}
- (void)ground:(NSColor *)ground letters:(NSColor *)letters in:(NSRange)r {
    if (!r.length) return;
    [_layout addTemporaryAttribute:NSBackgroundColorAttributeName value:ground forCharacterRange:r];
    if (letters) [_layout addTemporaryAttribute:NSForegroundColorAttributeName value:letters forCharacterRange:r];
}

- (void)mark:(MGRanges *)found current:(NSUInteger)current scope:(NSRange)scope {
    _found = found; _current = current; _scope = scope;
    [self refresh];
}

#pragma mark Changes

- (void)textStorage:(NSTextStorage *)storage didProcessEditing:(NSTextStorageEditActions)what range:(NSRange)range changeInLength:(NSInteger)delta {
    if (!(what & NSTextStorageEditedCharacters)) return;
    NSUInteger before = _lines.count;
    [_lines changed:storage.string at:range.location length:(NSUInteger)((NSInteger)range.length - delta) to:range.length];
    NSUInteger first = [_lines lineAt:range.location];
    [_painted removeIndexesInRange:NSMakeRange(first, NSNotFound - 1 - first)];
    if (self.edited) self.edited(range.location, range.length, delta);
    if (_lines.count != before) self.needsLayout = YES;
}

/// Undo belongs to this text only, and goes with it.
- (NSUndoManager *)undoManagerForTextView:(NSTextView *)view { return _undo ?: (_undo = [NSUndoManager new]); }

- (void)textDidChange:(NSNotification *)n {
    if (_changing) return;   // once, after the whole change
    _same = nil;
    [self pairs];
    [self refresh];
    if (self.changed) self.changed();
}

- (void)textViewDidChangeSelection:(NSNotification *)n {
    if (_changing) return;
    _numbersView.needsDisplay = YES;
    [self findSame];
    [self pairs];
    if (self.moved) self.moved();
}

- (void)change:(NSRange)range to:(NSString *)text select:(NSRange)selection name:(NSString *)name {
    // Only what really differs is changed, so a tidy file costs nothing and Undo remembers little.
    NSString *old = [self.text substringWithRange:range];
    NSUInteger n = old.length, m = text.length, a = 0, b = 0;
    while (a < n && a < m && [old characterAtIndex:a] == [text characterAtIndex:a]) a++;
    while (b < n - a && b < m - a && [old characterAtIndex:n - 1 - b] == [text characterAtIndex:m - 1 - b]) b++;
    if (a && a < MAX(n, m) && CFStringIsSurrogateHighCharacter([text characterAtIndex:a - 1])) a--;                 // never half a character
    if (b && b < MIN(n, m) && CFStringIsSurrogateLowCharacter([text characterAtIndex:m - b])) b--;
    range = NSMakeRange(range.location + a, n - a - b);
    text = [text substringWithRange:NSMakeRange(a, m - a - b)];
    [_view breakUndoCoalescing];
    if (range.length || text.length) {
        if (![_view shouldChangeTextInRange:range replacementString:text]) return;
        _changing = YES;
        [_view.textStorage beginEditing];
        [_view.textStorage replaceCharactersInRange:range withString:text];
        [_view.textStorage setAttributes:[self base] range:NSMakeRange(range.location, text.length)];
        [_view.textStorage endEditing];
        _changing = NO;
        [_view didChangeText];
        if (name) [_view.undoManager setActionName:name];
        [_view breakUndoCoalescing];
    }
    NSUInteger length = self.text.length;
    selection.location = MIN(selection.location, length);
    selection.length = MIN(selection.length, length - selection.location);
    _view.selectedRange = selection;
}

- (BOOL)changeLines:(NSString *(^)(NSString *))change everything:(BOOL)everything name:(NSString *)name {
    NSRange selected = _view.selectedRange, r = [_lines wholeLines:selected];
    BOOL all = everything && !selected.length;
    if (all) {
        r = NSMakeRange(0, self.text.length);
        if (r.length && [self.text characterAtIndex:r.length - 1] == '\n') r.length--;   // the last line keeps its end
    }
    NSString *old = [self.text substringWithRange:r], *new = change(old);
    if (!new || [new isEqualToString:old]) return NO;
    NSUInteger line = [_lines lineAt:selected.location];
    [self change:r to:new select:NSMakeRange(r.location, new.length) name:name];
    if (all) _view.selectedRange = NSMakeRange([_lines startOf:MIN(line, _lines.count - 1)], 0);
    return YES;
}

- (BOOL)indentLines:(BOOL)deeper {
    NSRange selected = _view.selectedRange, r = [_lines wholeLines:selected];
    if (deeper && [_lines lineAt:selected.location] == [_lines lineAt:NSMaxRange(selected)]) return NO;
    NSString *old = [self.text substringWithRange:r], *step = self.step ?: @"    ";
    NSString *new = deeper ? [MGText indent:old by:step] : [MGText outdent:old width:[step isEqualToString:@"\t"] ? 4 : step.length];
    NSRange after = NSMakeRange(r.location, new.length);
    if (!selected.length) after = NSMakeRange(MAX((NSInteger)r.location, (NSInteger)selected.location - (NSInteger)(old.length - new.length)), 0);
    [self change:r to:new select:after name:deeper ? L(@"Indent") : L(@"Outdent")];
    return YES;
}

- (void)insertStep {
    NSString *step = self.step ?: @"    ";
    NSUInteger at = _view.selectedRange.location, column = at - [_lines startOf:[_lines lineAt:at]];
    if (![step isEqualToString:@"\t"]) step = [step substringToIndex:step.length - column % step.length];
    [_view insertText:step replacementRange:_view.selectedRange];
}

/// The new line starts where the old one does, one step deeper after an opening bracket.
- (void)newLine {
    NSRange selected = _view.selectedRange;
    NSUInteger start = [_lines startOf:[_lines lineAt:selected.location]], i = start;
    NSString *text = self.text, *opening = _syntax.indentAfter ?: @"";
    while (i < selected.location && ([text characterAtIndex:i] == ' ' || [text characterAtIndex:i] == '\t')) i++;
    NSString *lead = [text substringWithRange:NSMakeRange(start, i - start)];
    NSUInteger before = selected.location;
    while (before > i && [text characterAtIndex:before - 1] == ' ') before--;
    unichar last = before > i ? [text characterAtIndex:before - 1] : 0, next = NSMaxRange(selected) < text.length ? [text characterAtIndex:NSMaxRange(selected)] : 0;
    BOOL deeper = last && [opening rangeOfString:[NSString stringWithCharacters:&last length:1]].length;
    BOOL between = deeper && ((last == '{' && next == '}') || (last == '[' && next == ']') || (last == '(' && next == ')'));
    NSString *new = [NSString stringWithFormat:@"\n%@%@", lead, deeper ? self.step ?: @"    " : @""];
    NSUInteger caret = selected.location + new.length;
    if (between) new = [new stringByAppendingFormat:@"\n%@", lead];
    [_view insertText:new replacementRange:selected];
    if (between) _view.selectedRange = NSMakeRange(caret, 0);
    [_view scrollRangeToVisible:_view.selectedRange];
}

/// A closing bracket on a line of its own goes back by one step.
- (BOOL)closes:(NSString *)bracket {
    if (!_editable || _view.selectedRange.length || ![@"}])" containsString:bracket] || !_syntax.indentAfter) return NO;
    NSUInteger at = _view.selectedRange.location, start = [_lines startOf:[_lines lineAt:at]];
    NSString *lead = [self.text substringWithRange:NSMakeRange(start, at - start)], *step = self.step ?: @"    ";
    if (!lead.length || [lead stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length || ![lead hasSuffix:step]) return NO;
    [_view insertText:bracket replacementRange:NSMakeRange(at - step.length, step.length)];
    return YES;
}

- (void)duplicateLines {
    NSRange selected = _view.selectedRange, r = [_lines wholeLines:selected];
    NSString *lines = [self.text substringWithRange:r];
    [self change:NSMakeRange(NSMaxRange(r), 0) to:[@"\n" stringByAppendingString:lines] select:NSMakeRange(selected.location + r.length + 1, selected.length) name:L(@"Duplicate Lines")];
    [_view scrollRangeToVisible:_view.selectedRange];
}
- (void)deleteLines {
    NSRange r = [_lines wholeLines:_view.selectedRange];
    if (NSMaxRange(r) < self.text.length) r.length++;
    else if (r.location) { r.location--; r.length++; }
    NSUInteger at = r.location && NSMaxRange(r) == self.text.length ? [_lines startOf:[_lines lineAt:r.location]] : r.location;
    [self change:r to:@"" select:NSMakeRange(at, 0) name:L(@"Delete Lines")];
}
- (void)moveLines:(NSInteger)direction {
    NSRange selected = _view.selectedRange, r = [_lines wholeLines:selected];
    NSUInteger first = [_lines lineAt:r.location], last = [_lines lineAt:NSMaxRange(r)];
    if (direction < 0 ? !first : last + 1 >= _lines.count) return;
    NSRange other = [_lines rangeOf:direction < 0 ? first - 1 : last + 1];
    NSString *mine = [self.text substringWithRange:r], *theirs = [self.text substringWithRange:other];
    NSInteger shift = direction < 0 ? -(NSInteger)other.length - 1 : (NSInteger)other.length + 1;
    selected.location = (NSUInteger)((NSInteger)selected.location + shift);
    [self change:NSUnionRange(r, other) to:direction < 0 ? [NSString stringWithFormat:@"%@\n%@", mine, theirs] : [NSString stringWithFormat:@"%@\n%@", theirs, mine]
          select:selected name:L(@"Move Lines")];
    [_view scrollRangeToVisible:_view.selectedRange];
}
- (void)joinLines {
    NSRange r = [_lines wholeLines:_view.selectedRange];
    NSUInteger last = [_lines lineAt:NSMaxRange(r)];
    if (last == [_lines lineAt:r.location]) {   // one line takes the next one
        if (last + 1 >= _lines.count) return;
        r = NSUnionRange(r, [_lines rangeOf:last + 1]);
    }
    NSString *new = [MGText joined:[self.text substringWithRange:r]];
    [self change:r to:new select:NSMakeRange(r.location + new.length, 0) name:L(@"Join Lines")];
}
- (void)toggleComment {
    MGSyntax *s = _syntax;
    if (!s.lineComment && !s.commentOpen) { NSBeep(); return; }
    NSRange selected = _view.selectedRange, r = [_lines wholeLines:selected];
    NSString *old = [self.text substringWithRange:r], *new = [MGText comment:old with:s.lineComment open:s.commentOpen close:s.commentClose];
    NSRange after = NSMakeRange(r.location, new.length);
    if (!selected.length) after = NSMakeRange((NSUInteger)MIN((NSInteger)(r.location + new.length), MAX((NSInteger)r.location, (NSInteger)(selected.location + new.length) - (NSInteger)old.length)), 0);
    [self change:r to:new select:after name:L(@"Comment")];
}
- (void)changeWords:(NSString *(^)(NSString *))change name:(NSString *)name {
    NSRange r = _view.selectedRange;
    if (!r.length && r.location < self.text.length) r = [_view selectionRangeForProposedRange:r granularity:NSSelectByWord];
    if (!r.length) return;
    NSString *new = change([self.text substringWithRange:r]);
    [self change:r to:new select:NSMakeRange(r.location, new.length) name:name];
}

#pragma mark Places

- (void)show:(NSRange)range {
    if (NSMaxRange(range) > self.text.length) return;
    [_layout ensureLayoutForCharacterRange:range];
    NSRect box = [_layout boundingRectForGlyphRange:[_layout glyphRangeForCharacterRange:range actualCharacterRange:NULL] inTextContainer:_view.textContainer];
    box = NSOffsetRect(box, _view.textContainerOrigin.x, _view.textContainerOrigin.y);
    NSRect seen = _view.visibleRect;
    if (NSMinY(box) >= NSMinY(seen) + 10 && NSMaxY(box) <= NSMaxY(seen) - 10 && NSMinX(box) >= NSMinX(seen) && NSMaxX(box) <= NSMaxX(seen)) return;
    // A third from the top, so that there is something to read around it.
    CGFloat x = NSMaxX(box) < seen.size.width ? 0 : NSMinX(box) - seen.size.width / 3;
    [_view scrollPoint:NSMakePoint(_wraps ? 0 : MAX(0, x), MAX(0, NSMinY(box) - seen.size.height / 3))];
    [self paint];
}
- (void)goToLine:(NSUInteger)line column:(NSUInteger)column { [self goToLine:line column:column length:0]; }
- (void)goToLine:(NSUInteger)line column:(NSUInteger)column length:(NSUInteger)length {
    NSRange r = [_lines rangeOf:MIN(line ? line - 1 : 0, _lines.count - 1)];
    NSUInteger at = MIN(column ? column - 1 : 0, r.length);
    _view.selectedRange = NSMakeRange(r.location + at, MIN(length, r.length - at));
    [self show:_view.selectedRange];
}

/// Everywhere the selected word stands. In a long text this happens beside, and an answer that comes too late is dropped.
- (void)findSame {
    NSUInteger turn = ++_turn;
    NSRange r = _view.selectedRange;
    BOOL had = _same.count > 0;
    _same = nil;
    NSString *text = self.text;
    if (r.length > 1 && r.length < 100) {
        NSString *word = [text substringWithRange:r];
        static NSCharacterSet *no;
        if (!no) { NSMutableCharacterSet *s = [NSMutableCharacterSet alphanumericCharacterSet]; [s addCharactersInString:@"_"]; no = s.invertedSet; }
        if (![word rangeOfCharacterFromSet:no].length) {
            __weak MGCode *me = self;
            MGRanges *(^find)(NSString *) = ^(NSString *all) { return [MGText find:word in:all range:NSMakeRange(0, all.length) options:MGFindCase | MGFindWords cancelled:nil error:nil]; };
            if (text.length < 2000000) _same = find(text);
            else {
                NSString *copy = [text copy];
                __block MGRanges *result;
                MGBackground(^{ result = find(copy); }, ^{
                    MGCode *code = me;
                    if (!code || code->_turn != turn) return;
                    code->_same = result;
                    [code refresh];
                    if (code.moved) code.moved();
                });
            }
        }
    }
    if (had || _same.count) [self refresh];
}

/// The bracket that belongs to the one at the insertion point. Brackets in texts and comments do not count.
- (void)pairs {
    NSRange old[2] = { _pair[0], _pair[1] };
    _pair[0] = _pair[1] = NSMakeRange(0, 0);
    NSUInteger at = _view.selectedRange.location;
    if (_editable && !_view.selectedRange.length) for (int side = 0; side < 2 && !_pair[0].length; side++) {
        if (side == 0 && !at) continue;
        NSUInteger place = side ? at : at - 1, other = [self partnerOf:place];
        if (other != NSNotFound) { _pair[0] = NSMakeRange(place, 1); _pair[1] = NSMakeRange(other, 1); }
    }
    if (NSEqualRanges(old[0], _pair[0]) && NSEqualRanges(old[1], _pair[1])) return;
    for (int i = 0; i < 2; i++) {
        if (old[i].length && old[i].location < self.text.length) [_painted removeIndex:[_lines lineAt:old[i].location]];
        if (_pair[i].length) [_painted removeIndex:[_lines lineAt:_pair[i].location]];
    }
    [self paint];
}

- (NSUInteger)partnerOf:(NSUInteger)place {
    static const unichar marks[] = { '(', ')', '[', ']', '{', '}' };
    if (place >= self.text.length) return NSNotFound;
    unichar c = [self.text characterAtIndex:place], partner = 0;
    BOOL forward = NO;
    for (int i = 0; i < 6; i++) if (marks[i] == c) { partner = marks[i ^ 1]; forward = !(i & 1); }
    if (!partner) return NSNotFound;
    NSInteger line = (NSInteger)[_lines lineAt:place], depth = 0;
    for (int many = 0; many < 4000 && line >= 0 && line < (NSInteger)_lines.count; many++, line += forward ? 1 : -1) {
        NSRange r = [_lines rangeOf:(NSUInteger)line];
        if (r.length > LongLine) return NSNotFound;
        unichar s[LongLine];
        [self.text getCharacters:s range:r];
        if (_syntax) {
            [_lines pieces:&_pieces ofLine:(NSUInteger)line in:self.text];
            for (NSUInteger p = 0; p < _pieces.count; p++) if (_pieces.list[p].role == MGRoleString || _pieces.list[p].role == MGRoleComment)
                memset(s + _pieces.list[p].start, 0, _pieces.list[p].length * sizeof(unichar));
        }
        NSInteger i = many ? (forward ? 0 : (NSInteger)r.length - 1) : (NSInteger)(place - r.location);
        if (!many && s[i] != c) return NSNotFound;
        for (; i >= 0 && i < (NSInteger)r.length; i += forward ? 1 : -1) {
            if (s[i] == c) depth++;
            else if (s[i] == partner && !--depth) return r.location + (NSUInteger)i;
        }
    }
    return NSNotFound;
}
@end
