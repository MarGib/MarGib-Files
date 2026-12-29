// What will be copied from a phone, and whether it fits. Everything is counted from lists in memory, so that every click in
// the window has its answer at once.
#import "MGCopyDisk.h"
#import "MGJournal.h"

/// A file in the folder with the copies.
@interface MGThere : NSObject {
@public
    NSString *path;
    int64_t size;
    struct timespec date;
}
/// nil when it is not there, or not a file.
+ (instancetype)at:(NSString *)path;
/// It has the date that every copy gets. Another photo may have taken the place, with the same name and size.
- (BOOL)hasDateOf:(MGPhoto *)photo;
@end

/// The folder for the copies, as it was read in the background.
@interface MGTarget : NSObject
+ (instancetype)read:(NSString *)folder journals:(NSArray<MGJournal *> *)journals phone:(NSString *)phone disk:(MGCopyDisk *)disk cancelled:(BOOL (^)(void))cancelled;
@property (readonly) NSString *folder, *volume;
@property (readonly) MGPast *past;
@property MGRoom room;
/// A copy from earlier work whose content is known; it still has its size, and if possible its date. Paths in `bad` are passed over.
- (MGCopy *)knownCopyOf:(MGPhoto *)photo at:(NSString **)path without:(NSSet<NSString *> *)bad;
/// A file that is probably the same: its name and size say so, and the date, unless the name holds one; cameras use names again.
/// A file stands only for one, so those in `used` are passed over.
- (MGThere *)probableCopyOf:(MGPhoto *)photo used:(NSSet<NSString *> *)used;
- (NSArray<MGThere *> *)filesOfSize:(int64_t)size;
/// Where a copy of earlier work is now; nil when its disk is not connected.
- (NSString *)pathOf:(MGCopy *)copy;
/// Compares the whole phone with the folder. Takes a moment; afterwards every plan is counted at once.
- (void)match:(MGAlbum *)album cancelled:(BOOL (^)(void))cancelled;
/// For every photo of the album: 0 is new, 1 is in the folder, 2 is on another disk.
@property (readonly) const uint8_t *marks;
/// Photos whose copy in the folder was read again and compared.
@property (readonly) NSIndexSet *checked;
@end

typedef NS_ENUM(NSInteger, MGWanted) { MGWantAll, MGWantPhotos, MGWantFilms };

@interface MGWish : NSObject
@property MGWanted kinds;
/// `to` does not belong to it. A file without a date is there only when all dates are.
@property time_t from, to;
@property NSIndexSet *folders;
/// Files that are copied to another disk come here too.
@property BOOL alsoHere;
/// Only these photos, chosen in the table; nil for all that fit.
@property NSIndexSet *only;
@end

typedef struct { NSUInteger files; int64_t bytes; } MGAmount;

@interface MGPlan : NSObject {
@public
    MGAmount copied, photos, films, there, elsewhere;   // `copied` is what has to come from the phone
    int64_t left;         // stays free; less than nothing when it does not fit
    int64_t missing;      // so much more room is needed
    MGAmount part;        // the oldest ones that fit, when not all do
    time_t partEnds;
}
/// Numbers of all chosen files. Those that are there already only need to be checked.
@property (readonly) NSIndexSet *chosen, *tooLarge, *partChosen;
+ (instancetype)planFor:(MGWish *)wish album:(MGAlbum *)album target:(MGTarget *)target;
@end
