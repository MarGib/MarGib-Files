#import "MGGitParts.h"
#import <CommonCrypto/CommonCrypto.h>
#import <sys/mount.h>
#import <sys/stat.h>

NSErrorDomain const MGGitDomain = @"MGGit";
static const off_t Largest = 1 << 20;   // larger files of a repository are not read by the program itself

NSString *MGSignLetter(MGSign sign) { return sign > MGSignConflict ? @"" : @[@"", @"•", @"D", @"M", @"N", @"R", @"!"][sign]; }

#pragma mark - Text

NSString *MGAfter(NSString *text, NSString *start) {
    return [text rangeOfString:start options:NSLiteralSearch | NSAnchoredSearch].length ? [text substringFromIndex:start.length] : nil;
}
NSString *MGBefore(NSString *text, NSString *end) {
    return [text rangeOfString:end options:NSLiteralSearch | NSAnchoredSearch | NSBackwardsSearch].length ? [text substringToIndex:text.length - end.length] : nil;
}
BOOL MGCut(NSString *text, NSString *mark, BOOL last, NSString **before, NSString **after) {
    NSRange at = text ? [text rangeOfString:mark options:NSLiteralSearch | (last ? NSBackwardsSearch : 0)] : NSMakeRange(NSNotFound, 0);
    if (at.location == NSNotFound) return NO;
    NSString *left = [text substringToIndex:at.location], *right = [text substringFromIndex:NSMaxRange(at)];
    if (before) *before = left;
    if (after) *after = right;
    return YES;
}
NSArray<NSString *> *MGSplit(NSString *text, NSString *mark, NSUInteger most) {
    NSMutableArray *parts = [NSMutableArray array];
    NSString *part;
    while (parts.count + 1 < most && MGCut(text, mark, NO, &part, &text)) [parts addObject:part];
    if (text) [parts addObject:text];
    return parts;
}
NSString *MGUTF8(NSData *data) {
    NSString *text = [[NSString alloc] initWithData:data ?: NSData.data encoding:NSUTF8StringEncoding];
    if (text) return text;
    // The bytes that are no text become question marks in diamonds.
    [NSString stringEncodingForData:data encodingOptions:@{ NSStringEncodingDetectionSuggestedEncodingsKey: @[@(NSUTF8StringEncoding)],
        NSStringEncodingDetectionUseOnlySuggestedEncodingsKey: @YES, NSStringEncodingDetectionAllowLossyKey: @YES } convertedString:&text usedLossyConversion:NULL];
    return text ?: [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
}
NSArray<NSString *> *MGParts(NSData *data) {
    NSMutableArray *parts = [NSMutableArray array];
    const char *at = data.bytes, *end = at + data.length;
    while (at < end) {
        const char *stop = memchr(at, 0, end - at) ?: end;
        [parts addObject:MGUTF8([NSData dataWithBytesNoCopy:(void *)at length:stop - at freeWhenDone:NO])];
        at = stop + 1;
    }
    return parts;
}
NSString *MGTrimmed(NSString *text) { return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; }
/// Only what Git takes for a space.
static NSString *Bare(NSString *text) { return [text stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t"]]; }
static NSString *Line(NSData *data) { return [MGUTF8(data) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]; }

NSString *MGJoined(NSString *folder, NSString *path) {
    if (!path.length || [path isEqualToString:@"."]) return folder;
    return !folder.length || [path characterAtIndex:0] == '/' ? path : [NSString stringWithFormat:MGBefore(folder, @"/") ? @"%@%@" : @"%@/%@", folder, path];
}
NSData *MGSmallFile(NSString *path) {
    struct stat st;
    // Asked first, because opening a pipe would wait for its other end, and a file in the cloud for the network.
    if (stat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_size > Largest || (st.st_flags & SF_DATALESS)) return nil;
    return [NSData dataWithContentsOfFile:path];
}

NSError *MGGitError(MGGitReason reason, NSString *details) {
    return [NSError errorWithDomain:MGGitDomain code:reason userInfo:details.length ? @{ @"details": [MGGitAddress cleaned:details] } : nil];
}
@implementation NSError (MGGit)
- (NSArray *)gitFound { return self.userInfo[@"found"]; }
- (NSArray *)gitFiles { return self.userInfo[@"files"]; }
- (NSString *)gitDetails { return self.userInfo[@"details"]; }
@end

#pragma mark - Addresses

@implementation MGGitAddress

+ (BOOL)isPlain:(NSString *)url {
    NSString *scheme;
    if (!url.length || [url characterAtIndex:0] == '-' || MGHas(url, @"::") || [url rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].length) return NO;
    return !MGCut(url, @"://", NO, &scheme, NULL) || [@[@"https", @"http", @"ssh", @"git", @"file"] containsObject:scheme];
}

+ (instancetype)address:(NSString *)url {
    MGGitAddress *a = [self new];
    a->_kind = MGGitServerFolder;
    a->_name = url;
    if (!url.length) { a->_kind = MGGitServerNone; a->_name = nil; return a; }
    NSString *scheme, *host, *path = @"", *before, *after;
    if (MGCut(url, @"://", NO, &scheme, &after)) {
        if ([scheme isEqualToString:@"file"]) { a->_name = after; return a; }
        if (!MGCut(after, @"/", NO, &host, &path)) host = after;
    } else {
        // "git@github.com:owner/name", but "./a:b" is a folder.
        if (!MGCut(url, @":", NO, &host, &path) || MGHas(host, @"/")) return a;
        scheme = @"ssh";
    }
    MGCut(host, @"@", YES, NULL, &host);
    host = host.lowercaseString;
    NSString *bare = host;
    if (MGAfter(host, @"[")) { if (MGCut(host, @"]", NO, &before, NULL)) bare = [before stringByAppendingString:@"]"]; }
    else MGCut(host, @":", NO, &bare, NULL);
    for (NSString *mark in @[@"?", @"#"]) MGCut(path, mark, NO, &path, NULL);
    path = [path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]];
    path = MGBefore(path, @".git") ?: path;
    if ([@[@"github.com", @"www.github.com", @"ssh.github.com"] containsObject:bare] && MGCut(path, @"/", NO, &before, &after) && !MGHas(after, @"/")) {
        a->_kind = MGGitServerGitHub;
        a->_name = path;
        a->_page = [@"https://github.com/" stringByAppendingString:[self escaped:path]];
        return a;
    }
    a->_kind = MGGitServerOther;
    a->_name = bare;
    if ([scheme isEqualToString:@"https"] && path.length) a->_page = [NSString stringWithFormat:@"https://%@/%@", host, path];
    return a;
}

+ (NSString *)escaped:(NSString *)text {
    NSMutableCharacterSet *plain = [NSMutableCharacterSet characterSetWithCharactersInString:@"-._~/"];
    [plain addCharactersInRange:NSMakeRange('a', 26)];
    [plain addCharactersInRange:NSMakeRange('A', 26)];
    [plain addCharactersInRange:NSMakeRange('0', 10)];
    return [text stringByAddingPercentEncodingWithAllowedCharacters:plain];
}

- (NSString *)pageOf:(NSString *)path version:(NSString *)version folder:(BOOL)isFolder {
    if (_kind != MGGitServerGitHub || !version.length) return nil;
    NSString *page = [NSString stringWithFormat:@"%@/%@/%@", _page, isFolder ? @"tree" : @"blob", [MGGitAddress escaped:version]];
    return path.length ? [NSString stringWithFormat:@"%@/%@", page, [MGGitAddress escaped:path]] : page;
}

+ (NSString *)cleaned:(NSString *)text {
    NSMutableString *out = [NSMutableString string];
    NSMutableCharacterSet *ends = [NSMutableCharacterSet characterSetWithCharactersInString:@"/'\""];
    [ends formUnionWithCharacterSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *before, *after;
    while (MGCut(text, @"://", NO, &before, &after)) {
        [out appendFormat:@"%@://", before];
        NSUInteger end = [after rangeOfCharacterFromSet:ends options:NSLiteralSearch].location;
        if (end == NSNotFound) end = after.length;
        NSRange at = [after rangeOfString:@"@" options:NSLiteralSearch | NSBackwardsSearch range:NSMakeRange(0, end)];
        text = at.length ? [after substringFromIndex:NSMaxRange(at)] : after;
    }
    [out appendString:text ?: @""];
    return out;
}
@end

#pragma mark - Settings

@implementation MGGitConfig {
    NSMutableArray<NSString *> *_strange, *_names, *_urls;
    NSMutableDictionary<NSString *, NSString *> *_first, *_remoteOf, *_mergeOf;
}

/// Settings that never start a program. A star stands for any name in quotes.
static BOOL IsHarmless(NSString *section, NSString *key) {
    static NSDictionary<NSString *, NSSet *> *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSDictionary<NSString *, NSString *> *lists = @{
            @"core": @"repositoryformatversion filemode bare logallrefupdates ignorecase precomposeunicode symlinks autocrlf eol safecrlf longpaths quotepath worktree",
            @"extensions": @"objectformat refstorage worktreeconfig", @"remote *": @"url pushurl fetch tagopt prune gh-resolved",
            @"branch *": @"remote merge rebase description vscode-merge-base", @"submodule *": @"url active", @"user": @"name email",
            @"pull": @"rebase ff", @"push": @"default autosetupremote", @"fetch": @"prune", @"init": @"defaultbranch", @"lfs": @"repositoryformatversion" };
        NSMutableDictionary *sets = [NSMutableDictionary dictionary];
        for (NSString *name in lists) sets[name] = [NSSet setWithArray:[lists[name] componentsSeparatedByString:@" "]];
        known = sets;
    });
    return [known[section] containsObject:key];
}

static BOOL IsWord(NSString *text, NSString *more, BOOL anyLetter) {
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar c = [text characterAtIndex:i];
        BOOL plain = c < 128 && isalnum(c);
        if (!plain && !(anyLetter && c >= 128 && [NSCharacterSet.alphanumericCharacterSet characterIsMember:c]) && [more rangeOfString:[NSString stringWithCharacters:&c length:1] options:NSLiteralSearch].location == NSNotFound) return NO;
    }
    return text.length > 0;
}

