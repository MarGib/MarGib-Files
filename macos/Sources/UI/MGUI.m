#import "MGGit.h"
#import "MGLog.h"
#import "MGSftp.h"
#import "MGUI.h"
#import "MGVisuals.h"
#import "MGLocalization.h"

@implementation MGButton
+ (instancetype)title:(NSString *)title run:(MGBlock)block {
    MGButton *b = [self new];
    b.title = title;
    b.bezelStyle = NSBezelStyleRounded;
    [b setBlock:block];
    return b;
}

+ (instancetype)symbol:(NSString *)symbol tip:(NSString *)tip run:(MGBlock)block {
    MGButton *b = [self title:@"" run:block];
    b.image = MGSymbol(symbol, tip);
    b.imagePosition = NSImageOnly;
    b.bezelStyle = NSBezelStyleAccessoryBarAction;
    b.bordered = NO;
    b.contentTintColor = MGTheme.current.dim;
    b.toolTip = tip;
    b.refusesFirstResponder = YES;
    [b.widthAnchor constraintGreaterThanOrEqualToConstant:22].active = YES;
    return b;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) { self.target = self; self.action = @selector(run:); }
    return self;
}

- (void)run:(id)sender { MGBlock block = self.block; if (block) block(); }
@end

@implementation MGFieldWatcher
- (void)controlTextDidChange:(NSNotification *)n { self.changed(); }
- (void)toggled:(id)sender { self.changed(); }
@end

@implementation MGHoverButton { NSTrackingArea *_pointer; BOOL _hover; }
+ (instancetype)title:(NSString *)title run:(MGBlock)block {
    MGHoverButton *b = [super title:title run:block];
    b.bordered = NO;
    return b;
}
- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (_pointer) return;
    _pointer = [[NSTrackingArea alloc] initWithRect:NSZeroRect options:NSTrackingMouseEnteredAndExited | NSTrackingActiveInKeyWindow | NSTrackingInVisibleRect owner:self userInfo:nil];
    [self addTrackingArea:_pointer];
}
- (void)mouseEntered:(NSEvent *)e { _hover = YES; self.needsDisplay = YES; }
- (void)mouseExited:(NSEvent *)e { _hover = NO; self.needsDisplay = YES; }
- (void)drawHover {
    if (!self.enabled || !(_hover || self.highlighted)) return;
    [[[MGTheme of:self.window].accent colorWithAlphaComponent:self.highlighted ? 0.35 : 0.16] set];
    [[NSBezierPath bezierPathWithRoundedRect:self.hoverRect xRadius:8 yRadius:8] fill];
}
- (NSRect)hoverRect { return self.bounds; }
- (BOOL)pointedAt { return _hover; }
@end

@implementation MGNeonButton
- (NSRect)hoverRect { return NSInsetRect(self.bounds, 0, 3); }
- (NSSize)intrinsicContentSize { return NSMakeSize(23, 28); }   // taller than it looks, easier to hit
- (void)drawRect:(NSRect)dirty {
    [self drawHover];
    NSImage *image = MGNeon(self.image, 13, MGTheme.current.accent);
    NSSize size = image.size;
    NSRect all = self.bounds;
    [image drawInRect:[self backingAlignedRect:NSMakeRect(NSMidX(all) - size.width / 2, NSMidY(all) - size.height / 2, size.width, size.height) options:NSAlignAllEdgesNearest]
             fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:self.enabled ? 1 : 0.35 respectFlipped:YES hints:nil];
}
@end

BOOL MGNeedsFn(void) { return ![NSUserDefaults.standardUserDefaults boolForKey:@"com.apple.keyboard.fnState"]; }

@implementation MGKeyButton
- (NSSize)intrinsicContentSize { return NSMakeSize(super.intrinsicContentSize.width, 26); }

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    if (self.enabled) [self drawHover]; else CGContextSetAlpha(NSGraphicsContext.currentContext.CGContext, 0.4);
    NSAttributedString *title = self.attributedTitle;
    NSSize size = title.size;
    NSPoint at = NSMakePoint(floor((self.bounds.size.width - size.width) / 2), floor((self.bounds.size.height - size.height) / 2));
    // The key looks like one on the keyboard.
    CGFloat key = [title attributedSubstringFromRange:NSMakeRange(0, MIN(self.keyLength, title.length))].size.width;
    NSRect cap = NSMakeRect(at.x - 5, at.y - 1, key + 10, size.height + 2);
    [[theme.text colorWithAlphaComponent:0.1] set];
    [[NSBezierPath bezierPathWithRoundedRect:cap xRadius:4.5 yRadius:4.5] fill];
    [title drawAtPoint:at];
}
@end

NSImage *MGSymbol(NSString *name, NSString *description) {
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:description];
}

