#import "MGSsh.h"
#import "MGProcess.h"
#import "MGFileOps.h"
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/un.h>
#import <sys/wait.h>

#define Variable "MG_SSH_QUESTIONS"   // the socket that takes the questions

#pragma mark The helper

static BOOL Address(const char *path, struct sockaddr_un *a) {
    *a = (struct sockaddr_un){ .sun_family = AF_UNIX };
    return strlcpy(a->sun_path, path, sizeof a->sun_path) < sizeof a->sun_path;
}

static BOOL WriteAll(int fd, const char *bytes, size_t length) {
    for (ssize_t n; length; bytes += n, length -= (size_t)n) if ((n = write(fd, bytes, length)) < 0) { if (errno == EINTR) { n = 0; continue; } return NO; }
    return YES;
}

BOOL MGSshHelper(int count, const char **arguments, int *status) {
    const char *path = getenv(Variable), *hint = getenv("SSH_ASKPASS_PROMPT");
    if (!path || count != 2) return NO;
    *status = 0;
    if (hint && !strcmp(hint, "none")) return YES;   // only news, such as "touch the key"
    *status = 1;
    signal(SIGPIPE, SIG_IGN);
    struct sockaddr_un a;
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0 || !Address(path, &a) || connect(fd, (struct sockaddr *)&a, sizeof a) || !WriteAll(fd, arguments[1], strlen(arguments[1])) || shutdown(fd, SHUT_WR)) return YES;
    // A "+" and the answer; nothing when it was refused.
    char buffer[4096];
    size_t have = 0;
    for (ssize_t n; have < sizeof buffer && (n = read(fd, buffer + have, sizeof buffer - have)) > 0;) have += (size_t)n;
    if (have && buffer[0] == '+' && WriteAll(1, buffer + 1, have - 1) && WriteAll(1, "\n", 1)) *status = 0;
    memset_s(buffer, sizeof buffer, 0, sizeof buffer);
    return YES;
}

#pragma mark Questions