static NSString *Escaped(NSString *line) {
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < line.length; i++) {
        unichar c = [line characterAtIndex:i];
        if (c == '\r') [out appendString:@"\\r"];
        else if (c < 32 || (c >= 127 && c < 160)) [out appendFormat:@"\\u{%x}", c];
        else [out appendString:[NSString stringWithCharacters:&c length:1]];
    }
    return out;
}

+ (instancetype)parse:(NSData *)data {
    MGGitConfig *config = [self new];
    config->_strange = [NSMutableArray array]; config->_names = [NSMutableArray array]; config->_urls = [NSMutableArray array];
    config->_first = [NSMutableDictionary dictionary]; config->_remoteOf = [NSMutableDictionary dictionary]; config->_mergeOf = [NSMutableDictionary dictionary];
    NSString *text = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
    if (!text) { [config->_strange addObject:@"config"]; return config; }
    NSString *kind = nil, *name = nil;
    NSCharacterSet *control = [NSCharacterSet characterSetWithRange:NSMakeRange(0, 32)];
    NSMutableCharacterSet *controls = control.mutableCopy;
    [controls addCharactersInRange:NSMakeRange(127, 33)];
    [controls removeCharactersInString:@"\t"];
    for (__strong NSString *line in MGSplit(text, @"\n", NSUIntegerMax)) {
        line = Bare(MGBefore(line, @"\r") ?: line);
        unichar first = line.length ? [line characterAtIndex:0] : '#';
        if (first == '#' || first == ';') continue;
        if ([line rangeOfCharacterFromSet:controls options:NSLiteralSearch].length) [config->_strange addObject:Escaped(line)];
        else if (first == '[') {
            // [core] or [remote "origin"]
            NSString *inside = MGBefore(MGAfter(line, @"["), @"]"), *quoted;
            kind = inside;
            name = @"";
            if (MGCut(inside, @" ", NO, &kind, &quoted)) name = quoted.length > 1 ? MGBefore(MGAfter(quoted, @"\""), @"\"") : nil;
            if (!name || !IsWord(kind, @"-", NO) || MGHas(name, @"\"") || MGHas(name, @"\\")) { kind = nil; [config->_strange addObject:line]; }
            kind = kind.lowercaseString;
        } else if (!kind || ![config take:line of:kind name:name]) {
            [config->_strange addObject:!kind ? line : name.length ? [NSString stringWithFormat:@"%@.%@.%@", kind, name, line] : [NSString stringWithFormat:@"%@.%@", kind, line]];
        }
    }
    // A branch can name an address in place of a remote. A word is only a remote that is not there any more.
    for (NSString *branch in config->_remoteOf) {
        NSString *remote = config->_remoteOf[branch];
        if (remote.length && ![remote isEqualToString:@"."] && !config->_first[remote] && (MGAfter(remote, @"-") || !IsWord(remote, @"-_.", YES))) [config->_strange addObject:remote];
    }
    return config;
}

