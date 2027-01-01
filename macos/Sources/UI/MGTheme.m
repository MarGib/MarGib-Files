#import "MGTheme.h"
#import "MGVisuals.h"
#import "MGLocalization.h"

typedef struct {
    const char *name;
    BOOL dark;
    uint32_t background, stripe, chrome, text, dim, accent;
    uint32_t surface;
    // Only in the themes with a full set of colours of their own. The others take the ones of macOS.
    uint32_t selection, marked, good, info, warn, bad, kinds[MGKindCount];
} Preset;

// The light ones first, then the dark ones, and one between the two. System, Light and Dark have no colours of their own.
// The colours are the same on Windows. Every text has at least 4.5 : 1 on every ground it meets, names of files 7 : 1.
static const Preset presets[] = {
    { .name = "System" }, { .name = "Light" },
    { "Samurai", NO, 0xC9CDD2, 0xC1C6CC, 0xB5BBC3, 0x141C2C, 0x37415A, 0x8C1C24, 0xBBC1C8, 0x22355C, 0x763900, 0x225238, 0x22437A, 0x6A400A, 0x8C1C24,
      { [MGKindApp] = 0x5A4630, [MGKindImage] = 0x573868, [MGKindPDF] = 0x8E1B24, [MGKindSheet] = 0x225238, [MGKindArchive] = 0x6A400A, [MGKindAudio] = 0x7D2C54,
        [MGKindVideo] = 0x1A515D, [MGKindCode] = 0x2B3F86, [MGKindDocument] = 0x22437A, [MGKindText] = 0x434A57, [MGKindOther] = 0x434A57 } },
    { "Bamboo", NO, 0xC9CDD2, 0xC1C6CC, 0xB5BBC3, 0x14211C, 0x36483F, 0x1D5436, 0xBBC1C8, 0x1F4D35, 0x763900, 0x1D5436, 0x22437A, 0x65430C, 0x862923,
      { [MGKindApp] = 0x56482B, [MGKindImage] = 0x4F3E69, [MGKindPDF] = 0x862923, [MGKindSheet] = 0x365111, [MGKindArchive] = 0x65430C, [MGKindAudio] = 0x74334F,
        [MGKindVideo] = 0x145154, [MGKindCode] = 0x2A4580, [MGKindDocument] = 0x22437A, [MGKindText] = 0x434C48, [MGKindOther] = 0x434C48 } },
    { "Sakura", NO, 0xF6E8EC, 0xF0DEE4, 0xE7CFD8, 0x3A1A2C, 0x6C475B, 0xA33057, 0xEBD5DD, 0x7B2B50, 0x94410A, 0x2D6546, 0x35568F, 0x8A4B0C, 0xA3222E,
      { [MGKindApp] = 0x74503A, [MGKindImage] = 0x7A3B92, [MGKindPDF] = 0xA3222E, [MGKindSheet] = 0x2D6546, [MGKindArchive] = 0x8A4B0C, [MGKindAudio] = 0xA12D66,
        [MGKindVideo] = 0x1D646E, [MGKindCode] = 0x54489C, [MGKindDocument] = 0x35568F, [MGKindText] = 0x675760, [MGKindOther] = 0x675760 } },
    { "Sepia", NO, 0xF5F1E7, 0xEDE8DB, 0xE2DBCB, 0x1F1D19, 0x5C574C, 0x9D4629, 0xE6E0D1, 0x9C4526, 0x8A4A00, 0x46632F, 0x3A5A78, 0x7E500C, 0x98291F,
      { [MGKindApp] = 0x6B5540, [MGKindImage] = 0x74476B, [MGKindPDF] = 0x98291F, [MGKindSheet] = 0x46632F, [MGKindArchive] = 0x7E500C, [MGKindAudio] = 0x8F3B52,
        [MGKindVideo] = 0x2A6260, [MGKindCode] = 0x47558A, [MGKindDocument] = 0x3A5A78, [MGKindText] = 0x5F5A4F, [MGKindOther] = 0x5F5A4F } },
    { "Fjord", NO, 0xE7EFF5, 0xDCE7EF, 0xC9D8E4, 0x10273A, 0x41566A, 0x17608C, 0xD2DFE9, 0x1B4B6E, 0x8A4600, 0x1E6650, 0x1D5796, 0x7C4E08, 0x9C2A34,
      { [MGKindApp] = 0x5E5140, [MGKindImage] = 0x64468F, [MGKindPDF] = 0x9C2A34, [MGKindSheet] = 0x1E6650, [MGKindArchive] = 0x7C4E08, [MGKindAudio] = 0x8B3568,
        [MGKindVideo] = 0x0E6672, [MGKindCode] = 0x3A4DA0, [MGKindDocument] = 0x1D5796, [MGKindText] = 0x4E5C69, [MGKindOther] = 0x4E5C69 } },
    { "Lavender", NO, 0xF1ECFA, 0xE8E1F5, 0xDACFEC, 0x271B44, 0x584A7A, 0x6A42B8, 0xDFD6F0, 0x523399, 0x8E4204, 0x276446, 0x3454A6, 0x824A0C, 0x9E2647,
      { [MGKindApp] = 0x6A4B45, [MGKindImage] = 0x8A2F96, [MGKindPDF] = 0x9E2647, [MGKindSheet] = 0x276446, [MGKindArchive] = 0x824A0C, [MGKindAudio] = 0x9D2B6F,
        [MGKindVideo] = 0x1A6076, [MGKindCode] = 0x454CAE, [MGKindDocument] = 0x3454A6, [MGKindText] = 0x5D5670, [MGKindOther] = 0x5D5670 } },
    { .name = "Dark", .dark = YES },
    { "Dark Ocean",     YES, 0x0F172A, 0x131D33, 0x0B1222, 0xE2E8F0, 0x8494AD, 0x38BDF8, 0x0A1020 },
    { "Dracula",        YES, 0x282A36, 0x2D303E, 0x21222C, 0xF8F8F2, 0x8E9AC4, 0xBD93F9, 0x1F2029 },
    { "Solarized Dark", YES, 0x002B36, 0x04323E, 0x00232C, 0xB4C2C3, 0x8AA0A6, 0x2AA198, 0x00212A },
    { "High Contrast",  YES, 0x000000, 0x0C0C0C, 0x000000, 0xFFFFFF, 0xD0D0D0, 0xFFD60A, 0x161616 },
    { "Matrix", YES, 0x030B06, 0x07150B, 0x010502, 0x6DF58C, 0x48B867, 0x00FF41, 0x0C2112, 0x00B43C, 0xFFD54A, 0x00FF41, 0x5CC8FF, 0xFFB52E, 0xFF7A6B,
      { [MGKindApp] = 0xB6E36A, [MGKindImage] = 0x7DF0C0, [MGKindPDF] = 0xFF8F7A, [MGKindSheet] = 0x3DDC6A, [MGKindArchive] = 0xD8E04A, [MGKindAudio] = 0x9CF59C,
        [MGKindVideo] = 0x3FE0C8, [MGKindCode] = 0x00FF9C, [MGKindDocument] = 0x7CE0A0, [MGKindText] = 0x5FB878, [MGKindOther] = 0x5FB878 } },
    { "Orange", YES, 0x0D0703, 0x170D06, 0x060301, 0xFFB866, 0xCF8947, 0xFF8A1F, 0x23140A, 0xEE7F1C, 0xFFFFFF, 0x9BD45A, 0x6FC3FF, 0xFFC23D, 0xFF7466,
      { [MGKindApp] = 0xD9A679, [MGKindImage] = 0xFF9E80, [MGKindPDF] = 0xFF7466, [MGKindSheet] = 0xC6C94F, [MGKindArchive] = 0xFFC23D, [MGKindAudio] = 0xFF9A9A,
        [MGKindVideo] = 0xE8C08A, [MGKindCode] = 0xFFA64D, [MGKindDocument] = 0xFFCB8F, [MGKindText] = 0xB98F69, [MGKindOther] = 0xB98F69 } },
    { "Sahara", NO, 0xD8B992, 0xD0B088, 0xCAA980, 0x251A10, 0x483420, 0x0C464E, 0xE2CAA8, 0x0E4A52, 0x6E2A08, 0x2D481A, 0x253E76, 0x5C3A06, 0x7A2030,
      { [MGKindApp] = 0x523A1E, [MGKindImage] = 0x5A2C58, [MGKindPDF] = 0x7A2030, [MGKindSheet] = 0x2F4C1C, [MGKindArchive] = 0x5F3A05, [MGKindAudio] = 0x74264A,
        [MGKindVideo] = 0x0E4D48, [MGKindCode] = 0x34357E, [MGKindDocument] = 0x26407A, [MGKindText] = 0x443F34, [MGKindOther] = 0x443F34 } },
};

