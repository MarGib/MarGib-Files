// "Go To…": one field and a list. A few letters find a bookmark, a folder of the last weeks, a disk, a server or a command.
#import "MGCompleter.h"
#import "MGGoTo.h"

typedef NS_ENUM(NSInteger, MGGoing) { MGGoingAnywhere, MGGoingBookmarks, MGGoingRecent };

@interface MGGoToWindow : NSPanel
/// `ways` are all of them, commands too; `here` is the folder that needs no way. `chosen` hears what to open, or a typed path.
+ (instancetype)over:(NSWindow *)window ways:(NSArray<MGWayTo *> *)ways here:(NSString *)here mode:(MGGoing)mode chosen:(void (^)(MGWayTo *way, NSString *path, BOOL other))chosen;
@property (class, readonly) MGGoToWindow *current;
@property (nonatomic) MGGoing mode;
@property (readonly) NSTextField *field;
@property (readonly) NSTableView *table;
@property (readonly) NSArray<MGWayTo *> *shown;
/// What stands at the right of a row.
+ (NSString *)kindOf:(MGWayTo *)way;
- (void)leave;
@end
