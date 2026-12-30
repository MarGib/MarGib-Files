// Tab in a field for a path: it writes the name of a folder to its end, or shows the folders that begin like it.
#import "MGUI.h"

@interface MGCompleter : NSObject
- (instancetype)initWithField:(NSTextField *)field;
/// The folder from which a path without a beginning counts. Without it only whole paths are completed.
@property (copy) NSString *(^base)(void);
/// The folders that fit, for whoever has a list already; otherwise they come in a list of their own below the field.
@property (copy) void (^listed)(NSArray<NSString *> *names, NSInteger chosen);
/// Tab goes on to the next field as long as nothing was typed.
@property BOOL waits;
/// The text was completed.
@property (copy) MGBlock changed;
/// "/", "~" or the address of a server.
+ (BOOL)isPath:(NSString *)text;
/// Where a text leads, also into a server or an archive; nil when that cannot be said.
+ (NSString *)pathOf:(NSString *)text from:(NSString *)base;
/// The user has typed.
- (void)typed;
/// What the field is asked to do: YES when it was meant for the folders.
- (BOOL)command:(SEL)command;
/// Takes a row of the list.
- (void)choose:(NSInteger)row;
- (void)close;
@property (readonly) NSArray<NSString *> *names;   // of the list that is shown
@property (readonly) NSWindow *list;
@end
