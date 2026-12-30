// Tests of everything below the interface. They work only inside a fresh temporary folder.
//   ./build.sh test
#import "MGCompanions.h"
#import "MGLookList.h"
#import "MGShare.h"
#import "MGMedia.h"
#import "MGGitBlame.h"
#import "MGGitClone.h"
#import "MGGitSpace.h"
#import "MGDiff.h"
#import "MGArchive.h"
#import "MGPicture.h"
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGLevels.h"
#import "MGLines.h"
#import "MGSyntax.h"
#import "MGText.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGCarry.h"
#import "MGServerSpace.h"
#import "MGSubtitles.h"
#import "MGTools.h"
#import "MGTransfer.h"
#import "MGUpdate.h"
#import <CommonCrypto/CommonCrypto.h>
#import <CommonCrypto/CommonKeyDerivation.h>
#import <sys/stat.h>
#import <sys/xattr.h>

#include "Checks.inc"

static NSArray<NSString *> *Names(NSArray<MGItem *> *items) {
    NSMutableArray *names = [NSMutableArray array];
    for (MGItem *it in items) if (!it->isParent) [names addObject:it->name.precomposedStringWithCanonicalMapping];
    return names;
}
static MGItem *Find(NSArray<MGItem *> *items, NSString *name) {
    for (MGItem *it in items) if ([it->name isEqualToString:name]) return it;
    return nil;
}
static MGJob *Transfer(NSArray<NSString *> *paths, NSString *to, BOOL move, MGConflict conflict) {
    NSMutableArray *full = [NSMutableArray array];
    for (NSString *p in paths) [full addObject:P(p)];
    __block BOOL done = NO;
    MGJob *job = [MGTransfer transfer:full to:P(to) move:move conflict:conflict completion:^(MGJob *j) { done = YES; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return job;
}
/// Nothing may be left behind by an interrupted or refused operation.
static void CheckNoTemporaryFiles(void) {
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:root]) CHECK(![f.lastPathComponent hasPrefix:@".mg-"], @"%@", f);
}

static void TestListing(void) {
    for (NSString *n in @[@"file10.txt", @"file2.txt", @"File1.txt", @"żółw.jpg", @"zebra.jpg", @".hidden"]) Write([@"list" stringByAppendingPathComponent:n], n);
    MakeFolder(@"list/folder"); MakeFolder(@"list/Tool.app");
    symlink("folder", P(@"list/link").fileSystemRepresentation);
    symlink("nowhere", P(@"list/broken").fileSystemRepresentation);
    chmod(P(@"list/zebra.jpg").fileSystemRepresentation, 0444);
    [[NSURL fileURLWithPath:P(@"list/file2.txt")] setResourceValue:@6 forKey:NSURLLabelNumberKey error:nil];

    NSError *error = nil;
    NSMutableArray<MGItem *> *items = [MGDirectory list:P(@"list") showHidden:NO error:&error];
    CHECK(!error);
    CHECK(items[0]->isParent);
    EQUAL(items[0].path, root);
    [MGDirectory sort:items by:MGSortName ascending:YES];
    EQUAL(Names(items), (@[@"folder", @"link", @"Tool.app", @"broken", @"File1.txt", @"file2.txt", @"file10.txt", @"zebra.jpg", @"żółw.jpg"]));
    EQUAL(@(Find(items, @"file10.txt")->size), @10);
    EQUAL(@(Find(items, @"file2.txt")->tag), @(MGTagRed));
    CHECK(Find(items, @"link")->isFolder && (Find(items, @"link")->attributes & MGAttrLink));
    CHECK(!Find(items, @"broken")->isFolder);
    CHECK(Find(items, @"Tool.app")->isPackage && Find(items, @"Tool.app")->kind == MGKindApp);
    EQUAL(Find(items, @"zebra.jpg").attributesText, @"R");
    EQUAL(@(Find(items, @"zebra.jpg")->kind), @(MGKindImage));
    CHECK(Find([MGDirectory list:P(@"list") showHidden:YES error:nil], @".hidden")->attributes & MGAttrHidden);

    [MGDirectory sort:items by:MGSortSize ascending:NO foldersFirst:YES];
    BOOL files = NO, mixed = NO;
    for (MGItem *it in items) { if (!it->isFolder) files = YES; else if (files) mixed = YES; }
    CHECK(files && !mixed);
    [MGDirectory sort:items by:MGSortSize ascending:NO];
    CHECK(items[0]->isParent);
    EQUAL(Names(items)[0], @"żółw.jpg");
    [MGDirectory list:P(@"missing") showHidden:NO error:&error];
    CHECK(error);
}

/// A folder that several cores read at once: nothing lost, nothing twice, every value with its own name.
static void TestLargeListing(void) {
    NSString *folder = P(@"large");
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    enum { Count = 6000 };
    for (int i = 0; i < Count; i++) [[NSMutableData dataWithLength:i % 97] writeToFile:[folder stringByAppendingFormat:@"/%d", i] atomically:NO];
    for (int turn = 0; turn < 5; turn++) {
        NSMutableArray<MGItem *> *items = [MGDirectory list:folder showHidden:NO error:nil];
        CHECK(items.count == Count + 1 && items[0]->isParent);
        BOOL right = YES;
        for (MGItem *it in items) if (!it->isParent && it->size != it->name.intValue % 97) right = NO;
        CHECK(right && [NSSet setWithArray:[items valueForKey:@"path"]].count == Count + 1);
        [MGDirectory sort:items by:MGSortName ascending:YES];
        for (int i = 0; i < Count && right; i++) right = items[i + 1]->name.intValue == i;
        CHECK(right);
    }
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
}

static void TestSizes(void) {
    Write(@"size/a/b/c.txt", @"12345");
    Write(@"size/d.txt", @"123");
    symlink("/", P(@"size/loop").fileSystemRepresentation);
    int64_t n = [MGDirectory measure:P(@"size/a") cancelled:nil];
    EQUAL(@(n), @5);
    EQUAL(@([MGDirectory measure:P(@"size/a") cancelled:^BOOL { return YES; }]), @(-1));
    [MGDirectory cacheSize:5 of:P(@"size/a")];
    CHECK(Find([MGDirectory list:P(@"size") showHidden:NO error:nil], @"a")->sizeKnown);
    [MGDirectory invalidateSizeOf:P(@"size/a/b")];
    CHECK(![MGDirectory cachedSizeOf:P(@"size/a")]);
}

static void TestCopy(void) {
    Write(@"c/src/one.txt", @"one");
    Write(@"c/src/sub/two.txt", @"two");
    MakeFolder(@"c/src/empty"); MakeFolder(@"c/dst");
    symlink("one.txt", P(@"c/src/link").fileSystemRepresentation);
    setxattr(P(@"c/src/one.txt").fileSystemRepresentation, "user.test", "x", 1, 0, 0);
    chmod(P(@"c/src/sub").fileSystemRepresentation, 0555);
    SetDate(@"c/src/one.txt", 1000000000);

    MGJob *job = Transfer(@[@"c/src"], @"c/dst", NO, MGConflictSkip);
    EQUAL(@(job.state), @(MGJobDone));
    EQUAL(Read(@"c/dst/src/one.txt"), @"one");
    EQUAL(Read(@"c/dst/src/sub/two.txt"), @"two");
    CHECK([MGFileOps isFolder:P(@"c/dst/src/empty")]);
    EQUAL([NSFileManager.defaultManager destinationOfSymbolicLinkAtPath:P(@"c/dst/src/link") error:nil], @"one.txt");
    CHECK(getxattr(P(@"c/dst/src/one.txt").fileSystemRepresentation, "user.test", NULL, 0, 0, 0) == 1);
    EQUAL(@([MGItem itemAtPath:P(@"c/dst/src/one.txt")]->modified), @1000000000);
    struct stat st;
    stat(P(@"c/dst/src/sub").fileSystemRepresentation, &st);
    CHECK((st.st_mode & 0777) == 0555);
    chmod(P(@"c/src/sub").fileSystemRepresentation, 0755);
    chmod(P(@"c/dst/src/sub").fileSystemRepresentation, 0755);

    // The three answers to a conflict.
    Write(@"c/src/one.txt", @"newer");
    EQUAL([MGTransfer conflictsOf:@[P(@"c/src")] in:P(@"c/dst")], @[@"src"]);
    // Files deep in folders that become one are told with their way; a folder that only gets new files is one line.
    for (NSString *f in @[@"t/a/Trip/same.jpg", @"t/a/Trip/in/deep.jpg", @"t/a/Trip/new.jpg", @"t/a/Music/new.mp3", @"t/a/x.txt", @"t/b/Trip/same.jpg", @"t/b/Trip/in/deep.jpg", @"t/b/Trip/other.jpg", @"t/b/Music/old.mp3", @"t/b/x.txt"]) {
        [NSFileManager.defaultManager createDirectoryAtPath:P(f).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [@"x" writeToFile:P(f) atomically:NO encoding:NSUTF8StringEncoding error:nil];
    }
    NSArray *arriving = @[P(@"t/a/Trip"), P(@"t/a/Music"), P(@"t/a/x.txt")];
    NSMutableArray *there = [NSMutableArray array];
    for (NSArray *clash in [MGTransfer clashesOf:arriving in:P(@"t/b") most:99]) [there addObject:clash[1]];
    EQUAL(there, (@[P(@"t/b/Trip/in/deep.jpg"), P(@"t/b/Trip/same.jpg"), P(@"t/b/Music"), P(@"t/b/x.txt")]));
    CHECK([MGTransfer clashesOf:arriving in:P(@"t/b") most:2].count == 2, "no more than asked for");
    EQUAL([MGTransfer clashesOf:arriving in:P(@"t/a") most:99], @[]);
    Transfer(@[@"c/src"], @"c/dst", NO, MGConflictSkip);
    EQUAL(Read(@"c/dst/src/one.txt"), @"one");
    Transfer(@[@"c/src/one.txt"], @"c/dst/src", NO, MGConflictKeepBoth);
    EQUAL(Read(@"c/dst/src/one.txt"), @"one");
    EQUAL(Read(@"c/dst/src/one (1).txt"), @"newer");
    Write(@"c/dst/src/extra.txt", @"stays");
    Transfer(@[@"c/src"], @"c/dst", NO, MGConflictReplace);
    EQUAL(Read(@"c/dst/src/one.txt"), @"newer");
    EQUAL(Read(@"c/dst/src/extra.txt"), @"stays");

    // "Replace older" decides for every file, also inside folders.
    Write(@"c/age/src/old.txt", @"arrives"); Write(@"c/age/src/new.txt", @"arrives"); Write(@"c/age/src/same.txt", @"arrives");
    Write(@"c/age/dst/src/old.txt", @"there"); Write(@"c/age/dst/src/new.txt", @"there"); Write(@"c/age/dst/src/same.txt", @"there");
    for (NSString *f in @[@"src/old.txt", @"dst/src/new.txt", @"src/same.txt", @"dst/src/same.txt"]) SetDate([@"c/age/" stringByAppendingString:f], 1500000000);
    for (NSString *f in @[@"dst/src/old.txt", @"src/new.txt"]) SetDate([@"c/age/" stringByAppendingString:f], 1400000000);
    EQUAL(@(Transfer(@[@"c/age/src"], @"c/age/dst", NO, MGConflictReplaceOlder).state), @(MGJobDone));
    EQUAL(Read(@"c/age/dst/src/old.txt"), @"arrives");
    EQUAL(Read(@"c/age/dst/src/new.txt"), @"there");
    EQUAL(Read(@"c/age/dst/src/same.txt"), @"there");
    EQUAL(@(Transfer(@[@"c/age/src/old.txt", @"c/age/src/new.txt"], @"c/age/dst/src", YES, MGConflictReplaceOlder).state), @(MGJobDone));
    EQUAL(Read(@"c/age/src/new.txt"), @"arrives");

    // Into the same folder makes a copy, into itself is refused.
    Transfer(@[@"c/src/one.txt"], @"c/src", NO, MGConflictReplace);
    EQUAL(Read(@"c/src/one (1).txt"), @"newer");
    EQUAL(@(Transfer(@[@"c/src"], @"c/src/sub", NO, MGConflictReplace).state), @(MGJobFailed));
    CHECK(![MGFileOps exists:P(@"c/src/sub/src")]);
    symlink("src/sub", P(@"c/alias").fileSystemRepresentation);
    EQUAL(@(Transfer(@[@"c/src"], @"c/alias", YES, MGConflictReplace).state), @(MGJobFailed));

    // Two files with one name that arrive together both stay, whatever the answer is about a file that was there before.
    for (NSNumber *move in @[@NO, @YES]) for (NSNumber *there in @[@NO, @YES]) for (NSNumber *answer in @[@(MGConflictReplace), @(MGConflictSkip), @(MGConflictReplaceOlder), @(MGConflictKeepBoth)]) {
        NSString *f = [NSString stringWithFormat:@"c/two/%@%@%@", move, there, answer], *(^in)(NSString *) = ^(NSString *name) { return [f stringByAppendingPathComponent:name]; };
        Write(in(@"1/report.txt"), @"first"); Write(in(@"2/Report.txt"), @"second"); Write(in(@"3/report.txt"), @"third");
        MakeFolder(in(@"to"));
        if (there.boolValue) { Write(in(@"to/report.txt"), @"before"); SetDate(in(@"to/report.txt"), 1400000000); }
        EQUAL(@(Transfer(@[in(@"1/report.txt"), in(@"2/Report.txt"), in(@"3/report.txt")], in(@"to"), move.boolValue, answer.integerValue).state), @(MGJobDone));
        NSMutableArray *all = [NSMutableArray array];
        for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:P(in(@"to")) error:nil]) [all addObject:Read([in(@"to") stringByAppendingPathComponent:n])];
        [all sortUsingSelector:@selector(compare:)];
        BOOL skipped = there.boolValue && answer.integerValue == MGConflictSkip, both = there.boolValue && answer.integerValue == MGConflictKeepBoth;
        EQUAL(all, skipped ? @[@"before"] : both ? (@[@"before", @"first", @"second", @"third"]) : (@[@"first", @"second", @"third"]));
        CHECK([MGFileOps exists:P(in(@"1/report.txt"))] == (!move.boolValue || skipped));
    }
    // Folders too.
    Write(@"c/pair/1/photos/a.txt", @"first"); Write(@"c/pair/2/photos/a.txt", @"second"); Write(@"c/pair/to/photos/a.txt", @"before");
    Transfer(@[@"c/pair/1/photos", @"c/pair/2/photos"], @"c/pair/to", NO, MGConflictReplace);
    EQUAL(Read(@"c/pair/to/photos/a.txt"), @"first");
    EQUAL(Read(@"c/pair/to/photos (1)/a.txt"), @"second");

    // A file never replaces a folder; a hard link to the source is left alone.
    MakeFolder(@"c/clash/one.txt");
    Write(@"c/clash/one.txt/keep", @"keep");
    EQUAL(@(Transfer(@[@"c/src/one.txt"], @"c/clash", YES, MGConflictReplace).state), @(MGJobFailed));
    EQUAL(Read(@"c/clash/one.txt/keep"), @"keep");
    EQUAL(Read(@"c/src/one.txt"), @"newer");
    MakeFolder(@"c/hard");
    link(P(@"c/src/one.txt").fileSystemRepresentation, P(@"c/hard/one.txt").fileSystemRepresentation);
    Transfer(@[@"c/src/one.txt"], @"c/hard", YES, MGConflictReplace);
    EQUAL(Read(@"c/src/one.txt"), @"newer");
    CheckNoTemporaryFiles();
}

/// Two folders that hold the same at the top and differ deep inside.
static void TestInside(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    void (^put)(NSString *, NSString *, int) = ^(NSString *at, NSString *text, int later) {
        [fm createDirectoryAtPath:P(at).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
        [text writeToFile:P(at) atomically:NO encoding:NSUTF8StringEncoding error:nil];
        [fm setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970:1700000000 + later] } ofItemAtPath:P(at) error:nil];
    };
    MGInside *(^look)(BOOL) = ^(BOOL hidden) { return [MGDirectory inside:P(@"in/a") and:P(@"in/b") showHidden:hidden cancelled:nil seen:nil]; };
    for (NSString *side in @[@"in/a", @"in/b"]) for (NSString *f in @[@"same.txt", @"x/y/z/deep.txt", @"x/two.txt", @".git/config"]) put([side stringByAppendingPathComponent:f], @"1", 0);
    MGInside *i = look(YES);
    CHECK(!i.differs && !i->hidden && !i->links, "the same");
    put(@"in/a/x/y/z/deep.txt", @"2", 1);
    CHECK(look(YES)->different == 0, "two seconds are no difference");
    put(@"in/a/x/y/z/deep.txt", @"2", 3);
    CHECK(look(YES)->different == 1, "another date three folders down");
    put(@"in/b/x/two.txt", @"12", 0);                     // another size
    put(@"in/a/only/1.txt", @"1", 0); put(@"in/a/only/2.txt", @"1", 0);   // a folder that is missing counts once
    put(@"in/a/kind", @"1", 0); put(@"in/b/kind/x", @"1", 0);
    put(@"in/b/fresh.txt", @"1", 0);
    CHECK(look(YES)->different == 5, "%lu", look(YES)->different);
    // Hidden files, and everything inside a hidden folder
    put(@"in/a/.git/config", @"22", 0); put(@"in/a/.git/new", @"1", 0); put(@"in/b/.dot", @"1", 0);
    CHECK(look(YES)->different == 8 && !look(YES)->hidden, "%lu", look(YES)->different);
    CHECK(look(NO)->different == 5 && look(NO)->hidden == 3, "%lu %lu", look(NO)->different, look(NO)->hidden);
    // The same name in two ways of writing
    put(@"in/a/za\u017c\u00f3.txt", @"1", 0); put(@"in/b/zaz\u0307o\u0301.txt", @"1", 0);
    put(@"in/a/Big.txt", @"1", 0); put(@"in/b/big.TXT", @"1", 0);
    CHECK(look(NO)->different == 5, "%lu", look(NO)->different);
    // A link to the folder above would never end
    for (NSString *side in @[@"in/a", @"in/b"]) symlink("..", P([side stringByAppendingPathComponent:@"x/up"]).fileSystemRepresentation);
    i = look(NO);
    CHECK(i->different == 5 && i->links == 1 && !i->unread, "%lu %lu", i->different, i->links);
    chmod(P(@"in/b/x/y").fileSystemRepresentation, 0);
    i = look(NO);
    chmod(P(@"in/b/x/y").fileSystemRepresentation, 0755);
    CHECK(i->unread && i.differs && i->different == 4, "%lu", i->different);
    CHECK(![MGDirectory inside:P(@"in/a") and:P(@"in/b") showHidden:NO cancelled:^BOOL { return YES; } seen:nil], "cancelled");
}

