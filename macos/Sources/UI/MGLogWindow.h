// The window of the problem log.
#import "MGMain.h"

@interface MGLogWindow : NSWindowController <NSWindowDelegate>
/// Shows it with what is known now.
+ (void)open;
@end

@interface MGMain (Log)
/// At the start of the program: from now on problems are noted, if the user wants that.
- (void)watchProblems;
- (void)problemLog:(id)sender;
@end

/// Exceptions that AppKit catches go into the log, too.
@interface MGApplication : NSApplication
@end
