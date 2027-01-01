// Archives: the program that reads them, their names and passwords, and an archive as a folder of a panel.
#import "MGArchiveSpace.h"
#import "MGCarry.h"
#import "MGPack.h"
#import <zlib.h>

static NSString *Into(NSString *archive, NSString *inside) { NSString *top = [MGArchiveSpace pathInto:P(archive)]; return inside.length ? [top stringByAppendingPathComponent:inside] : top; }
static BOOL Pack(NSArray<NSString *> *paths, NSString *to, MGPackFormat format, NSString *password, NSError **error) {
    return [MGPack pack:paths to:P(to) format:format strength:MGPackNormal password:password moved:nil skipped:nil error:error];
}
static NSArray<NSString *> *Packed(NSString *archive) {
    MGArchive *a = [MGArchive open:P(archive) cancelled:nil error:nil];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<MGPacked *> *queue = [NSMutableArray arrayWithObjects:a.top, nil];
    for (NSUInteger i = 0; i < queue.count; i++) for (MGPacked *e in queue[i]->inside) { [names addObject:e->inside ? [e->path stringByAppendingString:@"/"] : e->path]; if (e->inside) [queue addObject:e]; }
    return [names sortedArrayUsingSelector:@selector(compare:)];
}
/// Copies paths of an archive out, as F5 does.
static MGJob *Out(NSArray<NSString *> *paths, NSString *to) {
    MakeFolder(to);
    __block MGJob *done;
    [MGTransfer transfer:paths to:P(to) move:NO conflict:MGConflictKeepBoth completion:^(MGJob *job) { done = job; }];
    CFAbsoluteTime end = CFAbsoluteTimeGetCurrent() + 60;
    while (!done && CFAbsoluteTimeGetCurrent() < end) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return done;
}
static void Python(NSString *script, NSString *out) {
    MGProcess *p = [MGProcess run:@"/usr/bin/python3" arguments:@[@"-c", script, P(out)] folder:nil input:nil];
    CHECK(!p.status, @"%@", p.errorText);
}

