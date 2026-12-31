// Websites: what was sent the last time, comparing, sending, earlier versions. Part of ServerTests.m; the servers are the test's own.

static MGWebLook *LookAt(MGWeb *w) {
    NSError *e;
    CHECK([MGWebSend recover:w error:&e], "%@", e);
    MGWebTree *here = [MGWebTree here:w cancelled:nil error:&e], *there = here ? [MGWebTree there:w seen:nil cancelled:nil error:&e] : nil;
    CHECK(here && there, "%@", e.localizedDescription);
    return there ? [MGWebLook at:w here:here there:there] : nil;
}
/// "a.txt:1 b.txt:6", without those that are the same.
static NSString *States(MGWebLook *look) {
    static const char *const names[] = { "sent", "send", "new", "deleted", "differs", "unchecked", "newer", "both", "deletedBoth", "gone", "goneBoth", "alike", "link", "there" };
    NSMutableArray *all = [NSMutableArray array];
    for (MGWebFile *f in look.files) [all addObject:[NSString stringWithFormat:@"%@:%s", f->path, names[f->state]]];
    return [all componentsJoinedByString:@" "];
}
static NSArray<MGWebTask *> *Tasks(MGWebLook *look, NSArray<NSString *> *paths) {
    NSMutableArray *all = [NSMutableArray array];
    for (MGWebFile *f in look.files) if (!paths || [paths containsObject:f->path]) [all addObject:[MGWebTask with:f]];
    return all;
}
static NSString *Problems(NSArray<MGWebTask *> *tasks) {
    NSMutableArray *all = [NSMutableArray array];
    for (MGWebTask *t in tasks) if (!t->done) [all addObject:[NSString stringWithFormat:@"%@ %d %@", t->file->path, t->trouble, t->error.localizedDescription]];
    return [all componentsJoinedByString:@"; "];
}
static NSArray<MGWebTask *> *SendAll(MGWeb *w, NSArray<NSString *> *paths) {
    NSArray<MGWebTask *> *tasks = Tasks(LookAt(w), paths);
    [MGWebSend send:tasks of:w job:[MGJob new] kind:MGWebByHand];
    return tasks;
}
static void Dated(NSString *path, NSString *text, time_t when) {
    Folder(path.stringByDeletingLastPathComponent);
    Put(path, text);
    utimes(path.fileSystemRepresentation, (struct timeval[2]){ { when, 0 }, { when, 0 } });
}
static MGWeb *Fresh(NSString *here, NSString *there) {
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"projects"];
    MGWeb *w = [MGWeb of:here and:there];
    return w;
}

static void TestWebRules(void) {
    MGWeb *w = [MGWeb of:@"/Users/alex/site/" and:@"server:abc/www/site"];
    for (NSString *p in @[@".env", @".env.local", @"a/.ENV", @"node_modules", @"b/.git", @"key.pem", @"x/id_rsa", @"._a", @"a~", @"a/.mg-0123456789abcdef.part"]) CHECK([w skips:p], "%@", p);
    for (NSString *p in @[@".htaccess", @".well-known", @"vendor", @"env", @"a/environment.js", @"party", @""]) CHECK(![w skips:p], "%@", p);
    CHECK([w skipsAnywhere:@"a/node_modules/b/c.js"] && ![w skips:@"a/node_modules/b/c.js"] && ![w skipsAnywhere:@"a/b/c.js"]);
    w.skipped = @[@"/build", @"*.log", @"/a/*.txt"];
    CHECK([w skips:@"build"] && ![w skips:@"x/build"] && [w skips:@"x/y.log"] && [w skips:@"a/b.txt"] && ![w skips:@"a/b/c.txt"] && ![w skips:@".env"]);
    CHECK([MGWeb isSecret:@".env.production"] && [MGWeb isSecret:@"a.pem"] && ![MGWeb isSecret:@"index.html"] && [MGWeb guardsSecrets:@"*.key"] && ![MGWeb guardsSecrets:@"*.tmp"]);
    CHECK([w.here isEqualToString:@"/Users/alex/site"] && [[w hereOf:@"a/b"] isEqualToString:@"/Users/alex/site/a/b"] && [[w thereOf:@"a"] isEqualToString:@"server:abc/www/site/a"] && [[w insideOf:@""] isEqualToString:@"/www/site"]);
    CHECK(w == [MGWeb of:@"/Users/alex/site" and:@"server:abc/www/site"] && w != [MGWeb of:@"/Users/alex/site" and:@"server:abc/www"]);

    CHECK([[MGWeb addressFrom:@" example.org/ "] isEqualToString:@"https://example.org"] && [[MGWeb addressFrom:@"http://example.org/a"] isEqualToString:@"http://example.org/a"]);
    for (NSString *bad in @[@"", @"ftp://example.org", @"file:///etc/passwd", @"javascript:alert(1)", @"https://", @"https://a:b@example.org"]) CHECK(![MGWeb addressFrom:bad], "%@", bad);
    CHECK(![w pageOf:@"a.html"]);
    w.address = @"example.org/shop";
    NSDictionary *pages = @{ @"a b/ż#1?.html": @"https://example.org/shop/a%20b/%C5%BC%231%3F.html", @"posts/index.php": @"https://example.org/shop/posts/", @"index.html": @"https://example.org/shop/", @"style.css": @"https://example.org/shop/", @"": @"https://example.org/shop/" };
    for (NSString *p in pages) CHECK([[w pageOf:p].absoluteString isEqualToString:pages[p]], "%@: %@", p, [w pageOf:p]);

    // In the list of projects, next to entries that this knows nothing about.
    [NSUserDefaults.standardUserDefaults setObject:@[@{ @"kind": @"git", @"path": @"/a", @"name": @"a" }, @{ @"kind": @"later", @"x": @1 }, @{ @"kind": @"site", @"path": @3 }, @"odd"] forKey:@"projects"];
    CHECK(!MGWeb.all.count && !w.isSaved);
    w.name = @"Shop"; w.atOnce = YES;
    [w save]; [w save];
    MGWeb *inner = [MGWeb of:@"/Users/alex/site/blog" and:@"server:abc/www/blog"];
    [inner save];
    CHECK(MGWeb.all.count == 2 && [NSUserDefaults.standardUserDefaults arrayForKey:@"projects"].count == 6 && w.isSaved);
    NSString *rest;
    CHECK([MGWeb at:@"/Users/alex/site/img/a.png" relative:&rest] == w && [rest isEqualToString:@"img/a.png"]);
    CHECK([MGWeb at:@"/Users/alex/site/blog/x" relative:&rest] == inner && [rest isEqualToString:@"x"]);
    CHECK([MGWeb at:@"server:abc/www/site" relative:&rest] == w && [rest isEqualToString:@""] && ![MGWeb at:@"/Users/alex/sites" relative:nil] && ![MGWeb at:@"server:abc/www" relative:nil]);
    [inner forget];
    CHECK(MGWeb.all.count == 1 && [NSUserDefaults.standardUserDefaults arrayForKey:@"projects"].count == 5);
    [w forget];

    // The record: what was written half is passed over, and nothing else is lost.
    NSString *file = In(root, @"rules/record");
    MGWebRecord *r = [[MGWebRecord alloc] initWithFile:file];
    MGWebEntry *(^entry)(int64_t) = ^(int64_t n) { MGWebEntry *e = [MGWebEntry new]; e->size = n; e->time = INT64_MAX - n; e->thereSize = n; e->thereTime = 1; e->mode = 0644; e->when = 2; e->sum = @"abc"; return e; };
    for (int i = 0; i < 300; i++) [r set:entry(i) at:[NSString stringWithFormat:@"a/%d \"\n", i % 50]];
    [r set:entry(7) at:@"z\u0307.html"];   // two signs
    [r set:nil at:@"a/3 \"\n"];
    [r began:@"b" entry:entry(9)]; [r began:@"c" entry:entry(9)]; [r ended:@"c"];
    for (int turn = 0; turn < 3; turn++) {
        if (turn == 1) { NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:file]; [h seekToEndOfFile]; [h writeData:[@"[\"half\",1,2" dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile]; }
        r = [[MGWebRecord alloc] initWithFile:file];
        CHECK(r.count == 50 && [r at:@"a/4 \"\n"]->size == 254 && [r at:@"a/4 \"\n"]->time == INT64_MAX - 254 && ![r at:@"a/3 \"\n"] && [r at:@"ż.html"]->size == 7 && r.begun.count == 1 && r.begun[@"b"]->size == 9 && ![r at:@"half"], "%d %lu", turn, r.count);
    }
    [r set:entry(1) at:@"after"];
    CHECK([[MGWebRecord alloc] initWithFile:file].count == 51);
    struct stat st;
    CHECK(!stat(file.fileSystemRepresentation, &st) && (st.st_mode & 0777) == 0600);

    MGItem *it = [MGRemote itemFromFacts:@"type=file;size=12;modify=20261228120000.123;UNIX.mode=0640;perm=r; a  b;c.txt" folder:@"/x"];
    CHECK([it->name isEqualToString:@"a  b;c.txt"] && it->size == 12 && it->modified == 1798459200 && it->mode == 0640, "%@ %ld", it->name, it->modified);
    CHECK([MGRemote itemFromFacts:@"Type=dir;Modify=20261228120000; css" folder:@"/x"]->isFolder);
    for (NSString *bad in @[@"type=cdir; .", @"type=pdir; ..", @"type=file;size=1; ../x", @"", @" ", @"nothing", @"type=file;size=1; "]) CHECK(![MGRemote itemFromFacts:bad folder:@"/x"], "%@", bad);
}

