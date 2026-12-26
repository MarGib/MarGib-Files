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
    NSMenu *tags = Submenu(menu, L(@"Color tag", @"Etykieta koloru"));
    const struct { NCTag tag; NSString *name; } list[] = {
        { NCTagRed, L(@"Red", @"Czerwona") }, { NCTagOrange, L(@"Orange", @"Pomarańczowa") }, { NCTagGreen, L(@"Green", @"Zielona") },
        { NCTagBlue, L(@"Blue", @"Niebieska") }, { NCTagPurple, L(@"Purple", @"Fioletowa") }, { NCTagNone, L(@"None", @"Brak") },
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
    Add(m, L(@"About MarGibFiles", @"O programie MarGibFiles"), @"about:", @"", 0);
    Line(m);
    Add(m, L(@"Settings…", @"Ustawienia…"), @"settings:", @",", Cmd);
    Line(m);
    NSApp.servicesMenu = Submenu(m, L(@"Services", @"Usługi"));
    Line(m);
    Add(m, L(@"Hide MarGibFiles", @"Ukryj MarGibFiles"), @"hide:", @"h", Cmd);
    Add(m, L(@"Hide Others", @"Ukryj pozostałe"), @"hideOtherApplications:", @"h", Cmd | Opt);
    Add(m, L(@"Show All", @"Pokaż wszystkie"), @"unhideAllApplications:", @"", 0);
    Line(m);
    Add(m, L(@"Quit MarGibFiles", @"Zakończ MarGibFiles"), @"terminate:", @"q", Cmd);

    m = top(L(@"File", @"Plik"));
    Add(m, L(@"New File…", @"Nowy plik…"), @"newFile:", F(4), Shift);
    Add(m, L(@"New Folder…", @"Nowy folder…"), @"newFolder:", F(7), 0);
    Alias(m, @"newFolder:", @"n", Cmd | Shift);
    Add(m, L(@"New Tab", @"Nowa karta"), @"newTab:", @"t", Cmd);
    Add(m, L(@"Close Tab", @"Zamknij kartę"), @"closeTab:", @"w", Cmd);
    Line(m);
    Add(m, L(@"Open", @"Otwórz"), @"openSelected:", @"o", Cmd);
    Add(m, L(@"View", @"Podgląd"), @"view:", F(3), 0);
    Add(m, L(@"Quick Look", @"Szybki przegląd"), @"quickLook:", @"y", Cmd);
    Add(m, L(@"Edit Text", @"Edytuj tekst"), @"edit:", F(4), 0);
    Add(m, L(@"Save", @"Zapisz"), @"saveDocument:", @"s", Cmd);
    Add(m, L(@"Show in Finder", @"Pokaż w Finderze"), @"revealInFinder:", @"r", Cmd | Opt);
    Add(m, L(@"Show Package Contents", @"Pokaż zawartość pakietu"), @"openPackage:", @"", 0);
    Line(m);
    Add(m, L(@"Copy to Other Panel", @"Kopiuj do drugiego panelu"), @"copyToOther:", F(5), 0);
    Add(m, L(@"Move to Other Panel", @"Przenieś do drugiego panelu"), @"moveToOther:", F(6), 0);
    Add(m, L(@"Rename…", @"Zmień nazwę…"), @"rename:", F(2), 0);
    Add(m, L(@"Duplicate", @"Duplikuj"), @"duplicate:", @"d", Cmd);
    AddTags(m);
    Line(m);
    Add(m, L(@"Pack to ZIP…", @"Spakuj do ZIP…"), @"pack:", @"", 0);
    Add(m, L(@"Unpack", @"Rozpakuj"), @"unpack:", @"", 0);
    Add(m, L(@"Browse Inside ZIP…", @"Przeglądaj ZIP…"), @"browseArchive:", @"", 0);
    Add(m, L(@"Split File…", @"Podziel plik…"), @"splitFile:", @"", 0);
    Add(m, L(@"Join Parts (.001)", @"Połącz części (.001)"), @"joinFiles:", @"", 0);
    Add(m, L(@"Encrypt AES-256 (.ncenc)…", @"Zaszyfruj AES-256 (.ncenc)…"), @"encrypt:", @"", 0);
    Add(m, L(@"Decrypt (.ncenc)…", @"Odszyfruj (.ncenc)…"), @"decrypt:", @"", 0);
    Line(m);
    Add(m, L(@"Checksums (SHA-256, MD5)…", @"Sumy kontrolne (SHA-256, MD5)…"), @"checksums:", @"", 0);
    Add(m, L(@"Create .sha256 Manifest", @"Utwórz listę .sha256"), @"createManifest:", @"", 0);
    Add(m, L(@"Verify .sha256 Manifest", @"Sprawdź listę .sha256"), @"verifyManifest:", @"", 0);
    Add(m, L(@"Metadata and EXIF…", @"Metadane i EXIF…"), @"metadata:", @"i", Cmd);
    Add(m, L(@"Export File List…", @"Eksportuj listę plików…"), @"exportList:", @"", 0);
    Line(m);
    Add(m, L(@"Move to Trash", @"Przenieś do Kosza"), @"moveToTrash:", back, Cmd);
    Alias(m, @"moveToTrash:", F(8), 0);
    Add(m, L(@"Delete Permanently…", @"Usuń trwale…"), @"deleteForever:", back, Cmd | Opt);
    Alias(m, @"deleteForever:", F(8), Shift);

    m = top(L(@"Edit", @"Edycja"));
    Add(m, L(@"Undo", @"Cofnij"), @"undo:", @"z", Cmd);
    Add(m, L(@"Redo", @"Ponów"), @"redo:", @"z", Cmd | Shift);
    Line(m);
    Add(m, L(@"Cut", @"Wytnij"), @"cut:", @"x", Cmd);
    Add(m, L(@"Copy", @"Kopiuj"), @"copy:", @"c", Cmd);
    Add(m, L(@"Paste", @"Wklej"), @"paste:", @"v", Cmd);
    Add(m, L(@"Move Here", @"Przenieś tutaj"), @"pasteMove:", @"v", Cmd | Opt);
    Add(m, L(@"Copy Path", @"Kopiuj ścieżkę"), @"copyPath:", @"c", Cmd | Opt);
    Line(m);
    Add(m, L(@"Select All", @"Zaznacz wszystko"), @"selectAll:", @"a", Cmd);
    Add(m, L(@"Select by Pattern…", @"Zaznacz według wzorca…"), @"selectPattern:", @"a", Cmd | Opt);
    Add(m, L(@"Invert Selection", @"Odwróć zaznaczenie"), @"invertSelection:", @"i", Cmd | Shift);
    Line(m);
    Add(m, L(@"Filter", @"Filtruj"), @"focusFilter:", @"f", Cmd);

    m = top(L(@"Commands", @"Polecenia"));
    Add(m, L(@"Search Files…", @"Szukaj plików…"), @"search:", @"f", Cmd | Shift);
    Add(m, L(@"Rename Many Files…", @"Zmień wiele nazw…"), @"multiRename:", @"m", Cmd | Shift);
    Line(m);
    Add(m, L(@"Compare Panels", @"Porównaj panele"), @"comparePanels:", @"k", Cmd);
    Add(m, L(@"Synchronize Folders…", @"Synchronizuj foldery…"), @"syncFolders:", @"k", Cmd | Shift);
    Add(m, L(@"Check for Differences Every 60 s", @"Sprawdzaj różnice co 60 s"), @"toggleAutoSync:", @"", 0);
    Add(m, L(@"Compare Text Files (Left ↔ Right)", @"Porównaj pliki tekstowe (lewy ↔ prawy)"), @"diffFiles:", @"", 0);
    Add(m, L(@"Find Duplicates (Left + Right)", @"Znajdź duplikaty (lewy + prawy)"), @"findDuplicates:", @"", 0);
    Line(m);
    Add(m, L(@"Calculate Folder Sizes", @"Oblicz rozmiary folderów"), @"folderSizes:", @"", 0);
    Add(m, L(@"Terminal Here", @"Terminal tutaj"), @"terminalHere:", @"", 0);
    Add(m, L(@"My Commands…", @"Moje polecenia…"), @"macros:", @"", 0);

    m = top(L(@"View", @"Widok"));
    Add(m, L(@"Preview Pane", @"Panel podglądu"), @"togglePreview:", @"p", Cmd | Opt);
    Add(m, L(@"Hidden Files", @"Ukryte pliki"), @"toggleHidden:", @".", Cmd | Shift);
    NSMenu *sort = Submenu(m, L(@"Sort by", @"Sortuj według"));
    const struct { NCSortKey key; NSString *name; } sorts[] = {
        { NCSortName, T(@"ColName") }, { NCSortExtension, T(@"ColExt") }, { NCSortSize, T(@"ColSize") },
        { NCSortModified, T(@"ColMod") }, { NCSortKind, L(@"Kind", @"Rodzaj") }, { NCSortAttributes, T(@"ColAttr") },
    };
    for (size_t i = 0; i < sizeof sorts / sizeof *sorts; i++) Add(sort, sorts[i].name, @"sortBy:", @(i + 1).stringValue, Cmd | Ctrl).tag = sorts[i].key;
    Line(m);
    NSMenu *themes = Submenu(m, L(@"Theme", @"Motyw"));
    for (NSString *name in NCTheme.names) Add(themes, name, @"useTheme:", @"", 0);
    NSMenu *languages = Submenu(m, L(@"Language", @"Język (Language)"));
    for (NSString *code in NCLanguage.codes) Add(languages, [NCLanguage nameOf:code], @"useLanguage:", @"", 0).representedObject = code;
    Line(m);
    Add(m, L(@"Refresh", @"Odśwież"), @"refresh:", @"r", Cmd);
    Add(m, L(@"Customize Toolbar…", @"Dostosuj pasek narzędzi…"), @"runToolbarCustomizationPalette:", @"", 0);
    Add(m, L(@"Full Screen", @"Pełny ekran"), @"toggleFullScreen:", @"f", Cmd | Ctrl);

    m = top(L(@"Go", @"Idź"));
    Add(m, L(@"Back", @"Wstecz"), @"goBack:", @"[", Cmd);
    Add(m, L(@"Forward", @"Dalej"), @"goForward:", @"]", Cmd);
    Add(m, L(@"Parent Folder", @"Folder nadrzędny"), @"goUp:", up, Cmd);
    Add(m, L(@"Home", @"Folder domowy"), @"goHome:", @"h", Cmd | Shift);
    Add(m, L(@"Go to Folder…", @"Idź do folderu…"), @"editPath:", @"l", Cmd);
    Alias(m, @"editPath:", @"g", Cmd | Shift);
    Line(m);
    Add(m, L(@"Other Panel", @"Drugi panel"), @"switchPanel:", @"0", Cmd);
    Add(m, L(@"Show This Folder in the Other Panel", @"Pokaż ten folder w drugim panelu"), @"sameFolder:", right, Cmd | Opt);
    Add(m, L(@"Swap Panels", @"Zamień panele"), @"swapPanels:", @"u", Cmd);
    Add(m, L(@"Next Tab", @"Następna karta"), @"nextTab:", right, Cmd | Shift);
    Add(m, L(@"Previous Tab", @"Poprzednia karta"), @"previousTab:", left, Cmd | Shift);

    m = top(L(@"Network", @"Sieć"));
    Add(m, L(@"FTP, FTPS and SFTP Sites…", @"Serwery FTP, FTPS i SFTP…"), @"siteManager:", @"", 0);
    Add(m, L(@"Connect to a Windows Share (SMB)…", @"Połącz z udziałem Windows (SMB)…"), @"connectSMB:", @"", 0);
    Add(m, L(@"Disconnect", @"Rozłącz"), @"disconnect:", @"", 0);

    m = top(L(@"Window", @"Okno"));
    Add(m, L(@"Minimize", @"Zminimalizuj"), @"performMiniaturize:", @"m", Cmd);
    Add(m, L(@"Zoom", @"Powiększ"), @"performZoom:", @"", 0);
    NSApp.windowsMenu = m;

    m = top(L(@"Help", @"Pomoc"));
    Add(m, L(@"Keyboard Shortcuts", @"Skróty klawiszowe"), @"shortcuts:", F(1), 0);
    Add(m, @"MarGibFiles — GitHub", @"openGitHub:", @"", 0);
    Add(m, @"Blog: margib.blogspot.com", @"openBlog:", @"", 0);
    NSApp.helpMenu = m;
    NSApp.mainMenu = bar;
}

