#import "MGCopyDisk.h"
#import "MGFileOps.h"
#import <IOKit/IOKitLib.h>
#import <fcntl.h>
#import <sys/mman.h>
#import <sys/mount.h>
#import <sys/stat.h>

static NSString *Existing(NSString *path) {
    while (path.length > 1 && access(path.fileSystemRepresentation, F_OK)) path = path.stringByDeletingLastPathComponent;
    return path;
}

@implementation MGCopyDisk

+ (MGCopyDisk *)real {
    static MGCopyDisk *disk;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ disk = [self new]; });
    return disk;
}

static NSString *IdentityOf(NSURL *place) {
    NSString *own = nil;
    [place getResourceValue:&own forKey:NSURLVolumeUUIDStringKey error:nil];
    if (own.length) return own;
    struct statfs fs;
    if (statfs(place.fileSystemRepresentation, &fs)) return nil;
    if (!strncmp(fs.f_mntfromname, "/dev/", 5)) {   // no number of its own, and "disk4s1" may be "disk5s1" when it comes back
        NSString *name = nil;
        NSDate *made = nil;
        [place getResourceValue:&name forKey:NSURLVolumeNameKey error:nil];
        [place getResourceValue:&made forKey:NSURLVolumeCreationDateKey error:nil];
        return [NSString stringWithFormat:@"%s %@ %llu %.0f", fs.f_fstypename, name, fs.f_blocks * fs.f_bsize, made.timeIntervalSince1970];
    }
    return [NSString stringWithFormat:@"%s %s", fs.f_mntfromname, fs.f_mntonname];
}

- (NSString *)volumeOf:(NSString *)path {
    NSString *there = Existing(path);
    // "/Volumes/Photos/2026" without the disk "Photos" is only a folder of the system disk.
    NSArray<NSString *> *parts = path.pathComponents;
    if (parts.count > 2 && [parts[1] isEqualToString:@"Volumes"] && there.pathComponents.count < 3) return nil;
    return IdentityOf([NSURL fileURLWithPath:there]);
}

- (NSString *)mountOf:(NSString *)volume {
    for (NSURL *u in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:@[NSURLVolumeUUIDStringKey] options:0]) if ([IdentityOf(u) isEqualToString:volume]) return u.path;
    return nil;
}

- (NSString *)attachmentOf:(NSString *)path {
    struct statfs fs;
    if (statfs(Existing(path).fileSystemRepresentation, &fs) || strncmp(fs.f_mntfromname, "/dev/", 5)) return nil;
    io_service_t disk = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, fs.f_mntfromname + 5));
    uint64_t number = 0;   // never used twice until the next start of the system
    if (!disk) return nil;
    BOOL ok = !IORegistryEntryGetRegistryEntryID(disk, &number);
    IOObjectRelease(disk);
    return ok ? [NSString stringWithFormat:@"%llx %d.%d", number, fs.f_fsid.val[0], fs.f_fsid.val[1]] : nil;
}

- (MGRoom)roomAt:(NSString *)path {
    MGRoom room = { 0 };
    struct statfs fs, root;
    if (statfs(Existing(path).fileSystemRepresentation, &fs)) return room;
    BOOL system = !statfs(NSHomeDirectory().fileSystemRepresentation, &root) && !memcmp(&root.f_fsid, &fs.f_fsid, sizeof fs.f_fsid);
    room.free = (int64_t)fs.f_bavail * fs.f_bsize;
    room.block = fs.f_bsize;
    room.largestFile = !strcmp(fs.f_fstypename, "msdos") ? UINT32_MAX : INT64_MAX;
    room.reserve = (system ? 10LL : 1LL) << 30;
    return room;
}

- (BOOL)isLocal:(NSString *)path {
    NSURL *u = [NSURL fileURLWithPath:Existing(path)];
    NSNumber *local = nil, *cloud = nil;
    [u getResourceValue:&local forKey:NSURLVolumeIsLocalKey error:nil];
    [u getResourceValue:&cloud forKey:NSURLIsUbiquitousItemKey error:nil];
    NSString *library = [NSHomeDirectory() stringByAppendingPathComponent:@"Library"];
    for (NSString *f in @[@"CloudStorage", @"Mobile Documents"]) if ([MGFileOps isFolder:u.path inside:[library stringByAppendingPathComponent:f]]) return NO;
    return local.boolValue && !cloud.boolValue;
}

- (BOOL)write:(NSData *)data to:(int)file at:(int64_t)offset error:(NSError **)error {
    const char *bytes = data.bytes;
    for (size_t written = 0; written < data.length;) {
        ssize_t n = pwrite(file, bytes + written, data.length - written, offset + written);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) { if (error) *error = MGPosixError(n ? errno : EIO, nil); return NO; }
        written += n;
    }
    return YES;
}

- (BOOL)sync:(int)file { return !fsync(file) || errno == ENOTSUP || errno == EINVAL; }

- (BOOL)settle:(NSString *)path folders:(NSSet<NSString *> *)folders {
    for (NSString *f in folders) {
        int fd = open(f.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        BOOL ok = fd >= 0 && [self sync:fd];
        int why = errno;
        if (fd >= 0) close(fd);
        if (!ok && why != ENOENT) { errno = why; return NO; }   // what is gone is noticed when the copies are read
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NO;
    BOOL ok = !fcntl(fd, F_FULLFSYNC) || !fsync(fd);
    close(fd);
    return ok;
}

- (BOOL)readAgain:(NSString *)path piece:(size_t)piece each:(BOOL (^)(const void *, size_t))each error:(NSError **)error {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
    struct stat st;
    if (fd < 0 || fstat(fd, &st)) { if (error) *error = MGPosixError(errno, path); if (fd >= 0) close(fd); return NO; }
    void *buffer = NULL;
    int failed = posix_memalign(&buffer, getpagesize(), piece);
    if (!failed && st.st_size) {
        // F_NOCACHE alone still answers from the memory when something of the file is there.
        fsync(fd);
        void *map = mmap(NULL, (size_t)st.st_size, PROT_READ, MAP_SHARED, fd, 0);
        if (map != MAP_FAILED) { msync(map, (size_t)st.st_size, MS_INVALIDATE); munmap(map, (size_t)st.st_size); }
        fcntl(fd, F_NOCACHE, 1);
        fcntl(fd, F_RDAHEAD, 0);
    }
    for (off_t at = 0; !failed;) {
        size_t have = 0;
        while (have < piece) {
            ssize_t n = pread(fd, (char *)buffer + have, piece - have, at + have);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) failed = errno;
            if (n <= 0) break;
            have += n;
        }
        at += have;
        if (failed || !have || !each(buffer, have) || have < piece) break;
    }
    free(buffer);
    close(fd);
    if (failed && error) *error = MGPosixError(failed, path);
    return !failed;
}
@end
