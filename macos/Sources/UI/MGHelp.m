#import "MGHelp.h"
#import "MGIcons.h"
#import <AVFoundation/AVFoundation.h>
#import "MGLocalization.h"
#import "MGSidebar.h"
#import "MGVisuals.h"

static NSAttributedStringKey const Key = @"MGKey", Code = @"MGCode";   // text drawn as a key of the keyboard, or as something to type
enum { Indent = 34, PageWidth = 740, PageMargin = 36, PictureWidth = 720 };

/// The colour of the theme for words: dark or light enough to read on `ground` (4.5 : 1).
static NSColor *MGReadable(NSColor *color, NSColor *ground) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        __block NSColor *result;
        [look performAsCurrentDrawingAppearance:^{
            NSColor *paper = [ground colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            result = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            double back = MGLuminance(paper);
            NSColor *end = back > 0.18 ? NSColor.blackColor : NSColor.whiteColor;
            for (int i = 0; i < 40; i++) {
                double front = MGLuminance(result);
                if ((MAX(front, back) + 0.05) / (MIN(front, back) + 0.05) >= 4.6) break;
                result = [[result blendedColorWithFraction:0.04 ofColor:end] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            }
        }];
        return result;
    }];
}

#pragma mark Commands

/// What the menus say about a command.
@interface MGCommandName : NSObject { @public NSString *title; NSMutableArray<NSString *> *keys; }
@end
@implementation MGCommandName
@end

static void ReadMenu(NSMenu *menu, NSMutableDictionary<NSString *, MGCommandName *> *all) {
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) { ReadMenu(item.submenu, all); continue; }
        if (!item.action) continue;
        NSString *action = NSStringFromSelector(item.action);
        MGCommandName *c = all[action];
        if (!c) {
            c = all[action] = [MGCommandName new];
            // The menu names what would be undone at the moment.
            c->title = [action isEqualToString:@"undo:"] ? L(@"Undo") : [action isEqualToString:@"redo:"] ? L(@"Redo") : item.title;
            c->keys = [NSMutableArray array];
        }
        if (item.keyEquivalent.length) [c->keys addObject:MGShortcutText(item)];
    }
}

/// Commands that can be started from the page: they only open something.
static BOOL Opens(NSString *action) {
    return [@[@"openBlog:", @"openGitHub:", @"openLinkedIn:", @"openLicense:", @"about:", @"settings:", @"fullAccess:", @"shortcuts:"] containsObject:action];
}

#pragma mark Drawing

/// Draws keys and code behind their letters, so that the text stays text: it can be selected, searched and read aloud.
@interface MGHelpLayout : NSLayoutManager
@end
@implementation MGHelpLayout
- (void)drawBackgroundForGlyphRange:(NSRange)glyphs atPoint:(NSPoint)origin {
    MGTheme *theme = MGTheme.current;
    NSRange all = [self characterRangeForGlyphRange:glyphs actualGlyphRange:NULL];
    for (NSAttributedStringKey name in @[Code, Key]) {
        [self.textStorage enumerateAttribute:name inRange:all options:0 usingBlock:^(id value, NSRange range, BOOL *stop) {
            if (!value) return;
            NSRange part = [self glyphRangeForCharacterRange:range actualCharacterRange:NULL];
            NSTextContainer *box = [self textContainerForGlyphAtIndex:part.location effectiveRange:NULL];
            NSFont *font = [self.textStorage attribute:NSFontAttributeName atIndex:range.location effectiveRange:NULL];
            [self enumerateEnclosingRectsForGlyphRange:part withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0) inTextContainer:box usingBlock:^(NSRect line, BOOL *end) {
                CGFloat base = NSMinY([self lineFragmentRectForGlyphAtIndex:part.location effectiveRange:NULL]) + [self locationForGlyphAtIndex:part.location].y;
                if (base < NSMinY(line) || base > NSMaxY(line)) base = NSMaxY(line) + font.descender;
                NSRect r = NSMakeRect(NSMinX(line) + origin.x, base - font.ascender + origin.y, line.size.width, font.ascender - font.descender);
                r = NSInsetRect(r, 0.5, -1.5);
                NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:r xRadius:5 yRadius:5];
                if (name == Code) { [[theme.text colorWithAlphaComponent:0.09] set]; [shape fill]; return; }
                // A key: a little thickness below, a light edge around.
                [[theme.text colorWithAlphaComponent:0.28] set];
                [[NSBezierPath bezierPathWithRoundedRect:NSOffsetRect(r, 0, 1.5) xRadius:5 yRadius:5] fill];
                [[theme.background blendedColorWithFraction:0.12 ofColor:theme.text] ?: theme.background set];
                [shape fill];
                [[theme.text colorWithAlphaComponent:0.3] set];
                shape.lineWidth = 0.5;
                [shape stroke];
            }];
        }];
    }
    [super drawBackgroundForGlyphRange:glyphs atPoint:origin];
}
@end

