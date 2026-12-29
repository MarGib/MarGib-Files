// Files in which both sides have changed the same lines: the two versions, and below them what becomes of the file.
#import "MGCode.h"
#import "MGGitJoining.h"
#import "MGGitPanes.h"
#import "MGEditor.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

typedef NS_ENUM(NSInteger, MGGitChoice) { MGGitChoiceNone, MGGitChoiceMine, MGGitChoiceOther, MGGitChoiceBoth, MGGitChoiceOwn };

/// One conflict and its place in the three texts.
@interface MGGitSpot : NSObject {
@public
    MGGitPiece *piece;
    NSRange sides[2], here;          // in letters
    MGGitChoice choice;
    NSMutableIndexSet *tails;        // how much was taken away at its end, so that Undo can put it back into it
}
@end
@implementation MGGitSpot
@end

/// Two parts side by side, and one below them. Heads above each of them.
@interface MGGitThree : NSView
@property NSArray<NSView *> *heads, *bodies;   // two or three
@end
@implementation MGGitThree
+ (instancetype)heads:(NSArray<NSView *> *)heads bodies:(NSArray<NSView *> *)bodies {
    MGGitThree *all = [self new];
    all.heads = heads;
    all.bodies = bodies;
    for (NSView *v in [heads arrayByAddingObjectsFromArray:bodies]) [all addSubview:v];
    return all;
}
- (BOOL)isFlipped { return YES; }
- (CGFloat)top { return self.heads.count > 2 ? floor(self.bounds.size.height / 2) : self.bounds.size.height; }
- (void)layout {
    [super layout];
    enum { Head = 36, Margin = 12 };
    CGFloat width = self.bounds.size.width, half = floor(width / 2), top = self.top;
    for (NSUInteger i = 0; i < self.heads.count; i++) {
        NSRect r = i == 2 ? NSMakeRect(0, top + 1, width, self.bounds.size.height - top - 1) : NSMakeRect(i ? half + 1 : 0, 0, i ? width - half - 1 : half, top);
        self.heads[i].frame = NSMakeRect(r.origin.x + Margin, r.origin.y + 3, MAX(0, r.size.width - 2 * Margin), Head - 6);
        self.bodies[i].frame = NSMakeRect(r.origin.x, r.origin.y + Head, r.size.width, MAX(0, r.size.height - Head));
    }
}
- (void)drawRect:(NSRect)dirty {
    [MGTheme.current.border set];
    NSRectFill(NSMakeRect(floor(self.bounds.size.width / 2), 0, 1, self.top));
    if (self.heads.count > 2) NSRectFill(NSMakeRect(0, self.top, self.bounds.size.width, 1));
    for (NSView *v in self.bodies) NSRectFill(NSMakeRect(v.frame.origin.x, v.frame.origin.y - 1, v.frame.size.width, 1));
}
@end

@implementation MGGitSolve {
    BOOL _again;                      // the file is another one than what was shown
    NSView *_center, *_right;
    NSArray<MGGitClash *> *_files;
    NSMutableIndexSet *_solved;       // rows
    MGGitStanding *_standing;
    BOOL _known;
    NSTextField *_counter;
    MGGitButton *_finish;
    // The file on the right
    MGGitHead *_head, *_sideHeads[2], *_resultHead;
    NSView *_body, *_foot;
    MGHint *_hint;
    NSTextField *_note;
    MGGitButton *_everywhere[2], *_edit, *_take[2], *_both, *_next, *_done;
    MGCode *_sides[2], *_result;
    MGGitClash *_shown;
    MGGitMerged *_merged;
    NSArray<MGGitSpot *> *_spots;
    NSUInteger _current, _asked;
    BOOL _filling, _edited, _scrolling;
    MGGitSpot *_putting;
}
- (NSView *)center { return _center; }
- (NSView *)right { return _right; }
- (NSArray<NSView *> *)stops { return _result ? @[_list.table, _result.view] : @[_list.table]; }
- (MGGitRepo *)repo { return self.host.repo; }
- (NSTextView *)result { return _result.view; }

