#import "MGSyntax.h"
#import <wctype.h>

enum { MaxStrings = 12, MaxComments = 4, MaxPrefixes = 8 };

typedef struct { unichar c[8]; uint8_t n; } Mark;
typedef struct { Mark open, close, escape; BOOL multiline, lineStart, single; } Quote;
typedef struct { Mark open, close; BOOL lineStart; } Block;
typedef struct { Mark mark; MGRole role; } Prefix;

/// What is still open at the end of a line.
typedef NS_ENUM(uint8_t, Open) { OpenNothing, OpenComment, OpenString, OpenHeredoc, OpenTag, OpenTagString, OpenData, OpenEmbedded };
@interface MGOpen : NSObject {
@public
    Open kind;
    uint32_t index, depth;   // which quote or comment, how deep; the inner state of an embedded language
    unichar quote;
    NSString *word;          // of the heredoc, or the name of the tag
}
@end
@implementation MGOpen
@end

@interface MGRule : NSObject {
@public
    NSRegularExpression *match;
    NSArray<NSNumber *> *roles;
    NSString *first;
    BOOL atWord;
}
@end
@implementation MGRule
@end

static NSMutableArray<MGOpen *> *opens;          // a state is a place in this list
static NSMutableDictionary<NSString *, NSNumber *> *known;

static uint32_t Remember(Open kind, uint32_t index, uint32_t depth, unichar quote, NSString *word) {
    NSString *key = [NSString stringWithFormat:@"%d %u %u %d %@", kind, index, depth, quote, word ?: @""];
    NSNumber *old = known[key];
    if (old) return old.unsignedIntValue;
    MGOpen *o = [MGOpen new];
    o->kind = kind; o->index = index; o->depth = depth; o->quote = quote; o->word = [word copy];
    [opens addObject:o];
    known[key] = @(opens.count - 1);
    return (uint32_t)opens.count - 1;
}

static MGRole RoleNamed(NSString *name) {
    static NSDictionary *roles;
    if (!roles) roles = @{ @"comment": @(MGRoleComment), @"keyword": @(MGRoleKeyword), @"string": @(MGRoleString), @"number": @(MGRoleNumber),
                           @"type": @(MGRoleType), @"function": @(MGRoleFunction), @"error": @(MGRoleError) };
    return [roles[name ?: @""] unsignedCharValue];
}

static Mark MarkOf(NSString *s) {
    Mark m = {0};
    m.n = MIN(s.length, 8u);
    [s getCharacters:m.c range:NSMakeRange(0, m.n)];
    return m;
}

/// In the table \w, \d and \s mean ASCII only, in all three systems.
static NSRegularExpression *Pattern(NSString *source, BOOL anyCase) {
    NSMutableString *out = [NSMutableString string];
    BOOL inside = NO;
    for (NSUInteger i = 0; i < source.length; i++) {
        unichar c = [source characterAtIndex:i];
        if (c == '\\' && i + 1 < source.length) {
            unichar next = [source characterAtIndex:++i];
            NSString *set = next == 'w' ? @"A-Za-z0-9_" : next == 'd' ? @"0-9" : next == 's' ? @" \\t\\r\\n\\f\\u000B" : nil;
            if (!set) [out appendFormat:@"\\%C", next];
            else [out appendFormat:inside ? @"%@" : @"[%@]", set];
            continue;
        }
        if (c == '[') inside = YES; else if (c == ']') inside = NO;
        [out appendFormat:@"%C", c];
    }
    NSError *error;
    NSRegularExpression *r = [NSRegularExpression regularExpressionWithPattern:out options:anyCase ? NSRegularExpressionCaseInsensitive : 0 error:&error];
    NSCAssert(r, @"%@", error);
    return r;
}

#pragma mark Characters

