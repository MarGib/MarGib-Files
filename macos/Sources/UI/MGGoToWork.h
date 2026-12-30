// What "Go To…" offers and what happens then, the folders where the user has been, and the names of bookmarks.
#import "MGGoToWindow.h"
#import "MGMain.h"

@interface MGMain (GoTo)
- (void)goTo:(id)sender;
- (void)bookmarks:(id)sender;
- (void)recentFolders:(id)sender;
/// Everything there is to go to now. Asks no disk.
- (NSArray<MGWayTo *> *)waysToGo;
/// Opens a folder that may be gone by now, or be on a disk or a server that is not connected.
- (void)visit:(NSString *)path in:(MGPanel *)panel;
/// The panel is in another folder. It counts when the user stays, or does something there.
- (void)arrived:(MGPanel *)panel;
- (void)stayed:(MGPanel *)panel;
- (void)renameBookmark:(NSString *)path;
@end
