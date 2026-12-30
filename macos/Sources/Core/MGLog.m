#import "MGLog.h"
#import "MGGit.h"
#import "MGLocalization.h"
#import "MGServer.h"
#import "MGSpace.h"
#import <dlfcn.h>
#import <fcntl.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <sys/file.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/sysctl.h>

enum { Largest = 512 << 10, Whole = 20, Period = 600, MostWaiting = 1000, MostFrames = 60, MostText = 500, Days = 30 };

/// How often the same problem came lately.
@interface MGLogCount : NSObject { @public CFAbsoluteTime since; NSUInteger count; NSString *area, *code; }
@end
@implementation MGLogCount
@end

@implementation MGLog
static os_unfair_lock gate = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, MGLogCount *> *counts;   // with the gate
static NSString *lastText;                                      // with the gate
static CFAbsoluteTime lastTime;
static atomic_bool on;
static atomic_int waiting;
// Only on the queue.
static NSMutableArray<NSString *> *held;   // until it is known how the last run ended
static NSCountedSet<NSString *> *doing;
static int running = -1;
static time_t began;
static NSString *place, *found;

static dispatch_queue_t Queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ q = dispatch_queue_create("log", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0)); });
    return q;
}

+ (NSString *)folder { return place ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/MarGib Files"]; }
+ (void)setFolder:(NSString *)folder { place = [folder copy]; }
+ (NSString *)reports { return found ?: [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/DiagnosticReports"]; }
+ (void)setReports:(NSString *)folder { found = [folder copy]; }

static NSString *File(NSString *name) { return [MGLog.folder stringByAppendingPathComponent:name]; }
static NSString *Running(void) { return File([NSString stringWithFormat:@"running-%d", getpid()]); }
static NSString *Crash(int pid) { return File([NSString stringWithFormat:@"crash-%d.txt", pid]); }

static NSString *Stamp(NSDate *date, NSString *format) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = format;
    return [f stringFromDate:date];
}
static NSString *Time(NSDate *date) { return Stamp(date, @"yyyy-MM-dd HH:mm:ss"); }

static NSString *System(const char *name) {
    char text[256] = "";
    size_t size = sizeof text - 1;
    return sysctlbyname(name, text, &size, NULL, 0) ? @"" : @(text);
}

#pragma mark Entries

static NSRegularExpression *Pattern(NSString *pattern) { return [NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil]; }

/// Addresses without a user, a password, or what follows ? and #.
static NSString *Clean(NSString *text) {
    if (![text containsString:@"://"]) return text;
    static NSRegularExpression *address;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ address = Pattern(@"[A-Za-z][A-Za-z0-9+.-]*://([^\\s\"'<>]*)"); });
    NSMutableString *clean = [text mutableCopy];
    for (NSTextCheckingResult *m in [address matchesInString:text options:0 range:NSMakeRange(0, text.length)].reverseObjectEnumerator) {
        NSString *rest = [text substringWithRange:[m rangeAtIndex:1]];
        NSUInteger end = [rest rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]].location;
        if (end != NSNotFound) rest = [rest substringToIndex:end];
        NSUInteger slash = [rest rangeOfString:@"/"].location;
        NSUInteger at = [slash == NSNotFound ? rest : [rest substringToIndex:slash] rangeOfString:@"@" options:NSBackwardsSearch].location;
        [clean replaceCharactersInRange:[m rangeAtIndex:1] withString:at == NSNotFound ? rest : [rest substringFromIndex:at + 1]];
    }
    return clean;
}

static NSString *Quoted(NSString *text) {
    text = Clean(text);
    if (text.length > MostText) text = [[text substringToIndex:[text rangeOfComposedCharacterSequenceAtIndex:MostText].location] stringByAppendingString:@"…"];
    NSMutableString *out = [NSMutableString stringWithString:@"\""];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '\\' || c == '"') [out appendFormat:@"\\%C", c];
        else if (c == '\n') [out appendString:@"\\n"];
        else if (c == '\t') [out appendString:@"\\t"];
        else [out appendFormat:@"%C", (unichar)(c < 32 || c == 127 ? ' ' : c)];
    }
    [out appendString:@"\""];
    return out;
}

