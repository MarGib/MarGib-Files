#import "MGSharing.h"
#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@implementation MGSharePlaces {
    NSWindow *_sheet;
    void (^_chosen)(MGSharePlace *);
    MGGitList *_mine, *_others;
    NSMutableArray<MGSharePlace *> *_order;
    NSArray *_rows;      // places, and headings between them
    NSTextField *_hint, *_mail;
}
static MGSharePlaces *open_;

+ (NSWindow *)show:(NSWindow *)parent chosen:(void (^)(MGSharePlace *))chosen {
    open_ = [self new];
    open_->_chosen = chosen;
    return [open_ build:parent];
}

static NSString *Heading(MGShareGroup group) { return group == MGShareTalk ? L(@"Messengers") : group == MGSharePublic ? L(@"Public, everyone can see") : group == MGShareNotes ? L(@"Notes and photos") : L(@"Your own"); }

- (void)refresh {
    _order = [MGSharePlace.chosen mutableCopy];
    NSArray *names = [_order valueForKey:@"ident"];
    NSMutableArray *rows = [NSMutableArray array];
    for (int group = MGShareTalk; group <= MGShareOwn; group++) {
        NSUInteger at = rows.count;
        for (MGSharePlace *p in MGSharePlace.all) if ((int)p.group == group && ![names containsObject:p.ident]) [rows addObject:p];
        if (rows.count > at) [rows insertObject:Heading(group) atIndex:at];
    }
    _rows = rows;
    _mine.count = _order.count;
    _others.count = rows.count;
    if (!_order.count) [_mine say:L(@"The star adds a place.") symbol:@"star"];
    if (_mail) _mail.stringValue = [NSString stringWithFormat:L(@"E-mail: %@"), MGShareMail().name ?: @"–"];
}
- (MGSharePlace *)other:(NSUInteger)row { return row < _rows.count && [_rows[row] isKindOfClass:MGSharePlace.class] ? _rows[row] : nil; }

static void DrawPlace(MGSharePlace *p, BOOL star, MGGitRow how) {
    MGTheme *theme = MGTheme.current;
    NSRect f = how.frame;
    NSString *opens = MGShareOpens(p);
    BOOL can = ![opens isEqualToString:L(@"not installed")];
    CGFloat end = NSMaxX(f) - 28, second = f.origin.x + 28 + floor((end - f.origin.x - 28) * 0.56);
    NSColor *text = how.letters ?: can ? theme.text : theme.dim, *dim = how.letters ?: theme.dim;
    MGGitSymbol(MGShareSymbol(p), NSMakeRect(f.origin.x, f.origin.y, 20, f.size.height), 13, how.letters ?: theme.accent);
    MGGitText(p.name, NSMakeRect(f.origin.x + 28, f.origin.y, second - f.origin.x - 36, f.size.height), [NSFont systemFontOfSize:13], text);
    MGGitText(opens, NSMakeRect(second, f.origin.y, end - second - 6, f.size.height), [NSFont systemFontOfSize:12], dim);
    MGGitSymbol(star ? @"star.fill" : @"star", NSMakeRect(end, f.origin.y, 24, f.size.height), 13, how.letters ?: star ? theme.accent : theme.dim);
}

- (void)star:(MGSharePlace *)p on:(BOOL)on {
    if (!p) return;
    if (on && _order.count >= 6) { _hint.stringValue = L(@"There are six already. Take one away first."); _hint.textColor = [MGTheme.current ink:MGTheme.current.warn]; NSBeep(); return; }
    if (on) [_order addObject:p]; else [_order removeObjectIdenticalTo:p];
    MGSharePlace.chosen = _order;
    [self calm];
    [self refresh];
}
- (void)calm { _hint.stringValue = L(@"Drag to change the order, or press ⌥↑ and ⌥↓. The star adds or removes, six at most."); _hint.textColor = MGTheme.current.dim; }
- (void)leaveWith:(MGSharePlace *)p {
    if (p && [MGShareOpens(p) isEqualToString:L(@"not installed")]) { NSBeep(); return; }
    void (^chosen)(MGSharePlace *) = _chosen;
    NSWindow *sheet = _sheet;
    if (!sheet) return;
    _sheet = nil;
    open_ = nil;
    MGEndSheet(sheet);
    if (chosen) chosen(p);
}

