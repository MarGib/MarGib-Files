// The larger dialogs: search, multi-rename, synchronization, sites, own commands, archives, duplicates, settings.
#import "MGGitFind.h"
#import "MGBook.h"
#import "MGGitSpace.h"
#import "MGGoTo.h"
#import "MGCarry.h"
#import "MGCommanderWork.h"
#import "MGServerWork.h"
#import "MGPhoto.h"
#import "MGLocalization.h"
#import "MGLook.h"
#import "MGMain.h"
#import "MGArchiveSpace.h"
#import "MGProcess.h"
#import "MGTools.h"
#import "MGUpdate.h"
#import "MGUI.h"
#import "MGVisuals.h"
#import "MGWebWork.h"

static NSString *Cancel(void) { return L(@"Cancel"); }
static NSString *Close(void) { return L(@"Close"); }

/// What is scrolled starts at the top.
@interface MGFlipped : NSView
@end
@implementation MGFlipped
- (BOOL)isFlipped { return YES; }
@end

/// ⌘W and Escape close it.
@interface MGSettingsWindow : NSWindow
@property MGFieldWatcher *watcher, *address;
- (void)useTheme;
@end
@implementation MGSettingsWindow
- (void)useTheme {
    NSColor *own = MGTheme.current.dialog;
    self.backgroundColor = own ?: NSColor.windowBackgroundColor;
    self.titlebarAppearsTransparent = own != nil;
}
- (void)close {
    [self makeFirstResponder:nil];   // what is being typed counts
    [super close];
}
- (void)closeTab:(id)sender { [self performClose:sender]; }
- (void)cancelOperation:(id)sender { [self performClose:sender]; }
@end

@implementation MGMain (Dialogs)

#pragma mark Search

/// The folder of an item in a list: on a server the path there.
static NSString *FolderOf(MGItem *it) { MGServerSpace *server = it->isRemote ? [MGServerSpace at:it->directory] : nil; return server ? [server inside:it->directory] : it->directory; }

- (void)search:(id)sender { if ([self allows:MGNeedCopy]) [self searchIn:self.active.path for:nil on:self.window]; }

- (void)searchIn:(NSString *)start for:(NSString *)wanted on:(NSWindow *)parent {
    __block NSString *folder = start;
    MGServerSpace *started = [MGServerSpace at:start];
    MGGitSpace *past = [MGGitSpace at:start];   // everything is looked for in this version, not on the disk
    MGArchiveSpace *packed = [MGArchiveSpace at:start];   // the list of all its files is here already
    BOOL fixed = past || packed;
    NSString *inside = [past inside:start], *shown = packed ? [MGArchiveSpace plain:start].stringByAbbreviatingWithTildeInPath : started ? [started addressOf:start] : !past ? start.stringByAbbreviatingWithTildeInPath
        : inside.length ? [[past titleOf:past.key] stringByAppendingPathComponent:inside] : [past titleOf:start];
    NSTextField *place = MGField(shown, nil, 180), *name = MGField(@"", nil, 180), *text = MGField(wanted ?: @"", nil, 180);
    place.enabled = !fixed;
    NSButton *tracked = [NSButton checkboxWithTitle:L(@"Only files kept in Git") target:nil action:nil];
    tracked.hidden = fixed || started || !self.active.repo;
    NSTextField *status = MGLabel(@" ", MGTheme.quiet);
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Folder"), L(@"Size"), L(@"Modified")] widths:@[@200, @300, @70, @145] checkable:NO];
    NSMutableArray<MGItem *> *found = [NSMutableArray array];
    grid.numbers = [NSIndexSet indexSetWithIndex:2];
    grid.icon = ^(NSInteger row) { return MGIconFor(found[row]); };
    // Lines with the text, which only Git tells.
    MGGrid *lines = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Line|number"), L(@"Text"), L(@"Folder")] widths:@[@180, @50, @400, @160] checkable:NO];
    NSMutableArray<MGGitHit *> *hits = [NSMutableArray array];
    lines.numbers = [NSIndexSet indexSetWithIndex:1];
    lines.icon = ^(NSInteger row) { return MGIconFor(hits[row].item); };
    lines.marked = ^(NSInteger row, NSUInteger column) { return column == 2 ? hits[row].found : NSMakeRange(0, 0); };
    lines.hidden = YES;
    for (MGGrid *g in @[grid, lines]) [g hint:@"magnifyingglass" text:L(@"Search by a part of the name, by the text inside, or by both.")];
    enum { Limit = 5000 };
    NSArray *(^Row)(MGItem *) = ^(MGItem *it) { return @[it->name, past ? [past inside:it->directory] : packed ? [packed inside:it->directory] : FolderOf(it), it.sizeText, it.modifiedText]; };
    __block NSUInteger ticket = 0;
    __block __weak NSWindow *sheet;

    MGBlock begin = ^{
        NSUInteger mine = ++ticket;
        [found removeAllObjects];
        [hits removeAllObjects];
        grid.rows = lines.rows = @[];
        status.stringValue = @" ";
        NSString *n = name.stringValue, *t = text.stringValue;
        if (!n.length && !t.length) return;
        BOOL git = past || (tracked.state && !tracked.hidden);
        lines.hidden = !(grid.hidden = git && t.length);
        NSString *address = fixed ? nil : [MGServerSpace pathOfAddress:place.stringValue], *typed = address ?: place.stringValue.stringByExpandingTildeInPath.stringByStandardizingPath;
        MGServerSpace *server = [MGServerSpace at:address];
        BOOL isFolder;
        if (!fixed && !server && (!typed.absolutePath || ![NSFileManager.defaultManager fileExistsAtPath:typed isDirectory:&isFolder] || !isFolder)) {
            status.stringValue = MGPosixError(ENOENT, place.stringValue).localizedDescription;
            return;
        }
        folder = fixed ? start : typed;
        status.stringValue = L(@"Searching…");
        NSMutableArray *rows = [NSMutableArray array];
        NSString *where = folder;
        __block NSError *error;
        MGBackground(^{
            BOOL (^over)(void) = ^BOOL { return ticket != mine; };
            void (^found_)(NSArray<MGItem *> *) = ^(NSArray<MGItem *> *batch) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (ticket != mine) return;
                    for (MGItem *it in batch) {
                        [found addObject:it];
                        [rows addObject:Row(it)];
                    }
                    grid.rows = rows;
                    status.stringValue = [NSString stringWithFormat:L(@"Found: %lu"), rows.count];
                });
            };
            NSError *e;
            if (git) [MGGitFind find:t name:n in:where git:nil most:Limit stop:over found:^(NSArray<MGGitHit *> *batch) {
                if (!t.length) { found_([batch valueForKey:@"item"]); return; }
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (ticket != mine) return;
                    for (MGGitHit *h in batch) {
                        NSString *in = h.item->directory;
                        [hits addObject:h];
                        [rows addObject:@[h.item->name, @(h.line).stringValue, h.text, in.length > where.length ? [in substringFromIndex:where.length + ![where hasSuffix:@"/"]] : @""]];
                    }
                    lines.rows = rows;
                    status.stringValue = [NSString stringWithFormat:L(@"Found: %lu"), rows.count];
                });
            } error:&e];
            else if (packed) [packed search:where name:n text:t limit:Limit cancelled:over found:found_ error:&e];
            else if (server) [server search:where name:n text:t limit:Limit cancelled:over found:found_ error:&e];
            else [MGTools search:where name:n text:t limit:Limit cancelled:over found:found_];
            error = e;
        }, ^{
            if (ticket != mine) return;
            if (error) { status.stringValue = error.localizedDescription; return; }
            MGGrid *now = grid.hidden ? lines : grid;
            [now hint:@"magnifyingglass" text:L(@"Nothing found")];
            if (now == grid && grid.table.selectedRow < 0) {   // folder by folder and by name, unless a row is already chosen
                [found sortUsingComparator:^(MGItem *a, MGItem *b) {
                    NSComparisonResult folders = [a->directory localizedStandardCompare:b->directory];
                    return folders ?: [a->name localizedStandardCompare:b->name];
                }];
                [rows removeAllObjects];
                for (MGItem *it in found) [rows addObject:Row(it)];
                grid.rows = rows;
            }
            if (rows.count && now.table.selectedRow < 0) {
                [now.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
                // Return and Space work on it at once, unless something else is being typed already.
                if ([n isEqualToString:name.stringValue] && [t isEqualToString:text.stringValue]) [sheet makeFirstResponder:now.table];
            }
            status.stringValue = [NSString stringWithFormat:rows.count >= Limit ? now == lines ? L(@"First %lu results. Search for more words or in a smaller folder.") : L(@"First %lu results") : L(@"Found: %lu"), rows.count];
        });
    };
    MGBlock close = ^{ ticket++; MGEndSheet(sheet); };
    void (^go)(NSInteger) = ^(NSInteger row) {
        if (row < 0 || row >= (NSInteger)(grid.hidden ? hits.count : found.count)) return;
        MGItem *it = grid.hidden ? hits[row].item : found[row];
        close();
        [self.window makeKeyAndOrderFront:nil];
        [self.active goTo:[MGPlace path:it->directory] select:it->name];
        [self.active focusList];
    };
    grid.opened = go;
    grid.looked = ^(NSInteger row) { if ([MGLook shows:found[row]]) [MGLook open:found[row] among:found chosen:nil from:nil]; else if (fixed) [self look:found[row]]; else [self preview:found[row]]; };
    lines.opened = lines.looked = ^(NSInteger row) { [self showHit:hits[row] failed:^(NSError *e) { status.stringValue = e.localizedDescription; }]; };
    MGButton *choose = [MGButton title:L(@"Choose…") run:^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.canChooseFiles = NO;
        panel.canChooseDirectories = YES;
        panel.directoryURL = [MGServerSpace at:folder] ? nil : [NSURL fileURLWithPath:folder];
        [panel beginSheetModalForWindow:sheet completionHandler:^(NSModalResponse answer) {
            if (answer != NSModalResponseOK) return;
            place.stringValue = panel.URL.path.stringByAbbreviatingWithTildeInPath;
            begin();
        }];
    }];
    choose.accessibilityLabel = L(@"Choose a folder…");
    NSStackView *words = MGNamed(L(@"text inside files (optional)"), text);
    NSStackView *beside = MGRow(@[choose, tracked]);
    NSStackView *fields = MGRow(@[MGNamed(L(@"part of a name or *.jpg"), name), words]), *where = MGRow(@[MGNamed(L(@"Folder"), place), beside]);
    choose.hidden = beside.hidden = fixed;
    [(fixed ? place : beside).trailingAnchor constraintEqualToAnchor:where.trailingAnchor].active = YES;   // the path gets all the room
    fields.distribution = NSStackViewDistributionFillEqually;
    where.alignment = NSLayoutAttributeBottom;
    MGButton *feed = [MGButton title:L(@"Feed to panel") run:^{
        for (MGGitHit *h in hits) if (found.lastObject != h.item) [found addObject:h.item];
        if (!found.count) return;
        MGPlace *place = [MGPlace path:folder];
        place.found = found;
        close();
        [self.active goTo:place select:nil];
        [self.active focusList];
    }];
    feed.hidden = fixed;
    sheet = MGSheet(parent, @"magnifyingglass", L(@"Search files"), MGColumn(@[fields, where, grid, lines, status]), NSMakeSize(920, 600), @[
        [MGButton title:L(@"Search") run:begin],
        [MGButton title:L(@"Go to file") run:^{ go((grid.hidden ? lines : grid).table.selectedRow); }],
        feed,
        [MGButton title:Close() run:^{ close(); [self preview:nil]; }]]);
    [sheet makeFirstResponder:wanted ? text : name];
    if (wanted.length) begin();
}

