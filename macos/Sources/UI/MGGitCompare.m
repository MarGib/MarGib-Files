// The window of differences between any two versions: branches, tags, commits, and the files on the disk.
#import "MGGitPanes.h"
#import "MGEditor.h"
#import "MGGitLog.h"
#import "MGLocalization.h"
#import "MGVisuals.h"

@implementation MGGitVersion
+ (instancetype)named:(NSString *)name reference:(NSString *)reference symbol:(NSString *)symbol {
    MGGitVersion *v = [self new];
    v->_name = name;
    v->_reference = reference;
    v->_symbol = symbol;
    return v;
}
+ (instancetype)disk { return [self named:L(@"Files on Disk") reference:nil symbol:@"internaldrive"]; }
+ (instancetype)last { return [self named:L(@"Last Commit") reference:@"HEAD" symbol:@"checkmark.circle"]; }
+ (instancetype)branch:(MGGitBranch *)b { return [self named:b.shown reference:b.reference symbol:b.kind == MGGitHere ? @"arrow.triangle.branch" : b.kind == MGGitThere ? @"cloud" : @"tag"]; }
static NSString *Short(NSString *commit) { return [commit substringToIndex:MIN(7u, commit.length)]; }
+ (instancetype)commit:(MGGitCommit *)c { return [self named:[NSString stringWithFormat:@"%@  %@", Short(c.identifier), c.subject] reference:c.identifier symbol:@"circle.fill"]; }
+ (instancetype)before:(MGGitCommit *)c { return [self named:c.parents.count ? Short(c.parents[0]) : L(@"Nothing") reference:c.parents.firstObject ?: @"" symbol:@"circle"]; }
+ (instancetype)named:(NSString *)name reference:(NSString *)reference { return [self named:name reference:reference symbol:@"circle.fill"]; }
@end

