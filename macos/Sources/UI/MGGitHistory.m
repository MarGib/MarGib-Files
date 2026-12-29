// All commits with their graph, and what is in the one that is chosen.
#import "MGGitPanes.h"
#import "MGGitLog.h"
#import "MGGitPill.h"
#import "MGGitSpace.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

/// Text of several lines that can be selected, with links. As high as its text, up to a limit.
@interface MGGitProse : NSScrollView <NSTextViewDelegate>
@property (nonatomic) NSAttributedString *text;
@property (copy) void (^link)(NSString *target);
@end
@implementation MGGitProse { NSTextView *_view; NSLayoutConstraint *_height; }
- (instancetype)initWithFrame:(NSRect)frame {
    self = [super initWithFrame:frame];
    _view = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 100, 10)];
    _view.editable = NO;
    _view.accessibilityLabel = L(@"Description of the commit");
    _view.drawsBackground = NO;
    _view.textContainerInset = NSMakeSize(0, 1);
    _view.textContainer.lineFragmentPadding = 0;
    _view.autoresizingMask = NSViewWidthSizable;
    _view.verticallyResizable = YES;
    _view.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
    _view.linkTextAttributes = @{ NSForegroundColorAttributeName: MGTheme.current.accent, NSCursorAttributeName: NSCursor.pointingHandCursor };
    _view.delegate = self;
    self.documentView = _view;
    self.drawsBackground = NO;
    self.borderType = NSNoBorder;
    self.autohidesScrollers = YES;
    _height = [self.heightAnchor constraintEqualToConstant:20];
    _height.active = YES;
    return self;
}
- (void)setText:(NSAttributedString *)text { _text = text; [_view.textStorage setAttributedString:text]; [_view scrollPoint:NSZeroPoint]; [self fit]; }
- (void)fit {
    enum { Most = 132 };
    if (self.contentSize.width < 40) return;
    [_view.layoutManager ensureLayoutForTextContainer:_view.textContainer];
    // A scroller takes room from the lines, so there is one only when it is needed.
    CGFloat all = ceil([_view.layoutManager usedRectForTextContainer:_view.textContainer].size.height) + 3, height = MIN(Most, all);
    if (self.hasVerticalScroller != all > Most) self.hasVerticalScroller = all > Most;
    if (_height.constant != height) _height.constant = height;
}
- (void)setFrameSize:(NSSize)size {
    BOOL other = size.width != self.frame.size.width;
    [super setFrameSize:size];
    if (other) dispatch_async(dispatch_get_main_queue(), ^{ [self fit]; });
}
- (BOOL)textView:(NSTextView *)view clickedOnLink:(id)link atIndex:(NSUInteger)i { if (self.link) self.link([link description]); return YES; }
@end

@implementation MGGitHistory {
    NSView *_center, *_right;
    NSPopUpButton *_filter;
    NSTextField *_counter, *_limits;
    NSStackView *_limitRow;
    MGGitFileView *_file;
    MGGitProse *_about;
    MGFieldWatcher *_watcher;
    NSTextField *_unsent;
    NSStackView *_unsentRow;
    MGGitButton *_order;

    // What is wanted
    NSString *_path, *_person, *_mail;
    BOOL _isFile;
    MGGitBranch *_branch;
    BOOL _onlyCurrent;
    // What is read
    MGGitLog *_log, *_next;             // `_next` takes its place with its first commits
    NSString *_state;                   // what the repository was like then
    NSArray *_seen;                     // the references of the labels
    NSDictionary<NSString *, NSArray<MGGitBranch *> *> *_labels;
    NSMutableDictionary<NSString *, NSNumber *> *_rows;   // by commit, only while something is searched
    NSUInteger _mapped;
    NSString *_wanted;                  // a commit to go to
    NSUInteger _columns;
    MGGitCommit *_shown;
    NSArray<MGGitChange *> *_touched;
    // The search
    MGGitSearch _how;
    NSMutableSet<NSString *> *_hits;
    NSMutableIndexSet *_hitRows;
    NSString *_searched;
    BOOL _finding, _seeking;            // `_seeking`: the next hit is not read yet
    NSUInteger _turn;
}
enum { Column = 14, FirstCommits = 500, MostLabels = 3 };

- (NSView *)center { return _center; }
- (NSView *)right { return _right; }
- (NSArray<NSView *> *)stops { return @[_list.table, _files.table, _file.diff.documentView]; }
- (MGGitRepo *)repo { return self.host.repo; }

