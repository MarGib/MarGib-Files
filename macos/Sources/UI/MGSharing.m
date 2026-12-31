#import "MGSharing.h"
#import "MGDirectory.h"
#import "MGFetched.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGPicture.h"
#import "MGServerSpace.h"
#import "MGServerWork.h"
#import "MGVisuals.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <sys/stat.h>

#pragma mark Tile

/// A way to share: the symbol above its name, or beside it.
@interface MGShareTile : MGHoverButton
@property BOOL flat;
@end
@implementation MGShareTile
- (BOOL)acceptsFirstResponder { return self.enabled; }
- (NSFocusRingType)focusRingType { return NSFocusRingTypeNone; }
- (BOOL)becomeFirstResponder { self.needsDisplay = YES; return [super becomeFirstResponder]; }
- (BOOL)resignFirstResponder { self.needsDisplay = YES; return [super resignFirstResponder]; }
- (NSDictionary *)look {
    NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
    p.alignment = self.flat ? NSTextAlignmentNatural : NSTextAlignmentCenter;
    p.lineBreakMode = self.flat ? NSLineBreakByTruncatingTail : NSLineBreakByWordWrapping;
    return @{ NSFontAttributeName: [NSFont systemFontOfSize:self.flat ? 13 : 12], NSForegroundColorAttributeName: self.enabled ? MGTheme.current.text : MGTheme.current.dim, NSParagraphStyleAttributeName: p };
}
- (CGFloat)wordsHigh:(CGFloat)wide { return ceil([self.title boundingRectWithSize:NSMakeSize(wide, 100) options:NSStringDrawingUsesLineFragmentOrigin attributes:self.look].size.height); }
- (void)drawRect:(NSRect)dirty {
    MGTheme *theme = MGTheme.current;
    BOOL lit = self.enabled && (self.pointedAt || self.window.firstResponder == self || self.highlighted);
    NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 0.75, 0.75) xRadius:8 yRadius:8];
    [theme.surface ?: theme.background set];
    [path fill];
    if (lit) { [[theme mix:theme.accent part:self.highlighted ? 0.3 : 0.12] set]; [path fill]; }
    path.lineWidth = lit ? 1.5 : 1;
    [lit ? theme.accent : theme.border set];
    [path stroke];
    NSSize all = self.bounds.size;
    if (self.flat) {
        MGGitSymbolIn(self.image, NSMakeRect(9, 0, 20, all.height), 13);
        CGFloat high = [self wordsHigh:1000];
        [self.title drawInRect:NSMakeRect(34, floor((all.height - high) / 2), all.width - 40, high) withAttributes:self.look];
        return;
    }
    CGFloat high = [self wordsHigh:all.width - 12], top = floor((all.height - 24 - 5 - high) / 2);
    MGGitSymbolIn(self.image, NSMakeRect(0, top, all.width, 24), 18);
    [self.title drawInRect:NSMakeRect(6, top + 29, all.width - 12, high) withAttributes:self.look];
}
static void MGGitSymbolIn(NSImage *image, NSRect frame, CGFloat points) {
    image = [image imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:points weight:NSFontWeightRegular]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[MGTheme.current.accent]]]];
    NSSize s = image.size;
    [image drawInRect:NSMakeRect(floor(NSMidX(frame) - s.width / 2), floor(NSMidY(frame) - s.height / 2), s.width, s.height) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
}
@end

/// Words that can be pressed.
static MGHoverButton *Link(NSString *title, MGBlock run) {
    MGHoverButton *b = [MGHoverButton title:title run:run];
    b.attributedTitle = [[NSAttributedString alloc] initWithString:title attributes:@{ NSForegroundColorAttributeName: MGReadable(MGTheme.current.accent, MGTheme.current.background), NSFontAttributeName: [NSFont systemFontOfSize:12] }];
    return b;
}

#pragma mark Card with all ways

