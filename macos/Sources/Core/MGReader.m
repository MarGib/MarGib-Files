#import "MGReader.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import <fcntl.h>
#import <libproc.h>
#import <poll.h>
#import <signal.h>
#import <spawn.h>
#import <sys/wait.h>

enum {
    Look = 50,                  // milliseconds between two looks at Cancel
    Silence = 30,               // seconds: it tells about its progress all the time, so something harmful keeps it busy
    LargestFrame = 1 << 24,     // a wrong length must not take all memory
    Room = 1 << 19,
};
/// What reading may take. macOS has no limit that a process could be given.
static const uint64_t MostMemory = 1 << 30;

@implementation MGReader {
    pid_t _pid;
    int _in, _out;
    BOOL (^_cancelled)(void);
    uint8_t *_buffer;
    NSUInteger _room, _start, _end;
    NSString *_words;
    BOOL _packs;
}

static NSString *program;
+ (void)setProgram:(NSString *)path { program = [path copy]; }
+ (NSString *)program { return program ?: [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/read-archive"]; }

/// Knows nothing about the rest of the system but the local time, which ZIP keeps.
- (instancetype)initWith:(NSString *)command output:(int)file cancelled:(BOOL (^)(void))cancelled {
    if (!(self = [super init])) return nil;
    _in = _out = -1;
    _cancelled = [cancelled copy];
    _packs = file >= 0;
    int to[2], from[2];
    if (pipe(to)) { code = MGReadingDisk; return self; }
    if (pipe(from)) { close(to[0]); close(to[1]); code = MGReadingDisk; return self; }
    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attributes);
    posix_spawn_file_actions_adddup2(&actions, to[0], 0);
    posix_spawn_file_actions_adddup2(&actions, _packs ? file : from[1], 1);
    if (_packs) posix_spawn_file_actions_adddup2(&actions, from[1], 2);
    else posix_spawn_file_actions_addopen(&actions, 2, "/dev/null", O_WRONLY, 0);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT);
    const char *zone = getenv("TZ");
    char place[256];
    if (zone) snprintf(place, sizeof place, "TZ=%s", zone);
    char *environment[] = { zone ? place : NULL, NULL };
    const char *path = MGReader.program.fileSystemRepresentation, *arguments[] = { "read-archive", command.UTF8String, NULL };
    int failed = posix_spawn(&_pid, path, &actions, &attributes, (char **)arguments, environment);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    close(to[0]);
    close(from[1]);
    _in = to[1];
    _out = from[0];
    for (int i = 0; i < 2; i++) { int fd = i ? _in : _out; fcntl(fd, F_SETFD, FD_CLOEXEC); fcntl(fd, F_SETFL, O_NONBLOCK); }
    fcntl(_in, F_SETNOSIGPIPE, 1);
    if (failed) { _pid = 0; [self end]; code = MGReadingNoProgram; return self; }
    _buffer = malloc(_room = Room);
    return self;
}

+ (instancetype)start:(NSString *)command parts:(NSArray<NSString *> *)parts password:(NSString *)password numbers:(NSIndexSet *)numbers cancelled:(BOOL (^)(void))cancelled {
    MGReader *r = [[self alloc] initWith:command output:-1 cancelled:cancelled];
    if (r->code) return r;
    BOOL heard = YES;
    for (NSString *part in parts) { const char *p = part.fileSystemRepresentation; heard = heard && [r send:'F' bytes:p length:strlen(p)]; }
    if (password && heard) { NSData *text = [password dataUsingEncoding:NSUTF8StringEncoding]; heard = [r send:'P' bytes:text.bytes length:text.length]; }
    if (numbers && heard) {
        NSMutableData *all = [NSMutableData dataWithLength:numbers.count * 4];
        __block uint8_t *p = all.mutableBytes;
        [numbers enumerateIndexesUsingBlock:^(NSUInteger n, BOOL *stop) { MGPutShort(p, (uint32_t)n); p += 4; }];
        heard = [r send:'N' bytes:all.bytes length:all.length];
    }
    // When it has ended early, its answer says why.
    if (heard) [r send:'G' bytes:NULL length:0];
    close(r->_in);
    r->_in = -1;
    return r;
}

+ (instancetype)packTo:(int)file cancelled:(BOOL (^)(void))cancelled { return [[self alloc] initWith:@"pack" output:file cancelled:cancelled]; }

- (void)end {
    if (_in >= 0) close(_in);
    if (_out >= 0) close(_out);
    _in = _out = -1;
    if (_pid) { kill(_pid, SIGKILL); while (waitpid(_pid, NULL, 0) < 0 && errno == EINTR) {} }
    _pid = 0;
}
- (void)dealloc { [self end]; free(_buffer); }

/// Waits until the pipe is ready. NO when the work is to stop, and `code` says why.
- (BOOL)wait:(int)fd for:(short)events {
    CFAbsoluteTime since = CFAbsoluteTimeGetCurrent();
    for (;;) {
        struct pollfd p = { fd, events, 0 };
        int ready = poll(&p, 1, Look);
        if (_cancelled && _cancelled()) { code = MGReadingCancelled; return NO; }
        if (ready > 0) return YES;
        if (ready < 0 && errno != EINTR) { code = MGReadingDamaged; return NO; }
        if (_packs) continue;
        struct rusage_info_v0 use;
        if (!proc_pid_rusage(_pid, RUSAGE_INFO_V0, (rusage_info_t *)&use) && use.ri_phys_footprint > MostMemory) { code = MGReadingMemory; return NO; }
        if (CFAbsoluteTimeGetCurrent() - since > Silence) { code = MGReadingDamaged; return NO; }
    }
}

