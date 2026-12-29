// A text with line numbers and coloured syntax, the current line, pairs of brackets and everything that was found, also beside the scroll bar.
#import <Cocoa/Cocoa.h>
#import "MGLines.h"
#import "MGText.h"
#import "MGUI.h"

@interface MGCode : NSView <NSTextViewDelegate, NSTextStorageDelegate>
- (instancetype)initWithText:(NSString *)text syntax:(MGSyntax *)syntax editable:(BOOL)editable;
@property (readonly) NSTextView *view;
@property (readonly) NSString *text;
@property (readonly) MGLines *lines;
@property (nonatomic) MGSyntax *syntax;
@property (nonatomic) BOOL editable, numbers, colors, wraps, invisibles;
@property (nonatomic) CGFloat size;
/// One step of indentation: a tab or some spaces.
@property (copy) NSString *step;
/// After every change of the text, and of the selection.
@property (copy) MGBlock changed, moved;

/// What a search found, the one that is shown now (NSNotFound for none), and where it looked (length 0: everywhere).
- (void)mark:(MGRanges *)found current:(NSUInteger)current scope:(NSRange)scope;
@property (readonly) MGRanges *found;
/// The other places of the selected word; nil when no single word is selected.
@property (readonly) MGRanges *same;

/// Scrolls so that a place can be seen well.
- (void)show:(NSRange)range;
- (void)goToLine:(NSUInteger)line column:(NSUInteger)column;
/// Selects as much there.
- (void)goToLine:(NSUInteger)line column:(NSUInteger)column length:(NSUInteger)length;

// All of these are one step for Undo.
- (void)change:(NSRange)range to:(NSString *)text select:(NSRange)selection name:(NSString *)name;
/// The selected lines, or all when `everything` and nothing is selected.
- (BOOL)changeLines:(NSString *(^)(NSString *lines))change everything:(BOOL)everything name:(NSString *)name;
- (void)duplicateLines;
- (void)deleteLines;
- (void)moveLines:(NSInteger)direction;
- (void)joinLines;
- (void)toggleComment;
/// The selection, or the word at the insertion point.
- (void)changeWords:(NSString *(^)(NSString *text))change name:(NSString *)name;
@end
