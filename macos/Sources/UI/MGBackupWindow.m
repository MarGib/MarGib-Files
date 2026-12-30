#import "MGBackupWindow.h"
#import "MGBackupWork.h"
#import "MGFrameHeader.h"
#import "MGGitPanes.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import "MGWebPill.h"

enum { Side = 12, LeastWidth = 900, LeastHeight = 560, SizeWidth = 76, WideCloud = 124, NarrowCloud = 34, MostWords = 4 };

/// A word in a frame that is no button, behind the name.
@interface MGBackupTag : NSView <MGFits>
@property (nonatomic, copy) NSString *text;
@end
@implementation MGBackupTag
static NSDictionary *TagLetters(void) { return @{ NSFontAttributeName: [NSFont systemFontOfSize:12 weight:NSFontWeightMedium], NSForegroundColorAttributeName: MGTheme.current.text }; }
- (void)setText:(NSString *)text { _text = [text copy]; self.accessibilityElement = YES; self.accessibilityRole = NSAccessibilityStaticTextRole; self.accessibilityLabel = text; self.needsDisplay = YES; }
- (CGFloat)fit:(CGFloat)space { CGFloat w = ceil([_text sizeWithAttributes:TagLetters()].width) + 20; return w <= space ? w : 0; }
- (void)drawRect:(NSRect)dirty {
    NSRect r = NSInsetRect(self.bounds, 0.5, 0.5);
    if (r.size.width < 20) return;
    NSBezierPath *shape = [NSBezierPath bezierPathWithRoundedRect:r xRadius:r.size.height / 2 yRadius:r.size.height / 2];
    [[MGTheme.current.text colorWithAlphaComponent:0.05] set]; [shape fill];
    [[MGTheme.current.text colorWithAlphaComponent:0.22] set]; [shape stroke];
    NSSize size = [_text sizeWithAttributes:TagLetters()];
    [_text drawAtPoint:NSMakePoint(10, floor((self.bounds.size.height - size.height) / 2)) withAttributes:TagLetters()];
}
@end

/// The names of the columns above the list, where its rows have them.
@interface MGBackupColumns : NSView
@property (copy) void (^draw)(NSRect all);
@end
@implementation MGBackupColumns
- (BOOL)isFlipped { return YES; }
- (void)drawRect:(NSRect)dirty { if (self.draw) self.draw(self.bounds); }
- (NSSize)intrinsicContentSize { return NSMakeSize(NSViewNoIntrinsicMetric, 20); }
@end

/// A row of the list in the middle.
@interface MGBackupLine : NSObject {
@public
    MGBackupFile *file;
    NSString *title, *note, *version;   // for the other pages; `note` stands at the end
    NSUInteger place;
    BOOL isHeading;
}
@end
@implementation MGBackupLine
@end

@interface MGBackupWindow () <NSWindowDelegate>
@end

@implementation MGBackupWindow {
    __weak MGMain *_app;
    MGBackupKeeper *_keeper;
    MGBackupLook *_look;
    MGFrameHeader *_header;
    MGBackupTag *_tag;
    MGGitSplit *_split;
    NSTextField *_same, *_last, *_chosen, *_warn, *_sums, *_note, *_foot;
    MGButton *_all, *_stop;
    MGBackupColumns *_columns;
    MGGitButton *_first, *_second, *_third;
    MGProgressBar *_bar;
    NSArray<MGBackupLine *> *_lines;
    NSArray<NSNumber *> *_shown;
    NSMutableDictionary<NSNumber *, NSMutableSet<NSString *> *> *_other;   // ticks that are not as usual, by page
    NSMutableDictionary<NSString *, NSArray<NSNumber *> *> *_measured;     // files and bytes of earlier versions
    BOOL _measuring;
    NSTimer *_timer;
}

static NSMutableArray<MGBackupWindow *> *windows;

+ (instancetype)open:(MGBackup *)b app:(MGMain *)app page:(MGBackupPage)page {
    if (!b.isSaved) return nil;
    if (!windows) windows = [NSMutableArray array];
    MGBackupWindow *w;
    for (MGBackupWindow *one in windows) if (one.backup == b) w = one;
    BOOL fresh = !w;
    if (fresh) { w = [[self alloc] initWith:b app:app]; [windows addObject:w]; }
    w.page = page;
    [w.window makeKeyAndOrderFront:nil];
    if (fresh) [w.window makeFirstResponder:w->_list.table];
    if (!w->_keeper.isCopying && !w->_keeper.isLooking) [w check];
    return w;
}
+ (void)refresh { for (MGBackupWindow *w in windows) { [w build]; [w update]; } }

- (instancetype)initWith:(MGBackup *)b app:(MGMain *)app {
    MGGitFrame *frame = [[MGGitFrame alloc] initWithContentRect:NSMakeRect(0, 0, 1060, 660)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskFullSizeContentView
          backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:frame])) return nil;
    _backup = b;
    _app = app;
    _keeper = [MGBackupKeeper of:b];
    _other = [NSMutableDictionary dictionary];
    _measured = [NSMutableDictionary dictionary];
    _page = MGBackupPageCopy;
    frame.delegate = self;
    frame.titlebarAppearsTransparent = YES;
    frame.titleVisibility = NSWindowTitleHidden;
    frame.toolbar = [[NSToolbar alloc] initWithIdentifier:@"backup"];   // empty: it only makes room for the header
    frame.toolbar.allowsUserCustomization = NO;
    frame.toolbarStyle = NSWindowToolbarStyleUnified;
    frame.tabbingMode = NSWindowTabbingModeDisallowed;
    frame.contentMinSize = NSMakeSize(LeastWidth, LeastHeight);
    __weak MGBackupWindow *me = self;
    frame.pressed = ^BOOL(unichar key, NSEventModifierFlags flags) { return [me pressed:key flags:flags]; };
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(moved:) name:MGBackupMoved object:nil];
    [frame center];
    if (![frame setFrameUsingName:@"backupWindow"]) [frame center];
    frame.frameAutosaveName = windows.count ? @"" : @"backupWindow";
    [self build];
    return self;
}
- (void)windowWillClose:(NSNotification *)n {
    [_timer invalidate];
    _timer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    dispatch_async(dispatch_get_main_queue(), ^{ [windows removeObject:self]; });
}
- (void)windowDidEnterFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)windowDidExitFullScreen:(NSNotification *)n { _header.needsLayout = YES; }
- (void)windowDidResize:(NSNotification *)n { _columns.needsDisplay = YES; [self redraw]; }

- (void)moved:(NSNotification *)n {
    if (!_backup.isSaved) { [self.window close]; return; }
    if (n.object && n.object != _keeper) return;
    [self update];
}

