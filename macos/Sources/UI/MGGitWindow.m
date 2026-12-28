#import "MGGitWindow.h"
#import "MGEditor.h"
#import "MGGitPill.h"
#import "MGGitViews.h"
#import "MGGitWork.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

enum { HeaderHeight = 52, Side = 12, LeastWidth = 900, LeastHeight = 560 };

/// The keys of the window. Those of the main menu belong to the main window.
@interface MGGitPane : NSWindow
@property (copy) BOOL (^pressed)(NSString *key, NSEventModifierFlags flags);
@end
@implementation MGGitPane
- (BOOL)performKeyEquivalent:(NSEvent *)event {
    NSEventModifierFlags flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl);
    if (!self.attachedSheet && self.pressed(event.charactersIgnoringModifiers.lowercaseString, flags)) return YES;
    return [super performKeyEquivalent:event];
}
@end

/// Name and branch on the left, the pages in the middle, the server on the right. When the words are too long for the
/// window, the buttons of the server keep only their pictures.
@interface MGGitHeader : NSView
@property NSImageView *sign;
@property NSTextField *name;
@property MGGitPill *pill;
@property NSSegmentedControl *pages;
@property NSArray<MGButton *> *server;
@property BOOL waiting;   // something is to be sent
@end
@implementation MGGitHeader
- (void)layout {
    [super layout];
    enum { Gap = 8, LeastName = 60, LeastPill = 70 };
    BOOL full = self.window.styleMask & NSWindowStyleMaskFullScreen;
    CGFloat width = self.bounds.size.width, middle = self.bounds.size.height / 2, left = full ? 16 : 90, right = width - Side;
    NSSize pages = self.pages.fittingSize;
    CGFloat all = 0;
    for (MGButton *b in self.server) { b.imagePosition = NSImageLeading; b.title = b.accessibilityLabel; all += b.fittingSize.width + Gap; }
    if (left + 32 + LeastName + LeastPill + pages.width + all + 5 * Gap > width) for (MGButton *b in self.server) { b.title = @""; b.imagePosition = NSImageOnly; }
    ((MGGitButton *)self.server.lastObject).stressed = self.waiting;
    for (MGButton *b in self.server.reverseObjectEnumerator) {
        NSSize size = b.fittingSize;
        size.width = MAX(size.width, 34);
        b.frame = NSMakeRect(right - size.width, floor(middle - size.height / 2), size.width, size.height);
        right -= size.width + Gap;
    }
    // In the middle, unless that is taken.
    CGFloat x = MIN(floor((width - pages.width) / 2), right - Gap - pages.width);
    self.pages.frame = NSMakeRect(x, floor(middle - pages.height / 2), pages.width, pages.height);
    self.sign.frame = NSMakeRect(left, floor(middle - 11), 22, 22);
    left += 28;
    CGFloat room = x - 2 * Gap - left, name = MIN(self.name.intrinsicContentSize.width + 6, MAX(LeastName, room - LeastPill - Gap));
    self.name.frame = NSMakeRect(left, floor(middle - self.name.intrinsicContentSize.height / 2), name, self.name.intrinsicContentSize.height);
    left += name + Gap;
    CGFloat pill = [self.pill fit:MAX(0, x - 2 * Gap - left)];
    self.pill.frame = NSMakeRect(left, floor(middle - 12), pill, 24);
}
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end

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

@interface MGGitWindow () <NSWindowDelegate, NSTextViewDelegate>
@end

@implementation MGGitWindow {
    MGGitHeader *_header;
    NSView *_body;
    NSTextField *_foot, *_legend;
    MGProgressBar *_bar;
    MGButton *_stop;
    MGJob *_job;                      // what is spoken with the server now
    BOOL _told;                       // why Git may not work here
    BOOL _working;                    // something is being changed
    NSUInteger _turn;                 // of messages in the foot
    // Changes
    MGGitList *_list;
    NSArray<MGGitChange *> *_files;   // nil until they are known
    NSArray<NSNumber *> *_doubts;
    NSString *_author, *_wanted;      // `_wanted`: the file to be chosen
    MGButton *_all, *_commitAndSend;
    MGGitButton *_commit;
    NSTextField *_chosen, *_as;
    MGGitMessage *_message;
    // The file on the right, in the changes and in the history
    NSTextField *_title, *_numbers, *_note;
    MGButton *_edit, *_restore;
    MGGitDiffView *_diff;
    NSUInteger _asked;                // older answers are dropped
    // History
    NSString *_about;                 // only commits that touched it; "" for all
    BOOL _aboutFile, _more, _reading;
    NSMutableArray<MGGitCommit *> *_commits;
    NSArray<MGGitChange *> *_touched;
    MGGitList *_past, *_pastFiles;
    NSTextField *_subject, *_who, *_aboutName;
    MGButton *_everything, *_copyCommit;
    // Branches
    NSArray<MGGitBranch *> *_branches;
    MGGitList *_branchList;
    MGGitButton *_switch;
}

static NSMutableArray<MGGitWindow *> *windows;
static void (^record)(MGAction *);
+ (void (^)(MGAction *))record { return record; }
+ (void)setRecord:(void (^)(MGAction *))block { record = [block copy]; }

+ (instancetype)windowOf:(MGGitRepo *)repo {
    for (MGGitWindow *w in windows) if ([w.repo.place isEqual:repo.place]) return w;
    return nil;
}

+ (instancetype)open:(MGGitRepo *)repo page:(MGGitSheet)page path:(NSString *)path {
    if (!repo) return nil;
    if (!windows) windows = [NSMutableArray array];
    MGGitWindow *w = [self windowOf:repo];
    BOOL fresh = !w;
    if (fresh) { w = [[self alloc] initWithRepo:repo]; [windows addObject:w]; }
    if (page == MGGitPageChanges) w->_wanted = path;
    if (page == MGGitPageHistory) {
        NSString *whole = path.length ? [repo.place.root stringByAppendingPathComponent:path] : nil;
        BOOL folder = NO;
        w->_about = path ?: @"";
        // A file that is gone still has a history.
        w->_aboutFile = whole && !([NSFileManager.defaultManager fileExistsAtPath:whole isDirectory:&folder] && folder);
        w->_commits = nil;
    }
    w->_page = page;
    [w showPage];
    [w.window makeKeyAndOrderFront:nil];
    if (fresh) [w remember];
    return w;
}

