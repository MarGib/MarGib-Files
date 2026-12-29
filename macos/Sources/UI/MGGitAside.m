// Changes that wait for later: a list of them, and on the right the files of one and what is different in them.
#import "MGGitPanes.h"
#import "MGLocalization.h"

@implementation MGGitAside {
    NSView *_center, *_right;
    NSArray<MGGitShelved *> *_all;
    MGGitShelved *_shown;
    NSArray<MGGitChange *> *_touched;
    NSTextField *_name, *_about;
    NSButton *_keep;
    MGGitButton *_back, *_delete;
    MGGitFileView *_file;
}
- (NSView *)center { return _center; }
- (NSView *)right { return _right; }
- (NSArray<NSView *> *)stops { return @[_list.table, _files.table, _file.diff.documentView]; }
- (MGGitRepo *)repo { return self.host.repo; }

static NSString *Name(MGGitShelved *s) { return s.message.length ? s.message : L(@"Without a description"); }
static NSString *About(MGGitShelved *s) { NSString *when = MGGitWhen(s.commit.time); return s.branch.length ? [NSString stringWithFormat:@"%@  ·  %@", s.branch, when] : when; }

- (instancetype)initWithHost:(id<MGGitHost>)host {
    if (!(self = [super initWithHost:host])) return nil;
    MGTheme *theme = MGTheme.current;
    __weak MGGitAside *me = self;
    _list = [MGGitList new];
    _list.rowHeight = MGTheme.rowHeight * 1.8;
    _list.table.accessibilityLabel = L(@"Put Aside|git");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me draw:row how:how]; };
    _list.spoken = _list.tip = ^NSString *(NSUInteger row) { MGGitAside *a = me; return a && row < a->_all.count ? [NSString stringWithFormat:@"%@\n%@", Name(a->_all[row]), About(a->_all[row])] : nil; };
    _list.chosen = ^{ [me show]; };
    _list.menuFor = ^NSMenu *(NSUInteger row) { return [me menuFor:row]; };
    _keep = MGCheckbox(L(@"Keep it here as well"), NO);
    _back = MGGitPush(L(@"Bring Back"), @"tray.and.arrow.up", ^{ [me bringBack]; });
    _back.stressed = YES;
    _delete = MGGitPush(L(@"Delete…"), @"trash", ^{ [me remove]; });
    _delete.imageHugsTitle = YES;
    NSStackView *buttons = [NSStackView stackViewWithViews:@[_back, _delete]];
    buttons.distribution = NSStackViewDistributionFillEqually;
    _center = MGGitBelow(@[_list, MGGitRule(), _keep, buttons], @[@0, @0, @12, @10], 6, 9, 11);

    _name = MGNote(@"");
    _name.textColor = theme.text;
    _name.font = [NSFont systemFontOfSize:NSFont.systemFontSize + 1 weight:NSFontWeightSemibold];
    _about = MGLabel(@"", theme.dim);
    _files = [MGGitList new];
    _files.table.accessibilityLabel = L(@"Changed files");
    _files.draw = ^(NSUInteger row, MGGitRow how) { MGGitAside *a = me; if (a && row < a->_touched.count) MGGitFile(a->_touched[row], how); };
    _files.spoken = ^NSString *(NSUInteger row) { MGGitAside *a = me; return a && row < a->_touched.count ? MGGitSpoken(a->_touched[row]) : nil; };
    _files.tip = ^NSString *(NSUInteger row) { MGGitAside *a = me; return a && row < a->_touched.count ? a->_touched[row].path : nil; };
    _files.chosen = ^{ [me showFile]; };
    _file = [[MGGitFileView alloc] initWithButtons:@[]];
    NSStackView *head = MGColumn(@[_name, _about]);
    head.spacing = 4;
    [_name.widthAnchor constraintEqualToAnchor:head.widthAnchor].active = YES;
    _right = MGGitBelow(@[head, MGGitRule(), _files, MGGitRule(), _file], @[@14, @0, @0, @0, @0], 11, 0, 0);
    ((NSLayoutConstraint *)[_right.constraints filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSLayoutConstraint *c, id x) { return c.firstAttribute == NSLayoutAttributeTop && c.secondItem == head; }]].firstObject).constant = 9;
    [_files.heightAnchor constraintEqualToAnchor:_right.heightAnchor multiplier:0.21].active = YES;
    [self update];
    return self;
}

