// An open book: two pages beside each other, and leaves that turn with the keys or follow the mouse. Metal draws it.
#import "MGReadDoc.h"

typedef NS_ENUM(uint8_t, MGTurning) { MGTurnLeaf, MGTurnSlide, MGTurnNone };

@interface MGSpread : NSView
/// Gets the graphics ready away from the window, so that the first book does not wait for them. NO when this Mac has none.
+ (BOOL)prepare;
- (instancetype)initWith:(MGReadDoc *)doc two:(BOOL)two turning:(MGTurning)turning;
@property (copy) MGBlock moved;
@property (copy) void (^followed)(MGBookLink *link, NSString *words);
- (void)replan:(uint32_t)paper;
/// The first and the last page that are seen.
@property (readonly) NSUInteger page, endPage;
/// Opens the book at a page, without a leaf.
- (void)go:(NSUInteger)page;
- (void)turn:(BOOL)forward;
@property (nonatomic) BOOL two;
@property (nonatomic) MGTurning turning;
- (void)show:(NSData *)words;
/// Gives the pictures back.
- (void)close;
@end
