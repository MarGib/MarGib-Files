#import "NCMain.h"
#import "NCHelp.h"
#import "NCPhone.h"
#import "NCEditor.h"
#import "NCInstall.h"
#import "NCLocalization.h"
#import "NCUI.h"
#import "NCVisuals.h"
#import "NCUpdate.h"
#import "NCUpdateBar.h"

/// The button of macOS in the toolbar asks the split view; it passes the wish on, see -toggleSidebar: of NCMain.
@interface NCOuterSplit : NSSplitViewController
@property (copy) NCBlock toggled;
@end
@implementation NCOuterSplit
- (void)toggleSidebar:(id)sender { self.toggled(); }
@end

/// A click anywhere in a panel makes it the active one, before the click does its own work: on the path, a button, a tab or free space.
@interface NCMainWindow : NSWindow
@property (copy) void (^pressed)(NSView *view);
@end
@implementation NCMainWindow
- (void)sendEvent:(NSEvent *)e {
    if ((e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeRightMouseDown) && !self.attachedSheet)
        self.pressed([self.contentView.superview hitTest:e.locationInWindow]);
    [super sendEvent:e];
}
@end

/// The panels have frames of their own, so the gap between them needs no line.
@interface NCSplit : NSSplitView
@end
@implementation NCSplit
- (NSColor *)dividerColor { return NSColor.clearColor; }
@end

