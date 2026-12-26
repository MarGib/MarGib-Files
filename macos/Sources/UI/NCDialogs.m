// The larger dialogs: search, multi-rename, synchronization, sites, own commands, archives, duplicates, settings.
#import "NCArchive.h"
#import "NCLocalization.h"
#import "NCMain.h"
#import "NCProcess.h"
#import "NCTools.h"
#import "NCUI.h"

/// Calls a block whenever the text of a field changes.
@interface NCFieldWatcher : NSObject <NSTextFieldDelegate>
@property (copy) NCBlock changed;
@end
@implementation NCFieldWatcher
- (void)controlTextDidChange:(NSNotification *)n { self.changed(); }
- (void)toggled:(id)sender { self.changed(); }
@end

static NSString *Cancel(void) { return L(@"Cancel", @"Anuluj"); }
static NSString *Close(void) { return L(@"Close", @"Zamknij"); }

@implementation NCMain (Dialogs)

#pragma mark Search

- (void)search:(id)sender {
    if (![self requireLocal:self.active]) return;
    NSString *folder = self.active.path;
    NSTextField *name = NCField(@"", L(@"part of a name or *.jpg", @"część nazwy albo *.jpg"), 180);
    NSTextField *text = NCField(@"", L(@"text inside files (optional)", @"tekst w plikach (opcjonalnie)"), 180);
    NSTextField *status = NCLabel(folder, NSColor.secondaryLabelColor);
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[T(@"ColName"), L(@"Folder", @"Folder"), T(@"ColSize"), T(@"ColMod")] widths:@[@200, @300, @70, @145] checkable:NO];
    NSMutableArray<NCItem *> *found = [NSMutableArray array];
    enum { Limit = 5000 };
    __block NSUInteger ticket = 0;
    __block __weak NSWindow *sheet;

    NCBlock start = ^{
        NSUInteger mine = ++ticket;
        [found removeAllObjects];
        grid.rows = @[];
        NSString *n = name.stringValue, *t = text.stringValue;
        if (!n.length && !t.length) return;
        status.stringValue = L(@"Searching…", @"Szukam…");
        NSMutableArray *rows = [NSMutableArray array];
        NCBackground(^{
            [NCTools search:folder name:n text:t limit:Limit cancelled:^BOOL { return ticket != mine; } found:^(NSArray<NCItem *> *batch) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (ticket != mine) return;
                    for (NCItem *it in batch) {
                        [found addObject:it];
                        [rows addObject:@[it->name, it->directory, it.sizeText, it.modifiedText]];
                    }
                    grid.rows = rows;
                    status.stringValue = [NSString stringWithFormat:L(@"Found: %lu", @"Znaleziono: %lu"), rows.count];
                });
            }];
        }, ^{
            if (ticket != mine) return;
            status.stringValue = [NSString stringWithFormat:rows.count >= Limit ? L(@"First %lu results", @"Pierwsze wyniki: %lu") : L(@"Found: %lu", @"Znaleziono: %lu"), rows.count];
        });
    };
    NCBlock close = ^{ ticket++; NCEndSheet(sheet); };
    void (^go)(NSInteger) = ^(NSInteger row) {
        if (row < 0 || row >= (NSInteger)found.count) return;
        NCItem *it = found[row];
        close();
        [self.active goTo:[NCPlace path:it->directory] select:it->name];
        [self.active focusList];
    };
    grid.opened = go;
    NSStackView *fields = NCRow(@[name, text]);
    fields.distribution = NSStackViewDistributionFillEqually;
    sheet = NCSheet(self.window, L(@"Search files", @"Szukaj plików"), NCColumn(@[fields, status, grid]), NSMakeSize(780, 480), @[
        [NCButton title:L(@"Search", @"Szukaj") run:start],
        [NCButton title:L(@"Go to file", @"Przejdź do pliku") run:^{ go(grid.table.selectedRow); }],
        [NCButton title:L(@"Feed to panel", @"Pokaż w panelu") run:^{
            if (!found.count) return;
            NCPlace *place = [NCPlace path:folder];
            place.found = found;
            close();
            [self.active goTo:place select:nil];
            [self.active focusList];
        }],
        [NCButton title:Close() run:close]]);
    [sheet makeFirstResponder:name];
}

