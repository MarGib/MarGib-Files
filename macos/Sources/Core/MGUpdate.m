#import "MGUpdate.h"
#import "MGFileOps.h"
#import "MGLog.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import <Security/Security.h>
#import <arpa/inet.h>
#import <dlfcn.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/stdio.h>

/// The server of the author, without a slash at the end. An old address has to lead to the new one for at least a year.
#ifndef MG_UPDATE_SERVER
#define MG_UPDATE_SERVER "https://files.margib.smallhost.pl"
#endif
#define GITHUB_LIST "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30"
#define GITHUB_FILES "https://github.com/MarGib/MarGib-Files/releases/"
/// The public half of the key that signs every release. The private half is not in the repository.
#ifndef MG_UPDATE_KEY
#define MG_UPDATE_KEY "BO/UHpA3zQq5Cj11Z2KEImeP9E7VrfvXG/YB7ltEcgoWV2nc4gHgTtq3V0UT/VA1uPp/oyyK/7BzKbh2PXBSCLI="
#endif

static NSString *const FileName = @"MarGibFiles-macOS.dmg";
enum { Interval = 4 * 3600, Retry = 600, Patience = 15, LargestList = 8 << 20, LargestFile = 200 << 20, LargestSignature = 1 << 10, MostHops = 5, NotGenuine = 7101 };

NSComparisonResult MGCompareVersions(NSString *a, NSString *b) {
    NSArray<NSString *> *x = [a componentsSeparatedByString:@"."], *y = [b componentsSeparatedByString:@"."];
    for (NSUInteger i = 0; i < MAX(x.count, y.count); i++) {
        NSInteger p = i < x.count ? x[i].integerValue : 0, q = i < y.count ? y[i].integerValue : 0;
        if (p != q) return p < q ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}

@implementation MGUpdatePlace {
    @public NSString *_server, *_files;
    BOOL _isOwn;
}
+ (instancetype)server:(NSString *)address {
    MGUpdatePlace *p = [self new];
    p->_name = L(@"Author’s server");
    p->_server = address;
    p->_list = [NSURL URLWithString:[address stringByAppendingString:@"/releases.json"]];
    return p;
}
+ (instancetype)gitHub:(NSString *)list files:(NSString *)files {
    MGUpdatePlace *p = [self new];
    p->_name = @"GitHub";
    p->_files = files;
    p->_list = [NSURL URLWithString:list];
    return p;
}
+ (instancetype)own:(NSString *)address {
    NSString *proper = [self proper:address];
    MGUpdatePlace *p = !proper ? [self new] : [self server:[proper hasPrefix:@"/"] ? [NSURL fileURLWithPath:proper isDirectory:NO].absoluteString : proper];
    p->_name = L(@"Own server");
    p->_isOwn = YES;
    return p;
}

+ (BOOL)isLocal:(NSString *)host {
    host = [host.lowercaseString stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]];
    struct in_addr four;
    struct in6_addr six;
    if (inet_pton(AF_INET, host.UTF8String, &four) == 1) {
        uint32_t a = ntohl(four.s_addr);
        return a >> 24 == 10 || a >> 24 == 127 || a >> 20 == 0xAC1 || a >> 16 == 0xC0A8 || a >> 16 == 0xA9FE;
    }
    if (inet_pton(AF_INET6, [host componentsSeparatedByString:@"%"].firstObject.UTF8String, &six) == 1)
        return IN6_IS_ADDR_LOOPBACK(&six) || IN6_IS_ADDR_LINKLOCAL(&six) || (six.s6_addr[0] & 0xFE) == 0xFC;
    // A name of digits only, or a hexadecimal one, is another way to write the number of any computer.
    return [host rangeOfString:@"\\A(?!0x)(?=[a-z0-9_-]*[a-z])[a-z0-9_-]+(\\.local)?\\z" options:NSRegularExpressionSearch].length > 0;
}

