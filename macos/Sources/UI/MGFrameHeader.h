// The top of a window that has its own keys: what it is about on the left, the buttons on the right.
#import "MGGitViews.h"
#import "MGVisuals.h"

enum { MGFrameHeaderHeight = 52 };

/// The path gives way first, then the words of the buttons.
@interface MGFrameHeader : NSView
@property NSImageView *sign;
@property NSTextField *name;
@property NSView<MGFits> *pill;
@property NSArray<MGGitButton *> *buttons;
@end
