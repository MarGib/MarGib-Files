#import "MGBookPages.h"
#import "MGHyphens.h"
#import <CoreText/CoreText.h>
#import <ImageIO/ImageIO.h>
#import <stdatomic.h>

// The same on Windows and Linux.
const MGPaper MGPapers[MGPaperCount] = {
    { @"white", 0xffffff, 0x14181f, 0x5b6472, 0x0b5c97, 0, 0, NO, NO },
    { @"paper", 0xf2efe7, 0x2f2c28, 0x625d54, 0x1f5a85, 0xe2dfd8, 0xe8e5dd, NO, YES },
    { @"sepia", 0xf0e0c0, 0x3a2a18, 0x6a5537, 0x8a3a0e, 0xe1d1b3, 0xe7d7b8, NO, NO },
    { @"green", 0xdbe7d3, 0x1d2b1f, 0x465a48, 0x17594d, 0xccd8c5, 0xd2deca, NO, NO },
    { @"evening", 0x2c2119, 0xecd9bf, 0xb89f82, 0xf0ad68, 0x362a21, 0x41352b, YES, NO },
    { @"night", 0x0e0e10, 0xf0f0f2, 0x9d9da6, 0x8cbcf0, 0x19191b, 0x272729, YES, NO },
};
/// Of a book without a cover.
static const uint32_t Binding = 0x1e3a5f, BindingText = 0xffffff;

static const double Side = 57, Top = 66, TextWide = MGPageWide - 2 * 57, TextHigh = MGPageHigh - 2 * 66, CellGap = 6, Endless = 1e9;

#pragma mark The look of a block

typedef struct {
    double size, step;           // of the letters, and from line to line
    double left, right, indent, before, after;
    BOOL isBold, isTyped, isEven, hasHyphens;
    CTTextAlignment align;
} Form;

static Form FormOf(MGBookLook look, const MGBookBlock *b, const MGBookBlock *before) {
    double size = look.size, step = round(size * 1.55);
    BOOL own = b->align == MGAlignOwn;
    Form f = { .size = size, .step = step, .before = b->about & MGBlockSpaceBefore ? step * 0.8 : 0 };
    f.align = b->align == MGAlignMiddle ? kCTTextAlignmentCenter : b->align == MGAlignRight ? kCTTextAlignmentRight : kCTTextAlignmentLeft;
    f.isEven = look.isEven && own;
    f.hasHyphens = look.isEven && b->align <= MGAlignLeft;
    BOOL same = before && before->kind == b->kind;
    switch (b->kind) {
        case MGBlockParagraph: if (own && same && !(b->about & MGBlockSpaceBefore)) f.indent = size * 1.3; break;
        case MGBlockHeading: {
            static const double by[] = { 1.45, 1.25, 1.12 };
            f.size = size * by[MIN(b->level - 1, 2)];
            f.step = round(f.size * 1.28);
            f.isBold = YES;
            f.before = same ? step * 0.2 : step * (b->level == 1 ? 1.5 : 1);   // a title in several lines is one title
            f.after = step * (b->level == 1 ? 1.1 : 0.5);
            f.isEven = f.hasHyphens = NO;
            break;
        }
        case MGBlockItem:
            f.left = size * 1.5 * MIN(b->level, 6);
            f.before += step * (same ? 0.12 : 0.37);
            break;
        case MGBlockQuote:
            f.left = size * 1.5 * MIN(b->level, 4);
            f.right = size * 1.5;
            if (!same) f.before = MAX(f.before, step * 0.5);
            break;
        case MGBlockCode:
            f.size = size * 0.78;
            f.step = round(size * 1.22);
            f.isTyped = YES;
            f.before = f.after = step * 0.4;
            f.isEven = f.hasHyphens = NO;
            break;
        case MGBlockCell:
            f.size = size * 0.84;
            f.step = round(size * 1.25);
            f.isEven = NO;
            f.hasHyphens = YES;
            f.isBold = (b->about & MGBlockHeadCell) != 0;
            break;
        case MGBlockCaption:
            f.size = size * 0.84;
            f.step = round(size * 1.25);
            f.align = kCTTextAlignmentCenter;
            f.before = step * 0.25;
            f.after = step * 0.6;
            f.isEven = f.hasHyphens = NO;
            break;
        case MGBlockPicture: f.before = f.after = step * 0.4; break;
        case MGBlockRule: break;
    }
    if (b->kind == MGBlockParagraph && before && (before->kind == MGBlockCode || before->kind == MGBlockQuote || before->kind == MGBlockItem || before->kind == MGBlockCell)) f.before = MAX(f.before, step * 0.5);
    if (b->about & MGBlockGoesOn) f.before = f.indent = 0;
    return f;
}
static double FormWide(Form f) { return TextWide - f.left - f.right; }

#pragma mark Lines

/// Letters `from` to `to` of a block. `isCut`: a word is divided at the end, and gets a hyphen.
typedef struct { uint32_t from, to; float height; BOOL isCut, isLast; } Line;
/// The lines of one block; of a cell first only the width of its longest line.
typedef struct { Line *lines; uint32_t count; float natural; } Laid;

/// Everything that lays out text. Each thread has its own.
@interface MGPress : NSObject
- (instancetype)initWith:(MGBook *)book look:(MGBookLook)look;
@end

@implementation MGPress {
    @public
    MGBook *_book;
    MGBookLook _look;
    MGHyphens *_hyphens;
    BOOL _joinsShortWords;
    NSMutableDictionary<NSNumber *, id> *_fonts;
}

- (instancetype)initWith:(MGBook *)book look:(MGBookLook)look {
    if (!(self = [super init])) return nil;
    _book = book;
    _look = look;
    _hyphens = [MGHyphens of:book->language];
    NSString *code = book->language.lowercaseString;
    _joinsShortWords = [code hasPrefix:@"pl"] || [code hasPrefix:@"cs"] || [code hasPrefix:@"sk"];
    _fonts = [NSMutableDictionary dictionary];
    return self;
}

static CTFontRef MakeFont(MGFace face, double size, BOOL typed, BOOL bold, BOOL italic) CF_RETURNS_RETAINED {
    CTFontRef plain = typed ? CTFontCreateWithName(CFSTR("Menlo-Regular"), size, NULL) : face == MGFaceSans ? CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, size, NULL)
        : CTFontCreateWithName(face == MGFaceSerif ? CFSTR("Georgia") : CFSTR("Palatino-Roman"), size, NULL);
    CTFontSymbolicTraits traits = (bold ? kCTFontTraitBold : 0) | (italic ? kCTFontTraitItalic : 0);
    if (!traits) return plain;
    CTFontRef own = CTFontCreateCopyWithSymbolicTraits(plain, size, NULL, traits, traits);
    if (!own) return plain;
    CFRelease(plain);
    return own;
}

/// Kept until the press goes away.
- (CTFontRef)font:(Form)form style:(uint8_t)style {
    BOOL typed = form.isTyped || (style & MGLettersTyped), bold = form.isBold || (style & MGLettersBold), italic = (style & MGLettersItalic) != 0;
    double size = form.size * (style & MGLettersTyped && !form.isTyped ? 0.88 : 1) * (style & (MGLettersRaised | MGLettersLowered) ? 0.7 : 1);
    NSNumber *key = @(llround(size * 1000) * 8 + typed * 4 + bold * 2 + italic);
    id font = _fonts[key];
    if (!font) { font = CFBridgingRelease(MakeFont(_look.face, size, typed, bold, italic)); _fonts[key] = font; }
    return (__bridge CTFontRef)font;
}