- (BOOL)pressed:(unichar)key flags:(NSEventModifierFlags)flags {
    if (!flags) {
        if (key == 27) { [self.window performClose:nil]; return YES; }
        if (key == NSF5FunctionKey) { [self check]; return YES; }
        if (key == NSF6FunctionKey) { [self.window makeFirstResponder:self.window.firstResponder == _list.table ? _pages.table : _list.table]; return YES; }
        return NO;
    }
    if (flags != NSEventModifierFlagCommand) return NO;
    if (key == '\r' || key == NSEnterCharacter) { if (_first.enabled && !_first.hidden) _first.block(); return YES; }
    if (key >= '1' && key <= '9') { NSUInteger i = key - '1'; if (i < _shown.count) self.page = _shown[i].integerValue; return YES; }
    switch (key) {
        case 'w': [self.window performClose:nil]; return YES;
        case 'r': [self check]; return YES;
    }
    return NO;
}

#pragma mark Building

- (void)build {
    MGTheme *theme = MGTheme.current;
    __weak MGBackupWindow *me = self;
    MGBackup *b = _backup;
    self.window.title = [NSString stringWithFormat:L(@"Backup “%@”"), b.name];
    self.window.backgroundColor = theme.chrome;
    _header = [MGFrameHeader new];
    _header.sign = [NSImageView imageViewWithImage:[MGSymbol(@"checkmark.shield", nil) imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:17 weight:NSFontWeightSemibold]]];
    _header.sign.contentTintColor = theme.accent;
    _header.name = MGLabel(self.window.title, theme.text);
    _header.name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _header.name.toolTip = [b.sources componentsJoinedByString:@"\n"];
    _header.pill = _tag = [MGBackupTag new];
    _header.buttons = @[MGGitPush(L(@"Check the Clouds"), @"arrow.triangle.2.circlepath", ^{ [me check]; }),
        MGGitPush(L(@"Restore…"), @"arrow.uturn.backward", ^{ [me restore]; }),
        MGGitPush(L(@"Settings…"), @"gearshape", ^{ [me settings]; })];
    _header.buttons[0].toolTip = [L(@"Check the Clouds") stringByAppendingString:@" (⌘R)"];
    _header.buttons[2].toolTip = L(@"Settings of the Backup…");
    for (NSView *v in [@[_header.sign, _header.name, _header.pill] arrayByAddingObjectsFromArray:_header.buttons]) [_header addSubview:v];

    _pages = [MGGitList new];
    __weak MGGitList *pages = _pages;
    _pages.table.accessibilityLabel = L(@"Backup");
    _pages.draw = ^(NSUInteger row, MGGitRow how) { [me drawPage:row how:how]; };
    _pages.spoken = ^NSString *(NSUInteger row) { return [me spokenPage:row]; };
    _pages.gapOf = ^CGFloat(NSUInteger row) { MGBackupWindow *w = me; if (!w || row >= w->_shown.count) return 0; NSInteger p = w->_shown[row].integerValue; return p == MGBackupPageVersions || p == MGBackupPageCloud ? 13 : 0; };
    _pages.heightOf = ^CGFloat(NSUInteger row) { return MGTheme.rowHeight + 4 + pages.gapOf(row); };
    _pages.tip = ^NSString *(NSUInteger row) { return [me spokenPage:row]; };
    _pages.chosen = ^{ MGBackupWindow *w = me; NSInteger row = pages.selected; if (w && row >= 0 && row < (NSInteger)w->_shown.count) w.page = w->_shown[row].integerValue; };
    _same = MGNote(@"");
    _last = MGNote(@"");
    NSFont *small = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    for (NSTextField *f in @[_same, _last]) { f.textColor = theme.dim; f.font = small; }
    NSView *left = MGGitBelow(@[_pages, _same, _last], @[@0, @14, @14], 6, 3, 11);

    _all = [MGButton new];
    [_all setButtonType:NSButtonTypeSwitch];
    _all.allowsMixedState = YES;
    _all.title = @"";
    _all.accessibilityLabel = L(@"Choose all files");
    _all.block = ^{ [me tickAll]; };
    _chosen = MGLabel(@"", theme.dim);
    _columns = [MGBackupColumns new];
    _columns.draw = ^(NSRect all) { [me drawColumns:all]; };
    NSStackView *top = MGRow(@[_all, _chosen]);
    top.detachesHiddenViews = YES;
    top.translatesAutoresizingMaskIntoConstraints = NO;
    [_columns addSubview:top];
    [NSLayoutConstraint activateConstraints:@[[top.leadingAnchor constraintEqualToAnchor:_columns.leadingAnchor constant:14], [top.centerYAnchor constraintEqualToAnchor:_columns.centerYAnchor],
        [top.widthAnchor constraintLessThanOrEqualToAnchor:_columns.widthAnchor constant:-220]]];
    _list = [MGGitList new];
    _list.table.allowsMultipleSelection = YES;
    _list.table.accessibilityLabel = L(@"Files");
    _list.draw = ^(NSUInteger row, MGGitRow how) { [me drawLine:row how:how]; };
    _list.spoken = ^NSString *(NSUInteger row) { return [me spokenLine:row]; };
    _list.tip = ^NSString *(NSUInteger row) { return [me spokenLine:row]; };
    _list.chosen = ^{ [me showButtons]; };
    _list.opened = ^{ [me openChosen]; };
    _list.menuFor = ^NSMenu *(NSUInteger row) { return [me menuFor:row]; };
    _warn = MGNote(@""); _sums = MGNote(@""); _note = MGNote(@"");
    _warn.textColor = [theme ink:theme.warn];
    _warn.font = [NSFont systemFontOfSize:NSFont.systemFontSize weight:NSFontWeightMedium];
    _sums.textColor = theme.text;
    _sums.font = MGTheme.digits;
    _note.textColor = theme.dim;
    _note.font = small;
    _first = MGGitPush(@"", nil, ^{ [me firstPressed]; });
    _second = MGGitPush(@"", nil, ^{ [me secondPressed]; });
    _third = MGGitPush(@"", nil, ^{ [me thirdPressed]; });
    NSStackView *buttons = MGRow(@[_first, _second, _third, MGSpacer()]);
    buttons.detachesHiddenViews = YES;
    NSStackView *words = MGColumn(@[_warn, _sums, _note]);
    words.spacing = 5;
    words.detachesHiddenViews = YES;
    NSView *center = MGGitBelow(@[_columns, _list, words, buttons], @[@0, @0, @14, @12], 9, 7, 11);

    _foot = MGLabel(@"", theme.dim);
    _foot.font = small;
    _bar = [MGProgressBar new];
    [_bar.widthAnchor constraintEqualToConstant:150].active = YES;
    _stop = [MGButton symbol:@"xmark.circle.fill" tip:L(@"Cancel") run:^{ MGBackupWindow *w = me; if (w) [w->_keeper.job cancel]; }];
    NSStackView *foot = MGRow(@[_bar, _stop, _foot, MGSpacer()]);
    foot.detachesHiddenViews = YES;
    [foot.heightAnchor constraintEqualToConstant:18].active = YES;
    NSView *body = [NSView new];
    _split = [MGGitSplit with:@[[MGGitBox with:left], [MGGitBox with:center]] widths:@[@[@220, @270, @380], @[@520, @0, @0]] name:@"backup"];
    _split.frame = body.bounds;
    _split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [body addSubview:_split];
    NSView *all = [NSView new];
    for (NSView *v in @[_header, body, foot]) { v.translatesAutoresizingMaskIntoConstraints = NO; [all addSubview:v]; }
    [NSLayoutConstraint activateConstraints:@[
        [_header.topAnchor constraintEqualToAnchor:all.topAnchor], [_header.leadingAnchor constraintEqualToAnchor:all.leadingAnchor], [_header.trailingAnchor constraintEqualToAnchor:all.trailingAnchor],
        [_header.heightAnchor constraintEqualToConstant:MGFrameHeaderHeight],
        [body.topAnchor constraintEqualToAnchor:_header.bottomAnchor], [body.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side], [body.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side],
        [foot.topAnchor constraintEqualToAnchor:body.bottomAnchor constant:7], [foot.leadingAnchor constraintEqualToAnchor:all.leadingAnchor constant:Side + 6], [foot.trailingAnchor constraintEqualToAnchor:all.trailingAnchor constant:-Side - 6],
        [foot.bottomAnchor constraintEqualToAnchor:all.bottomAnchor constant:-8]]];
    NSSize size = self.window.contentView.frame.size;
    self.window.contentView = all;
    [self.window setContentSize:size];
}

