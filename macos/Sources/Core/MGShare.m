#import "MGShare.h"
#import "MGPack.h"
#import "MGFileOps.h"
#import "MGItem.h"
#import "MGLocalization.h"
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <copyfile.h>
#import <sys/stat.h>

#pragma mark Taking data out

typedef struct { const uint8_t *at; NSUInteger size; BOOL little; } Tiff;
static uint32_t Number(Tiff t, NSUInteger at, int bytes) {   // the caller has looked whether it is there
    uint32_t n = 0;
    for (int i = 0; i < bytes; i++) n |= (uint32_t)t.at[at + i] << 8 * (t.little ? i : bytes - 1 - i);
    return n;
}
enum { Turned = 0x0112, More = 0x8769, Taken = 0x9003, Zone = 0x9011 };
typedef struct { int turned; char taken[20], zone[7]; } Kept;

static void ReadFolder(Tiff t, NSUInteger at, BOOL inner, Kept *kept) {
    if (at + 2 > t.size) return;
    NSUInteger count = Number(t, at, 2);
    for (NSUInteger i = 0; i < count; i++) {
        NSUInteger e = at + 2 + i * 12;
        if (e + 12 > t.size) return;
        uint32_t tag = Number(t, e, 2), kind = Number(t, e + 2, 2), many = Number(t, e + 4, 4);
        if (!inner && tag == More && kind == 4) ReadFolder(t, Number(t, e + 8, 4), YES, kept);
        else if (!inner && tag == Turned && kind == 3) { int turned = Number(t, e + 8, 2); if (turned >= 2 && turned <= 8) kept->turned = turned; }
        else if (inner && (tag == Taken || tag == Zone) && kind == 2) {
            NSUInteger size = tag == Taken ? sizeof kept->taken : sizeof kept->zone, start = Number(t, e + 8, 4);
            if (many != size || start > t.size || t.size - start < size) continue;
            const char *text = (const char *)t.at + start;
            BOOL plain = !text[size - 1];
            for (NSUInteger k = 0; k + 1 < size; k++) plain &= text[k] && strchr("0123456789: +-", text[k]) != NULL;
            if (plain) memcpy(tag == Taken ? kept->taken : kept->zone, text, size);
        }
    }
}
/// Whatever is odd counts as not there.
static Kept ReadExif(const uint8_t *data, NSUInteger size) {
    Kept kept = { 0 };
    if (size < 8 || !((data[0] == 'I' && data[1] == 'I') || (data[0] == 'M' && data[1] == 'M'))) return kept;
    Tiff t = { data, size, data[0] == 'I' };
    ReadFolder(t, Number(t, 4, 4), NO, &kept);
    return kept;
}

static void Put(NSMutableData *d, uint32_t n, int bytes) { for (int i = bytes - 1; i >= 0; i--) { uint8_t b = n >> 8 * i; [d appendBytes:&b length:1]; } }
/// A new block with nothing else in it.
static NSData *WriteExif(Kept kept) {
    BOOL taken = kept.taken[0], zone = kept.zone[0], inner = taken || zone;
    if (!kept.turned && !inner) return NSData.data;
    NSMutableData *d = [NSMutableData dataWithBytes:"MM\0*" length:4];
    uint32_t first = (kept.turned != 0) + inner, second = 8 + 2 + 12 * first + 4, texts = second + 2 + 12 * (taken + zone) + 4;
    Put(d, 8, 4); Put(d, first, 2);
    if (kept.turned) { Put(d, Turned, 2); Put(d, 3, 2); Put(d, 1, 4); Put(d, kept.turned, 2); Put(d, 0, 2); }
    if (inner) { Put(d, More, 2); Put(d, 4, 2); Put(d, 1, 4); Put(d, second, 4); }
    Put(d, 0, 4);
    if (inner) {
        Put(d, taken + zone, 2);
        if (taken) { Put(d, Taken, 2); Put(d, 2, 2); Put(d, sizeof kept.taken, 4); Put(d, texts, 4); }
        if (zone) { Put(d, Zone, 2); Put(d, 2, 2); Put(d, sizeof kept.zone, 4); Put(d, texts + (taken ? sizeof kept.taken : 0), 4); }
        Put(d, 0, 4);
        if (taken) [d appendBytes:kept.taken length:sizeof kept.taken];
        if (zone) { [d appendBytes:kept.zone length:sizeof kept.zone]; Put(d, 0, 1); }
    }
    NSMutableData *all = [NSMutableData data];
    Put(all, 0xFFE1, 2);
    Put(all, (uint32_t)d.length + 8, 2);
    [all appendBytes:"Exif\0\0" length:6];
    [all appendData:d];
    return all;
}

