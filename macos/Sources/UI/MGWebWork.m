#import "MGWebWork.h"
#import "MGCarry.h"
#import "MGCopyTo.h"
#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGPick.h"
#import "MGServerWork.h"
#import "MGSsh.h"
#import "MGGitPill.h"
#import "MGVisuals.h"
#import "MGWebPill.h"
#import "MGWebRun.h"
#import "MGWebWindow.h"
#import <objc/message.h>

/// Text in a frame, for what the user has to know before anything else.
@interface MGWebNote : NSView
@end
@implementation MGWebNote
+ (instancetype)title:(NSString *)title text:(NSString *)text {
    MGTheme *theme = MGTheme.current;
    MGWebNote *n = [self new];
    NSTextField *head = MGNote(title), *more = MGNote(text ?: @"");
    head.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightSemibold];
    head.textColor = [theme ink:theme.warn];
    more.textColor = theme.text;
    more.hidden = !text.length;
    NSStackView *all = MGColumn(@[head, more]);
    all.spacing = 3;
    all.detachesHiddenViews = YES;
    all.translatesAutoresizingMaskIntoConstraints = NO;
    [n addSubview:all];
    [NSLayoutConstraint activateConstraints:@[[all.leadingAnchor constraintEqualToAnchor:n.leadingAnchor constant:11], [all.trailingAnchor constraintEqualToAnchor:n.trailingAnchor constant:-11],
        [all.topAnchor constraintEqualToAnchor:n.topAnchor constant:8], [all.bottomAnchor constraintEqualToAnchor:n.bottomAnchor constant:-9]]];
    return n;
}
- (void)drawRect:(NSRect)dirty {
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.5, 0.5) xRadius:8 yRadius:8];
    [[MGTheme.current.warn colorWithAlphaComponent:0.1] set];
    [shape fill];
    [[MGTheme.current ink:MGTheme.current.warn] set];
    [shape stroke];
}
@end

static NSArray<NSString *> *Wishes(void);

@implementation MGMain (Web)

- (void)watchWebs {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(webMoved:) name:MGWebMoved object:nil];
    [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(webAwake) name:NSWorkspaceDidWakeNotification object:nil];
    if (!NSClassFromString(@"MGUITests")) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [MGWebKeeper start]; });
}
- (void)webAwake { [MGWebKeeper awake]; }

- (void)webMoved:(NSNotification *)n {
    static NSMapTable<MGWebKeeper *, NSString *> *told;
    MGWebKeeper *k = n.object;
    if (!told) told = [NSMapTable strongToStrongObjectsMapTable];
    // What the user agreed to before the first comparison.
    if (k.compared && !k.atOnce && [Wishes() containsObject:k.web.ident] && !k.refusal) { [self wish:NO of:k]; k.atOnce = YES; }
    NSString *now = k.pause ? [MGWebPill reasonOf:k] : k.held.count ? [NSString stringWithFormat:L(@"Files that wait for your decision: %@"), MGFormatCount(k.held.count)] : nil, *before = [told objectForKey:k];
    if (now == before || [now isEqualToString:before]) return;
    if (now) [told setObject:now forKey:k]; else [told removeObjectForKey:k];
    if (now && k.atOnce && !NSApp.active && k.pause != MGWebPauseLeft) [self notify:k.web.ident title:k.web.name text:now];
}

/// Only for what needs the user, and only while the program is not in front. macOS asks once whether it may.
- (void)notify:(NSString *)ident title:(NSString *)title text:(NSString *)text {
    if (NSClassFromString(@"MGUITests") || !NSBundle.mainBundle.bundleIdentifier) return;
    [[NSBundle bundleWithPath:@"/System/Library/Frameworks/UserNotifications.framework"] load];   // it is not needed before
    id center = ((id (*)(id, SEL))objc_msgSend)(NSClassFromString(@"UNUserNotificationCenter"), NSSelectorFromString(@"currentNotificationCenter"));
    NSMutableDictionary *content = [@{ @"title": title ?: @"", @"body": text } mutableCopy];
    void (^allowed)(BOOL, NSError *) = ^(BOOL yes, NSError *e) {
        if (!yes) return;
        id c = [NSClassFromString(@"UNMutableNotificationContent") new];
        [c setValuesForKeysWithDictionary:content];
        id request = ((id (*)(id, SEL, id, id, id))objc_msgSend)(NSClassFromString(@"UNNotificationRequest"), NSSelectorFromString(@"requestWithIdentifier:content:trigger:"), ident, c, nil);
        ((void (*)(id, SEL, id, id))objc_msgSend)(center, NSSelectorFromString(@"addNotificationRequest:withCompletionHandler:"), request, nil);
    };
    ((void (*)(id, SEL, NSUInteger, id))objc_msgSend)(center, NSSelectorFromString(@"requestAuthorizationWithOptions:completionHandler:"), 1 << 2, allowed);
}

