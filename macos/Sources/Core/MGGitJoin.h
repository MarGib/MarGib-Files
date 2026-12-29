// Work that brings two histories together and can stop half way: merging, moving a branch onto another one, taking over or
// reverting commits, putting them in order. Each can be broken off or finished, also when another program has begun it.
#import "MGGitShelf.h"
#import "MGGitUndo.h"

typedef NS_ENUM(NSInteger, MGGitJoined) {
    MGGitJoinedNot,             // there was an error, and everything is as before
    MGGitJoinedStopped,         // some files have a conflict, or something else has to be done first
    MGGitJoinedWhole,
    MGGitJoinedAsideConflict,   // done, but the changes that waited aside have a conflict now
    MGGitJoinedAsideWaits,      // done, but they could not come back, so they are still aside
};

/// What stands in the middle of its way.
@interface MGGitStanding : NSObject
/// None when changes that were put aside did not fit.
@property (readonly) MGUnfinished what;
/// The names of both sides as the user knows them, not as Git does. `mine` is "" for changes that were put aside.
@property (readonly) NSString *mine;
/// A branch, or the subject of a commit; "" while commits are put in order.
@property (readonly) NSString *other;
/// Which commit of how many; 0 when that is not known.
@property (readonly) NSInteger turn, turns;
/// This program has begun it, and knows where it goes back to.
@property (readonly) BOOL isOwn;
/// Only a terminal can go on with it.
@property (readonly) BOOL isForeign;
@end

typedef NS_ENUM(NSInteger, MGGitFate) { MGGitFateKeep, MGGitFateJoin, MGGitFateLeave };
/// One line of the list in which commits are put in order.
@interface MGGitEntry : NSObject
+ (instancetype)entry:(MGGitCommit *)commit;
@property (readonly) MGGitCommit *commit;
@property MGGitFate fate;      // join: becomes a part of the one before it
@property (copy) NSString *words;     // other words than before
@end
extern const NSUInteger MGGitMostInOrder;

@interface MGGit (Join)
/// Whether every change of a known file is recorded.
- (BOOL)isClean;
/// The files that would not fit, before anything is touched. nil when this Git cannot say.
- (NSArray<NSString *> *)preview:(NSString *)other;
/// Commits that only the second one has, the newest first.
- (NSArray<MGGitCommit *> *)commitsFrom:(NSString *)from to:(NSString *)to error:(NSError **)error;
/// Whether the user has told Git to put own commits on top when something new comes from the server.
- (BOOL)likesRebase;

// With `aside` the changes that are not recorded wait aside, and come back at the end.
/// Joins a branch with the present one. The name is the short one, which also gets into the words of the commit.
- (MGGitJoined)merge:(NSString *)name aside:(BOOL)aside error:(NSError **)error;
/// What a server has is never written anew, and neither is a history in which branches were joined.
- (BOOL)mayRebase:(NSString *)onto error:(NSError **)error;
- (MGGitJoined)rebase:(NSString *)name onto:(NSString *)onto aside:(BOOL)aside error:(NSError **)error;
/// Takes commits over from another branch, the oldest first.
- (MGGitJoined)pick:(NSArray<MGGitCommit *> *)commits aside:(BOOL)aside error:(NSError **)error;
/// Records the opposite of a commit, which stays in the history.
- (MGGitJoined)revert:(MGGitCommit *)commit aside:(BOOL)aside error:(NSError **)error;
/// Commits that no server has, the newest first, and at most one more than can be put in order.
- (NSArray<MGGitCommit *> *)unsent:(NSError **)error;
/// Writes them anew in this order, the oldest first. `same` is NO when the files are different, though nothing was left out.
- (MGGitJoined)tidy:(NSArray<MGGitEntry *> *)entries aside:(BOOL)aside same:(BOOL *)same error:(NSError **)error;

- (NSString *)subjectOf:(NSString *)commit;
/// A branch that is there, or the subject of the commit.
- (NSString *)titleOf:(NSString *)commit;

/// What has not come to its end; nil for nothing.
- (MGGitStanding *)standing:(NSError **)error;
/// Goes on after all conflicts are solved, to the end or to the next conflict.
- (MGGitJoined)finish:(NSError **)error;
/// Goes back to where it began.
- (MGGitJoined)abort:(NSError **)error;
@end

/// Removing. Whether something is lost has to be asked before.
@interface MGGit (Remove)
/// Commits that would be found nowhere any more without this branch.
- (NSArray<MGGitCommit *> *)onlyIn:(MGGitBranch *)branch error:(NSError **)error;
/// Only on this Mac, with a way back.
- (BOOL)deleteBranch:(MGGitBranch *)branch error:(NSError **)error;
- (BOOL)deleteTag:(MGGitBranch *)tag error:(NSError **)error;
/// Branches whose work is in the main one, and those that are gone from the server. `merged` has the names of those with which nothing is lost.
- (NSArray<MGGitBranch *> *)oldBranches:(NSSet<NSString *> **)merged error:(NSError **)error;
- (BOOL)deleteOnServer:(MGGitBranch *)branch stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
- (MGGitSent)sendTag:(MGGitBranch *)tag stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error;
@end
