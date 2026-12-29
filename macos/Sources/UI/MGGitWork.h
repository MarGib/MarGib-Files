// What the main window and the window of Git do with a repository. Everything runs in the background. Where Git may not run
// before the user agrees, there is a question first, and after an error there are words that say what to do about it.
#import "MGGitRepo.h"
#import "MGHistory.h"
#import "MGTransfer.h"
#import "MGUI.h"

/// The orange red that belongs to Git.
NSColor *MGGitColor(void);

typedef NS_ENUM(NSInteger, MGGitAsk) { MGGitAskServer, MGGitGet, MGGitSend };

@interface MGGitWork : NSObject
/// `then` is told whether it was done.
+ (void)with:(MGGitRepo *)repo in:(NSWindow *)window do:(BOOL (^)(MGGit *git, NSError **error))work then:(void (^)(BOOL done))then;
/// Speaks with the server. `then` gets what to say about it, nil when it did not work or was cancelled.
+ (MGJob *)server:(MGGitAsk)what of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(NSString *result))then;
/// `again` is what failed; it is done once more when the user has removed the cause.
+ (void)explain:(NSError *)error of:(MGGitRepo *)repo in:(NSWindow *)window again:(MGBlock)again;
/// The same for a repository that is not here yet.
+ (void)explain:(NSError *)error clone:(NSString *)address in:(NSWindow *)window again:(MGBlock)again;
+ (void)switchTo:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(BOOL done))then;
/// Here, or where `commit` is; `place` is how that is called.
+ (void)newBranchAt:(NSString *)commit called:(NSString *)place of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(BOOL done))then;
+ (void)newTagAt:(NSString *)commit called:(NSString *)place of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(BOOL done))then;
/// Asks first. `then` gets what was done, as one step that can be undone.
+ (void)restore:(NSArray<MGGitChange *> *)changes of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(MGAction *action))then;
/// Asks who commits, unless Git knows it. `then` is not called when the user gives up.
+ (void)authorOf:(MGGitRepo *)repo in:(NSWindow *)window then:(MGBlock)then;
+ (void)copyLinkTo:(NSString *)path folder:(BOOL)isFolder of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(NSString *result))then;
+ (void)terminalIn:(NSString *)folder;
/// "Send 2"
+ (NSString *)titleOf:(MGGitAsk)what for:(MGGitRepo *)repo;
/// Where that goes to or comes from.
+ (NSString *)tipOf:(MGGitAsk)what for:(MGGitRepo *)repo;
+ (NSString *)symbolOf:(MGGitAsk)what;
+ (BOOL)can:(MGGitAsk)what of:(MGGitRepo *)repo;
+ (MGGitNext)nextFor:(MGGitRepo *)repo;
@end

@interface MGGitWork (SignIn)
+ (void)howToInstallIn:(NSWindow *)window;
/// Offers to sign in to GitHub, and does what failed once more after that.
+ (void)signInFor:(MGGitRepo *)repo in:(NSWindow *)window error:(NSError *)error again:(MGBlock)again;
@end
