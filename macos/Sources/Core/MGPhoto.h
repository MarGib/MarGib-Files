// What a phone has: photos and films, which of them belong together, when they were taken, and where their copies go.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGPhotoKind) { MGNoPhoto, MGPicture, MGFilm, MGSide };   // a side file says something about a photo

/// The size of a file that is too large for the 32 bits in which some phones tell it.
static const int64_t MGUnknownSize = -1;

@interface MGPhoto : NSObject {
@public
    NSString *path;   // on the phone, with its folders: "DCIM/100APPLE/IMG_0001.HEIC"
    NSString *name;   // for the copy; mostly the end of the path
    int64_t size;
    time_t date;      // 0 when the phone does not say
}
+ (instancetype)path:(NSString *)path size:(int64_t)size date:(time_t)date;
@property (readonly) NSString *folder;
@end

MGPhotoKind MGKindOf(NSString *name);

#pragma mark When

/// From 1990 until tomorrow. Other dates are clocks that nobody has set.
BOOL MGIsLikelyDate(time_t date);
/// "20260714_101512.jpg", "IMG-20260714-WA0001.jpg", "Screenshot 2026-07-14 at 10.15.12.png"; 0 when there is none.
time_t MGDateInName(NSString *name);
/// What the camera wrote into the file; 0 when nothing.
time_t MGDateInFile(NSString *path);
/// The first one that can be believed: `written` by the camera, in the name, of the file.
time_t MGDateTaken(MGPhoto *photo, time_t written);

#pragma mark Where

typedef NS_ENUM(NSInteger, MGLayout) {
    MGLayoutYearAndMonth,   // 2026/2026-07
    MGLayoutMonth,          // 2026-07
    MGLayoutYear,
    MGLayoutAsOnPhone,
    MGLayoutNone,
    MGLayoutBelow,          // as on the phone, below the folder `base`: for files copied from a panel
};

/// The order in the folder with the copies. The names of its folders are chosen once, in the language of that day.
@interface MGOrder : NSObject
@property MGLayout layout;
/// Names of the folders for photos and films; nil when they stay together.
@property (copy) NSString *photosFolder, *filmsFolder;
@property (copy) NSString *noDateFolder, *base;
/// Files with the same content are all kept.
@property BOOL keepsRepeated;
/// What has the name already goes to the Trash when the new file is there, as the user has said.
@property BOOL replaces;
@property (readonly) NSDictionary *facts;
+ (instancetype)facts:(NSDictionary *)facts;
/// The folder of a copy, below the one with all copies. `date` is 0 when nobody knows.
- (NSString *)folderFor:(MGPhoto *)photo taken:(time_t)date film:(BOOL)film;
/// A folder that was used before keeps its layout; -1 for one that says nothing.
+ (NSInteger)layoutOf:(NSString *)folder;
@end

/// A name from another device is only a name, never a way to another folder. Disks for Windows know fewer signs.
NSString *MGSafeName(NSString *name);
/// For comparing: most disks see "É" and "é", or two ways to write "é", as one name.
NSString *MGNameKey(NSString *name);

#pragma mark The whole phone

/// Files that belong together and are never divided: a Live Photo, a RAW with its JPEG, a photo with its changes.
typedef struct {
    uint32_t first, count;   // in `members`
    int64_t size;
    time_t date;             // the oldest one
    BOOL hasPhoto, hasFilm;
} MGUnit;

/// A line in the list of folders.
@interface MGPhoneFolder : NSObject
@property (copy) NSString *path, *title;
@property NSUInteger count;
@property int64_t size;
/// Chosen at the beginning.
@property BOOL usual;
@end

/// All files of a phone, sorted out once, so that every choice can be counted at once.
@interface MGAlbum : NSObject {
@public
    MGUnit *units;
    uint32_t unitCount;
    uint32_t *members;    // numbers of photos, unit by unit
    uint32_t *unitOf;     // for every photo
    uint16_t *folderOf;   // for every photo
}
- (instancetype)initWithPhotos:(NSArray<MGPhoto *> *)photos;
@property (readonly) NSArray<MGPhoto *> *photos;
/// The usual ones first, the largest at the top.
@property (readonly) NSArray<MGPhoneFolder *> *folders;
@end
