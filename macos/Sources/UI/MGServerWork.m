#import "MGGitSpace.h"
#import "MGWebWindow.h"
#import "MGServerWork.h"
#import "MGArchiveWork.h"
#import "MGCarry.h"
#import "MGEditor.h"
#import "MGFetched.h"
#import "MGLocalization.h"
#import <signal.h>
#import <sys/stat.h>

@interface MGAway ()
+ (instancetype)of:(MGItem *)item;
+ (instancetype)at:(NSString *)path;
@property (readonly) NSString *root;
- (void)arrived:(MGMain *)app;
- (void)check;
- (void)forget;
@end

#pragma mark - Servers

@implementation MGMain (Servers)

- (void)siteManager:(id)sender { [self sites:nil goal:nil in:self.active]; }

- (void)sites:(MGSite *)chosen goal:(NSString *)goal in:(MGPanel *)panel {
    NSMutableArray<MGSite *> *sites = [MGSite.saved mutableCopy];
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name")] widths:@[@190] checkable:NO];
    grid.twoLines = YES;
    [grid hint:@"network" text:L(@"No saved sites yet")];
    MGBlock show = ^{
        [sites sortUsingComparator:^(MGSite *a, MGSite *b) { return [a.name ?: @"" localizedStandardCompare:b.name ?: @""]; }];
        NSMutableArray *rows = [NSMutableArray array];
        for (MGSite *s in sites) [rows addObject:@[s.name ?: @"", [NSString stringWithFormat:@"%@  %@", s.protocol ?: @"", s.host ?: @""]]];
        grid.rows = rows;
    };
    show();
    NSTextField *name = MGField(@"", L(@"any name"), 220), *host = MGField(@"", @"example.com", 220), *port = MGField(@"22", nil, 60),
                *user = MGField(@"", nil, 220), *path = MGField(@"/", nil, 220);
    NSTextField *password = MGSecretField();
    NSButton *remember = MGCheckbox(L(@"Remember in the Keychain"), NO);
    remember.toolTip = L(@"macOS keeps the password encrypted. After an update of MarGib Files it may ask for permission.");
    NSPopUpButton *protocol = [NSPopUpButton new];
    [protocol addItemsWithTitles:@[@"SFTP", @"FTPS", @"FTP"]];   // the safest first
    NSTextField *hint = MGNote(@" "), *status = MGNote(@" ");
    status.accessibilityLabel = L(@"Connection");
    BOOL (^secure)(void) = ^BOOL { return [protocol.titleOfSelectedItem isEqualToString:@"SFTP"]; };
    MGBlock suit = ^{
        hint.stringValue = secure() ? L(@"Leave it empty when you sign in with a key.") : [protocol.titleOfSelectedItem isEqualToString:@"FTP"] ? L(@"Plain FTP sends passwords unencrypted.") : @" ";
        user.placeholderString = secure() ? NSUserName() : @"anonymous";
    };
    suit();
    void (^say)(NSString *, BOOL) = ^(NSString *text, BOOL bad) {
        status.stringValue = text.length ? text : @" ";
        status.textColor = bad ? [MGTheme.current ink:MGTheme.current.bad] : MGTheme.quiet;
        if (bad) NSAccessibilityPostNotificationWithUserInfo(status.window ?: self.window, NSAccessibilityAnnouncementRequestedNotification, @{ NSAccessibilityAnnouncementKey: text });
    };
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    watcher.changed = ^{ port.stringValue = secure() ? @"22" : @"21"; suit(); };
    protocol.target = watcher;
    protocol.action = @selector(toggled:);
    MGSite *(^entered)(void) = ^MGSite * {
        NSString *h = [host.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!h.length) { NSBeep(); [host.window makeFirstResponder:host]; return nil; }
        MGSite *s = [MGSite new];
        s.name = name.stringValue.length ? name.stringValue : h;
        s.protocol = protocol.titleOfSelectedItem;
        s.host = h;
        s.port = port.integerValue ?: (s.isSFTP ? 22 : 21);
        s.user = [user.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        s.path = path.stringValue.length ? path.stringValue : @"/";
        s.password = password.stringValue;
        s.remembers = remember.state;
        return s;
    };
    /// Replaces the site of the same name; the password goes into the Keychain or out of it.
    void (^save)(MGSite *) = ^(MGSite *s) {
        for (MGSite *old in [sites copy]) if ([old.name isEqualToString:s.name]) {
            if (old.remembers) [old forgetPassword];
            [sites removeObject:old];
        }
        NSError *error;
        if (s.remembers && s.password.length && ![s keepPassword:&error]) { s.remembers = NO; MGShowError(self.window, error); }
        [sites addObject:s];
        MGSite.saved = sites;
        show();
    };
    __block NSUInteger asked = 0;
    void (^fill)(MGSite *) = ^(MGSite *s) {
        NSUInteger mine = ++asked;
        password.stringValue = @"";
        remember.state = s.remembers;
        __block NSString *kept;
        if (s.remembers) MGBackground(^{ kept = s.keptPassword; }, ^{ if (mine == asked && !password.stringValue.length) password.stringValue = kept ?: @""; });
        name.stringValue = s.name ?: @"";
        [protocol selectItemWithTitle:s.protocol];
        host.stringValue = s.host ?: @"";
        port.integerValue = s.port;
        user.stringValue = s.user ?: @"";
        path.stringValue = s.path ?: @"/";
        suit();
        say(nil, NO);
    };
    grid.selected = ^(NSInteger row) { if (row >= 0 && row < (NSInteger)sites.count) fill(sites[row]); };
    NSStackView *address = MGRow(@[MGNamed(L(@"Protocol:"), protocol), MGNamed(L(@"Server:"), host), MGNamed(L(@"Port:"), port)]);
    [port.widthAnchor constraintEqualToConstant:70].active = YES;
    NSStackView *entry = MGColumn(@[MGNamed(L(@"Name:"), name), address, MGNamed(L(@"User:"), user), MGNamed(L(@"Password:"), password), hint, remember, MGNamed(L(@"Folder:"), path), status, MGSpacer()]), *sides = MGRow(@[grid, entry]);
    sides.alignment = NSLayoutAttributeTop;
    sides.spacing = 18;
    [grid.widthAnchor constraintEqualToConstant:220].active = YES;
    [entry.trailingAnchor constraintEqualToAnchor:sides.trailingAnchor].active = YES;
    [grid.heightAnchor constraintEqualToAnchor:sides.heightAnchor].active = YES;
    [grid.heightAnchor constraintGreaterThanOrEqualToAnchor:entry.heightAnchor].active = YES;
    __block __weak NSWindow *sheet;
    __block NSUInteger turn = 0;
    MGButton *go = [MGButton title:L(@"Connect") run:nil];
    // The window stays with everything that was typed until the server has let the user in.
    void (^connect)(MGSite *) = ^(MGSite *s) {
        NSUInteger mine = ++turn;
        go.enabled = NO;
        say(L(@"Connecting…"), NO);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ if (turn == mine && !go.enabled) say(L(@"Waiting for the server…"), NO); });
        MGServer *server = [MGServer of:s];
        server.site = s;
        __block NSString *start;
        __block NSError *error;
        MGBackground(^{ NSError *e; start = [server enter:^BOOL { return turn != mine; } error:&e]; error = e; }, ^{
            if (turn != mine) return;
            go.enabled = YES;
            if (!start) { say(MGIsCancelled(error) ? nil : error.localizedDescription ?: L(@"The server does not answer."), YES); return; }
            if (s.remembers) save(s);
            MGEndSheet(sheet);
            [self serversChanged];
            [panel goTo:[MGPlace path:chosen && server == [MGServer of:chosen] && goal ? goal : [[MGServerSpace of:server] outside:start]] select:nil];
            if (!panel.folded) [panel focusList];
        });
    };
    void (^open)(MGSite *) = ^(MGSite *s) {
        // Without its password there is nothing to connect with, unless the user has just typed it. ssh has its keys and asks by itself.
        if (!s.isSFTP && s.user.length && !s.remembers && !password.stringValue.length) { [sheet makeFirstResponder:password]; return; }
        if (!s.remembers) { s.password = password.stringValue; connect(s); return; }
        __block NSString *kept;
        MGBackground(^{ kept = s.keptPassword; }, ^{ s.password = kept ?: @""; if (sheet) connect(s); });
    };
    grid.opened = ^(NSInteger row) { open(sites[row]); };
    go.block = ^{
        (void)watcher;
        MGSite *s = entered();
        if (s) connect(s);
    };
    sheet = MGSheet(self.window, @"network", L(@"FTP, FTPS and SFTP sites"), sides, NSMakeSize(740, 0), @[
        go,
        [MGButton title:L(@"Cancel") run:^{ turn++; MGEndSheet(sheet); }],
        [MGButton title:L(@"Save") run:^{ MGSite *s = entered(); if (s) save(s); }],
        [MGButton title:L(@"Remove") run:^{
            NSInteger row = grid.table.selectedRow;
            if (row < 0) { NSBeep(); return; }
            if (sites[row].remembers) [sites[row] forgetPassword];
            [sites removeObjectAtIndex:row];
            MGSite.saved = sites;
            show();
        }]]);
    if (!chosen) return;
    NSString *key = [MGServer keyOf:chosen];
    NSUInteger row = [sites indexOfObjectPassingTest:^BOOL(MGSite *s, NSUInteger i, BOOL *stop) { return [[MGServer keyOf:s] isEqualToString:key]; }];
    if (row == NSNotFound) fill(chosen); else { grid.table.allowsEmptySelection = YES; [grid.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO]; }
    open(row == NSNotFound ? chosen : sites[row]);
}

