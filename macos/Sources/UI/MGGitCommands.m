#import "MGGitSpace.h"
#import "MGMain.h"
#import "MGEditor.h"
#import "MGFetched.h"
#import "MGGitPill.h"
#import "MGGitPanes.h"
#import "MGGitViews.h"
#import "MGGitWork.h"
#import "MGLocalization.h"
#import "MGProjects.h"
#import "MGVisuals.h"

#pragma mark Card

/// A command of the menu in the card: symbol, title and shortcut.
@interface MGGitCardRow : MGHoverButton
@property (copy) NSString *keys;
@end
@implementation MGGitCardRow
static NSDictionary *Look(NSColor *color) { return @{ NSFontAttributeName: [NSFont systemFontOfSize:NSFont.systemFontSize], NSForegroundColorAttributeName: color }; }
- (NSSize)intrinsicContentSize { return NSMakeSize(34 + ceil([self.title sizeWithAttributes:Look(NSColor.blackColor)].width) + (self.keys.length ? 28 + ceil([self.keys sizeWithAttributes:Look(NSColor.blackColor)].width) : 0) + 10, 27); }
- (BOOL)acceptsFirstResponder { return self.enabled; }
- (NSFocusRingType)focusRingType { return NSFocusRingTypeNone; }
- (BOOL)becomeFirstResponder { self.needsDisplay = YES; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { self.needsDisplay = YES; return [super resignFirstResponder]; }
- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    BOOL lit = self.enabled && (self.pointedAt || self.window.firstResponder == self);
    NSColor *over, *ground = [theme selection:&over];
    if (lit) { [ground set]; [[NSBezierPath bezierPathWithRoundedRect:self.bounds xRadius:6 yRadius:6] fill]; }
    CGFloat strength = self.enabled ? 1 : 0.4, middle = NSMidY(self.bounds);
    NSColor *text = [lit ? over : theme.text colorWithAlphaComponent:strength], *dim = [lit ? over : theme.dim colorWithAlphaComponent:strength];
    NSImage *image = [self.image imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:13 weight:NSFontWeightRegular]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[lit ? over : theme.accent]]]];
    [image drawInRect:NSMakeRect(9 + floor((18 - image.size.width) / 2), floor(middle - image.size.height / 2), image.size.width, image.size.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:strength respectFlipped:YES hints:nil];
    CGFloat height = [self.title sizeWithAttributes:Look(text)].height;
    [self.title drawAtPoint:NSMakePoint(34, floor(middle - height / 2)) withAttributes:Look(text)];
    if (self.keys.length) [self.keys drawAtPoint:NSMakePoint(NSMaxX(self.bounds) - 10 - ceil([self.keys sizeWithAttributes:Look(dim)].width), floor(middle - height / 2)) withAttributes:Look(dim)];
}
@end

/// Paints its ground in the colour of the theme, arrow included, and moves through its commands with the arrow keys.
@interface MGGitCard : NSView
@property NSArray<NSView *> *stops;
@end
/// The same colour behind the card, where it reaches into the arrow.
@interface MGGitCardGround : NSView
@end
@implementation MGGitCardGround
- (void)drawRect:(NSRect)dirty { [MGTheme.current.dialog ?: MGTheme.current.background set]; NSRectFill(self.bounds); }
@end
@implementation MGGitCard
- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    NSView *frame = self.superview;
    if (!self.window || !frame) return;
    MGGitCardGround *ground = [[MGGitCardGround alloc] initWithFrame:frame.bounds];
    ground.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [frame addSubview:ground positioned:NSWindowBelow relativeTo:self];
}
- (BOOL)step:(NSInteger)by {
    NSMutableArray<NSView *> *open = [NSMutableArray array];
    for (NSButton *b in self.stops) if (b.enabled) [open addObject:b];
    if (!open.count) return NO;
    NSUInteger at = [open indexOfObject:(NSView *)self.window.firstResponder];
    NSUInteger next = at == NSNotFound ? (by > 0 ? 0 : open.count - 1) : (at + open.count + by) % open.count;
    return [self.window makeFirstResponder:open[next]];
}
- (void)keyDown:(NSEvent *)event {
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    if (key == NSUpArrowFunctionKey) [self step:-1];
    else if (key == NSDownArrowFunctionKey) [self step:1];
    else if (key == NSCarriageReturnCharacter && [self.window.firstResponder isKindOfClass:NSButton.class]) [(NSButton *)self.window.firstResponder performClick:nil];
    else [super keyDown:event];
}
@end

