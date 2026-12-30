// What a picture, a film or a song says about itself. Everything is read here on the Mac, and no server is asked about anything.
#import "MGItem.h"
@class AVURLAsset;

@interface MGMedia : NSObject
/// Reads the headers, never the whole file. Slow on a slow disk; call off the main thread. `asset` when the file is open already, or needs help to be read.
+ (instancetype)of:(MGItem *)item at:(NSString *)path asset:(AVURLAsset *)asset;
/// For the line below the name: "4032 × 3024", "HEIC", "2.4 MB"…
@property (readonly) NSArray<NSString *> *line;
/// Name and value of everything that is known. The place is not in here.
@property (readonly) NSArray<NSArray<NSString *> *> *rows;
/// The same for the file itself.
@property (readonly) NSArray<NSArray<NSString *> *> *fileRows;
/// Where it was taken, as "35.27180, 23.54120"; nil when the file does not say.
@property (readonly) NSString *place;
@property (readonly) NSData *cover;
@property (readonly) double seconds;
@property (readonly) NSString *title, *artist, *track;
/// "2026-07-14", as the camera wrote it; nil without.
@property (readonly) NSString *day;
/// The length of a film or a song; 0 when it cannot be said quickly.
+ (double)secondsOf:(NSString *)path;
/// 0:42, 1:02:03
+ (NSString *)clock:(double)seconds;
/// Text of others: without control characters, and never endless.
+ (NSString *)safe:(id)text;
@end
