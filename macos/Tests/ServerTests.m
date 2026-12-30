// Tests of servers. Never a real one: the sshd of macOS on this Mac, with keys, settings and folders of the test's own.
//   ./build.sh test-servers
#import <copyfile.h>
#import <sys/time.h>
#import "MGCarry.h"
#import "MGCopyOrder.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGServerSpace.h"
#import "MGWebKeeper.h"
#import <arpa/inet.h>
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/wait.h>
#import <utime.h>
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

static BOOL old;   // the next server offers no SFTP

/// Each connection gets an sshd of its own, so nothing goes on running after the test. Returns the port.
static int Serve(NSString *key) {
    NSString *settings = In(root, [key stringByAppendingString:old ? @"-old.conf" : @".conf"]);
    Put(settings, [NSString stringWithFormat:@"HostKey %@\nAuthorizedKeysFile %@\nStrictModes no\nUsePAM no\nPidFile none\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n%@", In(root, key), In(root, @"allowed"), old ? @"" : @"Subsystem sftp /usr/libexec/sftp-server\n"]);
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

#pragma mark Copying as the panels do it

static MGSite *SiteOf(int port) {
    MGSite *site = [MGSite new];
    site.protocol = @"SFTP"; site.host = @"127.0.0.1"; site.port = port; site.user = NSUserName();
    return site;
}
static MGJob *Finished(MGJob *(^start)(void (^done)(MGJob *)), BOOL (^during)(MGJob *)) {
    __block BOOL done = NO;
    MGJob *job = start(^(MGJob *j) { done = YES; });
    while (!done) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]]; if (during && during(job)) during = nil; }
    return job;
}
static MGJob *Go(NSArray<NSString *> *paths, NSString *folder, MGConflict conflict, BOOL move) {
    return Finished(^(void (^done)(MGJob *)) { return [MGTransfer transfer:paths to:folder move:move conflict:conflict completion:done]; }, nil);
}
static BOOL Undo(MGJob *job, BOOL undo) {
    __block BOOL done = NO, good = NO;
    [MGTransfer perform:job.action undo:undo completion:^(MGJob *j, MGAction *worked, MGAction *failed) { done = YES; good = !failed.steps.count && worked.steps.count; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    return good;
}
/// Every path below a folder with what is in the file.
static NSDictionary *Tree(NSString *folder) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:folder]) {
        BOOL inside;
        [NSFileManager.defaultManager fileExistsAtPath:In(folder, f) isDirectory:&inside];
        all[f] = inside ? @"/" : [NSData dataWithContentsOfFile:In(folder, f)] ?: @"?";
    }
    return all;
}
static void Folder(NSString *path) { [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil]; }

static MGJob *Order(MGCopyOrder *o) { return Finished(^(void (^done)(MGJob *)) { return [o start:done]; }, nil); }