static void TestArchive(void) {
    Write(@"z/in/zażółć [1].txt", @"text"); Write(@"z/in/-dash", @"dash"); Write(@"z/in/sub/deep.txt", @"deep"); Write(@"z/in/sub/.DS_Store", @"x"); Write(@"z/in/sub/run.sh", @"#!/bin/sh");
    chmod(P(@"z/in/sub/run.sh").fileSystemRepresentation, 0755);
    symlink("deep.txt", P(@"z/in/sub/link").fileSystemRepresentation);
    MakeFolder(@"z/in/sub/nothing");
    SetDate(@"z/in/sub/deep.txt", 1700000000);
    NSArray *sources = @[P(@"z/in/zażółć [1].txt"), P(@"z/in/-dash"), P(@"z/in/sub")];
    NSArray *expected = @[@"-dash", @"sub/", @"sub/deep.txt", @"sub/link", @"sub/nothing/", @"sub/run.sh", @"zażółć [1].txt"];
    for (NSNumber *n in @[@(MGPackZip), @(MGPackTarGz), @(MGPackTarXz)]) {
        MGPackFormat f = n.unsignedCharValue;
        NSString *name = [@"z/a." stringByAppendingString:[MGPack endingOf:f]], *to = [@"z/out-" stringByAppendingString:[MGPack endingOf:f]];
        NSError *error;
        CHECK(Pack(sources, name, f, nil, &error), @"%@", error);
        CHECK(!Pack(sources, name, f, nil, nil), @"over a file");
        EQUAL(Packed(name), expected);
        MGArchive *a = [MGArchive open:P(name) cancelled:nil error:nil];
        EQUAL(a.format, [MGPack endingOf:f].uppercaseString);
        CHECK(a.fileCount == 5 && a.folderCount == 2 && !a.encrypted && !a.singleFolder && !a.missing && !a.hasOldNames, @"%lu %lu", (unsigned long)a.fileCount, (unsigned long)a.folderCount);
        CHECK([a at:@"sub"]->size == 21 && a.top->size == 29, @"%lld", a.top->size);
        CHECK(![a test:^BOOL(int64_t done, int64_t all) { return YES; }].count);
        MGJob *job = Out(@[Into(name, @"sub"), Into(name, @"zażółć [1].txt")], to);
        CHECK(job.state == MGJobDone, @"%@", job.detail);
        EQUAL(Read([to stringByAppendingString:@"/zażółć [1].txt"]), @"text");
        EQUAL(Read([to stringByAppendingString:@"/sub/deep.txt"]), @"deep");
        CHECK([MGFileOps isFolder:P([to stringByAppendingString:@"/sub/nothing"])] && ![MGFileOps exists:P([to stringByAppendingString:@"/-dash"])]);
        struct stat st;
        CHECK(!stat(P([to stringByAppendingString:@"/sub/run.sh"]).fileSystemRepresentation, &st) && (st.st_mode & 0777) == 0755, @"%o", st.st_mode);
        CHECK(!stat(P([to stringByAppendingString:@"/sub/deep.txt"]).fileSystemRepresentation, &st) && llabs((int64_t)st.st_mtime - 1700000000) <= 2, @"%ld", st.st_mtime);
        char target[64] = { 0 };
        CHECK(readlink(P([to stringByAppendingString:@"/sub/link"]).fileSystemRepresentation, target, 63) == 8 && !strcmp(target, "deep.txt"));
        for (NSString *left in [NSFileManager.defaultManager enumeratorAtPath:P(to)]) CHECK(![left.lastPathComponent hasPrefix:@".mg-"], @"%@", left);
    }
    NSError *error;
    CHECK(![MGArchive open:P(@"z/in/-dash") cancelled:nil error:&error] && error);

    // From many folders: side by side, and with their folders once two have the same name.
    Write(@"zm/a/one.txt", @"1"); Write(@"zm/b/-two.txt", @"2"); Write(@"zm/b/c/one.TXT", @"3");
    CHECK(Pack(@[P(@"zm/a/one.txt"), P(@"zm/b/-two.txt")], @"zm/flat.zip", MGPackZip, nil, nil));
    EQUAL(Packed(@"zm/flat.zip"), (@[@"-two.txt", @"one.txt"]));
    CHECK(Pack(@[P(@"zm/a/one.txt"), P(@"zm/b/-two.txt"), P(@"zm/b/c"), P(@"zm/b/c/one.TXT")], @"zm/inner.zip", MGPackZip, nil, nil));
    EQUAL(Packed(@"zm/inner.zip"), (@[@"-two.txt", @"c/", @"c/one.TXT", @"one.txt"]));
    CHECK(Pack(@[P(@"zm/a/one.txt"), P(@"zm/b/c/one.TXT")], @"zm/paths.zip", MGPackZip, nil, nil));
    EQUAL(Packed(@"zm/paths.zip"), (@[@"a/", @"a/one.txt", @"b/", @"b/c/", @"b/c/one.TXT"]));
    CHECK(!Pack(@[P(@"zm/missing")], @"zm/none.zip", MGPackZip, nil, &error) && error && ![MGFileOps exists:P(@"zm/none.zip")]);
    // What cannot be read is left out and told.
    Write(@"zm/locked/yes.txt", @"yes"); Write(@"zm/locked/no.txt", @"no");
    chmod(P(@"zm/locked/no.txt").fileSystemRepresentation, 0);
    NSArray<NSString *> *skipped;
    CHECK([MGPack pack:@[P(@"zm/locked")] to:P(@"zm/part.zip") format:MGPackZip strength:MGPackFast password:nil moved:nil skipped:&skipped error:&error], @"%@", error);
    CHECK(skipped.count == 1 && [skipped[0] hasPrefix:@"no.txt"], @"%@", skipped);
    EQUAL(Packed(@"zm/part.zip"), (@[@"locked/", @"locked/yes.txt"]));
    // Shorter, or closed, or gone in the middle of the work: begun again without it, whole, and nothing else is touched.
    chmod(P(@"zm/locked/no.txt").fileSystemRepresentation, 0600);
    NSMutableData *noise = [NSMutableData dataWithLength:3 << 20];
    arc4random_buf(noise.mutableBytes, noise.length);
    for (int round = 0; round < 30; round++) @autoreleasepool {
        MGPackFormat f = round % MGPackFormatCount;
        int way = round % 3;
        MakeFolder(@"zm/run");
        [noise writeToFile:P(@"zm/run/a.bin") atomically:NO]; [noise writeToFile:P(@"zm/run/b.bin") atomically:NO]; Write(@"zm/run/c.txt", @"last");
        NSString *to = [NSString stringWithFormat:@"zm/run%d.%@", round, [MGPack endingOf:f]], *victim = P(way == 1 ? @"zm/run/c.txt" : @"zm/run/b.bin"), *victimName = victim.lastPathComponent;
        __block BOOL done = NO;
        NSError *e;
        NSArray<NSString *> *out;
        BOOL good = [MGPack pack:@[P(@"zm/run")] to:P(to) format:f strength:MGPackFast password:nil moved:^BOOL(int64_t d, int64_t all, NSString *n) {
            if (!done && [n hasSuffix:way ? @"a.bin" : @"b.bin"]) { done = YES; if (!way) truncate(victim.fileSystemRepresentation, 300000); else if (way == 1) chmod(victim.fileSystemRepresentation, 0); else unlink(victim.fileSystemRepresentation); }
            return YES;
        } skipped:&out error:&e];
        CHECK(good && done, @"%d %@", round, e);
        CHECK(out.count == 1 && [out[0] hasPrefix:victimName], @"%d %@", round, out);
        EQUAL(Packed(to), (way == 1 ? @[@"run/", @"run/a.bin", @"run/b.bin"] : @[@"run/", @"run/a.bin", @"run/c.txt"]));
        CHECK(![[MGArchive open:P(to) cancelled:nil error:nil] test:^BOOL(int64_t d, int64_t all) { return YES; }].count, @"%d", round);
        CHECK([[NSData dataWithContentsOfFile:P(@"zm/run/a.bin")] isEqual:noise]);
        if (way == 1) chmod(victim.fileSystemRepresentation, 0600);
        [NSFileManager.defaultManager removeItemAtPath:P(@"zm/run") error:nil];
    }
    // The only file cannot be read: said, and nothing is made.
    chmod(P(@"zm/locked/no.txt").fileSystemRepresentation, 0); error = nil;
    CHECK(![MGPack pack:@[P(@"zm/locked/no.txt")] to:P(@"zm/alone.zip") format:MGPackZip strength:MGPackFast password:nil moved:nil skipped:nil error:&error] && [error.localizedDescription hasPrefix:@"no.txt: "], @"%@", error);
    CHECK(![MGFileOps exists:P(@"zm/alone.zip")]);
    // The same for a folder in which nothing can be read, and for a folder that is shut itself. An empty one is packed as it is.
    MakeFolder(@"zm/all/in"); Write(@"zm/all/in/a", @"1"); Write(@"zm/all/b", @"2"); MakeFolder(@"zm/closed"); MakeFolder(@"zm/empty");
    chmod(P(@"zm/all/in/a").fileSystemRepresentation, 0); chmod(P(@"zm/all/b").fileSystemRepresentation, 0); chmod(P(@"zm/closed").fileSystemRepresentation, 0);
    for (NSString *none in @[@"zm/all", @"zm/closed"]) for (MGPackFormat f = 0; f < MGPackFormatCount; f++) {
        error = nil;
        CHECK(![MGPack pack:@[P(none)] to:P(@"zm/alone.zip") format:f strength:MGPackFast password:nil moved:nil skipped:nil error:&error] && error && ![MGFileOps exists:P(@"zm/alone.zip")], @"%@ %d", none, f);
    }
    chmod(P(@"zm/closed").fileSystemRepresentation, 0700);
    CHECK(Pack(@[P(@"zm/empty")], @"zm/hollow.zip", MGPackZip, nil, nil));
    // Given up: nothing stays.
    CHECK(![MGPack pack:@[P(@"zm/locked")] to:P(@"zm/stop.zip") format:MGPackZip strength:MGPackFast password:nil moved:^BOOL(int64_t d, int64_t a, NSString *n) { return NO; } skipped:nil error:&error]);
    for (NSString *left in [NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"zm") error:nil]) CHECK(![left hasPrefix:@".mg-"] && ![left isEqualToString:@"stop.zip"], @"%@", left);
}

