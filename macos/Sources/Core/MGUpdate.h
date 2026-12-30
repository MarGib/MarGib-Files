// New versions: finding one on the server of the author or on GitHub, fetching and checking it, and putting it in the place of this application.
#import <Foundation/Foundation.h>

/// Where versions are published. All send a list of the same kind.
@interface MGUpdatePlace : NSObject
@property (readonly) NSString *name;
/// The server of the author. Its list has no addresses: they are made here, so the list cannot lead anywhere else.
+ (instancetype)server:(NSString *)address;
/// GitHub. `files` is the beginning that all addresses in its list must have.
+ (instancetype)gitHub:(NSString *)list files:(NSString *)files;
/// A copy of the server of the author, for example in the network of a company. Without a proper address it stays silent.
+ (instancetype)own:(NSString *)address;
/// What was typed as the program uses it, or nil: https, http only in the local network, or the whole path of a folder. No name, password or question.
+ (NSString *)proper:(NSString *)address;
/// Whether macOS lets the application speak plain http with it: numbers of a local network, names without a dot and .local.
+ (BOOL)isLocal:(NSString *)host;
@property (readonly) NSURL *list;
@property (readonly) BOOL isOwn;
/// Those that the user has ticked: the own server, the server of the author, GitHub.
@property (class, readonly) NSArray<MGUpdatePlace *> *chosen;
@end

/// A published version that has a file for the Mac.
@interface MGRelease : NSObject
@property (readonly) NSString *version;   // "3.2" for the tag v3.2.0
@property (readonly) NSURL *page, *file, *signature;
/// The newest one after `version` in a list. Drafts, trials and versions without a signed file for the Mac do not count.
+ (MGRelease *)newestIn:(NSData *)answer after:(NSString *)version at:(MGUpdatePlace *)place;
/// The best of what several places have, in their order. The same version at the other places is kept in reserve, one behind the other.
+ (MGRelease *)bestOf:(NSArray<MGRelease *> *)found;
@property (readonly) MGRelease *spare;
/// Whether an answer is a list at all: a page of the hosting may come with "OK" too.
+ (BOOL)isList:(NSData *)answer;
@end

/// What one place has said when it was asked.
@interface MGUpdateOffer : NSObject
@property (readonly) MGUpdatePlace *place;
@property (readonly) BOOL waiting, answered;
/// The newest one there, which may be old; nil without an answer or without a file for the Mac.
@property (readonly) MGRelease *newest;
@property (readonly) BOOL isNewer;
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
/// Another choice of places: what was found counts no more, and they are asked now if that happens by itself.
- (void)placesChanged;
/// `answer` comes on the main thread, with an error when no place has answered or none is chosen.
- (void)check:(void (^)(NSError *error))answer;
/// The same, and `each` tells at once and after every answer how far it is. A silent place holds up none of the others.
- (void)checkEach:(void (^)(NSArray<MGUpdateOffer *> *offers))each then:(void (^)(NSError *error))answer;
/// What the places had at the last check.
@property (readonly) NSArray<MGUpdateOffer *> *offers;
/// Whether there is something to choose: newer versions that are not the same everywhere.
@property (readonly) BOOL differ;
/// Asks only this place and changes nothing. macOS may first want to know whether the application may use the local network.
- (void)ask:(MGUpdatePlace *)place then:(void (^)(MGRelease *newest, BOOL isList))then;
/// Fetches the image of a version and checks its signature; the spare place helps when the first one fails. `then` comes on the main thread.
- (void)fetch:(MGRelease *)release then:(void (^)(NSData *image, MGRelease *from, NSError *error))then;
/// Fetches, checks, waits until nothing is running, then restarts in the new version.
- (void)install;
/// The same with a version that the user has chosen among `offers`. Only the same version from another place may stand in for it.
- (void)install:(MGRelease *)release of:(NSArray<MGUpdateOffer *> *)offers;
- (void)cancel;
/// The last act of this version: the new one takes its place and is started. Does nothing unless `quit` was called for it.
- (void)finish;
/// The first act of the new version. `text` says what happened when an update was under way; `worked` whether it did.
+ (void)welcome:(void (^)(NSString *text, BOOL worked))text;

/// Where the application really is. One that was downloaded and never moved is started by macOS from a temporary copy.
@property (class, readonly) NSString *home;
/// Why the application there cannot be replaced, or nil.
+ (NSError *)obstacleAt:(NSString *)app;
/// Whether an answer may lead from one address to another: to https, from plain http also to http in the local network, and not for ever.
+ (BOOL)mayFollow:(NSURL *)to from:(NSURL *)from after:(NSUInteger)hops;
/// Whether the holder of the private key has signed the file.
+ (BOOL)file:(NSData *)file hasSignature:(NSData *)signature key:(NSString *)key;
/// Two applications change places in one step, so there is a complete one at every moment.
+ (BOOL)swap:(NSString *)a with:(NSString *)b error:(NSError **)error;
@end
