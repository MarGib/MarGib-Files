#import "NCUpdate.h"
#import "NCFileOps.h"
#import "NCLocalization.h"
#import "NCProcess.h"
#import <Security/Security.h>
#import <dlfcn.h>
#import <sys/mount.h>
#import <sys/stdio.h>

/// Where versions are published. The address never changes.
#ifndef NC_UPDATE_FEED
#define NC_UPDATE_FEED "https://api.github.com/repos/MarGib/MarGib-Files/releases?per_page=30"
#define NC_UPDATE_FILES "https://github.com/MarGib/MarGib-Files/releases/"
#endif
/// The public half of the key that signs every release. The private half is not in the repository.
#ifndef NC_UPDATE_KEY
#define NC_UPDATE_KEY "BO/UHpA3zQq5Cj11Z2KEImeP9E7VrfvXG/YB7ltEcgoWV2nc4gHgTtq3V0UT/VA1uPp/oyyK/7BzKbh2PXBSCLI="
#endif

static NSString *const FileName = @"MarGibFiles-macOS.dmg";
enum { Interval = 4 * 3600, Retry = 600, Largest = 200 << 20 };

NSComparisonResult NCCompareVersions(NSString *a, NSString *b) {
    NSArray<NSString *> *x = [a componentsSeparatedByString:@"."], *y = [b componentsSeparatedByString:@"."];
    for (NSUInteger i = 0; i < MAX(x.count, y.count); i++) {
        NSInteger p = i < x.count ? x[i].integerValue : 0, q = i < y.count ? y[i].integerValue : 0;
        if (p != q) return p < q ? NSOrderedAscending : NSOrderedDescending;
    }
    return NSOrderedSame;
}

@implementation NCRelease

/// "v3.2.0" → "3.2"; nil for anything that is not a version.
static NSString *Version(id tag) {
    if (![tag isKindOfClass:NSString.class]) return nil;
    NSString *text = [tag hasPrefix:@"v"] ? [tag substringFromIndex:1] : tag;
    if ([text rangeOfString:@"^[0-9]{1,4}(\\.[0-9]{1,4}){1,3}$" options:NSRegularExpressionSearch].length == 0) return nil;
    while ([text hasSuffix:@".0"] && [text componentsSeparatedByString:@"."].count > 2) text = [text substringToIndex:text.length - 2];
    return text;
}

static NSURL *Address(id text) {
    if (![text isKindOfClass:NSString.class]) return nil;
#ifdef NC_UPDATE_FILES
    if (![text hasPrefix:@NC_UPDATE_FILES]) return nil;
#endif
    return [NSURL URLWithString:text];
}

+ (NCRelease *)newestIn:(NSData *)answer after:(NSString *)version {
    NSArray *all = answer ? [NSJSONSerialization JSONObjectWithData:answer options:0 error:nil] : nil;
    if (![all isKindOfClass:NSArray.class]) return nil;
    NCRelease *best;
    for (NSDictionary *one in all) {
        if (![one isKindOfClass:NSDictionary.class] || [one[@"draft"] isEqual:@YES] || [one[@"prerelease"] isEqual:@YES]) continue;
        NSString *number = Version(one[@"tag_name"]);
        if (!number || NCCompareVersions(number, best ? best.version : version) != NSOrderedDescending) continue;
        NCRelease *r = [NCRelease new];
        r->_version = number;
        r->_page = Address(one[@"html_url"]);
        NSArray *files = one[@"assets"];
        for (NSDictionary *f in [files isKindOfClass:NSArray.class] ? files : @[]) {
            if (![f isKindOfClass:NSDictionary.class]) continue;
            if ([f[@"name"] isEqual:FileName]) r->_file = Address(f[@"browser_download_url"]);
            if ([f[@"name"] isEqual:[FileName stringByAppendingString:@".sig"]]) r->_signature = Address(f[@"browser_download_url"]);
        }
        if (r.file && r.signature) best = r;
    }
    return best;
}
@end

@interface NCUpdate () <NSURLSessionDownloadDelegate>
@end

@implementation NCUpdate {
    NSURLSession *_session;
    NSURLSessionTask *_task;
    NSTimer *_timer, *_waiting;
    NSDate *_checked;
    BOOL (^_wanted)(void);
    NSString *_folder, *_fresh;   // the new application and the folder it is in
    NSUInteger _attempt;          // goes up with every cancel, so late answers are recognised
    BOOL _ending;
}