+ (void)refresh {
    for (MGGitWindow *w in windows) {
        [w keepDraft];
        w.window.appearance = nil;
        [w build];
        [w showPage];
    }
}

/// Git remembers what it has looked at, so that from now on it answers faster. That writes into the repository, and without
/// trust it is left out.
- (void)remember {
    MGGit *git = _repo.git;
    if (git) [_repo run:^{ [git refresh:nil]; } then:^{}];
}

- (instancetype)initWithRepo:(MGGitRepo *)repo {
    MGGitPane *pane = [[MGGitPane alloc] initWithContentRect:NSMakeRect(0, 0, 1050, 645)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:pane])) return nil;
    _repo = repo;
    _about = @"";
    pane.delegate = self;
    pane.titlebarAppearsTransparent = YES;
    pane.titleVisibility = NSWindowTitleHidden;
    pane.toolbar = [[NSToolbar alloc] initWithIdentifier:@"git"];   // empty: it only makes room for the header
    pane.toolbar.allowsUserCustomization = NO;
    pane.toolbarStyle = NSWindowToolbarStyleUnified;
    pane.tabbingMode = NSWindowTabbingModeDisallowed;
    pane.title = [NSString stringWithFormat:@"%@ — Git", repo.place.root.lastPathComponent];
    pane.contentMinSize = NSMakeSize(LeastWidth, LeastHeight);
    __weak MGGitWindow *me = self;
    pane.pressed = ^BOOL(NSString *key, NSEventModifierFlags flags) { return [me pressed:key flags:flags]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(changed:) name:MGGitChanged object:repo];
    [self build];
    [pane setContentSize:NSMakeSize(1050, 645)];
    [pane center];
    if (![pane setFrameUsingName:@"git"]) [pane center];
    pane.frameAutosaveName = windows.count ? @"" : @"git";
    for (MGGitWindow *w in windows) if (NSEqualPoints(w.window.frame.origin, pane.frame.origin)) [pane setFrameOrigin:NSMakePoint(pane.frame.origin.x + 24, pane.frame.origin.y - 24)];
    return self;
}

- (void)windowWillClose:(NSNotification *)n {
    [self keepDraft];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    dispatch_async(dispatch_get_main_queue(), ^{ [windows removeObject:self]; });
}
- (void)windowDidBecomeKey:(NSNotification *)n { [_repo refresh]; }
- (void)windowDidEnterFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)windowDidExitFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)keepDraft { if (_message) _repo.draft = _message.string; }

- (BOOL)pressed:(NSString *)key flags:(NSEventModifierFlags)flags {
    unichar c = key.length ? [key characterAtIndex:0] : 0;
    if (!flags && c == NSF4FunctionKey) { [self edit]; return YES; }
    if (flags != NSEventModifierFlagCommand) return NO;
    if (c == '\r' || c == NSEnterCharacter) { if (_page == MGGitPageChanges) [self commitAndSend:NO]; return YES; }
    if (c == 'w') { [self.window performClose:nil]; return YES; }
    if (c == '1' || c == 'g') { self.page = MGGitPageChanges; return YES; }
    if (c == '2' || c == 'j') { self.page = MGGitPageHistory; return YES; }
    if (c == '3') { self.page = MGGitPageBranches; return YES; }
    if (c == 'r') { [_repo refresh]; return YES; }
    return NO;
}

#pragma mark Building

static MGGitButton *Button(NSString *title, NSString *symbol, MGBlock run) {
    MGGitButton *b = [MGGitButton title:title run:run];
    if (symbol) { b.image = MGSymbol(symbol, nil); b.imagePosition = title.length ? NSImageLeading : NSImageOnly; }
    [b setContentCompressionResistancePriority:800 forOrientation:NSLayoutConstraintOrientationHorizontal];
    return b;
}

static void Pin(NSView *view, NSView *in, NSEdgeInsets edges) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [in addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.topAnchor constraintEqualToAnchor:in.topAnchor constant:edges.top], [view.bottomAnchor constraintEqualToAnchor:in.bottomAnchor constant:-edges.bottom],
        [view.leadingAnchor constraintEqualToAnchor:in.leadingAnchor constant:edges.left], [view.trailingAnchor constraintEqualToAnchor:in.trailingAnchor constant:-edges.right]]];
}

static NSBox *Rule(void) { NSBox *line = [NSBox new]; line.boxType = NSBoxCustom; line.borderWidth = 0; line.fillColor = MGTheme.current.border; [line.heightAnchor constraintEqualToConstant:1].active = YES; return line; }

/// One below the other over the whole width, each with its own distance to the sides.
static NSView *Below(NSArray<NSView *> *views, NSArray<NSNumber *> *sides, CGFloat top, CGFloat gap, CGFloat bottom) {
    NSView *all = [NSView new];
    NSView *last = nil;
    for (NSUInteger i = 0; i < views.count; i++) {
        NSView *v = views[i];
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [all addSubview:v];
        CGFloat side = sides[i].doubleValue;
        [NSLayoutConstraint activateConstraints:@[[v.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:side], [v.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-side],
            last ? [v.topAnchor constraintEqualToAnchor:last.bottomAnchor constant:gap] : [v.topAnchor constraintEqualToAnchor:all.topAnchor constant:top]]];
        last = v;
    }
    [last.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-bottom].active = YES;
    return all;
}