/// Archives that try to climb out of the folder, and names that cannot be together on a disk of a Mac.
static void TestHarmful(void) {
    MakeFolder(@"zh");
    Python(@"import sys,tarfile,io\nt=tarfile.open(sys.argv[1],'w')\n"
        "def f(n,b=b'x',**k):\n i=tarfile.TarInfo(n); i.size=len(b); i.mode=k.get('mode',0o644); t.addfile(i,io.BytesIO(b))\n"
        "def l(n,to,kind=tarfile.SYMTYPE):\n i=tarfile.TarInfo(n); i.type=kind; i.linkname=to; t.addfile(i)\n"
        "f('../up.txt'); f('/abs.txt'); f('a/../../b.txt'); f('C:\\\\win.txt'); f('ok\\\\..\\\\..\\\\w.txt')\n"
        "l('out','../..'); f('out/through.txt'); l('root','/etc'); l('deep/a/b','../..'); l('trick','deep/a/b/../../..'); l('good','deep/file.txt'); f('deep/file.txt',b'file'); l('hard','deep/file.txt',tarfile.LNKTYPE); l('gone','nowhere',tarfile.LNKTYPE)\n"
        "i=tarfile.TarInfo('pipe'); i.type=tarfile.FIFOTYPE; t.addfile(i)\n"
        "f('rights.sh',b'#!',mode=0o6777); f('a.txt',b'1'); f('a.txt',b'22'); f('A.TXT',b'333'); f('b',b'file'); f('b/c.txt',b'inside')\n"
        "f('caf\\u00e9',b'one'); f('cafe\\u0301',b'two'); t.close()", @"zh/evil.tar");
    MGArchive *a = [MGArchive open:P(@"zh/evil.tar") cancelled:nil error:nil];
    CHECK(a.unsafe.count == 4, @"%@", a.unsafe);   // "/abs.txt" is only taken below the folder
    MakeFolder(@"zh/in");
    MGJob *job = Out(@[Into(@"zh/evil.tar", nil)], @"zh/in/all");
    NSMutableArray<NSString *> *tops = [NSMutableArray array];
    for (MGPacked *e in a.top->inside) [tops addObject:Into(@"zh/evil.tar", e->path)];
    job = Out(tops, @"zh/in/all");
    CHECK(job.state == MGJobFailed && job.errorCount == 5, @"%lu %@", (unsigned long)job.errorCount, job.detail);   // out/, root, trick, gone, pipe
    NSArray *outside = [NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"zh") error:nil];
    EQUAL([outside sortedArrayUsingSelector:@selector(compare:)], (@[@"evil.tar", @"in"]));
    EQUAL(([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"zh/in") error:nil]), (@[@"all"]));
    struct stat st;
    CHECK(!lstat(P(@"zh/in/all/out/through.txt").fileSystemRepresentation, &st) && S_ISREG(st.st_mode));
    CHECK(!lstat(P(@"zh/in/all/rights.sh").fileSystemRepresentation, &st) && !(st.st_mode & 07000) && st.st_mode & 0100, @"%o", st.st_mode);
    CHECK(!lstat(P(@"zh/in/all/deep/a/b").fileSystemRepresentation, &st) && S_ISLNK(st.st_mode));
    CHECK(lstat(P(@"zh/in/all/root").fileSystemRepresentation, &st) && lstat(P(@"zh/in/all/trick").fileSystemRepresentation, &st) && lstat(P(@"zh/in/all/pipe").fileSystemRepresentation, &st));
    EQUAL(Read(@"zh/in/all/hard"), @"file");
    EQUAL(Read(@"zh/in/all/b/c.txt"), @"inside");
    NSMutableSet<NSString *> *texts = [NSMutableSet set];
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"zh/in/all") error:nil]) if (![MGFileOps isFolder:P([@"zh/in/all/" stringByAppendingString:n])]) [texts addObject:Read([@"zh/in/all/" stringByAppendingString:n]) ?: @""];
    CHECK([[NSSet setWithArray:(@[@"1", @"22", @"333", @"file", @"one", @"two"])] isSubsetOfSet:texts], @"%@", texts);
    // Cut in the middle, and something else with the right ending.
    CHECK(Pack(@[P(@"z/in")], @"zh/whole.zip", MGPackZip, nil, nil));
    NSData *whole = [NSData dataWithContentsOfFile:P(@"zh/whole.zip")];
    [[whole subdataWithRange:NSMakeRange(0, whole.length / 2)] writeToFile:P(@"zh/half.zip") atomically:NO];
    NSError *error;
    CHECK(![MGArchive open:P(@"zh/half.zip") cancelled:nil error:&error] && error);
    // A program that is not there, and one that says nothing sensible.
    NSString *before = MGReader.program;
    MGReader.program = P(@"zh/no-program"); error = nil;
    CHECK(![MGArchive open:P(@"zh/whole.zip") cancelled:nil error:&error]);
    EQUAL(error.localizedDescription, L(@"The part of the program that reads archives is missing. Install the program again."));
    MGReader.program = @"/bin/cat"; error = nil;
    CHECK(![MGArchive open:P(@"zh/whole.zip") cancelled:nil error:&error] && error);
    MGReader.program = before;
    // What came from the internet keeps its mark.
    setxattr(P(@"zh/whole.zip").fileSystemRepresentation, "com.apple.quarantine", "0081;00000000;Test;", 19, 0, 0);
    Out(@[Into(@"zh/whole.zip", @"in/-dash")], @"zh/marked");
    char mark[64];
    CHECK(getxattr(P(@"zh/marked/-dash").fileSystemRepresentation, "com.apple.quarantine", mark, sizeof mark, 0, 0) > 10);
}

