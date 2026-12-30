#import "MGArchive.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import <fcntl.h>
#import <sys/stat.h>

const uint32_t MGNoNumber = UINT32_MAX;

@implementation MGPacked
- (NSString *)name { return path.lastPathComponent; }
@end

/// The names of an entry as they stand in the archive, for reading them again in another code page.
@interface MGRawName : NSObject { @public NSData *name, *link; }
@end
@implementation MGRawName
@end

#pragma mark Old names

/// Older programs wrote names in the code page of their language, without a word about which one: of DOS, then of Windows.
static const struct { __unsafe_unretained NSString *language; unsigned pages[2]; __unsafe_unretained NSString *letters; } Pages[] = {
    { @"en", { 437, 1252 }, @"àáâäåæçèéêëìíîïñòóôöøùúûüß" }, { @"pl", { 852, 1250 }, @"ąćęłńóśźż" }, { @"de", { 850, 1252 }, @"äöüß" },
    { @"fr", { 850, 1252 }, @"àâæçèéêëîïôœùûüÿ" }, { @"it", { 850, 1252 }, @"àèéìíîòóùú" }, { @"es", { 850, 1252 }, @"áéíñóúü" },
    { @"nl", { 850, 1252 }, @"áèéêëíïóöúü" }, { @"pt", { 850, 1252 }, @"àáâãçéêíóôõú" }, { @"cs", { 852, 1250 }, @"áčďéěíňóřšťúůýž" },
    { @"uk", { 866, 1251 }, @"абвгґдеєжзиіїйклмнопрстуфхцчшщьюя" }, { @"ja", { 932 }, nil }, { @"zh-Hans", { 54936 }, nil }, { @"ko", { 949 }, nil },
};
/// Every byte means something in it, so it reads any name.
enum { LastPage = 437, Unicode = 65001 };

static NSString *TextIn(NSData *bytes, unsigned page) {
    return [[NSString alloc] initWithData:bytes encoding:CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(page))];
}

static BOOL IsEastern(NSString *language, unichar c) {
    if ([language isEqualToString:@"ko"]) return c >= 0xAC00 && c <= 0xD7A3;
    return (c >= 0x4E00 && c <= 0x9FFF) || ([language isEqualToString:@"ja"] && c >= 0x3041 && c <= 0x30FF);
}

/// The page that gives the most letters of the languages from all the names together. It may as well be Unicode that nobody marked.
static unsigned PageOf(NSArray<NSData *> *names, NSArray<NSString *> *languages) {
    NSMutableData *all = [NSMutableData data];
    for (NSData *name in names) { [all appendData:name]; [all appendBytes:"/" length:1]; }
    if (TextIn(all, Unicode)) return Unicode;
    unsigned best = LastPage;
    NSInteger most = NSIntegerMin;
    NSCharacterSet *letters = NSCharacterSet.letterCharacterSet;
    for (size_t i = 0; i <= sizeof Pages / sizeof *Pages; i++) for (int j = 0; j < 2; j++) {
        BOOL last = i == sizeof Pages / sizeof *Pages;
        unsigned page = last ? LastPage : Pages[i].pages[j];
        if (!page || (!last && ![languages containsObject:Pages[i].language])) continue;
        NSString *text = TextIn(all, page).lowercaseString;
        if (!text) continue;
        NSInteger worth = 0;
        for (NSUInteger at = 0; at < text.length; at++) {
            unichar c = [text characterAtIndex:at];
            if (c < 128) continue;
            BOOL known = NO;
            for (size_t k = 0; k < sizeof Pages / sizeof *Pages && !known; k++)
                known = [languages containsObject:Pages[k].language] && (Pages[k].letters ? [Pages[k].letters rangeOfString:[NSString stringWithCharacters:&c length:1] options:NSLiteralSearch].length > 0 : IsEastern(Pages[k].language, c));
            // Frames, currencies and signs hardly ever stand in names.
            worth += known ? 1 : [letters characterIsMember:c] ? 0 : -1;
        }
        if (worth > most) { most = worth; best = page; }
    }
    return best;
}

#pragma mark What a file is

/// Files that are archives inside, but belong to another program.
static NSString *const Documents = @" docx docm dotx xlsx xlsm xltx pptx pptm ppsx potx vsdx odt ods odp odg odf ott ots otp epub jar war ear apk aab xapk ipa xpi crx vsix nupkg whl appx msix kra ora sketch fig xmind kmz 3mf fcstd usdz gbk svgz emz wmz a lib pages numbers key ";
/// Endings of files with only one other file inside, and of files with many.
static NSString *const Single = @" gz bz2 xz zst lz lzma z ";
static NSString *const Whole = @" zip rar 7z tar iso cab lha lzh cpio deb tgz tbz tbz2 txz tzst tlz taz ";

