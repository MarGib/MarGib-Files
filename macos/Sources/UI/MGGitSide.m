// The left column: where to look, and at whose branches.
#import "MGGitPanes.h"
#import "MGGitPill.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

/// One of the pages.
@interface MGGitDoor : MGHoverButton
@property (nonatomic) BOOL on;
@property (nonatomic, copy) NSString *count;
@end
@implementation MGGitDoor
- (void)setOn:(BOOL)on { _on = on; self.needsDisplay = YES; self.accessibilityValue = on ? @1 : @0; }
- (void)setCount:(NSString *)count { _count = [count copy]; self.needsDisplay = YES; }
- (NSSize)intrinsicContentSize { return NSMakeSize(NSViewNoIntrinsicMetric, MGTheme.rowHeight + 6); }
- (NSRect)hoverRect { return self.bounds; }
- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    NSRect r = self.bounds;
    if (_on) {
        [[theme mix:theme.accent part:0.16] set];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:7 yRadius:7] fill];
        [theme.accent set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(0, 6, 3, r.size.height - 12) xRadius:1.5 yRadius:1.5] fill];
    } else [self drawHover];
    MGGitSymbolOf(self.image, NSMakeRect(9, 0, 18, r.size.height), _on ? theme.accent : theme.dim);
    CGFloat right = NSMaxX(r) - 10;
    if (_count) {
        NSFont *font = [NSFont monospacedDigitSystemFontOfSize:MGTheme.font.pointSize weight:NSFontWeightSemibold];
        CGFloat wide = ceil([_count sizeWithAttributes:@{ NSFontAttributeName: font }].width) + 2;
        MGGitText(_count, NSMakeRect(right - wide, 0, wide, r.size.height), font, [theme ink:theme.warn]);
        right -= wide + 6;
    }
    MGGitText(self.title, NSMakeRect(33, 0, right - 33, r.size.height), [NSFont systemFontOfSize:MGTheme.font.pointSize weight:_on ? NSFontWeightSemibold : NSFontWeightRegular], theme.text);
}
@end

/// Whose branches are shown.
@interface MGGitWho : MGHoverButton
@end
@implementation MGGitWho
- (NSSize)intrinsicContentSize { return NSMakeSize(NSViewNoIntrinsicMetric, 24); }
- (NSRect)hoverRect { return self.bounds; }
- (void)drawRect:(NSRect)dirty {
    [self drawHover];
    MGTheme *theme = MGTheme.current;
    NSRect r = self.bounds;
    MGGitSymbol(@"person", NSMakeRect(9, 0, 18, r.size.height), 11, theme.dim);
    MGGitText(self.title, NSMakeRect(33, 0, r.size.width - 33 - 26, r.size.height), MGTheme.font, theme.text);
    MGGitSymbol(@"chevron.down", NSMakeRect(NSMaxX(r) - 24, 0, 14, r.size.height), 9, theme.dim);
}
@end

/// A line of the list: a heading, a branch with what the search has found in it, or the way to all of them.
@interface MGGitPlaceRow : NSObject { @package MGGitKind group; NSUInteger count; MGGitBranch *branch; NSIndexSet *places; BOOL more; }
@end
@implementation MGGitPlaceRow
@end

@implementation MGGitSide {
    __weak id<MGGitHost> _host;
    MGGitDoor *_changes, *_history, *_aside, *_conflicts;
    MGGitWho *_who;
    NSArray<MGGitBranch *> *_all;
    NSArray<MGGitPerson *> *_people;
    NSArray<MGGitPlaceRow *> *_rows;
    NSString *_name, *_mail;          // of the chosen person
    BOOL _mine, _inHistory;
    NSMutableIndexSet *_whole;        // groups that show more than the first ones
    MGFieldWatcher *_watcher;
    NSString *_shown;                 // the branch whose history is shown
}
enum { MostRows = 200 };

