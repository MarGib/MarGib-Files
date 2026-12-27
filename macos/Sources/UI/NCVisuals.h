// The drawn and animated parts of the window: progress, speed, disk space and the path.
#import <Cocoa/Cocoa.h>
#import "NCUI.h"

/// NO when the user asked macOS for less motion.
BOOL NCMotion(void);
/// A slightly lighter neighbour of the accent; both make the gradients.
NSColor *NCCompanion(NSColor *accent);
/// The accent made vivid for thin symbols: lighter on a dark background, darker on a light one, never below 3 : 1.
NSColor *NCVivid(NSColor *accent, BOOL dark);
/// Relative luminance as in WCAG, 0 to 1, of a colour in sRGB.
double NCLuminance(NSColor *c);
/// A symbol in the vivid colour of the theme, with room for the light around it.
NSImage *NCNeon(NSImage *symbol, CGFloat points, NSColor *color);

typedef NS_ENUM(NSInteger, NCProgressLook) { NCProgressActive, NCProgressResting, NCProgressSuccess, NCProgressFailure };

/// A glowing bar with light running through it. Core Animation moves it, so it costs the processor almost nothing.
@interface NCProgressBar : NSView
/// 0...1, or negative while the end is not known.
@property (nonatomic) double fraction;
@property (nonatomic) NCProgressLook look;
@end

/// The speed of the last seconds as a small graph.
@interface NCSpeedGraph : NSView
- (void)add:(double)value;
@end

/// How full a disk is.
@interface NCGauge : NSView
@property (nonatomic) double fraction;
@end

/// The folders of a path as buttons. Names are never cut in half: when space is short, the first folders move
/// into a "…" menu. Only a single name wider than the whole bar is shortened.
@interface NCPathBar : NSView
@property (nonatomic, copy) NSArray<NSString *> *titles;
/// Symbols by index of the title, for the disk, the home folder and so on.
@property (nonatomic, copy) NSDictionary<NSNumber *, NSString *> *symbols;
@property (copy) void (^clicked)(NSUInteger index);
@property (copy) void (^doubleClicked)(void);
/// Shows both new values.
- (void)update;
@end

/// A path in a dialog. Leaves out whole folders at the beginning instead of cutting letters; the tooltip has all of it.
@interface NCPathLabel : NSTextField
+ (instancetype)path:(NSString *)path prefix:(NSString *)prefix;
@end

/// A symbol on a coloured tile, the sign of a dialog.
@interface NCTile : NSView
+ (instancetype)symbol:(NSString *)symbol;
@end

/// Says what an empty list means. Lies over the list and lets clicks through.
@interface NCHint : NSView
/// Adds one to the middle of `view`.
+ (instancetype)in:(NSView *)view;
- (void)symbol:(NSString *)symbol text:(NSString *)text;
@end

/// Every theme as a small picture of the window.
@interface NCThemePicker : NSStackView
@property (nonatomic, copy) NSString *selected;
@property (copy) void (^changed)(NSString *name);
@end