static NSString *Plain(NSString *text) {
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        [out appendFormat:@"%c", (c < 128 && isalnum(c)) || (c < 128 && c && strchr("._:+/-", c)) ? (char)c : '_'];
    }
    return out;
}

+ (NSString *)line:(NSString *)time kind:(NSString *)kind area:(NSString *)area fields:(NSArray<NSArray<NSString *> *> *)fields {
    NSMutableString *line = [NSMutableString stringWithFormat:@"%@ %@ %@", time, kind, area];
    for (NSArray<NSString *> *f in fields) [line appendFormat:@" %@=%@", f[0], [@[@"path", @"to", @"server", @"msg"] containsObject:f[0]] ? Quoted(f[1]) : Plain(f[1])];
    return line;
}

+ (NSString *)hidden:(NSString *)text {
    NSRegularExpression *field = Pattern(@" (path|to|server|msg)=\"((?:[^\"\\\\]|\\\\.)*)\""), *ending = Pattern(@"[^/\\\\.](\\.[A-Za-z0-9]{1,5})\\z");
    NSMutableDictionary<NSString *, NSNumber *> *known = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
        if ([line hasPrefix:@"    "]) { [lines addObject:line]; continue; }
        NSMutableString *out = [NSMutableString string];
        NSUInteger from = 0;
        for (NSTextCheckingResult *m in [field matchesInString:line options:0 range:NSMakeRange(0, line.length)]) {
            [out appendString:[line substringWithRange:NSMakeRange(from, m.range.location - from)]];
            from = NSMaxRange(m.range);
            NSString *key = [line substringWithRange:[m rangeAtIndex:1]], *value = [line substringWithRange:[m rangeAtIndex:2]];
            if ([key isEqualToString:@"msg"]) continue;
            NSNumber *number = known[value] ?: (known[value] = @(known.count + 1));
            NSTextCheckingResult *end = [key isEqualToString:@"server"] ? nil : [ending firstMatchInString:value options:0 range:NSMakeRange(0, value.length)];
            [out appendFormat:@" %@=\"<%@>%@\"", key, number, end ? [value substringWithRange:[end rangeAtIndex:1]] : @""];
        }
        [out appendString:[line substringFromIndex:from]];
        [lines addObject:out];
    }
    return [lines componentsJoinedByString:@"\n"];
}

#pragma mark Writing