/// Two pictures next to each other, each with its size.
@interface MGGitPictures : NSView
@property NSArray *images;   // NSNull for none
@property NSArray<NSNumber *> *bytes;
@end
@implementation MGGitPictures
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty {
    enum { Side = 18, Words = 40 };
    MGTheme *theme = MGTheme.current;
    [theme.background set];
    NSRectFill(self.bounds);
    CGFloat half = floor(self.bounds.size.width / 2);
    for (int k = 0; k < 2; k++) {
        NSRect r = NSInsetRect(NSMakeRect(k * half, 0, half, self.bounds.size.height), Side, Side);
        NSImage *image = self.images[k] == NSNull.null ? nil : self.images[k];
        NSSize size = NSZeroSize;
        for (NSImageRep *rep in image.representations) size = NSMakeSize(MAX(size.width, rep.pixelsWide), MAX(size.height, rep.pixelsHigh));
        NSString *text = !image ? k ? L(@"Not there any more") : L(@"Not there yet") : [NSString stringWithFormat:@"%@  ·  %.0f × %.0f  ·  %@", k ? L(@"Now|picture") : L(@"Before|picture"), size.width, size.height, MGFormatBytes(self.bytes[k].longLongValue)];
        MGGitText(text, NSMakeRect(r.origin.x, r.origin.y, r.size.width, 20), MGTheme.digits, k ? [theme ink:theme.good] : [theme ink:theme.bad]);
        if (!image || size.width < 1 || size.height < 1) continue;
        r.origin.y += Words - Side + 8;
        r.size.height -= Words - Side + 8;
        CGFloat scale = MIN(1, MIN(r.size.width / size.width, r.size.height / size.height));
        NSRect to = NSMakeRect(floor(NSMidX(r) - size.width * scale / 2), floor(NSMidY(r) - size.height * scale / 2), size.width * scale, size.height * scale);
        [theme.stripe set];
        NSRectFill(to);
        [image drawInRect:to fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        [theme.border set];
        NSFrameRect(NSInsetRect(to, -1, -1));
    }
    [theme.border set];
    NSRectFill(NSMakeRect(half, 0, 1, self.bounds.size.height));
}
@end

/// The two versions on the left, how they are shown on the right.
@interface MGGitCompareHead : NSView
@property NSArray<MGGitButton *> *versions;
@property MGButton *swap;
@property NSButton *spaces;
@property NSSegmentedControl *columns;
@end
@implementation MGGitCompareHead
- (BOOL)mouseDownCanMoveWindow { return YES; }
- (void)layout {
    [super layout];
    enum { Gap = 10, Least = 90 };
    CGFloat width = self.bounds.size.width, middle = NSMidY(self.bounds), left = self.window.styleMask & NSWindowStyleMaskFullScreen ? 16 : 90, right = width - 12;
    self.spaces.title = self.spaces.accessibilityLabel;
    for (NSInteger i = 0; i < 2; i++) [self.columns setLabel:[self.columns imageForSegment:i].accessibilityDescription forSegment:i];
    CGFloat wanted = 0;
    for (MGGitButton *b in self.versions) wanted += MIN(320, b.fittingSize.width);
    // The words go before the names of the versions are cut.
    if (left + wanted + 34 + 3 * Gap + self.spaces.fittingSize.width + self.columns.fittingSize.width > right) for (NSInteger i = 0; i < 2; i++) [self.columns setLabel:@"" forSegment:i];
    NSSize size = self.columns.fittingSize;
    self.columns.frame = NSMakeRect(right - size.width, floor(middle - size.height / 2), size.width, size.height);
    right -= size.width + Gap;
    size = self.spaces.fittingSize;
    self.spaces.frame = NSMakeRect(right - size.width, floor(middle - size.height / 2), size.width, size.height);
    right -= size.width + Gap;
    CGFloat swap = 26, room = right - left - swap - 2 * Gap, a = MIN(320, self.versions[0].fittingSize.width), b = MIN(320, self.versions[1].fittingSize.width);
    if (a + b > room) { CGFloat half = room / 2; if (a < half) b = room - a; else if (b < half) a = room - b; else a = b = half; }
    a = MAX(Least, floor(a));
    b = MAX(Least, floor(b));
    CGFloat height = self.versions[0].fittingSize.height;
    self.versions[0].frame = NSMakeRect(left, floor(middle - height / 2), a, height);
    self.swap.frame = NSMakeRect(left + a + Gap / 2, floor(middle - 12), swap, 24);
    self.versions[1].frame = NSMakeRect(left + a + swap + Gap, floor(middle - height / 2), b, height);
}
@end

@interface MGGitCompare () <NSWindowDelegate>
@end

@implementation MGGitCompare {
    MGGitRepo *_repo;
    MGGitVersion *_versions[2];
    NSArray<NSString *> *_paths;
    NSString *_wanted, *_about;
    NSArray<MGGitChange *> *_files;
    NSArray<MGGitBranch *> *_references;
    NSArray<MGGitCommit *> *_latest;
    MGGitLog *_log;
    NSUInteger _asked;
    BOOL _fromEnd, _fresh;
    MGGitCompareHead *_head;
    MGGitSplit *_split;
    MGGitFileView *_view;
    MGGitButton *_edit, *_back, *_on;
    NSTextField *_sum;
    NSSearchField *_field;
    MGFieldWatcher *_watcher;
}

static MGGitCompare *shared;
static MGGitVersion *marked;
+ (MGGitCompare *)current { return shared; }
- (MGGitDiffView *)diff { return _view.diff; }
+ (MGGitVersion *)marked { return marked; }
+ (void)setMarked:(MGGitVersion *)version { marked = version; }
+ (void)refresh { if (shared) { [shared build]; [shared read]; } }

+ (instancetype)open:(MGGitRepo *)repo from:(MGGitVersion *)from to:(MGGitVersion *)to paths:(NSArray<NSString *> *)paths file:(NSString *)file {
    return [self open:repo from:from to:to paths:paths file:file about:nil];
}
+ (instancetype)open:(MGGitRepo *)repo from:(MGGitVersion *)from to:(MGGitVersion *)to paths:(NSArray<NSString *> *)paths file:(NSString *)file about:(NSString *)about {
    if (!repo.git) return nil;
    if (!shared) shared = [[self alloc] initWithNothing];
    MGGitCompare *w = shared;
    if (w->_repo != repo) { w->_references = nil; w->_latest = nil; }
    w->_repo = repo;
    w->_versions[0] = from;
    w->_versions[1] = to;
    w->_paths = paths;
    w->_wanted = file;
    w->_about = about;
    w->_files = nil;
    w->_fresh = YES;
    w.window.title = [NSString stringWithFormat:@"%@ — %@", repo.place.root.lastPathComponent, L(@"Differences")];
    [w build];
    [w read];
    [w.window makeKeyAndOrderFront:nil];
    return w;
}

+ (void)open:(MGGitRepo *)repo branch:(MGGitBranch *)branch against:(MGGitBranch *)main in:(NSWindow *)window {
    MGGit *git = repo.git;
    __block NSString *common;
    __block NSInteger missing = 0, new = 0;
    [repo run:^{ common = [git commonOf:main.reference and:branch.reference error:nil]; [git count:&missing :&new from:main.reference to:branch.reference]; } then:^{
        if (!common) { MGAlert(window, [NSString stringWithFormat:L(@"“%@” and “%@” have nothing in common."), main.shown, branch.shown], nil); return; }
        NSString *about = [NSString stringWithFormat:L(@"New commits: %ld, missing: %ld"), (long)new, (long)missing];
        [self open:repo from:[MGGitVersion named:main.shown reference:common symbol:@"arrow.triangle.branch"] to:[MGGitVersion branch:branch] paths:nil file:nil about:about];
    }];
}

- (instancetype)initWithNothing {
    MGGitFrame *frame = [[MGGitFrame alloc] initWithContentRect:NSMakeRect(0, 0, 1180, 720)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:frame])) return nil;
    frame.delegate = self;
    frame.titlebarAppearsTransparent = YES;
    frame.titleVisibility = NSWindowTitleHidden;
    frame.toolbar = [[NSToolbar alloc] initWithIdentifier:@"gitCompare"];
    frame.toolbar.allowsUserCustomization = NO;
    frame.toolbarStyle = NSWindowToolbarStyleUnified;
    frame.tabbingMode = NSWindowTabbingModeDisallowed;
    frame.contentMinSize = NSMakeSize(760, 420);
    __weak MGGitCompare *me = self;
    frame.pressed = ^BOOL(unichar key, NSEventModifierFlags flags) { return [me pressed:key flags:flags]; };
    [frame center];
    if (![frame setFrameUsingName:@"gitCompare"]) [frame center];
    frame.frameAutosaveName = @"gitCompare";
    return self;
}
- (void)windowWillClose:(NSNotification *)n { [_log stop]; dispatch_async(dispatch_get_main_queue(), ^{ if (shared == self) shared = nil; }); }
- (void)windowDidBecomeKey:(NSNotification *)n { if (_files && self.hasDisk) [self read]; }   // somebody may have saved a file
- (void)windowDidEnterFullScreen:(NSNotification *)n { _head.needsLayout = YES; }
- (void)windowDidExitFullScreen:(NSNotification *)n { _head.needsLayout = YES; }
- (BOOL)hasDisk { return !_versions[0].reference || !_versions[1].reference; }

