// The window that brings a repository from a server, or begins one in a folder.
#import "MGGitClone.h"
#import "MGGitWork.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGProcess.h"
#import "MGSpace.h"
#import "MGVisuals.h"

@implementation MGMain (GitBegin)

/// What was copied on the page of the repository. macOS asks the user before a program may look at the clipboard by itself,
/// and that question would come before the window is even seen. So it is looked at only where nobody is asked.
static NSString *Copied(void) {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    if (@available(macOS 15.4, *)) if (board.accessBehavior != NSPasteboardAccessBehaviorAlwaysAllow) return nil;
    NSString *text = [board stringForType:NSPasteboardTypeString];
    return [MGGitClone isLikely:text] ? [MGGitClone address:text wrong:NULL] : nil;
}

- (void)cloneRepository:(id)sender {
    __block BOOL has = NO;
    MGBackground(^{ has = MGGitProgram.find != nil; }, ^{
        if (has) [self cloneFrom:Copied()]; else [MGGitWork howToInstallIn:self.window];
    });
}

- (void)cloneFrom:(NSString *)copied {
    MGPanel *panel = self.active;
    // One repository inside of another is seldom what is wanted, so the new one goes beside it.
    NSString *here = panel.repo ? panel.repo.place.root.stringByDeletingLastPathComponent : [MGSpaces of:panel.path] ? NSHomeDirectory() : panel.path;
    NSTextField *address = MGField(@"", @"https://github.com/…", 340), *folder = MGField(here.stringByAbbreviatingWithTildeInPath, nil, 240), *name = MGField(@"", nil, 240);
    NSTextField *note = MGNote(@"");
    note.textColor = MGTheme.current.bad;
    [note setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];   // the room for it is always there
    __block __weak NSWindow *sheet;
    NSString *(^place)(void) = ^NSString * {
        NSString *path = [folder.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].stringByExpandingTildeInPath;
        BOOL isFolder = NO;
        if (path.absolutePath && [NSFileManager.defaultManager fileExistsAtPath:path isDirectory:&isFolder] && isFolder) return path;
        note.stringValue = L(@"This folder is not there now.");
        [sheet makeFirstResponder:folder];
        return nil;
    };
    MGButton *choose = [MGButton title:L(@"Choose…") run:^{
        NSOpenPanel *open = [NSOpenPanel openPanel];
        open.canChooseFiles = NO;
        open.canChooseDirectories = open.canCreateDirectories = YES;
        [open beginSheetModalForWindow:sheet completionHandler:^(NSModalResponse answer) { if (answer == NSModalResponseOK) folder.stringValue = open.URL.path.stringByAbbreviatingWithTildeInPath; }];
    }];
    // The name follows the address until somebody writes another one.
    __block NSString *own = @"";
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    watcher.changed = ^{
        note.stringValue = @"";
        if (![name.stringValue isEqualToString:own]) return;
        NSString *url = [MGGitClone address:address.stringValue wrong:NULL];
        name.stringValue = own = url ? [MGGitClone nameOf:url] : @"";
    };
    address.delegate = folder.delegate = watcher;
    MGButton *start = [MGButton title:L(@"Clone") run:^{
        (void)watcher;
        MGGitWrong wrong;
        NSString *url = [MGGitClone address:address.stringValue wrong:&wrong];
        if (!url) {
            note.stringValue = wrong == MGGitHasPassword ? L(@"Take the password out of the address. Git would keep it in a file that anybody can read, and asks for it by itself.")
                : L(@"Enter an address that begins with https:// or ssh://, or like git@server:path.");
            [sheet makeFirstResponder:address];
            return;
        }
        NSString *called = [name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!called.length || [called containsString:@"/"] || [@[@".", @".."] containsObject:called]) { note.stringValue = L(@"Enter a name."); [sheet makeFirstResponder:name]; return; }
        NSString *into = place();
        if (!into) return;
        NSString *to = [into stringByAppendingPathComponent:called];
        if ([MGFileOps exists:to]) { note.stringValue = [NSString stringWithFormat:L(@"“%@” already exists."), called]; [sheet makeFirstResponder:name]; return; }
        MGEndSheet(sheet);
        [self clone:url to:to in:panel];
    }];
    MGButton *create = [MGButton title:L(@"Create Here") run:^{
        NSString *into = place();
        if (!into) return;
        MGEndSheet(sheet);
        [self beginIn:into in:panel];
    }];
    NSBox *line = [NSBox new];
    line.boxType = NSBoxSeparator;
    NSTextField *or = MGNote(L(@"Or begin a new repository in this folder, with the files that are in it."));
    [or setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *second = MGRow(@[MGNamed(L(@"Into Folder"), folder), choose, MGNamed(L(@"Name"), name)]);
    second.alignment = NSLayoutAttributeBottom;
    sheet = MGSheet(self.window, @"square.and.arrow.down.on.square", L(@"Clone Repository"), MGColumn(@[MGNamed(L(@"Address"), address), second, note, line, MGRow(@[or, create])]), NSMakeSize(600, 300),
                    @[start, [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); }]]);
    if (copied) { address.stringValue = copied; watcher.changed(); }
    [sheet makeFirstResponder:address];
}

