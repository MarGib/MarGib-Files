// Interface texts. The translations are in Languages/<code>.strings, one file per language.
#import <Foundation/Foundation.h>

/// The text in the current language. The key is the English text, which also appears when a translation is missing.
/// "View|menu": what follows the bar only tells translators apart two uses of one word.
NSString *L(NSString *key);

@interface NCLanguage : NSObject
/// Complete languages first, then the others in alphabetical order.
@property (class, readonly) NSArray<NSString *> *codes;
@property (class) NSString *current;
+ (NSString *)nameOf:(NSString *)code;
/// Whether a translation takes the same values (%@, %lu…) as its key. One that does not could crash the app.
+ (BOOL)translation:(NSString *)text fits:(NSString *)key;
@end
