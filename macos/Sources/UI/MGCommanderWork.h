// Moving from Total Commander: its servers come over, and three keys can do what they do there.
#import "MGMain.h"

/// Space marks, ⌃D shows the bookmarks and ⌃L measures the folders. Everything else is the same with and without it.
BOOL MGCommanderKeys(void);
void MGUseCommanderKeys(BOOL on);
/// The key that shows the file under the cursor.
NSString *MGLookKey(void);

@interface MGMain (Commander)
- (void)fromCommander:(id)sender;
/// The window with the settings of this file already read.
- (void)bringFrom:(NSString *)path;
@end