/// "key = value". Returns whether it is a harmless one.
- (BOOL)take:(NSString *)line of:(NSString *)kind name:(NSString *)name {
    NSString *key, *value;
    if (!MGCut(line, @"=", NO, &key, &value)) return NO;
    key = Bare(key).lowercaseString;
    value = Bare(value);
    if (!IsWord(key, @"-", NO) || !isalpha([key characterAtIndex:0])) return NO;
    for (NSString *mark in @[@"\"", @"\\", @"#", @";"]) if (MGHas(value, mark)) return NO;
    // To sign runs a program that the settings can choose. Not to sign runs nothing.
    if ([key isEqualToString:@"gpgsign"] && !name.length && ([kind isEqualToString:@"commit"] || [kind isEqualToString:@"tag"])) return [@[@"false", @"no", @"off", @"0"] containsObject:value.lowercaseString];
    if (!IsHarmless(name.length ? [kind stringByAppendingString:@" *"] : kind, key)) return NO;
    NSString *setting = [NSString stringWithFormat:@"%@.%@", kind, key];
    BOOL yes = [value caseInsensitiveCompare:@"true"] == NSOrderedSame;
    if ([setting isEqualToString:@"core.bare"]) { _isBare = yes; return yes || [value caseInsensitiveCompare:@"false"] == NSOrderedSame; }
    if ([setting isEqualToString:@"core.precomposeunicode"]) _composesNames = yes;
    else if ([setting isEqualToString:@"core.worktree"]) _worktree = value;
    else if ([setting isEqualToString:@"remote.url"]) {
        if (!_first[name]) { _first[name] = value; [_names addObject:name]; }
        [_urls addObject:value];
        return [MGGitAddress isPlain:value] && !MGAfter(name, @"-");
    } else if ([setting isEqualToString:@"remote.pushurl"]) { [_urls addObject:value]; return [MGGitAddress isPlain:value]; }
    else if ([setting isEqualToString:@"submodule.url"]) return [MGGitAddress isPlain:value];
    else if ([setting isEqualToString:@"branch.remote"]) _remoteOf[name] = value;
    else if ([setting isEqualToString:@"branch.merge"]) _mergeOf[name] = value;
    return YES;
}