void MGMenuImage(NSMenuItem *item, NSImage *image) {
    item.image = image;
    // By name, so that it also builds with the SDK of macOS 26 and older. 1 is NSMenuItemImageVisibilityVisible.
    if ([item respondsToSelector:NSSelectorFromString(@"setPreferredImageVisibility:")]) [item setValue:@1 forKey:@"preferredImageVisibility"];
}

NSTextField *MGLabel(NSString *text, NSColor *color) {
    NSTextField *f = [NSTextField labelWithString:text];
    if (color) f.textColor = color;
    f.lineBreakMode = NSLineBreakByTruncatingMiddle;
    f.allowsExpansionToolTips = YES;
    [f setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return f;
}

NSTextField *MGNote(NSString *text) {
    NSTextField *f = [NSTextField wrappingLabelWithString:text];
    f.textColor = MGTheme.quiet;
    f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    f.selectable = NO;
    [f setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return f;
}

CGFloat MGTitleWidth(NSTableColumn *column) { return ceil(column.headerCell.cellSize.width) + 6; }

/// The field of macOS is white or black. In a theme with colours of its own it has one of those and a thin line around.
static BOOL DrawField(NSTextFieldCell *cell, NSRect frame, NSView *view, CGFloat radius) {
    MGTheme *theme = MGTheme.current;
    if (!theme.surface) return NO;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(frame, 0.5, 0.5) xRadius:radius yRadius:radius];
    [cell.backgroundColor setFill];
    [shape fill];
    [theme.border setStroke];
    [shape stroke];
    [cell drawInteriorWithFrame:frame inView:view];
    return YES;
}
#define FIELD(Name, Kind, Radius) \
    @interface Name##Cell : Kind##Cell @end \
    @implementation Name##Cell \
    - (void)drawWithFrame:(NSRect)frame inView:(NSView *)view { if (!DrawField(self, frame, view, Radius)) [super drawWithFrame:frame inView:view]; } \
    @end \
    @interface Name : Kind @end \
    @implementation Name \
    + (Class)cellClass { return Name##Cell.class; } \
    @end
FIELD(MGPlainField, NSTextField, 6)
FIELD(MGPasswordField, NSSecureTextField, 6)
FIELD(MGFindField, NSSearchField, frame.size.height / 2)

void MGColorField(NSTextField *f, NSString *placeholder, BOOL onChrome) {
    MGTheme *theme = MGTheme.current;
    f.placeholderString = placeholder;
    f.textColor = theme.surface ? theme.text : NSColor.controlTextColor;
    f.backgroundColor = !theme.surface ? NSColor.textBackgroundColor : onChrome ? theme.background : theme.surface;
    if (theme.surface && placeholder) f.placeholderAttributedString = [[NSAttributedString alloc] initWithString:placeholder attributes:@{
        NSForegroundColorAttributeName: theme.dim, NSFontAttributeName: f.font ?: [NSFont systemFontOfSize:NSFont.systemFontSize] }];
}

NSTextField *MGSecretField(void) {
    NSTextField *f = [MGPasswordField new];
    MGColorField(f, nil, NO);
    return f;
}

NSSearchField *MGSearchField(NSString *placeholder) {
    NSSearchField *f = [MGFindField new];
    MGColorField(f, placeholder, NO);
    return f;
}

NSTextField *MGField(NSString *value, NSString *placeholder, CGFloat width) {
    NSTextField *f = [MGPlainField textFieldWithString:value ?: @""];
    MGColorField(f, placeholder, NO);
    [f.widthAnchor constraintGreaterThanOrEqualToConstant:width].active = YES;
    return f;
}

NSButton *MGCheckbox(NSString *title, BOOL on) {
    NSButton *b = [NSButton checkboxWithTitle:title target:nil action:nil];
    b.state = on;
    return b;
}

static NSStackView *Stack(NSArray<NSView *> *views, NSUserInterfaceLayoutOrientation orientation) {
    NSStackView *s = [NSStackView stackViewWithViews:views];
    s.orientation = orientation;
    s.spacing = 8;
    return s;
}

NSStackView *MGRow(NSArray<NSView *> *views) { return Stack(views, NSUserInterfaceLayoutOrientationHorizontal); }

NSStackView *MGColumn(NSArray<NSView *> *views) {
    NSStackView *s = Stack(views, NSUserInterfaceLayoutOrientationVertical);
    s.alignment = NSLayoutAttributeLeading;
    for (NSView *v in views)
        if ([v isKindOfClass:NSStackView.class] || [v isKindOfClass:NSScrollView.class] || v.intrinsicContentSize.width == NSViewNoIntrinsicMetric)
            [v.widthAnchor constraintEqualToAnchor:s.widthAnchor].active = YES;
    return s;
}

NSView *MGSpacer(void) {
    NSView *v = [NSView new];
    [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    return v;
}

NSStackView *MGNamed(NSString *name, NSView *control) {
    NSStackView *both = MGColumn(@[MGLabel(name, MGTheme.quiet), control]);
    both.spacing = 4;
    if ([control isKindOfClass:NSControl.class]) control.accessibilityLabel = name;
    return both;
}

NSGridView *MGForm(NSArray<NSArray<NSView *> *> *rows) {
    NSGridView *g = [NSGridView gridViewWithViews:rows];
    g.rowSpacing = 10;
    g.columnSpacing = 10;
    g.rowAlignment = NSGridRowAlignmentFirstBaseline;
    [g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    for (NSArray<NSView *> *row in rows)   // the names of the fields are never cut; the dialog grows instead
        [row[0] setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    return g;
}

@implementation MGButtonBar {
    NSArray<NSButton *> *_buttons;
    NSArray<NSAttributedString *> *_titles, *_plain;
}

enum { BarSpacing = 2, BarPadding = 14, SmallestFont = 10 };

- (instancetype)initWithButtons:(NSArray<NSButton *> *)buttons {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _buttons = buttons;
    _titles = _plain = [buttons valueForKey:@"attributedTitle"];
    self.subviews = buttons;
    [self.heightAnchor constraintEqualToConstant:buttons.firstObject.intrinsicContentSize.height].active = YES;
    return self;
}

- (void)add:(NSString *)words to:(NSArray<NSNumber *> *)indexes {
    NSMutableArray *titles = [_plain mutableCopy];
    for (NSNumber *n in words ? indexes : @[]) {
        NSMutableAttributedString *s = [_plain[n.unsignedIntegerValue] mutableCopy];
        [s appendAttributedString:[[NSAttributedString alloc] initWithString:words attributes:[s attributesAtIndex:s.length - 1 effectiveRange:NULL]]];
        titles[n.unsignedIntegerValue] = s;
    }
    if ([titles isEqualToArray:_titles]) return;
    _titles = titles;
    for (NSUInteger i = 0; i < titles.count; i++) _buttons[i].attributedTitle = titles[i];
    self.needsLayout = YES;
}

- (void)name:(NSString *)name at:(NSUInteger)i {
    NSAttributedString *old = _plain[i];
    NSRange words = NSMakeRange([(MGKeyButton *)_buttons[i] keyLength] + 3, 0);
    words.length = old.length - words.location;
    if ([[old.string substringWithRange:words] isEqualToString:name]) return;
    NSMutableAttributedString *s = [old mutableCopy];
    [s replaceCharactersInRange:words withString:name];
    NSMutableArray *all = [_plain mutableCopy];
    all[i] = s;
    _plain = all;
    _buttons[i].accessibilityLabel = name;
    _buttons[i].toolTip = [NSString stringWithFormat:@"%@ (%@)", name, [s.string substringToIndex:words.location - 3]];
    [self add:nil to:@[]];
}

- (void)refuse:(NSString *)why at:(NSUInteger)i {
    NSButton *b = _buttons[i];
    if (b.enabled == !why) return;
    b.enabled = !why;
    b.toolTip = why ?: [NSString stringWithFormat:@"%@ (%@)", b.accessibilityLabel, [_plain[i].string substringToIndex:[(MGKeyButton *)b keyLength]]];
}

/// The title with every font `less` points smaller.
static NSAttributedString *Smaller(NSAttributedString *title, CGFloat less) {
    NSMutableAttributedString *s = [title mutableCopy];
    [title enumerateAttribute:NSFontAttributeName inRange:NSMakeRange(0, title.length) options:0 usingBlock:^(NSFont *font, NSRange range, BOOL *stop) {
        [s addAttribute:NSFontAttributeName value:[NSFont fontWithDescriptor:font.fontDescriptor size:MAX(SmallestFont, font.pointSize - less)] range:range];
    }];
    return s;
}

- (void)layout {
    [super layout];
    NSUInteger n = _buttons.count;
    CGFloat space = self.bounds.size.width, widths[n], sum = 0, widest = 0;
    NSInteger most = NSIntegerMax;   // buttons with a higher tag are left out
    // When not even small letters help, the least important buttons are left out rather than squeezed.
    for (CGFloat less = 0;; less += 0.5) {
        if (less > 2) {
            less = 2;
            NSInteger highest = 0;
            for (NSButton *b in _buttons) if (b.tag < most) highest = MAX(highest, b.tag);
            if (!highest) break;
            most = highest;
        }
        n = 0;
        for (NSButton *b in _buttons) n += b.tag < most;
        space = self.bounds.size.width - BarSpacing * (n - 1);
        sum = widest = 0;
        for (NSUInteger i = 0; i < _buttons.count; i++) {
            if (_buttons[i].tag >= most) continue;
            NSAttributedString *title = less ? Smaller(_titles[i], less) : _titles[i];
            if (![_buttons[i].attributedTitle isEqualToAttributedString:title]) _buttons[i].attributedTitle = title;
            widths[i] = ceil(title.size.width) + BarPadding;
            sum += widths[i];
            widest = MAX(widest, widths[i]);
        }
        if (sum <= space) break;
    }
    CGFloat x = 0;
    for (NSUInteger i = 0; i < _buttons.count; i++) {
        _buttons[i].hidden = _buttons[i].tag >= most;
        if (_buttons[i].hidden) continue;
        CGFloat w = widest * n <= space ? space / n : widths[i] + (space - sum) / n;
        _buttons[i].frame = [self backingAlignedRect:NSMakeRect(x, 0, w, self.bounds.size.height) options:NSAlignAllEdgesNearest];
        x += w + BarSpacing;
    }
}
@end

NSScrollView *MGTextArea(NSString *text, BOOL editable) {
    NSScrollView *scroll = [NSTextView scrollableTextView];
    NSTextView *view = scroll.documentView;
    view.font = [NSFont monospacedSystemFontOfSize:NSFont.systemFontSize - 1 weight:NSFontWeightRegular];
    view.textColor = MGTheme.current.text;
    view.backgroundColor = MGTheme.current.background;
    view.insertionPointColor = MGTheme.current.text;
    view.editable = editable;
    view.richText = NO;
    view.allowsUndo = editable;
    view.usesFindBar = YES;
    view.incrementalSearchingEnabled = YES;
    view.textContainerInset = NSMakeSize(6, 8);
    view.automaticQuoteSubstitutionEnabled = view.automaticDashSubstitutionEnabled = NO;
    view.automaticTextReplacementEnabled = view.automaticSpellingCorrectionEnabled = NO;
    view.string = text ?: @"";
    return scroll;
}

#pragma mark Cards

NSSwitch *MGToggle(NSString *name, BOOL on) {
    NSSwitch *s = [NSSwitch new];
    s.controlSize = NSControlSizeSmall;
    s.state = on;
    s.accessibilityLabel = name;
    return s;
}

BOOL MGIsComposing(NSWindow *window) {
    NSTextView *text = (NSTextView *)window.firstResponder;
    return [text isKindOfClass:NSTextView.class] && text.hasMarkedText;
}

/// Gives `name` to everything inside that has none yet, for a screen reader. Buttons have words of their own.
static void Name(NSView *v, NSString *name) {
    BOOL list = [v isKindOfClass:NSTableView.class], field = [v isKindOfClass:NSTextField.class];
    if (list || [v isKindOfClass:NSTextView.class] || [v isKindOfClass:NSPopUpButton.class] || [v isKindOfClass:NSStepper.class] || (field && ((NSTextField *)v).editable && !((NSTextField *)v).placeholderString.length))
        if (!v.accessibilityLabel.length) v.accessibilityLabel = name;
    if (!list && !field) for (NSView *sub in v.subviews) Name(sub, name);
}

NSView *MGCard(NSString *title, NSArray<NSArray *> *rows) {
    NSMutableArray *lines = [NSMutableArray array];
    NSMutableCharacterSet *ends = [NSMutableCharacterSet characterSetWithCharactersInString:@":："];
    [ends formUnionWithCharacterSet:NSCharacterSet.whitespaceCharacterSet];
    for (NSArray *row in rows) {
        if (lines.count) {
            NSBox *line = [NSBox new];
            line.boxType = NSBoxSeparator;
            [lines addObject:line];
        }
        if (row.count == 1) { [lines addObject:row[0]]; continue; }   // speaks for itself
        NSTextField *name = MGLabel([row[0] stringByTrimmingCharactersInSet:ends], nil);
        [name setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        Name(row[1], name.stringValue);
        NSStackView *line = MGRow(@[name, MGSpacer(), row[1]]);
        [line.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
        [lines addObject:line];
    }
    NSStackView *inside = MGColumn(lines);
    inside.spacing = 0;
    inside.translatesAutoresizingMaskIntoConstraints = NO;
    NSBox *box = [NSBox new];
    box.boxType = NSBoxCustom;
    box.cornerRadius = 10;
    box.borderColor = NSColor.separatorColor;
    box.fillColor = MGFade(NSColor.labelColor, 0.04);
    box.contentViewMargins = NSZeroSize;
    [box.contentView addSubview:inside];
    [NSLayoutConstraint activateConstraints:@[
        [inside.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:12], [inside.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-12],
        [inside.topAnchor constraintEqualToAnchor:box.topAnchor constant:2], [inside.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-2]]];
    if (!title) return box;
    NSTextField *heading = MGLabel(title, MGTheme.quiet);
    heading.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightSemibold];
    NSStackView *all = MGColumn(@[heading, box]);
    all.spacing = 6;
    [box.widthAnchor constraintEqualToAnchor:all.widthAnchor].active = YES;
    return all;
}

#pragma mark Sheets

NSWindow *MGSheet(NSWindow *parent, NSString *symbol, NSString *title, NSView *content, NSSize size, NSArray<NSButton *> *buttons) {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:(NSRect){ .size = size }
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:YES];
    w.releasedWhenClosed = NO;
    w.title = title;
    // Escape is for the button that says so, wherever it stands.
    NSUInteger leave = [[buttons valueForKey:@"title"] indexOfObject:L(@"Cancel")];
    (leave == NSNotFound ? buttons.lastObject : buttons[leave]).keyEquivalent = @"\e";
    if (buttons.count > 1) buttons.firstObject.keyEquivalent = @"\r";
    NSTextField *heading = MGLabel(title, nil);
    heading.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    heading.toolTip = title;
    NSArray *reversed = buttons.reverseObjectEnumerator.allObjects;
    NSStackView *bar = MGRow([@[MGSpacer()] arrayByAddingObjectsFromArray:reversed]);
    NSStackView *all = MGColumn(@[MGRow(@[[MGTile symbol:symbol], heading]), content, bar]);
    all.spacing = 14;
    all.edgeInsets = NSEdgeInsetsMake(18, 20, 18, 20);
    // The insets take part in the width of full-width rows.
    for (NSLayoutConstraint *c in all.constraints)
        if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all) c.constant = -40;
    if (![content isKindOfClass:NSStackView.class] && ![content isKindOfClass:NSScrollView.class])
        [content.widthAnchor constraintLessThanOrEqualToAnchor:all.widthAnchor constant:-40].active = YES;
    w.contentView = all;
    Name(content, title);
    MGTheme *theme = MGTheme.current;
    if (theme.dialog) {   // macOS gives a sheet a ground of its own, so it lies on the content
        all.wantsLayer = YES;
        all.layer.backgroundColor = theme.dialog.CGColor;
        if (!theme.dark && buttons.count > 1) buttons.firstObject.bezelColor = [theme selection:NULL];
    }
    [w setContentSize:NSMakeSize(MAX(size.width, all.fittingSize.width), MAX(size.height, all.fittingSize.height))];
    w.contentMinSize = NSMakeSize(MIN(size.width, 420), all.fittingSize.height);
    if (parent.attachedSheet) parent = parent.attachedSheet;
    [parent beginSheet:w completionHandler:nil];
    return w;
}

void MGEndSheet(NSWindow *sheet) {
    [sheet.sheetParent endSheet:sheet];
    [sheet orderOut:nil];   // at once: a message that follows must not attach itself to a sheet on its way out
}

static void Present(NSAlert *alert, NSWindow *parent, void (^done)(NSModalResponse)) {
    while (parent.attachedSheet) parent = parent.attachedSheet;
    NSColor *ground = MGTheme.current.dialog;
    if (ground) {
        [alert layout];
        NSView *all = alert.window.contentView;
        all.wantsLayer = YES;
        all.layer.backgroundColor = ground.CGColor;
        if (@available(macOS 26, *)) all.layer.cornerRadius = 26;   // as round as the window, which does not cut it there
    }
    if (!parent) { done([alert runModal]); return; }
    [alert beginSheetModalForWindow:parent completionHandler:^(NSModalResponse r) {
        [alert.window orderOut:nil];
        // After this turn of the loop the parent is free for the next sheet.
        dispatch_async(dispatch_get_main_queue(), ^{ done(r); });
    }];
}

void MGWarnOn(NSButton *b) {
    // The mark of macOS for such a button, red letters on pale red, is hard to read (2.7 : 1). These have 5 : 1 even on the sand of Sahara.
    NSColor *red = [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *look) {
        BOOL dark = [[look bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
        return dark ? [NSColor colorWithSRGBRed:1 green:0.74 blue:0.71 alpha:1] : [NSColor colorWithSRGBRed:0.5 green:0.02 blue:0.01 alpha:1];
    }];
    NSMutableAttributedString *title = [b.attributedTitle mutableCopy];
    [title addAttribute:NSForegroundColorAttributeName value:red range:NSMakeRange(0, title.length)];
    b.attributedTitle = title;
}

NSWindow *MGAsk(NSWindow *parent, NSString *title, NSString *text, NSArray<NSString *> *buttons, BOOL destructive, void (^answer)(NSInteger)) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = text ?: @"";
    for (NSString *b in buttons) [a addButtonWithTitle:b];
    if (destructive) {
        a.buttons.firstObject.keyEquivalent = @"";   // Return must not destroy anything
        MGWarnOn(a.buttons.firstObject);
    }
    if (buttons.count > 1) a.buttons.lastObject.keyEquivalent = @"\e";
    Present(a, parent, ^(NSModalResponse r) { if (answer) answer(r - NSAlertFirstButtonReturn); });
    return a.window;
}

void MGAlert(NSWindow *parent, NSString *title, NSString *text) { MGAsk(parent, title, text, @[@"OK"], NO, nil); }

void MGShowError(NSWindow *parent, NSError *error) {
    if (!error) return;
    NSString *path = error.userInfo[NSFilePathErrorKey];
    // A name that is there already is an answer, not a problem.
    if (![error.domain isEqualToString:NSPOSIXErrorDomain] || error.code != EEXIST)
        [MGLog error:error area:[error.domain isEqualToString:MGSftpDomain] ? @"server" : [error.domain isEqualToString:MGGitDomain] ? @"git" : @"other" path:nil to:nil];
    MGAlert(parent, error.localizedDescription, path);
}

static NSWindow *Prompt(NSWindow *parent, NSString *title, NSString *text, NSString *value, NSString *action, BOOL secret, void (^answer)(NSString *)) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = text ?: @"";
    [a addButtonWithTitle:action];
    [a addButtonWithTitle:L(@"Cancel")];
    NSTextField *f = secret ? MGSecretField() : MGField(@"", nil, 300);
    f.frame = NSMakeRect(0, 0, 300, 24);
    f.stringValue = value ?: @"";
    f.accessibilityLabel = title;
    a.accessoryView = f;
    a.window.initialFirstResponder = f;
    Present(a, parent, ^(NSModalResponse r) {
        answer(r == NSAlertFirstButtonReturn && f.stringValue.length ? f.stringValue : nil);
    });
    NSUInteger stem = f.stringValue.stringByDeletingPathExtension.length;
    [a.window makeFirstResponder:f];
    if (!secret) f.currentEditor.selectedRange = NSMakeRange(0, stem);
    return a.window;
}
void MGPrompt(NSWindow *parent, NSString *title, NSString *text, NSString *value, NSString *action, BOOL secret, void (^answer)(NSString *)) {
    Prompt(parent, title, text, value, action, secret, ^(NSString *typed) { if (typed) answer(typed); });
}
NSWindow *MGAskText(NSWindow *parent, NSString *title, NSString *text, NSString *action, BOOL secret, void (^answer)(NSString *)) { return Prompt(parent, title, text, nil, action, secret, answer); }
NSWindow *MGAskValue(NSWindow *parent, NSString *title, NSString *text, NSString *value, NSString *action, void (^answer)(NSString *)) { return Prompt(parent, title, text, value, action, NO, answer); }

void MGCopyText(NSString *text) {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:text ?: @"" forType:NSPasteboardTypeString];
}

void MGShowText(NSWindow *parent, NSString *title, NSString *text) {
    __block __weak NSWindow *sheet;
    sheet = MGSheet(parent, @"doc.text", title, MGTextArea(text, NO), NSMakeSize(620, 420), @[
        [MGButton title:L(@"Copy") run:^{ MGCopyText(text); }],
        [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
}

void MGBackground(MGBlock work, MGBlock done) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        work();
        if (done) dispatch_async(dispatch_get_main_queue(), done);
    });
}

#pragma mark Grid

@interface MGGridTable : NSTableView
@end
@implementation MGGridTable
- (void)keyDown:(NSEvent *)event {
    MGGrid *grid = (MGGrid *)self.dataSource;
    if (grid.keyed && grid.keyed(event)) return;
    if (grid.looked && [event.charactersIgnoringModifiers isEqualToString:@" "]) { if (self.selectedRow >= 0) grid.looked(self.selectedRow); }
    else if (grid.opened && [event.charactersIgnoringModifiers isEqualToString:@"\r"] && self.selectedRow >= 0) grid.opened(self.selectedRow);
    else [super keyDown:event];
}
@end

/// Two texts, one under the other.
@interface MGTwoLines : NSTableCellView
@property (readonly) NSTextField *upper, *lower;
/// nil for its own colours.
- (void)tint:(NSColor *)letters;
@end
@implementation MGTwoLines
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    self.identifier = @"two";
    _upper = MGLabel(@"", nil);
    _lower = MGLabel(@"", nil);
    _lower.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    NSStackView *both = MGColumn(@[_upper, _lower]);
    for (NSView *v in both.views) [v.widthAnchor constraintEqualToAnchor:both.widthAnchor].active = YES;
    both.spacing = 2;
    both.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:both];
    [NSLayoutConstraint activateConstraints:@[[both.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:8], [both.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-4],
                                              [both.centerYAnchor constraintEqualToAnchor:self.centerYAnchor]]];
    return self;
}
- (void)tint:(NSColor *)letters {
    _upper.textColor = letters ?: NSColor.labelColor;
    _lower.textColor = letters ?: MGTheme.quiet;
}
@end

