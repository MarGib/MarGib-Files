#import "MGDiff.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGText.h"

enum { MostSigns = 2000, MostWords = 400 };
static const NSUInteger MostLines = 200000, MostBytes = 10 << 20;

@implementation MGDiffLine
+ (instancetype)kind:(MGLineKind)kind old:(NSUInteger)old new:(NSUInteger)new text:(NSString *)text {
    MGDiffLine *line = [self new];
    line->_kind = kind; line->_old = old; line->_new = new; line->_text = text;
    return line;
}
@end

static NSString *TextOf(const char *line, NSUInteger length) {
    return [[NSString alloc] initWithBytes:line length:length encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithBytes:line length:length encoding:NSISOLatin1StringEncoding];
}

@implementation MGDiff

+ (instancetype)from:(NSString *)left to:(NSString *)right error:(NSError **)error {
    if ([NSFileManager.defaultManager contentsEqualAtPath:left andPath:right]) return nil;
    NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:NO attributes:@{ NSFilePosixPermissions: @0700 } error:error]) return nil;
    // Both in one encoding and with the same ends of lines, or every line would be another one.
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    BOOL cut = NO;
    for (NSString *path in @[left, right]) {
        MGTextFile *file = [MGTextFile isText:path] ? [MGTextFile read:path limit:MostBytes error:error] : nil;
        NSString *text = [folder stringByAppendingPathComponent:texts.count ? @"b" : @"a"];
        if (![file.text writeToFile:text atomically:NO encoding:NSUTF8StringEncoding error:error]) {
            [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
            if (error && !*error) *error = MGError([NSString stringWithFormat:@"%@\n%@", path.lastPathComponent, L(@"This is not a text file.")]);
            return nil;
        }
        cut |= file.cut;
        [texts addObject:text];
    }
    MGProcess *p = [MGProcess run:@"/usr/bin/diff" arguments:@[@"-U", @(MostLines).stringValue, texts[0], texts[1]] folder:nil input:nil];
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    if (p.status != 1) {
        if (error) *error = MGError(p.status ? p.errorText : L(@"The text is the same. Only its encoding or the ends of its lines differ."));
        return nil;
    }
    MGDiff *diff = [self parse:p.output most:MostLines];
    diff->_isCut |= cut;
    return diff;
}

+ (instancetype)parse:(NSData *)output most:(NSUInteger)most {
    MGDiff *diff = [self new];
    NSMutableArray *lines = [NSMutableArray array];
    // Lines that are still to come in this part, and the numbers of the next ones, before and after.
    int old = 0, new = 0, oldLeft = 0, newLeft = 0;
    const char *at = output.bytes, *end = at + output.length;
    for (const char *stop; at < end; at = stop + 1) {
        stop = memchr(at, '\n', end - at) ?: end;
        size_t length = stop - at;
        if (lines.count >= most) { diff->_isCut = YES; break; }
        if (!oldLeft && !newLeft) {
            // "@@ -12,7 +12 @@", where a missing length is one line
            char head[64] = { 0 };
            memcpy(head, at, MIN(length, sizeof head - 1));
            if (strncmp(head, "@@ -", 4)) continue;
            oldLeft = newLeft = 1;
            sscanf(head + 4, "%d,%d", &old, &oldLeft);
            const char *plus = strstr(head, " +");
            if (plus) sscanf(plus + 2, "%d,%d", &new, &newLeft);
            if (lines.count) [lines addObject:[MGDiffLine kind:MGLineGap old:0 new:0 text:@""]];
            continue;
        }
        char sign = length ? *at : 0;
        // The rest is "\ No newline at end of file".
        if (sign != ' ' && sign != '+' && sign != '-') continue;
        NSUInteger before = 0, after = 0;
        if (sign != '+') { before = old++; if (oldLeft) oldLeft--; }
        if (sign != '-') { after = new++; if (newLeft) newLeft--; }
        [lines addObject:[MGDiffLine kind:sign == ' ' ? MGLineSame : sign == '+' ? MGLineAdded : MGLineRemoved old:before new:after text:TextOf(at + 1, length - 1)]];
    }
    diff->_lines = lines;
    return diff;
}

- (NSUInteger)different {
    NSUInteger count = 0, removed = 0, added = 0;
    for (MGDiffLine *line in _lines) {
        if (line.kind == MGLineRemoved && added) { count += MAX(removed, added); removed = added = 0; }
        if (line.kind == MGLineRemoved) removed++;
        else if (line.kind == MGLineAdded) added++;
        else { count += MAX(removed, added); removed = added = 0; }
    }
    return count + MAX(removed, added);
}
@end

