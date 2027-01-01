#import "MGMain.h"
#import "MGCloud.h"
#import "MGArchiveWork.h"
#import "MGCommanderWork.h"
#import "MGCopyTo.h"
#import "MGHelp.h"
#import "MGPhone.h"
#import "MGPhoneSpace.h"
#import "MGPhoneWindow.h"
#import "MGEditor.h"
#import "MGGitProjects.h"
#import "MGGoToWork.h"
#import "MGGitSpace.h"
#import "MGGitWindow.h"
#import "MGFetched.h"
#import "MGServerWork.h"
#import "MGSharing.h"
#import "MGInstall.h"
#import "MGLog.h"
#import "MGLogWindow.h"
#import "MGLocalization.h"
#import "MGFold.h"
#import "MGLook.h"
#import "MGUI.h"
#import "MGVisuals.h"
#import "MGWebPill.h"
#import "MGBackupWindow.h"
#import "MGBackupWork.h"
#import "MGWebWork.h"
#import "MGUpdate.h"
#import "MGUpdateBar.h"
#import "MGUpdateChoice.h"

/// The button of macOS in the toolbar asks the split view; it passes the wish on, see -toggleSidebar: of MGMain.
@interface MGOuterSplit : NSSplitViewController
@property (copy) MGBlock toggled;
@end
@implementation MGOuterSplit
- (void)toggleSidebar:(id)sender { self.toggled(); }
@end

/// A click anywhere in a panel makes it the active one, before the click does its own work: on the path, a button, a tab or free space.
@interface MGMainWindow : NSWindow
@property (copy) void (^pressed)(NSView *view);
@end
@implementation MGMainWindow
- (void)sendEvent:(NSEvent *)e {
    if (e.type == NSEventTypeKeyDown && self.attachedSheet) return;   // the keyboard belongs to the open question
    if ((e.type == NSEventTypeLeftMouseDown || e.type == NSEventTypeRightMouseDown) && !self.attachedSheet)
        self.pressed([self.contentView.superview hitTest:e.locationInWindow]);
    [super sendEvent:e];
}
@end

enum { ToastWidth = 460 };

/// Where macOS keeps the width of the sidebar.
static NSString *const SidebarFrames = @"NSSplitView Subview Frames sidebar";

@implementation MGMain {
    NSTextField *_command, *_prompt, *_toast;
    NSView *_toastBox;
    NSStackView *_commandRow;
    MGOuterSplit *_outer;   // the sidebar and the rest
    MGSidebar *_sidebar;
    MGGitProjects *_projects;
    BOOL _welcoming;        // the window about the folders is open since the start
    BOOL _sidebarHidden;             // what the user asked for last
    NSImageView *_toastIcon;
    MGProgressBar *_toastBar;
    NSLayoutConstraint *_toastPlace;
    BOOL _showsFn;
    MGUpdateBar *_updateBar;
    BOOL _checking;         // for a new version, asked from the menu
    NSUInteger _working;    // how many tasks of run:work: are not finished
}

- (instancetype)init {
    if (!(self = [super init])) return nil;
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        @"confirmDelete": @NO, @"keyBar": @YES, @"NSFullScreenMenuItemEverywhere": @NO, @"autoSizes": @YES, @"updates": @YES, @"problemLog": @YES, @"updateFromServer": @YES, @"updateFromGitHub": @NO, @"git": @YES, @"gitDim": @YES, @"foldersFirst": @YES, @"attributes": @NO, @"toolbarColor": @"each", @"commandLine": @YES, @"typeToFilter": @YES, @"fontSize": @13, @"sortKey": @(MGSortModified),
        @"NSInitialToolTipDelay": @400, @"theme": @"System", @"preview": @NO, @"showHidden": @NO, @"speedLimit": @0, @"volume": @0.85, @"textSize": @12, @"textNoNumbers": @NO, @"textNoColors": @NO, @"textNoWrap": @YES, @"textInvisibles": @NO,
    }];
    [MGMain takeNewStart:NSUserDefaults.standardUserDefaults];
    [MGJob limitSpeed:[NSUserDefaults.standardUserDefaults doubleForKey:@"speedLimit"]];
    return self;
}

/// Once: who still has the look with which an older version started gets the look of today. Whatever else was chosen stays.
+ (void)takeNewStart:(NSUserDefaults *)d {
    NSInteger known = [d integerForKey:@"startValues"];
    if (known >= 2) return;
    [d setInteger:2 forKey:@"startValues"];
    // The sidebar began as narrow as it can be.
    NSArray<NSString *> *widths = [d arrayForKey:SidebarFrames];
    if ([widths.firstObject hasPrefix:@"0.000000, 0.000000, 170.000000,"] && [widths.firstObject hasSuffix:@"NO, NO"]) [d removeObjectForKey:SidebarFrames];
    if (known < 1 && [[d stringForKey:@"toolbarColor"] isEqualToString:@"neutral"]) [d removeObjectForKey:@"toolbarColor"];
}

