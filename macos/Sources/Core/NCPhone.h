// Phones and cameras on a cable. iPhones are not disks and Android phones do not become one on a Mac, but both hand out
// their photos to ImageCaptureCore.
#import "NCImport.h"

@interface NCPhone : NSObject <NCPhotoSource>
@property (readonly) BOOL isCamera;
@end

@interface NCPhones : NSObject
@property (class, readonly) NCPhones *shared;
/// Connected now. Main thread.
@property (readonly) NSArray<NCPhone *> *phones;
/// A phone came or went.
@property (copy) void (^changed)(NCPhone *arrived);
- (void)start;
@end
