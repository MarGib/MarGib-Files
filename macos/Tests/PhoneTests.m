// Tests of copying from a phone, with a phone and a disk that do everything that goes wrong with real ones.
//   ./build.sh test-phone
#import "MGErase.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGImport.h"
#import "MGLine.h"
#import "MGPhone.h"
#import "MGPhoneSpace.h"
#import "MGPhotoFolder.h"
#import "MGLocalization.h"
#import <ImageCaptureCore/ImageCaptureCore.h>
#import <ImageIO/ImageIO.h>
#import <copyfile.h>
#import <mach/mach.h>
#import <spawn.h>
#import <sys/mman.h>
#import <sys/stat.h>
#include "Checks.inc"

#pragma mark A phone

/// Every file has a content that follows from its number, so nothing has to be kept.
static void Fill(uint8_t *to, uint64_t seed, int64_t at, size_t length) {
    for (size_t i = 0; i < length;) {
        uint64_t x = (seed + (uint64_t)(at + i) / 8) * 0x9E3779B97F4A7C15ULL;
        x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
        x ^= x >> 27;
        size_t skip = (at + i) % 8, n = MIN(8 - skip, length - i);
        memcpy(to + i, (uint8_t *)&x + skip, n);
        i += n;
    }
}

/// A phone that falls silent for good when it is asked for something behind the end of a file, or for two things at once.
@interface MGFakePhone : NSObject <MGPhotoSource> {
@public
    NSMutableArray<MGPhoto *> *list;
    NSMutableDictionary<NSString *, NSNumber *> *seeds;   // by path
    NSMutableDictionary<NSString *, NSNumber *> *real;    // sizes, where the phone tells a wrong one
    NSMutableSet<NSString *> *unreadable, *onlyWhole;
    int reads, breaks, broken, reconnects, fetches, opened, replugs;
    int64_t sent;
    MGPhoneState now;
    _Atomic(int) inside;
    BOOL hung, shortAnswers, keepsAll, isApple, isCloud;
    NSMutableArray<NSString *> *removed;
    /// What the phone does with a request to delete: 1 deletes, 0 refuses, -1 deletes and falls silent, -2 only falls silent, -3 forgets to answer.
    int (^onRemove)(int n, MGPhoto *p);
    double slow;
    void (^onRead)(int n, MGPhoto *p, int64_t at);
    void (^onReconnect)(void);
    NSUInteger hides;      // so many files at the end of the list are not shown yet
    NSArray<MGPhoto *> *shown;
}
@end

@implementation MGFakePhone
- (instancetype)init {
    if ((self = [super init])) { list = [NSMutableArray array]; seeds = [NSMutableDictionary dictionary]; real = [NSMutableDictionary dictionary]; unreadable = [NSMutableSet set]; onlyWhole = [NSMutableSet set]; removed = [NSMutableArray array]; now = MGPhoneReady; }
    return self;
}
- (NSString *)name { return @"Test phone"; }
- (NSString *)identity { return @"serial-1"; }
- (MGPhoneState)state { @synchronized (self) { return hung ? MGPhoneStuck : now; } }
- (NSArray *)photos {
    @synchronized (self) {
        if (now != MGPhoneReady) return @[];
        NSArray *all = [list subarrayWithRange:NSMakeRange(0, list.count - MIN(hides, list.count))];
        if (![shown isEqualToArray:all]) shown = all;
        return shown;
    }
}
- (NSUInteger)found { return list.count; }
- (BOOL)usesCloud { return isCloud; }
- (BOOL)mayDelete { return !isApple; }
- (void)open { opened++; }
- (void)close { opened--; }
- (void)reconnect { reconnects++; @synchronized (self) { shown = nil; } if (onReconnect) onReconnect(); }
- (BOOL)remove:(MGPhoto *)p error:(NSError **)error {
    CHECK(++inside == 1, @"two calls at once");
    CHECK([[self at:p->path] containsObject:p] || [self at:p->path].count == 1, @"%@", p->path);
    int does = self.state != MGPhoneReady ? -2 : onRemove ? onRemove((int)removed.count, p) : 1;
    [removed addObject:p->path];
    @synchronized (self) {
        if (!keepsAll && (does == 1 || does == -1)) for (MGPhoto *q in [self at:p->path]) [list removeObjectIdenticalTo:q];
        if (does == -1 || does == -2) now = MGPhoneAway;
    }
    if (!does && error) *error = MGError(@"no");
    inside--;
    return does == 1;
}
- (NSArray<MGPhoto *> *)at:(NSString *)path {
    NSMutableArray *found = [NSMutableArray array];
    @synchronized (self) { for (NSUInteger i = 0; i + hides < list.count; i++) if ([list[i]->path isEqualToString:path]) [found addObject:list[i]]; }
    return found;
}
- (MGPhoto *)add:(NSString *)path size:(int64_t)size date:(time_t)date {
    MGPhoto *p = [MGPhoto path:path size:size date:date];
    if (!seeds[path]) seeds[path] = @(((uint64_t)path.hash * 31 + (uint64_t)size) << 20);
    [list addObject:p];
    return p;
}
- (void)become:(MGPhoneState)state for:(double)seconds {
    @synchronized (self) { now = state; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(seconds * NSEC_PER_SEC)), dispatch_get_global_queue(0, 0), ^{ @synchronized (self) { self->now = MGPhoneReady; self->hung = NO; } });
}
- (int64_t)sizeOf:(MGPhoto *)p { return real[p->path] ? real[p->path].longLongValue : p->size; }
- (NSData *)content:(MGPhoto *)p at:(int64_t)at length:(int64_t)length {
    NSMutableData *data = [NSMutableData dataWithLength:length];
    Fill(data.mutableBytes, seeds[p->path].unsignedLongLongValue, at, length);
    return data;
}
- (NSData *)read:(MGPhoto *)p at:(int64_t)at length:(int64_t)length error:(NSError **)error {
    CHECK(++inside == 1, @"two calls at once");
    @try {
        reads++;
        if (onRead) onRead(reads, p, at);
        if (slow) usleep((useconds_t)(slow * 1e6));
        if (self.state != MGPhoneReady) return nil;
        if (breaks && reads % breaks == 0) {
            broken++;
            [self become:(MGPhoneState[]){ MGPhoneAway, MGPhoneLocked, MGPhoneSilent, MGPhoneBusy }[broken % 4] for:0.02];
            return nil;
        }
        if ([unreadable containsObject:p->path] || [onlyWhole containsObject:p->path]) return nil;
        if (at + length > p->size || at < 0) { @synchronized (self) { hung = YES; } CHECK(NO, @"behind the end"); return nil; }
        length = MIN(length, [self sizeOf:p] - at);
        if (length <= 0) return nil;
        if (shortAnswers && reads % 3 == 0) length = MAX(1, length / 2);
        sent += length;
        return [self content:p at:at length:length];
    } @finally { inside--; }
}
- (BOOL)fetch:(MGPhoto *)p to:(NSString *)path progress:(void (^)(int64_t))progress error:(NSError **)error {
    CHECK(++inside == 1, @"two calls at once");
    fetches++;
    BOOL ok = ![unreadable containsObject:p->path] && self.state == MGPhoneReady && [[self content:p at:0 length:[self sizeOf:p]] writeToFile:path atomically:NO];
    if (!ok && error) *error = MGError(@"broken");
    inside--;
    return ok;
}
@end

#pragma mark A disk

@interface MGFakeDisk : MGCopyDisk {
@public
    BOOL away, other, readOnly;
    int64_t limit;        // full after so many bytes
    int64_t written, freeSpace, largest;
    int lies;             // writes that say yes and keep something else
    int writes;
    void (^onWrite)(int n);
    int connected;        // so many times
    BOOL isServer;
}
@end
@implementation MGFakeDisk
- (NSString *)attachmentOf:(NSString *)path { return away || isServer ? nil : [NSString stringWithFormat:@"%d", connected]; }
- (BOOL)isLocal:(NSString *)path { return !isServer; }
- (NSString *)volumeOf:(NSString *)path { return away ? nil : other ? @"another" : @"disk-1"; }
- (NSString *)mountOf:(NSString *)volume { return nil; }
- (MGRoom)roomAt:(NSString *)path { return (MGRoom){ .free = freeSpace ?: 1LL << 50, .block = 4096, .largestFile = largest ?: INT64_MAX }; }
- (BOOL)write:(NSData *)data to:(int)file at:(int64_t)offset error:(NSError **)error {
    writes++;
    if (onWrite) onWrite(writes);
    if (away || readOnly) { *error = MGPosixError(away ? EIO : EROFS, nil); return NO; }
    if (limit && written + (int64_t)data.length > limit) { *error = MGPosixError(ENOSPC, nil); return NO; }
    written += data.length;
    if (lies) {
        lies--;
        NSMutableData *wrong = data.mutableCopy;
        ((uint8_t *)wrong.mutableBytes)[data.length / 2] ^= 1;
        data = wrong;
    }
    return [super write:data to:file at:offset error:error];
}
@end

/// A real one that may be filled to the end.
@interface MGRoomyDisk : MGCopyDisk
@end
@implementation MGRoomyDisk
- (MGRoom)roomAt:(NSString *)path { MGRoom room = [super roomAt:path]; room.reserve = 0; return room; }
@end

#pragma mark Helpers

static NSString *Journals(void) { return P(@"journals"); }

static MGJournal *JournalFor(MGFakePhone *phone, NSArray<MGPhoto *> *photos, NSString *to, MGOrder *order, MGCopyDisk *disk) {
    MGJournal *j = [MGJournal new];
    j.phone = phone.identity;
    j.phoneName = phone.name;
    j.target = P(to);
    j.volume = [disk volumeOf:j.target] ?: @"disk-1";
    j.mount = @"/";
    j.order = order;
    NSError *error = nil;
    CHECK([j beginWith:photos in:Journals() error:&error], @"%@", error);
    return j;
}

static __weak MGImport *ended;   // the last one that has said so
static MGImport *Begin(MGFakePhone *phone, MGJournal *journal, MGCopyDisk *disk) {
    return [MGImport importInto:journal from:phone disk:disk completion:^(MGImport *i) { ended = i; }];
}
static void Wait(MGImport *import) {
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    while (ended != import && CFAbsoluteTimeGetCurrent() - start < 400) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
    CHECK(ended == import && import.finished, @"it hangs: %@ %@", import.current, import.problem);
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.002]];
}
static MGOrder *Flat(void) { MGOrder *o = [MGOrder new]; o.layout = MGLayoutNone; return o; }
static MGImport *Import(MGFakePhone *phone, NSString *to, MGOrder *order, MGCopyDisk *disk) {
    MGImport *i = Begin(phone, JournalFor(phone, phone->list, to, order ?: Flat(), disk ?: MGCopyDisk.real), disk ?: MGCopyDisk.real);
    Wait(i);
    return i;
}
static NSArray<NSString *> *FilesIn(NSString *folder) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *f in [NSFileManager.defaultManager enumeratorAtPath:P(folder)]) if (![MGFileOps isFolder:[P(folder) stringByAppendingPathComponent:f]]) [all addObject:f];
    return [all sortedArrayUsingSelector:@selector(compare:)];
}
static BOOL IsCopy(MGFakePhone *phone, MGPhoto *p, NSString *path) {
    NSData *there = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
    return there && (int64_t)there.length == [phone sizeOf:p] && [there isEqual:[phone content:p at:0 length:there.length]];
}
/// Every file of the phone has the same content in its place, or is honestly named as not copied.
static void CheckCopies(MGFakePhone *phone, MGImport *import, int line) {
    NSMutableSet *places = [NSMutableSet set];
    for (MGCopy *c in import.journal.copies) {
        if (c->state == MGCopyFailed) { CHECK(c->why.length, @"line %d: %@", line, c->photo->name); continue; }
        CHECK(c.hasCopy && IsCopy(phone, c->photo, [import.journal.target stringByAppendingPathComponent:c->place]), @"line %d: %@ %d %@", line, c->photo->path, c->state, c->place);
        CHECK(c->state == MGCopySame || ![places containsObject:c->place], @"line %d: %@", line, c->place);
        if (c->place) [places addObject:c->place];
    }
    NSString *parts = [import.journal.target stringByAppendingPathComponent:@".margib-part"];
    CHECK(import.end != MGImportDone || ![MGFileOps exists:parts], @"line %d: %@", line, [NSFileManager.defaultManager subpathsAtPath:parts]);
}
static time_t At(int year, int month, int day, int hour) {
    struct tm t = { .tm_year = year - 1900, .tm_mon = month - 1, .tm_mday = day, .tm_hour = hour, .tm_isdst = -1 };
    return mktime(&t);
}

#pragma mark Names, dates, folders