- (void)build {
    MGTheme *theme = MGTheme.current;
    __weak MGGitWindow *me = self;
    self.window.backgroundColor = theme.chrome;

    _header = [MGGitHeader new];
    _header.sign = [NSImageView imageViewWithImage:[MGSymbol(@"arrow.triangle.branch", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightBold]]];
    _header.sign.contentTintColor = MGVivid(MGGitColor(), theme.dark);
    _header.name = MGLabel(_repo.place.root.lastPathComponent, theme.text);
    _header.name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _header.name.toolTip = _repo.place.root;
    _header.pill = [MGGitPill title:@"" run:^{ me.page = MGGitPageBranches; }];
    _header.pill.bordered = NO;
    _header.pages = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Changes|git"), L(@"History|git"), L(@"Branches|git")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(pageChosen:)];
    _header.pages.accessibilityLabel = L(@"Pages");
    NSMutableArray *server = [NSMutableArray array];
    for (MGGitAsk what = MGGitAskServer; what <= MGGitSend; what++) [server addObject:Button(@"", [MGGitWork symbolOf:what], ^{ [me server:what then:nil]; })];
    _header.server = server;
    for (NSView *v in [@[_header.sign, _header.name, _header.pill, _header.pages] arrayByAddingObjectsFromArray:server]) [_header addSubview:v];

    _foot = MGLabel(@"", theme.dim);
    _legend = MGLabel(@"", theme.dim);
    for (NSTextField *f in @[_foot, _legend]) f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [_legend setContentCompressionResistancePriority:500 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _bar = [MGProgressBar new];
    [_bar.widthAnchor constraintEqualToConstant:150].active = YES;
    _stop = [MGButton symbol:@"xmark.circle.fill" tip:L(@"Cancel") run:^{ [me stop]; }];
    NSStackView *foot = MGRow(@[_bar, _stop, _foot, MGSpacer(), _legend]);
    foot.detachesHiddenViews = YES;
    [foot.heightAnchor constraintEqualToConstant:18].active = YES;
    _bar.hidden = _stop.hidden = YES;

    _body = [NSView new];
    NSView *all = [NSView new];
    for (NSView *v in @[_header, _body, foot]) { v.translatesAutoresizingMaskIntoConstraints = NO; [all addSubview:v]; }
    [NSLayoutConstraint activateConstraints:@[
        [_header.topAnchor constraintEqualToAnchor:all.topAnchor], [_header.leadingAnchor constraintEqualToAnchor:all.leadingAnchor], [_header.trailingAnchor constraintEqualToAnchor:all.trailingAnchor],
        [_header.heightAnchor constraintEqualToConstant:HeaderHeight],
        [_body.topAnchor constraintEqualToAnchor:_header.bottomAnchor], [_body.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side], [_body.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side],
        [foot.topAnchor constraintEqualToAnchor:_body.bottomAnchor constant:7], [foot.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side + 6], [foot.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side - 6],
        [foot.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-8]]];
    self.window.contentView = all;
    [self buildFile];
    [self showHeader];
}

/// Two parts next to each other. The left one takes about a third.
- (NSView *)left:(NSView *)left right:(NSView *)right {
    enum { Least = 300, Most = 420 };
    NSView *all = [NSView new];
    MGGitBox *a = [MGGitBox with:left], *b = [MGGitBox with:right];
    for (NSView *v in @[a, b]) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [all addSubview:v];
        [v.topAnchor constraintEqualToAnchor:all.topAnchor].active = [v.bottomAnchor constraintEqualToAnchor:all.bottomAnchor].active = YES;
    }
    NSLayoutConstraint *share = [a.widthAnchor constraintEqualToAnchor:all.widthAnchor multiplier:0.3];
    share.priority = 490;   // weaker than the size of the window, which it would hold wide otherwise
    [NSLayoutConstraint activateConstraints:@[share, [a.widthAnchor constraintGreaterThanOrEqualToConstant:Least], [a.widthAnchor constraintLessThanOrEqualToConstant:Most],
        [a.leadingAnchor constraintEqualToAnchor:all.leadingAnchor], [b.leadingAnchor constraintEqualToAnchor:a.trailingAnchor constant:8], [b.trailingAnchor constraintEqualToAnchor:all.trailingAnchor]]];
    return all;
}

