// The transfer queue under the panels.
#import <Cocoa/Cocoa.h>
#import "MGTransfer.h"

@interface MGQueue : NSStackView
/// A job that is over at once gets no line; `finishedQuickly` is told instead.
- (void)add:(MGJob *)job;
/// Jobs that have not ended.
@property (readonly) NSUInteger running;
/// A file, or a folder around it, is copied or moved now.
- (BOOL)touches:(NSString *)path;
@property (copy) void (^finishedQuickly)(MGJob *job);
@property (readonly) BOOL busy;
- (void)cancelAll;
@end
