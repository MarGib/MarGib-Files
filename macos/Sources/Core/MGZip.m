#import "MGZip.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGReader.h"
#import <sys/stat.h>
#import <time.h>

enum {
    Local = 0x04034b50, Central = 0x02014b50, End = 0x06054b50, End64 = 0x06064b50, WayToEnd64 = 0x07064b50, Descriptor = 0x08074b50,
    Large = 1, OtherName = 0x7075,      // kinds of extra fields: large numbers, and the name in Unicode beside an old one
    Behind = 1 << 3, IsUnicode = 1 << 11, HiddenList = 1 << 13,
    LocalSize = 30, LineSize = 46, EndSize = 22,
};
static const uint64_t LongestList = 256 << 20;   // as in the program that reads
static const uint64_t Farthest = 1ULL << 60;     // so that no sum of two runs over

static uint16_t Two(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }
static void PutTwo(uint8_t *p, uint64_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void PutFour(uint8_t *p, uint64_t v) { MGPutShort(p, (uint32_t)MIN(v, UINT32_MAX)); }

static BOOL ReadAt(int file, void *to, size_t size, off_t at) {
    for (uint8_t *p = to; size;) {
        ssize_t n = pread(file, p, size, at);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        p += n; at += n; size -= (size_t)n;
    }
    return YES;
}

/// Extra fields without those of two kinds. What cannot be divided stays as it is.
static NSData *Without(const uint8_t *p, NSUInteger size, uint16_t one, uint16_t two) {
    NSMutableData *left = [NSMutableData data];
    while (size) {
        NSUInteger n = size < 4 ? size : MIN(size, 4u + Two(p + 2));
        if (size < 4 || (Two(p) != one && Two(p) != two)) [left appendBytes:p length:n];
        p += n; size -= n;
    }
    return left;
}

@implementation MGZip {
@public
    int _file;
    off_t _from;
    NSMutableData *_parts, *_list;
}

- (const MGZipPart *)parts { return _parts.bytes; }
- (NSUInteger)count { return _parts.length / sizeof(MGZipPart); }
- (const uint8_t *)line:(NSUInteger)i { return (const uint8_t *)_list.bytes + self.parts[i].line; }
- (NSData *)nameAt:(NSUInteger)i { return [NSData dataWithBytes:[self line:i] + LineSize length:self.parts[i].name]; }

/// One line of the list; 0 when it is not quite ordinary.
static NSUInteger Line(const uint8_t *p, NSUInteger left, MGZipPart *part) {
    if (left < LineSize || MGShort(p) != Central) return 0;
    part->flags = Two(p + 8);
    part->sum = MGShort(p + 16);
    part->packed = MGShort(p + 20);
    part->size = MGShort(p + 24);
    part->name = Two(p + 28);
    part->extra = Two(p + 30);
    part->comment = Two(p + 32);
    part->start = MGShort(p + 42);
    NSUInteger size = LineSize + (NSUInteger)part->name + part->extra + part->comment;
    if (left < size || Two(p + 34) || part->flags & HiddenList) return 0;
    uint64_t *numbers[] = { &part->size, &part->packed, &part->start };
    const uint8_t *large = NULL, *e = p + LineSize + part->name, *stop = e + part->extra;
    for (; e + 4 <= stop && e + 4 + Two(e + 2) <= stop; e += 4 + Two(e + 2)) if (Two(e) == Large) { large = e + 4; stop = large + Two(e + 2); break; }
    for (int i = 0; i < 3; i++) if (*numbers[i] == UINT32_MAX) {
        if (!large || large + 8 > stop) return 0;
        *numbers[i] = MGLong(large);
        large += 8;
    }
    return part->packed > Farthest || part->start > Farthest ? 0 : size;
}

+ (instancetype)of:(int)file from:(off_t)from {
    struct stat st;
    if (fstat(file, &st) || st.st_size - from < EndSize) return nil;
    uint64_t length = (uint64_t)(st.st_size - from);
    NSMutableData *tail = [NSMutableData dataWithLength:MIN(length, (uint64_t)EndSize + UINT16_MAX)];
    uint8_t *t = tail.mutableBytes;
    uint64_t before = length - tail.length;
    if (!ReadAt(file, t, tail.length, from + (off_t)before)) return nil;
    NSInteger end = (NSInteger)tail.length - EndSize;
    while (end >= 0 && (MGShort(t + end) != End || (NSUInteger)end + EndSize + Two(t + end + 20) != tail.length)) end--;
    // Several files have numbers here.
    if (end < 0 || Two(t + end + 4) || Two(t + end + 6)) return nil;
    uint64_t count = Two(t + end + 10), size = MGShort(t + end + 12), start = MGShort(t + end + 16), listEnd = before + (uint64_t)end;
    if (end >= 20 && MGShort(t + end - 20) == WayToEnd64) {
        uint8_t record[56];
        uint64_t at = MGLong(t + end - 12);
        if (at > Farthest || at + 76 > listEnd || !ReadAt(file, record, sizeof record, from + (off_t)at) || MGShort(record) != End64 || MGShort(record + 16) || MGShort(record + 20)) return nil;
        count = MGLong(record + 32);
        size = MGLong(record + 40);
        start = MGLong(record + 48);
        listEnd = at;
    }
    // Otherwise something lies before the beginning, or a signature behind the list.
    if (size > LongestList || start > Farthest || start + size != listEnd || count > size / LineSize) return nil;
    MGZip *z = [self new];
    z->_file = file;
    z->_from = from;
    z->_end = start;
    z->_comment = [tail subdataWithRange:NSMakeRange((NSUInteger)end + EndSize, tail.length - (NSUInteger)end - EndSize)];
    z->_list = [NSMutableData dataWithLength:size];
    z->_parts = [NSMutableData dataWithLength:count * sizeof(MGZipPart)];
    if (!z->_list || !z->_parts || !ReadAt(file, z->_list.mutableBytes, size, from + (off_t)start)) return nil;
    const uint8_t *list = z->_list.bytes;
    MGZipPart *parts = z->_parts.mutableBytes;
    NSUInteger at = 0;
    for (NSUInteger i = 0; i < count; i++) {
        NSUInteger n = Line(list + at, size - at, parts + i);
        if (!n) return nil;
        parts[i].line = (uint32_t)at;
        at += n;
    }
    if (at != size) return nil;
    // Those of one place would stay in the order of the list, as in the program that reads; but two of one place are not ordinary anyway.
    qsort_b(parts, count, sizeof *parts, ^int(const void *a, const void *b) { uint64_t x = ((const MGZipPart *)a)->start, y = ((const MGZipPart *)b)->start; return x < y ? -1 : x > y; });
    if ((count ? parts[0].start : start) != 0) return nil;
    for (NSUInteger i = 0; i < count; i++) if (parts[i].start + LocalSize + parts[i].packed > (i + 1 < count ? parts[i + 1].start : start)) return nil;
    return z;
}

- (BOOL)isSigned {
    uint8_t mark[16];
    if (_end >= sizeof mark && ReadAt(_file, mark, sizeof mark, _from + (off_t)_end - 16) && !memcmp(mark, "APK Sig Block 42", 16)) return YES;
    const MGZipPart *p = self.parts;
    for (NSUInteger i = 0, n = self.count; i < n; i++) {
        const char *name = (const char *)[self line:i] + LineSize;
        NSUInteger size = p[i].name;
        BOOL (^begins)(const char *) = ^BOOL(const char *with) { size_t l = strlen(with); return size >= l && !strncasecmp(name, with, l); };
        BOOL (^ends)(const char *) = ^BOOL(const char *with) { size_t l = strlen(with); return size >= l && !strncasecmp(name + size - l, with, l); };
        if (begins("_xmlsignatures/") || (size == 34 && begins("META-INF/documentsignatures.xml")) || (size == 23 && begins("META-INF/signatures.xml"))) return YES;
        if (begins("META-INF/") && (ends(".RSA") || ends(".DSA") || ends(".EC") || ends(".SF") || ends("signatures.xml"))) return YES;
        if ((begins("Payload/") && ends("_CodeSignature/CodeResources")) || (size == 17 && begins("AppxSignature.p7x")) || (size == 14 && begins(".signature.p7s")) || begins("package/services/digital-signature/")) return YES;
    }
    return NO;
}

/// How many bytes belong to a part, with its header and what follows it; 0 when it is damaged. `front` gets its header.
- (uint64_t)whole:(NSUInteger)i front:(uint8_t *)front {
    const MGZipPart *p = self.parts + i;
    uint64_t next = i + 1 < self.count ? p[1].start : _end;
    if (!ReadAt(_file, front, LocalSize, _from + (off_t)p->start) || MGShort(front) != Local) return 0;
    uint64_t end = p->start + LocalSize + Two(front + 26) + Two(front + 28) + p->packed;
    if (end > next) return 0;
    uint64_t gap = next - end, behind = 0;
    // Sizes and sums stand behind the contents when the archive was made on the way.
    if (Two(front + 6) & Behind) {
        if (gap == 0 || gap == 12 || gap == 16 || gap == 20 || gap == 24) behind = gap;
        else {
            uint8_t sign[4];
            if (!ReadAt(_file, sign, 4, _from + (off_t)end)) return 0;
            behind = (MGShort(sign) == Descriptor ? 4 : 0) + (MAX(p->size, p->packed) >= UINT32_MAX ? 20 : 12);
        }
    }
    return end + MIN(behind, gap) - p->start;
}
@end

@implementation MGZipWriter {
    int _file, _old;          // `_old` is what the beginning is shared with, or -1
    uint64_t _at;
    uint64_t _shared;         // so far the file is right already
    NSMutableData *_list;
    BOOL (^_moved)(uint64_t);
    // Neighbours are copied together.
    MGZip *_from;
    uint64_t _runStart, _runEnd;
    NSMutableData *_buffer;
}

+ (instancetype)to:(int)file copyOf:(int)old moved:(BOOL (^)(uint64_t))moved {
    struct stat st;
    MGZipWriter *w = [self new];
    w->_file = file;
    w->_old = old;
    w->_shared = old >= 0 && !fstat(file, &st) ? (uint64_t)st.st_size : 0;
    w->_moved = moved;
    w->_list = [NSMutableData data];
    return w;
}

- (void)failed:(int)code { _error = _error ?: code == ECANCELED ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil] : code ? MGPosixError(code, nil) : MGError(L(@"The archive is damaged.")); }