#pragma mark Multi-rename

/// New names for the items; `prefix` may contain [C] for a counter.
static NSArray<NSString *> *NewNames(NSArray<MGItem *> *items, NSString *find, NSString *replace, NSString *prefix, BOOL strip) {
    NSMutableArray *names = [NSMutableArray array];
    NSInteger counter = 1;
    int digits = items.count >= 1000 ? 4 : items.count >= 100 ? 3 : 2;
    for (MGItem *it in items) {
        NSString *ext = it->isFolder ? @"" : it->name.pathExtension;
        NSString *stem = ext.length ? it->name.stringByDeletingPathExtension : it->name;
        if (find.length) stem = [stem stringByReplacingOccurrencesOfString:find withString:replace options:NSCaseInsensitiveSearch range:NSMakeRange(0, stem.length)];
        stem = [[prefix stringByReplacingOccurrencesOfString:@"[C]" withString:[NSString stringWithFormat:@"%0*ld", digits, (long)counter++]] stringByAppendingString:stem];
        NSString *name = ext.length ? [NSString stringWithFormat:@"%@.%@", stem, ext] : stem;   // also when nothing is left of the name, as while typing
        [names addObject:strip ? [MGTools stripDiacritics:name] : name];
    }
    return names;
}

/// Two passes through temporary names, so that "1→2, 2→3" works and nothing is overwritten.
static BOOL Rename(NSString *from, NSString *to, NSError **error) {
    MGServerSpace *server = [MGServerSpace at:from];
    return server ? [server rename:from to:to error:error] : [MGFileOps rename:from to:to error:error];
}

