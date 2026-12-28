#import "MGEditor.h"
#import "MGFetched.h"
#import "MGArchive.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGPlayer.h"
#import "MGProcess.h"
#import "MGTools.h"
#import "MGUI.h"

/// Pasting after "Cut" moves the files, as long as nothing else was copied in between.
static NSInteger cutChange = -1;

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
- (BOOL)allows:(MGNeed)need {
    NSString *why = [self.active.place.space refuses:need];
    if (why) [self toast:why];
    return !why;
}

- (BOOL)requireLocal:(MGPanel *)panel {
    NSString *why = [panel.place.space refuses:MGNeedRealPath];
    if (why) { [self toast:why]; return NO; }
    if (!panel.place.site) return YES;
    [self toast:L(@"This works on local folders only.")];
    return NO;
}

- (NSArray<MGItem *> *)localTargets {
    if (![self requireLocal:self.active]) return nil;
    NSArray *targets = self.active.targets;
    if (targets.count) return targets;
    [self toast:L(@"Select a file or folder first.")];
    return nil;
}

/// The only selected file, for commands that take one.
- (MGItem *)localFile {
    NSArray<MGItem *> *targets = self.localTargets;
    if (!targets) return nil;
    if (targets.count == 1 && !targets[0]->isFolder) return targets[0];
    [self toast:L(@"Select one file.")];
    return nil;
}

- (void)refuse:(NSError *)error { MGShowError(self.window, error); }

#pragma mark Opening and viewing

- (void)openItem:(MGItem *)it {
    if (self.active.place.space) { [self look:it]; return; }
    if (it->isRemote) { [self copyToOther:nil]; return; }
    if ([it->extension isEqualToString:@"ZIP"]) { [NSApp sendAction:@selector(browseArchive:) to:self from:nil]; return; }
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:it.path] configuration:[NSWorkspaceOpenConfiguration configuration]
                       completionHandler:^(NSRunningApplication *app, NSError *error) {
        if (error) dispatch_async(dispatch_get_main_queue(), ^{ [self refuse:error]; });
    }];
}

- (void)openSelected:(id)sender {
    NSArray<MGItem *> *targets = self.active.targets;
    if (targets.count == 1 && targets[0]->isFolder && !targets[0]->isPackage) {
        MGPlace *place = [MGPlace path:targets[0].path];
        place.site = self.active.place.site;
        [self.active goTo:place select:nil];
    } else for (MGItem *it in targets) if (!it->isRemote || targets.count == 1) [self openItem:it];
}

- (void)openPackage:(id)sender { MGItem *it = self.localTargets.firstObject; if (it->isFolder) [self.active go:it.path]; }

/// A file of a phone comes to this Mac first. Large ones only after a question, because that takes time.
- (void)look:(MGItem *)it {
    enum { Largest = 500 << 20 };
    if (QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible) { [QLPreviewPanel.sharedPreviewPanel orderOut:nil]; return; }
    if (!it || it->isFolder) return;
    MGFetched *fetched = MGFetched.shared;
    void (^bring)(void) = ^{
        if (![fetched known:it]) [self toast:L(@"Fetching from the phone…") symbol:@"iphone" color:MGTheme.current.accent busy:YES];
        [fetched bring:it asked:YES then:^(NSString *path, NSError *error) {
            [self hideToast];
            if (error) { [self refuse:error]; return; }
            if (!path) return;
            if ([MGPlayer canPlay:path]) { [MGPlayer open:path]; return; }
            fetched.shown = path;
            [QLPreviewPanel.sharedPreviewPanel makeKeyAndOrderFront:nil];
            [QLPreviewPanel.sharedPreviewPanel reloadData];
        }];
    };
    if ([fetched known:it] || [self.active.place.space isQuick:it]) bring();
    else if (it->size > Largest || !it->sizeKnown) MGAlert(self.window, it->name, [NSString stringWithFormat:L(@"This file has %@. Copy it to the computer first (F5)."), it.sizeText]);
    else MGAsk(self.window, it->name, [NSString stringWithFormat:L(@"This file has %@ and has to be fetched from the phone first."), it.sizeText], @[L(@"Fetch"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) bring(); });
}

