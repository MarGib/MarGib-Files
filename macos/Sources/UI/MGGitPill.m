#import "MGGitPill.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

enum { Height = 24, Edge = 8, Gap = 6, LeastLetters = 8, WidestName = 190 };

@implementation MGGitPill {
    NSString *_name, *_quiet, *_place, *_tip, *_sign, *_mark;   // `_mark` asks for attention in place of the numbers
    NSInteger _changes, _ahead, _behind;
    BOOL _hover, _showsQuiet, _showsPlace, _isLarge, _isArchive;
    CGFloat _nameWidth;                          // 0 without a name
}

+ (NSString *)serverOf:(MGGitAddress *)address {
    switch (address.kind) {
        case MGGitServerGitHub: return L(@"on GitHub");
        case MGGitServerOther: return [NSString stringWithFormat:L(@"on the server %@"), address.name];
        case MGGitServerFolder: return L(@"in a folder on a disk");
        default: return L(@"only on this Mac");
    }
}
+ (NSString *)symbolOf:(MGGitAddress *)address {
    return address.kind == MGGitServerFolder ? @"externaldrive" : address.kind == MGGitServerNone ? @"laptopcomputer" : @"cloud";
}
+ (NSString *)askedText:(NSDate *)when {
    if (!when) return L(@"The server was not checked yet");
    if (-when.timeIntervalSinceNow < 60) return L(@"The server was checked just now");
    static NSRelativeDateTimeFormatter *words;
    static NSString *language;
    if (!words || ![language isEqualToString:MGLanguage.current]) {
        words = [NSRelativeDateTimeFormatter new];
        words.locale = [NSLocale localeWithLocaleIdentifier:language = MGLanguage.current];
    }
    return [NSString stringWithFormat:L(@"The server was checked %@"), [words localizedStringForDate:when relativeToDate:NSDate.date]];
}

+ (NSString *)wordFor:(MGSign)sign {
    switch (sign) {
        case MGSignInside: return L(@"has changes inside");
        case MGSignDeleted: return L(@"deleted|git");
        case MGSignChanged: return L(@"changed|git");
        case MGSignNew: return L(@"new|git");
        case MGSignRenamed: return L(@"renamed|git");
        case MGSignConflict: return L(@"in conflict|git");
        default: return nil;
    }
}
+ (NSColor *)colorFor:(MGSign)sign {
    MGTheme *theme = MGTheme.current;
    return [theme ink:sign == MGSignNew ? theme.good : sign == MGSignRenamed ? theme.info : sign == MGSignConflict || sign == MGSignDeleted ? theme.bad : theme.warn];
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.title = @"";
    self.bordered = NO;
    self.refusesFirstResponder = YES;
    self.hidden = YES;
    return self;
}

- (void)setOpen:(BOOL)open { _open = open; self.toolTip = open ? nil : _tip; }

- (void)showArchive:(MGArchive *)a {
    self.hidden = !a;
    if (!a) return;
    _isArchive = YES;
    _sign = @"doc.zipper";
    _name = a.format;
    _quiet = [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(a.fileCount)];
    _place = a.encrypted ? @"lock" : nil;
    _mark = a.missing ? @"exclamationmark.triangle" : nil;
    _changes = _ahead = _behind = 0;
    NSMutableArray *lines = [NSMutableArray arrayWithObject:[NSString stringWithFormat:@"%@, %@", _name, _quiet]];
    if (a.missing) [lines addObject:[NSString stringWithFormat:L(@"Part %@ is missing."), a.missing]];
    if (a.encrypted) [lines addObject:L(@"Protected with a password")];
    _tip = [lines componentsJoinedByString:@"\n"];
    self.toolTip = _open ? nil : _tip;
    self.accessibilityLabel = [lines componentsJoinedByString:@", "];
    self.needsDisplay = YES;
}