#pragma mark Commands

@implementation MGMain (Git)

static NSPopover *card;

- (void)watchGit {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(gitChanged:) name:MGGitChanged object:nil];
    __weak MGMain *me = self;
    MGGitWindow.record = ^(MGAction *action) { [me.history record:action]; [me reloadBoth]; };
}

/// The menu and the button in the toolbar are only there in a repository.
- (void)showGitCommands {
    BOOL hidden = !self.active.repo;
    for (NSMenuItem *item in NSApp.mainMenu.itemArray) if ([item.submenu.identifier isEqualToString:@"git"] && item.hidden != hidden) item.hidden = hidden;
    [self showGitTool];
}

- (void)gitChanged:(NSNotification *)n {
    MGGitRepo *repo = n.object;
    for (MGPanel *panel in @[self.left, self.right]) if (panel.place.changes && panel.repo == repo && repo.status) {
        NSArray *files = [self changedFilesOf:repo];
        if ([[files valueForKey:@"path"] isEqual:[panel.place.found valueForKey:@"path"]]) continue;
        panel.place.found = files;
        [panel reload];
    }
}

/// Git has to be there and the repository trusted before a window about it makes sense.
- (void)whenGitCan:(MGBlock)then {
    MGGitRepo *repo = self.active.repo;
    if (!repo) return;
    if (MGGitRepo.isMissing) { [MGGitWork howToInstallIn:self.window]; return; }
    NSError *problem = repo.problem;
    BOOL closed = [problem.domain isEqualToString:MGGitDomain] && (problem.code == MGGitNotTrusted || problem.code == MGGitNotOwner);
    if (closed) [MGGitWork explain:problem of:repo in:self.window again:then]; else then();
}

- (void)good:(NSString *)text { if (text) [self toast:text symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO]; }

/// The file under the cursor, or the folder of the panel; from the folder of the repository.
- (NSString *)gitPath:(BOOL *)isFolder {
    MGPanel *panel = self.active;
    MGItem *it = panel.cursor;
    if (it && it->isParent) it = nil;
    if (isFolder) *isFolder = !it || it->isFolder;
    return it ? [panel.repo.place relative:it.path] : panel.folderInRepository;
}

/// The changes in files and folders.
static NSArray<MGGitChange *> *ChangesAt(MGGitRepo *repo, NSArray<NSString *> *paths) {
    NSMutableArray *all = [NSMutableArray array];
    for (MGGitChange *c in repo.status.changes) for (NSString *path in paths)
        if (!path.length || [c.path isEqualToString:path] || [c.path hasPrefix:[path stringByAppendingString:@"/"]] || (c.isFolder && [path hasPrefix:[c.path stringByAppendingString:@"/"]])) { [all addObject:c]; break; }
    return all;
}

- (void)gitWindow:(id)sender { MGGitRepo *repo = self.active.repo; [self whenGitCan:^{ [MGGitWindow open:repo page:MGGitPageChanges path:nil]; }]; }