/// The preview follows the cursor. What is large stays on the phone until the user asks for it.
- (void)lookOn {
    MGItem *it = self.active.cursor;
    if (!it || it->isFolder || ![self.active.place.space isQuick:it]) return;
    [MGFetched.shared bring:it asked:NO then:^(NSString *path, NSError *error) {
        if (!path || self.active.cursor != it) return;
        MGFetched.shared.shown = path;
        [QLPreviewPanel.sharedPreviewPanel reloadData];
    }];
}

- (void)view:(id)sender {
    if (self.active.place.space) { [self look:self.active.cursor]; return; }
    MGItem *it = self.active.cursor;
    if (!it || it->isParent || ![self requireLocal:self.active]) return;
    if (it->isFolder && !it->isPackage) {
        NSString *path = it.path;
        __block NSString *text;
        [self toast:L(@"Reading the folder…")];
        MGBackground(^{ text = MGFolderSummary(path); }, ^{ MGShowText(self.window, path.lastPathComponent, text); });
    } else if ([MGEditor reads:it]) [self read:it];
    else if ([MGPlayer canPlay:it.path]) [MGPlayer open:it.path];
    else [self togglePreviewPanel];
}

/// Text opens in our own window, with line numbers and colours. The same key closes it again.
- (void)read:(MGItem *)it {
    __weak typeof(self) me = self;
    if (![MGEditor closeReading:it.path]) [MGEditor open:it.path editing:NO failed:^(NSError *error) { [me togglePreviewPanel]; }];
}

- (void)quickLook:(id)sender {
    if (self.active.place.space) { [self look:self.active.cursor]; return; }
    MGItem *it = self.active.cursor;
    BOOL open = QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible;
    if (!open && it && !it->isParent && !it->isRemote && it->isFolder && !it->isPackage) { [self view:sender]; return; }
    if (!open && it && self.active.targets.count < 2 && [MGEditor reads:it]) { [self read:it]; return; }
    // The panel of macOS cannot jump well, knows no subtitles and waits for the cloud without a word.
    if (!open && it && !it->isParent && !it->isRemote && !it->isFolder && self.active.targets.count < 2 && [MGPlayer canPlay:it.path]) { [MGPlayer open:it.path]; return; }
    if ([self requireLocal:self.active]) [self togglePreviewPanel];
}

- (void)togglePreviewPanel {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (panel.visible) [panel orderOut:nil];
    else if (self.previewItems.count) [panel makeKeyAndOrderFront:nil];
}

- (NSArray<NSURL *> *)previewItems {
    if (self.active.place.site) return @[];
    if (self.active.place.space) return MGFetched.shared.shown ? @[[NSURL fileURLWithPath:MGFetched.shared.shown]] : @[];
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *p in self.active.targetPaths) [urls addObject:[NSURL fileURLWithPath:p]];
    return urls;
}

- (BOOL)acceptsPreviewPanelControl:(QLPreviewPanel *)panel { return YES; }
- (void)beginPreviewPanelControl:(QLPreviewPanel *)panel { panel.dataSource = self; panel.delegate = self; }
- (void)endPreviewPanelControl:(QLPreviewPanel *)panel { panel.dataSource = nil; panel.delegate = nil; }
- (NSInteger)numberOfPreviewItemsInPreviewPanel:(QLPreviewPanel *)panel { return self.previewItems.count; }
- (id<QLPreviewItem>)previewPanel:(QLPreviewPanel *)panel previewItemAtIndex:(NSInteger)i {
    NSArray *items = self.previewItems;
    return i < (NSInteger)items.count ? items[i] : nil;
}

/// Arrow keys keep moving through the list while the preview is open.
- (BOOL)previewPanel:(QLPreviewPanel *)panel handleEvent:(NSEvent *)event {
    if (event.type != NSEventTypeKeyDown || self.previewItems.count > 1) return NO;
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    if (key != NSUpArrowFunctionKey && key != NSDownArrowFunctionKey) return NO;
    [self.window.firstResponder keyDown:event];
    return YES;
}

- (void)edit:(id)sender {
    MGItem *it = self.localFile;
    if (!it) return;
    __weak typeof(self) me = self;
    [MGEditor open:it.path editing:YES failed:^(NSError *error) { [me refuse:error]; }];
}

