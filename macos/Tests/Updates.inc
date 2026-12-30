// Looking for new versions at two places and fetching them, with a server that fails in many ways. The key belongs to the test.

@interface MGUpdate ()
@property NSString *key;
- (void)checkAt:(NSArray<MGUpdatePlace *> *)places each:(void (^)(NSArray<MGUpdateOffer *> *))each then:(void (^)(NSError *))answer;
@end

static id SharedCases(NSString *name) { return [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:[@"build/" stringByAppendingString:name]] ?: NSData.data options:0 error:nil]; }

/// The cases that all three systems share.
static void TestUpdateCases(void) {
    NSArray<NSDictionary *> *lists = SharedCases(@"update-lists.json");
    NSDictionary *signatures = SharedCases(@"update-signatures.json");
    CHECK(lists.count == 8 && [signatures[@"cases"] count] == 10);
    MGUpdatePlace *place = [MGUpdatePlace server:@"https://example.org"];
    for (NSDictionary *c in lists) {
        MGRelease *r = [MGRelease newestIn:[NSJSONSerialization dataWithJSONObject:c[@"releases"] options:0 error:nil] after:c[@"installed"] at:place];
        NSString *wanted = [c[@"newest"][@"macos"] isEqual:NSNull.null] ? nil : c[@"newest"][@"macos"];
        CHECK(wanted ? r && MGCompareVersions(r.version, wanted) == NSOrderedSame : !r, @"%@: got %@, expected %@", c[@"name"], r.version, wanted);
        if (wanted) EQUAL(r.file.absoluteString, ([NSString stringWithFormat:@"https://example.org/%@/MarGibFiles-macOS.dmg", wanted]));
    }
    for (NSDictionary *c in signatures[@"cases"]) {
        NSData *(^data)(NSString *) = ^(NSString *key) { return [[NSData alloc] initWithBase64EncodedString:c[key] options:0]; };
        CHECK([MGUpdate file:data(@"file") hasSignature:data(@"signature") key:signatures[@"key"]] == [c[@"good"] boolValue], @"%@", c[@"name"]);
    }
}

