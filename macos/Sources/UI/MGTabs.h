// The tabs of a panel: a click shows one, the cross or the middle button closes it, the right button has a menu.
#import "MGUI.h"

@interface MGTabs : NSView
@property (nonatomic, copy) NSArray<NSString *> *titles, *paths;
@property (nonatomic) NSInteger selected;
@property (copy) void (^chosen)(NSInteger tab);
@property (copy) void (^closed)(NSInteger tab);
@property (copy) NSMenu *(^menuFor)(NSInteger tab);
- (NSRect)rectOfTab:(NSInteger)tab;
- (NSRect)crossOfTab:(NSInteger)tab;
@end