/// From the top of a line to where its letters stand; `tall` is from there to the top of the letters, `deep` below.
- (double)base:(Form)form tall:(double *)tall deep:(double *)deep {
    CTFontRef font = [self font:form style:0];
    double up = CTFontGetAscent(font), down = CTFontGetDescent(font);
    if (tall) *tall = up;
    if (deep) *deep = down;
    return (form.step - up - down) / 2 + up;
}

/// The size on a page of a picture that stands among letters.
static CGSize SmallSize(MGBook *book, uint32_t number) {
    NSValue *v = book->pictures[@(number)];
    NSSize s = v ? v.sizeValue : NSMakeSize(16, 16);
    double by = MIN(1, MIN(TextWide / s.width, TextHigh / 3 / s.height));
    return CGSizeMake(s.width * by, s.height * by);
}
typedef struct { double wide, high; } Hole;
static void FreeHole(void *h) { free(h); }
static CGFloat HoleHigh(void *h) { return ((Hole *)h)->high; }
static CGFloat HoleDeep(void *h) { return 0; }
static CGFloat HoleWide(void *h) { return ((Hole *)h)->wide; }

/// The letters with their fonts. `ink` and `link` are their colours, which the lines do not depend on; NULL takes those of the context.
- (CFAttributedStringRef)letters:(MGBookBlock *)b form:(Form)form from:(uint32_t)from to:(uint32_t)to cut:(BOOL)cut ink:(CGColorRef)ink link:(CGColorRef)link CF_RETURNS_RETAINED {
    NSString *text = from || to < b->text.length ? [b->text substringWithRange:NSMakeRange(from, to - from)] : b->text;
    if (cut) text = [text stringByAppendingString:@"-"];
    CFMutableAttributedStringRef all = CFAttributedStringCreateMutable(NULL, 0);
    CFAttributedStringReplaceString(all, CFRangeMake(0, 0), (__bridge CFStringRef)text);
    CFIndex length = (CFIndex)text.length;
    CFAttributedStringBeginEditing(all);
    CFAttributedStringSetAttribute(all, CFRangeMake(0, length), kCTFontAttributeName, [self font:form style:0]);
    // Letters without a colour would take that of the link before them.
    if (ink) CFAttributedStringSetAttribute(all, CFRangeMake(0, length), kCTForegroundColorAttributeName, ink);
    for (uint32_t n = 0; n < b->runCount; n++) {
        MGRun run = b->runs[n];
        uint32_t end = n + 1 < b->runCount ? b->runs[n + 1].start : (uint32_t)b->text.length, start = MAX(run.start, from);
        if (end >= to) end = to + (cut ? 1 : 0);   // the hyphen looks like the letter before it
        if (start >= end || run.start >= to || (!run.style && !run.number)) continue;
        CFRange where = CFRangeMake(start - from, end - start);
        if (run.style & MGLettersPicture) {
            CGSize size = SmallSize(_book, run.number);
            Hole *hole = malloc(sizeof *hole);
            *hole = (Hole){ size.width, size.height };
            CTRunDelegateCallbacks calls = { kCTRunDelegateVersion1, FreeHole, HoleHigh, HoleDeep, HoleWide };
            CTRunDelegateRef delegate = CTRunDelegateCreate(&calls, hole);
            CFAttributedStringSetAttribute(all, where, kCTRunDelegateAttributeName, delegate);
            CFRelease(delegate);
            continue;
        }
        if (run.style & ~(MGLettersUnderlined | MGLettersStruck)) CFAttributedStringSetAttribute(all, where, kCTFontAttributeName, [self font:form style:run.style]);
        if (run.style & MGLettersUnderlined) CFAttributedStringSetAttribute(all, where, kCTUnderlineStyleAttributeName, (__bridge CFNumberRef)@(kCTUnderlineStyleSingle));
        if (run.style & (MGLettersRaised | MGLettersLowered)) CFAttributedStringSetAttribute(all, where, kCTBaselineOffsetAttributeName, (__bridge CFNumberRef)@(form.size * (run.style & MGLettersRaised ? 0.34 : -0.14)));
        if (run.number && link) CFAttributedStringSetAttribute(all, where, kCTForegroundColorAttributeName, link);
    }
    CFAttributedStringEndEditing(all);
    return all;
}

static BOOL IsSpace(unichar c) { return c == ' ' || c == '\n' || c == '\t' || c == '\r'; }
static BOOL IsShortWord(unichar c) { return c < 128 && strchr("aiouwzAIOUWZkvsKVS", c) != NULL; }

/// Breaks a block into lines. Without hyphens of its own Core Text only breaks between words; the word that did not fit is divided here.
- (Laid)lay:(MGBookBlock *)b form:(Form)form width:(double)width {
    Laid laid = { NULL, 0, 0 };
    NSUInteger length = b->text.length;
    if (!length) return laid;
    CFAttributedStringRef letters = [self letters:b form:form from:0 to:(uint32_t)length cut:NO ink:NULL link:NULL];
    CTTypesetterRef setter = CTTypesetterCreateWithAttributedString(letters);
    BOOL hasPictures = NO;
    for (uint32_t i = 0; i < b->runCount; i++) hasPictures |= (b->runs[i].style & MGLettersPicture) != 0;
    unichar *text = malloc(length * sizeof *text);
    [b->text getCharacters:text range:NSMakeRange(0, length)];
    double hyphen = 0;
    uint32_t room = 0;
    for (CFIndex from = 0; from < (CFIndex)length;) {
        double wide = MAX(10, width - (from ? 0 : form.indent));
        CFIndex count = MAX(1, CTTypesetterSuggestLineBreak(setter, from, wide)), to = from + count;
        BOOL cut = to < (CFIndex)length && text[to - 1] == 0xad, last = to >= (CFIndex)length || text[to - 1] == '\n';
        if (!last && form.hasHyphens && _hyphens && !cut) {
            CFIndex word = to, end, first;
            while (word < (CFIndex)length && !CFCharacterSetIsCharacterMember(CFCharacterSetGetPredefined(kCFCharacterSetLetter), text[word]) && !IsSpace(text[word])) word++;
            for (first = end = word; end < (CFIndex)length && CFCharacterSetIsCharacterMember(CFCharacterSetGetPredefined(kCFCharacterSetLetter), text[end]); end++) {}
            BOOL places[256];
            // Addresses, names with digits and the like stay whole.
            if (end - first >= 5 && end - first < 200 && (end == (CFIndex)length || text[end] != '@') && [_hyphens divide:text + first length:(NSUInteger)(end - first) places:places]) {
                if (!hyphen) {
                    CFAttributedStringRef sign = CFAttributedStringCreate(NULL, CFSTR("-"), (__bridge CFDictionaryRef)@{ (id)kCTFontAttributeName: (__bridge id)[self font:form style:0] });
                    CTLineRef line = CTLineCreateWithAttributedString(sign);
                    hyphen = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
                    CFRelease(line);
                    CFRelease(sign);
                }
                CFIndex most = from + CTTypesetterSuggestClusterBreak(setter, from, wide - hyphen);
                for (CFIndex at = MIN(most, end - 1); at > first; at--) if (places[at - first]) { to = at; cut = YES; break; }
            }
        }
        // A word of one letter goes to the next line, as is usual in Polish and Czech.
        if (!last && !cut && _joinsShortWords && !form.isTyped) {
            CFIndex end = to;
            while (end > from && IsSpace(text[end - 1])) end--;
            while (end - 2 > from && IsShortWord(text[end - 1]) && IsSpace(text[end - 2])) { to = end - 1; end--; while (end > from && IsSpace(text[end - 1])) end--; }
        }
        double high = form.step;
        if (hasPictures) for (uint32_t i = 0; i < b->runCount; i++) if (b->runs[i].style & MGLettersPicture && (CFIndex)b->runs[i].start >= from && (CFIndex)b->runs[i].start < to) {
            double own = SmallSize(_book, b->runs[i].number).height + form.step * 0.3;
            if (own > form.step * 1.3) high = MAX(high, own);
        }
        if (laid.count == room) laid.lines = reallocf(laid.lines, (room = room ? room * 2 : 4) * sizeof(Line));
        laid.lines[laid.count++] = (Line){ (uint32_t)from, (uint32_t)to, (float)high, cut, last };
        from = to;
    }
    free(text);
    CFRelease(setter);
    CFRelease(letters);
    return laid;
}

