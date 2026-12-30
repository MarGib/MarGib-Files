#import "MGPhoneWindow.h"
#import "MGDirectory.h"
#import "MGIcons.h"
#import "MGLocalization.h"
#import "MGPhone.h"
#import "MGPhoneSpace.h"
#import "MGPhotoFolder.h"
#import "MGPhotoTable.h"
#import "MGLook.h"
#import "MGMain.h"
#import "MGSpace.h"
#import "MGPlan.h"
#import "MGVisuals.h"

enum { Width = 720, Least = 420, Tallest = 740, Inset = 20, MostFolders = 8 };
static NSString *const Settings = @"phones";
static const time_t Day = 86400;

typedef NS_ENUM(NSInteger, Period) { AllDates, LastDays, ThisYear, OldDates, Between };   // or the number of a year

static NSString *Files(MGAmount a) { return [NSString stringWithFormat:L(@"files: %@, %@"), MGFormatCount(a.files), MGFormatBytes(a.bytes)]; }

static NSTextField *Wrapped(NSString *text, CGFloat size, NSFontWeight weight, NSColor *color) {
    NSTextField *f = MGNote(text);
    f.font = [NSFont systemFontOfSize:size weight:weight];
    f.textColor = color;
    return f;
}

static NSStackView *Texts(NSString *title, NSString *text) {
    NSStackView *all = MGColumn(@[Wrapped(title, 13, NSFontWeightSemibold, NSColor.labelColor)]);
    if (text.length) [all addArrangedSubview:Wrapped(text, 11.5, NSFontWeightRegular, MGTheme.quiet)];
    for (NSView *v in all.arrangedSubviews) {
        [v.widthAnchor constraintEqualToAnchor:all.widthAnchor].active = YES;
        [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    }
    [all setHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    all.spacing = 3;
    return all;
}

static NSBox *Plate(NSView *inside, NSColor *fill, NSColor *line, CGFloat inset) {
    NSBox *box = [NSBox new];
    box.boxType = NSBoxCustom;
    box.cornerRadius = 10;
    box.borderColor = line;
    box.fillColor = fill;
    box.contentViewMargins = NSZeroSize;
    inside.translatesAutoresizingMaskIntoConstraints = NO;
    [box.contentView addSubview:inside];
    [NSLayoutConstraint activateConstraints:@[
        [inside.leadingAnchor constraintEqualToAnchor:box.leadingAnchor constant:12], [inside.trailingAnchor constraintEqualToAnchor:box.trailingAnchor constant:-12],
        [inside.topAnchor constraintEqualToAnchor:box.topAnchor constant:inset], [inside.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-inset]]];
    return box;
}

static NSImageView *Sign(NSString *symbol, NSColor *color, CGFloat size) {
    NSImageView *v = [NSImageView imageViewWithImage:MGSymbol(symbol, nil)];
    v.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:size weight:NSFontWeightMedium];
    v.contentTintColor = color;
    [v setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [v.widthAnchor constraintEqualToConstant:24].active = YES;
    return v;
}

/// A coloured field with a symbol, a sentence and an explanation.
static NSView *Notice(NSColor *color, NSString *symbol, NSString *title, NSString *text, NSButton *button) {
    NSMutableArray *views = [NSMutableArray arrayWithObjects:Sign(symbol, color, 17), Texts(title, text), nil];
    if (button) [views addObject:button];
    NSStackView *row = MGRow(views);
    row.spacing = 10;
    row.identifier = @"notice";
    return Plate(row, MGFade(color, 0.1), MGFade(color, 0.35), 10);
}

/// A step of the way: 1 is done, 0 under way, -1 still to come.
static NSView *Step(int state, NSString *title, NSString *text) {
    MGTheme *theme = MGTheme.current;
    NSStackView *row = MGRow(@[Sign(state > 0 ? @"checkmark.circle.fill" : state ? @"circle.dashed" : @"circle.inset.filled", state > 0 ? theme.good : state ? theme.dim : theme.accent, 17), Texts(title, text)]);
    row.alignment = NSLayoutAttributeTop;
    row.spacing = 10;
    return row;
}

/// Rows with a line between them, in one plate.
static NSView *Rows(NSArray<NSView *> *rows) {
    NSMutableArray *all = [NSMutableArray array];
    for (NSView *row in rows) {
        if (all.count) { NSBox *line = [NSBox new]; line.boxType = NSBoxSeparator; [all addObject:line]; }
        [all addObject:row];
    }
    NSStackView *column = MGColumn(all);
    column.spacing = 8;
    for (NSView *v in all) [v.widthAnchor constraintEqualToAnchor:column.widthAnchor].active = YES;
    return Plate(column, MGFade(NSColor.labelColor, 0.04), NSColor.separatorColor, 10);
}

static NSStackView *Headed(NSString *title, NSView *view) {
    NSTextField *heading = MGLabel(title, MGTheme.quiet);
    heading.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightSemibold];
    NSStackView *all = MGColumn(@[heading, view]);
    all.spacing = 6;
    [view.widthAnchor constraintEqualToAnchor:all.widthAnchor].active = YES;
    return all;
}

/// "Photos › From phone › Pixel 9", beginning at the disk or in the home folder.
static NSString *PlaceText(NSString *path) {
    NSArray<NSString *> *parts = path.stringByAbbreviatingWithTildeInPath.pathComponents;
    NSUInteger skip = [parts.firstObject isEqualToString:@"~"] ? 1 : parts.count > 2 && [parts[1] isEqualToString:@"Volumes"] ? 2 : 1;
    if (parts.count <= skip) return MGDisplayName(path);
    return [[parts subarrayWithRange:NSMakeRange(skip, parts.count - skip)] componentsJoinedByString:@" › "];
}

@implementation MGOtherDisk
@end

@interface MGPhonePanel : NSWindow
@end
@implementation MGPhonePanel
- (void)closeTab:(id)sender { [self performClose:sender]; }
- (void)cancelOperation:(id)sender { [self performClose:sender]; }
@end

@interface MGPhoneWindow () <NSWindowDelegate>
@end

@implementation MGPhoneWindow {
    // What is known
    id<MGPhotoSource> _phone;
    BOOL _follows;                 // takes whichever phone comes
    NSArray<MGPhoto *> *_photos;   // of which `_album` was made
    MGAlbum *_album;
    MGTarget *_target;
    NSArray<MGOtherDisk *> *_others;
    MGPlan *_plan;
    MGImport *_import;
    MGCableMaker _maker;
    int _sorting, _reading;        // only the last answer is of use
    // What was chosen
    NSString *_folder;
    MGWanted _wanted;
    NSInteger _period;
    time_t _from_, _to;
    MGLayout _layout;
    BOOL _apart, _alsoHere, _single;   // `_single`: photos are chosen one by one, in the table
    NSMutableIndexSet *_only;      // those photos; nil until the table was opened
    NSMutableDictionary<NSString *, NSNumber *> *_marked;   // folders by path
    // What is shown
    NSLayoutConstraint *_noteAbove;
    NSStackView *_all, *_page, *_bottom, *_buttons, *_result, *_work;
    NSImageView *_icon;
    NSView *_head, *_from;
    NSSegmentedControl *_views;
    MGPhotoTable *_table;
    NSTextField *_name, *_state, *_note, *_free;
    MGProgressBar *_bar;
    NSPopUpButton *_periods, *_layouts, *_together, *_phones;
    NSView *_dates;
    MGGrid *_folders;
    NSButton *_also, *_copy;
    NSButton *_deletes;            // the user wants the files to leave the phone
    NSString *_shown;              // the page, and what it depends on
    NSTimer *_timer;
    MGProgressBar *_progress;
    NSTextField *_percent, *_detail, *_file, *_later;
    NSButton *_pause, *_skip;
    NSMutableArray<NSArray<NSNumber *> *> *_speeds;         // when and how much, for the last half minute
    int _ticks;
}

static MGPhoneWindow *window;

#pragma mark Opening

+ (MGPhoneWindow *)ready {
    if (!window) window = [self new];
    return window;
}

+ (instancetype)show:(id<MGPhotoSource>)phone {
    MGPhoneWindow *me = self.ready;
    MGImport *running = nil;
    for (MGImport *i in MGPhoneWork.shared.running) if (!phone || [i.source.identity isEqualToString:phone.identity]) running = i;
    if (running) [me take:running];
    else if (!me.window.visible || phone != me->_phone || me->_import) {
        me->_import = nil;
        me->_follows = !phone;
        [me usePhone:phone ?: MGPhones.shared.phones.firstObject];
    }
    [me present:YES];
    return me;
}

+ (void)follow:(MGImport *)import {
    [self.ready take:import];
    [window present:NO];
}

+ (void)rebuild {
    if (!window) return;
    [window build];
    [window update];
}

- (instancetype)init {
    MGPhonePanel *w = [[MGPhonePanel alloc] initWithContentRect:NSMakeRect(0, 0, Width, Least)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable backing:NSBackingStoreBuffered defer:YES];
    if (!(self = [super initWithWindow:w])) return nil;
    w.releasedWhenClosed = NO;
    w.delegate = self;
    w.collectionBehavior = NSWindowCollectionBehaviorFullScreenAuxiliary;
    _marked = [NSMutableDictionary dictionary];
    [self build];
    [w center];
    for (NSNotificationName n in @[NSWorkspaceDidMountNotification, NSWorkspaceDidUnmountNotification])
        [NSWorkspace.sharedWorkspace.notificationCenter addObserver:self selector:@selector(disksChanged:) name:n object:nil];
    return self;
}

/// Without `front` the window comes only to the eye: the user may be typing somewhere else.
- (void)present:(BOOL)front {
    if (!self.window.visible) {
        NSWindow *main = MGPhoneWork.shared.app.window;
        NSRect r = self.window.frame, m = main.frame;
        if (main.visible) [self.window setFrameOrigin:NSMakePoint(NSMidX(m) - r.size.width / 2, NSMidY(m) - r.size.height / 2)];
        [self.window setFrame:[self.window constrainFrameRect:self.window.frame toScreen:main.screen] display:NO];
    }
    [self update];
    if (front) [self.window makeKeyAndOrderFront:nil]; else [self.window orderFront:nil];
    if (_timer) return;
    __weak MGPhoneWindow *me = self;
    _timer = [NSTimer timerWithTimeInterval:0.25 repeats:YES block:^(NSTimer *t) { [me tick]; }];
    _timer.tolerance = 0.05;
    [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes];
}

/// The work goes on without the window; everything that belongs to the choice is given back.
- (void)windowWillClose:(NSNotification *)n {
    [_timer invalidate];
    _timer = nil;
    [self usePhone:nil];
    _import = nil;
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    if (window == self) window = nil;
}

#pragma mark What was chosen for a phone the last time

- (void)usePhone:(id<MGPhotoSource>)phone {
    if (phone == _phone) return;
    [_phone close];
    _phone = phone;
    [phone open];
    _photos = nil;
    _album = nil;
    _target = nil;
    _plan = nil;
    [_marked removeAllObjects];
    _only = nil;
    _single = NO;
    _sorting++;
    _reading++;
    if (!phone) return;
    NSDictionary *kept = [NSUserDefaults.standardUserDefaults dictionaryForKey:Settings][phone.identity];
    NSString *name = MGSafeName(phone.name), *pictures = NSSearchPathForDirectoriesInDomains(NSPicturesDirectory, NSUserDomainMask, YES).firstObject;
    _folder = kept[@"folder"] ?: [NSUserDefaults.standardUserDefaults stringForKey:[@"photos of " stringByAppendingString:phone.name]]
        ?: [[pictures stringByAppendingPathComponent:L(@"From phone")] stringByAppendingPathComponent:name];
    _wanted = [kept[@"wanted"] integerValue];
    _layout = [kept[@"layout"] integerValue];
    _apart = [kept[@"apart"] boolValue];
    _alsoHere = NO;
    _period = AllDates;
    for (NSString *f in kept[@"folders"]) _marked[f] = kept[@"folders"][f];
    [self readFolder];
}

- (void)keep {
    NSMutableDictionary *all = [([NSUserDefaults.standardUserDefaults dictionaryForKey:Settings] ?: @{}) mutableCopy];
    all[_phone.identity] = @{ @"folder": _folder, @"wanted": @(_wanted), @"layout": @(_layout), @"apart": @(_apart), @"folders": _marked };
    [NSUserDefaults.standardUserDefaults setObject:all forKey:Settings];
}

#pragma mark What takes a moment

/// The folder for the copies, and other disks that could take them.
- (void)readFolder {
    int turn = ++_reading;
    _target = nil;
    NSString *folder = _folder, *identity = _phone.identity;
    __block MGTarget *target = nil;
    __block NSInteger layout = -1;
    NSMutableArray<MGOtherDisk *> *others = [NSMutableArray array];
    MGAlbum *album = _album;
    MGBackground(^{
        MGCopyDisk *disk = MGCopyDisk.real;
        target = [MGTarget read:folder journals:[MGJournal allIn:MGJournal.folder] phone:identity disk:disk cancelled:^{ return (BOOL)(turn != self->_reading); }];
        if (album) [target match:album cancelled:^{ return (BOOL)(turn != self->_reading); }];
        layout = [MGOrder layoutOf:folder];
        for (NSURL *u in [NSFileManager.defaultManager mountedVolumeURLsIncludingResourceValuesForKeys:@[NSURLVolumeIsReadOnlyKey] options:NSVolumeEnumerationSkipHiddenVolumes]) {
            NSNumber *readOnly = nil;
            [u getResourceValue:&readOnly forKey:NSURLVolumeIsReadOnlyKey error:nil];
            BOOL system = [u.path isEqualToString:@"/"];
            if ((readOnly.boolValue && !system) || [[disk volumeOf:u.path] isEqualToString:target.volume]) continue;
            MGOtherDisk *other = [MGOtherDisk new];
            // Only the home folder of the system disk belongs to the user.
            other->path = system ? NSSearchPathForDirectoriesInDomains(NSPicturesDirectory, NSUserDomainMask, YES).firstObject : u.path;
            other->name = MGDisplayName(u.path);
            MGRoom room = [disk roomAt:other->path];
            other->free = room.free - room.reserve;
            [others addObject:other];
        }
        [others sortUsingComparator:^(MGOtherDisk *a, MGOtherDisk *b) { return a->free > b->free ? NSOrderedAscending : a->free < b->free ? NSOrderedDescending : NSOrderedSame; }];
    }, ^{
        if (turn != self->_reading) return;
        if (album != self->_album) { [self readFolder]; return; }   // the list of the phone came meanwhile
        self->_target = target;
        self->_others = others;
        if (layout >= 0) { self->_layout = layout; [self->_layouts selectItemWithTag:layout]; }   // a folder that is in use keeps its order
        [self count];
    });
}

- (void)readPhone:(NSArray<MGPhoto *> *)photos {
    _photos = photos;
    int turn = ++_sorting;
    __block MGAlbum *album = nil;
    MGBackground(^{ album = [[MGAlbum alloc] initWithPhotos:photos]; }, ^{
        if (turn != self->_sorting) return;
        self->_album = album;
        self->_only = nil;   // the numbers of the photos are new ones
        for (MGPhoneFolder *f in album.folders) if (!self->_marked[f.path]) self->_marked[f.path] = @(f.usual);
        if (self->_single) [self pickFromFolders];
        [self showFolders];
        [self showPeriods];
        [self readFolder];
    });
}

- (void)disksChanged:(NSNotification *)n { if (!_import && _phone) [self readFolder]; }

#pragma mark Building

- (void)build {
    MGTheme *theme = MGTheme.current;
    self.window.title = L(@"Photos from a phone");
    self.window.appearance = theme.appearance;
    _icon = [NSImageView new];
    _name = MGLabel(@"", nil);
    _name.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    _phones = [NSPopUpButton new];
    _phones.target = self;
    _phones.action = @selector(choosePhone:);
    _phones.accessibilityLabel = L(@"From where");
    _state = MGNote(@" ");
    _bar = [MGProgressBar new];
    _bar.fraction = -1;
    [_bar.widthAnchor constraintEqualToConstant:90].active = YES;
    NSStackView *second = MGRow(@[_bar, _state]);
    second.detachesHiddenViews = YES;
    NSStackView *named = MGRow(@[_icon, _name]);
    named.spacing = 12;
    _head = named;
    __weak MGPhoneWindow *me = self;
    MGButton *other = [MGButton title:L(@"Choose…") run:^{ [me chooseSource]; }];
    other.toolTip = L(@"A folder with photos, for example on a memory card");
    _views = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Folders"), L(@"All files")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(chooseView:)];
    _views.accessibilityLabel = L(@"View");
    _views.selectedSegment = _single;
    [_phones setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_phones setContentCompressionResistancePriority:200 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _from = Headed(L(@"From where"), MGRow(@[_phones, other, _views]));
    _from.hidden = YES;
    NSStackView *head = MGColumn(@[_head, _from, second]);
    head.spacing = 6;
    head.detachesHiddenViews = YES;
    [_from.widthAnchor constraintEqualToAnchor:head.widthAnchor].active = YES;
    _page = MGColumn(@[]);
    _page.spacing = 14;
    [_page setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
    _note = MGNote(@"");
    [_note setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _buttons = MGRow(@[]);
    [_buttons setHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *bottom = _bottom = MGRow(@[_note, _buttons]);
    _noteAbove = [_note.widthAnchor constraintEqualToAnchor:bottom.widthAnchor];
    _all = MGColumn(@[head, _page, bottom]);
    _all.spacing = 16;
    _all.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *ground = [NSView new];
    [ground addSubview:_all];
    if (theme.dialog) { ground.wantsLayer = YES; ground.layer.backgroundColor = theme.dialog.CGColor; }
    for (NSView *v in @[head, _page, bottom]) [v.widthAnchor constraintEqualToAnchor:_all.widthAnchor].active = YES;
    [NSLayoutConstraint activateConstraints:@[
        [_all.leadingAnchor constraintEqualToAnchor:ground.leadingAnchor constant:Inset], [_all.trailingAnchor constraintEqualToAnchor:ground.trailingAnchor constant:-Inset],
        [_all.topAnchor constraintEqualToAnchor:ground.topAnchor constant:Inset - 4], [_all.bottomAnchor constraintEqualToAnchor:ground.bottomAnchor constant:-Inset + 4],
        [ground.widthAnchor constraintGreaterThanOrEqualToConstant:Width], [ground.heightAnchor constraintGreaterThanOrEqualToConstant:Least],
        [_icon.widthAnchor constraintEqualToConstant:42], [_icon.heightAnchor constraintEqualToConstant:42], [bottom.heightAnchor constraintGreaterThanOrEqualToConstant:30]]];
    self.window.contentView = ground;
    self.window.backgroundColor = theme.dialog ?: NSColor.windowBackgroundColor;
    [ground.widthAnchor constraintLessThanOrEqualToConstant:1100].active = YES;
    _shown = nil;
}

- (void)fill:(NSArray<NSView *> *)views buttons:(NSArray<NSButton *> *)buttons note:(NSString *)note {
    for (NSView *v in _page.arrangedSubviews.copy) [v removeFromSuperview];
    for (NSView *v in views) {
        [_page addArrangedSubview:v];
        [v.widthAnchor constraintEqualToAnchor:_page.widthAnchor].active = YES;
    }
    if (!_table.superview) {   // what is left over goes below
        NSView *rest = [NSView new];
        [rest setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationVertical];
        [_page addArrangedSubview:rest];
    }
    [self setButtons:buttons];
    _note.stringValue = note;
    // Beside long buttons there is no room for a sentence, so it stands above them.
    BOOL above = note.length && _buttons.fittingSize.width > Width - 2 * Inset - 160;
    _noteAbove.active = NO;
    _bottom.orientation = above ? NSUserInterfaceLayoutOrientationVertical : NSUserInterfaceLayoutOrientationHorizontal;
    _bottom.alignment = above ? NSLayoutAttributeTrailing : NSLayoutAttributeCenterY;
    _bottom.spacing = above ? 10 : 14;
    _noteAbove.active = above;
    [self fit];
}

/// As high as what is in it. The upper edge stays where it is.
- (void)fit {
    NSView *ground = self.window.contentView;
    [ground layoutSubtreeIfNeeded];
    CGFloat height = MIN(MAX(Least, ceil(ground.fittingSize.height)), Tallest);
    NSRect r = self.window.frame;
    CGFloat more = height - ground.frame.size.height;
    if (fabs(more) < 1) return;
    r.origin.y -= more;
    r.size.height += more;
    [self.window setFrame:[self.window constrainFrameRect:r toScreen:self.window.screen] display:self.window.visible];
}

/// The last one is the default.
- (void)setButtons:(NSArray<NSButton *> *)buttons {
    for (NSView *v in _buttons.arrangedSubviews.copy) [v removeFromSuperview];
    for (NSButton *b in buttons) {
        [b setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [_buttons addArrangedSubview:b];
    }
    NSButton *last = buttons.lastObject;
    last.keyEquivalent = @"\r";
    if (MGTheme.current.dialog && !MGTheme.current.dark) last.bezelColor = [MGTheme.current selection:NULL];
}

- (MGButton *)closeButton:(NSString *)title {
    __weak NSWindow *w = self.window;
    return [MGButton title:title run:^{ [w performClose:nil]; }];
}

#pragma mark What is shown

- (void)tick {
    _ticks++;
    if (!_import && [_phone isKindOfClass:MGPhotoFolder.class] && _phone.state == MGPhoneAway) { _follows = YES; [self usePhone:nil]; }   // a card was taken out
    if (_follows && !_import && (!_phone || _phone.state == MGPhoneAway)) [self usePhone:MGPhones.shared.phones.firstObject];
    [self update];
}

- (void)update {
    [self showHead];
    if (_import) { [self showImport]; return; }
    MGPhoneState state = _phone ? _phone.state : MGPhoneAway;
    BOOL ready = state == MGPhoneReady && (_phone.photos.count || !_phone.found);
    if (ready && _phone.photos != _photos) [self readPhone:_phone.photos];
    if (state == MGPhoneListing || (state == MGPhoneReady && !_album) || (_album && ready)) { [self showChoice]; return; }
    if (state == MGPhoneAway && _ticks % 8 == 1) {
        __block MGCableMaker maker = MGCableNothing;
        MGBackground(^{ maker = MGPhoneOnCable(); }, ^{ self->_maker = maker; });
    }
    [self showGuide:state];
}

- (void)showHead {
    id<MGPhotoSource> phone = _import ? _import.source : _phone;
    NSString *name = _import ? _import.journal.phoneName : phone.name ?: L(@"Waiting for a phone");
    BOOL choosing = !_import && [_shown hasPrefix:@"choice"];
    if (_from.hidden == choosing) { _from.hidden = !choosing; _head.hidden = choosing; }
    if (![_name.stringValue isEqualToString:name] || !_icon.image) {
        _name.stringValue = name;
        _icon.image = MGPhoneIcon([(id)phone respondsToSelector:@selector(isCamera)] && ((MGPhone *)phone).isCamera, 42);
    }
    NSArray<id<MGPhotoSource>> *phones = MGPhones.shared.phones;
    if (_phone && ![phones containsObject:_phone]) phones = [phones arrayByAddingObject:_phone];
    if (choosing && ![[_phones.itemArray valueForKey:@"representedObject"] isEqualToArray:phones]) {
        [_phones removeAllItems];
        for (id<MGPhotoSource> p in phones) {
            NSMenuItem *item = [_phones.menu addItemWithTitle:p.name action:nil keyEquivalent:@""];   // two may have one name
            item.representedObject = p;
            item.image = [(id)p isKindOfClass:MGPhotoFolder.class] ? MGSymbol(@"folder", nil) : MGPhoneIcon([(id)p respondsToSelector:@selector(isCamera)] && ((MGPhone *)p).isCamera, 18);
        }
    }
    if (choosing) [_phones selectItemAtIndex:[_phones indexOfItemWithRepresentedObject:_phone]];
    BOOL listing = !_import && (_phone.state == MGPhoneListing || (_phone.state == MGPhoneReady && !_album));
    NSString *text = @"";
    if (_import) text = [@"→ " stringByAppendingString:PlaceText(_import.journal.target)];
    else if (listing) text = _phone.found ? [NSString stringWithFormat:L(@"Reading the list: %@ files"), MGFormatCount(_phone.found)] : L(@"Reading the list of photos…");
    else if (_album) {
        int64_t size = 0;
        for (MGPhoneFolder *f in _album.folders) size += f.size;
        text = _photos.count ? [NSString stringWithFormat:L(@"Photos and videos: %@ · %@"), MGFormatCount(_photos.count), MGFormatBytes(size)] : L(@"There are no photos on this phone.");
    }
    if (![_state.stringValue isEqualToString:text]) _state.stringValue = text;
    if (_state.superview.hidden == (text.length > 0)) _state.superview.hidden = !text.length;
    if (_bar.hidden == listing) _bar.hidden = !listing;
}

/// Photos that are on a disk already, for example those of a memory card.
- (void)chooseSource {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.prompt = L(@"Select");
    __weak MGPhoneWindow *me = self;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) {
        MGPhoneWindow *w = me;
        if (answer != NSModalResponseOK || !w) return;
        w->_follows = NO;
        w->_shown = nil;
        [w usePhone:[MGPhotoFolder at:panel.URL.path]];
        [w update];
    }];
}

- (void)choosePhone:(NSPopUpButton *)sender {
    _follows = NO;
    _shown = nil;
    [self usePhone:sender.selectedItem.representedObject];
    [self update];
}

#pragma mark The way to the cable

- (void)showGuide:(MGPhoneState)state {
    NSString *page = [NSString stringWithFormat:@"guide %ld %ld", (long)state, (long)_maker];
    if ([_shown isEqualToString:page]) return;
    _shown = page;
    BOOL apple = _maker == MGCableApple || (state == MGPhoneLocked && _maker != MGCableOther), connected = _maker != MGCableNothing || state != MGPhoneAway;
    NSString *title = L(@"No phone is connected"), *text = L(@"If it is charging, this cable may not carry data. Try another one.");
    switch (state) {
        case MGPhoneBusy: title = L(@"Another program is using the phone"); text = L(@"Close the program that shows the phone, for example Photos or Image Capture."); break;
        case MGPhoneEmpty: title = L(@"The phone shows no files now"); text = L(@"Another program may be reading it, or it is locked. Close that program and unlock the phone. The list then comes by itself."); break;
        case MGPhoneLocked: title = apple ? L(@"Unlock the iPhone and tap “Trust”") : L(@"Unlock the phone and allow access to its files");
            text = apple ? L(@"The question comes once for each computer. If you refused, unplug the cable and plug it in again.") : @""; break;
        case MGPhoneSilent: case MGPhoneStuck: title = L(@"The phone stopped answering"); text = L(@"Unplug the cable, wait 5 seconds and plug it in again."); break;
        default: if (connected) { title = L(@"The phone is charging but not sharing its files"); text = @""; }
    }
    MGTheme *theme = MGTheme.current;
    NSMutableArray *views = [NSMutableArray arrayWithObject:Notice(theme.warn, @"exclamationmark.triangle.fill", title, text, nil)];
    [views addObject:Rows(@[
        Step(connected, L(@"Connect the phone with a cable"), connected ? L(@"The cable carries data.") : nil),
        apple ? Step(connected ? 0 : -1, L(@"Unlock the iPhone and tap “Trust”"), L(@"Then enter the code of the phone."))
              : Step(connected ? 0 : -1, L(@"Allow photos to be transferred"), L(@"iPhone: unlock it and tap “Trust”. Android: unlock it, swipe down from the top of the screen, tap the message about USB and choose “Transfer photos (PTP)”.")),
        Step(-1, L(@"The program finds photos and videos"), L(@"The window goes on by itself, there is nothing to click."))])];
    if (!apple) [views addObject:Notice(theme.info, @"questionmark.circle.fill", L(@"Is there no message?"), L(@"Unplug the cable and plug it in again, best directly into the computer. Some cables only charge: try another one."), nil)];
    __weak MGPhoneWindow *me = self;
    MGButton *folder = [MGButton title:L(@"Choose a folder…") run:^{ [me chooseSource]; }];
    folder.toolTip = L(@"A folder with photos, for example on a memory card");
    [self fill:views buttons:@[folder, [self closeButton:L(@"Close")]] note:L(@"Waiting for the phone…")];
}

#pragma mark Choosing

- (void)showChoice {
    if ([_shown hasPrefix:@"choice"]) return;
    _shown = _single ? @"choice of files" : @"choice";
    [self showHead];
    __weak MGPhoneWindow *me = self;
    _periods = [NSPopUpButton new];
    _periods.accessibilityLabel = L(@"Dates");
    _periods.target = self;
    _periods.action = @selector(choosePeriod:);
    [self showPeriods];
    NSDatePicker *(^picker)(time_t, SEL, NSString *) = ^(time_t date, SEL action, NSString *name) {
        NSDatePicker *p = [NSDatePicker new];
        p.datePickerStyle = NSDatePickerStyleTextFieldAndStepper;
        p.datePickerElements = NSDatePickerElementFlagYearMonthDay;
        p.dateValue = [NSDate dateWithTimeIntervalSince1970:date];
        p.target = self;
        p.action = action;
        p.accessibilityLabel = name;
        return p;
    };
    if (!_to) { _to = time(NULL); _from_ = _to - 365 * Day; }
    _dates = MGRow(@[MGSpacer(), MGLabel(L(@"From|date"), MGTheme.quiet), picker(_from_, @selector(chooseFrom:), L(@"From|date")), MGLabel(L(@"To|date"), MGTheme.quiet), picker(_to, @selector(chooseTo:), L(@"To|date"))]);
    _dates.hidden = _period != Between;

    NSMutableArray<NSView *> *views = [NSMutableArray array];
    [_table removeFromSuperview];
    _folders = nil;
    _table = nil;
    if (_single) {
        _table = [[MGPhotoTable alloc] initWithDates:_periods];
        _table.chosen = _only;
        _table.changed = ^{ [me count]; };
        _table.looked = ^(MGPhoto *photo) { [me look:photo]; };
        [views addObjectsFromArray:@[_dates, _table]];
    } else {
        NSSegmentedControl *kinds = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Photos and videos"), L(@"Photos only"), L(@"Videos only")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(chooseKind:)];
        kinds.selectedSegment = _wanted;
        kinds.accessibilityLabel = L(@"What to copy");
        _folders = [[MGGrid alloc] initWithColumns:@[@"", @"", @"", @""] widths:@[@150, @250, @60, @70] checkable:YES];
        _folders.table.headerView = nil;
        _folders.table.accessibilityLabel = L(@"Folders on the phone");
        _folders.numbers = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(2, 2)];
        _folders.color = ^NSColor *(NSInteger row, NSUInteger column) { return column == 1 || column == 2 ? MGTheme.quiet : nil; };
        _folders.checkChanged = ^{ [me foldersChecked]; };
        [_folders setContentHuggingPriority:600 forOrientation:NSLayoutConstraintOrientationVertical];
        NSStackView *what = Headed(L(@"What to copy"), MGRow(@[kinds, MGSpacer(), _periods]));
        for (NSView *v in @[_dates, _folders]) {
            [what addArrangedSubview:v];
            [v.widthAnchor constraintEqualToAnchor:what.widthAnchor].active = YES;
        }
        what.spacing = 8;
        what.detachesHiddenViews = YES;
        [views addObject:what];
    }

    NSTextField *place = [MGPathLabel path:_folder prefix:nil];
    place.identifier = @"folder";
    _free = MGLabel(@"", MGTheme.quiet);
    [_free setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_free setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    // The path has no width of its own. Without this it is anybody's guess, and sometimes the text ended outside the field.
    NSLayoutConstraint *wide = [place.widthAnchor constraintEqualToConstant:1000];
    wide.priority = 50;
    wide.active = YES;
    NSStackView *inside = MGRow(@[Sign(@"externaldrive", MGTheme.current.accent, 13), place, _free]);
    NSView *field = Plate(inside, MGFade(NSColor.labelColor, 0.04), NSColor.separatorColor, 6);
    MGButton *choose = [MGButton title:L(@"Choose…") run:^{ [me chooseFolder]; }];
    [choose setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    [choose setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
    [views addObject:Headed(L(@"Where to"), MGRow(@[field, choose]))];

    _layouts = [NSPopUpButton new];
    NSArray *titles = @[[L(@"Year and month") stringByAppendingString:@" (2026 › 2026-07)"], [L(@"Month") stringByAppendingString:@" (2026-07)"], L(@"Year"), L(@"As on the phone"), L(@"No folders")];
    for (NSUInteger i = 0; i < titles.count; i++) { [_layouts addItemWithTitle:titles[i]]; _layouts.lastItem.tag = i; }
    [_layouts selectItemWithTag:_layout];
    _layouts.target = self;
    _layouts.action = @selector(chooseLayout:);
    _layouts.accessibilityLabel = L(@"Folder layout");
    _together = [NSPopUpButton new];
    [_together addItemsWithTitles:@[L(@"Photos and videos together"), L(@"Photos and videos separately")]];
    [_together selectItemAtIndex:_apart];
    _together.target = self;
    _together.action = @selector(chooseApart:);
    _together.accessibilityLabel = L(@"Photos and videos");
    NSStackView *order = MGRow(@[_layouts, _together]);
    order.distribution = NSStackViewDistributionFillEqually;
    if (!_single) [views addObject:Headed(L(@"Folder layout"), order)];   // the table needs the room; the order stays as it was chosen
    _also = MGCheckbox(@"", _alsoHere);
    _also.target = self;
    _also.action = @selector(chooseAlso:);
    _result = MGColumn(@[]);
    _result.spacing = 10;
    [_result.heightAnchor constraintGreaterThanOrEqualToConstant:56].active = YES;   // so that nothing jumps when the numbers come
    [views addObjectsFromArray:@[_also, _result]];
    _copy = [MGButton title:L(@"Copy and verify") run:^{ MGPhoneWindow *w = me; [w copyFiles:w->_plan.chosen]; }];
    [self fill:views buttons:@[[self closeButton:L(@"Close")], _copy] note:L(@"Nothing disappears from the phone without your separate consent.")];
    _page.detachesHiddenViews = YES;
    [self showFolders];
    [self showPlan];
    [self fit];
}

/// One choice in two views: the table begins with what the folders, kinds and dates have chosen.
- (void)pickFromFolders {
    _only = [NSMutableIndexSet indexSet];
    BOOL also = _alsoHere;
    _single = NO;
    MGWish *w = self.wish;
    _single = YES;
    for (uint32_t n = 0; n < (_album ? _album->unitCount : 0); n++) {
        MGUnit u = _album->units[n];
        if (!(w.kinds == MGWantPhotos ? u.hasPhoto : w.kinds == MGWantFilms ? u.hasFilm : u.hasPhoto || u.hasFilm)) continue;
        if ((w.from != LONG_MIN || w.to != LONG_MAX) && (!u.date || u.date < w.from || u.date >= w.to)) continue;
        BOOL in = NO;
        for (uint32_t k = 0; k < u.count && !in; k++) in = [w.folders containsIndex:_album->folderOf[_album->members[u.first + k]]];
        if (in) for (uint32_t k = 0; k < u.count; k++) [_only addIndex:_album->members[u.first + k]];
    }
    _alsoHere = also;
    _table.chosen = _only;
}

- (void)chooseView:(NSSegmentedControl *)c {
    if (_single == c.selectedSegment) return;
    _single = c.selectedSegment;
    if (_single && !_only) [self pickFromFolders];
    _shown = nil;
    [self showChoice];
    [self count];
}

/// Shows one photo, which has to come from the phone first.
- (void)look:(MGPhoto *)photo {
    if ([_phone isKindOfClass:MGPhotoFolder.class]) {
        NSString *path = [((MGPhotoFolder *)_phone).path stringByAppendingPathComponent:photo->path];
        if ([MGLook shows:[MGItem itemAtPath:path]]) [MGLook open:path]; else [MGPhoneWork.shared.app preview:[MGItem itemAtPath:path]];
        return;
    }
    id<MGSpace> space = [MGSpaces of:[MGPhoneSpace keyOf:_phone.identity]];
    NSString *folder = [space.key stringByAppendingPathComponent:photo->path.stringByDeletingLastPathComponent];
    __block MGItem *found;
    MGBackground(^{ for (MGItem *it in [space list:folder flat:NO cancelled:nil error:nil]) if ([it->name isEqualToString:photo->path.lastPathComponent]) found = it; },
                 ^{ if (found) [MGPhoneWork.shared.app look:found]; else NSBeep(); });
}

- (void)showFolders {
    if (!_folders) return;
    NSArray<MGPhoneFolder *> *all = _album.folders;
    // The name of the storage says something only when there are several.
    NSMutableSet *storages = [NSMutableSet set];
    BOOL deep = YES;
    for (MGPhoneFolder *f in all) { [storages addObject:f.path.pathComponents.firstObject ?: @""]; deep &= f.path.pathComponents.count > 1; }
    NSMutableArray *rows = [NSMutableArray array];
    [_folders.checked removeAllIndexes];
    for (NSUInteger i = 0; i < all.count; i++) {
        MGPhoneFolder *f = all[i];
        if (_marked[f.path].boolValue) [_folders.checked addIndex:i];
        NSString *path = deep && storages.count == 1 && ![f.path hasPrefix:@"DCIM"] ? [f.path substringFromIndex:f.path.pathComponents[0].length + 1] : f.path;
        [rows addObject:@[f.title, [path isEqualToString:f.title] ? @"" : path, MGFormatCount(f.count), MGFormatBytes(f.size)]];
    }
    _folders.rows = rows;
    CGFloat row = _folders.table.rowHeight + _folders.table.intercellSpacing.height;
    _folders.leastHeight = row * MIN(MAX(rows.count, 3u), MostFolders) + 2;
    [self fit];
}

- (void)foldersChecked {
    for (NSUInteger i = 0; i < _album.folders.count; i++) _marked[_album.folders[i].path] = @([_folders.checked containsIndex:i]);
    _only = nil;
    [self count];
}

- (void)showPeriods {
    [_periods removeAllItems];
    void (^add)(NSString *, NSInteger) = ^(NSString *title, NSInteger tag) { [self->_periods addItemWithTitle:title]; self->_periods.lastItem.tag = tag; };
    add(L(@"All dates"), AllDates);
    add(L(@"Last 30 days"), LastDays);
    add(L(@"This year"), ThisYear);
    add(L(@"Older than a year"), OldDates);
    NSMutableIndexSet *years = [NSMutableIndexSet indexSet];
    int64_t last = 0, first = 0;   // of the year that was found before
    for (uint32_t u = 0; _album && u < _album->unitCount; u++) {
        time_t date = _album->units[u].date;
        if (!date || (date >= first && date < last)) continue;
        struct tm t;
        localtime_r(&date, &t);
        [years addIndex:t.tm_year + 1900];
        first = [self yearBegins:t.tm_year + 1900];
        last = [self yearBegins:t.tm_year + 1901];
    }
    if (years.count) [_periods.menu addItem:NSMenuItem.separatorItem];
    [years enumerateIndexesWithOptions:NSEnumerationReverse usingBlock:^(NSUInteger year, BOOL *stop) { add([NSString stringWithFormat:@"%lu", year], year); }];
    [_periods.menu addItem:NSMenuItem.separatorItem];
    add(L(@"From … to …"), Between);
    if (![_periods selectItemWithTag:_period]) { _period = AllDates; [_periods selectItemWithTag:AllDates]; }
}

- (time_t)yearBegins:(int)year {
    struct tm t = { .tm_year = year - 1900, .tm_mday = 1, .tm_isdst = -1 };
    return mktime(&t);
}
static time_t DayBegins(time_t date, int more) {
    struct tm t;
    localtime_r(&date, &t);
    t.tm_hour = t.tm_min = t.tm_sec = 0;
    t.tm_mday += more;
    t.tm_isdst = -1;
    return mktime(&t);
}

- (void)chooseKind:(NSSegmentedControl *)c { _wanted = c.selectedSegment; _only = nil; [self count]; }
- (void)choosePeriod:(NSPopUpButton *)p { _period = p.selectedTag; if (!_single) _only = nil; _dates.hidden = _period != Between; [self count]; [self fit]; }
- (void)chooseFrom:(NSDatePicker *)p { _from_ = p.dateValue.timeIntervalSince1970; [self count]; }
- (void)chooseTo:(NSDatePicker *)p { _to = p.dateValue.timeIntervalSince1970; [self count]; }
- (void)chooseLayout:(NSPopUpButton *)p { _layout = p.selectedTag; }
- (void)chooseApart:(NSPopUpButton *)p { _apart = p.indexOfSelectedItem; }
- (void)chooseAlso:(NSButton *)b { _alsoHere = b.state == NSControlStateValueOn; [self count]; }

- (void)chooseFolder {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = panel.canCreateDirectories = YES;
    panel.canChooseFiles = NO;
    panel.prompt = L(@"Select");
    NSString *near = _folder;
    while (near.length > 1 && ![NSFileManager.defaultManager fileExistsAtPath:near]) near = near.stringByDeletingLastPathComponent;
    panel.directoryURL = [NSURL fileURLWithPath:near];
    __weak MGPhoneWindow *me = self;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse answer) { if (answer == NSModalResponseOK) [me useFolder:panel.URL.path]; }];
}

- (void)useFolder:(NSString *)folder {
    _folder = folder;
    _plan = nil;
    _shown = nil;
    [self readFolder];
    [self update];
}

#pragma mark Counting

- (MGWish *)wish {
    MGWish *w = [MGWish new];
    w.kinds = _wanted;
    w.alsoHere = _alsoHere;
    time_t now = time(NULL);
    struct tm t;
    localtime_r(&now, &t);
    switch (_period) {
        case AllDates: break;
        case LastDays: w.from = now - 30 * Day; break;
        case ThisYear: w.from = [self yearBegins:t.tm_year + 1900]; break;
        case OldDates: t.tm_year--; w.to = mktime(&t); break;
        case Between: w.from = DayBegins(_from_, 0); w.to = DayBegins(_to, 1); break;
        default: w.from = [self yearBegins:(int)_period]; w.to = [self yearBegins:(int)_period + 1];
    }
    NSMutableIndexSet *folders = [NSMutableIndexSet indexSet];
    for (NSUInteger i = 0; i < _album.folders.count; i++) if (_marked[_album.folders[i].path].boolValue) [folders addIndex:i];
    w.folders = folders;
    return w;
}

/// From lists in memory, so the answer is there with the click.
- (void)count {
    MGWish *wish = self.wish;
    if (_table) [_table show:_album target:_target from:wish.from to:wish.to];
    if (_single) { wish.only = _only ?: [NSIndexSet indexSet]; wish.kinds = MGWantAll; wish.from = LONG_MIN; wish.to = LONG_MAX; }
    _plan = _album && _target ? [MGPlan planFor:wish album:_album target:_target] : nil;
    [self showPlan];
}

- (void)showPlan {
    if (![_shown hasPrefix:@"choice"]) return;
    for (NSView *v in _result.arrangedSubviews.copy) [v removeFromSuperview];
    _copy.enabled = NO;
    _free.stringValue = _target ? [NSString stringWithFormat:L(@"Free %@"), MGFormatSpace(_target.room.free, 0)] : @"";
    MGPlan *plan = _plan;
    _also.hidden = !plan || (!plan->elsewhere.files && !_alsoHere);
    if (!plan) return;
    _also.title = [NSString stringWithFormat:L(@"Copy also what another disk already has (%@)"), Files(plan->elsewhere)];
    MGTheme *theme = MGTheme.current;
    if ([_phone isKindOfClass:MGPhotoFolder.class] && [[_folder stringByAppendingString:@"/"] hasPrefix:[((MGPhotoFolder *)_phone).path stringByAppendingString:@"/"]]) {
        [self addResult:Notice(theme.warn, @"exclamationmark.triangle.fill", L(@"The copies cannot go into the folder that they come from."), nil, nil)];
        return;
    }
    NSString *note = L(@"Nothing disappears from the phone without your separate consent.");
    if (plan->missing > 0) {
        NSString *text = [NSString stringWithFormat:L(@"The chosen files need %@. There is %@ free, and %@ has to stay free."), MGFormatBytes(plan->copied.bytes), MGFormatBytes(_target.room.free), MGFormatBytes(_target.room.reserve)];
        [self addResult:Notice(theme.bad, @"exclamationmark.triangle.fill", [NSString stringWithFormat:L(@"%@ short"), MGFormatBytes(plan->missing)], text, nil)];
        NSArray *ways = [self waysFor:plan];
        if (ways.count) [self addResult:Rows(ways)];
        note = L(@"A disk that you connect now appears here by itself.");
    } else {
        NSMutableArray *more = [NSMutableArray array];
        if (plan->photos.files && plan->films.files)
            [more addObject:[NSString stringWithFormat:@"%@ %@, %@. %@ %@, %@.", L(@"Photos:"), MGFormatCount(plan->photos.files), MGFormatBytes(plan->photos.bytes), L(@"Videos:"), MGFormatCount(plan->films.files), MGFormatBytes(plan->films.bytes)]];
        if (plan->there.files) [more addObject:[NSString stringWithFormat:L(@"Already in this folder: %@."), Files(plan->there)]];
        if (plan->copied.files) [more addObject:[NSString stringWithFormat:L(@"%@ stays free on the disk."), MGFormatSpace(plan->left, 0)]];
        if (!plan.chosen.count && !plan->elsewhere.files) [more addObject:_photos.count ? _single ? L(@"Choose at least one file.") : L(@"Choose at least one folder.") : L(@"There are no photos on this phone.")];
        if (_phone.usesCloud) [more addObject:L(@"iCloud Photos is on in this phone. Originals that are only in iCloud cannot be copied over the cable.")];
        [self addResult:Notice(theme.info, @"square.and.arrow.down.on.square", [NSString stringWithFormat:L(@"To copy: %@"), Files(plan->copied)], [more componentsJoinedByString:@" "], nil)];
        if (plan.tooLarge.count) {
            NSMutableArray *names = [NSMutableArray array];
            [plan.tooLarge enumerateIndexesUsingBlock:^(NSUInteger i, BOOL *stop) { if (names.count == 4) { [names addObject:@"…"]; *stop = YES; } else [names addObject:self->_photos[i]->name]; }];
            [self addResult:Notice(theme.warn, @"exclamationmark.triangle.fill", L(@"This disk does not take files over 4 GB."), [names componentsJoinedByString:@", "], nil)];
        }
        _copy.enabled = plan.chosen.count > 0;
    }
    _note.stringValue = note;
    if (_result.fittingSize.height > NSHeight(_result.frame) + 1) [self fit];
}

- (void)addResult:(NSView *)v {
    [_result addArrangedSubview:v];
    [v.widthAnchor constraintEqualToAnchor:_result.widthAnchor].active = YES;
}

/// Only what really helps.
- (NSArray<NSView *> *)waysFor:(MGPlan *)plan {
    NSMutableArray *ways = [NSMutableArray array];
    __weak MGPhoneWindow *me = self;
    void (^add)(NSString *, NSString *, NSString *, MGBlock) = ^(NSString *title, NSString *text, NSString *button, MGBlock run) {
        MGButton *b = [MGButton title:button run:run];
        [b setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [b setContentHuggingPriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
        NSStackView *row = MGRow(@[Texts(title, text), b]);
        row.spacing = 12;
        [ways addObject:row];
    };
    MGOtherDisk *other = _others.firstObject;
    if (other && other->free > plan->copied.bytes) {
        NSString *folder = [other->path stringByAppendingPathComponent:L(@"From phone")];
        folder = [folder stringByAppendingPathComponent:MGSafeName(_phone.name)];
        add([NSString stringWithFormat:L(@"Copy to the disk %@"), other->name], [NSString stringWithFormat:L(@"%@ free, everything fits"), MGFormatSpace(other->free, 0)], L(@"Use this disk"), ^{ [me useFolder:folder]; });
    }
    if (plan.partChosen.count) {
        NSString *until = [MGFormatDate(plan->partEnds) substringToIndex:10];
        add(L(@"Copy some now, the rest later"), [NSString stringWithFormat:L(@"The oldest files now, until %@ (%@). You finish the rest on another disk."), until, Files(plan->part)], L(@"Copy a part"), ^{ [me copyFiles:plan.partChosen]; });
    }
    if (_wanted == MGWantAll && !_single) {
        MGWish *wish = self.wish;
        wish.kinds = MGWantPhotos;
        MGPlan *photos = [MGPlan planFor:wish album:_album target:_target];
        if (!photos->missing && photos->copied.files) add(L(@"Copy only the photos"), Files(photos->copied), L(@"Select"), ^{
            MGPhoneWindow *w = me;
            w->_wanted = MGWantPhotos;
            w->_shown = nil;
            [w update];
            [w count];
        });
    }
    return ways;
}

#pragma mark Copying

/// One that is there already goes on being used, also when another computer or an older version has made it.
- (NSString *)filmsFolder {
    NSString *usual = L(@"Videos|folder");
    for (NSString *name in @[usual, @"Filmy", @"Videos", @"Wideo", @"Films"]) if ([MGFileOps isFolder:[_folder stringByAppendingPathComponent:name]]) return name;
    return usual;
}

- (void)copyFiles:(NSIndexSet *)chosen {
    if (!chosen.count) return;
    [self keep];
    MGOrder *order = [MGOrder new];
    order.layout = _layout;
    order.noDateFolder = L(@"No date");
    if (_apart) { order.photosFolder = L(@"Photos|folder"); order.filmsFolder = [self filmsFolder]; }
    _copy.enabled = NO;
    __weak MGPhoneWindow *me = self;
    [MGPhoneWork.shared copy:[_photos objectsAtIndexes:chosen] from:_phone to:_folder order:order move:NO then:^(MGImport *import) {
        MGPhoneWindow *w = me;
        if (import && w == window) [w take:import];
        else w->_copy.enabled = YES;
    }];
}

- (void)take:(MGImport *)import {
    if (_import != import) { _shown = nil; _speeds = [NSMutableArray array]; }
    _import = import;
    [self usePhone:nil];
    [self update];
}

- (void)showImport {
    MGImport *i = _import;
    // Not before the work is put away: whoever closes the window at the result must not see it come back.
    if (i.finished && ![MGPhoneWork.shared.running containsObject:i]) { if ([MGPhoneWork.shared isErasing:i.erase]) [self showErase]; else [self showEnd]; return; }
    BOOL paused = i.state == MGJobPaused, checking = i.checking;
    NSString *problem = paused ? nil : i.problem;
    NSString *page = [NSString stringWithFormat:@"work %d %d %@", paused, checking, problem];
    if (![_shown isEqualToString:page]) { _shown = page; [self buildWork:problem paused:paused checking:checking]; }
    int64_t done = i.doneBytes, total = i.totalBytes;
    _progress.fraction = total || i.doneFiles ? i.fraction : -1;
    _progress.look = paused || problem ? MGProgressResting : MGProgressActive;
    _percent.stringValue = [NSString stringWithFormat:@"%.0f%%", floor(i.fraction * 100)];
    NSString *text = total ? [NSString stringWithFormat:L(@"%@ of %@ files, %@ of %@"), MGFormatCount(MIN(i.doneFiles, i.totalFiles)), MGFormatCount(i.totalFiles), MGFormatBytes(done), MGFormatBytes(total)] : @"";
    if (!paused && !problem) text = [text stringByAppendingString:[self speedAt:done of:total]];
    _detail.stringValue = text;
    _file.stringValue = i.current ?: @"";
    _later.stringValue = i.postponed ? [NSString stringWithFormat:L(@"Postponed to the end: %@. The program tries them again."), MGFormatCount(i.postponed)] : @"";
}

/// From the last half minute, and only when that says something.
- (NSString *)speedAt:(int64_t)done of:(int64_t)total {
    double now = CFAbsoluteTimeGetCurrent();
    if (_speeds.lastObject[1].longLongValue > done) [_speeds removeAllObjects];
    if (!_speeds.count || now - _speeds.lastObject[0].doubleValue >= 1) [_speeds addObject:@[@(now), @(done)]];
    while (_speeds.count > 2 && now - _speeds[0][0].doubleValue > 30) [_speeds removeObjectAtIndex:0];
    double seconds = now - _speeds[0][0].doubleValue, speed = seconds > 3 ? (done - _speeds[0][1].longLongValue) / seconds : 0;
    if (speed < 1024) return @"";
    NSString *text = [NSString stringWithFormat:@"  ·  %@/s", MGFormatBytes((int64_t)speed)];
    if (seconds < 20 || total <= done) return text;
    int minutes = (int)ceil((total - done) / speed / 60);
    return [text stringByAppendingFormat:@"  ·  %@", minutes < 60 ? [NSString stringWithFormat:L(@"about %d min"), minutes] : [NSString stringWithFormat:L(@"about %d h %d min"), minutes / 60, minutes % 60]];
}

/// What goes on now, with its progress.
- (NSView *)rowFor:(NSString *)name paused:(BOOL)paused {
    MGTheme *theme = MGTheme.current;
    _progress = [MGProgressBar new];
    _percent = MGLabel(@"", nil);
    _percent.font = [NSFont monospacedDigitSystemFontOfSize:13 weight:NSFontWeightSemibold];
    [_percent setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
    _detail = Wrapped(@"", 11.5, NSFontWeightRegular, MGTheme.quiet);
    _detail.font = [NSFont monospacedDigitSystemFontOfSize:11.5 weight:NSFontWeightRegular];
    _file = MGLabel(@"", MGTheme.quiet);
    _file.font = [NSFont systemFontOfSize:11.5];
    _later = Wrapped(@"", 11.5, NSFontWeightRegular, MGTheme.quiet);
    NSTextField *title = Wrapped(name, 13, NSFontWeightSemibold, NSColor.labelColor);
    [title setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *texts = MGColumn(@[MGRow(@[title, _percent]), _progress, _detail, _file, _later]);
    [texts setHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    texts.spacing = 5;
    for (NSView *v in texts.arrangedSubviews) {
        [v.widthAnchor constraintEqualToAnchor:texts.widthAnchor].active = YES;
        [v setContentHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
        if ([v isKindOfClass:NSStackView.class]) [(NSStackView *)v setHuggingPriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    }
    NSStackView *now = MGRow(@[Sign(paused ? @"pause.circle.fill" : @"circle.inset.filled", paused ? theme.warn : theme.accent, 17), texts]);
    now.alignment = NSLayoutAttributeTop;
    now.spacing = 10;
    return now;
}

- (void)buildWork:(NSString *)problem paused:(BOOL)paused checking:(BOOL)checking {
    MGImport *i = _import;
    MGTheme *theme = MGTheme.current;
    NSMutableArray *views = [NSMutableArray array];
    if (problem) [views addObject:Notice(theme.warn, @"exclamationmark.triangle.fill", problem, L(@"Nothing is lost. You can also close the program or turn off the computer and finish tomorrow."), nil)];
    NSView *now = [self rowFor:paused ? L(@"Paused") : checking ? L(@"Verifying the copy") : L(@"Copying") paused:paused];
    NSView *result = Step(-1, L(@"Result"), L(@"Then you decide whether the files stay on the phone."));
    [views addObject:Rows(checking ? @[Step(1, L(@"Copying"), nil), now, result]
                                   : @[now, Step(-1, L(@"Verifying the copy"), L(@"The program reads the files from the disk again and compares them with the phone.")), result])];
    __weak MGPhoneWindow *me = self;
    __weak MGImport *import = i;
    NSMutableArray *buttons = [NSMutableArray array];
    if (checking) [buttons addObject:[MGButton title:L(@"Skip verification") run:^{ import.skipsCheck = YES; if (import.state == MGJobPaused) [import togglePause]; }]];
    [buttons addObject:[MGButton title:L(@"Stop") run:^{ [import cancel]; }]];
    [buttons addObject:[MGButton title:paused ? L(@"Resume") : L(@"Pause") run:^{ [import togglePause]; [me update]; }]];
    [buttons addObject:[self closeButton:L(@"Hide the window")]];
    [self fill:views buttons:buttons note:checking ? L(@"Without verification you cannot free up space on the phone.") : L(@"The computer does not fall asleep while files are being copied.")];
}

#pragma mark The end

- (void)showErase {
    MGErase *e = _import.erase;
    BOOL erases = e.totalFiles > 0, asks = !erases && self.window.attachedSheet;
    NSString *page = erases ? @"erases" : @"reads";
    if (![_shown isEqualToString:page]) {
        _shown = page;
        __weak MGErase *erase = e;
        NSButton *stop = [MGButton title:erases ? L(@"Stop") : L(@"Cancel") run:^{ [erase cancel]; }];
        [self fill:@[Rows(@[[self rowFor:erases ? L(@"Deleting from the phone…") : L(@"Reading the list of the phone…") paused:NO]])] buttons:@[stop, [self closeButton:L(@"Hide the window")]] note:@""];
    }
    _progress.fraction = erases ? e.fraction : asks ? 0 : -1;
    _progress.look = asks ? MGProgressResting : MGProgressActive;
    _percent.stringValue = erases ? [NSString stringWithFormat:@"%.0f%%", floor(e.fraction * 100)] : @"";
    _detail.stringValue = erases ? [NSString stringWithFormat:L(@"%@ of %@ files, %@ of %@"), MGFormatCount(e.doneFiles), MGFormatCount(e.totalFiles), MGFormatBytes(e.doneBytes), MGFormatBytes(e.totalBytes)] : @"";
    _file.stringValue = e.current ?: @"";
    [_later removeFromSuperview];
}

/// Everything stays, unless the user chooses the other line. The choice is new every time.
- (NSArray<NSView *> *)whatNext:(int64_t)bytes {
    MGImport *i = _import;
    if (i.erase || i.end != MGImportDone || !i.verified) return @[];
    if (!i.source.mayDelete) return @[Notice(MGTheme.current.info, @"iphone", L(@"The files stay on the phone."), L(@"This version deletes nothing from a phone. You can delete them on the phone itself."), nil)];
    NSStackView *list = MGColumn(@[]);
    list.spacing = 3;
    NSButton *(^choice)(NSString *, NSString *) = ^(NSString *title, NSString *text) {
        NSButton *b = [NSButton radioButtonWithTitle:title target:self action:@selector(chooseNext:)];
        b.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        NSStackView *below = MGColumn(@[Wrapped(text, 11.5, NSFontWeightRegular, MGTheme.quiet)]);
        below.edgeInsets = NSEdgeInsetsMake(0, 22, 0, 0);
        if (list.arrangedSubviews.count) [list setCustomSpacing:12 afterView:list.arrangedSubviews.lastObject];
        for (NSView *v in @[b, below]) { [list addArrangedSubview:v]; [v.widthAnchor constraintLessThanOrEqualToAnchor:list.widthAnchor].active = YES; }
        return b;
    };
    choice(L(@"Keep on the phone"), L(@"Nothing changes. You can come back to this choice at any time.")).state = NSControlStateValueOn;
    _deletes = choice(L(@"Delete files with a verified copy from the phone"), [NSString stringWithFormat:L(@"Frees %@. The program asks once more before it deletes anything."), MGFormatBytes(bytes)]);
    __weak MGPhoneWindow *me = self;
    NSView *second = Notice(MGTheme.current.info, @"externaldrive", L(@"You have one copy now."), L(@"Before you clear the phone, make a second one on another disk. Disks break too."),
                            [MGButton title:L(@"Make a second copy…") run:^{ [me copyAgain]; }]);
    second.hidden = YES;
    __block BOOL known = YES;
    MGBackground(^{ known = MGHasSecondCopy(i.journal); }, ^{ second.hidden = known; });
    return @[Headed(L(@"What to do with the files on the phone"), Plate(list, MGFade(NSColor.labelColor, 0.04), NSColor.separatorColor, 10)), second];
}

- (void)chooseNext:(NSButton *)sender { ((NSButton *)_buttons.arrangedSubviews.lastObject).title = _deletes.state ? L(@"Continue…") : L(@"Done"); }

/// The same files to another disk.
- (void)copyAgain {
    id<MGPhotoSource> phone = _import.source;
    _import = nil;
    _follows = NO;
    [self usePhone:phone];
    _alsoHere = YES;
    [self update];
    [self chooseFolder];
}

- (void)showEnd {
    if ([_shown isEqualToString:@"end"]) return;
    _shown = @"end";
    _deletes = nil;
    MGImport *i = _import;
    MGErase *erase = i.erase;
    MGTheme *theme = MGTheme.current;
    NSString *place = PlaceText(i.journal.target);
    NSUInteger failed = i.failed.count, all = i.journal.copies.count;
    int64_t bytes = 0;
    for (MGCopy *c in i.journal.copies) if (c->checkedNow) bytes += MAX(0, c->length);
    NSMutableArray *views = [NSMutableArray array];
    if (erase) [views addObject:Notice(erase.isWhole ? theme.good : theme.warn, erase.isWhole ? @"checkmark.circle.fill" : @"exclamationmark.triangle.fill", erase.result, erase.text, nil)];
    else switch (i.end) {
        case MGImportDone:
            if (i.verified) [views addObject:Notice(theme.good, @"checkmark.seal.fill", [NSString stringWithFormat:@"%@ (%@)", [NSString stringWithFormat:L(@"%@ files have a verified copy"), MGFormatCount(i.verified)], MGFormatBytes(bytes)],
                                                    [NSString stringWithFormat:L(@"Each was read again from the disk and is identical to what the phone sent: %@"), place], nil)];
            else if (failed < all) [views addObject:Notice(theme.info, @"checkmark.circle.fill", L(@"Copied, but not verified."), place, nil)];
            break;
        case MGImportFull: case MGImportDiskFailed: case MGImportBadDisk: [views addObject:Notice(theme.bad, @"exclamationmark.triangle.fill", i.why, place, nil)]; break;
        default: [views addObject:Notice(theme.info, @"pause.circle.fill", L(@"Stopped. You can finish it later."), L(@"“Finish” in the sidebar goes on where it stopped."), nil)];
    }
    __weak MGPhoneWindow *me = self;
    if (failed) [views addObject:Notice(theme.warn, @"exclamationmark.triangle.fill", [NSString stringWithFormat:L(@"Not copied: %@"), MGFormatCount(failed)], L(@"They stay on the phone."),
                                        [MGButton title:L(@"Show the list") run:^{ MGPhoneReport(me.window, i, YES); }])];
    [views addObjectsFromArray:[self whatNext:bytes]];
    NSMutableArray *buttons = [NSMutableArray array];
    BOOL again = erase && erase.end != MGEraseDone;   // nothing goes on by itself, and the copies are read anew
    if (again || failed || (i.end != MGImportDone && i.end != MGImportBadDisk))
        [buttons addObject:[MGButton title:again ? L(@"Verify the copies again") : i.end == MGImportDone ? L(@"Retry failed") : L(@"Finish") run:^{ [me take:[MGPhoneWork.shared goOn:i.journal from:i.source]]; }]];
    if (all) [buttons addObject:[MGButton title:L(@"Show the report") run:^{ MGPhoneReport(me.window, i, NO); }]];
    if (!again) [buttons addObject:[MGButton title:L(@"Show the folder") run:^{ [MGPhoneWork.shared.app.active go:i.journal.target]; [MGPhoneWork.shared.app.window makeKeyAndOrderFront:nil]; }]];
    [buttons addObject:[MGButton title:L(@"Done") run:^{
        MGPhoneWindow *w = me;
        if (!w->_deletes.state) { [w.window performClose:nil]; return; }
        [MGPhoneWork.shared free:i in:w.window];
        [w update];
    }]];
    [self fill:views buttons:buttons note:erase.ejects ? L(@"Eject the disk with the copies before you unplug it.") : @""];
}
@end

#pragma mark The question

/// Return and Escape press it.
@interface MGCancelButton : MGButton
@end
@implementation MGCancelButton
- (BOOL)performKeyEquivalent:(NSEvent *)e {
    if (![e.charactersIgnoringModifiers isEqualToString:@"\e"]) return [super performKeyEquivalent:e];
    [self performClick:nil];
    return YES;
}
@end

void MGPhoneAskToErase(NSWindow *parent, MGErase *erase, BOOL hasSecondCopy, void (^answer)(BOOL)) {
    MGTheme *theme = MGTheme.current;
    NSUInteger kinds[MGSide + 1] = { 0 }, all = erase.ready.count;
    int64_t bytes = 0;
    for (MGCopy *c in erase.ready) { kinds[MGKindOf(c->photo->name)]++; bytes += c->length; }
    NSMutableArray *rows = [NSMutableArray array];
    void (^row)(NSString *, NSString *) = ^(NSString *title, NSString *value) {
        NSTextField *v = MGLabel(value, nil);
        v.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
        v.lineBreakMode = NSLineBreakByTruncatingHead;
        v.toolTip = value;
        NSTextField *t = MGLabel(title, nil);
        [t setContentCompressionResistancePriority:900 forOrientation:NSLayoutConstraintOrientationHorizontal];
        [rows addObject:MGRow(@[t, MGSpacer(), v])];
    };
    if (kinds[MGPicture]) row(L(@"Photos"), MGFormatCount(kinds[MGPicture]));
    if (kinds[MGFilm]) row(L(@"Videos"), MGFormatCount(kinds[MGFilm]));
    if (kinds[MGNoPhoto] + kinds[MGSide]) row(L(@"Other files"), MGFormatCount(kinds[MGNoPhoto] + kinds[MGSide]));
    row(L(@"Freed on the phone"), MGFormatBytes(bytes));
    row(L(@"Verified copy"), PlaceText(erase.journal.target));
    if (erase.journal.copies.count > all) row(L(@"Staying on the phone"), MGFormatCount(erase.journal.copies.count - all));
    NSMutableArray *views = [NSMutableArray arrayWithObjects:
        Notice(theme.bad, @"exclamationmark.triangle.fill", L(@"This cannot be undone."), L(@"Files deleted over the cable do not go to the Trash of the phone."), nil), Rows(rows),
        Notice(theme.warn, @"cloud", L(@"Gallery with a cloud"), L(@"If the phone synchronizes its photos, for example with OneDrive, they may disappear there too. The copy on the disk stays."), nil), nil];
    if (!hasSecondCopy) [views addObject:Notice(theme.info, @"externaldrive", L(@"This is the only copy that the program knows about."), L(@"A second one on another disk protects you when this disk breaks."), nil)];
    NSStackView *content = MGColumn(views);
    content.spacing = 12;
    for (NSView *v in views) [v.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
    __block __weak NSWindow *sheet;
    MGButton *erases = [MGButton title:[NSString stringWithFormat:L(@"Delete from the phone: %@"), MGFormatCount(all)] run:^{ MGEndSheet(sheet); answer(YES); }];
    MGButton *cancel = [MGCancelButton title:L(@"Cancel") run:^{ MGEndSheet(sheet); answer(NO); }];
    sheet = MGSheet(parent, @"iphone", [NSString stringWithFormat:L(@"Delete files from the phone %@?"), erase.journal.phoneName], content, NSMakeSize(500, 100), @[erases, cancel]);
    erases.keyEquivalent = @"";
    erases.bezelColor = nil;
    cancel.keyEquivalent = @"\r";
    if (theme.dialog && !theme.dark) cancel.bezelColor = [theme selection:NULL];
    MGWarnOn(erases);
    [sheet makeFirstResponder:cancel];
    [sheet.contentView layoutSubtreeIfNeeded];   // only now it is known how many lines the texts have
    [sheet setContentSize:NSMakeSize(500, sheet.contentView.fittingSize.height)];
}

#pragma mark The report

/// For spreadsheets. The mark at the beginning tells them that the text is UTF-8.
static NSData *Table(NSArray<NSArray<NSString *> *> *rows) {
    NSMutableString *all = [NSMutableString stringWithString:@"\uFEFF"];
    for (NSArray<NSString *> *row in rows) {
        for (NSString *text in row) {
            // A name must not become a formula.
            NSString *guard = text.length && [@"=+-@" containsString:[text substringToIndex:1]] ? @"'" : @"";
            [all appendFormat:@"%@\"%@%@\"", text == row[0] ? @"" : @",", guard, [text stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""]];
        }
        [all appendString:@"\r\n"];
    }
    return [all dataUsingEncoding:NSUTF8StringEncoding];
}

void MGPhoneReport(NSWindow *parent, MGImport *import, BOOL onlyFailed) {
    NSArray<NSString *> *kinds = @[L(@"Copied and verified"), L(@"Copied"), L(@"Already there"), L(@"Same as another file"), L(@"Not copied"), L(@"Deleted from the phone"), L(@"Staying on the phone"), L(@"Not known")];
    enum { Failed = 4 };
    NSMutableArray<NSMutableArray *> *byKind = [NSMutableArray array];
    for (NSUInteger k = 0; k < kinds.count; k++) [byKind addObject:[NSMutableArray array]];
    NSMutableArray *all = [NSMutableArray array];
    for (MGCopy *c in import.journal.copies) {
        int kind = Failed;
        NSNumber *against = import.erase.staying[@(c->number)];
        switch (c->state) {
            case MGCopyCopied: kind = c->checkedNow ? 0 : 1; break;
            case MGCopyFound: kind = 2; break;
            case MGCopySame: kind = 3; break;
            case MGCopyDeleting: kind = 7; break;
            case MGCopyDeleted: kind = 5; break;
            default: break;
        }
        if (against && kind != Failed) kind = 6;
        NSString *more = kind == Failed ? c->why ?: L(@"Stopped. You can finish it later.") : kind == 6 ? MGWhyItStays(against.integerValue) : kind == 7 ? L(@"It will be known when the phone is connected again.") : c->place;
        NSArray *row = @[c->photo->path, c->photo->size < 0 ? @"" : MGFormatBytes(c->photo->size), kinds[kind], more ?: @""];
        [byKind[kind] addObject:row];
        [all addObject:row];
    }
    MGGrid *grid = [[MGGrid alloc] initWithColumns:@[L(@"Name"), L(@"Size"), L(@"Result"), L(@"Details")] widths:@[@290, @70, @150, @210] checkable:NO];
    grid.numbers = [NSIndexSet indexSetWithIndex:1];
    NSPopUpButton *filter = [NSPopUpButton new];
    filter.accessibilityLabel = L(@"Filter");
    [filter addItemWithTitle:L(@"All files")];
    filter.lastItem.representedObject = all;
    for (NSUInteger k = 0; k < kinds.count; k++) {
        if (!byKind[k].count) continue;
        [filter addItemWithTitle:[NSString stringWithFormat:@"%@ (%@)", kinds[k], MGFormatCount(byKind[k].count)]];
        filter.lastItem.representedObject = byKind[k];
        if (k == Failed && onlyFailed) [filter selectItem:filter.lastItem];
    }
    MGFieldWatcher *watcher = [MGFieldWatcher new];
    __weak NSPopUpButton *chosen = filter;
    __weak MGGrid *shown = grid;
    watcher.changed = ^{ shown.rows = chosen.selectedItem.representedObject; };
    filter.target = watcher;
    filter.action = @selector(toggled:);
    watcher.changed();
    NSStackView *content = MGColumn(@[filter, grid]);
    [grid.widthAnchor constraintEqualToAnchor:content.widthAnchor].active = YES;
    grid.leastHeight = 300;
    __block __weak NSWindow *sheet;
    MGButton *save = [MGButton title:L(@"Save…") run:^{
        NSSavePanel *panel = [NSSavePanel savePanel];
        panel.nameFieldStringValue = @"report.csv";
        [panel beginSheetModalForWindow:sheet completionHandler:^(NSModalResponse answer) {
            (void)watcher;   // lives as long as the sheet
            if (answer != NSModalResponseOK) return;
            __block NSError *error = nil;
            NSURL *to = panel.URL;
            MGBackground(^{ NSError *e = nil; if (![Table(all) writeToURL:to options:NSDataWritingAtomic error:&e]) error = e; }, ^{ if (error) MGShowError(sheet, error); });
        }];
    }];
    sheet = MGSheet(parent, @"list.bullet.rectangle", L(@"Report"), content, NSMakeSize(760, 460), @[save, [MGButton title:L(@"Close") run:^{ MGEndSheet(sheet); }]]);
}
