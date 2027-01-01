#import "MGReadDoc.h"
#import "MGLocalization.h"
#import <PDFKit/PDFKit.h>
#import <stdatomic.h>

CGImageRef MGCoverPicture(NSString *path, size_t width) {
    MGBook *book = [MGBook coverOf:path cancelled:^BOOL { return NO; } error:nil];
    CGContextRef to = book ? MGPageContext(width, MGSheetHigh(CGSizeMake(MGPageWide, MGPageHigh), width)) : NULL;
    if (!to) return NULL;
    MGDrawCover(book, to, width, MGPapers[MGPaperWhite]);
    CGImageRef image = CGBitmapContextCreateImage(to);
    CGContextRelease(to);
    return image;
}

@implementation MGReadPlan
- (void)dealloc { free(sizes); free(places); }
- (NSUInteger)pageOf:(MGBookPlace)place {
    NSUInteger low = 0, high = count;
    while (low < high) { NSUInteger middle = (low + high) / 2; if (MGBookPlaceBefore(place, places[middle])) high = middle; else low = middle + 1; }
    return low ? low - 1 : 0;
}
- (NSUInteger)chapterOf:(NSUInteger)page {
    NSUInteger found = NSNotFound;
    for (NSUInteger i = 0; i < chapters.count; i++) { if (page + 1 < count && !MGBookPlaceBefore(chapters[i]->place, places[page + 1])) break; found = i; }
    return found;
}
@end
@implementation MGReadAsk
@end
@implementation MGHit
@end

/// Points of the screen for one point of print, so that 100% is about the real size. The same as on the other systems.
static const double Dot = 96.0 / 72.0;

@implementation MGReadDoc {
    dispatch_queue_t _queue;
    // Only for the queue:
    MGBook *_book;
    MGBookPages *_pages;
    PDFDocument *_pdf;
    MGBookShelf *_shelf;
    size_t _drawn;            // the width for which the pictures were read
    MGDress _dress;
    _Atomic NSUInteger _changes;
    _Atomic BOOL _closed;
}

+ (void)open:(NSString *)path dress:(MGDress)dress asBook:(BOOL)asBook then:(void (^)(MGReadDoc *, NSString *))then {
    MGReadDoc *d = [self new];
    d->_queue = dispatch_queue_create("book", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    d->_path = [path copy];
    d->_dress = dress;
    dispatch_async(d->_queue, ^{
        NSString *problem = [MGBook reads:path] ? [d openBook:asBook] : [d openPDF];
        MGReadPlan *plan = problem || d->_needsPassword ? nil : [d makePlan];
        dispatch_async(dispatch_get_main_queue(), ^{ d->_plan = plan; then(problem ? nil : d, problem); });
    });
}

- (NSString *)openBook:(BOOL)asBook {
    NSError *error;
    _book = [MGBook read:_path cancelled:^BOOL { return self->_closed; } error:&error];
    if (!_book) return error.localizedDescription;
    _isBook = YES;
    _isFixed = _book->isFixed;
    _isLocked = _book->isLocked;
    _title = _book->title;
    _authors = _book->authors;
    _key = _book.key;
    _shelf = [MGBookShelf new];
    MGBookPlace place = { 0, 0 };
    BOOL known;
    NSArray *marks;
    [MGBookPlaces of:_key place:&place known:&known marks:&marks];
    // In an open book that goes on in the middle, left and right are not known before all pages are.
    NSRange part = asBook && known ? NSMakeRange(0, 0) : [MGBookPages around:place of:_book];
    _pages = [MGBookPages of:_book look:_dress.look blocks:part.length ? part : NSMakeRange(0, _book->blocks.count) stopped:^BOOL { return self->_closed; }];
    return _pages ? nil : @"";
}

- (NSString *)openPDF {
    _pdf = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:_path]];
    if (_pdf.isLocked) { _needsPassword = YES; return nil; }
    return [self knowPDF];
}

- (void)unlock:(NSString *)password then:(void (^)(BOOL))then {
    dispatch_async(_queue, ^{
        BOOL fits = [self->_pdf unlockWithPassword:password] && ![self knowPDF];
        MGReadPlan *plan = fits ? [self makePlan] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_closed) return;
            if (fits) { self->_needsPassword = NO; self->_plan = plan; }
            then(fits);
        });
    });
}

