#import "MGGitWork.h"
#import "MGGitPill.h"
#import "MGGitWindow.h"
#import "MGGitCare.h"
#import "MGGitJoining.h"
#import "MGGitShelf.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGProcess.h"

NSColor *MGGitColor(void) { return [NSColor colorWithSRGBRed:0.94 green:0.32 blue:0.2 alpha:1]; }

/// Says something about an error, with what can be done about it: [[title, block]]. The words of Git can be read as well.
static void Say(NSWindow *window, NSError *error, NSString *title, NSString *text, NSArray<NSArray *> *actions) {
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (NSArray *a in actions) [titles addObject:a[0]];
    NSString *details = error.gitDetails;
    if (details.length) [titles addObject:L(@"Show Details")];
    [titles addObject:L(@"Close")];
    MGAsk(window, title, text, titles, NO, ^(NSInteger i) {
        if (i < (NSInteger)actions.count) ((MGBlock)actions[i][1])();
        else if (details.length && i == (NSInteger)actions.count) MGShowText(window, L(@"What Git says"), details);
    });
}

@implementation MGGitWork

+ (void)terminalIn:(NSString *)folder {
    [NSWorkspace.sharedWorkspace openURLs:@[[NSURL fileURLWithPath:folder]] withApplicationAtURL:[NSURL fileURLWithPath:@"/System/Applications/Utilities/Terminal.app"]
                            configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:nil];
}

#pragma mark Errors

/// "hook pre-commit", "core.fsmonitor = …", with the folder when it is in a repository inside of this one.
static NSString *ListOf(NSArray<MGGitFound *> *found) {
    enum { Most = 12 };
    NSMutableArray *lines = [NSMutableArray array];
    for (MGGitFound *one in found) {
        if (lines.count == Most) { [lines addObject:@"…"]; break; }
        NSString *what = one.hook ? [@"hooks/" stringByAppendingString:one.what] : one.what;
        [lines addObject:one.within ? [NSString stringWithFormat:@"%@: %@", one.within.lastPathComponent, what] : what];
    }
    return [lines componentsJoinedByString:@"\n"];
}

static NSString *Names(NSArray<NSString *> *names) {
    NSString *list = [[names subarrayWithRange:NSMakeRange(0, MIN(names.count, 8u))] componentsJoinedByString:@"\n"];
    return names.count > 8 ? [list stringByAppendingString:@"\n…"] : list;
}
static void InTheWay(NSError *error, MGGitRepo *repo, NSWindow *window, NSArray<NSArray *> *actions) {
    NSArray *commit = @[L(@"Changes and Commit…"), ^{ [MGGitWindow open:repo page:MGGitPageChanges path:nil]; }];
    Say(window, error, L(@"Your changes in these files would be lost, so nothing was done."), [NSString stringWithFormat:@"%@\n\n%@", Names(error.gitFiles), L(@"Commit them first.")], [actions arrayByAddingObject:commit]);
}

