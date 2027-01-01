#import "MGBook.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGReader.h"
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>

@implementation MGBookBlock
- (void)dealloc { free(runs); }
- (const MGRun *)runAt:(uint32_t)letter {
    uint32_t low = 0, high = runCount;
    while (low < high) { uint32_t middle = (low + high) / 2; if (runs[middle].start <= letter) low = middle + 1; else high = middle; }
    return low ? runs + low - 1 : NULL;
}
@end
@implementation MGChapter
@end
@implementation MGBookLink
@end

/// Pages that hold a part of a block lay out all of it, so a block of a megabyte becomes several.
enum { LongestBlock = 24000 };

/// The numbers and words of a frame, one after another.
typedef struct { const uint8_t *at, *end; BOOL isShort; } Fields;
static const uint8_t *Take(Fields *f, size_t count) {
    static const uint8_t nothing[16];
    if ((size_t)(f->end - f->at) < count) { f->isShort = YES; f->at = f->end; return nothing; }
    const uint8_t *own = f->at;
    f->at += count;
    return own;
}
static uint8_t OneByte(Fields *f) { return *Take(f, 1); }
static uint32_t Number(Fields *f) { return MGShort(Take(f, 4)); }
/// Until a zero.
static NSString *Words(Fields *f) {
    const uint8_t *end = f->at;
    while (end < f->end && *end) end++;
    NSString *own = [[NSString alloc] initWithBytes:f->at length:end - f->at encoding:NSUTF8StringEncoding] ?: @"";
    f->at = end < f->end ? end + 1 : end;
    return [own stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

@implementation MGBook

+ (BOOL)reads:(NSString *)name {
    static NSSet *endings;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ endings = [NSSet setWithArray:[@"epub mobi prc azw azw3 kfx" componentsSeparatedByString:@" "]]; });
    return [endings containsObject:name.pathExtension.lowercaseString];
}

static NSError *Damaged(void) { return MGError(L(@"This book is damaged and cannot be read.")); }

+ (instancetype)read:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return [self read:path how:@"book" cancelled:cancelled error:error]; }
+ (instancetype)coverOf:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return [self read:path how:@"cover" cancelled:cancelled error:error]; }

+ (instancetype)read:(NSString *)path how:(NSString *)command cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGReader *reader = [MGReader start:command parts:@[path] password:nil numbers:nil cancelled:cancelled];
    if (reader->code) { if (error) *error = reader.error; return nil; }
    MGBook *book = [self new];
    book->path = [path copy];
    book->title = book->authors = book->language = book->publisher = book->year = @"";
    NSMutableArray *blocks = [NSMutableArray array], *chapters = [NSMutableArray array], *links = [NSMutableArray array];
    NSMutableDictionary *pictures = [NSMutableDictionary dictionary];
    NSMutableData *cover = [NSMutableData data], *firsts = [NSMutableData data];   // blocks that were cut shift the numbers of all that come after them
    BOOL (^find)(uint32_t, MGBookPlace *) = ^BOOL(uint32_t block, MGBookPlace *place) {
        if (block >= firsts.length / 4) return NO;
        *place = (MGBookPlace){ ((const uint32_t *)firsts.bytes)[block], 0 };
        return YES;
    };
    NSError *failed = nil;
    for (BOOL over = NO; !over && !failed;) @autoreleasepool {
        char kind = [reader next];
        Fields f = { reader->body, reader->body + reader->length, NO };
        switch (kind) {
            case 'I': {
                OneByte(&f);
                uint8_t about = OneByte(&f);
                book->isLocked = about & 1;
                book->isFixed = (about & 2) != 0;
                Number(&f);
                book->title = Words(&f);
                book->authors = Words(&f);
                book->language = Words(&f);
                book->publisher = Words(&f);
                book->year = Words(&f);
                break;
            }
            case 'M': {
                uint32_t number = Number(&f), wide = Number(&f), high = Number(&f);
                pictures[@(number)] = [NSValue valueWithSize:NSMakeSize(MAX(1u, wide), MAX(1u, high))];
                break;
            }
            case 'D': [cover appendBytes:f.at length:f.end - f.at]; break;
            case 'Z': if (cover.length && !reader->code && !book->cover) book->cover = cover; cover = [NSMutableData data]; break;
            case 'B': {
                uint32_t first = (uint32_t)blocks.count;
                [firsts appendBytes:&first length:4];
                [self add:&f to:blocks];
                break;
            }
            case 'H': {
                MGChapter *c = [MGChapter new];
                uint32_t block = Number(&f);
                c->level = MAX(1, OneByte(&f));
                c->title = Words(&f);
                if (find(block, &c->place)) [chapters addObject:c];
                break;
            }
            case 'L': {
                MGBookLink *l = [MGBookLink new];
                uint32_t number = Number(&f), block = Number(&f);
                l->isNote = OneByte(&f);
                NSString *address = Words(&f);
                l->hasPlace = find(block, &l->place);
                l->address = address.length ? address : nil;
                if (number == links.count + 1) [links addObject:l];
                break;
            }
            case 'Q': over = YES; break;
            case 'X':
                if (reader->code == MGReadingNeedsPassword) { book->isLocked = YES; over = YES; break; }
                failed = reader->code == MGReadingCancelled ? reader.error
                    : reader->code == MGReadingNoArchive || reader->code == MGReadingUnsupported ? MGError(L(@"There is no preview for this kind of file.")) : Damaged();
                break;
            default: break;
        }
        if (f.isShort) failed = Damaged();
    }
    [reader end];
    if (failed) { if (error) *error = failed; return nil; }
    // A book without contents gets them from its headings.
    if (!chapters.count) [blocks enumerateObjectsUsingBlock:^(MGBookBlock *b, NSUInteger n, BOOL *stop) {
        if (b->kind != MGBlockHeading || b->level > 3) return;
        NSString *title = [[b->text stringByReplacingOccurrencesOfString:@"\n" withString:@" "] stringByReplacingOccurrencesOfString:@"\uFFFC" withString:@""];
        if (![title stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) return;
        MGChapter *c = [MGChapter new];
        c->title = title;
        c->level = b->level;
        c->place = (MGBookPlace){ (uint32_t)n, 0 };
        [chapters addObject:c];
    }];
    [chapters sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MGChapter *a, MGChapter *b) { return MGBookPlaceBefore(a->place, b->place) ? NSOrderedAscending : MGBookPlaceBefore(b->place, a->place) ? NSOrderedDescending : NSOrderedSame; }];
    book->blocks = blocks;
    book->chapters = chapters;
    book->links = links;
    book->pictures = pictures;
    return book;
}

