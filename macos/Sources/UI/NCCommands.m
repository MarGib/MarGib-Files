#import "NCEditor.h"
#import "NCArchive.h"
#import "NCLocalization.h"
#import "NCMain.h"
#import "NCPlayer.h"
#import "NCProcess.h"
#import "NCTools.h"
#import "NCUI.h"

/// Pasting after "Cut" moves the files, as long as nothing else was copied in between.
static NSInteger cutChange = -1;

/// "Name.ext" for one item, "3 items" for more.
static NSString *Describe(NSArray<NSString *> *paths) {
    return paths.count == 1 ? paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items"), paths.count];
}

/// "⇧⌘N", in the order Apple uses.
NSString *NCShortcutText(NSMenuItem *item) {
    NSEventModifierFlags f = item.keyEquivalentModifierMask;
    unichar c = [item.keyEquivalent characterAtIndex:0];
    NSString *key = c >= NSF1FunctionKey && c <= NSF12FunctionKey ? [NSString stringWithFormat:@"F%d", c - NSF1FunctionKey + 1]
        : c == NSUpArrowFunctionKey ? @"↑" : c == NSLeftArrowFunctionKey ? @"←" : c == NSRightArrowFunctionKey ? @"→" : c == '\b' ? @"⌫" : item.keyEquivalent.uppercaseString;
    return [NSString stringWithFormat:@"%@%@%@%@%@", f & NSEventModifierFlagControl ? @"⌃" : @"", f & NSEventModifierFlagOption ? @"⌥" : @"",
            f & NSEventModifierFlagShift ? @"⇧" : @"", f & NSEventModifierFlagCommand ? @"⌘" : @"", key];
}

@implementation NCMain (Commands)

- (BOOL)requireLocal:(NCPanel *)panel {
    if (!panel.place.site) return YES;
    [self toast:L(@"This works on local folders only.")];
    return NO;
}

- (NSArray<NCItem *> *)localTargets {
    if (![self requireLocal:self.active]) return nil;
    NSArray *targets = self.active.targets;
    if (targets.count) return targets;
    [self toast:L(@"Select a file or folder first.")];
    return nil;
}

/// The only selected file, for commands that take one.
- (NCItem *)localFile {
    NSArray<NCItem *> *targets = self.localTargets;
    if (!targets) return nil;
    if (targets.count == 1 && !targets[0]->isFolder) return targets[0];
    [self toast:L(@"Select one file.")];
    return nil;
}

- (void)refuse:(NSError *)error { NCShowError(self.window, error); }

#pragma mark Opening and viewing

- (void)openItem:(NCItem *)it {
    if (it->isRemote) { [self copyToOther:nil]; return; }
    if ([it->extension isEqualToString:@"ZIP"]) { [NSApp sendAction:@selector(browseArchive:) to:self from:nil]; return; }
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:it.path] configuration:[NSWorkspaceOpenConfiguration configuration]
                       completionHandler:^(NSRunningApplication *app, NSError *error) {
        if (error) dispatch_async(dispatch_get_main_queue(), ^{ [self refuse:error]; });
    }];
}

- (void)openSelected:(id)sender {
    NSArray<NCItem *> *targets = self.active.targets;
    if (targets.count == 1 && targets[0]->isFolder && !targets[0]->isPackage) {
        NCPlace *place = [NCPlace path:targets[0].path];
        place.site = self.active.place.site;
        [self.active goTo:place select:nil];
    } else for (NCItem *it in targets) if (!it->isRemote || targets.count == 1) [self openItem:it];
}

- (void)openPackage:(id)sender { NCItem *it = self.localTargets.firstObject; if (it->isFolder) [self.active go:it.path]; }

- (void)view:(id)sender {
    NCItem *it = self.active.cursor;
    if (!it || it->isParent || ![self requireLocal:self.active]) return;
    if (it->isFolder && !it->isPackage) {
        NSString *path = it.path;
        __block NSString *text;
        [self toast:L(@"Reading the folder…")];
        NCBackground(^{ text = NCFolderSummary(path); }, ^{ NCShowText(self.window, path.lastPathComponent, text); });
    } else if ([NCPlayer canPlay:it.path]) [NCPlayer open:it.path];
    else [self togglePreviewPanel];
}

- (void)quickLook:(id)sender {
    NCItem *it = self.active.cursor;
    BOOL open = QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible;
    if (!open && it && !it->isParent && !it->isRemote && it->isFolder && !it->isPackage) { [self view:sender]; return; }
    // The panel of macOS cannot jump well, knows no subtitles and waits for the cloud without a word.
    if (!open && it && !it->isParent && !it->isRemote && !it->isFolder && self.active.targets.count < 2 && [NCPlayer canPlay:it.path]) { [NCPlayer open:it.path]; return; }
    if ([self requireLocal:self.active]) [self togglePreviewPanel];
}