- (void)put:(const void *)bytes size:(size_t)size {
    if (_error) return;
    for (const uint8_t *p = bytes; size;) {
        ssize_t n = pwrite(_file, p, size, (off_t)_at);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { [self failed:errno ?: EIO]; return; }
        p += n; size -= (size_t)n; _at += (uint64_t)n;
    }
}

- (void)flush {
    enum { Step = 4 << 20 };
    uint64_t start = _runStart, end = _runEnd;
    MGZip *from = _from;
    _from = nil;
    _runStart = _runEnd = 0;
    if (_error || start == end) return;
    // What stands at the same place of the same file is here already.
    if (from->_file == _old && !from->_from && start == _at && end <= _shared) { _at = end; return; }
    _shared = 0;
    if (!_buffer) _buffer = [NSMutableData dataWithLength:Step];
    while (start < end && !_error) {
        size_t n = (size_t)MIN(end - start, Step);
        if (!ReadAt(from->_file, _buffer.mutableBytes, n, from->_from + (off_t)start)) { [self failed:errno]; return; }
        [self put:_buffer.bytes size:n];
        start += n;
        _copied += n;
        if (_moved && !_moved(n)) [self failed:ECANCELED];
    }
}

- (void)take:(NSUInteger)i of:(MGZip *)zip as:(NSString *)name {
    if (_error) return;
    uint8_t front[LocalSize];
    const MGZipPart *p = zip.parts + i;
    uint64_t whole = [zip whole:i front:front], start;
    if (!whole) { [self failed:0]; return; }
    const uint8_t *line = [zip line:i], *extra = line + LineSize + p->name;
    NSData *own = nil;
    if (name) {
        [self flush];
        own = [name dataUsingEncoding:NSUTF8StringEncoding];
        NSUInteger oldName = Two(front + 26), oldExtra = Two(front + 28);
        NSMutableData *old = [NSMutableData dataWithLength:oldExtra];
        if (!ReadAt(zip->_file, old.mutableBytes, oldExtra, zip->_from + (off_t)p->start + LocalSize + (off_t)oldName)) { [self failed:0]; return; }
        NSData *left = Without(old.bytes, oldExtra, OtherName, OtherName);
        // The new name is Unicode, whatever the old one was.
        if (own.length != name.length) PutTwo(front + 6, Two(front + 6) | IsUnicode);
        PutTwo(front + 26, own.length);
        PutTwo(front + 28, left.length);
        start = _at;
        NSMutableData *all = [NSMutableData dataWithBytes:front length:LocalSize];
        [all appendData:own];
        [all appendData:left];
        _shared = 0;
        [self put:all.bytes size:all.length];
        _from = zip;
        _runStart = p->start + LocalSize + oldName + oldExtra;
        _runEnd = p->start + whole;
    } else {
        if (_from != zip || _runEnd != p->start) { [self flush]; _from = zip; _runStart = _runEnd = p->start; }
        start = _at + (_runEnd - _runStart);
        _runEnd += whole;
    }
    [self line:line of:p name:own extra:Without(extra, p->extra, Large, name ? OtherName : Large) comment:extra + p->extra at:start];
}