static void TestLocked(void) {
    MakeFolder(@"zl");
    Write(@"zl/open.txt", @"open"); Write(@"zl/secret.txt", @"secret");
    MGProcess *made = [MGProcess run:@"/usr/bin/zip" arguments:@[@"-q", @"-P", @"right", @"a.zip", @"secret.txt"] folder:P(@"zl") input:nil];
    [MGProcess run:@"/usr/bin/zip" arguments:@[@"-q", @"a.zip", @"open.txt"] folder:P(@"zl") input:nil];
    CHECK(!made.status, @"%@", made.errorText);
    NSMutableArray<NSString *> *answers = [@[@"wrong", @"right"] mutableCopy];
    __block int asked = 0, again = 0;
    MGArchive.asks = ^NSString *(NSString *name, BOOL wrong) { @synchronized (answers) { asked++; again += wrong; NSString *a = answers.firstObject; if (a) [answers removeObjectAtIndex:0]; return a; } };
    [MGArchive forgetPasswords];
    MGArchive *a = [MGArchive open:P(@"zl/a.zip") cancelled:nil error:nil];
    CHECK(a.encrypted && !asked && ![a canRead:[a at:@"secret.txt"]] && [a canRead:[a at:@"open.txt"]]);
    MGJob *job = Out(@[Into(@"zl/a.zip", @"open.txt")], @"zl/one");
    CHECK(job.state == MGJobDone && !asked);
    job = Out(@[Into(@"zl/a.zip", @"open.txt"), Into(@"zl/a.zip", @"secret.txt")], @"zl/two");
    CHECK(job.state == MGJobDone && asked == 2 && again == 1, @"%d %d %@", asked, again, job.detail);
    EQUAL(Read(@"zl/two/secret.txt"), @"secret");
    // Known now, also for another archive.
    [MGProcess run:@"/usr/bin/zip" arguments:@[@"-q", @"-P", @"right", @"b.zip", @"secret.txt"] folder:P(@"zl") input:nil];
    job = Out(@[Into(@"zl/b.zip", @"secret.txt")], @"zl/three");
    CHECK(job.state == MGJobDone && asked == 2);
    // Nobody knows it: the work ends without a trace, and what needs no password can still be read.
    [MGArchive forgetPasswords];
    Write(@"zl/c.zip", @""); unlink(P(@"zl/c.zip").fileSystemRepresentation);
    [MGProcess run:@"/usr/bin/zip" arguments:@[@"-q", @"-P", @"other", @"c.zip", @"secret.txt"] folder:P(@"zl") input:nil];
    job = Out(@[Into(@"zl/c.zip", @"secret.txt")], @"zl/four");
    CHECK(job.state == MGJobCancelled && asked == 3, @"%ld %d", (long)job.state, asked);
    CHECK(![NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"zl/four") error:nil].count);
    MGArchive.asks = nil;
    [MGArchive forgetPasswords];
}

