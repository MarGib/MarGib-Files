#import "NCMain.h"
#import "NCEditor.h"
#import "NCLocalization.h"
#import "NCUI.h"

@implementation NCMain {
    NSSplitView *_split;
    NSTextField *_command, *_prompt, *_toast;
    NSView *_toastBox;
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        @"confirmDelete": @YES, @"autoSizes": @YES, @"bufferKB": @1024, @"fontSize": @13, @"sortKey": @(NCSortModified),
        @"NSInitialToolTipDelay": @400,
    }];
    return self;
}

- (NCPanel *)other { return _active == _left ? _right : _left; }

#pragma mark Life cycle

- (void)applicationWillFinishLaunching:(NSNotification *)n {
    (void)NCTheme.current;   // sets the appearance before the first window
    [self buildMenus];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1240, 780)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable
          backing:NSBackingStoreBuffered defer:YES];
    _window.title = @"MarGibFiles";
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    _window.tabbingMode = NSWindowTabbingModeDisallowed;
    _window.contentMinSize = NSMakeSize(760, 420);
    _window.titlebarAppearsTransparent = YES;   // lets the colour of the theme reach the top
    _window.toolbarStyle = NSWindowToolbarStyleUnified;
    if (![_window setFrameUsingName:@"main"]) [_window center];
    _window.frameAutosaveName = @"main";

    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *home = NSHomeDirectory();
    NSString *left = [d stringForKey:@"left"], *right = [d stringForKey:@"right"];   // -left and -right on the command line
    [self buildWithLeft:left ? @[left] : [d stringArrayForKey:@"leftTabs"] ?: @[home] at:left ? 0 : [d integerForKey:@"leftTab"]
                  right:right ? @[right] : [d stringArrayForKey:@"rightTabs"] ?: @[[home stringByAppendingPathComponent:@"Downloads"]]
                     at:right ? 0 : [d integerForKey:@"rightTab"]
            rightActive:[d boolForKey:@"rightActive"]];
    [_window makeKeyAndOrderFront:nil];
    // The tests leave the focus with whatever the user is doing.
    if (!NSClassFromString(@"NCUITests")) [NSApp activateIgnoringOtherApps:YES];

    NSNotificationCenter *ws = NSWorkspace.sharedWorkspace.notificationCenter;
    for (NSNotificationName name in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification])
        [ws addObserver:self selector:@selector(volumesChanged:) name:name object:nil];
}

- (void)volumesChanged:(NSNotification *)n { [_left refreshVolumes]; [_right refreshVolumes]; }

- (void)saveSession {
    if (!_left) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:_left.tabPaths forKey:@"leftTabs"];
    [d setObject:_right.tabPaths forKey:@"rightTabs"];
    [d setInteger:_left.selectedTab forKey:@"leftTab"];
    [d setInteger:_right.selectedTab forKey:@"rightTab"];
    [d setBool:_active == _right forKey:@"rightActive"];
}

- (BOOL)applicationShouldHandleReopen:(NSApplication *)app hasVisibleWindows:(BOOL)visible {
    if (!visible) [_window makeKeyAndOrderFront:nil];
    return YES;
}

- (void)application:(NSApplication *)app openURLs:(NSArray<NSURL *> *)urls {
    for (NSURL *u in urls) if (u.isFileURL) [_active go:[NCFileOps isFolder:u.path] ? u.path : u.path.stringByDeletingLastPathComponent];
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }
- (BOOL)windowShouldClose:(NSWindow *)w { [NSApp terminate:nil]; return NO; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (![NCEditor allSaved]) return NSTerminateCancel;
    [self saveSession];
    if (!_queue.busy) return NSTerminateNow;
    NCAsk(_window, L(@"Files are still being copied.", @"Pliki są jeszcze kopiowane."), L(@"Quitting cancels the transfer. Files copied so far stay.", @"Zamknięcie anuluje transfer. Skopiowane już pliki zostaną."),
          @[L(@"Cancel transfer and quit", @"Anuluj transfer i zamknij"), L(@"Keep copying", @"Kopiuj dalej")], YES, ^(NSInteger i) {
        if (i) { [NSApp replyToApplicationShouldTerminate:NO]; return; }
        [self->_queue cancelAll];
        // The worker removes its temporary file after noticing the cancel.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [NSApp replyToApplicationShouldTerminate:YES]; });
    });
    return NSTerminateLater;
}

