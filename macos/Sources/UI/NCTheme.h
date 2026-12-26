// Colours and fonts of the window. "System", "Light" and "Dark" use the colours of macOS itself.
#import <Cocoa/Cocoa.h>
#import "NCItem.h"

@interface NCTheme : NSObject
@property (class, readonly) NSArray<NSString *> *names;
@property (class, readonly) NCTheme *current;
/// Saves the choice and applies the appearance to the whole application.
+ (void)use:(NSString *)name;

@property (readonly) NSString *name;
@property (readonly) NSColor *background, *stripe, *chrome, *text, *dim, *accent, *border;
- (NSColor *)colorForKind:(NCKind)kind;
+ (NSColor *)colorForTag:(NCTag)tag;

/// Interface font in the size chosen in Settings; `digits` keeps columns of numbers aligned.
+ (NSFont *)font;
+ (NSFont *)digits;
+ (CGFloat)rowHeight;
@end
