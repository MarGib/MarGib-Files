#import "MGText.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import <sys/stat.h>

#pragma mark Encodings

static const struct { const char *name; NSStringEncoding encoding; uint8_t mark[3], marks; } codings[MGCodings] = {
    { "UTF-8", NSUTF8StringEncoding, {0}, 0 },
    { "UTF-8 BOM", NSUTF8StringEncoding, { 0xEF, 0xBB, 0xBF }, 3 },
    { "UTF-16 LE", NSUTF16LittleEndianStringEncoding, { 0xFF, 0xFE }, 2 },
    { "UTF-16 BE", NSUTF16BigEndianStringEncoding, { 0xFE, 0xFF }, 2 },
    { "Windows-1250", NSWindowsCP1250StringEncoding, {0}, 0 },
    { "ISO-8859-2", NSISOLatin2StringEncoding, {0}, 0 },
    { "ISO-8859-1", NSISOLatin1StringEncoding, {0}, 0 },
};

/// Without a mark: UTF-16 has a zero in every other byte, UTF-8 proves itself, and the two old Polish encodings differ in six letters.
static MGCoding Guess(NSData *data) {
    const uint8_t *b = data.bytes;
    NSUInteger n = data.length;
    for (MGCoding c = MGCodingUTF8Mark; c <= MGCodingUTF16Big; c++) if (n >= codings[c].marks && !memcmp(b, codings[c].mark, codings[c].marks)) return c;
    NSUInteger some = MIN(n, 4096u) & ~1ul, even = 0, odd = 0;
    for (NSUInteger i = 0; i < some; i += 2) { even += !b[i]; odd += !b[i + 1]; }
    if (odd > some / 5 && !even) return MGCodingUTF16;
    if (even > some / 5 && !odd) return MGCodingUTF16Big;
    BOOL utf8 = YES;
    for (NSUInteger i = 0; i < n && utf8;) {
        if (b[i] < 0x80) { i++; continue; }
        int more = b[i] >= 0xC2 && b[i] < 0xE0 ? 1 : (b[i] & 0xF0) == 0xE0 ? 2 : b[i] >= 0xF0 && b[i] < 0xF5 ? 3 : 0;
        if (!more) { utf8 = NO; break; }
        if (i + more >= n) break;   // the reader may have cut the last character
        for (int k = 1; k <= more; k++) if ((b[i + k] & 0xC0) != 0x80) utf8 = NO;
        i += more + 1;
    }
    if (utf8) return MGCodingUTF8;
    NSUInteger windows = 0, latin = 0;
    for (NSUInteger i = 0; i < n; i++) {
        if (b[i] < 0x80) continue;
        if (b[i] < 0xA0) windows++;                                                                          // Windows-1250 has letters here, ISO nothing
        BOOL inWord = (i && isalpha(b[i - 1])) || (i + 1 < n && isalpha(b[i + 1]));
        if (inWord && (b[i] == 0xB9 || b[i] == 0xA5)) windows++;                                              // ą Ą
        if (inWord && (b[i] == 0xB1 || b[i] == 0xB6 || b[i] == 0xBC || b[i] == 0xA6 || b[i] == 0xAC)) latin++;   // ą ś ź Ś Ź
    }
    return latin > windows ? MGCodingLatin2 : MGCoding1250;
}

@implementation MGTextFile

+ (NSString *)nameOf:(MGCoding)coding { return @(codings[coding].name); }
+ (NSString *)nameOfEnd:(MGLineEnd)end { return end == MGLineEndCRLF ? @"CRLF" : end == MGLineEndCR ? @"CR" : @"LF"; }

+ (instancetype)read:(NSString *)path limit:(uint64_t)limit error:(NSError **)error { return [self read:path limit:limit as:-1 error:error]; }

