#import <sys/stat.h>
#import "MGGitFind.h"
#import "MGGitSpace.h"
#import "MGCarry.h"
#import "MGServerWork.h"
#import "MGEditor.h"
#import "MGDiffView.h"
#import "MGFetched.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGCloud.h"
#import "MGArchiveWork.h"
#import "MGFold.h"
#import "MGLook.h"
#import "MGSharing.h"
#import "MGProcess.h"
#import "MGTools.h"
#import "MGUI.h"
#import "MGVisuals.h"

/// Pasting after "Cut" moves the files, as long as nothing else was copied in between.
static NSInteger cutChange = -1;
/// Listens for the copy key while Quick Look is open.
static id lookKeys;

/// "Name.ext" for one item, "3 items" for more.
static NSString *Describe(NSArray<NSString *> *paths) {
    return paths.count == 1 ? paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items"), paths.count];
}

/// "⇧⌘N", in the order Apple uses.
NSString *MGShortcutText(NSMenuItem *item) {
    NSEventModifierFlags f = item.keyEquivalentModifierMask;
    unichar c = [item.keyEquivalent characterAtIndex:0];
    NSString *key = c >= NSF1FunctionKey && c <= NSF12FunctionKey ? [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1]
        : c == NSUpArrowFunctionKey ? @"↑" : c == NSLeftArrowFunctionKey ? @"←" : c == NSRightArrowFunctionKey ? @"→" : c == '\b' ? @"⌫" : item.keyEquivalent.uppercaseString;
    return [NSString stringWithFormat:@"%@%@%@%@%@", f & NSEventModifierFlagControl ? @"⌃" : @"", f & NSEventModifierFlagOption ? @"⌥" : @"",
            f & NSEventModifierFlagShift ? @"⇧" : @"", f & NSEventModifierFlagCommand ? @"⌘" : @"", key];
}

@implementation MGMain (Commands)

/// Says why not, when the folder of the active panel does not take it.
- (BOOL)allows:(MGNeed)need { return [self allows:need in:self.active]; }
- (BOOL)allows:(MGNeed)need in:(MGPanel *)panel {
    NSString *why = [panel.place.space refuses:need];
    if (why) [self toast:why];
    return !why;
}

- (NSArray<MGItem *> *)localTargets { return [self targetsFor:MGNeedRealPath]; }
- (NSArray<MGItem *> *)toolTargets { return [self targetsFor:MGNeedCopy]; }
- (NSArray<MGItem *> *)targetsFor:(MGNeed)need {
    if (![self allows:need]) return nil;
    NSArray *targets = self.active.targets;
    if (targets.count) return targets;
    [self toast:L(@"Select a file or folder first.")];
    return nil;
}

/// The only selected file, for commands that take one.
- (MGItem *)toolFile {
    NSArray<MGItem *> *targets = self.toolTargets;
    if (!targets) return nil;
    if (targets.count == 1 && !targets[0]->isFolder) return targets[0];
    [self toast:L(@"Select one file.")];
    return nil;
}

- (void)refuse:(NSError *)error { MGShowError(self.window, error); }

#pragma mark Opening and viewing

- (void)openItem:(MGItem *)it {
    if ([MGArchive isArchiveName:it->name] && (!it->isRemote || [MGSpaces canCopy:it.path])) { [self enter:it tab:NO]; return; }
    if ([MGServerSpace at:it.path]) { [self openAway:it editing:NO]; return; }
    if ([MGArchiveSpace at:it.path]) { [self openPacked:it]; return; }
    if (it->isRemote) [self look:it]; else [self openHere:it.path];
}

/// With the program that macOS has for it.
- (void)openHere:(NSString *)path {
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:path] configuration:[NSWorkspaceOpenConfiguration configuration]
                       completionHandler:^(NSRunningApplication *app, NSError *error) {
        if (error) dispatch_async(dispatch_get_main_queue(), ^{ [self refuse:error]; });
    }];
}

- (void)openSelected:(id)sender {
    NSArray<MGItem *> *targets = self.active.targets;
    if (targets.count == 1 && targets[0]->isFolder && !targets[0]->isPackage) {
        [self.active go:targets[0].path];
    } else for (MGItem *it in targets) if (!it->isRemote || targets.count == 1) [self openItem:it];
}

- (void)openPackage:(id)sender { MGItem *it = self.toolTargets.firstObject; if (it && it->isFolder) [self.active go:it.path]; }

/// Pictures, films and music, with the others of the same kind around them. The same key closes a picture again.
- (void)showLook:(MGItem *)it {
    MGLook *look = MGLook.current;
    MGPanel *panel = self.active;
    if (look && !look.bar.naming && it->kind == MGKindImage && look.window.visible && [look.list.current.path isEqualToString:it.path]) { [look.window performClose:nil]; return; }
    BOOL here = [panel.items containsObject:it];
    NSArray<MGItem *> *targets = here ? panel.targets : nil;
    NSUInteger same = 0;
    for (MGItem *t in targets) same += t->kind == it->kind && !t->isFolder;
    [MGLook open:it among:here ? panel.items : nil chosen:same > 1 && [targets containsObject:it] ? targets : nil from:here ? panel : nil];
}

/// A file of a phone or a server comes to this Mac first. Large ones only after a question, because that takes time.
- (void)look:(MGItem *)it {
    enum { Largest = 500 << 20 };
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible) { [QLPreviewPanel.sharedPreviewPanel orderOut:nil]; return; }
    if (!it || it->isFolder) return;
    if ([MGLook shows:it]) { [self showLook:it]; return; }
    MGFetched *fetched = MGFetched.shared;
    MGServerSpace *server = [MGServerSpace at:it.path];
    BOOL phone = ![MGSpaces canCopy:it.path];
    void (^bring)(void) = ^{
        if (![fetched known:it]) [self toast:server ? L(@"Fetching from the server…") : phone ? L(@"Fetching from the phone…") : [MGArchiveSpace at:it.path] ? L(@"Unpacking…") : L(@"Reading the version…") symbol:[MGSpaces of:it.path].symbol color:MGTheme.current.accent busy:YES];
        [fetched bring:it asked:YES then:^(NSString *path, NSError *error) {
            [self hideToast];
            if (error) { if (!MGIsCancelled(error)) [self refuse:error]; return; }
            if (!path) return;
            MGItem *here = !phone ? [MGItem itemAtPath:path] : nil;
            if (here && [MGEditor reads:here]) { [self read:here]; return; }
            fetched.shown = path;
            [QLPreviewPanel.sharedPreviewPanel makeKeyAndOrderFront:nil];
            [QLPreviewPanel.sharedPreviewPanel reloadData];
        }];
    };
    if ([fetched known:it] || [[MGSpaces of:it.path] isQuick:it]) bring();
    else if ([MGGitSpace at:it.path] || [MGArchiveSpace at:it.path]) [self roomFor:it->size then:bring];
    else if (server) [self roomFor:it->size then:^{ MGAsk(self.window, it->name, [NSString stringWithFormat:L(@"This file has %@ and has to be fetched from the server first."), it.sizeText], @[L(@"Fetch"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) bring(); }); }];
    else if (it->size > Largest || !it->sizeKnown) MGAlert(self.window, it->name, [NSString stringWithFormat:L(@"This file has %@. Copy it to the computer first (F5)."), it.sizeText]);
    else MGAsk(self.window, it->name, [NSString stringWithFormat:L(@"This file has %@ and has to be fetched from the phone first."), it.sizeText], @[L(@"Fetch"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) bring(); });
}

/// The file of a line that was found, with the place selected. A version from the past gives a copy first.
- (void)showHit:(MGGitHit *)hit failed:(void (^)(NSError *))failed {
    NSString *path = hit.item.path;
    void (^show)(NSString *) = ^(NSString *file) { [MGEditor open:file line:hit.line column:hit.column length:hit.length failed:failed]; };
    if (!hit.item->isRemote) { show(path); return; }
    __block MGItem *item;
    __block NSError *error;
    MGBackground(^{
        NSError *e;
        for (MGItem *it in [[MGGitSpace at:path] list:hit.item->directory flat:NO cancelled:nil error:&e]) if ([it->name isEqualToString:hit.item->name]) item = it;
        error = e;
    }, ^{
        if (!item) { failed(error); return; }
        [MGFetched.shared bring:item asked:YES then:^(NSString *file, NSError *e) { if (file) show(file); else if (e) failed(e); }];
    });
}

/// The preview follows the cursor. What is large stays where it is until the user asks for it.
- (void)lookSoon {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(lookOn) object:nil];
    if ([MGArchiveSpace at:self.active.path]) [self performSelector:@selector(lookOn) withObject:nil afterDelay:0.15]; else [self lookOn];
}
- (void)lookOn {
    MGItem *it = self.active.cursor;
    if (!it || it->isFolder || !it->isRemote || ![[MGSpaces of:it.path] isQuick:it]) return;
    [MGFetched.shared bring:it asked:NO then:^(NSString *path, NSError *error) {
        if (!path || self.active.cursor != it) return;
        MGFetched.shared.shown = path;
        [QLPreviewPanel.sharedPreviewPanel reloadData];
    }];
}

- (void)view:(id)sender {
    MGItem *it = self.active.cursor;
    if (!it || it->isParent) return;
    if (it->isRemote) {
        if (!it->isFolder || ![[MGSpaces of:it.path] respondsToSelector:@selector(measure:cancelled:)]) [self look:it];
        else [self.active computeSizes];
        return;
    }
    if (it->isFolder && !it->isPackage) {
        NSString *path = it.path;
        __block NSString *text;
        [self toast:L(@"Reading the folder…")];
        MGBackground(^{ text = MGFolderSummary(path); }, ^{ MGShowText(self.window, path.lastPathComponent, text); });
    } else if ([MGLook shows:it]) [self showLook:it];
    else if ([MGEditor reads:it]) [self read:it];
    else [self togglePreviewPanel];
}