/// The rounded area behind a hint.
@interface MGHintBlock : NSTextBlock
@end
@implementation MGHintBlock
- (void)drawBackgroundWithFrame:(NSRect)frame inView:(NSView *)view characterRange:(NSRange)range layoutManager:(NSLayoutManager *)layout {
    NSColor *accent = MGTheme.current.accent;
    NSRect r = NSMakeRect(frame.origin.x, frame.origin.y + 6, frame.size.width, frame.size.height - 12);
    [NSGraphicsContext saveGraphicsState];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:9 yRadius:9] addClip];
    [[accent colorWithAlphaComponent:0.1] set];
    NSRectFillUsingOperation(r, NSCompositingOperationSourceOver);
    [accent set];
    NSRectFill(NSMakeRect(r.origin.x, r.origin.y, 4, r.size.height));
    [NSGraphicsContext restoreGraphicsState];
}
@end

/// A picture as wide as the page allows, with round corners.
@interface MGPictureCell : NSTextAttachmentCell
@end
@implementation MGPictureCell
- (NSRect)cellFrameForTextContainer:(NSTextContainer *)box proposedLineFragment:(NSRect)line glyphPosition:(NSPoint)at characterIndex:(NSUInteger)i {
    NSSize s = self.image.size;
    CGFloat width = MIN(MIN(s.width, PictureWidth), box.size.width - 2 * box.lineFragmentPadding);
    return NSMakeRect(0, 0, width, round(width * s.height / s.width));
}
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view {
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(frame, 0.5, 0.5) xRadius:9 yRadius:9];
    [NSGraphicsContext saveGraphicsState];
    [shape addClip];
    NSGraphicsContext.currentContext.imageInterpolation = NSImageInterpolationHigh;
    [self.image drawInRect:frame fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    [NSGraphicsContext restoreGraphicsState];
    [MGTheme.current.border set];
    [shape stroke];
}
- (void)drawWithFrame:(NSRect)frame inView:(NSView *)view characterIndex:(NSUInteger)i layoutManager:(NSLayoutManager *)layout { [self drawWithFrame:frame inView:view]; }
- (BOOL)wantsToTrackMouse { return NO; }
@end

/// A film with the same picture in every language, one a second: only what differs between them takes space.
static NSImage *PictureNamed(NSString *name) {
    NSURL *file = [NSBundle.mainBundle URLForResource:name withExtension:@"mp4" subdirectory:@"Help"];
    if (!file) return nil;
    NSUInteger index = [MGLanguage.codes indexOfObject:MGLanguage.current];   // one second for each, in this order
    AVAssetImageGenerator *film = [AVAssetImageGenerator assetImageGeneratorWithAsset:[AVURLAsset URLAssetWithURL:file options:nil]];
    film.requestedTimeToleranceBefore = film.requestedTimeToleranceAfter = kCMTimeZero;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"   // a page needs its size at once, and this takes milliseconds
    CGImageRef image = [film copyCGImageAtTime:CMTimeMake(index, 1) actualTime:NULL error:nil];
    if (!image) image = [film copyCGImageAtTime:kCMTimeZero actualTime:NULL error:nil];   // a language that somebody has added
#pragma clang diagnostic pop
    if (!image) return nil;
    NSImage *picture = [[NSImage alloc] initWithCGImage:image size:NSMakeSize(CGImageGetWidth(image) / 2.0, CGImageGetHeight(image) / 2.0)];
    CGImageRelease(image);
    return picture;
}

#pragma mark Pages

@implementation MGTopic {
    NSMutableAttributedString *_out;
    NSMutableOrderedSet<NSString *> *_missing;
    NSDictionary<NSString *, MGCommandName *> *_commands;
    NSFont *_font, *_bold;
}

- (instancetype)initWithHead:(NSString *)head group:(NSString *)group lines:(NSArray<NSString *> *)lines {
    if (!(self = [super init])) return nil;
    NSArray<NSString *> *parts = [head componentsSeparatedByString:@" "];   // "# ident symbol Title of the page"
    if (parts.count < 4) return nil;
    _ident = parts[1];
    _symbol = parts[2];
    _title = [[parts subarrayWithRange:NSMakeRange(3, parts.count - 3)] componentsJoinedByString:@" "];
    _group = group;
    _lines = lines;
    return self;
}

static NSMutableParagraphStyle *Paragraph(CGFloat before, CGFloat after) {
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.paragraphSpacingBefore = before;
    p.paragraphSpacing = after;
    p.lineSpacing = 4;
    return p;
}