static BOOL Among(NSString *ending, NSString *list) { return ending.length && [list containsString:[NSString stringWithFormat:@" %@ ", ending.lowercaseString]]; }

/// How the parts of one archive are numbered.
typedef NS_ENUM(uint8_t, MGNumbers) {
    MGNumbersNone,
    MGNumbersPart,    // name.part1.rar, name.part02.rar
    MGNumbersOld,     // name.rar, name.r00, …, name.r99, name.s00
    MGNumbersPlain,   // name.7z.001
};

static BOOL IsNumber(NSString *text) { return text.length && text.length < 9 && ![text stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithRange:NSMakeRange('0', 10)]].length; }

/// Takes the number of a part off a name.
static NSString *Cut(NSString *name, MGNumbers *numbers, NSInteger *number) {
    NSString *before = name.stringByDeletingPathExtension, *end = name.pathExtension;
    *numbers = MGNumbersNone;
    *number = 0;
    if (!end.length || !before.length) return name;
    if (end.length >= 3 && IsNumber(end)) { *numbers = MGNumbersPlain; *number = end.integerValue; return before; }
    if (![end caseInsensitiveCompare:@"rar"]) {
        NSString *part = before.pathExtension, *first = before.stringByDeletingPathExtension;
        if (first.length && [part.lowercaseString hasPrefix:@"part"] && IsNumber([part substringFromIndex:4])) { *numbers = MGNumbersPart; *number = [part substringFromIndex:4].integerValue; return first; }
        *numbers = MGNumbersOld;
        return before;
    }
    unichar letter = [end.lowercaseString characterAtIndex:0];
    if (end.length == 3 && letter >= 'r' && letter <= 'y' && IsNumber([end substringFromIndex:1])) { *numbers = MGNumbersOld; *number = (letter - 'r') * 100 + [end substringFromIndex:1].integerValue + 1; return before; }
    return name;
}

/// The name that the part with another number has.
static NSString *PartName(NSString *like, NSString *stem, MGNumbers numbers, NSInteger number) {
    switch (numbers) {
        case MGNumbersNone: return like;
        case MGNumbersPlain: return [NSString stringWithFormat:@"%@.%0*ld", stem, (int)(like.length - stem.length - 1), (long)number];
        case MGNumbersPart: return [NSString stringWithFormat:@"%@%@%0*ld%@", stem, [like substringWithRange:NSMakeRange(stem.length, 5)], (int)(like.length - stem.length - 9), (long)number, [like substringFromIndex:like.length - 4]];
        case MGNumbersOld: return number ? [NSString stringWithFormat:@"%@.%c%02ld", stem, (char)('r' + (number - 1) / 100), (long)(number - 1) % 100] : [stem stringByAppendingString:@".rar"];
    }
}

/// The files of one archive next to the given one, in order. `missing` is the first one that is not there.
static NSArray<NSString *> *PartsOf(NSString *path, NSString **missing, NSError **error) {
    NSString *name = path.lastPathComponent, *folder = path.stringByDeletingLastPathComponent, *end = name.pathExtension.lowercaseString;
    if ((end.length == 3 && [end hasPrefix:@"z"] && IsNumber([end substringFromIndex:1])) || ([end isEqualToString:@"zip"] && [MGFileOps exists:[path.stringByDeletingPathExtension stringByAppendingPathExtension:@"z01"]])) {
        if (error) *error = MGError(L(@"A ZIP archive cut into files .z01, .z02 cannot be opened. Join it first with the program that made it."));
        return nil;
    }
    MGNumbers numbers, theirs;
    NSInteger number, n;
    NSString *stem = Cut(name, &numbers, &number);
    if (numbers == MGNumbersNone) return @[path];
    NSArray<NSString *> *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:error];
    if (!names) return nil;
    NSMutableDictionary<NSNumber *, NSString *> *found = [NSMutableDictionary dictionary];
    for (NSString *other in names) {
        if (other.length < stem.length || [other compare:stem options:NSCaseInsensitiveSearch range:NSMakeRange(0, stem.length)]) continue;
        NSString *its = Cut(other, &theirs, &n);
        if (theirs == numbers && ![its caseInsensitiveCompare:stem] && (!found[@(n)] || [other isEqualToString:name])) found[@(n)] = [folder stringByAppendingPathComponent:other];
    }
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSInteger start = numbers == MGNumbersOld ? 0 : 1;
    for (NSString *p; (p = found[@(start + (NSInteger)parts.count)]);) [parts addObject:p];
    if (parts.count < found.count) *missing = PartName(name, stem, numbers, start + (NSInteger)parts.count);
    if (parts.count) return parts;
    if (error) *error = MGError([NSString stringWithFormat:L(@"Part %@ is missing."), *missing ?: name]);
    return nil;
}