#pragma mark Showing

- (void)check { [_measured removeAllObjects]; [_keeper look:YES then:nil]; }
- (void)settings { MGBackupWindow *w = self; [_app settingsOfBackup:_backup sources:nil in:self.window then:^{ [w build]; [w update]; [w check]; }]; }
- (void)restore {
    MGBackupLine *l = _page == MGBackupPageVersions && _list.selected >= 0 ? [self lineAt:_list.selected] : [MGBackupLine new];
    [_app restoreBackup:_backup place:l->version ? l->place : _page >= MGBackupPageCloud ? _page - MGBackupPageCloud : 0 version:l->version in:self.window];
}

- (void)setPage:(MGBackupPage)page {
    if (_page == page && _lines) return;
    _page = page;
    _lines = nil;
    [_list.table deselectAll:nil];
    [self update];
}

static BOOL Any(MGBackupFile *f, NSUInteger places, BOOL (^is)(MGBackupState)) { for (NSUInteger i = 0; i < places; i++) if (is(f->states[i])) return YES; return NO; }
- (NSArray<MGBackupFile *> *)filesOf:(MGBackupPage)page {
    if (page > MGBackupPageNames || !_look) return @[];
    NSUInteger places = _backup.places.count;
    NSMutableArray *all = [NSMutableArray array];
    for (MGBackupFile *f in _look.files) {
        BOOL goes = f->path && Any(f, places, ^BOOL(MGBackupState s) { return MGBackupGoes(s); }), in = NO;
        switch (page) {
            case MGBackupPageCopy: in = goes && !f->onlyThere; break;
            case MGBackupPageOnlyThere: in = goes && f->onlyThere; break;
            case MGBackupPageThere: in = f->path && Any(f, places, ^BOOL(MGBackupState s) { return s == MGBackupOdd || s == MGBackupOther; }); break;
            case MGBackupPageDeleted: in = Any(f, places, ^BOOL(MGBackupState s) { return s == MGBackupGone; }); break;
            case MGBackupPageNames: in = Any(f, places, ^BOOL(MGBackupState s) { return s == MGBackupRefused; }); break;
            default: break;
        }
        if (in) [all addObject:f];
    }
    return all;
}
- (MGBackupLine *)lineAt:(NSUInteger)row { return row < _lines.count ? _lines[row] : [MGBackupLine new]; }

- (void)update {
    BOOL other = _look != _keeper.look;
    _look = _keeper.look;
    NSUInteger places = _backup.places.count;
    if (_page >= MGBackupPageCloud + (NSInteger)places) _page = MGBackupPageCopy;
    NSMutableArray *pages = [NSMutableArray array];
    for (NSInteger p = 0; p < MGBackupPageCloud; p++) if (p == MGBackupPageCopy || p == MGBackupPageVersions || p == _page || (p == MGBackupPageLeft ? _look.left + _look.links + _look.closed.count > 0 : [self filesOf:p].count > 0)) [pages addObject:@(p)];
    for (NSUInteger i = 0; i < places; i++) [pages addObject:@(MGBackupPageCloud + i)];
    _shown = pages;
    _pages.count = pages.count;
    _pages.selected = [pages indexOfObject:@(_page)];
    _same.stringValue = _look.same ? [NSString stringWithFormat:L(@"Files without changes: %@"), MGFormatCount(_look.same)] : @"";
    _last.stringValue = _backup.last ? [NSString stringWithFormat:L(@"Last copy: %@"), MGGitWhen(_backup.last.timeIntervalSince1970)] : L(@"not copied yet");
    _tag.text = _backup.paused ? L(@"Paused") : MGBackupWhenName(_backup.when);
    _header.buttons[0].enabled = !_keeper.isLooking && !_keeper.isCopying;
    _header.needsLayout = YES;
    if (other || !_lines.count || _page > MGBackupPageNames) [self makeLines];
    [self showButtons];
    [self showFoot];
    if (_keeper.isCopying && !_timer) { __weak MGBackupWindow *me = self; _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [me showFoot]; }]; }
    else if (!_keeper.isCopying) { [_timer invalidate]; _timer = nil; }
}

- (void)showFoot {
    MGJob *job = _keeper.job;
    _bar.hidden = !_keeper.isLooking && !_keeper.isCopying;
    _stop.hidden = !_keeper.isCopying;
    _bar.fraction = job && job.fraction > 0 ? job.fraction : -1;
    NSUInteger left = job.totalFiles > job.doneFiles ? job.totalFiles - job.doneFiles : 0;
    _foot.stringValue = _keeper.isCopying ? [NSString stringWithFormat:L(@"copying: %@ left"), MGFormatCount(left)] : _keeper.isLooking ? L(@"Comparing with the clouds…") : _keeper.waitsFor ?: L(@"The backup deletes nothing in the clouds.");
}