- (void)server:(MGServer *)server asks:(MGQuestion *)q {
    NSWindow *open, *window = [MGWebWindow windowOf:server] ?: self.window;
    if (q.kind == MGAsksHostKey) {
        NSString *text = [NSString stringWithFormat:L(@"Fingerprint of the key: %@\n\nCompare it with the one that the hosting company tells you."), q.fingerprint ?: q.text];
        open = MGAsk(window, [NSString stringWithFormat:L(@"First connection to %@."), q.host ?: server.site.host], text, @[L(@"Connect"), L(@"Cancel")], YES, ^(NSInteger i) { [q answer:i ? nil : @"yes"]; });
    } else if (q.kind == MGAsksCertificate) {
        NSString *title = [NSString stringWithFormat:q.changed ? L(@"The certificate of %@ is not the one you accepted before.") : L(@"macOS cannot verify the certificate of %@."), q.host];
        NSString *text = [NSString stringWithFormat:@"%@\n\n%@\nSHA-256: %@", L(@"Another computer could be pretending to be this server. Continue only when the fingerprint is the same as the one from the owner of the server."), q.text, q.fingerprint];
        open = MGAsk(window, title, text, @[L(@"Trust this certificate"), L(@"Cancel")], YES, ^(NSInteger i) { [q answer:i ? nil : @"yes"]; });
    } else {
        NSString *title = q.kind == MGAsksPassphrase ? [NSString stringWithFormat:L(@"Passphrase of the key %@"), q.key.lastPathComponent ?: @""]
            : q.kind == MGAsksPassword ? [NSString stringWithFormat:L(@"Password for %@"), server.title] : [NSString stringWithFormat:L(@"%@ asks:"), server.title];
        BOOL secret = q.kind != MGAsksOther || [q.text rangeOfString:@"pass" options:NSCaseInsensitiveSearch].length;
        open = MGAskText(window, title, q.kind == MGAsksOther ? q.text : q.kind == MGAsksPassword ? [server addressOf:@""] : nil, L(@"Continue"), secret, ^(NSString *answer) { [q answer:answer]; });
    }
    __weak NSWindow *asking = open;
    q.over = ^{ dispatch_async(dispatch_get_main_queue(), ^{ NSWindow *w = asking; [w.sheetParent endSheet:w returnCode:NSModalResponseCancel]; }); };
}

