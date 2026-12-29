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
    NSDictionary<NSString *, NSNumber *> *_sizes;   // of large ones
    MGButton *_all, *_commitAndSend;
    MGGitButton *_commit, *_edit, *_restore, *_beside;
    NSTextField *_chosen, *_as, *_length;
    MGGitMessage *_message;
    MGButton *_amend, *_recent;
    MGGitButton *_putAside;
    MGGitLast _last;          // whether the last commit can be corrected, and its description
    NSString *_lastWords;
    NSString *_typed;         // what was written before that
    NSString *_template;      // what a description begins with
    MGGitPatch *_patch;       // the parts of the file on the right, nil when it only goes in whole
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
    _putAside = MGGitPush(L(@"Put Aside"), @"tray.and.arrow.down", ^{ [me putAside]; });
    _putAside.toolTip = L(@"Put Aside for Later…");
    NSStackView *top = MGRow(@[_all, _chosen, MGSpacer(), _putAside]);
    _list = [MGGitList new];
    _list.table.allowsMultipleSelection = YES;
    _list.table.accessibilityLabel = L(@"Changed files");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me drawFile:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spokenFile:row]; };
    _list.tip = ^NSString *(NSUInteger row) { return [me tipOfFile:row]; };
    _list.ticked = ^(NSIndexSet *rows) { [me tick:rows]; };
    _list.heightOf = ^CGFloat(NSUInteger row) { return MGTheme.rowHeight * ([me warningOf:row] ? 1.8 : 1); };
    _list.touched = ^BOOL(NSUInteger row, NSPoint at, NSSize size) {
        if (!NSPointInRect(at, [me ignoreIn:NSMakeRect(12, 0, size.width - 24, size.height) row:row])) return NO;
        [me ignore:row ending:NO];
        return YES;
    };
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

    _amend = [MGButton title:L(@"Correct the last commit") run:^{ [me amendChanged]; }];
    [_amend setButtonType:NSButtonTypeSwitch];
    [_amend setContentCompressionResistancePriority:400 forOrientation:NSLayoutConstraintOrientationHorizontal];
    ((NSButtonCell *)_amend.cell).lineBreakMode = NSLineBreakByTruncatingTail;
    _length = MGLabel(@"", [theme ink:theme.warn]);
    _length.font = MGTheme.digits;
    _recent = [MGButton symbol:@"clock.arrow.circlepath" tip:L(@"Recent Descriptions") run:^{ [me showRecent]; }];
    NSStackView *more = MGRow(@[_amend, MGSpacer(), _length, _recent]);
    _as = MGNote(@"");
    _as.textColor = theme.dim;
    _commit = MGGitPush(@"", nil, ^{ [me commitAndSend:NO]; });
    _commitAndSend = MGGitPush(L(@"Commit and Send"), nil, ^{ [me commitAndSend:YES]; });
    NSStackView *buttons = [NSStackView stackViewWithViews:@[_commit, _commitAndSend]];
    _commit.title = [NSString stringWithFormat:L(@"Commit (%lu)"), 888ul];   // room for the longest
    if (buttons.fittingSize.width > 276) { buttons.orientation = NSUserInterfaceLayoutOrientationVertical; buttons.spacing = 4; for (NSView *v in buttons.views) [v.widthAnchor constraintEqualToAnchor:buttons.widthAnchor].active = YES; }
    else buttons.distribution = NSStackViewDistributionFillEqually;
    _center = MGGitBelow(@[top, _list, MGGitRule(), frame, more, buttons, _as], @[@14, @0, @0, @10, @12, @10, @13], 9, 7, 11);

    _edit = MGGitPush(L(@"Edit"), @"pencil", ^{ [me edit]; });
    _edit.toolTip = [L(@"Edit") stringByAppendingString:@" (F4)"];
    _restore = MGGitPush(L(@"Restore…"), @"arrow.uturn.backward", ^{ [me restore]; });
    _restore.toolTip = L(@"Restore Last Version…");
    _beside = MGGitPush(L(@"Side by Side"), @"rectangle.split.2x1", ^{ [me compare]; });
    _beside.toolTip = [L(@"Side by Side") stringByAppendingString:@" (⌘E)"];
    _right = [[MGGitFileView alloc] initWithButtons:@[_edit, _restore, _beside]];
    _right.diff.boxPressed = ^(NSUInteger part) { [me press:part]; };
    [self showFiles];
    return self;
}

- (void)keepDraft { self.repo.draft = _amend.state ? _typed : [_message.string copy]; }

