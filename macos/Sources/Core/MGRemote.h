// FTP and FTPS through the curl that ships with macOS, and the saved sites. SFTP is in MGSftp.
#import "MGItem.h"

@class MGLoad, MGTally;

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

/// The certificate that a server for FTPS shows. Nobody signs in for it.
@interface MGCertificate : NSObject
+ (instancetype)of:(MGSite *)site cancelled:(BOOL (^)(void))cancelled;
/// SHA-256 of all of it, as people compare it; who it is for and until when.
@property (readonly) NSString *fingerprint, *name;
@property (readonly) NSDate *end;
/// From now on this key, and no other one, is good for the server.
- (void)accept;
/// The user accepted another key before, but macOS knows this certificate itself. Then the old key is forgotten.
+ (BOOL)isKnown:(MGSite *)site;
/// Whether another one was accepted before.
@property (readonly) BOOL isAnother;
@end

/// What MGServer asks of an FTP server. Every call signs in anew.
@interface MGRemote : NSObject
/// nil and an error when it could not be read.
+ (NSMutableArray<MGItem *> *)list:(NSString *)path on:(MGSite *)site cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// Many folders with one login, each as a list or an error, with seconds where the server knows them (MLSD).
+ (NSArray *)lists:(NSArray<NSString *> *)paths on:(MGSite *)site cancelled:(BOOL (^)(void))cancelled;
+ (BOOL)knowsSeconds:(MGSite *)site;
/// One line of an MLSD answer; nil for the folder itself and the one above.
+ (MGItem *)itemFromFacts:(NSString *)line folder:(NSString *)folder;
/// Runs commands on the server one after the other, until one is refused. Those with a "*" may fail.
+ (NSError *)command:(NSArray<NSString *> *)commands on:(MGSite *)site;
/// `arrived` hears of every file that is complete. Errors of single files go to the job, and the others go on.
+ (NSArray *)placesOf:(NSArray<NSArray *> *)folders on:(MGSite *)site;
+ (void)move:(NSArray<MGLoad *> *)files up:(BOOL)upload on:(MGSite *)site tally:(MGTally *)tally arrived:(void (^)(MGLoad *load))arrived;
+ (NSError *)overwrite:(MGLoad *)load on:(MGSite *)site;
+ (NSData *)start:(NSString *)path length:(NSUInteger)length on:(MGSite *)site error:(NSError **)error;
/// One line of a LIST answer, Unix or Windows style; nil for lines that are not entries.
+ (MGItem *)itemFromLine:(NSString *)line folder:(NSString *)folder;
@end