/// The folder of a panel as it was at a version. Asked for from the files of today, or from another version.
- (void)visit:(MGGitVersion *)version of:(MGGitRepo *)repo folder:(NSString *)folder in:(MGPanel *)panel {
    MGGit *git = repo.git;
    NSString *root = repo.place.root, *name = [version.reference isEqualToString:@"HEAD"] || [version.reference hasPrefix:[version.name componentsSeparatedByString:@" "].firstObject] ? nil : version.name;
    __block NSString *commit;
    __block NSError *error;
    [repo run:^{ NSError *e; commit = [git commitOf:version.reference error:&e]; error = e; } then:^{
        if (!commit) { MGShowError(self.window, error ?: MGError([NSString stringWithFormat:L(@"There is no version “%@”."), version.name])); return; }
        MGItem *cursor = panel.cursor;
        [panel goTo:[MGPlace path:[MGGitSpace pathOf:folder in:root commit:commit called:name ?: [commit substringToIndex:7]]] select:cursor && !cursor->isParent ? cursor->name : nil];
        [self panelBecameActive:panel];
        [panel focusList];
    }];
}

/// The repository whose past a panel shows, or the one of its folder.
- (MGGitRepo *)repoOf:(MGPanel *)panel {
    MGGitSpace *past = [MGGitSpace at:panel.path];
    if (!past) return panel.repo;
    MGGitLook *look = [MGGitLook at:past.root];
    return look ? [MGGitRepo with:look] : nil;
}

static MGGitVersions *versions;
- (void)gitPast:(id)sender {
    MGPanel *panel = self.active;
    MGGitSpace *past = [MGGitSpace at:panel.path];
    MGGitRepo *repo = [self repoOf:panel];
    NSString *folder = past ? [past inside:panel.path] : panel.folderInRepository;
    MGBlock show = ^{
        versions = [MGGitVersions of:repo];
        [versions showAt:panel.pathBar now:past ? [MGGitVersion named:past.name reference:past.commit] : nil disk:NO action:L(@"Open") chosen:^(MGGitVersion *v) { [self visit:v of:repo folder:folder in:panel]; }];
    };
    if (past) { if (repo) show(); } else [self whenGitCan:show];
}

- (void)gitDiff:(id)sender {
    MGGitSpace *past = [MGGitSpace at:self.active.path];
    if (past) {
        MGItem *it = self.active.cursor;
        NSString *inside = [past inside:it && !it->isParent ? it.path : self.active.path];
        MGGitRepo *old = [self repoOf:self.active];
        if (old) [MGGitCompare open:old from:[MGGitVersion named:past.name reference:past.commit] to:MGGitVersion.disk paths:inside.length ? @[inside] : nil file:it && !it->isFolder ? inside : nil];
        return;
    }
    MGGitRepo *repo = self.active.repo;
    NSString *path = [self gitPath:NULL];
    [self whenGitCan:^{
        MGGitChange *first = path ? ChangesAt(repo, @[path]).firstObject : nil;
        if (repo.status && !repo.status.isPartial && !first) { [self toast:[NSString stringWithFormat:L(@"Nothing has changed in “%@” since the last commit."), path.length ? path.lastPathComponent : repo.place.root.lastPathComponent]]; return; }
        [MGGitCompare open:repo from:MGGitVersion.last to:MGGitVersion.disk paths:path.length ? @[path] : nil file:!first || first.isFolder ? nil : first.path];
    }];
}

- (void)gitPeople:(id)sender {
    MGItem *it = self.active.cursor;
    void (^failed)(NSError *) = ^(NSError *error) { MGShowError(self.window, error); };
    if (!it->isRemote) { [MGEditor openPeople:it.path failed:failed]; return; }
    [MGFetched.shared bring:it asked:YES then:^(NSString *path, NSError *error) { if (path) [MGEditor openPeople:path failed:failed]; else if (error) failed(error); }];
}

- (void)gitHistory:(id)sender {
    MGGitRepo *repo = self.active.repo;
    NSString *path = [self gitPath:NULL];
    [self whenGitCan:^{ [MGGitWindow open:repo page:MGGitPageHistory path:path]; }];
}

