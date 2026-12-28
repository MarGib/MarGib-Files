// The larger dialogs: search, multi-rename, synchronization, sites, own commands, archives, duplicates, settings.
#import "NCArchive.h"
#import "NCLocalization.h"
#import "NCMain.h"
#import "NCProcess.h"
#import "NCTools.h"
#import "NCUI.h"
#import "NCVisuals.h"

static NSString *Cancel(void) { return L(@"Cancel"); }
static NSString *Close(void) { return L(@"Close"); }

/// ⌘W and Escape close it.
@interface NCSettingsWindow : NSWindow
@property NCFieldWatcher *watcher;
@end
@implementation NCSettingsWindow
- (void)closeTab:(id)sender { [self performClose:sender]; }
- (void)cancelOperation:(id)sender { [self performClose:sender]; }
@end

@implementation NCMain (Dialogs)

#pragma mark Search

- (void)search:(id)sender {
    if (![self requireLocal:self.active]) return;
    NSString *folder = self.active.path;
    NSTextField *name = NCField(@"", L(@"part of a name or *.jpg"), 180);
    NSTextField *text = NCField(@"", L(@"text inside files (optional)"), 180);
    NSTextField *status = [NCPathLabel path:folder prefix:nil];
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name"), L(@"Folder"), L(@"Size"), L(@"Modified")] widths:@[@200, @300, @70, @145] checkable:NO];
    NSMutableArray<NCItem *> *found = [NSMutableArray array];
    grid.icon = ^(NSInteger row) { return NCIconFor(found[row]); };
    [grid hint:@"magnifyingglass" text:L(@"Search by a part of the name, by the text inside, or by both.")];
    enum { Limit = 5000 };
    __block NSUInteger ticket = 0;
    __block __weak NSWindow *sheet;

    NCBlock start = ^{
        NSUInteger mine = ++ticket;
        [found removeAllObjects];
        grid.rows = @[];
        NSString *n = name.stringValue, *t = text.stringValue;
        if (!n.length && !t.length) return;
        status.stringValue = L(@"Searching…");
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
                    status.stringValue = [NSString stringWithFormat:L(@"Found: %lu"), rows.count];
                });
            }];
        }, ^{
            if (ticket != mine) return;
            [grid hint:@"magnifyingglass" text:L(@"Nothing found")];
            status.stringValue = [NSString stringWithFormat:rows.count >= Limit ? L(@"First %lu results") : L(@"Found: %lu"), rows.count];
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
    sheet = NCSheet(self.window, @"magnifyingglass", L(@"Search files"), NCColumn(@[fields, status, grid]), NSMakeSize(780, 480), @[
        [NCButton title:L(@"Search") run:start],
        [NCButton title:L(@"Go to file") run:^{ go(grid.table.selectedRow); }],
        [NCButton title:L(@"Feed to panel") run:^{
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
static NSError *RenameAll(NSArray<NCItem *> *items, NSArray<NSString *> *names, NCAction *action) {
    NSError *error;
    NSMutableArray<NSArray<NSString *> *> *moved = [NSMutableArray array];   // original, temporary, target
    for (NSUInteger i = 0; i < items.count && !error; i++) {
        if ([items[i]->name isEqualToString:names[i]]) continue;
        NSString *temp = [items[i]->directory stringByAppendingPathComponent:[@".nc-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        if ([NCFileOps rename:items[i].path to:temp error:&error]) [moved addObject:@[items[i].path, temp, [items[i]->directory stringByAppendingPathComponent:names[i]]]];
    }
    NSUInteger done = 0;
    for (; done < moved.count && !error; done++) if (![NCFileOps rename:moved[done][1] to:moved[done][2] error:&error]) break;
    if (error) {   // put everything back
        for (NSUInteger i = 0; i < done; i++) [NCFileOps rename:moved[i][2] to:moved[i][1] error:nil];
        for (NSArray *m in moved) [NCFileOps rename:m[1] to:m[0] error:nil];
        return error;
    }
    // With the temporary names, so that undoing also works when files exchanged their names.
    for (NSArray *m in moved) [action moved:m[0] to:m[1]];
    for (NSArray *m in moved) [action moved:m[1] to:m[2]];
    return nil;
}

- (void)multiRename:(id)sender {
    if (![self requireLocal:self.active]) return;
    NSArray<NCItem *> *items = self.active.targets;
    if (items.count < 2) items = [self.active.items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCItem *it, NSDictionary *b) { return !it->isFolder; }]];
    if (!items.count) return;
    NSTextField *find = NCField(@"", nil, 220), *replace = NCField(@"", nil, 220), *prefix = NCField(@"", L(@"for example: Trip_[C]_"), 220);
    NSButton *strip = NCCheckbox(L(@"Remove diacritics (ą → a)"), NO);
    NSTextField *status = NCLabel(@"", NCTheme.quiet);
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Now"), L(@"After")] widths:@[@300, @300] checkable:NO];
    grid.icon = ^(NSInteger row) { return NCIconFor(items[row]); };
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
            if ([seen containsObject:key]) problem = problem ?: NCError([NSString stringWithFormat:L(@"Two files would be named %@."), names[i]]);
            [seen addObject:key];
        }
        grid.rows = rows;
        valid = !problem && changed;
        status.stringValue = problem ? problem.localizedDescription : [NSString stringWithFormat:L(@"%lu of %lu names change"), changed, items.count];
        status.textColor = problem ? NSColor.systemRedColor : NCTheme.quiet;
    };
    grid.color = ^NSColor *(NSInteger row) { return [items[row]->name isEqualToString:names[row]] ? NCTheme.quiet : nil; };
    for (NSTextField *f in @[find, replace, prefix]) f.delegate = watcher;
    strip.target = watcher;
    strip.action = @selector(toggled:);
    NSGridView *form = NCForm(@[@[NCLabel(L(@"Find:"), nil), find], @[NCLabel(L(@"Replace with:"), nil), replace],
                                @[NCLabel(L(@"Prefix:"), nil), prefix], @[NSGridCell.emptyContentView, strip]]);
    watcher.changed();
    sheet = NCSheet(self.window, @"character.cursor.ibeam", L(@"Rename many files"), NCColumn(@[form, grid, status]), NSMakeSize(680, 480), @[
        [NCButton title:L(@"Rename|many") run:^{
            (void)watcher;   // keeps the delegate alive as long as the sheet
            if (!valid) { NSBeep(); return; }
            NCAction *action = [NCAction title:L(@"Rename many files")];
            NSError *error = RenameAll(items, names, action);
            [self.history record:action];
            NCEndSheet(sheet);
            [self reloadBoth];
            if (error) NCShowError(self.window, error); else [self toast:[NSString stringWithFormat:L(@"Renamed: %lu"), action.steps.count / 2]];
        }],
        [NCButton title:Cancel() run:^{ NCEndSheet(sheet); }]]);
    [sheet makeFirstResponder:find];
}

#pragma mark Synchronization

/// Compares the two folders (one level, as shown) and lets the user choose what to copy where.
- (void)syncQuietly:(BOOL)quietly {
    if (!self.left.place.isLocalFolder || !self.right.place.isLocalFolder || self.left.place.flat || self.right.place.flat) {
        if (!quietly) [self toast:L(@"Synchronization needs a local folder in both panels.")];
        return;
    }
    NSString *left = self.left.path, *right = self.right.path;
    if ([NCFileOps isSameFile:left as:right]) { if (!quietly) [self toast:L(@"Both panels show the same folder.")]; return; }
    BOOL hidden = [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"];
    __block NSError *error;
    __block NSArray<NCItem *> *l, *r;
    __block NSUInteger different = 0;
    // A server or a sleeping disk may take its time, above all in the comparison every minute.
    NCBackground(^{
        NSError *e;
        l = [NCDirectory list:left showHidden:hidden error:&e];
        if (!e) r = [NCDirectory list:right showHidden:hidden error:&e];
        error = e;
        NSUInteger a, b, c;
        if (!e) { [NCDirectory compare:l with:r uniqueLeft:&a uniqueRight:&b different:&c]; different = a + b + c; }
    }, ^{
        if (error) { if (!quietly) NCShowError(self.window, error); return; }
        if (quietly && self.window.attachedSheet) return;
        [self showSync:l with:r from:left to:right different:different quietly:quietly];
    });
}

- (void)showSync:(NSArray<NCItem *> *)l with:(NSArray<NCItem *> *)r from:(NSString *)left to:(NSString *)right different:(NSUInteger)different quietly:(BOOL)quietly {
    if (!different) { if (!quietly) [self toast:L(@"Both folders hold the same files.")]; return; }

    NSMutableArray<NCItem *> *items = [NSMutableArray array];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSArray<NCItem *> *side in @[l, r])
        for (NCItem *it in side) {
            if (it->compare != NCCompareUnique && it->compare != NCCompareNewer) continue;
            [items addObject:it];
            [rows addObject:@[it->name, side == l ? L(@"→ to right") : L(@"← to left"),
                              it->compare == NCCompareUnique ? L(@"missing on the other side") : L(@"newer, replaces the older"),
                              it.sizeText, it.modifiedText]];
        }
    // Same time but different size: nobody can tell which one is right, so it is only reported.
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name"), L(@"Direction"), L(@"Reason"), L(@"Size"), L(@"Modified")]
                                            widths:@[@220, @90, @190, @70, @145] checkable:YES];
    grid.icon = ^(NSInteger row) { return NCIconFor(items[row]); };
    [grid.checked addIndexesInRange:NSMakeRange(0, items.count)];
    grid.rows = rows;
    __block __weak NSWindow *sheet;
    sheet = NCSheet(self.window, @"arrow.triangle.2.circlepath", L(@"Synchronize folders"),
        NCColumn(@[[NCPathLabel path:left prefix:@"◀  "], [NCPathLabel path:right prefix:@"▶  "], grid]), NSMakeSize(760, 440), @[
        [NCButton title:L(@"Copy selected") run:^{
            NSMutableArray *toRight = [NSMutableArray array], *toLeft = [NSMutableArray array];
            [grid.checked enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { [[l containsObject:items[i]] ? toRight : toLeft addObject:items[i].path]; }];
            NCEndSheet(sheet);
            [self startTransfer:toRight to:right move:NO conflict:NCConflictReplace];
            [self startTransfer:toLeft to:left move:NO conflict:NCConflictReplace];
        }],
        [NCButton title:Cancel() run:^{ NCEndSheet(sheet); }]]);
}

- (void)syncFolders:(id)sender { [self syncQuietly:NO]; }

- (void)toggleAutoSync:(id)sender {
    if (self.autoSync) {
        [self.autoSync invalidate];
        self.autoSync = nil;
        [self toast:L(@"Automatic checking is off.")];
        return;
    }
    __weak NCMain *me = self;
    self.autoSync = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *t) {
        if (!me.window.attachedSheet && !me.queue.busy) [me syncQuietly:YES];
    }];
    self.autoSync.tolerance = 5;
    [self toast:L(@"Every 60 s the panels are compared; copying always waits for your decision.")];
}

