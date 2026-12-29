#import "MGGitPanes.h"
#import "MGGitLine.h"
#import "MGProjects.h"
#import "MGGitPill.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

enum { HeaderHeight = 52, Side = 12, LeastWidth = 900, LeastHeight = 560, WideFrom = 1100 };

/// Name and branch on the left, the buttons on the right. They stay where they are; only the one that makes sense now
/// stands out. When the words are too long for the window, the buttons keep only their pictures.
@interface MGGitHeader : NSView
@property NSImageView *sign;
@property NSTextField *name;
@property MGGitPill *pill;
@property NSArray<MGGitButton *> *buttons;
@property MGGitButton *back;   // never has words
@end
@implementation MGGitHeader
- (void)layout {
    [super layout];
    enum { Gap = 8, LeastName = 60, LeastPill = 90 };
    CGFloat width = self.bounds.size.width, middle = self.bounds.size.height / 2, left = self.window.styleMask & NSWindowStyleMaskFullScreen ? 16 : 90, right = width - Side, all = 0;
    NSMutableArray<MGGitButton *> *seen = [NSMutableArray array];
    if (!self.back.hidden) { [seen addObject:self.back]; all += 34 + Gap; }
    for (MGGitButton *b in self.buttons) if (!b.hidden) { [seen addObject:b]; b.imagePosition = NSImageLeading; b.title = b.accessibilityLabel; all += b.fittingSize.width + Gap; }
    CGFloat name = self.name.intrinsicContentSize.width + 6;
    // The stressed one keeps its words the longest.
    for (int round = 0; round < 2; round++) for (MGGitButton *b in seen) {
        if (left + 28 + MIN(name, 160) + 200 + all + 4 * Gap <= width || !b.title.length || b.stressed != round) continue;
        all -= b.fittingSize.width;
        b.title = @"";
        b.imagePosition = NSImageOnly;
        all += MAX(34, b.fittingSize.width);
    }
    for (MGGitButton *b in seen.reverseObjectEnumerator) {
        NSSize size = b.fittingSize;
        size.width = MAX(size.width, 34);
        b.frame = NSMakeRect(right - size.width, floor(middle - size.height / 2), size.width, size.height);
        right -= size.width + Gap;
    }
    self.sign.frame = NSMakeRect(left, floor(middle - 11), 22, 22);
    left += 28;
    CGFloat room = right - 2 * Gap - left;
    name = MIN(name, MAX(LeastName, room - LeastPill - Gap));
    if (room > 400) name = MIN(name, room * 0.45);
    self.name.frame = NSMakeRect(left, floor(middle - self.name.intrinsicContentSize.height / 2), name, self.name.intrinsicContentSize.height);
    left += name + Gap;
    self.pill.frame = NSMakeRect(left, floor(middle - 12), [self.pill fit:MAX(0, right - 2 * Gap - left)], 24);
}
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end

@interface MGGitWindow () <NSWindowDelegate, MGGitHost>
@end

@implementation MGGitWindow {
    MGGitHeader *_header;
    NSView *_body;
    MGGitSplit *_split;
    MGGitLine *_line;       // for commands
    NSTextField *_foot, *_legend;
    MGProgressBar *_bar;
    NSView *_strip;         // what stopped half way
    NSTextField *_stripWords;
    MGGitButton *_breakOff;
    NSLayoutConstraint *_stripHeight;
    BOOL _speaks;           // something was said that goes away by itself
    BOOL _awaited;          // the conflicts are to be shown as soon as they are known
    MGButton *_stop;
    MGJob *_job;            // what is spoken with the server now
    BOOL _told;             // why Git may not work here
    BOOL _working;          // something is being changed
    MGGitPoint *_last;      // what can be taken back
    MGGitWayBack _way;
    MGButton *_undo;        // in the foot, after an operation
    NSUInteger _turn;       // of messages in the foot
    NSPopover *_popover;    // the column of a narrow window
    MGGitSide *_popSide;
}
@synthesize references = _references, author = _author, mail = _mail, shelved = _shelved, standing = _standing, clashes = _clashes;

static NSMutableArray<MGGitWindow *> *windows;
static void (^record)(MGAction *);
+ (void (^)(MGAction *))record { return record; }
+ (void)setRecord:(void (^)(MGAction *))block { record = [block copy]; }

static void (^visit)(MGGitRepo *, MGGitVersion *);
static void (^search)(NSString *, NSString *, NSWindow *);
+ (void (^)(NSString *, NSString *, NSWindow *))search { return search; }
+ (void)setSearch:(void (^)(NSString *, NSString *, NSWindow *))block { search = [block copy]; }
+ (void (^)(MGGitRepo *, MGGitVersion *))visit { return visit; }
+ (void)setVisit:(void (^)(MGGitRepo *, MGGitVersion *))block { visit = [block copy]; }

