#import "MGBackupWork.h"
#import "MGBackupWindow.h"
#import "MGCloud.h"
#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import "MGWebPill.h"
#import "MGWebWork.h"

NSString *MGBackupWhenName(MGBackupWhen when) { return @[L(@"By hand"), L(@"Every day"), L(@"After changes")][when]; }
NSColor *MGBackupTone(MGBackupStand s) {
    MGTheme *t = MGTheme.current;
    switch (s) {
        case MGBackupStandSent: case MGBackupStandCopied: return [t ink:t.good];
        case MGBackupStandSending: return [t ink:t.info];
        case MGBackupStandWaits: case MGBackupStandEmptied: return [t ink:t.warn];
        case MGBackupStandFailed: return [t ink:t.bad];
        case MGBackupStandUnknown: return t.dim;
    }
    return t.dim;
}
NSPopUpButton *MGBackupPlaces(MGBackup *b, NSUInteger chosen) {
    NSPopUpButton *list = [NSPopUpButton new];
    list.autoenablesItems = NO;
    for (MGBackupPlace *p in b.places) { [list.menu addItemWithTitle:p.title action:NULL keyEquivalent:@""]; list.lastItem.enabled = p.isThere; }
    if (chosen < b.places.count && b.places[chosen].isThere) [list selectItemAtIndex:chosen];
    else for (NSUInteger i = 0; i < b.places.count; i++) if (b.places[i].isThere) { [list selectItemAtIndex:i]; break; }
    return list;
}

/// The state of a backup in every cloud, beside its row in the sidebar.
@interface MGBackupCard : NSViewController <NSPopoverDelegate>
@end
@implementation MGBackupCard {
    @public
    MGBackup *_backup;
    __weak MGMain *_app;
    __weak NSPopover *_popover;
}
- (void)loadView {
    self.view = [MGPopCard new];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(moved:) name:MGBackupMoved object:nil];
    [self fill];
}
- (void)popoverDidClose:(NSNotification *)n { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)moved:(NSNotification *)n { if (!n.object || n.object == [MGBackupKeeper of:_backup]) { if (_backup.isSaved) [self fill]; else [_popover close]; } }