+ (NSString *)proper:(NSString *)address {
    NSString *text = [address stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    BOOL folder = [text hasPrefix:@"/"];
    if (!folder && [text rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]].length) return nil;
    while ([text hasSuffix:@"/"]) text = [text substringToIndex:text.length - 1];
    if ([text hasSuffix:@"/releases.json"]) text = [text substringToIndex:text.length - @"/releases.json".length];
    while ([text hasSuffix:@"/"]) text = [text substringToIndex:text.length - 1];
    if (folder) return text.length ? text : nil;
    NSURLComponents *parts = [NSURLComponents componentsWithString:text];
    NSString *way = parts.scheme.lowercaseString;
    if (!parts.host.length || parts.user || parts.password || !([way isEqualToString:@"https"] || ([way isEqualToString:@"http"] && [self isLocal:parts.host]))) return nil;
    return [NSURL URLWithString:text] ? text : nil;
}
+ (NSArray<MGUpdatePlace *> *)chosen {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *all = [NSMutableArray array];
    if ([d boolForKey:@"updateFromOwnServer"]) [all addObject:[self own:[d stringForKey:@"updateOwnServer"]]];
    if ([d boolForKey:@"updateFromServer"]) [all addObject:[self server:@MG_UPDATE_SERVER]];
    if ([d boolForKey:@"updateFromGitHub"]) [all addObject:[self gitHub:@GITHUB_LIST files:@GITHUB_FILES]];
    return all;
}
@end

@implementation MGRelease

