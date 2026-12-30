#import "MGCopyTo.h"
#import "MGArchiveWork.h"
#import "MGCloud.h"
#import "MGCompleter.h"
#import "MGEditor.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGLook.h"
#import "MGPick.h"
#import "MGServerSpace.h"
#import <stdatomic.h>
#import <sys/stat.h>

#pragma mark - Files that are there already

/// So many are shown; the answer for all of them counts for the rest, too.
enum { MostClashes = 10000 };

static BOOL Mixed(NSArray<MGItem *> *pair) { return pair[0]->isFolder != pair[1]->isFolder; }
static BOOL Newer(MGItem *a, MGItem *b) { return !a->isFolder && !b->isFolder && MGIsOlder(b->modified, a->modified); }

/// The texts of the table. In the background: there can be thousands.
static NSArray<NSArray<NSString *> *> *Rows(NSArray<NSArray<MGItem *> *> *pairs, NSString *folder) {
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:pairs.count];
    NSString *below = [folder isEqualToString:@"/"] ? folder : [folder stringByAppendingString:@"/"];
    for (NSArray<MGItem *> *pair in pairs) @autoreleasepool {
        MGItem *new = pair[0], *old = pair[1];
        NSString *place = old.path;   // "Trip/photo.jpg" for one that is deeper
        NSString *(^facts)(MGItem *, MGItem *) = ^(MGItem *it, MGItem *other) {
            NSString *text = it->isFolder ? L(@"folder") : [NSString stringWithFormat:@"%@  %@", it.modifiedText, it.sizeText];
            if (Newer(it, other)) return [text stringByAppendingFormat:@" · %@", L(@"newer")];
            BOOL same = it == old && !it->isFolder && !other->isFolder && !Newer(other, it);
            return same ? [text stringByAppendingFormat:@" · %@", L(@"same date")] : text;
        };
        NSString *there = Mixed(pair) ? L(@"a file and a folder with the same name") : facts(old, new);
        [rows addObject:@[[place hasPrefix:below] ? [place substringFromIndex:below.length] : new->name, facts(new, old), there]];
    }
    return rows;
}

@interface MGClashes : NSObject
@property NSArray<NSArray<MGItem *> *> *pairs;
@property NSArray<NSArray<NSString *> *> *rows;
@property NSUInteger count;
@property NSString *folder;
/// Whether each file can have an answer of its own.
@property BOOL each, trash;
@property (copy) void (^answered)(MGConflict all, NSDictionary<NSString *, NSNumber *> *each);
@property (copy) MGBlock left;
- (void)askOn:(NSWindow *)window;
@end

@implementation MGClashes {
    NSWindow *_sheet;
    MGGrid *_grid;
    NSStackView *_all;
    NSButton *_older;
    MGButton *_decide, *_go, *_leave;
    NSArray<MGButton *> *_answers;
    NSMutableArray<NSNumber *> *_chosen;   // for each row, once the user decides one by one
    MGClashes *_self;                      // as long as its window is there
}

static NSString *Said(MGConflict c) { return c == MGConflictReplace ? L(@"Replace") : c == MGConflictSkip ? L(@"Skip") : L(@"Keep both"); }

- (NSArray<NSString *> *)row:(NSUInteger)i { return [_rows[i] arrayByAddingObject:[Said(_chosen[i].integerValue) stringByAppendingString:@"  ▾"]]; }

- (MGGrid *)gridWithColumns:(NSArray<NSString *> *)titles widths:(NSArray<NSNumber *> *)widths {
    __weak MGClashes *me = self;
    MGGrid *grid = [[MGGrid alloc] initWithColumns:titles widths:widths checkable:NO];
    NSArray<NSArray<MGItem *> *> *pairs = _pairs;
    grid.icon = ^(NSInteger row) { return MGIconFor(pairs[row][0]); };
    grid.color = ^NSColor *(NSInteger row, NSUInteger column) {
        if (column != 1 && column != 2) return nil;
        return Newer(pairs[row][column - 1], pairs[row][2 - column]) ? [MGTheme.current ink:MGTheme.current.good] : nil;
    };
    grid.keyed = ^BOOL(NSEvent *event) { return [me key:event]; };
    return grid;
}

