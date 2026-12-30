#import "MGBackup.h"
#import "MGCloud.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGTools.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#import <fnmatch.h>
#import <sys/mount.h>
#import <sys/stat.h>

static NSString *Words(id value) { return [value isKindOfClass:NSString.class] ? value : nil; }
static NSArray<NSString *> *List(id value) {
    NSMutableArray *all = [NSMutableArray array];
    if ([value isKindOfClass:NSArray.class]) for (id x in value) if ([Words(x) length]) [all addObject:x];
    return all;
}
static BOOL IsFolder(NSString *path) {
    struct stat st;
    return path.length && !stat(path.fileSystemRepresentation, &st) && S_ISDIR(st.st_mode);
}
/// A name that every cloud takes.
static NSString *Plain(NSString *name) {
    NSString *plain = [[name componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\"*:<>?/\\|"]] componentsJoinedByString:@"-"];
    plain = [plain stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" ."]];
    return plain.length ? plain : @"Mac";
}
NSString *MGBackupComputer(void) { return Plain(NSHost.currentHost.localizedName ?: @"Mac"); }

@interface MGBackupPlace () {
@public
    NSString *_base;   // "My Drive" of Google Drive, or empty
    BOOL _isDisk;
    MGWebRecord *_record, *_left;
    NSString *_notes;  // where both are kept
}
@end

@implementation MGBackupPlace

/// Google Drive shows the files of the account in a folder with a name in the language of the user, beside shared disks.
static NSString *DriveIn(NSString *root) {
    static NSArray<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @[@"My Drive", @"Mój dysk", @"Meine Ablage", @"Mon Drive", @"Mon disque", @"Il mio Drive", @"Mi unidad", @"Mijn Drive", @"Meu Drive", @"O meu disco", @"Můj disk", @"Мій диск", @"マイドライブ", @"我的云端硬盘", @"내 드라이브"];
    });
    for (NSString *n in names) if (IsFolder([root stringByAppendingPathComponent:n])) return n;
    return nil;
}

/// nil when the description is none.
+ (instancetype)from:(NSDictionary *)d set:(NSString *)set notes:(NSString *)notes {
    MGBackupPlace *p = [self new];
    p->_root = [Words(d[@"root"]) copy];
    if (!p->_root.isAbsolutePath) return nil;
    p->_service = Words(d[@"service"]) ?: @"";
    p->_title = Words(d[@"title"]) ?: p->_root.lastPathComponent;
    p->_isDisk = [d[@"disk"] isEqual:@YES];
    p->_base = Words(d[@"base"]) ?: ([p->_service isEqualToString:@"Google Drive"] ? DriveIn(p->_root) : nil) ?: @"";
    p->_folder = Words(d[@"folder"]) ?: [[p->_root stringByAppendingPathComponent:p->_base] stringByAppendingPathComponent:set];
    uint8_t sum[CC_SHA256_DIGEST_LENGTH];
    NSData *path = [p->_folder.precomposedStringWithCanonicalMapping dataUsingEncoding:NSUTF8StringEncoding];
    CC_SHA256(path.bytes, (CC_LONG)path.length, sum);
    NSMutableString *name = [NSMutableString string];
    for (int i = 0; i < 12; i++) [name appendFormat:@"%02x", sum[i]];
    p->_notes = [notes stringByAppendingPathComponent:name];
    return p;
}
- (NSDictionary *)dictionary { return @{ @"root": _root, @"service": _service, @"title": _title, @"disk": @(_isDisk), @"base": _base, @"folder": _folder }; }

- (BOOL)isThere {
    if (!IsFolder([_root stringByAppendingPathComponent:_base])) return NO;
    struct statfs disk;
    char real[PATH_MAX];
    // The empty folder that a disk leaves behind is not the disk.
    return !_isDisk || (realpath(_root.fileSystemRepresentation, real) && !statfs(real, &disk) && !strcmp(disk.f_mntonname, real));
}
- (MGWebRecord *)record { @synchronized (self) { return _record ?: (_record = [[MGWebRecord alloc] initWithFile:[_notes stringByAppendingString:@".record"]]); } }
- (MGWebRecord *)left { @synchronized (self) { return _left ?: (_left = [[MGWebRecord alloc] initWithFile:[_notes stringByAppendingString:@".left"]]); } }