/// The part with the changes of one file.
- (void)buildFile {
    MGTheme *theme = MGTheme.current;
    __weak MGGitWindow *me = self;
    _title = MGLabel(@"", theme.text);
    _title.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    _numbers = MGLabel(@"", nil);
    [_numbers setContentCompressionResistancePriority:600 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _edit = Button([NSString stringWithFormat:@"%@  F4", L(@"Edit")], nil, ^{ [me edit]; });
    _restore = Button(L(@"Restore Last Version…"), nil, ^{ [me restore]; });
    _note = MGNote(@"");
    _note.textColor = [theme ink:theme.warn];
    _diff = [MGGitDiffView new];
}
- (NSView *)fileHead {
    NSStackView *head = MGRow(@[_title, _numbers, MGSpacer(), _edit, _restore]);
    [head.heightAnchor constraintGreaterThanOrEqualToConstant:30].active = YES;
    NSStackView *both = MGColumn(@[head, _note]);
    both.detachesHiddenViews = YES;
    both.spacing = 4;
    [_note.widthAnchor constraintEqualToAnchor:both.widthAnchor].active = YES;
    return both;
}

- (NSView *)changesPage {
    MGTheme *theme = MGTheme.current;
    __weak MGGitWindow *me = self;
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

    NSScrollView *field = [NSScrollView new];
    _message = [[MGGitMessage alloc] initWithFrame:NSMakeRect(0, 0, 200, 60)];
    _message.hint = L(@"What did you change, and why?");
    _message.accessibilityLabel = L(@"Message of the commit");
    _message.string = _repo.draft ?: @"";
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
    [frame.heightAnchor constraintEqualToConstant:76].active = YES;

    _as = MGNote(@"");
    _as.textColor = theme.dim;
    _commit = Button(@"", nil, ^{ [me commitAndSend:NO]; });
    _commit.toolTip = L(@"Records the chosen files on this Mac (⌘Return)");
    _commitAndSend = Button(L(@"Commit and Send"), nil, ^{ [me commitAndSend:YES]; });
    NSStackView *buttons = [NSStackView stackViewWithViews:@[_commit, _commitAndSend]];
    _commit.title = [NSString stringWithFormat:L(@"Commit (%lu)"), 888ul];   // room for the longest
    if (buttons.fittingSize.width > 276) { buttons.orientation = NSUserInterfaceLayoutOrientationVertical; buttons.spacing = 4; for (NSView *v in buttons.views) [v.widthAnchor constraintEqualToAnchor:buttons.widthAnchor].active = YES; }
    else buttons.distribution = NSStackViewDistributionFillEqually;
    NSView *left = Below(@[top, _list, Rule(), frame, _as, buttons], @[@14, @0, @12, @10, @13, @10], 9, 7, 11);
    NSView *right = Below(@[[self fileHead], Rule(), _diff], @[@14, @0, @0], 8, 7, 0);
    return [self left:left right:right];
}

- (NSView *)historyPage {
    MGTheme *theme = MGTheme.current;
    __weak MGGitWindow *me = self;
    _aboutName = MGLabel(@"", theme.dim);
    _everything = [MGButton symbol:@"xmark.circle.fill" tip:L(@"Show the history of the whole repository") run:^{ [me showEverything]; }];
    NSStackView *top = MGRow(@[_aboutName, MGSpacer(), _everything]);
    [top.heightAnchor constraintEqualToConstant:18].active = YES;
    _past = [MGGitList new];
    _past.rowHeight = MGTheme.rowHeight * 1.7;
    _past.table.accessibilityLabel = L(@"Commits");
    _past.draw = ^(NSUInteger row, MGGitRow how) { [me drawCommit:row how:how]; };
    _past.spoken = ^NSString *(NSUInteger row) { return [me spokenCommit:row]; };
    _past.chosen = ^{ [me showCommit]; };
    _past.reachedEnd = ^{ [me readMore]; };

    _subject = MGNote(@"");
    _subject.font = [NSFont systemFontOfSize:NSFont.systemFontSize + 1 weight:NSFontWeightSemibold];
    _subject.textColor = theme.text;
    _subject.selectable = YES;
    _subject.maximumNumberOfLines = 6;
    _subject.lineBreakMode = NSLineBreakByWordWrapping;
    _subject.cell.truncatesLastVisibleLine = YES;
    _who = MGLabel(@"", theme.dim);
    _who.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _copyCommit = [MGButton symbol:@"doc.on.doc" tip:L(@"Copy the number of the commit") run:^{ [me copyCommit]; }];
    NSStackView *who = MGRow(@[_who, _copyCommit, MGSpacer()]);
    _pastFiles = [MGGitList new];
    _pastFiles.table.accessibilityLabel = L(@"Files of the commit");
    _pastFiles.draw = ^(NSUInteger row, MGGitRow how) { MGGitWindow *w = me; if (w && row < w->_touched.count) [w draw:w->_touched[row] in:how]; };
    _pastFiles.spoken = ^NSString *(NSUInteger row) { MGGitWindow *w = me; return w && row < w->_touched.count ? Spoken(w->_touched[row]) : nil; };
    _pastFiles.chosen = ^{ [me showPastFile]; };
    NSView *right = Below(@[_subject, who, Rule(), _pastFiles, Rule(), [self fileHead], _diff], @[@14, @14, @0, @0, @0, @14, @0], 10, 5, 0);
    [_pastFiles.heightAnchor constraintEqualToAnchor:right.heightAnchor multiplier:0.2].active = YES;
    return [self left:Below(@[top, _past], @[@14, @0], 9, 7, 0) right:right];
}

- (NSView *)branchesPage {
    __weak MGGitWindow *me = self;
    _branchList = [MGGitList new];
    _branchList.table.accessibilityLabel = L(@"Branches|git");
    _branchList.draw = ^(NSUInteger row, MGGitRow how) { [me drawBranch:row how:how]; };
    _branchList.spoken = ^NSString *(NSUInteger row) { return [me spokenBranch:row]; };
    _branchList.chosen = ^{ [me showButtons]; };
    _branchList.opened = ^{ [me switchBranch]; };
    _switch = Button(L(@"Switch to This Branch"), nil, ^{ [me switchBranch]; });
    MGButton *create = Button(L(@"New Branch…"), @"plus", ^{ [me newBranch]; });
    NSTextField *about = MGLabel(L(@"A branch is a line of work of its own. Switching changes the files in the folder."), MGTheme.current.dim);
    NSStackView *top = MGRow(@[about, MGSpacer(), create, _switch]);
    return [MGGitBox with:Below(@[top, Rule(), _branchList], @[@14, @0, @0], 9, 8, 0)];
}

#pragma mark Pages

- (void)setPage:(MGGitSheet)page { if (_page == page) return; [self keepDraft]; _page = page; [self showPage]; }
- (void)pageChosen:(id)sender { self.page = _header.pages.selectedSegment; }

- (void)showPage {
    _header.pages.selectedSegment = _page;
    _body.subviews = @[];
    [self buildFile];
    NSView *page = _page == MGGitPageChanges ? [self changesPage] : _page == MGGitPageHistory ? [self historyPage] : [self branchesPage];
    Pin(page, _body, NSEdgeInsetsZero);
    _edit.hidden = _restore.hidden = _page != MGGitPageChanges;
    [self showHeader];
    [self say:nil];
    if (_page == MGGitPageChanges) { [self showFiles]; [self readFiles]; }
    else if (_page == MGGitPageHistory) [self readHistory];
    else [self readBranches];
    [self.window makeFirstResponder:(_page == MGGitPageChanges ? _list : _page == MGGitPageHistory ? _past : _branchList).table];
}

- (void)showHeader {
    [_header.pill show:_repo];
    NSUInteger changes = _repo.status.changes.count;
    [_header.pages setLabel:changes ? [NSString stringWithFormat:@"%@ %@", L(@"Changes|git"), MGFormatCount(changes)] : L(@"Changes|git") forSegment:0];
    for (MGGitAsk what = MGGitAskServer; what <= MGGitSend; what++) {
        MGButton *b = _header.server[what];
        b.title = b.accessibilityLabel = [MGGitWork titleOf:what for:_repo];
        b.toolTip = [MGGitWork tipOf:what for:_repo];
        b.enabled = !_job && !_working && [MGGitWork can:what of:_repo];
    }
    _header.waiting = _repo.status.ahead > 0;
    _header.needsLayout = YES;
    [self showButtons];
}

/// The repository is not the same any more.
- (void)changed:(NSNotification *)n {
    if (!_repo.look) { [self close]; return; }
    if (!_repo.problem) _told = NO;
    else if (!_told && !_repo.status && !self.window.attachedSheet) { _told = YES; [MGGitWork explain:_repo.problem of:_repo in:self.window again:nil]; }
    [self showHeader];
    if (_page == MGGitPageChanges) [self readFiles];
    else if (_page == MGGitPageBranches) [self readBranches];
    else if (_commits.count && _repo.status.commit && ![_repo.status.commit isEqualToString:_commits[0].identifier] && !_about.length) [self readHistory];
}

- (void)say:(NSString *)text {
    NSUInteger turn = ++_turn;
    NSArray *usual = @[L(@"Here you see what has changed since the last commit."), L(@"All commits, the latest ones first."), L(@"The latest branches come first.")];
    _foot.stringValue = text ?: usual[_page];
    _foot.textColor = text ? MGTheme.current.text : MGTheme.current.dim;
    NSMutableArray *legend = [NSMutableArray array];
    if (_page != MGGitPageBranches) for (NSNumber *sign in @[@(MGSignChanged), @(MGSignNew), @(MGSignDeleted), @(MGSignRenamed), @(MGSignConflict)])
        [legend addObject:[NSString stringWithFormat:@"%@ %@", MGSignLetter(sign.intValue), [MGGitPill wordFor:sign.intValue]]];
    _legend.stringValue = [legend componentsJoinedByString:@"    "];
    if (!text) return;
    NSAccessibilityPostNotificationWithUserInfo(self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
    __weak MGGitWindow *me = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ MGGitWindow *w = me; if (w && w->_turn == turn) [w say:nil]; });
}