static NSError *RenameAll(NSArray<MGItem *> *items, NSArray<NSString *> *names, MGAction *action) {
    NSError *error;
    NSMutableArray<NSArray<NSString *> *> *moved = [NSMutableArray array];   // original, temporary, target
    for (NSUInteger i = 0; i < items.count && !error; i++) {
        if ([items[i]->name isEqualToString:names[i]]) continue;
        NSString *temp = [items[i]->directory stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
        if (Rename(items[i].path, temp, &error)) [moved addObject:@[items[i].path, temp, [items[i]->directory stringByAppendingPathComponent:names[i]]]];
    }
    NSUInteger done = 0;
    for (; done < moved.count && !error; done++) if (!Rename(moved[done][1], moved[done][2], &error)) break;
    if (error) {   // put everything back
        for (NSUInteger i = 0; i < done; i++) Rename(moved[i][2], moved[i][1], NULL);
        for (NSArray *m in moved) Rename(m[1], m[0], NULL);
        return error;
    }
    // With the temporary names, so that undoing also works when files exchanged their names.
    for (NSArray *m in moved) [action moved:m[0] to:m[1]];
    for (NSArray *m in moved) [action moved:m[1] to:m[2]];
    return nil;
}

- (void)multiRename:(id)sender {
    if (![self allows:MGNeedWrite] || ([MGArchiveSpace at:self.active.path] && ![self allows:MGNeedRealPath])) return;
    [self.active noteSelection];
    NSArray<MGItem *> *items = self.active.targets;
    if (items.count < 2) items = [self.active.items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, NSDictionary *b) { return !it->isFolder; }]];
    if (!items.count) return;
    NSTextField *find = MGField(@"", nil, 220), *replace = MGField(@"", nil, 220), *prefix = MGField(@"", L(@"for example: Trip_[C]_"), 220);
    NSButton *strip = MGCheckbox(L(@"Remove diacritics (ą → a)"), NO);
    NSTextField *status = MGLabel(@"", MGTheme.quiet);
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Now"), L(@"After")] widths:@[@300, @300] checkable:NO];
    grid.icon = ^(NSInteger row) { return MGIconFor(items[row]); };
    __block NSArray<NSString *> *names;
    __block BOOL valid = NO;
    __block __weak NSWindow *sheet;
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    watcher.changed = ^{
        names = NewNames(items, find.stringValue, replace.stringValue, prefix.stringValue, strip.state);
        NSMutableArray *rows = [NSMutableArray array];
        NSMutableSet *seen = [NSMutableSet set];
        NSUInteger changed = 0;
        NSError *problem;
        for (NSUInteger i = 0; i < items.count; i++) {
            [rows addObject:@[items[i]->name, names[i]]];
            changed += ![items[i]->name isEqualToString:names[i]];
            problem = problem ?: [MGFileOps validateName:names[i]];
            NSString *key = [items[i]->directory stringByAppendingPathComponent:names[i]].lowercaseString;
            if ([seen containsObject:key]) problem = problem ?: MGError([NSString stringWithFormat:L(@"Two files would be named %@."), names[i]]);
            [seen addObject:key];
        }
        grid.rows = rows;
        valid = !problem && changed;
        status.stringValue = problem ? problem.localizedDescription : [NSString stringWithFormat:@"%@. %@", [NSString stringWithFormat:L(@"%lu of %lu names change"), changed, items.count], L(@"Extensions stay as they are.")];
        status.textColor = problem ? MGTheme.current.bad : MGTheme.quiet;
    };
    grid.color = ^NSColor *(NSInteger row, NSUInteger column) { return [items[row]->name isEqualToString:names[row]] ? MGTheme.quiet : nil; };
    for (NSTextField *f in @[find, replace, prefix]) f.delegate = watcher;
    strip.target = watcher;
    strip.action = @selector(toggled:);
    NSStackView *fields = MGRow(@[MGNamed(L(@"Find:"), find), MGNamed(L(@"Replace with:"), replace), MGNamed(L(@"Prefix:"), prefix)]);
    fields.distribution = NSStackViewDistributionFillEqually;
    watcher.changed();
    sheet = MGSheet(self.window, @"character.cursor.ibeam", L(@"Rename many files"), MGColumn(@[fields, strip, grid, status]), NSMakeSize(920, 600), @[
        [MGButton title:L(@"Rename|many") run:^{
            (void)watcher;   // keeps the delegate alive as long as the sheet
            if (!valid) { NSBeep(); return; }
            MGAction *action = [MGAction title:L(@"Rename many files")];
            NSArray<NSString *> *chosen = names;
            __block NSError *error;
            MGBlock over = ^{
                [self.history record:action];
                [self reloadBoth];
                if (error) MGShowError(self.window, error); else [self toast:[NSString stringWithFormat:L(@"Renamed: %lu"), action.steps.count / 2]];
            };
            MGEndSheet(sheet);
            if (items[0]->isRemote) { MGBackground(^{ error = RenameAll(items, chosen, action); }, over); return; }
            error = RenameAll(items, chosen, action);
            over();
        }],
        [MGButton title:Cancel() run:^{ MGEndSheet(sheet); }]]);
    [sheet makeFirstResponder:find];
}

#pragma mark Synchronization

/// Compares the two folders (one level, as shown) and lets the user choose what to copy where.
- (void)syncQuietly:(BOOL)quietly {
    BOOL fits = YES;
    for (MGPanel *p in @[self.left, self.right]) fits &= !p.place.flat && !p.place.found && ![p.place.space refuses:MGNeedWrite] && ![MGArchiveSpace at:p.path];
    if (!fits) {
        if (!quietly) [self toast:L(@"Synchronization needs a folder in both panels.")];
        return;
    }
    [self sync:self.left.path with:self.right.path quietly:quietly];
}

/// Says how far a comparison is when it takes longer, and stops it.
- (void (^)(void))syncProgress:(NSUInteger (^)(void))seen {
    __block __weak NSWindow *sheet;
    __block BOOL ended = NO;
    __weak MGMain *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
        MGMain *app = me;
        if (!app || ended || app.window.attachedSheet) return;
        NSTextField *count = MGLabel(@"", MGTheme.quiet);
        NSString *(^text)(void) = ^{ return [NSString stringWithFormat:L(@"Folders checked: %@"), MGFormatCount(seen())]; };
        count.stringValue = text();
        NSTimer *timer = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) { if (count.window) count.stringValue = text(); else [t invalidate]; }];
        timer.tolerance = 0.05;
        sheet = MGSheet(app.window, @"arrow.triangle.2.circlepath", L(@"Comparing folders…"), MGColumn(@[count]), NSMakeSize(420, 0), @[
            [MGButton title:Cancel() run:^{ me.syncTurn++; me.syncing = NO; MGEndSheet(sheet); }]]);
    });
    return ^{ ended = YES; if (sheet) MGEndSheet(sheet); };
}

static NSArray<MGItem *> *ListOf(NSString *folder, BOOL (^cancelled)(void), NSError **error) {
    MGServerSpace *server = [MGServerSpace at:folder];
    return server ? [server list:folder flat:NO cancelled:cancelled error:error] : [MGDirectory list:folder showHidden:YES error:error];
}

/// A server that tells only minutes, or only days of older files, does not make files different.
static void Even(NSArray<MGItem *> *l, NSArray<MGItem *> *r, BOOL exact) {
    if (exact) return;
    NSMutableDictionary<NSString *, MGItem *> *twins = [NSMutableDictionary dictionary];
    for (MGItem *it in r) twins[MGNameKey(it->name)] = it;
    for (MGItem *it in l) {
        MGItem *twin = twins[MGNameKey(it->name)];
        if (!twin || it->isFolder) continue;
        time_t early = MIN(it->modified, twin->modified), late = MAX(it->modified, twin->modified);
        if (late - early < 60 || (early % 60 == 0 && late - early < 86400 && time(NULL) - late > 150 * 86400)) it->modified = twin->modified;
    }
}