static void TestNames(void) {
    NSDateFormatter *f = [NSDateFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSDictionary *dates = @{ @"20250714_101512.jpg": @"2025-07-14 10:15:12", @"IMG-20250714-WA0001.jpg": @"2025-07-14 12:00:00", @"Screenshot_2025-07-14-10-15-12-123_app.png": @"2025-07-14 10:15:12",
                             @"Screenshot 2025-07-14 at 10.15.12.png": @"2025-07-14 10:15:12", @"PXL_20250714_101512345.mp4": @"2025-07-14 10:15:12", @"signal-2025-07-14-101512.jpeg": @"2025-07-14 10:15:12" };
    for (NSString *n in dates) EQUAL([f stringFromDate:[NSDate dateWithTimeIntervalSince1970:MGDateInName(n)]], dates[n]);
    for (NSString *n in @[@"IMG_1234.JPG", @"20251499.jpg", @"20250231.jpg", @"19010101.jpg", @"120250714.jpg", @"2025071412.jpg", @"99991231_101010.jpg", @"", @"żółw.jpg", @"2025", @"2025-07", @"20250714"]) CHECK(!MGDateInName(n) || [n isEqualToString:@"20250714"], @"%@", n);
    NSArray *names = @[@[@"a:b.jpg", @"a_b.jpg"], @[@"..", @"_"], @[@"x. ", @"x"], @[@"\x01", @"_"], @[@"../../etc", @".._.._etc"], @[@"", @"_"]];
    for (NSArray *n in names) EQUAL(MGSafeName(n[0]), n[1]);
    NSString *longName = [[@"" stringByPaddingToLength:300 withString:@"ż" startingAtIndex:0] stringByAppendingString:@".jpg"];
    CHECK([MGSafeName(longName) hasSuffix:@"ż.jpg"] && strlen(MGSafeName(longName).UTF8String) <= 240);
    CHECK(MGKindOf(@"a.HEIC") == MGPicture && MGKindOf(@"a.Mov") == MGFilm && MGKindOf(@"a.AAE") == MGSide && !MGKindOf(@"a.txt") && !MGKindOf(@".a.jpg") && !MGKindOf(@"jpg"));

    MGPhoto *p = [MGPhoto path:@"Internal storage/DCIM/Camera/../a:b.jpg" size:1 date:0];
    MGOrder *o = [MGOrder new];
    o.noDateFolder = @"No date";
    time_t july = At(2026, 7, 14, 10);
    NSArray *layouts = @[@"2026/2026-07", @"2026-07", @"2026", @"Internal storage/DCIM/Camera/_", @""];
    for (int i = 0; i < 5; i++) { o.layout = i; EQUAL([o folderFor:p taken:july film:NO], layouts[i]); }
    o.layout = MGLayoutYear;
    EQUAL([o folderFor:p taken:0 film:NO], @"No date");
    o.photosFolder = @"Photos";
    o.filmsFolder = @"Videos";
    EQUAL([o folderFor:p taken:july film:YES], @"Videos/2026");
    EQUAL([MGOrder facts:o.facts].facts, o.facts);
    MGOrder *below = [MGOrder new];
    below.layout = MGLayoutBelow;
    below.base = @"Internal storage/DCIM";
    below.replaces = YES;
    EQUAL([below folderFor:p taken:0 film:NO], @"Camera/_");
    EQUAL([MGOrder facts:below.facts].facts, below.facts);
    MakeFolder(@"layout/a/2026-07"); MakeFolder(@"layout/b/2026/2026-07"); MakeFolder(@"layout/c/2026"); MakeFolder(@"layout/d/Holidays");
    CHECK([MGOrder layoutOf:P(@"layout/a")] == MGLayoutMonth && [MGOrder layoutOf:P(@"layout/b")] == MGLayoutYearAndMonth && [MGOrder layoutOf:P(@"layout/c")] == MGLayoutYear && [MGOrder layoutOf:P(@"layout/d")] == -1 && [MGOrder layoutOf:P(@"layout/none")] == -1);
}

static void Put32(NSMutableData *d, uint32_t n) { n = CFSwapInt32HostToBig(n); [d appendBytes:&n length:4]; }

/// What the camera has written goes before the name, and that before the date of the file.
static void TestDatesInFiles(void) {
    MakeFolder(@"dates");
    CGContextRef c = CGBitmapContextCreate(NULL, 8, 8, 8, 0, CGColorSpaceCreateDeviceRGB(), (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGImageRef image = CGBitmapContextCreateImage(c);
    NSURL *u = [NSURL fileURLWithPath:P(@"dates/20200101.jpg")];
    CGImageDestinationRef to = CGImageDestinationCreateWithURL((__bridge CFURLRef)u, CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(to, image, (__bridge CFDictionaryRef)@{ (id)kCGImagePropertyExifDictionary: @{ (id)kCGImagePropertyExifDateTimeOriginal: @"2019:03:04 05:06:07" } });
    CHECK(CGImageDestinationFinalize(to));
    time_t taken = MGDateInFile(u.path);
    CHECK(taken == At(2019, 3, 4, 5) + 6 * 60 + 7, @"%ld", taken);
    MGPhoto *p = [MGPhoto path:@"DCIM/20200101.jpg" size:1 date:1700000000];
    CHECK(MGDateTaken(p, taken) == taken && MGDateTaken(p, 0) == At(2020, 1, 1, 12));
    p->name = @"IMG_1.jpg";
    CHECK(MGDateTaken(p, 0) == 1700000000);
    p->date = 5;
    CHECK(!MGDateTaken(p, 0));
    // A film with its description at the end
    NSMutableData *film = [NSMutableData data];
    Put32(film, 16); [film appendBytes:"ftypqt  " length:8]; Put32(film, 0);
    Put32(film, 1); [film appendBytes:"mdat" length:4]; Put32(film, 0); Put32(film, 1016); [film increaseLengthBy:1000];
    Put32(film, 8 + 8 + 100); [film appendBytes:"moov" length:4];
    Put32(film, 108); [film appendBytes:"mvhd" length:4]; Put32(film, 0); Put32(film, (uint32_t)(1600000000LL + 2082844800LL)); [film increaseLengthBy:92];
    [film writeToFile:P(@"dates/a.mov") atomically:NO];
    CHECK(MGDateInFile(P(@"dates/a.mov")) == 1600000000, @"%ld", MGDateInFile(P(@"dates/a.mov")));
    for (NSUInteger n = 0; n < film.length; n += 13) { [[film subdataWithRange:NSMakeRange(0, n)] writeToFile:P(@"dates/cut.mov") atomically:NO]; MGDateInFile(P(@"dates/cut.mov")); }
    Write(@"dates/text.jpg", @"no photo at all");
    CHECK(!MGDateInFile(P(@"dates/text.jpg")) && !MGDateInFile(P(@"dates/none.jpg")));
}

static NSArray<MGPhoto *> *Photos(NSArray<NSArray *> *all) {
    NSMutableArray *list = [NSMutableArray array];
    for (NSArray *a in all) [list addObject:[MGPhoto path:a[0] size:[a[1] longLongValue] date:1700000000]];
    return list;
}
static NSIndexSet *Set(NSArray<NSNumber *> *all) { NSMutableIndexSet *s = [NSMutableIndexSet indexSet]; for (NSNumber *n in all) [s addIndex:n.unsignedIntegerValue]; return s; }

static void TestAlbum(void) {
    MGAlbum *a = [[MGAlbum alloc] initWithPhotos:Photos(@[@[@"DCIM/IMG_1234.HEIC", @10], @[@"DCIM/IMG_1234.MOV", @20], @[@"DCIM/IMG_E1234.HEIC", @5], @[@"DCIM/IMG_1234.AAE", @1],
        @[@"DCIM/20200101_101010.jpg", @3], @[@"DCIM/20200101_101010.DNG", @30], @[@"DCIM/20200101_101010.jpg.xmp", @1], @[@"DCIM/film.mp4", @1000], @[@"Movies/IMG_1234.MOV", @7], @[@"DCIM/alone.xmp", @1]])];
    CHECK(a->unitCount == 5 && a->unitOf[0] == a->unitOf[3] && a->unitOf[2] == a->unitOf[0] && a->unitOf[4] == a->unitOf[6] && a->unitOf[8] != a->unitOf[0]);
    CHECK(a->units[0].hasPhoto && !a->units[0].hasFilm && a->units[0].size == 36 && a->units[2].hasFilm && !a->units[2].hasPhoto);
    MGWish *w = [MGWish new];
    MGPlan *plan = [MGPlan planFor:w album:a target:nil];
    CHECK(plan->copied.files == 9 && plan->photos.bytes == 70 && plan->films.bytes == 1007 && !plan->missing, @"%lu %lld %lld", plan->copied.files, plan->photos.bytes, plan->films.bytes);
    w.kinds = MGWantPhotos;
    EQUAL([MGPlan planFor:w album:a target:nil].chosen, Set(@[@0, @1, @2, @3, @4, @5, @6]));
    w.kinds = MGWantFilms;
    EQUAL([MGPlan planFor:w album:a target:nil].chosen, Set(@[@7, @8]));
    w.kinds = MGWantAll;
    w.from = At(2019, 1, 1, 0);
    w.to = At(2021, 1, 1, 0);
    EQUAL([MGPlan planFor:w album:a target:nil].chosen, Set(@[@4, @5, @6]));
    w = [MGWish new];
    w.only = Set(@[@1]);   // the film of a Live Photo brings its photo
    EQUAL([MGPlan planFor:w album:a target:nil].chosen, Set(@[@0, @1, @2, @3]));

    // Folders, as an iPhone and as an Android phone have them
    a = [[MGAlbum alloc] initWithPhotos:Photos(@[@[@"DCIM/100APPLE/a.jpg", @10], @[@"DCIM/202607__/b.jpg", @10], @[@"DCIM/101APPLE/c.jpg", @10]])];
    CHECK(a.folders.count == 1 && a.folders[0].count == 3 && a.folders[0].usual, @"%@", [a.folders valueForKey:@"path"]);
    a = [[MGAlbum alloc] initWithPhotos:Photos(@[@[@"100APPLE/a.jpg", @10], @[@"101APPLE/c.jpg", @10]])];
    CHECK(a.folders.count == 1 && a.folders[0].usual, @"%@", [a.folders valueForKey:@"path"]);
    a = [[MGAlbum alloc] initWithPhotos:Photos(@[@[@"Internal storage/DCIM/Camera/a.jpg", @10], @[@"Internal storage/DCIM/Camera/more/b.jpg", @10], @[@"Internal storage/DCIM/Screenshots/c.jpg", @50],
        @[@"Internal storage/Download/d.jpg", @500], @[@"Internal storage/Android/media/com.whatsapp/WhatsApp/Media/e.jpg", @700], @[@"Internal storage/Movies/f.mp4", @5]])];
    EQUAL([a.folders valueForKey:@"path"], (@[@"Internal storage/DCIM/Screenshots", @"Internal storage/DCIM/Camera", @"Internal storage/Movies", @"Internal storage/Android/media/com.whatsapp", @"Internal storage/Download"]));
    EQUAL([a.folders valueForKey:@"usual"], (@[@YES, @YES, @YES, @NO, @NO]));
    EQUAL(a.folders[3].title, @"WhatsApp");
    w = [MGWish new];
    w.folders = Set(@[@0]);
    EQUAL([MGPlan planFor:w album:a target:nil].chosen, Set(@[@2]));
}

static MGTarget *TargetFor(NSString *folder, MGFakeDisk *disk, MGAlbum *album) {
    MGTarget *t = [MGTarget read:P(folder) journals:@[] phone:@"x" disk:disk cancelled:nil];
    [t match:album cancelled:nil];
    return t;
}

static void TestPlan(void) {
    MGAlbum *a = [[MGAlbum alloc] initWithPhotos:Photos(@[@[@"DCIM/Camera/20210101.jpg", @100], @[@"DCIM/Camera/20210101.dng", @1000], @[@"DCIM/Camera/20200101.mp4", @3000], @[@"Download/20190101.jpg", @7]])];
    MGWish *w = [MGWish new];
    w.folders = Set(@[@0]);
    MGTarget *t = TargetFor(@"plan", [MGFakeDisk new], a);
    t.room = (MGRoom){ 10000, 1, INT64_MAX, 50 };
    MGPlan *plan = [MGPlan planFor:w album:a target:t];
    CHECK(plan->copied.files == 3 && plan->copied.bytes == 4100 && plan->photos.files == 2 && plan->films.files == 1 && plan->left == 5900 && !plan->missing && !plan.partChosen);
    t.room = (MGRoom){ 4000, 1, INT64_MAX, 50 };
    plan = [MGPlan planFor:w album:a target:t];
    CHECK(plan->left == -100 && plan->missing == 150 && plan->part.files == 1 && plan->part.bytes == 3000 && plan->partEnds == At(2020, 1, 1, 12));
    EQUAL(plan.partChosen, Set(@[@2]));
    t.room = (MGRoom){ 1 << 20, 4096, 2000, 0 };
    plan = [MGPlan planFor:w album:a target:t];
    EQUAL(plan.tooLarge, Set(@[@2]));
    CHECK(plan->left == (1 << 20) - 2 * 4096 && plan->copied.files == 2);

    // What is there already: by name, size and date, also with a number and in another layout
    Write(@"plan/2021/20210101 2.jpg", [@"" stringByPaddingToLength:100 withString:@"x" startingAtIndex:0]);
    Write(@"plan/20210101 (3).dng", [@"" stringByPaddingToLength:1000 withString:@"x" startingAtIndex:0]);
    Write(@"plan/20200101.mp4", @"smaller");
    t = TargetFor(@"plan", [MGFakeDisk new], a);
    plan = [MGPlan planFor:[MGWish new] album:a target:t];
    CHECK(plan->there.files == 2 && plan->copied.files == 2 && plan.chosen.count == 4, @"%lu", plan->there.files);
    a = [[MGAlbum alloc] initWithPhotos:Photos(@[@[@"DCIM/IMG_1.jpg", @100]])];
    Write(@"plan2/IMG_1.jpg", [@"" stringByPaddingToLength:100 withString:@"x" startingAtIndex:0]);
    SetDate(@"plan2/IMG_1.jpg", 1600000000);   // cameras use names again
    CHECK(![MGPlan planFor:[MGWish new] album:a target:TargetFor(@"plan2", [MGFakeDisk new], a)]->there.files);
    SetDate(@"plan2/IMG_1.jpg", 1700000000 + 7200);   // the clock of the phone is in another zone
    CHECK([MGPlan planFor:[MGWish new] album:a target:TargetFor(@"plan2", [MGFakeDisk new], a)]->there.files == 1);

    // Fifty thousand files are counted at once.
    NSMutableArray *many = [NSMutableArray array];
    for (int i = 0; i < 50000; i++) [many addObject:[MGPhoto path:[NSString stringWithFormat:@"DCIM/%03dAPPLE/IMG_%04d.%@", 100 + i / 1000, i % 10000, i % 9 ? @"HEIC" : @"MOV"] size:3000000 + i date:1600000000 + i * 1000]];
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    a = [[MGAlbum alloc] initWithPhotos:many];
    double sorting = CFAbsoluteTimeGetCurrent() - start;
    t = TargetFor(@"plan2", [MGFakeDisk new], a);
    t.room = (MGRoom){ 50LL << 30, 4096, INT64_MAX, 1 << 30 };
    start = CFAbsoluteTimeGetCurrent();
    for (int i = 0; i < 10; i++) plan = [MGPlan planFor:[MGWish new] album:a target:t];
    double counting = (CFAbsoluteTimeGetCurrent() - start) / 10;
    printf("50 000 files: sorted out in %.0f ms, counted in %.1f ms\n", sorting * 1000, counting * 1000);
    CHECK(plan->missing > 0 && plan->part.files && counting < 0.15);   // with the checks of the compiler; 50 ms without
}

#pragma mark The journal

static void TestJournal(void) {
    NSMutableArray *photos = [NSMutableArray array];
    for (int i = 0; i < 3; i++) [photos addObject:[MGPhoto path:[NSString stringWithFormat:@"DCIM/ż \"%d\"\n.jpg", i] size:5000000000 + i date:1700000000]];
    ((MGPhoto *)photos[2])->name = @"other.jpg";
    MGJournal *j = [MGJournal new];
    j.phone = @"serial"; j.phoneName = @"Pixel"; j.volume = @"disk"; j.mount = @"/Volumes/A"; j.target = @"/Volumes/A/a b"; j.moves = YES;
    NSString *folder = P(@"journal");
    CHECK([j beginWith:photos in:folder error:nil]);
    NSData *(^sum)(int) = ^(int n) { NSMutableData *d = [NSMutableData dataWithLength:MGSum]; memset(d.mutableBytes, n, MGSum); return d; };
    NSMutableData *two = [sum(1) mutableCopy];
    [two appendData:sum(2)];
    CHECK([j copy:j.copies[1] sums:two from:0 length:-1] && [j copy:j.copies[1] sums:sum(3) from:1 length:5000000001] && [j copy:j.copies[1] became:MGCopyCopied place:@"2026/a.jpg" why:nil]
          && [j copy:j.copies[2] became:MGCopyFailed place:nil why:@"no"]);
    EQUAL([MGJournal unfinishedIn:folder], (@{ j.path: @NO }));
    NSString *(^facts)(MGJournal *) = ^(MGJournal *k) {
        NSMutableString *s = [NSMutableString stringWithFormat:@"%@ %@ %@ %@ %@ %ld %@ %d\n", k.phone, k.phoneName, k.volume, k.mount, k.target, k.started, k.order.facts, k.moves];
        for (MGCopy *c in k.copies) [s appendFormat:@"%@ %@ %lld %ld %@ %lld %@ %@ %d\n", c->photo->path, c->photo->name, c->photo->size, c->photo->date, [c->sums base64EncodedStringWithOptions:0], c->length, c->place, c->why, c->state];
        return s.copy;
    };
    MGJournal *read = [MGJournal open:j.path];
    EQUAL(facts(read), facts(j));
    CHECK(read.copies[1]->sums.length == 2 * MGSum && [[[MGPast alloc] initWithJournals:@[read] phone:@"serial"] copiesOf:photos[1]].count == 1);
    // Cut at every byte it is either the state before a line or after it, and new lines can be added.
    NSData *whole = [NSData dataWithContentsOfFile:j.path];
    NSUInteger listed = [whole rangeOfData:[@"\"listed\"" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(0, whole.length)].location;
    listed = [whole rangeOfData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:NSMakeRange(listed, whole.length - listed)].location;
    NSString *cut = P(@"journal/cut.jsonl");
    for (NSUInteger n = listed; n < whole.length; n++) {
        @autoreleasepool {
            [[whole subdataWithRange:NSMakeRange(0, n)] writeToFile:cut atomically:NO];
            MGJournal *k = [MGJournal open:cut];
            CHECK([k copy:k.copies[0] became:MGCopyFound place:@"x" why:nil]);
            EQUAL(facts([MGJournal open:cut]), facts(k));
        }
    }
    [[whole subdataWithRange:NSMakeRange(0, listed - 20)] writeToFile:cut atomically:NO];
    CHECK(![MGJournal open:cut] && [MGJournal allIn:folder].count == 1);
    CHECK([j stop:YES] && [[MGJournal unfinishedIn:folder][j.path] boolValue] && [MGJournal open:j.path].stopped && [j stop:NO] && [j finish] && ![MGJournal unfinishedIn:folder].count && [MGJournal open:j.path].finished);
}

#pragma mark Copying

static MGFakePhone *PhoneWith(int photos, int64_t film) {
    MGFakePhone *phone = [MGFakePhone new];
    for (int i = 0; i < photos; i++) [phone add:[NSString stringWithFormat:@"DCIM/100APPLE/IMG_%04d.HEIC", i] size:200000 + i * 1000 date:1750000000 + i * 86400];
    if (film) [phone add:@"DCIM/101APPLE/Film.MOV" size:film date:1750000000];
    return phone;
}

static void TestCopying(void) {
    MGFakePhone *phone = PhoneWith(40, 30 << 20);
    [phone add:@"DCIM/101APPLE/IMG_0001.HEIC" size:150000 date:1757776000];   // another photo with the same name
    phone->breaks = 6;
    phone->shortAnswers = YES;
    MGImport *i = Import(phone, @"a", nil, nil);
    CHECK(i.end == MGImportDone && i.state == MGJobDone && !i.failed.count && !i.problem && phone->broken >= 5 && i.verified == 42, @"%@, %d interruptions, %lu verified", i.detail, phone->broken, i.verified);
    CHECK(i.doneFiles == 42 && i.totalFiles == 42 && i.doneBytes == i.totalBytes && i.fraction == 1 && !phone->opened, @"%lu of %lu, %lld of %lld", i.doneFiles, i.totalFiles, i.doneBytes, i.totalBytes);
    CheckCopies(phone, i, __LINE__);
    CHECK(FilesIn(@"a").count == 42 && [MGFileOps exists:P(@"a/IMG_0001 (1).HEIC")], @"%@", FilesIn(@"a"));
    CHECK(phone->sent < i.totalBytes + 9 * MGChunk, @"sent %lld of %lld", phone->sent, i.totalBytes);
    struct stat st;
    CHECK(!stat(P(@"a/IMG_0003.HEIC").fileSystemRepresentation, &st) && st.st_mtime == 1750000000 + 3 * 86400 && i.action.steps.count == 42);
    CHECK(![MGJournal unfinishedIn:Journals()].count);

    // Again: nothing comes from the phone, and the copies are read once more. With one new photo only that one comes.
    phone->sent = phone->breaks = 0;
    i = Import(phone, @"a", nil, nil);
    CHECK(i.end == MGImportDone && !i.totalFiles && !phone->sent && FilesIn(@"a").count == 42 && i.verified == 42, @"%@ sent %lld", i.detail, phone->sent);
    MGPhoto *fresh = [phone add:@"DCIM/101APPLE/IMG_0500.HEIC" size:5000 date:1750000000];
    i = Import(phone, @"a", nil, nil);
    CHECK(i.doneFiles == 1 && FilesIn(@"a").count == 43 && phone->sent == 5000);
    // Another photo of the same name and size stays, and a changed layout does not make everything twice.
    Write(@"a/IMG_0500.HEIC", [@"" stringByPaddingToLength:5000 withString:@"x" startingAtIndex:0]);
    [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
    MGOrder *year = [MGOrder new];
    year.layout = MGLayoutYearAndMonth;
    i = Import(phone, @"a", year, nil);
    CHECK(i.doneFiles == 1 && FilesIn(@"a").count == 44 && IsCopy(phone, fresh, P(@"a/2025/2025-06/IMG_0500.HEIC")), @"%lu %@", i.doneFiles, FilesIn(@"a"));

    // The same content twice, and everything that belongs to a photo goes to its folder.
    phone = [MGFakePhone new];
    MGPhoto *one = [phone add:@"DCIM/A/IMG-20240102-WA0001.jpg" size:70000 date:1750000000], *two = [phone add:@"DCIM/B/copy.jpg" size:70000 date:1750000000];
    phone->seeds[two->path] = phone->seeds[one->path];
    [phone add:@"DCIM/A/IMG-20240102-WA0001.mov" size:9000 date:1750000000];
    [phone add:@"DCIM/A/20230405_101010.mp4" size:9001 date:1750000000];
    year.photosFolder = @"Photos";
    year.filmsFolder = @"Videos";
    i = Import(phone, @"b", year, nil);
    CheckCopies(phone, i, __LINE__);
    EQUAL(FilesIn(@"b"), (@[@"Photos/2024/2024-01/IMG-20240102-WA0001.jpg", @"Photos/2024/2024-01/IMG-20240102-WA0001.mov", @"Videos/2023/2023-04/20230405_101010.mp4"]));
    CHECK(i.journal.copies[1]->state == MGCopySame && i.verified == 4);
    year.keepsRepeated = YES;
    i = Import(phone, @"b2", year, nil);
    CHECK(FilesIn(@"b2").count == 4 && i.journal.copies[1]->state == MGCopyCopied);

    // As in the panel: with the folders from the phone; what has the name goes to the Trash or stays
    MGOrder *below = [MGOrder new];
    below.layout = MGLayoutBelow;
    below.base = @"DCIM";
    Write(@"c/A/20230405_101010.mp4", @"old");
    i = Import(phone, @"c", below, nil);
    EQUAL(FilesIn(@"c"), (@[@"A/20230405_101010 (1).mp4", @"A/20230405_101010.mp4", @"A/IMG-20240102-WA0001.jpg", @"A/IMG-20240102-WA0001.mov", @"B/copy.jpg"]));
}

static void TestBadFiles(void) {
    MGFakePhone *phone = PhoneWith(3, 0);
    [phone->unreadable addObject:[phone add:@"DCIM/A/bad.jpg" size:300000 date:0]->path];
    [phone->onlyWhole addObject:[phone add:@"DCIM/A/whole.jpg" size:300001 date:0]->path];
    [phone add:@"DCIM/A/cloud.jpg" size:0 date:0];
    MGPhoto *shorter = [phone add:@"DCIM/A/shorter.jpg" size:300002 date:0], *huge = [phone add:@"DCIM/A/huge.mp4" size:MGUnknownSize date:0];
    phone->real[shorter->path] = @150000;
    phone->real[huge->path] = @(20 << 20);
    [phone add:@"DCIM/A/last.jpg" size:300003 date:0];
    MGImport *i = Import(phone, @"d", nil, nil);
    CheckCopies(phone, i, __LINE__);
    NSMutableArray *names = [NSMutableArray array];
    for (MGCopy *c in i.failed) [names addObject:c->photo->name];
    EQUAL(names, (@[@"bad.jpg", @"cloud.jpg", @"shorter.jpg"]));
    CHECK(i.state == MGJobFailed && i.errorCount == 3 && i.end == MGImportDone && i.doneFiles == 6 && i.verified == 6 && phone->reconnects, @"%@ %lu", i.detail, i.doneFiles);
    MGCopy *whole = i.journal.copies[4], *large = i.journal.copies[7];
    CHECK(whole->converted && large->converted && large->length == 20 << 20 && !i.journal.copies[0]->converted);
    CHECK([MGJournal open:i.journal.path].copies[4]->converted);
    // Only what failed is tried again.
    [phone->unreadable removeAllObjects];
    phone->sent = 0;
    MGImport *again = Begin(phone, [MGJournal open:i.journal.path], MGCopyDisk.real);
    Wait(again);
    CHECK(again.failed.count == 2 && phone->sent < 1000000 && [MGFileOps exists:P(@"d/bad.jpg")], @"sent %lld", phone->sent);

    // Three files in a row are the fault of the phone; a phone that never gives pieces is soon asked for whole files only.
    phone = PhoneWith(12, 0);
    for (MGPhoto *p in phone->list) [phone->onlyWhole addObject:p->path];
    i = Import(phone, @"e", nil, nil);
    CheckCopies(phone, i, __LINE__);
    CHECK(i.end == MGImportDone && !i.failed.count && phone->fetches == 12 && phone->reads < 30, @"%d reads", phone->reads);

    // A photo that is changed, and one that is deleted on the phone meanwhile
    phone = PhoneWith(6, 40 << 20);
    __weak MGFakePhone *weak = phone;
    __block BOOL changed = NO;
    phone->onRead = ^(int n, MGPhoto *p, int64_t at) {
        MGFakePhone *me = weak;
        if (changed || ![p->name isEqualToString:@"Film.MOV"] || at < 16 << 20) return;
        changed = YES;
        @synchronized (me) {
            [me->list removeObject:p];
            me->seeds[p->path] = @12345;
            [me->list addObject:[MGPhoto path:p->path size:33 << 20 date:1760000000]];
            me->now = MGPhoneLocked;
        }
        [me become:MGPhoneLocked for:0.01];
    };
    i = Import(phone, @"f", nil, nil);
    CheckCopies(phone, i, __LINE__);
    CHECK(changed && i.end == MGImportDone && !i.failed.count && i.journal.copies.lastObject->photo->size == 33 << 20 && i.doneBytes == i.totalBytes, @"%lld of %lld", i.doneBytes, i.totalBytes);

    // Two files with one path, and a name that wants to leave the folder
    phone = [MGFakePhone new];
    [phone add:@"DCIM/A/same.jpg" size:1000 date:1750000000];
    MGPhoto *evil = [phone add:@"DCIM/A/evil.jpg" size:1001 date:1750000000];
    evil->name = @"../../evil.jpg";
    i = Import(phone, @"g/h", nil, nil);
    CHECK(i.end == MGImportDone && ![MGFileOps exists:P(@"evil.jpg")] && [MGFileOps exists:P(@"g/h/.._.._evil.jpg")], @"%@", FilesIn(@"g"));
}

/// A phone that comes back and shows only a part of its files for a while.
static void TestPartOfList(void) {
    for (int healsAfter = 1; healsAfter <= 5; healsAfter++) {   // 5: never while the copy runs
        MGFakePhone *phone = PhoneWith(200, 0);
        __weak MGFakePhone *weak = phone;
        phone->onRead = ^(int n, MGPhoto *p, int64_t at) {
            if (n != 30) return;
            MGFakePhone *me = weak;
            me->hides = 150;
            [me become:MGPhoneAway for:0.01];
        };
        phone->onReconnect = ^{
            if (healsAfter == 5) return;
            MGFakePhone *me = weak;
            me->hides = me->reconnects >= healsAfter ? 0 : 150 - 30 * me->reconnects;   // it grows
        };
        NSString *to = [NSString stringWithFormat:@"part%d", healsAfter];
        MGImport *i = Import(phone, to, nil, nil);
        CheckCopies(phone, i, __LINE__);
        if (healsAfter < 5) {
            CHECK(i.end == MGImportDone && !i.failed.count && i.verified == 200, @"after %d: %lu failed, %lu verified", healsAfter, i.failed.count, i.verified);
            CHECK(phone->reconnects <= healsAfter + 1, @"%d", phone->reconnects);
            continue;
        }
        // What was never seen again is said, and is copied when it is there.
        CHECK(i.end == MGImportDone && i.state == MGJobFailed && i.failed.count == 150 && i.errorCount == 150 && i.verified == 50, @"%lu failed, %lu verified", i.failed.count, i.verified);
        CHECK(phone->reconnects >= 3 && phone->reconnects < 8, @"%d", phone->reconnects);
        phone->hides = 0;
        i = Begin(phone, [MGJournal open:i.journal.path], MGCopyDisk.real);
        Wait(i);
        CheckCopies(phone, i, __LINE__);
        CHECK(i.end == MGImportDone && !i.failed.count && i.doneFiles == 200, @"%lu failed", i.failed.count);
    }
    // The cable slips out while the list is read: it ends without an error, and a moment later the phone is gone. Again and again.
    for (int times = 1; times <= 4; times++) {
        MGFakePhone *phone = PhoneWith(200, 0);
        __weak MGFakePhone *weak = phone;
        __block int torn = 0;
        void (^tear)(void) = ^{
            MGFakePhone *me = weak;
            if (torn++ >= times) { me->hides = 0; return; }
            me->hides = 150;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ [weak become:MGPhoneAway for:0.02]; });
        };
        phone->onRead = ^(int n, MGPhoto *p, int64_t at) { if (n == 30) tear(); };
        phone->onReconnect = tear;
        MGImport *i = Import(phone, [NSString stringWithFormat:@"torn%d", times], nil, nil);
        CheckCopies(phone, i, __LINE__);
        CHECK(i.end == MGImportDone && !i.failed.count && i.verified == 200, @"%d times: %lu failed, %lu verified", times, i.failed.count, i.verified);
    }
    // One photo was really deleted: that is soon clear, and all others are copied.
    MGFakePhone *phone = PhoneWith(100, 0);
    __weak MGFakePhone *weak = phone;
    phone->onRead = ^(int n, MGPhoto *p, int64_t at) { MGFakePhone *me = weak; if (n == 5) @synchronized (me) { [me->list removeObjectAtIndex:50]; } };
    MGImport *i = Import(phone, @"part-one", nil, nil);
    CHECK(i.end == MGImportDone && i.failed.count == 1 && i.verified == 99 && phone->reconnects == 2, @"%lu failed, %lu verified, %d", i.failed.count, i.verified, phone->reconnects);
    EQUAL(i.failed[0]->why, L(@"The photo is no longer on the phone."));
}

static void TestLeaving(void) {
    // The program ends in the middle of a film, again and again.
    MGFakePhone *phone = PhoneWith(8, 90 << 20);
    MGJournal *journal = JournalFor(phone, phone->list, @"left", Flat(), MGCopyDisk.real);
    MGImport *i = nil;
    int rounds = 0;
    do {
        __block __weak MGImport *running;
        int stop = phone->reads + 3 + rounds % 4;
        phone->onRead = ^(int n, MGPhoto *p, int64_t at) { if (n == stop) [running leave]; };
        i = Begin(phone, journal, MGCopyDisk.real);
        running = i;
        Wait(i);
        journal = [MGJournal open:journal.path];
        CHECK(i.end == MGImportDone || (i.end == MGImportLeft && !journal.stopped && [MGJournal unfinishedIn:Journals()].count == 1), @"%ld", i.end);
    } while (i.end != MGImportDone && ++rounds < 40);
    CheckCopies(phone, i, __LINE__);
    CHECK(i.end == MGImportDone && rounds > 2 && rounds < 20 && phone->sent < (90LL << 20) + 40LL * MGChunk, @"%d rounds, sent %lld", rounds, phone->sent);

    // What lies in the hidden folder was damaged meanwhile: only what is wrong comes again.
    phone = PhoneWith(0, 60 << 20);
    journal = JournalFor(phone, phone->list, @"left2", Flat(), MGCopyDisk.real);
    __block __weak MGImport *running;
    phone->onRead = ^(int n, MGPhoto *p, int64_t at) { if (n == 6) [running leave]; };
    running = i = Begin(phone, journal, MGCopyDisk.real);
    Wait(i);
    NSString *part = [P(@"left2/.margib-part") stringByAppendingPathComponent:[NSFileManager.defaultManager contentsOfDirectoryAtPath:P(@"left2/.margib-part") error:nil].firstObject ?: @""];
    int fd = open(part.fileSystemRepresentation, O_RDWR);
    CHECK(fd >= 0 && pwrite(fd, "damage", 6, MGChunk + 100) == 6);
    close(fd);
    phone->sent = 0;
    phone->onRead = nil;
    i = Begin(phone, [MGJournal open:journal.path], MGCopyDisk.real);
    Wait(i);
    CheckCopies(phone, i, __LINE__);
    CHECK(i.end == MGImportDone && phone->sent >= 52 << 20 && phone->sent <= 60 << 20, @"sent %lld", phone->sent);

    // Cancelled, also while the phone is away: at once, and it stays stopped until somebody goes on.
    for (int away = 0; away < 2; away++) {
        phone = PhoneWith(1, 80 << 20);
        __weak MGFakePhone *weak = phone;
        phone->onRead = ^(int n, MGPhoto *p, int64_t at) { if (n == 4) { if (away) [weak become:MGPhoneAway for:100]; else [running cancel]; } };
        journal = JournalFor(phone, phone->list, @"cancel", Flat(), MGCopyDisk.real);
        running = i = Begin(phone, journal, MGCopyDisk.real);
        CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
        while (ended != i && CFAbsoluteTimeGetCurrent() - start < 5) {
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.005]];
            if (away && i.problem) { EQUAL(i.problem, MGPhoneMessage(MGPhoneAway)); [i cancel]; }
        }
        CHECK(i.finished && i.end == MGImportStopped && i.state == MGJobCancelled && [MGJournal open:journal.path].stopped && ![MGFileOps exists:P(@"cancel/Film.MOV")], @"%d %ld %ld %@ %d reads", i.finished, i.end, (long)i.state, i.detail, phone->reads);
        [NSFileManager.defaultManager removeItemAtPath:P(@"cancel") error:nil];
        [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
    }
    // Paused, nothing is asked for.
    phone = PhoneWith(20, 0);
    phone->slow = 0.001;
    i = Begin(phone, JournalFor(phone, phone->list, @"pause", Flat(), MGCopyDisk.real), MGCopyDisk.real);
    while (phone->reads < 4) usleep(500);
    [i togglePause];
    usleep(30000);
    int reads = phone->reads;
    usleep(30000);
    CHECK(phone->reads == reads && i.state == MGJobPaused, @"%d %d", reads, phone->reads);
    [i togglePause];
    Wait(i);
    CheckCopies(phone, i, __LINE__);
}

static void TestDisks(void) {
    // Unplugged in the middle, and another disk in its place: it waits for the same one.
    for (int another = 0; another < 2; another++) {
        MGFakePhone *phone = PhoneWith(5, 30 << 20);
        MGFakeDisk *disk = [MGFakeDisk new];
        __weak MGFakeDisk *me = disk;
        __block BOOL said = NO;
        disk->onWrite = ^(int n) {
            MGFakeDisk *weak = me;
            if (n != 3) return;
            weak->away = YES;
            if (another) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ weak->other = YES; weak->away = NO; });
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), dispatch_get_global_queue(0, 0), ^{ weak->away = weak->other = NO; });
        };
        MGImport *i = Begin(phone, JournalFor(phone, phone->list, @"disk", Flat(), disk), disk);
        while (ended != i) { said |= [i.problem hasPrefix:@"The disk with the copies"]; [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]]; }
        CheckCopies(phone, i, __LINE__);
        CHECK(i.end == MGImportDone && said && i.verified == 6, @"%ld %@", i.end, i.detail);
        [NSFileManager.defaultManager removeItemAtPath:P(@"disk") error:nil];
        [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
    }
    // Full in the middle of a film: it stops, and goes on when there is room.
    MGFakePhone *phone = PhoneWith(5, 40 << 20);
    MGFakeDisk *disk = [MGFakeDisk new];
    disk->limit = 20 << 20;
    MGJournal *journal = JournalFor(phone, phone->list, @"full", Flat(), disk);
    MGImport *i = Begin(phone, journal, disk);
    Wait(i);
    CHECK(i.end == MGImportFull && i.errorCount == 1 && [MGJournal open:journal.path].stopped && FilesIn(@"full").count == 6, @"%ld %@ %@", i.end, FilesIn(@"full"), i.detail);
    disk->limit = 0;
    phone->sent = 0;
    i = Begin(phone, [MGJournal open:journal.path], disk);
    Wait(i);
    CheckCopies(phone, i, __LINE__);
    CHECK(i.end == MGImportDone && phone->sent <= 40 << 20 && i.verified == 6, @"sent %lld", phone->sent);
    disk->freeSpace = 1 << 20;
    i = Import(PhoneWith(1, 20 << 20), @"full2", nil, disk);
    CHECK(i.end == MGImportFull && FilesIn(@"full2").count == 1, @"%ld %@ %@", i.end, FilesIn(@"full2"), i.detail);

    disk = [MGFakeDisk new];
    disk->readOnly = YES;
    i = Import(PhoneWith(5, 0), @"readonly", nil, disk);
    CHECK(i.end == MGImportDiskFailed && i.errorCount == 1, @"%ld %@", i.end, i.detail);
    MakeFolder(@"locked");
    chmod(P(@"locked").fileSystemRepresentation, 0500);
    i = Import(PhoneWith(5, 0), @"locked", nil, nil);
    CHECK(i.end == MGImportDiskFailed && i.errorCount == 1, @"%ld", i.end);
    chmod(P(@"locked").fileSystemRepresentation, 0700);
    disk = [MGFakeDisk new];
    disk->largest = 10 << 20;
    i = Import(PhoneWith(5, 20 << 20), @"fat", nil, disk);
    CHECK(i.end == MGImportDone && i.failed.count == 1 && [i.failed[0]->why containsString:@"4 GB"]);

    // A disk that keeps something else than it was given: once is repaired, twice is the end.
    phone = PhoneWith(5, 20 << 20);
    disk = [MGFakeDisk new];
    disk->lies = 3;
    i = Import(phone, @"liar", nil, disk);
    CheckCopies(phone, i, __LINE__);
    CHECK(i.end == MGImportDone && i.verified == 6 && !i.failed.count, @"%ld %lu", i.end, i.verified);
    disk->lies = 1000;
    i = Import(phone, @"liar2", nil, disk);
    CHECK(i.end == MGImportBadDisk && i.state == MGJobFailed && [i.detail containsString:@"another disk"], @"%ld %@", i.end, i.detail);
    // One that claims to be larger than it is writes the end over the beginning.
    phone = PhoneWith(5, 0);
    disk = [MGFakeDisk new];
    disk->onWrite = ^(int n) { if (n == 5) Write(@"small/IMG_0000.HEIC", [@"" stringByPaddingToLength:200000 withString:@"x" startingAtIndex:0]); };
    i = Import(phone, @"small", nil, disk);
    CHECK(i.end == MGImportDone && IsCopy(phone, phone->list[0], [P(@"small") stringByAppendingPathComponent:i.journal.copies[0]->place]));

    // The second reading comes from the disk and not from the memory of the system.
    NSData *data = [phone content:phone->list[0] at:0 length:20 << 20];
    [data writeToFile:P(@"cached") atomically:NO];
    __block NSUInteger seen = 0;
    CHECK([MGCopyDisk.real readAgain:P(@"cached") piece:MGChunk each:^BOOL(const void *bytes, size_t length) { CHECK(!memcmp(bytes, (const char *)data.bytes + seen, length)); seen += length; return YES; } error:nil] && seen == data.length);
    int fd = open(P(@"cached").fileSystemRepresentation, O_RDONLY);
    void *map = mmap(NULL, data.length, PROT_READ, MAP_SHARED, fd, 0);
    size_t pages = data.length / getpagesize(), inMemory = 0;
    char *state = calloc(pages, 1);
    mincore(map, data.length, state);
    for (size_t n = 0; n < pages; n++) inMemory += state[n] & 1;
    CHECK(inMemory < pages / 20, @"%zu of %zu pages came from the memory", inMemory, pages);
    munmap(map, data.length);
    close(fd);
    free(state);
}

