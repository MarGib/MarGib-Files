// The heights of the sound bars in the player: what the ear takes for equally loud stands equally high, and there is room above it.
// The numbers are the same on Windows and Linux.
#import <Foundation/Foundation.h>

enum { MGLevelSamples = 4096, MGLevelBars = 56 };

@interface MGLevels : NSObject
/// Heights from 0 to 1, and the lines that float above the bars.
@property (readonly) const float *bars, *caps;
/// The newest MGLevelSamples samples, or NULL for silence, `seconds` after the last call.
- (void)take:(const float *)samples rate:(double)rate after:(double)seconds;
@end
