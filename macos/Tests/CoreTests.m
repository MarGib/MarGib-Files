// Tests of everything below the interface. They work only inside a fresh temporary folder.
//   ./build.sh test
#import "NCArchive.h"
#import "NCDirectory.h"
#import "NCFileOps.h"
#import "NCHistory.h"
#import "NCImport.h"
#import "NCLocalization.h"
#import "NCProcess.h"
#import "NCRemote.h"
#import "NCSubtitles.h"
#import "NCTools.h"
#import "NCTransfer.h"
#import "NCUpdate.h"
#import <CommonCrypto/CommonCrypto.h>
#import <CommonCrypto/CommonKeyDerivation.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <sys/xattr.h>

static int failures, checks;
static NSString *root;

#define CHECK(condition, ...) do { checks++; if (!(condition)) { failures++; \
    fprintf(stderr, "FAIL %s:%d  %s  %s\n", __func__, __LINE__, #condition, [NSString stringWithFormat:@"" __VA_ARGS__].UTF8String); } } while (0)
#define EQUAL(a, b) do { id _a = (a), _b = (b); CHECK([_a isEqual:_b], @"got %@, expected %@", _a, _b); } while (0)

static NSString *P(NSString *relative) { return [root stringByAppendingPathComponent:relative]; }
static void Write(NSString *relative, NSString *text) {
    [NSFileManager.defaultManager createDirectoryAtPath:P(relative).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:P(relative) atomically:NO encoding:NSUTF8StringEncoding error:nil];
}
static NSString *Read(NSString *relative) { return [NSString stringWithContentsOfFile:P(relative) encoding:NSUTF8StringEncoding error:nil]; }
static void MakeFolder(NSString *relative) { [NSFileManager.defaultManager createDirectoryAtPath:P(relative) withIntermediateDirectories:YES attributes:nil error:nil]; }
static void SetDate(NSString *relative, time_t t) {
    struct timeval times[2] = { { t, 0 }, { t, 0 } };
    utimes(P(relative).fileSystemRepresentation, times);
}
static NSArray<NSString *> *Names(NSArray<NCItem *> *items) {
    NSMutableArray *names = [NSMutableArray array];
    for (NCItem *it in items) if (!it->isParent) [names addObject:it->name.precomposedStringWithCanonicalMapping];
    return names;
}
static NCItem *Find(NSArray<NCItem *> *items, NSString *name) {
    for (NCItem *it in items) if ([it->name isEqualToString:name]) return it;
    return nil;
}
static NCJob *Transfer(NSArray<NSString *> *paths, NSString *to, BOOL move, NCConflict conflict) {
    NSMutableArray *full = [NSMutableArray array];
    for (NSString *p in paths) [full addObject:P(p)];
    __block BOOL done = NO;
    NCJob *job = [NCTransfer transfer:full to:P(to) move:move conflict:conflict bufferKB:256 completion:^(NCJob *j) { done = YES; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return job;
}
/// Nothing may be left behind by an interrupted or refused operation.
static void CheckNoTemporaryFiles(void) {
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:root]) CHECK(![f.lastPathComponent hasPrefix:@".nc-"], @"%@", f);
}

static void TestListing(void) {
    for (NSString *n in @[@"file10.txt", @"file2.txt", @"File1.txt", @"żółw.jpg", @"zebra.jpg", @".hidden"]) Write([@"list" stringByAppendingPathComponent:n], n);
    MakeFolder(@"list/folder"); MakeFolder(@"list/Tool.app");
    symlink("folder", P(@"list/link").fileSystemRepresentation);
    symlink("nowhere", P(@"list/broken").fileSystemRepresentation);
    chmod(P(@"list/zebra.jpg").fileSystemRepresentation, 0444);
    [[NSURL fileURLWithPath:P(@"list/file2.txt")] setResourceValue:@6 forKey:NSURLLabelNumberKey error:nil];

    NSError *error = nil;
    NSMutableArray<NCItem *> *items = [NCDirectory list:P(@"list") showHidden:NO error:&error];
    CHECK(!error);
    CHECK(items[0]->isParent);
    EQUAL(items[0].path, root);
    [NCDirectory sort:items by:NCSortName ascending:YES];
    EQUAL(Names(items), (@[@"folder", @"link", @"Tool.app", @"broken", @"File1.txt", @"file2.txt", @"file10.txt", @"zebra.jpg", @"żółw.jpg"]));
    EQUAL(@(Find(items, @"file10.txt")->size), @10);
    EQUAL(@(Find(items, @"file2.txt")->tag), @(NCTagRed));
    CHECK(Find(items, @"link")->isFolder && (Find(items, @"link")->attributes & NCAttrLink));
    CHECK(!Find(items, @"broken")->isFolder);
    CHECK(Find(items, @"Tool.app")->isPackage && Find(items, @"Tool.app")->kind == NCKindApp);
    EQUAL(Find(items, @"zebra.jpg").attributesText, @"R");
    EQUAL(@(Find(items, @"zebra.jpg")->kind), @(NCKindImage));
    CHECK(Find([NCDirectory list:P(@"list") showHidden:YES error:nil], @".hidden")->attributes & NCAttrHidden);

    [NCDirectory sort:items by:NCSortSize ascending:NO foldersFirst:YES];
    BOOL files = NO, mixed = NO;
    for (NCItem *it in items) { if (!it->isFolder) files = YES; else if (files) mixed = YES; }
    CHECK(files && !mixed);
    [NCDirectory sort:items by:NCSortSize ascending:NO];
    CHECK(items[0]->isParent);
    EQUAL(Names(items)[0], @"żółw.jpg");
    [NCDirectory list:P(@"missing") showHidden:NO error:&error];
    CHECK(error);
}

/// A folder that several cores read at once: nothing lost, nothing twice, every value with its own name.
static void TestLargeListing(void) {
    NSString *folder = P(@"large");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    enum { Count = 6000 };
    for (int i = 0; i < Count; i++) [[NSMutableData dataWithLength:i % 97] writeToFile:[folder stringByAppendingFormat:@"/%d", i] atomically:NO];
    for (int turn = 0; turn < 5; turn++) {
        NSMutableArray<NCItem *> *items = [NCDirectory list:folder showHidden:NO error:nil];
        CHECK(items.count == Count + 1 && items[0]->isParent);
        BOOL right = YES;
        for (NCItem *it in items) if (!it->isParent && it->size != it->name.intValue % 97) right = NO;
        CHECK(right && [NSSet setWithArray:[items valueForKey:@"path"]].count == Count + 1);
        [NCDirectory sort:items by:NCSortName ascending:YES];
        for (int i = 0; i < Count && right; i++) right = items[i + 1]->name.intValue == i;
        CHECK(right);
    }
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

static void TestSizes(void) {
    Write(@"size/a/b/c.txt", @"12345");
    Write(@"size/d.txt", @"123");
    symlink("/", P(@"size/loop").fileSystemRepresentation);
    int64_t n = [NCDirectory measure:P(@"size/a") cancelled:nil];
    EQUAL(@(n), @5);
    EQUAL(@([NCDirectory measure:P(@"size/a") cancelled:^BOOL { return YES; }]), @(-1));
    [NCDirectory cacheSize:5 of:P(@"size/a")];
    CHECK(Find([NCDirectory list:P(@"size") showHidden:NO error:nil], @"a")->sizeKnown);
    [NCDirectory invalidateSizeOf:P(@"size/a/b")];
    CHECK(![NCDirectory cachedSizeOf:P(@"size/a")]);
}

static void TestCopy(void) {
    Write(@"c/src/one.txt", @"one");
    Write(@"c/src/sub/two.txt", @"two");
    MakeFolder(@"c/src/empty"); MakeFolder(@"c/dst");
    symlink("one.txt", P(@"c/src/link").fileSystemRepresentation);
    setxattr(P(@"c/src/one.txt").fileSystemRepresentation, "user.test", "x", 1, 0, 0);
    chmod(P(@"c/src/sub").fileSystemRepresentation, 0555);
    SetDate(@"c/src/one.txt", 1000000000);

    NCJob *job = Transfer(@[@"c/src"], @"c/dst", NO, NCConflictSkip);
    EQUAL(@(job.state), @(NCJobDone));
    EQUAL(Read(@"c/dst/src/one.txt"), @"one");
    EQUAL(Read(@"c/dst/src/sub/two.txt"), @"two");
    CHECK([NCFileOps isFolder:P(@"c/dst/src/empty")]);
    EQUAL([NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:P(@"c/dst/src/link") error:nil], @"one.txt");
    CHECK(getxattr(P(@"c/dst/src/one.txt").fileSystemRepresentation, "user.test", NULL, 0, 0, 0) == 1);
    EQUAL(@([NCItem itemAtPath:P(@"c/dst/src/one.txt")]->modified), @1000000000);
    struct stat st;
    stat(P(@"c/dst/src/sub").fileSystemRepresentation, &st);
    CHECK((st.st_mode & 0777) == 0555);
    chmod(P(@"c/src/sub").fileSystemRepresentation, 0755);
    chmod(P(@"c/dst/src/sub").fileSystemRepresentation, 0755);

    // The three answers to a conflict.
    Write(@"c/src/one.txt", @"newer");
    EQUAL([NCTransfer conflictsOf:@[P(@"c/src")] in:P(@"c/dst")], @[@"src"]);
    Transfer(@[@"c/src"], @"c/dst", NO, NCConflictSkip);
    EQUAL(Read(@"c/dst/src/one.txt"), @"one");
    Transfer(@[@"c/src/one.txt"], @"c/dst/src", NO, NCConflictKeepBoth);
    EQUAL(Read(@"c/dst/src/one.txt"), @"one");
    EQUAL(Read(@"c/dst/src/one_copy.txt"), @"newer");
    Write(@"c/dst/src/extra.txt", @"stays");
    Transfer(@[@"c/src"], @"c/dst", NO, NCConflictReplace);
    EQUAL(Read(@"c/dst/src/one.txt"), @"newer");
    EQUAL(Read(@"c/dst/src/extra.txt"), @"stays");

    // "Replace older" decides for every file, also inside folders.
    Write(@"c/age/src/old.txt", @"arrives"); Write(@"c/age/src/new.txt", @"arrives"); Write(@"c/age/src/same.txt", @"arrives");
    Write(@"c/age/dst/src/old.txt", @"there"); Write(@"c/age/dst/src/new.txt", @"there"); Write(@"c/age/dst/src/same.txt", @"there");
    for (NSString *f in @[@"src/old.txt", @"dst/src/new.txt", @"src/same.txt", @"dst/src/same.txt"]) SetDate([@"c/age/" stringByAppendingString:f], 1500000000);
    for (NSString *f in @[@"dst/src/old.txt", @"src/new.txt"]) SetDate([@"c/age/" stringByAppendingString:f], 1400000000);
    EQUAL(@(Transfer(@[@"c/age/src"], @"c/age/dst", NO, NCConflictReplaceOlder).state), @(NCJobDone));
    EQUAL(Read(@"c/age/dst/src/old.txt"), @"arrives");
    EQUAL(Read(@"c/age/dst/src/new.txt"), @"there");
    EQUAL(Read(@"c/age/dst/src/same.txt"), @"there");
    EQUAL(@(Transfer(@[@"c/age/src/old.txt", @"c/age/src/new.txt"], @"c/age/dst/src", YES, NCConflictReplaceOlder).state), @(NCJobDone));
    EQUAL(Read(@"c/age/src/new.txt"), @"arrives");

    // Into the same folder makes a copy, into itself is refused.
    Transfer(@[@"c/src/one.txt"], @"c/src", NO, NCConflictReplace);
    EQUAL(Read(@"c/src/one_copy.txt"), @"newer");
    EQUAL(@(Transfer(@[@"c/src"], @"c/src/sub", NO, NCConflictReplace).state), @(NCJobFailed));
    CHECK(![NCFileOps exists:P(@"c/src/sub/src")]);
    symlink("src/sub", P(@"c/alias").fileSystemRepresentation);
    EQUAL(@(Transfer(@[@"c/src"], @"c/alias", YES, NCConflictReplace).state), @(NCJobFailed));

    // A file never replaces a folder; a hard link to the source is left alone.
    MakeFolder(@"c/clash/one.txt");
    Write(@"c/clash/one.txt/keep", @"keep");
    EQUAL(@(Transfer(@[@"c/src/one.txt"], @"c/clash", YES, NCConflictReplace).state), @(NCJobFailed));
    EQUAL(Read(@"c/clash/one.txt/keep"), @"keep");
    EQUAL(Read(@"c/src/one.txt"), @"newer");
    MakeFolder(@"c/hard");
    link(P(@"c/src/one.txt").fileSystemRepresentation, P(@"c/hard/one.txt").fileSystemRepresentation);
    Transfer(@[@"c/src/one.txt"], @"c/hard", YES, NCConflictReplace);
    EQUAL(Read(@"c/src/one.txt"), @"newer");
    CheckNoTemporaryFiles();
}

static void TestMove(void) {
    Write(@"m/a/x.txt", @"x"); Write(@"m/a/sub/y.txt", @"y"); MakeFolder(@"m/b");
    EQUAL(@(Transfer(@[@"m/a"], @"m/b", YES, NCConflictSkip).state), @(NCJobDone));
    EQUAL(Read(@"m/b/a/sub/y.txt"), @"y");
    CHECK(![NCFileOps exists:P(@"m/a")]);

    // Merging: what was skipped has to stay at the source.
    Write(@"m/a/x.txt", @"other"); Write(@"m/a/new.txt", @"new");
    Transfer(@[@"m/a"], @"m/b", YES, NCConflictSkip);
    EQUAL(Read(@"m/b/a/x.txt"), @"x");
    EQUAL(Read(@"m/b/a/new.txt"), @"new");
    EQUAL(Read(@"m/a/x.txt"), @"other");
    CHECK(![NCFileOps exists:P(@"m/a/new.txt")]);
    Transfer(@[@"m/a"], @"m/b", YES, NCConflictReplace);
    EQUAL(Read(@"m/b/a/x.txt"), @"other");
    CHECK(![NCFileOps exists:P(@"m/a")]);
}

static NCAction *Perform(NCAction *action, BOOL undo, BOOL expected) {
    __block NCAction *rest;
    __block BOOL finished = NO;
    NCJob *job = [NCTransfer perform:action undo:undo completion:^(NCJob *j, NCAction *done, NCAction *failed) { rest = expected ? done : failed; finished = YES; }];
    while (!finished) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    CHECK((job.state == NCJobDone) == expected, @"%@", job.detail);
    return rest;
}

/// Another volume, where neither cloning nor renaming works. Skipped when a disk image cannot be attached.
static void TestOtherVolume(void) {
    NSString *image = P(@"disk.dmg"), *mount = P(@"disk");
    MakeFolder(@"disk");
    if ([NCProcess run:@"/usr/bin/hdiutil" arguments:@[@"create", @"-size", @"60m", @"-fs", @"ExFAT", @"-volname", @"NCTest", image] folder:nil input:nil].status
        || [NCProcess run:@"/usr/bin/hdiutil" arguments:@[@"attach", image, @"-nobrowse", @"-mountpoint", mount] folder:nil input:nil].status) {
        fprintf(stderr, "skipped: no disk image\n");
        return;
    }
    NSMutableData *big = [NSMutableData dataWithLength:20 << 20];
    arc4random_buf(big.mutableBytes, big.length);
    MakeFolder(@"v/folder/sub");
    [big writeToFile:P(@"v/folder/sub/big.bin") atomically:NO];
    Write(@"v/folder/small.txt", @"small");
    NCJob *job = Transfer(@[@"v/folder"], @"disk", NO, NCConflictSkip);
    EQUAL(@(job.state), @(NCJobDone));
    EQUAL([NSData dataWithContentsOfFile:P(@"disk/folder/sub/big.bin")], big);
    NCAction *action = Transfer(@[@"disk/folder"], @"v/folder", YES, NCConflictSkip).action;
    action = Perform(action, YES, YES);   // back to the other disk
    EQUAL([NSData dataWithContentsOfFile:P(@"disk/folder/sub/big.bin")], big);
    CHECK(![NCFileOps exists:P(@"v/folder/folder")]);
    Perform(action, NO, YES);
    EQUAL([NSData dataWithContentsOfFile:P(@"v/folder/folder/sub/big.bin")], big);
    CHECK(![NCFileOps exists:P(@"disk/folder")]);

    // Replacing on another disk: the new one arrives, and nothing is left beside it.
    Write(@"v/r/same.txt", @"new"); Write(@"disk/same.txt", @"old");
    EQUAL(@(Transfer(@[@"v/r/same.txt"], @"disk", YES, NCConflictReplace).state), @(NCJobDone));
    EQUAL(Read(@"disk/same.txt"), @"new");
    CHECK(![NCFileOps exists:P(@"v/r/same.txt")]);
    CheckNoTemporaryFiles();
    // A file that somebody still writes to while it is being moved keeps its original.
    [big writeToFile:P(@"v/log.bin") atomically:NO];
    dispatch_semaphore_t stop = dispatch_semaphore_create(0), stopped = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        int fd = open(P(@"v/log.bin").fileSystemRepresentation, O_WRONLY | O_APPEND);
        while (dispatch_semaphore_wait(stop, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC))) write(fd, "x", 1);
        close(fd);
        dispatch_semaphore_signal(stopped);
    });
    EQUAL(@(Transfer(@[@"v/log.bin"], @"disk", YES, NCConflictSkip).state), @(NCJobFailed));
    dispatch_semaphore_signal(stop);
    dispatch_semaphore_wait(stopped, DISPATCH_TIME_FOREVER);
    CHECK([NCFileOps exists:P(@"v/log.bin")]);
    [NSFileManager.defaultManager removeItemAtPath:P(@"disk/log.bin") error:nil];
    // The disk is pulled out in the middle: every file is still on one of the two.
    for (int i = 0; i < 300; i++) Write([NSString stringWithFormat:@"v/many/%d.txt", i], @"kept");

    // Two jobs on one external disk take turns.
    MakeFolder(@"disk/one"); MakeFolder(@"disk/two");
    __block int finished = 0;
    BOOL waited = NO;
    NSArray<NCJob *> *jobs = @[[NCTransfer transfer:@[P(@"v/folder/sub")] to:P(@"disk/one") move:NO conflict:NCConflictSkip bufferKB:64 completion:^(NCJob *j) { finished++; }],
                               [NCTransfer transfer:@[P(@"v/folder/small.txt")] to:P(@"disk/two") move:NO conflict:NCConflictSkip bufferKB:64 completion:^(NCJob *j) { finished++; }],
                               [NCTransfer transfer:@[P(@"v/folder/small.txt")] to:P(@"disk/one") move:NO conflict:NCConflictSkip bufferKB:64 completion:^(NCJob *j) { finished++; }]];
    while (finished < 3) {
        for (NCJob *j in jobs) waited |= j.waiting;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.0002]];
    }
    CHECK(waited);
    for (NCJob *j in jobs) EQUAL(@(j.state), @(NCJobDone));
    EQUAL(Read(@"disk/two/small.txt"), @"small");
    [NSFileManager.defaultManager removeItemAtPath:P(@"disk/one") error:nil];

    // Too big for what is left: fails, keeps the source, cleans up.
    [[NSMutableData dataWithLength:70 << 20] writeToFile:P(@"v/huge.bin") atomically:NO];
    EQUAL(@(Transfer(@[@"v/huge.bin"], @"disk", YES, NCConflictSkip).state), @(NCJobFailed));
    CHECK([NCFileOps exists:P(@"v/huge.bin")]);
    CHECK(![NCFileOps exists:P(@"disk/huge.bin")]);

    // Cancel in the middle.
    __block BOOL done = NO;
    job = [NCTransfer transfer:@[P(@"v/folder")] to:P(@"disk") move:YES conflict:NCConflictSkip bufferKB:64 completion:^(NCJob *j) { done = YES; }];
    [job cancel];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    EQUAL(@(job.state), @(NCJobCancelled));
    EQUAL([NSData dataWithContentsOfFile:P(@"v/folder/folder/sub/big.bin")], big);
    CheckNoTemporaryFiles();
    done = NO;
    job = [NCTransfer transfer:@[P(@"v/many")] to:P(@"disk") move:YES conflict:NCConflictSkip bufferKB:64 completion:^(NCJob *j) { done = YES; }];
    while (!done && job.fraction < 0.3) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.0005]];
    [NCProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", mount, @"-force"] folder:nil input:nil];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    NSUInteger here = 0;
    for (int i = 0; i < 300; i++) here += [Read([NSString stringWithFormat:@"v/many/%d.txt", i]) isEqual:@"kept"];
    printf("pulled out: %s, %lu of 300 originals kept, %s\n", job.state == NCJobFailed ? "reported" : "finished before", here, job.detail.UTF8String);
    CHECK(here == 300 || job.state == NCJobDone);
}

