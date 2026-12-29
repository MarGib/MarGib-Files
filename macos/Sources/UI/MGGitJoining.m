#import "MGGitJoining.h"
#import "MGGitWindow.h"
#import "MGLocalization.h"

/// The first commits by their subjects.
static NSString *Subjects(NSArray<MGGitCommit *> *commits) {
    enum { Most = 5 };
    NSMutableArray *lines = [NSMutableArray array];
    for (MGGitCommit *c in commits) {
        if (lines.count == Most) { [lines addObject:[NSString stringWithFormat:L(@"and %@ more"), MGFormatCount(commits.count - Most)]]; break; }
        [lines addObject:[@"• " stringByAppendingString:c.subject]];
    }
    return [lines componentsJoinedByString:@"\n"];
}

/// Whether it will fit, and what becomes of changes that are not recorded. `files` is nil when Git cannot tell.
static NSString *Outlook(NSArray<NSString *> *files, BOOL onTop, BOOL clean) {
    enum { Most = 8 };
    NSMutableArray *lines = [NSMutableArray array];
    if (files.count) {
        NSString *names = [[files subarrayWithRange:NSMakeRange(0, MIN(files.count, (NSUInteger)Most))] componentsJoinedByString:@"\n"];
        [lines addObject:[NSString stringWithFormat:@"%@\n%@%@", [NSString stringWithFormat:onTop ? L(@"Probably files with a conflict: %@") : L(@"Files with a conflict: %@. You will choose what stays."), MGFormatCount(files.count)], names, files.count > Most ? @"\n…" : @""]];
    } else if (files) [lines addObject:L(@"There will be no conflicts.")];
    if (!clean) [lines addObject:L(@"Your changes that are not committed are put aside for this time and come back at the end.")];
    return [lines componentsJoinedByString:@"\n\n"];
}
static NSString *Paragraphs(NSArray<NSString *> *parts) { return [[parts filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@"\n\n"]; }

@implementation MGGitWork (Joining)

/// Runs something that can stop half way. `text` is asked for afterwards; nil from it means that nothing was recorded.
+ (void)join:(MGGitRepo *)repo in:(NSWindow *)window do:(MGGitJoined (^)(MGGit *git, NSError **error))work text:(NSString *(^)(BOOL isNew))text then:(MGGitSaid)then {
    __block MGGitJoined how = MGGitJoinedNot;
    __block NSError *stopped;
    __block BOOL isNew = NO;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) {
        NSError *e;
        NSString *before = [git commitOf:@"HEAD" error:nil];
        how = work(git, &e);
        stopped = e;
        if (how == MGGitJoinedNot) { if (error) *error = e; return NO; }
        isNew = ![before isEqualToString:[git commitOf:@"HEAD" error:nil]];
        return YES;
    } then:^(BOOL done) {
        if (!done) { then(nil, NO); return; }
        if (how == MGGitJoinedStopped || how == MGGitJoinedAsideConflict) [MGGitWindow open:repo page:MGGitPageConflicts path:nil];
        switch (how) {
            case MGGitJoinedStopped:
                then([stopped.domain isEqualToString:MGGitDomain] && stopped.code == MGGitConflicted ? L(@"Some files have a conflict. Choose what stays.") : nil, NO);
                if (![stopped.domain isEqualToString:MGGitDomain] || stopped.code != MGGitConflicted) [self explain:stopped of:repo in:window again:nil];
                break;
            case MGGitJoinedAsideConflict: then(L(@"Your own changes do not fit any more. Choose what stays."), NO); break;
            case MGGitJoinedAsideWaits: then(text(isNew), isNew); MGAlert(window, text(isNew), L(@"Your own changes could not come back. They are still put aside in the Git window.")); break;
            default: then(text(isNew), isNew);
        }
    }];
}

#pragma mark Branches

+ (void)merge:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then { [self bring:branch onTop:NO of:repo in:window then:then]; }
+ (void)moveOnto:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then { [self bring:branch onTop:YES of:repo in:window then:then]; }

