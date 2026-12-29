// Video and audio player: jumps in files of any size, subtitles from the folder of the film, a spectrum for sound.
// Files that are only in the cloud are downloaded first, with a bar that says how far it is.
#import <Cocoa/Cocoa.h>

@interface MGPlayer : NSWindowController <NSWindowDelegate>
/// Every video and sound. When macOS cannot decode one, the window says so and offers the program that can.
+ (BOOL)canPlay:(NSString *)path;
+ (void)open:(NSString *)path;
/// What N and B play in the same window: the next file of the list and the one before; nil when there is none.
@property (class, copy) NSString *(^beside)(NSString *path, NSInteger by);
@end
