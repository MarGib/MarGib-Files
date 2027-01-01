// The window that shows books and PDF files: as pages one under another, or as an open book. There is only one, as for pictures.
#import "MGItem.h"
#import "MGReadDoc.h"
#import "MGTheme.h"

@class MGPanel;

@interface MGRead : NSWindowController <NSWindowDelegate, NSSearchFieldDelegate, NSTextFieldDelegate, MGThemed>
+ (BOOL)shows:(MGItem *)item;
@property (class, readonly) MGRead *current;
/// Opens a file, with the others of its place in the list. `failed` comes when something else should show it: a PDF file with a password, or none.
+ (void)open:(MGItem *)item among:(NSArray<MGItem *> *)items from:(MGPanel *)panel failed:(MGBlock)failed;
/// A key pressed while a file is still opening waits for it here, and the program does nothing else with it.
+ (BOOL)holds:(NSEvent *)event;
@property (readonly) NSString *path;
@property (readonly) MGReadDoc *doc;
/// MGSheets, MGSpread or the page of a locked book.
@property (readonly) NSView *pages;
/// That of the page, so that nothing bright is around a dark book. A PDF file has the theme of the program.
@property (nonatomic, readonly) MGTheme *theme;
- (BOOL)key:(NSEvent *)event;
@end