- (BOOL)pressed:(unichar)key flags:(NSEventModifierFlags)flags {
    BOOL shift = flags == NSEventModifierFlagShift, isReturn = key == '\r' || key == NSEnterCharacter;
    if (isReturn && (!flags || shift)) {
        if (_field.currentEditor && _field.stringValue.length) [_view.diff stepHit:shift ? -1 : 1]; else [self step:shift ? -1 : 1];
        return YES;
    }
    if (key == 27 && !flags) {
        if (_field.stringValue.length || _field.currentEditor) { _field.stringValue = @""; [self find]; [self.window makeFirstResponder:_view.diff.documentView]; } else [self.window performClose:nil];
        return YES;
    }
    if (!flags && key == NSF4FunctionKey) { [self edit]; return YES; }
    if (!flags && key == NSF6FunctionKey) { [self.window makeFirstResponder:self.window.firstResponder == _list.table ? _view.diff.documentView : _list.table]; return YES; }
    if (flags != NSEventModifierFlagCommand) return NO;
    if (key == 'f') { [self.window makeFirstResponder:_field]; return YES; }
    if (key == 'r') { [self read]; return YES; }
    if (key == 'w') { [self.window performClose:nil]; return YES; }
    return NO;
}

#pragma mark Building

static NSString *const BesideKey = @"gitSideBySide";
- (BOOL)isBeside { NSNumber *own = [NSUserDefaults.standardUserDefaults objectForKey:BesideKey]; return own ? own.boolValue : self.window.frame.size.width >= 1000; }