static void TestArchiveSpace(void) {
    MakeFolder(@"zs/in/photos/2026"); Write(@"zs/in/photos/2026/a.txt", @"first"); Write(@"zs/in/photos/b.txt", @"second"); Write(@"zs/in/photos/.hidden", @"h");
    CHECK(Pack(@[P(@"zs/in/photos")], @"zs/inner.zip", MGPackZip, nil, nil));
    CHECK(Pack(@[P(@"zs/inner.zip"), P(@"zs/in/photos/b.txt")], @"zs/outer.tar.gz", MGPackTarGz, nil, nil));
    NSString *top = Into(@"zs/outer.tar.gz", nil);
    MGArchiveSpace *space = [MGArchiveSpace at:top];
    CHECK(space && !space.archive && [MGSpaces canCopy:top]);
    NSError *error;
    NSArray<MGItem *> *list = [space list:top flat:NO cancelled:nil error:&error];
    CHECK(list.count == 3 && list[0]->isParent, @"%@", error);
    EQUAL(list[0]->leads, P(@"zs"));
    EQUAL([space titleOf:top], @"outer.tar.gz");
    EQUAL([space above:[top stringByAppendingPathComponent:@"x/y"]], [top stringByAppendingPathComponent:@"x"]);
    CHECK([space refuses:MGNeedWrite] && [space refuses:MGNeedDelete] && [space refuses:MGNeedMove] && [space refuses:MGNeedRealPath] && ![space refuses:MGNeedCopy]);
    CHECK([space isQuick:Find(list, @"b.txt")]);
    // An archive in an archive.
    NSString *inner = [MGArchiveSpace pathInto:[top stringByAppendingPathComponent:@"inner.zip"]], *folder = [inner stringByAppendingPathComponent:@"photos/2026"];
    MGArchiveSpace *deep = [MGArchiveSpace at:inner];
    list = [deep list:folder flat:NO cancelled:nil error:&error];
    CHECK(list.count == 2 && [deep.archive.singleFolder isEqualToString:@"photos"], @"%@", error);
    EQUAL([deep above:inner], top);
    EQUAL([MGArchiveSpace plain:folder], P(@"zs/outer.tar.gz/inner.zip/photos/2026"));
    EQUAL([MGArchiveSpace fromPlain:P(@"zs/outer.tar.gz/inner.zip/photos/2026")], folder);
    CHECK(![MGArchiveSpace fromPlain:P(@"zs/in/photos")] && ![MGArchiveSpace fromPlain:P(@"zs/nothing.zip/x")] && ![MGArchiveSpace fromPlain:@"/"]);
    EQUAL([MGArchiveSpace onDisk:folder], P(@"zs/outer.tar.gz"));
    EQUAL(@([deep measure:[inner stringByAppendingPathComponent:@"photos"] cancelled:nil]), @12);
    CHECK([deep list:inner flat:YES cancelled:nil error:nil].count == 4 && [deep below:inner cancelled:nil error:nil].count == 5);
    MGJob *job = Out(@[folder], @"zs/out");
    CHECK(job.state == MGJobDone, @"%@", job.detail);
    EQUAL(Read(@"zs/out/2026/a.txt"), @"first");
    // For a look: only this one file, readable for nobody else.
    CHECK([deep fetch:Find(list, @"a.txt") to:P(@"zs/look/a.txt") cancelled:nil error:&error], @"%@", error);
    EQUAL(Read(@"zs/look/a.txt"), @"first");
    CHECK(![deep fetch:Find(list, @"a.txt") to:P(@"zs/look/b.txt") cancelled:^BOOL { return YES; } error:nil] && ![MGFileOps exists:P(@"zs/look/b.txt")]);
    // Four deep at the most.
    NSString *p = P(@"zs/outer.tar.gz");
    for (int i = 0; i < 6; i++) { p = [MGArchiveSpace pathInto:p]; CHECK(([MGArchiveSpace at:p] != nil) == (i < 4), @"%d", i); p = [p stringByAppendingPathComponent:@"x.zip"]; }
    // Alike by what is in them.
    MGArchiveSpace *zip = [MGArchiveSpace at:Into(@"zs/inner.zip", nil)];
    MGItem *b = Find([zip list:Into(@"zs/inner.zip", @"photos") flat:NO cancelled:nil error:nil], @"b.txt");
    CHECK([zip item:b like:P(@"zs/in/photos/b.txt") cancelled:nil] == MGLikeSame);
    Write(@"zs/other.txt", @"sEcond"); Write(@"zs/longer.txt", @"seconds");
    CHECK([zip item:b like:P(@"zs/other.txt") cancelled:nil] == MGLikeDifferent && [zip item:b like:P(@"zs/longer.txt") cancelled:nil] == MGLikeDifferent);
    b = Find([space list:top flat:NO cancelled:nil error:nil], @"b.txt");
    CHECK([space item:b like:P(@"zs/in/photos/b.txt") cancelled:nil] == MGLikeSame);
    // The archive changes under the panel, and goes away.
    unlink(P(@"zs/inner.zip").fileSystemRepresentation);
    CHECK(Pack(@[P(@"zs/other.txt")], @"zs/inner.zip", MGPackZip, nil, nil));
    list = [zip list:zip.key flat:NO cancelled:nil error:nil];
    CHECK(list.count == 2 && Find(list, @"other.txt"));
    CHECK(![zip instead:zip.key]);
    unlink(P(@"zs/inner.zip").fileSystemRepresentation);
    EQUAL([zip instead:zip.key], P(@"zs"));
    CHECK(![zip list:zip.key flat:NO cancelled:nil error:&error] && error);
    // Work that begins just when unused copies are thrown away keeps its own.
    [deep list:inner flat:NO cancelled:nil error:nil];
    BOOL (^shows)(NSString *) = MGArchiveSpace.shows;
    __block BOOL began = NO;
    [space enter];
    MGArchiveSpace.shows = ^BOOL(NSString *key) { if (!began && [key isEqualToString:deep.key]) { began = YES; [deep enter]; } return NO; };
    [MGArchiveSpace sweep];
    CHECK(began && [MGFileOps exists:deep.archive.path], @"%@", deep.archive.path);
    MGArchiveSpace.shows = shows;
    [deep leave]; [space leave];
    // Nobody shows it any more.
    [space enter]; [MGArchiveSpace sweep];
    CHECK(space.archive && !deep.archive);
    [space leave]; [MGArchiveSpace sweep];
    CHECK(!space.archive);
    [MGArchiveSpace finish];
}

