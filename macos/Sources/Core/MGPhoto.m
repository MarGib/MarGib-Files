#import "MGPhoto.h"
#import "MGLocalization.h"
#import <ImageIO/ImageIO.h>
#import <fcntl.h>
#import <sys/stat.h>

@implementation MGPhoto
+ (instancetype)path:(NSString *)path size:(int64_t)size date:(time_t)date {
    MGPhoto *p = [self new];
    p->path = path;
    p->name = path.lastPathComponent;
    p->size = size;
    p->date = date;
    return p;
}
- (NSString *)folder { return path.stringByDeletingLastPathComponent; }
@end

MGPhotoKind MGKindOf(NSString *name) {
    static NSDictionary<NSString *, NSNumber *> *kinds;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableDictionary *all = [NSMutableDictionary dictionary];
        for (NSString *e in [@"jpg jpeg png gif heic heif webp avif tif tiff bmp raw cr2 cr3 nef arw dng orf rw2 raf jxl" componentsSeparatedByString:@" "]) all[e] = @(MGPicture);
        for (NSString *e in [@"mp4 mov m4v 3gp avi mkv mts m2ts webm mpg" componentsSeparatedByString:@" "]) all[e] = @(MGFilm);
        all[@"aae"] = all[@"xmp"] = @(MGSide);
        kinds = all;
    });
    if ([name hasPrefix:@"."]) return MGNoPhoto;
    NSString *ending = name.pathExtension;
    return (kinds[ending] ?: kinds[ending.lowercaseString]).unsignedCharValue;
}

#pragma mark When

BOOL MGIsLikelyDate(time_t date) { return date >= 631152000 && date <= time(NULL) + 86400; }

/// The clock of the camera shows the time of the place where it was.
static time_t Local(int year, int month, int day, int hour, int minute, int second) {
    if (year < 1990 || year > 2200 || month < 1 || month > 12 || day < 1 || day > 31 || hour > 23 || minute > 59) return 0;
    struct tm t = { .tm_year = year - 1900, .tm_mon = month - 1, .tm_mday = day, .tm_hour = hour, .tm_min = minute, .tm_sec = MIN(second, 59), .tm_isdst = -1 };
    time_t date = mktime(&t);
    return t.tm_mday == day && MGIsLikelyDate(date) ? date : 0;
}

static int Number(const char *s, int digits) {
    int n = 0;
    for (int i = 0; i < digits; i++) { if (!isdigit((unsigned char)s[i])) return -1; n = n * 10 + s[i] - '0'; }
    return n;
}
static BOOL IsMark(char c) { return c == '-' || c == '_' || c == '.'; }

time_t MGDateInName(NSString *name) {
    char text[300] = { 0 };   // the zeros behind the end stop every look ahead
    if (![name getCString:text maxLength:256 encoding:NSUTF8StringEncoding]) return 0;
    for (const char *s = text; *s; s++) {
        if ((s > text && isdigit((unsigned char)s[-1])) || (*s != '1' && *s != '2')) continue;
        int year = Number(s, 4), mark = year > 0 && IsMark(s[4]);
        if (year < 1990) continue;
        int month = Number(s + 4 + mark, 2), day = month < 0 ? -1 : Number(s + 6 + 2 * mark, 2);
        if (day < 0 || (mark && !IsMark(s[7]))) continue;
        const char *end = s + 8 + 2 * mark, *time = end;
        // The time may follow. More digits are a number that only looks like a date.
        while (time < end + 4 && *time && !isdigit((unsigned char)*time)) time++;
        int hour = Number(time, 2), gap = hour >= 0 && !isdigit((unsigned char)time[2]), minute = hour < 0 ? -1 : Number(time + 2 + gap, 2), second = minute < 0 ? -1 : Number(time + 4 + 2 * gap, 2);
        BOOL hasTime = second >= 0 && hour < 24 && minute < 60 && second < 60;
        if (isdigit((unsigned char)*end) && !hasTime) continue;
        time_t date = hasTime ? Local(year, month, day, hour, minute, second) : Local(year, month, day, 12, 0, 0);
        if (date) return date;
    }
    return 0;
}

/// The date in the box `mvhd` inside of `moov`, which often lies at the end of a film.
static time_t DateOfFilm(int fd) {
    struct stat st;
    if (fstat(fd, &st)) return 0;
    int64_t at = 0, end = st.st_size;
    for (int boxes = 0; boxes < 200 && at + 8 <= end; boxes++) {
        uint8_t head[16];
        if (pread(fd, head, 16, at) < 16) return 0;
        int64_t size = OSReadBigInt32(head, 0), inside = at + 8;
        if (size == 1) { size = OSReadBigInt64(head, 8); inside += 8; }
        if (!memcmp(head + 4, "moov", 4)) { if (size > 0 && size < end - at) end = at + size; at = inside; continue; }
        if (!memcmp(head + 4, "mvhd", 4)) {
            uint8_t data[12];
            if (pread(fd, data, 12, inside) < 12) return 0;
            int64_t seconds = data[0] == 1 ? (int64_t)OSReadBigInt64(data, 4) : OSReadBigInt32(data, 4);
            time_t date = seconds > 2082844800 ? (time_t)(seconds - 2082844800) : 0;   // films count from the year 1904
            return MGIsLikelyDate(date) ? date : 0;
        }
        if (size < 8 || size > end - at) return 0;
        at += size;
    }
    return 0;
}

