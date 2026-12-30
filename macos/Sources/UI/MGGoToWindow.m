#import "MGGoToWindow.h"
#import "MGIcons.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import <Carbon/Carbon.h>

enum { RowHigh = 44, FieldHigh = 54, FootHigh = 32, MostRows = 9, Wide = 640, MostBookmarks = 10, Often = 5 };

#pragma mark Row

@interface MGWayRow : NSView
@property (nonatomic) MGWayTo *way;
@property (nonatomic, copy) NSString *text;
@property (nonatomic) BOOL chosen;
@end
@implementation MGWayRow
- (BOOL)isFlipped { return YES; }

static NSString *SymbolOf(MGWayTo *w) {
    switch (w.way) {
        case MGWayBookmark: return @"star.fill";
        case MGWayTab: return @"rectangle.on.rectangle";
        case MGWayRecent: return @"clock";
        case MGWayDisk: return @"internaldrive.fill";
        case MGWayCloud: return @"cloud.fill";
        case MGWayServer: return @"network";
        case MGWayProject: return @"arrow.triangle.branch";
        case MGWayCommand: return MGSymbolOf(NSStringFromSelector(((NSMenuItem *)w.what).action)) ?: @"command";
    }
    return @"folder.fill";
}

- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    NSRect all = self.bounds;
    NSColor *letters = theme.text, *quiet = MGTheme.quiet, *sign = theme.accent;
    if (self.chosen) {
        [[theme selection:&letters] setFill];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(all, 6, 1) xRadius:8 yRadius:8] fill];
        quiet = sign = letters;
    }
    MGWayTo *w = self.way;
    NSImage *icon = [MGSymbol(SymbolOf(w), nil) imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightMedium] configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:sign]]];
    NSSize s = icon.size;
    [icon drawInRect:NSMakeRect(30 - s.width / 2, (NSHeight(all) - s.height) / 2, s.width, s.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    NSMutableParagraphStyle *line = [NSMutableParagraphStyle new];
    line.lineBreakMode = NSLineBreakByTruncatingMiddle;
    NSDictionary *small = @{ NSFontAttributeName: [NSFont systemFontOfSize:11], NSForegroundColorAttributeName: quiet, NSParagraphStyleAttributeName: line };
    NSString *kind = [MGGoToWindow kindOf:w];
    CGFloat side = kind.length ? ceil([kind sizeWithAttributes:small].width) : 0, left = 52, room = NSWidth(all) - left - side - 32;
    [kind drawInRect:NSMakeRect(NSWidth(all) - side - 18, (NSHeight(all) - 14) / 2, side + 2, 15) withAttributes:small];
    NSMutableAttributedString *name = [[NSMutableAttributedString alloc] initWithString:w.name ?: @"" attributes:@{ NSFontAttributeName: [NSFont systemFontOfSize:13.5 weight:NSFontWeightMedium], NSForegroundColorAttributeName: letters, NSParagraphStyleAttributeName: line }];
    NSDictionary *found = @{ NSBackgroundColorAttributeName: [NSColor colorWithSRGBRed:1 green:0.88 blue:0.5 alpha:1], NSForegroundColorAttributeName: [NSColor colorWithSRGBRed:0.1 green:0.1 blue:0.1 alpha:1] };
    for (NSValue *mark in [MGGoTo marksOf:self.text in:w.name]) [name addAttributes:found range:mark.rangeValue];
    NSString *below = w.shown ?: w.path;
    [name drawInRect:NSMakeRect(left, below.length ? 5 : 13, room, 18)];
    if (below.length) [below drawInRect:NSMakeRect(left, 24, room, 15) withAttributes:small];
}
@end

#pragma mark List

@interface MGWayTable : NSTableView
@end
@implementation MGWayTable
- (void)keyDown:(NSEvent *)event { [self.window keyDown:event]; }
@end

@interface MGGoToWindow () <NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate>
@end

@implementation MGGoToWindow {
    NSArray<MGWayTo *> *_ways;
    NSString *_here;
    void (^_chosen)(MGWayTo *, NSString *, BOOL);
    MGCompleter *_completer;
    NSTextField *_foot;
    NSTextField *_nothing;
    CGFloat _top;
    BOOL _paths;     // the list has the folders of a typed path
    id _away;
    __weak NSWindow *_host;
}

static MGGoToWindow *current;
+ (MGGoToWindow *)current { return current; }

+ (NSString *)kindOf:(MGWayTo *)w {
    switch (w.way) {
        case MGWayBookmark: return w.letter.length ? [NSString stringWithFormat:@"%@ · %@", L(@"bookmark"), w.letter] : L(@"bookmark");
        case MGWayTab: return L(@"tab");
        case MGWayDisk: return L(@"disk");
        case MGWayCloud: return L(@"cloud");
        case MGWayServer: return L(@"server");
        case MGWayProject: return L(@"project");
        case MGWayCommand: { NSMenuItem *item = w.what; return item.keyEquivalent.length ? MGShortcutText(item) : @""; }
        case MGWayRecent: break;
    }
    if (!w.last) return @"";
    NSCalendar *calendar = NSCalendar.currentCalendar;
    NSDate *day = [NSDate dateWithTimeIntervalSince1970:w.last];
    BOOL near = [calendar isDateInToday:day] || [calendar isDateInYesterday:day];
    if (!near && w.visits >= Often) return [NSString stringWithFormat:L(@"often, %@ times"), MGFormatCount(w.visits)];
    static NSDateFormatter *format;
    if (!format) format = [NSDateFormatter new];
    format.locale = [NSLocale localeWithLocaleIdentifier:MGLanguage.current];
    format.doesRelativeDateFormatting = YES;
    format.dateStyle = NSDateFormatterMediumStyle;
    format.timeStyle = near ? NSDateFormatterShortStyle : NSDateFormatterNoStyle;
    return [format stringFromDate:day];
}

+ (instancetype)over:(NSWindow *)window ways:(NSArray<MGWayTo *> *)ways here:(NSString *)here mode:(MGGoing)mode chosen:(void (^)(MGWayTo *, NSString *, BOOL))chosen {
    [current leave];
    MGGoToWindow *w = [[MGGoToWindow alloc] initWithContentRect:NSMakeRect(0, 0, Wide, FieldHigh + FootHigh) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    w->_ways = ways;
    w->_here = here;
    w->_host = window;
    w->_chosen = [chosen copy];
    [w build:window];
    current = w;
    w.mode = mode;
    [window addChildWindow:w ordered:NSWindowAbove];
    [w makeKeyAndOrderFront:nil];
    __weak MGGoToWindow *me = w;
    w->_away = [NSNotificationCenter.defaultCenter addObserverForName:NSWindowDidResignKeyNotification object:w queue:nil usingBlock:^(NSNotification *n) { [me leave]; }];
    return w;
}
- (BOOL)canBecomeKeyWindow { return YES; }

- (void)leave {
    if (current != self) return;
    current = nil;
    [NSNotificationCenter.defaultCenter removeObserver:_away];
    [_completer close];
    NSWindow *parent = self.parentWindow;
    BOOL key = self.keyWindow;
    [parent removeChildWindow:self];
    [self orderOut:nil];
    if (key) [parent makeKeyWindow];
}

- (void)build:(NSWindow *)window {
    MGTheme *theme = MGTheme.current;
    self.releasedWhenClosed = NO;
    self.opaque = NO;
    self.backgroundColor = NSColor.clearColor;
    self.hasShadow = YES;
    self.appearance = theme.appearance;
    self.title = L(@"Go To…");
    CGFloat wide = MIN(Wide, NSWidth(window.frame) - 40);
    _top = NSMaxY(window.frame) - 84;
    [self setFrame:NSMakeRect(NSMidX(window.frame) - wide / 2, _top - FieldHigh - FootHigh, wide, FieldHigh + FootHigh) display:NO];
    NSBox *ground = [NSBox new];
    ground.boxType = NSBoxCustom;
    ground.cornerRadius = 14;
    ground.fillColor = theme.dialog ?: NSColor.windowBackgroundColor;
    ground.borderColor = theme.border;
    ground.contentViewMargins = NSZeroSize;
    self.contentView = ground;
    NSView *all = ground.contentView;
    CGFloat high = NSHeight(all.bounds);

    NSImageView *glass = [NSImageView imageViewWithImage:MGSymbol(@"magnifyingglass", nil)];
    glass.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightMedium];
    glass.contentTintColor = theme.accent;
    glass.frame = NSMakeRect(18, high - FieldHigh + 15, 24, 24);
    _field = [NSTextField textFieldWithString:@""];
    _field.bordered = NO;
    _field.drawsBackground = NO;
    _field.focusRingType = NSFocusRingTypeNone;
    _field.font = [NSFont systemFontOfSize:19];
    _field.textColor = theme.text;
    _field.usesSingleLineMode = YES;
    _field.cell.scrollable = YES;
    _field.delegate = self;
    _field.frame = NSMakeRect(52, high - FieldHigh + 14, wide - 70, 26);
    NSBox *upper = [[NSBox alloc] initWithFrame:NSMakeRect(0, high - FieldHigh, wide, 1)], *lower = [[NSBox alloc] initWithFrame:NSMakeRect(0, FootHigh - 1, wide, 1)];
    upper.boxType = lower.boxType = NSBoxSeparator;

    _table = [MGWayTable new];
    [_table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"way"]];
    _table.tableColumns[0].width = wide;
    _table.headerView = nil;
    _table.style = NSTableViewStyleFullWidth;
    _table.rowHeight = RowHigh;
    _table.intercellSpacing = NSZeroSize;
    _table.backgroundColor = NSColor.clearColor;
    _table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;   // the row draws it, with its words in the right colour
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.action = @selector(clicked:);
    _table.accessibilityLabel = L(@"Result");
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, FootHigh, wide, high - FieldHigh - FootHigh)];
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.documentView = _table;
    scroll.automaticallyAdjustsContentInsets = NO;
    scroll.contentInsets = NSEdgeInsetsMake(4, 0, 4, 0);
    _nothing = MGLabel(L(@"Nothing found"), MGTheme.quiet);
    _nothing.alignment = NSTextAlignmentCenter;
    _nothing.frame = NSMakeRect(20, FootHigh + 12, wide - 40, 20);
    _foot = MGLabel(@"", MGTheme.quiet);
    _foot.font = [NSFont systemFontOfSize:11];
    _foot.alignment = NSTextAlignmentCenter;
    _foot.frame = NSMakeRect(18, 8, wide - 36, 16);
    for (NSView *v in @[glass, _field, upper]) v.autoresizingMask = NSViewMinYMargin;
    scroll.autoresizingMask = NSViewHeightSizable;
    for (NSView *v in @[glass, _field, upper, scroll, _nothing, lower, _foot]) { v.translatesAutoresizingMaskIntoConstraints = YES; [all addSubview:v]; }

    _completer = [[MGCompleter alloc] initWithField:_field];
    __weak MGGoToWindow *me = self;
    _completer.listed = ^(NSArray<NSString *> *names, NSInteger chosen) { [me showFolders:names chosen:chosen]; };
}

