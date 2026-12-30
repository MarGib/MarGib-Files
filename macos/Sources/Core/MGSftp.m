#import "MGSftp.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGScp.h"
#import <sys/socket.h>
#import <sys/stat.h>

NSErrorDomain const MGSftpDomain = @"MGSftp";

enum { INIT = 1, VERSION, OPEN, CLOSE, READ, WRITE, LSTAT, FSTAT, SETSTAT, FSETSTAT, OPENDIR, READDIR, REMOVE, MKDIR, RMDIR, REALPATH, STAT, RENAME,
       STATUS = 101, HANDLE, DATA, NAME, ATTRS, EXTENDED = 200, EXTENDED_REPLY };
enum { ReadIt = 1, WriteIt = 2, Create = 8, Empty = 16, Exclusive = 32 };         // how to open
enum { HasSize = 1, HasOwner = 2, HasMode = 4, HasTimes = 8 };
enum { Lost = 0, AtOnce = 32, LargestPacket = 1 << 20, UsualPiece = 32768, LargestPiece = 261120 };

#pragma mark Bytes

static void Put32(NSMutableData *d, uint32_t v) { v = htonl(v); [d appendBytes:&v length:4]; }
static void Put64(NSMutableData *d, uint64_t v) { v = htonll(v); [d appendBytes:&v length:8]; }
static void PutData(NSMutableData *d, NSData *s) { Put32(d, (uint32_t)s.length); [d appendData:s]; }
static void PutText(NSMutableData *d, const char *s) { size_t n = strlen(s); Put32(d, (uint32_t)n); [d appendBytes:s length:n]; }

/// Reads an answer. Everything comes from another computer, so nothing is believed: behind the end there are only zeros.
typedef struct { const uint8_t *at, *end; BOOL bad; } Reader;
static uint32_t Get32(Reader *r) {
    uint32_t v = 0;
    if (r->end - r->at < 4) { r->bad = YES; r->at = r->end; return 0; }
    memcpy(&v, r->at, 4);
    r->at += 4;
    return ntohl(v);
}
static uint64_t Get64(Reader *r) { uint64_t high = Get32(r); return high << 32 | Get32(r); }
static NSData *GetData(Reader *r) {
    uint32_t n = Get32(r);
    if (n > (size_t)(r->end - r->at)) { r->bad = YES; r->at = r->end; return NSData.data; }
    NSData *d = [NSData dataWithBytes:r->at length:n];
    r->at += n;
    return d;
}
static MGSftpFacts GetFacts(Reader *r) {
    MGSftpFacts f = {0};
    uint32_t flags = Get32(r);
    if (flags & HasSize) { f.size = (int64_t)MIN(Get64(r), (uint64_t)INT64_MAX); f.hasSize = YES; }
    if (flags & HasOwner) Get64(r);
    if (flags & HasMode) { f.mode = Get32(r); f.hasMode = YES; }
    if (flags & HasTimes) { Get32(r); f.modified = Get32(r); f.hasTime = YES; }
    if (flags & 0x80000000) for (uint32_t n = Get32(r); n && !r->bad; n--) { GetData(r); GetData(r); }
    return f;
}

/// What came back for a request. `type` is `Lost` when nothing will come any more.
@interface MGSftpReply : NSObject {
@public
    uint8_t type;
    NSData *body;
    dispatch_semaphore_t came;
}
@end
@implementation MGSftpReply
@end

#pragma mark Errors

NSError *MGSftpProblem(NSInteger code, NSString *path, NSString *said) {
    NSString *name = path.lastPathComponent, *text;
    switch (code) {
        case MGSftpMissing: return [NSError errorWithDomain:MGSftpDomain code:code userInfo:MGPosixError(ENOENT, path).userInfo];
        case MGSftpRefused: return [NSError errorWithDomain:MGSftpDomain code:code userInfo:MGPosixError(EACCES, path).userInfo];
        case MGSftpExists: return [NSError errorWithDomain:MGSftpDomain code:code userInfo:MGPosixError(EEXIST, path).userInfo];
        case MGSftpNotEmpty: return [NSError errorWithDomain:MGSftpDomain code:code userInfo:MGPosixError(ENOTEMPTY, path).userInfo];
        case MGSftpUnsupported: return [NSError errorWithDomain:MGSftpDomain code:code userInfo:MGPosixError(ENOTSUP, path).userInfo];
        case MGSftpLost: text = L(@"The connection was interrupted."); break;
        case MGSftpCancelled: text = L(@"Cancelled"); break;
        default: text = [NSString stringWithFormat:@"%@: %@", name, said.length ? said : L(@"The server refused it.")];
    }
    return [NSError errorWithDomain:MGSftpDomain code:code userInfo:@{ NSLocalizedDescriptionKey: text }];
}
#define FAIL(e) do { NSError *_e = (e); if (error) *error = _e; return NO; } while (0)
#define NOTHING(e) do { NSError *_e = (e); if (error) *error = _e; return nil; } while (0)

@implementation MGSftp {
    MGSsh *_ssh;
    int _file;
    NSLock *_writing;
    NSMutableDictionary<NSNumber *, MGSftpReply *> *_waiting;
    uint32_t _last;
    BOOL _over, _statvfs;
    dispatch_queue_t _reader;
    NSMutableDictionary<NSString *, NSData *> *_odd;   // the bytes of names that are no text, by the path that is shown
}