+ (NSSize)startSize { return NSMakeSize(1380, 840); }
+ (NSString *)startFolder:(BOOL)onRight {
    NSString *downloads = [NSHomeDirectory() stringByAppendingPathComponent:@"Downloads"];
    return onRight && [MGFileOps exists:downloads] ? downloads : NSHomeDirectory();
}

- (MGPanel *)other { return _active == _left ? _right : _left; }

#pragma mark Life cycle

- (void)applicationWillFinishLaunching:(NSNotification *)n {
    (void)MGTheme.current;   // sets the appearance before the first window
    [self buildMenus];
}

- (void)applicationDidFinishLaunching:(NSNotification *)n {
    if (!NSClassFromString(@"MGUITests") && [MGInstall offer]) { [NSApp terminate:nil]; return; }
    MGMainWindow *window = [[MGMainWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1240, 780)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:YES];
    __weak MGMain *me = self;
    MGLook.app = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [MGSharing sweep]; });
    [MGSpaces kind:@"server:" made:^id<MGSpace>(NSString *key) { MGServer *server = [MGServer withKey:key]; return server ? [MGServerSpace new:server] : nil; }];
    [MGSpaces kind:@"git:" made:^id<MGSpace>(NSString *key) { return [MGGitSpace new:key]; }];
    [self watchArchives];
    MGGitWindow.visit = ^(MGGitRepo *repo, MGGitVersion *version) { [me.window makeKeyAndOrderFront:nil]; [me visit:version of:repo folder:@"" in:me.other]; };
    MGGitWindow.folder = ^NSString *{ return me.active.path; };
    MGGitWindow.search = ^(NSString *folder, NSString *text, NSWindow *parent) { [me searchIn:folder for:text on:parent]; };
    MGServer.ask = ^(MGServer *server, MGQuestion *question) { dispatch_async(dispatch_get_main_queue(), ^{ if (me) [me server:server asks:question]; else [question answer:nil]; }); };
    MGEditor.titled = ^NSString *(NSString *path) {
        for (MGAway *a in MGAway.all) if ([a.here isEqualToString:path]) return [MGArchiveSpace at:a.path] ? [NSString stringWithFormat:@"%@ – %@", path.lastPathComponent, [MGArchiveSpace at:a.path].path.lastPathComponent] : [NSString stringWithFormat:L(@"%@ on %@"), path.lastPathComponent, [MGServerSpace at:a.path].server.title];
        return nil;
    };
    MGEditor.origin = ^MGItem *(NSString *path) { return [MGFetched.shared originOf:path]; };
    MGEditor.original = ^NSString *(MGItem *item, BOOL open) {
        NSString *why = [[MGSpaces of:item.path] refuses:MGNeedWrite];
        if (!why && open) [me openAway:item editing:YES];
        return why;
    };
    window.pressed = ^(NSView *view) { if ([view isDescendantOf:me.other]) [me.other focusList]; };
    _window = window;
    _window.title = @"MarGib Files";
    _window.delegate = self;
    _window.releasedWhenClosed = NO;
    _window.tabbingMode = NSWindowTabbingModeDisallowed;
    _window.contentMinSize = NSMakeSize(760, 420);
    _window.titlebarAppearsTransparent = YES;   // lets the colour of the theme reach the top
    _window.toolbarStyle = NSWindowToolbarStyleUnified;
    if (![_window setFrameUsingName:@"main"]) {
        NSSize room = [_window contentRectForFrameRect:(NSScreen.mainScreen ?: NSScreen.screens.firstObject).visibleFrame].size;
        [_window setContentSize:NSMakeSize(MIN(MGMain.startSize.width, room.width), MIN(MGMain.startSize.height, room.height))];
        [_window center];
    }
    _window.frameAutosaveName = @"main";

    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *home = [MGMain startFolder:NO], *downloads = [MGMain startFolder:YES];
    NSString *left = [d stringForKey:@"left"], *right = [d stringForKey:@"right"];   // -left and -right on the command line
    // One question for all folders comes first. Until it is answered no folder is opened that macOS would ask about by itself.
    BOOL away = [d boolForKey:@"accessAway"];   // back from System Settings: the permissions are checked without a click
    [d removeObjectForKey:@"accessAway"];
    BOOL welcome = NO;
    NSArray<NSString *> *missing;
    if (!NSClassFromString(@"MGUITests") && !MGDirectory.hasFullAccess) {
        [self readAccess];
        missing = self.missingFolders;
        welcome = away || missing.count;
    }