- (instancetype)initWithHost:(id<MGGitHost>)host {
    self = [super initWithFrame:NSZeroRect];
    _host = host;
    _whole = [NSMutableIndexSet indexSet];
    __weak MGGitSide *me = self;
    _changes = [MGGitDoor symbol:@"doc.text" tip:[L(@"Changes|git") stringByAppendingString:@" (⌘1)"] run:^{ [me go:MGGitPageChanges]; }];
    _history = [MGGitDoor symbol:@"clock" tip:[L(@"History|git") stringByAppendingString:@" (⌘2)"] run:^{ [me go:MGGitPageHistory]; }];
    _changes.title = _changes.accessibilityLabel = L(@"Changes|git");
    _history.title = _history.accessibilityLabel = L(@"History|git");
    _aside = [MGGitDoor symbol:@"tray" tip:[L(@"Put Aside|git") stringByAppendingString:@" (⌘3)"] run:^{ [me go:MGGitPageAside]; }];
    _conflicts = [MGGitDoor symbol:@"exclamationmark.triangle" tip:[L(@"Conflicts|git") stringByAppendingString:@" (⌘4)"] run:^{ [me go:MGGitPageConflicts]; }];
    _conflicts.title = L(@"Conflicts|git");
    _aside.title = _aside.accessibilityLabel = L(@"Put Aside|git");
    NSStackView *pages = MGColumn(@[_conflicts, _changes, _history, _aside]);
    pages.spacing = 5;
    pages.detachesHiddenViews = YES;
    for (NSView *v in pages.views) [v.widthAnchor constraintEqualToAnchor:pages.widthAnchor].active = YES;
    _field = MGSearchField(L(@"Find a branch"));
    _field.toolTip = [L(@"Find a branch") stringByAppendingString:@" (⇧⌘F)"];
    _field.controlSize = NSControlSizeRegular;
    _watcher = [MGFieldWatcher new];
    _watcher.changed = ^{ [me fill]; };
    _field.delegate = _watcher;
    _who = [MGGitWho title:L(@"All people") run:^{ [me choosePerson]; }];
    _who.toolTip = L(@"By the author of the last commit in a branch");
    _list = [MGGitList new];
    _list.table.accessibilityLabel = L(@"Branches|git");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me draw:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spoken:row]; };
    _list.tip = ^NSString *(NSUInteger row) { return [me tip:row]; };
    _list.pressed = ^(NSUInteger row) { [me press:row]; };
    _list.opened = ^{ [me open]; };
    _list.menuFor = ^NSMenu *(NSUInteger row) { return [me menuFor:row]; };
    NSView *all = MGGitBelow(@[pages, MGGitRule(), _field, _who, _list], @[@7, @9, @8, @7, @0], 7, 5, 0);
    all.frame = self.bounds;
    all.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:all];
    [self update];
    return self;
}

- (void)go:(MGGitSheet)page {
    if (page == MGGitPageHistory) [_host showHistoryOf:nil]; else _host.page = page;
}
- (void)find { [self.window makeFirstResponder:_field]; }
/// From the field into the list.
- (BOOL)down {
    for (NSUInteger i = 0; i < _rows.count; i++) if (_rows[i]->branch) { _list.selected = i; [self.window makeFirstResponder:_list.table]; return YES; }
    return NO;
}

- (void)update {
    _changes.on = _host.page == MGGitPageChanges;
    _history.on = _host.page == MGGitPageHistory;
    NSUInteger aside = _host.shelved.count;
    _aside.on = _host.page == MGGitPageAside;
    _aside.hidden = !aside;
    _aside.count = MGFormatCount(aside);
    _aside.accessibilityLabel = [NSString stringWithFormat:@"%@, %lu", L(@"Put Aside|git"), (unsigned long)aside];
    NSUInteger open = _host.clashes.count;
    _conflicts.on = _host.page == MGGitPageConflicts;
    _conflicts.hidden = !_host.standing;
    _conflicts.count = open ? MGFormatCount(open) : nil;
    _conflicts.accessibilityLabel = open ? [NSString stringWithFormat:@"%@, %lu", L(@"Conflicts|git"), (unsigned long)open] : L(@"Conflicts|git");
    MGGitStatus *status = _host.repo.status;
    _changes.count = status.changes.count ? MGFormatCount(status.changes.count) : nil;
    _changes.accessibilityLabel = status.changes.count ? [NSString stringWithFormat:@"%@, %lu", L(@"Changes|git"), (unsigned long)status.changes.count] : L(@"Changes|git");
    if (_all == _host.references && _rows) { _list.count = _rows.count; return; }
    _all = _host.references;
    _people = [MGGitPerson of:[[MGGitBranch listed:_all ?: @[]] filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGGitBranch *b, id x) { return b.kind != MGGitTag; }]]];
    [self fill];
}

#pragma mark Rows

static NSString *Heading(MGGitKind group) { return @[L(@"On this Mac"), L(@"On the server"), L(@"Tags|git")][group]; }

