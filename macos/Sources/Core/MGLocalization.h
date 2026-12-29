// Interface texts. The translations are in Languages/<code>.strings, one file per language.
#import <Foundation/Foundation.h>

/// The text in the current language. The key is the English text, which also appears when a translation is missing.
/// "View|menu": what follows the bar only tells translators apart two uses of one word.
NSString *L(NSString *key);
/// A number that was written with a point, the way the current language writes it: 540.7 KB is 540,7 KB in Polish.
NSString *MGDecimal(NSString *number);

@interface MGLanguage : NSObject
/// Complete languages first, then the others in alphabetical order.
@property (class, readonly) NSArray<NSString *> *codes;
/// At the first start it is the language of macOS. A choice stays until the next one, here or in System Settings.
@property (class) NSString *current;
/// The first of these languages that is here, in any regional form, or English.
+ (NSString *)bestFor:(NSArray<NSString *> *)languages;
+ (NSString *)nameOf:(NSString *)code;
/// Whether a translation takes the same values (%@, %lu…) as its key. One that does not could crash the app.
+ (BOOL)translation:(NSString *)text fits:(NSString *)key;
@end
