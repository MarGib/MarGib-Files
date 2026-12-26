// The built-in text editor (F4).
#import <Cocoa/Cocoa.h>

@interface NCEditor : NSWindowController <NSWindowDelegate, NSTextViewDelegate>
/// Opens a window, or brings forward the one that already edits this file.
+ (void)open:(NSString *)path error:(NSError **)error;
/// NO when an editor with unsaved text wants to stay open.
+ (BOOL)allSaved;
@end