/// Archives of old programs for Windows: the names are in the code page of the language, and nothing says so.
static void TestOldNames(void) {
    NSString *before = MGLanguage.current;
    struct { __unsafe_unretained NSString *language, *page, *name; } cases[] = {
        { @"pl", @"cp852", @"Zażółć/gęślą [jaźń].txt" }, { @"pl", @"cp1250", @"Zdjęcia/Święta – Kraków.jpg" }, { @"pl", @"utf-8", @"Zażółć/gęślą.txt" },
        { @"cs", @"cp852", @"Příliš žluťoučký kůň.txt" }, { @"de", @"cp850", @"Größe über Straße.doc" }, { @"de", @"cp1252", @"Übersicht für Köln.doc" },
        { @"pt", @"cp850", @"Relatório de ações.txt" }, { @"uk", @"cp866", @"Моя тека/Рахунки.txt" }, { @"uk", @"cp1251", @"Світлини з моря.txt" },
        { @"ja", @"cp932", @"写真/表示テスト.txt" }, { @"zh-Hans", @"gb18030", @"照片/新建文件夹.txt" }, { @"ko", @"cp949", @"사진/새 폴더.txt" },
    };
    NSString *script = @"import sys,zipfile\nout,page=sys.argv[1:3]\nz=zipfile.ZipFile(out,'w')\nclass I(zipfile.ZipInfo):\n def _encodeFilenameFlags(s): return s.raw,0\n"
        "for k,n in enumerate(sys.argv[3:]):\n import unicodedata\n i=I(str(k)); i.create_system=0; i.raw=unicodedata.normalize('NFC',n).encode(page); z.writestr(i,'text')\nz.writestr('marked-\\u017c.txt','text')\nz.close()";
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        MGLanguage.current = cases[i].language;
        NSString *zip = [NSString stringWithFormat:@"old/%zu.zip", i], *out = [NSString stringWithFormat:@"old/%zu", i];
        MakeFolder(@"old");
        MGProcess *made = [MGProcess run:@"/usr/bin/python3" arguments:@[@"-c", script, P(zip), cases[i].page, cases[i].name, @"in\\plain.txt"] folder:nil input:nil];
        CHECK(!made.status, @"%@", made.errorText);
        MGArchive *a = [MGArchive open:P(zip) cancelled:nil error:nil];
        NSString *name = cases[i].name.precomposedStringWithCanonicalMapping;
        CHECK([a at:name] && [a at:@"in/plain.txt"] && [a at:@"marked-ż.txt"], @"%@ %@", cases[i].page, Packed(zip));
        CHECK(a.hasOldNames == ![cases[i].page isEqualToString:@"utf-8"], @"%@", cases[i].page);
        CHECK(Out(@[Into(zip, name)], out).state == MGJobDone && [MGFileOps exists:P([out stringByAppendingPathComponent:name.lastPathComponent])], @"%@", name);
    }
    // A wrong guess can be put right.
    MGLanguage.current = @"en";
    MGArchive *a = [MGArchive open:P(@"old/7.zip") cancelled:nil error:nil];
    [a readNamesAs:@"uk"];
    CHECK([a at:@"Моя тека/Рахунки.txt"] && a.folderCount == 2, @"%@", a.top->inside);
    MGLanguage.current = before;
}