- (NSMutableDictionary *)look:(NSFont *)font color:(NSColor *)color style:(NSParagraphStyle *)style {
    return [@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: style } mutableCopy];
}

- (void)add:(NSString *)text with:(NSDictionary *)look { [_out appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:look]]; }

/// `name` is Key or Code. The narrow spaces belong to it and keep it in one line.
- (void)addBoxed:(NSString *)text as:(NSAttributedStringKey)name with:(NSDictionary *)look {
    NSMutableDictionary *own = [look mutableCopy];
    CGFloat size = [look[NSFontAttributeName] pointSize];
    own[NSFontAttributeName] = name == Key ? [NSFont systemFontOfSize:size - 1 weight:NSFontWeightMedium] : [NSFont monospacedSystemFontOfSize:size - 1 weight:NSFontWeightRegular];
    own[NSForegroundColorAttributeName] = MGTheme.current.text;
    own[name] = @(_out.length);   // a value of its own, so that neighbours stay apart
    NSString *edge = text.length == 1 && name == Key ? @"\u202F\u202F" : @"\u202F";
    [self add:[NSString stringWithFormat:@"%@%@%@", edge, [text stringByReplacingOccurrencesOfString:@" " withString:@"\u00A0"], edge] with:own];
}

- (void)addKeys:(NSArray<NSString *> *)keys with:(NSDictionary *)look {
    [keys enumerateObjectsUsingBlock:^(NSString *key, NSUInteger i, BOOL *stop) {
        if (i) [self add:@" " with:look];
        [self addBoxed:key as:Key with:look];
    }];
}

- (void)addImage:(NSImage *)image down:(CGFloat)down with:(NSDictionary *)look {
    NSTextAttachment *a = [NSTextAttachment new];
    if (image.size.width > Indent - 4) { image = [image copy]; image.size = NSMakeSize(Indent - 4, round(image.size.height * (Indent - 4) / image.size.width)); }
    a.image = image;
    a.bounds = NSMakeRect(0, -down, image.size.width, image.size.height);
    NSMutableAttributedString *s = [[NSAttributedString attributedStringWithAttachment:a] mutableCopy];
    [s addAttributes:look range:NSMakeRange(0, s.length)];
    [_out appendAttributedString:s];
}

/// `keys and code`, **bold**, {command:} for its shortcut, [Text of the application].
- (void)addText:(NSString *)text with:(NSDictionary *)look {
    static NSRegularExpression *marks, *keyboard;
    if (!marks) {
        marks = [NSRegularExpression regularExpressionWithPattern:@"`([^`]+)`|\\*\\*(.+?)\\*\\*|\\{(\\w+:?)\\}|\\[([^\\]]+)\\]" options:0 error:nil];
        keyboard = [NSRegularExpression regularExpressionWithPattern:@"^[⌃⌥⇧⌘]*(.|F\\d\\d?|Home|End|Esc|fn)$" options:0 error:nil];
    }
    NSMutableDictionary *strong = [look mutableCopy];
    strong[NSFontAttributeName] = [NSFont systemFontOfSize:[look[NSFontAttributeName] pointSize] weight:NSFontWeightSemibold];
    strong[NSForegroundColorAttributeName] = MGTheme.current.text;
    __block NSUInteger from = 0;
    [marks enumerateMatchesInString:text options:0 range:NSMakeRange(0, text.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        [self add:[text substringWithRange:NSMakeRange(from, m.range.location - from)] with:look];
        from = NSMaxRange(m.range);
        int kind = 1;
        while (kind < 4 && [m rangeAtIndex:kind].location == NSNotFound) kind++;
        NSString *inside = [text substringWithRange:[m rangeAtIndex:kind]];
        if (kind == 1) [self addBoxed:inside as:[keyboard numberOfMatchesInString:inside options:0 range:NSMakeRange(0, inside.length)] ? Key : Code with:look];
        else if (kind == 2) [self add:inside with:strong];
        else if (kind == 4) {
            NSString *name = L(inside);
            while (name.length && [@":… \u00A0\u202F" containsString:[name substringFromIndex:name.length - 1]]) name = [name substringToIndex:name.length - 1];
            [self add:name with:strong];
        } else if ([inside isEqualToString:@"space"]) [self addBoxed:L(@"Space|key") as:Key with:look];
        else if ([inside isEqualToString:@"mark"]) [self addBoxed:[@"⇧" stringByAppendingString:L(@"Space|key")] as:Key with:look];
        else {
            MGCommandName *c = self->_commands[inside];
            if (!c) [self->_missing addObject:inside];
            else if (c->keys.count) [self addBoxed:c->keys[0] as:Key with:look];
            else [self add:c->title with:strong];
        }
    }];
    [self add:[text substringFromIndex:from] with:look];
}

