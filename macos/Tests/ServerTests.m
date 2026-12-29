// Tests of servers. Never a real one: the sshd of macOS on this Mac, with keys, settings and folders of the test's own.
//   ./build.sh test-servers
#import "MGFileOps.h"
#import "MGSftp.h"
#import <arpa/inet.h>
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/wait.h>
#include "Checks.inc"

extern char **environ;
static NSString *In(NSString *folder, NSString *name) { return [folder stringByAppendingPathComponent:name]; }
static NSString *Text(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; }
static void Put(NSString *path, NSString *text) { [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil]; }
static double Now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
static int Run(NSArray<NSString *> *words) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:words[0]];
    t.arguments = [words subarrayWithRange:NSMakeRange(1, words.count - 1)];
    t.standardOutput = t.standardError = NSFileHandle.fileHandleWithNullDevice;
    if (![t launchAndReturnError:nil]) return -1;
    [t waitUntilExit];
    return t.terminationStatus;
}

#pragma mark A server

static NSMutableArray<NSNumber *> *served;   // every connection has a process

/// Each connection gets an sshd of its own, so nothing goes on running after the test. Returns the port.
static int Serve(NSString *key) {
    NSString *settings = In(root, [key stringByAppendingString:@".conf"]);
    Put(settings, [NSString stringWithFormat:@"HostKey %@\nAuthorizedKeysFile %@\nStrictModes no\nUsePAM no\nPidFile none\nPasswordAuthentication no\nKbdInteractiveAuthentication no\nSubsystem sftp /usr/libexec/sftp-server\n", In(root, key), In(root, @"allowed")]);
    int door = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t length = sizeof a;
    if (bind(door, (struct sockaddr *)&a, sizeof a) || listen(door, 32)) abort();
    getsockname(door, (struct sockaddr *)&a, &length);
    fcntl(door, F_SETFD, FD_CLOEXEC);
    [NSThread detachNewThreadWithBlock:^{
        for (int fd; (fd = accept(door, NULL, NULL)) >= 0; close(fd)) {
            posix_spawn_file_actions_t files;
            posix_spawnattr_t how;
            posix_spawn_file_actions_init(&files);
            posix_spawn_file_actions_adddup2(&files, fd, 0);
            posix_spawn_file_actions_adddup2(&files, fd, 1);
            posix_spawn_file_actions_addopen(&files, 2, "/dev/null", O_WRONLY, 0);
            posix_spawnattr_init(&how);
            posix_spawnattr_setflags(&how, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP);
            char *words[] = { "/usr/sbin/sshd", "-i", "-f", strdup(settings.fileSystemRepresentation), NULL };
            pid_t p;
            if (!posix_spawn(&p, words[0], &files, &how, words, environ)) @synchronized (served) { [served addObject:@(p)]; }
            free(words[3]);
        }
    }];
    return ntohs(a.sin_port);
}
static void Cut(void) {   // as when the cable is pulled
    @synchronized (served) { for (NSNumber *p in served) kill(-p.intValue, SIGKILL); [served removeAllObjects]; }
}

/// The settings of the user are never read or written: own files for everything.
static void Use(NSString *known, NSString *key) {
    MGSsh.extra = @[@"-F", @"/dev/null", @"-o", [@"UserKnownHostsFile=" stringByAppendingString:In(root, known)], @"-o", @"GlobalKnownHostsFile=/dev/null", @"-o", @"IdentitiesOnly=yes", @"-o", @"IdentityAgent=none",
                    @"-i", In(root, key)];
}

static void (^const Yes)(MGQuestion *) = ^(MGQuestion *q) { [q answer:q.kind == MGAsksHostKey ? @"yes" : nil]; };
static MGSftp *Connect(int port, void (^ask)(MGQuestion *), NSError **error) { return [MGSftp connect:@"127.0.0.1" user:NSUserName() port:port password:nil ask:ask cancelled:nil error:error]; }