- (NSArray *)unusual { return _strange; }
- (NSArray *)remotes { return _names; }
- (NSArray *)addresses { return _urls; }
- (NSString *)remoteFor:(NSString *)branch {
    NSString *own = branch ? _remoteOf[branch] : nil;
    return own && _first[own] ? own : _first[@"origin"] ? @"origin" : _names.firstObject;
}
- (MGGitAddress *)addressOfRemote:(NSString *)remote { return [MGGitAddress address:remote ? _first[remote] : nil]; }
- (MGGitAddress *)addressFor:(NSString *)branch { return [self addressOfRemote:[self remoteFor:branch]]; }
- (BOOL)upstreamOf:(NSString *)branch remote:(NSString **)remote name:(NSString **)name {
    NSString *own = branch ? _remoteOf[branch] : nil, *there = own && _first[own] ? MGAfter(_mergeOf[branch], @"refs/heads/") : nil;
    if (!there) return NO;
    if (remote) *remote = own;
    if (name) *name = there;
    return YES;
}
@end

#pragma mark - Places

@implementation MGGitFound
+ (instancetype)what:(NSString *)what hook:(NSString *)hook within:(NSString *)within {
    MGGitFound *found = [self new];
    found->_what = what; found->_hook = hook; found->_within = within;
    return found;
}
@end

