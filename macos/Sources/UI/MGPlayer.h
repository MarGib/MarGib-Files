// Plays films and sound: jumps in files of any size, subtitles from the folder of the film, a spectrum for sound.
// It has no window of its own: MGLook shows its picture and puts its controls below.
#import <Cocoa/Cocoa.h>
#import "MGUI.h"
@class AVURLAsset, MGPlayer;

@protocol MGPlayerHost <NSObject>
/// `size` is that of the film.
- (void)player:(MGPlayer *)player opened:(NSSize)size;
- (void)player:(MGPlayer *)player cannot:(NSString *)why;
/// A film without an index is read through once: how far it is, -1 when it is over.
- (void)playerFinds:(double)part;
- (void)playerEnded;
/// Something happened for which the controls should be seen.
- (void)playerMoved;
- (void)say:(NSString *)text button:(NSString *)title run:(MGBlock)run;
- (void)go:(NSInteger)by;
@end

@interface MGPlayer : NSObject
/// Every video and sound. When macOS cannot decode one, the window says so and offers the program that can.
+ (BOOL)canPlay:(NSString *)path;
- (instancetype)initWithPath:(NSString *)path host:(id<MGPlayerHost>)host;
@property (weak, readonly) id<MGPlayerHost> host;
@property (readonly) NSView *view, *controls;
/// So much at the foot of the view is covered by controls.
@property (nonatomic) CGFloat floor;
@property (nonatomic) float rate;
@property (nonatomic) BOOL muted;
@property (readonly) BOOL playing, ready;
/// nil until the film is open.
@property (readonly) AVURLAsset *asset;
- (void)load;
- (void)canGoBack:(BOOL)back next:(BOOL)next;
- (void)togglePlay;
- (id)handleKey:(NSEvent *)event;
/// The file has another name now. It plays on.
- (void)renamed:(NSString *)path;
/// Ends it for good and remembers the place.
- (void)finish;
@end

/// The key of an event. Letters are those on the key also with an alphabet that is not Latin.
unichar MGKeyOf(NSEvent *event);