#pragma mark What is shown

- (void)setMode:(MGGoing)mode {
    _mode = mode;
    _field.stringValue = @"";
    _field.placeholderString = mode == MGGoingRecent ? L(@"Recent Folders") : mode == MGGoingBookmarks ? L(@"Bookmarks") : L(@"Folder, server or command");
    _field.accessibilityLabel = _field.placeholderString;
    _foot.stringValue = mode == MGGoingBookmarks ? L(@"Press a letter to open a bookmark") : [NSString stringWithFormat:L(@"Enter opens here · %@ in the other panel · Esc closes"), @"⌘↩"];
    // Among bookmarks a letter opens one at once, so the keyboard is not in the field.
    [self makeFirstResponder:mode == MGGoingBookmarks ? _table : _field];
    [self refresh];
}

- (void)refresh {
    NSString *text = _field.stringValue;
    if (_mode == MGGoingAnywhere && [MGCompleter isPath:text]) { _paths = YES; [_completer typed]; return; }
    _paths = NO;
    NSMutableArray<MGWayTo *> *all = [NSMutableArray array];
    BOOL empty = ![text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length;
    if (_mode == MGGoingBookmarks) { for (MGWayTo *w in _ways) if (w.way == MGWayBookmark) [all addObject:w]; }
    else if (_mode == MGGoingRecent) {
        for (MGWayTo *w in _ways) if (w.last && ![w.path isEqualToString:_here]) [all addObject:w];
        [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MGWayTo *a, MGWayTo *b) { return a.last > b.last ? NSOrderedAscending : a.last < b.last ? NSOrderedDescending : NSOrderedSame; }];
    } else if (empty) {
        for (MGWayTo *w in _ways) if (w.way == MGWayBookmark && all.count < MostBookmarks && ![w.path isEqualToString:_here]) [all addObject:w];
        for (MGWayTo *w in _ways) if (w.way == MGWayRecent && ![w.path isEqualToString:_here]) [all addObject:w];
    } else [all addObjectsFromArray:_ways];
    [self show:empty ? all : [MGGoTo find:text in:all now:time(NULL)] chosen:0];
}

