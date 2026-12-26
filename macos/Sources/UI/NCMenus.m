#import "NCEditor.h"
#import "NCLocalization.h"
#import "NCMain.h"
#import "NCUI.h"

enum { Cmd = NSEventModifierFlagCommand, Shift = NSEventModifierFlagShift, Opt = NSEventModifierFlagOption, Ctrl = NSEventModifierFlagControl };

static NSString *F(int n) { unichar c = NSF1FunctionKey + n - 1; return [NSString stringWithCharacters:&c length:1]; }

static NSMenuItem *Add(NSMenu *menu, NSString *title, NSString *action, NSString *key, NSUInteger modifiers) {
    NSMenuItem *item = [menu addItemWithTitle:title action:NSSelectorFromString(action) keyEquivalent:key];
    item.keyEquivalentModifierMask = modifiers;
    return item;
}

/// A second shortcut for a command: an invisible item that only listens to the keyboard.
static void Alias(NSMenu *menu, NSString *action, NSString *key, NSUInteger modifiers) {
    NSMenuItem *item = Add(menu, @"", action, key, modifiers);
    item.hidden = YES;
    item.allowsKeyEquivalentWhenHidden = YES;
}

static void Line(NSMenu *menu) { [menu addItem:NSMenuItem.separatorItem]; }

static NSMenu *Submenu(NSMenu *menu, NSString *title) {
    NSMenu *sub = [[NSMenu alloc] initWithTitle:title];
    [menu addItemWithTitle:title action:nil keyEquivalent:@""].submenu = sub;
    return sub;
}

static void AddTags(NSMenu *menu) {
    NSMenu *tags = Submenu(menu, L(@"Color tag"));
    const struct { NCTag tag; NSString *name; } list[] = {
        { NCTagRed, L(@"Red") }, { NCTagOrange, L(@"Orange") }, { NCTagGreen, L(@"Green") },
        { NCTagBlue, L(@"Blue") }, { NCTagPurple, L(@"Purple") }, { NCTagNone, L(@"None|tag") },
    };
    for (size_t i = 0; i < sizeof list / sizeof *list; i++) {
        NSMenuItem *item = Add(tags, list[i].name, @"setTag:", @"", 0);
        item.tag = list[i].tag;
        NSColor *color = [NCTheme colorForTag:list[i].tag];
        if (color) item.image = [NCSymbol(@"circle.fill", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:color]];
    }
}

@implementation NCMain (Menus)

