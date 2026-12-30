#import "MGFetched.h"
#import <signal.h>
#import <stdatomic.h>
#import <sys/stat.h>

/// More than this is not kept. A larger file is worth a real copy.
static const int64_t Room = 500 << 20;

@interface MGWaiting : NSObject {
@public
    BOOL asked;
    _Atomic(BOOL) givenUp;
    NSMutableArray<void (^)(NSString *, NSError *)> *then;
}
@end
@implementation MGWaiting
@end

@implementation MGFetched {
    NSMutableDictionary<NSString *, NSString *> *_paths;    // by phone path, size and date
    NSMutableDictionary<NSString *, MGItem *> *_items;      // by the path here
    NSMutableArray<NSString *> *_order;                     // the oldest first
    NSMutableDictionary<NSString *, NSNumber *> *_sizes;
    NSMutableDictionary<NSString *, MGWaiting *> *_waiting;
    NSString *_folder;
    NSUInteger _count;
    _Atomic(NSUInteger) _picture;                           // only the last one is wanted
}

+ (MGFetched *)shared {
    static MGFetched *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [self new]; });
    return shared;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _paths = [NSMutableDictionary dictionary];
    _sizes = [NSMutableDictionary dictionary];
    _items = [NSMutableDictionary dictionary];
    _waiting = [NSMutableDictionary dictionary];
    _order = [NSMutableArray array];
    // One folder for each running program. What a crash has left goes now.
    NSString *top = [NSTemporaryDirectory() stringByAppendingPathComponent:@"MarGibFiles-fetched"];
    _folder = [top stringByAppendingPathComponent:@(getpid()).stringValue];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:top error:nil])
            if (name.intValue > 0 && kill(name.intValue, 0) && errno == ESRCH) [NSFileManager.defaultManager removeItemAtPath:[top stringByAppendingPathComponent:name] error:nil];
    });
    return self;
}

static NSString *Key(MGItem *item) { return [NSString stringWithFormat:@"%@\n%lld\n%ld", item.path, item->size, item->modified]; }

- (NSString *)known:(MGItem *)item {
    NSString *path = _paths[Key(item)];
    return path && !access(path.fileSystemRepresentation, R_OK) ? path : nil;
}

- (MGItem *)originOf:(NSString *)path { return _items[path]; }

- (void)bring:(MGItem *)item asked:(BOOL)asked then:(void (^)(NSString *, NSError *))then {
    NSString *known = [self known:item], *key = Key(item);
    MGWaiting *same = _waiting[key];
    if (!asked) for (NSString *other in _waiting) if (![other isEqualToString:key] && !_waiting[other]->asked) _waiting[other]->givenUp = YES;
    if (known) { then(known, nil); return; }
    if (same && !same->givenUp) { same->asked |= asked; [same->then addObject:then]; return; }
    id<MGSpace> space = [MGSpaces of:item.path];
    if (!space) { then(nil, nil); return; }
    MGWaiting *waiting = [MGWaiting new];
    waiting->asked = asked;
    waiting->then = [NSMutableArray arrayWithObject:then];
    _waiting[key] = waiting;
    [self makeRoomFor:item->size];
    NSString *path = [[_folder stringByAppendingPathComponent:@(++_count).stringValue] stringByAppendingPathComponent:item->name];
    __block NSError *error = nil;
    __block BOOL came = NO;
    MGBackground(^{
        NSError *e = nil;
        came = [space fetch:item to:path cancelled:^BOOL{ return waiting->givenUp; } error:&e];
        error = e;
    }, ^{
        if (self->_waiting[key] == waiting) [self->_waiting removeObjectForKey:key];
        if (came) {
            [self->_order removeObject:key];
            [self->_order addObject:key];
            lchmod(path.fileSystemRepresentation, 0400);   // no other program writes into it either: that would be lost
            self->_paths[key] = path;
            self->_items[path] = item;
            self->_sizes[key] = @(item->size);
        }
        for (void (^each)(NSString *, NSError *) in waiting->then) each(came ? path : nil, error);
    });
}

- (void)makeRoomFor:(int64_t)size {
    for (NSNumber *n in _sizes.allValues) size += n.longLongValue;
    while (size > Room && _order.count) {
        NSString *oldest = _order[0], *path = _paths[oldest];
        size -= _sizes[oldest].longLongValue;
        [_order removeObjectAtIndex:0];
        [_sizes removeObjectForKey:oldest];
        [_paths removeObjectForKey:oldest];
        [_items removeObjectForKey:path];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [NSFileManager.defaultManager removeItemAtPath:path.stringByDeletingLastPathComponent error:nil]; });
    }
}

- (void)pictureOf:(MGItem *)item then:(void (^)(NSImage *))then {
    id<MGSpace> space = [MGSpaces of:item.path];
    NSUInteger ticket = ++_picture;
    __block NSData *data = nil;
    MGBackground(^{ data = [space pictureOf:item cancelled:^BOOL{ return self->_picture != ticket; }]; }, ^{ then(data ? [[NSImage alloc] initWithData:data] : nil); });
}

- (NSString *)newFolder {
    NSString *path = [_folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    return path;
}

- (BOOL)stop {
    BOOL any = NO;
    for (MGWaiting *w in _waiting.allValues) if (w->asked && !w->givenUp) any = w->givenUp = YES;
    return any;
}

- (void)forget {
    for (MGWaiting *w in _waiting.allValues) w->givenUp = YES;
    [_paths removeAllObjects];
    [_sizes removeAllObjects];
    [_items removeAllObjects];
    [_order removeAllObjects];
    self.shown = nil;
    [NSFileManager.defaultManager removeItemAtPath:_folder error:nil];
}
@end