/// The name of the part that follows the last one that is there.
static NSString *NextPart(NSString *last) {
    MGNumbers numbers;
    NSInteger number;
    NSString *name = last.lastPathComponent, *stem = Cut(name, &numbers, &number);
    return numbers == MGNumbersNone ? nil : PartName(name, stem, numbers, number + 1);
}

/// The path below the folder of the archive; nil for one that leads out of it.
static NSString *PlainPath(NSString *name) {
    unichar first = name.length ? [name characterAtIndex:0] : 0;
    // The beginning of a path of Windows, with a disk or a server.
    BOOL disk = name.length > 1 && [name characterAtIndex:1] == ':' && ((first | 32) >= 'a' && (first | 32) <= 'z') && (name.length == 2 || [name characterAtIndex:2] == '/' || [name characterAtIndex:2] == '\\');
    if (disk || [name hasPrefix:@"\\\\"] || [name hasPrefix:@"//"] || [name rangeOfString:@"\0"].length) return nil;
    BOOL plain = ![name containsString:@".."] && ![name containsString:@"//"] && ![name containsString:@"./"] && ![name hasSuffix:@"/."] && first != '/' && ![name isEqualToString:@"."];
    if (plain) return [name hasSuffix:@"/"] ? [name substringToIndex:name.length - 1] : name;
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    for (NSString *part in [name componentsSeparatedByString:@"/"]) {
        if (!part.length || [part isEqualToString:@"."]) continue;
        // Windows would take "\" for "/".
        for (NSString *p in [part componentsSeparatedByString:@"\\"]) if ([p isEqualToString:@".."]) return nil;
        [parts addObject:part];
    }
    return [parts componentsJoinedByString:@"/"];
}

#pragma mark Passwords

static NSMutableArray<NSString *> *known;   // the last one that worked comes first
static MGPasswordAsker asker;

/// Goes through the known passwords, then asks.
@interface MGKeys : NSObject { @public NSString *now; }
@end
@implementation MGKeys { NSMutableArray<NSString *> *_left; BOOL _asked; }
- (instancetype)init { if ((self = [super init])) [self renew]; return self; }
/// For the next file, which may have a password of its own.
- (void)renew {
    @synchronized (MGArchive.class) { _left = [known mutableCopy] ?: [NSMutableArray array]; }
    if (now) [_left removeObject:now];   // it has just failed
    _asked = NO;
}
/// NO when the user has none.
- (BOOL)next:(NSString *)name {
    now = _left.firstObject;
    if (now) { [_left removeObjectAtIndex:0]; return YES; }
    MGPasswordAsker ask = MGArchive.asks;
    now = ask ? ask(name, _asked) : nil;
    _asked = YES;
    return now != nil;
}
- (void)worked {
    if (!now) return;
    @synchronized (MGArchive.class) {
        if (!known) known = [NSMutableArray array];
        [known removeObject:now];
        [known insertObject:now atIndex:0];
    }
}
@end

#pragma mark -

@implementation MGArchive {
    NSString *_kind, *_filter;             // "zip", "7z", … or "raw" for a single packed file; "gzip", … around it, or "none"
    NSMutableArray<MGPacked *> *_all;      // in the order of the archive
    NSMutableDictionary<NSNumber *, MGRawName *> *_raw;   // by the place in _all
    NSMutableDictionary<NSString *, MGPacked *> *_byPath;
    NSString *_proven;                     // a password that has opened a file of it
    struct stat _seen;                     // the first part, before it was read
}

+ (void)setAsks:(MGPasswordAsker)block { asker = [block copy]; }
+ (MGPasswordAsker)asks { return asker; }
+ (void)forgetPasswords { @synchronized (self) { known = nil; } }

+ (BOOL)isArchiveName:(NSString *)name {
    MGNumbers numbers;
    NSInteger number;
    Cut(name, &numbers, &number);
    return numbers != MGNumbersNone || Among(name.pathExtension, Whole) || Among(name.pathExtension, Single);
}

