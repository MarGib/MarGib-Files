#import "MGJournal.h"
#import "MGFileOps.h"
#import <fcntl.h>
#import <sys/stat.h>

@implementation MGCopy
- (NSData *)print {
    if (length < 0) return nil;
    CC_SHA256_CTX c;
    uint8_t size[8];
    NSMutableData *print = [NSMutableData dataWithLength:MGSum];
    OSWriteBigInt64(size, 0, length);
    CC_SHA256_Init(&c);
    CC_SHA256_Update(&c, sums.bytes, (CC_LONG)sums.length);
    CC_SHA256_Update(&c, size, 8);
    CC_SHA256_Final(print.mutableBytes, &c);
    return print;
}
- (BOOL)hasCopy { return state == MGCopyCopied || state == MGCopyFound || state == MGCopySame; }
@end

static NSString *const StateNames[] = { @"waiting", @"copied", @"found", @"same", @"failed", @"deleting", @"deleted" };
enum { States = sizeof StateNames / sizeof *StateNames };

@implementation MGJournal {
    NSMutableArray<MGCopy *> *_copies, *_latest;
    int _file;
    CFAbsoluteTime _settled;
}

static NSString *folder;
+ (NSString *)folder {
    return folder ?: [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"MarGib Files"] stringByAppendingPathComponent:@"Phone"];
}
+ (void)setFolder:(NSString *)path { folder = path.copy; }

- (instancetype)init { if ((self = [super init])) { _file = -1; _copies = [NSMutableArray array]; _latest = [NSMutableArray array]; _order = [MGOrder new]; } return self; }
- (void)dealloc { if (_file >= 0) close(_file); }
- (NSArray *)copies { return _copies; }
- (NSArray *)latest { return _latest; }

static NSData *Line(NSDictionary *facts) {
    NSMutableData *line = [[NSJSONSerialization dataWithJSONObject:facts options:NSJSONWritingWithoutEscapingSlashes error:nil] mutableCopy];
    [line appendBytes:"\n" length:1];
    return line;
}

/// Lines go to the system at once, so they survive the end of the program. The disk itself is asked less often: whoever goes on
/// compares the files with the sums anyway, and what a power failure took is only copied again.
- (BOOL)add:(NSData *)lines {
    @synchronized (self) {
        if (_file < 0) {
            _file = open(_path.fileSystemRepresentation, O_RDWR | O_APPEND | O_CLOEXEC);
            char last = '\n';
            struct stat st;
            if (_file >= 0 && !fstat(_file, &st) && st.st_size) pread(_file, &last, 1, st.st_size - 1);
            if (last != '\n' && write(_file, "\n", 1) != 1) return NO;   // a cut line must not swallow the next one
        }
        if (_file < 0) return NO;
        if (write(_file, lines.bytes, lines.length) != (ssize_t)lines.length) {
            close(_file);
            _file = -1;
            return NO;
        }
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (now - _settled > 3) { _settled = now; return !fsync(_file); }
        return YES;
    }
}

- (BOOL)settle { return [self add:[NSData data]] && _file >= 0 && (!fcntl(_file, F_FULLFSYNC) || !fsync(_file)); }

/// A small file next to the journal as long as the work is not done. Journals can be long, so the start of the program looks only at these.
- (NSString *)mark { return [_path.stringByDeletingPathExtension stringByAppendingPathExtension:@"open"]; }

- (void)keep:(MGPhoto *)photo {
    MGCopy *c = [MGCopy new];
    c->photo = photo;
    c->length = -1;
    c->number = (uint32_t)_copies.count;
    [_copies addObject:c];
}

static NSMutableDictionary *FactsOf(MGPhoto *p) {
    NSMutableDictionary *d = [@{ @"size": @(p->size), @"date": @(p->date), @"path": p->path } mutableCopy];
    if (![p->name isEqualToString:p->path.lastPathComponent]) d[@"name"] = p->name;
    return d;
}
static MGPhoto *PhotoOf(NSDictionary *d) {
    NSString *path = d[@"path"], *name = d[@"name"];
    if (![path isKindOfClass:NSString.class]) return nil;
    MGPhoto *p = [MGPhoto path:path size:[d[@"size"] longLongValue] date:[d[@"date"] longLongValue]];
    if (name) p->name = name;
    return p;
}

