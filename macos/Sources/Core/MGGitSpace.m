#import "MGGitSpace.h"
#import "MGDirectory.h"
#import "MGGitParts.h"
#import "MGLocalization.h"
#import "MGServer.h"
#import "MGTransfer.h"
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>

enum { Folder = 0040000, Link = 0120000, Submodule = 0160000 };
static NSString *const Start = @"git:";
/// How the content that Git LFS keeps on a server is described in the repository.
static const char LFS[] = "version https://git-lfs.github.com/spec/v1";
enum { LargestNote = 1024 };

/// What Git knows about a name.
@interface MGGitObject : NSObject { @public int mode; NSString *object; int64_t size; }
@end
@implementation MGGitObject
- (BOOL)isEqual:(id)other { return [other isKindOfClass:MGGitObject.class] && [object isEqualToString:((MGGitObject *)other)->object]; }
- (NSUInteger)hash { return object.hash; }
@end

/// Takes the output of "git cat-file --batch" apart: a line about each object, its bytes, and the end of a line.
@interface MGGitObjects : NSObject {
@public
    NSMutableData *line;
    int64_t left;            // bytes of the object that are still to come; -1 while a line is read
    BOOL ends;               // only the end of the line is missing
    void (^begun)(int64_t size);                  // -1: Git does not have it
    void (^more)(const char *bytes, NSUInteger length);
    void (^over)(void);
}
@end
@implementation MGGitObjects
- (instancetype)init { if ((self = [super init])) { line = [NSMutableData data]; left = -1; } return self; }
- (void)take:(const char *)bytes :(NSUInteger)length {
    while (length) {
        if (ends) { ends = NO; bytes++; length--; continue; }
        if (left < 0) {
            const char *stop = memchr(bytes, '\n', length);
            NSUInteger n = stop ? (NSUInteger)(stop - bytes) : length;
            [line appendBytes:bytes length:n];
            bytes += n; length -= n;
            if (!stop) return;
            bytes++; length--;
            NSArray<NSString *> *words = [MGUTF8(line) componentsSeparatedByString:@" "];
            line.length = 0;
            BOOL there = words.count == 3 && [words[1] isEqualToString:@"blob"];
            begun(there ? words[2].longLongValue : -1);
            if (!there) { over(); continue; }
            left = words[2].longLongValue;
        }
        NSUInteger n = (NSUInteger)MIN((int64_t)length, left);
        if (n) more(bytes, n);
        bytes += n; length -= n; left -= n;
        if (!left) { left = -1; ends = YES; over(); }
    }
}
@end

@implementation MGGitSpace {
    MGGit *_git;
    NSMutableDictionary<NSString *, MGGitObject *> *_known;   // by the path in the repository
}
@synthesize key = _key;
static MGGit *(^opens)(NSString *);
+ (void)setOpens:(MGGit *(^)(NSString *))block { opens = block; }
+ (MGGit *(^)(NSString *))opens { return opens; }

static NSString *Escaped(NSString *text) { return [text stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.alphanumericCharacterSet] ?: @""; }

