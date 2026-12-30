#import "MGArchiveWork.h"
#import "MGPick.h"
#import "MGCarry.h"
#import "MGFetched.h"
#import "MGGitPill.h"
#import "MGGitViews.h"
#import "MGLocalization.h"
#import "MGPack.h"
#import "MGServerSpace.h"
#import "MGServerWork.h"
#import "MGSharing.h"
#import "MGVisuals.h"
#import <sys/stat.h>

/// Larger ones are brought to this Mac only after a question.
static const int64_t Large = 500 << 20;

#pragma mark - The window for packing

/// What to pack, and how. It holds itself while its sheet is open.
@interface MGPackSheet : NSObject <NSTextFieldDelegate>
+ (void)ask:(NSString *)name title:(NSString *)title about:(NSString *)about in:(NSWindow *)window then:(void (^)(NSString *name, MGPackFormat format, MGPackStrength strength, NSString *password))then;
@end

@implementation MGPackSheet {
    NSTextField *_name, *_note, *_secret, *_open, *_again, *_warning;
    NSSegmentedControl *_format, *_strength;
    NSStackView *_more, *_keys, *_repeat;
    MGButton *_fold, *_eye;
    NSButton *_go;
    __weak NSWindow *_sheet;
    MGPackSheet *_self;
    BOOL _seen;
}

+ (void)ask:(NSString *)name title:(NSString *)title about:(NSString *)about in:(NSWindow *)window then:(void (^)(NSString *, MGPackFormat, MGPackStrength, NSString *))then {
    MGPackSheet *s = [self new];
    s->_self = s;
    [s show:name title:title about:about in:window then:then];
}

static NSSegmentedControl *Choice(NSArray<NSString *> *titles, NSInteger chosen, id target, SEL action) {
    NSSegmentedControl *c = [NSSegmentedControl segmentedControlWithLabels:titles trackingMode:NSSegmentSwitchTrackingSelectOne target:target action:action];
    c.segmentDistribution = NSSegmentDistributionFillEqually;
    c.selectedSegment = chosen;
    return c;
}

