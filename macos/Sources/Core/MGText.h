// What the text editor does with text, apart from its window: reading and writing encodings, line ends, searching, tidying up.
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, MGCoding) { MGCodingUTF8, MGCodingUTF8Mark, MGCodingUTF16, MGCodingUTF16Big, MGCoding1250, MGCodingLatin2, MGCodingLatin1, MGCodings };
typedef NS_ENUM(NSInteger, MGLineEnd) { MGLineEndLF, MGLineEndCRLF, MGLineEndCR };

@interface MGTextFile : NSObject
/// The names of encodings are the same in all languages.
+ (NSString *)nameOf:(MGCoding)coding;
+ (NSString *)nameOfEnd:(MGLineEnd)end;
/// nil and an error when the file cannot be read or is no text. Reads at most `limit` bytes.
+ (instancetype)read:(NSString *)path limit:(uint64_t)limit error:(NSError **)error;
/// As if the file were written in this encoding.
+ (instancetype)read:(NSString *)path limit:(uint64_t)limit as:(MGCoding)coding error:(NSError **)error;
/// YES when the beginning of the file looks like text. Never brings a file from the cloud.
+ (BOOL)isText:(NSString *)path;
/// Every line ends with \n here, whatever the file has.
@property (copy) NSString *text;
@property MGCoding coding;
@property MGLineEnd end;
/// The file has more than one kind of line ends; writing makes them all `end`.
@property BOOL mixed;
/// Only the first `limit` bytes were read.
@property BOOL cut;
/// nil when a character does not exist in the encoding; `unfit` is the first one.
- (NSData *)dataOf:(NSString *)text unfit:(NSRange *)unfit;
@end

typedef NS_OPTIONS(NSUInteger, MGFindOptions) { MGFindCase = 1, MGFindWords = 2, MGFindPattern = 4 };
/// Places in a text, in order.
@interface MGRanges : NSObject
@property (readonly) NSUInteger count;
@property (readonly) const NSRange *list;
- (void)add:(NSRange)range;
/// The first one that ends after `location`; `count` when there is none.
- (NSUInteger)indexAfter:(NSUInteger)location;
@end

@interface MGText : NSObject
/// nil and an error when the pattern is wrong. `cancelled` is asked now and then and may be nil.
+ (MGRanges *)find:(NSString *)what in:(NSString *)text range:(NSRange)range options:(MGFindOptions)options cancelled:(BOOL (^)(void))cancelled error:(NSError **)error;
/// The text of `range` with every place replaced. In a pattern $1 is the first group, and \n and \t work.
+ (NSString *)replace:(MGRanges *)places of:(NSString *)what with:(NSString *)with in:(NSString *)text range:(NSRange)range options:(MGFindOptions)options;

// Whole lines, without the \n of the last one.
+ (NSString *)sorted:(NSString *)lines descending:(BOOL)descending;
+ (NSString *)unique:(NSString *)lines;
+ (NSString *)withoutEmpty:(NSString *)lines;
+ (NSString *)trimmed:(NSString *)lines;
+ (NSString *)joined:(NSString *)lines;
+ (NSString *)spacesFromTabs:(NSString *)lines width:(NSUInteger)width;
+ (NSString *)tabsFromSpaces:(NSString *)lines width:(NSUInteger)width;
/// Comments the lines out, or back in when all of them are comments.
+ (NSString *)comment:(NSString *)lines with:(NSString *)mark open:(NSString *)open close:(NSString *)close;
/// One step deeper or less deep.
+ (NSString *)indent:(NSString *)lines by:(NSString *)step;
+ (NSString *)outdent:(NSString *)lines width:(NSUInteger)width;
/// What one step is in this text: a tab, or two to eight spaces.
+ (NSString *)indentOf:(NSString *)text;

/// JSON and XML with one thing per line, or without any space (`step` nil). Numbers, texts and their order stay as they are.
/// nil when the text is wrong; `at` is the place of the mistake.
+ (NSString *)json:(NSString *)text step:(NSString *)step wrong:(NSUInteger *)at;
+ (NSString *)xml:(NSString *)text step:(NSString *)step wrong:(NSUInteger *)at;

/// Characters as people count them, words and lines.
+ (void)count:(NSString *)text characters:(NSUInteger *)characters words:(NSUInteger *)words lines:(NSUInteger *)lines;
@end