#pragma mark Tests

static void TestPrompts(const char *path) {
    NSDictionary *all = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(path)] options:0 error:nil];
    NSArray *kinds = @[@"other", @"hostkey", @"passphrase", @"password"];
    CHECK([all[@"prompts"] count] > 5, "no cases");
    for (NSDictionary *c in all[@"prompts"]) {
        MGQuestion *q = [[MGQuestion alloc] initWithText:c[@"text"]];
        CHECK(kinds[(NSUInteger)q.kind] == c[@"kind"] || [kinds[(NSUInteger)q.kind] isEqual:c[@"kind"]], "%@ instead of %@: %@", [kinds[(NSUInteger)q.kind] description], [c[@"kind"] description], [c[@"text"] description]);
        if (c[@"fingerprint"]) CHECK([q.fingerprint isEqual:c[@"fingerprint"]], "%@", q.fingerprint);
        if (c[@"keyType"]) CHECK([q.keyType isEqual:c[@"keyType"]], "%@", q.keyType);
    }
    NSDictionary *ends = @{ @"changed": @(MGSshChangedKey), @"changedkey": @(MGSshChangedKey), @"hostkey-changed": @(MGSshChangedKey) };
    for (NSDictionary *c in all[@"ends"] ?: @[]) if (ends[c[@"kind"]]) CHECK(MGSshEndOf(c[@"text"]) == [ends[c[@"kind"]] integerValue], "%@", [c[@"text"] description]);
}

static void TestSigningIn(int port, int other) {
    Use(@"known", @"user");
    NSError *e;
    __block int asked = 0;
    __block NSString *print, *type;
    MGSftp *s = Connect(port, ^(MGQuestion *q) { asked++; print = q.fingerprint; type = q.keyType; [q answer:nil]; }, &e);
    CHECK(!s && e.code == MGSftpCancelled && asked == 1, "%d %@", asked, e.description);
    CHECK([print hasPrefix:@"SHA256:"] && [type isEqualToString:@"ED25519"], "%@ %@", print, type);
    CHECK(!Text(In(root, @"known")).length, "a refused key was kept");
    s = Connect(port, Yes, &e);
    CHECK(s.stands, "%@", e.description);
    asked = 0;
    CHECK(Connect(port, ^(MGQuestion *q) { asked++; [q answer:nil]; }, &e).stands && !asked, "a known server asks again");

    // Another key at the same address
    NSString *known = Text(In(root, @"known"));
    Put(In(root, @"swapped"), [known stringByReplacingOccurrencesOfString:@(port).stringValue withString:@(other).stringValue]);
    Use(@"swapped", @"user");
    CHECK(!Connect(other, ^(MGQuestion *q) { asked++; [q answer:@"yes"]; }, &e) && e.code == MGSftpChangedKey && !asked, "%@", e.description);

    Use(@"known", @"stranger");
    CHECK(!Connect(port, Yes, &e) && e.code == MGSftpWrongLogin, "%@", e.description);
    // A key with a passphrase: a wrong one, then the right one
    Use(@"known", @"locked");
    __block NSString *key;
    s = Connect(port, ^(MGQuestion *q) { asked++; key = q.key; [q answer:q.kind != MGAsksPassphrase ? nil : asked == 1 ? @"wrong" : @"it's \"locked\""]; }, &e);
    CHECK(s.stands && asked == 2 && [key isEqualToString:@"locked"], "%d %@ %@", asked, key, e.description);

    Use(@"known", @"user");
    CHECK(!Connect(1, Yes, &e) && e.code == MGSftpNoServer && [e.localizedDescription containsString:@"refused"], "%@", e.description);
    // A question that nobody answers can be left
    Use(@"empty", @"user");
    __block BOOL over = NO;
    double t = Now();
    __block MGQuestion *open;
    s = [MGSftp connect:@"127.0.0.1" user:NSUserName() port:port password:nil ask:^(MGQuestion *q) { open = q; q.over = ^{ over = YES; }; } cancelled:^BOOL { return Now() - t > 0.5; } error:&e];
    CHECK(!s && e.code == MGSftpCancelled && Now() - t < 2 && over, "%.1f s %d", Now() - t, over);
    Use(@"known", @"user");
}