/// Tab goes from the ways to the settings of the copy and back; the arrows go from one way to the next.
@interface MGShareView : MGPopCard
@property NSArray<NSView *> *tiles;
@property (copy) MGBlock left;
@end
@implementation MGShareView
- (BOOL)isFlipped { return YES; }
- (void)turn:(NSInteger)by {
    NSMutableArray<NSView *> *all = [NSMutableArray array];
    for (NSControl *v in self.stops) if (v.enabled && !v.hidden && (![self.tiles containsObject:v] || v == self.tiles[0])) [all addObject:v];
    NSView *now = (NSView *)self.window.firstResponder;
    NSUInteger at = [self.tiles containsObject:now] ? 0 : [all indexOfObject:now];
    [self.window makeFirstResponder:all[at == NSNotFound ? (by > 0 ? 0 : all.count - 1) : (at + all.count + by) % all.count]];
}
- (void)keyDown:(NSEvent *)event {
    unichar key = event.charactersIgnoringModifiers.length ? [event.charactersIgnoringModifiers characterAtIndex:0] : 0;
    NSView *now = (NSView *)self.window.firstResponder;
    NSUInteger at = [self.tiles indexOfObject:now];
    if (key == '\t' || key == 25) { [self turn:key == 25 || event.modifierFlags & NSEventModifierFlagShift ? -1 : 1]; return; }
    if (key == 27) { if (self.left) self.left(); return; }
    BOOL across = key == NSLeftArrowFunctionKey || key == NSRightArrowFunctionKey, down = key == NSUpArrowFunctionKey || key == NSDownArrowFunctionKey;
    if (!across && !down) { [super keyDown:event]; return; }
    if (at == NSNotFound) { if (now == self || down) [self.window makeFirstResponder:self.tiles[key == NSUpArrowFunctionKey ? self.tiles.count - 1 : 0]]; return; }
    if (across) { NSInteger to = (NSInteger)at + (key == NSLeftArrowFunctionKey ? -1 : 1); if (to >= 0 && to < (NSInteger)self.tiles.count) [self.window makeFirstResponder:self.tiles[to]]; return; }
    // The nearest one in the next row
    NSView *best = nil;
    CGFloat least = CGFLOAT_MAX;
    for (NSView *v in self.tiles) {
        CGFloat away = (NSMinY(v.frame) - NSMinY(now.frame)) * (key == NSUpArrowFunctionKey ? -1 : 1), cost = away * 10 + fabs(NSMidX(v.frame) - NSMidX(now.frame));
        if (away > 1 && cost < least) { least = cost; best = v; }
    }
    if (best) [self.window makeFirstResponder:best];
}
@end

@implementation MGSharing {
    void (^_say)(NSString *);
    NSView *_view;
    NSRect _rect;
    NSMutableDictionary<NSNumber *, MGShareWork *> *_works;
    NSMutableDictionary<NSNumber *, void (^)(MGShareWork *)> *_waiting;
    MGBlock _done;
    BOOL _packs, _clean, _small, _over;
    NSUInteger _pictures, _films, _placed;
    MGShareView *_all;
    NSButton *_box;
    NSTextField *_note, *_detail, *_sizeWord;
    NSImageView *_pin;
    NSSegmentedControl *_sizes;
    MGShareTile *_first;
    NSString *_kinds;
    id _closed;
}

static MGSharing *current;
static NSURL *(^programFor)(NSString *);
static void (^opener)(NSString *, NSURL *, NSArray<NSURL *> *);
static NSString *const Original = @"shareOriginal", *const MailKey = @"shareMail";
enum { MostMail = 18 << 20 };

+ (MGSharing *)current { return current; }
+ (NSURL *(^)(NSString *))programFor { return programFor ?: ^(NSString *scheme) { return [NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:[NSURL URLWithString:[scheme stringByAppendingString:@":"]]]; }; }
+ (void)setProgramFor:(NSURL *(^)(NSString *))block { programFor = [block copy]; }
+ (void (^)(NSString *, NSURL *, NSArray<NSURL *> *))open { return opener; }
+ (void)setOpen:(void (^)(NSString *, NSURL *, NSArray<NSURL *> *))block { opener = [block copy]; }
+ (void)sweep { dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [MGShareDesk sweep]; }); }

+ (void)copyPicture:(NSString *)path say:(void (^)(NSString *))say {
    NSPasteboard *board = NSPasteboard.generalPasteboard;
    NSInteger before = board.changeCount;
    __block NSData *picture;
    MGBackground(^{ picture = MGPictureForCopying(path); }, ^{
        if (!picture) { say(L(@"There is no preview for this kind of file.")); return; }
        if (board.changeCount != before) { say(nil); return; }   // something copied in the meantime is newer, and stays
        [board clearContents];
        [board setData:picture forType:NSPasteboardTypePNG];
        say([NSString stringWithFormat:L(@"Copied. Paste with %@"), @"⌘V"]);
    });
}

#pragma mark Bringing the files