- (void)togglePreviewPanel {
    QLPreviewPanel *panel = QLPreviewPanel.sharedPreviewPanel;
    if (panel.visible) [panel orderOut:nil];
    else if (self.previewItems.count) [panel makeKeyAndOrderFront:nil];
}

- (NSArray<NSURL *> *)previewItems {
    if (self.active.place.site) return @[];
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
    NCItem *it = self.localFile;
    if (!it) return;
    if (it->size > 2 << 20) { [self toast:L(@"Files over 2 MB open in the viewer.")]; [self togglePreviewPanel]; return; }
    NSError *error;
    [NCEditor open:it.path error:&error];
    [self refuse:error];
}

- (void)revealInFinder:(id)sender {
    NSMutableArray *urls = [NSMutableArray array];
    for (NCItem *it in self.localTargets) [urls addObject:[NSURL fileURLWithPath:it.path]];
    if (urls.count) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:urls];
}

- (void)metadata:(id)sender {
    NCItem *it = self.localTargets.firstObject;
    if (!it) return;
    NSString *path = it.path;
    __block NSString *text;
    NCBackground(^{ text = [NCTools metadataOf:path]; }, ^{ NCShowText(self.window, path.lastPathComponent, text); });
}

#pragma mark Undo

/// The files that an action made, or that undoing it brought back.
static NSArray<NSString *> *Results(NCAction *action, BOOL undone) {
    NSMutableArray *paths = [NSMutableArray array];
    for (NCStep *s in action.steps) {
        NSString *path = !undone ? (s->kind == NCStepMoved || s->kind == NCStepCreated ? s->to : nil) : s->kind == NCStepCreated ? nil : s->from;
        if (path) [paths addObject:path];
    }
    return paths;
}

- (void)reloadShowing:(NSArray<NSString *> *)paths { [self.left reloadShowing:paths]; [self.right reloadShowing:paths]; }

- (void)startTransfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move conflict:(NCConflict)conflict {
    if (!paths.count) return;
    [self.queue add:[NCTransfer transfer:paths to:folder move:move conflict:conflict
                                bufferKB:[NSUserDefaults.standardUserDefaults integerForKey:@"bufferKB"] completion:^(NCJob *job) {
        [self.history record:job.action];   // also what a cancelled job did
        if (job.state == NCJobDone) { [self.left unmark:paths]; [self.right unmark:paths]; }
        [self reloadShowing:Results(job.action, NO)];
    }]];
}

- (void)performUndo:(BOOL)undo {
    static BOOL performing;
    if (performing) return;
    NCAction *action = [self.history takeForUndo:undo];
    if (!action) return;
    performing = YES;
    NCJob *job = [NCTransfer perform:action undo:undo completion:^(NCJob *j, NCAction *done, NCAction *failed) {
        performing = NO;
        [self.history finished:done failed:failed undo:undo];
        [self reloadShowing:Results(done, undo)];
        if (j.state == NCJobFailed) [self refuse:NCError(j.detail)];
        else if (j.state == NCJobDone) [self toast:[NSString stringWithFormat:undo ? L(@"Undone: %@") : L(@"Done again: %@"), action.title]];
    }];
    // Usually over at once. Only work that takes time, on another disk, needs a line in the queue.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ if (!job.finished) [self.queue add:job]; });
}
- (void)undo:(id)sender { [self performUndo:YES]; }
- (void)redo:(id)sender { [self performUndo:NO]; }

/// Notes a file or folder that a command has just made. From any thread.
- (void)created:(NSString *)path title:(NSString *)title {
    NCAction *action = [NCAction title:title];
    [action created:path];
    dispatch_async(dispatch_get_main_queue(), ^{ [self.history record:action]; });
}

#pragma mark Copying and moving

- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move {
    if (!paths.count) return;
    void (^start)(NCConflict) = ^(NCConflict conflict) { [self startTransfer:paths to:folder move:move conflict:conflict]; };
    NSArray<NSString *> *conflicts = [NCTransfer conflictsOf:paths in:folder];
    if (!conflicts.count) { start(NCConflictKeepBoth); return; }
    // Both files side by side, so that nobody has to guess which one is worth keeping.
    NSSet *clashing = [NSSet setWithArray:conflicts];
    NSMutableArray<NCItem *> *items = [NSMutableArray array];
    NSMutableArray *rows = [NSMutableArray array];
    for (NSString *path in paths) {
        if (![clashing containsObject:path.lastPathComponent]) continue;
        NCItem *new = [NCItem itemAtPath:path], *old = [NCItem itemAtPath:[folder stringByAppendingPathComponent:path.lastPathComponent]];
        if (!new || !old) continue;
        NSString *(^facts)(NCItem *) = ^(NCItem *it) { return it->isFolder ? L(@"folder") : [NSString stringWithFormat:@"%@ · %@", it.modifiedText, it.sizeText]; };
        [items addObject:new];
        [rows addObject:@[new->name, facts(new), facts(old), new->isFolder && old->isFolder ? L(@"will be merged")
            : new->modified > old->modified ? L(@"arriving|newer") : new->modified < old->modified ? L(@"existing|newer") : L(@"same date")]];
    }
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Name"), L(@"Arriving"), L(@"Already there"), L(@"Newer")] widths:@[@150, @190, @190, @90] checkable:NO];
    grid.icon = ^(NSInteger row) { return NCIconFor(items[row]); };
    grid.rows = rows;
    __block __weak NSWindow *sheet;
    NSButton *older = NCCheckbox(L(@"Replace only files that are older"), NO);
    NCButton *(^choice)(NSString *, NCConflict) = ^(NSString *title, NCConflict conflict) { return [NCButton title:title run:^{
        NCEndSheet(sheet);
        start(conflict == NCConflictReplace && older.state ? NCConflictReplaceOlder : conflict);
    }]; };
    sheet = NCSheet(self.window, @"doc.on.doc", [NSString stringWithFormat:L(@"“%@” already contains:"), folder.lastPathComponent],
        NCColumn(@[grid, older, NCNote(L(@"Replaced files go to the Trash, and ⌘Z brings them back."))]), NSMakeSize(680, 340), @[
        choice(L(@"Keep both"), NCConflictKeepBoth), choice(L(@"Replace"), NCConflictReplace),
        choice(L(@"Skip these"), NCConflictSkip), [NCButton title:L(@"Cancel") run:^{ NCEndSheet(sheet); }]]);
}

- (void)sendToOther:(BOOL)move {
    NCPanel *from = self.active, *to = self.other;
    NSArray<NSString *> *paths = from.targetPaths;
    if (!paths.count) { [self toast:L(@"Select a file or folder first.")]; return; }
    if (to.place.found) { [self toast:L(@"The other panel shows search results, not a folder.")]; return; }
    if (from.place.site || to.place.site) {
        if (move) [self toast:L(@"Moving to or from a server is not supported. Copy instead.")];
        else if (from.place.site && to.place.site) [self toast:L(@"Copy through a local folder.")];
        else if (to.place.site) [self upload:paths to:to.place];
        else [self download:from.targets from:from.place.site to:to.path];
        return;
    }
    if (!from.place.found && !from.place.flat && [NCFileOps isSameFile:from.path as:to.path]) {
        [self toast:L(@"Both panels show the same folder.")];
        return;
    }
    [self transfer:paths to:to.path move:move];
}

- (void)copyToOther:(id)sender { [self sendToOther:NO]; }
- (void)moveToOther:(id)sender { [self sendToOther:YES]; }

/// Runs network transfers one after another as one line of the queue.
- (void)network:(NSString *)title count:(NSUInteger)count name:(NSString *(^)(NSUInteger i))name work:(BOOL (^)(NSUInteger i, NSError **error))work {
    NCJob *job = [NCJob new];
    job.title = title;
    [self.queue add:job];
    __block NSUInteger finished = 0;
    NCBackground(^{
        NSError *error;
        for (NSUInteger i = 0; i < count && job.state != NCJobCancelled; i++) {
            while (job.state == NCJobPaused) usleep(100000);
            job.current = name(i);
            if (!work(i, &error)) break;
            finished++;
            job.fraction = (double)finished / count;
        }
        if (job.state == NCJobCancelled) return;
        job.detail = error ? error.localizedDescription : @"";
        job.state = error ? NCJobFailed : NCJobDone;
    }, ^{ [self reloadBoth]; });
}

