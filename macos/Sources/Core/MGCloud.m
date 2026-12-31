#import "MGCloud.h"
#import "MGDirectory.h"
#import "MGProcess.h"
#import <sys/mount.h>
#import <sys/stat.h>

@interface MGCloud ()
@property (readwrite) NSString *service, *account, *path, *title;
@property (readwrite) NSArray<NSString *> *others;
@property (readwrite) BOOL isAdded, isDisk;
@property (readwrite) int64_t size, free;
@end
@implementation MGCloud
- (BOOL)isEqual:(MGCloud *)o {
    return [o isKindOfClass:MGCloud.class] && [self.path isEqualToString:o.path] && [self.title isEqualToString:o.title] && self.size == o.size && self.free == o.free && self.isAdded == o.isAdded;
}
- (NSUInteger)hash { return self.path.hash; }
@end

@implementation MGClouds {
    NSArray<MGCloud *> *_all;
    NSArray<NSString *> *_lost;
    CFAbsoluteTime _looked, _asked;
    int64_t _iCloud;
    BOOL _looking, _again;
    dispatch_source_t _watch;
}

/// In the order of the list. What a folder is called on the disk, and the name of the service.
static NSArray<NSArray<NSString *> *> *Known(void) {
    return @[@[@"icloud", @"iCloud Drive"], @[@"googledrive", @"Google Drive"], @[@"onedrive", @"OneDrive"], @[@"sharepoint", @"SharePoint"], @[@"dropbox", @"Dropbox"], @[@"box", @"Box"],
             @[@"mega", @"MEGA"], @[@"megasync", @"MEGA"], @[@"nextcloud", @"Nextcloud"], @[@"owncloud", @"ownCloud"], @[@"pcloud", @"pCloud"], @[@"protondrive", @"Proton Drive"]];
}
+ (NSArray<NSString *> *)services {
    NSMutableOrderedSet<NSString *> *all = [NSMutableOrderedSet orderedSet];
    for (NSArray<NSString *> *k in Known()) [all addObject:k[1]];
    return all.array;
}
+ (NSString *)serviceOf:(NSString *)name {
    NSString *plain = [[name.lowercaseString stringByReplacingOccurrencesOfString:@" " withString:@""] stringByReplacingOccurrencesOfString:@"_" withString:@""];
    NSString *best;
    NSUInteger length = 0;
    for (NSArray<NSString *> *k in Known())
        if ([plain hasPrefix:k[0]] && k[0].length > length && (plain.length == k[0].length || ![NSCharacterSet.lowercaseLetterCharacterSet characterIsMember:[plain characterAtIndex:k[0].length]] || [k[0] isEqualToString:@"pcloud"] || [k[0] isEqualToString:@"icloud"])) { best = k[1]; length = k[0].length; }
    return best;
}

+ (int64_t)freeIn:(NSString *)answer {
    long long n = -1;
    NSScanner *s = [NSScanner scannerWithString:answer ?: @""];
    s.charactersToBeSkipped = nil;
    return [s scanLongLong:&n] && n >= 0 ? n : -1;
}

#pragma mark Looking

static NSString *Real(NSString *path) {
    char real[PATH_MAX];
    return realpath(path.fileSystemRepresentation, real) ? [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)] : nil;
}
static BOOL IsFolder(NSString *path) {
    struct stat st;
    return !stat(path.fileSystemRepresentation, &st) && S_ISDIR(st.st_mode);
}
/// The settings of such a program are small. Whatever is not is not read.
static NSData *Small(NSString *path) {
    struct stat st;
    return !stat(path.fileSystemRepresentation, &st) && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size <= 1 << 20 ? [NSData dataWithContentsOfFile:path] : nil;
}

/// `~/.dropbox/info.json`, which Dropbox describes in its help.
static void Dropbox(NSString *home, void (^found)(NSString *path, NSString *account)) {
    NSData *data = Small([home stringByAppendingPathComponent:@".dropbox/info.json"]);
    NSDictionary *all = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
    if (![all isKindOfClass:NSDictionary.class]) return;
    for (NSString *kind in @[@"personal", @"business"]) {
        NSDictionary *one = all[kind];
        NSString *path = [one isKindOfClass:NSDictionary.class] ? one[@"path"] : nil;
        if ([path isKindOfClass:NSString.class]) found(path, nil);
    }
}