- (void)showFolders:(NSArray<NSString *> *)names chosen:(NSInteger)chosen {
    if (!_paths) return;
    NSMutableArray<MGWayTo *> *all = [NSMutableArray array];
    for (NSString *name in names) { MGWayTo *w = [MGWayTo new]; w.way = UINT8_MAX; w.name = name; [all addObject:w]; }
    [self show:all chosen:chosen];
}

- (void)show:(NSArray<MGWayTo *> *)ways chosen:(NSInteger)row {
    _shown = ways;
    [_table reloadData];   // before the window asks for rows that are gone
    CGFloat high = FieldHigh + FootHigh + (ways.count ? MIN(MostRows, ways.count) * RowHigh + 8 : _paths ? 0 : 44);
    high = MIN(high, MAX(FieldHigh + FootHigh + 3 * RowHigh, NSHeight(_host.frame) - 110));
    NSRect frame = self.frame;
    if (NSHeight(frame) != high) [self setFrame:NSMakeRect(NSMinX(frame), _top - high, NSWidth(frame), high) display:YES];
    _nothing.hidden = ways.count > 0 || _paths;
    _nothing.stringValue = _mode == MGGoingBookmarks && !_field.stringValue.length ? L(@"No bookmarks yet") : L(@"Nothing found");
    [self select:ways.count ? row : -1];
    if (!_paths && _field.stringValue.length) NSAccessibilityPostNotificationWithUserInfo(self, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: ways.count ? [NSString stringWithFormat:L(@"Found: %@"), MGFormatCount(ways.count)] : _nothing.stringValue });
}