+ (instancetype)read:(NSString *)path limit:(uint64_t)limit as:(MGCoding)coding error:(NSError **)error {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    struct stat st;
    if (fd < 0 || fstat(fd, &st)) {
        if (error) *error = MGPosixError(errno, path);
        if (fd >= 0) close(fd);
        return nil;
    }
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    NSMutableData *data = [NSMutableData dataWithCapacity:MIN((uint64_t)MAX(0, st.st_size), limit)];
    while (data.length <= limit) {   // one byte more than allowed shows that there is more
        @autoreleasepool {
            NSData *part = [file readDataUpToLength:MIN(limit + 1 - data.length, 1u << 24) error:error];
            if (!part) return nil;
            if (!part.length) break;
            [data appendData:part];
            if (data.length > limit) break;
        }
    }
    MGTextFile *f = [self new];
    f.cut = data.length > limit;
    if (f.cut) data.length = limit;
    if (coding < 0) coding = Guess(data);
    f.coding = coding;
    NSString *text = [f decode:data];
    if (!text) { f.coding = MGCodingLatin1; text = [f decode:data]; }   // every byte is a character there
    if (![f take:text]) {
        if (error) *error = MGError(L(@"This is not a text file."));
        return nil;
    }
    return f;
}

- (NSString *)decode:(NSData *)data {
    NSUInteger skip = codings[_coding].marks, n = data.length;
    const uint8_t *b = data.bytes;
    if (n < skip || memcmp(b, codings[_coding].mark, skip)) skip = 0;
    for (int less = 0; less < 4 && skip + less <= n; less++) {   // a cut may go through a character
        NSString *text = [[NSString alloc] initWithBytes:b + skip length:n - skip - less encoding:codings[_coding].encoding];
        if (text || !_cut) return text;
    }
    return nil;
}

/// Makes all line ends \n and remembers which there were. NO when there are zeros in it, as only other files have.
- (BOOL)take:(NSString *)text {
    NSUInteger n = text.length;
    unichar *c = malloc(MAX(n, 1u) * sizeof(unichar));
    [text getCharacters:c range:NSMakeRange(0, n)];
    NSUInteger lf = 0, crlf = 0, cr = 0, to = 0;
    BOOL good = YES;
    for (NSUInteger i = 0; i < n; i++) {
        unichar x = c[i];
        if (!x) { good = NO; break; }
        if (x == '\r') {
            if (i + 1 < n && c[i + 1] == '\n') { crlf++; i++; } else cr++;
            x = '\n';
        } else if (x == '\n') lf++;
        c[to++] = x;
    }
    if (!good) { free(c); return NO; }
    self.end = crlf > lf && crlf >= cr ? MGLineEndCRLF : cr > lf ? MGLineEndCR : MGLineEndLF;
    self.mixed = (lf > 0) + (crlf > 0) + (cr > 0) > 1;
    self.text = to == n && !cr ? text : [NSString stringWithCharacters:c length:to];
    free(c);
    return YES;
}

- (NSData *)dataOf:(NSString *)text unfit:(NSRange *)unfit {
    NSString *out = _end == MGLineEndLF ? text : [text stringByReplacingOccurrencesOfString:@"\n" withString:_end == MGLineEndCRLF ? @"\r\n" : @"\r"];
    NSData *body = [out dataUsingEncoding:codings[_coding].encoding];
    if (!body) {
        if (unfit) {
            *unfit = NSMakeRange(0, 0);
            NSUInteger low = 0, high = text.length;   // the longest beginning that fits
            while (low + 1 < high) {
                NSUInteger middle = (low + high) / 2;
                if ([[text substringWithRange:NSMakeRange(low, middle - low)] canBeConvertedToEncoding:codings[_coding].encoding]) low = middle; else high = middle;
            }
            if (text.length) *unfit = [text rangeOfComposedCharacterSequenceAtIndex:low];
        }
        return nil;
    }
    if (!codings[_coding].marks) return body;
    NSMutableData *data = [NSMutableData dataWithBytes:codings[_coding].mark length:codings[_coding].marks];
    [data appendData:body];
    return data;
}

+ (BOOL)isText:(NSString *)path {
    struct stat st;
    if (stat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_flags & SF_DATALESS) return NO;
    if (!st.st_size) return YES;
    MGTextFile *f = [self read:path limit:1 << 16 error:nil];
    if (!f) return NO;
    NSUInteger strange = 0, n = f.text.length;
    for (NSUInteger i = 0; i < n; i++) { unichar c = [f.text characterAtIndex:i]; strange += c < 32 && c != '\n' && c != '\t' && c != '\f' && c != 27; }
    return strange <= n / 200;
}
@end