#pragma mark The description

/// What was written; "" also for a template that nobody has filled in.
- (NSString *)words {
    NSString *text = [_message.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!_template.length || _amend.state) return text;
    text = [MGGit withoutComments:text];
    return [text isEqualToString:[MGGit withoutComments:_template]] ? @"" : text;
}
- (void)write:(NSString *)text { _message.string = text ?: @""; [_message didChangeText]; }
- (void)putBack:(NSString *)message {
    if (_amend.state) return;
    NSString *now = self.words;
    [self write:now.length ? [NSString stringWithFormat:@"%@\n\n%@", message, now] : message];
}
- (void)useTemplate:(NSString *)text {
    if (_template == text || [_template isEqualToString:text]) return;
    if (!_amend.state && (!_message.string.length || [_message.string isEqualToString:_template])) [self write:text];
    _template = text;
}

- (void)showRecent {
    MGGit *git = self.repo.git;
    __block NSArray<NSString *> *all;
    [self.repo run:^{ all = [git messages:nil]; } then:^{
        if (!all.count) { [self.host say:L(@"You have written no descriptions here yet.")]; return; }
        NSMenu *menu = [NSMenu new];
        menu.autoenablesItems = NO;
        for (NSString *text in all) {
            NSString *first = [text componentsSeparatedByString:@"\n"].firstObject;
            if (first.length > 70) first = [[first substringToIndex:[first rangeOfComposedCharacterSequenceAtIndex:69].location] stringByAppendingString:@"…"];
            MGGitItem(menu, first, nil, ^{
                if (self.words.length) [self->_message insertText:text replacementRange:self->_message.selectedRange]; else [self write:text];
                [self.host.window makeFirstResponder:self->_message];
            }).toolTip = text;
        }
        NSView *at = self->_recent;
        [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, at.flipped ? NSMaxY(at.bounds) + 4 : -4) inView:at];
    }];
}

- (void)setLast:(MGGitLast)last words:(NSString *)words {
    _last = last;
    _lastWords = words;
    _amend.hidden = last == MGGitLastNone || last == MGGitLastUnknown;
    _amend.toolTip = last == MGGitLastSent ? L(@"This commit is already on the server. Make a new one.") : last == MGGitLastMerge ? L(@"This commit joins two branches, so it cannot be corrected here.") : nil;
    if (last != MGGitLastFree && _amend.state) { _amend.state = 0; [self amendChanged]; }
}
- (void)amendChanged {
    if (_amend.state) { _typed = [_message.string copy]; [self write:_lastWords]; }
    else { [self write:_typed]; _typed = nil; }
}

#pragma mark Rows

