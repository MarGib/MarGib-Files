// The SFTP protocol, version 3, over the ssh that ships with macOS. No windows here, and nothing that decides for the user.
// Every call waits for its answer, so none is for the main thread. Several threads may use one connection.
#import "MGItem.h"
#import "MGSsh.h"

/// Answers of the server; the code of an error in this domain. All other codes come from the server as they are.
extern NSErrorDomain const MGSftpDomain;
typedef NS_ENUM(NSInteger, MGSftpCode) {
    MGSftpMissing = 2, MGSftpRefused = 3, MGSftpFailure = 4, MGSftpUnsupported = 8,
    MGSftpExists = 100, MGSftpNotEmpty,       // what the server only calls a failure
    MGSftpElsewhere,                          // maybe a link to another folder
    MGSftpChanged,                            // the server has another file now than the one that was seen
    MGSftpUnsafe,                             // the server lets nobody replace this file safely
    MGSftpLost = 200, MGSftpCancelled,
    MGSftpWrongLogin = 300, MGSftpChangedKey, MGSftpUnknownKey, MGSftpNoServer, MGSftpNoFiles, MGSftpCertificate,   // why there is no connection
};

NSError *MGSftpProblem(NSInteger code, NSString *path, NSString *said);

typedef struct {
    int64_t size;
    time_t modified;
    uint32_t mode;
    BOOL hasSize, hasTime, hasMode;
} MGSftpFacts;
#define MGSftpIsFolder(f) (((f).mode & S_IFMT) == S_IFDIR)
#define MGSftpIsLink(f) (((f).mode & S_IFMT) == S_IFLNK)

@interface MGSftp : NSObject
/// Signs in. Where there is no SFTP, an MGScp takes its place. `password` is sent once at most; without one, or for another server on the way, `ask` is asked. `cancelled` works at once.
+ (instancetype)connect:(NSString *)host user:(NSString *)user port:(NSInteger)port password:(NSString *)password
                    ask:(void (^)(MGQuestion *question))ask cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
- (void)close;
/// NO after the connection was lost or closed.
@property (readonly) BOOL stands;
/// A password that the user has typed in and the server has accepted.
@property (readonly) NSString *password;
/// How many bytes fit into one request.
@property (readonly) NSUInteger most;
/// The server can put a file in the place of another one in one step.
@property (readonly) BOOL replaces;
/// The server can copy by itself.
@property (readonly) BOOL copies;
/// Its lists tell the seconds.
@property (readonly) BOOL exact;

/// Names that are no text, with their bytes. Connections to one server share them.
@property (readonly) NSMutableDictionary<NSString *, NSData *> *odd;
- (void)shareNamesWith:(NSMutableDictionary<NSString *, NSData *> *)odd;
/// Paths are texts everywhere. A name that is no text is shown with "�", and `odd` remembers its bytes.
- (NSString *)realPath:(NSString *)path error:(NSError **)error;
/// Hands over the entries as they come, about a hundred at a time. Links to folders are folders, with the mark of a link.
- (BOOL)list:(NSString *)path part:(void (^)(NSArray<MGItem *> *items))part cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// With `follow` that of the target of a link.
- (BOOL)facts:(MGSftpFacts *)facts of:(NSString *)path follow:(BOOL)follow error:(NSError **)error;
- (BOOL)makeFolder:(NSString *)path error:(NSError **)error;
/// Never in the place of something that is there.
- (BOOL)makeFile:(NSString *)path error:(NSError **)error;
- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error;
/// In one step in the place of `to`. Only when it `replaces`.
- (BOOL)replace:(NSString *)to by:(NSString *)from error:(NSError **)error;
/// A file, or a link and never its target.
- (BOOL)removeFile:(NSString *)path error:(NSError **)error;
- (BOOL)removeFolder:(NSString *)path error:(NSError **)error;
/// `mode` 0 and `modified` 0 stay as they are.
- (BOOL)set:(NSString *)path mode:(uint32_t)mode modified:(time_t)modified error:(NSError **)error;
/// -1 when the server does not tell.
- (int64_t)freeAt:(NSString *)path;

/// The bytes from `offset` on into an open file of this Mac. `moved` hears of every piece and says NO to stop. `reached`: until there
/// everything has arrived, also when it fails. The size of the file on the server has to be the same at the end.
- (BOOL)read:(NSString *)path from:(int64_t)offset into:(int)file moved:(BOOL (^)(int64_t bytes))moved reached:(int64_t *)reached error:(NSError **)error;
/// The first bytes of a file, for a look.
- (NSData *)start:(NSString *)path length:(NSUInteger)length error:(NSError **)error;
/// The other way. With `offset` 0 the file must not be there yet; it gets the rights 600.
- (BOOL)write:(int)file to:(NSString *)path from:(int64_t)offset moved:(BOOL (^)(int64_t bytes))moved reached:(int64_t *)reached error:(NSError **)error;
/// Straight into a file that is there, which keeps its owner and its rights.
- (BOOL)overwrite:(NSString *)path with:(int)file moved:(BOOL (^)(int64_t bytes))moved error:(NSError **)error;
/// From one file of the server to a new one. Only when it `copies`.
- (BOOL)copy:(NSString *)from to:(NSString *)to size:(int64_t)size moved:(BOOL (^)(int64_t bytes))moved error:(NSError **)error;
@end

/// Names and items, for whoever gets them in another way.
@interface MGSftp (Names)
- (NSData *)bytesOf:(NSString *)path;
- (NSString *)nameOf:(NSData *)bytes in:(NSString *)folder;
- (MGItem *)itemNamed:(NSString *)name in:(NSString *)folder facts:(MGSftpFacts)f;
@end
