// Backups to clouds: folders of this Mac that are copied, one way only, into the folders that programs of cloud services watch. Those programs
// send the files; nothing here signs in anywhere. A backup is a set of ordinary files:
//   <cloud>/Backups/<computer>/<name>/<folder>/…   and   <cloud>/Backups/<computer>/<name>/Earlier versions/<time>/<folder>/…
#import "MGWeb.h"
@class MGCloud, MGSecret;

typedef NS_ENUM(NSInteger, MGBackupWhen) { MGBackupByHand, MGBackupDaily, MGBackupAfterChanges };
typedef NS_ENUM(NSInteger, MGBackupSecrets) { MGBackupSecretsUnasked, MGBackupSecretsCopied, MGBackupSecretsLeftOut };
enum { MGBackupMostPlaces = 16 };

/// One cloud that a backup goes to.
@interface MGBackupPlace : NSObject
@property (readonly) NSString *service, *title;
@property (readonly) NSString *root;     // the folder of the cloud
@property (readonly) NSString *folder;   // that of the backup in it
/// The cloud is there now. Its folder is never made by this program: a missing one means that the copy waits, and never that something was deleted.
@property (readonly) BOOL isThere;
@property (readonly) MGWebRecord *record;
/// Files that somebody has changed there and that the user wants to stay so, until they change on this Mac.
@property (readonly) MGWebRecord *left;
/// Why this cloud does not take a name; nil when it does. `relative` is a path in the backup.
- (NSString *)refuses:(NSString *)relative;
@end

@interface MGBackup : NSObject
/// Where the list, the records and unfinished files are; tests have a folder of their own.
@property (class, copy) NSString *home;
/// In the order in which they came.
@property (class, readonly) NSArray<MGBackup *> *all;
/// Not kept before `save`.
+ (instancetype)named:(NSString *)name sources:(NSArray<NSString *> *)sources clouds:(NSArray<MGCloud *> *)clouds;
/// A place in a cloud that is only described, for example by a test.
+ (instancetype)named:(NSString *)name sources:(NSArray<NSString *> *)sources roots:(NSArray<NSDictionary<NSString *, id> *> *)roots computer:(NSString *)computer;
/// Clouds as `take:` wants them.
+ (NSArray<NSDictionary<NSString *, id> *> *)rootsOf:(NSArray<MGCloud *> *)clouds;
/// Why a folder cannot be backed up to these clouds; nil when it can.
+ (NSString *)refusalOf:(NSString *)source with:(NSArray<NSString *> *)sources roots:(NSArray<NSString *> *)roots;
/// The usual list of what is not copied. Files with passwords are not on it: the user is asked about them.
@property (class, readonly) NSArray<NSString *> *usual;

@property (readonly) NSString *ident;
@property (readonly) NSString *name;
@property (readonly) NSArray<NSString *> *sources;
@property (readonly) NSArray<NSString *> *labels;    // the folders of the sources in the backup
@property (readonly) NSArray<MGBackupPlace *> *places;
@property (readonly) NSString *earlier;              // the name of the folder for earlier versions
@property (copy) NSArray<NSString *> *skipped;
@property MGBackupWhen when;
@property MGBackupSecrets secrets;
@property BOOL onlyThere;        // after sending, the copy does not have to stay on this Mac
@property BOOL paused;           // by the user
@property (copy) NSString *halt; // why it waits for a decision, or nil
@property (copy) NSDate *last;   // when everything was copied the last time
@property (copy) NSDate *failing;// since when it does not work
@property (copy) NSDate *told;   // when the user was told
@property BOOL seen;             // the first copy was agreed to in the preview
@property (readonly) BOOL isEncrypted;
@property (readonly) BOOL isSaved;
/// Changes what the user may change later. Other sources or clouds keep what is known of the old ones.
- (void)take:(NSArray<NSString *> *)sources roots:(NSArray<NSDictionary<NSString *, id> *> *)roots;
- (void)save;
/// Changes with the folders in the clouds and with the password: what was found out before a change does not count after it.
@property (readonly) NSString *mark;
/// Only from the list and with its records; the files stay in the clouds.
- (void)forget;
/// Its own place on this Mac.
@property (readonly) NSString *place;
/// The path of a file of this Mac for one in the backup.
- (NSString *)hereOf:(NSString *)key;
/// Whether the rules leave out this path in the backup. A pattern with "/" at the beginning means the whole path, others the name.
- (BOOL)skips:(NSString *)key;

#pragma mark Encryption
/// With this password from now on, or without one for nil. When files were copied already, a new set begins beside the old one.
/// For a new backup without a password this looks for a folder without encrypted files.
- (BOOL)encryptWith:(NSString *)password keep:(BOOL)keep error:(NSError **)error;
/// The password that is known since the program has started, or from the keychain. nil: somebody has to be asked.
@property (readonly) MGSecret *secret;
/// What the encrypted files of this set begin with.
@property (readonly) NSData *salt;
/// Its folders get files now, so no other password may use them, also when this backup is gone.
- (void)uses;
/// NO when it is the wrong one.
- (BOOL)unlock:(NSString *)password keep:(BOOL)keep;
@end

/// The name of this Mac, as it can stand in the path of a backup.
NSString *MGBackupComputer(void);