- (void)leaveServer:(NSString *)key {
    MGServer *server = [MGServer withKey:key];
    if (!server) return;
    for (MGPanel *p in @[self.left, self.right]) [p leave:key];   // first, so that none of them connects again
    MGBackground(^{ [server disconnect]; }, ^{
        [self serversChanged];
        [self toast:[NSString stringWithFormat:L(@"Disconnected: %@"), server.title]];
    });
}

#pragma mark Copies for tools

- (void)roomFor:(int64_t)size then:(MGBlock)then {
    __block int64_t room = 0;
    MGBackground(^{ [MGDirectory spaceAt:NSTemporaryDirectory() free:&room]; }, ^{
        if (room && size + (100 << 20) > room) MGAlert(self.window, [NSString stringWithFormat:L(@"Not enough space: %@ needed, %@ free."), MGFormatBytes(size), MGFormatBytes(room)], nil);
        else then();
    });
}

/// Copies files of a server into folders of this Mac: [paths, folder]. `then` hears whether all of it is there.
- (void)fetch:(NSArray<NSArray *> *)parts title:(NSString *)title then:(void (^)(BOOL whole))then {
    __block NSUInteger open = parts.count;
    __block BOOL whole = YES;
    for (NSArray *part in parts) {
        MGJob *job = [MGTransfer transfer:part[0] to:part[1] move:NO conflict:MGConflictKeepBoth completion:^(MGJob *j) {
            whole &= j.state == MGJobDone && !j.errorCount;
            if (!--open) then(whole);
        }];
        job.title = title;
        [self.queue add:job];
    }
}

static NSString *Called(NSArray<MGItem *> *items) { return items.count == 1 ? items[0]->name : [NSString stringWithFormat:L(@"%lu items"), items.count]; }