- (NSArray<MGItem *> *)changedFilesOf:(MGGitRepo *)repo {
    NSMutableArray *files = [NSMutableArray array];
    for (MGGitChange *c in repo.status.changes) {
        MGItem *it = c.sign == MGSignDeleted ? nil : [MGItem itemAtPath:[repo.place.root stringByAppendingPathComponent:c.path]];
        if (it) [files addObject:it];
    }
    return files;
}

- (void)gitOnlyChanged:(id)sender {
    MGPanel *panel = self.active;
    MGGitRepo *repo = panel.repo;
    if (panel.place.changes) { [panel back]; return; }
    [self whenGitCan:^{
        if (!repo.status.changes.count) { [self toast:L(@"Nothing has changed since the last commit.")]; return; }
        MGPlace *place = [MGPlace path:repo.place.root];
        place.changes = YES;
        place.found = [self changedFilesOf:repo];
        [panel goTo:place select:nil];
        [panel focusList];
    }];
}

- (void)gitServer:(MGGitAsk)what {
    MGGitRepo *repo = self.active.repo;
    if (!repo || repo.work) return;
    MGJob *job = [MGGitWork server:what of:repo in:self.window then:^(NSString *result) { if (what == MGGitGet) [self reloadBoth]; [self good:result]; }];
    // Often over at once. Only what takes time needs a line in the queue.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ if (job && !job.finished) [self.queue add:job]; });
}
- (void)gitFetch:(id)sender { [self gitServer:MGGitAskServer]; }
- (void)gitPull:(id)sender { [self gitServer:MGGitGet]; }
- (void)gitPush:(id)sender { [self gitServer:MGGitSend]; }

- (void)gitArrived:(BOOL)done in:(MGGitRepo *)repo {
    if (!done) return;
    [self reloadBoth];
    [self good:[NSString stringWithFormat:L(@"This is the branch %@ now."), [repo.place head:NULL] ?: @""]];
}
- (void)gitSwitch:(NSMenuItem *)item {
    MGGitRepo *repo = self.active.repo;
    if (repo && item.representedObject) [MGGitWork switchTo:item.representedObject of:repo in:self.window then:^(BOOL done, BOOL aside) {
        [self gitArrived:done in:repo];
        if (done && aside) [self good:[NSString stringWithFormat:L(@"Branch: %@. Your changes are put aside in the Git window."), [repo.place head:NULL] ?: @""]];
    }];
}
- (void)gitNewBranch:(id)sender {
    MGGitRepo *repo = self.active.repo;
    [self whenGitCan:^{ [MGGitWork newBranchAt:nil called:nil of:repo in:self.window then:^(BOOL done) { [self gitArrived:done in:repo]; }]; }];
}

- (void)gitWeb:(id)sender {
    NSURL *page = [NSURL URLWithString:self.active.repo.look.address.page ?: @""];
    if ([page.scheme isEqualToString:@"https"]) [NSWorkspace.sharedWorkspace openURL:page];
}
- (void)gitCopyLink:(id)sender {
    BOOL folder;
    NSString *path = [self gitPath:&folder];
    if (path) [MGGitWork copyLinkTo:path folder:folder of:self.active.repo in:self.window then:^(NSString *result) { [self good:result]; }];
}

