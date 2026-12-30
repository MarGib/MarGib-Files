#import "MGWebWork.h"
#import "MGFold.h"
#import "MGEditor.h"
#import "MGGitSpace.h"
#import "MGGoToWork.h"
#import "MGIcons.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGPick.h"
#import "MGArchiveSpace.h"
#import "MGArchive.h"
#import "MGUI.h"

enum { Cmd = NSEventModifierFlagCommand, Shift = NSEventModifierFlagShift, Opt = NSEventModifierFlagOption, Ctrl = NSEventModifierFlagControl };

static NSString *F(int n) { unichar c = NSF1FunctionKey + n - 1; return [NSString stringWithCharacters:&c length:1]; }

static NSMenuItem *Add(NSMenu *menu, NSString *title, NSString *action, NSString *key, NSUInteger modifiers) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action ? NSSelectorFromString(action) : NULL keyEquivalent:key];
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

NSString *MGSymbolOf(NSString *action) {
    static NSDictionary<NSString *, NSString *> *all;
    if (!all) all = @{
        @"about:": @"info.circle", @"checkForUpdates:": @"arrow.down.app", @"settings:": @"gearshape", @"fullAccess:": @"lock.open", @"hide:": @"eye.slash", @"hideOtherApplications:": @"rectangle.on.rectangle.slash", @"unhideAllApplications:": @"eye", @"terminate:": @"power",
        @"newTab:": @"plus.rectangle.on.rectangle", @"newFolder:": @"folder.badge.plus", @"newFile:": @"doc.badge.plus",
        @"openSelected:": @"arrow.up.forward.square", @"quickLook:": @"eye", @"view:": @"doc.text.magnifyingglass", @"edit:": @"square.and.pencil", @"saveDocument:": @"square.and.arrow.down",
        @"copyToOther:": @"doc.on.doc", @"moveToOther:": @"arrow.right.doc.on.clipboard", @"copyTo:": @"doc.badge.arrow.up", @"moveTo:": @"arrow.right.circle", @"rename:": @"pencil", @"duplicate:": @"plus.square.on.square",
        @"pack:": @"archivebox", @"unpack:": @"shippingbox", @"browseArchive:": @"doc.zipper", @"splitFile:": @"scissors", @"joinFiles:": @"link", @"encrypt:": @"lock", @"decrypt:": @"lock.open",
        @"checksums:": @"number", @"createManifest:": @"list.bullet.rectangle", @"verifyManifest:": @"checkmark.seal", @"metadata:": @"info.circle", @"exportList:": @"tablecells",
        @"revealInFinder:": @"macwindow", @"openPackage:": @"shippingbox", @"moveToTrash:": @"trash", @"deleteForever:": @"trash.slash", @"closeTab:": @"xmark", @"reopenTab:": @"arrow.uturn.backward.square", @"performClose:": @"xmark.square",
        @"undo:": @"arrow.uturn.backward", @"redo:": @"arrow.uturn.forward", @"cut:": @"scissors", @"copy:": @"doc.on.doc", @"paste:": @"doc.on.clipboard", @"pasteMove:": @"arrow.right.doc.on.clipboard",
        @"shareFiles:": @"square.and.arrow.up", @"copyImage:": @"photo.on.rectangle", @"copyPath:": @"point.topleft.down.curvedto.point.bottomright.up", @"selectAll:": @"checkmark.square", @"selectPattern:": @"plus.magnifyingglass", @"deselectPattern:": @"minus.magnifyingglass",
        @"selectType:": @"plus.square.on.square", @"deselectType:": @"minus.square", @"restoreSelection:": @"arrow.uturn.backward.square", @"finderInfo:": @"info.square", @"openWith:": @"arrow.up.forward.app",
        @"invertSelection:": @"square.lefthalf.filled", @"focusFilter:": @"line.3.horizontal.decrease",
        @"toggleSidebar:": @"sidebar.left", @"togglePreview:": @"sidebar.right", @"toggleFold:": @"arrow.right.to.line", @"toggleCommandLine:": @"chevron.right.square", @"toggleKeyBar:": @"keyboard", @"toggleHidden:": @"eye.slash",
        @"toggleFlat:": @"list.bullet.indent", @"refresh:": @"arrow.clockwise", @"switchToolbar:": @"menubar.rectangle", @"runToolbarCustomizationPalette:": @"wrench",
        @"switchFullScreen:": @"arrow.up.left.and.arrow.down.right", @"toggleDark:": @"circle.lefthalf.filled",
        @"goBack:": @"chevron.left", @"goForward:": @"chevron.right", @"goUp:": @"chevron.up", @"goHome:": @"house", @"goTo:": @"magnifyingglass", @"recentFolders:": @"clock", @"editPath:": @"folder", @"leftDisk:": @"internaldrive", @"rightDisk:": @"internaldrive", @"switchPanel:": @"rectangle.split.2x1",
        @"sameFolder:": @"rectangle.on.rectangle", @"swapPanels:": @"arrow.left.arrow.right", @"nextTab:": @"arrow.right.square", @"previousTab:": @"arrow.left.square",
        @"saveAsWebsite:": @"globe.badge.chevron.backward", @"siteHistory:": @"clock", @"openWebsite:": @"globe", @"websiteSettings:": @"gearshape", @"terminalThere:": @"terminal", @"rights:": @"lock.doc",
        @"siteManager:": @"network", @"connectSMB:": @"externaldrive.connected.to.line.below", @"cloneRepository:": @"square.and.arrow.down.on.square", @"disconnect:": @"xmark.circle",
        @"search:": @"magnifyingglass", @"photosFromPhone:": @"iphone.gen2", @"multiRename:": @"character.cursor.ibeam", @"comparePanels:": @"notequal.square", @"syncFolders:": @"arrow.triangle.2.circlepath",
        @"toggleAutoSync:": @"timer", @"diffFiles:": @"doc.text.below.ecg", @"findDuplicates:": @"doc.on.doc.fill", @"folderSizes:": @"chart.pie", @"terminalHere:": @"terminal", @"macros:": @"command",
        @"performMiniaturize:": @"minus.rectangle", @"arrangeInFront:": @"square.stack.3d.up", @"performZoom:": @"arrow.up.left.and.down.right.magnifyingglass", @"shortcuts:": @"keyboard", @"openPage:": @"globe", @"openBlog:": @"globe",
        @"help:": @"questionmark.circle", @"fromCommander:": @"arrow.right.square", @"backup:": @"checkmark.shield", @"problemLog:": @"list.bullet.clipboard", @"aboutAuthor:": @"person.crop.circle", @"openLinkedIn:": @"briefcase", @"openLicense:": @"doc.plaintext",
        @"gitWindow:": @"arrow.triangle.branch", @"gitDiff:": @"plus.forwardslash.minus", @"gitHistory:": @"clock", @"gitPeople:": @"person.2", @"gitPast:": @"clock.arrow.circlepath", @"gitOnlyChanged:": @"line.3.horizontal.decrease.circle", @"gitFetch:": @"arrow.triangle.2.circlepath",
        @"gitPull:": @"arrow.down.to.line", @"gitPush:": @"arrow.up.to.line", @"gitNewBranch:": @"plus", @"gitBranches:": @"list.bullet", @"gitWeb:": @"globe", @"gitCopyLink:": @"link", @"gitRestore:": @"arrow.uturn.backward", @"gitIgnore:": @"eye.slash", @"gitInstall:": @"questionmark.circle", @"gitProject:": @"plus.circle",
    };
    return all[action];
}