- (void)buildMenus {
    NSMenu *bar = [NSMenu new];
    NSMenu *(^top)(NSString *) = ^(NSString *title) { return Submenu(bar, title); };
    NSString *up = @"\uF700", *back = @"\b", *left = @"\uF702", *right = @"\uF703";

    NSMenu *m = top(@"MarGibFiles");
    Add(m, L(@"About MarGibFiles"), @"about:", @"", 0);
    Line(m);
    Add(m, L(@"Settings…"), @"settings:", @",", Cmd);
    Line(m);
    NSApp.servicesMenu = Submenu(m, L(@"Services"));
    Line(m);
    Add(m, L(@"Hide MarGibFiles"), @"hide:", @"h", Cmd);
    Add(m, L(@"Hide Others"), @"hideOtherApplications:", @"h", Cmd | Opt);
    Add(m, L(@"Show All"), @"unhideAllApplications:", @"", 0);
    Line(m);
    Add(m, L(@"Quit MarGibFiles"), @"terminate:", @"q", Cmd);

    m = top(L(@"File"));
    Add(m, L(@"New File…"), @"newFile:", F(4), Shift);
    Add(m, L(@"New Folder…"), @"newFolder:", F(7), 0);
    Alias(m, @"newFolder:", @"n", Cmd | Shift);
    Add(m, L(@"New Tab"), @"newTab:", @"t", Cmd);
    Add(m, L(@"Close Tab"), @"closeTab:", @"w", Cmd);
    Add(m, L(@"Close Window"), @"performClose:", @"w", Cmd | Shift);
    Line(m);
    Add(m, L(@"Open"), @"openSelected:", @"o", Cmd);
    Add(m, L(@"View"), @"view:", F(3), 0);
    Add(m, L(@"Quick Look"), @"quickLook:", @"y", Cmd);
    Add(m, L(@"Edit Text"), @"edit:", F(4), 0);
    Add(m, L(@"Save"), @"saveDocument:", @"s", Cmd);
    Add(m, L(@"Show in Finder"), @"revealInFinder:", @"r", Cmd | Opt);
    Add(m, L(@"Show Package Contents"), @"openPackage:", @"", 0);
    Line(m);
    Add(m, L(@"Copy to Other Panel"), @"copyToOther:", F(5), 0);
    Add(m, L(@"Move to Other Panel"), @"moveToOther:", F(6), 0);
    Add(m, L(@"Rename…"), @"rename:", F(2), 0);
    Add(m, L(@"Duplicate"), @"duplicate:", @"d", Cmd);
    AddTags(m);
    Line(m);
    Add(m, L(@"Pack to ZIP…"), @"pack:", @"", 0);
    Add(m, L(@"Unpack"), @"unpack:", @"", 0);
    Add(m, L(@"Browse Inside ZIP…"), @"browseArchive:", @"", 0);
    Add(m, L(@"Split File…"), @"splitFile:", @"", 0);
    Add(m, L(@"Join Parts (.001)"), @"joinFiles:", @"", 0);
    Add(m, L(@"Encrypt AES-256 (.ncenc)…"), @"encrypt:", @"", 0);
    Add(m, L(@"Decrypt (.ncenc)…"), @"decrypt:", @"", 0);
    Line(m);
    Add(m, L(@"Checksums (SHA-256, MD5)…"), @"checksums:", @"", 0);
    Add(m, L(@"Create .sha256 Manifest"), @"createManifest:", @"", 0);
    Add(m, L(@"Verify .sha256 Manifest"), @"verifyManifest:", @"", 0);
    Add(m, L(@"Metadata and EXIF…"), @"metadata:", @"i", Cmd);
    Add(m, L(@"Export File List…"), @"exportList:", @"", 0);
    Line(m);
    Add(m, L(@"Move to Trash"), @"moveToTrash:", back, Cmd);
    Alias(m, @"moveToTrash:", F(8), 0);
    Add(m, L(@"Delete Permanently…"), @"deleteForever:", back, Cmd | Opt);
    Alias(m, @"deleteForever:", F(8), Shift);

    m = top(L(@"Edit|menu"));
    Add(m, L(@"Undo"), @"undo:", @"z", Cmd);
    Add(m, L(@"Redo"), @"redo:", @"z", Cmd | Shift);
    Line(m);
    Add(m, L(@"Cut"), @"cut:", @"x", Cmd);
    Add(m, L(@"Copy"), @"copy:", @"c", Cmd);
    Add(m, L(@"Paste"), @"paste:", @"v", Cmd);
    Add(m, L(@"Move Here"), @"pasteMove:", @"v", Cmd | Opt);
    Add(m, L(@"Copy Path"), @"copyPath:", @"c", Cmd | Opt);
    Line(m);
    Add(m, L(@"Select All"), @"selectAll:", @"a", Cmd);
    Add(m, L(@"Select by Pattern…"), @"selectPattern:", @"a", Cmd | Opt);
    Add(m, L(@"Deselect by Pattern…"), @"deselectPattern:", @"a", Cmd | Opt | Shift);
    Add(m, L(@"Invert Selection"), @"invertSelection:", @"i", Cmd | Shift);
    Line(m);
    Add(m, L(@"Filter|command"), @"focusFilter:", @"f", Cmd);

    m = top(L(@"View|menu"));
    Add(m, @"", @"toggleSidebar:", @"s", Cmd | Ctrl);
    Add(m, @"", @"togglePreview:", @"p", Cmd | Opt);
    Add(m, @"", @"toggleCommandLine:", @"l", Cmd | Opt);
    Add(m, @"", @"toggleKeyBar:", @"", 0);
    Add(m, @"", @"toggleHidden:", @".", Cmd | Shift);
    Line(m);
    Add(m, L(@"All Files in Subfolders"), @"toggleFlat:", @"b", Cmd);
    NSMenu *sort = Submenu(m, L(@"Sort by"));
    const struct { NCSortKey key; NSString *name; } sorts[] = {
        { NCSortName, L(@"Name") }, { NCSortExtension, L(@"Ext") }, { NCSortSize, L(@"Size") },
        { NCSortModified, L(@"Modified") }, { NCSortKind, L(@"Kind") }, { NCSortAttributes, L(@"Attr") },
    };
    for (size_t i = 0; i < sizeof sorts / sizeof *sorts; i++) Add(sort, sorts[i].name, @"sortBy:", @(i + 1).stringValue, Cmd | Ctrl).tag = sorts[i].key;
    Line(m);
    NSMenu *themes = Submenu(m, L(@"Theme"));
    Add(themes, L(@"Light / dark"), @"toggleDark:", @"", 0);
    Line(themes);
    [NCTheme.names enumerateObjectsUsingBlock:^(NSString *name, NSUInteger i, BOOL *stop) {
        Add(themes, NCTheme.titles[i], @"useTheme:", @"", 0).representedObject = name;
    }];
    NSMenu *languages = Submenu(m, L(@"Language"));
    for (NSString *code in NCLanguage.codes) Add(languages, [NCLanguage nameOf:code], @"useLanguage:", @"", 0).representedObject = code;
    Line(m);
    Add(m, L(@"Refresh"), @"refresh:", @"r", Cmd);
    Line(m);
    Add(m, @"", @"switchToolbar:", @"t", Cmd | Opt);
    Add(m, L(@"Customize Toolbar…"), @"runToolbarCustomizationPalette:", @"", 0);
    Line(m);
    Add(m, @"", @"switchFullScreen:", @"f", Cmd | Ctrl);
    for (NSMenuItem *item in m.itemArray) [self nameByState:item];

    m = top(L(@"Go|menu"));
    Add(m, L(@"Back"), @"goBack:", @"[", Cmd);
    Add(m, L(@"Forward"), @"goForward:", @"]", Cmd);
    Add(m, L(@"Parent Folder"), @"goUp:", up, Cmd);
    Add(m, L(@"Home"), @"goHome:", @"h", Cmd | Shift);
    Add(m, L(@"Go to Folder…"), @"editPath:", @"l", Cmd);
    Alias(m, @"editPath:", @"g", Cmd | Shift);
    Line(m);
    Add(m, L(@"Other Panel"), @"switchPanel:", @"0", Cmd);
    Add(m, L(@"Show This Folder in the Other Panel"), @"sameFolder:", right, Cmd | Opt);
    Add(m, L(@"Swap Panels"), @"swapPanels:", @"u", Cmd);
    Add(m, L(@"Next Tab"), @"nextTab:", right, Cmd | Shift);
    Add(m, L(@"Previous Tab"), @"previousTab:", left, Cmd | Shift);

    m = top(L(@"Commands"));
    Add(m, L(@"Search Files…"), @"search:", @"f", Cmd | Shift);
    Add(m, L(@"Rename Many Files…"), @"multiRename:", @"m", Cmd | Shift);
    Line(m);
    Add(m, L(@"Compare Panels"), @"comparePanels:", @"k", Cmd);
    Add(m, L(@"Synchronize Folders…"), @"syncFolders:", @"k", Cmd | Shift);
    Add(m, L(@"Check for Differences Every 60 s"), @"toggleAutoSync:", @"", 0);
    Add(m, L(@"Compare Text Files (Left ↔ Right)"), @"diffFiles:", @"", 0);
    Add(m, L(@"Find Duplicates (Left + Right)"), @"findDuplicates:", @"", 0);
    Line(m);
    Add(m, L(@"Calculate Folder Sizes"), @"folderSizes:", @"", 0);
    Add(m, L(@"Terminal Here"), @"terminalHere:", @"", 0);
    Add(m, L(@"My Commands…"), @"macros:", @"", 0);

    m = top(L(@"Network"));
    Add(m, L(@"FTP, FTPS and SFTP Sites…"), @"siteManager:", @"", 0);
    Add(m, L(@"Connect to a Windows Share (SMB)…"), @"connectSMB:", @"", 0);
    Add(m, L(@"Disconnect"), @"disconnect:", @"", 0);

    m = top(L(@"Window"));
    Add(m, L(@"Minimize"), @"performMiniaturize:", @"m", Cmd);
    Add(m, L(@"Zoom"), @"performZoom:", @"", 0);
    NSApp.windowsMenu = m;

    m = top(L(@"Help"));
    Add(m, L(@"Keyboard Shortcuts"), @"shortcuts:", F(1), 0);
    Alias(m, @"shortcuts:", @"?", Cmd);
    Line(m);
    Add(m, @"MarGibFiles — GitHub", @"openGitHub:", @"", 0);
    Add(m, @"Blog: margib.blogspot.com", @"openBlog:", @"", 0);
    NSApp.helpMenu = m;
    NSApp.mainMenu = bar;
}