- (void)sync:(NSString *)left with:(NSString *)right quietly:(BOOL)quietly {
    if (quietly && self.syncing) return;
    MGServerSpace *far = [MGServerSpace at:left] ?: [MGServerSpace at:right];
    if (far ? [left isEqualToString:right] : [MGFileOps isSameFile:left as:right]) { if (!quietly) [self toast:L(@"Both panels show the same folder.")]; return; }
    BOOL shown = [NSUserDefaults.standardUserDefaults boolForKey:@"showHidden"];
    __block NSError *error;
    __block NSArray<MGItem *> *l, *r;
    __block _Atomic(NSUInteger) folders = 0;
    NSMutableDictionary<NSString *, MGInside *> *insides = [NSMutableDictionary dictionary];
    MGInside *skipped = [MGInside new];
    NSUInteger turn = ++self.syncTurn;
    self.syncing = YES;
    // By itself it takes no more than ten seconds of every minute.
    CFAbsoluteTime end = quietly ? CFAbsoluteTimeGetCurrent() + 10 : INFINITY;
    __weak MGMain *me = self;
    BOOL (^late)(void) = ^BOOL { MGMain *app = me; return !app || app.syncTurn != turn || CFAbsoluteTimeGetCurrent() > end; };
    void (^over)(void) = quietly ? nil : [self syncProgress:^NSUInteger { return folders; }];
    // A server or a sleeping disk may take its time, above all in the comparison every minute.
    MGBackground(^{
        NSError *e;
        l = ListOf(left, late, &e);
        if (l && !e) r = ListOf(right, late, &e);
        error = e;
        if (e || !l || !r) return;
        if (far) Even(l, r, far.server.exactDates && ([MGServerSpace at:right] ?: far).server.exactDates);
        NSUInteger a, b, c;
        [MGDirectory compare:l with:r uniqueLeft:&a uniqueRight:&b different:&c];
        NSMutableDictionary<NSString *, MGItem *> *twins = [NSMutableDictionary dictionary];
        for (MGItem *it in r) if (it->isFolder && !it->isParent && it->compare == MGCompareNone) twins[MGNameKey(it->name)] = it;
        NSMutableArray<NSArray<MGItem *> *> *pairs = [NSMutableArray array];
        for (MGItem *it in l) {
            MGItem *twin = it->isFolder && !it->isParent && it->compare == MGCompareNone ? twins[MGNameKey(it->name)] : nil;
            if (twin && far) skipped->unread++;
            else if (twin && ((it->attributes | twin->attributes) & MGAttrLink)) skipped->links++;
            else if (twin) [pairs addObject:@[it, twin]];
        }
        // Several folders at the same time: that is what fast disks are good at.
        dispatch_apply(pairs.count, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t i) {
            MGItem *ours = pairs[i][0], *theirs = pairs[i][1];
            MGInside *found = [MGDirectory inside:ours.path and:theirs.path showHidden:shown cancelled:late seen:^{ folders++; }];
            if (!found) return;
            BOOL hidden = !shown && ((ours->attributes | theirs->attributes) & MGAttrHidden);
            @synchronized (skipped) {
                skipped->links += found->links;
                skipped->hidden += found->hidden + (hidden ? found->different + found->unread : 0);
                if (!hidden) insides[ours->name] = found;
            }
        });
        if (shown) return;
        // Hidden files that are not shown are only counted, and only those that differ.
        NSMutableSet *names = [NSMutableSet set];
        NSArray *(^visible)(NSArray<MGItem *> *) = ^(NSArray<MGItem *> *all) {
            return [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, NSDictionary *bindings) {
                if (!(it->attributes & MGAttrHidden)) return YES;
                if (it->compare != MGCompareNone) [names addObject:MGNameKey(it->name)];
                return NO;
            }]];
        };
        l = visible(l);
        r = visible(r);
        skipped->hidden += names.count;
    }, ^{
        if (over) over();
        if (self.syncTurn != turn) return;   // cancelled, or a newer one has begun
        self.syncing = NO;
        if (error) { if (!quietly) MGShowError(self.window, error); return; }
        if (quietly && self.window.attachedSheet) return;
        [self showSync:l with:r from:left to:right insides:insides skipped:skipped quietly:quietly];
    });
}

static NSString *Shown(NSString *folder) { MGServerSpace *server = [MGServerSpace at:folder]; return server ? [server addressOf:folder] : folder; }

- (void)showSync:(NSArray<MGItem *> *)l with:(NSArray<MGItem *> *)r from:(NSString *)left to:(NSString *)right insides:(NSDictionary<NSString *, MGInside *> *)insides
         skipped:(MGInside *)skipped quietly:(BOOL)quietly {
    NSMutableArray<NSString *> *reasons = [NSMutableArray array];
    if (skipped->hidden) [reasons addObject:[NSString stringWithFormat:L(@"Hidden files that differ and were skipped: %lu"), skipped->hidden]];
    if (skipped->unread) [reasons addObject:[NSString stringWithFormat:L(@"Folders on both sides whose content was not compared: %lu"), skipped->unread]];
    if (skipped->links) [reasons addObject:[NSString stringWithFormat:L(@"Links to folders that were skipped: %lu"), skipped->links]];

    NSMutableArray<MGItem *> *items = [NSMutableArray array];
    NSMutableArray *rows = [NSMutableArray array];
    NSMutableIndexSet *checked = [NSMutableIndexSet indexSet], *told = [NSMutableIndexSet indexSet];
    NSMutableDictionary<NSString *, MGItem *> *unsure = [NSMutableDictionary dictionary];
    for (MGItem *it in r) if (it->compare == MGCompareDifferent) unsure[MGNameKey(it->name)] = it;
    NSSet<MGItem *> *ours = [NSSet setWithArray:l];
    BOOL enters = NO;
    // Both sides in one list by name, so that a file that is here and there stands together.
    for (MGItem *it in [[l arrayByAddingObjectsFromArray:r] sortedArrayWithOptions:NSSortStable usingComparator:^(MGItem *a, MGItem *b) { return [a->name localizedStandardCompare:b->name]; }]) {
        BOOL toRight = [ours containsObject:it];
        MGInside *inside = toRight && it->isFolder && it->compare == MGCompareNone ? insides[it->name] : nil;
        MGItem *twin = toRight && it->compare == MGCompareDifferent ? unsure[MGNameKey(it->name)] : nil;
        BOOL clash = twin && twin->isFolder != it->isFolder;
        if (inside.differs || clash) {
            [told addIndex:items.count];
            [items addObject:it];
            NSMutableArray *why = [NSMutableArray array];
            if (clash) [why addObject:L(@"a file on one side, a folder on the other")];
            if (inside && inside->different) { [why addObject:[NSString stringWithFormat:L(@"differs inside: %lu"), inside->different]]; enters = YES; }
            if (inside && inside->unread) [why addObject:L(@"could not be checked")];
            [rows addObject:@[it->name, @"", [why componentsJoinedByString:@" · "], clash ? @"" : L(@"folder"), @""]];
            continue;
        }
        // Of the same date but another size: nobody can tell which one is right. It is shown once and the user decides.
        BOOL odd = twin != nil;
        if (it->compare != MGCompareUnique && it->compare != MGCompareNewer && !odd) continue;
        if (!odd) [checked addIndex:items.count];
        [items addObject:it];
        [rows addObject:@[it->name, toRight ? L(@"→ to right") : L(@"← to left"),
                          it->compare == MGCompareUnique ? L(@"missing on the other side") : odd ? L(@"same date, other size") : L(@"newer, replaces the older"),
                          it.sizeText, it.modifiedText]];
    }
    if (!items.count) {   // only what was looked at to the end is the same
        if (quietly) return;
        if (reasons.count) MGAlert(self.window, L(@"In what was checked there are no differences."), [reasons componentsJoinedByString:@"\n"]);
        else [self toast:L(@"Both folders hold the same files.")];
        return;
    }
    // The check every minute says the same thing only once.
    NSString *state = [NSString stringWithFormat:@"%@\n%@\n%@", left, right, rows];
    if (quietly && [state isEqualToString:self.syncShown]) return;
    self.syncShown = state;
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Direction"), L(@"Reason"), L(@"Size"), L(@"Modified")]
                                            widths:@[@220, @90, @210, @70, @135] checkable:YES];
    grid.icon = ^(NSInteger row) { return MGIconFor(items[row]); };
    grid.numbers = [NSIndexSet indexSetWithIndex:3];
    grid.told = told;
    [grid.checked addIndexes:checked];
    grid.rows = rows;
    // What is replaced goes to the Trash, unless a disk has none.
    BOOL trash = YES;
    BOOL far = [MGServerSpace at:left] || [MGServerSpace at:right];
    for (NSString *folder in @[left, right]) trash &= ![MGServerSpace at:folder] && [MGFileOps hasTrash:folder];
    NSTextField *both = MGLabel(@"⇄", MGTheme.quiet);
    [both setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSMutableArray *views = [@[MGRow(@[[MGPathLabel tight:Shown(left)], both, [MGPathLabel tight:Shown(right)], MGSpacer()]), grid] mutableCopy];
    NSMutableArray<NSString *> *notes = [reasons mutableCopy];
    if (enters) [notes insertObject:L(@"Folders that differ inside open with a double click.") atIndex:0];
    [notes addObject:trash ? L(@"Replaced files go to the Trash, and ⌘Z brings them back.") : far ? L(@"A server has no Trash: what is replaced there cannot be brought back.") : L(@"One of the disks has no Trash. Replaced files are deleted for good.")];
    [views addObject:MGNote([notes componentsJoinedByString:@"  ·  "])];
    __block __weak NSWindow *sheet;
    __weak MGMain *me = self;
    grid.opened = ^(NSInteger row) {
        MGItem *it = items[row];
        MGInside *inside = insides[it->name];
        if (![told containsIndex:row] || !inside || !inside->different) return;
        NSString *here = it.path, *there = nil;
        for (MGItem *other in r) if (other->isFolder && [MGNameKey(other->name) isEqualToString:MGNameKey(it->name)]) there = other.path;
        MGEndSheet(sheet);
        [me.left go:here];
        [me.right go:there];
        [me sync:here with:there quietly:NO];
    };
    MGButton *copy = [MGButton title:L(@"Copy selected") run:^{
        NSMutableArray *toRight = [NSMutableArray array], *toLeft = [NSMutableArray array];
        [grid.checked enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { [[l containsObject:items[i]] ? toRight : toLeft addObject:items[i].path]; }];
        MGEndSheet(sheet);
        [self startTransfer:toRight to:right move:NO conflict:MGConflictReplace];
        [self startTransfer:toLeft to:left move:NO conflict:MGConflictReplace];
    }];
    __weak MGGrid *list = grid;
    __weak MGButton *copying = copy;
    grid.checkChanged = ^{ copying.enabled = list.checked.count > 0; };
    grid.checkChanged();
    sheet = MGSheet(self.window, @"arrow.triangle.2.circlepath", L(@"Synchronize folders"), MGColumn(views), NSMakeSize(920, 600), @[
        copy, [MGButton title:Cancel() run:^{ MGEndSheet(sheet); }]]);
}