- (NSArray<NSNumber *> *)closed { return [NSUserDefaults.standardUserDefaults dictionaryForKey:@"gitClosed"][_host.repo.place.root] ?: @[]; }
- (void)toggle:(MGGitKind)group {
    NSMutableArray *closed = self.closed.mutableCopy;
    if ([closed containsObject:@(group)]) [closed removeObject:@(group)]; else [closed addObject:@(group)];
    NSMutableDictionary *all = [([NSUserDefaults.standardUserDefaults dictionaryForKey:@"gitClosed"] ?: @{}) mutableCopy];
    all[_host.repo.place.root] = closed.count ? closed : nil;
    [NSUserDefaults.standardUserDefaults setObject:all forKey:@"gitClosed"];
    [self fill];
}

- (void)fill {
    MGGitPlaceRow *old = _list.selected >= 0 && _list.selected < (NSInteger)_rows.count ? _rows[_list.selected] : nil;
    NSArray *words = [MGGitBranch wordsOf:_field.stringValue], *closed = self.closed;
    NSMutableArray<MGGitPlaceRow *> *rows = [NSMutableArray array];
    NSMutableArray<MGGitPlaceRow *> *groups[3] = { [NSMutableArray array], [NSMutableArray array], [NSMutableArray array] };
    for (MGGitBranch *b in [MGGitBranch listed:_all ?: @[]]) {
        if (_mail && [b.mail caseInsensitiveCompare:_mail]) continue;
        NSMutableIndexSet *places = words.count ? [NSMutableIndexSet indexSet] : nil;
        if (words.count && ![b has:words places:places]) continue;
        MGGitPlaceRow *row = [MGGitPlaceRow new];
        row->group = b.kind;
        row->branch = b;
        row->places = places;
        [groups[b.kind] addObject:row];
    }
    for (int g = 0; g < 3; g++) {
        NSArray<MGGitPlaceRow *> *found = groups[g];
        if (!found.count) continue;
        MGGitPlaceRow *head = [MGGitPlaceRow new];
        head->group = g;
        head->count = found.count;
        [rows addObject:head];
        if (!words.count && [closed containsObject:@(g)]) continue;
        BOOL cut = found.count > MostRows && ![_whole containsIndex:g];
        [rows addObjectsFromArray:cut ? [found subarrayWithRange:NSMakeRange(0, MostRows)] : found];
        if (!cut) continue;
        MGGitPlaceRow *more = [MGGitPlaceRow new];
        more->group = g;
        more->count = found.count;
        more->more = YES;
        [rows addObject:more];
    }
    _rows = rows;
    _list.count = rows.count;
    BOOL filtered = words.count || _mail;
    NSString *trouble = _host.trouble;
    [_list say:trouble ? @"" : filtered ? L(@"No branch has that.") : _all ? L(@"There are no branches yet. The first commit makes one.") : @"" symbol:trouble || !_all ? @"" : @"arrow.triangle.branch"];
    NSUInteger row = !old || !old->branch ? NSNotFound : [rows indexOfObjectPassingTest:^BOOL(MGGitPlaceRow *r, NSUInteger i, BOOL *stop) { return [r->branch.reference isEqualToString:old->branch.reference]; }];
    if (!old || old->branch) _list.selected = row == NSNotFound ? -1 : (NSInteger)row;
}