static void TestSubtitles(void) {
    NSArray<NCCue *> *c = [NCSubtitles read:@"\uFEFF1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Zażółć</i>\r\ngęślą\r\n\r\n2\r\n01:00:05,000 --> 01:00:06,000\r\n{\\an8}Koniec\r\n" fps:0];
    CHECK(c.count == 2 && c[0]->from == 1.5 && c[0]->to == 3 && c[1]->from == 3605);
    EQUAL(c[0]->text, @"Zażółć\ngęślą"); EQUAL(c[1]->text, @"Koniec");
    c = [NCSubtitles read:@"1\n00:00:01,000 --> 00:00:02,000\nA\n2\n00:00:03,000 --> 00:00:04,000\nB" fps:0];   // no empty line between them
    CHECK(c.count == 2); EQUAL(c[0]->text, @"A"); EQUAL(c[1]->text, @"B");
    c = [NCSubtitles read:@"WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nHi" fps:0];
    CHECK(c.count == 1 && c[0]->from == 1 && c[0]->to == 2); EQUAL(c[0]->text, @"Hi");
    c = [NCSubtitles read:@"{1}{1}25\n{25}{50}/Raz|{y:i}dwa\n{100}{125}Trzy" fps:30];
    CHECK(c.count == 2 && c[0]->from == 1 && c[0]->to == 2 && c[1]->from == 4); EQUAL(c[0]->text, @"Raz\ndwa");
    CHECK([NCSubtitles read:@"{60}{120}x" fps:30][0]->from == 2);
    c = [NCSubtitles read:@"[10][25]/Raz|dwa" fps:0];
    CHECK(c.count == 1 && c[0]->from == 1 && c[0]->to == 2.5); EQUAL(c[0]->text, @"Raz\ndwa");
    c = [NCSubtitles read:@"00:00:01:Raz\n00:00:03:Dwa" fps:0];
    CHECK(c.count == 2 && c[0]->to == 3 && c[1]->to == 8); EQUAL(c[0]->text, @"Raz");
    c = [NCSubtitles read:@"[Events]\nDialogue: 0,0:00:05.00,0:00:06.50,Default,,0,0,0,,{\\b1}Tak, no\\Nnie\nDialogue: 0,0:00:01.00,0:00:07.00,Default,,0,0,0,,Tło" fps:0];
    CHECK(c.count == 2 && c[0]->from == 1);   // sorted
    EQUAL([NCSubtitles textIn:c at:5.5], @"Tło\nTak, no\nnie"); EQUAL([NCSubtitles textIn:c at:6.8], @"Tło");
    CHECK(![NCSubtitles textIn:c at:0.5] && ![NCSubtitles textIn:c at:7] && ![NCSubtitles textIn:@[] at:1]);
    CHECK([NCSubtitles read:@"" fps:0].count == 0 && [NCSubtitles read:@"{}{}[\n::\n-->\nDialogue:" fps:0].count <= 1);

    for (NSString *f in @[@"v/Film.mkv", @"v/Film.en.srt", @"v/Film.srt", @"v/Film 2.mp4", @"v/Other.srt", @"v/notes.txt", @"v/Napisy/Film.pl.sub"]) Write(f, @"x");
    NSUInteger sure = 0;
    NSArray *files = [NCSubtitles filesFor:P(@"v/Film.mkv") sure:&sure];
    CHECK(files.count == 4 && sure == 3 && ![files containsObject:P(@"v/notes.txt")]);
    EQUAL(files[0], P(@"v/Film.srt")); EQUAL(files.lastObject, P(@"v/Other.srt"));
    [NCSubtitles filesFor:P(@"v/Film 2.mp4") sure:&sure];
    CHECK(sure == 0);                         // offered, not taken
    Write(@"v/Film 2.srt", @"x");
    [NCSubtitles filesFor:P(@"v/Film.mkv") sure:&sure];
    CHECK(sure == 3);                         // those of the second part are not for the first
    Write(@"w/Movie.2026.mp4", @"x"); Write(@"w/napisy-pl.srt", @"x");
    files = [NCSubtitles filesFor:P(@"w/Movie.2026.mp4") sure:&sure];
    CHECK(files.count == 1 && sure == 1);     // the only film of the folder
    for (NSString *f in @[@"s/Show.S01E02.1080p.mp4", @"s/Show.S01E03.mp4", @"s/show 1x02 pl.srt", @"s/show 1x03 pl.srt"]) Write(f, @"x");
    files = [NCSubtitles filesFor:P(@"s/Show.S01E02.1080p.mp4") sure:&sure];
    CHECK(sure == 1); EQUAL(files[0], P(@"s/show 1x02 pl.srt"));
}