+ (void)explain:(NSError *)error of:(MGGitRepo *)repo in:(NSWindow *)window again:(MGBlock)again {
    if (!error) return;
    if (![error.domain isEqualToString:MGGitDomain]) { MGShowError(window, error); return; }
    NSString *root = repo.place.root;
    NSArray *terminal = @[L(@"Terminal"), ^{ [self terminalIn:root]; }];
    switch ((MGGitReason)error.code) {
        case MGGitCancelled: return;
        case MGGitNotTrusted: {
            NSArray *found = error.gitFound;
            MGAsk(window, L(@"This repository has programs of its own that Git will run. Do you trust it?"),
                  [NSString stringWithFormat:@"%@\n\n%@", ListOf(found), L(@"Agree only when you know who made it. You can take it back in Settings.")], @[L(@"I Trust It"), L(@"I Do Not Trust It")], YES, ^(NSInteger i) {
                if (i) return;
                MGGit *git = repo.git;
                [repo run:^{ [git trust:found]; } then:^{ [repo refresh]; if (again) again(); }];
            });
            return;
        }
        case MGGitNotOwner: {
            NSString *command = [@"git config --global --add safe.directory " stringByAppendingString:[MGProcess quote:root]];
            Say(window, error, L(@"This folder belongs to another user."), [NSString stringWithFormat:L(@"Git does not work in it until you allow it once with this command:\n\n%@"), command], @[@[L(@"Copy the Command"), ^{ MGCopyText(command); }]]);
            return;
        }
        case MGGitUnfinished: {
            NSString *names[] = { @"", @"merge", @"rebase", @"cherry-pick", @"revert", @"bisect" };
            Say(window, error, [NSString stringWithFormat:L(@"An operation was begun here and is not finished: %@."), names[repo.place.unfinished]], L(@"You can finish it or break it off in the Git window."), @[@[L(@"Show…"), ^{ [MGGitWindow open:repo page:MGGitPageConflicts path:nil]; }]]);
            return;
        }
        case MGGitWouldOverwrite: InTheWay(error, repo, window, @[]); return;
        case MGGitMeanwhile: MGAlert(window, [NSString stringWithFormat:L(@"%@ has changed in the meantime. Look at the changes and choose the parts again."), error.gitFiles.firstObject ?: @""], nil); return;
        case MGGitSentAlready: MGAlert(window, L(@"The server has these commits already, so they are not changed any more."), nil); return;
        case MGGitBusy: Say(window, error, L(@"Another program is using this repository now."), L(@"Try again in a moment."), again ? @[@[L(@"Try Again"), again]] : @[]); return;
        case MGGitLogin: {
            repo.refused = YES;
            if (repo.look.address.kind == MGGitServerGitHub) { [self signInFor:repo in:window error:error again:again]; return; }
            NSString *command = @"git fetch", *server = repo.look.address.name;
            Say(window, error, server.length ? [NSString stringWithFormat:L(@"The server %@ did not let Git in."), server] : L(@"The server did not let Git in."), [NSString stringWithFormat:L(@"Sign in once in Terminal:\n\n%@"), command],
                @[@[L(@"Copy the Command"), ^{ MGCopyText(command); }], terminal]);
            return;
        }
        case MGGitServerKey: Say(window, error, L(@"The key of this server is not known yet."), L(@"Connect to it once in Terminal, where you can check the key:\n\ngit fetch"), @[@[L(@"Copy the Command"), ^{ MGCopyText(@"git fetch"); }], terminal]); return;
        case MGGitUnreachable: Say(window, error, L(@"The server cannot be reached."), L(@"Check the internet connection."), again ? @[@[L(@"Try Again"), again]] : @[]); return;
        case MGGitBehind: Say(window, error, L(@"Pull the changes from the server first."), L(@"It has something that is not on this Mac yet."), @[]); return;
        case MGGitBothSides: { Say(window, error, L(@"The server and this Mac have different changes. They have to be merged."), L(@"No file was changed."), @[@[L(@"Merge…"), ^{ [self bothSidesOf:repo in:window then:^(NSString *text, BOOL undo) { MGGitWindow *w = [MGGitWindow windowOf:repo]; if (text && w.window == window) [w sayDone:text]; }]; }]]); return; }
        case MGGitConflicted: { Say(window, error, L(@"Some files have a conflict. Choose what stays."), Names(error.gitFiles ?: @[]), @[@[L(@"Show…"), ^{ [MGGitWindow open:repo page:MGGitPageConflicts path:nil]; }]]); return; }
        case MGGitHasMerges: MGAlert(window, L(@"Branches are joined among these commits, and that would be lost. Use Merge."), nil); return;
        case MGGitRefused: Say(window, error, L(@"The changes were refused."), L(@"A rule of the server or a hook of this repository said no."), @[]); return;
        case MGGitGone: Say(window, error, L(@"There is no repository at this address."), L(@"Its folder may have been moved or deleted, or the disk is not connected."), again ? @[@[L(@"Try Again"), again]] : @[]); return;
        case MGGitNoServer: Say(window, error, L(@"This branch has no server."), L(@"The repository is only on this Mac."), @[]); return;
        case MGGitTooLong: Say(window, error, L(@"Git took too long and was stopped."), nil, @[]); return;
        case MGGitNoAuthor: [self authorOf:repo in:window then:again ?: ^{}]; return;
        default: Say(window, error, L(@"Git could not do this."), nil, @[]);
    }
}

