#import "MGPattern.h"

typedef struct { BOOL not, above; uint8_t kind; double limit; NSUInteger at, length; } Rule;   // kind: 0 a name, 1 a size, 2 an age in seconds

@implementation MGPattern {
    Rule *_rules;
    NSUInteger _count;
    NSMutableData *_text;    // the names of all rules, folded
    BOOL _names, _part;
    time_t _now;
}

static NSString *Folded(NSString *s) { return [s.precomposedStringWithCanonicalMapping stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil]; }

/// `*` is any text and `?` one character; nothing else has a meaning.
static BOOL Fits(const unichar *p, NSUInteger n, const unichar *s, NSUInteger m) {
    NSUInteger i = 0, j = 0, star = NSNotFound, from = 0;
    while (j < m) {
        if (i < n && p[i] == '*') { star = i++; from = j; }
        else if (i < n && (p[i] == s[j] || p[i] == '?')) { BOOL pair = p[i] == '?' && CFStringIsSurrogateHighCharacter(s[j]) && j + 1 < m; i++; j += pair ? 2 : 1; }
        else if (star != NSNotFound) { i = star + 1; j = ++from; }
        else return NO;
    }
    while (i < n && p[i] == '*') i++;
    return i == n;
}

- (BOOL)add:(NSString *)piece not:(BOOL)no quoted:(BOOL)quoted {
    Rule r = { .not = no };
    unichar first = [piece characterAtIndex:0];
    if (!quoted && (first == '<' || first == '>')) {
        r.above = first == '>';
        NSString *rest = [[piece substringFromIndex:1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        NSUInteger at = 0, dots = 0;
        while (at < rest.length) {
            unichar c = [rest characterAtIndex:at];
            if ((c == '.' || c == ',') && at && !dots && at + 1 < rest.length && [rest characterAtIndex:at + 1] >= '0' && [rest characterAtIndex:at + 1] <= '9') dots++;
            else if (c < '0' || c > '9') break;
            at++;
        }
        NSString *unit = [[rest substringFromIndex:at] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].uppercaseString;
        if (!at) return NO;
        double n = [[rest substringToIndex:at] stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
        NSNumber *size = @{ @"": @0, @"B": @0, @"K": @1, @"KB": @1, @"M": @2, @"MB": @2, @"G": @3, @"GB": @3, @"T": @4, @"TB": @4 }[unit], *age = @{ @"H": @3600, @"D": @86400, @"W": @604800, @"Y": @31536000 }[unit];
        if (!size && !age) return NO;
        r.kind = size ? 1 : 2;
        r.limit = size ? floor(n * pow(1024, size.intValue)) : n * age.doubleValue;
    } else {
        NSString *t = Folded(piece);
        if ([t isEqualToString:@"*.*"]) t = @"*";
        if (_part && [t rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"*?"]].location == NSNotFound) t = [NSString stringWithFormat:@"*%@*", t];
        r.at = _text.length / sizeof(unichar);
        r.length = t.length;
        _text.length += t.length * sizeof(unichar);
        [t getCharacters:(unichar *)_text.mutableBytes + r.at range:NSMakeRange(0, t.length)];
        _names |= !no;
    }
    _rules = realloc(_rules, (_count + 1) * sizeof(Rule));
    _rules[_count++] = r;
    return YES;
}

+ (instancetype)of:(NSString *)text part:(BOOL)part {
    MGPattern *p = [MGPattern new];
    p->_part = part;
    p->_text = [NSMutableData data];
    p->_now = time(NULL);
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    NSMutableString *piece = [NSMutableString string];
    __block BOOL quoted = NO, first = NO;   // quotes switch off the meaning of ; ! < and >
    BOOL inside = NO;
    void (^end)(void) = ^{
        NSString *t = [piece stringByTrimmingCharactersInSet:space], *whole = t;
        BOOL no = !first && [t hasPrefix:@"!"];
        if (no) t = [[t substringFromIndex:1] stringByTrimmingCharactersInSet:space];
        if (t.length && ![p add:t not:no quoted:quoted] && !p->_mistake) p->_mistake = whole;
        piece.string = @"";
        quoted = first = NO;
    };
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '"') {
            if (!inside && ![piece stringByTrimmingCharactersInSet:space].length) first = YES;
            inside = !inside;
            quoted = YES;
        } else if (c == ';' && !inside) end();
        else [piece appendFormat:@"%C", c];
    }
    end();
    return p;
}
- (void)dealloc { free(_rules); }
- (BOOL)isEmpty { return !_count && !_mistake; }

