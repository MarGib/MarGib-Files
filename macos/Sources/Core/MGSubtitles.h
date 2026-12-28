// Subtitle files: finding the right one next to a video and reading the usual formats.
#import <Foundation/Foundation.h>

@interface MGCue : NSObject {
@public
    double from, to;
    NSString *text;
}
@end

@interface MGSubtitles : NSObject
/// SRT, WebVTT, ASS/SSA, MicroDVD ({25}{75}), MPL2 ([10][30]) and TMPlayer (00:00:01:text), sorted by time.
/// `fps` is for MicroDVD, which counts frames; a first line {1}{1}23.976 wins over it.
+ (NSArray<MGCue *> *)read:(NSString *)text fps:(double)fps;
/// One text without its marks, nil when nothing is left of it.
+ (MGCue *)cue:(NSString *)text from:(double)from to:(double)to;
/// Subtitle files for a video, the best first: same name, same name with a language, same episode, others. Looks beside the video and in folders such as Subs or Napisy.
/// `sure` is how many of them surely belong to this video.
+ (NSArray<NSString *> *)filesFor:(NSString *)video sure:(NSUInteger *)sure;
/// The text at a moment, nil for none. Several lines at once are put below each other.
+ (NSString *)textIn:(NSArray<MGCue *> *)cues at:(double)time;
@end