- (void)borrow:(NSArray<MGItem *> *)items then:(void (^)(NSArray<MGItem *> *, MGBlock))then {
    NSMutableArray<MGItem *> *far = [NSMutableArray array];
    for (MGItem *it in items) if ([MGSpaces canCopy:it.path]) [far addObject:it];
    if (!far.count) { then(items, ^{}); return; }
    __block int64_t size = 0;
    MGBackground(^{
        for (MGItem *it in far) size += it->isFolder ? MAX(0, [[MGSpaces of:it.path] measure:it.path cancelled:nil]) : it->size;
    }, ^{
        BOOL server = NO;   // a version of a repository is on this Mac already
        for (MGItem *it in far) server |= [MGServerSpace at:it.path] != nil;
        MGBlock start = ^{
            // Two files of one name need two folders.
            NSString *top = MGFetched.shared.newFolder;
            NSMutableArray<NSMutableSet<NSString *> *> *names = [NSMutableArray array];
            NSMutableArray<NSArray *> *parts = [NSMutableArray array];
            NSMutableDictionary<NSNumber *, NSString *> *places = [NSMutableDictionary dictionary];
            for (NSUInteger i = 0; i < items.count; i++) {
                if (![far containsObject:items[i]]) continue;
                NSString *name = items[i]->name.precomposedStringWithCanonicalMapping.lowercaseString;
                NSUInteger n = 0;
                while (n < names.count && [names[n] containsObject:name]) n++;
                if (n == names.count) {
                    NSString *folder = [top stringByAppendingPathComponent:@(n).stringValue];
                    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
                    [names addObject:[NSMutableSet set]];
                    [parts addObject:@[[NSMutableArray array], folder]];
                }
                [names[n] addObject:name];
                [parts[n][0] addObject:items[i].path];
                places[@(i)] = [parts[n][1] stringByAppendingPathComponent:items[i]->name];
            }
            MGBlock done = ^{ [NSFileManager.defaultManager removeItemAtPath:top error:nil]; };
            [self fetch:parts title:server ? [NSString stringWithFormat:L(@"From the server: %@"), Called(far)] : [NSString stringWithFormat:@"%@ %@", L(@"Copy:"), Called(far)] then:^(BOOL whole) {
                NSMutableArray<MGItem *> *here = [items mutableCopy];
                for (NSNumber *i in places) {
                    MGItem *it = whole ? [MGItem itemAtPath:places[i]] : nil;
                    if (!it) { MGBackground(done, nil); return; }   // the queue says what went wrong
                    here[i.unsignedIntegerValue] = it;
                }
                then(here, done);
            }];
        };
        enum { Much = 200 << 20 };
        [self roomFor:size then:^{
            if (size <= Much || !server) { start(); return; }
            MGAsk(self.window, [NSString stringWithFormat:L(@"Fetch %@ from the server?"), MGFormatBytes(size)], L(@"This needs copies of the files on this Mac. They are deleted when it is done."), @[L(@"Fetch"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) start(); });
        }];
    });
}

- (void)borrowFolder:(MGPanel *)panel then:(void (^)(NSString *, MGBlock))then {
    id<MGSpace> server = [MGSpaces canCopy:panel.path] ? panel.place.space : nil;
    if (!server) { then(panel.path, ^{}); return; }
    __block NSMutableArray<MGItem *> *items;
    __block NSError *error;
    NSString *path = panel.path;
    MGBackground(^{ NSError *e; items = [server list:path flat:NO cancelled:nil error:&e]; error = e; }, ^{
        if (!items) { MGShowError(self.window, error); return; }
        [items filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGItem *it, NSDictionary *b) { return !it->isParent; }]];
        if (!items.count) { [self toast:L(@"This folder is empty")]; return; }
        [self borrow:items then:^(NSArray<MGItem *> *here, MGBlock done) { then(here[0]->directory, done); }];
    });
}

static NSMutableDictionary<NSString *, NSString *> *desks;   // folder here → folder on a server

- (NSString *)deskFor:(NSString *)folder {
    if ([MGArchiveSpace at:folder]) folder = [self writableFor:folder];
    if (![MGServerSpace at:folder]) return folder;
    NSString *desk = MGFetched.shared.newFolder;
    if (!desks) desks = [NSMutableDictionary dictionary];
    @synchronized (desks) { desks[desk] = folder; }
    return desk;
}

- (BOOL)deliver:(NSString *)path {
    if (!desks) return NO;
    __block NSString *desk, *folder;
    @synchronized (desks) {
        desk = desks[path] ? path : path.stringByDeletingLastPathComponent;
        folder = desks[desk];
        [desks removeObjectForKey:desk];
    }
    if (!folder) return NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:desk error:nil]) [paths addObject:[desk stringByAppendingPathComponent:name]];
        MGBlock clear = ^{ [NSFileManager.defaultManager removeItemAtPath:desk error:nil]; };
        if (!paths.count) { clear(); return; }
        [self.queue add:[MGTransfer transfer:paths to:folder move:NO conflict:MGConflictKeepBoth completion:^(MGJob *job) {
            if (job.state == MGJobDone) MGBackground(clear, nil);   // otherwise it stays until the program ends, for another try
            [self reloadBoth];
        }]];
    });
    return YES;
}