#pragma mark Which one

- (MGWebKeeper *)website { return self.active.keeper ?: self.other.keeper; }

- (MGWeb *)webOfPanels {
    MGPanel *a = self.left, *b = self.right;
    MGPanel *here = a.place.isLocalFolder && !a.place.found ? a : b.place.isLocalFolder && !b.place.found ? b : nil, *there = a.place.server ? a : b.place.server ? b : nil;
    return here && there ? [MGWeb of:here.path and:there.path] : nil;
}

/// The site in the panels, or two folders that nobody has saved; with the reason when there is nothing.
- (MGWebKeeper *)webOrPair {
    MGWebKeeper *k = self.website;
    if (k) return k;
    MGWeb *pair = self.webOfPanels;
    if (pair) return [MGWebKeeper of:pair];
    MGAlert(self.window, L(@"Compare and Send"), L(@"Open the folder of the website in one panel, and its folder on the server (SFTP, FTPS or FTP) in the other one. Then choose this command again."));
    return nil;
}

#pragma mark Settings of the program

static NSArray<NSString *> *Wishes(void) { return [NSUserDefaults.standardUserDefaults stringArrayForKey:@"webWishes"] ?: @[]; }
static void Mark(NSString *key, NSString *ident, BOOL on) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSMutableArray *all = [([d stringArrayForKey:key] ?: @[]) mutableCopy];
    [all removeObject:ident];
    if (on) [all addObject:ident];
    [d setObject:all forKey:key];
}
- (void)wish:(BOOL)on of:(MGWebKeeper *)k { Mark(@"webWishes", k.web.ident, on); }
static BOOL Walks(MGWeb *web) { return ![[NSUserDefaults.standardUserDefaults stringArrayForKey:@"websApart"] containsObject:web.ident]; }

- (void)turnAtOnce:(BOOL)on of:(MGWebKeeper *)k in:(NSWindow *)window {
    if (!k) return;
    if (!on) { [self wish:NO of:k]; k.atOnce = NO; [self toast:L(@"Changes wait until you send them.")]; return; }
    MGBlock start = ^{
        NSString *why = k.refusal;
        if (!why) { k.atOnce = YES; [self toast:L(@"From now on every saved file goes to the server.")]; return; }
        if (!k.web.compared && ![MGFileOps isFar:k.web.here]) {   // the window compares, and after that it begins
            [self wish:YES of:k];
            [MGWebWindow open:k app:self page:MGWebPageSend path:nil];
            return;
        }
        MGAsk(window, L(@"Send Changes at Once"), why, @[L(@"Compare and Send…"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) [MGWebWindow open:k app:self page:MGWebPageSend path:nil]; });
    };
    if (k.web.isSaved) start(); else [self settingsOf:k.web in:window then:start];
}

#pragma mark Walking together

static NSString *standing, *standingAt;   // the site and the folder in it that both panels show

- (void)walkWith:(MGPanel *)panel {
    MGPanel *other = panel == self.left ? self.right : self.left;
    MGWebKeeper *k = panel.keeper;
    if (!k || other.keeper != k || !panel.place.server == !other.place.server) return;
    NSString *at = [MGWebRecord keyOf:panel.folderInWebsite], *before = [MGWebRecord keyOf:other.folderInWebsite];
    if ([at isEqualToString:before]) { standing = k.web.ident; standingAt = at; return; }
    if (![standing isEqualToString:k.web.ident] || ![standingAt isEqualToString:before] || !Walks(k.web)) return;
    // Not from here: this panel is still telling everybody about its folder.
    standingAt = at;
    NSString *relative = panel.folderInWebsite;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (panel.keeper == k && other.keeper == k && [panel.folderInWebsite isEqualToString:relative]) [self show:relative of:k in:other];
    });
}

