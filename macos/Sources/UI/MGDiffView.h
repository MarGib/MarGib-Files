// Two versions of a text: one below the other, or side by side. Only what is seen is drawn.
#import "MGDiff.h"
#import "MGUI.h"

/// Lines that are the same are folded, except three around a change. The numbers of the lines stay when long lines are moved.
@interface MGDiffView : NSScrollView
/// `name` tells the language of the text.
- (void)show:(MGDiff *)diff file:(NSString *)name;
/// Something else than lines.
- (void)say:(NSString *)text symbol:(NSString *)symbol;
@property (nonatomic) BOOL sideBySide;
@property (readonly) MGDiff *diff;
@property (readonly) NSUInteger added, removed;
@property (readonly) NSString *selectedText;

/// Places where something is different. `place` is the present one, -1 for none.
@property (readonly) NSUInteger places;
@property (readonly) NSInteger place;
/// NO when there is no further one.
- (BOOL)step:(NSInteger)by;
- (void)goToPlace:(NSUInteger)place;
/// Marks a text everywhere and goes to the first one that can be seen. Returns how many there are.
- (NSUInteger)find:(NSString *)text;
@property (readonly) NSInteger hit;
- (void)stepHit:(NSInteger)by;
/// Boxes before parts of the text: the line of `diff` where each of them stands, and which are ticked. nil takes them away.
/// Return goes to the next one, Space ticks it.
- (void)setBoxes:(NSArray<NSNumber *> *)lines ticked:(NSIndexSet *)ticked;
@property (copy) void (^boxPressed)(NSUInteger box);
/// The present place or the visible part is another one.
@property (copy) MGBlock moved;
@end

/// Where the changes are in the whole text. Stands beside the lines; a click goes there.
@interface MGDiffStrip : NSView
@property (weak) MGDiffView *view;
@end
