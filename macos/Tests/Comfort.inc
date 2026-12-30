// The cases that all three systems share, the clouds, and the folders where the user has been.
#import "MGCloud.h"
#import "MGCommander.h"
#import "MGGoTo.h"
#import "MGCopyOrder.h"
#import "MGPattern.h"

static NSArray<NSString *> *Fitting(MGPattern *p, NSArray<NSDictionary *> *files, time_t now) {
    NSMutableArray *names = [NSMutableArray array];
    for (NSDictionary *f in files) if ([p fits:f[@"name"] size:[f[@"size"] longLongValue] known:f[@"size"] && f[@"size"] != NSNull.null modified:f[@"age"] && f[@"age"] != NSNull.null ? now - (time_t)[f[@"age"] doubleValue] : 0]) [names addObject:f[@"name"]];
    return names;
}

static void TestComfort(void) {
    NSData *data = [NSData dataWithContentsOfFile:@"build/comfort-cases.json"];
    CHECK(data);
    NSDictionary *all = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    NSUInteger cases = 0;
    #define CASE(got) do { cases++; checks++; id g = (got) ?: NSNull.null; if (![g isEqual:c[@"expect"]]) { failures++; printf("FAILED %s: %s\n   got %s\n", kind.UTF8String, [c[@"why"] UTF8String], [g description].UTF8String); } } while (0)
    NSString *kind = @"patterns";
    for (NSDictionary *c in all[kind]) {
        MGPattern *p = [MGPattern of:c[@"pattern"] part:[c[@"part"] boolValue]];
        NSArray *names = Fitting(p, all[@"files"], time(NULL));
        CASE(p.mistake && ![c[@"part"] boolValue] ? nil : names);
    }
    NSTimeInterval now = 2e9;
    NSMutableArray<MGWayTo *> *places = [NSMutableArray array];
    for (NSDictionary *p in all[@"places"]) {
        MGWayTo *w = [MGWayTo new];
        w.way = [p[@"kind"] isEqual:@"bookmark"] ? MGWayBookmark : [p[@"kind"] isEqual:@"command"] ? MGWayCommand : MGWayRecent;
        w.name = p[@"name"]; w.path = p[@"path"]; w.letter = p[@"letter"];
        w.visits = [p[@"visits"] intValue];
        if (p[@"days"]) w.last = now - [p[@"days"] doubleValue] * 86400;
        [places addObject:w];
    }
    kind = @"goto";
    for (NSDictionary *c in all[kind]) CASE([[MGGoTo find:c[@"text"] in:places now:now] valueForKey:@"name"]);
    kind = @"complete";
    for (NSDictionary *c in all[kind]) { NSArray *fit; NSString *done = [MGGoTo complete:c[@"typed"] folders:c[@"folders"] fit:&fit]; CASE((@[done, fit])); }
    kind = @"names";
    for (NSDictionary *c in all[kind]) CASE([MGNewNames from:c[@"template"] names:c[@"names"] folders:nil]);
    kind = @"encoding";
    for (NSDictionary *c in all[kind]) {
        NSString *hex = c[@"hex"];
        NSMutableData *raw = [NSMutableData data];
        for (NSUInteger i = 0; i + 1 < hex.length; i += 2) { uint8_t b = strtoul([hex substringWithRange:NSMakeRange(i, 2)].UTF8String, NULL, 16); [raw appendBytes:&b length:1]; }
        CASE([MGCommander textOf:raw page:[[c[@"page"] stringByReplacingOccurrencesOfString:@"cp" withString:@""] intValue]]);
    }
    kind = @"bookmarks";
    for (NSDictionary *c in all[kind]) {
        NSArray *skipped; NSString *other;
        NSMutableArray *taken = [NSMutableArray array];
        for (MGBrought *b in [MGCommander foldersIn:c[@"ini"] environment:c[@"environment"] skipped:&skipped redirect:&other]) [taken addObject:@{ @"name": b.name, @"path": b.path, @"letter": b.letter }];
        CASE((other ? @{ @"redirect": other } : @{ @"taken": taken, @"skipped": skipped }));
    }
    kind = @"servers";
    for (NSDictionary *c in all[kind]) {
        NSString *other;
        NSMutableArray *taken = [NSMutableArray array];
        for (MGBrought *b in [MGCommander serversIn:c[@"ini"] redirect:&other])
            [taken addObject:@{ @"name": b.name, @"protocol": b.protocol, @"host": b.host, @"port": @(b.port), @"user": b.user, @"folder": b.path, @"passive": @(b.passive) }];
        CASE((other ? @{ @"redirect": other } : @{ @"taken": taken }));
        CHECK(![taken.description containsString:@"0011223344"]);
    }
    CHECK(cases == 76);

    EQUAL([MGPattern of:@"*.jpg; >abc" part:NO].mistake, @">abc");
    CHECK([MGPattern of:@" ;" part:NO].isEmpty && ![MGPattern of:@">1" part:NO].isEmpty);
    CHECK([[MGPattern of:@"a?b" part:NO] fits:@"a😀b" size:0 known:YES modified:0]);
    CHECK([[MGPattern of:@"[x]*.txt" part:NO] fits:@"[x] 1.txt" size:0 known:YES modified:0]);
    CHECK([[MGPattern of:@"żół*" part:NO] fits:@"Z\u0307o\u0301\u0142w.txt" size:0 known:YES modified:0]);   // the other form of the same letters
    NSString *deep = [@"" stringByPaddingToLength:4000 withString:@"ab" startingAtIndex:0];
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
    CHECK(![[MGPattern of:@"*a*a*a*a*a*a*a*a*c" part:NO] fits:deep size:0 known:YES modified:0]);
    CHECK(CFAbsoluteTimeGetCurrent() - t < 0.5);
    EQUAL(([MGNewNames from:@"[N] [C]" names:@[@"v1.2", @"a.txt"] folders:[NSIndexSet indexSetWithIndex:0]]), (@[@"v1.2 01", @"a 02.txt"]));
    EQUAL(([[MGGoTo marksOf:@"kred lod" in:@"Stary kredyt, Łódź"] valueForKey:@"rangeValue"]), (@[[NSValue valueWithRange:NSMakeRange(6, 4)], [NSValue valueWithRange:NSMakeRange(14, 3)]]));

    // 200 folders, 100 bookmarks and all commands: a letter costs nothing that could be noticed.
    NSMutableArray<MGWayTo *> *many = [NSMutableArray array];
    for (int i = 0; i < 700; i++) {
        MGWayTo *w = [MGWayTo new];
        w.name = [NSString stringWithFormat:@"Folder number %d of the żółw", i];
        w.path = [NSString stringWithFormat:@"/Users/alex/Documents/Projects/%d/%@", i % 40, w.name];
        w.way = i < 100 ? MGWayBookmark : i < 300 ? MGWayRecent : MGWayCommand;
        [many addObject:w];
    }
    [MGGoTo find:@"x" in:many now:now];
    t = CFAbsoluteTimeGetCurrent();
    CHECK([MGGoTo find:@"zolw 12" in:many now:now].count > 5);
    printf("a letter among 700 places: %.1f ms\n", (CFAbsoluteTimeGetCurrent() - t) * 1000);
    CHECK(CFAbsoluteTimeGetCurrent() - t < 0.03);

    // Where the user has been.
    NSString *file = P(@"places/places.ini");
    MGRecent *r = [[MGRecent alloc] initWithFile:file];
    for (int i = 0; i < 230; i++) [r visit:[NSString stringWithFormat:@"/f/%d", i] at:1000 + i];
    [r visit:@"/f/100" at:5000];
    [r visit:@"/with\ttab" at:6000];
    CHECK(r.all.count == 200 && [r.all[0].path isEqualToString:@"/f/100"] && r.all[0].visits == 2 && [r.all.lastObject.path isEqualToString:@"/f/30"]);
    [r forget:@"/f/229"];
    [r save];
    struct stat st;
    CHECK(!stat(file.fileSystemRepresentation, &st) && (st.st_mode & 0777) == 0600);
    [[[NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] stringByAppendingString:@"damaged\nx\t1\t/no\n7000\t3\t/last\n"] writeToFile:file atomically:NO encoding:NSUTF8StringEncoding error:nil];
    MGRecent *again = [[MGRecent alloc] initWithFile:file];
    CHECK(again.all.count == 200 && [again.all[0].path isEqualToString:@"/last"] && again.all[0].visits == 3 && [again.all[1].path isEqualToString:@"/f/100"]);
    [again clear]; [again save];
    CHECK(![NSFileManager.defaultManager fileExistsAtPath:file]);
}

