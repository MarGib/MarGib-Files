// Colours and fonts of the window. "System", "Light" and "Dark" use the colours of macOS itself.
#import <Cocoa/Cocoa.h>
#import "MGBookPages.h"
#import "MGItem.h"
#import "MGSyntax.h"

/// A paler tone that still follows light and dark. -colorWithAlphaComponent: outside of drawing takes the colour of macOS,
/// not that of the chosen theme: white on white when the two differ.
NSColor *MGFade(NSColor *color, CGFloat alpha);

@class MGTheme;
/// A window with colours of its own.
@protocol MGThemed
@property (readonly) MGTheme *theme;
@end

@interface MGTheme : NSObject
/// The names in the settings, and what the user sees, in the same order.
@property (class, readonly) NSArray<NSString *> *names;
@property (class, readonly) NSArray<NSString *> *titles;
@property (class, readonly) MGTheme *current;
/// Saves the choice and applies the appearance to the whole application.
+ (void)use:(NSString *)name;
/// Any theme, to show what it looks like without using it.
+ (instancetype)themeNamed:(NSString *)name;
/// The colours of a page for reading, for everything around it.
+ (instancetype)themeOfPage:(MGPaper)paper;
/// That of a window. The one for reading has its own, all others have the current one.
+ (MGTheme *)of:(NSWindow *)window;
/// The appearance of macOS that belongs to it; nil follows the system.
@property (readonly) NSAppearance *appearance;

@property (readonly) NSString *name;
@property (readonly) BOOL dark;
@property (readonly) NSColor *background, *stripe, *chrome, *text, *dim, *accent, *border;
/// The highlight of a selected row: the accent, darker where white letters need it. `letters` gets their colour.
- (NSColor *)selection:(NSColor **)letters;
/// For the chosen part of a switch, below the white letters of macOS; nil leaves its own colour.
@property (readonly) NSColor *chosen;
/// Names of marked files, and what went well, is new, needs a look or went wrong.
@property (readonly) NSColor *marked, *good, *info, *warn, *bad;
/// `part` of a colour over the background, for whole lines.
- (NSColor *)mix:(NSColor *)color part:(CGFloat)part;
/// The same under words that are marked: as strong as that, unless the text would become hard to read.
- (NSColor *)mark:(NSColor *)color part:(CGFloat)part;
/// `good`, `info`, `warn` or `bad` for letters: those of macOS are too light for white and its red and blue too dark for black.
- (NSColor *)ink:(NSColor *)color;
/// The rows of a comparison are the background with a fifth of these.
@property (readonly) NSColor *uniqueTint, *newerTint, *differentTint;
/// The ground of sheets and of Settings; nil leaves the one of macOS.
@property (readonly) NSColor *dialog;
/// Text fields and lists that lie on `dialog` or `background`; nil leaves the white or black of macOS.
@property (readonly) NSColor *surface;
/// Quiet text on the coloured rows of a comparison.
@property (readonly) NSColor *dimOnColor;
- (NSColor *)colorForKind:(MGKind)kind;
/// Source code in the text editor.
- (NSColor *)colorForRole:(MGRole)role;
/// The background with a part of another colour in it, as it is drawn now.
- (NSColor *)mix:(NSColor *)color part:(CGFloat)part;
/// The same under words that are marked: as strong as that, unless the text would become hard to read.
- (NSColor *)mark:(NSColor *)color part:(CGFloat)part;
/// The six colours of the lanes in a history, and of people: those of code. The present branch has the first one.
- (NSColor *)lane:(NSUInteger)index;
/// `good`, `info`, `warn` or `bad` for letters: those of macOS are too light for white and its red and blue too dark for black.
- (NSColor *)ink:(NSColor *)color;
+ (NSColor *)colorForTag:(MGTag)tag;

/// For explanations and other text of less weight. Darker than the one of macOS, which is too faint for small letters (3.9 : 1).
@property (class, readonly) NSColor *quiet;
/// YES when the user asked macOS for more contrast. Lines and quiet texts get stronger.
@property (class, readonly) BOOL strong;

/// Interface font in the size chosen in Settings; `digits` keeps columns of numbers aligned.
+ (NSFont *)font;
+ (NSFont *)digits;
/// The letters of Git beside the names.
+ (NSFont *)signs;
+ (CGFloat)rowHeight;
@end

/// The colour of the theme for words: dark or light enough to read on `ground` (4.5 : 1).
NSColor *MGReadable(NSColor *color, NSColor *ground);