- (void)build {
    MGTheme *theme = MGTheme.current;
    __weak MGGitCompare *me = self;
    self.window.backgroundColor = theme.chrome;
    self.window.appearance = nil;
    _head = [MGGitCompareHead new];
    NSMutableArray *both = [NSMutableArray array];
    for (int k = 0; k < 2; k++) {
        MGGitButton *b = MGGitPush(_versions[k].name, _versions[k].symbol, ^{ [me choose:k]; });
        b.lineBreakMode = NSLineBreakByTruncatingTail;
        b.toolTip = [NSString stringWithFormat:@"%@\n%@", k ? L(@"What is new") : L(@"What was before"), _versions[k].name];
        b.accessibilityLabel = [NSString stringWithFormat:@"%@: %@", k ? L(@"What is new") : L(@"What was before"), _versions[k].name];
        [both addObject:b];
    }
    _head.versions = both;
    _head.swap = [MGButton symbol:@"arrow.left.arrow.right" tip:L(@"Swap") run:^{ [me swap]; }];
    MGButton *spaces = [MGButton title:L(@"Ignore spaces") run:^{ [me spacesChanged]; }];
    [spaces setButtonType:NSButtonTypeSwitch];
    spaces.accessibilityLabel = L(@"Ignore spaces");
    spaces.state = [NSUserDefaults.standardUserDefaults boolForKey:@"gitIgnoreSpaces"];
    _head.spaces = spaces;
    NSString *one = L(@"One Column"), *two = L(@"Side by Side");
    NSSegmentedControl *columns = [NSSegmentedControl segmentedControlWithImages:@[MGSymbol(@"rectangle", one), MGSymbol(@"rectangle.split.2x1", two)] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(columnsChanged:)];
    [columns setToolTip:one forSegment:0];
    [columns setToolTip:two forSegment:1];
    columns.selectedSegment = self.isBeside;
    _head.columns = columns;
    for (NSView *v in @[both[0], _head.swap, both[1], spaces, columns]) [_head addSubview:v];

    _sum = MGLabel(@"", theme.dim);
    _list = [MGGitList new];
    _list.table.accessibilityLabel = L(@"Changed files");
    _list.draw = ^(NSUInteger row, MGGitRow how) { MGGitCompare *w = me; if (w && row < w->_files.count) MGGitFile(w->_files[row], how); };
    _list.spoken = ^NSString *(NSUInteger row) { MGGitCompare *w = me; return w && row < w->_files.count ? MGGitSpoken(w->_files[row]) : nil; };
    _list.tip = ^NSString *(NSUInteger row) { MGGitCompare *w = me; return w && row < w->_files.count ? w->_files[row].path : nil; };
    _list.chosen = ^{ [me showFile]; };
    _edit = MGGitPush(L(@"Edit"), @"pencil", ^{ [me edit]; });
    _edit.toolTip = [L(@"Edit") stringByAppendingString:@" (F4)"];
    _back = MGGitPush(L(@"Previous Difference"), @"chevron.up", ^{ [me step:-1]; });
    _back.toolTip = [L(@"Previous Difference") stringByAppendingString:@" (⇧Return)"];
    _on = MGGitPush(L(@"Next Difference"), @"chevron.down", ^{ [me step:1]; });
    _on.toolTip = [L(@"Next Difference") stringByAppendingString:@" (Return)"];
    _view = [[MGGitFileView alloc] initWithButtons:@[_back, _on, _edit]];
    _view.withStrip = YES;
    _view.diff.sideBySide = self.isBeside;
    _view.diff.moved = ^{ [me showPlace]; };
    _view.shown = ^{ [me shown]; };
    _view.binary = ^BOOL(MGGitDiff *diff) { return [me showPictures]; };
    _field = MGSearchField(L(@"Find in this file"));
    _field.controlSize = NSControlSizeRegular;
    _watcher = [MGFieldWatcher new];
    _watcher.changed = ^{ [me find]; };
    _field.delegate = _watcher;

    MGGitBox *left = [MGGitBox with:MGGitBelow(@[MGRow(@[_sum, MGSpacer()]), MGGitRule(), _list], @[@14, @0, @0], 10, 8, 0)];
    MGGitBox *right = [MGGitBox with:_view];
    _split = [MGGitSplit with:@[left, right] widths:@[@[@190, @270, @460], @[@400, @0, @0]] name:@"compare"];
    NSView *all = [NSView new];
    for (NSView *v in @[_head, _split, _field]) { v.translatesAutoresizingMaskIntoConstraints = NO; [all addSubview:v]; }
    [NSLayoutConstraint activateConstraints:@[
        [_head.topAnchor constraintEqualToAnchor:all.topAnchor], [_head.leadingAnchor constraintEqualToAnchor:all.leadingAnchor], [_head.trailingAnchor constraintEqualToAnchor:all.trailingAnchor], [_head.heightAnchor constraintEqualToConstant:52],
        [_split.topAnchor constraintEqualToAnchor:_head.bottomAnchor], [_split.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:12], [_split.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-12],
        [_field.topAnchor constraintEqualToAnchor:_split.bottomAnchor constant:8], [_field.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-12], [_field.widthAnchor constraintEqualToConstant:240],
        [_field.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-9]]];
    NSTextField *hint = MGLabel(L(@"Return: next difference, ⇧Return: previous one"), theme.dim);
    hint.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    hint.translatesAutoresizingMaskIntoConstraints = NO;
    [all addSubview:hint];
    [NSLayoutConstraint activateConstraints:@[[hint.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:18], [hint.centerYAnchor constraintEqualToAnchor:_field.centerYAnchor], [hint.trailingAnchor constraintLessThanOrEqualToAnchor:_field.leadingAnchor constant:-12]]];
    self.window.contentView = all;
    _split.hidesFirst = YES;
}