+ (void)explain:(NSError *)error clone:(NSString *)address in:(NSWindow *)window again:(MGBlock)again {
    BOOL login = [error.domain isEqualToString:MGGitDomain] && error.code == MGGitLogin, key = [error.domain isEqualToString:MGGitDomain] && error.code == MGGitServerKey;
    if (!address || (!login && !key)) { [self explain:error of:nil in:window again:again]; return; }
    MGGitAddress *server = [MGGitAddress address:address];
    // gh signs in over https only. For ssh it is the key that is missing.
    if (login && server.kind == MGGitServerGitHub && [address hasPrefix:@"https:"]) { [self signInFor:nil in:window error:error again:again]; return; }
    NSString *command = [@"git ls-remote " stringByAppendingString:[MGProcess quote:address]];
    Say(window, error, login ? [NSString stringWithFormat:L(@"The server %@ did not let Git in."), server.name] : L(@"The key of this server is not known yet."),
        [NSString stringWithFormat:@"%@\n\n%@", L(@"Try it once in Terminal, where Git can ask you:"), command],
        @[@[L(@"Copy the Command"), ^{ MGCopyText(command); }], @[L(@"Terminal"), ^{ [self terminalIn:NSHomeDirectory()]; }]]);
}

#pragma mark Commands

+ (void)with:(MGGitRepo *)repo in:(NSWindow *)window do:(BOOL (^)(MGGit *, NSError **))work then:(void (^)(BOOL))then { [self with:repo in:window do:work then:then unless:nil]; }
/// `known` may have an answer of its own to an error.
+ (void)with:(MGGitRepo *)repo in:(NSWindow *)window do:(BOOL (^)(MGGit *, NSError **))work then:(void (^)(BOOL))then unless:(BOOL (^)(NSError *))known {
    if (MGGitRepo.isMissing) { [self howToInstallIn:window]; if (then) then(NO); return; }
    MGGit *git = repo.git;
    __block NSError *error;
    __block BOOL done = NO;
    [repo run:^{ NSError *e; done = git && work(git, &e); error = e; } then:^{
        [repo refresh];
        if (then) then(done);
        if (!done && !(known && known(error))) [self explain:error of:repo in:window again:^{ [self with:repo in:window do:work then:then unless:known]; }];
    }];
}

static NSString *Commit(MGGit *git) { return [git status:@"" error:nil].commit; }

+ (MGJob *)speak:(NSString *)title of:(MGGitRepo *)repo in:(NSWindow *)window do:(NSString *(^)(MGGit *, MGGitStop, MGGitProgress, NSError **))work then:(void (^)(NSString *))then {
    return [self speak:title symbol:@"arrow.up.circle.fill" of:repo in:window do:work then:then unless:nil];
}
/// `known` may have an answer of its own to an error.
+ (MGJob *)speak:(NSString *)title symbol:(NSString *)symbol of:(MGGitRepo *)repo in:(NSWindow *)window do:(NSString *(^)(MGGit *, MGGitStop, MGGitProgress, NSError **))work then:(void (^)(NSString *))then unless:(BOOL (^)(NSError *))known {
    if (MGGitRepo.isMissing) { [self howToInstallIn:window]; then(nil); return nil; }
    MGJob *job = [MGJob new];
    job.area = @"git";
    job.title = [NSString stringWithFormat:@"%@: %@", title, NameOf(repo)];
    job.symbol = symbol;
    job.cannotPause = YES;
    MGGit *git = repo.git;
    MGGitStop stop = ^{ return (BOOL)(job.state == MGJobCancelled); };
    MGGitProgress progress = ^(MGGitStep step, int percent) {
        job.fraction = MAX(0, percent) / 100.0;
        job.current = @[L(@"Preparing…"), L(@"Receiving…"), L(@"Sending…"), L(@"Finishing…")][step];
    };
    __block NSError *error;
    __block NSString *result;
    repo.work = job;
    [repo run:^{
        NSError *e;
        result = work(git, stop, progress, &e);
        error = e;
        if (!result && !([e.domain isEqualToString:MGGitDomain] && (e.code == MGGitCancelled || (known && e.code == MGGitBothSides)))) [job report:MGErrorFrom(L(@"Git could not do this."), e)];
        [job endWithDetail:result];
    } then:^{
        repo.work = nil;
        if (result) repo.refused = NO;
        [repo refresh];
        then(result);
        if (!result && !(known && known(error))) [self explain:error of:repo in:window again:^{ [self speak:title symbol:symbol of:repo in:window do:work then:then unless:known]; }];
    }];
    return job;
}
static NSString *NameOf(MGGitRepo *repo) { return repo.look.address.name.lastPathComponent ?: repo.place.root.lastPathComponent; }