- (NSString *)knowPDF {
    if (!_pdf.pageCount) return @"";
    NSString *(^text)(id) = ^(id value) { return [value isKindOfClass:NSString.class] ? [value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] : @""; };
    _title = text(_pdf.documentAttributes[PDFDocumentTitleAttribute]);
    _authors = text(_pdf.documentAttributes[PDFDocumentAuthorAttribute]);
    MGBook *about = [MGBook new];
    about->path = _path;
    about->title = _title;
    about->authors = _authors;
    about->language = about->publisher = about->year = @"";
    _key = about.key;
    return nil;
}

static CGSize SizeOf(PDFPage *page) {
    NSSize s = [page boundsForBox:kPDFDisplayBoxCropBox].size;
    double w = MAX(1, s.width) * Dot, h = MAX(1, s.height) * Dot;
    return page.rotation % 180 ? CGSizeMake(h, w) : CGSizeMake(w, h);
}

- (MGReadPlan *)makePlan {
    MGReadPlan *p = [MGReadPlan new];
    p->count = _book ? _pages.count : _pdf.pageCount;
    p->sizes = malloc(MAX(1u, p->count) * sizeof *p->sizes);
    p->places = malloc(MAX(1u, p->count) * sizeof *p->places);
    for (NSUInteger i = 0; i < p->count; i++) @autoreleasepool {
        p->sizes[i] = _book ? CGSizeMake(MGPageWide, MGPageHigh) : SizeOf([_pdf pageAtIndex:i]);
        p->places[i] = _book ? [_pages placeOf:i] : (MGBookPlace){ (uint32_t)i, 0 };
    }
    p->isPart = _pages.isPart;
    if (_book) p->chapters = _book->chapters;
    else {
        NSMutableArray *all = [NSMutableArray array];
        [self contents:_pdf.outlineRoot level:1 to:all];
        p->chapters = all;
    }
    return p;
}

- (BOOL)place:(MGBookPlace *)place of:(PDFDestination *)goal {
    if (!goal.page) return NO;
    NSUInteger page = [_pdf indexForPage:goal.page];
    if (page == NSNotFound || page >= _pdf.pageCount) return NO;
    *place = (MGBookPlace){ (uint32_t)page, 0 };
    if (goal.point.y != kPDFDestinationUnspecifiedValue && goal.page.rotation % 360 == 0) {
        double down = NSMaxY([goal.page boundsForBox:kPDFDisplayBoxCropBox]) - goal.point.y;
        if (down > 0 && down < 20000) place->at = (uint32_t)(down * Dot);
    }
    return YES;
}

- (void)contents:(PDFOutline *)line level:(uint8_t)level to:(NSMutableArray *)all {
    enum { Deepest = 6, MostLines = 20000 };
    for (NSUInteger i = 0; i < line.numberOfChildren && all.count < MostLines; i++) {
        PDFOutline *child = [line childAtIndex:i];
        PDFDestination *goal = child.destination;
        if (!goal && [child.action isKindOfClass:PDFActionGoTo.class]) goal = ((PDFActionGoTo *)child.action).destination;
        MGChapter *c = [MGChapter new];
        c->title = [child.label stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
        c->level = level;
        if ([self place:&c->place of:goal]) [all addObject:c];
        if (level < Deepest) [self contents:child level:level + 1 to:all];
    }
}

- (void)dress:(MGDress)dress then:(MGBlock)then {
    NSUInteger number = ++_changes;
    void (^ready)(void) = ^{
        MGReadPlan *plan = [self makePlan];
        dispatch_async(dispatch_get_main_queue(), ^{ if (self->_changes != number || self->_closed) return; self->_plan = plan; then(); });
    };
    dispatch_async(_queue, ^{
        if (self->_changes != number || self->_closed) return;
        if (self->_pdf) {
            int by = (dress.turned - self->_dress.turned) * 90;
            self->_dress = dress;
            if (by) for (NSUInteger i = 0; i < self->_pdf.pageCount; i++) { PDFPage *p = [self->_pdf pageAtIndex:i]; p.rotation = ((p.rotation + by) % 360 + 360) % 360; }
            ready();
            return;
        }
        if (!self->_pages.isPart && MGBookLookSame(self->_dress.look, dress.look)) { self->_dress = dress; ready(); return; }
        // The lines change too, and a long book takes a while. Pages are drawn meanwhile.
        MGBook *book = self->_book;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            MGBookPages *pages = [MGBookPages of:book look:dress.look blocks:NSMakeRange(0, book->blocks.count) stopped:^BOOL { return self->_closed || self->_changes != number; }];
            if (!pages) return;
            dispatch_async(self->_queue, ^{
                if (self->_changes != number) return;
                self->_pages = pages;
                self->_dress = dress;
                ready();
            });
        });
    });
}

