#import "MGHyphens.h"

NSString *MGReadingFile(NSString *name) { return [[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Reading"] stringByAppendingPathComponent:name]; }

enum { LongestWord = 100, LongestPattern = 24 };
/// Letters, and the numbers between them: an odd one allows a division, a larger one wins.
typedef struct { uint32_t letters, numbers; uint8_t length; } Pattern;

@implementation MGHyphens {
    unichar *_letters;
    uint8_t *_numbers;
    Pattern *_table;      // open addresses, a power of two
    uint32_t _mask;
    int _longest, _before, _after;
}

+ (instancetype)of:(NSString *)language {
    static NSMutableDictionary<NSString *, id> *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ known = [NSMutableDictionary dictionary]; });
    NSString *code = [language.lowercaseString componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"-_"]].firstObject;
    BOOL polish = [code isEqualToString:@"pl"] || [code isEqualToString:@"pol"], english = [code isEqualToString:@"en"] || [code isEqualToString:@"eng"];
    if (!polish && !english) return nil;
    NSString *name = polish ? @"pl" : @"en";
    @synchronized(known) {
        if (!known[name]) {
            NSString *text = [NSString stringWithContentsOfFile:MGReadingFile([name stringByAppendingString:@".txt"]) encoding:NSUTF8StringEncoding error:nil];
            known[name] = text ? [[self alloc] initWith:text before:2 after:polish ? 2 : 3] : NSNull.null;
        }
        id found = known[name];
        return found == NSNull.null ? nil : found;
    }
}

static uint32_t Mix(uint32_t sum, unichar c) { return (sum ^ c) * 16777619u; }
enum { Start = 2166136261u };

- (instancetype)initWith:(NSString *)text before:(int)before after:(int)after {
    if (!(self = [super init])) return nil;
    _before = before;
    _after = after;
    NSUInteger size = text.length, used = 0, count = 0;
    unichar *all = malloc(MAX(1u, size) * sizeof *all);
    [text getCharacters:all range:NSMakeRange(0, size)];
    _letters = malloc((size + 1) * sizeof *_letters);
    _numbers = calloc(size + 1, 1);
    _mask = 16383;
    while (_mask < size / 2) _mask = _mask * 2 + 1;
    _table = calloc(_mask + 1, sizeof *_table);
    for (NSUInteger i = 0; i < size;) {
        if (all[i] == '%') { while (i < size && all[i] != '\n') i++; continue; }
        if (all[i] <= ' ') { i++; continue; }
        // One number more than letters.
        uint32_t from = (uint32_t)used, sum = Start;
        int length = 0;
        for (; i < size && all[i] > ' '; i++) {
            if (all[i] >= '0' && all[i] <= '9') { _numbers[from + length] = (uint8_t)(all[i] - '0'); continue; }
            _letters[from + length++] = all[i];
            sum = Mix(sum, all[i]);
        }
        if (!length || length > LongestPattern) { memset(_numbers + from, 0, length + 1); continue; }
        used += length + 1;
        uint32_t at = sum & _mask;
        while (_table[at].length) at = (at + 1) & _mask;
        _table[at] = (Pattern){ from, from, (uint8_t)length };
        _longest = MAX(_longest, length);
        count++;
    }
    free(all);
    return count ? self : nil;
}
- (void)dealloc { free(_letters); free(_numbers); free(_table); }

- (BOOL)divide:(const unichar *)word length:(NSUInteger)length places:(BOOL *)places {
    memset(places, 0, length * sizeof *places);
    if (length < 5 || length > LongestWord) return NO;
    unichar whole[LongestWord + 2];
    uint8_t numbers[LongestWord + 3] = { 0 };
    // A letter that becomes two when it is small would shift everything after it.
    CFMutableStringRef small = CFStringCreateMutable(NULL, 0);
    CFStringAppendCharacters(small, word, (CFIndex)length);
    CFStringLowercase(small, NULL);
    BOOL same = CFStringGetLength(small) == (CFIndex)length;
    whole[0] = whole[length + 1] = '.';
    if (same) CFStringGetCharacters(small, CFRangeMake(0, (CFIndex)length), whole + 1);
    CFRelease(small);
    if (!same) return NO;
    int all = (int)length + 2;
    for (int from = 0; from < all; from++) {
        uint32_t sum = Start;
        for (int count = 1; count <= _longest && from + count <= all; count++) {
            sum = Mix(sum, whole[from + count - 1]);
            for (uint32_t at = sum & _mask; _table[at].length; at = (at + 1) & _mask) {
                const Pattern *p = _table + at;
                if (p->length != count || memcmp(_letters + p->letters, whole + from, count * sizeof *whole)) continue;
                for (int i = 0; i <= count; i++) numbers[from + i] = MAX(numbers[from + i], _numbers[p->numbers + i]);
                break;
            }
        }
    }
    BOOL any = NO;
    for (int n = _before; n <= (int)length - _after; n++) if (numbers[n + 1] & 1) places[n] = any = YES;
    return any;
}
@end