- (void)drawFile:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _files.count) return;
    enum { Box = 14 };
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame, whole = r;
    NSString *warning = [self warningOf:row];
    if (warning) r.size.height = MGTheme.rowHeight;
    MGGitTick(NSMakeRect(r.origin.x + 3, floor(NSMidY(r) - Box / 2), Box, Box), self.repo.parts[_files[row].path] ? NSControlStateValueMixed : [self isTicked:row], how.letters);
    BOOL prepared = !warning && _files[row].isPartlyPrepared;
    NSRect button = [self ignoreIn:whole row:row];
    how.frame = NSMakeRect(r.origin.x + 27, r.origin.y, (warning ? NSMinX(button) - 8 - r.origin.x : r.size.width - (prepared ? 20 : 0)) - 27, r.size.height);
    MGGitFile(_files[row], how);
    NSColor *tone = how.letters ?: [theme ink:theme.warn];
    if (prepared) MGGitSymbol(@"exclamationmark.triangle", NSMakeRect(NSMaxX(r) - 14, r.origin.y, 14, r.size.height), 11, tone);
    if (!warning) return;
    NSRect line = NSMakeRect(r.origin.x + 27, NSMaxY(r) - 2, r.size.width - 27, NSMaxY(whole) - NSMaxY(r) - 2);
    MGGitSymbol(@"exclamationmark.triangle", NSMakeRect(line.origin.x - 1, line.origin.y, 14, line.size.height), 10, tone);
    MGGitCut(warning, NSMakeRect(line.origin.x + 19, line.origin.y, line.size.width - 19, line.size.height), MGTheme.digits, tone, NSLineBreakByTruncatingTail);
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(button, 0.5, 0.5) xRadius:5 yRadius:5];
    [how.letters ? [how.letters colorWithAlphaComponent:0.5] : theme.border set];
    [shape stroke];
    NSFont *font = MGTheme.digits;
    CGFloat wide = [L(@"Ignore") sizeWithAttributes:@{ NSFontAttributeName: font }].width;
    MGGitText(L(@"Ignore"), NSMakeRect(NSMidX(button) - wide / 2, button.origin.y, wide + 4, button.size.height), font, how.letters ?: theme.text);
}
/// Why a file is not chosen by itself, in some words; nil for the others.
- (NSString *)warningOf:(NSUInteger)row {
    switch (row < _doubts.count ? (MGGitDoubt)_doubts[row].integerValue : MGGitDoubtNone) {
        case MGGitDoubtSecret: return L(@"May hold passwords or keys");
        case MGGitDoubtKey: return L(@"Holds something that looks like a key");
        case MGGitDoubtLarge: return [NSString stringWithFormat:L(@"Large file, %@. GitHub takes up to 100 MB."), MGFormatBytes(_sizes[_files[row].path].longLongValue)];
        case MGGitDoubtFolder: return L(@"A repository of its own, or very many files");
        default: return nil;
    }
}
/// The button at the end of a row with a warning.
- (NSRect)ignoreIn:(NSRect)r row:(NSUInteger)row {
    if (![self warningOf:row]) return NSZeroRect;
    CGFloat wide = ceil([L(@"Ignore") sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 16, high = MIN(18, MGTheme.rowHeight - 4);
    return NSMakeRect(NSMaxX(r) - wide, r.origin.y + floor((MGTheme.rowHeight - high) / 2) + 1, wide, high);
}
- (NSString *)spokenFile:(NSUInteger)row {
    if (row >= _files.count) return nil;
    NSString *note = [self noteOf:row];
    return [NSString stringWithFormat:@"%@, %@%@", MGGitSpoken(_files[row]), self.repo.parts[_files[row].path] ? L(@"chosen in part|file") : [self isTicked:row] ? L(@"chosen|file") : L(@"not chosen|file"), note ? [@", " stringByAppendingString:note] : @""];
}
- (NSString *)tipOfFile:(NSUInteger)row {
    if (row >= _files.count) return nil;
    NSString *note = [self noteOf:row];
    return note ? [NSString stringWithFormat:@"%@\n%@", _files[row].path, note] : _files[row].path;
}
- (NSString *)noteOf:(NSUInteger)row {
    switch ((MGGitDoubt)_doubts[row].integerValue) {
        case MGGitDoubtSecret: return L(@"This looks like a file with a password or a key, so it is not chosen by itself. What was sent once can be read by others.");
        case MGGitDoubtKey: return L(@"A line that is new here looks like a key, so the file is not chosen by itself. What was sent once can be read by others.");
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
    MGGitItem(menu, L(@"Ignore"), @"eye.slash", ^{ [me ignore:row ending:NO]; });
    NSString *ending = _files[row].isUntracked && !_files[row].isFolder ? [MGGit patternForEndingOf:path] : nil;
    if (ending) MGGitItem(menu, [NSString stringWithFormat:L(@"Ignore All %@"), ending], nil, ^{ [me ignore:row ending:YES]; });
    MGGitItem(menu, L(@"Restore Last Version…"), @"arrow.uturn.backward", _restore.enabled ? ^{ [me restore]; } : nil);
    return menu;
}

- (void)ignore:(NSUInteger)row ending:(BOOL)ending {
    if (row >= _files.count || self.host.isBusy) return;
    MGGitChange *c = _files[row];
    [MGGitWork ignore:c.path ending:ending kept:!c.isUntracked of:self.repo in:self.host.window then:^(NSString *pattern) { [self.host say:[NSString stringWithFormat:L(@"Added to .gitignore: %@"), pattern]]; }];
}

#pragma mark Files

/// New folders are opened up, so that nobody commits something unseen.
- (void)update {
    MGGitRepo *repo = self.repo;
    MGGitStatus *status = repo.status;
    MGGit *git = repo.git;
    if (!status) { _files = nil; [self showFiles]; return; }
    __block NSArray *files, *doubts;
    __block NSDictionary *sizes;
    __block NSString *template, *words;
    __block MGGitLast last;
    [repo run:^{
        NSMutableArray *all = [NSMutableArray array];
        NSMutableDictionary *large = [NSMutableDictionary dictionary];
        files = ([git withNewFiles:status error:nil] ?: status).changes;
        NSSet *keys = [git withKeys:files error:nil];
        for (MGGitChange *c in files) {
            MGGitDoubt doubt = [git doubt:c];
            [all addObject:@(doubt ?: [keys containsObject:c.path] ? MGGitDoubtKey : MGGitDoubtNone)];
            if (doubt == MGGitDoubtLarge) large[c.path] = [NSFileManager.defaultManager attributesOfItemAtPath:[git.place.root stringByAppendingPathComponent:c.path] error:nil][NSFileSize];
        }
        doubts = all;
        sizes = large;
        NSString *message;
        last = [git last:&message error:nil];
        words = message;
        template = [git template:nil];
    } then:^{
        if (repo.status != status) return;   // there is something newer
        if (!self.wanted) self.wanted = self.file.path;
        self->_files = files;
        self->_doubts = doubts;
        self->_sizes = sizes;
        [self useTemplate:template];
        [self setLast:last words:words];
        NSSet *there = [NSSet setWithArray:[files valueForKey:@"path"]];
        for (NSString *path in repo.parts.allKeys) if (![there containsObject:path]) [repo.parts removeObjectForKey:path];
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
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (i < self->_files.count) all &= [self isTicked:i] && !self.repo.parts[self->_files[i].path]; }];
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (i < self->_files.count) self.repo.choices[self->_files[i].path] = @(!all); }];
    [self forgetParts:rows];
    [self showTicks];
}
- (void)tickAll {
    // What was left out for a reason stays out; it wants a click of its own.
    NSUInteger sure = 0, ticked = self.tickedFiles.count;
    for (NSNumber *d in _doubts) sure += !d.integerValue;
    BOOL on = ticked < sure || self.repo.parts.count;
    for (NSUInteger i = 0; i < _files.count; i++) self.repo.choices[_files[i].path] = @(on && (!_doubts[i].integerValue || [self isTicked:i]));
    [self forgetParts:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _files.count)]];
    [self showTicks];
}
- (void)forgetParts:(NSIndexSet *)rows {
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (i < self->_files.count) [self.repo.parts removeObjectForKey:self->_files[i].path]; }];
    [self showParts];
}