#ifdef MG_UPDATE_TRIAL
    welcome = NO;   // nobody would answer it
#endif
    NSArray<NSString *> *(^open)(NSArray<NSString *> *) = ^(NSArray<NSString *> *paths) {
        NSMutableArray *result = [NSMutableArray array];
        for (NSString *p in paths) [result addObject:welcome && [MGDirectory isGuarded:p] ? home : p];
        return result;
    };
    [MGSpaces kind:@"phone:" made:^id<MGSpace>(NSString *key) {
        NSString *phone = [MGPhoneSpace identityOf:key];
        return [[MGPhoneSpace alloc] initWithSource:[MGPhones.shared phone:phone name:[NSUserDefaults.standardUserDefaults dictionaryForKey:@"phoneNames"][phone] ?: L(@"Phone")]];
    }];
    [self buildWithLeft:open(left ? @[left] : [d stringArrayForKey:@"leftTabs"] ?: @[home]) at:left ? 0 : [d integerForKey:@"leftTab"]
                  right:open(right ? @[right] : [d stringArrayForKey:@"rightTabs"] ?: @[downloads])
                     at:right ? 0 : [d integerForKey:@"rightTab"]
            rightActive:[d boolForKey:@"rightActive"]];
    [_window makeKeyAndOrderFront:nil];
    // The tests leave the focus with whatever the user is doing.
    if (!NSClassFromString(@"MGUITests")) [NSApp activateIgnoringOtherApps:YES];
    if (welcome) {
        NSString *(^saved)(NSString *) = ^NSString *(NSString *side) {
            NSArray<NSString *> *tabs = [d stringArrayForKey:[side stringByAppendingString:@"Tabs"]];
            NSUInteger i = (NSUInteger)[d integerForKey:[side stringByAppendingString:@"Tab"]];
            return i < tabs.count ? tabs[i] : [side isEqualToString:@"right"] ? downloads : home;
        };
        NSString *wantedLeft = saved(@"left"), *wantedRight = saved(@"right");
        _welcoming = YES;
        [self askForFolders:missing.count ? missing : self.guardedFolders now:NO read:nil then:^{   // back to where the user was
            self->_welcoming = NO;
            for (NSString *p in MGDirectory.allowedFolders) {
                if (!left && ([wantedLeft isEqualToString:p] || [wantedLeft hasPrefix:[p stringByAppendingString:@"/"]])) [self->_left goTo:[MGPlace path:wantedLeft] select:[MGPanel savedFileFor:wantedLeft key:@"left"]];
                if (!right && ([wantedRight isEqualToString:p] || [wantedRight hasPrefix:[p stringByAppendingString:@"/"]])) [self->_right goTo:[MGPlace path:wantedRight] select:[MGPanel savedFileFor:wantedRight key:@"right"]];
            }
        }];
    } else if (away) {
        [self toast:L(@"All folders are open to MarGib Files.") symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
    }

    if (!NSClassFromString(@"MGUITests")) [self watchProblems];
    [self watchGit];
    [self watchWebs];
    [self watchBackups];
    NSNotificationCenter *ws = NSWorkspace.sharedWorkspace.notificationCenter;
    [ws addObserver:self selector:@selector(displayOptionsChanged:) name:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:nil];
    for (NSNotificationName name in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification, NSWorkspaceDidRenameVolumeNotification])
        [ws addObserver:self selector:@selector(volumesChanged:) name:name object:nil];
    // Not needed for the first picture, so it does not delay it.
    if (!NSClassFromString(@"MGUITests")) for (NSString *later in @[@"watchPhones", @"watchUpdates", @"watchServers"]) [self performSelector:NSSelectorFromString(later) withObject:nil afterDelay:1];
}

/// The user may have been in System Settings and changed what the function keys do.
- (void)applicationDidBecomeActive:(NSNotification *)n {
    if (_window && _showsFn != MGNeedsFn()) [self rebuild];
    [_sidebar measure];
    [MGClouds.shared lookAfter:30];
    [_left refreshGit];
    [_right refreshGit];
}

/// More or less contrast, more or less motion.
- (void)displayOptionsChanged:(NSNotification *)n { [MGTheme use:MGTheme.current.name]; [self rebuild]; }