- (void)show:(NSString *)name title:(NSString *)title about:(NSString *)about in:(NSWindow *)window then:(void (^)(NSString *, MGPackFormat, MGPackStrength, NSString *))then {
    __weak MGPackSheet *me = self;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSInteger format = [d integerForKey:@"packFormat"];
    if (format < 0 || format >= MGPackFormatCount) format = MGPackZip;
    NSMutableArray *formats = [NSMutableArray array];
    for (MGPackFormat f = 0; f < MGPackFormatCount; f++) [formats addObject:[MGPack endingOf:f].uppercaseString];
    _format = Choice(formats, format, self, @selector(formatChosen:));
    _strength = Choice(@[L(@"Fast|packing"), L(@"Normal|packing"), L(@"Strong|packing")], MGPackNormal, nil, NULL);
    _name = MGField([NSString stringWithFormat:@"%@.%@", name, [MGPack endingOf:(MGPackFormat)format]], nil, 300);
    _name.delegate = self;
    _note = MGNote(@"");
    _secret = MGSecretField();
    _secret.placeholderString = L(@"no password");
    _open = MGField(@"", L(@"no password"), 200);
    _open.hidden = YES;
    _again = MGSecretField();
    for (NSTextField *f in @[_secret, _open, _again]) f.delegate = self;
    _open.accessibilityLabel = L(@"Password");
    _eye = [MGButton symbol:@"eye" tip:L(@"Show the password") run:^{ [me look]; }];
    NSStackView *password = MGRow(@[_secret, _open, _eye]);
    _warning = MGNote(L(@"The names of the files stay visible. The other person may need another program to open it. A lost password cannot be recovered."));
    _repeat = MGNamed(L(@"Repeat the password"), _again);
    _keys = MGColumn(@[MGNamed(L(@"Password"), password), _repeat, _warning]);
    _secret.accessibilityLabel = L(@"Password");
    _more = MGColumn(@[_keys, MGNamed(L(@"Packing|speed"), _strength)]);
    _more.hidden = YES;
    _fold = [MGButton title:L(@"Password and speed") run:^{ [me unfold]; }];
    _fold.bordered = NO;
    _fold.imagePosition = NSImageLeading;
    _fold.contentTintColor = MGReadable(MGTheme.current.accent, MGTheme.current.dialog ?: NSColor.windowBackgroundColor);
    _fold.image = MGSymbol(@"chevron.right", nil);
    NSStackView *all = MGColumn(@[MGLabel(about, MGTheme.quiet), MGNamed(L(@"Name"), _name), MGNamed(L(@"Format"), _format), _note, MGRow(@[_fold, MGSpacer()]), _more]);
    for (NSStackView *s in @[all, _more, _keys]) s.detachesHiddenViews = YES;
    password.detachesHiddenViews = YES;
    MGButton *go = [MGButton title:L(@"Pack") run:^{
        MGPackSheet *s = me;
        if (!s) return;
        NSString *typed = [s->_name.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        MGPackFormat f = (MGPackFormat)s->_format.selectedSegment;
        if ([MGPack formatOf:typed] != f) typed = [NSString stringWithFormat:@"%@.%@", typed, [MGPack endingOf:f]];
        NSError *invalid = [MGFileOps validateName:typed];
        if (invalid) { MGShowError(s->_sheet, invalid); return; }
        [d setInteger:f forKey:@"packFormat"];
        NSString *key = [MGPack takesPassword:f] ? s.password : @"";
        MGPackStrength strength = (MGPackStrength)s->_strength.selectedSegment;
        [s close];
        then(typed, f, strength, key.length ? key : nil);
    }];
    _go = go;
    _sheet = MGSheet(window, @"archivebox", title, all, NSMakeSize(460, 0), @[go, [MGButton title:L(@"Cancel") run:^{ [me close]; }]]);
    [self update];
    [_sheet makeFirstResponder:_name];
    _name.currentEditor.selectedRange = NSMakeRange(0, name.length);
}

- (void)close { MGEndSheet(_sheet); _self = nil; }
- (NSString *)password { return _seen ? _open.stringValue : _secret.stringValue; }

- (void)look {
    NSString *key = self.password;
    _seen = !_seen;
    _open.stringValue = _secret.stringValue = key;
    _open.hidden = !_seen;
    _secret.hidden = _seen;
    _eye.image = MGSymbol(_seen ? @"eye.slash" : @"eye", _eye.toolTip = _seen ? L(@"Hide the password") : L(@"Show the password"));
    [self update];
    [_sheet makeFirstResponder:_seen ? _open : _secret];
}

- (void)unfold {
    _more.hidden = !_more.hidden;
    _fold.image = MGSymbol(_more.hidden ? @"chevron.right" : @"chevron.down", nil);
    [self update];
    if (!_more.hidden && !_keys.hidden) [_sheet makeFirstResponder:_seen ? _open : _secret];
}

/// Everything that depends on something else in the window.
- (void)update {
    MGPackFormat format = (MGPackFormat)_format.selectedSegment;
    BOOL locks = [MGPack takesPassword:format], locked = locks && self.password.length;
    _warning.stringValue = format == MGPackSeven ? L(@"The names of the files are hidden as well. A lost password cannot be recovered.") : L(@"The names of the files stay visible. The other person may need another program to open it. A lost password cannot be recovered.");
    _note.stringValue = @[L(@"Opens on every computer."), L(@"Usually the smallest file."), L(@"For Linux and servers."), L(@"Smaller than TAR.GZ, but slower."), L(@"Very fast, but needs newer programs.")][(NSUInteger)_format.selectedSegment];
    _keys.hidden = !locks;
    _warning.hidden = !locked;
    _repeat.hidden = !locked || _seen;
    BOOL same = !locked || _seen || [_again.stringValue isEqualToString:_secret.stringValue];
    _go.enabled = _name.stringValue.length && same;
    _go.toolTip = same ? nil : L(@"The passwords differ.");
    // The window is as high as what it shows; its top stays where it is.
    [_sheet.contentView layoutSubtreeIfNeeded];
    CGFloat height = _sheet.contentView.fittingSize.height;
    NSRect r = [_sheet contentRectForFrameRect:_sheet.frame];
    if (!_sheet || height == r.size.height) return;
    _sheet.contentMinSize = NSMakeSize(420, height);
    r.origin.y += r.size.height - height;
    r.size.height = height;
    [_sheet setFrame:[_sheet frameRectForContentRect:r] display:YES];
}

- (void)formatChosen:(id)sender {
    NSString *name = _name.stringValue, *old;
    MGPackFormat before = [MGPack formatOf:name];
    if (before != MGPackFormatCount) old = [MGPack endingOf:before];
    // ".tgz" and the like are other names of the same.
    NSString *stem = !old ? name : [name.lowercaseString hasSuffix:[@"." stringByAppendingString:old]] ? [name substringToIndex:name.length - old.length - 1] : name.stringByDeletingPathExtension;
    _name.stringValue = [NSString stringWithFormat:@"%@.%@", stem, [MGPack endingOf:(MGPackFormat)_format.selectedSegment]];
    [self update];
}

- (void)controlTextDidChange:(NSNotification *)n {
    MGPackFormat typed = n.object == _name ? [MGPack formatOf:_name.stringValue] : MGPackFormatCount;
    if (typed != MGPackFormatCount) _format.selectedSegment = typed;
    [self update];
}
@end

#pragma mark - Commands

@implementation MGMain (Archives)

- (void)watchArchives {
    __weak MGMain *me = self;
    [MGSpaces kind:@"archive:" made:^id<MGSpace>(NSString *key) { return [MGArchiveSpace new:key]; }];
    MGArchiveSpace.shows = ^BOOL(NSString *key) {
        for (MGPanel *p in me ? @[me.left, me.right] : @[]) for (NSString *path in p.tabPaths) if ([[MGSpaces of:path].key isEqualToString:key]) return YES;
        return NO;
    };
    MGArchiveChange.forgotten = ^(NSString *path) { [me.history forgetArchive:path]; };
    MGArchive.asks = ^NSString *(NSString *name, BOOL wrong) {
        __block NSString *password;
        dispatch_semaphore_t answered = dispatch_semaphore_create(0);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!me.window) { dispatch_semaphore_signal(answered); return; }
            // It belongs to the window that wants to read, and to the last sheet on it.
            NSWindow *asks = NSApp.keyWindow;
            if (!asks.visible || (!asks.sheetParent && !asks.canBecomeMainWindow)) asks = me.window;
            while (asks.attachedSheet) asks = asks.attachedSheet;
            NSString *why = L(@"The program remembers it only while the archive is open.");
            MGAskText(asks, [NSString stringWithFormat:L(@"“%@” is protected with a password"), name], wrong ? L(@"This password does not fit. Try again.") : why, L(@"Continue"), YES, ^(NSString *typed) {
                password = typed;
                dispatch_semaphore_signal(answered);
            });
        });
        dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
        return password;
    };
}