static NSString *(^folder)(void);
+ (NSString *(^)(void))folder { return folder; }
+ (void)setFolder:(NSString *(^)(void))block { folder = [block copy]; }

+ (instancetype)windowOf:(MGGitRepo *)repo {
    for (MGGitWindow *w in windows) if ([w.repo.place isEqual:repo.place]) return w;
    return nil;
}

+ (instancetype)open:(MGGitRepo *)repo page:(MGGitSheet)page path:(NSString *)path {
    if (!repo) return nil;
    if (!windows) windows = [NSMutableArray array];
    [MGProjects.shared add:repo.place.root];
    MGGitWindow *w = [self windowOf:repo];
    BOOL fresh = !w;
    if (fresh) { w = [[self alloc] initWithRepo:repo page:page]; [windows addObject:w]; }
    if (page == MGGitPageConflicts) w->_awaited = YES;
    else if (page == MGGitPageChanges) { w.changes.wanted = path; if (!fresh) [w.changes update]; }
    else {
        NSString *whole = path.length ? [repo.place.root stringByAppendingPathComponent:path] : nil;
        BOOL folder = NO;
        // A file that is gone still has a history.
        BOOL file = whole && !([NSFileManager.defaultManager fileExistsAtPath:whole isDirectory:&folder] && folder);
        [w.history showPath:path isFile:file];
    }
    if (page != MGGitPageConflicts) w.page = page; else if (!fresh) [w readReferences];
    if (folder) w->_line.folder = folder();
    [w.window makeKeyAndOrderFront:nil];
    if (fresh) { [w focus]; [w remember]; }
    return w;
}

+ (void)refresh {
    for (MGGitWindow *w in windows) {
        [w->_changes keepDraft];
        w.window.appearance = nil;
        [w build];
        [w showPage];
        [w update];
    }
    [MGGitCompare refresh];
}

/// Git remembers what it has looked at, so that from now on it answers faster. That writes into the repository, and without
/// trust it is left out.
- (void)remember {
    MGGit *git = _repo.git;
    if (git) [_repo run:^{ [git refresh:nil]; } then:^{}];
}

- (instancetype)initWithRepo:(MGGitRepo *)repo page:(MGGitSheet)page {
    MGGitFrame *frame = [[MGGitFrame alloc] initWithContentRect:NSMakeRect(0, 0, 1240, 760)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:frame])) return nil;
    _repo = repo;
    _page = page;
    frame.delegate = self;
    frame.titlebarAppearsTransparent = YES;
    frame.titleVisibility = NSWindowTitleHidden;
    frame.toolbar = [[NSToolbar alloc] initWithIdentifier:@"git"];   // empty: it only makes room for the header
    frame.toolbar.allowsUserCustomization = NO;
    frame.toolbarStyle = NSWindowToolbarStyleUnified;
    frame.tabbingMode = NSWindowTabbingModeDisallowed;
    frame.title = [NSString stringWithFormat:@"%@ — Git", repo.place.root.lastPathComponent];
    frame.contentMinSize = NSMakeSize(LeastWidth, LeastHeight);
    __weak MGGitWindow *me = self;
    frame.pressed = ^BOOL(unichar key, NSEventModifierFlags flags) { return [me pressed:key flags:flags]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed:) name:MGGitChanged object:repo];
    [frame center];
    if (![frame setFrameUsingName:@"gitWindow"]) [frame center];
    frame.frameAutosaveName = windows.count ? @"" : @"gitWindow";
    for (MGGitWindow *w in windows) if (NSEqualPoints(w.window.frame.origin, frame.frame.origin)) [frame setFrameOrigin:NSMakePoint(frame.frame.origin.x + 24, frame.frame.origin.y - 24)];
    [self build];
    [self showPage];
    [self readReferences];
    return self;
}

/// What was chosen in a file that is not done yet would be lost.
- (BOOL)windowShouldClose:(NSWindow *)w {
    if (!_conflicts.isEdited) return YES;
    MGAsk(w, L(@"Close the window?"), L(@"What was chosen in this file is not written yet."), @[L(@"Close"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) [w close]; });
    return NO;
}
- (void)windowWillClose:(NSNotification *)n {
    [_changes keepDraft];
    [_popover close];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    dispatch_async(dispatch_get_main_queue(), ^{ [windows removeObject:self]; });
}
- (void)windowDidBecomeKey:(NSNotification *)n { [_repo refresh]; }
- (void)windowDidEnterFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)windowDidExitFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)windowDidResize:(NSNotification *)n { [self fit]; [_line place]; }

