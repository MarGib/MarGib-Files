#import "MGGoTo.h"
#import <sys/stat.h>

@implementation MGWayTo {
    NSString *_plainName, *_plainPath;
}
- (void)setName:(NSString *)name { _name = name.copy; _plainName = nil; }
- (void)setPath:(NSString *)path { _path = path.copy; _plainPath = nil; }
- (void)setShown:(NSString *)shown { _shown = shown.copy; _plainPath = nil; }
- (NSString *)plainName { return _plainName ?: (_plainName = [MGGoTo plain:_name ?: @""]); }
- (NSString *)plainPath { return _plainPath ?: (_plainPath = [MGGoTo plain:_shown ?: _path ?: @""]); }
- (double)often:(NSTimeInterval)now {
    if (!_last) return 0;
    double days = (now - _last) / 86400;
    return _visits * (days <= 1 ? 4 : days <= 7 ? 2 : days <= 30 ? 1 : 0.5);
}
@end

@implementation MGGoTo

+ (NSString *)plain:(NSString *)text {
    static NSDictionary<NSNumber *, NSString *> *own;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ own = @{ @0x142: @"l", @0x141: @"l", @0xf8: @"o", @0xd8: @"o", @0x111: @"d", @0x110: @"d", @0x131: @"i" }; });
    text = text.precomposedStringWithCanonicalMapping;
    NSMutableString *out = [NSMutableString stringWithCapacity:text.length];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c < 0x80) { [out appendFormat:@"%C", c]; continue; }
        if (c >= 0x300 && c <= 0x36f) continue;
        NSString *plain = own[@(c)];
        if (plain) [out appendString:plain];
        else if ((c >= 0xc0 && c <= 0x24f) || (c >= 0x1e00 && c <= 0x1eff)) [out appendFormat:@"%C", [[NSString stringWithCharacters:&c length:1].decomposedStringWithCanonicalMapping characterAtIndex:0]];   // й and ї are letters of their own
        else [out appendFormat:@"%C", c];
    }
    return [out stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil];
}

static BOOL Parts(unichar c) { return c == ' ' || c == '\t' || c == 0xa0 || c == '.' || c == '_' || c == '-' || c == '(' || c == ')' || c == '/' || c == '\\'; }

/// 0 the whole name, 1 its beginning, 2 the beginning of a word, 3 inside, 4 only in the path, -1 nowhere.
static int Grade(NSString *word, MGWayTo *w) {
    NSString *name = w.plainName;
    NSRange r = [name rangeOfString:word options:NSLiteralSearch];
    if (!r.length) return [w.plainPath rangeOfString:word options:NSLiteralSearch].length ? 4 : -1;
    if (!r.location) return name.length == word.length ? 0 : 1;
    for (; r.length; r = [name rangeOfString:word options:NSLiteralSearch range:NSMakeRange(r.location + 1, name.length - r.location - 1)])
        if (Parts([name characterAtIndex:r.location - 1])) return 2;
    return 3;
}

static NSArray<NSString *> *Words(NSString *text) {
    return [[[MGGoTo plain:text] componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]];
}

+ (NSArray<MGWayTo *> *)find:(NSString *)text in:(NSArray<MGWayTo *> *)all now:(NSTimeInterval)now {
    NSArray<NSString *> *words = Words(text);
    if (!words.count) return all;
    typedef struct { int worst, sum, kind; double often; NSUInteger length, at; } Found;
    NSMutableData *data = [NSMutableData dataWithLength:all.count * sizeof(Found)];
    Found *found = data.mutableBytes;
    NSUInteger n = 0, i = 0;
    for (MGWayTo *w in all) {
        Found f = { .at = i++ };
        if (words.count == 1 && w.letter.length && [[self plain:w.letter] isEqualToString:words[0]]) f.worst = f.sum = -1;
        else {
            BOOL fits = YES;
            for (NSString *word in words) {
                int g = Grade(word, w);
                if (g < 0) { fits = NO; break; }
                f.worst = MAX(f.worst, g);
                f.sum += g;
            }
            if (!fits) continue;
        }
        f.kind = w.way == MGWayBookmark ? 0 : w.way == MGWayCommand ? 2 : 1;
        f.often = [w often:now];
        f.length = (w.shown ?: w.path).length;
        found[n++] = f;
    }
    qsort_b(found, n, sizeof(Found), ^int(const void *x, const void *y) {
        const Found *a = x, *b = y;
        if (a->worst != b->worst) return a->worst - b->worst;
        if (a->sum != b->sum) return a->sum - b->sum;
        if (a->kind != b->kind) return a->kind - b->kind;
        if (a->often != b->often) return a->often > b->often ? -1 : 1;
        if (a->length != b->length) return a->length < b->length ? -1 : 1;
        return a->at < b->at ? -1 : 1;
    });
    NSMutableArray *out = [NSMutableArray arrayWithCapacity:n];
    for (i = 0; i < n; i++) [out addObject:all[found[i].at]];
    return out;
}