/// How wide a cell would like to be.
- (Laid)measure:(MGBookBlock *)b form:(Form)form {
    Laid laid = { NULL, 0, 0 };
    uint32_t from = 0, length = (uint32_t)b->text.length;
    while (from < length) {
        NSRange end = [b->text rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange(from, length - from)];
        uint32_t to = end.length ? (uint32_t)end.location : length;
        CFAttributedStringRef letters = [self letters:b form:form from:from to:to cut:NO ink:NULL link:NULL];
        CTLineRef line = CTLineCreateWithAttributedString(letters);
        laid.natural = MAX(laid.natural, (float)CTLineGetTypographicBounds(line, NULL, NULL, NULL) + 1);
        CFRelease(line);
        CFRelease(letters);
        from = to + 1;
    }
    return laid;
}

/// A line as it is drawn, and how far it stands from the left.
- (CTLineRef)line:(Line)own of:(MGBookBlock *)b form:(Form)form width:(double)width ink:(CGColorRef)ink link:(CGColorRef)link left:(double *)left CF_RETURNS_RETAINED {
    uint32_t to = own.to;
    while (to > own.from && IsSpace([b->text characterAtIndex:to - 1])) to--;
    if (own.isCut && to > own.from && [b->text characterAtIndex:to - 1] == 0xad) to--;
    CFAttributedStringRef letters = [self letters:b form:form from:own.from to:to cut:own.isCut ink:ink link:link];
    CTLineRef line = CTLineCreateWithAttributedString(letters);
    CFRelease(letters);
    double indent = own.from ? 0 : form.indent, room = width - indent, natural = CTLineGetTypographicBounds(line, NULL, NULL, NULL);
    *left = indent;
    if (form.isEven && !own.isLast && natural > room * 0.6) {
        CTLineRef even = CTLineCreateJustifiedLine(line, 1, room);
        if (even) { CFRelease(line); return even; }
    }
    if (form.align == kCTTextAlignmentCenter) *left += (room - natural) / 2;
    else if (form.align == kCTTextAlignmentRight) *left += room - natural;
    return line;
}
@end

#pragma mark Pages

typedef NS_ENUM(uint8_t, PieceKind) { PieceLines, PieceBack, PieceRule, PiecePicture, PieceSign };
/// Something on a page, in its units from the top left corner.
typedef struct { PieceKind kind; uint32_t block, from, to; double x, y, wide, high; } Piece;
typedef struct { MGBookPlace place; uint32_t first, count; } Page;

@implementation MGBookPages {
    Laid *_laid;             // from the first block on
    Piece *_pieces;
    Page *_pages;
    uint32_t _pieceCount, _pieceRoom, _pageCount, _pageRoom;
    double _y;               // below what is on the page already, while the pages are made
    MGPress *_press;         // of the thread that draws
}

+ (NSRange)around:(MGBookPlace)place of:(MGBook *)book {
    enum { Enough = 15000, Worth = 150000 };
    NSArray<MGBookBlock *> *blocks = book->blocks;
    NSUInteger count = blocks.count, at = MIN(place.block, count ? count - 1 : 0), from = at, end = at, seen = 0, before = 0, all = 0;
    for (MGBookBlock *b in blocks) if ((all += b->text.length) > Worth) break;
    if (all <= Worth) return NSMakeRange(0, 0);
    while (from && !(blocks[from]->about & MGBlockNewPage)) { from--; before += blocks[from]->text.length; if (before > Worth / 3) return NSMakeRange(0, 0); }
    while (end < count && seen < Enough) seen += blocks[end++]->text.length;
    return NSMakeRange(from, end - from);
}

+ (instancetype)of:(MGBook *)book look:(MGBookLook)look blocks:(NSRange)blocks stopped:(BOOL (^)(void))stopped {
    MGBookPages *p = [self new];
    p->_book = book;
    p->_look = look;
    p->_blocks = blocks;
    p->_laid = calloc(MAX(1u, blocks.length), sizeof(Laid));
    NSUInteger letters = 0;
    for (NSUInteger i = 0; i < blocks.length; i++) letters += book->blocks[blocks.location + i]->text.length;
    // A thread has to get its fonts first, which a short book does not pay back.
    size_t threads = MIN(MIN((size_t)NSProcessInfo.processInfo.activeProcessorCount, 6u), 1 + letters / 40000);
    enum { Part = 48 };
    __block _Atomic NSUInteger next = 0;
    __block _Atomic BOOL isStopped = NO;
    NSArray<MGBookBlock *> *all = book->blocks;
    dispatch_apply(threads, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t n) {
        @autoreleasepool {
            MGPress *press = [[MGPress alloc] initWith:book look:look];
            for (NSUInteger from; (from = atomic_fetch_add(&next, Part)) < blocks.length;) @autoreleasepool {
                if (stopped && stopped()) { isStopped = YES; return; }
                for (NSUInteger i = from; i < MIN(from + Part, blocks.length); i++) {
                    NSUInteger at = blocks.location + i;
                    MGBookBlock *b = all[at];
                    Form form = FormOf(look, b, at ? all[at - 1] : nil);
                    if (b->kind == MGBlockPicture || b->kind == MGBlockRule) continue;
                    p->_laid[i] = b->kind == MGBlockCell ? [press measure:b form:form] : [press lay:b form:form width:FormWide(form)];
                }
            }
        }
    });
    if (isStopped || (stopped && stopped())) return nil;
    p->_press = [[MGPress alloc] initWith:book look:look];
    [p makePages];
    return p;
}

- (void)dealloc {
    for (NSUInteger i = 0; i < _blocks.length; i++) free(_laid[i].lines);
    free(_laid);
    free(_pieces);
    free(_pages);
}

- (BOOL)isPart { return _blocks.length < _book->blocks.count; }
- (NSUInteger)count { return _pageCount; }
- (MGBookPlace)placeOf:(NSUInteger)page { return page < _pageCount ? _pages[page].place : (MGBookPlace){ 0, 0 }; }

- (MGBookBlock *)at:(NSUInteger)n { return n < NSMaxRange(_blocks) ? _book->blocks[n] : nil; }
- (Form)formOf:(NSUInteger)n { return FormOf(_look, _book->blocks[n], n ? _book->blocks[n - 1] : nil); }
- (Laid *)laidAt:(NSUInteger)n { return _laid + (n - _blocks.location); }

- (void)put:(Piece)piece {
    if (_pieceCount == _pieceRoom) _pieces = reallocf(_pieces, (_pieceRoom = MAX(256u, _pieceRoom * 2)) * sizeof(Piece));
    _pieces[_pieceCount++] = piece;
    _pages[_pageCount - 1].count++;
}
- (void)newPage:(NSUInteger)block at:(uint32_t)letter {
    if (_pageCount == _pageRoom) _pages = reallocf(_pages, (_pageRoom = MAX(64u, _pageRoom * 2)) * sizeof(Page));
    _pages[_pageCount++] = (Page){ { (uint32_t)block, letter }, _pieceCount, 0 };
    _y = 0;
}
/// A new page when this one has no such room.
- (void)room:(double)high for:(NSUInteger)block { if (_y > 0 && _y + high > TextHigh) [self newPage:block at:0]; }