/// A program in the place of ssh: it asks as ssh does, and then hands over to the sftp-server of macOS.
static void TestPasswords(void) {
    NSString *fake = In(root, @"fake");
    Put(fake, [NSString stringWithFormat:@"#!/bin/sh\necho \"$@\" > '%1$@/words'\nenv > '%1$@/variables'\n[ -z \"$JUMP\" ] || { a=$(\"$SSH_ASKPASS\" \"me@jump.example's password: \") || exit 255; echo \"$a\" > '%1$@/jump'; }\n"
        "for i in 1 2; do a=$(\"$SSH_ASKPASS\" \"me@files.example's password: \") || break; echo x >> '%1$@/tries'; [ \"$a\" = 'sł0wo \"$x' ] && exec /usr/libexec/sftp-server; done\necho 'me@files.example: Permission denied (password).' >&2\nexit 255\n", root]);
    chmod(fake.fileSystemRepresentation, 0755);
    MGSsh.tool = fake;
    NSError *e;
    __block int asked = 0;
    NSString *right = @"sł0wo \"$x";
    MGSftp *(^go)(NSString *, NSString *) = ^(NSString *kept, NSString *typed) {
        asked = 0;
        unlink(In(root, @"tries").fileSystemRepresentation);
        return [MGSftp connect:@"files.example" user:@"me" port:0 password:kept ask:^(MGQuestion *q) { asked++; [q answer:[q.host isEqualToString:@"jump.example"] ? @"j" : typed]; } cancelled:nil error:nil];
    };
    MGSftp *s = go(right, nil);
    CHECK(s.stands && !asked && !s.password, "%d", asked);
    NSString *seen = [Text(In(root, @"words")) stringByAppendingString:Text(In(root, @"variables"))];
    CHECK(![seen containsString:@"sł0wo"], "the password can be seen");
    s = go(nil, right);
    CHECK(s.stands && asked == 1 && [s.password isEqualToString:right], "%d %@", asked, s.password);
    s = [MGSftp connect:@"files.example" user:@"me" port:0 password:@"old" ask:^(MGQuestion *q) { [q answer:nil]; } cancelled:nil error:&e];
    CHECK(!s && e.code == MGSftpWrongLogin, "%@", e.description);
    unlink(In(root, @"tries").fileSystemRepresentation);
    s = [MGSftp connect:@"files.example" user:@"me" port:0 password:nil ask:^(MGQuestion *q) { [q answer:nil]; } cancelled:nil error:&e];
    CHECK(!s && e.code == MGSftpCancelled && !Text(In(root, @"tries")), "%@", e.description);
    s = go(@"old", right);
    CHECK(!s && !asked && Text(In(root, @"tries")).length == 2, "a wrong password was sent %lu times", Text(In(root, @"tries")).length / 2);
    setenv("JUMP", "1", 1);
    s = go(right, nil);
    CHECK(s.stands && asked == 1 && [Text(In(root, @"jump")) isEqualToString:@"j\n"], "the server on the way got %@", Text(In(root, @"jump")));
    unsetenv("JUMP");
    // Something that is no SFTP
    Put(fake, @"#!/bin/sh\necho 'Welcome to this server, please enjoy'\nsleep 5\n");
    double t = Now();
    CHECK(!go(nil, nil) && Now() - t < 4, "%.1f s", Now() - t);
    MGSsh.tool = nil;
}

