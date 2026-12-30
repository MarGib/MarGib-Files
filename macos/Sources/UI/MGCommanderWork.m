#import "MGCommanderWork.h"
#import "MGCommander.h"
#import "MGHelp.h"
#import "MGLocalization.h"
#import "MGRemote.h"

static NSString *const Keys = @"commanderKeys";
BOOL MGCommanderKeys(void) { return [NSUserDefaults.standardUserDefaults boolForKey:Keys]; }
NSString *MGLookKey(void) { return MGCommanderKeys() ? @"⌘Y" : L(@"Space|key"); }
void MGUseCommanderKeys(BOOL on) {
    if (on == MGCommanderKeys()) return;
    [NSUserDefaults.standardUserDefaults setBool:on forKey:Keys];
    [(MGMain *)NSApp.delegate rebuild];
    [MGHelp refresh];
}

@interface MGComing : NSObject
@property (weak) MGMain *app;
- (void)openWith:(NSString *)path;
@end

@implementation MGComing {
    NSWindow *_sheet;
    NSTextField *_about, *_folders, *_foldersMore, *_serversMore, *_result, *_which;
    NSStackView *_folderRow, *_serverRow, *_done;
    NSButton *_servers;
    NSSegmentedControl *_keys;
    MGButton *_bring;
    NSString *_path;
    int _page;
    NSUInteger _turn;
    MGCommanderFile *_file;
    NSMutableIndexSet *_taken;       // servers that come over
    NSArray<MGSite *> *_before;      // for Undo
    MGBlock _listed;                 // the open list shows what was read again
    MGComing *_self;
}

- (MGSite *)siteOf:(MGBrought *)b {
    MGSite *s = [MGSite new];
    s.name = b.name;
    s.protocol = b.protocol.uppercaseString;
    s.host = b.host;
    s.port = b.port;
    s.user = b.user;
    s.path = b.path;
    return s;
}

static BOOL Same(MGSite *a, MGSite *b) {
    BOOL (^same)(NSString *, NSString *) = ^(NSString *x, NSString *y) { return [x ?: @"" isEqualToString:y ?: @""]; };
    NSString *(^folder)(MGSite *) = ^(MGSite *s) { return s.path.length ? s.path : @"/"; };
    return a.port == b.port && same(a.protocol, b.protocol) && [a.host caseInsensitiveCompare:b.host ?: @""] == NSOrderedSame && same(a.user, b.user) && same(folder(a), folder(b));
}
- (BOOL)isHere:(MGBrought *)b {
    MGSite *site = [self siteOf:b];
    for (MGSite *s in _before ?: MGSite.saved) if (Same(s, site)) return YES;
    return NO;
}

