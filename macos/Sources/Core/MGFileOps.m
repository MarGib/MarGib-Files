#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGLocalization.h"
#import <CoreServices/CoreServices.h>
#import <copyfile.h>
#import <fcntl.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/xattr.h>

NSError *MGError(NSString *message) {
    return [NSError errorWithDomain:@"MarGibFiles" code:1 userInfo:@{ NSLocalizedDescriptionKey: message }];
}

BOOL MGStaysInside(NSString *target, int deep) {
    if (!target.length || [target hasPrefix:@"/"]) return NO;
    BOOL named = NO;
    for (NSString *part in [target componentsSeparatedByString:@"/"]) {
        if ([part isEqualToString:@".."]) { if (named || --deep < 0) return NO; }
        else if (part.length && ![part isEqualToString:@"."]) named = YES;
    }
    return YES;
}

NSError *MGPosixError(int code, NSString *path) {
    NSString *text = path.length ? [NSString stringWithFormat:@"%@: %s", path.lastPathComponent, strerror(code)] : @(strerror(code));
    // The whole path is only for the problem log.
    return [NSError errorWithDomain:NSPOSIXErrorDomain code:code userInfo:path.absolutePath ? @{ NSLocalizedDescriptionKey: text, @"MGPath": path } : @{ NSLocalizedDescriptionKey: text }];
}

NSError *MGErrorFrom(NSString *message, NSError *why) {
    return [NSError errorWithDomain:@"MarGibFiles" code:1 userInfo:why ? @{ NSLocalizedDescriptionKey: message, NSUnderlyingErrorKey: why } : @{ NSLocalizedDescriptionKey: message }];
}

#define FAIL(e) do { NSError *_e = (e); if (error) *error = _e; return NO; } while (0)

@implementation MGFileOps

+ (BOOL)exists:(NSString *)path {
    struct stat st;
    return !lstat(path.fileSystemRepresentation, &st);
}

+ (BOOL)isFolder:(NSString *)path {
    struct stat st;
    return path.length && !stat(path.fileSystemRepresentation, &st) && S_ISDIR(st.st_mode);
}

+ (BOOL)isSameFile:(NSString *)a as:(NSString *)b {
    struct stat x, y;
    return !lstat(a.fileSystemRepresentation, &x) && !lstat(b.fileSystemRepresentation, &y)
        && x.st_dev == y.st_dev && x.st_ino == y.st_ino;
}

+ (BOOL)mayBeElsewhere:(NSString *)path {
    struct statfs *all, *disk = NULL;
    size_t longest = 0;
    const char *p = path.fileSystemRepresentation;
    for (int i = getmntinfo(&all, MNT_NOWAIT) - 1; i >= 0; i--) {
        size_t n = strlen(all[i].f_mntonname);
        if (n > longest && !strncmp(p, all[i].f_mntonname, n) && (n == 1 || p[n] == '/')) { longest = n; disk = all + i; }
    }
    struct stat st;   // NFS tells links apart
    return disk && !(disk->f_flags & MNT_LOCAL) && strncmp(disk->f_fstypename, "nfs", 3) && !lstat(p, &st) && S_ISDIR(st.st_mode);
}

+ (MGTwins)make:(BOOL (^)(NSString *))make other:(MGTwins (^)(NSString *))other take:(BOOL (^)(NSString *))take {
    NSString *name = [@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString];
    if (!make(name)) return MGTwinsDoubt;
    MGTwins same = other(name);
    BOOL was = take(name);
    return same == MGTwinsNo && !was ? MGTwinsDoubt : same;
}

+ (BOOL)isFar:(NSString *)path {
    struct statfs disk;
    return !statfs(path.fileSystemRepresentation, &disk) && !(disk.f_flags & MNT_LOCAL);
}

+ (BOOL)take:(NSString *)folder {
    BOOL gone = !rmdir(folder.fileSystemRepresentation);
    int code = errno;
    // Where a disk has no place for what macOS notes about a folder, that is a file of its own.
    if ([self isFar:folder.stringByDeletingLastPathComponent]) unlink([folder.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@"._" stringByAppendingString:folder.lastPathComponent]].fileSystemRepresentation);
    errno = code;
    return gone;
}

+ (MGTwins)folder:(NSString *)folder has:(NSString *)name {
    NSString *path = [folder stringByAppendingPathComponent:name];
    if (![self isFar:folder]) return [self take:path] ? MGTwinsYes : errno == ENOENT ? MGTwinsNo : MGTwinsDoubt;
    if (mkdir(path.fileSystemRepresentation, 0700)) return errno == EEXIST ? MGTwinsYes : MGTwinsDoubt;
    [self take:path];
    return MGTwinsNo;
}

