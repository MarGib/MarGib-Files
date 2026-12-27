// Films in containers that macOS does not open (MKV, WebM, AVI), although it decodes what is inside.
// Nothing is converted or copied: a small QuickTime file is written that says where in the original every picture and
// every piece of sound lies. macOS plays that file and reads the original, so jumping, speed and pictures work as in an MP4.
#import <Foundation/Foundation.h>
@class NCCue;

/// Subtitles that are inside the film.
@interface NCTextTrack : NSObject
@property (copy) NSString *name, *language;   // the language as in the settings of macOS: "pl"
@property (copy) NSArray<NCCue *> *cues;
@end

@interface NCMovie : NSObject
+ (BOOL)reads:(NSString *)path;
/// Finds every picture. `progress` gets 0 to 1 on any thread. nil with the reason in `error`, also when `cancelled` says YES.
+ (instancetype)open:(NSString *)path progress:(void (^)(double))progress cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// The small file for AVFoundation. It is there as long as this object.
@property (readonly) NSURL *url;
@property (readonly) NSString *soundLanguage;   // of the sound that is switched on
@property (readonly) NSArray<NCTextTrack *> *texts;
@end