static NSString *Match(NSString *pattern, NSString *text) {
    NSRegularExpression *e = [NSRegularExpression regularExpressionWithPattern:pattern options:NSRegularExpressionDotMatchesLineSeparators error:nil];
    NSTextCheckingResult *m = [e firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    return m && [m rangeAtIndex:1].length ? [text substringWithRange:[m rangeAtIndex:1]] : nil;
}

@implementation MGQuestion { void (^_answered)(NSString *); void (^_over)(void); BOOL _done; }

- (instancetype)initWithText:(NSString *)text {
    if (!(self = [super init])) return nil;
    _text = [text copy];
    NSString *plain = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    // A question about a server comes first: nothing in it may be taken for a question about a password.
    if ([text containsString:@"(yes/no"]) {
        _kind = MGAsksHostKey;
        _fingerprint = Match(@"key fingerprint is:?\\s+(\\S+?)\\.?\\s", text);
        _keyType = Match(@"(\\S+) key fingerprint is", text);
        _host = Match(@"host '\\[?([^'\\] ]+)", text);
    } else if ([text hasPrefix:@"Enter passphrase for key '"]) {
        _kind = MGAsksPassphrase;
        NSString *path = Match(@"for key '(.*?)(?:'[^']*)?$", text);
        _key = [path componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/\\"]].lastObject;
    } else {
        if ([plain hasSuffix:@"password:"] && ![plain hasSuffix:@"new password:"]) _kind = MGAsksPassword;
        _host = Match(@"^\\(?[^\\s()]*@([^\\s()']+)", text);
    }
    return self;
}

- (instancetype)initWithCertificate:(NSString *)fingerprint of:(NSString *)host text:(NSString *)text changed:(BOOL)changed {
    if (!(self = [super init])) return nil;
    _kind = MGAsksCertificate;
    _text = [text copy];
    _fingerprint = [fingerprint copy];
    _host = [host copy];
    _changed = changed;
    return self;
}

- (instancetype)initWithText:(NSString *)text answered:(void (^)(NSString *))answered {
    if ((self = [self initWithText:text])) [self onAnswer:answered];
    return self;
}

- (void)onAnswer:(void (^)(NSString *))answered { @synchronized (self) { _answered = [answered copy]; } }

- (void)answer:(NSString *)answer {
    void (^answered)(NSString *), (^over)(void);
    @synchronized (self) {
        if (_done) return;
        _done = YES;
        answered = _answered;
        over = _over;
        _answered = nil;
        _over = nil;
    }
    if (answered) answered(answer);
    if (over) over();
}

- (void (^)(void))over { @synchronized (self) { return _over; } }
- (void)setOver:(void (^)(void))over {
    @synchronized (self) { if (!_done) { _over = [over copy]; return; } }
    if (over) over();
}
@end

MGSshEnd MGSshEndOf(NSString *errors) {
    if ([errors containsString:@"REMOTE HOST IDENTIFICATION HAS CHANGED"]) return MGSshChangedKey;
    if ([errors containsString:@"Host key verification failed"]) return MGSshRefusedByUser;
    if ([errors containsString:@"Permission denied"] || [errors containsString:@"Too many authentication failures"]) return MGSshWrongLogin;
    if ([errors containsString:@"subsystem request failed"] || [errors containsString:@"sftp-server"]) return MGSshNoSftp;
    return MGSshNoAnswer;
}

#pragma mark ssh

@implementation MGSsh {
    pid_t _process;
    int _door;                              // takes the questions
    NSString *_folder;
    NSMutableData *_said;
    dispatch_group_t _ending;               // until ssh has ended and has said everything
    NSMutableArray<MGQuestion *> *_open;    // nobody has answered them yet
    BOOL _closed;
}

static NSString *tool;
static NSArray<NSString *> *extra;
+ (NSString *)terminalFor:(NSString *)host user:(NSString *)user port:(NSInteger)port folder:(NSString *)folder {
    NSMutableArray<NSString *> *words = [NSMutableArray arrayWithObjects:@"ssh", @"-t", @"-oRemoteCommand=none", nil];
    if (port && port != 22) [words addObjectsFromArray:@[@"-p", @(port).stringValue]];
    NSString *there = [NSString stringWithFormat:@"cd %@ && exec \"$SHELL\" -l", [MGProcess quote:folder]];
    [words addObjectsFromArray:@[@"--", [MGProcess quote:user.length ? [NSString stringWithFormat:@"%@@%@", user, host] : host], [MGProcess quote:there]]];
    return [words componentsJoinedByString:@" "];
}
+ (NSString *)tool { return tool ?: @"/usr/bin/ssh"; }
+ (void)setTool:(NSString *)path { tool = [path copy]; }
+ (NSArray<NSString *> *)extra { return extra ?: @[]; }
+ (void)setExtra:(NSArray<NSString *> *)arguments { extra = [arguments copy]; }

/// A socket in a folder that only this user can enter.
static int OpenDoor(NSString **folder, NSString **path) {
    // The address of a socket has room for 103 bytes; the usual folder takes about 50 of them.
    for (NSString *place in @[NSTemporaryDirectory(), @"/tmp/"]) {
        char name[PATH_MAX];
        snprintf(name, sizeof name, "%s/margib.XXXXXXXXXX", place.stringByStandardizingPath.fileSystemRepresentation);
        if (!mkdtemp(name)) continue;
        *folder = @(name);
        *path = [*folder stringByAppendingPathComponent:@"q"];
        struct sockaddr_un a;
        int fd = Address((*path).fileSystemRepresentation, &a) ? socket(AF_UNIX, SOCK_STREAM, 0) : -1;
        if (fd >= 0) {
            fcntl(fd, F_SETFD, FD_CLOEXEC);
            if (!bind(fd, (struct sockaddr *)&a, sizeof a) && !listen(fd, 4)) return fd;
            close(fd);
            unlink((*path).fileSystemRepresentation);
        }
        rmdir(name);
    }
    return -1;
}

+ (instancetype)connect:(NSString *)host user:(NSString *)user port:(NSInteger)port shell:(BOOL)shell ask:(void (^)(MGQuestion *))ask error:(NSError **)error {
    MGSsh *s = [self new];
    NSString *folder, *path;
    s->_said = [NSMutableData data];
    s->_open = [NSMutableArray array];
    s->_ending = dispatch_group_create();
    s->_file = -1;
    int ours[2], says[2];
    if ((s->_door = OpenDoor(&folder, &path)) < 0) { if (error) *error = MGPosixError(errno, nil); return nil; }
    s->_folder = folder;
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, ours)) { if (error) *error = MGPosixError(errno, nil); [s connected]; return nil; }
    if (pipe(says)) { if (error) *error = MGPosixError(errno, nil); close(ours[0]); close(ours[1]); [s connected]; return nil; }
    for (int i = 0; i < 2; i++) {
        int room = 1 << 20, yes = 1;
        setsockopt(ours[i], SOL_SOCKET, SO_SNDBUF, &room, sizeof room);
        setsockopt(ours[i], SOL_SOCKET, SO_RCVBUF, &room, sizeof room);
        setsockopt(ours[i], SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
        fcntl(ours[i], F_SETFD, FD_CLOEXEC);
        fcntl(says[i], F_SETFD, FD_CLOEXEC);
    }
    s->_file = ours[0];

    NSMutableArray<NSString *> *words = [@[@"ssh"] mutableCopy];
    // Three tries are for the passphrase of a key. MGSftp sees to it that a password is sent only once. Nothing from the settings of the user may turn this into something else than files.
    for (NSString *o in @[@"NumberOfPasswordPrompts=3", @"ConnectTimeout=10", @"ServerAliveInterval=15", @"ServerAliveCountMax=2", @"StrictHostKeyChecking=ask", @"RemoteCommand=none",
                          @"ForwardAgent=no", @"ForwardX11=no", @"PermitLocalCommand=no", @"ClearAllForwardings=yes"]) [words addObject:[@"-o" stringByAppendingString:o]];
    [words addObjectsFromArray:self.extra];
    if (port && port != 22) [words addObjectsFromArray:@[@"-p", @(port).stringValue]];   // the usual one is left to the settings of ssh
    [words addObjectsFromArray:@[shell ? @"-T" : @"-s", @"--", user.length ? [NSString stringWithFormat:@"%@@%@", user, host] : host, shell ? @"exec /bin/sh" : @"sftp"]];
    NSMutableDictionary<NSString *, NSString *> *variables = [NSProcessInfo.processInfo.environment mutableCopy];
    variables[@"SSH_ASKPASS"] = NSBundle.mainBundle.executablePath;
    variables[@"SSH_ASKPASS_REQUIRE"] = @"force";
    variables[@"DISPLAY"] = variables[@"DISPLAY"] ?: @":0";
    variables[@Variable] = path;
    char **argv = calloc(words.count + 1, sizeof *argv), **envp = calloc(variables.count + 1, sizeof *envp);
    NSUInteger n = 0;
    for (NSString *w in words) argv[n++] = strdup(w.UTF8String);
    n = 0;
    for (NSString *k in variables) envp[n++] = strdup([NSString stringWithFormat:@"%@=%@", k, variables[k]].UTF8String);

    posix_spawn_file_actions_t files;
    posix_spawnattr_t how;
    posix_spawn_file_actions_init(&files);
    posix_spawn_file_actions_adddup2(&files, ours[1], 0);
    posix_spawn_file_actions_adddup2(&files, ours[1], 1);
    posix_spawn_file_actions_adddup2(&files, says[1], 2);
    posix_spawnattr_init(&how);
    sigset_t none, usual;
    sigemptyset(&none);
    sigfillset(&usual);
    posix_spawnattr_setsigmask(&how, &none);
    posix_spawnattr_setsigdefault(&how, &usual);
    // A session of its own: no terminal to ask in, and one group with everything that ssh starts.
    posix_spawnattr_setflags(&how, POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);
    int code = posix_spawn(&s->_process, self.tool.fileSystemRepresentation, &files, &how, argv, envp);
    posix_spawn_file_actions_destroy(&files);
    posix_spawnattr_destroy(&how);
    for (char **p = argv; *p; p++) free(*p);
    for (char **p = envp; *p; p++) free(*p);
    free(argv);
    free(envp);
    close(ours[1]);
    close(says[1]);
    if (code) {
        if (error) *error = MGPosixError(code, self.tool);
        s->_process = 0;
        close(says[0]);
        [s close];
        return nil;
    }

    dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
    int listens = says[0];
    dispatch_group_async(s->_ending, queue, ^{
        char buffer[4096];
        for (ssize_t got; (got = read(listens, buffer, sizeof buffer)) > 0;) @synchronized (s->_said) { if (s->_said.length < 1 << 16) [s->_said appendBytes:buffer length:(NSUInteger)got]; }
        close(listens);
    });
    dispatch_group_async(s->_ending, queue, ^{
        while (waitpid(s->_process, NULL, 0) < 0 && errno == EINTR);
        @synchronized (s) { s->_process = 0; }
        [s withdraw];
    });
    int door = s->_door;
    __weak MGSsh *me = s;
    dispatch_async(queue, ^{
        for (int fd; (fd = accept(door, NULL, NULL)) >= 0;) {
            uid_t who;
            gid_t group;
            if (getpeereid(fd, &who, &group) || who != getuid()) { close(fd); continue; }
            fcntl(fd, F_SETFD, FD_CLOEXEC);
            dispatch_async(queue, ^{ [me take:fd ask:ask]; });
        }
    });
    return s;
}

- (void)take:(int)fd ask:(void (^)(MGQuestion *))ask {
    int yes = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof yes);
    NSMutableData *text = [NSMutableData data];
    char buffer[4096];
    for (ssize_t n; text.length < 1 << 16 && (n = read(fd, buffer, sizeof buffer)) > 0;) [text appendBytes:buffer length:(NSUInteger)n];
    __weak MGSsh *me = self;
    __block __weak MGQuestion *asked;
    MGQuestion *q = [[MGQuestion alloc] initWithText:[[NSString alloc] initWithData:text encoding:NSUTF8StringEncoding] ?: @"" answered:^(NSString *answer) {
        if (answer) {
            const char *bytes = [@"+" stringByAppendingString:answer].UTF8String;
            WriteAll(fd, bytes, strlen(bytes));
        }
        close(fd);
        MGSsh *s = me;
        MGQuestion *done = asked;
        if (s && done) @synchronized (s->_open) { [s->_open removeObject:done]; }
    }];
    asked = q;
    BOOL closed;
    @synchronized (_open) { closed = _closed; if (!closed) [_open addObject:q]; }
    if (closed) [q answer:nil]; else ask(q);
}