+ (MGJob *)server:(MGGitAsk)what of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(NSString *))then {
    NSString *name = NameOf(repo);
    return [self speak:@[L(@"Check Server"), L(@"Pull|git"), L(@"Push|git")][what] symbol:@[@"arrow.triangle.2.circlepath", @"arrow.down.circle.fill", @"arrow.up.circle.fill"][what] of:repo in:window
                    do:^NSString *(MGGit *git, MGGitStop stop, MGGitProgress progress, NSError **e) {
        if (what == MGGitAskServer && [git fetch:stop progress:progress error:e]) {
            NSInteger behind = [git status:@"" error:nil].behind;
            return behind > 0 ? [NSString stringWithFormat:L(@"New on the server, commits: %lu"), (unsigned long)behind] : L(@"There is nothing new on the server.");
        } else if (what == MGGitGet) {
            NSString *before = Commit(git);
            if ([git pull:stop progress:progress error:e]) return [before isEqualToString:Commit(git)] ? L(@"There is nothing new on the server.") : L(@"The changes from the server are here.");
        } else if (what == MGGitSend) {
            MGGitSent sent = [git push:stop progress:progress error:e];
            if (sent) return sent == MGGitSentNothing ? L(@"The server has everything already.") : [NSString stringWithFormat:L(@"Sent: %@"), name];
        }
        return nil;
    } then:then unless:what != MGGitGet ? nil : ^BOOL(NSError *error) {
        if (![error.domain isEqualToString:MGGitDomain] || error.code != MGGitBothSides) return NO;
        [self bothSidesOf:repo in:window then:^(NSString *text, BOOL undo) { if (text) then(text); }];
        return YES;
    }];
}

+ (BOOL)can:(MGGitAsk)what of:(MGGitRepo *)repo {
    if (!repo.look || repo.work) return NO;
    if (what == MGGitAskServer) return repo.look.address.kind != MGGitServerNone;
    MGGitStatus *status = repo.status;
    // What waits is not known without trust. The command stays, and asks.
    if (!repo.hasServer) return NO;
    if (what == MGGitGet) return !status || (status.upstream && status.behind != 0);
    return !status || (status.commit && status.ahead != 0);
}

+ (MGGitNext)nextFor:(MGGitRepo *)repo {
    MGGitStatus *status = repo.status;
    NSUInteger conflicts = 0;
    for (MGGitChange *c in status.changes) conflicts += c.sign == MGSignConflict;
    // Before the first commit there is nothing to send.
    return MGGitNextStep(repo.look.unfinished, conflicts, status.changes.count, status.upstream ? status.ahead : -1, status.upstream ? status.behind : 0, repo.hasServer && status.commit);
}

+ (NSString *)titleOf:(MGGitAsk)what for:(MGGitRepo *)repo {
    if (what == MGGitSend && repo.hasServer && repo.status.commit && !repo.status.upstream) return L(@"Push Branch");
    NSInteger waiting = what == MGGitGet ? repo.status.behind : what == MGGitSend ? repo.status.ahead : 0;
    NSString *title = @[L(@"Check Server|button"), L(@"Pull|git"), L(@"Push|git")][what];
    return waiting > 0 ? [NSString stringWithFormat:@"%@ %@", title, MGFormatCount(waiting)] : title;
}
+ (NSString *)symbolOf:(MGGitAsk)what { return @[@"arrow.triangle.2.circlepath", @"arrow.down.to.line", @"arrow.up.to.line"][what]; }
+ (NSString *)tipOf:(MGGitAsk)what for:(MGGitRepo *)repo {
    NSString *server = repo.look.address.name, *branch = repo.branch;
    if (!repo.hasServer && what != MGGitAskServer) return L(@"This branch has no server.");
    if (!server) return L(@"The repository is only on this Mac.");
    return what == MGGitAskServer ? [NSString stringWithFormat:L(@"Check what is new on %@. No file changes."), server]
        : [NSString stringWithFormat:what == MGGitGet ? L(@"Pull what is new on %@, branch %@") : L(@"Push the commits to %@, branch %@"), server, repo.status.upstream ? [repo.status.upstream substringFromIndex:NSMaxRange([repo.status.upstream rangeOfString:@"/"])] : branch];
}

