// Commits that were not sent yet, to be put in order: moved, joined, with other words, or left out. On the right stands what comes of it.
#import "MGGitJoining.h"
#import "MGGitViews.h"
#import "MGLocalization.h"

/// A commit with everything that is wished for it.
@interface MGGitTurn : NSObject {
@public
    MGGitCommit *commit;
    NSArray<NSString *> *files;
    NSString *old, *words;
    MGGitFate fate;
}
@property (readonly) NSString *title;
@end
@implementation MGGitTurn
- (NSString *)title { return words ? [words componentsSeparatedByString:@"\n"][0] : commit.subject; }
@end

@interface MGGitOrder : NSObject {
@public
    __weak NSWindow *_sheet;
    MGBlock _leave;
}
@end
@implementation MGGitOrder {
    NSMutableArray<MGGitTurn *> *_wishes;    // the newest first
    NSString *_base, *_baseName;             // what stays under them
    BOOL _sent;
    MGGitList *_list, *_result;
    NSMutableArray<NSArray<NSString *> *> *_lines;    // title and what stands below it
    NSTextField *_count, *_warning;
    MGGitButton *_reword, *_join, *_out, *_up, *_down;
    MGButton *_go;
}

- (instancetype)initWith:(NSArray<MGGitTurn *> *)wishes base:(NSString *)base named:(NSString *)name sent:(BOOL)sent {
    self = [super init];
    _wishes = [wishes mutableCopy];
    _base = base;
    _baseName = name;
    _sent = sent;
    return self;
}
- (MGGitTurn *)current { NSInteger row = _list.selected; return row >= 0 && row < (NSInteger)_wishes.count ? _wishes[row] : nil; }

- (void)open:(NSWindow *)window go:(void (^)(NSArray<MGGitEntry *> *entries))go {
    MGTheme *theme = MGTheme.current;
    __weak MGGitOrder *me = self;
    _list = [MGGitList new];
    _list.rowHeight = MGTheme.rowHeight + 8;
    _list.table.accessibilityLabel = L(@"Commits");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me draw:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spoken:row]; };
    _list.tip = ^NSString *(NSUInteger row) { MGGitOrder *o = me; return o && row < o->_wishes.count ? o->_wishes[row]->words ?: o->_wishes[row]->old : nil; };
    _list.chosen = ^{ [me showButtons]; };
    _list.opened = ^{ [me reword]; };
    _list.moved = ^(NSUInteger from, NSUInteger to) { [me move:from to:to]; };
    _list.menuFor = ^NSMenu *(NSUInteger row) { return [me menuFor:row]; };
    _up = MGGitPush(@"", @"arrow.up", ^{ [me shift:-1]; });
    _down = MGGitPush(@"", @"arrow.down", ^{ [me shift:1]; });
    _up.toolTip = [L(@"Move Up") stringByAppendingString:@" (⌥↑)"];
    _down.toolTip = [L(@"Move Down") stringByAppendingString:@" (⌥↓)"];
    _up.accessibilityLabel = L(@"Move Up");
    _down.accessibilityLabel = L(@"Move Down");
    _reword = MGGitPush(L(@"Reword…"), @"pencil", ^{ [me reword]; });
    _join = MGGitPush(L(@"Join with Previous"), @"arrow.triangle.merge", ^{ [me toggle:MGGitFateJoin]; });
    _out = MGGitPush(L(@"Leave Out"), @"minus.circle", ^{ [me toggle:MGGitFateLeave]; });
    NSStackView *bar = MGRow(@[_up, _down, _reword, _join, _out, MGSpacer()]);
    NSTextField *hint = MGNote(L(@"The newest at the top. Drag a commit to move it, or press ⌥↑ and ⌥↓."));
    MGGitBox *left = [MGGitBox with:MGGitBelow(@[hint, MGGitRule(), _list, MGGitRule(), bar], @[@12, @0, @0, @0, @10], 9, 7, 8)];

    NSTextField *title = MGLabel(L(@"What It Will Look Like"), theme.text);
    title.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    _count = MGLabel(@"", theme.dim);
    _result = [MGGitList new];
    _result.rowHeight = MGTheme.rowHeight * 2;
    _result.table.accessibilityLabel = title.stringValue;
    _result.table.selectionHighlightStyle = NSTableViewSelectionHighlightStyleNone;
    _result.isSoft = YES;
    _result.draw = ^(NSUInteger row, MGGitRow how) { [me drawResult:row how:how]; };
    _result.spoken = _result.tip = ^NSString *(NSUInteger row) { MGGitOrder *o = me; return o && row < o->_lines.count ? [o->_lines[row] componentsJoinedByString:@"\n"] : nil; };
    _warning = MGNote(@"");
    _warning.textColor = [theme ink:theme.warn];
    MGGitBox *right = [MGGitBox with:MGGitBelow(@[MGRow(@[title, MGSpacer(), _count]), MGGitRule(), _result, _warning], @[@12, @0, @0, @12], 9, 7, 9)];
    NSStackView *both = [NSStackView stackViewWithViews:@[left, right]];
    both.spacing = 10;
    both.alignment = NSLayoutAttributeTop;
    [left.widthAnchor constraintEqualToAnchor:right.widthAnchor multiplier:1.55].active = YES;
    [left.heightAnchor constraintEqualToAnchor:both.heightAnchor].active = [right.heightAnchor constraintEqualToAnchor:both.heightAnchor].active = YES;
    [both.heightAnchor constraintGreaterThanOrEqualToConstant:300].active = YES;
    [both setHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    NSTextField *note = MGNote(L(@"Only your commits that are not sent yet. You can always undo it."));

    _go = [MGButton title:L(@"Put in Order") run:^{
        MGGitOrder *o = me;
        if (!o) return;
        NSMutableArray *entries = [NSMutableArray array];
        for (MGGitTurn *w in o->_wishes.reverseObjectEnumerator) {
            MGGitEntry *e = [MGGitEntry entry:w->commit];
            e.fate = w->fate;
            e.words = w->words;
            [entries addObject:e];
        }
        MGEndSheet(o->_sheet);
        go(entries);
    }];
    NSSize room = window.contentView.frame.size;
    // The button that leaves keeps all of this alive while the sheet is open.
    MGButton *cancel = [MGButton title:L(@"Cancel") run:^{ MGEndSheet(self->_sheet); self->_leave(); }];
    NSStackView *body = MGColumn(@[note, both]);
    [both.widthAnchor constraintEqualToAnchor:body.widthAnchor].active = YES;
    _sheet = MGSheet(window, @"list.number", L(@"Put Unsent Commits in Order"), body, NSMakeSize(MAX(820, MIN(1080, room.width - 60)), MAX(440, MIN(620, room.height - 90))), @[_go, cancel]);
    [self show:0];
    [_sheet makeFirstResponder:_list.table];
}