- (void)download:(NSArray<NCItem *> *)items from:(NCSite *)site to:(NSString *)folder {
    NSArray<NCItem *> *files = [items filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NCItem *it, NSDictionary *b) { return !it->isFolder; }]];
    if (files.count < items.count) [self toast:L(@"Only files are transferred, folders are skipped.")];
    if (!files.count) return;
    [self network:[NSString stringWithFormat:L(@"Download: %@"), Describe([files valueForKey:@"path"])] count:files.count
             name:^(NSUInteger i) { return files[i]->name; }
             work:^BOOL(NSUInteger i, NSError **error) {
        return [NCRemote download:files[i].path from:site to:[NCFileOps freePathFor:[folder stringByAppendingPathComponent:files[i]->name]] error:error];
    }];
}

- (void)upload:(NSArray<NSString *> *)paths to:(NCPlace *)place {
    NSArray<NSString *> *files = [paths filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *p, NSDictionary *b) { return ![NCFileOps isFolder:p]; }]];
    if (files.count < paths.count) [self toast:L(@"Only files are transferred, folders are skipped.")];
    if (!files.count) return;
    void (^start)(void) = ^{
        [self network:[NSString stringWithFormat:L(@"Upload: %@"), Describe(files)] count:files.count
                 name:^(NSUInteger i) { return files[i].lastPathComponent; }
                 work:^BOOL(NSUInteger i, NSError **error) { return [NCRemote upload:files[i] to:place.path on:place.site error:error]; }];
    };
    // A server replaces files without asking.
    NSMutableSet *existing = [NSMutableSet set];
    for (NCItem *it in (self.active.place == place ? self.active : self.other).allItems) [existing addObject:it->name];
    [existing intersectSet:[NSSet setWithArray:[files valueForKey:@"lastPathComponent"]]];
    if (!existing.count) { start(); return; }
    NCAsk(self.window, L(@"Replace files on the server?"), [existing.allObjects componentsJoinedByString:@"\n"],
          @[L(@"Replace"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) start(); });
}

- (void)duplicate:(id)sender {
    NSArray *paths = [self.localTargets valueForKey:@"path"];
    if (!paths.count) return;
    if (self.active.place.found) { [self toast:L(@"Open the folder of the file first.")]; return; }
    [self startTransfer:paths to:self.active.path move:NO conflict:NCConflictKeepBoth];
}

#pragma mark Clipboard

- (void)copy:(id)sender {
    NSMutableArray *urls = [NSMutableArray array];
    for (NCItem *it in self.localTargets) [urls addObject:[NSURL fileURLWithPath:it.path]];
    if (!urls.count) return;
    cutChange = -1;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:urls];
    [self toast:[NSString stringWithFormat:L(@"Copied: %@"), Describe([urls valueForKey:@"path"])]];
}

- (void)cut:(id)sender {
    if (!self.active.targets.count) return;
    [self copy:sender];
    cutChange = NSPasteboard.generalPasteboard.changeCount;
    [self toast:L(@"Cut. Paste moves the files.")];
}

