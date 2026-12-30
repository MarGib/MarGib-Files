// Below the picture or the film: where it is in the list, its name, what is known about it, and what can be done with it.
#import <Cocoa/Cocoa.h>
#import "MGGitViews.h"

/// The name while it is written, with its ending beside it.
@interface MGLookNaming : NSView <NSTextFieldDelegate>
@property (readonly) NSTextField *field;
@property (readonly) NSButton *along;        // the companions get the new name, too
@property (readonly) MGGitButton *save, *saveNext, *cancel;
/// `by` is where to go after saving; 0 stays.
@property (copy) void (^saved)(NSInteger by);
@property (copy) MGBlock cancelled, changed;
- (void)name:(NSString *)name companions:(NSArray<NSString *> *)companions hasNext:(BOOL)next;
/// The whole name with its ending; an ending that was typed as well is not doubled.
@property (readonly) NSString *value;
/// Why the name cannot be, and one that can. nil takes both away.
- (void)say:(NSString *)problem instead:(NSString *)name;
@property (readonly) NSString *problem;
- (void)suggest:(NSArray<NSString *> *)names;
@property (readonly) CGFloat height;
@end

@interface MGLookBar : NSView
@property (readonly) MGButton *back, *next, *pencil, *trash, *other, *share, *list, *more;
@property (readonly) MGGitButton *open;
@property (readonly) NSTextField *counter, *name, *line;
/// What the line says. The last ones are left out where there is no room for them.
@property (nonatomic, copy) NSArray<NSString *> *facts;
/// The buttons for going on stand beside the counter. Otherwise they are with those for playing.
@property (nonatomic) BOOL steps;
@property (nonatomic) BOOL canName;
@property (nonatomic) MGLookNaming *naming;
@property (copy) MGBlock wantsName;
/// Buttons for which there is no room; their commands are in the menu.
- (BOOL)leavesOut:(NSButton *)button;
/// Takes the place of the line for a moment.
- (void)say:(NSString *)text button:(NSString *)title run:(MGBlock)run;
- (void)hush;
@property (readonly) BOOL isSaying;
@property (readonly) NSString *said;
@property (readonly) CGFloat height;
@end