#pragma mark Connection

+ (instancetype)connect:(NSString *)host user:(NSString *)user port:(NSInteger)port password:(NSString *)password
                    ask:(void (^)(MGQuestion *))ask cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    // Servers without SFTP are remembered until the program ends, so each signs in once in vain.
    static NSMutableSet<NSString *> *old;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ old = [NSMutableSet set]; });
    NSString *key = [NSString stringWithFormat:@"%@@%@:%ld", user, host.lowercaseString, (long)port];
    BOOL shell;
    @synchronized (old) { shell = [old containsObject:key]; }
    NSMutableDictionary<NSString *, NSString *> *known = [NSMutableDictionary dictionary];
    NSError *e;
    MGSftp *s = [self connect:host user:user port:port password:&password known:known shell:shell ask:ask cancelled:cancelled error:&e];
    if (!s && !shell && e.code == MGSftpNoFiles && (s = [self connect:host user:user port:port password:&password known:known shell:YES ask:ask cancelled:cancelled error:&e])) @synchronized (old) { [old addObject:key]; }
    // It let us in before without SFTP, so now it is only the connection that broke.
    if (!s && shell && e.code == MGSftpNoFiles) e = MGSftpProblem(MGSftpLost, nil, nil);
    if (!s && error) *error = e;
    return s;
}