@implementation NCMain {
    NSSplitView *_split;
    NSTextField *_command, *_prompt, *_toast;
    NSView *_toastBox;
    NSStackView *_commandRow;
    NCButtonBar *_keyRow;
    NCOuterSplit *_outer;   // the sidebar and the rest
    NCSidebar *_sidebar;
    BOOL _welcoming;        // the window about the folders is open since the start
    BOOL _sidebarHidden;             // what the user asked for last
    NSImageView *_toastIcon;
    NCProgressBar *_toastBar;
    NSLayoutConstraint *_toastPlace;
    BOOL _showsFn;
    NCUpdateBar *_updateBar;
    BOOL _checking;         // for a new version, asked from the menu
    NSUInteger _working;    // how many tasks of run:work: are not finished
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        @"confirmDelete": @NO, @"keyBar": @YES, @"NSFullScreenMenuItemEverywhere": @NO, @"autoSizes": @YES, @"updates": @YES, @"foldersFirst": @YES, @"attributes": @NO, @"toolbarColor": @"neutral", @"typeToFilter": @YES, @"bufferKB": @1024, @"fontSize": @13, @"sortKey": @(NCSortModified),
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
    if (!NSClassFromString(@"NCUITests") && [NCInstall offer]) { [NSApp terminate:nil]; return; }
    NCMainWindow *window = [[NCMainWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1240, 780)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:YES];
    __weak NCMain *me = self;
    window.pressed = ^(NSView *view) { if ([view isDescendantOf:me.other]) [me.other focusList]; };
    _window = window;
    _window.title = @"MarGib Files";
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
    // One question for all folders comes first. Until it is answered no folder is opened that macOS would ask about by itself.
    BOOL away = [d boolForKey:@"accessAway"];   // back from System Settings: the permissions are checked without a click
    [d removeObjectForKey:@"accessAway"];
    BOOL answered = self.accessAnswered, welcome = !NSClassFromString(@"NCUITests") && (away || !answered) && !NCDirectory.hasFullAccess;
#ifdef NC_UPDATE_TRIAL
    welcome = NO;   // nobody would answer it
#endif
    NSArray<NSString *> *(^open)(NSArray<NSString *> *) = ^(NSArray<NSString *> *paths) {
        NSMutableArray *result = [NSMutableArray array];
        for (NSString *p in paths) [result addObject:welcome && [NCDirectory isGuarded:p] ? home : p];
        return result;
    };
    [self buildWithLeft:open(left ? @[left] : [d stringArrayForKey:@"leftTabs"] ?: @[home]) at:left ? 0 : [d integerForKey:@"leftTab"]
                  right:open(right ? @[right] : [d stringArrayForKey:@"rightTabs"] ?: @[[home stringByAppendingPathComponent:@"Downloads"]])
                     at:right ? 0 : [d integerForKey:@"rightTab"]
            rightActive:[d boolForKey:@"rightActive"]];
    [_window makeKeyAndOrderFront:nil];
    // The tests leave the focus with whatever the user is doing.
    if (!NSClassFromString(@"NCUITests")) [NSApp activateIgnoringOtherApps:YES];
    if (welcome) {
        NSString *(^saved)(NSString *) = ^NSString *(NSString *side) {
            NSArray<NSString *> *tabs = [d stringArrayForKey:[side stringByAppendingString:@"Tabs"]];
            NSUInteger i = (NSUInteger)[d integerForKey:[side stringByAppendingString:@"Tab"]];
            return i < tabs.count ? tabs[i] : [side isEqualToString:@"right"] ? [home stringByAppendingPathComponent:@"Downloads"] : home;
        };
        NSString *wantedLeft = saved(@"left"), *wantedRight = saved(@"right");
        _welcoming = YES;
        [self askForFolders:self.guardedFolders now:away read:nil then:^{   // back to where the user was
            self->_welcoming = NO;
            for (NSString *p in NCDirectory.allowedFolders) {
                if (!left && ([wantedLeft isEqualToString:p] || [wantedLeft hasPrefix:[p stringByAppendingString:@"/"]])) [self->_left goTo:[NCPlace path:wantedLeft] select:[NCPanel savedFileFor:wantedLeft key:@"left"]];
                if (!right && ([wantedRight isEqualToString:p] || [wantedRight hasPrefix:[p stringByAppendingString:@"/"]])) [self->_right goTo:[NCPlace path:wantedRight] select:[NCPanel savedFileFor:wantedRight key:@"right"]];
            }
        }];
    } else if (away) {
        [self toast:L(@"All folders are open to MarGib Files.") symbol:@"checkmark.circle.fill" color:NSColor.systemGreenColor busy:NO];
    }

    NSNotificationCenter *ws = NSWorkspace.sharedWorkspace.notificationCenter;
    [ws addObserver:self selector:@selector(displayOptionsChanged:) name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    for (NSNotificationName name in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification])
        [ws addObserver:self selector:@selector(volumesChanged:) name:name object:nil];
    // Not needed for the first picture, so it does not delay it.
    if (!NSClassFromString(@"NCUITests")) for (NSString *later in @[@"watchPhones", @"watchUpdates"]) [self performSelector:NSSelectorFromString(later) withObject:nil afterDelay:1];
}

/// The user may have been in System Settings and changed what the function keys do.
- (void)applicationDidBecomeActive:(NSNotification *)n {
    if (_window && _showsFn != NCNeedsFn()) [self rebuild];
    [_sidebar measure];
}

/// More or less contrast, more or less motion.
- (void)displayOptionsChanged:(NSNotification *)n { [NCTheme use:NCTheme.current.name]; [self rebuild]; }

- (void)volumesChanged:(NSNotification *)n {
    [self placesChanged];
    NSString *path = [n.userInfo[NSWorkspaceVolumeURLKey] path];
    if ([path hasPrefix:@"/Volumes/"] && [n.name isEqualToString:NSWorkspaceDidMountNotification])
        [self toast:[NSString stringWithFormat:L(@"Connected: %@"), [NSFileManager.defaultManager displayNameAtPath:path]] symbol:@"externaldrive.fill.badge.checkmark" color:NSColor.systemGreenColor busy:NO];
}

- (void)watchPhones {
    __weak NCMain *me = self;
    NCPhones.shared.changed = ^(NCPhone *arrived) {
        NCMain *app = me;
        if (!app) return;
        app->_sidebar.phones = NCPhones.shared.phones;
        if (arrived) [app toast:[NSString stringWithFormat:L(@"Connected: %@"), arrived.name] symbol:@"iphone" color:NSColor.systemGreenColor busy:NO];
    };
    [NCPhones.shared start];
}