- (void)swap { MGGitVersion *v = _versions[0]; _versions[0] = _versions[1]; _versions[1] = v; _about = nil; [self again]; }
- (void)again { _wanted = self.file.path; [self build]; [self read]; }
- (void)spacesChanged { [NSUserDefaults.standardUserDefaults setBool:_head.spaces.state forKey:@"gitIgnoreSpaces"]; [self showFile]; }
- (void)columnsChanged:(id)sender {
    BOOL two = _head.columns.selectedSegment == 1;
    [NSUserDefaults.standardUserDefaults setBool:two forKey:BesideKey];
    _view.diff.sideBySide = two;
}

#pragma mark Files

- (MGGitChange *)file { NSInteger row = _list.selected; return row >= 0 && row < (NSInteger)_files.count ? _files[row] : nil; }

- (void)read {
    NSUInteger ticket = ++_asked;
    MGGit *git = _repo.git;
    NSString *from = _versions[0].reference, *to = _versions[1].reference;
    NSArray *paths = _paths;
    if (!_wanted) _wanted = self.file.path;
    if (!_files) [_view.diff say:L(@"Git is looking for changes…") symbol:@"hourglass"];
    __block NSArray<MGGitChange *> *files;
    __block NSArray *references = _references;
    __block NSError *failure;
    [_repo run:^{
        NSError *e;
        files = !from && !to ? @[] : [git changesFrom:from to:to paths:paths error:&e];
        failure = e;
        if (!references) references = [git references:nil];
    } then:^{
        if (self->_asked != ticket) return;
        self->_references = references;
        self->_files = files ?: @[];
        self->_list.count = files.count;
        self->_split.hidesFirst = files.count < 2;
        NSInteger added = 0, removed = 0;
        for (MGGitChange *c in files) { added += MAX(0, c.added); removed += MAX(0, c.removed); }
        self->_sum.stringValue = self->_about ?: [NSString stringWithFormat:L(@"Files: %@"), MGFormatCount(files.count)];
        self->_sum.toolTip = [NSString stringWithFormat:@"%@  +%@  −%@", [NSString stringWithFormat:L(@"Files: %@"), MGFormatCount(files.count)], MGFormatCount(added), MGFormatCount(removed)];
        NSUInteger row = [files indexOfObjectPassingTest:^BOOL(MGGitChange *c, NSUInteger i, BOOL *stop) { return [c.path isEqualToString:self->_wanted]; }];
        self->_wanted = nil;
        self->_list.selected = !files.count ? -1 : row == NSNotFound ? 0 : (NSInteger)row;
        [self showFile];
        if (!files.count) [self->_view.diff say:!files ? failure.gitDetails ?: failure.localizedDescription ?: L(@"Git could not do this.") : L(@"The two are the same.") symbol:files ? @"equal.circle" : @"exclamationmark.triangle"];
        if (!self.window.firstResponder || self.window.firstResponder == self.window) [self.window makeFirstResponder:self->_view.diff.documentView];
    }];
}