#pragma mark Multi-rename

/// New names for the items; `prefix` may contain [C] for a counter.
static NSArray<NSString *> *NewNames(NSArray<NCItem *> *items, NSString *find, NSString *replace, NSString *prefix, BOOL strip) {
    NSMutableArray *names = [NSMutableArray array];
    NSInteger counter = 1;
    int digits = items.count >= 1000 ? 4 : items.count >= 100 ? 3 : 2;
    for (NCItem *it in items) {
        NSString *ext = it->isFolder ? @"" : it->name.pathExtension;
        NSString *stem = ext.length ? it->name.stringByDeletingPathExtension : it->name;
        if (find.length) stem = [stem stringByReplacingOccurrencesOfString:find withString:replace options:NSCaseInsensitiveSearch range:NSMakeRange(0, stem.length)];
        stem = [[prefix stringByReplacingOccurrencesOfString:@"[C]" withString:[NSString stringWithFormat:@"%0*ld", digits, (long)counter++]] stringByAppendingString:stem];
        NSString *name = ext.length ? [stem stringByAppendingPathExtension:ext] : stem;
        [names addObject:strip ? [NCTools stripDiacritics:name] : name];
    }
    return names;
}

/// Two passes through temporary names, so that "1→2, 2→3" works and nothing is overwritten.
static NSError *RenameAll(NSArray<NCItem *> *items, NSArray<NSString *> *names, NSUInteger *renamed) {
    NSError *error;
    NSMutableArray<NSArray<NSString *> *> *moved = [NSMutableArray array];   // original, temporary, target
    for (NSUInteger i = 0; i < items.count && !error; i++) {
        if ([items[i]->name isEqualToString:names[i]]) continue;
        NSString *temp = [items[i]->directory stringByAppendingPathComponent:[@".nc-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        if ([NCFileOps rename:items[i].path to:temp error:&error]) [moved addObject:@[items[i].path, temp, [items[i]->directory stringByAppendingPathComponent:names[i]]]];
    }
    NSUInteger done = 0;
    for (; done < moved.count && !error; done++) if (![NCFileOps rename:moved[done][1] to:moved[done][2] error:&error]) break;
    *renamed = error ? 0 : done;
    if (error) {   // put everything back
        for (NSUInteger i = 0; i < done; i++) [NCFileOps rename:moved[i][2] to:moved[i][1] error:nil];
        for (NSArray *m in moved) [NCFileOps rename:m[1] to:m[0] error:nil];
    }
    return error;
}

- (void)multiRename:(id)sender {
    if (![self requireLocal:self.active]) return;
    NSArray<NCItem *> *items = self.active.targets;
    if (items.count < 2) items = [self.active.items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCItem *it, NSDictionary *b) { return !it->isFolder; }]];
    if (!items.count) return;
    NSTextField *find = NCField(@"", nil, 220), *replace = NCField(@"", nil, 220), *prefix = NCField(@"", L(@"for example: Trip_[C]_", @"na przykład: Wakacje_[C]_"), 220);
    NSButton *strip = NCCheckbox(L(@"Remove diacritics (ą → a)", @"Usuń polskie znaki (ą → a)"), NO);
    NSTextField *status = NCLabel(@"", NSColor.secondaryLabelColor);
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Now", @"Teraz"), L(@"After", @"Po zmianie")] widths:@[@300, @300] checkable:NO];
    __block NSArray<NSString *> *names;
    __block BOOL valid = NO;
    __block __weak NSWindow *sheet;
    NCFieldWatcher *watcher = [NCFieldWatcher new];
    watcher.changed = ^{
        names = NewNames(items, find.stringValue, replace.stringValue, prefix.stringValue, strip.state);
        NSMutableArray *rows = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        NSUInteger changed = 0;
        NSError *problem;
        for (NSUInteger i = 0; i < items.count; i++) {
            [rows addObject:@[items[i]->name, names[i]]];
            changed += ![items[i]->name isEqualToString:names[i]];
            problem = problem ?: [NCFileOps validateName:names[i]];
            NSString *key = [items[i]->directory stringByAppendingPathComponent:names[i]].lowercaseString;
            if ([seen containsObject:key]) problem = problem ?: NCError([NSString stringWithFormat:L(@"Two files would be named %@.", @"Dwa pliki miałyby nazwę %@."), names[i]]);
            [seen addObject:key];
        }
        grid.rows = rows;
        valid = !problem && changed;
        status.stringValue = problem ? problem.localizedDescription : [NSString stringWithFormat:L(@"%lu of %lu names change", @"Zmieni się nazw: %lu z %lu"), changed, items.count];
        status.textColor = problem ? NSColor.systemRedColor : NSColor.secondaryLabelColor;
    };
    grid.color = ^NSColor *(NSInteger row) { return [items[row]->name isEqualToString:names[row]] ? NSColor.secondaryLabelColor : nil; };
    for (NSTextField *f in @[find, replace, prefix]) f.delegate = watcher;
    strip.target = watcher;
    strip.action = @selector(toggled:);
    NSGridView *form = NCForm(@[@[NCLabel(L(@"Find:", @"Znajdź:"), nil), find], @[NCLabel(L(@"Replace with:", @"Zamień na:"), nil), replace],
                                @[NCLabel(L(@"Prefix:", @"Przedrostek:"), nil), prefix], @[NSGridCell.emptyContentView, strip]]);
    watcher.changed();
    sheet = NCSheet(self.window, L(@"Rename many files", @"Zmień wiele nazw"), NCColumn(@[form, grid, status]), NSMakeSize(680, 480), @[
        [NCButton title:L(@"Rename", @"Zmień nazwy") run:^{
            (void)watcher;   // keeps the delegate alive as long as the sheet
            if (!valid) { NSBeep(); return; }
            NSUInteger renamed;
            NSError *error = RenameAll(items, names, &renamed);
            NCEndSheet(sheet);
            [self reloadBoth];
            if (error) NCShowError(self.window, error); else [self toast:[NSString stringWithFormat:L(@"Renamed: %lu", @"Zmieniono nazw: %lu"), renamed]];
        }],
        [NCButton title:Cancel() run:^{ NCEndSheet(sheet); }]]);
    [sheet makeFirstResponder:find];
}