/// Every line of the table of states. `other` changes a file on the server as somebody else does.
static void TestWebStates(NSString *what, NSString *here, NSString *there, void (^other)(NSString *path, NSString *text), NSString *(^see)(NSString *path)) {
    MGWeb *w = Fresh(here, there);
    time_t old = time(NULL) - 86400 * 3;
    NSArray<NSString *> *names = @[@"same", @"here", @"there", @"both", @"goneHere", @"goneHereBoth", @"goneThere", @"goneThereBoth", @"goneTwice", @"touched"];
    for (NSString *n in names) Dated(In(here, [NSString stringWithFormat:@"%@.html", n]), @"first", old);
    Dated(In(here, @"css/zażółć 'a' #1%.css"), @"a{}", old);
    Dated(In(here, @"deep/er/x*.png"), @"png", old);
    Dated(In(here, @".env"), @"secret", old);
    Dated(In(here, @"node_modules/a/b.js"), @"no", old);
    NSArray<MGWebTask *> *sent = SendAll(w, nil);
    CHECK(sent.count == 12 && !Problems(sent).length, "%@: %@", what, Problems(sent));
    CHECK([see(@"css/zażółć 'a' #1%.css") isEqualToString:@"a{}"] && [see(@"deep/er/x*.png") isEqualToString:@"png"] && !see(@".env"));
    MGWebLook *look = LookAt(w);
    CHECK(!look.files.count && look.same == 12, "%@: %@", what, States(look));
    look = [MGWebLook at:w here:[MGWebTree here:w cancelled:nil error:nil] there:nil];
    CHECK(!look.files.count, "%@: %@", what, States(look));

    for (NSString *n in @[@"here", @"both", @"goneThereBoth"]) Put(In(here, [n stringByAppendingString:@".html"]), @"second one");
    for (NSString *n in @[@"there", @"both", @"goneHereBoth"]) other([n stringByAppendingString:@".html"], @"somebody else");
    for (NSString *n in @[@"goneHere", @"goneHereBoth", @"goneTwice"]) Gone(In(here, [n stringByAppendingString:@".html"]));
    for (NSString *n in @[@"goneThere", @"goneThereBoth", @"goneTwice"]) other([n stringByAppendingString:@".html"], nil);
    Put(In(here, @"touched.html"), @"first");
    Put(In(here, @"new.html"), @"new");
    other(@"onlyThere.html", @"upload");
    look = LookAt(w);
    NSString *all = @"both.html:both goneHere.html:deleted goneHereBoth.html:deletedBoth goneThere.html:gone goneThereBoth.html:goneBoth here.html:send new.html:new onlyThere.html:there there.html:newer";
    CHECK([States(look) isEqualToString:all], "%@: %@", what, States(look));
    CHECK(![w.record at:@"goneTwice.html"] && [look in:MGWebGroupSend].count == 3 && [look in:MGWebGroupBoth].count == 4);

    // Somebody else is a moment faster than the sending: nothing of theirs is lost.
    NSArray<MGWebTask *> *tasks = Tasks(look, @[@"here.html", @"new.html", @"goneHere.html"]);
    other(@"here.html", @"quick, and longer"); other(@"new.html", @"quick, too");
    MGWebTask *away = tasks[0];
    [MGWebSend send:[tasks subarrayWithRange:NSMakeRange(1, 2)] of:w job:[MGJob new] kind:MGWebByHand];
    CHECK(tasks[1]->trouble == MGWebChanged && tasks[2]->trouble == MGWebChanged && [see(@"here.html") isEqualToString:@"quick, and longer"] && [see(@"new.html") isEqualToString:@"quick, too"], "%@ %@", what, Problems(tasks));
    other(@"goneHere.html", @"quick, as well");
    [MGWebSend remove:@[away] of:w job:[MGJob new]];
    CHECK(away->trouble == MGWebChanged && [see(@"goneHere.html") isEqualToString:@"quick, as well"], "%@", what);

    // The user decides: mine goes there, and theirs is kept on this Mac.
    look = LookAt(w);
    tasks = Tasks(look, @[@"both.html", @"goneThereBoth.html"]);
    [MGWebSend send:tasks of:w job:[MGJob new] kind:MGWebByHand];
    CHECK(!Problems(tasks).length && [see(@"both.html") isEqualToString:@"second one"] && [see(@"goneThereBoth.html") isEqualToString:@"second one"], "%@: %@", what, Problems(tasks));
    MGWebKept *kept = [MGWebKept of:w];
    MGWebSending *last = kept.history.firstObject;
    MGWebChange *c;
    for (MGWebChange *x in last.changes) if ([x.path isEqualToString:@"both.html"]) c = x;
    CHECK(last.changes.count == 2 && [Text([kept fileOf:c.before]) isEqualToString:@"somebody else"] && [Text([kept fileOf:c.after]) isEqualToString:@"second one"], "%@", what);
    // And back again.
    look = LookAt(w);
    CHECK(![States(look) containsString:@"both.html:both"]);
    MGWebFile *f = [MGWebFile new];
    f->path = @"both.html"; f->entry = [w.record at:f->path];
    f->here = [MGWebTree fileAt:In(here, f->path)]; f->here->name = f->path;
    f->there = look.there.files[f->path];
    MGWebTask *back = [MGWebTask with:f];
    back->source = [kept fileOf:c.before];
    [MGWebSend send:@[back] of:w job:[MGJob new] kind:MGWebRestored];
    CHECK(back->done && [see(@"both.html") isEqualToString:@"somebody else"] && [Text(In(here, @"both.html")) isEqualToString:@"second one"], "%@ %@", what, back->error);
    CHECK([States(LookAt(w)) containsString:@"both.html:send"], "%@: %@", what, States(LookAt(w)));

    // Theirs comes here.
    look = LookAt(w);
    tasks = Tasks(look, @[@"there.html", @"onlyThere.html"]);
    [MGWebSend fetch:tasks of:w job:[MGJob new]];
    CHECK(!Problems(tasks).length && [Text(In(here, @"there.html")) isEqualToString:@"somebody else"] && [Text(In(here, @"onlyThere.html")) isEqualToString:@"upload"], "%@: %@", what, Problems(tasks));
    NSString *now = States(LookAt(w));
    CHECK(![now containsString:@"there.html"] && ![now containsString:@"onlyThere"], "%@: %@", what, now);
    // Changed here since somebody looked: stays.
    other(@"same.html", @"theirs again");
    tasks = Tasks(LookAt(w), @[@"same.html"]);
    Put(In(here, @"same.html"), @"mine, meanwhile");
    [MGWebSend fetch:tasks of:w job:[MGJob new]];
    CHECK(tasks.count == 1 && tasks[0]->trouble == MGWebChanged && [Text(In(here, @"same.html")) isEqualToString:@"mine, meanwhile"], "%@", what);

    // Deleting on the server, only when somebody wants it.
    tasks = Tasks(LookAt(w), @[@"goneHere.html"]);
    [MGWebSend remove:tasks of:w job:[MGJob new]];
    CHECK(!Problems(tasks).length && !see(@"goneHere.html") && [Text([kept fileOf:kept.history.firstObject.changes[0].before]) isEqualToString:@"quick, as well"] && ![w.record at:@"goneHere.html"], "%@: %@", what, Problems(tasks));

    // The folder of the project is gone, or empty: that means nothing for the server.
    NSString *aside = [here stringByAppendingString:@"-aside"];
    rename(here.fileSystemRepresentation, aside.fileSystemRepresentation);
    NSError *e;
    CHECK(![MGWebTree here:w cancelled:nil error:&e] && e, "%@", what);
    Folder(here);
    e = nil;
    CHECK(![MGWebTree here:w cancelled:nil error:&e] && e, "%@", what);
    rmdir(here.fileSystemRepresentation);
    rename(aside.fileSystemRepresentation, here.fileSystemRepresentation);

    // A record that was lost: small files are compared by what is in them.
    [NSFileManager.defaultManager removeItemAtPath:w.place error:nil];
    NSString *folder = MGWeb.folder;
    MGWeb.folder = [folder stringByAppendingString:@"-2"];
    w = Fresh(here, there);
    look = LookAt(w);
    NSUInteger before = look.unchecked.count;
    CHECK(before > 5 && [MGWebLook isLittle:look.unchecked] && [States(look) containsString:@"both.html:differs"], "%@: %@", what, States(look));
    [MGWebLook check:look.unchecked of:w job:[MGJob new]];
    look = LookAt(w);
    CHECK(!look.unchecked.count && w.record.count >= 5, "%@: %@", what, States(look));
    MGWeb.folder = folder;
}