/// Nothing is running that a restart would interrupt, and no question is open.
- (BOOL)idle { return !_queue.busy && !_working && !_window.attachedSheet && !NSApp.modalWindow; }

- (void)watchUpdates {
    __weak NCMain *me = self;
    [NCUpdate welcome:^(NSString *text, BOOL worked) {
        if (worked) [me toast:text symbol:@"checkmark.circle.fill" color:NSColor.systemGreenColor busy:NO];
        else NCAlert(me.window, L(@"MarGib Files was not updated."), text);
    }];
    [self followUpdates];
    [NCUpdate.shared startWhile:^BOOL{ return [NSUserDefaults.standardUserDefaults boolForKey:@"updates"]; }];
}

- (void)followUpdates {
    __weak NCMain *me = self;
    NCUpdate *update = NCUpdate.shared;
    update.changed = ^{ NCMain *app = me; if (app) [app->_updateBar update]; };
    update.idle = ^BOOL{ return me.idle; };
    update.quit = ^{ [NSApp terminate:nil]; };
    update.failed = ^(NSError *error) { NCAlert(me.window, L(@"MarGib Files was not updated."), error.localizedDescription); };
}

/// Asked by hand, so there is always an answer: a window that stays until it is read. The bar goes on by itself.
- (void)checkForUpdates:(id)sender {
    NCUpdate *update = NCUpdate.shared;
    if (_checking) return;
    if (update.state > NCUpdateAvailable) { [self toast:_updateBar.accessibilityLabel]; return; }   // it is already on its way
    _checking = YES;
    [self toast:L(@"Looking for a new version…") symbol:@"arrow.triangle.2.circlepath" color:NCTheme.current.accent busy:YES];
    [update check:^(NSError *error) {
        self->_checking = NO;
        [self hideToast];
        if (error) NCAlert(self.window, error.localizedDescription, L(@"Check the internet connection."));
        else if (!update.found) NCAlert(self.window, [NSString stringWithFormat:L(@"You have the newest version, %@."), @NC_VERSION], nil);
        else NCAsk(self.window, [NSString stringWithFormat:L(@"MarGib Files %@ is available."), update.found.version],
            [NSString stringWithFormat:L(@"You have version %@. Folders, tabs, theme and settings stay."), @NC_VERSION],
            @[L(@"Update and Restart"), L(@"Not Now")], NO, ^(NSInteger button) { if (!button) [update install]; });
    }];
}

- (void)applicationWillTerminate:(NSNotification *)n { [NCUpdate.shared finish]; }

- (void)placesChanged {
    [_sidebar reload];
    [_left showBookmark];
    [_right showBookmark];
}

- (BOOL)showsSidebar { return !_outer.splitViewItems.firstObject.collapsed; }
/// The end of one animation must not undo a second press that came while it was running: the last wish counts.
- (void)toggleSidebar:(id)sender {
    NSSplitViewItem *bar = _outer.splitViewItems.firstObject;
    BOOL hide = _sidebarHidden = !bar.collapsed;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        if (!NCMotion()) context.duration = 0;
        bar.animator.collapsed = hide;
    } completionHandler:^{ if (bar.collapsed != self->_sidebarHidden) bar.collapsed = self->_sidebarHidden; }];
}

- (void)toggleKeyBar:(id)sender { self.showsKeyBar = !self.showsKeyBar; }
- (BOOL)showsKeyBar { return !_keyRow.hidden; }
- (void)setShowsKeyBar:(BOOL)shows {
    _keyRow.hidden = !shows;
    [NSUserDefaults.standardUserDefaults setBool:shows forKey:@"keyBar"];
}