/// Without the second reading.
/// Copies that somebody has moved, replaced or thrown away meanwhile. No photo may count as copied when it is not.
static void TestReplaced(void) {
    for (int way = 0; way < 6; way++) {   // checked or not, and what the date of the other photo is
        BOOL skips = way % 2;
        NSString *to = [NSString stringWithFormat:@"replaced-%d", way];
        [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
        MGFakePhone *phone = [MGFakePhone new];
        MGPhoto *plain = [phone add:@"DCIM/IMG_1.jpg" size:5000 date:1700000000], *dated = [phone add:@"DCIM/20250714_101512.jpg" size:6000 date:1752480912];
        MGPhoto *none = [phone add:@"DCIM/IMG_2.jpg" size:7000 date:0];
        Import(phone, to, nil, nil);
        for (MGPhoto *p in @[plain, dated, none]) {
            NSString *path = [P(to) stringByAppendingPathComponent:p->name];
            [[NSMutableData dataWithLength:p->size] writeToFile:path atomically:NO];
            struct timespec times[2] = { { 1600000000, 0 }, { 1600000000, 0 } };
            if (way / 2 == 1) utimensat(AT_FDCWD, path.fileSystemRepresentation, times, 0);
            times[0].tv_sec = times[1].tv_sec = p->date;
            if (way / 2 == 2 && !skips) utimensat(AT_FDCWD, path.fileSystemRepresentation, times, 0);   // only reading can tell
        }
        MGImport *i = Begin(phone, JournalFor(phone, phone->list, to, Flat(), MGCopyDisk.real), MGCopyDisk.real);
        i.skipsCheck = skips;
        Wait(i);
        CheckCopies(phone, i, __LINE__);
        CHECK(FilesIn(to).count == 6 && i.verified == (skips ? 0 : 3), @"way %d: %@ %lu", way, FilesIn(to), i.verified);
        for (MGPhoto *p in phone->list) CHECK([[NSData dataWithContentsOfFile:[P(to) stringByAppendingPathComponent:p->name]] isEqual:[NSMutableData dataWithLength:p->size]], @"the other photo stays");
    }
    // Two photos of the phone, and two journals that name one place for them. It holds only the second.
    for (int first = 0; first < 2; first++) {
        NSString *to = first ? @"shared-1" : @"shared-0";
        [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
        MGFakePhone *phone = [MGFakePhone new];
        [phone add:@"DCIM/A/x.jpg" size:5000 date:1700000000];
        [phone add:@"DCIM/B/x.jpg" size:5000 date:1700000000];
        NSArray *both = phone->list.copy;
        for (int n = 0; n < 2; n++) {
            [NSFileManager.defaultManager removeItemAtPath:[P(to) stringByAppendingPathComponent:@"x.jpg"] error:nil];
            Wait(Begin(phone, JournalFor(phone, @[both[n ^ first]], to, Flat(), MGCopyDisk.real), MGCopyDisk.real));
        }
        CHECK(FilesIn(to).count == 1);
        MGImport *i = Import(phone, to, nil, nil);
        CheckCopies(phone, i, __LINE__);
        CHECK(i.verified == 2 && FilesIn(to).count == 2, @"%lu %@", i.verified, FilesIn(to));
    }
    // The working folder disappears, and then everything.
    for (int all = 0; all < 2; all++) for (int at = 1; at < 12; at += 2) {
        NSString *to = [NSString stringWithFormat:@"gone-%d-%d", all, at];
        MGFakePhone *phone = PhoneWith(6, 3 * MGChunk + 5);
        MGFakeDisk *disk = [MGFakeDisk new];
        disk->onWrite = ^(int n) { if (n == at) [NSFileManager.defaultManager removeItemAtPath:all ? P(to) : [P(to) stringByAppendingPathComponent:@".margib-part"] error:nil]; };
        MGImport *i = Import(phone, to, nil, disk);
        CheckCopies(phone, i, __LINE__);
        CHECK(i.end == MGImportDone && i.verified == phone->list.count && !i.failed.count, @"%@: %ld %lu %@", to, i.end, i.verified, i.why);
    }
}

static NSString *Run(NSString *tool, NSArray *arguments) {
    NSTask *t = [NSTask new];
    t.executableURL = [NSURL fileURLWithPath:tool];
    t.arguments = arguments;
    NSPipe *out = t.standardOutput = [NSPipe pipe];
    t.standardError = NSFileHandle.fileHandleWithNullDevice;
    CHECK([t launchAndReturnError:nil]);
    NSData *said = out.fileHandleForReading.readDataToEndOfFile;
    [t waitUntilExit];
    CHECK(!t.terminationStatus, @"%@ %@", tool, arguments);
    return [[NSString alloc] initWithData:said encoding:NSUTF8StringEncoding];
}

/// The power fails: the journal knows the last files, and the disk has them only in part.
static void TestPower(void) {
    for (int skips = 0; skips < 2; skips++) {
        NSString *to = skips ? @"power-1" : @"power-0";
        MGFakePhone *phone = PhoneWith(30, 20 << 20);
        MGJournal *journal = JournalFor(phone, phone->list, to, Flat(), MGCopyDisk.real);
        MGImport *i = Begin(phone, journal, MGCopyDisk.real);
        __weak MGImport *me = i;
        phone->onRead = ^(int n, MGPhoto *p, int64_t at) { if (n == 28) [me leave]; };
        Wait(i);
        phone->onRead = nil;
        journal = [MGJournal open:journal.path];
        CHECK(!journal.stopped && journal.latest.count == 16);
        NSUInteger n = 0;
        for (MGCopy *c in journal.latest.reverseObjectEnumerator) {   // empty, too short, or with holes
            NSString *path = [P(to) stringByAppendingPathComponent:c->place];
            struct timespec times[2] = { { c->photo->date, 0 }, { c->photo->date, 0 } };
            truncate(path.fileSystemRepresentation, n % 3 ? c->length / 2 : 0);
            if (n % 3 == 2) truncate(path.fileSystemRepresentation, c->length);
            utimensat(AT_FDCWD, path.fileSystemRepresentation, times, 0);
            if (++n == 6) break;
        }
        // Reading everything again finds also older ones, and names that never reached the disk.
        MGCopy *old = journal.copies[0], *lost = journal.copies[1];
        CHECK(old->state == MGCopyCopied && lost->state == MGCopyCopied && ![journal.latest containsObject:old] && ![journal.latest containsObject:lost]);
        unlink([P(to) stringByAppendingPathComponent:lost->place].fileSystemRepresentation);
        if (!skips) {
            NSString *path = [P(to) stringByAppendingPathComponent:old->place];
            struct timespec times[2] = { { old->photo->date, 0 }, { old->photo->date, 0 } };
            truncate(path.fileSystemRepresentation, 0);
            truncate(path.fileSystemRepresentation, old->length);
            utimensat(AT_FDCWD, path.fileSystemRepresentation, times, 0);
        }
        i = Begin(phone, journal, MGCopyDisk.real);
        i.skipsCheck = skips;
        Wait(i);
        CheckCopies(phone, i, __LINE__);
        CHECK(i.end == MGImportDone && i.verified == (skips ? 0 : 31), @"%ld %lu", i.end, i.verified);
    }
}

/// A disk that is really pulled out while files are written, and comes back somewhere else.
static void TestPulled(void) {
    NSString *image = P(@"stick.dmg"), *mounts = P(@"mounts");
    MakeFolder(@"mounts");
    for (NSString *kind in @[@"ExFAT", @"APFS", @"MS-DOS"]) {
        Run(@"/usr/bin/hdiutil", @[@"create", @"-size", @"140m", @"-fs", kind, @"-volname", @"MGSTICK", @"-ov", image]);
        NSString *(^attach)(void) = ^{
            NSString *said = Run(@"/usr/bin/hdiutil", @[@"attach", image, @"-nobrowse", @"-mountrandom", mounts]);
            for (NSString *line in [said componentsSeparatedByString:@"\n"]) if ([line containsString:@"/mounts/"]) return [[line componentsSeparatedByString:@"\t"].lastObject stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            return @"";
        };
        NSString *mount = attach();
        CHECK(mount.length);
        if (!mount.length) return;
        MGCopyDisk *disk = MGCopyDisk.real;
        MGFakePhone *phone = PhoneWith(20, 40 << 20);
        MGJournal *j = [MGJournal new];
        j.phone = phone.identity;
        j.phoneName = phone.name;
        j.target = [mount stringByAppendingPathComponent:@"From phone"];
        j.volume = [disk volumeOf:j.target];
        j.mount = [disk mountOf:j.volume];
        j.order = Flat();
        CHECK(j.volume && j.mount, @"%@ %@", j.volume, j.mount);
        CHECK([j beginWith:phone->list in:Journals() error:nil]);
        __block NSString *now = mount;
        dispatch_semaphore_t back = dispatch_semaphore_create(0);
        phone->onRead = ^(int n, MGPhoto *p, int64_t at) {
            if (n != 24) return;
            Run(@"/usr/bin/hdiutil", @[@"detach", now, @"-force"]);
            dispatch_async(dispatch_get_global_queue(0, 0), ^{ usleep(300000); now = attach(); dispatch_semaphore_signal(back); });
        };
        disk = [MGRoomyDisk new];
        MGImport *i = Begin(phone, j, disk);
        Wait(i);
        dispatch_semaphore_wait(back, dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_SEC));
        CHECK(![now isEqualToString:mount], @"%@", now);
        CHECK(i.end == MGImportDone && i.verified == 21 && !i.failed.count, @"%@: %ld %lu %@", kind, i.end, i.verified, i.why);
        for (MGCopy *c in j.copies) CHECK(c->place && IsCopy(phone, c->photo, [[now stringByAppendingPathComponent:@"From phone"] stringByAppendingPathComponent:c->place]), @"%@ %@", kind, c->photo->name);
        // What the disk itself holds now, without anything that is still on its way: this is left after a power failure.
        CHECK(!copyfile(image.fileSystemRepresentation, P(@"after.dmg").fileSystemRepresentation, NULL, COPYFILE_DATA));
        Run(@"/usr/bin/hdiutil", @[@"detach", now, @"-force"]);
        [NSFileManager.defaultManager removeItemAtPath:image error:nil];
        [NSFileManager.defaultManager moveItemAtPath:P(@"after.dmg") toPath:image error:nil];
        now = attach();
        for (MGCopy *c in j.copies) CHECK(c->place && IsCopy(phone, c->photo, [[now stringByAppendingPathComponent:@"From phone"] stringByAppendingPathComponent:c->place]), @"%@ after a power failure: %@", kind, c->photo->name);
        Run(@"/usr/bin/hdiutil", @[@"detach", now, @"-force"]);
        [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
    }
}

static void TestSkipping(void) {
    MGFakePhone *phone = PhoneWith(5, 0);
    MGImport *i = Begin(phone, JournalFor(phone, phone->list, @"skip", Flat(), MGCopyDisk.real), MGCopyDisk.real);
    i.skipsCheck = YES;
    Wait(i);
    CHECK(i.end == MGImportDone && !i.verified && [i.detail isEqualToString:@"Copied, but not verified."] && !i.journal.copies[0]->checkedNow, @"%@", i.detail);
    CheckCopies(phone, i, __LINE__);
    // The table of the window tells a checked copy from one that was only written, also after a restart.
    NSUInteger (^checked)(NSString *) = ^NSUInteger(NSString *folder) {
        MGTarget *t = [MGTarget read:folder journals:[MGJournal allIn:Journals()] phone:phone.identity disk:MGCopyDisk.real cancelled:nil];
        [t match:[[MGAlbum alloc] initWithPhotos:phone->list] cancelled:nil];
        for (int n = 0; n < 5; n++) CHECK(t.marks[n] == 1, @"%d", n);
        return t.checked.count;
    };
    CHECK(checked(i.journal.target) == 0);
    MGImport *j = Begin(phone, JournalFor(phone, phone->list, @"looked", Flat(), MGCopyDisk.real), MGCopyDisk.real);
    Wait(j);
    CHECK(j.verified == 5 && checked(j.journal.target) == 5 && [MGJournal open:j.journal.path].copies[4]->checkedOnce);
}

/// A memory card or any other folder instead of a phone. It is taken out in the middle.
static void TestFolder(void) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *card = P(@"card"), *away = P(@"card away");
    [fm createDirectoryAtPath:[card stringByAppendingPathComponent:@"DCIM/100CARD"] withIntermediateDirectories:YES attributes:nil error:nil];
    [fm createDirectoryAtPath:[card stringByAppendingPathComponent:@".hidden"] withIntermediateDirectories:YES attributes:nil error:nil];
    for (int n = 0; n < 6; n++) {
        NSMutableData *d = [NSMutableData dataWithLength:3000000 + n];
        Fill(d.mutableBytes, 7 + n, 0, d.length);
        [d writeToFile:[card stringByAppendingPathComponent:[NSString stringWithFormat:@"DCIM/100CARD/ż%d.JPG", n]] atomically:NO];
    }
    for (NSString *other in @[@"notes.txt", @".hidden/a.jpg"]) [[NSData dataWithBytes:"x" length:1] writeToFile:[card stringByAppendingPathComponent:other] atomically:NO];
    [[NSData dataWithBytes:"top" length:3] writeToFile:[card stringByAppendingPathComponent:@"top.png"] atomically:NO];
    MGPhotoFolder *source = [MGPhotoFolder at:card];
    CHECK([[MGPhotoFolder known:source.identity].path isEqualToString:source.path] && ![MGPhotoFolder known:@"0123"] && !source.mayDelete && ![source remove:nil error:nil]);
    [source open];
    for (int n = 0; n < 500 && source.state != MGPhoneReady; n++) usleep(10000);
    CHECK(source.photos.count == 7 && [[source.photos valueForKeyPath:@"folder"] containsObject:@"DCIM/100CARD"], @"%@", source.photos);
    MGPhoto *last = [source at:@"DCIM/100CARD/ż5.JPG"].firstObject;
    CHECK(last && last->size == 3000005 && [source read:last at:3000000 length:100 error:nil].length == 5 && ![source at:@"DCIM/none.jpg"].count);
    MGJournal *j = [MGJournal new];
    j.phone = source.identity;
    j.phoneName = source.name;
    j.target = P(@"from card");
    j.volume = [MGCopyDisk.real volumeOf:P(@"")];
    CHECK([j beginWith:source.photos in:Journals() error:nil]);
    [fm moveItemAtPath:card toPath:away error:nil];
    MGImport *i = [MGImport importInto:j from:source disk:MGCopyDisk.real completion:^(MGImport *done) { ended = done; }];
    for (int n = 0; n < 500 && !i.problem; n++) { usleep(10000); [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.001]]; }
    CHECK([i.problem hasPrefix:@"The disk with the photos is not connected."], @"%@", i.problem);
    [fm moveItemAtPath:away toPath:card error:nil];
    Wait(i);
    CHECK(i.end == MGImportDone && i.verified == 7 && !i.failed.count, @"%ld %lu %@", i.end, i.verified, [i.failed.firstObject description]);
    for (MGCopy *c in j.copies) CHECK([[NSData dataWithContentsOfFile:[card stringByAppendingPathComponent:c->photo->path]] isEqualToData:[NSData dataWithContentsOfFile:[j.target stringByAppendingPathComponent:c->place]]], @"%@ %d %@ %@", c->photo->path, c->state, c->place, c->why);
    [source close];
}

#pragma mark A sudden end

/// The same phone for every start of the program: what it has follows from numbers.
static MGFakePhone *SamePhone(void) {
    MGFakePhone *phone = [MGFakePhone new];
    for (int i = 0; i < 25; i++) {
        MGPhoto *p = [MGPhoto path:[NSString stringWithFormat:@"DCIM/%dAPPLE/IMG_%04d.HEIC", 100 + i / 10, i % 10] size:100000 + i * 777 date:1750000000 + i * 86400 * 9];
        phone->seeds[p->path] = @(1000000 + i * 1000003);
        [phone->list addObject:p];
    }
    MGPhoto *film = [MGPhoto path:@"DCIM/100APPLE/Film.MOV" size:(60 << 20) + 12345 date:1750000000];
    phone->seeds[film->path] = @777;
    [phone->list insertObject:film atIndex:12];
    return phone;
}

/// What the child process does: goes on with the work until somebody ends it.
static int Child(void) {
    MGFakePhone *phone = SamePhone();
    NSString *path = [MGJournal unfinishedIn:Journals()].allKeys.firstObject;
    MGJournal *journal = path ? [MGJournal open:path] : nil;
    if (!journal) {
        for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:Journals() error:nil]) if ([n hasSuffix:@".jsonl"] && [MGJournal open:[Journals() stringByAppendingPathComponent:n]].finished) return 0;
        MGOrder *o = [MGOrder new];
        journal = JournalFor(phone, phone->list, @"kill", o, MGCopyDisk.real);
    }
    MGImport *i = Begin(phone, journal, MGCopyDisk.real);
    Wait(i);
    return i.end == MGImportDone && !i.failed.count && !failures ? 0 : 1;
}