- (instancetype)initWithHost:(id<MGGitHost>)host {
    if (!(self = [super initWithHost:host])) return nil;
    MGTheme *theme = MGTheme.current;
    __weak MGGitHistory *me = self;
    _path = @"";
    _field = MGSearchField(L(@"Description or author"));
    _field.controlSize = NSControlSizeRegular;
    _watcher = [MGFieldWatcher new];
    _watcher.changed = ^{ [me searchSoon]; };
    _field.delegate = _watcher;
    [self nameSearch];
    [_field.widthAnchor constraintGreaterThanOrEqualToConstant:120].active = YES;
    _counter = MGLabel(@"", theme.dim);
    _counter.font = MGTheme.digits;
    _filter = [NSPopUpButton new];
    _filter.autoenablesItems = NO;
    _filter.accessibilityLabel = L(@"Branches in the history");
    [_filter.widthAnchor constraintLessThanOrEqualToConstant:170].active = YES;
    [_filter setContentCompressionResistancePriority:400 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *top = MGRow(@[_field, _counter, _filter]);
    [_field setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _limits = MGLabel(@"", theme.text);
    _limitRow = MGRow(@[_limits, [MGButton symbol:@"xmark.circle.fill" tip:L(@"Show the history of the whole repository") run:^{ [me clear]; }], MGSpacer()]);
    _unsent = MGLabel(@"", theme.text);
    _order = MGGitPush([L(@"Put in Order") stringByAppendingString:@"…"], @"list.number", ^{ id<MGGitHost> h = me.host; [h join:^(MGGitSaid said) { [MGGitWork orderOf:h.repo in:h.window then:said]; }]; });
    _unsentRow = MGRow(@[_unsent, MGSpacer(), _order]);
    _unsentRow.hidden = YES;
    NSStackView *head = MGColumn(@[top, _limitRow, _unsentRow]);
    head.detachesHiddenViews = YES;
    head.spacing = 5;
    [top.widthAnchor constraintEqualToAnchor:head.widthAnchor].active = [_limitRow.widthAnchor constraintEqualToAnchor:head.widthAnchor].active = [_unsentRow.widthAnchor constraintEqualToAnchor:head.widthAnchor].active = YES;

    _list = [MGGitList new];
    _list.rowHeight = MGTheme.rowHeight + 2;
    _list.isSoft = YES;
    _list.table.allowsMultipleSelection = YES;
    _list.table.accessibilityLabel = L(@"Commits");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me draw:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spoken:row]; };
    _list.tip = ^NSString *(NSUInteger row) { return [me tip:row]; };
    _list.chosen = ^{ [me chosen]; };
    _list.opened = ^{ [me open]; };
    _list.menuFor = ^NSMenu *(NSUInteger row) { return [me menuFor:row]; };
    _list.reachedEnd = ^{ [me readOn]; };
    _center = MGGitBelow(@[head, MGGitRule(), _list], @[@10, @0, @0], 9, 8, 0);

    _about = [MGGitProse new];
    _about.link = ^(NSString *target) { [me follow:target]; };
    _files = [MGGitList new];
    _files.table.accessibilityLabel = L(@"Files of the commit");
    _files.draw = ^(NSUInteger row, MGGitRow how) { MGGitHistory *h = me; if (h && row < h->_touched.count) MGGitFile(h->_touched[row], how); };
    _files.spoken = ^NSString *(NSUInteger row) { MGGitHistory *h = me; return h && row < h->_touched.count ? MGGitSpoken(h->_touched[row]) : nil; };
    _files.tip = ^NSString *(NSUInteger row) { MGGitHistory *h = me; return h && row < h->_touched.count ? h->_touched[row].path : nil; };
    _files.chosen = ^{ [me showFile]; };
    _files.opened = ^{ [me compare]; };
    _files.menuFor = ^NSMenu *(NSUInteger row) { return [me menuForFile:row]; };
    MGGitButton *beside = MGGitPush(L(@"Side by Side"), @"rectangle.split.2x1", ^{ [me compare]; });
    beside.toolTip = [L(@"Side by Side") stringByAppendingString:@" (⌘E)"];
    _file = [[MGGitFileView alloc] initWithButtons:@[beside]];
    _right = MGGitBelow(@[_about, MGGitRule(), _files, MGGitRule(), _file], @[@14, @0, @0, @0, @0], 11, 0, 0);
    ((NSLayoutConstraint *)[_right.constraints filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSLayoutConstraint *c, id x) { return c.firstAttribute == NSLayoutAttributeTop && c.secondItem == self->_about; }]].firstObject).constant = 9;
    [_files.heightAnchor constraintEqualToAnchor:_right.heightAnchor multiplier:0.21].active = YES;
    [self showLimits];
    return self;
}

#pragma mark What is shown

- (void)showPath:(NSString *)path isFile:(BOOL)isFile { _path = [path copy] ?: @""; _isFile = isFile; [self again]; }
- (void)showBranch:(MGGitBranch *)branch { _branch = branch; _onlyCurrent = NO; [self again]; }
- (void)showPerson:(NSString *)name mail:(NSString *)mail { _person = [name copy]; _mail = [mail copy]; [self again]; }
- (void)clear {
    _path = @"";
    _isFile = NO;
    if (_mail && self.cleared) self.cleared();
    _person = _mail = nil;
    if (!_wanted) _wanted = _shown.identifier;
    [self again];
}

- (void)showLimits {
    NSMutableArray *parts = [NSMutableArray array];
    if (_path.length) [parts addObject:[NSString stringWithFormat:L(@"Only %@"), _path.lastPathComponent]];
    if (_mail) [parts addObject:[NSString stringWithFormat:L(@"By %@"), _person.length ? _person : _mail]];
    _limits.stringValue = [parts componentsJoinedByString:@"  ·  "];
    _limits.toolTip = _path.length ? _path : _mail;
    _limitRow.hidden = !parts.count;

    __weak MGGitHistory *me = self;
    NSMenu *menu = _filter.menu;
    [menu removeAllItems];
    MGGitItem(menu, L(@"All branches"), nil, ^{ [me showBranch:nil]; });
    NSString *now = self.repo.branch;
    MGGitItem(menu, now ? [NSString stringWithFormat:L(@"Only %@"), now] : L(@"Current branch"), @"checkmark", ^{ [me showCurrent]; });
    if (_branch) MGGitItem(menu, [NSString stringWithFormat:L(@"Only %@"), _branch.shown], _branch.kind == MGGitTag ? @"tag" : _branch.kind == MGGitThere ? @"cloud" : @"arrow.triangle.branch", ^{});
    [_filter selectItemAtIndex:_branch ? 2 : _onlyCurrent ? 1 : 0];
    _filter.toolTip = _filter.titleOfSelectedItem;
}
- (void)showCurrent { _branch = nil; _onlyCurrent = YES; [self again]; }

/// Everything the commits and the labels depend on.
- (NSString *)stateNow {
    MGGitStatus *status = self.repo.status;
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@ %d", status.commit, status.changes.count > 0];
    for (MGGitBranch *b in self.host.references) [text appendFormat:@"\n%@ %@", b.reference, b.identifier];
    return text;
}

- (void)update {
    if (_seen != self.host.references) [self readLabels];
    if (!self.repo.git || self.host.trouble) { [_list say:self.host.trouble ?: @"" symbol:@"exclamationmark.triangle"]; return; }
    // The branches come a moment after the repository; without them everything would be read twice.
    if (!self.host.references || (!self.repo.status && !self.repo.problem)) { if (!_log) [_list say:L(@"Git is reading the history…") symbol:@"hourglass"]; return; }
    if ([self.stateNow isEqualToString:_state]) return;
    [self again];
}