- (BOOL)showsCommandLine { return !_commandRow.hidden; }
- (void)setShowsCommandLine:(BOOL)shows {
    _commandRow.hidden = !shows;
    [NSUserDefaults.standardUserDefaults setBool:shows forKey:@"commandLine"];
    if (shows) [_window makeFirstResponder:_command]; else [_active focusList];
}
- (void)toggleCommandLine:(id)sender { self.showsCommandLine = !self.showsCommandLine; }

- (void)saveSession {
    if (_welcoming) return;   // the folders of the last time are not open yet
    if (!_left) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setObject:_left.tabPaths forKey:@"leftTabs"];
    [d setObject:_right.tabPaths forKey:@"rightTabs"];
    [d setInteger:_left.selectedTab forKey:@"leftTab"];
    [d setInteger:_right.selectedTab forKey:@"rightTab"];
    [d setBool:_active == _right forKey:@"rightActive"];
    [_left saveState];
    [_right saveState];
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
    NCAsk(_window, L(@"Files are still being copied."), L(@"Quitting cancels the transfer. Files copied so far stay."),
          @[L(@"Cancel transfer and quit"), L(@"Keep copying")], YES, ^(NSInteger i) {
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
    _left = [[NCPanel alloc] initWithOwner:self name:L(@"Left panel") key:@"left" tabs:leftTabs selected:leftTab];
    _right = [[NCPanel alloc] initWithOwner:self name:L(@"Right panel") key:@"right" tabs:rightTabs selected:rightTab];
    _preview = [NCPreview new];
    [_preview.widthAnchor constraintGreaterThanOrEqualToConstant:225].active = YES;
    _split = [NCSplit new];
    _split.vertical = YES;
    _split.dividerStyle = NSSplitViewDividerStyleThin;
    for (NSView *v in @[_left, _right, _preview]) [_split addArrangedSubview:v];
    [_split setHoldingPriority:260 forSubviewAtIndex:2];
    [_split setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _split.autosaveName = @"panels";
    _preview.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:@"preview"];   // after the autosave, which remembers hidden views too

    _history = _history ?: [NCHistory new];   // outlives a change of theme or language
    _queue = [NCQueue new];
    __weak NCMain *weakSelf = self;
    _queue.finishedQuickly = ^(NCJob *job) { [weakSelf toast:job.title symbol:@"checkmark.circle.fill" color:NSColor.systemGreenColor busy:NO]; };
    _prompt = NCLabel(@"", theme.dim);
    _prompt.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    [_prompt setContentCompressionResistancePriority:400 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_prompt.widthAnchor constraintLessThanOrEqualToConstant:300].active = YES;
    _command = NCField(@"", L(@"Command for Terminal, or cd folder"), 200);
    _command.font = _prompt.font;
    _command.target = self;
    _command.action = @selector(commandEntered:);
    ((NSTextFieldCell *)_command.cell).sendsActionOnEndEditing = NO;
    _command.accessibilityLabel = L(@"Command");
    _commandRow = NCRow(@[_prompt, _command]);
    _commandRow.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:@"commandLine"];

    _showsFn = NCNeedsFn();
    NSMutableArray *keys = [NSMutableArray array];
    const struct { NSString *key, *text; SEL action; } functions[] = {
        { @"F2", L(@"Rename"), @selector(rename:) }, { @"F3", L(@"View"), @selector(view:) }, { @"F4", L(@"Edit"), @selector(edit:) },
        { @"F5", L(@"Copy"), @selector(copyToOther:) }, { @"F6", L(@"Move"), @selector(moveToOther:) }, { @"F7", L(@"New Folder"), @selector(newFolder:) },
        { @"F8", L(@"Delete"), @selector(moveToTrash:) }, { @"F9", L(@"Sidebar"), @selector(toggleSidebar:) }, { L(@"Space|key"), L(@"Quick Look"), @selector(quickLook:) },
    };
    __weak NCMain *me = self;
    for (size_t i = 0; i < sizeof functions / sizeof *functions; i++) {
        SEL action = functions[i].action;
        NCKeyButton *b = [NCKeyButton title:@"" run:^{ [NSApp sendAction:action to:me from:nil]; }];
        NSString *key = _showsFn && action != @selector(quickLook:) ? [@"fn " stringByAppendingString:functions[i].key] : functions[i].key;
        NSMutableAttributedString *title = [[NSMutableAttributedString alloc] initWithString:[key stringByAppendingString:@"   "]
            attributes:@{ NSForegroundColorAttributeName: theme.dim, NSFontAttributeName: [NSFont systemFontOfSize:11 weight:NSFontWeightSemibold] }];
        [title appendAttributedString:[[NSAttributedString alloc] initWithString:functions[i].text
            attributes:@{ NSForegroundColorAttributeName: theme.text, NSFontAttributeName: [NSFont systemFontOfSize:12] }]];
        b.tag = (NSInteger[]){ 2, 4, 3, 0, 0, 1, 0, 6, 5 }[i];   // in a narrow window the highest go first; copy, move and delete stay
        b.keyLength = key.length;
        b.attributedTitle = title;
        b.accessibilityLabel = functions[i].text;
        b.refusesFirstResponder = YES;
        b.toolTip = [NSString stringWithFormat:@"%@ (%@)", functions[i].text, key];
        [keys addObject:b];
    }
    NCButtonBar *keyRow = _keyRow = [[NCButtonBar alloc] initWithButtons:keys];

    NSStackView *all = NCColumn(@[_updateBar = [NCUpdateBar new], _split, _queue, _commandRow, keyRow]);
    all.detachesHiddenViews = YES;
    keyRow.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:@"keyBar"];
    [keyRow.widthAnchor constraintEqualToAnchor:all.widthAnchor].active = YES;
    all.spacing = 6;
    all.edgeInsets = NSEdgeInsetsMake(4, 0, 10, 0);
    all.alignment = NSLayoutAttributeCenterX;
    [_split.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-8].active = YES;
    for (NSLayoutConstraint *c in all.constraints)
        if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all && c.firstItem != _split) c.constant = c.firstItem == _queue ? 0 : -16;

    _toast = NCLabel(@"", NSColor.labelColor);
    _toast.cell.wraps = YES;
    _toast.lineBreakMode = NSLineBreakByWordWrapping;
    _toast.maximumNumberOfLines = 3;
    _toastIcon = [NSImageView new];
    _toastIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightSemibold];
    [_toastIcon setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _toastBar = [NCProgressBar new];
    [_toastBar.widthAnchor constraintEqualToConstant:90].active = YES;
    _toastBar.hidden = YES;
    _toastBox = [NSView new];
    _toastBox.wantsLayer = YES;
    NSVisualEffectView *glass = [NSVisualEffectView new];   // the material of menus and popovers, light or dark
    glass.material = NSVisualEffectMaterialPopover;
    glass.blendingMode = NSVisualEffectBlendingModeWithinWindow;
    glass.state = NSVisualEffectStateActive;
    glass.wantsLayer = YES;
    glass.layer.cornerRadius = 14;
    glass.layer.masksToBounds = YES;
    glass.layer.borderWidth = 1;
    glass.layer.borderColor = [NSColor colorWithWhite:0.5 alpha:0.3].CGColor;
    glass.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_toastBox addSubview:glass];
    _toastBox.shadow = [NSShadow new];
    _toastBox.layer.shadowOpacity = 0.35;
    _toastBox.layer.shadowRadius = 14;
    _toastBox.layer.shadowOffset = CGSizeMake(0, -4);
    _toastBox.alphaValue = 0;
    NSStackView *message = NCRow(@[_toastIcon, _toast, _toastBar]);
    message.spacing = 10;
    message.detachesHiddenViews = YES;
    _toastBox.translatesAutoresizingMaskIntoConstraints = message.translatesAutoresizingMaskIntoConstraints = NO;
    [_toastBox addSubview:message];
    NSView *content = [NSView new];
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [content addSubview:all];
    [content addSubview:_toastBox];
    [NSLayoutConstraint activateConstraints:@[
        [all.leadingAnchor constraintEqualToAnchor:content.safeAreaLayoutGuide.leadingAnchor], [all.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        [all.topAnchor constraintEqualToAnchor:content.safeAreaLayoutGuide.topAnchor], [all.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        [message.leadingAnchor constraintEqualToAnchor:_toastBox.leadingAnchor constant:14], [message.trailingAnchor constraintEqualToAnchor:_toastBox.trailingAnchor constant:-16],
        [message.topAnchor constraintEqualToAnchor:_toastBox.topAnchor constant:11], [message.bottomAnchor constraintEqualToAnchor:_toastBox.bottomAnchor constant:-11],
        [_toastBox.centerXAnchor constraintEqualToAnchor:content.centerXAnchor], _toastPlace = [_toastBox.bottomAnchor constraintEqualToAnchor:_split.bottomAnchor constant:-38],
        [_toastBox.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor multiplier:0.8]]];
    NSRect frame = _window.frame;
    [self arrange:content];
    [_window setFrame:frame display:NO];

    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:[@"main5-" stringByAppendingString:NCLanguage.current]];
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

/// Puts `view` into `box` in place of what was there.
static void Fill(NSView *box, NSView *view) {
    box.subviews = @[view];
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [view.leadingAnchor constraintEqualToAnchor:box.leadingAnchor], [view.trailingAnchor constraintEqualToAnchor:box.trailingAnchor],
        [view.topAnchor constraintEqualToAnchor:box.topAnchor], [view.bottomAnchor constraintEqualToAnchor:box.bottomAnchor]]];
}