/// New names, a pattern and an answer for each file, to a server, from it, and on it.
static void TestOrder(MGServerSpace *space, NSString *here, NSString *there) {
    NSString *us = In(here, @"order"), *them = In(there, @"order");
    NSError *e;
    Folder(them);
    for (int way = 0; way < 6; way++) {   // up, down, on the server; copied and moved
        BOOL move = way > 2, up = way % 3 == 0, down = way % 3 == 1;
        NSString *name = [NSString stringWithFormat:@"%d", way], *from = In(In(up ? us : them, name), @"from"), *to = In(In(down ? us : them, name), @"to");
        NSString *(^path)(NSString *) = ^(NSString *f) { return [f hasPrefix:them] ? [space outside:f] : f; };
        Folder(In(from, @"T/in")); Folder(In(from, @"T/words"));
        for (NSString *f in @[@"T/a.jpg", @"T/in/b.jpg", @"T/in/c.txt", @"T/words/d.txt", @"e.jpg"]) Put(In(from, f), @"new");

        // Into folders that are not there yet, with new names.
        MGCopyOrder *o = [MGCopyOrder paths:@[path(In(from, @"e.jpg")), path(In(from, @"T/a.jpg"))] to:[path(In(down ? us : them, name)) stringByAppendingPathComponent:@"to/2026/Crete"] move:NO];
        o.names = @[@"Crete 01.jpg", @"Crete 02.jpg"];
        CHECK([o clashes:9 cancelled:nil error:&e] && !o.count, "%d %@", way, e);
        MGJob *job = Order(o);
        CHECK(!job.errorCount && [Text(In(to, @"2026/Crete/Crete 02.jpg")) isEqualToString:@"new"] && Tree(to).count == 4, "%d %@ %@", way, job.detail, Tree(to));

        // Only some of them; the others stay, and folders without any are not made.
        o = [MGCopyOrder paths:@[path(In(from, @"T"))] to:path(In(to, @"some")) move:move];
        o.only = [MGPattern of:@"*.jpg" part:NO];
        NSUInteger files; int64_t bytes;
        CHECK([o count:&files bytes:&bytes cancelled:nil] && files == 2 && bytes == 6, "%lu", files);
        CHECK([o clashes:9 cancelled:nil error:&e] && !o.count, "%d %@", way, e);
        job = Order(o);
        CHECK(!job.errorCount && [Text(In(to, @"some/T/in/b.jpg")) isEqualToString:@"new"] && Tree(In(to, @"some")).count == 4, "%d %@ %@", way, job.detail, Tree(In(to, @"some")));
        CHECK(Tree(In(from, @"T")).count == (move ? 4u : 6u), "%d %@", way, Tree(In(from, @"T")));

        // An answer for each.
        for (NSString *f in @[@"r", @"k", @"s", @"late", @"in/r", @"mix"]) Put(In(from, [@"T" stringByAppendingPathComponent:f]), @"new");
        Folder(In(to, @"T/in")); Folder(In(to, @"T/mix"));
        for (NSString *f in @[@"r", @"k", @"s", @"in/r"]) Put(In(to, [@"T" stringByAppendingPathComponent:f]), @"old");
        o = [MGCopyOrder paths:@[path(In(from, @"T"))] to:path(to) move:move];
        CHECK([o clashes:9 cancelled:nil error:&e].count == 5 && o.count == 5, "%d %lu %@", way, o.count, e);
        o.conflict = MGConflictReplace;
        o.answers = @{ [MGCopyOrder keyOf:path(In(to, @"T/k"))]: @(MGConflictKeepBoth), [MGCopyOrder keyOf:path(In(to, @"T/s"))]: @(MGConflictSkip) };
        Put(In(to, @"T/late"), @"mine");
        job = Order(o);
        NSString *(^now)(NSString *) = ^(NSString *f) { return Text(In(to, [@"T" stringByAppendingPathComponent:f])) ?: @"none"; };
        NSString *all = [@[now(@"r"), now(@"k"), now(@"k (1)"), now(@"s"), now(@"late"), now(@"late (1)"), now(@"in/r"), now(@"mix (1)")] componentsJoinedByString:@" "];
        CHECK(!job.errorCount && [all isEqualToString:@"new old new old mine new new new"] && [o.late isEqual:@[@"late"]], "%d %@ %@ %@", way, all, job.detail, o.late);
        CHECK([Text(In(from, @"T/s")) isEqualToString:@"new"] && (Text(In(from, @"T/r")) != nil) == !move);
    }
    [NSFileManager.defaultManager removeItemAtPath:us error:nil];
    [NSFileManager.defaultManager removeItemAtPath:them error:nil];
}

static void Gone(NSString *path) { [NSFileManager.defaultManager removeItemAtPath:path error:nil]; }