/// "v3.2.0" → "3.2.0"; nil for anything that is not three numbers. It becomes a part of an address.
static NSString *Version(id tag) {
    if (![tag isKindOfClass:NSString.class] || ![tag rangeOfString:@"\\Av?[0-9]{1,4}(\\.[0-9]{1,4}){2}\\z" options:NSRegularExpressionSearch].length) return nil;
    return [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
}
/// As people read it: "3.2.0" → "3.2".
static NSString *Short(NSString *version) { return [version hasSuffix:@".0"] ? [version substringToIndex:version.length - 2] : version; }

static NSURL *Address(id text, MGUpdatePlace *place) { return [text isKindOfClass:NSString.class] && [text hasPrefix:place->_files] ? [NSURL URLWithString:text] : nil; }

static NSArray *List(NSData *answer) {
    NSArray *all = answer ? [NSJSONSerialization JSONObjectWithData:answer options:0 error:nil] : nil;
    return [all isKindOfClass:NSArray.class] ? all : nil;
}
+ (BOOL)isList:(NSData *)answer { return List(answer) != nil; }

+ (MGRelease *)bestOf:(NSArray<MGRelease *> *)found {
    MGRelease *best;
    for (MGRelease *r in found) if (!best || MGCompareVersions(r.version, best.version) == NSOrderedDescending) best = r;
    [best standBefore:found];
    return best;
}

/// Those with the same version line up behind this one.
- (void)standBefore:(NSArray<MGRelease *> *)found {
    MGRelease *last = self;
    for (MGRelease *r in found) if (r != self && MGCompareVersions(r.version, _version) == NSOrderedSame) { last->_spare = r; last = r; }
    last->_spare = nil;
}

+ (MGRelease *)newestIn:(NSData *)answer after:(NSString *)version at:(MGUpdatePlace *)place {
    NSArray *all = List(answer);
    MGRelease *best;
    for (NSDictionary *one in all) {
        if (![one isKindOfClass:NSDictionary.class] || [one[@"draft"] isEqual:@YES] || [one[@"prerelease"] isEqual:@YES]) continue;
        NSString *number = Version(one[@"tag_name"]);
        if (!number || MGCompareVersions(number, best ? best.version : version) != NSOrderedDescending) continue;
        MGRelease *r = [MGRelease new];
        r->_version = Short(number);
        NSString *folder = place->_server ? [NSString stringWithFormat:@"%@/%@/", place->_server, number] : nil;
        NSURL *(^address)(NSDictionary *, NSString *) = ^(NSDictionary *file, NSString *name) { return folder ? [NSURL URLWithString:[folder stringByAppendingString:name]] : Address(file[@"browser_download_url"], place); };
        // The files may come from anywhere. What is new stands on the server of the author.
        r->_page = [NSURL URLWithString:[NSString stringWithFormat:@"%s/%@/", MG_UPDATE_SERVER, number]];
        NSArray *files = one[@"assets"];
        for (NSDictionary *f in [files isKindOfClass:NSArray.class] ? files : @[]) {
            if (![f isKindOfClass:NSDictionary.class]) continue;
            if ([f[@"name"] isEqual:FileName]) r->_file = address(f, FileName);
            if ([f[@"name"] isEqual:[FileName stringByAppendingString:@".sig"]]) r->_signature = address(f, f[@"name"]);
        }
        if (r.file && r.signature) best = r;
    }
    return best;
}
@end

@implementation MGUpdateOffer { @public MGUpdatePlace *_place; MGRelease *_newest; BOOL _waiting, _answered; }
- (BOOL)isNewer { return _newest && MGCompareVersions(_newest.version, @MG_VERSION) == NSOrderedDescending; }
@end

/// One question: what has come, how much may come, and who waits for it.
@interface MGUpdateAnswer : NSObject {
    @public
    NSMutableData *data;
    NSUInteger most, hops;
    BOOL refused;   // too large, or not found
    BOOL over;
    NSURLSessionTask *task;   // nil for a file in a folder
    void (^then)(NSData *data, BOOL refused);
    void (^grows)(double fraction);
}
@end
@implementation MGUpdateAnswer
- (void)end:(NSData *)all {
    if (over) return;
    over = YES;
    then(all, refused);
}
- (void)cancel { if (task) [task cancel]; else [self end:nil]; }
@end

@interface MGUpdate () <NSURLSessionDataDelegate>
@property NSString *key;
@end

@implementation MGUpdate {
    NSURLSession *_session, *_patient;   // the second one waits until the user has allowed the local network
    dispatch_queue_t _files;             // one after another: reading from a disk that has gone can hang for minutes
    NSMapTable<NSURLSessionTask *, MGUpdateAnswer *> *_answers;
    MGUpdateAnswer *_task;
    NSUInteger _choice;           // goes up when other places are chosen
    NSTimer *_timer, *_waiting;
    NSDate *_checked;
    BOOL (^_wanted)(void);
    NSString *_folder, *_fresh;   // the new application and the folder it is in
    NSUInteger _attempt;          // goes up with every cancel, so late answers are recognised
    BOOL _ending;
}

+ (MGUpdate *)shared {
    static MGUpdate *one;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ one = [self new]; });
    return one;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;   // no cookies, nothing on the disk
    c.timeoutIntervalForRequest = 30;
    c.HTTPShouldSetCookies = NO;
    c.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    _key = @MG_UPDATE_KEY;
    _answers = [NSMapTable strongToStrongObjectsMapTable];
    c.HTTPAdditionalHeaders = @{ @"User-Agent": @"MarGibFiles", @"Accept": @"application/vnd.github+json, */*" };
    _session = [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:NSOperationQueue.mainQueue];
    c.waitsForConnectivity = YES;
    _patient = [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:NSOperationQueue.mainQueue];
    _files = dispatch_queue_create("updates", DISPATCH_QUEUE_SERIAL);
    return self;
}

- (void)become:(MGUpdateState)state {
    _state = state;
    if (self.changed) self.changed();
}

#pragma mark Asking

- (MGUpdateAnswer *)ask:(NSURL *)address by:(NSURLSession *)session most:(NSUInteger)most grows:(void (^)(double))grows then:(void (^)(NSData *data, BOOL refused))then {
    MGUpdateAnswer *a = [MGUpdateAnswer new];
    a->data = [NSMutableData data];
    a->most = most;
    a->then = then;
    a->grows = grows;
    if (address.isFileURL) { [self read:address.path for:a]; return a; }
    a->task = [session dataTaskWithURL:address];
    [_answers setObject:a forKey:a->task];
    [a->task resume];
    return a;
}