- (BOOL)isNarrow { return self.window.contentView.frame.size.width < WideFrom; }
- (void)fit { _split.hidesFirst = self.isNarrow; if (!self.isNarrow) [_popover close]; }

- (MGGitPane *)pane { return @[_changes, _history, _aside, _conflicts][_page]; }

- (BOOL)pressed:(unichar)key flags:(NSEventModifierFlags)flags {
    BOOL shift = flags == NSEventModifierFlagShift, isReturn = key == '\r' || key == NSEnterCharacter;
    MGGitPane *pane = self.pane;
    if (_line.hasFocus && (!flags || shift)) {
        if ([_line pressed:key]) return YES;
        if (key == 27) { [self focus]; return YES; }
        if (key != NSF6FunctionKey) return NO;
    }
    if (!flags || shift) {
        if (isReturn && _side.field.currentEditor) return [_side down] || YES;
        if (isReturn) return [pane enter:shift];
        if (shift) return NO;
        if (key == NSDownArrowFunctionKey && _side.field.currentEditor) return [_side down];
        if (key == NSF4FunctionKey) { [pane edit]; return YES; }
        if (key == NSF7FunctionKey && _page == MGGitPageConflicts) { [_conflicts goToNext]; return YES; }
        if (key == NSF6FunctionKey) { [self nextStop]; return YES; }
        if (key != 27) return NO;
        if (_side.field.currentEditor && _side.field.stringValue.length) { _side.field.stringValue = @""; [_side.field.delegate controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:_side.field]]; return YES; }
        if (_side.field.currentEditor) { [self focus]; return YES; }
        if (![pane escape]) [self.window performClose:nil];
        return YES;
    }
    if (flags == (NSEventModifierFlagCommand | NSEventModifierFlagShift) && key == 'f') { [self findBranch]; return YES; }
    if (flags != NSEventModifierFlagCommand) return NO;
    if (isReturn) { if (_page == MGGitPageChanges) [_changes commitAndSend:NO]; else if (_page == MGGitPageConflicts) [_conflicts finishFile]; return YES; }
    switch (key) {
        case 'w': [self.window performClose:nil]; return YES;
        case '1': case 'g': self.page = MGGitPageChanges; return YES;
        case '2': case 'j': self.page = MGGitPageHistory; return YES;
        case '3': if (_shelved.count) self.page = MGGitPageAside; return YES;
        case '4': self.page = MGGitPageConflicts; return YES;
        case 'z': if ([self.window.firstResponder isKindOfClass:NSText.class]) return NO; [self undo]; return YES;
        case 'f': if (![pane find]) { self.page = MGGitPageHistory; [_history find]; } return YES;
        case 'e': [pane compare]; return YES;
        case 'l': [_line focus]; return YES;
        case 'r': [_repo refresh]; [self readReferences]; return YES;
    }
    return NO;
}
- (void)focus { [self.window makeFirstResponder:self.pane.stops.firstObject]; }
/// From one part of the window to the next one.
- (void)nextStop {
    NSArray<NSView *> *stops = [(self.isNarrow ? @[] : @[_side.list.table]) arrayByAddingObjectsFromArray:self.pane.stops];
    if (!_line.pane.hidden) stops = [stops arrayByAddingObject:_line.output];
    if (!_line.field.hidden) stops = [stops arrayByAddingObject:_line.field];
    NSResponder *now = self.window.firstResponder;
    NSUInteger at = [stops indexOfObjectPassingTest:^BOOL(NSView *v, NSUInteger i, BOOL *stop) { return v == now || ([now isKindOfClass:NSView.class] && [(NSView *)now isDescendantOf:v]); }];
    if (_line.hasFocus) at = stops.count - 1;   // the text that is edited belongs to the window, not to the field
    [self.window makeFirstResponder:stops[at == NSNotFound ? 0 : (at + 1) % stops.count]];
}

- (void)findBranch {
    if (!self.isNarrow) { [_side find]; return; }
    if (!_popover.shown) [self showSide];
    [_popSide find];
}

#pragma mark Building