static void TestCarrying(int port, int other) {
    MGServer.ask = ^(MGServer *s, MGQuestion *q) { Yes(q); };
    MGServerSpace *space = [MGServerSpace of:[MGServer of:SiteOf(port)]], *second = [MGServerSpace of:[MGServer of:SiteOf(other)]];
    CHECK(space != second && [MGServer withKey:space.key] == space.server && !space.server.isConnected && !MGServer.connected.count);
    NSError *e;
    CHECK([[space.server enter:nil error:&e] isEqualToString:NSHomeDirectory()] && MGServer.connected.count == 1, "%@", e.description);
    NSString *here = In(root, @"here"), *there = In(root, @"there"), *t = [space outside:there];
    Folder(here); Folder(there);

    // There and back: names, content, dates and rights stay.
    NSString *tree = In(here, @"tree ż");
    Folder(In(tree, @"a/b/c")); Folder(In(tree, @"empty"));
    for (int i = 0; i < 500; i++) Put(In(tree, ([NSString stringWithFormat:@"a/%d.txt", i])), [NSString stringWithFormat:@"%d", i * i]);
    Put(In(tree, @"a/b/c/run.sh"), @"echo"); chmod(In(tree, @"a/b/c/run.sh").fileSystemRepresentation, 0755);
    Put(In(tree, @"nothing"), @""); Put(In(tree, @".hidden"), @"h");
    Noise(In(tree, @"big"), 9 << 20);
    symlink("a/1.txt", In(tree, @"link").fileSystemRepresentation);
    struct utimbuf old = { 1000000000, 1000000000 };
    utime(In(tree, @"a/7.txt").fileSystemRepresentation, &old); utime(In(tree, @"a/b").fileSystemRepresentation, &old);
    double start = Now();
    MGJob *job = Go(@[tree], t, MGConflictSkip, NO);
    double up = Now() - start;
    CHECK(!job.errorCount && [Tree(In(there, @"tree ż")) isEqual:Tree(tree)] && job.doneFiles == 505 && job.doneBytes == job.totalBytes && !job.action.steps.count, "%@, %lu files", job.detail, job.doneFiles);
    Folder(In(here, @"back"));
    start = Now();
    job = Go(@[[t stringByAppendingPathComponent:@"tree ż"]], In(here, @"back"), MGConflictSkip, NO);
    double down = Now() - start;
    struct stat a, b;
    NSString *back = In(here, @"back/tree ż");
    CHECK(!job.errorCount && [Tree(back) isEqual:Tree(tree)] && job.action.steps.count == 1, "%@", job.detail);
    CHECK(!stat(In(back, @"a/7.txt").fileSystemRepresentation, &a) && a.st_mtime == 1000000000 && !stat(In(back, @"a/b/c/run.sh").fileSystemRepresentation, &b) && (b.st_mode & 0777) == 0755, "%o", b.st_mode);
    CHECK(!stat(In(there, @"tree ż/a/7.txt").fileSystemRepresentation, &a) && a.st_mtime == 1000000000 && (a.st_mode & 0777) == 0644, "%o", a.st_mode);
    printf("505 files of 9 MB: up %.2f s, down %.2f s\n", up, down);
    CHECK(Undo(job, YES) && ![NSFileManager.defaultManager fileExistsAtPath:back]);
    CHECK([space measure:[t stringByAppendingPathComponent:@"tree ż"] cancelled:nil] > 9 << 20 && [space freeAt:t] > 0);
    CHECK([space list:[t stringByAppendingPathComponent:@"tree ż"] flat:YES cancelled:nil error:&e].count == 506);   // with ".."

    // Accents that the server writes in another way stay one name.
    NSString *apart = @"e\u0301te\u0301";
    Folder(In(there, apart)); Folder(In(here, @"n/été")); Put(In(here, @"n/été/ż.txt"), @"z");
    CHECK(!Go(@[In(here, @"n/été")], t, MGConflictSkip, NO).errorCount && Tree(In(there, apart)).count == 1 && !Go(@[In(here, @"n/été/ż.txt")], [t stringByAppendingPathComponent:apart], MGConflictReplace, NO).errorCount);

    // What is in the way
    Folder(In(here, @"x/d")); Put(In(here, @"x/d/one"), @"new one"); Put(In(here, @"x/d/two"), @"new two"); Put(In(here, @"x/d/three"), @"new three");
    Folder(In(there, @"d")); Put(In(there, @"d/one"), @"old"); Put(In(there, @"d/two"), @"old"); chmod(In(there, @"d/one").fileSystemRepresentation, 0600);
    struct utimbuf late = { time(NULL) + 5000, time(NULL) + 5000 };
    utime(In(there, @"d/two").fileSystemRepresentation, &late);
    NSArray<NSArray<MGItem *> *> *clashes = [[MGCopyOrder paths:@[In(here, @"x/d")] to:t move:NO] clashes:9 cancelled:nil error:&e];
    CHECK(clashes.count == 2 && [clashes[0][0]->name isEqualToString:@"one"] && clashes[0][1]->size == 3 && [clashes[0][1].path hasPrefix:space.key], "%lu", clashes.count);
    CHECK(!Go(@[In(here, @"x/d")], t, MGConflictSkip, NO).errorCount && [Text(In(there, @"d/one")) isEqualToString:@"old"] && [Text(In(there, @"d/three")) isEqualToString:@"new three"]);
    utime(In(there, @"d/one").fileSystemRepresentation, &old);
    CHECK(!Go(@[In(here, @"x/d")], t, MGConflictReplaceOlder, NO).errorCount && [Text(In(there, @"d/one")) isEqualToString:@"new one"] && [Text(In(there, @"d/two")) isEqualToString:@"old"]);
    CHECK(!stat(In(there, @"d/one").fileSystemRepresentation, &a) && (a.st_mode & 0777) == 0600, "%o", a.st_mode);
    CHECK(!Go(@[In(here, @"x/d")], t, MGConflictKeepBoth, NO).errorCount && [Text(In(there, @"d (1)/two")) isEqualToString:@"new two"]);
    CHECK(!Go(@[In(here, @"x/d")], t, MGConflictReplace, NO).errorCount && [Text(In(there, @"d/two")) isEqualToString:@"new two"]);
    Put(In(here, @"x/d/one"), @"mine");
    job = Go(@[[t stringByAppendingPathComponent:@"d/one"]], In(here, @"x/d"), MGConflictReplace, NO);
    CHECK(!job.errorCount && [Text(In(here, @"x/d/one")) isEqualToString:@"new one"] && Undo(job, YES) && [Text(In(here, @"x/d/one")) isEqualToString:@"mine"], "%@", job.detail);
    TestOrder(space, here, there);
    Put(In(here, @"d"), @"a file");
    CHECK(Go(@[In(here, @"d")], t, MGConflictReplace, NO).errorCount == 1 && Tree(In(there, @"d")).count == 3);

    // Moving
    job = Go(@[In(here, @"x/d")], [t stringByAppendingPathComponent:@"tree ż/empty"], MGConflictSkip, YES);
    CHECK(!job.errorCount && !Tree(In(here, @"x")).count && Tree(In(there, @"tree ż/empty/d")).count == 3 && job.action.steps.count == 1, "%@", job.detail);
    for (MGStep *s in job.action.steps) Gone(s->to);
    job = Go(@[[t stringByAppendingPathComponent:@"tree ż/empty/d"]], In(here, @"x"), MGConflictSkip, YES);
    CHECK(!job.errorCount && Tree(In(here, @"x/d")).count == 3 && !Tree(In(there, @"tree ż/empty")).count && !job.action.steps.count, "%@", job.detail);
    job = Go(@[[t stringByAppendingPathComponent:@"d"], [t stringByAppendingPathComponent:@"d (1)"]], [t stringByAppendingPathComponent:@"tree ż/empty"], MGConflictSkip, YES);
    CHECK(!job.errorCount && Tree(In(there, @"tree ż/empty")).count == 8 && ![NSFileManager.defaultManager fileExistsAtPath:In(there, @"d")] && job.action.steps.count == 2, "%@", job.detail);
    CHECK(Undo(job, YES) && Tree(In(there, @"d")).count == 3 && Undo(job, NO) && Undo(job, YES));
    // Into a folder that has the same files: those that must stay stay where they were.
    job = Go(@[[t stringByAppendingPathComponent:@"d (1)"]], [t stringByAppendingPathComponent:@"d"], MGConflictReplace, YES);
    CHECK(!job.errorCount && Tree(In(there, @"d/d (1)")).count == 3, "%@", job.detail);
    CHECK([space rename:[t stringByAppendingPathComponent:@"d/d (1)"] to:[t stringByAppendingPathComponent:@"d/d"] error:&e]);
    Put(In(there, @"d/d/one"), @"replaced"); Put(In(there, @"d/d/four"), @"4");
    job = Go(@[[t stringByAppendingPathComponent:@"d/d"]], t, MGConflictReplace, YES);
    CHECK(!job.errorCount && [Text(In(there, @"d/one")) isEqualToString:@"replaced"] && [Text(In(there, @"d/four")) isEqualToString:@"4"] && Tree(In(there, @"d")).count == 4, "%@ %@", job.detail, [Tree(In(there, @"d")).allKeys componentsJoinedByString:@","]);
    CHECK(Go(@[t], [t stringByAppendingPathComponent:@"d"], MGConflictSkip, YES).errorCount == 1 && Go(@[t], [t stringByAppendingPathComponent:@"d"], MGConflictSkip, NO).errorCount == 1);

    // Copies on the server, and from one server to another one
    job = Go(@[[t stringByAppendingPathComponent:@"tree ż"]], [t stringByAppendingPathComponent:@"d"], MGConflictSkip, NO);
    CHECK(!job.errorCount && [Tree(In(there, @"d/tree ż")) isEqual:Tree(In(there, @"tree ż"))], "%@", job.detail);
    CHECK(!Go(@[[t stringByAppendingPathComponent:@"d/one"]], [t stringByAppendingPathComponent:@"d"], MGConflictSkip, NO).errorCount && [Text(In(there, @"d/one (1)")) isEqualToString:@"replaced"]);
    Folder(In(root, @"third"));
    job = Go(@[[t stringByAppendingPathComponent:@"tree ż"]], [second outside:In(root, @"third")], MGConflictSkip, NO);
    CHECK(!job.errorCount && [Tree(In(root, @"third/tree ż")) isEqual:Tree(In(there, @"tree ż"))] && job.doneBytes == job.totalBytes, "%@ %lld of %lld", job.detail, job.doneBytes, job.totalBytes);
    job = Go(@[[second outside:In(root, @"third/tree ż")]], [t stringByAppendingPathComponent:@"d"], MGConflictReplace, YES);
    CHECK(!job.errorCount && !Tree(In(root, @"third")).count && [Tree(In(there, @"d/tree ż")) isEqual:Tree(In(there, @"tree ż"))], "%@", job.detail);

    // New things, undone while they are empty
    job = [MGJob new];
    CHECK([space makeFolder:[t stringByAppendingPathComponent:@"new"] error:&e]);
    [job.action created:[t stringByAppendingPathComponent:@"new"]];
    CHECK(Undo(job, YES) && ![NSFileManager.defaultManager fileExistsAtPath:In(there, @"new")] && Undo(job, NO));
    Put(In(there, @"new/x"), @"full");
    CHECK(!Undo(job, YES) && [Text(In(there, @"new/x")) isEqualToString:@"full"]);

    // Refusals say which file, and the others go on. A link to a folder is not followed, and deleting takes only the link.
    chmod(In(there, @"d/two").fileSystemRepresentation, 0);
    Folder(In(here, @"some"));
    job = Go(@[[t stringByAppendingPathComponent:@"d/one"], [t stringByAppendingPathComponent:@"d/two"], [t stringByAppendingPathComponent:@"d/three"]], In(here, @"some"), MGConflictSkip, NO);
    CHECK(job.errorCount == 1 && [job.detail containsString:@"two"] && Tree(In(here, @"some")).count == 2, "%@", job.detail);
    Folder(In(there, @"closed/in")); Put(In(there, @"closed/in/f"), @"f"); chmod(In(there, @"closed/in").fileSystemRepresentation, 0500);
    symlink("../../d", In(there, @"closed/way").fileSystemRepresentation);
    NSArray<MGItem *> *(^chosen)(NSString *) = ^(NSString *name) { return [[space list:t flat:NO cancelled:nil error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, id x) { return [it->name isEqualToString:name]; }]]; };
    job = Finished(^(void (^done)(MGJob *)) { return [MGCarry remove:chosen(@"closed") completion:done]; }, nil);
    CHECK(job.errorCount == 1 && [job.detail containsString:@"f"] && [Text(In(there, @"closed/in/f")) isEqualToString:@"f"], "%@", job.detail);
    chmod(In(there, @"closed/in").fileSystemRepresentation, 0700);
    start = Now();
    for (NSString *name in @[@"closed", @"tree ż"]) job = Finished(^(void (^done)(MGJob *)) { return [MGCarry remove:chosen(name) completion:done]; }, nil);
    CHECK(!job.errorCount && ![NSFileManager.defaultManager fileExistsAtPath:In(there, @"tree ż")] && Tree(In(there, @"d")).count > 4, "%@", job.detail);
    printf("deleted in %.2f s\n", Now() - start);

    // Where a folder really is; a folder behind a link is one of its own there.
    Folder(In(there, @"apart/in")); Put(In(there, @"apart/in/dear"), @"dear"); Folder(In(there, @"holds/deep")); Put(In(there, @"holds/deep/f"), @"f");
    symlink("../../apart", In(there, @"holds/deep/way").fileSystemRepresentation);
    NSString *way = In(there, @"holds/deep/way");
    NSDictionary<NSString *, NSNumber *> *standing = [space.server standing:@[In(there, @"holds"), In(there, @"holds/deep"), way, In(way, @"in"), In(there, @"none")] care:MGCareDelete];
    CHECK([standing isEqual:(@{ In(there, @"holds"): @(MGStandingOwn), In(there, @"holds/deep"): @(MGStandingOwn), In(way, @"in"): @(MGStandingOwn) })], "%@", standing);
    // F6 to this Mac and within the server, also into a folder with the same names, and F8: what the link leads to stays.
    BOOL (^dear)(void) = ^BOOL { return [Text(In(there, @"apart/in/dear")) isEqualToString:@"dear"]; };
    job = Go(@[[t stringByAppendingPathComponent:@"holds"]], In(here, @"some"), MGConflictSkip, YES);
    CHECK(job.errorCount && dear() && ![NSFileManager.defaultManager fileExistsAtPath:In(here, @"some/holds/deep/way")], "%@", job.detail);
    Folder(In(there, @"closer/holds/deep/way")); Put(In(there, @"closer/holds/deep/way/mine"), @"mine"); Put(In(there, @"holds/deep/f"), @"f2");
    job = Go(@[[t stringByAppendingPathComponent:@"holds"]], [t stringByAppendingPathComponent:@"closer"], MGConflictReplace, YES);
    CHECK(job.errorCount && dear() && [Text(In(there, @"closer/holds/deep/way/mine")) isEqualToString:@"mine"] && [Text(In(there, @"closer/holds/deep/f")) isEqualToString:@"f2"], "%@", job.detail);
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:there]) CHECK(![f.lastPathComponent hasPrefix:@".mg-"], "%@", f);
    job = Finished(^(void (^done)(MGJob *)) { return [MGCarry remove:chosen(@"holds") completion:done]; }, nil);
    CHECK(!job.errorCount && dear() && ![NSFileManager.defaultManager fileExistsAtPath:In(there, @"holds")], "%@", job.detail);

    // The connection breaks in the middle, and nobody has to do anything.
    Noise(In(here, @"large"), 60 << 20);
    for (int round = 0; round < 2; round++) {
        NSArray *what = round ? @[[t stringByAppendingPathComponent:@"large"]] : @[In(here, @"large")];
        NSString *to = round ? In(here, @"some") : t;
        __block int64_t cutAt = 0;
        job = Finished(^(void (^done)(MGJob *)) { return [MGTransfer transfer:what to:to move:NO conflict:MGConflictSkip completion:done]; }, ^BOOL(MGJob *j) { if (j.doneBytes < 10 << 20) return NO; cutAt = j.doneBytes; Cut(); return YES; });
        CHECK(!job.errorCount && cutAt && Same(In(here, @"large"), round ? In(here, @"some/large") : In(there, @"large")) && job.doneBytes == 60 << 20, "%@, cut at %lld", job.detail, cutAt);
    }
    // Cancelled: nothing of it stays.
    Gone(In(there, @"large"));
    job = Finished(^(void (^done)(MGJob *)) { return [MGTransfer transfer:@[In(here, @"large")] to:t move:NO conflict:MGConflictSkip completion:done]; }, ^BOOL(MGJob *j) { if (j.doneBytes < 10 << 20) return NO; [j cancel]; return YES; });
    CHECK(job.state == MGJobCancelled && ![NSFileManager.defaultManager fileExistsAtPath:In(there, @"large")]);
    // Disconnected by the user: the job ends, and says why.
    job = Finished(^(void (^done)(MGJob *)) { return [MGTransfer transfer:@[In(here, @"large")] to:t move:NO conflict:MGConflictSkip completion:done]; }, ^BOOL(MGJob *j) { if (j.doneBytes < 10 << 20) return NO; [space.server disconnect]; return YES; });
    CHECK(job.state == MGJobFailed && job.errorCount == 1 && !space.server.isConnected, "%@", job.detail);
    // Looking again connects again.
    CHECK([space list:t flat:NO cancelled:nil error:&e] && space.server.isConnected, "%@", e.description);
    Cut();
    CHECK([space rename:[t stringByAppendingPathComponent:@"d/one"] to:[t stringByAppendingPathComponent:@"d/uno"] error:&e], "%@", e.description);
    for (NSString *place in @[here, there, root]) for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:place]) CHECK(![f.lastPathComponent hasPrefix:@".mg-"] || [f hasSuffix:@".part"], "%@", f);

    // For the viewer
    NSData *some = [space.server start:In(here, @"large") length:100 error:&e];
    CHECK(some.length == 100, "%@", e.description);
    MGItem *it = [space.server itemAt:In(here, @"large") error:&e];
    it->directory = [space outside:it->directory];
    CHECK([space fetch:it to:In(root, @"cache/large") cancelled:nil error:&e] && Same(In(root, @"cache/large"), In(here, @"large")), "%@", e.description);
    CHECK(![space fetch:it to:In(root, @"cache/no") cancelled:^BOOL { return YES; } error:&e] && !Text(In(root, @"cache/no")));
    [space.server disconnect]; [second.server disconnect];

    // Refused once is refused until the user tries again: servers lock out whoever goes on.
    Use(@"known2", @"stranger");
    __block int asked = 0;
    MGServer.ask = ^(MGServer *s, MGQuestion *q) { asked++; Yes(q); };
    CHECK(![space list:t flat:NO cancelled:nil error:&e] && e.code == MGSftpWrongLogin, "%@", e.description);
    int first = asked;
    CHECK(![space list:t flat:NO cancelled:nil error:&e] && asked == first && Go(@[In(here, @"d")], t, MGConflictSkip, NO).errorCount == 1 && asked == first);
    Use(@"known2", @"user");
    [space forget];
    CHECK([space list:t flat:NO cancelled:nil error:&e], "%@", e.description);
    [space.server disconnect];
}