- (void)pasteMoving:(BOOL)move {
    NSArray *urls = [NSPasteboard.generalPasteboard readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSArray<NSString *> *paths = [urls valueForKey:@"path"];
    if (!paths.count) { [self toast:L(@"There are no files on the clipboard.")]; return; }
    if (self.active.place.site) { [self upload:paths to:self.active.place]; return; }
    if (self.active.place.found) return;
    NSString *folder = self.active.path;
    BOOL same = [NCFileOps isSameFile:paths[0].stringByDeletingLastPathComponent as:folder];
    if (same && move) return;
    if (same) [self startTransfer:paths to:folder move:NO conflict:NCConflictKeepBoth];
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
    NCCopyText([paths componentsJoinedByString:@"\n"]);
    [self toast:L(@"Path copied.")];
}

#pragma mark Creating, renaming, deleting

- (void)create:(NSString *)title value:(NSString *)value make:(BOOL (^)(NSString *path, NSError **error))make {
    if (![self requireLocal:self.active] || self.active.place.found) return;
    NCPanel *panel = self.active;
    NSString *folder = panel.path;
    NCPrompt(self.window, title, folder, value, L(@"Create"), NO, ^(NSString *name) {
        NSError *error = [NCFileOps validateName:name];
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
        return [NCFileOps createEmptyFile:path error:error] && (([NCEditor open:path error:error]), YES);
    }];
}

- (void)newFolder:(id)sender {
    [self create:L(@"New folder") value:L(@"New folder") make:^BOOL(NSString *path, NSError **error) {
        return [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:error];
    }];
}

- (void)rename:(id)sender {
    NSArray<NCItem *> *targets = self.localTargets;
    if (!targets) return;
    if (targets.count > 1) { [NSApp sendAction:@selector(multiRename:) to:self from:nil]; return; }
    NCItem *it = targets[0];
    NCPanel *panel = self.active;
    NCPrompt(self.window, L(@"Rename"), it->name, it->name, L(@"Rename"), NO, ^(NSString *name) {
        if ([name isEqualToString:it->name]) return;
        NSError *error = [NCFileOps validateName:name];
        NSString *path = [it->directory stringByAppendingPathComponent:name];
        if (!error) [NCFileOps rename:it.path to:path error:&error];
        if (error) { [self refuse:error]; return; }
        NCAction *action = [NCAction title:[NSString stringWithFormat:@"%@: %@", L(@"Rename"), it->name]];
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
        NCAction *action = [NCAction title:[NSString stringWithFormat:@"%@: %@", L(@"Move to Trash"), Describe(paths)]];
        NCBackground(^{ NSError *e; [NCFileOps remove:paths permanently:permanently action:action error:&e]; error = e; }, ^{
            for (NSString *p in paths) [NCDirectory invalidateSizeOf:p];
            [self.history record:action];
            [self reloadBoth];
            if (error) [self refuse:error];
            else [self toast:[NSString stringWithFormat:permanently ? L(@"Deleted: %@") : L(@"Moved to Trash: %@"), Describe(paths)]];
        });
    };
    if (!permanently && ![NSUserDefaults.standardUserDefaults boolForKey:@"confirmDelete"]) { start(); return; }
    NSString *names = [[[paths valueForKey:@"lastPathComponent"] subarrayWithRange:NSMakeRange(0, MIN(paths.count, 8u))] componentsJoinedByString:@"\n"];
    if (paths.count > 8) names = [names stringByAppendingString:@"\n…"];
    if (permanently) names = [names stringByAppendingFormat:@"\n\n%@", L(@"This cannot be undone.")];
    NCAsk(self.window, [NSString stringWithFormat:permanently ? L(@"Delete permanently: %@?") : L(@"Move to Trash: %@?"), Describe(paths)], names,
          @[permanently ? L(@"Delete") : L(@"Move to Trash"), L(@"Cancel")], permanently, ^(NSInteger i) { if (!i) start(); });
}

- (void)moveToTrash:(id)sender { [self deletePaths:[self.localTargets valueForKey:@"path"] permanently:NO]; }
- (void)deleteForever:(id)sender { [self deletePaths:[self.localTargets valueForKey:@"path"] permanently:YES]; }

- (void)setTag:(NSMenuItem *)sender {
    NSError *error;
    for (NCItem *it in self.localTargets)
        if (![[NSURL fileURLWithPath:it.path] setResourceValue:@(sender.tag) forKey:NSURLLabelNumberKey error:&error]) break;
    [self refuse:error];
    [self reloadBoth];
}

#pragma mark Archives, parts, encryption

- (void)pack:(id)sender {
    NSArray<NCItem *> *targets = self.localTargets;
    if (!targets) return;
    NSArray<NSString *> *paths = [targets valueForKey:@"path"];
    NSString *folder = targets[0]->directory;
    for (NCItem *it in targets)
        if (![it->directory isEqualToString:folder]) { [self toast:L(@"Files from one folder can be packed together.")]; return; }
    NSString *name = targets.count == 1 ? (targets[0]->isFolder ? targets[0]->name : targets[0]->name.stringByDeletingPathExtension) : folder.lastPathComponent;
    NCPrompt(self.window, L(@"Pack to ZIP"), Describe(paths), [name stringByAppendingString:@".zip"], L(@"Pack"), NO, ^(NSString *value) {
        if (![value.pathExtension.lowercaseString isEqualToString:@"zip"]) value = [value stringByAppendingString:@".zip"];
        NSError *invalid = [NCFileOps validateName:value];
        if (invalid) { [self refuse:invalid]; return; }
        NSString *zip = [folder stringByAppendingPathComponent:value];
        [self run:L(@"Packing…") work:^NSString *(NSError **error) {
            if (![NCArchive pack:paths to:zip error:error]) return nil;
            [self created:zip title:[NSString stringWithFormat:@"%@: %@", L(@"Pack to ZIP"), value]];
            return [NSString stringWithFormat:L(@"Packed: %@ (%@)"), value, [NCItem itemAtPath:zip].sizeText];
        }];
    });
}

- (void)unpack:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path;
    NSString *folder = [NCFileOps freePathFor:path.stringByDeletingPathExtension];
    if ([folder isEqualToString:path]) folder = [NCFileOps freePathFor:[path stringByAppendingString:@" folder"]];
    [self run:L(@"Unpacking…") work:^NSString *(NSError **error) {
        if ([NCArchive unpack:path entry:nil to:folder error:error]) {
            NSString *text = [NSString stringWithFormat:L(@"Unpacked to: %@"), folder.lastPathComponent];
            [self created:folder title:text];
            return text;
        }
        rmdir(folder.fileSystemRepresentation);   // only when nothing came out
        return nil;
    }];
}

- (void)splitFile:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *folder = it->directory;
    NCPrompt(self.window, L(@"Split file"), L(@"Size of one part in MB:"), @"100", L(@"Split"), NO, ^(NSString *value) {
        double mb = [value stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
        if (mb <= 0 || mb > 1e6) { [self toast:L(@"Enter a number of megabytes.")]; return; }
        [self run:L(@"Splitting…") work:^NSString *(NSError **error) {
            NSUInteger n = [NCTools split:path into:folder partSize:(int64_t)(mb * 1048576) error:error];
            return n ? [NSString stringWithFormat:L(@"Parts created: %lu"), n] : nil;
        }];
    });
}

- (void)joinFiles:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *target = [NCFileOps freePathFor:path.stringByDeletingPathExtension];
    [self run:L(@"Joining…") work:^NSString *(NSError **error) {
        NSUInteger n = [NCTools join:path to:target error:error];
        return n ? [NSString stringWithFormat:L(@"Joined %lu parts: %@"), n, target.lastPathComponent] : nil;
    }];
}