/// Picture, name and shortcuts of a command, below them what it does.
- (void)addCommand:(NSString *)action text:(NSString *)text {
    MGCommandName *c = _commands[action];
    NSString *symbol = MGSymbolOf(action);
    if (!c || !symbol) { [_missing addObject:action]; return; }
    MGTheme *theme = MGTheme.current;
    NSMutableParagraphStyle *style = Paragraph(8, 0);
    style.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:Indent options:@{}]];
    style.headIndent = Indent;
    NSMutableDictionary *look = [self look:_bold color:theme.text style:style];
    [self addImage:MGNeon(MGSymbol(symbol, nil), 13, MGColorOf(action) ?: theme.accent) down:9 with:look];
    [self add:@"\t" with:look];
    if (Opens(action)) {
        look[NSLinkAttributeName] = [@"run:" stringByAppendingString:action];
        look[NSForegroundColorAttributeName] = MGReadable(theme.accent, theme.background);
    }
    [self add:c->title with:look];
    [look removeObjectForKey:NSLinkAttributeName];
    look[NSFontAttributeName] = _font;
    if (c->keys.count) [self add:@"   " with:look];
    [self addKeys:c->keys with:look];
    [self add:@"\n" with:look];
    style = Paragraph(0, 6);
    style.firstLineHeadIndent = style.headIndent = Indent;
    look = [self look:_font color:theme.text style:style];
    [self addText:text with:look];
    [self add:@"\n" with:look];
}

/// Two columns, a line between the rows.
- (void)addRow:(NSString *)name keys:(NSArray<NSString *> *)keys text:(NSString *)text in:(NSTextTable *)table at:(NSInteger)row first:(CGFloat)percent {
    for (int column = 0; column < 2; column++) {
        NSTextTableBlock *block = [[NSTextTableBlock alloc] initWithTable:table startingRow:row rowSpan:1 startingColumn:column columnSpan:1];
        [block setValue:column ? 100 - percent : percent type:NSTextBlockPercentageValueType forDimension:NSTextBlockWidth];
        [block setWidth:6 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding edge:NSRectEdgeMinY];
        [block setWidth:7 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding edge:NSRectEdgeMaxY];
        [block setWidth:12 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding edge:NSRectEdgeMaxX];
        [block setWidth:0.5 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockBorder edge:NSRectEdgeMaxY];
        block.verticalAlignment = NSTextBlockTopAlignment;
        [block setBorderColor:MGTheme.current.border];
        NSMutableParagraphStyle *style = Paragraph(0, 0);
        style.textBlocks = @[block];
        NSMutableDictionary *look = [self look:column || keys ? _font : _bold color:MGTheme.current.text style:style];
        if (column && keys) [self addKeys:keys with:look]; else [self addText:column ? text : name with:look];
        [self add:@"\n" with:look];
    }
}

- (void)addShortcuts {
    NSArray *groups = [(MGMain *)NSApp.delegate shortcutGroups];
    for (NSArray *group in groups) {
        [self add:[group[0] stringByAppendingString:@"\n"] with:[self look:[NSFont systemFontOfSize:_font.pointSize + 3 weight:NSFontWeightSemibold] color:MGTheme.current.text style:Paragraph(16, 4)]];
        NSTextTable *table = [NSTextTable new];
        table.numberOfColumns = 2;
        [group[1] enumerateObjectsUsingBlock:^(NSArray *row, NSUInteger i, BOOL *stop) { [self addRow:row[0] keys:row[1] text:nil in:table at:i first:62]; }];
    }
    [self add:@"\n" with:[self look:_font color:MGTheme.current.text style:Paragraph(0, 0)]];
}

- (void)addAuthor {
    MGTheme *theme = MGTheme.current;
    NSMutableParagraphStyle *middle = Paragraph(4, 2);
    middle.alignment = NSTextAlignmentCenter;
    NSImage *icon = [NSApp.applicationIconImage copy];
    icon.size = NSMakeSize(96, 96);
    NSDictionary *look = [self look:_font color:theme.text style:middle];
    NSTextAttachment *a = [NSTextAttachment new];
    a.image = icon;
    NSMutableAttributedString *s = [[NSAttributedString attributedStringWithAttachment:a] mutableCopy];
    [s addAttributes:look range:NSMakeRange(0, s.length)];
    [_out appendAttributedString:s];
    [self add:@"\n" with:look];
    [self add:@"MarGib Files " @MG_VERSION @"\n" with:[self look:[NSFont systemFontOfSize:_font.pointSize + 7 weight:NSFontWeightBold] color:theme.text style:middle]];
    NSMutableParagraphStyle *last = [middle mutableCopy];
    last.paragraphSpacing = 14;
    [self add:[NSString stringWithFormat:@"%@: Mariusz Gibki (MarGib)\n", L(@"Author")] with:[self look:_font color:theme.dim style:last]];
}

