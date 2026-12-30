#import "MGGoToWork.h"
#import "MGArchiveSpace.h"
#import "MGCloud.h"
#import "MGGitSpace.h"
#import "MGLocalization.h"
#import "MGPhoneSpace.h"
#import "MGProjects.h"
#import "MGServerWork.h"
#import "MGSidebar.h"

static MGWayTo *Way(MGWay way, NSString *name, NSString *path) {
    MGWayTo *w = [MGWayTo new];
    w.way = way;
    w.name = name;
    w.path = path;
    w.shown = path ? MGWritten(path) : nil;
    return w;
}

@implementation MGMain (GoTo)

- (NSArray<MGWayTo *> *)waysToGo {
    NSMutableArray<MGWayTo *> *all = [NSMutableArray array];
    NSMutableDictionary<NSString *, MGWayTo *> *known = [NSMutableDictionary dictionary];
    // One folder once, whatever knows it. The first one wins.
    void (^add)(MGWayTo *) = ^(MGWayTo *w) {
        if (w.path && known[w.path]) return;
        if (w.path) known[w.path] = w;
        [all addObject:w];
    };
    for (NSString *path in MGBookmarks.paths) {
        MGWayTo *w = Way(MGWayBookmark, [MGBookmarks nameOf:path] ?: MGFolderName(path), path);
        w.letter = [MGBookmarks letterOf:path];
        add(w);
    }
    for (MGPanel *panel in @[self.active, self.other]) {
        NSArray<MGPlace *> *places = panel.tabPlaces;
        for (NSUInteger i = 0; i < places.count; i++) {
            if (!places[i].isLocalFolder && !places[i].space) continue;
            MGWayTo *w = Way(MGWayTab, places[i].title, places[i].path);
            if (panel == self.active) w.what = @(i);
            add(w);
        }
    }
    for (MGWayTo *visited in MGRecent.shared.all) {
        MGWayTo *w = known[visited.path];
        if (!w) add(w = Way(MGWayRecent, MGFolderName(visited.path), visited.path));
        w.visits = visited.visits;
        w.last = visited.last;
    }
    for (NSArray<NSString *> *disk in self.sidebar.disks) add(Way(MGWayDisk, disk[0], disk[1]));
    for (MGCloud *c in MGClouds.shared.shown) add(Way(MGWayCloud, c.title, c.path));
    for (MGSite *site in MGSite.saved) {
        NSString *key = [MGServer keyOf:site];
        MGWayTo *w = Way(MGWayServer, site.name, key);
        w.what = site;
        add(w);
    }
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"git"]) for (MGProject *p in MGProjects.shared.repositories) add(Way(MGWayProject, p.name, p.path));
    [self commandsOf:NSApp.mainMenu under:nil to:all];
    return all;
}

/// What the menus can do now, under the names they have there.
- (void)commandsOf:(NSMenu *)menu under:(NSString *)way to:(NSMutableArray<MGWayTo *> *)all {
    if (menu == NSApp.servicesMenu) return;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu) {
            NSString *title = item.submenu.title.length ? item.submenu.title : item.title;
            [self commandsOf:item.submenu under:way ? [NSString stringWithFormat:@"%@ › %@", way, title] : title to:all];
            continue;
        }
        if (item.isSeparatorItem || item.hidden || !item.action || !item.title.length) continue;
        if (item.action == @selector(goTo:) || item.action == @selector(makeKeyAndOrderFront:)) continue;
        id target = [NSApp targetForAction:item.action to:item.target from:item];
        if (!target || ([target respondsToSelector:@selector(validateMenuItem:)] && ![target validateMenuItem:item])) continue;
        MGWayTo *w = Way(MGWayCommand, item.title, nil);
        w.shown = way;
        w.what = item;
        [all addObject:w];
    }
}

- (void)go:(MGGoing)mode {
    if (self.window.attachedSheet) return;
    MGPanel *panel = self.active;
    __weak MGMain *me = self;
    [MGGoToWindow over:self.window ways:self.waysToGo here:panel.path mode:mode chosen:^(MGWayTo *w, NSString *typed, BOOL other) { [me take:w typed:typed in:other ? me.other : panel]; }];
}
- (void)goTo:(id)sender { [self go:MGGoingAnywhere]; }
- (void)recentFolders:(id)sender { [self go:MGGoingRecent]; }

- (void)take:(MGWayTo *)w typed:(NSString *)typed in:(MGPanel *)panel {
    if (w.way == MGWayCommand && w) {
        NSMenuItem *item = w.what;
        dispatch_async(dispatch_get_main_queue(), ^{ [NSApp sendAction:item.action to:item.target from:item]; });   // after the window has gone
        return;
    }
    if (!panel.folded) [panel focusList];
    if (typed) {
        NSString *path = [MGCompleter pathOf:typed from:nil];
        if (path) [self visit:path in:panel]; else [self toast:[NSString stringWithFormat:L(@"I do not understand: %@"), typed]];
        return;
    }
    NSInteger tab = w.way == MGWayTab && w.what && panel == self.active ? [w.what integerValue] : -1;
    if (tab >= 0 && tab < panel.tabCount && [panel.tabPlaces[tab].path isEqualToString:w.path]) { [panel selectTab:tab]; return; }
    [self visit:w.path in:panel];
}

