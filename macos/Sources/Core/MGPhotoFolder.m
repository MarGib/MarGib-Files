#import "MGPhotoFolder.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import <sys/stat.h>

static NSString *const Kind = @"folder:";

@interface MGPhotoFolder ()
@property (atomic) MGPhoneState state;
@property (atomic) NSArray<MGPhoto *> *photos;
@property (atomic) NSUInteger found;
@end

@implementation MGPhotoFolder { int _turn; dispatch_queue_t _queue; }

+ (instancetype)at:(NSString *)path {
    MGPhotoFolder *me = [self new];
    me->_path = path.stringByStandardizingPath;
    me->_queue = dispatch_queue_create("photos in a folder", DISPATCH_QUEUE_SERIAL);
    me.state = MGPhoneListing;
    return me;
}
+ (instancetype)known:(NSString *)identity { return [identity hasPrefix:Kind] ? [self at:[identity substringFromIndex:Kind.length]] : nil; }

- (NSString *)name { return [NSFileManager.defaultManager displayNameAtPath:_path]; }
- (NSString *)identity { return [Kind stringByAppendingString:_path]; }
- (NSString *)awayText { return L(@"The disk with the photos is not connected. Connect it and copying continues by itself."); }
- (BOOL)usesCloud { return NO; }
- (BOOL)mayDelete { return NO; }
- (BOOL)remove:(MGPhoto *)photo error:(NSError **)error { if (error) *error = nil; return NO; }

- (void)open { int turn; @synchronized (self) { turn = ++_turn; } [self look:turn]; }
- (void)close { @synchronized (self) { _turn++; } }
- (void)reconnect { self.photos = nil; [self open]; }

/// Reads the list, and then looks now and then whether the disk is still there. After it came back the list is read again.
- (void)look:(int)turn {
    __weak MGPhotoFolder *weak = self;
    dispatch_async(_queue, ^{
        MGPhotoFolder *me = weak;
        if (!me || turn != me->_turn) return;
        if (![MGFileOps isFolder:me->_path]) { me.state = MGPhoneAway; me.photos = nil; }
        else if (!me.photos) { me.state = MGPhoneListing; [me list:turn]; if (turn == me->_turn && me.photos) me.state = MGPhoneReady; }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), me->_queue, ^{ [weak look:turn]; });
    });
}

- (void)list:(int)turn {
    NSMutableArray<MGPhoto *> *all = [NSMutableArray array];
    self.found = 0;
    NSDirectoryEnumerator<NSURL *> *files = [NSFileManager.defaultManager enumeratorAtURL:[NSURL fileURLWithPath:_path] includingPropertiesForKeys:@[NSURLIsRegularFileKey, NSURLFileSizeKey, NSURLContentModificationDateKey]
                                                             options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants errorHandler:^BOOL(NSURL *u, NSError *e) { return YES; }];
    for (NSURL *url in files) @autoreleasepool {
        if (turn != _turn) return;
        NSDictionary *is = [url resourceValuesForKeys:@[NSURLIsRegularFileKey, NSURLFileSizeKey, NSURLContentModificationDateKey] error:nil];
        if (![is[NSURLIsRegularFileKey] boolValue] || MGKindOf(url.lastPathComponent) == MGNoPhoto) continue;
        NSArray *parts = url.pathComponents;   // may begin otherwise than `path`, for example with /private
        NSString *inside = [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(parts.count - files.level, files.level)]];
        [all addObject:[MGPhoto path:inside size:[is[NSURLFileSizeKey] longLongValue] date:(time_t)floor([is[NSURLContentModificationDateKey] timeIntervalSince1970])]];
        self.found = all.count;
    }
    self.photos = all;
}

- (NSString *)here:(MGPhoto *)photo { return [_path stringByAppendingPathComponent:photo->path]; }

- (NSArray<MGPhoto *> *)at:(NSString *)path {
    struct stat st;
    if (lstat([_path stringByAppendingPathComponent:path].fileSystemRepresentation, &st) || !S_ISREG(st.st_mode)) return @[];
    return @[[MGPhoto path:path size:st.st_size date:st.st_mtimespec.tv_sec]];
}

- (NSData *)read:(MGPhoto *)photo at:(int64_t)offset length:(int64_t)length error:(NSError **)error {
    int f = open([self here:photo].fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (f < 0) { if (error) *error = MGPosixError(errno, [self here:photo]); return nil; }
    fcntl(f, F_NOCACHE, 1);
    NSMutableData *data = [NSMutableData dataWithLength:length];
    ssize_t n = pread(f, data.mutableBytes, length, offset);
    if (n < 0 && error) *error = MGPosixError(errno, [self here:photo]);
    close(f);
    if (n < 0) return nil;
    data.length = n;
    return data;
}

- (BOOL)fetch:(MGPhoto *)photo to:(NSString *)path progress:(void (^)(int64_t))progress error:(NSError **)error {
    if (![NSFileManager.defaultManager copyItemAtPath:[self here:photo] toPath:path error:error]) return NO;
    if (progress) progress(MAX(0, photo->size));
    return YES;
}
@end