- (NSWindow *)build:(NSWindow *)parent {
    __weak MGSharePlaces *me = self;
    MGTheme *theme = MGTheme.current;
    _mine = [MGGitList new];
    _others = [MGGitList new];
    for (MGGitList *l in @[_mine, _others]) { l.rowHeight = 32; l.ticksAtEnd = YES; l.table.usesAlternatingRowBackgroundColors = NO; }
    _mine.draw = ^(NSUInteger row, MGGitRow how) { MGSharePlaces *s = me; if (!s) return; if (row < s->_order.count) DrawPlace(s->_order[row], YES, how); };
    _mine.spoken = ^NSString *(NSUInteger row) { MGSharePlaces *s = me; if (!s) return nil; if (row >= s->_order.count) return nil; MGSharePlace *p = s->_order[row]; return [NSString stringWithFormat:@"%@, %@, %@", p.name, MGShareOpens(p), [NSString stringWithFormat:L(@"%@ of %@"), MGFormatCount(row + 1), MGFormatCount(s->_order.count)]]; };
    _mine.ticked = ^(NSIndexSet *rows) { MGSharePlaces *s = me; if (!s) return; if (rows.firstIndex < s->_order.count) [s star:s->_order[rows.firstIndex] on:NO]; };
    _mine.pressed = ^(NSUInteger row) { MGSharePlaces *s = me; if (!s) return; if (row < s->_order.count) [s leaveWith:s->_order[row]]; };
    _mine.opened = ^{ MGSharePlaces *s = me; if (!s) return; if (s->_mine.selected >= 0) [s leaveWith:s->_order[s->_mine.selected]]; };
    _mine.moved = ^(NSUInteger from, NSUInteger to) {
        MGSharePlaces *s = me; if (!s) return;
        MGSharePlace *p = s->_order[from];
        [s->_order removeObjectAtIndex:from];
        [s->_order insertObject:p atIndex:to];
        MGSharePlace.chosen = s->_order;
        [s refresh];
        s->_mine.selected = to;
    };
    _mine.menuFor = ^NSMenu *(NSUInteger row) { MGSharePlaces *s = me; if (!s) return nil; return row < s->_order.count ? [s menuFor:s->_order[row]] : nil; };
    _others.draw = ^(NSUInteger row, MGGitRow how) {
        MGSharePlaces *s = me; if (!s) return;
        MGSharePlace *p = [s other:row];
        if (p) DrawPlace(p, NO, how);
        else if (row < s->_rows.count) MGGitText(s->_rows[row], NSOffsetRect(how.frame, 0, 3), [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold], how.letters ?: MGTheme.current.dim);
    };
    _others.spoken = ^NSString *(NSUInteger row) { MGSharePlaces *s = me; if (!s) return nil; MGSharePlace *p = [s other:row]; return p ? [NSString stringWithFormat:@"%@, %@", p.name, MGShareOpens(p)] : row < s->_rows.count ? s->_rows[row] : nil; };
    _others.ticked = ^(NSIndexSet *rows) { MGSharePlaces *s = me; if (!s) return; [s star:[s other:rows.firstIndex] on:YES]; };
    _others.pressed = ^(NSUInteger row) { MGSharePlaces *s = me; if (!s) return; MGSharePlace *p = [s other:row]; if (p) [s leaveWith:p]; };
    _others.opened = ^{ MGSharePlaces *s = me; if (!s) return; MGSharePlace *p = [s other:s->_others.selected]; if (p) [s leaveWith:p]; };
    _others.menuFor = ^NSMenu *(NSUInteger row) { MGSharePlaces *s = me; if (!s) return nil; return [s menuFor:[s other:row]]; };

    NSTextField *title = MGLabel(L(@"My places, in this order"), theme.dim);
    title.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    _hint = MGNote(@"");
    _hint.font = [NSFont systemFontOfSize:12];
    [self calm];
    [_mine.heightAnchor constraintEqualToConstant:6 * 32 + 2].active = YES;
    NSMutableArray<NSView *> *left = [@[title, _mine, _hint] mutableCopy];
    if (!MGMailTakesFiles()) {
        _mail = MGLabel(@"", theme.text);
        MGButton *change = [MGButton title:L(@"Change…") run:^{ MGSharePlaces *s = me; if (!s) return; MGAskMail(s->_sheet, ^{ [me refresh]; }); }];
        [left addObject:MGRow(@[_mail, change, MGSpacer()])];
    }
    [left addObject:MGSpacer()];
    NSStackView *a = MGColumn(left), *row = MGRow(@[a, _others]);
    [a setHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    [a.widthAnchor constraintEqualToConstant:360].active = YES;
    [_others.widthAnchor constraintGreaterThanOrEqualToConstant:360].active = YES;
    [_others.heightAnchor constraintGreaterThanOrEqualToConstant:380].active = YES;
    [a.topAnchor constraintEqualToAnchor:_others.topAnchor].active = YES;
    row.spacing = 18;
    MGButton *add = [MGButton title:L(@"Add Your Own…") run:^{
        MGSharePlaces *s = me; if (!s) return;
        [MGSharePlaces add:s->_sheet title:L(@"Your Own Place") name:@"" then:^(NSString *name, NSString *address) {
            MGSharePlaces *s = me; if (!s) return;
            MGSharePlace *p = address ? [MGSharePlace add:name address:address] : nil;
            if (p && s->_order.count < 6) [s star:p on:YES]; else [s refresh];
        }];
    }];
    _sheet = MGSheet(parent, @"square.and.arrow.up", L(@"Places for sharing"), row, NSMakeSize(780, 520), @[[MGButton title:L(@"Done") run:^{ [me leaveWith:nil]; }], add]);
    // Esc closes, although there is nothing to cancel.
    add.keyEquivalent = @"";
    MGButton *hidden = [MGButton title:@"" run:^{ [me leaveWith:nil]; }];
    hidden.keyEquivalent = @"\e";
    hidden.bordered = NO;
    hidden.accessibilityElement = NO;
    hidden.frame = NSZeroRect;
    [_sheet.contentView.superview addSubview:hidden];
    [self refresh];
    [_sheet makeFirstResponder:_mine.table];
    return _sheet;
}

- (NSMenu *)menuFor:(MGSharePlace *)p {
    if (!p) return nil;
    NSMenu *m = [NSMenu new];
    __weak MGSharePlaces *me = self;
    BOOL on = [[_order valueForKey:@"ident"] containsObject:p.ident];
    MGGitItem(m, on ? L(@"Remove from My Places") : L(@"Add to My Places"), on ? @"star.slash" : @"star", ^{ [me star:p on:!on]; });
    if (p.group == MGShareOwn) MGGitItem(m, L(@"Remove from the List"), @"trash", ^{ [MGSharePlace remove:p]; [me refresh]; });
    return m;
}

+ (NSWindow *)add:(NSWindow *)parent title:(NSString *)title name:(NSString *)name then:(void (^)(NSString *, NSString *))then {
    __block NSWindow *sheet;
    NSTextField *called = MGField(name, L(@"Name"), 300), *address = MGField(@"", @"https://", 300), *problem = MGNote(L(@"An address that begins with https://, or a program on this Mac."));
    problem.font = [NSFont systemFontOfSize:12];
    MGButton *program = [MGButton title:L(@"Choose a Program…") run:^{
        NSOpenPanel *open = [NSOpenPanel openPanel];
        open.directoryURL = [NSURL fileURLWithPath:@"/Applications"];
        open.allowedContentTypes = @[UTTypeApplicationBundle];
        [open beginSheetModalForWindow:sheet completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            address.stringValue = open.URL.path;
            if (!called.stringValue.length || [called.stringValue isEqualToString:name]) called.stringValue = [NSFileManager.defaultManager displayNameAtPath:open.URL.path].stringByDeletingPathExtension;
        }];
    }];
    MGButton *add = [MGButton title:L(@"Add") run:^{
        MGSharePlace *p = [MGSharePlace once:called.stringValue address:address.stringValue];
        if (!p) { problem.textColor = [MGTheme.current ink:MGTheme.current.bad]; NSBeep(); [sheet makeFirstResponder:called.stringValue.length ? address : called]; return; }
        MGEndSheet(sheet);
        then(p.name, p.program ?: p.page.absoluteString);
        sheet = nil;
    }];
    MGButton *cancel = [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); sheet = nil; then(nil, nil); }];
    sheet = MGSheet(parent, @"plus", title, MGColumn(@[MGForm(@[@[MGLabel(L(@"Name"), nil), called], @[MGLabel(L(@"Address"), nil), address], @[NSGridCell.emptyContentView, program]]), problem]), NSMakeSize(460, 0), @[add, cancel]);
    [sheet makeFirstResponder:called];
    return sheet;
}
@end