- (void)syncFolders:(id)sender { if (self.website || self.webOfPanels) [self compareAndSend:sender]; else [self syncQuietly:NO]; }

- (void)toggleAutoSync:(id)sender {
    if (self.website) { [self turnAtOnce:!self.website.atOnce of:self.website in:self.window]; return; }
    if (self.autoSync) {
        [self.autoSync invalidate];
        self.autoSync = nil;
        [self toast:L(@"Automatic checking is off.")];
        return;
    }
    __weak MGMain *me = self;
    self.autoSync = [NSTimer scheduledTimerWithTimeInterval:60 repeats:YES block:^(NSTimer *t) {
        if (!me.window.attachedSheet && !me.queue.busy) [me syncQuietly:YES];
    }];
    self.autoSync.tolerance = 5;
    [self toast:L(@"Every 60 s the panels are compared; copying always waits for your decision.")];
}

- (void)findDuplicates:(id)sender {
    if (![self allows:MGNeedCopy in:self.left] || ![self allows:MGNeedCopy in:self.right]) return;
    BOOL far = self.left.place.server || self.right.place.server;
    BOOL same = far ? [self.left.path isEqualToString:self.right.path] : [MGFileOps isSameFile:self.left.path as:self.right.path];
    NSArray<MGItem *> *all = [self.left.items arrayByAddingObjectsFromArray:same ? @[] : self.right.items];
    if (!far) { [self duplicatesIn:all here:all done:^{}]; return; }
    // Only files of the same size can be the same, and only these are fetched.
    NSCountedSet<NSNumber *> *sizes = [NSCountedSet set];
    for (MGItem *it in all) if (!it->isFolder && it->size > 0) [sizes addObject:@(it->size)];
    all = [all filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, NSDictionary *b) { return !it->isFolder && [sizes countForObject:@(it->size)] > 1; }]];
    if (!all.count) { [self toast:L(@"No duplicates.")]; return; }
    [self borrow:all then:^(NSArray<MGItem *> *here, MGBlock done) { [self duplicatesIn:all here:here done:done]; }];
}

/// `here` holds what can be read on this Mac for each of the files.
- (void)duplicatesIn:(NSArray<MGItem *> *)all here:(NSArray<MGItem *> *)here done:(MGBlock)done {
    __block NSArray<NSArray<MGItem *> *> *groups;
    [self toast:L(@"Comparing contents…")];
    MGBackground(^{
        groups = [MGTools duplicatesIn:here];
        done();
        if (here == all) return;
        NSMapTable<MGItem *, MGItem *> *own = [NSMapTable strongToStrongObjectsMapTable];
        for (NSUInteger i = 0; i < all.count; i++) [own setObject:all[i] forKey:here[i]];
        NSMutableArray *real = [NSMutableArray array];
        for (NSArray<MGItem *> *group in groups) { NSMutableArray *g = [NSMutableArray array]; for (MGItem *it in group) [g addObject:[own objectForKey:it]]; [real addObject:g]; }
        groups = real;
    }, ^{
        if (!groups.count) { [self toast:L(@"No duplicates.")]; return; }
        NSMutableArray<MGItem *> *items = [NSMutableArray array];
        NSMutableArray *rows = [NSMutableArray array];
        MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Group"), L(@"Name"), L(@"Folder"), L(@"Size"), L(@"Modified")] widths:@[@50, @220, @300, @70, @145] checkable:YES];
        [groups enumerateObjectsUsingBlock:^(NSArray<MGItem *> *group, NSUInteger g, BOOL *stop) {
            for (MGItem *it in group) {
                if (it != group[0]) [grid.checked addIndex:items.count];   // the first copy stays
                [items addObject:it];
                [rows addObject:@[@(g + 1).stringValue, it->name, FolderOf(it), it.sizeText, it.modifiedText]];
            }
        }];
        grid.icon = ^(NSInteger row) { return MGIconFor(items[row]); };
        grid.rows = rows;
        grid.looked = ^(NSInteger row) { [self preview:items[row]]; };
        grid.numbers = [NSIndexSet indexSetWithIndex:3];
        NSTextField *sum = MGLabel(@"", nil);
        __block __weak NSWindow *sheet;
        BOOL far = NO;
        for (MGItem *it in items) far |= it->isRemote;
        MGButton *remove = [MGButton title:far ? L(@"Delete checked…") : L(@"Move checked to Trash") run:^{
                NSArray<MGItem *> *picked = [items objectsAtIndexes:grid.checked], *there = [picked filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, NSDictionary *b) { return it->isRemote; }]];
                NSMutableArray<MGItem *> *local = [picked mutableCopy];
                [local removeObjectsInArray:there];
                NSArray<NSString *> *chosen = [local valueForKey:@"path"];
                // Nothing here is deleted for good.
                for (NSString *path in chosen) if (![MGFileOps hasTrash:path]) { MGAlert(sheet, L(@"This disk has no Trash."), nil); return; }
                MGEndSheet(sheet);
                dispatch_async(dispatch_get_main_queue(), ^{ [self deletePaths:chosen permanently:NO]; if (there.count) [self deleteOnServer:there]; });
            }];
        NSIndexSet *checks = grid.checked;
        grid.checkChanged = ^{
            __block int64_t freed = 0;
            [checks enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *stop) { freed += items[row]->size; }];
            NSUInteger row = 0;
            BOOL safe = YES;   // one copy stays in every group
            for (NSArray *group in groups) { safe &= ![checks containsIndexesInRange:NSMakeRange(row, group.count)]; row += group.count; }
            sum.stringValue = safe ? [NSString stringWithFormat:L(@"Will be freed: %@"), MGFormatBytes(freed)] : L(@"Leave one copy in every group.");
            sum.textColor = safe ? MGTheme.quiet : [MGTheme.current ink:MGTheme.current.bad];
            remove.enabled = safe && checks.count;
        };
        grid.checkChanged();
        sheet = MGSheet(self.window, @"doc.on.doc", L(@"Files with identical content"), MGColumn(@[grid, sum]), NSMakeSize(920, 600), @[remove,
            [MGButton title:Close() run:^{ MGEndSheet(sheet); [self preview:nil]; }]]);
    });
}

