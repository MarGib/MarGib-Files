// Copying and moving: the window "Copy To…", and the one that asks about files that are there already.
#import "MGCopyOrder.h"
#import "MGMain.h"

/// Not an answer yet.
static const MGConflict MGConflictAsk = (MGConflict)-1;

@interface MGMain (CopyTo)
- (void)copyTo:(id)sender;
- (void)moveTo:(id)sender;
- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move;
/// Asks what to do with files that are there already. The questions are asked on `window`; `done` hears nil when the user gave up.
- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move on:(NSWindow *)window done:(void (^)(MGJob *job))done;
/// `answer` is for all of them, unless it is MGConflictAsk.
- (void)carry:(MGCopyOrder *)order answer:(MGConflict)answer on:(NSWindow *)window done:(void (^)(MGJob *job))done;
- (void)showBoth:(NSArray<MGItem *> *)pair;
/// One answer for all of them.
- (void)askAbout:(NSArray<NSArray<MGItem *> *> *)pairs in:(NSString *)folder then:(void (^)(MGConflict))start;
@end