#pragma mark Branches

+ (void)switchTo:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(BOOL, BOOL))then {
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { return [git switchTo:branch error:error]; } then:^(BOOL done) { then(done, NO); } unless:^BOOL(NSError *error) {
        if (![error.domain isEqualToString:MGGitDomain] || error.code != MGGitWouldOverwrite) return NO;
        InTheWay(error, repo, window, @[@[L(@"Put Aside and Switch"), ^{
            [self with:repo in:window do:^BOOL(MGGit *git, NSError **e) { return [git shelveAndSwitchTo:branch error:e]; } then:^(BOOL done) { then(done, YES); }];
        }]]);
        return YES;
    }];
}

/// Spaces are not allowed, and a dash is what people put there.
static NSString *Name(NSString *text) { return [[text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] stringByReplacingOccurrencesOfString:@" " withString:@"-"]; }

+ (void)newBranchAt:(NSString *)commit called:(NSString *)place of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(BOOL))then {
    NSString *about = commit ? [NSString stringWithFormat:L(@"It begins at “%@”. The files in the folder change to what they were there."), place] : [NSString stringWithFormat:L(@"It begins where “%@” is now. Your files stay as they are."), repo.branch ?: @""];
    MGPrompt(window, L(@"New branch"), about, @"", L(@"Create"), NO, ^(NSString *text) {
        NSString *name = Name(text);
        MGGit *git = repo.git;
        __block BOOL good = NO;
        [repo run:^{ good = !git || [git isBranchName:name]; } then:^{
            if (!good) { MGAlert(window, [NSString stringWithFormat:L(@"A branch cannot be called “%@”."), name], nil); return; }
            [self with:repo in:window do:^BOOL(MGGit *g, NSError **error) { return [g createBranch:name at:commit error:error]; } then:then];
        }];
    });
}

+ (void)newTagAt:(NSString *)commit called:(NSString *)place of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(BOOL))then {
    NSTextField *field = MGField(@"", @"v1.0", 260), *message = MGField(@"", L(@"not needed"), 260);
    NSTextField *note = MGNote([NSString stringWithFormat:L(@"A tag is a name for “%@” that stays there. It is kept on this Mac and is not sent."), place]);
    __block __weak NSWindow *sheet;
    MGButton *create = [MGButton title:L(@"Create") run:^{
        NSString *name = Name(field.stringValue), *words = message.stringValue;
        MGGit *git = repo.git;
        __block BOOL good = NO;
        [repo run:^{ good = !git || [git isTagName:name]; } then:^{
            if (!good) { MGAlert(sheet, [NSString stringWithFormat:L(@"A tag cannot be called “%@”."), name], nil); return; }
            MGEndSheet(sheet);
            [self with:repo in:window do:^BOOL(MGGit *g, NSError **error) { return [g createTag:name at:commit message:words error:error]; } then:then];
        }];
    }];
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    watcher.changed = ^{ create.enabled = field.stringValue.length > 0; };
    field.delegate = watcher;
    watcher.changed();
    sheet = MGSheet(window, @"tag", L(@"New tag"), MGColumn(@[MGForm(@[@[MGLabel(L(@"Name:"), nil), field], @[MGLabel(L(@"Message:"), nil), message]]), note]), NSMakeSize(440, 200),
                    @[create, [MGButton title:L(@"Cancel") run:^{ (void)watcher; MGEndSheet(sheet); }]]);
    [sheet makeFirstResponder:field];
}

#pragma mark Files

+ (NSString *)nameOf:(MGGitDid)what {
    return @[L(@"commit|undo"), L(@"correction of a commit|undo"), L(@"pull|undo"), L(@"merge|undo"), L(@"moving a branch|undo"), L(@"tidying up commits|undo"), L(@"safe undoing|undo"), L(@"copying commits|undo"),
             L(@"deleting a branch|undo"), L(@"deleting a tag|undo"), L(@"deleting changes put aside|undo"), L(@"a typed command|undo")][what];
}