/// Saving a text replaces all of it or nothing, and the file stays the same one to everybody else.
static void TestWrite(void) {
    Write(@"w/a.txt", @"old");
    const char *path = P(@"w/a.txt").fileSystemRepresentation;
    chmod(path, 0640);
    setxattr(path, "test", "mark", 4, 0, 0);
    NSData *text = [@"new" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK([NCFileOps write:text to:P(@"w/a.txt") error:nil]);
    EQUAL(Read(@"w/a.txt"), @"new");
    struct stat st;
    char mark[8] = "";
    CHECK(!stat(path, &st));
    EQUAL(@(st.st_mode & 0777), @0640);
    CHECK(getxattr(path, "test", mark, 7, 0, 0) == 4 && !strcmp(mark, "mark"));
    CHECK(time(NULL) - st.st_mtime < 5);
    link(path, P(@"w/b.txt").fileSystemRepresentation);
    symlink("a.txt", P(@"w/c.txt").fileSystemRepresentation);
    CHECK([NCFileOps write:[@"link" dataUsingEncoding:NSUTF8StringEncoding] to:P(@"w/c.txt") error:nil]);
    EQUAL(Read(@"w/b.txt"), @"link");
    CHECK(!lstat(P(@"w/c.txt").fileSystemRepresentation, &st) && S_ISLNK(st.st_mode));
    CHECK(![NCFileOps write:text to:P(@"w/none/a.txt") error:nil]);
    EQUAL(@([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"w") error:nil].count), @3);
}