#pragma mark Changing

- (BOOL)takes:(NSArray<NSString *> *)paths into:(NSString *)folder {
    MGArchiveSpace *to = [MGArchiveSpace at:folder];
    id<MGSpace> from = [MGSpaces of:paths.firstObject];
    if (!to || !from || from == to) return YES;
    [self toast:L(@"Copy through a local folder.")];
    return NO;
}

- (BOOL)change:(NSString *)folder title:(NSString *)title work:(void (^)(MGArchiveSpace *, MGArchiveChange *))work then:(MGBlock)then {
    MGArchiveSpace *space = [MGArchiveSpace at:folder];
    if (space.closed) { [self toast:space.closed]; return NO; }
    MGJob *job = [MGJob new];
    job.area = @"archive";
    job.title = job.action.title = title;
    job.symbol = @"doc.zipper";
    [space enter];
    MGBackground(^{
        MGArchiveChange *change = [MGArchiveChange of:space job:job];
        work(space, change);
        NSError *e;
        if (![change commit:&e]) { if (MGIsCancelled(e)) [job cancel]; else [job report:e]; }
        [job endWithDetail:L(@"Done")];
    }, ^{
        [space leave];
        [self.history record:job.action];
        if (job.state == MGJobFailed) MGShowError(self.window, MGError(job.detail));
        if (then && job.state == MGJobDone) then(); else [self reloadBoth];
    });
    // Usually over at once.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ if (!job.finished) [self.queue add:job]; });
    return YES;
}