/// A file in a folder, often on another computer. What is checked and installed later are the bytes that have come here.
- (void)read:(NSString *)path for:(MGUpdateAnswer *)a {
    __block NSDate *moved = NSDate.date;
    [NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(NSTimer *t) {
        if (!a->over && -moved.timeIntervalSinceNow > Patience) [a cancel];
        if (a->over) [t invalidate];
    }];
    dispatch_async(_files, ^{
        if (a->over) return;   // given up while it waited for the one before
        NSMutableData *all = [NSMutableData data];
        struct stat about = {0};
        int file = open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        BOOL good = file >= 0 && !fstat(file, &about) && S_ISREG(about.st_mode) && about.st_size <= (off_t)a->most;
        NSMutableData *part = [NSMutableData dataWithLength:1 << 20];
        while (good && !a->over) {
            ssize_t got = read(file, part.mutableBytes, part.length);
            if (got < 0 && errno == EINTR) continue;
            if (got <= 0) { good = !got && all.length == (NSUInteger)about.st_size; break; }
            [all appendBytes:part.bytes length:got];
            if (all.length > a->most) good = NO;
            double fraction = MIN(1, (double)all.length / MAX(1, about.st_size));
            dispatch_async(dispatch_get_main_queue(), ^{ moved = NSDate.date; if (a->grows && !a->over) a->grows(fraction); });
        }
        if (file >= 0) close(file);
        dispatch_async(dispatch_get_main_queue(), ^{ [a end:good ? all : nil]; });
    });
}

+ (BOOL)mayFollow:(NSURL *)to from:(NSURL *)from after:(NSUInteger)hops {
    NSString *way = to.scheme.lowercaseString;
    BOOL plain = [from.scheme.lowercaseString isEqualToString:@"http"] && [MGUpdatePlace isLocal:from.host];
    if (hops >= MostHops || !(plain || [from.scheme.lowercaseString isEqualToString:@"https"])) return NO;
    return [way isEqualToString:@"https"] || (plain && [way isEqualToString:@"http"] && [MGUpdatePlace isLocal:to.host]);
}

- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)r newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))go {
    MGUpdateAnswer *a = [_answers objectForKey:task];
    // Refused, the answer that wanted to lead elsewhere is the end of it, and it is not a 200.
    go(a && [MGUpdate mayFollow:request.URL from:r.URL after:a->hops++] ? request : nil);
}

- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)r completionHandler:(void (^)(NSURLSessionResponseDisposition))go {
    MGUpdateAnswer *a = [_answers objectForKey:task];
    NSInteger status = [r isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)r).statusCode : 200;
    if (a) a->refused = status != 200 || r.expectedContentLength > (int64_t)a->most;
    go(!a || a->refused ? NSURLSessionResponseCancel : NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    MGUpdateAnswer *a = [_answers objectForKey:task];
    if (!a) return;
    [a->data appendData:data];
    if (a->data.length > a->most) { a->refused = YES; [task cancel]; return; }
    int64_t total = task.response.expectedContentLength;
    if (a->grows) a->grows(total > 0 ? MIN(1, (double)a->data.length / total) : 0);
}

- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    MGUpdateAnswer *a = [_answers objectForKey:task];
    [_answers removeObjectForKey:task];
    [a end:error || a->refused ? nil : a->data];
}

#pragma mark Looking

- (void)startWhile:(BOOL (^)(void))wanted {
    _wanted = wanted;
    [_timer invalidate];
    // Often enough to notice soon that the Mac is online again; the places are only asked when it is time.
    _timer = [NSTimer scheduledTimerWithTimeInterval:Retry repeats:YES block:^(NSTimer *t) { [self checkIfDue]; }];
    _timer.tolerance = Retry / 5;
    [self checkIfDue];
}

- (void)checkIfDue {
    if (!_wanted || !_wanted() || !MGUpdatePlace.chosen.count || self.state > MGUpdateAvailable || (_checked && -_checked.timeIntervalSinceNow < Interval)) return;
    [self check:nil];
}

- (void)placesChanged {
    _choice++;
    _checked = nil;
    if (self.state > MGUpdateAvailable) return;   // already on its way, and signed
    _found = nil;
    _offers = nil;
    [self become:MGUpdateNone];
    [self checkIfDue];
}

- (BOOL)differ {
    NSMutableSet *versions = [NSMutableSet set];
    for (MGUpdateOffer *o in _offers) if (o.isNewer) [versions addObject:o.newest.version];
    return versions.count > 1;
}