#pragma mark Finding

@implementation MGRanges { NSRange *_list; NSUInteger _count, _room; }
- (void)dealloc { free(_list); }
- (const NSRange *)list { return _list; }
- (NSUInteger)count { return _count; }
- (void)add:(NSRange)range {
    if (_count == _room) _list = realloc(_list, (_room = MAX(64u, _room * 2)) * sizeof(NSRange));
    _list[_count++] = range;
}
- (NSUInteger)indexAfter:(NSUInteger)location {
    NSUInteger low = 0, high = _count;
    while (low < high) { NSUInteger middle = (low + high) / 2; if (NSMaxRange(_list[middle]) > location) high = middle; else low = middle + 1; }
    return low;
}
@end

static BOOL WordAt(NSString *text, NSInteger i) {
    if (i < 0 || i >= (NSInteger)text.length) return NO;
    unichar c = [text characterAtIndex:i];
    return c == '_' || CFCharacterSetIsCharacterMember(CFCharacterSetGetPredefined(kCFCharacterSetAlphaNumeric), c);
}

@implementation MGText

+ (NSRegularExpression *)pattern:(NSString *)what options:(MGFindOptions)options error:(NSError **)error {
    return [NSRegularExpression regularExpressionWithPattern:what options:NSRegularExpressionAnchorsMatchLines | (options & MGFindCase ? 0 : NSRegularExpressionCaseInsensitive) error:error];
}

+ (MGRanges *)find:(NSString *)what in:(NSString *)text range:(NSRange)range options:(MGFindOptions)options cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGRanges *found = [MGRanges new];
    if (!what.length) return found;
    BOOL words = (options & MGFindWords) != 0;
    if (options & MGFindPattern) {
        NSRegularExpression *pattern = [self pattern:what options:options error:error];
        if (!pattern) return nil;
        [pattern enumerateMatchesInString:text options:NSMatchingReportProgress range:range usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags flags, BOOL *stop) {
            if (cancelled && cancelled()) *stop = YES;
            NSRange r = m ? m.range : NSMakeRange(0, 0);
            if (r.length && !(words && (WordAt(text, (NSInteger)r.location - 1) || WordAt(text, NSMaxRange(r))))) [found add:r];
        }];
        return found;
    }
    // Most texts and most things people look for are plain ASCII; comparing the letters here is many times faster than asking for every place.
    NSUInteger m = what.length, end = NSMaxRange(range);
    BOOL any = !(options & MGFindCase), simple = YES;
    for (NSUInteger i = 0; i < m; i++) simple &= [what characterAtIndex:i] < 128;
    if (simple) {
        unichar *w = malloc(m * sizeof(unichar)), other = 0;
        for (NSUInteger i = 0; i < m; i++) { unichar c = [what characterAtIndex:i]; w[i] = any && c >= 'A' && c <= 'Z' ? c + 32 : c; }
        other = any && w[0] >= 'a' && w[0] <= 'z' ? w[0] - 32 : w[0];
        enum { Part = 1 << 16 };
        unichar *buffer = malloc((Part + m) * sizeof(unichar));
        for (NSUInteger from = range.location, next = from; from < end; from += Part) {
            if (cancelled && cancelled()) break;
            NSUInteger n = MIN(Part + m - 1, end - from), starts = MIN((NSUInteger)Part, n);
            [text getCharacters:buffer range:NSMakeRange(from, n)];
            for (NSUInteger i = next > from ? next - from : 0; i < starts; i++) {
                if ((buffer[i] != w[0] && buffer[i] != other) || i + m > n) continue;
                NSUInteger k = 1;
                for (; k < m; k++) { unichar c = buffer[i + k]; if (any && c >= 'A' && c <= 'Z') c += 32; if (c != w[k]) break; }
                if (k < m || (words && (WordAt(text, (NSInteger)(from + i) - 1) || WordAt(text, from + i + m)))) continue;
                [found add:NSMakeRange(from + i, m)];
                next = from + i + m;
                i += m - 1;
            }
        }
        free(buffer);
        free(w);
        return found;
    }
    int turn = 0;
    while (range.length) {
        if (!(++turn & 255) && cancelled && cancelled()) break;
        NSRange r = [text rangeOfString:what options:any ? NSCaseInsensitiveSearch : NSLiteralSearch range:range];
        if (r.location == NSNotFound || !r.length) break;
        if (!(words && (WordAt(text, (NSInteger)r.location - 1) || WordAt(text, NSMaxRange(r))))) [found add:r];
        range = NSMakeRange(NSMaxRange(r), end - NSMaxRange(r));
    }
    return found;
}