- (void)visit:(NSString *)path in:(MGPanel *)panel {
    MGServerSpace *space = [MGServerSpace at:path];
    if (space && !space.server.isConnected) {
        // The start folder of the site belongs to its key; any other path is a folder in it.
        [self sites:space.server.site goal:[path isEqualToString:space.key] ? nil : path in:panel];
        return;
    }
    if (space) { [panel find:path]; return; }
    NSString *onDisk = [MGArchiveSpace onDisk:path], *before = panel.path;
    __block BOOL there, disk = YES;
    MGBackground(^{
        there = [MGFileOps exists:onDisk];
        NSArray<NSString *> *parts = onDisk.pathComponents;
        if (!there && parts.count > 2 && [parts[1] isEqualToString:@"Volumes"]) disk = [MGFileOps exists:[@"/Volumes" stringByAppendingPathComponent:parts[2]]];
    }, ^{
        if (![panel.path isEqualToString:before]) return;   // somewhere else in the meantime
        if (there) { [panel find:path]; return; }
        if (!disk) { MGAlert(self.window, L(@"The disk is not connected"), MGWritten(path)); return; }
        BOOL bookmark = [MGBookmarks.paths containsObject:path], recent = [[MGRecent.shared.all valueForKey:@"path"] containsObject:path];
        if (!bookmark && !recent) { MGAlert(self.window, L(@"This folder is no longer there"), MGWritten(path)); return; }
        MGAsk(self.window, L(@"This folder is no longer there"), MGWritten(path), @[bookmark ? L(@"Remove from Bookmarks") : L(@"Remove from the list"), L(@"Cancel")], NO, ^(NSInteger i) {
            if (i) return;
            [MGRecent.shared forget:path];
            if (!bookmark) return;
            NSMutableArray *paths = [MGBookmarks.paths mutableCopy];
            [paths removeObject:path];
            MGBookmarks.paths = paths;
            [self placesChanged];
        });
    });
}

#pragma mark Where the user has been

- (void)arrived:(MGPanel *)panel {
    if ([panel.visited isEqualToString:panel.path]) return;   // only read again
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(stayed:) object:panel];
    panel.visited = nil;
    [self performSelector:@selector(stayed:) withObject:panel afterDelay:2];
}
- (void)stayed:(MGPanel *)panel {
    MGPlace *place = panel.place;
    if (panel.visited || place.found || (panel != self.left && panel != self.right)) return;
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(stayed:) object:panel];
    panel.visited = place.path;
    if (place.space && !place.server && ![MGArchiveSpace at:place.path]) return;   // phones and the past come and go
    [MGRecent.shared visit:place.path at:time(NULL)];
}

#pragma mark Bookmarks

- (void)renameBookmark:(NSString *)path {
    NSTextField *name = MGField([MGBookmarks nameOf:path] ?: @"", MGFolderName(path), 300), *letter = MGField([MGBookmarks letterOf:path] ?: @"", nil, 44);
    name.accessibilityLabel = L(@"Name");
    letter.accessibilityLabel = L(@"Letter (Ctrl+P twice, then the letter)");
    letter.alignment = NSTextAlignmentCenter;
    NSTextField *taken = MGNote(@" ");
    __block __weak NSWindow *sheet;
    __block __weak MGButton *save;
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    watcher.changed = ^{
        NSString *text = [letter.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        // The last one that was typed takes the place of the one before.
        if (text.length) text = [text substringWithRange:[text rangeOfComposedCharacterSequenceAtIndex:text.length - 1]].uppercaseString;
        if (![letter.stringValue isEqualToString:text]) letter.stringValue = text;
        NSString *owner = nil;
        for (NSString *p in MGBookmarks.paths) if (text.length && ![p isEqualToString:path] && [[MGBookmarks letterOf:p] isEqualToString:text]) owner = p;
        taken.stringValue = owner ? [NSString stringWithFormat:L(@"This letter belongs to: %@"), [MGBookmarks nameOf:owner] ?: MGFolderName(owner)] : @" ";
        save.title = owner ? L(@"Move It Here") : L(@"Save");
    };
    letter.delegate = watcher;
    MGButton *button = [MGButton title:L(@"Save") run:^{
        (void)watcher;
        [MGBookmarks set:path name:[name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] letter:letter.stringValue];
        MGEndSheet(sheet);
        [self placesChanged];
    }];
    save = button;
    NSString *keys = [L(@"Letter (Ctrl+P twice, then the letter)") stringByReplacingOccurrencesOfString:@"Ctrl+P" withString:@"⌘P"];
    sheet = MGSheet(self.window, @"star", L(@"Rename Bookmark"), MGColumn(@[MGForm(@[@[MGLabel(L(@"Name:"), nil), name], @[MGLabel([keys stringByAppendingString:@":"], nil), MGRow(@[letter, MGSpacer()])]]), taken]), NSMakeSize(520, 0),
                    @[button, [MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); }]]);
}
@end