- (void)check:(void (^)(NSError *))answer { [self checkEach:nil then:answer]; }
- (void)checkEach:(void (^)(NSArray<MGUpdateOffer *> *))each then:(void (^)(NSError *))answer { [self checkAt:MGUpdatePlace.chosen each:each then:answer]; }

- (void)ask:(MGUpdatePlace *)place then:(void (^)(MGRelease *, BOOL))then { [self ask:place by:_patient then:then]; }
- (void)ask:(MGUpdatePlace *)place by:(NSURLSession *)session then:(void (^)(MGRelease *, BOOL))then {
    if (!place.list) { then(nil, NO); return; }
    MGUpdateAnswer *task = [self ask:place.list by:session most:LargestList grows:nil then:^(NSData *data, BOOL refused) { then([MGRelease newestIn:data after:@"0" at:place], [MGRelease isList:data]); }];
    // One that sends a byte now and then would never count as silent.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, Patience * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [task cancel]; });
}

/// All places at once, so a silent one costs no more than the patience for one.
- (void)checkAt:(NSArray<MGUpdatePlace *> *)places each:(void (^)(NSArray<MGUpdateOffer *> *))each then:(void (^)(NSError *))answer {
    if (!places.count) { if (answer) answer(MGError(L(@"No place is selected, so MarGib Files does not look for new versions."))); return; }
    if (places.count == 1 && !places[0].list) { if (answer) answer(MGError(L(@"Enter an address that begins with https://, or a folder. In a local network http:// works too."))); return; }
    NSUInteger choice = _choice;
    NSMutableArray<MGUpdateOffer *> *offers = [NSMutableArray array];
    for (MGUpdatePlace *place in places) {
        MGUpdateOffer *o = [MGUpdateOffer new];
        o->_place = place;
        o->_waiting = YES;
        [offers addObject:o];
    }
    if (each) each(offers);
    for (MGUpdateOffer *o in offers) [self ask:o.place by:_session then:^(MGRelease *release, BOOL isList) {
        o->_waiting = NO;
        o->_answered = isList;
        o->_newest = release;
        if (each) each(offers);
        for (MGUpdateOffer *other in offers) if (other.waiting) return;
        [self came:offers choice:choice then:answer];
    }];
}

static NSArray<MGRelease *> *Newer(NSArray<MGUpdateOffer *> *offers) {
    NSMutableArray *all = [NSMutableArray array];
    for (MGUpdateOffer *o in offers) if (o.isNewer) [all addObject:o.newest];
    return all;
}

- (void)came:(NSArray<MGUpdateOffer *> *)offers choice:(NSUInteger)choice then:(void (^)(NSError *))answer {
    BOOL answered = [[offers valueForKeyPath:@"@max.answered"] boolValue];
    if (answered && choice == _choice) {
        _checked = NSDate.date;
        MGRelease *found = [MGRelease bestOf:Newer(offers)];
        _offers = offers;
        if (self.state <= MGUpdateAvailable) {
            _found = found;
            [self become:found ? MGUpdateAvailable : MGUpdateNone];
        }
    }
    if (answer) answer(answered ? nil : MGError(L(@"New versions cannot be checked now. Try again later.")));
#ifdef MG_UPDATE_TRIAL   // ./build.sh test-update has nobody to press the button
    if (self.state == MGUpdateAvailable) [self install];
#endif
}

#pragma mark Fetching

- (void)install:(MGRelease *)release of:(NSArray<MGUpdateOffer *> *)offers {
    if (self.state > MGUpdateAvailable) return;
    [release standBefore:Newer(offers)];
    _found = release;
    _state = MGUpdateAvailable;
    [self install];
}

- (void)install {
    if (self.state == MGUpdateReady) { [self restartWhenIdle]; return; }
    if (self.state != MGUpdateAvailable) return;
    NSUInteger attempt = ++_attempt;
    _fraction = 0;
    [self become:MGUpdateLoading];
    // macOS may ask about the folder that the application is in (Desktop, Downloads), and waits here for the answer.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *obstacle = [MGUpdate obstacleAt:[MGUpdate home]];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (attempt != self->_attempt) return;
            if (obstacle) { [self fail:obstacle]; return; }
            [self load:self.found attempt:attempt];
        });
    });
}