+ (NSString *)replace:(MGRanges *)places of:(NSString *)what with:(NSString *)with in:(NSString *)text range:(NSRange)range options:(MGFindOptions)options {
    NSRegularExpression *pattern = options & MGFindPattern ? [self pattern:what options:options error:nil] : nil;
    NSString *template = with;
    if (pattern) template = [[with stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\\t" withString:@"\t"];
    NSMutableString *out = [NSMutableString stringWithCapacity:range.length + places.count * with.length];
    NSUInteger at = range.location;
    for (NSUInteger i = 0; i < places.count; i++) @autoreleasepool {
        NSRange r = places.list[i];
        [out appendString:[text substringWithRange:NSMakeRange(at, r.location - at)]];
        NSString *new = with;
        if (pattern) {
            NSTextCheckingResult *m = [pattern firstMatchInString:text options:NSMatchingAnchored | NSMatchingWithTransparentBounds | NSMatchingWithoutAnchoringBounds range:NSMakeRange(r.location, NSMaxRange(range) - r.location)];
            new = m ? [pattern replacementStringForResult:m inString:text offset:0 template:template] : with;
        }
        [out appendString:new];
        at = NSMaxRange(r);
    }
    [out appendString:[text substringWithRange:NSMakeRange(at, NSMaxRange(range) - at)]];
    return out;
}

#pragma mark Lines

static NSArray<NSString *> *Lines(NSString *text) { return [text componentsSeparatedByString:@"\n"]; }
static NSString *Each(NSString *text, NSString *(^change)(NSString *line)) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *line in Lines(text)) @autoreleasepool { [out addObject:change(line)]; }
    return [out componentsJoinedByString:@"\n"];
}
static NSUInteger Lead(NSString *line) {
    NSUInteger i = 0;
    while (i < line.length && ([line characterAtIndex:i] == ' ' || [line characterAtIndex:i] == '\t')) i++;
    return i;
}

+ (NSString *)sorted:(NSString *)lines descending:(BOOL)descending {
    NSArray *sorted = [Lines(lines) sortedArrayWithOptions:NSSortStable | NSSortConcurrent usingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        return descending ? [b localizedStandardCompare:a] : [a localizedStandardCompare:b];
    }];
    return [sorted componentsJoinedByString:@"\n"];
}
+ (NSString *)unique:(NSString *)lines { return [[NSOrderedSet orderedSetWithArray:Lines(lines)].array componentsJoinedByString:@"\n"]; }
+ (NSString *)withoutEmpty:(NSString *)lines {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *line in Lines(lines)) if ([line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) [out addObject:line];
    return [out componentsJoinedByString:@"\n"];
}
+ (NSString *)trimmed:(NSString *)lines {
    return Each(lines, ^NSString *(NSString *line) {
        NSUInteger n = line.length;
        while (n && [NSCharacterSet.whitespaceCharacterSet characterIsMember:[line characterAtIndex:n - 1]]) n--;
        return [line substringToIndex:n];
    });
}
+ (NSString *)joined:(NSString *)lines {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *line in Lines(lines)) {
        NSString *clean = out.count ? [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : [self trimmed:line];   // the first keeps its place
        if (clean.length) [out addObject:clean];
    }
    return [out componentsJoinedByString:@" "];
}
+ (NSString *)spacesFromTabs:(NSString *)lines width:(NSUInteger)width {
    return Each(lines, ^NSString *(NSString *line) {
        if ([line rangeOfString:@"\t" options:NSLiteralSearch].location == NSNotFound) return line;
        NSMutableString *out = [NSMutableString string];
        NSUInteger column = 0;
        NSArray<NSString *> *parts = [line componentsSeparatedByString:@"\t"];
        for (NSUInteger i = 0; i < parts.count; i++) {
            [out appendString:parts[i]];
            column += parts[i].length;
            if (i + 1 == parts.count) break;
            NSUInteger gap = width - column % width;
            [out appendString:[@"" stringByPaddingToLength:gap withString:@" " startingAtIndex:0]];
            column += gap;
        }
        return out;
    });
}
/// Only in front of the text: a space inside a line may be meant as one.
+ (NSString *)tabsFromSpaces:(NSString *)lines width:(NSUInteger)width {
    return Each(lines, ^NSString *(NSString *line) {
        NSUInteger lead = Lead(line), column = 0;
        for (NSUInteger i = 0; i < lead; i++) column = [line characterAtIndex:i] == '\t' ? (column / width + 1) * width : column + 1;
        NSString *start = [@"" stringByPaddingToLength:column / width withString:@"\t" startingAtIndex:0];
        start = [start stringByAppendingString:[@"" stringByPaddingToLength:column % width withString:@" " startingAtIndex:0]];
        return [start stringByAppendingString:[line substringFromIndex:lead]];
    });
}

