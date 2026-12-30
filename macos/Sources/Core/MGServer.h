// A server as a place for files: the same questions for SFTP, FTPS and FTP. All of it waits for the server, so none is for the main thread.
#import "MGRemote.h"
#import "MGSftp.h"

@class MGJob;

/// One file on its way to or from a server.
@interface MGLoad : NSObject {
@public
    NSString *there;       // its path on the server
    NSString *here;        // on this Mac. A download is written straight to it
    NSString *part;        // the name on the server until all of it is there
    NSString *named;       // what that name is to be, for somebody who has to find it again: ".mg-….part"
    int64_t size, reached;
    time_t modified;
    int mode;              // rights: of the file that is replaced, or of the one that is fetched. -1 when not known
    BOOL replaces;         // the server has a file with this name, which stays until the new one is complete
    MGItem *item;          // what is fetched
    int deep;              // folders between the one that everything goes to and this file; -1 where a link has no place
    int lost;              // how often the connection broke without any progress
    BOOL guarded;          // a file on its way there takes only the place of the one that was seen: `oldSize`, -1 for none, and `oldTime`
    int64_t oldSize;
    time_t oldTime;
    BOOL tells;            // `error` says why it did not arrive, and the job hears nothing of it
    NSError *error;
}
@end

/// The bytes and files of a job. Many threads add to it.
@interface MGTally : NSObject
- (instancetype)initWithJob:(MGJob *)job bytes:(int64_t)bytes files:(NSUInteger)files;
@property (readonly) MGJob *job;
/// When every byte travels twice, over this Mac, each way counts for a half.
@property double weight;
/// The way here of files that go on to another server: it counts bytes, and no files.
- (instancetype)half;
/// NO when the job is to stop. Waits while it is paused, and as long as the speed limit asks for.
- (BOOL)moved:(int64_t)bytes;
/// The same without waiting, for those that wait elsewhere.
- (void)passed:(int64_t)bytes;
- (void)now:(NSString *)name;
- (void)fileDone;
@end

@interface MGServer : NSObject
/// Sites with one address and one user share a server, and so its connections.
+ (instancetype)of:(MGSite *)site;
/// By its key; made from the key itself when it was not used yet.
+ (instancetype)withKey:(NSString *)key;
+ (NSString *)keyOf:(MGSite *)site;
/// What a job says about a file that the server does not let anybody replace safely.
+ (NSString *)unsafe:(NSString *)name;
+ (NSError *)changed:(NSString *)name;
/// Those that are connected, by name.
@property (class, readonly) NSArray<MGServer *> *connected;
/// Shows a question of ssh to the user. Called in the background.
@property (class, copy) void (^ask)(MGServer *server, MGQuestion *question);
/// Work that nobody has asked for right now: what a server wants to know meanwhile is not shown but refused.
+ (void)quietly:(void (^)(void))work;
/// The user has disconnected, and has not come back.
@property (readonly) BOOL isLeft;

@property (readonly) NSString *key;
@property (readonly) NSString *title;
/// "sftp://user@host/path", without the password.
- (NSString *)addressOf:(NSString *)path;
@property MGSite *site;
@property (readonly) BOOL isConnected;
/// Ends every connection and forgets the password.
- (void)disconnect;
/// After a refused login nothing is tried again by itself, because servers lock out whoever does that. The user may.
- (void)allow;
/// Some answers are missing, such as a password, and nobody was asked.
+ (BOOL)needsUser:(NSError *)error;
/// Signs in. The folder to begin with.
- (NSString *)enter:(BOOL (^)(void))cancelled error:(NSError **)error;

/// FTP tells no seconds, and no minutes of what is older than a year.
@property (readonly) BOOL exactDates;
- (NSMutableArray<MGItem *> *)list:(NSString *)path cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// nil when there is nothing; `error` stays empty then.
- (MGItem *)itemAt:(NSString *)path error:(NSError **)error;
/// Some servers show a link to a folder as the folder itself, and what looks like its content belongs to another one. Before anything
/// in a folder is deleted or moved away, the server is asked where it really is.
typedef NS_ENUM(uint8_t, MGStanding) { MGStandingDoubt, MGStandingOwn, MGStandingGone };
/// How far the look goes: not at all, only at it, or also at taking away a link while it is asked.
typedef NS_ENUM(uint8_t, MGCare) { MGCareNone, MGCareMove, MGCareDelete };
- (NSDictionary<NSString *, NSNumber *> *)standing:(NSArray<NSString *> *)folders care:(MGCare)care;
- (NSError *)elsewhere:(NSString *)folder;
/// Everything below these folders, folders before what is in them. Never follows a link. A folder in doubt fails with MGSftpElsewhere.
- (NSArray<MGItem *> *)below:(NSArray<NSString *> *)folders care:(MGCare)care cancelled:(BOOL (^)(void))cancelled failed:(void (^)(NSString *folder, NSError *error))failed;
- (NSArray<MGItem *> *)below:(NSArray<NSString *> *)folders cancelled:(BOOL (^)(void))cancelled failed:(void (^)(NSString *folder, NSError *error))failed;
/// The lists of many folders, in their order, with dates as exact as the server knows them; an error in the place of a list that could not be read.
/// nil when it was cancelled.
- (NSArray *)lists:(NSArray<NSString *> *)folders cancelled:(BOOL (^)(void))cancelled;
/// Whether those dates have seconds.
@property (readonly) BOOL knowsSeconds;
- (int64_t)freeAt:(NSString *)path;
/// Does something for each number, as many at the same time as the server takes well.
- (void)many:(NSUInteger)count do:(void (^)(NSUInteger i))work;

/// None of these takes the place of something that is there.
- (BOOL)makeFolder:(NSString *)path error:(NSError **)error;
- (BOOL)makeFile:(NSString *)path error:(NSError **)error;
- (BOOL)rename:(NSString *)from to:(NSString *)to error:(NSError **)error;
/// For good, with everything inside, and of links only the links.
- (void)remove:(NSArray<MGItem *> *)items job:(MGJob *)job;
/// Who may read, write and run it: 0644.
- (BOOL)set:(NSString *)path mode:(int)mode error:(NSError **)error;
/// A file, a link or an empty folder.
- (BOOL)removeOne:(MGItem *)item error:(NSError **)error;

/// `arrived` hears of every file that is complete, on any thread. Errors of single files go to the job, and the others go on.
- (void)fetch:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *load))arrived;
- (void)send:(NSArray<MGLoad *> *)loads tally:(MGTally *)tally arrived:(void (^)(MGLoad *load))arrived;
/// Straight into the file that is there. For servers that cannot replace one safely, and only when the user agrees.
- (BOOL)overwrite:(MGLoad *)load error:(NSError **)error;
/// The first bytes of a file.
- (NSData *)start:(NSString *)path length:(NSUInteger)length error:(NSError **)error;
/// The server copies by itself.
@property (readonly) BOOL copies;
- (BOOL)copy:(NSString *)from to:(NSString *)to size:(int64_t)size tally:(MGTally *)tally error:(NSError **)error;
@end

/// Whether an error means that there is no connection, rather than that something is not allowed.
BOOL MGIsLost(NSError *error);
BOOL MGIsCancelled(NSError *error);
