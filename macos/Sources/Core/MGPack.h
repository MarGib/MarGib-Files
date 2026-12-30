// Making archives. The files are read here and given to the small program that writes the archive (see MGReader.h). It gets its real
// name only after everything in it was read back. Nothing here belongs on the main thread.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGPackFormat) { MGPackZip, MGPackSeven, MGPackTarGz, MGPackTarXz, MGPackTarZst, MGPackFormatCount };
typedef NS_ENUM(uint8_t, MGPackStrength) { MGPackFast, MGPackNormal, MGPackStrong };

@interface MGPack : NSObject
/// Without the dot; in capitals it is also the name.
+ (NSString *)endingOf:(MGPackFormat)format;
/// The format that the ending of a name asks for; MGPackFormatCount for none.
+ (MGPackFormat)formatOf:(NSString *)name;
/// The nearest folder that holds everything on the list.
+ (NSString *)commonFolderOf:(NSArray<NSString *> *)paths;
/// Files and folders, also from different places, side by side; those that share a name keep their folders. Never takes the place of a
/// file. `password` is only for ZIP. `moved` hears of bytes, twice as many as the files have, and says NO to stop. `skipped` gets what had
/// to be left out, with the reason. `error` stays empty when it was stopped.
+ (BOOL)pack:(NSArray<NSString *> *)paths to:(NSString *)path format:(MGPackFormat)format strength:(MGPackStrength)strength password:(NSString *)password
       moved:(BOOL (^)(int64_t done, int64_t all, NSString *name))moved skipped:(NSArray<NSString *> **)skipped error:(NSError **)error;
@end