/// Another program was given files of a server.
- (void)hand:(NSString *)path to:(NSString *)target done:(void (^)(NSError *))done {
    NSString *desk = MGFetched.shared.newFolder;
    [self fetch:@[@[@[path], desk]] title:[MGServerSpace at:path] ? [NSString stringWithFormat:L(@"From the server: %@"), path.lastPathComponent] : [NSString stringWithFormat:@"%@ %@", L(@"Copy:"), path.lastPathComponent] then:^(BOOL whole) {
        NSString *name = whole ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:desk error:nil].firstObject : nil;
        __block NSError *error;
        MGBackground(^{
            NSError *e;
            if (!name) e = [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil];
            else [NSFileManager.defaultManager moveItemAtPath:[desk stringByAppendingPathComponent:name] toPath:target error:&e];
            [NSFileManager.defaultManager removeItemAtPath:desk error:nil];
            error = e;
        }, ^{ done(error); });
    }];
}

#pragma mark Files that are open

- (void)openAway:(MGItem *)item editing:(BOOL)editing {
    MGArchiveSpace *archive = [MGArchiveSpace at:item.path];
    if (archive.closed || (archive && item->kind == MGKindLink)) { [self toast:archive.closed ?: L(@"This works only with files on a disk. Copy them first (F5).")]; return; }
    void (^show)(MGAway *) = ^(MGAway *away) {
        if (editing) {
            [MGEditor closeReading:[MGFetched.shared known:item]];
            [MGEditor open:away.here editing:YES failed:^(NSError *error) { MGShowError(self.window, error); }];
            return;
        }
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:away.here] configuration:[NSWorkspaceOpenConfiguration configuration] completionHandler:^(NSRunningApplication *app, NSError *error) {
            if (error) dispatch_async(dispatch_get_main_queue(), ^{ MGShowError(self.window, error); });
        }];
    };
    MGAway *old = [MGAway at:item.path];
    if (old) { show(old); return; }   // it is open, and what was changed there is not to be lost
    MGBlock start = ^{
        MGAway *away = [MGAway of:item];
        [self fetch:@[@[@[item.path], away.here.stringByDeletingLastPathComponent]] title:[MGServerSpace at:item.path] ? [NSString stringWithFormat:L(@"From the server: %@"), item->name] : [NSString stringWithFormat:@"%@ %@", L(@"Copy:"), item->name] then:^(BOOL whole) {
            if (!whole || ![MGFileOps exists:away.here]) { [away forget]; return; }
            [away arrived:self];
            show(away);
        }];
    };
    if ([[MGSpaces of:item.path] isQuick:item]) { start(); return; }
    [self roomFor:item->size then:^{
        if ([MGArchiveSpace at:item.path]) { start(); return; }
        MGAsk(self.window, item->name, [NSString stringWithFormat:L(@"This file has %@ and has to be fetched from the server first."), item.sizeText], @[L(@"Fetch"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) start(); });
    }];
}
@end

#pragma mark - A file that is open

@implementation MGAway {
    __weak MGMain *_app;
    int64_t _size;           // what the server had when it was fetched or sent
    time_t _modified;
    mode_t _mode;            // of a file in an archive
    struct stat _sent, _seen;   // what is on the server, and what was looked at last
    BOOL _open, _sending, _again;
}

static NSMutableArray<MGAway *> *all;
static NSString *home;
static FSEventStreamRef stream;

+ (NSArray<MGAway *> *)all { return all.copy ?: @[]; }
+ (void)setFolder:(NSString *)folder { if (stream) { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); stream = NULL; } home = [folder copy]; }
+ (NSString *)folder {
    return home ?: [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"MarGib Files"] stringByAppendingPathComponent:@"Server"];
}

static void Changed(ConstFSEventStreamRef s, void *info, size_t count, void *paths, const FSEventStreamEventFlags *flags, const FSEventStreamEventId *ids) {
    // Programs write in several steps. Half a second of quiet means that it is done.
    for (MGAway *a in all) if (a->_open) {
        [NSObject cancelPreviousPerformRequestsWithTarget:a selector:@selector(check) object:nil];
        [a performSelector:@selector(check) withObject:nil afterDelay:0.5 inModes:@[NSRunLoopCommonModes]];
    }
}

+ (instancetype)at:(NSString *)path { for (MGAway *a in all) if (a->_open && [a.path isEqualToString:path]) return a; return nil; }

- (instancetype)initWithRoot:(NSString *)root path:(NSString *)path {
    if (!(self = [super init])) return nil;
    _root = root;
    _path = path;
    _here = [[root stringByAppendingPathComponent:@"file"] stringByAppendingPathComponent:path.lastPathComponent];
    if (!all) all = [NSMutableArray array];
    [all addObject:self];
    return self;
}