+ (NSString *)comment:(NSString *)lines with:(NSString *)mark open:(NSString *)open close:(NSString *)close {
    if (!mark.length && !open.length) return lines;
    if (!mark.length) {
        NSUInteger lead = Lead(lines);
        NSString *start = [lines substringToIndex:lead], *body = [lines substringFromIndex:lead];
        if ([body hasPrefix:open] && [body hasSuffix:close] && body.length >= open.length + close.length) {
            body = [body substringWithRange:NSMakeRange(open.length, body.length - open.length - close.length)];
            if ([body hasPrefix:@" "]) body = [body substringFromIndex:1];
            if ([body hasSuffix:@" "]) body = [body substringToIndex:body.length - 1];
            return [start stringByAppendingString:body];
        }
        return [NSString stringWithFormat:@"%@%@ %@ %@", start, open, body, close];
    }
    mark = [mark stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSUInteger least = NSNotFound;
    BOOL all = YES;
    for (NSString *line in Lines(lines)) {
        NSUInteger lead = Lead(line);
        if (lead == line.length) continue;
        least = MIN(least, lead);
        all &= [[line substringFromIndex:lead].lowercaseString hasPrefix:mark];
    }
    if (least == NSNotFound) return lines;
    return Each(lines, ^NSString *(NSString *line) {
        NSUInteger lead = Lead(line);
        if (lead == line.length) return line;
        if (!all) return [NSString stringWithFormat:@"%@%@ %@", [line substringToIndex:least], mark, [line substringFromIndex:least]];
        NSString *rest = [line substringFromIndex:lead + mark.length];
        return [[line substringToIndex:lead] stringByAppendingString:[rest hasPrefix:@" "] ? [rest substringFromIndex:1] : rest];
    });
}
+ (NSString *)indent:(NSString *)lines by:(NSString *)step { return Each(lines, ^NSString *(NSString *line) { return line.length ? [step stringByAppendingString:line] : line; }); }
+ (NSString *)outdent:(NSString *)lines width:(NSUInteger)width {
    return Each(lines, ^NSString *(NSString *line) {
        if ([line hasPrefix:@"\t"]) return [line substringFromIndex:1];
        NSUInteger n = 0;
        while (n < width && n < line.length && [line characterAtIndex:n] == ' ') n++;
        return [line substringFromIndex:n];
    });
}

+ (NSString *)indentOf:(NSString *)text {
    NSUInteger tabs = 0, steps[9] = {0}, before = 0;
    int left = 2000;
    for (NSUInteger at = 0, n = text.length; at < n && left--;) {
        NSUInteger end = [text rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange(at, MIN(n - at, 10000u))].location;
        if (end == NSNotFound) end = MIN(n, at + 10000);
        NSUInteger spaces = 0;
        while (at + spaces < end && [text characterAtIndex:at + spaces] == ' ') spaces++;
        if (at < end && [text characterAtIndex:at] == '\t') tabs++;
        else if (at + spaces < end) {   // an empty line says nothing
            if (spaces > before && spaces - before >= 2 && spaces - before <= 8) steps[spaces - before]++;
            before = spaces;
        }
        at = end + 1;
    }
    NSUInteger best = 0, sum = 0;
    for (NSUInteger i = 2; i < 9; i++) { sum += steps[i]; if (steps[i] > steps[best]) best = i; }
    if (tabs > sum) return @"\t";
    return [@"" stringByPaddingToLength:best ?: 4 withString:@" " startingAtIndex:0];
}

#pragma mark JSON

+ (NSString *)json:(NSString *)text step:(NSString *)step wrong:(NSUInteger *)at {
    NSUInteger n = text.length, i = 0;
    unichar *s = malloc((n + 1) * sizeof(unichar));
    [text getCharacters:s range:NSMakeRange(0, n)];
    s[n] = 0;
    NSMutableString *out = [NSMutableString stringWithCapacity:n * 2];
    NSMutableData *open = [NSMutableData data];   // the brackets around this place
    enum { Value, FirstValue, Key, FirstKey, Colon, After } want = Value;
    BOOL good = NO;
    #define DEEP() (((const char *)open.bytes)[open.length - 1])
    #define LINE() do { if (step) { [out appendString:@"\n"]; for (NSUInteger d = 0; d < open.length; d++) [out appendString:step]; } } while (0)
    #define COPY(a, b) CFStringAppendCharacters((__bridge CFMutableStringRef)out, s + (a), (CFIndex)((b) - (a)))
    for (;;) {
        while (i < n && (s[i] == ' ' || s[i] == '\n' || s[i] == '\t' || s[i] == '\r')) i++;
        unichar c = s[i];
        if (i >= n) { good = want == After && !open.length; break; }
        if (want == After) {
            if (!open.length) break;
            BOOL list = DEEP() == '[';
            if (c == ',') { [out appendString:@","]; i++; LINE(); want = list ? Value : Key; continue; }
            if (c != (list ? ']' : '}')) break;
            open.length--;
            LINE();
            COPY(i, i + 1); i++;
            continue;
        }
        if (want == Colon) {
            if (c != ':') break;
            [out appendString:step ? @": " : @":"];
            i++; want = Value;
            continue;
        }
        if ((want == FirstKey && c == '}') || (want == FirstValue && c == ']')) { open.length--; COPY(i, i + 1); i++; want = After; continue; }
        if (want == FirstKey || want == FirstValue) LINE();
        if (want == Key || want == FirstKey ? c != '"' : NO) break;
        if (c == '"') {
            NSUInteger j = i + 1;
            while (j < n && s[j] != '"' && s[j] >= 32) {
                if (s[j] == '\\') {
                    j++;
                    if (j >= n || !strchr("\"\\/bfnrtu", s[j] < 128 ? s[j] : 1)) break;
                    if (s[j] == 'u') { int k = 1; while (k <= 4 && j + k < n && s[j + k] < 128 && isxdigit(s[j + k])) k++; if (k <= 4) break; j += 4; }
                }
                j++;
            }
            if (j >= n || s[j] != '"') { i = MIN(j, n); break; }
            COPY(i, j + 1);
            i = j + 1;
            want = want == Key || want == FirstKey ? Colon : After;
            continue;
        }
        if (c == '{' || c == '[') {
            char bracket = (char)c;
            COPY(i, i + 1); i++;
            [open appendBytes:&bracket length:1];
            want = c == '{' ? FirstKey : FirstValue;
            continue;
        }
        NSUInteger j = i;
        #define DIGITS() ({ NSUInteger from = j; while (s[j] >= '0' && s[j] <= '9') j++; j > from; })
        if (c == '-' || (c >= '0' && c <= '9')) {
            if (s[j] == '-') j++;
            BOOL ok = s[j] == '0' ? (j++, YES) : DIGITS();
            if (ok && s[j] == '.') { j++; ok = DIGITS(); }
            if (ok && (s[j] == 'e' || s[j] == 'E')) { j++; if (s[j] == '+' || s[j] == '-') j++; ok = DIGITS(); }
            if (!ok) { i = j; break; }
        } else {
            for (NSString *word in @[@"true", @"false", @"null"]) if (i + word.length <= n && [text compare:word options:NSLiteralSearch range:NSMakeRange(i, word.length)] == NSOrderedSame) j = i + word.length;
            if (j == i) break;
        }
        COPY(i, j);
        i = j;
        want = After;
    }
    free(s);
    if (!good) { if (at) *at = MIN(i, n); return nil; }
    return out;
}

#pragma mark XML

/// The end of the tag, comment or whatever starts at i with <.
static NSUInteger MarkupEnd(const unichar *s, NSUInteger n, NSUInteger i) {
    #define UNTIL(a, b, c, size) ({ NSUInteger j = i; while (j < n && !(s[j] == a && (size < 2 || (j + 1 < n && s[j + 1] == b)) && (size < 3 || (j + 2 < n && s[j + 2] == c)))) j++; MIN(n, j + size); })
    if (i + 3 < n && s[i + 1] == '!' && s[i + 2] == '-' && s[i + 3] == '-') return UNTIL('-', '-', '>', 3);
    if (i + 2 < n && s[i + 1] == '!' && s[i + 2] == '[') return UNTIL(']', ']', '>', 3);
    if (i + 1 < n && s[i + 1] == '?') return UNTIL('?', '>', 0, 2);
    unichar quote = 0;
    int deep = 0;   // the brackets of a DOCTYPE
    for (; i < n; i++) {
        if (quote) { if (s[i] == quote) quote = 0; }
        else if (s[i] == '"' || s[i] == '\'') quote = s[i];
        else if (s[i] == '[') deep++;
        else if (s[i] == ']') deep--;
        else if (s[i] == '>' && deep <= 0) return i + 1;
    }
    return n;
}

+ (NSString *)xml:(NSString *)text step:(NSString *)step wrong:(NSUInteger *)at {
    // macOS says whether it is right. It gets UTF-8, whatever the first line says about the file.
    NSMutableString *plain = [text mutableCopy];
    NSRegularExpression *said = [NSRegularExpression regularExpressionWithPattern:@"^\\s*<\\?xml[^>]*?(\\sencoding\\s*=\\s*(\"[^\"]*\"|'[^']*'))" options:0 error:nil];
    NSTextCheckingResult *m = [said firstMatchInString:plain options:0 range:NSMakeRange(0, MIN(plain.length, 300u))];
    if (m) [plain replaceCharactersInRange:[m rangeAtIndex:1] withString:[@"" stringByPaddingToLength:[m rangeAtIndex:1].length withString:@" " startingAtIndex:0]];
    NSXMLParser *parser = [[NSXMLParser alloc] initWithData:[plain dataUsingEncoding:NSUTF8StringEncoding]];
    parser.shouldResolveExternalEntities = NO;
    if (![parser parse]) {
        NSUInteger place = 0;
        for (NSInteger line = 1; line < parser.lineNumber; line++) {
            NSRange r = [text rangeOfString:@"\n" options:NSLiteralSearch range:NSMakeRange(place, text.length - place)];
            if (r.location == NSNotFound) break;
            place = NSMaxRange(r);
        }
        if (at) *at = MIN(text.length, place + (NSUInteger)MAX(0, parser.columnNumber - 1));
        return nil;
    }
    NSUInteger n = text.length;
    unichar *s = malloc((n + 1) * sizeof(unichar));
    [text getCharacters:s range:NSMakeRange(0, n)];
    s[n] = 0;
    // First: which elements hold text of their own? Those stay as they are, because a space there may matter.
    NSMutableIndexSet *mixed = [NSMutableIndexSet indexSet];
    NSMutableArray<NSNumber *> *open = [NSMutableArray array];
    for (NSUInteger i = 0; i < n;) {
        if (s[i] != '<') {
            NSUInteger from = i;
            while (i < n && s[i] != '<') i++;
            if (open.count && [[text substringWithRange:NSMakeRange(from, i - from)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length) [mixed addIndex:open.lastObject.unsignedIntegerValue];
            continue;
        }
        NSUInteger end = MarkupEnd(s, n, i);
        if (s[i + 1] == '/') [open removeLastObject];
        else if (s[i + 1] == '!' && s[i + 2] == '[') { if (open.count) [mixed addIndex:open.lastObject.unsignedIntegerValue]; }
        else if (s[i + 1] != '!' && s[i + 1] != '?') {
            if ([[text substringWithRange:NSMakeRange(i, end - i)] rangeOfString:@"xml:space\\s*=\\s*[\"']preserve" options:NSRegularExpressionSearch].length) [mixed addIndex:i];
            if (s[end - 2] != '/') [open addObject:@(i)];
        }
        i = end;
    }
    NSMutableString *out = [NSMutableString stringWithCapacity:n * 2];
    NSUInteger depth = 0;
    BOOL justOpened = NO;
    #define NEXT() do { if (step && out.length) { [out appendString:@"\n"]; for (NSUInteger d = 0; d < depth; d++) [out appendString:step]; } } while (0)
    for (NSUInteger i = 0; i < n;) {
        if (s[i] != '<') { i++; continue; }   // only space is left here
        NSUInteger end = MarkupEnd(s, n, i);
        BOOL closing = s[i + 1] == '/', element = !closing && s[i + 1] != '!' && s[i + 1] != '?';
        if (closing) { depth--; if (!justOpened) NEXT(); } else NEXT();
        justOpened = NO;
        if (element && [mixed containsIndex:i]) {   // the whole element, untouched
            NSInteger level = 0;
            for (NSUInteger j = i; j < n;) {
                if (s[j] != '<') { j++; continue; }
                NSUInteger e = MarkupEnd(s, n, j);
                if (s[j + 1] == '/') level--; else if (s[j + 1] != '!' && s[j + 1] != '?' && s[e - 2] != '/') level++;
                j = end = e;
                if (level <= 0) break;
            }
        } else if (element && s[end - 2] != '/') { depth++; justOpened = YES; }
        COPY(i, end);
        i = end;
    }
    free(s);
    return out;
}

#pragma mark Counting

+ (void)count:(NSString *)text characters:(NSUInteger *)characters words:(NSUInteger *)words lines:(NSUInteger *)lines {
    NSUInteger n = text.length, w = 0, l = n ? 1 : 0;
    __block NSUInteger c = 0;
    BOOL inside = NO, simple = YES;
    CFStringInlineBuffer b;
    CFStringInitInlineBuffer((__bridge CFStringRef)text, &b, CFRangeMake(0, (CFIndex)n));
    CFCharacterSetRef space = CFCharacterSetGetPredefined(kCFCharacterSetWhitespaceAndNewline), letter = CFCharacterSetGetPredefined(kCFCharacterSetAlphaNumeric);
    BOOL any = NO;   // a letter or digit makes a word, a dash alone does not
    for (NSUInteger i = 0; i < n; i++) {
        unichar x = CFStringGetCharacterFromInlineBuffer(&b, (CFIndex)i);
        if (x >= 0x300) simple = NO;
        if (x == '\n') l++;
        BOOL blank = x < 128 ? x == ' ' || (x >= 9 && x <= 13) : CFCharacterSetIsCharacterMember(space, x);
        if (blank) { w += inside && any; inside = any = NO; }
        else { inside = YES; if (!any) any = x < 128 ? isalnum(x) : CFCharacterSetIsCharacterMember(letter, x) || CFStringIsSurrogateHighCharacter(x); }
    }
    w += inside && any;
    if (simple) c = n;
    else [text enumerateSubstringsInRange:NSMakeRange(0, n) options:NSStringEnumerationByComposedCharacterSequences | NSStringEnumerationSubstringNotRequired usingBlock:^(NSString *s, NSRange a, NSRange e, BOOL *stop) { c++; }];
    *characters = c; *words = w; *lines = l;
}
@end
