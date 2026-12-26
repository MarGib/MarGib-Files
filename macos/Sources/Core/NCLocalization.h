// Interface texts. English and Polish are complete; eight more languages cover the main labels, as on Windows.
#import <Foundation/Foundation.h>

/// The text for the current language: Polish when Polish is chosen, English otherwise.
NSString *L(NSString *english, NSString *polish);
/// A label from the translation table (function keys, column titles).
NSString *T(NSString *key);

@interface NCLanguage : NSObject
@property (class, readonly) NSArray<NSString *> *codes;
@property (class) NSString *current;
+ (NSString *)nameOf:(NSString *)code;
/// Extra or corrected translations: `<code>.lang` files with `Key = Text` lines in Application Support/MarGibFiles/lang.
+ (void)loadCustomFiles;
@end
