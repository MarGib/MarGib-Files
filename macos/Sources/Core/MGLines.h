// Where the lines of a text start, and what the colouring knows at the start of each. Follows changes without reading everything again.
#import "MGSyntax.h"

@interface MGLines : NSObject
- (instancetype)initWithText:(NSString *)text;
/// At least 1.
@property (readonly) NSUInteger count;
- (NSUInteger)startOf:(NSUInteger)line;
/// Without its \n.
- (NSRange)rangeOf:(NSUInteger)line;
- (NSUInteger)lineAt:(NSUInteger)location;
/// All lines that `range` touches, without the last \n. A selection that ends at the start of a line does not touch that one.
- (NSRange)wholeLines:(NSRange)range;
/// `text` already has the change: `length` characters at `location` became `newLength`.
- (void)changed:(NSString *)text at:(NSUInteger)location length:(NSUInteger)length to:(NSUInteger)newLength;

/// nil for plain text. A new one forgets the states.
@property (nonatomic) MGSyntax *syntax;
/// The coloured pieces of a line. Reads the lines before it when nobody has yet.
- (void)pieces:(MGPieces *)pieces ofLine:(NSUInteger)line in:(NSString *)text;
@end
