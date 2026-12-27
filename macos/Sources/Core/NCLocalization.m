#import "NCLocalization.h"

/// Texts of the current language. Background threads read it while the main thread may change it, so every table
/// that was ever used stays in `loaded`, and the pointer needs no retain.
static __unsafe_unretained NSDictionary<NSString *, NSString *> *strings;
static NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *loaded;
static NSArray<NSString *> *codes;
static NSString *current;

NSString *L(NSString *key) {
    NSString *text = strings[key];
    if (text.length) return text;
    NSRange bar = [key rangeOfString:@"|"];
    return bar.length ? [key substringToIndex:bar.location] : key;
}

/// The languages in the application, then the user's own ones, whose texts win.
static NSArray<NSString *> *Folders(void) {
    NSString *support = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
    return @[[NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Languages"], [support stringByAppendingPathComponent:@"MarGib Files/Languages"]];
}

static NSDictionary<NSString *, NSString *> *Load(NSString *code) {
    NSMutableDictionary *all = [NSMutableDictionary dictionary];
    for (NSString *folder in Folders()) {
        NSURL *file = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:[code stringByAppendingPathExtension:@"strings"]]];
        [[NSDictionary dictionaryWithContentsOfURL:file error:nil] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *text, BOOL *stop) {
            if ([text isKindOfClass:NSString.class] && [NCLanguage translation:text fits:key]) all[key] = text;
        }];
    }
    return all;
}

static void Use(NSString *code) {
    if (!loaded[code]) loaded[code] = Load(code);
    strings = loaded[code];
    current = [code copy];
}

@implementation NCLanguage

+ (void)load { @autoreleasepool { [self start]; } }

+ (void)start {
    loaded = [NSMutableDictionary dictionary];
    NSMutableOrderedSet *found = [NSMutableOrderedSet orderedSet];
    for (NSString *folder in Folders())
        for (NSString *file in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil])
            if ([file.pathExtension isEqualToString:@"strings"]) [found addObject:file.stringByDeletingPathExtension];
    NSMutableOrderedSet *ordered = [NSMutableOrderedSet orderedSetWithArray:@[@"en", @"pl", @"de", @"fr", @"it", @"es", @"nl", @"pt", @"cs", @"uk"]];
    [ordered addObjectsFromArray:[found.array sortedArrayUsingSelector:@selector(compare:)]];
    codes = ordered.array;
    NSString *saved = [NSUserDefaults.standardUserDefaults stringForKey:@"language"];
    NSString *system = [NSLocale.preferredLanguages.firstObject componentsSeparatedByString:@"-"].firstObject;
    Use([codes containsObject:saved ?: @""] ? saved : [codes containsObject:system ?: @""] ? system : @"en");
}

+ (NSArray<NSString *> *)codes { return codes; }
+ (NSString *)current { return current; }

+ (void)setCurrent:(NSString *)code {
    if (![codes containsObject:code]) return;
    Use(code);
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:code forKey:@"language"];
    [d setObject:@[code] forKey:@"AppleLanguages"];   // the texts of macOS itself (open panels, Quick Look) follow at the next start
}

+ (NSString *)nameOf:(NSString *)code {
    NSString *name = [[NSLocale localeWithLocaleIdentifier:code] localizedStringForLanguageCode:code];
    return name.length ? [[name substringToIndex:1].localizedUppercaseString stringByAppendingString:[name substringFromIndex:1]] : code.uppercaseString;
}

/// Position → type of every value in a format: "%2$@ (%1$lu)" gives { 1: lu, 2: @ }.
static NSDictionary *Values(NSString *format) {
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pattern = [NSRegularExpression regularExpressionWithPattern:@"%(?:%|(?:(\\d+)\\$)?([^@a-zA-Z%]*[hlqLzjt]*[@a-zA-Z]))" options:0 error:nil]; });
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    __block NSInteger next = 1;
    [pattern enumerateMatchesInString:format options:0 range:NSMakeRange(0, format.length) usingBlock:^(NSTextCheckingResult *m, NSMatchingFlags f, BOOL *stop) {
        if (![m rangeAtIndex:2].length) return;   // "%%"
        BOOL numbered = [m rangeAtIndex:1].length > 0;
        values[@(numbered ? [format substringWithRange:[m rangeAtIndex:1]].integerValue : next++)] = [format substringWithRange:[m rangeAtIndex:2]];
    }];
    return values;
}

+ (BOOL)translation:(NSString *)text fits:(NSString *)key {
    if (![key containsString:@"%"] && ![text containsString:@"%"]) return YES;
    return [Values(text) isEqualToDictionary:Values(key)];
}
@end