/// Whether a part that is needed for the points has exactly the size that such a part has. Nothing can hide behind it then.
static BOOL IsShaped(int marker, const uint8_t *in, NSUInteger has) {
    NSUInteger at = 0;
    if (marker == 0xDB) { while (at < has) at += in[at] >> 4 ? 129 : 65; return at == has; }
    if (marker == 0xC4) {
        while (at + 17 <= has) { NSUInteger codes = 0; for (int i = 1; i <= 16; i++) codes += in[at + i]; at += 17 + codes; }
        return at == has;
    }
    if (marker == 0xDD || marker == 0xDC) return has == 2;
    if (marker == 0xCC) return has <= 32 && has % 2 == 0;
    if (marker == 0xDA) return has >= 6 && has == 4 + 2 * (NSUInteger)in[0];
    if (marker >= 0xC0 && marker <= 0xCF && marker != 0xC8) return has >= 9 && has == 6 + 3 * (NSUInteger)in[5];
    return NO;
}
/// The profile of the colours says how long it is; one in several parts only says how many.
static BOOL IsProfile(const uint8_t *in, NSUInteger has) {
    if (has < 14 + 128 || !in[12] || in[12] > in[13]) return NO;
    return in[13] > 1 || ((NSUInteger)in[14] << 24 | in[15] << 16 | in[16] << 8 | in[17]) == has - 14;
}

static NSData *CleanJPEG(const uint8_t *data, NSUInteger size) {
    NSMutableData *body = [NSMutableData dataWithCapacity:size];
    uint8_t jfif[18] = { 0xFF, 0xE0, 0, 16 };
    BOOL plain = NO, read = NO;
    Kept kept = { 0 };
    for (NSUInteger at = 2;;) {
        while (at + 1 < size && data[at] == 0xFF && data[at + 1] == 0xFF) at++;
        if (at + 4 > size || data[at] != 0xFF) return nil;
        int marker = data[at + 1];
        NSUInteger long_ = data[at + 2] << 8 | data[at + 3];
        if (long_ < 2 || size - at - 2 < long_ || marker == 0xD9) return nil;
        const uint8_t *inside = data + at + 4;
        NSUInteger has = long_ - 2;
        if (marker == 0xE1 && has > 6 && !memcmp(inside, "Exif\0\0", 6) && !read) { kept = ReadExif(inside + 6, has - 6); read = kept.turned || kept.taken[0] || kept.zone[0]; }
        else if (marker == 0xE0 && has >= 12 && !memcmp(inside, "JFIF\0", 5)) { if (!plain) memcpy(jfif + 4, inside, 12); plain = YES; }   // without the small picture
        else if (marker == 0xE2 && has >= 12 && !memcmp(inside, "ICC_PROFILE\0", 12)) { if (!IsProfile(inside, has)) return nil; [body appendBytes:data + at length:long_ + 2]; }
        else if (marker == 0xEE && has >= 5 && !memcmp(inside, "Adobe", 5)) { if (has != 12) return nil; [body appendBytes:data + at length:long_ + 2]; }
        else if ((marker >= 0xE0 && marker <= 0xEF) || marker == 0xFE) { }
        else if (IsShaped(marker, inside, has)) [body appendBytes:data + at length:long_ + 2];
        else return nil;
        at += 2 + long_;
        if (marker != 0xDA) continue;
        // The points go on until the next real mark.
        NSUInteger start = at;
        for (;;) {
            const uint8_t *mark = at < size ? memchr(data + at, 0xFF, size - at) : NULL;
            if (!mark || mark + 1 >= data + size) return nil;
            at = mark - data;
            if (!data[at + 1] || (data[at + 1] >= 0xD0 && data[at + 1] <= 0xD7)) at += 2;
            else if (data[at + 1] == 0xFF) at++;
            else break;
        }
        [body appendBytes:data + start length:at - start];
        if (data[at + 1] != 0xD9) continue;
        NSMutableData *all = [NSMutableData dataWithBytes:"\xFF\xD8" length:2];
        if (plain) [all appendBytes:jfif length:sizeof jfif];
        [all appendData:WriteExif(kept)];
        [all appendData:body];
        [all appendBytes:"\xFF\xD9" length:2];
        return all;
    }
}

