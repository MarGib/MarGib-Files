// Phones and cameras on a cable. iPhones are not disks and Android phones do not become one on a Mac, but both hand out
// their photos to ImageCaptureCore.
#import "MGImport.h"

@interface MGPhone : NSObject <MGPhotoSource>
@property (readonly) BOOL isCamera;
@end

@interface MGPhones : NSObject
@property (class, readonly) MGPhones *shared;
/// Connected now. Main thread.
@property (readonly) NSArray<MGPhone *> *phones;
/// A phone came or went.
@property (copy) void (^changed)(MGPhone *arrived);
- (void)start;
/// Also one that is not here now: unfinished work waits for it.
- (MGPhone *)phone:(NSString *)identity name:(NSString *)name;
@end

typedef NS_ENUM(NSInteger, MGCableMaker) { MGCableNothing, MGCableApple, MGCableOther };
/// A phone that is on the cable and perhaps shares nothing. Only a guess from the number of its maker. Asks the system; not for the main thread.
MGCableMaker MGPhoneOnCable(void);
