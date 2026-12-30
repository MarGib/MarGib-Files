#import "MGScp.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import <poll.h>
#import <sys/socket.h>
#import <sys/stat.h>

enum { Block = 1 << 16, First = 4, Largest = 256 };   // pieces of a file, in blocks

#define FAIL(e) do { NSError *_e = (e); if (error) *error = _e; return NO; } while (0)
#define NOTHING(e) do { NSError *_e = (e); if (error) *error = _e; return nil; } while (0)

static NSData *Trimmed(NSData *d) { return d.length && ((const char *)d.bytes)[d.length - 1] == '\n' ? [d subdataWithRange:NSMakeRange(0, d.length - 1)] : d; }

@implementation MGScp {
    MGSsh *_ssh;
    int _file;
    NSRecursiveLock *_turn;       // one command after the other
    NSString *_word;
    NSData *_mark;                // stands before every answer: greetings of the server and the content of files cannot be taken for one
    NSMutableData *_came;         // read, but not used yet
    _Atomic(BOOL) _over;
    BOOL _exact, _escapes, _heads;
    NSString *_list;              // how ls is called here
    NSUInteger _blocks;           // as many as take about a quarter of a second
    BOOL (^_stop)(void);          // only while connecting
}

#pragma mark Connection

+ (instancetype)over:(MGSsh *)ssh cancelled:(BOOL (^)(void))cancelled {
    MGScp *s = [self new];
    s->_ssh = ssh;
    s->_file = ssh.file;
    s->_turn = [NSRecursiveLock new];
    s->_came = [NSMutableData data];
    s->_blocks = First;
    NSString *mark = [NSString stringWithFormat:@"mg-%08x%08x%08x%08x", arc4random(), arc4random(), arc4random(), arc4random()];
    s->_word = mark;
    s->_mark = [[@"\n" stringByAppendingString:mark] dataUsingEncoding:NSUTF8StringEncoding];
    [s shareNamesWith:[NSMutableDictionary dictionary]];
    s->_stop = cancelled;
    NSData *all;
    BOOL good = [s say:[NSString stringWithFormat:@"M='%@'; unset CDPATH ENV; LC_ALL=C; export LC_ALL; PATH=\"$PATH:/usr/local/bin:/usr/bin:/bin\"; export PATH\n", mark]] && ![s run:Script(@"printf abc | head -c 2") out:&all said:nil];
    s->_heads = all.length == 2 && !memcmp(all.bytes, "ab", 2);
    // The first form that tells the seconds. Behind LC_ALL=C some servers write "?" in the place of letters.
    for (NSString *form in good ? @[@"ls -lanb --time-style=+%s", @"LC_ALL=en_US.UTF-8 ls -lan --full-time", @"ls -lanT", @"LC_ALL=en_US.UTF-8 ls -lane", @"ls -lan"] : @[]) {
        MGSftpFacts f;
        s->_list = [@"TZ=UTC0 " stringByAppendingString:form];
        s->_escapes = [form containsString:@"nb "];
        if (![s run:Script(@"%@ -d /", s->_list) out:&all said:nil] && [self read:Trimmed(all) facts:&f name:nil now:time(NULL) seconds:&s->_exact] && MGSftpIsFolder(f) && s->_exact) break;
    }
    MGSftpFacts root;
    good = good && [s facts:&root of:@"/" follow:NO error:nil];
    s->_stop = nil;
    if (good) return s;
    [s close];
    return nil;
}

- (BOOL)stands { return !_over; }
- (NSUInteger)most { return Block; }
- (BOOL)exact { return _exact; }
- (BOOL)replaces { return YES; }
- (BOOL)copies { return YES; }
- (void)close { _over = YES; [_ssh close]; }

#pragma mark Commands

/// Bytes, because names are not always text.
static NSData *Script(NSString *format, ...) {
    va_list list;
    va_start(list, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:list];
    va_end(list);
    return [s dataUsingEncoding:NSUTF8StringEncoding];
}

static NSData *Joined(NSArray *parts) {
    NSMutableData *d = [NSMutableData data];
    for (id p in parts) [d appendData:[p isKindOfClass:NSString.class] ? [p dataUsingEncoding:NSUTF8StringEncoding] : p];
    return d;
}