/// Goes to a folder of the site, which may not be there yet.
- (void)show:(NSString *)relative of:(MGWebKeeper *)k in:(MGPanel *)panel {
    MGWeb *web = k.web;
    BOOL server = panel.place.server != nil;
    MGPlace *place = [MGPlace path:server ? [web thereOf:relative] : [web hereOf:relative]];
    if (relative.length) {
        place.absent = server ? L(@"This folder is not on the server") : L(@"This folder is not on this computer");
        __weak MGPanel *me = panel;
        place.make = ^{
            __block NSError *error;
            MGBackground(^{
                NSError *e;
                if (!server) [NSFileManager.defaultManager createDirectoryAtPath:[web hereOf:relative] withIntermediateDirectories:YES attributes:nil error:&e];
                else {
                    NSString *way = @"";
                    for (NSString *name in relative.pathComponents) {
                        way = [way stringByAppendingPathComponent:name];
                        e = nil;
                        MGItem *it = [web.server itemAt:[web insideOf:way] error:&e];
                        if (!it && ![web.server makeFolder:[web insideOf:way] error:&e]) break;
                        e = nil;
                    }
                }
                error = e;
            }, ^{ if (error) MGShowError(self.window, error); else [me reload]; });
        };
    }
    [panel goTo:place select:nil];
}

- (void)openWebsiteFolders:(MGWeb *)web {
    MGPanel *here = self.left, *there = self.right;
    if (here.place.server && !there.place.server) { here = self.right; there = self.left; }
    [here goTo:[MGPlace path:web.here] select:nil];
    [there goTo:[MGPlace path:web.there] select:nil];
    [self panelBecameActive:here];
    [here focusList];
}

#pragma mark Copies

/// The site on one side and the folder in it when `folder` is the other side of `from`.
static MGWeb *Pair(NSString *from, NSString *folder, NSString **relative) {
    NSString *a, *b;
    MGWeb *web = [MGWeb at:from relative:&a], *other = web ? [MGWeb at:folder relative:&b] : nil;
    if (!other || ![web.ident isEqualToString:other.ident] || ![[MGWebRecord keyOf:a] isEqualToString:[MGWebRecord keyOf:b]] || ![MGServerSpace at:from] == ![MGServerSpace at:folder]) return nil;
    *relative = a;
    return web;
}

- (BOOL)carryWeb:(NSArray<NSString *> *)paths to:(NSString *)folder {
    NSString *from = paths.firstObject.stringByDeletingLastPathComponent, *base;
    MGWeb *web = from ? Pair(from, folder, &base) : nil;
    if (!web) return NO;
    BOOL up = [MGServerSpace at:folder] != nil;
    NSMutableArray<NSString *> *ours = [NSMutableArray array], *skipped = [NSMutableArray array], *secret = [NSMutableArray array];
    for (NSString *p in paths) {
        if (![p.stringByDeletingLastPathComponent isEqualToString:from]) return NO;
        NSString *inside = base.length ? [NSString stringWithFormat:@"%@/%@", base, p.lastPathComponent] : p.lastPathComponent;
        if (![web skipsAnywhere:inside]) { [ours addObject:inside]; continue; }
        [skipped addObject:p];
        if ([MGWeb isSecret:p.lastPathComponent]) [secret addObject:p];
    }
    MGBlock rest = ^{ if (skipped.count) [self transfer:skipped to:folder move:NO on:self.window done:nil]; };
    MGBlock go = ^{ if (ours.count) [self carry:ours of:[MGWebKeeper of:web] up:up instead:^{ [self transfer:paths to:folder move:NO on:self.window done:nil]; }]; };
    if (up && secret.count) MGAsk(self.window, secret.count == 1 ? [NSString stringWithFormat:L(@"Send “%@” too?"), secret[0].lastPathComponent] : L(@"Send files with passwords?"),
        [NSString stringWithFormat:@"%@\n\n%@", L(@"These files usually hold passwords. On the server everybody who knows the address could download them."), MGNamesOf(secret)], @[L(@"Send"), L(@"Cancel")], YES, ^(NSInteger i) {
            if (i) [skipped removeObjectsInArray:secret];
            rest();
            go();
        });
    else { rest(); go(); }
    return YES;
}

