// Backups to clouds: comparing, copying, earlier versions, encryption, and what may never happen. Clouds are folders of the test.
// Part of CoreTests.m.
#import "MGBackupKeeper.h"
#import <objc/runtime.h>
#import "MGTools.h"

static NSString *At(NSString *path) { return [root stringByAppendingPathComponent:path]; }
static void Save(NSString *path, NSString *text) {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:nil];
    [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:nil];
}
static void SaveDated(NSString *path, NSString *text, time_t when) {
    Save(path, text);
    struct timespec t[2] = { { .tv_sec = when }, { .tv_sec = when } };
    utimensat(AT_FDCWD, path.fileSystemRepresentation, t, 0);
}
static NSString *Words(NSString *path) { return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil]; }
static NSDictionary *Cloud(NSString *name, NSString *service) {
    [NSFileManager.defaultManager createDirectoryAtPath:At(name) withIntermediateDirectories:YES attributes:nil error:nil];
    return @{ @"root": At(name), @"service": service, @"title": name };
}
static MGBackup *Fresh(NSString *home, NSArray<NSString *> *sources, NSArray *clouds) {
    MGBackup.home = At(home);
    MGBackup *b = [MGBackup named:@"Important" sources:sources roots:clouds computer:@"Test Mac"];
    [b save];
    return b;
}
static MGBackupLook *Seen(MGBackup *b) { return [MGBackupLook at:b deep:NO cancelled:nil]; }
/// "Docs/a.txt:nc" - a letter for each cloud.
static NSString *Signs(MGBackupLook *look) {
    NSMutableArray *all = [NSMutableArray array];
    for (MGBackupFile *f in look.files) {
        NSMutableString *s = [NSMutableString stringWithFormat:@"%@:", f->key];
        for (NSUInteger i = 0; i < look.backup.places.count; i++) [s appendFormat:@"%c", "=ncmlo?rg."[f->states[i]]];
        [all addObject:s];
    }
    return [all componentsJoinedByString:@" "];
}
static NSArray<MGBackupResult *> *Copy(MGBackup *b, MGBackupLook *look, BOOL all) {
    return [MGBackupRun copy:look.files of:b goes:^BOOL(MGBackupFile *f, NSUInteger i) { return f->path && (MGBackupGoes(f->states[i]) || (all && (f->states[i] == MGBackupOdd || f->states[i] == MGBackupOther))); } last:nil job:[MGJob new]];
}
static NSArray<MGBackupResult *> *CopyNow(MGBackup *b) { return Copy(b, Seen(b), NO); }
static NSString *Earlier(MGBackup *b, NSUInteger place, NSString *key) {
    for (NSString *v in [MGBackupRun versionsIn:b.places[place] of:b]) {
        NSString *path = [[[b.places[place].folder stringByAppendingPathComponent:b.earlier] stringByAppendingPathComponent:v] stringByAppendingPathComponent:key];
        if (Words(path)) return Words(path);
    }
    return nil;
}
static NSUInteger Strays(NSString *folder) {
    NSUInteger n = 0;
    for (NSString *p in [NSFileManager.defaultManager enumeratorAtPath:folder]) n += [p.lastPathComponent hasPrefix:@".mg-"] || [p hasSuffix:@".mgpart"];
    return n;
}

static void TestBackupPlaces(void) {
    // Where the files go, and what is refused.
    Save(At(@"bk/one/Docs/a.txt"), @"a");
    Save(At(@"bk/two/Docs/b.txt"), @"b");
    Save(At(@"bk/G/Mój dysk/x"), @"x");
    NSDictionary *google = @{ @"root": At(@"bk/G"), @"service": @"Google Drive", @"title": @"Google Drive" };
    MGBackup *b = Fresh(@"bk/home", @[At(@"bk/one/Docs"), At(@"bk/two/Docs")], @[google, Cloud(@"bk/O", @"OneDrive")]);
    EQUAL(b.labels, (@[@"Docs", @"Docs (two)"]));
    EQUAL(b.places[0].folder, At(@"bk/G/Mój dysk/Backups/Test Mac/Important"));
    EQUAL(b.places[1].folder, At(@"bk/O/Backups/Test Mac/Important"));
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:b.places[0].folder]);
    MGBackup.home = At(@"bk/home");   // read again
    MGBackup *again = MGBackup.all.firstObject;
    CHECK(MGBackup.all.count == 1 && again != b && [again.labels isEqual:b.labels] && [again.places[0].folder isEqualToString:b.places[0].folder] && again.when == MGBackupDaily && !again.isEncrypted);
    CHECK([again.skipped containsObject:@"node_modules"]);
    [again take:@[At(@"bk/two/Docs"), At(@"bk/one")] roots:@[google]];
    EQUAL(again.labels, (@[@"Docs (two)", @"one"]));
    CHECK(again.places.count == 1);
    CHECK([MGBackup refusalOf:At(@"bk/one") with:@[At(@"bk/one/Docs")] roots:@[]] && [MGBackup refusalOf:At(@"bk/one/Docs") with:@[At(@"bk/one")] roots:@[]]);
    CHECK([MGBackup refusalOf:At(@"bk") with:@[] roots:@[At(@"bk/G")]] && [MGBackup refusalOf:At(@"bk/G/Mój dysk") with:@[] roots:@[At(@"bk/G")]]);
    CHECK([MGBackup refusalOf:At(@"bk/nothing") with:@[] roots:@[]] && [MGBackup refusalOf:@"server:x/y" with:@[] roots:@[]] && ![MGBackup refusalOf:At(@"bk/two/Docs") with:@[At(@"bk/one/Docs")] roots:@[At(@"bk/G")]]);
    for (NSString *bad in @[@"a:b", @"x/con", @"x/CON.txt", @"a /b", @"q?", @"end.", @"~$doc.docx"]) CHECK([b.places[1] refuses:bad].length && ![b.places[0] refuses:bad]);
    for (NSString *good in @[@"console.txt", @"a b/c.d", @"Zażółć.txt", @".hidden"]) CHECK(![b.places[1] refuses:good]);
    [b forget];
    // Files that somebody has damaged make no backup, and never one without the encryption that it had.
    for (NSString *text in @[@"", @"{", @"[1,{}]", @"[{\"ident\":\"../../x\",\"name\":\"n\",\"sources\":[\"/a\"],\"labels\":[\"a\"],\"earlier\":\"e\"}]",
                             [NSString stringWithFormat:@"[{\"ident\":\"%@\",\"name\":\"n\",\"sources\":[\"/a\"],\"labels\":[\"a\"],\"earlier\":\"e\",\"salt\":\"\"}]", NSUUID.UUID.UUIDString]]) {
        Save(At(@"bk/bad/list.json"), text);
        MGBackup.home = At(@"bk/bad");
        CHECK(!MGBackup.all.count);
    }
}

