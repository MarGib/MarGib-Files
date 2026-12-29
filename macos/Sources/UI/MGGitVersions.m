// The menu that asks for a version of a repository.
#import "MGGitPanes.h"
#import "MGGitLog.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

@implementation MGGitVersions {
    MGGitRepo *_repo;
    NSArray<MGGitCommit *> *_latest;
    MGGitLog *_log;
}
+ (instancetype)of:(MGGitRepo *)repo { MGGitVersions *v = [self new]; v->_repo = repo; return v; }
- (void)dealloc { [_log stop]; }

- (void)showAt:(NSView *)view now:(MGGitVersion *)shown disk:(BOOL)disk action:(NSString *)action chosen:(void (^)(MGGitVersion *))chosen {
    enum { Most = 40 };
    __weak MGGitVersions *me = self;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    NSString *now = shown.reference;
    MGGitVersion *marked = MGGitCompare.marked;
    void (^add)(NSMenu *, MGGitVersion *) = ^(NSMenu *in, MGGitVersion *v) {
        NSString *title = v.name.length > 70 ? [[v.name substringToIndex:[v.name rangeOfComposedCharacterSequenceAtIndex:68].location] stringByAppendingString:@"…"] : v.name;
        MGGitItem(in, title, v.symbol, ^{ chosen(v); }).state = shown && (now ? [now isEqualToString:v.reference] : !v.reference);
    };
    if (disk) add(menu, MGGitVersion.disk);
    add(menu, MGGitVersion.last);
    if (marked) add(menu, marked);
    [menu addItem:NSMenuItem.separatorItem];
    NSMenu *(^sub)(NSString *, NSString *) = ^(NSString *title, NSString *symbol) {
        NSMenu *under = [NSMenu new];
        under.autoenablesItems = NO;
        NSMenuItem *item = MGGitItem(menu, title, symbol, nil);
        item.submenu = under;
        return under;
    };
    NSMenu *branches = sub(L(@"Branches|git"), @"arrow.triangle.branch"), *tags = sub(L(@"Tags|git"), @"tag"), *commits = sub(L(@"Latest Commits"), @"clock");
    void (^fill)(MGGitVersions *) = ^(MGGitVersions *v) {
        for (NSMenu *m in @[branches, tags, commits]) [m removeAllItems];
        for (MGGitBranch *b in [MGGitBranch listed:v.references ?: @[]]) { NSMenu *in = b.kind == MGGitTag ? tags : branches; if (in.numberOfItems < Most) add(in, [MGGitVersion branch:b]); }
        for (MGGitCommit *c in v->_latest) add(commits, [MGGitVersion commit:c]);
        for (NSMenu *m in @[branches, tags, commits]) if (!m.numberOfItems) MGGitItem(m, (m == commits ? (id)v->_latest : v.references) ? L(@"None|versions") : L(@"Git is reading the history…"), nil, nil);
    };
    fill(self);
    [menu addItem:NSMenuItem.separatorItem];
    NSWindow *window = view.window;
    MGGitItem(menu, L(@"Another Version…"), @"magnifyingglass", ^{ [me ask:action in:window chosen:chosen]; });
    if (!self.references) {
        MGGit *git = _repo.git;
        __block NSArray<MGGitBranch *> *found;
        [_repo run:^{ found = [git references:nil]; } then:^{ MGGitVersions *v = me; if (!v) return; v.references = found ?: @[]; fill(v); }];
    }
    if (!_latest) [self readLatest:^{ fill(me); }];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, view.flipped ? NSMaxY(view.bounds) + 4 : -4) inView:view];
}

- (void)readLatest:(MGBlock)then {
    MGGitLog *log = [[MGGitLog alloc] initWithGit:_repo.git];
    _log = log;
    __weak MGGitVersions *me = self;
    __weak MGGitLog *weak = log;
    log.changed = ^{
        MGGitVersions *v = me;
        MGGitLog *l = weak;
        if (!v || !l || v->_log != l || v->_latest || (l.commits.count < 25 && !l.isDone)) return;
        v->_latest = [l.commits subarrayWithRange:NSMakeRange(0, MIN(25u, l.commits.count))];
        [l stop];
        then();
    };
    [log read:25];
}

- (void)ask:(NSString *)action in:(NSWindow *)window chosen:(void (^)(MGGitVersion *))chosen {
    MGGitRepo *repo = _repo;
    MGPrompt(window, L(@"Another version"), L(@"The number of a commit, a branch or a tag."), @"", action, NO, ^(NSString *text) {
        MGGit *git = repo.git;
        __block NSString *commit;
        [repo run:^{ commit = [git commitOf:text error:nil]; } then:^{
            NSString *shorter = [commit substringToIndex:MIN(7u, commit.length)];
            if (commit) chosen([MGGitVersion named:[text hasPrefix:shorter] ? shorter : text reference:commit]);
            else MGAlert(window, [NSString stringWithFormat:L(@"There is no version “%@”."), text], nil);
        }];
    });
}
@end