/// What the files of an archive really contain: path, then its size and sum, or the error. They are read in one go, as F5 does.
static NSDictionary<NSString *, NSString *> *Sums(MGArchive *a) {
    NSMutableArray<MGPacked *> *files = [NSMutableArray array], *queue = [NSMutableArray arrayWithObject:a.top];
    for (NSUInteger i = 0; i < queue.count; i++) for (MGPacked *e in queue[i]->inside) { if (e->inside) [queue addObject:e]; else if (e->kind == MGPackedFile) [files addObject:e]; }
    NSMutableDictionary<NSString *, NSString *> *sums = [NSMutableDictionary dictionary];
    __block uLong sum = 0;
    __block int64_t size = 0;
    [a read:files cancelled:nil begun:^(MGPacked *e) { sum = crc32(0, NULL, 0); size = 0; }
       more:^BOOL(MGPacked *e, const void *bytes, NSUInteger length) { sum = crc32_z(sum, bytes, length); size += (int64_t)length; return YES; }
       over:^(MGPacked *e, NSError *error) { sums[e->path] = error ? [@"!" stringByAppendingString:error.localizedDescription] : [NSString stringWithFormat:@"%lld %lu", size, sum]; }];
    CHECK(sums.count == files.count, @"%@: %lu of %lu", a.path.lastPathComponent, (unsigned long)sums.count, (unsigned long)files.count);
    return sums;
}