/// The sidebar reaches the top of the window, as in the applications of macOS, which also gives it its glass.
- (void)arrange:(NSView *)content {
    enum { SidebarLeast = 170, SidebarMost = 280, InlineLeast = 860 };
    __weak NCMain *me = self;
    _sidebar = [NCSidebar new];
    _sidebar.opened = ^(NSString *path, BOOL other) {
        NCPanel *panel = other ? me.other : me.active;
        [panel go:path];
        [panel focusList];
    };
    _sidebar.dropped = ^(NSArray<NSString *> *paths, NSString *folder, BOOL move) { [me transfer:paths to:folder move:move]; };
    _sidebar.phones = NCPhones.shared.phones;
    _sidebar.phoneChosen = ^(id<NCPhotoSource> phone) { [me photosFrom:phone]; };
    _sidebar.failed = ^(NSError *error) { NCShowError(me.window, error); };
    // The split view itself stays when the theme or the language changes, and with it the width of the sidebar.
    if (_outer) {
        Fill(_outer.splitViewItems[0].viewController.view, _sidebar);
        Fill(_outer.splitViewItems[1].viewController.view, content);
        return;
    }
    NSViewController *side = [NSViewController new], *main = [NSViewController new];
    side.view = [NSView new];
    main.view = [NSView new];
    Fill(side.view, _sidebar);
    Fill(main.view, content);
    NSSplitViewItem *bar = [NSSplitViewItem sidebarWithViewController:side];
    bar.minimumThickness = SidebarLeast;
    bar.maximumThickness = SidebarMost;
    _outer = [NCOuterSplit new];
    _outer.toggled = ^{ [me toggleSidebar:nil]; };
    _outer.minimumThicknessForInlineSidebars = InlineLeast;
    [_outer addSplitViewItem:bar];
    [_outer addSplitViewItem:[NSSplitViewItem splitViewItemWithViewController:main]];
    _outer.splitView.autosaveName = @"sidebar";
    _window.contentViewController = _outer;
}