/// Something that Git cannot be asked about, in place of a list.
- (NSString *)trouble {
    if (MGGitRepo.isMissing) return L(@"Git is not installed on this Mac.");
    NSError *e = _repo.problem;
    if (!e || ![e.domain isEqualToString:MGGitDomain]) return nil;
    return e.code == MGGitNotTrusted ? L(@"Git waits until you trust this repository.") : e.code == MGGitNotOwner ? L(@"This folder belongs to another user.") : L(@"Git could not do this.");
}

#pragma mark Rows

static NSString *Spoken(MGGitChange *c) { return [NSString stringWithFormat:@"%@, %@", c.path, [MGGitPill wordFor:c.sign]]; }

/// The sign, the name and then the folder in small letters.
- (void)draw:(MGGitChange *)c in:(MGGitRow)how {
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame;
    MGGitText(MGSignLetter(c.sign), NSMakeRect(r.origin.x, r.origin.y, 16, r.size.height), MGTheme.signs, how.letters ?: [MGGitPill colorFor:c.sign]);
    r.origin.x += 19;
    r.size.width -= 19;
    NSString *folder = c.path.stringByDeletingLastPathComponent, *before = c.from ? [c.from.stringByDeletingLastPathComponent isEqualToString:folder] ? c.from.lastPathComponent : c.from : nil;
    CGFloat used = MGGitText([c.path.lastPathComponent stringByAppendingString:c.isFolder ? @"/" : @""], r, MGTheme.font, how.letters ?: theme.text) + 9;
    r.origin.x += used;
    r.size.width -= used;
    if (before) folder = [NSString stringWithFormat:@"← %@%@", before, folder.length ? [@"  " stringByAppendingString:folder] : @""];
    if (r.size.width > 30) MGGitText(folder, r, MGTheme.digits, how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim);
}