- (void)encrypt:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *target = [NCFileOps freePathFor:[path stringByAppendingString:@".ncenc"]];
    NCPrompt(self.window, L(@"Encrypt with AES-256"), L(@"Password. There is no way to recover it."), nil, L(@"Continue"), YES, ^(NSString *password) {
        NCPrompt(self.window, L(@"Repeat the password"), it->name, nil, L(@"Encrypt"), YES, ^(NSString *again) {
            if (![again isEqualToString:password]) { [self toast:L(@"The passwords differ.")]; return; }
            [self run:L(@"Encrypting…") work:^NSString *(NSError **error) {
                return [NCTools encrypt:path to:target password:password error:error] ? [NSString stringWithFormat:L(@"Encrypted: %@. The original stays."), target.lastPathComponent] : nil;
            }];
        });
    });
}

- (void)decrypt:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    if (![it->extension isEqualToString:@"NCENC"]) { [self toast:L(@"Select an .ncenc file.")]; return; }
    NSString *path = it.path, *target = [NCFileOps freePathFor:path.stringByDeletingPathExtension];
    NCPrompt(self.window, L(@"Decrypt"), it->name, nil, L(@"Decrypt"), YES, ^(NSString *password) {
        [self run:L(@"Decrypting…") work:^NSString *(NSError **error) {
            return [NCTools decrypt:path to:target password:password error:error] ? [NSString stringWithFormat:L(@"Decrypted: %@"), target.lastPathComponent] : nil;
        }];
    });
}

#pragma mark Checksums and lists

- (void)checksums:(id)sender {
    NSArray<NCItem *> *targets = self.localTargets;
    if (!targets) return;
    [self toast:L(@"Calculating…")];
    NSMutableString *text = [NSMutableString string];
    NCBackground(^{
        for (NCItem *it in targets) {
            if (it->isFolder) continue;
            NSString *md5;
            NSError *error;
            NSString *sha = [NCTools sha256:it.path md5:&md5 error:&error];
            [text appendFormat:@"%@\n", it->name];
            if (sha) [text appendFormat:@"  SHA-256  %@\n  MD5      %@\n\n", sha, md5]; else [text appendFormat:@"  %@\n\n", error.localizedDescription];
        }
    }, ^{
        if (text.length) NCShowText(self.window, L(@"Checksums"), text);
        else [self toast:L(@"Select files, not folders.")];
    });
}

- (void)createManifest:(id)sender {
    if (![self requireLocal:self.active] || self.active.place.found) return;
    NSString *folder = self.active.path, *target = [NCFileOps freePathFor:[folder stringByAppendingPathComponent:@"checksums.sha256"]];
    [self run:L(@"Calculating…") work:^NSString *(NSError **error) {
        NSInteger n = [NCTools createManifest:target forFolder:folder error:error];
        return n < 0 ? nil : [NSString stringWithFormat:L(@"%@, files: %ld"), target.lastPathComponent, (long)n];
    }];
}