static BOOL IsLetter(unichar c) {
    if (c < 128) return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
    static CFCharacterSetRef letters;
    if (!letters) letters = CFCharacterSetGetPredefined(kCFCharacterSetLetter);
    return CFCharacterSetIsCharacterMember(letters, c);
}
static BOOL IsWord(unichar c) { return (c >= '0' && c <= '9') || IsLetter(c); }
static BOOL IsSpace(unichar c) { return c == ' ' || (c >= 9 && c <= 13) || c == 0xA0; }
static BOOL In(const Mark *set, unichar c) { for (int i = 0; i < set->n; i++) if (set->c[i] == c) return YES; return NO; }
static BOOL At(const unichar *s, NSUInteger n, NSUInteger i, const Mark *m) {
    if (!m->n || i + m->n > n) return NO;
    for (int k = 0; k < m->n; k++) if (s[i + k] != m->c[k]) return NO;
    return YES;
}
static BOOL Blank(const unichar *s, NSUInteger n) { for (NSUInteger i = 0; i < n; i++) if (!IsSpace(s[i])) return NO; return YES; }
static unichar Low(unichar c) { return c < 128 ? (c >= 'A' && c <= 'Z' ? c + 32 : c) : (unichar)towlower(c); }

static uint64_t Hash(const unichar *s, NSUInteger n, BOOL low) {
    uint64_t h = 14695981039346656037ull;
    for (NSUInteger i = 0; i < n; i++) h = (h ^ (low ? Low(s[i]) : s[i])) * 1099511628211ull;
    return h ?: 1;
}

static void Put(MGPieces *p, NSUInteger from, NSUInteger to, MGRole role) {
    if (!p || !role || to <= from) return;
    if (p->count == p->room) p->list = realloc(p->list, (p->room = MAX(64u, p->room * 2)) * sizeof(MGPiece));
    p->list[p->count++] = (MGPiece){ (uint32_t)from, (uint32_t)(to - from), role };
}

/// 0x1F, 0b01, 12, 1_000, 1.5e-3, with letters or % behind: the pattern `number` of the table, by hand because numbers are many.
static NSUInteger NumberEnd(const unichar *s, NSUInteger n, NSUInteger i) {
    #define DIGIT(c) ((c) >= '0' && (c) <= '9')
    #define ASCII(c) (((c) >= 'a' && (c) <= 'z') || ((c) >= 'A' && (c) <= 'Z'))
    if (s[i] == '0' && i + 2 < n && Low(s[i + 1]) == 'x') {
        NSUInteger j = i + 2;
        while (j < n && (DIGIT(s[j]) || s[j] == '_' || (Low(s[j]) >= 'a' && Low(s[j]) <= 'f'))) j++;
        if (j > i + 2) return j;
    }
    if (s[i] == '0' && i + 2 < n && Low(s[i + 1]) == 'b') {
        NSUInteger j = i + 2;
        while (j < n && (s[j] == '0' || s[j] == '1' || s[j] == '_')) j++;
        if (j > i + 2) return j;
    }
    while (i < n && (DIGIT(s[i]) || s[i] == '_')) i++;
    if (i + 1 < n && s[i] == '.' && DIGIT(s[i + 1])) { i++; while (i < n && (DIGIT(s[i]) || s[i] == '_')) i++; }
    if (i + 1 < n && Low(s[i]) == 'e') {
        NSUInteger j = i + 1 + (s[i + 1] == '+' || s[i + 1] == '-');
        if (j < n && DIGIT(s[j])) { while (j < n && DIGIT(s[j])) j++; i = j; }
    }
    while (i < n && (ASCII(s[i]) || s[i] == '%')) i++;
    return i;
}

/// Where the string that is open at i ends.
static NSUInteger StringEnd(const unichar *s, NSUInteger n, NSUInteger i, const Quote *q, BOOL *closed) {
    while (i < n) {
        if (q->escape.n == 2 && At(s, n, i, &q->escape)) { i += 2; continue; }
        if (q->escape.n == 1 && s[i] == q->escape.c[0]) { i += 2; continue; }
        if (At(s, n, i, &q->close)) { *closed = YES; return i + q->close.n; }
        i++;
    }
    *closed = NO;
    return n;
}

static NSUInteger CommentEnd(const unichar *s, NSUInteger n, NSUInteger i, const Block *b, uint32_t *depth, BOOL nested) {
    while (i < n) {
        if (At(s, n, i, &b->close) && !(b->lineStart && i)) {
            i += b->close.n;
            if (!--*depth) return b->lineStart ? n : i;
        } else if (nested && At(s, n, i, &b->open)) { ++*depth; i += b->open.n; }
        else i++;
    }
    return n;
}

