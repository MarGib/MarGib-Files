// What has changed since the last commit, and the next one.
#import "MGGitPanes.h"
#import "MGEditor.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

/// A field for the message, with a hint while it is empty. The Tab key leaves it.
@interface MGGitMessage : NSTextView
@property (copy) NSString *hint;
@end
@implementation MGGitMessage
- (void)drawRect:(NSRect)dirty {
    [super drawRect:dirty];
    if (self.string.length) return;
    NSRect r = NSInsetRect(self.bounds, self.textContainerInset.width + self.textContainer.lineFragmentPadding, self.textContainerInset.height);
    [self.hint drawInRect:r withAttributes:@{ NSFontAttributeName: self.font, NSForegroundColorAttributeName: MGTheme.current.dim }];
}
- (void)didChangeText { [super didChangeText]; self.needsDisplay = YES; }
- (void)insertTab:(id)sender { [self.window selectNextKeyView:nil]; }
- (void)insertBacktab:(id)sender { [self.window selectPreviousKeyView:nil]; }
@end

@interface MGGitChanges () <NSTextViewDelegate>
@end

@implementation MGGitChanges {
    NSView *_center;
    MGGitFileView *_right;
    NSArray<MGGitChange *> *_files;   // nil until they are known
    NSArray<NSNumber *> *_doubts;
    MGButton *_all, *_commitAndSend;
    MGGitButton *_commit, *_edit, *_restore, *_beside;
    NSTextField *_chosen, *_as;
    MGGitMessage *_message;
}
- (NSView *)center { return _center; }
- (NSView *)right { return _right; }
- (NSArray<NSView *> *)stops { return @[_list.table, _message, _right.diff.documentView]; }
- (MGGitRepo *)repo { return self.host.repo; }

- (instancetype)initWithHost:(id<MGGitHost>)host {
    if (!(self = [super initWithHost:host])) return nil;
    MGTheme *theme = MGTheme.current;
    __weak MGGitChanges *me = self;
    _all = [MGButton new];
    [_all setButtonType:NSButtonTypeSwitch];
    _all.allowsMixedState = YES;
    _all.title = @"";
    _all.accessibilityLabel = L(@"Choose all files");
    _all.block = ^{ [me tickAll]; };
    _chosen = MGLabel(@"", theme.dim);
    NSStackView *top = MGRow(@[_all, _chosen, MGSpacer()]);
    _list = [MGGitList new];
    _list.table.allowsMultipleSelection = YES;
    _list.table.accessibilityLabel = L(@"Changed files");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me drawFile:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spokenFile:row]; };
    _list.tip = ^NSString *(NSUInteger row) { return [me tipOfFile:row]; };
    _list.ticked = ^(NSIndexSet *rows) { [me tick:rows]; };
    _list.chosen = ^{ [me showFile]; };
    _list.opened = ^{ [me edit]; };
    _list.menuFor = ^NSMenu *(NSUInteger row) { return [me menuFor:row]; };

    NSScrollView *field = [NSScrollView new];
    _message = [[MGGitMessage alloc] initWithFrame:NSMakeRect(0, 0, 200, 60)];
    _message.hint = L(@"What did you change, and why?");
    _message.accessibilityLabel = L(@"Message of the commit");
    _message.string = host.repo.draft ?: @"";
    _message.font = MGTheme.font;
    _message.textColor = _message.insertionPointColor = theme.text;
    _message.backgroundColor = theme.surface ?: theme.stripe;
    _message.richText = NO;
    _message.allowsUndo = YES;
    _message.automaticQuoteSubstitutionEnabled = _message.automaticDashSubstitutionEnabled = NO;
    _message.textContainerInset = NSMakeSize(4, 7);
    _message.autoresizingMask = NSViewWidthSizable;
    _message.verticallyResizable = YES;
    _message.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _message.delegate = self;
    field.documentView = _message;
    field.hasVerticalScroller = YES;
    field.autohidesScrollers = YES;
    field.drawsBackground = NO;
    field.borderType = NSNoBorder;
    MGGitBox *frame = [MGGitBox with:field];
    [frame.heightAnchor constraintEqualToConstant:84].active = YES;

    _as = MGNote(@"");
    _as.textColor = theme.dim;
    _commit = MGGitPush(@"", nil, ^{ [me commitAndSend:NO]; });
    _commitAndSend = MGGitPush(L(@"Commit and Send"), nil, ^{ [me commitAndSend:YES]; });
    NSStackView *buttons = [NSStackView stackViewWithViews:@[_commit, _commitAndSend]];
    _commit.title = [NSString stringWithFormat:L(@"Commit (%lu)"), 888ul];   // room for the longest
    if (buttons.fittingSize.width > 276) { buttons.orientation = NSUserInterfaceLayoutOrientationVertical; buttons.spacing = 4; for (NSView *v in buttons.views) [v.widthAnchor constraintEqualToAnchor:buttons.widthAnchor].active = YES; }
    else buttons.distribution = NSStackViewDistributionFillEqually;
    _center = MGGitBelow(@[top, _list, MGGitRule(), frame, buttons, _as], @[@14, @0, @0, @10, @10, @13], 9, 7, 11);

    _edit = MGGitPush(L(@"Edit"), @"pencil", ^{ [me edit]; });
    _edit.toolTip = [L(@"Edit") stringByAppendingString:@" (F4)"];
    _restore = MGGitPush(L(@"Restore…"), @"arrow.uturn.backward", ^{ [me restore]; });
    _restore.toolTip = L(@"Restore Last Version…");
    _beside = MGGitPush(L(@"Side by Side"), @"rectangle.split.2x1", ^{ [me compare]; });
    _beside.toolTip = [L(@"Side by Side") stringByAppendingString:@" (⌘E)"];
    _right = [[MGGitFileView alloc] initWithButtons:@[_edit, _restore, _beside]];
    [self showFiles];
    return self;
}

