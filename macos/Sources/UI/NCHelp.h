// The manual inside the application. The texts are in Help/<language>.txt; names of commands and their shortcuts come from
// the menus, so the manual always says what the application says.
#import "NCMain.h"

/// One page of the manual.
@interface NCTopic : NSObject
@property (readonly) NSString *ident, *symbol, *title, *group;
@property (readonly) NSArray<NSString *> *lines;
/// The page as it is shown.
@property (readonly) NSAttributedString *page;
/// Names of pictures and commands that the page uses but the application does not have.
@property (readonly) NSArray<NSString *> *unknown;
@end

@interface NCHelp : NSWindowController
/// The pages in the current language, in English when there is no manual in it.
@property (class, readonly) NSArray<NCTopic *> *topics;
/// Opens the window; nil shows the page that was open last.
+ (void)open:(NSString *)ident;
/// After a change of language, theme or text size.
+ (void)refresh;
@property (readonly) NSTextView *text;
@property (readonly) NSSearchField *search;
@property (readonly) NSArray<NCTopic *> *found;
@property (nonatomic) NCTopic *shown;
@end