- (void)revealInFinder:(id)sender {
    NSMutableArray *urls = [NSMutableArray array];
    for (MGItem *it in self.localTargets) [urls addObject:[NSURL fileURLWithPath:it.path]];
    if (urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
}

- (void)metadata:(id)sender {
    MGItem *it = self.localTargets.firstObject;
    if (!it) return;
    NSString *path = it.path;
    __block NSString *text;
    MGBackground(^{ text = [MGTools metadataOf:path]; }, ^{ MGShowText(self.window, path.lastPathComponent, text); });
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

- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(MGConflict)conflict {
    if (!paths.count) return;
    [self.queue add:[MGTransfer transfer:paths to:folder move:move conflict:conflict
                                bufferKB:[NSUserDefaults.standardUserDefaults integerForKey:@"bufferKB"] completion:^(MGJob *job) {
        [self.history record:job.action];   // also what a cancelled job did
        if (job.state == MGJobDone) { [self.left unmark:paths]; [self.right unmark:paths]; }
        [self reloadShowing:Results(job.action, NO)];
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
        [self.history finished:done failed:failed undo:undo];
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
    MGAction *action = [MGAction title:title];
    [action created:path];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.history record:action]; });
}

#pragma mark Copying and moving

- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move {
    if (!paths.count) return;
    void (^start)(MGConflict) = ^(MGConflict conflict) { [self startTransfer:paths to:folder move:move conflict:conflict]; };
    NSArray<NSString *> *conflicts = [MGTransfer conflictsOf:paths in:folder];
    if (!conflicts.count) { start(MGConflictKeepBoth); return; }
    NSSet *clashing = [NSSet setWithArray:conflicts];
    NSMutableArray<NSArray<MGItem *> *> *pairs = [NSMutableArray array];
    for (NSString *path in paths) {
        if (![clashing containsObject:path.lastPathComponent]) continue;
        MGItem *new = [MGItem itemAtPath:path], *old = [MGItem itemAtPath:[folder stringByAppendingPathComponent:path.lastPathComponent]];
        if (new && old) [pairs addObject:@[new, old]];
    }
    [self askAbout:pairs in:folder then:start];
}

/// Each new file next to the one that is there, so that nobody has to guess which one is worth keeping.
- (void)askAbout:(NSArray<NSArray<MGItem *> *> *)pairs in:(NSString *)folder then:(void (^)(MGConflict))start {
    NSMutableArray *rows = [NSMutableArray array];
    for (NSArray<MGItem *> *pair in pairs) {
        MGItem *new = pair[0], *old = pair[1];
        NSString *(^facts)(MGItem *) = ^(MGItem *it) { return it->isFolder ? L(@"folder") : [NSString stringWithFormat:@"%@ · %@", it.modifiedText, it.sizeText]; };
        [rows addObject:@[new->name, facts(new), facts(old), new->isFolder && old->isFolder ? L(@"will be merged")
            : new->modified > old->modified ? L(@"arriving|newer") : new->modified < old->modified ? L(@"existing|newer") : L(@"same date")]];
    }
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Arriving"), L(@"Already there"), L(@"Newer")] widths:@[@150, @190, @190, @90] checkable:NO];
    grid.icon = ^(NSInteger row) { return MGIconFor(pairs[row][0]); };
    grid.rows = rows;
    __block __weak NSWindow *sheet;
    NSButton *older = MGCheckbox(L(@"Replace only files that are older"), NO);
    MGButton *(^choice)(NSString *, MGConflict) = ^(NSString *title, MGConflict conflict) { return [MGButton title:title run:^{
        MGEndSheet(sheet);
        start(conflict == MGConflictReplace && older.state ? MGConflictReplaceOlder : conflict);
    }]; };
    sheet = MGSheet(self.window, @"doc.on.doc", [NSString stringWithFormat:L(@"“%@” already contains:"), folder.lastPathComponent],
        MGColumn(@[grid, older, MGNote(L(@"Replaced files go to the Trash, and ⌘Z brings them back."))]), NSMakeSize(680, 340), @[
        choice(L(@"Keep both"), MGConflictKeepBoth), choice(L(@"Replace"), MGConflictReplace),
        choice(L(@"Skip these"), MGConflictSkip), [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); }]]);
}