/// Gives every command its symbol. Themes and colour tags are not in the list, they have pictures of their own.
static void Decorate(NSMenu *menu) {
    for (NSMenuItem *item in menu.itemArray) {
        NSString *symbol = !item.action ? nil : MGSymbolOf(NSStringFromSelector(item.action));
        if (symbol) MGMenuImage(item, MGSymbol(symbol, nil));
    }
}

/// Symbols of the menu bar are made when a menu opens for the first time, so the program starts sooner.
@interface MGMenuPainter : NSObject <NSMenuDelegate>
@end
@implementation MGMenuPainter
- (void)menuWillOpen:(NSMenu *)menu { Decorate(menu); menu.delegate = nil; }
@end
static void DecorateLater(NSMenu *menu) {
    static MGMenuPainter *painter;   // menus do not keep their delegate
    if (!painter) painter = [MGMenuPainter new];
    for (NSMenuItem *item in menu.itemArray) if (item.submenu) { item.submenu.delegate = painter; DecorateLater(item.submenu); }
}

/// A submenu inside a menu, with a symbol like the commands around it.
static NSMenu *Group(NSMenu *menu, NSString *title, NSString *symbol) {
    NSMenu *sub = Submenu(menu, title);
    MGMenuImage(menu.itemArray.lastObject, MGSymbol(symbol, nil));
    return sub;
}

static NSString *Tag(MGTag tag) {
    switch (tag) {
        case MGTagRed: return L(@"Red");
        case MGTagOrange: return L(@"Orange");
        case MGTagGreen: return L(@"Green");
        case MGTagBlue: return L(@"Blue");
        case MGTagPurple: return L(@"Purple");
        case MGTagNone: return L(@"None|tag");
    }
    return nil;
}
NSString *MGTagName(MGTag tag) { return tag ? Tag(tag) : nil; }

void MGAddTags(NSMenu *menu) {
    NSMenu *tags = Group(menu, L(@"Color tag"), @"tag");
    const MGTag list[] = { MGTagRed, MGTagOrange, MGTagGreen, MGTagBlue, MGTagPurple, MGTagNone };
    for (size_t i = 0; i < sizeof list / sizeof *list; i++) {
        NSMenuItem *item = Add(tags, Tag(list[i]), @"setTag:", @"", 0);
        item.tag = list[i];
        NSColor *color = [MGTheme colorForTag:list[i]];
        if (color) MGMenuImage(item, [MGSymbol(@"circle.fill", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithHierarchicalColor:color]]);
        else MGMenuImage(item, MGSymbol(@"circle.slash", nil));
    }
}

@implementation MGMain (Menus)