- (NSString *)refuses:(NSString *)relative {
    if (![_service isEqualToString:@"OneDrive"] && ![_service isEqualToString:@"SharePoint"]) return nil;
    static NSCharacterSet *bad;
    static NSSet<NSString *> *taken;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        bad = [NSCharacterSet characterSetWithCharactersInString:@"\"*:<>?\\|"];
        NSMutableSet *all = [NSMutableSet setWithObjects:@"con", @"prn", @"aux", @"nul", @".lock", @"desktop.ini", nil];
        for (int i = 0; i < 10; i++) { [all addObject:[NSString stringWithFormat:@"com%d", i]]; [all addObject:[NSString stringWithFormat:@"lpt%d", i]]; }
        taken = all;
    });
    BOOL refused = [_folder substringFromIndex:_root.length].length + relative.length > 398;
    for (NSString *name in refused ? @[] : [relative componentsSeparatedByString:@"/"]) {
        NSString *low = name.lowercaseString;
        refused |= [name rangeOfCharacterFromSet:bad].length || [name hasPrefix:@" "] || [name hasSuffix:@" "] || [name hasSuffix:@"."] || [name hasPrefix:@"~$"] || [low containsString:@"_vti_"] || [taken containsObject:low]
            || ([taken containsObject:low.stringByDeletingPathExtension] && ![low hasPrefix:@"."]);
    }
    return refused ? [NSString stringWithFormat:L(@"%@ does not take this name."), _title] : nil;
}
@end

@implementation MGBackup { NSData *_salt; MGSecret *_secret; NSString *_set; }

static NSString *home;
+ (NSString *)home {
    if (!home) home = [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"MarGib Files/Backups"];
    return home;
}
static NSMutableArray<MGBackup *> *all;
+ (void)setHome:(NSString *)folder { @synchronized (MGBackup.class) { home = [folder copy]; all = nil; } }
static NSString *ListFile(void) { return [MGBackup.home stringByAppendingPathComponent:@"list.json"]; }

+ (NSArray<NSString *> *)usual {
    return [MGWeb.usual filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *p, id b) { return ![MGWeb guardsSecrets:p]; }]];
}

