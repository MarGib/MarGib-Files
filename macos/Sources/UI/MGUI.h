// Small building blocks shared by the main window and all dialogs.
#import <Cocoa/Cocoa.h>
#import "MGTheme.h"

typedef void (^MGBlock)(void);

/// A button that runs a block.
@interface MGButton : NSButton
+ (instancetype)title:(NSString *)title run:(MGBlock)block;
+ (instancetype)symbol:(NSString *)symbol tip:(NSString *)tip run:(MGBlock)block;
@property (copy) MGBlock block;
@end

/// Calls a block whenever the text of a field changes, or a control with the action `toggled:`.
@interface MGFieldWatcher : NSObject <NSSearchFieldDelegate>
@property (copy) MGBlock changed;
- (void)toggled:(id)sender;
@end

/// Flat until the pointer is over it.
@interface MGHoverButton : MGButton
/// Draws the light behind it; call it first in drawRect:.
- (void)drawHover;
/// Where that light is; the whole button unless a subclass is larger than it looks.
@property (readonly) NSRect hoverRect;
@property (readonly) BOOL pointedAt;
@end

/// A symbol in the vivid colour of the theme, with a soft light around it on dark themes.
@interface MGNeonButton : MGHoverButton
@end

/// YES when F1 to F12 change brightness and sound on their own, so that F8 means fn and F8. That is how every Mac comes.
BOOL MGNeedsFn(void);

/// A key and what it does.
@interface MGKeyButton : MGHoverButton
/// How much of the title is the key.
@property NSUInteger keyLength;
@end

/// One line that gives way when space is short: it is cut in the middle and shows the whole text as a tooltip.
NSTextField *MGLabel(NSString *text, NSColor *color);
/// Explanatory text that wraps instead of being cut.
NSTextField *MGNote(NSString *text);
/// The least width at which the title of a table column is complete.
CGFloat MGTitleWidth(NSTableColumn *column);
NSTextField *MGField(NSString *value, NSString *placeholder, CGFloat width);
NSTextField *MGSecretField(void);
NSSearchField *MGSearchField(NSString *placeholder);
/// The colours of the theme for a field of these three. On the ground of the window it takes that of the lists.
void MGColorField(NSTextField *field, NSString *placeholder, BOOL onChrome);
NSButton *MGCheckbox(NSString *title, BOOL on);
NSStackView *MGRow(NSArray<NSView *> *views);
NSStackView *MGColumn(NSArray<NSView *> *views);
/// An invisible view that takes the free space of a row.
NSView *MGSpacer(void);
/// The control below its name, as wide as there is room.
NSStackView *MGNamed(NSString *name, NSView *control);
/// Label on the left, control on the right, labels aligned.
NSGridView *MGForm(NSArray<NSArray<NSView *> *> *rows);
/// Buttons in one row. All of equal width while every title fits, then sized by their titles, then in a smaller font, then without the last ones.
@interface MGButtonBar : NSView
/// Puts words after the titles of some buttons, nil for none.
- (void)add:(NSString *)words to:(NSArray<NSNumber *> *)indexes;
/// Another word behind the key.
- (void)name:(NSString *)name at:(NSUInteger)index;
/// A grey button with the reason as its tooltip; nil makes it work again.
- (void)refuse:(NSString *)why at:(NSUInteger)index;
- (instancetype)initWithButtons:(NSArray<NSButton *> *)buttons;
@end

/// Read-only or editable text in a scroll view; `documentView` is the NSTextView.
NSScrollView *MGTextArea(NSString *text, BOOL editable);
NSImage *MGSymbol(NSString *name, NSString *description);
/// Pictures of menu commands stay visible also on macOS 27, which hides them by default.
void MGMenuImage(NSMenuItem *item, NSImage *image);