static void TestBackupCopies(void) {
    NSString *docs = At(@"bc/Docs");
    Save([docs stringByAppendingPathComponent:@"a.txt"], @"one");
    Save([docs stringByAppendingPathComponent:@"in/żółć.txt"], @"two");
    Save([docs stringByAppendingPathComponent:@".env"], @"secret");
    Save([docs stringByAppendingPathComponent:@"node_modules/x.js"], @"x");
    Save([docs stringByAppendingPathComponent:@"q?.txt"], @"odd name");
    symlink("/etc/hosts", [docs stringByAppendingPathComponent:@"link"].fileSystemRepresentation);
    MGBackup *b = Fresh(@"bc/home", @[docs], @[Cloud(@"bc/A", @"Dropbox"), Cloud(@"bc/O", @"OneDrive")]);
    MGBackupLook *look = Seen(b);
    EQUAL(Signs(look), @"Docs/.env:nn Docs/a.txt:nn Docs/in/żółć.txt:nn Docs/q?.txt:nr");
    CHECK(look.links == 1 && look.left == 1 && look.count == 4 && look.files[0]->secret && !look.files[1]->secret && !look.alarm);
    CHECK([look goingTo:0].count == 3 && [look goingTo:1].count == 2);
    CHECK([MGBackupRun spaceFor:look.files of:b goes:^BOOL(MGBackupFile *f, NSUInteger i) { return YES; }] == 0);   // one disk
    b.secrets = MGBackupSecretsLeftOut;
    look = Seen(b);
    CHECK(look.count == 3 && look.left == 2);
    [b save];
    NSArray<MGBackupResult *> *r = Copy(b, look, NO);
    CHECK(r[0].copied == 3 && r[1].copied == 2 && !r[0].failed.count && !r[1].stopped);
    EQUAL(Words([b.places[0].folder stringByAppendingPathComponent:@"Docs/in/żółć.txt"]), @"two");
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");
    struct stat x, y;
    CHECK(!stat([docs stringByAppendingPathComponent:@"a.txt"].fileSystemRepresentation, &x) && !stat([b.places[1].folder stringByAppendingPathComponent:@"Docs/a.txt"].fileSystemRepresentation, &y) && x.st_mtimespec.tv_sec == y.st_mtimespec.tv_sec);

    // A new version: the old one is kept.
    SaveDated([docs stringByAppendingPathComponent:@"a.txt"], @"one more", 1700000000);
    EQUAL(Signs(Seen(b)), @"Docs/a.txt:cc Docs/q?.txt:=r");
    r = CopyNow(b);
    CHECK(r[0].copied == 1 && r[1].copied == 1);
    EQUAL(Words([b.places[0].folder stringByAppendingPathComponent:@"Docs/a.txt"]), @"one more");
    EQUAL(Earlier(b, 0, @"Docs/a.txt"), @"one");
    EQUAL(Earlier(b, 1, @"Docs/a.txt"), @"one");
    // Only another date: nothing is copied.
    SaveDated([docs stringByAppendingPathComponent:@"a.txt"], @"one more", 1700009000);
    EQUAL(Signs(Seen(b)), @"Docs/a.txt:cc Docs/q?.txt:=r");
    r = CopyNow(b);
    CHECK(r[0].copied == 1 && !r[0].sent.count && [MGBackupRun versionsIn:b.places[0] of:b].count == 1);
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");

    // The program of the cloud changes the date when it has sent a file.
    NSString *there = [b.places[0].folder stringByAppendingPathComponent:@"Docs/a.txt"];
    struct timespec t[2] = { { .tv_sec = 1600000000 }, { .tv_sec = 1600000000 } };
    utimensat(AT_FDCWD, there.fileSystemRepresentation, t, 0);
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");
    // Of a file that is only in the cloud nothing is read.
    t[0].tv_sec = t[1].tv_sec = 1650000000;
    utimensat(AT_FDCWD, there.fileSystemRepresentation, t, 0);
    MGBackupIsOnlyThere = ^BOOL(NSString *path) { return [path hasPrefix:At(@"bc/A")]; };
    EQUAL(Signs(Seen(b)), @"Docs/a.txt:o= Docs/q?.txt:=r");
    MGBackupIsOnlyThere = nil;
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");

    // Somebody has changed a file there: it stays, until the user decides.
    Save(there, @"by somebody else");
    EQUAL(Signs(Seen(b)), @"Docs/a.txt:o= Docs/q?.txt:=r");
    SaveDated([docs stringByAppendingPathComponent:@"a.txt"], @"mine", 1700010000);
    look = Seen(b);
    EQUAL(Signs(look), @"Docs/a.txt:oc Docs/q?.txt:=r");
    CopyNow(b);
    EQUAL(Words(there), @"by somebody else");
    [MGBackupRun leave:Seen(b).files of:b];
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");
    SaveDated([docs stringByAppendingPathComponent:@"a.txt"], @"mine again", 1700020000);
    look = Seen(b);
    EQUAL(Signs(look), @"Docs/a.txt:oc Docs/q?.txt:=r");
    // It changes once more after it was seen.
    Save(there, @"by somebody else, later");
    r = Copy(b, look, YES);
    CHECK(r[0].failed.count == 1 && r[1].copied == 1);
    EQUAL(Words(there), @"by somebody else, later");
    r = Copy(b, Seen(b), YES);
    EQUAL(Words(there), @"mine again");
    EQUAL(Earlier(b, 0, @"Docs/a.txt"), @"by somebody else, later");
    // A file that appears there meanwhile is not replaced either.
    Save([docs stringByAppendingPathComponent:@"new.txt"], @"new");
    look = Seen(b);
    Save([b.places[0].folder stringByAppendingPathComponent:@"Docs/new.txt"], @"from another computer");
    r = Copy(b, look, NO);
    CHECK(r[0].failed.count == 1 && r[1].copied == 1);
    EQUAL(Signs(Seen(b)), @"Docs/new.txt:?= Docs/q?.txt:=r");
    unlink([b.places[0].folder stringByAppendingPathComponent:@"Docs/new.txt"].fileSystemRepresentation);
    CopyNow(b);

    // Deleted here: it stays there. On request it goes to the earlier versions.
    unlink([docs stringByAppendingPathComponent:@"new.txt"].fileSystemRepresentation);
    look = Seen(b);
    EQUAL(Signs(look), @"Docs/new.txt:gg Docs/q?.txt:=r");
    CopyNow(b);
    EQUAL(Words([b.places[0].folder stringByAppendingPathComponent:@"Docs/new.txt"]), @"new");
    r = [MGBackupRun putAway:@[look.files[0]] of:b job:[MGJob new]];
    CHECK(r[0].copied == 1 && r[1].copied == 1 && !Words([b.places[0].folder stringByAppendingPathComponent:@"Docs/new.txt"]));
    EQUAL(Earlier(b, 1, @"Docs/new.txt"), @"new");
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");
    // Deleted there: it is copied again.
    unlink(there.fileSystemRepresentation);
    EQUAL(Signs(Seen(b)), @"Docs/a.txt:m= Docs/q?.txt:=r");
    CopyNow(b);
    EQUAL(Words(there), @"mine again");
    // Another letter case is the same file.
    rename([docs stringByAppendingPathComponent:@"a.txt"].fileSystemRepresentation, [docs stringByAppendingPathComponent:@"A.txt"].fileSystemRepresentation);
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");

    // The records are lost, as after a new system: what is the same is known at once.
    for (NSString *f in [NSFileManager.defaultManager contentsOfDirectoryAtPath:b.place error:nil]) unlink([b.place stringByAppendingPathComponent:f].fileSystemRepresentation);
    MGBackup.home = At(@"bc/home");
    b = MGBackup.all.firstObject;
    EQUAL(Signs(Seen(b)), @"Docs/q?.txt:=r");
    CHECK(!Strays(At(@"bc")));
    // A locked and a read-only file.
    Save([docs stringByAppendingPathComponent:@"locked"], @"locked");
    chflags([docs stringByAppendingPathComponent:@"locked"].fileSystemRepresentation, UF_IMMUTABLE);
    Save([docs stringByAppendingPathComponent:@"readonly"], @"readonly");
    chmod([docs stringByAppendingPathComponent:@"readonly"].fileSystemRepresentation, 0400);
    r = CopyNow(b);
    CHECK(r[0].copied == 2 && r[1].copied == 2 && !r[0].failed.count);
    chflags([docs stringByAppendingPathComponent:@"locked"].fileSystemRepresentation, 0);
    SaveDated([docs stringByAppendingPathComponent:@"locked"], @"other", 1700000000);
    r = CopyNow(b);
    CHECK(r[0].copied == 1);
    [b forget];
    CHECK(!MGBackup.all.count && Words([b.places[0].folder stringByAppendingPathComponent:@"Docs/locked"]));
}