- (void)drawFile:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _files.count) return;
    enum { Box = 14 };
    NSRect r = how.frame;
    MGGitTick(NSMakeRect(r.origin.x + 3, floor(NSMidY(r) - Box / 2), Box, Box), [self isTicked:row], how.letters);
    BOOL doubt = _doubts[row].integerValue || _files[row].isPartlyPrepared;
    how.frame = NSMakeRect(r.origin.x + 27, r.origin.y, r.size.width - 27 - (doubt ? 20 : 0), r.size.height);
    [self draw:_files[row] in:how];
    if (!doubt) return;
    NSImage *sign = [MGSymbol(@"exclamationmark.triangle", nil) imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:11 weight:NSFontWeightSemibold]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[how.letters ?: MGTheme.current.warn]]]];
    [sign drawInRect:NSMakeRect(NSMaxX(r) - sign.size.width, floor(NSMidY(r) - sign.size.height / 2), sign.size.width, sign.size.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
- (NSString *)spokenFile:(NSUInteger)row {
    if (row >= _files.count) return nil;
    NSString *note = [self noteOf:row];
    return [NSString stringWithFormat:@"%@, %@%@", Spoken(_files[row]), [self isTicked:row] ? L(@"chosen|file") : L(@"not chosen|file"), note ? [@", " stringByAppendingString:note] : @""];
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

static NSString *When(time_t time) {
    static NSRelativeDateTimeFormatter *words;
    static NSString *language;
    if (time < NSDate.date.timeIntervalSince1970 - 30 * 86400) return MGFormatDate(time);
    if (!words || ![language isEqualToString:MGLanguage.current]) { words = [NSRelativeDateTimeFormatter new]; words.locale = [NSLocale localeWithLocaleIdentifier:language = MGLanguage.current]; }
    return [words localizedStringForDate:[NSDate dateWithTimeIntervalSince1970:time] relativeToDate:NSDate.date];
}

- (void)drawCommit:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _commits.count) return;
    MGTheme *theme = MGTheme.current;
    MGGitCommit *c = _commits[row];
    NSRect r = how.frame, above = r, below = r;
    above.size.height = below.size.height = floor(r.size.height * 0.46);
    above.origin.y += r.size.height * 0.06;
    below.origin.y = NSMaxY(above) - 1;
    MGGitText(c.subject, above, MGTheme.font, how.letters ?: theme.text);
    MGGitText([NSString stringWithFormat:@"%@  ·  %@", c.author, When(c.time)], below, MGTheme.digits, how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim);
}
- (NSString *)spokenCommit:(NSUInteger)row { return row < _commits.count ? [NSString stringWithFormat:@"%@, %@, %@", _commits[row].subject, _commits[row].author, When(_commits[row].time)] : nil; }

- (void)drawBranch:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _branches.count) return;
    MGTheme *theme = MGTheme.current;
    MGGitBranch *b = _branches[row];
    NSRect r = how.frame;
    if (b.isCurrent) MGGitText(@"✓", NSMakeRect(r.origin.x + 2, r.origin.y, 16, r.size.height), MGTheme.signs, how.letters ?: [theme ink:theme.good]);
    r.origin.x += 22;
    r.size.width -= 22;
    NSColor *dim = how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim;
    NSFont *font = b.isCurrent ? [NSFont systemFontOfSize:MGTheme.font.pointSize weight:NSFontWeightSemibold] : MGTheme.font;
    NSString *when = When(b.time);
    CGFloat time = MIN(200, ceil([when sizeWithAttributes:@{ NSFontAttributeName: MGTheme.digits }].width) + 2);
    MGGitText(when, NSMakeRect(NSMaxX(r) - time, r.origin.y, time, r.size.height), MGTheme.digits, dim);
    r.size.width -= time + 16;
    CGFloat used = MGGitText(b.name, r, font, how.letters ?: theme.text) + 14;
    r.origin.x += used;
    r.size.width -= used;
    if (r.size.width > 40) MGGitText([self placeOf:b], r, MGTheme.digits, dim);
}
- (NSString *)placeOf:(MGGitBranch *)b {
    return b.remote ? [NSString stringWithFormat:L(@"only on the server (%@)"), b.remote] : b.isGone ? L(@"not on the server any more") : b.upstream ?: L(@"only on this Mac");
}
- (NSString *)spokenBranch:(NSUInteger)row {
    if (row >= _branches.count) return nil;
    MGGitBranch *b = _branches[row];
    return [NSString stringWithFormat:@"%@%@, %@, %@", b.name, b.isCurrent ? [@", " stringByAppendingString:L(@"the present branch")] : @"", [self placeOf:b], When(b.time)];
}

#pragma mark Changes

/// New folders are opened up, so that nobody commits something unseen.
- (void)readFiles {
    MGGitStatus *status = _repo.status;
    MGGit *git = _repo.git;
    if (!status) { _files = nil; [self showFiles]; return; }
    __block NSArray *files, *doubts;
    __block NSString *author;
    [_repo run:^{
        NSMutableArray *all = [NSMutableArray array];
        files = ([git withNewFiles:status error:nil] ?: status).changes;
        for (MGGitChange *c in files) [all addObject:@([git doubt:c])];
        doubts = all;
        author = git.author;
    } then:^{
        if (self->_repo.status != status) return;   // there is something newer
        MGGitChange *here = self->_list.selected >= 0 && self->_list.selected < (NSInteger)self->_files.count ? self->_files[self->_list.selected] : nil;
        if (!self->_wanted) self->_wanted = here.path;
        self->_files = files;
        self->_doubts = doubts;
        self->_author = author;
        [self showFiles];
    }];
}

- (void)showFiles {
    if (_page != MGGitPageChanges) return;
    _list.count = _files.count;
    if (_files) {
        NSUInteger row = _wanted ? [_files indexOfObjectPassingTest:^BOOL(MGGitChange *c, NSUInteger i, BOOL *stop) { return [c.path isEqualToString:self->_wanted]; }] : NSNotFound;
        if (row == NSNotFound) row = MIN((NSUInteger)MAX(0, _list.selected), MAX(_files.count, 1u) - 1);
        if (_list.table.selectedRowIndexes.count < 2) _list.selected = _files.count ? row : -1;
        _wanted = nil;
    }
    NSString *trouble = self.trouble;
    [_list say:trouble ?: _files ? L(@"Nothing has changed since the last commit.") : L(@"Git is looking for changes…") symbol:trouble ? @"exclamationmark.triangle" : _files ? @"checkmark.circle" : @"hourglass"];
    if (trouble && !_repo.status && _repo.problem.code == MGGitNotTrusted) _list.count = 0;
    [self showTicks];
    [self showFile];
}

- (BOOL)isTicked:(NSUInteger)row {
    NSNumber *own = _repo.choices[_files[row].path];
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
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (i < self->_files.count) self->_repo.choices[self->_files[i].path] = @(!all); }];
    [self showTicks];
}
- (void)tickAll {
    // What was left out for a reason stays out; it wants a click of its own.
    NSUInteger sure = 0, ticked = self.tickedFiles.count;
    for (NSNumber *d in _doubts) sure += !d.integerValue;
    BOOL on = ticked < sure;
    for (NSUInteger i = 0; i < _files.count; i++) _repo.choices[_files[i].path] = @(on && (!_doubts[i].integerValue || [self isTicked:i]));
    [self showTicks];
}

- (void)showTicks {
    NSUInteger ticked = self.tickedFiles.count, all = _files.count;
    _all.state = !ticked ? NSControlStateValueOff : ticked == all ? NSControlStateValueOn : NSControlStateValueMixed;
    _all.enabled = all > 0;
    _chosen.stringValue = all ? [NSString stringWithFormat:L(@"Chosen: %lu of %lu"), (unsigned long)ticked, (unsigned long)all] : @"";
    [_list.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; }];
    NSString *stays = _repo.hasServer ? L(@"It stays on this Mac until you send it.") : L(@"The repository is only on this Mac.");
    _as.stringValue = _author ? [NSString stringWithFormat:@"%@\n%@", [NSString stringWithFormat:L(@"As %@"), _author], stays] : stays;
    [self showButtons];
}

