// Moving the application into the Applications folder when it was opened from the disk image or from Downloads.
#import <Cocoa/Cocoa.h>

@interface MGInstall : NSObject
/// Asks once per start when the application is not where applications belong. YES when it moved: a new start is under way.
+ (BOOL)offer;
/// Whether to ask at all: on a disk image, in Downloads, or in the place where macOS runs downloaded applications.
+ (BOOL)isTemporary:(NSString *)app;
/// Copies the application into a folder. An older one goes to the Trash, and only after the copy is complete.
/// `old` receives where it went.
+ (NSString *)install:(NSString *)app into:(NSString *)folder old:(NSURL **)old error:(NSError **)error;
@end