time_t MGDateInFile(NSString *path) {
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return 0;
    char start[13] = { 0 };
    BOOL isBox = pread(fd, start, 12, 0) == 12 && (!memcmp(start + 4, "ftyp", 4) || !memcmp(start + 4, "moov", 4) || !memcmp(start + 4, "wide", 4) || !memcmp(start + 4, "mdat", 4));
    BOOL isPhoto = isBox && !memcmp(start + 4, "ftyp", 4) && start[8] && strstr("heic heix mif1 msf1 avif hevc crx ", start + 8);
    time_t date = 0;
    if (isBox && !isPhoto) date = DateOfFilm(fd);
    close(fd);
    if (isBox && !isPhoto) return date;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFDictionaryRef)@{ (id)kCGImageSourceShouldCache: @NO });
    if (!source) return 0;
    NSDictionary *facts = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, (__bridge CFDictionaryRef)@{ (id)kCGImageSourceShouldCache: @NO }));
    CFRelease(source);
    NSDictionary *exif = facts[(id)kCGImagePropertyExifDictionary];
    NSString *taken = exif[(id)kCGImagePropertyExifDateTimeOriginal] ?: exif[(id)kCGImagePropertyExifDateTimeDigitized];
    int n[6];
    if (![taken isKindOfClass:NSString.class] || sscanf(taken.UTF8String, "%4d:%2d:%2d %2d:%2d:%2d", n, n + 1, n + 2, n + 3, n + 4, n + 5) != 6) return 0;
    return Local(n[0], n[1], n[2], n[3], n[4], n[5]);
}

time_t MGDateTaken(MGPhoto *photo, time_t written) {
    return written ?: MGDateInName(photo->name) ?: MGIsLikelyDate(photo->date) ? photo->date : 0;
}

#pragma mark Where

NSString *MGSafeName(NSString *name) {
    static NSCharacterSet *bad, *atEnd;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableCharacterSet *set = [NSMutableCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|"];
        [set formUnionWithCharacterSet:NSCharacterSet.controlCharacterSet];
        bad = set;
        atEnd = [NSCharacterSet characterSetWithCharactersInString:@". "];
    });
    if ([name rangeOfCharacterFromSet:bad].length) name = [[name componentsSeparatedByCharactersInSet:bad] componentsJoinedByString:@"_"];
    NSUInteger end = name.length;
    while (end && [atEnd characterIsMember:[name characterAtIndex:end - 1]]) end--;
    if (end < name.length) name = [name substringToIndex:end];
    while ([name lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 240) {   // room for a number
        NSString *ending = name.pathExtension, *stem = name.stringByDeletingPathExtension;
        if (ending.length > 20 || stem.length < 2) { name = [name substringToIndex:[name rangeOfComposedCharacterSequenceAtIndex:name.length - 1].location]; continue; }
        stem = [stem substringToIndex:[stem rangeOfComposedCharacterSequenceAtIndex:stem.length - 1].location];
        name = ending.length ? [stem stringByAppendingPathExtension:ending] : stem;
    }
    return name.length ? name : @"_";
}

NSString *MGNameKey(NSString *name) { return name.precomposedStringWithCanonicalMapping.lowercaseString; }

static NSString *const LayoutNames[] = { @"year-month", @"month", @"year", @"phone", @"none", @"below" };

@implementation MGOrder
- (instancetype)init { if ((self = [super init])) { _noDateFolder = @"_"; _base = @""; } return self; }

- (NSDictionary *)facts {
    NSMutableDictionary *d = [@{ @"layout": LayoutNames[self.layout], @"nodate": self.noDateFolder, @"base": self.base } mutableCopy];
    if (self.photosFolder && self.filmsFolder) { d[@"photos"] = self.photosFolder; d[@"films"] = self.filmsFolder; }
    if (self.keepsRepeated) d[@"repeated"] = @YES;
    if (self.replaces) d[@"replaces"] = @YES;
    return d;
}