+ (void)ignore:(NSString *)path ending:(BOOL)ending kept:(BOOL)isKept of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(NSString *))then {
    NSString *pattern = ending ? [MGGit patternForEndingOf:path] : [MGGit patternFor:path];
    MGBlock write = ^{
        [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { return [git ignore:pattern error:error] && (!isKept || [git stopKeeping:@[path] error:error]); } then:^(BOOL done) { if (done) then(ending ? pattern : path); }];
    };
    if (!isKept) { write(); return; }
    MGAsk(window, L(@"Ignore"), L(@"Git already keeps this file, so ignoring alone changes nothing. Should Git stop keeping it? The file stays on the disk, and the next commit removes it from the repository."),
          @[L(@"Stop Keeping"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) write(); });
}

+ (void)restore:(NSArray<MGGitChange *> *)changes of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(MGAction *))then {
    NSArray<NSString *> *names = [changes valueForKey:@"path"];
    NSString *list = Names(names);
    MGAsk(window, L(@"Restore the last version?"), [NSString stringWithFormat:@"%@\n\n%@", list, L(@"The present files go to the Trash, and the ones from the last commit take their place.")],
          @[L(@"Restore"), L(@"Cancel")], YES, ^(NSInteger i) {
        if (i) return;
        __block NSArray *moved;
        [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { return (moved = [git restore:changes error:error]) != nil; } then:^(BOOL done) {
            if (!done) return;
            MGAction *action = [MGAction title:[NSString stringWithFormat:@"%@: %@", L(@"Restore last version"), names.count == 1 ? names[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items"), (unsigned long)names.count]]];
            for (NSArray<NSString *> *pair in moved) [action trashed:pair[1] to:pair[0]];
            for (MGGitChange *c in changes) [action created:[repo.place.root stringByAppendingPathComponent:c.from ?: c.path]];
            then(action);
        }];
    });
}

+ (void)copyLinkTo:(NSString *)path folder:(BOOL)isFolder of:(MGGitRepo *)repo in:(NSWindow *)window then:(void (^)(NSString *))then {
    __block NSString *link;
    __block BOOL sent = NO;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) {
        link = [git linkTo:path folder:isFolder sent:&sent error:error];
        return link != nil;
    } then:^(BOOL done) {
        if (!done) return;
        MGCopyText(link);
        then(sent ? L(@"The link is copied.") : L(@"The link is copied. The last commit was not sent yet, so it leads to the branch."));
    }];
}

+ (void)authorOf:(MGGitRepo *)repo in:(NSWindow *)window then:(MGBlock)then {
    MGGit *git = repo.git;
    __block BOOL known = NO;
    [repo run:^{ known = git.hasAuthor; } then:^{
        if (known) { then(); return; }
        NSTextField *name = MGField(NSFullUserName(), nil, 260), *address = MGField(@"", @"name@example.com", 260);
        NSTextField *note = MGNote(L(@"Git writes it into every commit, and everybody who gets the repository can see it. It is kept only for this repository."));
        __block __weak NSWindow *sheet;
        MGButton *save = [MGButton title:L(@"Save") run:^{
            NSString *who = [name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet], *where = [address.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            MGEndSheet(sheet);
            [self with:repo in:window do:^BOOL(MGGit *g, NSError **error) { return [g setAuthor:who email:where error:error]; } then:^(BOOL done) { if (done) then(); }];
        }];
        MGFieldWatcher *watcher = [MGFieldWatcher new];
        watcher.changed = ^{ save.enabled = name.stringValue.length && [address.stringValue rangeOfString:@"@"].length; };
        name.delegate = address.delegate = watcher;
        watcher.changed();
        sheet = MGSheet(window, @"person.crop.circle", L(@"Who commits?"), MGColumn(@[MGForm(@[@[MGLabel(L(@"Name:"), nil), name], @[MGLabel(L(@"E-mail:"), nil), address]]), note]), NSMakeSize(440, 200),
                        @[save, [MGButton title:L(@"Cancel") run:^{ (void)watcher; MGEndSheet(sheet); }]]);
        [sheet makeFirstResponder:name.stringValue.length ? address : name];
    }];
}
@end