static NSData *CleanPNG(const uint8_t *data, NSUInteger size) {
    static const char keep[] = "IHDR PLTE IDAT IEND tRNS gAMA cHRM sRGB iCCP cICP sBIT pHYs acTL fcTL fdAT ";
    NSMutableData *all = [NSMutableData dataWithCapacity:size];
    [all appendBytes:data length:8];
    for (NSUInteger at = 8;;) {
        if (size - at < 12) return nil;
        NSUInteger long_ = (NSUInteger)data[at] << 24 | data[at + 1] << 16 | data[at + 2] << 8 | data[at + 3];
        if (size - at - 12 < long_) return nil;
        char name[6] = { data[at + 4], data[at + 5], data[at + 6], data[at + 7], ' ', 0 };
        const char *known = strstr(keep, name);
        if (known && (known - keep) % 5 == 0) [all appendBytes:data + at length:long_ + 12];
        else if (!strcmp(name, "eXIf ") && ReadExif(data + at + 8, long_).turned) return nil;   // it has to be turned for good
        at += long_ + 12;
        if (!strcmp(name, "IEND ")) return all;
    }
}

NSData *MGCleanPicture(NSData *file) {
    const uint8_t *d = file.bytes;
    if (file.length > 4 && d[0] == 0xFF && d[1] == 0xD8 && d[2] == 0xFF) return CleanJPEG(d, file.length);
    if (file.length > 20 && !memcmp(d, "\x89PNG\r\n\x1a\n", 8)) return CleanPNG(d, file.length);
    return nil;
}

#pragma mark What a file is

MGShareKind MGShareKindOf(NSString *path) { return [MGFileOps isFolder:path] ? MGShareFolder : MGShareKindNamed(path); }
MGShareKind MGShareKindNamed(NSString *path) {
    UTType *type = [UTType typeWithFilenameExtension:path.pathExtension];
    return [type conformsToType:UTTypeImage] && ![type conformsToType:UTTypeSVG] && ![type conformsToType:UTTypePDF] ? MGSharePicture : [type conformsToType:UTTypeAudiovisualContent] && ![type conformsToType:UTTypeAudio] ? MGShareFilm : MGShareOther;
}

BOOL MGTellsPlace(NSString *path) {
    NSURL *url = [NSURL fileURLWithPath:path];
    if (MGShareKindOf(path) == MGShareFilm) {
        for (AVMetadataItem *i in [AVURLAsset URLAssetWithURL:url options:nil].metadata)
            if ([@[AVMetadataIdentifierQuickTimeMetadataLocationISO6709, AVMetadataIdentifierQuickTimeUserDataLocationISO6709, AVMetadataIdentifier3GPUserDataLocation] containsObject:i.identifier ?: @""]) return YES;
        return NO;
    }
    if (MGShareKindOf(path) != MGSharePicture) return NO;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return NO;
    NSDictionary *all = (__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(source, 0, NULL);
    CFRelease(source);
    NSDictionary *gps = all[(id)kCGImagePropertyGPSDictionary], *words = all[(id)kCGImagePropertyIPTCDictionary];
    return gps[(id)kCGImagePropertyGPSLatitude] || words[(id)kCGImagePropertyIPTCCity] || words[(id)kCGImagePropertyIPTCSubLocation];
}

#pragma mark Making copies

@implementation MGShareDesk
static NSString *folder;
+ (NSString *)path { return folder ?: [NSTemporaryDirectory() stringByAppendingPathComponent:@"MarGib Files to send"]; }
+ (void)setPath:(NSString *)path { folder = [path copy]; }
+ (NSString *)fresh {
    NSString *one = [self.path stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    return [NSFileManager.defaultManager createDirectoryAtPath:one withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil] ? one : nil;
}
+ (void)sweep {
    NSString *all = self.path;
    struct stat st;
    // Only folders with names from here, and never through a link.
    if (lstat(all.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid()) return;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:all error:nil]) {
        NSString *one = [all stringByAppendingPathComponent:name];
        if (![[NSUUID alloc] initWithUUIDString:name] || lstat(one.fileSystemRepresentation, &st) || !S_ISDIR(st.st_mode) || time(NULL) - st.st_birthtimespec.tv_sec < 24 * 3600) continue;
        [NSFileManager.defaultManager removeItemAtPath:one error:nil];
    }
    rmdir(all.fileSystemRepresentation);   // only when it is empty
}
@end

@implementation MGShareWork {
    NSArray<NSString *> *_paths;
    NSString *_folder;
    _Atomic BOOL _cancelled;
    _Atomic NSUInteger _ready;
    NSMutableSet<NSString *> *_names;
}

- (instancetype)initWithPaths:(NSArray<NSString *> *)paths clean:(BOOL)clean small:(BOOL)small {
    if (!(self = [super init])) return nil;
    _paths = paths;
    _clean = clean;
    _small = small;
    return self;
}
- (double)fraction { return _isDone ? 1 : _paths.count ? (double)_ready / _paths.count : 0; }

- (void)start:(void (^)(MGShareWork *))then {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("share", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, 0)); });
    dispatch_async(queue, ^{
        [self make];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_cancelled) { [self sweep]; return; }
            self->_isDone = YES;
            then(self);
        });
    });
}
- (void)cancel {
    _cancelled = YES;
    if (_isDone) [self sweep];   // otherwise as soon as the work has stopped
}
- (void)sweep {
    NSString *folder = _folder;
    _folder = nil;
    if (!folder) return;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
        rmdir(folder.stringByDeletingLastPathComponent.fileSystemRepresentation);
    });
}