#pragma mark Own commands

- (void)macros:(id)sender {
    if (![self allows:MGNeedRealPath]) return;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray<NSArray<NSString *> *> *macros = [[d arrayForKey:@"macros"] mutableCopy] ?: [@[
        @[L(@"Disk usage by folder"), @"du -sh {dir}/* | sort -h"],
        @[L(@"Git status"), @"git status"]] mutableCopy];
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Command")] widths:@[@170, @380] checkable:NO];
    grid.rows = macros;
    NSTextField *name = MGField(@"", L(@"Name"), 150), *command = MGField(@"", L(@"Command; {dir} is the current folder"), 320);
    __block __weak NSWindow *sheet;
    void (^start)(NSInteger) = ^(NSInteger row) {
        if (row < 0) { NSBeep(); return; }
        MGEndSheet(sheet);
        [MGProcess runInTerminal:macros[row][1] folder:self.active.path];
    };
    grid.opened = start;
    MGButton *add = [MGButton title:L(@"Add") run:^{
        if (!name.stringValue.length || !command.stringValue.length) { NSBeep(); return; }
        [macros addObject:@[name.stringValue, command.stringValue]];
        grid.rows = macros;
        [d setObject:macros forKey:@"macros"];
        name.stringValue = command.stringValue = @"";
    }];
    sheet = MGSheet(self.window, @"terminal", L(@"My commands"), MGColumn(@[grid, MGRow(@[name, command, add])]), NSMakeSize(640, 380), @[
        [MGButton title:L(@"Run in Terminal") run:^{ start(grid.table.selectedRow); }],
        [MGButton title:L(@"Remove") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row < 0) { NSBeep(); return; }
            [macros removeObjectAtIndex:row];
            grid.rows = macros;
            [d setObject:macros forKey:@"macros"];
        }],
        [MGButton title:Close() run:^{ MGEndSheet(sheet); }]]);
}

#pragma mark Settings

static void Redraw(NSView *view) {
    view.needsDisplay = YES;
    for (NSView *v in view.subviews) Redraw(v);
}

/// Folders whose own programs Git may run. Choosing one takes it out.
- (void)fillTrusted:(NSPopUpButton *)list {
    NSArray<NSString *> *folders = MGGitTrust.shared.folders;
    [list removeAllItems];
    [list.menu addItemWithTitle:folders.count ? MGFormatCount(folders.count) : L(@"none|folders") action:nil keyEquivalent:@""];   // what the closed button shows
    __weak MGMain *me = self;
    __weak NSPopUpButton *shown = list;
    for (NSString *folder in folders) {
        NSMenuItem *item = [list.menu addItemWithTitle:folder.stringByAbbreviatingWithTildeInPath action:@selector(run:) keyEquivalent:@""];
        MGMenuImage(item, MGSymbol(@"minus.circle", nil));
        MGButton *run = [MGButton title:@"" run:^{
            MGAsk(shown.window, L(@"Stop trusting this repository?"), folder.stringByAbbreviatingWithTildeInPath, @[L(@"Stop Trusting"), L(@"Cancel")], NO, ^(NSInteger index) {
                if (index) return;
                [MGGitTrust.shared remove:folder];
                [me fillTrusted:shown];
                [me.left refreshGit];
                [me.right refreshGit];
            });
        }];
        item.target = item.representedObject = run;
    }
    list.enabled = folders.count > 0;
}

/// A window of its own that stays open while the work goes on. Every change applies at once.

/// What to type instead. macOS lets http through only to some names of a local network, so for the others it is not spoken of.
static NSString *WrongAddress(NSString *typed) {
    NSString *all = L(@"Enter an address that begins with https://, or a folder. In a local network http:// works too.");
    NSURL *address = [NSURL URLWithString:[typed stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]];
    if ([address.scheme.lowercaseString isEqualToString:@"http"]) for (NSString *ending in @[@".lan", @".internal", @".home.arpa"]) {
        if (![address.host.lowercaseString hasSuffix:ending]) continue;
        NSRange end = [all rangeOfString:@"[.。] ?" options:NSRegularExpressionSearch];
        return end.length ? [[all substringToIndex:NSMaxRange(end)] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] : all;
    }
    return all;
}

