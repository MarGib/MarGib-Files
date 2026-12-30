// The windows about a website: its settings, and the rights of files on a server.
#import "MGWebWork.h"
#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import "MGWebRun.h"

/// Patterns next to each other, as many in a line as there is room for. Each of them goes away with a click.
@interface MGWebChips : NSView
@property (nonatomic, copy) NSArray<NSString *> *patterns;
@property (copy) void (^removed)(NSString *pattern);
@end
@implementation MGWebChips
- (BOOL)isFlipped { return YES; }
- (void)setPatterns:(NSArray<NSString *> *)patterns {
    _patterns = [patterns copy];
    __weak MGWebChips *me = self;
    NSMutableArray *views = [NSMutableArray array];
    for (NSString *p in patterns) {
        MGButton *b = [MGButton title:p run:^{ if (me.removed) me.removed(p); }];
        b.image = [MGSymbol(@"xmark", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:8 weight:NSFontWeightSemibold]];
        b.imagePosition = NSImageTrailing;
        b.bezelStyle = NSBezelStyleRecessed;
        b.showsBorderOnlyWhileMouseInside = NO;
        b.controlSize = NSControlSizeSmall;
        b.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
        b.toolTip = [NSString stringWithFormat:@"%@: %@", L(@"Remove"), p];
        b.accessibilityLabel = b.toolTip;
        [views addObject:b];
    }
    self.subviews = views;
    [self place];
}
- (void)place {
    enum { Gap = 6 };
    CGFloat x = 0, y = 0, high = 0, width = self.superview ? self.superview.bounds.size.width : self.bounds.size.width;
    for (NSView *v in self.subviews) {
        NSSize size = v.fittingSize;
        size.width = MIN(size.width, width);
        if (x && x + size.width > width) { x = 0; y += high + Gap; }
        v.frame = NSMakeRect(x, y, size.width, size.height);
        x += size.width + Gap;
        high = size.height;
    }
    NSSize all = NSMakeSize(width, y + high);
    if (!NSEqualSizes(all, self.frame.size)) [super setFrameSize:all];
}
- (void)resizeWithOldSuperviewSize:(NSSize)old { [self place]; }
@end

/// A text in a card, which would touch its edges.
static NSView *MGPadded(NSView *view) {
    NSStackView *box = MGColumn(@[view]);
    box.edgeInsets = NSEdgeInsetsMake(6, 0, 8, 0);
    return box;
}

@implementation MGMain (WebSheets)