/// The words of a line: letters and digits together, spaces together, and every other sign alone.
static NSUInteger Split(NSString *text, NSRange *words) {
    NSCharacterSet *letters = NSCharacterSet.alphanumericCharacterSet;
    NSUInteger count = 0;
    int last = 0;
    for (NSUInteger i = 0; i < text.length && count < MostWords; i++) {
        unichar c = [text characterAtIndex:i];
        int kind = c == ' ' || c == '\t' ? 1 : c == '_' || (c >= 0xd800 && c < 0xe000) || [letters characterIsMember:c] ? 2 : 0;
        if (kind && kind == last) words[count - 1].length++;
        else words[count++] = NSMakeRange(i, 1);
        last = kind;
    }
    if (count) words[count - 1].length = text.length - words[count - 1].location;   // the rest of a very long line
    return count;
}

@implementation MGDiff (Words)

+ (BOOL)words:(NSString *)before to:(NSString *)after removed:(NSIndexSet **)removed added:(NSIndexSet **)added {
    if (before.length > MostSigns || after.length > MostSigns || !before.length || !after.length) return NO;
    NSRange a[MostWords], b[MostWords];
    NSUInteger n = Split(before, a), m = Split(after, b), first = 0, last = 0;
    __block NSRange *x = a, *y = b;
    BOOL (^same)(NSUInteger, NSUInteger) = ^(NSUInteger i, NSUInteger j) {
        if (x[i].length != y[j].length) return NO;
        for (NSUInteger k = 0; k < x[i].length; k++) if ([before characterAtIndex:x[i].location + k] != [after characterAtIndex:y[j].location + k]) return NO;
        return YES;
    };
    while (first < n && first < m && same(first, first)) first++;
    while (last < n - first && last < m - first && same(n - 1 - last, m - 1 - last)) last++;
    NSUInteger rows = n - first - last, columns = m - first - last;
    NSMutableIndexSet *gone = [NSMutableIndexSet indexSet], *new = [NSMutableIndexSet indexSet];
    // The longest way through both that has the most in common, only where they differ.
    uint16_t *most = calloc((rows + 1) * (columns + 1), sizeof *most);
    #define MOST(i, j) most[(i) * (columns + 1) + (j)]
    for (NSUInteger i = rows; i-- > 0;) for (NSUInteger j = columns; j-- > 0;)
        MOST(i, j) = same(first + i, first + j) ? MOST(i + 1, j + 1) + 1 : MAX(MOST(i + 1, j), MOST(i, j + 1));
    for (NSUInteger i = 0, j = 0; i < rows || j < columns;) {
        if (i < rows && j < columns && same(first + i, first + j)) { i++; j++; }
        else if (j == columns || (i < rows && MOST(i + 1, j) >= MOST(i, j + 1))) [gone addIndexesInRange:a[first + i++]];
        else [new addIndexesInRange:b[first + j++]];
    }
    #undef MOST
    free(most);
    // Spaces at the beginning are alike in most lines and say nothing.
    NSUInteger (^signs)(NSString *, NSIndexSet *) = ^(NSString *text, NSIndexSet *without) {
        NSUInteger count = 0;
        for (NSUInteger i = 0; i < text.length; i++) { unichar c = [text characterAtIndex:i]; count += c != ' ' && c != '\t' && ![without containsIndex:i]; }
        return count;
    };
    NSUInteger common = signs(before, gone), whole = MIN(signs(before, nil), signs(after, nil));
    if (common * 3 < whole) return NO;
    if (removed) *removed = gone;
    if (added) *added = new;
    return YES;
}

- (NSUInteger)partnerOf:(NSUInteger)line {
    NSArray<MGDiffLine *> *lines = self.lines;
    MGLineKind kind = lines[line].kind;
    if (kind != MGLineAdded && kind != MGLineRemoved) return NSNotFound;
    // First all that went away, then all that came.
    NSUInteger from = line, middle, to;
    while (from > 0 && lines[from - 1].kind == kind) from--;
    if (kind == MGLineAdded) { middle = from; while (from > 0 && lines[from - 1].kind == MGLineRemoved) from--; }
    else { middle = line; while (middle < lines.count && lines[middle].kind == MGLineRemoved) middle++; }
    to = middle;
    while (to < lines.count && lines[to].kind == MGLineAdded) to++;
    NSUInteger other = kind == MGLineAdded ? from + (line - middle) : middle + (line - from);
    return kind == MGLineAdded ? (other < middle ? other : NSNotFound) : (other < to ? other : NSNotFound);
}
@end