- (void)readLabels {
    _seen = self.host.references;
    NSMutableDictionary<NSString *, NSMutableArray<MGGitBranch *> *> *all = [NSMutableDictionary dictionary];
    for (MGGitBranch *b in _seen) {
        NSMutableArray *here = all[b.identifier] ?: (all[b.identifier] = [NSMutableArray array]);
        [here addObject:b];
    }
    for (NSString *commit in all.allKeys) {
        NSMutableArray<MGGitBranch *> *here = all[commit];
        // Where a branch and its copy on the server are the same, one of them says enough.
        NSMutableSet *known = [NSMutableSet set];
        for (MGGitBranch *b in here) if (b.kind == MGGitHere && b.upstream) [known addObject:b.upstream];
        [here filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGGitBranch *b, id x) { return b.kind != MGGitThere || ![known containsObject:b.shown]; }]];
        [here sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(MGGitBranch *a, MGGitBranch *b) { return [@(a.isCurrent ? -1 : a.kind) compare:@(b.isCurrent ? -1 : b.kind)]; }];
    }
    _labels = all;
    _list.table.needsDisplay = YES;
    [_list.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; }];
}

/// Reads from the beginning. What is seen now stays until there is something new.
- (void)again {
    [self showLimits];
    MGGit *git = self.repo.git;
    if (!git || !self.host.references) return;
    [_next stop];
    _state = self.stateNow;
    [self countUnsent];
    MGGitLog *log = [[MGGitLog alloc] initWithGit:git];
    log.path = _path;
    log.isFile = _isFile;
    log.from = _branch ? _branch.reference : _onlyCurrent ? @"HEAD" : nil;
    log.mail = _mail;
    log.hasChanges = self.repo.status.changes.count && !_path.length && !_mail && (!_branch || _branch.isCurrent);
    __weak MGGitHistory *me = self;
    __weak MGGitLog *weak = log;
    log.changed = ^{ [me changed:weak]; };
    _next = log;
    [log read:MAX((NSUInteger)FirstCommits, MIN(_log.commits.count, 20000u))];
}
/// Two and more of them can be put in order.
- (void)countUnsent {
    MGGit *git = self.repo.git;
    NSString *state = _state;
    __block NSArray<MGGitCommit *> *unsent;
    if (self.repo.look.unfinished) { _unsentRow.hidden = YES; return; }
    [self.repo run:^{ unsent = [git unsent:nil]; } then:^{
        if (self->_state != state) return;
        self->_unsentRow.hidden = ![MGGitWork canOrder:unsent];
        self->_unsent.stringValue = [NSString stringWithFormat:L(@"Commits not sent yet: %@"), MGFormatCount(unsent.count)];
    }];
}
- (void)showButtons { _order.enabled = !self.host.isBusy && !self.repo.look.unfinished; }
- (void)readOn { if (!_log.isDone) [_log read:_log.commits.count + 1000]; }

- (void)changed:(MGGitLog *)log {
    if (!log) return;
    BOOL fresh = log == _next;
    if (fresh) {
        if (!log.commits.count && !log.isDone && !log.problem) return;
        if (!_wanted && !_field.stringValue.length) _wanted = _shown.identifier;
        [_log stop];
        _log = log;
        _next = nil;
        _columns = 0;
    } else if (log != _log) return;
    _list.count = log.commits.count;
    [_list say:log.problem ? log.problem.gitDetails ?: L(@"Git could not do this.") : _path.length || _mail || _branch ? L(@"No commit fits.") : L(@"There are no commits yet.") symbol:log.problem ? @"exclamationmark.triangle" : @"clock"];
    if (fresh) {
        _rows = nil;
        [_hitRows removeAllIndexes];
        if (_searched) [self search];
    }
    [self mapRows];
    if (_wanted) [self seek];
    if (fresh && _list.table.selectedRowIndexes.count == 0 && !_wanted) _list.selected = log.commits.count ? 0 : -1;
    if (fresh || !_shown) [self show];
    if (_seeking) [self stepHit:1];
}

- (MGGitCommit *)at:(NSInteger)row { return row >= 0 && row < (NSInteger)_log.commits.count ? _log.commits[row] : nil; }

- (void)go:(NSString *)commit { _wanted = [commit copy]; if (_log) [self seek]; }
/// Selects the commit that is wanted, and reads on until it is there.
- (void)seek {
    NSUInteger row = [_log.commits indexOfObjectPassingTest:^BOOL(MGGitCommit *c, NSUInteger i, BOOL *stop) { return [c.identifier isEqualToString:self->_wanted]; }];
    if (row != NSNotFound) {
        _wanted = nil;
        _list.selected = row;
        [self show];
    } else if (!_log.isDone && !_log.problem) [_log read:2 * _log.commits.count + 1000];
    else {
        BOOL limited = _path.length || _mail || _branch || _onlyCurrent;
        if (!limited || !_wanted.length || _next) { _wanted = nil; if (_list.selected < 0 && _log.commits.count) _list.selected = 0; [self show]; return; }
        // Only a link or a number can ask for what the limits hide.
        if ([_shown.identifier isEqualToString:_wanted]) { _wanted = nil; _list.selected = _log.commits.count ? 0 : -1; [self show]; return; }
        _branch = nil;
        _onlyCurrent = NO;
        [self clear];
    }
}

#pragma mark Rows

static void Line(CGFloat x, CGFloat y, CGFloat x2, CGFloat y2, NSColor *color, BOOL dashed) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    path.lineWidth = 2;
    [path moveToPoint:NSMakePoint(x, y)];
    if (x == x2) [path lineToPoint:NSMakePoint(x2, y2)];
    else { CGFloat half = (y + y2) / 2; [path curveToPoint:NSMakePoint(x2, y2) controlPoint1:NSMakePoint(x, half) controlPoint2:NSMakePoint(x2, half)]; }
    if (dashed) [path setLineDash:(CGFloat[]){ 2.5, 2.5 } count:2 phase:0];
    [color set];
    [path stroke];
}