/// On the queue. A full disk or a folder without rights ends the log for this run, without a word.
static void Append(NSString *text) {
    if (held) { [held addObject:text]; return; }
    NSString *file = File(@"log.txt");
    struct stat st;
    if (!lstat(file.fileSystemRepresentation, &st) && st.st_size > Largest) rename(file.fileSystemRepresentation, File(@"log-old.txt").fileSystemRepresentation);
    int fd = open(file.fileSystemRepresentation, O_WRONLY | O_APPEND | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0600);
    NSData *data = [[text stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (fd < 0 || write(fd, data.bytes, data.length) != (ssize_t)data.length) on = NO;
    if (fd >= 0) close(fd);
}

/// `more`, when the same problem came more often than it was written.
static NSString *Rest(MGLogCount *c, NSDate *when) {
    return c->count <= Whole ? nil : [MGLog line:Time(when) kind:@"more" area:c->area fields:@[@[@"code", c->code], @[@"count", @(c->count - Whole).stringValue]]];
}

/// On the queue. The rest of all periods that are over, or of all of them.
static void Settle(BOOL all) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    os_unfair_lock_lock(&gate);
    for (NSString *key in counts.allKeys) {
        MGLogCount *c = counts[key];
        if (!all && now - c->since < Period) continue;
        NSString *rest = Rest(c, NSDate.date);
        if (rest) [lines addObject:rest];
        counts[key] = nil;
    }
    os_unfair_lock_unlock(&gate);
    for (NSString *l in lines) Append(l);
}

static NSError *Deepest(NSError *e) {
    for (NSError *next; [(next = e.userInfo[NSUnderlyingErrorKey]) isKindOfClass:NSError.class];) e = next;
    return e;
}

+ (void)error:(NSError *)error area:(NSString *)area path:(NSString *)path to:(NSString *)folder { [self error:error area:area path:path to:folder more:nil]; }

+ (void)error:(NSError *)error area:(NSString *)area path:(NSString *)path to:(NSString *)folder more:(NSArray<NSString *> *)more {
    if (!on || !error) return;
    NSError *deep = Deepest(error);
    if (MGIsCancelled(error) || MGIsCancelled(deep) || ([deep.domain isEqualToString:NSCocoaErrorDomain] && deep.code == NSUserCancelledError)) return;
    // Neither is a password that was typed wrong a problem of the program.
    if (([deep.domain isEqualToString:MGSftpDomain] && deep.code == MGSftpWrongLogin) || ([deep.domain isEqualToString:MGGitDomain] && (deep.code == MGGitLogin || deep.code == MGGitCancelled))) return;
    // The same error often passes here twice: from the work, and from the window that shows it.
    static char seen;
    if (objc_getAssociatedObject(deep, &seen)) return;
    objc_setAssociatedObject(deep, &seen, @YES, OBJC_ASSOCIATION_RETAIN);
    NSString *code = [deep.domain isEqualToString:@"MarGibFiles"] ? @"app" : [NSString stringWithFormat:@"%@:%ld", deep.domain, (long)deep.code];
    NSString *text = error.localizedDescription ?: @"", *key = [NSString stringWithFormat:@"%@ %@", area, code];
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    BOOL first = NO;
    os_unfair_lock_lock(&gate);
    BOOL again = lastText.length && now - lastTime < 5 && ![text isEqualToString:lastText] && [text containsString:lastText];
    MGLogCount *c = again ? nil : counts[key];
    BOOL late = c && now - c->since >= Period;
    if (!again && (!c || late)) {
        c = [MGLogCount new];
        c->since = now; c->area = area; c->code = code;
    }
    BOOL write = !again && !late && c->count < Whole && waiting < MostWaiting;
    if (late) write = YES;
    MGLogCount *old = late ? counts[key] : nil;
    if (!again) {
        if (!counts) counts = [NSMutableDictionary dictionary];
        counts[key] = c;
        c->count = write ? c->count + 1 : MAX(c->count, (NSUInteger)Whole) + 1;
        first = c->count == Whole + 1;
        lastText = text;
        lastTime = now;
    }
    os_unfair_lock_unlock(&gate);
    if (first) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (Period + 1) * NSEC_PER_SEC), Queue(), ^{ if (on) Settle(NO); });   // one shot, not a clock
    if (!write) return;
    NSDate *when = NSDate.date;
    path = path ?: error.userInfo[@"MGPath"] ?: deep.userInfo[@"MGPath"] ?: error.userInfo[NSFilePathErrorKey] ?: deep.userInfo[NSFilePathErrorKey];
    NSString *details = deep.userInfo[@"details"];
    BOOL there = [deep.domain isEqualToString:MGSftpDomain];
    waiting++;
    dispatch_async(Queue(), ^{
        waiting--;
        if (!on) return;
        if (old) { NSString *rest = Rest(old, when); if (rest) Append(rest); }
        NSString *(^shown)(NSString *) = ^NSString *(NSString *p) {
            id space = [MGSpaces of:p];
            return [space respondsToSelector:@selector(addressOf:)] ? [space addressOf:p] : p;
        };
        NSMutableArray *fields = [NSMutableArray arrayWithObject:@[@"code", code]];
        if (path.length) [fields addObject:@[@"path", shown(path)]];
        if (folder.length) [fields addObject:@[@"to", shown(folder)]];
        NSString *said = details.length ? [NSString stringWithFormat:@"%@ %@", [error.domain isEqualToString:deep.domain] ? @"" : text, details] : text;
        [fields addObject:@[@"msg", [said stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]]];
        struct statfs disk;
        for (NSString *p in there ? @[] : @[folder ?: @"", path.stringByDeletingLastPathComponent ?: @""])
            if (p.absolutePath && !statfs(p.fileSystemRepresentation, &disk)) { [fields addObject:@[@"disk", @(disk.f_fstypename)]]; break; }
        for (NSUInteger i = 0; i + 1 < more.count; i += 2) [fields addObject:@[more[i], more[i + 1]]];
        Append([MGLog line:Time(when) kind:@"error" area:area fields:fields]);
    });
}

#pragma mark Runs

