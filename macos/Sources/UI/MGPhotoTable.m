#import "MGPhotoTable.h"
#import "MGDirectory.h"
#import "MGLocalization.h"

@interface MGPhotoList : NSTableView
@end

@interface MGPhotoTable () <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
- (void)look;
- (void)checkAll;
@end

@implementation MGPhotoList
- (void)keyDown:(NSEvent *)e { if ([e.charactersIgnoringModifiers isEqualToString:@" "]) [(MGPhotoTable *)self.delegate look]; else [super keyDown:e]; }
- (void)selectAll:(id)sender { [(MGPhotoTable *)self.delegate checkAll]; }
@end

@implementation MGPhotoTable {
    MGAlbum *_album;
    MGTarget *_target;
    time_t _from, _to;
    NSMutableData *_shown;   // numbers of units
    NSUInteger _count;
    NSSearchField *_search;
    NSButton *_photos, *_films, *_without;
    NSPopUpButton *_sizes, *_folders;
    NSTextField *_note;
}

- (instancetype)initWithDates:(NSView *)dates {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    self.orientation = NSUserInterfaceLayoutOrientationVertical;
    self.alignment = NSLayoutAttributeLeading;
    self.spacing = 8;
    _shown = [NSMutableData data];
    _chosen = [NSMutableIndexSet indexSet];
    _from = LONG_MIN;
    _to = LONG_MAX;
    _search = [NSSearchField new];
    _search.placeholderString = _search.accessibilityLabel = L(@"Search in names");
    _search.sendsSearchStringImmediately = YES;
    _search.target = self;
    _search.action = @selector(filter:);
    [_search setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_search.widthAnchor constraintGreaterThanOrEqualToConstant:120].active = YES;
    NSButton *(^toggle)(NSString *) = ^(NSString *title) {
        NSButton *b = [NSButton buttonWithTitle:title target:self action:@selector(filter:)];
        [b setButtonType:NSButtonTypePushOnPushOff];
        [b setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        return b;
    };
    _photos = toggle(L(@"Photos"));
    _films = toggle(L(@"Videos"));
    _without = toggle(L(@"Without a copy"));
    _sizes = [NSPopUpButton new];
    int64_t least[] = { -1, 100LL << 20, 1LL << 30, 4LL << 30 };
    for (int i = 0; i < 4; i++) {
        [_sizes addItemWithTitle:i ? [@"> " stringByAppendingString:MGFormatSpace(least[i], 0)] : L(@"Any size")];
        _sizes.lastItem.representedObject = @(least[i]);
    }
    _folders = [NSPopUpButton new];
    _sizes.accessibilityLabel = L(@"Size");
    _folders.accessibilityLabel = L(@"Folder");
    for (NSPopUpButton *p in @[_sizes, _folders]) { p.target = self; p.action = @selector(filter:); }

    _table = [MGPhotoList new];
    NSArray *columns = @[@[@"check", @"", @22], @[@"name", L(@"Name"), @190], @[@"folder", L(@"Folder"), @100], @[@"date", L(@"Taken"), @122], @[@"size", L(@"Size"), @74], @[@"copy", L(@"Copy|noun"), @96]];
    for (NSArray *c in columns) {
        NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:c[0]];
        column.title = c[1];
        column.width = MAX([c[2] doubleValue], [c[1] length] ? MGTitleWidth(column) : 0);
        if (![c[1] length]) column.minWidth = column.maxWidth = column.width;
        else {
            column.minWidth = MIN(column.width, 100);
            column.sortDescriptorPrototype = [NSSortDescriptor sortDescriptorWithKey:c[0] ascending:![@[@"size", @"date"] containsObject:c[0]]];
        }
        if ([c[0] isEqualToString:@"size"]) column.headerCell.alignment = NSTextAlignmentRight;
        [_table addTableColumn:column];
    }
    _table.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"size" ascending:NO]];
    _table.style = NSTableViewStyleFullWidth;
    _table.rowHeight = 17;
    _table.intercellSpacing = NSMakeSize(12, 9);
    _table.usesAlternatingRowBackgroundColors = !MGTheme.current.surface;
    _table.columnAutoresizingStyle = NSTableViewFirstColumnOnlyAutoresizingStyle;
    _table.allowsMultipleSelection = YES;
    _table.dataSource = self;
    _table.delegate = self;
    _table.accessibilityLabel = L(@"All files");
    if (MGTheme.current.surface) _table.backgroundColor = MGTheme.current.surface;
    NSScrollView *scroll = [NSScrollView new];
    scroll.documentView = _table;
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSLineBorder;
    [scroll.heightAnchor constraintGreaterThanOrEqualToConstant:230].active = YES;
    [scroll setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _note = MGNote(@" ");
    NSStackView *lists = MGRow(@[_sizes, dates, _folders]);
    lists.distribution = NSStackViewDistributionFillEqually;
    for (NSView *v in @[MGRow(@[_search, _photos, _films, _without]), lists, scroll, _note]) {
        [self addArrangedSubview:v];
        [v.widthAnchor constraintEqualToAnchor:self.widthAnchor].active = YES;
    }
    return self;
}