- (void)show:(MGGitRepo *)repo {
    self.hidden = !repo.look;
    _isArchive = NO;
    _sign = @"arrow.triangle.branch";
    if (self.hidden) return;
    MGGitLook *look = repo.look;
    MGGitStatus *status = repo.status;
    NSInteger reason = [repo.problem.domain isEqualToString:MGGitDomain] ? repo.problem.code : 0;
    _name = repo.branch ?: @"";
    _changes = status.changes.count;
    _ahead = MAX(0, status.ahead);
    _behind = MAX(0, status.behind);
    _isLarge = status.isPartial;
    _quiet = _isLarge ? L(@"large repository") : status && !_changes ? L(@"no changes") : nil;
    _place = [MGGitPill symbolOf:look.address];
    _mark = reason == MGGitNotTrusted ? @"exclamationmark.shield" : reason == MGGitNotOwner ? @"lock" : nil;

    if (MGGitRepo.isMissing) {   // one click tells how to get it
        _name = L(@"Git is not installed|short");
        _changes = _ahead = _behind = 0;
        _quiet = nil;
        _mark = nil;
        _place = @"arrow.down.circle";
        _tip = L(@"This folder is a Git repository. To show branches and changes, the program Git is needed. It is free.");
        self.toolTip = _open ? nil : _tip;
        self.accessibilityLabel = [NSString stringWithFormat:@"%@. %@", _name, _tip];
        self.needsDisplay = YES;
        return;
    }

    NSMutableArray *lines = [NSMutableArray arrayWithObject:[NSString stringWithFormat:look.isDetached ? L(@"Commit %@, on no branch") : L(@"Branch %@"), _name]];
    if (_isLarge) [lines addObject:L(@"A large repository. Only this folder was looked at.")];
    else if (status) [lines addObject:_changes ? [NSString stringWithFormat:L(@"Changed files: %lu"), (unsigned long)_changes] : L(@"no changes")];
    if (_ahead) [lines addObject:[NSString stringWithFormat:L(@"Commits to send: %lu"), (unsigned long)_ahead]];
    if (_behind) [lines addObject:[NSString stringWithFormat:L(@"Commits to pull: %lu"), (unsigned long)_behind]];
    if (reason == MGGitNotTrusted) [lines addObject:L(@"Git waits until you trust this repository.")];
    if (reason == MGGitNotOwner) [lines addObject:L(@"The folder belongs to another user.")];
    NSString *server = [MGGitPill serverOf:look.address];
    [lines addObject:look.address.kind == MGGitServerGitHub ? [NSString stringWithFormat:@"%@: %@", @"GitHub", look.address.name] : server];
    if (look.address.kind != MGGitServerNone) [lines addObject:[MGGitPill askedText:look.lastFetch]];
    _tip = [lines componentsJoinedByString:@"\n"];
    self.toolTip = _open ? nil : _tip;
    self.accessibilityLabel = [@"Git: " stringByAppendingString:[lines componentsJoinedByString:@", "]];
    self.needsDisplay = YES;
}

#pragma mark Size

static NSDictionary *Letters(NSFontWeight weight, NSColor *color) {
    static NSMutableParagraphStyle *middle;
    if (!middle) { middle = [NSMutableParagraphStyle new]; middle.lineBreakMode = NSLineBreakByTruncatingMiddle; }
    return @{ NSFontAttributeName: [NSFont monospacedDigitSystemFontOfSize:12 weight:weight], NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: middle };
}
static CGFloat Width(NSString *text, NSFontWeight weight) { return ceil([text sizeWithAttributes:Letters(weight, NSColor.blackColor)].width) + 1; }

/// The numbers, in the order in which they stand.
- (NSArray<NSString *> *)numbers {
    NSMutableArray *all = [NSMutableArray array];
    if (_changes) [all addObject:_isLarge ? @"●" : [@"● " stringByAppendingString:MGFormatCount(_changes)]];
    if (_ahead) [all addObject:[@"↑" stringByAppendingString:MGFormatCount(_ahead)]];
    if (_behind) [all addObject:[@"↓" stringByAppendingString:MGFormatCount(_behind)]];
    return all;
}

enum { IconWidth = 14, PlaceWidth = 27 };