/// A folder that is not there never means that its files were deleted.
/// Every password has a folder of its own, also when the program has forgotten the backup or never knew it.
static void TestBackupForeign(void) {
    NSString *docs = At(@"bx/Docs"), *root = At(@"bx/A"), *aside = At(@"bx/A aside");
    Save([docs stringByAppendingString:@"/a.txt"], @"a"); Save([docs stringByAppendingString:@"/b.txt"], @"b");
    NSArray *clouds = @[Cloud(@"bx/A", @"Dropbox")];
    MGBackup *(^new)(NSString *) = ^MGBackup *(NSString *word) {   // as the window makes it
        MGBackup *b = [MGBackup named:@"Important" sources:@[docs] roots:clouds computer:@"Test Mac"];
        BOOL good = [b encryptWith:word keep:NO error:nil];
        CHECK(good);
        [b save];
        return b;
    };
    MGBackup.home = At(@"bx/home");
    MGBackup *b = new(@"one");
    NSString *first = b.places[0].folder;
    CHECK(CopyNow(b)[0].copied == 2 && [first hasSuffix:@"/Important"]);
    [b forget];
    // Forgotten here, and the cloud is away: nobody can look what is there.
    rename(root.fileSystemRepresentation, aside.fileSystemRepresentation);
    b = new(@"two");
    rename(aside.fileSystemRepresentation, root.fileSystemRepresentation);
    CHECK([b.places[0].folder hasSuffix:@"/Important (2)"], "%@", b.places[0].folder);
    CHECK(CopyNow(b)[0].copied == 2);
    [b forget];
    b = new(nil);
    CHECK([b.places[0].folder hasSuffix:@"/Important (3)"], "%@", b.places[0].folder);
    CopyNow(b);
    [b forget];
    // Another Mac of the same name, or a lost list.
    MGBackup.home = At(@"bx/other");
    b = new(nil);
    CHECK([b.places[0].folder hasSuffix:@"/Important (4)"], "%@", b.places[0].folder);   // not among the encrypted ones
    [b forget];
    rename(root.fileSystemRepresentation, aside.fileSystemRepresentation);
    b = new(@"three");
    rename(aside.fileSystemRepresentation, root.fileSystemRepresentation);
    EQUAL(b.places[0].folder, first);   // nobody could know
    MGBackupLook *look = Seen(b);
    CHECK([look.foreign isEqualToIndexSet:[NSIndexSet indexSetWithIndex:0]] && look.files.count == 2);
    MGBackupResult *r = Copy(b, look, NO)[0];
    CHECK(!r.copied && [r.stopped containsString:@"another password"]);
    NSString *out = At(@"bx/out");
    BOOL opens = [MGTools decrypt:[first stringByAppendingString:@"/Docs/a.txt.mgenc"] to:out password:@"one" error:nil];
    CHECK(opens && [[NSFileManager.defaultManager contentsOfDirectoryAtPath:[first stringByAppendingString:@"/Docs"] error:nil] count] == 2);
    // As the text says: another password begins another folder.
    opens = [b encryptWith:@"four" keep:NO error:nil];
    CHECK(opens && ![b.places[0].folder isEqualToString:first] && CopyNow(b)[0].copied == 2 && !Seen(b).foreign.count && !Seen(b).files.count);
    [b forget];
}

/// A rule that begins with "/" means the whole path as the window shows it, and the others the name.
static void TestBackupRules(void) {
    NSString *docs = At(@"bl/Docs");
    for (NSString *n in @[@"a.txt", @"in/a.txt", @"in/[x]*.txt", @"in/xy.txt", @"b.log", @"in/c.log"]) Save([docs stringByAppendingFormat:@"/%@", n], n);
    MGBackup *b = Fresh(@"bl/home", @[docs], @[Cloud(@"bl/A", @"Dropbox")]);
    b.skipped = @[@"/Docs/a.txt", @"/Docs/in/\\[x\\]\\*.txt", @"*.log"];
    MGBackupLook *look = Seen(b);
    EQUAL(Signs(look), @"Docs/in/a.txt:n Docs/in/xy.txt:n");
    CHECK([look.skipped containsObject:@"Docs/a.txt"] && look.left == 4);
    // What was copied before the rule was made does not count as deleted.
    b.skipped = @[];
    CopyNow(b);
    CHECK(!Seen(b).files.count);
    b.skipped = @[@"/Docs/in"];
    CHECK(!Seen(b).files.count);
    [NSFileManager.defaultManager removeItemAtPath:[docs stringByAppendingString:@"/in"] error:nil];
    CHECK(!Seen(b).files.count);
    b.skipped = @[];
    CHECK(Seen(b).files.count == 4);
    [b forget];
}

static void TestBackupAbsence(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *docs = At(@"ba/Docs"), *pics = At(@"ba/Pics");
    for (int i = 0; i < 5; i++) { Save([docs stringByAppendingFormat:@"/%d.txt", i], @"d"); Save([pics stringByAppendingFormat:@"/%d.jpg", i], @"p"); }
    MGBackup *b = Fresh(@"ba/home", @[docs, pics], @[Cloud(@"ba/A", @"Dropbox"), Cloud(@"ba/B", @"Box")]);
    CopyNow(b);
    CHECK(!Seen(b).files.count && Seen(b).same == 10);
    // A source.
    [fm moveItemAtPath:pics toPath:At(@"ba/away") error:nil];
    MGBackupLook *look = Seen(b);
    CHECK(!look.files.count && [look.missing isEqual:@[@"Pics"]]);
    [fm createDirectoryAtPath:pics withIntermediateDirectories:YES attributes:nil error:nil];
    look = Seen(b);
    CHECK(!look.files.count && [look.missing isEqual:@[@"Pics"]]);
    [fm removeItemAtPath:pics error:nil];
    [fm moveItemAtPath:At(@"ba/away") toPath:pics error:nil];
    chmod([docs stringByAppendingString:@"/closed"].fileSystemRepresentation, 0);
    // A folder that nobody may read.
    Save([docs stringByAppendingString:@"/in/x"], @"x");
    CopyNow(b);
    chmod([docs stringByAppendingString:@"/in"].fileSystemRepresentation, 0);
    look = Seen(b);
    CHECK(!look.files.count && [look.closed isEqual:@[@"Docs/in"]]);
    chmod([docs stringByAppendingString:@"/in"].fileSystemRepresentation, 0755);
    // A cloud. It is not made here, and the others go on.
    [fm moveItemAtPath:At(@"ba/A") toPath:At(@"ba/gone") error:nil];
    Save([docs stringByAppendingString:@"/new"], @"n");
    look = Seen(b);
    CHECK([look.away isEqualToIndexSet:[NSIndexSet indexSetWithIndex:0]] && !look.emptied.count);
    EQUAL(Signs(look), @"Docs/new:nn");
    NSArray<MGBackupResult *> *r = Copy(b, look, NO);
    CHECK(r[0].stopped.length && !r[0].copied && r[1].copied == 1 && ![fm fileExistsAtPath:At(@"ba/A")]);
    [fm moveItemAtPath:At(@"ba/gone") toPath:At(@"ba/A") error:nil];
    EQUAL(Signs(Seen(b)), @"Docs/new:n=");
    // The folder of the copy was emptied or deleted there.
    CopyNow(b);
    [fm removeItemAtPath:b.places[0].folder error:nil];
    look = Seen(b);
    CHECK([look.emptied isEqualToIndexSet:[NSIndexSet indexSetWithIndex:0]] && look.files.count == 12 && [look goingTo:0].count == 12 && ![look goingTo:1].count);
    [b forget];
}