- (void)setChosen:(NSMutableIndexSet *)chosen { _chosen = chosen; [_table reloadData]; [self tell]; }

- (void)show:(MGAlbum *)album target:(MGTarget *)target from:(time_t)from to:(time_t)to {
    if (album != _album) {
        [_folders removeAllItems];
        [_folders addItemWithTitle:L(@"All folders")];
        for (MGPhoneFolder *f in album.folders) [_folders.menu addItemWithTitle:f.title action:nil keyEquivalent:@""].toolTip = f.path;   // two may have one name
    }
    _album = album;
    _target = target;
    _from = from;
    _to = to;
    [self filter:nil];
}

#pragma mark Which ones, and in what order

- (const uint32_t *)members:(uint32_t)unit { return _album->members + _album->units[unit].first; }
- (MGPhoto *)firstOf:(uint32_t)unit { return _album.photos[[self members:unit][0]]; }

/// 0: nothing of it has a copy, or not all. 1: checked. 2: copied. 3: on another disk.
- (int)copyOf:(uint32_t)unit {
    const uint8_t *marks = _target.marks;
    if (!marks) return 0;
    int all = 0;
    for (uint32_t k = 0; k < _album->units[unit].count; k++) {
        uint32_t i = [self members:unit][k];
        if (!marks[i]) return 0;
        all = MAX(all, marks[i] == 2 ? 3 : [_target.checked containsIndex:i] ? 1 : 2);
    }
    return all;
}

- (void)filter:(id)sender {
    NSString *text = _search.stringValue;
    BOOL anyKind = _photos.state == _films.state, films = _films.state;
    int64_t least = [_sizes.selectedItem.representedObject longLongValue];
    NSInteger folder = _folders.indexOfSelectedItem - 1;
    BOOL anyDate = _from == LONG_MIN && _to == LONG_MAX;
    NSMutableIndexSet *selected = [NSMutableIndexSet indexSet];
    const uint32_t *old = _shown.bytes;
    [_table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *stop) { [selected addIndex:old[row]]; }];
    NSMutableData *shown = [NSMutableData dataWithLength:MAX(1u, _album ? _album->unitCount : 0) * sizeof(uint32_t)];
    uint32_t *to = shown.mutableBytes;
    _count = 0;
    for (uint32_t n = 0; _album && n < _album->unitCount; n++) {
        MGUnit u = _album->units[n];
        if (!u.hasPhoto && !u.hasFilm) continue;
        if (!anyKind && !(films ? u.hasFilm && !u.hasPhoto : u.hasPhoto)) continue;
        if (u.size <= least || (!anyDate && (!u.date || u.date < _from || u.date >= _to))) continue;
        const uint32_t *members = [self members:n];
        if (folder >= 0 && _album->folderOf[members[0]] != folder) continue;
        if (_without.state && [self copyOf:n]) continue;
        BOOL named = !text.length;
        for (uint32_t k = 0; k < u.count && !named; k++) named = [_album.photos[members[k]]->name rangeOfString:text options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].length;
        if (named) to[_count++] = n;
    }
    _shown = shown;
    [self sort];
    [_table reloadData];
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    if (selected.count) for (NSUInteger i = 0; i < _count; i++) if ([selected containsIndex:to[i]]) [rows addIndex:i];
    [_table selectRowIndexes:rows byExtendingSelection:NO];
    [self tell];
}

- (void)sort {
    NSSortDescriptor *by = _table.sortDescriptors.firstObject;
    NSString *key = by.key;
    int sign = by.ascending ? 1 : -1;
    const MGUnit *units = _album ? _album->units : NULL;
    const uint16_t *folderOf = _album ? _album->folderOf : NULL;
    NSArray<MGPhoneFolder *> *folders = _album.folders;
    BOOL size = [key isEqualToString:@"size"], date = [key isEqualToString:@"date"], folder = [key isEqualToString:@"folder"], copy = [key isEqualToString:@"copy"];
    mergesort_b(_shown.mutableBytes, _count, sizeof(uint32_t), ^int(const void *a, const void *b) {
        uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b;
        int64_t d = size ? units[x].size - units[y].size : date ? units[x].date - units[y].date : copy ? [self copyOf:x] - [self copyOf:y] : 0;
        if (folder) d = [folders[folderOf[[self members:x][0]]].title localizedStandardCompare:folders[folderOf[[self members:y][0]]].title];
        else if (!size && !date && !copy) d = [[self firstOf:x]->name localizedStandardCompare:[self firstOf:y]->name];
        return d ? (d < 0 ? -sign : sign) : x < y ? -1 : x > y;
    });
}