#pragma mark Synchronization

/// Compares the two folders (one level, as shown) and lets the user choose what to copy where.
- (void)syncQuietly:(BOOL)quietly {
    if (!self.left.place.isLocalFolder || !self.right.place.isLocalFolder) {
        if (!quietly) [self toast:L(@"Synchronization needs a local folder in both panels.", @"Synchronizacja wymaga lokalnego folderu w obu panelach.")];
        return;
    }
    NSString *left = self.left.path, *right = self.right.path;
    if ([NCFileOps isSameFile:left as:right]) { if (!quietly) [self toast:L(@"Both panels show the same folder.", @"Oba panele pokazują ten sam folder.")]; return; }
    BOOL hidden = [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"];
    NSError *error;
    NSArray<NCItem *> *l = [NCDirectory list:left showHidden:hidden error:&error], *r = error ? nil : [NCDirectory list:right showHidden:hidden error:&error];
    if (error) { if (!quietly) NCShowError(self.window, error); return; }
    NSUInteger a, b, c;
    [NCDirectory compare:l with:r uniqueLeft:&a uniqueRight:&b different:&c];
    if (!(a + b + c)) { if (!quietly) [self toast:L(@"Both folders hold the same files.", @"W obu folderach są te same pliki.")]; return; }

    NSMutableArray<NCItem *> *items = [NSMutableArray array];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSArray<NCItem *> *side in @[l, r])
        for (NCItem *it in side) {
            if (it->compare != NCCompareUnique && it->compare != NCCompareNewer) continue;
            [items addObject:it];
            [rows addObject:@[it->name, side == l ? L(@"→ to right", @"→ do prawego") : L(@"← to left", @"← do lewego"),
                              it->compare == NCCompareUnique ? L(@"missing on the other side", @"brak po drugiej stronie") : L(@"newer, replaces the older", @"nowszy, zastąpi starszy"),
                              it.sizeText, it.modifiedText]];
        }
    // Same time but different size: nobody can tell which one is right, so it is only reported.
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[T(@"ColName"), L(@"Direction", @"Kierunek"), L(@"Reason", @"Powód"), T(@"ColSize"), T(@"ColMod")]
                                            widths:@[@220, @90, @190, @70, @145] checkable:YES];
    [grid.checked addIndexesInRange:NSMakeRange(0, items.count)];
    grid.rows = rows;
    __block __weak NSWindow *sheet;
    sheet = NCSheet(self.window, L(@"Synchronize folders", @"Synchronizuj foldery"),
        NCColumn(@[NCLabel([NSString stringWithFormat:@"%@  ↔  %@", left, right], NSColor.secondaryLabelColor), grid]), NSMakeSize(760, 440), @[
        [NCButton title:L(@"Copy selected", @"Kopiuj zaznaczone") run:^{
            NSMutableArray *toRight = [NSMutableArray array], *toLeft = [NSMutableArray array];
            [grid.checked enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { [[l containsObject:items[i]] ? toRight : toLeft addObject:items[i].path]; }];
            NCEndSheet(sheet);
            NSInteger buffer = [NSUserDefaults.standardUserDefaults integerForKey:@"bufferKB"];
            if (toRight.count) [self.queue add:[NCTransfer transfer:toRight to:right move:NO conflict:NCConflictReplace bufferKB:buffer completion:^(NCJob *j) { [self reloadBoth]; }]];
            if (toLeft.count) [self.queue add:[NCTransfer transfer:toLeft to:left move:NO conflict:NCConflictReplace bufferKB:buffer completion:^(NCJob *j) { [self reloadBoth]; }]];
        }],
        [NCButton title:Cancel() run:^{ NCEndSheet(sheet); }]]);
}