- (instancetype)initWithHost:(id<MGGitHost>)host {
    if (!(self = [super initWithHost:host])) return nil;
    MGTheme *theme = MGTheme.current;
    __weak MGGitSolve *me = self;
    _solved = [NSMutableIndexSet indexSet];
    NSTextField *title = MGLabel(L(@"Files with a Conflict"), theme.dim);
    title.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    _list = [MGGitList new];
    _list.table.accessibilityLabel = L(@"Files with a Conflict");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me draw:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { MGGitSolve *s = me; return s && row < s->_files.count ? [NSString stringWithFormat:@"%@, %@", s->_files[row].path, [s->_solved containsIndex:row] ? L(@"solved|git") : L(@"in conflict|git")] : nil; };
    _list.tip = ^NSString *(NSUInteger row) { MGGitSolve *s = me; return s && row < s->_files.count ? s->_files[row].path : nil; };
    _list.chosen = ^{ [me show]; };
    _counter = MGNote(@"");
    _finish = MGGitPush(L(@"Finish"), @"checkmark.circle", ^{ [me finish]; });
    _center = MGGitBelow(@[title, _list, MGGitRule(), _counter, _finish], @[@14, @0, @0, @14, @12], 11, 9, 12);

    _everywhere[0] = MGGitPush(L(@"Mine Everywhere"), @"person", ^{ [me chooseAll:MGGitChoiceMine]; });
    _everywhere[1] = MGGitPush(L(@"The Other Everywhere"), @"person.2", ^{ [me chooseAll:MGGitChoiceOther]; });
    _edit = MGGitPush(L(@"Open in the Editor"), @"pencil", ^{ [me edit]; });
    _edit.toolTip = [L(@"Open in the Editor") stringByAppendingString:@" (F4)"];
    _head = [[MGGitHead alloc] initWithButtons:@[_everywhere[0], _everywhere[1], _edit]];
    _head.areTwins = YES;
    _take[0] = MGGitPush(L(@"Take Mine"), @"person", ^{ [me choose:MGGitChoiceMine]; });
    _take[1] = MGGitPush(L(@"Take the Other"), @"person.2", ^{ [me choose:MGGitChoiceOther]; });
    _both = MGGitPush(L(@"Take Both"), @"square.stack", ^{ [me choose:MGGitChoiceBoth]; });
    _next = MGGitPush(L(@"Next Conflict"), @"arrow.down", ^{ [me goToNext]; });
    _next.toolTip = [L(@"Next Conflict") stringByAppendingString:@" (F7)"];
    _done = MGGitPush(L(@"Done, Next File"), @"checkmark", ^{ [me finishFile]; });
    _done.toolTip = [L(@"Done, Next File") stringByAppendingString:@" (⌘Return)"];
    for (int i = 0; i < 2; i++) _sideHeads[i] = [self headOf:i with:_take[i]];
    _sideHeads[0].partner = _sideHeads[1];
    _sideHeads[1].partner = _sideHeads[0];
    _resultHead = [[MGGitHead alloc] initWithButtons:@[_both, _next]];
    _resultHead.name.stringValue = L(@"Result");
    _resultHead.more.stringValue = L(@"you can write here");

    _note = MGNote(@"");
    [_note setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_note setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _foot = MGRow(@[_note, _done]);
    [_foot.heightAnchor constraintGreaterThanOrEqualToConstant:26].active = YES;
    _body = [NSView new];
    [_body setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _hint = [MGHint in:_body];
    _right = MGGitBelow(@[_head, MGGitRule(), _body, MGGitRule(), _foot], @[@12, @0, @0, @0, @12], 5, 5, 7);
    [self showNothing];
    [self update];
    return self;
}
- (MGGitHead *)headOf:(int)side with:(MGGitButton *)button {
    MGGitHead *head = [[MGGitHead alloc] initWithButtons:button ? @[button] : @[]];
    head.name.stringValue = side ? L(@"The Other|side") : L(@"Mine|side");
    return head;
}

- (void)draw:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _files.count) return;
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame;
    BOOL solved = [_solved containsIndex:row];
    MGGitSymbol(solved ? @"checkmark" : @"exclamationmark.triangle.fill", NSMakeRect(r.origin.x - 1, r.origin.y, 17, r.size.height), 11, how.letters ?: [theme ink:solved ? theme.good : theme.bad]);
    r.origin.x += 22;
    r.size.width -= 22;
    NSString *path = _files[row].path;
    CGFloat used = MGGitText(path.lastPathComponent, r, MGTheme.font, how.letters ?: solved ? theme.dim : theme.text) + 9;
    r.origin.x += used;
    r.size.width -= used;
    if (r.size.width > 30) MGGitText(path.stringByDeletingLastPathComponent, r, MGTheme.digits, how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim);
}

