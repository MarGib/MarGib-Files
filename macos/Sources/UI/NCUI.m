#import "NCUI.h"
#import "NCLocalization.h"

@implementation NCButton
+ (instancetype)title:(NSString *)title run:(NCBlock)block {
    NCButton *b = [self new];
    b.title = title;
    b.bezelStyle = NSBezelStyleRounded;
    [b setBlock:block];
    return b;
}

+ (instancetype)symbol:(NSString *)symbol tip:(NSString *)tip run:(NCBlock)block {
    NCButton *b = [self title:@"" run:block];
    b.image = NCSymbol(symbol, tip);
    b.imagePosition = NSImageOnly;
    b.bezelStyle = NSBezelStyleAccessoryBarAction;
    b.bordered = NO;
    b.contentTintColor = NCTheme.current.dim;
    b.toolTip = tip;
    b.refusesFirstResponder = YES;
    [b.widthAnchor constraintGreaterThanOrEqualToConstant:22].active = YES;
    return b;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) { self.target = self; self.action = @selector(run:); }
    return self;
}

- (void)run:(id)sender { NCBlock block = self.block; if (block) block(); }
@end

NSImage *NCSymbol(NSString *name, NSString *description) {
    return [NSImage imageWithSystemSymbolName:name accessibilityDescription:description];
}

NSTextField *NCLabel(NSString *text, NSColor *color) {
    NSTextField *f = [NSTextField labelWithString:text];
    if (color) f.textColor = color;
    f.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [f setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    return f;
}

NSTextField *NCField(NSString *value, NSString *placeholder, CGFloat width) {
    NSTextField *f = [NSTextField textFieldWithString:value ?: @""];
    f.placeholderString = placeholder;
    [f.widthAnchor constraintGreaterThanOrEqualToConstant:width].active = YES;
    return f;
}

NSButton *NCCheckbox(NSString *title, BOOL on) {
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

NSStackView *NCRow(NSArray<NSView *> *views) { return Stack(views, NSUserInterfaceLayoutOrientationHorizontal); }

NSStackView *NCColumn(NSArray<NSView *> *views) {
    NSStackView *s = Stack(views, NSUserInterfaceLayoutOrientationVertical);
    s.alignment = NSLayoutAttributeLeading;
    for (NSView *v in views)
        if ([v isKindOfClass:NSStackView.class] || [v isKindOfClass:NSScrollView.class])
            [v.widthAnchor constraintEqualToAnchor:s.widthAnchor].active = YES;
    return s;
}

NSView *NCSpacer(void) {
    NSView *v = [NSView new];
    [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    return v;
}

NSGridView *NCForm(NSArray<NSArray<NSView *> *> *rows) {
    NSGridView *g = [NSGridView gridViewWithViews:rows];
    g.rowSpacing = 10;
    g.columnSpacing = 10;
    g.rowAlignment = NSGridRowAlignmentFirstBaseline;
    [g columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
    return g;
}

NSScrollView *NCTextArea(NSString *text, BOOL editable) {
    NSScrollView *scroll = [NSTextView scrollableTextView];
    NSTextView *view = scroll.documentView;
    view.font = [NSFont monospacedSystemFontOfSize:NSFont.systemFontSize - 1 weight:NSFontWeightRegular];
    view.textColor = NCTheme.current.text;
    view.backgroundColor = NCTheme.current.background;
    view.insertionPointColor = NCTheme.current.text;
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

#pragma mark Sheets

NSWindow *NCSheet(NSWindow *parent, NSString *title, NSView *content, NSSize size, NSArray<NSButton *> *buttons) {
    NSWindow *w = [[NSWindow alloc] initWithContentRect:(NSRect){ .size = size }
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskResizable
                                                backing:NSBackingStoreBuffered defer:YES];
    w.releasedWhenClosed = NO;
    w.title = title;
    buttons.lastObject.keyEquivalent = @"\e";
    if (buttons.count > 1) buttons.firstObject.keyEquivalent = @"\r";
    NSTextField *heading = NCLabel(title, nil);
    heading.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    NSArray *reversed = buttons.reverseObjectEnumerator.allObjects;
    NSStackView *bar = NCRow([@[NCSpacer()] arrayByAddingObjectsFromArray:reversed]);
    NSStackView *all = NCColumn(@[heading, content, bar]);
    all.spacing = 14;
    all.edgeInsets = NSEdgeInsetsMake(18, 20, 18, 20);
    // The insets take part in the width of full-width rows.
    for (NSLayoutConstraint *c in all.constraints)
        if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all) c.constant = -40;
    if (![content isKindOfClass:NSStackView.class] && ![content isKindOfClass:NSScrollView.class])
        [content.widthAnchor constraintLessThanOrEqualToAnchor:all.widthAnchor constant:-40].active = YES;
    w.contentView = all;
    [w setContentSize:NSMakeSize(MAX(size.width, all.fittingSize.width), MAX(size.height, all.fittingSize.height))];
    w.contentMinSize = NSMakeSize(MIN(size.width, 420), all.fittingSize.height);
    if (parent.attachedSheet) parent = parent.attachedSheet;
    [parent beginSheet:w completionHandler:nil];
    return w;
}

void NCEndSheet(NSWindow *sheet) {
    [sheet.sheetParent endSheet:sheet];
    [sheet orderOut:nil];   // at once: a message that follows must not attach itself to a sheet on its way out
}

static void Present(NSAlert *alert, NSWindow *parent, void (^done)(NSModalResponse)) {
    while (parent.attachedSheet) parent = parent.attachedSheet;
    if (parent) [alert beginSheetModalForWindow:parent completionHandler:^(NSModalResponse r) {
        [alert.window orderOut:nil];
        // After this turn of the loop the parent is free for the next sheet.
        dispatch_async(dispatch_get_main_queue(), ^{ done(r); });
    }];
    else done([alert runModal]);
}

void NCAsk(NSWindow *parent, NSString *title, NSString *text, NSArray<NSString *> *buttons, BOOL destructive, void (^answer)(NSInteger)) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = text ?: @"";
    for (NSString *b in buttons) [a addButtonWithTitle:b];
    a.buttons.firstObject.hasDestructiveAction = destructive;
    if (buttons.count > 1) a.buttons.lastObject.keyEquivalent = @"\e";
    Present(a, parent, ^(NSModalResponse r) { if (answer) answer(r - NSAlertFirstButtonReturn); });
}

void NCAlert(NSWindow *parent, NSString *title, NSString *text) { NCAsk(parent, title, text, @[@"OK"], NO, nil); }

void NCShowError(NSWindow *parent, NSError *error) {
    if (!error) return;
    NSString *path = error.userInfo[NSFilePathErrorKey];
    NCAlert(parent, error.localizedDescription, path);
}

void NCPrompt(NSWindow *parent, NSString *title, NSString *text, NSString *value, BOOL secret, void (^answer)(NSString *)) {
    NSAlert *a = [NSAlert new];
    a.messageText = title;
    a.informativeText = text ?: @"";
    [a addButtonWithTitle:@"OK"];
    [a addButtonWithTitle:L(@"Cancel", @"Anuluj")];
    NSTextField *f = [[(secret ? NSSecureTextField.class : NSTextField.class) alloc] initWithFrame:NSMakeRect(0, 0, 300, 24)];
    f.stringValue = value ?: @"";
    a.accessoryView = f;
    a.window.initialFirstResponder = f;
    Present(a, parent, ^(NSModalResponse r) {
        if (r == NSAlertFirstButtonReturn && f.stringValue.length) answer(f.stringValue);
    });
    NSUInteger stem = f.stringValue.stringByDeletingPathExtension.length;
    [a.window makeFirstResponder:f];
    if (!secret) f.currentEditor.selectedRange = NSMakeRange(0, stem);
}

void NCCopyText(NSString *text) {
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard setString:text ?: @"" forType:NSPasteboardTypeString];
}

void NCShowText(NSWindow *parent, NSString *title, NSString *text) {
    __block __weak NSWindow *sheet;
    sheet = NCSheet(parent, title, NCTextArea(text, NO), NSMakeSize(620, 420), @[
        [NCButton title:L(@"Copy", @"Kopiuj") run:^{ NCCopyText(text); }],
        [NCButton title:L(@"Close", @"Zamknij") run:^{ NCEndSheet(sheet); }]]);
}

void NCBackground(NCBlock work, NCBlock done) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        work();
        if (done) dispatch_async(dispatch_get_main_queue(), done);
    });
}