/// 'a', '\n', '\u{1F600}', but not the 'a of a lifetime.
static BOOL IsSingle(const unichar *s, NSUInteger n, NSUInteger i) {
    if (i + 2 >= n) return NO;
    if (s[i + 1] != '\\') return s[i + 1] != '\'' && (s[i + 2] == '\'' || (CFStringIsSurrogateHighCharacter(s[i + 1]) && i + 3 < n && s[i + 3] == '\''));
    if (s[i + 2] == 'u' && i + 3 < n && s[i + 3] == '{') { NSUInteger j = i + 4; while (j < n && s[j] != '}') j++; return j + 1 < n && s[j + 1] == '\''; }
    if (s[i + 2] == 'x' && i + 5 < n && s[i + 5] == '\'') return YES;
    return i + 3 < n && s[i + 3] == '\'';
}

#pragma mark Language

@implementation MGSyntax {
    NSArray<NSString *> *_extensions, *_files, *_programs;
    Quote _quotes[MaxStrings];
    Block _blocks[MaxComments];
    Mark _lines[MaxComments];
    Prefix _prefixes[MaxPrefixes];
    int _quoteCount, _blockCount, _lineCount, _prefixCount;
    Mark _extra, _end, _key;
    BOOL _nested, _anyCase, _functions, _capitals, _prefixPlain, _atStart, _needsSpace, _plain, _markup;
    NSArray<MGRule *> *_rules, *_inline;
    NSRegularExpression *_heredoc;
    NSDictionary<NSString *, NSString *> *_embedded;
    uint64_t *_words;    // open addressing: a hash, and its role in a second table
    MGRole *_roles;
    NSUInteger _room;
}

static NSArray<MGSyntax *> *all;

+ (NSArray<MGSyntax *> *)all {
    if (all) return all;
    opens = [NSMutableArray arrayWithObject:[MGOpen new]];
    known = [NSMutableDictionary dictionary];
    NSData *data = [NSData dataWithContentsOfFile:[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"syntax.json"]];
    NSDictionary *table = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *d in table[@"languages"]) [list addObject:[[self alloc] initWithTable:d]];
    return all = list;
}

+ (MGSyntax *)withID:(NSString *)identifier {
    for (MGSyntax *s in self.all) if ([s.identifier isEqualToString:identifier]) return s;
    return nil;
}