+ (NSString *)home {
    static NSString *home;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        home = NSBundle.mainBundle.bundlePath;
        CFURLRef (*original)(CFURLRef, CFErrorRef *) = dlsym(RTLD_DEFAULT, "SecTranslocateCreateOriginalPathForURL");
        if (![home containsString:@"/AppTranslocation/"] || !original) return;
        NSURL *url = CFBridgingRelease(original((__bridge CFURLRef)NSBundle.mainBundle.bundleURL, NULL));
        if (url.path.length) home = url.path;
    });
    return home;
}

+ (NSError *)obstacleAt:(NSString *)app {
    NSString *place = app.stringByDeletingLastPathComponent;
    struct statfs disk;
    if (!statfs(app.fileSystemRepresentation, &disk) && disk.f_flags & MNT_RDONLY)
        return MGError(L(@"MarGib Files was opened from its disk image, which cannot be changed. Drag it to a folder, for example Applications, and open it there."));
    BOOL open = [app.pathExtension isEqualToString:@"app"] && [NSFileManager.defaultManager contentsOfDirectoryAtPath:place error:nil]
        && !access(place.fileSystemRepresentation, W_OK) && !access(app.fileSystemRepresentation, W_OK);
    return open ? nil : MGError(L(@"MarGib Files cannot be replaced where it is now. Move it to the Applications folder first, or ask whoever manages this Mac."));
}

- (void)cancel {
    if (self.state < MGUpdateLoading) return;
    _attempt++;
    [_task cancel];
    _task = nil;
    [_waiting invalidate];
    [self tidy];
    [self become:MGUpdateAvailable];
}

- (void)tidy {
    if (_folder) [NSFileManager.defaultManager removeItemAtPath:_folder error:nil];
    _folder = _fresh = nil;
}

- (void)fail:(NSError *)error {
    [self cancel];
    [MGLog error:error area:@"update" path:nil to:nil];
    self.failed(error);
}

/// From the fetching to the restart. A file that is not what it should be is looked for at the other place.
- (void)load:(MGRelease *)release attempt:(NSUInteger)attempt {
    [self fetch:release then:^(NSData *image, MGRelease *from, NSError *error) {
        if (attempt != self->_attempt) return;
        if (!image) { [self fail:error]; return; }
        [self become:MGUpdatePreparing];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *problem;
            NSString *folder, *app = [MGUpdate unpack:image version:release.version folder:&folder error:&problem];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (attempt != self->_attempt) { if (folder) [NSFileManager.defaultManager removeItemAtPath:folder error:nil]; return; }
                self->_folder = folder;
                self->_fresh = app;
                if (app) { [self restartWhenIdle]; return; }
                [self tidy];
                if (!from.spare || problem.code != NotGenuine) { [self fail:problem]; return; }
                [self become:MGUpdateLoading];
                [self load:from.spare attempt:attempt];
            });
        });
    }];
}

- (void)fetch:(MGRelease *)release then:(void (^)(NSData *, MGRelease *, NSError *))then {
    void (^failed)(NSError *) = ^(NSError *error) {
        if (!release.spare) { then(nil, release, error); return; }
        // What does not come from the author is said even when the other place does not answer.
        [self fetch:release.spare then:^(NSData *image, MGRelease *from, NSError *other) { then(image, from, image ? nil : error.code == NotGenuine ? error : other); }];
    };
    NSUInteger attempt = _attempt;
    NSError *absent = MGError(L(@"The new version cannot be downloaded now. Try again later."));
    _task = [self ask:release.file by:_session most:LargestFile grows:^(double fraction) {
        self->_fraction = fraction;
        if (self.changed) self.changed();
    } then:^(NSData *image, BOOL refused) {
        if (attempt != self->_attempt) return;
        if (!image) { failed(absent); return; }
        self->_task = [self ask:release.signature by:self->_session most:LargestSignature grows:nil then:^(NSData *signature, BOOL tooLarge) {
            if (attempt != self->_attempt) return;
            self->_task = nil;
            if (!signature) { failed(absent); return; }
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                BOOL good = [MGUpdate file:image hasSignature:signature key:self.key];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (attempt != self->_attempt) return;
                    if (good) then(image, release, nil); else failed(Untrusted());
                });
            });
        }];
    }];
}