+ (NSArray<MGBackup *> *)all {
    @synchronized (MGBackup.class) {
        if (!all) {
            all = [NSMutableArray array];
            NSData *data = [NSData dataWithContentsOfFile:ListFile()];
            id list = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
            for (NSDictionary *d in [list isKindOfClass:NSArray.class] ? list : @[]) {
                MGBackup *b = [d isKindOfClass:NSDictionary.class] ? [[self alloc] initFrom:d] : nil;
                if (b) [all addObject:b];
            }
        }
        return [all copy];
    }
}
+ (void)write {
    NSMutableArray *list = [NSMutableArray array];
    for (MGBackup *b in all) [list addObject:b.kept];
    [NSFileManager.defaultManager createDirectoryAtPath:self.home withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    [[NSJSONSerialization dataWithJSONObject:list options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:nil] writeToFile:ListFile() options:NSDataWritingAtomic error:nil];
    chmod(ListFile().fileSystemRepresentation, 0600);
}

static NSDate *Moment(id value) { return [value isKindOfClass:NSNumber.class] ? [NSDate dateWithTimeIntervalSince1970:[value doubleValue]] : nil; }

- (instancetype)initFrom:(NSDictionary *)d {
    self = [super init];
    _ident = Words(d[@"ident"]);
    _name = Words(d[@"name"]);
    _sources = List(d[@"sources"]);
    _labels = List(d[@"labels"]);
    _earlier = Words(d[@"earlier"]);
    // The identifier becomes a path.
    if (![[NSUUID alloc] initWithUUIDString:_ident] || !_name.length || !_sources.count || _labels.count != _sources.count || !_earlier.length) return nil;
    NSMutableArray *places = [NSMutableArray array];
    for (NSDictionary *p in [d[@"places"] isKindOfClass:NSArray.class] ? d[@"places"] : @[]) {
        MGBackupPlace *place = [p isKindOfClass:NSDictionary.class] && Words(p[@"folder"]).length ? [MGBackupPlace from:p set:nil notes:self.place] : nil;
        if (place && places.count < MGBackupMostPlaces) [places addObject:place];
    }
    _places = places;
    _skipped = List(d[@"skipped"]);
    _when = [d[@"when"] isKindOfClass:NSNumber.class] ? MAX(MGBackupByHand, MIN(MGBackupAfterChanges, [d[@"when"] integerValue])) : MGBackupByHand;
    _secrets = [d[@"secrets"] isKindOfClass:NSNumber.class] ? MAX(0, MIN(MGBackupSecretsLeftOut, [d[@"secrets"] integerValue])) : MGBackupSecretsUnasked;
    _onlyThere = [d[@"onlyThere"] isEqual:@YES];
    _paused = [d[@"paused"] isEqual:@YES];
    _seen = [d[@"seen"] isEqual:@YES];
    _halt = [Words(d[@"halt"]) copy];
    _last = Moment(d[@"last"]);
    _failing = Moment(d[@"failing"]);
    _told = Moment(d[@"told"]);
    _salt = Words(d[@"salt"]) ? [[NSData alloc] initWithBase64EncodedString:d[@"salt"] options:0] : nil;
    _isEncrypted = _salt.length > 0;
    if (d[@"salt"] && !_isEncrypted) return nil;   // never goes on without encryption by mistake
    _isSaved = YES;
    return self;
}
- (NSDictionary *)kept {
    NSMutableArray *places = [NSMutableArray array];
    for (MGBackupPlace *p in _places) [places addObject:p.dictionary];
    NSMutableDictionary *d = [@{ @"ident": _ident, @"name": _name, @"sources": _sources, @"labels": _labels, @"earlier": _earlier, @"places": places, @"skipped": self.skipped ?: @[], @"when": @(self.when),
                                 @"secrets": @(self.secrets), @"onlyThere": @(self.onlyThere), @"paused": @(self.paused), @"seen": @(self.seen) } mutableCopy];
    d[@"halt"] = self.halt;
    d[@"last"] = self.last ? @(self.last.timeIntervalSince1970) : nil;
    d[@"failing"] = self.failing ? @(self.failing.timeIntervalSince1970) : nil;
    d[@"told"] = self.told ? @(self.told.timeIntervalSince1970) : nil;
    d[@"salt"] = [_salt base64EncodedStringWithOptions:0];
    return d;
}

/// Every source has a folder of its own in the backup: two with the same name are told apart by what they lie in. Those that are known keep theirs.
+ (NSArray<NSString *> *)labelsOf:(NSArray<NSString *> *)sources known:(NSDictionary<NSString *, NSString *> *)known earlier:(NSString *)earlier {
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    NSMutableSet<NSString *> *taken = [NSMutableSet setWithObject:earlier.lowercaseString];
    for (NSString *l in known.allValues) [taken addObject:l.lowercaseString];
    for (NSString *s in sources) {
        NSString *label = known[s];
        if (!label) {
            NSString *plain = Plain(s.lastPathComponent).precomposedStringWithCanonicalMapping, *above = Plain(s.stringByDeletingLastPathComponent.lastPathComponent).precomposedStringWithCanonicalMapping;
            label = plain;
            for (int i = 1; [taken containsObject:label.lowercaseString]; i++) label = i == 1 ? [NSString stringWithFormat:@"%@ (%@)", plain, above] : [NSString stringWithFormat:@"%@ (%@ %d)", plain, above, i];
        }
        [taken addObject:label.lowercaseString];
        [labels addObject:label];
    }
    return labels;
}

static NSDictionary *RootOf(MGCloud *c) { return @{ @"root": c.path, @"service": c.service ?: @"", @"title": c.title ?: c.path.lastPathComponent, @"disk": @(c.isDisk) }; }
+ (instancetype)named:(NSString *)name sources:(NSArray<NSString *> *)sources clouds:(NSArray<MGCloud *> *)clouds {
    return [self named:name sources:sources roots:[self rootsOf:clouds] computer:MGBackupComputer()];
}
+ (NSArray<NSDictionary<NSString *, id> *> *)rootsOf:(NSArray<MGCloud *> *)clouds { NSMutableArray *roots = [NSMutableArray array]; for (MGCloud *c in clouds) [roots addObject:RootOf(c)]; return roots; }
+ (instancetype)named:(NSString *)name sources:(NSArray<NSString *> *)sources roots:(NSArray<NSDictionary<NSString *, id> *> *)roots computer:(NSString *)computer {
    MGBackup *b = [self new];
    b->_ident = NSUUID.UUID.UUIDString;
    b->_name = [Plain(name).precomposedStringWithCanonicalMapping copy];
    b->_earlier = L(@"Earlier versions");
    b->_skipped = self.usual;
    b->_when = MGBackupDaily;
    b->_set = [NSString stringWithFormat:@"%@/%@/%@", L(@"Backups"), Plain(computer), b->_name];
    b->_places = @[];
    b->_sources = b->_labels = @[];
    [b take:sources roots:roots];
    return b;
}
- (void)take:(NSArray<NSString *> *)sources roots:(NSArray<NSDictionary<NSString *, id> *> *)roots {
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i < _sources.count; i++) known[_sources[i]] = _labels[i];
    _labels = [MGBackup labelsOf:sources known:known earlier:_earlier];
    _sources = [sources copy];
    // All of them have the same path inside of their clouds.
    MGBackupPlace *any = _places.firstObject;
    NSString *set = _set ?: [any.folder substringFromIndex:MIN(any.folder.length, [any.root stringByAppendingPathComponent:any->_base].length + 1)];
    NSMutableArray *places = [NSMutableArray array];
    for (NSDictionary *r in roots) {
        MGBackupPlace *place;
        for (MGBackupPlace *p in _places) if ([p.root isEqualToString:r[@"root"]]) place = p;
        if (!place) place = [MGBackupPlace from:r set:set notes:self.place];
        if (place && places.count < MGBackupMostPlaces) [places addObject:place];
    }
    _places = places;
}

