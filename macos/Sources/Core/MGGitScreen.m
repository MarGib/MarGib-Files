#import "MGGitScreen.h"
#import "MGGitParts.h"

const MGGitInk MGGitPlain = { -1, NO, NO, NO };
enum { Most = 5 << 20, Longest = 4000 };   // longer lines stop here, because no text view shows them without a delay

@interface MGGitPrinted () {
@public
    NSMutableString *_text;
    MGGitInk _look;
}
@end
@implementation MGGitPrinted
@end

static BOOL Same(MGGitInk a, MGGitInk b) { return a.color == b.color && a.isBold == b.isBold && a.isDim == b.isDim && a.isReversed == b.isReversed; }

/// One of the eight, so that it fits every theme. Grey is written as any other text.
static int8_t OfLight(int red, int green, int blue) {
    int most = MAX(red, MAX(green, blue)), least = MIN(red, MIN(green, blue));
    if (most - least < 40) return -1;
    #define THERE(part) ((part - least) * 2 > most - least)
    return (int8_t)(THERE(red) + 2 * THERE(green) + 4 * THERE(blue));
    #undef THERE
}
static int8_t Nearest(int number) {
    if (number < 16) return (int8_t)(number % 8);
    return number > 231 ? -1 : OfLight((number - 16) / 36 * 51, (number - 16) / 6 % 6 * 51, (number - 16) % 6 * 51);
}

@implementation MGGitScreen {
    // Only for the thread that adds.
    NSMutableData *_line;
    MGGitInk _look;
    NSMutableArray<MGGitPrinted *> *_made;
    // For both, with a lock around them. Nothing slow happens inside.
    NSMutableArray<MGGitPrinted *> *_pieces;
    NSUInteger _first, _size;
    BOOL _isCut;
}

+ (NSUInteger)most { return Most; }
- (instancetype)init {
    self = [super init];
    _line = [NSMutableData data]; _made = [NSMutableArray array]; _pieces = [NSMutableArray array]; _look = MGGitPlain;
    return self;
}

- (void)add:(const char *)bytes length:(NSUInteger)length {
    @autoreleasepool {
        const char *end = bytes + length;
        while (bytes < end) {
            const char *stop = memchr(bytes, '\n', end - bytes);
            NSUInteger size = (stop ?: end) - bytes, room = Longest * 8 > _line.length ? Longest * 8 - _line.length : 0;
            [_line appendBytes:bytes length:MIN(size, room)];
            if (stop) {
                [self read];
                // An end of a line has no colour, and in the piece before it a long output needs far fewer of them.
                MGGitInk look = _made.count ? _made.lastObject.look : MGGitPlain;
                [self push:@"\n" look:look.isReversed ? MGGitPlain : look];
            }
            bytes += size + (stop != NULL);
        }
        [self give];
    }
}
- (void)finish { [self read]; [self give]; }

- (void)give {
    @synchronized (self) {
        for (MGGitPrinted *p in _made) _size += p.text.length;
        [_pieces addObjectsFromArray:_made];
        while (_size > Most) { _size -= _pieces[_first++].text.length; _isCut = YES; }
        if (_first > 1000 && _first > _pieces.count / 2) { [_pieces removeObjectsInRange:NSMakeRange(0, _first)]; _first = 0; }
    }
    [_made removeAllObjects];
}

- (NSArray<MGGitPrinted *> *)take:(NSUInteger)most cut:(BOOL *)cut {
    @synchronized (self) {
        NSUInteger size = 0, end = _first;
        while (size < most && end < _pieces.count) size += _pieces[end++].text.length;
        NSArray *taken = [_pieces subarrayWithRange:NSMakeRange(_first, end - _first)];
        _first = end;
        if (_first == _pieces.count) { [_pieces removeAllObjects]; _first = 0; }
        _size -= size;
        if (cut) *cut = _isCut;
        _isCut = NO;
        return taken;
    }
}
- (NSUInteger)waiting { @synchronized (self) { return _size; } }

