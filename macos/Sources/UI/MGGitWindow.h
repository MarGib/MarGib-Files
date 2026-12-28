// The window of a repository: what has changed and can be committed, what was committed before, and the branches.
#import "MGGitRepo.h"
#import "MGHistory.h"
#import "MGUI.h"

typedef NS_ENUM(NSInteger, MGGitSheet) { MGGitPageChanges, MGGitPageHistory, MGGitPageBranches };

@interface MGGitWindow : NSWindowController
/// One window for each repository. `path` is chosen in the changes, or the history is only about it.
+ (instancetype)open:(MGGitRepo *)repo page:(MGGitSheet)page path:(NSString *)path;
+ (instancetype)windowOf:(MGGitRepo *)repo;
/// After a change of language, theme or text size.
+ (void)refresh;
/// What was done with files, for Undo in the main window.
@property (class, copy) void (^record)(MGAction *action);
@property (readonly) MGGitRepo *repo;
@property (nonatomic) MGGitSheet page;
@end
