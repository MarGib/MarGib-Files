// Every file of a phone in one table, for choosing single photos. Files that belong together are one line.
#import "MGPlan.h"
#import "MGUI.h"

@interface MGPhotoTable : NSStackView
/// `dates` is the list of periods, which the window has already; its choice comes with `show:`.
- (instancetype)initWithDates:(NSView *)dates;
/// Numbers of the chosen photos. What a filter hides stays chosen.
@property (nonatomic) NSMutableIndexSet *chosen;
@property (copy) MGBlock changed;
/// The space bar.
@property (copy) void (^looked)(MGPhoto *photo);
@property (readonly) NSTableView *table;
- (void)show:(MGAlbum *)album target:(MGTarget *)target from:(time_t)from to:(time_t)to;
@end
