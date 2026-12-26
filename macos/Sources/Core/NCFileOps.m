#import "NCFileOps.h"
#import "NCHistory.h"
#import "NCLocalization.h"
#import <copyfile.h>
#import <fcntl.h>
#import <sys/stat.h>

NSError *NCError(NSString *message) {
    return [NSError errorWithDomain:@"MarGibFiles" code:1 userInfo:@{ NSLocalizedDescriptionKey: message }];
}

NSError *NCPosixError(int code, NSString *path) {
    return NCError([NSString stringWithFormat:@"%@: %s", path.lastPathComponent, strerror(code)]);
}

#define FAIL(e) do { NSError *_e = (e); if (error) *error = _e; return NO; } while (0)

@implementation NCFileOps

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

+ (NSString *)freePathFor:(NSString *)path {
    if (![self exists:path]) return path;
    NSString *stem = path.stringByDeletingPathExtension, *ext = path.pathExtension;
    for (int i = 1;; i++) {
        NSString *s = [stem stringByAppendingString:i == 1 ? @"_copy" : [NSString stringWithFormat:@"_copy%d", i]];
        if (ext.length) s = [s stringByAppendingPathExtension:ext];
        if (![self exists:s]) return s;
    }
}

+ (NSError *)validateName:(NSString *)name {
    if (!name.length || [name isEqualToString:@"."] || [name isEqualToString:@".."]) return NCError(L(@"Invalid name."));
    if ([name containsString:@"/"]) return NCError(L(@"A name cannot contain “/”."));
    if (strlen(name.fileSystemRepresentation) > NAME_MAX) return NCError(L(@"The name is too long."));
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
    FAIL(NCPosixError(code, to));
}

+ (BOOL)createEmptyFile:(NSString *)path error:(NSError **)error {
    int fd = open(path.fileSystemRepresentation, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0644);
    if (fd < 0) FAIL(NCPosixError(errno, path));
    close(fd);
    return YES;
}

+ (BOOL)copyFile:(NSString *)from to:(NSString *)to replace:(BOOL)replace error:(NSError **)error {
    if ([self isSameFile:from as:to]) FAIL(NCError(L(@"Source and destination are the same file.")));
    if (!replace && [self exists:to]) FAIL(NCPosixError(EEXIST, to));
    NSString *temp = [to.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                      [@".nc-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    if (copyfile(from.fileSystemRepresentation, temp.fileSystemRepresentation, NULL, COPYFILE_ALL | COPYFILE_CLONE | COPYFILE_NOFOLLOW)) {
        int code = errno;
        unlink(temp.fileSystemRepresentation);
        FAIL(NCPosixError(code, from));
    }
    if (replace ? !rename(temp.fileSystemRepresentation, to.fileSystemRepresentation) : [self rename:temp to:to error:error]) return YES;
    int code = errno;
    unlink(temp.fileSystemRepresentation);
    FAIL(NCPosixError(code, to));
}

+ (NSString *)trash:(NSString *)path error:(NSError **)error {
    NSURL *result;
    return [NSFileManager.defaultManager trashItemAtURL:[NSURL fileURLWithPath:path] resultingItemURL:&result error:error] ? result.path : nil;
}

+ (NSUInteger)remove:(NSArray<NSString *> *)paths permanently:(BOOL)permanently action:(NCAction *)action error:(NSError **)error {
    NSUInteger removed = 0;
    NSError *first = nil;
    for (NSString *path in paths) {
        NSError *e = nil;
        NSString *trash = permanently ? nil : [self trash:path error:&e];
        if (trash) [action trashed:path to:trash];
        if (trash || (permanently && [NSFileManager.defaultManager removeItemAtPath:path error:&e])) removed++;
        else first = first ?: e;
    }
    if (error) *error = first;
    return removed;
}
@end