- (void)volumesChanged:(NSNotification *)n {
    [self readAccess];
    [self placesChanged];
    [MGClouds.shared lookAfter:0];
    [MGPhoneWork.shared lookAround];
    NSString *path = [n.userInfo[NSWorkspaceVolumeURLKey] path];
    if ([path hasPrefix:@"/Volumes/"] && [n.name isEqualToString:NSWorkspaceDidMountNotification])
        [self toast:[NSString stringWithFormat:L(@"Connected: %@"), [NSFileManager.defaultManager displayNameAtPath:path]] symbol:@"externaldrive.fill.badge.checkmark" color:MGTheme.current.good busy:NO];
}

- (void)watchPhones {
    __weak MGMain *me = self;
    MGPhones.shared.changed = ^(MGPhone *arrived) {
        MGMain *app = me;
        if (!app) return;
        app->_sidebar.phones = MGPhones.shared.phones;
        if (arrived) {
            [MGPhoneWork.shared lookAround];
            // A folder of this phone can be opened again before the phone is there, and then it needs a name.
            NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
            NSMutableDictionary *names = [[d dictionaryForKey:@"phoneNames"] mutableCopy] ?: [NSMutableDictionary dictionary];
            names[arrived.identity] = arrived.name;
            [d setObject:names forKey:@"phoneNames"];
        }
        if (arrived) [app toast:[NSString stringWithFormat:L(@"Connected: %@"), arrived.name] symbol:@"iphone" color:MGTheme.current.good busy:NO];
    };
    [MGPhones.shared start];
    [MGPhoneWork.shared lookAround];
}

/// Nothing is running that a restart would interrupt, and no question is open.
- (BOOL)idle { return !_queue.busy && !_working && !_window.attachedSheet && !NSApp.modalWindow; }

- (void)watchServers { [MGAway offerLeft:self]; }