- (void)openWith:(NSString *)path {
    __weak MGComing *me = self;
    _self = self;
    _page = [MGCommander pageOf:MGLanguage.current];
    _taken = [NSMutableIndexSet indexSet];
    _about = MGNote(L(@"Choose the file wincmd.ini from the computer with Windows. The program only reads it."));
    [_about setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    MGButton *choose = [MGButton title:L(@"Choose File…") run:^{ [me choose]; }];

    _folders = MGLabel(@"", nil);
    _foldersMore = MGNote(@"");
    _servers = MGCheckbox(@"", YES);
    _servers.target = self;
    _servers.action = @selector(count:);
    _serversMore = MGNote(L(@"Address, account and folder. You will enter passwords once, at the first connection."));
    NSStackView *(^row)(NSView *, NSView *, MGBlock) = ^(NSView *title, NSView *more, MGBlock show) {
        NSStackView *both = MGColumn(@[title, more]);
        both.spacing = 2;
        [both.widthAnchor constraintEqualToConstant:460].active = YES;
        return MGRow(@[both, MGSpacer(), [MGButton title:L(@"Show List") run:show]]);
    };
    _folderRow = row(_folders, _foldersMore, ^{ [me showFolders]; });
    _serverRow = row(_servers, _serversMore, ^{ [me showServers]; });
    _result = MGLabel(@"", [MGTheme.current ink:MGTheme.current.good]);
    _done = MGRow(@[_result, [MGButton title:L(@"Undo") run:^{ [me takeBack]; }], MGSpacer()]);

    _keys = [NSSegmentedControl segmentedControlWithLabels:@[@"MarGib Files", L(@"As in Total Commander")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(keysChosen:)];
    _keys.selectedSegment = MGCommanderKeys();
    NSString *change = [NSString stringWithFormat:L(@"Only these change: %@ favourite folders, %@ folder sizes, %@ selects a file."), @"⌃D", @"⌃L", L(@"Space|key")];
    NSString *both = [NSString stringWithFormat:L(@"%@ work in both."), @"⌥F5, ⌥F7, ⌥F9, ⇧F6, ⌃M, ⌥↓"];
    _which = MGNote([NSString stringWithFormat:@"%@\n%@", change, both]);
    NSStackView *all = MGColumn(@[MGRow(@[_about, MGSpacer(), choose]), _folderRow, _serverRow, _done, MGNamed(L(@"Keys"), _keys), _which,
        [MGButton title:L(@"What is elsewhere? A short guide") run:^{ [MGHelp open:@"commander"]; }]]);
    all.detachesHiddenViews = YES;
    _folderRow.hidden = _serverRow.hidden = _done.hidden = YES;
    _bring = [MGButton title:L(@"Bring Over") run:^{ [me bring]; }];
    _bring.enabled = NO;
    NSString *title = L(@"Moving from Total Commander…");
    if ([title hasSuffix:@"…"]) title = [title substringToIndex:title.length - 1];
    _sheet = MGSheet(self.app.window, @"arrow.right.square", title, all, NSMakeSize(640, 0), @[_bring, [MGButton title:L(@"Close") run:^{ [me close]; }]]);
    [_sheet.contentView layoutSubtreeIfNeeded];
    [self fit];
    if (path) [self read:path];
}
- (void)close { _turn++; MGEndSheet(_sheet); _self = nil; }
- (void)keysChosen:(id)sender { MGUseCommanderKeys(_keys.selectedSegment == 1); }

/// The window becomes as high as what it has to say.
- (void)fit { [_sheet setContentSize:NSMakeSize(_sheet.contentView.frame.size.width, _sheet.contentView.fittingSize.height)]; }

- (void)choose {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.message = @"wincmd.ini, wcx_ftp.ini";
    [panel beginSheetModalForWindow:_sheet completionHandler:^(NSModalResponse answer) { if (answer == NSModalResponseOK) [self read:panel.URL.path]; }];
}

- (void)read:(NSString *)path {
    NSUInteger turn = ++_turn;
    int page = _page;
    __block MGCommanderFile *file;
    __block NSError *error;
    MGBackground(^{ NSError *e; file = [MGCommanderFile read:path page:page error:&e]; error = e; }, ^{
        if (turn != self->_turn) return;
        if (!file) { MGShowError(self->_sheet, error); return; }
        self->_path = path;
        self->_file = file;
        self->_before = nil;
        self->_done.hidden = YES;
        [self->_taken removeAllIndexes];
        for (NSUInteger i = 0; i < file.servers.count; i++) if (![self isHere:file.servers[i]]) [self->_taken addIndex:i];
        [self tell];
        if (self->_listed) self->_listed();
    });
}

- (void)tell {
    NSUInteger folders = _file.folders.count, servers = _file.servers.count;
    NSString *about = [NSString stringWithFormat:L(@"Settings: %@. The program only reads them."), _path.lastPathComponent];
    if (_file.missing) about = [NSString stringWithFormat:L(@"These settings are in the file %@. Choose it as well."), _file.missing];
    else if (!folders && !servers && !_file.skipped.count) about = L(@"This file has no folders and no servers of Total Commander.");
    _about.stringValue = about;
    _folderRow.hidden = !folders && !_file.skipped.count;
    _serverRow.hidden = !servers;
    _folders.stringValue = [NSString stringWithFormat:@"%@ (%@)", L(@"Favourite folders"), MGFormatCount(folders)];
    // Their paths begin with a letter of a disk, and here there are none.
    _foldersMore.stringValue = [NSString stringWithFormat:L(@"Only on the computer with Windows, so left out here: %@"), MGFormatCount(folders)];
    [self count:nil];
    [self fit];
}

- (void)count:(id)sender {
    _servers.title = [NSString stringWithFormat:@"%@ (%@)", L(@"FTP servers"), MGFormatCount(_taken.count)];
    _servers.enabled = _taken.count > 0 && !_before;
    _bring.enabled = _servers.enabled && _servers.state;
}

- (void)bring {
    if (!_bring.enabled) return;
    NSMutableArray<MGSite *> *sites = [MGSite.saved mutableCopy] ?: [NSMutableArray array];
    NSMutableSet<NSString *> *names = [NSMutableSet set];
    for (MGSite *s in sites) [names addObject:(s.name ?: @"").lowercaseString];
    NSArray<MGSite *> *before = [sites copy];
    __block NSUInteger added = 0;
    [_taken enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) {
        MGSite *s = [self siteOf:self->_file.servers[i]];
        for (MGSite *old in sites) if (Same(old, s)) return;   // also one that is twice in the file
        NSString *name = s.name;
        for (int n = 2; [names containsObject:s.name.lowercaseString]; n++) s.name = [NSString stringWithFormat:@"%@ (%d)", name, n];
        [names addObject:s.name.lowercaseString];
        [sites addObject:s];
        added++;
    }];
    MGSite.saved = sites;
    _before = before;
    _result.stringValue = [NSString stringWithFormat:L(@"Added bookmarks: %@, servers: %@"), MGFormatCount(0), MGFormatCount(added)];
    _done.hidden = NO;
    [self count:nil];
    [self fit];
    [self.app placesChanged];
    NSAccessibilityPostNotificationWithUserInfo(self.app.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: _result.stringValue });
}