static NSArray<MGItem *> *List(MGSftp *s, NSString *path, NSError **error) {
    NSMutableArray<MGItem *> *all = [NSMutableArray array];
    if (![s list:path part:^(NSArray<MGItem *> *items) { [all addObjectsFromArray:items]; } cancelled:nil error:error]) return nil;
    return [all sortedArrayUsingComparator:^(MGItem *a, MGItem *b) { return [a->name compare:b->name options:NSLiteralSearch]; }];
}

static void TestFolders(MGSftp *s) {
    NSError *e;
    NSString *f = In(root, @"tree ü");
    CHECK([s makeFolder:f error:&e], "%@", e.description);
    CHECK(![s makeFolder:f error:&e] && e.code == MGSftpExists, "%@", e.description);
    CHECK([s makeFile:In(f, @"zażółć 'x' \"y\" $z.txt") error:&e], "%@", e.description);
    CHECK(![s makeFile:In(f, @"zażółć 'x' \"y\" $z.txt") error:&e] && e.code == MGSftpExists, "%@", e.description);
    [s makeFolder:In(f, @"inside") error:nil];
    symlink("inside", In(f, @"to folder").fileSystemRepresentation);
    symlink("nowhere", In(f, @"to nothing").fileSystemRepresentation);
    Put(In(f, @".hidden"), @"1234567");
    chmod(In(f, @".hidden").fileSystemRepresentation, 0444);
    NSArray<MGItem *> *all = List(s, f, &e);
    CHECK(all.count == 5, "%lu %@", all.count, e.description);
    if (all.count == 5) {
        CHECK([all[0]->name isEqualToString:@".hidden"] && all[0]->size == 7 && (all[0]->attributes & MGAttrHidden) && (all[0]->attributes & MGAttrReadOnly), "hidden");
        CHECK(all[1]->isFolder && !(all[1]->attributes & MGAttrLink), "folder");
        CHECK(all[2]->isFolder && (all[2]->attributes & MGAttrLink) && !all[2]->broken, "link to a folder");
        CHECK(!all[3]->isFolder && (all[3]->attributes & MGAttrLink) && all[3]->broken, "broken link");
        CHECK(fabs(all[4]->modified - NSDate.date.timeIntervalSince1970) < 5, "date");
    }
    CHECK(![s removeFolder:f error:&e] && e.code == MGSftpNotEmpty, "%@", e.description);
    CHECK(![s rename:In(f, @".hidden") to:In(f, @"inside") error:&e] && e.code == MGSftpExists, "%@", e.description);
    CHECK([s rename:In(f, @".hidden") to:In(f, @"Shown") error:&e] && [s rename:In(f, @"Shown") to:In(f, @"shown") error:&e], "%@", e.description);
    CHECK([s removeFile:In(f, @"to folder") error:&e] && [MGFileOps isFolder:In(f, @"inside")], "the folder behind a link is gone");
    CHECK(!List(s, In(f, @"none"), &e) && e.code == MGSftpMissing, "%@", e.description);
    chmod(In(f, @"inside").fileSystemRepresentation, 0);
    CHECK(!List(s, In(f, @"inside"), &e) && e.code == MGSftpRefused, "%@", e.description);
    chmod(In(f, @"inside").fileSystemRepresentation, 0755);
    CHECK([[s realPath:@"." error:nil] hasPrefix:@"/"], "home");
    CHECK([s freeAt:f] > 1 << 20, "%lld", [s freeAt:f]);
    CHECK([s set:In(f, @"shown") mode:0640 modified:1000000000 error:&e], "%@", e.description);
    struct stat st;
    stat(In(f, @"shown").fileSystemRepresentation, &st);
    CHECK((st.st_mode & 0777) == 0640 && st.st_mtime == 1000000000, "%o", st.st_mode);

    NSString *many = In(root, @"many");
    mkdir(many.fileSystemRepresentation, 0755);
    for (int i = 0; i < 10000; i++) close(open([many stringByAppendingFormat:@"/file %05d.txt", i].fileSystemRepresentation, O_CREAT | O_WRONLY, 0644));
    double t = Now();
    __block double first = 0;
    __block NSUInteger n = 0;
    NSMutableSet *names = [NSMutableSet set];
    [s list:many part:^(NSArray<MGItem *> *items) { if (!first) first = Now() - t; n += items.count; for (MGItem *it in items) [names addObject:it->name]; } cancelled:nil error:&e];
    CHECK(n == 10000 && names.count == n, "%lu %lu", n, names.count);
    printf("10 000 names: the first after %.0f ms, all after %.0f ms\n", first * 1000, (Now() - t) * 1000);
    CHECK(![s list:many part:^(NSArray *items) {} cancelled:^BOOL { return YES; } error:&e] && e.code == MGSftpCancelled && List(s, f, nil).count == 4, "after stopping");
}

