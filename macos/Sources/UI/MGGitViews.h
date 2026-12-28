// Lists and texts of the window of Git. They draw themselves, so long ones are as fast as short ones.
#import "MGGitRepo.h"
#import "MGSyntax.h"
#import "MGUI.h"

/// The ground of a part of the window, like that of a panel.
/// A button that can stand out as the next step. It draws that itself: macOS leaves out the colour in a window that is not in front.
@interface MGGitButton : MGButton
@property (nonatomic) BOOL stressed;
@end

@interface MGGitBox : NSView
+ (instancetype)with:(NSView *)content;
@end

/// Where a row is drawn, and how. `letters` is the colour of all texts on the highlight, nil elsewhere.
typedef struct { NSRect frame; BOOL selected; __unsafe_unretained NSColor *letters; } MGGitRow;

@interface MGGitList : NSScrollView <NSTableViewDataSource, NSTableViewDelegate>
@property (readonly) NSTableView *table;
@property (nonatomic) NSUInteger count;   // also draws again
@property (nonatomic) CGFloat rowHeight;
@property (copy) void (^draw)(NSUInteger row, MGGitRow how);
@property (copy) NSString *(^spoken)(NSUInteger row);
@property (copy) NSString *(^tip)(NSUInteger row);
/// The selection has changed.
@property (copy) MGBlock chosen;
/// Return and a double click.
@property (copy) MGBlock opened;
/// The box at the beginning of a row, or Space for all selected ones. nil when there are no boxes.
@property (copy) void (^ticked)(NSIndexSet *rows);
/// The end comes into view.
@property (copy) MGBlock reachedEnd;
@property (nonatomic) NSInteger selected;   // -1 for none
- (void)say:(NSString *)text symbol:(NSString *)symbol;   // while the list is empty
@end

/// Draws text in one line in the middle of the height and returns how wide it is.
CGFloat MGGitText(NSString *text, NSRect frame, NSFont *font, NSColor *color);
void MGGitTick(NSRect frame, NSControlStateValue state, NSColor *letters);

/// The changes of a file with the numbers of the lines before and after. Lines can be selected and copied.
@interface MGGitDiffView : NSScrollView
- (void)show:(MGGitDiff *)diff file:(NSString *)name;
/// Something else than lines.
- (void)say:(NSString *)text symbol:(NSString *)symbol;
@property (readonly) MGGitDiff *diff;
@property (readonly) NSUInteger added, removed;
@property (readonly) NSString *selectedText;
@end
