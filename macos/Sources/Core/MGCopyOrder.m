#import "MGCopyOrder.h"
#import "MGCarry.h"
#import "MGDirectory.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGServerSpace.h"
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/vnode.h>

@implementation MGCopyOrder { NSMutableSet<NSString *> *_known; NSMutableArray<NSString *> *_late; }

+ (instancetype)paths:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move {
    MGCopyOrder *o = [self new];
    o->_paths = [paths copy];
    o->_folder = [folder copy];
    o->_move = move;
    o->_conflict = MGConflictKeepBoth;
    o->_known = [NSMutableSet set];
    o->_late = [NSMutableArray array];
    return o;
}

/// Accents can be written in two ways, and a disk may give back another one than it was given.
+ (NSString *)keyOf:(NSString *)path { return path.precomposedStringWithCanonicalMapping; }
- (NSString *)nameAt:(NSUInteger)index { return _names ? _names[index] : _paths[index].lastPathComponent; }
- (NSString *)targetAt:(NSUInteger)index { return [_folder stringByAppendingPathComponent:[self nameAt:index]]; }
- (NSUInteger)count { return _known.count; }

- (MGConflict)answerAt:(NSString *)path mixed:(BOOL)mixed {
    NSString *key = [MGCopyOrder keyOf:path];
    if (![_known containsObject:key]) { [self isLate:path.lastPathComponent]; return MGConflictKeepBoth; }
    NSNumber *own = _answers[key];
    MGConflict answer = own ? own.integerValue : _conflict;
    return mixed && answer != MGConflictSkip ? MGConflictKeepBoth : answer;
}
- (void)isLate:(NSString *)name { @synchronized (_late) { [_late addObject:name]; } }
- (NSArray<NSString *> *)late { @synchronized (_late) { return _late.copy; } }

#pragma mark Looking first

- (void)look:(NSString *)path at:(NSString *)target most:(NSUInteger)most into:(NSMutableArray<NSArray<MGItem *> *> *)found cancelled:(BOOL (^)(void))cancelled {
    struct stat from, to;
    if ((cancelled && cancelled()) || lstat(target.fileSystemRepresentation, &to) || lstat(path.fileSystemRepresentation, &from)) return;
    if (from.st_dev == to.st_dev && from.st_ino == to.st_ino) return;
    if (S_ISDIR(from.st_mode) && S_ISDIR(to.st_mode)) {
        @autoreleasepool {
            for (NSString *name in [[NSFileManager.defaultManager contentsOfDirectoryAtPath:path error:nil] sortedArrayUsingSelector:@selector(localizedStandardCompare:)])
                [self look:[path stringByAppendingPathComponent:name] at:[target stringByAppendingPathComponent:name] most:most into:found cancelled:cancelled];
        }
        return;
    }
    if (_only && !S_ISDIR(from.st_mode) && ![_only fits:path.lastPathComponent size:from.st_size known:S_ISREG(from.st_mode) modified:from.st_mtime]) return;
    [_known addObject:[MGCopyOrder keyOf:target]];
    if (found.count >= most) return;
    MGItem *new = [MGItem itemAtPath:path], *old = [MGItem itemAtPath:target];
    if (new && old) [found addObject:@[new, old]];
}

- (NSArray<NSArray<MGItem *> *> *)clashes:(NSUInteger)most cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    [_known removeAllObjects];
    if ([MGCarry carries:_paths to:_folder]) {
        NSMutableArray<NSString *> *targets = [NSMutableArray array];
        for (NSUInteger i = 0; i < _paths.count; i++) [targets addObject:[self targetAt:i]];
        NSArray<NSArray<MGItem *> *> *all = [MGCarry clashesOf:_paths at:targets only:_only taken:_known cancelled:cancelled error:error];
        return all.count > most ? [all subarrayWithRange:NSMakeRange(0, most)] : all;
    }
    NSMutableArray<NSArray<MGItem *> *> *found = [NSMutableArray array];
    for (NSUInteger i = 0; i < _paths.count; i++) [self look:_paths[i] at:[self targetAt:i] most:most into:found cancelled:cancelled];
    return cancelled && cancelled() ? nil : found;
}

static BOOL Sift(NSString *folder, MGPattern *only, NSUInteger *files, int64_t *bytes, BOOL (^cancelled)(void)) {
    if (cancelled && cancelled()) return NO;
    int fd = open(folder.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return YES;
    NSMutableArray<NSString *> *inside = [NSMutableArray array];
    MGEnumerateDirectory(fd, ^BOOL(const MGEntry *e) {
        @autoreleasepool {
            NSString *name = [NSString stringWithUTF8String:e->name];
            if (name && e->type == VDIR) [inside addObject:name];
            else if (name && [only fits:name size:e->size known:e->type == VREG modified:e->modified]) { ++*files; *bytes += e->size; }
        }
        return YES;
    });
    close(fd);
    for (NSString *name in inside) @autoreleasepool { if (!Sift([folder stringByAppendingPathComponent:name], only, files, bytes, cancelled)) return NO; }
    return YES;
}

- (BOOL)count:(NSUInteger *)files bytes:(int64_t *)bytes cancelled:(BOOL (^)(void))cancelled {
    *files = 0;
    *bytes = 0;
    if ([MGCarry carries:@[_paths.firstObject ?: @""] to:@"/"]) return [MGCarry count:_paths only:_only files:files bytes:bytes cancelled:cancelled];
    for (NSString *path in _paths) {
        struct stat st;
        if (cancelled && cancelled()) return NO;
        if (lstat(path.fileSystemRepresentation, &st)) continue;
        if (!S_ISDIR(st.st_mode)) {
            if (!_only || [_only fits:path.lastPathComponent size:st.st_size known:S_ISREG(st.st_mode) modified:st.st_mtime]) { ++*files; *bytes += st.st_size; }
        } else if (_only) { if (!Sift(path, _only, files, bytes, cancelled)) return NO; }
        else {
            NSUInteger n = 0;
            int64_t size = [MGDirectory measure:path files:&n cancelled:cancelled];
            if (size < 0) return NO;
            *files += n;
            *bytes += size;
        }
    }
    return YES;
}

#pragma mark Names and places

+ (NSError *)problemWith:(NSString *)name in:(NSString *)folder {
    NSError *e = [MGFileOps validateName:name];
    if (e || [MGSpaces of:folder]) return e;
    struct statfs fs;
    if (statfs([self standing:folder].fileSystemRepresentation, &fs)) return nil;
    static const char *const strict[] = { "msdos", "exfat", "ntfs", "smbfs" };
    BOOL windows = NO;
    for (size_t i = 0; i < sizeof strict / sizeof *strict; i++) windows |= !strcmp(fs.f_fstypename, strict[i]);
    if (!windows) return nil;
    NSRange bad = [name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"\\:*?\"<>|"]];
    if (bad.length) return MGError([NSString stringWithFormat:L(@"This disk does not allow “%@” in a name."), [name substringWithRange:bad]]);
    if ([name hasSuffix:@"."] || [name hasSuffix:@" "]) return MGError(L(@"On this disk a name cannot end with a dot or a space."));
    return nil;
}

+ (NSString *)standing:(NSString *)path {
    while (path.length > 1 && ![MGFileOps exists:path]) path = path.stringByDeletingLastPathComponent;
    return path;
}

- (MGJob *)start:(void (^)(MGJob *))completion { return [MGTransfer carryOut:self completion:completion]; }
@end