// Source code: keyword, string, number, type, function, error. Also the same on Windows and Linux. System takes Light or Dark.
static const struct { const char *name; uint32_t colors[6]; } codes[] = {
    { "Light", { 0x9B2393, 0x1C6B2E, 0x9A4A00, 0x1F5FB4, 0x4A4AA8, 0xB3261E } },
    { "Samurai", { 0x8C1C24, 0x225238, 0x6A400A, 0x573868, 0x2B3F86, 0x7D2C54 } },
    { "Bamboo", { 0x1D5436, 0x56482B, 0x763900, 0x22437A, 0x4F3E69, 0x862923 } },
    { "Sakura", { 0xA33057, 0x2D6546, 0x74503A, 0x35568F, 0x54489C, 0x94410A } },
    { "Sepia", { 0x9D4629, 0x46632F, 0x7E500C, 0x2A6260, 0x47558A, 0x8F3B52 } },
    { "Fjord", { 0x17608C, 0x1E6650, 0x7C4E08, 0x64468F, 0x3A4DA0, 0x9C2A34 } },
    { "Lavender", { 0x6A42B8, 0x276446, 0x824A0C, 0x1A6076, 0x454CAE, 0x9E2647 } },
    { "Dark", { 0xFF7AB2, 0x7FD88F, 0xFFB55A, 0x6CC7F5, 0xB9A5FF, 0xFF8A80 } },
    { "Dark Ocean", { 0x38BDF8, 0x7EE2A8, 0xFBBF6B, 0xC4B5FD, 0xF9A8D4, 0xFF8F8F } },
    { "Dracula", { 0xFF79C6, 0xF1FA8C, 0xBD93F9, 0x8BE9FD, 0x50FA7B, 0xFF8A8A } },
    { "Solarized Dark", { 0xA5B825, 0x3FBFB2, 0xE08A5A, 0x5FB0E8, 0xD9A92B, 0xF0837F } },
    { "High Contrast", { 0xFFD60A, 0x5CFF7A, 0xFFA94D, 0x6FD3FF, 0xE0A6FF, 0xFF8A80 } },
    { "Matrix", { 0x00FF41, 0xB6E36A, 0xFFB52E, 0x5CC8FF, 0x7CE0A0, 0xFF7A6B } },
    { "Orange", { 0xFF8A1F, 0x9BD45A, 0xC6C94F, 0x6FC3FF, 0xFF9E80, 0xFF7466 } },
    { "Sahara", { 0x0C464E, 0x2D481A, 0x6E2A08, 0x253E76, 0x5A2C58, 0x7A2030 } },
};