+ (BOOL)isFolder:(NSString *)folder inside:(NSString *)ancestor {
    struct stat top, st;
    if (stat(ancestor.fileSystemRepresentation, &top)) return NO;
    char real[PATH_MAX];
    if (!realpath(folder.fileSystemRepresentation, real)) return NO;
    for (NSString *p = @(real);; p = p.stringByDeletingLastPathComponent) {
        if (!stat(p.fileSystemRepresentation, &st) && st.st_dev == top.st_dev && st.st_ino == top.st_ino) return YES;
        if (p.length <= 1) return NO;
    }
}

+ (NSString *)freePathFor:(NSString *)path { return [self freePathFor:path like:path]; }
+ (NSString *)freePathFor:(NSString *)path like:(NSString *)item { return [self freePathFor:path like:item taken:^BOOL(NSString *p) { return [self exists:p]; }]; }
+ (NSString *)freePathFor:(NSString *)path like:(NSString *)item taken:(BOOL (^)(NSString *))taken {
    if (!taken(path)) return path;
    // The name of a folder has no ending, "Version 1.2" becomes "Version 1.2 (1)", but an application is one too and has.
    NSNumber *package;
    if ([self isFolder:item]) [[NSURL fileURLWithPath:item isDirectory:YES] getResourceValue:&package forKey:NSURLIsPackageKey error:nil];
    NSString *ext = package && !package.boolValue ? @"" : path.pathExtension, *stem = ext.length ? path.stringByDeletingPathExtension : path;
    for (int i = 1;; i++) {
        NSString *s = [stem stringByAppendingFormat:@" (%d)", i];
        if (ext.length) s = [s stringByAppendingPathExtension:ext];
        if (!taken(s)) return s;
    }
}

+ (NSError *)validateName:(NSString *)name {
    if (!name.length || [name isEqualToString:@"."] || [name isEqualToString:@".."]) return MGError(L(@"Invalid name."));
    if ([name containsString:@"/"]) return MGError(L(@"A name cannot contain “/”."));
    if (strlen(name.fileSystemRepresentation) > NAME_MAX) return MGError(L(@"The name is too long."));
    return nil;
}

+ (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error {
    const char *a = from.fileSystemRepresentation, *b = to.fileSystemRepresentation;
    if (!renamex_np(a, b, RENAME_EXCL)) return YES;
    int code = errno;
    // Changing only the letter case hits the same file on a case-insensitive volume. Two hard links to one file also
    // share an inode, and rename() would silently do nothing for them, so the names have to match apart from case.
    if (code == EEXIST && [self isSameFile:from as:to] && [from caseInsensitiveCompare:to] == NSOrderedSame) {
        if (!rename(a, b)) return YES;
        code = errno;
    } else if (code == ENOTSUP) {   // volumes without exclusive rename, e.g. some network shares
        if ([self exists:to]) code = EEXIST;
        else if (!rename(a, b)) return YES;
        else code = errno;
    }
    FAIL(MGPosixError(code, to));
}

+ (BOOL)createEmptyFile:(NSString *)path error:(NSError **)error {
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
    if (fd < 0) FAIL(MGPosixError(errno, path));
    close(fd);
    return YES;
}

/// The new text is written next to the old one and takes its place as a whole, so a full disk or a power cut leaves
/// one of the two. Tags, permissions and dates of the file stay.
+ (BOOL)write:(NSData *)data to:(NSString *)path error:(NSError **)error {
    struct stat st;
    const char *old = path.fileSystemRepresentation;
    // Another name of the same file must see the change too, and a link must stay one: these are written in place.
    // So are files of somebody else, which would become ours, and files in folders that take no new ones.
    BOOL plain = !lstat(old, &st) && S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_uid == geteuid() && !(st.st_flags & UF_COMPRESSED) && !access(old, W_OK);
    NSString *fresh = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    const char *new = fresh.fileSystemRepresentation;
    int fd = plain ? open(new, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600) : -1;
    if (fd < 0) return [data writeToFile:path options:0 error:error];
    const char *bytes = data.bytes;
    size_t left = data.length;
    BOOL ok = YES;
    while (ok && left) {
        ssize_t n = write(fd, bytes, MIN(left, (size_t)1 << 26));
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) ok = NO;
        else { bytes += n; left -= n; }
    }
    ok = ok && (!fsync(fd) || errno == ENOTSUP || errno == EINVAL);
    int problem = errno;
    if (close(fd) && ok) { ok = NO; problem = errno; }
    // Some disks keep no permissions or tags; there the text alone counts.
    if (ok) {
        copyfile(old, new, NULL, COPYFILE_METADATA);
        [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: NSDate.date,
            NSFileCreationDate: [NSDate dateWithTimeIntervalSince1970:st.st_birthtimespec.tv_sec + st.st_birthtimespec.tv_nsec / 1e9] } ofItemAtPath:fresh error:nil];
        if (rename(new, old)) { ok = NO; problem = errno; }
    }
    if (!ok) { unlink(new); if (error) *error = MGPosixError(problem, path); }
    return ok;
}