- (void)sendToOther:(BOOL)move {
    MGPanel *from = self.active, *to = self.other;
    NSArray<NSString *> *paths = from.targetPaths;
    if (!paths.count) { [self toast:L(@"Select a file or folder first.")]; return; }
    if (to.place.found) { [self toast:L(@"The other panel shows search results, not a folder.")]; return; }
    if (to.place.space) { [self toast:[to.place.space refuses:MGNeedWrite]]; return; }
    if (from.place.space) {
        if (move && ![self allows:MGNeedMove]) return;
        if (to.place.site) [self toast:L(@"Copy through a local folder.")];
        else [self copyFromPhone:from.targets to:to.path move:move];
        return;
    }
    if (from.place.site || to.place.site) {
        if (move) [self toast:L(@"Moving to or from a server is not supported. Copy instead.")];
        else if (from.place.site && to.place.site) [self toast:L(@"Copy through a local folder.")];
        else if (to.place.site) [self upload:paths to:to.path on:to.place.site];
        else [self download:from.targets from:from.place.site to:to.path];
        return;
    }
    if (!from.place.found && !from.place.flat && [MGFileOps isSameFile:from.path as:to.path]) {
        [self toast:L(@"Both panels show the same folder.")];
        return;
    }
    [self transfer:paths to:to.path move:move];
}

- (void)copyToOther:(id)sender { [self sendToOther:NO]; }
- (void)moveToOther:(id)sender { [self sendToOther:YES]; }

/// A transfer with a server is one line of the queue.
- (void)network:(NSString *)title work:(void (^)(MGJob *job))work {
    MGJob *job = [MGJob new];
    job.title = title;
    [self.queue add:job];
    MGBackground(^{
        work(job);
        [job endWithDetail:L(@"Done")];
    }, ^{ [self reloadBoth]; });
}

- (void)download:(NSArray<MGItem *> *)items from:(MGSite *)site to:(NSString *)folder {
    [self network:[NSString stringWithFormat:L(@"Download: %@"), Describe([items valueForKey:@"path"])] work:^(MGJob *job) { [MGRemote download:items from:site to:folder job:job]; }];
}

- (void)upload:(NSArray<NSString *> *)paths to:(NSString *)folder on:(MGSite *)site {
    if (!paths.count) return;
    void (^start)(void) = ^{
        [self network:[NSString stringWithFormat:L(@"Upload: %@"), Describe(paths)] work:^(MGJob *job) { [MGRemote upload:paths to:folder on:site job:job]; }];
    };
    // A server replaces files without asking.
    __block NSMutableSet *existing;
    __block NSError *failure;
    MGBackground(^{
        NSError *error;
        existing = [NSMutableSet setWithArray:[[MGRemote list:folder on:site error:&error] valueForKey:@"name"]];
        failure = error;
        NSMutableSet *names = [NSMutableSet set];
        for (NSString *p in paths) [names addObject:p.lastPathComponent.precomposedStringWithCanonicalMapping];
        [existing intersectSet:names];
    }, ^{
        if (failure) { [self refuse:failure]; return; }
        if (!existing.count) { start(); return; }
        NSArray<NSString *> *names = [existing.allObjects sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
        NSString *shown = [[names subarrayWithRange:NSMakeRange(0, MIN(names.count, 8u))] componentsJoinedByString:@"\n"];
        MGAsk(self.window, L(@"Replace files on the server?"), names.count > 8 ? [shown stringByAppendingString:@"\n…"] : shown,
              @[L(@"Replace"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) start(); });
    });
}

- (void)duplicate:(id)sender {
    NSArray *paths = [self.localTargets valueForKey:@"path"];
    if (!paths.count) return;
    if (self.active.place.found) { [self toast:L(@"Open the folder of the file first.")]; return; }
    [self startTransfer:paths to:self.active.path move:NO conflict:MGConflictKeepBoth];
}

#pragma mark Clipboard

- (void)copy:(id)sender {
    NSMutableArray *urls = [NSMutableArray array];
    for (MGItem *it in self.localTargets) [urls addObject:[NSURL fileURLWithPath:it.path]];
    if (!urls.count) return;
    cutChange = -1;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:urls];
    [self toast:[NSString stringWithFormat:L(@"Copied: %@"), Describe([urls valueForKey:@"path"])]];
}

- (void)cut:(id)sender {
    if (![self allows:MGNeedDelete] || !self.active.targets.count) return;
    [self copy:sender];
    cutChange = NSPasteboard.generalPasteboard.changeCount;
    [self toast:L(@"Cut. Paste moves the files.")];
}