/// A value in a settings file of Qt: \xNNNN is a character, and quotes stand around what has special ones.
static NSString *FromQt(NSString *value) {
    if (value.length > 1 && [value hasPrefix:@"\""] && [value hasSuffix:@"\""]) value = [value substringWithRange:NSMakeRange(1, value.length - 2)];
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < value.length; i++) {
        unichar c = [value characterAtIndex:i];
        if (c != '\\' || i + 1 == value.length) { [out appendFormat:@"%C", c]; continue; }
        c = [value characterAtIndex:++i];
        if (c != 'x') { [out appendFormat:@"%C", c]; continue; }
        unsigned code = 0;
        NSUInteger digits = 0;
        for (; digits < 4 && i + 1 < value.length; digits++, i++) {
            unichar d = [value characterAtIndex:i + 1];
            int n = d >= '0' && d <= '9' ? d - '0' : d >= 'a' && d <= 'f' ? d - 'a' + 10 : d >= 'A' && d <= 'F' ? d - 'A' + 10 : -1;
            if (n < 0) break;
            code = code * 16 + n;
        }
        if (!digits) return nil;
        [out appendFormat:@"%C", (unichar)code];
    }
    return out;
}
/// Nextcloud and ownCloud. Only the folders and the addresses of the servers are read, nothing else of the file.
static void Nextcloud(NSString *file, void (^found)(NSString *path, NSString *account)) {
    NSData *data = Small(file);
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    NSMutableDictionary<NSString *, NSString *> *hosts = [NSMutableDictionary dictionary];
    NSMutableArray<NSArray<NSString *> *> *folders = [NSMutableArray array];
    __block BOOL accounts = NO;
    [text enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        if ([line hasPrefix:@"["]) { accounts = [line isEqualToString:@"[Accounts]"]; return; }
        NSUInteger at = [line rangeOfString:@"="].location;
        if (!accounts || at == NSNotFound) return;
        NSArray<NSString *> *key = [[line substringToIndex:at] componentsSeparatedByString:@"\\"];
        NSString *value = [line substringFromIndex:at + 1];
        if (key.count == 2 && [key[1] isEqualToString:@"url"]) hosts[key[0]] = [NSURL URLWithString:FromQt(value) ?: @""].host;
        else if (key.count > 3 && [key[1] hasPrefix:@"Folders"] && [key.lastObject isEqualToString:@"localPath"]) { NSString *path = FromQt(value); if (path.length) [folders addObject:@[key[0], path]]; }
    }];
    for (NSArray<NSString *> *f in folders) found(f[1], hosts[f[0]]);
}

/// "GoogleDrive-somebody@example.com", "OneDrive-Firm", "ProtonDrive-somebody@proton.me-folder"
static MGCloud *Provided(NSString *name, NSString *path) {
    MGCloud *c = [MGCloud new];
    c.path = path;
    NSRange dash = [name rangeOfString:@"-"];
    NSString *service = dash.location == NSNotFound ? name : [name substringToIndex:dash.location], *rest = dash.location == NSNotFound ? nil : [name substringFromIndex:NSMaxRange(dash)];
    c.service = [MGClouds serviceOf:service] ?: service;
    if ([c.service isEqualToString:@"Proton Drive"] && [rest hasSuffix:@"-folder"]) rest = [rest substringToIndex:rest.length - 7];
    if ([c.service isEqualToString:@"OneDrive"] && [rest hasPrefix:@"SharedLibraries-"]) { c.service = @"SharePoint"; rest = [rest substringFromIndex:16]; }
    if (rest.length && ![rest isEqualToString:service] && ![rest isEqualToString:@"Personal"]) c.account = rest;
    return c;
}

+ (BOOL)does:(NSString *)service speakIn:(NSString *)root {
    char real[PATH_MAX];
    NSString *path = realpath(root.fileSystemRepresentation, real) ? @(real) : root;
    NSArray<NSString *> *parts = path.pathComponents;
    NSUInteger at = [parts indexOfObject:@"CloudStorage"];
    if (at != NSNotFound && at && at + 1 < parts.count && [parts[at - 1] isEqualToString:@"Library"]) return [Provided(parts[at + 1], path).service isEqualToString:service];
    return [service isEqualToString:@"iCloud Drive"];
}

+ (NSArray<NSDictionary *> *)disks {
    struct statfs *all;
    int n = getmntinfo_r_np(&all, MNT_NOWAIT);
    NSMutableArray *disks = [NSMutableArray array];
    for (int i = 0; i < n; i++)
        [disks addObject:@{ @"path": @(all[i].f_mntonname) ?: @"", @"kind": @(all[i].f_fstypename) ?: @"", @"size": @((int64_t)all[i].f_blocks * all[i].f_bsize), @"free": @((int64_t)all[i].f_bavail * all[i].f_bsize) }];
    if (n > 0) free(all);
    return disks;
}