+ (void)bring:(MGGitBranch *)branch onTop:(BOOL)onTop of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    NSString *name = branch.shown, *exact = branch.reference;
    __block NSArray<MGGitCommit *> *commits;
    __block NSArray<NSString *> *files;
    __block BOOL clean;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) {
        if (onTop && ![git mayRebase:exact error:error]) return NO;
        commits = [git commitsFrom:onTop ? exact : @"HEAD" to:onTop ? @"HEAD" : exact error:error];
        files = commits.count ? [git preview:exact] : nil;
        clean = git.isClean;
        return commits != nil;
    } then:^(BOOL done) {
        NSString *here = repo.branch ?: @"";
        if (!done) { then(nil, NO); return; }
        if (!commits.count) { then(onTop ? [NSString stringWithFormat:L(@"%@ has no commits of its own."), here] : [NSString stringWithFormat:L(@"%@ has everything from %@ already."), here, name], NO); return; }
        NSString *count = MGFormatCount(commits.count);
        NSString *first = onTop ? [NSString stringWithFormat:L(@"Commits of %@ that are written anew on top of %@: %@"), here, name, count] : [NSString stringWithFormat:L(@"From %@ into %@ come commits: %@"), name, here, count];
        MGAsk(window, onTop ? L(@"Move onto a Branch") : L(@"Merge Branch"), Paragraphs(@[[NSString stringWithFormat:@"%@\n%@", first, Subjects(commits)], Outlook(files, onTop, clean)]),
              @[onTop ? L(@"Move|branch") : L(@"Merge"), L(@"Cancel")], NO, ^(NSInteger i) {
            if (i) then(nil, NO); else [self bring:name exact:exact onTop:onTop aside:!clean of:repo in:window then:then];
        });
    }];
}
+ (void)bring:(NSString *)name exact:(NSString *)exact onTop:(BOOL)onTop aside:(BOOL)aside of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    [self join:repo in:window do:^MGGitJoined(MGGit *git, NSError **error) { return onTop ? [git rebase:name onto:exact aside:aside error:error] : [git merge:name aside:aside error:error]; }
          text:^NSString *(BOOL isNew) { return [NSString stringWithFormat:onTop ? L(@"Moved onto %@.") : L(@"Merged: %@"), name]; } then:then];
}

+ (void)bothSidesOf:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    __block NSString *name;
    __block NSArray<NSString *> *files;
    __block NSInteger ahead = 0, behind = 0;
    __block BOOL clean, may, likes;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) {
        MGGitStatus *status = [git status:@"" error:error];
        if (!status) return NO;
        if (!(name = status.upstream)) { if (error) *error = [git errorFor:MGGitNoServer details:nil]; return NO; }
        ahead = status.ahead;
        behind = status.behind;
        NSString *exact = [@"refs/remotes/" stringByAppendingString:name];
        files = [git preview:exact];
        clean = git.isClean;
        may = [git mayRebase:exact error:nil];
        likes = may && git.likesRebase;
        return YES;
    } then:^(BOOL done) {
        if (!done) { then(nil, NO); return; }
        NSString *text = Paragraphs(@[Outlook(files, NO, clean), may ? L(@"Merge keeps both histories. Mine on Top writes your commits that are not sent yet anew, and the history stays straight.") : @""]);
        NSString *merge = L(@"Merge"), *top = L(@"Mine on Top");
        MGAsk(window, [NSString stringWithFormat:L(@"There are different changes on the server and here. Commits there: %@, here: %@."), MGFormatCount(behind), MGFormatCount(ahead)], text,
              !may ? @[merge, L(@"Cancel")] : likes ? @[top, merge, L(@"Cancel")] : @[merge, top, L(@"Cancel")], NO, ^(NSInteger i) {
            if (i == (may ? 2 : 1)) { then(nil, NO); return; }
            [self bring:name exact:[@"refs/remotes/" stringByAppendingString:name] onTop:may && (i == 0) == likes aside:!clean of:repo in:window then:then];
        });
    }];
}

#pragma mark Commits