#pragma mark Window

- (void)buildWithLeft:(NSArray *)leftTabs at:(NSInteger)leftTab right:(NSArray *)rightTabs at:(NSInteger)rightTab rightActive:(BOOL)rightActive {
    NCTheme *theme = NCTheme.current;
    _window.backgroundColor = theme.chrome;
    _left = [[NCPanel alloc] initWithOwner:self name:L(@"Left panel", @"Lewy panel") key:@"left" tabs:leftTabs selected:leftTab];
    _right = [[NCPanel alloc] initWithOwner:self name:L(@"Right panel", @"Prawy panel") key:@"right" tabs:rightTabs selected:rightTab];
    _preview = [NCPreview new];
    [_preview.widthAnchor constraintGreaterThanOrEqualToConstant:180].active = YES;
    _split = [NSSplitView new];
    _split.vertical = YES;
    _split.dividerStyle = NSSplitViewDividerStyleThin;
    for (NSView *v in @[_left, _right, _preview]) [_split addArrangedSubview:v];
    [_split setHoldingPriority:260 forSubviewAtIndex:2];
    [_split setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _split.autosaveName = @"panels";
    _preview.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:@"preview"];   // after the autosave, which remembers hidden views too

    _queue = [NCQueue new];
    _prompt = NCLabel(@"", theme.dim);
    _prompt.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    [_prompt.widthAnchor constraintLessThanOrEqualToConstant:260].active = YES;
    _command = NCField(@"", L(@"Command for Terminal, or cd folder", @"Polecenie dla Terminala albo cd folder"), 200);
    _command.font = _prompt.font;
    _command.target = self;
    _command.action = @selector(commandEntered:);
    ((NSTextFieldCell *)_command.cell).sendsActionOnEndEditing = NO;
    _command.accessibilityLabel = L(@"Command", @"Polecenie");
    NSStackView *commandRow = NCRow(@[_prompt, _command]);

    NSMutableArray *keys = [NSMutableArray array];
    const struct { NSString *key, *text; SEL action; } functions[] = {
        { @"F2", T(@"F2"), @selector(rename:) }, { @"F3", T(@"F3"), @selector(view:) }, { @"F4", T(@"F4"), @selector(edit:) },
        { @"F5", T(@"F5"), @selector(copyToOther:) }, { @"F6", T(@"F6"), @selector(moveToOther:) }, { @"F7", T(@"F7"), @selector(newFolder:) },
        { @"F8", T(@"F8"), @selector(moveToTrash:) }, { L(@"Space", @"Spacja"), T(@"Space"), @selector(quickLook:) },
    };
    __weak NCMain *me = self;
    for (size_t i = 0; i < sizeof functions / sizeof *functions; i++) {
        SEL action = functions[i].action;
        NCButton *b = [NCButton title:@"" run:^{ [NSApp sendAction:action to:me from:nil]; }];
        NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:[functions[i].key stringByAppendingString:@"  "]
            attributes:@{ NSForegroundColorAttributeName: theme.accent, NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold] }];
        [title appendAttributedString:[[NSAttributedString alloc] initWithString:functions[i].text
            attributes:@{ NSForegroundColorAttributeName: theme.text, NSFontAttributeName: [NSFont systemFontOfSize:12] }]];
        b.attributedTitle = title;
        b.accessibilityLabel = functions[i].text;
        b.refusesFirstResponder = YES;
        [b setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [keys addObject:b];
    }
    NSStackView *keyRow = NCRow(keys);
    keyRow.distribution = NSStackViewDistributionFillEqually;
    keyRow.spacing = 6;

    NSStackView *all = NCColumn(@[_split, _queue, commandRow, keyRow]);
    all.spacing = 6;
    all.edgeInsets = NSEdgeInsetsMake(4, 0, 10, 0);
    all.alignment = NSLayoutAttributeCenterX;
    [_split.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-8].active = YES;
    for (NSLayoutConstraint *c in all.constraints)
        if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all && c.firstItem != _split) c.constant = c.firstItem == _queue ? 0 : -16;

    _toast = NCLabel(@"", NSColor.whiteColor);
    _toastBox = [NSView new];
    _toastBox.wantsLayer = YES;
    _toastBox.layer.backgroundColor = [NSColor colorWithSRGBRed:0.2 green:0.22 blue:0.27 alpha:0.97].CGColor;
    _toastBox.layer.cornerRadius = 9;
    _toastBox.alphaValue = 0;
    _toastBox.translatesAutoresizingMaskIntoConstraints = _toast.translatesAutoresizingMaskIntoConstraints = NO;
    [_toastBox addSubview:_toast];
    NSView *content = [NSView new];
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:all];
    [content addSubview:_toastBox];
    [NSLayoutConstraint activateConstraints:@[
        [all.leadingAnchor constraintEqualToAnchor:content.leadingAnchor], [all.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [all.topAnchor constraintEqualToAnchor:content.topAnchor], [all.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [_toast.leadingAnchor constraintEqualToAnchor:_toastBox.leadingAnchor constant:16], [_toast.trailingAnchor constraintEqualToAnchor:_toastBox.trailingAnchor constant:-16],
        [_toast.topAnchor constraintEqualToAnchor:_toastBox.topAnchor constant:10], [_toast.bottomAnchor constraintEqualToAnchor:_toastBox.bottomAnchor constant:-10],
        [_toastBox.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20], [_toastBox.bottomAnchor constraintEqualToAnchor:_split.bottomAnchor constant:-40],
        [_toastBox.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor multiplier:0.8]]];
    NSRect frame = _window.frame;
    _window.contentView = content;
    [_window setFrame:frame display:NO];

    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:[@"main-" stringByAppendingString:NCLanguage.current]];
    toolbar.delegate = self;
    toolbar.allowsUserCustomization = YES;
    toolbar.autosavesConfiguration = YES;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    _window.toolbar = toolbar;

    _active = nil;
    NCPanel *first = rightActive ? _right : _left;
    [self panelBecameActive:first];
    _window.initialFirstResponder = nil;
    [first focusList];
}

