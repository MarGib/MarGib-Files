// Where a word may be divided: the patterns of Franklin Liang, as in TeX. Each language has a file of its own in shared/reader/hyphens.
#import <Foundation/Foundation.h>

@interface MGHyphens : NSObject
/// nil when there are no patterns for the language. Can be used by several threads at once.
+ (instancetype)of:(NSString *)language;
- (instancetype)initWith:(NSString *)patterns before:(int)before after:(int)after;
/// Marks the places in a word, which has only letters: `places[n]` is YES when it may be divided before its letter n.
- (BOOL)divide:(const unichar *)word length:(NSUInteger)length places:(BOOL *)places;
@end
/// Where the files are; the resources of the program unless a test says otherwise.
NSString *MGReadingFile(NSString *name);