static BOOL Till(BOOL (^good)(void), double seconds) {
    for (double end = Now() + seconds; !good();) { if (Now() > end) return NO; [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]]; }
    return YES;
}
static void Pass(double seconds) { Till(^BOOL { return NO; }, seconds); }

/// What is saved goes to the server by itself, and what looks like something else waits.
static void TestAtOnce(NSString *what, NSString *us, NSString *them, MGServerSpace *space) {
    Folder(us); Folder(them);
    MGWeb *w = Fresh(us, [space outside:them]);
    MGWebKeeper *k = [MGWebKeeper of:w];
    NSString *(^near)(NSString *) = ^(NSString *f) { return In(us, f); }, *(^see)(NSString *) = ^(NSString *f) { return Text(In(them, f)); };
    void (^compare)(void) = ^{ __block int done = 0; [k compare:YES then:^(NSError *e) { CHECK(!e, "%@ %@", what, e); done = 1; }]; CHECK(Till(^BOOL { return done; }, 20)); };
    for (int i = 0; i < 30; i++) Put(near([NSString stringWithFormat:@"p%d.html", i]), @"one");
    k.atOnce = YES;
    CHECK(!k.atOnce && k.refusal, "%@", what);
    compare();
    CHECK(k.up == 30 && [[k signOf:@"p3.html"] isEqualToString:@"↑"], "%@ %lu", what, k.up);
    k.atOnce = YES;
    CHECK(k.atOnce && Till(^BOOL { return k.pause == MGWebPauseSince; }, 5) && k.waiting == 30, "%@ %d %lu", what, k.pause, k.waiting);
    Pass(1.5);
    CHECK(!see(@"p0.html"), "%@", what);
    [k resume];
    CHECK(Till(^BOOL { return !k.up && !k.isSending; }, 20) && [see(@"p29.html") isEqualToString:@"one"] && !k.pause, "%@ %lu %d %@", what, k.up, k.pause, k.held);

    double start = Now();
    Put(near(@"p1.html"), @"two");
    CHECK(Till(^BOOL { return [see(@"p1.html") isEqualToString:@"two"]; }, 10), "%@", what);
    double took = Now() - start;
    if (!getenv("MG_QUIET")) printf("%s: saved to sent in %.2f s\n", what.UTF8String, took);
    CHECK(took < 2.5, "%@ %.2f", what, took);
    CHECK(Till(^BOOL { return !k.up && [k.lastSent isEqualToString:@"p1.html"]; }, 5), "%@", what);
    // As editors do it: another file takes the place, and new folders.
    Put(near(@"p2.html.tmp"), @"three"); rename(near(@"p2.html.tmp").fileSystemRepresentation, near(@"p2.html").fileSystemRepresentation);
    Folder(near(@"new/deep")); Put(near(@"new/deep/a.css"), @"a{}"); Put(near(@".env"), @"SECRET");
    CHECK(Till(^BOOL { return [see(@"p2.html") isEqualToString:@"three"] && [see(@"new/deep/a.css") isEqualToString:@"a{}"]; }, 10) && !see(@".env") && !see(@"p2.html.tmp"), "%@", what);
    // Only touched, or changed and back.
    Pass(1);
    NSUInteger sendings = [MGWebKept of:w].history.count;
    Put(near(@"p1.html"), @"two");
    Pass(1.5);
    CHECK([MGWebKept of:w].history.count == sendings && !k.up, "%@", what);

    // Files that are being written, while the whole folder is read again before and after the system has told of them: none goes until it is whole.
    static NSString *const whole = @"abcdef";
    NSUInteger parts = 0, rounds = getenv("MG_ROUNDS") ? atoi(getenv("MG_ROUNDS")) : 4;
    for (NSUInteger r = 0; r < rounds; r++) {
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        for (int i = 0; i < 15; i++) [names addObject:[NSString stringWithFormat:@"slow%lu-%d.txt", r, i]];
        for (NSString *name in names) {
            NSString *path = near(name);
            [NSThread detachNewThreadWithBlock:^{
                usleep(arc4random_uniform(300000));
                int fd = open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
                for (NSUInteger c = 0; c < whole.length; c++) { char letter = (char)[whole characterAtIndex:c]; write(fd, &letter, 1); if (c + 1 < whole.length) usleep(20000 + arc4random_uniform(380000)); }
                close(fd);
            }];
        }
        __block NSUInteger there = 0, broken = 0;
        __block double next = 0;
        CHECK(Till(^BOOL {
            if (Now() > next) { [MGWebKeeper awake]; next = Now() + arc4random_uniform(200) / 1000.0; }
            there = 0;
            for (NSString *name in names) { NSString *is = see(name); if (!is) continue; there++; if (![is isEqualToString:whole]) broken++; }
            return there == names.count || broken;
        }, 20) && !broken, "%@ round %lu: %lu there, %lu broken, %d", what, r, there, broken, k.pause);
        parts += broken;
        CHECK(Till(^BOOL { return !k.up && !k.isSending; }, 10), "%@", what);
        if (parts) break;
    }

    // Files go in groups. While the large ones before it are read, somebody begins to write the last one again.
    NSData *(^large)(void) = ^{ NSMutableData *d = [NSMutableData dataWithLength:18 << 20]; arc4random_buf(d.mutableBytes, 4096); return (NSData *)d; };
    for (NSUInteger r = 0; r < rounds; r++) {
        for (int i = 0; i < 3; i++) [large() writeToFile:near([NSString stringWithFormat:@"big%d.bin", i]) atomically:NO];
        NSString *path = near(@"z-last.txt");
        Put(path, whole);
        __block int done = 0;
        [NSThread detachNewThreadWithBlock:^{
            usleep(600000 + arc4random_uniform(250000));
            int fd = open(path.fileSystemRepresentation, O_WRONLY | O_TRUNC);
            for (NSUInteger c = 0; c < whole.length; c++) { char letter = (char)[whole characterAtIndex:c]; write(fd, &letter, 1); if (c + 1 < whole.length) usleep(400000); }
            close(fd);
            done = 1;
        }];
        __block NSString *broken;
        CHECK(Till(^BOOL {
            NSString *is = see(@"z-last.txt");
            if (is && ![is isEqualToString:whole]) broken = is;
            return broken || (done && !k.up && !k.isSending && is);
        }, 30) && !broken, "%@ round %lu: %@, up %lu, %d", what, r, broken, k.up, k.pause);
        if (broken) break;
    }
    for (NSString *f in @[@"big0.bin", @"big1.bin", @"big2.bin", @"z-last.txt"]) { Gone(near(f)); Gone(In(them, f)); }
    compare();

    // A file that is not the one that was seen stays here when it goes by itself; a click sends it as it is.
    for (int byHand = 0; byHand < 2; byHand++) {
        Folder(In(root, @"seen-here")); Folder(In(root, @"seen-there"));
        Put(In(root, @"seen-here/a.txt"), @"seen");
        MGWeb *other = Fresh(In(root, @"seen-here"), [space outside:In(root, @"seen-there")]);
        MGWebTask *t = [MGWebTask with:LookAt(other).files.firstObject];
        t->asSeen = !byHand;
        Put(In(root, @"seen-here/a.txt"), @"half");
        [MGWebSend send:@[t] of:other job:[MGJob new] kind:MGWebByItself];
        CHECK(byHand ? t->done && [Text(In(root, @"seen-there/a.txt")) isEqualToString:@"half"] : !t->done && t->trouble == MGWebChanged && !Text(In(root, @"seen-there/a.txt")), "%@ %d %@", what, byHand, t->error);
    }

    // Single files that look wrong stay, and the others go.
    Put(near(@"p3.html"), @""); Put(near(@"p4.html"), @"a\n<<<<<<< HEAD\nb"); Put(near(@"p5.html"), @"a <<<<<<< b");
    CHECK(Till(^BOOL { return [see(@"p5.html") isEqualToString:@"a <<<<<<< b"] && k.held.count == 2; }, 10), "%@ %@", what, k.held);
    CHECK([see(@"p3.html") isEqualToString:@"one"] && [see(@"p4.html") isEqualToString:@"one"] && [[k signOf:@"p3.html"] isEqualToString:@"!"] && !k.pause, "%@", what);
    Put(near(@"p3.html"), @"full"); Put(near(@"p4.html"), @"solved");
    CHECK(Till(^BOOL { return [see(@"p3.html") isEqualToString:@"full"] && [see(@"p4.html") isEqualToString:@"solved"] && !k.held.count; }, 10), "%@ %@", what, k.held);

    // Somebody else was there first.
    Dated(In(them, @"p6.html"), @"theirs", 1700000000);
    Put(near(@"p6.html"), @"mine");
    CHECK(Till(^BOOL { return k.odd == 1; }, 10) && [see(@"p6.html") isEqualToString:@"theirs"] && [[k signOf:@"p6.html"] isEqualToString:@"!"], "%@ %lu", what, k.odd);
    Put(near(@"p7.html"), @"goes on");
    CHECK(Till(^BOOL { return [see(@"p7.html") isEqualToString:@"goes on"]; }, 10), "%@", what);

    // Deleted here: nothing happens there.
    Gone(near(@"p8.html")); rename(near(@"p9.html").fileSystemRepresentation, near(@"moved.html").fileSystemRepresentation);
    CHECK(Till(^BOOL { return see(@"moved.html") != nil && k.up == 2; }, 10) && see(@"p8.html") && see(@"p9.html") && !k.waiting, "%@ %lu", what, k.up);

    // Many at once.
    for (int i = 0; i < 25; i++) Put(near([NSString stringWithFormat:@"many%d.txt", i]), @"m");
    CHECK(Till(^BOOL { return k.pause == MGWebPauseMany; }, 10) && !see(@"many0.txt"), "%@ %d", what, k.pause);
    [k resume];
    CHECK(Till(^BOOL { return see(@"many24.txt") && see(@"many0.txt") && !k.waiting && !k.isSending; }, 10) && !k.pause, "%@", what);
    // The same in a new folder, where some files are found by looking into it and the others are told by the system: none goes before all are counted.
    for (int r = 0; r < 10; r++) {
        NSString *new = [NSString stringWithFormat:@"new%d", r];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            mkdir(near(new).fileSystemRepresentation, 0755);
            for (int i = 0; i < 25; i++) { Put(near([NSString stringWithFormat:@"%@/p%d.html", new, i]), @"m"); if (r % 6) usleep(r % 6 * 1000); }
        });
        CHECK(Till(^BOOL { return k.pause == MGWebPauseMany; }, 10), "%@ round %d: %d", what, r, k.pause);
        Pass(1);
        NSUInteger there = [NSFileManager.defaultManager contentsOfDirectoryAtPath:In(them, new) error:nil].count;
        CHECK(!there && k.waiting == 25, "%@ round %d: %lu of a new folder went, %lu wait", what, r, there, k.waiting);
        Gone(near(new));
        CHECK(Till(^BOOL { return !k.pause && !k.waiting; }, 10), "%@ round %d: %d", what, r, k.pause);
    }
    // A folder that is ready elsewhere and moved in: the system tells only about the folder.
    for (int r = 0; r < 10; r++) {
        NSString *name = [NSString stringWithFormat:@"moved%d", r], *ready = [us stringByAppendingFormat:@"-ready%d", r];
        Folder(ready);
        for (int i = 0; i < 25; i++) {
            NSString *in = r % 2 ? [NSString stringWithFormat:@"a%d/b%d", i % 5, i % 2] : @"";
            if (in.length) Folder(In(ready, in));
            Put(In(ready, [in stringByAppendingPathComponent:[NSString stringWithFormat:@"p%d.html", i]]), @"m");
        }
        if (r % 4 > 1) Pass(1);   // older than the time in which a file has to be quiet
        CHECK(!rename(ready.fileSystemRepresentation, near(name).fileSystemRepresentation));
        BOOL stopped = Till(^BOOL { return k.pause == MGWebPauseMany; }, 10);
        Pass(1.5);
        NSUInteger there = 0;
        for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:In(them, name)]) there += [f hasSuffix:@".html"];
        CHECK(stopped && !there && k.waiting == 25, "%@ moved in, round %d: %d, %lu went, %lu wait", what, r, k.pause, there, k.waiting);
        Gone(near(name));
        CHECK(Till(^BOOL { return !k.pause && !k.waiting; }, 10), "%@ moved in, round %d: %d, %lu", what, r, k.pause, k.waiting);
    }

    // The cable is pulled in the middle of everything; what is there is always whole, and in the end it is the last one.
    __block NSUInteger half = 0;
    for (int round = 0; round < 12; round++) {
        for (int i = 10; i < 20; i++) Put(near([NSString stringWithFormat:@"p%d.html", i]), [@"" stringByPaddingToLength:300000 withString:[NSString stringWithFormat:@"%c", 'a' + round] startingAtIndex:0]);
        for (int n = 0; n < 8; n++) {
            Pass(0.1 + (round * 7 + n * 13) % 10 / 100.0);
            if (n % 3 == 1) Cut();
            for (int i = 10; i < 20; i++) { NSString *t = see([NSString stringWithFormat:@"p%d.html", i]); if (!t || (t.length != 3 && t.length != 300000)) half++; }
        }
    }
    CHECK(!half, "%@ %lu", what, half);
    CHECK(Till(^BOOL { return !k.waiting && !k.isSending; }, 60) && !k.held.count, "%@ %lu %d %@ %@", what, k.waiting, k.pause, k.held, k.problem);
    for (int i = 10; i < 20; i++) CHECK([see([NSString stringWithFormat:@"p%d.html", i]) hasPrefix:@"llll"], "%@ %d %.3s", what, i, see([NSString stringWithFormat:@"p%d.html", i]).UTF8String);
    compare();
    CHECK(k.odd == 1 && k.up == 2 && ![k.look in:MGWebGroupOnlyThere].count, "%@ %@", what, States(k.look));
    NSArray *there = [NSFileManager.defaultManager contentsOfDirectoryAtPath:them error:nil];
    CHECK(![[there componentsJoinedByString:@" "] containsString:@".mg-"], "%@ %@", what, there);

    // The user disconnects: nothing goes until somebody is back.
    [w.server disconnect];
    Put(near(@"p1.html"), @"later");
    CHECK(Till(^BOOL { return k.pause == MGWebPauseLeft; }, 10) && ![see(@"p1.html") isEqualToString:@"later"], "%@ %d", what, k.pause);
    __block int closed = 0;
    [k finish:^{ closed = 1; }];
    CHECK(Till(^BOOL { return closed; }, 10) && [see(@"p1.html") isEqualToString:@"later"], "%@ %d", what, k.pause);

    // The folder of the project is gone, and comes back.
    NSString *aside = [us stringByAppendingString:@"-off"];
    rename(us.fileSystemRepresentation, aside.fileSystemRepresentation);
    CHECK(Till(^BOOL { return k.pause == MGWebPauseFolder; }, 10), "%@ %d", what, k.pause);
    Pass(1);
    CHECK(see(@"p1.html") && see(@"p20.html"), "%@", what);
    rename(aside.fileSystemRepresentation, us.fileSystemRepresentation);
    CHECK(Till(^BOOL { return !k.pause; }, 15) && !k.waiting, "%@ %d", what, k.pause);
    Put(near(@"p1.html"), @"back");
    CHECK(Till(^BOOL { return [see(@"p1.html") isEqualToString:@"back"]; }, 10), "%@ %d", what, k.pause);
    // Taken away and made anew between two looks: the watch goes on with the new one.
    for (int i = 0; i < 2; i++) {
        NSString *word = [NSString stringWithFormat:@"anew %d", i];
        Gone(aside);
        rename(us.fileSystemRepresentation, aside.fileSystemRepresentation);
        copyfile(aside.fileSystemRepresentation, us.fileSystemRepresentation, NULL, COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE);
        if (i) Pass(2);
        Put(near(@"p1.html"), word);
        CHECK(Till(^BOOL { return [see(@"p1.html") isEqualToString:word]; }, 15), "%@ %d %d %@", what, i, k.pause, see(@"p1.html"));
    }
    Gone(aside);
    k.atOnce = NO;
    Put(near(@"p1.html"), @"off");
    CHECK(Till(^BOOL { return k.waiting == 1; }, 10), "%@", what);
    Pass(1.2);
    CHECK([see(@"p1.html") isEqualToString:@"anew 1"], "%@", what);
}