#pragma mark Parts of a file

/// The boxes in the text follow the list.
- (void)showParts {
    MGGitChange *c = _right.file;
    NSArray<MGDiffLine *> *lines = _right.diff.diff.lines;
    NSUInteger row = c ? [_files indexOfObjectPassingTest:^BOOL(MGGitChange *f, NSUInteger i, BOOL *stop) { return [f.path isEqualToString:c.path]; }] : NSNotFound;
    if (!_patch || ![_patch.change.path isEqualToString:c.path] || row == NSNotFound || !lines.count) { [_right.diff setBoxes:nil ticked:nil]; return; }
    NSMutableArray *at = [NSMutableArray array];
    for (NSUInteger part = 0, i = 0; part < _patch.count; part++) {
        NSUInteger old, new;
        [_patch first:part old:&old new:&new];
        while (i < lines.count && !(lines[i].kind == MGLineRemoved && old && lines[i].old == old) && !(lines[i].kind == MGLineAdded && new && lines[i].new == new)) i++;
        if (i == lines.count) { [_right.diff setBoxes:nil ticked:nil]; return; }   // the file has changed between the two answers
        [at addObject:@(i)];
    }
    MGGitPatch *own = self.repo.parts[c.path];
    [_right.diff setBoxes:at ticked:own ? own.chosen : [self isTicked:row] ? [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, at.count)] : NSIndexSet.indexSet];
}
- (void)press:(NSUInteger)part {
    NSString *path = _patch.change.path;
    MGGitRepo *repo = self.repo;
    NSUInteger row = [_files indexOfObjectPassingTest:^BOOL(MGGitChange *f, NSUInteger i, BOOL *stop) { return [f.path isEqualToString:path]; }];
    if (!path || row == NSNotFound) return;
    NSIndexSet *all = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _patch.count)];
    NSMutableIndexSet *chosen = [repo.parts[path] ? repo.parts[path].chosen : [self isTicked:row] ? all : NSIndexSet.indexSet mutableCopy];
    if ([chosen containsIndex:part]) [chosen removeIndex:part]; else [chosen addIndex:part];
    repo.choices[path] = @(chosen.count > 0);
    if (!chosen.count || [chosen isEqualToIndexSet:all]) [repo.parts removeObjectForKey:path];
    else { _patch.chosen = chosen; repo.parts[path] = _patch; }
    [self showParts];
    [self showTicks];
}
/// The parts of the file on the right, as they are now.
- (void)take:(MGGitPatch *)patch of:(MGGitChange *)c {
    MGGitPatch *old = self.repo.parts[c.path];
    _patch = patch;
    if (!old) return;
    if (patch && [patch isLike:old]) { patch.chosen = old.chosen; self.repo.parts[c.path] = patch; return; }
    // They are not what was chosen any more, so nothing of it is chosen now.
    [self.repo.parts removeObjectForKey:c.path];
    self.repo.choices[c.path] = @NO;
    [self showTicks];
    [self.host say:[NSString stringWithFormat:L(@"%@ has changed in the meantime. Look at the changes and choose the parts again."), c.path.lastPathComponent]];
}

