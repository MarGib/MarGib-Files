#import "MGWeb.h"
#import "MGProjects.h"
#import "MGServerSpace.h"
#import <CommonCrypto/CommonDigest.h>
#import <fcntl.h>
#import <fnmatch.h>
#import <sys/stat.h>

static NSString *Hex(const uint8_t *bytes) {
    char text[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) snprintf(text + 2 * i, 3, "%02x", bytes[i]);
    return @(text);
}

NSString *MGWebSum(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return nil;
    enum { Piece = 1 << 18 };
    void *buffer = malloc(Piece);
    CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    ssize_t n;
    while ((n = read(fd, buffer, Piece)) > 0) CC_SHA256_Update(&sum, buffer, (CC_LONG)n);
    free(buffer);
    close(fd);
    uint8_t out[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(out, &sum);
    return n ? nil : Hex(out);
}

@implementation MGWeb { MGWebRecord *_record; }

static NSString *home;
+ (NSString *)folder {
    if (!home) home = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"MarGib Files/Sites"];
    return home;
}
+ (void)setFolder:(NSString *)folder { home = [folder copy]; }

+ (NSArray<NSString *> *)usual {
    return @[@".git", @".svn", @".hg", @"node_modules", @".env*", @"*.pem", @"*.key", @"*.p12", @"*.pfx", @"id_rsa*", @"id_ed25519*", @".DS_Store", @"._*", @"Thumbs.db", @"desktop.ini",
             @".idea", @".vscode", @"*.swp", @"*.swo", @"*~", @".#*", @"*.tmp", @"*.part", @"*.mgpart", @".mg-*.part", @".mg-*.old"];
}
static const char *const secrets[] = { ".env*", "*.pem", "*.key", "*.p12", "*.pfx", "id_rsa*", "id_ed25519*" };
+ (BOOL)isSecret:(NSString *)name {
    for (size_t i = 0; i < sizeof secrets / sizeof *secrets; i++) if (!fnmatch(secrets[i], name.UTF8String, FNM_CASEFOLD)) return YES;
    return NO;
}
+ (BOOL)guardsSecrets:(NSString *)pattern {
    for (size_t i = 0; i < sizeof secrets / sizeof *secrets; i++) if ([pattern isEqualToString:@(secrets[i])]) return YES;
    return [self isSecret:pattern];
}