- (void)askOn:(NSWindow *)window {
    __weak MGClashes *me = self;
    _self = self;
    _grid = [self gridWithColumns:@[L(@"Name"), L(@"Arriving"), L(@"Already there")] widths:@[@190, @220, @280]];
    _grid.rows = _rows;
    [_grid fitRows];
    _older = MGCheckbox(L(@"Replace only files that are older"), NO);
    _decide = [MGButton title:L(@"Decide one by one") run:^{ [me decide]; }];
    BOOL more = _count > _pairs.count;
    _decide.enabled = !more;
    _decide.hidden = !_each;
    MGServerSpace *there = [MGServerSpace at:_folder], *server = there ?: [MGServerSpace at:_pairs.firstObject[0].path];
    NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObject:_grid];
    if (more) {
        [views addObject:MGNote([NSString stringWithFormat:L(@"and %@ more"), MGFormatCount(_count - _pairs.count)])];
        _decide.toolTip = [NSString stringWithFormat:L(@"Only the first %@ are shown."), MGFormatCount(_pairs.count)];
    }
    [views addObject:MGRow(@[_older, MGSpacer(), _decide])];
    if (server && !server.server.exactDates) {
        _older.enabled = NO;
        [views addObject:MGNote(L(@"This server does not tell exact times, so nobody can say which file is older."))];
    }
    [views addObject:MGNote(there ? L(@"A server has no Trash: what is replaced there cannot be brought back.") : [MGArchiveSpace at:_folder] ? L(@"⌘Z brings replaced files back as long as the archive is open.") : _trash ? L(@"Replaced files go to the Trash, and ⌘Z brings them back.") : L(@"One of the disks has no Trash. Replaced files are deleted for good."))];
    _all = MGColumn(views);
    MGButton *(^answer)(MGConflict) = ^(MGConflict c) { return [MGButton title:c == MGConflictSkip ? L(@"Skip these") : Said(c) run:^{ [me answer:c]; }]; };
    _answers = @[answer(MGConflictKeepBoth), answer(MGConflictReplace), answer(MGConflictSkip)];
    _leave = [MGButton title:L(@"Cancel") run:^{ [me leave]; }];
    _go = [MGButton title:L(@"Continue") run:^{ [me go]; }];
    _sheet = MGSheet(window, @"doc.on.doc", [NSString stringWithFormat:L(@"Files that already exist: %@"), MGFormatCount(_count)], _all,
                     NSMakeSize(MIN(820, window.frame.size.width - 20), 0), @[_answers[0], _answers[1], _answers[2], _leave]);
}

- (void)close { MGEndSheet(_sheet); _self = nil; }
- (void)leave { MGBlock left = _left; [self close]; if (left) left(); }
- (void)answer:(MGConflict)c {
    if (c == MGConflictReplace && _older.state) c = MGConflictReplaceOlder;
    __typeof__(_answered) answered = _answered;
    [self close];
    answered(c, nil);
}
- (void)go {
    NSMutableDictionary *each = [NSMutableDictionary dictionaryWithCapacity:_pairs.count];
    for (NSUInteger i = 0; i < _pairs.count; i++) each[[MGCopyOrder keyOf:_pairs[i][1].path]] = _chosen[i];
    __typeof__(_answered) answered = _answered;
    [self close];
    answered(MGConflictKeepBoth, each);
}

#pragma mark One by one

