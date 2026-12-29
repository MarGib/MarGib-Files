// The differences between two texts: line by line, and the words inside a line that was replaced.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGLineKind) { MGLineSame, MGLineAdded, MGLineRemoved, MGLineGap };
@interface MGDiffLine : NSObject
+ (instancetype)kind:(MGLineKind)kind old:(NSUInteger)old new:(NSUInteger)new text:(NSString *)text;
@property (readonly) MGLineKind kind;
@property (readonly) NSUInteger old, new;   // from 1; 0 for none
@property (readonly) NSString *text;
@end

@interface MGDiff : NSObject
/// Two text files in any encoding, with everything that is the same in them. nil without an error when they are identical.
+ (instancetype)from:(NSString *)left to:(NSString *)right error:(NSError **)error;
/// What `diff -u` writes. Stops after `most` lines.
+ (instancetype)parse:(NSData *)output most:(NSUInteger)most;
@property NSArray<MGDiffLine *> *lines;
@property BOOL isCut;
/// How many lines are not the same, where a replaced one counts once.
@property (readonly) NSUInteger different;
@end

@interface MGDiff (Words)
/// Which signs of a line that was replaced are other ones: whole words, before and after. NO when the two have too little in
/// common for that to say anything.
+ (BOOL)words:(NSString *)before to:(NSString *)after removed:(NSIndexSet **)removed added:(NSIndexSet **)added;
/// The line on the other side of a removed or added one, when a line was replaced; NSNotFound otherwise.
- (NSUInteger)partnerOf:(NSUInteger)line;
@end