+ (NSArray<NSValue *> *)marksOf:(NSString *)text in:(NSString *)name {
    // Every letter by itself, because the plain text can have another length.
    NSMutableString *plain = [NSMutableString string];
    NSMutableArray<NSValue *> *from = [NSMutableArray array], *marks = [NSMutableArray array];
    [name enumerateSubstringsInRange:NSMakeRange(0, name.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r, NSRange e, BOOL *stop) {
        NSString *p = [self plain:c];
        for (NSUInteger i = 0; i < p.length; i++) [from addObject:[NSValue valueWithRange:r]];
        [plain appendString:p];
    }];
    for (NSString *word in Words(text)) {
        NSRange best = [plain rangeOfString:word options:NSLiteralSearch];
        for (NSRange r = best; r.length; r = [plain rangeOfString:word options:NSLiteralSearch range:NSMakeRange(r.location + 1, plain.length - r.location - 1)])
            if (!r.location || Parts([plain characterAtIndex:r.location - 1])) { best = r; break; }
        if (best.length) [marks addObject:[NSValue valueWithRange:NSUnionRange(from[best.location].rangeValue, from[NSMaxRange(best) - 1].rangeValue)]];
    }
    return marks;
}

+ (NSString *)complete:(NSString *)typed folders:(NSArray<NSString *> *)folders fit:(NSArray<NSString *> **)fit {
    NSString *(^fold)(NSString *) = ^(NSString *s) { return [s.precomposedStringWithCanonicalMapping stringByFoldingWithOptions:NSCaseInsensitiveSearch locale:nil]; };
    NSString *begin = fold(typed);
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    for (NSString *f in folders) if ((![f hasPrefix:@"."] || [typed hasPrefix:@"."]) && (!begin.length || [fold(f) hasPrefix:begin])) [found addObject:f];
    [found sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [fold(a) compare:fold(b) options:NSLiteralSearch]; }];
    if (fit) *fit = found;
    if (!found.count) return typed;
    if (found.count == 1) return found[0];
    NSString *common = found[0].precomposedStringWithCanonicalMapping;
    NSUInteger n = common.length;
    for (NSString *f in found) {
        NSString *other = f.precomposedStringWithCanonicalMapping;
        n = MIN(n, other.length);
        for (NSUInteger i = 0; i < n; i++) {
            NSRange one = NSMakeRange(i, 1);
            if (![fold([common substringWithRange:one]) isEqualToString:fold([other substringWithRange:one])]) { n = i; break; }
        }
    }
    if (n && n < common.length && CFStringIsSurrogateHighCharacter([common characterAtIndex:n - 1])) n--;
    return n > typed.precomposedStringWithCanonicalMapping.length ? [common substringToIndex:n] : typed;
}
@end

#pragma mark Where the user has been

@implementation MGRecent {
    NSString *_file;
    NSMutableArray<MGWayTo *> *_all;
    BOOL _changed, _waiting;
    dispatch_queue_t _disk;
}
enum { MostRecent = 200 };

+ (MGRecent *)shared {
    static MGRecent *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *folder = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES)[0] stringByAppendingPathComponent:NSBundle.mainBundle.bundleIdentifier ?: @"MarGib Files"];
        shared = [[MGRecent alloc] initWithFile:[folder stringByAppendingPathComponent:@"places.ini"]];
        shared->_isOn = [NSUserDefaults.standardUserDefaults objectForKey:@"recentFolders"] == nil || [NSUserDefaults.standardUserDefaults boolForKey:@"recentFolders"];
    });
    return shared;
}

