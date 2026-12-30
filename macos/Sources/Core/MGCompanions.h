// Files that belong to a picture or a film and only by their name: subtitles, the changes of a photo, the RAW beside the JPEG, the film of a Live Photo.
#import <Foundation/Foundation.h>
@class MGAction;

@interface MGCompanions : NSObject
/// Those beside the file, sorted by name. Reads the folder; call off the main thread.
+ (NSArray<NSString *> *)of:(NSString *)path;
/// The name that `companion` of `path` gets when that is called `name`: its ending, such as ".pl.srt", stays.
+ (NSString *)name:(NSString *)companion of:(NSString *)path renamed:(NSString *)name;
/// All of them or none. Never takes the place of another file. What was done is noted in `action`.
+ (BOOL)rename:(NSString *)path to:(NSString *)name with:(NSArray<NSString *> *)companions action:(MGAction *)action error:(NSError **)error;
/// A name nobody has here: "Kreta 2" for "Kreta". `name` has its extension.
+ (NSString *)freeName:(NSString *)name in:(NSString *)folder;
/// "Kreta 02" after "Kreta 01", "Kreta 2" after "Kreta". Without extensions.
+ (NSString *)next:(NSString *)name;
/// Without signs that cannot be in a name on one of the three systems.
+ (NSString *)clean:(NSString *)name;
@end