- (CGFloat)fit:(CGFloat)space {
    CGFloat fixed = 2 * Edge + IconWidth;
    for (NSString *text in self.numbers) fixed += Gap + Width(text, NSFontWeightSemibold);
    if (_mark) fixed += Gap + IconWidth;
    CGFloat whole = MIN(WidestName, Width(_name, NSFontWeightSemibold)), least = _name.length <= LeastLetters ? whole
        : MIN(whole, Width([[_name substringToIndex:LeastLetters - 1] stringByAppendingString:@"…"], NSFontWeightSemibold));
    CGFloat quiet = _quiet ? Gap + Width(_quiet, NSFontWeightRegular) : 0;
    BOOL named = _name.length > 0;
    CGFloat name = named ? Gap - 1 : 0, place = _place ? PlaceWidth : 0;
    if (!named) whole = least = 0;
    _showsQuiet = fixed + name + whole + quiet + place <= space;
    _showsPlace = _place && fixed + name + least + place <= space;
    CGFloat rest = space - fixed - name - (_showsQuiet ? quiet : 0) - (_showsPlace ? place : 0);
    _nameWidth = named && rest >= least ? MIN(whole, floor(rest)) : 0;
    self.needsDisplay = YES;
    if (!_nameWidth && named) return 2 * Edge + IconWidth + (_changes || _mark ? 3 : 0);
    return fixed + name + _nameWidth + (_showsQuiet ? quiet : 0) + (_showsPlace ? place : 0);
}

#pragma mark Drawing

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    for (NSTrackingArea *a in self.trackingAreas.copy) if (a.owner == self) [self removeTrackingArea:a];
    [self addTrackingArea:[[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil]];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }

- (void)draw:(NSString *)symbol at:(CGFloat)x color:(NSColor *)color {
    NSImageSymbolConfiguration *look = [[NSImageSymbolConfiguration configurationWithPointSize:11.5 weight:NSFontWeightSemibold]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[color]]];
    NSImage *image = [MGSymbol(symbol, nil) imageWithSymbolConfiguration:look];
    NSSize size = image.size;
    [image drawInRect:[self backingAlignedRect:NSMakeRect(x + (IconWidth - size.width) / 2, (self.bounds.size.height - size.height) / 2, size.width, size.height) options:NSAlignAllEdgesNearest]
             fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    NSRect all = NSInsetRect(self.bounds, 0.5, 0.5);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:all xRadius:all.size.height / 2 yRadius:all.size.height / 2];
    BOOL busy = _changes || _ahead || _behind || _mark || _isArchive;
    NSColor *tone = busy ? theme.accent : theme.text;
    [[tone colorWithAlphaComponent:(busy ? 0.1 : 0.05) + (self.highlighted ? 0.16 : _hover ? 0.08 : 0)] set];
    [shape fill];
    [[tone colorWithAlphaComponent:busy ? 0.55 : 0.22] set];
    [shape stroke];

    __block CGFloat x = Edge;   // moved on by `write`, which is made before
    [self draw:_sign at:x color:MGVivid(theme.accent, theme.dark)];
    x += IconWidth;
    CGFloat height = ceil([@"0" sizeWithAttributes:Letters(NSFontWeightSemibold, theme.text)].height), y = floor((self.bounds.size.height - height) / 2);
    if (!_nameWidth && _name.length) {   // only the picture fits
        if (!_changes && !_mark) return;
        [_mark ? theme.bad : theme.warn set];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(NSMaxX(self.bounds) - 10, self.flipped ? 4 : self.bounds.size.height - 10, 6, 6)] fill];
        return;
    }
    CGFloat (^write)(NSString *, CGFloat, NSFontWeight, NSColor *) = ^(NSString *text, CGFloat width, NSFontWeight weight, NSColor *color) {
        [text drawInRect:NSMakeRect(x, y, width, height) withAttributes:Letters(weight, color)];
        return width;
    };
    if (_name.length) { x += Gap - 1; x += write(_name, _nameWidth, NSFontWeightSemibold, theme.text); }
    for (NSString *text in self.numbers) { x += Gap; x += write(text, Width(text, NSFontWeightSemibold), NSFontWeightSemibold, [text hasPrefix:@"●"] ? [theme ink:theme.warn] : theme.text); }
    if (_mark) { x += Gap; [self draw:_mark at:x color:[theme ink:theme.warn]]; x += IconWidth; }
    if (_showsQuiet && _quiet) { x += Gap; x += write(_quiet, Width(_quiet, NSFontWeightRegular), NSFontWeightRegular, theme.dim); }
    if (!_showsPlace) return;
    [[tone colorWithAlphaComponent:0.35] set];
    NSRectFillUsingOperation(NSMakeRect(x + Gap, 6, 1, self.bounds.size.height - 12), NSCompositingOperationSourceOver);
    [self draw:_place at:x + 2 * Gap + 1 color:theme.dim];
}
@end