extern char **environ;
static void TestKilling(const char *me) {
    [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
    int kills = 0, ended = 0;
    for (int n = 0; n < 200; n++) {
        const char *arguments[] = { me, "child", root.fileSystemRepresentation, NULL };
        pid_t child;
        if (posix_spawn(&child, me, NULL, NULL, (char **)arguments, environ)) { CHECK(NO); return; }
        int status = 0;
        // The first milliseconds are the start of the program; afterwards anything may be under way.
        useconds_t until = 15000 + arc4random_uniform(140000);
        for (useconds_t t = 0; t < until && !waitpid(child, &status, WNOHANG); t += 1000) usleep(1000);
        if (!kill(child, SIGKILL) && waitpid(child, &status, 0) == child) kills++;
        if (WIFEXITED(status) && !WEXITSTATUS(status)) {   // done: once more from the beginning
            MGFakePhone *phone = SamePhone();
            MGJournal *j = [MGJournal allIn:Journals()].firstObject;
            NSMutableSet *places = [NSMutableSet set];
            for (MGCopy *c in j.copies) { CHECK(c.hasCopy && IsCopy(phone, c->photo, [j.target stringByAppendingPathComponent:c->place]), @"%@ %@", c->photo->path, c->place); [places addObject:c->place]; }
            CHECK(places.count == 26 && FilesIn(@"kill").count == 26, @"%@", FilesIn(@"kill"));
            [NSFileManager.defaultManager removeItemAtPath:P(@"kill") error:nil];
            [NSFileManager.defaultManager removeItemAtPath:Journals() error:nil];
            ended++;
        } else CHECK(!WIFEXITED(status), @"the child failed");
    }
    CHECK(kills > 100 && ended > 2, @"%d killed, %d came to the end", kills, ended);
    printf("200 starts: %d killed, %d times it came to the end\n", kills, ended);
}

#pragma mark Deleting

static MGErase *EraseOf(MGImport *i, MGFakePhone *phone, MGCopyDisk *disk) { return [MGErase of:i.journal from:phone disk:disk]; }

/// Never, whatever happened: a file that left the phone has its copy, and the journal and the phone say the same.
static void CheckErased(MGFakePhone *phone, NSArray<MGPhoto *> *before, MGErase *e, int line) {
    NSMutableSet *known = [NSMutableSet set];
    for (MGCopy *c in e.journal.copies) {
        BOOL there = [phone at:c->photo->path].count > 0;
        if (!there) CHECK(c->state == MGCopyDeleted || (c->state == MGCopyDeleting && e.unknown), @"line %d: %@ %d", line, c->photo->path, c->state);
        if (c->state == MGCopyDeleted) CHECK(!there, @"line %d: %@", line, c->photo->path);
        if (!there) CHECK(IsCopy(phone, c->photo, [e.journal.target stringByAppendingPathComponent:c->place]), @"line %d: %@", line, c->place);
        if (!there) [known addObject:c->photo->path];
    }
    for (MGPhoto *p in before) CHECK([phone at:p->path].count || [known containsObject:p->path], @"line %d: %@", line, p->path);
    CHECK(phone->opened == 0, @"line %d: %d", line, phone->opened);
    CHECK(e.finished && e.end != MGEraseWaiting, @"line %d", line);
    // What the journal says is the same after a restart.
    MGJournal *again = [MGJournal open:e.journal.path];
    for (NSUInteger n = 0; n < again.copies.count; n++) CHECK(again.copies[n]->state == e.journal.copies[n]->state, @"line %d: %lu", line, n);
}

static NSArray<NSNumber *> *Reasons(MGErase *e) { return [[NSSet setWithArray:e.staying.allValues].allObjects sortedArrayUsingSelector:@selector(compare:)]; }

static void TestErasing(void) {
    // The rules, with the cases that all three systems share
    NSArray *names = @[@"route_is_cable_mtp", @"platform_can_delete", @"icloud_off", @"target_is_local_disk", @"target_connected", @"copy_hash_from_phone_bytes", @"copy_reread_uncached",
        @"hashes_equal", @"copy_unchanged_since_check", @"phone_size_same", @"phone_date_same", @"one_object_with_path", @"unit_complete", @"confirmed_in_this_run"];
    NSArray *codes = @[@"droga", @"system", @"icloud", @"cel", @"dysk-odlaczony", @"brak-sumy-z-telefonu", @"kopia-niesprawdzona", @"kopia-inna", @"kopia-zmieniona", @"telefon-zmieniony", @"telefon-zmieniony",
        @"niejednoznaczny", @"para", @"brak-zgody", @"wolno"];
    CHECK(names.count == MGFactCount && codes.count == MGFactCount + 1);
    const char *file = getenv("MG_CASES");
    NSArray *cases = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(file ?: "../shared/phone-delete-cases.json")] ?: NSData.data options:0 error:nil];
    CHECK(cases.count >= 31, @"%lu", cases.count);
    for (NSDictionary *c in cases) {
        MGFacts f = { 0 };
        for (NSString *name in c[@"in"]) {
            NSUInteger n = [names indexOfObject:name];
            CHECK(n != NSNotFound, @"%@", name);
            id value = c[@"in"][name];
            if (n != NSNotFound && value != NSNull.null) f.is[n] = [value boolValue] ? 1 : -1;
        }
        EQUAL(codes[MGAgainst(&f)], c[@"expect"]);
    }
    for (MGFact f = 0; f <= MGPhoneRefused; f++) CHECK((f == MGFactCount) == !MGWhyItStays(f), @"%ld", f);

    // Everything goes
    MGFakeDisk *disk = [MGFakeDisk new];
    int folder = 0;