- (NSArray<MGGitChange *> *)restorable {
    MGGitRepo *repo = self.active.repo;
    NSMutableArray *paths = [NSMutableArray array];
    for (MGItem *it in self.active.targets) { NSString *path = [repo.place relative:it.path]; if (path.length) [paths addObject:path]; }
    return [ChangesAt(repo, paths) filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGGitChange *c, NSDictionary *b) { return c.canRestore; }]];
}
- (void)gitRestore:(id)sender {
    NSArray<MGGitChange *> *files = self.restorable;
    if (!files.count) return;
    [MGGitWork restore:files of:self.active.repo in:self.window then:^(MGAction *action) {
        [self.history record:action];
        [self reloadBoth];
        [self good:[NSString stringWithFormat:L(@"Restored, files: %lu"), (unsigned long)files.count]];
    }];
}
- (void)gitIgnore:(id)sender {
    BOOL isFolder;
    NSString *path = [self gitPath:&isFolder];
    MGGitRepo *repo = self.active.repo;
    if (!path.length) return;
    MGGit *git = repo.git;
    __block BOOL isKept;
    // A folder is only ignored for what is new in it; Git goes on with the files that it has.
    [repo run:^{ isKept = !isFolder && [git keeps:path]; } then:^{
        [MGGitWork ignore:isFolder ? [path stringByAppendingString:@"/"] : path ending:NO kept:isKept of:repo in:self.window then:^(NSString *pattern) {
            [self reloadBoth];
            [self good:[NSString stringWithFormat:L(@"Added to .gitignore: %@"), pattern]];
        }];
    }];
}
- (void)gitProject:(id)sender {
    NSString *root = self.active.repo.place.root;
    if ([MGProjects.shared has:root]) [MGProjects.shared remove:root]; else [MGProjects.shared add:root];
}
- (void)gitInstall:(id)sender { [MGGitWork howToInstallIn:self.window]; }

#pragma mark Menu

- (void)nameGit:(NSMenuItem *)item {
    SEL action = item.action;
    if (action == @selector(gitHistory:)) { BOOL folder = YES; [self gitPath:&folder]; item.title = folder ? L(@"History of This Folder") : L(@"History of This File"); }
    else if (action == @selector(gitWeb:)) item.title = self.active.repo && self.active.repo.look.address.kind != MGGitServerGitHub ? L(@"Open the Page of the Repository") : L(@"Open on GitHub");
    else if (action == @selector(gitProject:)) item.title = [MGProjects.shared has:self.active.repo.place.root] ? L(@"Remove from My Projects") : L(@"Add to My Projects");
    else if (action == @selector(gitOnlyChanged:)) item.state = self.active.place.changes;
}

- (BOOL)canGit:(NSString *)action {
    MGGitRepo *repo = self.active.repo;
    if ([action isEqualToString:@"gitInstall:"]) return YES;
    if ([action isEqualToString:@"gitPeople:"]) { MGItem *it = self.active.cursor; return it && !it->isFolder && !it->isParent && (repo || [MGGitSpace at:it.path]); }
    if ([MGGitSpace at:self.active.path]) return [@[@"gitPast:", @"gitDiff:"] containsObject:action];
    if (!repo) return NO;
    if ([action isEqualToString:@"gitFetch:"]) return [MGGitWork can:MGGitAskServer of:repo];
    if ([action isEqualToString:@"gitPull:"]) return [MGGitWork can:MGGitGet of:repo];
    if ([action isEqualToString:@"gitPush:"]) return [MGGitWork can:MGGitSend of:repo];
    if ([action isEqualToString:@"gitNewBranch:"]) return !repo.look.unfinished;
    if ([action isEqualToString:@"gitWeb:"]) return repo.look.address.page != nil;
    if ([action isEqualToString:@"gitCopyLink:"]) return repo.look.address.kind == MGGitServerGitHub;
    if ([action isEqualToString:@"gitIgnore:"]) { BOOL folder; return self.active.cursor && [self gitPath:&folder].length > 0 && !self.active.cursor->isParent; }
    if ([action isEqualToString:@"gitRestore:"]) return self.restorable.count > 0;
    return YES;
}

static NSMenuItem *Command(NSMenu *menu, NSString *title, SEL action, id target) {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = target;
    MGMenuImage(item, MGSymbol(MGSymbolOf(NSStringFromSelector(action)), nil));
    return item;
}