- (void)withdraw {
    NSArray<MGQuestion *> *left;
    @synchronized (_open) { _closed = YES; left = _open.copy; }
    for (MGQuestion *q in left) [q answer:nil];
}

- (void)connected {
    @synchronized (self) {
        if (!_folder) return;
        shutdown(_door, SHUT_RDWR);
        close(_door);
        unlink([_folder stringByAppendingPathComponent:@"q"].fileSystemRepresentation);
        rmdir(_folder.fileSystemRepresentation);
        _folder = nil;
    }
}

- (NSString *)errors {
    dispatch_group_wait(_ending, dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC));
    @synchronized (_said) { return [[NSString alloc] initWithData:_said encoding:NSUTF8StringEncoding] ?: [[NSString alloc] initWithData:_said encoding:NSISOLatin1StringEncoding]; }
}

- (void)close {
    [self connected];
    @synchronized (self) {
        if (_process > 0) { kill(-_process, SIGCONT); kill(-_process, SIGTERM); }
        if (_file >= 0) shutdown(_file, SHUT_RDWR);   // whoever reads from it wakes up
    }
    [self withdraw];
}

- (void)dealloc {
    [self close];
    if (_file >= 0) close(_file);
}

+ (NSString *)realNameOf:(NSString *)host {
    NSTask *task = [NSTask new];
    NSPipe *out = [NSPipe pipe];
    task.executableURL = [NSURL fileURLWithPath:self.tool];
    task.arguments = [[@[@"-G"] arrayByAddingObjectsFromArray:self.extra] arrayByAddingObjectsFromArray:@[@"--", host]];
    task.standardOutput = out;
    task.standardError = task.standardInput = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:nil]) return host;
    NSData *data = [out.fileHandleForReading readDataToEndOfFileAndReturnError:nil];
    [task waitUntilExit];
    return Match(@"(?:^|\n)hostname (\\S+)", [[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding] ?: @"") ?: host;
}
@end
