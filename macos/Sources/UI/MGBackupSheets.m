// The dialogs about backups: a new one and its settings, bringing files back, and clearing old versions.
#import "MGBackupWork.h"
#import "MGBackupWindow.h"
#import "MGChips.h"
#import "MGCloud.h"
#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import "MGWebLook.h"

static NSColor *theme(void) { return MGTheme.current.text; }
static NSTextField *Small(NSString *text) {
    NSTextField *f = MGNote(text);
    f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    f.textColor = MGTheme.current.dim;
    return f;
}
/// A command as the title of its window.
static NSString *Titled(NSString *command) { return [command stringByReplacingOccurrencesOfString:@"…" withString:@""]; }
/// Whether macOS lets go of the content of files there.
static BOOL CanLetGo(NSString *root) { return [root containsString:@"/Library/Mobile Documents/"]; }

@implementation MGMain (BackupSheets)

- (void)settingsOfBackup:(MGBackup *)known sources:(NSArray<NSString *> *)sources in:(NSWindow *)window then:(MGBlock)then {
    enum { Width = 580 };
    MGTheme *theme = MGTheme.current;
    // The clouds of this Mac, and those of the backup that are away now.
    NSMutableArray<NSDictionary *> *roots = [[MGBackup rootsOf:MGClouds.shared.shown] mutableCopy];
    NSMutableArray<MGCloud *> *clouds = [MGClouds.shared.shown mutableCopy];
    NSArray<NSString *> *had = [known.places valueForKey:@"root"];
    for (MGBackupPlace *p in known.places) if (![[roots valueForKey:@"root"] containsObject:p.root]) { [roots addObject:@{ @"root": p.root, @"service": p.service, @"title": p.title }]; }
    if (!roots.count) { MGAlert(window, Titled(L(@"Backup to Clouds…")), L(@"No cloud was found on this computer. Install the program of a cloud, or add its folder in Settings.")); return; }

    __block __weak NSWindow *sheet;
    NSMutableArray<NSString *> *folders = [NSMutableArray array];
    NSString *refused;
    for (NSString *s in known ? known.sources : sources) {
        NSString *why = known ? nil : [MGBackup refusalOf:s with:folders roots:[roots valueForKey:@"root"]];
        if (why) refused = refused ?: why; else [folders addObject:s];
    }
    if (refused && !folders.count) { MGAlert(window, Titled(L(@"Backup to Clouds…")), refused); return; }

    NSTextField *name = MGField(known.name ?: folders.firstObject.lastPathComponent ?: @"", L(@"Name"), 300);
    name.enabled = !known;   // folders in the clouds are called so
    name.accessibilityLabel = L(@"Name");

    MGChips *chips = [[MGChips alloc] initWithFrame:NSMakeRect(0, 0, Width - 40, 24)];
    chips.titleOf = ^(NSString *path) { return path.lastPathComponent; };
    chips.words = folders;
    NSScrollView *(^scrolled)(NSView *, CGFloat) = ^(NSView *view, CGFloat high) {
        NSScrollView *s = [NSScrollView new];
        s.documentView = view;
        view.autoresizingMask = NSViewWidthSizable;
        s.hasVerticalScroller = YES;
        s.autohidesScrollers = YES;
        s.drawsBackground = NO;
        [s.heightAnchor constraintEqualToConstant:high].active = YES;
        return s;
    };
    NSTextField *amount = MGLabel(@"", theme.dim), *space = Small(@" ");
    amount.font = MGTheme.digits;
    [amount setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];

    // The clouds.
    NSMutableArray<NSButton *> *boxes = [NSMutableArray array];
    NSMutableArray<NSTextField *> *rooms = [NSMutableArray array];
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    NSMutableArray<NSArray *> *rows = [NSMutableArray array];
    for (NSUInteger i = 0; i < roots.count; i++) {
        NSButton *box = MGCheckbox(roots[i][@"title"], known ? [had containsObject:roots[i][@"root"]] : roots.count == 1);
        box.toolTip = roots[i][@"root"];
        box.target = watcher;
        box.action = @selector(toggled:);
        NSTextField *room = MGLabel(@"", theme.dim);
        room.font = MGTheme.digits;
        [boxes addObject:box];
        [rooms addObject:room];
        NSStackView *line = MGRow(@[box, MGSpacer(), room]);
        [line.heightAnchor constraintEqualToConstant:29].active = YES;
        [rows addObject:@[line]];
    }
    NSView *places = MGCard(nil, rows);
    if (rows.count > 5) {
        places.frame = NSMakeRect(0, 0, Width - 40, 31 * rows.count);
        places = scrolled(places, 31 * 5);
    }
    NSButton *each = MGCheckbox(L(@"All of Them"), NO);
    each.toolTip = L(@"Every cloud where the copy has room, or where the room is not known");
    each.allowsMixedState = YES;
    each.hidden = roots.count < 2;

    __block int64_t bytes = 0;
    __block NSUInteger count = 0, turn = 0;
    __block BOOL counting = NO;
    MGBlock show = ^{
        NSUInteger on = 0;
        NSString *disk = nil;
        for (NSUInteger i = 0; i < boxes.count; i++) {
            on += boxes[i].state;
            MGCloud *c = i < clouds.count ? clouds[i] : nil;
            int64_t left = c.free - (known ? 0 : bytes);
            rooms[i].stringValue = !c ? L(@"waits") : c.free < 0 ? L(@"free space unknown") : left < 0 && boxes[i].state ? [NSString stringWithFormat:L(@"not enough space: %@ free"), MGFormatSpace(c.free, 0)]
                : boxes[i].state && bytes && !known ? [NSString stringWithFormat:L(@"%@ free, %@ after the copy"), MGFormatSpace(c.free, 0), MGFormatSpace(left, 0)] : [NSString stringWithFormat:L(@"%@ free"), MGFormatSpace(c.free, 0)];
            rooms[i].textColor = c && c.free >= 0 && left < 0 && boxes[i].state ? [theme ink:theme.warn] : theme.dim;
            rooms[i].toolTip = c && c.free < 0 ? [NSString stringWithFormat:L(@"free space unknown, see the program of %@"), c.title] : nil;
            if (boxes[i].state && c && !c.isDisk) disk = disk ?: c.path;
        }
        each.state = !on ? NSControlStateValueOff : on == boxes.count ? NSControlStateValueOn : NSControlStateValueMixed;
        NSUInteger full = 0;
        for (NSUInteger i = 0; i < boxes.count; i++) if (boxes[i].state && i < clouds.count && !clouds[i].isDisk) full++;
        int64_t free = disk ? [MGBackupRun freeAt:disk] : -1;
        space.stringValue = !known && full && bytes ? [NSString stringWithFormat:L(@"Until the programs of the clouds have sent them, the copies take up to %@ on this computer. Free: %@."), MGFormatBytes(bytes * (int64_t)full), MGFormatBytes(MAX(0, free))] : @" ";
        space.textColor = free >= 0 && bytes * (int64_t)full + [MGBackupRun reserveAt:disk] > free ? [theme ink:theme.warn] : theme.dim;
        amount.stringValue = counting ? L(@"Counting…") : count ? [NSString stringWithFormat:@"%@, %@", [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(count)], MGFormatBytes(bytes)] : @"";
    };
    // How much it is. Reads lists of folders only, and stops when others are chosen or the sheet is gone.
    __block BOOL gone = NO;
    MGBlock measure = ^{
        NSUInteger mine = ++turn;
        NSArray *these = [folders copy];
        counting = these.count > 0;
        count = 0;
        bytes = 0;
        show();
        if (!these.count) return;
        MGBackup *trial = [MGBackup named:@"-" sources:these roots:@[] computer:@"-"];
        __block MGBackupLook *look;
        MGBackground(^{ look = [MGBackupLook at:trial deep:NO cancelled:^BOOL { return gone || turn != mine; }]; }, ^{
            if (gone || turn != mine) return;
            counting = NO;
            count = look.count;
            bytes = look.bytes;
            show();
        });
    };
    __weak MGChips *some = chips;
    chips.removed = ^(NSString *path) { [folders removeObject:path]; some.words = folders; measure(); };
    MGButton *add = [MGButton title:L(@"Add a Folder…") run:^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.canChooseFiles = NO;
        panel.canChooseDirectories = panel.allowsMultipleSelection = YES;
        panel.prompt = L(@"Add");
        [panel beginSheetModalForWindow:sheet completionHandler:^(NSModalResponse r) {
            if (r != NSModalResponseOK) return;
            NSString *why;
            for (NSURL *url in panel.URLs) {
                NSString *no = [MGBackup refusalOf:url.path with:folders roots:[roots valueForKey:@"root"]];
                if (no) why = no; else [folders addObject:url.path];
            }
            some.words = folders;
            measure();
            if (why) dispatch_async(dispatch_get_main_queue(), ^{ MGAlert(sheet, Titled(L(@"Add a Folder…")), why); });
        }];
    }];
    NSTextField *(^caption)(NSString *) = ^(NSString *text) {
        NSTextField *f = MGLabel(text, MGTheme.quiet);
        f.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightSemibold];
        return f;
    };
    NSStackView *first = MGColumn(@[MGNamed(L(@"Name"), name), MGRow(@[caption(L(@"What to copy")), MGSpacer(), amount]), scrolled(chips, folders.count > 4 ? 50 : 26), MGRow(@[add, MGSpacer()])]);
    first.spacing = 7;

    NSStackView *to = MGColumn(@[MGRow(@[caption(L(@"To")), MGSpacer(), each]), places]);
    to.spacing = 6;

    // When, and with a password.
    NSPopUpButton *when = [NSPopUpButton new];
    for (MGBackupWhen w = MGBackupByHand; w <= MGBackupAfterChanges; w++) [when addItemWithTitle:MGBackupWhenName(w)];
    [when selectItemAtIndex:known ? known.when : MGBackupDaily];
    NSTextField *only = Small(L(@"Only while the program is running. A copy that was missed is made two minutes after the next start."));
    NSSwitch *lock = MGToggle(L(@"Encrypt with a password (.mgenc)"), known.isEncrypted);
    NSTextField *password = MGSecretField(), *again = MGSecretField(), *plain = Small(L(@"The cloud sees only the names and sizes of the files. Without the password nobody can bring the copy back, not even you."));
    password.placeholderString = password.accessibilityLabel = L(@"Password");
    again.placeholderString = again.accessibilityLabel = L(@"Again|password");
    NSButton *keep = MGCheckbox(L(@"Remember in the Keychain"), NO);
    keep.toolTip = L(@"macOS keeps the password encrypted. After an update of MarGib Files it may ask for permission.");
    MGButton *change = [MGButton title:L(@"Change the Password…") run:^{ }];
    NSStackView *secret = MGRow(@[password, again, keep]);
    [password.widthAnchor constraintEqualToAnchor:again.widthAnchor].active = YES;
    [password.widthAnchor constraintGreaterThanOrEqualToConstant:130].active = YES;
    __block BOOL changing = NO;
    NSTextField *anew = Small(L(@"A new copy begins next to the old one. The old files stay in the clouds as they are, until you delete them yourself."));
    anew.textColor = [theme ink:theme.warn];
    NSStackView *locks = MGColumn(@[plain, change, secret, anew]);
    locks.detachesHiddenViews = YES;
    locks.spacing = 7;
    __weak NSSwitch *locking = lock;
    MGBlock suit = ^{
        BOOL on = locking.state, was = known.isEncrypted, fresh = on && (!was || changing);
        secret.hidden = !fresh;
        change.hidden = !on || fresh;
        anew.hidden = !known || !known.last || (on == was && !changing);
        CGFloat high = sheet.contentView.fittingSize.height;
        if (sheet && high > sheet.contentView.frame.size.height) [sheet setContentSize:NSMakeSize(sheet.contentView.frame.size.width, high)];
    };
    change.block = ^{ changing = YES; suit(); [sheet makeFirstResponder:password]; };
    MGFieldWatcher *turned = [MGFieldWatcher new];
    turned.changed = ^{ suit(); if (locking.state && !secret.hidden) [sheet makeFirstResponder:password]; };
    lock.target = turned;
    lock.action = @selector(toggled:);
    // A control and what it means belong together, without a line between them.
    NSStackView *(^group)(NSString *, NSView *, NSView *) = ^(NSString *title, NSView *control, NSView *below) {
        NSStackView *s = MGColumn(@[MGRow(@[MGLabel(title, theme.text), MGSpacer(), control]), below]);
        s.spacing = 5;
        s.edgeInsets = NSEdgeInsetsMake(6, 0, 8, 0);
        control.accessibilityLabel = title;
        return s;
    };
    NSMutableArray *settings = [NSMutableArray arrayWithObjects:@[group(L(@"When"), when, only)], @[group(L(@"Encrypt with a password (.mgenc)"), lock, locks)], nil];
    NSSwitch *away = MGToggle(L(@"After sending keep the copy only in the cloud"), known.onlyThere);
    BOOL can = NO;
    for (NSDictionary *r in roots) can |= CanLetGo(r[@"root"]);
    if (can) [settings addObject:@[L(@"After sending keep the copy only in the cloud"), away]];

    NSMutableArray<NSView *> *parts = [NSMutableArray arrayWithObjects:first, to, MGCard(nil, settings), nil];
    MGChips *rules = nil;
    NSTextField *more = nil;
    MGBlock another = nil;
    if (known) {
        rules = [[MGChips alloc] initWithFrame:NSMakeRect(0, 0, Width - 70, 50)];
        rules.words = known.skipped;
        __weak MGChips *list = rules;
        rules.removed = ^(NSString *p) { NSMutableArray *rest = [list.words mutableCopy]; [rest removeObject:p]; list.words = rest; };
        more = MGField(@"", @"*.log", 180);
        more.accessibilityLabel = L(@"Never copy these files");
        __weak NSTextField *typed = more;
        another = ^{
            NSString *p = [typed.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            while (p.length > 1 && [p hasSuffix:@"/"]) p = [p substringToIndex:p.length - 1];
            if (p.length && ![p isEqualToString:@"/"] && ![list.words containsObject:p]) list.words = [list.words arrayByAddingObject:p];
            typed.stringValue = @"";
        };
        MGButton *plus = [MGButton title:L(@"Add") run:another];
        more.target = plus;
        more.action = @selector(performClick:);
        NSStackView *box = MGColumn(@[scrolled(rules, 77), MGRow(@[more, plus])]);
        box.spacing = 7;
        box.edgeInsets = NSEdgeInsetsMake(7, 0, 8, 0);
        [parts addObject:MGCard(L(@"Never copy these files"), @[@[box]])];
    } else [parts addObject:space];
    [parts addObject:Small(L(@"The backup deletes nothing in the clouds."))];

    watcher.changed = show;
    __weak NSButton *whole = each;
    MGFieldWatcher *every = [MGFieldWatcher new];
    every.changed = ^{
        BOOL on = NO;
        BOOL (^fits)(NSUInteger) = ^BOOL(NSUInteger i) { return i < clouds.count && (clouds[i].free < 0 || clouds[i].free >= bytes); };
        for (NSUInteger i = 0; i < boxes.count; i++) on |= !boxes[i].state && fits(i);
        for (NSUInteger i = 0; i < boxes.count; i++) boxes[i].state = on && fits(i);
        (void)whole;
        show();
    };
    each.target = every;
    each.action = @selector(toggled:);

    __weak MGMain *me = self;
    __block BOOL saving = NO;
    __weak NSTextField *extra = more;
    MGBlock save = ^{
        (void)watcher; (void)turned; (void)every;   // they live as long as the sheet
        if (saving) return;
        if (extra.stringValue.length && another) another();
        void (^stop)(NSString *, NSView *) = ^(NSString *why, NSView *at) { MGAlert(sheet, sheet.title, why); if (at) [sheet makeFirstResponder:at]; };
        NSMutableArray *chosen = [NSMutableArray array];
        for (NSUInteger i = 0; i < boxes.count; i++) if (boxes[i].state) [chosen addObject:roots[i]];
        if (!folders.count) { stop(L(@"Choose a folder to copy."), nil); return; }
        if (!chosen.count) { stop(L(@"Choose at least one cloud."), nil); return; }
        NSString *called = [name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!known && !called.length) { stop(L(@"Type a name."), name); return; }
        for (MGBackup *b in known ? @[] : MGBackup.all) if ([b.name caseInsensitiveCompare:called] == NSOrderedSame) { stop(L(@"This name is already taken."), name); return; }
        BOOL on = lock.state, fresh = on && (!known.isEncrypted || changing);
        if (fresh && !password.stringValue.length) { stop(L(@"Enter a password."), password); return; }
        if (fresh && ![password.stringValue isEqualToString:again.stringValue]) { stop(L(@"The passwords differ."), again); return; }
        if ([MGBackupKeeper of:known].isCopying) { stop(L(@"Files are still being copied."), nil); return; }
        MGBackup *b = known ?: [MGBackup named:called sources:folders roots:chosen computer:MGBackupComputer()];
        if (known) [b take:folders roots:chosen];
        b.when = when.indexOfSelectedItem;
        b.onlyThere = can && away.state;
        if (rules) b.skipped = rules.words;
        NSString *word = fresh ? password.stringValue : nil;
        BOOL remember = keep.state, turnsOff = known.isEncrypted && !on;
        if (turnsOff && b.secrets == MGBackupSecretsCopied) b.secrets = MGBackupSecretsUnasked;   // the answer was for encrypted files
        if (turnsOff || (fresh && known.last)) b.seen = NO;                                     // another set, so the first copy is looked at again
        saving = YES;
        void (^change)(void (^)(NSError *)) = ^(void (^done)(NSError *)) { if (fresh || turnsOff || !known) [[MGBackupKeeper of:b] encryptWith:word keep:remember then:done]; else done(nil); };
        change(^(NSError *error) {
            saving = NO;
            if (error) { MGShowError(sheet, error); return; }
            [b save];
            gone = YES;
            MGEndSheet(sheet);
            [MGBackupKeeper refresh];
            if (then) then(); else if (!known || !b.seen) [MGBackupWindow open:b app:me page:MGBackupPageCopy];
        });
    };
    NSMutableArray *buttons = [NSMutableArray arrayWithObjects:[MGButton title:known ? L(@"Save") : L(@"Save and Show Preview") run:save], [MGButton title:L(@"Cancel") run:^{ gone = YES; MGEndSheet(sheet); }], nil];
    if (known) [buttons addObject:[MGButton title:L(@"Remove from List") run:^{ [me forgetBackup:known in:sheet then:^{ gone = YES; MGEndSheet(sheet); }]; }]];
    NSStackView *content = MGColumn(parts);
    content.spacing = 11;
    suit();
    sheet = MGSheet(window, @"checkmark.shield", known ? Titled(L(@"Settings of the Backup…")) : L(@"New backup to clouds"), content, NSMakeSize(Width, 300), buttons);
    [sheet makeFirstResponder:known ? nil : name];
    [chips place];
    [rules place];
    measure();
}