- (void)decide {
    if (_chosen || !_decide.enabled) return;
    _chosen = [NSMutableArray arrayWithCapacity:_pairs.count];
    // What is newer, or as old, is worth a second look and stays.
    for (NSArray<MGItem *> *pair in _pairs) [_chosen addObject:@(!Mixed(pair) && Newer(pair[0], pair[1]) ? MGConflictReplace : MGConflictKeepBoth)];
    __weak MGClashes *me = self;
    MGGrid *grid = [self gridWithColumns:@[L(@"Name"), L(@"Arriving"), L(@"Already there"), L(@"What to do")] widths:@[@170, @200, @230, @120]];
    grid.table.allowsMultipleSelection = YES;
    grid.table.accessibilityLabel = _grid.table.accessibilityLabel;
    grid.opened = ^(NSInteger row) { [me go]; };
    grid.looked = ^(NSInteger row) { [me change]; };
    grid.clicked = ^(NSInteger row, NSInteger column) { if (column == 3) [me offer:row]; };
    [_grid removeFromSuperview];
    [_all insertArrangedSubview:grid atIndex:0];
    [grid.widthAnchor constraintEqualToAnchor:_all.widthAnchor].active = YES;
    _grid = grid;
    [self fill];
    [grid fitRows];
    _older.superview.hidden = YES;
    // The same row of buttons, with the ones that are needed now.
    NSStackView *bar = (NSStackView *)_leave.superview;
    for (MGButton *b in _answers) { b.keyEquivalent = @""; b.hidden = YES; }
    [bar addArrangedSubview:_go];
    _go.bezelColor = _answers[0].bezelColor;
    _go.keyEquivalent = @"\r";
    [_grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [_sheet makeFirstResponder:_grid.table];
}

- (void)fill {
    NSIndexSet *selected = _grid.table.selectedRowIndexes.copy;
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:_rows.count];
    for (NSUInteger i = 0; i < _rows.count; i++) [rows addObject:[self row:i]];
    _grid.rows = rows;
    [_grid.table selectRowIndexes:selected byExtendingSelection:NO];
}

- (void)set:(MGConflict)c on:(NSIndexSet *)rows {
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { self->_chosen[i] = @(c == MGConflictReplace && Mixed(self->_pairs[i]) ? MGConflictKeepBoth : c); }];
    [self fill];
}

/// The next answer, for all selected rows the same.
- (void)change {
    NSIndexSet *rows = _grid.table.selectedRowIndexes;
    if (!rows.count) return;
    BOOL file = NO;
    for (NSUInteger i = rows.firstIndex; i != NSNotFound; i = [rows indexGreaterThanIndex:i]) file |= !Mixed(_pairs[i]);
    MGConflict now = _chosen[rows.firstIndex].integerValue;
    [self set:now == MGConflictReplace ? MGConflictKeepBoth : now == MGConflictKeepBoth ? MGConflictSkip : file ? MGConflictReplace : MGConflictKeepBoth on:rows];
}

- (void)offer:(NSInteger)row {
    if (![_grid.table.selectedRowIndexes containsIndex:row]) [_grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    NSMenu *menu = [NSMenu new];
    for (NSNumber *c in Mixed(_pairs[row]) ? @[@(MGConflictKeepBoth), @(MGConflictSkip)] : @[@(MGConflictReplace), @(MGConflictKeepBoth), @(MGConflictSkip)]) {
        NSMenuItem *item = [menu addItemWithTitle:Said(c.integerValue) action:@selector(chose:) keyEquivalent:@""];
        item.target = self;
        item.tag = c.integerValue;
        item.state = [_chosen[row] isEqual:c];
    }
    NSRect cell = [_grid.table frameOfCellAtColumn:_grid.table.numberOfColumns - 1 row:row];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(NSMinX(cell), NSMaxY(cell) + 2) inView:_grid.table];
}
- (void)chose:(NSMenuItem *)item { [self set:item.tag on:_grid.table.selectedRowIndexes]; }

/// F3 shows both files.
- (BOOL)key:(NSEvent *)event {
    NSInteger row = _grid.table.selectedRow;
    if (!event.charactersIgnoringModifiers.length || [event.charactersIgnoringModifiers characterAtIndex:0] != NSF3FunctionKey || row < 0) return NO;
    [(MGMain *)NSApp.delegate showBoth:_pairs[row]];
    return YES;
}
@end

#pragma mark - The window "Copy To…"

/// The ending of a file mostly stays, so it is not selected with the name.
@interface MGNameField : NSTextField
@property BOOL folder;
@end
@implementation MGNameField
- (BOOL)becomeFirstResponder {
    if (![super becomeFirstResponder]) return NO;
    NSString *stem = self.stringValue.stringByDeletingPathExtension;
    if (!self.folder && stem.length) self.currentEditor.selectedRange = NSMakeRange(0, stem.length);
    return YES;
}
@end

@interface MGCopySheet : NSObject
@property (weak) MGMain *app;
@property NSArray<MGItem *> *items;
@property BOOL moving;
- (void)open;
@end