+ (NSArray<MGCloud *> *)cloudsIn:(NSString *)home added:(NSArray<NSDictionary<NSString *, NSString *> *> *)added disks:(NSArray<NSDictionary *> *)disks {
    NSMutableArray<MGCloud *> *all = [NSMutableArray array];
    NSMutableDictionary<NSString *, MGCloud *> *known = [NSMutableDictionary dictionary];
    void (^take)(MGCloud *) = ^(MGCloud *c) {
        if (!c.path.isAbsolutePath || !IsFolder(c.path)) return;
        NSString *real = Real(c.path);
        if (!real || [real isEqualToString:@"/"] || [real isEqualToString:Real(home)]) return;
        MGCloud *same = known[real];
        if (same) {
            NSString *other = c.path.stringByStandardizingPath;
            if (![other isEqualToString:same.path] && ![same.others containsObject:other]) same.others = [same.others ?: @[] arrayByAddingObject:other];
            if (!same.account) same.account = c.account;
            return;
        }
        known[real] = c;
        if (!c.isDisk) c.size = c.free = -1;
        c.path = c.path.stringByStandardizingPath;
        [all addObject:c];
    };
    MGCloud *(^named)(NSString *, NSString *, NSString *) = ^(NSString *service, NSString *account, NSString *path) {
        MGCloud *c = [MGCloud new];
        c.service = service; c.account = account; c.path = path;
        return c;
    };
    take(named(@"iCloud Drive", nil, [home stringByAppendingPathComponent:@"Library/Mobile Documents/com~apple~CloudDocs"]));
    NSString *provided = [home stringByAppendingPathComponent:@"Library/CloudStorage"];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:provided error:nil] sortedArrayUsingSelector:@selector(compare:)])
        if (![name hasPrefix:@"."]) take(Provided(name, [provided stringByAppendingPathComponent:name]));
    for (NSDictionary *d in disks) {
        NSString *path = d[@"path"];
        if ([[d[@"kind"] lowercaseString] containsString:@"pcloud"] || [path.lastPathComponent.lowercaseString hasPrefix:@"pcloud drive"]) {
            MGCloud *c = named(@"pCloud", nil, path);
            c.isDisk = YES;
            c.size = c.free = -1;
            int64_t size = [d[@"size"] longLongValue];
            BOOL own = size > 0;   // the size of a disk of this Mac would say nothing about the account
            for (NSDictionary *o in disks) if (o != d && [o[@"size"] longLongValue] == size) own = NO;
            if (own) { c.size = size; c.free = [d[@"free"] longLongValue]; }
            take(c);
        }
    }
    Dropbox(home, ^(NSString *path, NSString *account) { take(named(@"Dropbox", account, path)); });
    for (NSString *service in @[@"Nextcloud", @"ownCloud"])
        Nextcloud([home stringByAppendingPathComponent:[NSString stringWithFormat:@"Library/Preferences/%@/%@.cfg", service, service.lowercaseString]], ^(NSString *path, NSString *account) { take(named(service, account, path)); });
    // From version 33 on the settings of Nextcloud are its own. Without the permission for everything macOS would ask about them.
    if (MGDirectory.hasFullAccess) Nextcloud([home stringByAppendingPathComponent:@"Library/Containers/com.nextcloud.desktopclient/Data/Library/Preferences/Nextcloud/nextcloud.cfg"], ^(NSString *path, NSString *account) { take(named(@"Nextcloud", account, path)); });
    // A folder with a known name also without a trace of its program.
    for (NSString *name in @[@"Google Drive", @"OneDrive", @"Dropbox", @"Box", @"Nextcloud", @"ownCloud", @"MEGA", @"MEGAsync", @"MEGASync"]) take(named([self serviceOf:name], nil, [home stringByAppendingPathComponent:name]));
    for (NSDictionary<NSString *, NSString *> *a in added) {
        if (![a isKindOfClass:NSDictionary.class] || ![a[@"path"] isKindOfClass:NSString.class] || ![a[@"service"] isKindOfClass:NSString.class]) continue;
        MGCloud *c = named(a[@"service"], nil, a[@"path"]);
        c.isAdded = YES;
        take(c);
    }

    NSArray<NSString *> *order = @[@"iCloud Drive", @"Google Drive", @"OneDrive", @"SharePoint", @"Dropbox"];
    [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MGCloud *a, MGCloud *b) {
        NSUInteger i = [order indexOfObject:a.service], j = [order indexOfObject:b.service];
        if (i != j) return i < j ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult r = [a.service localizedStandardCompare:b.service];
        if (r) return r;
        if (!a.account != !b.account) return a.account ? NSOrderedDescending : NSOrderedAscending;   // the private one before that of a firm
        r = [a.account ?: @"" localizedStandardCompare:b.account ?: @""];
        return r ?: [a.path compare:b.path];
    }];

    // Names: as short as they can be while every row is still another one.
    NSCountedSet *same = [NSCountedSet setWithArray:[all valueForKey:@"service"]];
    for (MGCloud *c in all) {
        BOOL alone = [same countForObject:c.service] < 2;
        NSString *who = c.account, *folder = c.path.lastPathComponent;
        if (!who && c.isAdded && ![[MGClouds serviceOf:folder] isEqualToString:c.service]) who = folder;
        if (!who && ![folder.lowercaseString isEqualToString:c.service.lowercaseString] && ![c.path.stringByDeletingLastPathComponent isEqualToString:provided.stringByStandardizingPath] && ![c.service isEqualToString:@"iCloud Drive"]) who = folder;
        NSUInteger at = [who rangeOfString:@"@"].location;
        if (at != NSNotFound && at > 0) who = [[who substringToIndex:at + 1] stringByAppendingString:@"…"];
        c.title = alone || !who || [who isEqualToString:c.service] ? c.service : [NSString stringWithFormat:@"%@, %@", c.service, who];
    }
    NSCountedSet *titles = [NSCountedSet setWithArray:[all valueForKey:@"title"]];
    for (MGCloud *c in all) if ([titles countForObject:c.title] > 1) c.title = [NSString stringWithFormat:@"%@, %@", c.service, c.account ?: c.path.lastPathComponent];
    return all;
}