- (NSArray<NSString *> *)unknown { return _missing.array ?: @[]; }

- (NSAttributedString *)page {
    MGTheme *theme = MGTheme.current;
    NSMutableDictionary *commands = [NSMutableDictionary dictionary];
    ReadMenu(NSApp.mainMenu, commands);
    _commands = commands;
    _missing = [NSMutableOrderedSet orderedSet];
    _out = [NSMutableAttributedString new];
    CGFloat size = MAX(MGTheme.font.pointSize, 12) + 1;
    _font = [NSFont systemFontOfSize:size];
    _bold = [NSFont systemFontOfSize:size weight:NSFontWeightSemibold];
    [self add:[_title stringByAppendingString:@"\n"] with:[self look:[NSFont systemFontOfSize:size * 1.9 weight:NSFontWeightBold] color:theme.text style:Paragraph(0, 10)]];

    NSTextTable *table;
    NSInteger row = 0;
    for (NSString *line in _lines) {
        NSString *rest = line.length > 2 ? [line substringFromIndex:2] : @"";
        if (![line hasPrefix:@"| "]) {
            if (table) [self add:@"\n" with:[self look:[NSFont systemFontOfSize:5] color:theme.text style:Paragraph(0, 0)]];
            table = nil;
        }
        if ([line hasPrefix:@"!"]) {
            NSString *name = [line substringFromIndex:1];
            NSImage *image = PictureNamed(name);
            if (!image) { [_missing addObject:line]; continue; }
            NSTextAttachment *a = [NSTextAttachment new];
            a.attachmentCell = [[MGPictureCell alloc] initImageCell:image];
            image.accessibilityDescription = _title;
            NSMutableParagraphStyle *style = Paragraph(6, 14);
            style.lineSpacing = 0;
            NSMutableAttributedString *s = [[NSAttributedString attributedStringWithAttachment:a] mutableCopy];
            [s addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, s.length)];
            [_out appendAttributedString:s];
            [self add:@"\n" with:[self look:_font color:theme.text style:style]];
        } else if ([line isEqualToString:@"@keys"]) [self addShortcuts];
        else if ([line isEqualToString:@"@about"]) [self addAuthor];
        else if ([line hasPrefix:@"^"]) {
            NSRange bar = [line rangeOfString:@" | "];
            [self addCommand:[line substringWithRange:NSMakeRange(1, bar.location - 1)] text:[line substringFromIndex:NSMaxRange(bar)]];
        } else if ([line hasPrefix:@"| "]) {
            if (!table) { table = [NSTextTable new]; table.numberOfColumns = 2; row = 0; }
            NSRange bar = [rest rangeOfString:@" | "];
            [self addRow:[rest substringToIndex:bar.location] keys:nil text:[rest substringFromIndex:NSMaxRange(bar)] in:table at:row++ first:33];
        } else if ([line hasPrefix:@"> "]) {
            MGHintBlock *block = [MGHintBlock new];
            [block setContentWidth:100 type:NSTextBlockPercentageValueType];
            for (NSNumber *edge in @[@(NSRectEdgeMinX), @(NSRectEdgeMaxX), @(NSRectEdgeMinY), @(NSRectEdgeMaxY)])
                [block setWidth:edge.intValue == NSRectEdgeMinX ? 18 : 16 type:NSTextBlockAbsoluteValueType forLayer:NSTextBlockPadding edge:edge.intValue];
            NSMutableParagraphStyle *style = Paragraph(0, 0);
            style.textBlocks = @[block];
            NSDictionary *look = [self look:_font color:theme.text style:style];
            [self addText:rest with:look];
            [self add:@"\n" with:look];
        } else {
            NSRange dot = [line rangeOfString:@". "];
            BOOL point = [line hasPrefix:@"- "], step = dot.location == 1 && isdigit([line characterAtIndex:0]);
            NSMutableParagraphStyle *style = Paragraph(0, point || step ? 7 : 10);
            NSMutableDictionary *look = [self look:_font color:theme.text style:style];
            if (point || step) {
                style.firstLineHeadIndent = 6;
                style.headIndent = 26;
                style.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:26 options:@{}]];
                [self add:step ? [line substringToIndex:2] : @"•" with:[self look:_bold color:MGReadable(theme.accent, theme.background) style:style]];
                [self add:@"\t" with:look];
            }
            [self addText:point ? rest : step ? [line substringFromIndex:3] : line with:look];
            [self add:@"\n" with:look];
        }
    }
    [_out deleteCharactersInRange:NSMakeRange(_out.length - 1, 1)];
    NSAttributedString *page = _out;
    _out = nil;
    return page;
}
@end

#pragma mark Window