static void TestUpdatePlaces(void) {
    NSString *language = MGLanguage.current;
    MGLanguage.current = @"en";
    TestUpdateCases();
    // Addresses are made here and always with three numbers, and nothing in a list becomes a part of them.
    MGUpdatePlace *own = [MGUpdatePlace server:@"https://example.org"];
    NSData *(^list)(NSArray *) = ^(NSArray *tags) {
        NSMutableArray *all = [NSMutableArray array];
        for (NSString *t in tags) [all addObject:@{ @"tag_name": t, @"html_url": @"https://evil.example/", @"assets": @[@{ @"name": @"MarGibFiles-macOS.dmg", @"browser_download_url": @"https://evil.example/a" }, @{ @"name": @"MarGibFiles-macOS.dmg.sig" }] }];
        return [NSJSONSerialization dataWithJSONObject:all options:0 error:nil];
    };
    MGRelease *r = [MGRelease newestIn:list(@[@"v3.6.0"]) after:@"3.5.1" at:own];
    EQUAL(r.version, @"3.6");
    EQUAL(r.file.absoluteString, @"https://example.org/3.6.0/MarGibFiles-macOS.dmg");
    EQUAL(r.signature.absoluteString, @"https://example.org/3.6.0/MarGibFiles-macOS.dmg.sig");
    EQUAL(r.page.absoluteString, @"https://files.margib.smallhost.pl/3.6.0/");
    for (NSString *bad in @[@"v3.6", @"3.6.0.1", @"v3.6.0\n", @"v3.6.0/..", @"../9.9.9", @"v99999.0.0", @"vv3.6.0", @"", @"v３.6.0"]) CHECK(![MGRelease newestIn:list(@[bad]) after:@"3.5.1" at:own], @"%@", bad);
    CHECK([MGRelease isList:list(@[])] && ![MGRelease isList:[@"<html>" dataUsingEncoding:NSUTF8StringEncoding]] && ![MGRelease isList:[@"{}" dataUsingEncoding:NSUTF8StringEncoding]] && ![MGRelease isList:nil]);
    // The higher one wins, and with equal ones the first place, while the other one is kept.
    MGRelease *a = [MGRelease newestIn:list(@[@"v3.6.0"]) after:@"3.5.1" at:own], *b = [MGRelease newestIn:list(@[@"v3.6.0"]) after:@"3.5.1" at:own], *c = [MGRelease newestIn:list(@[@"v3.10.0"]) after:@"3.5.1" at:own];
    CHECK(([MGRelease bestOf:@[a, b]] == a && a.spare == b && !b.spare && [MGRelease bestOf:@[b, c]] == c && !c.spare && ![MGRelease bestOf:@[]]));
    NSURL *(^url)(NSString *) = ^(NSString *text) { return [NSURL URLWithString:text]; };
    CHECK([MGUpdate mayFollow:url(@"https://b") from:url(@"https://a") after:4] && ![MGUpdate mayFollow:url(@"https://b") from:url(@"https://a") after:5]
          && ![MGUpdate mayFollow:url(@"http://b") from:url(@"https://a") after:0] && ![MGUpdate mayFollow:url(@"https://b") from:url(@"http://a.org") after:0]
          && [MGUpdate mayFollow:url(@"https://b.org") from:url(@"http://a") after:0] && [MGUpdate mayFollow:url(@"http://10.0.0.1") from:url(@"http://a") after:0] && ![MGUpdate mayFollow:url(@"http://b.org") from:url(@"http://a") after:0] && ![MGUpdate mayFollow:url(@"file:///etc") from:url(@"https://a") after:0]);
    // Three with the same version stand behind each other, and every new look forgets the old order.
    CHECK(([MGRelease bestOf:@[a, c, b]] == c && !c.spare));
    MGRelease *e = [MGRelease newestIn:list(@[@"v3.6.0"]) after:@"0" at:own];
    CHECK(([MGRelease bestOf:@[e, a, b]] == e && e.spare == a && a.spare == b && !b.spare));
    // An own server: what may be typed.
    NSDictionary *typed = @{ @" https://files.example.org/ ": @"https://files.example.org", @"https://a.org:8443/margib//": @"https://a.org:8443/margib", @"https://a.org/x/releases.json": @"https://a.org/x", @"HTTPS://a.org": @"HTTPS://a.org",
        @"http://nas": @"http://nas", @"http://nas:8080/files": @"http://nas:8080/files", @"http://my-nas.local/": @"http://my-nas.local", @"http://192.168.1.5": @"http://192.168.1.5", @"http://10.0.0.7:81/x": @"http://10.0.0.7:81/x",
        @"/Volumes/Nas/MarGib Files #1/": @"/Volumes/Nas/MarGib Files #1", @"/x/releases.json": @"/x",
        @"http://172.31.255.1": @"http://172.31.255.1", @"http://127.0.0.1:5": @"http://127.0.0.1:5", @"http://169.254.1.1": @"http://169.254.1.1", @"http://[::1]:80": @"http://[::1]:80", @"http://[fd12::1]": @"http://[fd12::1]", @"http://[fe80::1]": @"http://[fe80::1]" };
    for (NSString *t in typed) EQUAL([MGUpdatePlace proper:t], typed[t]);
    for (NSString *bad in @[@"", @"   ", @"files.example.org", @"https://", @"https:///x", @"ftp://nas", @"file:///tmp", @"http://example.org", @"http://nas.lan", @"http://local", @"http://172.32.0.1", @"http://192.169.1.1", @"http://11.0.0.1",
        @"http://[2001:db8::1]", @"http://2130706433", @"http://0x7f000001", @"http://8.8", @"http://nas.local.example.org", @"https://ola:secret@a.org", @"https://ola@a.org", @"https://a.org/?x=1", @"https://a.org/#x", @"https://a.org\nhttp://b", @"/", @"//", @"nas/files", @"~/files", @"file:///Volumes/nas", @"smb://nas/files"])
        CHECK(![MGUpdatePlace proper:bad] || [bad isEqualToString:@"http://local"], @"%@ → %@", bad, [MGUpdatePlace proper:bad]);
    MGRelease *copy = [MGRelease newestIn:list(@[@"v3.6.0"]) after:@"0" at:[MGUpdatePlace own:@"http://nas/x/"]];
    EQUAL(copy.file.absoluteString, @"http://nas/x/3.6.0/MarGibFiles-macOS.dmg");
    CHECK([copy.page.scheme isEqualToString:@"https"] && [copy.page.path isEqualToString:@"/3.6.0"]);
    // What the user has ticked.
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSDictionary *before = [d volatileDomainForName:NSArgumentDomain];
    NSArray *(^chosen)(id, id) = ^(id server, id gitHub) { [d setVolatileDomain:@{ @"updateFromServer": server, @"updateFromGitHub": gitHub } forName:NSArgumentDomain]; return [MGUpdatePlace.chosen valueForKeyPath:@"list.host"]; };
    CHECK(chosen(@YES, @NO).count == 1 && chosen(@NO, @NO).count == 0);
    EQUAL(chosen(@NO, @YES), @[@"api.github.com"]);
    EQUAL((chosen(@YES, @YES)[1]), @"api.github.com");
    [d setVolatileDomain:@{ @"updateFromServer": @YES, @"updateFromGitHub": @YES, @"updateFromOwnServer": @YES, @"updateOwnServer": @"http://nas" } forName:NSArgumentDomain];
    EQUAL([MGUpdatePlace.chosen valueForKeyPath:@"name"], (@[@"Own server", @"Author’s server", @"GitHub"]));
    EQUAL(MGUpdatePlace.chosen[0].list.absoluteString, @"http://nas/releases.json");

    BOOL python = ![MGProcess run:@"/usr/bin/env" arguments:@[@"python3", @"-c", @""] folder:nil input:nil].status;
    MGUpdate *update = [MGUpdate new];
    __block NSError *said;
    __block BOOL done;
    BOOL (^wait)(double) = ^(double seconds) { for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds]; !done && end.timeIntervalSinceNow > 0;) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]]; return done; };
    chosen(@NO, @NO);
    [update check:^(NSError *e) { said = e; done = YES; }];
    CHECK(done && [said.localizedDescription hasPrefix:@"No place is selected"] && update.state == MGUpdateNone);
    done = NO;
    [update checkAt:@[[MGUpdatePlace own:@"nas"]] each:nil then:^(NSError *e) { said = e; done = YES; }];
    CHECK(done && [said.localizedDescription hasPrefix:@"Enter an address"]);
    [d setVolatileDomain:before forName:NSArgumentDomain];
    if (!python) { printf("skipped: a server of new versions needs python3\n"); return; }

    NSString *site = P(@"site");
    SecKeyRef private = SecKeyCreateRandomKey((__bridge CFDictionaryRef)@{ (id)kSecAttrKeyType: (id)kSecAttrKeyTypeECSECPrimeRandom, (id)kSecAttrKeySizeInBits: @256 }, NULL), public = SecKeyCopyPublicKey(private);
    update.key = [(NSData *)CFBridgingRelease(SecKeyCopyExternalRepresentation(public, NULL)) base64EncodedStringWithOptions:0];
    void (^publish)(NSString *, NSArray *, NSString *, BOOL) = ^(NSString *place, NSArray<NSString *> *versions, NSString *image, BOOL genuine) {
        NSData *data = [image dataUsingEncoding:NSUTF8StringEncoding], *sign = CFBridgingRelease(SecKeyCreateSignature(private, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, (__bridge CFDataRef)(genuine ? data : NSData.data), NULL));
        for (NSString *v in versions) {
            NSString *folder = [NSString stringWithFormat:@"site/%@/%@", place, v];
            MakeFolder(folder);
            [data writeToFile:P([folder stringByAppendingString:@"/MarGibFiles-macOS.dmg"]) atomically:NO];
            [sign writeToFile:P([folder stringByAppendingString:@"/MarGibFiles-macOS.dmg.sig"]) atomically:NO];
        }
        MakeFolder([@"site/" stringByAppendingString:place]);
        [list([versions valueForKey:@"self"]) writeToFile:P([NSString stringWithFormat:@"site/%@/releases.json", place]) atomically:NO];
    };
    publish(@"good", @[@"9.0.0"], @"from the server", YES);
    publish(@"same", @[@"9.0.0"], @"from the other one", YES);
    publish(@"higher", @[@"9.0.1", @"9.0.0"], @"higher", YES);
    publish(@"foreign", @[@"9.0.0"], @"not from the author", NO);
    publish(@"half", @[@"9.0.0"], @"half", YES);
    publish(@"none", @[], @"", YES);
    publish(@"old", @[@"1.0.0"], @"old", YES);
    publish(@"hollow", @[@"9.0.0"], @"", YES);
    [NSFileManager.defaultManager removeItemAtPath:P(@"site/hollow/9.0.0") error:nil];
    NSTask *server = [NSTask new];
    NSPipe *out = [NSPipe pipe];
    server.executableURL = [NSURL fileURLWithPath:@"/usr/bin/env"];
    server.arguments = @[@"python3", @"Tests/update_server.py", site];
    server.standardOutput = out;
    CHECK([server launchAndReturnError:nil]);
    NSString *port = [[[NSString alloc] initWithData:out.fileHandleForReading.availableData encoding:NSUTF8StringEncoding] stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    MGUpdatePlace *(^at)(NSString *) = ^(NSString *place) { return [MGUpdatePlace server:[NSString stringWithFormat:@"http://127.0.0.1:%@/%@", port, place]]; };
    // Where the version was found, or what was said.
    NSString *(^look)(NSArray *, double) = ^NSString *(NSArray<NSString *> *places, double patience) {
        NSMutableArray *all = [NSMutableArray array];
        for (NSString *p in places) [all addObject:at(p)];
        done = NO; said = nil;
        [update checkAt:all each:nil then:^(NSError *e) { said = e; done = YES; }];
        if (!wait(patience)) return @"silence";
        if (said) return said.localizedDescription;
        return update.found ? [NSString stringWithFormat:@"%@ %@", update.found.version, update.found.file.pathComponents[1]] : @"-";
    };
    NSString *cannot = @"New versions cannot be checked now. Try again later.";
    EQUAL(look(@[@"good"], 5), @"9.0 good");
    CHECK(update.state == MGUpdateAvailable);
    EQUAL(look(@[@"none"], 5), @"-");
    CHECK(update.state == MGUpdateNone);
    EQUAL(look(@[@"good", @"same"], 5), @"9.0 good");
    CHECK([update.found.spare.file.path hasPrefix:@"/same/"]);
    CHECK(update.offers.count == 2 && update.offers[1].isNewer && !update.differ);
    EQUAL(look(@[@"good"], 5), @"9.0 good");
    CHECK(update.offers.count == 1);
    EQUAL(look(@[@"none", @"missing"], 5), @"-");
    CHECK(update.offers[0].answered && !update.offers[1].answered && !update.differ);
    // One place only, as the settings ask it.
    NSString *(^only)(NSString *) = ^NSString *(NSString *place) {
        done = NO;
        __block NSString *got;
        [update ask:[MGUpdatePlace own:at(place).list.absoluteString] then:^(MGRelease *newest, BOOL isList) { got = [NSString stringWithFormat:@"%@ %d", newest.version, isList]; done = YES; }];
        return wait(5) ? got : @"silence";
    };
    EQUAL(only(@"higher"), @"9.0.1 1");
    EQUAL(only(@"old"), @"1.0 1");
    EQUAL(only(@"none"), @"(null) 1");
    EQUAL(only(@"page"), @"(null) 0");
    CHECK(update.state == MGUpdateNone);
    EQUAL(look(@[@"good", @"higher"], 5), @"9.0.1 higher");
    CHECK(update.differ);
    EQUAL(look(@[@"page", @"same"], 5), @"9.0 same");
    EQUAL(look(@[@"missing", @"same"], 5), @"9.0 same");
    EQUAL(look(@[@"none", @"missing"], 5), @"-");   // one has answered
    for (NSString *bad in @[@"page", @"missing", @"endless"]) EQUAL(look(@[bad], 10), cannot);
    EQUAL(look(@[@"away"], 10), @"9.0 away");   // inside the local network plain http may lead on
    EQUAL(look(@[@"out"], 10), cannot);         // but not out of it
    EQUAL(look(@[@"none"], 5), @"-");
    CHECK(update.state == MGUpdateNone);
    EQUAL(look(@[@"good"], 5), @"9.0 good");
    EQUAL(look(@[@"page"], 5), cannot);
    CHECK(update.found && update.state == MGUpdateAvailable);   // no answer is no reason to forget
    NSDate *start = NSDate.date;
    __block int answers = 0;
    // Silent places, one of them with a byte now and then, at the same time as another question.
    [update checkAt:@[at(@"silent"), at(@"good")] each:nil then:^(NSError *e) { CHECK(!e); answers++; }];
    [update checkAt:@[at(@"drip")] each:nil then:^(NSError *e) { CHECK(e); answers++; }];
    for (; answers < 2 && -start.timeIntervalSinceNow < 25;) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    CHECK(answers == 2 && -start.timeIntervalSinceNow < 17, @"%d %.1f", answers, -start.timeIntervalSinceNow);

    NSString *(^take)(NSArray *) = ^NSString *(NSArray *places) {
        NSMutableArray *found = [NSMutableArray array];
        for (NSString *p in places) [found addObject:[MGRelease newestIn:list(@[@"9.0.0"]) after:@"3" at:at(p)]];
        done = NO;
        __block NSString *got;
        [update fetch:[MGRelease bestOf:found] then:^(NSData *image, MGRelease *from, NSError *e) { got = image ? [[NSString alloc] initWithData:image encoding:NSUTF8StringEncoding] : e.localizedDescription; done = YES; }];
        return wait(10) ? got : @"silence";
    };
    NSString *absent = @"The new version cannot be downloaded now. Try again later.", *foreign = @"The downloaded file is damaged or does not come from the author. Nothing was changed.";
    EQUAL(take(@[@"good"]), @"from the server");
    EQUAL(take(@[@"foreign"]), foreign);
    EQUAL(take(@[@"hollow", @"half", @"same"]), @"from the other one");
    EQUAL(take(@[@"foreign", @"hollow", @"half"]), foreign);
    for (NSString *bad in @[@"hollow", @"half", @"out"]) { EQUAL(take(@[bad]), absent); EQUAL(take(@[bad, @"same"]), @"from the other one"); }
    EQUAL(take(@[@"page"]), foreign);
    EQUAL(take(@[@"foreign", @"same"]), @"from the other one");
    EQUAL(take(@[@"foreign", @"hollow"]), foreign);
    EQUAL(take(@[@"hollow", @"foreign"]), foreign);
    // A folder instead of a server, also with odd names in its path.
    MGUpdatePlace *(^folder)(NSString *) = ^(NSString *name) { return [MGUpdatePlace own:P([@"site/" stringByAppendingString:name])]; };
    publish(@"on a disk #1 ż%20", @[@"9.0.0"], @"from a folder", YES);
    NSArray *shares = @[folder(@"on a disk #1 ż%20"), at(@"higher"), folder(@"nowhere")];
    NSMutableArray *steps = [NSMutableArray array];
    done = NO;
    [update checkAt:shares each:^(NSArray<MGUpdateOffer *> *offers) { [steps addObject:[[offers valueForKey:@"waiting"] componentsJoinedByString:@""]]; } then:^(NSError *e) { said = e; done = YES; }];
    CHECK(wait(5) && !said && steps.count == 4 && [steps[0] isEqual:@"111"] && [steps[3] isEqual:@"000"], @"%@", steps);
    CHECK([update.found.version isEqualToString:@"9.0.1"] && update.differ && !update.offers[2].answered);
    NSString *(^from)(MGRelease *) = ^NSString *(MGRelease *r) {
        done = NO;
        __block NSString *got;
        [update fetch:r then:^(NSData *image, MGRelease *where, NSError *e) { got = image ? [[NSString alloc] initWithData:image encoding:NSUTF8StringEncoding] : e.localizedDescription; done = YES; }];
        return wait(20) ? got : @"silence";
    };
    EQUAL(from(update.offers[0].newest), @"from a folder");   // the lower one, by choice
    [NSFileManager.defaultManager removeItemAtPath:P(@"site/on a disk #1 ż%20/9.0.0/MarGibFiles-macOS.dmg.sig") error:nil];
    EQUAL(from(update.offers[0].newest), absent);              // and never another version in its place
    // A disk that has gone: the reading hangs, and nothing else waits for it. A pipe without a writer would hang when opened; here it is refused.
    MakeFolder(@"site/pipe");
    mkfifo(P(@"site/pipe/releases.json").fileSystemRepresentation, 0600);
    done = NO;
    start = NSDate.date;
    [update ask:folder(@"pipe") then:^(MGRelease *newest, BOOL isList) { CHECK(!newest && !isList); done = YES; }];
    CHECK(wait(5) && -start.timeIntervalSinceNow < 2);
    dispatch_semaphore_t hang = dispatch_semaphore_create(0);
    dispatch_async([update valueForKey:@"files"], ^{ dispatch_semaphore_wait(hang, DISPATCH_TIME_FOREVER); });
    done = NO;
    start = NSDate.date;
    [update checkAt:@[folder(@"good"), at(@"good")] each:nil then:^(NSError *e) { said = e; done = YES; }];
    CHECK(wait(20) && !said && -start.timeIntervalSinceNow < 17.5 && [update.found.version isEqualToString:@"9.0"] && !update.offers[0].answered, @"%.1f", -start.timeIntervalSinceNow);
    dispatch_semaphore_signal(hang);
    done = NO;
    [update checkAt:@[folder(@"good")] each:nil then:^(NSError *e) { said = e; done = YES; }];
    CHECK(wait(5) && !said && update.offers[0].answered);
    // Nothing about the user or this version goes there.
    NSString *asked = Read(@"site/asked");
    for (NSString *line in [asked componentsSeparatedByString:@"\n"]) if (line.length) CHECK([line hasSuffix:@"|MarGibFiles|None"], @"%@", line);
    CHECK(![asked containsString:@MG_VERSION]);
    [server terminate];
    [server waitUntilExit];
    CFRelease(private);
    CFRelease(public);
    MGLanguage.current = language;
}