- (void)syncFolders:(id)sender { [self syncQuietly:NO]; }

- (void)toggleAutoSync:(id)sender {
    if (self.autoSync) {
        [self.autoSync invalidate];
        self.autoSync = nil;
        [self toast:L(@"Automatic checking is off.", @"Wyłączono automatyczne sprawdzanie.")];
        return;
    }
    __weak NCMain *me = self;
    self.autoSync = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *t) {
        if (!me.window.attachedSheet && !me.queue.busy) [me syncQuietly:YES];
    }];
    self.autoSync.tolerance = 5;
    [self toast:L(@"Every 60 s the panels are compared; copying always waits for your decision.", @"Co 60 s panele są porównywane; kopiowanie zawsze czeka na Twoją decyzję.")];
}

- (void)findDuplicates:(id)sender {
    if (![self requireLocal:self.left] || ![self requireLocal:self.right]) return;
    NSArray *all = [self.left.items arrayByAddingObjectsFromArray:[NCFileOps isSameFile:self.left.path as:self.right.path] ? @[] : self.right.items];
    __block NSArray<NSArray<NCItem *> *> *groups;
    [self toast:L(@"Comparing contents…", @"Porównuję zawartość…")];
    NCBackground(^{ groups = [NCTools duplicatesIn:all]; }, ^{
        if (!groups.count) { [self toast:L(@"No duplicates.", @"Brak duplikatów.")]; return; }
        NSMutableArray<NCItem *> *items = [NSMutableArray array];
        NSMutableArray *rows = [NSMutableArray array];
        NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Group", @"Grupa"), T(@"ColName"), L(@"Folder", @"Folder"), T(@"ColSize")] widths:@[@50, @220, @300, @70] checkable:YES];
        [groups enumerateObjectsUsingBlock:^(NSArray<NCItem *> *group, NSUInteger g, BOOL *stop) {
            for (NCItem *it in group) {
                if (it != group[0]) [grid.checked addIndex:items.count];   // the first copy stays
                [items addObject:it];
                [rows addObject:@[@(g + 1).stringValue, it->name, it->directory, it.sizeText]];
            }
        }];
        grid.rows = rows;
        __block __weak NSWindow *sheet;
        sheet = NCSheet(self.window, L(@"Files with identical content", @"Pliki o identycznej zawartości"), grid, NSMakeSize(740, 420), @[
            [NCButton title:L(@"Move checked to Trash", @"Zaznaczone do Kosza") run:^{
                NSArray *chosen = [[items objectsAtIndexes:grid.checked] valueForKey:@"path"];
                for (NSArray *group in groups) {   // never all copies of a file
                    BOOL keeps = NO;
                    for (NCItem *it in group) keeps |= ![chosen containsObject:it.path];
                    if (!keeps) { NCAlert(sheet, L(@"Leave one copy in every group.", @"Zostaw jedną kopię w każdej grupie."), nil); return; }
                }
                NCEndSheet(sheet);
                dispatch_async(dispatch_get_main_queue(), ^{ [self deletePaths:chosen permanently:NO]; });
            }],
            [NCButton title:Close() run:^{ NCEndSheet(sheet); }]]);
    });
}