- (void)push:(NSString *)text look:(MGGitInk)look {
    if (!text.length) return;
    MGGitPrinted *last = _made.lastObject;
    if (last && Same(last->_look, look) && last->_text.length < 4096) { [last->_text appendString:text]; return; }
    MGGitPrinted *piece = [MGGitPrinted new];
    piece->_text = text.mutableCopy;
    piece->_look = look;
    [_made addObject:piece];
}

/// One line without its end.
- (void)read {
    if (!_line.length) return;
    // Nearly every line is short and has neither colours nor addresses.
    NSString *text = MGUTF8(_line);
    _line.length = 0;
    while ([text hasSuffix:@"\r"]) text = [text substringToIndex:text.length - 1];
    // Only what a terminal would show in the end.
    NSString *shown = nil;
    if (MGCut(text, @"\r", YES, NULL, &shown)) text = shown;
    if (MGHas(text, @"@")) text = [MGGitAddress cleaned:text];
    NSUInteger end = text.length, count = 0, start = 0;
    unichar *signs = malloc((end + 1) * sizeof *signs), *plain = malloc((end + 1) * sizeof *plain);
    [text getCharacters:signs range:NSMakeRange(0, end)];
    #define PUSH() do { [self push:[NSString stringWithCharacters:plain length:start] look:_look]; start = 0; } while (0)
    for (NSUInteger i = 0; i < end; i++) {
        unichar c = signs[i];
        if (c == 0x1b || c == 0x9b) {
            unichar kind = c == 0x9b ? '[' : ++i < end ? signs[i] : 0;
            if (kind == '[') {
                NSUInteger from = ++i;
                while (i < end && signs[i] >= 0x20 && signs[i] <= 0x3f) i++;
                if (i < end && signs[i] == 'm') { PUSH(); [self setLook:[text substringWithRange:NSMakeRange(from, i - from)]]; }
            } else if (kind && kind < 128 && strchr("]PX^_", kind)) {   // titles, links and whole programs for a terminal, up to their end
                for (i++; i < end && signs[i] != 7 && signs[i] != 0x9c; i++) if (signs[i] == 0x1b && i + 1 < end && signs[i + 1] == '\\') { i++; break; }
            } else if (kind >= 0x20 && kind <= 0x2f) i++;   // one more letter belongs to these
            continue;
        }
        // Signs that cannot be seen, or that turn the direction of the text.
        if ((c < 0x20 && c != '\t') || (c >= 0x7f && c < 0xa0) || (c >= 0x202a && c <= 0x202e) || (c >= 0x2066 && c <= 0x2069) || c == 0x2028 || c == 0x2029) continue;
        if (count >= Longest && !CFStringIsSurrogateLowCharacter(c)) { plain[start++] = 0x2026; break; }
        plain[start++] = c;
        count++;
    }
    PUSH();
    #undef PUSH
    free(signs);
    free(plain);
}

- (void)setLook:(NSString *)numbers {
    NSArray<NSString *> *all = [[numbers stringByReplacingOccurrencesOfString:@":" withString:@";"] componentsSeparatedByString:@";"];
    for (NSUInteger i = 0; i < all.count; i++) {
        int number = all[i].intValue;
        int (^next)(NSUInteger) = ^(NSUInteger by) { return i + by < all.count ? MIN(MAX(all[i + by].intValue, 0), 255) : 0; };
        if (number == 0) _look = MGGitPlain;
        else if (number == 1) _look.isBold = YES;
        else if (number == 2) _look.isDim = YES;
        else if (number == 7) _look.isReversed = YES;
        else if (number == 22) _look.isBold = _look.isDim = NO;
        else if (number == 27) _look.isReversed = NO;
        else if (number >= 30 && number <= 37) _look.color = (int8_t)(number - 30);
        else if (number >= 90 && number <= 97) _look.color = (int8_t)(number - 90);
        else if (number == 39) _look.color = -1;
        else if (number == 38 || number == 48) {
            int kind = next(1);
            int8_t color = kind == 5 ? Nearest(next(2)) : kind == 2 ? OfLight(next(2), next(3), next(4)) : -1;
            if (number == 38) _look.color = color;
            i += kind == 5 ? 2 : kind == 2 ? 4 : 1;
        }
    }
}
@end