- (void)makePages {
    [self newPage:0 at:0];   // the cover
    _y = Endless;
    for (NSUInteger n = _blocks.location; n < NSMaxRange(_blocks);) {
        MGBookBlock *b = _book->blocks[n];
        Form form = [self formOf:n];
        if (b->about & MGBlockNewPage && _y > 0) _y = Endless;
        switch (b->kind) {
            case MGBlockCell: {
                NSUInteger end = n + 1;
                while (end < NSMaxRange(_blocks) && _book->blocks[end]->kind == MGBlockCell && !(_book->blocks[end]->about & MGBlockTableStart)) end++;
                [self table:NSMakeRange(n, end - n)];
                n = end;
                continue;
            }
            case MGBlockPicture: [self picture:n form:form]; break;
            case MGBlockRule:
                [self room:form.step * 1.6 for:n];
                [self put:(Piece){ .kind = PieceRule, .block = (uint32_t)n, .x = MGPageWide / 2.0 - 40, .y = Top + _y + form.step * 0.8, .wide = 80 }];
                _y += form.step * 1.6;
                break;
            default: [self text:n form:form]; break;
        }
        n++;
    }
    if (_pageRoom > _pageCount) _pages = reallocf(_pages, _pageCount * sizeof(Page));
    if (_pieceCount && _pieceRoom > _pieceCount) _pieces = reallocf(_pieces, _pieceCount * sizeof(Piece));
}

static double High(const Line *lines, NSUInteger count) { double sum = 0; for (NSUInteger i = 0; i < count; i++) sum += lines[i].height; return sum; }

/// The height that the beginning of a block needs: two of its lines, or all of a short one.
- (double)beginning:(NSUInteger)n {
    MGBookBlock *b = [self at:n];
    if (!b || b->about & MGBlockNewPage) return 0;
    Form form = [self formOf:n];
    Laid *laid = [self laidAt:n];
    double own = High(laid->lines, MIN(laid->count, laid->count == 3 ? 3 : 2));
    switch (b->kind) {
        case MGBlockHeading: return form.before + own + form.after + form.step;
        case MGBlockPicture: return form.before + MIN([self sizeOfPicture:n].height, TextHigh * 0.5);
        case MGBlockCell: return form.before + form.step * 2;
        default: return form.before + own;
    }
}

- (void)text:(NSUInteger)n form:(Form)form {
    MGBookBlock *b = _book->blocks[n];
    Laid *laid = [self laidAt:n];
    BOOL heading = b->kind == MGBlockHeading, code = b->kind == MGBlockCode;
    // It does not stay at the bottom of a page without its text, and its lines stay together.
    if (heading) [self room:MIN(form.before + High(laid->lines, laid->count) + form.after + [self beginning:n + 1], TextHigh) for:n];
    double before = form.before;
    for (uint32_t from = 0; from < laid->count;) {
        if (_y >= Endless) [self newPage:n at:laid->lines[from].from];
        // A chapter begins a little lower, everything else at the top.
        if (_y == 0) before = heading && (b->about & MGBlockNewPage || b->level == 1) ? MGPageHigh * 0.06 : 0;
        uint32_t count = 0;
        double high = before;
        while (from + count < laid->count && _y + high + laid->lines[from + count].height <= TextHigh + 0.01) high += laid->lines[from + count++].height;
        uint32_t rest = laid->count - from - count;
        // No line of a paragraph stands alone, neither at the bottom of a page nor at the top of the next one.
        if (rest == 1 && count > 1 && !code) count--;
        if (!from && count == 1 && laid->count > 1 && _y > 0) count = 0;
        if (!count && _y == 0) count = 1;   // higher than a page
        if (!count) { _y = Endless; continue; }
        _y += before;
        double own = High(laid->lines + from, count);
        if (code) [self put:(Piece){ .kind = PieceBack, .block = (uint32_t)n, .x = Side - 6, .y = Top + _y - 5, .wide = TextWide + 12, .high = own + 10 }];
        if (!from && b->kind == MGBlockItem && b->value != MGNoItemNumber) [self put:(Piece){ .kind = PieceSign, .block = (uint32_t)n, .x = Side + form.left - form.size * 0.45, .y = Top + _y }];
        [self put:(Piece){ .kind = PieceLines, .block = (uint32_t)n, .from = from, .to = from + count, .x = Side + form.left, .y = Top + _y, .wide = FormWide(form) }];
        _y += own;
        from += count;
        before = 0;
        if (from < laid->count) _y = Endless;
    }
    if (_y < Endless) _y += form.after;
}

static uint32_t PictureOf(const MGBookBlock *b) { for (uint32_t i = 0; i < b->runCount; i++) if (b->runs[i].style & MGLettersPicture) return b->runs[i].number; return MGNoItemNumber; }

- (CGSize)sizeOfPicture:(NSUInteger)n {
    NSValue *v = _book->pictures[@(PictureOf(_book->blocks[n]))];
    if (!v) return CGSizeZero;
    NSSize s = v.sizeValue;
    MGBookBlock *next = [self at:n + 1];
    // Its words stay with it.
    double words = next && next->kind == MGBlockCaption ? High([self laidAt:n + 1]->lines, MIN([self laidAt:n + 1]->count, 6u)) + _look.size : 0;
    double by = MIN(1, MIN(TextWide / s.width, (TextHigh - words) / s.height));
    return CGSizeMake(s.width * by, s.height * by);
}

- (void)picture:(NSUInteger)n form:(Form)form {
    CGSize size = [self sizeOfPicture:n];
    if (size.width <= 0) return;
    MGBookBlock *next = [self at:n + 1];
    double words = next && next->kind == MGBlockCaption ? [self beginning:n + 1] : 0;
    [self room:MIN(form.before + size.height + words, TextHigh) for:n];
    if (_y >= Endless) [self newPage:n at:0];
    if (_y > 0) _y += form.before;
    [self put:(Piece){ .kind = PiecePicture, .block = (uint32_t)n, .from = PictureOf(_book->blocks[n]), .x = (MGPageWide - size.width) / 2, .y = Top + _y, .wide = size.width, .high = size.height }];
    _y += size.height + form.after;
}

#pragma mark Tables

typedef struct { uint32_t row, column, wide; } Spot;

/// Columns with little in them get what they need, and the others share the rest.
static void Share(const Spot *spots, const Laid *laid, NSUInteger cells, double *widths, uint32_t count) {
    double wanted[count], all = 0;
    for (uint32_t c = 0; c < count; c++) { wanted[c] = 3 * CellGap; widths[c] = 0; }
    for (NSUInteger i = 0; i < cells; i++) if (spots[i].wide == 1) wanted[spots[i].column] = MAX(wanted[spots[i].column], laid[i].natural + 2 * CellGap);
    for (uint32_t c = 0; c < count; c++) all += wanted[c];
    if (all <= TextWide) { for (uint32_t c = 0; c < count; c++) widths[c] = wanted[c] * TextWide / all; return; }
    double room = TextWide;
    for (uint32_t open = count; open;) {
        double share = room / open;
        BOOL found = NO;
        for (uint32_t c = 0; c < count; c++) if (!widths[c] && wanted[c] <= share) { widths[c] = wanted[c]; room -= wanted[c]; open--; found = YES; }
        if (found) continue;
        // The wider ones get a little more.
        double sum = 0;
        for (uint32_t c = 0; c < count; c++) if (!widths[c]) sum += sqrt(wanted[c]);
        for (uint32_t c = 0; c < count; c++) if (!widths[c]) widths[c] = room * sqrt(wanted[c]) / sum;
        return;
    }
}

