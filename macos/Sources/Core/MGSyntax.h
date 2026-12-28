// Colours for source code. One table, shared/syntax.json, describes the languages for all three systems.
// It works line by line: a line and the state left by the line before give the pieces and the state for the next one.
#import <Foundation/Foundation.h>

typedef NS_ENUM(uint8_t, MGRole) { MGRolePlain, MGRoleComment, MGRoleKeyword, MGRoleString, MGRoleNumber, MGRoleType, MGRoleFunction, MGRoleError, MGRoles };
typedef struct { uint32_t start, length; MGRole role; } MGPiece;
/// The pieces of one line, in order. Reuse it for many lines and free `list` at the end.
typedef struct { MGPiece *list; NSUInteger count, room; } MGPieces;

@interface MGSyntax : NSObject
@property (class, readonly) NSArray<MGSyntax *> *all;
/// By the whole name, the extension, the program after #!, or <?xml. nil for plain text.
+ (MGSyntax *)forFile:(NSString *)name firstLine:(NSString *)line;
+ (MGSyntax *)withID:(NSString *)identifier;
@property (readonly) NSString *identifier, *name;
/// What starts a comment to the end of the line, else what opens and closes one; nil when there is none.
@property (readonly) NSString *lineComment, *commentOpen, *commentClose;
/// A line that ends with one of these is followed by a deeper one.
@property (readonly) NSString *indentAfter;
@property (readonly) BOOL useTabs;
/// `state` is 0 at the start of a file. Returns the state after the line. `pieces` may be NULL. Main thread only.
- (uint32_t)scan:(const unichar *)line length:(NSUInteger)length state:(uint32_t)state pieces:(MGPieces *)pieces;
@end