- (void)rebuild {
    [self saveSession];
    [self buildMenus];
    NCPanel *left = _left, *right = _right;
    [self buildWithLeft:left.tabPaths at:left.selectedTab right:right.tabPaths at:right.selectedTab rightActive:_active == right];
    [_left continueFrom:left];
    [_right continueFrom:right];
    [NCHelp refresh];
}

- (void)windowDidBecomeKey:(NSNotification *)n { if (!_window.attachedSheet && _window.firstResponder == _window) [_active focusList]; }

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
    // The whole path is in the panel. The title names what the window shows, as in Finder.
    NSString *name = NCDisplayName(path);
    _prompt.stringValue = [name stringByAppendingString:@" ❯"];
    _prompt.toolTip = path;
    _window.title = name;
    [_sidebar showPath:_active.place.isLocalFolder ? path : nil];
}

- (void)panelChangedFolder:(NCPanel *)panel {
    if (panel == _active) [self showFolder];
    if (panel != _left && panel != _right) return;
    // Also after a crash or a power cut everything is where it was. Not in the moment in which the folder is drawn.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(saveSession) object:nil];
    [self performSelector:@selector(saveSession) withObject:nil afterDelay:0.3];
}

- (void)panelChangedSelection:(NCPanel *)panel {
    if (panel != _active) return;
    if (!_preview.hidden) [_preview show:panel.cursor];
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible) [QLPreviewPanel.sharedPreviewPanel reloadData];
}