- (void)table:(NSRange)cells {
    enum { MostColumns = 64 };
    Spot *spots = malloc(cells.length * sizeof *spots);
    uint32_t taken[MostColumns + 1] = { 0 }, count = 1, row = 0, column = 0;
    for (NSUInteger i = 0; i < cells.length; i++) {
        MGBookBlock *b = _book->blocks[cells.location + i];
        if (b->about & MGBlockRowStart && i) { row++; column = 0; for (int c = 0; c < MostColumns; c++) if (taken[c]) taken[c]--; }
        while (column < MostColumns - 1 && taken[column]) column++;
        uint32_t wide = MIN(MAX(1u, b->value & 0xffff), MostColumns - column), high = MAX(1u, b->value >> 16);
        spots[i] = (Spot){ row, column, wide };
        for (uint32_t c = column; c < column + wide; c++) taken[c] = high;
        count = MAX(count, column + wide);
        column = MIN(column + wide, MostColumns - 1);
    }
    double widths[count], lefts[count + 1];
    Laid *laid = [self laidAt:cells.location];
    Share(spots, laid, cells.length, widths, count);
    lefts[0] = 0;
    for (uint32_t c = 0; c < count; c++) lefts[c + 1] = lefts[c] + widths[c];
    double step = round(_look.size * 1.55);
    if (_y > 0 && _y < Endless) _y += step * 0.3;
    for (NSUInteger from = 0, to; from < cells.length; from = to) {
        for (to = from + 1; to < cells.length && spots[to].row == spots[from].row; to++) {}
        double x[to - from], wide[to - from];
        for (NSUInteger i = from; i < to; i++) {
            MGBookBlock *b = _book->blocks[cells.location + i];
            x[i - from] = lefts[spots[i].column];
            wide[i - from] = MAX(10, lefts[spots[i].column + spots[i].wide] - lefts[spots[i].column] - 2 * CellGap);
            laid[i] = [_press lay:b form:FormOf(_look, b, nil) width:wide[i - from]];
        }
        [self row:cells.location + from count:to - from x:x wide:wide];
    }
    free(spots);
    _y += step * 0.6;
}

/// A row goes to the next page as a whole when it fits there.
- (void)row:(NSUInteger)first count:(NSUInteger)count x:(const double *)x wide:(const double *)wide {
    Laid *laid = [self laidAt:first];
    double whole = 0;
    for (NSUInteger c = 0; c < count; c++) whole = MAX(whole, High(laid[c].lines, laid[c].count) + 2 * CellGap);
    if (whole <= TextHigh) [self room:whole for:first];
    uint32_t done[count];
    memset(done, 0, sizeof done);
    for (;;) {
        if (_y >= Endless || _y + 3 * _look.size > TextHigh) [self newPage:first at:done[0] < laid[0].count ? laid[0].lines[done[0]].from : 0];
        double room = TextHigh - _y - 2 * CellGap, highest = 0;
        BOOL over = YES;
        for (NSUInteger c = 0; c < count; c++) {
            uint32_t from = done[c];
            double own = 0;
            while (done[c] < laid[c].count && (own + laid[c].lines[done[c]].height <= room + 0.01 || (done[c] == from && _y == 0))) own += laid[c].lines[done[c]++].height;
            if (done[c] > from) [self put:(Piece){ .kind = PieceLines, .block = (uint32_t)(first + c), .from = from, .to = done[c], .x = Side + x[c] + CellGap, .y = Top + _y + CellGap, .wide = wide[c] }];
            highest = MAX(highest, own);
            over &= done[c] >= laid[c].count;
        }
        _y += highest + 2 * CellGap;
        if (over) { [self put:(Piece){ .kind = PieceRule, .block = (uint32_t)first, .x = Side, .y = Top + _y, .wide = TextWide }]; return; }
        _y = Endless;
    }
}

#pragma mark Drawing

CGContextRef MGPageContext(size_t width, size_t height) {
    static CGColorSpaceRef space;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB); });
    CGContextRef c = CGBitmapContextCreate(NULL, width, height, 8, 0, space, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little);
    if (!c) return NULL;
    CGContextSetAllowsFontSmoothing(c, false);   // it makes letters thicker; the system leaves it out as well
    CGContextSetAllowsFontSubpixelPositioning(c, true);
    CGContextSetShouldSubpixelPositionFonts(c, true);
    CGContextSetAllowsFontSubpixelQuantization(c, false);
    CGContextSetInterpolationQuality(c, kCGInterpolationHigh);
    return c;
}

static CGColorRef Color(uint32_t rgb, double alpha) CF_RETURNS_RETAINED { return CGColorCreateSRGB((rgb >> 16 & 255) / 255.0, (rgb >> 8 & 255) / 255.0, (rgb & 255) / 255.0, alpha); }
static void Fill(CGContextRef to, uint32_t rgb, double alpha) { CGColorRef c = Color(rgb, alpha); CGContextSetFillColorWithColor(to, c); CGContextSetStrokeColorWithColor(to, c); CGColorRelease(c); }

/// The ground of a page. Paper has a grain that is hardly seen: blots of 4 x 4 points of the screen, and single points, a little lighter or darker.
/// It lies below the letters, so they stay as sharp as on a smooth page. The numbers are the same on Windows and Linux.
static void Ground(CGContextRef to, MGPaper paper) {
    enum { Tile = 128, Blot = 4 };
    size_t wide = CGBitmapContextGetWidth(to), high = CGBitmapContextGetHeight(to), step = CGBitmapContextGetBytesPerRow(to);
    uint8_t *points = CGBitmapContextGetData(to);
    if (!paper.hasGrain || !points) { Fill(to, paper.back, 1); CGContextFillRect(to, CGRectMake(0, 0, wide, high)); return; }
    uint32_t tile[Tile][Tile];
    int8_t blots[Tile / Blot][Tile / Blot];
    __block uint32_t seed = 0x2545f491;
    int (^next)(int) = ^int(int most) { seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5; return (int)(seed % (uint32_t)(2 * most + 1)) - most; };
    for (int y = 0; y < Tile / Blot; y++) for (int x = 0; x < Tile / Blot; x++) blots[y][x] = (int8_t)next(2);
    for (int y = 0; y < Tile; y++) for (int x = 0; x < Tile; x++) {
        int by = blots[y / Blot][x / Blot] + next(3);
        uint32_t c = 0xff;
        for (int shift = 16; shift >= 0; shift -= 8) c = c << 8 | (uint32_t)MAX(0, MIN(255, (int)(paper.back >> shift & 255) + by));
        tile[y][x] = c;
    }
    for (size_t y = 0; y < high; y++) for (size_t x = 0; x < wide; x += Tile) memcpy(points + y * step + x * 4, tile[y % Tile], MIN(wide - x, (size_t)Tile) * 4);
}

/// From now on places count from the top left corner, in units of the page. Letters and pictures are turned back.
static double Begin(CGContextRef to, size_t width) {
    double scale = width / (double)MGPageWide;
    CGContextTranslateCTM(to, 0, MGPageHeight(CGSizeMake(MGPageWide, MGPageHigh), width));
    CGContextScaleCTM(to, scale, -scale);
    CGContextSetTextMatrix(to, CGAffineTransformIdentity);
    return scale;
}