- (void)fillBranches:(NSMenu *)menu {
    enum { Most = 30 };
    MGGitRepo *repo = self.active.repo;
    [menu removeAllItems];
    BOOL can = repo && !repo.look.unfinished, server = NO;
    NSUInteger shown = 0;
    for (MGGitBranch *b in repo.branches) {
        if (shown++ == Most) break;
        if (b.remote && !server) { if (menu.numberOfItems) [menu addItem:NSMenuItem.separatorItem]; server = YES; }
        NSMenuItem *item = [menu addItemWithTitle:b.name action:@selector(gitSwitch:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = b;
        item.state = b.isCurrent;
        item.enabled = can && !b.isCurrent;
        if (b.remote) { MGMenuImage(item, MGSymbol(@"cloud", nil)); item.toolTip = [NSString stringWithFormat:L(@"only on the server (%@)"), b.remote]; }
    }
    if (!repo.branches.count && repo) [menu addItemWithTitle:repo.branch ?: @"—" action:nil keyEquivalent:@""].enabled = NO;
    [menu addItem:NSMenuItem.separatorItem];
    Command(menu, L(@"New Branch…"), @selector(gitNewBranch:), self).enabled = can;
    if (shown > Most) { NSMenuItem *all = Command(menu, L(@"All Branches…"), @selector(gitBranches:), self); all.enabled = YES; }
}
- (void)gitBranches:(id)sender { MGGitRepo *repo = self.active.repo; [self whenGitCan:^{ [[MGGitWindow open:repo page:MGGitPageHistory path:nil] findBranch]; }]; }

/// Before a menu opens, and before macOS looks for a shortcut in it.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    if ([menu.identifier isEqualToString:@"branches"]) { [self fillBranches:menu]; return; }
    BOOL missing = MGGitRepo.isMissing;
    for (NSMenuItem *item in menu.itemArray) item.hidden = (item.action == @selector(gitInstall:)) != missing;
}
- (void)menuWillOpen:(NSMenu *)menu {
    if (![menu.identifier isEqualToString:@"branches"]) return;
    MGGitRepo *repo = self.active.repo;
    MGGit *git = repo.git;
    if (!git) return;
    __block NSArray *found;
    __weak MGMain *me = self;
    [repo run:^{ found = [git branches:nil]; } then:^{
        if (!found) return;
        repo.branches = found;
        if (me.active.repo == repo) [me fillBranches:menu];
    }];
}
/// The branches have no shortcuts, so typing never asks for them.
- (BOOL)menuHasKeyEquivalent:(NSMenu *)menu forEvent:(NSEvent *)event target:(id *)target action:(SEL *)action {
    for (NSMenuItem *item in menu.itemArray) {
        if (item.hidden || !item.keyEquivalent.length || !item.action) continue;
        if ([item.keyEquivalent isEqualToString:event.charactersIgnoringModifiers.lowercaseString] && item.keyEquivalentModifierMask == (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl))
            && [self validateMenuItem:item]) { *target = self; *action = item.action; return YES; }
    }
    return NO;
}

#pragma mark Card

- (void)showGitCard:(MGPanel *)panel at:(NSView *)pill {
    [self panelBecameActive:panel];
    if (card.shown) { [card close]; card = nil; return; }
    if (MGGitRepo.isMissing) { [MGGitWork howToInstallIn:self.window]; return; }
    MGGitRepo *repo = panel.repo;
    if (!repo) return;
    NSViewController *controller = [NSViewController new];
    controller.view = [self gitCard:repo at:pill];
    card = [NSPopover new];
    card.behavior = NSPopoverBehaviorTransient;
    card.animates = MGMotion();
    card.contentViewController = controller;
    card.appearance = MGTheme.current.appearance;
    MGGitPill *sign = [pill isKindOfClass:MGGitPill.class] ? (MGGitPill *)pill : nil;
    sign.open = YES;
    __block id closed = [NSNotificationCenter.defaultCenter addObserverForName:NSPopoverDidCloseNotification object:card queue:nil usingBlock:^(NSNotification *n) {
        sign.open = NO;
        [NSNotificationCenter.defaultCenter removeObserver:closed];
        closed = nil;
    }];
    [card showRelativeToRect:pill.bounds ofView:pill preferredEdge:NSRectEdgeMaxY];
    [controller.view.window makeFirstResponder:controller.view];
}

