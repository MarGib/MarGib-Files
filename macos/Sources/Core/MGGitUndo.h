// Points to go back to. Before anything moves a branch, the state is written down as a commit of its own under
// "refs/margib/undo", with the old state as a parent, so Git never throws it away. It is never sent to a server.
#import "MGGitParts.h"

typedef NS_ENUM(NSInteger, MGGitDid) {
    MGGitDidCommit, MGGitDidAmend, MGGitDidPull, MGGitDidMerge, MGGitDidRebase, MGGitDidTidy, MGGitDidRevert, MGGitDidMove,
    MGGitDidDeleteBranch, MGGitDidDeleteTag, MGGitDidDropShelved,
    MGGitDidTyped,      // a command that the user has typed
};
/// Whether the last operation can be taken back.
typedef NS_ENUM(NSInteger, MGGitWayBack) {
    MGGitWayUnknown,    // there was an error
    MGGitWayFree,
    MGGitWayBroken,     // it was broken off, and the old state can be brought back
    MGGitWayChanged,    // something else has happened since then
    MGGitWaySent,       // a server has it already
};

/// One entry.
@interface MGGitPoint : NSObject
@property (readonly) MGGitDid what;
@property (readonly) NSString *reference;    // the whole name of the branch or tag
@property (readonly) NSString *before;
@property (readonly) NSString *after;        // nil when the operation never came to its end; "" when the reference is gone
@property (readonly) time_t time;
@property (readonly) NSString *kept;         // a copy of files that were not recorded
@property (readonly) NSString *more;         // what else belongs to it
@property (readonly) NSString *identifier, *earlier;   // the commit that holds the entry, and the one before it
@end

@interface MGGit (Undo)
/// Runs something that moves the present branch, with a point to go back to.
- (BOOL)record:(MGGitDid)what more:(NSString *)more error:(NSError **)error by:(BOOL (^)(NSError **error))work;
- (BOOL)record:(MGGitDid)what at:(NSString *)reference before:(NSString *)before copy:(NSString *)copy more:(NSString *)more error:(NSError **)error by:(BOOL (^)(NSError **error))work;
/// Writes down how an operation ended that has stopped on its way.
- (BOOL)closePoint:(MGGitPoint *)point error:(NSError **)error;
/// The last operations, the newest first.
- (NSArray<MGGitPoint *> *)points:(NSError **)error;
/// The operation that would be taken back now. One that was broken off before it did anything is passed over.
- (MGGitPoint *)lastPoint:(MGGitWayBack *)way error:(NSError **)error;
/// Takes the newest one back. `message` is the description of a commit that is no more.
- (BOOL)undo:(MGGitPoint *)point message:(NSString **)message error:(NSError **)error;
@end

/// Removed tags that have words of their own stay here as long as they can come back.
extern NSString *const MGGitKeptTags;