- (void)keepDraft { self.repo.draft = _message.string; }

#pragma mark Rows

- (void)drawFile:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _files.count) return;
    enum { Box = 14 };
    NSRect r = how.frame;
    MGGitTick(NSMakeRect(r.origin.x + 3, floor(NSMidY(r) - Box / 2), Box, Box), [self isTicked:row], how.letters);
    BOOL doubt = _doubts[row].integerValue || _files[row].isPartlyPrepared;
    how.frame = NSMakeRect(r.origin.x + 27, r.origin.y, r.size.width - 27 - (doubt ? 20 : 0), r.size.height);
    MGGitFile(_files[row], how);
    if (doubt) MGGitSymbol(@"exclamationmark.triangle", NSMakeRect(NSMaxX(r) - 14, r.origin.y, 14, r.size.height), 11, how.letters ?: [MGTheme.current ink:MGTheme.current.warn]);
}
- (NSString *)spokenFile:(NSUInteger)row {
    if (row >= _files.count) return nil;
    NSString *note = [self noteOf:row];
    return [NSString stringWithFormat:@"%@, %@%@", MGGitSpoken(_files[row]), [self isTicked:row] ? L(@"chosen|file") : L(@"not chosen|file"), note ? [@", " stringByAppendingString:note] : @""];
}
- (NSString *)tipOfFile:(NSUInteger)row {
    if (row >= _files.count) return nil;
    NSString *note = [self noteOf:row];
    return note ? [NSString stringWithFormat:@"%@\n%@", _files[row].path, note] : _files[row].path;
}
- (NSString *)noteOf:(NSUInteger)row {
    switch ((MGGitDoubt)_doubts[row].integerValue) {
        case MGGitDoubtSecret: return L(@"This looks like a file with a password or a key, so it is not chosen by itself. What was sent once can be read by others.");
        case MGGitDoubtLarge: return L(@"This file is very large, so it is not chosen by itself. GitHub refuses files over 100 MB.");
        case MGGitDoubtFolder: return L(@"This folder is a repository of its own or has very many new files, so it is not chosen by itself.");
        default: return _files[row].isPartlyPrepared ? L(@"Another program has prepared only a part of the changes. Here the file goes in whole.") : nil;
    }
}
- (NSMenu *)menuFor:(NSUInteger)row {
    if (![_list.table.selectedRowIndexes containsIndex:row]) { _list.selected = row; [self showFile]; }
    __weak MGGitChanges *me = self;
    NSString *path = _files[row].path;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    MGGitItem(menu, L(@"Open in the Window of Differences"), @"rectangle.split.2x1", ^{ [me compare]; });
    MGGitItem(menu, L(@"Edit"), @"pencil", _edit.enabled ? ^{ [me edit]; } : nil);
    MGGitItem(menu, L(@"Copy Path"), @"doc.on.clipboard", ^{ MGCopyText([me.repo.place.root stringByAppendingPathComponent:path]); });
    [menu addItem:NSMenuItem.separatorItem];
    MGGitItem(menu, L(@"Restore Last Version…"), @"arrow.uturn.backward", _restore.enabled ? ^{ [me restore]; } : nil);
    return menu;
}