static void TestFileOps(void) {
    // Without full access macOS asks about these; with it nothing is guarded.
    BOOL asks = !NCDirectory.hasFullAccess;
    NSString *home = NSHomeDirectory();
    CHECK([NCDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop/a/b"]] == asks && [NCDirectory isGuarded:@"/Volumes/Disk"] == asks);
    CHECK(![NCDirectory isGuarded:home] && ![NCDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop2"]] && ![NCDirectory isGuarded:@"/Applications"]);
    CHECK([NCDirectory holdsGuarded:home] == asks && [NCDirectory holdsGuarded:@"/"] == asks && ![NCDirectory holdsGuarded:@"/Applications"]);
    NCDirectory.allowedFolders = [NSSet setWithObject:[home stringByAppendingPathComponent:@"Desktop"]];
    CHECK(![NCDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop/a"]] && [NCDirectory isGuarded:[home stringByAppendingPathComponent:@"Documents"]] == asks);
    NCDirectory.allowedFolders = NSSet.set;
    Write(@"o/a.txt", @"a"); Write(@"o/b.txt", @"b");
    NSError *error = nil;
    CHECK(![NCFileOps rename:P(@"o/a.txt") to:P(@"o/b.txt") error:&error] && error);
    EQUAL(Read(@"o/b.txt"), @"b");
    CHECK([NCFileOps rename:P(@"o/a.txt") to:P(@"o/A.txt") error:nil]);
    CHECK([[NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"o") error:nil] containsObject:@"A.txt"]);
    CHECK([NCFileOps validateName:@"a/b"] && [NCFileOps validateName:@".."] && [NCFileOps validateName:@""] && ![NCFileOps validateName:@"ok.txt"]);
    CHECK(![NCFileOps createEmptyFile:P(@"o/b.txt") error:nil]);
    EQUAL([NCFileOps freePathFor:P(@"o/b.txt")], P(@"o/b_copy.txt"));
    Write(@"o/keep/inside.txt", @"inside");
    symlink("keep", P(@"o/link").fileSystemRepresentation);
    EQUAL(@([NCFileOps remove:@[P(@"o/link"), P(@"o/none")] permanently:YES action:nil error:&error]), @1);
    EQUAL(Read(@"o/keep/inside.txt"), @"inside");
}

static void TestTools(void) {
    Write(@"t/abc.txt", @"abc");
    NSString *md5 = nil;
    EQUAL([NCTools sha256:P(@"t/abc.txt") md5:&md5 error:nil], @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    EQUAL(md5, @"900150983cd24fb0d6963f7d28e17f72");

    NSUInteger ok, failed, missing;
    Write(@"t/other.txt", @"other");
    EQUAL(@([NCTools createManifest:P(@"t/checksums.sha256") forFolder:P(@"t") error:nil]), @2);
    [[@"\uFEFF" stringByAppendingString:[Read(@"t/checksums.sha256") stringByReplacingOccurrencesOfString:@"\n" withString:@"\r\n"]]
        writeToFile:P(@"t/windows.sha256") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CHECK([NCTools verifyManifest:P(@"t/windows.sha256") ok:&ok failed:&failed missing:&missing error:nil] && ok == 2 && !failed && !missing);
    Write(@"t/abc.txt", @"changed");
    unlink(P(@"t/other.txt").fileSystemRepresentation);
    CHECK([NCTools verifyManifest:P(@"t/checksums.sha256") ok:&ok failed:&failed missing:&missing error:nil] && !ok && failed == 1 && missing == 1);

    NSMutableData *blob = [NSMutableData dataWithLength:(3 << 20) + 7];
    arc4random_buf(blob.mutableBytes, blob.length);
    [blob writeToFile:P(@"t/blob") atomically:NO];
    CHECK([NCTools encrypt:P(@"t/blob") to:P(@"t/blob.mgenc") password:@"zażółć" error:nil]);
    CHECK([NCTools decrypt:P(@"t/blob.mgenc") to:P(@"t/plain") password:@"zażółć" error:nil]);
    EQUAL([NSData dataWithContentsOfFile:P(@"t/plain")], blob);
    CHECK(![NCTools decrypt:P(@"t/blob.mgenc") to:P(@"t/plain") password:@"zażółć" error:nil]);   // would overwrite
    // Written by OpenSSL and Python from the description of the Windows format: password "secret".
    [[[NSData alloc] initWithBase64EncodedString:@"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh/tgJOUEMcv2ebNp20p286IAGAqD189M8ev0QYY2Jrctw==" options:0]
        writeToFile:P(@"t/foreign.mgenc") atomically:NO];
    CHECK([NCTools decrypt:P(@"t/foreign.mgenc") to:P(@"t/foreign") password:@"secret" error:nil]);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/foreign") encoding:NSUTF8StringEncoding error:nil], @"hello from windows");
    // A wrong password and any damage are noticed, always and before a file appears.
    for (NSNumber *size in @[@0, @1, @15, @16, @17, @(1 << 20), @((1 << 20) + 5), @(3 << 20)]) {
        NSMutableData *plain = [NSMutableData dataWithLength:size.unsignedIntegerValue];
        arc4random_buf(plain.mutableBytes, plain.length);
        [plain writeToFile:P(@"t/c") atomically:NO];
        CHECK([NCTools encrypt:P(@"t/c") to:P(@"t/c.mgenc") password:@"pass" error:nil]);
        CHECK(![NCTools decrypt:P(@"t/c.mgenc") to:P(@"t/c2") password:@"wrong" error:nil] && ![NCFileOps exists:P(@"t/c2")], @"%@", size);
        CHECK([NCTools decrypt:P(@"t/c.mgenc") to:P(@"t/c2") password:@"pass" error:nil] && [[NSData dataWithContentsOfFile:P(@"t/c2")] isEqual:plain], @"%@", size);
        for (NSString *f in @[@"t/c", @"t/c.mgenc", @"t/c2"]) unlink(P(f).fileSystemRepresentation);
    }
    Write(@"t/d", @"a text of several blocks, forty characters");
    CHECK([NCTools encrypt:P(@"t/d") to:P(@"t/d.mgenc") password:@"pass" error:nil]);
    NSData *sealed = [NSData dataWithContentsOfFile:P(@"t/d.mgenc")];
    for (int i = 0; i < 10; i++) CHECK(![NCTools decrypt:P(@"t/d.mgenc") to:P(@"t/d2") password:@(i).stringValue error:nil]);
    for (NSUInteger i = 8; i < sealed.length; i += 5) {
        NSMutableData *hurt = [sealed mutableCopy];
        ((uint8_t *)hurt.mutableBytes)[i] ^= 1;
        [hurt writeToFile:P(@"t/hurt.mgenc") atomically:NO];
        CHECK(![NCTools decrypt:P(@"t/hurt.mgenc") to:P(@"t/d2") password:@"pass" error:nil], @"byte %lu", i);
    }
    [[sealed subdataWithRange:NSMakeRange(0, sealed.length - 16)] writeToFile:P(@"t/hurt.mgenc") atomically:NO];
    CHECK(![NCTools decrypt:P(@"t/hurt.mgenc") to:P(@"t/d2") password:@"pass" error:nil]);
    // Written by OpenSSL and Python from the description of the format, and a sample from this application that Windows reads too.
    // The password has its letters in the other of the two ways Unicode allows.
    [[[NSData alloc] initWithBase64EncodedString:@"TUdGSUxFUzKqbrY/JJBD8SsFec5yvUZWsuAekc+zEKd2VU7HDXFYLhRBw0VP1RDgG40ede1hMgxkjFa5gQwVo4YIYIe+EHIcw+FU9f4dp5Yw8ALq6RQLmA83zVb9pIeJjqRLTzrCS4pPwbm8ydl+onkBBO7qihPCLLHVDuy+r+YjFUNX7bGh9g==" options:0] writeToFile:P(@"t/foreign2.mgenc") atomically:NO];
    NSString *password = @"zażółć gęślą jaźń".decomposedStringWithCanonicalMapping;
    CHECK([NCTools decrypt:P(@"t/foreign2.mgenc") to:P(@"t/foreign2") password:password error:nil]);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/foreign2") encoding:NSUTF8StringEncoding error:nil], @"Pchnąć w tę łódź jeża lub ośm skrzyń fig.\n");
    CHECK([NCTools decrypt:@"Tests/Samples/written-on-mac.mgenc" to:P(@"t/sample") password:password error:nil]);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/sample") encoding:NSUTF8StringEncoding error:nil], @"Pchnąć w tę łódź jeża lub ośm skrzyń fig.\n");
    CHECK(![NCTools decrypt:P(@"t/abc.txt") to:P(@"t/bad") password:@"x" error:nil] && ![NCFileOps exists:P(@"t/bad")]);

    EQUAL(@([NCTools split:P(@"t/blob") into:P(@"t") partSize:1 << 20 error:nil]), @4);
    EQUAL(@([NCTools join:P(@"t/blob.001") to:P(@"t/joined") error:nil]), @4);
    EQUAL([NSData dataWithContentsOfFile:P(@"t/joined")], blob);
    CHECK(![NCTools join:P(@"t/abc.txt") to:P(@"t/nothing") error:nil] && ![NCFileOps exists:P(@"t/nothing")]);

    EQUAL([NCTools stripDiacritics:@"Zażółć gęślą jaźń ŁÓDŹ"], @"Zazolc gesla jazn LODZ");
    NCItem *it = [NCItem itemWithName:@"Photo.JPG" directory:@"/x" folder:NO];
    it->size = 11 << 20; it->sizeKnown = YES;
    CHECK([NCTools item:it matches:@"*.jpg"] && ![NCTools item:it matches:@"*.png"] && [NCTools item:it matches:@">10MB"]);
    CHECK(![NCTools item:it matches:@"<10 MB"] && ![NCTools item:it matches:@">10XB"] && [NCTools item:it matches:@"photo.???"]);
    CHECK([[NCTools export:@[it] format:@"csv"] containsString:@"\"Photo.JPG\",\"JPG\",11534336"]);

    NSStringEncoding encoding;
    const char cp1250[] = "za\xBF\xF3\xB3\xE6";
    EQUAL([NCTools textFromData:[NSData dataWithBytes:cp1250 length:6] encoding:&encoding], @"zażółć");
    EQUAL(@(encoding), @(NSWindowsCP1250StringEncoding));

    Write(@"t/l.txt", @"1\n2\n3\n"); Write(@"t/r.txt", @"1\nX\n3\n");
    CHECK([[NCTools differenceBetween:P(@"t/l.txt") and:P(@"t/r.txt") error:nil] containsString:@"\n-2\n+X\n"]);
    CHECK(![NCTools differenceBetween:P(@"t/l.txt") and:P(@"t/l.txt") error:nil]);
}

static void TestSearchAndDuplicates(void) {
    Write(@"s/a/Report.txt", @"The Quick Fox"); Write(@"s/a/b/report2.md", @"żółta łódź"); Write(@"s/c.log", @"nothing");
    NSArray *(^find)(NSString *, NSString *) = ^(NSString *name, NSString *text) {
        NSMutableArray<NCItem *> *all = [NSMutableArray array];
        [NCTools search:P(@"s") name:name text:text limit:100 cancelled:^BOOL { return NO; } found:^(NSArray *batch) { [all addObjectsFromArray:batch]; }];
        return [Names(all) sortedArrayUsingSelector:@selector(compare:)];
    };
    EQUAL(find(@"report", @""), (@[@"Report.txt", @"report2.md"]));
    EQUAL(find(@"*.LOG", @""), @[@"c.log"]);
    EQUAL(find(@"", @"quick fox"), @[@"Report.txt"]);
    EQUAL(find(@"", @"ŁÓDŹ"), @[@"report2.md"]);

    Write(@"d/1", @"same"); Write(@"d/2", @"same"); Write(@"d/3", @"diff"); Write(@"d/4", @"");
    NSArray *items = [NCDirectory list:P(@"d") showHidden:NO error:nil];
    NSArray<NSArray *> *groups = [NCTools duplicatesIn:[items arrayByAddingObjectsFromArray:items]];
    CHECK(groups.count == 1 && groups[0].count == 2);
}

static void TestCompare(void) {
    Write(@"p/l/same", @"1"); Write(@"p/r/same", @"1"); Write(@"p/l/only", @"1"); Write(@"p/l/Mod", @"12"); Write(@"p/r/mod", @"1");
    for (NSString *f in @[@"p/l/same", @"p/r/same", @"p/r/mod"]) SetDate(f, 1700000000);
    NSArray *l = [NCDirectory list:P(@"p/l") showHidden:NO error:nil], *r = [NCDirectory list:P(@"p/r") showHidden:NO error:nil];
    NSUInteger ul, ur, different;
    [NCDirectory compare:l with:r uniqueLeft:&ul uniqueRight:&ur different:&different];
    CHECK(ul == 1 && ur == 0 && different == 1);
    CHECK(Find(l, @"Mod")->compare == NCCompareNewer && Find(r, @"mod")->compare == NCCompareDifferent && Find(l, @"same")->compare == NCCompareNone);
}

static void TestArchive(void) {
    Write(@"z/in/zażółć [1].txt", @"text"); Write(@"z/in/-dash", @"dash"); Write(@"z/in/sub/deep.txt", @"deep"); Write(@"z/in/sub/.DS_Store", @"x");
    NSError *error = nil;
    NSArray *sources = @[P(@"z/in/zażółć [1].txt"), P(@"z/in/-dash"), P(@"z/in/sub")];
    CHECK([NCArchive pack:sources to:P(@"z/a.zip") error:&error], @"%@", error);
    NSMutableDictionary *sizes = [NSMutableDictionary dictionary];
    for (NCArchiveEntry *e in [NCArchive entriesOf:P(@"z/a.zip") error:nil]) sizes[e.name.precomposedStringWithCanonicalMapping] = @(e.size);
    EQUAL(sizes, (@{ @"zażółć [1].txt": @4, @"-dash": @4, @"sub/": @0, @"sub/deep.txt": @4 }));
    CHECK([NCArchive unpack:P(@"z/a.zip") entry:nil to:P(@"z/out") error:&error], @"%@", error);
    EQUAL(Read(@"z/out/zażółć [1].txt"), @"text");
    EQUAL(Read(@"z/out/sub/deep.txt"), @"deep");
    for (NCArchiveEntry *e in [NCArchive entriesOf:P(@"z/a.zip") error:nil])
        if ([e.name containsString:@"["]) CHECK([NCArchive unpack:P(@"z/a.zip") entry:e.name to:P(@"z/one") error:&error], @"%@", error);
    EQUAL(@([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"z/one") error:nil].count), @1);
    CHECK(![NCArchive entriesOf:P(@"z/in/-dash") error:&error]);

    // From many folders: side by side, and with their folders once two have the same name.
    Write(@"zm/a/one.txt", @"1"); Write(@"zm/b/-two.txt", @"2"); Write(@"zm/b/c/one.TXT", @"3");
    CHECK([NCArchive pack:(@[P(@"zm/a/one.txt"), P(@"zm/b/-two.txt")]) to:P(@"zm/flat.zip") error:nil]);
    EQUAL([[[NCArchive entriesOf:P(@"zm/flat.zip") error:nil] valueForKey:@"name"] sortedArrayUsingSelector:@selector(compare:)], (@[@"-two.txt", @"one.txt"]));
    CHECK([NCArchive pack:(@[P(@"zm/a/one.txt"), P(@"zm/b/-two.txt"), P(@"zm/b/c"), P(@"zm/b/c/one.TXT")]) to:P(@"zm/inner.zip") error:nil]);
    EQUAL([[[NCArchive entriesOf:P(@"zm/inner.zip") error:nil] valueForKey:@"name"] sortedArrayUsingSelector:@selector(compare:)], (@[@"-two.txt", @"c/", @"c/one.TXT", @"one.txt"]));
    CHECK([NCArchive pack:(@[P(@"zm/a/one.txt"), P(@"zm/b/c/one.TXT")]) to:P(@"zm/paths.zip") error:nil]);
    CHECK([NCArchive unpack:P(@"zm/paths.zip") entry:nil to:P(@"zm/out") error:nil]);
    EQUAL(Read(@"zm/out/a/one.txt"), @"1");
    EQUAL(Read(@"zm/out/b/c/one.TXT"), @"3");
    CHECK(![NCArchive pack:(@[P(@"zm/missing")]) to:P(@"zm/none.zip") error:nil] && ![NCFileOps exists:P(@"zm/none.zip")]);
    // An archive that tries to climb out of the folder.
    [NCProcess run:@"/usr/bin/python3" arguments:@[@"-c", @"import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('../escaped.txt','x'); z.close()", P(@"z/evil.zip")] folder:nil input:nil];
    if ([NCFileOps exists:P(@"z/evil.zip")]) {
        [NCArchive unpack:P(@"z/evil.zip") entry:nil to:P(@"z/evil") error:nil];
        CHECK(![NCFileOps exists:P(@"z/escaped.txt")]);
    }
}

static void TestShell(void) {
    // A folder name that is a command must stay a name.
    MakeFolder(@"sh/$(touch pwned) 'q'");
    NSString *folder = P(@"sh/$(touch pwned) 'q'");
    NSString *script = [[NCProcess scriptForCommand:@"ls \"{dir}\" {dir}; pwd" folder:folder] stringByReplacingOccurrencesOfString:@"exec \"${SHELL:-/bin/zsh}\" -l\n" withString:@""];
    Write(@"sh/run", [script stringByReplacingOccurrencesOfString:@"clear\n" withString:@""]);
    NCProcess *p = [NCProcess run:@"/bin/zsh" arguments:@[P(@"sh/run")] folder:P(@"sh") input:nil];
    CHECK([[[NSString alloc] initWithData:p.output encoding:NSUTF8StringEncoding] hasSuffix:[folder.lastPathComponent stringByAppendingString:@"\n"]]);
    CHECK(![NCFileOps exists:P(@"sh/pwned")] && ![NCFileOps exists:[folder stringByAppendingPathComponent:@"pwned"]]);
    CHECK(![NCFileOps exists:P(@"sh/run")]);   // the script removes itself
}

/// Every file under `relative` with its content; what undo has to bring back exactly.
static NSDictionary *Snapshot(NSString *relative) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:P(relative)]) {
        NSString *path = [relative stringByAppendingPathComponent:f];
        all[f] = [NCFileOps isFolder:P(path)] ? @"/" : Read(path) ?: @"?";
    }
    return all;
}

static void TestRemote(void) {
    NCItem *it = [NCRemote itemFromLine:@"-rw-r--r--   1 user group  4096 Dec 12  2024 my  file.txt" folder:@"/pub"];
    EQUAL(it.path, @"/pub/my  file.txt");
    EQUAL(@(it->size), @4096);
    EQUAL([it.modifiedText substringToIndex:10], @"2024-12-12");
    CHECK([NCRemote itemFromLine:@"drwxr-xr-x 2 u g 0 Jan 1 10:00 dir" folder:@"/"]->isFolder);
    EQUAL([NCRemote itemFromLine:@"lrwxrwxrwx 1 u g 4 Jan 1 10:00 l -> target" folder:@"/"]->name, @"l");
    it = [NCRemote itemFromLine:@"12-24-24  10:30AM       <DIR>          Old Files" folder:@"/"];
    CHECK(it->isFolder && [it.modifiedText isEqualToString:@"2024-12-24 10:30"]);
    CHECK(![NCRemote itemFromLine:@"total 12" folder:@"/"] && ![NCRemote itemFromLine:@"-rw-r--r-- 1 u g 1 Jan 1 10:00 ../evil" folder:@"/"]);

    const char *port = getenv("NC_FTP_PORT");   // set by build.sh, which starts Tests/ftp_server.py
    if (!port) { fprintf(stderr, "skipped: no FTP server\n"); return; }
    NCSite *site = [NCSite new];
    site.host = @"127.0.0.1"; site.protocol = @"FTP"; site.port = atoi(port); site.user = @"user"; site.password = @"p\"a\\ss";
    NSError *error = nil;
    Write(@"f/up #1 ż.txt", @"payload");
    // A job as the interface runs it, on another thread.
    NCJob *(^run)(void (^)(NCJob *), BOOL (^)(NCJob *)) = ^(void (^work)(NCJob *), BOOL (^stop)(NCJob *)) {
        NCJob *job = [NCJob new];
        dispatch_group_t group = dispatch_group_create();
        dispatch_group_async(group, dispatch_get_global_queue(0, 0), ^{ work(job); [job endWithDetail:@"Done"]; });
        while (dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC * 5))) if (stop && stop(job)) [job cancel];
        return job;
    };
    NCJob *(^upload)(NSArray *, NSString *) = ^(NSArray *paths, NSString *folder) { return run(^(NCJob *job) { [NCRemote upload:paths to:folder on:site job:job]; }, nil); };
    NCJob *(^download)(NSArray *, NSString *) = ^(NSArray *items, NSString *folder) { return run(^(NCJob *job) { [NCRemote download:items from:site to:folder job:job]; }, nil); };
    NCItem *(^remote)(NSString *, BOOL) = ^(NSString *path, BOOL folder) { return [NCItem itemWithName:path.lastPathComponent directory:path.stringByDeletingLastPathComponent folder:folder]; };
    NCJob *job = upload(@[P(@"f/up #1 ż.txt")], @"/");
    EQUAL(job.detail, @"Done");
    NSArray<NCItem *> *items = [NCRemote list:@"/" on:site error:&error];
    CHECK(Names(items).count == 1 && items[0]->size == 7, @"%@ %@", Names(items), error);
    MakeFolder(@"f/in");
    download(items, P(@"f/in"));
    EQUAL(Read(@"f/in/up #1 ż.txt"), @"payload");
    CHECK(download((@[remote(@"/missing", NO), items[0]]), P(@"f/in")).errorCount == 1);   // the other file still arrives, beside the first one
    EQUAL(@([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"f/in") error:nil].count), @2);

    // A whole folder goes there and comes back the same, with many files over few connections.
    for (int i = 0; i < 150; i++) Write([NSString stringWithFormat:@"f/tree/many/%d [a]{b}.txt", i], [NSString stringWithFormat:@"%d", i]);
    Write(@"f/tree/deep/er/'q' \\ \"x\" %20.txt", @"odd");
    Write(@"f/tree/empty.txt", @"");
    Write(@"f/tree/-o.txt", @"dash");
    MakeFolder(@"f/tree/nothing inside");
    MakeFolder(@"f/elsewhere");
    symlink("../elsewhere", P(@"f/tree/way out").fileSystemRepresentation);
    job = upload(@[P(@"f/tree")], @"/");
    CHECK(job.errorCount == 1 && [job.detail containsString:@"way out"], @"%@", job.detail);   // a link to a folder could lead anywhere
    unlink(P(@"f/tree/way out").fileSystemRepresentation);
    EQUAL(@(job.doneFiles), @154);
    EQUAL(upload(@[P(@"f/tree")], @"/").detail, @"Done");
    job = download(@[remote(@"/tree", YES)], P(@"f/in"));
    EQUAL(job.detail, @"Done");
    EQUAL(Snapshot(@"f/in/tree"), Snapshot(@"f/tree"));
    download(@[remote(@"/logins", NO)], P(@"f/in"));
    CHECK(Read(@"f/in/logins").intValue < 50, @"%@ connections", Read(@"f/in/logins"));
    // The same folder again lands beside the first one.
    download(@[remote(@"/tree/deep", YES), remote(@"/tree/deep", YES)], P(@"f/in"));
    EQUAL(@([[NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"f/in") error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'deep'"]].count), @2);
    // Cancelled in the middle: nothing remains under the name of the whole file.
    [[NSMutableData dataWithLength:20 << 20] writeToFile:P(@"f/slow.bin") atomically:NO];
    job = run(^(NCJob *j) { [NCRemote upload:@[P(@"f/slow.bin")] to:@"/" on:site job:j]; }, ^BOOL(NCJob *j) { return [Names([NCRemote list:@"/" on:site error:nil]) containsObject:@"slow.bin"]; });
    EQUAL(@(job.state), @(NCJobCancelled));
    usleep(200000);
    CHECK(![Names([NCRemote list:@"/" on:site error:nil]) containsObject:@"slow.bin"]);
    // A server that refuses one file gets the others.
    Write(@"f/two/refused.txt", @"x"); Write(@"f/two/z.txt", @"x");
    job = upload(@[P(@"f/two")], @"/");
    CHECK(job.errorCount == 1 && [job.detail containsString:@"refused.txt"], @"%@", job.detail);
    EQUAL(Names([NCRemote list:@"/two" on:site error:nil]), @[@"z.txt"]);
    CheckNoTemporaryFiles();
    site.password = @"wrong";
    [NCRemote list:@"/" on:site error:&error];
    CHECK(error);
    CHECK(upload((@[P(@"f/two"), P(@"f/tree")]), @"/").errorCount == 1);   // a wrong password is tried once, not for every file
}

/// The Keychain gives back what it was given, for exactly this server and user.
static void TestKeychain(void) {
    NCSite *site = [NCSite new], *other = [NCSite new];
    site.host = other.host = [NSUUID.UUID.UUIDString stringByAppendingString:@".invalid"];
    site.protocol = other.protocol = @"FTPS"; site.port = other.port = 21; site.user = @"user"; other.user = @"somebody else";
    site.password = @"p\"a\\ss ż";
    NSError *error;
    if (![site keepPassword:&error]) { printf("skipped: no Keychain here (%s)\n", error.localizedDescription.UTF8String); return; }
    EQUAL(site.keptPassword, site.password);
    CHECK(!other.keptPassword);
    site.password = @"new";
    CHECK([site keepPassword:&error]);
    EQUAL(site.keptPassword, @"new");
    [site forgetPassword];
    CHECK(!site.keptPassword);
}

/// The quick search in names finds what the one of the system finds.
static void TestSearchKeys(void) {
    NSArray *names = @[@"Żółw ŁÓDŹ.txt", @"zolw.TXT", @"Straße.pdf", @"Ελλάδα.doc", @"été 2024.jpg", @"日本語.txt", @"a", @"", @"Ångström", @"e\u0301te.png",
                       [@"" stringByPaddingToLength:255 withString:@"Ab" startingAtIndex:0]];
    for (NSString *n in names)
        for (NSString *text in @[@"zol", @"ŻÓŁ", @"żółw", @"łódź", @"LODZ", @"ete", @"été", @"ÉTÉ", @"λλα", @"本", @".txt", @"TXT", @"a", @"angs", @"baba", @"straß", @"q"]) {
            BOOL found = [[NCItem itemWithName:n directory:@"/" folder:NO] nameContains:[NCItem searchKey:text].bytes length:[NCItem searchKey:text].length];
            CHECK(found == [n localizedStandardContainsString:text], @"“%@” in “%@”: %d", text, n, found);
        }
    NSMutableArray<NCItem *> *many = [NSMutableArray array];
    for (int i = 0; i < 10000; i++) [many addObject:[NCItem itemWithName:@(i).stringValue directory:@"/" folder:NO]];
    NSData *key = [NCItem searchKey:@"99"];
    NSArray *expected = [many filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCItem *it, id _) { return [it->name containsString:@"99"]; }]];
    EQUAL([NCDirectory filter:many by:^BOOL(NCItem *it) { return [it nameContains:key.bytes length:key.length]; }], expected);
    EQUAL(@([NCDirectory filter:@[] by:^BOOL(NCItem *it) { return YES; }].count), @0);
}

static void TestTree(void) {
    for (NSString *n in @[@"tree/a.txt", @"tree/sub/a.txt", @"tree/sub/deeper/b.txt", @"tree/.secret/c.txt", @"tree/My.app/inside.txt"]) Write(n, n);
    symlink("sub", P(@"tree/link").fileSystemRepresentation);
    BOOL (^never)(void) = ^BOOL { return NO; };
    NSArray *shown = [Names([NCDirectory listTree:P(@"tree") showHidden:NO cancelled:never error:nil]) sortedArrayUsingSelector:@selector(compare:)];
    EQUAL(shown, (@[@"My.app", @"a.txt", @"a.txt", @"b.txt", @"link"]));
    EQUAL(@(Names([NCDirectory listTree:P(@"tree") showHidden:YES cancelled:never error:nil]).count), @6);
    EQUAL(@(Names([NCDirectory listTree:P(@"tree") showHidden:NO cancelled:^BOOL { return YES; } error:nil]).count), @0);
    NSError *error;
    [NCDirectory listTree:P(@"nowhere") showHidden:NO cancelled:never error:&error];
    CHECK(error != nil);
}

/// The tests use the real Trash; they take out exactly what they put in.
static void EmptyTrashOf(NCAction *action) {
    for (NCStep *s in action.steps)
        for (NSString *path in @[s->from ?: @"", s->to ?: @""])
            if ([path containsString:@"/.Trash"]) { [NSFileManager.defaultManager removeItemAtPath:path error:nil]; CHECK(![NCFileOps exists:path], @"%@", path); }
}

/// Undo restores the exact state before, redo the exact state after, twice in a row.
static void CheckUndo(NCAction *action, NSDictionary *before) {
    NSDictionary *after = Snapshot(@"undo");
    CHECK(![before isEqual:after]);
    for (int i = 0; i < 2; i++) {
        action = Perform(action, YES, YES);
        EQUAL(Snapshot(@"undo"), before);
        action = Perform(action, NO, YES);
        EQUAL(Snapshot(@"undo"), after);
    }
    EmptyTrashOf(Perform(action, YES, YES));
    EQUAL(Snapshot(@"undo"), before);
    CheckNoTemporaryFiles();
}

static void TestUndo(void) {
    Write(@"undo/a/one.txt", @"new one"); Write(@"undo/a/two.txt", @"two"); Write(@"undo/a/sub/deep.txt", @"deep"); Write(@"undo/a/sub/more/x.txt", @"x");
    Write(@"undo/b/one.txt", @"old one"); Write(@"undo/b/sub/deep.txt", @"old deep"); Write(@"undo/b/sub/only.txt", @"only here");
    MakeFolder(@"undo/c");
    NSDictionary *before = Snapshot(@"undo");
    NSArray *all = @[@"undo/a/one.txt", @"undo/a/two.txt", @"undo/a/sub"];

    CheckUndo(Transfer(all, @"undo/c", NO, NCConflictSkip).action, before);
    CheckUndo(Transfer(all, @"undo/c", YES, NCConflictSkip).action, before);
    CheckUndo(Transfer(all, @"undo/b", NO, NCConflictReplace).action, before);      // merges folders, replaces files
    CheckUndo(Transfer(all, @"undo/b", YES, NCConflictReplace).action, before);
    CheckUndo(Transfer(all, @"undo/b", NO, NCConflictKeepBoth).action, before);
    CheckUndo(Transfer(all, @"undo/b", YES, NCConflictSkip).action, before);        // some files stay behind

    NCAction *action = [NCAction title:@"delete"];
    EQUAL(@([NCFileOps remove:@[P(@"undo/a/sub"), P(@"undo/b/one.txt")] permanently:NO action:action error:nil]), @2);
    CheckUndo(action, before);

    // Undo never replaces what appeared meanwhile, and can be tried again afterwards.
    action = Transfer(@[@"undo/a/two.txt"], @"undo/c", YES, NCConflictSkip).action;
    Write(@"undo/a/two.txt", @"written later");
    action = Perform(action, YES, NO);
    EQUAL(Read(@"undo/a/two.txt"), @"written later");
    EQUAL(Read(@"undo/c/two.txt"), @"two");
    unlink(P(@"undo/a/two.txt").fileSystemRepresentation);
    Perform(action, YES, YES);
    EQUAL(Snapshot(@"undo"), before);

    NCHistory *history = [NCHistory new];
    [history record:[NCAction title:@"nothing"]];
    CHECK(!history.undoable);
    [history record:action];
    CHECK(history.undoable == action && [history takeForUndo:YES] == action && !history.undoable);
    [history finished:action failed:[NCAction new] undo:YES];
    CHECK(history.redoable == action);
    [history record:action];
    CHECK(!history.redoable);
}

#pragma mark Photos from a phone

/// A phone with everything that goes wrong with phones: the cable falls out every few readings, it locks itself, falls
/// silent, sends less than asked for, and some files cannot be read at all.
@interface NCFakePhone : NSObject <NCPhotoSource> {
@public
    NSMutableDictionary<NSString *, NSData *> *files;
    NSMutableArray<NCPhoto *> *list;
    int reads, unplugEvery, unplugged, reconnects, fetches, opened;
    int64_t sent;
    NSString *unreadable, *onlyWhole, *shortened;
    NCPhoneState now;
    void (^onRead)(int n);
}
@end
@implementation NCFakePhone
- (instancetype)init { if ((self = [super init])) { files = [NSMutableDictionary dictionary]; list = [NSMutableArray array]; now = NCPhoneReady; } return self; }
- (NSString *)name { return @"Test phone"; }
- (NCPhoneState)state { @synchronized (self) { return now; } }
- (NSArray *)photos { return list; }
- (BOOL)usesCloud { return NO; }
- (void)open { opened++; }
- (void)close { opened--; }
- (void)reconnect { reconnects++; }
- (NCPhoto *)add:(NSString *)name folder:(NSString *)folder size:(NSUInteger)size date:(time_t)date {
    NCPhoto *p = [NCPhoto new];
    p->name = name;
    p->key = [NSString stringWithFormat:@"%@/%@", folder, name];
    p->size = size;
    p->date = date;
    NSMutableData *data = [NSMutableData dataWithLength:size];
    arc4random_buf(data.mutableBytes, size);
    files[p->key] = data;
    [list addObject:p];
    return p;
}
- (void)become:(NCPhoneState)state for:(double)seconds {
    @synchronized (self) { now = state; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{ @synchronized (self) { self->now = NCPhoneReady; } });
}
- (NSData *)read:(NCPhoto *)p at:(int64_t)offset length:(int64_t)length error:(NSError **)error {
    reads++;
    if (onRead) onRead(reads);
    if (self.state != NCPhoneReady) return nil;
    if (unplugEvery && reads % unplugEvery == 0) {
        unplugged++;
        [self become:(NCPhoneState[]){ NCPhoneAway, NCPhoneLocked, NCPhoneSilent }[unplugged % 3] for:0.03];
        return nil;
    }
    if ([p->name isEqualToString:unreadable] || [p->name isEqualToString:onlyWhole]) return nil;
    NSData *data = files[p->key];
    if (offset >= (int64_t)data.length) return nil;
    length = MIN(length, (int64_t)data.length - offset);
    if (reads % 3 == 0) length = MAX(1, length / 2);   // less than asked for
    sent += length;
    return [data subdataWithRange:NSMakeRange(offset, length)];
}
- (BOOL)fetch:(NCPhoto *)p to:(NSString *)path progress:(void (^)(int64_t))progress error:(NSError **)error {
    fetches++;
    if ([p->name isEqualToString:unreadable]) { if (error) *error = NCError(@"broken"); return NO; }
    NSData *data = files[p->key];
    if ([p->name isEqualToString:shortened]) data = [data subdataWithRange:NSMakeRange(0, data.length / 2)];
    return [data writeToFile:path atomically:NO];
}
@end

static NSArray<NCMissed *> *lastMissed;
static NCJob *Import(NCFakePhone *phone, NSString *to, BOOL byMonth) {
    __block BOOL done = NO;
    NCJob *job = [NCImport photos:phone->list from:phone to:P(to) byMonth:byMonth completion:^(NCJob *j, NSArray<NCMissed *> *missed) { done = YES; lastMissed = missed; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return job;
}
static NSArray<NSString *> *FilesIn(NSString *folder) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:P(folder)]) if (![NCFileOps isFolder:[P(folder) stringByAppendingPathComponent:f]]) [all addObject:f];
    return [all sortedArrayUsingSelector:@selector(compare:)];
}
static BOOL Has(NCFakePhone *phone, NSString *key, NSString *path) { return [phone->files[key] isEqual:[NSData dataWithContentsOfFile:P(path)]]; }