#pragma mark What is under way

- (NSUInteger)open { return _files.count - _solved.count; }
- (BOOL)isReady { return _standing && !_standing.isForeign && !self.open; }

- (void)update {
    MGGitStanding *now = self.host.standing;
    if (now != _standing || !_known) {
        BOOL step = _standing && now && _standing.what == now.what && _standing.turn == now.turn;
        NSMutableArray<MGGitClash *> *files = [NSMutableArray arrayWithArray:now ? self.host.clashes : @[]];
        NSMutableSet *gone = [NSMutableSet set];
        // Solved ones stay in the list with their sign, until the next step begins.
        if (step) for (MGGitClash *old in _files) if (![[files valueForKey:@"path"] containsObject:old.path]) { [files addObject:old]; [gone addObject:old.path]; }
        [files sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"path" ascending:YES selector:@selector(localizedStandardCompare:)]]];
        NSString *was = self.current.path;
        _standing = now;
        _files = files;
        _known = now != nil;
        [_solved removeAllIndexes];
        for (NSUInteger i = 0; i < files.count; i++) if ([gone containsObject:files[i].path]) [_solved addIndex:i];
        _list.count = files.count;
        NSUInteger row = [files indexOfObjectPassingTest:^BOOL(MGGitClash *f, NSUInteger i, BOOL *stop) { return [f.path isEqualToString:was] && ![self->_solved containsIndex:i]; }];
        if (row == NSNotFound) row = [files indexOfObjectPassingTest:^BOOL(MGGitClash *f, NSUInteger i, BOOL *stop) { return ![self->_solved containsIndex:i]; }];
        _list.selected = row == NSNotFound ? -1 : (NSInteger)row;
        [self show];
    } else if (_shown && !self.host.isBusy) [self show];   // another program may have written the file
    [self showButtons];
}
- (MGGitClash *)current { NSInteger row = _list.selected; return row >= 0 && row < (NSInteger)_files.count ? _files[row] : nil; }

- (void)showButtons {
    BOOL free = !self.host.isBusy;
    _counter.stringValue = _files.count ? [NSString stringWithFormat:L(@"Solved files: %@ of %@. Nothing gets lost."), MGFormatCount(_solved.count), MGFormatCount(_files.count)] : L(@"Nothing gets lost.");
    _finish.enabled = _finish.stressed = free && self.isReady;
    [self showState];
}

/// What was solved is lost by going back, so there is a question first.
- (BOOL)hasWork { return _edited || _solved.count; }
- (BOOL)isEdited { return _edited; }
- (BOOL)escape {
    if (!_edited) return NO;
    [self.host.window makeFirstResponder:_list.table];   // closing would lose what was chosen
    return YES;
}

- (void)finish {
    if (!_finish.enabled) return;
    BOOL shelf = !_standing.what;
    [self.host join:^(MGGitSaid said) { [MGGitWork finish:self.repo shelf:shelf in:self.host.window then:said]; }];
}