- (void)watchUpdates {
    __weak MGMain *me = self;
    [MGUpdate welcome:^(NSString *text, BOOL worked) {
        if (worked) [me toast:text symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
        else MGAlert(me.window, L(@"MarGib Files was not updated."), text);
    }];
    [self followUpdates];
    [MGUpdate.shared startWhile:^BOOL{ return [NSUserDefaults.standardUserDefaults boolForKey:@"updates"]; }];
}

- (void)followUpdates {
    __weak MGMain *me = self;
    MGUpdate *update = MGUpdate.shared;
    update.changed = ^{ MGMain *app = me; if (app) [app->_updateBar update]; };
    update.idle = ^BOOL{ return me.idle; };
    update.quit = ^{ [NSApp terminate:nil]; };
    update.failed = ^(NSError *error) { MGAlert(me.window, L(@"MarGib Files was not updated."), error.localizedDescription); };
}

/// Asked by hand, so there is always an answer: a window that stays until it is read. The bar goes on by itself.
- (void)checkForUpdates:(id)sender {
    MGUpdate *update = MGUpdate.shared;
    if (_checking) return;
    if (update.state > MGUpdateAvailable) { [self toast:_updateBar.accessibilityLabel]; return; }   // it is already on its way
    _checking = YES;
    NSArray<MGUpdatePlace *> *places = MGUpdatePlace.chosen;
    if (places.count > 1) { MGChooseUpdate(self.window, YES, ^{ self->_checking = NO; }); return; }
    [self toast:L(@"Looking for a new version…") symbol:@"arrow.triangle.2.circlepath" color:MGTheme.current.accent busy:YES];
    [update check:^(NSError *error) {
        self->_checking = NO;
        [self hideToast];
        if (error) MGAlert(self.window, error.localizedDescription, places.count && !places[0].isOwn ? L(@"Check the internet connection.") : nil);
        else if (!update.found) MGAlert(self.window, [NSString stringWithFormat:L(@"You have the newest version, %@."), @MG_VERSION], nil);
        else MGAsk(self.window, [NSString stringWithFormat:L(@"MarGib Files %@ is available."), update.found.version],
            [NSString stringWithFormat:L(@"You have version %@. Folders, tabs, theme and settings stay."), @MG_VERSION],
            @[L(@"Update and Restart"), L(@"Not Now")], NO, ^(NSInteger button) { if (!button) [update install]; });
    }];
}

- (void)applicationWillTerminate:(NSNotification *)n { [MGBackupKeeper end]; [MGShareCard close]; [MGSharing.current leave]; [MGShareDesk sweep]; [MGAway finish]; [MGFetched.shared forget]; [MGRecent.shared save]; [MGArchiveSpace finish]; [MGUpdate.shared finish]; [MGLog end]; }

- (NSMenu *)disksMenuForPanel:(MGPanel *)panel {
    return [_sidebar disksMenuFor:panel.place.isLocalFolder || panel.place.space ? panel.path : nil chosen:^(NSString *disk) { [panel go:disk]; [panel focusList]; }];
}
- (void)leftDisk:(id)sender { [_left showDisks]; }
- (void)rightDisk:(id)sender { [_right showDisks]; }

- (void)serversChanged { _sidebar.servers = MGServer.connected; }

- (void)placesChanged {
    _sidebar.unfinished = [MGPhoneWork.shared.unfinished valueForKey:@"phoneName"];
    [_left showBookmark];
    [_right showBookmark];
}

- (BOOL)showsSidebar { return !_outer.splitViewItems.firstObject.collapsed; }
/// The end of one animation must not undo a second press that came while it was running: the last wish counts.
- (void)toggleSidebar:(id)sender {
    NSSplitViewItem *bar = _outer.splitViewItems.firstObject;
    BOOL hide = _sidebarHidden = !bar.collapsed;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        if (!MGMotion()) context.duration = 0;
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
    for (NSURL *u in urls) if (u.isFileURL) [_active go:[MGFileOps isFolder:u.path] ? u.path : u.path.stringByDeletingLastPathComponent];
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app { return YES; }
- (BOOL)windowShouldClose:(NSWindow *)w { [NSApp terminate:nil]; return NO; }

- (NSApplicationTerminateReply)applicationShouldTerminate:(NSApplication *)app {
    if (![MGEditor allSaved]) return NSTerminateCancel;
    [self saveSession];
    // Changes of a website that wait are asked about first; then the same as always.
    if ([self websHoldEnd:^(BOOL goes) {
        if (!goes) { [NSApp replyToApplicationShouldTerminate:NO]; return; }
        if ([self copiesEnd] == NSTerminateNow) [NSApp replyToApplicationShouldTerminate:YES];
    }]) return NSTerminateLater;
    return [self copiesEnd];
}
- (NSApplicationTerminateReply)copiesEnd {
    if (_queue.running <= MGBackupKeeper.queued) return NSTerminateNow;   // a backup goes on by itself the next time
    NSArray<MGImport *> *imports = MGPhoneWork.shared.running;
    if (imports.count == _queue.running) {   // these go on by themselves the next time
        MGAsk(_window, [NSString stringWithFormat:L(@"Copying from %@ is under way. It continues when you open the program again."), imports.firstObject.journal.phoneName], @"", @[L(@"Quit"), L(@"Keep copying")], NO, ^(NSInteger i) {
            if (i) [NSApp replyToApplicationShouldTerminate:NO];
            else [MGPhoneWork.shared leaveThen:^{ [NSApp replyToApplicationShouldTerminate:YES]; }];
        });
        return NSTerminateLater;
    }
    MGAsk(_window, L(@"Files are still being copied."), L(@"Quitting cancels the transfer. Files copied so far stay."),
          @[L(@"Cancel transfer and quit"), L(@"Keep copying")], YES, ^(NSInteger i) {
        if (i) { [NSApp replyToApplicationShouldTerminate:NO]; return; }
        [MGPhoneWork.shared leaveThen:^{
            [self->_queue cancelAll];
            // The worker removes its temporary file after noticing the cancel.
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 700 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [NSApp replyToApplicationShouldTerminate:YES]; });
        }];
    });
    return NSTerminateLater;
}

#pragma mark Window