static void TestPhone(void) {
    NCImport.patience = 0.004;
    const time_t day = 1750000000;
    NCFakePhone *phone = [NCFakePhone new];
    for (int i = 0; i < 40; i++) [phone add:[NSString stringWithFormat:@"IMG_%04d.HEIC", i] folder:@"100APPLE" size:200000 + i * 1000 date:day + i * 86400];
    [phone add:@"IMG_0001.HEIC" folder:@"101APPLE" size:150000 date:day + 90 * 86400];   // another photo with the same name
    [phone add:@"Film.MOV" folder:@"101APPLE" size:30 << 20 date:day + 91 * 86400];
    phone->unplugEvery = 6;
    NCJob *job = Import(phone, @"phone/a", NO);
    CHECK(job.state == NCJobDone && !lastMissed.count && !job.problem && phone->unplugged >= 10, @"%@, %d interruptions", job.detail, phone->unplugged);
    CHECK(job.doneFiles == 42 && job.totalFiles == 42 && job.doneBytes == job.totalBytes && job.fraction == 1 && !phone->opened);
    CHECK(FilesIn(@"phone/a").count == 42, @"%@", FilesIn(@"phone/a"));
    for (int i = 0; i < 40; i++) { NSString *n = [NSString stringWithFormat:@"IMG_%04d.HEIC", i]; CHECK(Has(phone, [@"100APPLE/" stringByAppendingString:n], [@"phone/a/" stringByAppendingString:n])); }
    CHECK(Has(phone, @"101APPLE/IMG_0001.HEIC", @"phone/a/IMG_0001 2.HEIC") && Has(phone, @"101APPLE/Film.MOV", @"phone/a/Film.MOV"));
    // It goes on in the middle of a file: nearly nothing is sent twice.
    CHECK(phone->sent == job.totalBytes, @"sent %lld of %lld", phone->sent, job.totalBytes);
    struct stat st;
    CHECK(!stat(P(@"phone/a/IMG_0003.HEIC").fileSystemRepresentation, &st) && st.st_mtime == day + 3 * 86400);
    CHECK(job.action.steps.count == 42);

    // Again: nothing to do, and nothing is read. With one new photo only that one comes.
    phone->sent = 0;
    job = Import(phone, @"phone/a", NO);
    CHECK(job.state == NCJobDone && !job.doneFiles && !phone->sent && FilesIn(@"phone/a").count == 42, @"%@", job.detail);
    [phone add:@"IMG_0500.HEIC" folder:@"101APPLE" size:5000 date:day];
    job = Import(phone, @"phone/a", NO);
    CHECK(job.doneFiles == 1 && FilesIn(@"phone/a").count == 43 && phone->sent == 5000);
    // Copied by another program that did not keep the date: known by its content. A different file of the same size is not.
    phone->unplugEvery = 0;
    SetDate(@"phone/a/IMG_0005.HEIC", 1000000000);
    Write(@"phone/a/IMG_0500.HEIC", [@"" stringByPaddingToLength:5000 withString:@"x" startingAtIndex:0]);
    job = Import(phone, @"phone/a", NO);
    CHECK(job.doneFiles == 1 && Has(phone, @"101APPLE/IMG_0500.HEIC", @"phone/a/IMG_0500 2.HEIC") && [Read(@"phone/a/IMG_0500.HEIC") hasPrefix:@"xxx"]);

    // The program was killed: the unfinished file is continued, but only when it is really the beginning of this one.
    NSData *film = phone->files[@"101APPLE/Film.MOV"];
    NSString *part = [NSString stringWithFormat:@"phone/b/.nc-Film.MOV-%lu.part", film.length];
    NCFakePhone *second = [NCFakePhone new];
    [second->list addObject:[phone->list filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCPhoto *p, id _) { return [p->name isEqualToString:@"Film.MOV"]; }]].firstObject];
    second->files = phone->files;
    MakeFolder(@"phone/b");
    [[film subdataWithRange:NSMakeRange(0, 20 << 20)] writeToFile:P(part) atomically:NO];
    job = Import(second, @"phone/b", NO);
    CHECK(job.state == NCJobDone && Has(phone, @"101APPLE/Film.MOV", @"phone/b/Film.MOV") && second->sent < 11 << 20, @"sent %lld", second->sent);
    [NSFileManager.defaultManager removeItemAtPath:P(@"phone/b") error:nil];
    MakeFolder(@"phone/b");
    [[NSMutableData dataWithLength:20 << 20] writeToFile:P(part) atomically:NO];
    job = Import(second, @"phone/b", NO);
    CHECK(job.state == NCJobDone && Has(phone, @"101APPLE/Film.MOV", @"phone/b/Film.MOV") && FilesIn(@"phone/b").count == 1);

    // Folders by month, files that cannot be had, and those that come only as a whole.
    NCFakePhone *third = [NCFakePhone new];
    for (NSString *n in @[@"good.jpg", @"bad.jpg", @"whole.jpg", @"short.jpg", @"cloud.jpg", @"last.jpg"]) [third add:n folder:@"DCIM" size:[n isEqualToString:@"cloud.jpg"] ? 0 : 300000 date:day];
    third->unreadable = @"bad.jpg";
    third->onlyWhole = @"whole.jpg";
    job = Import(third, @"phone/c", YES);
    CHECK(job.state == NCJobFailed && job.errorCount == 2 && lastMissed.count == 2 && job.doneFiles == 4, @"%@ %lu", job.detail, job.doneFiles);
    EQUAL([NSSet setWithArray:[lastMissed valueForKey:@"reason"]].allObjects.count == 2 ? @1 : @0, @1);
    EQUAL(FilesIn(@"phone/c"), (@[@"2025-06/good.jpg", @"2025-06/last.jpg", @"2025-06/short.jpg", @"2025-06/whole.jpg"]));
    CHECK(third->reconnects > 0 && Has(third, @"DCIM/whole.jpg", @"phone/c/2025-06/whole.jpg"));
    third->onlyWhole = third->shortened = @"short.jpg";
    third->unreadable = nil;
    job = Import(third, @"phone/d", NO);
    CHECK(lastMissed.count == 2 && ![NCFileOps exists:P(@"phone/d/short.jpg")], @"half a file must not get the real name");

    // Cancelled, also while the phone is away: at once, and without leaving anything unfinished.
    for (int away = 0; away < 2; away++) {
        NCFakePhone *p = [NCFakePhone new];
        [p add:@"a.jpg" folder:@"D" size:100000 date:day];
        [p add:@"b.mov" folder:@"D" size:20 << 20 date:day + 1];
        __block NCJob *running;
        __block BOOL done = NO;
        __weak NCFakePhone *weak = p;
        p->onRead = ^(int n) { if (n != 4) return; if (away) [weak become:NCPhoneAway for:60]; else [running cancel]; };
        NSString *to = P(@"phone/e");
        running = [NCImport photos:p->list from:p to:to byMonth:NO completion:^(NCJob *j, NSArray *m) { done = YES; }];
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        while (!done && CFAbsoluteTimeGetCurrent() - start < 5) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
            if (away && running.problem) { CHECK([running.problem isEqualToString:NCPhoneMessage(NCPhoneAway)]); [running cancel]; }
        }
        CHECK(done && running.state == NCJobCancelled && [FilesIn(@"phone/e") isEqual:@[@"a.jpg"]], @"%@", FilesIn(@"phone/e"));
    }
    // The folder cannot be written to: one clear error instead of one for every photo.
    MakeFolder(@"phone/locked");
    chmod(P(@"phone/locked").fileSystemRepresentation, 0500);
    phone->unplugEvery = 0;
    job = Import(phone, @"phone/locked", NO);
    CHECK(job.state == NCJobFailed && job.errorCount == 1 && lastMissed.count == phone->list.count, @"%lu errors", job.errorCount);
    chmod(P(@"phone/locked").fileSystemRepresentation, 0700);
    phone->list.firstObject->size = INT64_MAX / 4;
    job = Import(phone, @"phone/full", NO);
    CHECK(job.state == NCJobFailed && job.errorCount == 1 && ![NCFileOps exists:P(@"phone/full")], @"%@", job.detail);
}