+ (instancetype)new:(NSString *)key {
    NSArray<NSString *> *parts = [key componentsSeparatedByString:@":"];
    if (parts.count != 4) return nil;
    NSString *commit = parts[2];
    BOOL whole = (commit.length == 40 || commit.length == 64) && ![commit stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"]].length;
    NSString *root = parts[1].stringByRemovingPercentEncoding, *name = parts[3].stringByRemovingPercentEncoding;
    if (!whole || ![root hasPrefix:@"/"] || !name) return nil;
    MGGitSpace *s = [self alloc];
    if (!(s = [s init])) return nil;
    s->_key = key;
    s->_root = root;
    s->_commit = commit;
    s->_name = name;
    s->_known = [NSMutableDictionary dictionary];
    return s;
}

+ (NSString *)pathOf:(NSString *)folder in:(NSString *)root commit:(NSString *)commit called:(NSString *)name {
    return MGJoined([NSString stringWithFormat:@"%@%@:%@:%@", Start, Escaped(root), commit, Escaped(name)], folder);
}
+ (instancetype)at:(NSString *)path {
    id<MGSpace> s = [MGSpaces of:path];
    return [(id)s isKindOfClass:self] ? (id)s : nil;
}

- (NSString *)inside:(NSString *)path { return path.length > _key.length ? [path substringFromIndex:_key.length + 1] : @""; }

#pragma mark What a panel asks

- (NSString *)symbol { return @"clock.arrow.circlepath"; }
- (NSString *)titleOf:(NSString *)path { return path.length > _key.length ? path.lastPathComponent : [NSString stringWithFormat:@"%@ @ %@", _root.lastPathComponent, _name]; }
/// From the top it goes on to the folder of today.
- (NSString *)above:(NSString *)path { return path.length > _key.length ? path.stringByDeletingLastPathComponent : _root; }
- (NSString *)instead:(NSString *)path { return _facts ? nil : MGJoined(_root, [self inside:path]); }
- (NSString *)waits { return nil; }
- (BOOL)isAlbum:(NSString *)path { return NO; }
- (NSString *)refuses:(MGNeed)need {
    return need == MGNeedCopy ? nil : need == MGNeedRealPath ? L(@"This works only with files on a disk. Copy them first (F5).") : L(@"A version from the past can only be read.");
}
- (BOOL)isQuick:(MGItem *)item { enum { Quick = 200 << 20 }; return item->size <= Quick; }
- (NSData *)pictureOf:(MGItem *)item cancelled:(BOOL (^)(void))cancelled { return nil; }
- (void)enter {}
- (void)leave {}
- (void)forget { @synchronized (self) { if (!_facts) _git = nil; } }
- (NSString *)addressOf:(NSString *)path { NSString *inside = [self inside:path]; return [NSString stringWithFormat:@"%@:%@", _name, inside.length ? inside : @"."]; }
- (NSString *)note { return _facts ? [NSString stringWithFormat:L(@"Read only, %@"), [MGFormatDate(_facts.time) componentsSeparatedByString:@" "].firstObject] : nil; }

#pragma mark Asking Git

/// Words for errors that a panel shows.
static NSError *Said(NSError *e) {
    if (!e || ![e.domain isEqualToString:MGGitDomain]) return e;
    if (e.code == MGGitNotTrusted) return MGError(L(@"Git needs your consent in this repository first. Open its folder and any command from the Git menu."));
    return MGError(e.gitDetails.length ? e.gitDetails : L(@"Git could not do this."));
}

+ (NSError *)said:(NSError *)e { return e ? Said(e) : MGError(L(@"Git could not do this.")); }

- (MGGit *)ready:(NSError **)error {
    @synchronized (self) {
        if (!_git && opens) _git = opens(_root);
        if (!_git) {
            MGGitPlace *place = [MGGitPlace find:_root];
            MGGitProgram *program = [MGGitProgram find];
            if (!place || !program || ![place.root isEqualToString:_root]) { if (error) *error = MGError(L(@"The repository of this version is not there any more.")); return nil; }
            _git = [[MGGit alloc] initWithPlace:place program:program trust:MGGitTrust.shared];
        }
        if (!_facts) {
            NSError *e;
            MGGitAnswer *answer = [[_git ask:@[@"log", @"--max-count=1", @"--no-show-signature", @"--no-color", @"--encoding=UTF-8", @"-z", @"--format=%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%s", _commit, @"--"]] answer:&e];
            _facts = answer && !answer.code ? [MGGitCommit parse:answer.output].firstObject : nil;
            if (!_facts) { if (error) *error = answer ? MGError(L(@"This version is not in the repository any more.")) : Said(e); return nil; }
        }
        return _git;
    }
}

/// Git itself refuses to write such names to a disk, but a repository can hold them. APFS and HFS+ skip some letters nobody sees.
static BOOL IsAllowed(NSString *name) {
    if (!name.length || [name isEqualToString:@"."] || [name isEqualToString:@".."] || MGHas(name, @"/")) return NO;
    NSMutableString *plain = [NSMutableString string];
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar c = [name characterAtIndex:i];
        if (!((c >= 0x200c && c <= 0x200f) || (c >= 0x202a && c <= 0x202e) || (c >= 0x206a && c <= 0x206f) || c == 0xfeff)) [plain appendFormat:@"%C", c];
    }
    plain = plain.lowercaseString.mutableCopy;
    return ![plain isEqualToString:@".git"] && ![plain isEqualToString:@"git~1"];
}