/// Text opens in our own window, with line numbers and colours. The same key closes it again.
- (void)read:(MGItem *)it {
    __weak typeof(self) me = self;
    if (![MGEditor closeReading:it.path]) [MGEditor open:it.path editing:NO failed:^(NSError *error) { [me togglePreviewPanel]; }];
}

- (void)quickLook:(id)sender {
    MGItem *it = self.active.cursor;
    if (it && it->isRemote) { if (!it->isParent) [self look:it]; return; }
    BOOL open = QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible;
    if (!open && it && !it->isParent && !it->isRemote && it->isFolder && !it->isPackage) { [self view:sender]; return; }
    if (!open && it && self.active.targets.count < 2 && [MGEditor reads:it]) { [self read:it]; return; }
    // The panel of macOS cannot jump well in films, knows no subtitles and no names, and waits for the cloud without a word.
    if (!open && [MGLook shows:it]) { [self showLook:it]; return; }
    [self togglePreviewPanel];
}

- (void)togglePreviewPanel {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (panel.visible) [panel orderOut:nil];
    else if (self.previewItems.count) [panel makeKeyAndOrderFront:nil];
}

/// A file from the list of a dialog; the panels stay as they are. nil closes it.
- (void)preview:(MGItem *)it {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanelExists || it ? QLPreviewPanel.sharedPreviewPanel : nil;
    BOOL again = self.previewed && panel.visible && [self.previewed isEqualToString:it.path];
    if (it && !again && it->isRemote) {
        [MGFetched.shared bring:it asked:YES then:^(NSString *path, NSError *error) { if (path) [self preview:[MGItem itemAtPath:path]]; else if (error) [self refuse:error]; }];
        return;
    }
    self.previewed = again ? nil : it.path;
    if (!self.previewed) { [panel orderOut:nil]; return; }
    [panel makeKeyAndOrderFront:nil];
    [panel reloadData];
}

- (NSArray<NSURL *> *)previewItems {
    if (self.previewed) return @[[NSURL fileURLWithPath:self.previewed]];
    MGItem *here = self.active.cursor;
    if (self.active.place.space || (here && here->isRemote)) return MGFetched.shared.shown ? @[[NSURL fileURLWithPath:MGFetched.shared.shown]] : @[];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *p in self.active.targetPaths) [urls addObject:[NSURL fileURLWithPath:p]];
    return urls;
}

- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel { return YES; }
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = self;
    panel.delegate = self;
    // Quick Look takes the key for itself and gives a picture out without its file. In a text it stays: there it copies what is marked.
    if (lookKeys) [NSEvent removeMonitor:lookKeys];
    __weak typeof(self) me = self;
    lookKeys = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:^NSEvent *(NSEvent *event) { return [me copiesFromLook:event] ? nil : event; }];
}
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel {
    panel.dataSource = nil;
    panel.delegate = nil;
    self.previewed = nil;
    if (lookKeys) [NSEvent removeMonitor:lookKeys];
    lookKeys = nil;
}

- (BOOL)copiesFromLook:(NSEvent *)event {
    NSEventModifierFlags all = NSEventModifierFlagCommand | NSEventModifierFlagShift | NSEventModifierFlagOption | NSEventModifierFlagControl;
    if ((event.modifierFlags & all) != NSEventModifierFlagCommand || ![event.charactersIgnoringModifiers isEqualToString:@"c"]) return NO;
    NSString *path = self.lookedAt;
    MGItem *it = path ? [MGItem itemAtPath:path] : nil;
    if (!it || !(it->isFolder || it->kind == MGKindImage || it->kind == MGKindVideo || it->kind == MGKindAudio || it->kind == MGKindArchive)) return NO;
    [self copy:nil];
    return YES;
}
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel { return self.previewItems.count; }
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)i {
    NSArray *items = self.previewItems;
    return i < (NSInteger)items.count ? items[i] : nil;
}

/// Arrow keys keep moving through the list while the preview is open.
- (BOOL)previewPanel:(QLPreviewPanel *)panel handleEvent:(NSEvent *)event {
    if (event.type != NSEventTypeKeyDown || self.previewItems.count > 1) return NO;
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    // N and B are the next file and the one before, as in the player.
    if (key == 'n' || key == 'b') {
        NSArray<MGItem *> *items = self.active.items;
        NSInteger by = key == 'n' ? 1 : -1, i = self.active.cursor ? (NSInteger)[items indexOfObjectIdenticalTo:self.active.cursor] : -1;
        for (i += by; i >= 0 && i < (NSInteger)items.count; i += by) if (!items[i]->isFolder && !items[i]->isParent) { [self.active point:items[i].path]; break; }
        return YES;
    }
    if (key != NSUpArrowFunctionKey && key != NSDownArrowFunctionKey) return NO;
    [self.window.firstResponder keyDown:event];
    return YES;
}

- (void)edit:(id)sender {
    MGItem *it = self.toolFile;
    if (!it || ![self allows:MGNeedWrite]) return;
    if (it->isRemote) { [self openAway:it editing:YES]; return; }
    __weak typeof(self) me = self;
    [MGEditor open:it.path editing:YES failed:^(NSError *error) { [me refuse:error]; }];
}

