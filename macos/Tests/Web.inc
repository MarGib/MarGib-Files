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