static NSArray<NSString *> *CloudTitles(NSString *home, NSArray *added, NSArray *disks) { return [[MGClouds cloudsIn:home added:added disks:disks] valueForKey:@"title"]; }

static void TestClouds(void) {
    NSString *home = P(@"cloudy home");
    void (^folder)(NSString *) = ^(NSString *f) { MakeFolder([@"cloudy home" stringByAppendingPathComponent:f]); };
    folder(@"Documents");
    CHECK(!CloudTitles(home, nil, nil).count);
    for (NSString *f in @[@"Library/Mobile Documents/com~apple~CloudDocs", @"Library/CloudStorage/GoogleDrive-alex@example.com", @"Library/CloudStorage/OneDrive-Personal", @"Library/CloudStorage/OneDrive-Example", @"Library/CloudStorage/OneDrive-SharedLibraries-Example",
                          @"Library/CloudStorage/Box-Box", @"Library/CloudStorage/ProtonDrive-alex@proton.me-folder", @"Library/CloudStorage/Dropbox", @"Library/CloudStorage/NewCloud-alex", @"MEGA"]) folder(f);
    Write(@"cloudy home/Library/CloudStorage/.DS_Store", @"x");
    symlink([home stringByAppendingPathComponent:@"Library/CloudStorage/GoogleDrive-alex@example.com"].fileSystemRepresentation, [home stringByAppendingPathComponent:@"Google Drive"].fileSystemRepresentation);
    symlink([home stringByAppendingPathComponent:@"Library/CloudStorage/Dropbox"].fileSystemRepresentation, [home stringByAppendingPathComponent:@"Dropbox"].fileSystemRepresentation);
    NSArray<NSString *> *expected = @[@"iCloud Drive", @"Google Drive", @"OneDrive", @"OneDrive, Example", @"SharePoint", @"Dropbox", @"Box", @"MEGA", @"NewCloud", @"Proton Drive"];
    EQUAL(CloudTitles(home, nil, nil), expected);
    NSArray<MGCloud *> *all = [MGClouds cloudsIn:home added:nil disks:nil];
    CHECK([all[1].account isEqualToString:@"alex@example.com"] && !all[2].account && [all[3].account isEqualToString:@"Example"]);
    for (MGCloud *c in all) CHECK(c.free == -1 && c.size == -1);   // never the space of this Mac

    folder(@"Library/CloudStorage/GoogleDrive-kim@example.com"); folder(@"Library/CloudStorage/GoogleDrive-kim@example.org");
    EQUAL(([CloudTitles(home, nil, nil) subarrayWithRange:NSMakeRange(1, 3)]), (@[@"Google Drive, alex@…", @"Google Drive, kim@example.com", @"Google Drive, kim@example.org"]));

    // Folders that were moved, from the settings of the programs.
    NSString *other = P(@"another disk");
    for (NSString *f in @[@"Dropbox (Example)", @"Wspólne pliki", @"own", @"mega-firm"]) MakeFolder([@"another disk" stringByAppendingPathComponent:f]);
    folder(@".dropbox");
    [[NSJSONSerialization dataWithJSONObject:@{ @"personal": @{ @"path": [home stringByAppendingPathComponent:@"Dropbox"], @"is_team": @NO }, @"business": @{ @"path": [other stringByAppendingPathComponent:@"Dropbox (Example)"] } } options:0 error:nil]
        writeToFile:[home stringByAppendingPathComponent:@".dropbox/info.json"] atomically:NO];
    folder(@"Library/Preferences/Nextcloud"); folder(@"Library/Preferences/ownCloud");
    NSString *config = [home stringByAppendingPathComponent:@"Library/Preferences/Nextcloud/nextcloud.cfg"];
    [[NSString stringWithFormat:@"[General]\n0\\Folders\\1\\localPath=/wrong\n[Accounts]\n0\\Folders\\1\\localPath=\"%@/Wsp\\xf3lne pliki/\"\n0\\url=https://cloud.example.com\n0\\Folders\\2\\localPath=relative\n0\\Folders\\3\\localPath=/not/there\n0\\dav_user=secret\n", other] writeToFile:config atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [[NSString stringWithFormat:@"[Accounts]\n1\\FoldersWithPlaceholders\\1\\localPath=%@/own\n", other] writeToFile:[home stringByAppendingPathComponent:@"Library/Preferences/ownCloud/owncloud.cfg"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    NSArray<NSString *> *titles = CloudTitles(home, nil, nil);
    CHECK([titles containsObject:@"Dropbox"] && [titles containsObject:@"Dropbox, Dropbox (Example)"] && [titles containsObject:@"Nextcloud"] && [titles containsObject:@"ownCloud"] && titles.count == 15);
    for (MGCloud *c in [MGClouds cloudsIn:home added:nil disks:nil]) if ([c.service isEqualToString:@"Nextcloud"]) CHECK([c.account isEqualToString:@"cloud.example.com"] && [c.path.lastPathComponent isEqualToString:@"Wspólne pliki"]);
    // Damaged and too large settings: as if they were not there.
    [@"{\"personal\": [" writeToFile:[home stringByAppendingPathComponent:@".dropbox/info.json"] atomically:NO encoding:NSUTF8StringEncoding error:nil];
    [[NSMutableData dataWithLength:2 << 20] writeToFile:config atomically:NO];
    titles = CloudTitles(home, nil, nil);
    CHECK([titles containsObject:@"Dropbox"] && ![titles containsObject:@"Nextcloud"] && titles.count == 13);

    // Added by hand, and a disk that is the account itself.
    NSArray *added = @[@{ @"path": [other stringByAppendingPathComponent:@"mega-firm"], @"service": @"MEGA" }, @{ @"path": [home stringByAppendingPathComponent:@"MEGA"], @"service": @"MEGA" }, @{ @"path": @"/not/there", @"service": @"Box" }, @{ @"bad": @1 }];
    titles = CloudTitles(home, added, nil);
    CHECK([titles containsObject:@"MEGA"] && [titles containsObject:@"MEGA, mega-firm"] && titles.count == 14);
    MakeFolder(@"pCloud Drive");
    NSDictionary *mac = @{ @"path": @"/", @"kind": @"apfs", @"size": @1000, @"free": @300 };
    for (int i = 0; i < 2; i++) {
        NSArray *disks = @[mac, @{ @"path": P(@"pCloud Drive"), @"kind": @"pcloudfs", @"size": i ? @1000 : @500, @"free": @12 }];
        for (MGCloud *c in [MGClouds cloudsIn:home added:nil disks:disks]) if (c.isDisk) CHECK([c.title isEqualToString:@"pCloud"] && (i ? c.size == -1 && c.free == -1 : c.size == 500 && c.free == 12));
    }
    // The other name that the program of MEGA gives its folder.
    for (NSString *f in @[@"MEGAsync", @"MEGASync"]) {
        MakeFolder([@"mega home" stringByAppendingPathComponent:f]);
        EQUAL(CloudTitles(P(@"mega home"), nil, nil), (@[@"MEGA"]));
        CHECK([[MGClouds serviceOf:f] isEqualToString:@"MEGA"]);
        [NSFileManager.defaultManager removeItemAtPath:[P(@"mega home") stringByAppendingPathComponent:f] error:nil];
    }
    CHECK([NSSet setWithArray:MGClouds.services].count == MGClouds.services.count && MGClouds.services.count == 11);
    // Their programs are here, but not their folders.
    NSString *programs = P(@"Programs");
    CHECK(![MGClouds lostIn:@[] programs:@[programs]].count);
    MakeFolder(@"Programs/MEGAsync.app"); MakeFolder(@"Programs/pCloud Drive.app");
    EQUAL(([MGClouds lostIn:@[] programs:@[@"/not/there", programs]]), (@[@"MEGA", @"pCloud"]));
    EQUAL(([MGClouds lostIn:[MGClouds cloudsIn:home added:nil disks:nil] programs:@[programs]]), (@[@"pCloud"]));
    CHECK([MGClouds freeIn:@"53492861764 bytes of quota remaining in personal account\n"] == 53492861764 && [MGClouds freeIn:@"error"] == -1 && [MGClouds freeIn:nil] == -1);
    CHECK([[MGClouds serviceOf:@"mega-firma"] isEqualToString:@"MEGA"] && [[MGClouds serviceOf:@"pCloudDrive"] isEqualToString:@"pCloud"] && [[MGClouds serviceOf:@"OneDrive - Example"] isEqualToString:@"OneDrive"] && ![MGClouds serviceOf:@"boxes"] && ![MGClouds serviceOf:@"Megabytes"]);
}

#pragma mark Copying with new names, a pattern and an answer for each file

static MGJob *Start(MGCopyOrder *o) {
    __block BOOL over = NO;
    MGJob *job = [o start:^(MGJob *j) { over = YES; }];
    while (!over) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return job;
}
static BOOL Back(MGJob *job) {
    __block BOOL over = NO, good = NO;
    [MGTransfer perform:job.action undo:YES completion:^(MGJob *j, MGAction *done, MGAction *failed) { over = YES; good = !failed.steps.count; }];
    while (!over) [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
    return good;
}
/// Everything below a folder: "a/b.txt=words".
static NSArray<NSString *> *Below(NSString *folder) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:P(folder)]) {
        NSString *path = [folder stringByAppendingPathComponent:f];
        [all addObject:[MGFileOps isFolder:P(path)] ? [f stringByAppendingString:@"/"] : [NSString stringWithFormat:@"%@=%@", f, Read(path)]];
    }
    return [all sortedArrayUsingSelector:@selector(compare:)];
}

static void TestOrders(void) {

    MGCopyOrder *(^order)(NSArray *, NSString *, BOOL) = ^(NSArray *names, NSString *to, BOOL move) {
        NSMutableArray *paths = [NSMutableArray array];
        for (NSString *n in names) [paths addObject:P(n)];
        return [MGCopyOrder paths:paths to:P(to) move:move];
    };
    for (NSString *f in @[@"o/a.jpg", @"o/b.jpg", @"o/c.txt", @"o/Trip/1.jpg", @"o/Trip/notes.txt", @"o/Trip/deep/2.jpg", @"o/Trip/words/w.txt"]) Write(f, f.lastPathComponent);
    MakeFolder(@"o/Trip/empty");
    NSArray *before = Below(@"o");

    // A new folder, new names, and all of it back with one Undo.
    MGCopyOrder *o = order(@[@"o/a.jpg", @"o/b.jpg"], @"oo/2026/Crete", NO);
    o.names = [MGNewNames from:@"Crete [C]" names:@[@"a.jpg", @"b.jpg"] folders:nil];
    EQUAL([o clashes:9 cancelled:nil error:nil], @[]);
    MGJob *job = Start(o);
    EQUAL(Below(@"oo"), (@[@"2026/", @"2026/Crete/", @"2026/Crete/Crete 01.jpg=a.jpg", @"2026/Crete/Crete 02.jpg=b.jpg"]));
    Write(@"oo/2026/mine.txt", @"mine");
    CHECK(Back(job));
    EQUAL(Below(@"oo"), (@[@"2026/", @"2026/mine.txt=mine"]));   // what is not ours keeps its folder

    // Only some files: their folders come with them, others do not.
    o = order(@[@"o/Trip", @"o/a.jpg", @"o/c.txt"], @"only", NO);
    o.only = [MGPattern of:@"*.jpg" part:NO];
    NSUInteger files; int64_t bytes;
    CHECK([o count:&files bytes:&bytes cancelled:nil] && files == 3 && bytes == 5 + 5 + 5);
    CHECK(![o count:&files bytes:&bytes cancelled:^BOOL { return YES; }]);
    [o clashes:9 cancelled:nil error:nil];
    job = Start(o);
    EQUAL(Below(@"only"), (@[@"Trip/", @"Trip/1.jpg=1.jpg", @"Trip/deep/", @"Trip/deep/2.jpg=2.jpg", @"a.jpg=a.jpg"]));
    CHECK(job.state == MGJobDone && job.doneBytes == 15 && job.totalFiles == 3, "%lld", job.doneBytes);
    CHECK(Back(job) && ![MGFileOps exists:P(@"only")]);
    // Moved: what does not fit stays, with its folders.
    o = order(@[@"o/Trip"], @"moved", YES);
    o.only = [MGPattern of:@"*.jpg" part:NO];
    [o clashes:9 cancelled:nil error:nil];
    job = Start(o);
    EQUAL(Below(@"moved"), (@[@"Trip/", @"Trip/1.jpg=1.jpg", @"Trip/deep/", @"Trip/deep/2.jpg=2.jpg"]));
    EQUAL(Below(@"o/Trip"), (@[@"deep/", @"empty/", @"notes.txt=notes.txt", @"words/", @"words/w.txt=w.txt"]));
    CHECK(Back(job) && ![MGFileOps exists:P(@"moved")]);
    EQUAL(Below(@"o"), before);

    // One answer for each file. Folders become one without a question.
    for (NSNumber *move in @[@NO, @YES]) {
        NSString *s = [@"ans" stringByAppendingString:move.stringValue], *(^in)(NSString *) = ^(NSString *name) { return [s stringByAppendingPathComponent:name]; };
        for (NSString *n in @[@"r", @"k", @"s", @"late", @"free", @"in/r", @"in/k", @"mix", @"older", @"newer"]) Write(in([@"from/T" stringByAppendingPathComponent:n]), @"new");
        for (NSString *n in @[@"r", @"k", @"s", @"in/r", @"in/k", @"mix/inside", @"older", @"newer"]) Write(in([@"to/T" stringByAppendingPathComponent:n]), @"old");
        SetDate(in(@"to/T/older"), 1000000000); SetDate(in(@"from/T/newer"), 1000000000);
        NSArray *source = Below(in(@"from")), *target = Below(in(@"to"));
        o = order(@[in(@"from/T")], in(@"to"), move.boolValue);
        NSArray<NSArray<MGItem *> *> *all = [o clashes:3 cancelled:nil error:nil];
        CHECK(all.count == 3 && o.count == 8, "%lu of %lu", all.count, o.count);
        CHECK(![o clashes:99 cancelled:^BOOL { return YES; } error:nil]);
        [o clashes:99 cancelled:nil error:nil];
        NSString *(^key)(NSString *) = ^(NSString *n) { return [MGCopyOrder keyOf:P(in([@"to/T" stringByAppendingPathComponent:n]))]; };
        o.conflict = MGConflictReplaceOlder;
        o.answers = @{ key(@"r"): @(MGConflictReplace), key(@"in/r"): @(MGConflictReplace), key(@"k"): @(MGConflictKeepBoth), key(@"in/k"): @(MGConflictKeepBoth), key(@"s"): @(MGConflictSkip) };
        Write(in(@"to/T/late"), @"appeared");   // after the answer
        job = Start(o);
        CHECK(job.state == MGJobDone, "%s", job.detail.UTF8String);
        EQUAL(o.late, @[@"late"]);
        EQUAL(Below(in(@"to/T")), (@[@"free=new", @"in/", @"in/k (1)=new", @"in/k=old", @"in/r=new", @"k (1)=new", @"k=old", @"late (1)=new", @"late=appeared",
                                     @"mix (1)=new", @"mix/", @"mix/inside=old", @"newer=old", @"older=new", @"r=new", @"s=old"]));
        EQUAL(Below(in(@"from")), move.boolValue ? (@[@"T/", @"T/newer=new", @"T/s=new"]) : source);
        CHECK(Back(job));
        unlink(P(in(@"to/T/late")).fileSystemRepresentation);
        EQUAL(Below(in(@"to")), target);
        EQUAL(Below(in(@"from")), source);
    }
    // A pattern asks only about files that travel, and the answer for all leaves files that appeared alone.
    Write(@"pp/from/D/x.jpg", @"new"); Write(@"pp/from/D/x.txt", @"new"); Write(@"pp/to/D/x.jpg", @"old"); Write(@"pp/to/D/x.txt", @"old");
    o = order(@[@"pp/from/D"], @"pp/to", NO);
    o.only = [MGPattern of:@"*.jpg" part:NO];
    CHECK([o clashes:9 cancelled:nil error:nil].count == 1);
    o.conflict = MGConflictReplace;
    Start(o);
    EQUAL(Below(@"pp/to"), (@[@"D/", @"D/x.jpg=new", @"D/x.txt=old"]));
    // Other letters for the same place, and a name that is new only by its case.
    Write(@"cs/Photo.JPG", @"p");
    o = order(@[@"cs/Photo.JPG"], @"cs", YES);
    o.names = @[@"photo.jpg"];
    [o clashes:9 cancelled:nil error:nil];
    Start(o);
    EQUAL([NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"cs") error:nil], @[@"photo.jpg"]);
    // Another disk's rules, and the part of a path that is there.
    CHECK([MGCopyOrder problemWith:@"a/b" in:root] && ![MGCopyOrder problemWith:@"a?b" in:root] && [MGCopyOrder problemWith:@"" in:root]);
    EQUAL([MGCopyOrder standing:P(@"cs/none/deeper")], P(@"cs"));
    // Cancelled, unreadable or impossible: nothing is made up.
    o = order(@[@"cs/photo.jpg"], @"cs/photo.jpg/in", NO);
    [o clashes:9 cancelled:nil error:nil];
    CHECK(Start(o).state == MGJobFailed && [Read(@"cs/photo.jpg") isEqualToString:@"p"]);
    // Looking through many files takes no longer than it has to.
    for (int i = 0; i < 3000; i++) { Write([NSString stringWithFormat:@"many/from/M/%d", i], @"1"); Write([NSString stringWithFormat:@"many/to/M/%d", i], @"2"); }
    o = order(@[@"many/from/M"], @"many/to", NO);
    CFAbsoluteTime t = CFAbsoluteTimeGetCurrent();
    CHECK([o clashes:10000 cancelled:nil error:nil].count == 3000);
    printf("3 000 names that are taken: %.0f ms\n", (CFAbsoluteTimeGetCurrent() - t) * 1000);
}