/// In single quotes nothing has a meaning but the quote itself. Paths begin with a slash, so none can be taken for an option.
- (NSData *)quote:(NSString *)path {
    NSData *bytes = [self bytesOf:[path hasPrefix:@"/"] ? path : [@"./" stringByAppendingString:path]];
    NSMutableData *d = [NSMutableData dataWithBytes:"'" length:1];
    const char *b = bytes.bytes;
    for (NSUInteger i = 0; i < bytes.length; i++) if (b[i] == '\'') [d appendBytes:"'\\''" length:4]; else [d appendBytes:b + i length:1];
    [d appendBytes:"'" length:1];
    return d;
}

- (BOOL)send:(const void *)bytes length:(size_t)length {
    for (ssize_t n; length && !_over; bytes = (const char *)bytes + n, length -= (size_t)n) if ((n = write(_file, bytes, length)) <= 0) { if (n < 0 && errno == EINTR) { n = 0; continue; } _over = YES; }
    return !_over;
}
- (BOOL)say:(NSString *)text { NSData *d = [text dataUsingEncoding:NSUTF8StringEncoding]; return [self send:d.bytes length:d.length]; }

/// Reads more. NO at the end of the connection.
- (BOOL)more {
    struct pollfd p = { _file, POLLIN, 0 };
    while (_stop && !poll(&p, 1, 50)) if (_stop()) { _over = YES; return NO; }
    static const NSUInteger room = 1 << 18;
    NSUInteger had = _came.length;
    _came.length = had + room;
    ssize_t n;
    while ((n = read(_file, (char *)_came.mutableBytes + had, room)) < 0 && errno == EINTR);
    _came.length = had + (n > 0 ? (NSUInteger)n : 0);
    if (n <= 0) _over = YES;
    return n > 0;
}

/// Everything until the mark goes into `sink` as it comes. NO when the connection has ended before it.
- (BOOL)untilMark:(void (^)(const void *bytes, size_t length))sink {
    for (NSUInteger looked = 0;;) {
        NSRange at = _came.length > looked ? [_came rangeOfData:_mark options:0 range:NSMakeRange(looked, _came.length - looked)] : NSMakeRange(NSNotFound, 0);
        NSUInteger sure = at.length ? at.location : _came.length >= _mark.length ? _came.length - _mark.length + 1 : 0;   // the rest may be the beginning of the mark
        if (sure) sink(_came.bytes, sure);
        [_came replaceBytesInRange:NSMakeRange(0, at.length ? NSMaxRange(at) : sure) withBytes:NULL length:0];
        if (at.length) return YES;
        looked = 0;
        if (![self more]) return NO;
    }
}

enum { NoAnswer = -1 };

/// Runs a command. What it prints goes into `sink`. Returns how it ended, and in `said` what it had to say about that.
- (NSInteger)run:(NSData *)script sink:(void (^)(const void *bytes, size_t length))sink said:(NSString **)said {
    [_turn lock];
    NSData *line = Joined(@[@"{ e=$( { ", script, @"; } 2>&1 1>&3 3>&- </dev/null ); c=$?; } 3>&1; printf '\\n%s %s\\n%s\\n%s' \"$M\" \"$c\" \"$e\" \"$M\"\n"]);
    NSInteger code = !_over && [self send:line.bytes length:line.length] && [self untilMark:sink] ? [self ending:said] : NoAnswer;
    [_turn unlock];
    return code;
}

