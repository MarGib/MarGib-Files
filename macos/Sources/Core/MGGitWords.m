#import "MGGitParts.h"

enum { MostSigns = 2000, MostWords = 400 };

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

@implementation MGGitDiff (Words)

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
    NSArray<MGGitLine *> *lines = self.lines;
    MGGitLineKind kind = lines[line].kind;
    if (kind != MGGitAdded && kind != MGGitRemoved) return NSNotFound;
    // First all that went away, then all that came.
    NSUInteger from = line, middle, to;
    while (from > 0 && lines[from - 1].kind == kind) from--;
    if (kind == MGGitAdded) { middle = from; while (from > 0 && lines[from - 1].kind == MGGitRemoved) from--; }
    else { middle = line; while (middle < lines.count && lines[middle].kind == MGGitRemoved) middle++; }
    to = middle;
    while (to < lines.count && lines[to].kind == MGGitAdded) to++;
    NSUInteger other = kind == MGGitAdded ? from + (line - middle) : middle + (line - from);
    return kind == MGGitAdded ? (other < middle ? other : NSNotFound) : (other < to ? other : NSNotFound);
}
@end
