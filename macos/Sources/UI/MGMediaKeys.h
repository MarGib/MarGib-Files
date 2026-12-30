// The keys for playing on keyboards and headphones, while something is open in the player. macOS is not told the name of the file: it would stand on the locked screen.
#import <Foundation/Foundation.h>

@interface MGMediaKeys : NSObject
/// 0 plays or pauses, 1 is the next one, -1 the one before.
@property (copy) void (^pressed)(NSInteger what);
- (void)begin;
- (void)end;
@end
