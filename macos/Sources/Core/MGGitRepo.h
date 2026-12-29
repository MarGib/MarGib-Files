// What the windows know about a repository. Both panels, all tabs and the window of Git share one of these, so Git is asked
// once and not by each of them. All of it belongs on the main thread, except +[MGGitLook at:].
#import "MGGit.h"
@class MGGitPatch;

/// What the files of a repository say by themselves, without Git.
@interface MGGitLook : NSObject
/// nil when the folder belongs to no repository, or Git is switched off in the settings. For the background.
+ (instancetype)at:(NSString *)folder;
@property (readonly) MGGitPlace *place;
@property (readonly) NSString *folder;      // from the folder of the repository
@property (readonly) NSString *head;        // the branch, or the short commit
@property (readonly) BOOL isDetached;
@property (readonly) MGGitAddress *address;
@property (readonly) MGUnfinished unfinished;
@property (readonly) NSDate *lastFetch;
@property (readonly) CFAbsoluteTime time;   // of this look
@end

/// Something is known now that was not known before. The object is the repository.
extern NSNotificationName const MGGitChanged;
/// The user has installed Git, or trusts a repository no longer, so all of them are asked again.
extern NSNotificationName const MGGitInstalled;

@interface MGGitRepo : NSObject
/// The one for this place. It watches the repository as long as somebody keeps it.
+ (instancetype)with:(MGGitLook *)look;
@property (readonly) MGGitLook *look;       // nil once the repository is gone
@property (readonly) MGGitPlace *place;
@property (readonly) MGGit *git;            // nil without Git
@property (readonly) MGGitStatus *status;   // nil until Git has answered
@property (readonly) NSError *problem;      // why it has not
/// No Git is installed that could be used. NO until somebody has looked.
@property (class, readonly) BOOL isMissing;
/// The branch or the short commit.
@property (readonly) NSString *branch;
/// Whether the branch can be sent to a server or got from it.
@property (readonly) BOOL hasServer;
/// Asks Git what has changed: at once for the first time, later calls are collected for a moment. `folder` counts only when
/// the repository is too large to be looked at as a whole.
- (void)refresh:(NSString *)folder;
/// After a command of this program.
- (void)refresh;
/// Which names in a folder Git ignores, in the composed form of Unicode, as far as it was asked. nil when it was not.
- (NSSet<NSString *> *)ignoredIn:(NSString *)folder;
- (void)ignoredIn:(NSString *)folder names:(NSArray<NSString *> *)names then:(void (^)(void))then;
/// Work in the background, one piece after the other.
- (void)run:(void (^)(void))work then:(void (^)(void))then;
/// What the user has written about the next commit, and which files were ticked or not, against the usual choice.
@property (copy) NSString *draft;
@property (readonly) NSMutableDictionary<NSString *, NSNumber *> *choices;
/// Files of which only some parts are chosen.
@property (readonly) NSMutableDictionary<NSString *, MGGitPatch *> *parts;
/// The branches as they were when somebody asked for the last time.
@property (copy) NSArray<MGGitBranch *> *branches;
/// What is spoken with the server now; one thing at a time.
@property id work;
/// The server did not let Git in the last time.
@property BOOL refused;
@end