- (void)removePacked:(NSArray<MGItem *> *)items {
    NSArray<NSString *> *paths = [items valueForKey:@"path"];
    MGArchiveSpace *space = [MGArchiveSpace at:paths[0]];
    if (space.closed) { [self toast:space.closed]; return; }
    // The question and what it means are one text in the translations.
    NSArray<NSString *> *text = [[NSString stringWithFormat:L(@"Remove from the archive: %@?\nThis can be undone as long as the archive is open."), MGDescribe(paths)] componentsSeparatedByString:@"\n"];
    MGAsk(self.window, text[0], [NSString stringWithFormat:@"%@\n\n%@", MGNamesOf(paths), text.lastObject], @[L(@"Remove"), L(@"Cancel")], YES, ^(NSInteger i) {
        if (!i) [self change:paths[0] title:[NSString stringWithFormat:@"%@: %@", L(@"Remove from the archive"), MGDescribe(paths)] work:^(MGArchiveSpace *s, MGArchiveChange *change) {
            for (NSString *p in paths) [change remove:[s inside:p]];
        } then:nil];
    });
}

#pragma mark Opening

- (void)enter:(MGItem *)it tab:(BOOL)tab {
    MGPanel *panel = self.active;
    NSString *way = [MGArchiveSpace pathInto:it.path];
    if (![MGSpaces of:way]) { [self toast:L(@"This archive lies too deep in others. Copy it out first (F5).")]; return; }
    MGBlock go = ^{ if (tab) [panel newTab:way]; else [panel goTo:[MGPlace path:way] select:nil]; };
    if (!it->isRemote || it->size <= Large) { go(); return; }
    [self roomFor:it->size then:^{
        MGAsk(self.window, it->name, [NSString stringWithFormat:L(@"This archive has %@ and is copied to a temporary place before it opens."), it.sizeText], @[L(@"Open"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) go(); });
    }];
}

/// Any file, also one whose name says something else: DOCX and JAR are archives inside.
- (void)browseArchive:(id)sender {
    MGItem *it = self.toolFile;
    if (!it) return;
    if (it->isRemote) { [self enter:it tab:NO]; return; }
    __block BOOL can;
    NSString *path = it.path;
    MGBackground(^{ can = [MGArchive isArchive:path]; }, ^{
        if (can) [self enter:it tab:NO]; else MGAlert(self.window, it->name, L(@"This is not an archive that can be opened here."));
    });
}

/// Something that would run.
static BOOL IsProgram(MGItem *it) {
    static NSSet<NSString *> *endings;
    if (!endings) endings = [NSSet setWithArray:[@"APP COMMAND TOOL SH ZSH BASH CSH KSH FISH PKG MPKG WORKFLOW ACTION SCPT SCPTD APPLESCRIPT TERMINAL JAR PY PYW RB PL PHP EXE MSI BAT CMD COM SCR PS1 VBS JS WSF RUN DESKTOP APPIMAGE" componentsSeparatedByString:@" "]];
    return it->extension.length ? [endings containsObject:it->extension] : (it->mode & 0111) != 0;
}

- (void)openPacked:(MGItem *)it { [self openPacked:it with:nil]; }
- (void)openPacked:(MGItem *)it with:(NSURL *)program {
    if (IsProgram(it)) {
        MGAsk(self.window, it->name, L(@"Programs are not started from inside an archive. Copy it out first (F5)."), @[L(@"Extract"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) [NSApp sendAction:@selector(copyToOther:) to:self from:nil]; });
        return;
    }
    if (it->kind == MGKindLink) { [self look:it]; return; }
    MGFetched *fetched = MGFetched.shared;
    MGBlock open = ^{
        if (![fetched known:it]) [self toast:L(@"Unpacking…") symbol:@"shippingbox" color:MGTheme.current.accent busy:YES];
        [fetched bring:it asked:YES then:^(NSString *path, NSError *error) {
            [self hideToast];
            if (error && !MGIsCancelled(error)) MGShowError(self.window, error);
            if (!path) return;
            if (program) [self openFiles:@[[NSURL fileURLWithPath:path]] with:program]; else [self openHere:path];
        }];
    };
    if ([fetched known:it] || it->size <= Large) open(); else [self roomFor:it->size then:open];
}