- (instancetype)initWithFile:(NSString *)file {
    if (!(self = [super init])) return nil;
    _file = file;
    _isOn = YES;
    _all = [NSMutableArray array];
    _disk = dispatch_queue_create("places", DISPATCH_QUEUE_SERIAL);
    struct stat st;
    if (stat(file.fileSystemRepresentation, &st) || st.st_size > 4 << 20) return self;
    for (NSString *line in [[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"]) {
        NSArray<NSString *> *p = [line componentsSeparatedByString:@"\t"];
        if (p.count != 3 || p[0].doubleValue <= 0 || p[1].integerValue <= 0 || !p[2].length || _all.count >= MostRecent) continue;   // a damaged line costs only itself
        MGWayTo *w = [MGWayTo new];
        w.way = MGWayRecent;
        w.last = p[0].doubleValue;
        w.visits = p[1].integerValue;
        w.path = p[2];
        [_all addObject:w];
    }
    [_all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MGWayTo *a, MGWayTo *b) { return a.last > b.last ? NSOrderedAscending : a.last < b.last ? NSOrderedDescending : NSOrderedSame; }];
    return self;
}
- (NSArray<MGWayTo *> *)all { return _all.copy; }

- (MGWayTo *)entry:(NSString *)path {
    for (MGWayTo *w in _all) if ([w.path isEqualToString:path]) return w;
    return nil;
}
- (void)visit:(NSString *)path at:(NSTimeInterval)now {
    if (!_isOn || !path.length || [path rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"\t\n"]].length) return;
    MGWayTo *w = [self entry:path];
    if (w) [_all removeObjectIdenticalTo:w];
    else { w = [MGWayTo new]; w.way = MGWayRecent; w.path = path; }
    w.visits++;
    w.last = now;
    [_all insertObject:w atIndex:0];
    if (_all.count > MostRecent) [_all removeLastObject];
    [self change];
}
- (void)forget:(NSString *)path {
    MGWayTo *w = [self entry:path];
    if (!w) return;
    [_all removeObjectIdenticalTo:w];
    [self change];
}
- (void)clear { [_all removeAllObjects]; _changed = YES; [self write]; }
- (void)setIsOn:(BOOL)on {
    _isOn = on;
    [NSUserDefaults.standardUserDefaults setBool:on forKey:@"recentFolders"];
    if (!on) [self clear];
}

- (void)change {
    _changed = YES;
    if (_waiting) return;
    _waiting = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ self->_waiting = NO; [self write]; });
}
- (void)write {
    if (!_changed) return;
    _changed = NO;
    NSMutableString *text = [NSMutableString string];
    for (MGWayTo *w in _all) [text appendFormat:@"%.0f\t%lu\t%@\n", w.last, w.visits, w.path];
    NSString *file = _file;
    dispatch_async(_disk, ^{
        if (!text.length) { unlink(file.fileSystemRepresentation); return; }
        [NSFileManager.defaultManager createDirectoryAtPath:file.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *part = [file stringByAppendingString:@".part"];
        unlink(part.fileSystemRepresentation);
        int f = open(part.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (f < 0) return;
        NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
        BOOL good = write(f, data.bytes, data.length) == (ssize_t)data.length;
        good &= !close(f);
        if (!good || rename(part.fileSystemRepresentation, file.fileSystemRepresentation)) unlink(part.fileSystemRepresentation);
    });
}
- (void)save { [self write]; dispatch_sync(_disk, ^{}); }
@end

#pragma mark Bookmarks

@implementation MGBookmarks
static NSString *const Names = @"bookmarkNames";   // path: { name, letter }
+ (NSArray<NSString *> *)paths { return [NSUserDefaults.standardUserDefaults stringArrayForKey:@"bookmarks"] ?: @[]; }
static NSString *Saved(NSString *path, NSString *key) {
    NSDictionary *one = path ? [NSUserDefaults.standardUserDefaults dictionaryForKey:Names][path] : nil;
    NSString *value = [one isKindOfClass:NSDictionary.class] ? one[key] : nil;
    return [value isKindOfClass:NSString.class] && value.length ? value : nil;
}
+ (NSString *)nameOf:(NSString *)path { return Saved(path, @"name"); }
+ (NSString *)letterOf:(NSString *)path { return Saved(path, @"letter"); }
+ (NSString *)pathOf:(NSString *)letter {
    NSString *plain = [MGGoTo plain:letter ?: @""], *close;
    for (NSString *path in self.paths) {
        NSString *own = [self letterOf:path];
        if ([own.uppercaseString isEqualToString:letter.uppercaseString]) return path;
        if (!close && plain.length && own && [[MGGoTo plain:own] isEqualToString:plain]) close = path;
    }
    return close;
}
+ (void)set:(NSString *)path name:(NSString *)name letter:(NSString *)letter {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    NSDictionary *before = [NSUserDefaults.standardUserDefaults dictionaryForKey:Names];
    letter = letter.length ? [letter substringWithRange:[letter rangeOfComposedCharacterSequenceAtIndex:0]].uppercaseString : nil;
    for (NSString *p in self.paths) {   // whatever is not a bookmark any more goes with this
        if ([p isEqualToString:path] || ![before[p] isKindOfClass:NSDictionary.class]) continue;
        NSMutableDictionary *one = [before[p] mutableCopy];
        if (letter && [one[@"letter"] isEqual:letter]) [one removeObjectForKey:@"letter"];
        if (one.count) all[p] = one;
    }
    NSMutableDictionary *mine = [NSMutableDictionary dictionary];
    if (name.length) mine[@"name"] = name;
    if (letter) mine[@"letter"] = letter;
    if (mine.count) all[path] = mine;
    [NSUserDefaults.standardUserDefaults setObject:all forKey:Names];
}
+ (void)setPaths:(NSArray<NSString *> *)paths { [NSUserDefaults.standardUserDefaults setObject:paths forKey:@"bookmarks"]; }
@end