static void TestFileCount(void) {
    for (int i = 0; i < 1200; i++) Write([NSString stringWithFormat:@"count/a/%d/%d.txt", i % 7, i], @"x");
    NSUInteger files = 0;
    CHECK([NCDirectory measure:P(@"count/a") files:&files cancelled:nil] == 1200 && files == 1200);
    MakeFolder(@"count/b/a/0");
    Write(@"count/b/a/0/0.txt", @"old");   // merges, so every file is on its own
    NCJob *job = Transfer(@[@"count/a"], @"count/b", NO, NCConflictSkip);
    CHECK(job.state == NCJobDone && job.doneFiles == 1200 && job.totalFiles == 1200, @"%lu / %lu", job.doneFiles, job.totalFiles);
    EQUAL(NCFormatCount(7), @"7");
    EQUAL(NCFormatCount(1204005), @"1\u202f204\u202f005");
}

static void TestUpdate(void) {
    EQUAL(NCFormatSpace(1536LL << 20, 0), @"1.5 GB");
    EQUAL(NCFormatSpace(908LL << 30, 926LL << 30), @"908");
    EQUAL(NCFormatSpace(1000LL << 30, 0), @"1.0 TB");
    EQUAL(NCFormatSpace(512LL << 30, 4LL << 40), @"0.5");
    EQUAL(NCFormatSpace(12LL << 40, 0), @"12.0 TB");
    EQUAL(NCFormatSpace(0, 15LL << 30), @"0.0");
    EQUAL(NCFormatSpace(15LL << 30, 0), @"15.0 GB");
    int64_t free = -1;
    CHECK([NCDirectory spaceAt:NSTemporaryDirectory() free:&free] > free && free > 0 && ![NCDirectory spaceAt:@"/no/such/place" free:&free] && !free);
    CHECK(NCCompareVersions(@"3.1", @"3.1.0") == NSOrderedSame && NCCompareVersions(@"3.2", @"3.10") == NSOrderedAscending && NCCompareVersions(@"4", @"3.9.9") == NSOrderedDescending);
    NSString *base = @"https://github.com/MarGib/MarGib-Files/releases/";
    NSDictionary *(^release)(NSString *, NSArray *, NSDictionary *) = ^(NSString *tag, NSArray *names, NSDictionary *more) {
        NSMutableArray *files = [NSMutableArray array];
        for (NSString *n in names) [files addObject:@{ @"name": n, @"browser_download_url": [NSString stringWithFormat:@"%@download/%@/%@", base, tag, n] }];
        NSMutableDictionary *d = [@{ @"tag_name": tag, @"draft": @NO, @"prerelease": @NO, @"html_url": [base stringByAppendingFormat:@"tag/%@", tag], @"assets": files } mutableCopy];
        [d addEntriesFromDictionary:more];
        return d;
    };
    NSArray *mac = @[@"MarGibFiles-macOS.dmg", @"MarGibFiles-macOS.dmg.sig", @"MarGibFiles.exe"], *windows = @[@"MarGibFiles.exe"];
    NSString *(^newest)(NSArray *, NSString *) = ^(NSArray *all, NSString *own) { return [NCRelease newestIn:[NSJSONSerialization dataWithJSONObject:all options:0 error:nil] after:own].version ?: @"-"; };
    NSArray *all = @[release(@"v3.5.0", windows, @{}), release(@"v3.4.0", mac, @{ @"draft": @YES }), release(@"v3.3.1", mac, @{ @"prerelease": @YES }), release(@"v3.3.0", @[@"MarGibFiles-macOS.dmg"], @{}),
                     release(@"v3.1.0", mac, @{}), release(@"v3.2.0", mac, @{}), release(@"nightly", mac, @{})];
    EQUAL(newest(all, @"3.1"), @"3.2");   // not the ones for Windows only, drafts, trials and those without a signature
    EQUAL(newest(all, @"3.2"), @"-");
    EQUAL(newest(all, @"4.0"), @"-");
    EQUAL(newest(@[], @"3.1"), @"-");
    EQUAL(newest(@[@1, @{}, @{ @"tag_name": @5 }, @{ @"tag_name": @"v9.0", @"assets": @"x" }, @{ @"tag_name": @"v9.0", @"assets": @[@3, @{ @"name": @"MarGibFiles-macOS.dmg", @"browser_download_url": @7 }] }], @"3.1"), @"-");
    CHECK(![NCRelease newestIn:nil after:@"3.1"] && ![NCRelease newestIn:[@"{\"message\":\"no\"}" dataUsingEncoding:NSUTF8StringEncoding] after:@"3.1"]);
    NSMutableDictionary *elsewhere = [release(@"v9.0.0", @[], @{}) mutableCopy];   // files from another place are not taken
    elsewhere[@"assets"] = @[@{ @"name": mac[0], @"browser_download_url": @"https://example.com/a.dmg" }, @{ @"name": mac[1], @"browser_download_url": @"https://example.com/a.sig" }];
    EQUAL(newest(@[elsewhere], @"3.1"), @"-");

    SecKeyRef private = SecKeyCreateRandomKey((__bridge CFDictionaryRef)@{ (id)kSecAttrKeyType: (id)kSecAttrKeyTypeECSECPrimeRandom, (id)kSecAttrKeySizeInBits: @256 }, NULL);
    SecKeyRef public = SecKeyCopyPublicKey(private);
    NSString *key = [(NSData *)CFBridgingRelease(SecKeyCopyExternalRepresentation(public, NULL)) base64EncodedStringWithOptions:0];
    NSData *file = [@"the new version" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *signature = CFBridgingRelease(SecKeyCreateSignature(private, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, (__bridge CFDataRef)file, NULL));
    CHECK([NCUpdate file:file hasSignature:signature key:key]);
    CHECK(![NCUpdate file:[@"the new versiom" dataUsingEncoding:NSUTF8StringEncoding] hasSignature:signature key:key]);
    CHECK(![NCUpdate file:file hasSignature:[@"x" dataUsingEncoding:NSUTF8StringEncoding] key:key] && ![NCUpdate file:file hasSignature:nil key:key] && ![NCUpdate file:nil hasSignature:signature key:key] && ![NCUpdate file:file hasSignature:signature key:@"AAAA"]);
    CFRelease(private);
    CFRelease(public);

    Write(@"update/old.app/version", @"1");
    Write(@"update/new.app/version", @"2");
    CHECK([NCUpdate swap:P(@"update/old.app") with:P(@"update/new.app") error:nil]);
    EQUAL(Read(@"update/old.app/version"), @"2");
    EQUAL(Read(@"update/new.app/version"), @"1");
    NSError *error;
    CHECK(![NCUpdate swap:P(@"update/old.app") with:P(@"update/none.app") error:&error] && error && [Read(@"update/old.app/version") isEqualToString:@"2"]);
}

@interface NCLanguage ()
+ (void)start;
@end

/// Clean settings, every regional form, the next language on the list, English at the end, and the choice of the user.
static void TestLanguage(void) {
    NSDictionary *expected = @{ @"pl-PL": @"pl", @"de-DE": @"de", @"de-AT": @"de", @"de-CH": @"de", @"fr-CA": @"fr", @"fr-BE": @"fr", @"it-CH": @"it", @"es-MX": @"es", @"es-419": @"es", @"nl-BE": @"nl",
        @"pt-PT": @"pt", @"pt-BR": @"pt", @"cs-CZ": @"cs", @"uk-UA": @"uk", @"en-GB": @"en", @"en-PL": @"en", @"ja-JP": @"en", @"xx": @"en", @"": @"en",
        @"ja-JP de-AT en-US": @"de", @"nb-NO pl-PL": @"pl", @"en-GB pl-PL": @"en", @"zh-Hans-CN ru-RU uk-UA": @"uk" };
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *domain = NSBundle.mainBundle.bundleIdentifier ?: NSProcessInfo.processInfo.processName;
    [d removePersistentDomainForName:domain];
    for (NSString *system in expected) {
        [d setObject:[system componentsSeparatedByString:@" "] forKey:@"AppleLanguages"];
        [NCLanguage start];
        EQUAL(NCLanguage.current, expected[system]);
        CHECK(![d objectForKey:@"language"]);
    }
    [d removePersistentDomainForName:domain];   // nothing chosen for the application: the list of the Mac
    [NCLanguage start];
    EQUAL(NCLanguage.current, [NCLanguage bestFor:NSLocale.preferredLanguages]);
    CHECK(![d persistentDomainForName:domain][@"AppleLanguages"]);   // following is not choosing
    NCLanguage.current = @"it";
    [NCLanguage start];
    EQUAL(NCLanguage.current, @"it");           // the choice stays
    [d setObject:@[@"nl-NL", @"pl-PL"] forKey:@"AppleLanguages"];
    [NCLanguage start];
    EQUAL(NCLanguage.current, @"nl");           // a later one in System Settings counts
    [d removePersistentDomainForName:domain];
    [d setObject:@"cs" forKey:@"language"];
    [NCLanguage start];
    EQUAL(NCLanguage.current, @"cs");           // a choice made in an older version
    CHECK(![d objectForKey:@"language"]);
    [NCLanguage start];
    EQUAL(NCLanguage.current, @"cs");
    [d removePersistentDomainForName:domain];
}

int main(void) {
    @autoreleasepool {
        char template[] = "/private/tmp/margib-files-tests.XXXXXX";
        root = @(mkdtemp(template));
        TestListing();
        TestLargeListing();
        TestUndo();
        TestTree();
        TestSearchKeys(); TestSizes(); TestCopy(); TestMove(); TestOtherVolume(); TestWrite(); TestFileOps(); TestSubtitles(); TestTools();
        TestSearchAndDuplicates(); TestCompare(); TestArchive(); TestShell(); TestRemote(); TestKeychain();
        TestFileCount(); TestPhone(); TestUpdate();
        CHECK([L(@"No such text|context") isEqualToString:@"No such text"] && [[NCLanguage nameOf:@"pl"] isEqualToString:@"Polski"]);
        CHECK([NCLanguage translation:@"%2$@: %1$lu" fits:@"%lu of %@"] && ![NCLanguage translation:@"%@: %lu" fits:@"%lu of %@"] && ![NCLanguage translation:@"%@" fits:@"x"]);
        {   // an application can be replaced in any folder that belongs to the user, and there is a clear answer elsewhere
            NSFileManager *fm = NSFileManager.defaultManager;
            NSString *place = [root stringByAppendingPathComponent:@"My folder"], *app = [place stringByAppendingPathComponent:@"Test.app"];
            [fm createDirectoryAtPath:app withIntermediateDirectories:YES attributes:nil error:nil];
            CHECK(![NCUpdate obstacleAt:app] && [NCUpdate.home isEqualToString:NSBundle.mainBundle.bundlePath]);
            [fm setAttributes:@{ NSFilePosixPermissions: @0555 } ofItemAtPath:place error:nil];
            NSString *closed = [NCUpdate obstacleAt:app].localizedDescription, *image = [NCUpdate obstacleAt:@"/System/Applications/Calculator.app"].localizedDescription;
            [fm setAttributes:@{ NSFilePosixPermissions: @0755 } ofItemAtPath:place error:nil];
            CHECK(closed.length && image.length && ![closed isEqualToString:image]);
        }
        TestLanguage();
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        printf("%d checks, %d failed\n", checks, failures);
    }
    return failures != 0;
}