/// `instead` copies them like any other files, when there is nothing in them that a site could compare.
- (void)carry:(NSArray<NSString *> *)paths of:(MGWebKeeper *)k up:(BOOL)up instead:(MGBlock)instead {
    [k lookAt:paths then:^(NSArray<MGWebFile *> *files, NSError *error) {
        if (error) { if (!MGIsCancelled(error)) MGShowError(self.window, error); return; }
        NSMutableArray<MGWebFile *> *go = [NSMutableArray array], *ask = [NSMutableArray array];
        NSUInteger same = 0;
        for (MGWebFile *f in files) switch (f->state) {
            case MGWebSent: same++; break;
            case MGWebToSend: case MGWebNew: case MGWebGone: [up ? go : f->state == MGWebToSend ? ask : (NSMutableArray *)nil addObject:f]; break;
            case MGWebNewer: case MGWebDeleted: case MGWebOnlyThere: [!up ? go : f->state == MGWebNewer ? ask : (NSMutableArray *)nil addObject:f]; break;
            case MGWebDeletedBoth: if (!up) [go addObject:f]; break;
            case MGWebGoneBoth: if (up) [go addObject:f]; break;
            case MGWebBoth: case MGWebDiffers: case MGWebUnchecked: [ask addObject:f]; break;
            case MGWebLink: case MGWebAlike: break;
        }
        void (^run)(NSArray<MGWebFile *> *) = ^(NSArray<MGWebFile *> *some) { [MGWebRun send:up ? some : @[] remove:@[] fetch:up ? @[] : some of:k app:self in:self.window then:nil]; };
        if (!go.count && !ask.count) {
            if (same || files.count) [self toast:up ? L(@"These files are on the server already.") : L(@"These files are the same here.")]; else instead();
            return;
        }
        if (!ask.count) { run(go); return; }
        NSString *text = up ? L(@"On the server they are not as this computer has sent them. Their versions from the server stay in the history here.") : L(@"They were changed here. The files from this computer go to the Trash.");
        if (go.count) text = [NSString stringWithFormat:@"%@ %@", text, L(@"The other ones are sent.")];
        MGAsk(self.window, ask.count == 1 ? [NSString stringWithFormat:@"%@: %@", up ? L(@"Replace with Mine") : L(@"Take from Server"), ask[0]->path.lastPathComponent] : [NSString stringWithFormat:L(@"Files that differ: %@"), MGFormatCount(ask.count)],
              [NSString stringWithFormat:@"%@\n\n%@", text, [MGWebRun namesOf:ask]], @[up ? L(@"Replace with Mine") : L(@"Take from Server"), L(@"Show Differences"), L(@"Leave as It Is")], YES, ^(NSInteger i) {
            if (i == 1) { [MGWebWindow open:k app:self page:up ? MGWebPageBoth : MGWebPageNewer path:ask[0]->path]; return; }
            run(i ? go : [go arrayByAddingObjectsFromArray:ask]);
        });
    }];
}