#pragma mark Grid

@implementation NCGrid

- (instancetype)initWithColumns:(NSArray<NSString *> *)titles widths:(NSArray<NSNumber *> *)widths checkable:(BOOL)checkable {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _checked = [NSMutableIndexSet indexSet];
    _table = [NSTableView new];
    if (checkable) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@"check"];
        c.title = @"";
        c.width = c.maxWidth = 22;
        [_table addTableColumn:c];
    }
    for (NSUInteger i = 0; i < titles.count; i++) {
        NSTableColumn *c = [[NSTableColumn alloc] initWithIdentifier:@(i).stringValue];
        c.title = titles[i];
        c.width = widths[i].doubleValue;
        [_table addTableColumn:c];
    }
    _table.usesAlternatingRowBackgroundColors = YES;
    _table.columnAutoresizingStyle = NSTableViewUniformColumnAutoresizingStyle;
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.doubleAction = @selector(open:);
    self.documentView = _table;
    self.hasVerticalScroller = YES;
    self.borderType = NSBezelBorder;
    [self.heightAnchor constraintGreaterThanOrEqualToConstant:140].active = YES;
    [self setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    return self;
}

- (void)setRows:(NSArray<NSArray<NSString *> *> *)rows { _rows = [rows copy]; [_table reloadData]; }
- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _rows.count; }
- (void)open:(id)sender { if (_table.clickedRow >= 0 && self.opened) self.opened(_table.clickedRow); }

- (void)check:(NSButton *)sender {
    NSInteger row = [_table rowForView:sender];
    if (row < 0) return;
    if (sender.state) [_checked addIndex:row]; else [_checked removeIndex:row];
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
        return b;
    }
    NSTextField *f = [t makeViewWithIdentifier:@"text" owner:nil];
    if (!f) {
        f = NCLabel(@"", nil);
        f.identifier = @"text";
    }
    NSUInteger i = column.identifier.integerValue;
    f.stringValue = f.toolTip = i < _rows[row].count ? _rows[row][i] : @"";
    f.textColor = (self.color ? self.color(row) : nil) ?: NSColor.labelColor;
    return f;
}
@end