+ (BOOL)isArchiveInside:(NSString *)name {
    static NSSet<NSString *> *endings;
    if (!endings) endings = [NSSet setWithArray:[@"docx xlsx pptx odt ods odp epub jar war apk ipa xpi crx vsix whl nupkg cbz cbr cb7 kmz 3mf sketch" componentsSeparatedByString:@" "]];
    return [endings containsObject:name.pathExtension.lowercaseString];
}

+ (NSString *)stemOf:(NSString *)name {
    MGNumbers numbers;
    NSInteger number;
    NSString *stem = Cut(name, &numbers, &number);
    for (int i = 0; i < 2; i++) {
        NSString *before = stem.stringByDeletingPathExtension, *end = stem.pathExtension;
        BOOL single = Among(end, Single);
        if (!before.length || !(single || Among(end, Whole))) break;
        stem = before;
        if (!single) break;
    }
    return stem.length ? stem : name;
}

/// TAR from before 1988 has no mark, only a sum of its first block.
static BOOL IsTar(const uint8_t *start, ssize_t length) {
    if (length < 512) return NO;
    if (!memcmp(start + 257, "ustar", 5)) return YES;
    char digits[9] = { 0 };
    uint32_t sum = 0;
    for (int i = 0, n = 0; i < 512; i++) {
        BOOL inside = i >= 148 && i < 156;
        sum += inside ? 32 : start[i];
        if (inside && start[i] >= '0' && start[i] <= '7') digits[n++] = (char)start[i];
    }
    return start[0] && *digits && strtoul(digits, NULL, 8) == sum;
}

+ (BOOL)isArchive:(NSString *)path {
    static const struct { const char *mark; uint8_t length; } Marks[] = {
        { "PK\3\4", 4 }, { "PK\5\6", 4 }, { "PK\7\b", 4 }, { "Rar!\x1a\a", 6 }, { "7z\xbc\xaf\x27\x1c", 6 }, { "\x1f\x8b\b", 3 }, { "\xfd" "7zXZ\0", 6 },
        { "\x28\xb5\x2f\xfd", 4 }, { "LZIP\1", 5 }, { "\x1f\x9d", 2 }, { "MSCF\0\0\0\0", 8 }, { "070701", 6 }, { "070702", 6 }, { "070707", 6 }, { "!<arch>\ndebian-binary", 21 },
    };
    NSString *missing;
    NSString *first = PartsOf(path, &missing, nil).firstObject ?: path;
    uint8_t start[512], disc[6];
    int fd = open(first.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return NO;
    ssize_t n = pread(fd, start, sizeof start, 0);
    BOOL is = IsTar(start, n);
    for (size_t i = 0; i < sizeof Marks / sizeof *Marks && !is; i++) is = n >= Marks[i].length && !memcmp(start, Marks[i].mark, Marks[i].length);
    if (!is && n >= 10) is = !memcmp(start, "BZh", 3) && !memcmp(start + 4, "1AY&SY", 6);
    if (!is && n > 6) is = !memcmp(start + 2, "-lh", 3) && start[6] == '-';
    if (!is && n && Among(path.pathExtension, @" lzma tlz ")) is = start[0] == 0x5d;
    // The first 32 KB of a disc are free for its own use.
    if (!is && pread(fd, disc, sizeof disc, 0x8000) == sizeof disc) is = !memcmp(disc + 1, "CD001", 5);
    close(fd);
    return is;
}

#pragma mark The list

static BOOL IsUnicode(const uint8_t *p, NSUInteger length) {
    for (NSUInteger i = 0; i < length; i++) if (p[i] > 127) return TextIn([NSData dataWithBytesNoCopy:(void *)p length:length freeWhenDone:NO], Unicode) != nil;
    return YES;
}
static NSString *Text(const uint8_t *p, NSUInteger length) { return [[NSString alloc] initWithBytes:p length:length encoding:NSUTF8StringEncoding]; }

/// NO when it failed; then the reader knows why.
- (BOOL)list:(MGReader *)reader {
    _all = [NSMutableArray array];
    _raw = [NSMutableDictionary dictionary];
    for (;;) @autoreleasepool {
        char kind = [reader next];
        const uint8_t *b = reader->body;
        if (kind == 'A') {
            NSString *names = Text(b + 1, reader->length - 1);
            NSArray<NSString *> *words = [names componentsSeparatedByString:@"\0"];
            _kind = words.firstObject;
            _filter = words.count > 1 ? words[1] : @"none";
            if (*b & 1 && !_missing) _missing = NextPart(_parts.lastObject);
        } else if (kind == 'E') {
            MGPacked *e = [MGPacked new];
            uint32_t length = MGShort(b + 32), target = MGShort(b + 36);
            e->number = e->source = MGShort(b);
            e->kind = MIN(b[4], MGPackedSpecial);
            e->encrypted = b[5] & 1;
            e->size = b[5] & 2 ? (int64_t)MIN(MGLong(b + 8), (uint64_t)INT64_MAX) : -1;
            e->time = b[5] & 4 ? (time_t)MGLong(b + 16) : 0;
            e->hasSum = b[5] & 8 && e->kind == MGPackedFile;
            e->mode = (uint16_t)(b[6] | b[7] << 8) & 0777;
            e->sum = MGShort(b + 28);
            if (IsUnicode(b + 40, length) && IsUnicode(b + 40 + length, target)) {
                e->path = Text(b + 40, length);
                if (target) e->target = Text(b + 40 + length, target);
            } else {
                MGRawName *raw = _raw[@(_all.count)] = [MGRawName new];
                raw->name = [NSData dataWithBytes:b + 40 length:length];
                raw->link = [NSData dataWithBytes:b + 40 + length length:target];
            }
            [_all addObject:e];
        } else if (kind == 'Q') return YES;
        // What was found before a missing part can still be used.
        else if (kind == 'X') return reader->code == MGReadingWell || (_missing && _all.count && reader->code == MGReadingDamaged);
    }
}

+ (instancetype)open:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGArchive *a = [self new];
    NSString *missing;
    a->_path = path;
    a->_parts = PartsOf(path, &missing, error);
    a->_missing = missing;
    if (!a->_parts) return nil;
    stat(a->_parts[0].fileSystemRepresentation, &a->_seen);
    MGKeys *keys = [MGKeys new];
    for (;;) {
        MGReader *reader = [MGReader start:@"list" parts:a->_parts password:keys->now numbers:nil cancelled:cancelled];
        if ([a list:reader]) break;
        if (reader->code == MGReadingNeedsPassword || reader->code == MGReadingWrongPassword) { if ([keys next:path.lastPathComponent]) continue; reader->code = MGReadingCancelled; }
        if (error) *error = missing && reader->code == MGReadingDamaged ? MGError([NSString stringWithFormat:L(@"Part %@ is missing."), missing]) : reader.error;
        return nil;
    }
    if (keys->now) { [keys worked]; a->_proven = keys->now; }
    for (NSString *part in a->_parts) { struct stat st; if (!stat(part.fileSystemRepresentation, &st)) a->_packedSize += st.st_size; }
    [a nameAll:nil];
    return a;
}