- (void)buildWithLeft:(NSArray *)leftTabs at:(NSInteger)leftTab right:(NSArray *)rightTabs at:(NSInteger)rightTab rightActive:(BOOL)rightActive {
    MGTheme *theme = MGTheme.current;
    _window.backgroundColor = theme.chrome;
    _left = [[MGPanel alloc] initWithOwner:self name:L(@"Left panel") key:@"left" tabs:leftTabs selected:leftTab];
    _right = [[MGPanel alloc] initWithOwner:self name:L(@"Right panel") key:@"right" tabs:rightTabs selected:rightTab];
    _preview = [MGPreview new];
    [_preview.widthAnchor constraintGreaterThanOrEqualToConstant:225].active = YES;
    _split = [MGPanelSplit new];
    [self connectSplit];
    _split.vertical = YES;
    _split.dividerStyle = NSSplitViewDividerStyleThin;
    for (NSView *v in @[_left, _right, _preview]) [_split addArrangedSubview:v];
    [_split setHoldingPriority:260 forSubviewAtIndex:2];
    [_split setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _split.autosaveName = @"panels";
    _preview.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:@"preview"];   // after the autosave, which remembers hidden views too

    _history = _history ?: [MGHistory new];   // outlives a change of theme or language
    _queue = [MGQueue new];
    __weak MGMain *weakSelf = self;
    _queue.finishedQuickly = ^(MGJob *job) { [weakSelf toast:job.title symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO]; };
    _prompt = MGLabel(@"", theme.dim);
    _prompt.font = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    [_prompt setContentCompressionResistancePriority:400 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_prompt.widthAnchor constraintLessThanOrEqualToConstant:300].active = YES;
    _command = MGField(@"", L(@"Command for Terminal, or cd folder"), 200);
    _command.font = _prompt.font;
    MGColorField(_command, L(@"Command for Terminal, or cd folder"), YES);
    _command.target = self;
    _command.action = @selector(commandEntered:);
    ((NSTextFieldCell *)_command.cell).sendsActionOnEndEditing = NO;
    _command.accessibilityLabel = L(@"Command");
    _commandRow = MGRow(@[_prompt, _command]);
    _commandRow.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:@"commandLine"];

    _showsFn = MGNeedsFn();
    NSMutableArray *keys = [NSMutableArray array];
    const struct { NSString *key, *text; SEL action; } functions[] = {
        { @"F2", L(@"Rename"), @selector(rename:) }, { @"F3", L(@"View"), @selector(view:) }, { @"F4", L(@"Edit"), @selector(edit:) },
        { @"F5", L(@"Copy"), @selector(copyToOther:) }, { @"F6", L(@"Move"), @selector(moveToOther:) }, { @"F7", L(@"New Folder"), @selector(newFolder:) },
        { @"F8", L(@"Delete"), @selector(moveToTrash:) }, { @"F9", L(@"Sidebar"), @selector(toggleSidebar:) }, { L(@"Space|key"), L(@"Quick Look"), @selector(quickLook:) },
    };
    __weak MGMain *me = self;
    for (size_t i = 0; i < sizeof functions / sizeof *functions; i++) {
        SEL action = functions[i].action;
        if (action == @selector(quickLook:) && MGCommanderKeys()) continue;   // there Space marks
        MGKeyButton *b = [MGKeyButton title:@"" run:^{ [NSApp sendAction:action to:me from:nil]; }];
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
    MGButtonBar *keyRow = _keyRow = [[MGButtonBar alloc] initWithButtons:keys];

    NSStackView *all = MGColumn(@[_updateBar = [MGUpdateBar new], _split, _queue, _commandRow, keyRow]);
    all.detachesHiddenViews = YES;
    keyRow.hidden = ![NSUserDefaults.standardUserDefaults boolForKey:@"keyBar"];
    [keyRow.widthAnchor constraintEqualToAnchor:all.widthAnchor].active = YES;
    all.spacing = 6;
    all.edgeInsets = NSEdgeInsetsMake(4, 0, 10, 0);
    all.alignment = NSLayoutAttributeCenterX;
    [_split.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-8].active = YES;
    for (NSLayoutConstraint *c in all.constraints)
        if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all && c.firstItem != _split) c.constant = c.firstItem == _queue ? 0 : -16;

    _toast = MGLabel(@"", NSColor.labelColor);
    _toast.cell.wraps = YES;
    _toast.lineBreakMode = NSLineBreakByWordWrapping;
    _toast.maximumNumberOfLines = 6;
    _toastIcon = [NSImageView new];
    _toastIcon.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:16 weight:NSFontWeightSemibold];
    [_toastIcon setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _toastBar = [MGProgressBar new];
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
    NSStackView *message = MGRow(@[_toastIcon, _toast, _toastBar]);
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
        [_toastBox.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20], _toastPlace = [_toastBox.bottomAnchor constraintEqualToAnchor:_split.bottomAnchor constant:-38],
        [_toastBox.widthAnchor constraintLessThanOrEqualToConstant:ToastWidth], [_toastBox.widthAnchor constraintLessThanOrEqualToAnchor:content.widthAnchor constant:-40]]];
    NSRect frame = _window.frame;
    BOOL chosen = _outer || [NSUserDefaults.standardUserDefaults objectForKey:SidebarFrames];   // the width of the sidebar
    [self arrange:content];
    [_window setFrame:frame display:NO];
    if (!chosen) {
        enum { SidebarStart = 203 };
        [_window layoutIfNeeded];
        [_outer.splitView setPosition:SidebarStart ofDividerAtIndex:0];
    }

    NSToolbar *toolbar = [[NSToolbar alloc] initWithIdentifier:[@"main7-" stringByAppendingString:MGLanguage.current]];
    toolbar.delegate = self;
    toolbar.allowsUserCustomization = YES;
    toolbar.autosavesConfiguration = YES;
    toolbar.displayMode = NSToolbarDisplayModeIconOnly;
    _window.toolbar = toolbar;

    _active = nil;
    MGPanel *first = rightActive ? _right : _left;
    [self panelBecameActive:first];
    _window.initialFirstResponder = nil;
    [self foldAsBefore];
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
    __weak MGMain *me = self;
    [self startClouds];
    _sidebar = [MGSidebar new];
    _sidebar.versionPressed = ^{ [me checkForUpdates:nil]; };
    _sidebar.addCloud = ^(NSString *service) { [me addCloud:service]; };
    _sidebar.cloudHidden = ^{ [me toast:L(@"Hidden clouds come back in Settings.")]; };
    _sidebar.opened = ^(NSString *path, BOOL other) {
        MGPanel *panel = other ? me.other : me.active;
        [panel go:path];
        if (!panel.folded) [panel focusList];   // its strip shows where it went
    };
    _sidebar.renamed = ^(NSString *path) { [me renameBookmark:path]; };
    _sidebar.dropped = ^(NSArray<NSString *> *paths, NSString *folder, BOOL move) { [me transfer:paths to:folder move:move]; };
    _sidebar.servers = MGServer.connected;
    _sidebar.disconnected = ^(NSString *key) { [me leaveServer:key]; };
    _sidebar.phones = MGPhones.shared.phones;
    MGPhoneWork.shared.app = self;
    _sidebar.phoneChosen = ^(id<MGPhotoSource> phone) { [me photosFrom:phone]; };
    _sidebar.unfinished = [MGPhoneWork.shared.unfinished valueForKey:@"phoneName"];
    _sidebar.finishChosen = ^(NSUInteger i) {
        NSArray *all = MGPhoneWork.shared.unfinished;
        if (i < all.count) [MGPhoneWindow follow:[MGPhoneWork.shared goOn:all[i] from:nil]];
    };
    if (!_projects) _projects = [[MGGitProjects alloc] initWithApp:self];
    _projects.sidebar = _sidebar;
    _sidebar.failed = ^(NSError *error) { MGShowError(me.window, error); };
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
    _outer = [MGOuterSplit new];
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
    MGPanel *left = _left, *right = _right;
    [self buildWithLeft:left.tabPaths at:left.selectedTab right:right.tabPaths at:right.selectedTab rightActive:_active == right];
    [_left continueFrom:left];
    [_right continueFrom:right];
    [MGHelp refresh];
    [MGGitWindow refresh];
    [MGWebWindow refresh];
    [MGBackupWindow refresh];
    [MGPhoneWindow rebuild];
}

