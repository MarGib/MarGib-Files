// Photos in a folder of a disk, for example of a memory card, as if they were on a phone.
#import "MGImport.h"

@interface MGPhotoFolder : NSObject <MGPhotoSource>
+ (instancetype)at:(NSString *)path;
/// From its identity; nil for that of a phone.
+ (instancetype)known:(NSString *)identity;
@property (readonly) NSString *path;
@end