/// The path of a folder without links, also when its end does not exist.
static NSString *Real(NSString *path) {
    char real[PATH_MAX];
    if (realpath(path.fileSystemRepresentation, real)) return [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)];
    return path.length > 1 ? [Real(path.stringByDeletingLastPathComponent) stringByAppendingPathComponent:path.lastPathComponent] : path;
}
static BOOL Inside(NSString *path, NSString *folder) {
    return [path compare:folder options:NSCaseInsensitiveSearch] == NSOrderedSame || [path rangeOfString:[folder isEqualToString:@"/"] ? @"/" : [folder stringByAppendingString:@"/"] options:NSCaseInsensitiveSearch | NSAnchoredSearch].length;
}
+ (NSString *)refusalOf:(NSString *)source with:(NSArray<NSString *> *)sources roots:(NSArray<NSString *> *)roots {
    NSString *name = source.lastPathComponent;
    if (!source.isAbsolutePath || !IsFolder(source) || [MGFileOps isFar:source])
        return [NSString stringWithFormat:L(@"“%@” is not on this computer. Copy it here first, then it can be backed up."), name];
    NSString *real = Real(source);
    for (NSString *s in sources) {
        NSString *other = Real(s);
        if (Inside(real, other) || Inside(other, real)) return L(@"This folder is in the backup already.");
    }
    for (NSString *r in roots) {
        NSString *cloud = Real(r);
        if (Inside(cloud, real)) return [NSString stringWithFormat:L(@"The copy in “%@” would be inside of “%@”, and would copy itself. Choose another folder."), r.lastPathComponent, name];
        if (Inside(real, cloud)) return [NSString stringWithFormat:L(@"“%@” is not on this computer. Copy it here first, then it can be backed up."), name];
    }
    return nil;
}

/// Folders in clouds that had files from here, also for backups that are not on the list any more: a cloud may be away when somebody asks for a free one.
static NSString *UsedFile(void) { return [MGBackup.home stringByAppendingPathComponent:@"folders.json"]; }
static NSMutableDictionary<NSString *, NSNumber *> *Used(void) {
    NSData *data = [NSData dataWithContentsOfFile:UsedFile()];
    id known = data ? [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:nil] : nil;
    return [known isKindOfClass:NSMutableDictionary.class] ? known : [NSMutableDictionary dictionary];
}
static NSString *UsedKey(MGBackupPlace *p) { return p.folder.precomposedStringWithCanonicalMapping.lowercaseString; }
- (void)uses {
    @synchronized (MGBackup.class) {
        NSMutableDictionary *used = Used();
        BOOL news = NO;
        for (MGBackupPlace *p in _places) if (![used[UsedKey(p)] isEqual:@(_isEncrypted)]) { used[UsedKey(p)] = @(_isEncrypted); news = YES; }
        if (!news) return;
        [NSFileManager.defaultManager createDirectoryAtPath:MGBackup.home withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
        [[NSJSONSerialization dataWithJSONObject:used options:NSJSONWritingSortedKeys error:nil] writeToFile:UsedFile() options:NSDataWritingAtomic error:nil];
        chmod(UsedFile().fileSystemRepresentation, 0600);
    }
}
/// A copy that everybody can read goes on in the folder of an earlier one, but not among encrypted files.
static BOOL HoldsEncrypted(NSString *folder) {
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:folder]) if ([f hasSuffix:@".mgenc"]) return YES;
    return NO;
}