/// Branches, a stash and a conflict of Git change many things that nobody has written for the site.
static void TestAtOnceGit(NSString *us, NSString *them, MGServerSpace *space) {
    Folder(us); Folder(them);
    int (^git)(NSArray *) = ^int(NSArray *words) { return Run([@[@"/usr/bin/git", @"-C", us, @"-c", @"user.name=Alex", @"-c", @"user.email=alex@example.org", @"-c", @"commit.gpgsign=false", @"-c", @"core.hooksPath=/dev/null"] arrayByAddingObjectsFromArray:words]); };
    NSString *(^near)(NSString *) = ^(NSString *f) { return In(us, f); }, *(^see)(NSString *) = ^(NSString *f) { return Text(In(them, f)); };
    git(@[@"init", @"-q", @"-b", @"main"]);
    Put(near(@"a.html"), @"main\n"); Put(near(@"b.html"), @"b\n");
    git(@[@"add", @"."]); git(@[@"commit", @"-qm", @"one"]);
    git(@[@"switch", @"-qc", @"other"]); Put(near(@"a.html"), @"other\n"); git(@[@"commit", @"-qam", @"two"]); git(@[@"switch", @"-q", @"main"]);
    MGWeb *w = Fresh(us, [space outside:them]);
    MGWebKeeper *k = [MGWebKeeper of:w];
    __block int done = 0;
    [k compare:YES then:^(NSError *e) { done = 1; }];
    CHECK(Till(^BOOL { return done; }, 20));
    k.atOnce = YES;
    CHECK(Till(^BOOL { return k.pause == MGWebPauseSince; }, 5));
    [k resume];
    CHECK(Till(^BOOL { return !k.up && see(@"a.html") && !k.isSending; }, 10));
    // There and back again: nothing to do.
    git(@[@"switch", @"-q", @"other"]);
    CHECK(Till(^BOOL { return k.pause == MGWebPauseBranch; }, 10) && [k.before isEqualToString:@"main"] && [k.now isEqualToString:@"other"], "%d %@ %@", k.pause, k.before, k.now);
    Pass(1);
    CHECK([see(@"a.html") isEqualToString:@"main\n"]);
    git(@[@"switch", @"-q", @"main"]);
    CHECK(Till(^BOOL { return !k.pause && !k.up; }, 10), "%d", k.pause);
    // An own change goes, a stash waits.
    Put(near(@"b.html"), @"work\n");
    CHECK(Till(^BOOL { return [see(@"b.html") isEqualToString:@"work\n"]; }, 10), "%d", k.pause);
    Pass(0.5);
    git(@[@"stash", @"-q"]);
    CHECK(Till(^BOOL { return k.pause == MGWebPauseStash; }, 10), "%d", k.pause);
    Pass(1);
    CHECK([see(@"b.html") isEqualToString:@"work\n"]);
    git(@[@"stash", @"pop", @"-q"]);
    CHECK(Till(^BOOL { return !k.pause && !k.up; }, 10), "%d", k.pause);
    git(@[@"commit", @"-qam", @"three"]);
    // A conflict.
    Put(near(@"a.html"), @"mine\n");
    CHECK(Till(^BOOL { return [see(@"a.html") isEqualToString:@"mine\n"]; }, 10), "%d", k.pause);
    git(@[@"commit", @"-qam", @"four"]);
    Pass(0.5);
    git(@[@"merge", @"-q", @"other"]);
    CHECK(Till(^BOOL { return k.pause == MGWebPauseJoining; }, 10) && [see(@"a.html") isEqualToString:@"mine\n"], "%d", k.pause);
    git(@[@"merge", @"--abort"]);
    CHECK(Till(^BOOL { return !k.pause && !k.up; }, 10), "%d", k.pause);
    // While Git is at work, everything waits.
    Put(near(@".git/index.lock"), @"");
    Put(near(@"b.html"), @"locked\n");
    Pass(1.5);
    CHECK([see(@"b.html") isEqualToString:@"work\n"] && !k.pause);
    Gone(near(@".git/index.lock"));
    CHECK(Till(^BOOL { return [see(@"b.html") isEqualToString:@"locked\n"]; }, 10));
    k.atOnce = NO;
}