- (void)build {
    MGTheme *theme = MGTheme.current;
    __weak MGGitWindow *me = self;
    self.window.backgroundColor = theme.chrome;
    [_popover close];
    _popover = nil;

    _header = [MGGitHeader new];
    _header.sign = [NSImageView imageViewWithImage:[MGSymbol(@"arrow.triangle.branch", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightBold]]];
    _header.sign.contentTintColor = MGVivid(MGGitColor(), theme.dark);
    _header.name = MGLabel(_repo.place.root.lastPathComponent, theme.text);
    _header.name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _header.name.toolTip = _repo.place.root;
    _header.pill = [MGGitPill title:@"" run:^{ [me pillPressed]; }];
    _header.pill.bordered = NO;
    NSMutableArray *buttons = [NSMutableArray arrayWithObject:MGGitPush(@"", @"checkmark.circle", ^{ [me goOn]; })];
    for (MGGitAsk what = MGGitAskServer; what <= MGGitSend; what++) [buttons addObject:MGGitPush(@"", [MGGitWork symbolOf:what], ^{ [me server:what then:nil]; })];
    _header.buttons = buttons;
    _header.back = MGGitPush(@"", @"arrow.uturn.backward", ^{ [me undo]; });
    for (NSView *v in [@[_header.sign, _header.name, _header.pill, _header.back] arrayByAddingObjectsFromArray:buttons]) [_header addSubview:v];

    _foot = MGLabel(@"", theme.dim);
    _legend = MGLabel(@"", theme.dim);
    for (NSTextField *f in @[_foot, _legend]) f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_legend setContentCompressionResistancePriority:500 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _bar = [MGProgressBar new];
    [_bar.widthAnchor constraintEqualToConstant:150].active = YES;
    _stop = [MGButton symbol:@"xmark.circle.fill" tip:L(@"Cancel") run:^{ [me stop]; }];
    _undo = [MGButton title:L(@"Undo") run:^{ [me undo]; }];
    _undo.bordered = NO;
    _undo.font = _foot.font;
    _undo.contentTintColor = [theme ink:theme.info];
    _undo.hidden = YES;
    NSStackView *foot = MGRow(@[_bar, _stop, _foot, _undo, MGSpacer(), _legend]);
    foot.detachesHiddenViews = YES;
    [foot.heightAnchor constraintEqualToConstant:18].active = YES;
    _bar.hidden = _stop.hidden = !_job;

    _side = [[MGGitSide alloc] initWithHost:self];
    [self watch:_side];
    _changes = [[MGGitChanges alloc] initWithHost:self];
    _history = [[MGGitHistory alloc] initWithHost:self];
    _aside = [[MGGitAside alloc] initWithHost:self];
    _conflicts = [[MGGitSolve alloc] initWithHost:self];
    _stripWords = MGLabel(@"", theme.text);
    _stripWords.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    _breakOff = MGGitPush(L(@"Break Off and Return"), @"arrow.uturn.backward", ^{ [me breakOff]; });
    NSImageView *sign = [NSImageView imageViewWithImage:MGSymbol(@"exclamationmark.triangle.fill", nil)];
    sign.contentTintColor = [theme ink:theme.warn];
    [_stripWords setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *strip = MGRow(@[sign, _stripWords, _breakOff]);
    strip.edgeInsets = NSEdgeInsetsMake(0, 6, 0, 0);
    _strip = [NSView new];
    _strip.clipsToBounds = YES;
    strip.translatesAutoresizingMaskIntoConstraints = NO;
    [_strip addSubview:strip];
    [NSLayoutConstraint activateConstraints:@[[strip.leadingAnchor constraintEqualToAnchor:_strip.leadingAnchor], [strip.trailingAnchor constraintEqualToAnchor:_strip.trailingAnchor], [strip.topAnchor constraintEqualToAnchor:_strip.topAnchor]]];
    _stripHeight = [_strip.heightAnchor constraintEqualToConstant:0];
    _history.cleared = ^{ MGGitWindow *w = me; [w->_side forget]; [w->_popSide forget]; };

    if (!_line) {
        _line = [[MGGitLine alloc] initWithHost:self];
        _line.openCommit = ^(NSString *commit) { [me openCommit:commit]; };
    } else [_line build];

    _body = [NSView new];
    [_body setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    NSView *all = [NSView new];
    NSStackView *middle = MGColumn(@[_body, _line.pane, _line.bar]);
    middle.spacing = 0;
    middle.detachesHiddenViews = YES;
    for (NSView *v in @[_header, _strip, middle, foot, _line.suggestions]) { v.translatesAutoresizingMaskIntoConstraints = NO; [all addSubview:v]; }
    [NSLayoutConstraint activateConstraints:@[
        [_header.topAnchor constraintEqualToAnchor:all.topAnchor], [_header.leadingAnchor constraintEqualToAnchor:all.leadingAnchor], [_header.trailingAnchor constraintEqualToAnchor:all.trailingAnchor],
        [_header.heightAnchor constraintEqualToConstant:HeaderHeight],
        [_strip.topAnchor constraintEqualToAnchor:_header.bottomAnchor], [_strip.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side], [_strip.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side], _stripHeight,
        [middle.topAnchor constraintEqualToAnchor:_strip.bottomAnchor], [middle.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side], [middle.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side],
        [_line.suggestions.leadingAnchor constraintEqualToAnchor:middle.leadingAnchor constant:30], [_line.suggestions.bottomAnchor constraintEqualToAnchor:_line.bar.topAnchor constant:4],
        [foot.topAnchor constraintEqualToAnchor:middle.bottomAnchor constant:7], [foot.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side + 6], [foot.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side - 6],
        [foot.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-8]]];
    NSSize size = self.window.contentView.frame.size;
    self.window.contentView = all;
    [self.window setContentSize:size];
    [_line place];
}
- (void)watch:(MGGitSide *)side {
    __weak MGGitWindow *me = self;
    side.person = ^(NSString *name, NSString *mail) {
        MGGitWindow *w = me;
        if (!w) return;
        [w->_history showPerson:name mail:mail];
        if (mail) w.page = MGGitPageHistory;
    };
}

#pragma mark Pages

- (void)setPage:(MGGitSheet)page {
    if (page == MGGitPageConflicts && !_standing) { _awaited = YES; [self readReferences]; return; }
    if (_page == page || (page == MGGitPageAside && !_shelved.count)) return;
    [_changes keepDraft];
    _page = page;
    [self showPage];
    [self.pane update];
    [self focus];
}

- (void)showPage {
    // Every page keeps its views, and with them what was chosen and searched.
    BOOL history = _page == MGGitPageHistory;
    [_split removeFromSuperview];
    [_side removeFromSuperview];
    MGGitPane *pane = self.pane;
    [pane.center removeFromSuperview];
    [pane.right removeFromSuperview];
    _split = [MGGitSplit with:@[[MGGitBox with:_side], [MGGitBox with:pane.center], [MGGitBox with:pane.right]]
                       widths:history ? @[@[@180, @206, @340], @[@360, @0, @0], @[@340, @440, @760]] : @[@[@180, @206, @340], _page == MGGitPageConflicts ? @[@200, @250, @420] : @[@300, @380, @520], @[@400, @0, @0]] name:@[@"changes", @"history", @"aside", @"conflicts"][_page]];
    _split.frame = _body.bounds;
    _split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [_body addSubview:_split];
    [self fit];
    [self showHeader];
    [_side update];
    [_popSide update];
    if (!_speaks) [self say:nil];   // what was just said stays in sight
}

/// What was read about the repository is another thing now.
- (void)update {
    [self showHeader];
    [_side update];
    [_popSide update];
    [self showStrip];
    [self.pane update];
    if (_page != MGGitPageConflicts) [_conflicts update];   // it remembers what is solved already
    if (_standing) [self showHeader];   // only now it is known whether everything is solved
}
- (void)showStrip {
    _strip.hidden = !_standing;
    _stripHeight.constant = _standing ? 34 : 0;
    _stripWords.stringValue = _standing ? [MGGitWork wordsOf:_standing] : @"";
    _stripWords.toolTip = _stripWords.stringValue;
    _breakOff.hidden = _standing.isForeign;
    _breakOff.enabled = !self.isBusy;
}
- (void)breakOff {
    if (self.isBusy || !_standing) return;
    [self join:^(MGGitSaid said) { [MGGitWork abort:self->_standing hasWork:self->_conflicts.hasWork of:self->_repo in:self.window then:said]; }];
}

- (void)showHeader {
    [_header.pill show:_repo];
    MGGitNext next = [MGGitWork nextFor:_repo];
    BOOL stuck = next == MGGitNextFinish;
    NSUInteger changes = _repo.status.changes.count;
    MGGitButton *first = _header.buttons[0];
    // In the changes the button for that stands below the message.
    first.hidden = _page == MGGitPageChanges && !stuck;
    first.title = first.accessibilityLabel = stuck ? L(@"Finish…") : !changes ? L(@"Commit") : [NSString stringWithFormat:L(@"Commit (%lu)"), (unsigned long)changes];
    first.enabled = stuck ? _page != MGGitPageConflicts || (_conflicts.isReady && !self.isBusy) : changes;
    first.stressed = stuck || next == MGGitNextCommit;
    first.toolTip = stuck ? _page == MGGitPageConflicts && _conflicts.open ? L(@"Choose first what stays in every file.") : L(@"A merge or something like it was begun here and is not finished.") : L(@"Go to the changes");
    BOOL free = _way == MGGitWayFree || _way == MGGitWayBroken;
    _header.back.hidden = !free;
    _header.back.enabled = !self.isBusy;
    if (free) {
        _header.back.accessibilityLabel = _way == MGGitWayBroken ? L(@"Return to the State Before") : [NSString stringWithFormat:L(@"Undo: %@"), [MGGitWork nameOf:_last.what]];
        _header.back.toolTip = [_header.back.accessibilityLabel stringByAppendingString:@" (⌘Z)"];
    }
    for (MGGitAsk what = MGGitAskServer; what <= MGGitSend; what++) {
        MGGitButton *b = _header.buttons[what + 1];
        b.title = b.accessibilityLabel = [MGGitWork titleOf:what for:_repo];
        b.toolTip = [MGGitWork tipOf:what for:_repo];
        b.enabled = !self.isBusy && [MGGitWork can:what of:_repo];
        b.stressed = (what == MGGitGet && next == MGGitNextGet) || (what == MGGitSend && next == MGGitNextSend);
        b.hidden = _repo.look.address.kind == MGGitServerNone;
    }
    _header.needsLayout = YES;
    [self.pane showButtons];
}
- (void)goOn {
    if ([MGGitWork nextFor:_repo] == MGGitNextFinish) { if (_page == MGGitPageConflicts || _conflicts.isReady) [_conflicts finish]; else self.page = MGGitPageConflicts; }
    else self.page = MGGitPageChanges;
}

- (void)pillPressed { if (self.isNarrow) [self showSide]; else [self findBranch]; }
- (void)showSide {
    if (_popover.shown) { [_popover close]; return; }
    _popSide = [[MGGitSide alloc] initWithHost:self];
    [self watch:_popSide];
    _popSide.frame = NSMakeRect(0, 0, 270, MIN(460, self.window.contentView.frame.size.height - 80));
    NSViewController *controller = [NSViewController new];
    controller.view = [MGGitBox with:_popSide];
    controller.preferredContentSize = _popSide.frame.size;
    _popover = [NSPopover new];
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.animates = MGMotion();
    _popover.contentViewController = controller;
    _popover.appearance = MGTheme.current.appearance;
    [_popover showRelativeToRect:_header.pill.bounds ofView:_header.pill preferredEdge:NSRectEdgeMaxY];
}

/// The repository is not the same any more.
- (void)changed:(NSNotification *)n {
    if (!_repo.look) { [self close]; return; }
    if (!_repo.problem) _told = NO;
    else if (!_told && !_repo.status && !self.window.attachedSheet) { _told = YES; [MGGitWork explain:_repo.problem of:_repo in:self.window again:nil]; }
    [self showHeader];
    [_side update];
    [_popSide update];
    [_changes update];   // also while it is not seen: its ticks belong to the files of now
    [self readReferences];
}

/// Branches, tags and who works here: once for all parts of the window.
- (void)readReferences {
    [_line update];
    MGGit *git = _repo.git;
    if (!git) { [self.pane update]; return; }
    __block NSArray<MGGitBranch *> *found;
    __block NSString *author, *mail;
    __block NSArray<MGGitShelved *> *shelved;
    __block MGGitPoint *last;
    __block MGGitWayBack way = MGGitWayUnknown;
    __block MGGitStanding *standing;
    __block BOOL half;   // something that stopped has a way back of its own
    __block NSArray<MGGitClash *> *clashes;
    BOOL wanted = _awaited, stuck = wanted || _standing || [MGGitWork nextFor:_repo] == MGGitNextFinish;
    __weak MGGitWindow *me = self;
    [_repo run:^{ found = [git references:nil]; NSString *m; author = [git authorName:&m]; mail = m; shelved = [git shelved:nil]; MGGitWayBack w = MGGitWayUnknown; half = git.place.unfinished; last = [git lastPoint:&w error:nil]; half |= git.place.unfinished != 0; way = last ? w : MGGitWayUnknown; if (stuck) { standing = [git standing:nil]; clashes = standing ? [git clashes:nil] : nil; } } then:^{
        MGGitWindow *w = me;
        if (!w) return;
        w->_author = author;
        w->_mail = mail;
        if (shelved && ![[shelved valueForKeyPath:@"commit.identifier"] isEqual:[w->_shelved valueForKeyPath:@"commit.identifier"]]) w->_shelved = shelved;
        // What was read before it stopped knows nothing of it.
        BOOL counts = stuck || [MGGitWork nextFor:w->_repo] != MGGitNextFinish;
        if (counts && ![KeyOf(standing, clashes) isEqualToString:KeyOf(w->_standing, w->_clashes)]) { w->_standing = standing; w->_clashes = clashes; }
        BOOL broken = way == MGGitWayBroken && w->_way != way && !half && !w->_standing && !w->_repo.look.unfinished && !w.isBusy;
        w->_last = last;
        w->_way = way;
        if (broken) [w say:L(@"The last operation was interrupted.") back:L(@"Return to the State Before") for:60];
        if (w->_page == MGGitPageAside && !w->_shelved.count) w.page = MGGitPageChanges;
        if (wanted) w->_awaited = NO;
        if (wanted && w->_standing) w.page = MGGitPageConflicts;
        if (w->_page == MGGitPageConflicts && !w->_standing && !w->_awaited) w.page = MGGitPageChanges;
        // The same ones keep their place on the screen.
        if (!w->_references || !Same(found, w->_references)) w->_references = found ?: w->_references ?: @[];
        [w update];
    }];
}
static NSString *KeyOf(MGGitStanding *s, NSArray<MGGitClash *> *files) {
    return s ? [NSString stringWithFormat:@"%ld %@ %@ %ld %ld %d %d %@", (long)s.what, s.mine, s.other, (long)s.turn, (long)s.turns, s.isOwn, s.isForeign, [[files valueForKey:@"key"] componentsJoinedByString:@"\n"]] : @"";
}
static BOOL Same(NSArray<MGGitBranch *> *a, NSArray<MGGitBranch *> *b) {
    if (a.count != b.count) return NO;
    for (NSUInteger i = 0; i < a.count; i++) {
        MGGitBranch *x = a[i], *y = b[i];
        if (x.isCurrent != y.isCurrent || x.isGone != y.isGone || x.ahead != y.ahead || x.behind != y.behind || ![x.reference isEqualToString:y.reference] || ![x.identifier isEqualToString:y.identifier]
            || (x.upstream != y.upstream && ![x.upstream isEqualToString:y.upstream])) return NO;
    }
    return YES;
}

- (void)say:(NSString *)text { [self say:text back:nil for:6]; }
- (void)sayDone:(NSString *)text { [self say:text back:L(@"Undo") for:10]; }
- (void)say:(NSString *)text back:(NSString *)back for:(int)seconds {
    NSUInteger turn = ++_turn;
    NSArray *usual = @[L(@"Here you see what has changed since the last commit."), L(@"All commits, the latest ones first."), L(@"Changes that wait until you bring them back."), L(@"Both sides have changed these files at the same place. Choose what stays.")];
    _speaks = text != nil;
    _undo.hidden = !back;
    if (back) _undo.title = back;
    _foot.stringValue = text ?: _job ? text ?: _job.title : usual[_page];
    _foot.textColor = text ? MGTheme.current.text : MGTheme.current.dim;
    NSMutableArray *legend = [NSMutableArray array];
    for (NSNumber *sign in @[@(MGSignChanged), @(MGSignNew), @(MGSignDeleted), @(MGSignRenamed), @(MGSignConflict)])
        [legend addObject:[NSString stringWithFormat:@"%@ %@", MGSignLetter(sign.intValue), [MGGitPill wordFor:sign.intValue]]];
    _legend.stringValue = [legend componentsJoinedByString:@"    "];
    if (!text) return;
    NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
    __weak MGGitWindow *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, seconds * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ MGGitWindow *w = me; if (w && w->_turn == turn) [w say:nil]; });
}