#define FRESH(count, film) phone = PhoneWith(count, film); disk = [MGFakeDisk new]; before = phone->list.copy; i = Import(phone, [NSString stringWithFormat:@"erase%d", folder++], nil, disk); e = EraseOf(i, phone, disk)
#define RUN() [e run]; CheckErased(phone, before, e, __LINE__)
    MGFakePhone *phone; NSArray<MGPhoto *> *before; MGImport *i; MGErase *e;
    FRESH(10, 20 << 20);
    CHECK([e plan] && e.ready.count == before.count && !e.staying.count, @"%lu %@", e.ready.count, e.staying);
    CHECK(!phone->removed.count);
    RUN();
    CHECK(e.isWhole && e.deleted.count == before.count && !phone->list.count && e.freed > 20 << 20 && !e.text.length, @"%@ %@", e.result, e.text);
    // Nothing without a question: `run` alone, or a second time
    FRESH(5, 0);
    RUN();
    CHECK(!phone->removed.count && !e.deleted.count);
    // An iPhone, a cloud, a server
    for (int k = 0; k < 3; k++) {
        FRESH(5, 0);
        if (k == 0) phone->isApple = YES;
        if (k == 1) phone->isCloud = YES;
        if (k == 2) disk->isServer = YES;
        CHECK([e plan] && !e.ready.count, @"%d", k);
        EQUAL(Reasons(e), (@[@[@(MGFactRoute)], @[@(MGFactCloudOff)], @[@(MGFactLocalDisk)]][k]));
        RUN();
        CHECK(!phone->removed.count);
    }
    // Copies that were not checked, or were checked before a new start of the program
    FRESH(5, 0);
    MGJournal *old = [MGJournal open:i.journal.path];
    e = [MGErase of:old from:phone disk:disk];
    CHECK([e plan] && !e.ready.count);
    EQUAL(Reasons(e), @[@(MGFactReadAgain)]);
    // Files that came as a whole, and one whose size the phone does not know
    phone = PhoneWith(5, 0);
    [phone->onlyWhole addObject:phone->list[1]->path];
    [phone add:@"DCIM/unknown.jpg" size:MGUnknownSize date:1700000000];
    phone->real[@"DCIM/unknown.jpg"] = @5000;
    [phone->onlyWhole addObject:@"DCIM/unknown.jpg"];
    before = phone->list.copy;
    i = Import(phone, @"whole", nil, disk);
    e = EraseOf(i, phone, disk);
    CHECK([e plan] && e.ready.count == before.count - 2, @"%lu %@", e.ready.count, e.staying);
    EQUAL(Reasons(e), @[@(MGFactPhoneSums)]);
    RUN();
    CHECK(phone->list.count == 2 && e.deleted.count == before.count - 2);
    // Every fifth is refused; the work goes on, and it stops after three in a row
    FRESH(20, 0);
    CHECK([e plan]);
    phone->onRemove = ^(int n, MGPhoto *p) { return n % 5 == 4 ? 0 : 1; };
    RUN();
    CHECK(e.end == MGEraseDone && e.staying.count == before.count / 5 && phone->list.count == e.staying.count, @"%@", e.staying);
    EQUAL(Reasons(e), @[@(MGPhoneRefused)]);
    FRESH(20, 0);
    CHECK([e plan]);
    phone->onRemove = ^(int n, MGPhoto *p) { return n < 2 ? 1 : 0; };
    RUN();
    CHECK(e.end == MGEraseRefused && phone->removed.count == 5 && e.deleted.count == 2, @"%lu", phone->removed.count);
    // The phone says yes and keeps the files
    FRESH(3, 0);
    CHECK([e plan]);
    phone->keepsAll = YES;
    RUN();
    CHECK(!e.deleted.count && phone->list.count == before.count && e.staying.count == before.count, @"%@", e.result);
    // Silence after the command: whether the file is gone is known only when the phone is back
    for (int gone = 0; gone < 2; gone++) {
        FRESH(10, 0);
        CHECK([e plan]);
        phone->onRemove = ^(int n, MGPhoto *p) { return n < 4 ? 1 : gone ? -1 : -2; };
        RUN();
        CHECK(e.end == MGErasePhoneAway && phone->removed.count == 5 && e.unknown == 5 && !e.deleted.count, @"%lu %lu", e.unknown, e.deleted.count);
        phone->now = MGPhoneReady;
        phone->onRemove = nil;
        // A restart in between: the journal is read anew, and nothing is asked a second time without the user
        e = [MGErase of:[MGJournal open:i.journal.path] from:phone disk:disk];
        CHECK([e plan] && !e.ready.count && phone->removed.count == 5);
        NSUInteger deleted = 0;
        for (MGCopy *c in e.journal.copies) { CHECK(c->state != MGCopyDeleting); deleted += c->state == MGCopyDeleted; }
        CHECK(deleted == (gone ? 5 : 4) && phone->list.count == before.count - deleted, @"%lu", deleted);
    }
    // A phone that comes back locked shows nothing, which does not mean that everything is gone
    FRESH(6, 0);
    CHECK([e plan]);
    NSMutableArray *all = phone->list;
    phone->onRemove = ^(int n, MGPhoto *p) { return n < 2 ? 1 : -3; };
    MGFakePhone *locked = phone;
    phone->onReconnect = ^{ if (locked->removed.count) locked->list = [NSMutableArray array]; };
    [e run];
    phone->list = all;
    phone->onReconnect = nil;
    CHECK(!e.deleted.count && e.unknown == 3, @"%lu %lu", e.deleted.count, e.unknown);
    FRESH(6, 0);
    locked = phone;
    phone->onReconnect = ^{ locked->list = [NSMutableArray array]; };
    all = phone->list;
    CHECK(![e plan] && [e.text isEqualToString:MGPhoneMessage(MGPhoneEmpty)], @"%@", e.text);
    phone->list = all;
    phone->onReconnect = nil;
    // The photo was replaced by another one: told by the list
    FRESH(6, 0);
    CHECK([e plan] && e.ready.count == before.count);
    MGPhoto *first = phone->list[0], *other = [MGPhoto path:first->path size:first->size date:first->date + 1];
    phone->list[0] = other;
    RUN();
    CHECK(phone->list.count == 1 && phone->list[0] == other);
    EQUAL(e.staying.allValues, @[@(MGFactPhoneDate)]);
    // The same size and date, told only by the bytes; at the beginning, in the middle and at the end
    FRESH(6, 0);
    CHECK([e plan]);
    phone->seeds[phone->list[2]->path] = @12345;
    [e run];
    CHECK(phone->list.count == 1 && e.deleted.count == before.count - 1);
    EQUAL(e.staying.allValues, @[@(MGFactEqual)]);
    // Two files with one path
    FRESH(6, 0);
    [phone add:phone->list[3]->path size:phone->list[3]->size date:phone->list[3]->date];
    CHECK([e plan] && e.ready.count == before.count - 1);
    EQUAL(Reasons(e), @[@(MGFactOnlyOne)]);
    // The copy was changed after it was checked, before and after the question
    for (int k = 0; k < 2; k++) {
        FRESH(6, 0);
        if (k) CHECK([e plan]);
        MGCopy *c = i.journal.copies[1];
        NSString *copy = [i.journal.target stringByAppendingPathComponent:c->place];
        int out = open(copy.fileSystemRepresentation, O_WRONLY);
        pwrite(out, "x", 1, c->length / 2);
        close(out);
        if (!k) CHECK([e plan] && e.ready.count == before.count - 1);
        [e run];
        CHECK(phone->list.count == 1 && phone->list[0] == c->photo);
        EQUAL(Reasons(e), @[@(MGFactCopyUnchanged)]);
    }
    // A photo and what belongs to it go together or stay together
    phone = [MGFakePhone new];
    disk = [MGFakeDisk new];
    for (NSString *n in @[@"IMG_1.HEIC", @"IMG_1.MOV", @"IMG_1.AAE", @"IMG_2.HEIC", @"IMG_2.MOV", @"IMG_3.HEIC"]) [phone add:[@"DCIM/" stringByAppendingString:n] size:30000 + n.hash % 1000 date:1700000000];
    [phone->unreadable addObject:@"DCIM/IMG_1.MOV"];
    i = Import(phone, @"pairs", nil, disk);
    [phone add:@"DCIM/IMG_3.MOV" size:777 date:1700000000];   // came later
    before = phone->list.copy;
    e = EraseOf(i, phone, disk);
    CHECK([e plan] && e.ready.count == 2, @"%@", e.staying);
    EQUAL(Reasons(e), @[@(MGFactWholeUnit)]);
    phone->onRemove = ^(int n, MGPhoto *p) { return n == 0 ? 0 : 1; };   // the photo is refused, so its film is not asked for
    RUN();
    CHECK(phone->removed.count == 1 && phone->list.count == before.count);
    // Only what was confirmed: a file that became ready afterwards stays
    FRESH(4, 0);
    MGPhoto *late = phone->list[0];
    phone->list[0] = [MGPhoto path:late->path size:late->size + 1 date:late->date];
    CHECK([e plan] && e.ready.count == before.count - 1);
    phone->list[0] = late;
    RUN();
    CHECK(phone->list.count == 1 && phone->list[0] == late);
    EQUAL(e.staying.allValues, @[@(MGFactConsent)]);
    // The disk goes away in the middle, or was away for a moment
    for (int k = 0; k < 2; k++) {
        FRESH(8, 0);
        CHECK([e plan]);
        MGFakeDisk *d = disk;
        phone->onRemove = ^(int n, MGPhoto *p) { if (n == 2) { if (k) d->connected++; else d->away = YES; } return 1; };
        RUN();
        CHECK(e.end == MGEraseDiskAway && phone->removed.count == 3 && e.deleted.count == 3, @"%d %lu", k, phone->removed.count);
    }
    FRESH(8, 0);
    disk->connected++;
    CHECK([e plan] && !e.ready.count);
    EQUAL(Reasons(e), @[@(MGFactDiskThere)]);
    // Cancelled
    FRESH(8, 0);
    CHECK([e plan]);
    MGErase *now = e;
    phone->onRemove = ^(int n, MGPhoto *p) { if (n == 2) [now cancel]; return 1; };
    RUN();
    CHECK(e.end == MGEraseCancelled && e.deleted.count == 3 && phone->list.count == before.count - 3 && e.text.length);
    phone->onRemove = nil;
    // A phone that gives less than it was asked for
    FRESH(8, 9 << 20);
    phone->shortAnswers = YES;
    CHECK([e plan]);
    RUN();
    CHECK(e.isWhole, @"%@ %@", e.text, e.staying);
    // One copy, and then a second one on another disk
    FRESH(4, 0);
    MGJournal.folder = Journals();
    CHECK(!MGHasSecondCopy(i.journal));
    disk = [MGFakeDisk new];
    disk->other = YES;
    MGImport *second = Import(phone, @"second", nil, disk);
    CHECK(second.end == MGImportDone && MGHasSecondCopy(i.journal) && MGHasSecondCopy(second.journal));

    // Anything at any moment, many times
    for (int n = 0; n < 60; n++) {
        srandom(n);
        FRESH(12, 0);
        CHECK([e plan]);
        MGFakeDisk *d = disk;
        MGErase *own = e;
        MGFakePhone *f = phone;
        phone->onRemove = ^(int k, MGPhoto *p) {
            switch (random() % 24) {
                case 0: return -1;
                case 1: return -2;
                case 2: case 3: case 4: return 0;
                case 5: d->away = YES; return 1;
                case 6: [own cancel]; return 1;
                case 7: f->list[random() % MAX(1, f->list.count - 1)] = [MGPhoto path:@"DCIM/new.jpg" size:5 date:6]; return 0;
                default: return 1;
            }
        };
        [e run];
        for (MGPhoto *p in before) {
            if ([phone at:p->path].count) continue;
            MGCopy *copy = nil;
            for (MGCopy *c in i.journal.copies) if ([c->photo->path isEqualToString:p->path]) copy = c;
            CHECK(IsCopy(phone, p, [i.journal.target stringByAppendingPathComponent:copy->place]), @"%d", n);
        }
        CHECK(phone->opened == 0 && e.finished);
    }
}

