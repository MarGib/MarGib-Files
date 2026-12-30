#import "MGGitProjects.h"
#import "MGGitPill.h"
#import "MGGitViews.h"
#import "MGGitWork.h"
#import "MGLocalization.h"
#import "MGWebPill.h"
#import "MGWebWork.h"

enum { Shown = 8 };                                       // the rest is behind "More…"
static const NSTimeInterval Pause = 300, FirstPause = 1;   // seconds; the program is shown before anything is read

@implementation MGGitProjects {
    __weak MGMain *_app;
    NSMutableDictionary<NSString *, MGProjectState *> *_states;
    dispatch_queue_t _queue;
    CFAbsoluteTime _next;
    BOOL _reading, _showsAll;
    MGJob *_checking;
}

- (instancetype)initWithApp:(MGMain *)app {
    if (!(self = [super init])) return nil;
    _app = app;
    _states = [NSMutableDictionary dictionary];
    _queue = dispatch_queue_create("projects", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0));
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(listChanged) name:MGProjectsChanged object:MGProjects.shared];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(webMoved) name:MGWebMoved object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(repositoryChanged:) name:MGGitChanged object:nil];
    [self performSelector:@selector(read) withObject:nil afterDelay:FirstPause];
    return self;
}

- (void)setSidebar:(MGSidebar *)sidebar {
    _sidebar = sidebar;
    __weak MGGitProjects *me = self;
    sidebar.projectCommands = ^(NSMenu *menu) {
        MGGitItem(menu, L(@"Check All Servers"), @"arrow.triangle.2.circlepath", me.canCheck ? ^{ [me check]; } : nil);
    };
    sidebar.seen = ^{ [me show]; [me read]; };
    [self show];
}

static BOOL IsOn(void) { return [NSUserDefaults.standardUserDefaults boolForKey:@"git"]; }

- (void)listChanged { _next = 0; [self show]; [self read]; }

/// Comes for every folder while a server is read.
- (void)webMoved {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(show) object:nil];
    [self performSelector:@selector(show) withObject:nil afterDelay:0.1];
}

/// A panel or a window has looked already.
- (void)repositoryChanged:(NSNotification *)n {
    MGGitRepo *repo = n.object;
    if (!repo.look) { _next = 0; [self read]; return; }   // its folder is gone
    MGProjectState *state = [MGProjectState of:repo.status in:repo.place];
    if (!state || ![MGProjects.shared has:repo.place.root]) return;
    _states[repo.place.root] = state;
    [self show];
}

- (void)show {
    MGSidebar *bar = _sidebar;
    if (!bar) return;
    // A site and a repository in one folder are one row.
    NSArray<MGWeb *> *webs = MGWeb.all;
    NSArray<NSString *> *taken = [webs valueForKey:@"here"];
    NSMutableArray *all = [webs mutableCopy];
    if (IsOn()) for (MGProject *p in MGProjects.shared.repositories) if (![taken containsObject:p.path]) [all addObject:p];
    NSMutableArray<MGProjectRow *> *rows = [NSMutableArray array];
    __weak MGGitProjects *me = self;
    for (id p in all) {
        if (!_showsAll && rows.count == Shown) break;
        [rows addObject:[p isKindOfClass:MGWeb.class] ? [self rowForWeb:p] : [self rowFor:p]];
    }
    if (all.count > Shown) {
        MGProjectRow *more = [MGProjectRow new];
        more.name = _showsAll ? L(@"Fewer") : L(@"More…");
        more.symbol = _showsAll ? @"chevron.up" : @"ellipsis";
        more.run = ^{ MGGitProjects *own = me; if (own) { own->_showsAll = !own->_showsAll; [own show]; } };
        [rows addObject:more];
    }
    bar.projects = rows;
}