/// The items of a tree; with `deep` everything below it. "100644 blob 3f2a…      12\tname"
- (NSMutableArray<MGItem *> *)tree:(NSString *)path deep:(BOOL)deep folders:(BOOL)folders cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGGit *git = [self ready:error];
    if (!git) return nil;
    NSString *inside = [self inside:path];
    MGGitObject *known;
    @synchronized (_known) { known = _known[inside]; }
    if (known && known->mode == Submodule) { if (error) *error = MGError(L(@"This folder is a repository of its own, so its files are not in this version.")); return nil; }
    NSMutableArray *words = [MGWords(@"ls-tree -l -z --full-tree") mutableCopy];
    if (deep) { [words addObject:@"-r"]; if (folders) [words addObject:@"-t"]; }
    [words addObject:known ? known->object : [NSString stringWithFormat:@"%@:%@", _commit, inside]];
    MGGitCall *call = [git ask:words];
    call.stop = cancelled;
    NSError *e;
    MGGitAnswer *answer = [call answer:&e];
    if (!answer || answer.code) { if (error) *error = answer ? MGError(L(@"This folder was not in this version.")) : e.code == MGGitCancelled ? [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil] : Said(e); return nil; }
    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    NSMutableDictionary<NSString *, MGGitObject *> *found = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *places = [NSMutableDictionary dictionary];
    time_t time = _facts.time;
    for (NSString *line in MGParts(answer.output)) @autoreleasepool {
        NSString *facts, *name;
        if (!MGCut(line, @"\t", NO, &facts, &name)) continue;
        int mode = 0;
        char kind[16], object[72], size[24];
        if (sscanf(facts.UTF8String, "%o %15s %71s %23s", &mode, kind, object, size) != 4) continue;
        BOOL allowed = YES;
        for (NSString *part in deep ? [name componentsSeparatedByString:@"/"] : @[name]) allowed &= IsAllowed(part);
        if (!allowed) continue;
        MGGitObject *entry = [MGGitObject new];
        entry->mode = mode;
        entry->object = @(object);
        entry->size = atoll(size);
        NSString *below = MGJoined(inside, name), *parent = deep ? name.stringByDeletingLastPathComponent : @"";
        NSString *directory = places[parent] ?: (places[parent] = MGJoined(path, parent));
        BOOL folder = mode == Folder || mode == Submodule;
        MGItem *it = [MGItem itemWithName:deep ? name.lastPathComponent : name directory:directory folder:folder];
        it->isRemote = YES;
        it->isPackage = NO;
        if (folder) it->kind = MGKindRemoteFolder;   // nobody knows when a folder was changed
        else { it->size = entry->size; it->sizeKnown = YES; it->modified = time; }
        it->mode = mode & 0111 ? 0755 : 0644;
        if (mode == Link) { it->attributes |= MGAttrLink; it->kind = MGKindLink; }
        if (mode == Submodule) it->ignored = YES;
        found[below] = entry;
        it->handle = entry;
        [it prepareSortKey];
        [items addObject:it];
    }
    @synchronized (_known) {
        // What is known already stays the same object, so that a list read again tells nothing new.
        for (MGItem *it in items) { NSString *p = [self inside:[it->directory stringByAppendingPathComponent:it->name]]; MGGitObject *old = _known[p]; if (old) it->handle = old; else _known[p] = it->handle; }
    }
    return items;
}

