// One phone does one thing at a time. Everybody who wants something from it waits here for a turn: what the user looks at
// goes before the next piece of a long copy, but takes no more than a fifth of the time while something is copied.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, MGRank) { MGRankCheck, MGRankLook, MGRankCopy, MGRankLarge, MGRankPicture, MGRankCount };

@interface MGLine : NSObject
/// The same line for everybody who asks this phone.
+ (MGLine *)to:(id)phone;
/// Runs `ask` when its turn comes. NO when `cancelled` said so before that. Not for the main thread.
- (BOOL)rank:(MGRank)rank unless:(BOOL (^)(void))cancelled ask:(void (^)(void))ask;
/// A long copy is under way.
@property (readonly) BOOL copying;
@end
