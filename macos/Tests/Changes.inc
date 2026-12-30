// Changes inside a ZIP: what stays is not packed again, what is new can be read by other programs, and Undo brings back every byte.
#import "MGArchiveChange.h"
#import "MGHistory.h"
#import "MGZip.h"

static NSData *Whole(NSString *path) { return [NSData dataWithContentsOfFile:P(path)]; }
static MGArchiveSpace *Space(NSString *archive) { return [MGArchiveSpace at:Into(archive, @"")]; }

/// Two other programs have to be content with it: that of the system and that of Python.
static void Sound(NSString *archive, int line) {
    MGProcess *p = [MGProcess run:@"/usr/bin/unzip" arguments:@[@"-tqq", P(archive)] folder:nil input:nil];
    CHECK(!p.status || (p.status == 81 && [archive hasSuffix:@"/bz.zip"]), @"line %d: unzip %d %@ %@", line, p.status, [[NSString alloc] initWithData:p.output encoding:NSUTF8StringEncoding], p.errorText);
    p = [MGProcess run:@"/usr/bin/python3" arguments:@[@"-c", @"import sys,zipfile\nz=zipfile.ZipFile(sys.argv[1])\nassert len(z.namelist())==len(set(z.namelist())), z.namelist()\nassert z.testzip() is None", P(archive)] folder:nil input:nil];
    CHECK(!p.status, @"line %d: python %@", line, p.errorText);
}
#define SOUND(a) Sound(a, __LINE__)