/// Between two marks: the code in the first line, then the errors.
- (NSInteger)ending:(NSString **)said {
    NSMutableData *all = [NSMutableData data];
    if (![self untilMark:^(const void *b, size_t n) { [all appendBytes:b length:n]; }]) return NoAnswer;
    NSString *text = [[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:all encoding:NSISOLatin1StringEncoding];
    NSRange end = [text rangeOfString:@"\n"];
    if (said) *said = end.length ? [text substringFromIndex:NSMaxRange(end)] : @"";
    return text.integerValue;
}

- (NSInteger)run:(NSData *)script out:(NSData **)out said:(NSString **)said {
    NSMutableData *all = [NSMutableData data];
    NSInteger code = [self run:script sink:^(const void *b, size_t n) { [all appendBytes:b length:n]; } said:said];
    if (out) *out = all;
    return code;
}

- (NSError *)why:(NSInteger)code said:(NSString *)said path:(NSString *)path {
    if (code == NoAnswer) return MGSftpProblem(MGSftpLost, path, nil);
    NSString *(^last)(void) = ^NSString *{
        for (NSString *l in [said componentsSeparatedByString:@"\n"].reverseObjectEnumerator) if (l.length && ![l containsString:self->_word]) return [l componentsSeparatedByString:@": "].lastObject;
        return nil;
    };
    for (NSArray *k in @[@[@"No such file", @(MGSftpMissing)], @[@"nonexistent", @(MGSftpMissing)], @[@"File exists", @(MGSftpExists)], @[@"existing file", @(MGSftpExists)], @[@"not empty", @(MGSftpNotEmpty)],
                         @[@"Permission denied", @(MGSftpRefused)], @[@"not permitted", @(MGSftpRefused)]])
        if ([said rangeOfString:k[0] options:NSCaseInsensitiveSearch].length) return MGSftpProblem([k[1] integerValue], path, nil);
    return MGSftpProblem(MGSftpFailure, path, last());
}

/// A command that only succeeds or not.
- (BOOL)do:(NSArray *)parts path:(NSString *)path error:(NSError **)error {
    NSString *said;
    NSInteger code = [self run:Joined(parts) sink:^(const void *b, size_t n) {} said:&said];
    if (code) FAIL([self why:code said:said path:path]);
    return YES;
}

#pragma mark Looking

/// The date in the middle of a line, in UTC. `name` is where the text behind it begins; 0 when this is no date.
static time_t DateIn(const char *s, time_t now, const char **name, BOOL *seconds) {
    struct tm t = {0};
    int n = 0;
    long long epoch;
    char month[4] = "", day[4] = "", zone[6] = "";
    static const char *const months = "JanFebMarAprMayJunJulAugSepOctNovDec";
    *seconds = YES;
    *name = NULL;
    const char *digits = s;
    digits += *digits == '-';
    while (isdigit(*digits)) digits++;
    if (digits > s && isdigit(digits[-1]) && *digits == ' ' && sscanf(s, "%lld%n", &epoch, &n) == 1) { *name = s + n; return (time_t)epoch; }
    if (sscanf(s, "%4d-%2d-%2d %2d:%2d:%2d%n", &t.tm_year, &t.tm_mon, &t.tm_mday, &t.tm_hour, &t.tm_min, &t.tm_sec, &n) == 6) {
        s += n;
        if (*s == '.') while (isdigit(*++s));
        t.tm_year -= 1900;
        t.tm_mon--;
        long off = 0;
        if (sscanf(s, " %5[-+0-9]%n", zone, &n) == 1 && strlen(zone) == 5 && strchr("+-", *zone)) { long z = strtol(zone + 1, NULL, 10); off = (z / 100 * 60 + z % 100) * (*zone == '-' ? -60 : 60); s += n; }
        *name = s;
        return timegm(&t) - off;
    }
    if (sscanf(s, "%3[A-Za-z] %3[A-Za-z] %n", day, month, &n) == 2 && strlen(day) == 3 && strlen(month) == 3) s += 4;   // the day of the week
    if (sscanf(s, "%3[A-Za-z] %2d %n", month, &t.tm_mday, &n) != 2 || strlen(month) != 3) return 0;
    const char *m = strstr(months, month);
    if (!m || (m - months) % 3) return 0;
    t.tm_mon = (int)(m - months) / 3;
    s += n;
    if (sscanf(s, "%2d:%2d:%2d %4d%n", &t.tm_hour, &t.tm_min, &t.tm_sec, &t.tm_year, &n) == 4) { t.tm_year -= 1900; *name = s + n; return timegm(&t); }
    *seconds = NO;
    t.tm_hour = t.tm_min = t.tm_sec = 0;
    if (sscanf(s, "%2d:%2d%n", &t.tm_hour, &t.tm_min, &n) == 2) {
        struct tm today;
        gmtime_r(&now, &today);
        t.tm_year = today.tm_year;
        time_t at = timegm(&t);
        if (at > now + 86400) { t.tm_year--; at = timegm(&t); }   // without a year it is one of the last months
        *name = s + n;
        return at;
    }
    t.tm_hour = 0;   // "20" of the year may stand there
    if (sscanf(s, "%4d%n", &t.tm_year, &n) != 1) return 0;
    t.tm_year -= 1900;
    *name = s + n;
    return timegm(&t);
}

+ (BOOL)read:(NSData *)line facts:(MGSftpFacts *)facts name:(NSData **)name now:(time_t)now seconds:(BOOL *)seconds {
    NSMutableData *whole = [line mutableCopy];
    [whole appendBytes:"" length:1];
    const char *s = whole.bytes, *end = s + line.length;
    if (line.length < 20 || memchr(s, 0, line.length)) return NO;
    static const char *const kinds = "-dlbcps";
    static const mode_t types[] = { S_IFREG, S_IFDIR, S_IFLNK, S_IFBLK, S_IFCHR, S_IFIFO, S_IFSOCK };
    const char *kind = strchr(kinds, *s);
    if (!kind || !*kind) return NO;
    MGSftpFacts f = { .mode = types[kind - kinds], .hasMode = YES, .hasSize = YES, .hasTime = YES };
    for (int i = 0; i < 9; i++) {
        char c = s[1 + i];
        if (!strchr("rwxsStTlL-", c)) return NO;
        if (c != '-' && !strchr("STlL", c)) f.mode |= 0400u >> i;
        if (i % 3 == 2 && strchr("sStT", c)) f.mode |= i == 2 ? S_ISUID : i == 5 ? S_ISGID : S_ISVTX;
    }
    s += 10;
    while (*s && *s != ' ') s++;   // the sign of more rights
    int n = 0;
    long long links, major;
    if (sscanf(s, "%lld %*s %*s %n", &links, &n) != 1 || !n) return NO;
    s += n;
    if ((f.mode & S_IFMT) == S_IFBLK || (f.mode & S_IFMT) == S_IFCHR) { n = 0; if (sscanf(s, "%lld, %n", &major, &n) == 1 && n) s += n; }
    n = 0;
    if (sscanf(s, "%lld %n", &f.size, &n) != 1 || !n || f.size < 0) return NO;
    BOOL exact;
    const char *after;
    f.modified = DateIn(s + n, now, &after, &exact);
    if (!after || *after != ' ' || after >= end) return NO;
    *facts = f;
    if (name) *name = [NSData dataWithBytes:after + 1 length:(NSUInteger)(end - after - 1)];
    if (seconds) *seconds = exact;
    return YES;
}

/// The bytes of a name that ls -b has written.
static NSData *Unescaped(NSData *d) {
    if (!memchr(d.bytes, '\\', d.length)) return d;
    static const char *const letters = "abfnrtv";
    NSMutableData *out = [NSMutableData data];
    const char *b = d.bytes;
    for (NSUInteger i = 0; i < d.length; i++) {
        char c = b[i];
        if (c == '\\' && i + 1 < d.length) {
            c = b[++i];
            if (c >= '0' && c <= '3' && i + 2 < d.length) { c = (char)((c - '0') << 6 | (b[i + 1] - '0') << 3 | (b[i + 2] - '0')); i += 2; }
            else { const char *k = strchr(letters, c); if (k) c = "\a\b\f\n\r\t\v"[k - letters]; }
        }
        [out appendBytes:&c length:1];
    }
    return out;
}

/// In a line about a link the name ends before the arrow.
- (NSData *)named:(NSData *)name link:(BOOL)link {
    if (link) {
        NSRange arrow = [name rangeOfData:[NSData dataWithBytes:" -> " length:4] options:0 range:NSMakeRange(0, name.length)];
        if (arrow.length) name = [name subdataWithRange:NSMakeRange(0, arrow.location)];
    }
    return _escapes ? Unescaped(name) : name;
}

- (BOOL)facts:(MGSftpFacts *)facts of:(NSString *)path follow:(BOOL)follow error:(NSError **)error {
    NSData *out;
    NSString *said;
    NSInteger code = [self run:Joined(@[_list, follow ? @" -dL " : @" -d ", [self quote:path]]) out:&out said:&said];
    if (code) FAIL([self why:code said:said path:path]);
    // A name with a line end may take several lines; everything that counts is in the first.
    NSRange end = [out rangeOfData:[NSData dataWithBytes:"\n" length:1] options:0 range:NSMakeRange(0, out.length)];
    if (![MGScp read:end.length ? [out subdataWithRange:NSMakeRange(0, end.location)] : out facts:facts name:nil now:time(NULL) seconds:NULL]) FAIL(MGSftpProblem(MGSftpFailure, path, nil));
    // Without -L there is no target: some servers then show the link itself.
    if (follow && MGSftpIsLink(*facts)) FAIL(MGSftpProblem(MGSftpMissing, path, nil));
    return YES;
}

- (NSString *)realPath:(NSString *)path error:(NSError **)error {
    NSData *out;
    NSString *said;
    NSInteger code = [self run:[path isEqualToString:@"."] || !path.length ? Script(@"pwd -P") : Joined(@[@"cd ", [self quote:path], @" && pwd -P"]) out:&out said:&said];
    if (code) NOTHING([self why:code said:said path:path]);
    return [[NSString alloc] initWithData:Trimmed(out) encoding:NSUTF8StringEncoding] ?: @"/";
}

- (BOOL)list:(NSString *)path part:(void (^)(NSArray<MGItem *> *))part cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    // The slash enters a link to a folder.
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    NSMutableDictionary<NSData *, NSNumber *> *links = [NSMutableDictionary dictionary];
    NSMutableData *rest = [NSMutableData data];
    __block BOOL any = NO, odd = NO;
    time_t now = time(NULL);
    NSString *said;
    NSData *place = [self quote:[path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"]];
    NSInteger code = [self run:Joined(@[_list, @" ", place]) sink:^(const void *bytes, size_t length) {
        [rest appendBytes:bytes length:length];
        const char *b = rest.bytes, *end = b + rest.length, *stop;
        if (cancelled && cancelled()) b = end;
        for (; (stop = memchr(b, '\n', (size_t)(end - b))); b = stop + 1) @autoreleasepool {
            MGSftpFacts f;
            NSData *name;
            if (![MGScp read:[NSData dataWithBytes:b length:(NSUInteger)(stop - b)] facts:&f name:&name now:now seconds:NULL]) {
                // A name with a line end in it: half of a name could be the name of another file.
                if (any && !odd) [items removeLastObject];
                odd = any;
                continue;
            }
            any = YES;
            odd = NO;
            name = [self named:name link:MGSftpIsLink(f)];
            NSString *shown = [self nameOf:name in:path];
            // "." and "..", which are always first, are not shown but keep their place for the rule above.
            [items addObject:shown ? [self itemNamed:shown in:path facts:f] : (MGItem *)NSNull.null];
            if (shown && MGSftpIsLink(f)) links[name] = @(items.count - 1);
        }
        [rest replaceBytesInRange:NSMakeRange(0, (NSUInteger)(b - (const char *)rest.bytes)) withBytes:NULL length:0];
    } said:&said];
    if (cancelled && cancelled()) FAIL(MGSftpProblem(MGSftpCancelled, path, nil));
    if (code == NoAnswer || (code && !any)) FAIL([self why:code said:said path:path]);
    // Where the links lead
    NSArray<NSNumber *> *places = [links.allValues sortedArrayUsingSelector:@selector(compare:)];
    for (NSUInteger from = 0; from < places.count; from += 50) {
        NSMutableArray *words = [NSMutableArray array];
        NSArray<NSNumber *> *some = [places subarrayWithRange:NSMakeRange(from, MIN(50u, places.count - from))];
        // One command for each, so that every answer has its place.
        for (NSNumber *i in some) if (items[i.unsignedIntegerValue] != (id)NSNull.null) [words addObjectsFromArray:@[_list, @" -dL ", [self quote:items[i.unsignedIntegerValue].path], [NSString stringWithFormat:@" 2>/dev/null; echo \"=$M %@\"; ", i]]];
        NSData *out;
        if ([self run:Joined([words arrayByAddingObject:@":"]) out:&out said:&said] == NoAnswer) FAIL(MGSftpProblem(MGSftpLost, path, nil));
        const char *b = out.bytes, *end = b + out.length, *stop, *sign = [NSString stringWithFormat:@"=%@ ", _word].UTF8String;
        size_t size = strlen(sign);
        MGSftpFacts f;
        BOOL known = NO;
        for (; b < end && (stop = memchr(b, '\n', (size_t)(end - b))); b = stop + 1) {
            if ((size_t)(stop - b) <= size || memcmp(b, sign, size)) { if (!known) known = [MGScp read:[NSData dataWithBytes:b length:(NSUInteger)(stop - b)] facts:&f name:nil now:now seconds:NULL]; continue; }
            NSUInteger i = strtoul(b + size, NULL, 10);
            if (i >= items.count || items[i] == (id)NSNull.null) continue;
            if (!known || MGSftpIsLink(f)) items[i]->broken = YES;
            else { items[i] = [self itemNamed:items[i]->name in:path facts:f]; items[i]->attributes |= MGAttrLink; }
            known = NO;
        }
        if (cancelled && cancelled()) FAIL(MGSftpProblem(MGSftpCancelled, path, nil));
    }
    [items removeObjectIdenticalTo:(MGItem *)NSNull.null];
    if (items.count) part(items);
    return YES;
}

- (int64_t)freeAt:(NSString *)path {
    NSData *out;
    if ([self run:Joined(@[@"df -Pk ", [self quote:path]]) out:&out said:nil]) return -1;
    NSString *text = [[NSString alloc] initWithData:out encoding:NSISOLatin1StringEncoding];
    NSRegularExpression *e = [NSRegularExpression regularExpressionWithPattern:@"\\s(\\d+)\\s+\\d+%\\s+/" options:0 error:nil];
    NSTextCheckingResult *m = [e firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return m ? [text substringWithRange:[m rangeAtIndex:1]].longLongValue * 1024 : -1;
}

#pragma mark Changing

- (BOOL)makeFolder:(NSString *)path error:(NSError **)error { return [self do:@[@"mkdir ", [self quote:path]] path:path error:error]; }
/// With "set -C" the shell never opens a file that is there.
- (BOOL)makeFile:(NSString *)path error:(NSError **)error { return [self do:@[@"set -C; : > ", [self quote:path]] path:path error:error]; }

- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error {
    NSData *a = [self quote:from], *b = [self quote:to];
    if ([from caseInsensitiveCompare:to] == NSOrderedSame && ![from isEqualToString:to]) {
        // Only other letters, on a server that does not tell them apart: both names lead to the same file, and the folder shows one.
        __block int both = 0;
        [self list:to.stringByDeletingLastPathComponent part:^(NSArray<MGItem *> *items) {
            for (MGItem *it in items) both += [it->name isEqualToString:from.lastPathComponent] || [it->name isEqualToString:to.lastPathComponent];
        } cancelled:nil error:nil];
        if (both == 1) return [self do:@[@"mv -f ", a, @" ", b] path:from error:error];
    }
    // mv would replace what is there, or put the file into a folder of this name. A second name for a file is refused when it is taken, also
    // when somebody else takes it at this moment. Folders and links, and disks without second names, have only the look before.
    return [self do:@[@"if [ -e ", b, @" ] || [ -L ", b, @" ]; then echo 'File exists' >&2; false; elif [ -f ", a, @" ] && [ ! -L ", a, @" ] && ln ", a, @" ", b, @" 2>/dev/null; then rm -f ", a,
                      @"; elif [ -e ", b, @" ] || [ -L ", b, @" ]; then echo 'File exists' >&2; false; else mv -f ", a, @" ", b, @"; fi"] path:from error:error];
}

- (BOOL)replace:(NSString *)to by:(NSString *)from error:(NSError **)error {
    NSData *b = [self quote:to];
    return [self do:@[@"if [ -d ", b, @" ]; then echo 'File exists' >&2; false; else mv -f ", [self quote:from], @" ", b, @"; fi"] path:to error:error];
}

- (BOOL)removeFile:(NSString *)path error:(NSError **)error { return [self do:@[@"rm ", [self quote:path]] path:path error:error]; }   // never a folder
- (BOOL)removeFolder:(NSString *)path error:(NSError **)error { return [self do:@[@"rmdir ", [self quote:path]] path:path error:error]; }

- (BOOL)set:(NSString *)path mode:(uint32_t)mode modified:(time_t)modified error:(NSError **)error {
    NSData *p = [self quote:path];
    NSMutableArray *parts = [NSMutableArray array];
    if (modified) {
        struct tm t;
        gmtime_r(&modified, &t);
        [parts addObjectsFromArray:@[[NSString stringWithFormat:@"TZ=UTC0 touch -t %04d%02d%02d%02d%02d.%02d ", t.tm_year + 1900, t.tm_mon + 1, t.tm_mday, t.tm_hour, t.tm_min, t.tm_sec], p]];
    }
    if (mode) [parts addObjectsFromArray:@[parts.count ? @" && " : @"", [NSString stringWithFormat:@"chmod %o ", mode & 07777], p]];
    return !parts.count || [self do:parts path:path error:error];
}

#pragma mark Contents

/// Pieces that take about a quarter of a second, so that others have their turn, a pause holds up nobody, and "Cancel" is quick.
- (void)took:(CFAbsoluteTime)seconds { _blocks = seconds < 0.15 ? MIN(_blocks * 2, (NSUInteger)Largest) : seconds > 0.6 ? MAX(_blocks / 2, 1u) : _blocks; }

static NSError *Changed(NSString *path) {
    return [NSError errorWithDomain:MGSftpDomain code:MGSftpFailure userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:L(@"%@ has changed while it was being copied."), path.lastPathComponent] }];
}

- (BOOL)read:(NSString *)path from:(int64_t)offset into:(int)file moved:(BOOL (^)(int64_t))moved reached:(int64_t *)reached error:(NSError **)error {
    NSData *p = [self quote:path];
    __block int64_t at = offset;
    __block int local = 0;
    MGSftpFacts first, now;
    if (reached) *reached = offset;
    for (BOOL begun = NO;; begun = YES) {
        __block int64_t skip = at % Block;
        int64_t before = at, blocks = (int64_t)_blocks;
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        NSString *said;
        // The facts come with every piece, in place of the errors.
        NSInteger code = [self run:Joined(@[@"dd bs=65536 skip=", @(at / Block).stringValue, @" count=", @(blocks).stringValue, @" if=", p, @"; c=$?; ", _list, @" -dL ", p, @" >&2; exit $c"]) sink:^(const void *bytes, size_t length) {
            size_t less = (size_t)MIN(skip, (int64_t)length);
            skip -= (int64_t)less;
            for (size_t done = less; done < length && !local;) {
                ssize_t n = pwrite(file, (const char *)bytes + done, length - done, at);
                if (n < 0 && errno == EINTR) continue;
                if (n <= 0) { local = errno ?: EIO; break; }
                done += (size_t)n;
                at += n;
            }
        } said:&said];
        // What came before a break is the beginning of the file, unless it was no whole piece of an answer.
        if (reached) *reached = at;
        if (local) FAIL(MGPosixError(local, path));
        if (code) FAIL([self why:code said:said path:path]);
        BOOL known = NO;
        for (NSString *l in [said componentsSeparatedByString:@"\n"]) if ((known = [MGScp read:[l dataUsingEncoding:NSUTF8StringEncoding] facts:&now name:nil now:time(NULL) seconds:NULL])) break;
        if (!known) FAIL(MGSftpProblem(MGSftpFailure, path, nil));
        if (!begun) first = now;
        if (now.modified != first.modified || now.size != first.size) FAIL(Changed(path));
        [self took:CFAbsoluteTimeGetCurrent() - start];
        if (!moved(at - before)) FAIL(MGSftpProblem(MGSftpCancelled, path, nil));
        if (at < (before / Block + blocks) * Block) break;   // less than asked for: the end
        if (now.size && at >= now.size) break;
    }
    if (now.size && at != now.size) FAIL(Changed(path));
    return YES;
}

- (NSData *)start:(NSString *)path length:(NSUInteger)length error:(NSError **)error {
    NSData *out;
    NSString *said;
    NSInteger code = [self run:Joined(@[[NSString stringWithFormat:@"dd bs=%lu count=1 if=", (unsigned long)length], [self quote:path]]) out:&out said:&said];
    if (code) NOTHING([self why:code said:said path:path]);
    return out;
}

/// Adds a piece of an open file. The server says first that it is ready; what comes then is content. Should it not take all of it, the shell
/// has to end, because it would read the rest as commands: so it goes on only after "head" has said that it had everything.
- (BOOL)piece:(int)file from:(int64_t)offset length:(size_t)length to:(NSString *)path quoted:(NSData *)p error:(NSError **)error {
    NSString *count = @(length).stringValue, *take = _heads ? [@"head -c " stringByAppendingString:count] : [NSString stringWithFormat:@"dd bs=1 count=%@ 2>/dev/null", count];
    NSData *line = Joined(@[@"printf '\\n%s' \"$M\"; e=$( { { ", take, @" && echo \"ok$M\" >&3; } | { cat >> ", p, @" || { echo \"no$M\"; cat > /dev/null; }; }; } 2>&1 3>&1 ); case \"$e\" in *\"ok$M\"*) ;; *) exit 1;; esac; case \"$e\" in *\"no$M\"*) c=1;; *) c=0;; esac; printf '%s\\n%s\\n%s' \"$c\" \"$e\" \"$M\"\n"]);
    NSString *said;
    NSMutableData *bytes = [NSMutableData dataWithLength:MIN(length, (size_t)1 << 18)];
    int local = 0;
    [_turn lock];
    BOOL good = !_over && [self send:line.bytes length:line.length] && [self untilMark:^(const void *b, size_t n) {}];
    for (size_t done = 0; good && done < length;) {
        ssize_t n = local ? 0 : pread(file, bytes.mutableBytes, MIN(bytes.length, length - done), offset + (off_t)done);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) {   // the file has become shorter; the server still waits for the rest
            local = local ?: n ? errno : EIO;
            n = (ssize_t)MIN(bytes.length, length - done);
            memset(bytes.mutableBytes, 0, (size_t)n);
        }
        good = [self send:bytes.bytes length:(size_t)n];
        done += (size_t)n;
    }
    NSInteger code = good ? [self ending:&said] : NoAnswer;
    [_turn unlock];
    if (code) FAIL([self why:code said:said path:path]);
    if (local) FAIL(MGPosixError(local, path));
    return YES;
}