@interface MGHelpText : NSTextView
@end
@implementation MGHelpText
/// The page keeps a good line length and stays in the middle of a wide window.
- (void)setFrameSize:(NSSize)size {
    CGFloat side = MAX(PageMargin, floor((size.width - PageWidth) / 2));
    if (self.textContainerInset.width != side) self.textContainerInset = NSMakeSize(side, 30);
    [super setFrameSize:size];
}
@end

@interface MGHelpWindow : NSWindow
@property (copy) MGBlock find;
@end
@implementation MGHelpWindow
- (void)closeTab:(id)sender { [self performClose:sender]; }
- (void)cancelOperation:(id)sender { [self performClose:sender]; }
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if ((event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask) == NSEventModifierFlagCommand && [event.charactersIgnoringModifiers isEqualToString:@"f"]) { self.find(); return YES; }
    return [super performKeyEquivalent:event];
}
@end

@interface MGHelp () <NSTableViewDataSource, NSTableViewDelegate, NSTextViewDelegate, NSSearchFieldDelegate>
@end

static MGHelp *help;

@implementation MGHelp {
    NSTableView *_table;
    NSArray *_rows;      // NSString for a heading, MGTopic
    NSArray<MGTopic *> *_topics;
    NSArray<NSString *> *_plain;   // the text of every page, for the search
    NSTextField *_nothing;
}

+ (NSArray<MGTopic *> *)topics {
    NSString *text;
    for (NSString *code in @[MGLanguage.current, @"en"]) {
        NSURL *file = [NSBundle.mainBundle URLForResource:code withExtension:@"txt" subdirectory:@"Help"];
        if (file && (text = [NSString stringWithContentsOfURL:file encoding:NSUTF8StringEncoding error:nil])) break;
    }
    NSMutableArray *topics = [NSMutableArray array];
    __block NSString *group = @"", *head = nil;
    __block NSMutableArray *lines;
    void (^finish)(void) = ^{
        MGTopic *t = head ? [[MGTopic alloc] initWithHead:head group:group lines:lines] : nil;
        if (t) [topics addObject:t];
        head = nil;
    };
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"== "]) { finish(); group = [line substringFromIndex:3]; }
        else if ([line hasPrefix:@"# "]) { finish(); head = line; lines = [NSMutableArray array]; }
        else if (line.length) [lines addObject:line];
    }
    finish();
    return topics;
}

+ (void)open:(NSString *)ident {
    if (!help) help = [self new];
    BOOL closed = !help.window.visible;
    if (closed) [help reload];
    if (ident) for (MGTopic *t in help->_topics) if ([t.ident isEqualToString:ident]) {
        help.search.stringValue = @"";
        [help filter];
        help.shown = t;
    }
    [help.window makeKeyAndOrderFront:nil];
    if (closed) [help scrollToTop];
}

+ (void)refresh { if (help.window.visible) [help reload]; }

- (instancetype)init {
    MGHelpWindow *w = [[MGHelpWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1040, 720)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
        backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    w.releasedWhenClosed = NO;
    w.contentMinSize = NSMakeSize(700, 420);
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenPrimary;

    _search = [NSSearchField new];
    _search.delegate = self;
    __weak MGHelp *me = self;
    w.find = ^{ [me.window makeFirstResponder:me.search]; };
    _table = [NSTableView new];
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"topic"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    [_table addTableColumn:column];
    _table.headerView = nil;
    _table.style = NSTableViewStyleFullWidth;
    _table.backgroundColor = NSColor.clearColor;
    _table.intercellSpacing = NSZeroSize;
    _table.dataSource = self;
    _table.delegate = self;
    NSScrollView *list = [NSScrollView new];
    list.documentView = _table;
    list.drawsBackground = NO;
    list.hasVerticalScroller = YES;
    list.autohidesScrollers = YES;
    _nothing = MGLabel(@"", nil);
    _nothing.alignment = NSTextAlignmentCenter;

    NSTextStorage *storage = [NSTextStorage new];
    MGHelpLayout *layout = [MGHelpLayout new];
    [storage addLayoutManager:layout];
    NSTextContainer *box = [[NSTextContainer alloc] initWithSize:NSMakeSize(PageWidth, CGFLOAT_MAX)];
    box.widthTracksTextView = YES;
    [layout addTextContainer:box];
    _text = [[MGHelpText alloc] initWithFrame:NSMakeRect(0, 0, PageWidth, 100) textContainer:box];
    _text.editable = NO;
    _text.delegate = self;
    _text.verticallyResizable = YES;
    _text.autoresizingMask = NSViewWidthSizable;
    _text.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    NSScrollView *page = [NSScrollView new];
    page.documentView = _text;
    page.hasVerticalScroller = YES;
    page.autohidesScrollers = YES;

    NSViewController *side = [NSViewController new], *main = [NSViewController new];
    side.view = [NSView new];
    main.view = page;
    for (NSView *v in @[_search, list, _nothing]) { v.translatesAutoresizingMaskIntoConstraints = NO; [side.view addSubview:v]; }
    NSLayoutGuide *safe = side.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [_search.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8], [_search.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:14], [_search.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-14],
        [list.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:6], [list.leadingAnchor constraintEqualToAnchor:side.view.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:side.view.trailingAnchor], [list.bottomAnchor constraintEqualToAnchor:side.view.bottomAnchor constant:-8],
        [_nothing.topAnchor constraintEqualToAnchor:_search.bottomAnchor constant:24], [_nothing.leadingAnchor constraintEqualToAnchor:_search.leadingAnchor], [_nothing.trailingAnchor constraintEqualToAnchor:_search.trailingAnchor]]];
    NSSplitViewItem *bar = [NSSplitViewItem sidebarWithViewController:side];
    bar.minimumThickness = 260;
    bar.maximumThickness = 340;
    bar.canCollapse = NO;
    NSSplitViewController *split = [NSSplitViewController new];
    [split addSplitViewItem:bar];
    [split addSplitViewItem:[NSSplitViewItem splitViewItemWithViewController:main]];
    w.contentViewController = split;
    [w setContentSize:NSMakeSize(1040, 720)];
    [split.splitView setPosition:296 ofDividerAtIndex:0];
    [w center];
    w.frameAutosaveName = @"help";
    return self;
}