- (void)makeLines {
    NSMutableArray<MGBackupLine *> *lines = [NSMutableArray array];
    MGBackupLine *(^add)(NSString *, NSString *) = ^(NSString *title, NSString *note) { MGBackupLine *l = [MGBackupLine new]; l->title = title; l->note = note; [lines addObject:l]; return l; };
    MGBackupLine *(^head)(NSString *) = ^(NSString *title) { MGBackupLine *l = add(title, nil); l->isHeading = YES; return l; };
    NSString *empty = nil, *symbol = @"checkmark.circle";
    NSUInteger places = _backup.places.count;
    if (_page <= MGBackupPageNames) {
        for (MGBackupFile *f in [self filesOf:_page]) { MGBackupLine *l = [MGBackupLine new]; l->file = f; [lines addObject:l]; }
        if (_keeper.isLooking && !_look) { empty = L(@"Comparing with the clouds…"); symbol = @"hourglass"; }
        else if (!_look) { empty = L(@"The clouds were not checked."); symbol = @"cloud"; }
        else if (_page == MGBackupPageCopy) {
            empty = _look.away.count == places ? L(@"The folder of this cloud is not there now.") : L(@"Everything is copied.");
            // Only when every cloud has every file.
            for (NSUInteger i = 0; i < places && _look.away.count < places; i++) {
                MGBackupStand s = [_keeper standIn:i];
                if (s == MGBackupStandCopied || s == MGBackupStandSent || (s == MGBackupStandSending && !_keeper.isCopying)) continue;
                NSString *more, *words = [_keeper wordsIn:i more:&more];
                empty = [NSString stringWithFormat:@"%@: %@", _backup.places[i].title, more.length ? more : words];
                symbol = s == MGBackupStandSending ? @"hourglass" : @"pause.circle";
                break;
            }
        }
        else empty = L(@"There is nothing here.");
    } else if (_page == MGBackupPageVersions) {
        for (NSUInteger i = 0; i < places; i++) {
            NSArray<NSString *> *versions = [MGBackupRun versionsIn:_backup.places[i] of:_backup];
            if (!versions.count) continue;
            head(_backup.places[i].title)->place = i;
            for (NSString *v in versions) {
                NSArray<NSNumber *> *size = _measured[[self keyOf:v at:i]];
                MGBackupLine *l = add(MGGitWhen([MGBackupRun dateOf:v].timeIntervalSince1970), size ? [NSString stringWithFormat:@"%@, %@", [NSString stringWithFormat:L(@"files: %@"), MGFormatCount(size[0].unsignedIntegerValue)], MGFormatBytes(size[1].longLongValue)] : @"");
                l->version = v;
                l->place = i;
            }
        }
        empty = L(@"There are no earlier versions yet.");
        symbol = @"clock";
        [self measure:lines];
    } else if (_page == MGBackupPageLeft) {
        if (_look.links) add([NSString stringWithFormat:L(@"Links that are not copied: %@"), MGFormatCount(_look.links)], nil);
        if (_look.closed.count) { head(L(@"Folders that cannot be read")); for (NSString *p in _look.closed) add(p, nil); }
        if (_look.skipped.count) { head(L(@"Left out by the rules")); for (NSString *p in _look.skipped) add(p, nil); }
        if (_look.left > _look.skipped.count) add([NSString stringWithFormat:L(@"The first %@ are shown."), MGFormatCount(_look.skipped.count)], nil);
        empty = L(@"No file is left out.");
    } else {
        NSUInteger i = _page - MGBackupPageCloud;
        MGBackupResult *r = i < _keeper.results.count ? _keeper.results[i] : nil;
        if (r.failed.count) head(L(@"Not copied"));
        for (NSString *key in [r.failed.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) add(key, r.failed[key]);
        NSString *more;
        empty = [_keeper wordsIn:i more:&more];
        symbol = [_keeper standIn:i] == MGBackupStandFailed ? @"exclamationmark.triangle" : [_keeper standIn:i] == MGBackupStandWaits ? @"pause.circle" : @"cloud";
    }
    _lines = lines;
    _list.ticked = _page == MGBackupPageCopy || _page == MGBackupPageDeleted || _page == MGBackupPageOnlyThere || _page == MGBackupPageThere ? _list.ticked ?: [self ticker] : nil;
    _list.count = lines.count;
    [_list say:empty symbol:symbol];
    _columns.needsDisplay = YES;
}
- (void (^)(NSIndexSet *))ticker { __weak MGBackupWindow *me = self; return ^(NSIndexSet *rows) { [me tick:rows]; }; }

- (NSString *)keyOf:(NSString *)version at:(NSUInteger)place { return [NSString stringWithFormat:@"%lu %@", (unsigned long)place, version]; }
/// How large the earlier versions are. Lists of folders are read for it, so it comes later.
- (void)measure:(NSArray<MGBackupLine *> *)lines {
    if (_measuring) return;
    NSMutableArray<MGBackupLine *> *open = [NSMutableArray array];
    for (MGBackupLine *l in lines) if (l->version && !_measured[[self keyOf:l->version at:l->place]]) [open addObject:l];
    if (!open.count) return;
    _measuring = YES;
    MGBackup *b = _backup;
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    __weak MGBackupWindow *me = self;
    MGBackground(^{
        for (MGBackupLine *l in open) @autoreleasepool {
            NSDictionary<NSString *, MGWebSide *> *files = l->place < b.places.count ? [MGBackupRun filesOf:l->version in:b.places[l->place] of:b deep:NO] : nil;
            int64_t bytes = 0;
            for (MGWebSide *s in files.allValues) bytes += s->size;
            found[[NSString stringWithFormat:@"%lu %@", (unsigned long)l->place, l->version]] = @[@(files.count), @(bytes)];
        }
    }, ^{
        MGBackupWindow *w = me;
        if (!w) return;
        w->_measuring = NO;
        [w->_measured addEntriesFromDictionary:found];
        if (w->_page == MGBackupPageVersions) { NSInteger row = w->_list.selected; [w makeLines]; w->_list.selected = row; [w showButtons]; }
    });
}

#pragma mark Ticks

/// What goes without a question is ticked already, everything else is not.
- (BOOL)usually { return _page == MGBackupPageCopy; }
- (BOOL)isTicked:(MGBackupFile *)f { return [_other[@(_page)] containsObject:f->key] != self.usually; }
- (void)set:(MGBackupFile *)f ticked:(BOOL)on {
    NSMutableSet *set = _other[@(_page)] ?: (_other[@(_page)] = [NSMutableSet set]);
    if (on == self.usually) [set removeObject:f->key]; else [set addObject:f->key];
}
- (NSArray<MGBackupFile *> *)tickedFiles { NSMutableArray *all = [NSMutableArray array]; for (MGBackupLine *l in _lines) if (l->file && [self isTicked:l->file]) [all addObject:l->file]; return all; }
- (void)tick:(NSIndexSet *)rows {
    __block BOOL on = NO;
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { MGBackupFile *f = [self lineAt:i]->file; if (f && ![self isTicked:f]) on = YES; }];
    [rows enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { MGBackupFile *f = [self lineAt:i]->file; if (f) [self set:f ticked:on]; }];
    [self redraw];
    [self showButtons];
}
- (void)tickAll { [self tick:[NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, _lines.count)]]; }
- (void)redraw { [_list.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; for (NSView *s in v.subviews) s.needsDisplay = YES; }]; }