#pragma mark Files

/// New folders are opened up, so that nobody commits something unseen.
- (void)update {
    MGGitRepo *repo = self.repo;
    MGGitStatus *status = repo.status;
    MGGit *git = repo.git;
    if (!status) { _files = nil; [self showFiles]; return; }
    __block NSArray *files, *doubts;
    [repo run:^{
        NSMutableArray *all = [NSMutableArray array];
        files = ([git withNewFiles:status error:nil] ?: status).changes;
        for (MGGitChange *c in files) [all addObject:@([git doubt:c])];
        doubts = all;
    } then:^{
        if (repo.status != status) return;   // there is something newer
        if (!self.wanted) self.wanted = self.file.path;
        self->_files = files;
        self->_doubts = doubts;
        [self showFiles];
    }];
}
- (MGGitChange *)file { NSInteger row = _list.selected; return row >= 0 && row < (NSInteger)_files.count ? _files[row] : nil; }

- (void)showFiles {
    _list.count = _files.count;
    if (_files) {
        NSUInteger row = self.wanted ? [_files indexOfObjectPassingTest:^BOOL(MGGitChange *c, NSUInteger i, BOOL *stop) { return [c.path isEqualToString:self.wanted]; }] : NSNotFound;
        if (row == NSNotFound) row = MIN((NSUInteger)MAX(0, _list.selected), MAX(_files.count, 1u) - 1);
        if (_list.table.selectedRowIndexes.count < 2) _list.selected = _files.count ? row : -1;
        self.wanted = nil;
    }
    NSString *trouble = self.host.trouble;
    [_list say:trouble ?: _files ? L(@"Nothing has changed since the last commit.") : L(@"Git is looking for changes…") symbol:trouble ? @"exclamationmark.triangle" : _files ? @"checkmark.circle" : @"hourglass"];
    [self showTicks];
    [self showFile];
}

- (BOOL)isTicked:(NSUInteger)row {
    NSNumber *own = self.repo.choices[_files[row].path];
    return own ? own.boolValue : !_doubts[row].integerValue;
}
- (NSArray<MGGitChange *> *)tickedFiles {
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger i = 0; i < _files.count; i++) if ([self isTicked:i]) [all addObject:_files[i]];
    return all;
}
/// All of them the same: ticked, unless they are already.
- (void)tick:(NSIndexSet *)rows {
    __block BOOL all = YES;
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (i < self->_files.count) all &= [self isTicked:i]; }];
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (i < self->_files.count) self.repo.choices[self->_files[i].path] = @(!all); }];
    [self showTicks];
}
- (void)tickAll {
    // What was left out for a reason stays out; it wants a click of its own.
    NSUInteger sure = 0, ticked = self.tickedFiles.count;
    for (NSNumber *d in _doubts) sure += !d.integerValue;
    BOOL on = ticked < sure;
    for (NSUInteger i = 0; i < _files.count; i++) self.repo.choices[_files[i].path] = @(on && (!_doubts[i].integerValue || [self isTicked:i]));
    [self showTicks];
}

- (void)showTicks {
    NSUInteger ticked = self.tickedFiles.count, all = _files.count;
    _all.state = !ticked ? NSControlStateValueOff : ticked == all ? NSControlStateValueOn : NSControlStateValueMixed;
    _all.enabled = all > 0;
    _chosen.stringValue = all ? [NSString stringWithFormat:L(@"Chosen: %lu of %lu"), (unsigned long)ticked, (unsigned long)all] : @"";
    [_list.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; }];
    [self showButtons];
}

- (void)textDidChange:(NSNotification *)n { [self showButtons]; }