#pragma mark One file

- (void)fill:(NSView *)view hint:(NSString *)text symbol:(NSString *)symbol {
    for (NSView *v in _body.subviews.copy) if (v != (NSView *)_hint) [v removeFromSuperview];
    _hint.hidden = view != nil;
    if (!view) { [_hint symbol:symbol text:text]; return; }
    view.frame = _body.bounds;
    view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_body addSubview:view];
}
- (void)showNothing {
    ++_asked;
    _shown = nil;
    _merged = nil;
    _spots = nil;
    _edited = NO;
    _result = _sides[0] = _sides[1] = nil;
    MGGitClash *file = self.current;
    _head.name.stringValue = file.path.lastPathComponent ?: @"";
    _head.more.stringValue = @"";
    for (MGGitButton *b in _head.buttons) b.hidden = YES;
    _head.needsLayout = YES;
    _done.hidden = YES;
    _note.stringValue = @"";
    [self fill:nil hint:file ? L(@"This file is solved.") : _standing.isForeign ? L(@"Finish it where it was begun, or in Terminal.") : _standing ? L(@"Everything is solved. Press “Finish”.") : @"" symbol:_standing.isForeign ? @"terminal" : _standing ? @"checkmark.circle" : @""];
}

- (void)show {
    MGGitClash *file = self.current;
    if (!file || [_solved containsIndex:_list.selected]) { [self showNothing]; return; }
    MGGit *git = self.repo.git;
    NSUInteger ticket = ++_asked;
    __block MGGitMerged *merged;
    __block NSError *error;
    __block NSData *mine, *other;
    [self.repo run:^{
        NSError *e;
        merged = [git merged:file error:&e];
        error = e;
        if (merged || e || file.isRepository) return;
        mine = [git contentsOf:file side:MGGitMine error:nil];
        other = [git contentsOf:file side:MGGitOther error:nil];
    } then:^{
        if (self->_asked != ticket) return;
        // What was chosen and written so far stays, as long as nobody else has changed the file.
        BOOL again = self->_again;
        self->_again = NO;
        if (!again && self->_shown && [file.key isEqualToString:self->_shown.key] && (self->_edited || merged.key == self->_merged.key || [merged.key isEqualToString:self->_merged.key])) { self->_shown = file; [self showButtons]; return; }
        [self showNothing];
        if (error) { [self fill:nil hint:error.gitDetails.length ? error.gitDetails : L(@"Git could not do this.") symbol:@"exclamationmark.triangle"]; return; }
        self->_shown = file;
        self->_merged = merged;
        self->_head.name.toolTip = file.path;
        self->_edit.hidden = file.isRepository || MGGitIsPicture(file.path);
        if (merged) [self showText]; else [self showWhole:mine other:other];
        [self showButtons];
    }];
}

- (NSString *)nameOf:(int)side { return side ? _standing.other : _standing.mine.length ? _standing.mine : L(@"put aside|side"); }

static NSUInteger LineCount(NSString *text) { return text.length ? MGSplit(text, @"\n", NSUIntegerMax).count - ([text characterAtIndex:text.length - 1] == '\n') : 0; }