static NSString *Clean(NSString *path) {
    while (path.length > 1 && [path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    return path;
}

- (instancetype)initWith:(NSString *)here and:(NSString *)there {
    self = [super init];
    _here = [Clean(here) copy];
    _there = [Clean(there) copy];
    NSData *both = [[NSString stringWithFormat:@"%@\n%@", _here, _there].precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t sum[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(both.bytes, (CC_LONG)both.length, sum);
    _ident = [Hex(sum) substringToIndex:32];
    _name = _here.lastPathComponent;
    _address = @"";
    _skipped = MGWeb.usual;
    return self;
}

/// One object for each pair, so that every window and the sending share its record.
static NSMutableDictionary<NSString *, MGWeb *> *known;
+ (instancetype)one:(NSString *)here and:(NSString *)there {
    MGWeb *new = [[self alloc] initWith:here and:there];
    @synchronized (MGWeb.class) {
        if (!known) known = [NSMutableDictionary dictionary];
        NSString *key = [MGWeb.folder stringByAppendingPathComponent:new.ident];
        return known[key] ?: (known[key] = new);
    }
}

static NSString *Words(id value) { return [value isKindOfClass:NSString.class] ? value : nil; }
static NSString *const Kind = @"site";

+ (NSArray<MGWeb *> *)all {
    NSMutableArray *all = [NSMutableArray array];
    for (NSDictionary *e in [MGProjects.shared entriesOf:Kind]) {
        NSString *here = Words(e[@"path"]), *there = Words(e[@"there"]);
        if (!here.isAbsolutePath || ![there hasPrefix:@"server:"]) continue;
        MGWeb *w = [self one:here and:there];
        @synchronized (w) {
            if (!w->_isSaved) {
                w->_isSaved = YES;
                w.name = Words(e[@"name"]) ?: w.name;
                w.address = Words(e[@"address"]) ?: @"";
                NSArray *skipped = e[@"skipped"];
                if ([skipped isKindOfClass:NSArray.class]) w.skipped = [skipped filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(id x, id b) { return Words(x).length > 0; }]];
                w.atOnce = [e[@"atOnce"] isEqual:@YES];
                w.direct = [e[@"direct"] isEqual:@YES];
                w.compared = [e[@"compared"] isEqual:@YES];
            }
        }
        if (![all containsObject:w]) [all addObject:w];
    }
    return all;
}

+ (instancetype)of:(NSString *)here and:(NSString *)there {
    [self all];
    return [self one:here and:there];
}

static NSString *Below(NSString *path, NSString *folder) {
    if ([path isEqualToString:folder]) return @"";
    if ([folder isEqualToString:@"/"]) return [path substringFromIndex:1];
    return path.length > folder.length && [path hasPrefix:folder] && [path characterAtIndex:folder.length] == '/' ? [path substringFromIndex:folder.length + 1] : nil;
}

+ (instancetype)at:(NSString *)path relative:(NSString **)relative {
    MGWeb *best;
    NSString *rest;
    path = Clean(path);
    BOOL far = [path hasPrefix:@"server:"];
    for (MGWeb *w in self.all) {
        NSString *r = Below(path, far ? w.there : w.here);
        if (r && (!best || r.length < rest.length)) { best = w; rest = r; }
    }
    if (relative) *relative = rest;
    return best;
}

- (void)save {
    @synchronized (self) { _isSaved = YES; }
    [MGProjects.shared setEntry:@{ @"kind": Kind, @"path": self.here, @"there": self.there, @"name": self.name ?: @"", @"address": self.address ?: @"", @"skipped": self.skipped ?: @[],
                                   @"atOnce": @(self.atOnce), @"direct": @(self.direct), @"compared": @(self.compared) } same:@[@"kind", @"path", @"there"]];
}
- (void)forget {
    @synchronized (self) { _isSaved = NO; }
    self.atOnce = NO;
    [MGProjects.shared removeEntry:@{ @"kind": Kind, @"path": self.here, @"there": self.there }];
}

- (MGServer *)server { return [MGServer withKey:[self.there componentsSeparatedByString:@"/"].firstObject]; }
- (NSString *)place { return [MGWeb.folder stringByAppendingPathComponent:self.ident]; }
- (MGWebRecord *)record {
    @synchronized (self) { return _record ?: (_record = [[MGWebRecord alloc] initWithFile:[self.place stringByAppendingPathComponent:@"record"]]); }
}

- (BOOL)skips:(NSString *)relative {
    const char *whole = relative.UTF8String, *slash = whole ? strrchr(whole, '/') : NULL, *name = slash ? slash + 1 : whole;
    if (!whole || !*whole) return NO;
    for (NSString *p in self.skipped) {
        const char *pattern = p.UTF8String;
        if (*pattern == '/' ? !fnmatch(pattern + 1, whole, FNM_CASEFOLD | FNM_PATHNAME) : !fnmatch(pattern, name, FNM_CASEFOLD)) return YES;
    }
    return NO;
}
- (BOOL)skipsAnywhere:(NSString *)relative {
    for (NSUInteger i = 1; i <= relative.length; i++)
        if ((i == relative.length || [relative characterAtIndex:i] == '/') && [self skips:[relative substringToIndex:i]]) return YES;
    return NO;
}

- (NSString *)hereOf:(NSString *)relative { return relative.length ? [self.here stringByAppendingPathComponent:relative] : self.here; }
- (NSString *)thereOf:(NSString *)relative { return relative.length ? [NSString stringWithFormat:@"%@/%@", self.there, relative] : self.there; }
- (NSString *)insideOf:(NSString *)relative {
    NSString *path = [self thereOf:relative];
    NSRange slash = [path rangeOfString:@"/"];
    return slash.length ? [path substringFromIndex:slash.location] : @"/";
}

+ (NSString *)addressFrom:(NSString *)typed {
    NSString *text = [typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!text.length) return nil;
    if (![text containsString:@"://"]) text = [@"https://" stringByAppendingString:text];
    NSURLComponents *c = [NSURLComponents componentsWithString:text];
    NSString *scheme = c.scheme.lowercaseString;
    return ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) && c.host.length && !c.password ? Clean(text) : nil;
}

- (NSURL *)pageOf:(NSString *)relative {
    NSString *address = [MGWeb addressFrom:self.address];
    if (!address) return nil;
    NSString *ending = relative.pathExtension.lowercaseString, *name = relative.lastPathComponent.lowercaseString;
    NSString *path = [@[@"html", @"htm", @"php"] containsObject:ending] ? relative : @"";
    if ([name hasPrefix:@"index."]) path = path.stringByDeletingLastPathComponent;
    BOOL folder = path.length && ![path isEqualToString:relative];
    NSURLComponents *c = [NSURLComponents componentsWithString:address];
    NSString *base = [c.path hasSuffix:@"/"] ? c.path : [c.path stringByAppendingString:@"/"];
    c.path = [base stringByAppendingString:folder ? [path stringByAppendingString:@"/"] : path];
    c.fragment = c.query = nil;
    return c.URL;
}
@end

#pragma mark - What was sent

@implementation MGWebEntry
@end

@implementation MGWebRecord {
    NSString *_file;
    NSMutableDictionary<NSString *, MGWebEntry *> *_all, *_begun;
    NSUInteger _lines;
    int _fd;
}

+ (NSString *)keyOf:(NSString *)relative { return relative.precomposedStringWithCanonicalMapping; }

// A line is a list: the path, then what is known of the file. The path alone means that nothing is; a sign after the path, that it is on its way.
static NSArray *RowOf(NSString *path, MGWebEntry *e, BOOL begun) {
    NSMutableArray *row = [NSMutableArray arrayWithObject:path];
    if (begun) [row addObject:e ? @"+" : @"-"];
    if (e) [row addObjectsFromArray:@[@(e->size), @(e->time), @(e->thereSize), @(e->thereTime), @(e->mode), @(e->when), e->sum ?: @"", e->name ?: @""]];
    return row;
}
static MGWebEntry *EntryOf(NSArray *row, NSUInteger from) {
    if (row.count < from + 8) return nil;
    for (NSUInteger i = 0; i < 8; i++) if (![row[from + i] isKindOfClass:i < 6 ? NSNumber.class : NSString.class]) return nil;
    MGWebEntry *e = [MGWebEntry new];
    e->size = [row[from] longLongValue];
    e->time = [row[from + 1] longLongValue];
    e->thereSize = [row[from + 2] longLongValue];
    e->thereTime = [row[from + 3] longLongValue];
    e->mode = [row[from + 4] intValue];
    e->when = [row[from + 5] longLongValue];
    e->sum = [row[from + 6] length] ? row[from + 6] : nil;
    e->name = [row[from + 7] length] ? row[from + 7] : nil;
    return e;
}
static NSData *LineOf(NSArray *row) {
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:row options:0 error:nil] mutableCopy];
    [line appendBytes:"\n" length:1];
    return line;
}

