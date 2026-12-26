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
    return paths.count == 1 ? paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items", @"elementy: %lu"), paths.count];
}

@implementation NCMain (Commands)

- (BOOL)requireLocal:(NCPanel *)panel {
    if (!panel.place.site) return YES;
    [self toast:L(@"This works on local folders only.", @"To działa tylko na folderach lokalnych.")];
    return NO;
}

- (NSArray<NCItem *> *)localTargets {
    if (![self requireLocal:self.active]) return nil;
    NSArray *targets = self.active.targets;
    if (targets.count) return targets;
    [self toast:L(@"Select a file or folder first.", @"Najpierw zaznacz plik lub folder.")];
    return nil;
}

/// The only selected file, for commands that take one.
- (NCItem *)localFile {
    NSArray<NCItem *> *targets = self.localTargets;
    if (!targets) return nil;
    if (targets.count == 1 && !targets[0]->isFolder) return targets[0];
    [self toast:L(@"Select one file.", @"Zaznacz jeden plik.")];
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
        [self toast:L(@"Reading the folder…", @"Czytam folder…")];
        NCBackground(^{ text = NCFolderSummary(path); }, ^{ NCShowText(self.window, path.lastPathComponent, text); });
    } else if ([NCPlayer canPlay:it.path]) [NCPlayer open:it.path];
    else [self togglePreviewPanel];
}

- (void)quickLook:(id)sender {
    NCItem *it = self.active.cursor;
    BOOL open = QLPreviewPanel.sharedPreviewPanelExists && QLPreviewPanel.sharedPreviewPanel.visible;
    if (!open && it && !it->isParent && !it->isRemote && it->isFolder && !it->isPackage) { [self view:sender]; return; }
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
    if (it->size > 2 << 20) { [self toast:L(@"Files over 2 MB open in the viewer.", @"Pliki ponad 2 MB otwierają się w podglądzie.")]; [self togglePreviewPanel]; return; }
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

#pragma mark Copying and moving

- (void)transfer:(NSArray<NSString *> *)paths to:(NSString *)folder move:(BOOL)move {
    if (!paths.count) return;
    void (^start)(NCConflict) = ^(NCConflict conflict) {
        NSInteger buffer = [NSUserDefaults.standardUserDefaults integerForKey:@"bufferKB"];
        NCJob *job = [NCTransfer transfer:paths to:folder move:move conflict:conflict bufferKB:buffer completion:^(NCJob *done) {
            [NCDirectory invalidateSizeOf:folder];
            if (move) for (NSString *p in paths) [NCDirectory invalidateSizeOf:p];
            [self reloadBoth];
        }];
        [self.queue add:job];
    };
    NSArray<NSString *> *conflicts = [NCTransfer conflictsOf:paths in:folder];
    if (!conflicts.count) { start(NCConflictKeepBoth); return; }
    NSString *names = [[conflicts subarrayWithRange:NSMakeRange(0, MIN(conflicts.count, 6u))] componentsJoinedByString:@"\n"];
    if (conflicts.count > 6) names = [names stringByAppendingString:@"\n…"];
    NCAsk(self.window, [NSString stringWithFormat:L(@"“%@” already contains:", @"W „%@” już są:"), folder.lastPathComponent], names,
          @[L(@"Keep both", @"Zachowaj oba"), L(@"Replace", @"Zastąp"), L(@"Skip these", @"Pomiń te"), L(@"Cancel", @"Anuluj")], NO, ^(NSInteger i) {
        const NCConflict choice[] = { NCConflictKeepBoth, NCConflictReplace, NCConflictSkip };
        if (i < 3) start(choice[i]);
    });
}

- (void)sendToOther:(BOOL)move {
    NCPanel *from = self.active, *to = self.other;
    NSArray<NSString *> *paths = from.targetPaths;
    if (!paths.count) { [self toast:L(@"Select a file or folder first.", @"Najpierw zaznacz plik lub folder.")]; return; }
    if (to.place.found) { [self toast:L(@"The other panel shows search results, not a folder.", @"Drugi panel pokazuje wyniki wyszukiwania, a nie folder.")]; return; }
    if (from.place.site || to.place.site) {
        if (move) [self toast:L(@"Moving to or from a server is not supported. Copy instead.", @"Przenoszenie z serwera i na serwer nie jest obsługiwane. Użyj kopiowania.")];
        else if (from.place.site && to.place.site) [self toast:L(@"Copy through a local folder.", @"Kopiuj przez folder lokalny.")];
        else if (to.place.site) [self upload:paths to:to.place];
        else [self download:from.targets from:from.place.site to:to.path];
        return;
    }
    if (!from.place.found && [NCFileOps isSameFile:from.path as:to.path]) {
        [self toast:L(@"Both panels show the same folder.", @"Oba panele pokazują ten sam folder.")];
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
            job.detail = name(i);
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
    if (files.count < items.count) [self toast:L(@"Only files are transferred, folders are skipped.", @"Przesyłane są tylko pliki, foldery są pomijane.")];
    if (!files.count) return;
    [self network:[NSString stringWithFormat:L(@"Download: %@", @"Pobieranie: %@"), Describe([files valueForKey:@"path"])] count:files.count
             name:^(NSUInteger i) { return files[i]->name; }
             work:^BOOL(NSUInteger i, NSError **error) {
        return [NCRemote download:files[i].path from:site to:[NCFileOps freePathFor:[folder stringByAppendingPathComponent:files[i]->name]] error:error];
    }];
}

- (void)upload:(NSArray<NSString *> *)paths to:(NCPlace *)place {
    NSArray<NSString *> *files = [paths filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *p, NSDictionary *b) { return ![NCFileOps isFolder:p]; }]];
    if (files.count < paths.count) [self toast:L(@"Only files are transferred, folders are skipped.", @"Przesyłane są tylko pliki, foldery są pomijane.")];
    if (!files.count) return;
    void (^start)(void) = ^{
        [self network:[NSString stringWithFormat:L(@"Upload: %@", @"Wysyłanie: %@"), Describe(files)] count:files.count
                 name:^(NSUInteger i) { return files[i].lastPathComponent; }
                 work:^BOOL(NSUInteger i, NSError **error) { return [NCRemote upload:files[i] to:place.path on:place.site error:error]; }];
    };
    // A server replaces files without asking.
    NSMutableSet *existing = [NSMutableSet set];
    for (NCItem *it in (self.active.place == place ? self.active : self.other).items) [existing addObject:it->name];
    [existing intersectSet:[NSSet setWithArray:[files valueForKey:@"lastPathComponent"]]];
    if (!existing.count) { start(); return; }
    NCAsk(self.window, L(@"Replace files on the server?", @"Zastąpić pliki na serwerze?"), [existing.allObjects componentsJoinedByString:@"\n"],
          @[L(@"Replace", @"Zastąp"), L(@"Cancel", @"Anuluj")], YES, ^(NSInteger i) { if (!i) start(); });
}