- (NSMenu *)menuForPanel:(NCPanel *)panel {
    NSMenu *m = [NSMenu new];
    if (panel.targets.count) {
        BOOL right = panel == self.left;
        Add(m, L(@"Open"), @"openSelected:", @"", 0);
        if (panel.cursor->isPackage) Add(m, L(@"Show Package Contents"), @"openPackage:", @"", 0);
        Add(m, L(@"Quick Look"), @"quickLook:", @"", 0);
        Add(m, L(@"Edit Text"), @"edit:", @"", 0);
        Line(m);
        Add(m, right ? L(@"Copy to Right Panel →") : L(@"← Copy to Left Panel"), @"copyToOther:", @"", 0);
        Add(m, right ? L(@"Move to Right Panel →") : L(@"← Move to Left Panel"), @"moveToOther:", @"", 0);
        Line(m);
        Add(m, L(@"Rename…"), @"rename:", @"", 0);
        Add(m, L(@"Duplicate"), @"duplicate:", @"", 0);
        AddTags(m);
        Add(m, L(@"Pack to ZIP…"), @"pack:", @"", 0);
        Add(m, L(@"Checksums…"), @"checksums:", @"", 0);
        Add(m, L(@"Copy Path"), @"copyPath:", @"", 0);
        Add(m, L(@"Show in Finder"), @"revealInFinder:", @"", 0);
        Line(m);
        Add(m, L(@"Move to Trash"), @"moveToTrash:", @"", 0);
        return m;
    }
    Add(m, L(@"New File…"), @"newFile:", @"", 0);
    Add(m, L(@"New Folder…"), @"newFolder:", @"", 0);
    Add(m, L(@"Paste"), @"paste:", @"", 0);
    Line(m);
    Add(m, L(@"Terminal Here"), @"terminalHere:", @"", 0);
    Add(m, L(@"Refresh"), @"refresh:", @"", 0);
    return m;
}