- (NSMutableArray<MGItem *> *)list:(NSString *)path flat:(BOOL)flat cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSMutableArray<MGItem *> *items = [self tree:path deep:flat folders:NO cancelled:cancelled error:error];
    if (!items) return nil;
    if (flat) [items filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, id x) { return !it->isFolder; }]];
    MGItem *parent = [MGItem parentItemForDirectory:path remote:YES];
    parent->leads = [self above:path];
    [items insertObject:parent atIndex:0];
    [MGDirectory updateSizeRatios:items];
    return items;
}
- (NSArray<MGItem *> *)below:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error { return [self tree:path deep:YES folders:YES cancelled:cancelled error:error]; }

- (int64_t)measure:(NSString *)path cancelled:(BOOL (^)(void))cancelled {
    NSArray<MGItem *> *all = [self tree:path deep:YES folders:NO cancelled:cancelled error:nil];
    int64_t size = 0;
    for (MGItem *it in all) size += it->isFolder ? 0 : it->size;
    return all ? size : -1;
}

#pragma mark Content

/// Whether a link stays in the folder that is copied. `deep` folders lie between them.
static BOOL StaysInside(NSString *target, int deep) {
    if (!target.length || [target hasPrefix:@"/"]) return NO;
    for (NSString *part in [target componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@".."]) { if (--deep < 0) return NO; }
        else if (part.length && ![part isEqualToString:@"."]) deep++;
    }
    return YES;
}

/// The bytes are exactly those that Git has: no line ends are changed, and no program of the repository runs.
- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    NSError *problem;
    MGGit *git = [self ready:&problem];
    MGJob *job = tally.job;
    if (!git) { [job report:problem]; return; }
    // Links come last, so that no file is ever written through one.
    NSMutableArray<MGLoad *> *queue = [NSMutableArray array], *links = [NSMutableArray array];
    NSMutableData *wanted = [NSMutableData data];
    for (MGLoad *l in loads) [((MGGitObject *)l->item->handle)->mode == Link ? links : queue addObject:l];
    [queue addObjectsFromArray:links];
    for (MGLoad *l in queue) [wanted appendData:[[((MGGitObject *)l->item->handle)->object stringByAppendingString:@"\n"] dataUsingEncoding:NSASCIIStringEncoding]];
    __block NSUInteger at = 0;
    __block int fd = -1;
    __block NSError *failed;
    __block NSMutableData *small;   // of a link, or of what may only be a note of Git LFS
    MGGitObjects *objects = [MGGitObjects new];
    BOOL (^write_)(const char *, NSUInteger) = ^BOOL(const char *bytes, NSUInteger length) {
        while (length) {
            ssize_t n = write(fd, bytes, length);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { failed = MGPosixError(errno, queue[at]->here.stringByDeletingLastPathComponent); return NO; }
            bytes += n; length -= n;
        }
        return YES;
    };
    BOOL (^open_)(void) = ^BOOL {
        fd = open(queue[at]->here.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, queue[at]->mode & 0100 ? 0755 : 0644);
        if (fd < 0) failed = MGPosixError(errno, queue[at]->here.stringByDeletingLastPathComponent);
        return fd >= 0;
    };
    objects->begun = ^(int64_t size) {
        MGLoad *l = queue[at];
        failed = size < 0 ? MGError([NSString stringWithFormat:L(@"%@: the content is not in this repository."), l->item->name]) : nil;
        small = nil;
        [tally now:l->item->name];
        if (failed) return;
        if (((MGGitObject *)l->item->handle)->mode == Link || size < LargestNote) small = [NSMutableData data];
        else open_();
    };
    objects->more = ^(const char *bytes, NSUInteger length) {
        [tally moved:length];
        if (small) { if (small.length <= PATH_MAX) [small appendBytes:bytes length:length]; }
        else if (!failed) write_(bytes, length);
    };
    objects->over = ^{
        MGLoad *l = queue[at];
        if (small && !failed) {
            if (((MGGitObject *)l->item->handle)->mode == Link) {
                NSString *target = [[NSString alloc] initWithData:small encoding:NSUTF8StringEncoding];
                if (!target || l->deep < 0 || !StaysInside(target, l->deep)) failed = MGError([NSString stringWithFormat:L(@"%@ is a link that leads out of the folder and was skipped."), l->item->name]);
                else if (symlink(target.fileSystemRepresentation, l->here.fileSystemRepresentation)) failed = MGPosixError(errno, l->here.stringByDeletingLastPathComponent);
            } else if (small.length >= sizeof LFS - 1 && !memcmp(small.bytes, LFS, sizeof LFS - 1)) failed = MGError([NSString stringWithFormat:L(@"%@: the content is on the LFS server and not in this repository."), l->item->name]);
            else if (open_()) write_(small.bytes, small.length);
        }
        if (fd >= 0) {
            struct timespec times[2] = { { 0, UTIME_NOW }, { l->modified, 0 } };
            if (!failed) futimens(fd, times);
            if (close(fd) && !failed) failed = MGPosixError(errno, l->here.stringByDeletingLastPathComponent);
            fd = -1;
        }
        if (failed) { unlink(l->here.fileSystemRepresentation); [job report:failed]; }
        else { [tally fileDone]; arrived(l); }
        at++;
    };
    MGGitCall *call = [git ask:@[@"cat-file", @"--batch"]];
    call.input = wanted;
    call.stop = ^BOOL { return job.state == MGJobCancelled; };
    call.received = ^(const char *bytes, NSUInteger length) { if (at < queue.count) [objects take:bytes :length]; };
    NSError *e;
    MGGitAnswer *answer = [call answer:&e];
    if (fd >= 0) { close(fd); unlink(queue[at]->here.fileSystemRepresentation); }
    if (at < queue.count && job.state != MGJobCancelled) [job report:answer ? answer.problem.gitDetails.length ? Said(answer.problem) : MGError(L(@"Git could not do this.")) : Said(e)];
}