- (void)duplicate:(id)sender {
    NSArray *paths = [self.localTargets valueForKey:@"path"];
    if (!paths.count) return;
    if (self.active.place.found) { [self toast:L(@"Open the folder of the file first.", @"Najpierw otwórz folder pliku.")]; return; }
    [self.queue add:[NCTransfer transfer:paths to:self.active.path move:NO conflict:NCConflictKeepBoth
                                bufferKB:[NSUserDefaults.standardUserDefaults integerForKey:@"bufferKB"] completion:^(NCJob *job) { [self reloadBoth]; }]];
}

#pragma mark Clipboard

- (void)copy:(id)sender {
    NSMutableArray *urls = [NSMutableArray array];
    for (NCItem *it in self.localTargets) [urls addObject:[NSURL fileURLWithPath:it.path]];
    if (!urls.count) return;
    cutChange = -1;
    [NSPasteboard.generalPasteboard clearContents];
    [NSPasteboard.generalPasteboard writeObjects:urls];
    [self toast:[NSString stringWithFormat:L(@"Copied: %@", @"Skopiowano: %@"), Describe([urls valueForKey:@"path"])]];
}

- (void)cut:(id)sender {
    if (!self.active.targets.count) return;
    [self copy:sender];
    cutChange = NSPasteboard.generalPasteboard.changeCount;
    [self toast:L(@"Cut. Paste moves the files.", @"Wycięto. Wklejenie przeniesie pliki.")];
}