#pragma mark Drawing

- (void)draw:(NSUInteger)row how:(MGGitRow)how {
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame;
    NSColor *dim = how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim;
    BOOL isBase = row >= _wishes.count;
    if (isBase && !_base) return;
    MGGitTurn *w = isBase ? nil : _wishes[row];
    MGGitSymbol(isBase ? _sent ? @"cloud" : @"lock" : @"line.3.horizontal", NSMakeRect(r.origin.x, r.origin.y, 18, r.size.height), 11, dim);
    r.origin.x += 26;
    r.size.width -= 26;
    if (w && w->fate == MGGitFateJoin) {
        MGGitSymbol(@"arrow.turn.down.right", NSMakeRect(r.origin.x, r.origin.y, 18, r.size.height), 11, how.letters ?: theme.accent);
        r.origin.x += 24;
        r.size.width -= 24;
    }
    NSString *note = isBase ? [self baseNote] : w->fate == MGGitFateJoin ? L(@"Joined with Previous") : w->fate == MGGitFateLeave ? L(@"left out|commit") : w->words ? L(@"new words|commit") : nil;
    if (note) {
        NSColor *color = how.letters ?: isBase ? dim : [theme ink:w->fate == MGGitFateLeave ? theme.warn : theme.info];
        CGFloat wide = MIN(ceil([note sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2, r.size.width / 2);
        MGGitText(note, NSMakeRect(NSMaxX(r) - wide, r.origin.y, wide, r.size.height), MGTheme.digits, color);
        r.size.width -= wide + 10;
    }
    NSString *title = isBase ? _base : w.title;
    CGFloat wide = MGGitCut(title, r, MGTheme.font, isBase || w->fate == MGGitFateLeave ? dim : how.letters ?: theme.text, NSLineBreakByTruncatingTail);
    if (w && w->fate == MGGitFateLeave) { [dim set]; NSRectFillUsingOperation(NSMakeRect(r.origin.x, floor(NSMidY(r)), wide, 1), NSCompositingOperationSourceOver); }
}
- (NSString *)baseNote { return _sent ? L(@"already on the server") : L(@"stays as it is"); }
- (NSString *)spoken:(NSUInteger)row {
    if (row >= _wishes.count) return _base ? [NSString stringWithFormat:@"%@, %@", _base, [self baseNote]] : nil;
    MGGitTurn *w = _wishes[row];
    NSString *more = w->fate == MGGitFateJoin ? L(@"Joined with Previous") : w->fate == MGGitFateLeave ? L(@"left out|commit") : nil;
    return more ? [NSString stringWithFormat:@"%@, %@", w.title, more] : w.title;
}

- (void)drawResult:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _lines.count) return;
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame;
    BOOL isBase = _base && row == _lines.count - 1;
    CGFloat middle = r.origin.x + 5, dot = r.origin.y + floor(r.size.height / 4) + 1;
    [theme.accent set];
    if (row) NSRectFill(NSMakeRect(middle - 1, r.origin.y, 2, dot - r.origin.y));
    if (row + 1 < _lines.count) NSRectFill(NSMakeRect(middle - 1, dot, 2, NSMaxY(r) - dot));
    NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(middle - 5, dot - 5, 10, 10)];
    if (isBase) { [theme.background set]; [circle fill]; [theme.accent set]; circle.lineWidth = 1.5; [circle stroke]; } else [circle fill];
    r.origin.x += 20;
    r.size.width -= 20;
    CGFloat half = floor(r.size.height / 2);
    MGGitCut(_lines[row][0], NSMakeRect(r.origin.x, r.origin.y + 1, r.size.width, half), MGTheme.font, isBase ? theme.dim : theme.text, NSLineBreakByTruncatingTail);
    MGGitCut(_lines[row][1], NSMakeRect(r.origin.x, r.origin.y + half - 1, r.size.width, half), MGTheme.digits, theme.dim, NSLineBreakByTruncatingTail);
}

