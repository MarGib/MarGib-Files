// Video and audio player with speed, rotation, subtitles and a spectrum for sound.
#import <Cocoa/Cocoa.h>

@interface NCPlayer : NSWindowController <NSWindowDelegate>
/// Formats that macOS decodes itself. Others are left to Quick Look or an external application.
+ (BOOL)canPlay:(NSString *)path;
+ (void)open:(NSString *)path;
@end