- (void)pasteMoving:(BOOL)move {
    NSArray *urls = [NSPasteboard.generalPasteboard readObjectsForClasses:@[NSURL.class] options:@{ NSPasteboardURLReadingFileURLsOnlyKey: @YES }];
    NSArray<NSString *> *paths = [urls valueForKey:@"path"];
    if (!paths.count) { [self toast:L(@"There are no files on the clipboard.", @"W schowku nie ma plików.")]; return; }
    if (self.active.place.site) { [self upload:paths to:self.active.place]; return; }
    if (self.active.place.found) return;
    NSString *folder = self.active.path;
    BOOL same = [NCFileOps isSameFile:paths[0].stringByDeletingLastPathComponent as:folder];
    if (same && move) return;
    if (same) [self.queue add:[NCTransfer transfer:paths to:folder move:NO conflict:NCConflictKeepBoth bufferKB:1024 completion:^(NCJob *j) { [self reloadBoth]; }]];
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
    [self toast:L(@"Path copied.", @"Skopiowano ścieżkę.")];
}

#pragma mark Creating, renaming, deleting

- (void)create:(NSString *)title value:(NSString *)value make:(BOOL (^)(NSString *path, NSError **error))make {
    if (![self requireLocal:self.active] || self.active.place.found) return;
    NCPanel *panel = self.active;
    NSString *folder = panel.path;
    NCPrompt(self.window, title, folder, value, NO, ^(NSString *name) {
        NSError *error = [NCFileOps validateName:name];
        if (!error) make([folder stringByAppendingPathComponent:name], &error);
        if (error) { [self refuse:error]; return; }
        [panel reloadSelecting:name];
        [self.other reload];
    });
}

- (void)newFile:(id)sender {
    [self create:L(@"New file", @"Nowy plik") value:L(@"new.txt", @"nowy.txt") make:^BOOL(NSString *path, NSError **error) {
        return [NCFileOps createEmptyFile:path error:error] && (([NCEditor open:path error:error]), YES);
    }];
}

- (void)newFolder:(id)sender {
    [self create:L(@"New folder", @"Nowy folder") value:L(@"New folder", @"Nowy folder") make:^BOOL(NSString *path, NSError **error) {
        return [NSFileManager.defaultManager createDirectoryAtPath:path withIntermediateDirectories:NO attributes:nil error:error];
    }];
}

- (void)rename:(id)sender {
    NSArray<NCItem *> *targets = self.localTargets;
    if (!targets) return;
    if (targets.count > 1) { [NSApp sendAction:@selector(multiRename:) to:self from:nil]; return; }
    NCItem *it = targets[0];
    NCPanel *panel = self.active;
    NCPrompt(self.window, L(@"Rename", @"Zmień nazwę"), it->name, it->name, NO, ^(NSString *name) {
        if ([name isEqualToString:it->name]) return;
        NSError *error = [NCFileOps validateName:name];
        if (!error) [NCFileOps rename:it.path to:[it->directory stringByAppendingPathComponent:name] error:&error];
        if (error) { [self refuse:error]; return; }
        [panel reloadSelecting:name];
        [self.other reload];
    });
}

- (void)deletePaths:(NSArray<NSString *> *)paths permanently:(BOOL)permanently {
    if (!paths.count) return;
    void (^start)(void) = ^{
        __block NSError *error;
        NCBackground(^{ NSError *e; [NCFileOps remove:paths permanently:permanently error:&e]; error = e; }, ^{
            for (NSString *p in paths) [NCDirectory invalidateSizeOf:p];
            [self reloadBoth];
            if (error) [self refuse:error];
            else [self toast:[NSString stringWithFormat:permanently ? L(@"Deleted: %@", @"Usunięto: %@") : L(@"Moved to Trash: %@", @"W Koszu: %@"), Describe(paths)]];
        });
    };
    if (!permanently && ![NSUserDefaults.standardUserDefaults boolForKey:@"confirmDelete"]) { start(); return; }
    NSString *names = [[[paths valueForKey:@"lastPathComponent"] subarrayWithRange:NSMakeRange(0, MIN(paths.count, 8u))] componentsJoinedByString:@"\n"];
    if (paths.count > 8) names = [names stringByAppendingString:@"\n…"];
    if (permanently) names = [names stringByAppendingString:L(@"\n\nThis cannot be undone.", @"\n\nTego nie można cofnąć.")];
    NCAsk(self.window, [NSString stringWithFormat:permanently ? L(@"Delete permanently: %@?", @"Usunąć trwale: %@?") : L(@"Move to Trash: %@?", @"Przenieść do Kosza: %@?"), Describe(paths)], names,
          @[permanently ? L(@"Delete", @"Usuń") : L(@"Move to Trash", @"Przenieś do Kosza"), L(@"Cancel", @"Anuluj")], permanently, ^(NSInteger i) { if (!i) start(); });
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
        if (![it->directory isEqualToString:folder]) { [self toast:L(@"Files from one folder can be packed together.", @"Razem można spakować pliki z jednego folderu.")]; return; }
    NSString *name = targets.count == 1 ? (targets[0]->isFolder ? targets[0]->name : targets[0]->name.stringByDeletingPathExtension) : folder.lastPathComponent;
    NCPrompt(self.window, L(@"Pack to ZIP", @"Spakuj do ZIP"), Describe(paths), [name stringByAppendingString:@".zip"], NO, ^(NSString *value) {
        if (![value.pathExtension.lowercaseString isEqualToString:@"zip"]) value = [value stringByAppendingString:@".zip"];
        NSError *invalid = [NCFileOps validateName:value];
        if (invalid) { [self refuse:invalid]; return; }
        NSString *zip = [folder stringByAppendingPathComponent:value];
        [self run:L(@"Packing…", @"Pakuję…") work:^NSString *(NSError **error) {
            return [NCArchive pack:paths to:zip error:error] ? [NSString stringWithFormat:L(@"Packed: %@ (%@)", @"Spakowano: %@ (%@)"), value, [NCItem itemAtPath:zip].sizeText] : nil;
        }];
    });
}