- (void)buildMenus {
    NSMenu *bar = [NSMenu new];
    NSMenu *(^top)(NSString *) = ^(NSString *title) { return Submenu(bar, title); };
    NSString *up = @"\uF700", *down = @"\uF701", *back = @"\b", *left = @"\uF702", *right = @"\uF703";

    NSMenu *m = top(@"MarGib Files");
    Add(m, L(@"About MarGib Files"), @"about:", @"", 0);
    Add(m, L(@"Check for Updates…"), @"checkForUpdates:", @"", 0);
    Line(m);
    Add(m, L(@"Settings…"), @"settings:", @",", Cmd);
    Add(m, L(@"Access to All Folders…"), @"fullAccess:", @"", 0);
    Line(m);
    NSApp.servicesMenu = Group(m, L(@"Services"), @"puzzlepiece.extension");
    Line(m);
    Add(m, L(@"Hide MarGib Files"), @"hide:", @"h", Cmd);
    Add(m, L(@"Hide Others"), @"hideOtherApplications:", @"h", Cmd | Opt);
    Add(m, L(@"Show All"), @"unhideAllApplications:", @"", 0);
    Line(m);
    Add(m, L(@"Quit MarGib Files"), @"terminate:", @"q", Cmd);

    m = top(L(@"File"));
    Add(m, L(@"New Tab"), @"newTab:", @"t", Cmd);
    Add(m, L(@"New Folder…"), @"newFolder:", F(7), 0);
    Alias(m, @"newFolder:", @"n", Cmd | Shift);
    Add(m, L(@"New File…"), @"newFile:", F(4), Shift);
    Line(m);
    Add(m, L(@"Open"), @"openSelected:", @"o", Cmd);
    Add(m, L(@"Open With"), nil, @"", 0).submenu = self.openWithMenu;
    MGMenuImage(m.itemArray.lastObject, MGSymbol(@"arrow.up.forward.app", nil));
    Add(m, L(@"Quick Look"), @"quickLook:", @"y", Cmd);
    Add(m, L(@"View"), @"view:", F(3), 0);
    Add(m, L(@"Edit Text"), @"edit:", F(4), 0);
    Add(m, L(@"Save"), @"saveDocument:", @"s", Cmd);
    Line(m);
    Add(m, L(@"Copy to Other Panel"), @"copyToOther:", F(5), 0);
    Add(m, L(@"Move to Other Panel"), @"moveToOther:", F(6), 0);
    Add(m, L(@"Copy To…"), @"copyTo:", F(5), Shift);
    Add(m, L(@"Move To…"), @"moveTo:", @"", 0);
    Add(m, L(@"Rename…"), @"rename:", F(2), 0);
    Alias(m, @"renameOne:", F(6), Shift);
    Add(m, L(@"Duplicate"), @"duplicate:", @"d", Cmd);
    MGAddTags(m);
    Line(m);
    NSMenu *archive = Group(m, L(@"Archive and Encryption"), @"archivebox");
    Add(archive, L(@"Pack…"), @"pack:", F(5), Opt);
    Add(archive, L(@"Unpack"), @"unpack:", F(9), Opt);
    Add(archive, L(@"Open Archive"), @"browseArchive:", @"", 0);
    Line(archive);
    Add(archive, L(@"Split File…"), @"splitFile:", @"", 0);
    Add(archive, L(@"Join Parts (.001)"), @"joinFiles:", @"", 0);
    Line(archive);
    Add(archive, L(@"Encrypt AES-256 (.mgenc)…"), @"encrypt:", @"", 0);
    Add(archive, L(@"Decrypt (.mgenc)…"), @"decrypt:", @"", 0);
    NSMenu *sums = Group(m, L(@"Checksums"), @"number");
    Add(sums, L(@"Checksums (SHA-256, MD5)…"), @"checksums:", @"", 0);
    Add(sums, L(@"Create .sha256 Manifest"), @"createManifest:", @"", 0);
    Add(sums, L(@"Verify .sha256 Manifest"), @"verifyManifest:", @"", 0);
    Add(m, L(@"Share…"), @"shareFiles:", @"s", Cmd | Shift);
    Add(m, L(@"Metadata and EXIF…"), @"metadata:", @"i", Cmd);
    Add(m, L(@"Info in Finder"), @"finderInfo:", @"\r", Opt);
    Add(m, L(@"Export File List…"), @"exportList:", @"", 0);
    Add(m, L(@"Show in Finder"), @"revealInFinder:", @"r", Cmd | Opt);
    Add(m, L(@"Show Package Contents"), @"openPackage:", @"", 0);
    Line(m);
    Add(m, L(@"Move to Trash"), @"moveToTrash:", back, Cmd);
    Alias(m, @"moveToTrash:", F(8), 0);
    Add(m, L(@"Delete Permanently…"), @"deleteForever:", back, Cmd | Opt);
    Alias(m, @"deleteForever:", F(8), Shift);
    Line(m);
    Add(m, L(@"Close Tab"), @"closeTab:", @"w", Cmd);
    Add(m, L(@"Reopen Closed Tab"), @"reopenTab:", @"t", Cmd | Shift);
    Add(m, L(@"Close Window"), @"performClose:", @"w", Cmd | Shift);

    m = top(L(@"Edit|menu"));
    Add(m, L(@"Undo"), @"undo:", @"z", Cmd);
    Add(m, L(@"Redo"), @"redo:", @"z", Cmd | Shift);
    Line(m);
    Add(m, L(@"Cut"), @"cut:", @"x", Cmd);
    Add(m, L(@"Copy"), @"copy:", @"c", Cmd);
    Add(m, L(@"Copy Image"), @"copyImage:", @"", 0);
    Add(m, L(@"Paste"), @"paste:", @"v", Cmd);
    Add(m, L(@"Move Here"), @"pasteMove:", @"v", Cmd | Opt);
    Add(m, L(@"Copy Path"), @"copyPath:", @"c", Cmd | Opt);
    Line(m);
    Add(m, L(@"Select All"), @"selectAll:", @"a", Cmd);
    Add(m, L(@"Select by Pattern…"), @"selectPattern:", @"a", Cmd | Opt);
    Add(m, L(@"Deselect by Pattern…"), @"deselectPattern:", @"a", Cmd | Opt | Shift);
    Add(m, L(@"Select This Type"), @"selectType:", @"+", Opt);
    Add(m, L(@"Deselect This Type"), @"deselectType:", @"-", Opt);
    Add(m, L(@"Invert Selection"), @"invertSelection:", @"", 0);   // * in the list
    Add(m, L(@"Restore Selection"), @"restoreSelection:", @"", 0);   // and /
    Line(m);
    Add(m, L(@"Filter|command"), @"focusFilter:", @"f", Cmd);

    m = top(L(@"View|menu"));
    Add(m, @"", @"toggleSidebar:", @"s", Cmd | Ctrl);
    Alias(m, @"toggleSidebar:", F(9), 0);
    Add(m, @"", @"togglePreview:", @"p", Cmd | Opt);
    Add(m, @"", @"toggleFold:", @"0", Cmd | Opt);
    Alias(m, @"toggleFold:", F(9), Shift);
    Add(m, @"", @"toggleCommandLine:", @"l", Cmd | Opt);
    Add(m, @"", @"toggleKeyBar:", @"", 0);
    Add(m, @"", @"toggleHidden:", @".", Cmd | Shift);
    Line(m);
    Add(m, L(@"All Files in Subfolders"), @"toggleFlat:", @"b", Cmd);
    NSMenu *sort = Group(m, L(@"Sort by"), @"arrow.up.arrow.down");
    const struct { MGSortKey key; NSString *name; } sorts[] = {
        { MGSortName, L(@"Name") }, { MGSortExtension, L(@"Ext") }, { MGSortSize, L(@"Size") },
        { MGSortModified, L(@"Modified") }, { MGSortKind, L(@"Kind") }, { MGSortAttributes, L(@"Attr") },
    };
    for (size_t i = 0; i < sizeof sorts / sizeof *sorts; i++) Add(sort, sorts[i].name, @"sortBy:", @(i + 1).stringValue, Cmd | Ctrl).tag = sorts[i].key;
    Line(m);
    NSMenu *themes = Group(m, L(@"Theme"), @"paintpalette");
    Add(themes, L(@"Light / dark"), @"toggleDark:", @"", 0);
    Line(themes);
    [MGTheme.names enumerateObjectsUsingBlock:^(NSString *name, NSUInteger i, BOOL *stop) {
        MGTheme *theme = [MGTheme themeNamed:name];
        if (i && theme.dark != [MGTheme themeNamed:MGTheme.names[i - 1]].dark) Line(themes);
        Add(themes, MGTheme.titles[i], @"useTheme:", @"", 0).representedObject = name;
        if (!theme.appearance) MGMenuImage(themes.itemArray.lastObject, MGSwatch(NSColor.whiteColor, NSColor.blackColor));   // follows macOS
        else [theme.appearance performAsCurrentDrawingAppearance:^{ MGMenuImage(themes.itemArray.lastObject, MGSwatch(theme.background, theme.accent)); }];
    }];
    NSMenu *icons = Group(m, L(@"Toolbar Icons"), @"swatchpalette");
    for (MGToolColor *c in MGToolColors()) {
        Add(icons, c.title, @"useToolbarColor:", @"", 0).representedObject = c.name;
        MGMenuImage(icons.itemArray.lastObject, c.swatch);
    }
    NSMenu *languages = Group(m, L(@"Language"), @"character.bubble");
    for (NSString *code in MGLanguage.codes) Add(languages, [MGLanguage nameOf:code], @"useLanguage:", @"", 0).representedObject = code;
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
    Add(m, L(@"Go To…"), @"goTo:", @"p", Cmd);
    Add(m, L(@"Recent Folders"), @"recentFolders:", down, Opt);
    Add(m, L(@"Go to Folder…"), @"editPath:", @"l", Cmd);
    Alias(m, @"editPath:", @"g", Cmd | Shift);
    Add(m, L(@"Disk of the Left Panel…"), @"leftDisk:", F(1), Opt);
    Add(m, L(@"Disk of the Right Panel…"), @"rightDisk:", F(2), Opt);
    Line(m);
    Add(m, L(@"Other Panel"), @"switchPanel:", @"0", Cmd);
    Add(m, L(@"Show This Folder in the Other Panel"), @"sameFolder:", right, Cmd | Opt);
    Add(m, L(@"Swap Panels"), @"swapPanels:", @"u", Cmd);
    Add(m, L(@"Next Tab"), @"nextTab:", right, Cmd | Shift);
    Add(m, L(@"Previous Tab"), @"previousTab:", left, Cmd | Shift);

    m = top(L(@"Commands"));
    Add(m, L(@"Search Files…"), @"search:", @"f", Cmd | Shift);
    Alias(m, @"search:", F(7), Opt);
    Add(m, L(@"Photos from a Phone…"), @"photosFromPhone:", @"i", Cmd | Shift);
    Add(m, L(@"Rename Many Files…"), @"multiRename:", @"m", Cmd | Shift);
    Line(m);
    Add(m, L(@"Compare Panels"), @"comparePanels:", @"k", Cmd);
    Add(m, L(@"Synchronize Folders…"), @"syncFolders:", @"k", Cmd | Shift);
    Add(m, L(@"Check for Differences Every 60 s"), @"toggleAutoSync:", @"", 0);
    Add(m, L(@"Compare Text Files (Left ↔ Right)"), @"diffFiles:", @"", 0);
    Add(m, L(@"Find Duplicates (Left + Right)"), @"findDuplicates:", @"", 0);
    Line(m);
    Add(m, L(@"Backup to Clouds…"), @"backup:", @"", 0);
    Add(m, L(@"Calculate Folder Sizes"), @"folderSizes:", @"", 0);
    Add(m, L(@"Terminal Here"), @"terminalHere:", @"", 0);
    Add(m, L(@"My Commands…"), @"macros:", @"", 0);

    NSMenu *git = m = top(@"Git");
    Add(m, L(@"Changes and Commit…"), @"gitWindow:", @"g", Cmd);
    Add(m, L(@"What Changed in This File"), @"gitDiff:", @"e", Cmd);
    Add(m, L(@"History of This Folder"), @"gitHistory:", @"j", Cmd);
    Add(m, L(@"Who Changed the Lines"), @"gitPeople:", @"", 0);
    Add(m, L(@"This Folder from the Past…"), @"gitPast:", @"", 0);
    Add(m, L(@"Show Only Changed Files"), @"gitOnlyChanged:", @"", 0);
    Line(m);
    Add(m, L(@"Check Server"), @"gitFetch:", @"", 0);
    Add(m, L(@"Pull|git"), @"gitPull:", @"", 0);
    Add(m, L(@"Push|git"), @"gitPush:", @"", 0);
    Line(m);
    NSMenu *branches = Group(m, L(@"Branch|git"), @"arrow.triangle.branch");
    Line(m);
    Add(m, L(@"Open on GitHub"), @"gitWeb:", @"", 0);
    Add(m, L(@"Copy Link to File"), @"gitCopyLink:", @"", 0);
    Add(m, L(@"Add to My Projects"), @"gitProject:", @"", 0);
    Add(m, L(@"Terminal Here"), @"terminalHere:", @"", 0);
    Add(m, L(@"How to Install Git…"), @"gitInstall:", @"", 0).hidden = YES;

    m = top(L(@"Network|menu"));
    Add(m, L(@"FTP, FTPS and SFTP Sites…"), @"siteManager:", @"", 0);
    Add(m, L(@"Connect to a Windows Share (SMB)…"), @"connectSMB:", @"", 0);
    Add(m, L(@"Clone Repository…"), @"cloneRepository:", @"", 0);
    Line(m);
    Add(m, L(@"Save as Website…"), @"saveAsWebsite:", @"", 0);
    Add(m, L(@"History of Sending"), @"siteHistory:", @"", 0);
    Add(m, L(@"Open Website"), @"openWebsite:", @"", 0);
    Add(m, L(@"Settings of the Website…"), @"websiteSettings:", @"", 0);
    Line(m);
    Add(m, L(@"Terminal on the Server"), @"terminalThere:", @"", 0);
    Add(m, L(@"Permissions…"), @"rights:", @"", 0);
    Add(m, L(@"Disconnect"), @"disconnect:", @"", 0);

    m = top(L(@"Window"));
    Add(m, L(@"Minimize"), @"performMiniaturize:", @"m", Cmd);
    Add(m, L(@"Zoom"), @"performZoom:", @"", 0);
    Line(m);
    Add(m, L(@"Bring All to Front"), @"arrangeInFront:", @"", 0);
    NSApp.windowsMenu = m;

    m = top(L(@"Help"));
    Add(m, L(@"MarGib Files Help"), @"help:", F(1), 0);
    Alias(m, @"help:", @"?", Cmd);
    Add(m, L(@"Keyboard Shortcuts"), @"shortcuts:", F(1), Shift);
    Add(m, L(@"Moving from Total Commander…"), @"fromCommander:", @"", 0);
    Line(m);
    Add(m, L(@"Check for Updates…"), @"checkForUpdates:", @"", 0);
    Add(m, L(@"Problem Log"), @"problemLog:", @"", 0);
    Line(m);
    Add(m, L(@"Author and License"), @"aboutAuthor:", @"", 0);
    Add(m, @"Blog: margib.blogspot.com", @"openBlog:", @"", 0);
    Add(m, @"MarGib Files: files.margib.smallhost.pl", @"openPage:", @"", 0);
    Add(m, @"LinkedIn: Mariusz Gibki", @"openLinkedIn:", @"", 0);
    Add(m, L(@"GPL-3.0 License"), @"openLicense:", @"", 0);
    Line(m);
    Add(m, @"MarGib Files " @MG_VERSION, @"checkForUpdates:", @"", 0);
    NSApp.helpMenu = m;
    DecorateLater(bar);
    // These two change with the folder.
    Decorate(git);
    git.identifier = @"git";
    branches.identifier = @"branches";
    branches.autoenablesItems = NO;
    git.delegate = branches.delegate = self;
    [self menuNeedsUpdate:branches];   // the manual looks for its commands
    NSApp.mainMenu = bar;
}