- (void)showTicks {
    NSUInteger ticked = self.tickedFiles.count, all = _files.count;
    _all.state = !ticked ? NSControlStateValueOff : ticked == all && !self.repo.parts.count ? NSControlStateValueOn : NSControlStateValueMixed;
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
    BOOL amend = _amend.state != 0, said = self.words.length > 0, busy = host.isBusy && !host.isSpeaking;
    BOOL can = (ticked || amend) && said && !busy && !repo.look.unfinished;
    _commit.title = !amend ? [NSString stringWithFormat:L(@"Commit (%lu)"), (unsigned long)ticked] : ticked ? [NSString stringWithFormat:L(@"Correct Commit (%lu)"), (unsigned long)ticked] : L(@"Correct Commit");
    _amend.enabled = !busy && _last == MGGitLastFree && !repo.look.unfinished;
    _putAside.hidden = !_files.count || !repo.status.commit;
    _putAside.enabled = !busy && !repo.look.unfinished;
    enum { Long = 72 };
    NSUInteger first = [_message.string rangeOfString:@"\n"].location;
    if (first == NSNotFound) first = _message.string.length;
    _length.hidden = first < Long;
    _length.stringValue = @(first).stringValue;
    _length.toolTip = _length.accessibilityLabel = [NSString stringWithFormat:L(@"First line: %lu characters"), (unsigned long)first];
    _commit.enabled = can;
    _commitAndSend.enabled = can && !host.isSpeaking && repo.hasServer;
    _commit.stressed = [MGGitWork nextFor:repo] == MGGitNextCommit;
    _commit.toolTip = ticked && !said && !busy ? L(@"Write first what you have changed.") : L(@"Records the chosen files on this Mac (⌘Return)");
    NSString *stays = repo.hasServer ? L(@"It stays on this Mac until you send it.") : L(@"The repository is only on this Mac.");
    _as.stringValue = repo.look.unfinished ? L(@"A merge or something like it was begun here and is not finished. Finish it with the button at the top.")
        : host.author ? [NSString stringWithFormat:@"%@\n%@", [NSString stringWithFormat:L(@"As %@"), host.mail.length ? [NSString stringWithFormat:@"%@, %@", host.author, host.mail] : host.author], stays] : stays;
    MGGitChange *c = self.file;
    _edit.enabled = c && !c.isFolder && c.sign != MGSignDeleted;
    _restore.enabled = !busy && self.restorable.count > 0;
    _beside.enabled = c && !c.isFolder;
}

- (void)commitAndSend:(BOOL)send {
    if (!_commit.enabled || (send && !_commitAndSend.enabled)) return;
    NSMutableArray<NSString *> *risky = [NSMutableArray array];
    for (NSUInteger i = 0; i < _files.count; i++) if ([self isTicked:i] && [self warningOf:i]) [risky addObject:[NSString stringWithFormat:@"%@: %@", _files[i].path, [self warningOf:i]]];
    if (!risky.count) { [self commitNow:send]; return; }
    if (risky.count > 8) { [risky removeObjectsInRange:NSMakeRange(8, risky.count - 8)]; [risky addObject:@"…"]; }
    MGAsk(self.host.window, L(@"Should these files really be committed? After a push, others can see them."), [risky componentsJoinedByString:@"\n"], @[L(@"Commit"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) [self commitNow:send]; });
}
- (void)commitNow:(BOOL)send {
    NSArray<MGGitChange *> *files = self.tickedFiles;
    NSString *message = self.words;
    id<MGGitHost> host = self.host;
    MGGitRepo *repo = host.repo;
    BOOL amend = _amend.state != 0;
    NSMutableArray *whole = [NSMutableArray array], *parts = [NSMutableArray array];
    for (MGGitChange *c in files) if (repo.parts[c.path]) [parts addObject:repo.parts[c.path]]; else [whole addObject:c];
    [MGGitWork authorOf:repo in:host.window then:^{
        [host say:L(@"Committing…")];
        [host work:^BOOL(MGGit *git, NSError **error) { return [git commit:whole parts:parts message:message amend:amend error:error]; } then:^(BOOL done) {
            if (!done) { [host say:nil]; return; }   // the message stays
            for (MGGitChange *c in files) [repo.choices removeObjectForKey:c.path];
            for (MGGitPatch *p in parts) repo.choices[p.change.path] = @NO;   // what was left out stays left out
            [repo.parts removeAllObjects];
            repo.draft = @"";
            self->_amend.state = 0;
            if ([self.words isEqualToString:message]) [self write:self->_typed.length ? self->_typed : self->_template];
            self->_typed = nil;
            [self showButtons];
            [host sayDone:amend ? L(@"The commit is corrected.") : [NSString stringWithFormat:L(@"Committed, files: %lu"), (unsigned long)files.count]];
            if (send) [host server:MGGitSend then:nil];
        }];
    }];
}