- (MGReadAsk *)ask:(id (^)(void))work then:(void (^)(id))then {
    MGReadAsk *ask = [MGReadAsk new];
    dispatch_async(_queue, ^{
        if (ask->dropped || self->_closed) return;
        id made;
        @autoreleasepool { made = work(); }
        dispatch_async(dispatch_get_main_queue(), ^{ if (!ask->dropped && !self->_closed) then(made); });
    });
    return ask;
}

- (MGReadAsk *)sheet:(NSUInteger)page width:(size_t)width words:(NSData *)words make:(id (^)(CGContextRef))make then:(void (^)(id))then {
    return [self ask:^id {
        CGContextRef to = [self draw:page width:width];
        if (!to) return nil;
        if (words.length) {
            MGPageText *text = [self textOf:page];
            size_t high = CGBitmapContextGetHeight(to);
            double scale = width / (self->_book ? (double)MGPageWide : SizeOf([self->_pdf pageAtIndex:page]).width);
            CGContextSetRGBFillColor(to, 1, 0.72, 0.1, 0.4);
            for (NSValue *part in [text find:words]) for (NSValue *band in [text bands:part.rangeValue]) {
                CGRect r = band.rectValue;
                CGContextFillRect(to, CGRectMake(r.origin.x * scale, high - CGRectGetMaxY(r) * scale, r.size.width * scale, r.size.height * scale));
            }
        }
        id made = make(to);
        CGContextRelease(to);
        return made;
    } then:then];
}

- (CGContextRef)draw:(NSUInteger)number width:(size_t)width CF_RETURNS_RETAINED {
    if (_book) {
        CGContextRef to = MGPageContext(width, MGSheetHigh(CGSizeMake(MGPageWide, MGPageHigh), width));
        if (!to) return NULL;
        if (!number) { MGDrawCover(_book, to, width, _dress.paper); return to; }
        // Pictures are read no larger than they are shown, so a larger page needs them again.
        if (width > _drawn) { [_shelf clear]; _drawn = width; }
        NSMutableIndexSet *missing = [NSMutableIndexSet indexSet];
        [[_pages picturesOn:number] enumerateIndexesUsingBlock:^(NSUInteger n, BOOL *stop) { if (![self->_shelf knows:(uint32_t)n]) [missing addIndex:n]; }];
        if (missing.count) {
            NSDictionary *found = [_book read:missing cancelled:^BOOL { return self->_closed; }];
            CGSize largest = CGSizeMake(width, CGBitmapContextGetHeight(to));
            [_shelf trim:12];
            [missing enumerateIndexesUsingBlock:^(NSUInteger n, BOOL *stop) { [self->_shelf add:found[@(n)] number:(uint32_t)n largest:largest]; }];
        }
        [_pages draw:number to:to width:width paper:_dress.paper shelf:_shelf title:[_pages titleOf:number]];
        return to;
    }
    PDFPage *page = [_pdf pageAtIndex:number];
    if (!page) return NULL;
    CGSize size = SizeOf(page);
    size_t high = MGSheetHigh(size, width);
    CGContextRef to = MGPageContext(width, high);
    if (!to) return NULL;
    CGContextSetRGBFillColor(to, 1, 1, 1, 1);
    CGContextFillRect(to, CGRectMake(0, 0, width, high));
    CGContextScaleCTM(to, width / size.width * Dot, high / size.height * Dot);
    [page drawWithBox:kPDFDisplayBoxCropBox toContext:to];
    return to;
}

- (MGPageText *)textOf:(NSUInteger)number {
    if (_book) return [_pages textOf:number];
    MGPageText *t = [MGPageText new];
    PDFPage *page = [_pdf pageAtIndex:number];
    if (!page) return t;
    CGAffineTransform turn = [page transformForBox:kPDFDisplayBoxCropBox];
    double high = SizeOf(page).height;
    CGRect (^shown)(CGRect) = ^(CGRect r) {
        r = CGRectApplyAffineTransform(r, turn);
        return CGRectMake(r.origin.x * Dot, high - CGRectGetMaxY(r) * Dot, r.size.width * Dot, r.size.height * Dot);
    };
    t->text = page.string ?: @"";
    NSUInteger length = t->text.length, known = MIN(length, page.numberOfCharacters);
    t->rects = calloc(MAX(1u, length), sizeof *t->rects);
    for (NSUInteger i = 0; i < known; i++) if ([t->text characterAtIndex:i] != '\n') {
        CGRect r = [page characterBoundsAtIndex:(NSInteger)i];
        if (!CGRectIsNull(r) && r.size.width > 0) t->rects[i] = shown(r);
    }
    [t starts:(MGBookPlace){ (uint32_t)number, 0 } at:0];
    for (PDFAnnotation *a in page.annotations) {
        if (![a.type isEqualToString:@"Link"]) continue;
        MGBookLink *l = [MGBookLink new];
        NSURL *address = a.URL ?: [a.action isKindOfClass:PDFActionURL.class] ? ((PDFActionURL *)a.action).URL : nil;
        PDFDestination *goal = a.destination ?: [a.action isKindOfClass:PDFActionGoTo.class] ? ((PDFActionGoTo *)a.action).destination : nil;
        l->address = address.absoluteString;
        l->hasPlace = !address && [self place:&l->place of:goal];
        if (!l->address && !l->hasPlace) continue;
        [t->linkRects addObject:[NSValue valueWithRect:shown(a.bounds)]];
        [t->links addObject:l];
    }
    return t;
}