- (BOOL)fetch:(MGItem *)item to:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    MGLoad *l = [MGLoad new];
    l->item = item;
    l->here = [path stringByAppendingString:@".part"];
    l->size = item->size;
    l->modified = item->modified;
    l->mode = 0600;
    MGJob *job = [MGJob new];
    __block BOOL whole = NO;
    MGGitObject *entry = item->handle;
    if (entry->mode == Link) {   // shown as what it says
        MGGit *git = [self ready:error];
        NSData *target = git ? [[git ask:@[@"cat-file", @"blob", entry->object]] run:error] : nil;
        return target && [target writeToFile:path options:0 error:error];
    }
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        [self fetch:@[l] tally:[[MGTally alloc] initWithJob:job bytes:l->size files:1] arrived:^(MGLoad *x) { whole = YES; }];
        dispatch_semaphore_signal(done);
    });
    while (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 50))) if (cancelled && cancelled()) [job cancel];
    if (whole && !rename(l->here.fileSystemRepresentation, path.fileSystemRepresentation)) return YES;
    unlink(l->here.fileSystemRepresentation);
    if (error && !(cancelled && cancelled())) { [job endWithDetail:@""]; *error = MGError(job.problem ?: job.errorCount ? job.detail : L(@"Git could not do this.")); }
    return NO;
}

#pragma mark Comparing