- (void)draw:(NSUInteger)index how:(MGGitRow)how {
    if (index >= _rows.count) return;
    MGTheme *theme = MGTheme.current;
    MGGitPlaceRow *row = _rows[index];
    NSRect r = how.frame;
    NSColor *letters = how.letters, *dim = letters ? [letters colorWithAlphaComponent:0.9] : theme.dim;
    if (row->more) { MGGitText([NSString stringWithFormat:L(@"Show all (%@)"), MGFormatCount(row->count)], NSMakeRect(r.origin.x + 21, r.origin.y, r.size.width - 21, r.size.height), MGTheme.font, letters ?: theme.accent); return; }
    if (!row->branch) {
        BOOL closed = [self.closed containsObject:@(row->group)] && !_field.stringValue.length;
        MGGitSymbol(closed ? @"chevron.right" : @"chevron.down", NSMakeRect(r.origin.x, r.origin.y, 12, r.size.height), 8.5, dim);
        NSFont *font = [NSFont systemFontOfSize:MGTheme.font.pointSize - 1 weight:NSFontWeightSemibold];
        CGFloat wide = MGGitText(Heading(row->group), NSMakeRect(r.origin.x + 17, r.origin.y, r.size.width - 50, r.size.height), font, dim);
        MGGitText(MGFormatCount(row->count), NSMakeRect(r.origin.x + 17 + wide + 7, r.origin.y, 40, r.size.height), MGTheme.digits, dim);
        return;
    }
    MGGitBranch *b = row->branch;
    NSString *symbol = b.isCurrent ? @"checkmark" : b.kind == MGGitHere ? @"arrow.triangle.branch" : b.kind == MGGitThere ? @"cloud" : @"tag";
    NSColor *tone = b.isCurrent ? theme.accent : b.kind == MGGitHere ? [theme ink:theme.good] : b.kind == MGGitThere ? theme.dim : [theme ink:theme.warn];
    MGGitSymbol(symbol, NSMakeRect(r.origin.x - 1, r.origin.y, 16, r.size.height), 11, letters ?: tone);
    r.origin.x += 21;
    r.size.width -= 21;
    NSMutableArray *numbers = [NSMutableArray array];
    if (b.ahead > 0) [numbers addObject:[@"↑" stringByAppendingString:MGFormatCount(b.ahead)]];
    if (b.behind > 0) [numbers addObject:[@"↓" stringByAppendingString:MGFormatCount(b.behind)]];
    if (numbers.count) {
        NSString *text = [numbers componentsJoinedByString:@" "];
        CGFloat wide = ceil([text sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2;
        MGGitText(text, NSMakeRect(NSMaxX(r) - wide, r.origin.y, wide, r.size.height), MGTheme.digits, letters ?: theme.accent);
        r.size.width -= wide + 8;
    } else if (b.isGone) { MGGitSymbol(@"cloud.slash", NSMakeRect(NSMaxX(r) - 16, r.origin.y, 16, r.size.height), 10.5, dim); r.size.width -= 24; }
    else if (b.kind != MGGitTag && b.author.length) r.size.width -= MGGitInitials(b.author, b.mail, r, letters) + 8;
    BOOL shown = _host.page == MGGitPageHistory && [_shown isEqualToString:b.reference];
    NSFont *font = b.isCurrent || shown ? [NSFont systemFontOfSize:MGTheme.font.pointSize weight:NSFontWeightSemibold] : MGTheme.font;
    if (letters) MGGitText(b.name, r, font, letters); else MGGitMarked(b.name, row->places, r, font, theme.text);
}

- (NSString *)placeOf:(MGGitBranch *)b {
    return b.kind == MGGitTag ? L(@"tag|git") : b.remote ? [NSString stringWithFormat:L(@"only on the server (%@)"), b.remote] : b.isGone ? L(@"deleted on the server") : b.upstream ?: L(@"only on this Mac");
}
- (NSString *)tip:(NSUInteger)index {
    MGGitBranch *b = index < _rows.count ? _rows[index]->branch : nil;
    if (!b) return nil;
    NSMutableArray *lines = [NSMutableArray arrayWithObjects:b.name, [self placeOf:b], nil];
    if (b.author.length) [lines addObject:b.mail.length ? [NSString stringWithFormat:@"%@, %@", b.author, b.mail] : b.author];
    if (b.time) [lines addObject:MGGitWhen(b.time)];
    if (b.subject.length) [lines addObject:b.subject];
    return [lines componentsJoinedByString:@"\n"];
}
- (NSString *)spoken:(NSUInteger)index {
    if (index >= _rows.count) return nil;
    MGGitPlaceRow *row = _rows[index];
    if (row->more) return [NSString stringWithFormat:L(@"Show all (%@)"), MGFormatCount(row->count)];
    if (!row->branch) return [NSString stringWithFormat:@"%@, %lu", Heading(row->group), (unsigned long)row->count];
    MGGitBranch *b = row->branch;
    NSMutableArray *parts = [NSMutableArray arrayWithObject:b.name];
    if (b.isCurrent) [parts addObject:L(@"the present branch")];
    [parts addObject:[self placeOf:b]];
    if (b.ahead > 0) [parts addObject:[NSString stringWithFormat:L(@"Commits to send: %lu"), (unsigned long)b.ahead]];
    if (b.behind > 0) [parts addObject:[NSString stringWithFormat:L(@"Commits to pull: %lu"), (unsigned long)b.behind]];
    if (b.author.length) [parts addObject:b.author];
    return [parts componentsJoinedByString:@", "];
}

#pragma mark Doing

- (void)press:(NSUInteger)index {
    if (index >= _rows.count) return;
    MGGitPlaceRow *row = _rows[index];
    if (row->more) { [_whole addIndex:row->group]; [self fill]; }
    else if (!row->branch) [self toggle:row->group];
    else { _shown = row->branch.reference; [_host showHistoryOf:row->branch]; }
}
- (void)open {
    NSInteger row = _list.selected;
    if (row < 0 || row >= (NSInteger)_rows.count) return;
    MGGitBranch *b = _rows[row]->branch;
    if (!b) { if (NSApp.currentEvent.type == NSEventTypeKeyDown) [self press:row]; return; }   // two clicks have opened and closed it
    if (b.kind != MGGitTag && !b.isCurrent) [_host switchTo:b];
}

static BOOL IsMain(NSString *name) { return [@[@"main", @"master"] containsObject:name]; }

- (NSMenu *)menuFor:(NSUInteger)index {
    MGGitPlaceRow *row = _rows[index];
    MGGitBranch *b = row->branch;
    if (!b) return nil;
    id<MGGitHost> host = _host;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    BOOL can = !host.isBusy && !host.repo.look.unfinished;
    if (b.kind == MGGitTag) {
        MGGitItem(menu, L(@"Show in History"), @"clock", ^{ [host showHistoryOf:b]; });
        MGGitItem(menu, L(@"Compare with the Files on Disk"), @"rectangle.split.2x1", ^{ [MGGitCompare open:host.repo from:[MGGitVersion branch:b] to:MGGitVersion.disk paths:nil file:nil]; });
        MGGitItem(menu, L(@"Open in the Other Panel"), @"clock.arrow.circlepath", ^{ [host visit:[MGGitVersion branch:b]]; });
        MGGitItem(menu, L(@"New Branch from Here…"), @"plus", can ? ^{ [host newBranchAt:b.identifier called:b.name]; } : nil);
        [menu addItem:NSMenuItem.separatorItem];
        if (host.repo.look.address.kind != MGGitServerNone) MGGitItem(menu, L(@"Push Tag"), @"arrow.up.to.line", can ? ^{
            [host speak:^MGJob *(void (^then)(NSString *)) {
                return [MGGitWork speak:L(@"Push Tag") of:host.repo in:host.window do:^NSString *(MGGit *git, MGGitStop stop, MGGitProgress progress, NSError **error) {
                    return [git sendTag:b stop:stop progress:progress error:error] ? [NSString stringWithFormat:L(@"The tag %@ is on the server."), b.name] : nil;
                } then:then];
            } then:nil];
        } : nil);
        MGGitItem(menu, L(@"Delete Tag"), @"trash", can ? ^{ [host join:^(MGGitSaid said) { [MGGitWork remove:b of:host.repo in:host.window then:said]; }]; } : nil);
    } else {
        MGGitItem(menu, L(@"Switch to This Branch"), @"arrow.triangle.swap", can && !b.isCurrent ? ^{ [host switchTo:b]; } : nil);
        MGGitItem(menu, L(@"Show History"), @"clock", ^{ [host showHistoryOf:b]; });
        MGGitItem(menu, L(@"Compare with the Main Branch"), @"rectangle.split.2x1", ^{ [host compareWithMain:b]; });
        MGGitItem(menu, L(@"Open in the Other Panel"), @"clock.arrow.circlepath", ^{ [host visit:[MGGitVersion branch:b]]; });
        MGGitItem(menu, L(@"New Branch from Here…"), @"plus", can ? ^{ [host newBranchAt:b.isCurrent ? nil : b.identifier called:b.shown]; } : nil);
        [menu addItem:NSMenuItem.separatorItem];
        NSString *here = host.repo.branch ?: @"";
        if (!b.isCurrent) {
            BOOL on = can && !host.repo.look.isDetached;
            MGGitItem(menu, [NSString stringWithFormat:L(@"Merge into %@…"), here], @"arrow.triangle.merge", on ? ^{ [host join:^(MGGitSaid said) { [MGGitWork merge:b of:host.repo in:host.window then:said]; }]; } : nil);
            MGGitItem(menu, [NSString stringWithFormat:L(@"Move %@ onto It…"), here], @"arrow.up.to.line.compact", on ? ^{ [host join:^(MGGitSaid said) { [MGGitWork moveOnto:b of:host.repo in:host.window then:said]; }]; } : nil);
        }
        BOOL isMain = IsMain(b.name);
        if (b.kind == MGGitHere) {
            if (!b.isCurrent && !isMain) MGGitItem(menu, L(@"Delete Branch…"), @"trash", can ? ^{ [host join:^(MGGitSaid said) { [MGGitWork remove:b of:host.repo in:host.window then:said]; }]; } : nil);
            MGGitItem(menu, L(@"Clean Up Merged Branches…"), @"wand.and.stars", can ? ^{ [host join:^(MGGitSaid said) { [MGGitWork cleanUp:host.repo in:host.window then:said]; }]; } : nil);
        }
        // Only the exact one of the server can be deleted there.
        MGGitBranch *far = b.kind == MGGitThere ? b : nil;
        if (!far) for (MGGitBranch *one in host.references) if (one.kind == MGGitThere && (b.upstream ? !b.isGone && [one.shown isEqualToString:b.upstream] : [one.name isEqualToString:b.name])) far = one;
        if (far && !isMain && !IsMain(far.name)) MGGitItem(menu, L(@"Delete Branch on the Server…"), @"trash", can ? ^{
            [MGGitWork askToRemove:far.name from:far.remote in:host.window then:^{
                [host speak:^MGJob *(void (^then)(NSString *)) {
                    return [MGGitWork speak:L(@"Delete Branch on the Server") of:host.repo in:host.window do:^NSString *(MGGit *git, MGGitStop stop, MGGitProgress progress, NSError **error) {
                        return [git deleteOnServer:far stop:stop progress:progress error:error] ? [NSString stringWithFormat:L(@"Deleted: %@"), far.shown] : nil;
                    } then:then];
                } then:nil];
            }];
        } : nil);
    }
    [menu addItem:NSMenuItem.separatorItem];
    MGGitItem(menu, L(@"Copy Name"), @"doc.on.doc", ^{ MGCopyText(b.name); [host say:L(@"Copied|text")]; });
    MGGitAddress *address = host.repo.look.address;
    NSString *there = b.kind == MGGitThere ? b.name : b.kind == MGGitHere && b.upstream && !b.isGone ? [b.upstream substringFromIndex:NSMaxRange([b.upstream rangeOfString:@"/"])] : nil;
    NSString *page = address.kind == MGGitServerGitHub && there ? [address pageOf:@"" version:there folder:YES] : nil;
    if (b.kind != MGGitTag) MGGitItem(menu, L(@"Open on GitHub"), @"safari", page ? ^{ [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:page]]; } : nil);
    return menu;
}

#pragma mark People

- (void)choosePerson {
    enum { Most = 40 };
    __weak MGGitSide *me = self;
    NSString *mine = _host.mail, *author = _host.author;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    MGGitItem(menu, L(@"All people"), @"person.2", ^{ [me take:nil mail:nil mine:NO]; }).state = !_mail;
    NSMenuItem *own = MGGitItem(menu, L(@"Mine|branches"), @"person", mine.length ? ^{ [me take:author mail:mine mine:YES]; } : nil);
    own.state = _mine;
    if (!mine.length) own.toolTip = L(@"Git does not know your address yet. It asks for it at the first commit.");
    [menu addItem:NSMenuItem.separatorItem];
    for (MGGitPerson *p in _people) {
        if (menu.numberOfItems > Most) break;
        NSMenuItem *item = MGGitItem(menu, [NSString stringWithFormat:@"%@  (%lu)", p.name, (unsigned long)p.count], nil, ^{ [me take:p.name mail:p.mail mine:NO]; });
        item.toolTip = p.mail;
        item.state = _mail && !_mine && ![p.mail caseInsensitiveCompare:_mail];
    }
    [menu addItem:NSMenuItem.separatorItem];
    MGGitItem(menu, L(@"Show in the History as Well"), @"clock", _mail ? ^{ [me both]; } : nil).state = _inHistory;
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, _who.flipped ? NSMaxY(_who.bounds) + 4 : -4) inView:_who];
}
- (void)take:(NSString *)name mail:(NSString *)mail mine:(BOOL)mine {
    _name = name;
    _mail = mail;
    _mine = mine;
    if (!mail && _inHistory) { _inHistory = NO; self.person(nil, nil); }
    else if (_inHistory) self.person(name, mail);
    _who.title = !mail ? L(@"All people") : mine ? L(@"Mine|branches") : name;
    _who.needsDisplay = YES;
    [self fill];
}
- (void)forget { _inHistory = NO; }
- (void)both { _inHistory = !_inHistory; self.person(_inHistory ? _name : nil, _inHistory ? _mail : nil); }
@end