- (void)select:(NSInteger)row {
    if (row < 0) { [_table deselectAll:nil]; return; }
    [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:MIN(row, (NSInteger)_shown.count - 1)] byExtendingSelection:NO];
    [_table scrollRowToVisible:_table.selectedRow];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _shown.count; }
- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    MGWayRow *v = [t makeViewWithIdentifier:@"way" owner:nil] ?: [MGWayRow new];
    MGWayTo *w = _shown[row];
    v.identifier = @"way";
    v.way = w;
    v.text = _paths ? @"" : _field.stringValue;
    v.chosen = row == t.selectedRow;
    v.toolTip = w.shown ?: w.path;
    NSString *kind = [MGGoToWindow kindOf:w];
    v.accessibilityElement = YES;
    v.accessibilityRole = NSAccessibilityStaticTextRole;
    v.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", kind.length ? [NSString stringWithFormat:@"%@, %@", w.name, kind] : w.name, [NSString stringWithFormat:L(@"%@ of %@"), @(row + 1), @(_shown.count)]];
    v.needsDisplay = YES;
    return v;
}
- (void)tableViewSelectionDidChange:(NSNotification *)n {
    [_table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *view, NSInteger row) {
        MGWayRow *v = [view viewAtColumn:0];
        BOOL on = row == self->_table.selectedRow;
        if (v.chosen != on) { v.chosen = on; v.needsDisplay = YES; }
    }];
}

#pragma mark Keys