- (void)unpack:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path;
    NSString *folder = [NCFileOps freePathFor:path.stringByDeletingPathExtension];
    if ([folder isEqualToString:path]) folder = [NCFileOps freePathFor:[path stringByAppendingString:@" folder"]];
    [self run:L(@"Unpacking…", @"Rozpakowuję…") work:^NSString *(NSError **error) {
        if ([NCArchive unpack:path entry:nil to:folder error:error]) return [NSString stringWithFormat:L(@"Unpacked to: %@", @"Rozpakowano do: %@"), folder.lastPathComponent];
        rmdir(folder.fileSystemRepresentation);   // only when nothing came out
        return nil;
    }];
}

- (void)splitFile:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *folder = it->directory;
    NCPrompt(self.window, L(@"Split file", @"Podziel plik"), L(@"Size of one part in MB:", @"Rozmiar jednej części w MB:"), @"100", NO, ^(NSString *value) {
        double mb = [value stringByReplacingOccurrencesOfString:@"," withString:@"."].doubleValue;
        if (mb <= 0 || mb > 1e6) { [self toast:L(@"Enter a number of megabytes.", @"Wpisz liczbę megabajtów.")]; return; }
        [self run:L(@"Splitting…", @"Dzielę…") work:^NSString *(NSError **error) {
            NSUInteger n = [NCTools split:path into:folder partSize:(int64_t)(mb * 1048576) error:error];
            return n ? [NSString stringWithFormat:L(@"Parts created: %lu", @"Utworzone części: %lu"), n] : nil;
        }];
    });
}

- (void)joinFiles:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *target = [NCFileOps freePathFor:path.stringByDeletingPathExtension];
    [self run:L(@"Joining…", @"Łączę…") work:^NSString *(NSError **error) {
        NSUInteger n = [NCTools join:path to:target error:error];
        return n ? [NSString stringWithFormat:L(@"Joined %lu parts: %@", @"Połączono części (%lu): %@"), n, target.lastPathComponent] : nil;
    }];
}

- (void)encrypt:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path, *target = [NCFileOps freePathFor:[path stringByAppendingString:@".ncenc"]];
    NCPrompt(self.window, L(@"Encrypt with AES-256", @"Zaszyfruj AES-256"), L(@"Password. There is no way to recover it.", @"Hasło. Nie da się go odzyskać."), nil, YES, ^(NSString *password) {
        NCPrompt(self.window, L(@"Repeat the password", @"Powtórz hasło"), it->name, nil, YES, ^(NSString *again) {
            if (![again isEqualToString:password]) { [self toast:L(@"The passwords differ.", @"Hasła są różne.")]; return; }
            [self run:L(@"Encrypting…", @"Szyfruję…") work:^NSString *(NSError **error) {
                return [NCTools encrypt:path to:target password:password error:error] ? [NSString stringWithFormat:L(@"Encrypted: %@. The original stays.", @"Zaszyfrowano: %@. Oryginał zostaje."), target.lastPathComponent] : nil;
            }];
        });
    });
}