/// Asks, with a word about changes that are not recorded.
+ (void)change:(MGGitRepo *)repo in:(NSWindow *)window title:(NSString *)title text:(NSString *)text yes:(NSString *)yes done:(NSString *)said by:(MGGitJoined (^)(MGGit *git, BOOL aside, NSError **error))work then:(MGGitSaid)then {
    __block BOOL clean;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { clean = git.isClean; return YES; } then:^(BOOL done) {
        if (!done) { then(nil, NO); return; }
        MGAsk(window, title, Paragraphs(@[text, Outlook(nil, NO, clean)]), @[yes, L(@"Cancel")], NO, ^(NSInteger i) {
            if (i) { then(nil, NO); return; }
            [self join:repo in:window do:^MGGitJoined(MGGit *git, NSError **error) { return work(git, !clean, error); }
                  text:^NSString *(BOOL isNew) { return isNew ? said : L(@"The files have these changes already, so nothing was recorded."); } then:then];
        });
    }];
}
+ (void)takeOver:(NSArray<MGGitCommit *> *)commits of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    [self change:repo in:window title:L(@"Take Over to the Current Branch") text:[NSString stringWithFormat:@"%@\n%@", [NSString stringWithFormat:L(@"These commits are recorded once more on the branch %@:"), repo.branch ?: @""], Subjects(commits)]
             yes:L(@"Take Over") done:L(@"The commits were taken over.") by:^MGGitJoined(MGGit *git, BOOL aside, NSError **error) { return [git pick:commits aside:aside error:error]; } then:then];
}
+ (void)revert:(MGGitCommit *)commit of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    [self change:repo in:window title:L(@"Revert Safely") text:Paragraphs(@[[NSString stringWithFormat:L(@"A new commit takes back everything that “%@” has changed. The history keeps both."), commit.subject],
                                                                          commit.parents.count > 1 ? L(@"This commit joins branches: everything that came with it will be gone from the files.") : @""])
             yes:L(@"Revert") done:L(@"Reverted with a new commit.") by:^MGGitJoined(MGGit *git, BOOL aside, NSError **error) { return [git revert:commit aside:aside error:error]; } then:then];
}

+ (BOOL)canOrder:(NSArray<MGGitCommit *> *)unsent {
    if (unsent.count < 2 || unsent.count > MGGitMostInOrder) return NO;
    for (MGGitCommit *c in unsent) if (c.parents.count > 1) return NO;
    return YES;
}
+ (void)order:(NSArray<MGGitEntry *> *)entries of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    __block BOOL same = YES;
    [self join:repo in:window do:^MGGitJoined(MGGit *git, NSError **error) { BOOL s = YES; MGGitJoined how = [git tidy:entries aside:!git.isClean same:&s error:error]; same = s; return how; }
          text:^NSString *(BOOL isNew) { return same ? L(@"The commits are in order.") : L(@"The commits are in order, but the files are not the same as before. Undo brings everything back."); } then:then];
}

#pragma mark Half way

+ (NSString *)wordsOf:(MGGitStanding *)s {
    NSString *text;
    switch (s.what) {
        case MGUnfinishedMerge: text = [NSString stringWithFormat:L(@"The branch %@ is being merged into %@."), s.other, s.mine]; break;
        case MGUnfinishedRebase: text = s.other.length ? [NSString stringWithFormat:L(@"%@ is being moved onto %@."), s.mine, s.other] : [NSString stringWithFormat:L(@"The commits of %@ are being put in order."), s.mine]; break;
        case MGUnfinishedCherryPick: text = [NSString stringWithFormat:L(@"The commit “%@” is being taken over."), s.other]; break;
        case MGUnfinishedRevert: text = [NSString stringWithFormat:L(@"The commit “%@” is being reverted."), s.other]; break;
        case MGUnfinishedBisect: return L(@"A search for a commit is under way (bisect). Finish it in Terminal.");
        default: text = L(@"Changes that were put aside are coming back.");
    }
    return s.turns > 1 ? [text stringByAppendingFormat:@"  %@", [NSString stringWithFormat:L(@"Commit %@ of %@."), MGFormatCount(s.turn), MGFormatCount(s.turns)]] : text;
}

+ (void)finish:(MGGitRepo *)repo shelf:(BOOL)shelf in:(NSWindow *)window then:(MGGitSaid)then {
    [self join:repo in:window do:^MGGitJoined(MGGit *git, NSError **error) { return [git finish:error]; }
          text:^NSString *(BOOL isNew) { return shelf ? L(@"The changes are back. They are also still put aside.") : L(@"Finished."); } then:then];
}
+ (void)abort:(MGGitStanding *)standing hasWork:(BOOL)hasWork of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    MGBlock run = ^{
        [self join:repo in:window do:^MGGitJoined(MGGit *git, NSError **error) { return [git abort:error]; } text:^NSString *(BOOL isNew) { return L(@"Everything is as it was before."); }
              then:^(NSString *text, BOOL undo) { then(text, NO); }];
    };
    NSString *why = !standing.isOwn && standing.what ? L(@"Another program has begun this. Everything goes back to the state before it, and what was solved until now is gone.") : hasWork ? L(@"Everything goes back to the state before, and what was solved until now is gone.") : nil;
    if (!why) { run(); return; }
    MGAsk(window, L(@"Break Off and Return?"), why, @[L(@"Break Off and Return"), L(@"Cancel")], YES, ^(NSInteger i) { if (i) then(nil, NO); else run(); });
}