+ (void)share:(NSArray<MGItem *> *)items mail:(BOOL)mail at:(NSView *)view rect:(NSRect)rect say:(void (^)(NSString *))say {
    if (current.popover.shown) { [current leave]; return; }
    if (!items.count) return;
    NSWindow *window = view.window;
    void (^start)(NSArray<MGItem *> *, MGBlock) = ^(NSArray<MGItem *> *here, MGBlock done) {
        MGSharing *s = [[self alloc] initWithItems:here window:window];
        s->_say = say;
        s->_view = view;
        s->_rect = rect;
        s->_done = done;
        [current leave];
        current = s;
        if (mail) [s mail]; else [s show];
    };
    NSMutableArray<MGItem *> *phone = [NSMutableArray array], *cloud = [NSMutableArray array];
    BOOL far = NO;
    for (MGItem *it in items) {
        if (it->isRemote && ![MGSpaces canCopy:it.path]) [phone addObject:it]; else if (it->isRemote) far = YES; else if (it->inCloud) [cloud addObject:it];
    }
    if (phone.count) { [self bring:phone of:items window:window say:say then:start]; return; }
    if (far) { [(MGMain *)NSApp.delegate borrow:items then:start]; return; }
    if (!cloud.count) { start(items, nil); return; }
    int64_t size = 0;
    for (MGItem *it in cloud) size += it->size;
    MGAsk(window, cloud.count == 1 ? cloud[0]->name : [NSString stringWithFormat:L(@"%lu items"), cloud.count], [NSString stringWithFormat:L(@"This is only in the cloud and has to be downloaded first: %@."), MGFormatBytes(size)],
          @[L(@"Download and Share"), L(@"Cancel")], NO, ^(NSInteger i) {
        if (i) return;
        say(L(@"Downloading from the cloud…"));
        __block NSError *error;
        MGBackground(^{
            for (MGItem *it in cloud) {
                NSError *e = nil;
                [[[NSFileCoordinator alloc] initWithFilePresenter:nil] coordinateReadingItemAtURL:[NSURL fileURLWithPath:it.path] options:0 error:&e byAccessor:^(NSURL *u) {}];
                if (e) { error = e; return; }
            }
        }, ^{ if (error) MGShowError(window, error); else if (window.visible) start(items, nil); });
    });
}

/// One after the other, as when they are looked at.
+ (void)bring:(NSArray<MGItem *> *)files of:(NSArray<MGItem *> *)items window:(NSWindow *)window say:(void (^)(NSString *))say then:(void (^)(NSArray<MGItem *> *, MGBlock))then {
    enum { Large = 500 << 20 };
    int64_t size = 0;
    BOOL known = YES;
    for (MGItem *it in files) {
        size += it->size;
        known &= [MGFetched.shared known:it] || [[MGSpaces of:it.path] isQuick:it];
        if (it->isFolder || it->size > Large || !it->sizeKnown) { MGAlert(window, it->name, [NSString stringWithFormat:L(@"This file has %@. Copy it to the computer first (F5)."), it.sizeText]); return; }
    }
    if (size > Large) { MGAlert(window, [NSString stringWithFormat:L(@"%lu items"), files.count], [NSString stringWithFormat:L(@"This file has %@. Copy it to the computer first (F5)."), MGFormatBytes(size)]); return; }
    NSMutableArray<MGItem *> *here = [items mutableCopy];
    __block void (^next)(NSUInteger);
    void (^step)(NSUInteger) = ^(NSUInteger i) {
        if (i == files.count) { next = nil; then(here, nil); return; }
        [MGFetched.shared bring:files[i] asked:YES then:^(NSString *path, NSError *error) {
            MGItem *it = path ? [MGItem itemAtPath:path] : nil;
            if (!it) { next = nil; if (error) MGShowError(window, error); return; }
            here[[items indexOfObjectIdenticalTo:files[i]]] = it;
            if (next) next(i + 1);
        }];
    };
    next = step;
    MGBlock go = ^{ if (!known) say(L(@"Fetching from the phone…")); step(0); };
    if (known || files.count == 1) { go(); return; }
    MGAsk(window, [NSString stringWithFormat:L(@"%lu items"), files.count], [NSString stringWithFormat:L(@"This has to be fetched from the phone first: %@."), MGFormatBytes(size)], @[L(@"Fetch"), L(@"Cancel")], NO, ^(NSInteger i) { if (!i) go(); else next = nil; });
}

#pragma mark Copies

- (instancetype)initWithItems:(NSArray<MGItem *> *)items window:(NSWindow *)window {
    NSArray<NSString *> *paths = [items valueForKey:@"path"];
    if (!(self = [super init])) return nil;
    _paths = paths;
    _window = window;
    _works = [NSMutableDictionary dictionary];
    _waiting = [NSMutableDictionary dictionary];
    _clean = YES;
    _small = ![NSUserDefaults.standardUserDefaults boolForKey:Original];
    _packs = paths.count > MGShareMost;
    NSMutableOrderedSet *kinds = [NSMutableOrderedSet orderedSet];
    for (MGItem *it in items) {   // what the list knows, without asking the disk
        NSString *p = it.path;
        MGShareKind kind = it->isFolder ? MGShareFolder : MGShareKindNamed(p);
        if (kind == MGShareFolder) _packs = YES;
        if (kind == MGShareFilm) _films++;
        if (kind != MGSharePicture) continue;
        _pictures++;
        NSString *end = p.pathExtension.uppercaseString;
        if (![@[@"JPG", @"JPEG", @"JPE", @"PNG", @"GIF", @"WEBP"] containsObject:end]) [kinds addObject:end];
    }
    if (kinds.count && !_packs) _kinds = [kinds.array componentsJoinedByString:@", "];
    return self;
}
- (void)dealloc { MGBlock done = _done; if (done) MGBackground(done, nil); }