- (void)textDidChange:(NSNotification *)n { [self showButtons]; }

- (void)showButtons {
    if (_page == MGGitPageBranches) {
        NSInteger row = _branchList.selected;
        _switch.enabled = !_working && !_job && row >= 0 && row < (NSInteger)_branches.count && !_branches[row].isCurrent && !_repo.look.unfinished;
        _switch.stressed = YES;
        return;
    }
    if (_page != MGGitPageChanges) return;
    NSUInteger ticked = self.tickedFiles.count;
    BOOL said = [_message.string stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0;
    BOOL can = ticked && said && !_working && !_repo.look.unfinished;
    _commit.title = [NSString stringWithFormat:L(@"Commit (%lu)"), (unsigned long)ticked];
    _commit.enabled = can;
    _commitAndSend.enabled = can && !_job && _repo.hasServer;
    _commit.stressed = YES;
    if (_repo.look.unfinished) _as.stringValue = L(@"A merge or something like it was begun here and is not finished. Finish it in Terminal first.");
    else if (ticked && !said && !_working) _commit.toolTip = L(@"Write first what you have changed.");
    else _commit.toolTip = L(@"Records the chosen files on this Mac (⌘Return)");
}

- (void)commitAndSend:(BOOL)send {
    if (!_commit.enabled) return;
    NSArray *files = self.tickedFiles;
    NSString *message = _message.string;
    [MGGitWork authorOf:_repo in:self.window then:^{
        self->_working = YES;
        [self showHeader];
        [self say:L(@"Committing…")];
        [MGGitWork with:self->_repo in:self.window do:^BOOL(MGGit *git, NSError **error) { return [git commit:files message:message error:error]; } then:^(BOOL done) {
            self->_working = NO;
            [self showHeader];
            if (!done) { [self say:nil]; return; }   // the message stays
            for (MGGitChange *c in files) [self->_repo.choices removeObjectForKey:c.path];
            self->_repo.draft = @"";
            if ([self->_message.string isEqualToString:message]) self->_message.string = @"";
            self->_message.needsDisplay = YES;
            [self showButtons];
            [self say:[NSString stringWithFormat:L(@"Committed, files: %lu"), (unsigned long)files.count]];
            if (send) [self server:MGGitSend then:nil];
        }];
    }];
}

#pragma mark The file on the right

- (void)showFile {
    if (_page != MGGitPageChanges) return;
    NSInteger row = _list.selected;
    MGGitChange *c = row >= 0 && row < (NSInteger)_files.count ? _files[row] : nil;
    NSString *note = c ? [self noteOf:row] : nil;
    _note.stringValue = note ?: @"";
    _note.hidden = !note;
    _edit.enabled = c && !c.isFolder && c.sign != MGSignDeleted;
    _restore.enabled = !_working && self.restorable.count > 0;
    MGGit *git = _repo.git;
    [self show:c with:^MGGitDiff *(NSError **error) { return [git diff:c error:error]; }];
}

- (void)show:(MGGitChange *)c with:(MGGitDiff *(^)(NSError **error))read {
    NSUInteger ticket = ++_asked;
    _title.stringValue = c.path.lastPathComponent ?: @"";
    _title.toolTip = c.path;
    _numbers.stringValue = @"";
    if (!c) { [_diff show:nil file:@""]; return; }
    if (c.isFolder) { [_diff say:L(@"This is a folder.") symbol:@"folder"]; return; }
    __block MGGitDiff *diff;
    __block NSError *failure;
    [_repo run:^{ NSError *e; diff = read(&e); failure = e; } then:^{
        if (self->_asked != ticket) return;
        MGGitDiffView *view = self->_diff;
        if (!diff) [view say:failure.gitDetails ?: failure.localizedDescription ?: L(@"Git could not do this.") symbol:@"exclamationmark.triangle"];
        else if (diff.isBinary) [view say:[NSString stringWithFormat:L(@"This is not text. Before: %@, now: %@"), diff.sizeBefore ? MGFormatBytes(diff.sizeBefore) : @"—", diff.sizeAfter ? MGFormatBytes(diff.sizeAfter) : @"—"] symbol:@"doc"];
        else if (!diff.lines.count) [view say:c.from ? L(@"Only the name is new.") : L(@"The text is the same.") symbol:@"equal.circle"];
        else [view show:diff file:c.path];
        if (diff.lines.count) {
            MGTheme *theme = MGTheme.current;
            NSMutableAttributedString *text = [NSMutableAttributedString new];
            NSFont *font = [NSFont monospacedDigitSystemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"+%@  ", MGFormatCount(view.added)] attributes:@{ NSForegroundColorAttributeName: [theme ink:theme.good], NSFontAttributeName: font }]];
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"−" stringByAppendingString:MGFormatCount(view.removed)] attributes:@{ NSForegroundColorAttributeName: [theme ink:theme.bad], NSFontAttributeName: font }]];
            if (diff.isCut) [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"  " stringByAppendingString:L(@"only the beginning")] attributes:@{ NSForegroundColorAttributeName: theme.dim, NSFontAttributeName: font }]];
            self->_numbers.attributedStringValue = text;
        }
    }];
}

- (void)edit {
    NSInteger row = _page == MGGitPageChanges ? _list.selected : -1;
    if (row < 0 || row >= (NSInteger)_files.count || !_edit.enabled) return;
    __weak MGGitWindow *me = self;
    [MGEditor open:[_repo.place.root stringByAppendingPathComponent:_files[row].path] editing:YES failed:^(NSError *error) { MGShowError(me.window, error); }];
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
    [MGGitWork restore:files of:_repo in:self.window then:^(MGAction *action) {
        if (record) record(action);
        [self say:[NSString stringWithFormat:L(@"Restored, files: %lu"), (unsigned long)files.count]];
    }];
}

#pragma mark Server