- (void)showText {
    MGTheme *theme = MGTheme.current;
    NSMutableString *texts[2] = { [NSMutableString string], [NSMutableString string] }, *all = [NSMutableString string];
    NSMutableData *numbers[2] = { [NSMutableData data], [NSMutableData data] };
    NSUInteger last[2] = { 0, 0 };
    NSMutableArray<MGGitSpot *> *spots = [NSMutableArray array];
    NSMutableArray<MGCodeBand *> *bands[2] = { [NSMutableArray array], [NSMutableArray array] };
    NSColor *tones[2] = { MGFade(theme.info, 0.16), MGFade(theme.warn, 0.18) };
    for (MGGitPiece *p in _merged.pieces) {
        NSString *parts[2] = { p.same ?: p.mine, p.same ?: p.other };
        NSUInteger counts[2] = { LineCount(parts[0]), LineCount(parts[1]) }, height = MAX(counts[0], counts[1]);
        MGGitSpot *spot = p.same ? nil : [MGGitSpot new];
        for (int k = 0; k < 2; k++) {
            NSUInteger from = texts[k].length;
            [texts[k] appendString:parts[k]];
            // Both are filled up to the same height, so that they scroll together.
            if (parts[k].length && [parts[k] characterAtIndex:parts[k].length - 1] != '\n' && counts[k] < height) [texts[k] appendString:@"\n"];
            NSUInteger end = texts[k].length;
            for (NSUInteger i = 0; i < height; i++) { uint32_t n = i < counts[k] ? (uint32_t)++last[k] : 0; [numbers[k] appendBytes:&n length:sizeof n]; }
            for (NSUInteger i = counts[k]; i < height; i++) [texts[k] appendString:@"\n"];
            if (!spot) continue;
            spot->sides[k] = NSMakeRange(from, texts[k].length - from);
            if (end > from) [bands[k] addObject:[MGCodeBand band:NSMakeRange(from, end - from) color:tones[k]]];
            if (texts[k].length > end) [bands[k] addObject:[MGCodeBand band:NSMakeRange(end, texts[k].length - end) color:MGFade(theme.dim, 0.13)]];
        }
        NSString *start = p.same ?: p.both;
        if (spot) { spot->piece = p; spot->here = NSMakeRange(all.length, start.length); spot->tails = [NSMutableIndexSet indexSet]; [spots addObject:spot]; }
        [all appendString:start];
    }
    __weak MGGitSolve *me = self;
    NSString *first = MGSplit(all, @"\n", 2)[0];
    for (int k = 0; k < 2; k++) {
        MGCode *code = _sides[k] = [[MGCode alloc] initWithText:texts[k] syntax:[MGSyntax forFile:_shown.path.lastPathComponent firstLine:first] editable:NO];
        NSData *own = numbers[k];
        code.numberOf = ^NSUInteger(NSUInteger line) { return line < own.length / sizeof(uint32_t) ? ((const uint32_t *)own.bytes)[line] : 0; };
        code.wraps = NO;
        code.bands = bands[k];
        code.view.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", _sideHeads[k].name.stringValue, [self nameOf:k]];
        _sideHeads[k].more.stringValue = [self nameOf:k];
        _sideHeads[k].more.toolTip = [self nameOf:k];
        _sideHeads[k].needsLayout = YES;
        code.scroll.contentView.postsBoundsChangedNotifications = YES;
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(scrolled:) name:NSViewBoundsDidChangeNotification object:code.scroll.contentView];
    }
    _result = [[MGCode alloc] initWithText:all syntax:_sides[0].syntax editable:YES];
    _result.wraps = NO;
    _result.view.accessibilityLabel = L(@"Result");
    _result.edited = ^(NSUInteger at, NSUInteger length, NSInteger delta) { [me edited:at length:length delta:delta]; };
    _result.changed = ^{ [me typed]; };
    _result.moved = ^{ [me movedInResult]; };
    _spots = spots;
    _current = 0;
    for (MGGitButton *b in _head.buttons) b.hidden = NO;
    _head.needsLayout = YES;
    _done.hidden = NO;
    [self fill:[MGGitThree heads:@[_sideHeads[0], _sideHeads[1], _resultHead] bodies:@[_sides[0], _sides[1], _result]] hint:nil symbol:nil];
    [_body layoutSubtreeIfNeeded];
    [self lookAtSpots];
    [self showSpot:YES];
}