/// A text of a table, which has another colour while its row is selected.
@interface MGGridText : NSTextField
@property NSColor *own;
@end
@implementation MGGridText
@end

/// A selected row has the colours of the lists of files.
@interface MGGridRow : NSTableRowView
@end
@implementation MGGridRow
- (NSBackgroundStyle)interiorBackgroundStyle { return NSBackgroundStyleNormal; }
- (void)drawSelectionInRect:(NSRect)dirty {
    [[MGTheme.current selection:NULL] set];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 4, 1) xRadius:6 yRadius:6] fill];
}
- (void)setSelected:(BOOL)selected {
    [super setSelected:selected];
    [self tint];
}
- (void)didAddSubview:(NSView *)view {
    [super didAddSubview:view];
    [self tint];
}
- (void)tint {
    NSColor *letters;
    [MGTheme.current selection:&letters];
    for (NSView *v in self.subviews) {
        if ([v isKindOfClass:MGTwoLines.class]) [(MGTwoLines *)v tint:self.selected ? letters : nil];
        else if ([v isKindOfClass:MGGridText.class]) ((MGGridText *)v).textColor = self.selected ? letters : ((MGGridText *)v).own;
    }
}
@end

@implementation MGGrid { NSLayoutConstraint *_least, *_leastHeight; MGHint *_hint; }