- (NSNumber *)keyFor:(BOOL)small { return @((_clean ? 2 : 0) + (small && _pictures ? 1 : 0)); }

/// Starts these copies when nobody has, and tells when they are there.
- (void)make:(BOOL)small then:(void (^)(MGShareWork *))then {
    NSNumber *key = [self keyFor:small];
    MGShareWork *work = _works[key];
    if (work.isDone) { then(work); return; }
    void (^before)(MGShareWork *) = _waiting[key];
    _waiting[key] = before ? ^(MGShareWork *w) { before(w); then(w); } : then;
    if (work) return;
    work = [[MGShareWork alloc] initWithPaths:_paths clean:_clean small:key.intValue & 1];
    work.packs = _packs;
    _works[key] = work;
    [work start:^(MGShareWork *w) {
        void (^waiting)(MGShareWork *) = self->_waiting[key];
        [self->_waiting removeObjectForKey:key];
        if (waiting) waiting(w);
    }];
}
/// Nothing stays of what is not used.
- (void)forgetAllBut:(MGShareWork *)used {
    for (NSNumber *key in _works.allKeys) if (_works[key] != used) { [_works[key] cancel]; [_works removeObjectForKey:key]; [_waiting removeObjectForKey:key]; }
}
- (void)leave {
    if (_over) return;
    _over = YES;
    [self closePopover];
    [self forgetAllBut:nil];
    if (current == self) current = nil;
}
- (void)closePopover {
    if (_closed) [NSNotificationCenter.defaultCenter removeObserver:_closed];
    _closed = nil;
    [_popover close];
    _popover = nil;
}

/// `act` gets the files when they are ready. Until then the card in the corner says how far it is.
- (void)take:(void (^)(MGShareWork *work, NSArray<NSURL *> *files))act {
    [self closePopover];
    __block BOOL there = NO;
    BOOL small = _small;
    NSString *name = [self title];
    [self make:small then:^(MGShareWork *w) {
        there = YES;
        if (self->_over) return;
        MGBlock go = ^{
            NSMutableArray<NSURL *> *files = [NSMutableArray array];
            for (NSString *f in w.files) [files addObject:[NSURL fileURLWithPath:f]];
            [self forgetAllBut:w];
            act(w, files);
        };
        if (!w.error && !w.failed.count) { go(); return; }
        [MGShareCard close];
        if (w.error) { MGShowError(self->_window, w.error); [self leave]; return; }
        if (w.packs) {
            NSUInteger most = 8;
            NSString *names = [[w.failed subarrayWithRange:NSMakeRange(0, MIN(most, w.failed.count))] componentsJoinedByString:@"\n"];
            MGAsk(self->_window, L(@"Not everything could be packed"), w.failed.count > most ? [names stringByAppendingString:@"\n…"] : names, @[L(@"Continue"), L(@"Cancel")], NO, ^(NSInteger i) { if (i) [self leave]; else go(); });
            return;
        }
        NSString *first = [NSString stringWithFormat:L(@"Could not remove the data from %@"), w.failed.count > 3 ? [[[w.failed subarrayWithRange:NSMakeRange(0, 3)] componentsJoinedByString:@", "] stringByAppendingString:@"…"] : [w.failed componentsJoinedByString:@", "]];
        NSString *why = L(@"The file may be damaged. It is not shared as it is.");
        if (!w.files.count) { MGAlert(self->_window, first, why); [self leave]; return; }
        MGAsk(self->_window, first, why, @[L(@"Skip"), L(@"Cancel")], NO, ^(NSInteger i) { if (i) [self leave]; else go(); });
    }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (there || self->_over) return;
        [MGShareCard prepare:self->_works[[self keyFor:small]] name:name on:self->_window.screen cancelled:^{ [self leave]; }];
    });
}
- (void)finish { _over = YES; if (current == self) current = nil; }

#pragma mark Ways

+ (void)give:(NSString *)how to:(NSURL *)target files:(NSArray<NSURL *> *)files window:(NSWindow *)window {
    if (opener) { opener(how, target, files); return; }
    void (^failed)(NSRunningApplication *, NSError *) = ^(NSRunningApplication *app, NSError *error) { if (error) dispatch_async(dispatch_get_main_queue(), ^{ MGShowError(window, error); }); };
    NSWorkspace *w = NSWorkspace.sharedWorkspace;
    NSWorkspaceOpenConfiguration *plain = [NSWorkspaceOpenConfiguration configuration];
    if ([how isEqualToString:@"page"]) [w openURL:target configuration:plain completionHandler:failed];
    else if ([how isEqualToString:@"program"]) [w openApplicationAtURL:target configuration:plain completionHandler:failed];
    else if ([how isEqualToString:@"files"]) [w openURLs:files withApplicationAtURL:target configuration:plain completionHandler:failed];
    else if ([how isEqualToString:@"mail"]) [[NSSharingService sharingServiceNamed:NSSharingServiceNameComposeEmail] performWithItems:files];
}