/// The archives that the versions for all systems have to read alike, made by many programs. Then each one with a wrong byte or without
/// its end: a damaged file is never taken for a good one, and nothing waits forever.
static void TestCases(void) {
    NSString *folder = [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"../shared/archives/cases"], *before = MGLanguage.current;
    NSDictionary *all = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[folder stringByAppendingPathComponent:@"cases.json"]] options:0 error:nil];
    NSMutableDictionary<NSString *, NSString *> *passwords = [NSMutableDictionary dictionary];
    CHECK([all[@"cases"] count] >= 60);
    for (NSDictionary *c in all[@"cases"]) @autoreleasepool {
        NSString *name = c[@"files"][0], *password = c[@"password"], *path = [folder stringByAppendingPathComponent:name];
        passwords[name] = password;
        MGLanguage.current = c[@"language"] ?: @"en";
        [MGArchive forgetPasswords];
        __block int asked = 0;
        // Without a password, with a wrong one, and with the right one at last.
        if (password) {
            MGArchive.asks = ^NSString *(NSString *n, BOOL wrong) { return asked++ ? nil : @"wrong"; };
            MGArchive *closed = [MGArchive open:path cancelled:nil error:nil];
            CHECK(!closed == [c[@"names_need_password"] boolValue], @"%@", name);
            if (closed) for (NSString *said in Sums(closed).objectEnumerator) CHECK([said hasPrefix:@"!"] || [said hasPrefix:@"0 "], @"%@ was read: %@", name, said);
            CHECK(asked == 2, @"%@ asked %d", name, asked);
            MGArchive.asks = ^NSString *(NSString *n, BOOL wrong) { return wrong ? nil : password; };
        } else MGArchive.asks = ^NSString *(NSString *n, BOOL wrong) { asked++; return nil; };
        NSError *error;
        // Any part opens the whole.
        MGArchive *a = [MGArchive open:[folder stringByAppendingPathComponent:[c[@"files"] lastObject]] cancelled:nil error:&error];
        if (c[@"error"]) { CHECK(!a && error, @"%@", name); continue; }
        CHECK(a, @"%@: %@", name, error);
        if (!a) continue;
        CHECK([a.path isEqualToString:path] || a.parts.count == [c[@"files"] count], @"%@ %@", a.path, a.parts);
        CHECK(!a.missing && a.unsafe.count == [c[@"unsafe"] unsignedIntegerValue], @"%@ %@ %@", name, a.missing, a.unsafe);
        CHECK(a.hasOldNames == [c[@"has_old_names"] boolValue], @"%@", name);
        NSDictionary<NSString *, NSString *> *sums = Sums(a), *fails = c[@"fails"];
        BOOL usual = [c[@"entries"] isKindOfClass:NSString.class];
        for (NSDictionary *e in usual ? all[@"content"] : c[@"entries"]) {
            NSString *wanted = e[@"path"], *kind = e[@"kind"];
            MGPacked *found = [a at:wanted];
            CHECK(found, @"%@: %@ is not in %@", name, wanted, sums.allKeys);
            if (!found) continue;
            if (found->inside && [kind isEqualToString:@"link"]) continue;   // other files need it as a folder, so the link has got another name
            MGPackedKind right = ([kind isEqualToString:@"folder"] ? MGPackedFolder : [kind isEqualToString:@"link"] ? MGPackedLink : [kind isEqualToString:@"copy"] ? MGPackedCopy : found->kind);
            CHECK(found->kind == right, @"%@: %@ %d", name, wanted, found->kind);
            if (e[@"target"] && [kind isEqualToString:@"link"]) EQUAL(found->target, e[@"target"]);
            if (e[@"time"] && !found->inside) CHECK(llabs((int64_t)found->time - [e[@"time"] longLongValue]) <= 14 * 3600, @"%@: %@ %ld", name, wanted, found->time);
            if (fails[wanted]) CHECK([sums[wanted] hasPrefix:@"!"], @"%@: %@ %@", name, wanted, sums[wanted]);
            else if (!fails && e[@"crc"] && found->kind == MGPackedFile && !c[@"same_names"]) {
                CHECK(([sums[wanted] hasSuffix:[NSString stringWithFormat:@" %@", e[@"crc"]]]), @"%@: %@ %@", name, wanted, sums[wanted]);
                if ([e[@"size"] isKindOfClass:NSNumber.class]) CHECK(found->size == [e[@"size"] longLongValue], @"%@: %@", name, wanted);
            }
        }
        if (!password) CHECK(!asked, @"%@", name);
        NSArray<NSString *> *bad = [a test:^BOOL(int64_t done, int64_t whole) { return YES; }];
        CHECK(bad && (bad.count > 0) == (fails != nil), @"%@: %@", name, bad);
    }
    MGLanguage.current = before;
    NSMutableDictionary<NSString *, NSString *> *good = [NSMutableDictionary dictionary];
    for (NSDictionary *e in all[@"content"]) if ([e[@"kind"] isEqualToString:@"file"]) good[e[@"path"]] = [NSString stringWithFormat:@"%@ %@", e[@"size"], e[@"crc"]];
    MGArchive.asks = ^NSString *(NSString *n, BOOL wrong) { return wrong ? nil : passwords[NSThread.currentThread.threadDictionary[@"case"]]; };
    [MGArchive forgetPasswords];
    MakeFolder(@"zc");
    enum { Turns = 24 };
    NSArray<NSString *> *names = all[@"damage"];
    NSLock *lock = [NSLock new];
    __block double slowest = 0;
    __block NSUInteger silent = 0;
    dispatch_apply(names.count * Turns, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) { @autoreleasepool {
        NSString *name = names[i / Turns], *path = P([NSString stringWithFormat:@"zc/%zu/%@", i, name]);
        int turn = i % Turns;
        NSMutableData *bytes = [NSMutableData dataWithContentsOfFile:[folder stringByAppendingPathComponent:name]];
        NSUInteger at = bytes.length * (NSUInteger)(2 * (turn / 2) + 1) / Turns;
        if (turn % 2) bytes.length = at; else ((uint8_t *)bytes.mutableBytes)[at] ^= 1 << (turn / 2 % 8);
        [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [bytes writeToFile:path atomically:NO];
        NSThread.currentThread.threadDictionary[@"case"] = name;
        CFAbsoluteTime since = CFAbsoluteTimeGetCurrent();
        MGArchive *a = [MGArchive open:path cancelled:nil error:nil];
        NSDictionary<NSString *, NSString *> *sums = a ? Sums(a) : nil;
        double took = CFAbsoluteTimeGetCurrent() - since;
        [lock lock];
        slowest = MAX(slowest, took);
        // A wrong byte in a name or a date is not seen by every format, but it does not touch the content.
        for (NSString *p in sums) if (good[p] && ![sums[p] hasPrefix:@"!"] && ![sums[p] isEqualToString:good[p]]) { silent++; CHECK(NO, @"%@ %d: %@ is wrong without a word: %@", name, turn, p, sums[p]); }
        [lock unlock];
    } });
    CHECK(!silent && slowest < 20, @"%lu %.1f s", (unsigned long)silent, slowest);
    MGArchive.asks = nil;
    [MGArchive forgetPasswords];
}

static void FindReader(void) {
    const char *program = getenv("MG_READER");
    MGReader.program = program ? @(program) : [NSFileManager.defaultManager.currentDirectoryPath stringByAppendingPathComponent:@"build/read-archive"];
    [MGSpaces kind:@"archive:" made:^id<MGSpace>(NSString *key) { return [MGArchiveSpace new:key]; }];
}
static void TestArchives(void) { TestArchive(); TestHarmful(); TestLocked(); TestArchiveSpace(); TestOldNames(); TestCases(); }