- (void)settings:(id)sender {
    if (self.settingsWindow.visible) { [self.settingsWindow makeKeyAndOrderFront:nil]; return; }
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSPopUpButton *(^popup)(NSArray<NSString *> *, NSInteger) = ^(NSArray<NSString *> *titles, NSInteger selected) {
        NSPopUpButton *p = [NSPopUpButton new];
        [p addItemsWithTitles:titles];
        [p selectItemAtIndex:selected == NSNotFound ? 0 : selected];
        return p;
    };
    NSArray<NSNumber *> *limits = @[@0, @1, @5, @10, @25, @50, @100, @200], *delays = @[@200, @400, @800, @1500];
    // Newest and oldest first are two choices with one key.
    NSMutableArray<NSNumber *> *sorts = [@[@(MGSortModified), @(MGSortModified), @(MGSortName), @(MGSortExtension), @(MGSortSize)] mutableCopy];
    NSMutableArray<NSString *> *orders = [@[L(@"Date, newest first"), L(@"Date, oldest first"), L(@"Name"), L(@"Ext"), L(@"Size")] mutableCopy];
    NSInteger sorted = [d integerForKey:@"sortKey"];
    if (sorted == MGSortKind) { [sorts addObject:@(MGSortKind)]; [orders addObject:L(@"Kind")]; }   // chosen in an older version
    NSMutableArray *limitNames = [NSMutableArray array];
    for (NSNumber *n in limits) [limitNames addObject:n.integerValue ? [NSString stringWithFormat:@"%@ MB/s", n] : L(@"No limit")];
    NSArray *codes = MGLanguage.codes;
    NSMutableArray *languageNames = [NSMutableArray array];
    for (NSString *c in codes) [languageNames addObject:[MGLanguage nameOf:c]];
    NSPopUpButton *language = popup(languageNames, [codes indexOfObject:MGLanguage.current]);
    NSArray<MGToolColor *> *toolColors = MGToolColors();
    NSPopUpButton *icons = popup([toolColors valueForKey:@"title"], [[toolColors valueForKey:@"name"] indexOfObject:[d stringForKey:@"toolbarColor"] ?: @""]);
    for (NSUInteger i = 0; i < toolColors.count; i++) [icons itemAtIndex:i].image = toolColors[i].swatch;
    NSPopUpButton *sort = popup(orders, sorted == MGSortModified && [d boolForKey:@"sortOldest"] ? 1 : (NSInteger)[sorts indexOfObject:@(sorted)]);
    NSPopUpButton *limit = popup(limitNames, [limits indexOfObject:@([d integerForKey:@"speedLimit"])]);
    NSPopUpButton *delay = popup(@[MGDecimal(@"0.2 s"), MGDecimal(@"0.4 s"), MGDecimal(@"0.8 s"), MGDecimal(@"1.5 s")], [delays indexOfObject:@([d integerForKey:@"NSInitialToolTipDelay"])]);
    NSStepper *stepper = [NSStepper new];
    stepper.minValue = 10;
    stepper.maxValue = 20;
    stepper.doubleValue = [d doubleForKey:@"fontSize"];
    NSTextField *size = MGLabel(stepper.stringValue, nil);
    [size takeIntValueFrom:stepper];
    NSSwitch *(^toggle)(NSString *, NSString *) = ^(NSString *name, NSString *key) { return MGToggle(name, [d boolForKey:key]); };
    NSString *hiddenName = L(@"Show hidden files"), *confirmName = L(@"Ask before moving to Trash"), *sizesName = L(@"Calculate folder sizes automatically"), *typingName = L(@"Typing filters the list"), *foldersName = L(@"Folders before files"), *attributesName = L(@"Column with attributes"), *updatesName = L(@"Look for new versions by itself"), *gitName = L(@"Show Git in folders"), *dimName = L(@"Dim files that Git ignores");
    NSSwitch *hidden = toggle(hiddenName, @"showHidden"), *confirm = toggle(confirmName, @"confirmDelete"), *sizes = toggle(sizesName, @"autoSizes"), *typing = toggle(typingName, @"typeToFilter"), *folders = toggle(foldersName, @"foldersFirst"), *attributes = toggle(attributesName, @"attributes"), *updates = toggle(updatesName, @"updates"), *git = toggle(gitName, @"git"), *dim = toggle(dimName, @"gitDim");
    NSButton *(^tick)(NSString *, NSString *) = ^(NSString *title, NSString *key) {
        NSButton *b = [NSButton checkboxWithTitle:title target:nil action:nil];
        b.state = [d boolForKey:key];
        return b;
    };
    NSButton *fromServer = tick(L(@"Author’s server"), @"updateFromServer"), *fromGitHub = tick(@"GitHub", @"updateFromGitHub"), *fromOwn = tick(L(@"Own server"), @"updateFromOwnServer");
    NSTextField *nowhere = MGNote(L(@"No place is selected, so MarGib Files does not look for new versions."));
    nowhere.hidden = fromServer.state || fromGitHub.state || fromOwn.state;
    NSTextField *address = MGField([d stringForKey:@"updateOwnServer"], @"https://", 260), *result = MGNote(@"");
    address.accessibilityLabel = L(@"Own server");
    address.cell.sendsActionOnEndEditing = YES;
    address.cell.scrollable = YES;
    address.enabled = fromOwn.state;
    result.hidden = YES;
    [address setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    __block MGBlock ask;
    MGButton *look = [MGButton title:L(@"Check|button") run:^{ ask(); }];
    look.controlSize = NSControlSizeSmall;
    look.enabled = fromOwn.state;
    NSTextField *placesName = MGLabel([L(@"Look for new versions on:") stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" :：\u00a0"]], nil);
    [placesName setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *placesLine = MGRow(@[placesName, MGSpacer(), fromServer, fromGitHub]), *ownLine = MGRow(@[fromOwn, address, look]), *places = MGColumn(@[placesLine, ownLine, result, nowhere]);
    [placesLine.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
    [ownLine.heightAnchor constraintGreaterThanOrEqualToConstant:32].active = YES;
    for (NSTextField *f in @[result, nowhere]) [f.widthAnchor constraintEqualToAnchor:places.widthAnchor].active = YES;
    places.spacing = 0;
    places.edgeInsets = NSEdgeInsetsMake(0, 0, 4, 0);
    NSPopUpButton *trusted = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    [self fillTrusted:trusted];
    NSPopUpButton *clouds = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:YES];
    [self fillClouds:clouds];
    NSString *recentName = L(@"Remember recent folders");
    NSSwitch *recent = MGToggle(recentName, MGRecent.shared.isOn);
    MGButton *forget = [MGButton title:L(@"Clear") run:^{ [MGRecent.shared clear]; }];
    forget.controlSize = NSControlSizeSmall;
    NSString *booksName = L(@"Remember the place in books");
    NSSwitch *books = MGToggle(booksName, MGBookPlaces.isOn);
    MGButton *forgetBooks = [MGButton title:L(@"Clear") run:^{ [MGBookPlaces forgetAll]; }];
    forgetBooks.controlSize = NSControlSizeSmall;
    forgetBooks.toolTip = L(@"Places and bookmarks in books");
    forgetBooks.accessibilityLabel = [NSString stringWithFormat:@"%@: %@", L(@"Places and bookmarks in books"), L(@"Clear")];
    NSPopUpButton *commander = [NSPopUpButton new];
    [commander addItemsWithTitles:@[@"MarGib Files", L(@"As in Total Commander")]];
    [commander selectItemAtIndex:MGCommanderKeys()];
    MGThemePicker *theme = [MGThemePicker new];
    theme.selected = MGTheme.current.name;
    NSStackView *cards = MGColumn(@[
        MGCard(L(@"Appearance"), @[@[theme], @[L(@"Toolbar icons:"), icons], @[L(@"Language:"), language], @[L(@"Text size:"), MGRow(@[size, stepper])]]),
        MGCard(L(@"File list"), @[@[L(@"Sort new folders by:"), sort], @[foldersName, folders], @[hiddenName, hidden], @[attributesName, attributes], @[sizesName, sizes], @[typingName, typing], @[L(@"Clouds in the sidebar:"), clouds]]),
        MGCard(L(@"Operations"), @[@[confirmName, confirm], @[L(@"Copying speed limit:"), limit], @[L(@"Tooltip delay:"), delay], @[L(@"Keys:"), commander], @[recentName, MGRow(@[forget, recent])], @[booksName, MGRow(@[forgetBooks, books])], @[updatesName, updates], @[places]]),
        MGCard(@"Git", @[@[gitName, git], @[dimName, dim], @[L(@"Trusted repositories:"), trusted]])]);
    enum { Margin = 20, Width = 820 };
    cards.spacing = 16;
    cards.edgeInsets = NSEdgeInsetsMake(Margin, Margin, Margin, Margin);
    for (NSLayoutConstraint *c in cards.constraints) if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == cards) c.constant = -2 * Margin;
    [cards.widthAnchor constraintGreaterThanOrEqualToConstant:Width].active = YES;

    MGSettingsWindow *window = [[MGSettingsWindow alloc] initWithContentRect:NSMakeRect(0, 0, Width, 100) styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                                                                     backing:NSBackingStoreBuffered defer:YES];
    window.releasedWhenClosed = NO;
    window.title = L(@"MarGib Files Settings");
    [window useTheme];
    // Arranging everything is the slowest step here, so it happens before the window has it, and only once.
    const NSSize fits = cards.fittingSize;
    CGFloat room = [window contentRectForFrameRect:(self.window.screen ?: NSScreen.mainScreen).visibleFrame].size.height, wide = fits.width;
    if (fits.height > room) {   // a small screen: the same cards, to be scrolled
        NSScrollView *scroll = [NSScrollView new];
        NSView *page = [MGFlipped new];
        scroll.hasVerticalScroller = YES;
        scroll.drawsBackground = NO;
        page.translatesAutoresizingMaskIntoConstraints = cards.translatesAutoresizingMaskIntoConstraints = NO;
        [page addSubview:cards];
        scroll.documentView = page;
        for (NSView *inside in @[page, cards]) {
            NSView *around = inside == cards ? page : scroll.contentView;
            [NSLayoutConstraint activateConstraints:@[[inside.topAnchor constraintEqualToAnchor:around.topAnchor], [inside.leadingAnchor constraintEqualToAnchor:around.leadingAnchor],
                [inside.trailingAnchor constraintEqualToAnchor:around.trailingAnchor]]];
        }
        [cards.bottomAnchor constraintEqualToAnchor:page.bottomAnchor].active = YES;
        [window setContentSize:NSMakeSize(wide + [NSScroller scrollerWidthForControlSize:NSControlSizeRegular scrollerStyle:NSScroller.preferredScrollerStyle] * (NSScroller.preferredScrollerStyle == NSScrollerStyleLegacy), room)];
        window.contentView = scroll;
    } else {
        [window setContentSize:fits];
        window.contentView = cards;
    }
    __weak MGMain *me = self;
    __weak MGSettingsWindow *shown = window;
    __weak NSView *inside = cards;   // the watcher belongs to the window that they are in
    theme.changed = ^(NSString *name) {
        [MGTheme use:name];
        [me rebuild];
        [shown useTheme];
        MGColorField(address, @"https://", NO);
        result.textColor = nowhere.textColor = MGTheme.quiet;
        Redraw(shown.contentView);
    };
    void (^say)(NSTextField *, NSString *) = ^(NSTextField *note, NSString *text) {   // nil takes it away
        if (text) note.stringValue = text;
        if (note.hidden == !text) return;
        note.hidden = !text;
        NSView *all = inside;
        if (shown.contentView != all) return;   // that one can be scrolled
        NSRect place = shown.frame;
        [all layoutSubtreeIfNeeded];
        [shown setContentSize:all.fittingSize];
        [shown setFrameTopLeftPoint:NSMakePoint(NSMinX(place), NSMaxY(place))];
    };
    __block NSUInteger asked = 0;   // an answer about an address that has changed since then is of no use
    MGFieldWatcher *typed = window.address = [MGFieldWatcher new];
    typed.changed = ^{
        NSString *proper = [MGUpdatePlace proper:address.stringValue], *kept = proper ?: @"";
        if (proper && ![proper isEqualToString:address.stringValue]) address.stringValue = proper;
        if ([kept isEqualToString:[d stringForKey:@"updateOwnServer"] ?: @""]) return;
        asked++;
        [d setObject:kept forKey:@"updateOwnServer"];   // never one with a password in it
        say(result, proper || !address.stringValue.length ? nil : WrongAddress(address.stringValue));
        if (fromOwn.state) [MGUpdate.shared placesChanged];
    };
    address.target = typed;
    address.action = @selector(toggled:);
    ask = ^{
        [shown makeFirstResponder:nil];
        NSString *proper = [MGUpdatePlace proper:address.stringValue];
        if (!proper) { say(result, WrongAddress(address.stringValue)); [shown makeFirstResponder:address]; return; }
        NSUInteger mine = ++asked;
        say(result, L(@"Looking for a new version…"));
        [MGUpdate.shared ask:[MGUpdatePlace own:proper] then:^(MGRelease *newest, BOOL isList) {
            if (mine != asked) return;
            say(result, newest ? [NSString stringWithFormat:L(@"Newest version there: %@"), newest.version] : isList ? L(@"There is no version for this system at this address.") : L(@"No list of versions can be read at this address."));
            NSAccessibilityPostNotificationWithUserInfo(shown, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: result.stringValue });
        }];
    };
    MGFieldWatcher *watcher = window.watcher = [MGFieldWatcher new];
    watcher.changed = ^{
        [size takeIntValueFrom:stepper];
        NSString *code = codes[language.indexOfSelectedItem];
        BOOL letters = [d doubleForKey:@"fontSize"] != stepper.doubleValue, words = ![code isEqualToString:MGLanguage.current];
        BOOL list = [d boolForKey:@"showHidden"] != hidden.state || [d boolForKey:@"autoSizes"] != sizes.state || [d boolForKey:@"foldersFirst"] != folders.state
            || [d boolForKey:@"git"] != git.state || [d boolForKey:@"gitDim"] != dim.state;
        BOOL columns = [d boolForKey:@"attributes"] != attributes.state;
        // Only what the user has changed is saved, so that better start values of a later version reach the rest.
        BOOL (^keep)(NSString *, id) = ^BOOL(NSString *key, id value) {
            if ([[d objectForKey:key] ?: @NO isEqual:value]) return NO;
            [d setObject:value forKey:key];
            return YES;
        };
        keep(@"fontSize", @(stepper.doubleValue));
        BOOL oldest = keep(@"sortOldest", @(sort.indexOfSelectedItem == 1)), order = keep(@"sortKey", sorts[sort.indexOfSelectedItem]) || oldest;
        if (order) { [me.left forgetOrder]; [me.right forgetOrder]; }
        keep(@"toolbarColor", toolColors[icons.indexOfSelectedItem].name);
        [me recolorToolbar];
        if (keep(@"speedLimit", limits[limit.indexOfSelectedItem])) [MGJob limitSpeed:[d doubleForKey:@"speedLimit"]];
        keep(@"NSInitialToolTipDelay", delays[delay.indexOfSelectedItem]);
        [@{ @"showHidden": hidden, @"confirmDelete": confirm, @"updates": updates, @"autoSizes": sizes, @"typeToFilter": typing, @"foldersFirst": folders, @"attributes": attributes, @"git": git, @"gitDim": dim }
            enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSSwitch *s, BOOL *stop) { keep(key, s.state ? @YES : @NO); }];
        BOOL server = keep(@"updateFromServer", fromServer.state ? @YES : @NO), gitHub = keep(@"updateFromGitHub", fromGitHub.state ? @YES : @NO), own = keep(@"updateFromOwnServer", fromOwn.state ? @YES : @NO);
        if (server || gitHub || own) [MGUpdate.shared placesChanged];
        say(nowhere, fromServer.state || fromGitHub.state || fromOwn.state ? nil : nowhere.stringValue);
        if (own) {
            address.enabled = look.enabled = fromOwn.state;
            asked++;
            say(result, nil);
            if (fromOwn.state && !address.stringValue.length) [shown makeFirstResponder:address];
        }
        if (MGRecent.shared.isOn != (recent.state == NSControlStateValueOn)) MGRecent.shared.isOn = recent.state;
        [NSUserDefaults.standardUserDefaults setBool:books.state == NSControlStateValueOn forKey:@"bookPlaces"];
        MGUseCommanderKeys(commander.indexOfSelectedItem == 1);
        if (columns) { [me.left fitColumns]; [me.right fitColumns]; }
        if (words) MGLanguage.current = code;
        if (words || letters) [me rebuild]; else if (list) [me reloadBoth];
        if (words) dispatch_async(dispatch_get_main_queue(), ^{   // the same window in the new language, after this click has ended
            NSRect place = shown.frame;
            [shown close];
            [me settings:nil];
            [me.settingsWindow setFrameTopLeftPoint:NSMakePoint(NSMinX(place), NSMaxY(place))];
        });
    };
    for (NSControl *c in @[language, icons, stepper, sort, limit, delay, hidden, confirm, sizes, typing, folders, attributes, updates, fromServer, fromGitHub, fromOwn, git, dim, recent, books, commander]) {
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