/// A free name in the folder, which comes into being with the first file.
- (NSString *)placeFor:(NSString *)name {
    @synchronized (self) {
        if (!_folder) _folder = [MGShareDesk fresh];
        if (!_names) _names = [NSMutableSet set];
        NSString *base = name.stringByDeletingPathExtension, *end = name.pathExtension.length ? [@"." stringByAppendingString:name.pathExtension] : @"", *free = name;
        for (int i = 2; [_names containsObject:free.precomposedStringWithCanonicalMapping.lowercaseString]; i++) free = [NSString stringWithFormat:@"%@ %d%@", base, i, end];
        [_names addObject:free.precomposedStringWithCanonicalMapping.lowercaseString];
        return [_folder stringByAppendingPathComponent:free];
    }
}

- (void)fail:(NSError *)error { @synchronized (self) { if (!_error) _error = error; } }

- (BOOL)write:(NSData *)data to:(NSString *)path {
    NSError *error;
    if (path && [data writeToFile:path options:0 error:&error]) return YES;
    if (path) unlink(path.fileSystemRepresentation);
    [self fail:error ?: MGPosixError(errno, MGShareDesk.path)];
    return NO;
}

- (void)make {
    NSUInteger count = _paths.count;
    if (self.packs) {
        NSString *zip = [self placeFor:[(count == 1 ? _paths[0].lastPathComponent : L(@"Files")) stringByAppendingPathExtension:@"zip"]];
        NSError *error;
        NSArray<NSString *> *left;
        if (zip && [MGPack pack:_paths to:zip format:MGPackZip strength:MGPackNormal password:nil moved:^BOOL(int64_t done, int64_t all, NSString *name) { return !self->_cancelled; } skipped:&left error:&error]) _files = @[zip]; else { _files = @[]; [self fail:error ?: MGPosixError(errno, MGShareDesk.path)]; }
        _failed = left;
        [self weigh];
        return;
    }
    NSMutableArray *made = [NSMutableArray array];
    for (NSUInteger i = 0; i < count; i++) [made addObject:NSNull.null];
    dispatch_semaphore_t two = dispatch_semaphore_create(2);
    dispatch_group_t group = dispatch_group_create();
    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    for (NSUInteger i = 0; i < count && !_cancelled && !_error; i++) {
        dispatch_semaphore_wait(two, DISPATCH_TIME_FOREVER);
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool {
                NSString *file = self->_cancelled || self->_error ? nil : [self copyOf:self->_paths[i]];
                @synchronized (self) { if (file) made[i] = file; else if (!self->_cancelled && !self->_error) [failed addObject:self->_paths[i].lastPathComponent]; }
            }
            self->_ready++;
            dispatch_semaphore_signal(two);
        });
    }
    dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
    [made removeObjectIdenticalTo:NSNull.null];
    _files = made;
    _failed = failed;
    [self weigh];
}
- (void)weigh {
    struct stat st;
    for (NSString *file in _files) if (!stat(file.fileSystemRepresentation, &st)) _size += st.st_size;
}