#pragma mark Changes

/// The oldest one that stays; it has nothing before it to be joined with.
- (MGGitTurn *)oldest { for (MGGitTurn *w in _wishes.reverseObjectEnumerator) if (w->fate != MGGitFateLeave) return w; return nil; }

- (void)move:(NSUInteger)from to:(NSUInteger)to {
    if (from >= _wishes.count) return;
    to = MIN(to, _wishes.count - 1);
    MGGitTurn *w = _wishes[from];
    [_wishes removeObjectAtIndex:from];
    [_wishes insertObject:w atIndex:to];
    [self show:to];
}
- (void)shift:(NSInteger)by {
    NSInteger row = _list.selected, to = row + by;
    if (self.current && to >= 0 && to < (NSInteger)_wishes.count) [self move:row to:to];
}
- (void)toggle:(MGGitFate)fate {
    MGGitTurn *w = self.current;
    if (!w || (fate == MGGitFateJoin && w->fate != fate && !_join.enabled)) return;
    w->fate = w->fate == fate ? MGGitFateKeep : fate;
    [self show:_list.selected];
}
- (void)reword {
    MGGitTurn *w = self.current;
    if (!w || w->fate != MGGitFateKeep) return;
    NSScrollView *area = MGTextArea(w->words ?: w->old, YES);
    NSTextView *text = area.documentView;
    text.accessibilityLabel = L(@"Description of the commit");
    [area.heightAnchor constraintGreaterThanOrEqualToConstant:140].active = YES;
    __block __weak NSWindow *sheet;
    __block id watch;
    MGBlock close = ^{ [NSNotificationCenter.defaultCenter removeObserver:watch]; watch = nil; MGEndSheet(sheet); };
    NSString *(^words)(void) = ^{ return [text.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]; };
    MGButton *change = [MGButton title:L(@"Change") run:^{
        NSString *new = words();
        if (!new.length) return;
        w->words = [new isEqualToString:[w->old stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]] ? nil : new;
        close();
        [self show:self->_list.selected];
    }];
    __weak MGButton *button = change;
    watch = [NSNotificationCenter.defaultCenter addObserverForName:NSTextDidChangeNotification object:text queue:nil usingBlock:^(NSNotification *n) { button.enabled = words().length > 0; }];
    sheet = MGSheet(_sheet, @"pencil", L(@"Reword"), area, NSMakeSize(520, 240), @[change, [MGButton title:L(@"Cancel") run:close]]);
    [sheet makeFirstResponder:text];
}
- (NSMenu *)menuFor:(NSUInteger)row {
    _list.selected = row;
    [self showButtons];
    if (!self.current) return nil;
    __weak MGGitOrder *me = self;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    MGGitItem(menu, _reword.accessibilityLabel, @"pencil", _reword.enabled ? ^{ [me reword]; } : nil);
    MGGitItem(menu, _join.accessibilityLabel, @"arrow.triangle.merge", _join.enabled ? ^{ [me toggle:MGGitFateJoin]; } : nil);
    MGGitItem(menu, _out.accessibilityLabel, @"minus.circle", ^{ [me toggle:MGGitFateLeave]; });
    [menu addItem:NSMenuItem.separatorItem];
    MGGitItem(menu, L(@"Move Up"), @"arrow.up", _up.enabled ? ^{ [me shift:-1]; } : nil);
    MGGitItem(menu, L(@"Move Down"), @"arrow.down", _down.enabled ? ^{ [me shift:1]; } : nil);
    return menu;
}