#pragma mark Speed

/// Takes the bytes and forgets them, so that only the program itself is measured.
@interface MGNoDisk : MGFakeDisk
@end
@implementation MGNoDisk
- (BOOL)write:(NSData *)data to:(int)file at:(int64_t)offset error:(NSError **)error { return YES; }
@end

#pragma mark In a panel

static NSArray<NSString *> *Names(NSArray<MGItem *> *items) { return [[items valueForKey:@"name"] sortedArrayUsingSelector:@selector(compare:)]; }
static MGItem *Named(NSArray<MGItem *> *items, NSString *name) { for (MGItem *it in items) if ([it->name isEqualToString:name]) return it; return nil; }

static void TestSpace(void) {
    MGJournal.folder = Journals();
    MGFakePhone *phone = PhoneWith(40, 30 << 20);
    MGPhoto *huge = [phone add:@"DCIM/100APPLE/huge.mov" size:MGUnknownSize date:0];
    [phone add:@"DCIM/100APPLE/Deep/er/x.jpg" size:1000 date:1750000000];
    MGPhoneSpace *space = [[MGPhoneSpace alloc] initWithSource:phone];
    NSString *key = space.key, *(^in)(NSString *) = ^(NSString *path) { return [key stringByAppendingPathComponent:path]; };
    [MGSpaces add:space];
    CHECK([MGSpaces of:in(@"DCIM")] == space && ![MGSpaces of:@"/phone:x"] && ![MGSpaces of:@"other:x/y"] && ![MGSpaces of:@"a/b:c"] && ![MGSpaces of:@""]);
    EQUAL([MGPhoneSpace identityOf:[MGPhoneSpace keyOf:@"Ż/ó %1:2"]], @"Ż/ó %1:2");
    CHECK([[MGPhoneSpace keyOf:@"a/b"] rangeOfString:@"/"].location == NSNotFound);

    NSArray<MGItem *> *top = [space list:key flat:NO cancelled:nil error:nil];
    EQUAL(Names(top), (@[@"All photos and videos", @"DCIM"]));
    int64_t all = 1000 + (30 << 20);
    for (int i = 0; i < 40; i++) all += 200000 + i * 1000;
    MGItem *album = Named(top, @"All photos and videos"), *dcim = Named(top, @"DCIM");
    CHECK(album->size == all && dcim->size == all && dcim->isFolder && dcim->isRemote && dcim->modified == 1750000000 + 39 * 86400, @"%lld %lld", album->size, all);
    CHECK([space isAlbum:album.path] && ![space isAlbum:key] && ![space above:key] && [[space above:album.path] isEqualToString:key] && [[space titleOf:album.path] isEqualToString:album->name] && [[space titleOf:key] isEqualToString:@"Test phone"]);
    NSArray<MGItem *> *files = [space list:in(@"DCIM/100APPLE") flat:NO cancelled:nil error:nil];
    CHECK(files.count == 43 && files[0]->isParent && [files[0].path isEqualToString:in(@"DCIM")] && [Named(files, @"Deep").path isEqualToString:in(@"DCIM/100APPLE/Deep")], @"%lu", files.count);
    CHECK(!Named(files, @"huge.mov")->sizeKnown && [Named(files, @"huge.mov").sizeText hasPrefix:@"> 4"] && ![space isQuick:Named(files, @"huge.mov")]);
    CHECK([space list:in(@"DCIM/100APPLE") flat:YES cancelled:nil error:nil].count == 43 && [space list:album.path flat:NO cancelled:nil error:nil].count == 44 && [space list:in(@"DCIM/nothing") flat:NO cancelled:nil error:nil].count == 1);
    CHECK([space photosOf:@[album]].count == 43 && [space photosOf:@[dcim]].count == 43 && [space photosOf:(@[Named(files, @"Deep"), Named(files, @"huge.mov")])].lastObject == huge);
    for (MGNeed need = MGNeedWrite; need <= MGNeedRealPath; need++) CHECK(need == MGNeedMove || [space refuses:need].length);
    CHECK(![space refuses:MGNeedMove]);
    phone->isApple = YES;
    CHECK([space refuses:MGNeedMove].length);
    [phone->list removeObject:huge];
    phone->list = phone->list.mutableCopy;

    // What was copied has a sign, as long as the copy is there.
    MGOrder *below = [MGOrder new];
    below.layout = MGLayoutBelow;
    below.base = @"DCIM/100APPLE";
    MGImport *i = Import(phone, @"copy", below, nil);
    CHECK(i.end == MGImportDone && [MGFileOps exists:P(@"copy/Deep/er/x.jpg")] && [MGFileOps exists:P(@"copy/DCIM/101APPLE/Film.MOV")], @"%@", FilesIn(@"copy"));
    files = [space list:in(@"DCIM/100APPLE") flat:NO cancelled:nil error:nil];
    CHECK(Named(files, @"IMG_0003.HEIC")->copied && Named(files, @"IMG_0004.HEIC")->copied);
    [NSFileManager.defaultManager removeItemAtPath:P(@"copy/IMG_0003.HEIC") error:nil];
    Write(@"copy/IMG_0004.HEIC", @"something else");
    files = [space list:in(@"DCIM/100APPLE") flat:NO cancelled:nil error:nil];
    CHECK(!Named(files, @"IMG_0003.HEIC")->copied && !Named(files, @"IMG_0004.HEIC")->copied && Named(files, @"IMG_0005.HEIC")->copied);

    // Looking at a file
    NSError *error = nil;
    MGItem *one = Named(files, @"IMG_0003.HEIC"), *film = Named([space list:in(@"DCIM/101APPLE") flat:NO cancelled:nil error:nil], @"Film.MOV");
    CHECK([space isQuick:one] && ![space isQuick:film]);
    CHECK([space fetch:one to:P(@"look/a.HEIC") cancelled:nil error:&error] && IsCopy(phone, one->handle, P(@"look/a.HEIC")), @"%@", error);
    CHECK([space fetch:film to:P(@"look/f.MOV") cancelled:nil error:&error] && IsCopy(phone, film->handle, P(@"look/f.MOV")), @"%@", error);
    __block int asked = 0;
    CHECK(![space fetch:film to:P(@"look/g.MOV") cancelled:^BOOL{ return ++asked > 2; } error:&error] && !error);
    [phone->onlyWhole addObject:((MGPhoto *)one->handle)->path];
    CHECK([space fetch:one to:P(@"look/b.HEIC") cancelled:nil error:&error] && IsCopy(phone, one->handle, P(@"look/b.HEIC")), @"%@", error);
    [phone->unreadable addObject:((MGPhoto *)one->handle)->path];
    CHECK(![space fetch:one to:P(@"look/c.HEIC") cancelled:nil error:&error] && error.localizedDescription.length);
    phone->now = MGPhoneAway;
    CHECK(![space fetch:film to:P(@"look/d.MOV") cancelled:nil error:&error] && [error.localizedDescription containsString:@"Test phone"], @"%@", error);
    CHECK([space list:in(@"DCIM") flat:NO cancelled:nil error:nil].count == 1 && [space.waits containsString:@"Connect the phone"]);
    phone->now = MGPhoneReady;
    CHECK(!space.waits);
    EQUAL(FilesIn(@"look"), (@[@"a.HEIC", @"b.HEIC", @"f.MOV"]));   // nothing in part is left

    // A phone with one storage shows at once what is in it.
    phone = [MGFakePhone new];
    [phone add:@"Internal storage/DCIM/Camera/1.jpg" size:10 date:1];
    [phone add:@"Internal storage/Pictures/2.jpg" size:20 date:2];
    space = [[MGPhoneSpace alloc] initWithSource:phone];
    top = [space list:space.key flat:NO cancelled:nil error:nil];
    EQUAL(Names(top), (@[@"All photos and videos", @"DCIM", @"Pictures"]));
    EQUAL([space above:Named(top, @"DCIM").path], space.key);
    EQUAL([space inside:Named(top, @"DCIM").path], @"Internal storage/DCIM");
}