static NSColor *RGB(uint32_t v) {
    return [NSColor colorWithSRGBRed:(v >> 16 & 255) / 255.0 green:(v >> 8 & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1];
}

NSColor *MGFade(NSColor *color, CGFloat alpha) {
    if (color.type != NSColorTypeCatalog) return [color colorWithAlphaComponent:alpha];
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        __block NSColor *result;
        [look performAsCurrentDrawingAppearance:^{ result = [color colorWithAlphaComponent:alpha]; }];
        return result;
    }];
}

@implementation MGTheme { NSColor *_kinds[MGKindCount], *_selection; }

static MGTheme *current;

+ (NSArray<NSString *> *)names {
    NSMutableArray *names = [NSMutableArray array];
    for (size_t i = 0; i < sizeof presets / sizeof *presets; i++) [names addObject:@(presets[i].name)];
    return names;
}

+ (NSArray<NSString *> *)titles {
    return @[L(@"Like the system"), L(@"Light|theme"), L(@"Samurai"), L(@"Bamboo"), L(@"Sakura"), L(@"Sepia"), L(@"Fjord"), L(@"Lavender"),
             L(@"Dark|theme"), L(@"Dark Ocean"), @"Dracula", @"Solarized Dark", L(@"High Contrast"), @"Matrix", @"Orange", L(@"Sahara")];
}