+ (MGSyntax *)forFile:(NSString *)name firstLine:(NSString *)line {
    for (MGSyntax *s in self.all) if ([s->_files containsObject:name]) return s;
    NSString *extension = name.pathExtension.lowercaseString;
    if (extension.length) for (MGSyntax *s in self.all) if ([s->_extensions containsObject:extension]) return s;
    if ([line hasPrefix:@"#!"]) {
        for (NSString *part in [[line substringFromIndex:2] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
            NSString *word = part.lastPathComponent;
            if (!word.length || [word isEqualToString:@"env"] || [word hasPrefix:@"-"]) continue;
            NSUInteger n = word.length;
            while (n && (([word characterAtIndex:n - 1] >= '0' && [word characterAtIndex:n - 1] <= '9') || [word characterAtIndex:n - 1] == '.')) n--;
            word = [word substringToIndex:n];
            for (MGSyntax *s in self.all) if ([s->_programs containsObject:word]) return s;
            break;
        }
    }
    return [line hasPrefix:@"<?xml"] ? [self withID:@"xml"] : nil;
}

- (instancetype)initWithTable:(NSDictionary *)d {
    self = [super init];
    _identifier = d[@"id"]; _name = d[@"name"];
    _extensions = d[@"ext"]; _files = d[@"files"]; _programs = d[@"shebang"];
    for (NSDictionary *s in d[@"strings"]) if (_quoteCount < MaxStrings)
        _quotes[_quoteCount++] = (Quote){ MarkOf(s[@"open"]), MarkOf(s[@"close"]), MarkOf(s[@"escape"]), [s[@"multiline"] boolValue], [s[@"lineStart"] boolValue], [s[@"char"] boolValue] };
    for (NSDictionary *b in d[@"blockComment"]) if (_blockCount < MaxComments)
        _blocks[_blockCount++] = (Block){ MarkOf(b[@"open"]), MarkOf(b[@"close"]), [b[@"lineStart"] boolValue] };
    for (NSString *c in d[@"lineComment"]) if (_lineCount < MaxComments) _lines[_lineCount++] = MarkOf(c);
    NSDictionary *prefixes = d[@"prefixes"];
    for (NSString *p in [prefixes.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [@(b.length) compare:@(a.length)]; }])
        if (_prefixCount < MaxPrefixes) _prefixes[_prefixCount++] = (Prefix){ MarkOf(p), RoleNamed(prefixes[p]) };
    _extra = MarkOf(d[@"wordChars"]); _end = MarkOf(d[@"wordEnd"]); _key = MarkOf(d[@"key"]);
    _nested = [d[@"nestedComments"] boolValue]; _anyCase = [d[@"caseInsensitive"] boolValue];
    _functions = [d[@"functions"] boolValue]; _capitals = [d[@"capitalTypes"] boolValue]; _prefixPlain = [d[@"prefixPlain"] boolValue];
    _atStart = [d[@"commentAtStart"] boolValue]; _needsSpace = [d[@"commentNeedsSpace"] boolValue];
    _plain = [d[@"plain"] boolValue]; _markup = [d[@"markup"] boolValue]; _useTabs = [d[@"useTabs"] boolValue];
    _embedded = d[@"embed"]; _indentAfter = d[@"indentAfter"];
    _lineComment = d[@"commentWith"] ?: [d[@"lineComment"] firstObject];
    _commentOpen = [d[@"blockComment"] firstObject][@"open"]; _commentClose = [d[@"blockComment"] firstObject][@"close"];
    _rules = [self rules:d[@"lineRules"]]; _inline = [self rules:d[@"inline"]];
    if (d[@"heredoc"]) _heredoc = Pattern(d[@"heredoc"], NO);
    NSArray *lists = @[d[@"types"] ?: @[], d[@"keywords"] ?: @[], d[@"constants"] ?: @[]];   // the later ones win
    NSUInteger count = [lists[0] count] + [lists[1] count] + [lists[2] count];
    for (_room = 16; _room < count * 3; _room *= 2);
    _words = calloc(_room, sizeof *_words);
    _roles = calloc(_room, sizeof *_roles);
    for (int k = 0; k < 3; k++) for (NSString *word in lists[k]) {
        unichar c[64];
        NSUInteger n = MIN(word.length, 64u);
        [word getCharacters:c range:NSMakeRange(0, n)];
        uint64_t h = Hash(c, n, _anyCase);
        NSUInteger at = h & (_room - 1);
        while (_words[at] && _words[at] != h) at = (at + 1) & (_room - 1);
        _words[at] = h;
        _roles[at] = k == 2 ? MGRoleNumber : k == 1 ? MGRoleKeyword : MGRoleType;
    }
    return self;
}
- (void)dealloc { free(_words); free(_roles); }

- (NSArray<MGRule *> *)rules:(NSArray<NSDictionary *> *)table {
    NSMutableArray *list = [NSMutableArray array];
    for (NSDictionary *d in table) {
        MGRule *r = [MGRule new];
        r->match = Pattern(d[@"match"], _anyCase);
        NSMutableArray *roles = [NSMutableArray array];
        for (NSString *name in d[@"roles"] ?: @[d[@"role"]]) [roles addObject:@(RoleNamed(name))];
        r->roles = roles; r->first = d[@"first"]; r->atWord = [d[@"atWord"] boolValue];
        [list addObject:r];
    }
    return list.count ? list : nil;
}

- (MGRole)roleOf:(const unichar *)word length:(NSUInteger)n {
    uint64_t h = Hash(word, n, _anyCase);
    for (NSUInteger at = h & (_room - 1); _words[at]; at = (at + 1) & (_room - 1)) if (_words[at] == h) return _roles[at];
    return MGRolePlain;
}

- (uint32_t)scan:(const unichar *)s length:(NSUInteger)n state:(uint32_t)state pieces:(MGPieces *)out {
    if (out) out->count = 0;
    return [self scan:s length:n state:state into:out];
}