static void TestMove(void) {
    Write(@"m/a/x.txt", @"x"); Write(@"m/a/sub/y.txt", @"y"); MakeFolder(@"m/b");
    EQUAL(@(Transfer(@[@"m/a"], @"m/b", YES, MGConflictSkip).state), @(MGJobDone));
    EQUAL(Read(@"m/b/a/sub/y.txt"), @"y");
    CHECK(![MGFileOps exists:P(@"m/a")]);

    // Merging: what was skipped has to stay at the source.
    Write(@"m/a/x.txt", @"other"); Write(@"m/a/new.txt", @"new");
    Transfer(@[@"m/a"], @"m/b", YES, MGConflictSkip);
    EQUAL(Read(@"m/b/a/x.txt"), @"x");
    EQUAL(Read(@"m/b/a/new.txt"), @"new");
    EQUAL(Read(@"m/a/x.txt"), @"other");
    CHECK(![MGFileOps exists:P(@"m/a/new.txt")]);
    Transfer(@[@"m/a"], @"m/b", YES, MGConflictReplace);
    EQUAL(Read(@"m/b/a/x.txt"), @"other");
    CHECK(![MGFileOps exists:P(@"m/a")]);
}

static MGAction *Perform(MGAction *action, BOOL undo, BOOL expected) {
    __block MGAction *rest;
    __block BOOL finished = NO;
    MGJob *job = [MGTransfer perform:action undo:undo completion:^(MGJob *j, MGAction *done, MGAction *failed) { rest = expected ? done : failed; finished = YES; }];
    while (!finished) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    CHECK((job.state == MGJobDone) == expected, @"%@", job.detail);
    return rest;
}

/// A link is one small file, wherever it leads, and a file that is reached in two ways is still one file. Neither may cost
/// anything, on one disk or between two.
static void TestLinksAndItself(void) {
    NSArray<NSArray<NSString *> *> *disks = @[@[@"", @"l/here"], @[@"ExFAT", @"l/exfat"], @[@"MS-DOS FAT32", @"l/fat"], @[@"Case-sensitive APFS", @"l/case"]];
    for (NSArray<NSString *> *disk in disks) {
        NSString *there = disk[1], *image = [P(there) stringByAppendingPathExtension:@"dmg"];
        MakeFolder(there);
        if (disk[0].length && ([MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"create", @"-size", @"60m", @"-fs", disk[0], @"-volname", @"MGLINKS", image] folder:nil input:nil].status
            || [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"attach", image, @"-nobrowse", @"-mountpoint", P(there)] folder:nil input:nil].status)) { fprintf(stderr, "skipped: no disk image\n"); continue; }
        NSString *(^at)(NSString *) = ^(NSString *path) { return [there stringByAppendingPathComponent:path]; };
        BOOL (^isLink)(NSString *) = ^BOOL(NSString *path) { struct stat st; return !lstat(P(path).fileSystemRepresentation, &st) && S_ISLNK(st.st_mode); };
        void (^link)(NSString *, NSString *) = ^(NSString *to, NSString *path) { unlink(P(path).fileSystemRepresentation); CHECK(!symlink(P(to).fileSystemRepresentation, P(path).fileSystemRepresentation), @"%@", path); };
        for (NSNumber *conflict in @[@(MGConflictSkip), @(MGConflictReplace), @(MGConflictReplaceOlder), @(MGConflictKeepBoth)]) {
            for (NSNumber *move in @[@NO, @YES]) {
                NSString *what = [NSString stringWithFormat:@"%@ %@ %@", there, conflict, move];
                NSString *n = [NSString stringWithFormat:@"%@%@", conflict, move], *from = [NSString stringWithFormat:@"l/from%@-%@", disk[1].lastPathComponent, n], *to = at(n);
                NSString *(^in)(NSString *) = ^(NSString *name) { return [from stringByAppendingPathComponent:name]; };
                NSString *(^out)(NSString *) = ^(NSString *name) { return [to stringByAppendingPathComponent:name]; };
                // 1. A link to a folder, where a folder of that name is already, also deep inside of a folder.
                Write(in(@"real/photo.jpg"), @"photo"); Write(in(@"real/deep/more.jpg"), @"more");
                link(in(@"real"), in(@"trip"));
                MakeFolder(in(@"album")); link(in(@"real"), in(@"album/trip")); Write(in(@"album/own.txt"), @"own");
                Write(out(@"trip/theirs.txt"), @"theirs"); Write(out(@"album/trip/theirs.txt"), @"theirs");
                Transfer(@[in(@"trip"), in(@"album")], to, move.boolValue, conflict.integerValue);
                CHECK([Read(in(@"real/photo.jpg")) isEqual:@"photo"] && [Read(in(@"real/deep/more.jpg")) isEqual:@"more"], @"%@", what);
                CHECK([Read(out(@"trip/theirs.txt")) isEqual:@"theirs"] && [Read(out(@"album/trip/theirs.txt")) isEqual:@"theirs"], @"%@", what);
                CHECK(![MGFileOps exists:P(out(@"trip/photo.jpg"))] && ![MGFileOps exists:P(out(@"album/trip/photo.jpg"))], @"%@", what);
                CHECK(isLink(in(@"trip")) || (move.boolValue && conflict.integerValue == MGConflictKeepBoth && isLink(out(@"trip (1)"))), @"%@", what);
                // 2. With a free name the link itself goes, and nothing else.
                link(in(@"real"), in(@"free"));
                Transfer(@[in(@"free")], to, move.boolValue, conflict.integerValue);
                CHECK(isLink(out(@"free")) && isLink(in(@"free")) == !move.boolValue && [Read(in(@"real/photo.jpg")) isEqual:@"photo"], @"%@", what);
                // 3. A real folder, where a link of that name leads elsewhere: nothing goes through it.
                Write(in(@"way/a.txt"), @"a"); Write(out(@"elsewhere/b.txt"), @"b");
                link(out(@"elsewhere"), out(@"way"));
                Transfer(@[in(@"way")], to, move.boolValue, conflict.integerValue);
                CHECK(isLink(out(@"way")) && ![MGFileOps exists:P(out(@"elsewhere/a.txt"))] && [Read(out(@"elsewhere/b.txt")) isEqual:@"b"], @"%@", what);
                CHECK([Read(in(@"way/a.txt")) isEqual:@"a"] || [Read(out(@"way (1)/a.txt")) isEqual:@"a"], @"%@", what);
                // 4. The same folder in both panels: through a link, and with other capitals.
                Write(out(@"same/file.txt"), @"only one"); Write(out(@"same/folder/x.txt"), @"x");
                link(out(@"same"), out(@"alias"));
                for (NSString *way in @[@"alias", @"SAME"]) {
                    if (![MGFileOps exists:P(out(way))]) continue;   // a disk where capitals matter
                    for (NSString *start in @[@"same", way]) {
                        NSString *end = [start isEqualToString:way] ? @"same" : way;
                        struct stat before, after;
                        lstat(P(out(@"same/file.txt")).fileSystemRepresentation, &before);
                        CHECK(![MGTransfer conflictsOf:@[P(out([start stringByAppendingPathComponent:@"file.txt"]))] in:P(out(end))].count, @"%@", what);
                        MGJob *job = Transfer(@[out([start stringByAppendingPathComponent:@"file.txt"]), out([start stringByAppendingPathComponent:@"folder"])], out(end), move.boolValue, conflict.integerValue);
                        lstat(P(out(@"same/file.txt")).fileSystemRepresentation, &after);
                        CHECK([Read(out(@"same/file.txt")) isEqual:@"only one"] && [Read(out(@"same/folder/x.txt")) isEqual:@"x"] && before.st_ino == after.st_ino, @"%@ %@", what, way);
                        for (MGStep *s in job.action.steps) CHECK(s->kind != MGStepTrashed && s->kind != MGStepMoved, @"%@ %@", what, way);
                    }
                }
                // A link onto the file that it leads to.
                Write(out(@"own/file.txt"), @"only one"); link(out(@"own/file.txt"), in(@"file.txt"));
                MGJob *onto = Transfer(@[in(@"file.txt")], out(@"own"), move.boolValue, conflict.integerValue);
                CHECK([Read(out(@"own/file.txt")) isEqual:@"only one"], @"%@", what);
                for (MGStep *s in onto.action.steps) CHECK(s->kind != MGStepTrashed, @"%@", what);
                unlink(P(in(@"file.txt")).fileSystemRepresentation);
                // 5. Empty files have no place on some disks, and must not be taken for one another.
                Write(in(@"empty.txt"), @""); Write(out(@"other/empty.txt"), @""); Write(out(@"empties/one.txt"), @""); Write(out(@"empties/deeper/one.txt"), @"");
                Transfer(@[out(@"empties/one.txt")], out(@"empties/deeper"), move.boolValue, conflict.integerValue);
                CHECK([MGFileOps exists:P(out(@"empties/deeper/one.txt"))], @"%@", what);
                if (move.boolValue && conflict.integerValue == MGConflictReplace) CHECK(![MGFileOps exists:P(out(@"empties/one.txt"))], @"%@", what);
            }
        }
        if (disk[0].length) [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", P(there), @"-force"] folder:nil input:nil];
    }
    CheckNoTemporaryFiles();
}

/// Another volume, where neither cloning nor renaming works. Skipped when a disk image cannot be attached.
static void TestOtherVolume(void) {
    NSString *image = P(@"disk.dmg"), *mount = P(@"disk");
    MakeFolder(@"disk");
    if ([MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"create", @"-size", @"60m", @"-fs", @"ExFAT", @"-volname", @"MGTest", image] folder:nil input:nil].status
        || [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"attach", image, @"-nobrowse", @"-mountpoint", mount] folder:nil input:nil].status) {
        fprintf(stderr, "skipped: no disk image\n");
        return;
    }
    NSMutableData *big = [NSMutableData dataWithLength:20 << 20];
    arc4random_buf(big.mutableBytes, big.length);
    MakeFolder(@"v/folder/sub");
    [big writeToFile:P(@"v/folder/sub/big.bin") atomically:NO];
    Write(@"v/folder/small.txt", @"small");
    MGJob *job = Transfer(@[@"v/folder"], @"disk", NO, MGConflictSkip);
    EQUAL(@(job.state), @(MGJobDone));
    EQUAL([NSData dataWithContentsOfFile:P(@"disk/folder/sub/big.bin")], big);
    MGAction *action = Transfer(@[@"disk/folder"], @"v/folder", YES, MGConflictSkip).action;
    action = Perform(action, YES, YES);   // back to the other disk
    EQUAL([NSData dataWithContentsOfFile:P(@"disk/folder/sub/big.bin")], big);
    CHECK(![MGFileOps exists:P(@"v/folder/folder")]);
    Perform(action, NO, YES);
    EQUAL([NSData dataWithContentsOfFile:P(@"v/folder/folder/sub/big.bin")], big);
    CHECK(![MGFileOps exists:P(@"disk/folder")]);

    // Replacing on another disk: the new one arrives, and nothing is left beside it.
    Write(@"v/r/same.txt", @"new"); Write(@"disk/same.txt", @"old");
    EQUAL(@(Transfer(@[@"v/r/same.txt"], @"disk", YES, MGConflictReplace).state), @(MGJobDone));
    EQUAL(Read(@"disk/same.txt"), @"new");
    CHECK(![MGFileOps exists:P(@"v/r/same.txt")]);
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
    EQUAL(@(Transfer(@[@"v/log.bin"], @"disk", YES, MGConflictSkip).state), @(MGJobFailed));
    dispatch_semaphore_signal(stop);
    dispatch_semaphore_wait(stopped, DISPATCH_TIME_FOREVER);
    CHECK([MGFileOps exists:P(@"v/log.bin")]);
    [NSFileManager.defaultManager removeItemAtPath:P(@"disk/log.bin") error:nil];
    // The disk is pulled out in the middle: every file is still on one of the two.
    for (int i = 0; i < 300; i++) Write([NSString stringWithFormat:@"v/many/%d.txt", i], @"kept");

    // Two jobs on one external disk take turns.
    MakeFolder(@"disk/one"); MakeFolder(@"disk/two");
    __block int finished = 0;
    BOOL waited = NO;
    NSArray<MGJob *> *jobs = @[[MGTransfer transfer:@[P(@"v/folder/sub")] to:P(@"disk/one") move:NO conflict:MGConflictSkip completion:^(MGJob *j) { finished++; }],
                               [MGTransfer transfer:@[P(@"v/folder/small.txt")] to:P(@"disk/two") move:NO conflict:MGConflictSkip completion:^(MGJob *j) { finished++; }],
                               [MGTransfer transfer:@[P(@"v/folder/small.txt")] to:P(@"disk/one") move:NO conflict:MGConflictSkip completion:^(MGJob *j) { finished++; }]];
    while (finished < 3) {
        for (MGJob *j in jobs) waited |= j.waiting;
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.0002]];
    }
    CHECK(waited);
    for (MGJob *j in jobs) EQUAL(@(j.state), @(MGJobDone));
    EQUAL(Read(@"disk/two/small.txt"), @"small");
    [NSFileManager.defaultManager removeItemAtPath:P(@"disk/one") error:nil];

    // Too big for what is left: fails, keeps the source, cleans up.
    [[NSMutableData dataWithLength:70 << 20] writeToFile:P(@"v/huge.bin") atomically:NO];
    EQUAL(@(Transfer(@[@"v/huge.bin"], @"disk", YES, MGConflictSkip).state), @(MGJobFailed));
    CHECK([MGFileOps exists:P(@"v/huge.bin")]);
    CHECK(![MGFileOps exists:P(@"disk/huge.bin")]);

    // Cancel in the middle.
    __block BOOL done = NO;
    job = [MGTransfer transfer:@[P(@"v/folder")] to:P(@"disk") move:YES conflict:MGConflictSkip completion:^(MGJob *j) { done = YES; }];
    [job cancel];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    EQUAL(@(job.state), @(MGJobCancelled));
    EQUAL([NSData dataWithContentsOfFile:P(@"v/folder/folder/sub/big.bin")], big);
    CheckNoTemporaryFiles();
    done = NO;
    job = [MGTransfer transfer:@[P(@"v/many")] to:P(@"disk") move:YES conflict:MGConflictSkip completion:^(MGJob *j) { done = YES; }];
    while (!done && job.fraction < 0.3) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.0005]];
    [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", mount, @"-force"] folder:nil input:nil];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    NSUInteger here = 0;
    for (int i = 0; i < 300; i++) here += [Read([NSString stringWithFormat:@"v/many/%d.txt", i]) isEqual:@"kept"];
    printf("pulled out: %s, %lu of 300 originals kept, %s\n", job.state == MGJobFailed ? "reported" : "finished before", here, job.detail.UTF8String);
    CHECK(here == 300 || job.state == MGJobDone);
}

static void TestSubtitles(void) {
    NSArray<MGCue *> *c = [MGSubtitles read:@"\uFEFF1\r\n00:00:01,500 --> 00:00:03,000\r\n<i>Zażółć</i>\r\ngęślą\r\n\r\n2\r\n01:00:05,000 --> 01:00:06,000\r\n{\\an8}Koniec\r\n" fps:0];
    CHECK(c.count == 2 && c[0]->from == 1.5 && c[0]->to == 3 && c[1]->from == 3605);
    EQUAL(c[0]->text, @"Zażółć\ngęślą"); EQUAL(c[1]->text, @"Koniec");
    c = [MGSubtitles read:@"1\n00:00:01,000 --> 00:00:02,000\nA\n2\n00:00:03,000 --> 00:00:04,000\nB" fps:0];   // no empty line between them
    CHECK(c.count == 2); EQUAL(c[0]->text, @"A"); EQUAL(c[1]->text, @"B");
    c = [MGSubtitles read:@"WEBVTT\n\n00:01.000 --> 00:02.000 align:start\nHi" fps:0];
    CHECK(c.count == 1 && c[0]->from == 1 && c[0]->to == 2); EQUAL(c[0]->text, @"Hi");
    c = [MGSubtitles read:@"{1}{1}25\n{25}{50}/Raz|{y:i}dwa\n{100}{125}Trzy" fps:30];
    CHECK(c.count == 2 && c[0]->from == 1 && c[0]->to == 2 && c[1]->from == 4); EQUAL(c[0]->text, @"Raz\ndwa");
    CHECK([MGSubtitles read:@"{60}{120}x" fps:30][0]->from == 2);
    c = [MGSubtitles read:@"[10][25]/Raz|dwa" fps:0];
    CHECK(c.count == 1 && c[0]->from == 1 && c[0]->to == 2.5); EQUAL(c[0]->text, @"Raz\ndwa");
    c = [MGSubtitles read:@"00:00:01:Raz\n00:00:03:Dwa" fps:0];
    CHECK(c.count == 2 && c[0]->to == 3 && c[1]->to == 8); EQUAL(c[0]->text, @"Raz");
    c = [MGSubtitles read:@"[Events]\nDialogue: 0,0:00:05.00,0:00:06.50,Default,,0,0,0,,{\\b1}Tak, no\\Nnie\nDialogue: 0,0:00:01.00,0:00:07.00,Default,,0,0,0,,Tło" fps:0];
    CHECK(c.count == 2 && c[0]->from == 1);   // sorted
    EQUAL([MGSubtitles textIn:c at:5.5], @"Tło\nTak, no\nnie"); EQUAL([MGSubtitles textIn:c at:6.8], @"Tło");
    CHECK(![MGSubtitles textIn:c at:0.5] && ![MGSubtitles textIn:c at:7] && ![MGSubtitles textIn:@[] at:1]);
    CHECK([MGSubtitles read:@"" fps:0].count == 0 && [MGSubtitles read:@"{}{}[\n::\n-->\nDialogue:" fps:0].count <= 1);

    for (NSString *f in @[@"v/Film.mkv", @"v/Film.en.srt", @"v/Film.srt", @"v/Film 2.mp4", @"v/Other.srt", @"v/notes.txt", @"v/Napisy/Film.pl.sub"]) Write(f, @"x");
    NSUInteger sure = 0;
    NSArray *files = [MGSubtitles filesFor:P(@"v/Film.mkv") sure:&sure];
    CHECK(files.count == 4 && sure == 3 && ![files containsObject:P(@"v/notes.txt")]);
    EQUAL(files[0], P(@"v/Film.srt")); EQUAL(files.lastObject, P(@"v/Other.srt"));
    [MGSubtitles filesFor:P(@"v/Film 2.mp4") sure:&sure];
    CHECK(sure == 0);                         // offered, not taken
    Write(@"v/Film 2.srt", @"x");
    [MGSubtitles filesFor:P(@"v/Film.mkv") sure:&sure];
    CHECK(sure == 3);                         // those of the second part are not for the first
    Write(@"w/Movie.2026.mp4", @"x"); Write(@"w/napisy-pl.srt", @"x");
    files = [MGSubtitles filesFor:P(@"w/Movie.2026.mp4") sure:&sure];
    CHECK(files.count == 1 && sure == 1);     // the only film of the folder
    for (NSString *f in @[@"s/Show.S01E02.1080p.mp4", @"s/Show.S01E03.mp4", @"s/show 1x02 pl.srt", @"s/show 1x03 pl.srt"]) Write(f, @"x");
    files = [MGSubtitles filesFor:P(@"s/Show.S01E02.1080p.mp4") sure:&sure];
    CHECK(sure == 1); EQUAL(files[0], P(@"s/show 1x02 pl.srt"));
}