@implementation MGCopySheet {
    NSString *_base;
    NSWindow *_sheet;
    NSTextField *_where, *_name, *_about, *_naming, *_first, *_rest;
    NSComboBox *_only;
    NSSegmentedControl *_exists;
    NSButton *_move;
    MGButton *_go;
    MGCompleter *_completer;
    NSUInteger _turn;
    BOOL _pressed, _bad;     // Return came before the disk had answered; something has to be put right
    MGCopySheet *_self;
}

/// How a place is written in the field.
static NSString *Written(NSString *path) {
    id<MGSpace> space = [MGSpaces of:path];
    NSString *text = space ? [(id)space addressOf:path] : path.stringByAbbreviatingWithTildeInPath;
    return [text hasSuffix:@"/"] ? text : [text stringByAppendingString:@"/"];
}

- (void)open {
    __weak MGCopySheet *me = self;
    MGMain *app = self.app;
    _self = self;
    _base = app.active.path;
    MGPanel *other = app.other;
    BOOL real = !other.place.found && ![[MGSpaces of:other.path] refuses:MGNeedWrite];
    _where = MGField(Written(real ? other.path : [MGSpaces of:_base] ? NSHomeDirectory() : _base), nil, 520);
    _completer = [[MGCompleter alloc] initWithField:_where];
    _completer.waits = YES;
    _completer.base = ^NSString *{ MGCopySheet *s = me; return s ? s->_base : nil; };
    _completer.changed = ^{ [me check]; };
    BOOL one = _items.count == 1;
    _name = one ? [MGNameField new] : MGField(@"", L(@"for example: Summer [C]"), 250);
    if (one) {
        _name.stringValue = _items[0]->name;
        ((MGNameField *)_name).folder = _items[0]->isFolder;
        [_name.widthAnchor constraintGreaterThanOrEqualToConstant:250].active = YES;
    }
    for (NSTextField *f in @[_where, _name]) f.delegate = (id)self;
    _only = MGPatternBox(@"", 250, ^{ [me check]; });
    _about = MGNote(@" ");
    _naming = MGNote(@" ");
    _first = MGLabel(@" ", nil);
    _rest = MGLabel(@" ", MGTheme.quiet);
    _exists = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Ask|existing file"), L(@"Replace older"), L(@"Keep both"), L(@"Skip")] trackingMode:NSSegmentSwitchTrackingSelectOne target:nil action:nil];
    _exists.selectedSegment = 0;
    _move = MGCheckbox(L(@"Move instead of copying"), _moving);
    _move.target = self;
    _move.action = @selector(title:);
    NSString *still = [[MGSpaces of:_base] refuses:MGNeedMove];
    if (still) { _move.enabled = NO; _move.state = NO; _move.toolTip = still; }
    NSStackView *place = MGNamed(L(@"Where to"), _where), *pair = MGRow(@[MGNamed(one ? L(@"New name") : L(@"New name (optional)"), _name), MGNamed(L(@"Only files"), _only)]);
    pair.distribution = NSStackViewDistributionFillEqually;
    pair.spacing = 14;
    pair.alignment = NSLayoutAttributeTop;
    NSStackView *result = MGColumn(@[_first, _rest]);
    result.spacing = 2;
    NSStackView *exists = MGNamed(L(@"When a file already exists"), _exists), *outcome = MGNamed(L(@"Result"), result);
    NSStackView *all = MGColumn(@[place, _about, pair, _naming, exists, outcome, _move]);
    for (NSView *v in @[exists, outcome]) [all setCustomSpacing:16 afterView:v];
    [all setCustomSpacing:4 afterView:place];
    [all setCustomSpacing:4 afterView:pair];
    _go = [MGButton title:L(@"Copy") run:^{ [me press]; }];
    _sheet = MGSheet(app.window, @"doc.on.doc", MGDescribe([_items valueForKey:@"path"]), all, NSMakeSize(580, 0), @[_go, [MGButton title:L(@"Cancel") run:^{ [me close]; }]]);
    [self title:nil];
    [self check];
    [_sheet makeFirstResponder:_where];
    [_where selectText:nil];
}

- (void)close { _turn++; [_completer close]; MGEndSheet(_sheet); _self = nil; }

