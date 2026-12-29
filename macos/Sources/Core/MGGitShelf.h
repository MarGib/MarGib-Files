// Changes that are put aside for later, which Git calls a stash.
#import "MGGitParts.h"

/// One entry. Its number changes when another program adds one, so it is always asked for by its identifier.
@interface MGGitShelved : NSObject
@property (readonly) MGGitCommit *commit;
@property (readonly) NSString *message;    // what the user wrote, or ""
@property (readonly) NSString *branch;     // where it was made; "" without one
@end

typedef NS_ENUM(NSInteger, MGGitUnshelved) {
    MGGitUnshelvedNot,        // there was an error, and nothing has changed
    MGGitUnshelvedWhole,
    MGGitUnshelvedConflict,   // some files have both versions in them now, and the entry stays
};

@interface MGGit (Shelf)
/// The newest first.
- (NSArray<MGGitShelved *> *)shelved:(NSError **)error;
/// Whether something is prepared in other files than these. Git would put it aside together with them.
- (BOOL)isMorePrepared:(NSArray<MGGitChange *> *)chosen;
/// Puts these changes aside; nil means all of them. `none` when there was nothing to put aside.
- (BOOL)shelve:(NSArray<MGGitChange *> *)chosen message:(NSString *)message none:(BOOL *)none error:(NSError **)error;
/// Goes to a branch without the changes, which wait aside. When that fails too, they come back.
- (BOOL)shelveAndSwitchTo:(MGGitBranch *)branch error:(NSError **)error;
/// Files of an entry, also those that Git did not know.
- (NSArray<MGGitChange *> *)filesOfShelved:(MGGitShelved *)entry error:(NSError **)error;
- (MGGitDiff *)diff:(MGGitChange *)file inShelved:(MGGitShelved *)entry error:(NSError **)error;
/// Brings the changes back. The entry goes away, unless it is to be kept or something did not fit.
/// The same without a way back to the entry, for what the program itself has put aside.
- (MGGitUnshelved)unshelveUnseen:(MGGitShelved *)entry;
- (MGGitUnshelved)unshelve:(MGGitShelved *)entry keep:(BOOL)keep error:(NSError **)error;
/// Throws an entry away, with a way back.
- (BOOL)dropShelved:(MGGitShelved *)entry error:(NSError **)error;
/// The files with a conflict; nil for an error.
- (NSArray<NSString *> *)conflicts:(NSError **)error;
@end

@interface MGGitCommit ()
/// Another commit with the same words, for the parts of an entry.
- (MGGitCommit *)called:(NSString *)identifier parents:(NSArray<NSString *> *)parents;
@end
/// The file that says whose changes are in the conflict.
extern NSString *const MGGitComingBack;