/// Saving a text replaces all of it or nothing, and the file stays the same one to everybody else.
static void TestWrite(void) {
    Write(@"w/a.txt", @"old");
    const char *path = P(@"w/a.txt").fileSystemRepresentation;
    chmod(path, 0640);
    setxattr(path, "test", "mark", 4, 0, 0);
    NSData *text = [@"new" dataUsingEncoding:NSUTF8StringEncoding];
    CHECK([MGFileOps write:text to:P(@"w/a.txt") error:nil]);
    EQUAL(Read(@"w/a.txt"), @"new");
    struct stat st;
    char mark[8] = "";
    CHECK(!stat(path, &st));
    EQUAL(@(st.st_mode & 0777), @0640);
    CHECK(getxattr(path, "test", mark, 7, 0, 0) == 4 && !strcmp(mark, "mark"));
    CHECK(time(NULL) - st.st_mtime < 5);
    link(path, P(@"w/b.txt").fileSystemRepresentation);
    symlink("a.txt", P(@"w/c.txt").fileSystemRepresentation);
    CHECK([MGFileOps write:[@"link" dataUsingEncoding:NSUTF8StringEncoding] to:P(@"w/c.txt") error:nil]);
    EQUAL(Read(@"w/b.txt"), @"link");
    CHECK(!lstat(P(@"w/c.txt").fileSystemRepresentation, &st) && S_ISLNK(st.st_mode));
    CHECK(![MGFileOps write:text to:P(@"w/none/a.txt") error:nil]);
    EQUAL(@([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"w") error:nil].count), @3);
}

static void TestFileOps(void) {
    // Without full access macOS asks about these; with it nothing is guarded.
    BOOL asks = !MGDirectory.hasFullAccess;
    NSString *home = NSHomeDirectory();
    CHECK([MGDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop/a/b"]] == asks && [MGDirectory isGuarded:@"/Volumes/Disk"] == asks);
    CHECK(![MGDirectory isGuarded:home] && ![MGDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop2"]] && ![MGDirectory isGuarded:@"/Applications"]);
    CHECK([MGDirectory holdsGuarded:home] == asks && [MGDirectory holdsGuarded:@"/"] == asks && ![MGDirectory holdsGuarded:@"/Applications"]);
    MGDirectory.allowedFolders = [NSSet setWithObject:[home stringByAppendingPathComponent:@"Desktop"]];
    CHECK(![MGDirectory isGuarded:[home stringByAppendingPathComponent:@"Desktop/a"]] && [MGDirectory isGuarded:[home stringByAppendingPathComponent:@"Documents"]] == asks);
    MGDirectory.allowedFolders = NSSet.set;
    Write(@"o/a.txt", @"a"); Write(@"o/b.txt", @"b");
    NSError *error = nil;
    CHECK(![MGFileOps rename:P(@"o/a.txt") to:P(@"o/b.txt") error:&error] && error);
    EQUAL(Read(@"o/b.txt"), @"b");
    CHECK([MGFileOps rename:P(@"o/a.txt") to:P(@"o/A.txt") error:nil]);
    CHECK([[NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"o") error:nil] containsObject:@"A.txt"]);
    CHECK([MGFileOps validateName:@"a/b"] && [MGFileOps validateName:@".."] && [MGFileOps validateName:@""] && ![MGFileOps validateName:@"ok.txt"]);
    CHECK(![MGFileOps createEmptyFile:P(@"o/b.txt") error:nil]);
    EQUAL([MGFileOps freePathFor:P(@"o/b.txt")], P(@"o/b (1).txt"));
    Write(@"o/b (1).txt", @"taken"); Write(@"o/b (3).txt", @"taken"); Write(@"o/.hidden", @"");
    MakeFolder(@"o/Version 1.2");
    EQUAL([MGFileOps freePathFor:P(@"o/b.txt")], P(@"o/b (2).txt"));
    EQUAL([MGFileOps freePathFor:P(@"o/.hidden")], P(@"o/.hidden (1)"));
    EQUAL([MGFileOps freePathFor:P(@"o/Version 1.2")], P(@"o/Version 1.2 (1)"));
    MakeFolder(@"o/Thing.app");
    EQUAL([MGFileOps freePathFor:P(@"o/Thing.app")], P(@"o/Thing (1).app"));
    rmdir(P(@"o/Thing.app").fileSystemRepresentation);
    unlink(P(@"o/b (1).txt").fileSystemRepresentation); unlink(P(@"o/b (3).txt").fileSystemRepresentation); unlink(P(@"o/.hidden").fileSystemRepresentation); rmdir(P(@"o/Version 1.2").fileSystemRepresentation);
    Write(@"o/keep/inside.txt", @"inside");
    symlink("keep", P(@"o/link").fileSystemRepresentation);
    EQUAL(([MGFileOps remove:@[P(@"o/link"), P(@"o/none")] permanently:YES action:nil error:&error]), (@[]));
    EQUAL(Read(@"o/keep/inside.txt"), @"inside");
    CHECK([MGFileOps hasTrash:P(@"o")]);
}

static void TestTools(void) {
    Write(@"t/abc.txt", @"abc");
    NSString *md5 = nil;
    EQUAL([MGTools sha256:P(@"t/abc.txt") md5:&md5 error:nil], @"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad");
    EQUAL(md5, @"900150983cd24fb0d6963f7d28e17f72");

    NSUInteger ok;
    NSArray<NSString *> *failed, *missing;
    Write(@"t/other.txt", @"other");
    EQUAL(@([MGTools createManifest:P(@"t/checksums.sha256") forFolder:P(@"t") error:nil]), @2);
    [[@"\uFEFF" stringByAppendingString:[Read(@"t/checksums.sha256") stringByReplacingOccurrencesOfString:@"\n" withString:@"\r\n"]]
        writeToFile:P(@"t/windows.sha256") atomically:NO encoding:NSUTF8StringEncoding error:nil];
    CHECK([MGTools verifyManifest:P(@"t/windows.sha256") ok:&ok failed:&failed missing:&missing error:nil] && ok == 2 && !failed.count && !missing.count);
    Write(@"t/abc.txt", @"changed");
    unlink(P(@"t/other.txt").fileSystemRepresentation);
    CHECK([MGTools verifyManifest:P(@"t/checksums.sha256") ok:&ok failed:&failed missing:&missing error:nil] && !ok && failed.count == 1 && missing.count == 1);

    NSMutableData *blob = [NSMutableData dataWithLength:(3 << 20) + 7];
    arc4random_buf(blob.mutableBytes, blob.length);
    [blob writeToFile:P(@"t/blob") atomically:NO];
    CHECK([MGTools encrypt:P(@"t/blob") to:P(@"t/blob.mgenc") password:@"zażółć" error:nil]);
    CHECK([MGTools decrypt:P(@"t/blob.mgenc") to:P(@"t/plain") password:@"zażółć" error:nil]);
    EQUAL([NSData dataWithContentsOfFile:P(@"t/plain")], blob);
    CHECK(![MGTools decrypt:P(@"t/blob.mgenc") to:P(@"t/plain") password:@"zażółć" error:nil]);   // would overwrite
    // Written by OpenSSL and Python from the description of the Windows format: password "secret".
    [[[NSData alloc] initWithBase64EncodedString:@"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh/tgJOUEMcv2ebNp20p286IAGAqD189M8ev0QYY2Jrctw==" options:0]
        writeToFile:P(@"t/foreign.mgenc") atomically:NO];
    CHECK([MGTools decrypt:P(@"t/foreign.mgenc") to:P(@"t/foreign") password:@"secret" error:nil]);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/foreign") encoding:NSUTF8StringEncoding error:nil], @"hello from windows");
    // A wrong password and any damage are noticed, always and before a file appears.
    for (NSNumber *size in @[@0, @1, @15, @16, @17, @(1 << 20), @((1 << 20) + 5), @(3 << 20)]) {
        NSMutableData *plain = [NSMutableData dataWithLength:size.unsignedIntegerValue];
        arc4random_buf(plain.mutableBytes, plain.length);
        [plain writeToFile:P(@"t/c") atomically:NO];
        CHECK([MGTools encrypt:P(@"t/c") to:P(@"t/c.mgenc") password:@"pass" error:nil]);
        CHECK(![MGTools decrypt:P(@"t/c.mgenc") to:P(@"t/c2") password:@"wrong" error:nil] && ![MGFileOps exists:P(@"t/c2")], @"%@", size);
        CHECK([MGTools decrypt:P(@"t/c.mgenc") to:P(@"t/c2") password:@"pass" error:nil] && [[NSData dataWithContentsOfFile:P(@"t/c2")] isEqual:plain], @"%@", size);
        for (NSString *f in @[@"t/c", @"t/c.mgenc", @"t/c2"]) unlink(P(f).fileSystemRepresentation);
    }
    Write(@"t/d", @"a text of several blocks, forty characters");
    CHECK([MGTools encrypt:P(@"t/d") to:P(@"t/d.mgenc") password:@"pass" error:nil]);
    NSData *sealed = [NSData dataWithContentsOfFile:P(@"t/d.mgenc")];
    for (int i = 0; i < 10; i++) CHECK(![MGTools decrypt:P(@"t/d.mgenc") to:P(@"t/d2") password:@(i).stringValue error:nil]);
    for (NSUInteger i = 8; i < sealed.length; i += 5) {
        NSMutableData *hurt = [sealed mutableCopy];
        ((uint8_t *)hurt.mutableBytes)[i] ^= 1;
        [hurt writeToFile:P(@"t/hurt.mgenc") atomically:NO];
        CHECK(![MGTools decrypt:P(@"t/hurt.mgenc") to:P(@"t/d2") password:@"pass" error:nil], @"byte %lu", i);
    }
    [[sealed subdataWithRange:NSMakeRange(0, sealed.length - 16)] writeToFile:P(@"t/hurt.mgenc") atomically:NO];
    CHECK(![MGTools decrypt:P(@"t/hurt.mgenc") to:P(@"t/d2") password:@"pass" error:nil]);
    // Written by OpenSSL and Python from the description of the format, and a sample from this application that Windows reads too.
    // The password has its letters in the other of the two ways Unicode allows.
    [[[NSData alloc] initWithBase64EncodedString:@"TUdGSUxFUzKqbrY/JJBD8SsFec5yvUZWsuAekc+zEKd2VU7HDXFYLhRBw0VP1RDgG40ede1hMgxkjFa5gQwVo4YIYIe+EHIcw+FU9f4dp5Yw8ALq6RQLmA83zVb9pIeJjqRLTzrCS4pPwbm8ydl+onkBBO7qihPCLLHVDuy+r+YjFUNX7bGh9g==" options:0] writeToFile:P(@"t/foreign2.mgenc") atomically:NO];
    NSString *password = @"zażółć gęślą jaźń".decomposedStringWithCanonicalMapping;
    CHECK([MGTools decrypt:P(@"t/foreign2.mgenc") to:P(@"t/foreign2") password:password error:nil]);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/foreign2") encoding:NSUTF8StringEncoding error:nil], @"Pchnąć w tę łódź jeża lub ośm skrzyń fig.\n");
    CHECK([MGTools decrypt:@"Tests/Samples/written-on-mac.mgenc" to:P(@"t/sample") password:password error:nil]);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/sample") encoding:NSUTF8StringEncoding error:nil], @"Pchnąć w tę łódź jeża lub ośm skrzyń fig.\n");
    CHECK(![MGTools decrypt:P(@"t/abc.txt") to:P(@"t/bad") password:@"x" error:nil] && ![MGFileOps exists:P(@"t/bad")]);

    EQUAL(@([MGTools split:P(@"t/blob") into:P(@"t") partSize:1 << 20 error:nil]), @4);
    EQUAL(@([MGTools join:P(@"t/blob.001") to:P(@"t/joined") error:nil]), @4);
    EQUAL([NSData dataWithContentsOfFile:P(@"t/joined")], blob);
    CHECK(![MGTools join:P(@"t/abc.txt") to:P(@"t/nothing") error:nil] && ![MGFileOps exists:P(@"t/nothing")]);
    // A missing part is named, whichever part was selected, and no shorter file is left.
    NSError *gap = nil;
    unlink(P(@"t/blob.002").fileSystemRepresentation);
    for (NSString *part in @[@"t/blob.001", @"t/blob.003", @"t/blob.004"]) {
        gap = nil;
        CHECK(![MGTools join:P(part) to:P(@"t/gap") error:&gap] && ![MGFileOps exists:P(@"t/gap")]);
        CHECK([gap.localizedDescription containsString:@"blob.002"] && ![gap.localizedDescription containsString:@"blob.003"]);
    }
    unlink(P(@"t/blob.001").fileSystemRepresentation);
    CHECK(![MGTools join:P(@"t/blob.004") to:P(@"t/gap") error:&gap] && [gap.localizedDescription containsString:@"blob.001, blob.002"] && ![MGFileOps exists:P(@"t/gap")]);
    // Neighbours that are no parts of this file change nothing: another name, letters, four digits.
    for (NSString *name in @[@"żółw.001", @"żółw.002", @"żółw.0004", @"żółw.4ab", @"żółwie.009", @"x.żółw.007"]) Write([@"t/" stringByAppendingString:name], name);
    EQUAL(@([MGTools join:P(@"t/żółw.002") to:P(@"t/turtle") error:nil]), @2);
    EQUAL([NSString stringWithContentsOfFile:P(@"t/turtle") encoding:NSUTF8StringEncoding error:nil], @"żółw.001żółw.002");
    CHECK(![MGTools join:P(@"t/żółw.4ab") to:P(@"t/letters") error:nil] && ![MGFileOps exists:P(@"t/letters")]);

    EQUAL([MGTools stripDiacritics:@"Zażółć gęślą jaźń ŁÓDŹ"], @"Zazolc gesla jazn LODZ");
    MGItem *it = [MGItem itemWithName:@"Photo.JPG" directory:@"/x" folder:NO];
    it->size = 11 << 20; it->sizeKnown = YES;
    CHECK([MGTools item:it matches:@"*.jpg"] && ![MGTools item:it matches:@"*.png"] && [MGTools item:it matches:@">10MB"]);
    CHECK(![MGTools item:it matches:@"<10 MB"] && ![MGTools item:it matches:@">10XB"] && [MGTools item:it matches:@"photo.???"]);
    CHECK([[MGTools export:@[it] format:@"csv"] containsString:@"\"Photo.JPG\",\"JPG\",11534336"]);

    NSStringEncoding encoding;
    const char cp1250[] = "za\xBF\xF3\xB3\xE6";
    EQUAL([MGTools textFromData:[NSData dataWithBytes:cp1250 length:6] encoding:&encoding], @"zażółć");
    EQUAL(@(encoding), @(NSWindowsCP1250StringEncoding));

    Write(@"t/l.txt", @"1\n2\n3\n"); Write(@"t/r.txt", @"1\nX\n3\n");
    NSError *error = nil;
    MGDiff *diff = [MGDiff from:P(@"t/l.txt") to:P(@"t/r.txt") error:&error];
    EQUAL([[diff.lines valueForKey:@"text"] componentsJoinedByString:@","], @"1,2,X,3");
    EQUAL([[diff.lines valueForKey:@"kind"] componentsJoinedByString:@","], @"0,2,1,0");
    CHECK(diff.different == 1 && !diff.isCut && diff.lines[1].old == 2 && !diff.lines[1].new && diff.lines[2].new == 2 && diff.lines[3].old == 3 && [diff partnerOf:1] == 2 && [diff partnerOf:2] == 1);
    CHECK(![MGDiff from:P(@"t/l.txt") to:P(@"t/l.txt") error:&error] && !error);
    // Other encodings and ends of lines are no differences of the text, but the files are not identical either.
    Write(@"t/utf8.txt", @"zażółć\ngęślą\n");
    [[@"zażółć\r\ngęślą\r\n" dataUsingEncoding:NSWindowsCP1250StringEncoding] writeToFile:P(@"t/1250.txt") atomically:NO];
    CHECK(![MGDiff from:P(@"t/utf8.txt") to:P(@"t/1250.txt") error:&error] && error);
    [[@"zażółć\r\njaźń\r\n" dataUsingEncoding:NSUTF16StringEncoding] writeToFile:P(@"t/utf16.txt") atomically:NO];
    diff = [MGDiff from:P(@"t/utf8.txt") to:P(@"t/utf16.txt") error:nil];
    CHECK(diff.different == 1 && [diff.lines.firstObject.text isEqualToString:@"zażółć"] && [diff.lines.lastObject.text isEqualToString:@"jaźń"], @"%@", [diff.lines valueForKey:@"text"]);
    // A file without lines, one without the last end of line, and one that is no text.
    Write(@"t/none.txt", @""); Write(@"t/noend.txt", @"1\n2\n3\n4");
    EQUAL(@([MGDiff from:P(@"t/none.txt") to:P(@"t/l.txt") error:nil].different), @3);
    EQUAL(@([MGDiff from:P(@"t/l.txt") to:P(@"t/noend.txt") error:nil].different), @1);
    error = nil;
    CHECK(![MGDiff from:P(@"t/l.txt") to:P(@"t/blob") error:&error] && [error.localizedDescription containsString:@"blob"]);
    NSIndexSet *gone, *new;
    CHECK([MGDiff words:@"int width = 10;" to:@"int height = 10;" removed:&gone added:&new] && gone.count == 5 && gone.firstIndex == 4 && new.count == 6 && new.firstIndex == 4);
    CHECK(![MGDiff words:@"alpha beta" to:@"1 + 2 = 3" removed:&gone added:&new]);
    // Many lines take no time.
    NSMutableString *long1 = [NSMutableString string], *long2 = [NSMutableString string];
    for (int i = 0; i < 60000; i++) { [long1 appendFormat:@"line %d\n", i]; [long2 appendFormat:@"line %d%s\n", i, i % 1000 ? "" : " changed"]; }
    Write(@"t/long1.txt", long1); Write(@"t/long2.txt", long2);
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    EQUAL(@([MGDiff from:P(@"t/long1.txt") to:P(@"t/long2.txt") error:nil].different), @60);
    CHECK(CFAbsoluteTimeGetCurrent() - began < 2, @"%.1f s", CFAbsoluteTimeGetCurrent() - began);
}

/// The limit holds for everything together, and another one works at once. A busy computer sleeps far longer than asked, so every call is
/// compared with the time at which it had to end, and not all of them together with a clock.
static void TestSpeedLimit(void) {
    MGJob *job = [MGJob new];
    job.state = MGJobRunning;
    double (^take)(int, int64_t) = ^(int pieces, int64_t size) {
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        for (int i = 0; i < pieces; i++) [job pace:size];
        return CFAbsoluteTimeGetCurrent() - began;
    };
    CHECK(MGJob.speedLimit == 0 && take(1000, 1 << 20) < 0.05);
    [MGJob limitSpeed:5];
    __block CFAbsoluteTime until = 0;
    __block int early = 0, behind = 0, slept = 0;
    // 256 KB, which is 0.05 s. Says how late it ended. Being a little late is made good, a longer pause gives nothing to catch up on.
    double (^piece)(void) = ^{
        CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
        until = (until > began - 0.25 ? until : began) + 0.05;
        [job pace:1 << 18];
        CFAbsoluteTime ended = CFAbsoluteTimeGetCurrent();
        if (ended < until - 0.005) early++;
        if (until <= began) { behind++; slept += ended - began > 0.04; }
        return ended - until;
    };
    double late = 9;
    for (int i = 0; i < 16; i++) { double now = piece(); if (i >= 8) late = MIN(late, now); }
    CHECK(!early && late < 0.5, @"%d too early, %.3f s late", early, late);
    // Whoever is late because of other work does not wait on top of it.
    for (int i = 0; i < 16; i++) { usleep(60000); piece(); }
    CHECK(!early && slept * 2 <= behind, @"%d too early, %d of %d waited", early, slept, behind);
    usleep(400000);
    double seconds = take(8, 1 << 18);
    CHECK(seconds > 0.35, @"%.2f s", seconds);
    // Two at the same time share it.
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    dispatch_apply(2, DISPATCH_APPLY_AUTO, ^(size_t i) { take(8, 1 << 18); });
    seconds = CFAbsoluteTimeGetCurrent() - began;
    CHECK(seconds > 0.7, @"%.2f s", seconds);
    // Without a limit the one that waits goes on, instead of 10 or 50 seconds.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_global_queue(0, 0), ^{ [MGJob limitSpeed:0]; });
    CHECK((seconds = take(1, 50 << 20)) < 5, @"%.2f s", seconds);
    [MGJob limitSpeed:1];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 5), dispatch_get_global_queue(0, 0), ^{ [job cancel]; });
    CHECK((seconds = take(1, 50 << 20)) < 5, @"%.2f s", seconds);
    [MGJob limitSpeed:0];
    CHECK(MGJob.speedLimit == 0);
}


static void TestSearchAndDuplicates(void) {
    Write(@"s/a/Report.txt", @"The Quick Fox"); Write(@"s/a/b/report2.md", @"żółta łódź"); Write(@"s/c.log", @"nothing");
    NSArray *(^find)(NSString *, NSString *) = ^(NSString *name, NSString *text) {
        NSMutableArray<MGItem *> *all = [NSMutableArray array];
        [MGTools search:P(@"s") name:name text:text limit:100 cancelled:^BOOL { return NO; } found:^(NSArray *batch) { [all addObjectsFromArray:batch]; }];
        return [Names(all) sortedArrayUsingSelector:@selector(compare:)];
    };
    EQUAL(find(@"report", @""), (@[@"Report.txt", @"report2.md"]));
    EQUAL(find(@"*.LOG", @""), @[@"c.log"]);
    EQUAL(find(@"", @"quick fox"), @[@"Report.txt"]);
    EQUAL(find(@"", @"ŁÓDŹ"), @[@"report2.md"]);

    Write(@"d/1", @"same"); Write(@"d/2", @"same"); Write(@"d/3", @"diff"); Write(@"d/4", @"");
    NSArray *items = [MGDirectory list:P(@"d") showHidden:NO error:nil];
    NSArray<NSArray *> *groups = [MGTools duplicatesIn:[items arrayByAddingObjectsFromArray:items]];
    CHECK(groups.count == 1 && groups[0].count == 2);
}

static void TestCompare(void) {
    Write(@"p/l/same", @"1"); Write(@"p/r/same", @"1"); Write(@"p/l/only", @"1"); Write(@"p/l/Mod", @"12"); Write(@"p/r/mod", @"1");
    for (NSString *f in @[@"p/l/same", @"p/r/same", @"p/r/mod"]) SetDate(f, 1700000000);
    NSArray *l = [MGDirectory list:P(@"p/l") showHidden:NO error:nil], *r = [MGDirectory list:P(@"p/r") showHidden:NO error:nil];
    NSUInteger ul, ur, different;
    [MGDirectory compare:l with:r uniqueLeft:&ul uniqueRight:&ur different:&different];
    CHECK(ul == 1 && ur == 0 && different == 1);
    CHECK(Find(l, @"Mod")->compare == MGCompareNewer && Find(r, @"mod")->compare == MGCompareDifferent && Find(l, @"same")->compare == MGCompareNone);
    // Of the same date but another size: neither is newer.
    SetDate(@"p/l/Mod", 1700000001);
    l = [MGDirectory list:P(@"p/l") showHidden:NO error:nil];
    [MGDirectory compare:l with:r uniqueLeft:&ul uniqueRight:&ur different:&different];
    CHECK(different == 1 && Find(l, @"Mod")->compare == MGCompareDifferent && Find(r, @"mod")->compare == MGCompareDifferent);
}

static void TestArchive(void) {
    Write(@"z/in/zażółć [1].txt", @"text"); Write(@"z/in/-dash", @"dash"); Write(@"z/in/sub/deep.txt", @"deep"); Write(@"z/in/sub/.DS_Store", @"x");
    NSError *error = nil;
    NSArray *sources = @[P(@"z/in/zażółć [1].txt"), P(@"z/in/-dash"), P(@"z/in/sub")];
    CHECK([MGArchive pack:sources to:P(@"z/a.zip") error:&error], @"%@", error);
    NSMutableDictionary *sizes = [NSMutableDictionary dictionary];
    for (MGArchiveEntry *e in [MGArchive entriesOf:P(@"z/a.zip") error:nil]) sizes[e.name.precomposedStringWithCanonicalMapping] = @(e.size);
    EQUAL(sizes, (@{ @"zażółć [1].txt": @4, @"-dash": @4, @"sub/": @0, @"sub/deep.txt": @4 }));
    CHECK([MGArchive unpack:P(@"z/a.zip") entries:nil to:P(@"z/out") error:&error], @"%@", error);
    EQUAL(Read(@"z/out/zażółć [1].txt"), @"text");
    EQUAL(Read(@"z/out/sub/deep.txt"), @"deep");
    for (MGArchiveEntry *e in [MGArchive entriesOf:P(@"z/a.zip") error:nil])
        if ([e.name containsString:@"["]) CHECK([MGArchive unpack:P(@"z/a.zip") entries:@[e.name] to:P(@"z/one") error:&error], @"%@", error);
    EQUAL(@([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"z/one") error:nil].count), @1);
    CHECK(![MGArchive entriesOf:P(@"z/in/-dash") error:&error]);

    // From many folders: side by side, and with their folders once two have the same name.
    Write(@"zm/a/one.txt", @"1"); Write(@"zm/b/-two.txt", @"2"); Write(@"zm/b/c/one.TXT", @"3");
    CHECK([MGArchive pack:(@[P(@"zm/a/one.txt"), P(@"zm/b/-two.txt")]) to:P(@"zm/flat.zip") error:nil]);
    EQUAL([[[MGArchive entriesOf:P(@"zm/flat.zip") error:nil] valueForKey:@"name"] sortedArrayUsingSelector:@selector(compare:)], (@[@"-two.txt", @"one.txt"]));
    CHECK([MGArchive pack:(@[P(@"zm/a/one.txt"), P(@"zm/b/-two.txt"), P(@"zm/b/c"), P(@"zm/b/c/one.TXT")]) to:P(@"zm/inner.zip") error:nil]);
    EQUAL([[[MGArchive entriesOf:P(@"zm/inner.zip") error:nil] valueForKey:@"name"] sortedArrayUsingSelector:@selector(compare:)], (@[@"-two.txt", @"c/", @"c/one.TXT", @"one.txt"]));
    CHECK([MGArchive pack:(@[P(@"zm/a/one.txt"), P(@"zm/b/c/one.TXT")]) to:P(@"zm/paths.zip") error:nil]);
    CHECK([MGArchive unpack:P(@"zm/paths.zip") entries:nil to:P(@"zm/out") error:nil]);
    EQUAL(Read(@"zm/out/a/one.txt"), @"1");
    EQUAL(Read(@"zm/out/b/c/one.TXT"), @"3");
    CHECK(![MGArchive pack:(@[P(@"zm/missing")]) to:P(@"zm/none.zip") error:nil] && ![MGFileOps exists:P(@"zm/none.zip")]);
    // An archive that tries to climb out of the folder.
    [MGProcess run:@"/usr/bin/python3" arguments:@[@"-c", @"import sys,zipfile; z=zipfile.ZipFile(sys.argv[1],'w'); z.writestr('../escaped.txt','x'); z.close()", P(@"z/evil.zip")] folder:nil input:nil];
    if ([MGFileOps exists:P(@"z/evil.zip")]) {
        [MGArchive unpack:P(@"z/evil.zip") entries:nil to:P(@"z/evil") error:nil];
        CHECK(![MGFileOps exists:P(@"z/escaped.txt")]);
    }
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
        NSString *zip = P([NSString stringWithFormat:@"old/%zu.zip", i]), *out = P([NSString stringWithFormat:@"old/%zu", i]), *one = [out stringByAppendingString:@"-one"];
        MakeFolder(@"old");
        MGProcess *made = [MGProcess run:@"/usr/bin/python3" arguments:@[@"-c", script, zip, cases[i].page, cases[i].name, @"in\\plain.txt"] folder:nil input:nil];
        CHECK(!made.status, @"%@", made.errorText);
        NSArray<NSString *> *names = [[MGArchive entriesOf:zip error:nil] valueForKey:@"name"];
        EQUAL(names, (@[cases[i].name, @"in/plain.txt", @"marked-ż.txt"]));
        CHECK([MGArchive unpack:zip entries:nil to:out error:nil]);
        for (NSString *name in names) CHECK([MGFileOps exists:[out stringByAppendingPathComponent:name]], @"%@", name);
        CHECK([MGArchive unpack:zip entries:@[cases[i].name] to:one error:nil] && [MGFileOps exists:[one stringByAppendingPathComponent:cases[i].name]], @"%@", cases[i].name);
    }
    MGLanguage.current = before;
}

