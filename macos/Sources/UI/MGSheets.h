// Pages one under another, as in a PDF reader. Only those on the screen and beside it are drawn and kept.
#import "MGReadDoc.h"

typedef NS_ENUM(uint8_t, MGFitKind) { MGFitAuto, MGFitWidth, MGFitPage, MGFitExact };
/// `auto` is a comfortable width that never leaves the window.
typedef struct { MGFitKind kind; double scale; } MGFit;

typedef NS_ENUM(uint8_t, MGGoalKind) { MGGoalPage, MGGoalPlace, MGGoalHit };
/// Where to go: a page, a place in the text, or one that was found by its words.
typedef struct { MGGoalKind kind; NSUInteger page; MGBookPlace place; } MGGoal;
static inline MGGoal MGToPage(NSUInteger page) { return (MGGoal){ MGGoalPage, page, { 0, 0 } }; }
static inline MGGoal MGToPlace(MGBookPlace place) { return (MGGoal){ MGGoalPlace, 0, place }; }

@interface MGSheets : NSScrollView
- (instancetype)initWith:(MGReadDoc *)doc fit:(MGFit)fit;
/// Another page is in the middle, or the same one is at another place.
@property (copy) MGBlock moved, zoomed;
/// A link was clicked, and these are its words.
@property (copy) void (^followed)(MGBookLink *link, NSString *words);
/// The plan of the document is another one. What is on the screen stays until the new pages are drawn.
- (void)replan:(uint32_t)paper;
/// The page in the middle of the window; at both ends the first and the last one.
@property (readonly) NSUInteger page;
/// What stands at the top of the window, to come back to. NO for the cover.
- (BOOL)place:(MGBookPlace *)place;
- (void)reveal:(MGGoal)goal;
- (void)turn:(BOOL)forward;
- (void)byScreen:(BOOL)forward;
- (void)byLine:(BOOL)forward;
- (void)toEnd:(BOOL)last;
@property (nonatomic) MGFit fit;
@property (readonly) double scale;
- (void)step:(BOOL)larger;
/// Words that stand out, and the one that is looked at.
- (void)show:(NSData *)words now:(const MGBookPlace *)now;
@property (readonly) BOOL hasMarked;
- (void)unmark;
- (void)marked:(void (^)(NSString *text))then;
@end