- (void)windowDidBecomeKey:(NSNotification *)n { if (!_window.attachedSheet && _window.firstResponder == _window) [_active focusList]; }

#pragma mark Panels

- (void)panel:(MGPanel *)panel sendsAtOnce:(BOOL)on { [self turnAtOnce:on of:panel.keeper in:self.window]; }
- (void)panelBecameActive:(MGPanel *)panel {
    if (panel.folded) [self unfold];
    if (_active == panel) return;
    _active = panel;
    _left.active = panel == _left;
    _right.active = panel == _right;
    [self showFolder];
    [self showGitCommands];
    [self panelChangedSelection:panel];
}

- (void)showFolder {
    NSString *path = _active.path ?: @"";
    // The whole path is in the panel. The title names what the window shows, as in Finder.
    NSString *name = MGDisplayName(path);
    _prompt.stringValue = [name stringByAppendingString:@" ❯"];
    _prompt.toolTip = path;
    _window.title = name;
    [self showKeys];
    [_sidebar showPath:_active.place.isLocalFolder || _active.place.space ? path : nil];
}

/// Keys that do nothing where the panel is are grey and say why. What is copied out of an archive is unpacked.
- (void)showKeys {
    NSString *path = _active.path;
    id<MGSpace> space = _active.place.space;
    const NSInteger needs[] = { MGNeedWrite, -1, MGNeedWrite, -1, MGNeedMove, MGNeedWrite, MGNeedDelete };   // F2 to F8
    for (NSUInteger i = 0; i < sizeof needs / sizeof *needs; i++) [_keyRow refuse:needs[i] < 0 ? nil : [space refuses:(MGNeed)needs[i]] at:i];
    [_keyRow name:[MGArchiveSpace at:path] ? L(@"Extract") : L(@"Copy") at:3];
    [self nameFoldedTarget];
}