+ (instancetype)facts:(NSDictionary *)d {
    MGOrder *o = [self new];
    for (int i = 0; i <= MGLayoutBelow; i++) if ([LayoutNames[i] isEqual:d[@"layout"]]) o.layout = i;
    o.noDateFolder = d[@"nodate"] ?: @"_";
    o.base = d[@"base"] ?: @"";
    o.photosFolder = d[@"photos"];
    o.filmsFolder = d[@"films"];
    o.keepsRepeated = [d[@"repeated"] boolValue];
    o.replaces = [d[@"replaces"] boolValue];
    return o;
}

- (NSString *)folderFor:(MGPhoto *)photo taken:(time_t)date film:(BOOL)film {
    NSString *top = self.photosFolder && self.filmsFolder ? MGSafeName(film ? self.filmsFolder : self.photosFolder) : @"";
    if (self.layout == MGLayoutNone) return top;
    if (self.layout == MGLayoutAsOnPhone || self.layout == MGLayoutBelow) {
        NSString *folder = photo.folder;
        if (self.base.length && ([folder isEqualToString:self.base] || [folder hasPrefix:[self.base stringByAppendingString:@"/"]])) folder = [folder substringFromIndex:self.base.length];
        for (NSString *part in [folder componentsSeparatedByString:@"/"]) if (part.length) top = [top stringByAppendingPathComponent:MGSafeName(part)];
        return top;
    }
    if (!date) return [top stringByAppendingPathComponent:MGSafeName(self.noDateFolder)];
    struct tm t;
    char text[32];
    localtime_r(&date, &t);
    strftime(text, sizeof text, self.layout == MGLayoutYearAndMonth ? "%Y/%Y-%m" : self.layout == MGLayoutMonth ? "%Y-%m" : "%Y", &t);
    return [top stringByAppendingPathComponent:@(text)];
}

static BOOL IsYear(NSString *n) { int year = n.length == 4 ? Number(n.UTF8String, 4) : 0; return year >= 1990 && year < 2200; }
static BOOL IsMonth(NSString *n) { const char *s = n.UTF8String; return strlen(s) == 7 && s[4] == '-' && Number(s, 4) > 0 && Number(s + 5, 2) > 0; }

+ (NSInteger)layoutOf:(NSString *)folder {
    NSString *year = nil;
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
        if (IsMonth(n)) return MGLayoutMonth;
        if (IsYear(n)) year = n;
    }
    if (!year) return -1;
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:[folder stringByAppendingPathComponent:year] error:nil]) if (IsMonth(n)) return MGLayoutYearAndMonth;
    return MGLayoutYear;
}
@end

#pragma mark The whole phone

@implementation MGPhoneFolder
@end

/// What the names of files that belong together have in common. "IMG_E1234" is the changed "IMG_1234".
static NSString *UnitName(NSString *path, NSString *name, MGPhotoKind kind) {
    NSString *folder = [path substringToIndex:path.length - path.lastPathComponent.length], *stem = name.stringByDeletingPathExtension;
    if (kind == MGSide && MGKindOf(stem)) stem = stem.stringByDeletingPathExtension;   // IMG_1.JPG.xmp
    stem = stem.lowercaseString;
    if (stem.length > 5 && [stem hasPrefix:@"img_e"] && isdigit([stem characterAtIndex:5])) stem = [@"img_" stringByAppendingString:[stem substringFromIndex:5]];
    return [folder stringByAppendingString:stem];
}

static BOOL IsIn(NSString *name, const char *list) {
    const char *s = name.lowercaseString.UTF8String, *found = strstr(list, s);
    size_t n = strlen(s);
    return n && found && (found == list || found[-1] == '|') && (found[n] == '|' || !found[n]);
}
static BOOL IsMain(NSString *n) { return IsIn(n, "dcim|pictures|movies"); }
static BOOL IsMessenger(NSString *n) { return IsIn(n, "whatsapp|whatsapp business|telegram|viber|signal|messenger|snapchat|instagram|tencent"); }
static BOOL IsKnown(NSString *n) { return IsMain(n) || IsIn(n, "download|android"); }

/// Cameras and iPhones begin a new folder again and again: 100APPLE, 202607__, 101_PANA. For people that is one.
static BOOL IsNumbered(NSString *n) {
    const char *s = n.UTF8String;
    return (strlen(s) == 8 && Number(s, 3) >= 100) || (strlen(s) >= 7 && strlen(s) <= 8 && Number(s, 6) > 0 && s[6] == '_');
}

/// The folder that stands for a file in the list: DCIM/Camera, Movies, Android/media/com.whatsapp.
static NSString *GroupOf(NSString *folder) {
    NSArray<NSString *> *parts = folder.pathComponents;
    NSInteger left = -1;
    NSUInteger n = 0;
    for (NSString *part in parts) {
        if (!left || ((left > 0 || parts.count == 1) && IsNumbered(part))) break;
        n++;
        left = left > 0 ? left - 1 : IsIn(part, "dcim|pictures") ? 1 : IsIn(part, "android") ? 2 : IsKnown(part) || IsMessenger(part) ? 0 : left;
    }
    return n == parts.count ? folder : [NSString pathWithComponents:[parts subarrayWithRange:NSMakeRange(0, n)]];
}