static BOOL IsFolder(NSString *path) { struct stat st; return !stat(path.fileSystemRepresentation, &st) && S_ISDIR(st.st_mode); }

/// The path as the disk has it: without links, with the right capitals. nil for what is no folder on a disk of this Mac.
static NSString *RealFolder(NSString *folder) {
    int fd = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return nil;
    char path[MAXPATHLEN];
    struct statfs disk;
    BOOL good = !fstatfs(fd, &disk) && (disk.f_flags & MNT_LOCAL) && fcntl(fd, F_GETPATH, path) != -1;
    close(fd);
    return good ? @(path) : nil;
}

@implementation MGGitPlace

+ (instancetype)find:(NSString *)folder {
    NSString *at = folder.length ? RealFolder(folder) : nil;
    struct stat st;
    if (!at || stat(at.fileSystemRepresentation, &st)) return nil;
    for (NSString *part in at.pathComponents) if ([part caseInsensitiveCompare:@".git"] == NSOrderedSame) return nil;
    for (dev_t disk = st.st_dev; !stat(at.fileSystemRepresentation, &st) && st.st_dev == disk; at = at.stringByDeletingLastPathComponent) {
        MGGitPlace *place = [self at:at];
        if (place || at.length < 2) return place;
    }
    return nil;
}

+ (instancetype)at:(NSString *)root {
    NSString *own = MGJoined(root, @".git");
    struct stat st;
    if (lstat(own.fileSystemRepresentation, &st)) return nil;
    if (!IsFolder(own)) {   // another working folder of a repository, or a repository inside of another one
        NSString *line = MGAfter(Line(MGSmallFile(own)), @"gitdir: ");
        if (!line.length) return nil;
        own = MGJoined(root, line);
    }
    NSData *common = MGSmallFile(MGJoined(own, @"commondir"));
    return [self root:root own:own common:common ? MGJoined(own, Line(common)) : own];
}

+ (instancetype)bare:(NSString *)folder { return [self root:folder own:folder common:folder]; }

/// The same signs by which Git knows its folder. It passes over a broken one and goes on to the folders above.
+ (instancetype)root:(NSString *)root own:(NSString *)own common:(NSString *)common {
    NSData *text = MGSmallFile(MGJoined(own, @"HEAD"));
    BOOL detached = NO;
    if (!text || (!MGAfter(MGUTF8(text), @"ref: refs/") && !([self head:text detached:&detached] && detached))) return nil;
    if (!IsFolder(MGJoined(common, @"objects")) || !IsFolder(MGJoined(common, @"refs"))) return nil;
    MGGitPlace *place = [self new];
    place->_root = root; place->_own = own; place->_common = common;
    return place;
}

