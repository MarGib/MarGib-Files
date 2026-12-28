// FTP and FTPS through the curl that ships with macOS; SFTP through its OpenSSH, in Terminal.
#import "MGItem.h"

@class MGJob;

@interface MGSite : NSObject
@property (copy) NSString *name, *protocol, *host, *user, *path;   // protocol: FTP, FTPS or SFTP
@property NSInteger port;
/// Kept in memory. It is saved only on request, and then in the Keychain of macOS.
@property (copy) NSString *password;
@property BOOL remembers;
@property (class) NSArray<MGSite *> *saved;
@property (readonly) BOOL isSFTP;
/// Puts the password into the Keychain, or takes it out.
- (BOOL)keepPassword:(NSError **)error;
- (void)forgetPassword;
/// From the Keychain; macOS may ask the user first, so not for the main thread. nil when there is none.
- (NSString *)keptPassword;
@end

@interface MGRemote : NSObject
+ (NSMutableArray<MGItem *> *)list:(NSString *)path on:(MGSite *)site error:(NSError **)error;
/// Files and whole folders. For the thread that does the work: returns when all is done, `job` is stopped or the server is gone.
/// Errors of single files go to the job, and the others go on.
+ (void)download:(NSArray<MGItem *> *)items from:(MGSite *)site to:(NSString *)folder job:(MGJob *)job;
/// Files on the server with the same names are replaced.
+ (void)upload:(NSArray<NSString *> *)paths to:(NSString *)folder on:(MGSite *)site job:(MGJob *)job;
+ (BOOL)openSFTP:(MGSite *)site;
/// One line of a LIST answer, Unix or Windows style; nil for lines that are not entries.
+ (MGItem *)itemFromLine:(NSString *)line folder:(NSString *)folder;
@end