/// Names that are no text, or that lead somewhere else: a server that answers what it likes.
static void TestOddNames(void) {
    NSString *script = In(root, @"odd.py"), *fake = In(root, @"odd");
    Put(script, @"import sys,struct\n"
        "i,o=sys.stdin.buffer,sys.stdout.buffer\n"
        "s=lambda b:struct.pack('>I',len(b))+b\n"
        "def out(t,b): o.write(struct.pack('>IB',len(b)+1,t)+b); o.flush()\n"
        "names=[b'..',b'../up',b'/etc',b'',b'a\\0b',b'.',b'caf\\xe9.txt',b'caf\\xe8.txt',b'good']\n"
        "sent=False\n"
        "while True:\n"
        " h=i.read(4)\n"
        " if len(h)<4: break\n"
        " b=i.read(struct.unpack('>I',h)[0]); t=b[0]; n=b[1:5]\n"
        " if t==1: out(2,struct.pack('>I',3))\n"
        " elif t==11: out(102,n+s(b'h'))\n"
        " elif t==12:\n"
        "  if sent: out(101,n+struct.pack('>I',1)+s(b'')+s(b''))\n"
        "  else:\n"
        "   sent=True; out(104,n+struct.pack('>I',len(names))+b''.join(s(x)+s(x)+struct.pack('>I',0) for x in names))\n"
        " elif t==13: open(sys.argv[1],'ab').write(b[9:]+b'\\n'); out(101,n+struct.pack('>I',0)+s(b'')+s(b''))\n"
        " else: out(101,n+struct.pack('>I',8)+s(b'')+s(b''))\n");
    Put(fake, [NSString stringWithFormat:@"#!/bin/sh\nexec /usr/bin/python3 '%@' '%@'\n", script, In(root, @"removed")]);
    chmod(fake.fileSystemRepresentation, 0755);
    MGSsh.tool = fake;
    NSError *e;
    MGSftp *s = [MGSftp connect:@"x" user:nil port:0 password:nil ask:Yes cancelled:nil error:&e];
    MGSsh.tool = nil;
    CHECK(s.stands, "%@", e.description);
    NSArray<MGItem *> *all = List(s, @"/d", &e);
    CHECK(all.count == 3, "%@", [[all valueForKey:@"name"] description]);
    if (all.count != 3) return;
    CHECK([all[0]->name hasPrefix:@"caf\uFFFD.txt"] && ![all[0]->name isEqualToString:all[1]->name], "%@", all[0]->name);
    [s removeFile:all[0].path error:nil];
    [s removeFile:all[1].path error:nil];
    [s removeFile:In(all[0].path, @"in") error:nil];
    NSData *want = [NSData dataWithBytes:"/d/caf\xe9.txt\n/d/caf\xe8.txt\n/d/caf\xe9.txt/in\n" length:sizeof "/d/caf\xe9.txt\n/d/caf\xe8.txt\n/d/caf\xe9.txt/in\n" - 1];
    NSData *got = [NSData dataWithContentsOfFile:In(root, @"removed")];
    CHECK([got isEqual:want], "%@", got.description);
}