- (instancetype)initWithColumns:(NSArray<NSString *> *)titles widths:(NSArray<NSNumber *> *)widths checkable:(BOOL)checkable {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _checked = [NSMutableIndexSet indexSet];
    _table = [MGGridTable new];
    if (checkable) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"check"];
        c.title = @"";
        c.width = c.maxWidth = 22;
        [_table addTableColumn:c];
    }
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@(i).stringValue];
        c.title = titles[i];
        c.minWidth = MGTitleWidth(c);
        c.width = MAX(widths[i].doubleValue, c.minWidth);
        [_table addTableColumn:c];
    }
    _table.style = NSTableViewStyleFullWidth;
    _table.rowHeight = 17;
    _table.intercellSpacing = NSMakeSize(12, 9);
    _table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(open:);
    if (MGTheme.current.surface) _table.backgroundColor = MGTheme.current.surface;
    self.documentView = _table;
    self.hasVerticalScroller = YES;
    self.borderType = NSNoBorder;
    self.wantsLayer = YES;
    _leastHeight = [self.heightAnchor constraintGreaterThanOrEqualToConstant:140];
    _leastHeight.active = YES;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _least = [self.widthAnchor constraintGreaterThanOrEqualToConstant:0];
    _least.active = YES;
    return self;
}

- (void)setNumbers:(NSIndexSet *)numbers {
    _numbers = numbers.copy;
    for (NSTableColumn *c in _table.tableColumns) if (isdigit([c.identifier characterAtIndex:0]) && [numbers containsIndex:c.identifier.integerValue]) c.headerCell.alignment = NSTextAlignmentRight;
}
- (void)setTwoLines:(BOOL)two {
    _twoLines = two;
    _table.headerView = two ? nil : [NSTableHeaderView new];
    _table.rowHeight = two ? 34 : 17;
}
- (void)fitRows {
    enum { Most = 10 };
    CGFloat row = _table.rowHeight + _table.intercellSpacing.height;
    self.leastHeight = NSHeight(_table.headerView.frame) + row * MIN(MAX(_rows.count, 1u), Most) + 2;
}
- (CGFloat)leastHeight { return _leastHeight.constant; }
- (void)setLeastHeight:(CGFloat)height { _leastHeight.constant = height; }