- (void)pasteMoving:(BOOL)move {
    if (![self allows:MGNeedWrite]) return;
    NSArray *urls = [NSPasteboard.generalPasteboard readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSArray<NSString *> *paths = [urls valueForKey:@"path"];
    if (!paths.count) { [self toast:L(@"There are no files on the clipboard.")]; return; }
    if (self.active.place.site) { [self upload:paths to:self.active.path on:self.active.place.site]; return; }
    if (self.active.place.found) return;
    NSString *folder = self.active.path;
    BOOL same = [MGFileOps isSameFile:paths[0].stringByDeletingLastPathComponent as:folder];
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
    NSArray *paths = self.active.targetPaths;
    if (!paths.count) paths = @[self.active.path];
    MGCopyText([paths componentsJoinedByString:@"\n"]);
    [self toast:L(@"Path copied.")];
}

#pragma mark Creating, renaming, deleting

- (void)create:(NSString *)title value:(NSString *)value make:(BOOL (^)(NSString *path, NSError **error))make {
    if (![self allows:MGNeedWrite] || ![self requireLocal:self.active] || self.active.place.found) return;
    MGPanel *panel = self.active;
    NSString *folder = panel.path;
    MGPrompt(self.window, title, folder, value, L(@"Create"), NO, ^(NSString *name) {
        NSError *error = [MGFileOps validateName:name];
        NSString *path = [folder stringByAppendingPathComponent:name];
        if (!error) make(path, &error);
        if (error) { [self refuse:error]; return; }
        [self created:path title:[NSString stringWithFormat:@"%@: %@", title, name]];
        [panel reloadSelecting:name];
        [self.other reload];
    });
}

- (void)newFile:(id)sender {
    [self create:L(@"New file") value:L(@"new.txt") make:^BOOL(NSString *path, NSError **error) {
        return [MGFileOps createEmptyFile:path error:error] && (([MGEditor open:path editing:YES failed:nil]), YES);
    }];
}

- (void)newFolder:(id)sender {
    [self create:L(@"New folder") value:L(@"New folder") make:^BOOL(NSString *path, NSError **error) {
        return [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:error];
    }];
}

- (void)rename:(id)sender {
    if (![self allows:MGNeedWrite]) return;
    NSArray<MGItem *> *targets = self.localTargets;
    if (!targets) return;
    if (targets.count > 1) { [NSApp sendAction:@selector(multiRename:) to:self from:nil]; return; }
    MGItem *it = targets[0];
    MGPanel *panel = self.active;
    MGPrompt(self.window, L(@"Rename"), it->name, it->name, L(@"Rename"), NO, ^(NSString *name) {
        if ([name isEqualToString:it->name]) return;
        NSError *error = [MGFileOps validateName:name];
        NSString *path = [it->directory stringByAppendingPathComponent:name];
        if (!error) [MGFileOps rename:it.path to:path error:&error];
        if (error) { [self refuse:error]; return; }
        MGAction *action = [MGAction title:[NSString stringWithFormat:@"%@: %@", L(@"Rename"), it->name]];
        [action moved:it.path to:path];
        [self.history record:action];
        [panel reloadSelecting:name];
        [self.other reload];
    });
}

- (void)deletePaths:(NSArray<NSString *> *)paths permanently:(BOOL)permanently {
    if (!paths.count) return;
    void (^start)(void) = ^{
        __block NSError *error;
        MGAction *action = [MGAction title:[NSString stringWithFormat:@"%@: %@", L(@"Move to Trash"), Describe(paths)]];
        deleting++;
        MGBackground(^{ NSError *e; [MGFileOps remove:paths permanently:permanently action:action error:&e]; error = e; }, ^{
            for (NSString *p in paths) [MGDirectory invalidateSizeOf:p];
            [self.history record:action];
            [self reloadBoth];
            if (error) [self refuse:error];
            else [self toast:[NSString stringWithFormat:permanently ? L(@"Deleted: %@") : L(@"Moved to Trash: %@"), Describe(paths)]];
            if (--deleting || !undoWaits) return;
            undoWaits = NO;
            if (!permanently) [self performUndo:YES];
        });
    };
    if (!permanently && ![NSUserDefaults.standardUserDefaults boolForKey:@"confirmDelete"]) { start(); return; }
    NSString *names = [[[paths valueForKey:@"lastPathComponent"] subarrayWithRange:NSMakeRange(0, MIN(paths.count, 8u))] componentsJoinedByString:@"\n"];
    if (paths.count > 8) names = [names stringByAppendingString:@"\n…"];
    if (permanently) names = [names stringByAppendingFormat:@"\n\n%@", L(@"This cannot be undone.")];
    MGAsk(self.window, [NSString stringWithFormat:permanently ? L(@"Delete permanently: %@?") : L(@"Move to Trash: %@?"), Describe(paths)], names,
          @[permanently ? L(@"Delete") : L(@"Move to Trash"), L(@"Cancel")], permanently, ^(NSInteger i) { if (!i) start(); });
}

- (void)moveToTrash:(id)sender { if ([self allows:MGNeedDelete]) [self deletePaths:[self.localTargets valueForKey:@"path"] permanently:NO]; }
- (void)deleteForever:(id)sender { if ([self allows:MGNeedDelete]) [self deletePaths:[self.localTargets valueForKey:@"path"] permanently:YES]; }

- (void)setTag:(NSMenuItem *)sender {
    NSError *error;
    for (MGItem *it in self.localTargets)
        if (![[NSURL fileURLWithPath:it.path] setResourceValue:@(sender.tag) forKey:NSURLLabelNumberKey error:&error]) break;
    [self refuse:error];
    [self reloadBoth];
}

#pragma mark Archives, parts, encryption

- (void)pack:(id)sender {
    NSArray<MGItem *> *targets = self.localTargets;
    if (!targets) return;
    NSArray<NSString *> *paths = [targets valueForKey:@"path"];
    NSString *folder = [MGArchive commonFolderOf:paths];   // files of a search come from many
    NSString *name = targets.count == 1 ? (targets[0]->isFolder ? targets[0]->name : targets[0]->name.stringByDeletingPathExtension) : folder.lastPathComponent;
    MGPrompt(self.window, L(@"Pack to ZIP"), Describe(paths), [name stringByAppendingString:@".zip"], L(@"Pack"), NO, ^(NSString *value) {
        if (![value.pathExtension.lowercaseString isEqualToString:@"zip"]) value = [value stringByAppendingString:@".zip"];
        NSError *invalid = [MGFileOps validateName:value];
        if (invalid) { [self refuse:invalid]; return; }
        NSString *zip = [folder stringByAppendingPathComponent:value];
        [self run:L(@"Packing…") work:^NSString *(NSError **error) {
            if (![MGArchive pack:paths to:zip error:error]) return nil;
            [self created:zip title:[NSString stringWithFormat:@"%@: %@", L(@"Pack to ZIP"), value]];
            return [NSString stringWithFormat:L(@"Packed: %@ (%@)"), value, [MGItem itemAtPath:zip].sizeText];
        }];
    });
}

- (void)unpack:(id)sender {
    MGItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path;
    NSString *folder = [MGFileOps freePathFor:path.stringByDeletingPathExtension];
    if ([folder isEqualToString:path]) folder = [MGFileOps freePathFor:[path stringByAppendingString:@" folder"]];
    [self run:L(@"Unpacking…") work:^NSString *(NSError **error) {
        if ([MGArchive unpack:path entry:nil to:folder error:error]) {
            NSString *text = [NSString stringWithFormat:L(@"Unpacked to: %@"), folder.lastPathComponent];
            [self created:folder title:text];
            return text;
        }
        rmdir(folder.fileSystemRepresentation);   // only when nothing came out
        return nil;
    }];
}

- (void)splitFile:(id)sender {
    MGItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *folder = it->directory;
    MGPrompt(self.window, L(@"Split file"), L(@"Size of one part in MB:"), @"100", L(@"Split"), NO, ^(NSString *value) {
        double mb = [value stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
        if (mb <= 0 || mb > 1e6) { [self toast:L(@"Enter a number of megabytes.")]; return; }
        [self run:L(@"Splitting…") work:^NSString *(NSError **error) {
            NSUInteger n = [MGTools split:path into:folder partSize:(int64_t)(mb * 1048576) error:error];
            return n ? [NSString stringWithFormat:L(@"Parts created: %lu"), n] : nil;
        }];
    });
}

- (void)joinFiles:(id)sender {
    MGItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *target = [MGFileOps freePathFor:path.stringByDeletingPathExtension];
    [self run:L(@"Joining…") work:^NSString *(NSError **error) {
        NSUInteger n = [MGTools join:path to:target error:error];
        return n ? [NSString stringWithFormat:L(@"Joined %lu parts: %@"), n, target.lastPathComponent] : nil;
    }];
}

- (void)encrypt:(id)sender {
    MGItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *target = [MGFileOps freePathFor:[path stringByAppendingString:@".mgenc"]];
    MGPrompt(self.window, L(@"Encrypt with AES-256"), L(@"Password. There is no way to recover it."), nil, L(@"Continue"), YES, ^(NSString *password) {
        MGPrompt(self.window, L(@"Repeat the password"), it->name, nil, L(@"Encrypt"), YES, ^(NSString *again) {
            if (![again isEqualToString:password]) { [self toast:L(@"The passwords differ.")]; return; }
            [self run:L(@"Encrypting…") work:^NSString *(NSError **error) {
                return [MGTools encrypt:path to:target password:password error:error] ? [NSString stringWithFormat:L(@"Encrypted: %@. The original stays."), target.lastPathComponent] : nil;
            }];
        });
    });
}

- (void)decrypt:(id)sender {
    MGItem *it = self.localFile;
    if (!it) return;
    if (![@[@"MGENC", @"NCENC"] containsObject:it->extension]) { [self toast:L(@"Select an .mgenc file.")]; return; }
    NSString *path = it.path, *target = [MGFileOps freePathFor:path.stringByDeletingPathExtension];
    MGPrompt(self.window, L(@"Decrypt"), it->name, nil, L(@"Decrypt"), YES, ^(NSString *password) {
        [self run:L(@"Decrypting…") work:^NSString *(NSError **error) {
            return [MGTools decrypt:path to:target password:password error:error] ? [NSString stringWithFormat:L(@"Decrypted: %@"), target.lastPathComponent] : nil;
        }];
    });
}

#pragma mark Checksums and lists

- (void)checksums:(id)sender {
    NSArray<MGItem *> *targets = self.localTargets;
    if (!targets) return;
    [self toast:L(@"Calculating…")];
    NSMutableString *text = [NSMutableString string];
    MGBackground(^{
        for (MGItem *it in targets) {
            if (it->isFolder) continue;
            NSString *md5;
            NSError *error;
            NSString *sha = [MGTools sha256:it.path md5:&md5 error:&error];
            [text appendFormat:@"%@\n", it->name];
            if (sha) [text appendFormat:@"  SHA-256  %@\n  MD5      %@\n\n", sha, md5]; else [text appendFormat:@"  %@\n\n", error.localizedDescription];
        }
    }, ^{
        if (text.length) MGShowText(self.window, L(@"Checksums"), text);
        else [self toast:L(@"Select files, not folders.")];
    });
}

- (void)createManifest:(id)sender {
    if (![self requireLocal:self.active] || self.active.place.found) return;
    NSString *folder = self.active.path, *target = [MGFileOps freePathFor:[folder stringByAppendingPathComponent:@"checksums.sha256"]];
    [self run:L(@"Calculating…") work:^NSString *(NSError **error) {
        NSInteger n = [MGTools createManifest:target forFolder:folder error:error];
        return n < 0 ? nil : [NSString stringWithFormat:L(@"%@, files: %ld"), target.lastPathComponent, (long)n];
    }];
}

- (void)verifyManifest:(id)sender {
    MGItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path;
    __block NSUInteger ok, failed, missing;
    __block NSError *error;
    __block BOOL read;
    [self toast:L(@"Checking…")];
    MGBackground(^{ NSError *e; read = [MGTools verifyManifest:path ok:&ok failed:&failed missing:&missing error:&e]; error = e; }, ^{
        if (!read) { [self refuse:error]; return; }
        MGAlert(self.window, failed || missing ? L(@"Some files differ.") : L(@"All files are intact."),
                [NSString stringWithFormat:L(@"Correct: %lu\nChanged: %lu\nMissing: %lu"), ok, failed, missing]);
    });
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
    if ((self.left.place.isSpread && !self.left.place.found) || (self.right.place.isSpread && !self.right.place.found)) { [self toast:L(@"Turn off the list of all files first.")]; return; }
    NSArray<MGItem *> *left = self.left.items, *right = self.right.items;
    BOOL shown = NO;
    for (NSArray *list in @[left, right]) for (MGItem *it in list) { shown |= it->compare != MGCompareNone; it->compare = MGCompareNone; }
    if (shown) [self toast:L(@"Comparison off.")];
    else {
        NSUInteger onlyLeft, onlyRight, different;
        [MGDirectory compare:left with:right uniqueLeft:&onlyLeft uniqueRight:&onlyRight different:&different];
        [self toast:!(onlyLeft + onlyRight + different) ? L(@"Both panels hold the same files.")
            : [NSString stringWithFormat:L(@"Only left: %lu · only right: %lu (green) · different: %lu (blue is newer)"), onlyLeft, onlyRight, different]];
    }
    [self.left redraw];
    [self.right redraw];
}

- (void)diffFiles:(id)sender {
    MGItem *l = self.left.cursor, *r = self.right.cursor;
    if (![self requireLocal:self.left] || ![self requireLocal:self.right]) return;
    if (!l || !r || l->isFolder || r->isFolder) { [self toast:L(@"Select a file in each panel.")]; return; }
    NSString *left = l.path, *right = r.path;
    __block NSError *error;
    __block NSString *text;
    MGBackground(^{ NSError *e; text = [MGTools differenceBetween:left and:right error:&e]; error = e; }, ^{
        if (error) [self refuse:error];
        else if (!text) [self toast:L(@"The files are identical.")];
        else MGShowText(self.window, [NSString stringWithFormat:@"%@ ↔ %@", left.lastPathComponent, right.lastPathComponent], text);
    });
}

- (void)folderSizes:(id)sender {
    if (![self requireLocal:self.active]) return;
    [self toast:L(@"Calculating folder sizes…")];
    [MGDirectory invalidateSizeOf:self.active.path];
    [self.active computeSizes];
}

#pragma mark Terminal

- (void)terminalHere:(id)sender {
    if (![self requireLocal:self.active]) return;
    [NSWorkspace.sharedWorkspace openURLs:@[[NSURL fileURLWithPath:self.active.path]]
                 withApplicationAtURL:[NSURL fileURLWithPath:@"/System/Applications/Utilities/Terminal.app"]
                        configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
}

- (void)runCommand:(NSString *)command {
    if ([command isEqualToString:@"cd"] || [command hasPrefix:@"cd "]) {
        NSString *folder = [[command substringFromIndex:2] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \"'"]].stringByExpandingTildeInPath;
        if (!folder.length) folder = NSHomeDirectory();
        if (!folder.absolutePath && ![self requireLocal:self.active]) return;
        [self.active go:folder.absolutePath ? folder : [self.active.path stringByAppendingPathComponent:folder]];
        [self.active focusList];
    } else if ([self requireLocal:self.active]) [MGProcess runInTerminal:command folder:self.active.path];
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
    if ([saved containsObject:path]) [saved removeObject:path]; else if (self.active.place.space || [self requireLocal:self.active]) [saved addObject:path];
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

- (void)disconnect:(id)sender { [self.active go:NSHomeDirectory()]; }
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
    for (NSArray *group in self.shortcutGroups) for (NSArray *row in group[1]) {
        NSString *title = row[0], *text = [row[1] componentsJoinedByString:@"   "];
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
        NSString *text = search.stringValue;
        grid.rows = !text.length ? rows : [rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *row, NSDictionary *b) {
            return [row[0] localizedStandardContainsString:text] || [row[1] localizedStandardContainsString:text];
        }]];
    };
    search.delegate = watcher;
    __block __weak NSWindow *sheet;
    sheet = MGSheet(self.window, @"keyboard", L(@"Keyboard shortcuts"), MGColumn(@[search, grid,
        MGNote(L(@"On a MacBook hold fn for F1–F12, unless System Settings › Keyboard says otherwise.")),
        MGNote(L(@"The Ctrl shortcuts of the Windows version (Ctrl+H, Q, F, R, D, T, W) work in the panels too.")),
        MGNote(L(@"Dragging copies; hold Shift or ⌘ to move."))]), NSMakeSize(560, 520), @[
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