- (void)trust:(NSArray<NSString *> *)paths then:(MGBlock)then {
    MGArchiveSpace *space = [MGArchiveSpace at:paths.firstObject];
    if (!space) { then(); return; }
    __block BOOL odd = NO;
    __block int64_t size = 0;
    __block MGArchive *a;
    MGBackground(^{
        a = [space open:nil error:nil];
        for (NSString *p in paths) size += MAX(0, [a at:[space inside:p]]->size);
        odd = [a isSuspicious:size];
    }, ^{
        if (!odd) { then(); return; }
        NSString *text = [NSString stringWithFormat:L(@"%@ would become %@. Such an archive can be made to fill the disk. Unpack it only if you know where it comes from."), MGFormatBytes(a.packedSize), MGFormatBytes(size)];
        MGAsk(self.window, space.path.lastPathComponent, text, @[L(@"Unpack"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) then(); });
    });
}

#pragma mark Unpacking

/// Everything into a folder with the name of the archive, or as it is when it lies in one folder already.
- (void)unpack:(MGArchiveSpace *)space to:(NSString *)folder {
    [space enter];   // its list and its copy stay until this is over
    MGBlock over = ^{ [space leave]; };
    [self toast:L(@"Unpacking…") symbol:@"shippingbox" color:MGTheme.current.accent busy:YES];
    __block MGArchive *a;
    __block NSError *error;
    MGBackground(^{ NSError *e; a = [space open:nil error:&e]; error = e; }, ^{
        [self hideToast];
        if (!a) { over(); if (error && !MGIsCancelled(error)) MGShowError(self.window, error); return; }
        NSMutableArray<NSString *> *paths = [NSMutableArray array];
        for (MGPacked *e in a.top->inside) [paths addObject:[space.key stringByAppendingPathComponent:e.name]];
        if (!paths.count) { over(); [self toast:L(@"This folder is empty")]; return; }
        NSString *single = a.singleFolder;
        [self trust:paths then:^{
            if (single) { [self startTransfer:paths to:folder move:NO conflict:MGConflictKeepBoth done:^(MGJob *job) { over(); [self unpacked:job name:single to:folder]; }]; return; }
            __block NSString *target;
            __block NSError *problem;
            NSString *stem = [MGArchive stemOf:space.path.lastPathComponent];
            MGServerSpace *server = [MGServerSpace at:folder];
            MGBackground(^{
                NSError *e;
                NSMutableSet<NSString *> *names = [NSMutableSet set];
                for (MGItem *it in server ? [server list:folder flat:NO cancelled:nil error:&e] : nil) [names addObject:it->name];
                if (e) { problem = e; return; }
                target = [MGFileOps freePathFor:[folder stringByAppendingPathComponent:stem] like:@"" taken:^BOOL(NSString *p) { return server ? [names containsObject:p.lastPathComponent] : [MGFileOps exists:p]; }];
                if (server ? ![server makeFolder:target error:&e] : ![NSFileManager.defaultManager createDirectoryAtPath:target withIntermediateDirectories:NO attributes:nil error:&e]) { problem = e; target = nil; }
            }, ^{
                if (!target) { over(); MGShowError(self.window, problem); return; }
                [self startTransfer:paths to:target move:NO conflict:MGConflictKeepBoth done:^(MGJob *job) {
                    over();
                    if (!server && !job.action.steps.count) rmdir(target.fileSystemRepresentation);   // nothing came out
                    else if (!server) {   // one step for Undo: the folder with all that is in it
                        [job.action.steps removeAllObjects];
                        [job.action created:target];
                        job.action.title = [NSString stringWithFormat:L(@"Unpacked to: %@"), target.lastPathComponent];
                    }
                    [self unpacked:job name:target.lastPathComponent to:folder];
                }];
            });
        }];
    });
}

