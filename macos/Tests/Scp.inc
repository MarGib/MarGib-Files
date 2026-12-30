// Servers without SFTP: the forms of ls, and what a shell must not do with names and contents.
#import "MGScp.h"

static NSString *Listed(NSString *line, MGSftpFacts *f, BOOL *exact) {
    NSData *name;
    if (![MGScp read:[line dataUsingEncoding:NSUTF8StringEncoding] facts:f name:&name now:1798632000 seconds:exact]) return nil;   // 30.12.2026 12:00
    return [[NSString alloc] initWithData:name encoding:NSUTF8StringEncoding];
}

static void TestListings(void) {
    MGSftpFacts f;
    BOOL exact;
    for (NSArray *c in @[
        // coreutils, busybox (two of them), macOS and BSD, and the oldest form
        @[@"-rw-r--r-- 1 1000 1000 1234 1700000000 zażółć x", @"zażółć x", @1700000000, @0100644, @1234, @YES],
        @[@"-rw-r--r--    1 0        0             1234 2023-11-14 22:13:20 +0000 a b", @"a b", @1700000000, @0100644, @1234, @YES],
        @[@"-rw-r--r--    1 0        0             1234 2023-11-14 23:13:20.123456789 +0100  a", @" a", @1700000000, @0100644, @1234, @YES],
        @[@"drwxr-xr-x    2 0        0             4096 Tue Nov 14 22:13:20 2023 dir", @"dir", @1700000000, @040755, @4096, @YES],
        @[@"-rwsr-x--T@ 1 501  20  7 Nov 14 22:13:20 2023 10:30 12", @"10:30 12", @1700000000, @0105750, @7, @YES],
        @[@"drwxrwxrwt+ 7 0 0 512 Nov 14  2023 tmp", @"tmp", @1699920000, @041777, @512, @NO],
        @[@"lrwxrwxrwx 1 0 0 5 Dec 30 11:59 l -> x", @"l -> x", @1798631940, @0120777, @5, @NO],
        @[@"-rw------- 1 0 0 0 Dec 31 23:59 last year", @"last year", @1798761540, @0100600, @0, @NO],
        @[@"-rw------- 1 0 0 0 Feb  3 04:05 x", @"x", @1770091500, @0100600, @0, @NO],
        @[@"crw-rw-rw- 1 0 0 1, 3 1700000000 null", @"null", @1700000000, @020666, @3, @YES],
        @[@"-rw-r--r-- 1 0 0 99999999999 0 1970", @"1970", @0, @0100644, @99999999999, @YES] ]) {
        NSString *name = Listed(c[0], &f, &exact);
        BOOL late = [c[1] isEqualToString:@"last year"];   // more than a day ahead belongs to the year before
        CHECK([name isEqualToString:c[1]] && f.modified == [c[2] longLongValue] - (late ? 365 * 86400 : 0) && f.mode == [c[3] unsignedIntValue] && f.size == [c[4] longLongValue] && exact == [c[5] boolValue],
              "%@: %@ %ld %o %lld %d", c[0], name, f.modified, f.mode, f.size, exact);
    }
    for (NSString *line in @[@"total 12", @"", @"ls: cannot open x: Permission denied", @"-rw-r--r-- 1 0 0 12", @"-rw-r--r-- 1 0 0 12 Foo 30 12:00 x", @"-rw-r--r-- 1 0 0 12 1700000000", @"d", @"-rw-r--r-- x 0 0 12 1700000000 x", @"-rw-r--r-- 1 0 0 -5 1700000000 x"])
        CHECK(!Listed(line, &f, &exact), "%@", line);
}

