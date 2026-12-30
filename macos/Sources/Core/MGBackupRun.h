// Carries out a backup: copies files to clouds, puts away what they replace, restores, and clears old versions. For the background.
#import "MGBackupLook.h"
#import "MGTransfer.h"

/// How a copy to one cloud ended.
@interface MGBackupResult : NSObject
@property (readonly) NSUInteger copied;
@property (readonly) NSDictionary<NSString *, NSString *> *failed;   // reasons by path
@property (readonly) NSString *stopped;                              // why the rest of this cloud waits, or nil
@property (readonly) NSArray<NSString *> *sent;                      // paths on this Mac of what was copied: the program of the cloud sends them now
@end

@interface MGBackupRun : NSObject
/// Copies files to those places where `goes` says so. Every place gets a result, in the order of `backup.places`. One file is whole at any moment:
/// the old one, or the new one; the old one is kept with the earlier versions. `last` stops after the file that is being copied.
+ (NSArray<MGBackupResult *> *)copy:(NSArray<MGBackupFile *> *)files of:(MGBackup *)backup goes:(BOOL (^)(MGBackupFile *file, NSUInteger place))goes last:(BOOL (^)(void))last job:(MGJob *)job;
/// Moves files that were deleted here to the earlier versions.
+ (NSArray<MGBackupResult *> *)putAway:(NSArray<MGBackupFile *> *)files of:(MGBackup *)backup job:(MGJob *)job;
/// The user wants files to stay as they are there.
+ (void)leave:(NSArray<MGBackupFile *> *)files of:(MGBackup *)backup;
/// How much more this Mac has to hold until the clouds have the files. Copies on the same disk take no space of their own.
+ (int64_t)spaceFor:(NSArray<MGBackupFile *> *)files of:(MGBackup *)backup goes:(BOOL (^)(MGBackupFile *file, NSUInteger place))goes;
/// The free space on the disk where a path is, and what always stays free there.
+ (int64_t)freeAt:(NSString *)path;
+ (int64_t)reserveAt:(NSString *)path;
/// Forgets what an interrupted copy has left on this Mac.
+ (void)tidy:(MGBackup *)backup;

#pragma mark Earlier versions
/// Folders of earlier versions in one place, the newest first.
+ (NSArray<NSString *> *)versionsIn:(MGBackupPlace *)place of:(MGBackup *)backup;
+ (NSDate *)dateOf:(NSString *)version;
/// Files of a version, or of the latest copy for nil. `deep` as in the look.
+ (NSDictionary<NSString *, MGWebSide *> *)filesOf:(NSString *)version in:(MGBackupPlace *)place of:(MGBackup *)backup deep:(BOOL)deep;
/// Into a folder, where nothing is ever replaced. Encrypted files are opened with `secret`.
+ (NSUInteger)restore:(NSArray<NSString *> *)keys from:(NSDictionary<NSString *, MGWebSide *> *)files version:(NSString *)version in:(MGBackupPlace *)place of:(MGBackup *)backup secret:(MGSecret *)secret to:(NSString *)folder job:(MGJob *)job;
/// Deletes whole versions for good.
+ (void)clear:(NSArray<NSString *> *)versions in:(MGBackupPlace *)place of:(MGBackup *)backup job:(MGJob *)job;

#pragma mark Sending
typedef NS_ENUM(uint8_t, MGBackupSending) { MGBackupSendingUnknown, MGBackupSendingOn, MGBackupSendingDone, MGBackupSendingFailed };
/// What the program of the cloud says about a file. A test may answer instead.
+ (MGBackupSending)sendingOf:(NSString *)path error:(NSError **)error;
@property (class, copy) MGBackupSending (^answer)(NSString *path);
/// Whether macOS lets go of the content of files there.
+ (BOOL)canLetGo:(NSString *)root;
/// Leaves the content of a file only in the cloud. NO when its program does not allow it now.
+ (BOOL)letGo:(NSString *)path;
/// A test may answer instead.
@property (class, copy) BOOL (^going)(NSString *path);
@end
