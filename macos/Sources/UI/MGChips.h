// Words next to each other, as many in a line as there is room for. Each of them goes away with a click.
#import "MGUI.h"

@interface MGChips : NSView
@property (nonatomic, copy) NSArray<NSString *> *words;
@property (copy) void (^removed)(NSString *word);
/// Set it before the words when they are shown in another way.
@property (copy) NSString *(^titleOf)(NSString *word);
- (void)place;
@end
