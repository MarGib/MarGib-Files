// New versions: finding one on GitHub, fetching and checking it, and putting it in the place of this application.
#import <Foundation/Foundation.h>

/// A published version that has a file for the Mac.
@interface MGRelease : NSObject
@property (readonly) NSString *version;   // "3.2" for the tag v3.2.0
@property (readonly) NSURL *page, *file, *signature;
/// The newest one after `version` in an answer of GitHub. Drafts, trials and versions without a file for the Mac do not count.
+ (MGRelease *)newestIn:(NSData *)answer after:(NSString *)version;
@end

/// Compares by numbers: 3.1 = 3.1.0 < 3.2 < 3.10.
NSComparisonResult MGCompareVersions(NSString *a, NSString *b);

typedef NS_ENUM(NSInteger, MGUpdateState) {
    MGUpdateNone, MGUpdateAvailable, MGUpdateLoading, MGUpdatePreparing,
    MGUpdateWaiting,   // for the end of copying
    MGUpdateReady,     // only the restart is missing
};

@interface MGUpdate : NSObject
@property (class, readonly) MGUpdate *shared;
@property (readonly) MGUpdateState state;
@property (readonly) MGRelease *found;
/// 0...1 while the file is coming.
@property (readonly) double fraction;
/// Called on the main thread after every change.
@property (copy) void (^changed)(void);
/// Whether the application can end now without interrupting anything.
@property (copy) BOOL (^idle)(void);
/// Ends the application. It may refuse, for example because of an unsaved text.
@property (copy) void (^quit)(void);
@property (copy) void (^failed)(NSError *error);

/// Looks now and then every few hours, as long as `wanted` says so.
- (void)startWhile:(BOOL (^)(void))wanted;
/// `answer` comes on the main thread with an error when GitHub cannot be reached.
- (void)check:(void (^)(NSError *error))answer;
/// Fetches, checks, waits until nothing is running, then restarts in the new version.
- (void)install;
- (void)cancel;
/// The last act of this version: the new one takes its place and is started. Does nothing unless `quit` was called for it.
- (void)finish;
/// The first act of the new version. `text` says what happened when an update was under way; `worked` whether it did.
+ (void)welcome:(void (^)(NSString *text, BOOL worked))text;

/// Where the application really is. One that was downloaded and never moved is started by macOS from a temporary copy.
@property (class, readonly) NSString *home;
/// Why the application there cannot be replaced, or nil.
+ (NSError *)obstacleAt:(NSString *)app;
/// Whether the holder of the private key has signed the file.
+ (BOOL)file:(NSData *)file hasSignature:(NSData *)signature key:(NSString *)key;
/// Two applications change places in one step, so there is a complete one at every moment.
+ (BOOL)swap:(NSString *)a with:(NSString *)b error:(NSError **)error;
@end