- (uint32_t)scan:(const unichar *)s length:(NSUInteger)n state:(uint32_t)state into:(MGPieces *)out {
    if (_markup) return [self markup:s length:n state:state into:out];
    NSUInteger i = 0;
    MGOpen *open = opens[state];
    BOOL closed;
    if (open->kind == OpenHeredoc) {
        Put(out, 0, n, MGRoleString);
        NSString *line = [[NSString stringWithCharacters:s length:n] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        return [line isEqualToString:open->word] || [[line stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@";"]] isEqualToString:open->word] ? 0 : state;
    }
    if (open->kind == OpenComment) {
        uint32_t depth = open->depth;
        Put(out, 0, i = CommentEnd(s, n, 0, &_blocks[open->index], &depth, _nested), MGRoleComment);
        if (depth) return Remember(OpenComment, open->index, depth, 0, nil);
    } else if (open->kind == OpenString) {
        Put(out, 0, i = StringEnd(s, n, 0, &_quotes[open->index], &closed), MGRoleString);
        if (!closed) return state;
    }
    __autoreleasing NSString *text = nil;   // only when a pattern needs it
    #define TEXT (text ?: (text = CFBridgingRelease(CFStringCreateWithCharactersNoCopy(NULL, s, (CFIndex)n, kCFAllocatorNull))))
    struct { NSUInteger from, to; MGRole role; } ready[4];   // what a rule for the whole line has coloured already
    int count = 0;
    if (!state && n) for (MGRule *r in _rules) {
        NSTextCheckingResult *m = [r->match firstMatchInString:TEXT options:0 range:NSMakeRange(0, n)];
        if (!m) continue;
        for (NSUInteger g = 0; g < r->roles.count && count < 4; g++) {
            NSRange x = [m rangeAtIndex:g + 1];
            if (x.location != NSNotFound && x.length) { ready[count].from = x.location; ready[count].to = NSMaxRange(x); ready[count++].role = r->roles[g].unsignedCharValue; }
        }
        break;
    }
    uint32_t after = 0;
    while (i < n) {
        int k;
        for (k = 0; k < count && ready[k].from != i; k++);
        if (k < count) { Put(out, i, ready[k].to, ready[k].role); i = ready[k].to; continue; }
        unichar c = s[i], before = i ? s[i - 1] : 0;
        BOOL found = NO;
        for (MGRule *r in _inline) {
            if ([r->first rangeOfString:[NSString stringWithCharacters:&c length:1] options:NSLiteralSearch].location == NSNotFound || (r->atWord && i && IsWord(before))) continue;
            NSRange x = [r->match rangeOfFirstMatchInString:TEXT options:NSMatchingAnchored | NSMatchingWithTransparentBounds | NSMatchingWithoutAnchoringBounds range:NSMakeRange(i, n - i)];
            if (x.location == NSNotFound || !x.length) continue;
            Put(out, i, NSMaxRange(x), r->roles[0].unsignedCharValue);
            i = NSMaxRange(x);
            found = YES;
            break;
        }
        if (found) continue;
        for (k = 0; k < _blockCount && !(At(s, n, i, &_blocks[k].open) && !(_blocks[k].lineStart && i)); k++);
        if (k < _blockCount) {
            uint32_t depth = 1;
            NSUInteger end = CommentEnd(s, n, i + _blocks[k].open.n, &_blocks[k], &depth, _nested);
            Put(out, i, end, MGRoleComment);
            i = end;
            if (depth) return Remember(OpenComment, k, depth, 0, nil);
            continue;
        }
        for (k = 0; k < _lineCount && !At(s, n, i, &_lines[k]); k++);
        if (k < _lineCount && !(_atStart && !Blank(s, i)) && !(_needsSpace && i && !IsSpace(before))) { Put(out, i, n, MGRoleComment); break; }
        if (_heredoc && c == '<' && i + 1 < n && s[i + 1] == '<') {
            NSTextCheckingResult *m = [_heredoc firstMatchInString:TEXT options:NSMatchingAnchored range:NSMakeRange(i, n - i)];
            if (m) {
                after = Remember(OpenHeredoc, 0, 0, 0, [TEXT substringWithRange:[m rangeAtIndex:1]]);
                Put(out, i, NSMaxRange(m.range), MGRoleString);
                i = NSMaxRange(m.range);
                continue;
            }
        }
        for (k = 0; k < _quoteCount; k++)
            if (At(s, n, i, &_quotes[k].open) && !(_quotes[k].lineStart && !Blank(s, i)) && !(_quotes[k].single && !IsSingle(s, n, i))) break;
        if (k < _quoteCount) {
            NSUInteger end = StringEnd(s, n, i + _quotes[k].open.n, &_quotes[k], &closed);
            BOOL key = closed && _key.n && [self key:s length:n at:end];
            Put(out, i, end, key ? MGRoleFunction : MGRoleString);
            i = end;
            if (!closed && _quotes[k].multiline) return Remember(OpenString, k, 0, 0, nil);
            continue;
        }
        if (_plain) { i++; continue; }
        if (c >= '0' && c <= '9' && !(i && (IsWord(before) || In(&_extra, before)))) {
            NSUInteger end = NumberEnd(s, n, i);
            Put(out, i, end, MGRoleNumber);
            i = end;
            continue;
        }
        for (k = 0; k < _prefixCount && !At(s, n, i, &_prefixes[k].mark); k++);
        if (k < _prefixCount && !(i && before == _prefixes[k].mark.c[_prefixes[k].mark.n - 1])) {
            const Mark *p = &_prefixes[k].mark;
            NSUInteger j = i + p->n;
            if (j < n && IsWord(s[j]) && !(p->n == 1 && p->c[0] == '.' && s[j] >= '0' && s[j] <= '9')) {
                while (j < n && (IsWord(s[j]) || (!_prefixPlain && In(&_extra, s[j])))) j++;
                Put(out, i, j, [self roleOf:s + i length:j - i] == MGRoleNumber ? MGRoleNumber : _prefixes[k].role);
                i = j;
                continue;
            }
        }
        if (IsLetter(c) || (c != '-' && In(&_extra, c))) {
            NSUInteger j = i + 1;
            while (j < n && (IsWord(s[j]) || In(&_extra, s[j]))) j++;
            if (j < n && In(&_end, s[j]) && !(j + 1 < n && s[j + 1] == '=')) j++;
            MGRole role = [self roleOf:s + i length:j - i];
            if (_key.n && [self key:s length:n at:j]) role = MGRoleFunction;
            if (!role && _functions && j < n && s[j] == '(') role = MGRoleFunction;
            if (!role && _capitals && c >= 'A' && c <= 'Z') for (NSUInteger x = i + 1; x < j; x++) if (s[x] >= 'a' && s[x] <= 'z') { role = MGRoleType; break; }
            Put(out, i, j, role);
            i = j;
            continue;
        }
        i++;
    }
    return after;
}