static BOOL Change(NSString *archive, MGJob *job, NSError **error, void (^say)(MGArchiveChange *c)) {
    MGArchiveSpace *s = Space(archive);
    [s open:nil error:nil];
    MGArchiveChange *c = [MGArchiveChange of:s job:job ?: [MGJob new]];
    say(c);
    NSError *e;
    BOOL good = [c commit:&e];
    if (error) *error = e; else CHECK(good, @"%@", e);
    return good;
}
/// One file of an archive as text.
static NSString *Inner(NSString *archive, NSString *path) {
    MGArchive *a = [MGArchive open:P(archive) cancelled:nil error:nil];
    MGPacked *f = [a at:path];
    if (!f) return nil;
    NSMutableData *all = [NSMutableData data];
    __block NSError *e;
    [a read:@[f] cancelled:nil begun:^(MGPacked *x) {} more:^BOOL(MGPacked *x, const void *b, NSUInteger n) { [all appendBytes:b length:n]; return YES; } over:^(MGPacked *x, NSError *error) { e = error; }];
    return e ? nil : [[NSString alloc] initWithData:all encoding:NSUTF8StringEncoding];
}
static BOOL Again(MGAction *action, BOOL undo) {
    __block BOOL done = NO, good = NO;
    [MGTransfer perform:action undo:undo completion:^(MGJob *job, MGAction *d, MGAction *failed) { done = YES; good = !failed.steps.count && !job.errorCount; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return good;
}
static MGJob *Carry(NSArray<NSString *> *full, NSString *to, BOOL move, MGConflict conflict) {
    __block BOOL done = NO;
    MGJob *job = [MGTransfer transfer:full to:to move:move conflict:conflict completion:^(MGJob *j) { done = YES; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return job;
}

static void TestChange(void) {
    Write(@"zc/in/a.txt", @"aaa"); Write(@"zc/in/zażółć.txt", @"ź"); Write(@"zc/in/sub/deep/one.txt", @"one"); Write(@"zc/in/sub/two.txt", @"two");
    MakeFolder(@"zc/in/sub/empty");
    NSArray *all = @[P(@"zc/in/a.txt"), P(@"zc/in/zażółć.txt"), P(@"zc/in/sub")];
    CHECK(Pack(all, @"zc/a.zip", MGPackZip, nil, nil));
    NSData *first = Whole(@"zc/a.zip");
    MGArchiveSpace *s = Space(@"zc/a.zip");
    CHECK([s open:nil error:nil] && !s.closed && ![s refuses:MGNeedWrite] && ![s refuses:MGNeedDelete], @"%@", s.closed);

    // Everything in one go.
    Write(@"zc/new.txt", @"new"); Write(@"zc/two.txt", @"second");
    MGJob *job = [MGJob new];
    Change(@"zc/a.zip", job, NULL, ^(MGArchiveChange *c) {
        [c remove:@"a.txt"];
        [c name:@"sub/deep" as:@"sub/ünder"];
        [c copy:@"zażółć.txt" as:@"copy ź.txt"];
        [c copy:@"sub/empty" as:@"other"];
        [c folder:@"made/more"];
        [c add:P(@"zc/new.txt") as:@"new.txt" replacing:nil];
        [c add:P(@"zc/two.txt") as:@"sub/two.txt" replacing:@"sub/two.txt"];
    });
    SOUND(@"zc/a.zip");
    EQUAL(Packed(@"zc/a.zip"), ([@[@"copy ź.txt", @"made/", @"made/more/", @"new.txt", @"other/", @"sub/", @"sub/empty/", @"sub/two.txt", @"sub/ünder/", @"sub/ünder/one.txt", @"zażółć.txt"] sortedArrayUsingSelector:@selector(compare:)]));
    EQUAL(Inner(@"zc/a.zip", @"sub/two.txt"), @"second"); EQUAL(Inner(@"zc/a.zip", @"sub/ünder/one.txt"), @"one"); EQUAL(Inner(@"zc/a.zip", @"copy ź.txt"), @"ź");
    CHECK([s.archive at:@"new.txt"] && !s.closed, @"the list is there at once");
    CHECK(job.action.steps.count == 1 && job.action.steps[0]->kind == MGStepPacked);
    NSData *second = Whole(@"zc/a.zip");
    CHECK(Again(job.action, YES)); CHECK([Whole(@"zc/a.zip") isEqual:first], @"every byte");
    CHECK(Again(job.action, NO)); CHECK([Whole(@"zc/a.zip") isEqual:second]);
    CHECK(Again(job.action, YES)); CHECK([Whole(@"zc/a.zip") isEqual:first]);
    [s open:nil error:nil];
    CHECK([s.archive at:@"a.txt"] && !s.closed);

    // A folder that was only known from its files stays when the last of them goes.
    Python(@"import sys,zipfile\nz=zipfile.ZipFile(sys.argv[1],'w')\nz.writestr('top/in/x.txt','x')\nz.writestr('y.txt','y'*5000,zipfile.ZIP_DEFLATED)\nz.comment=b'a remark'\nz.close()", @"zc/b.zip");
    Change(@"zc/b.zip", nil, NULL, ^(MGArchiveChange *c) { [c remove:@"top/in/x.txt"]; });
    EQUAL(Packed(@"zc/b.zip"), (@[@"top/", @"top/in/", @"y.txt"]));
    SOUND(@"zc/b.zip");
    CHECK([Whole(@"zc/b.zip") rangeOfData:[@"a remark" dataUsingEncoding:NSUTF8StringEncoding] options:NSDataSearchBackwards | NSDataSearchAnchored range:NSMakeRange(0, Whole(@"zc/b.zip").length)].length, @"the remark stays");
    Change(@"zc/b.zip", nil, NULL, ^(MGArchiveChange *c) { [c remove:@"top"]; [c remove:@"y.txt"]; });
    CHECK(!Packed(@"zc/b.zip").count);
    Change(@"zc/b.zip", nil, NULL, ^(MGArchiveChange *c) { [c add:P(@"zc/new.txt") as:@"n" replacing:nil]; });
    EQUAL(Packed(@"zc/b.zip"), @[@"n"]);

    // What cannot be: nothing is written.
    NSData *before = Whole(@"zc/a.zip");
    NSArray<void (^)(MGArchiveChange *)> *wrong = @[
        ^(MGArchiveChange *c) { [c name:@"a.txt" as:@"sub"]; }, ^(MGArchiveChange *c) { [c name:@"a.txt" as:@"zażółć.txt"]; }, ^(MGArchiveChange *c) { [c folder:@"a.txt"]; },
        ^(MGArchiveChange *c) { [c folder:@"a.txt/x"]; }, ^(MGArchiveChange *c) { [c name:@"sub" as:@"sub/x"]; }, ^(MGArchiveChange *c) { [c remove:@"nothing"]; }, ^(MGArchiveChange *c) { [c remove:@""]; },
        ^(MGArchiveChange *c) { [c add:P(@"zc/new.txt") as:@"sub/two.txt" replacing:nil]; }, ^(MGArchiveChange *c) { [c copy:@"a.txt" as:@"b"]; [c folder:@"b"]; }, ^(MGArchiveChange *c) { [c folder:@"sub"]; }];
    NSUInteger at = 0;
    for (void (^w)(MGArchiveChange *) in wrong) {
        NSError *e;
        CHECK(!Change(@"zc/a.zip", nil, &e, w) && e, @"%lu", (unsigned long)at);
        CHECK([Whole(@"zc/a.zip") isEqual:before], @"%lu", (unsigned long)at++);
    }
    // Only the letters become others.
    Change(@"zc/a.zip", nil, NULL, ^(MGArchiveChange *c) { [c name:@"a.txt" as:@"A.txt"]; });
    CHECK([Packed(@"zc/a.zip") containsObject:@"A.txt"] && ![Packed(@"zc/a.zip") containsObject:@"a.txt"]);

    // A file that cannot be read: the old one stays, the rest goes on.
    Write(@"zc/shut.txt", @"shut"); chmod(P(@"zc/shut.txt").fileSystemRepresentation, 0);
    job = [MGJob new];
    Change(@"zc/a.zip", job, NULL, ^(MGArchiveChange *c) { [c add:P(@"zc/shut.txt") as:@"sub/two.txt" replacing:@"sub/two.txt"]; [c add:P(@"zc/new.txt") as:@"n.txt" replacing:nil]; });
    CHECK(job.errorCount == 1); EQUAL(Inner(@"zc/a.zip", @"sub/two.txt"), @"two"); EQUAL(Inner(@"zc/a.zip", @"n.txt"), @"new");
    SOUND(@"zc/a.zip");

    // Another program was faster than Undo.
    job = [MGJob new];
    Change(@"zc/a.zip", job, NULL, ^(MGArchiveChange *c) { [c remove:@"n.txt"]; });
    [Whole(@"zc/b.zip") writeToFile:P(@"zc/a.zip") atomically:YES];
    NSData *foreign = Whole(@"zc/a.zip");
    CHECK(!Again(job.action, YES)); CHECK([Whole(@"zc/a.zip") isEqual:foreign]);
    // Given up: nothing changes, and nothing is left behind.
    job = [MGJob new];
    [job cancel];
    NSError *e;
    CHECK(!Change(@"zc/a.zip", job, &e, ^(MGArchiveChange *c) { [c remove:@"n"]; }));
    CHECK([Whole(@"zc/a.zip") isEqual:foreign]);
    // Nobody shows it any more.
    __block NSUInteger heard = 0;
    MGArchiveChange.forgotten = ^(NSString *p) { heard++; };
    job = [MGJob new];
    Change(@"zc/a.zip", job, NULL, ^(MGArchiveChange *c) { [c name:@"n" as:@"m"]; });
    MGHistory *history = [MGHistory new];
    [history record:job.action];
    [MGArchiveChange forget:P(@"zc/a.zip")];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    CHECK(heard == 1); CHECK(!Again(job.action, YES));
    CHECK(history.undoable == job.action);
    [history forgetArchive:job.action.steps[0]->to];
    CHECK(!history.undoable);
    MGArchiveChange.forgotten = nil;
    CheckNoTemporaryFiles();
}

/// Archives of other programs.
static void TestForeign(void) {
    MakeFolder(@"zf");
    Python(@"import sys,zipfile,os,struct\nd=sys.argv[1]\n"
        "class S:\n  def __init__(s,f): s.f=f\n  def write(s,b): return s.f.write(b)\n  def flush(s): s.f.flush()\n"
        "def fill(z):\n  z.writestr('one.txt','1'*3000); z.writestr('d/two.txt','2'*3000); z.writestr('d/three.txt','')\n"
        "with open(d+'/stream.zip','wb') as f:\n  with zipfile.ZipFile(S(f),'w',zipfile.ZIP_DEFLATED) as z: fill(z)\n"
        "with zipfile.ZipFile(d+'/stored.zip','w') as z: fill(z)\n"
        "with zipfile.ZipFile(d+'/bz.zip','w',zipfile.ZIP_BZIP2) as z: fill(z)\n"
        "with zipfile.ZipFile(d+'/large.zip','w',zipfile.ZIP_DEFLATED) as z:\n  fill(z)\n  with z.open('large.txt','w',force_zip64=True) as f: f.write(b'x'*9000)\n"
        "with zipfile.ZipFile(d+'/many.zip','w') as z:\n  for i in range(70000): z.writestr('f%05d'%i,'')\n"
        "with zipfile.ZipFile(d+'/jar.zip','w') as z: fill(z); z.writestr('META-INF/CERT.RSA','x')\n"
        "with zipfile.ZipFile(d+'/doc.zip','w') as z: fill(z); z.writestr('_xmlsignatures/sig1.xml','x')\n"
        "b=open(d+'/stored.zip','rb').read()\n"
        "open(d+'/before.zip','wb').write(b'#!/bin/sh\\n'+b)\n"
        "at=b.index(b'PK\\1\\2'); m=struct.pack('<Q',24)+b'APK Sig Block 42'; e=b.rindex(b'PK\\5\\6')\n"
        "c=bytearray(b[:at]+m+b[at:]); struct.pack_into('<I',c,e+len(m)+16,at+len(m)); open(d+'/apk.zip','wb').write(c)\n"
        "with zipfile.ZipFile(d+'/twice.zip','w') as z:\n  import warnings; warnings.simplefilter('ignore'); fill(z); z.writestr('one.txt','again')\n", @"zf");
    Write(@"zf/in/one.txt", @"1"); Write(@"zf/in/d/two.txt", @"2");
    MGProcess *p = [MGProcess run:@"/usr/bin/ditto" arguments:@[@"-c", @"-k", @"--sequesterRsrc", P(@"zf/in"), P(@"zf/ditto.zip")] folder:nil input:nil];
    CHECK(!p.status);
    p = [MGProcess run:@"/usr/bin/zip" arguments:@[@"-rq", P(@"zf/zip.zip"), @"."] folder:P(@"zf/in") input:nil];
    CHECK(!p.status);
    Write(@"zf/new.txt", @"new");
    for (NSString *n in @[@"stream", @"stored", @"bz", @"large", @"ditto", @"zip", @"many"]) {
        NSString *z = [NSString stringWithFormat:@"zf/%@.zip", n];
        MGArchiveSpace *s = Space(z);
        BOOL many = [n isEqualToString:@"many"];
        CHECK([s open:nil error:nil] && !s.closed, @"%@: %@", n, s.closed);
        NSData *before = Whole(z);
        NSString *one = many ? @"f00001" : @"one.txt", *text = Inner(z, many ? one : @"d/two.txt");
        MGJob *job = [MGJob new];
        Change(z, job, NULL, ^(MGArchiveChange *c) { [c remove:one]; [c name:many ? @"f00002" : @"d" as:@"żółw"]; [c add:P(@"zf/new.txt") as:@"new.txt" replacing:nil]; });
        SOUND(z);
        if (!many) EQUAL(Inner(z, @"żółw/two.txt"), text);
        EQUAL(Inner(z, @"new.txt"), @"new");
        CHECK(!s.closed && ![s.archive at:one]);
        // And once more, now that it was written here.
        Change(z, nil, NULL, ^(MGArchiveChange *c) { [c name:@"żółw" as:@"d"]; [c copy:@"new.txt" as:@"new 2.txt"]; });
        SOUND(z);
        CHECK(Again(job.action, YES) == NO, @"%@: not the last one", n);
        [MGArchiveChange forget:P(z)];
        [before writeToFile:P(z) atomically:YES];
    }
    for (NSString *n in @[@"jar", @"doc", @"apk", @"before"]) {
        NSString *z = [NSString stringWithFormat:@"zf/%@.zip", n];
        MGArchiveSpace *s = Space(z);
        CHECK([s open:nil error:nil] && s.closed && [s refuses:MGNeedWrite] && ![s refuses:MGNeedCopy], @"%@", n);
        EQUAL(@([s.closed isEqualToString:L(@"This archive is digitally signed. A change would break the signature.")]), @(![n isEqualToString:@"before"]));
        NSData *before = Whole(z);
        NSError *e;
        CHECK(!Change(z, nil, &e, ^(MGArchiveChange *c) { [c remove:@"one.txt"]; }) && e); CHECK([Whole(z) isEqual:before]);
    }
    // The same name twice: both go, both get the new name of their folder.
    MGArchiveSpace *t = Space(@"zf/twice.zip");
    CHECK([t open:nil error:nil]);
    if (!t.closed) {
        Change(@"zf/twice.zip", nil, NULL, ^(MGArchiveChange *c) { [c name:@"d" as:@"e"]; });
        CHECK([[MGArchive open:P(@"zf/twice.zip") cancelled:nil error:nil] at:@"e/two.txt"] != nil);
    }
    // Everything else can only be read.
    CHECK(Pack(@[P(@"zf/new.txt")], @"zf/x.7z", MGPackSeven, nil, nil) && Pack(@[P(@"zf/new.txt")], @"zf/x.tar.gz", MGPackTarGz, nil, nil));
    for (NSString *z in @[@"zf/x.7z", @"zf/x.tar.gz"]) { MGArchiveSpace *s = Space(z); CHECK([s open:nil error:nil] && s.closed); }

    // With a password: what is new gets the same one.
    NSMutableArray<NSString *> *answers = [NSMutableArray arrayWithObject:@"żółw 1"];
    CHECK(Pack(@[P(@"zf/new.txt")], @"zf/locked.zip", MGPackZip, @"żółw 1", nil));
    MGArchive.asks = ^NSString *(NSString *n, BOOL wrong) { @synchronized (answers) { NSString *a = answers.firstObject; if (a) [answers removeObjectAtIndex:0]; return a; } };
    [MGArchive forgetPasswords];
    Change(@"zf/locked.zip", nil, NULL, ^(MGArchiveChange *c) { [c add:P(@"zf/in/one.txt") as:@"one.txt" replacing:nil]; [c name:@"new.txt" as:@"old.txt"]; });
    MGArchive *a = [MGArchive open:P(@"zf/locked.zip") cancelled:nil error:nil];
    CHECK([a at:@"one.txt"]->encrypted && [a at:@"old.txt"]->encrypted);
    EQUAL(Inner(@"zf/locked.zip", @"one.txt"), @"1"); EQUAL(Inner(@"zf/locked.zip", @"old.txt"), @"new");
    [MGArchive forgetPasswords];
    NSData *before = Whole(@"zf/locked.zip");
    Space(@"zf/locked.zip"); [Space(@"zf/locked.zip") forget]; [MGArchiveSpace sweep];
    NSError *e;
    CHECK(!Change(@"zf/locked.zip", nil, &e, ^(MGArchiveChange *c) { [c add:P(@"zf/new.txt") as:@"third" replacing:nil]; }), @"no password, no change");
    CHECK([Whole(@"zf/locked.zip") isEqual:before]);
    Change(@"zf/locked.zip", nil, NULL, ^(MGArchiveChange *c) { [c remove:@"old.txt"]; });   // needs none

    // 7z with a password hides the names.
    CHECK(Pack(@[P(@"zf/in/one.txt"), P(@"zf/in/d")], @"zf/locked.7z", MGPackSeven, @"tajne ź", nil));
    CHECK([Whole(@"zf/locked.7z") rangeOfData:[@"one.txt" dataUsingEncoding:NSUTF16LittleEndianStringEncoding] options:0 range:NSMakeRange(0, Whole(@"zf/locked.7z").length)].location == NSNotFound);
    CHECK(![MGArchive open:P(@"zf/locked.7z") cancelled:nil error:nil]);
    MGArchive.asks = ^NSString *(NSString *n, BOOL wrong) { return wrong ? nil : @"tajne ź"; };
    EQUAL(Inner(@"zf/locked.7z", @"d/two.txt"), @"2");
    EQUAL(Packed(@"zf/locked.7z"), (@[@"d/", @"d/two.txt", @"one.txt"]));
    MGArchive.asks = nil;
    [MGArchive forgetPasswords];
    CheckNoTemporaryFiles();
}

/// F5 and F6 into an archive, within it and out of it.
static void TestCarry(void) {
    Write(@"zv/src/a.txt", @"new a"); Write(@"zv/src/dir/b.txt", @"new b"); Write(@"zv/src/dir/c.txt", @"c"); Write(@"zv/src/dir/.DS_Store", @"x");
    Write(@"zv/old/a.txt", @"old a"); Write(@"zv/old/dir/b.txt", @"old b"); Write(@"zv/old/x/y.txt", @"y");
    NSString *(^path)(NSString *) = ^(NSString *n) { return P([@"zv/old/" stringByAppendingString:n]); };
    void (^fresh)(void) = ^{ unlink(P(@"zv/a.zip").fileSystemRepresentation); [MGArchiveChange forget:nil]; CHECK(Pack(@[path(@"a.txt"), path(@"dir"), path(@"x")], @"zv/a.zip", MGPackZip, nil, nil)); };
    NSArray *from = @[P(@"zv/src/a.txt"), P(@"zv/src/dir")];
    fresh();
    MGJob *job = Carry(from, Into(@"zv/a.zip", @""), NO, MGConflictReplace);
    CHECK(job.state == MGJobDone, @"%@", job.detail);
    EQUAL(Packed(@"zv/a.zip"), (@[@"a.txt", @"dir/", @"dir/b.txt", @"dir/c.txt", @"x/", @"x/y.txt"]));
    EQUAL(Inner(@"zv/a.zip", @"a.txt"), @"new a"); EQUAL(Inner(@"zv/a.zip", @"dir/b.txt"), @"new b");
    SOUND(@"zv/a.zip");
    CHECK(Again(job.action, YES)); EQUAL(Inner(@"zv/a.zip", @"a.txt"), @"old a");
    job = Carry(from, Into(@"zv/a.zip", @""), NO, MGConflictSkip);
    EQUAL(Inner(@"zv/a.zip", @"a.txt"), @"old a"); EQUAL(Inner(@"zv/a.zip", @"dir/c.txt"), @"c");
    job = Carry(from, Into(@"zv/a.zip", @"x"), NO, MGConflictKeepBoth);
    job = Carry(@[from[0]], Into(@"zv/a.zip", @"x"), NO, MGConflictKeepBoth);
    CHECK([Packed(@"zv/a.zip") containsObject:@"x/a.txt"] && [Packed(@"zv/a.zip") containsObject:@"x/a (1).txt"], @"%@", Packed(@"zv/a.zip"));
    SOUND(@"zv/a.zip");

    // Within it: a move is a new name, a copy is not packed again.
    fresh();
    job = Carry(@[Into(@"zv/a.zip", @"dir")], Into(@"zv/a.zip", @"x"), YES, MGConflictSkip);
    CHECK(job.state == MGJobDone, @"%@", job.detail);
    EQUAL(Packed(@"zv/a.zip"), (@[@"a.txt", @"x/", @"x/dir/", @"x/dir/b.txt", @"x/y.txt"]));
    job = Carry(@[Into(@"zv/a.zip", @"x/dir"), Into(@"zv/a.zip", @"a.txt")], Into(@"zv/a.zip", @""), NO, MGConflictKeepBoth);
    EQUAL(Packed(@"zv/a.zip"), (@[@"a (1).txt", @"a.txt", @"dir/", @"dir/b.txt", @"x/", @"x/dir/", @"x/dir/b.txt", @"x/y.txt"]));
    job = Carry(@[Into(@"zv/a.zip", @"x")], Into(@"zv/a.zip", @"x/dir"), YES, MGConflictSkip);
    CHECK(job.errorCount == 1);
    job = Carry(@[Into(@"zv/a.zip", @"x/dir")], Into(@"zv/a.zip", @""), YES, MGConflictReplace);   // two folders become one
    EQUAL(Packed(@"zv/a.zip"), (@[@"a (1).txt", @"a.txt", @"dir/", @"dir/b.txt", @"x/", @"x/y.txt"]));
    SOUND(@"zv/a.zip");
    CHECK(Again(job.action, YES)); CHECK([Packed(@"zv/a.zip") containsObject:@"x/dir/b.txt"]);

    // Into it: the originals go to the Trash, and come back.
    fresh();
    job = Carry(from, Into(@"zv/a.zip", @"x"), YES, MGConflictSkip);
    CHECK(job.state == MGJobDone && ![MGFileOps exists:from[0]] && ![MGFileOps exists:from[1]], @"%@", job.detail);
    CHECK(Again(job.action, YES));
    CHECK([MGFileOps exists:from[0]] && [MGFileOps exists:P(@"zv/src/dir/c.txt")] && ![Packed(@"zv/a.zip") containsObject:@"x/a.txt"]);
    // What is skipped stays.
    job = Carry(from, Into(@"zv/a.zip", @""), YES, MGConflictSkip);
    CHECK([MGFileOps exists:from[0]] && [MGFileOps exists:P(@"zv/src/dir/b.txt")] && ![MGFileOps exists:P(@"zv/src/dir/c.txt")]);
    CHECK(Again(job.action, YES)); CHECK([MGFileOps exists:P(@"zv/src/dir/c.txt")]);

    // Out of it.
    fresh();
    MakeFolder(@"zv/out");
    job = Carry(@[Into(@"zv/a.zip", @"dir"), Into(@"zv/a.zip", @"a.txt")], P(@"zv/out"), YES, MGConflictSkip);
    CHECK(job.state == MGJobDone, @"%@", job.detail);
    EQUAL(Packed(@"zv/a.zip"), (@[@"x/", @"x/y.txt"])); EQUAL(Read(@"zv/out/dir/b.txt"), @"old b");
    CHECK(Again(job.action, YES));
    EQUAL(Packed(@"zv/a.zip"), (@[@"a.txt", @"dir/", @"dir/b.txt", @"x/", @"x/y.txt"])); CHECK(![MGFileOps exists:P(@"zv/out/a.txt")]);
    Write(@"zv/out/a.txt", @"here");
    job = Carry(@[Into(@"zv/a.zip", @"x"), Into(@"zv/a.zip", @"a.txt")], P(@"zv/out"), YES, MGConflictSkip);
    EQUAL(Packed(@"zv/a.zip"), (@[@"a.txt", @"dir/", @"dir/b.txt"])); EQUAL(Read(@"zv/out/a.txt"), @"here");
    fresh();
    MakeFolder(@"zv/shut"); chmod(P(@"zv/shut").fileSystemRepresentation, 0500);
    job = Carry(@[Into(@"zv/a.zip", @"dir")], P(@"zv/shut"), YES, MGConflictSkip);
    CHECK(job.errorCount && [Packed(@"zv/a.zip") containsObject:@"dir/b.txt"]);
    chmod(P(@"zv/shut").fileSystemRepresentation, 0700);

    // An archive is never packed into itself, and one archive does not go into another without a folder between them.
    NSData *before = Whole(@"zv/a.zip");
    CHECK(Carry(@[P(@"zv/a.zip")], Into(@"zv/a.zip", @""), YES, MGConflictSkip).errorCount && [MGFileOps exists:P(@"zv/a.zip")]);
    CHECK(Pack(@[from[0]], @"zv/other.zip", MGPackZip, nil, nil));
    CHECK(Carry(@[Into(@"zv/other.zip", @"a.txt")], Into(@"zv/a.zip", @"x"), NO, MGConflictSkip).errorCount == 1);
    CHECK([Whole(@"zv/a.zip") isEqual:before]);

    // With an order: a pattern, a new name, a new folder.
    MGCopyOrder *order = [MGCopyOrder paths:from to:Into(@"zv/a.zip", @"new/deep") move:NO];
    order.only = [MGPattern of:@"b*" part:NO];
    __block BOOL done = NO;
    job = [MGTransfer carryOut:order completion:^(MGJob *j) { done = YES; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    CHECK(job.state == MGJobDone, @"%@", job.detail);
    CHECK([Packed(@"zv/a.zip") containsObject:@"new/deep/dir/b.txt"] && ![Packed(@"zv/a.zip") containsObject:@"new/deep/a.txt"], @"%@", Packed(@"zv/a.zip"));
    order = [MGCopyOrder paths:@[from[0]] to:Into(@"zv/a.zip", @"") move:NO];
    CHECK([order clashes:10 cancelled:nil error:nil].count == 1 && order.count == 1);
    order.conflict = MGConflictReplace;
    done = NO;
    job = [MGTransfer carryOut:order completion:^(MGJob *j) { done = YES; }];
    while (!done) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    EQUAL(Inner(@"zv/a.zip", @"a.txt"), @"new a");
    SOUND(@"zv/a.zip");
    [MGArchiveChange forget:nil];
    CheckNoTemporaryFiles();
}

/// Undo keeps at most ten versions, and the disk shares what is the same.
static void TestVersions(void) {
    NSMutableData *big = [NSMutableData dataWithLength:30 << 20];
    arc4random_buf(big.mutableBytes, big.length);
    MakeFolder(@"zn"); [big writeToFile:P(@"zn/big.bin") atomically:NO]; Write(@"zn/s.txt", @"s");
    CHECK(Pack(@[P(@"zn/big.bin"), P(@"zn/s.txt")], @"zn/a.zip", MGPackZip, nil, nil));
    NSMutableArray<MGJob *> *jobs = [NSMutableArray array];
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    for (int i = 0; i < 12; i++) { [jobs addObject:[MGJob new]]; Change(@"zn/a.zip", jobs[i], NULL, ^(MGArchiveChange *c) { [c folder:@(i).stringValue]; }); }
    printf("12 small changes of 30 MB: %.2f s\n", CFAbsoluteTimeGetCurrent() - start);
    NSUInteger undone = 0;
    for (MGJob *j in jobs.reverseObjectEnumerator) { if (!Again(j.action, YES)) break; undone++; }
    CHECK(undone == 10, @"%lu", (unsigned long)undone);
    CHECK([Packed(@"zn/a.zip") containsObject:@"1/"] && ![Packed(@"zn/a.zip") containsObject:@"2/"]);
    for (NSUInteger i = 2; i < 12; i++) CHECK(Again(jobs[i].action, NO), @"%lu", (unsigned long)i);
    SOUND(@"zn/a.zip");
    [MGArchiveChange forget:nil];
}

/// A text is looked for in all formats, also where one file can only be read after the others.
static void TestSearched(void) {
    Write(@"zs/one.txt", @"Zażółć gęślą jaźń"); Write(@"zs/d/two.md", @"ZAŻÓŁĆ"); Write(@"zs/d/three.txt", @"nothing");
    [[NSMutableData dataWithLength:3 << 20] writeToFile:P(@"zs/large.txt") atomically:NO];
    for (MGPackFormat f = 0; f < MGPackFormatCount; f++) {
        NSString *z = [@"zs/a." stringByAppendingString:[MGPack endingOf:f]];
        CHECK(Pack(@[P(@"zs/one.txt"), P(@"zs/d"), P(@"zs/large.txt")], z, f, nil, nil));
        NSArray<NSString *> *(^look)(NSString *, NSString *, NSString *) = ^(NSString *folder, NSString *name, NSString *text) {
            NSMutableArray<NSString *> *names = [NSMutableArray array];
            NSError *e;
            [Space(z) search:Into(z, folder) name:name text:text limit:100 cancelled:nil found:^(NSArray<MGItem *> *batch) { for (MGItem *it in batch) [names addObject:it->name]; } error:&e];
            CHECK(!e, @"%@", e);
            return [names sortedArrayUsingSelector:@selector(compare:)];
        };
        EQUAL(look(@"", @"", @"zażółć"), (@[@"one.txt", @"two.md"]));
        EQUAL(look(@"", @"*.txt", @"zażółć"), @[@"one.txt"]);
        EQUAL(look(@"d", @"", @"zażółć"), @[@"two.md"]);
        EQUAL(look(@"", @"t", @""), (@[@"large.txt", @"one.txt", @"three.txt", @"two.md"]));
        EQUAL(look(@"", @"", @"not there"), @[]);
    }
}

static void TestChanges(void) {
    MGArchiveSpace.shows = ^BOOL(NSString *key) { return YES; };
    TestChange(); TestForeign(); TestCarry(); TestVersions(); TestSearched();
    MGArchiveSpace.shows = nil;
}