/// Work with a server that has no window of its own: it is seen in the list of jobs, and can be stopped there.
- (void)job:(NSString *)title of:(NSString *)name do:(BOOL (^)(MGGitStop stop, MGGitProgress progress, NSError **error))work then:(void (^)(BOOL done, NSError *error))then {
    MGJob *job = [MGJob new];
    job.area = @"git";
    job.title = [NSString stringWithFormat:@"%@: %@", title, name];
    job.symbol = @"arrow.down.circle.fill";
    job.cannotPause = YES;
    [self.queue add:job];
    __block BOOL done = NO;
    __block NSError *error;
    MGBackground(^{
        NSError *e;
        done = work(^{ return (BOOL)(job.state == MGJobCancelled); }, ^(MGGitStep step, int percent) {
            job.fraction = MAX(0, percent) / 100.0;
            job.current = @[L(@"Preparing…"), L(@"Receiving…"), L(@"Sending…"), L(@"Finishing…")][step];
        }, &e);
        error = e;
        if (!done && !([e.domain isEqualToString:MGGitDomain] && e.code == MGGitCancelled)) [job report:MGErrorFrom(L(@"Git could not do this."), e)];
        [job endWithDetail:done ? [NSString stringWithFormat:L(@"Cloned: %@"), name] : nil];
    }, ^{ then(done, error); });
}

- (void)clone:(NSString *)url to:(NSString *)folder in:(MGPanel *)panel {
    NSString *name = folder.lastPathComponent;
    [self job:L(@"Clone") of:name do:^BOOL(MGGitStop stop, MGGitProgress progress, NSError **error) {
        return [MGGitClone clone:url to:folder program:MGGitProgram.find stop:stop progress:progress error:error];
    } then:^(BOOL done, NSError *error) {
        if (!done) { [MGGitWork explain:error clone:url in:self.window again:^{ [self clone:url to:folder in:panel]; }]; return; }
        [panel goTo:[MGPlace path:folder] select:nil];
        [self toast:[NSString stringWithFormat:L(@"Cloned: %@"), name] symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
        [self offerSubmodules:folder];
    }];
}

/// They come from addresses that the authors of the repository have written, so they wait for a yes.
- (void)offerSubmodules:(NSString *)folder {
    __block MGGitLook *look;
    __block BOOL wants = NO, safe = NO;
    MGBackground(^{
        look = [MGGitLook at:folder];
        MGGit *git = look ? [[MGGit alloc] initWithPlace:look.place program:MGGitProgram.find trust:MGGitTrust.shared] : nil;
        wants = git.hasSubmodules;
        safe = git.isSafeForSubmodules;
    }, ^{
        if (!wants) return;
        MGGitRepo *repo = [MGGitRepo with:look];
        NSString *text = L(@"This repository uses others inside of it (submodules). They can be brought from their servers too.");
        if (!safe) text = [NSString stringWithFormat:@"%@\n\n%@", text, L(@"This version of Git had a known hole in this: a hostile repository could write outside of its folder. Bring them only from people you trust, and keep the system up to date.")];
        MGAsk(self.window, L(@"Submodules"), text, @[L(@"Bring Them"), L(@"Not Now")], !safe, ^(NSInteger i) { if (!i) [self getSubmodules:repo]; });
    });
}
- (void)getSubmodules:(MGGitRepo *)repo {
    MGGit *git = repo.git;
    [self job:L(@"Submodules") of:repo.place.root.lastPathComponent do:^BOOL(MGGitStop stop, MGGitProgress progress, NSError **error) { return [git getSubmodules:stop progress:progress error:error]; } then:^(BOOL done, NSError *error) {
        [repo refresh];
        [self reloadBoth];
        if (!done) [MGGitWork explain:error of:repo in:self.window again:^{ [self getSubmodules:repo]; }];
    }];
}

- (void)beginIn:(NSString *)folder in:(MGPanel *)panel {
    __block NSString *taken;
    __block NSError *error;
    __block BOOL done = NO;
    MGBackground(^{ NSError *e; NSString *t; done = [MGGitClone create:folder program:MGGitProgram.find taken:&t error:&e]; error = e; taken = t; }, ^{
        if (taken) { MGAlert(self.window, [NSString stringWithFormat:L(@"This folder already belongs to a repository: %@"), taken.stringByAbbreviatingWithTildeInPath], nil); return; }
        if (!done) { [MGGitWork explain:error clone:nil in:self.window again:nil]; return; }
        if ([panel.path isEqualToString:folder]) [panel reload]; else [panel goTo:[MGPlace path:folder] select:nil];
        [self toast:L(@"The repository is ready. Your first commit begins its history.") symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
    });
}
@end