/// Short texts, such as sizes and directions, are never cut, and the window grows for them. Long ones, such as paths, share what is left.
- (void)setRows:(NSArray<NSArray<NSString *> *> *)rows {
    enum { Sample = 100, LongText = 240, NameWidth = 130, CellPadding = 8 };
    _rows = [rows copy];
    NSDictionary *font = @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.systemFontSize] };
    CGFloat least = _icon ? 74 : 40;   // check marks, icons, scroll bar and borders
    _hint.hidden = rows.count > 0;
    for (NSTableColumn *c in _table.tableColumns) {
        NSUInteger i = c.identifier.integerValue;
        if (c.maxWidth < NameWidth) continue;   // the check marks
        CGFloat widest = MGTitleWidth(c);
        for (NSUInteger row = 0; row < MIN(rows.count, Sample); row++)
            if (i < rows[row].count) widest = MAX(widest, ceil([rows[row][i] sizeWithAttributes:font].width) + CellPadding);
        c.minWidth = MIN(widest, i ? LongText : NameWidth);
        least += c.minWidth + _table.intercellSpacing.width;
    }
    _least.constant = MIN(least, 760);
    [_table reloadData];
    [_table sizeToFit];
}

- (void)setIcon:(NSImage *(^)(NSInteger))icon {
    _icon = [icon copy];
    if ([_table columnWithIdentifier:@"icon"] >= 0) return;
    NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"icon"];
    c.title = @"";
    c.width = c.minWidth = c.maxWidth = 18;
    [_table addTableColumn:c];
    [_table moveColumn:_table.numberOfColumns - 1 toColumn:MAX(0, [_table columnWithIdentifier:@"check"] + 1)];
}