- (void)takeBack {
    if (!_before) return;
    MGSite.saved = _before;
    _before = nil;
    _done.hidden = YES;
    [self count:nil];
    [self fit];
    [self.app placesChanged];
}

#pragma mark Lists

/// With the choice of an alphabet: old files do not say which one they use.
- (void)show:(MGGrid *)grid title:(NSString *)title fill:(MGBlock)fill {
    static const int pages[] = { 1250, 1251, 1252, 1253, 1254, 1257, 932, 936, 949, 950 };
    NSPopUpButton *letters = [NSPopUpButton new];
    for (size_t i = 0; i < sizeof pages / sizeof *pages; i++) {
        [letters addItemWithTitle:[NSString localizedNameOfStringEncoding:CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(pages[i]))]];
        letters.lastItem.tag = pages[i];
    }
    [letters selectItemWithTag:_page];
    letters.target = self;
    letters.action = @selector(lettersChosen:);
    NSString *question = L(@"Letters look wrong? The file is in:");
    letters.accessibilityLabel = question;
    fill();
    [grid fitRows];
    _listed = fill;
    __weak MGComing *me = self;
    __block __weak NSWindow *sheet;
    sheet = MGSheet(_sheet, @"list.bullet", title, MGColumn(@[grid, MGRow(@[MGLabel(question, MGTheme.quiet), letters, MGSpacer()])]), NSMakeSize(700, 0), @[[MGButton title:L(@"Close") run:^{
        MGEndSheet(sheet);
        MGComing *s = me;
        if (s) s->_listed = nil;
    }]]);
}
- (void)lettersChosen:(NSPopUpButton *)letters {
    _page = (int)letters.selectedTag;
    [self read:_path];
}

- (void)showFolders {
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Folder"), L(@"Result")] widths:@[@240, @250, @160] checkable:NO];
    __weak MGGrid *list = grid;
    [self show:grid title:L(@"Favourite folders") fill:^{
        NSMutableArray *rows = [NSMutableArray array];
        for (MGBrought *b in self->_file.folders) [rows addObject:@[b.name, b.path, L(@"only in Windows")]];
        for (NSString *name in self->_file.skipped) [rows addObject:@[name, @"", L(@"not a folder")]];
        list.rows = rows;
    }];
}

- (void)showServers {
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Address"), L(@"Result")] widths:@[@180, @280, @160] checkable:YES];
    __weak MGGrid *list = grid;
    __weak MGComing *me = self;
    [self show:grid title:L(@"FTP servers") fill:^{
        MGComing *s = me;
        if (!s) return;
        NSMutableArray *rows = [NSMutableArray array];
        NSMutableIndexSet *here = [NSMutableIndexSet indexSet];
        for (MGBrought *b in s->_file.servers) {
            if ([s isHere:b] || s->_before) [here addIndex:rows.count];
            NSString *user = b.user.length ? [b.user stringByAppendingString:@"@"] : @"", *folder = !b.path.length || [b.path hasPrefix:@"/"] ? b.path ?: @"" : [@"/" stringByAppendingString:b.path];
            BOOL usual = b.port == ([b.protocol isEqualToString:@"sftp"] ? 22 : 21);
            NSString *address = [NSString stringWithFormat:@"%@://%@%@%@%@", b.protocol, user, b.host, usual ? @"" : [NSString stringWithFormat:@":%d", b.port], folder];
            [rows addObject:@[b.name, address, [s isHere:b] ? L(@"already here") : [b.protocol isEqualToString:@"ftp"] ? L(@"without encryption") : @""]];
        }
        list.told = here;
        [list.checked removeAllIndexes];
        [list.checked addIndexes:s->_taken];
        list.rows = rows;
    }];
    grid.checkChanged = ^{
        MGComing *s = me;
        if (!s) return;
        [s->_taken removeAllIndexes];
        [s->_taken addIndexes:list.checked];
        [s count:nil];
    };
}
@end

@implementation MGMain (Commander)
- (void)fromCommander:(id)sender { [self bringFrom:nil]; }
- (void)bringFrom:(NSString *)path {
    MGComing *window = [MGComing new];
    window.app = self;
    [window openWith:path];
}
/// Of several files, too, only the one under the cursor.
- (void)renameOne:(id)sender {
    MGItem *it = self.active.cursor;
    if (it && !it->isParent) [self rename:@[it]];
}
@end
