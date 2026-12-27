// Tests of everything below the interface. They work only inside a fresh temporary folder.
//   ./build.sh test
#import "NCArchive.h"
#import "NCDirectory.h"
#import "NCFileOps.h"
#import "NCHistory.h"
#import "NCLocalization.h"
#import "NCProcess.h"
#import "NCRemote.h"
#import "NCTools.h"
#import "NCTransfer.h"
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
    [NCProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", mount, @"-force"] folder:nil input:nil];
}

static void TestFileOps(void) {
    // Without full access macOS asks about these; with it nothing is guarded.
    BOOL asks = !NCDirectory.hasFullAccess;
    NSString *home = NSHomeDirectory();
    CHECK([NCDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop/a/b"]] == asks && [NCDirectory isGuarded:@"/Volumes/Disk"] == asks);
    CHECK(![NCDirectory isGuarded:home] && ![NCDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop2"]] && ![NCDirectory isGuarded:@"/Applications"]);
    CHECK([NCDirectory holdsGuarded:home] == asks && [NCDirectory holdsGuarded:@"/"] == asks && ![NCDirectory holdsGuarded:@"/Applications"]);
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
    CHECK([NCTools encrypt:P(@"t/blob") to:P(@"t/blob.ncenc") password:@"zażółć" error:nil]);
    CHECK([NCTools decrypt:P(@"t/blob.ncenc") to:P(@"t/plain") password:@"zażółć" error:nil]);
    EQUAL([NSData dataWithContentsOfFile:P(@"t/plain")], blob);
    CHECK(![NCTools decrypt:P(@"t/blob.ncenc") to:P(@"t/plain") password:@"zażółć" error:nil]);   // would overwrite
    // Written by OpenSSL and Python from the description of the Windows format: password "secret".
    [[[NSData alloc] initWithBase64EncodedString:@"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh/tgJOUEMcv2ebNp20p286IAGAqD189M8ev0QYY2Jrctw==" options:0]
        writeToFile:P(@"t/foreign.ncenc") atomically:NO];
    CHECK([NCTools decrypt:P(@"t/foreign.ncenc") to:P(@"t/foreign") password:@"secret" error:nil]);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/foreign") encoding:NSUTF8StringEncoding error:nil], @"hello from windows");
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
    CHECK([NCRemote upload:P(@"f/up #1 ż.txt") to:@"/" on:site error:&error], @"%@", error);
    NSArray<NCItem *> *items = [NCRemote list:@"/" on:site error:&error];
    CHECK(Names(items).count == 1 && items[0]->size == 7, @"%@ %@", Names(items), error);
    CHECK([NCRemote download:@"/up #1 ż.txt" from:site to:P(@"f/down.txt") error:&error], @"%@", error);
    EQUAL(Read(@"f/down.txt"), @"payload");
    CHECK(![NCRemote download:@"/missing" from:site to:P(@"f/none") error:&error] && error && ![NCFileOps exists:P(@"f/none")]);
    site.password = @"wrong";
    [NCRemote list:@"/" on:site error:&error];
    CHECK(error);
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

int main(void) {
    @autoreleasepool {
        char template[] = "/private/tmp/nova-tests.XXXXXX";
        root = @(mkdtemp(template));
        TestListing();
        TestLargeListing();
        TestUndo();
        TestTree();
        TestSearchKeys(); TestSizes(); TestCopy(); TestMove(); TestOtherVolume(); TestFileOps(); TestTools();
        TestSearchAndDuplicates(); TestCompare(); TestArchive(); TestShell(); TestRemote();
        CHECK([L(@"No such text|context") isEqualToString:@"No such text"] && [[NCLanguage nameOf:@"pl"] isEqualToString:@"Polski"]);
        CHECK([NCLanguage translation:@"%2$@: %1$lu" fits:@"%lu of %@"] && ![NCLanguage translation:@"%@: %lu" fits:@"%lu of %@"] && ![NCLanguage translation:@"%@" fits:@"x"]);
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        printf("%d checks, %d failed\n", checks, failures);
    }
    return failures != 0;
}