- (BOOL)fits:(NSString *)name size:(int64_t)size known:(BOOL)known modified:(time_t)modified {
    if (_mistake && !_part) return NO;
    if (!_count) return _part;
    const unichar *texts = _text.bytes;
    unichar here[256], *s = here;
    NSUInteger length = 0;
    BOOL ready = NO, some = !_names, fits = YES;
    for (NSUInteger i = 0; i < _count && fits; i++) {
        const Rule *r = &_rules[i];
        BOOL hit;
        if (r->kind) hit = r->kind == 1 ? known && (r->above ? size > r->limit : size < r->limit) : modified && (r->above ? _now - modified > r->limit : _now - modified < r->limit);
        else {
            if (!r->not && some) continue;
            if (!ready) {
                NSString *folded = Folded(name);
                length = folded.length;
                if (length > 256) s = malloc(length * sizeof(unichar));
                [folded getCharacters:s range:NSMakeRange(0, length)];
                ready = YES;
            }
            hit = Fits(texts + r->at, r->length, s, length);
        }
        if (r->not) fits = !hit;
        else if (r->kind) fits = hit;
        else some |= hit;
    }
    if (s != here) free(s);
    return fits && some;
}
- (BOOL)fits:(MGItem *)it { return !it->isParent && [self fits:it->name size:it->size known:!it->isFolder || it->sizeKnown modified:it->modified]; }
@end

@implementation MGNewNames
+ (NSArray<NSString *> *)from:(NSString *)text names:(NSArray<NSString *> *)names folders:(NSIndexSet *)folders {
    NSString *(^plain)(NSString *) = ^(NSString *t) { return [t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; };
    if (!plain(text).length) return names;
    BOOL many = names.count > 1;
    if (many && ![text containsString:@"[C]"] && ![text containsString:@"[N]"]) return nil;
    int digits = 2;
    for (NSUInteger n = names.count; n >= 100; n /= 10) digits++;
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSUInteger i = 0; i < names.count; i++) {
        NSString *name = names[i], *ending = @"", *form = text;
        NSUInteger dot = [folders containsIndex:i] ? NSNotFound : [name rangeOfString:@"." options:NSBackwardsSearch].location;
        if (dot != NSNotFound && dot > 4 && [[name substringToIndex:dot] hasSuffix:@".tar"]) dot -= 4;   // photos.tar.gz keeps both endings
        if (dot != NSNotFound && dot > 0) { ending = [name substringFromIndex:dot]; name = [name substringToIndex:dot]; }
        if (many && ending.length && [Folded(form) hasSuffix:Folded(ending)]) form = [form substringToIndex:form.length - ending.length];
        NSMutableString *made = [NSMutableString string];
        // Marks inside of the old name stay as they are, so the text is gone through once.
        for (NSUInteger at = 0; at < form.length;) {
            NSString *mark = at + 3 <= form.length ? [form substringWithRange:NSMakeRange(at, 3)] : @"";
            if ([mark isEqualToString:@"[C]"]) { [made appendFormat:@"%0*lu", digits, i + 1]; at += 3; }
            else if ([mark isEqualToString:@"[N]"]) { [made appendString:name]; at += 3; }
            else { [made appendFormat:@"%C", [form characterAtIndex:at]]; at++; }
        }
        if (many) [made appendString:ending];
        [out addObject:made];
    }
    return out;
}
@end