- (void)scrolled:(NSNotification *)n {
    if (_scrolling || !_result) return;
    int from = n.object == _sides[0].scroll.contentView ? 0 : n.object == _sides[1].scroll.contentView ? 1 : -1;
    if (from < 0) return;
    NSClipView *a = _sides[from].scroll.contentView, *b = _sides[!from].scroll.contentView;
    NSPoint to = [b constrainBoundsRect:(NSRect){ a.bounds.origin, b.bounds.size }].origin;
    if (fabs(to.x - b.bounds.origin.x) < 1 && fabs(to.y - b.bounds.origin.y) < 1) return;
    _scrolling = YES;
    [b scrollToPoint:to];
    [_sides[!from].scroll reflectScrolledClipView:b];
    _scrolling = NO;
}

#pragma mark Conflicts

/// The places follow what is written. A line below a conflict does not belong to it.
- (void)edited:(NSUInteger)at length:(NSUInteger)length delta:(NSInteger)delta {
    NSUInteger old = (NSUInteger)((NSInteger)length - delta), end = at + old;
    NSString *text = _result.text;
    NSUndoManager *undo = _result.view.undoManager;
    BOOL again = undo.isUndoing || undo.isRedoing;
    for (MGGitSpot *s in _spots) {
        NSUInteger a = s->here.location, b = NSMaxRange(s->here);
        if (end < a || (end == a && old)) { s->here.location = (NSUInteger)((NSInteger)a + delta); if (end != a || !again || s->here.length) continue; continue; }
        if (at > b) continue;
        if (at == b && a != b && s != _putting) {
            BOOL below = b && b <= text.length && [text characterAtIndex:b - 1] == '\n';
            if (!old && again ? ![s->tails containsIndex:length] : below) continue;
        }
        if (old && end >= b && at >= a && at < b) [s->tails addIndex:b - at];
        a = MIN(a, at);
        s->here = NSMakeRange(a, (NSUInteger)((NSInteger)MAX(b, end) + delta) - a);
    }
}
- (void)typed {
    if (_filling) return;
    _edited = YES;
    [self lookAtSpots];
}
- (void)movedInResult {
    if (_filling) return;
    NSUInteger at = _result.view.selectedRange.location;
    for (NSUInteger i = 0; i < _spots.count; i++) {
        NSRange r = _spots[i]->here;
        if (at < r.location || at > NSMaxRange(r) || (at == NSMaxRange(r) && r.length && [_result.text characterAtIndex:at - 1] == '\n')) continue;
        if (i != _current) { _current = i; [self showSpot:NO]; }
        return;
    }
}

/// What was decided is seen from the text, also after something was taken back.
- (void)lookAtSpots {
    MGTheme *theme = MGTheme.current;
    NSMutableArray *bands = [NSMutableArray array];
    for (MGGitSpot *s in _spots) {
        NSString *now = [_result.text substringWithRange:s->here], *both = s->piece.both;
        BOOL isBoth = [now isEqualToString:both];
        if (isBoth && (s->choice == MGGitChoiceNone || s->choice == MGGitChoiceBoth)) ;
        else if ([now isEqualToString:s->piece.mine]) s->choice = MGGitChoiceMine;
        else if ([now isEqualToString:s->piece.other]) s->choice = MGGitChoiceOther;
        else s->choice = isBoth ? MGGitChoiceNone : MGGitChoiceOwn;
        [bands addObject:[MGCodeBand band:s->here color:s->choice ? MGFade(theme.good, 0.16) : MGFade(theme.bad, 0.16)]];
    }
    _result.bands = bands;
    [self showState];
}
- (NSUInteger)undecided { NSUInteger n = 0; for (MGGitSpot *s in _spots) n += !s->choice; return n; }