/// Letters stand on a whole row of points. Between two rows their thin parts, such as the dots over i and j, get lost in small letters, and
/// lines of the same text would differ. Aside nothing is rounded, because that would change the distances.
static void ShowLine(CGContextRef to, CTLineRef line, double x, double base, double scale) {
    CGContextSaveGState(to);
    CGContextTranslateCTM(to, x, round(base * scale) / scale);
    CGContextScaleCTM(to, 1, -1);   // with turned letters alone, raised ones would go down
    CGContextSetTextPosition(to, 0, 0);
    CTLineDraw(line, to);
    CGContextRestoreGState(to);
}
static void ShowPicture(CGContextRef to, CGImageRef image, CGRect r) {
    CGContextSaveGState(to);
    CGContextTranslateCTM(to, r.origin.x, CGRectGetMaxY(r));
    CGContextScaleCTM(to, 1, -1);
    CGContextDrawImage(to, CGRectMake(0, 0, r.size.width, r.size.height), image);
    CGContextRestoreGState(to);
}
static void ShowBox(CGContextRef to, CGRect r) {
    CGPathRef path = CGPathCreateWithRoundedRect(r, MIN(5, r.size.width / 2), MIN(5, r.size.height / 2), NULL);
    CGContextAddPath(to, path);
    CGContextFillPath(to);
    CGPathRelease(path);
}

/// Text in the middle of a width; it loses its end when it is too long. Returns how high it is.
static double ShowWords(CGContextRef to, NSString *text, CTFontRef font, double x, double y, double wide, int most, double scale) {
    NSMutableAttributedString *all = [[NSMutableAttributedString alloc] initWithString:text attributes:@{ (id)kCTFontAttributeName: (__bridge id)font, (id)kCTForegroundColorFromContextAttributeName: @YES }];
    CTTypesetterRef setter = CTTypesetterCreateWithAttributedString((CFAttributedStringRef)all);
    double step = ceil(CTFontGetSize(font) * 1.3), top = y;
    CFIndex length = (CFIndex)text.length;
    int n = 0;
    for (CFIndex from = 0; from < length && n < most; n++) {
        CFIndex count = CTTypesetterSuggestLineBreak(setter, from, wide);
        if (count < 1) break;
        CTLineRef line;
        if (n == most - 1 && from + count < length) {
            CTLineRef whole = CTTypesetterCreateLine(setter, CFRangeMake(from, length - from));
            CFAttributedStringRef dots = (CFAttributedStringRef)CFBridgingRetain([[NSAttributedString alloc] initWithString:@"…" attributes:[all attributesAtIndex:0 effectiveRange:NULL]]);
            CTLineRef end = CTLineCreateWithAttributedString(dots);
            line = CTLineCreateTruncatedLine(whole, wide, kCTLineTruncationEnd, end) ?: (CTLineRef)CFRetain(whole);
            CFRelease(end);
            CFRelease(dots);
            CFRelease(whole);
        } else line = CTTypesetterCreateLine(setter, CFRangeMake(from, count));
        double own = CTLineGetTypographicBounds(line, NULL, NULL, NULL) - CTLineGetTrailingWhitespaceWidth(line);
        ShowLine(to, line, x + (wide - own) / 2, top + CTFontGetAscent(font), scale);
        CFRelease(line);
        top += step;
        from += count;
    }
    CFRelease(setter);
    return top - y;
}

- (void)draw:(NSUInteger)number to:(CGContextRef)to width:(size_t)width paper:(MGPaper)paper shelf:(MGBookShelf *)shelf title:(NSString *)title {
    CGContextSaveGState(to);
    Ground(to, paper);
    double scale = Begin(to, width);
    CGColorRef link = Color(paper.link, 1);
    Page page = number < _pageCount ? _pages[number] : (Page){ { 0, 0 }, 0, 0 };
    for (uint32_t i = page.first; i < page.first + page.count; i++) {
        Piece p = _pieces[i];
        MGBookBlock *b = _book->blocks[p.block];
        switch (p.kind) {
            case PieceBack:
                Fill(to, paper.text, 0.07);
                ShowBox(to, CGRectMake(p.x, p.y, p.wide, p.high));
                break;
            case PieceRule: {
                Fill(to, paper.text, 0.2);
                double high = MAX(1, round(scale)) / scale;
                CGContextFillRect(to, CGRectMake(p.x, round((p.y - 0.5) * scale) / scale, p.wide, high));
                break;
            }
            case PiecePicture: {
                CGRect r = CGRectMake(p.x, p.y, p.wide, p.high);
                CGImageRef image = [shelf picture:p.from];
                if (image) { ShowPicture(to, image, r); break; }
                // Its words stand where the picture cannot be shown.
                Fill(to, paper.text, 0.07);
                ShowBox(to, r);
                if (b->words.length && p.wide > 40 && p.high > 24) {
                    Fill(to, paper.dim, 1);
                    CTFontRef font = MakeFont(_look.face, 13, NO, NO, NO);
                    ShowWords(to, b->words, font, p.x + 8, p.y + 8, p.wide - 16, MAX(1, (int)((p.high - 16) / 17)), scale);
                    CFRelease(font);
                }
                break;
            }
            case PieceSign: {
                Form form = [self formOf:p.block];
                NSString *sign = b->value ? [NSString stringWithFormat:@"%u.", b->value] : b->level % 2 ? @"•" : @"◦";
                CFAttributedStringRef letters = (CFAttributedStringRef)CFBridgingRetain([[NSAttributedString alloc] initWithString:sign attributes:@{ (id)kCTFontAttributeName: (__bridge id)[_press font:form style:0], (id)kCTForegroundColorFromContextAttributeName: @YES }]);
                CTLineRef line = CTLineCreateWithAttributedString(letters);
                Fill(to, paper.text, 1);
                ShowLine(to, line, p.x - CTLineGetTypographicBounds(line, NULL, NULL, NULL), p.y + [_press base:form tall:NULL deep:NULL], scale);
                CFRelease(line);
                CFRelease(letters);
                break;
            }
            case PieceLines: [self lines:p of:b to:to scale:scale paper:paper link:link shelf:shelf]; break;
        }
    }
    CGColorRelease(link);
    // The numbers are known only from the beginning of the book on.
    if (number && number < _pageCount && !_blocks.location) {
        Fill(to, paper.dim, 1);
        CTFontRef font = MakeFont(_look.face, 12.5, NO, NO, NO);
        if (title.length) ShowWords(to, title, font, MGPageWide * 0.15, MGPageHigh * 0.036, MGPageWide * 0.7, 1, scale);
        ShowWords(to, [NSString stringWithFormat:@"%lu", (unsigned long)number + 1], font, MGPageWide * 0.15, MGPageHigh * 0.95, MGPageWide * 0.7, 1, scale);
        CFRelease(font);
    }
    CGContextRestoreGState(to);
}

- (Form)formOfPiece:(Piece)p { MGBookBlock *b = _book->blocks[p.block]; return b->kind == MGBlockCell ? FormOf(_look, b, nil) : [self formOf:p.block]; }

- (void)lines:(Piece)p of:(MGBookBlock *)b to:(CGContextRef)to scale:(double)scale paper:(MGPaper)paper link:(CGColorRef)link shelf:(MGBookShelf *)shelf {
    Form form = [self formOfPiece:p];
    Laid *laid = [self laidAt:p.block];
    double base = [_press base:form tall:NULL deep:NULL], y = p.y;
    CGColorRef ink = Color(b->kind == MGBlockCaption ? paper.dim : paper.text, 1);
    CGContextSetFillColorWithColor(to, ink);
    for (uint32_t n = p.from; n < p.to; n++) {
        Line own = laid->lines[n];
        double left, stand = y + own.height - form.step + base;
        CTLineRef line = [_press line:own of:b form:form width:p.wide ink:ink link:link left:&left];
        ShowLine(to, line, p.x + left, stand, scale);
        for (uint32_t i = 0; i < b->runCount; i++) {
            MGRun run = b->runs[i];
            if (!(run.style & (MGLettersPicture | MGLettersStruck))) continue;
            uint32_t end = i + 1 < b->runCount ? b->runs[i + 1].start : (uint32_t)b->text.length;
            if (end <= own.from || run.start >= own.to) continue;
            double x = p.x + left + CTLineGetOffsetForStringIndex(line, MAX(run.start, own.from) - own.from, NULL);
            if (run.style & MGLettersStruck) {
                double to_x = p.x + left + CTLineGetOffsetForStringIndex(line, MIN(end, own.to) - own.from, NULL);
                CGContextFillRect(to, CGRectMake(x, round((stand - form.size * 0.27) * scale) / scale, MAX(0, to_x - x), MAX(1, round(scale * form.size / 18)) / scale));
                continue;
            }
            CGImageRef image = [shelf picture:run.number];
            CGSize size = SmallSize(_book, run.number);
            if (image) ShowPicture(to, image, CGRectMake(x, stand - size.height, size.width, size.height));
        }
        CFRelease(line);
        y += own.height;
    }
    CGColorRelease(ink);
}