/// Returns how wide the graph is.
- (CGFloat)drawLanes:(NSUInteger)index in:(NSRect)r selected:(BOOL)selected {
    MGTheme *theme = MGTheme.current;
    const MGGitLane *lanes;
    MGGitRowLanes row = [_log row:index lanes:&lanes];
    NSUInteger columns = MIN(row.column + 1u, (NSUInteger)MGGitLanes);
    for (int i = 0; i < row.count; i++) columns = MAX(columns, lanes[i].column + 1u);
    if (row.more) columns = MGGitLanes + 1;
    if (columns > _columns) {
        // The descriptions of all rows begin at the same place.
        _columns = columns;
        dispatch_async(dispatch_get_main_queue(), ^{ [self->_list.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger i) { v.needsDisplay = YES; }]; });
    }
    CGFloat width = MIN(_columns * Column, floor(r.size.width * 0.3)), middle = NSMidY(r), left = r.origin.x + Column / 2;
    BOOL cut = width < _columns * Column || row.more;
    [NSGraphicsContext saveGraphicsState];
    NSRectClip(NSMakeRect(r.origin.x - 2, r.origin.y, width + 2, r.size.height));
    BOOL isNow = !_log.commits[index].identifier.length;
    CGFloat dot = left + row.column * Column;
    for (int i = 0; i < row.count; i++) {
        MGGitLane l = lanes[i];
        CGFloat x = left + l.column * Column;
        NSColor *color = [theme lane:l.color];
        if (l.way == MGGitPass) Line(x, r.origin.y, x, NSMaxY(r), color, NO);
        else if (l.way == MGGitIn) Line(x, r.origin.y, dot, middle, color, NO);
        else Line(dot, middle, x, NSMaxY(r), color, isNow);
    }
    NSColor *color = [theme lane:row.color];
    BOOL ring = isNow || _log.commits[index].parents.count > 1;
    NSBezierPath *circle = [NSBezierPath bezierPathWithOvalInRect:NSInsetRect(NSMakeRect(dot, middle, 0, 0), ring ? -4 : -4.5, ring ? -4 : -4.5)];
    [ring ? selected ? [theme mix:theme.accent part:0.1] : theme.background : color set];
    [circle fill];
    if (ring) {
        circle.lineWidth = 2;
        if (isNow) [circle setLineDash:(CGFloat[]){ 2.2, 2 } count:2 phase:0];
        [color set];
        [circle stroke];
    }
    [NSGraphicsContext restoreGraphicsState];
    if (cut && columns * Column > width) MGGitText(@"…", NSMakeRect(r.origin.x + width - 10, r.origin.y + 5, 12, r.size.height - 5), MGTheme.digits, theme.dim);
    return width + 8;
}

/// Returns how much of the width it takes.
static CGFloat Label(MGGitBranch *b, NSRect r, CGFloat most) {
    MGTheme *theme = MGTheme.current;
    enum { Height = 17, Sign = 12 };
    NSColor *letters, *ground = [theme selection:&letters], *tone = b.kind == MGGitHere ? [theme ink:theme.good] : b.kind == MGGitThere ? theme.dim : [theme ink:theme.warn];
    NSFont *font = [NSFont systemFontOfSize:MGTheme.font.pointSize - 2 weight:b.isCurrent ? NSFontWeightSemibold : NSFontWeightMedium];
    enum { Least = 92 };   // of a name that is cut something has to stay
    CGFloat all = ceil([b.shown sizeWithAttributes:@{ NSFontAttributeName: font }].width) + Sign + 14, wide = MIN(most, all);
    if (wide < all && wide < Least) return 0;
    NSRect box = NSMakeRect(r.origin.x, floor(NSMidY(r) - Height / 2.0), wide, Height);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(box, 0.5, 0.5) xRadius:5 yRadius:5];
    [b.isCurrent ? ground : tone set];
    if (b.isCurrent) [path fill]; else [path stroke];
    MGGitSymbol(b.kind == MGGitHere ? @"arrow.triangle.branch" : b.kind == MGGitThere ? @"cloud" : @"tag", NSMakeRect(box.origin.x + 4, box.origin.y, Sign, Height), 9, b.isCurrent ? letters : tone);
    MGGitText(b.shown, NSMakeRect(box.origin.x + 4 + Sign + 3, box.origin.y, wide - Sign - 11, Height), font, b.isCurrent ? letters : tone);
    return wide + 5;
}

