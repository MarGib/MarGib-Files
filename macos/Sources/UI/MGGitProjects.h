// "My Projects" in the sidebar: repositories that the user works in, with what waits in each of them.
#import "MGMain.h"
#import "MGProjects.h"

@interface MGGitProjects : NSObject
- (instancetype)initWithApp:(MGMain *)app;
/// The one that shows them now; there is another one after a change of the theme.
@property (nonatomic, weak) MGSidebar *sidebar;
@end