- (void)settingsOf:(MGWeb *)web in:(NSWindow *)window then:(MGBlock)then {
    MGTheme *theme = MGTheme.current;
    MGWebKeeper *k = [MGWebKeeper of:web];
    BOOL fresh = !web.isSaved;
    NSTextField *name = MGField(web.name.length ? web.name : web.here.lastPathComponent, L(@"Name"), 300), *address = MGField(web.address ?: @"", @"https://example.org", 300);
    NSTextField *here = [MGPathLabel path:web.here prefix:@""], *there = MGLabel([web.server addressOf:[web insideOf:@""]], theme.dim);
    there.lineBreakMode = NSLineBreakByTruncatingMiddle;
    there.toolTip = there.stringValue;
    [there setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSGridView *first = MGForm(@[@[MGLabel(L(@"Name"), theme.text), name], @[MGLabel(L(@"Open Website"), theme.text), address], @[MGLabel(L(@"On this computer"), theme.text), here], @[MGLabel(L(@"On the server"), theme.text), there]]);
    [first setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    for (int i = 0; i < 4; i++) [first rowAtIndex:i].height = i < 2 ? 25 : 18;
    name.accessibilityLabel = L(@"Name");
    address.accessibilityLabel = L(@"Address for visitors, for “Open Website”");

    MGWebChips *chips = [[MGWebChips alloc] initWithFrame:NSMakeRect(0, 0, 480, 80)];
    NSScrollView *scroll = [NSScrollView new];
    scroll.documentView = chips;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    [scroll.heightAnchor constraintEqualToConstant:98].active = YES;
    chips.autoresizingMask = NSViewWidthSizable;
    chips.patterns = web.skipped;
    __block __weak NSWindow *sheet;
    __weak MGWebChips *some = chips;
    void (^take)(NSString *) = ^(NSString *p) { NSMutableArray *rest = [some.patterns mutableCopy]; [rest removeObject:p]; some.patterns = rest; };
    chips.removed = ^(NSString *p) {
        if (![MGWeb guardsSecrets:p]) { take(p); return; }
        MGAsk(sheet, L(@"Send files with passwords?"), L(@"These files usually hold passwords. On the server everybody who knows the address could download them."), @[L(@"Remove"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) take(p); });
    };
    NSTextField *more = MGField(@"", @"*.log", 180);
    more.accessibilityLabel = L(@"Never send these files");
    __weak NSTextField *typed = more;
    MGBlock add = ^{
        NSString *p = [typed.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        while (p.length > 1 && [p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
        if (p.length && ![p isEqualToString:@"/"] && ![some.patterns containsObject:p]) some.patterns = [some.patterns arrayByAddingObject:p];
        typed.stringValue = @"";
    };
    MGButton *plus = [MGButton title:L(@"Add") run:add];
    NSTextField *how = MGNote(L(@"A name, also with * and ?, fits in every folder: *.log. With a slash in front it fits only at the top: /stats."));
    how.textColor = theme.dim;
    NSStackView *list = MGColumn(@[scroll, MGRow(@[more, plus, MGSpacer()]), how]);
    list.spacing = 8;
    list.edgeInsets = NSEdgeInsetsMake(8, 0, 9, 0);
    NSView *second = MGCard(L(@"Never send these files"), @[@[list]]);

    NSSwitch *once = MGToggle(L(@"Send changes at once after saving"), k.atOnce);
    NSTextField *what = MGNote(L(@"It begins after the first comparison. The program stops and asks when somebody has changed the same file on the server, when more than 20 files change at a time, and when something would have to be deleted on the server."));
    what.textColor = theme.dim;
    NSView *third = MGCard(nil, @[@[L(@"Send changes at once after saving"), once], @[MGPadded(what)]]);
    NSMutableArray<NSView *> *parts = [NSMutableArray arrayWithObjects:first, second, third, nil];
    if ([web.server.site.protocol isEqualToString:@"FTP"]) {
        NSTextField *open = MGNote(L(@"This connection sends the password and the files without encryption. Ask the hosting company about SFTP or FTPS."));
        open.textColor = [theme ink:theme.warn];
        [parts addObject:open];
    }
    if (fresh) { NSTextField *calm = MGNote(L(@"Nothing is sent or deleted now.")); calm.textColor = theme.dim; [parts addObject:calm]; }

    __weak MGMain *me = self;
    __weak NSSwitch *toggle = once;
    MGBlock save = ^{
        if (typed.stringValue.length) add();
        NSString *site = [address.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *good = site.length ? [MGWeb addressFrom:site] : @"";
        if (!good) { MGAlert(sheet, L(@"Open Website"), L(@"Enter an address that begins with http:// or https://.")); return; }
        NSString *called = [name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        web.name = called.length ? called : web.here.lastPathComponent;
        web.address = good;
        BOOL skips = ![web.skipped isEqualToArray:some.patterns], on = toggle.state;
        web.skipped = some.patterns;
        [web save];
        MGEndSheet(sheet);
        if (skips) [k did:@[]];
        [me reloadBoth];
        if (then) then();
        if (!me) return;
        if (on != k.atOnce) [me turnAtOnce:on of:k in:window];
        if (fresh && !then && !(on && !k.atOnce)) [MGWebWindow open:k app:me page:MGWebPageSend path:nil];
    };
    NSMutableArray *buttons = [NSMutableArray arrayWithObject:[MGButton title:fresh ? L(@"Save and Compare") : L(@"Save") run:save]];
    [buttons addObject:[MGButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); }]];
    if (!fresh) [buttons addObject:[MGButton title:L(@"Remove from List") run:^{ MGMain *app = me; [app forgetWebsite:web in:sheet then:^{ MGEndSheet(sheet); }]; }]];
    NSStackView *content = MGColumn(parts);
    content.spacing = 12;
    sheet = MGSheet(window, @"globe", fresh ? L(@"New Website") : L(@"Settings of the Website"), content, NSMakeSize(560, 300), buttons);
    // Return in the field for patterns adds one, and does not save yet.
    more.target = plus;
    more.action = @selector(performClick:);
    [sheet makeFirstResponder:name];
    [chips place];
}

- (void)forgetWebsite:(MGWeb *)web in:(NSWindow *)window then:(MGBlock)then {
    MGAsk(window, [NSString stringWithFormat:L(@"Remove the website “%@” from the list?"), web.name], L(@"The files stay on both sides. The program forgets the settings, the history of sending and the earlier versions of files from the server."),
          @[L(@"Remove"), L(@"Cancel")], YES, ^(NSInteger i) {
        if (i) return;
        [MGWebKeeper of:web].atOnce = NO;
        [web forget];
        if (then) then();
        MGBackground(^{ [[MGWebKept of:web] clear]; }, ^{ [self reloadBoth]; });
    });
}

#pragma mark Rights

- (void)rights:(id)sender {
    MGServerSpace *space = self.active.place.server;
    NSArray<MGItem *> *items = self.active.targets;
    if (!space || !items.count) return;
    MGTheme *theme = MGTheme.current;
    BOOL folders = NO, files = NO;
    for (MGItem *it in items) { folders |= it->isFolder; files |= !it->isFolder; }
    int mode = items[0]->mode >= 0 ? items[0]->mode & 0777 : folders ? 0755 : 0644;
    NSMutableArray<NSButton *> *boxes = [NSMutableArray array];
    NSMutableArray *rows = [NSMutableArray array];
    NSTextField *number = MGField([NSString stringWithFormat:@"%03o", mode], @"644", 70), *warning = MGNote(L(@"Everybody on this server could change it. Hosting companies often refuse to show such files."));
    number.accessibilityLabel = L(@"The same as a number");
    warning.textColor = [theme ink:theme.warn];
    MGFieldWatcher *clicks = [MGFieldWatcher new], *types = [MGFieldWatcher new];
    NSArray *who = @[L(@"Owner"), L(@"Group"), L(@"Everybody else")], *what = @[L(@"Read"), L(@"Write"), folders && !files ? L(@"Enter|folder") : L(@"Run|file")];
    for (int w = 0; w < 3; w++) {
        NSMutableArray *line = [NSMutableArray array];
        for (int k = 0; k < 3; k++) {
            NSButton *b = MGCheckbox(what[k], mode >> (8 - w * 3 - k) & 1);
            b.target = clicks;
            b.action = @selector(toggled:);
            [boxes addObject:b];
            [line addObject:b];
        }
        NSStackView *all = [NSStackView stackViewWithViews:line];
        all.spacing = 14;
        [rows addObject:@[who[w], all]];
    }
    [rows addObject:@[L(@"The same as a number"), number]];
    int (^now)(void) = ^int { int m = 0; for (NSButton *b in boxes) m = m << 1 | (b.state == NSControlStateValueOn); return m; };
    warning.alphaValue = mode & 2 ? 1 : 0;   // keeps its room, so the window does not jump
    clicks.changed = ^{ number.stringValue = [NSString stringWithFormat:@"%03o", now()]; warning.alphaValue = now() & 2 ? 1 : 0; };
    __block __weak NSButton *go;
    types.changed = ^{
        NSString *t = number.stringValue;
        BOOL good = t.length == 3 && [t rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"01234567"].invertedSet].location == NSNotFound;
        go.enabled = good;
        if (!good) return;
        int m = (int)strtol(t.UTF8String, NULL, 8);
        for (int i = 0; i < 9; i++) boxes[i].state = m >> (8 - i) & 1;
        warning.alphaValue = m & 2 ? 1 : 0;
    };
    number.delegate = types;
    NSMutableArray<NSView *> *parts = [NSMutableArray arrayWithObject:MGCard(nil, rows)];
    [boxes enumerateObjectsUsingBlock:^(NSButton *b, NSUInteger i, BOOL *stop) { b.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", who[i / 3], what[i % 3]]; }];
    NSButton *inside;
    if (folders) {
        inside = MGCheckbox(L(@"Also for everything inside"), NO);
        NSTextField *note = MGNote(L(@"Files inside do not get the right to be entered."));
        note.textColor = theme.dim;
        [parts addObjectsFromArray:@[inside, note]];
    }
    [parts addObject:warning];
    __block __weak NSWindow *sheet;
    __block NSArray *alive = @[clicks, types];   // the controls do not keep them
    __weak MGMain *me = self;
    MGButton *set = [MGButton title:L(@"Change") run:^{
        int m = now();
        BOOL deep = inside.state == NSControlStateValueOn;
        alive = nil;
        MGEndSheet(sheet);
        [me change:items of:space mode:m deep:deep];
    }];
    go = set;
    NSString *title = [NSString stringWithFormat:L(@"Permissions: %@"), MGDescribe([items valueForKey:@"path"])];
    NSStackView *content = MGColumn(parts);
    content.spacing = 10;
    sheet = MGSheet(self.window, @"lock.doc", title, content, NSMakeSize(460, 200), @[set, [MGButton title:L(@"Cancel") run:^{ alive = nil; MGEndSheet(sheet); }]]);
}

- (void)change:(NSArray<MGItem *> *)items of:(MGServerSpace *)space mode:(int)mode deep:(BOOL)deep {
    MGJob *job = [MGJob new];
    job.title = [NSString stringWithFormat:L(@"Permissions: %@"), MGDescribe([items valueForKey:@"path"])];
    job.symbol = @"lock.doc";
    [self.queue add:job];
    MGServer *server = space.server;
    BOOL onlyFolders = YES;
    for (MGItem *it in items) onlyFolders &= it->isFolder;
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool {
        // First what is inside: without the right to enter, nothing below could be reached any more.
        __block NSUInteger done = 0;
        __block __weak void (^again)(NSString *, BOOL, BOOL);
        void (^change)(NSString *, BOOL, BOOL) = ^(NSString *path, BOOL folder, BOOL top) {
            if (![job proceed]) return;
            job.current = path.lastPathComponent;
            if (folder && deep) {
                NSError *e;
                NSArray<MGItem *> *all = [server list:path cancelled:nil error:&e];
                if (!all) [job report:e];
                for (MGItem *it in all) if (!it->isParent && !(it->attributes & MGAttrLink)) again([path stringByAppendingPathComponent:it->name], it->isFolder, NO);
            }
            // Of a file inside of a folder "enter" is not what was meant.
            int m = !folder && !top && onlyFolders ? mode & 0666 : mode;
            NSError *e;
            if (![server set:path mode:m error:&e]) [job report:e]; else done++;
        };
        again = change;
        for (MGItem *it in items) change([space inside:it.path], it->isFolder, YES);
        [job endWithDetail:[NSString stringWithFormat:L(@"files: %@"), MGFormatCount(done)]];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (job.state == MGJobFailed) MGShowError(self.window, MGError(job.detail)); else if (job.state == MGJobDone) [self toast:L(@"The permissions were changed.")];
            [self reloadBoth];
        });
    } }];
}
@end