- (void)showFile {
    MGGitChange *c = self.file;
    MGGit *git = _repo.git;
    NSString *from = _versions[0].reference, *to = _versions[1].reference;
    BOOL ignore = _head.spaces.state;
    _edit.hidden = to != nil;
    _edit.enabled = c && !c.isFolder && c.sign != MGSignDeleted;
    _back.enabled = _on.enabled = c != nil;
    [_view show:c of:_repo with:^MGGitDiff *(NSError **error) { return [git diff:c from:from to:to whole:YES ignoreSpaces:ignore error:error]; }];
}
- (void)shown {
    MGGitDiffView *view = _view.diff;
    if (_field.stringValue.length) [self find];
    else if (view.places && (_fromEnd || view.place < 0)) [view goToPlace:_fromEnd ? view.places - 1 : 0];
    _fromEnd = NO;
    [self showPlace];
}
- (void)showPlace {
    MGGitDiffView *view = _view.diff;
    _view.place = _field.stringValue.length ? _view.place : !view.places ? nil : [NSString stringWithFormat:L(@"Difference %lu of %lu"), (unsigned long)MAX(1, view.place + 1), (unsigned long)view.places];
}

- (void)step:(NSInteger)by {
    if ([_view.diff step:by]) return;
    NSInteger row = _list.selected + by;
    if (row < 0 || row >= (NSInteger)_files.count) { NSBeep(); return; }
    _fromEnd = by < 0;
    _list.selected = row;
    [self showFile];
}
- (void)find {
    NSString *text = _field.stringValue;
    NSUInteger found = [_view.diff find:text];
    _view.place = !text.length ? nil : found ? [NSString stringWithFormat:L(@"Found: %@"), MGFormatCount(found)] : L(@"not found");
    if (!text.length) [self showPlace];
}
- (void)edit {
    MGGitChange *c = self.file;
    if (!c || _edit.hidden || !_edit.enabled) return;
    __weak MGGitCompare *me = self;
    [MGEditor open:[_repo.place.root stringByAppendingPathComponent:c.path] editing:YES failed:^(NSError *error) { MGShowError(me.window, error); }];
}

/// Reads both versions when the file is a picture.
- (BOOL)showPictures {
    enum { Most = 40 << 20 };
    MGGitChange *c = self.file;
    static NSSet *kinds;
    if (!kinds) kinds = [NSSet setWithArray:[@"png jpg jpeg gif tif tiff bmp webp heic heif ico icns avif psd" componentsSeparatedByString:@" "]];
    if (![kinds containsObject:c.path.pathExtension.lowercaseString]) return NO;
    MGGit *git = _repo.git;
    NSString *root = _repo.place.root, *versions[2] = { _versions[0].reference, _versions[1].reference };
    NSString *first = versions[0], *second = versions[1];
    MGGitPictures *pictures = [MGGitPictures new];
    pictures.images = @[NSNull.null, NSNull.null];
    pictures.bytes = @[@0, @0];
    __block NSArray *images, *bytes;
    [_repo run:^{
        NSMutableArray *found = [NSMutableArray array], *sizes = [NSMutableArray array];
        for (int k = 0; k < 2; k++) {
            NSString *version = k ? second : first, *path = k ? c.path : c.from ?: c.path;
            NSData *data = version ? [git content:path in:version most:Most] : [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:path] options:NSDataReadingMappedIfSafe error:nil];
            NSImage *image = data.length && data.length <= Most ? [[NSImage alloc] initWithData:data] : nil;
            [found addObject:image ?: NSNull.null];
            [sizes addObject:@(data.length)];
        }
        images = found;
        bytes = sizes;
    } then:^{
        pictures.images = images;
        pictures.bytes = bytes;
        pictures.needsDisplay = YES;
    }];
    _view.extra = pictures;
    return YES;
}