- (BOOL)hasOldNames { return _raw.count > 0; }
- (void)readNamesAs:(NSString *)language { if (_raw.count) [self nameAll:language]; }

/// One name alone could be read in several ways, so all of them choose one code page together.
- (void)nameAll:(NSString *)language {
    if (_raw.count) {
        NSMutableArray<NSData *> *old = [NSMutableArray array];
        for (NSNumber *i in [_raw.allKeys sortedArrayUsingSelector:@selector(compare:)]) for (NSData *d in @[_raw[i]->name, _raw[i]->link]) if (!IsUnicode(d.bytes, d.length)) [old addObject:d];
        unsigned page = PageOf(old, language ? @[language] : @[[MGLanguage bestFor:NSLocale.preferredLanguages], MGLanguage.current]);
        NSString *(^read)(NSData *) = ^(NSData *d) { return (IsUnicode(d.bytes, d.length) ? nil : TextIn(d, page)) ?: TextIn(d, Unicode) ?: TextIn(d, LastPage) ?: @""; };
        for (NSNumber *i in _raw) {
            MGPacked *e = _all[i.unsignedIntegerValue];
            e->path = read(_raw[i]->name);
            e->target = _raw[i]->link.length ? read(_raw[i]->link) : nil;
        }
    }
    if ([_kind isEqualToString:@"raw"] && _all.count == 1) _all[0]->path = [self singleName];
    [self build];
}

/// The name of the only file in a .gz and the like.
- (NSString *)singleName {
    MGNumbers numbers;
    NSInteger number;
    NSString *name = Cut(_path.lastPathComponent, &numbers, &number), *before = name.stringByDeletingPathExtension;
    if (before.length && Among(name.pathExtension, Single)) return before;
    if (before.length && Among(name.pathExtension, @" tgz tbz tbz2 txz tzst tlz taz ")) return [before stringByAppendingString:@".tar"];
    return [name stringByAppendingString:@".out"];
}

