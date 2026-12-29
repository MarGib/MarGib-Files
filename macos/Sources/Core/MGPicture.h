// A whole picture for the clipboard.
#import <Foundation/Foundation.h>

/// Only what is seen, as PNG: turned the way it is meant to be seen, without the name, the place and the data of the camera.
/// In full size up to 50 million points, above that made smaller. nil when macOS cannot read the picture. Call off the main thread.
NSData *MGPictureForCopying(NSString *path);