/// The original when nothing has to change. What lies in a folder for temporary files may go away too soon.
- (NSString *)same:(NSString *)path {
    if (![path.stringByResolvingSymlinksInPath hasPrefix:[NSTemporaryDirectory().stringByResolvingSymlinksInPath stringByAppendingString:@"/"]]) return path;
    NSString *to = [self placeFor:path.lastPathComponent];
    if (to && !copyfile(path.fileSystemRepresentation, to.fileSystemRepresentation, NULL, COPYFILE_DATA | COPYFILE_EXCL)) return to;
    [self fail:MGPosixError(errno, path)];
    if (to) unlink(to.fileSystemRepresentation);
    return nil;
}

static BOOL IsClear(CGContextRef c) {
    const uint32_t *at = CGBitmapContextGetData(c);
    size_t wide = CGBitmapContextGetWidth(c), high = CGBitmapContextGetHeight(c), row = CGBitmapContextGetBytesPerRow(c) / 4;
    for (size_t y = 0; y < high; y++) for (size_t x = 0; x < wide; x++) if (at[y * row + x] >> 24 != 0xFF) return YES;
    return NO;
}

- (NSString *)copyOf:(NSString *)path {
    if (MGShareKindOf(path) != MGSharePicture) return [self same:path];
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    CGImageSourceRef source = data ? CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)@{ (id)kCGImageSourceShouldCache: @NO }) : NULL;
    if (!source) return self.clean ? nil : [self same:path];
    NSString *made = [self copyOf:path data:data source:source];
    CFRelease(source);
    return made;
}

- (NSString *)copyOf:(NSString *)path data:(NSData *)data source:(CGImageSourceRef)source {
    UTType *type = [UTType typeWithIdentifier:(__bridge NSString *)CGImageSourceGetType(source) ?: @""];
    NSMutableDictionary *about = [(__bridge_transfer NSDictionary *)CGImageSourceCopyPropertiesAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), NULL) mutableCopy];
    CGFloat side = MAX([about[(id)kCGImagePropertyPixelWidth] doubleValue], [about[(id)kCGImagePropertyPixelHeight] doubleValue]);
    if (!type || side < 1) return self.clean ? nil : [self same:path];
    BOOL jpeg = [type isEqual:UTTypeJPEG], png = [type isEqual:UTTypePNG], moves = CGImageSourceGetCount(source) > 1 && (png || [type isEqual:UTTypeWebP]);
    if ([type isEqual:UTTypeGIF] || (moves && !png)) return [self same:path];
    BOOL large = self.small && side > MGShareSide && !moves;
    if ((jpeg || png) && !large) {
        if (!self.clean) return [self same:path];
        NSData *clean = MGCleanPicture(data);
        if (clean) {
            NSString *to = [self placeFor:path.lastPathComponent];
            return [self write:clean to:to] ? to : nil;
        }
        if (moves) return nil;
    }

    // The picture has to be written again: smaller, or as a kind that everybody can open.
    CGImageRef image = CGImageSourceCreateThumbnailAtIndex(source, CGImageSourceGetPrimaryImageIndex(source), (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(large ? MGShareSide : side) });
    if (!image) return nil;
    size_t wide = CGImageGetWidth(image), high = CGImageGetHeight(image);
    CGColorSpaceRef own = CGImageGetColorSpace(image), space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    // A copy in full size keeps its colours. Those of film brightness are no picture for others.
    if (!large && own && CGColorSpaceGetModel(own) == kCGColorSpaceModelRGB && CGColorSpaceSupportsOutput(own) && !CGColorSpaceUsesITUR_2100TF(own) && !CGColorSpaceUsesExtendedRange(own)) { CGColorSpaceRelease(space); space = CGColorSpaceRetain(own); }
    CGContextRef c = CGBitmapContextCreate(NULL, wide, high, 8, 0, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(space);
    if (c) CGContextDrawImage(c, CGRectMake(0, 0, wide, high), image);
    CGImageRelease(image);
    if (!c) return nil;
    BOOL clear = IsClear(c);
    CGImageRef points = CGBitmapContextCreateImage(c);
    if (!clear && points) {   // without the empty fourth part
        CGImageRef full = CGImageCreate(wide, high, 8, 32, CGImageGetBytesPerRow(points), CGImageGetColorSpace(points), kCGImageAlphaNoneSkipFirst | kCGBitmapByteOrder32Little, CGImageGetDataProvider(points), NULL, NO, kCGRenderingIntentDefault);
        CGImageRelease(points);
        points = full;
    }
    CGContextRelease(c);
    if (!points) return nil;

    NSDictionary *exif = about[(id)kCGImagePropertyExifDictionary];
    NSMutableDictionary *put = [NSMutableDictionary dictionary];
    if (self.clean) {
        NSMutableDictionary *day = [NSMutableDictionary dictionary];
        for (id key in @[(id)kCGImagePropertyExifDateTimeOriginal, (id)kCGImagePropertyExifOffsetTimeOriginal]) if (exif[key]) day[key] = exif[key];
        if (day.count) put[(id)kCGImagePropertyExifDictionary] = day;
    } else {
        for (id key in @[(id)kCGImagePropertyExifDictionary, (id)kCGImagePropertyGPSDictionary, (id)kCGImagePropertyIPTCDictionary]) if (about[key]) put[key] = about[key];
        NSMutableDictionary *tiff = [about[(id)kCGImagePropertyTIFFDictionary] mutableCopy];
        [tiff removeObjectForKey:(id)kCGImagePropertyTIFFOrientation];
        if (tiff) put[(id)kCGImagePropertyTIFFDictionary] = tiff;
    }
    put[(id)kCGImageDestinationLossyCompressionQuality] = large ? @0.85 : @0.92;
    NSMutableData *out = [NSMutableData data];
    CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)out, (__bridge CFStringRef)(clear ? UTTypePNG : UTTypeJPEG).identifier, 1, NULL);
    if (to) CGImageDestinationAddImage(to, points, (__bridge CFDictionaryRef)put);
    BOOL good = to && CGImageDestinationFinalize(to);
    if (to) CFRelease(to);
    CGImageRelease(points);
    NSData *all = !good ? nil : self.clean ? MGCleanPicture(out) : out;   // macOS adds a few things of its own
    if (!all) return nil;
    NSString *file = [self placeFor:[path.lastPathComponent.stringByDeletingPathExtension stringByAppendingPathExtension:clear ? @"png" : jpeg ? path.pathExtension : @"jpg"]];
    return [self write:all to:file] ? file : nil;
}
@end