- (MGPacked *)folder:(NSString *)path {
    MGPacked *f = _byPath[path];
    if (f) return f;
    f = [MGPacked new];
    f->number = f->source = MGNoNumber;
    f->kind = MGPackedFolder;
    f->path = path;
    f->inside = [NSMutableArray array];
    _byPath[path] = f;
    _folderCount++;
    // As deep as a hostile name wants, so without calling itself.
    for (MGPacked *child = f; child != _top;) {
        NSString *above = child->path.stringByDeletingLastPathComponent;
        MGPacked *parent = _byPath[above];
        BOOL there = parent != nil;
        if (!there) {
            parent = [MGPacked new];
            parent->number = parent->source = MGNoNumber;
            parent->kind = MGPackedFolder;
            parent->path = above;
            parent->inside = [NSMutableArray array];
            _byPath[above] = parent;
            _folderCount++;
        }
        [parent->inside addObject:child];
        if (there) break;
        child = parent;
    }
    return f;
}

/// Puts everything into its folder. Many archives name only files.
- (void)build {
    enum { DeepestPath = 1000 };   // of a name; more no disk takes
    _byPath = [NSMutableDictionary dictionaryWithCapacity:_all.count];
    _top = [MGPacked new];
    _top->number = _top->source = MGNoNumber;
    _top->kind = MGPackedFolder;
    _top->path = @"";
    _top->inside = [NSMutableArray array];
    _byPath[@""] = _top;
    _folderCount = _fileCount = 0;
    _size = 0;
    _encrypted = NO;
    _hasSums = YES;
    NSMutableArray<NSString *> *unsafe = [NSMutableArray array];
    NSMutableArray<MGPacked *> *files = [NSMutableArray array];
    NSMutableDictionary<NSString *, MGPacked *> *firsts = nil;   // by their names, for copies; a later one wins over an earlier one
    for (MGPacked *e in _all) if (e->kind == MGPackedCopy) { firsts = [NSMutableDictionary dictionary]; break; }
    for (MGPacked *e in _all) @autoreleasepool {
        NSString *said = e->path, *path = PlainPath(said).precomposedStringWithCanonicalMapping;   // the disk takes both ways to write an accent for one name
        if (path && [path componentsSeparatedByString:@"/"].count > DeepestPath) path = nil;
        if (!path) { [unsafe addObject:said]; continue; }
        if (!path.length) continue;   // the folder itself, as in "tar c ."
        e->path = path;
        if (e->kind == MGPackedFolder) {
            MGPacked *f = [self folder:path];
            f->number = f->source = e->number;
            f->mode = e->mode;
            f->time = e->time;
            continue;
        }
        if (e->kind == MGPackedCopy) {
            MGPacked *first = firsts[PlainPath(e->target ?: @"").precomposedStringWithCanonicalMapping ?: @""];
            e->source = first ? first->source : MGNoNumber;
            e->size = first ? first->size : -1;
            e->encrypted = first && first->encrypted;
            if (first) firsts[path] = first;
        } else if (firsts && e->kind == MGPackedFile) firsts[path] = e;
        if (e->kind == MGPackedLink) e->size = (int64_t)[e->target lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        [files addObject:e];
    }
    for (MGPacked *e in files) @autoreleasepool { [self folder:e->path.stringByDeletingLastPathComponent]; }
    for (MGPacked *e in files) @autoreleasepool {
        MGPacked *folder = [self folder:e->path.stringByDeletingLastPathComponent];
        // Two files can have one name, or a file that of a folder. Both are shown and both can be unpacked.
        if (_byPath[e->path]) e->path = [MGFileOps freePathFor:e->path like:@"" taken:^BOOL(NSString *p) { return self->_byPath[p] != nil; }];
        _byPath[e->path] = e;
        [folder->inside addObject:e];
        _fileCount++;
        _encrypted |= e->encrypted;
        if (e->kind == MGPackedFile) _hasSums &= e->hasSum;
        if (e->kind != MGPackedCopy && e->size > 0 && __builtin_add_overflow(_size, e->size, &_size)) _size = INT64_MAX;
    }
    // Everything is known, so folders have their sizes at once. The deepest first.
    NSMutableArray<MGPacked *> *order = [NSMutableArray arrayWithObject:_top];
    for (NSUInteger at = 0; at < order.count; at++) for (MGPacked *e in order[at]->inside) if (e->inside) [order addObject:e];
    for (MGPacked *f in order.reverseObjectEnumerator) {
        f->size = 0;
        for (MGPacked *e in f->inside) if (e->size > 0 && __builtin_add_overflow(f->size, e->size, &f->size)) f->size = INT64_MAX;
    }
    _unsafe = unsafe;
}

- (MGPacked *)at:(NSString *)path { return _byPath[path]; }

- (NSString *)singleFolder {
    // Names that lead out of the folder are told about only with everything.
    return _top->inside.count == 1 && _top->inside[0]->inside && !_unsafe.count ? _top->inside[0]->path : nil;
}

- (NSString *)format {
    static NSDictionary<NSString *, NSString *> *around;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ around = @{ @"none": @"", @"gzip": @"GZ", @"bzip2": @"BZ2", @"zstd": @"ZST", @"lzip": @"LZ", @"compress": @"Z", @"compress (.Z)": @"Z" }; });
    NSString *a = around[_filter] ?: _filter.uppercaseString;
    if ([_kind isEqualToString:@"raw"]) return a;
    if ([_kind isEqualToString:@"ar"]) return @"DEB";
    return [_kind isEqualToString:@"tar"] && a.length ? [@"TAR." stringByAppendingString:a] : _kind.uppercaseString;
}