+ (void)add:(Fields *)f to:(NSMutableArray<MGBookBlock *> *)blocks {
    MGBookBlock *b = [MGBookBlock new];
    Number(f);
    b->value = Number(f);
    b->kind = OneByte(f);
    b->level = MAX(1, OneByte(f));
    b->align = OneByte(f);
    b->about = OneByte(f) & ~MGBlockGoesOn;
    if (b->kind > MGBlockRule) b->kind = MGBlockParagraph;
    if (b->align > MGAlignRight) b->align = MGAlignOwn;
    if (b->kind == MGBlockHeading) b->level = MIN(6, b->level);
    NSMutableString *text = [NSMutableString string];
    uint32_t room = 0;
    while (f->at < f->end) {
        uint8_t style = OneByte(f);
        uint32_t link = Number(f), size = Number(f);
        const uint8_t *bytes = Take(f, size);
        if (f->isShort) break;
        if (b->runCount == room) b->runs = reallocf(b->runs, (room = room ? room * 2 : 1) * sizeof *b->runs);
        MGRun run = { (uint32_t)text.length, link, style };
        if (style & MGLettersPicture) {
            if (size < 4) continue;
            run.style = MGLettersPicture;
            run.number = MGShort(bytes);
            if (b->kind == MGBlockPicture) b->words = [[NSString alloc] initWithBytes:bytes + 4 length:size - 4 encoding:NSUTF8StringEncoding];
            [text appendString:@"\uFFFC"];
        } else [text appendString:[[NSString alloc] initWithBytes:bytes length:size encoding:NSUTF8StringEncoding] ?: @""];
        b->runs[b->runCount++] = run;
    }
    if (room > b->runCount && b->runCount) b->runs = reallocf(b->runs, b->runCount * sizeof *b->runs);
    b->text = [text copy];
    while (b->text.length > LongestBlock && b->kind != MGBlockCell) b = [self cut:b to:blocks];
    [blocks addObject:b];
}

/// Puts the beginning of a block into the list and returns the rest.
+ (MGBookBlock *)cut:(MGBookBlock *)b to:(NSMutableArray *)blocks {
    NSRange space = [b->text rangeOfString:b->kind == MGBlockCode ? @"\n" : @" " options:NSBackwardsSearch range:NSMakeRange(0, LongestBlock)];
    uint32_t at = space.length ? (uint32_t)NSMaxRange(space) : (uint32_t)[b->text rangeOfComposedCharacterSequenceAtIndex:LongestBlock].location, next = 0;
    while (next < b->runCount && b->runs[next].start <= at) next++;
    MGBookBlock *first = [MGBookBlock new], *rest = [MGBookBlock new];
    for (MGBookBlock *part in @[first, rest]) { part->kind = b->kind; part->level = b->level; part->align = b->align; part->value = b->value; }
    first->about = b->about;
    rest->about = MGBlockGoesOn;
    if (b->kind == MGBlockItem) rest->value = MGNoItemNumber;
    first->text = [b->text substringToIndex:at];
    rest->text = [b->text substringFromIndex:at];
    first->runCount = next;
    first->runs = malloc(MAX(1u, next) * sizeof(MGRun));
    if (next) memcpy(first->runs, b->runs, next * sizeof(MGRun));
    uint32_t before = next ? 1 : 0;
    rest->runCount = b->runCount - next + before;
    rest->runs = malloc(MAX(1u, rest->runCount) * sizeof(MGRun));
    for (uint32_t i = 0; i < rest->runCount; i++) {
        rest->runs[i] = b->runs[next - before + i];
        rest->runs[i].start = rest->runs[i].start > at ? rest->runs[i].start - at : 0;
    }
    [blocks addObject:first];
    return rest;
}