/// A picture for the clipboard: turned, in full size, and without anything about the camera and the place.
static void TestPicture(void) {
    enum { Wide = 640, High = 480 };
    MakeFolder(@"pic");
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, Wide, High, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(c, 1, 0, 0, 1); CGContextFillRect(c, CGRectMake(0, 0, Wide / 2, High));
    CGContextSetRGBFillColor(c, 0, 0, 1, 1); CGContextFillRect(c, CGRectMake(Wide / 2, 0, Wide / 2, High));
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGImageDestinationRef out = CGImageDestinationCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:P(@"pic/a.jpg")], CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(out, image, (__bridge CFDictionaryRef)@{ (id)kCGImagePropertyOrientation: @6,
        (id)kCGImagePropertyGPSDictionary: @{ (id)kCGImagePropertyGPSLatitude: @50.1, (id)kCGImagePropertyGPSLatitudeRef: @"N" }, (id)kCGImagePropertyTIFFDictionary: @{ (id)kCGImagePropertyTIFFModel: @"Camera" } });
    CHECK(CGImageDestinationFinalize(out));
    CFRelease(out); CGImageRelease(image); CGContextRelease(c); CGColorSpaceRelease(space);
    NSData *png = MGPictureForCopying(P(@"pic/a.jpg"));
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)(png ?: NSData.data), NULL);
    NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    CFRelease(source);
    EQUAL(about[(id)kCGImagePropertyPixelWidth], @(High)); EQUAL(about[(id)kCGImagePropertyPixelHeight], @(Wide));
    CHECK(!about[(id)kCGImagePropertyGPSDictionary] && ![about[(id)kCGImagePropertyTIFFDictionary] objectForKey:(id)kCGImagePropertyTIFFModel] && [about[(id)kCGImagePropertyOrientation] ?: @1 isEqual:@1], @"%@", about);
    // What was on the left is on top once the picture is turned to the right.
    NSColor *top = [[NSBitmapImageRep imageRepWithData:png] colorAtX:High / 2 y:20];
    CHECK(top.redComponent > 0.8 && top.blueComponent < 0.2, @"%@", top);
    Write(@"pic/no.jpg", @"this is not a picture");
    CHECK(!MGPictureForCopying(P(@"pic/no.jpg")) && !MGPictureForCopying(P(@"pic/none.jpg")));
}

static void TestShell(void) {
    // A folder name that is a command must stay a name.
    MakeFolder(@"sh/$(touch pwned) 'q'");
    NSString *folder = P(@"sh/$(touch pwned) 'q'");
    NSString *script = [[MGProcess scriptForCommand:@"ls \"{dir}\" {dir}; pwd" folder:folder] stringByReplacingOccurrencesOfString:@"exec \"${SHELL:-/bin/zsh}\" -l\n" withString:@""];
    Write(@"sh/run", [script stringByReplacingOccurrencesOfString:@"clear\n" withString:@""]);
    MGProcess *p = [MGProcess run:@"/bin/zsh" arguments:@[P(@"sh/run")] folder:P(@"sh") input:nil];
    CHECK([[[NSString alloc] initWithData:p.output encoding:NSUTF8StringEncoding] hasSuffix:[folder.lastPathComponent stringByAppendingString:@"\n"]]);
    CHECK(![MGFileOps exists:P(@"sh/pwned")] && ![MGFileOps exists:[folder stringByAppendingPathComponent:@"pwned"]]);
    CHECK(![MGFileOps exists:P(@"sh/run")]);   // the script removes itself
}

/// Every file under `relative` with its content; what undo has to bring back exactly.
static NSDictionary *Snapshot(NSString *relative) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:P(relative)]) {
        NSString *path = [relative stringByAppendingPathComponent:f];
        all[f] = [MGFileOps isFolder:P(path)] ? @"/" : Read(path) ?: @"?";
    }
    return all;
}