- (void)rebuild {
    [self saveSession];
    [self buildMenus];
    [self buildWithLeft:_left.tabPaths at:_left.selectedTab right:_right.tabPaths at:_right.selectedTab rightActive:_active == _right];
}

- (void)windowDidBecomeKey:(NSNotification *)n { if (!_window.attachedSheet && _window.firstResponder == _window) [_active focusList]; }

#pragma mark Toolbar

/// Identifier (also the action), symbol, label. "|" stands for free space.
static NSArray<NSArray<NSString *> *> *ToolbarItems(void) {
    return @[
        @[@"siteManager:", @"network", L(@"FTP / SFTP", @"FTP / SFTP")],
        @[@"search:", @"magnifyingglass", L(@"Search files (⇧⌘F)", @"Szukaj plików (⇧⌘F)")],
        @[@"syncFolders:", @"arrow.triangle.2.circlepath", L(@"Synchronize folders", @"Synchronizuj foldery")],
        @[@"comparePanels:", @"arrow.left.arrow.right.square", L(@"Compare panels", @"Porównaj panele")],
        @[@"multiRename:", @"character.cursor.ibeam", L(@"Rename many files", @"Zmień wiele nazw")],
        @[@"folderSizes:", @"chart.pie", L(@"Folder sizes", @"Rozmiary folderów")],
        @[@"checksums:", @"number", L(@"Checksums", @"Sumy kontrolne")],
        @[@"pack:", @"archivebox", L(@"Pack to ZIP", @"Spakuj do ZIP")],
        @[@"unpack:", @"shippingbox", L(@"Unpack", @"Rozpakuj")],
        @[@"terminalHere:", @"terminal", L(@"Terminal here", @"Terminal tutaj")],
        @[@"toggleHidden:", @"eye", L(@"Hidden files (⇧⌘.)", @"Ukryte pliki (⇧⌘.)")],
        @[@"toggleDark:", @"circle.lefthalf.filled", L(@"Light / dark", @"Jasny / ciemny")],
        @[@"togglePreview:", @"sidebar.right", L(@"Preview pane", @"Panel podglądu")],
    ];
}

- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)t {
    NSMutableArray *ids = [@[NSToolbarFlexibleSpaceItemIdentifier] mutableCopy];
    for (NSArray *i in ToolbarItems()) {
        if ([@[@"pack:", @"toggleHidden:"] containsObject:i[0]]) [ids addObject:NSToolbarSpaceItemIdentifier];
        [ids addObject:i[0]];
    }
    return ids;
}

- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)t {
    return [[ToolbarItems() valueForKey:@"firstObject"] arrayByAddingObjectsFromArray:@[NSToolbarFlexibleSpaceItemIdentifier, NSToolbarSpaceItemIdentifier]];
}

- (NSToolbarItem *)toolbar:(NSToolbar *)t itemForItemIdentifier:(NSString *)identifier willBeInsertedIntoToolbar:(BOOL)inserted {
    for (NSArray *i in ToolbarItems()) {
        if (![i[0] isEqualToString:identifier]) continue;
        NSToolbarItem *item = [[NSToolbarItem alloc] initWithItemIdentifier:identifier];
        item.label = item.paletteLabel = item.toolTip = i[2];
        item.image = NCSymbol(i[1], i[2]);
        item.bordered = YES;
        item.target = self;
        item.action = NSSelectorFromString(identifier);
        return item;
    }
    return nil;
}

#pragma mark Panels

- (void)panelBecameActive:(NCPanel *)panel {
    if (_active == panel) return;
    _active = panel;
    _left.active = panel == _left;
    _right.active = panel == _right;
    [self showFolder];
    [self panelChangedSelection:panel];
}

- (void)showFolder {
    NSString *path = _active.path ?: @"";
    _prompt.stringValue = [path.stringByAbbreviatingWithTildeInPath stringByAppendingString:@" ❯"];
    _window.subtitle = path;
}

- (void)panelChangedFolder:(NCPanel *)panel {
    if (panel == _active) [self showFolder];
}

- (void)panelChangedSelection:(NCPanel *)panel {
    if (panel != _active) return;
    if (!_preview.hidden) [_preview show:panel.cursor];
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible) [QLPreviewPanel.sharedPreviewPanel reloadData];
}

- (void)panel:(NCPanel *)panel dropped:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move {
    [self panelBecameActive:panel];
    if (panel.place.site) [self upload:paths to:panel.place];
    else [self transfer:paths to:folder move:move];
}

- (void)panel:(NCPanel *)panel failed:(NSError *)error {
    BOOL denied = [error.domain isEqualToString:NSPOSIXErrorDomain] && (error.code == EPERM || error.code == EACCES);
    if (!denied) { NCShowError(_window, error); return; }
    NCAsk(_window, L(@"macOS does not allow reading this folder.", @"macOS nie pozwala czytać tego folderu."),
          [NSString stringWithFormat:L(@"%@\n\nYou can allow it in System Settings › Privacy & Security › Files and Folders, or Full Disk Access.",
                                       @"%@\n\nMożesz na to pozwolić w Ustawieniach systemowych › Prywatność i ochrona › Pliki i foldery albo Pełny dostęp do dysku."), error.userInfo[NSFilePathErrorKey]],
          @[L(@"Open Settings", @"Otwórz Ustawienia"), L(@"Close", @"Zamknij")], NO, ^(NSInteger i) {
        if (!i) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"]];
    });
}

- (void)panel:(NCPanel *)panel open:(NCItem *)item { [self openItem:item]; }
- (NSMenu *)contextMenuForPanel:(NCPanel *)panel { return [self menuForPanel:panel]; }
- (NSMenu *)bookmarksMenuForPanel:(NCPanel *)panel { return [self bookmarksFor:panel]; }
- (void)panelWantsOppositeFolder:(NCPanel *)panel { [(panel == _left ? _right : _left) goTo:panel.place select:nil]; }
- (void)reloadBoth { [_left reload]; [_right reload]; }
- (void)focusOther { [self.other focusList]; }
- (void)commandEntered:(id)sender {
    NSString *command = [_command.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!command.length) return;
    _command.stringValue = @"";
    [self runCommand:command];
}

#pragma mark Messages

- (void)toast:(NSString *)text {
    _toast.stringValue = text;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideToast) object:nil];
    _toastBox.animator.alphaValue = 1;
    [self performSelector:@selector(hideToast) withObject:nil afterDelay:3];
    NSAccessibilityPostNotificationWithUserInfo(_window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
}

- (void)hideToast { _toastBox.animator.alphaValue = 0; }

- (void)run:(NSString *)title work:(NSString *(^)(NSError **))work {
    [self toast:title];
    __block NSError *error;
    __block NSString *result;
    NCBackground(^{ NSError *e; result = work(&e); error = e; }, ^{
        [self reloadBoth];
        if (result) [self toast:result]; else NCShowError(self.window, error);
    });
}
@end