+ (instancetype)of:(MGItem *)item {
    MGAway *a = [[self alloc] initWithRoot:[self.folder stringByAppendingPathComponent:NSUUID.UUID.UUIDString] path:item.path];
    a->_size = item->size;
    a->_modified = item->modified;
    a->_mode = item->mode & 0777;
    [NSFileManager.defaultManager createDirectoryAtPath:a->_here.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    chmod(self.folder.fileSystemRepresentation, 0700);
    return a;
}

- (NSString *)original { return [_root stringByAppendingPathComponent:@"original"]; }

static BOOL Same(struct stat a, struct stat b) { return a.st_size == b.st_size && a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec; }

/// Files of the program itself are written and read here, one after the other. The window never waits for a busy disk.
+ (dispatch_queue_t)disk {
    static dispatch_queue_t disk;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ disk = dispatch_queue_create("away", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INITIATED, 0)); });
    return disk;
}

/// What the server has, for the comparison with what will be there, and for a start after a crash.
- (void)note:(struct stat)st {
    _sent = _seen = st;
    NSString *here = _here, *original = self.original, *note = [_root stringByAppendingPathComponent:@"about.plist"];
    NSDictionary *about = @{ @"path": _path, @"size": @(_size), @"modified": @(_modified), @"mode": @(_mode), @"sentSize": @(st.st_size), @"sentTime": @(st.st_mtimespec.tv_sec), @"sentNano": @(st.st_mtimespec.tv_nsec), @"pid": @(getpid()) };
    dispatch_async(MGAway.disk, ^{
        [NSFileManager.defaultManager removeItemAtPath:original error:nil];
        [NSFileManager.defaultManager copyItemAtPath:here toPath:original error:nil];   // costs no space: APFS shares it
        struct stat copied;   // saved once more meanwhile: that is a change, and nothing to compare with
        if (!stat(original.fileSystemRepresentation, &copied) && !Same(copied, st)) unlink(original.fileSystemRepresentation);
        [about writeToFile:note atomically:YES];
    });
}

- (void)arrived:(MGMain *)app {
    _app = app;
    chmod(_here.fileSystemRepresentation, 0600);   // also what nobody may write there can be tried here
    struct stat st;
    if (lstat(_here.fileSystemRepresentation, &st)) return;
    [self note:st];
    [self follow];
}

- (void)follow {
    _open = YES;
    if (stream) return;
    FSEventStreamContext context = {0};
    stream = FSEventStreamCreate(NULL, Changed, &context, (__bridge CFArrayRef)@[MGAway.folder], kFSEventStreamEventIdSinceNow, 0.1, kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer);
    FSEventStreamSetDispatchQueue(stream, dispatch_get_main_queue());
    FSEventStreamStart(stream);
}

- (BOOL)changed { struct stat st; return !stat(_here.fileSystemRepresentation, &st) && !Same(st, _sent); }

- (void)check {
    struct stat st;
    if (stat(_here.fileSystemRepresentation, &st) || Same(st, _seen)) return;   // gone for a moment while a program exchanges it
    if (_sending) { _again = YES; return; }
    _seen = st;
    if (Same(st, _sent)) return;
    NSString *here = _here, *original = self.original;
    dispatch_async(MGAway.disk, ^{
        if ([NSFileManager.defaultManager contentsEqualAtPath:here andPath:original]) return;   // only touched
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!self->_open) return;
            if (self->_sending) { self->_again = YES; self->_seen = (struct stat){0}; } else [self send:NO];
        });
    });
}

- (NSWindow *)window { return [MGEditor windowOf:_here] ?: _app.window; }
- (MGArchiveSpace *)archive { return [MGArchiveSpace at:_path]; }
- (NSString *)unsaved { return self.archive ? L(@"Not saved in the archive") : L(@"Not saved on the server"); }
- (NSString *)name { return _path.lastPathComponent; }

- (void)failed:(NSString *)why {
    _sending = NO;
    [MGEditor tell:self.unsaved bad:YES about:_here];
    MGAlert(self.window, [NSString stringWithFormat:self.archive ? L(@"%@ was not saved in the archive.") : L(@"%@ was not saved on the server."), self.name], [NSString stringWithFormat:@"%@\n\n%@", why, L(@"Your version is safe on this Mac. Save it again to try once more; otherwise the program offers it at the next start.")]);
    [self goOn];
}
- (void)goOn { _sending = NO; if (_again) { _again = NO; [self check]; } }