- (NSMenu *)gitMenu {
    for (NSMenuItem *item in NSApp.mainMenu.itemArray) if ([item.submenu.identifier isEqualToString:@"git"]) return item.submenu;
    return nil;
}

- (NSMenu *)menuForPanel:(MGPanel *)panel {
    NSMenu *m = [NSMenu new];
    if (panel.targets.count) {
        BOOL right = panel == self.left;
        Add(m, L(@"Open"), @"openSelected:", @"", 0);
        if ([MGArchiveSpace at:panel.targetPaths[0]] || ![MGSpaces of:panel.targetPaths[0]]) {
            Add(m, L(@"Open With"), nil, @"", 0).submenu = self.openWithMenu;
            MGMenuImage(m.itemArray.lastObject, MGSymbol(@"arrow.up.forward.app", nil));
        } else Add(m, L(@"Open With"), @"openWith:", @"", 0).toolTip = [panel.place.space refuses:MGNeedRealPath];
        if (panel.cursor && panel.cursor->isPackage) Add(m, L(@"Show Package Contents"), @"openPackage:", @"", 0);
        Add(m, L(@"Quick Look"), @"quickLook:", @"", 0);
        Add(m, L(@"Edit Text"), @"edit:", @"", 0);
        Add(m, L(@"Share…"), @"shareFiles:", @"", 0);
        Line(m);
        Add(m, right ? L(@"Copy to Right Panel →") : L(@"← Copy to Left Panel"), @"copyToOther:", @"", 0);
        Add(m, right ? L(@"Move to Right Panel →") : L(@"← Move to Left Panel"), @"moveToOther:", @"", 0);
        Add(m, L(@"Copy To…"), @"copyTo:", @"", 0);
        Add(m, L(@"Cut"), @"cut:", @"", 0);
        Add(m, L(@"Copy"), @"copy:", @"", 0);
        if (self.pictureToCopy) Add(m, L(@"Copy Image"), @"copyImage:", @"", 0);
        Add(m, L(@"Paste"), @"paste:", @"", 0);
        Line(m);
        Add(m, L(@"Rename…"), @"rename:", @"", 0);
        Add(m, L(@"Duplicate"), @"duplicate:", @"", 0);
        MGAddTags(m);
        Line(m);
        Add(m, L(@"Pack…"), @"pack:", @"", 0);
        MGItem *one = panel.targets.count == 1 && !panel.targets[0]->isFolder ? panel.targets[0] : nil;
        if (panel.place.isLocalFolder && panel.targets.count && panel.targets[0]->isFolder) Add(m, L(@"Backup to Clouds…"), @"backup:", @"", 0);
        if (one && [MGArchive isArchiveName:one->name]) Add(m, L(@"Unpack"), @"unpack:", @"", 0);
        else if (one && [MGArchive isArchiveInside:one->name]) Add(m, L(@"Open as Archive"), @"browseArchive:", @"", 0);
        else if (one && [@[@"MGENC", @"NCENC"] containsObject:one->extension]) Add(m, L(@"Decrypt (.mgenc)…"), @"decrypt:", @"", 0);
        Add(m, L(@"Checksums…"), @"checksums:", @"", 0);
        Add(m, L(@"Copy Path"), @"copyPath:", @"", 0);
        Add(m, L(@"Show in Finder"), @"revealInFinder:", @"", 0);
        if (panel.repo || [MGGitSpace at:panel.path]) {
            NSMenu *git = Group(m, @"Git", @"arrow.triangle.branch");
            Add(git, L(@"What Changed in This File"), @"gitDiff:", @"", 0);
            Add(git, L(@"History of This Folder"), @"gitHistory:", @"", 0);
            Add(git, L(@"Who Changed the Lines"), @"gitPeople:", @"", 0);
            Add(git, L(@"This Folder from the Past…"), @"gitPast:", @"", 0);
            Add(git, L(@"Copy Link to File"), @"gitCopyLink:", @"", 0);
            Line(git);
            Add(git, L(@"Restore Last Version…"), @"gitRestore:", @"", 0);
            Add(git, L(@"Ignore in Git"), @"gitIgnore:", @"", 0);
            Decorate(git);
        }
        Line(m);
        if (panel.place.server) {
            if (!panel.keeper && panel.targets.count == 1 && panel.targets[0]->isFolder && self.other.place.isLocalFolder) Add(m, L(@"Save as Website…"), @"saveAsWebsite:", @"", 0).tag = 1;
            Add(m, L(@"Permissions…"), @"rights:", @"", 0);
            Line(m);
        } else if (panel.keeper.web.address.length) { Add(m, L(@"Open Website"), @"openWebsite:", @"", 0); Line(m); }
        Add(m, panel.place.server ? L(@"Delete on the Server") : [MGArchiveSpace at:panel.path] ? L(@"Remove from the archive") : L(@"Move to Trash"), @"moveToTrash:", @"", 0);
        Line(m);
        Add(m, L(@"Info in Finder"), @"finderInfo:", @"", 0);
        Decorate(m);
        return m;
    }
    Add(m, L(@"New File…"), @"newFile:", @"", 0);
    Add(m, L(@"New Folder…"), @"newFolder:", @"", 0);
    Add(m, L(@"Paste"), @"paste:", @"", 0);
    Line(m);
    if (panel.place.server) {
        if (!panel.keeper && self.other.place.isLocalFolder) Add(m, L(@"Save as Website…"), @"saveAsWebsite:", @"", 0);
        Add(m, L(@"Terminal on the Server"), @"terminalThere:", @"", 0);
    } else Add(m, L(@"Terminal Here"), @"terminalHere:", @"", 0);
    Add(m, L(@"Refresh"), @"refresh:", @"", 0);
    Decorate(m);
    return m;
}