- (NSArray<MGBackupLine *> *)selectedLines {
    NSMutableArray *all = [NSMutableArray array];
    [_list.table.selectedRowIndexes enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { MGBackupLine *l = [self lineAt:i]; if (!l->isHeading) [all addObject:l]; }];
    return all;
}

/// Where a file of this page goes when the user agrees.
- (BOOL)takes:(MGBackupFile *)f at:(NSUInteger)i {
    MGBackupState s = f->states[i];
    return _page == MGBackupPageThere ? s == MGBackupOdd || s == MGBackupOther : _page == MGBackupPageDeleted ? s == MGBackupGone : MGBackupGoes(s);
}

- (void)showButtons {
    NSArray<MGBackupLine *> *selected = self.selectedLines;
    BOOL ticks = _list.ticked != nil, busy = _keeper.isCopying || _keeper.isLooking;
    NSArray<MGBackupFile *> *ticked = ticks ? self.tickedFiles : @[];
    NSUInteger all = ticks ? _lines.count : 0, places = _backup.places.count;
    _all.hidden = !all;
    _all.state = !ticked.count ? NSControlStateValueOff : ticked.count == all ? NSControlStateValueOn : NSControlStateValueMixed;
    _chosen.stringValue = all ? [NSString stringWithFormat:L(@"Selected: %@ of %@"), MGFormatCount(ticked.count), MGFormatCount(all)] : [self titleOf:_page];
    void (^set)(MGGitButton *, NSString *, BOOL) = ^(MGGitButton *b, NSString *title, BOOL enabled) {
        b.hidden = !title;
        b.title = b.accessibilityLabel = title ?: @"";
        b.enabled = enabled && !busy;
    };
    NSString *note = nil, *sums = nil, *warn = nil;
    if (_look.alarm && _page == MGBackupPageCopy) warn = _look.alarm;
    else if (_look.missing.count && _page == MGBackupPageCopy) warn = [NSString stringWithFormat:L(@"The folder “%@” cannot be read."), [_look.missing componentsJoinedByString:@"”, “"]];
    else if (_look.foreign.count && _page == MGBackupPageCopy) warn = MGBackupForeignText(_backup.places[_look.foreign.firstIndex]);
    else if (_look.emptied.count && _page == MGBackupPageCopy) warn = [NSString stringWithFormat:L(@"The copy is no longer in %@. Check whether its program is signed in."), _backup.places[_look.emptied.firstIndex].title];
    _first.stressed = _page <= MGBackupPageOnlyThere;
    set(_first, nil, NO); set(_second, nil, NO); set(_third, nil, NO);
    switch (_page) {
        case MGBackupPageCopy: case MGBackupPageOnlyThere: {
            if (!all) break;
            NSMutableArray *each = [NSMutableArray array];
            for (NSUInteger i = 0; i < places; i++) {
                NSUInteger n = 0; int64_t bytes = 0;
                for (MGBackupFile *f in ticked) if ([self takes:f at:i]) { n++; bytes += f->size; }
                if (n) [each addObject:[NSString stringWithFormat:@"%@ ↑ %@ (%@)", _backup.places[i].title, MGFormatCount(n), MGFormatBytes(bytes)]];
                else if ([_look.away containsIndex:i]) [each addObject:[NSString stringWithFormat:@"%@: %@", _backup.places[i].title, L(@"waits")]];
            }
            sums = [each componentsJoinedByString:@"   •   "];
            if (_page == MGBackupPageOnlyThere) { int64_t bytes = 0; for (MGBackupFile *f in ticked) bytes += f->size; note = [NSString stringWithFormat:L(@"Up to %@ will be downloaded from the account."), MGFormatBytes(bytes)]; }
            else note = L(@"Replaced files go to the earlier versions. Nothing is deleted.");
            set(_first, [NSString stringWithFormat:L(@"Copy files: %@"), MGFormatCount(ticked.count)], ticked.count);
            set(_second, L(@"Leave Out…"), selected.count);
            break;
        }
        case MGBackupPageThere:
            if (!all) break;
            note = L(@"Somebody has changed these files in the cloud. The ones from there go to the earlier versions.");
            set(_first, L(@"Replace with Mine"), ticked.count);
            set(_second, L(@"Leave as It Is"), ticked.count);
            set(_third, L(@"Show Differences"), selected.count == 1 && !_backup.isEncrypted);
            break;
        case MGBackupPageDeleted:
            if (!all) break;
            note = [NSString stringWithFormat:@"%@ %@", L(@"They stay in the clouds as long as you want. The program never deletes them by itself."), L(@"They move from the copy to the earlier versions, in every cloud.")];
            set(_first, [NSString stringWithFormat:L(@"Move to earlier versions: %@"), MGFormatCount(ticked.count)], ticked.count);
            break;
        case MGBackupPageNames: {
            NSMutableOrderedSet *whose = [NSMutableOrderedSet orderedSet];
            for (MGBackupLine *l in _lines) for (NSUInteger i = 0; i < places; i++) if (l->file && l->file->states[i] == MGBackupRefused) [whose addObject:_backup.places[i].title];
            if (whose.count) note = [NSString stringWithFormat:L(@"Names that %@ does not take"), [whose.array componentsJoinedByString:@", "]];
            break;
        }
        case MGBackupPageVersions: {
            if (!_lines.count) break;
            note = L(@"They take space in your accounts. They are deleted only when you want it.");
            int64_t old = 0;
            NSUInteger place = selected.count ? selected[0]->place : _lines[0]->place;
            for (MGBackupLine *l in _lines) if (l->version && l->place == place && -[MGBackupRun dateOf:l->version].timeIntervalSinceNow > 30 * 86400) old += _measured[[self keyOf:l->version at:l->place]][1].longLongValue;
            set(_first, L(@"Restore…"), selected.count == 1);
            set(_second, old ? [NSString stringWithFormat:L(@"Free up %@: older than 30 days…"), MGFormatBytes(old)] : nil, YES);
            set(_third, L(@"Show in Finder"), selected.count == 1);
            break;
        }
        case MGBackupPageLeft: set(_first, L(@"Change the List…"), YES); note = L(@"These files are not copied."); break;
        default: {
            NSString *more;
            [_keeper wordsIn:_page - MGBackupPageCloud more:&more];
            note = more;
            set(_first, L(@"Show in Finder"), _backup.places[_page - MGBackupPageCloud].isThere);
            break;
        }
    }
    _warn.stringValue = warn ?: @""; _warn.hidden = !warn;
    _sums.stringValue = sums ?: @""; _sums.hidden = !sums.length;
    _note.stringValue = note ?: @"";
    _note.hidden = !note.length;
}

#pragma mark Doing