- (void)copyFiles {
    void (^say)(NSString *) = _say;
    [self take:^(MGShareWork *w, NSArray<NSURL *> *files) {
        [MGShareCard close];
        [NSPasteboard.generalPasteboard clearContents];
        if ([NSPasteboard.generalPasteboard writeObjects:files]) say([NSString stringWithFormat:L(@"Copied. Paste with %@"), @"⌘V"]);
        [self finish];
    }];
}
- (void)bluetooth:(NSURL *)program {
    [self take:^(MGShareWork *w, NSArray<NSURL *> *files) { [MGShareCard close]; [MGSharing give:@"files" to:program files:files window:self->_window]; [self finish]; }];
}
- (void)system {
    NSView *view = _view;
    NSRect rect = _rect;
    [self take:^(MGShareWork *w, NSArray<NSURL *> *files) {
        [MGShareCard close];
        [self finish];
        if (opener) { opener(@"system", nil, files); return; }
        [[[NSSharingServicePicker alloc] initWithItems:files] showRelativeToRect:rect ofView:view preferredEdge:self.edge];
    }];
}
- (void)mail {
    [self take:^(MGShareWork *w, NSArray<NSURL *> *files) {
        MGBlock go = ^{
            if (MGMailTakesFiles()) { [MGShareCard close]; [MGSharing give:@"mail" to:nil files:files window:self->_window]; [self finish]; return; }
            if (MGShareMail()) { [self hand:w files:files to:MGShareMail()]; return; }
            [MGShareCard close];
            MGAskMail(self->_window, ^{ if (MGShareMail()) [self hand:w files:files to:MGShareMail()]; else [self leave]; });
        };
        if (w.size <= MostMail) { go(); return; }
        [MGShareCard close];
        BOOL smaller = self->_pictures && !self->_small && !self->_packs;
        NSArray *buttons = smaller ? @[L(@"Make Smaller"), L(@"Continue Anyway"), L(@"Cancel")] : @[L(@"Continue Anyway"), L(@"Cancel")];
        MGAsk(self->_window, L(@"This message may not arrive"), [NSString stringWithFormat:L(@"The files have %@. Mailboxes usually take up to 25 MB, and an attachment grows by a third on its way."), MGFormatBytes(w.size)], buttons, NO, ^(NSInteger i) {
            if (i == (NSInteger)buttons.count - 1) [self leave];
            else if (smaller && !i) { self->_small = YES; [self mail]; }
            else go();
        });
    }];
}

- (void)chose:(MGSharePlace *)place {
    MGSharePlace.last = place;
    [self take:^(MGShareWork *w, NSArray<NSURL *> *files) { [self hand:w files:files to:place]; }];
}
/// First the clipboard, then the card, then the page: whoever pastes at once pastes the right thing.
- (void)hand:(MGShareWork *)w files:(NSArray<NSURL *> *)files to:(MGSharePlace *)place {
    [NSPasteboard.generalPasteboard clearContents];
    if (![NSPasteboard.generalPasteboard writeObjects:files]) { [MGShareCard close]; [self leave]; return; }
    BOOL warns = _placed && (!w.clean || _packs || _pictures < _placed);
    NSString *note = warns ? L(@"The copy contains the place where it was taken") : w.clean && _pictures && !_packs ? L(@"Copy without place and camera data") : nil;
    [MGShareCard ready:w.files place:place.name note:note warns:warns on:_window.screen];
    NSURL *program = place.program ? [NSURL fileURLWithPath:place.program] : place.scheme ? MGSharing.programFor(place.scheme) : nil;
    [MGSharing give:program ? @"program" : @"page" to:program ?: place.page files:nil window:_window];
    [self finish];
}

#pragma mark Card

- (NSString *)title { return _paths.count == 1 ? _paths[0].lastPathComponent : [NSString stringWithFormat:L(@"%lu items"), _paths.count]; }

/// Above a button at the edge of a window, below the row of a file.
- (NSRectEdge)edge { return [_view isKindOfClass:NSButton.class] == _view.isFlipped ? NSRectEdgeMinY : NSRectEdgeMaxY; }