/// `password` becomes the one that the user has typed, and `known` keeps the answers about keys, for a second connection right after this one.
+ (instancetype)connect:(NSString *)host user:(NSString *)user port:(NSInteger)port password:(NSString **)word known:(NSMutableDictionary<NSString *, NSString *> *)known shell:(BOOL)shell
                    ask:(void (^)(MGQuestion *))ask cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSString *password = *word;
    __block BOOL sent = NO, refused = NO, gaveUp = NO;
    __block NSString *typed;
    __block __weak MGSsh *running;
    NSObject *gate = [NSObject new];
    // Without an answer ssh would send an empty password, which counts as a wrong one. So it ends before that.
    void (^show)(MGQuestion *, BOOL) = ^(MGQuestion *q, BOOL own) {
        MGQuestion *shown = [[MGQuestion alloc] initWithText:q.text];
        [shown onAnswer:^(NSString *answer) {
            @synchronized (gate) { if (!answer) gaveUp = YES; else if (own) typed = answer; }
            if (answer) [q answer:answer]; else [running close];
        }];
        __weak MGQuestion *open = shown;
        q.over = ^{ [open answer:nil]; };
        ask(shown);
    };
    MGSsh *ssh = [MGSsh connect:host user:user port:port shell:shell ask:^(MGQuestion *q) {
        if (q.kind == MGAsksPassphrase) {   // no answer: ssh goes on without this key
            NSString *before;
            @synchronized (known) { before = known[q.text]; known[q.text] = nil; }
            if (before) { [q answer:before]; return; }
            MGQuestion *shown = [[MGQuestion alloc] initWithText:q.text];
            [shown onAnswer:^(NSString *answer) { @synchronized (known) { known[q.text] = answer; } [q answer:answer]; }];
            __weak MGQuestion *open = shown;
            q.over = ^{ [open answer:nil]; };
            ask(shown);
            return;
        }
        // On the way to a server there may be another one with a password of its own.
        BOOL ours = !q.host || [q.host caseInsensitiveCompare:host] == NSOrderedSame || (q.kind == MGAsksPassword && [q.host caseInsensitiveCompare:[MGSsh realNameOf:host]] == NSOrderedSame);
        if (q.kind != MGAsksPassword || !ours) { show(q, NO); return; }
        BOOL again;
        @synchronized (gate) { again = sent; sent = YES; if (again) refused = YES; }
        // Another question about the same password: it was wrong. A second try could get the address locked out.
        if (again) [running close];
        else if (password.length) [q answer:password];
        else show(q, YES);
    } error:error];
    if (!ssh) return nil;
    running = ssh;
    BOOL stopped = NO;
    MGSftp *s = shell ? nil : [self new];
    MGSftpReply *hello = [MGSftpReply new];
    if (shell) {
        s = [MGScp over:ssh cancelled:cancelled];
        stopped = !s && cancelled && cancelled();
    } else {
        s->_ssh = ssh;
        s->_file = ssh.file;
        s->_writing = [NSLock new];
        s->_waiting = [NSMutableDictionary dictionary];
        s->_odd = [NSMutableDictionary dictionary];
        s->_most = UsualPiece;
        s->_reader = dispatch_queue_create("sftp", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INITIATED, 0));

        hello->came = dispatch_semaphore_create(0);
        s->_waiting[@(-1)] = hello;
        [s listen];
        const uint8_t init[] = { 0, 0, 0, 5, INIT, 0, 0, 0, 3 };
        [s send:[NSData dataWithBytes:init length:sizeof init]];
        while (dispatch_semaphore_wait(hello->came, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20))) if (cancelled && cancelled()) { stopped = YES; break; }
    }
    if (stopped || (shell ? !s : hello->type != VERSION)) {
        NSString *said = stopped ? @"" : ssh.errors;
        [s close];
        [ssh close];
        @synchronized (gate) { if (typed) *word = typed; }
        if (stopped) NOTHING(MGSftpProblem(MGSftpCancelled, nil, nil));
        BOOL wrong, cancel;
        @synchronized (gate) { wrong = refused; cancel = gaveUp; }
        MGSshEnd end = MGSshEndOf(said);
        NSInteger code = cancel && !wrong ? MGSftpCancelled : end == MGSshChangedKey ? MGSftpChangedKey : end == MGSshWrongLogin || wrong ? MGSftpWrongLogin : end == MGSshRefusedByUser ? MGSftpUnknownKey : end == MGSshNoSftp || shell ? MGSftpNoFiles : MGSftpNoServer;
        // The last line of ssh tells the reason best.
        NSString *last;
        for (NSString *line in [said componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) if ([line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length) last = line;
        NSString *text = code == MGSftpWrongLogin ? L(@"The server did not accept the user name or the password.")
            : code == MGSftpChangedKey ? [NSString stringWithFormat:L(@"The key of the server %@ is not the same as before. Somebody may pretend to be this server, or the company has replaced it. Ask the company before you connect."), host]
            : code == MGSftpNoFiles ? L(@"This server does not offer SFTP.")
            : code == MGSftpCancelled ? L(@"Cancelled") : last ?: L(@"The server does not answer.");
        NOTHING(([NSError errorWithDomain:MGSftpDomain code:code userInfo:@{ NSLocalizedDescriptionKey: text }]));
    }
    [ssh connected];
    @synchronized (gate) { s->_password = typed ?: shell ? *word : nil; }
    if (shell) return s;
    Reader r = { hello->body.bytes, (const uint8_t *)hello->body.bytes + hello->body.length, NO };
    Get32(&r);
    BOOL limits = NO;
    while (r.at < r.end && !r.bad) {
        NSString *name = [[NSString alloc] initWithData:GetData(&r) encoding:NSUTF8StringEncoding];
        GetData(&r);
        if ([name isEqualToString:@"posix-rename@openssh.com"]) s->_replaces = YES;
        else if ([name isEqualToString:@"copy-data"]) s->_copies = YES;
        else if ([name isEqualToString:@"statvfs@openssh.com"]) s->_statvfs = YES;
        else if ([name isEqualToString:@"limits@openssh.com"]) limits = YES;
    }
    if (limits) {
        NSMutableData *d = [NSMutableData data];
        PutText(d, "limits@openssh.com");
        MGSftpReply *a = [s ask:EXTENDED with:d];
        if (a->type == EXTENDED_REPLY) {
            Reader l = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
            Get64(&l);
            uint64_t read = Get64(&l), write = Get64(&l);
            if (!l.bad && read >= UsualPiece && write >= UsualPiece) s->_most = (NSUInteger)MIN(MIN(read, write), (uint64_t)LargestPiece);
        }
    }
    return s;
}

- (void)dealloc { [self close]; }
- (BOOL)exact { return YES; }
- (BOOL)stands { @synchronized (_waiting) { return !_over; } }

- (void)close {
    [_ssh close];
    [self end];
}

/// Nothing comes any more: whoever waits is told.
- (void)end {
    NSArray<MGSftpReply *> *left;
    @synchronized (_waiting) { _over = YES; left = _waiting.allValues; [_waiting removeAllObjects]; }
    for (MGSftpReply *a in left) { a->type = Lost; dispatch_semaphore_signal(a->came); }
}

static BOOL ReadAll(int fd, uint8_t *bytes, size_t length) {
    while (length) {
        ssize_t n = read(fd, bytes, length);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return NO;
        bytes += n;
        length -= (size_t)n;
    }
    return YES;
}

- (void)listen {
    int fd = _file;
    MGSsh *ssh = _ssh;      // keeps the file open until this ends
    __weak MGSftp *me = self;
    dispatch_async(_reader, ^{
        for (;;) @autoreleasepool {
            uint8_t head[5];
            uint32_t length;
            if (!ReadAll(fd, head, 5)) break;
            memcpy(&length, head, 4);
            length = ntohl(length);
            if (length < 1 || length > LargestPacket) break;   // no SFTP, such as a greeting that a login script prints
            NSMutableData *body = [NSMutableData dataWithLength:length - 1];
            if (!ReadAll(fd, body.mutableBytes, length - 1)) break;
            MGSftp *s = me;
            if (!s) break;
            NSNumber *number = @(-1);
            if (head[4] != VERSION) {
                if (body.length < 4) break;
                Reader r = { body.bytes, (const uint8_t *)body.bytes + 4, NO };
                number = @(Get32(&r));
            }
            MGSftpReply *a;
            @synchronized (s->_waiting) { a = s->_waiting[number]; [s->_waiting removeObjectForKey:number]; }
            if (!a) continue;
            a->body = head[4] == VERSION ? body : [body subdataWithRange:NSMakeRange(4, body.length - 4)];
            a->type = head[4];
            dispatch_semaphore_signal(a->came);
        }
        [ssh close];
        [me end];
    });
}

- (BOOL)send:(NSData *)packet {
    const uint8_t *bytes = packet.bytes;
    size_t left = packet.length;
    BOOL good = YES;
    [_writing lock];
    while (left) {
        ssize_t n = write(_file, bytes, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { good = NO; break; }
        bytes += n;
        left -= (size_t)n;
    }
    [_writing unlock];
    return good;
}

/// Sends a request and does not wait. `came` of the answer is signalled.
- (MGSftpReply *)start:(uint8_t)type with:(NSData *)body more:(const void *)more length:(NSUInteger)length came:(dispatch_semaphore_t)came {
    MGSftpReply *a = [MGSftpReply new];
    a->came = came ?: dispatch_semaphore_create(0);
    uint32_t number;
    @synchronized (_waiting) {
        if (_over) { a->type = Lost; dispatch_semaphore_signal(a->came); return a; }
        number = ++_last;
        _waiting[@(number)] = a;
    }
    NSMutableData *packet = [NSMutableData dataWithCapacity:body.length + length + 9];
    Put32(packet, (uint32_t)(body.length + length + 5));
    [packet appendBytes:&type length:1];
    Put32(packet, number);
    [packet appendData:body];
    if (length) [packet appendBytes:more length:length];
    if (![self send:packet]) [self end];
    return a;
}

- (MGSftpReply *)ask:(uint8_t)type with:(NSData *)body {
    MGSftpReply *a = [self start:type with:body more:NULL length:0 came:nil];
    dispatch_semaphore_wait(a->came, DISPATCH_TIME_FOREVER);
    return a;
}

static NSInteger CodeOf(MGSftpReply *a, NSString **said) {
    if (a->type == Lost) return MGSftpLost;
    if (a->type != STATUS) return 0;
    Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
    NSInteger code = (NSInteger)Get32(&r);
    if (said) *said = [[NSString alloc] initWithData:GetData(&r) encoding:NSUTF8StringEncoding];
    return code == 6 || code == 7 ? MGSftpLost : code;   // the server says itself that there is no connection
}

#pragma mark Names

- (NSData *)bytesOf:(NSString *)path {
    NSData *plain = [path dataUsingEncoding:NSUTF8StringEncoding];
    @synchronized (_odd) {
        if (!_odd.count) return plain;
        // The longest beginning that has bytes of its own
        for (NSString *top = path; top.length > 1; top = top.stringByDeletingLastPathComponent) {
            NSData *odd = _odd[top];
            if (!odd) continue;
            NSMutableData *all = [odd mutableCopy];
            [all appendData:[[path substringFromIndex:top.length] dataUsingEncoding:NSUTF8StringEncoding]];
            return all;
        }
    }
    return plain;
}

/// How a name is shown; nil for one that must not be used: it could lead out of the folder.
- (NSString *)nameOf:(NSData *)bytes in:(NSString *)folder {
    if (!bytes.length || memchr(bytes.bytes, '/', bytes.length) || memchr(bytes.bytes, 0, bytes.length)) return nil;
    NSString *name = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
    if (name) return [name isEqualToString:@"."] || [name isEqualToString:@".."] ? nil : name;
    NSMutableString *shown = [NSMutableString string];
    const uint8_t *b = bytes.bytes;
    for (NSUInteger i = 0; i < bytes.length;) {
        NSUInteger n = b[i] < 0x80 ? 1 : b[i] >= 0xF0 ? 4 : b[i] >= 0xE0 ? 3 : b[i] >= 0xC0 ? 2 : 0;
        NSString *one = n && i + n <= bytes.length ? [[NSString alloc] initWithBytes:b + i length:n encoding:NSUTF8StringEncoding] : nil;
        [shown appendString:one ?: @"\uFFFD"];
        i += one ? n : 1;
    }
    NSMutableData *whole = [[self bytesOf:[folder hasSuffix:@"/"] ? folder : [folder stringByAppendingString:@"/"]] mutableCopy];
    [whole appendData:bytes];
    @synchronized (_odd) {
        // Two of them may look the same. A sign without width keeps them apart.
        for (NSData *known; (known = _odd[[folder stringByAppendingPathComponent:shown]]) && ![known isEqual:whole];) [shown appendString:@"\u200B"];
        _odd[[folder stringByAppendingPathComponent:shown]] = whole;
    }
    return shown;
}

- (void)shareNamesWith:(NSMutableDictionary<NSString *, NSData *> *)odd { _odd = odd; }

#pragma mark Looking

- (NSData *)path:(NSString *)path {
    NSMutableData *d = [NSMutableData data];
    PutData(d, [self bytesOf:path]);
    return d;
}

- (NSString *)realPath:(NSString *)path error:(NSError **)error {
    MGSftpReply *a = [self ask:REALPATH with:[self path:path.length ? path : @"."]];
    NSString *said;
    NSInteger code = CodeOf(a, &said);
    if (a->type != NAME) NOTHING(MGSftpProblem(code ?: MGSftpFailure, path, said));
    Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
    Get32(&r);
    return [[NSString alloc] initWithData:GetData(&r) encoding:NSUTF8StringEncoding] ?: @"/";
}

- (BOOL)facts:(MGSftpFacts *)facts of:(NSString *)path follow:(BOOL)follow error:(NSError **)error {
    MGSftpReply *a = [self ask:follow ? STAT : LSTAT with:[self path:path]];
    NSString *said;
    NSInteger code = CodeOf(a, &said);
    if (a->type != ATTRS) FAIL(MGSftpProblem(code ?: MGSftpFailure, path, said));
    Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
    *facts = GetFacts(&r);
    return YES;
}

- (MGItem *)itemNamed:(NSString *)name in:(NSString *)folder facts:(MGSftpFacts)f {
    MGItem *it = [MGItem itemWithName:name directory:folder folder:MGSftpIsFolder(f)];
    it->isRemote = YES;
    it->isPackage = NO;
    it->modified = f.modified;
    if (it->isFolder) it->kind = MGKindRemoteFolder;
    else { it->size = f.size; it->sizeKnown = f.hasSize; }
    it->mode = f.hasMode && !MGSftpIsLink(f) ? (int)(f.mode & 07777) : -1;
    if (MGSftpIsLink(f)) it->attributes |= MGAttrLink;
    if ([name hasPrefix:@"."]) it->attributes |= MGAttrHidden;
    if (f.hasMode && !(f.mode & 0222) && !MGSftpIsLink(f)) it->attributes |= MGAttrReadOnly;
    if (!it->isFolder && !MGSftpIsLink(f) && (f.mode & 0111)) it->attributes |= MGAttrExecutable;
    [it prepareSortKey];
    return it;
}

- (NSData *)open:(uint8_t)how with:(NSData *)body path:(NSString *)path error:(NSError **)error {
    MGSftpReply *a = [self ask:how with:body];
    NSString *said;
    NSInteger code = CodeOf(a, &said);
    if (a->type != HANDLE) NOTHING(MGSftpProblem(code ?: MGSftpFailure, path, said));
    Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
    NSMutableData *d = [NSMutableData data];
    PutData(d, GetData(&r));
    return d;
}

- (BOOL)list:(NSString *)path part:(void (^)(NSArray<MGItem *> *))part cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSData *handle = [self open:OPENDIR with:[self path:path] path:path error:error];
    if (!handle) return NO;
    // Several requests are on their way at the same time, more and more of them: a far server would otherwise make every hundred files wait.
    NSMutableArray<MGSftpReply *> *asked = [NSMutableArray array];
    NSInteger code = 0;
    NSString *said;
    BOOL ended = NO, stopped = NO;
    for (NSUInteger most = 1; !ended && !(stopped = cancelled && cancelled()); most = MIN(most * 2, 16)) {
        while (asked.count < most) [asked addObject:[self start:READDIR with:handle more:NULL length:0 came:nil]];
        MGSftpReply *a = asked.firstObject;
        while (dispatch_semaphore_wait(a->came, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 20)) && !(stopped = cancelled && cancelled()));
        if (stopped) break;
        [asked removeObjectAtIndex:0];
        if (a->type != NAME) { code = CodeOf(a, &said); ended = YES; break; }
        Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
        NSMutableArray<MGItem *> *items = [NSMutableArray array];
        NSMutableArray<MGItem *> *links = [NSMutableArray array];
        for (uint32_t n = Get32(&r); n && !r.bad; n--) {
            NSData *name = GetData(&r);
            GetData(&r);
            MGSftpFacts f = GetFacts(&r);
            NSString *shown = r.bad ? nil : [self nameOf:name in:path];
            if (!shown) continue;
            MGItem *it = [self itemNamed:shown in:path facts:f];
            [items addObject:it];
            if (MGSftpIsLink(f)) [links addObject:it];
        }
        // Where the links lead, all at once
        NSMutableArray<MGSftpReply *> *targets = [NSMutableArray array];
        for (MGItem *it in links) [targets addObject:[self start:STAT with:[self path:it.path] more:NULL length:0 came:nil]];
        for (NSUInteger i = 0; i < links.count; i++) {
            MGSftpReply *t = targets[i];
            dispatch_semaphore_wait(t->came, DISPATCH_TIME_FOREVER);
            if (t->type != ATTRS) { links[i]->broken = YES; continue; }
            Reader x = { t->body.bytes, (const uint8_t *)t->body.bytes + t->body.length, NO };
            MGSftpFacts f = GetFacts(&x);
            MGItem *new = [self itemNamed:links[i]->name in:path facts:f];
            new->attributes |= MGAttrLink;
            items[[items indexOfObjectIdenticalTo:links[i]]] = new;
        }
        if (items.count) part(items);
    }
    [self start:CLOSE with:handle more:NULL length:0 came:nil];
    if (stopped) FAIL(MGSftpProblem(MGSftpCancelled, path, nil));
    if (code && code != 1) FAIL(MGSftpProblem(code, path, said));   // 1: the end
    return YES;
}