#pragma mark Archive

- (void)browseArchive:(id)sender {
    NCItem *it = self.localTargets.firstObject;
    if (!it) return;
    NSString *path = it.path, *target = self.other.place.isLocalFolder ? self.other.path : it->directory;
    NSError *error;
    NSArray<NCArchiveEntry *> *entries = [NCArchive entriesOf:path error:&error];
    if (!entries) { NCShowError(self.window, error); return; }
    NSMutableArray *rows = [NSMutableArray array];
    for (NCArchiveEntry *e in entries) [rows addObject:@[e.name, e.isFolder ? @"" : NCFormatBytes(e.size), e.isFolder ? @"" : NCFormatBytes(e.packedSize)]];
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[T(@"ColName"), T(@"ColSize"), L(@"Packed", @"Po spakowaniu")] widths:@[@440, @90, @90] checkable:NO];
    grid.rows = rows;
    __block __weak NSWindow *sheet;
    void (^extract)(NSString *, NSString *) = ^(NSString *entry, NSString *folder) {
        NCEndSheet(sheet);
        [self run:L(@"Unpacking…", @"Rozpakowuję…") work:^NSString *(NSError **e) {
            return [NCArchive unpack:path entry:entry to:folder error:e] ? [NSString stringWithFormat:L(@"Unpacked to: %@", @"Rozpakowano do: %@"), folder] : nil;
        }];
    };
    sheet = NCSheet(self.window, it->name, NCColumn(@[NCLabel([NSString stringWithFormat:L(@"%lu entries. Target: %@", @"Pozycje: %lu. Cel: %@"), entries.count, target], NSColor.secondaryLabelColor), grid]),
        NSMakeSize(700, 440), @[
        [NCButton title:L(@"Unpack selected", @"Rozpakuj zaznaczone") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row >= 0) extract(entries[row].name, target); else NSBeep();
        }],
        [NCButton title:L(@"Unpack all", @"Rozpakuj wszystko") run:^{ extract(nil, [NCFileOps freePathFor:[target stringByAppendingPathComponent:it->name.stringByDeletingPathExtension]]); }],
        [NCButton title:Close() run:^{ NCEndSheet(sheet); }]]);
}