- (NSString *)trouble {
    if (MGGitRepo.isMissing) return L(@"Git is not installed on this Mac.");
    NSError *e = _repo.problem;
    if (!e || ![e.domain isEqualToString:MGGitDomain]) return nil;
    return e.code == MGGitNotTrusted ? L(@"Git waits until you trust this repository.") : e.code == MGGitNotOwner ? L(@"This folder belongs to another user.") : L(@"Git could not do this.");
}

#pragma mark Work

- (BOOL)isBusy { return _working || _job != nil; }
- (BOOL)isSpeaking { return _job != nil; }
- (void)record:(MGAction *)action { if (record) record(action); }

- (void)search:(NSString *)folder for:(NSString *)text { if (search) search(folder, text, self.window); }
- (void)visit:(MGGitVersion *)version { [_popover close]; if (visit) visit(_repo, version); }

- (void)begin { _working = YES; [self showHeader]; }
- (void)end { _working = NO; [self showHeader]; }
- (void)work:(BOOL (^)(MGGit *, NSError **))work then:(void (^)(BOOL))then {
    [self begin];
    [MGGitWork with:_repo in:self.window do:work then:^(BOOL done) { [self end]; if (then) then(done); }];
}
- (void)join:(void (^)(MGGitSaid))work {
    if (self.isBusy) return;
    [_popover close];
    [self begin];
    work(^(NSString *text, BOOL undo) {
        [self end];
        if (undo) [self sayDone:text]; else if (text) [self say:text];
    });
}
- (void)undo {
    if (self.isBusy) return;
    __block MGGitPoint *point;
    __block MGGitWayBack way = MGGitWayUnknown;
    __block NSString *words;
    // What it is, is asked again: another program may have been here.
    [self work:^BOOL(MGGit *git, NSError **error) {
        NSError *e;
        MGGitWayBack w = MGGitWayUnknown;
        NSString *message;
        point = [git lastPoint:&w error:&e];
        way = w;
        if (!point) { if (error) *error = e; return !e; }
        BOOL done = way == MGGitWayChanged || way == MGGitWaySent || [git undo:point message:&message error:error];
        words = message;
        return done;
    } then:^(BOOL done) {
        if (!done) return;
        [self say:!point ? L(@"There is nothing to undo.") : way == MGGitWaySent ? L(@"It is already on the server, so it cannot be undone.") : way == MGGitWayChanged ? L(@"Something has changed since then, so it is not undone automatically.")
            : [NSString stringWithFormat:L(@"Undone: %@"), [MGGitWork nameOf:point.what]]];
        if (words.length) [self->_changes putBack:words];
    }];
}
- (void)arrived:(BOOL)done aside:(BOOL)aside {
    [self end];
    if (done) [self say:aside ? [NSString stringWithFormat:L(@"Branch: %@. Your changes are put aside in the Git window."), [_repo.place head:NULL] ?: @""] : [NSString stringWithFormat:L(@"This is the branch %@ now."), [_repo.place head:NULL] ?: @""]];
}
- (void)switchTo:(MGGitBranch *)branch {
    if (self.isBusy || _repo.look.unfinished || branch.isCurrent) return;
    [_popover close];
    [self begin];
    [MGGitWork switchTo:branch of:_repo in:self.window then:^(BOOL done, BOOL aside) { [self arrived:done aside:aside]; }];
}
- (void)newBranchAt:(NSString *)commit called:(NSString *)place {
    [_popover close];
    [MGGitWork newBranchAt:commit called:place of:_repo in:self.window then:^(BOOL done) { [self arrived:done aside:NO]; }];
}
- (void)showHistoryOf:(MGGitBranch *)branch {
    [_history showBranch:branch];
    self.page = MGGitPageHistory;
}
/// The identifier may be short, and may mean nothing here.
- (void)openCommit:(NSString *)commit {
    MGGit *git = _repo.git;
    __block NSString *found;
    [_repo run:^{ found = [git commitOf:commit error:nil]; } then:^{
        if (!found) { [self say:[NSString stringWithFormat:L(@"There is no %@ in this repository."), commit]]; return; }
        self.page = MGGitPageHistory;
        [self->_history go:found];
    }];
}
- (void)compareWithMain:(MGGitBranch *)branch {
    [_popover close];
    MGGit *git = _repo.git;
    NSArray<MGGitBranch *> *all = _references;
    __block MGGitBranch *main;
    [_repo run:^{ main = [git mainOf:all]; } then:^{
        if (main) { [MGGitCompare open:self->_repo branch:branch against:main in:self.window]; return; }
        MGPrompt(self.window, L(@"Which branch is the main one?"), L(@"This repository does not say so. Write its name."), @"", L(@"Compare"), NO, ^(NSString *text) {
            for (MGGitBranch *b in all) if ([b.shown isEqualToString:text]) { [MGGitCompare open:self->_repo branch:branch against:b in:self.window]; return; }
            MGAlert(self.window, [NSString stringWithFormat:L(@"There is no version “%@”."), text], nil);
        });
    }];
}

- (void)server:(MGGitAsk)what then:(MGBlock)then {
    [self speak:^MGJob *(void (^said)(NSString *)) { return [MGGitWork server:what of:self->_repo in:self.window then:said]; } then:^(NSString *result) {
        if (what == MGGitGet && result && !self->_standing && ![result isEqualToString:L(@"There is nothing new on the server.")]) [self sayDone:result];
        if (result && then) then();
    }];
}
- (void)speak:(MGJob *(^)(void (^)(NSString *)))start then:(void (^)(NSString *))then {
    if (self.isBusy) return;
    [_popover close];
    MGJob *job = start(^(NSString *result) {
        self->_job = nil;
        [self follow];
        [self showHeader];
        [self say:result];
        if (then) then(result);
    });
    if (!job || job.finished) return;
    _job = job;
    [self showHeader];
    [self say:nil];
    [self follow];
}
- (void)follow {
    _bar.hidden = _stop.hidden = !_job;
    if (!_job) return;
    _bar.fraction = _job.fraction > 0 ? _job.fraction : -1;
    _foot.stringValue = _job.current ?: _job.title;
    __weak MGGitWindow *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [me followOn]; });
}
- (void)followOn { if (_job) [self follow]; }
- (void)stop { [_job cancel]; }
@end