/// The widest date, so that the initials stand below each other.
static CGFloat DateWidth(void) {
    static CGFloat width;
    static NSString *known;
    NSString *now = [NSString stringWithFormat:@"%@ %g", MGLanguage.current, MGTheme.digits.pointSize];
    if ([known isEqualToString:now]) return width;
    known = now;
    width = 0;
    NSDate *today = [NSCalendar.currentCalendar startOfDayForDate:NSDate.date];
    for (NSNumber *days in @[@0, @1, @20, @50, @80, @110, @140, @200, @400]) {
        NSString *text = MGGitWhen((time_t)(today.timeIntervalSince1970 + 23 * 3600 + 58 * 60 - days.intValue * 86400.0));
        width = MAX(width, ceil([text sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2);
    }
    return width;
}

- (NSString *)nowText { return [NSString stringWithFormat:L(@"Changes that are not committed yet: %lu"), (unsigned long)self.repo.status.changes.count]; }

- (void)draw:(NSUInteger)index how:(MGGitRow)how {
    MGGitCommit *c = [self at:index];
    if (!c) return;
    enum { WithInitials = 430, Initials = 28 };
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame;
    BOOL wide = r.size.width >= WithInitials;
    if (_log.hasGraph) { CGFloat used = [self drawLanes:index in:r selected:how.selected]; r.origin.x += used; r.size.width -= used; }
    NSFont *font = how.selected ? [NSFont systemFontOfSize:MGTheme.font.pointSize weight:NSFontWeightSemibold] : MGTheme.font;
    if (!c.identifier.length) { MGGitText(self.nowText, r, font, [theme ink:theme.warn]); return; }
    CGFloat date = DateWidth();
    NSString *when = MGGitWhen(c.time);
    CGFloat real = ceil([when sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2;
    MGGitText(when, NSMakeRect(NSMaxX(r) - real, r.origin.y, real, r.size.height), MGTheme.digits, how.selected ? theme.dimOnColor : theme.dim);
    r.size.width -= date + 10;
    if (wide) { MGGitInitials(c.author, c.mail, NSMakeRect(NSMaxX(r) - Initials, r.origin.y, Initials, r.size.height), nil); r.size.width -= Initials + 8; }

    NSArray<MGGitBranch *> *labels = _labels[c.identifier];
    CGFloat room = floor(r.size.width * 0.55);
    NSUInteger shown = 0;
    for (MGGitBranch *b in labels) {
        if (shown == MostLabels) break;
        CGFloat used = Label(b, r, MIN(150, room));
        if (!used) break;
        r.origin.x += used;
        r.size.width -= used;
        room -= used;
        shown++;
    }
    if (labels.count > shown) { CGFloat used = MGGitText([NSString stringWithFormat:@"+%lu", (unsigned long)(labels.count - shown)], NSMakeRect(r.origin.x, r.origin.y, 34, r.size.height), MGTheme.digits, theme.dim) + 6; r.origin.x += used; r.size.width -= used; }
    if (labels.count) { r.origin.x += 2; r.size.width -= 2; }

    NSIndexSet *places;
    if ([_hitRows containsIndex:index]) {
        NSRange found = _how == MGGitSearchWords ? [c.subject rangeOfString:_searched options:NSCaseInsensitiveSearch] : NSMakeRange(NSNotFound, 0);
        places = [NSIndexSet indexSetWithIndexesInRange:found.length ? found : NSMakeRange(0, c.subject.length)];
    }
    if (places) MGGitMarked(c.subject, places, r, font, theme.text); else MGGitCut(c.subject, r, font, theme.text, NSLineBreakByTruncatingTail);
}

- (NSString *)spoken:(NSUInteger)row {
    MGGitCommit *c = [self at:row];
    if (!c) return nil;
    if (!c.identifier.length) return self.nowText;
    NSMutableArray *parts = [NSMutableArray arrayWithObjects:c.subject, c.author, MGGitWhen(c.time), nil];
    for (MGGitBranch *b in _labels[c.identifier]) [parts addObject:b.shown];
    if ([_hitRows containsIndex:row]) [parts addObject:L(@"found|search")];
    return [parts componentsJoinedByString:@", "];
}
- (NSString *)tip:(NSUInteger)row {
    MGGitCommit *c = [self at:row];
    if (!c.identifier.length) return nil;
    NSMutableArray *lines = [NSMutableArray arrayWithObjects:c.subject, [NSString stringWithFormat:@"%@, %@", c.author, MGGitWhen(c.time)], nil];
    for (MGGitBranch *b in _labels[c.identifier]) { if (lines.count > 14) { [lines addObject:@"…"]; break; } [lines addObject:b.shown]; }
    return [lines componentsJoinedByString:@"\n"];
}

#pragma mark The commit on the right

- (void)chosen { _seeking = NO; _wanted = nil; [self showCounter]; [self show]; }
- (void)open {
    MGGitCommit *c = [self at:_list.selected];
    if (c && !c.identifier.length) self.host.page = MGGitPageChanges; else if (c) [self compare];
}

- (void)follow:(NSString *)target {
    if ([target isEqualToString:@"changes"]) { self.host.page = MGGitPageChanges; return; }
    [self go:target];
    [self.host.window makeFirstResponder:_list.table];
}

- (void)write:(NSString *)message sent:(BOOL)isSent {
    MGTheme *theme = MGTheme.current;
    MGGitCommit *c = _shown;
    NSMutableAttributedString *all = [NSMutableAttributedString new];
    CGFloat size = NSFont.systemFontSize;
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.paragraphSpacing = 3;
    void (^add)(NSString *, NSFont *, NSColor *, NSString *) = ^(NSString *text, NSFont *font, NSColor *color, NSString *link) {
        NSMutableDictionary *look = [@{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: style } mutableCopy];
        look[NSLinkAttributeName] = link;
        [all appendAttributedString:[[NSAttributedString alloc] initWithString:text attributes:look]];
    };
    NSFont *small = [NSFont systemFontOfSize:NSFont.smallSystemFontSize + 0.5], *plain = [NSFont systemFontOfSize:size];
    if (!c) { _about.text = all; return; }
    if (!c.identifier.length) {
        add([self.nowText stringByAppendingString:@"\n"], [NSFont systemFontOfSize:size + 1 weight:NSFontWeightSemibold], theme.text, nil);
        add(L(@"Go to the changes"), small, theme.accent, @"changes");
        _about.text = all;
        return;
    }
    message = [message stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSUInteger end = [message rangeOfString:@"\n"].location;
    add([[message substringToIndex:end == NSNotFound ? message.length : end] stringByAppendingString:@"\n"], [NSFont systemFontOfSize:size + 1 weight:NSFontWeightSemibold], theme.text, nil);
    add([NSString stringWithFormat:@"%@  ·  %@  ·  %@", c.author, MGGitWhen(c.time), [c.identifier substringToIndex:MIN(7u, c.identifier.length)]], small, theme.dim, nil);
    if (!isSent) { add(@"  ·  ", small, theme.dim, nil); add(L(@"not sent yet"), small, [theme ink:theme.warn], nil); }
    // Only among what is read: Git itself cannot tell what came after a commit.
    NSMutableArray<NSString *> *after = [NSMutableArray array];
    NSArray<MGGitCommit *> *commits = _log.commits;
    NSInteger row = _list.selected;
    if (_log.hasGraph) for (NSInteger i = MIN(row, (NSInteger)commits.count) - 1; i >= 0 && i > row - 5000 && after.count < 4; i--) if (commits[i].identifier.length && [commits[i].parents containsObject:c.identifier]) [after addObject:commits[i].identifier];
    for (int next = 0; next < 2; next++) {
        NSArray<NSString *> *ones = next ? after : c.parents;
        if (!ones.count) continue;
        add(next && c.parents.count ? @"     " : @"\n", small, theme.dim, nil);
        add([next ? L(@"Next:") : L(@"Previous:") stringByAppendingString:@" "], small, theme.dim, nil);
        for (NSString *one in ones) { add([one substringToIndex:MIN(7u, one.length)], [NSFont monospacedDigitSystemFontOfSize:small.pointSize weight:NSFontWeightRegular], theme.accent, one); if (one != ones.lastObject) add(@", ", small, theme.dim, nil); }
    }
    NSString *body = end == NSNotFound ? @"" : [[message substringFromIndex:end] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (body.length) { add(@"\n", small, theme.dim, nil); add(body, plain, theme.text, nil); }
    _about.text = all;
}

- (void)show {
    MGGitCommit *c = [self at:_list.selected];
    BOOL isNow = c && !c.identifier.length;
    if (c && !isNow && [c.identifier isEqualToString:_shown.identifier]) { _shown = c; return; }   // read again, and still the same
    _shown = c;
    [self write:c.subject sent:YES];
    if (!c || isNow) { [self showFiles:isNow ? self.repo.status.changes : nil]; return; }
    MGGit *git = self.repo.git;
    __block NSArray *files;
    __block NSString *message;
    __block BOOL sent;
    BOOL server = self.repo.look.address.kind != MGGitServerNone;
    [self.repo run:^{
        if (self->_shown != c) return;   // somebody goes quickly through the list
        files = [git filesOf:c error:nil];
        message = [git messageOf:c mail:nil error:nil];
        sent = !server || [git isSent:c.identifier];
    } then:^{
        if (self->_shown != c || !files) return;
        [self write:message.length ? message : c.subject sent:sent];
        [self showFiles:files];
    }];
}

- (void)showFiles:(NSArray<MGGitChange *> *)files {
    NSString *before = _file.file.path;
    _touched = files;
    _files.count = files.count;
    [_files say:_shown ? L(@"No file was changed.") : @"" symbol:_shown ? @"doc" : @""];
    // With the history of one file it is that file.
    NSUInteger row = [files indexOfObjectPassingTest:^BOOL(MGGitChange *f, NSUInteger i, BOOL *stop) { return self->_path.length ? [f.path isEqualToString:self->_path] || [f.path hasPrefix:[self->_path stringByAppendingString:@"/"]] : [f.path isEqualToString:before]; }];
    _files.selected = !files.count ? -1 : row == NSNotFound ? 0 : (NSInteger)row;
    [self showFile];
}
- (MGGitChange *)file { NSInteger row = _files.selected; return row >= 0 && row < (NSInteger)_touched.count ? _touched[row] : nil; }

- (void)showFile {
    MGGitChange *c = self.file;
    MGGitCommit *commit = _shown;
    MGGit *git = self.repo.git;
    _file.head.buttons.firstObject.enabled = c && !c.isFolder;
    [_file show:c of:self.repo with:^MGGitDiff *(NSError **error) { return commit.identifier.length ? [git diff:c in:commit error:error] : [git diff:c from:@"HEAD" to:nil whole:YES ignoreSpaces:NO error:error]; }];
}

- (void)compare {
    NSArray<MGGitCommit *> *two = self.pair;
    if (two) { [MGGitCompare open:self.repo from:[MGGitVersion commit:two[1]] to:[self versionOf:two[0]] paths:nil file:self.file.path]; return; }
    MGGitCommit *c = _shown;
    if (!c) return;
    [MGGitCompare open:self.repo from:c.identifier.length ? [MGGitVersion before:c] : MGGitVersion.last to:[self versionOf:c] paths:nil file:self.file.path];
}
- (MGGitVersion *)versionOf:(MGGitCommit *)c { return c.identifier.length ? [MGGitVersion commit:c] : MGGitVersion.disk; }
/// Two selected commits, the newer one first.
- (NSArray<MGGitCommit *> *)pair {
    NSIndexSet *rows = _list.table.selectedRowIndexes;
    if (rows.count != 2 || rows.lastIndex >= _log.commits.count) return nil;
    return [_log.commits objectsAtIndexes:rows];
}

#pragma mark Menus

- (NSMenu *)menuFor:(NSUInteger)row {
    MGGitCommit *c = [self at:row];
    if (!c) return nil;
    if (![_list.table.selectedRowIndexes containsIndex:row]) { _list.selected = row; [self chosen]; }
    __weak MGGitHistory *me = self;
    id<MGGitHost> host = self.host;
    MGGitRepo *repo = self.repo;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    BOOL can = !host.isBusy && !repo.look.unfinished;
    NSArray<MGGitCommit *> *chosen = [_log.commits objectsAtIndexes:[_list.table.selectedRowIndexes indexesPassingTest:^BOOL(NSUInteger i, BOOL *stop) { return i < self->_log.commits.count; }]];
    if (chosen.count > 1) {
        if (self.pair) MGGitItem(menu, L(@"Compare the Selected Ones"), @"rectangle.split.2x1", ^{ [me compare]; });
        [self addTakeOver:chosen to:menu can:can];
        return menu;
    }
    if (!c.identifier.length) { MGGitItem(menu, L(@"Go to the changes"), @"doc.text", ^{ host.page = MGGitPageChanges; }); return menu; }
    MGGitVersion *this = [MGGitVersion commit:c], *marked = MGGitCompare.marked;
    MGGitItem(menu, L(@"Compare with the Files on Disk"), @"rectangle.split.2x1", ^{ [MGGitCompare open:repo from:this to:MGGitVersion.disk paths:nil file:nil]; });
    MGGitItem(menu, L(@"Open in the Other Panel"), @"clock.arrow.circlepath", ^{ [host visit:this]; });
    if (marked && ![marked.reference isEqualToString:c.identifier]) MGGitItem(menu, [NSString stringWithFormat:L(@"Compare with %@"), marked.name], nil, ^{ [MGGitCompare open:repo from:marked to:this paths:nil file:nil]; });
    MGGitItem(menu, L(@"Mark as First for Comparing"), @"flag", ^{ MGGitCompare.marked = this; [host say:[NSString stringWithFormat:L(@"Marked: %@"), this.name]]; });
    [menu addItem:NSMenuItem.separatorItem];
    NSString *name = [c.identifier substringToIndex:7];
    MGGitItem(menu, L(@"New Branch from Here…"), @"plus", can ? ^{ [host newBranchAt:c.identifier called:name]; } : nil);
    MGGitItem(menu, L(@"New Tag…"), @"tag", can ? ^{ [MGGitWork newTagAt:c.identifier called:name of:repo in:host.window then:^(BOOL done) { if (done) [repo refresh]; }]; } : nil);
    for (MGGitBranch *b in _labels[c.identifier]) if (b.kind == MGGitHere && !b.isCurrent) MGGitItem(menu, [NSString stringWithFormat:L(@"Switch to %@"), b.name], @"arrow.triangle.swap", can ? ^{ [host switchTo:b]; } : nil);
    [menu addItem:NSMenuItem.separatorItem];
    [self addTakeOver:@[c] to:menu can:can];
    MGGitItem(menu, L(@"Revert Safely…"), @"arrow.uturn.backward", can ? ^{ [host join:^(MGGitSaid said) { [MGGitWork revert:c of:repo in:host.window then:said]; }]; } : nil);
    [menu addItem:NSMenuItem.separatorItem];
    MGGitItem(menu, L(@"Copy Number"), @"doc.on.doc", ^{ MGCopyText(c.identifier); [host say:L(@"Copied|text")]; });
    MGGitItem(menu, L(@"Save Changes as a Patch…"), @"square.and.arrow.down", c.parents.count < 2 ? ^{ [me savePatch:c]; } : nil);
    MGGitAddress *address = repo.look.address;
    if (address.kind == MGGitServerGitHub) MGGitItem(menu, L(@"Open on GitHub"), @"safari", ^{ [me openPage:c]; });
    return menu;
}
/// A joined branch cannot be taken over as one commit. The newest ones come first in the list.
- (void)addTakeOver:(NSArray<MGGitCommit *> *)commits to:(NSMenu *)menu can:(BOOL)can {
    id<MGGitHost> host = self.host;
    for (MGGitCommit *c in commits) if (!c.identifier.length || c.parents.count > 1) can = NO;
    MGGitItem(menu, L(@"Take Over to the Current Branch…"), @"square.and.arrow.down.on.square", can ? ^{ [host join:^(MGGitSaid said) { [MGGitWork takeOver:commits.reverseObjectEnumerator.allObjects of:host.repo in:host.window then:said]; }]; } : nil);
}
- (void)openPage:(MGGitCommit *)c {
    MGGitRepo *repo = self.repo;
    MGGit *git = repo.git;
    __block BOOL sent;
    [repo run:^{ sent = [git isSent:c.identifier]; } then:^{
        if (sent) [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:[NSString stringWithFormat:@"%@/commit/%@", repo.look.address.page, c.identifier]]];
        else [self.host say:L(@"This commit is only on this Mac. Send it first.")];
    }];
}

- (void)save:(NSString *)name with:(BOOL (^)(MGGit *git, NSString *file, NSError **error))save {
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = name;
    panel.canCreateDirectories = YES;
    MGGitRepo *repo = self.repo;
    MGGit *git = repo.git;
    NSWindow *window = self.host.window;
    [panel beginSheetModalForWindow:window completionHandler:^(NSModalResponse answer) {
        NSString *file = panel.URL.path;
        if (answer != NSModalResponseOK || !file) return;
        __block BOOL done;
        __block NSError *error;
        [repo run:^{ NSError *e; done = save(git, file, &e); error = e; } then:^{
            if (done) [self.host say:[NSString stringWithFormat:L(@"Saved: %@"), file.lastPathComponent]]; else [MGGitWork explain:error of:repo in:window again:nil];
        }];
    }];
}
- (void)savePatch:(MGGitCommit *)c { [self save:[[c.identifier substringToIndex:7] stringByAppendingString:@".patch"] with:^BOOL(MGGit *git, NSString *file, NSError **error) { return [git savePatch:c.identifier to:file error:error]; }]; }

- (NSMenu *)menuForFile:(NSUInteger)row {
    if (row >= _touched.count) return nil;
    if (_files.selected != (NSInteger)row) { _files.selected = row; [self showFile]; }
    __weak MGGitHistory *me = self;
    MGGitChange *f = _touched[row];
    MGGitCommit *c = _shown;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    MGGitItem(menu, L(@"Open in the Window of Differences"), @"rectangle.split.2x1", f.isFolder ? nil : ^{ [me compare]; });
    MGGitItem(menu, L(@"History of This File"), @"clock", ^{ [me showPath:f.path isFile:!f.isFolder]; });
    if (c.identifier.length) MGGitItem(menu, L(@"Save This Version as…"), @"square.and.arrow.down", f.sign == MGSignDeleted || f.isFolder ? nil : ^{
        [me save:f.path.lastPathComponent with:^BOOL(MGGit *git, NSString *file, NSError **error) { return [git save:f.path in:c.identifier to:file error:error]; }];
    });
    NSString *root = self.repo.place.root;
    MGGitItem(menu, L(@"Copy Path"), @"doc.on.clipboard", ^{ MGCopyText([root stringByAppendingPathComponent:f.path]); });
    return menu;
}

#pragma mark Search

- (BOOL)find { [self.host.window makeFirstResponder:_field]; return YES; }

static NSString *KindName(MGGitSearch how) { return @[L(@"Description or author"), L(@"Changed text"), L(@"Number, branch or tag"), L(@"In the files of this version")][how]; }
- (void)nameSearch {
    __weak MGGitHistory *me = self;
    NSMenu *menu = [NSMenu new];
    for (MGGitSearch how = MGGitSearchWords; how <= MGGitSearchFiles; how++) MGGitItem(menu, KindName(how), nil, ^{ [me searchBy:how]; }).state = how == _how;
    _field.searchMenuTemplate = menu;
    _field.placeholderString = KindName(_how);
    _field.accessibilityLabel = KindName(_how);
    _field.toolTip = [KindName(_how) stringByAppendingString:@" (⌘F)"];
}
- (void)searchBy:(MGGitSearch)how { _how = how; [self nameSearch]; [self find]; _searched = nil; [self searchSoon]; }

- (void)searchSoon {
    NSUInteger turn = ++_turn;
    if (!_field.stringValue.length || _how == MGGitSearchFiles) { [self stopSearch]; return; }   // files wait for Return
    __weak MGGitHistory *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (_how == MGGitSearchWords ? 200 : 450) * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ MGGitHistory *h = me; if (h && h->_turn == turn) [h startSearch]; });
}
/// In a window of its own, because files are found and not commits.
- (void)searchFiles {
    MGGitCommit *c = _shown.identifier.length ? _shown : nil;
    NSString *commit = c.identifier ?: self.repo.status.commit, *text = _field.stringValue;
    if (!commit || !text.length) { NSBeep(); return; }
    NSString *name = c ? [MGGitVersion commit:c].name : [commit substringToIndex:7];
    [self.host search:[MGGitSpace pathOf:_isFile ? _path.stringByDeletingLastPathComponent : _path ?: @"" in:self.repo.place.root commit:commit called:name] for:text];
}
- (BOOL)escape {
    if (!_field.stringValue.length && !_field.currentEditor) return NO;
    _field.stringValue = @"";
    ++_turn;
    [self stopSearch];
    [self.host.window makeFirstResponder:_list.table];
    return YES;
}
- (void)stopSearch {
    [_log stopFinding];
    _searched = nil;
    _hits = nil;
    _hitRows = nil;
    _rows = nil;
    _finding = _seeking = NO;
    [self showHits];
}
- (void)startSearch {
    NSString *text = [_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (!text.length) { [self stopSearch]; return; }
    if ([text isEqualToString:_searched]) return;
    _searched = text;
    [self search];
}
- (void)search {
    ++_turn;
    _hits = [NSMutableSet set];
    _hitRows = [NSMutableIndexSet indexSet];
    _rows = nil;
    _finding = YES;
    _seeking = NO;
    [self mapRows];
    [self showHits];
    NSString *text = _searched;
    __weak MGGitHistory *me = self;
    MGGitLog *log = _log;
    [log find:text by:_how found:^(NSArray<NSString *> *commits, BOOL isDone, NSError *error) {
        MGGitHistory *h = me;
        if (!h || h->_log != log || ![h->_searched isEqualToString:text]) return;
        [h found:commits done:isDone];
    }];
}
/// Where every commit stands. Only a search needs that.
- (void)mapRows {
    if (!_searched) return;
    if (!_rows) { _rows = [NSMutableDictionary dictionary]; _mapped = 0; }
    NSArray<MGGitCommit *> *commits = _log.commits;
    for (; _mapped < commits.count; _mapped++) {
        NSString *commit = commits[_mapped].identifier;
        _rows[commit] = @(_mapped);
        if ([_hits containsObject:commit]) [_hitRows addIndex:_mapped];
    }
    [self showCounter];
}
- (void)found:(NSArray<NSString *> *)commits done:(BOOL)done {
    BOOL first = !_hits.count && commits.count;
    [_hits addObjectsFromArray:commits];
    for (NSString *commit in commits) { NSNumber *row = _rows[commit]; if (row) [_hitRows addIndex:row.unsignedIntegerValue]; }
    _finding = !done;
    if (_how == MGGitSearchName) { if (commits.count) [self go:commits[0]]; }
    else if (first && ![_hitRows containsIndex:MAX(0, _list.selected)]) [self stepHit:1];
    [self showHits];
}
- (void)showHits {
    [self showCounter];
    [_list.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; }];
}
- (void)showCounter {
    if (!_searched) { _counter.stringValue = @""; return; }
    NSInteger row = _list.selected;
    if (!_hits.count) _counter.stringValue = _finding ? L(@"Searching…") : L(@"not found");
    else if (row >= 0 && [_hitRows containsIndex:row]) _counter.stringValue = [NSString stringWithFormat:L(@"%@ of %@"), MGFormatCount([_hitRows countOfIndexesInRange:NSMakeRange(0, row + 1)]), [MGFormatCount(_hits.count) stringByAppendingString:_finding ? @"…" : @""]];
    else _counter.stringValue = [NSString stringWithFormat:L(@"Found: %@"), MGFormatCount(_hits.count)];
}
/// The next one down, or up. Reads on when it is further away than anybody has looked.
- (void)stepHit:(NSInteger)by {
    if (!_searched || !_hits.count) return;
    NSUInteger here = MAX(0, _list.selected), row = by > 0 ? [_hitRows indexGreaterThanIndex:here] : here ? [_hitRows indexLessThanIndex:here] : NSNotFound;
    _seeking = NO;
    if (_list.selected < 0 && by > 0) row = _hitRows.firstIndex;
    if (row == NSNotFound && by > 0 && _hitRows.count < _hits.count && !_log.isDone && !_log.problem) { _seeking = YES; [_log read:2 * _log.commits.count + 1000]; return; }
    if (row == NSNotFound) row = by > 0 ? _hitRows.firstIndex : _hitRows.lastIndex;   // around the end
    if (row == NSNotFound) return;
    _list.selected = row;
    [self chosen];
}
- (BOOL)enter:(BOOL)back {
    if (!_field.currentEditor) return NO;
    if (_how == MGGitSearchFiles) { [self searchFiles]; return YES; }
    if (![_searched isEqualToString:[_field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]]) { ++_turn; [self startSearch]; return YES; }
    [self stepHit:back ? -1 : 1];
    return YES;
}
@end