#pragma mark Checking

static NSError *Untrusted(void) {
    return [NSError errorWithDomain:@"MGUpdate" code:NotGenuine userInfo:@{ NSLocalizedDescriptionKey: L(@"The downloaded file is damaged or does not come from the author. Nothing was changed.") }];
}

+ (BOOL)file:(NSData *)file hasSignature:(NSData *)signature key:(NSString *)key {
    NSData *raw = [[NSData alloc] initWithBase64EncodedString:key options:0];
    if (!file.length || !signature.length || !raw) return NO;
    SecKeyRef secKey = SecKeyCreateWithData((__bridge CFDataRef)raw, (__bridge CFDictionaryRef)@{ (id)kSecAttrKeyType: (id)kSecAttrKeyTypeECSECPrimeRandom, (id)kSecAttrKeyClass: (id)kSecAttrKeyClassPublic }, NULL);
    if (!secKey) return NO;
    BOOL good = SecKeyVerifySignature(secKey, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, (__bridge CFDataRef)file, (__bridge CFDataRef)signature, NULL);
    CFRelease(secKey);
    return good;
}

static BOOL IsWhole(NSString *app) {
    SecStaticCodeRef code = NULL;
    if (SecStaticCodeCreateWithPath((__bridge CFURLRef)[NSURL fileURLWithPath:app], kSecCSDefaultFlags, &code) != errSecSuccess) return NO;
    BOOL good = SecStaticCodeCheckValidity(code, kSecCSCheckAllArchitectures | kSecCSStrictValidate, NULL) == errSecSuccess;
    CFRelease(code);
    return good;
}

/// Takes the application out of the disk image into a folder on the disk of the present one.
+ (NSString *)unpack:(NSData *)image version:(NSString *)version folder:(NSString **)folder error:(NSError **)error {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *here = [self home];
    NSURL *place = [fm URLForDirectory:NSItemReplacementDirectory inDomain:NSUserDomainMask appropriateForURL:[NSURL fileURLWithPath:here] create:YES error:error];
    if (!place) return nil;
    *folder = place.path;
    NSString *file = [place.path stringByAppendingPathComponent:FileName], *disk = [place.path stringByAppendingPathComponent:@"disk"], *app = [place.path stringByAppendingPathComponent:here.lastPathComponent];
    if (![image writeToFile:file options:0 error:error]) return nil;
    // hdiutil is on its way out of macOS and can wait there for two minutes. Older systems know only that one.
    if ([MGProcess run:@"/usr/sbin/diskutil" arguments:@[@"image", @"attach", @"--readOnly", @"--nobrowse", @"--mountPoint", disk, file] folder:nil input:nil].status
        && [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"attach", @"-quiet", @"-nobrowse", @"-readonly", @"-noautoopen", @"-mountpoint", disk, file] folder:nil input:nil].status) { *error = Untrusted(); return nil; }
    BOOL copied = [fm copyItemAtPath:[disk stringByAppendingPathComponent:@"MarGib Files.app"] toPath:app error:error];
    // Busy at times, for example while Spotlight looks at it. Left behind it would stay among the disks until the next start of the Mac.
    for (int i = 0; i < 4 && [MGProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", @"-quiet", @"-force", disk] folder:nil input:nil].status; i++) usleep(500000);
    [fm removeItemAtPath:file error:nil];
    if (!copied) return nil;
    NSDictionary *about = [NSDictionary dictionaryWithContentsOfURL:[NSURL fileURLWithPath:[app stringByAppendingPathComponent:@"Contents/Info.plist"]] error:nil];
    // An old version under a new number would bring back old faults.
    if (![about[@"CFBundleIdentifier"] isEqual:NSBundle.mainBundle.bundleIdentifier] || MGCompareVersions(about[@"CFBundleShortVersionString"] ?: @"0", version) != NSOrderedSame || !IsWhole(app)) { *error = Untrusted(); return nil; }
    NSString *least = about[@"LSMinimumSystemVersion"] ?: @"0";
    NSOperatingSystemVersion now = NSProcessInfo.processInfo.operatingSystemVersion;
    if (MGCompareVersions([NSString stringWithFormat:@"%ld.%ld.%ld", now.majorVersion, now.minorVersion, now.patchVersion], least) == NSOrderedAscending) {
        *error = MGError([NSString stringWithFormat:L(@"MarGib Files %@ needs macOS %@ or newer."), version, least]);
        return nil;
    }
    return app;
}

#pragma mark Changing places

- (void)restartWhenIdle {
    [_waiting invalidate];
    if (self.idle()) { [self restart]; return; }
    [self become:MGUpdateWaiting];
    _waiting = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        if (!self.idle()) return;
        [t invalidate];
        [self restart];
    }];
}