- (void)showState {
    if (!_result) return;
    BOOL free = !self.host.isBusy;
    _head.more.stringValue = _spots.count ? [NSString stringWithFormat:L(@"conflict %@ of %@"), MGFormatCount(_current + 1), MGFormatCount(_spots.count)] : L(@"solved in another program");
    _head.needsLayout = YES;
    MGGitChoice now = _current < _spots.count ? _spots[_current]->choice : MGGitChoiceNone;
    MGGitButton *buttons[] = { _take[0], _take[1], _both };
    NSString *symbols[] = { @"person", @"person.2", @"square.stack" };
    for (int i = 0; i < 3; i++) {
        BOOL on = now == (MGGitChoice)(MGGitChoiceMine + i);
        buttons[i].image = MGSymbol(on ? @"checkmark" : symbols[i], nil);
        buttons[i].contentTintColor = on ? [MGTheme.current ink:MGTheme.current.good] : nil;
        buttons[i].accessibilityValue = on ? @1 : @0;
        buttons[i].enabled = free && _spots.count;
    }
    for (int i = 0; i < 2; i++) { _everywhere[i].enabled = free && _spots.count; _sideHeads[i].needsLayout = YES; }
    _resultHead.needsLayout = YES;
    _next.enabled = _spots.count > 1;
    BOOL ready = !self.undecided;
    _done.enabled = _done.stressed = free && ready;
    _note.stringValue = ready ? @"" : L(@"The file is done when something is chosen in every conflict.");
    _note.toolTip = _note.stringValue;
}

/// Brings the present conflict into view.
- (void)showSpot:(BOOL)withResult {
    [self showState];
    if (_current >= _spots.count) return;
    MGGitSpot *s = _spots[_current];
    enum { Above = 3 };   // some lines before it are seen as well
    void (^bring)(MGCode *, NSUInteger) = ^(MGCode *code, NSUInteger at) {
        MGLines *lines = code.lines;
        NSUInteger line = [lines lineAt:at], from = [lines startOf:line > Above ? line - Above : 0];
        NSLayoutManager *layout = code.view.layoutManager;
        NSRect row = from >= code.text.length ? NSZeroRect : [layout lineFragmentRectForGlyphAtIndex:[layout glyphIndexForCharacterAtIndex:from] effectiveRange:NULL];
        [code.view scrollPoint:NSMakePoint(0, from ? row.origin.y : 0)];
    };
    for (int k = 0; k < 2; k++) bring(_sides[k], s->sides[k].location);
    if (!withResult) return;
    bring(_result, s->here.location);
    _filling = YES;
    _result.view.selectedRange = NSMakeRange(s->here.location, 0);
    _filling = NO;
}

- (void)put:(MGGitChoice)choice in:(MGGitSpot *)s {
    NSString *text = choice == MGGitChoiceMine ? s->piece.mine : choice == MGGitChoiceOther ? s->piece.other : s->piece.both;
    _putting = s;
    if (![[_result.text substringWithRange:s->here] isEqualToString:text]) [_result change:s->here to:text select:NSMakeRange(s->here.location, 0) name:nil];
    _putting = nil;
    s->choice = choice;
}
- (void)choose:(MGGitChoice)choice {
    if (_current >= _spots.count) return;
    _filling = YES;
    [self put:choice in:_spots[_current]];
    _filling = NO;
    _edited = YES;
    [self lookAtSpots];
}
- (void)chooseAll:(MGGitChoice)choice {
    _filling = YES;
    for (MGGitSpot *s in _spots.reverseObjectEnumerator) [self put:choice in:s];
    _filling = NO;
    _edited = YES;
    [self lookAtSpots];
}
/// First to those where nothing is chosen yet.
- (void)goToNext {
    NSUInteger n = _spots.count;
    if (n < 2) return;
    NSUInteger next = (_current + 1) % n;
    for (NSUInteger i = 1; i < n; i++) if (!_spots[(_current + i) % n]->choice) { next = (_current + i) % n; break; }
    _current = next;
    [self showSpot:YES];
}

- (void)edit {
    MGGitClash *file = self.current;
    if (!file || file.isRepository) return;
    [MGEditor open:MGJoined(self.repo.place.root, file.path) editing:YES failed:^(NSError *error) { MGShowError(self.host.window, error); }];
}