- (BOOL)write:(const void *)bytes length:(NSUInteger)size {
    const char *p = bytes;
    while (size) {
        ssize_t n = write(_in, p, size);
        if (n > 0) { p += n; size -= (NSUInteger)n; continue; }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) { if (![self wait:_in for:POLLOUT]) return NO; continue; }
        return NO;
    }
    return YES;
}

- (BOOL)send:(char)kind bytes:(const void *)bytes length:(NSUInteger)size {
    uint8_t head[5] = { (uint8_t)kind };
    MGPutShort(head + 1, (uint32_t)size);
    if (_in < 0 || (_cancelled && _cancelled())) return NO;
    return [self write:head length:5] && [self write:bytes length:size];
}

/// Until so much of it lies in the buffer. NO at the end.
- (BOOL)fill:(NSUInteger)size {
    if (_end - _start >= size) return YES;
    if (_start + size > _room || _start == _end) {
        memmove(_buffer, _buffer + _start, _end - _start);
        _end -= _start;
        _start = 0;
        if (size > _room) { _room = size; _buffer = reallocf(_buffer, _room); if (!_buffer) { _room = _end = 0; code = MGReadingMemory; return NO; } }
    }
    while (_end - _start < size) {
        ssize_t n = read(_out, _buffer + _end, _room - _end);
        if (n > 0) { _end += (NSUInteger)n; continue; }
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 && errno == EAGAIN) { if (![self wait:_out for:POLLIN]) return NO; continue; }
        return NO;   // something in the archive broke it
    }
    return YES;
}

- (char)broken { if (!code) code = MGReadingDamaged; [self end]; return 'X'; }

- (char)next {
    if (_out < 0 || (_cancelled && _cancelled())) { if (!code) code = _out < 0 ? MGReadingDamaged : MGReadingCancelled; return [self broken]; }
    code = MGReadingWell;
    _words = nil;
    if (![self fill:5]) return [self broken];
    char kind = (char)_buffer[_start];
    length = MGShort(_buffer + _start + 1);
    if (length > LargestFrame || ![self fill:5 + length]) return [self broken];
    body = _buffer + _start + 5;
    _start += 5 + length;
    static const uint8_t least[] = { ['A' - 'A'] = 1, ['E' - 'A'] = 40, ['P' - 'A'] = 16, ['Q' - 'A'] = 4, ['X' - 'A'] = 1, ['Z' - 'A'] = 5 };
    if (kind < 'A' || kind > 'Z' || length < least[kind - 'A']) return [self broken];
    if (kind == 'E' && (uint64_t)MGShort(body + 32) + MGShort(body + 36) + 40 != length) return [self broken];
    if (kind == 'Z' || kind == 'X') {
        NSUInteger skip = kind == 'Z' ? 4 : 0;
        code = body[skip];
        _words = [[NSString alloc] initWithBytes:body + skip + 1 length:length - skip - 1 encoding:NSUTF8StringEncoding];
    }
    return kind;
}

- (NSError *)finish {
    if (code == MGReadingNoProgram) return self.error;
    if (_in >= 0) close(_in);
    _in = -1;
    NSMutableData *said = [NSMutableData data];
    char part[1024];
    for (ssize_t n; _out >= 0 && code != MGReadingCancelled;) {
        n = read(_out, part, sizeof part);
        if (n > 0) { if (said.length < 4096) [said appendBytes:part length:(NSUInteger)n]; }
        else if (n < 0 && errno == EAGAIN) [self wait:_out for:POLLIN];
        else if (n >= 0 || errno != EINTR) break;
    }
    if (code == MGReadingCancelled) { [self end]; return self.error; }
    int status = 0;
    while (waitpid(_pid, &status, 0) < 0 && errno == EINTR) {}
    _pid = 0;
    [self end];
    if (WIFEXITED(status) && !WEXITSTATUS(status)) return nil;
    int number = WIFEXITED(status) ? WEXITSTATUS(status) : 1;
    if (number > 1) return MGPosixError(number, @"");
    NSString *words = [[[NSString alloc] initWithData:said encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return MGError([NSString stringWithFormat:words.length ? @"%@ %@" : @"%@", L(@"The archive could not be made."), words]);
}

- (NSError *)error {
    switch (code) {
        case MGReadingWell: return nil;
        case MGReadingCancelled: return [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
        case MGReadingNoProgram: return MGError(L(@"The part of the program that reads archives is missing. Install the program again."));
        case MGReadingNoArchive: return MGError(L(@"This is not an archive that can be opened here."));
        case MGReadingNeedsPassword: case MGReadingWrongPassword: return MGError(L(@"The password does not fit this file."));
        case MGReadingDisk: return MGError(L(@"The archive could not be read from the disk."));
        case MGReadingMemory: return MGError(L(@"This archive needs more memory than an archive may take."));
        case MGReadingTooMany: return MGError(L(@"There are too many files in this archive."));
        case MGReadingUnsupported: {
            // The name of the method helps to find another program for it.
            NSRange mark = [_words rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"(:"] options:NSBackwardsSearch];
            NSString *method = [_words containsString:@"method"] && mark.length ? [[_words substringFromIndex:NSMaxRange(mark)] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@") "]] : @"";
            return MGError(method.length ? [NSString stringWithFormat:L(@"This way of compression is not supported: %@"), method] : L(@"This way of compression is not supported."));
        }
        default: return MGError(L(@"The archive is damaged."));
    }
}
@end