- (void)restart {
    _ending = YES;
    [self become:MGUpdateReady];
    self.quit();
    _ending = NO;   // still here: the user wants to look after something first
}

+ (BOOL)swap:(NSString *)a with:(NSString *)b error:(NSError **)error {
    if (!renamex_np(a.fileSystemRepresentation, b.fileSystemRepresentation, RENAME_SWAP)) return YES;
    int code = errno;
    if (code == ENOTSUP || code == EINVAL) {   // disks without that ability
        NSString *aside = [b stringByAppendingString:@".old"];
        if (!rename(a.fileSystemRepresentation, aside.fileSystemRepresentation)) {
            if (!rename(b.fileSystemRepresentation, a.fileSystemRepresentation)) return !rename(aside.fileSystemRepresentation, b.fileSystemRepresentation);
            code = errno;
            rename(aside.fileSystemRepresentation, a.fileSystemRepresentation);
        } else code = errno;
    }
    if (error) *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:nil];
    return NO;
}

- (void)finish {
    if (!_ending || !_fresh) { [self tidy]; return; }
    NSString *app = [MGUpdate home];
    NSError *error;
    BOOL done = [MGUpdate swap:app with:_fresh error:&error];
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:@{ @"folder": _folder, @"to": self.found.version, @"error": error.localizedDescription ?: @"" } forKey:@"update"];
    [d synchronize];
    // A shell waits for this version to end and starts the new one. If that one ends before it could show its window, the old one returns.
    NSString *script = @"while kill -0 \"$0\" 2>/dev/null; do sleep 0.1; done\n"
        "open \"$1\"\n"
        "[ \"$4\" = 1 ] || exit\n"
        "for i in $(seq 120); do\n"
        "  [ -e \"$3/started\" ] && { rm -rf \"$3\"; exit; }\n"
        "  sleep 0.5\n"
        "  [ $i -lt 20 ] || pgrep -qf \"^$1/Contents/MacOS/\" || break\n"
        "done\n"
        "pgrep -qf \"^$1/Contents/MacOS/\" && exit\n"
        "mv \"$1\" \"$3/failed.app\" && mv \"$2\" \"$1\" && open \"$1\"\n";
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/bin/sh"];
    task.arguments = @[@"-c", script, @(getpid()).stringValue, app, _fresh, _folder, done ? @"1" : @"0"];
    task.currentDirectoryURL = [NSURL fileURLWithPath:@"/"];
    [task launchAndReturnError:nil];
}

+ (void)welcome:(void (^)(NSString *, BOOL))text {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSDictionary *update = [d dictionaryForKey:@"update"];
    if (!update) return;
    [d removeObjectForKey:@"update"];
    NSString *folder = update[@"folder"];
    if (MGCompareVersions(update[@"to"], @MG_VERSION) == NSOrderedSame) {
        [NSFileManager.defaultManager createFileAtPath:[folder stringByAppendingPathComponent:@"started"] contents:nil attributes:nil];   // the shell removes the folder
        text([NSString stringWithFormat:L(@"MarGib Files is now version %@."), @MG_VERSION], YES);
        return;
    }
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    text([update[@"error"] length] ? update[@"error"] : [NSString stringWithFormat:L(@"The new version did not start, so version %@ is back."), @MG_VERSION], NO);
}
@end