static void TestRemote(void) {
    MGItem *it = [MGRemote itemFromLine:@"-rw-r--r--   1 user group  4096 Dec 12  2024 my  file.txt" folder:@"/pub"];
    EQUAL(it.path, @"/pub/my  file.txt");
    EQUAL(@(it->size), @4096);
    EQUAL([it.modifiedText substringToIndex:10], @"2024-12-12");
    CHECK([MGRemote itemFromLine:@"drwxr-xr-x 2 u g 0 Jan 1 10:00 dir" folder:@"/"]->isFolder);
    EQUAL([MGRemote itemFromLine:@"lrwxrwxrwx 1 u g 4 Jan 1 10:00 l -> target" folder:@"/"]->name, @"l");
    it = [MGRemote itemFromLine:@"12-24-24  10:30AM       <DIR>          Old Files" folder:@"/"];
    CHECK(it->isFolder && [it.modifiedText isEqualToString:@"2024-12-24 10:30"]);
    CHECK(![MGRemote itemFromLine:@"total 12" folder:@"/"] && ![MGRemote itemFromLine:@"-rw-r--r-- 1 u g 1 Jan 1 10:00 ../evil" folder:@"/"]);

    const char *port = getenv("MG_FTP_PORT");   // set by build.sh, which starts Tests/ftp_server.py
    if (!port) { fprintf(stderr, "skipped: no FTP server\n"); return; }
    MGSite *site = [MGSite new];
    site.host = @"127.0.0.1"; site.protocol = @"FTP"; site.port = atoi(port); site.user = @"user"; site.password = @"p\"a\\ss";
    NSError *error = nil;
    Write(@"f/up #1 ż.txt", @"payload");
    // The same way as the panels: paths of a space.
    __block MGServerSpace *space = [MGServerSpace of:[MGServer of:site]];
    MGJob *(^go)(NSArray *, NSString *, MGConflict, BOOL, BOOL (^)(MGJob *)) = ^(NSArray *paths, NSString *folder, MGConflict conflict, BOOL move, BOOL (^stop)(MGJob *)) {
        __block BOOL done = NO;
        MGJob *job = [MGTransfer transfer:paths to:folder move:move conflict:conflict completion:^(MGJob *j) { done = YES; }];
        while (!done) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]]; if (stop && stop(job)) [job cancel]; }
        return job;
    };
    MGJob *(^upload)(NSArray *, NSString *) = ^(NSArray *paths, NSString *folder) { return go(paths, [space outside:folder], MGConflictReplace, NO, nil); };
    MGJob *(^download)(NSArray *, NSString *) = ^(NSArray<NSString *> *paths, NSString *folder) {
        NSMutableArray *all = [NSMutableArray array];
        for (NSString *p in paths) [all addObject:[space outside:p]];
        return go(all, P(folder), MGConflictKeepBoth, NO, nil);
    };
    NSArray<MGItem *> *(^list)(NSString *) = ^(NSString *folder) { return [space list:[space outside:folder] flat:NO cancelled:nil error:nil]; };
    MGJob *job = upload(@[P(@"f/up #1 ż.txt")], @"/");
    CHECK(!job.errorCount, @"%@", job.detail);
    NSArray<MGItem *> *items = [space list:space.key flat:NO cancelled:nil error:&error];
    CHECK(Names(items).count == 1 && items[0]->size == 7 && space.server.isConnected, @"%@ %@", Names(items), error);
    CHECK([items[0].path hasPrefix:space.key] && [[space titleOf:space.key] isEqualToString:@"127.0.0.1"] && ![space above:space.key] && [[space above:[space outside:@"/x"]] isEqualToString:space.key]);
    EQUAL([space addressOf:[space outside:@"/a b;c"]], ([NSString stringWithFormat:@"ftp://user@127.0.0.1:%s/a%%20b%%3Bc", port]));
    EQUAL([MGServer withKey:space.key], space.server);
    MakeFolder(@"f/in");
    download(@[@"/up #1 ż.txt"], @"f/in");
    EQUAL(Read(@"f/in/up #1 ż.txt"), @"payload");
    CHECK(download(@[@"/missing", @"/up #1 ż.txt"], @"f/in").errorCount == 1);   // the other file still arrives, beside the first one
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
    EQUAL(@(job.doneFiles), @153);
    CHECK(!upload(@[P(@"f/tree")], @"/").errorCount);
    job = download(@[@"/tree"], @"f/in");
    CHECK(!job.errorCount, @"%@", job.detail);
    EQUAL(Snapshot(@"f/in/tree"), Snapshot(@"f/tree"));
    download(@[@"/logins"], @"f/in");
    CHECK(Read(@"f/in/logins").intValue < 70, @"%@ connections", Read(@"f/in/logins"));
    EQUAL(@([space measure:[space outside:@"/tree"] cancelled:nil]), @347);
    // The same folder again lands beside the first one.
    download(@[@"/tree/deep"], @"f/in");
    download(@[@"/tree/deep"], @"f/in");
    EQUAL(@([[NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"f/in") error:nil] filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"SELF BEGINSWITH 'deep'"]].count), @2);
    // Two files with one name, from different folders: both arrive. Servers tell "same" from "Same".
    Write(@"f/pair1/same.txt", @"1"); Write(@"f/pair2/Same.txt", @"22"); Write(@"f/three/same.txt", @"333"); Write(@"f/three/same (1).txt", @"4444");
    CHECK(!upload(@[P(@"f/pair1"), P(@"f/pair2")], @"/").errorCount);
    CHECK(!upload(@[P(@"f/pair1/same.txt"), P(@"f/pair2/Same.txt"), P(@"f/three/same.txt"), P(@"f/three/same (1).txt")], @"/pair1").errorCount);
    NSMutableArray *sizes = [NSMutableArray array];
    for (MGItem *i in list(@"/pair1")) if (!i->isParent) [sizes addObject:@(i->size)];
    EQUAL([sizes sortedArrayUsingSelector:@selector(compare:)], (@[@1, @2, @3, @4]));
    CHECK(!download(@[@"/pair1"], @"f/in").errorCount);   // on a disk that does not
    EQUAL(@([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"f/in/pair1") error:nil].count), @4);

    // Names, folders and deleting. Nothing takes the place of something that is there.
    CHECK([space makeFolder:[space outside:@"/made ż"] error:&error] && ![space makeFolder:[space outside:@"/made ż"] error:nil], @"%@", error);
    CHECK([space makeFile:[space outside:@"/made ż/new.txt"] error:&error] && ![space makeFile:[space outside:@"/made ż/new.txt"] error:nil], @"%@", error);
    CHECK([space rename:[space outside:@"/made ż/new.txt"] to:[space outside:@"/made ż/New.txt"] error:&error], @"%@", error);
    CHECK(![space rename:[space outside:@"/made ż/New.txt"] to:[space outside:@"/tree/-o.txt"] error:&error] && error.code == EEXIST);
    CHECK(![space rename:[space outside:@"/made ż/New.txt"] to:[space outside:@"/x\r\nDELE /tree/-o.txt"] error:nil] && Find(list(@"/tree"), @"-o.txt"));
    CHECK(!go(@[[space outside:@"/made ż"]], [space outside:@"/tree"], MGConflictSkip, YES, nil).errorCount && Find(list(@"/tree/made ż"), @"New.txt"));
    __block BOOL gone = NO;
    NSMutableArray *away = [NSMutableArray array];
    for (MGItem *i in list(@"/")) if ([i->name isEqualToString:@"tree"]) [away addObject:i];
    job = [MGCarry remove:away completion:^(MGJob *j) { gone = YES; }];
    while (!gone) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    CHECK(!job.errorCount && !Find(list(@"/"), @"tree") && Find(list(@"/"), @"pair1"), @"%@", job.detail);
    // What a link inside a folder leads to stays, whatever is done with the folder; also on a server that shows the link as a folder.
    for (NSString *how in @[@"LINK", @"HIDE"]) {
        BOOL hidden = [how isEqualToString:@"HIDE"];
        Write(@"f/linked/own.txt", @"own"); Write(@"f/linked/deep/own.txt", @"own"); Write(@"f/elsewhere/dear.txt", @"dear");
        CHECK(!upload(@[P(@"f/linked"), P(@"f/elsewhere")], @"/").errorCount);
        void (^link)(void) = ^{ CHECK(!([MGRemote command:@[[NSString stringWithFormat:@"SITE %@ /elsewhere /linked/deep/way", how]] on:site])); };
        BOOL (^safe)(void) = ^BOOL { return Find(list(@"/elsewhere"), @"dear.txt") != nil; };
        MGJob *(^away)(NSString *, NSString *) = ^(NSString *folder, NSString *name) {
            __block BOOL done = NO;
            MGJob *j = [MGCarry remove:@[Find(list(folder), name)] completion:^(MGJob *x) { done = YES; }];
            while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
            return j;
        };
        link();
        // F6 to this Mac, to another folder of the server, and into one that has the same names; then F8.
        MGJob *j = go(@[[space outside:@"/linked"]], P(@"f/in"), MGConflictReplace, YES, nil);
        CHECK(j.errorCount && safe() && [Read(@"f/in/linked/own.txt") isEqualToString:@"own"] && ![MGFileOps exists:P(@"f/in/linked/deep/way/dear.txt")], @"%@: %@", how, j.detail);
        [NSFileManager.defaultManager removeItemAtPath:P(@"f/in/linked") error:nil];
        CHECK(!upload(@[P(@"f/linked")], @"/pair1").errorCount);
        j = go(@[[space outside:@"/linked"]], [space outside:@"/pair1"], MGConflictReplace, YES, nil);
        CHECK(safe(), @"%@: %@", how, j.detail);
        if (Find(list(@"/"), @"linked")) { j = away(@"/", @"linked"); CHECK((j.errorCount > 0) == hidden && safe() && (Find(list(@"/"), @"linked") != nil) == hidden, @"%@: %@", how, j.detail); }
        if (hidden) CHECK([j.detail containsString:@"way "], @"%@", j.detail);
        // The link itself can be deleted, and then the rest.
        [MGRemote command:@[@"*DELE /linked/deep/way", @"*DELE /pair1/linked/deep/way"] on:site];
        for (NSString *folder in @[@"/", @"/pair1"]) if (Find(list(folder), @"linked")) CHECK(!away(folder, @"linked").errorCount && !Find(list(folder), @"linked") && safe());
        CHECK(!away(@"/", @"elsewhere").errorCount && !safe());
    }

    // A move deletes the source only after the copy is there. Files of this Mac go to the Trash.
    Write(@"f/gone/a.txt", @"moved"); Write(@"f/gone/in/b.txt", @"moved too");
    job = go(@[P(@"f/gone")], space.key, MGConflictSkip, YES, nil);
    CHECK(!job.errorCount && ![MGFileOps exists:P(@"f/gone")] && job.action.steps.count == 1, @"%@", job.detail);
    for (MGStep *s in job.action.steps) [NSFileManager.defaultManager removeItemAtPath:s->to error:nil];
    job = go(@[[space outside:@"/gone"]], P(@"f"), MGConflictSkip, YES, nil);
    CHECK(!job.errorCount && [Read(@"f/gone/in/b.txt") isEqualToString:@"moved too"] && !Find(list(@"/"), @"gone") && !job.action.steps.count, @"%@", job.detail);

    // Whatever happens on the way, the file that was there before stays, or the new one is there as a whole.
    MakeFolder(@"f/new");
    [[NSMutableData dataWithLength:20 << 20] writeToFile:P(@"f/new/a.bin") atomically:NO];
    Write(@"f/old/a.bin", @"old"); Write(@"f/small/a.bin", @"small"); Write(@"f/small/b.bin", @"b");
    NSString *(^there)(NSString *) = ^(NSString *folder) {
        NSError *problem;
        NSMutableArray *all = [NSMutableArray array];
        for (MGItem *i in [space list:[space outside:folder] flat:NO cancelled:nil error:&problem]) if (!i->isParent) [all addObject:[NSString stringWithFormat:@"%@ %lld", i->name, i->size]];
        CHECK(!problem, @"%@", problem);
        return [[all sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "];
    };
    NSData *(^command)(NSString *) = ^(NSString *quote) {
        return [MGProcess run:@"/usr/bin/curl" arguments:@[@"-sq", @"-u", @"user:p\"a\\ss", @"-Q", quote, [NSString stringWithFormat:@"ftp://127.0.0.1:%s/", port]] folder:nil input:nil].output;
    };
    const char *certificate = getenv("MG_FTP_CERT");
    MGServerSpace *plain = space;
    MGSite *secret = [MGSite new];
    secret.host = site.host; secret.protocol = @"FTPS"; secret.port = site.port; secret.user = site.user; secret.password = site.password;
    for (NSString *protocol in certificate ? @[@"FTP", @"FTPS"] : @[@"FTP"])
    for (NSString *kind in @[@"slow", @"broken", @"full", @"fixed", @"careful", @"strange", @"strict"]) {
        NSString *folder = [@"/" stringByAppendingString:kind];
        if ([protocol isEqualToString:@"FTPS"] && space == plain) {
            space = [MGServerSpace of:[MGServer of:secret]];
            NSError *stranger = nil;
            CHECK(![space list:space.key flat:NO cancelled:nil error:&stranger] && stranger.code == MGSftpCertificate, @"a certificate nobody knows");
            // The user is asked before anybody signs in. "No" is asked again the next time.
            __block int asked = 0;
            __block NSString *answer = nil;
            __block MGQuestion *last;
            int logins = [[NSString alloc] initWithData:[plain.server start:@"/logins" length:9 error:nil] encoding:NSUTF8StringEncoding].intValue;
            MGServer.ask = ^(MGServer *s, MGQuestion *q) { asked++; last = q; [q answer:answer]; };
            CHECK(![space list:space.key flat:NO cancelled:nil error:&stranger] && stranger.code == MGSftpCertificate && asked == 1);
            CHECK(last.kind == MGAsksCertificate && !last.changed && last.fingerprint.length == 95 && [last.host isEqualToString:site.host], @"%@", last.fingerprint);
            EQUAL(@([[NSString alloc] initWithData:[plain.server start:@"/logins" length:9 error:nil] encoding:NSUTF8StringEncoding].intValue), @(logins + 1));
            NSString *sum = [[NSString alloc] initWithData:[MGProcess run:@"/usr/bin/openssl" arguments:@[@"x509", @"-noout", @"-sha256", @"-fingerprint", @"-in", @(certificate)] folder:nil input:nil].output encoding:NSUTF8StringEncoding];
            CHECK([sum containsString:last.fingerprint], @"%@", sum);
            // Another one than before: said so, and nothing is sent to it.
            NSString *place = [NSString stringWithFormat:@"%@:%s", site.host, port];
            [NSUserDefaults.standardUserDefaults setObject:@{ place: @"sha256//AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=" } forKey:@"certificates"];
            CHECK(![space list:space.key flat:NO cancelled:nil error:&stranger] && asked == 2 && last.changed);
            CHECK(![space.server makeFolder:@"/never" error:&stranger] && stranger.code == MGSftpCertificate && asked == 3);
            // One that macOS knows itself needs no question.
            setenv("CURL_CA_BUNDLE", certificate, 1);
            CHECK([space list:space.key flat:NO cancelled:nil error:&stranger] && asked == 3 && ![NSUserDefaults.standardUserDefaults dictionaryForKey:@"certificates"].count, @"%@", stranger);
            unsetenv("CURL_CA_BUNDLE");
            [space.server disconnect];
            space.server.site.password = site.password;
            answer = @"yes";
            CHECK([space list:space.key flat:NO cancelled:nil error:&stranger] && asked == 4, @"%@", stranger);
            CHECK([space list:space.key flat:NO cancelled:nil error:&stranger] && asked == 4);
            MGServer.ask = nil;
        }
        for (NSString *name in @[@"a.bin", @"b.bin"]) command([NSString stringWithFormat:@"*DELE %@/%@", folder, name]);
        CHECK(!upload(@[P(@"f/old/a.bin")], folder).errorCount);
        EQUAL(there(folder), @"a.bin 3");
        BOOL large = [@[@"slow", @"broken", @"full"] containsObject:kind], replaced = [kind isEqualToString:@"careful"];
        if ([kind isEqualToString:@"slow"]) {
            job = go(@[P(@"f/new/a.bin")], [space outside:folder], MGConflictReplace, NO, ^BOOL(MGJob *j) { return ![there(folder) isEqualToString:@"a.bin 3"]; });
            EQUAL(@(job.state), @(MGJobCancelled));
            usleep(200000);
        } else {
            job = upload(large ? @[P(@"f/new/a.bin")] : (@[P(@"f/small/a.bin"), P(@"f/small/b.bin")]), folder);
            CHECK(job.errorCount == !replaced, @"%@: %@", kind, job.detail);
        }
        if (large) EQUAL(there(folder), @"a.bin 3");
        else EQUAL(there(folder), replaced ? @"a.bin 5, b.bin 1" : @"a.bin 3, b.bin 1");
    }
    // A new file that was not finished is gone, too.
    job = go(@[P(@"f/new")], [space outside:@"/slow"], MGConflictReplace, NO, ^BOOL(MGJob *j) { return Names([space list:[space outside:@"/slow/new"] flat:NO cancelled:nil error:nil]).count > 0; });
    EQUAL(there(@"/slow/new"), @"");
    // The connection breaks twice within a large file. Then it goes on where it was, or from the beginning when the server cannot.
    NSMutableData *much = [NSMutableData dataWithLength:14000000];
    arc4random_buf(much.mutableBytes, much.length);
    MakeFolder(@"f/much");
    [much writeToFile:P(@"f/much/a.bin") atomically:NO];
    NSData *(^bytes)(NSString *) = ^(NSString *path) { return [plain.server start:path length:20000000 error:nil]; };
    int64_t (^count)(void) = ^int64_t { return [[NSString alloc] initWithData:bytes(@"/count") encoding:NSUTF8StringEncoding].longLongValue; };
    for (NSString *folder in @[@"/breaks", @"/rough"]) {
        BOOL good = [folder isEqualToString:@"/breaks"];
        count();
        job = go(@[P(@"f/much/a.bin")], [space outside:folder], MGConflictReplace, NO, nil);
        CHECK(job.errorCount == 0 && job.state == MGJobDone, @"%@: %@", folder, job.detail);
        int64_t went = count();
        CHECK(went >= 14000000 && went < (good ? 15000000 : 40000000), @"%@: %lld", folder, went);
        NSString *to = [@"f/got" stringByAppendingString:folder];
        MakeFolder(to);
        count();
        job = go(@[[space outside:[folder stringByAppendingString:@"/a.bin"]]], P(to), MGConflictReplace, NO, nil);
        CHECK(!job.errorCount && job.state == MGJobDone, @"%@: %@", folder, job.detail);
        went = count();
        CHECK(went >= 14000000 && went < (good ? 15000000 : 40000000), @"%@: %lld", folder, went);
        CHECK([[NSData dataWithContentsOfFile:P([to stringByAppendingString:@"/a.bin"])] isEqual:much]);
        NSString *listed = [[NSString alloc] initWithData:[MGProcess run:@"/usr/bin/curl" arguments:@[@"-sq", @"-u", @"user:p\"a\\ss", [NSString stringWithFormat:@"ftp://127.0.0.1:%s%@/", port, folder]] folder:nil input:nil].output encoding:NSUTF8StringEncoding];
        CHECK(![listed containsString:@".mg-"], @"%@", listed);
    }
    // What only the owner may read stays that way, and what arrives is what was sent.
    for (MGServerSpace *one in certificate ? @[plain, space] : @[plain]) {
        space = one;
        Write(@"f/private.txt", @"old");
        CHECK(!upload(@[P(@"f/private.txt")], @"/").errorCount);
        command(@"SITE CHMOD 640 /private.txt");
        Write(@"f/private.txt", @"payload 2");
        CHECK(!upload(@[P(@"f/private.txt")], @"/").errorCount);
        NSString *listing = [[NSString alloc] initWithData:command(@"PWD") encoding:NSUTF8StringEncoding];
        CHECK([listing containsString:@"-rw-r----- 1 u g 9 Jan 1 2024 private.txt"] && ![listing containsString:@".mg-"], @"%@", listing);
        NSString *back = one == plain ? @"f/back" : @"f/back FTPS";
        MakeFolder(back);
        download(@[@"/private.txt"], back);
        EQUAL(Read([back stringByAppendingString:@"/private.txt"]), @"payload 2");
        command(@"DELE /private.txt");
    }
    // A server that cannot set rights takes the file all the same, a small one and one that is sent in parts.
    space = plain;
    for (NSString *content in @[@"first", @"second", [@"" stringByPaddingToLength:20 << 20 withString:@"abcdefg\n" startingAtIndex:0], @"last"]) {
        Write(@"f/rights.txt", content);
        job = upload(@[P(@"f/rights.txt")], @"/plain");
        CHECK(!job.errorCount, @"%@", job.detail);
        CHECK([space.server start:@"/plain/rights.txt" length:content.length error:&error].length == content.length, @"%@", error);
        CHECK([[space.server start:@"/plain/rights.txt" length:4 error:nil] isEqual:[[content substringToIndex:4] dataUsingEncoding:NSUTF8StringEncoding]]);
    }
    EQUAL(Names(list(@"/plain")), @[@"rights.txt"]);
    // From one server to another one, over this Mac.
    if (certificate) {
        CHECK(!go(@[[plain outside:@"/pair1"]], [space outside:@"/slow"], MGConflictSkip, NO, nil).errorCount);
        EQUAL(there(@"/slow/pair1"), @"Same.txt 2, same (1) (1).txt 4, same (1).txt 3, same.txt 1");
    }
    space = plain;
    unsetenv("CURL_CA_BUNDLE");
    // A server that refuses one file gets the others.
    Write(@"f/two/refused.txt", @"x"); Write(@"f/two/z.txt", @"x");
    job = upload(@[P(@"f/two")], @"/");
    CHECK(job.errorCount == 1 && [job.detail containsString:@"refused.txt"], @"%@", job.detail);
    EQUAL(Names(list(@"/two")), @[@"z.txt"]);
    CheckNoTemporaryFiles();
    // A wrong password is tried once, and then not again until the user says so.
    site.password = @"wrong";
    int before = [[NSString alloc] initWithData:[space.server start:@"/two/z.txt" length:9 error:&error] ?: NSData.data encoding:NSUTF8StringEncoding].intValue;
    CHECK(![space list:space.key flat:NO cancelled:nil error:&error] && error.code == MGSftpWrongLogin && !before);
    site.password = @"p\"a\\ss";
    CHECK(![space list:space.key flat:NO cancelled:nil error:&error] && upload((@[P(@"f/two"), P(@"f/tree")]), @"/").errorCount == 1);
    [space forget];
    CHECK([space list:space.key flat:NO cancelled:nil error:&error], @"%@", error);
}

/// The Keychain gives back what it was given, for exactly this server and user.
static void TestKeychain(void) {
    MGSite *site = [MGSite new], *other = [MGSite new];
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
            BOOL found = [[MGItem itemWithName:n directory:@"/" folder:NO] nameContains:[MGItem searchKey:text].bytes length:[MGItem searchKey:text].length];
            CHECK(found == [n localizedStandardContainsString:text], @"“%@” in “%@”: %d", text, n, found);
        }
    NSMutableArray<MGItem *> *many = [NSMutableArray array];
    for (int i = 0; i < 10000; i++) [many addObject:[MGItem itemWithName:@(i).stringValue directory:@"/" folder:NO]];
    NSData *key = [MGItem searchKey:@"99"];
    NSArray *expected = [many filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, id _) { return [it->name containsString:@"99"]; }]];
    EQUAL([MGDirectory filter:many by:^BOOL(MGItem *it) { return [it nameContains:key.bytes length:key.length]; }], expected);
    EQUAL(@([MGDirectory filter:@[] by:^BOOL(MGItem *it) { return YES; }].count), @0);
}

static void TestTree(void) {
    for (NSString *n in @[@"tree/a.txt", @"tree/sub/a.txt", @"tree/sub/deeper/b.txt", @"tree/.secret/c.txt", @"tree/My.app/inside.txt"]) Write(n, n);
    symlink("sub", P(@"tree/link").fileSystemRepresentation);
    BOOL (^never)(void) = ^BOOL { return NO; };
    NSArray *shown = [Names([MGDirectory listTree:P(@"tree") showHidden:NO cancelled:never error:nil]) sortedArrayUsingSelector:@selector(compare:)];
    EQUAL(shown, (@[@"My.app", @"a.txt", @"a.txt", @"b.txt", @"link"]));
    EQUAL(@(Names([MGDirectory listTree:P(@"tree") showHidden:YES cancelled:never error:nil]).count), @6);
    EQUAL(@(Names([MGDirectory listTree:P(@"tree") showHidden:NO cancelled:^BOOL { return YES; } error:nil]).count), @0);
    NSError *error;
    [MGDirectory listTree:P(@"nowhere") showHidden:NO cancelled:never error:&error];
    CHECK(error != nil);
}