#pragma mark Network sites

- (void)siteManager:(id)sender {
    NSMutableArray<NCSite *> *sites = [NCSite.saved mutableCopy];
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name", @"Nazwa"), L(@"Protocol", @"Protokół"), L(@"Server", @"Serwer"), L(@"User", @"Użytkownik")] widths:@[@140, @70, @180, @110] checkable:NO];
    NCBlock show = ^{
        NSMutableArray *rows = [NSMutableArray array];
        for (NCSite *s in sites) [rows addObject:@[s.name ?: @"", s.protocol ?: @"", s.host ?: @"", s.user ?: @""]];
        grid.rows = rows;
    };
    show();
    NSTextField *name = NCField(@"", L(@"any name", @"dowolna nazwa"), 220), *host = NCField(@"", @"ftp.example.com", 220), *port = NCField(@"21", nil, 60),
                *user = NCField(@"", @"anonymous", 220), *path = NCField(@"/", nil, 220);
    NSSecureTextField *password = [NSSecureTextField new];
    password.placeholderString = L(@"never saved", @"nigdy nie zapisywane");
    NSPopUpButton *protocol = [NSPopUpButton new];
    [protocol addItemsWithTitles:@[@"FTP", @"FTPS", @"SFTP"]];
    NCFieldWatcher *watcher = [NCFieldWatcher new];
    watcher.changed = ^{ port.stringValue = [protocol.titleOfSelectedItem isEqualToString:@"SFTP"] ? @"22" : @"21"; };
    protocol.target = watcher;
    protocol.action = @selector(toggled:);
    NCSite *(^entered)(void) = ^NCSite * {
        NSString *h = [host.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!h.length) { NSBeep(); return nil; }
        NCSite *s = [NCSite new];
        s.name = name.stringValue.length ? name.stringValue : h;
        s.protocol = protocol.titleOfSelectedItem;
        s.host = h;
        s.port = port.integerValue ?: (s.isSFTP ? 22 : 21);
        s.user = user.stringValue;
        s.path = path.stringValue.length ? path.stringValue : @"/";
        s.password = password.stringValue;
        return s;
    };
    grid.opened = ^(NSInteger row) {
        NCSite *s = sites[row];
        name.stringValue = s.name ?: @"";
        [protocol selectItemWithTitle:s.protocol];
        host.stringValue = s.host ?: @"";
        port.integerValue = s.port;
        user.stringValue = s.user ?: @"";
        path.stringValue = s.path ?: @"/";
        [password.window makeFirstResponder:password];
    };
    NSGridView *form = NCForm(@[@[NCLabel(L(@"Name:", @"Nazwa:"), nil), name], @[NCLabel(L(@"Protocol:", @"Protokół:"), nil), protocol],
        @[NCLabel(L(@"Server:", @"Serwer:"), nil), host], @[NCLabel(L(@"Port:", @"Port:"), nil), port], @[NCLabel(L(@"User:", @"Użytkownik:"), nil), user],
        @[NCLabel(L(@"Password:", @"Hasło:"), nil), password], @[NCLabel(L(@"Folder:", @"Folder:"), nil), path]]);
    NSTextField *note = NCLabel(L(@"Double-click a saved site to fill the form. SFTP opens in Terminal. Plain FTP sends passwords unencrypted.",
                                  @"Dwuklik na zapisanym serwerze wypełnia formularz. SFTP otwiera się w Terminalu. Zwykły FTP wysyła hasła bez szyfrowania."), NSColor.secondaryLabelColor);
    note.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    __block __weak NSWindow *sheet;
    sheet = NCSheet(self.window, L(@"FTP, FTPS and SFTP sites", @"Serwery FTP, FTPS i SFTP"), NCColumn(@[grid, form, note]), NSMakeSize(620, 520), @[
        [NCButton title:L(@"Connect", @"Połącz") run:^{
            (void)watcher;
            NCSite *s = entered();
            if (!s) return;
            NCEndSheet(sheet);
            if (s.isSFTP) { [NCRemote openSFTP:s]; return; }
            NCPlace *place = [NCPlace path:s.path];
            place.site = s;
            [self.active goTo:place select:nil];
            [self.active focusList];
        }],
        [NCButton title:L(@"Save", @"Zapisz") run:^{
            NCSite *s = entered();
            if (!s) return;
            [sites filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCSite *old, NSDictionary *b) { return ![old.name isEqualToString:s.name]; }]];
            [sites addObject:s];
            NCSite.saved = sites;
            show();
        }],
        [NCButton title:L(@"Remove", @"Usuń") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row < 0) { NSBeep(); return; }
            [sites removeObjectAtIndex:row];
            NCSite.saved = sites;
            show();
        }],
        [NCButton title:Close() run:^{ NCEndSheet(sheet); }]]);
}