- (void)show {
    [self build];
    NSViewController *controller = [NSViewController new];
    controller.view = _all;
    _popover = [NSPopover new];
    _popover.behavior = NSPopoverBehaviorTransient;
    _popover.animates = MGMotion();
    _popover.appearance = MGTheme.current.appearance;
    _popover.contentViewController = controller;
    _popover.contentSize = _all.frame.size;
    __weak MGSharing *me = self;
    _closed = [NSNotificationCenter.defaultCenter addObserverForName:NSPopoverWillCloseNotification object:_popover queue:nil usingBlock:^(NSNotification *n) { [me leave]; }];
    [_popover showRelativeToRect:_rect ofView:_view preferredEdge:self.edge];
    [_all.window makeFirstResponder:_all];
    [self count];
    NSArray<NSString *> *paths = _paths;
    __block NSUInteger placed = 0;
    __block int64_t size = 0;
    MGBackground(^{
        for (NSString *p in paths) {
            MGItem *it = [MGItem itemAtPath:p];
            size += it->isFolder ? [MGDirectory measure:p cancelled:nil] : it->size;
            placed += MGTellsPlace(p);
        }
    }, ^{ MGSharing *s = me; if (s) { s->_placed = placed; s->_all.toolTip = nil; [s tell:size]; } });
}

- (void)tell:(int64_t)size {
    NSMutableArray *words = [NSMutableArray arrayWithObject:MGFormatBytes(size)];
    if (_packs) [words addObject:L(@"becomes a ZIP archive")]; else if (_kinds) [words addObject:[NSString stringWithFormat:L(@"%@ will become JPEG"), _kinds]];
    _detail.stringValue = [words componentsJoinedByString:@" · "];
    _detail.toolTip = _detail.stringValue;
    [self tellPlace];
}
- (void)tellPlace {
    NSUInteger all = _pictures + _films;
    NSString *text;
    if (_packs) text = L(@"The archive contains the files as they are, also with the places where photos were taken");
    else if (!all) text = L(@"A document may contain the name of its author");
    else if (!_pictures) text = _placed ? L(@"This film records where it was taken") : L(@"The program does not remove the place from films");
    else if (_films && _placed) text = L(@"The program does not remove the place from films");
    else if (!_placed) text = L(@"No place is recorded here");
    else text = all == 1 ? L(@"This photo records where it was taken") : [NSString stringWithFormat:L(@"The place is recorded in %@ of %@ photos"), MGFormatCount(_placed), MGFormatCount(all)];
    BOOL stays = _placed && (!_clean || !_pictures || _films || _packs);
    _note.stringValue = text;
    _note.textColor = stays ? [MGTheme.current ink:MGTheme.current.warn] : MGTheme.current.dim;
    _pin.contentTintColor = _note.textColor;
    _pin.image = MGSymbol(_placed ? @"mappin.and.ellipse" : _packs || !all ? @"info.circle" : @"mappin.slash", nil);
}

/// The sizes beside the two choices, the chosen one first.
- (void)count {
    if (!_pictures || _packs) { if (!_packs) [self make:NO then:^(MGShareWork *w) {}]; return; }
    __weak MGSharing *me = self;
    [self tellSizes];
    BOOL first = _small, clean = _clean;
    [self make:first then:^(MGShareWork *w) {
        [me tellSizes];
        MGSharing *s = me;
        if (s && !s->_over && s->_popover && s->_clean == clean) [s make:!first then:^(MGShareWork *other) { [me tellSizes]; }];
    }];
}
- (void)tellSizes {
    for (int i = 0; i < 2; i++) {
        MGShareWork *w = _works[[self keyFor:!i]];
        NSString *size = w.isDone ? MGFormatBytes(w.size) : L(@"counting…");
        [_sizes setLabel:[NSString stringWithFormat:i ? L(@"Original, %@") : L(@"To send, %@"), size] forSegment:i];
    }
}

