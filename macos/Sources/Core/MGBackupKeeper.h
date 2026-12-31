// When backups are made, and how they stand. One for each backup, shared by the sidebar and the windows. Main thread.
#import "MGBackupRun.h"

/// The object is the keeper, or nil when the list of backups has changed.
extern NSNotificationName const MGBackupMoved;

/// How a backup stands in one cloud.
typedef NS_ENUM(uint8_t, MGBackupStand) {
    MGBackupStandUnknown,    // nothing was copied yet, or nobody has looked since the program has started
    MGBackupStandCopied,     // every file is in the folder of the cloud; its program does not say whether it has sent the files
    MGBackupStandSending,
    MGBackupStandSent,
    MGBackupStandWaits,      // the cloud is not there
    MGBackupStandEmptied,
    MGBackupStandFailed,
};

@interface MGBackupKeeper : NSObject
+ (instancetype)of:(MGBackup *)backup;
/// Looks at the clock from now on, watches folders, and copies what is due.
+ (void)start;
/// After a change of the settings of a backup, or of the list.
+ (void)refresh;
/// The program ends: the file that is being copied may take a moment, and nothing new begins.
+ (void)end;
@property (class, readonly) BOOL isBusy;
/// Copies that stand in the queue of the window.
@property (class, readonly) NSUInteger queued;
/// How many times faster the clock goes; for tests.
@property (class) double haste;
/// Puts jobs into the queue of the window. Those that run by themselves have none.
@property (class, copy) void (^queue)(MGJob *job);
/// The user has to know something, at most once a day: the backup, and what it is.
@property (class, copy) void (^tell)(MGBackup *backup, NSString *text);
/// Why nothing runs by itself at the moment, for example because the battery is low. nil when nothing hinders. A test may answer instead.
@property (class, copy) NSString *(^hindered)(void);

@property (readonly) MGBackup *backup;
@property (readonly) MGBackupLook *look;          // the last one
@property (readonly) BOOL isLooking, isCopying;
@property (readonly) MGJob *job;
@property (readonly) NSArray<MGBackupResult *> *results;   // of the last copy since the program has started
@property (readonly) NSString *waitsFor;          // why it does not run by itself now
/// For the sidebar: "!", "↑ 5" or nil.
@property (readonly) NSString *sign;
- (MGBackupStand)standIn:(NSUInteger)place;
/// The state in words, and a second line that explains it.
- (NSString *)wordsIn:(NSUInteger)place more:(NSString **)more;
@property (readonly) NSUInteger sending;          // files that are on their way in all clouds
- (NSUInteger)sendingIn:(NSUInteger)place;

/// Compares. `deep` also asks for lists of folders that are only in the cloud.
- (void)look:(BOOL)deep then:(void (^)(MGBackupLook *look))then;
/// Copies what the user has chosen, and moves `away` to the earlier versions. nil for `files`: what goes without a question.
- (void)copy:(NSArray<MGBackupFile *> *)files goes:(BOOL (^)(MGBackupFile *file, NSUInteger place))goes away:(NSArray<MGBackupFile *> *)away then:(void (^)(NSArray<MGBackupResult *> *results))then;
/// "Copy Now". `then` gets NO when somebody has to look first, or has to give the password.
- (void)copyNow:(void (^)(BOOL went))then;
- (void)pause:(BOOL)on;
/// Another password, or none for nil. It waits for a copy that runs, and none begins meanwhile: files with two passwords are never in one folder.
- (void)encryptWith:(NSString *)password keep:(BOOL)keep then:(void (^)(NSError *error))then;
@end