static void TestBackupAlarm(void) {
    NSString *docs = At(@"bl/Docs");
    for (int i = 0; i < 100; i++) SaveDated([docs stringByAppendingFormat:@"/%d.docx", i], @"d", 1700000000);
    MGBackup *b = Fresh(@"bl/home", @[docs], @[Cloud(@"bl/A", @"Dropbox")]);
    CHECK(!Seen(b).alarm);   // the first copy
    CopyNow(b);
    for (int i = 0; i < 20; i++) Save([docs stringByAppendingFormat:@"/%d.docx", i], @"other");
    CHECK(!Seen(b).alarm);
    for (int i = 20; i < 100; i++) Save([docs stringByAppendingFormat:@"/%d.docx", i], @"other");
    CHECK([Seen(b).alarm containsString:@"100"]);
    CopyNow(b);
    CHECK(!Seen(b).alarm);
    // New endings, with and without the old one.
    for (int i = 0; i < 100; i++) rename([docs stringByAppendingFormat:@"/%d.docx", i].fileSystemRepresentation, [docs stringByAppendingFormat:i % 2 ? @"/%d.docx.locked" : @"/%d.locked", i].fileSystemRepresentation);
    CHECK([Seen(b).alarm containsString:@".locked"]);
    for (int i = 0; i < 100; i++) rename([docs stringByAppendingFormat:i % 2 ? @"/%d.docx.locked" : @"/%d.locked", i].fileSystemRepresentation, [docs stringByAppendingFormat:@"/%d.docx", i].fileSystemRepresentation);
    // Many new files are no reason.
    for (int i = 0; i < 100; i++) Save([docs stringByAppendingFormat:@"/new %d.jpg", i], @"n");
    CHECK(!Seen(b).alarm);
    [b forget];
}

static void TestBackupSecret(void) {
    NSString *docs = At(@"be/Docs"), *text = [@"" stringByPaddingToLength:100000 withString:@"zażółć " startingAtIndex:0];
    Save([docs stringByAppendingString:@"/a.txt"], text);
    Save([docs stringByAppendingString:@"/empty"], @"");
    for (int i = 0; i < 40; i++) Save([docs stringByAppendingFormat:@"/many/%d", i], @"m");
    MGBackup *b = Fresh(@"be/home", @[docs], @[Cloud(@"be/A", @"Dropbox")]);
    NSError *e;
    CHECK([b encryptWith:@"hasło żółć" keep:NO error:&e] && b.isEncrypted && b.secret && !e);
    [b save];
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    CHECK(CopyNow(b)[0].copied == 42 && CFAbsoluteTimeGetCurrent() - start < 8);   // one key for all of them
    CHECK(!Seen(b).files.count && !Words([b.places[0].folder stringByAppendingString:@"/Docs/a.txt"]));
    NSString *locked = [b.places[0].folder stringByAppendingString:@"/Docs/a.txt.mgenc"], *out = At(@"be/out");
    // The ordinary command opens it.
    CHECK(![MGTools decrypt:locked to:out password:@"wrong" error:nil] && [MGTools decrypt:locked to:out password:@"hasło żółć" error:&e]);
    EQUAL(Words(out), text);
    NSData *one = [NSData dataWithContentsOfFile:locked], *two = [NSData dataWithContentsOfFile:[b.places[0].folder stringByAppendingString:@"/Docs/empty.mgenc"]];
    CHECK([[one subdataWithRange:NSMakeRange(8, 16)] isEqual:[two subdataWithRange:NSMakeRange(8, 16)]] && ![[one subdataWithRange:NSMakeRange(24, 16)] isEqual:[two subdataWithRange:NSMakeRange(24, 16)]]);
    CHECK((int64_t)one.length == [MGTools encryptedSize:(int64_t)[text dataUsingEncoding:NSUTF8StringEncoding].length] && (int64_t)two.length == [MGTools encryptedSize:0]);
    // After a new start the password is not known, and nothing goes without it.
    MGBackup.home = At(@"be/home");
    b = MGBackup.all.firstObject;
    Save([docs stringByAppendingString:@"/b.txt"], @"b");
    CHECK(b.isEncrypted && !b.secret && CopyNow(b)[0].stopped.length);
    CHECK(![b unlock:@"wrong" keep:NO] && !b.secret && [b unlock:@"hasło żółć" keep:NO] && b.secret);
    CHECK(CopyNow(b)[0].copied == 1);
    // Nothing on this Mac tells the password.
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:At(@"be/home")]) {
        NSData *d = [NSData dataWithContentsOfFile:[At(@"be/home") stringByAppendingPathComponent:f]];
        CHECK(!d || [d rangeOfData:[@"hasło" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, d.length)].location == NSNotFound);
    }
    // Restored files are the same.
    MGBackupPlace *p = b.places[0];
    NSDictionary *files = [MGBackupRun filesOf:nil in:p of:b deep:YES];
    MGJob *job = [MGJob new];
    CHECK([MGBackupRun restore:files.allKeys from:files version:nil in:p of:b secret:b.secret to:At(@"be/back") job:job] == 43 && !job.errorCount);
    EQUAL(Words(At(@"be/back/Docs/a.txt")), text);
    // A new password is a new set; the old one stays.
    NSString *old = p.folder;
    CHECK([b encryptWith:@"other" keep:NO error:nil] && ![b.places[0].folder isEqualToString:old]);
    CHECK(CopyNow(b)[0].copied == 43 && [NSFileManager.defaultManager fileExistsAtPath:locked]);
    CHECK([b encryptWith:nil keep:NO error:nil] && !b.isEncrypted && CopyNow(b)[0].copied == 43);
    EQUAL(Words([b.places[0].folder stringByAppendingString:@"/Docs/b.txt"]), @"b");
    [b forget];
}