+ (BOOL)copyFile:(NSString *)from to:(NSString *)to replace:(BOOL)replace error:(NSError **)error {
    if ([self isSameFile:from as:to]) FAIL(MGError(L(@"Source and destination are the same file.")));
    if (!replace && [self exists:to]) FAIL(MGPosixError(EEXIST, to));
    NSString *temp = [to.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                      [@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (copyfile(from.fileSystemRepresentation, temp.fileSystemRepresentation, NULL, COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW)) {
        int code = errno;
        unlink(temp.fileSystemRepresentation);
        FAIL(MGPosixError(code, from));
    }
    if (replace ? !rename(temp.fileSystemRepresentation, to.fileSystemRepresentation) : [self rename:temp to:to error:error]) return YES;
    int code = errno;
    unlink(temp.fileSystemRepresentation);
    FAIL(MGPosixError(code, to));
}

/// macOS marks the top of every folder that a cloud keeps, also the Desktop and Documents when iCloud synchronizes them.
static BOOL IsInICloud(NSString *path) {
    for (NSString *p = path.stringByDeletingLastPathComponent; p.length > 1; p = p.stringByDeletingLastPathComponent) {
        char owner[256] = "";
        if (getxattr(p.fileSystemRepresentation, "com.apple.file-provider-domain-id", owner, sizeof owner - 1, 0, 0) > 0) return !strncmp(owner, "com.apple.CloudDocs", 19);
    }
    return NO;
}

+ (NSString *)trashInICloud:(NSString *)path {
    NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Mobile Documents/.Trash"];
    if (!IsInICloud(path) || getxattr(trash.fileSystemRepresentation, "com.apple.fileprovider.trash", NULL, 0, 0, 0) < 0) return nil;
    NSString *name = path.lastPathComponent, *stem = name.stringByDeletingPathExtension, *ext = name.pathExtension;
    for (int i = 2; i < 1000; i++) {
        NSString *target = [trash stringByAppendingPathComponent:name];
        if (!renamex_np(path.fileSystemRepresentation, target.fileSystemRepresentation, RENAME_EXCL)) return target;
        if (errno != EEXIST) return nil;
        name = [NSString stringWithFormat:ext.length ? @"%@ %d.%@" : @"%@ %d", stem, i, ext];
    }
    return nil;
}

static BOOL IsRefusal(NSError *e) {
    if ([e.domain isEqualToString:NSCocoaErrorDomain]) return e.code == NSFileWriteNoPermissionError || e.code == NSFileReadNoPermissionError;
    return [e.domain isEqualToString:NSPOSIXErrorDomain] && (e.code == EPERM || e.code == EACCES);
}

/// macOS refuses the Trash for files in a cloud that another program made, although the user may delete them. iCloud
/// has a Trash of its own, where Finder puts them as well; for other clouds the older call still works.
+ (NSString *)trash:(NSString *)path error:(NSError **)error {
    NSURL *result;
    NSError *refusal;
    if ([NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:path] resultingItemURL:&result error:&refusal]) return result.path;
    if (IsRefusal(refusal)) {
        NSString *moved = [self trashInICloud:path];
        if (moved) return moved;
        char *target = NULL;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        OSStatus status = FSPathMoveObjectToTrashSync(path.fileSystemRepresentation, &target, kFSFileOperationDefaultOptions);
#pragma clang diagnostic pop
        if (status == noErr && target) moved = [NSFileManager.defaultManager stringWithFileSystemRepresentation:target length:strlen(target)];
        free(target);
        if (moved) return moved;
    }
    if (error) *error = refusal;
    return nil;
}

+ (BOOL)hasTrash:(NSString *)path {
    NSError *error;
    return [NSFileManager.defaultManager URLForDirectory:NSTrashDirectory inDomain:NSUserDomainMask appropriateForURL:[NSURL fileURLWithPath:path] create:NO error:&error]
        || error.code != NSFeatureUnsupportedError;
}

+ (NSArray<NSString *> *)remove:(NSArray<NSString *> *)paths permanently:(BOOL)permanently action:(MGAction *)action error:(NSError **)error {
    NSMutableArray *homeless = [NSMutableArray array];
    NSError *first = nil;
    for (NSString *path in paths) {
        NSError *e = nil;
        NSString *trash = permanently ? nil : [self trash:path error:&e];
        if (trash) [action trashed:path to:trash];
        if (trash || (permanently && [NSFileManager.defaultManager removeItemAtPath:path error:&e])) continue;
        if (!permanently && [e.domain isEqualToString:NSCocoaErrorDomain] && e.code == NSFeatureUnsupportedError) [homeless addObject:path];
        else first = first ?: e;
    }
    if (error) *error = first;
    return homeless;
}
@end