- (BOOL)key:(const unichar *)s length:(NSUInteger)n at:(NSUInteger)i {
    while (i < n && IsSpace(s[i])) i++;
    return At(s, n, i, &_key);
}

#pragma mark XML and HTML

static NSUInteger Find(const unichar *s, NSUInteger n, NSUInteger i, unichar c) { while (i < n && s[i] != c) i++; return i; }
static BOOL AsciiWord(unichar c) { return c < 128 && IsWord(c); }

/// </name at i or later, in any case of letters.
static NSUInteger CloseTag(const unichar *s, NSUInteger n, NSUInteger i, NSString *name) {
    NSUInteger m = name.length;
    for (; i + 2 + m <= n; i++) {
        if (s[i] != '<' || s[i + 1] != '/') continue;
        NSUInteger k = 0;
        while (k < m && Low(s[i + 2 + k]) == [name characterAtIndex:k]) k++;
        if (k == m && (i + 2 + m == n || !AsciiWord(s[i + 2 + m]))) return i;
    }
    return NSNotFound;
}

- (uint32_t)markup:(const unichar *)s length:(NSUInteger)n state:(uint32_t)state into:(MGPieces *)out {
    static const Mark dataOpen = { { '<','!','[','C','D','A','T','A' }, 8 }, dataClose = { { ']',']','>' }, 3 };
    NSUInteger i = 0;
    MGOpen *open = opens[state];
    while (i < n || open->kind == OpenEmbedded) {
        unichar c = i < n ? s[i] : 0;
        switch (open->kind) {
        case OpenEmbedded: {
            NSUInteger at = CloseTag(s, n, i, open->word), end = at == NSNotFound ? n : at, first = out ? out->count : 0;
            uint32_t inner = [[MGSyntax withID:_embedded[open->word]] scan:s + i length:end - i state:open->index into:out];
            for (NSUInteger k = first; out && k < out->count; k++) out->list[k].start += i;
            if (at == NSNotFound) return Remember(OpenEmbedded, inner, 0, 0, open->word);
            i = end; state = 0;
            break; }
        case OpenComment: {
            uint32_t depth = 1;
            NSUInteger end = CommentEnd(s, n, i, &_blocks[0], &depth, NO);
            Put(out, i, end, MGRoleComment);
            i = end;
            if (!depth) state = 0;
            break; }
        case OpenData: {
            NSUInteger at = i;
            while (at < n && !At(s, n, at, &dataClose)) at++;
            if (at < n) { at += 3; state = 0; }
            Put(out, i, at, MGRoleString);
            i = at;
            break; }
        case OpenTagString: {
            NSUInteger at = Find(s, n, i, open->quote);
            if (at < n) { at++; state = Remember(OpenTag, 0, 0, 0, open->word); }
            Put(out, i, at, MGRoleString);
            i = at;
            break; }
        case OpenTag:
            if (c == '>' || ((c == '/' || c == '?') && i + 1 < n && s[i + 1] == '>')) {
                NSUInteger end = i + (c == '>' ? 1 : 2);
                Put(out, i, end, MGRoleType);
                i = end;
                state = c == '>' && _embedded[open->word] ? Remember(OpenEmbedded, 0, 0, 0, open->word) : 0;
            } else if (c == '"' || c == '\'') {
                NSUInteger at = Find(s, n, i + 1, c);
                if (at < n) at++; else state = Remember(OpenTagString, 0, 0, c, open->word);
                Put(out, i, at, MGRoleString);
                i = at;
            } else if (IsWord(c) || c == ':' || c == '@') {
                NSUInteger j = i;
                while (j < n && (IsWord(s[j]) || s[j] == ':' || s[j] == '.' || s[j] == '@' || s[j] == '-')) j++;
                Put(out, i, j, MGRoleFunction);
                i = j;
            } else i++;
            break;
        default:
            if (At(s, n, i, &_blocks[0].open)) {
                uint32_t depth = 1;
                NSUInteger end = CommentEnd(s, n, i + 4, &_blocks[0], &depth, NO);
                Put(out, i, end, MGRoleComment);
                i = end;
                if (depth) state = Remember(OpenComment, 0, 1, 0, nil);
            } else if (At(s, n, i, &dataOpen) && i + 8 < n && s[i + 8] == '[') state = Remember(OpenData, 0, 0, 0, nil);
            else if (c == '<') {
                NSUInteger j = i + 1;
                if (j < n && s[j] == '/') j++;
                if (j < n && (s[j] == '?' || s[j] == '!' || (s[j] < 128 && IsLetter(s[j])))) {
                    NSUInteger name = i;
                    for (j++; j < n && (AsciiWord(s[j]) || s[j] == ':' || s[j] == '.' || s[j] == '-'); j++);
                    Put(out, i, j, MGRoleType);
                    while (name < j && s[name] == '<') name++;
                    state = Remember(OpenTag, 0, 0, 0, [NSString stringWithCharacters:s + name length:j - name].lowercaseString);
                    i = j;
                } else i++;
            } else if (c == '&') {
                NSUInteger j = i + 1;
                if (j < n && s[j] == '#') j++;
                NSUInteger word = j;
                while (j < n && AsciiWord(s[j])) j++;
                if (j > word && j < n && s[j] == ';') { Put(out, i, j + 1, MGRoleNumber); i = j + 1; } else i++;
            } else i++;
        }
        open = opens[state];
    }
    return state;
}
@end