#pragma mark Places

@implementation MGSharePlace
@synthesize name = _name;

static NSString *const Chosen = @"sharePlaces", *const Own = @"shareOwn", *const Last = @"shareLast";

- (instancetype)initWith:(NSString *)ident name:(NSString *)name group:(MGShareGroup)group scheme:(NSString *)scheme address:(NSString *)address {
    if (!(self = [super init])) return nil;
    _ident = ident;
    _name = name;
    _group = group;
    _scheme = scheme.length ? scheme : nil;
    if ([address hasPrefix:@"/"]) _program = address; else if (address.length) _page = [NSURL URLWithString:address];
    return self;
}

/// Pages change. The card for dragging works with all of them, so nothing here knows more than an address.
static NSArray<MGSharePlace *> *Known(void) {
    static NSArray *known;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static const struct { const char *ident, *name; MGShareGroup group; const char *scheme, *page; } list[] = {
            { "messenger", "Messenger", MGShareTalk, "", "https://www.facebook.com/messages" },
            { "whatsapp", "WhatsApp", MGShareTalk, "whatsapp", "https://web.whatsapp.com/" },
            { "telegram", "Telegram", MGShareTalk, "tg", "https://web.telegram.org/" },
            { "discord", "Discord", MGShareTalk, "discord", "https://discord.com/app" },
            { "signal", "Signal", MGShareTalk, "sgnl", "" },
            { "viber", "Viber", MGShareTalk, "viber", "" },
            { "teams", "Teams", MGShareTalk, "msteams", "https://teams.microsoft.com/" },
            { "facebook", "Facebook", MGSharePublic, "", "https://www.facebook.com/" },
            { "instagram", "Instagram", MGSharePublic, "", "https://www.instagram.com/" },
            { "x", "X", MGSharePublic, "", "https://x.com/compose/post" },
            { "linkedin", "LinkedIn", MGSharePublic, "", "https://www.linkedin.com/feed/" },
            { "tiktok", "TikTok", MGSharePublic, "", "https://www.tiktok.com/upload" },
            { "pinterest", "Pinterest", MGSharePublic, "", "https://www.pinterest.com/pin-creation-tool/" },
            { "threads", "Threads", MGSharePublic, "", "https://www.threads.com/" },
            { "keep", "Google Keep", MGShareNotes, "", "https://keep.google.com/" },
            { "photos", "", MGShareNotes, "", "https://photos.google.com/" },
        };
        NSMutableArray *all = [NSMutableArray array];
        for (size_t i = 0; i < sizeof list / sizeof *list; i++)
            [all addObject:[[MGSharePlace alloc] initWith:@(list[i].ident) name:@(list[i].name) group:list[i].group scheme:@(list[i].scheme) address:@(list[i].page)]];
        known = all;
    });
    return known;
}
- (NSString *)name { return _name.length ? _name : L(@"Google Photos"); }

