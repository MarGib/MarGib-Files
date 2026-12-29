// The line for commands at the bottom of the window of Git: a field with suggestions, the output above it, and a question
// before something gets lost. No shell takes part.
#import "MGGitPanes.h"

@interface MGGitLine : NSObject
- (instancetype)initWithHost:(id<MGGitHost>)host;
/// The views again, in the colours and words of now. The output of the last command stays.
- (void)build;
/// The bar with the field, the output above it, and the suggestions, which lie over everything else.
@property (readonly) NSView *bar, *pane, *suggestions;
@property (readonly) NSTextField *field;
@property (readonly) NSTextView *output;
@property (readonly) MGGitList *list;
/// The words that stand in place of an output, or above it.
@property (readonly) NSTextField *note, *result;
@property (readonly) BOOL hasFocus, isRunning;
/// Where commands work: the folder of the panel, as in a terminal there. Outside of the repository it is the folder of that.
@property (nonatomic, copy) NSString *folder;
/// Branches, files or the trust may be other ones.
@property (copy) void (^openCommit)(NSString *identifier);
- (void)update;
- (void)focus;
/// A key while the field has the focus. NO when it means nothing here.
- (BOOL)pressed:(unichar)key;
/// The window has another size.
- (void)place;
@end
