// The row above the panels that waits until the user takes the new version.
#import <Cocoa/Cocoa.h>

@interface MGUpdateBar : NSView
/// Shows what MGUpdate is doing; hidden when there is nothing new.
- (void)update;
@end