- (void)panel:(NCPanel *)panel dropped:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move {
    [self panelBecameActive:panel];
    if (panel.place.site) [self upload:paths to:folder on:panel.place.site];
    else [self transfer:paths to:folder move:move];
}

- (void)panel:(NCPanel *)panel failed:(NSError *)error {
    BOOL denied = [error.domain isEqualToString:NSPOSIXErrorDomain] && (error.code == EPERM || error.code == EACCES);
    if (!denied) { NCShowError(_window, error); return; }
    NCAsk(_window, L(@"macOS does not allow reading this folder."),
          [NSString stringWithFormat:L(@"%@\n\nYou can allow it in System Settings › Privacy & Security › Files and Folders, or Full Disk Access."), error.userInfo[NSFilePathErrorKey]],
          @[L(@"Open Settings"), L(@"Close")], NO, ^(NSInteger i) {
        if (!i) [self openFolderSettings];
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

- (void)toast:(NSString *)text { [self toast:text symbol:@"info.circle.fill" color:NCTheme.current.accent busy:NO]; }

- (void)toast:(NSString *)text symbol:(NSString *)symbol color:(NSColor *)color busy:(BOOL)busy {
    _toast.preferredMaxLayoutWidth = _toastBox.superview.bounds.size.width * 0.8 - 160;
    _toast.stringValue = text;
    _toastIcon.image = NCSymbol(symbol, nil);
    _toastIcon.contentTintColor = color;
    _toastBar.hidden = !busy;
    _toastBar.fraction = busy ? -1 : 0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideToast) object:nil];
    if (_toastBox.alphaValue < 0.1 && NCMotion()) {   // rises into place
        _toastPlace.constant = -18;
        [_window.contentView layoutSubtreeIfNeeded];
    }
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.25;
        c.timingFunction = [CAMediaTimingFunction functionWithControlPoints:0.2 :1.3 :0.4 :1];
        self->_toastBox.animator.alphaValue = 1;
        self->_toastPlace.animator.constant = -38;
    }];
    if (!busy) [self performSelector:@selector(hideToast) withObject:nil afterDelay:3];
    NSAccessibilityPostNotificationWithUserInfo(_window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
}

- (void)hideToast { _toastBox.animator.alphaValue = 0; }

- (void)run:(NSString *)title work:(NSString *(^)(NSError **))work {
    [self toast:title symbol:@"gearshape.fill" color:NCTheme.current.accent busy:YES];
    __block NSError *error;
    __block NSString *result;
    _working++;
    NCBackground(^{ NSError *e; result = work(&e); error = e; }, ^{
        self->_working--;
        [self reloadBoth];
        if (result) [self toast:result symbol:@"checkmark.circle.fill" color:NSColor.systemGreenColor busy:NO];
        else { [self hideToast]; NCShowError(self.window, error); }
    });
}
@end
