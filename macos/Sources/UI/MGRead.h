// The window that shows books and PDF files: as pages one under another, or as an open book. There is only one, as for pictures.
#import "MGItem.h"
#import "MGReadDoc.h"

@class MGPanel;

@interface MGRead : NSWindowController <NSWindowDelegate, NSSearchFieldDelegate, NSTextFieldDelegate>
+ (BOOL)shows:(MGItem *)item;
@property (class, readonly) MGRead *current;
/// Opens a file, with the others of its place in the list. `failed` comes when something else should show it: a PDF file with a password, or none.
+ (void)open:(MGItem *)item among:(NSArray<MGItem *> *)items from:(MGPanel *)panel failed:(MGBlock)failed;
@property (readonly) NSString *path;
@property (readonly) MGReadDoc *doc;
/// MGSheets, MGSpread or the page of a locked book.
@property (readonly) NSView *pages;
- (BOOL)key:(NSEvent *)event;
@end