- (NSMenu *)menuForPanel:(NCPanel *)panel {
    NSMenu *m = [NSMenu new];
    if (panel.targets.count) {
        BOOL right = panel == self.left;
        Add(m, L(@"Open", @"Otwórz"), @"openSelected:", @"", 0);
        if (panel.cursor->isPackage) Add(m, L(@"Show Package Contents", @"Pokaż zawartość pakietu"), @"openPackage:", @"", 0);
        Add(m, L(@"Quick Look", @"Szybki przegląd"), @"quickLook:", @"", 0);
        Add(m, L(@"Edit Text", @"Edytuj tekst"), @"edit:", @"", 0);
        Line(m);
        Add(m, right ? L(@"Copy to Right Panel →", @"Kopiuj do prawego panelu →") : L(@"← Copy to Left Panel", @"← Kopiuj do lewego panelu"), @"copyToOther:", @"", 0);
        Add(m, right ? L(@"Move to Right Panel →", @"Przenieś do prawego panelu →") : L(@"← Move to Left Panel", @"← Przenieś do lewego panelu"), @"moveToOther:", @"", 0);
        Line(m);
        Add(m, L(@"Rename…", @"Zmień nazwę…"), @"rename:", @"", 0);
        Add(m, L(@"Duplicate", @"Duplikuj"), @"duplicate:", @"", 0);
        AddTags(m);
        Add(m, L(@"Pack to ZIP…", @"Spakuj do ZIP…"), @"pack:", @"", 0);
        Add(m, L(@"Checksums…", @"Sumy kontrolne…"), @"checksums:", @"", 0);
        Add(m, L(@"Copy Path", @"Kopiuj ścieżkę"), @"copyPath:", @"", 0);
        Add(m, L(@"Show in Finder", @"Pokaż w Finderze"), @"revealInFinder:", @"", 0);
        Line(m);
        Add(m, L(@"Move to Trash", @"Przenieś do Kosza"), @"moveToTrash:", @"", 0);
        return m;
    }
    Add(m, L(@"New File…", @"Nowy plik…"), @"newFile:", @"", 0);
    Add(m, L(@"New Folder…", @"Nowy folder…"), @"newFolder:", @"", 0);
    Add(m, L(@"Paste", @"Wklej"), @"paste:", @"", 0);
    Line(m);
    Add(m, L(@"Terminal Here", @"Terminal tutaj"), @"terminalHere:", @"", 0);
    Add(m, L(@"Refresh", @"Odśwież"), @"refresh:", @"", 0);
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
    Add(m, here ? L(@"Remove This Folder from Bookmarks", @"Usuń ten folder z zakładek") : L(@"Bookmark This Folder", @"Dodaj ten folder do zakładek"), @"toggleBookmark:", @"", 0).target = self;
    return m;
}