+ (NSArray<NSString *> *)lostIn:(NSArray<MGCloud *> *)clouds programs:(NSArray<NSString *> *)folders {
    NSSet<NSString *> *found = [NSSet setWithArray:[clouds valueForKey:@"service"]];
    NSMutableArray<NSString *> *lost = [NSMutableArray array];
    for (NSArray<NSString *> *s in @[@[@"MEGA", @"MEGAsync.app", @"MEGA.app"], @[@"pCloud", @"pCloud Drive.app", @"pCloud.app"]]) {
        if ([found containsObject:s[0]]) continue;
        BOOL here = NO;
        for (NSString *f in folders) here |= IsFolder([f stringByAppendingPathComponent:s[1]]) || IsFolder([f stringByAppendingPathComponent:s[2]]);
        if (here) [lost addObject:s[0]];
    }
    return lost;
}

#pragma mark The clouds of this user

static NSArray<NSString *> *Programs(void) { return @[@"/Applications", [NSHomeDirectory() stringByAppendingPathComponent:@"Applications"]]; }
static NSArray *Added(void) { return [NSUserDefaults.standardUserDefaults arrayForKey:@"clouds"] ?: @[]; }
static NSArray<NSString *> *Hidden(void) { return [NSUserDefaults.standardUserDefaults stringArrayForKey:@"cloudsHidden"] ?: @[]; }

+ (MGClouds *)shared {
    static MGClouds *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [MGClouds new]; shared->_iCloud = -1; shared->_all = @[]; });
    return shared;
}
- (NSArray<MGCloud *> *)all { return _all; }
- (NSArray<NSString *> *)lost {
    NSArray<NSString *> *hidden = Hidden();
    return [_lost filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *s, NSDictionary *b) { return ![hidden containsObject:s]; }]] ?: @[];
}
- (void)forgetLost:(NSString *)service {
    [NSUserDefaults.standardUserDefaults setObject:[Hidden() arrayByAddingObject:service] forKey:@"cloudsHidden"];
    if (self.changed) self.changed();
}

- (BOOL)isHidden:(MGCloud *)cloud { return [Hidden() containsObject:cloud.path]; }
- (NSArray<MGCloud *> *)shown {
    NSArray<NSString *> *hidden = Hidden();
    return [_all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGCloud *c, NSDictionary *b) { return ![hidden containsObject:c.path]; }]];
}
- (MGCloud *)cloudOf:(NSString *)path root:(NSString **)root {
    MGCloud *best;
    NSString *at;
    for (MGCloud *c in _all)
        for (NSString *p in c.others ? [@[c.path] arrayByAddingObjectsFromArray:c.others] : @[c.path])
            if ([path hasPrefix:p] && (path.length == p.length || [path characterAtIndex:p.length] == '/') && p.length > at.length) { best = c; at = p; }
    if (root) *root = at;
    return best;
}
- (MGCloud *)cloudOf:(NSString *)path { return [self cloudOf:path root:NULL]; }