- (void)fill {
    MGTheme *theme = MGTheme.current;
    MGBackupKeeper *k = [MGBackupKeeper of:_backup];
    MGBackup *b = _backup;
    MGMain *app = _app;
    enum { Width = 330 };
    NSImageView *shield = [NSImageView imageViewWithImage:[MGSymbol(@"checkmark.shield", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:15 weight:NSFontWeightSemibold]]];
    shield.contentTintColor = theme.accent;
    NSTextField *name = MGLabel(b.name, theme.text), *when = MGLabel(b.last ? [MGWebPill agoOf:b.last] : L(@"not copied yet"), theme.dim);
    name.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    when.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    [when setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSMutableArray<NSView *> *parts = [NSMutableArray arrayWithObject:MGRow(@[shield, name, MGSpacer(), when])];
    NSTextField *(^small)(NSString *, NSColor *) = ^(NSString *text, NSColor *color) {
        NSTextField *f = MGNote(text);
        f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
        f.textColor = color;
        f.preferredMaxLayoutWidth = Width;
        return f;
    };
    NSString *need = b.halt ?: k.waitsFor ?: b.paused ? L(@"Paused") : b.isEncrypted && !b.secret ? L(@"The password is needed for it.") : nil;
    if (b.halt) need = [NSString stringWithFormat:@"%@ %@", b.halt, [b.halt isEqualToString:L(@"The copy waits for your decision.")] ? @"" : L(@"The copy waits for your decision.")];
    if (need) [parts addObject:small(need, [theme ink:theme.warn])];
    // What is true for all of them is said once.
    NSMutableOrderedSet<NSString *> *notes = [NSMutableOrderedSet orderedSet];
    for (NSUInteger i = 0; i < b.places.count && !k.isCopying; i++) { NSString *more; [k wordsIn:i more:&more]; [notes addObject:more ?: @""]; }
    BOOL alike = notes.count == 1;
    for (NSUInteger i = 0; i < b.places.count; i++) {
        [parts addObject:MGGitRule()];
        NSString *more, *words = k.isCopying ? L(@"Copying…") : [k wordsIn:i more:&more];
        NSTextField *title = MGLabel(b.places[i].title, theme.text), *state = MGLabel(words, k.isCopying ? [theme ink:theme.info] : MGBackupTone([k standIn:i]));
        state.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
        [state setContentCompressionResistancePriority:800 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [parts addObject:MGRow(@[title, MGSpacer(), state])];
        if (more.length && !k.isCopying && !alike) [parts addObject:small(more, theme.dim)];
    }
    [parts addObject:MGGitRule()];
    if (alike && notes[0].length) [parts addObject:small(notes[0], theme.dim)];
    __weak MGBackupCard *me = self;
    MGBlock (^go)(MGBlock) = ^MGBlock(MGBlock what) { return ^{ MGBackupCard *card = me; if (card) [card->_popover close]; what(); }; };
    MGGitButton *copy = MGGitPush(k.isCopying ? L(@"Pause") : L(@"Copy Now"), k.isCopying ? @"pause" : @"arrow.up", k.isCopying ? ^{ [k pause:YES]; } : go(^{ [app backUpNow:b]; }));
    copy.stressed = !k.isCopying;
    copy.enabled = !k.isLooking;
    MGGitButton *look = MGGitPush(L(@"Preview…"), nil, go(^{ [MGBackupWindow open:b app:app page:MGBackupPageCopy]; })), *pause = MGGitPush(b.paused ? L(@"Resume") : L(@"Pause"), nil, ^{ [k pause:!b.paused]; });
    pause.hidden = k.isCopying || b.when == MGBackupByHand;
    NSStackView *row = MGRow(@[copy, look, pause, MGSpacer()]);
    row.detachesHiddenViews = YES;
    [parts addObject:row];
    NSStackView *all = MGColumn(parts);
    all.spacing = 8;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *view = self.view;
    view.subviews = @[all];
    ((MGPopCard *)view).stops = @[copy, look, pause];
    [NSLayoutConstraint activateConstraints:@[[all.leadingAnchor constraintEqualToAnchor:view.leadingAnchor constant:15], [all.trailingAnchor constraintEqualToAnchor:view.trailingAnchor constant:-15],
        [all.topAnchor constraintEqualToAnchor:view.topAnchor constant:13], [all.bottomAnchor constraintEqualToAnchor:view.bottomAnchor constant:-13], [all.widthAnchor constraintGreaterThanOrEqualToConstant:Width]]];
    self.preferredContentSize = view.fittingSize;
}
@end

@implementation MGMain (Backups)

- (void)watchBackups {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(backupMoved:) name:MGBackupMoved object:nil];
    __weak MGMain *me = self;
    MGBackupKeeper.queue = ^(MGJob *job) { [me.queue add:job]; };
    MGBackupKeeper.tell = ^(MGBackup *b, NSString *text) { [me notify:b.ident title:[NSString stringWithFormat:L(@"Backup “%@”"), b.name] text:text]; };
    if (!NSClassFromString(@"MGUITests")) { [self showBackups]; [MGBackupKeeper start]; }
}
- (void)backupMoved:(NSNotification *)n {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(showBackups) object:nil];
    [self performSelector:@selector(showBackups) withObject:nil afterDelay:0.05];
}

- (void)showBackups {
    NSMutableArray<MGProjectRow *> *rows = [NSMutableArray array];
    __weak MGMain *me = self;
    for (MGBackup *b in MGBackup.all) {
        MGBackupKeeper *k = [MGBackupKeeper of:b];
        MGProjectRow *row = [MGProjectRow new];
        row.name = b.name;
        row.ident = b.ident;
        row.symbol = @"checkmark.shield";
        row.isGone = b.paused;
        NSString *sign = k.sign;
        row.numbers = sign ? @[sign] : @[];
        NSMutableArray *tip = [NSMutableArray arrayWithObject:b.last ? [NSString stringWithFormat:L(@"Last copy: %@"), MGGitWhen(b.last.timeIntervalSince1970)] : L(@"not copied yet")];
        if (b.halt) [tip addObject:b.halt];
        if (b.paused) [tip addObject:L(@"Paused")];
        for (NSUInteger i = 0; i < b.places.count; i++) { NSString *more; [tip addObject:[NSString stringWithFormat:@"%@: %@", b.places[i].title, [k wordsIn:i more:&more]]]; }
        row.tip = [tip componentsJoinedByString:@"\n"];
        row.run = ^{ [me showBackupCard:b]; };
        row.commands = ^(NSMenu *menu) {
            MGMain *app = me;
            if (!app) return;
            MGGitItem(menu, L(@"Copy Now"), @"arrow.up", k.isCopying ? nil : ^{ [app backUpNow:b]; });
            MGGitItem(menu, L(@"Preview…"), @"list.bullet", ^{ [MGBackupWindow open:b app:app page:MGBackupPageCopy]; });
            MGGitItem(menu, L(@"Restore…"), @"arrow.uturn.backward", ^{ [app restoreBackup:b place:0 version:nil in:app.window]; });
            MGGitItem(menu, b.paused ? L(@"Resume") : L(@"Pause"), b.paused ? @"play" : @"pause", ^{ [k pause:!b.paused]; });
            [menu addItem:NSMenuItem.separatorItem];
            MGGitItem(menu, L(@"Settings of the Backup…"), @"gearshape", ^{ [app settingsOfBackup:b sources:nil in:app.window then:nil]; });
            MGGitItem(menu, L(@"Remove from List"), @"minus.circle", ^{ [app forgetBackup:b in:app.window then:nil]; });
        };
        [rows addObject:row];
    }
    self.sidebar.backups = rows;
}