+ (NSArray<MGSharePlace *> *)all {
    NSMutableArray *all = [Known() mutableCopy];
    for (NSDictionary *one in [NSUserDefaults.standardUserDefaults arrayForKey:Own]) {
        if (![one isKindOfClass:NSDictionary.class] || ![one[@"id"] isKindOfClass:NSString.class] || ![one[@"name"] isKindOfClass:NSString.class] || !Good(one[@"address"])) continue;
        [all addObject:[[self alloc] initWith:one[@"id"] name:one[@"name"] group:MGShareOwn scheme:nil address:one[@"address"]]];
    }
    return all;
}
static BOOL Good(NSString *address) {
    if (![address isKindOfClass:NSString.class]) return NO;
    if ([address hasPrefix:@"/"]) return [address.pathExtension.lowercaseString isEqualToString:@"app"];
    NSURLComponents *parts = [NSURLComponents componentsWithString:address];
    return [parts.scheme.lowercaseString isEqualToString:@"https"] && parts.host.length && !parts.user && !parts.password;
}
+ (instancetype)named:(NSString *)ident { for (MGSharePlace *p in self.all) if ([p.ident isEqualToString:ident]) return p; return nil; }

+ (NSArray<MGSharePlace *> *)chosen {
    NSArray *names = [NSUserDefaults.standardUserDefaults stringArrayForKey:Chosen] ?: @[@"messenger", @"whatsapp", @"facebook", @"instagram", @"x", @"keep"];
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *name in names) { MGSharePlace *p = [self named:name]; if (p && all.count < 6) [all addObject:p]; }
    return all;
}
+ (void)setChosen:(NSArray<MGSharePlace *> *)places { [NSUserDefaults.standardUserDefaults setObject:[places valueForKey:@"ident"] forKey:Chosen]; }
+ (MGSharePlace *)last {
    MGSharePlace *p = [self named:[NSUserDefaults.standardUserDefaults stringForKey:Last]];
    return p && ![[self.chosen valueForKey:@"ident"] containsObject:p.ident] ? p : nil;
}
+ (void)setLast:(MGSharePlace *)place { [NSUserDefaults.standardUserDefaults setObject:place.ident forKey:Last]; }

+ (instancetype)once:(NSString *)name address:(NSString *)address {
    NSCharacterSet *space = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    name = [name stringByTrimmingCharactersInSet:space];
    address = [address stringByTrimmingCharactersInSet:space];
    if (address.length && ![address hasPrefix:@"/"] && ![address containsString:@":"]) address = [@"https://" stringByAppendingString:address];
    if (!name.length || !Good(address)) return nil;
    return [[self alloc] initWith:NSUUID.UUID.UUIDString name:name group:MGShareOwn scheme:nil address:address];
}
+ (instancetype)add:(NSString *)name address:(NSString *)address {
    MGSharePlace *p = [self once:name address:address];
    if (!p) return nil;
    NSArray *own = [NSUserDefaults.standardUserDefaults arrayForKey:Own] ?: @[];
    [NSUserDefaults.standardUserDefaults setObject:[own arrayByAddingObject:@{ @"id": p.ident, @"name": p.name, @"address": p.program ?: p.page.absoluteString }] forKey:Own];
    return p;
}
+ (void)remove:(MGSharePlace *)place {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *chosen = [self.chosen mutableCopy];
    [chosen filterUsingPredicate:[NSPredicate predicateWithFormat:@"ident != %@", place.ident]];
    self.chosen = chosen;
    [d setObject:[[d arrayForKey:Own] ?: @[] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *one, NSDictionary *b) { return ![one[@"id"] isEqual:place.ident]; }]] forKey:Own];
}
@end