- (void)verifyManifest:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path;
    __block NSUInteger ok, failed, missing;
    __block NSError *error;
    __block BOOL read;
    [self toast:L(@"Checking…")];
    NCBackground(^{ NSError *e; read = [NCTools verifyManifest:path ok:&ok failed:&failed missing:&missing error:&e]; error = e; }, ^{
        if (!read) { [self refuse:error]; return; }
        NCAlert(self.window, failed || missing ? L(@"Some files differ.") : L(@"All files are intact."),
                [NSString stringWithFormat:L(@"Correct: %lu\nChanged: %lu\nMissing: %lu"), ok, failed, missing]);
    });
}

- (void)exportList:(id)sender {
    NSArray<NCItem *> *items = self.active.targets.count > 1 ? self.active.targets : self.active.items;
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSPopUpButton *format = [NSPopUpButton new];
    [format addItemsWithTitles:@[@"csv", @"md", @"txt"]];
    panel.nameFieldStringValue = [NSString stringWithFormat:L(@"%@ - files"), self.active.path.lastPathComponent];
    format.frame = NSMakeRect(0, 0, 100, 30);
    panel.accessoryView = format;
    panel.directoryURL = self.active.place.site ? nil : [NSURL fileURLWithPath:self.active.path];
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse r) {
        if (r != NSModalResponseOK) return;
        NSString *type = format.titleOfSelectedItem, *path = panel.URL.path;
        // Adding the extension could name a file the save panel has not asked about.
        if (![path.pathExtension.lowercaseString isEqualToString:type]) path = [NCFileOps freePathFor:[path stringByAppendingPathExtension:type]];
        NSError *error;
        [[NCTools export:items format:type] writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error];
        if (error) [self refuse:error]; else [self toast:[NSString stringWithFormat:L(@"Saved: %@"), path.lastPathComponent]];
        [self reloadBoth];
    }];
}

#pragma mark Selecting and comparing

- (void)selectPattern:(id)sender {
    NCPrompt(self.window, L(@"Select by pattern"), L(@"Examples: *.jpg   photo?.png   >10MB   <50KB"), @"*.*", L(@"Select"), NO, ^(NSString *pattern) {
        [self.active markWhere:^BOOL(NCItem *it) { return it->marked || [NCTools item:it matches:pattern]; }];
    });
}
- (void)deselectPattern:(id)sender {
    NCPrompt(self.window, L(@"Deselect by pattern"), L(@"Examples: *.jpg   photo?.png   >10MB   <50KB"), @"*.*", L(@"Deselect"), NO, ^(NSString *pattern) {
        NSSet *chosen = [NSSet setWithArray:self.active.targets];
        [self.active markWhere:^BOOL(NCItem *it) { return [chosen containsObject:it] && ![NCTools item:it matches:pattern]; }];
    });
}

- (void)invertSelection:(id)sender {
    NSSet *chosen = [NSSet setWithArray:self.active.targets];
    [self.active markWhere:^BOOL(NCItem *it) { return ![chosen containsObject:it]; }];
}

- (void)toggleFlat:(id)sender { [self.active toggleFlat]; }

- (void)comparePanels:(id)sender {
    if (self.left.place.flat || self.right.place.flat) { [self toast:L(@"Turn off the list of all files first.")]; return; }
    NSArray<NCItem *> *left = self.left.items, *right = self.right.items;
    BOOL shown = NO;
    for (NSArray *list in @[left, right]) for (NCItem *it in list) { shown |= it->compare != NCCompareNone; it->compare = NCCompareNone; }
    if (shown) [self toast:L(@"Comparison off.")];
    else {
        NSUInteger onlyLeft, onlyRight, different;
        [NCDirectory compare:left with:right uniqueLeft:&onlyLeft uniqueRight:&onlyRight different:&different];
        [self toast:!(onlyLeft + onlyRight + different) ? L(@"Both panels hold the same files.")
            : [NSString stringWithFormat:L(@"Only left: %lu · only right: %lu (green) · different: %lu (blue is newer)"), onlyLeft, onlyRight, different]];
    }
    [self.left redraw];
    [self.right redraw];
}

- (void)diffFiles:(id)sender {
    NCItem *l = self.left.cursor, *r = self.right.cursor;
    if (![self requireLocal:self.left] || ![self requireLocal:self.right]) return;
    if (!l || !r || l->isFolder || r->isFolder) { [self toast:L(@"Select a file in each panel.")]; return; }
    NSString *left = l.path, *right = r.path;
    __block NSError *error;
    __block NSString *text;
    NCBackground(^{ NSError *e; text = [NCTools differenceBetween:left and:right error:&e]; error = e; }, ^{
        if (error) [self refuse:error];
        else if (!text) [self toast:L(@"The files are identical.")];
        else NCShowText(self.window, [NSString stringWithFormat:@"%@ ↔ %@", left.lastPathComponent, right.lastPathComponent], text);
    });
}