- (void)build {
    enum { Side = 16, Gap = 8 };
    MGTheme *theme = MGTheme.current;
    __weak MGSharing *me = self;
    MGShareView *all = [MGShareView new];
    _all = all;
    all.left = ^{ [me leave]; };
    NSMutableArray<NSView *> *tiles = [NSMutableArray array], *stops = [NSMutableArray array];
    MGShareTile *(^tile)(NSString *, NSString *, BOOL, MGBlock) = ^(NSString *title, NSString *symbol, BOOL flat, MGBlock run) {
        MGShareTile *t = [MGShareTile title:title run:run];
        t.flat = flat;
        t.accessibilityLabel = title;
        t.image = MGSymbol(symbol, nil);
        [tiles addObject:t];
        [all addSubview:t];
        return t;
    };

    // How wide it has to be is said by the longest line of settings.
    BOOL settings = _pictures && !_packs;
    NSDictionary *small = @{ NSFontAttributeName: [NSFont systemFontOfSize:13] };
    NSString *widest = [L(@"counting…") sizeWithAttributes:small].width > [@"888.8 MB" sizeWithAttributes:small].width ? L(@"counting…") : @"888.8 MB";
    _sizes = [NSSegmentedControl segmentedControlWithLabels:@[[NSString stringWithFormat:L(@"To send, %@"), widest], [NSString stringWithFormat:L(@"Original, %@"), widest]] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(sized:)];
    _sizes.selectedSegment = _small ? 0 : 1;
    _sizeWord = MGLabel(L(@"Size"), theme.text);
    _sizes.accessibilityLabel = L(@"Size");
    CGFloat need = ceil(_sizes.fittingSize.width), word = ceil(_sizeWord.intrinsicContentSize.width) + 6;
    CGFloat w = MAX(400, need + word + Gap), y = 14;

    MGShareFace *face = [MGShareFace files:_paths size:NSMakeSize(64, 44)];
    face.frame = NSMakeRect(Side, y, 64, 44);
    NSTextField *name = MGLabel(self.title, theme.text);
    name.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    name.frame = NSMakeRect(Side + 74, y + 3, w - 74, 20);
    _detail = MGLabel(_packs ? L(@"becomes a ZIP archive") : @"", theme.dim);
    _detail.frame = NSMakeRect(Side + 74, y + 24, w - 74, 17);
    for (NSView *v in @[face, name, _detail]) [all addSubview:v];
    y += 44 + 14;

    NSURL *bluetooth = MGBluetooth();
    [tile(L(@"Copy"), @"doc.on.doc", NO, ^{ [me copyFiles]; }) setToolTip:nil];
    tile(L(@"E-mail"), @"envelope", NO, ^{ [me mail]; });
    if (bluetooth) tile(L(@"Bluetooth"), @"dot.radiowaves.left.and.right", NO, ^{ [me bluetooth:bluetooth]; });
    tile(L(@"macOS Sharing"), @"square.and.arrow.up", NO, ^{ [me system]; });
    CGFloat wide = floor((w - Gap * (tiles.count - 1)) / tiles.count), high = 0;
    for (MGShareTile *t in tiles) high = MAX(high, 29 + [t wordsHigh:wide - 12] + 22);
    for (NSUInteger i = 0; i < tiles.count; i++) tiles[i].frame = NSMakeRect(Side + i * (wide + Gap), y, wide, high);
    y += high + 14;

    NSArray<MGSharePlace *> *places = MGSharePlace.chosen;
    NSTextField *mine = MGLabel(L(@"My Places"), theme.dim);
    mine.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    mine.frame = NSMakeRect(Side - 2, y, w, 16);
    [all addSubview:mine];
    y += 22;
    wide = floor((w - 2 * Gap) / 3);
    for (NSUInteger i = 0; i < places.count; i++) {
        MGSharePlace *p = places[i];
        MGShareTile *t = tile(p.name, MGShareSymbol(p), YES, ^{ [me chose:p]; });
        t.frame = NSMakeRect(Side + i % 3 * (wide + Gap), y + i / 3 * (36 + Gap), wide, 36);
        t.enabled = ![MGShareOpens(p) isEqualToString:L(@"not installed")];
        t.toolTip = [NSString stringWithFormat:@"%@, %@", p.name, MGShareOpens(p)];
        t.accessibilityLabel = [NSString stringWithFormat:@"%@, %@, %@", p.name, MGShareOpens(p), [NSString stringWithFormat:L(@"%@ of %@"), MGFormatCount(i + 1), MGFormatCount(places.count)]];
    }
    y += (places.count + 2) / 3 * (36 + Gap);
    [stops addObjectsFromArray:tiles];
    all.tiles = tiles;

    MGHoverButton *more = Link(L(@"More Places…"), ^{ [me morePlaces]; });
    CGFloat end = ceil(more.fittingSize.width) + 8;
    more.frame = NSMakeRect(Side + w - end, y, end, 24);
    MGSharePlace *last = MGSharePlace.last;
    if (last) {
        MGHoverButton *b = Link([NSString stringWithFormat:L(@"Last: %@"), last.name], ^{ [me chose:last]; });
        b.frame = NSMakeRect(Side - 4, y, MIN(ceil(b.fittingSize.width) + 8, w - end - Gap), 24);
        b.lineBreakMode = NSLineBreakByTruncatingTail;
        b.toolTip = [NSString stringWithFormat:@"%@, %@", last.name, MGShareOpens(last)];
        [all addSubview:b];
        [stops addObject:b];
    }
    [all addSubview:more];
    [stops addObject:more];
    y += 24 + 10;
    MGPlate *line = [MGPlate color:theme.border radius:0];
    line.frame = NSMakeRect(Side, y, w, 1);
    [all addSubview:line];
    y += 12;

    BOOL cleans = settings || (_films && !_packs);
    CGFloat in = 0;
    if (cleans) {
        _box = MGCheckbox(L(@"Remove place and camera data"), settings);
        _box.target = self;
        _box.action = @selector(cleaned:);
        _box.enabled = settings;
        _box.frame = NSMakeRect(Side, y, MIN(w, ceil(_box.fittingSize.width) + 4), 20);
        [all addSubview:_box];
        [stops addObject:_box];
        y += 22;
        in = 20;
    }
    _pin = [NSImageView new];
    _note = MGNote(@"");
    _note.font = [NSFont systemFontOfSize:12];
    [self tellPlace];
    // Room for the longest thing that can stand here
    CGFloat least = 0, room = w - in - 20;
    for (NSString *s in !cleans ? @[_note.stringValue] : settings && !_films ? @[L(@"This photo records where it was taken"), [NSString stringWithFormat:L(@"The place is recorded in %@ of %@ photos"), @"30", @"30"], L(@"No place is recorded here")] : @[L(@"This film records where it was taken"), L(@"The program does not remove the place from films"), L(@"No place is recorded here")])
        least = MAX(least, ceil([s boundingRectWithSize:NSMakeSize(room - 6, 200) options:NSStringDrawingUsesLineFragmentOrigin attributes:@{ NSFontAttributeName: _note.font }].size.height));
    _pin.frame = NSMakeRect(Side + in, y, 16, 16);
    _note.frame = NSMakeRect(Side + in + 20, y, room, least + 2);
    _note.preferredMaxLayoutWidth = room;
    [all addSubview:_pin];
    [all addSubview:_note];
    y += least + 2;
    if (settings) {
        y += 10;
        _sizeWord.frame = NSMakeRect(Side - 2, y + 3, word, 18);
        _sizes.frame = NSMakeRect(Side + w - need, y, need, 24);
        [all addSubview:_sizeWord];
        [all addSubview:_sizes];
        [stops addObject:_sizes];
        y += 24;
    }
    all.stops = stops;
    all.frame = NSMakeRect(0, 0, w + 2 * Side, y + 16);
}