#pragma mark Versions

- (void)take:(MGGitVersion *)version for:(int)side { _versions[side] = version; _about = nil; [self again]; }

- (void)choose:(int)side {
    enum { Most = 40 };
    __weak MGGitCompare *me = self;
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    NSString *now = _versions[side].reference;
    void (^add)(NSMenu *, MGGitVersion *) = ^(NSMenu *in, MGGitVersion *v) {
        NSString *title = v.name.length > 70 ? [[v.name substringToIndex:[v.name rangeOfComposedCharacterSequenceAtIndex:68].location] stringByAppendingString:@"…"] : v.name;
        MGGitItem(in, title, v.symbol, ^{ [me take:v for:side]; }).state = now ? [now isEqualToString:v.reference] : !v.reference;
    };
    add(menu, MGGitVersion.disk);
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
    for (MGGitBranch *b in [MGGitBranch listed:_references ?: @[]]) { NSMenu *in = b.kind == MGGitTag ? tags : branches; if (in.numberOfItems < Most) add(in, [MGGitVersion branch:b]); }
    for (MGGitCommit *c in _latest) add(commits, [MGGitVersion commit:c]);
    for (NSMenu *m in @[branches, tags, commits]) if (!m.numberOfItems) MGGitItem(m, m == commits && !_latest ? L(@"Git is reading the history…") : L(@"None|versions"), nil, nil);
    [menu addItem:NSMenuItem.separatorItem];
    MGGitItem(menu, L(@"Another Version…"), @"magnifyingglass", ^{ [me ask:side]; });
    if (!_latest) [self readLatest:^{
        MGGitCompare *w = me;
        [commits removeAllItems];
        for (MGGitCommit *c in w->_latest) add(commits, [MGGitVersion commit:c]);
    }];
    NSView *button = _head.versions[side];
    [menu popUpMenuPositioningItem:nil atLocation:NSMakePoint(0, button.flipped ? NSMaxY(button.bounds) + 4 : -4) inView:button];
}
- (void)readLatest:(MGBlock)then {
    MGGitLog *log = [[MGGitLog alloc] initWithGit:_repo.git];
    _log = log;
    __weak MGGitCompare *me = self;
    __weak MGGitLog *weak = log;
    log.changed = ^{
        MGGitCompare *w = me;
        MGGitLog *l = weak;
        if (!w || !l || w->_log != l || w->_latest || (l.commits.count < 25 && !l.isDone)) return;
        w->_latest = [l.commits subarrayWithRange:NSMakeRange(0, MIN(25u, l.commits.count))];
        [l stop];
        then();
    };
    [log read:25];
}
- (void)ask:(int)side {
    __weak MGGitCompare *me = self;
    MGPrompt(self.window, L(@"Another version"), L(@"The number of a commit, a branch or a tag."), @"", L(@"Compare"), NO, ^(NSString *text) {
        MGGitCompare *w = me;
        MGGit *git = w->_repo.git;
        __block NSString *commit;
        [w->_repo run:^{ commit = [git commitOf:text error:nil]; } then:^{
            if (commit) [w take:[MGGitVersion named:[text hasPrefix:Short(commit)] ? Short(commit) : text reference:commit] for:side];
            else MGAlert(w.window, [NSString stringWithFormat:L(@"There is no version “%@”."), text], nil);
        }];
    });
}
@end