- (void)unpacked:(MGJob *)job name:(NSString *)name to:(NSString *)folder {
    if (job.state == MGJobDone) [self toast:[NSString stringWithFormat:L(@"Unpacked to: %@"), name] symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
    [self reloadBoth];
}

- (NSString *)writableFor:(NSString *)folder {
    BOOL (^writes)(NSString *) = ^BOOL(NSString *f) { return ![MGArchiveSpace at:f] && ![[MGSpaces of:f] refuses:MGNeedWrite]; };
    if (writes(folder)) return folder;
    MGPlace *there = self.other.place;
    if (!there.found && writes(there.path)) return there.path;
    NSString *disk = [MGArchiveSpace onDisk:folder];
    if (![disk isEqualToString:folder]) disk = disk.stringByDeletingLastPathComponent;
    return [[MGSpaces of:disk] refuses:MGNeedWrite] ? NSHomeDirectory() : disk;
}

/// The archive under the cursor, or the one that the panel shows. It goes to the other panel, like a copy.
- (void)unpack:(id)sender {
    MGArchiveSpace *here = [MGArchiveSpace at:self.active.path];
    NSArray<MGItem *> *targets = self.active.targets;
    MGItem *it = targets.count == 1 && !targets[0]->isFolder ? targets[0] : nil;
    if (here && !(it && [MGArchive isArchiveName:it->name])) { [self unpack:here to:[self writableFor:self.other.place.found ? here.key : self.other.path]]; return; }
    if (!it && !(it = self.toolFile)) return;
    MGArchiveSpace *space = [MGArchiveSpace at:[MGArchiveSpace pathInto:it.path]];
    if (!space) { [self toast:L(@"This archive lies too deep in others. Copy it out first (F5).")]; return; }
    [self unpack:space to:[self writableFor:self.other.place.found ? it->directory : self.other.path]];
}

#pragma mark Packing

- (void)pack:(id)sender {
    NSArray<MGItem *> *targets = self.toolTargets;
    if (!targets) return;
    [self.active noteSelection];
    NSArray<NSString *> *paths = [targets valueForKey:@"path"];
    NSString *common = [MGPack commonFolderOf:paths], *folder = [self writableFor:common];   // files of a search come from many
    NSString *name = targets.count == 1 ? (targets[0]->isFolder ? targets[0]->name : targets[0]->name.stringByDeletingPathExtension) : [MGSpaces of:common] ? [MGArchive stemOf:MGDisplayName(common)] : common.lastPathComponent;
    int64_t size = 0;
    BOOL known = YES;
    for (MGItem *it in targets) { known &= it->sizeKnown || !it->isFolder; size += it->size; }
    NSString *about = [[targets valueForKey:@"name"] componentsJoinedByString:@", "];
    if (known) about = [NSString stringWithFormat:@"%@ · %@", about, MGFormatBytes(size)];
    [MGPackSheet ask:name.length > 1 ? name : L(@"Archive|file") title:[NSString stringWithFormat:L(@"Pack: %@"), targets.count == 1 ? targets[0]->name : [NSString stringWithFormat:L(@"%lu items"), targets.count]] about:about in:self.window then:^(NSString *value, MGPackFormat format, MGPackStrength strength, NSString *password) {
        NSString *file = [MGFileOps freePathFor:[[self deskFor:folder] stringByAppendingPathComponent:value]];
        [self borrow:targets then:^(NSArray<MGItem *> *here, MGBlock done) {
            MGJob *job = [MGJob new];
            job.area = @"archive";
            job.title = [NSString stringWithFormat:L(@"Pack: %@"), file.lastPathComponent];
            job.symbol = @"archivebox";
            job.paths = [here valueForKey:@"path"];
            [self.queue add:job];
            __block NSArray<NSString *> *skipped;
            __block BOOL good;
            MGBackground(^{
                NSError *e;
                NSArray<NSString *> *left;
                good = [MGPack pack:job.paths to:file format:format strength:strength password:password moved:^BOOL(int64_t moved, int64_t all, NSString *now) {
                    job.current = now;
                    job.fraction = all > 0 ? (double)moved / all : 0;
                    return [job proceed];
                } skipped:&left error:&e];
                skipped = left;
                if (!good && e) [job report:e];
                done();
                NSString *packed = good ? [NSString stringWithFormat:L(@"Packed: %@ (%@)"), file.lastPathComponent, [MGItem itemAtPath:file].sizeText] : nil;
                [job endWithDetail:packed];
                if (good) [self created:file title:packed];
            }, ^{
                [self reloadShowing:@[file]];
                if (good) [self toast:job.detail symbol:@"checkmark.circle.fill" color:MGTheme.current.good busy:NO];
                if (skipped.count) MGShowText(self.window, L(@"Not everything could be packed"), [skipped componentsJoinedByString:@"\n"]);
            });
        }];
    }];
}

#pragma mark Card

- (void)check:(MGArchiveSpace *)space {
    MGJob *job = [MGJob new];
    job.area = @"archive";
    NSString *name = space.path.lastPathComponent;
    job.title = [NSString stringWithFormat:L(@"Check: %@"), name];
    job.symbol = @"checkmark.shield";
    [self.queue add:job];
    [space enter];
    __block NSArray<NSString *> *bad;
    __block MGArchive *a;
    __block NSError *error;
    MGBackground(^{
        NSError *e;
        a = [space open:^BOOL{ return job.state == MGJobCancelled; } error:&e];
        error = e;
        bad = [a test:^BOOL(int64_t moved, int64_t all) { if (all > 0) job.fraction = (double)moved / all; return [job proceed]; }];
        if (bad.count) [job report:MGError([NSString stringWithFormat:L(@"Damaged files: %@"), MGFormatCount(bad.count)])];
        else if (!bad) [job cancel];
        [job endWithDetail:@""];
    }, ^{
        [space leave];
        if (error && !MGIsCancelled(error)) MGShowError(self.window, error);
        if (!bad) return;
        NSString *count = MGFormatCount(a.fileCount);
        if (bad.count) MGShowText(self.window, [NSString stringWithFormat:L(@"Damaged files: %@"), MGFormatCount(bad.count)], [bad componentsJoinedByString:@"\n"]);
        else if (a.hasSums) MGAlert(self.window, name, [NSString stringWithFormat:L(@"The archive is whole. Files: %@"), count]);
        else MGAlert(self.window, name, [NSString stringWithFormat:L(@"Everything can be read, but the archive has no sums that would prove its contents. Files: %@"), count]);
    });
}

/// Languages whose old programs wrote names in an alphabet of their own.
- (NSMenu *)lettersFor:(MGArchiveSpace *)space in:(MGPanel *)panel {
    NSMenu *menu = [NSMenu new];
    NSString *now = space.language ?: MGLanguage.current;
    for (NSString *code in MGLanguage.codes) {
        NSMenuItem *item = MGGitItem(menu, [MGLanguage nameOf:code], nil, ^{ space.language = code; [self.left reload]; [self.right reload]; });
        item.state = [code isEqualToString:now];
    }
    return menu;
}

- (void)showArchiveCard:(MGPanel *)panel at:(NSView *)pill {
    [self panelBecameActive:panel];
    if ([self closeCard]) return;
    MGArchiveSpace *space = [MGArchiveSpace at:panel.path];
    MGArchive *a = space.archive;
    if (!a) return;
    MGTheme *theme = MGTheme.current;
    __weak MGMain *me = self;
    NSImageView *sign = [NSImageView imageViewWithImage:MGSymbol(@"doc.zipper", nil)];
    sign.contentTintColor = theme.accent;
    NSTextField *name = MGLabel(space.path.lastPathComponent, theme.text);
    name.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    NSStackView *head = MGRow(@[sign, name, MGLabel(MGFormatBytes(a.packedSize), theme.dim), MGSpacer()]);
    head.spacing = 6;
    NSMutableArray<NSView *> *views = [NSMutableArray arrayWithObject:head], *stops = [NSMutableArray array];
    void (^say)(NSString *, NSColor *) = ^(NSString *text, NSColor *color) { NSTextField *line = MGNote(text); line.textColor = color; line.font = [NSFont systemFontOfSize:NSFont.systemFontSize]; [views addObject:line]; };
    NSString *counts = [NSString stringWithFormat:@"%@, %@", [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(a.fileCount)], [NSString stringWithFormat:L(@"folders: %@"), MGFormatCount(a.folderCount)]];
    say(counts, theme.dim);
    NSMutableArray<NSString *> *facts = [NSMutableArray array];
    if (a.size > 0) [facts addObject:[NSString stringWithFormat:L(@"%@ after unpacking"), MGFormatBytes(a.size)]];
    if (space.closed) [facts addObject:L(@"Read only")];
    if (facts.count) say([facts componentsJoinedByString:@"  ·  "], theme.dim);
    // The usual reason needs no words; a signature does.
    if (space.closed && [space.closed isEqualToString:L(@"This archive is digitally signed. A change would break the signature.")]) say(space.closed, theme.dim);
    if (a.encrypted) say(L(@"Protected with a password"), theme.dim);
    if (a.missing) {
        NSTextField *note = MGNote([NSString stringWithFormat:@"%@ %@", [NSString stringWithFormat:L(@"Part %@ is missing."), a.missing], L(@"Files that lie in the other parts can be copied.")]);
        note.textColor = [theme ink:theme.warn];
        [views addObject:note];
    }
    if (a.unsafe.count) {
        NSTextField *note = MGNote([NSString stringWithFormat:L(@"Files that would be written outside of the folder: %@. They are left out."), MGFormatCount(a.unsafe.count)]);
        note.textColor = [theme ink:theme.warn];
        [views addObject:note];
    }

    MGPlace *there = panel == self.left ? self.right.place : self.left.place;
    MGBlock (^after)(MGBlock) = ^MGBlock(MGBlock run) { return ^{ [me closeCard]; dispatch_async(dispatch_get_main_queue(), run); }; };
    NSString *beside = [MGArchiveSpace onDisk:space.path].stringByDeletingLastPathComponent;
    BOOL here = ![[MGSpaces of:beside] refuses:MGNeedWrite];
    if (!there.found && ![there.space refuses:MGNeedWrite] && ![MGArchiveSpace at:there.path]) {
        MGGitButton *out = MGGitPush([NSString stringWithFormat:L(@"Unpack to %@"), there.title], @"shippingbox", after(^{ [me unpack:space to:there.path]; }));
        out.stressed = YES;
        out.toolTip = there.path;
        [stops addObject:out];
        NSStackView *row = [NSStackView stackViewWithViews:@[out]];   // over the whole width
        row.distribution = NSStackViewDistributionFill;
        [views addObject:row];
    }
    void (^add)(NSString *, NSString *, NSString *, BOOL, MGBlock) = ^(NSString *title, NSString *symbol, NSString *keys, BOOL can, MGBlock run) {
        NSButton *row = [me cardRow:title symbol:symbol keys:keys run:run];
        row.enabled = can;
        [stops addObject:row];
        [views addObject:row];
    };
    add(L(@"Unpack to a New Folder Here"), @"folder.badge.plus", nil, here, ^{ [me unpack:space to:beside]; });
    add(L(@"Unpack to…"), @"folder", nil, YES, ^{
        NSOpenPanel *choose = [NSOpenPanel openPanel];
        choose.canChooseFiles = NO;
        choose.canChooseDirectories = choose.canCreateDirectories = YES;
        choose.prompt = L(@"Unpack");
        [choose beginSheetModalForWindow:me.window completionHandler:^(NSModalResponse r) { if (r == NSModalResponseOK) [me unpack:space to:choose.URL.path]; }];
    });
    [views addObject:MGGitRule()];
    add(L(@"Check Whether the Archive Is Whole"), @"checkmark.shield", nil, YES, ^{ [me check:space]; });
    add(L(@"Compare with the Other Panel"), @"rectangle.split.2x1", @"⌘K", !there.found, ^{ [NSApp sendAction:@selector(comparePanels:) to:me from:nil]; });
    if (a.hasOldNames) add(L(@"Letters in Names"), @"character.book.closed", @"›", YES, ^{
        [[me lettersFor:space in:panel] popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, pill.flipped ? NSMaxY(pill.bounds) + 4 : -4) inView:pill];
    });
    BOOL real = ![MGSpaces of:space.path];
    if (real) {
        [views addObject:MGGitRule()];
        add(L(@"Open in Another Program"), @"arrow.up.forward.app", nil, YES, ^{ [me openHere:space.path]; });
    }
    [self showCard:[self cardOf:views stops:stops] at:pill];
}
@end