- (MGReadAsk *)text:(NSUInteger)page then:(void (^)(MGPageText *))then { return [self ask:^id { return [self textOf:page]; } then:then]; }

- (void)note:(MGBookPlace)place then:(void (^)(NSString *))then {
    enum { Longest = 900 };
    [self ask:^id {
        if (!self->_book || place.block >= self->_book->blocks.count) return @"";
        NSArray<MGBookBlock *> *blocks = self->_book->blocks;
        NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
        NSString *text = blocks[place.block]->text;
        text = [[[text substringFromIndex:MIN(place.at, text.length)] stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""] stringByTrimmingCharactersInSet:space];
        // Only the number of the note, and its words come after it.
        if (text.length < 6 && place.block + 1 < blocks.count) text = [[text stringByAppendingFormat:@" %@", blocks[place.block + 1]->text] stringByTrimmingCharactersInSet:space];
        if (text.length > Longest) text = [[text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:Longest].location] stringByAppendingString:@"…"];
        return text;
    } then:then];
}

- (MGReadAsk *)find:(NSData *)words found:(void (^)(NSArray<MGHit *> *, BOOL))found {
    MGReadAsk *ask = [MGReadAsk new];
    [self find:words from:0 for:ask found:found];
    return ask;
}
/// A part of the text at a time; pages are drawn in between.
- (void)find:(NSData *)words from:(NSUInteger)from for:(MGReadAsk *)ask found:(void (^)(NSArray<MGHit *> *, BOOL))found {
    enum { Before = 28, After = 60 };
    dispatch_async(_queue, ^{
        if (ask->dropped || self->_closed) return;
        NSMutableArray<MGHit *> *hits = [NSMutableArray array];
        NSUInteger n = from, count = self->_book ? self->_book->blocks.count : self->_pdf.pageCount;
        CFAbsoluteTime until = CFAbsoluteTimeGetCurrent() + 0.025;
        for (; n < count && CFAbsoluteTimeGetCurrent() < until; n++) @autoreleasepool {
            NSString *text = self->_book ? self->_book->blocks[n]->text : [self->_pdf pageAtIndex:n].string;
            if (!text.length) continue;
            for (NSValue *v in MGPlainFind(MGPlain(text), words)) {
                NSRange r = v.rangeValue;
                MGHit *h = [MGHit new];
                NSUInteger a = r.location > Before ? r.location - Before : 0, z = MIN(text.length, NSMaxRange(r) + After);
                // From the beginning of a word on.
                if (a) { NSRange space = [text rangeOfString:@" " options:0 range:NSMakeRange(a, r.location - a)]; if (space.length) a = NSMaxRange(space); }
                NSString *(^line)(NSUInteger, NSUInteger) = ^(NSUInteger x, NSUInteger y) { return [[text substringWithRange:NSMakeRange(x, y - x)] stringByReplacingOccurrencesOfString:@"\n" withString:@" "]; };
                h->before = line(a, r.location);
                h->words = line(r.location, NSMaxRange(r));
                if (z < text.length) { NSRange space = [text rangeOfString:@" " options:NSBackwardsSearch range:NSMakeRange(NSMaxRange(r), z - NSMaxRange(r))]; if (space.length) z = space.location; }
                h->after = z < text.length ? [line(NSMaxRange(r), z) stringByAppendingString:@"…"] : line(NSMaxRange(r), z);
                h->place = (MGBookPlace){ (uint32_t)n, (uint32_t)r.location };
                [hits addObject:h];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (ask->dropped || self->_closed) return;
            found(hits, n >= count);
            if (n < count && !ask->dropped) [self find:words from:n for:ask found:found];
        });
    });
}

- (void)close { _closed = YES; }
@end