- (NSMenu *)bookmarksFor:(NCPanel *)panel {
    [self panelBecameActive:panel];
    NSMenu *m = [NSMenu new];
    NSArray<NSString *> *saved = [NSUserDefaults.standardUserDefaults stringArrayForKey:@"bookmarks"];
    for (NSString *path in saved) {
        NSMenuItem *item = Add(m, path.lastPathComponent, @"goBookmark:", @"", 0);
        item.representedObject = path;
        item.toolTip = path;
        item.image = NCSymbol(@"folder", nil);
        item.target = self;
    }
    if (saved.count) Line(m);
    BOOL here = [saved containsObject:panel.path];
    Add(m, here ? L(@"Remove This Folder from Bookmarks") : L(@"Bookmark This Folder"), @"toggleBookmark:", @"", 0).target = self;
    return m;
}

#pragma mark Validation

/// "Show" or "Hide": the title says what the command will do now.
- (void)nameByState:(NSMenuItem *)item {
    NSString *action = NSStringFromSelector(item.action), *title = nil;
    if ([action isEqualToString:@"toggleSidebar:"]) title = self.showsSidebar ? L(@"Hide Sidebar") : L(@"Show Sidebar");
    else if ([action isEqualToString:@"togglePreview:"]) title = self.preview.hidden ? L(@"Show Preview") : L(@"Hide Preview");
    else if ([action isEqualToString:@"toggleCommandLine:"]) title = self.showsCommandLine ? L(@"Hide Command Line") : L(@"Show Command Line");
    else if ([action isEqualToString:@"toggleKeyBar:"]) title = self.showsKeyBar ? L(@"Hide Function Keys") : L(@"Show Function Keys");
    else if ([action isEqualToString:@"toggleHidden:"]) title = [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"] ? L(@"Hide Hidden Files") : L(@"Show Hidden Files");
    else if ([action isEqualToString:@"switchToolbar:"]) title = !self.window || self.window.toolbar.visible ? L(@"Hide Toolbar") : L(@"Show Toolbar");
    else if ([action isEqualToString:@"switchFullScreen:"]) title = self.window.styleMask & NSWindowStyleMaskFullScreen ? L(@"Exit Full Screen") : L(@"Enter Full Screen");
    if (title) item.title = title;
}

- (void)switchToolbar:(id)sender { [self.window toggleToolbarShown:sender]; }
- (void)switchFullScreen:(id)sender { [self.window toggleFullScreen:sender]; }

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    static NSSet<NSString *> *always, *noText, *needsTarget, *localOnly;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSSet *(^set)(NSString *) = ^(NSString *names) { return [NSSet setWithArray:[names componentsSeparatedByString:@" "]]; };
        always = set(@"about: settings: useTheme: useLanguage: shortcuts: openGitHub: openBlog: toggleDark:");
        // Their keys mean something else while text is being typed.
        noText = set(@"moveToTrash: deleteForever: duplicate: copyPath: goUp: nextTab: previousTab: sameFolder: pasteMove: selectPattern: deselectPattern: invertSelection:");
        needsTarget = set(@"rename: copyToOther: moveToOther: duplicate: setTag: pack: unpack: browseArchive: splitFile: joinFiles: encrypt: decrypt: "
                          "checksums: verifyManifest: metadata: moveToTrash: deleteForever: copyPath: revealInFinder: copy: cut: edit: view: openPackage: openSelected:");
        localOnly = set(@"newFile: newFolder: rename: duplicate: setTag: pack: unpack: browseArchive: splitFile: joinFiles: encrypt: decrypt: checksums: "
                        "createManifest: verifyManifest: metadata: moveToTrash: deleteForever: revealInFinder: copy: cut: edit: view: openPackage: terminalHere: "
                        "syncFolders: diffFiles: search: multiRename: folderSizes: macros: moveToOther: quickLook: toggleFlat:");
    });
    NSString *action = NSStringFromSelector(item.action);
    [self nameByState:item];
    if ([action isEqualToString:@"toggleAutoSync:"]) item.state = self.autoSync != nil;
    else if ([action isEqualToString:@"useTheme:"]) item.state = [item.representedObject isEqual:NCTheme.current.name];
    else if ([action isEqualToString:@"useLanguage:"]) item.state = [item.representedObject isEqual:NCLanguage.current];
    else if ([action isEqualToString:@"sortBy:"]) item.state = item.tag == self.active.sortKey;
    else if ([action isEqualToString:@"toggleFlat:"]) item.state = self.active.place.flat;
    if ([always containsObject:action]) return YES;

    // File commands belong to the main window: an editor or a dialog in front must not trigger them.
    if (NSApp.keyWindow && NSApp.keyWindow != self.window && ![NSApp.keyWindow isKindOfClass:QLPreviewPanel.class]) return NO;
    if (self.window.attachedSheet) return NO;
    if ([noText containsObject:action] && [self.window.firstResponder isKindOfClass:NSText.class]) return NO;
    if (item.action == @selector(undo:) || item.action == @selector(redo:)) {
        BOOL undo = item.action == @selector(undo:);
        NCAction *next = undo ? self.history.undoable : self.history.redoable;
        item.title = next ? [NSString stringWithFormat:undo ? L(@"Undo: %@") : L(@"Redo: %@"), next.title] : undo ? L(@"Undo") : L(@"Redo");
        return next != nil;
    }
    if ([action isEqualToString:@"toggleFlat:"] && self.active.place.found) return NO;
    if ([needsTarget containsObject:action] && !self.active.targets.count) return NO;
    if ([localOnly containsObject:action] && self.active.place.site) return NO;
    if ([action isEqualToString:@"disconnect:"]) return self.active.place.site != nil;
    if ([action isEqualToString:@"closeTab:"]) return self.active.tabCount > 1;
    if ([action isEqualToString:@"saveDocument:"]) return NO;
    return YES;
}
@end