- (NSDictionary<NSNumber *, NSData *> *)read:(NSIndexSet *)numbers cancelled:(BOOL (^)(void))cancelled {
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    MGReader *reader = [MGReader start:@"book" parts:@[path] password:nil numbers:numbers cancelled:cancelled];
    if (reader->code) return found;
    NSMutableData *picture = [NSMutableData data];
    for (;;) @autoreleasepool {
        char kind = [reader next];
        if (kind == 'D') [picture appendBytes:reader->body length:reader->length];
        else if (kind == 'Z') {
            if (!reader->code && picture.length) found[@(MGShort(reader->body))] = picture;
            picture = [NSMutableData data];
        } else if (kind == 'Q' || kind == 'X') break;
    }
    [reader end];
    return found;
}

- (NSString *)key {
    struct stat st;
    long long size = stat(path.fileSystemRepresentation, &st) ? 0 : st.st_size;
    NSData *all = [[NSString stringWithFormat:@"%@\n%lld", [@[title, authors, language, publisher, year] componentsJoinedByString:@"\n"], size] dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(all.bytes, (CC_LONG)all.length, sum);
    NSMutableString *key = [NSMutableString string];
    for (int i = 0; i < 12; i++) [key appendFormat:@"%02x", sum[i]];
    return key;
}
@end

@implementation MGBookPlaces
enum { MostBooks = 500 };
static NSString *placesFile;
+ (void)setFile:(NSString *)path { placesFile = [path copy]; }
+ (NSString *)file {
    return placesFile ?: [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier ?: @"MarGib Files"] stringByAppendingPathComponent:@"Books.txt"];
}

/// One line for a book, the last one first: its key, the place, the bookmarks.
+ (NSMutableArray<NSString *> *)lines {
    NSString *all = [NSString stringWithContentsOfFile:self.file encoding:NSUTF8StringEncoding error:nil];
    NSMutableArray *lines = [[all componentsSeparatedByString:@"\n"] mutableCopy] ?: [NSMutableArray array];
    [lines removeObject:@""];
    return lines;
}

static BOOL ReadPlace(NSString *text, MGBookPlace *place) {
    unsigned block, at;
    if (sscanf(text.UTF8String, "%u:%u", &block, &at) != 2) return NO;
    *place = (MGBookPlace){ block, at };
    return YES;
}

+ (void)of:(NSString *)key place:(MGBookPlace *)place known:(BOOL *)known marks:(NSArray<NSValue *> **)marks {
    *known = NO;
    *marks = @[];
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *line in self.lines) if ([line hasPrefix:[key stringByAppendingString:@"="]]) {
        NSArray<NSString *> *parts = [[line substringFromIndex:key.length + 1] componentsSeparatedByString:@";"];
        *known = ReadPlace(parts[0], place) && self.isOn;
        for (NSString *p in [parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]) { MGBookPlace mark; if (ReadPlace(p, &mark)) [found addObject:MGBookPlaceValue(mark)]; }
        *marks = found;
        return;
    }
}

+ (void)keep:(NSString *)key place:(const MGBookPlace *)place marks:(NSArray<NSValue *> *)marks {
    if (!self.isOn) place = NULL;
    NSMutableArray<NSString *> *lines = self.lines;
    NSUInteger before = lines.count;
    [lines filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *line, id _) { return ![line hasPrefix:[key stringByAppendingString:@"="]]; }]];
    if (place || marks.count) {
        NSMutableString *line = [NSMutableString stringWithFormat:@"%@=", key];
        if (place) [line appendFormat:@"%u:%u", place->block, place->at];
        for (NSValue *v in marks) { MGBookPlace p = MGBookPlaceOf(v); [line appendFormat:@";%u:%u", p.block, p.at]; }
        [lines insertObject:line atIndex:0];
        if (lines.count > MostBooks) [lines removeObjectsInRange:NSMakeRange(MostBooks, lines.count - MostBooks)];
    } else if (lines.count == before) return;
    [NSFileManager.defaultManager createDirectoryAtPath:self.file.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [[[lines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"] writeToFile:self.file atomically:YES encoding:NSUTF8StringEncoding error:nil];
}
+ (BOOL)isOn { NSUserDefaults *d = NSUserDefaults.standardUserDefaults; return ![d objectForKey:@"bookPlaces"] || [d boolForKey:@"bookPlaces"]; }
+ (void)forgetAll { unlink(self.file.fileSystemRepresentation); }
@end