- (int64_t)freeAt:(NSString *)path {
    if (!_statvfs) return -1;
    NSMutableData *d = [NSMutableData data];
    PutText(d, "statvfs@openssh.com");
    PutData(d, [self bytesOf:path]);
    MGSftpReply *a = [self ask:EXTENDED with:d];
    if (a->type != EXTENDED_REPLY) return -1;
    Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
    Get64(&r);
    uint64_t unit = Get64(&r);
    Get64(&r); Get64(&r);
    uint64_t room, left = Get64(&r);
    return r.bad || __builtin_mul_overflow(unit, left, &room) || room > INT64_MAX ? -1 : (int64_t)room;
}

#pragma mark Changing

/// The server calls almost everything a "failure". The reason is found out before anybody is told.
- (NSError *)reasonOf:(NSInteger)code said:(NSString *)said path:(NSString *)path taken:(NSString *)taken folder:(NSString *)folder {
    MGSftpFacts f;
    if (code == MGSftpFailure && taken && [self facts:&f of:taken follow:NO error:nil]) return MGSftpProblem(MGSftpExists, taken, nil);
    if (code == MGSftpFailure && folder) {
        __block BOOL full = NO;
        [self list:folder part:^(NSArray<MGItem *> *items) { full = YES; } cancelled:^BOOL { return full; } error:nil];
        if (full) return MGSftpProblem(MGSftpNotEmpty, folder, nil);
    }
    return MGSftpProblem(code ?: MGSftpFailure, path, said);
}