- (void)panelChangedFolder:(MGPanel *)panel {
    [self serversChanged];
    if (panel == _active) [self showFolder]; else if (panel.folded) [self nameFoldedTarget];
    if (panel != _left && panel != _right) return;
    [self arrived:panel];
    [self walkWith:panel];
    // Also after a crash or a power cut everything is where it was. Not in the moment in which the folder is drawn.
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(saveSession) object:nil];
    [self performSelector:@selector(saveSession) withObject:nil afterDelay:0.3];
}

- (void)panel:(MGPanel *)panel wantsFold:(BOOL)fold { if (fold) [self fold:panel dragged:NO]; else if (panel.folded) [self unfold]; }
- (void)panelListed:(MGPanel *)panel { [MGLook.current panelListed:panel]; }

- (void)panelChangedSelection:(MGPanel *)panel {
    if (panel != _active) return;
    if (!_preview.hidden) [_preview show:panel.cursor];
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible) panel.place.space ? [self lookSoon] : [QLPreviewPanel.sharedPreviewPanel reloadData];
}

- (void)panel:(MGPanel *)panel dropped:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move {
    if (!panel.folded) [self panelBecameActive:panel];
    if (move || ![self carryWeb:paths to:folder]) [self transfer:paths to:folder move:move];
}

- (void)panel:(MGPanel *)panel failed:(NSError *)error {
    if (MGIsCancelled(error)) return;   // no password
    [MGLog error:error area:panel.place.server ? @"server" : [error.domain isEqualToString:@"MarGibFiles"] ? @"archive" : @"other" path:nil to:nil];
    BOOL denied = [error.domain isEqualToString:NSPOSIXErrorDomain] && (error.code == EPERM || error.code == EACCES);
    if (!denied) { MGShowError(_window, error); return; }
    MGAsk(_window, L(@"macOS does not allow reading this folder."),
          [NSString stringWithFormat:L(@"%@\n\nYou can allow it in System Settings › Privacy & Security › Files and Folders, or Full Disk Access."), error.userInfo[NSFilePathErrorKey]],
          @[L(@"Open Settings"), L(@"Close")], NO, ^(NSInteger i) {
        if (!i) [self openFolderSettings];
    });
}

- (void)fetch:(NSString *)path to:(NSString *)target done:(void (^)(NSError *))done { [self hand:path to:target done:done]; }
- (void)panel:(MGPanel *)panel open:(MGItem *)item { [self openItem:item]; }
- (NSMenu *)contextMenuForPanel:(MGPanel *)panel { return [self menuForPanel:panel]; }
- (NSMenu *)bookmarksMenuForPanel:(MGPanel *)panel { return [self bookmarksFor:panel]; }
- (void)panelWantsOppositeFolder:(MGPanel *)panel { [(panel == _left ? _right : _left) goTo:panel.place select:nil]; }
- (void)panel:(MGPanel *)panel showsCardAt:(NSView *)pill { if ([pill isKindOfClass:MGWebPill.class]) [self showWebCard:panel at:pill]; else if ([MGArchiveSpace at:panel.path]) [self showArchiveCard:panel at:pill]; else [self showGitCard:panel at:pill]; }
- (void)panelChangedGit:(MGPanel *)panel { if (panel == _active) [self showGitCommands]; }
- (void)reloadBoth { [_left reload]; [_right reload]; }
- (void)focusOther { [self.other focusList]; }
- (void)commandEntered:(id)sender {
    NSString *command = [_command.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!command.length) return;
    _command.stringValue = @"";
    [self runCommand:command];
}

#pragma mark Messages

- (void)toast:(NSString *)text { [self toast:text symbol:@"info.circle.fill" color:MGTheme.current.accent busy:NO]; }

- (void)toast:(NSString *)text symbol:(NSString *)symbol color:(NSColor *)color busy:(BOOL)busy {
    _toast.preferredMaxLayoutWidth = MIN(ToastWidth, _toastBox.superview.bounds.size.width - 40) - 56 - (busy ? 100 : 0);
    _toast.stringValue = text;
    _toastIcon.image = MGSymbol(symbol, nil);
    _toastIcon.contentTintColor = color;
    _toastBar.hidden = !busy;
    _toastBar.fraction = busy ? -1 : 0;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(hideToast) object:nil];
    if (_toastBox.alphaValue < 0.1 && MGMotion()) {   // rises into place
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
    [self toast:title symbol:@"gearshape.fill" color:MGTheme.current.accent busy:YES];
    __block NSError *error;
    __block NSString *result;
    _working++;
    MGBackground(^{ NSError *e; result = work(&e); error = e; }, ^{
        self->_working--;
        [self reloadBoth];
        if (result) [self toast:result symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
        else { [self hideToast]; MGShowError(self.window, error); }
    });
}
@end