- (void)tell {
    NSUInteger there = 0;
    NSMutableIndexSet *hidden = [_chosen mutableCopy];
    const uint32_t *shown = _shown.bytes;
    for (uint32_t n = 0; _album && n < _album->unitCount; n++) there += _album->units[n].hasPhoto || _album->units[n].hasFilm;
    for (NSUInteger i = 0; i < _count; i++) for (uint32_t k = 0; k < _album->units[shown[i]].count; k++) [hidden removeIndex:[self members:shown[i]][k]];
    NSString *text = [NSString stringWithFormat:L(@"Shown: %@ of %@. The space bar shows a file, ⌘A marks all that are shown."), MGFormatCount(_count), MGFormatCount(there)];
    if (hidden.count) text = [text stringByAppendingFormat:@" %@", [NSString stringWithFormat:L(@"Chosen but not shown now: %@."), MGFormatCount(hidden.count)]];
    _note.stringValue = text;
}

#pragma mark Choosing

- (BOOL)has:(uint32_t)unit {
    for (uint32_t k = 0; k < _album->units[unit].count; k++) if (![_chosen containsIndex:[self members:unit][k]]) return NO;
    return YES;
}

- (void)choose:(NSIndexSet *)rows on:(BOOL)on {
    const uint32_t *shown = _shown.bytes;
    [rows enumerateIndexesUsingBlock:^(NSUInteger row, BOOL *stop) {
        for (uint32_t k = 0; k < self->_album->units[shown[row]].count; k++) {
            NSUInteger i = [self members:shown[row]][k];
            if (on) [self->_chosen addIndex:i]; else [self->_chosen removeIndex:i];
        }
    }];
    [_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndexesInRange:[_table rowsInRect:_table.visibleRect]] columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    [self tell];
    if (self.changed) self.changed();
}

/// A box of a selected line stands for all selected ones.
- (void)check:(NSButton *)sender {
    NSInteger row = [_table rowForView:sender];
    if (row >= 0) [self choose:[_table.selectedRowIndexes containsIndex:row] ? _table.selectedRowIndexes : [NSIndexSet indexSetWithIndex:row] on:sender.state];
}

- (void)checkAll {
    BOOL on = NO;
    const uint32_t *shown = _shown.bytes;
    for (NSUInteger i = 0; i < _count && !on; i++) on = ![self has:shown[i]];
    [self choose:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _count)] on:on];
}

- (void)look { if (_table.selectedRow >= 0 && self.looked) self.looked([self firstOf:((const uint32_t *)_shown.bytes)[_table.selectedRow]]); }

#pragma mark The table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _count; }
- (void)tableView:(NSTableView *)t sortDescriptorsDidChange:(NSArray *)old { if (_table && _album) [self filter:nil]; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    uint32_t unit = ((const uint32_t *)_shown.bytes)[row];
    MGUnit u = _album->units[unit];
    MGPhoto *photo = [self firstOf:unit];
    NSString *id = column.identifier;
    if ([id isEqualToString:@"check"]) {
        NSButton *b = [t makeViewWithIdentifier:id owner:nil];
        if (!b) { b = [NSButton checkboxWithTitle:@"" target:self action:@selector(check:)]; b.identifier = id; }
        b.accessibilityLabel = photo->name;
        b.state = [self has:unit];
        return b;
    }
    NSTableCellView *cell = [t makeViewWithIdentifier:id owner:nil];
    if (!cell) {
        cell = [NSTableCellView new];
        cell.identifier = id;
        NSTextField *f = MGLabel(@"", nil);
        f.translatesAutoresizingMaskIntoConstraints = NO;
        f.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [f setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        if ([id isEqualToString:@"size"]) f.alignment = NSTextAlignmentRight;
        else if (![id isEqualToString:@"name"]) f.textColor = MGTheme.quiet;
        if ([id isEqualToString:@"size"] || [id isEqualToString:@"date"]) f.font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightRegular];
        [cell addSubview:f];
        cell.textField = f;
        [NSLayoutConstraint activateConstraints:@[[f.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor], [f.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor], [f.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]]];
    }
    NSString *text;
    if ([id isEqualToString:@"name"]) {
        text = photo->name;
        for (uint32_t k = 1; k < u.count; k++) text = [text stringByAppendingFormat:@"%@%@", k > 1 ? @", " : @" + ", _album.photos[[self members:unit][k]]->name.pathExtension.uppercaseString];
    } else if ([id isEqualToString:@"folder"]) text = _album.folders[_album->folderOf[[self members:unit][0]]].title;
    else if ([id isEqualToString:@"date"]) text = u.date ? MGFormatDate(u.date) : @"";
    else if ([id isEqualToString:@"size"]) text = MGFormatBytes(u.size);
    else { int copy = [self copyOf:unit]; text = copy == 1 ? L(@"verified|photo") : copy == 2 ? L(@"copied|photo") : copy ? L(@"on another disk") : @""; }
    cell.textField.stringValue = cell.textField.toolTip = text;
    return cell;
}
@end