static NSURL *MGBluetooth(void) { return [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.BluetoothFileExchange"]; }

- (void)cleaned:(NSButton *)box {
    _clean = box.state == NSControlStateValueOn;
    [self tellPlace];
    [self count];
}
- (void)sized:(NSSegmentedControl *)c {
    _small = !c.selectedSegment;
    [NSUserDefaults.standardUserDefaults setBool:!_small forKey:Original];
}
- (void)morePlaces {
    [self closePopover];
    [MGSharePlaces show:_window chosen:^(MGSharePlace *place) { if (place) [self chose:place]; else [self leave]; }];
}
@end

#pragma mark Places

NSString *MGShareOpens(MGSharePlace *place) {
    if (place.program) return [MGFileOps exists:place.program] ? L(@"program") : L(@"not installed");
    if (place.scheme && MGSharing.programFor(place.scheme)) return L(@"program");
    return place.page ? L(@"page") : L(@"not installed");
}
NSString *MGShareSymbol(MGSharePlace *place) { return place.group == MGShareTalk ? @"bubble.left" : place.group == MGShareNotes ? @"note.text" : place.program ? @"app" : @"globe"; }

BOOL MGMailTakesFiles(void) {
    NSURL *mail = MGSharing.programFor(@"mailto");
    return mail && [[NSBundle bundleWithURL:mail].bundleIdentifier isEqualToString:@"com.apple.mail"];   // others lose the attachment
}
MGSharePlace *MGShareMail(void) {
    NSDictionary *saved = [NSUserDefaults.standardUserDefaults dictionaryForKey:MailKey];
    if ([saved[@"name"] isKindOfClass:NSString.class] && [saved[@"address"] isKindOfClass:NSString.class]) return [MGSharePlace once:saved[@"name"] address:saved[@"address"]];
    // A program that is not a browser has already been chosen in macOS.
    NSURL *mail = MGSharing.programFor(@"mailto"), *web = MGSharing.programFor(@"https");
    if (!mail || [mail.path isEqualToString:web.path]) return nil;
    return [MGSharePlace once:[NSFileManager.defaultManager displayNameAtPath:mail.path].stringByDeletingPathExtension address:mail.path];
}
void MGAskMail(NSWindow *parent, MGBlock then) {
    static NSString *const Gmail = @"https://mail.google.com/mail/?view=cm&fs=1", *const Outlook = @"https://outlook.live.com/mail/0/deeplink/compose";
    void (^keep)(NSString *, NSString *) = ^(NSString *name, NSString *address) {
        if (address) [NSUserDefaults.standardUserDefaults setObject:@{ @"name": name, @"address": address } forKey:MailKey];
        then();
    };
    MGAsk(parent, L(@"What do you use for e-mail?"), L(@"The choice is remembered and can be changed under “More Places…”."), @[@"Gmail", @"Outlook.com", L(@"Other…"), L(@"Cancel")], NO, ^(NSInteger i) {
        if (i == 0) keep(@"Gmail", Gmail);
        else if (i == 1) keep(@"Outlook.com", Outlook);
        else if (i == 2) [MGSharePlaces add:parent title:L(@"What do you use for e-mail?") name:L(@"E-mail") then:keep];
        else then();
    });
}