/// Its line in the list. `name` is nil when it stays.
- (void)line:(const uint8_t *)old of:(const MGZipPart *)p name:(NSData *)name extra:(NSData *)extra comment:(const uint8_t *)comment at:(uint64_t)start {
    uint8_t head[LineSize], large[28];
    memcpy(head, old, LineSize);
    NSUInteger size = 4, length = name ? name.length : p->name;
    const uint64_t numbers[] = { p->size, p->packed, start };
    const int places[] = { 24, 20, 42 };
    for (int i = 0; i < 3; i++) {
        PutFour(head + places[i], numbers[i]);
        if (numbers[i] >= UINT32_MAX) { MGPutLong(large + size, numbers[i]); size += 8; }
    }
    if (size > 4) { PutTwo(large, Large); PutTwo(large + 2, size - 4); PutTwo(head + 6, MAX(Two(head + 6), 45)); } else size = 0;
    if (name) for (NSUInteger i = 0; i < name.length; i++) if (((const uint8_t *)name.bytes)[i] > 127) { PutTwo(head + 8, Two(head + 8) | IsUnicode); break; }
    PutTwo(head + 28, length);
    PutTwo(head + 30, size + extra.length);
    [_list appendBytes:head length:LineSize];
    if (name) [_list appendData:name]; else [_list appendBytes:old + LineSize length:length];
    [_list appendBytes:large length:size];
    [_list appendData:extra];
    [_list appendBytes:comment length:p->comment];
    _count++;
}