- (void)findDuplicates:(id)sender {
    if (![self requireLocal:self.left] || ![self requireLocal:self.right]) return;
    NSArray *all = [self.left.items arrayByAddingObjectsFromArray:[NCFileOps isSameFile:self.left.path as:self.right.path] ? @[] : self.right.items];
    __block NSArray<NSArray<NCItem *> *> *groups;
    [self toast:L(@"Comparing contents…")];
    NCBackground(^{ groups = [NCTools duplicatesIn:all]; }, ^{
        if (!groups.count) { [self toast:L(@"No duplicates.")]; return; }
        NSMutableArray<NCItem *> *items = [NSMutableArray array];
        NSMutableArray *rows = [NSMutableArray array];
        NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Group"), L(@"Name"), L(@"Folder"), L(@"Size")] widths:@[@50, @220, @300, @70] checkable:YES];
        [groups enumerateObjectsUsingBlock:^(NSArray<NCItem *> *group, NSUInteger g, BOOL *stop) {
            for (NCItem *it in group) {
                if (it != group[0]) [grid.checked addIndex:items.count];   // the first copy stays
                [items addObject:it];
                [rows addObject:@[@(g + 1).stringValue, it->name, it->directory, it.sizeText]];
            }
        }];
        grid.icon = ^(NSInteger row) { return NCIconFor(items[row]); };
        grid.rows = rows;
        __block __weak NSWindow *sheet;
        sheet = NCSheet(self.window, @"doc.on.doc", L(@"Files with identical content"), grid, NSMakeSize(740, 420), @[
            [NCButton title:L(@"Move checked to Trash") run:^{
                NSArray *chosen = [[items objectsAtIndexes:grid.checked] valueForKey:@"path"];
                for (NSArray *group in groups) {   // never all copies of a file
                    BOOL keeps = NO;
                    for (NCItem *it in group) keeps |= ![chosen containsObject:it.path];
                    if (!keeps) { NCAlert(sheet, L(@"Leave one copy in every group."), nil); return; }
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
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name"), L(@"Size"), L(@"Packed")] widths:@[@440, @90, @90] checkable:NO];
    grid.icon = ^(NSInteger row) { return NCIconFor([NCItem itemWithName:entries[row].name.lastPathComponent directory:@"" folder:entries[row].isFolder]); };
    grid.rows = rows;
    __block __weak NSWindow *sheet;
    void (^extract)(NSString *, NSString *) = ^(NSString *entry, NSString *folder) {
        NCEndSheet(sheet);
        [self run:L(@"Unpacking…") work:^NSString *(NSError **e) {
            return [NCArchive unpack:path entry:entry to:folder error:e] ? [NSString stringWithFormat:L(@"Unpacked to: %@"), folder] : nil;
        }];
    };
    sheet = NCSheet(self.window, @"archivebox", it->name, NCColumn(@[[NCPathLabel path:target prefix:[NSString stringWithFormat:L(@"Entries: %lu. Target: %@"), entries.count, @""]], grid]),
        NSMakeSize(700, 440), @[
        [NCButton title:L(@"Unpack selected") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row >= 0) extract(entries[row].name, target); else NSBeep();
        }],
        [NCButton title:L(@"Unpack all") run:^{ extract(nil, [NCFileOps freePathFor:[target stringByAppendingPathComponent:it->name.stringByDeletingPathExtension]]); }],
        [NCButton title:Close() run:^{ NCEndSheet(sheet); }]]);
}

#pragma mark Network sites

- (void)siteManager:(id)sender {
    NSMutableArray<NCSite *> *sites = [NCSite.saved mutableCopy];
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name"), L(@"Protocol"), L(@"Server"), L(@"User")] widths:@[@140, @70, @180, @110] checkable:NO];
    [grid hint:@"network" text:L(@"No saved sites yet")];
    NCBlock show = ^{
        NSMutableArray *rows = [NSMutableArray array];
        for (NCSite *s in sites) [rows addObject:@[s.name ?: @"", s.protocol ?: @"", s.host ?: @"", s.user ?: @""]];
        grid.rows = rows;
    };
    show();
    NSTextField *name = NCField(@"", L(@"any name"), 220), *host = NCField(@"", @"ftp.example.com", 220), *port = NCField(@"21", nil, 60),
                *user = NCField(@"", @"anonymous", 220), *path = NCField(@"/", nil, 220);
    NSSecureTextField *password = [NSSecureTextField new];
    NSButton *remember = NCCheckbox(L(@"Remember in the Keychain"), NO);
    remember.toolTip = L(@"macOS keeps the password encrypted. After an update of MarGib Files it may ask for permission.");
    NSPopUpButton *protocol = [NSPopUpButton new];
    [protocol addItemsWithTitles:@[@"FTP", @"FTPS", @"SFTP"]];
    NCFieldWatcher *watcher = [NCFieldWatcher new];
    NCBlock suit = ^{   // SFTP asks in Terminal
        password.enabled = remember.enabled = ![protocol.titleOfSelectedItem isEqualToString:@"SFTP"];
        if (!remember.enabled) { password.stringValue = @""; remember.state = NO; }
    };
    watcher.changed = ^{ port.stringValue = [protocol.titleOfSelectedItem isEqualToString:@"SFTP"] ? @"22" : @"21"; suit(); };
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
        s.remembers = remember.state;
        return s;
    };
    /// Replaces the site of the same name; the password goes into the Keychain or out of it.
    void (^save)(NCSite *) = ^(NCSite *s) {
        for (NCSite *old in [sites copy]) if ([old.name isEqualToString:s.name]) {
            if (old.remembers) [old forgetPassword];
            [sites removeObject:old];
        }
        NSError *error;
        if (s.remembers && ![s keepPassword:&error]) { s.remembers = NO; NCShowError(self.window, error); }
        [sites addObject:s];
        NCSite.saved = sites;
        show();
    };
    __block NSUInteger asked = 0;
    grid.opened = ^(NSInteger row) {
        NCSite *s = sites[row];
        NSUInteger mine = ++asked;
        password.stringValue = @"";
        remember.state = s.remembers;
        __block NSString *kept;
        if (s.remembers) NCBackground(^{ kept = s.keptPassword; }, ^{ if (mine == asked && !password.stringValue.length) password.stringValue = kept ?: @""; });
        name.stringValue = s.name ?: @"";
        [protocol selectItemWithTitle:s.protocol];
        host.stringValue = s.host ?: @"";
        port.integerValue = s.port;
        user.stringValue = s.user ?: @"";
        path.stringValue = s.path ?: @"/";
        suit();
        if (!s.remembers) [password.window makeFirstResponder:password];
    };
    NSGridView *form = NCForm(@[@[NCLabel(L(@"Name:"), nil), name], @[NCLabel(L(@"Protocol:"), nil), protocol],
        @[NCLabel(L(@"Server:"), nil), host], @[NCLabel(L(@"Port:"), nil), port], @[NCLabel(L(@"User:"), nil), user],
        @[NCLabel(L(@"Password:"), nil), password], @[NSGridCell.emptyContentView, remember], @[NCLabel(L(@"Folder:"), nil), path]]);
    NSTextField *note = NCNote(L(@"Double-click a saved site to fill the form. SFTP opens in Terminal. Plain FTP sends passwords unencrypted."));
    __block __weak NSWindow *sheet;
    sheet = NCSheet(self.window, @"network", L(@"FTP, FTPS and SFTP sites"), NCColumn(@[grid, form, note]), NSMakeSize(620, 550), @[
        [NCButton title:L(@"Connect") run:^{
            (void)watcher;
            NCSite *s = entered();
            if (!s) return;
            if (s.remembers) save(s);
            NCEndSheet(sheet);
            if (s.isSFTP) { [NCRemote openSFTP:s]; return; }
            NCPlace *place = [NCPlace path:s.path];
            place.site = s;
            [self.active goTo:place select:nil];
            [self.active focusList];
        }],
        [NCButton title:L(@"Save") run:^{
            NCSite *s = entered();
            if (!s) return;
            save(s);
        }],
        [NCButton title:L(@"Remove") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row < 0) { NSBeep(); return; }
            if (sites[row].remembers) [sites[row] forgetPassword];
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
        @[L(@"Disk usage by folder"), @"du -sh {dir}/* | sort -h"],
        @[L(@"Git status"), @"git status"]] mutableCopy];
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name"), L(@"Command")] widths:@[@170, @380] checkable:NO];
    grid.rows = macros;
    NSTextField *name = NCField(@"", L(@"Name"), 150), *command = NCField(@"", L(@"Command; {dir} is the current folder"), 320);
    __block __weak NSWindow *sheet;
    void (^start)(NSInteger) = ^(NSInteger row) {
        if (row < 0) { NSBeep(); return; }
        NCEndSheet(sheet);
        [NCProcess runInTerminal:macros[row][1] folder:self.active.path];
    };
    grid.opened = start;
    NCButton *add = [NCButton title:L(@"Add") run:^{
        if (!name.stringValue.length || !command.stringValue.length) { NSBeep(); return; }
        [macros addObject:@[name.stringValue, command.stringValue]];
        grid.rows = macros;
        [d setObject:macros forKey:@"macros"];
        name.stringValue = command.stringValue = @"";
    }];
    sheet = NCSheet(self.window, @"terminal", L(@"My commands"), NCColumn(@[grid, NCRow(@[name, command, add])]), NSMakeSize(640, 380), @[
        [NCButton title:L(@"Run in Terminal") run:^{ start(grid.table.selectedRow); }],
        [NCButton title:L(@"Remove") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row < 0) { NSBeep(); return; }
            [macros removeObjectAtIndex:row];
            grid.rows = macros;
            [d setObject:macros forKey:@"macros"];
        }],
        [NCButton title:Close() run:^{ NCEndSheet(sheet); }]]);
}

#pragma mark Settings

static void Redraw(NSView *view) {
    view.needsDisplay = YES;
    for (NSView *v in view.subviews) Redraw(v);
}

/// A window of its own that stays open while the work goes on. Every change applies at once.
- (void)settings:(id)sender {
    if (self.settingsWindow.visible) { [self.settingsWindow makeKeyAndOrderFront:nil]; return; }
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
    NSPopUpButton *language = popup(languageNames, [codes indexOfObject:NCLanguage.current]);
    NSArray<NCToolColor *> *toolColors = NCToolColors();
    NSPopUpButton *icons = popup([toolColors valueForKey:@"title"], [[toolColors valueForKey:@"name"] indexOfObject:[d stringForKey:@"toolbarColor"] ?: @""]);
    for (NSUInteger i = 0; i < toolColors.count; i++) [icons itemAtIndex:i].image = toolColors[i].swatch;
    NSPopUpButton *sort = popup(@[L(@"Date, newest first"), L(@"Name"), L(@"Ext"), L(@"Size"), L(@"Kind")], [sorts indexOfObject:@([d integerForKey:@"sortKey"])]);
    NSPopUpButton *buffer = popup(@[@"64 KB", @"256 KB", @"1 MB", @"4 MB"], [buffers indexOfObject:@([d integerForKey:@"bufferKB"])]);
    NSPopUpButton *delay = popup(@[@"0.2 s", @"0.4 s", @"0.8 s", @"1.5 s"], [delays indexOfObject:@([d integerForKey:@"NSInitialToolTipDelay"])]);
    NSStepper *stepper = [NSStepper new];
    stepper.minValue = 10;
    stepper.maxValue = 20;
    stepper.doubleValue = [d doubleForKey:@"fontSize"];
    NSTextField *size = NCLabel(stepper.stringValue, nil);
    [size takeIntValueFrom:stepper];
    NSSwitch *(^toggle)(NSString *, NSString *) = ^(NSString *name, NSString *key) { return NCToggle(name, [d boolForKey:key]); };
    NSString *hiddenName = L(@"Show hidden files"), *confirmName = L(@"Ask before moving to Trash"), *sizesName = L(@"Calculate folder sizes automatically"), *typingName = L(@"Typing filters the list"), *foldersName = L(@"Folders before files"), *attributesName = L(@"Column with attributes"), *updatesName = L(@"Look for new versions by itself");
    NSSwitch *hidden = toggle(hiddenName, @"showHidden"), *confirm = toggle(confirmName, @"confirmDelete"), *sizes = toggle(sizesName, @"autoSizes"), *typing = toggle(typingName, @"typeToFilter"), *folders = toggle(foldersName, @"foldersFirst"), *attributes = toggle(attributesName, @"attributes"), *updates = toggle(updatesName, @"updates");
    NCThemePicker *theme = [NCThemePicker new];
    theme.selected = NCTheme.current.name;
    NSStackView *cards = NCColumn(@[
        NCCard(L(@"Appearance"), @[@[L(@"Theme:"), theme], @[L(@"Toolbar icons:"), icons], @[L(@"Language:"), language], @[L(@"Text size:"), NCRow(@[size, stepper])]]),
        NCCard(L(@"File list"), @[@[L(@"Sort new folders by:"), sort], @[foldersName, folders], @[hiddenName, hidden], @[attributesName, attributes], @[sizesName, sizes], @[typingName, typing]]),
        NCCard(L(@"Operations"), @[@[confirmName, confirm], @[L(@"Copy buffer:"), buffer], @[L(@"Tooltip delay:"), delay], @[updatesName, updates]])]);
    enum { Margin = 20, Width = 560 };
    cards.spacing = 16;
    cards.edgeInsets = NSEdgeInsetsMake(Margin, Margin, Margin, Margin);
    for (NSLayoutConstraint *c in cards.constraints) if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == cards) c.constant = -2 * Margin;
    [cards.widthAnchor constraintGreaterThanOrEqualToConstant:Width].active = YES;

    NCSettingsWindow *window = [[NCSettingsWindow alloc] initWithContentRect:NSMakeRect(0, 0, Width, 100) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                                     backing:NSBackingStoreBuffered defer:YES];
    window.releasedWhenClosed = NO;
    window.title = L(@"MarGib Files Settings");
    window.contentView = cards;
    [window setContentSize:cards.fittingSize];
    __weak NCMain *me = self;
    __weak NSWindow *shown = window;
    theme.changed = ^(NSString *name) {
        [NCTheme use:name];
        [me rebuild];
        Redraw(shown.contentView);
    };
    NCFieldWatcher *watcher = window.watcher = [NCFieldWatcher new];
    watcher.changed = ^{
        [size takeIntValueFrom:stepper];
        NSString *code = codes[language.indexOfSelectedItem];
        BOOL letters = [d doubleForKey:@"fontSize"] != stepper.doubleValue, words = ![code isEqualToString:NCLanguage.current];
        BOOL list = [d boolForKey:@"showHidden"] != hidden.state || [d boolForKey:@"autoSizes"] != sizes.state || [d boolForKey:@"foldersFirst"] != folders.state;
        BOOL columns = [d boolForKey:@"attributes"] != attributes.state;
        [d setDouble:stepper.doubleValue forKey:@"fontSize"];
        BOOL order = [d integerForKey:@"sortKey"] != sorts[sort.indexOfSelectedItem].integerValue;
        [d setObject:sorts[sort.indexOfSelectedItem] forKey:@"sortKey"];
        if (order) { [me.left forgetOrder]; [me.right forgetOrder]; }
        [d setObject:toolColors[icons.indexOfSelectedItem].name forKey:@"toolbarColor"];
        [me recolorToolbar];
        [d setObject:buffers[buffer.indexOfSelectedItem] forKey:@"bufferKB"];
        [d setObject:delays[delay.indexOfSelectedItem] forKey:@"NSInitialToolTipDelay"];
        [d setBool:hidden.state forKey:@"showHidden"];
        [d setBool:confirm.state forKey:@"confirmDelete"];
        [d setBool:updates.state forKey:@"updates"];
        [d setBool:sizes.state forKey:@"autoSizes"];
        [d setBool:typing.state forKey:@"typeToFilter"];
        [d setBool:folders.state forKey:@"foldersFirst"];
        [d setBool:attributes.state forKey:@"attributes"];
        if (columns) { [me.left fitColumns]; [me.right fitColumns]; }
        if (words) NCLanguage.current = code;
        if (words || letters) [me rebuild]; else if (list) [me reloadBoth];
        if (words) dispatch_async(dispatch_get_main_queue(), ^{   // the same window in the new language, after this click has ended
            NSRect place = shown.frame;
            [shown close];
            [me settings:nil];
            [me.settingsWindow setFrameTopLeftPoint:NSMakePoint(NSMinX(place), NSMaxY(place))];
        });
    };
    for (NSControl *c in @[language, icons, stepper, sort, buffer, delay, hidden, confirm, sizes, typing, folders, attributes, updates]) {
        c.target = watcher;
        c.action = @selector(toggled:);
    }
    self.settingsWindow = window;
    NSRect main = self.window.frame, own = window.frame;
    [window setFrameOrigin:NSMakePoint(NSMidX(main) - own.size.width / 2, NSMidY(main) - own.size.height / 2)];
    [window constrainFrameRect:window.frame toScreen:self.window.screen];
    [window makeKeyAndOrderFront:nil];
}
@end