- (MGProjectRow *)rowForWeb:(MGWeb *)web {
    MGWebKeeper *k = [MGWebKeeper of:web];
    MGProjectState *s = IsOn() ? _states[web.here] : nil;
    MGProjectRow *row = [MGProjectRow new];
    __weak MGMain *app = _app;
    row.name = web.name;
    row.path = web.here;
    row.symbol = @"globe";
    row.isGone = k.pause == MGWebPauseFolder;
    NSUInteger odd = k.odd + k.held.count;
    NSMutableArray *tip = [NSMutableArray arrayWithObjects:web.here, [NSString stringWithFormat:L(@"on %@"), web.server.title ?: @""], nil];
    // Only the most important of them has room; the others are in the tooltip.
    NSString *first = nil;
    if (k.problem) { first = @"!"; [tip addObject:L(@"No connection")]; }
    if (k.pause) { first = @"!"; [tip addObject:[MGWebPill reasonOf:k]]; }
    if (odd) { first = @"!"; [tip addObject:[NSString stringWithFormat:L(@"Need your decision: %@"), MGFormatCount(odd)]]; }
    if (k.up) { first = first ?: [@"↑" stringByAppendingString:MGFormatCount(k.up)]; [tip addObject:[NSString stringWithFormat:L(@"To send: %@"), MGFormatCount(k.up)]]; }
    if (k.down) { first = first ?: [@"↓" stringByAppendingString:MGFormatCount(k.down)]; [tip addObject:[NSString stringWithFormat:L(@"Newer on the server: %@"), MGFormatCount(k.down)]]; }
    if (s.changes) { first = first ?: [@"● " stringByAppendingString:MGFormatCount(s.changes)]; [tip addObject:[NSString stringWithFormat:L(@"Changed files: %lu"), (unsigned long)s.changes]]; }
    if (k.atOnce) { first = first ?: @"●"; [tip addObject:L(@"Changes are sent at once.")]; }
    row.numbers = first ? @[first] : @[];
    row.tip = [tip componentsJoinedByString:@"\n"];
    row.run = ^{ [app openWebsiteFolders:web]; };
    row.commands = ^(NSMenu *menu) {
        MGMain *main = app;
        if (!main) return;
        MGGitItem(menu, L(@"Show Both Folders"), @"rectangle.split.2x1", ^{ [main openWebsiteFolders:web]; });
        MGGitItem(menu, L(@"Compare and Send…"), @"list.bullet", ^{ [MGWebWindow open:k app:main page:MGWebPageSend path:nil]; });
        NSMenuItem *once = MGGitItem(menu, L(@"Send Changes at Once"), @"arrow.up.to.line", ^{ [main turnAtOnce:!k.atOnce of:k in:main.window]; });
        once.state = k.atOnce;
        MGGitItem(menu, L(@"Open Website"), @"globe", ^{ [main openPageOf:k at:@"" in:main.window]; });
        MGGitItem(menu, L(@"Terminal on the Server"), @"terminal", web.server.site.isSFTP ? ^{ [main terminalOf:web.server at:[web insideOf:@""] in:main.window]; } : nil);
        [menu addItem:NSMenuItem.separatorItem];
        MGGitItem(menu, L(@"Settings of the Website…"), @"gearshape", ^{ [main settingsOf:web in:main.window then:nil]; });
        MGGitItem(menu, L(@"Remove from List"), @"minus.circle", ^{ [main forgetWebsite:web in:main.window then:nil]; });
    };
    return row;
}

- (MGProjectRow *)rowFor:(MGProject *)p {
    MGProjectState *s = _states[p.path];
    MGProjectRow *row = [MGProjectRow new];
    row.name = p.name;
    row.path = p.path;
    row.symbol = @"arrow.triangle.branch";
    row.isGone = s.kind == MGProjectGone;
    NSMutableArray *numbers = [NSMutableArray array], *tip = [NSMutableArray arrayWithObject:p.path];
    void (^add)(NSUInteger, NSString *, NSString *) = ^(NSUInteger count, NSString *sign, NSString *words) {
        if (!count) return;
        [numbers addObject:[sign stringByAppendingString:MGFormatCount(count)]];
        [tip addObject:[NSString stringWithFormat:words, (unsigned long)count]];
    };
    add(s.changes, @"● ", L(@"Changed files: %lu"));
    add(s.ahead, @"↑", L(@"Commits to send: %lu"));
    add(s.behind, @"↓", L(@"Commits to pull: %lu"));
    if (s.hasServer) [tip addObject:[MGGitPill askedText:s.asked]];
    if (row.isGone) [tip addObject:L(@"This folder is not there now.")];
    row.numbers = numbers;
    row.tip = [tip componentsJoinedByString:@"\n"];
    NSString *path = p.path;
    row.commands = ^(NSMenu *menu) { MGGitItem(menu, L(@"Remove from List"), @"minus.circle", ^{ [MGProjects.shared remove:path]; }); };
    return row;
}

