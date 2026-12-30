// Lists and texts of the window of Git. They draw themselves, so long ones are as fast as short ones.
#import "MGGitRepo.h"
#import "MGSyntax.h"
#import "MGUI.h"

/// A button that can stand out as the next step. It draws that itself: macOS leaves out the colour in a window that is not in front.
@interface MGGitButton : MGButton
@property (nonatomic) BOOL stressed;
@end

MGGitButton *MGGitPush(NSString *title, NSString *symbol, MGBlock run);

/// A command of a menu.
NSMenuItem *MGGitItem(NSMenu *menu, NSString *title, NSString *symbol, MGBlock run);   // without `run` it is grey

/// One below the other over the whole width, each with its own distance to the sides.
NSView *MGGitBelow(NSArray<NSView *> *views, NSArray<NSNumber *> *sides, CGFloat top, CGFloat gap, CGFloat bottom);
NSView *MGGitRule(void);

/// A name, what stands behind it, and buttons. When the words are too long, the buttons keep only their pictures, from the left.
@interface MGGitHead : NSView
/// The first two buttons belong together.
@property BOOL areTwins;
/// Another one beside it, whose buttons look the same.
@property (weak) MGGitHead *partner;
- (instancetype)initWithButtons:(NSArray<MGGitButton *> *)buttons;
@property (readonly) NSTextField *name, *more;
@property (readonly) NSArray<MGGitButton *> *buttons;
@end

/// The ground of a part of the window, like that of a panel.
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
/// The box is at the end of the row.
@property BOOL ticksAtEnd;
/// A click with the mouse, also on the row that is selected already, or Space.
@property (copy) void (^pressed)(NSUInteger row);
/// The commands for a row: right click, or Control and Return.
@property (copy) NSMenu *(^menuFor)(NSUInteger row);
/// Rows can have different heights; `rowHeight` is meant when this is not there.
@property (copy) CGFloat (^heightOf)(NSUInteger row);
/// For a list of pages: how much of the height above a row only sets it apart. Such a list has no stripes.
@property (copy) CGFloat (^gapOf)(NSUInteger row);
/// A press somewhere in a row that does not select it when the answer is YES. `at` counts from the corner of the row.
@property (copy) BOOL (^touched)(NSUInteger row, NSPoint at, NSSize size);
/// Rows can be dragged to another place: from there to here, counted without the dragged one.
@property (nonatomic, copy) void (^moved)(NSUInteger from, NSUInteger to);
/// The selected row only gets a tone and a bar, so that all of its colours stay.
@property (nonatomic) BOOL isSoft;
/// The end comes into view.
@property (copy) MGBlock reachedEnd;
@property (nonatomic) NSInteger selected;   // -1 for none
- (void)say:(NSString *)text symbol:(NSString *)symbol;   // while the list is empty
@end

/// Draws text in one line in the middle of the height and returns how wide it is.
CGFloat MGGitText(NSString *text, NSRect frame, NSFont *font, NSColor *color);
/// The same for sentences, which lose their end. In names the middle goes, because both ends say something.
CGFloat MGGitCut(NSString *text, NSRect frame, NSFont *font, NSColor *color, NSLineBreakMode where);
/// The same with marks under what a search has found.
CGFloat MGGitMarked(NSString *text, NSIndexSet *places, NSRect frame, NSFont *font, NSColor *color);
/// A symbol in the middle of `frame`.
void MGGitSymbol(NSString *symbol, NSRect frame, CGFloat points, NSColor *color);
void MGGitSymbolOf(NSImage *image, NSRect frame, NSColor *color);
/// A file: the sign, the name, the folder in small letters, and on the right how many lines are different.
void MGGitFile(MGGitChange *file, MGGitRow how);
NSString *MGGitSpoken(MGGitChange *file);
/// "today 09:31", "26 Dec 21:15", "3 Mar 2024"
NSString *MGGitWhen(time_t time);
/// The first letters of a name, in the colour of the person. Returns how wide they are.
CGFloat MGGitInitials(NSString *name, NSString *mail, NSRect frame, NSColor *letters);
void MGGitTick(NSRect frame, NSControlStateValue state, NSColor *letters);