/// Reads a file to the end. With `turns` each CR LF becomes LF. How many bytes went on; -1 when it cannot be read.
static int64_t ReadAll(int fd, BOOL turns, BOOL (^cancelled)(void), void (^take)(const char *, NSUInteger)) {
    enum { Part = 1 << 17 };
    char *in = malloc(Part), *out = malloc(Part + 1);
    int64_t all = 0;
    BOOL waits = NO;
    ssize_t n;
    lseek(fd, 0, SEEK_SET);
    while ((n = read(fd, in, Part)) > 0 && !(cancelled && cancelled())) {
        const char *from = in;
        NSUInteger length = n;
        if (turns) {
            length = 0;
            for (ssize_t i = 0; i < n; i++) {
                if (waits && in[i] != '\n') out[length++] = '\r';
                waits = in[i] == '\r';
                if (!waits) out[length++] = in[i];
            }
            from = out;
        }
        all += length;
        if (take && length) take(from, length);
    }
    if (n <= 0 && waits) { all++; if (take) take("\r", 1); }
    free(in);
    free(out);
    return n ? -1 : all;
}

/// The mark of a content as Git counts it. The length has to be known at the beginning.
- (NSString *)mark:(int64_t)length from:(void (^)(void (^take)(const char *, NSUInteger)))read {
    BOOL large = _commit.length == 64;
    __block CC_SHA1_CTX one;
    __block CC_SHA256_CTX two;
    unsigned char sum[CC_SHA256_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"   // this is how Git names things, and nothing is kept safe with it
    void (^take)(const char *, NSUInteger) = ^(const char *bytes, NSUInteger n) { if (large) CC_SHA256_Update(&two, bytes, (CC_LONG)n); else CC_SHA1_Update(&one, bytes, (CC_LONG)n); };
    if (large) CC_SHA256_Init(&two); else CC_SHA1_Init(&one);
    char head[40];
    take(head, snprintf(head, sizeof head, "blob %lld", length) + 1);
    read(take);
    if (large) CC_SHA256_Final(sum, &two); else CC_SHA1_Final(sum, &one);
#pragma clang diagnostic pop
    NSMutableString *text = [NSMutableString string];
    for (int i = 0; i < (large ? CC_SHA256_DIGEST_LENGTH : CC_SHA1_DIGEST_LENGTH); i++) [text appendFormat:@"%02x", sum[i]];
    return text;
}

- (MGLikeness)item:(MGItem *)item like:(NSString *)file cancelled:(BOOL (^)(void))cancelled {
    MGGitObject *entry = item->handle;
    struct stat st;
    if (!entry || lstat(file.fileSystemRepresentation, &st)) return MGLikeDifferent;
    if (S_ISLNK(st.st_mode)) {
        char target[PATH_MAX];
        ssize_t n = entry->mode == Link ? readlink(file.fileSystemRepresentation, target, sizeof target) : -1;
        const char *bytes = target;
        return n >= 0 && [[self mark:n from:^(void (^take)(const char *, NSUInteger)) { take(bytes, n); }] isEqualToString:entry->object] ? MGLikeSame : MGLikeDifferent;
    }
    if (!S_ISREG(st.st_mode) || entry->mode == Link || entry->mode == Submodule || entry->mode == Folder) return MGLikeDifferent;
    if (st.st_size < entry->size) return MGLikeDifferent;
    if (st.st_flags & SF_DATALESS) return MGLikeUnknown;   // reading what is only in the cloud would download it
    int fd = open(file.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return MGLikeUnknown;
    MGLikeness like = MGLikeDifferent;
    if (st.st_size == entry->size) { if ([[self mark:st.st_size from:^(void (^take)(const char *, NSUInteger)) { ReadAll(fd, NO, cancelled, take); }] isEqualToString:entry->object]) like = MGLikeSame; }
    // Git may have stored a text with other line ends than those on the disk.
    else if (ReadAll(fd, YES, cancelled, nil) == entry->size && [[self mark:entry->size from:^(void (^take)(const char *, NSUInteger)) { ReadAll(fd, YES, cancelled, take); }] isEqualToString:entry->object]) like = MGLikeLineEnds;
    close(fd);
    return cancelled && cancelled() ? MGLikeUnknown : like;
}
@end