- (NSIndexSet *)picturesOn:(NSUInteger)number {
    NSMutableIndexSet *all = [NSMutableIndexSet indexSet];
    if (number >= _pageCount) return all;
    for (uint32_t i = _pages[number].first; i < _pages[number].first + _pages[number].count; i++) {
        Piece p = _pieces[i];
        if (p.kind == PiecePicture) [all addIndex:p.from];
        if (p.kind != PieceLines) continue;
        MGBookBlock *b = _book->blocks[p.block];
        for (uint32_t r = 0; r < b->runCount; r++) if (b->runs[r].style & MGLettersPicture) [all addIndex:b->runs[r].number];
    }
    return all;
}

- (MGPageText *)textOf:(NSUInteger)number {
    MGPageText *page = [MGPageText new];
    NSMutableString *text = [NSMutableString string];
    NSUInteger room = 0;
    if (number < _pageCount) for (uint32_t i = _pages[number].first; i < _pages[number].first + _pages[number].count; i++) {
        Piece p = _pieces[i];
        if (p.kind != PieceLines) continue;
        MGBookBlock *b = _book->blocks[p.block];
        Form form = [self formOfPiece:p];
        Laid *laid = [self laidAt:p.block];
        double tall, deep, base = [_press base:form tall:&tall deep:&deep], y = p.y;
        if (text.length) { [text appendString:@"\n"]; if (text.length > room) page->rects = reallocf(page->rects, (room = text.length + 2000) * sizeof(CGRect)); page->rects[text.length - 1] = CGRectZero; }
        [page starts:(MGBookPlace){ p.block, laid->lines[p.from].from } at:text.length];
        for (uint32_t n = p.from; n < p.to; n++) {
            Line own = laid->lines[n];
            double left, top = y + own.height - form.step + base - tall;
            CTLineRef line = [_press line:own of:b form:form width:p.wide ink:NULL link:NULL left:&left];
            NSUInteger at = text.length, count = own.to - own.from;
            [text appendString:[b->text substringWithRange:NSMakeRange(own.from, count)]];
            if (text.length > room) page->rects = reallocf(page->rects, (room = text.length + 2000) * sizeof(CGRect));
            CFIndex drawn = CTLineGetStringRange(line).length - (own.isCut ? 1 : 0);
            double from = CTLineGetOffsetForStringIndex(line, 0, NULL);
            for (NSUInteger c = 0; c < count; c++) {
                double to = (CFIndex)c < drawn ? CTLineGetOffsetForStringIndex(line, (CFIndex)c + 1, NULL) : from;
                page->rects[at + c] = (CFIndex)c < drawn ? CGRectMake(p.x + left + MIN(from, to), top, fabs(to - from), tall + deep) : CGRectZero;
                from = to;
            }
            CFRelease(line);
            y += own.height;
            for (uint32_t r = 0; r < b->runCount; r++) {
                MGRun run = b->runs[r];
                uint32_t end = r + 1 < b->runCount ? b->runs[r + 1].start : (uint32_t)b->text.length, start = MAX(run.start, own.from);
                end = MIN(end, own.to);
                if (run.style & MGLettersPicture || !run.number || run.number > _book->links.count || start >= end) continue;
                CGRect all = CGRectNull;
                for (uint32_t c = start; c < end; c++) if (page->rects[at + c - own.from].size.width > 0) all = CGRectUnion(all, page->rects[at + c - own.from]);
                if (CGRectIsNull(all)) continue;
                [page->linkRects addObject:[NSValue valueWithRect:all]];
                [page->links addObject:_book->links[run.number - 1]];
            }
        }
    }
    page->text = text;
    return page;
}

- (NSString *)titleOf:(NSUInteger)page {
    MGBookPlace place = [self placeOf:page], next = page + 1 < _pageCount ? _pages[page + 1].place : (MGBookPlace){ UINT32_MAX, 0 };
    BOOL begins = !place.at && place.block < _book->blocks.count && _book->blocks[place.block]->kind == MGBlockHeading;
    NSString *title = @"";
    if (page % 2) title = _book->title;
    else if (!begins) for (MGChapter *c in _book->chapters) { if (!MGBookPlaceBefore(c->place, next)) break; if (c->level == 1) title = c->title; }
    return [title stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
}

void MGDrawCover(MGBook *book, CGContextRef to, size_t width, MGPaper paper) {
    size_t height = MGPageHeight(CGSizeMake(MGPageWide, MGPageHigh), width);
    CGContextSaveGState(to);
    CGImageRef image = book->cover ? MGBookPicture(book->cover, CGSizeMake(width, height)) : NULL;
    Fill(to, image ? paper.back : Binding, 1);
    CGContextFillRect(to, CGRectMake(0, 0, width, height));
    if (image) {
        double w = CGImageGetWidth(image), h = CGImageGetHeight(image), by = MIN(width / w, height / h);
        CGContextDrawImage(to, CGRectMake((width - w * by) / 2, (height - h * by) / 2, w * by, h * by), image);
        CGImageRelease(image);
    } else {
        double scale = Begin(to, width), y = MGPageHigh * 0.26;
        Fill(to, BindingText, 0.18);
        CGContextFillRect(to, CGRectMake(0, 0, 16, MGPageHigh));
        Fill(to, BindingText, 1);
        NSString *title = book->title.length ? book->title : book->path.lastPathComponent.stringByDeletingPathExtension;
        CTFontRef large = MakeFont(MGFaceSerif, title.length > 60 ? 30 : 42, NO, YES, NO), small = MakeFont(MGFaceSerif, 21, NO, NO, NO);
        y += ShowWords(to, title, large, 73, y, MGPageWide - 130, 6, scale) + 34;
        if (book->authors.length) ShowWords(to, book->authors, small, 73, y, MGPageWide - 130, 4, scale);
        CFRelease(large);
        CFRelease(small);
    }
    CGContextRestoreGState(to);
}
@end

#pragma mark Pictures

CGImageRef MGBookPicture(NSData *content, CGSize largest) {
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)content, NULL);
    if (!source) return NULL;
    NSDictionary *all = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    double w = [all[(id)kCGImagePropertyPixelWidth] doubleValue], h = [all[(id)kCGImagePropertyPixelHeight] doubleValue];
    CGImageRef image = NULL;
    if (w > 0 && h > 0 && w * h <= 64e6) {
        double by = MIN(1, MAX(largest.width / w, largest.height / h)), side = ceil(MAX(w, h) * MIN(1, MAX(by, 1e-4)));
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)@{
            (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES, (id)kCGImageSourceShouldCacheImmediately: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(side) });
    }
    CFRelease(source);
    return image;
}

