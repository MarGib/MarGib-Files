// What a website is doing: which files wait, what the server has, and, when the user wants it, every change on its way there at once.
// One for each site, shared by the panels and the windows. Main thread, except where it says something else.
#import "MGWebSend.h"
#import "MGTransfer.h"

/// The object is the keeper.
extern NSNotificationName const MGWebMoved;
/// Files went to the server by themselves.
extern NSNotificationName const MGWebArrived;

/// Why nothing goes by itself any more until the user has said something.
typedef NS_ENUM(uint8_t, MGWebPause) {
    MGWebGoes,
    MGWebPauseSince,    // changed while the program was closed
    MGWebPauseMany,     // more than 20 files at once
    MGWebPauseBranch,   // another branch of Git
    MGWebPauseJoining,  // Git is in the middle of a merge, a rebase or something like that
    MGWebPauseStash,    // changes were put aside, or came back
    MGWebPauseFolder,   // the folder of the site is not there, or empty
    MGWebPauseSignIn,   // the server wants to know something
    MGWebPauseLeft,     // the user has disconnected
    MGWebPauseDirect,   // the server only allows to write straight into its files
};

@interface MGWebKeeper : NSObject
+ (instancetype)of:(MGWeb *)web;
/// Those that exist now.
@property (class, readonly) NSArray<MGWebKeeper *> *all;
/// Starts the ones that send by themselves, when the program begins.
+ (void)start;
/// The Mac has slept: nobody knows what was missed.
+ (void)awake;

@property (readonly) MGWeb *web;
/// The latest look. The server is what the last comparison, sending or list has told. nil in the first moment.
@property (readonly) MGWebLook *look;
@property (readonly) NSUInteger up, down, odd;       // what goes there, what is newer there, and what the user has to decide
/// "↑", "↓", "!" or nil for a file, or for a folder with such files inside.
- (NSString *)signOf:(NSString *)relative;
/// Both sides were compared since the program has started.
@property (readonly) NSDate *compared;

/// Looks at this Mac. The panels ask for it when they show the site; it watches from then on.
- (void)refresh;
/// Compares both sides. `ask`: the server may ask for a password; otherwise it stays as it was when it wants one. `then` gets nil when it worked.
- (void)compare:(BOOL)ask then:(void (^)(NSError *error))then;
/// Looks at some files and folders on both sides as they are at this moment. All files there, also those that are the same; nil and the reason
/// when the server does not answer.
- (void)lookAt:(NSArray<NSString *> *)paths then:(void (^)(NSArray<MGWebFile *> *files, NSError *error))then;
@property (readonly) BOOL isComparing;
/// How many files of the server were seen until now.
@property (readonly) NSUInteger seen;
- (void)stopComparing;
/// A list of the server that somebody has got anyway.
- (void)saw:(NSArray<MGItem *> *)items in:(NSString *)relative;
/// What the tasks have changed on both sides, after somebody else has let them run.
- (void)did:(NSArray<MGWebTask *> *)tasks;

/// Everything that is saved goes there. Not possible before a comparison without files that nobody knows; `refusal` says why.
@property (nonatomic) BOOL atOnce;
@property (readonly) NSString *refusal;
@property (readonly) MGWebPause pause;
/// Names for the pause: the branch before and the one now, or the reason of the server.
@property (readonly) NSString *before, *now;
/// How many files wait for the user or for their turn.
@property (readonly) NSUInteger waiting;
/// Files that do not go by themselves, with the reason in words.
@property (readonly) NSDictionary<NSString *, NSString *> *held;
@property (readonly) BOOL isSending;
/// The job that is on its way now.
@property (readonly) MGJob *job;
/// There is no connection now; it is tried again and again.
@property (readonly) NSString *problem;
/// Somebody else who sends something says so here.
@property (copy) NSString *lastSent;
@property NSDate *lastTime;
/// The user has seen it: what waits goes now.
- (void)resume;
/// Sends what waits, and calls back when nothing does any more or nothing can go on.
- (void)finish:(void (^)(void))then;
@end