- (void)revealInFinder:(id)sender {
    NSMutableArray *urls = [NSMutableArray array];
    for (MGItem *it in self.localTargets) [urls addObject:[NSURL fileURLWithPath:it.path]];
    if (urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
}

- (void)metadata:(id)sender {
    MGItem *it = self.toolTargets.firstObject;
    if (!it) return;
    [self borrow:@[it] then:^(NSArray<MGItem *> *here, MGBlock done) {
    NSString *path = here[0].path;
    __block NSArray<NSArray<NSString *> *> *list;
    MGBackground(^{ list = [MGTools metadataOf:path]; done(); }, ^{
        NSMutableArray *rows = [NSMutableArray array];
        NSMutableString *text = [NSMutableString string];
        for (NSArray<NSString *> *pair in list) {
            NSTextField *value = MGNote(pair[1]);
            value.selectable = YES;
            value.textColor = NSColor.labelColor;
            value.font = [NSFont systemFontOfSize:NSFont.systemFontSize];
            value.accessibilityLabel = pair[0];
            [value.widthAnchor constraintGreaterThanOrEqualToConstant:320].active = YES;
            [rows addObject:@[MGLabel(pair[0], MGTheme.quiet), value]];
            [text appendFormat:@"%@: %@\n", pair[0], pair[1]];
        }
        __block __weak NSWindow *sheet;
        sheet = MGSheet(self.window, @"info.circle", path.lastPathComponent, MGForm(rows), NSMakeSize(520, 200), @[
            [MGButton title:L(@"Copy") run:^{ MGCopyText(text); }],
            [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
        [sheet makeFirstResponder:nil];   // or the first value would be selected
    });
    }];
}

#pragma mark Undo

/// The files that an action made, or that undoing it brought back.
static NSArray<NSString *> *Results(MGAction *action, BOOL undone) {
    NSMutableArray *paths = [NSMutableArray array];
    for (MGStep *s in action.steps) {
        NSString *path = !undone ? (s->kind == MGStepMoved || s->kind == MGStepCreated ? s->to : nil) : s->kind == MGStepCreated ? nil : s->from;
        if (path) [paths addObject:path];
    }
    return paths;
}

- (void)reloadShowing:(NSArray<NSString *> *)paths { [self.left reloadShowing:paths]; [self.right reloadShowing:paths]; }

- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict { [self startTransfer:paths to:folder move:move conflict:conflict done:nil]; }
- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict done:(void (^)(MGJob *))done {
    if (!paths.count) return;
    [self.queue add:[MGTransfer transfer:paths to:folder move:move conflict:conflict completion:^(MGJob *job) {
        [self.history record:job.action];   // also what a cancelled job did
        if (job.state == MGJobDone) { [self.left unmark:paths]; [self.right unmark:paths]; }
        [self reloadShowing:Results(job.action, NO)];
        if ([folder isEqualToString:self.foldedPanel.path]) [self.foldedPanel flashStrip];
        if (done) done(job);
    }]];
}

/// Deletions that are not over yet, and an Undo that came meanwhile. It belongs to them, not to what was done before.
static NSUInteger deleting;
static BOOL undoWaits;

- (void)performUndo:(BOOL)undo {
    static BOOL performing;
    if (performing) return;
    if (undo && deleting) { undoWaits = YES; return; }
    MGAction *action = [self.history takeForUndo:undo];
    if (!action) return;
    performing = YES;
    MGJob *job = [MGTransfer perform:action undo:undo completion:^(MGJob *j, MGAction *done, MGAction *failed) {
        performing = NO;
        [self.history finished:done failed:failed of:action undo:undo];
        [self reloadShowing:Results(done, undo)];
        if (j.state == MGJobFailed) [self refuse:MGError(j.detail)];
        else if (j.state == MGJobDone) [self toast:[NSString stringWithFormat:undo ? L(@"Undone: %@") : L(@"Done again: %@"), action.title]];
    }];
    // Usually over at once. Only work that takes time, on another disk, needs a line in the queue.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ if (!job.finished) [self.queue add:job]; });
}
- (void)undo:(id)sender { [self performUndo:YES]; }
- (void)redo:(id)sender { [self performUndo:NO]; }

/// Notes a file or folder that a command has just made. From any thread.
- (void)created:(NSString *)path title:(NSString *)title {
    if ([self deliver:path]) return;
    MGAction *action = [MGAction title:title];
    [action created:path];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.history record:action]; });
}

#pragma mark Copying and moving

/// Their names below each other, but no more than eight.
static NSString *Names(NSArray<NSString *> *paths) {
    NSString *names = [[[paths valueForKey:@"lastPathComponent"] subarrayWithRange:NSMakeRange(0, MIN(paths.count, 8u))] componentsJoinedByString:@"\n"];
    return paths.count > 8 ? [names stringByAppendingString:@"\n…"] : names;
}

/// What deleting folders of a network disk may mean; "" elsewhere.
static NSString *Beware(NSArray<NSString *> *paths) {
    for (NSString *p in paths) if ([MGFileOps mayBeElsewhere:p]) return [L(@"On a network disk, a link can look like a folder. Then the files that it leads to are gone, too.") stringByAppendingString:@"\n\n"];
    return @"";
}

/// So many are shown one by one before the question is only about "all of them".
enum { MostClashes = 200 };

- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move { [self transfer:paths to:folder move:move on:self.window done:nil]; }

- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move on:(NSWindow *)window done:(void (^)(MGJob *))done {
    if (!paths.count) return;
    // On one disk a folder only gets another name. Otherwise, what is in it is copied and then deleted there.
    struct stat from, to;
    NSString *beware = move ? Beware(paths) : @"";
    BOOL renamed = beware.length && !lstat(paths[0].fileSystemRepresentation, &from) && !stat(folder.fileSystemRepresentation, &to) && from.st_dev == to.st_dev && ![MGTransfer conflictsOf:paths in:folder].count;
    MGBlock go = ^{ [self trust:paths then:^{ [self transferNow:paths to:folder move:move on:window done:done]; }]; };
    if (!beware.length || renamed) { go(); return; }
    MGAsk(window, [NSString stringWithFormat:L(@"Move: %@?"), Describe(paths)], [beware stringByAppendingString:Names(paths)], @[L(@"Move"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) go(); else if (done) done(nil); });
}

- (void)transferNow:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move on:(NSWindow *)window done:(void (^)(MGJob *))done {
    void (^start)(MGConflict) = ^(MGConflict conflict) { [self startTransfer:paths to:folder move:move conflict:conflict done:done]; };
    MGBlock stop = ^{ if (done) done(nil); };
    __block NSArray<NSArray<MGItem *> *> *pairs;
    __block NSError *error;
    BOOL server = [MGCarry carries:paths to:folder];
    MGCloud *cloud = [MGClouds.shared cloudOf:folder];
    __block int64_t needed = 0;
    MGBackground(^{
        if (cloud.free >= 0 && cloud && !server && [MGClouds.shared cloudOf:paths[0]] != cloud) {
            CFAbsoluteTime late = CFAbsoluteTimeGetCurrent() + 2;   // only a hint, and not worth more
            for (NSString *path in paths) {
                MGItem *it = [MGItem itemAtPath:path];
                needed += !it ? 0 : it->isFolder ? MAX(0, [MGDirectory measure:path cancelled:^BOOL { return CFAbsoluteTimeGetCurrent() > late; }]) : it->size;
            }
        }
        if (server) { NSError *e; pairs = [MGCarry clashesOf:paths in:folder most:MostClashes + 1 error:&e]; error = e; return; }
        NSMutableArray *found = [NSMutableArray array];
        for (NSArray<NSString *> *clash in [MGTransfer clashesOf:paths in:folder most:MostClashes + 1]) {
            MGItem *new = [MGItem itemAtPath:clash[0]], *old = [MGItem itemAtPath:clash[1]];
            if (new && old) [found addObject:@[new, old]];
        }
        pairs = found;
    }, ^{
        if (!pairs) { if (!MGIsCancelled(error)) MGShowError(window, error); stop(); }
        else {
            MGBlock go = ^{ if (pairs.count) [self askAbout:pairs in:folder on:window then:start stop:stop]; else start(MGConflictKeepBoth); };
            if (!cloud || cloud.free < 0 || needed <= cloud.free) go();
            else MGAsk(window, [NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(needed), MGFormatBytes(cloud.free)], cloud.title, @[move ? L(@"Move") : L(@"Copy"), L(@"Cancel")], YES, ^(NSInteger i) { if (i) stop(); else go(); });
        }
    });
}

/// Each new file next to the one that is there, so that nobody has to guess which one is worth keeping.
- (void)askAbout:(NSArray<NSArray<MGItem *> *> *)pairs in:(NSString *)folder then:(void (^)(MGConflict))start { [self askAbout:pairs in:folder on:self.window then:start stop:nil]; }
- (void)askAbout:(NSArray<NSArray<MGItem *> *> *)pairs in:(NSString *)folder on:(NSWindow *)window then:(void (^)(MGConflict))start stop:(MGBlock)stop {
    NSMutableArray *rows = [NSMutableArray array];
    BOOL (^newer)(MGItem *, MGItem *) = ^BOOL(MGItem *it, MGItem *other) { return !it->isFolder && !other->isFolder && it->modified > other->modified; };
    BOOL more = pairs.count > MostClashes;
    if (more) pairs = [pairs subarrayWithRange:NSMakeRange(0, MostClashes)];
    NSString *below = [folder isEqualToString:@"/"] ? folder : [folder stringByAppendingString:@"/"];
    for (NSArray<MGItem *> *pair in pairs) {
        MGItem *new = pair[0], *old = pair[1];
        NSString *place = old.path;   // "Trip/photo.jpg" for one that is deeper
        NSString *(^facts)(MGItem *, MGItem *) = ^(MGItem *it, MGItem *other) {
            NSString *text = it->isFolder ? L(@"folder") : [NSString stringWithFormat:@"%@  %@", it.modifiedText, it.sizeText];
            if (newer(it, other)) return [text stringByAppendingFormat:@" · %@", L(@"newer")];
            BOOL same = it == old && !it->isFolder && !other->isFolder && it->modified == other->modified;
            return same ? [text stringByAppendingFormat:@" · %@", L(@"same date")] : text;
        };
        NSString *there = facts(old, new);
        if (new->isFolder && old->isFolder) there = [there stringByAppendingFormat:@" · %@", L(@"will be merged")];
        [rows addObject:@[[place hasPrefix:below] ? [place substringFromIndex:below.length] : new->name, facts(new, old), there]];
    }
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Arriving"), L(@"Already there")] widths:@[@190, @220, @280] checkable:NO];
    grid.icon = ^(NSInteger row) { return MGIconFor(pairs[row][0]); };
    grid.color = ^NSColor *(NSInteger row, NSUInteger column) { return column && newer(pairs[row][column - 1], pairs[row][2 - column]) ? [MGTheme.current ink:MGTheme.current.good] : nil; };
    grid.rows = rows;
    [grid fitRows];
    __block __weak NSWindow *sheet;
    NSButton *older = MGCheckbox(L(@"Replace only files that are older"), NO);
    MGServerSpace *server = [MGServerSpace at:folder] ?: [MGServerSpace at:pairs.firstObject[0].path];
    NSMutableArray<NSView *> *views = [@[grid, older, MGNote([MGServerSpace at:folder] ? L(@"A server has no Trash: what is replaced there cannot be brought back.") : L(@"Replaced files go to the Trash, and ⌘Z brings them back."))] mutableCopy];
    if (server && !server.server.exactDates) {
        older.enabled = NO;
        [views insertObject:MGNote(L(@"This server does not tell exact times, so nobody can say which file is older.")) atIndex:2];
    }
    if (more) [views insertObject:MGNote([NSString stringWithFormat:L(@"Only the first %@ are shown."), @(MostClashes)]) atIndex:1];
    MGButton *(^choice)(NSString *, MGConflict) = ^(NSString *title, MGConflict conflict) { return [MGButton title:title run:^{
        MGEndSheet(sheet);
        start(conflict == MGConflictReplace && older.state ? MGConflictReplaceOlder : conflict);
    }]; };
    sheet = MGSheet(window, @"doc.on.doc", [NSString stringWithFormat:L(@"Files that already exist: %@"), more ? [MGFormatCount(MostClashes) stringByAppendingString:@"+"] : MGFormatCount(pairs.count)],
        MGColumn(views), NSMakeSize(MIN(820, window.frame.size.width - 20), 0), @[
        choice(L(@"Keep both"), MGConflictKeepBoth), choice(L(@"Replace"), MGConflictReplace),
        choice(L(@"Skip these"), MGConflictSkip), [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); if (stop) stop(); }]]);
}

/// Also of two folders on a server.
static BOOL SameFolder(NSString *a, NSString *b) { return [a isEqualToString:b] || (![MGSpaces of:a] && ![MGSpaces of:b] && [MGFileOps isSameFile:a as:b]); }

- (void)sendToOther:(BOOL)move {
    MGPanel *from = self.active, *to = self.other;
    NSArray<NSString *> *paths = from.targetPaths;
    if (!paths.count) { [self toast:L(@"Select a file or folder first.")]; return; }
    if (to.place.found) { [self toast:L(@"The other panel shows search results, not a folder.")]; return; }
    if (![self allows:MGNeedWrite in:to] || (move && ![self allows:MGNeedMove])) return;
    if (from.place.space && ![MGSpaces canCopy:from.path]) {
        if (to.place.server) [self toast:L(@"Copy through a local folder.")];
        else [self copyFromPhone:from.targets to:to.path move:move];
        return;
    }
    if (!from.place.found && !from.place.flat && SameFolder(from.path, to.path)) {
        if (move) [self toast:L(@"Both panels show the same folder.")];
        else [self startTransfer:paths to:to.path move:NO conflict:MGConflictKeepBoth];   // "photo (1).jpg"
        return;
    }
    [self transfer:paths to:to.path move:move];
}