- (void)firstPressed {
    switch (_page) {
        case MGBackupPageCopy: case MGBackupPageOnlyThere: case MGBackupPageThere: [self copyTicked]; break;
        case MGBackupPageDeleted: {
            NSArray *files = self.tickedFiles;
            [_other removeObjectForKey:@(_page)];
            [_keeper copy:@[] goes:^BOOL(MGBackupFile *f, NSUInteger i) { return NO; } away:files then:nil];
            break;
        }
        case MGBackupPageVersions: [self restore]; break;
        case MGBackupPageLeft: [self settings]; break;
        default: if (_page >= MGBackupPageCloud) { MGBackupPlace *p = _backup.places[_page - MGBackupPageCloud]; [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:[NSFileManager.defaultManager fileExistsAtPath:p.folder] ? p.folder : p.root]]]; }
    }
}
- (void)secondPressed {
    switch (_page) {
        case MGBackupPageCopy: case MGBackupPageOnlyThere: [self leaveOut:self.selectedLines]; break;
        case MGBackupPageThere: {
            NSArray *files = self.tickedFiles;
            MGBackup *b = _backup;
            [_other removeObjectForKey:@(_page)];
            __weak MGBackupWindow *me = self;
            MGBackground(^{ [MGBackupRun leave:files of:b]; }, ^{ [me check]; });
            break;
        }
        case MGBackupPageVersions: {
            NSArray<MGBackupLine *> *s = self.selectedLines;
            __weak MGBackupWindow *me = self;
            [_app clearVersionsOf:_backup place:s.count ? s[0]->place : _lines[0]->place in:self.window then:^{ MGBackupWindow *w = me; if (w) { [w->_measured removeAllObjects]; [w makeLines]; [w showButtons]; } }];
            break;
        }
        default: break;
    }
}
- (void)thirdPressed {
    NSArray<MGBackupLine *> *s = self.selectedLines;
    if (!s.count) return;
    if (_page == MGBackupPageThere) { [self compare:s[0]->file]; return; }
    if (_page == MGBackupPageVersions) { MGBackupPlace *p = _backup.places[s[0]->place]; [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:[[p.folder stringByAppendingPathComponent:_backup.earlier] stringByAppendingPathComponent:s[0]->version]]]]; }
}
- (void)openChosen {
    NSArray<MGBackupLine *> *s = self.selectedLines;
    if (!s.count) return;
    if (_page == MGBackupPageThere && !_backup.isEncrypted) [self compare:s[0]->file];
    else if (_page == MGBackupPageVersions) [self restore];
}

- (void)compare:(MGBackupFile *)f {
    NSUInteger at = NSNotFound;
    for (NSUInteger i = 0; i < _backup.places.count && at == NSNotFound; i++) if ((f->states[i] == MGBackupOdd || f->states[i] == MGBackupOther) && f->names[i]) at = i;
    if (at == NSNotFound || !f->path) return;
    MGBackupPlace *p = _backup.places[at];
    NSString *here = f->path, *there = [p.folder stringByAppendingPathComponent:f->names[at]], *name = f->key.lastPathComponent;
    __block MGDiff *diff;
    __block NSError *error;
    __weak MGBackupWindow *me = self;
    MGBackground(^{ NSError *e; diff = [MGDiff from:there to:here error:&e]; error = e; }, ^{
        MGBackupWindow *w = me;
        if (!w) return;
        if (diff) [w->_app showDiff:diff from:[NSString stringWithFormat:@"%@ — %@", name, p.title] to:[NSString stringWithFormat:@"%@ — %@", name, L(@"On this computer")] on:w.window];
        else if (error) MGShowError(w.window, error);
        else MGAlert(w.window, name, L(@"The text is the same."));
    });
}

- (void)leaveOut:(NSArray<MGBackupLine *> *)lines {
    if (!lines.count) return;
    NSMutableArray *patterns = [NSMutableArray array], *names = [NSMutableArray array];
    for (MGBackupLine *l in lines) {
        // Signs that mean something in a pattern stand for themselves here.
        NSMutableString *p = [NSMutableString stringWithString:@"/"];
        for (NSUInteger i = 0; i < l->file->key.length; i++) { unichar c = [l->file->key characterAtIndex:i]; if (strchr("*?[]\\", c) && c < 128 && c) [p appendString:@"\\"]; [p appendFormat:@"%C", c]; }
        [patterns addObject:p];
        if (names.count < 8) [names addObject:l->file->key];
    }
    if (lines.count > names.count) [names addObject:@"…"];
    MGBackup *b = _backup;
    __weak MGBackupWindow *me = self;
    MGAsk(self.window, L(@"Never copy these files"), [names componentsJoinedByString:@"\n"], @[L(@"Leave Out"), L(@"Cancel")], NO, ^(NSInteger i) {
        if (i) return;
        b.skipped = [b.skipped arrayByAddingObjectsFromArray:patterns];
        [b save];
        [me check];
    });
}

- (void)copyTicked {
    NSArray<MGBackupFile *> *files = self.tickedFiles;
    MGBackupPage page = _page;
    __weak MGBackupWindow *me = self;
    [_app unlock:_backup in:self.window then:^(BOOL known) { if (known) [me askSecrets:files then:^(NSArray<MGBackupFile *> *some) { [me askAlarm:^{ [me copy:some page:page]; }]; }]; }];
}
/// Files that may hold passwords are asked about once.
- (void)askSecrets:(NSArray<MGBackupFile *> *)files then:(void (^)(NSArray<MGBackupFile *> *))then {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (MGBackupFile *f in files) if (f->secret) [names addObject:f->key.lastPathComponent];
    if (!names.count) { then(files); return; }
    NSString *some = [[names subarrayWithRange:NSMakeRange(0, MIN(names.count, 6))] componentsJoinedByString:@", "];
    if (names.count > 6) some = [some stringByAppendingString:@"…"];
    MGBackup *b = _backup;
    NSArray *buttons = b.isEncrypted ? @[L(@"Copy Them"), L(@"Leave Them Out"), L(@"Cancel")] : @[L(@"Leave Them Out"), L(@"Copy Them"), L(@"Cancel")];
    MGAsk(self.window, [NSString stringWithFormat:L(@"These files may hold passwords: %@."), some], b.isEncrypted ? L(@"In the cloud they will be encrypted.") : L(@"In the cloud everybody who gets into the account could read them."), buttons, NO, ^(NSInteger i) {
        if (i == 2) return;
        BOOL take = (i == 0) == b.isEncrypted;
        b.secrets = take ? MGBackupSecretsCopied : MGBackupSecretsLeftOut;
        [b save];
        for (MGBackupFile *f in files) if (take) f->secret = NO;
        then(take ? files : [files filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(MGBackupFile *f, id x) { return !f->secret; }]]);
    });
}
- (void)askAlarm:(MGBlock)then {
    if (!_look.alarm || _page != MGBackupPageCopy) { then(); return; }
    MGAsk(self.window, L(@"Copy in spite of the warning?"), _look.alarm, @[L(@"Copy"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) then(); });
}
- (void)copy:(NSArray<MGBackupFile *> *)files page:(MGBackupPage)page {
    if (page != _page || _keeper.isCopying) return;
    NSUInteger places = _backup.places.count;
    // Where it is known, the space is asked for before anything begins.
    int64_t need = [MGBackupRun spaceFor:files of:_backup goes:^BOOL(MGBackupFile *f, NSUInteger i) { return i < places && [self takes:f at:i]; }];
    NSString *here = _backup.places.firstObject.root;
    int64_t free = [MGBackupRun freeAt:here], stays = [MGBackupRun reserveAt:here];
    MGBlock go = ^{
        self->_backup.seen = YES;
        self->_backup.halt = nil;
        [self->_backup save];
        [self->_other removeObjectForKey:@(page)];
        [self->_keeper copy:files goes:^BOOL(MGBackupFile *f, NSUInteger i) {
            MGBackupState s = f->states[i];
            return page == MGBackupPageThere ? s == MGBackupOdd || s == MGBackupOther : MGBackupGoes(s);
        } away:nil then:nil];
    };
    if (free < 0 || need <= 0 || need + stays <= free) { go(); return; }   // copies that share their blocks need nothing, not even on a full disk
    MGAsk(self.window, L(@"There is not enough space for it."), [NSString stringWithFormat:L(@"The chosen files need %@. There is %@ free, and %@ has to stay free."), MGFormatBytes(need), MGFormatBytes(free), MGFormatBytes(stays)], @[L(@"Continue"), L(@"Cancel")], YES, ^(NSInteger i) { if (!i) go(); });
}