- (BOOL)done:(MGSftpReply *)a path:(NSString *)path taken:(NSString *)taken folder:(NSString *)folder error:(NSError **)error {
    NSString *said;
    NSInteger code = CodeOf(a, &said);
    if (a->type == STATUS && !code) return YES;
    FAIL([self reasonOf:code said:said path:path taken:taken folder:folder]);
}

- (BOOL)makeFolder:(NSString *)path error:(NSError **)error {
    NSMutableData *d = [[self path:path] mutableCopy];
    Put32(d, HasMode);
    Put32(d, 0755);
    return [self done:[self ask:MKDIR with:d] path:path taken:path folder:nil error:error];
}

- (NSData *)opened:(NSString *)path how:(uint32_t)how mode:(uint32_t)mode error:(NSError **)error {
    NSMutableData *d = [[self path:path] mutableCopy];
    Put32(d, how);
    Put32(d, mode ? HasMode : 0);
    if (mode) Put32(d, mode);
    NSError *problem;
    NSData *handle = [self open:OPEN with:d path:path error:&problem];
    if (!handle && error) *error = problem.code == MGSftpFailure && (how & Exclusive) ? [self reasonOf:problem.code said:nil path:path taken:path folder:nil] : problem;
    return handle;
}

- (BOOL)makeFile:(NSString *)path error:(NSError **)error {
    NSData *handle = [self opened:path how:WriteIt | Create | Exclusive mode:0644 error:error];
    return handle && [self done:[self ask:CLOSE with:handle] path:path taken:nil folder:nil error:error];
}

- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error {
    MGSftpFacts there;
    // The rule of the protocol, which not every server keeps: a name that is taken is refused.
    if ([self facts:&there of:to follow:NO error:nil]) {
        // Only other letters, on a server that does not tell them apart
        MGSftpFacts own;
        BOOL letters = [from caseInsensitiveCompare:to] == NSOrderedSame && ![from isEqualToString:to] && [self facts:&own of:from follow:NO error:nil]
            && own.size == there.size && own.modified == there.modified && own.mode == there.mode;
        __block int both = 0;
        if (letters) [self list:to.stringByDeletingLastPathComponent part:^(NSArray<MGItem *> *items) {
            for (MGItem *it in items) both += [it->name isEqualToString:from.lastPathComponent] || [it->name isEqualToString:to.lastPathComponent];
        } cancelled:nil error:nil];
        if (!letters || both != 1) FAIL(MGSftpProblem(MGSftpExists, to, nil));
        if (_replaces) return [self replace:to by:from error:error];
    }
    NSMutableData *d = [[self path:from] mutableCopy];
    PutData(d, [self bytesOf:to]);
    return [self done:[self ask:RENAME with:d] path:from taken:to folder:nil error:error];
}

- (BOOL)replace:(NSString *)to by:(NSString *)from error:(NSError **)error {
    if (!_replaces) FAIL(MGSftpProblem(MGSftpUnsupported, to, nil));
    NSMutableData *d = [NSMutableData data];
    PutText(d, "posix-rename@openssh.com");
    PutData(d, [self bytesOf:from]);
    PutData(d, [self bytesOf:to]);
    return [self done:[self ask:EXTENDED with:d] path:to taken:nil folder:nil error:error];
}

- (BOOL)removeFile:(NSString *)path error:(NSError **)error { return [self done:[self ask:REMOVE with:[self path:path]] path:path taken:nil folder:nil error:error]; }
- (BOOL)removeFolder:(NSString *)path error:(NSError **)error { return [self done:[self ask:RMDIR with:[self path:path]] path:path taken:nil folder:path error:error]; }

static void PutFacts(NSMutableData *d, uint32_t mode, time_t modified) {
    Put32(d, (mode ? HasMode : 0) | (modified ? HasTimes : 0));
    if (mode) Put32(d, mode & 07777);
    if (modified) { Put32(d, (uint32_t)modified); Put32(d, (uint32_t)modified); }
}

- (BOOL)set:(NSString *)path mode:(uint32_t)mode modified:(time_t)modified error:(NSError **)error {
    NSMutableData *d = [[self path:path] mutableCopy];
    PutFacts(d, mode, modified);
    return [self done:[self ask:SETSTAT with:d] path:path taken:nil folder:nil error:error];
}

#pragma mark Content

/// One piece of a file on its way.
typedef struct { int64_t at; uint32_t length; } Piece;