/// A folder has no contents, so it is made here.
- (void)folder:(NSString *)name {
    [self flush];
    NSData *own = [name dataUsingEncoding:NSUTF8StringEncoding];
    uint8_t line[LineSize] = { 0 }, front[LocalSize] = { 0 };
    // Date and time as MS-DOS kept them: from 1980, in local time, every other second.
    time_t now = time(NULL);
    struct tm t;
    localtime_r(&now, &t);
    MGPutShort(line, Central);
    PutTwo(line + 4, 3 << 8 | 20);   // made on Unix, which gives the rights
    PutTwo(line + 6, 20);
    PutTwo(line + 8, own.length == name.length ? 0 : IsUnicode);
    PutTwo(line + 12, (uint64_t)(t.tm_hour << 11 | t.tm_min << 5 | t.tm_sec / 2));
    PutTwo(line + 14, (uint64_t)(MAX(t.tm_year - 80, 0) << 9 | (t.tm_mon + 1) << 5 | t.tm_mday));
    MGPutShort(line + 38, (uint32_t)(S_IFDIR | 0755) << 16 | 0x10);
    MGPutShort(front, Local);
    memcpy(front + 4, line + 6, 22);
    PutTwo(front + 26, own.length);
    uint64_t start = _at;
    _shared = 0;
    [self put:front size:sizeof front];
    [self put:own.bytes size:own.length];
    [self line:line of:&(MGZipPart){ 0 } name:own extra:nil comment:line at:start];
}

- (uint64_t)here {
    [self flush];
    _shared = 0;
    if (!_error && (ftruncate(_file, (off_t)_at) || lseek(_file, (off_t)_at, SEEK_SET) < 0)) [self failed:errno];
    return _at;
}

- (void)join:(BOOL (^)(NSString *))leave {
    if (_error) return;
    MGZip *new = [MGZip of:_file from:(off_t)_at];
    if (!new) { [self failed:0]; return; }
    const MGZipPart *p = new.parts;
    uint64_t base = _at;
    for (NSUInteger i = 0; i < new.count; i++) {
        const uint8_t *line = [new line:i], *extra = line + LineSize + p[i].name;
        // A folder that is here already costs a few bytes that nobody sees.
        if (p[i].name && line[LineSize + p[i].name - 1] == '/' && leave([[NSString alloc] initWithBytes:line + LineSize length:p[i].name - 1u encoding:NSUTF8StringEncoding] ?: @"")) continue;
        [self line:line of:p + i name:nil extra:Without(extra, p[i].extra, Large, Large) comment:extra + p[i].extra at:base + p[i].start];
    }
    _at = base + new.end;
}

- (BOOL)finish:(NSData *)comment {
    [self flush];
    uint64_t start = _at, size = _list.length;
    [self put:_list.bytes size:size];
    if (_count >= UINT16_MAX || start >= UINT32_MAX || size >= UINT32_MAX) {
        uint8_t record[76] = { 0 };
        MGPutShort(record, End64);
        MGPutLong(record + 4, 44);
        PutTwo(record + 12, 3 << 8 | 45);
        PutTwo(record + 14, 45);
        MGPutLong(record + 24, _count);
        MGPutLong(record + 32, _count);
        MGPutLong(record + 40, size);
        MGPutLong(record + 48, start);
        MGPutShort(record + 56, WayToEnd64);
        MGPutLong(record + 64, start + size);
        MGPutShort(record + 72, 1);
        [self put:record size:sizeof record];
    }
    uint8_t end[EndSize] = { 0 };
    MGPutShort(end, End);
    PutTwo(end + 8, MIN(_count, UINT16_MAX));
    PutTwo(end + 10, MIN(_count, UINT16_MAX));
    PutFour(end + 12, size);
    PutFour(end + 16, start);
    PutTwo(end + 20, comment.length);
    [self put:end size:sizeof end];
    [self put:comment.bytes size:comment.length];
    if (!_error && ftruncate(_file, (off_t)_at)) [self failed:errno];
    return !_error;
}
@end