/// One after the other, so only one Git runs, and only what this Mac can answer by itself.
- (void)read {
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (_reading || now < _next || !IsOn() || !_sidebar || !(_sidebar.window.occlusionState & NSWindowOcclusionStateVisible)) return;
    NSArray<NSString *> *paths = [MGProjects.shared.repositories valueForKey:@"path"];
    _next = now + Pause;
    if (!paths.count) return;
    _reading = YES;
    dispatch_async(_queue, ^{
        MGGitProgram *program = MGGitProgram.find;
        for (NSString *path in paths) @autoreleasepool {
            MGProjectState *state = [MGProjectState of:path program:program];
            dispatch_async(dispatch_get_main_queue(), ^{ self->_states[path] = state; });
        }
        dispatch_async(dispatch_get_main_queue(), ^{ self->_reading = NO; [self show]; if (!self->_next) [self read]; });
    });
}

- (BOOL)canCheck { return !_checking && !MGGitRepo.isMissing; }

static NSString *WhyNot(NSError *e) {
    switch ([e.domain isEqualToString:MGGitDomain] ? e.code : 0) {
        case MGGitNotTrusted: return L(@"Git waits until you trust this repository.");
        case MGGitNotOwner: return L(@"The folder belongs to another user.");
        case MGGitTooLong: return L(@"Git took too long and was stopped.");
        case MGGitLogin: return L(@"The server did not let Git in.");
        case MGGitServerKey: return L(@"The key of this server is not known yet.");
        case MGGitUnreachable: return L(@"The server cannot be reached.");
        case MGGitBusy: return L(@"Another program is using this repository now.");
        default: return L(@"Git could not do this.");
    }
}

/// Asks the server of each project, one after the other.
- (void)check {
    MGMain *app = _app;
    NSArray<MGProject *> *all = MGProjects.shared.repositories;
    MGJob *job = _checking = [MGJob new];
    job.area = @"git";
    job.title = L(@"Check All Servers");
    job.symbol = @"arrow.triangle.2.circlepath";
    job.cannotPause = YES;
    [app.queue add:job];
    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    dispatch_async(_queue, ^{
        MGGitProgram *program = MGGitProgram.find;
        MGGitStop stop = ^{ return (BOOL)(job.state == MGJobCancelled); };
        for (NSUInteger i = 0; i < all.count && program && !stop(); i++) @autoreleasepool {
            MGProject *p = all[i];
            job.current = p.name;
            job.fraction = (double)i / all.count;
            MGGitPlace *place = [MGGitPlace find:p.path];
            BOOL asks = [place.root isEqualToString:p.path] && [place.config addressFor:[place head:NULL]].kind != MGGitServerNone;
            MGGit *git = asks ? [[MGGit alloc] initWithPlace:place program:program trust:MGGitTrust.shared] : nil;
            NSError *error;
            if (git && ![git fetch:stop progress:^(MGGitStep step, int percent) {} error:&error] && !stop()) [failed addObject:[NSString stringWithFormat:@"%@: %@", p.name, WhyNot(error)]];
            MGProjectState *state = [MGProjectState of:p.path program:program];
            dispatch_async(dispatch_get_main_queue(), ^{ self->_states[p.path] = state; [self show]; });
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            self->_checking = nil;
            [job endWithDetail:failed.count ? [NSString stringWithFormat:L(@"Not checked: %lu"), (unsigned long)failed.count] : L(@"All servers were checked.")];
            if (failed.count) MGShowText(app.window, L(@"Check All Servers"), [failed componentsJoinedByString:@"\n"]);
        });
    });
}
@end
