// What Git prints for a terminal, as text with colours. Only the signs for colours are read. All others are left out, so that
// the words of a commit can neither pretend to be a part of the window nor change anything in it.
#import <Foundation/Foundation.h>

/// 1 to 7 as in a terminal: red, green, yellow, blue, magenta, cyan, white. 0 is black, -1 the colour of the text.
typedef struct { int8_t color; BOOL isBold, isDim, isReversed; } MGGitInk;
extern const MGGitInk MGGitPlain;

@interface MGGitPrinted : NSObject
@property (readonly) NSString *text;
@property (readonly) MGGitInk look;
@end

/// Takes the output on one thread and gives it to another.
@interface MGGitScreen : NSObject
/// So many bytes are kept, the last ones.
@property (class, readonly) NSUInteger most;
- (void)add:(const char *)bytes length:(NSUInteger)length;
/// The last line may have no end.
- (void)finish;
/// About so many signs. `cut`: something before them was thrown away.
- (NSArray<MGGitPrinted *> *)take:(NSUInteger)most cut:(BOOL *)cut;
/// So many signs wait to be taken.
@property (readonly) NSUInteger waiting;
@end