- (void)hint:(NSString *)symbol text:(NSString *)text {
    if (!_hint) _hint = [MGHint in:_table];
    [_hint symbol:symbol text:text];
    _hint.hidden = _rows.count > 0;
}

- (NSTableRowView *)tableView:(NSTableView *)t rowViewForRow:(NSInteger)row { return [MGGridRow new]; }

/// Only rows that exist are striped.
- (void)tableView:(NSTableView *)t didAddRowView:(NSTableRowView *)view forRow:(NSInteger)row {
    view.backgroundColor = row & 1 ? MGFade(NSColor.labelColor, 0.04) : NSColor.clearColor;
}

- (void)setFrameSize:(NSSize)size {
    [super setFrameSize:size];
    [_table sizeToFit];
}

- (BOOL)wantsUpdateLayer { return YES; }

/// Rounded, with a thin line around. Set here because the scroll view resets its layer.
- (void)updateLayer {
    [super updateLayer];
    self.layer.cornerRadius = 8;
    self.layer.masksToBounds = YES;
    self.layer.borderWidth = 1;
    self.layer.borderColor = [NSColor colorWithWhite:0.5 alpha:0.3].CGColor;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }
- (void)tableViewSelectionDidChange:(NSNotification *)n { if (self.selected) self.selected(_table.selectedRow); }
- (void)setClicked:(void (^)(NSInteger, NSInteger))clicked { _clicked = [clicked copy]; _table.action = clicked ? @selector(click:) : nil; }
- (void)click:(id)sender {
    if (_table.clickedRow >= 0 && _table.clickedColumn >= 0) self.clicked(_table.clickedRow, _table.tableColumns[_table.clickedColumn].identifier.integerValue);
}
- (void)open:(id)sender { if (_table.clickedRow >= 0 && self.opened) self.opened(_table.clickedRow); }

