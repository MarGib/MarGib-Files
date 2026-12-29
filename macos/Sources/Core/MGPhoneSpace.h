// The photos and films of a phone as folders for a panel. Nothing here changes anything on the phone.
#import "MGImport.h"
#import "MGSpace.h"

@interface MGPhoneSpace : NSObject <MGSpace>
- (instancetype)initWithSource:(id<MGPhotoSource>)source;
@property (readonly) id<MGPhotoSource> source;
+ (NSString *)keyOf:(NSString *)identity;
+ (NSString *)identityOf:(NSString *)key;
/// The path of a folder on the phone. The one with all photos and films begins at the top.
- (NSString *)inside:(NSString *)path;
/// All photos of these files and folders.
- (NSArray<MGPhoto *> *)photosOf:(NSArray<MGItem *> *)items;
@end
