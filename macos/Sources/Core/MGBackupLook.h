// What a backup would have to copy. Compares every cloud with what was copied there the last time. Reads lists of folders and never what is in
// a file that is only in a cloud, so nothing is downloaded.
#import "MGBackup.h"
@class MGWebSide;

typedef NS_ENUM(uint8_t, MGBackupState) {
    MGBackupSame,
    MGBackupNew, MGBackupChanged, MGBackupMissing,   // would be copied; the last one was there and is not any more
    MGBackupLeft,                                    // changed there, and the user leaves it so
    MGBackupOdd,                                     // changed there since the last copy, or perhaps, as it is only in the cloud
    MGBackupOther,                                   // another one, which nobody has copied from here
    MGBackupRefused,                                 // the cloud does not take the name
    MGBackupGone,                                    // deleted here, and there as it was copied
    MGBackupNone,                                    // not there, and nothing to do
};
/// What is copied without a question.
static inline BOOL MGBackupGoes(MGBackupState s) { return s == MGBackupNew || s == MGBackupChanged || s == MGBackupMissing; }

@interface MGBackupFile : NSObject {
@public
    NSString *key;                                   // the path in the backup
    NSString *path;                                  // on this Mac; nil when it was deleted
    int64_t size, time;                              // here, in nanoseconds
    BOOL onlyThere;                                  // its content is only in a cloud
    BOOL secret;                                     // may hold passwords, and nobody has said yet what to do with it
    MGBackupState states[MGBackupMostPlaces];
    int64_t thereSize[MGBackupMostPlaces], thereTime[MGBackupMostPlaces];   // in seconds; -1: not there
    NSString *__strong names[MGBackupMostPlaces];    // how the path is spelled there, when it is there
}
@end

@interface MGBackupLook : NSObject
/// `deep`: also asks for lists of folders that are not on this Mac yet. nil when it was cancelled.
+ (instancetype)at:(MGBackup *)backup deep:(BOOL)deep cancelled:(BOOL (^)(void))cancelled;
@property (readonly) MGBackup *backup;
@property (readonly) NSString *mark;                 // that of the backup when this began
/// All files that are not the same everywhere, by path.
@property (readonly) NSArray<MGBackupFile *> *files;
@property (readonly) NSUInteger same;                // files without changes
@property (readonly) NSUInteger count;               // all files of this Mac
@property (readonly) int64_t bytes;
@property (readonly) NSUInteger links, left;         // links and files that the rules leave out
@property (readonly) NSArray<NSString *> *skipped;   // the first hundred of them, by path
@property (readonly) NSArray<NSString *> *closed;    // folders of this Mac that cannot be read
@property (readonly) NSArray<NSString *> *missing;   // sources that are not there, or have nothing in them although they had
/// By number of the place.
@property (readonly) NSIndexSet *away;               // the cloud is not there
@property (readonly) NSIndexSet *emptied;            // files were copied there, and the folder has none any more
@property (readonly) NSIndexSet *foreign;            // files with another password are there, so nothing is copied to it
/// Files that would go to one place, and how much it is there.
- (NSArray<MGBackupFile *> *)goingTo:(NSUInteger)place;
/// Why somebody has to look before anything is copied: many files have changed at once. nil when it is as always.
@property (readonly) NSString *alarm;
@end

/// Files of a set or of one of its earlier versions in a cloud, by path. Values are those of `there`; encrypted files are named without ".mgenc".
NSDictionary<NSString *, MGWebSide *> *MGBackupFilesIn(NSString *folder, BOOL encrypted, NSString *without, BOOL deep, NSMutableArray<NSString *> *closed, BOOL (^cancelled)(void));
/// Whether the folder in a cloud holds encrypted files with another password than that of the backup. Only files are opened that this Mac has not
/// written itself and that are on it.
BOOL MGBackupIsForeign(MGBackup *backup, MGBackupPlace *place, NSDictionary<NSString *, MGWebSide *> *files);
NSString *MGBackupForeignText(MGBackupPlace *place);
/// The content of this file has to be fetched before it can be read. A test may answer instead.
extern BOOL (^MGBackupIsOnlyThere)(NSString *path);