- (void)save {
    @synchronized (MGBackup.class) {
        [MGBackup all];
        if (![all containsObject:self]) { [all addObject:self]; _isSaved = YES; }
        [MGBackup write];
    }
}
- (void)forget {
    [self forgetPassword];
    BOOL any = NO;
    for (MGBackupPlace *p in _places) any |= p.record.count > 0;
    if (any) [self uses];
    @synchronized (MGBackup.class) {
        [MGBackup all];
        [all removeObject:self];
        _isSaved = NO;
        [MGBackup write];
        if (self.place.length > MGBackup.home.length + 30) [NSFileManager.defaultManager removeItemAtPath:self.place error:nil];
    }
}
- (NSData *)salt { return _salt; }
- (NSString *)mark {
    NSMutableArray<NSString *> *all = [NSMutableArray arrayWithObject:[_salt base64EncodedStringWithOptions:0] ?: @""];
    for (MGBackupPlace *p in _places) [all addObject:p.folder];
    return [all componentsJoinedByString:@"\n"];
}
- (NSString *)place { return [MGBackup.home stringByAppendingPathComponent:_ident]; }

- (NSString *)hereOf:(NSString *)key {
    NSUInteger at = [key rangeOfString:@"/"].location;
    NSUInteger i = at == NSNotFound ? NSNotFound : [_labels indexOfObject:[key substringToIndex:at]];
    return i == NSNotFound ? nil : [_sources[i] stringByAppendingPathComponent:[key substringFromIndex:at + 1]];
}

- (BOOL)skips:(NSString *)key {
    const char *whole = key.UTF8String, *slash = whole ? strrchr(whole, '/') : NULL, *name = slash ? slash + 1 : whole;
    if (!whole || !*whole) return NO;
    for (NSString *p in self.skipped) {
        const char *pattern = p.UTF8String;
        if (*pattern == '/' ? !fnmatch(pattern + 1, whole, FNM_CASEFOLD | FNM_PATHNAME) : !fnmatch(pattern, name, FNM_CASEFOLD)) return YES;
    }
    return self.secrets == MGBackupSecretsLeftOut && [MGWeb isSecret:key.lastPathComponent];
}

#pragma mark Encryption

- (NSMutableDictionary *)keychainItem {
    return [@{ (id)kSecClass: (id)kSecClassGenericPassword, (id)kSecAttrService: @"MarGib Files Backup", (id)kSecAttrAccount: _ident } mutableCopy];
}
- (void)forgetPassword { SecItemDelete((__bridge CFDictionaryRef)self.keychainItem); }
- (void)keep:(NSString *)password {
    [self forgetPassword];   // a new entry belongs to this version of the application, so macOS does not ask about it
    NSMutableDictionary *item = self.keychainItem;
    item[(id)kSecValueData] = [password dataUsingEncoding:NSUTF8StringEncoding];
    item[(id)kSecAttrLabel] = [@"MarGib Files: " stringByAppendingString:_name];
    SecItemAdd((__bridge CFDictionaryRef)item, NULL);
}

/// An encrypted file that tells later whether a password is the right one.
- (NSString *)trial { return [self.place stringByAppendingPathComponent:@"trial.mgenc"]; }