/// One folder reached in two ways: over a link, by two connections, and as a folder of this Mac. Moving something onto itself loses
/// nothing, whatever was answered about names that are taken.
static void TestOntoItself(int port, int other) {
    MGServer.ask = ^(MGServer *s, MGQuestion *q) { Yes(q); };
    MGServerSpace *one = [MGServerSpace of:[MGServer of:SiteOf(port)]], *two = [MGServerSpace of:[MGServer of:SiteOf(other)]];
    NSString *top = In(root, @"twice"), *real = In(top, @"real"), *alias = In(top, @"alias"), *far = In(top, @"far");
    Folder(top); symlink("real", alias.fileSystemRepresentation);
    NSArray<NSArray<NSString *> *> *ways = @[@[[one outside:alias], [one outside:real]], @[[one outside:real], [one outside:alias]], @[[one outside:real], [two outside:real]],
                                             @[[one outside:real], real], @[real, [one outside:real]], @[[one outside:alias], real]];
    for (NSArray<NSString *> *way in ways) for (NSNumber *c in @[@(MGConflictSkip), @(MGConflictReplace), @(MGConflictReplaceOlder), @(MGConflictKeepBoth)]) for (NSNumber *move in @[@YES, @NO]) {
        Gone(real);
        Folder(In(real, @"tree/empty")); Put(In(real, @"file.txt"), @"only one"); Put(In(real, @"tree/deep.txt"), @"deep"); Folder(In(real, @"bare"));
        MGJob *job = Go(@[In(way[0], @"file.txt"), In(way[0], @"tree"), In(way[0], @"bare")], way[1], c.integerValue, move.boolValue);
        NSString *what = [NSString stringWithFormat:@"%@ -> %@, %@, move %@: %@ %@", way[0], way[1], c, move, job.detail, Tree(real).allKeys];
        CHECK([Text(In(real, @"file.txt")) isEqualToString:@"only one"] && [Text(In(real, @"tree/deep.txt")) isEqualToString:@"deep"], "%@", what);
        CHECK([MGFileOps isFolder:In(real, @"tree/empty")] && [MGFileOps isFolder:In(real, @"bare")], "%@", what);
        if (move.boolValue) CHECK(Tree(real).count == 5, "%@", what);
        for (NSString *f in Tree(real)) CHECK(![f containsString:@".mg-"], "%@", what);
    }
    // A link onto the file that it leads to, and the file onto the link.
    for (NSArray<NSString *> *way in @[@[[one outside:far], [one outside:real]], @[[one outside:far], [two outside:real]], @[[one outside:far], real], @[far, [one outside:real]], @[far, real]]) for (NSNumber *move in @[@YES, @NO]) {
        Gone(real); Gone(far); Folder(real); Folder(far);
        Put(In(real, @"file.txt"), @"only one");
        symlink("../real/file.txt", In(far, @"file.txt").fileSystemRepresentation);
        MGJob *job = Go(@[In(way[0], @"file.txt")], way[1], MGConflictReplace, move.boolValue);
        CHECK([Text(In(real, @"file.txt")) isEqualToString:@"only one"], "%@ -> %@, move %@: %@", way[0], way[1], move, job.detail);
        for (MGStep *s in job.action.steps) CHECK(![way[0] isEqualToString:far] || ![way[1] isEqualToString:real] || s->kind != MGStepTrashed, "%@", job.detail);
    }
    // Two folders that only look the same are two.
    Gone(real); Gone(far); Folder(In(real, @"sub")); Folder(In(far, @"sub"));
    for (NSString *f in @[real, far]) { Put(In(f, @"file.txt"), @"alike"); Put(In(f, @"sub/x"), @"alike"); }
    for (NSString *f in @[@"file.txt", @"sub/x"]) for (NSString *side in @[real, far]) utimes(In(side, f).fileSystemRepresentation, (struct timeval[2]){ { 1700000000, 0 }, { 1700000000, 0 } });
    MGJob *job = Go(@[In([one outside:far], @"file.txt"), In([one outside:far], @"sub")], [one outside:real], MGConflictReplace, YES);
    CHECK(!job.errorCount && !Tree(far).count && [Text(In(real, @"sub/x")) isEqualToString:@"alike"], "%@ %@", job.detail, Tree(far));
    [one.server disconnect]; [two.server disconnect];
}