- (void)take:(NSArray<MGCloud *> *)found lost:(NSArray<NSString *> *)lost {
    for (MGCloud *c in found) if ([c.service isEqualToString:@"iCloud Drive"]) c.free = _iCloud;
    if ([found isEqualToArray:_all] && [lost isEqualToArray:_lost ?: @[]]) return;
    _all = found;
    _lost = lost;
    if (self.changed) self.changed();
}

- (void)start {
    [self watch];
    NSArray *added = Added();
    NSString *home = NSHomeDirectory();
    __block NSArray<MGCloud *> *found;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    _looking = YES;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        NSArray *all = [MGClouds cloudsIn:home added:added disks:MGClouds.disks];
        found = all;
        dispatch_semaphore_signal(ready);
        NSArray *lost = [MGClouds lostIn:all programs:Programs()];
        dispatch_async(dispatch_get_main_queue(), ^{ [self looked:all lost:lost]; });
    });
    if (!dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC))) _all = found;   // a disk that sleeps does not hold up the window
}

- (void)looked:(NSArray<MGCloud *> *)found lost:(NSArray<NSString *> *)lost {
    _looking = NO;
    _looked = CFAbsoluteTimeGetCurrent();
    [self take:found lost:lost];
    if (_again) { _again = NO; [self lookAfter:0]; }
    else [self askQuota];
}

- (void)lookAfter:(NSTimeInterval)seconds {
    if (seconds > 0 && CFAbsoluteTimeGetCurrent() - _looked < seconds) return;
    if (_looking) { _again = seconds <= 0; return; }
    _looking = YES;
    NSArray *added = Added();
    NSString *home = NSHomeDirectory();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSArray *all = [MGClouds cloudsIn:home added:added disks:MGClouds.disks], *lost = [MGClouds lostIn:all programs:Programs()];
        dispatch_async(dispatch_get_main_queue(), ^{ [self looked:all lost:lost]; });
    });
}

/// A new account makes a folder there. Only then is it looked at again, never by asking over and over.
- (void)watch {
    if (_watch) return;
    int f = open([NSHomeDirectory() stringByAppendingPathComponent:@"Library/CloudStorage"].fileSystemRepresentation, O_EVTONLY | O_CLOEXEC);
    if (f < 0) return;
    _watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, f, DISPATCH_VNODE_WRITE | DISPATCH_VNODE_RENAME, dispatch_get_main_queue());
    dispatch_source_set_event_handler(_watch, ^{ [self lookAfter:0]; });
    dispatch_source_set_cancel_handler(_watch, ^{ close(f); });
    dispatch_resume(_watch);
}

/// macOS says how much is free in iCloud, but not how much there is. At most every ten minutes.
- (void)askQuota {
    BOOL has = NO;
    for (MGCloud *c in _all) has |= [c.service isEqualToString:@"iCloud Drive"];
    if (!has || (_asked && CFAbsoluteTimeGetCurrent() - _asked < 600)) return;
    _asked = CFAbsoluteTimeGetCurrent();
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        CFAbsoluteTime late = CFAbsoluteTimeGetCurrent() + 3;
        MGProcess *p = [MGProcess run:@"/usr/bin/brctl" arguments:@[@"quota"] folder:nil input:nil watch:^(NSTask *task) { if (CFAbsoluteTimeGetCurrent() > late) [task terminate]; }];
        int64_t free = p.status ? -1 : [MGClouds freeIn:[[NSString alloc] initWithData:p.output ?: NSData.data encoding:NSUTF8StringEncoding]];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (free == self->_iCloud) return;
            self->_iCloud = free;
            [self lookAfter:0];
        });
    });
}

- (void)hide:(MGCloud *)cloud hidden:(BOOL)hidden {
    NSMutableArray *all = [Hidden() mutableCopy];
    [all removeObject:cloud.path];
    if (hidden) [all addObject:cloud.path];
    [NSUserDefaults.standardUserDefaults setObject:all forKey:@"cloudsHidden"];
    if (self.changed) self.changed();
}
- (void)add:(NSString *)folder service:(NSString *)service {
    NSMutableArray *all = [Added() mutableCopy];
    [all addObject:@{ @"path": folder, @"service": service }];
    [NSUserDefaults.standardUserDefaults setObject:all forKey:@"clouds"];
    [self lookAfter:0];
}
- (void)remove:(MGCloud *)cloud {
    NSMutableArray *all = [NSMutableArray array];
    for (NSDictionary *a in Added()) if (![[a[@"path"] stringByStandardizingPath] isEqual:cloud.path]) [all addObject:a];
    [NSUserDefaults.standardUserDefaults setObject:all forKey:@"clouds"];
    [self hide:cloud hidden:NO];
    [self lookAfter:0];
}
@end