- (void)open:(BOOL)other {
    NSInteger row = _table.selectedRow;
    void (^chosen)(MGWayTo *, NSString *, BOOL) = _chosen;
    if (_paths) {
        NSString *path = _field.stringValue;
        [self leave];
        chosen(nil, path, other);
        return;
    }
    if (row < 0 || row >= (NSInteger)_shown.count) { NSBeep(); return; }
    MGWayTo *w = _shown[row];
    if (other && w.way == MGWayCommand) return;
    [self leave];
    chosen(w, nil, other);
}
- (void)clicked:(id)sender {
    if (_table.clickedRow < 0) return;
    if (_paths) { [_completer choose:_table.clickedRow]; return; }
    [self select:_table.clickedRow];
    [self open:(NSApp.currentEvent.modifierFlags & NSEventModifierFlagCommand) != 0];
}

/// Takes a folder out of the list of recent ones. A bookmark stays.
- (BOOL)forget {
    NSInteger row = _table.selectedRow;
    if (_field.stringValue.length || row < 0 || _shown[row].way != MGWayRecent) return NO;
    MGWayTo *w = _shown[row];
    [MGRecent.shared forget:w.path];
    NSMutableArray *ways = [_ways mutableCopy];
    [ways removeObjectIdenticalTo:w];
    _ways = ways;
    [self refresh];
    [self select:_shown.count ? row : -1];
    return YES;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event {
    if (event.type == NSEventTypeKeyDown && (event.modifierFlags & NSEventModifierFlagDeviceIndependentFlagsMask & ~(NSEventModifierFlagNumericPad | NSEventModifierFlagFunction | NSEventModifierFlagCapsLock)) == NSEventModifierFlagCommand) {
        NSString *key = event.charactersIgnoringModifiers;
        if ([key isEqualToString:@"p"]) { self.mode = _mode == MGGoingBookmarks ? MGGoingAnywhere : MGGoingBookmarks; return YES; }
        if ([key isEqualToString:@"\r"] || [key isEqualToString:@"\x03"]) { [self open:YES]; return YES; }
    }
    return [super performKeyEquivalent:event];
}

/// The keyboard is on the list of bookmarks.
- (void)keyDown:(NSEvent *)event {
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    NSInteger row = _table.selectedRow;
    switch (key) {
        case 0x1b: [self leave]; return;
        case NSCarriageReturnCharacter: case NSEnterCharacter: [self open:NO]; return;
        // From here on letters search.
        case NSUpArrowFunctionKey: case NSDownArrowFunctionKey: [self makeFirstResponder:_field]; [self select:_shown.count ? MAX(0, row + (key == NSUpArrowFunctionKey ? -1 : 1)) : -1]; return;
        case NSTabCharacter: case NSBackTabCharacter: [self makeFirstResponder:_field]; return;
    }
    if (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) return;
    NSString *path = [MGBookmarks pathOf:event.characters.length ? event.characters : nil];
    for (NSUInteger i = 0; path && i < _shown.count; i++) if ([_shown[i].path isEqualToString:path]) { [self select:i]; [self open:NO]; return; }
    NSBeep();
}
- (void)cancelOperation:(id)sender { [self leave]; }

- (void)controlTextDidChange:(NSNotification *)n { [self refresh]; }

- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command {
    if (command == @selector(cancelOperation:)) { [self leave]; return YES; }
    if (command == @selector(insertNewline:)) { [self open:NO]; return YES; }
    if (_paths) return [_completer command:command] || command == @selector(insertTab:) || command == @selector(insertBacktab:);
    NSInteger row = _table.selectedRow, last = (NSInteger)_shown.count - 1, page = MAX(1, (NSInteger)(NSHeight(_table.enclosingScrollView.frame) / RowHigh) - 1);
    if (command == @selector(moveUp:)) [self select:last < 0 ? -1 : row <= 0 ? last : row - 1];
    else if (command == @selector(moveDown:)) [self select:last < 0 ? -1 : row >= last ? 0 : row + 1];
    else if (command == @selector(scrollPageUp:) || command == @selector(pageUp:)) [self select:last < 0 ? -1 : MAX(0, row - page)];
    else if (command == @selector(scrollPageDown:) || command == @selector(pageDown:)) [self select:last < 0 ? -1 : MIN(last, row + page)];
    else if (command == @selector(deleteForward:)) return [self forget];
    else if (command != @selector(insertTab:) && command != @selector(insertBacktab:)) return NO;
    return YES;
}
@end