/// Frames as a place in a file of the program, which the kept symbols turn into a line of the code.
static NSArray<NSString *> *Frames(NSException *exception) {
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSNumber *address in exception.callStackReturnAddresses) {
        Dl_info info;
        if (lines.count >= MostFrames || !dladdr((const void *)address.unsignedLongValue, &info)) break;
        [lines addObject:[NSString stringWithFormat:@"    %@+0x%lx", @(info.dli_fname).lastPathComponent, address.unsignedLongValue - (unsigned long)info.dli_fbase]];
    }
    return lines;
}

+ (void)exception:(NSException *)exception {
    if (!on) return;
    NSArray<NSString *> *frames = Frames(exception);
    NSString *line = [self line:Time(NSDate.date) kind:@"error" area:@"app" fields:@[@[@"code", exception.name], @[@"msg", exception.reason ?: @""]]];
    dispatch_async(Queue(), ^{ if (on) Append([[@[line] arrayByAddingObjectsFromArray:frames] componentsJoinedByString:@"\n"]); });
}

/// Only the fields; the rest of the line follows at the next start.
static NSString *Bare(NSArray<NSArray<NSString *> *> *fields) { return [[MGLog line:@"" kind:@"" area:@"" fields:fields] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; }

static NSUncaughtExceptionHandler *before;
/// The program ends after this, as it would anyway. What is known is left for the next start.
static void Uncaught(NSException *exception) {
    NSString *all = [[@[Bare(@[@[@"code", exception.name], @[@"msg", exception.reason ?: @""]])] arrayByAddingObjectsFromArray:Frames(exception)] componentsJoinedByString:@"\n"];
    int fd = open(Crash(getpid()).fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, 0600);
    NSData *data = [all dataUsingEncoding:NSUTF8StringEncoding];
    if (fd >= 0) { write(fd, data.bytes, data.length); close(fd); }
    if (before) before(exception);
}

/// On the queue.
static void Note(void) {
    if (running < 0) return;
    NSString *text = [NSString stringWithFormat:@"start=%ld\nversion=%s\nboot=%@\ndoing=%@\n", began, MG_VERSION, System("kern.bootsessionuuid"), [[doing.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@"+"]];
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (pwrite(running, data.bytes, data.length, 0) == (ssize_t)data.length) ftruncate(running, (off_t)data.length);
}
+ (void)begin:(NSString *)area { if (on) dispatch_async(Queue(), ^{ [doing addObject:area]; Note(); }); }
+ (void)finish:(NSString *)area { if (on) dispatch_async(Queue(), ^{ [doing removeObject:area]; Note(); }); }

+ (void)start {
    static dispatch_once_t once;
    dispatch_once(&once, ^{ before = NSGetUncaughtExceptionHandler(); });
    NSSetUncaughtExceptionHandler(Uncaught);
    on = YES;
    dispatch_async(Queue(), ^{
        began = time(NULL);
        held = [NSMutableArray array];
        doing = [NSCountedSet set];
        NSString *folder = MGLog.folder;
        [NSFileManager.defaultManager createDirectoryAtPath:folder.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        mkdir(folder.fileSystemRepresentation, 0700);
        chmod(folder.fileSystemRepresentation, 0700);
        // One of an earlier program that had the same number.
        rename(Running().fileSystemRepresentation, [Running() stringByAppendingString:@".old"].fileSystemRepresentation);
        running = open(Running().fileSystemRepresentation, O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (running < 0) { on = NO; return; }
        flock(running, LOCK_EX | LOCK_NB);   // macOS lets go of it however the program ends
        Note();
    });
}

static id Of(id value, Class kind) { return [value isKindOfClass:kind] ? value : nil; }

/// What macOS wrote about the end of a program: `code` and the like first, then its frames.
static NSArray<NSString *> *Report(int pid, time_t since, time_t *when) {
    NSString *folder = MGLog.reports;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        struct stat st;
        NSString *file = [folder stringByAppendingPathComponent:name];
        if (![name hasPrefix:@"MarGibFiles-"] || ![name hasSuffix:@".ips"] || stat(file.fileSystemRepresentation, &st) || st.st_mtimespec.tv_sec < since || st.st_size > 16 << 20) continue;
        // Two documents: one line about the report, then the report.
        NSData *data = [NSData dataWithContentsOfFile:file];
        const char *end = memchr(data.bytes, '\n', data.length);
        NSUInteger skip = end ? (NSUInteger)(end - (const char *)data.bytes) : data.length;
        NSDictionary *r = [NSJSONSerialization JSONObjectWithData:[data subdataWithRange:NSMakeRange(skip, data.length - skip)] options:0 error:nil];
        if (![r isKindOfClass:NSDictionary.class] || [r[@"pid"] intValue] != pid) continue;
        *when = st.st_mtimespec.tv_sec;
        // Its format may change with any macOS, so nothing in it is taken for granted.
        NSDictionary *exception = Of(r[@"exception"], NSDictionary.class), *termination = Of(r[@"termination"], NSDictionary.class);
        NSString *signal = Of(exception[@"signal"], NSString.class) ?: [NSString stringWithFormat:@"%@:%@", termination[@"namespace"] ?: @"unknown", termination[@"code"] ?: @""];
        NSMutableArray *fields = [NSMutableArray arrayWithObject:@[@"code", signal]], *words = [NSMutableArray array];
        if (Of(exception[@"type"], NSString.class)) [fields addObject:@[@"at", exception[@"type"]]];
        for (id said in [Of(r[@"asi"], NSDictionary.class) allValues]) [words addObjectsFromArray:Of(said, NSArray.class) ?: @[]];
        [words addObjectsFromArray:Of(termination[@"reasons"], NSArray.class) ?: @[]];
        if (words.count) [fields addObject:@[@"msg", [words componentsJoinedByString:@" "]]];
        NSMutableArray<NSString *> *all = [NSMutableArray arrayWithObject:Bare(fields)];
        NSArray *threads = Of(r[@"threads"], NSArray.class), *images = Of(r[@"usedImages"], NSArray.class);
        NSUInteger bad = [Of(r[@"faultingThread"], NSNumber.class) unsignedIntegerValue];
        NSDictionary *thread = bad < threads.count ? Of(threads[bad], NSDictionary.class) : nil;
        for (id one in Of(thread[@"frames"], NSArray.class)) {
            NSDictionary *f = Of(one, NSDictionary.class);
            if (all.count > MostFrames) break;
            NSUInteger number = [Of(f[@"imageIndex"], NSNumber.class) unsignedIntegerValue];
            NSDictionary *image = number < images.count ? Of(images[number], NSDictionary.class) : nil;
            NSString *symbol = Of(f[@"symbol"], NSString.class) ?: @"";
            [all addObject:[NSString stringWithFormat:@"    %@+0x%llx %@", Of(image[@"name"], NSString.class) ?: @"?", [Of(f[@"imageOffset"], NSNumber.class) unsignedLongLongValue],
                            [[symbol componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "]]];
        }
        return all;
    }
    return nil;
}

/// On the queue. How each program ended that did not say goodbye; the first line of this run follows.
static BOOL Look(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *folder = MGLog.folder, *previous = nil;
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    BOOL crashed = NO;
    for (NSString *name in @[@"log.txt", @"log-old.txt"]) {
        struct stat st;
        if (!lstat(File(name).fileSystemRepresentation, &st) && time(NULL) - st.st_mtimespec.tv_sec > Days * 86400) unlink(File(name).fileSystemRepresentation);
    }
    for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil]) {
        if (![name hasPrefix:@"running-"] || [File(name) isEqualToString:Running()]) continue;
        int fd = open(File(name).fileSystemRepresentation, O_RDWR | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;
        if (flock(fd, LOCK_EX | LOCK_NB)) { close(fd); continue; }   // it still runs
        char text[1024] = "";
        read(fd, text, sizeof text - 1);
        close(fd);
        NSMutableDictionary<NSString *, NSString *> *was = [NSMutableDictionary dictionary];
        for (NSString *line in [@(text) ?: @"" componentsSeparatedByString:@"\n"]) {
            NSRange mark = [line rangeOfString:@"="];
            if (mark.length) was[[line substringToIndex:mark.location]] = [line substringFromIndex:mark.location + 1];
        }
        int pid = [name substringFromIndex:8].intValue;
        time_t since = was[@"start"].longLongValue;
        struct stat st;
        BOOL own = !lstat(Crash(pid).fileSystemRepresentation, &st) && st.st_mtimespec.tv_sec >= since;
        NSString *left = own ? [NSString stringWithContentsOfFile:Crash(pid) encoding:NSUTF8StringEncoding error:nil] : nil;
        time_t when = own ? st.st_mtimespec.tv_sec : since;
        NSArray<NSString *> *why = left.length ? [left componentsSeparatedByString:@"\n"] : Report(pid, since, &when);
        if (why) {
            crashed = YES;
            NSString *line = [MGLog line:Time([NSDate dateWithTimeIntervalSince1970:when]) kind:@"crash" area:@"app" fields:
                @[@[@"version", was[@"version"] ?: @"unknown"], @[@"doing", was[@"doing"].length ? was[@"doing"] : @"nothing"]]];
            [lines addObject:[NSString stringWithFormat:@"%@ %@", line, why[0]]];
            [lines addObjectsFromArray:[why subarrayWithRange:NSMakeRange(1, why.count - 1)]];
        }
        previous = crashed ? @"crash" : ![was[@"boot"] isEqualToString:System("kern.bootsessionuuid")] ? @"restart" : @"unknown";
        unlink(File(name).fileSystemRepresentation);
        unlink(Crash(pid).fileSystemRepresentation);
    }
    NSArray<NSString *> *later = held;
    held = nil;
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    NSMutableArray *fields = [@[@[@"version", @MG_VERSION], @[@"system", [NSString stringWithFormat:@"macOS-%ld.%ld.%ld", v.majorVersion, v.minorVersion, v.patchVersion]]] mutableCopy];
    if (previous) [fields addObject:@[@"previous", previous]];
    [lines addObject:[MGLog line:Time([NSDate dateWithTimeIntervalSince1970:began]) kind:@"start" area:@"app" fields:fields]];
    for (NSString *line in [lines arrayByAddingObjectsFromArray:later]) if (on) Append(line);
    return crashed;
}

+ (void)lookBack:(void (^)(void))then {
    if (!on) return;
    dispatch_async(Queue(), ^{ if (on && held && Look() && then) dispatch_async(dispatch_get_main_queue(), then); });
}

+ (void)end {
    if (!on) return;
    // A block that is waited for gets the priority of who waits, and so does all that is before it.
    dispatch_block_t last = dispatch_block_create(0, ^{
        if (on) {
            if (held) Look();
            Settle(YES);
            Append([MGLog line:Time(NSDate.date) kind:@"end" area:@"app" fields:@[]]);
        }
        on = NO;
        if (running >= 0) { unlink(Running().fileSystemRepresentation); close(running); }
        running = -1;
    });
    dispatch_async(Queue(), last);
    dispatch_block_wait(last, dispatch_time(DISPATCH_TIME_NOW, 300 * NSEC_PER_MSEC));
}

#pragma mark Reading

+ (NSString *)text {
    __block NSMutableString *all = [NSMutableString string];
    dispatch_sync(Queue(), ^{
        for (NSString *name in @[@"log-old.txt", @"log.txt"]) {
            NSData *data = [NSData dataWithContentsOfFile:File(name)];
            if (data) [all appendString:[[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding]];
        }
        for (NSString *line in held) [all appendFormat:@"%@\n", line];
    });
    os_unfair_lock_lock(&gate);
    for (MGLogCount *c in counts.allValues) { NSString *rest = Rest(c, NSDate.date); if (rest) [all appendFormat:@"%@\n", rest]; }
    os_unfair_lock_unlock(&gate);
    return all.length ? all : nil;
}

+ (NSString *)headerWith:(NSString *)look {
    NSOperatingSystemVersion v = NSProcessInfo.processInfo.operatingSystemVersion;
    return [NSString stringWithFormat:@"MarGib Files %s, problem log saved %@\nSystem: macOS %ld.%ld.%ld (%@), %@, %@\n%@\n\n", MG_VERSION, Stamp(NSDate.date, @"yyyy-MM-dd HH:mm xxx"),
            v.majorVersion, v.minorVersion, v.patchVersion, System("kern.osversion"), System("hw.model"), System("machdep.cpu.brand_string"), look];
}

+ (void)remove {
    dispatch_sync(Queue(), ^{ for (NSString *name in @[@"log-old.txt", @"log.txt"]) unlink(File(name).fileSystemRepresentation); [held removeAllObjects]; });
    os_unfair_lock_lock(&gate);
    [counts removeAllObjects];
    os_unfair_lock_unlock(&gate);
}
@end