/// Keeps many pieces on their way. `next` says which one follows, `begin` asks for it and `end` takes the answer: 0, or an error code.
- (NSInteger)pieces:(BOOL (^)(Piece *piece))next begin:(MGSftpReply *(^)(Piece piece))begin end:(NSInteger (^)(Piece *piece, MGSftpReply *answer))end
              moved:(BOOL (^)(int64_t))moved from:(int64_t)offset reached:(int64_t *)reached {
    // Answers are taken in the order of the requests, so all before the first one that is open has arrived.
    NSMutableArray<MGSftpReply *> *asked = [NSMutableArray array];
    NSMutableData *open = [NSMutableData data];
    int64_t whole = offset;
    NSInteger code = 0;
    BOOL more = YES;
    while (!code) {
        Piece p;
        while (more && asked.count < AtOnce) {
            if (!(more = next(&p))) break;
            [open appendBytes:&p length:sizeof p];
            [asked addObject:begin(p)];
        }
        if (!asked.count) break;
        MGSftpReply *a = asked[0];
        while (dispatch_semaphore_wait(a->came, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10))) if (!moved(0)) { code = MGSftpCancelled; break; }
        if (code) break;
        memcpy(&p, open.bytes, sizeof p);
        uint32_t wanted = p.length;
        code = end(&p, a);
        [asked removeObjectAtIndex:0];
        if (!code && p.length < wanted) {   // the server gave less than it was asked for: the rest comes next
            Piece rest = { p.at + p.length, wanted - p.length };
            [open replaceBytesInRange:NSMakeRange(0, sizeof rest) withBytes:&rest length:sizeof rest];
            [asked insertObject:begin(rest) atIndex:0];
        } else [open replaceBytesInRange:NSMakeRange(0, sizeof p) withBytes:NULL length:0];
        if (!code) { whole = p.at + p.length; if (!moved(p.length)) code = MGSftpCancelled; }
    }
    if (reached) *reached = whole;
    return code;
}

- (BOOL)read:(NSString *)path from:(int64_t)offset into:(int)file moved:(BOOL (^)(int64_t))moved reached:(int64_t *)reached error:(NSError **)error {
    if (reached) *reached = offset;
    NSData *handle = [self opened:path how:ReadIt mode:0 error:error];
    if (!handle) return NO;
    MGSftpFacts f = {0};
    MGSftpReply *a = [self ask:FSTAT with:handle];
    if (a->type == ATTRS) { Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO }; f = GetFacts(&r); }
    __block int64_t at = offset;
    __block BOOL ended = NO;
    __block int local = 0;
    uint32_t most = (uint32_t)_most;
    int64_t whole = offset;
    NSInteger code = [self pieces:^BOOL(Piece *p) {
        // A size of zero may also be a file that grows while it is read, as in /proc.
        if (ended || (f.size && at >= f.size)) return NO;
        *p = (Piece){ at, f.size ? (uint32_t)MIN((int64_t)most, f.size - at) : most };
        at += p->length;
        return YES;
    } begin:^MGSftpReply *(Piece p) {
        NSMutableData *d = [NSMutableData dataWithData:handle];
        Put64(d, (uint64_t)p.at);
        Put32(d, p.length);
        return [self start:READ with:d more:NULL length:0 came:nil];
    } end:^NSInteger(Piece *p, MGSftpReply *answer) {
        if (answer->type == DATA) {
            Reader r = { answer->body.bytes, (const uint8_t *)answer->body.bytes + answer->body.length, NO };
            NSData *bytes = GetData(&r);
            if (r.bad || !bytes.length || bytes.length > p->length) return MGSftpFailure;
            for (size_t done = 0; done < bytes.length;) {
                ssize_t n = pwrite(file, (const char *)bytes.bytes + done, bytes.length - done, p->at + (off_t)done);
                if (n < 0 && errno == EINTR) continue;
                if (n <= 0) { local = errno ?: EIO; return MGSftpFailure; }
                done += (size_t)n;
            }
            p->length = (uint32_t)bytes.length;
            return 0;
        }
        NSInteger c = CodeOf(answer, NULL);
        if (c != 1) return c ?: MGSftpFailure;
        ended = YES;
        p->length = 0;
        return -1;      // the end of the file
    } moved:moved from:offset reached:&whole];
    if (code == -1) code = 0;
    if (reached) *reached = whole;
    BOOL changed = NO;
    if (!code) {
        MGSftpFacts now = {0};
        a = [self ask:FSTAT with:handle];
        if (a->type == ATTRS) { Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO }; now = GetFacts(&r); }
        changed = (now.hasSize && now.size && now.size != whole) || (now.hasTime && now.modified != f.modified);
    }
    [self start:CLOSE with:handle more:NULL length:0 came:nil];
    if (local) FAIL(MGPosixError(local, path));
    if (changed) FAIL(([NSError errorWithDomain:MGSftpDomain code:MGSftpFailure userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:L(@"%@ has changed while it was being copied."), path.lastPathComponent] }]));
    if (code) FAIL(MGSftpProblem(code, path, nil));
    return YES;
}