- (void)server:(MGGitAsk)what then:(MGBlock)then {
    if (_job || _working) return;
    MGJob *job = [MGGitWork server:what of:_repo in:self.window then:^(NSString *result) {
        self->_job = nil;
        [self follow];
        [self showHeader];
        [self say:result];
        if (result && then) then();
    }];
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

#pragma mark History

- (void)readHistory {
    BOOL about = _about.length > 0;
    _aboutName.stringValue = about ? [NSString stringWithFormat:L(@"Only %@"), _about.lastPathComponent] : L(@"The whole repository");
    _aboutName.toolTip = about ? _about : _repo.place.root;
    _everything.hidden = !about;
    _more = YES;
    _reading = NO;
    [self readFrom:0];
}
- (void)showEverything { _about = @""; _aboutFile = NO; _commits = nil; [self readHistory]; }
- (void)readMore { if (_more && !_reading) [self readFrom:_commits.count]; }

- (void)readFrom:(NSUInteger)skip {
    MGGit *git = _repo.git;
    NSString *about = _about, *here = _past.selected >= 0 && _past.selected < (NSInteger)_commits.count ? _commits[_past.selected].identifier : nil;
    BOOL file = _aboutFile;
    __block NSArray *page;
    __block NSError *failure;
    _reading = YES;
    [_repo run:^{ NSError *e; page = [git log:about file:file skip:skip error:&e]; failure = e; } then:^{
        if (self->_about != about || self->_page != MGGitPageHistory) return;
        self->_reading = NO;
        self->_more = page.count == MGGitPage;
        if (!skip) self->_commits = [NSMutableArray array];
        [self->_commits addObjectsFromArray:page ?: @[]];
        self->_past.count = self->_commits.count;
        [self->_past say:self.trouble ?: failure ? L(@"Git could not do this.") : L(@"There are no commits yet.") symbol:failure ? @"exclamationmark.triangle" : @"clock"];
        if (skip) return;
        NSUInteger row = !here ? 0 : [self->_commits indexOfObjectPassingTest:^BOOL(MGGitCommit *c, NSUInteger i, BOOL *stop) { return [c.identifier isEqualToString:here]; }];
        self->_past.selected = self->_commits.count ? row == NSNotFound ? 0 : (NSInteger)row : -1;
        [self showCommit];
    }];
}

- (MGGitCommit *)commit { NSInteger row = _past.selected; return row >= 0 && row < (NSInteger)_commits.count ? _commits[row] : nil; }

- (void)showCommit {
    MGGitCommit *c = self.commit;
    MGGit *git = _repo.git;
    ++_asked;
    _subject.stringValue = c.subject ?: @"";
    _who.stringValue = c ? [NSString stringWithFormat:@"%@  ·  %@  ·  %@", c.author, MGFormatDate(c.time), [c.identifier substringToIndex:MIN(c.identifier.length, 7u)]] : @"";
    _copyCommit.hidden = !c;
    _touched = nil;
    if (!c) { _pastFiles.count = 0; [self showPastFile]; return; }
    __block NSArray *files;
    __block NSString *message;
    [_repo run:^{ files = [git filesOf:c error:nil]; message = [git messageOf:c error:nil]; } then:^{
        if (self.commit != c || self->_page != MGGitPageHistory) return;
        if (message.length) self->_subject.stringValue = message;
        self->_touched = files;
        self->_pastFiles.count = files.count;
        [self->_pastFiles say:L(@"No file was changed.") symbol:@"doc"];
        // With the history of one file it is that file.
        NSUInteger row = [files indexOfObjectPassingTest:^BOOL(MGGitChange *f, NSUInteger i, BOOL *stop) { return [f.path isEqualToString:self->_about] || [f.path hasPrefix:[self->_about stringByAppendingString:@"/"]]; }];
        self->_pastFiles.selected = !files.count ? -1 : row == NSNotFound ? 0 : (NSInteger)row;
        [self showPastFile];
    }];
}

- (void)showPastFile {
    if (_page != MGGitPageHistory) return;
    NSInteger row = _pastFiles.selected;
    MGGitChange *c = row >= 0 && row < (NSInteger)_touched.count ? _touched[row] : nil;
    MGGitCommit *commit = self.commit;
    MGGit *git = _repo.git;
    _note.hidden = YES;
    [self show:c with:^MGGitDiff *(NSError **error) { return [git diff:c in:commit error:error]; }];
}
- (void)copyCommit { if (self.commit) { MGCopyText(self.commit.identifier); [self say:L(@"Copied")]; } }

#pragma mark Branches

- (void)readBranches {
    MGGit *git = _repo.git;
    NSInteger old = _branchList.selected;
    NSString *here = old >= 0 && old < (NSInteger)_branches.count ? _branches[old].name : nil;
    __block NSArray *all;
    __block NSError *failure;
    [_repo run:^{ NSError *e; all = [git branches:&e]; failure = e; } then:^{
        if (self->_page != MGGitPageBranches) return;
        self->_branches = all;
        self->_branchList.count = all.count;
        [self->_branchList say:self.trouble ?: failure ? L(@"Git could not do this.") : L(@"There are no branches yet. The first commit makes one.") symbol:@"arrow.triangle.branch"];
        NSUInteger row = [all indexOfObjectPassingTest:^BOOL(MGGitBranch *b, NSUInteger i, BOOL *stop) { return here ? [b.name isEqualToString:here] : b.isCurrent; }];
        self->_branchList.selected = !all.count ? -1 : row == NSNotFound ? 0 : (NSInteger)row;
        [self showButtons];
    }];
}
- (void)done:(BOOL)done { _working = NO; [self showHeader]; if (done) [self say:[NSString stringWithFormat:L(@"This is the branch %@ now."), [_repo.place head:NULL] ?: @""]]; }
- (void)switchBranch {
    if (!_switch.enabled) return;
    MGGitBranch *b = _branches[_branchList.selected];
    _working = YES;
    [self showHeader];
    [MGGitWork switchTo:b of:_repo in:self.window then:^(BOOL done) { [self done:done]; }];
}
- (void)newBranch { [MGGitWork newBranchOf:_repo in:self.window then:^(BOOL done) { [self done:done]; }]; }
@end