- (void)title:(id)sender {
    _go.title = _move.state ? L(@"Move") : L(@"Copy");
    NSString *title = [NSString stringWithFormat:@"%@ %@", _move.state ? L(@"Move:") : L(@"Copy:"), MGDescribe([_items valueForKey:@"path"])];
    _sheet.title = title;
    for (NSView *v in ((NSStackView *)_sheet.contentView).arrangedSubviews.firstObject.subviews) if ([v isKindOfClass:NSTextField.class]) ((NSTextField *)v).stringValue = title;
    if (sender) [self check];
}

- (void)controlTextDidChange:(NSNotification *)n {
    if (n.object == _where) [_completer typed];
    [self check];
}
- (void)controlTextDidEndEditing:(NSNotification *)n { if (n.object == _where) [_completer close]; }
- (BOOL)control:(NSControl *)control textView:(NSTextView *)view doCommandBySelector:(SEL)command { return control == _where && [_completer command:command]; }

/// What is typed, as an order; nil with a reason when it cannot be carried out.
- (MGCopyOrder *)order:(NSString **)why naming:(NSString **)naming {
    NSString *folder = [MGCompleter pathOf:_where.stringValue from:_base];
    if (!folder || !_where.stringValue.length) { *why = folder ? @"" : L(@"not a folder"); return nil; }
    while (folder.length > 1 && [folder hasSuffix:@"/"]) folder = [folder substringToIndex:folder.length - 1];
    *why = [[MGSpaces of:folder] refuses:MGNeedWrite];
    if (*why) return nil;
    MGPattern *only = [MGPattern of:_only.stringValue part:NO];
    if (only.mistake) { *naming = [NSString stringWithFormat:L(@"I do not understand: %@"), only.mistake]; return nil; }
    NSArray<MGItem *> *items = _items;
    if (!only.isEmpty) {   // numbers count what fits, files first
        NSMutableArray *files = [NSMutableArray array], *folders = [NSMutableArray array];
        for (MGItem *it in items) { if (it->isFolder) [folders addObject:it]; else if ([only fits:it]) [files addObject:it]; }
        items = [files arrayByAddingObjectsFromArray:folders];
        if (!items.count) { *naming = L(@"No file fits the pattern"); return nil; }
    }
    MGCopyOrder *order = [MGCopyOrder paths:[items valueForKey:@"path"] to:folder move:_move.state];
    if (!only.isEmpty) order.only = only;
    NSString *text = [_name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    NSMutableArray<NSString *> *own = [NSMutableArray array];
    NSMutableIndexSet *folders = [NSMutableIndexSet indexSet];
    for (MGItem *it in items) { if (it->isFolder) [folders addIndex:own.count]; [own addObject:it->name]; }
    if (!text.length && _items.count == 1) { *naming = L(@"Invalid name."); return nil; }
    if (!text.length || (_items.count == 1 && [text isEqualToString:own[0]])) return order;
    if (items.count == 1 && _items.count > 1 && ([text containsString:@"[C]"] || [text containsString:@"[N]"])) {
        // One of several is left: its ending stays all the same.
        order.names = @[[MGNewNames from:text names:@[own[0], own[0]] folders:folders].firstObject];
        return order;
    }
    order.names = [MGNewNames from:text names:own folders:folders];
    if (!order.names) { *naming = L(@"Add [C] so that the names differ"); return nil; }
    NSMutableSet *seen = [NSMutableSet set];
    for (NSString *n in order.names) {
        NSError *e = [MGFileOps validateName:n];
        if (e) { *naming = e.localizedDescription; return nil; }
        [seen addObject:[MGCopyOrder keyOf:n].lowercaseString];
    }
    if (seen.count < order.names.count) { *naming = L(@"Add [C] so that the names differ"); return nil; }
    return order;
}

- (void)say:(NSString *)about naming:(NSString *)naming bad:(BOOL)bad {
    NSColor *red = [MGTheme.current ink:MGTheme.current.bad];
    _about.stringValue = about.length ? about : @" ";
    _about.textColor = bad && about.length ? red : MGTheme.quiet;
    _naming.stringValue = naming.length ? naming : @" ";
    _naming.textColor = red;
    _bad = bad;
    _go.enabled = !bad;
}

/// Everything that a disk or a server has to say comes later, and the newest text counts.
- (void)check {
    if (!_sheet) return;
    NSUInteger turn = ++_turn;
    NSString *why, *naming;
    MGCopyOrder *order = [self order:&why naming:&naming];
    if (!order) {
        [self say:why naming:naming bad:YES];
        _first.stringValue = _rest.stringValue = @" ";
        _pressed = NO;
        return;
    }
    [self say:_about.textColor == MGTheme.quiet ? _about.stringValue : nil naming:nil bad:NO];
    NSString *folder = order.folder;
    MGServerSpace *server = [MGServerSpace at:folder];
    BOOL dates = (!server || server.server.exactDates) && (![MGServerSpace at:_base] || [MGServerSpace at:_base].server.exactDates);
    [_exists setEnabled:dates forSegment:1];
    [_exists setToolTip:dates ? nil : L(@"This server does not tell exact times, so nobody can say which file is older.") forSegment:1];
    if (!dates && _exists.selectedSegment == 1) _exists.selectedSegment = 0;
    NSUInteger last = order.paths.count - 1;
    _first.stringValue = order.names || _items.count == 1 ? [NSString stringWithFormat:@"%@ → %@", order.paths[0].lastPathComponent, [order nameAt:0]] : order.paths[0].lastPathComponent;
    __block NSString *text, *bad, *badName;
    __block int64_t free = -1, shown = -1;   // macOS can make more room than the panel says is free
    __block BOOL oneDisk = NO;
    __weak MGCopySheet *me = self;
    MGBackground(^{
        BOOL there = NO, file = NO;
        if (server) {
            MGItem *it = [folder isEqualToString:server.key] || folder.length <= server.key.length + 1 ? nil : [server.server itemAt:[server inside:folder] error:nil];
            there = it ? it->isFolder : folder.length <= server.key.length + 1;
            file = it && !it->isFolder;
            free = shown = [server freeAt:there ? folder : server.key];
        } else {
            NSString *standing = [MGCopyOrder standing:folder];
            there = [standing isEqualToString:folder] && [MGFileOps isFolder:folder];
            file = ![MGFileOps isFolder:standing];
            NSNumber *room, *now;
            NSURL *url = [NSURL fileURLWithPath:standing];
            [url getResourceValue:&room forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
            [url getResourceValue:&now forKey:NSURLVolumeAvailableCapacityKey error:nil];
            if (now) { free = MAX(room.longLongValue, now.longLongValue); shown = now.longLongValue; }
            struct stat st, to;
            oneDisk = !lstat(order.paths[0].fileSystemRepresentation, &st) && !stat(standing.fileSystemRepresentation, &to) && st.st_dev == to.st_dev;   // nothing is needed
            for (NSString *p in order.paths) if (!lstat(p.fileSystemRepresentation, &st) && S_ISDIR(st.st_mode) && [MGFileOps isFolder:standing inside:p]) bad = [NSString stringWithFormat:L(@"%@: cannot copy a folder into itself"), p.lastPathComponent];
        }
        if (file) bad = L(@"This is a file, not a folder.");
        for (NSUInteger i = 0; !badName && i <= last; i++) badName = [MGCopyOrder problemWith:[order nameAt:i] in:folder].localizedDescription;
        if (!there && !bad) text = [NSString stringWithFormat:L(@"The folder “%@” will be created"), folder.lastPathComponent];
    }, ^{
        MGCopySheet *s = me;
        if (!s || turn != s->_turn) return;
        [s say:bad ?: text naming:badName bad:bad || badName];
        if (s->_bad) { s->_pressed = NO; return; }
        if (s->_pressed) { [s start:order]; return; }
        __block NSUInteger files = 0;
        __block int64_t bytes = 0;
        __block BOOL whole = NO;
        MGBackground(^{ NSUInteger f; int64_t b; whole = [order count:&f bytes:&b cancelled:^BOOL { MGCopySheet *n = me; return !n || n->_turn != turn; }]; files = f; bytes = b; }, ^{
            MGCopySheet *n = me;
            if (!n || turn != n->_turn || !whole) return;
            NSMutableArray *facts = [NSMutableArray array];
            if (last) [facts addObject:[NSString stringWithFormat:L(@"and %@ more"), MGFormatCount(last)]];
            [facts addObject:[NSString stringWithFormat:L(@"files: %@, %@"), MGFormatCount(files), MGFormatBytes(bytes)]];
            if (shown >= 0) [facts addObject:[NSString stringWithFormat:L(@"Free %@"), MGFormatBytes(shown)]];
            n->_rest.stringValue = [facts componentsJoinedByString:@"  ·  "];
            if (order.only && !files) { [n say:bad ?: text naming:L(@"No file fits the pattern") bad:YES]; return; }
            if (!oneDisk && free >= 0 && bytes > free) [n say:[NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(bytes), MGFormatBytes(free)] naming:nil bad:YES];
        });
    });
}

- (void)press {
    [_completer close];
    _pressed = YES;
    [self check];
}

- (void)start:(MGCopyOrder *)order {
    MGMain *app = self.app;
    MGConflict answers[] = { MGConflictAsk, MGConflictReplaceOlder, MGConflictKeepBoth, MGConflictSkip }, answer = answers[_exists.selectedSegment];
    if (order.only) MGKeepPattern(_only.stringValue);
    [self close];
    [app.active noteSelection];
    [app carry:order answer:answer on:app.window done:nil];
}
@end

#pragma mark - Commands

@implementation MGMain (CopyTo)

- (void)openCopySheet:(BOOL)move {
    MGPanel *panel = self.active;
    NSArray<MGItem *> *items = panel.targets;
    if (!items.count) { [self toast:L(@"Select a file or folder first.")]; return; }
    if (panel.place.space && ![MGSpaces canCopy:panel.path]) { [self toast:[panel.place.space refuses:MGNeedCopy] ?: L(@"Copy through a local folder.")]; return; }
    if (move && ![self allows:MGNeedMove]) return;
    MGCopySheet *sheet = [MGCopySheet new];
    sheet.app = self;
    sheet.items = items;
    sheet.moving = move;
    [sheet open];
}
- (void)copyTo:(id)sender { [self openCopySheet:NO]; }
- (void)moveTo:(id)sender { [self openCopySheet:YES]; }

- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move { [self transfer:paths to:folder move:move on:self.window done:nil]; }
- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move on:(NSWindow *)window done:(void (^)(MGJob *))done {
    if (paths.count) [self carry:[MGCopyOrder paths:paths to:folder move:move] answer:MGConflictAsk on:window done:done];
}

- (void)carry:(MGCopyOrder *)order answer:(MGConflict)answer on:(NSWindow *)window done:(void (^)(MGJob *))done {
    NSArray<NSString *> *paths = order.paths;
    // On one disk a folder only gets another name. Otherwise, what is in it is copied and then deleted there.
    struct stat from, to;
    NSString *beware = order.move ? MGBeware(paths) : @"";
    BOOL renamed = beware.length && !lstat(paths[0].fileSystemRepresentation, &from) && !stat(order.folder.fileSystemRepresentation, &to) && from.st_dev == to.st_dev && ![MGTransfer conflictsOf:paths in:order.folder].count;
    if (![self takes:paths into:order.folder]) { if (done) done(nil); return; }
    MGBlock go = ^{ [self trust:paths then:^{ [self lookFor:order answer:answer on:window done:done]; }]; };
    if (!beware.length || renamed) { go(); return; }
    MGAsk(window, [NSString stringWithFormat:L(@"Move: %@?"), MGDescribe(paths)], [beware stringByAppendingString:MGNamesOf(paths)], @[L(@"Move"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) go(); else if (done) done(nil); });
}

/// Nothing changes on the disk before all names have been looked at.
- (void)lookFor:(MGCopyOrder *)order answer:(MGConflict)answer on:(NSWindow *)window done:(void (^)(MGJob *))done {
    MGBlock stop = ^{ if (done) done(nil); };
    NSString *folder = order.folder;
    BOOL server = [MGServerSpace at:folder] != nil;
    MGCloud *cloud = [MGClouds.shared cloudOf:folder];
    __block NSArray<NSArray<MGItem *> *> *pairs;
    __block NSArray<NSArray<NSString *> *> *rows;
    __block NSError *error;
    __block int64_t needed = 0;
    __block BOOL over = NO, trash = YES;
    __block atomic_bool givenUp = NO;
    __block NSWindow *waiting;
    // Mostly over at once. Only a look that takes long needs a window.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
        if (over) return;
        NSProgressIndicator *wheel = [NSProgressIndicator new];
        wheel.indeterminate = YES;
        [wheel startAnimation:nil];
        waiting = MGSheet(window, @"doc.on.doc", L(@"Looking for files with the same names…"), MGColumn(@[wheel]), NSMakeSize(420, 0), @[[MGButton title:L(@"Cancel") run:^{ givenUp = YES; }]]);
    });
    MGBackground(^{
        BOOL (^cancelled)(void) = ^BOOL { return givenUp; };
        if (cloud && cloud.free >= 0 && !server && [MGClouds.shared cloudOf:order.paths[0]] != cloud) {
            CFAbsoluteTime late = CFAbsoluteTimeGetCurrent() + 2;   // only a hint, and not worth more
            NSUInteger files;
            int64_t bytes;
            if ([order count:&files bytes:&bytes cancelled:^BOOL { return givenUp || CFAbsoluteTimeGetCurrent() > late; }]) needed = bytes;
        }
        NSError *e;
        pairs = [order clashes:MostClashes cancelled:cancelled error:&e];
        error = e;
        if (!pairs.count || answer != MGConflictAsk) return;
        rows = Rows(pairs, folder);
        trash = server || [MGArchiveSpace at:folder] || [MGFileOps hasTrash:folder];
    }, ^{
        over = YES;
        if (waiting) MGEndSheet(waiting);
        if (!pairs || givenUp) { if (!givenUp && !MGIsCancelled(error)) MGShowError(window, error); stop(); return; }
        void (^start)(MGConflict, NSDictionary *) = ^(MGConflict all, NSDictionary *each) {
            order.conflict = all;
            order.answers = each;
            [self startOrder:order done:done];
        };
        MGBlock ask = ^{
            if (!pairs.count || answer != MGConflictAsk) { start(answer == MGConflictAsk ? MGConflictKeepBoth : answer, nil); return; }
            MGClashes *c = [MGClashes new];
            c.pairs = pairs; c.rows = rows; c.count = order.count; c.folder = folder; c.each = YES; c.trash = trash;
            c.answered = start;
            c.left = stop;
            [c askOn:window];
        };
        if (!cloud || cloud.free < 0 || needed <= cloud.free) { ask(); return; }
        MGAsk(window, [NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(needed), MGFormatBytes(cloud.free)], cloud.title, @[order.move ? L(@"Move") : L(@"Copy"), L(@"Cancel")], YES, ^(NSInteger i) { if (i) stop(); else ask(); });
    });
}

