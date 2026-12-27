#import "NCTheme.h"
#import "NCVisuals.h"
#import "NCLocalization.h"

typedef struct { const char *name; BOOL dark; uint32_t background, stripe, chrome, text, dim, accent; } Preset;

// The first three have no colours of their own.
static const Preset presets[] = {
    { .name = "System" }, { .name = "Light" }, { .name = "Dark", .dark = YES },
    { "Dark Ocean",     YES, 0x0F172A, 0x131D33, 0x0B1222, 0xE2E8F0, 0x8494AD, 0x38BDF8 },
    { "Dracula",        YES, 0x282A36, 0x2D303E, 0x21222C, 0xF8F8F2, 0x8E9AC4, 0xBD93F9 },
    { "Solarized Dark", YES, 0x002B36, 0x04323E, 0x00232C, 0xB4C2C3, 0x8AA0A6, 0x2AA198 },
    { "High Contrast",  YES, 0x000000, 0x0C0C0C, 0x000000, 0xFFFFFF, 0xD0D0D0, 0xFFD60A },
};

static NSColor *RGB(uint32_t v) {
    return [NSColor colorWithSRGBRed:(v >> 16 & 255) / 255.0 green:(v >> 8 & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}

NSColor *NCFade(NSColor *color, CGFloat alpha) {
    if (color.type != NSColorTypeCatalog) return [color colorWithAlphaComponent:alpha];
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        __block NSColor *result;
        [look performAsCurrentDrawingAppearance:^{ result = [color colorWithAlphaComponent:alpha]; }];
        return result;
    }];
}

@implementation NCTheme { NSColor *_kinds[NCKindCount]; }

static NCTheme *current;

+ (NSArray<NSString *> *)names {
    NSMutableArray *names = [NSMutableArray array];
    for (size_t i = 0; i < sizeof presets / sizeof *presets; i++) [names addObject:@(presets[i].name)];
    return names;
}

+ (NSArray<NSString *> *)titles {
    return @[L(@"System|theme"), L(@"Light|theme"), L(@"Dark|theme"), L(@"Dark Ocean"), @"Dracula", @"Solarized Dark", L(@"High Contrast")];
}

+ (NCTheme *)current {
    if (!current) [self use:[NSUserDefaults.standardUserDefaults stringForKey:@"theme"]];
    return current;
}

+ (instancetype)themeNamed:(NSString *)name {
    NSUInteger index = [self.names indexOfObject:name ?: @""];
    return [[self alloc] initWithPreset:&presets[index == NSNotFound ? 0 : index]];
}

+ (void)use:(NSString *)name {
    current = [self themeNamed:name];
    NSApp.appearance = current.appearance;
    if (name) [NSUserDefaults.standardUserDefaults setObject:current.name forKey:@"theme"];
}

- (instancetype)initWithPreset:(const Preset *)p {
    if (!(self = [super init])) return nil;
    BOOL own = p->text != 0;
    _name = @(p->name);
    _appearance = p == presets ? nil : [NSAppearance appearanceNamed:p->dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    _background = own ? RGB(p->background) : NSColor.controlBackgroundColor;
    _stripe = own ? RGB(p->stripe) : NSColor.alternatingContentBackgroundColors.lastObject;
    _chrome = own ? RGB(p->chrome) : NSColor.windowBackgroundColor;
    _text = own ? RGB(p->text) : NSColor.labelColor;
    _dim = own ? NCTheme.strong ? [RGB(p->dim) blendedColorWithFraction:0.9 ofColor:RGB(p->text)] : RGB(p->dim) : NCTheme.quiet;
    _accent = own ? RGB(p->accent) : NSColor.controlAccentColor;
    _border = NCTheme.strong ? NCFade(_dim, 0.8) : own ? [_dim colorWithAlphaComponent:0.3] : NSColor.separatorColor;
    for (int i = 0; i < NCKindCount; i++) _kinds[i] = _text;
    _kinds[NCKindParent] = _dim;
    _kinds[NCKindApp] = NSColor.systemBrownColor;
    _kinds[NCKindImage] = NSColor.systemPurpleColor;
    _kinds[NCKindPDF] = NSColor.systemRedColor;
    _kinds[NCKindSheet] = NSColor.systemGreenColor;
    _kinds[NCKindArchive] = NSColor.systemOrangeColor;
    _kinds[NCKindAudio] = NSColor.systemPinkColor;
    _kinds[NCKindVideo] = NSColor.systemTealColor;
    _kinds[NCKindCode] = NSColor.systemBlueColor;
    return self;
}

- (NSColor *)selection:(NSColor **)letters {
    static NSColor *last, *result, *over;   // the same for every row
    NSColor *accent = [_accent colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (![accent isEqual:last]) {
        last = result = accent;
        // Yellow, cyan and violet carry dark letters. The others get dark enough for white ones, also for dates in a lighter tone.
        over = NCLuminance(accent) > 0.35 ? NSColor.blackColor : NSColor.whiteColor;
        if (over == NSColor.whiteColor) for (int i = 0; i < 30 && NCLuminance(result) > 0.145; i++)
            result = [[result blendedColorWithFraction:0.03 ofColor:NSColor.blackColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    }
    if (letters) *letters = over;
    return result;
}

- (NSColor *)dimOnColor {
    // The themes with colours of their own are dark; Solarized has a text too soft for a coloured row.
    return _text.type == NSColorTypeCatalog ? [_text colorWithAlphaComponent:0.8] : [_text blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor];
}

- (NSColor *)colorForKind:(NCKind)kind { return _kinds[kind < NCKindCount ? kind : 0]; }

+ (NSColor *)colorForTag:(NCTag)tag {
    switch (tag) {
        case NCTagRed: return NSColor.systemRedColor;
        case NCTagOrange: return NSColor.systemOrangeColor;
        case NCTagGreen: return NSColor.systemGreenColor;
        case NCTagBlue: return NSColor.systemBlueColor;
        case NCTagPurple: return NSColor.systemPurpleColor;
        case NCTagNone: return nil;
    }
    return NSColor.systemGrayColor;   // Finder also has yellow and grey
}

+ (BOOL)strong {
    return NSWorkspace.sharedWorkspace.accessibilityDisplayShouldIncreaseContrast || [NSUserDefaults.standardUserDefaults boolForKey:@"strongContrast"];
}

+ (NSColor *)quiet {
    static NSColor *quiet;
    if (!quiet) quiet = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        BOOL dark = [[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
        return [NSColor colorWithWhite:dark ? 1 : 0 alpha:self.strong ? 0.75 : 0.63];
    }];
    return quiet;
}

+ (CGFloat)size { return MIN(MAX([NSUserDefaults.standardUserDefaults doubleForKey:@"fontSize"], 10), 20); }
+ (NSFont *)font { return [NSFont systemFontOfSize:self.size]; }
+ (NSFont *)digits { return [NSFont monospacedDigitSystemFontOfSize:self.size - 1 weight:NSFontWeightRegular]; }
+ (CGFloat)rowHeight { return ceil(self.size * 2); }
@end