- (NSView *)gitCard:(MGGitRepo *)repo at:(NSView *)pill {
    enum { Margin = 14, Least = 300 };
    MGTheme *theme = MGTheme.current;
    __weak MGMain *me = self;
    NSMutableArray<NSView *> *stops = [NSMutableArray array];
    void (^after)(MGBlock) = ^(MGBlock run) { [card close]; card = nil; dispatch_async(dispatch_get_main_queue(), run); };

    MGGitAddress *address = repo.look.address;
    MGGitStatus *status = repo.status;
    NSImageView *sign = [NSImageView imageViewWithImage:MGSymbol([MGGitPill symbolOf:address], nil)];
    sign.contentTintColor = theme.accent;
    NSTextField *name = MGLabel(address.kind == MGGitServerGitHub ? address.name : repo.place.root.lastPathComponent, theme.text);
    name.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    NSTextField *where = MGLabel([MGGitPill serverOf:address], theme.dim);
    NSStackView *head = MGRow(@[sign, name, where, MGSpacer()]);
    head.spacing = 6;
    NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObject:head];
    void (^say)(NSString *) = ^(NSString *text) { NSTextField *line = MGLabel(text, theme.dim); [views addObject:line]; };
    NSString *branch = [NSString stringWithFormat:repo.look.isDetached ? L(@"Commit %@, on no branch") : L(@"Branch %@"), repo.branch ?: @""];
    say(!status ? branch : [NSString stringWithFormat:@"%@  ·  %@", branch, status.isPartial ? L(@"large repository") : status.changes.count ? [NSString stringWithFormat:L(@"Changed files: %lu"), (unsigned long)status.changes.count] : L(@"no changes")]);
    if (status.ahead > 0) say([NSString stringWithFormat:L(@"Commits to send: %lu"), (unsigned long)status.ahead]);
    if (status.behind > 0) say([NSString stringWithFormat:L(@"Commits to pull: %lu"), (unsigned long)status.behind]);
    if (address.kind != MGGitServerNone) say([MGGitPill askedText:repo.look.lastFetch]);
    if ([MGGitWork nextFor:repo] == MGGitNextFinish) {
        NSUInteger conflicts = 0;
        for (MGGitChange *c in status.changes) conflicts += c.sign == MGSignConflict;
        NSTextField *note = MGNote(conflicts ? [NSString stringWithFormat:L(@"Files with a conflict: %@. You choose what stays."), MGFormatCount(conflicts)] : L(@"A merge or something like it was begun here and is not finished."));
        note.textColor = [theme ink:theme.warn];
        MGGitButton *solve = [MGGitButton title:conflicts ? L(@"Solve the Conflict…") : L(@"Finish…") run:^{ after(^{ [MGGitWindow open:repo page:MGGitPageConflicts path:nil]; }); }];
        solve.stressed = YES;
        [stops addObject:solve];
        [views addObjectsFromArray:@[note, solve]];
    }
    NSError *problem = [repo.problem.domain isEqualToString:MGGitDomain] ? repo.problem : nil;
    if (problem.code == MGGitNotTrusted || problem.code == MGGitNotOwner) {
        NSTextField *note = MGNote(problem.code == MGGitNotTrusted ? L(@"Git waits until you trust this repository.") : L(@"The folder belongs to another user."));
        note.textColor = [theme ink:theme.warn];
        MGButton *more = [MGGitButton title:L(@"What to Do…") run:^{ after(^{ [MGGitWork explain:problem of:repo in:me.window again:nil]; }); }];
        [stops addObject:more];
        [views addObjectsFromArray:@[note, more]];
    }

    if (repo.refused && address.kind == MGGitServerGitHub) {
        MGButton *signIn = [MGGitButton title:L(@"Sign in to GitHub…") run:^{ after(^{ [MGGitWork signInFor:repo in:me.window error:nil again:nil]; }); }];
        [stops addObject:signIn];
        [views addObject:signIn];
    }

    MGGitNext next = [MGGitWork nextFor:repo];
    NSMutableArray<MGButton *> *buttons = [NSMutableArray array];
    if (address.kind != MGGitServerNone) for (MGGitAsk what = MGGitAskServer; what <= MGGitSend; what++) {
        MGGitButton *b = [MGGitButton title:[MGGitWork titleOf:what for:repo] run:^{ after(^{ [me gitServer:what]; }); }];
        b.image = MGSymbol([MGGitWork symbolOf:what], nil);
        b.imagePosition = NSImageLeading;
        b.toolTip = [MGGitWork tipOf:what for:repo];
        b.enabled = [MGGitWork can:what of:repo];
        b.stressed = (what == MGGitGet && next == MGGitNextGet) || (what == MGGitSend && next == MGGitNextSend);
        [buttons addObject:b];
    }
    [stops addObjectsFromArray:buttons];
    NSStackView *server;
    if (buttons.count) {
        server = [NSStackView stackViewWithViews:buttons];
        server.distribution = NSStackViewDistributionFillProportionally;
        server.spacing = 8;
        [views addObject:server];
    }

    for (NSMenuItem *item in self.gitMenu.itemArray) {
        if (item.hidden || item.action == @selector(gitFetch:) || item.action == @selector(gitPull:) || item.action == @selector(gitPush:)) continue;
        if (item.separatorItem) {
            if ([views.lastObject isKindOfClass:NSBox.class] || views.lastObject == server) continue;
            NSBox *line = [NSBox new];
            line.boxType = NSBoxCustom;
            line.borderWidth = 0;
            line.fillColor = theme.border;
            [line.heightAnchor constraintEqualToConstant:1].active = YES;
            [views addObject:line];
            continue;
        }
        BOOL can = item.submenu || [self validateMenuItem:item];   // also gives it the right title
        NSMenu *branches = item.submenu;
        SEL action = item.action;
        MGGitCardRow *row = [MGGitCardRow title:item.title run:^{
            after(^{
                if (branches) [branches popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, pill.flipped ? NSMaxY(pill.bounds) + 4 : -4) inView:pill];
                else [NSApp sendAction:action to:me from:nil];
            });
        }];
        row.bordered = NO;
        row.image = branches ? MGSymbol(@"arrow.triangle.branch", nil) : MGSymbol(MGSymbolOf(NSStringFromSelector(action)), nil);
        row.keys = branches ? @"›" : item.keyEquivalent.length ? MGShortcutText(item) : nil;
        row.enabled = can;
        row.accessibilityLabel = item.title;
        [stops addObject:row];
        [views addObject:row];
    }

    MGGitCard *all = [MGGitCard new];
    all.stops = stops;
    NSView *last;
    for (NSView *v in views) {
        v.translatesAutoresizingMaskIntoConstraints = NO;
        [all addSubview:v];
        BOOL row = [v isKindOfClass:MGGitCardRow.class], line = [v isKindOfClass:NSBox.class], text = [v isKindOfClass:NSTextField.class];
        CGFloat side = row ? Margin - 8 : Margin, gap = !last ? 13 : row && [last isKindOfClass:MGGitCardRow.class] ? 0 : line || [last isKindOfClass:NSBox.class] ? 5 : text ? 4 : 11;
        [NSLayoutConstraint activateConstraints:@[[v.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:side],
            [v isKindOfClass:MGButton.class] && !row ? [v.trailingAnchor constraintLessThanOrEqualToAnchor:all.trailingAnchor constant:-side] : [v.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-side],
            [v.topAnchor constraintEqualToAnchor:last ? last.bottomAnchor : all.topAnchor constant:gap]]];
        last = v;
    }
    NSLayoutConstraint *widest = [all.widthAnchor constraintLessThanOrEqualToConstant:460];
    [NSLayoutConstraint activateConstraints:@[widest, [all.widthAnchor constraintGreaterThanOrEqualToConstant:Least], [last.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-8]]];
    return all;
}
@end
