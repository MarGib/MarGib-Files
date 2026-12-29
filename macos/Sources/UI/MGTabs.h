// The tabs of a panel: a click shows one, the cross or the middle button closes it, the right button has a menu.
#import "MGUI.h"

@interface MGTabs : NSView
@property (nonatomic, copy) NSArray<NSString *> *titles, *paths;
@property (nonatomic) NSInteger selected;
@property (copy) void (^chosen)(NSInteger tab);
@property (copy) void (^closed)(NSInteger tab);
/// What would happen to files let go over a tab; with `done` they are.
@property (copy) NSDragOperation (^dropped)(NSInteger tab, id<NSDraggingInfo> info, BOOL done);
@property (copy) NSMenu *(^menuFor)(NSInteger tab);
- (NSRect)rectOfTab:(NSInteger)tab;
- (NSRect)crossOfTab:(NSInteger)tab;
@end