- (void)decrypt:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    if (![it->extension isEqualToString:@"NCENC"]) { [self toast:L(@"Select an .ncenc file.", @"Zaznacz plik .ncenc.")]; return; }
    NSString *path = it.path, *target = [NCFileOps freePathFor:path.stringByDeletingPathExtension];
    NCPrompt(self.window, L(@"Decrypt", @"Odszyfruj"), it->name, nil, YES, ^(NSString *password) {
        [self run:L(@"Decrypting…", @"Odszyfrowuję…") work:^NSString *(NSError **error) {
            return [NCTools decrypt:path to:target password:password error:error] ? [NSString stringWithFormat:L(@"Decrypted: %@", @"Odszyfrowano: %@"), target.lastPathComponent] : nil;
        }];
    });
}

#pragma mark Checksums and lists

- (void)checksums:(id)sender {
    NSArray<NCItem *> *targets = self.localTargets;
    if (!targets) return;
    [self toast:L(@"Calculating…", @"Obliczam…")];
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
        if (text.length) NCShowText(self.window, L(@"Checksums", @"Sumy kontrolne"), text);
        else [self toast:L(@"Select files, not folders.", @"Zaznacz pliki, nie foldery.")];
    });
}

- (void)createManifest:(id)sender {
    if (![self requireLocal:self.active] || self.active.place.found) return;
    NSString *folder = self.active.path, *target = [NCFileOps freePathFor:[folder stringByAppendingPathComponent:@"checksums.sha256"]];
    [self run:L(@"Calculating…", @"Obliczam…") work:^NSString *(NSError **error) {
        NSInteger n = [NCTools createManifest:target forFolder:folder error:error];
        return n < 0 ? nil : [NSString stringWithFormat:L(@"%@: %ld files", @"%@, pliki: %ld"), target.lastPathComponent, (long)n];
    }];
}

- (void)verifyManifest:(id)sender {
    NCItem *it = self.localFile;
    if (!it) return;
    NSString *path = it.path;
    __block NSUInteger ok, failed, missing;
    __block NSError *error;
    __block BOOL read;
    [self toast:L(@"Checking…", @"Sprawdzam…")];
    NCBackground(^{ NSError *e; read = [NCTools verifyManifest:path ok:&ok failed:&failed missing:&missing error:&e]; error = e; }, ^{
        if (!read) { [self refuse:error]; return; }
        NCAlert(self.window, failed || missing ? L(@"Some files differ.", @"Niektóre pliki się różnią.") : L(@"All files are intact.", @"Wszystkie pliki są nienaruszone."),
                [NSString stringWithFormat:L(@"Correct: %lu\nChanged: %lu\nMissing: %lu", @"Zgodne: %lu\nZmienione: %lu\nBrakujące: %lu"), ok, failed, missing]);
    });
}

- (void)exportList:(id)sender {
    NSArray<NCItem *> *items = self.active.targets.count > 1 ? self.active.targets : self.active.items;
    NSSavePanel *panel = [NSSavePanel savePanel];
    NSPopUpButton *format = [NSPopUpButton new];
    [format addItemsWithTitles:@[@"csv", @"md", @"txt"]];
    panel.nameFieldStringValue = [self.active.path.lastPathComponent stringByAppendingString:L(@" - files", @" - pliki")];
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
        if (error) [self refuse:error]; else [self toast:[NSString stringWithFormat:L(@"Saved: %@", @"Zapisano: %@"), path.lastPathComponent]];
        [self reloadBoth];
    }];
}

#pragma mark Selecting and comparing

- (void)selectPattern:(id)sender {
    NCPrompt(self.window, L(@"Select by pattern", @"Zaznacz według wzorca"), L(@"Examples: *.jpg   photo?.png   >10MB   <50KB", @"Przykłady: *.jpg   foto?.png   >10MB   <50KB"), @"*.*", NO, ^(NSString *pattern) {
        [self.active selectMatching:^BOOL(NCItem *it) { return [NCTools item:it matches:pattern]; }];
    });
}

- (void)invertSelection:(id)sender {
    NSSet *chosen = [NSSet setWithArray:self.active.targets];
    [self.active selectMatching:^BOOL(NCItem *it) { return ![chosen containsObject:it]; }];
}