- (void)showBackupCard:(MGBackup *)b {
    static __weak NSPopover *open;
    static NSString *whose;
    if (open.shown && [whose isEqualToString:b.ident]) { [open close]; return; }
    [open close];
    NSRect rect = NSZeroRect;
    NSView *at = [self.sidebar viewOf:b.ident rect:&rect];
    if (!at.window || !at.window.visible) { [MGBackupWindow open:b app:self page:MGBackupPageCopy]; return; }
    MGBackupCard *card = [MGBackupCard new];
    card->_backup = b;
    card->_app = self;
    NSPopover *p = [NSPopover new];
    card->_popover = p;
    p.delegate = card;
    p.behavior = NSPopoverBehaviorTransient;
    p.animates = MGMotion();
    p.appearance = MGTheme.current.appearance;
    p.contentViewController = card;
    [p showRelativeToRect:rect ofView:at preferredEdge:NSRectEdgeMaxX];
    open = p;
    whose = b.ident;
}

- (void)unlock:(MGBackup *)b in:(NSWindow *)window then:(void (^)(BOOL))then { [self unlock:b in:window wrong:NO then:then]; }
- (void)unlock:(MGBackup *)b in:(NSWindow *)window wrong:(BOOL)wrong then:(void (^)(BOOL))then {
    if (!b.isEncrypted || b.secret) { then(YES); return; }
    MGAskText(window, [NSString stringWithFormat:L(@"Backup “%@”"), b.name], wrong ? L(@"This password does not fit. Try again.") : L(@"Password of the encrypted copy:"), L(@"Continue"), YES, ^(NSString *typed) {
        if (!typed) { then(NO); return; }
        __block BOOL right;
        MGBackground(^{ right = [b unlock:typed keep:NO]; }, ^{ if (right) then(YES); else [self unlock:b in:window wrong:YES then:then]; });
    });
}

- (void)backUpNow:(MGBackup *)b {
    MGBackupKeeper *k = [MGBackupKeeper of:b];
    if (k.isCopying) return;
    if (!b.seen) { [MGBackupWindow open:b app:self page:MGBackupPageCopy]; return; }
    [self unlock:b in:self.window then:^(BOOL known) {
        if (known) [k copyNow:^(BOOL went) { if (!went) [MGBackupWindow open:b app:self page:MGBackupPageCopy]; }];
    }];
}

- (void)forgetBackup:(MGBackup *)b in:(NSWindow *)window then:(MGBlock)then {
    NSMutableArray *where = [NSMutableArray arrayWithObject:L(@"The copies stay in the clouds. You find them here:")];
    for (MGBackupPlace *p in b.places) [where addObject:p.folder.stringByAbbreviatingWithTildeInPath];
    MGAsk(window, [NSString stringWithFormat:L(@"Remove the backup “%@” from the list?"), b.name], [where componentsJoinedByString:@"\n"], @[L(@"Remove"), L(@"Cancel")], YES, ^(NSInteger i) {
        if (i) return;
        [[MGBackupKeeper of:b].job cancel];
        [b forget];
        [MGBackupKeeper refresh];
        if (then) then();
    });
}

- (void)backup:(id)sender {
    MGPanel *panel = self.active;
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    if (panel.place.isLocalFolder) {
        for (MGItem *i in panel.targets) if (i->isFolder) [folders addObject:i.path];
        if (!folders.count && !panel.targets.count) [folders addObject:panel.path];
    }
    [self settingsOfBackup:nil sources:folders in:self.window then:nil];
}
@end