+ (MGTheme *)current {
    if (!current) [self use:[NSUserDefaults.standardUserDefaults stringForKey:@"theme"]];
    return current;
}

+ (instancetype)themeNamed:(NSString *)name {
    NSUInteger index = [self.names indexOfObject:name ?: @""];
    return [[self alloc] initWithPreset:&presets[index == NSNotFound ? 0 : index]];
}

+ (instancetype)themeOfPage:(MGPaper)p {
    if (!p.bar) return [self themeNamed:@"Light"];
    Preset own = { .name = "", .dark = p.isDark, .background = p.back, .stripe = p.bar, .chrome = p.bar, .text = p.text, .dim = p.dim, .accent = p.link, .surface = p.field };
    MGTheme *t = [[self alloc] initWithPreset:&own];
    t->_chosen = t.accent;
    for (int i = 0; i < 40 && MGLuminance([t->_chosen colorUsingColorSpace:NSColorSpace.sRGBColorSpace]) > 0.15; i++) t->_chosen = [t->_chosen blendedColorWithFraction:0.04 ofColor:NSColor.blackColor];
    return t;
}
+ (MGTheme *)of:(NSWindow *)window {
    id owner = window.windowController;
    return [owner conformsToProtocol:@protocol(MGThemed)] ? [(id<MGThemed>)owner theme] : self.current;
}

+ (void)use:(NSString *)name {
    current = [self themeNamed:name];
    NSApp.appearance = current.appearance;
    if (!name) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:current.name forKey:@"theme"];
    if (current.appearance) [d setObject:current.name forKey:current.dark ? @"darkTheme" : @"lightTheme"];   // for the way back
}