- (void)reload {
    NSString *before = _shown.ident;
    self.window.title = L(@"MarGib Files Help");
    self.window.backgroundColor = MGTheme.current.background;
    _search.placeholderString = L(@"Search");
    _nothing.stringValue = L(@"Nothing found");
    _nothing.textColor = MGTheme.current.dim;
    _table.accessibilityLabel = L(@"Topics");
    _text.backgroundColor = MGTheme.current.background;
    _text.linkTextAttributes = @{ NSCursorAttributeName: NSCursor.pointingHandCursor };
    _topics = MGHelp.topics;
    _plain = nil;
    _shown = nil;
    for (MGTopic *t in _topics) if ([t.ident isEqualToString:before]) _shown = t;
    [self filter];
}

- (NSArray<NSString *> *)words {
    return [[_search.stringValue componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
}

static BOOL HasAll(NSString *text, NSArray<NSString *> *words) {
    for (NSString *w in words) if (![text localizedStandardContainsString:w]) return NO;
    return YES;
}

/// Shows the topics that have every word, and one whose title has them first of all.
- (void)filter {
    NSArray<NSString *> *words = self.words;
    if (words.count && !_plain) {
        NSMutableArray *all = [NSMutableArray array];
        for (MGTopic *t in _topics) [all addObject:t.page.string];
        _plain = all;
    }
    NSMutableArray *rows = [NSMutableArray array], *found = [NSMutableArray array];
    MGTopic *best;
    for (NSUInteger i = 0; i < _topics.count; i++) {
        MGTopic *t = _topics[i];
        if (words.count && !HasAll(_plain[i], words)) continue;
        if (![[found.lastObject group] isEqualToString:t.group]) [rows addObject:t.group];
        [rows addObject:t];
        [found addObject:t];
        if (!best && words.count && HasAll(t.title, words)) best = t;
    }
    _rows = rows;
    _found = found;
    _nothing.hidden = found.count > 0;
    [_table reloadData];
    if (found.count) self.shown = best ?: [found containsObject:_shown] ? (best ?: _shown) : found[0];
}

- (void)setShown:(MGTopic *)topic {
    _shown = topic;
    NSInteger row = [_rows indexOfObjectIdenticalTo:topic];
    if (row != _table.selectedRow) [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [_table scrollRowToVisible:row];
    NSMutableAttributedString *page = [topic.page mutableCopy];
    NSUInteger index = [_topics indexOfObjectIdenticalTo:topic];
    MGTheme *theme = MGTheme.current;
    if (index + 1 < _topics.count) {   // on to the next page, without the list
        NSMutableParagraphStyle *style = Paragraph(24, 0);
        MGTopic *next = _topics[index + 1];
        [page appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"\n%@ →", next.title] attributes:@{
            NSFontAttributeName: [NSFont systemFontOfSize:MAX(MGTheme.font.pointSize, 12) + 1 weight:NSFontWeightSemibold], NSParagraphStyleAttributeName: style,
            NSForegroundColorAttributeName: MGReadable(theme.accent, theme.background), NSLinkAttributeName: [@"topic:" stringByAppendingString:next.ident] }]];
    }
    NSRange first = NSMakeRange(NSNotFound, 0);
    for (NSString *word in self.words) {
        NSRange rest = NSMakeRange(0, page.length);
        for (;;) {
            NSRange hit = [page.string rangeOfString:word options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch range:rest locale:NSLocale.currentLocale];
            if (!hit.length) break;
            [page addAttributes:@{ NSBackgroundColorAttributeName: [NSColor.systemYellowColor colorWithAlphaComponent:0.45] } range:hit];
            if (hit.location < first.location) first = hit;
            rest = NSMakeRange(NSMaxRange(hit), page.length - NSMaxRange(hit));
        }
    }
    [_text.textStorage setAttributedString:page];
    [_text setSelectedRange:NSMakeRange(0, 0)];
    [self scrollToTop];
    if (first.location != NSNotFound) [_text scrollRangeToVisible:first];
}

/// The page begins below the title bar, whose height is known only when the window has been laid out.
- (void)scrollToTop {
    [_text.layoutManager ensureLayoutForTextContainer:_text.textContainer];   // a short page after a long one
    [_text sizeToFit];
    [self.window layoutIfNeeded];
    [_text setFrameOrigin:NSZeroPoint];   // the first layout of the window may have moved it up, behind the title bar
    NSClipView *clip = _text.enclosingScrollView.contentView;
    [clip scrollToPoint:NSMakePoint(0, -clip.contentInsets.top)];
    [_text.enclosingScrollView reflectScrolledClipView:clip];
}

#pragma mark Events

- (void)controlTextDidChange:(NSNotification *)n { [self filter]; }

/// The arrows walk through the topics while the cursor stays in the search field.
- (BOOL)control:(NSControl *)c textView:(NSTextView *)t doCommandBySelector:(SEL)command {
    int step = command == @selector(moveDown:) ? 1 : command == @selector(moveUp:) ? -1 : 0;
    if (!step) return NO;
    NSInteger at = [_found indexOfObjectIdenticalTo:_shown];
    if (at != NSNotFound && at + step >= 0 && at + step < (NSInteger)_found.count) self.shown = _found[at + step];
    return YES;
}

- (BOOL)textView:(NSTextView *)t clickedOnLink:(id)link atIndex:(NSUInteger)i {
    NSString *text = [link description];
    if ([text hasPrefix:@"topic:"]) [MGHelp open:[text substringFromIndex:6]];
    else if ([text hasPrefix:@"run:"] && Opens([text substringFromIndex:4])) [NSApp sendAction:NSSelectorFromString([text substringFromIndex:4]) to:NSApp.delegate from:self];
    return YES;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)row { return [_rows[row] isKindOfClass:NSString.class] ? 30 : 28; }
- (BOOL)tableView:(NSTableView *)t shouldSelectRow:(NSInteger)row { return ![_rows[row] isKindOfClass:NSString.class]; }
- (NSTableRowView *)tableView:(NSTableView *)t rowViewForRow:(NSInteger)row { return [MGSpotRow new]; }
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    NSInteger row = _table.selectedRow;
    if (row >= 0 && _rows[row] != _shown) self.shown = _rows[row];
}

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MGTopic *topic = [_rows[row] isKindOfClass:MGTopic.class] ? _rows[row] : nil;
    MGTheme *theme = MGTheme.current;
    NSView *cell = [NSView new];
    NSTextField *title = MGLabel(topic ? topic.title : _rows[row], topic ? theme.text : theme.dim);
    title.font = [NSFont systemFontOfSize:topic ? 13 : 11 weight:topic ? NSFontWeightRegular : NSFontWeightSemibold];
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:title];
    [title.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:topic ? 46 : 18].active = YES;
    [title.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-14].active = YES;
    if (!topic) { [title.bottomAnchor constraintEqualToAnchor:cell.bottomAnchor constant:-4].active = YES; return cell; }
    [title.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor].active = YES;
    NSImageView *icon = [NSImageView imageViewWithImage:MGGlyphIcon(topic.symbol, theme.accent, 20)];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:icon];
    [icon.centerXAnchor constraintEqualToAnchor:cell.leadingAnchor constant:28].active = YES;
    [icon.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor].active = YES;
    return cell;
}
@end

@implementation MGMain (Help)
- (void)help:(id)sender { [MGHelp open:nil]; }
- (void)aboutAuthor:(id)sender { [MGHelp open:@"about"]; }
- (void)openLicense:(id)sender {
    NSString *text = [NSString stringWithContentsOfURL:[NSBundle.mainBundle URLForResource:@"LICENSE" withExtension:@"txt" subdirectory:@"Help"] encoding:NSUTF8StringEncoding error:nil];
    NSWindow *w = help.window.visible ? help.window : self.window;
    if (!w.attachedSheet) MGShowText(w, @"GNU General Public License", text ?: @"");
}
@end