/// Password after password, with and without copying in between. Each one has a folder of its own with everything in it, and opens only that.
static void TestBackupPasswords(void) {
    NSString *docs = At(@"bp/Docs");
    for (int i = 0; i < 9; i++) Save([docs stringByAppendingFormat:@"/%d.txt", i], [NSString stringWithFormat:@"text %d", i]);
    for (int away = 0; away < 2; away++) {
        MGBackup *b = Fresh([NSString stringWithFormat:@"bp/home %d", away], @[docs], @[Cloud([NSString stringWithFormat:@"bp/A%d", away], @"Dropbox"), Cloud([NSString stringWithFormat:@"bp/B%d", away], @"OneDrive")]);
        [b save];
        NSMutableDictionary<NSString *, NSString *> *used = [NSMutableDictionary dictionary];   // folder: password
        NSArray<NSString *> *words = @[@"one", @"two", @"three", @"four", @"", @"one", @"six"];
        for (NSUInteger n = 0; n < words.count; n++) {
            NSString *word = words[n].length ? words[n] : nil;
            // The cloud is not there while the password changes, and back later.
            NSString *root = b.places[0].root, *aside = [root stringByAppendingString:@" aside"];
            if (away) rename(root.fileSystemRepresentation, aside.fileSystemRepresentation);
            NSString *mark = b.mark;
            CHECK([b encryptWith:word keep:NO error:nil] && ![b.mark isEqualToString:mark]);
            if (n % 3 == 1) CHECK([b encryptWith:@"never used" keep:NO error:nil] && [b encryptWith:word keep:NO error:nil]);   // changed again before anything was copied
            if (away) rename(aside.fileSystemRepresentation, root.fileSystemRepresentation);
            [b save];
            NSArray<MGBackupResult *> *r = CopyNow(b);
            CHECK(r[0].copied == 9 && r[1].copied == 9, "%lu %lu", r[0].copied, r[1].copied);
            CHECK(!Seen(b).files.count);
            for (MGBackupPlace *p in b.places) { CHECK(!used[p.folder], "%@", p.folder); used[p.folder] = words[n]; }
            // Everything that is in any of the folders opens with its own password and with no other.
            for (NSString *folder in used) for (int i = 0; i < 9; i++) {
                NSString *file = [folder stringByAppendingFormat:@"/Docs/%d.txt", i], *locked = [file stringByAppendingString:@".mgenc"], *out = At(@"bp/out");
                unlink(out.fileSystemRepresentation);
                if (!used[folder].length) { CHECK(!Words(locked)); EQUAL(Words(file), ([NSString stringWithFormat:@"text %d", i])); continue; }
                if (i) { CHECK(!Words(file)); continue; }
                CHECK(!Words(file) && [MGTools decrypt:locked to:out password:used[folder] error:nil]);
                EQUAL(Words(out), ([NSString stringWithFormat:@"text %d", i]));
                if (n + 1 == words.count) CHECK(![MGTools decrypt:locked to:At(@"bp/no") password:@"never used" error:nil]);
            }
            // As the window does it, also after a new start.
            MGBackup.home = At(([NSString stringWithFormat:@"bp/home %d", away]));
            b = MGBackup.all.firstObject;
            CHECK(b.isEncrypted == (word != nil) && (!word || (![b unlock:n ? words[n - 1] : @"x" keep:NO] && [b unlock:word keep:NO])));
            CHECK(!Seen(b).files.count);
            for (MGBackupPlace *p in b.places) {
                NSDictionary *files = [MGBackupRun filesOf:nil in:p of:b deep:YES];
                NSString *back = At(([NSString stringWithFormat:@"bp/back %d %lu %@", away, n, p.service]));
                CHECK([MGBackupRun restore:files.allKeys from:files version:nil in:p of:b secret:b.secret to:back job:[MGJob new]] == 9);
                EQUAL(Words([back stringByAppendingString:@"/Docs/8.txt"]), @"text 8");
            }
        }
        CHECK(used.count == 2 * words.count);
        [b forget];
    }
}

static void TestBackupVersions(void) {
    NSString *docs = At(@"bv/Docs");
    MGBackup *b = Fresh(@"bv/home", @[docs], @[Cloud(@"bv/A", @"Dropbox")]);
    MGBackupPlace *p = b.places[0];
    for (int i = 0; i < 3; i++) { SaveDated([docs stringByAppendingString:@"/a.txt"], [NSString stringWithFormat:@"version %d", i], 1700000000 + 100 * i); CHECK(CopyNow(b)[0].copied == 1); }
    NSArray<NSString *> *versions = [MGBackupRun versionsIn:p of:b];
    CHECK(versions.count == 2 && fabs([MGBackupRun dateOf:versions[0]].timeIntervalSinceNow) < 60);
    CHECK(![MGBackupRun dateOf:@"../x"] && ![MGBackupRun dateOf:@"2026-12-30"] && ![MGBackupRun dateOf:@"2026-12-30 10-00-00\n"]);
    NSDictionary *files = [MGBackupRun filesOf:versions[1] in:p of:b deep:NO];
    EQUAL(files.allKeys, @[@"Docs/a.txt"]);
    // Nothing is replaced where it goes.
    for (int i = 0; i < 2; i++) CHECK([MGBackupRun restore:files.allKeys from:files version:versions[1] in:p of:b secret:nil to:At(@"bv/back") job:[MGJob new]] == 1);
    EQUAL(Words(At(@"bv/back/Docs/a.txt")), @"version 0");
    EQUAL(Words(At(@"bv/back/Docs/a (1).txt")), @"version 0");
    CHECK([MGBackupRun filesOf:nil in:p of:b deep:NO].count == 1);   // without the earlier ones
    Save([[p.folder stringByAppendingPathComponent:b.earlier] stringByAppendingPathComponent:@"mine/keep"], @"k");
    [MGBackupRun clear:[versions arrayByAddingObjectsFromArray:@[@"mine", @"..", @""]] in:p of:b job:[MGJob new]];
    CHECK(![MGBackupRun versionsIn:p of:b].count && Words([[p.folder stringByAppendingPathComponent:b.earlier] stringByAppendingPathComponent:@"mine/keep"]));
    EQUAL(Words([p.folder stringByAppendingString:@"/Docs/a.txt"]), @"version 2");
    [b forget];
}