#pragma mark Reading

- (int64_t)wayTo:(MGPacked *)file {
    if (!([_kind isEqualToString:@"7z"] || [_kind isEqualToString:@"rar"] || ![_filter isEqualToString:@"none"])) return MAX(file->size, 0);
    int64_t all = 0;
    for (MGPacked *e in _all) if (e->kind == MGPackedFile && e->number <= file->source && __builtin_add_overflow(all, MAX(e->size, 0), &all)) return INT64_MAX;
    return all;
}

- (BOOL)isSuspicious:(int64_t)size {
    // More than this, packed 200 times smaller, is hardly ever honest.
    const int64_t huge = 10000000000;
    return size > huge && size / MAX(_packedSize, 1) > 200;
}

- (BOOL)isStill:(const struct stat *)now {
    return now->st_dev == _seen.st_dev && now->st_ino == _seen.st_ino && now->st_size == _seen.st_size && now->st_mtimespec.tv_sec == _seen.st_mtimespec.tv_sec && now->st_mtimespec.tv_nsec == _seen.st_mtimespec.tv_nsec;
}
- (void)lies:(NSString *)path { _path = path; _parts = @[path]; stat(path.fileSystemRepresentation, &_seen); }

- (NSString *)password:(BOOL (^)(void))cancelled {
    for (MGPacked *e in _all) if (e->encrypted && e->kind == MGPackedFile) {
        MGKeys *keys = [MGKeys new];
        return [self prove:keys with:e cancelled:cancelled] ? keys->now : nil;
    }
    return nil;
}

- (BOOL)canRead:(MGPacked *)file { @synchronized (self) { return !file->encrypted || _proven; } }

/// Finds the password for a file before anything is given out. NO when the user has none, or wants no more.
- (BOOL)prove:(MGKeys *)keys with:(MGPacked *)file cancelled:(BOOL (^)(void))cancelled {
    enum { Probe = 16 << 20 };   // so much of a file shows whether a password fits
    @synchronized (self) { keys->now = _proven; }
    if (keys->now) return YES;
    while ([keys next:file->path]) {
        MGReader *reader = [MGReader start:@"read" parts:_parts password:keys->now numbers:[NSIndexSet indexSetWithIndex:file->source] cancelled:cancelled];
        int64_t seen = 0;
        for (;;) {
            char kind = [reader next];
            if (kind == 'D' && (seen += reader->length) < Probe) continue;
            if (kind == 'D' || kind == 'Z' || kind == 'X' || kind == 'Q') break;
        }
        if (reader->code == MGReadingCancelled) return NO;
        if (reader->code == MGReadingNeedsPassword || reader->code == MGReadingWrongPassword) continue;
        if (reader->code == MGReadingWell) { [keys worked]; @synchronized (self) { _proven = keys->now; } }
        return YES;   // it may be damaged, which is told when its turn comes
    }
    return NO;
}