- (instancetype)initWithPreset:(const Preset *)p {
    if (!(self = [super init])) return nil;
    BOOL own = p->text != 0;
    _name = @(p->name);
    _dark = p->dark;
    _appearance = p == presets ? nil : [NSAppearance appearanceNamed:p->dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua];
    _background = own ? RGB(p->background) : NSColor.controlBackgroundColor;
    _stripe = own ? RGB(p->stripe) : NSColor.alternatingContentBackgroundColors.lastObject;
    _chrome = own ? RGB(p->chrome) : NSColor.windowBackgroundColor;
    _text = own ? RGB(p->text) : NSColor.labelColor;
    _dim = own ? MGTheme.strong ? [RGB(p->dim) blendedColorWithFraction:0.9 ofColor:RGB(p->text)] : RGB(p->dim) : MGTheme.quiet;
    _accent = own ? RGB(p->accent) : NSColor.controlAccentColor;
    _border = MGTheme.strong ? MGFade(_dim, 0.8) : own ? [_dim colorWithAlphaComponent:0.3] : NSColor.separatorColor;
    for (int i = 0; i < MGKindCount; i++) _kinds[i] = _text;
    _kinds[MGKindParent] = _dim;
    _kinds[MGKindApp] = NSColor.systemBrownColor;
    _kinds[MGKindImage] = NSColor.systemPurpleColor;
    _kinds[MGKindPDF] = NSColor.systemRedColor;
    _kinds[MGKindSheet] = NSColor.systemGreenColor;
    _kinds[MGKindArchive] = NSColor.systemOrangeColor;
    _kinds[MGKindAudio] = NSColor.systemPinkColor;
    _kinds[MGKindVideo] = NSColor.systemTealColor;
    _kinds[MGKindCode] = NSColor.systemIndigoColor;
    _kinds[MGKindDocument] = NSColor.systemBlueColor;
    _kinds[MGKindText] = _kinds[MGKindOther] = [NSColor colorWithSRGBRed:0.5 green:0.54 blue:0.6 alpha:1];
    _good = NSColor.systemGreenColor;
    _info = NSColor.systemBlueColor;
    _warn = NSColor.systemOrangeColor;
    _bad = NSColor.systemRedColor;
    _marked = p->dark ? NSColor.systemOrangeColor : [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        BOOL dark = [[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
        return dark ? NSColor.systemOrangeColor : RGB(0xA34700);   // orange letters on white cannot be read
    }];
    if (p->selection) {
        for (int i = 0; i < MGKindCount; i++) if (p->kinds[i]) _kinds[i] = RGB(p->kinds[i]);
        _selection = RGB(p->selection);
        _marked = RGB(p->marked);
        _good = RGB(p->good);
        _info = RGB(p->info);
        _warn = RGB(p->warn);
        _bad = RGB(p->bad);
    }
    if (own) {
        _dialog = _background;
        _surface = RGB(p->surface);
    }
    // Deep colours would only make a light row grey, the bright ones of macOS keep it clear.
    _uniqueTint = p->dark ? _good : p->selection ? RGB(0x34C759) : NSColor.systemGreenColor;
    _newerTint = p->dark ? _info : p->selection ? RGB(0x2F7DF6) : NSColor.systemBlueColor;
    _differentTint = p->dark ? _warn : p->selection ? RGB(0xFF9500) : NSColor.systemOrangeColor;
    return self;
}

- (NSColor *)mix:(NSColor *)color part:(CGFloat)part {
    NSColor *ground = [self.background colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    // Channel by channel in sRGB, as on Windows and Linux: blendedColorWithFraction: mixes in a space of its own.
    NSColor *other = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    part *= other.alphaComponent;
    double (^between)(double, double) = ^(double a, double b) { return a + (b - a) * part; };
    return [NSColor colorWithSRGBRed:between(ground.redComponent, other.redComponent) green:between(ground.greenComponent, other.greenComponent) blue:between(ground.blueComponent, other.blueComponent) alpha:1];
}
- (NSColor *)mark:(NSColor *)color part:(CGFloat)part {
    double text = MGLuminance([self.text colorUsingColorSpace:NSColorSpace.sRGBColorSpace]);
    for (;; part -= 0.02) {
        NSColor *mixed = [self mix:color part:part];
        double under = MGLuminance(mixed);
        if (part < 0.12 || (MAX(text, under) + 0.05) / (MIN(text, under) + 0.05) >= 4.6) return mixed;
    }
}
- (NSColor *)lane:(NSUInteger)index {
    static const MGRole roles[] = { MGRoleFunction, MGRoleString, MGRoleType, MGRoleNumber, MGRoleKeyword, MGRoleError };
    return [self colorForRole:roles[index % 6]];
}
- (NSColor *)ink:(NSColor *)color {
    // A little of the text in it: rows of lists are darker than the grounds these colours were chosen for.
    if (_selection) return _dark ? color : [color blendedColorWithFraction:0.15 ofColor:_text];
    int i = color == _good ? 0 : color == _info ? 1 : color == _warn ? 2 : 3;
    static const uint32_t deeps[] = { 0x1B7433, 0x0A58CA, 0xA34700, 0xC0201A }, lights[] = { 0x4CD97B, 0x7DB8FF, 0xFFB340, 0xFF9088 };
    NSColor *deep = RGB(deeps[i]), *light = RGB(lights[i]);
    if (_dark) return light;
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        return [[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua] ? light : deep;
    }];
}

- (NSColor *)colorForRole:(MGRole)role {
    if (role == MGRolePlain) return self.text;
    if (role == MGRoleComment) return self.dim;
    uint32_t light = codes[0].colors[role - MGRoleKeyword], dark = 0, own = 0;
    for (size_t i = 0; i < sizeof codes / sizeof *codes; i++) {
        if (!strcmp(codes[i].name, "Dark")) dark = codes[i].colors[role - MGRoleKeyword];
        if (!strcmp(codes[i].name, _name.UTF8String)) own = codes[i].colors[role - MGRoleKeyword];
    }
    if (own) return RGB(own);
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        return RGB([[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua] ? dark : light);
    }];
}