#pragma mark Bringing back

- (void)restoreBackup:(MGBackup *)b place:(NSUInteger)place version:(NSString *)version in:(NSWindow *)window {
    if (b.isEncrypted && !b.secret) { [self unlock:b in:window then:^(BOOL known) { if (known) [self restoreBackup:b place:place version:version in:window]; }]; return; }
    BOOL any = NO;
    for (MGBackupPlace *p in b.places) any |= p.isThere;
    if (!any) { MGAlert(window, Titled(L(@"Restore…")), L(@"The folder of this cloud is not there now.")); return; }
    NSPopUpButton *from = MGBackupPlaces(b, place), *which = [NSPopUpButton new];
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Size")] widths:@[@400, @90] checkable:YES];
    grid.numbers = [NSIndexSet indexSetWithIndex:1];
    grid.leastHeight = 210;
    NSString *panel = self.active.place.isLocalFolder && ![MGClouds.shared cloudOf:self.active.path] ? self.active.path : NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSDateFormatter *day = [NSDateFormatter new];
    day.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    day.dateFormat = @"yyyy-MM-dd HH-mm";
    NSString *folder = [NSString stringWithFormat:L(@"Restored %@"), [day stringFromDate:NSDate.date]];
    MGPathLabel *to = [MGPathLabel path:[panel stringByAppendingPathComponent:folder] prefix:@""];
    __block __weak NSWindow *sheet;
    MGButton *choose = [MGButton title:L(@"Choose…") run:^{
        NSOpenPanel *open = [NSOpenPanel openPanel];
        open.canChooseFiles = NO;
        open.canChooseDirectories = open.canCreateDirectories = YES;
        [open beginSheetModalForWindow:sheet completionHandler:^(NSModalResponse r) { if (r == NSModalResponseOK) to.path = [open.URL.path stringByAppendingPathComponent:folder]; }];
    }];
    NSTextField *note = Small(@" ");
    __block NSArray<NSString *> *keys = @[];
    __block NSArray<NSString *> *versions = @[];
    __block NSDictionary<NSString *, MGWebSide *> *files = @{};
    __block NSUInteger turn = 0;
    MGBlock said = ^{
        int64_t bytes = 0, there = 0;
        NSUInteger n = 0;
        for (NSUInteger i = 0; i < keys.count; i++) if ([grid.checked containsIndex:i]) { MGWebSide *s = files[keys[i]]; n++; bytes += s->size; if (s->link) there += s->size; }
        NSString *all = [NSString stringWithFormat:@"%@, %@", [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(n)], MGFormatBytes(bytes)];
        note.stringValue = there ? [NSString stringWithFormat:@"%@. %@", all, [NSString stringWithFormat:L(@"Up to %@ will be downloaded from the account."), MGFormatBytes(there)]] : all;
    };
    grid.checkChanged = said;
    MGBlock list = ^{
        NSUInteger mine = ++turn;
        MGBackupPlace *p = b.places[from.indexOfSelectedItem];
        NSInteger at = which.indexOfSelectedItem;
        NSString *v = at > 0 && at <= (NSInteger)versions.count ? versions[at - 1] : nil;
        keys = @[];
        grid.rows = @[];
        [grid hint:@"hourglass" text:L(@"Reading…")];
        __block NSDictionary *found;
        MGBackground(^{ found = [MGBackupRun filesOf:v in:p of:b deep:YES]; }, ^{
            if (mine != turn) return;
            files = found ?: @{};
            keys = [files.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
            NSMutableArray *rows = [NSMutableArray arrayWithCapacity:keys.count];
            for (NSString *k in keys) [rows addObject:@[k, MGFormatBytes(files[k]->size)]];
            [grid.checked removeAllIndexes];
            [grid.checked addIndexesInRange:NSMakeRange(0, keys.count)];
            [grid hint:@"clock" text:L(@"There is nothing here.")];
            grid.rows = rows;
            said();
        });
    };
    MGBlock offer = ^{
        versions = [MGBackupRun versionsIn:b.places[from.indexOfSelectedItem] of:b];
        [which removeAllItems];
        [which.menu addItemWithTitle:L(@"The latest copy") action:NULL keyEquivalent:@""];
        for (NSString *v in versions) [which.menu addItemWithTitle:MGGitWhen([MGBackupRun dateOf:v].timeIntervalSince1970) action:NULL keyEquivalent:@""];
    };
    MGFieldWatcher *cloud = [MGFieldWatcher new], *time = [MGFieldWatcher new];
    cloud.changed = ^{ offer(); list(); };
    time.changed = list;
    from.target = cloud; from.action = @selector(toggled:);
    which.target = time; which.action = @selector(toggled:);
    offer();
    NSUInteger at = version ? [versions indexOfObject:version] : NSNotFound;
    if (at != NSNotFound) [which selectItemAtIndex:at + 1];
    NSGridView *form = MGForm(@[@[MGLabel(L(@"Cloud"), theme()), from], @[MGLabel(L(@"Version"), theme()), which]]);
    [form setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationVertical];
    NSStackView *content = MGColumn(@[form, grid, note, MGNamed(L(@"Into a new folder"), MGRow(@[to, choose]))]);
    content.spacing = 10;
    __weak MGMain *me = self;
    MGBlock go = ^{
        (void)cloud; (void)time;
        NSMutableArray<NSString *> *some = [NSMutableArray array];
        for (NSUInteger i = 0; i < keys.count; i++) if ([grid.checked containsIndex:i]) [some addObject:keys[i]];
        if (!some.count) { NSBeep(); return; }
        NSInteger v = which.indexOfSelectedItem;
        NSString *old = v > 0 ? versions[v - 1] : nil, *goal = to.path;
        MGBackupPlace *p = b.places[from.indexOfSelectedItem];
        NSDictionary *all = files;
        MGEndSheet(sheet);
        MGJob *job = [MGJob new];
        job.area = @"cloud";
        job.title = [NSString stringWithFormat:L(@"Restore from “%@”"), p.title];
        job.symbol = @"arrow.uturn.backward";
        [me.queue add:job];
        MGBackground(^{
            NSUInteger n = [MGBackupRun restore:some from:all version:old in:p of:b secret:b.secret to:goal job:job];
            [job endWithDetail:[NSString stringWithFormat:L(@"Done (%@)"), [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(n)]]];
        }, ^{
            [me reloadBoth];
            if (job.state == MGJobDone) [me toast:[NSString stringWithFormat:@"%@: %@", L(@"Done"), goal.lastPathComponent]];
        });
    };
    sheet = MGSheet(window, @"arrow.uturn.backward", [NSString stringWithFormat:L(@"Restore from “%@”"), b.name], content, NSMakeSize(580, 440), @[[MGButton title:L(@"Restore") run:go], [MGButton title:L(@"Cancel") run:^{ turn++; MGEndSheet(sheet); }]]);
    list();
}


- (void)clearVersionsOf:(MGBackup *)b place:(NSUInteger)place in:(NSWindow *)window then:(MGBlock)then {
    if (place >= b.places.count) return;
    MGBackupPlace *p = b.places[place];
    __block NSMutableArray<NSString *> *old = [NSMutableArray array];
    __block NSUInteger files = 0;
    __block int64_t bytes = 0;
    MGBackground(^{
        for (NSString *v in [MGBackupRun versionsIn:p of:b]) @autoreleasepool {
            if (-[MGBackupRun dateOf:v].timeIntervalSinceNow <= 30 * 86400) continue;
            [old addObject:v];
            NSDictionary<NSString *, MGWebSide *> *all = [MGBackupRun filesOf:v in:p of:b deep:YES];
            files += all.count;
            for (MGWebSide *s in all.allValues) bytes += s->size;
        }
    }, ^{
        if (!old.count) return;
        NSMutableArray *dates = [NSMutableArray array];
        for (NSString *v in old) { if (dates.count == 8) { [dates addObject:@"…"]; break; } [dates addObject:MGGitWhen([MGBackupRun dateOf:v].timeIntervalSince1970)]; }
        NSString *text = [NSString stringWithFormat:@"%@\n%@\n\n%@", p.title, [dates componentsJoinedByString:@"\n"], L(@"These earlier versions cannot be brought back any more. The current copies stay.")];
        MGAsk(window, [NSString stringWithFormat:L(@"Delete earlier versions (files: %@, %@)?"), MGFormatCount(files), MGFormatBytes(bytes)], text, @[L(@"Delete"), L(@"Cancel")], YES, ^(NSInteger i) {
            if (i) return;
            MGJob *job = [MGJob new];
            job.area = @"cloud";
            job.title = [NSString stringWithFormat:L(@"Free up %@: older than 30 days…"), MGFormatBytes(bytes)];
            job.symbol = @"trash";
            [self.queue add:job];
            MGBackground(^{ [MGBackupRun clear:old in:p of:b job:job]; [job endWithDetail:L(@"The earlier versions were cleared.")]; }, ^{ if (then) then(); });
        });
    });
}
@end