/// Writes the result, and goes on to the next file.
- (void)finishFile {
    if (_done.hidden || !_done.enabled || !_merged) return;
    MGGitClash *file = _shown;
    MGGitMerged *merged = _merged;
    NSString *text = [_result.text copy];
    [self work:^BOOL(MGGit *git, NSError **error) { return [git solve:file merged:merged text:text error:error]; }];
}
- (void)take:(MGGitWhose)side {
    MGGitClash *file = _shown;
    if (file && !self.host.isBusy) [self work:^BOOL(MGGit *git, NSError **error) { return [git take:side of:file error:error]; }];
}
- (void)work:(BOOL (^)(MGGit *, NSError **))work {
    // Changes that were put aside need no commit, so with the last file everything is done.
    BOOL last = !_standing.what && self.open == 1;
    [self.host work:work then:^(BOOL done) {
        if (!done) { self->_again = YES; [self show]; return; }
        self->_edited = NO;
        if (last) [self.host join:^(MGGitSaid said) { [MGGitWork finish:self.repo shelf:YES in:self.host.window then:said]; }];
    }];
}

#pragma mark Files that are taken whole

- (void)showWhole:(NSData *)mine other:(NSData *)other {
    MGGitClash *file = _shown;
    BOOL gone = ![file has:MGGitMine] || ![file has:MGGitOther];
    _note.stringValue = file.isRepository ? L(@"This is a repository of its own. Choose its version in Terminal.") : gone ? L(@"One side has deleted the file, and the other one has changed it.") : L(@"Lines cannot be compared here, so choose one of the two files.");
    _note.toolTip = _note.stringValue;
    NSMutableArray *heads = [NSMutableArray array], *bodies = [NSMutableArray array];
    __weak MGGitSolve *me = self;
    for (int k = 0; k < 2; k++) {
        MGGitButton *button;
        if (!file.isRepository) {
            BOOL has = [file has:k];
            NSString *title = !gone ? k ? L(@"Take the Other") : L(@"Take Mine") : has ? L(@"Keep the File") : L(@"Delete the File");
            button = MGGitPush(title, gone ? has ? @"doc" : @"trash" : k ? @"person.2" : @"person", ^{ [me take:k]; });
        }
        MGGitHead *head = [self headOf:k with:button];
        head.more.stringValue = [self nameOf:k];
        [heads addObject:head];
        NSData *data = k ? other : mine;
        NSView *body = [NSView new];
        NSImage *picture = data && MGGitIsPicture(file.path) ? [[NSImage alloc] initWithData:data] : nil;
        NSString *text = data && !picture && data.length <= 5 << 20 && !(data.length && memchr(data.bytes, 0, data.length)) ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : nil;
        if (picture.valid && picture.size.width >= 1) {
            NSImageView *view = [NSImageView imageViewWithImage:picture];
            view.imageScaling = NSImageScaleProportionallyDown;
            view.accessibilityLabel = file.path.lastPathComponent;
            for (NSNumber *way in @[@(NSLayoutConstraintOrientationHorizontal), @(NSLayoutConstraintOrientationVertical)]) [view setContentCompressionResistancePriority:1 forOrientation:way.integerValue];
            body = view;
        } else if (text) {
            MGCode *code = [[MGCode alloc] initWithText:[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] syntax:[MGSyntax forFile:file.path.lastPathComponent firstLine:nil] editable:NO];
            code.view.accessibilityLabel = file.path.lastPathComponent;
            code.wraps = NO;
            body = code;
        } else {
            MGHint *hint = [MGHint in:body];
            [hint symbol:data ? @"doc" : [file has:k] ? @"shippingbox" : @"trash" text:data ? MGFormatBytes(data.length) : [file has:k] ? @"" : L(@"Deleted here")];
        }
        [bodies addObject:body];
    }
    [self fill:[MGGitThree heads:heads bodies:bodies] hint:nil symbol:nil];
}
@end