- (BOOL)beginWith:(NSArray<MGPhoto *> *)photos in:(NSString *)into error:(NSError **)error {
    if (![NSFileManager.defaultManager createDirectoryAtPath:into withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:error]) return NO;
    _started = time(NULL);
    for (int n = 0; _file < 0; n++) {
        _path = [into stringByAppendingPathComponent:[NSString stringWithFormat:@"%ld-%d.jsonl", _started, n]];
        _file = open(_path.fileSystemRepresentation, O_RDWR | O_APPEND | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
        if (_file < 0 && errno != EEXIST) { if (error) *error = MGPosixError(errno, _path); return NO; }
    }
    NSMutableDictionary *head = [@{ @"k": @"head", @"version": @1, @"phone": self.phone ?: @"", @"name": self.phoneName ?: @"", @"volume": self.volume ?: @"", @"mount": self.mount ?: @"",
                                    @"target": self.target, @"started": @(_started), @"order": self.order.facts } mutableCopy];
    if (self.moves) head[@"moves"] = @YES;
    NSMutableData *lines = [Line(head) mutableCopy];
    for (MGPhoto *p in photos) {
        @autoreleasepool {
            NSMutableDictionary *d = FactsOf(p);
            d[@"k"] = @"file";
            [lines appendData:Line(d)];
            [self keep:p];
        }
    }
    [lines appendData:Line(@{ @"k": @"listed", @"count": @(photos.count) })];   // tells whether the list is whole
    if ([self add:lines] && [self settle] && [[NSData data] writeToFile:self.mark options:0 error:nil]) return YES;
    if (error) *error = MGPosixError(errno, _path);
    unlink(_path.fileSystemRepresentation);
    return NO;
}

+ (instancetype)open:(NSString *)path {
    NSData *all = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    if (!all.length) return nil;
    MGJournal *me = [self new];
    me->_path = path;
    BOOL listed = NO;
    const char *s = all.bytes, *end = s + all.length;
    while (s < end) {
        @autoreleasepool {
            const char *stop = memchr(s, '\n', end - s) ?: end;
            NSDictionary *line = stop > s ? [NSJSONSerialization JSONObjectWithData:[NSData dataWithBytesNoCopy:(void *)s length:stop - s freeWhenDone:NO] options:0 error:nil] : nil;
            if ([line isKindOfClass:NSDictionary.class]) listed |= [me take:line];
            s = stop + 1;
        }
    }
    return listed && me.phone ? me : nil;
}

/// YES for the line that ends the list of files.
- (BOOL)take:(NSDictionary *)d {
    NSString *kind = d[@"k"];
    if (![kind isKindOfClass:NSString.class]) return NO;
    if ([kind isEqualToString:@"file"]) { MGPhoto *p = PhotoOf(d); if (p) [self keep:p]; return NO; }
    if ([kind isEqualToString:@"head"]) {
        self.phone = d[@"phone"];
        self.phoneName = d[@"name"];
        self.volume = d[@"volume"];
        self.mount = d[@"mount"];
        self.target = d[@"target"];
        self.order = [MGOrder facts:d[@"order"]];
        self.moves = [d[@"moves"] boolValue];
        _started = [d[@"started"] longLongValue];
        return NO;
    }
    if ([kind isEqualToString:@"listed"]) return [d[@"count"] unsignedIntegerValue] == _copies.count;
    if ([kind isEqualToString:@"finished"]) { _finished = YES; return NO; }
    if ([kind isEqualToString:@"stopped"] || [kind isEqualToString:@"begun"]) { _stopped = [kind isEqualToString:@"stopped"]; _finished = NO; return NO; }
    NSNumber *n = d[@"n"];
    if (![n isKindOfClass:NSNumber.class] || n.unsignedIntegerValue >= _copies.count) return NO;
    MGCopy *c = _copies[n.unsignedIntegerValue];
    if ([kind isEqualToString:@"sums"]) {
        NSData *more = [[NSData alloc] initWithBase64EncodedString:d[@"sums"] ?: @"" options:0];
        NSUInteger from = [d[@"from"] unsignedIntegerValue] * MGSum;
        if (from > c->sums.length || more.length % MGSum) return NO;   // a line before it is missing
        [self put:more from:from length:d[@"length"] ? [d[@"length"] longLongValue] : -1 into:c];
        c->converted = [d[@"converted"] boolValue];
    } else if ([kind isEqualToString:@"changed"]) {
        MGPhoto *p = PhotoOf(d);
        if (p) [self restart:c as:p];
    } else if ([kind isEqualToString:@"checked"]) c->checkedOnce = YES;
    else for (int i = 0; i < States; i++) if ([kind isEqualToString:StateNames[i]]) {
        c->state = i;
        c->checkedOnce = NO;
        c->place = d[@"to"];
        c->why = d[@"why"];
        if (i != MGCopyCopied) continue;
        if (_latest.count == 16) [_latest removeObjectAtIndex:0];
        [_latest addObject:c];
    }
    return NO;
}

- (void)put:(NSData *)sums from:(NSUInteger)from length:(int64_t)length into:(MGCopy *)c {
    if (!c->sums) c->sums = [NSMutableData dataWithCapacity:sums.length];
    c->sums.length = from;
    [c->sums appendData:sums];
    c->length = length;
}

- (void)restart:(MGCopy *)c as:(MGPhoto *)photo {
    c->photo = photo;
    c->sums = nil;
    c->length = -1;
    c->state = MGCopyWaiting;
    c->place = c->why = nil;
    c->converted = c->copiedNow = c->checkedNow = c->checkedOnce = NO;
}

- (BOOL)copy:(MGCopy *)c sums:(NSData *)sums from:(NSUInteger)piece length:(int64_t)length {
    NSMutableDictionary *d = [@{ @"k": @"sums", @"n": @(c->number), @"from": @(piece), @"sums": [sums base64EncodedStringWithOptions:0] ?: @"" } mutableCopy];
    if (length >= 0) d[@"length"] = @(length);
    if (c->converted) d[@"converted"] = @YES;
    if (![self add:Line(d)]) return NO;
    [self put:sums ?: [NSData data] from:piece * MGSum length:length into:c];
    return YES;
}

- (BOOL)copy:(MGCopy *)c became:(MGCopyState)state place:(NSString *)place why:(NSString *)why {
    NSMutableDictionary *d = [@{ @"k": StateNames[state], @"n": @(c->number) } mutableCopy];
    d[@"to"] = place;
    d[@"why"] = why;
    if (![self add:Line(d)]) return NO;
    c->state = state;
    c->place = place;
    c->why = why;
    c->checkedOnce = NO;
    return YES;
}

- (BOOL)checked:(MGCopy *)c { return c->checkedOnce || ([self add:Line(@{ @"k": @"checked", @"n": @(c->number) })] && (c->checkedOnce = YES)); }

- (BOOL)copy:(MGCopy *)c restartsAs:(MGPhoto *)photo {
    NSMutableDictionary *d = FactsOf(photo);
    d[@"k"] = @"changed";
    d[@"n"] = @(c->number);
    if (![self add:Line(d)]) return NO;
    [self restart:c as:photo];
    return YES;
}

- (BOOL)finish {
    if (![self add:Line(@{ @"k": @"finished" })]) return NO;
    unlink(self.mark.fileSystemRepresentation);
    return _finished = YES;
}

- (BOOL)stop:(BOOL)stopped {
    if (![self add:Line(@{ @"k": stopped ? @"stopped" : @"begun" })]) return NO;
    [[stopped ? @"stopped" : @"" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:self.mark options:0 error:nil];
    _finished = NO;
    _stopped = stopped;
    return YES;
}

- (NSString *)targetOn:(MGCopyDisk *)disk {
    if ([[disk volumeOf:self.target] isEqualToString:self.volume]) return self.target;
    NSString *mount = [disk mountOf:self.volume];
    if (!mount || self.mount.length < 2 || ![self.target hasPrefix:self.mount]) return nil;
    NSString *moved = [mount stringByAppendingPathComponent:[self.target substringFromIndex:self.mount.length]];
    return [[disk volumeOf:moved] isEqualToString:self.volume] ? moved : nil;
}

+ (NSArray<NSString *> *)files:(NSString *)ending in:(NSString *)folder {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) if ([n.pathExtension isEqualToString:ending]) [all addObject:[folder stringByAppendingPathComponent:n]];
    return all;
}

+ (NSArray<MGJournal *> *)allIn:(NSString *)folder {
    NSMutableArray<MGJournal *> *all = [NSMutableArray array];
    for (NSString *p in [self files:@"jsonl" in:folder]) { MGJournal *j = [self open:p]; if (j) [all addObject:j]; }
    [all sortUsingComparator:^(MGJournal *a, MGJournal *b) { return a->_started != b->_started ? (a->_started > b->_started ? NSOrderedAscending : NSOrderedDescending) : [b->_path compare:a->_path options:NSNumericSearch]; }];
    return all;
}

+ (NSDictionary<NSString *, NSNumber *> *)unfinishedIn:(NSString *)folder {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *mark in [self files:@"open" in:folder])
        all[[mark.stringByDeletingPathExtension stringByAppendingPathExtension:@"jsonl"]] = @([[NSData dataWithContentsOfFile:mark] isEqual:[@"stopped" dataUsingEncoding:NSUTF8StringEncoding]]);
    return all;
}
@end