- (void)copyToOther:(id)sender { [self sendToOther:NO]; }
- (void)moveToOther:(id)sender { [self sendToOther:YES]; }

- (void)duplicate:(id)sender {
    NSArray *paths = [self.toolTargets valueForKey:@"path"];
    if (!paths.count) return;
    // Files of a search come from many folders, and each copy belongs next to its original.
    NSMutableDictionary<NSString *, NSMutableArray *> *folders = [NSMutableDictionary dictionary];
    for (NSString *path in paths) {
        NSString *folder = path.stringByDeletingLastPathComponent;
        [folders[folder] = folders[folder] ?: [NSMutableArray array] addObject:path];
    }
    for (NSString *folder in folders) [self startTransfer:folders[folder] to:folder move:NO conflict:MGConflictKeepBoth];
}

#pragma mark Clipboard

/// The file that Quick Look shows in front. nil when it is one that was only fetched for a look.
- (NSString *)lookedAt {
    if (!QLPreviewPanel.sharedPreviewPanelExists) return nil;
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (!panel.visible || !panel.keyWindow || panel.dataSource != self) return nil;
    NSString *path = panel.currentPreviewItem.previewItemURL.path;
    return [path isEqualToString:MGFetched.shared.shown] ? nil : path;
}

- (void)copy:(id)sender {
    // With a few files chosen it is the one in sight, not all of them.
    MGItem *seen = self.lookedAt ? [MGItem itemAtPath:self.lookedAt] : nil;
    NSArray<MGItem *> *items = seen ? @[seen] : self.toolTargets;
    if (!items.count) return;
    NSMutableArray *urls = [NSMutableArray array];
    for (MGItem *it in items) {
        if (!it->isRemote) { [urls addObject:[NSURL fileURLWithPath:it.path]]; continue; }
        NSPasteboardItem *p = [NSPasteboardItem new];
        [p setString:it.path forType:MGServerPaths];
        [p setString:[(id)[MGSpaces of:it.path] addressOf:it.path] forType:NSPasteboardTypeString];
        [urls addObject:p];
    }
    cutChange = -1;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:urls];
    [self toast:[NSString stringWithFormat:L(@"Copied: %@"), Describe([items valueForKey:@"path"])]];
}

/// The only chosen file, or the one in sight, when it is a picture.
- (MGItem *)pictureToCopy {
    NSString *seen = self.lookedAt;
    NSArray<MGItem *> *targets = seen ? nil : self.active.targets;
    MGItem *it = seen ? [MGItem itemAtPath:seen] : targets.count == 1 ? targets[0] : nil;
    return it && !it->isFolder && it->kind == MGKindImage ? it : nil;
}

- (void)share:(BOOL)mail {
    NSArray<MGItem *> *items = self.active.targets;
    if (!items.count) return;
    NSRect at;
    NSView *view = [self.active markAt:&at];
    __weak MGMain *me = self;
    [MGSharing share:items mail:mail at:view rect:at say:^(NSString *text) { [me toast:text]; }];
}
- (void)shareFiles:(id)sender { [self share:NO]; }

- (void)copyImage:(id)sender {
    MGItem *it = self.pictureToCopy;
    if (!it || ![self allows:MGNeedCopy]) return;
    [self borrow:@[it] then:^(NSArray<MGItem *> *here, MGBlock done) {
        [self toast:L(@"Opening…") symbol:@"photo" color:MGTheme.current.accent busy:YES];
        [MGSharing copyPicture:here[0].path say:^(NSString *text) { if (text) [self toast:text]; else [self hideToast]; MGBackground(done, nil); }];
    }];
}

- (void)cut:(id)sender {
    if (![self allows:MGNeedDelete] || !self.active.targets.count) return;
    [self copy:sender];
    cutChange = NSPasteboard.generalPasteboard.changeCount;
    [self toast:L(@"Cut. Paste moves the files.")];
}

- (void)pasteMoving:(BOOL)move {
    if (![self allows:MGNeedWrite]) return;
    NSArray<NSString *> *paths = MGPathsOn(NSPasteboard.generalPasteboard);
    if (!paths.count) { [self toast:L(@"There are no files on the clipboard.")]; return; }
    if (self.active.place.found) return;
    NSString *folder = self.active.path;
    BOOL same = SameFolder(paths[0].stringByDeletingLastPathComponent, folder);
    if (same && move) return;
    if (same) [self startTransfer:paths to:folder move:NO conflict:MGConflictKeepBoth];
    else [self transfer:paths to:folder move:move];
}

- (void)paste:(id)sender {
    BOOL move = cutChange == NSPasteboard.generalPasteboard.changeCount;
    cutChange = -1;
    [self pasteMoving:move];
}
- (void)pasteMove:(id)sender { [self pasteMoving:YES]; }

- (void)copyPath:(id)sender {
    NSArray<NSString *> *paths = self.active.targetPaths;
    if (!paths.count) paths = @[self.active.path];
    MGArchiveSpace *archive = [MGArchiveSpace at:self.active.path];
    MGServerSpace *server = self.active.place.server;
    if (server || archive) {
        NSMutableArray *addresses = [NSMutableArray array];
        for (NSString *path in paths) [addresses addObject:archive ? [MGArchiveSpace plain:path] : [server addressOf:path]];
        paths = addresses;
    }
    MGCopyText([paths componentsJoinedByString:@"\n"]);
    [self toast:L(@"Path copied.")];
}

#pragma mark Creating, renaming, deleting

- (void)create:(NSString *)title value:(NSString *)value make:(BOOL (^)(NSString *path, NSError **error))make {
    if (![self allows:MGNeedWrite] || self.active.place.found) return;
    MGPanel *panel = self.active;
    NSString *folder = panel.path;
    MGServerSpace *server = panel.place.server;
    NSMutableSet *names = [NSMutableSet set];
    for (MGItem *it in server ? panel.items : nil) [names addObject:it->name];
    value = [MGFileOps freePathFor:[folder stringByAppendingPathComponent:value] like:@"" taken:^BOOL(NSString *p) { return server ? [names containsObject:p.lastPathComponent] : [MGFileOps exists:p]; }].lastPathComponent;
    MGPrompt(self.window, title, server ? [server addressOf:folder] : folder, value, L(@"Create"), NO, ^(NSString *name) {
        NSError *error = [MGFileOps validateName:name];
        NSString *path = [folder stringByAppendingPathComponent:name];
        MGBlock made = ^{
            [self created:path title:[NSString stringWithFormat:@"%@: %@", title, name]];
            [panel reloadSelecting:name];
            [(panel == self.left ? self.right : self.left) reload];
        };
        if (server && !error) { [self ask:^BOOL(NSError **e) { return make(path, e); } then:made]; return; }
        if (!error) make(path, &error);
        if (error) { [self refuse:error]; return; }
        made();
    });
}

/// Something a server is asked for, away from the window.
- (void)ask:(BOOL (^)(NSError **error))work then:(MGBlock)done {
    __block NSError *error;
    __block BOOL good;
    MGBackground(^{ NSError *e; good = work(&e); error = e; }, ^{ if (good) done(); else { if (!MGIsCancelled(error)) [self refuse:error]; [self reloadBoth]; } });
}

- (void)newFile:(id)sender {
    [self create:L(@"New file") value:[L(@"New file") stringByAppendingString:@".txt"] make:^BOOL(NSString *path, NSError **error) {
        MGServerSpace *server = [MGServerSpace at:path];
        if (server) return [server makeFile:path error:error];
        return [MGFileOps createEmptyFile:path error:error] && (([MGEditor open:path editing:YES failed:nil]), YES);
    }];
}

- (void)newFolder:(id)sender {
    [self create:L(@"New folder") value:L(@"New folder") make:^BOOL(NSString *path, NSError **error) {
        MGServerSpace *server = [MGServerSpace at:path];
        if (server) return [server makeFolder:path error:error];
        return [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:error];
    }];
}

- (void)rename:(id)sender {
    if (![self allows:MGNeedWrite]) return;
    NSArray<MGItem *> *targets = self.toolTargets;
    if (!targets) return;
    if (targets.count > 1) { [NSApp sendAction:@selector(multiRename:) to:self from:nil]; return; }
    MGItem *it = targets[0];
    MGPanel *panel = self.active;
    MGPrompt(self.window, L(@"Rename"), it->name, it->name, L(@"Rename"), NO, ^(NSString *name) {
        if ([name isEqualToString:it->name]) return;
        NSError *error = [MGFileOps validateName:name];
        NSString *path = [it->directory stringByAppendingPathComponent:name];
        MGBlock renamed = ^{
            MGAction *action = [MGAction title:[NSString stringWithFormat:@"%@: %@", L(@"Rename"), it->name]];
            [action moved:it.path to:path];
            [self.history record:action];
            [panel reloadSelecting:name];
            [(panel == self.left ? self.right : self.left) reload];
        };
        MGServerSpace *server = [MGServerSpace at:path];
        if (server && !error) { [self ask:^BOOL(NSError **e) { return [server rename:it.path to:path error:e]; } then:renamed]; return; }
        if (!error) [MGFileOps rename:it.path to:path error:&error];
        if (error) { [self refuse:error]; return; }
        renamed();
    });
}