- (NSMenu *)bookmarksFor:(MGPanel *)panel {
    [self panelBecameActive:panel];
    NSMenu *m = [NSMenu new];
    NSArray<NSString *> *saved = MGBookmarks.paths;
    for (NSString *path in saved) {
        NSMenuItem *item = Add(m, [MGBookmarks nameOf:path] ?: MGFolderName(path), @"goBookmark:", @"", 0);
        item.representedObject = path;
        item.toolTip = MGWritten(path);
        MGMenuImage(item, MGFolderIcon(@"star.fill", MGTheme.current.accent, 16));
        item.target = self;
    }
    if (saved.count) Line(m);
    BOOL here = [saved containsObject:panel.path];
    Add(m, here ? L(@"Remove This Folder from Bookmarks") : L(@"Bookmark This Folder"), @"toggleBookmark:", @"", 0).target = self;
    MGMenuImage(m.itemArray.lastObject, MGSymbol(here ? @"star.slash" : @"star", nil));
    return m;
}

#pragma mark Validation

/// "Show" or "Hide": the title says what the command will do now.
- (void)nameByState:(NSMenuItem *)item {
    NSString *action = NSStringFromSelector(item.action), *title = nil;
    if ([action isEqualToString:@"toggleSidebar:"]) title = self.showsSidebar ? L(@"Hide Sidebar") : L(@"Show Sidebar");
    else if ([action isEqualToString:@"togglePreview:"]) title = self.preview.hidden ? L(@"Show Preview") : L(@"Hide Preview");
    else if ([action isEqualToString:@"toggleFold:"]) title = self.foldedPanel ? L(@"Expand Panel") : L(@"Fold the Other Panel");
    else if ([action isEqualToString:@"toggleCommandLine:"]) title = self.showsCommandLine ? L(@"Hide Command Line") : L(@"Show Command Line");
    else if ([action isEqualToString:@"toggleKeyBar:"]) title = self.showsKeyBar ? L(@"Hide Function Keys") : L(@"Show Function Keys");
    else if ([action isEqualToString:@"toggleHidden:"]) title = [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"] ? L(@"Hide Hidden Files") : L(@"Show Hidden Files");
    else if ([action isEqualToString:@"switchToolbar:"]) title = !self.window || self.window.toolbar.visible ? L(@"Hide Toolbar") : L(@"Show Toolbar");
    else if ([action isEqualToString:@"switchFullScreen:"]) title = self.window.styleMask & NSWindowStyleMaskFullScreen ? L(@"Exit Full Screen") : L(@"Enter Full Screen");
    if (title) item.title = title;
    if ([action hasPrefix:@"git"]) [self nameGit:item]; else [self nameWeb:item];
}

- (void)switchToolbar:(id)sender { [self.window toggleToolbarShown:sender]; }
- (void)switchFullScreen:(id)sender { [self.window toggleFullScreen:sender]; }

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    static NSSet<NSString *> *always, *noText, *needsTarget, *localOnly, *realOnly, *writing, *deleting, *looking, *ofWebs;
    static NSHashTable<NSMenuItem *> *said;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSSet *(^set)(NSString *) = ^(NSString *names) { return [NSSet setWithArray:[names componentsSeparatedByString:@" "]]; };
        always = set(@"about: checkForUpdates: problemLog: settings: fullAccess: useTheme: useToolbarColor: useLanguage: help: aboutAuthor: shortcuts: openPage: openBlog: openLinkedIn: openLicense: toggleDark:");
        // Their keys mean something else while text is being typed.
        noText = set(@"moveToTrash: deleteForever: duplicate: copyPath: goUp: nextTab: previousTab: sameFolder: pasteMove: selectPattern: deselectPattern: invertSelection: selectType: deselectType: restoreSelection: finderInfo: recentFolders:");
        needsTarget = set(@"rename: renameOne: copyToOther: moveToOther: copyTo: moveTo: duplicate: setTag: pack: unpack: browseArchive: splitFile: joinFiles: encrypt: decrypt: "
                          "checksums: verifyManifest: metadata: moveToTrash: deleteForever: copyPath: revealInFinder: copy: cut: edit: view: openPackage: openSelected: shareFiles:");
        said = [NSHashTable weakObjectsHashTable];
        writing = set(@"newFile: newFolder: rename: renameOne: multiRename: paste: pasteMove: edit: duplicate:");
        deleting = set(@"moveToTrash: deleteForever: cut:");
        ofWebs = set(@"saveAsWebsite: siteHistory: openWebsite: websiteSettings: terminalThere: rights:");
        looking = set(@"view: quickLook: toggleFlat:");
        realOnly = set(@"setTag: revealInFinder: terminalHere: macros: finderInfo:");
        localOnly = set(@"newFile: newFolder: rename: renameOne: duplicate: setTag: pack: unpack: browseArchive: splitFile: joinFiles: encrypt: decrypt: checksums: "
                        "createManifest: verifyManifest: metadata: moveToTrash: deleteForever: revealInFinder: copy: copyImage: cut: edit: view: openPackage: terminalHere: "
                        "backup: syncFolders: diffFiles: search: multiRename: folderSizes: macros: moveToOther: copyTo: moveTo: quickLook: toggleFlat:");
    });
    NSString *action = NSStringFromSelector(item.action);
    [self nameByState:item];
    if ([action isEqualToString:@"useTheme:"]) item.state = [item.representedObject isEqual:MGTheme.current.name];
    else if ([action isEqualToString:@"useLanguage:"]) item.state = [item.representedObject isEqual:MGLanguage.current];
    else if ([action isEqualToString:@"useToolbarColor:"]) item.state = [item.representedObject isEqual:[NSUserDefaults.standardUserDefaults stringForKey:@"toolbarColor"]];
    else if ([action isEqualToString:@"sortBy:"]) item.state = item.tag == self.active.sortKey;
    else if ([action isEqualToString:@"toggleFlat:"]) item.state = self.active.place.flat;
    if ([always containsObject:action]) return YES;

    // File commands belong to the main window: an editor or a dialog in front must not trigger them.
    if (NSApp.keyWindow && NSApp.keyWindow != self.window && ![NSApp.keyWindow isKindOfClass:QLPreviewPanel.class]) return NO;
    if (self.window.attachedSheet) return NO;
    if ([noText containsObject:action] && [self.window.firstResponder isKindOfClass:NSText.class]) return NO;
    if (item.action == @selector(undo:) || item.action == @selector(redo:)) {
        BOOL undo = item.action == @selector(undo:);
        MGAction *next = undo ? self.history.undoable : self.history.redoable;
        item.title = next ? [NSString stringWithFormat:undo ? L(@"Undo: %@") : L(@"Redo: %@"), next.title] : undo ? L(@"Undo") : L(@"Redo");
        return next != nil;
    }
    if ([action isEqualToString:@"toggleFlat:"] && self.active.place.found) return NO;
    if ([action isEqualToString:@"copyImage:"] && !self.pictureToCopy) return NO;
    if ([needsTarget containsObject:action] && !self.active.targets.count) return NO;
    if ([action hasPrefix:@"git"]) return [self canGit:action];
    if ([ofWebs containsObject:action]) return [self canWeb:action];
    // In a folder of a phone or a server the tooltip says why a command is grey.
    id<MGSpace> space = self.active.place.space;
    NSString *why = nil;
    if (space && [writing containsObject:action]) why = [space refuses:MGNeedWrite] ?: [action isEqualToString:@"multiRename:"] && [MGArchiveSpace at:self.active.path] ? [space refuses:MGNeedRealPath] : nil;
    else if (space && [deleting containsObject:action]) why = [space refuses:MGNeedDelete];
    else if (space && ([action isEqualToString:@"moveToOther:"] || [action isEqualToString:@"moveTo:"])) why = [space refuses:MGNeedMove];
    else if (space && [realOnly containsObject:action]) why = [space refuses:MGNeedRealPath];
    else if (space && [localOnly containsObject:action] && ![looking containsObject:action]) why = [space refuses:MGNeedCopy];
    if (why || [said containsObject:item]) item.toolTip = why;
    if (why) { [said addObject:item]; return NO; }
    if ([action isEqualToString:@"disconnect:"]) return self.active.place.server != nil;
    if ([action isEqualToString:@"closeTab:"]) return self.active.tabCount > 1;
    if ([action isEqualToString:@"reopenTab:"]) return self.active.canReopenTab;
    if ([action isEqualToString:@"saveDocument:"]) return NO;
    return YES;
}
@end