/// The tests use the real Trash; they take out exactly what they put in.
static void EmptyTrashOf(MGAction *action) {
    for (MGStep *s in action.steps)
        for (NSString *path in @[s->from ?: @"", s->to ?: @""])
            if ([path containsString:@"/.Trash"]) { [NSFileManager.defaultManager removeItemAtPath:path error:nil]; CHECK(![MGFileOps exists:path], @"%@", path); }
}

/// Undo restores the exact state before, redo the exact state after, twice in a row.
static void CheckUndo(MGAction *action, NSDictionary *before) {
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

    CheckUndo(Transfer(all, @"undo/c", NO, MGConflictSkip).action, before);
    CheckUndo(Transfer(all, @"undo/c", YES, MGConflictSkip).action, before);
    CheckUndo(Transfer(all, @"undo/b", NO, MGConflictReplace).action, before);      // merges folders, replaces files
    CheckUndo(Transfer(all, @"undo/b", YES, MGConflictReplace).action, before);
    CheckUndo(Transfer(all, @"undo/b", NO, MGConflictKeepBoth).action, before);
    CheckUndo(Transfer(all, @"undo/b", YES, MGConflictSkip).action, before);        // some files stay behind

    MGAction *action = [MGAction title:@"delete"];
    EQUAL(([MGFileOps remove:@[P(@"undo/a/sub"), P(@"undo/b/one.txt")] permanently:NO action:action error:nil]), (@[]));
    CheckUndo(action, before);

    // Undo never replaces what appeared meanwhile, and can be tried again afterwards.
    action = Transfer(@[@"undo/a/two.txt"], @"undo/c", YES, MGConflictSkip).action;
    Write(@"undo/a/two.txt", @"written later");
    action = Perform(action, YES, NO);
    EQUAL(Read(@"undo/a/two.txt"), @"written later");
    EQUAL(Read(@"undo/c/two.txt"), @"two");
    unlink(P(@"undo/a/two.txt").fileSystemRepresentation);
    Perform(action, YES, YES);
    EQUAL(Snapshot(@"undo"), before);

    MGHistory *history = [MGHistory new];
    [history record:[MGAction title:@"nothing"]];
    CHECK(!history.undoable);
    [history record:action];
    CHECK(history.undoable == action && [history takeForUndo:YES] == action && !history.undoable);
    [history finished:action failed:[MGAction new] of:action undo:YES];
    CHECK(history.redoable == action);
    [history record:action];
    CHECK(!history.redoable);
}

static void TestFileCount(void) {
    for (int i = 0; i < 1200; i++) Write([NSString stringWithFormat:@"count/a/%d/%d.txt", i % 7, i], @"x");
    NSUInteger files = 0;
    CHECK([MGDirectory measure:P(@"count/a") files:&files cancelled:nil] == 1200 && files == 1200);
    MakeFolder(@"count/b/a/0");
    Write(@"count/b/a/0/0.txt", @"old");   // merges, so every file is on its own
    MGJob *job = Transfer(@[@"count/a"], @"count/b", NO, MGConflictSkip);
    CHECK(job.state == MGJobDone && job.doneFiles == 1200 && job.totalFiles == 1200, @"%lu / %lu", job.doneFiles, job.totalFiles);
    EQUAL(MGFormatCount(7), @"7");
    EQUAL(MGFormatCount(1204005), @"1\u202f204\u202f005");
}

static void TestUpdate(void) {
    NSString *language = MGLanguage.current;
    for (NSArray *l in @[@[@"pl", @"540,7 KB", @"1,5"], @[@"en", @"540.7 KB", @"1.5"], @[@"uk", @"540,7 KB", @"1,5"]]) {
        MGLanguage.current = l[0];
        EQUAL(MGFormatBytes(553677), l[1]);
        EQUAL(MGFormatSpace(1536LL << 20, 15LL << 30), l[2]);
        MGItem *sized = [MGItem itemWithName:@"a" directory:@"/" folder:NO];
        sized->size = 553677; sized->sizeKnown = YES;
        CHECK([[MGTools export:@[sized] format:@"md"] containsString:@"| 540.7 KB |"], "the list is the same in every language");
        CHECK([MGTools item:sized matches:@">0,5MB"] && [MGTools item:sized matches:@">0.5MB"] && ![MGTools item:sized matches:@">0,6MB"], "a size with a comma");
    }
    MGLanguage.current = @"en";
    MGItem *folder = [MGItem itemWithName:@"f" directory:@"/" folder:YES];
    EQUAL(folder.sizeText, @"");   // not counted yet
    folder->sizeKnown = YES;
    EQUAL(folder.sizeText, @"0 B");
    EQUAL(MGFormatSpace(1536LL << 20, 0), @"1.5 GB");
    EQUAL(MGFormatSpace(908LL << 30, 926LL << 30), @"908");
    EQUAL(MGFormatSpace(1000LL << 30, 0), @"1.0 TB");
    EQUAL(MGFormatSpace(512LL << 30, 4LL << 40), @"0.5");
    EQUAL(MGFormatSpace(12LL << 40, 0), @"12.0 TB");
    EQUAL(MGFormatSpace(0, 15LL << 30), @"0.0");
    EQUAL(MGFormatSpace(15LL << 30, 0), @"15.0 GB");
    MGLanguage.current = language;
    int64_t free = -1;
    CHECK([MGDirectory spaceAt:NSTemporaryDirectory() free:&free] > free && free > 0 && ![MGDirectory spaceAt:@"/no/such/place" free:&free] && !free);
    CHECK(MGCompareVersions(@"3.1", @"3.1.0") == NSOrderedSame && MGCompareVersions(@"3.2", @"3.10") == NSOrderedAscending && MGCompareVersions(@"4", @"3.9.9") == NSOrderedDescending);
    NSString *base = @"https://github.com/MarGib/MarGib-Files/releases/";
    NSDictionary *(^release)(NSString *, NSArray *, NSDictionary *) = ^(NSString *tag, NSArray *names, NSDictionary *more) {
        NSMutableArray *files = [NSMutableArray array];
        for (NSString *n in names) [files addObject:@{ @"name": n, @"browser_download_url": [NSString stringWithFormat:@"%@download/%@/%@", base, tag, n] }];
        NSMutableDictionary *d = [@{ @"tag_name": tag, @"draft": @NO, @"prerelease": @NO, @"html_url": [base stringByAppendingFormat:@"tag/%@", tag], @"assets": files } mutableCopy];
        [d addEntriesFromDictionary:more];
        return d;
    };
    NSArray *mac = @[@"MarGibFiles-macOS.dmg", @"MarGibFiles-macOS.dmg.sig", @"MarGibFiles.exe"], *windows = @[@"MarGibFiles.exe"];
    NSString *(^newest)(NSArray *, NSString *) = ^(NSArray *all, NSString *own) { return [MGRelease newestIn:[NSJSONSerialization dataWithJSONObject:all options:0 error:nil] after:own].version ?: @"-"; };
    NSArray *all = @[release(@"v3.5.0", windows, @{}), release(@"v3.4.0", mac, @{ @"draft": @YES }), release(@"v3.3.1", mac, @{ @"prerelease": @YES }), release(@"v3.3.0", @[@"MarGibFiles-macOS.dmg"], @{}),
                     release(@"v3.1.0", mac, @{}), release(@"v3.2.0", mac, @{}), release(@"nightly", mac, @{})];
    EQUAL(newest(all, @"3.1"), @"3.2");   // not the ones for Windows only, drafts, trials and those without a signature
    EQUAL(newest(all, @"3.2"), @"-");
    EQUAL(newest(all, @"4.0"), @"-");
    EQUAL(newest(@[], @"3.1"), @"-");
    EQUAL(newest(@[@1, @{}, @{ @"tag_name": @5 }, @{ @"tag_name": @"v9.0", @"assets": @"x" }, @{ @"tag_name": @"v9.0", @"assets": @[@3, @{ @"name": @"MarGibFiles-macOS.dmg", @"browser_download_url": @7 }] }], @"3.1"), @"-");
    CHECK(![MGRelease newestIn:nil after:@"3.1"] && ![MGRelease newestIn:[@"{\"message\":\"no\"}" dataUsingEncoding:NSUTF8StringEncoding] after:@"3.1"]);
    NSMutableDictionary *elsewhere = [release(@"v9.0.0", @[], @{}) mutableCopy];   // files from another place are not taken
    elsewhere[@"assets"] = @[@{ @"name": mac[0], @"browser_download_url": @"https://example.com/a.dmg" }, @{ @"name": mac[1], @"browser_download_url": @"https://example.com/a.sig" }];
    EQUAL(newest(@[elsewhere], @"3.1"), @"-");

    SecKeyRef private = SecKeyCreateRandomKey((__bridge CFDictionaryRef)@{ (id)kSecAttrKeyType: (id)kSecAttrKeyTypeECSECPrimeRandom, (id)kSecAttrKeySizeInBits: @256 }, NULL);
    SecKeyRef public = SecKeyCopyPublicKey(private);
    NSString *key = [(NSData *)CFBridgingRelease(SecKeyCopyExternalRepresentation(public, NULL)) base64EncodedStringWithOptions:0];
    NSData *file = [@"the new version" dataUsingEncoding:NSUTF8StringEncoding];
    NSData *signature = CFBridgingRelease(SecKeyCreateSignature(private, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, (__bridge CFDataRef)file, NULL));
    CHECK([MGUpdate file:file hasSignature:signature key:key]);
    CHECK(![MGUpdate file:[@"the new versiom" dataUsingEncoding:NSUTF8StringEncoding] hasSignature:signature key:key]);
    CHECK(![MGUpdate file:file hasSignature:[@"x" dataUsingEncoding:NSUTF8StringEncoding] key:key] && ![MGUpdate file:file hasSignature:nil key:key] && ![MGUpdate file:nil hasSignature:signature key:key] && ![MGUpdate file:file hasSignature:signature key:@"AAAA"]);
    CFRelease(private);
    CFRelease(public);

    Write(@"update/old.app/version", @"1");
    Write(@"update/new.app/version", @"2");
    CHECK([MGUpdate swap:P(@"update/old.app") with:P(@"update/new.app") error:nil]);
    EQUAL(Read(@"update/old.app/version"), @"2");
    EQUAL(Read(@"update/new.app/version"), @"1");
    NSError *error;
    CHECK(![MGUpdate swap:P(@"update/old.app") with:P(@"update/none.app") error:&error] && error && [Read(@"update/old.app/version") isEqualToString:@"2"]);
}

@interface MGLanguage ()
+ (void)start;
@end

/// Clean settings, every regional form, the next language on the list, English at the end, and the choice of the user.
/// Music as loud as records are today, and the same much quieter: the bars move in the middle of the window and do not stick to its top.
static void TestLevels(void) {
    enum { Rate = 44100, Step = Rate / 60, Seconds = 12 };
    float *music = calloc(Rate * Seconds, sizeof(float));
    double low = 0, lower = 0;
    srandom(7);
    for (int i = 0; i < Rate * Seconds; i++) {   // noise that falls towards the heights like music, a beat twice a second, some notes
        double noise = random() / (double)RAND_MAX * 2 - 1, beat = exp(-fmod(i / (double)Rate, 0.5) * 9), at = i / (double)Rate;
        low += 0.02 * (noise - low); lower += 0.15 * (noise - lower);
        double sum = 5 * low * (0.3 + beat) + lower * (0.2 + 0.8 * beat) + 0.1 * noise * beat + 0.8 * beat * sin(2 * M_PI * 60 * at);
        for (int n = 0; n < 4; n++) sum += 0.15 * (1 + sin(at * (n + 2))) * sin(2 * M_PI * 220 * pow(2, n * 0.8) * at);
        music[i] = MAX(-1, MIN(1, 1.4 * sum));
    }
    for (int quiet = 0; quiet < 2; quiet++) {
        MGLevels *levels = [MGLevels new];
        float window[MGLevelSamples];
        double sum = 0, least[MGLevelBars], most[MGLevelBars], swing = 0;
        int count = 0, top = 0;
        for (int b = 0; b < MGLevelBars; b++) { least[b] = 1; most[b] = 0; }
        for (int at = MGLevelSamples; at < Rate * Seconds; at += Step) {
            for (int i = 0; i < MGLevelSamples; i++) window[i] = music[at - MGLevelSamples + i] * (quiet ? 0.05 : 1);
            [levels take:window rate:Rate after:1 / 60.0];
            if (at < Rate * 3) continue;
            for (int b = 0; b < MGLevelBars; b++) {
                double h = levels.bars[b];
                sum += h; count++; top += h > 0.97;
                least[b] = MIN(least[b], h); most[b] = MAX(most[b], h);
                if (h > levels.caps[b] + 1e-6) CHECK(NO);
            }
        }
        for (int b = 0; b < MGLevelBars; b++) swing += (most[b] - least[b]) / MGLevelBars;
        printf("sound bars, %s music: %.0f%% high, %.0f%% of movement, %.2f%% at the top\n", quiet ? "quiet" : "loud", 100 * sum / count, 100 * swing, 100.0 * top / count);
        CHECK(sum / count > 0.3 && sum / count < 0.75 && swing > 0.2 && top < count / 100);
        for (int i = 0; i < 150; i++) [levels take:NULL rate:0 after:1 / 60.0];
        for (int b = 0; b < MGLevelBars; b++) CHECK(levels.bars[b] < 0.01 && levels.caps[b] < 0.01);
    }
    free(music);
}

/// The examples in shared/syntax-tests.json, which the Windows and Linux versions must colour in the same way.
static void TestSyntax(void) {
    static NSString *const names[] = { @"", @"comment", @"keyword", @"string", @"number", @"type", @"function", @"error" };
    NSData *data = [NSData dataWithContentsOfFile:[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"syntax-tests.json"]];
    NSArray *tests = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    CHECK(tests.count >= 29 && MGSyntax.all.count >= 29);
    MGPieces pieces = {0};
    for (NSDictionary *test in tests) {
        MGSyntax *language = [MGSyntax withID:test[@"language"]];
        uint32_t state = 0;
        for (NSArray<NSString *> *line in test[@"lines"]) {
            NSUInteger n = line[0].length;
            unichar *c = malloc(n * 2 + 2);   // exactly as long as the line, so that the checker sees every step too far
            [line[0] getCharacters:c range:NSMakeRange(0, n)];
            state = [language scan:c length:n state:state pieces:&pieces];
            free(c);
            NSMutableArray *got = [NSMutableArray arrayWithObject:line[0]];
            for (NSUInteger i = 0; i < pieces.count; i++) [got addObject:[NSString stringWithFormat:@"%u,%u,%@", pieces.list[i].start, pieces.list[i].length, names[pieces.list[i].role]]];
            if (![got isEqual:line]) printf("%s\n  want %s\n  got  %s\n", language.name.UTF8String, line.description.UTF8String, got.description.UTF8String);
            CHECK([got isEqual:line]);
        }
    }
    free(pieces.list);
    #define IS(name, line, id) CHECK([[MGSyntax forFile:name firstLine:line].identifier ?: @"" isEqualToString:id])
    IS(@"main.swift", nil, @"swift"); IS(@"Dockerfile", nil, @"dockerfile"); IS(@"Makefile", nil, @"makefile"); IS(@"A.JSON", nil, @"json");
    IS(@"tool", @"#!/usr/bin/env python3", @"python"); IS(@"tool", @"#!/bin/bash -e", @"bash"); IS(@"data", @"<?xml version=\"1.0\"?>", @"xml"); IS(@"notes.txt", @"Hello", @"");
}