static void Noise(NSString *path, size_t length) {
    NSMutableData *d = [NSMutableData dataWithLength:length];
    arc4random_buf(d.mutableBytes, length);
    [d writeToFile:path atomically:NO];
}
static BOOL Same(NSString *a, NSString *b) { return [NSFileManager.defaultManager contentsEqualAtPath:a andPath:b]; }

static void TestContent(int port) {
    NSError *e;
    MGSftp *s = Connect(port, Yes, &e);
    NSString *f = In(root, @"content"), *big = In(f, @"big"), *there = In(f, @"there"), *back = In(f, @"back");
    mkdir(f.fileSystemRepresentation, 0755);
    BOOL (^on)(int64_t) = ^BOOL(int64_t n) { return YES; };
    for (NSNumber *size in @[@0, @1, @(s.most - 1), @(s.most), @(s.most * 3 + 7), @(60 << 20)]) {
        Noise(big, size.unsignedIntegerValue);
        unlink(there.fileSystemRepresentation);
        __block int64_t sum = 0;
        int64_t reached;
        int in = open(big.fileSystemRepresentation, O_RDONLY), out = open(back.fileSystemRepresentation, O_CREAT | O_TRUNC | O_RDWR, 0600);
        double t = Now();
        CHECK([s write:in to:there from:0 moved:^BOOL(int64_t n) { sum += n; return YES; } reached:&reached error:&e] && sum == size.longLongValue && reached == sum, "%lld %@", sum, e.description);
        double up = Now() - t;
        CHECK(Same(big, there), "up %@", size.stringValue);
        t = Now();
        CHECK([s read:there from:0 into:out moved:on reached:&reached error:&e] && reached == size.longLongValue, "%@", e.description);
        CHECK(Same(big, back), "down %@", size.stringValue);
        if (size.intValue > 1 << 25) printf("60 MB: up %.0f MB/s, down %.0f MB/s, %lu bytes at once\n", size.doubleValue / 1e6 / up, size.doubleValue / 1e6 / (Now() - t), s.most);
        CHECK(![s write:in to:there from:0 moved:on reached:NULL error:&e] && e.code == MGSftpExists, "written over a file");
        close(in);
        close(out);
    }
    struct stat st;
    stat(there.fileSystemRepresentation, &st);
    CHECK((st.st_mode & 0777) == 0600, "%o", st.st_mode);
    CHECK([[s start:there length:1000 error:&e] isEqual:[[NSData dataWithContentsOfFile:big] subdataWithRange:NSMakeRange(0, 1000)]], "%@", e.description);

    // In the place of another file, and straight into it
    Put(In(f, @"old"), @"old");
    CHECK(s.replaces && [s replace:In(f, @"old") by:there error:&e] && Same(In(f, @"old"), big) && access(there.fileSystemRepresentation, F_OK), "%@", e.description);
    chmod(In(f, @"old").fileSystemRepresentation, 0751);
    Put(In(f, @"short"), @"short");
    int in = open(In(f, @"short").fileSystemRepresentation, O_RDONLY);
    CHECK([s overwrite:In(f, @"old") with:in moved:on error:&e] && Same(In(f, @"old"), In(f, @"short")), "%@", e.description);
    close(in);
    stat(In(f, @"old").fileSystemRepresentation, &st);
    CHECK((st.st_mode & 0777) == 0751, "%o", st.st_mode);
    if (s.copies) CHECK([s copy:big to:In(f, @"twin") size:60 << 20 moved:on error:&e] && Same(big, In(f, @"twin")), "%@", e.description);
    CHECK(![s read:In(f, @"none") from:0 into:1 moved:on reached:NULL error:&e] && e.code == MGSftpMissing, "%@", e.description);

    // Stopped, cut off, and gone on with
    int out = open(back.fileSystemRepresentation, O_CREAT | O_TRUNC | O_RDWR, 0600);
    __block int64_t sum = 0;
    int64_t reached = 0;
    CHECK(![s read:big from:0 into:out moved:^BOOL(int64_t n) { return (sum += n) < 5 << 20; } reached:&reached error:&e] && e.code == MGSftpCancelled && reached >= 5 << 20 && s.stands, "%lld %@", reached, e.description);
    CHECK([s read:big from:reached into:out moved:on reached:&reached error:&e] && Same(big, back), "%lld", reached);
    ftruncate(out, 0);
    sum = 0;
    double t = Now();
    CHECK(![s read:big from:0 into:out moved:^BOOL(int64_t n) { if (sum < 9 << 20 && sum + n >= 9 << 20) Cut(); sum += n; return YES; } reached:&reached error:&e] && e.code == MGSftpLost && !s.stands && Now() - t < 5, "%@", e.description);
    CHECK(![s makeFolder:In(f, @"x") error:&e] && e.code == MGSftpLost, "%@", e.description);
    s = Connect(port, Yes, &e);
    CHECK(reached >= 9 << 20 && [s read:big from:reached into:out moved:on reached:NULL error:&e] && Same(big, back), "down again from %lld: %@", reached, e.description);
    close(out);
    unlink(there.fileSystemRepresentation);
    in = open(big.fileSystemRepresentation, O_RDONLY);
    sum = 0;
    CHECK(![s write:in to:there from:0 moved:^BOOL(int64_t n) { if (sum < 9 << 20 && sum + n >= 9 << 20) Cut(); sum += n; return YES; } reached:&reached error:&e] && e.code == MGSftpLost, "%@", e.description);
    s = Connect(port, Yes, &e);
    CHECK(reached >= 9 << 20 && [s write:in to:there from:reached moved:on reached:NULL error:&e] && Same(big, there), "up again from %lld: %@", reached, e.description);
    close(in);

    // Many threads on one connection
    dispatch_group_t all = dispatch_group_create();
    __block _Atomic(int) wrong = 0;
    for (int i = 0; i < 16; i++) dispatch_group_async(all, dispatch_get_global_queue(0, 0), ^{
        for (int k = 0; k < 20; k++) {
            NSString *one = In(f, ([NSString stringWithFormat:@"s%d-%d", i, k])), *two = [one stringByAppendingString:@"-back"];
            Noise(one, 3000);
            int o = open(two.fileSystemRepresentation, O_CREAT | O_TRUNC | O_RDWR, 0600);
            if (![s read:one from:0 into:o moved:on reached:NULL error:nil] || !Same(one, two) || List(s, f, nil).count < 5) wrong++;
            close(o);
        }
    });
    dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
    CHECK(!wrong, "%d", wrong);
}