- (void)showButtons {
    id<MGGitHost> host = self.host;
    MGGitRepo *repo = host.repo;
    NSUInteger ticked = self.tickedFiles.count;
    BOOL said = [_message.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0, busy = host.isBusy && !host.isSpeaking;
    BOOL can = ticked && said && !busy && !repo.look.unfinished;
    _commit.title = [NSString stringWithFormat:L(@"Commit (%lu)"), (unsigned long)ticked];
    _commit.enabled = can;
    _commitAndSend.enabled = can && !host.isSpeaking && repo.hasServer;
    _commit.stressed = [MGGitWork nextFor:repo] == MGGitNextCommit;
    _commit.toolTip = ticked && !said && !busy ? L(@"Write first what you have changed.") : L(@"Records the chosen files on this Mac (⌘Return)");
    NSString *stays = repo.hasServer ? L(@"It stays on this Mac until you send it.") : L(@"The repository is only on this Mac.");
    _as.stringValue = repo.look.unfinished ? L(@"A merge or something like it was begun here and is not finished. Finish it in Terminal first.")
        : host.author ? [NSString stringWithFormat:@"%@\n%@", [NSString stringWithFormat:L(@"As %@"), host.mail.length ? [NSString stringWithFormat:@"%@, %@", host.author, host.mail] : host.author], stays] : stays;
    MGGitChange *c = self.file;
    _edit.enabled = c && !c.isFolder && c.sign != MGSignDeleted;
    _restore.enabled = !busy && self.restorable.count > 0;
    _beside.enabled = c && !c.isFolder;
}

- (void)commitAndSend:(BOOL)send {
    if (!_commit.enabled || (send && !_commitAndSend.enabled)) return;
    NSArray *files = self.tickedFiles;
    NSString *message = _message.string;
    id<MGGitHost> host = self.host;
    MGGitRepo *repo = host.repo;
    [MGGitWork authorOf:repo in:host.window then:^{
        [host say:L(@"Committing…")];
        [host work:^BOOL(MGGit *git, NSError **error) { return [git commit:files message:message error:error]; } then:^(BOOL done) {
            if (!done) { [host say:nil]; return; }   // the message stays
            for (MGGitChange *c in files) [repo.choices removeObjectForKey:c.path];
            repo.draft = @"";
            if ([self->_message.string isEqualToString:message]) self->_message.string = @"";
            self->_message.needsDisplay = YES;
            [self showButtons];
            [host say:[NSString stringWithFormat:L(@"Committed, files: %lu"), (unsigned long)files.count]];
            if (send) [host server:MGGitSend then:nil];
        }];
    }];
}

#pragma mark The file on the right

- (void)showFile {
    MGGitChange *c = self.file;
    NSString *note = c ? [self noteOf:_list.selected] : nil;
    _right.note.stringValue = note ?: @"";
    _right.note.hidden = !note;
    [self showButtons];
    MGGit *git = self.repo.git;
    [_right show:c of:self.repo with:^MGGitDiff *(NSError **error) { return [git diff:c from:@"HEAD" to:nil whole:YES ignoreSpaces:NO error:error]; }];
}
- (void)compare {
    NSString *file = self.file.path;
    if (self.repo.status.changes.count) [MGGitCompare open:self.repo from:MGGitVersion.last to:MGGitVersion.disk paths:nil file:file];
}
- (void)edit {
    MGGitChange *c = self.file;
    if (!c || !_edit.enabled) return;
    __weak NSWindow *window = self.host.window;
    [MGEditor open:[self.repo.place.root stringByAppendingPathComponent:c.path] editing:YES failed:^(NSError *error) { MGShowError(window, error); }];
}

/// Of the selected files those that have a last version.
- (NSArray<MGGitChange *> *)restorable {
    NSMutableArray *all = [NSMutableArray array];
    [_list.table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (i < self->_files.count && self->_files[i].canRestore) [all addObject:self->_files[i]]; }];
    return all;
}
- (void)restore {
    NSArray<MGGitChange *> *files = self.restorable;
    if (!files.count) return;
    id<MGGitHost> host = self.host;
    [MGGitWork restore:files of:self.repo in:host.window then:^(MGAction *action) {
        [host record:action];
        [host say:[NSString stringWithFormat:L(@"Restored, files: %lu"), (unsigned long)files.count]];
    }];
}
@end