/// Somebody looks at one photo after another while a long copy is under way.
static void TestLine(void) {
    MGJournal.folder = Journals();
    MGFakePhone *phone = PhoneWith(60, 400 << 20);
    phone->slow = 0.01;
    MGPhoneSpace *space = [[MGPhoneSpace alloc] initWithSource:phone];
    NSArray<MGItem *> *files = [space list:[space.key stringByAppendingPathComponent:@"DCIM/100APPLE"] flat:NO cancelled:nil error:nil];
    __block int looked = 0;
    __block double longest = 0;
    _Atomic(BOOL) over = NO, *isOver = &over;
    dispatch_semaphore_t ended = dispatch_semaphore_create(0);
    MGJournal *journal = JournalFor(phone, phone->list, @"line", Flat(), MGCopyDisk.real);
    dispatch_async(dispatch_get_global_queue(0, 0), ^{
        for (NSUInteger n = 1; !*isOver; n = n % (files.count - 1) + 1) {
            double start = CFAbsoluteTimeGetCurrent();
            if (![space fetch:files[n] to:P(@"seen/x") cancelled:nil error:nil]) break;
            longest = MAX(longest, CFAbsoluteTimeGetCurrent() - start);
            looked++;
        }
        dispatch_semaphore_signal(ended);
    });
    MGImport *i = Begin(phone, journal, MGCopyDisk.real);
    while (!i.finished) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    over = YES;
    dispatch_semaphore_wait(ended, DISPATCH_TIME_FOREVER);
    CHECK(i.end == MGImportDone && !i.failed.count && looked > 5 && longest < 2, @"%d looks, the longest %.2f s", looked, longest);
    CheckCopies(phone, i, __LINE__);
    // By itself: how the time is shared
    MGLine *line = [MGLine to:phone];
    __block double copying = 0, looking = 0;
    __block _Atomic(BOOL) *stop = isOver;
    over = NO;
    dispatch_group_t both = dispatch_group_create();
    for (int look = 0; look < 2; look++) dispatch_group_async(both, dispatch_get_global_queue(0, 0), ^{
        while (!*stop) [line rank:look ? MGRankLook : MGRankCopy unless:nil ask:^{
            double start = CFAbsoluteTimeGetCurrent();
            usleep(5000);
            *(look ? &looking : &copying) += CFAbsoluteTimeGetCurrent() - start;
        }];
    });
    usleep(1500000);
    over = YES;
    dispatch_group_wait(both, DISPATCH_TIME_FOREVER);
    double share = looking / (looking + copying);
    CHECK(share > 0.05 && share < 0.23, @"looking took %.0f %%", share * 100);
}