+ (NSString *)head:(NSData *)text detached:(BOOL *)detached {
    NSString *line = Line(text), *name = MGAfter(line, @"ref: refs/heads/");
    if (detached) *detached = NO;
    // A name that cannot exist stands there when branches are kept in the newer way.
    if (name) return name.length && ![name isEqualToString:@".invalid"] ? name : nil;
    if (line.length != 40 && line.length != 64) return nil;
    for (NSUInteger i = 0; i < line.length; i++) { unichar c = [line characterAtIndex:i]; if (c > 127 || !isxdigit(c)) return nil; }
    if (detached) *detached = YES;
    return [line substringToIndex:7];
}
- (NSString *)head:(BOOL *)detached { return [MGGitPlace head:MGSmallFile(MGJoined(_own, @"HEAD")) detached:detached]; }

- (MGGitConfig *)config { return [MGGitConfig parse:MGSmallFile(MGJoined(_common, @"config"))]; }

- (MGUnfinished)unfinished {
    NSArray *signs = @[@"rebase-merge", @"rebase-apply", @"MERGE_HEAD", @"CHERRY_PICK_HEAD", @"REVERT_HEAD", @"BISECT_LOG"];
    MGUnfinished what[] = { MGUnfinishedRebase, MGUnfinishedRebase, MGUnfinishedMerge, MGUnfinishedCherryPick, MGUnfinishedRevert, MGUnfinishedBisect };
    for (NSUInteger i = 0; i < signs.count; i++) if (!access(MGJoined(_own, signs[i]).fileSystemRepresentation, F_OK)) return what[i];
    return MGUnfinishedNone;
}

- (NSDate *)lastFetch {
    struct stat st;
    return stat(MGJoined(_own, @"FETCH_HEAD").fileSystemRepresentation, &st) ? nil : [NSDate dateWithTimeIntervalSince1970:st.st_mtime];
}

- (NSString *)relative:(NSString *)path {
    NSString *real = RealFolder(path);
    struct stat st;
    // A link is a file of the repository itself, wherever it leads.
    if ((real && ![real isEqualToString:_root] && !lstat(path.fileSystemRepresentation, &st) && S_ISLNK(st.st_mode)) || !real) {
        NSString *folder = RealFolder(path.stringByDeletingLastPathComponent);
        real = folder ? MGJoined(folder, path.lastPathComponent) : nil;
    }
    if (!real) return nil;
    NSString *rest = [real isEqualToString:_root] ? @"" : MGAfter(real, MGBefore(_root, @"/") ? _root : [_root stringByAppendingString:@"/"]);
    return self.config.composesNames ? rest.precomposedStringWithCanonicalMapping : rest;
}

- (BOOL)inCloud { return MGHas(_root, @"/Library/Mobile Documents/") || MGHas(_root, @"/Library/CloudStorage/"); }
- (BOOL)isEqual:(id)other { return [other isKindOfClass:MGGitPlace.class] && [_root isEqualToString:((MGGitPlace *)other)->_root] && [_own isEqualToString:((MGGitPlace *)other)->_own]; }
- (NSUInteger)hash { return _root.hash; }

/// Only Git knows if a strange setting is of any use, so all of them are found.
- (NSArray<MGGitFound *> *)unusual {
    MGGitConfig *shared = self.config;
    NSMutableArray<NSString *> *all = shared.unusual.mutableCopy;
    if (shared.worktree) {   // a repository inside of another one names its own folder there
        NSString *there = RealFolder(MGJoined(_own, shared.worktree));
        if (!there || ![there isEqualToString:RealFolder(_root)]) [all addObject:[@"core.worktree = " stringByAppendingString:shared.worktree]];
    }
    if (shared.isBare && ![_own isEqualToString:_root]) [all addObject:@"core.bare = true"];
    struct stat st;
    NSString *own = MGJoined(_own, @"config.worktree");
    if (!lstat(own.fileSystemRepresentation, &st)) {
        MGGitConfig *more = [MGGitConfig parse:MGSmallFile(own)];
        if (more.worktree) [all addObject:[@"core.worktree = " stringByAppendingString:more.worktree]];
        [all addObjectsFromArray:more.unusual];
    }
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *what in all) [found addObject:[MGGitFound what:what hook:nil within:nil]];
    return found;
}