- (NSMenu *)menuFor:(NSUInteger)row {
    MGBackupLine *l = [self lineAt:row];
    NSMenu *menu = [NSMenu new];
    if (l->file && l->file->path) MGGitItem(menu, L(@"Show in Finder"), @"folder", ^{ [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:l->file->path]]]; });
    if (_page == MGBackupPageCopy || _page == MGBackupPageOnlyThere) MGGitItem(menu, L(@"Leave Out…"), @"line.3.horizontal.decrease", ^{ [self leaveOut:self.selectedLines]; });
    if (_page == MGBackupPageThere) MGGitItem(menu, L(@"Show Differences"), @"plus.forwardslash.minus", _backup.isEncrypted ? nil : ^{ [self compare:l->file]; });
    if (l->version) MGGitItem(menu, L(@"Restore…"), @"arrow.uturn.backward", ^{ [self restore]; });
    return menu.numberOfItems ? menu : nil;
}

#pragma mark Drawing

- (NSString *)titleOf:(NSInteger)page {
    if (page >= MGBackupPageCloud) return page - MGBackupPageCloud < (NSInteger)_backup.places.count ? _backup.places[page - MGBackupPageCloud].title : @"";
    return @[L(@"To Copy"), L(@"Changed There"), L(@"Deleted Here"), L(@"Only in the Cloud"), L(@"Names that cannot be copied"), L(@"Earlier Versions"), L(@"Left out by the rules")][page];
}
- (NSUInteger)countOf:(NSInteger)page { return page <= MGBackupPageNames ? [self filesOf:page].count : page == MGBackupPageLeft ? _look.left + _look.links + _look.closed.count : 0; }
- (NSString *)spokenPage:(NSUInteger)row {
    if (row >= _shown.count) return nil;
    NSInteger p = _shown[row].integerValue;
    NSString *more;
    if (p >= MGBackupPageCloud) return [NSString stringWithFormat:@"%@: %@", [self titleOf:p], [_keeper wordsIn:p - MGBackupPageCloud more:&more]];
    NSUInteger n = [self countOf:p];
    return n ? [NSString stringWithFormat:@"%@, %@", [self titleOf:p], MGFormatCount(n)] : [self titleOf:p];
}
static CGFloat Wide(NSString *text, NSFont *font) { return ceil([text sizeWithAttributes:@{ NSFontAttributeName: font }].width) + 2; }

- (void)drawPage:(NSUInteger)row how:(MGGitRow)how {
    if (row >= _shown.count) return;
    MGTheme *theme = MGTheme.current;
    NSInteger p = _shown[row].integerValue;
    NSRect r = how.frame;
    if (p == MGBackupPageVersions || p == MGBackupPageCloud) {   // the line above it stands outside of the highlight
        CGFloat high = MGTheme.rowHeight + 4;
        [theme.border set]; NSRectFill(NSMakeRect(r.origin.x, r.origin.y + 6, r.size.width, 1));
        r.origin.y = NSMaxY(r) - high;
        r.size.height = high;
    }
    NSString *symbol = p >= MGBackupPageCloud ? @"cloud" : @[@"arrow.up", @"exclamationmark.triangle", @"trash", @"icloud.and.arrow.down", @"character.cursor.ibeam", @"clock", @"line.3.horizontal.decrease"][p];
    MGGitSymbol(symbol, NSMakeRect(r.origin.x, r.origin.y, 20, r.size.height), 12, how.letters ?: theme.accent);
    NSFont *font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightSemibold];
    NSString *end = nil, *more;
    NSColor *tone = theme.dim;
    if (p >= MGBackupPageCloud) { end = [_keeper wordsIn:p - MGBackupPageCloud more:&more]; tone = MGBackupTone([_keeper standIn:p - MGBackupPageCloud]); }
    else if ([self countOf:p]) { end = MGFormatCount([self countOf:p]); tone = p == MGBackupPageCopy ? theme.text : p == MGBackupPageThere || p == MGBackupPageNames ? [theme ink:theme.warn] : theme.dim; }
    CGFloat name = Wide([self titleOf:p], MGTheme.font), room = r.size.width - 28, wide = end ? MIN(Wide(end, font), MAX(room - name - 8, room / 2)) : 0;
    if (end) MGGitCut(end, NSMakeRect(NSMaxX(r) - wide, r.origin.y, wide, r.size.height), font, how.letters ?: tone, NSLineBreakByTruncatingTail);
    MGGitCut([self titleOf:p], NSMakeRect(r.origin.x + 28, r.origin.y, room - wide - (end ? 8 : 0), r.size.height), MGTheme.font, how.letters ?: theme.text, NSLineBreakByTruncatingTail);
}

