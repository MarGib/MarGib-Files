// The sign of a website behind the path of its folder on the server: a switch for sending at once, and what waits on both sides.
#import "MGVisuals.h"
#import "MGWebKeeper.h"

@interface MGWebPill : NSView <MGFits>
/// A click anywhere but on the switch.
@property (copy) MGBlock pressed;
@property (copy) void (^switched)(BOOL on);
/// Its card is open: the tooltip would lie on it.
@property (nonatomic) BOOL open;
/// Stands before the switch, and stays: the name of the server. nil for none.
@property (nonatomic, copy) NSString *lead;
/// nil hides it.
- (void)show:(MGWebKeeper *)keeper;
/// Why nothing goes by itself, in a sentence; nil when it does.
+ (NSString *)reasonOf:(MGWebKeeper *)keeper;
/// "just now", "5 min ago", or the day and the time.
+ (NSString *)agoOf:(NSDate *)when;
@end
