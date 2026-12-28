#import "MGMain.h"
#import "MGGitWork.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

/// Command (also the identifier), label, and the colour it has when every icon has its own. Neighbours differ clearly, and
/// colours mean what they mean elsewhere: green adds, orange is an archive, blue looks for something.
static NSArray<NSArray *> *Tools(void) {
    return @[
        @[@"newFolder:", L(@"New Folder"), NSColor.systemGreenColor], @[@"search:", L(@"Search files (⇧⌘F)"), NSColor.systemBlueColor], @[@"siteManager:", L(@"FTP / SFTP"), NSColor.systemTealColor],
        @[@"photosFromPhone:", L(@"Photos from a phone"), NSColor.systemPinkColor],
        @[@"comparePanels:", L(@"Compare panels"), NSColor.systemRedColor], @[@"syncFolders:", L(@"Synchronize folders"), NSColor.systemTealColor],
        @[@"multiRename:", L(@"Rename many files"), NSColor.systemPurpleColor], @[@"pack:", L(@"Pack to ZIP"), NSColor.systemOrangeColor], @[@"unpack:", L(@"Unpack"), NSColor.systemBrownColor],
        @[@"checksums:", L(@"Checksums"), NSColor.systemIndigoColor], @[@"folderSizes:", L(@"Folder sizes"), NSColor.systemPinkColor],
        @[@"terminalHere:", L(@"Terminal here"), NSColor.systemGreenColor], @[@"toggleHidden:", L(@"Hidden files (⇧⌘.)"), NSColor.systemYellowColor], @[@"toggleDark:", L(@"Light / dark"), NSColor.systemOrangeColor],
        @[@"togglePreview:", L(@"Preview pane"), NSColor.systemIndigoColor],
        @[@"gitWindow:", L(@"Git: changes and history (⌘G)"), MGGitColor()],
    ];
}

NSColor *MGColorOf(NSString *action) {
    for (NSArray *t in Tools()) if ([t[0] isEqualToString:action]) return t[2];
    return nil;
}

NSArray<MGToolColor *> *MGToolColors(void) {
    NSMutableArray *all = [NSMutableArray array];
    NSArray *list = @[@[@"neutral", L(@"Black or white"), NSNull.null], @[@"theme", L(@"Color of the theme"), MGTheme.current.accent], @[@"each", L(@"Each its own color"), NSNull.null],
        @[@"blue", L(@"Blue|icons"), NSColor.systemBlueColor], @[@"green", L(@"Green|icons"), NSColor.systemGreenColor], @[@"orange", L(@"Orange|icons"), NSColor.systemOrangeColor],
        @[@"red", L(@"Red|icons"), NSColor.systemRedColor], @[@"pink", L(@"Pink|icons"), NSColor.systemPinkColor], @[@"purple", L(@"Purple|icons"), NSColor.systemPurpleColor]];
    for (NSArray *i in list) {
        MGToolColor *c = [MGToolColor new];
        c.name = i[0];
        c.title = i[1];
        c.color = i[2] == NSNull.null ? nil : i[2];
        [all addObject:c];
    }
    return all;
}
@implementation MGToolColor
- (NSImage *)swatch {
    NSArray<NSColor *> *colors = self.color ? @[self.color] : [self.name isEqualToString:@"each"] ? @[NSColor.systemRedColor, NSColor.systemOrangeColor, NSColor.systemGreenColor, NSColor.systemBlueColor]
        : @[NSColor.blackColor, NSColor.whiteColor];
    return [NSImage imageWithSize:NSMakeSize(14, 14) flipped:NO drawingHandler:^BOOL(NSRect all) {
        NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(all, 1, 1)];
        [NSGraphicsContext saveGraphicsState];
        [circle addClip];
        CGFloat w = all.size.width / colors.count;
        for (NSUInteger i = 0; i < colors.count; i++) { [colors[i] set]; NSRectFill(NSMakeRect(i * w, 0, w, all.size.height)); }
        [NSGraphicsContext restoreGraphicsState];
        [[NSColor.labelColor colorWithAlphaComponent:0.3] set];
        [circle stroke];
        return YES;
    }];
}
@end

@implementation MGToolButton
- (NSSize)intrinsicContentSize { return NSMakeSize(36, 32); }

/// nil for black or white.
- (NSColor *)color {
    NSString *choice = [NSUserDefaults.standardUserDefaults stringForKey:@"toolbarColor"];
    if ([choice isEqualToString:@"each"]) return self.own;
    for (MGToolColor *c in MGToolColors()) if ([c.name isEqualToString:choice]) return c.color;
    return nil;
}