- (NSData *)start:(NSString *)path length:(NSUInteger)length error:(NSError **)error {
    NSData *handle = [self opened:path how:ReadIt mode:0 error:error];
    if (!handle) return nil;
    NSMutableData *all = [NSMutableData data];
    NSInteger code = 0;
    while (all.length < length && !code) {
        NSMutableData *d = [NSMutableData dataWithData:handle];
        Put64(d, all.length);
        Put32(d, (uint32_t)MIN(length - all.length, _most));
        MGSftpReply *a = [self ask:READ with:d];
        if (a->type != DATA) { code = CodeOf(a, NULL) ?: MGSftpFailure; break; }
        Reader r = { a->body.bytes, (const uint8_t *)a->body.bytes + a->body.length, NO };
        NSData *piece = GetData(&r);
        if (!piece.length) break;
        [all appendData:piece];
    }
    [self start:CLOSE with:handle more:NULL length:0 came:nil];
    if (code > 1) NOTHING(MGSftpProblem(code, path, nil));
    return all;
}

- (BOOL)send:(int)file into:(NSData *)handle path:(NSString *)path from:(int64_t)offset moved:(BOOL (^)(int64_t))moved reached:(int64_t *)reached error:(NSError **)error {
    struct stat st;
    if (fstat(file, &st)) FAIL(MGPosixError(errno, path));
    __block int64_t at = offset;
    __block int local = 0;
    __block NSString *said;
    uint32_t most = (uint32_t)_most;
    NSMutableData *buffer = [NSMutableData dataWithLength:most];
    NSInteger code = [self pieces:^BOOL(Piece *p) {
        if (at >= st.st_size || local) return NO;
        *p = (Piece){ at, (uint32_t)MIN((int64_t)most, st.st_size - at) };
        at += p->length;
        return YES;
    } begin:^MGSftpReply *(Piece p) {
        ssize_t n;
        while ((n = pread(file, buffer.mutableBytes, p.length, p.at)) < 0 && errno == EINTR);
        if (n != (ssize_t)p.length) {   // unreadable, or it became shorter meanwhile
            local = n < 0 ? errno : EIO;
            MGSftpReply *none = [MGSftpReply new];
            none->came = dispatch_semaphore_create(1);
            none->type = Lost;
            return none;
        }
        NSMutableData *d = [NSMutableData dataWithData:handle];
        Put64(d, (uint64_t)p.at);
        Put32(d, p.length);
        return [self start:WRITE with:d more:buffer.bytes length:p.length came:nil];
    } end:^NSInteger(Piece *p, MGSftpReply *answer) { return CodeOf(answer, &said) ?: answer->type == STATUS ? CodeOf(answer, NULL) : MGSftpFailure; } moved:moved from:offset reached:reached];
    if (local) FAIL(MGPosixError(local, path));
    if (code) FAIL(MGSftpProblem(code, path, said));
    return YES;
}

- (BOOL)write:(int)file to:(NSString *)path from:(int64_t)offset moved:(BOOL (^)(int64_t))moved reached:(int64_t *)reached error:(NSError **)error {
    if (reached) *reached = offset;
    NSData *handle = [self opened:path how:WriteIt | (offset ? 0 : Create | Exclusive) mode:offset ? 0 : 0600 error:error];
    if (!handle) return NO;
    BOOL good = [self send:file into:handle path:path from:offset moved:moved reached:reached error:error];
    MGSftpReply *closed = [self ask:CLOSE with:handle];
    return good && [self done:closed path:path taken:nil folder:nil error:error];   // a full disk may tell it only here
}

- (BOOL)overwrite:(NSString *)path with:(int)file moved:(BOOL (^)(int64_t))moved error:(NSError **)error {
    NSData *handle = [self opened:path how:WriteIt | Empty | Create mode:0 error:error];
    if (!handle) return NO;
    BOOL good = [self send:file into:handle path:path from:0 moved:moved reached:NULL error:error];
    MGSftpReply *closed = [self ask:CLOSE with:handle];
    return good && [self done:closed path:path taken:nil folder:nil error:error];
}

- (BOOL)copy:(NSString *)from to:(NSString *)to size:(int64_t)size moved:(BOOL (^)(int64_t))moved error:(NSError **)error {
    NSData *source = [self opened:from how:ReadIt mode:0 error:error], *target = source ? [self opened:to how:WriteIt | Create | Exclusive mode:0600 error:error] : nil;
    if (!target) { if (source) [self ask:CLOSE with:source]; return NO; }
    // In large pieces, so that it can be stopped.
    const int64_t portion = 64 << 20;
    NSInteger code = 0;
    NSString *said;
    for (int64_t at = 0; at < size && !code; at += portion) {
        NSMutableData *d = [NSMutableData data];
        PutText(d, "copy-data");
        [d appendData:source];
        Put64(d, (uint64_t)at);
        Put64(d, (uint64_t)MIN(portion, size - at));
        [d appendData:target];
        Put64(d, (uint64_t)at);
        code = CodeOf([self ask:EXTENDED with:d], &said);
        if (!code && !moved(MIN(portion, size - at))) code = MGSftpCancelled;
    }
    [self ask:CLOSE with:source];
    MGSftpReply *closed = [self ask:CLOSE with:target];
    if (!code) code = CodeOf(closed, &said);
    if (code) FAIL(MGSftpProblem(code, from, said));
    return YES;
}
@end