- (void)comparePanels:(id)sender {
    NSArray<NCItem *> *left = self.left.items, *right = self.right.items;
    BOOL shown = NO;
    for (NSArray *list in @[left, right]) for (NCItem *it in list) { shown |= it->compare != NCCompareNone; it->compare = NCCompareNone; }
    if (shown) [self toast:L(@"Comparison off.", @"Wyłączono porównanie.")];
    else {
        NSUInteger onlyLeft, onlyRight, different;
        [NCDirectory compare:left with:right uniqueLeft:&onlyLeft uniqueRight:&onlyRight different:&different];
        [self toast:!(onlyLeft + onlyRight + different) ? L(@"Both panels hold the same files.", @"W obu panelach są te same pliki.")
            : [NSString stringWithFormat:L(@"Only left: %lu · only right: %lu (green) · different: %lu (blue is newer)", @"Tylko lewy: %lu · tylko prawy: %lu (zielone) · różne: %lu (niebieski nowszy)"), onlyLeft, onlyRight, different]];
    }
    [self.left redraw];
    [self.right redraw];
}

- (void)diffFiles:(id)sender {
    NCItem *l = self.left.cursor, *r = self.right.cursor;
    if (![self requireLocal:self.left] || ![self requireLocal:self.right]) return;
    if (!l || !r || l->isFolder || r->isFolder) { [self toast:L(@"Select a file in each panel.", @"Zaznacz po jednym pliku w każdym panelu.")]; return; }
    NSString *left = l.path, *right = r.path;
    __block NSError *error;
    __block NSString *text;
    NCBackground(^{ NSError *e; text = [NCTools differenceBetween:left and:right error:&e]; error = e; }, ^{
        if (error) [self refuse:error];
        else if (!text) [self toast:L(@"The files are identical.", @"Pliki są identyczne.")];
        else NCShowText(self.window, [NSString stringWithFormat:@"%@ ↔ %@", left.lastPathComponent, right.lastPathComponent], text);
    });
}

- (void)folderSizes:(id)sender {
    if (![self requireLocal:self.active]) return;
    [self toast:L(@"Calculating folder sizes…", @"Obliczam rozmiary folderów…")];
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
}

- (void)toggleHidden:(id)sender {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    BOOL on = ![d boolForKey:@"showHidden"];
    [d setBool:on forKey:@"showHidden"];
    [self reloadBoth];
    [self toast:on ? L(@"Hidden files are shown.", @"Ukryte pliki są widoczne.") : L(@"Hidden files are not shown.", @"Ukryte pliki nie są widoczne.")];
}

- (void)togglePreview:(id)sender {
    self.preview.hidden = !self.preview.hidden;
    [NSUserDefaults.standardUserDefaults setBool:!self.preview.hidden forKey:@"preview"];
    if (!self.preview.hidden) [self.preview show:self.active.cursor];
}