@implementation MGBookShelf { NSMutableDictionary<NSNumber *, id> *_known; NSMutableArray<NSNumber *> *_order; }
- (instancetype)init { if ((self = [super init])) { _known = [NSMutableDictionary dictionary]; _order = [NSMutableArray array]; } return self; }
- (BOOL)knows:(uint32_t)number { return _known[@(number)] != nil; }
- (CGImageRef)picture:(uint32_t)number { id image = _known[@(number)]; return image == NSNull.null ? NULL : (__bridge CGImageRef)image; }
- (void)add:(NSData *)content number:(uint32_t)number largest:(CGSize)largest {
    CGImageRef image = content ? MGBookPicture(content, largest) : NULL;
    _known[@(number)] = image ? CFBridgingRelease(image) : NSNull.null;
    [_order removeObject:@(number)];
    [_order addObject:@(number)];
}
- (void)trim:(NSUInteger)most { while (_order.count > most) { [_known removeObjectForKey:_order[0]]; [_order removeObjectAtIndex:0]; } }
- (void)clear { [_known removeAllObjects]; [_order removeAllObjects]; }
@end

#pragma mark The text of a page

static unichar PlainOf(unichar c) {
    if (c < 0x80) return c >= 'A' && c <= 'Z' ? c + 32 : c == '\n' || c == '\t' || c == '\r' ? ' ' : c;
    if (c == 0xa0 || c == 0x2007 || c == 0x202f) return ' ';
    if (c == 0x2018 || c == 0x2019) return '\'';
    static unichar *table;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        table = malloc(0x10000 * sizeof *table);
        for (uint32_t i = 0; i < 0x10000; i++) table[i] = (unichar)i;
        for (uint32_t i = 0xc0; i < 0x2000; i++) {
            if (i >= 0x530 && i < 0x1e00) continue;
            unichar one = (unichar)i;
            NSString *folded = [[NSString stringWithCharacters:&one length:1] stringByFoldingWithOptions:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch locale:nil];
            if (folded.length == 1) table[i] = [folded characterAtIndex:0];
        }
        static const unichar own[][2] = { { 0x141, 'l' }, { 0x142, 'l' }, { 0xd8, 'o' }, { 0xf8, 'o' }, { 0x110, 'd' }, { 0x111, 'd' }, { 0x131, 'i' } };
        for (size_t i = 0; i < sizeof own / sizeof *own; i++) table[own[i][0]] = own[i][1];
    });
    return table[c];
}
NSData *MGPlain(NSString *text) {
    NSMutableData *all = [NSMutableData dataWithLength:text.length * sizeof(unichar)];
    unichar *p = all.mutableBytes;
    [text getCharacters:p range:NSMakeRange(0, text.length)];
    for (NSUInteger i = 0; i < text.length; i++) p[i] = PlainOf(p[i]);
    return all;
}
NSArray<NSValue *> *MGPlainFind(NSData *text, NSData *words) {
    NSMutableArray *found = [NSMutableArray array];
    const unichar *t = text.bytes, *w = words.bytes;
    NSUInteger n = text.length / 2, m = words.length / 2;
    if (!m) return found;
    for (NSUInteger at = 0; at + m <= n;) {
        if (t[at] == *w && !memcmp(t + at, w, m * 2)) { [found addObject:[NSValue valueWithRange:NSMakeRange(at, m)]]; at += m; } else at++;
    }
    return found;
}

@implementation MGPageText { NSMutableData *_starts; }
typedef struct { NSUInteger letter; MGBookPlace place; } Begin_;
- (instancetype)init {
    if ((self = [super init])) { text = @""; linkRects = [NSMutableArray array]; links = [NSMutableArray array]; _starts = [NSMutableData data]; }
    return self;
}
- (void)dealloc { free(rects); }
- (void)starts:(MGBookPlace)place at:(NSUInteger)letter { Begin_ b = { letter, place }; [_starts appendBytes:&b length:sizeof b]; }

- (NSUInteger)nearest:(CGPoint)p {
    double best = INFINITY;
    NSUInteger found = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        CGRect r = rects[i];
        if (r.size.width <= 0) continue;
        double down = MAX(0, MAX(r.origin.y - p.y, p.y - CGRectGetMaxY(r))), aside = MAX(0, MAX(r.origin.x - p.x, p.x - CGRectGetMaxX(r)));
        double far = down * 1000 + aside;   // a line beside is nearer than one above
        if (far < best) { best = far; found = i + (p.x > CGRectGetMidX(r)); }
    }
    return found;
}
- (BOOL)has:(CGPoint)p {
    for (NSUInteger i = 0; i < text.length; i++) if (rects[i].size.width > 0 && CGRectContainsPoint(CGRectInset(rects[i], -2, 0), p)) return YES;
    return NO;
}
- (MGBookLink *)linkAt:(CGPoint)p words:(NSString **)words {
    for (NSUInteger n = 0; n < links.count; n++) {
        CGRect r = linkRects[n].rectValue;
        if (!CGRectContainsPoint(r, p)) continue;
        NSMutableString *all = [NSMutableString string];
        for (NSUInteger i = 0; i < text.length; i++) if (rects[i].size.width > 0 && CGRectContainsPoint(r, CGPointMake(CGRectGetMidX(rects[i]), CGRectGetMidY(rects[i])))) [all appendString:[text substringWithRange:NSMakeRange(i, 1)]];
        if (words) *words = all;
        return links[n];
    }
    return nil;
}
- (NSRange)wordAt:(NSUInteger)letter {
    if (letter >= text.length) return NSMakeRange(text.length, 0);
    NSCharacterSet *set = NSCharacterSet.alphanumericCharacterSet;
    BOOL (^is)(NSUInteger) = ^BOOL(NSUInteger i) { unichar c = [self->text characterAtIndex:i]; return [set characterIsMember:c] || c == '\'' || c == 0x2019; };
    NSUInteger from = letter, to = letter;
    while (from && is(from - 1)) from--;
    while (to < text.length && is(to)) to++;
    return NSMakeRange(from, to - from);
}
- (NSUInteger)letterOf:(MGBookPlace)place {
    const Begin_ *all = _starts.bytes;
    for (NSUInteger i = _starts.length / sizeof *all; i--;) if (all[i].place.block == place.block && all[i].place.at <= place.at) {
        NSUInteger at = all[i].letter + place.at - all[i].place.at, end = i + 1 < _starts.length / sizeof *all ? all[i + 1].letter : text.length;
        return at < end ? at : NSNotFound;
    }
    return NSNotFound;
}
- (BOOL)place:(MGBookPlace *)place of:(NSUInteger)letter {
    const Begin_ *all = _starts.bytes;
    for (NSUInteger i = _starts.length / sizeof *all; i--;) if (all[i].letter <= letter) { *place = (MGBookPlace){ all[i].place.block, all[i].place.at + (uint32_t)(letter - all[i].letter) }; return YES; }
    return NO;
}
- (NSArray<NSValue *> *)bands:(NSRange)letters {
    NSMutableArray *bands = [NSMutableArray array];
    CGRect last = CGRectNull;
    for (NSUInteger i = letters.location; i < MIN(NSMaxRange(letters), text.length); i++) {
        CGRect r = rects[i];
        if (r.size.width <= 0) continue;
        // Also to the left: Arabic and Hebrew.
        if (!CGRectIsNull(last) && fabs(last.origin.y - r.origin.y) < r.size.height * 0.4 && r.origin.x - CGRectGetMaxX(last) < r.size.height * 2 && last.origin.x - CGRectGetMaxX(r) < r.size.height * 2) { last = CGRectUnion(last, r); continue; }
        if (!CGRectIsNull(last)) [bands addObject:[NSValue valueWithRect:last]];
        last = r;
    }
    if (!CGRectIsNull(last)) [bands addObject:[NSValue valueWithRect:last]];
    return bands;
}
- (NSArray<NSValue *> *)find:(NSData *)words { return MGPlainFind(MGPlain(text), words); }
@end