/// The program ended in the middle, a server that allows little, large files, and many of them.
static void TestWebOdds(NSString *us, NSString *them, MGServerSpace *space) {
    Folder(us); Folder(them);
    MGWeb *w = Fresh(us, [space outside:them]);
    NSString *(^near)(NSString *) = ^(NSString *f) { return In(us, f); }, *(^far)(NSString *) = ^(NSString *f) { return In(them, f); };
    for (NSString *f in @[@"a.html", @"b.html", @"c.html", @"d.html"]) Dated(near(f), @"one", 1700000000);
    CHECK(!Problems(SendAll(w, nil)).length);
    for (NSString *f in @[@"a.html", @"b.html", @"c.html"]) Dated(near(f), @"two", 1700001000);
    // a: replaced, and nobody noted it. b: the old one stepped aside. c: only a part. d: another date, the same content.
    NSArray *parts = @[@".mg-000000000000000a.part", @".mg-000000000000000b.part", @".mg-000000000000000c.part", @".mg-000000000000000d.part"];
    [@[@"a.html", @"b.html", @"c.html", @"d.html"] enumerateObjectsUsingBlock:^(NSString *f, NSUInteger i, BOOL *stop) {
        MGWebEntry *e = [MGWebEntry new];
        MGWebSide *s = [MGWebTree fileAt:near(f)];
        e->size = e->thereSize = s->size; e->time = s->time; e->thereTime = s->time / 1000000000; e->mode = 0644; e->sum = MGWebSum(near(f)); e->name = parts[i];
        [w.record began:f entry:e];
    }];
    Dated(far(@"a.html"), @"two", 1700001000);
    rename(far(@"b.html").fileSystemRepresentation, far(@".mg-000000000000000b.old").fileSystemRepresentation);
    Put(far(parts[1]), @"two"); Put(far(parts[2]), @"t");
    Dated(far(@"d.html"), @"one", 1700005000);
    MGWebLook *look = LookAt(w);
    CHECK([States(look) isEqualToString:@"b.html:send c.html:send"] && !w.record.begun.count, "%@", States(look));
    CHECK([Text(far(@"b.html")) isEqualToString:@"one"] && [NSFileManager.defaultManager contentsOfDirectoryAtPath:them error:nil].count == 4);

    // A folder where nobody may make a file: only straight into the one that is there, and only when the user agrees.
    chmod(them.fileSystemRepresentation, 0555);
    NSArray<MGWebTask *> *tasks = SendAll(w, @[@"b.html"]);
    CHECK(tasks[0]->trouble == MGWebUnsafe && [Text(far(@"b.html")) isEqualToString:@"one"], "%@", Problems(tasks));
    w.direct = YES;
    tasks = SendAll(w, @[@"b.html"]);
    CHECK(tasks[0]->done && [Text(far(@"b.html")) isEqualToString:@"two"], "%@", Problems(tasks));
    MGWebKept *kept = [MGWebKept of:w];
    CHECK([Text([kept fileOf:kept.history[0].changes[0].before]) isEqualToString:@"one"]);
    chmod(them.fileSystemRepresentation, 0755);
    w.direct = NO;

    // Too large to be kept: a question first.
    NSString *big = near(@"big.bin");
    Noise(big, 21 << 20);
    CHECK(!Problems(SendAll(w, @[@"big.bin"])).length && Same(big, far(@"big.bin")));
    Noise(big, 22 << 20);
    tasks = SendAll(w, @[@"big.bin"]);
    CHECK(tasks[0]->trouble == MGWebNoCopy && !Same(big, far(@"big.bin")));
    tasks[0]->withoutCopy = YES;
    [MGWebSend send:tasks of:w job:[MGJob new] kind:MGWebByHand];
    CHECK(tasks[0]->done && Same(big, far(@"big.bin")) && kept.history[0].changes[0].lost, "%@", Problems(tasks));
    Gone(big); Gone(far(@"big.bin"));

    // Links on both sides, and what must not be replaced.
    Folder(far(@"outside")); Put(far(@"outside/x.html"), @"x"); symlink("outside", far(@"linked").fileSystemRepresentation); symlink("d.html", far(@"alias.html").fileSystemRepresentation);
    Put(near(@"alias.html"), @"mine"); Folder(In(root, @"elsewhere")); Put(In(root, @"elsewhere/y.html"), @"y"); symlink(In(root, @"elsewhere").fileSystemRepresentation, near(@"away").fileSystemRepresentation);
    Put(far(@"Logo.png"), @"1"); Put(near(@"logo.png"), @"2");
    look = LookAt(w);
    NSString *now = States(look);
    CHECK([now containsString:@"alias.html:link"] && [now containsString:@"linked:link"] && ![now containsString:@"linked/"] && ![now containsString:@"away"] && look.here.links == 1 && look.there.links == 2, "%@ %lu %lu", now, look.here.links, look.there.links);
    tasks = Tasks(look, @[@"alias.html"]);
    [MGWebSend send:tasks of:w job:[MGJob new] kind:MGWebByHand];
    CHECK(!tasks[0]->done && [Text(far(@"d.html")) isEqualToString:@"one"]);
    // Without a folder on the server nothing is sent, and nothing counts as deleted.
    NSError *e;
    rename(them.fileSystemRepresentation, [them stringByAppendingString:@"-off"].fileSystemRepresentation);
    CHECK(![MGWebTree there:w seen:nil cancelled:nil error:&e] && e);
    tasks = Tasks([MGWebLook at:w here:[MGWebTree here:w cancelled:nil error:nil] there:nil], @[@"c.html", @"alias.html"]);
    [MGWebSend send:tasks of:w job:[MGJob new] kind:MGWebByHand];
    CHECK(tasks.count == 2 && !tasks[0]->done && !tasks[1]->done && ![NSFileManager.defaultManager fileExistsAtPath:them], "%@", Problems(tasks));
    rename([them stringByAppendingString:@"-off"].fileSystemRepresentation, them.fileSystemRepresentation);

    // Earlier versions do not grow for ever.
    int64_t size = kept.size;
    [kept clear];
    CHECK(!kept.history.count && kept.size <= size && [kept fileOf:[w.record at:@"b.html"]->sum], "%lld %lld", size, kept.size);

    // 20 000 files.
    NSString *many = [us stringByAppendingString:@"-many"], *there = [them stringByAppendingString:@"-many"];
    for (int d = 0; d < 200; d++) { NSString *f = [NSString stringWithFormat:@"d%d", d]; Folder(In(many, f)); for (int i = 0; i < 100; i++) Put(In(many, [NSString stringWithFormat:@"%@/f%d.html", f, i]), @"page"); }
    Folder(there);
    w = Fresh(many, [space outside:there]);
    double t = Now();
    tasks = SendAll(w, nil);
    double sent = Now() - t;
    CHECK(tasks.count == 20000 && !Problems(tasks).length, "%.300s", Problems(tasks).UTF8String);
    t = Now();
    look = LookAt(w);
    double looked = Now() - t;
    CHECK(look.same == 20000 && !look.files.count);
    t = Now();
    MGWebTree *here = [MGWebTree here:w cancelled:nil error:nil];
    look = [MGWebLook at:w here:here there:look.there];
    double alone = Now() - t;
    t = Now();
    MGWebRecord *again = [[MGWebRecord alloc] initWithFile:In(w.place, @"record")];
    CHECK(again.count == 20000);
    printf("20 000 files: sent in %.1f s, compared in %.2f s, only this Mac in %.3f s, the record read in %.3f s\n", sent, looked, alone, Now() - t);
}