/// Many network disks and sticks have no Trash. Nothing is gone before the user has said so.
- (void)offerWithoutTrash:(NSArray<NSString *> *)paths {
    MGAsk(self.window, [NSString stringWithFormat:L(@"Delete permanently: %@?"), Describe(paths)],
          [NSString stringWithFormat:@"%@ %@\n\n%@%@", L(@"This disk has no Trash."), L(@"This cannot be undone."), Beware(paths), Names(paths)],
          @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) [self remove:paths permanently:YES]; });
}

- (void)remove:(NSArray<NSString *> *)paths permanently:(BOOL)permanently {
    __block NSError *error;
    __block NSArray<NSString *> *left;
    MGAction *action = [MGAction title:[NSString stringWithFormat:@"%@: %@", L(@"Move to Trash"), Describe(paths)]];
    deleting++;
    MGBackground(^{ NSError *e; left = [MGFileOps remove:paths permanently:permanently action:action error:&e]; error = e; }, ^{
        for (NSString *p in paths) [MGDirectory invalidateSizeOf:p];
        [self.history record:action];
        [self reloadBoth];
        if (error) [self refuse:error];
        else if (left.count) [self offerWithoutTrash:left];
        else [self toast:[NSString stringWithFormat:permanently ? L(@"Deleted: %@") : L(@"Moved to Trash: %@"), Describe(paths)]];
        if (--deleting || !undoWaits) return;
        undoWaits = NO;
        if (!permanently) [self performUndo:YES];
    });
}

- (void)deletePaths:(NSArray<NSString *> *)paths permanently:(BOOL)permanently {
    if (!paths.count) return;
    BOOL asks = permanently || [NSUserDefaults.standardUserDefaults boolForKey:@"confirmDelete"];
    MGBlock start = ^{ [self beforeDeleting:paths asked:asks then:^{ [self remove:paths permanently:permanently]; }]; };
    if (!asks) { start(); return; }
    NSString *names = [[self cloudWarning:paths] stringByAppendingString:Names(paths)];
    if (permanently) names = [NSString stringWithFormat:@"%@%@\n\n%@", Beware(paths), names, L(@"This cannot be undone.")];
    MGAsk(self.window, [NSString stringWithFormat:permanently ? L(@"Delete permanently: %@?") : L(@"Move to Trash: %@?"), Describe(paths)], names,
          @[permanently ? L(@"Delete") : L(@"Move to Trash"), L(@"Cancel")], permanently, ^(NSInteger i) { if (!i) start(); });
}

- (void)deleteTargets:(BOOL)permanently {
    if (![self allows:MGNeedDelete]) return;
    NSArray<MGItem *> *items = self.toolTargets;
    if (!items.count) return;
    if (items[0]->isRemote) [self deleteOnServer:items]; else [self deletePaths:[items valueForKey:@"path"] permanently:permanently];
}
- (void)deleteOnServer:(NSArray<MGItem *> *)items {
    NSArray<NSString *> *paths = [items valueForKey:@"path"];
    MGAsk(self.window, [NSString stringWithFormat:L(@"Delete permanently: %@?"), Describe(paths)],
          [NSString stringWithFormat:@"%@ %@\n\n%@", L(@"A server has no Trash."), L(@"This cannot be undone."), Names(paths)],
          @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) [self.queue add:[MGCarry remove:items completion:^(MGJob *job) { [self reloadBoth]; }]]; });
}
- (void)moveToTrash:(id)sender { [self deleteTargets:NO]; }
- (void)deleteForever:(id)sender { [self deleteTargets:YES]; }

- (void)setTag:(NSMenuItem *)sender {
    NSError *error;
    for (MGItem *it in self.localTargets)
        if (![[NSURL fileURLWithPath:it.path] setResourceValue:@(sender.tag) forKey:NSURLLabelNumberKey error:&error]) break;
    [self refuse:error];
    [self reloadBoth];
}

#pragma mark Archives, parts, encryption

/// What is made from a file goes to the other panel, like a copy. Next to the file when that panel shows no folder.
- (NSString *)resultFolder:(MGItem *)it { return [self writableFor:self.other.place.found ? it->directory : self.other.path]; }