#pragma mark Removing

+ (void)remove:(MGGitBranch *)branch of:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    NSString *said = [NSString stringWithFormat:L(@"Deleted: %@"), branch.name];
    if (branch.kind == MGGitTag) {
        [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { return [git deleteTag:branch error:error]; } then:^(BOOL done) { then(done ? said : nil, done); }];
        return;
    }
    __block NSArray<MGGitCommit *> *only;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { return (only = [git onlyIn:branch error:error]) != nil; } then:^(BOOL done) {
        if (!done) { then(nil, NO); return; }
        NSString *text = !only.count ? [NSString stringWithFormat:L(@"The branch %@ goes away from this Mac. All of its commits are on other branches as well."), branch.name]
            : [NSString stringWithFormat:@"%@\n%@\n\n%@", [NSString stringWithFormat:L(@"The branch %@ has commits that are nowhere else: %@"), branch.name, MGFormatCount(only.count)], Subjects(only), L(@"They go away with it. Undo brings the branch back.")];
        MGAsk(window, L(@"Delete Branch"), text, @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) {
            if (i) { then(nil, NO); return; }
            [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { return [git deleteBranch:branch error:error]; } then:^(BOOL gone) { then(gone ? said : nil, gone); }];
        });
    }];
}
+ (void)askToRemove:(NSString *)branch from:(NSString *)server in:(NSWindow *)window then:(MGBlock)then {
    MGAsk(window, L(@"Delete Branch on the Server"), [NSString stringWithFormat:L(@"The branch %@ goes away from the server %@, for everybody who works with it."), branch, server], @[L(@"Delete on the Server"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) then(); });
}

+ (void)cleanUp:(MGGitRepo *)repo in:(NSWindow *)window then:(MGGitSaid)then {
    __block NSArray<MGGitBranch *> *old;
    __block NSSet<NSString *> *merged;
    [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) { NSSet *m; old = [git oldBranches:&m error:error]; merged = m; return old != nil; } then:^(BOOL done) {
        if (!done) { then(nil, NO); return; }
        if (!old.count) { then(L(@"There are no branches to clean up."), NO); return; }
        BOOL doubt = NO;
        NSMutableArray *rows = [NSMutableArray array];
        MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Last commit")] widths:@[@220, @200] checkable:YES];
        for (MGGitBranch *b in old) {
            BOOL isMerged = [merged containsObject:b.name];
            doubt |= !isMerged;
            if (isMerged) [grid.checked addIndex:rows.count];
            [rows addObject:@[isMerged ? b.name : [b.name stringByAppendingString:@"  *"], b.subject ?: @""]];
        }
        grid.rows = rows;
        [grid fitRows];
        NSMutableArray *views = [NSMutableArray arrayWithObjects:MGNote(L(@"Their work is in the main branch already. They go away only from this Mac.")), grid, nil];
        if (doubt) [views addObject:MGNote([@"* " stringByAppendingString:L(@"Gone from the server, but Git does not find its work in the main branch. It may have been joined into one commit there.")])];
        __block __weak NSWindow *sheet;
        MGButton *delete = [MGButton title:L(@"Delete Checked") run:^{
            NSArray<MGGitBranch *> *chosen = [old objectsAtIndexes:grid.checked];
            MGEndSheet(sheet);
            // Those that went before an error are gone, and each of them has its own way back.
            [self with:repo in:window do:^BOOL(MGGit *git, NSError **error) {
                for (MGGitBranch *b in chosen) if (![git deleteBranch:b error:error]) return NO;
                return YES;
            } then:^(BOOL gone) { then(gone ? [NSString stringWithFormat:L(@"Deleted branches: %@"), MGFormatCount(chosen.count)] : nil, gone); }];
        }];
        __weak MGGrid *list = grid;
        __weak MGButton *button = delete;
        grid.checkChanged = ^{ button.enabled = list.checked.count > 0; };
        grid.checkChanged();
        MGWarnOn(delete);
        sheet = MGSheet(window, @"arrow.triangle.branch", L(@"Clean Up Merged Branches"), MGColumn(views), NSMakeSize(560, 300), @[delete, [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); then(nil, NO); }]]);
    }];
}
@end
