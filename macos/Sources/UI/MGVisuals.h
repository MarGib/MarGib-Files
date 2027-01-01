// The drawn and animated parts of the window: progress, speed, disk space and the path.
#import <Cocoa/Cocoa.h>
#import "MGUI.h"

@class MGGitPill;

/// NO when the user asked macOS for less motion.
BOOL MGMotion(void);
/// A slightly lighter neighbour of the accent; both make the gradients.
NSColor *MGCompanion(NSColor *accent);
/// The accent made vivid for thin symbols: lighter on a dark background, darker on a light one, never below 3 : 1.
NSColor *MGVivid(NSColor *accent, BOOL dark);
/// Relative luminance as in WCAG, 0 to 1, of a colour in sRGB.
double MGLuminance(NSColor *c);
/// A symbol in the vivid colour of the theme, with room for the light around it.
NSImage *MGNeon(NSImage *symbol, CGFloat points, NSColor *color);

typedef NS_ENUM(NSInteger, MGProgressLook) { MGProgressActive, MGProgressResting, MGProgressSuccess, MGProgressFailure };

/// A glowing bar with light running through it. Core Animation moves it, so it costs the processor almost nothing.
@interface MGProgressBar : NSView
/// 0...1, or negative while the end is not known.
@property (nonatomic) double fraction;
@property (nonatomic) MGProgressLook look;
@end

/// The speed of the last seconds as a small graph.
@interface MGSpeedGraph : NSView
- (void)add:(double)value;
@end

/// How full a disk is.
@interface MGGauge : NSView
@property (nonatomic) double fraction;
@end

/// Takes what it can use of a space and returns how wide it is.
@protocol MGFits <NSObject>
- (CGFloat)fit:(CGFloat)space;
@end

/// The folders of a path as buttons. Names are never cut in half: when space is short, the first folders move
/// into a "…" menu. Only a single name wider than the whole bar is shortened.
@interface MGPathBar : NSView
@property (nonatomic, copy) NSArray<NSString *> *titles;
/// Symbols by index of the title, for the disk, the home folder and so on.
@property (nonatomic, copy) NSDictionary<NSNumber *, NSString *> *symbols;
/// Names that stand out: files that are open like folders.
@property (nonatomic, copy) NSIndexSet *files;
@property (copy) void (^clicked)(NSUInteger index);
/// A click beside the names of the folders.
@property (copy) MGBlock emptyClicked;
/// Shows both new values.
- (void)update;
/// Stands right behind the last name. Folders at the beginning make room for it.
@property (nonatomic) NSView<MGFits> *pill;
/// Stands at the end of the bar. It is left out when the last name would have to be shortened for it.
@property (nonatomic) NSView *tail;
@end

/// A path in a dialog. Leaves out whole folders at the beginning instead of cutting letters; the tooltip has all of it.
@interface MGPathLabel : NSTextField
+ (instancetype)path:(NSString *)path prefix:(NSString *)prefix;
/// Only as wide as its path, so that something else can stand right after it.
+ (instancetype)tight:(NSString *)path;
@property (nonatomic, copy) NSString *path;
@end

/// A symbol on a coloured tile, the sign of a dialog.
@interface MGTile : NSView
+ (instancetype)symbol:(NSString *)symbol;
@end

/// Paints its ground in the colour of the theme, arrow included, and moves through its commands with the arrow keys.
@interface MGPopCard : NSView
@property NSArray<NSView *> *stops;
/// To the next one that is not grey.
- (BOOL)step:(NSInteger)by;
@end
/// Says what an empty list means. Lies over the list and lets clicks through.
/// A ground in a colour of the theme that also follows macOS from light to dark.
@interface MGPlate : NSView
@property (nonatomic) NSColor *color;
+ (instancetype)color:(NSColor *)color radius:(CGFloat)radius;
@end

@interface MGHint : NSView
/// Adds one to the middle of `view`.
+ (instancetype)in:(NSView *)view;
- (void)symbol:(NSString *)symbol text:(NSString *)text;
@end

/// Every theme as a small picture of the window.
@interface MGThemePicker : NSStackView
@property (nonatomic, copy) NSString *selected;
@property (readonly) NSArray<NSButton *> *tiles;   // in the order of the names
@property (copy) void (^changed)(NSString *name);
@end