- (void)splitFile:(id)sender {
    MGItem *it = self.toolFile;
    if (!it) return;
    NSString *folder = [self deskFor:[self resultFolder:it]];
    MGPrompt(self.window, L(@"Split file"), L(@"Size of one part in MB:"), @"10", L(@"Split"), NO, ^(NSString *value) {
        double mb = [value stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
        if (mb <= 0 || mb > 1e6) { [self toast:L(@"Enter a number of megabytes.")]; return; }
        [self borrow:@[it] then:^(NSArray<MGItem *> *here, MGBlock done) { [self run:L(@"Splitting…") work:^NSString *(NSError **error) {
            NSUInteger n = [MGTools split:here[0].path into:folder partSize:(int64_t)(mb * 1048576) error:error];
            done();
            [self deliver:folder];
            return n ? [NSString stringWithFormat:L(@"Parts created: %lu"), n] : nil;
        }]; }];
    });
}

- (void)joinFiles:(id)sender {
    MGItem *it = self.toolFile;
    if (!it) return;
    // Its other parts are next to it: the same name with other digits at the end.
    NSMutableArray<MGItem *> *parts = [NSMutableArray arrayWithObject:it];
    if (it->isRemote) for (MGItem *other in self.active.items) if (other != it && !other->isFolder && [other->name.stringByDeletingPathExtension isEqualToString:it->name.stringByDeletingPathExtension] && other->name.pathExtension.integerValue) [parts addObject:other];
    NSString *target = [MGFileOps freePathFor:[[self deskFor:[self resultFolder:it]] stringByAppendingPathComponent:it->name.stringByDeletingPathExtension]];
    [self borrow:parts then:^(NSArray<MGItem *> *here, MGBlock done) { [self run:L(@"Joining…") work:^NSString *(NSError **error) {
        NSUInteger n = [MGTools join:here[0].path to:target error:error];
        done();
        [self deliver:target];
        return n ? [NSString stringWithFormat:L(@"Joined %lu parts: %@"), n, target.lastPathComponent] : nil;
    }]; }];
}

- (void)encrypt:(id)sender {
    MGItem *it = self.toolFile;
    if (!it) return;
    NSString *target = [MGFileOps freePathFor:[[self deskFor:it->directory] stringByAppendingPathComponent:[it->name stringByAppendingString:@".mgenc"]]];
    MGPrompt(self.window, L(@"Encrypt with AES-256"), L(@"Password. There is no way to recover it."), nil, L(@"Continue"), YES, ^(NSString *password) {
        MGPrompt(self.window, L(@"Repeat the password"), it->name, nil, L(@"Encrypt"), YES, ^(NSString *again) {
            if (![again isEqualToString:password]) { [self toast:L(@"The passwords differ.")]; return; }
            [self borrow:@[it] then:^(NSArray<MGItem *> *here, MGBlock done) { [self run:L(@"Encrypting…") work:^NSString *(NSError **error) {
                BOOL good = [MGTools encrypt:here[0].path to:target password:password error:error];
                done();
                [self deliver:target];
                return good ? [NSString stringWithFormat:L(@"Encrypted: %@. The original stays."), target.lastPathComponent] : nil;
            }]; }];
        });
    });
}

- (void)decrypt:(id)sender {
    MGItem *it = self.toolFile;
    if (!it) return;
    if (![@[@"MGENC", @"NCENC"] containsObject:it->extension]) { [self toast:L(@"Select an .mgenc file.")]; return; }
    NSString *target = [MGFileOps freePathFor:[[self deskFor:it->directory] stringByAppendingPathComponent:it->name.stringByDeletingPathExtension]];
    MGPrompt(self.window, L(@"Decrypt"), it->name, nil, L(@"Decrypt"), YES, ^(NSString *password) {
        [self borrow:@[it] then:^(NSArray<MGItem *> *here, MGBlock done) { [self run:L(@"Decrypting…") work:^NSString *(NSError **error) {
            BOOL good = [MGTools decrypt:here[0].path to:target password:password error:error];
            done();
            [self deliver:target];
            return good ? [NSString stringWithFormat:L(@"Decrypted: %@"), target.lastPathComponent] : nil;
        }]; }];
    });
}

#pragma mark Checksums and lists

- (void)checksums:(id)sender {
    NSArray<MGItem *> *targets = self.toolTargets;
    if (!targets) return;
    NSMutableArray<MGItem *> *files = [NSMutableArray array];
    for (MGItem *it in targets) if (!it->isFolder) [files addObject:it];
    if (!files.count) { [self toast:L(@"Select files, not folders.")]; return; }
    [self borrow:files then:^(NSArray<MGItem *> *here, MGBlock done) {
    [self toast:L(@"Calculating…") symbol:@"number" color:MGTheme.current.accent busy:YES];
    NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
    MGBackground(^{
        for (NSUInteger i = 0; i < here.count; i++) {
            MGItem *it = files[i];
            NSString *md5;
            NSError *error;
            NSString *sha = [MGTools sha256:here[i].path md5:&md5 error:&error];
            [rows addObject:sha ? @[it->name, sha, md5] : @[it->name, error.localizedDescription ?: @""]];
        }
        done();
    }, ^{ [self hideToast]; [self showSums:rows of:files]; });
    }];
}

/// A sum pasted from a web page says at once whether the file is right, and with many files which one it belongs to.
- (void)showSums:(NSArray<NSArray<NSString *> *> *)rows of:(NSArray<MGItem *> *)files {
    BOOL one = rows.count == 1;
    NSMutableString *text = [NSMutableString string];
    for (NSArray *row in rows) if (row.count > 2) [text appendString:one ? row[1] : [NSString stringWithFormat:@"%@  %@\n", row[1], row[0]]];
    if (one && rows[0].count < 3) { MGAlert(self.window, rows[0][0], rows[0][1]); return; }
    NSFont *mono = [NSFont monospacedSystemFontOfSize:12 weight:NSFontWeightRegular];
    NSTextField *expected = MGField(@"", nil, 300), *verdict = MGLabel(@" ", nil);
    expected.font = mono;
    expected.accessibilityLabel = L(@"Paste a checksum to compare:");
    MGGrid *grid;
    NSMutableArray *views = [NSMutableArray array];
    if (one) for (int i = 1; i < 3; i++) {
        NSTextField *sum = MGNote(rows[0][i]);
        sum.selectable = YES;
        sum.font = mono;
        sum.textColor = NSColor.labelColor;
        [views addObjectsFromArray:@[MGLabel(i == 1 ? @"SHA-256" : @"MD5", MGTheme.quiet), sum]];
    } else {
        grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), @"SHA-256", @"MD5"] widths:@[@180, @300, @240] checkable:NO];
        grid.icon = ^(NSInteger row) { return MGIconFor(files[row]); };
        grid.rows = rows;
        [views addObject:grid];
    }
    [views addObjectsFromArray:@[MGLabel(L(@"Paste a checksum to compare:"), nil), expected, verdict]];
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    watcher.changed = ^{
        NSString *typed = [expected.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
        NSUInteger found = [rows indexOfObjectPassingTest:^BOOL(NSArray *row, NSUInteger i, BOOL *stop) { return row.count > 2 && ([row[1] isEqualToString:typed] || [row[2] isEqualToString:typed]); }];
        BOOL fits = found != NSNotFound;
        verdict.stringValue = !typed.length ? @" " : !fits ? L(@"The checksums differ.") : one ? L(@"The checksums match.") : [NSString stringWithFormat:@"%@ %@", L(@"The checksums match."), rows[found][0]];
        verdict.textColor = [MGTheme.current ink:fits ? MGTheme.current.good : MGTheme.current.bad];
        if (fits && grid) { [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:found] byExtendingSelection:NO]; [grid.table scrollRowToVisible:found]; }
    };
    expected.delegate = watcher;
    __block __weak NSWindow *sheet;
    sheet = MGSheet(self.window, @"number", one ? rows[0][0] : L(@"Checksums"), MGColumn(views), one ? NSMakeSize(560, 240) : NSMakeSize(780, 420), @[
        [MGButton title:L(@"Copy") run:^{ (void)watcher; MGCopyText(text); }],
        [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
    [sheet makeFirstResponder:expected];
}

- (void)createManifest:(id)sender {
    if (![self allows:MGNeedCopy] || self.active.place.found) return;
    NSString *folder = self.active.path, *target = [MGFileOps freePathFor:[[self deskFor:folder] stringByAppendingPathComponent:@"checksums.sha256"]];
    [self borrowFolder:self.active then:^(NSString *here, MGBlock done) { [self run:L(@"Calculating…") work:^NSString *(NSError **error) {
        NSInteger n = [MGTools createManifest:target forFolder:here error:error];
        done();
        [self deliver:target];
        return n < 0 ? nil : [NSString stringWithFormat:L(@"%@, files: %ld"), target.lastPathComponent, (long)n];
    }]; }];
}

- (void)verifyManifest:(id)sender {
    MGItem *it = self.toolFile;
    if (!it) return;
    [self borrowFolder:it->isRemote && !self.active.place.found ? self.active : nil then:^(NSString *folder, MGBlock done) {
    NSString *path = folder ? [folder stringByAppendingPathComponent:it->name] : it.path;
    __block NSUInteger ok;
    __block NSArray<NSString *> *changed, *gone;
    __block NSError *error;
    __block BOOL read;
    [self toast:L(@"Checking…")];
    MGBackground(^{
        NSError *e;
        NSArray *a, *b;
        read = [MGTools verifyManifest:path ok:&ok failed:&a missing:&b error:&e];
        done();
        error = e; changed = a; gone = b;
    }, ^{
        if (!read) { [self refuse:error]; return; }
        [self hideToast];
        NSString *counts = [NSString stringWithFormat:L(@"Correct: %lu\nChanged: %lu\nMissing: %lu"), ok, changed.count, gone.count];
        if (!changed.count && !gone.count) { MGAlert(self.window, L(@"All files are intact."), counts); return; }
        // Which files they are matters more than how many.
        NSMutableArray *rows = [NSMutableArray array];
        for (NSString *name in changed) [rows addObject:@[name, L(@"changed|file")]];
        for (NSString *name in gone) [rows addObject:@[name, L(@"missing|file")]];
        MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Reason")] widths:@[@340, @120] checkable:NO];
        grid.icon = ^(NSInteger row) { return MGSymbol(row < (NSInteger)changed.count ? @"exclamationmark.triangle" : @"questionmark.circle", nil); };
        grid.rows = rows;
        __block __weak NSWindow *sheet;
        sheet = MGSheet(self.window, @"checkmark.seal", L(@"Some files differ."), MGColumn(@[MGNote([counts stringByReplacingOccurrencesOfString:@"\n" withString:@"   "]), grid]), NSMakeSize(520, 340), @[
            [MGButton title:L(@"Copy") run:^{ MGCopyText([[rows valueForKey:@"firstObject"] componentsJoinedByString:@"\n"]); }],
            [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
    });
    }];
}

- (void)exportList:(id)sender {
    NSArray<MGItem *> *items = self.active.targets.count > 1 ? self.active.targets : self.active.items;
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSPopUpButton *format = [NSPopUpButton new];
    [format addItemsWithTitles:@[@"csv", @"md", @"txt"]];
    panel.nameFieldStringValue = [NSString stringWithFormat:L(@"%@ - files"), self.active.path.lastPathComponent];
    format.frame = NSMakeRect(0, 0, 100, 30);
    panel.accessoryView = format;
    panel.directoryURL = self.active.place.isLocalFolder ? [NSURL fileURLWithPath:self.active.path] : nil;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        NSString *type = format.titleOfSelectedItem, *path = panel.URL.path;
        // Adding the extension could name a file the save panel has not asked about.
        if (![path.pathExtension.lowercaseString isEqualToString:type]) path = [MGFileOps freePathFor:[path stringByAppendingPathExtension:type]];
        NSError *error;
        [[MGTools export:items format:type] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error];
        if (error) [self refuse:error]; else [self toast:[NSString stringWithFormat:L(@"Saved: %@"), path.lastPathComponent]];
        [self reloadBoth];
    }];
}

#pragma mark Selecting and comparing

- (void)selectPattern:(id)sender {
    MGPrompt(self.window, L(@"Select by pattern"), L(@"Examples: *.jpg   photo?.png   >10MB   <50KB"), @"*.*", L(@"Select"), NO, ^(NSString *pattern) {
        [self.active markWhere:^BOOL(MGItem *it) { return it->marked || [MGTools item:it matches:pattern]; }];
    });
}
- (void)deselectPattern:(id)sender {
    MGPrompt(self.window, L(@"Deselect by pattern"), L(@"Examples: *.jpg   photo?.png   >10MB   <50KB"), @"*.*", L(@"Deselect"), NO, ^(NSString *pattern) {
        NSSet *chosen = [NSSet setWithArray:self.active.targets];
        [self.active markWhere:^BOOL(MGItem *it) { return [chosen containsObject:it] && ![MGTools item:it matches:pattern]; }];
    });
}

- (void)invertSelection:(id)sender {
    NSSet *chosen = [NSSet setWithArray:self.active.targets];
    [self.active markWhere:^BOOL(MGItem *it) { return ![chosen containsObject:it]; }];
}

- (void)toggleFlat:(id)sender { [self.active toggleFlat]; }

- (void)comparePanels:(id)sender {
    [self unfold];
    if ((self.left.place.isSpread && !self.left.place.found) || (self.right.place.isSpread && !self.right.place.found)) { [self toast:L(@"Turn off the list of all files first.")]; return; }
    NSArray<MGItem *> *left = self.left.items, *right = self.right.items;
    BOOL shown = NO;
    for (NSArray *list in @[left, right]) for (MGItem *it in list) { shown |= it->compare != MGCompareNone; it->compare = MGCompareNone; }
    if (shown) [self toast:L(@"Comparison off.")];
    else {
        NSUInteger onlyLeft, onlyRight, different;
        [MGDirectory compare:left with:right uniqueLeft:&onlyLeft uniqueRight:&onlyRight different:&different];
        // Nobody has looked into the folders that are on both sides.
        NSUInteger shared = 0;
        for (MGItem *it in left) shared += it->isFolder && !it->isParent && it->compare == MGCompareNone;
        NSMutableArray<NSString *> *said = [NSMutableArray array];
        if (onlyLeft + onlyRight + different) [said addObject:[NSString stringWithFormat:L(@"Only left: %lu · only right: %lu (green) · different: %lu (blue is newer)"), onlyLeft, onlyRight, different]];
        else if (!shared) [said addObject:L(@"Both panels hold the same files.")];
        if (shared) [said addObject:[NSString stringWithFormat:L(@"What is inside the folders on both sides (%lu) was not compared. Synchronizing does that."), shared]];
        [self toast:[said componentsJoinedByString:@"\n"]];
        [self compareContents];
    }
    [self.left redraw];
    [self.right redraw];
}

/// Files of a version have no dates of their own, and an archive keeps sums of its files, so what is in them counts. This takes a moment longer.
- (void)compareContents {
    MGPanel *here = self.left, *there = self.right;
    id<MGSpace> (^telling)(NSString *) = ^id<MGSpace>(NSString *path) { id<MGSpace> s = [MGSpaces of:path]; return [s respondsToSelector:@selector(item:like:cancelled:)] ? s : nil; };
    id<MGSpace> one = telling(here.path), two = telling(there.path);
    if (!one && !two) return;
    BOOL archives = [MGArchiveSpace at:here.path] && [MGArchiveSpace at:there.path], versions = [MGGitSpace at:here.path] && [MGGitSpace at:there.path], poor = NO;
    for (MGPanel *p in @[here, there]) { MGArchive *a = [MGArchiveSpace at:p.path].archive; poor |= a && !a.hasSums; }
    if (!one) { MGPanel *p = here; here = there; there = p; one = two; two = nil; }
    NSArray<MGItem *> *items = here.items, *others = there.items;
    NSMutableDictionary<NSString *, MGItem *> *twins = [NSMutableDictionary dictionary];
    for (MGItem *it in others) if (!it->isFolder) twins[MGNameKey(it->name)] = it;
    NSMutableArray<NSArray<MGItem *> *> *pairs = [NSMutableArray array];
    for (MGItem *it in items) { MGItem *twin = it->isFolder ? nil : twins[MGNameKey(it->name)]; if (twin) [pairs addObject:@[it, twin]]; }
    if (!pairs.count) return;
    [self toast:L(@"Comparing the content…") symbol:@"rectangle.split.2x1" color:MGTheme.current.accent busy:YES];
    __weak MGPanel *a = here, *b = there;
    BOOL (^gone)(void) = ^BOOL { return a.items != items || b.items != others; };
    __block _Atomic(BOOL) stop = NO;
    NSMutableData *found = [NSMutableData dataWithLength:pairs.count];
    MGLikeness *likeness = found.mutableBytes;
    NSTimer *watch = [NSTimer scheduledTimerWithTimeInterval:0.2 repeats:YES block:^(NSTimer *t) { if (gone()) stop = YES; }];
    MGBackground(^{
        dispatch_apply(pairs.count, DISPATCH_APPLY_AUTO, ^(size_t i) {
            MGItem *x = pairs[i][0], *y = pairs[i][1];
            (void)found;
            likeness[i] = versions ? [x->handle isEqual:y->handle] ? MGLikeSame : MGLikeDifferent : archives ? [MGArchiveSpace item:x as:y] : y->isRemote ? MGLikeUnknown : [one item:x like:y.path cancelled:^BOOL { return stop; }];
        });
    }, ^{
        [watch invalidate];
        [self hideToast];
        if (gone()) return;
        NSUInteger different = 0, ends = 0, unknown = 0, onlyLeft = 0, onlyRight = 0;
        for (NSUInteger i = 0; i < pairs.count; i++) {
            MGLikeness l = likeness[i];
            different += l == MGLikeDifferent; ends += l == MGLikeLineEnds; unknown += l == MGLikeUnknown;
            for (MGItem *it in pairs[i]) it->compare = l == MGLikeDifferent ? MGCompareDifferent : MGCompareNone;
        }
        for (MGItem *it in self.left.items) onlyLeft += it->compare == MGCompareUnique;
        for (MGItem *it in self.right.items) onlyRight += it->compare == MGCompareUnique;
        NSMutableArray<NSString *> *said = [NSMutableArray array];
        if (onlyLeft + onlyRight + different) [said addObject:[NSString stringWithFormat:L(@"Only left: %lu · only right: %lu (green) · different content: %lu"), onlyLeft, onlyRight, different]];
        else [said addObject:L(@"The files have the same content.")];
        if (ends) [said addObject:[NSString stringWithFormat:L(@"Same text, other line ends: %lu"), ends]];
        if (unknown) [said addObject:[NSString stringWithFormat:L(@"Could not be read: %lu"), unknown]];
        if (poor) [said addObject:L(@"Only sizes and times were compared, not the contents.")];
        [self toast:[said componentsJoinedByString:@"\n"]];
        [here redraw];
        [there redraw];
    });
}

- (void)diffFiles:(id)sender {
    MGItem *l = self.left.cursor, *r = self.right.cursor;
    if (![self allows:MGNeedCopy in:self.left] || ![self allows:MGNeedCopy in:self.right]) return;
    if (!l || !r || l->isFolder || r->isFolder) { [self toast:L(@"Select a file in each panel.")]; return; }
    // Of files on a server the window tells the address, not the copy that is read.
    NSString *left = l->isRemote ? [(id)[MGSpaces of:l.path] addressOf:l.path] : l.path, *right = r->isRemote ? [(id)[MGSpaces of:r.path] addressOf:r.path] : r.path;
    [self borrow:@[l] then:^(NSArray<MGItem *> *one, MGBlock done) { [self borrow:@[r] then:^(NSArray<MGItem *> *two, MGBlock doneToo) {
    __block NSError *error;
    __block MGDiff *diff;
    MGBackground(^{ NSError *e; diff = [MGDiff from:one[0].path to:two[0].path error:&e]; error = e; done(); doneToo(); }, ^{
        if (error) [self refuse:error];
        else if (!diff) [self toast:L(@"The files are identical.")];
        else [self showDiff:diff from:left to:right];
    });
    }]; }];
}

- (void)showDiff:(MGDiff *)diff from:(NSString *)left to:(NSString *)right {
    MGDiffView *view = [MGDiffView new];
    view.sideBySide = YES;
    [view show:diff file:right.lastPathComponent];
    MGDiffStrip *strip = [MGDiffStrip new];
    strip.view = view;
    view.moved = ^{ strip.needsDisplay = YES; };
    [strip setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [view setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [view.heightAnchor constraintGreaterThanOrEqualToConstant:260].active = YES;
    NSStackView *names = MGRow(@[[MGPathLabel path:left prefix:@"◀  "], [MGPathLabel path:right prefix:@"▶  "]]), *text = MGRow(@[view, strip]);
    names.distribution = NSStackViewDistributionFillEqually;
    text.spacing = 4;
    text.alignment = NSLayoutAttributeHeight;
    NSString *count = [NSString stringWithFormat:L(@"Lines that differ: %lu"), diff.different];
    if (diff.isCut) count = [NSString stringWithFormat:@"%@   %@", count, L(@"The files are long, so only their beginning is compared.")];
    __block __weak NSWindow *sheet;
    sheet = MGSheet(self.window, @"doc.text.magnifyingglass", [NSString stringWithFormat:@"%@ ↔ %@", left.lastPathComponent, right.lastPathComponent],
        MGColumn(@[names, text, MGLabel(count, MGTheme.quiet)]), NSMakeSize(MIN(1080, self.window.frame.size.width - 20), 600), @[
        [MGButton title:L(@"Next difference") run:^{ if (![view step:1]) [view goToPlace:0]; }],
        [MGButton title:L(@"Previous difference") run:^{ if (![view step:-1] && view.places) [view goToPlace:view.places - 1]; }],
        [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
    [sheet makeFirstResponder:view.documentView];
    dispatch_async(dispatch_get_main_queue(), ^{ [view goToPlace:0]; });
}

- (void)folderSizes:(id)sender {
    if (![self allows:MGNeedCopy]) return;
    [self toast:L(@"Calculating folder sizes…")];
    [MGDirectory invalidateSizeOf:self.active.path];
    [self.active computeSizes];
}

#pragma mark Terminal

- (void)terminalHere:(id)sender {
    if (![self allows:MGNeedRealPath]) return;
    [NSWorkspace.sharedWorkspace openURLs:@[[NSURL fileURLWithPath:self.active.path]]
                 withApplicationAtURL:[NSURL fileURLWithPath:@"/System/Applications/Utilities/Terminal.app"]
                        configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
}

- (void)runCommand:(NSString *)command {
    if ([command isEqualToString:@"cd"] || [command hasPrefix:@"cd "]) {
        NSString *typed = [[command substringFromIndex:2] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \"'"]], *folder = typed.stringByExpandingTildeInPath;
        if (!folder.length) folder = NSHomeDirectory();
        NSString *path = [MGServerSpace pathOfAddress:typed];
        MGServerSpace *server = self.active.place.server;
        if (path) folder = path;
        else if (server && ![typed hasPrefix:@"~"] && typed.length) folder = [server outside:(folder.absolutePath ? folder : [[server inside:self.active.path] stringByAppendingPathComponent:folder]).stringByStandardizingPath];
        else if (!folder.absolutePath && [MGArchiveSpace at:self.active.path]) folder = [[MGArchiveSpace plain:self.active.path] stringByAppendingPathComponent:folder];
        else if (!folder.absolutePath) {
            if (![self allows:MGNeedRealPath]) return;
            folder = [self.active.path stringByAppendingPathComponent:folder];
        }
        folder = [MGServerSpace pathOfAddress:folder] ?: folder;
        [self.active find:[MGSpaces of:folder] ? folder : folder.stringByStandardizingPath];
        [self.active focusList];
    } else if ([self allows:MGNeedRealPath]) [MGProcess runInTerminal:command folder:self.active.path];
}

#pragma mark Panels and view

- (void)newTab:(id)sender { [self.active newTab:nil]; }
- (void)closeTab:(id)sender { [self.active closeTab]; }
- (void)reopenTab:(id)sender { [self.active reopenTab]; }
- (void)nextTab:(id)sender { [self.active nextTab:1]; }
- (void)previousTab:(id)sender { [self.active nextTab:-1]; }
- (void)goBack:(id)sender { [self.active back]; }
- (void)goForward:(id)sender { [self.active forward]; }
- (void)goUp:(id)sender { [self.active up]; }
- (void)goHome:(id)sender { [self.active go:NSHomeDirectory()]; }
- (void)goBookmark:(NSMenuItem *)sender { [self.active go:sender.representedObject]; [self.active focusList]; }
- (void)editPath:(id)sender { [self.active editPath]; }
- (void)focusFilter:(id)sender { [self.active focusFilter]; }
- (void)switchPanel:(id)sender { [self focusOther]; }
- (void)refresh:(id)sender { [self.active.place.space forget]; [MGDirectory invalidateSizeOf:self.active.path]; [self.active reload]; }
- (void)sortBy:(NSMenuItem *)sender { [self.active sortBy:sender.tag]; }
- (void)sameFolder:(id)sender { [self.other goTo:self.active.place select:nil]; }

- (void)swapPanels:(id)sender {
    MGPlace *left = self.left.place, *right = self.right.place;
    [self.left goTo:right select:nil];
    [self.right goTo:left select:nil];
}

- (void)toggleBookmark:(id)sender {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *saved = [[d stringArrayForKey:@"bookmarks"] mutableCopy] ?: [NSMutableArray array];
    NSString *path = self.active.path;
    if ([saved containsObject:path]) [saved removeObject:path]; else [saved addObject:path];
    [d setObject:saved forKey:@"bookmarks"];
    [self placesChanged];
}

- (void)toggleHidden:(id)sender {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    BOOL on = ![d boolForKey:@"showHidden"];
    [d setBool:on forKey:@"showHidden"];
    [self reloadBoth];
    [self recolorToolbar];
    [self toast:on ? L(@"Hidden files are shown.") : L(@"Hidden files are not shown.")];
}

- (void)togglePreview:(id)sender {
    self.preview.hidden = !self.preview.hidden;
    [NSUserDefaults.standardUserDefaults setBool:!self.preview.hidden forKey:@"preview"];
    [self shareFolded];
    [self recolorToolbar];
    if (!self.preview.hidden) [self.preview show:self.active.cursor];
}

- (void)toggleDark:(id)sender {
    BOOL dark = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] == NSAppearanceNameDarkAqua;
    // The last light or dark theme that was in use.
    [MGTheme use:[NSUserDefaults.standardUserDefaults stringForKey:dark ? @"lightTheme" : @"darkTheme"] ?: dark ? @"Light" : @"Dark"];
    [self rebuild];
}

- (void)useTheme:(NSMenuItem *)sender { [MGTheme use:sender.representedObject]; [self rebuild]; }
- (void)useLanguage:(NSMenuItem *)sender { MGLanguage.current = sender.representedObject; [self rebuild]; }

#pragma mark Network and help

- (void)connectSMB:(id)sender {
    MGPrompt(self.window, L(@"Connect to a Windows share"), L(@"\\\\server\\share or smb://server/share"), @"smb://", L(@"Connect"), NO, ^(NSString *text) {
        text = [text stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
        if ([text hasPrefix:@"//"]) text = [@"smb:" stringByAppendingString:text];
        if (![text hasPrefix:@"smb://"]) text = [@"smb://" stringByAppendingString:text];
        NSURL *url = [NSURL URLWithString:[text stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]];
        if (!url.host.length) { [self toast:L(@"Enter the server and the share.")]; return; }
        // macOS asks for the password itself; the share then appears among the volumes of both panels.
        [NSWorkspace.sharedWorkspace openURL:url];
    });
}

- (void)disconnect:(id)sender { MGServerSpace *server = self.active.place.server; if (server) [self leaveServer:server.key]; }
- (void)openGitHub:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/MarGib/MarGib-Files"]]; }
- (void)openBlog:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://margib.blogspot.com"]]; }
- (void)openLinkedIn:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://www.linkedin.com/in/mariuszgibki"]]; }

- (void)about:(id)sender {
    NSMutableParagraphStyle *middle = [NSMutableParagraphStyle new];
    middle.alignment = NSTextAlignmentCenter;
    NSDictionary *look = @{ NSForegroundColorAttributeName: MGTheme.quiet, NSFontAttributeName: [NSFont systemFontOfSize:11], NSParagraphStyleAttributeName: middle };
    NSMutableAttributedString *credits = [[NSMutableAttributedString alloc] initWithString:[L(@"Author") stringByAppendingString:@": Mariusz Gibki (MarGib)\n"] attributes:look];
    for (NSString *page in @[@"margib.blogspot.com", @"github.com/MarGib/MarGib-Files", @"linkedin.com/in/mariuszgibki"]) {
        NSMutableDictionary *link = [look mutableCopy];
        link[NSLinkAttributeName] = [NSURL URLWithString:[@"https://" stringByAppendingString:page]];
        [credits appendAttributedString:[[NSAttributedString alloc] initWithString:page attributes:link]];
        [credits appendAttributedString:[[NSAttributedString alloc] initWithString:@"\n" attributes:look]];
    }
    [credits appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\n" stringByAppendingString:L(@"GPL-3.0 License")] attributes:look]];
    [NSApp orderFrontStandardAboutPanelWithOptions:@{ NSAboutPanelOptionCredits: credits, NSAboutPanelOptionVersion: @"" }];
}

/// They come from the menus, so they always tell the truth, in every language.
- (NSArray<NSArray *> *)shortcutGroups {
    NSMutableArray *groups = [NSMutableArray array];
    __block NSMutableArray<NSArray *> *rows;
    void (^add)(NSString *, NSString *) = ^(NSString *title, NSString *key) {
        for (NSArray *row in rows) if ([row[0] isEqualToString:title]) { [row[1] addObject:key]; return; }
        [rows addObject:@[title, [NSMutableArray arrayWithObject:key]]];
    };
    void (^group)(NSString *) = ^(NSString *title) { [groups addObject:@[title, rows = [NSMutableArray array]]]; };
    group(L(@"In the list of files"));
    add(L(@"Other Panel"), @"⇥");
    add(L(@"Open"), @"↩");
    add(L(@"Quick Look"), L(@"Space|key"));
    add(L(@"Mark and go down"), [@"⇧" stringByAppendingString:L(@"Space|key")]);
    add(L(@"Parent Folder"), @"⌫");
    add([NSUserDefaults.standardUserDefaults boolForKey:@"typeToFilter"] ? L(@"Filter the list") : L(@"Jump to a name"), L(@"letters"));
    add(L(@"Select by Pattern…"), @"+");
    add(L(@"Deselect by Pattern…"), @"−");
    add(L(@"Invert Selection"), @"*");
    for (NSMenuItem *top in NSApp.mainMenu.itemArray) {
        group(top.submenu.title);
        [self shortcutsOf:top.submenu add:add];
        if (!rows.count) [groups removeLastObject];
    }
    return groups;
}

- (void)shortcuts:(id)sender {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *keys = [NSMutableDictionary dictionary];
    NSArray *sorts = @[L(@"Name"), L(@"Ext"), L(@"Size"), L(@"Modified"), L(@"Kind"), L(@"Attr")];
    for (NSArray *group in self.shortcutGroups) for (NSArray *row in group[1]) {
        NSString *title = [sorts containsObject:row[0]] ? [NSString stringWithFormat:L(@"Sort by: %@"), row[0]] : row[0], *text = [row[1] componentsJoinedByString:@"   "];
        if (keys[title]) text = [NSString stringWithFormat:@"%@   %@", keys[title], text]; else [titles addObject:title];
        keys[title] = text;
    }
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *title in titles) [rows addObject:@[title, keys[title]]];
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Command"), L(@"Keys")] widths:@[@330, @170] checkable:NO];
    grid.rows = rows;
    [grid hint:@"keyboard" text:L(@"Nothing found")];
    NSSearchField *search = MGSearchField(L(@"Search"));
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    watcher.changed = ^{
        // "ctrl f" and "cmd c" find the signs of the keys too.
        NSArray<NSString *> *words = [search.stringValue.lowercaseString componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        grid.rows = [rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray<NSString *> *row, NSDictionary *b) {
            NSString *all = [row componentsJoinedByString:@"\n"];
            for (NSString *word in words) {
                NSString *sign = @{ @"ctrl": @"⌃", @"control": @"⌃", @"cmd": @"⌘", @"command": @"⌘", @"shift": @"⇧", @"alt": @"⌥", @"option": @"⌥", @"enter": @"↩", @"tab": @"⇥", @"backspace": @"⌫" }[word];
                if (word.length && ![all localizedStandardContainsString:word] && !(sign && [all containsString:sign])) return NO;
            }
            return YES;
        }]];
    };
    search.delegate = watcher;
    __block __weak NSWindow *sheet;
    sheet = MGSheet(self.window, @"keyboard", L(@"Keyboard shortcuts"), MGColumn(@[search, grid,
        MGNote(L(@"On a MacBook hold fn for F1–F12, unless System Settings › Keyboard says otherwise.")),
        MGNote(L(@"The Ctrl shortcuts of the Windows version work in the panels too.")),
        MGNote(L(@"Dragging copies; hold Shift or ⌘ to move."))]), NSMakeSize(600, 560), @[
        [MGButton title:L(@"Close") run:^{ (void)watcher; MGEndSheet(sheet); }]]);
    [sheet makeFirstResponder:search];
}

- (void)shortcutsOf:(NSMenu *)menu add:(void (^)(NSString *title, NSString *key))add {
    NSString *title;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) { [self shortcutsOf:item.submenu add:add]; continue; }
        if (item.title.length) title = item.title;   // an alias has no title and follows its command
        if (item.keyEquivalent.length && [self respondsToSelector:item.action]) add(title, MGShortcutText(item));
    }
}
@end
