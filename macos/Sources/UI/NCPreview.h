// The preview pane next to the panels, and the summary of a folder.
#import <Cocoa/Cocoa.h>
#import "NCItem.h"

@interface NCPreview : NSView
/// Shows the item, or nothing for nil. Cheap to call on every selection change.
- (void)show:(NCItem *)item;
@end

/// Totals and the largest files of a folder tree, as text. Slow for big trees; call off the main thread.
NSString *NCFolderSummary(NSString *folder);