#pragma mark Own commands

- (void)macros:(id)sender {
    if (![self requireLocal:self.active]) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray<NSArray<NSString *> *> *macros = [[d arrayForKey:@"macros"] mutableCopy] ?: [@[
        @[L(@"Disk usage by folder", @"Zajętość folderów"), @"du -sh {dir}/* | sort -h"],
        @[L(@"Git status", @"Stan repozytorium Git"), @"git status"]] mutableCopy];
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name", @"Nazwa"), L(@"Command", @"Polecenie")] widths:@[@170, @380] checkable:NO];
    grid.rows = macros;
    NSTextField *name = NCField(@"", L(@"Name", @"Nazwa"), 150), *command = NCField(@"", L(@"Command; {dir} is the current folder", @"Polecenie; {dir} to bieżący folder"), 320);
    __block __weak NSWindow *sheet;
    void (^start)(NSInteger) = ^(NSInteger row) {
        if (row < 0) { NSBeep(); return; }
        NCEndSheet(sheet);
        [NCProcess runInTerminal:macros[row][1] folder:self.active.path];
    };
    grid.opened = start;
    NCButton *add = [NCButton title:L(@"Add", @"Dodaj") run:^{
        if (!name.stringValue.length || !command.stringValue.length) { NSBeep(); return; }
        [macros addObject:@[name.stringValue, command.stringValue]];
        grid.rows = macros;
        [d setObject:macros forKey:@"macros"];
        name.stringValue = command.stringValue = @"";
    }];
    sheet = NCSheet(self.window, L(@"My commands", @"Moje polecenia"), NCColumn(@[grid, NCRow(@[name, command, add])]), NSMakeSize(640, 380), @[
        [NCButton title:L(@"Run in Terminal", @"Uruchom w Terminalu") run:^{ start(grid.table.selectedRow); }],
        [NCButton title:L(@"Remove", @"Usuń") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row < 0) { NSBeep(); return; }
            [macros removeObjectAtIndex:row];
            grid.rows = macros;
            [d setObject:macros forKey:@"macros"];
        }],
        [NCButton title:Close() run:^{ NCEndSheet(sheet); }]]);
}

#pragma mark Settings