/// The file goes back, unless the server has another one by now than the one it was made from.
- (void)send:(BOOL)anyway {
    _sending = YES;
    struct stat st;
    if (stat(_here.fileSystemRepresentation, &st)) { [self goOn]; return; }
    MGServerSpace *space = [MGServerSpace at:_path];
    MGArchiveSpace *archive = self.archive;
    __block NSError *error;
    __block BOOL other = NO;
    MGBackground(^{
        if (anyway) return;
        NSError *e;
        MGItem *now = archive ? [archive now:self->_path error:&e] : [space now:self->_path error:&e];
        error = e;
        if (!now) return;
        other = now->size != self->_size || now->modified != self->_modified;
        enum { Compared = 5 << 20 };
        if (other || archive || space.server.exactDates || now->size > Compared || !now->size) return;
        // FTP tells only minutes, so the content has to decide.
        NSData *there = [space.server start:[space inside:self->_path] length:now->size error:nil], *ours = [NSData dataWithContentsOfFile:self.original];
        other = there && ours && ![there isEqualToData:ours];
    }, ^{
        if (error) { [self failed:error.localizedDescription]; return; }
        if (!other) { [self upload:self->_here as:self->_path stat:st]; return; }
        [MGEditor tell:self.unsaved bad:YES about:self->_here];
        MGAsk(self.window, archive ? L(@"This file in the archive was changed in the meantime.") : L(@"Somebody has changed this file on the server."), [NSString stringWithFormat:L(@"%@ is not the same any more as when you opened it. Overwriting it would lose those changes."), self.name],
              @[L(@"Overwrite"), L(@"Save As…"), L(@"Cancel")], YES, ^(NSInteger i) {
            if (i == 0) [self send:YES]; else if (i == 1) [self saveAs]; else [self goOn];
        });
    });
}

- (void)saveAs {
    NSWindow *window = self.window;
    NSString *free = [MGFileOps freePathFor:_path like:_here taken:^BOOL(NSString *p) { return [p isEqualToString:self->_path]; }].lastPathComponent;
    MGAskValue(window, L(@"Save As"), self.archive ? [MGArchiveSpace plain:_path.stringByDeletingLastPathComponent] : L(@"In the same folder on the server"), free, L(@"Save"), ^(NSString *name) {
        NSError *error = name ? [MGFileOps validateName:name] : nil;
        if (error) MGShowError(window, error);
        struct stat st;
        if (!name || error || stat(self->_here.fileSystemRepresentation, &st)) { [self goOn]; return; }
        NSString *copy = [MGFetched.shared.newFolder stringByAppendingPathComponent:name];
        [NSFileManager.defaultManager copyItemAtPath:self->_here toPath:copy error:nil];
        [self upload:copy as:[self->_path.stringByDeletingLastPathComponent stringByAppendingPathComponent:name] stat:st];
    });
}

- (void)upload:(NSString *)file as:(NSString *)path stat:(struct stat)st {
    BOOL own = [path isEqualToString:_path];
    MGMain *app = _app;
    if (self.archive) chmod(file.fileSystemRepresentation, _mode ?: 0644);   // it gets the rights that it had there
    [app.queue add:[MGTransfer transfer:@[file] to:path.stringByDeletingLastPathComponent move:NO conflict:own ? MGConflictReplace : MGConflictSkip completion:^(MGJob *j) {
        if (j.state != MGJobDone || j.errorCount) {
            if ([j.detail containsString:[MGServer unsafe:path.lastPathComponent]]) [self offerOverwrite:st]; else [self failed:j.detail ?: @""];
            return;
        }
        if ([MGArchiveSpace at:path]) [app.history record:j.action];
        [self landed:path stat:st];
    }]];
}

- (void)landed:(NSString *)path stat:(struct stat)st {
    MGServerSpace *space = [MGServerSpace at:path];
    MGArchiveSpace *archive = [MGArchiveSpace at:path];
    __block MGItem *now;
    MGBackground(^{ now = archive ? [archive now:path error:nil] : [space now:path error:nil]; }, ^{
        self->_path = path;
        if (now) { self->_size = now->size; self->_modified = now->modified; }
        [self note:st];
        NSString *text = [NSString stringWithFormat:archive ? L(@"Saved in the archive: %@") : L(@"Saved on the server: %@"), self.name];
        if ([MGEditor windowOf:self->_here]) [MGEditor tell:text bad:NO about:self->_here];
        else [self->_app toast:text];
        for (MGPanel *p in self->_app ? @[self->_app.left, self->_app.right] : @[]) if ([p.path isEqualToString:path.stringByDeletingLastPathComponent]) [p reload];
        [self goOn];
    });
}

/// Without a safe way to exchange the file the old version is brought here first.
- (void)offerOverwrite:(struct stat)st {
    MGAsk(self.window, L(@"The server does not let this file be replaced safely. Write straight into it?"), L(@"If the connection breaks meanwhile, the file on the server is damaged. The version from before is saved on this Mac first."),
          @[L(@"Write"), L(@"Cancel")], YES, ^(NSInteger i) {
        if (i) { [self failed:[MGServer unsafe:self.name]]; return; }
        MGServerSpace *space = [MGServerSpace at:self->_path];
        NSString *old = [MGFileOps freePathFor:[[MGAway.folder.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"Old Versions"] stringByAppendingPathComponent:self.name]];
        __block NSError *error;
        __block BOOL good = NO;
        MGBackground(^{
            NSError *e;
            MGItem *now = [space now:self->_path error:&e];
            if (now && [space fetch:now to:old cancelled:nil error:&e]) {
                MGLoad *l = [MGLoad new];
                l->here = self->_here;
                l->there = [space inside:self->_path];
                l->size = st.st_size;
                l->replaces = YES;
                good = [space.server overwrite:l error:&e];
            }
            error = e;
        }, ^{
            if (!good) { [self failed:error.localizedDescription ?: @""]; return; }
            [self landed:self->_path stat:st];
            MGAlert(self.window, [NSString stringWithFormat:L(@"Saved on the server: %@"), self.name], [NSString stringWithFormat:L(@"The version from before is here:\n%@"), old]);
        });
    });
}