- (BOOL)add:(int)file to:(NSString *)path from:(int64_t)offset moved:(BOOL (^)(int64_t))moved reached:(int64_t *)reached error:(NSError **)error {
    NSData *p = [self quote:path];
    struct stat st;
    if (fstat(file, &st)) FAIL(MGPosixError(errno, path));
    for (int64_t at = offset; at < st.st_size;) {
        size_t length = (size_t)MIN((int64_t)_blocks * Block, st.st_size - at);
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        if (![self piece:file from:at length:length to:path quoted:p error:error]) return NO;
        [self took:CFAbsoluteTimeGetCurrent() - start];
        at += (int64_t)length;
        if (reached) *reached = at;
        if (!moved((int64_t)length)) FAIL(MGSftpProblem(MGSftpCancelled, path, nil));
    }
    return YES;
}

- (BOOL)write:(int)file to:(NSString *)path from:(int64_t)offset moved:(BOOL (^)(int64_t))moved reached:(int64_t *)reached error:(NSError **)error {
    if (reached) *reached = offset;
    NSData *p = [self quote:path];
    // What came after the last piece that was confirmed is cut off.
    if (![self do:offset ? @[@"dd if=/dev/null bs=1 count=0 seek=", @(offset).stringValue, @" of=", p] : @[@"umask 077; set -C; : > ", p] path:path error:error]) return NO;
    return [self add:file to:path from:offset moved:moved reached:reached error:error];
}

- (BOOL)overwrite:(NSString *)path with:(int)file moved:(BOOL (^)(int64_t))moved error:(NSError **)error {
    return [self do:@[@": > ", [self quote:path]] path:path error:error] && [self add:file to:path from:0 moved:moved reached:NULL error:error];
}

- (BOOL)copy:(NSString *)from to:(NSString *)to size:(int64_t)size moved:(BOOL (^)(int64_t))moved error:(NSError **)error {
    NSData *b = [self quote:to];
    if (![self do:@[@"umask 077; set -C; : > ", b, @" && set +C && cat ", [self quote:from], @" > ", b] path:from error:error]) return NO;
    if (!moved(size)) FAIL(MGSftpProblem(MGSftpCancelled, from, nil));
    return YES;
}
@end