int main(int count, const char **arguments) {
    int status;
    if (MGSshHelper(count, arguments, &status)) return status;
    @autoreleasepool {
        signal(SIGPIPE, SIG_IGN);
        served = [NSMutableArray array];
        char name[] = "/tmp/margib-servers.XXXXXX";
        root = [@(mkdtemp(name)) stringByResolvingSymlinksInPath];
        for (NSArray *k in @[@[@"host", @""], @[@"host2", @""], @[@"user", @""], @[@"stranger", @""], @[@"locked", @"it's \"locked\""]])
            Run(@[@"/usr/bin/ssh-keygen", @"-q", @"-t", @"ed25519", @"-N", k[1], @"-f", In(root, k[0])]);
        Put(In(root, @"allowed"), [Text(In(root, @"user.pub")) stringByAppendingString:Text(In(root, @"locked.pub"))]);
        int port = Serve(@"host"), other = Serve(@"host2");
        TestPrompts(arguments[1]);
        TestSigningIn(port, other);
        TestPasswords();
        TestOddNames();
        NSError *e;
        MGSftp *s = Connect(port, Yes, &e);
        TestFolders(s);
        TestContent(port);
        [s close];
        Cut();
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        printf("%d server checks, %d failed\n", checks, failures);
        return failures > 0;
    }
}