- (BOOL)isChanged {
    for (NSUInteger i = 0; i < _wishes.count; i++) {
        MGGitTurn *w = _wishes[i];
        if (w->fate != MGGitFateKeep || w->words) return YES;
        if (i + 1 < _wishes.count && ![w->commit.parents.firstObject isEqualToString:_wishes[i + 1]->commit.identifier]) return YES;
    }
    return NO;
}

- (void)show:(NSInteger)row {
    MGGitTurn *oldest = self.oldest;
    if (oldest && oldest->fate == MGGitFateJoin) oldest->fate = MGGitFateKeep;
    _list.count = _wishes.count + (_base != nil);
    _list.selected = row;
    [self showButtons];

    // What is joined goes to the next one below that stays.
    _lines = [NSMutableArray array];
    NSMutableSet *files = [NSMutableSet set];
    NSMutableArray *with = [NSMutableArray array], *gone = [NSMutableArray array];
    NSUInteger kept = 0;
    for (MGGitTurn *w in _wishes) {
        NSString *quoted = [NSString stringWithFormat:L(@"“%@”"), w.title];
        if (w->fate == MGGitFateLeave) { [gone addObject:quoted]; continue; }
        [files addObjectsFromArray:w->files];
        if (w->fate == MGGitFateJoin) { [with addObject:quoted]; continue; }
        NSString *about = [NSString stringWithFormat:L(@"Files: %@"), MGFormatCount(files.count)];
        if (with.count) about = [NSString stringWithFormat:@"%@, %@", about, [NSString stringWithFormat:L(@"together with %@"), [with componentsJoinedByString:@", "]]];
        [_lines addObject:@[w.title, about]];
        [files removeAllObjects];
        [with removeAllObjects];
        kept++;
    }
    if (_base) [_lines addObject:@[_base, _baseName ?: [self baseNote]]];
    _result.count = _lines.count;
    _count.stringValue = kept == _wishes.count ? @"" : [NSString stringWithFormat:L(@"%@ instead of %@"), MGFormatCount(kept), MGFormatCount(_wishes.count)];
    _warning.stringValue = gone.count ? [NSString stringWithFormat:L(@"The changes from %@ will be gone from the files."), [gone componentsJoinedByString:@", "]] : @"";
    _go.enabled = self.isChanged;
}
- (void)showButtons {
    MGGitTurn *w = self.current;
    NSInteger row = _list.selected;
    _up.enabled = w && row > 0;
    _down.enabled = w && row + 1 < (NSInteger)_wishes.count;
    _reword.enabled = w && w->fate == MGGitFateKeep;
    _join.enabled = w && w->fate != MGGitFateLeave && w != self.oldest;
    _out.enabled = w != nil;
    _join.title = _join.accessibilityLabel = w && w->fate == MGGitFateJoin ? L(@"Keep Separate") : L(@"Join with Previous");
    _out.title = _out.accessibilityLabel = w && w->fate == MGGitFateLeave ? L(@"Bring Back") : L(@"Leave Out");
}
@end

@implementation MGGitWork (Order)
+ (void)orderOf:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    NSMutableArray<MGGitTurn *> *wishes = [NSMutableArray array];
    __block BOOL can = NO;
    __block NSString *base, *name;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) {
        [wishes removeAllObjects];
        NSArray<MGGitCommit *> *unsent = [git unsent:error];
        if (!unsent) return NO;
        if (!(can = [self canOrder:unsent])) return YES;
        for (MGGitCommit *c in unsent) {
            MGGitTurn *w = [MGGitTurn new];
            w->commit = c;
            w->files = [[git filesOf:c error:error] valueForKey:@"path"];
            w->old = [git messageOf:c mail:NULL error:error];
            if (!w->files || !w->old) return NO;
            [wishes addObject:w];
        }
        NSString *parent = unsent.lastObject.parents.firstObject;
        if (!parent) return YES;
        base = [git subjectOf:parent];
        name = [git titleOf:parent];
        if ([name isEqualToString:base]) name = nil;
        return YES;
    } then:^(BOOL done) {
        if (!done || !can) { then(done ? L(@"There are no unsent commits that can be put in order.") : nil, NO); return; }
        MGGitOrder *order = [[MGGitOrder alloc] initWith:wishes base:base named:name sent:repo.look.address.kind != MGGitServerNone];
        order->_leave = ^{ then(nil, NO); };
        [order open:window go:^(NSArray<MGGitEntry *> *entries) { [self order:entries of:repo in:window then:then]; }];
    }];
}
@end