- (void)startOrder:(MGCopyOrder *)order done:(void (^)(MGJob *))done {
    [self.queue add:[order start:^(MGJob *job) {
        [self finished:job of:order.paths to:order.folder];
        NSArray<NSString *> *late = order.late;
        if (late.count) {
            NSString *names = [[late subarrayWithRange:NSMakeRange(0, MIN(late.count, 3u))] componentsJoinedByString:@", "];
            if (late.count > 3) names = [names stringByAppendingFormat:@" %@", [NSString stringWithFormat:L(@"and %@ more"), MGFormatCount(late.count - 3)]];
            [self toast:[NSString stringWithFormat:L(@"Kept both, because they appeared in the meantime: %@"), names]];
        }
        if (done) done(job);
    }]];
}

- (void)askAbout:(NSArray<NSArray<MGItem *> *> *)pairs in:(NSString *)folder then:(void (^)(MGConflict))start {
    MGClashes *c = [MGClashes new];
    c.pairs = pairs.count > MostClashes ? [pairs subarrayWithRange:NSMakeRange(0, MostClashes)] : pairs;
    c.rows = Rows(c.pairs, folder);
    c.count = pairs.count;
    c.folder = folder;
    c.trash = [MGFileOps hasTrash:folder];
    c.answered = ^(MGConflict all, NSDictionary *each) { start(all); };
    [c askOn:self.window];
}

/// The new file and the old one: pictures and films as an album of two, texts with their differences.
- (void)showBoth:(NSArray<MGItem *> *)pair {
    MGItem *new = pair[0], *old = pair[1];
    if (new->isFolder || old->isFolder) return;
    if ([MGLook shows:new] && [MGLook shows:old]) { [MGLook open:new among:pair chosen:pair from:nil]; return; }
    if ([MGEditor reads:new] && [MGEditor reads:old]) { [self compare:new with:old]; return; }
    [self preview:new];
}
@end