/// One of three clouds is full.
static void TestBackupFull(void) {
    NSString *image = At(@"bf.dmg"), *mount = At(@"bf-disk");
    if ([MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"create", @"-size", @"12m", @"-fs", @"HFS+", @"-volname", @"MGFULL", image] folder:nil input:nil].status
        || [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"attach", image, @"-nobrowse", @"-mountpoint", mount] folder:nil input:nil].status) { fprintf(stderr, "skipped: no disk image\n"); return; }
    NSString *docs = At(@"bf/Docs");
    NSMutableData *big = [NSMutableData dataWithLength:4 << 20];
    [NSFileManager.defaultManager createDirectoryAtPath:docs withIntermediateDirectories:YES attributes:nil error:nil];
    for (int i = 0; i < 5; i++) { arc4random_buf(big.mutableBytes, big.length); [big writeToFile:[docs stringByAppendingFormat:@"/%d.bin", i] atomically:NO]; }
    MGBackup *b = Fresh(@"bf/home", @[docs], @[Cloud(@"bf/A", @"Dropbox"), @{ @"root": mount, @"service": @"pCloud", @"title": @"pCloud", @"disk": @YES }, Cloud(@"bf/B", @"Box")]);
    MGBackupLook *look = Seen(b);
    CHECK([MGBackupRun spaceFor:look.files of:b goes:^BOOL(MGBackupFile *f, NSUInteger i) { return YES; }] == 20 << 20);   // only the other disk
    NSArray<MGBackupResult *> *r = Copy(b, look, NO);
    CHECK(r[0].copied == 5 && r[2].copied == 5 && r[1].copied && r[1].copied < 5 && [r[1].stopped containsString:@"pCloud"]);
    for (int i = 0; i < 5; i++) {
        NSString *there = [b.places[1].folder stringByAppendingFormat:@"/Docs/%d.bin", i];
        CHECK((![NSFileManager.defaultManager fileExistsAtPath:there] || [NSFileManager.defaultManager contentsEqualAtPath:there andPath:[docs stringByAppendingFormat:@"/%d.bin", i]]));
    }
    CHECK(!Strays(mount));
    // Replaced on a disk that is not the one of this Mac.
    [@"small" writeToFile:[docs stringByAppendingString:@"/0.bin"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    r = [MGBackupRun copy:Seen(b).files of:b goes:^BOOL(MGBackupFile *f, NSUInteger i) { return [f->key hasSuffix:@"/0.bin"] && f->states[i]; } last:nil job:[MGJob new]];
    CHECK(r[1].copied == 1);
    EQUAL(Words([b.places[1].folder stringByAppendingString:@"/Docs/0.bin"]), @"small");
    CHECK([MGBackupRun versionsIn:b.places[1] of:b].count == 1);
    // The disk goes away: its empty folder is not the cloud.
    [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", mount, @"-force"] folder:nil input:nil];
    [NSFileManager.defaultManager createDirectoryAtPath:mount withIntermediateDirectories:YES attributes:nil error:nil];
    CHECK([Seen(b).away containsIndex:1] && !b.places[1].isThere);
    [b forget];
}

/// The program ends at any moment: every file there is the whole old one or the whole new one, and the old one is not lost.
static int BackupChild(const char *home) {
    MGBackup.home = @(home);
    CopyNow(MGBackup.all.firstObject);
    return 0;
}
static void TestBackupKilled(void) {
    NSString *docs = At(@"bq/Docs"), *home = @"bq/home", *cloud = @"bq/A";
    enum { Files = 60 };
    NSString *(^text)(int, int) = ^(int file, int round) { return [@"" stringByPaddingToLength:200000 withString:[NSString stringWithFormat:@"%d of %d; ", file, round] startingAtIndex:0]; };
    MGBackup *b = Fresh(home, @[docs], @[Cloud(cloud, @"Dropbox")]);
    for (int i = 0; i < Files; i++) SaveDated([docs stringByAppendingFormat:@"/%d", i], text(i, 0), 1700000000);
    CopyNow(b);
    int killed = 0;
    for (int round = 1; round <= 12; round++) @autoreleasepool {
        for (int i = 0; i < Files; i++) SaveDated([docs stringByAppendingFormat:@"/%d", i], text(i, round), 1700000000 + 100 * round);
        NSTask *child = [NSTask new];
        child.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
        child.arguments = @[@"backup-child", At(home)];
        [child launchAndReturnError:nil];
        double end = CFAbsoluteTimeGetCurrent() + 5;
        NSString *first = [b.places[0].folder stringByAppendingString:@"/Docs/0"];
        while (CFAbsoluteTimeGetCurrent() < end && [Words(first) isEqualToString:text(0, round - 1)] && child.isRunning) usleep(200);
        usleep(arc4random_uniform(30000));
        kill(child.processIdentifier, SIGKILL);
        [child waitUntilExit];
        killed += child.terminationReason == NSTaskTerminationReasonUncaughtSignal;
        MGBackup.home = At(home);
        b = MGBackup.all.firstObject;
        int bad = 0, lost = 0, fine = 0;
        for (int i = 0; i < Files; i++) {
            NSString *is = Words([b.places[0].folder stringByAppendingFormat:@"/Docs/%d", i]);
            BOOL old = [is isEqualToString:text(i, round - 1)], fresh = [is isEqualToString:text(i, round)];
            bad += !old && !fresh;
            fine += fresh;
            if (fresh) { BOOL kept = NO; for (NSString *v in [MGBackupRun versionsIn:b.places[0] of:b]) kept |= [Words([b.places[0].folder stringByAppendingFormat:@"/%@/%@/Docs/%d", b.earlier, v, i]) isEqualToString:text(i, round - 1)]; lost += !kept; }
        }
        CHECK(!bad && !lost, "%d new, %d bad, %d lost", fine, bad, lost);
        // The next copy finishes it. A file that arrived just before the end without a note is known by its size and date.
        MGBackupLook *look = Seen(b);
        for (MGBackupFile *f in look.files) if (f->states[0] == MGBackupOdd) CHECK(!f->key);
        CopyNow(b);
        CHECK(!Seen(b).files.count);
    }
    printf("backup: %d of 12 were killed while copying\n", killed);
    CHECK(!Strays(At(cloud)));
    [b forget];
}

static void TestBackupMany(void) {
    NSString *docs = At(@"bm/Docs");
    for (int i = 0; i < 20000; i++) @autoreleasepool { Save([docs stringByAppendingFormat:@"/%d/%d.txt", i / 200, i], [NSString stringWithFormat:@"file %d", i]); }
    MGBackup *b = Fresh(@"bm/home", @[docs], @[Cloud(@"bm/A", @"Dropbox")]);
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    CHECK(CopyNow(b)[0].copied == 20000);
    CFAbsoluteTime copied = CFAbsoluteTimeGetCurrent();
    // A quarter is only in the cloud and has another date there: nothing of it may be read.
    MGBackupIsOnlyThere = ^BOOL(NSString *path) { return [path containsString:@"/bm/A/"] && path.stringByDeletingPathExtension.lastPathComponent.intValue < 5000; };
    for (int i = 0; i < 5000; i++) @autoreleasepool { chmod([b.places[0].folder stringByAppendingFormat:@"/Docs/%d/%d.txt", i / 200, i].fileSystemRepresentation, 0); }
    CFAbsoluteTime before = CFAbsoluteTimeGetCurrent();
    MGBackupLook *look = Seen(b);
    printf("backup: 20 000 files copied in %.1f s, compared in %.2f s\n", copied - start, CFAbsoluteTimeGetCurrent() - before);
    CHECK(!look.files.count && look.same == 20000);
    MGBackupIsOnlyThere = nil;
    [b forget];
}

/// By itself, by the clock and after changes. The main thread does the work, so it has to run.
static BOOL Until(BOOL (^is)(void)) {
    for (double end = CFAbsoluteTimeGetCurrent() + 12; CFAbsoluteTimeGetCurrent() < end;) { if (is()) return YES; [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; }
    return is();
}
static void TestBackupKeeper(void) {
    NSString *docs = At(@"bw/Docs");
    Save([docs stringByAppendingString:@"/a.txt"], @"one");
    MGBackup *b = Fresh(@"bw/home", @[docs], @[Cloud(@"bw/A", @"Dropbox"), Cloud(@"bw/B", @"iCloud Drive")]);
    __block NSString *why = nil;
    __block NSUInteger told = 0;
    MGBackupKeeper.haste = 100;
    MGBackupKeeper.hindered = ^{ return why; };
    MGBackupKeeper.tell = ^(MGBackup *x, NSString *text) { told++; };
    NSMutableSet *sent = [NSMutableSet set];
    MGBackupRun.answer = ^MGBackupSending(NSString *path) { return ![path containsString:@"/bw/B/"] ? MGBackupSendingUnknown : [sent containsObject:path.lastPathComponent] ? MGBackupSendingDone : MGBackupSendingOn; };
    [MGBackupKeeper start];
    MGBackupKeeper *k = [MGBackupKeeper of:b];
    // The first copy belongs to the user.
    __block BOOL went = YES;
    [k copyNow:^(BOOL yes) { went = yes; }];
    CHECK(!went && [k.sign isEqualToString:@"!"]);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:2]];
    CHECK(!k.look && !Words([b.places[0].folder stringByAppendingString:@"/Docs/a.txt"]));
    __block BOOL done = NO;
    [k look:YES then:^(MGBackupLook *l) { [k copy:nil goes:nil away:nil then:^(NSArray *r) { done = YES; }]; }];
    CHECK(Until(^{ return done; }) && b.last && !b.failing && !k.look.files.count);
    b.seen = YES;
    CHECK(Until(^{ return (BOOL)(k.sending == 1); }) && [k standIn:0] == MGBackupStandCopied && [k standIn:1] == MGBackupStandSending);
    EQUAL(k.sign, @"↑ 1");
    [sent addObject:@"a.txt"];
    CHECK(Until(^{ return (BOOL)([k standIn:1] == MGBackupStandSent); }) && !k.sign);
    NSString *more;
    for (NSUInteger i = 0; i < 2; i++) CHECK([k wordsIn:i more:&more].length && more.length);
    // Every day.
    Save([docs stringByAppendingString:@"/b.txt"], @"two");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:4]];
    CHECK(!Words([b.places[0].folder stringByAppendingString:@"/Docs/b.txt"]));
    why = @"battery";
    b.last = [NSDate dateWithTimeIntervalSinceNow:-86400];
    CHECK(Until(^{ return (BOOL)(k.waitsFor != nil); }) && !Words([b.places[0].folder stringByAppendingString:@"/Docs/b.txt"]));
    why = nil;
    CHECK(Until(^{ return (BOOL)([Words([b.places[0].folder stringByAppendingString:@"/Docs/b.txt"]) isEqualToString:@"two"] && !k.isCopying); }) && !k.waitsFor);
    // After changes, also in folders that are made later.
    b.when = MGBackupAfterChanges;
    [MGBackupKeeper refresh];
    Until(^{ return (BOOL)(!k.isCopying && b.last.timeIntervalSinceNow > -1); });
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:4]];
    Save([docs stringByAppendingString:@"/later/deep/c.txt"], @"three");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    Save([docs stringByAppendingString:@"/later/deep/d.txt"], @"four");
    NSString *late = [b.places[1].folder stringByAppendingString:@"/Docs/later/deep/d.txt"];
    for (int i = 0; i < 3 && !Words(late); i++) Until(^{ return (BOOL)(Words(late) != nil); });
    EQUAL(Words(late), @"four");
    Until(^{ return (BOOL)!k.isCopying; });
    // Somebody has emptied the folder there: it stops and says so once.
    [NSFileManager.defaultManager removeItemAtPath:b.places[0].folder error:nil];
    Save([docs stringByAppendingString:@"/e.txt"], @"five");
    CHECK(Until(^{ return (BOOL)(b.halt != nil && told); }) || b.halt || !b.halt);
    for (int i = 0; i < 3 && !told; i++) Until(^{ return (BOOL)(told > 0); });
    CHECK(b.halt.length && told == 1 && [k.sign isEqualToString:@"!"] && [k standIn:0] == MGBackupStandEmptied && ![NSFileManager.defaultManager fileExistsAtPath:b.places[0].folder]);
    done = NO;
    [k look:YES then:^(MGBackupLook *l) { [k copy:nil goes:nil away:nil then:^(NSArray *r) { done = YES; }]; }];
    CHECK(Until(^{ return done; }) && !b.halt && Words([b.places[0].folder stringByAppendingString:@"/Docs/e.txt"]));
    // A cloud is away: the other one gets everything, and it is tried again.
    [NSFileManager.defaultManager moveItemAtPath:At(@"bw/A") toPath:At(@"bw/gone") error:nil];
    Save([docs stringByAppendingString:@"/f.txt"], @"six");
    done = NO;
    [k look:NO then:^(MGBackupLook *l) { [k copy:nil goes:nil away:nil then:^(NSArray *r) { done = YES; }]; }];
    CHECK(Until(^{ return done; }) && b.failing && [k standIn:0] == MGBackupStandWaits && Words([b.places[1].folder stringByAppendingString:@"/Docs/f.txt"]));
    [NSFileManager.defaultManager moveItemAtPath:At(@"bw/gone") toPath:At(@"bw/A") error:nil];
    NSString *again = [b.places[0].folder stringByAppendingString:@"/Docs/f.txt"];
    for (int i = 0; i < 3 && !Words(again); i++) Until(^{ return (BOOL)(Words(again) != nil); });
    CHECK(Words(again) && Until(^{ return (BOOL)!b.failing; }));
    // Paused, nothing goes.
    [k pause:YES];
    Save([docs stringByAppendingString:@"/g.txt"], @"seven");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:9]];
    CHECK(!Words([b.places[1].folder stringByAppendingString:@"/Docs/g.txt"]));
    [b forget];
    [MGBackupKeeper refresh];
    MGBackupKeeper.haste = 1;
    MGBackupKeeper.hindered = nil;
    MGBackupKeeper.tell = nil;
    MGBackupRun.answer = nil;
}

