// A text with line numbers and coloured syntax, the current line, pairs of brackets and everything that was found, also beside the scroll bar.
#import <Cocoa/Cocoa.h>
#import "MGGitBlame.h"
#import "MGLines.h"
#import "MGText.h"
#import "MGUI.h"

/// Lines that belong together. The place is given in letters.
@interface MGCodeBand : NSObject
+ (instancetype)band:(NSRange)range color:(NSColor *)color;
@property (readonly) NSRange range;
@property (readonly) NSColor *color;
@end

@interface MGCode : NSView <NSTextViewDelegate, NSTextStorageDelegate>
- (instancetype)initWithText:(NSString *)text syntax:(MGSyntax *)syntax editable:(BOOL)editable;
@property (readonly) NSTextView *view;
@property (readonly) NSString *text;
@property (readonly) MGLines *lines;
@property (nonatomic) MGSyntax *syntax;
@property (nonatomic) BOOL editable, numbers, colors, wraps, invisibles;
@property (nonatomic) CGFloat size;
/// Who wrote the lines, in a column of its own; nil without it. It is paler while it belongs to an older text.
@property (nonatomic) MGGitBlame *people;
@property (nonatomic) BOOL peopleAreOld;
/// A click there on a line that is recorded.
@property (copy) void (^person)(MGGitCommit *commit);
/// One step of indentation: a tab or some spaces.
@property (copy) NSString *step;
/// After every change of the text, and of the selection.
@property (copy) MGBlock changed, moved;

/// Whole lines with a ground of their own. An empty place is a thin line.
@property (nonatomic, copy) NSArray<MGCodeBand *> *bands;
/// Another number for a line (counted from 0) than its place; 0 for none.
@property (copy) NSUInteger (^numberOf)(NSUInteger line);
/// After letters were put in, `length` of them, and `delta` more than there were before. The bands do not follow by themselves.
@property (copy) void (^edited)(NSUInteger at, NSUInteger length, NSInteger delta);
@property (readonly) NSScrollView *scroll;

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