/// The sign of a state, and its word.
static NSString *Sign(MGBackupState s, NSString **word, NSColor **tone) {
    MGTheme *t = MGTheme.current;
    *tone = t.dim;
    switch (s) {
        case MGBackupSame: *word = L(@"up to date"); *tone = [t ink:t.good]; return @"✓";
        case MGBackupNew: *word = L(@"new|file"); *tone = [t ink:t.info]; return @"↑";
        case MGBackupChanged: *word = L(@"changed"); *tone = [t ink:t.info]; return @"↑";
        case MGBackupMissing: *word = L(@"missing there"); *tone = [t ink:t.info]; return @"↑";
        case MGBackupOdd: *word = L(@"changed there"); *tone = [t ink:t.warn]; return @"!";
        case MGBackupOther: *word = L(@"a different one"); *tone = [t ink:t.warn]; return @"!";
        case MGBackupRefused: *word = L(@"name not accepted"); *tone = [t ink:t.warn]; return @"!";
        case MGBackupGone: *word = L(@"deleted here"); return @"–";
        case MGBackupLeft: *word = L(@"stays as it is"); return @"✓";
        case MGBackupNone: *word = @""; return @"";
    }
    return @"";
}
/// The columns of the clouds have words as long as there is room for them.
- (CGFloat)cloudIn:(CGFloat)width {
    NSUInteger n = _backup.places.count;
    return n && n <= MostWords && width - n * WideCloud - SizeWidth > 230 ? WideCloud : NarrowCloud;
}
- (void)drawColumns:(NSRect)all {
    if (_page > MGBackupPageNames || !_lines.count) return;
    // The rows have the same distance to the edge as the list gives them.
    NSRect row = _list.table.numberOfRows ? [_list.table frameOfCellAtColumn:0 row:0] : all;
    CGFloat right = [_columns convertRect:row fromView:_list.table].origin.x + row.size.width - 10, cloud = [self cloudIn:row.size.width];
    MGTheme *theme = MGTheme.current;
    NSUInteger n = _backup.places.count;
    CGFloat x = right - n * cloud;
    NSFont *font = [NSFont systemFontOfSize:11 weight:NSFontWeightMedium];
    NSString *size = L(@"Size");
    CGFloat wide = MIN(Wide(size, font), SizeWidth - 8);
    MGGitCut(size, NSMakeRect(x - 12 - wide, 0, wide, all.size.height), font, theme.dim, NSLineBreakByTruncatingTail);
    for (NSUInteger i = 0; i < n; i++, x += cloud) {
        if (cloud == WideCloud) MGGitCut(_backup.places[i].title, NSMakeRect(x + 4, 0, cloud - 8, all.size.height), font, theme.dim, NSLineBreakByTruncatingMiddle);
        else MGGitText([_backup.places[i].title substringWithRange:[_backup.places[i].title rangeOfComposedCharacterSequenceAtIndex:0]], NSMakeRect(x + 11, 0, cloud - 11, all.size.height), font, theme.dim);
    }
}
- (NSString *)spokenLine:(NSUInteger)row {
    MGBackupLine *l = [self lineAt:row];
    if (!l->file) return l->note.length ? [NSString stringWithFormat:@"%@, %@", l->title, l->note] : l->title;
    NSMutableArray *all = [NSMutableArray arrayWithObject:l->file->key];
    for (NSUInteger i = 0; i < _backup.places.count; i++) { NSString *word; NSColor *tone; Sign(l->file->states[i], &word, &tone); [all addObject:[NSString stringWithFormat:@"%@: %@", _backup.places[i].title, [_look.away containsIndex:i] ? L(@"waits") : word]]; }
    if (_list.ticked) [all addObject:[self isTicked:l->file] ? L(@"chosen|file") : L(@"not chosen|file")];
    return [all componentsJoinedByString:@"\n"];
}
- (void)drawLine:(NSUInteger)row how:(MGGitRow)how {
    enum { Box = 14 };
    MGBackupLine *l = [self lineAt:row];
    MGTheme *theme = MGTheme.current;
    NSRect r = how.frame;
    if (!l->file) {
        CGFloat wide = l->note.length ? MIN(Wide(l->note, MGTheme.digits), r.size.width * 0.6) : 0;
        if (wide) MGGitCut(l->note, NSMakeRect(NSMaxX(r) - wide - 3, r.origin.y, wide, r.size.height), MGTheme.digits, how.letters ?: _page >= MGBackupPageCloud ? [theme ink:theme.bad] : theme.dim, NSLineBreakByTruncatingTail);
        NSFont *font = l->isHeading ? [NSFont systemFontOfSize:MGTheme.font.pointSize weight:NSFontWeightSemibold] : MGTheme.font;
        CGFloat left = l->isHeading ? 3 : 14;
        MGGitCut(l->title, NSMakeRect(r.origin.x + left, r.origin.y, r.size.width - left - wide - 11, r.size.height), font, how.letters ?: theme.text, NSLineBreakByTruncatingMiddle);
        return;
    }
    MGBackupFile *f = l->file;
    NSUInteger n = _backup.places.count;
    CGFloat cloud = [self cloudIn:r.size.width], x = NSMaxX(r) - n * cloud, left = 3;
    for (NSUInteger i = 0; i < n; i++) {
        NSString *word;
        NSColor *tone;
        BOOL away = [_look.away containsIndex:i];
        NSString *sign = Sign(f->states[i], &word, &tone);
        if (away) { sign = @"…"; word = L(@"waits"); tone = theme.dim; }
        NSRect cell = NSMakeRect(x + i * cloud + 4, r.origin.y, cloud - 8, r.size.height);
        if (cloud == WideCloud) MGGitCut(word.length ? [NSString stringWithFormat:@"%@ %@", sign, word] : sign, cell, MGTheme.digits, how.letters ?: tone, NSLineBreakByTruncatingTail);
        else MGGitText(sign, NSOffsetRect(cell, 7, 0), MGTheme.signs, how.letters ?: tone);
    }
    if (_list.ticked) { MGGitTick(NSMakeRect(r.origin.x + 3, floor(NSMidY(r) - Box / 2), Box, Box), [self isTicked:f], how.letters); left = 27; }
    int64_t bytes = f->size;
    if (!f->path) for (NSUInteger i = 0; i < n; i++) bytes = MAX(bytes, f->thereSize[i]);
    NSString *size = MGFormatBytes(bytes);
    CGFloat wide = Wide(size, MGTheme.digits);
    MGGitText(size, NSMakeRect(x - 12 - wide, r.origin.y, wide, r.size.height), MGTheme.digits, how.letters ?: theme.dim);
    CGFloat room = x - 12 - MAX(wide, SizeWidth - 20) - 10 - r.origin.x - left, name = Wide(f->key.lastPathComponent, MGTheme.font);
    MGGitCut(f->key.lastPathComponent, NSMakeRect(r.origin.x + left, r.origin.y, MIN(name, room), r.size.height), MGTheme.font, how.letters ?: theme.text, NSLineBreakByTruncatingMiddle);
    if (room - name > 40) MGGitCut(f->key.stringByDeletingLastPathComponent, NSMakeRect(r.origin.x + left + name + 7, r.origin.y, room - name - 7, r.size.height), MGTheme.digits, how.letters ? [how.letters colorWithAlphaComponent:0.9] : theme.dim, NSLineBreakByTruncatingMiddle);
}
@end