- (void)check:(NSButton *)sender {
    NSInteger row = [_table rowForView:sender];
    if (row < 0) return;
    if (sender.state) [_checked addIndex:row]; else [_checked removeIndex:row];
    if (self.checkChanged) self.checkChanged();
}

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    if ([column.identifier isEqualToString:@"check"]) {
        NSButton *b = [t makeViewWithIdentifier:@"check" owner:nil];
        if (!b) {
            b = [NSButton checkboxWithTitle:@"" target:self action:@selector(check:)];
            b.identifier = @"check";
        }
        b.accessibilityLabel = _rows[row].firstObject;
        b.state = [_checked containsIndex:row];
        b.hidden = [self.told containsIndex:row];
        return b;
    }
    if ([column.identifier isEqualToString:@"icon"]) {
        NSImageView *v = [t makeViewWithIdentifier:@"icon" owner:nil];
        if (!v) {
            v = [NSImageView new];
            v.identifier = @"icon";
        }
        v.image = self.icon(row);
        return v;
    }
    if (_twoLines) {
        MGTwoLines *v = [t makeViewWithIdentifier:@"two" owner:nil] ?: [[MGTwoLines alloc] initWithFrame:NSZeroRect];
        v.upper.stringValue = _rows[row][0];
        v.lower.stringValue = _rows[row][1];
        v.toolTip = [_rows[row] componentsJoinedByString:@"\n"];
        return v;
    }
    MGGridText *f = [t makeViewWithIdentifier:@"text" owner:nil];
    if (!f) {
        f = [MGGridText labelWithString:@""];
        f.lineBreakMode = NSLineBreakByTruncatingMiddle;
        f.identifier = @"text";
    }
    NSUInteger i = column.identifier.integerValue;
    f.stringValue = f.toolTip = i < _rows[row].count ? _rows[row][i] : @"";
    f.alignment = [self.numbers containsIndex:i] ? NSTextAlignmentRight : NSTextAlignmentNatural;
    f.textColor = f.own = (self.color ? self.color(row, i) : nil) ?: NSColor.labelColor;
    NSRange mark = self.marked ? self.marked(row, i) : NSMakeRange(0, 0);
    if (mark.length && NSMaxRange(mark) <= f.stringValue.length) {
        NSMutableParagraphStyle *line = [NSMutableParagraphStyle new];
        line.lineBreakMode = NSLineBreakByTruncatingTail;
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:f.stringValue attributes:@{ NSFontAttributeName: f.font, NSParagraphStyleAttributeName: line }];
        [text addAttributes:@{ NSBackgroundColorAttributeName: [MGTheme.current mark:MGTheme.current.warn part:0.35], NSForegroundColorAttributeName: MGTheme.current.text } range:mark];
        f.attributedStringValue = text;
    }
    return f;
}
@end