- (BOOL)encryptWith:(NSString *)password keep:(BOOL)keep error:(NSError **)error {
    MGSecret *new = password.length ? [[MGSecret alloc] initWithPassword:password salt:nil] : nil;
    NSFileManager *files = NSFileManager.defaultManager;
    if (new) {
        [files createDirectoryAtPath:self.place withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
        NSString *plain = [self.place stringByAppendingPathComponent:NSUUID.UUID.UUIDString], *back = [plain stringByAppendingString:@"-back"], *locked = [plain stringByAppendingString:@".mgenc"];
        NSData *words = [NSUUID.UUID.UUIDString dataUsingEncoding:NSUTF8StringEncoding];
        NSError *e;
        BOOL right = [words writeToFile:plain options:0 error:&e] && [MGTools encrypt:plain to:locked secret:new sum:NULL job:nil error:&e]
            && [MGTools decrypt:locked to:back password:password error:&e] && [[NSData dataWithContentsOfFile:back] isEqual:words];
        if (right) right = !rename(locked.fileSystemRepresentation, self.trial.fileSystemRepresentation);
        for (NSString *f in @[plain, back, locked]) unlink(f.fileSystemRepresentation);
        if (!right) { if (error) *error = e ?: MGError(L(@"The encrypted file could not be opened again.")); return NO; }
    } else unlink(self.trial.fileSystemRepresentation);
    BOOL used = NO;
    for (MGBackupPlace *p in _places) used |= p.record.count > 0 || [files fileExistsAtPath:p.folder];
    NSDictionary<NSString *, NSNumber *> *before;
    @synchronized (MGBackup.class) { before = Used(); }
    if (new || _isEncrypted) for (MGBackupPlace *p in _places) used |= before[UsedKey(p)] != nil;
    else { used = NO; if (!_isSaved) for (MGBackupPlace *p in _places) used |= before[UsedKey(p)].boolValue || HoldsEncrypted(p.folder); }
    if (used) [self beginAnew:before];
    [self forgetPassword];
    _salt = new.salt;
    _isEncrypted = new != nil;
    @synchronized (self) { _secret = new; }
    if (new && keep) [self keep:password];
    return YES;
}

/// A name without the number that a set got after its first change, and that number.
static NSString *Unnumbered(NSString *folder, int *number) {
    NSUInteger at = [folder rangeOfString:@" (" options:NSBackwardsSearch].location;
    int n = at == NSNotFound || ![folder hasSuffix:@")"] ? 0 : [folder substringFromIndex:at + 2].intValue;
    BOOL ours = n > 1 && n < 100000 && [folder hasSuffix:[NSString stringWithFormat:@" (%d)", n]];
    *number = ours ? n : 1;
    return ours ? [folder substringToIndex:at] : folder;
}

/// A free name beside the old set, the same number in all clouds. The number only grows, so a set never comes back to a folder that it had,
/// also when the clouds are away and nobody can look what is there.
- (void)beginAnew:(NSDictionary<NSString *, NSNumber *> *)before {
    NSMutableArray *places = [NSMutableArray array];
    int first = 1, n;
    for (MGBackupPlace *p in _places) { Unnumbered(p.folder, &n); first = MAX(first, n); }
    for (int i = first + 1;; i++) {
        BOOL taken = NO;
        for (MGBackupPlace *p in _places) {
            NSString *folder = [Unnumbered(p.folder, &n) stringByAppendingFormat:@" (%d)", i];
            taken |= before[folder.precomposedStringWithCanonicalMapping.lowercaseString] || [MGFileOps exists:folder];
        }
        if (taken) continue;
        for (MGBackupPlace *p in _places) {
            NSMutableDictionary *d = [p.dictionary mutableCopy];
            d[@"folder"] = [Unnumbered(p.folder, &n) stringByAppendingFormat:@" (%d)", i];
            [places addObject:[MGBackupPlace from:d set:nil notes:self.place]];
        }
        break;
    }
    _set = nil;
    _places = places;
}

- (MGSecret *)secret {
    if (!_isEncrypted) return nil;
    @synchronized (self) { if (_secret) return _secret; }
    NSMutableDictionary *item = self.keychainItem;
    item[(id)kSecReturnData] = @YES;
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)item, &data)) return nil;
    NSString *password = [[NSString alloc] initWithData:CFBridgingRelease(data) encoding:NSUTF8StringEncoding];
    return [self unlock:password keep:NO] ? _secret : nil;
}
- (BOOL)unlock:(NSString *)password keep:(BOOL)keep {
    if (!password.length || !_isEncrypted) return NO;
    MGSecret *s = [[MGSecret alloc] initWithPassword:password salt:_salt];
    NSString *out = [self.place stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    BOOL right = [MGTools decrypt:self.trial to:out secret:s error:nil];
    unlink(out.fileSystemRepresentation);
    if (!right) return NO;
    @synchronized (self) { _secret = s; }
    if (keep) [self keep:password];
    return YES;
}
@end