- (void)settings:(id)sender {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSPopUpButton *(^popup)(NSArray<NSString *> *, NSInteger) = ^(NSArray<NSString *> *titles, NSInteger selected) {
        NSPopUpButton *p = [NSPopUpButton new];
        [p addItemsWithTitles:titles];
        [p selectItemAtIndex:selected == NSNotFound ? 0 : selected];
        return p;
    };
    NSArray<NSNumber *> *buffers = @[@64, @256, @1024, @4096], *delays = @[@200, @400, @800, @1500], *sorts = @[@(NCSortModified), @(NCSortName), @(NCSortExtension), @(NCSortSize), @(NCSortKind)];
    NSArray *codes = NCLanguage.codes;
    NSMutableArray *languageNames = [NSMutableArray array];
    for (NSString *c in codes) [languageNames addObject:[NCLanguage nameOf:c]];
    NSPopUpButton *theme = popup(NCTheme.names, [NCTheme.names indexOfObject:NCTheme.current.name]);
    NSPopUpButton *language = popup(languageNames, [codes indexOfObject:NCLanguage.current]);
    NSPopUpButton *sort = popup(@[L(@"Date, newest first", @"Data, najnowsze najpierw"), T(@"ColName"), T(@"ColExt"), T(@"ColSize"), L(@"Kind", @"Rodzaj")], [sorts indexOfObject:@([d integerForKey:@"sortKey"])]);
    NSPopUpButton *buffer = popup(@[@"64 KB", @"256 KB", @"1 MB", @"4 MB"], [buffers indexOfObject:@([d integerForKey:@"bufferKB"])]);
    NSPopUpButton *delay = popup(@[@"0.2 s", @"0.4 s", @"0.8 s", @"1.5 s"], [delays indexOfObject:@([d integerForKey:@"NSInitialToolTipDelay"])]);
    NSStepper *stepper = [NSStepper new];
    stepper.minValue = 10;
    stepper.maxValue = 20;
    stepper.doubleValue = [d doubleForKey:@"fontSize"];
    NSTextField *size = NCLabel(stepper.stringValue, nil);
    [size takeIntValueFrom:stepper];
    stepper.target = size;
    stepper.action = @selector(takeIntValueFrom:);
    NSButton *hidden = NCCheckbox(L(@"Show hidden files", @"Pokazuj ukryte pliki"), [d boolForKey:@"showHidden"]);
    NSButton *confirm = NCCheckbox(L(@"Ask before moving to Trash", @"Pytaj przed przeniesieniem do Kosza"), [d boolForKey:@"confirmDelete"]);
    NSButton *sizes = NCCheckbox(L(@"Calculate folder sizes automatically", @"Automatycznie obliczaj rozmiary folderów"), [d boolForKey:@"autoSizes"]);
    NSView *empty = NSGridCell.emptyContentView;
    NSGridView *form = NCForm(@[@[NCLabel(L(@"Theme:", @"Motyw:"), nil), theme], @[NCLabel(L(@"Language:", @"Język:"), nil), language],
        @[NCLabel(L(@"Text size:", @"Wielkość tekstu:"), nil), NCRow(@[size, stepper])], @[NCLabel(L(@"Sort new folders by:", @"Sortuj foldery według:"), nil), sort],
        @[NCLabel(L(@"Copy buffer:", @"Bufor kopiowania:"), nil), buffer], @[NCLabel(L(@"Tooltip delay:", @"Opóźnienie podpowiedzi:"), nil), delay],
        @[empty, hidden], @[empty, confirm], @[empty, sizes]]);
    __block __weak NSWindow *sheet;
    sheet = NCSheet(self.window, L(@"Settings", @"Ustawienia"), form, NSMakeSize(480, 380), @[
        [NCButton title:L(@"Save", @"Zapisz") run:^{
            [d setDouble:stepper.doubleValue forKey:@"fontSize"];
            [d setObject:sorts[sort.indexOfSelectedItem] forKey:@"sortKey"];
            [d setObject:buffers[buffer.indexOfSelectedItem] forKey:@"bufferKB"];
            [d setObject:delays[delay.indexOfSelectedItem] forKey:@"NSInitialToolTipDelay"];
            [d setBool:hidden.state forKey:@"showHidden"];
            [d setBool:confirm.state forKey:@"confirmDelete"];
            [d setBool:sizes.state forKey:@"autoSizes"];
            [NCTheme use:theme.titleOfSelectedItem];
            NCLanguage.current = codes[language.indexOfSelectedItem];
            NCEndSheet(sheet);
            [self rebuild];
        }],
        [NCButton title:Cancel() run:^{ NCEndSheet(sheet); }]]);
}
@end