- (BOOL)removeWeb:(NSArray<MGItem *> *)items {
    MGWeb *web;
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    BOOL folders = NO;
    for (MGItem *it in items) {
        NSString *inside;
        MGWeb *w = [MGServerSpace at:it.path] ? [MGWeb at:it.path relative:&inside] : nil;
        if (!w || !inside.length || (web && ![w.ident isEqualToString:web.ident]) || [w skipsAnywhere:inside] || (it->attributes & MGAttrLink)) return NO;
        web = w;
        folders |= it->isFolder;
        [paths addObject:inside];
    }
    if (!web) return NO;
    MGWebKeeper *k = [MGWebKeeper of:web];
    [k lookAt:paths then:^(NSArray<MGWebFile *> *files, NSError *error) {
        if (error) { if (!MGIsCancelled(error)) MGShowError(self.window, error); return; }
        NSMutableArray<MGWebFile *> *there = [NSMutableArray array];
        for (MGWebFile *f in files) if (f->there && f->state != MGWebGone && f->state != MGWebGoneBoth && f->state != MGWebNew) [there addObject:f];
        NSArray<NSString *> *names = [items valueForKey:@"path"];
        MGAsk(self.window, [NSString stringWithFormat:L(@"Delete on the server: %@"), MGDescribe(names)],
              [NSString stringWithFormat:@"%@\n%@\n\n%@", [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(there.count)], L(@"A server has no Trash. The last versions stay in the history on this computer for 30 days."), MGNamesOf(names)],
              @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) {
            if (i) return;
            MGBlock empty = ^{
                if (!folders) return;
                NSMutableArray<NSString *> *some = [NSMutableArray array];
                [items enumerateObjectsUsingBlock:^(MGItem *it, NSUInteger n, BOOL *stop) { if (it->isFolder) [some addObject:paths[n]]; }];
                __block BOOL all;
                MGBackground(^{ all = [MGWebSend sweep:some of:web]; }, ^{ [self reloadBoth]; if (!all) [self toast:L(@"Files that are never sent stay on the server.")]; });
            };
            if (there.count) [MGWebRun send:@[] remove:there fetch:@[] of:k app:self in:self.window then:empty]; else empty();
        });
    }];
    return YES;
}

- (NSString *)twinOf:(MGItem *)item {
    NSString *inside;
    MGWeb *web = [MGServerSpace at:item.path] ? [MGWeb at:item.path relative:&inside] : nil;
    if (!web.compared || !inside.length || item->isFolder || [web skipsAnywhere:inside]) return nil;
    MGWebEntry *e = [web.record at:inside];
    NSString *path = [web hereOf:inside];
    MGWebSide *here = e ? [MGWebTree fileAt:path] : nil;
    return here && here->size == e->size && here->time == e->time && MGWebSameThere(item->size, item->modified, e->thereSize, e->thereTime, web.server.exactDates) ? path : nil;
}

#pragma mark Card

- (void)showWebCard:(MGPanel *)panel at:(NSView *)pill {
    [self panelBecameActive:panel];
    if ([self closeCard]) return;
    MGWebKeeper *k = panel.keeper;
    if (k) [self showCard:[self webCard:k] at:pill];
}