+ (NCUpdate *)shared {
    static NCUpdate *one;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ one = [self new]; });
    return one;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;   // no cookies, nothing on the disk
    c.timeoutIntervalForRequest = 30;
    c.HTTPAdditionalHeaders = @{ @"User-Agent": @"MarGibFiles", @"Accept": @"application/vnd.github+json, */*" };
    _session = [NSURLSession sessionWithConfiguration:c delegate:self delegateQueue:NSOperationQueue.mainQueue];
    return self;
}

- (void)become:(NCUpdateState)state {
    _state = state;
    if (self.changed) self.changed();
}

#pragma mark Looking

- (void)startWhile:(BOOL (^)(void))wanted {
    _wanted = wanted;
    [_timer invalidate];
    // Often enough to notice soon that the Mac is online again; GitHub is only asked when it is time.
    _timer = [NSTimer scheduledTimerWithTimeInterval:Retry repeats:YES block:^(NSTimer *t) { [self checkIfDue]; }];
    _timer.tolerance = Retry / 5;
    [self checkIfDue];
}

- (void)checkIfDue {
    if (!_wanted() || self.state > NCUpdateAvailable || (_checked && -_checked.timeIntervalSinceNow < Interval)) return;
    [self check:nil];
}

- (void)check:(void (^)(NSError *))answer {
    NSURLRequest *question = [NSURLRequest requestWithURL:[NSURL URLWithString:@NC_UPDATE_FEED] cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:30];
    [[_session dataTaskWithRequest:question completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class] ? ((NSHTTPURLResponse *)response).statusCode : 200;
        if (error || status != 200) {
            if (answer) answer(NCError(L(@"GitHub cannot be reached. Try again later.")));
            return;
        }
        self->_checked = NSDate.date;
        NCRelease *found = [NCRelease newestIn:data after:@NC_VERSION];
        if (self.state <= NCUpdateAvailable) {
            self->_found = found;
            [self become:found ? NCUpdateAvailable : NCUpdateNone];
        }
        if (answer) answer(nil);
#ifdef NC_UPDATE_TRIAL   // ./build.sh test-update has nobody to press the button
        if (self.state == NCUpdateAvailable) [self install];
#endif
    }] resume];
}

#pragma mark Fetching

- (void)install {
    if (self.state == NCUpdateReady) { [self restartWhenIdle]; return; }
    if (self.state != NCUpdateAvailable) return;
    NSUInteger attempt = ++_attempt;
    _fraction = 0;
    [self become:NCUpdateLoading];
    // macOS may ask about the folder that the application is in (Desktop, Downloads), and waits here for the answer.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *obstacle = [NCUpdate obstacleAt:[NCUpdate home]];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (attempt != self->_attempt) return;
            if (obstacle) { [self fail:obstacle]; return; }
            self->_task = [self->_session downloadTaskWithURL:self.found.file];
            [self->_task resume];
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
        return NCError(L(@"MarGib Files was opened from its disk image, which cannot be changed. Drag it to a folder, for example Applications, and open it there."));
    BOOL open = [app.pathExtension isEqualToString:@"app"] && [NSFileManager.defaultManager contentsOfDirectoryAtPath:place error:nil]
        && !access(place.fileSystemRepresentation, W_OK) && !access(app.fileSystemRepresentation, W_OK);
    return open ? nil : NCError(L(@"MarGib Files cannot be replaced where it is now. Move it to the Applications folder first, or ask whoever manages this Mac."));
}

- (void)cancel {
    if (self.state < NCUpdateLoading) return;
    _attempt++;
    [_task cancel];
    _task = nil;
    [_waiting invalidate];
    [self tidy];
    [self become:NCUpdateAvailable];
}

- (void)tidy {
    if (_folder) [NSFileManager.defaultManager removeItemAtPath:_folder error:nil];
    _folder = _fresh = nil;
}

- (void)fail:(NSError *)error {
    [self cancel];
    self.failed(error);
}

- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)task didWriteData:(int64_t)n totalBytesWritten:(int64_t)done totalBytesExpectedToWrite:(int64_t)total {
    if (task != _task) return;
    if (MAX(done, total) > Largest) { [self fail:Untrusted()]; return; }
    _fraction = total > 0 ? (double)done / total : 0;
    if (self.changed) self.changed();
}

- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if (task == _task && error) [self fail:error];
}

- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)place {
    if (task != _task) return;
    _task = nil;
    NSHTTPURLResponse *response = (id)task.response;
    // The file is gone after this method, so it is read now. It is small.
    NSData *image = [NSData dataWithContentsOfURL:place];
    if (!image || ([response isKindOfClass:NSHTTPURLResponse.class] && response.statusCode != 200)) { [self fail:NCError(L(@"GitHub cannot be reached. Try again later."))]; return; }
    [self become:NCUpdatePreparing];
    NSUInteger attempt = _attempt;
    NCRelease *release = self.found;
    [[_session dataTaskWithURL:release.signature completionHandler:^(NSData *signature, NSURLResponse *r, NSError *error) {
        if (attempt != self->_attempt) return;
        if (error) { [self fail:error]; return; }
        if (![NCUpdate file:image hasSignature:signature key:@NC_UPDATE_KEY]) { [self fail:Untrusted()]; return; }
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *problem;
            NSString *folder, *app = [NCUpdate unpack:image version:release.version folder:&folder error:&problem];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (attempt != self->_attempt) { if (folder) [NSFileManager.defaultManager removeItemAtPath:folder error:nil]; return; }
                self->_folder = folder;
                self->_fresh = app;
                if (!app) { [self fail:problem]; return; }
                [self restartWhenIdle];
            });
        });
    }] resume];
}

#pragma mark Checking

static NSError *Untrusted(void) { return NCError(L(@"The downloaded file is damaged or does not come from the author. Nothing was changed.")); }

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
    if ([NCProcess run:@"/usr/bin/hdiutil" arguments:@[@"attach", @"-quiet", @"-nobrowse", @"-readonly", @"-noautoopen", @"-mountpoint", disk, file] folder:nil input:nil].status) { *error = Untrusted(); return nil; }
    BOOL copied = [fm copyItemAtPath:[disk stringByAppendingPathComponent:@"MarGib Files.app"] toPath:app error:error];
    [NCProcess run:@"/usr/bin/hdiutil" arguments:@[@"detach", @"-quiet", @"-force", disk] folder:nil input:nil];
    [fm removeItemAtPath:file error:nil];
    if (!copied) return nil;
    NSDictionary *about = [NSDictionary dictionaryWithContentsOfURL:[NSURL fileURLWithPath:[app stringByAppendingPathComponent:@"Contents/Info.plist"]] error:nil];
    // An old version under a new number would bring back old faults.
    if (![about[@"CFBundleIdentifier"] isEqual:NSBundle.mainBundle.bundleIdentifier] || NCCompareVersions(about[@"CFBundleShortVersionString"] ?: @"0", version) != NSOrderedSame || !IsWhole(app)) { *error = Untrusted(); return nil; }
    NSString *least = about[@"LSMinimumSystemVersion"] ?: @"0";
    NSOperatingSystemVersion now = NSProcessInfo.processInfo.operatingSystemVersion;
    if (NCCompareVersions([NSString stringWithFormat:@"%ld.%ld.%ld", now.majorVersion, now.minorVersion, now.patchVersion], least) == NSOrderedAscending) {
        *error = NCError([NSString stringWithFormat:L(@"MarGib Files %@ needs macOS %@ or newer."), version, least]);
        return nil;
    }
    return app;
}

#pragma mark Changing places

- (void)restartWhenIdle {
    [_waiting invalidate];
    if (self.idle()) { [self restart]; return; }
    [self become:NCUpdateWaiting];
    _waiting = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:YES block:^(NSTimer *t) {
        if (!self.idle()) return;
        [t invalidate];
        [self restart];
    }];
}

- (void)restart {
    _ending = YES;
    [self become:NCUpdateReady];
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
    NSString *app = [NCUpdate home];
    NSError *error;
    BOOL done = [NCUpdate swap:app with:_fresh error:&error];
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
    if (NCCompareVersions(update[@"to"], @NC_VERSION) == NSOrderedSame) {
        [NSFileManager.defaultManager createFileAtPath:[folder stringByAppendingPathComponent:@"started"] contents:nil attributes:nil];   // the shell removes the folder
        text([NSString stringWithFormat:L(@"MarGib Files is now version %@."), @NC_VERSION], YES);
        return;
    }
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    text([update[@"error"] length] ? update[@"error"] : [NSString stringWithFormat:L(@"The new version did not start, so version %@ is back."), @NC_VERSION], NO);
}
@end