- (NSColor *)selection:(NSColor **)letters {
    if (_selection) {
        if (letters) *letters = MGLuminance(_selection) > 0.18 ? NSColor.blackColor : NSColor.whiteColor;
        return _selection;
    }
    static NSColor *last, *result, *over;   // the same for every row
    NSColor *accent = [_accent colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    if (![accent isEqual:last]) {
        last = result = accent;
        // Yellow, cyan and violet carry dark letters. The others get dark enough for white ones, also for dates in a lighter tone.
        over = MGLuminance(accent) > 0.35 ? NSColor.blackColor : NSColor.whiteColor;
        if (over == NSColor.whiteColor) for (int i = 0; i < 30 && MGLuminance(result) > 0.145; i++)
            result = [[result blendedColorWithFraction:0.03 ofColor:NSColor.blackColor] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
    }
    if (letters) *letters = over;
    return result;
}

- (NSColor *)dimOnColor {
    if (_selection) return _dark ? [_dim blendedColorWithFraction:0.6 ofColor:_text] : _dim;
    // The other themes with colours of their own are dark; Solarized has a text too soft for a coloured row.
    return _text.type == NSColorTypeCatalog ? [_text colorWithAlphaComponent:0.8] : [_text blendedColorWithFraction:0.35 ofColor:NSColor.whiteColor];
}

- (NSColor *)colorForKind:(MGKind)kind { return _kinds[kind < MGKindCount ? kind : 0]; }

+ (NSColor *)colorForTag:(MGTag)tag {
    NSColor *color = [self finderColor:tag];
    return color && current && !current.dark && current.dialog ? MGVivid(color, NO) : color;
}

+ (NSColor *)finderColor:(MGTag)tag {
    switch (tag) {
        case MGTagRed: return NSColor.systemRedColor;
        case MGTagOrange: return NSColor.systemOrangeColor;
        case MGTagGreen: return NSColor.systemGreenColor;
        case MGTagBlue: return NSColor.systemBlueColor;
        case MGTagPurple: return NSColor.systemPurpleColor;
        case MGTagNone: return nil;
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
+ (NSFont *)signs { return [NSFont systemFontOfSize:self.size - 1 weight:NSFontWeightBold]; }
+ (CGFloat)rowHeight { return ceil(self.size * 2); }
@end

NSColor *MGReadable(NSColor *color, NSColor *ground) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        __block NSColor *result;
        [look performAsCurrentDrawingAppearance:^{
            NSColor *paper = [ground colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            result = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            double back = MGLuminance(paper);
            NSColor *end = back > 0.18 ? NSColor.blackColor : NSColor.whiteColor;
            for (int i = 0; i < 40; i++) {
                double front = MGLuminance(result);
                if ((MAX(front, back) + 0.05) / (MIN(front, back) + 0.05) >= 4.6) break;
                result = [[result blendedColorWithFraction:0.04 ofColor:end] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
            }
        }];
        return result;
    }];
}