@implementation MGPast {
    NSMutableDictionary<NSString *, NSMutableArray<MGCopy *> *> *_all;
    NSMapTable<MGCopy *, MGJournal *> *_from;
}

static NSString *KeyOf(MGPhoto *p) { return [NSString stringWithFormat:@"%lld %ld %@", p->size, p->date, p->path]; }

- (instancetype)initWithJournals:(NSArray<MGJournal *> *)journals phone:(NSString *)phone {
    if (!(self = [super init])) return nil;
    _all = [NSMutableDictionary dictionary];
    _from = [NSMapTable mapTableWithKeyOptions:NSMapTableStrongMemory | NSMapTableObjectPointerPersonality valueOptions:NSMapTableStrongMemory];
    for (MGJournal *j in journals) {
        if (![j.phone isEqualToString:phone]) continue;
        for (MGCopy *c in j.copies) {
            if (!c->place || c->length < 0 || c->state == MGCopyFailed) continue;
            NSString *key = KeyOf(c->photo);
            NSMutableArray *list = _all[key] ?: (_all[key] = [NSMutableArray array]);
            [list addObject:c];
            [_from setObject:j forKey:c];
        }
    }
    return self;
}
- (NSArray<MGCopy *> *)copiesOf:(MGPhoto *)photo { return _all[KeyOf(photo)]; }
- (MGJournal *)journalOf:(MGCopy *)copy { return [_from objectForKey:copy]; }
@end
