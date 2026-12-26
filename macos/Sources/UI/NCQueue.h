// The transfer queue under the panels.
#import <Cocoa/Cocoa.h>
#import "NCTransfer.h"

@interface NCQueue : NSStackView
/// A job that is over at once gets no line; `finishedQuickly` is told instead.
- (void)add:(NCJob *)job;
@property (copy) void (^finishedQuickly)(NCJob *job);
@property (readonly) BOOL busy;
- (void)cancelAll;
@end
