// The window of a repository: what has changed and can be committed, and the history with its branches.
#import "MGGitRepo.h"
#import "MGHistory.h"
#import "MGUI.h"

typedef NS_ENUM(NSInteger, MGGitSheet) { MGGitPageChanges, MGGitPageHistory };
@class MGGitSide, MGGitChanges, MGGitHistory;

@class MGGitVersion;
@interface MGGitWindow : NSWindowController
/// One window for each repository. `path` is chosen in the changes, or the history is only about it.
+ (instancetype)open:(MGGitRepo *)repo page:(MGGitSheet)page path:(NSString *)path;
+ (instancetype)windowOf:(MGGitRepo *)repo;
/// After a change of language, theme or text size.
+ (void)refresh;
/// What was done with files, for Undo in the main window.
@property (class, copy) void (^record)(MGAction *action);
/// Shows the files of a version in a panel.
@property (class, copy) void (^visit)(MGGitRepo *repo, MGGitVersion *version);
/// The window that searches in the files of a version.
@property (class, copy) void (^search)(NSString *folder, NSString *text, NSWindow *parent);
@property (readonly) MGGitRepo *repo;
@property (nonatomic) MGGitSheet page;
@property (readonly) MGGitSide *side;
@property (readonly) MGGitChanges *changes;
@property (readonly) MGGitHistory *history;
/// The column on the left does not fit and stands behind the sign of the branch.
@property (readonly) BOOL isNarrow;
/// Goes to the search of branches, wherever it is now.
- (void)findBranch;
@end