static void TestText(void) {
    #define SAME(a, b) do { NSString *x = (a), *y = (b); if (![x ?: @"(nil)" isEqualToString:y]) printf("  got  %s\n  want %s\n", x.UTF8String, y.UTF8String); CHECK([x ?: @"(nil)" isEqualToString:y]); } while (0)
    NSString *path = [root stringByAppendingPathComponent:@"coded.txt"], *polish = @"Zażółć gęślą jaźń\nĄĆĘ źle\n";
    // Every encoding and every kind of line ends comes back byte for byte.
    for (MGCoding c = 0; c < MGCodingLatin1; c++) for (MGLineEnd e = 0; e < 3; e++) {
        MGTextFile *f = [MGTextFile new];
        f.coding = c; f.end = e;
        NSData *data = [f dataOf:polish unfit:NULL];
        [data writeToFile:path atomically:NO];
        MGTextFile *g = [MGTextFile read:path limit:1 << 20 error:nil];
        CHECK(g.coding == c && g.end == e && !g.mixed && !g.cut && [g.text isEqualToString:polish] && [[g dataOf:g.text unfit:NULL] isEqualToData:data] && [MGTextFile isText:path]);
    }
    [@"a\r\nb\nc\r\n" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
    MGTextFile *f = [MGTextFile read:path limit:100 error:nil];
    CHECK(f.mixed && f.end == MGLineEndCRLF && [f.text isEqualToString:@"a\nb\nc\n"]);
    f = [MGTextFile read:path limit:4 error:nil];
    CHECK(f.cut && [f.text isEqualToString:@"a\nb"]);
    [@"żółw żółw" writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
    f = [MGTextFile read:path limit:8 error:nil];   // through the middle of a letter
    CHECK(f.cut && f.coding == MGCodingUTF8 && [f.text isEqualToString:@"żółw "]);
    f = [MGTextFile new];
    f.coding = MGCoding1250;
    NSRange unfit;
    CHECK(![f dataOf:@"cena 5 € i 😀 oraz ź" unfit:&unfit] && unfit.location == 11 && unfit.length == 2);
    [[NSData dataWithBytes:"PK\3\4\0\0\0abc" length:10] writeToFile:path atomically:NO];
    NSError *error;
    CHECK(![MGTextFile isText:path] && ![MGTextFile read:path limit:100 error:&error] && error.localizedDescription.length);
    [NSData.data writeToFile:path atomically:NO];
    CHECK([MGTextFile isText:path] && [[MGTextFile read:path limit:100 error:nil].text isEqualToString:@""]);

    // Finding and replacing
    NSUInteger (^count)(NSString *, NSString *, MGFindOptions) = ^NSUInteger(NSString *what, NSString *text, MGFindOptions o) { return [MGText find:what in:text range:NSMakeRange(0, text.length) options:o cancelled:nil error:nil].count; };
    CHECK(count(@"cat", @"Cat catalog cat_1 CAT", 0) == 4 && count(@"cat", @"Cat catalog cat_1 CAT", MGFindCase) == 2 && count(@"cat", @"Cat catalog cat_1 CAT", MGFindWords) == 2);
    CHECK(count(@"ŻÓŁ", @"żółw ŻÓŁW", 0) == 2 && count(@"ŻÓŁ", @"żółw ŻÓŁW", MGFindCase) == 1 && count(@"aa", @"aaaaa", 0) == 2);
    CHECK(count(@"^\\w+$", @"one\ntwo words\nthree", MGFindPattern) == 2 && count(@"x*", @"abc", MGFindPattern) == 0);
    CHECK(![MGText find:@"(" in:@"(" range:NSMakeRange(0, 1) options:MGFindPattern cancelled:nil error:&error] && error);
    NSMutableString *long1 = [NSMutableString string];   // places across the parts in which a long text is searched
    while (long1.length < 300000) [long1 appendString:@"needle,"];
    NSUInteger all = long1.length / 7;
    CHECK(count(@"NEEDLE", long1, 0) == all && count(@"needle", long1, MGFindCase | MGFindWords) == all && count(@"needle,needle,", long1, 0) == all / 2);
    NSString *(^replace)(NSString *, NSString *, NSString *, MGFindOptions) = ^(NSString *what, NSString *with, NSString *text, MGFindOptions o) {
        NSRange whole = NSMakeRange(0, text.length);
        return [MGText replace:[MGText find:what in:text range:whole options:o cancelled:nil error:nil] of:what with:with in:text range:whole options:o];
    };
    SAME(replace(@"a", @"$1", @"banana", 0), @"b$1n$1n$1");
    SAME(replace(@"(\\w+)@(\\w+)", @"$2: $1\\n", @"ann@home bob@work", MGFindPattern), @"home: ann\n work: bob\n");
    SAME(replace(@"^", @"x", @"a", MGFindPattern), @"a");
    MGRanges *places = [MGText find:@"a" in:@"banana" range:NSMakeRange(2, 3) options:0 cancelled:nil error:nil];
    CHECK(places.count == 1 && places.list[0].location == 3 && [places indexAfter:3] == 0 && [places indexAfter:4] == 1);

    // Lines
    SAME([MGText sorted:@"b10\na\nb9\nĆ\nC\nd" descending:NO], @"a\nb9\nb10\nC\nĆ\nd");
    SAME([MGText sorted:@"1\n3\n2" descending:YES], @"3\n2\n1");
    SAME([MGText unique:@"b\na\nb\nB"], @"b\na\nB");
    SAME([MGText withoutEmpty:@"\na\n \t\nb\n"], @"a\nb");
    SAME([MGText trimmed:@"a \t\n  b\n "], @"a\n  b\n");
    SAME([MGText joined:@"  one\n   two\n\nthree "], @"  one two three");
    SAME([MGText spacesFromTabs:@"\ta\tb\nab\tc" width:4], @"    a   b\nab  c");
    SAME([MGText tabsFromSpaces:@"      a  b\n  \tc" width:4], @"\t  a  b\n\tc");
    SAME([MGText comment:@"  a\n\n    b" with:@"//" open:nil close:nil], @"  // a\n\n  //   b");
    SAME([MGText comment:@"  // a\n\n  //   b" with:@"//" open:nil close:nil], @"  a\n\n    b");
    SAME([MGText comment:@"// a\nb" with:@"//" open:nil close:nil], @"// // a\n// b");
    SAME([MGText comment:@"  <a/>" with:nil open:@"<!--" close:@"-->"], @"  <!-- <a/> -->");
    SAME([MGText comment:@"  <!-- <a/> -->" with:nil open:@"<!--" close:@"-->"], @"  <a/>");
    SAME([MGText indent:@"a\n\nb" by:@"  "], @"  a\n\n  b");
    SAME([MGText outdent:@"\ta\n   b\n  c\nd" width:4], @"a\nb\nc\nd");
    SAME([MGText indentOf:@"a {\n  b {\n    c\n  }\n}\n"], @"  ");
    SAME([MGText indentOf:@"a\n\tb\n\t\tc\n"], @"\t");
    SAME([MGText indentOf:@"plain"], @"    ");

    // JSON keeps numbers and the order of keys as they are written
    NSUInteger at = 0;
    NSString *json = @"{\"b\":1.50,\"a\":[1,2 , {}],\"e\":[], \"t\\\"\\u00e9\":{\"x\":null,\"y\":-1E+3}}";
    SAME([MGText json:json step:@"  " wrong:&at], @"{\n  \"b\": 1.50,\n  \"a\": [\n    1,\n    2,\n    {}\n  ],\n  \"e\": [],\n  \"t\\\"\\u00e9\": {\n    \"x\": null,\n    \"y\": -1E+3\n  }\n}");
    SAME([MGText json:[MGText json:json step:@"\t" wrong:&at] step:nil wrong:&at], @"{\"b\":1.50,\"a\":[1,2,{}],\"e\":[],\"t\\\"\\u00e9\":{\"x\":null,\"y\":-1E+3}}");
    const struct { const char *text; NSUInteger at; } wrong[] = { {"{\"a\":1,}", 7}, {"[1 2]", 3}, {"[1,2", 4}, {"{a:1}", 1}, {"[01]", 2}, {"[tru]", 1}, {"[\"a\nb\"]", 3}, {"[1]]", 3}, {"", 0}, {"{\"a\"}", 4}, {"[1.]", 3}, {"[1}", 2} };
    for (NSUInteger i = 0; i < sizeof wrong / sizeof *wrong; i++) {
        at = 99;
        NSString *got = [MGText json:@(wrong[i].text) step:@"  " wrong:&at];
        if (got || at != wrong[i].at) printf("  json %s: %s at %lu\n", wrong[i].text, got.UTF8String, at);
        CHECK(!got && at == wrong[i].at);
    }
    NSMutableString *deep = [NSMutableString string];
    for (int i = 0; i < 100000; i++) [deep appendString:@"["];
    CHECK(![MGText json:deep step:nil wrong:&at] && at == 100000);

    NSString *xml = @"<?xml version=\"1.0\" encoding=\"windows-1250\"?><!-- c --><a x='1>2'><b/><c>żółw <i>is</i> here</c><d>\n </d><e><f>1</f></e><![CDATA[<z>]]></a>";
    SAME([MGText xml:@"<a><b x='1>2'/><!-- c --><c>one <i>two</i> </c><d>\n </d><e><f>1</f></e></a>" step:@"  " wrong:&at],
         @"<a>\n  <b x='1>2'/>\n  <!-- c -->\n  <c>one <i>two</i> </c>\n  <d></d>\n  <e>\n    <f>1</f>\n  </e>\n</a>");
    CHECK([[MGText xml:xml step:@"  " wrong:&at] hasPrefix:@"<?xml version=\"1.0\" encoding=\"windows-1250\"?>\n<!-- c -->\n<a x='1>2'><b/>"]);
    SAME([MGText xml:@"<a>\n  <b> x </b>\n  <c/>\n</a>\n" step:nil wrong:&at], @"<a><b> x </b><c/></a>");
    CHECK(![MGText xml:@"<a>\n<b>\n</a>" step:@"  " wrong:&at] && at >= 8);

    NSUInteger characters, words, lines;
    [MGText count:@"Zażółć 😀 gęślą -\nđone 2" characters:&characters words:&words lines:&lines];
    CHECK(characters == 23 && words == 5 && lines == 2);
    [NSFileManager.defaultManager removeItemAtPath:path error:nil];
}

/// After any changes the index says the same as a new one.
static void TestLines(void) {
    static NSString *const bits[] = { @"\n", @"/*", @"*/", @"int x = 1;", @"\"s\"", @"\n\n", @"// c\n", @"@\"", @"\"", @"żó", @"}\n{" };
    NSMutableString *text = [@"int main() {\n  return 0; /* a\n b */ }\n" mutableCopy];
    MGLines *lines = [[MGLines alloc] initWithText:text];
    lines.syntax = [MGSyntax withID:@"csharp"];
    MGPieces a = {0}, b = {0};
    srandom(11);
    BOOL right = YES;
    for (int turn = 0; turn < 3000 && right; turn++) {
        NSUInteger at = (NSUInteger)random() % (text.length + 1), length = random() % 3 ? 0 : MIN((NSUInteger)random() % 40, text.length - at);
        NSString *new = random() % 4 ? bits[random() % 11] : @"";
        if (text.length > 3000) { length = text.length - at; }
        [text replaceCharactersInRange:NSMakeRange(at, length) withString:new];
        [lines changed:text at:at length:length to:new.length];
        if (random() % 3) { [lines pieces:&a ofLine:(NSUInteger)random() % lines.count in:text]; continue; }   // sometimes several changes come first
        MGLines *fresh = [[MGLines alloc] initWithText:text];
        fresh.syntax = lines.syntax;
        right = fresh.count == lines.count;
        for (NSUInteger i = 0; i < fresh.count && right; i++) {
            [lines pieces:&a ofLine:i in:text];
            [fresh pieces:&b ofLine:i in:text];
            right = NSEqualRanges([lines rangeOf:i], [fresh rangeOf:i]) && a.count == b.count && (!a.count || !memcmp(a.list, b.list, a.count * sizeof *a.list));
        }
        if (!right) printf("  differs after change %d\n", turn);
    }
    CHECK(right);
    free(a.list); free(b.list);
    lines = [[MGLines alloc] initWithText:@"one\ntwo\n\nfour"];
    CHECK(lines.count == 4 && [lines lineAt:3] == 0 && [lines lineAt:4] == 1 && [lines lineAt:13] == 3 && NSEqualRanges([lines rangeOf:2], NSMakeRange(8, 0)));
    CHECK(NSEqualRanges([lines wholeLines:NSMakeRange(1, 3)], NSMakeRange(0, 3)) && NSEqualRanges([lines wholeLines:NSMakeRange(1, 4)], NSMakeRange(0, 7)) && NSEqualRanges([lines wholeLines:NSMakeRange(13, 0)], NSMakeRange(9, 4)));
}

static void TestLanguage(void) {
    NSDictionary *expected = @{ @"pl-PL": @"pl", @"de-DE": @"de", @"de-AT": @"de", @"de-CH": @"de", @"fr-CA": @"fr", @"fr-BE": @"fr", @"it-CH": @"it", @"es-MX": @"es", @"es-419": @"es", @"nl-BE": @"nl",
        @"pt-PT": @"pt", @"pt-BR": @"pt", @"cs-CZ": @"cs", @"uk-UA": @"uk", @"en-GB": @"en", @"en-PL": @"en", @"ja-JP": @"ja", @"ko-KR": @"ko", @"zh-Hans-CN": @"zh-Hans", @"xx": @"en", @"": @"en",
        @"ja-JP de-AT en-US": @"ja", @"zh-Hant-TW ko-KR": @"ko", @"zh-Hant-TW": @"en", @"sv-SE de-AT": @"de", @"nb-NO pl-PL": @"pl", @"en-GB pl-PL": @"en", @"zh-Hans-CN ru-RU uk-UA": @"zh-Hans", @"ru-RU uk-UA": @"uk" };
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *domain = NSBundle.mainBundle.bundleIdentifier ?: NSProcessInfo.processInfo.processName;
    [d removePersistentDomainForName:domain];
    for (NSString *system in expected) {
        [d setObject:[system componentsSeparatedByString:@" "] forKey:@"AppleLanguages"];
        [MGLanguage start];
        EQUAL(MGLanguage.current, expected[system]);
        CHECK(![d objectForKey:@"language"]);
    }
    [d removePersistentDomainForName:domain];   // nothing chosen for the application: the list of the Mac
    [MGLanguage start];
    EQUAL(MGLanguage.current, [MGLanguage bestFor:NSLocale.preferredLanguages]);
    CHECK(![d persistentDomainForName:domain][@"AppleLanguages"]);   // following is not choosing
    MGLanguage.current = @"it";
    [MGLanguage start];
    EQUAL(MGLanguage.current, @"it");           // the choice stays
    [d setObject:@[@"nl-NL", @"pl-PL"] forKey:@"AppleLanguages"];
    [MGLanguage start];
    EQUAL(MGLanguage.current, @"nl");           // a later one in System Settings counts
    [d removePersistentDomainForName:domain];
    [d setObject:@"cs" forKey:@"language"];
    [MGLanguage start];
    EQUAL(MGLanguage.current, @"cs");           // a choice made in an older version
    CHECK(![d objectForKey:@"language"]);
    [MGLanguage start];
    EQUAL(MGLanguage.current, @"cs");
    [d removePersistentDomainForName:domain];
}

/// The order of the window for looking, names of companions, and what is read from a file.
#pragma mark Sharing

/// A picture with a place, a camera, a name and a way it is turned.
static NSData *Photo(CFStringRef type, int wide, int high, int turned, BOOL clear, BOOL place) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CGContextRef c = CGBitmapContextCreate(NULL, wide, high, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!clear) { CGContextSetRGBFillColor(c, 0.2, 0.5, 0.8, 1); CGContextFillRect(c, CGRectMake(0, 0, wide, high)); }
    CGContextSetRGBFillColor(c, 1, 0.1, 0.1, 1);
    CGContextFillRect(c, CGRectMake(0, high / 2, wide / 2, high - high / 2));   // red above on the left
    CGImageRef image = CGBitmapContextCreateImage(c);
    CGContextRelease(c);
    NSMutableDictionary *about = [@{ (id)kCGImagePropertyExifDictionary: @{ (id)kCGImagePropertyExifDateTimeOriginal: @"2026:07:14 12:30:00", (id)kCGImagePropertyExifOffsetTimeOriginal: @"+02:00", (id)kCGImagePropertyExifLensModel: @"SecretLens", (id)kCGImagePropertyExifBodySerialNumber: @"SECRET99" },
        (id)kCGImagePropertyTIFFDictionary: @{ (id)kCGImagePropertyTIFFMake: @"SecretMake", (id)kCGImagePropertyTIFFArtist: @"SecretName" }, (id)kCGImagePropertyOrientation: @(turned) } mutableCopy];
    if (place) about[(id)kCGImagePropertyGPSDictionary] = @{ (id)kCGImagePropertyGPSLatitude: @35.2718, (id)kCGImagePropertyGPSLatitudeRef: @"N", (id)kCGImagePropertyGPSLongitude: @23.5412, (id)kCGImagePropertyGPSLongitudeRef: @"E" };
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, type, 1, NULL);
    CGImageDestinationAddImage(to, image, (__bridge CFDictionaryRef)about);
    CGImageDestinationFinalize(to);
    CFRelease(to);
    CGImageRelease(image);
    return out;
}
static NSDictionary *AboutPhoto(NSData *d) {
    CGImageSourceRef s = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    NSDictionary *all = s ? (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(s, 0, NULL) : nil;
    if (s) CFRelease(s);
    return all;
}
/// Every point of the picture, turned as it is meant to be seen, in sRGB.
static NSData *PointsOf(NSData *d, int side) {
    CGImageSourceRef s = CGImageSourceCreateWithData((__bridge CFDataRef)d, NULL);
    CGImageRef image = s ? CGImageSourceCreateThumbnailAtIndex(s, 0, (__bridge CFDictionaryRef)@{ (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(side) }) : NULL;
    if (s) CFRelease(s);
    if (!image) return nil;
    size_t w = CGImageGetWidth(image), h = CGImageGetHeight(image);
    NSMutableData *all = [NSMutableData dataWithLength:w * h * 4];
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(all.mutableBytes, w, h, 8, w * 4, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    CGContextDrawImage(c, CGRectMake(0, 0, w, h), image);
    CGContextRelease(c);
    CGImageRelease(image);
    return all;
}
static BOOL Tells(NSData *d) {
    for (NSString *secret in @[@"Secret", @"SECRET", @"GPS", @"MyFilm"]) if ([d rangeOfData:[secret dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, d.length)].location != NSNotFound) return YES;
    NSDictionary *a = AboutPhoto(d);
    return a[(id)kCGImagePropertyGPSDictionary] || a[(id)kCGImagePropertyTIFFDictionary][(id)kCGImagePropertyTIFFMake] || a[(id)kCGImagePropertyExifDictionary][(id)kCGImagePropertyExifLensModel];
}
static MGShareWork *Shared(NSArray *paths, BOOL clean, BOOL small) {
    MGShareWork *w = [[MGShareWork alloc] initWithPaths:paths clean:clean small:small];
    __block BOOL done = NO;
    [w start:^(MGShareWork *one) { done = YES; }];
    for (int i = 0; i < 3000 && !done; i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    CHECK(done && w.isDone && w.fraction == 1, "not done");
    return w;
}

static void TestShare(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *place = [root stringByAppendingPathComponent:@"share"], *desk = [root stringByAppendingPathComponent:@"desk"];
    [fm createDirectoryAtPath:place withIntermediateDirectories:YES attributes:nil error:nil];
    MGShareDesk.path = desk;
    NSString *(^put)(NSString *, NSData *) = ^(NSString *name, NSData *d) { NSString *p = [place stringByAppendingPathComponent:name]; [d writeToFile:p atomically:YES]; return p; };
    NSString *jpeg = UTTypeJPEG.identifier, *png = UTTypePNG.identifier, *heic = UTTypeHEIC.identifier, *tiff = UTTypeTIFF.identifier;

    // The points stay the same to the last one, and only the day and the turn are left.
    for (int turned = 1; turned <= 8; turned++) {
        NSMutableData *d = [Photo((__bridge CFStringRef)jpeg, 640, 400, turned, NO, YES) mutableCopy];
        CHECK(Tells(d), "the sample tells nothing");
        [d appendData:[@"....MyFilm with its own place" dataUsingEncoding:NSUTF8StringEncoding]];   // as phones do
        NSData *clean = MGCleanPicture(d);
        NSDictionary *a = AboutPhoto(clean);
        CHECK(clean && !Tells(clean), "turned %d still tells", turned);
        CHECK([PointsOf(clean, 640) isEqual:PointsOf(d, 640)], "turned %d: other points", turned);
        EQUAL([a[(id)kCGImagePropertyExifDictionary][(id)kCGImagePropertyExifDateTimeOriginal] description], @"2026:07:14 12:30:00");
        EQUAL([a[(id)kCGImagePropertyExifDictionary][(id)kCGImagePropertyExifOffsetTimeOriginal] description], @"+02:00");
        CHECK([(a[(id)kCGImagePropertyOrientation] ?: @1) intValue] == turned, "%@", a[(id)kCGImagePropertyOrientation]);
        CHECK([a[(id)kCGImagePropertyProfileName] isEqual:AboutPhoto(d)[(id)kCGImagePropertyProfileName]], "%@", a[(id)kCGImagePropertyProfileName]);
        EQUAL(MGCleanPicture(clean), clean);
    }
    NSData *drawn = Photo((__bridge CFStringRef)png, 300, 200, 1, YES, YES), *cleanDrawn = MGCleanPicture(drawn);
    CHECK(cleanDrawn && !Tells(cleanDrawn) && [PointsOf(cleanDrawn, 300) isEqual:PointsOf(drawn, 300)], "PNG");
    CHECK(!MGCleanPicture(Photo((__bridge CFStringRef)heic, 300, 200, 1, NO, YES)) && !MGCleanPicture(NSData.data) && !MGCleanPicture([@"no picture at all, only words" dataUsingEncoding:NSUTF8StringEncoding]), "others");

    // Damaged ones: either nothing, or something that says nothing.
    srand(331);
    for (NSData *good in @[Photo((__bridge CFStringRef)jpeg, 40, 30, 6, NO, YES), Photo((__bridge CFStringRef)png, 40, 30, 1, NO, YES)]) for (int i = 0; i < 6000; i++) {
        NSMutableData *d = [good mutableCopy];
        for (int k = rand() % 6; k >= 0; k--) ((uint8_t *)d.mutableBytes)[rand() % MIN(d.length, i % 2 ? 700u : d.length)] = rand();
        if (i % 3 == 0) d.length = rand() % d.length;
        NSData *exact = [NSData dataWithBytes:d.bytes length:d.length], *clean = MGCleanPicture(exact);   // its own block, so that reading past the end is seen
        if (clean) CHECK([clean rangeOfData:[@"Secret" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, clean.length)].location == NSNotFound, "damaged %d", i);
    }

    // Copies
    NSString *large = put(@"Beach.jpg", Photo((__bridge CFStringRef)jpeg, 3000, 2000, 6, NO, YES)), *little = put(@"Little.jpg", Photo((__bridge CFStringRef)jpeg, 800, 600, 1, NO, YES)), *phone = put(@"IMG_1.heic", Photo((__bridge CFStringRef)heic, 2400, 1600, 1, NO, YES)),
        *logo = put(@"Logo.png", Photo((__bridge CFStringRef)png, 2600, 1300, 1, YES, YES)), *scan = put(@"Scan.tiff", Photo((__bridge CFStringRef)tiff, 500, 700, 3, NO, NO)), *words = put(@"Words.txt", [@"words" dataUsingEncoding:NSUTF8StringEncoding]), *bad = put(@"Bad.jpg", [NSData dataWithBytes:"\xFF\xD8\xFF broken" length:10]);
    CHECK(MGTellsPlace(large) && MGTellsPlace(phone) && !MGTellsPlace(scan) && !MGTellsPlace(words) && !MGTellsPlace(bad), "place");
    NSArray *paths = @[large, little, phone, logo, scan, words];
    NSArray *before = [paths valueForKey:@"self"];
    NSMutableArray *sums = [NSMutableArray array];
    for (NSString *p in before) [sums addObject:[NSData dataWithContentsOfFile:p]];
    MGShareWork *w = Shared(paths, YES, YES);
    EQUAL([w.files valueForKey:@"lastPathComponent"], (@[@"Beach.jpg", @"Little.jpg", @"IMG_1.jpg", @"Logo.png", @"Scan.jpg", @"Words.txt"]));
    CHECK(!w.failed.count && !w.error && w.size > 1000, "%@ %@", w.failed, w.error);
    int sides[] = { 2048, 800, 2048, 2048, 700 };
    for (int i = 0; i < 5; i++) {
        NSData *d = [NSData dataWithContentsOfFile:w.files[i]];
        NSDictionary *a = AboutPhoto(d);
        CHECK(!Tells(d), "%@ tells", w.files[i]);
        CHECK(MAX([a[(id)kCGImagePropertyPixelWidth] intValue], [a[(id)kCGImagePropertyPixelHeight] intValue]) == sides[i], "%@ %@", w.files[i], a);
        if (i != 1 && i != 3) CHECK([(a[(id)kCGImagePropertyOrientation] ?: @1) intValue] == 1, "%@", a);
        CHECK(![w.files[i] hasPrefix:place], "%@ is the original", w.files[i]);
    }
    const uint8_t *seen = [PointsOf([NSData dataWithContentsOfFile:w.files[0]], 2048) bytes];   // turned by 6: what was above on the left is above on the right
    NSData *beach = [NSData dataWithContentsOfFile:w.files[0]];
    int wide = [AboutPhoto(beach)[(id)kCGImagePropertyPixelWidth] intValue], high = [AboutPhoto(beach)[(id)kCGImagePropertyPixelHeight] intValue];
    CHECK(wide == 1365 && high == 2048, "%d %d", wide, high);
    NSData *points = PointsOf(beach, 2048);
    seen = points.bytes;
    CHECK(seen[(100 * wide + wide - 100) * 4] > 200 && seen[(100 * wide + 100) * 4] < 120, "not turned well: %d %d", seen[(100 * wide + wide - 100) * 4], seen[(100 * wide + 100) * 4]);
    struct stat st;
    CHECK(!stat([w.files[0] stringByDeletingLastPathComponent].fileSystemRepresentation, &st) && (st.st_mode & 0777) == 0700, "%o", st.st_mode);
    CHECK([fm contentsOfDirectoryAtPath:desk error:nil].count == 1, "one folder for one share");
    [w cancel];
    for (int i = 0; i < 300 && [fm fileExistsAtPath:desk]; i++) usleep(10000);
    CHECK(![fm fileExistsAtPath:desk], "an empty folder is left");

    w = Shared(paths, YES, NO);
    CHECK([[NSData dataWithContentsOfFile:w.files[0]] isEqual:MGCleanPicture(sums[0])], "the original size is not written again");
    CHECK([AboutPhoto([NSData dataWithContentsOfFile:w.files[2]])[(id)kCGImagePropertyPixelWidth] intValue] == 2400 && !Tells([NSData dataWithContentsOfFile:w.files[2]]), "HEIC in full size");
    [w cancel];
    w = Shared(paths, NO, YES);
    CHECK(MGTellsPlace(w.files[0]) && MGTellsPlace(w.files[1]) && MGTellsPlace(w.files[2]), "with the place when that is wanted");
    CHECK([(AboutPhoto([NSData dataWithContentsOfFile:w.files[0]])[(id)kCGImagePropertyOrientation] ?: @1) intValue] == 1, "turned twice");
    [w cancel];
    for (NSUInteger i = 0; i < paths.count; i++) CHECK([[NSData dataWithContentsOfFile:paths[i]] isEqual:sums[i]], "%@ was changed", paths[i]);

    // What cannot be cleaned is named and never goes as it is; names that are the same stand side by side.
    [fm createDirectoryAtPath:[place stringByAppendingPathComponent:@"b"] withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *twin = put(@"b/little.JPG", sums[1]);
    w = Shared(@[little, bad, twin, phone, put(@"IMG_1.jpg", sums[1])], YES, YES);
    EQUAL(w.failed, @[@"Bad.jpg"]);
    CHECK(w.files.count == 4 && [NSSet setWithArray:[w.files valueForKeyPath:@"lastPathComponent.lowercaseString"]].count == 4, "%@", w.files);
    for (NSString *f in w.files) CHECK(!Tells([NSData dataWithContentsOfFile:f]), "%@", f);
    [w cancel];

    // Given up in the middle
    MGShareWork *stopped = [[MGShareWork alloc] initWithPaths:@[large, phone, logo, large, phone, logo, large, phone] clean:YES small:YES];
    __block BOOL heard = NO;
    [stopped start:^(MGShareWork *one) { heard = YES; }];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
    [stopped cancel];
    for (int i = 0; i < 1000 && (i < 60 || [fm fileExistsAtPath:desk]); i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    CHECK(!heard && ![fm fileExistsAtPath:desk], "given up, but something is left");

    // A folder becomes an archive.
    MGShareWork *pack = [[MGShareWork alloc] initWithPaths:@[place] clean:YES small:YES];
    pack.packs = YES;
    heard = NO;
    [pack start:^(MGShareWork *one) { heard = YES; }];
    for (int i = 0; i < 1000 && !heard; i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    EQUAL([pack.files.firstObject lastPathComponent], @"share.zip");
    CHECK([MGArchive entriesOf:pack.files.firstObject error:nil].count > 5, "%@", pack.error);

    // After a day it is gone, and nothing else is.
    NSString *mine = [desk stringByAppendingPathComponent:@"notes"], *old = [pack.files.firstObject stringByDeletingLastPathComponent];
    [fm createDirectoryAtPath:mine withIntermediateDirectories:YES attributes:nil error:nil];
    [MGShareDesk sweep];
    CHECK([fm fileExistsAtPath:old] && [fm fileExistsAtPath:mine], "too soon");
    [fm setAttributes:@{ NSFileCreationDate: [NSDate dateWithTimeIntervalSinceNow:-25 * 3600] } ofItemAtPath:old error:nil];
    [fm setAttributes:@{ NSFileCreationDate: [NSDate dateWithTimeIntervalSinceNow:-25 * 3600] } ofItemAtPath:mine error:nil];
    [MGShareDesk sweep];
    CHECK(![fm fileExistsAtPath:old] && [fm fileExistsAtPath:mine], "after a day");
    [fm removeItemAtPath:mine error:nil];
    symlink(place.fileSystemRepresentation, [desk stringByAppendingPathComponent:NSUUID.UUID.UUIDString].fileSystemRepresentation);
    [MGShareDesk sweep];
    CHECK([fm fileExistsAtPath:large], "through a link");

    // Places
    CHECK(MGSharePlace.chosen.count == 6 && MGSharePlace.all.count == 16 && !MGSharePlace.last, "places");
    for (MGSharePlace *p in MGSharePlace.all) CHECK(p.name.length && (p.page ? [p.page.scheme isEqualToString:@"https"] : p.scheme.length), "%@", p.ident);
    for (NSString *no in @[@"http://a.example", @"file:///etc/passwd", @"javascript:alert(1)", @"https://", @"https://me:secret@a.example/", @"/bin/sh", @"", @"ssh://a.example"]) CHECK(![MGSharePlace add:@"No" address:no], "%@", no);
    CHECK(![MGSharePlace add:@"  " address:@"https://a.example/"], "without a name");
    MGSharePlace *own = [MGSharePlace add:@" My page " address:@"a.example/new"], *program = [MGSharePlace add:@"Mail" address:@"/System/Applications/Mail.app"];
    EQUAL(own.name, @"My page");
    EQUAL(own.page.absoluteString, @"https://a.example/new");
    EQUAL(program.program, @"/System/Applications/Mail.app");
    MGSharePlace.last = own;
    EQUAL(MGSharePlace.last.ident, own.ident);
    MGSharePlace.chosen = @[own, [MGSharePlace named:@"x"]];
    CHECK(!MGSharePlace.last && MGSharePlace.chosen.count == 2 && [MGSharePlace.chosen[0].ident isEqualToString:own.ident], "chosen");
    [MGSharePlace remove:own];
    [MGSharePlace remove:program];
    CHECK(MGSharePlace.chosen.count == 1 && MGSharePlace.all.count == 16, "removed");
    for (NSString *key in @[@"sharePlaces", @"shareOwn", @"shareLast"]) [NSUserDefaults.standardUserDefaults removeObjectForKey:key];
    MGShareDesk.path = nil;
}

static void TestLookList(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *place = [root stringByAppendingPathComponent:@"look"];
    [fm createDirectoryAtPath:place withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *(^at)(NSString *) = ^(NSString *n) { return [place stringByAppendingPathComponent:n]; };
    void (^put)(NSString *) = ^(NSString *n) { [n writeToFile:at(n) atomically:YES encoding:NSUTF8StringEncoding error:nil]; };
    NSArray<MGItem *> *(^items)(NSArray *) = ^(NSArray *names) {
        NSMutableArray *all = [NSMutableArray array];
        for (NSString *n in names) { MGItem *it = [MGItem itemWithName:n directory:place folder:NO]; [all addObject:it]; }
        return all;
    };
    NSString *(^order)(MGLookList *) = ^(MGLookList *l) { return [[l.files valueForKeyPath:@"path.lastPathComponent"] componentsJoinedByString:@" "]; };
    MGLookList *l = [MGLookList items:items(@[@"c.jpg", @"t.txt", @"a.PNG", @"f.mp4", @"b.heic"]) at:at(@"a.PNG")];
    EQUAL(order(l), @"c.jpg a.PNG b.heic");
    CHECK(l.index == 1 && l.kind == MGKindImage && ![MGLookList items:items(@[@"c.jpg"]) at:at(@"x.jpg")]);
    // A new one goes to the end, a lost one disappears; the current one waits until the way goes on.
    NSArray *now = items(@[@"0.jpg", @"b.heic"]);
    CHECK([l take:now all:now] && l.current.gone && ![l take:now all:now]);
    EQUAL(order(l), @"a.PNG b.heic 0.jpg");
    l.index = 1;
    EQUAL(order(l), @"b.heic 0.jpg");
    CHECK(l.index == 0 && !l.current.gone);
    // Hidden by a filter is not lost, and does not come in either.
    CHECK(![l take:@[] all:items(@[@"0.jpg", @"b.heic", @"new.jpg"])]);
    [l moved:at(@"b.heic") to:at(@"z.heic")];
    EQUAL(order(l), @"z.heic 0.jpg");
    CHECK([l indexOf:at(@"z.heic")] == 0 && [l indexOf:at(@"b.heic")] == NSNotFound);
    l.index = 1;
    CHECK([l remove:at(@"0.jpg")] && l.index == 0);
    [l insert:items(@[@"0.jpg"])[0] at:0];
    CHECK(l.index == 1 && [l.current.path hasSuffix:@"z.heic"]);
    CHECK([l remove:at(@"0.jpg")] && ![l remove:at(@"z.heic")]);
    NSArray *two = items(@[@"a.jpg", @"b.jpg"]), *three = items(@[@"a.jpg", @"b.jpg", @"c.jpg"]);
    l = [MGLookList items:two at:at(@"a.jpg")]; l.chosen = YES;
    CHECK(![l take:three all:three] && l.files.count == 2);

    // Companions.
    for (NSString *n in @[@"Film.mkv", @"Film.pl.srt", @"Film.srt", @"Film 2.srt", @"Filmy.srt", @"IMG_1.JPG", @"IMG_1.xmp", @"IMG_1.CR2", @"IMG_10.xmp"]) put(n);
    NSString *(^of)(NSString *) = ^(NSString *n) { return [[[MGCompanions of:at(n)] valueForKey:@"lastPathComponent"] componentsJoinedByString:@" "]; };
    EQUAL(of(@"Film.mkv"), @"Film.pl.srt Film.srt");
    CHECK([of(@"IMG_1.JPG") containsString:@"IMG_1.xmp"] && [of(@"IMG_1.JPG") containsString:@"IMG_1.CR2"] && ![of(@"IMG_1.JPG") containsString:@"IMG_10"]);
    NSError *error = nil;
    MGAction *action = [MGAction title:@"x"];
    CHECK([MGCompanions rename:at(@"Film.mkv") to:@"Lato.mkv" with:[MGCompanions of:at(@"Film.mkv")] action:action error:&error]);
    CHECK([fm fileExistsAtPath:at(@"Lato.mkv")] && [fm fileExistsAtPath:at(@"Lato.pl.srt")] && [fm fileExistsAtPath:at(@"Lato.srt")] && [fm fileExistsAtPath:at(@"Film 2.srt")]);
    CHECK(action.steps.count == 3);
    // One name is taken: nothing at all changes, and nothing is overwritten.
    put(@"Zima.srt");
    action = [MGAction title:@"y"];
    CHECK(![MGCompanions rename:at(@"Lato.mkv") to:@"Zima.mkv" with:[MGCompanions of:at(@"Lato.mkv")] action:action error:&error] && error.code == EEXIST);
    CHECK([fm fileExistsAtPath:at(@"Lato.mkv")] && [fm fileExistsAtPath:at(@"Lato.pl.srt")] && [fm fileExistsAtPath:at(@"Lato.srt")] && !action.steps.count);
    EQUAL([NSString stringWithContentsOfFile:at(@"Zima.srt") encoding:NSUTF8StringEncoding error:nil], @"Zima.srt");
    // Only the case.
    CHECK([MGCompanions rename:at(@"Lato.mkv") to:@"LATO.mkv" with:@[] action:action error:&error]);
    CHECK([[fm contentsOfDirectoryAtPath:place error:nil] containsObject:@"LATO.mkv"]);
    EQUAL([MGCompanions freeName:@"Zima.srt" in:place], @"Zima 2.srt");
    EQUAL([MGCompanions next:@"Kreta 01"], @"Kreta 02");
    EQUAL([MGCompanions next:@"Kreta 9"], @"Kreta 10");
    EQUAL([MGCompanions next:@"Kreta"], @"Kreta 2");
    EQUAL([MGCompanions clean:@"AC/DC: Live?"], @"AC-DC- Live-");
    EQUAL([MGMedia clock:3725], @"1:02:05");
    [fm removeItemAtPath:place error:nil];
}

#include "Git.inc"

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        char template[] = "/private/tmp/margib-files-tests.XXXXXX";
        root = @(mkdtemp(template));
        if (argc > 1 && !strcmp(argv[1], "git")) { TestGit(); goto end; }
        if (argc > 1 && !strcmp(argv[1], "archives")) { TestShare(); TestLookList(); TestArchive(); TestOldNames(); TestPicture(); printf("%d checks, %d failed\n", checks, failures); return failures; }
        if (getenv("MG_ONLY") && *getenv("MG_ONLY")) {   // only the server
            TestRemote();
            [NSFileManager.defaultManager removeItemAtPath:root error:nil];
            printf("%d checks, %d failed\n", checks, failures);
            return failures != 0;
        }
        TestListing();
        TestLargeListing();
        TestUndo();
        TestTree();
        TestSearchKeys(); TestSizes(); TestCopy(); TestInside();
        TestMove(); TestOtherVolume(); TestLinksAndItself(); TestWrite(); TestFileOps(); TestSubtitles(); TestTools(); TestSpeedLimit();
        TestSearchAndDuplicates(); TestCompare(); TestArchive(); TestOldNames(); TestPicture(); TestShell(); TestRemote(); TestKeychain();
        TestFileCount(); TestUpdate();
        CHECK([L(@"No such text|context") isEqualToString:@"No such text"] && [[MGLanguage nameOf:@"pl"] isEqualToString:@"Polski"]);
        CHECK([MGLanguage translation:@"%2$@: %1$lu" fits:@"%lu of %@"] && ![MGLanguage translation:@"%@: %lu" fits:@"%lu of %@"] && ![MGLanguage translation:@"%@" fits:@"x"]);
        {   // an application can be replaced in any folder that belongs to the user, and there is a clear answer elsewhere
            NSFileManager *fm = NSFileManager.defaultManager;
            NSString *place = [root stringByAppendingPathComponent:@"My folder"], *app = [place stringByAppendingPathComponent:@"Test.app"];
            [fm createDirectoryAtPath:app withIntermediateDirectories:YES attributes:nil error:nil];
            CHECK(![MGUpdate obstacleAt:app] && [MGUpdate.home isEqualToString:NSBundle.mainBundle.bundlePath]);
            [fm setAttributes:@{ NSFilePosixPermissions: @0555 } ofItemAtPath:place error:nil];
            NSString *closed = [MGUpdate obstacleAt:app].localizedDescription, *image = [MGUpdate obstacleAt:@"/System/Applications/Calculator.app"].localizedDescription;
            [fm setAttributes:@{ NSFilePosixPermissions: @0755 } ofItemAtPath:place error:nil];
            CHECK(closed.length && image.length && ![closed isEqualToString:image]);
        }
        TestLanguage(); TestLevels(); TestSyntax(); TestText(); TestLines(); TestLookList(); TestShare(); TestGit();
    end:
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        printf("%d checks, %d failed\n", checks, failures);
    }
    return failures != 0;
}