- (void)toggleDark:(id)sender {
    BOOL dark = [NSApp.effectiveAppearance bestMatchFromAppearancesWithNames:@[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] == NSAppearanceNameDarkAqua;
    [NCTheme use:dark ? @"Light" : @"Dark"];
    [self rebuild];
}

- (void)useTheme:(NSMenuItem *)sender { [NCTheme use:sender.title]; [self rebuild]; }
- (void)useLanguage:(NSMenuItem *)sender { NCLanguage.current = sender.representedObject; [self rebuild]; }

#pragma mark Network and help

- (void)connectSMB:(id)sender {
    NCPrompt(self.window, L(@"Connect to a Windows share", @"Połącz z udziałem Windows"), L(@"\\\\server\\share or smb://server/share", @"\\\\serwer\\udział albo smb://serwer/udział"), @"smb://", NO, ^(NSString *text) {
        text = [text stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
        if ([text hasPrefix:@"//"]) text = [@"smb:" stringByAppendingString:text];
        if (![text hasPrefix:@"smb://"]) text = [@"smb://" stringByAppendingString:text];
        NSURL *url = [NSURL URLWithString:[text stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLQueryAllowedCharacterSet]];
        if (!url.host.length) { [self toast:L(@"Enter the server and the share.", @"Wpisz serwer i udział.")]; return; }
        // macOS asks for the password itself; the share then appears among the volumes of both panels.
        [NSWorkspace.sharedWorkspace openURL:url];
    });
}

- (void)disconnect:(id)sender { [self.active go:NSHomeDirectory()]; }
- (void)openGitHub:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://github.com/MarGib/MarGibFiles"]]; }
- (void)openBlog:(id)sender { [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"https://margib.blogspot.com"]]; }

- (void)about:(id)sender {
    NSAttributedString *credits = [[NSAttributedString alloc] initWithString:[NSString stringWithFormat:@"%@: Mariusz Gibki (MarGib)\ngithub.com/MarGib\nmargib.blogspot.com\n\nGPL-3.0", T(@"AuthorPrefix")]
        attributes:@{ NSForegroundColorAttributeName: NSColor.secondaryLabelColor, NSFontAttributeName: [NSFont systemFontOfSize:11] }];
    [NSApp orderFrontStandardAboutPanelWithOptions:@{ NSAboutPanelOptionCredits: credits, NSAboutPanelOptionVersion: @"" }];
}

- (void)shortcuts:(id)sender {
    NCShowText(self.window, L(@"Keyboard shortcuts", @"Skróty klawiszowe"), L(
        @"On a MacBook hold fn for F1–F12, unless System Settings › Keyboard says otherwise.\n\n"
        "F2  rename            F3  view               F4  edit (⇧F4 new file)\n"
        "F5  copy              F6  move               F7  new folder\n"
        "F8  Trash (⇧F8 delete permanently)           Space  Quick Look\n\n"
        "Tab          other panel           Return       open\n"
        "Backspace    parent folder         ⌘↑           parent folder\n"
        "⇧Space       mark and go down      ⌘A           select all\n"
        "⌥⌘A          select by pattern     ⇧⌘I          invert selection\n"
        "letters      jump to a name        ⌘F           filter\n\n"
        "⌘C ⌘X ⌘V     copy, cut, paste      ⌥⌘V          move here\n"
        "⌘⌫           Trash                 ⌥⌘⌫          delete permanently\n"
        "⌘D           duplicate             ⌥⌘C          copy path\n"
        "⌘T ⌘W        new, close tab        ⌃Tab         next tab\n"
        "⌘[ ⌘]        back, forward         ⌘L           type a path\n"
        "⇧⌘F          search files          ⇧⌘M          rename many\n"
        "⌘K           compare panels        ⇧⌘K          synchronize\n"
        "⇧⌘.          hidden files          ⌥⌘P          preview pane\n"
        "⌘R           refresh               ⌘U           swap panels\n\n"
        "The Ctrl shortcuts of the Windows version (Ctrl+H, Q, F, R, D, T, W) work in the panels too.\n"
        "Dragging copies; hold Shift or ⌘ to move.",
        @"Na MacBooku przytrzymaj fn dla F1–F12, chyba że Ustawienia systemowe › Klawiatura mówią inaczej.\n\n"
        "F2  zmień nazwę       F3  podgląd            F4  edytuj (⇧F4 nowy plik)\n"
        "F5  kopiuj            F6  przenieś           F7  nowy folder\n"
        "F8  Kosz (⇧F8 usuń trwale)                   Spacja  szybki przegląd\n\n"
        "Tab          drugi panel           Return       otwórz\n"
        "Backspace    folder nadrzędny      ⌘↑           folder nadrzędny\n"
        "⇧Spacja      zaznacz i w dół       ⌘A           zaznacz wszystko\n"
        "⌥⌘A          zaznacz wg wzorca     ⇧⌘I          odwróć zaznaczenie\n"
        "litery       skok do nazwy         ⌘F           filtr\n\n"
        "⌘C ⌘X ⌘V     kopiuj, wytnij, wklej ⌥⌘V          przenieś tutaj\n"
        "⌘⌫           Kosz                  ⌥⌘⌫          usuń trwale\n"
        "⌘D           duplikuj              ⌥⌘C          kopiuj ścieżkę\n"
        "⌘T ⌘W        nowa, zamknij kartę   ⌃Tab         następna karta\n"
        "⌘[ ⌘]        wstecz, dalej         ⌘L           wpisz ścieżkę\n"
        "⇧⌘F          szukaj plików         ⇧⌘M          zmień wiele nazw\n"
        "⌘K           porównaj panele       ⇧⌘K          synchronizuj\n"
        "⇧⌘.          ukryte pliki          ⌥⌘P          panel podglądu\n"
        "⌘R           odśwież               ⌘U           zamień panele\n\n"
        "Skróty Ctrl z wersji Windows (Ctrl+H, Q, F, R, D, T, W) też działają w panelach.\n"
        "Przeciąganie kopiuje; z Shift lub ⌘ przenosi."));
}
@end