#include "Web.inc"
#include "Scp.inc"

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
        if (getenv("MG_WEB")) { Use(@"known", @"user"); TestWebs(port); Cut(); [NSFileManager.defaultManager removeItemAtPath:root error:nil]; printf("%d server checks, %d failed\n", checks, failures); return failures > 0; }
        old = YES;
        int shell = Serve(@"host"), shell2 = Serve(@"host2");
        old = NO;
        if (getenv("MG_SCP")) {
            Use(@"known", @"user");
            if (getenv("MG_WEB")) { TestWebs(shell); Cut(); printf("%d server checks, %d failed\n", checks, failures); return failures > 0; }
            TestListings();
            TestOldServer(shell);
            Cut();
            for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:root error:nil]) if ([@[@"many", @"content", @"tree ü"] containsObject:f]) Gone(In(root, f));
            TestCarrying(shell, shell2); TestOntoItself(shell, shell2); TestWebs(shell);
            Cut(); [NSFileManager.defaultManager removeItemAtPath:root error:nil]; printf("%d server checks, %d failed\n", checks, failures); return failures > 0;
        }
        if (getenv("MG_ONLY")) { Use(@"known", @"user"); TestOntoItself(port, other); Cut(); printf("%d server checks, %d failed\n", checks, failures); return failures > 0; }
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
        TestCarrying(port, other);
        TestOntoItself(port, other);
        TestWebs(port);
        TestListings();
        for (NSString *f in @[@"many", @"content", @"tree ü"]) Gone(In(root, f));
        TestOldServer(shell);
        Cut();
        for (NSString *f in @[@"many", @"content", @"tree ü", @"here", @"there", @"cache"]) Gone(In(root, f));
        for (MGServer *s in MGServer.connected) [s disconnect];
        TestCarrying(shell, shell2);
        Cut();
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        printf("%d server checks, %d failed\n", checks, failures);
        return failures > 0;
    }
}