- (void)viewWillMoveToWindow:(NSWindow *)window {
    [super viewWillMoveToWindow:window];
    NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
    for (NSNotificationName name in @[NSWindowDidBecomeMainNotification, NSWindowDidResignMainNotification]) {
        [center removeObserver:self name:name object:nil];
        if (window) [center addObserver:self selector:@selector(windowChanged:) name:name object:window];
    }
}
- (void)windowChanged:(NSNotification *)n { self.needsDisplay = YES; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (void)drawRect:(NSRect)dirty {
    NSColor *color = self.color, *light = color ?: MGTheme.current.text;
    // Pointed at: clearly lit. Switched on: lit all the time, a little less.
    CGFloat glow = !self.enabled ? 0 : self.highlighted ? 0.32 : self.pointedAt ? 0.2 : self.on ? 0.13 : 0;
    if (glow > 0) {
        [[light colorWithAlphaComponent:glow] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 1, 1) xRadius:15 yRadius:15] fill];
    }
    CGFloat strength = !self.enabled ? 0.3 : self.window.mainWindow || !self.window ? 1 : 0.5;
    NSImage *image;
    if (color) image = MGNeon(self.image, 16, color);
    else {
        NSImageSymbolConfiguration *look = [[NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightMedium]
            configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[MGTheme.current.text]]];
        image = [self.image imageWithSymbolConfiguration:look];
    }
    NSSize size = image.size;
    NSRect all = self.bounds;
    [image drawInRect:[self backingAlignedRect:NSMakeRect(NSMidX(all) - size.width / 2, NSMidY(all) - size.height / 2, size.width, size.height) options:NSAlignAllEdgesNearest]
             fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:strength respectFlipped:YES hints:nil];
}
@end

/// Knows whether its command is switched on; macOS asks it whenever something happened in the window.
@interface MGToolItem : NSToolbarItem
@end
@implementation MGToolItem
- (void)validate {
    MGToolButton *b = (MGToolButton *)self.view;
    if ([self.itemIdentifier isEqualToString:@"gitWindow:"]) {   // only inside of a repository
        BOOL hidden = !((MGMain *)self.menuFormRepresentation.target).active.repo;
        if (@available(macOS 15, *)) { if (self.hidden != hidden) self.hidden = hidden; }
        else if (b.hidden != hidden) b.hidden = self.menuFormRepresentation.hidden = hidden;
        return;
    }
    BOOL on = [self.itemIdentifier isEqualToString:@"toggleHidden:"] ? [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"]
        : [self.itemIdentifier isEqualToString:@"togglePreview:"] && [NSUserDefaults.standardUserDefaults boolForKey:@"preview"];
    if (b.on == on) return;
    b.on = on;
    b.needsDisplay = YES;
    b.accessibilityValue = on ? @1 : @0;
}
@end

@implementation MGMain (Toolbar)

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)t {
    NSMutableArray *ids = [@[NSToolbarToggleSidebarItemIdentifier, NSToolbarSidebarTrackingSeparatorItemIdentifier, NSToolbarFlexibleSpaceItemIdentifier, @"gitWindow:"] mutableCopy];   // Git comes and goes, so it stands where nothing else moves
    for (NSArray *group in @[@[@"newFolder:", @"search:", @"siteManager:", @"photosFromPhone:"], @[@"comparePanels:", @"syncFolders:", @"multiRename:"],
                             @[@"pack:", @"unpack:", @"checksums:", @"folderSizes:"], @[@"terminalHere:", @"toggleHidden:", @"toggleDark:", @"togglePreview:"]]) {
        if (ids.count > 3) [ids addObject:NSToolbarSpaceItemIdentifier];
        [ids addObjectsFromArray:group];
    }
    return ids;
}

- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)t {
    NSMutableArray *ids = [@[NSToolbarToggleSidebarItemIdentifier, NSToolbarSidebarTrackingSeparatorItemIdentifier, NSToolbarFlexibleSpaceItemIdentifier, NSToolbarSpaceItemIdentifier] mutableCopy];
    for (NSArray *i in Tools()) [ids addObject:i[0]];
    return ids;
}

- (NSToolbarItem *)toolbar:(NSToolbar *)t itemForItemIdentifier:(NSString *)identifier willBeInsertedIntoToolbar:(BOOL)inserted {
    for (NSArray *i in Tools()) {
        if (![i[0] isEqualToString:identifier]) continue;
        SEL action = NSSelectorFromString(identifier);
        __weak MGMain *me = self;
        MGToolButton *b = [MGToolButton title:@"" run:^{ [NSApp sendAction:action to:me from:nil]; }];
        b.image = MGSymbol(MGSymbolOf(identifier), i[1]);
        b.own = i[2];
        b.toolTip = b.accessibilityLabel = i[1];
        b.refusesFirstResponder = YES;
        MGToolItem *item = [[MGToolItem alloc] initWithItemIdentifier:identifier];
        item.view = b;
        item.label = item.paletteLabel = item.toolTip = i[1];
        NSMenuItem *menu = [[NSMenuItem alloc] initWithTitle:i[1] action:action keyEquivalent:@""];   // when the window is too narrow
        menu.target = self;
        MGMenuImage(menu, b.image);
        item.menuFormRepresentation = menu;
        // In a narrow window the others move behind the arrow first.
        if ([@[@"newFolder:", @"search:", @"comparePanels:", @"syncFolders:", @"multiRename:", @"pack:", @"toggleHidden:", @"togglePreview:"] containsObject:identifier])
            item.visibilityPriority = NSToolbarItemVisibilityPriorityHigh;
        [item validate];
        return item;
    }
    return nil;
}

- (void)useToolbarColor:(NSMenuItem *)sender {
    [NSUserDefaults.standardUserDefaults setObject:sender.representedObject forKey:@"toolbarColor"];
    [self recolorToolbar];
}

- (void)showGitTool { for (NSToolbarItem *i in self.window.toolbar.items) if ([i.itemIdentifier isEqualToString:@"gitWindow:"]) [i validate]; }
- (void)recolorToolbar { for (NSToolbarItem *i in self.window.toolbar.items) { [i validate]; i.view.needsDisplay = YES; } }
@end