- (void)draw:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _all.count) return;
    NSRect r = how.frame;
    CGFloat half = floor(r.size.height / 2);
    MGGitCut(Name(_all[row]), NSMakeRect(r.origin.x, r.origin.y + 2, r.size.width, half), MGTheme.font, how.letters ?: MGTheme.current.text, NSLineBreakByTruncatingTail);
    MGGitCut(About(_all[row]), NSMakeRect(r.origin.x, r.origin.y + half - 1, r.size.width, half), MGTheme.digits, how.letters ? [how.letters colorWithAlphaComponent:0.9] : MGTheme.current.dim, NSLineBreakByTruncatingTail);
}
- (NSMenu *)menuFor:(NSUInteger)row {
    __weak MGGitAside *me = self;
    _list.selected = row;
    [self show];
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    BOOL can = _back.enabled;
    MGGitItem(menu, L(@"Bring Back"), @"tray.and.arrow.up", can ? ^{ [me bringBack]; } : nil);
    MGGitItem(menu, L(@"Delete…"), @"trash", can ? ^{ [me remove]; } : nil);
    return menu;
}

- (void)update {
    NSArray<MGGitShelved *> *all = self.host.shelved;
    if (all == _all && all) { [self showButtons]; return; }
    NSUInteger row = [[all valueForKeyPath:@"commit.identifier"] indexOfObject:_shown.commit.identifier ?: @""];
    _all = all;
    _list.count = all.count;
    _list.selected = !all.count ? -1 : row == NSNotFound || !row ? 0 : (NSInteger)row;
    [self show];
}
- (MGGitShelved *)current { NSInteger row = _list.selected; return row >= 0 && row < (NSInteger)_all.count ? _all[row] : nil; }
- (void)showButtons { _back.enabled = _delete.enabled = self.current && !self.host.isBusy && !self.repo.look.unfinished; }

- (void)show {
    MGGitShelved *entry = self.current;
    BOOL same = [entry.commit.identifier isEqualToString:_shown.commit.identifier];
    _shown = entry;
    [self showButtons];
    if (same) return;
    _name.stringValue = entry ? Name(entry) : @"";
    _about.stringValue = entry ? About(entry) : @"";
    MGGit *git = self.repo.git;
    __block NSArray *files;
    if (!entry) { [self showFiles:nil]; return; }
    [self.repo run:^{ if (self->_shown == entry) files = [git filesOfShelved:entry error:nil]; } then:^{ if (self->_shown == entry) [self showFiles:files]; }];
}
- (void)showFiles:(NSArray<MGGitChange *> *)files {
    _touched = files;
    _files.count = files.count;
    _files.selected = files.count ? 0 : -1;
    [self showFile];
}
- (void)showFile {
    NSInteger row = _files.selected;
    MGGitChange *c = row >= 0 && row < (NSInteger)_touched.count ? _touched[row] : nil;
    MGGitShelved *entry = _shown;
    MGGit *git = self.repo.git;
    [_file show:c of:self.repo with:^MGGitDiff *(NSError **error) { return [git diff:c inShelved:entry error:error]; }];
}

- (void)bringBack {
    MGGitShelved *entry = self.current;
    id<MGGitHost> host = self.host;
    if (!entry || !_back.enabled) return;
    BOOL keep = _keep.state != 0;
    __block MGGitUnshelved result;
    [host work:^BOOL(MGGit *git, NSError **error) { return (result = [git unshelve:entry keep:keep error:error]) != MGGitUnshelvedNot; } then:^(BOOL done) {
        if (!done) return;
        self->_keep.state = 0;
        if (result == MGGitUnshelvedConflict) { host.page = MGGitPageConflicts; [host say:L(@"Your own changes do not fit any more. Choose what stays.")]; return; }
        host.page = MGGitPageChanges;
        [host say:result == MGGitUnshelvedWhole ? L(@"The changes are back.") : L(@"Your changes are still put aside.")];
    }];
}
- (void)remove {
    MGGitShelved *entry = self.current;
    id<MGGitHost> host = self.host;
    if (!entry || !_delete.enabled) return;
    MGAsk(host.window, L(@"Delete Changes Put Aside"), [NSString stringWithFormat:@"%@\n%@\n\n%@", Name(entry), About(entry), [NSString stringWithFormat:L(@"Files: %@"), MGFormatCount(_touched.count)]], @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) {
        if (!i) [host work:^BOOL(MGGit *git, NSError **error) { return [git dropShelved:entry error:error]; } then:^(BOOL done) { if (done) [host sayDone:L(@"Changes put aside were deleted.")]; }];
    });
}
@end
