// The problem log: how an entry looks, what never gets into it, how the end of the last run is recognised, and that it holds nothing up.
#import "MGLog.h"

static NSString *LogFile(NSString *name) { return [MGLog.folder stringByAppendingPathComponent:name]; }
static NSString *LogText(void) { return MGLog.text ?: @""; }
static NSUInteger Times(NSString *text, NSString *word) { return [text componentsSeparatedByString:word].count - 1; }
static void WaitFor(BOOL (^there)(void)) { for (int i = 0; i < 500 && !there(); i++) usleep(10000); }

/// Another run of this program, for the ends that a test cannot survive.
static int LogChild(const char *folder, const char *how) {
    MGLog.folder = @(folder);
    MGLog.reports = [@(folder) stringByAppendingString:@"-reports"];
    [MGLog start];
    [MGLog begin:@"copy"];
    [MGLog text];   // everything before is written
    if (!strcmp(how, "exception")) [NSException raise:@"TestTrouble" format:@"file “TAJNE.txt” of https://ola:TAJNE-haslo@example.com/x"];
    if (!strcmp(how, "kill")) kill(getpid(), SIGKILL);
    if (!strcmp(how, "end")) [MGLog end];
    if (!strcmp(how, "run")) sleep(20);
    return 0;
}

static NSTask *RunLogChild(NSString *how) {
    NSTask *t = [NSTask new];
    t.executableURL = NSBundle.mainBundle.executableURL ?: [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
    t.arguments = @[@"log-child", MGLog.folder, how];
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    [t launchAndReturnError:nil];
    return t;
}

static void TestLog(void) {
    NSDictionary *cases = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@"Tests/log/cases.json"] ?: NSData.data options:0 error:nil];
    CHECK([cases[@"line"] count] > 5 && [cases[@"hide"] count] > 4);
    for (NSDictionary *c in cases[@"line"]) EQUAL(([MGLog line:c[@"time"] kind:c[@"kind"] area:c[@"area"] fields:c[@"fields"]]), c[@"expected"]);
    for (NSDictionary *c in cases[@"hide"]) EQUAL([MGLog hidden:[c[@"text"] componentsJoinedByString:@"\n"]], [c[@"expected"] componentsJoinedByString:@"\n"]);

    // Without a start nothing is written.
    MGLog.folder = P(@"log/Logs/MarGib Files");
    MGLog.reports = P(@"log/Logs/MarGib Files-reports");
    [MGLog error:MGPosixError(EIO, @"/a/b.txt") area:@"copy" path:nil to:nil];
    CHECK(!MGLog.text && ![MGFileOps exists:MGLog.folder]);

    [NSFileManager.defaultManager createDirectoryAtPath:MGLog.reports withIntermediateDirectories:YES attributes:nil error:nil];
    [MGLog start];
    [MGLog error:MGPosixError(EIO, @"/a/early.txt") area:@"copy" path:nil to:nil];
    __block BOOL crashed = NO;
    [MGLog lookBack:^{ crashed = YES; }];
    NSString *text = LogText();
    CHECK([[text componentsSeparatedByString:@"\n"][0] containsString:@" start app version="] && ![text containsString:@"previous="], @"%@", text);
    CHECK([text containsString:@" error copy code=NSPOSIXErrorDomain:5 path=\"/a/early.txt\" msg=\"early.txt: "], @"%@", text);
    struct stat st;
    CHECK(!stat(MGLog.folder.fileSystemRepresentation, &st) && (st.st_mode & 0777) == 0700);
    CHECK(!stat(LogFile(@"log.txt").fileSystemRepresentation, &st) && (st.st_mode & 0777) == 0600);

    // Neither what the user gave up, nor a password that was typed wrong. The same error counts once.
    NSUInteger before = LogText().length;
    [MGLog error:[NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil] area:@"copy" path:nil to:nil];
    [MGLog error:[NSError errorWithDomain:MGSftpDomain code:MGSftpWrongLogin userInfo:nil] area:@"server" path:nil to:nil];
    [MGLog error:MGErrorFrom(@"Git", [NSError errorWithDomain:MGGitDomain code:MGGitLogin userInfo:nil]) area:@"git" path:nil to:nil];
    CHECK(LogText().length == before);
    NSError *e = MGError(@"once");
    for (int i = 0; i < 3; i++) [MGLog error:e area:@"other" path:nil to:nil];
    [MGLog error:MGError(@"Errors: 1. once") area:@"other" path:nil to:nil];
    CHECK(Times(LogText(), @"once") == 1);

    // Nothing secret, also where a program repeats an address.
    [NSFileManager.defaultManager createDirectoryAtPath:P(@"log/TAJNE-żółć") withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *secret = @"fatal: 'https://TAJNE:TAJNE-haslo@TAJNE.example.com/TAJNE.git?token=TAJNE-haslo'";
    for (NSString *area in [@"copy move delete sync undo archive media preview server cloud phone git update other" componentsSeparatedByString:@" "])
        [MGLog error:[NSError errorWithDomain:@"TestDomain" code:Times(area, @"o") userInfo:@{ NSLocalizedDescriptionKey: secret }] area:area path:P(@"log/TAJNE-żółć/TAJNE.mov") to:@"/TAJNE"];
    text = LogText();
    CHECK(Times(text, @"TAJNE.mov") == 14 && ![text containsString:@"TAJNE-haslo"] && Times(text, @" disk=") == 14, @"%@", text);
    CHECK(![[MGLog hidden:text] containsString:@"TAJNE"] && [[MGLog hidden:text] containsString:@"path=\"<2>.mov\" to=\"<3>\""], @"%@", [MGLog hidden:text]);

    // Ten thousand of one kind are twenty lines and a number, and cost next to nothing.
    CFAbsoluteTime begun = CFAbsoluteTimeGetCurrent();
    for (int i = 0; i < 10000; i++) [MGLog error:MGPosixError(EROFS, [NSString stringWithFormat:@"/a/%d.txt", i]) area:@"copy" path:nil to:@"/b"];
    double took = CFAbsoluteTimeGetCurrent() - begun;
    text = LogText();
    CHECK(Times(text, @"code=NSPOSIXErrorDomain:30 path") == 20 && [text containsString:@" more copy code=NSPOSIXErrorDomain:30 count=9980"], @"%lu", Times(text, @"code=NSPOSIXErrorDomain:30 path"));
    CHECK(took < 1.5, @"%.3f", took);
    printf("10 000 problems: %.0f ms\n", took * 1000);
    // From many threads at once.
    dispatch_apply(2000, DISPATCH_APPLY_AUTO, ^(size_t i) { [MGLog error:MGPosixError((int)(i % 30) + 1, @"/x/y") area:@"move" path:nil to:nil]; [MGLog begin:@"copy"]; [MGLog finish:@"copy"]; });
    CHECK([LogText() containsString:@" error move "]);

    // It grows no further than two files.
    for (int i = 0; i < 5000; i++) [MGLog error:[NSError errorWithDomain:@"Many" code:i userInfo:@{ NSLocalizedDescriptionKey: [@"" stringByPaddingToLength:400 withString:@"long " startingAtIndex:0] }] area:@"other" path:nil to:nil], i % 500 ? (void)0 : (void)LogText();
    LogText();
    CHECK([MGFileOps exists:LogFile(@"log-old.txt")] && LogText().length < 1100 << 10 && LogText().length > 600 << 10, @"%lu", LogText().length);
    [MGLog remove];
    CHECK(!MGLog.text && [NSFileManager.defaultManager contentsOfDirectoryAtPath:MGLog.folder error:nil].count == 1);
    [MGLog end];
    CHECK([LogText() containsString:@" end app\n"] && [NSFileManager.defaultManager contentsOfDirectoryAtPath:MGLog.folder error:nil].count == 1);
    CHECK(!crashed);
    CHECK([[MGLog headerWith:@"Language: pl"] hasPrefix:@"MarGib Files "] && [[MGLog headerWith:@"Language: pl"] hasSuffix:@"\nLanguage: pl\n\n"]);

    // How the last run ended.
    NSString *(^next)(BOOL *) = ^(BOOL *told) {
        [MGLog remove];
        [MGLog start];
        __block BOOL said = NO;
        [MGLog lookBack:^{ said = YES; }];
        NSString *all = LogText();
        for (int i = 0; i < 20; i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        *told = said;
        [MGLog end];
        return all;
    };
    BOOL told;
    [RunLogChild(@"end") waitUntilExit];
    text = next(&told);
    CHECK(!told && ![text containsString:@"previous="], @"%@", text);
    [RunLogChild(@"kill") waitUntilExit];
    text = next(&told);
    CHECK(!told && [text containsString:@" previous=unknown"] && ![text containsString:@"crash"], @"%@", text);
    [RunLogChild(@"exception") waitUntilExit];
    text = next(&told);
    CHECK(told && [text containsString:@" crash app version="] && [text containsString:@" doing=copy code=TestTrouble msg="] && [text containsString:@" previous=crash"] && [text containsString:@"\n    "], @"%@", text);
    CHECK(![text containsString:@"TAJNE-haslo"] && ![[MGLog hidden:text] containsString:@"TAJNE"], @"%@", text);
    text = next(&told);
    CHECK(!told && ![text containsString:@"previous="]);   // told once
    // One that still runs is left alone.
    NSTask *other = RunLogChild(@"run");
    WaitFor(^BOOL { return [MGFileOps exists:LogFile([NSString stringWithFormat:@"running-%d", other.processIdentifier])]; });
    usleep(200000);
    text = next(&told);
    CHECK(!told && ![text containsString:@"previous="] && [MGFileOps exists:LogFile([NSString stringWithFormat:@"running-%d", other.processIdentifier])], @"%@", text);
    // The report of macOS, and one of another program.
    kill(other.processIdentifier, SIGKILL);
    [other waitUntilExit];
    NSDictionary *report = @{ @"pid": @(other.processIdentifier), @"faultingThread": @1, @"exception": @{ @"type": @"EXC_BAD_ACCESS", @"signal": @"SIGSEGV" }, @"termination": @{ @"namespace": @"SIGNAL", @"code": @11 },
        @"threads": @[@{ @"frames": @[] }, @{ @"frames": @[@{ @"imageOffset": @4660, @"imageIndex": @0, @"symbol": @"-[MGPanel load]" }, @{ @"imageOffset": @16, @"imageIndex": @1 }] }],
        @"usedImages": @[@{ @"name": @"MarGibFiles", @"path": @"/Users/TAJNE/x" }, @{ @"name": @"AppKit" }] };
    NSMutableData *ips = [[@"{\"app_name\":\"MarGibFiles\"}\n" dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    [ips appendData:[NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil]];
    [ips writeToFile:[MGLog.reports stringByAppendingPathComponent:@"MarGibFiles-2026-12-30-120000.ips"] atomically:YES];
    [@"broken" writeToFile:[MGLog.reports stringByAppendingPathComponent:@"MarGibFiles-2026-12-30-110000.ips"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    text = next(&told);
    CHECK(told && [text containsString:@" doing=copy code=SIGSEGV at=EXC_BAD_ACCESS\n    MarGibFiles+0x1234 -[MGPanel load]\n    AppKit+0x10 \n"] && ![text containsString:@"TAJNE"], @"%@", text);

    // A folder that cannot be written to, and an old log.
    [MGLog remove];
    [@"old\n" writeToFile:LogFile(@"log-old.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    struct timeval long_ago[2] = { { time(NULL) - 40 * 86400, 0 }, { time(NULL) - 40 * 86400, 0 } };
    utimes(LogFile(@"log-old.txt").fileSystemRepresentation, long_ago);
    next(&told);
    CHECK(![MGFileOps exists:LogFile(@"log-old.txt")]);
    MGLog.folder = @"/System/Library/MarGib Files";
    [MGLog start];
    [MGLog error:MGError(@"no room") area:@"copy" path:nil to:nil];
    [MGLog lookBack:nil];
    CHECK(!MGLog.text);
    [MGLog end];
    // A disk that fills up: the log ends for this run, and nothing else is held up.
    NSString *image = P(@"full-log.dmg"), *disk = P(@"full-log");
    if ([MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"create", @"-size", @"4m", @"-fs", @"HFS+", @"-volname", @"MGFULL", image] folder:nil input:nil].status
        || [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"attach", image, @"-nobrowse", @"-mountpoint", disk] folder:nil input:nil].status) fprintf(stderr, "skipped: no disk image\n");
    else {
        MGLog.folder = [disk stringByAppendingPathComponent:@"Logs"];
        [MGLog start];
        [MGLog error:MGPosixError(EIO, @"/a/first.txt") area:@"copy" path:nil to:nil];
        [MGLog lookBack:nil];   // from here on it writes at once
        CHECK([LogText() containsString:@"first.txt"]);
        int fd = open([disk stringByAppendingPathComponent:@"filler"].fileSystemRepresentation, O_WRONLY | O_CREAT, 0600);
        char block[512] = { 1 };
        while (write(fd, block, sizeof block) == sizeof block) {}
        CHECK(errno == ENOSPC);
        close(fd);
        NSDate *start = NSDate.date;
        for (int i = 0; i < 3000; i++) [MGLog error:[NSError errorWithDomain:@"Full" code:i userInfo:@{ NSLocalizedDescriptionKey: @"no room for this" }] area:@"copy" path:nil to:nil];
        [MGLog text];
        [MGLog end];
        CHECK(-start.timeIntervalSinceNow < 5);
        CHECK([[NSString stringWithContentsOfFile:LogFile(@"log.txt") encoding:NSUTF8StringEncoding error:nil] containsString:@"first.txt"]);
        MGLog.folder = nil;
        [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", disk, @"-force"] folder:nil input:nil];
    }
    MGLog.folder = nil;
    MGLog.reports = nil;
}