- (void)forget {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    _open = NO;
    [all removeObject:self];
    NSString *root = _root;
    dispatch_async(MGAway.disk, ^{ [NSFileManager.defaultManager removeItemAtPath:root error:nil]; });
}

+ (void)finish { for (MGAway *a in self.all) if (!a->_open || !a.changed) [a forget]; dispatch_sync(self.disk, ^{}); }

/// Asks about one file after the other: each of them can be sent, kept for later or given up.
+ (void)offer:(NSArray<NSString *> *)left on:(MGMain *)app {
    if (!left.count) return;
    NSString *root = left[0];
    NSArray<NSString *> *others = [left subarrayWithRange:NSMakeRange(1, left.count - 1)];
    NSDictionary *about = [NSDictionary dictionaryWithContentsOfFile:[root stringByAppendingPathComponent:@"about.plist"]];
    NSString *path = about[@"path"], *name = path.lastPathComponent;
    MGServerSpace *space = [MGServerSpace at:path];
    MGArchiveSpace *archive = [MGArchiveSpace at:path];
    NSString *text = archive ? [NSString stringWithFormat:L(@"“%@” was changed, and the changes have not reached the archive %@."), name, archive.path.lastPathComponent]
        : [NSString stringWithFormat:L(@"“%@” was changed on this Mac, and the changes have not reached the server %@."), name, space.server.title ?: [path componentsSeparatedByString:@"/"].firstObject];
    MGAsk(app.window, archive ? L(@"Not saved in the archive") : L(@"Not saved on the server"), text, @[archive ? L(@"Save") : L(@"Send"), L(@"Show File"), L(@"Discard Changes…"), L(@"Later")], NO, ^(NSInteger i) {
        if (i == 2) {
            NSString *lost = [NSString stringWithFormat:archive ? L(@"Your changes to “%@” will be deleted from this Mac. The file in the archive stays as it is.") : L(@"Your changes to “%@” will be deleted from this Mac. The file on the server stays as it is."), name];
            MGAsk(app.window, L(@"Discard Changes?"), [NSString stringWithFormat:@"%@\n%@", lost, L(@"This cannot be undone.")], @[L(@"Discard Changes"), L(@"Cancel")], YES, ^(NSInteger sure) {
                if (!sure) [NSFileManager.defaultManager removeItemAtPath:root error:nil];
                [self offer:sure ? left : others on:app];
            });
            return;
        }
        if (i == 1) [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:[[root stringByAppendingPathComponent:@"file"] stringByAppendingPathComponent:name]]]];
        if (!i && (space || archive)) {
            MGAway *a = [[MGAway alloc] initWithRoot:root path:path];
            a->_app = app;
            a->_size = [about[@"size"] longLongValue];
            a->_modified = [about[@"modified"] longValue];
            a->_mode = [about[@"mode"] unsignedShortValue];
            a->_sent.st_size = [about[@"sentSize"] longLongValue];
            a->_sent.st_mtimespec = (struct timespec){ [about[@"sentTime"] longValue], [about[@"sentNano"] longValue] };
            [a follow];
            [a check];
        }
        [self offer:others on:app];
    });
}

+ (void)offerLeft:(MGMain *)app {
    NSString *folder = self.folder;
    NSMutableArray<NSString *> *left = [NSMutableArray array];
    MGBackground(^{
        for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) {
            NSString *root = [folder stringByAppendingPathComponent:name];
            NSDictionary *about = [NSDictionary dictionaryWithContentsOfFile:[root stringByAppendingPathComponent:@"about.plist"]];
            pid_t pid = [about[@"pid"] intValue];
            if (pid && (pid == getpid() || !kill(pid, 0) || errno != ESRCH)) continue;   // still in use
            NSString *here = [[root stringByAppendingPathComponent:@"file"] stringByAppendingPathComponent:[about[@"path"] lastPathComponent] ?: @""];
            struct stat st;
            if (about && !stat(here.fileSystemRepresentation, &st) && (st.st_size != [about[@"sentSize"] longLongValue] || st.st_mtimespec.tv_sec != [about[@"sentTime"] longValue] || st.st_mtimespec.tv_nsec != [about[@"sentNano"] longValue])) [left addObject:root];
            else [NSFileManager.defaultManager removeItemAtPath:root error:nil];
        }
    }, ^{
        [self offer:left on:app];
    });
}
@end