/// Settings that belong together: a heading and a panel with one line per setting, the name on the left, the control on the right. The heading can be nil.
NSView *MGCard(NSString *title, NSArray<NSArray *> *rows);
/// Somebody is choosing a Chinese, Japanese or Korean sign: Return, Esc and the arrows belong to that.
BOOL MGIsComposing(NSWindow *window);
NSSwitch *MGToggle(NSString *name, BOOL on);

/// Opens `content` as a sheet of `parent`, with a symbol before the title. “Cancel” closes on Escape, without one the last button; the first one is the default.
NSWindow *MGSheet(NSWindow *parent, NSString *symbol, NSString *title, NSView *content, NSSize size, NSArray<NSButton *> *buttons);
void MGEndSheet(NSWindow *sheet);

void MGAlert(NSWindow *parent, NSString *title, NSString *text);
void MGShowError(NSWindow *parent, NSError *error);
/// `answer` receives the index of the pressed button. The last button is the one Escape presses. Return presses the first one, unless it destroys something.
NSWindow *MGAsk(NSWindow *parent, NSString *title, NSString *text, NSArray<NSString *> *buttons, BOOL destructive, void (^answer)(NSInteger index));
/// Letters that warn, and can be read.
void MGWarnOn(NSButton *button);
/// The same, and `answer` hears nil when the user gives up. The window can be closed when nobody waits for the answer any more.
NSWindow *MGAskText(NSWindow *parent, NSString *title, NSString *text, NSString *action, BOOL secret, void (^answer)(NSString *value));
NSWindow *MGAskValue(NSWindow *parent, NSString *title, NSString *text, NSString *value, NSString *action, void (^answer)(NSString *value));
/// Asks for one line of text; `action` is the title of the button that goes on. Selects the name without its extension. Not called when cancelled.
void MGPrompt(NSWindow *parent, NSString *title, NSString *text, NSString *value, NSString *action, BOOL secret, void (^answer)(NSString *value));
void MGShowText(NSWindow *parent, NSString *title, NSString *text);
void MGCopyText(NSString *text);

/// Runs `work` in the background and `done` on the main thread.
void MGBackground(MGBlock work, MGBlock done);

/// A plain table of texts for dialogs.
@interface MGGrid : NSScrollView <NSTableViewDataSource, NSTableViewDelegate>
- (instancetype)initWithColumns:(NSArray<NSString *> *)titles widths:(NSArray<NSNumber *> *)widths checkable:(BOOL)checkable;
@property (readonly) NSTableView *table;
@property (nonatomic, copy) NSArray<NSArray<NSString *> *> *rows;
@property (readonly) NSMutableIndexSet *checked;
/// Rows that only tell something and have no box.
@property (copy) NSIndexSet *told;
/// The user has checked something, or no longer.
@property (copy) MGBlock checkChanged;
/// Columns with numbers, which end at one line.
@property (nonatomic, copy) NSIndexSet *numbers;
/// A list without titles: the second text of a row stands under the first one.
@property (nonatomic) BOOL twoLines;
/// 140 unless there is little room.
@property (nonatomic) CGFloat leastHeight;
/// As high as its rows, up to ten; the others are scrolled to.
- (void)fitRows;
@property (copy) void (^opened)(NSInteger row);
/// Another row is selected; -1 for none.
@property (copy) void (^selected)(NSInteger row);
/// Any other key first; YES when it was used.
@property (copy) BOOL (^keyed)(NSEvent *event);
/// A click into a cell.
@property (nonatomic, copy) void (^clicked)(NSInteger row, NSInteger column);
/// The space key.
@property (copy) void (^looked)(NSInteger row);
@property (copy) NSColor *(^color)(NSInteger row, NSUInteger column);
/// What a search has found in a text.
@property (copy) NSRange (^marked)(NSInteger row, NSUInteger column);
/// A picture before each row; set it before the rows.
@property (nonatomic, copy) NSImage *(^icon)(NSInteger row);
/// What an empty table says.
- (void)hint:(NSString *)symbol text:(NSString *)text;
@end