- (NSView *)webCard:(MGWebKeeper *)k {
    MGTheme *theme = MGTheme.current;
    MGWeb *web = k.web;
    __weak MGMain *me = self;
    NSMutableArray<NSView *> *stops = [NSMutableArray array], *views = [NSMutableArray array];
    void (^after)(MGBlock) = ^(MGBlock run) { [me closeCard]; dispatch_async(dispatch_get_main_queue(), run); };
    void (^open)(MGWebPage) = ^(MGWebPage page) { MGMain *app = me; if (app) [MGWebWindow open:k app:app page:page path:nil]; };

    NSImageView *sign = [NSImageView imageViewWithImage:MGSymbol(@"globe", nil)];
    sign.contentTintColor = theme.accent;
    NSTextField *name = MGLabel(web.name ?: @"", theme.text);
    name.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    NSStackView *head = MGRow(@[sign, name, MGLabel([NSString stringWithFormat:L(@"on %@"), web.server.title ?: @""], theme.dim), MGSpacer()]);
    head.spacing = 6;
    [views addObject:head];
    time_t last = k.lastTime ? (time_t)k.lastTime.timeIntervalSince1970 : (time_t)[MGWebKept of:web].history.firstObject.when.timeIntervalSince1970;
    [views addObject:MGLabel(last ? [NSString stringWithFormat:L(@"Last sent: %@"), MGGitWhen(last)] : L(@"Nothing was sent yet."), theme.dim)];
    [views addObject:MGLabel(k.isComparing ? [NSString stringWithFormat:L(@"Checking the server… files: %@"), MGFormatCount(k.seen)] : [MGGitPill askedText:k.compared], theme.dim)];

    // What has to be known, and the button that goes on.
    NSString *title = nil, *text = nil, *next = nil;
    if (k.problem) { title = L(@"No connection"); text = L(@"The program tries again by itself."); }
    else if (k.pause) {
        title = L(@"Paused: it waits for your decision");
        text = [MGWebPill reasonOf:k];
        next = k.pause == MGWebPauseLeft || k.pause == MGWebPauseSignIn ? L(@"Continue") : k.pause == MGWebPauseDirect ? L(@"Write into Files") : k.pause == MGWebPauseFolder ? nil : [NSString stringWithFormat:L(@"Send files: %@"), MGFormatCount(k.waiting)];
    } else if (k.held.count) {
        NSMutableArray *lines = [NSMutableArray array];
        for (NSString *path in [k.held.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) { if (lines.count == 4) { [lines addObject:@"…"]; break; } [lines addObject:[NSString stringWithFormat:@"%@: %@", path.lastPathComponent, k.held[path]]]; }
        title = [NSString stringWithFormat:L(@"Files that wait for your decision: %@"), MGFormatCount(k.held.count)];
        text = [lines componentsJoinedByString:@"\n"];
    } else if (k.odd) { title = [NSString stringWithFormat:L(@"Files that wait for your decision: %@"), MGFormatCount(k.odd)]; text = L(@"Decide in “Compare and Send” how it should be done."); }
    if (title) [views addObject:[MGWebNote title:title text:text]];

    NSUInteger all = k.up + k.down + k.odd;
    MGGitButton *check = MGGitPush(L(@"Check Server"), @"arrow.triangle.2.circlepath", ^{ after(^{ [me checkWeb:k]; }); });
    check.enabled = !k.isComparing;
    MGGitButton *see = MGGitPush(all ? [NSString stringWithFormat:L(@"See changes: %@"), MGFormatCount(all)] : L(@"Compare and Send…"), @"list.bullet", ^{ after(^{ open(MGWebPageSend); }); });
    see.stressed = !next && all;
    NSMutableArray<NSView *> *buttons = [NSMutableArray arrayWithObjects:check, see, nil];
    if (next) {
        MGGitButton *go = [MGGitButton title:next run:^{ after(^{ if (k.pause == MGWebPauseDirect) { web.direct = YES; if (web.isSaved) [web save]; } [k resume]; }); }];
        go.stressed = YES;
        NSStackView *first = MGRow(@[go, MGSpacer()]);
        [views addObject:first];
        [stops addObject:go];
    }
    NSStackView *row = [NSStackView stackViewWithViews:buttons];
    row.distribution = NSStackViewDistributionFillProportionally;
    row.spacing = 8;
    [views addObject:row];
    [stops addObjectsFromArray:buttons];

    void (^toggle)(NSString *, NSString *, BOOL, SEL) = ^(NSString *words, NSString *symbol, BOOL on, SEL action) {
        NSSwitch *s = MGToggle(words, on);
        s.controlSize = NSControlSizeSmall;
        s.target = me;
        s.action = action;
        NSImageView *image = [NSImageView imageViewWithImage:MGSymbol(symbol, nil)];
        image.contentTintColor = theme.accent;
        [image.widthAnchor constraintEqualToConstant:20].active = YES;
        NSStackView *line = MGRow(@[image, MGLabel(words, theme.text), MGSpacer(), s]);
        line.spacing = 6;
        [views addObject:line];
        [stops addObject:s];
    };
    toggle(L(@"Send Changes at Once"), @"arrow.up.to.line", k.atOnce, @selector(cardAtOnce:));
    if (web.isSaved) toggle(L(@"Panels Walk Together"), @"link", Walks(web), @selector(cardWalk:));

    void (^command)(NSString *, NSString *, NSString *, MGBlock) = ^(NSString *words, NSString *symbol, NSString *keys, MGBlock run) {
        NSButton *b = [me cardRow:words symbol:symbol keys:keys run:run ?: ^{}];
        b.enabled = run != nil;
        [views addObject:b];
        [stops addObject:b];
    };
    [views addObject:MGGitRule()];
    command(L(@"Compare and Send…"), @"list.bullet", @"⇧⌘K", ^{ open(MGWebPageSend); });
    command(L(@"History of Sending"), @"clock", nil, ^{ open(MGWebPageHistory); });
    if (web.isSaved) {
        command(L(@"Open Website"), @"globe", nil, ^{ [me openWebsite:nil]; });
        command(L(@"Show Both Folders"), @"rectangle.split.2x1", nil, ^{ [me openWebsiteFolders:web]; });
    }
    command(L(@"Terminal on the Server"), @"terminal", nil, web.server.exactDates ? ^{ [me terminalThere:nil]; } : (MGBlock)nil);
    [views addObject:MGGitRule()];
    command(web.isSaved ? L(@"Settings of the Website…") : L(@"Save as Website…"), web.isSaved ? @"gearshape" : @"plus.circle", nil, ^{ [me settingsOf:web in:me.window then:nil]; });
    return [self cardOf:views stops:stops];
}
- (void)cardAtOnce:(NSSwitch *)s {
    BOOL on = s.state;
    MGWebKeeper *k = self.website;
    [self closeCard];
    dispatch_async(dispatch_get_main_queue(), ^{ [self turnAtOnce:on of:k in:self.window]; });
}
- (void)cardWalk:(NSSwitch *)s {
    MGWeb *web = self.website.web;
    Mark(@"websApart", web.ident, !s.state);
    if (s.state) { standing = web.ident; standingAt = [MGWebRecord keyOf:self.other.folderInWebsite ?: @""]; [self walkWith:self.active]; }
}
- (void)checkWeb:(MGWebKeeper *)k {
    [k compare:YES then:^(NSError *error) { if (error && !MGIsCancelled(error)) MGShowError(self.window, error); else if (!error) [self toast:L(@"The server was checked.")]; }];
}

#pragma mark Commands

- (void)compareAndSend:(id)sender {
    MGWebKeeper *k = self.webOrPair;
    if (k) [MGWebWindow open:k app:self page:MGWebPageSend path:nil];
}
- (void)siteHistory:(id)sender { MGWebKeeper *k = self.webOrPair; if (k) [MGWebWindow open:k app:self page:MGWebPageHistory path:nil]; }
- (void)websiteSettings:(id)sender { if (self.website) [self settingsOf:self.website.web in:self.window then:nil]; }

- (void)saveAsWebsite:(id)sender {
    MGWeb *web = self.webOfPanels;
    // A folder on the server that is chosen in its list is as good as the open one.
    MGPanel *there = self.active.place.server ? self.active : self.other, *here = there == self.active ? self.other : self.active;
    NSArray<MGItem *> *chosen = there == self.active ? there.targets : nil;
    if (chosen.count == 1 && chosen[0]->isFolder && here.place.isLocalFolder && [sender isKindOfClass:NSMenuItem.class] && ((NSMenuItem *)sender).tag) web = [MGWeb of:here.path and:chosen[0].path];
    if (!web) { [self webOrPair]; return; }
    [self settingsOf:web in:self.window then:nil];
}

- (void)openWebsite:(id)sender {
    MGWebKeeper *k = self.website;
    if (!k) return;
    MGPanel *panel = self.active.keeper == k ? self.active : self.other;
    NSArray<MGItem *> *chosen = panel.targets;
    NSString *at = panel.folderInWebsite ?: @"";
    if (chosen.count == 1) at = at.length ? [NSString stringWithFormat:@"%@/%@", at, chosen[0]->name] : chosen[0]->name;
    [self openPageOf:k at:at in:self.window];
}
- (void)openPageOf:(MGWebKeeper *)k at:(NSString *)relative in:(NSWindow *)window {
    NSURL *page = [k.web pageOf:relative];
    if (page) { if (MGOutside.open) MGOutside.open(@[page], nil); else [NSWorkspace.sharedWorkspace openURL:page]; return; }
    MGAskValue(window, L(@"Open Website"), L(@"Where do visitors find this website?"), k.web.address.length ? k.web.address : @"https://", L(@"Open"), ^(NSString *typed) {
        if (!typed) return;
        NSString *address = [MGWeb addressFrom:typed];
        if (!address) { MGAlert(window, L(@"Open Website"), L(@"Enter an address that begins with http:// or https://.")); return; }
        k.web.address = address;
        if (k.web.isSaved) [k.web save];
        if ([k.web pageOf:relative]) [self openPageOf:k at:relative in:window];
    });
}

- (void)terminalThere:(id)sender {
    MGPanel *panel = self.active.place.server ? self.active : self.other.place.server ? self.other : nil;
    MGServerSpace *space = panel.place.server;
    if (space) [self terminalOf:space.server at:[space inside:panel.path] in:self.window];
    else if (self.website) [self terminalOf:self.website.web.server at:[self.website.web insideOf:@""] in:self.window];
}
- (void)terminalOf:(MGServer *)server at:(NSString *)folder in:(NSWindow *)window {
    MGSite *site = server.site;
    if (!site.isSFTP) { MGAlert(window, L(@"Terminal on the Server"), L(@"A terminal on the server needs SFTP.")); return; }
    NSString *command = [MGSsh terminalFor:site.host user:site.user port:site.port folder:folder];
    if (MGOutside.terminal) { MGOutside.terminal(command); return; }
    MGBackground(^{ [MGProcess runInTerminal:command folder:NSHomeDirectory()]; }, ^{});
}

#pragma mark Menus

- (void)nameWeb:(NSMenuItem *)item {
    NSString *action = NSStringFromSelector(item.action);
    MGWebKeeper *k = self.website;
    if ([action isEqualToString:@"syncFolders:"]) item.title = k || self.webOfPanels ? L(@"Compare and Send…") : L(@"Synchronize Folders…");
    else if ([action isEqualToString:@"toggleAutoSync:"]) {
        item.title = k ? L(@"Send Changes at Once") : L(@"Check for Differences Every 60 s");
        item.state = k ? k.atOnce : self.autoSync != nil;
    }
}
- (BOOL)canWeb:(NSString *)action {
    MGWebKeeper *k = self.website;
    if ([action isEqualToString:@"saveAsWebsite:"]) return !k.web.isSaved && (self.active.place.server || self.other.place.server);
    if ([action isEqualToString:@"rights:"]) return self.active.place.server && self.active.targets.count;
    if ([action isEqualToString:@"terminalThere:"]) return (self.active.place.server ?: self.other.place.server).server.site.isSFTP || k.web.server.site.isSFTP;
    return k != nil;
}

#pragma mark The end

- (BOOL)websWork { for (MGWebKeeper *k in MGWebKeeper.all) if (k.atOnce && (k.waiting || k.isSending)) return YES; return NO; }

- (BOOL)websHoldEnd:(void (^)(BOOL))answer {
    NSMutableArray<MGWebKeeper *> *open = [NSMutableArray array];
    NSUInteger count = 0;
    for (MGWebKeeper *k in MGWebKeeper.all) if (k.atOnce && (k.waiting || k.isSending)) { [open addObject:k]; count += MAX(k.waiting, 1u); }
    if (!open.count) return NO;
    MGAsk(self.window, [NSString stringWithFormat:L(@"Changes that wait to be sent: %@"), MGFormatCount(count)], [[open valueForKeyPath:@"web.name"] componentsJoinedByString:@"\n"],
          @[L(@"Send and Close"), L(@"Close"), L(@"Cancel")], NO, ^(NSInteger i) {
        if (i) { answer(i == 1); return; }
        __block NSUInteger left = open.count;
        for (MGWebKeeper *k in open) [k finish:^{
            if (--left) return;
            NSMutableArray *words = [NSMutableArray array];
            for (MGWebKeeper *one in open) if (one.waiting || one.held.count || one.problem) [words addObject:[NSString stringWithFormat:@"%@: %@", one.web.name, one.problem ?: [MGWebPill reasonOf:one] ?: [NSString stringWithFormat:L(@"Changes that wait to be sent: %@"), MGFormatCount(one.waiting + one.held.count)]]];
            if (!words.count) { answer(YES); return; }
            MGAsk(self.window, L(@"Not everything is on the server"), [words componentsJoinedByString:@"\n"], @[L(@"Close"), L(@"Cancel")], NO, ^(NSInteger j) { answer(!j); });
        }];
    });
    return YES;
}
@end
