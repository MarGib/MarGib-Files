// A panel folded into a strip 36 points wide, on its own place. At most one is, and never the one with the keyboard.
#import "MGMain.h"

enum { MGFoldedWidth = 36 };

/// What is left of the panel to see: the way it opens, where it is, how many tabs it has. All of it is one button, and files can be dropped on it.
@interface MGFoldStrip : NSView
@property (weak) MGPanel *panel;
/// Which way the arrow points.
@property BOOL opensLeft;
@property (copy) MGBlock pressed;
/// `done` drops, otherwise it is only asked.
@property (copy) NSDragOperation (^dropped)(id<NSDraggingInfo> info, BOOL done);
- (void)flash;
@end

/// The lines between the panels. macOS moves them by itself, but knows nothing of folding.
@interface MGPanelSplit : NSSplitView
@property (copy) void (^dragged)(NSInteger divider, CGFloat x, BOOL *stop);
/// The mouse has taken a line.
@property (copy) MGBlock grabbed;
@property (copy) void (^doubled)(NSInteger divider);
@end

@interface MGMain (Fold)
@property (readonly) MGPanel *foldedPanel;
/// `dragged` when it came from the line, which happens by accident: the message has an Undo.
- (void)fold:(MGPanel *)panel dragged:(BOOL)dragged;
- (void)unfold;
/// As it was when the program ended or the window was built again.
- (void)foldAsBefore;
/// The preview was opened or closed.
- (void)shareFolded;
- (void)toggleFold:(id)sender;
- (void)connectSplit;
/// Copy and Move in the row of keys tell the folder that nobody sees.
- (void)nameFoldedTarget;
@end