static void TestWebs(int port) {
    MGServer.ask = ^(MGServer *s, MGQuestion *q) { Yes(q); };
    MGWeb.folder = In(root, @"sites");
    TestWebRules();

    NSString *us = In(root, @"web-here"), *them = In(root, @"web-there");
    Folder(us); Folder(them);
    MGServerSpace *space = [MGServerSpace of:[MGServer of:SiteOf(port)]];
    __block int moment = 0;
    TestWebStates(@"SFTP", us, [space outside:them], ^(NSString *path, NSString *text) {
        if (text) Dated(In(them, path), text, time(NULL) - 1000 + moment++); else Gone(In(them, path));
    }, ^(NSString *path) { return Text(In(them, path)); });

    if (atoi(getenv("MG_WEB") ?: "1") == 3) { TestAtOnce(@"SFTP", In(root, @"once-here"), In(root, @"once-there"), space); return; }
    if (atoi(getenv("MG_WEB") ?: "1") != 2) {
    TestAtOnce(@"SFTP", In(root, @"once-here"), In(root, @"once-there"), space);
    TestAtOnceGit(In(root, @"git-here"), In(root, @"git-there"), space);
    }

    TestWebOdds(In(root, @"odd-here"), In(root, @"odd-there"), space);

    // FTP servers with other clocks, with and without exact dates.
    for (NSString *clock in @[@"18000", @"-10800!", @"old18000"]) {
        NSTask *t = [NSTask new];
        NSPipe *said = [NSPipe pipe];
        t.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
        t.arguments = @[@"Tests/ftp_server.py"];
        t.environment = @{ @"MG_CLOCK": clock, @"PATH": @"/usr/bin:/bin" };
        t.standardOutput = said;
        [t launchAndReturnError:nil];
        MGSite *site = [MGSite new];
        site.host = @"127.0.0.1"; site.protocol = @"FTP"; site.user = @"user"; site.password = @"p\"a\\ss";
        site.port = [[NSString alloc] initWithData:said.fileHandleForReading.availableData encoding:NSUTF8StringEncoding].integerValue;
        MGServerSpace *far = [MGServerSpace of:[MGServer of:site]];
        NSString *mine = In(root, [@"web-" stringByAppendingString:clock]), *desk = In(root, @"desk.txt");
        Folder(mine);
        CHECK([far.server makeFolder:@"/www" error:nil], "%@", clock);
        TestWebStates([@"FTP " stringByAppendingString:clock], mine, [far outside:@"/www"], ^(NSString *path, NSString *text) {
            NSString *inside = [@"/www" stringByAppendingPathComponent:path];
            if (!text) { [far.server removeOne:[MGItem itemWithName:path directory:@"/www" folder:NO] error:nil]; return; }
            Put(desk, text);
            MGLoad *l = [MGLoad new];
            l->here = desk; l->there = inside;
            CHECK([far.server overwrite:l error:nil]);
        }, ^NSString *(NSString *path) {
            NSData *d = [far.server start:[@"/www" stringByAppendingPathComponent:path] length:1000 error:nil];
            return d.length ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding] : nil;
        });
        [far.server disconnect];
        [t terminate];
    }
    [NSUserDefaults.standardUserDefaults removeObjectForKey:@"projects"];
}