static void TestOldServer(int port) {
    NSError *e;
    MGSftp *s = Connect(port, Yes, &e);
    CHECK([s isKindOfClass:MGScp.class] && s.exact && s.replaces && s.copies, "%@", e.description);
    TestFolders(s);
    TestContent(port);
    s = Connect(port, Yes, &e);
    // Names that mean something to a shell, or that take more than one line
    NSString *f = In(root, @"shell"), *out = In(root, @"touched");
    Folder(f);
    BOOL (^on)(int64_t) = ^BOOL(int64_t n) { return YES; };
    NSArray<NSString *> *names = @[[NSString stringWithFormat:@"'; touch '%@'; '", [out stringByReplacingOccurrencesOfString:@"/" withString:@":"]], @"$(touch x)", @"`touch x`", @"-rf", @"*", @"a\\nb", @"~", @"#", @" lead", @"trail ", @"\"", @"'", @"a -> b", @"!x"];
    for (NSString *n in names) {
        CHECK([s makeFile:In(f, n) error:&e], "%@: %@", n, e.description);
        CHECK([s rename:In(f, n) to:In(f, [n stringByAppendingString:@"2"]) error:&e] && [s rename:In(f, [n stringByAppendingString:@"2"]) to:In(f, n) error:&e], "%@: %@", n, e.description);
    }
    NSArray<MGItem *> *all = List(s, f, &e);
    CHECK([[NSSet setWithArray:[all valueForKey:@"path"]] isEqualToSet:[NSSet setWithArray:({ NSMutableArray *p = [NSMutableArray array]; for (NSString *n in names) [p addObject:In(f, n)]; p; })]], "%@", [[all valueForKey:@"path"] description]);
    CHECK([NSFileManager.defaultManager contentsOfDirectoryAtPath:f error:nil].count == names.count, "a name was carried out");
    symlink("a -> b", In(f, @"to -> arrow").fileSystemRepresentation);
    // Half of a name with a line end is not the name of another file.
    [NSFileManager.defaultManager createFileAtPath:In(f, @"*\nrest") contents:nil attributes:nil];
    NSUInteger stars = 0;
    for (MGItem *it in List(s, f, &e)) stars += [it->name isEqualToString:@"*"];
    CHECK(stars <= 1, "%lu", stars);
    for (NSString *n in names) CHECK([s removeFile:In(f, n) error:&e], "%@: %@", n, e.description);
    CHECK(![s removeFile:f error:&e] && [MGFileOps isFolder:f], "a folder is no file");
    CHECK(![s replace:f by:In(root, @"allowed") error:&e] && [MGFileOps exists:In(root, @"allowed")], "a file went into the folder");
    CHECK(![s copy:In(root, @"allowed") to:In(root, @"allowed.txt") size:1 moved:^BOOL(int64_t n) { return NO; } error:&e] && e.code == MGSftpCancelled, "%@", e.description);
    CHECK(![s copy:In(root, @"allowed") to:In(root, @"host") size:1 moved:on error:&e] && e.code == MGSftpExists, "%@", e.description);

    // What cannot be written is not carried out as a command either.
    NSMutableString *evil = [NSMutableString string];
    while (evil.length < 3 << 20) [evil appendFormat:@"\ntouch '%@'\n", out];
    Put(In(root, @"evil"), evil);
    int in = open(In(root, @"evil").fileSystemRepresentation, O_RDONLY);
    int64_t reached;
    CHECK([s write:in to:In(f, @"evil") from:0 moved:on reached:&reached error:&e] && Same(In(root, @"evil"), In(f, @"evil")), "%@", e.description);
    chmod(In(f, @"evil").fileSystemRepresentation, 0400);
    CHECK(![s write:in to:In(f, @"evil") from:1 << 20 moved:on reached:&reached error:&e] && e.code == MGSftpRefused && s.stands, "%@", e.description);
    NSString *small = In(root, @"small.dmg"), *disk = In(root, @"small");
    if (!Run(@[@"/usr/bin/hdiutil", @"create", @"-size", @"4m", @"-fs", @"HFS+", @"-volname", @"margib-small", small]) && !Run(@[@"/usr/bin/hdiutil", @"attach", @"-nobrowse", @"-mountpoint", disk, small])) {
        NSUInteger tries = 0;
        for (e = nil; !e && tries < 5; tries++) [s write:in to:In(disk, @(tries).stringValue) from:0 moved:on reached:&reached error:&e];
        CHECK(e.code == MGSftpFailure && [e.localizedDescription containsString:@"space"] && s.stands && [s facts:&(MGSftpFacts){0} of:disk follow:YES error:nil], "%@", e.description);
        Run(@[@"/usr/bin/hdiutil", @"detach", @"-force", disk]);
    } else CHECK(NO, "no small disk");
    close(in);
    CHECK(![MGFileOps exists:out], "a content was carried out");
    CHECK([s stands] && [s realPath:f error:nil].length, "still there");
    [s close];
}
