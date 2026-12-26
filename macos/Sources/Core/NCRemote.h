// FTP and FTPS through the curl that ships with macOS; SFTP through its OpenSSH, in Terminal.
#import "NCItem.h"

@interface NCSite : NSObject
@property (copy) NSString *name, *protocol, *host, *user, *path;   // protocol: FTP, FTPS or SFTP
@property NSInteger port;
/// Kept in memory only, never saved.
@property (copy) NSString *password;
@property (class) NSArray<NCSite *> *saved;
@property (readonly) BOOL isSFTP;
@end

@interface NCRemote : NSObject
+ (NSMutableArray<NCItem *> *)list:(NSString *)path on:(NCSite *)site error:(NSError **)error;
+ (BOOL)download:(NSString *)remote from:(NCSite *)site to:(NSString *)local error:(NSError **)error;
+ (BOOL)upload:(NSString *)local to:(NSString *)folder on:(NCSite *)site error:(NSError **)error;
+ (BOOL)openSFTP:(NCSite *)site;
/// One line of a LIST answer, Unix or Windows style; nil for lines that are not entries.
+ (NCItem *)itemFromLine:(NSString *)line folder:(NSString *)folder;
@end