- (void)putAside {
    if (_putAside.hidden || !_putAside.enabled) return;
    NSArray<MGGitChange *> *some = self.tickedFiles;
    NSUInteger all = _files.count;
    BOOL choice = some.count && some.count < all;
    NSTextField *field = MGField(_amend.state ? @"" : [self.words componentsSeparatedByString:@"\n"].firstObject, L(@"Description"), 380);
    field.accessibilityLabel = L(@"Description");
    __block BOOL every = !choice;
    NSButton *one = [NSButton radioButtonWithTitle:[NSString stringWithFormat:L(@"Selected files (%lu)"), (unsigned long)some.count] target:nil action:@selector(toggled:)];
    NSButton *other = [NSButton radioButtonWithTitle:[NSString stringWithFormat:L(@"All changes (%lu)"), (unsigned long)all] target:nil action:@selector(toggled:)];
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    __weak NSButton *weak = other;
    watcher.changed = ^{ every = weak.state != 0; };
    one.target = other.target = watcher;
    one.state = choice;
    other.state = !choice;
    NSMutableArray *views = [@[MGNote(L(@"The files return to the last commit, and the changes wait in the list on the left until you bring them back.")), field] mutableCopy];
    if (choice) { NSStackView *two = MGColumn(@[one, other]); two.spacing = 6; [views addObject:two]; }
    __block __weak NSWindow *sheet;
    sheet = MGSheet(self.host.window, @"tray.and.arrow.down", L(@"Put Aside for Later"), MGColumn(views), NSMakeSize(440, 200),
                    @[[MGButton title:L(@"Put Aside") run:^{ (void)watcher; MGEndSheet(sheet); [self putAside:every ? nil : some called:field.stringValue]; }], [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); }]]);
    [sheet makeFirstResponder:field];
}
/// nil means all of them.
- (void)putAside:(NSArray<MGGitChange *> *)files called:(NSString *)name {
    id<MGGitHost> host = self.host;
    __block BOOL more = NO, none = NO;
    [host say:L(@"Putting changes aside…")];
    [host work:^BOOL(MGGit *git, NSError **error) {
        if (files && (more = [git isMorePrepared:files])) return YES;
        BOOL nothing = NO, done = [git shelve:files message:[name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] none:&nothing error:error];
        none = nothing;
        return done;
    } then:^(BOOL done) {
        [host say:!done || more ? nil : none ? L(@"There was nothing to put aside.") : L(@"Changes put aside. They wait in the list on the left.")];
        if (more) MGAsk(host.window, L(@"Put Aside for Later"), L(@"Another program has prepared changes in other files too, and Git would put them aside together with these. Put all changes aside?"), @[L(@"Put All Aside"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) [self putAside:nil called:name]; });
    }];
}

#pragma mark The file on the right

- (void)showFile {
    MGGitChange *c = self.file;
    NSString *note = c ? [self noteOf:_list.selected] : nil;
    _right.note.stringValue = note ?: @"";
    _right.note.hidden = !note;
    __weak MGGitChanges *me = self;
    [self showButtons];
    MGGit *git = self.repo.git;
    __block MGGitPatch *patch;
    _right.shown = ^{ [me take:patch of:c]; [me showParts]; };
    [_right show:c of:self.repo with:^MGGitDiff *(NSError **error) {
        patch = [git patch:c error:nil];
        return [git diff:c from:@"HEAD" to:nil whole:YES ignoreSpaces:NO error:error];
    }];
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