static BOOL IsUsual(NSString *group) {
    NSArray<NSString *> *parts = group.pathComponents;
    BOOL named = NO;
    for (NSUInteger i = 0; i < MIN(2, parts.count); i++) { if (IsMain(parts[i])) return YES; named |= IsKnown(parts[i]) || IsMessenger(parts[i]); }
    return !named;
}

/// What people call it.
static NSString *TitleOf(NSString *group) {
    NSString *last = group.lastPathComponent, *small = last.lowercaseString;
    if (!last.length || [small isEqualToString:@"dcim"] || [small isEqualToString:@"camera"]) return L(@"Camera");
    if ([small hasPrefix:@"screenshot"]) return L(@"Screenshots");
    if ([small hasPrefix:@"com.whatsapp"]) return [small hasSuffix:@"w4b"] ? @"WhatsApp Business" : @"WhatsApp";
    if ([small isEqualToString:@"org.telegram.messenger"]) return @"Telegram";
    return last;
}

@implementation MGAlbum
- (instancetype)initWithPhotos:(NSArray<MGPhoto *> *)photos {
    if (!(self = [super init])) return nil;
    _photos = photos.copy;
    NSUInteger n = photos.count, i = 0;
    units = calloc(n + 1, sizeof *units);
    members = calloc(n + 1, sizeof *members);
    unitOf = calloc(n + 1, sizeof *unitOf);
    folderOf = calloc(n + 1, sizeof *folderOf);
    NSMutableDictionary<NSString *, NSNumber *> *names = [NSMutableDictionary dictionaryWithCapacity:n], *groups = [NSMutableDictionary dictionary], *folders = [NSMutableDictionary dictionary];
    NSMutableArray<MGPhoneFolder *> *list = [NSMutableArray array];
    for (MGPhoto *p in _photos) {
        @autoreleasepool {
            MGPhotoKind kind = MGKindOf(p->name);
            NSString *name = UnitName(p->path, p->name, kind), *folder = p.folder;
            NSNumber *unit = names[name] ?: (names[name] = @(unitCount++)), *group = folders[folder];
            if (!group) {
                NSString *path = GroupOf(folder);
                if (!(group = groups[path])) {
                    groups[path] = group = @(list.count);
                    MGPhoneFolder *f = [MGPhoneFolder new];
                    f.path = path;
                    f.title = TitleOf(path);
                    f.usual = IsUsual(path);
                    [list addObject:f];
                }
                folders[folder] = group;
            }
            MGUnit *u = &units[unitOf[i] = unit.unsignedIntValue];
            u->count++;
            u->size += MAX(0, p->size);
            time_t date = MGDateTaken(p, 0);
            if (date && (!u->date || date < u->date)) u->date = date;
            u->hasPhoto |= kind == MGPicture;
            folderOf[i++] = group.unsignedShortValue;
            MGPhoneFolder *f = list[group.unsignedIntegerValue];
            f.count += kind == MGPicture || kind == MGFilm;
            f.size += MAX(0, p->size);
        }
    }
    uint32_t at = 0;
    for (uint32_t u = 0; u < unitCount; u++) { units[u].first = at; at += units[u].count; units[u].count = 0; }
    i = 0;
    for (MGPhoto *p in _photos) {
        MGUnit *u = &units[unitOf[i]];
        members[u->first + u->count++] = (uint32_t)i++;
        // The film of a Live Photo takes three seconds and is a part of the photo.
        BOOL live = u->hasPhoto && p->size >= 0 && p->size <= 50 << 20 && [p->name.pathExtension.lowercaseString isEqualToString:@"mov"];
        if (!live && MGKindOf(p->name) == MGFilm) u->hasFilm = YES;
    }
    // In the order of the list; the photos keep their numbers in step.
    NSArray<MGPhoneFolder *> *sorted = [list sortedArrayUsingComparator:^(MGPhoneFolder *a, MGPhoneFolder *b) {
        return a.usual != b.usual ? (a.usual ? NSOrderedAscending : NSOrderedDescending) : a.size != b.size ? (a.size > b.size ? NSOrderedAscending : NSOrderedDescending) : [a.path compare:b.path];
    }];
    uint16_t *place = calloc(list.count + 1, sizeof *place);
    for (NSUInteger f = 0; f < list.count; f++) place[f] = (uint16_t)[sorted indexOfObjectIdenticalTo:list[f]];
    for (NSUInteger k = 0; k < n; k++) folderOf[k] = place[folderOf[k]];
    free(place);
    _folders = sorted;
    return self;
}

- (void)dealloc { free(units); free(members); free(unitOf); free(folderOf); }
@end