/// Programs that Git runs before or after its work.
- (NSArray<MGGitFound *> *)hooks {
    NSString *folder = MGJoined(_common, @"hooks");
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil] sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *path = MGJoined(folder, name);
        struct stat st;
        if (MGBefore(name, @".sample") || stat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || !(st.st_mode & 0111)) continue;
        [found addObject:[MGGitFound what:name hook:path within:nil]];
    }
    return found;
}
@end

#pragma mark - Trust

@implementation MGGitTrust {
    NSString *_key;
    NSMutableArray<NSArray<NSString *> *> *_list;   // [sum, folder]
}

- (instancetype)initWithKey:(NSString *)key {
    self = [super init];
    _key = key;
    _list = [NSMutableArray array];
    for (id entry in key ? [NSUserDefaults.standardUserDefaults arrayForKey:key] : nil)
        if ([entry isKindOfClass:NSArray.class] && [entry count] == 2) [_list addObject:entry];
    return self;
}
+ (MGGitTrust *)shared {
    static MGGitTrust *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[MGGitTrust alloc] initWithKey:@"gitTrusted"]; });
    return shared;
}

/// Stands for the place, for the settings and for the contents of the hooks. nil when a hook cannot be read.
static NSString *Sum(MGGitPlace *place, NSArray<MGGitFound *> *found) {
    __block CC_SHA256_CTX sum;
    CC_SHA256_Init(&sum);
    void (^add)(NSData *) = ^(NSData *data) {
        uint64_t length = data.length;
        CC_SHA256_Update(&sum, &length, sizeof length);
        CC_SHA256_Update(&sum, data.bytes, (CC_LONG)data.length);
    };
    NSData *(^bytes)(NSString *) = ^(NSString *text) { return [text ?: @"" dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data; };
    add(bytes(place.root));
    add(bytes(place.common));
    for (MGGitFound *one in found) {
        add(bytes(one.within));
        add(bytes(one.what));
        if (!one.hook) continue;
        NSData *program = [NSData dataWithContentsOfFile:one.hook options:NSDataReadingMappedIfSafe error:nil];
        if (!program || program.length > UINT32_MAX) return nil;
        add(program);
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &sum);
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [text appendFormat:@"%02x", digest[i]];
    return text;
}

- (BOOL)has:(MGGitPlace *)place found:(NSArray<MGGitFound *> *)found {
    NSString *sum = Sum(place, found);
    @synchronized (self) { for (NSArray *entry in _list) if ([entry[0] isEqual:sum]) return YES; }
    return NO;
}
- (void)add:(MGGitPlace *)place found:(NSArray<MGGitFound *> *)found {
    NSString *sum = Sum(place, found);
    if (!sum) return;
    @synchronized (self) {
        if (![_list containsObject:@[sum, place.root]]) [_list addObject:@[sum, place.root]];
        [self save];
    }
}
- (void)remove:(NSString *)folder {
    @synchronized (self) {
        [_list filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *entry, id unused) { return ![entry[1] isEqual:folder]; }]];
        [self save];
    }
}
- (NSArray<NSString *> *)folders {
    NSMutableSet *all = [NSMutableSet set];
    @synchronized (self) { for (NSArray *entry in _list) [all addObject:entry[1]]; }
    return [all.allObjects sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
}
- (void)save { if (_key) [NSUserDefaults.standardUserDefaults setObject:_list.copy forKey:_key]; }
@end
