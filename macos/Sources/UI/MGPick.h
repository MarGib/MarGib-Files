// Choosing files by what they are called, how large and how old they are, and handing them to a program of the user's choice.
#import "MGMain.h"
#import "MGPattern.h"

/// A field for a pattern with the last ten that were used. `changed` runs with every letter and every choice.
NSComboBox *MGPatternBox(NSString *value, CGFloat width, MGBlock changed);
/// Puts it first among the last ten.
void MGKeepPattern(NSString *pattern);

/// Hands files to programs. Tests put something else into its blocks.
@interface MGOutside : NSObject
/// The programs for all these files, the usual one first. `usual` tells whether that one opens them by itself. In the background.
+ (NSArray<NSURL *> *)programsFor:(NSArray<MGItem *> *)items usual:(BOOL *)usual;
@property (class, copy) void (^open)(NSArray<NSURL *> *files, NSURL *program);
/// A command for a new window of Terminal.
@property (class, copy) void (^terminal)(NSString *command);
/// The window with everything the Finder knows about files.
@property (class, copy) BOOL (^info)(NSArray<NSURL *> *files);
@end

@interface MGMain (Pick)
- (void)selectPattern:(id)sender;
- (void)deselectPattern:(id)sender;
- (void)selectType:(id)sender;
- (void)deselectType:(id)sender;
- (void)restoreSelection:(id)sender;
/// Fills itself when it opens.
- (NSMenu *)openWithMenu;
- (void)openFiles:(NSArray<NSURL *> *)files with:(NSURL *)program;
- (void)open:(NSArray<MGItem *> *)items with:(NSURL *)program;
- (void)finderInfo:(id)sender;
@end