#pragma mark The system's side of a phone

@interface MGFakeFolder : ICCameraFolder { @public NSString *title; } @end
@implementation MGFakeFolder
- (NSString *)name { return title; }
- (ICCameraFolder *)parentFolder { return nil; }
@end
@interface MGFakeFile : ICCameraFile { @public NSString *title; MGFakeFolder *folder; } @end
@implementation MGFakeFile
- (NSString *)name { return title; }
- (NSString *)originalFilename { return title; }
- (ICCameraFolder *)parentFolder { return folder; }
- (off_t)fileSize { return [title hasPrefix:@"."] ? 0 : 1000; }
- (NSDate *)fileModificationDate { return [NSDate dateWithTimeIntervalSince1970:1750000000]; }
- (NSArray *)sidecarFiles { return nil; }
@end
/// Gives the next of its lists at every new session.
@interface MGFakeDevice : NSObject {
@public
    NSArray<NSArray<NSString *> *> *lists;
    int sessions, closed;
}
@property (weak) id delegate;
@property BOOL hasOpenSession;
@property NSArray *mediaFiles;
@end
@implementation MGFakeDevice
- (NSString *)name { return @"Galaxy"; }
- (NSString *)productKind { return @"Camera Phone"; }
- (NSString *)systemSymbolName { return @"iphone"; }
- (BOOL)isAccessRestrictedAppleDevice { return NO; }
- (BOOL)iCloudPhotosEnabled { return NO; }
- (int)usbVendorID { return 0x04e8; }
- (NSArray *)capabilities { return @[]; }
- (NSUInteger)contentCatalogPercentCompleted { return 0; }
- (void)requestOpenSession {
    NSMutableArray *files = [NSMutableArray array];
    for (NSString *path in lists[MIN((NSUInteger)sessions, lists.count - 1)]) {
        MGFakeFile *f = [MGFakeFile alloc];
        f->folder = [MGFakeFolder alloc];
        f->folder->title = path.stringByDeletingLastPathComponent;
        f->title = path.lastPathComponent;
        [files addObject:f];
    }
    sessions++;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.hasOpenSession = YES;
        self.mediaFiles = files;
        [self.delegate device:(id)self didOpenSessionWithError:nil];
        [self.delegate deviceDidBecomeReadyWithCompleteContentCatalog:(id)self];
    });
}
- (void)requestCloseSession { closed++; dispatch_async(dispatch_get_main_queue(), ^{ self.hasOpenSession = NO; [self.delegate device:(id)self didCloseSessionWithError:nil]; }); }
@end
@interface MGPhone (Tests)
- (void)attach:(ICCameraDevice *)device;
- (void)detach;
@end

/// The states that a phone with these lists goes through, one letter each: Listing, Empty, Ready with the number of its files.
static NSString *StatesOf(MGPhone *phone, MGFakeDevice *device, NSArray *lists, NSUInteger wanted) {
    device->lists = lists;
    device->sessions = 0;
    if (phone.state == MGPhoneAway) [phone attach:(id)device];
    NSMutableArray *seen = [NSMutableArray array];
    double end = CFAbsoluteTimeGetCurrent() + 5;
    while (CFAbsoluteTimeGetCurrent() < end) {
        MGPhoneState state = phone.state;
        NSString *now = state == MGPhoneReady ? [NSString stringWithFormat:@"R%lu", phone.photos.count] : state == MGPhoneEmpty ? @"E" : state == MGPhoneListing ? @"L" : @"?";
        if (![seen.lastObject isEqualToString:now]) [seen addObject:now];
        if ((NSUInteger)device->sessions >= wanted && (state == MGPhoneReady || ![lists.lastObject count])) break;
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.0005]];
    }
    return [seen componentsJoinedByString:@" "];
}

/// While another program reads from the phone, its list comes empty and without an error.
static void TestEmptyList(void) {
    NSArray *two = @[@"A/1.jpg", @"A/2.jpg", @"B/3.jpg"], *half = @[@"A/1.jpg", @"A/2.jpg"];
    MGPhone *phone = [MGPhone new];
    MGFakeDevice *device = [MGFakeDevice new];
    [phone open];
    NSString *states = StatesOf(phone, device, @[@[], @[], two], 3);
    CHECK([states isEqualToString:@"L E R3"], @"%@", states);
    CHECK(device->closed == 2, @"the session is given back while the program waits: %d", device->closed);
    // The same later: what was there is not gone.
    [phone reconnect];
    states = StatesOf(phone, device, @[@[], two], 2);
    CHECK([states isEqualToString:@"L E R3"], @"%@", states);
    // One folder came without its files
    [phone reconnect];
    states = StatesOf(phone, device, @[half, two], 2);
    CHECK([states isEqualToString:@"L E R3"], @"%@", states);
    // Every time: somebody has deleted them on the phone.
    [phone reconnect];
    states = StatesOf(phone, device, @[half], 4);
    CHECK([states isEqualToString:@"L E R2"] && device->sessions == 4, @"%@, %d", states, device->sessions);
    [phone reconnect];
    states = StatesOf(phone, device, @[half], 1);
    CHECK([states isEqualToString:@"L R2"], @"%@", states);
    // Nothing at all is never believed, however often it comes.
    [phone reconnect];
    states = StatesOf(phone, device, @[@[]], 7);
    CHECK([states isEqualToString:@"L E"] && phone.state == MGPhoneEmpty, @"%@", states);
    CHECK([MGPhoneMessage(phone.state) containsString:@"no files now"], @"%@", MGPhoneMessage(phone.state));
    // Films that a camera has only begun are no files, and a folder with nothing else is not a list.
    states = StatesOf(phone, device, @[@[@"A/.temp-123.mp4"], @[@"A/.temp-123.mp4", @"A/1.jpg", @"A/2.jpg"]], 2);
    CHECK([states isEqualToString:@"E R2"], @"%@", states);
    [phone detach];
    CHECK(phone.state == MGPhoneAway);
}

static double Megabytes(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    return task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) ? 0 : info.phys_footprint / 1048576.0;
}

static void MeasureCopying(void) {
    MGFakePhone *phone = [MGFakePhone new];
    int64_t total = 6LL << 30, film = 2LL << 30;
    [phone add:@"DCIM/A/Film.MOV" size:film date:1750000000];
    for (int i = 0; total - film > (int64_t)i * 3000000; i++) [phone add:[NSString stringWithFormat:@"DCIM/A/IMG_%05d.HEIC", i] size:3000000 date:1750000000 + i];
    double before = Megabytes();
    CFAbsoluteTime start = CFAbsoluteTimeGetCurrent();
    MGImport *i = Import(phone, @"speed", nil, nil);
    double all = CFAbsoluteTimeGetCurrent() - start;
    start = CFAbsoluteTimeGetCurrent();
    for (MGPhoto *p in phone->list) for (int64_t at = 0; at < p->size; at += MGChunk) @autoreleasepool { [phone content:p at:at length:MIN(MGChunk, p->size - at)]; }
    double own = CFAbsoluteTimeGetCurrent() - start;
    printf("%.1f GB in %lu files, copied and read again: %.1f s (%.0f MB/s); the made-up phone alone: %.1f s; memory %.0f MB more; %s\n", i.totalBytes / 1e9, phone->list.count, all, i.totalBytes / 1e6 / all, own, Megabytes() - before, i.end == MGImportDone ? "good" : "BAD");
}

int main(int count, const char **arguments) {
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        MGImport.patience = 0.004;
        if (count > 2 && !strcmp(arguments[1], "child")) { root = @(arguments[2]); return Child(); }
        char template[] = "/private/tmp/margib-files-phone.XXXXXX";
        root = @(mkdtemp(template));
        if (count > 1 && !strcmp(arguments[1], "speed")) MeasureCopying();
        else {
            MGLanguage.current = @"en";
            const char *only = getenv("MG_ONLY");
            void (*tests[])(void) = { TestNames, TestDatesInFiles, TestAlbum, TestPlan, TestJournal, TestCopying, TestBadFiles, TestLeaving, TestDisks, TestSkipping, TestReplaced, TestPower, TestPulled, TestSpace, TestLine, TestErasing, TestPartOfList, TestEmptyList, TestFolder };
            const int all = sizeof tests / sizeof *tests;
            for (int i = 0; i < all; i++) if (!only || atoi(only) == i) tests[i]();
            if (!only || atoi(only) == all) TestKilling(arguments[0]);
        }
        [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        printf("%d checks, %d failed\n", checks, failures);
        return failures > 0;
    }
}
