// Work that brings two histories together or takes something away: the questions before it, and what is said after.
#import "MGGitJoin.h"
#import "MGGitWork.h"

/// What was done, nil for nothing, and whether it can be taken back.
typedef void (^MGGitSaid)(NSString *text, BOOL undo);

@interface MGGitWork (Joining)
/// Joins a branch with the present one.
+ (void)merge:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
/// Writes the commits of the present branch anew on top of another one.
+ (void)moveOnto:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
/// The server and this Mac both have something new.
+ (void)bothSidesOf:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
/// The oldest first.
+ (void)takeOver:(NSArray<MGGitCommit *> *)commits of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
+ (void)revert:(MGGitCommit *)commit of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
+ (BOOL)canOrder:(NSArray<MGGitCommit *> *)unsent;
+ (void)order:(NSArray<MGGitEntry *> *)entries of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;

/// Goes on where something stopped. `shelf`: it was about changes that were put aside.
+ (void)finish:(MGGitRepo *)repo shelf:(BOOL)shelf in:(NSWindow *)window then:(MGGitSaid)then;
/// `hasWork`: something was solved already, which would be lost, so there is a question first.
+ (void)abort:(MGGitStanding *)standing hasWork:(BOOL)hasWork of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
/// "The branch a is being merged into b."
+ (NSString *)wordsOf:(MGGitStanding *)standing;

/// A branch of this Mac, or a tag.
+ (void)remove:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
+ (void)cleanUp:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
/// Only the question.
+ (void)askToRemove:(NSString *)branch from:(NSString *)server in:(NSWindow *)window then:(MGBlock)then;
@end

@interface MGGitWork (Order)
/// The window in which commits that were not sent yet are put in order.
+ (void)orderOf:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then;
@end