- (void)folderSizes:(id)sender {
    if (![self requireLocal:self.active]) return;
    [self toast:L(@"Calculating folder sizes…")];
    [NCDirectory invalidateSizeOf:self.active.path];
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
    if (![self requireLocal:self.active]) return;
    if ([command isEqualToString:@"cd"] || [command hasPrefix:@"cd "]) {
        NSString *folder = [[command substringFromIndex:2] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \"'"]].stringByExpandingTildeInPath;
        if (!folder.length) folder = NSHomeDirectory();
        [self.active go:folder.absolutePath ? folder : [self.active.path stringByAppendingPathComponent:folder]];
        [self.active focusList];
    } else [NCProcess runInTerminal:command folder:self.active.path];
}

#pragma mark Panels and view

- (void)newTab:(id)sender { [self.active newTab:nil]; }
- (void)closeTab:(id)sender { [self.active closeTab]; }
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
- (void)refresh:(id)sender { [NCDirectory invalidateSizeOf:self.active.path]; [self.active reload]; }
- (void)sortBy:(NSMenuItem *)sender { [self.active sortBy:sender.tag]; }
- (void)sameFolder:(id)sender { [self.other goTo:self.active.place select:nil]; }

- (void)swapPanels:(id)sender {
    NCPlace *left = self.left.place, *right = self.right.place;
    [self.left goTo:right select:nil];
    [self.right goTo:left select:nil];
}

- (void)toggleBookmark:(id)sender {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *saved = [[d stringArrayForKey:@"bookmarks"] mutableCopy] ?: [NSMutableArray array];
    NSString *path = self.active.path;
    if ([saved containsObject:path]) [saved removeObject:path]; else if ([self requireLocal:self.active]) [saved addObject:path];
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
    [NCTheme use:dark ? @"Light" : @"Dark"];
    [self rebuild];
}

- (void)useTheme:(NSMenuItem *)sender { [NCTheme use:sender.representedObject]; [self rebuild]; }
- (void)useLanguage:(NSMenuItem *)sender { NCLanguage.current = sender.representedObject; [self rebuild]; }

#pragma mark Network and help

- (void)connectSMB:(id)sender {
    NCPrompt(self.window, L(@"Connect to a Windows share"), L(@"\\\\server\\share or smb://server/share"), @"smb://", L(@"Connect"), NO, ^(NSString *text) {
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
    NSDictionary *look = @{ NSForegroundColorAttributeName: NCTheme.quiet, NSFontAttributeName: [NSFont systemFontOfSize:11], NSParagraphStyleAttributeName: middle };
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
    NCGrid *grid = [[NCGrid alloc] initWithColumns:@[L(@"Command"), L(@"Keys")] widths:@[@330, @170] checkable:NO];
    grid.rows = rows;
    [grid hint:@"keyboard" text:L(@"Nothing found")];
    NSSearchField *search = [NSSearchField new];
    search.placeholderString = L(@"Search");
    NCFieldWatcher *watcher = [NCFieldWatcher new];
    watcher.changed = ^{
        NSString *text = search.stringValue;
        grid.rows = !text.length ? rows : [rows filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSArray *row, NSDictionary *b) {
            return [row[0] localizedStandardContainsString:text] || [row[1] localizedStandardContainsString:text];
        }]];
    };
    search.delegate = watcher;
    __block __weak NSWindow *sheet;
    sheet = NCSheet(self.window, @"keyboard", L(@"Keyboard shortcuts"), NCColumn(@[search, grid,
        NCNote(L(@"On a MacBook hold fn for F1–F12, unless System Settings › Keyboard says otherwise.")),
        NCNote(L(@"The Ctrl shortcuts of the Windows version (Ctrl+H, Q, F, R, D, T, W) work in the panels too.")),
        NCNote(L(@"Dragging copies; hold Shift or ⌘ to move."))]), NSMakeSize(560, 520), @[
        [NCButton title:L(@"Close") run:^{ (void)watcher; NCEndSheet(sheet); }]]);
    [sheet makeFirstResponder:search];
}

- (void)shortcutsOf:(NSMenu *)menu add:(void (^)(NSString *title, NSString *key))add {
    NSString *title;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) { [self shortcutsOf:item.submenu add:add]; continue; }
        if (item.title.length) title = item.title;   // an alias has no title and follows its command
        if (item.keyEquivalent.length && [self respondsToSelector:item.action]) add(title, NCShortcutText(item));
    }
}
@end