- (instancetype)initWithFile:(NSString *)file {
    self = [super init];
    _file = [file copy];
    _all = [NSMutableDictionary dictionary];
    _begun = [NSMutableDictionary dictionary];
    _fd = -1;
    NSData *data = [NSData dataWithContentsOfFile:file];
    const char *at = data.bytes, *end = at + data.length;
    while (at < end) @autoreleasepool {
        const char *stop = memchr(at, '\n', end - at);
        if (!stop) break;   // the program ended while it wrote this
        id row = [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)at length:stop - at freeWhenDone:NO] options:0 error:nil];
        at = stop + 1;
        _lines++;
        if (![row isKindOfClass:NSArray.class] || !Words([row firstObject])) continue;
        NSString *path = row[0], *sign = [row count] > 1 ? Words(row[1]) : nil;
        if (sign) _begun[path] = [sign isEqualToString:@"+"] ? EntryOf(row, 2) : nil;
        else _all[path] = EntryOf(row, 1);
    }
    if (at < end || _lines > 2 * (_all.count + _begun.count) + 100) [self rewrite];
    return self;
}
- (void)dealloc { if (_fd >= 0) close(_fd); }

/// Everything anew, all or nothing.
- (void)rewrite {
    NSMutableData *data = [NSMutableData data];
    [_all enumerateKeysAndObjectsUsingBlock:^(NSString *path, MGWebEntry *e, BOOL *stop) { [data appendData:LineOf(RowOf(path, e, NO))]; }];
    [_begun enumerateKeysAndObjectsUsingBlock:^(NSString *path, MGWebEntry *e, BOOL *stop) { [data appendData:LineOf(RowOf(path, e, YES))]; }];
    if (![data writeToFile:_file options:NSDataWritingAtomic error:nil]) return;
    chmod(_file.fileSystemRepresentation, 0600);
    if (_fd >= 0) close(_fd);
    _fd = -1;
    _lines = _all.count + _begun.count;
}

- (void)write:(NSArray *)row {
    if (_fd < 0) {
        [NSFileManager.defaultManager createDirectoryAtPath:_file.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
        _fd = open(_file.fileSystemRepresentation, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
    }
    NSData *line = LineOf(row);
    if (_fd >= 0 && write(_fd, line.bytes, line.length) == (ssize_t)line.length) _lines++;
}

- (NSUInteger)count { @synchronized (self) { return _all.count; } }
- (NSDictionary<NSString *, MGWebEntry *> *)all { @synchronized (self) { return [_all copy]; } }
- (NSDictionary<NSString *, MGWebEntry *> *)begun { @synchronized (self) { return [_begun copy]; } }
- (MGWebEntry *)at:(NSString *)relative { @synchronized (self) { return _all[[MGWebRecord keyOf:relative]]; } }
- (void)set:(MGWebEntry *)entry at:(NSString *)relative {
    relative = [MGWebRecord keyOf:relative];
    @synchronized (self) {
        if (!entry && !_all[relative]) return;
        _all[relative] = entry;
        [self write:RowOf(relative, entry, NO)];
    }
}
- (void)began:(NSString *)relative entry:(MGWebEntry *)entry {
    relative = [MGWebRecord keyOf:relative];
    @synchronized (self) { _begun[relative] = entry; [self write:RowOf(relative, entry, YES)]; }
}
- (void)ended:(NSString *)relative {
    relative = [MGWebRecord keyOf:relative];
    @synchronized (self) {
        if (!_begun[relative]) return;
        _begun[relative] = nil;
        [self write:RowOf(relative, nil, YES)];
    }
}
@end