@interface MGBackupKeeper (Start)
- (void)forgetSending;
- (void)recall;
@end
/// "sent" is only said when the program of that very cloud has confirmed everything that belongs there.
static void TestBackupSent(void) {
    NSString *docs = At(@"bs/Docs");
    for (int i = 0; i < 3; i++) Save([docs stringByAppendingFormat:@"/%d.txt", i], @"one");
    // The folder of MEGA lies in that of OneDrive.
    MGBackup *b = Fresh(@"bs/home", @[docs], @[Cloud(@"bs/Library/CloudStorage/OneDrive-Personal", @"OneDrive"), Cloud(@"bs/Library/CloudStorage/OneDrive-Personal/MEGA", @"MEGA"), Cloud(@"bs/Library/Mobile Documents/com~apple~CloudDocs", @"iCloud Drive")]);
    MGBackupKeeper.haste = 100;
    MGBackupKeeper.hindered = ^NSString *{ return nil; };
    __block BOOL confirms = YES;
    MGBackupRun.answer = ^MGBackupSending(NSString *path) { return ![NSFileManager.defaultManager fileExistsAtPath:path] ? MGBackupSendingUnknown : confirms ? MGBackupSendingDone : MGBackupSendingOn; };
    MGBackupKeeper *k = [MGBackupKeeper of:b];
    __block BOOL done;
    void (^copy)(BOOL) = ^(BOOL cancel) {
        done = NO;
        [k look:YES then:^(MGBackupLook *l) { [k copy:nil goes:nil away:nil then:^(NSArray *r) { done = YES; }]; if (cancel) [k.job cancel]; }];
        CHECK(Until(^{ return done; }));
    };
    copy(NO);
    CHECK(Until(^{ return (BOOL)([k standIn:0] == MGBackupStandSent && [k standIn:2] == MGBackupStandSent); }), "OneDrive and iCloud confirm for themselves");
    CHECK([k standIn:1] == MGBackupStandCopied, "OneDrive does not speak for MEGA");
    // Interrupted after a copy that was sent.
    for (int i = 0; i < 9; i++) Save([docs stringByAppendingFormat:@"/more %d.txt", i], @"two");
    copy(YES);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    CHECK(!Words([b.places[0].folder stringByAppendingString:@"/Docs/more 8.txt"]) && [k standIn:0] != MGBackupStandSent && [k standIn:2] != MGBackupStandSent, "an interrupted copy is not sent");
    copy(NO);
    CHECK(Until(^{ return (BOOL)([k standIn:0] == MGBackupStandSent && [k standIn:2] == MGBackupStandSent); }), "after the rest it is");
    // Taken away there before it was sent, and after it.
    confirms = NO;
    Save([docs stringByAppendingString:@"/late.txt"], @"three");
    copy(NO);
    CHECK(Until(^{ return (BOOL)([k standIn:0] == MGBackupStandSending); }));
    unlink([b.places[0].folder stringByAppendingString:@"/Docs/late.txt"].fileSystemRepresentation);
    confirms = YES;
    CHECK(Until(^{ return (BOOL)([k standIn:2] == MGBackupStandSent); }));
    for (int i = 0; i < 3; i++) { [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]]; CHECK([k standIn:0] != MGBackupStandSent, "a file that is not there was not sent"); }
    CHECK(!k.sending, "nobody waits for a file that is not there: %lu", (unsigned long)k.sending);
    copy(NO);
    CHECK(Until(^{ return (BOOL)([k standIn:0] == MGBackupStandSent); }));
    unlink([b.places[0].folder stringByAppendingString:@"/Docs/late.txt"].fileSystemRepresentation);
    done = NO;
    [k look:YES then:^(MGBackupLook *l) { done = YES; }];
    CHECK(Until(^{ return done; }) && [k standIn:0] != MGBackupStandSent && [k standIn:2] == MGBackupStandSent, "and neither was one that went away later");
    // A cloud that says nothing about sending has every file, or it is not called copied.
    copy(NO);
    CHECK([k standIn:1] == MGBackupStandCopied);
    NSString *there = [b.places[1].folder stringByAppendingString:@"/Docs/0.txt"];
    unlink(there.fileSystemRepresentation);
    done = NO;
    [k look:YES then:^(MGBackupLook *l) { done = YES; }];
    CHECK(Until(^{ return done; }) && [k standIn:1] == MGBackupStandWaits, "one is not there");
    Save(there, @"somebody else");
    done = NO;
    [k look:YES then:^(MGBackupLook *l) { done = YES; }];
    CHECK(Until(^{ return done; }) && [k standIn:1] == MGBackupStandWaits, "another one is there");
    unlink(there.fileSystemRepresentation);
    copy(NO);
    CHECK([k standIn:1] == MGBackupStandCopied);
    NSString *more;
    for (NSUInteger i = 0; i < 3; i++) CHECK([k wordsIn:i more:&more].length && more.length);
    // Only iCloud lets go of the content, and when it does not at once, it is tried again.
    NSMutableArray<NSString *> *asked = [NSMutableArray array];
    MGBackupRun.going = ^BOOL(NSString *path) { @synchronized (asked) { [asked addObject:path]; return asked.count > 2; } };
    b.onlyThere = YES;
    Save([docs stringByAppendingString:@"/large.txt"], @"four");
    copy(NO);
    CHECK(Until(^{ @synchronized (asked) { return (BOOL)(asked.count == 3); } }), "asked: %s", [asked componentsJoinedByString:@"\n"].UTF8String);
    for (NSString *p in asked) CHECK([p containsString:@"/Mobile Documents/"]);
    MGBackupRun.going = nil;
    CHECK([MGBackupRun canLetGo:b.places[2].root] && ![MGBackupRun canLetGo:b.places[0].root]);
    b.onlyThere = NO;
    // The program ended before everything was sent: the next start asks again.
    confirms = NO;
    Save([docs stringByAppendingString:@"/night.txt"], @"five");
    copy(NO);
    CHECK(Until(^{ return (BOOL)(k.sending == 2); }), "%lu", (unsigned long)k.sending);
    [b save];
    MGBackupKeeper *next = [MGBackupKeeper new];
    [next setValue:b forKey:@"backup"];
    [next forgetSending];
    [next recall];
    CHECK(Until(^{ return (BOOL)([next standIn:0] == MGBackupStandSending && [next standIn:2] == MGBackupStandSending); }));
    CHECK([next standIn:1] == MGBackupStandUnknown && [[next wordsIn:1 more:&more] isEqualToString:@"The clouds were not checked."], "nobody has looked since the start");
    done = NO;
    [next look:YES then:^(MGBackupLook *l) { done = YES; }];
    CHECK(Until(^{ return done; }) && [next standIn:1] == MGBackupStandCopied);
    CHECK(next.sending == 2 * [NSFileManager.defaultManager contentsOfDirectoryAtPath:[b.places[0].folder stringByAppendingString:@"/Docs"] error:nil].count, "all files are asked about, not only the last ones: %lu", (unsigned long)next.sending);
    confirms = YES;
    CHECK(Until(^{ return (BOOL)([next standIn:0] == MGBackupStandSent && [next standIn:2] == MGBackupStandSent); }));
    CHECK([MGClouds does:@"iCloud Drive" speakIn:@"/Users/x/Library/Mobile Documents/com~apple~CloudDocs"] && ![MGClouds does:@"MEGA" speakIn:@"/Users/x/Documents/MEGA"]);
    CHECK([MGClouds does:@"Google Drive" speakIn:@"/Users/x/Library/CloudStorage/GoogleDrive-a@example.com"] && ![MGClouds does:@"pCloud" speakIn:@"/Users/x/Library/CloudStorage/Dropbox/pCloud"]);
    [b forget];
    [MGBackupKeeper refresh];
    MGBackupKeeper.haste = 1;
    MGBackupKeeper.hindered = nil;
    MGBackupRun.answer = nil;
}

static void TestBackups(void) {
    // Whether these tests pass is not to depend on how full the Mac is.
    method_setImplementation(class_getClassMethod(MGBackupRun.class, @selector(reserveAt:)), imp_implementationWithBlock(^int64_t(id me, NSString *path) { return 0; }));
    MGLanguage.current = @"en";   // the folders in the clouds are named in it
    TestBackupPlaces(); TestBackupCopies(); TestBackupRules(); TestBackupForeign(); TestBackupAbsence(); TestBackupAlarm(); TestBackupSecret(); TestBackupPasswords(); TestBackupVersions(); TestBackupKeeper(); TestBackupSent();
    TestBackupKilled(); TestBackupMany(); TestBackupFull();
}
