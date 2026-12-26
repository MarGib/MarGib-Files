// The transfer queue under the panels.
#import <Cocoa/Cocoa.h>
#import "NCTransfer.h"

@interface NCQueue : NSStackView
- (void)add:(NCJob *)job;
@property (readonly) BOOL busy;
- (void)cancelAll;
@end
