// A picture that can be made larger, moved and turned, and the pictures that wait beside it.
#import <Cocoa/Cocoa.h>
#import "MGUI.h"

@interface MGLookPicture : NSView
/// `size` is that of the whole picture, of which `image` may be a smaller copy. A new picture is shown fitted.
- (void)show:(CGImageRef)image size:(NSSize)size;
/// The same picture, sharper. Place and size stay.
/// The picture itself after a small one of it. What was turned or made larger meanwhile stays.
- (void)fill:(CGImageRef)image size:(NSSize)size;
- (void)sharpen:(CGImageRef)image;
/// Another picture is on its way. This one stays to be seen until then, so that nothing flashes, and nothing can be done with it.
- (void)leave;
/// Takes away one that was left.
- (void)clear;
/// Every frame of a moving picture; stops with the next one.
- (void)animate:(NSURL *)url;
@property (readonly) BOOL hasPicture;
/// Points of the screen for one point of the picture.
@property (readonly) CGFloat scale;
@property (readonly) BOOL fitted;
- (void)zoom:(CGFloat)by at:(NSPoint)point;
- (void)zoomBy:(CGFloat)by;
- (void)fit;
@property (nonatomic) int turns;
/// More of the picture is wanted than the copy has.
@property (copy) MGBlock wantsMore;
@property (copy) MGBlock moved;
@end

/// Reads pictures away from the window, the wanted one first. Keeps the last three.
@interface MGLookStore : NSObject
/// The longer side of the copy is at most `side`; 0 for all of it. `then` comes on the main thread, not when another one was wanted meanwhile.
- (void)want:(NSString *)path side:(CGFloat)side then:(void (^)(CGImageRef image, NSSize size, BOOL moves))then;
/// Reads it ahead, without hurry.
- (void)ahead:(NSString *)path side:(CGFloat)side;
- (void)forget;
@property (readonly) NSUInteger kept;
@end