#pragma mark Validation

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    static NSSet<NSString *> *always, *noText, *needsTarget, *localOnly;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSSet *(^set)(NSString *) = ^(NSString *names) { return [NSSet setWithArray:[names componentsSeparatedByString:@" "]]; };
        always = set(@"about: settings: useTheme: useLanguage: shortcuts: openGitHub: openBlog: toggleDark:");
        // Their keys mean something else while text is being typed.
        noText = set(@"moveToTrash: deleteForever: duplicate: copyPath: goUp: nextTab: previousTab: sameFolder: pasteMove: selectPattern: invertSelection:");
        needsTarget = set(@"rename: copyToOther: moveToOther: duplicate: setTag: pack: unpack: browseArchive: splitFile: joinFiles: encrypt: decrypt: "
                          "checksums: verifyManifest: metadata: moveToTrash: deleteForever: copyPath: revealInFinder: copy: cut: edit: view: openPackage: openSelected:");
        localOnly = set(@"newFile: newFolder: rename: duplicate: setTag: pack: unpack: browseArchive: splitFile: joinFiles: encrypt: decrypt: checksums: "
                        "createManifest: verifyManifest: metadata: moveToTrash: deleteForever: revealInFinder: copy: cut: edit: view: openPackage: terminalHere: "
                        "syncFolders: diffFiles: search: multiRename: folderSizes: macros: moveToOther: quickLook:");
    });
    NSString *action = NSStringFromSelector(item.action);
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if ([action isEqualToString:@"toggleHidden:"]) item.state = [d boolForKey:@"showHidden"];
    else if ([action isEqualToString:@"togglePreview:"]) item.state = !self.preview.hidden;
    else if ([action isEqualToString:@"toggleAutoSync:"]) item.state = self.autoSync != nil;
    else if ([action isEqualToString:@"useTheme:"]) item.state = [item.title isEqualToString:NCTheme.current.name];
    else if ([action isEqualToString:@"useLanguage:"]) item.state = [item.representedObject isEqual:NCLanguage.current];
    else if ([action isEqualToString:@"sortBy:"]) item.state = item.tag == self.active.sortKey;
    if ([always containsObject:action]) return YES;

    // File commands belong to the main window: an editor or a dialog in front must not trigger them.
    if (NSApp.keyWindow && NSApp.keyWindow != self.window && ![NSApp.keyWindow isKindOfClass:QLPreviewPanel.class]) return NO;
    if (self.window.attachedSheet) return NO;
    if ([noText containsObject:action] && [self.window.firstResponder isKindOfClass:NSText.class]) return NO;
    if ([needsTarget containsObject:action] && !self.active.targets.count) return NO;
    if ([localOnly containsObject:action] && self.active.place.site) return NO;
    if ([action isEqualToString:@"disconnect:"]) return self.active.place.site != nil;
    if ([action isEqualToString:@"closeTab:"]) return self.active.tabCount > 1;
    if ([action isEqualToString:@"saveDocument:"]) return NO;
    return YES;
}
@end