- (void)read:(NSArray<MGPacked *> *)files cancelled:(BOOL (^)(void))cancelled begun:(void (^)(MGPacked *))begun
        more:(BOOL (^)(MGPacked *, const void *, NSUInteger))more over:(void (^)(MGPacked *, NSError *))over {
    NSMutableDictionary<NSNumber *, MGPacked *> *left = [NSMutableDictionary dictionary];
    NSMutableIndexSet *numbers = [NSMutableIndexSet indexSet];
    MGPacked *locked;
    for (MGPacked *f in files) {
        if (f->source == MGNoNumber || f->kind == MGPackedSpecial || f->kind == MGPackedFolder) { begun(f); over(f, MGError([NSString stringWithFormat:L(@"Skipped, because it is not a usual file: %@"), f.name])); continue; }
        left[@(f->source)] = f;
        [numbers addIndex:f->source];
        if (f->encrypted && (!locked || f->source < locked->source)) locked = f;
    }
    MGKeys *keys = [MGKeys new];
    NSError *why = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
    uint32_t failedAt = MGNoNumber;
    BOOL goes = numbers.count && (!locked || [self prove:keys with:locked cancelled:cancelled]);
    // Every turn begins with a file that needs another password.
    while (goes && numbers.count) {
        MGReader *reader = [MGReader start:@"read" parts:_parts password:keys->now numbers:numbers cancelled:cancelled];
        MGPacked *f;
        BOOL told = NO, wanted = YES;
        for (goes = NO;;) {
            char kind = [reader next];
            if (kind == 'E') { f = left[@(MGShort(reader->body))]; told = NO; wanted = YES; }
            else if (kind == 'D' && f) {
                if (!told) { begun(f); told = YES; }
                wanted = wanted && more(f, reader->body, reader->length);
            } else if (kind == 'Z' && f) {
                BOOL key = reader->code == MGReadingNeedsPassword || reader->code == MGReadingWrongPassword;
                if (key && !told) {
                    // It has a password of its own.
                    if (failedAt != f->source) [keys renew];
                    failedAt = f->source;
                    goes = [keys next:f->path];
                    if (!goes) why = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
                    break;
                }
                if (!told) begun(f);
                if (f->encrypted && !reader->code && failedAt == f->source) [keys worked];
                [numbers removeIndex:f->source];
                over(f, reader.error);
                f = nil;
            } else if (kind == 'Q' || kind == 'X') {
                why = kind == 'Q' ? MGError(L(@"The archive is damaged.")) : reader.error ?: MGError(L(@"The archive is damaged."));
                if (kind == 'X' && (reader->code == MGReadingNeedsPassword || reader->code == MGReadingWrongPassword)) goes = [keys next:_path.lastPathComponent];
                if (told && f && !goes) { [numbers removeIndex:f->source]; over(f, why); }
                break;
            }
        }
    }
    // Nothing is passed over in silence.
    [numbers enumerateIndexesUsingBlock:^(NSUInteger n, BOOL *stop) { MGPacked *f = left[@(n)]; begun(f); over(f, why); }];
}

- (NSArray<NSString *> *)test:(BOOL (^)(int64_t, int64_t))moved {
    NSMutableDictionary<NSNumber *, MGPacked *> *names = [NSMutableDictionary dictionaryWithCapacity:_all.count];
    for (MGPacked *e in _all) names[@(e->number)] = e;
    MGKeys *keys = [MGKeys new];
    @synchronized (self) { keys->now = _proven; }
    __block BOOL stopped = NO;
    __block int64_t done = 0, all = 0;
    for (;;) {
        NSMutableArray<NSString *> *bad = [NSMutableArray array];
        MGReader *reader = [MGReader start:@"test" parts:_parts password:keys->now numbers:nil cancelled:^BOOL { return stopped = stopped || !moved(done, all); }];
        NSString *locked;
        for (;;) @autoreleasepool {
            char kind = [reader next];
            BOOL key = (kind == 'Z' || kind == 'X') && (reader->code == MGReadingNeedsPassword || reader->code == MGReadingWrongPassword);
            if (kind == 'P') { done = MAX(done, (int64_t)MGLong(reader->body)); all = (int64_t)MGLong(reader->body + 8); }
            else if (key) { locked = kind == 'Z' ? names[@(MGShort(reader->body))]->path : _path.lastPathComponent; break; }
            else if (kind == 'Z' && reader->code) [bad addObject:[NSString stringWithFormat:@"%@: %@", names[@(MGShort(reader->body))]->path ?: @"", reader.error.localizedDescription]];
            else if (kind == 'Q') { [keys worked]; return bad; }
            else if (kind == 'X') {
                if (reader->code == MGReadingCancelled) return nil;
                if (reader.error) [bad addObject:reader.error.localizedDescription];
                return bad;
            }
        }
        if (![keys next:locked ?: _path.lastPathComponent]) return nil;
    }
}
@end
