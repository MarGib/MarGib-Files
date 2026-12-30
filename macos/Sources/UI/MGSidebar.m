#import "MGSidebar.h"
#import "MGCloud.h"
#import "MGDirectory.h"
#import "MGGoTo.h"
#import "MGIcons.h"
#import "MGLocalization.h"
#import "MGPanel.h"
#import "MGPhone.h"
#import "MGPhoneSpace.h"
#import "MGVisuals.h"

@interface MGSpot : NSObject {
@public
    NSString *title, *symbol, *path;   // a heading has only a title, a disk no symbol
    BOOL disk, server, ejectable, bookmark, asked, imports;
    MGDisk kind;
    int64_t size, free;
    id<MGPhotoSource> phone;
    NSNumber *unfinished;   // which one
    MGProjectRow *project;
    BOOL projects;          // the heading above them
    BOOL clouds;            // the same
    MGCloud *cloud;
    NSString *lost;         // a cloud whose program is here, but whose folder is not known
}
@property (readonly) BOOL isHeading;
@property (readonly) BOOL hasGauge;      // how full it is: a disk, or an account that tells
@property (readonly) BOOL hasLine;       // one more line below the name
@property (readonly) double used;
@property (readonly) NSUInteger percent;
@property (readonly) NSString *usedText, *freeText;
@end
@implementation MGSpot
- (BOOL)isHeading { return !path && !imports && !unfinished && !project && !lost; }
- (BOOL)hasGauge { return disk || (cloud && size > 0); }
- (BOOL)hasLine { return lost || (cloud && !self.hasGauge && free >= 0); }
- (double)used { return size > 0 ? 1 - (double)free / size : 0; }
/// Full only when nothing is free, empty only when nothing is used.
- (NSUInteger)percent { return free >= size ? 0 : free <= 0 ? 100 : MIN(99, MAX(1, lround(self.used * 100))); }
- (NSString *)usedText { return [NSString stringWithFormat:L(@"Used: %@ of %@ (%@)"), MGFormatSpace(size - free, 0), MGFormatSpace(size, 0), [NSString stringWithFormat:@"%lu%%", self.percent]]; }
- (NSString *)freeText { return [NSString stringWithFormat:L(@"Free %@"), MGFormatSpace(free, 0)]; }
@end

static BOOL MGSame(id a, id b) { return a == b || [a isEqual:b]; }

@implementation MGProjectRow
/// Whether both look the same.
- (BOOL)looksLike:(MGProjectRow *)other {
    return self.isGone == other.isGone && [self.name isEqualToString:other.name] && [self.symbol isEqualToString:other.symbol] && MGSame(self.path, other.path) && MGSame(self.tip, other.tip) && MGSame(self.numbers, other.numbers);
}
@end

@implementation MGSpotRow
- (void)drawSelectionInRect:(NSRect)dirty {
    [[MGTheme.current.accent colorWithAlphaComponent:0.2] set];
    [[NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 10, 1) xRadius:8 yRadius:8] fill];
}
- (void)drawDraggingDestinationFeedbackInRect:(NSRect)dirty {
    [MGTheme.current.accent set];
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect(self.bounds, 11, 2) xRadius:7 yRadius:7];
    p.lineWidth = 2;
    [p stroke];
}
- (NSBackgroundStyle)interiorBackgroundStyle { return NSBackgroundStyleNormal; }
@end

/// Its explanation is made when it is shown, because the numbers change.
@interface MGCloudCell : NSView <NSViewToolTipOwner>
@property MGCloud *cloud;
@end
@implementation MGCloudCell
+ (instancetype)of:(MGCloud *)cloud { MGCloudCell *c = [MGCloudCell new]; c.cloud = cloud; return c; }
- (void)layout {
    [super layout];
    [self removeAllToolTips];
    [self addToolTipRect:self.bounds owner:self userData:NULL];
}
- (NSString *)view:(NSView *)view stringForToolTip:(NSToolTipTag)tag point:(NSPoint)point userData:(void *)data {
    MGCloud *c = self.cloud;
    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithObject:c.title];
    if (c.account && ![c.title hasSuffix:c.account]) [lines addObject:c.account];
    [lines addObject:c.path.stringByAbbreviatingWithTildeInPath];
    [lines addObject:c.free >= 0 ? [NSString stringWithFormat:L(@"%@ free in the account"), MGFormatSpace(c.free, 0)] : L(@"How much is free in the account is not known.")];
    int64_t free = 0;
    // The disk of the home folder: it is always awake.
    if (!c.isDisk && [MGDirectory spaceAt:NSHomeDirectory() free:&free]) [lines addObject:[NSString stringWithFormat:L(@"On this computer %@ are free."), MGFormatSpace(free, 0)]];
    return [lines componentsJoinedByString:@"\n"];
}
@end

@implementation MGSidebar {
    NSTableView *_table;
    NSArray<MGSpot *> *_spots;
    NSString *_shown;
    NSTimer *_clock;
    __weak NSMenu *_disksMenu;
    void (^_diskChosen)(NSString *);
}

enum { HeadingHeight = 26, PlaceHeight = 29, DiskHeight = 74, SideInset = 18 };

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _table = [NSTableView new];
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"place"];
    column.resizingMask = NSTableColumnAutoresizingMask;
    [_table addTableColumn:column];
    _table.headerView = nil;
    _table.style = NSTableViewStyleFullWidth;
    _table.rowSizeStyle = NSTableViewRowSizeStyleDefault;   // small, medium or large, as chosen in System Settings
    _table.backgroundColor = NSColor.clearColor;
    _table.intercellSpacing = NSZeroSize;
    _table.refusesFirstResponder = YES;   // the keyboard belongs to the panels
    _table.dataSource = self;
    _table.delegate = self;
    _table.target = self;
    _table.action = @selector(clicked:);
    _table.menu = [NSMenu new];
    _table.menu.delegate = self;
    _table.accessibilityLabel = L(@"Sidebar");
    [_table registerForDraggedTypes:@[NSPasteboardTypeFileURL, MGServerPaths]];
    NSScrollView *scroll = [NSScrollView new];
    scroll.documentView = _table;
    scroll.drawsBackground = NO;
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:scroll];
    __weak MGSidebar *me = self;
    MGButton *version = [MGButton title:@"MarGib Files " @MG_VERSION run:^{ if (me.versionPressed) me.versionPressed(); }];
    version.bordered = NO;
    version.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    version.contentTintColor = MGTheme.current.dim;
    version.toolTip = L(@"Check for Updates…");
    version.refusesFirstResponder = YES;
    [version setContentCompressionResistancePriority:1 forOrientation:NSLayoutConstraintOrientationHorizontal];
    version.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:version];
    [NSLayoutConstraint activateConstraints:@[
        [scroll.leadingAnchor constraintEqualToAnchor:self.leadingAnchor], [scroll.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:self.topAnchor], [scroll.bottomAnchor constraintEqualToAnchor:version.topAnchor constant:-4],
        [version.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:SideInset], [version.trailingAnchor constraintLessThanOrEqualToAnchor:self.trailingAnchor constant:-SideInset],
        [version.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-8]]];
    [self reload];
    _clock = [NSTimer scheduledTimerWithTimeInterval:8 repeats:YES block:^(NSTimer *t) { if (me.window.occlusionState & NSWindowOcclusionStateVisible) { [me measure]; if (me.seen) me.seen(); } }];
    _clock.tolerance = 3;
    return self;
}
- (void)dealloc { [_clock invalidate]; }

static MGSpot *Spot(NSString *title, NSString *symbol, NSString *path) {
    MGSpot *s = [MGSpot new];
    s->title = title;
    s->symbol = symbol;
    s->path = path;
    return s;
}

- (void)setPhones:(NSArray *)phones { _phones = phones.copy; [self reload]; }
- (void)setServers:(NSArray<MGServer *> *)servers {
    if ([servers isEqualToArray:_servers ?: @[]]) return;
    _servers = servers.copy;
    [self reload];
}
- (void)setProjects:(NSArray<MGProjectRow *> *)projects { NSArray *before = _projects ?: @[]; _projects = projects.copy; [self change:before to:_projects ?: @[]]; }
- (void)setBackups:(NSArray<MGProjectRow *> *)backups { NSArray *before = _backups ?: @[]; _backups = backups.copy; [self change:before to:_backups ?: @[]]; }
- (void)change:(NSArray<MGProjectRow *> *)before to:(NSArray<MGProjectRow *> *)now {
    BOOL same = before.count == now.count;
    for (NSUInteger i = 0; same && i < now.count; i++) same = MGSame(before[i].path, now[i].path) && MGSame(before[i].ident, now[i].ident);
    if (!same) { [self reload]; return; }
    // Other numbers only: nothing else is looked at again.
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    for (NSUInteger row = 0; row < _spots.count; row++) {
        NSUInteger i = _spots[row]->project ? [before indexOfObjectIdenticalTo:_spots[row]->project] : NSNotFound;
        if (i == NSNotFound) continue;
        _spots[row]->project = now[i];
        _spots[row]->title = now[i].name;
        if (![before[i] looksLike:now[i]]) [rows addIndex:row];
    }
    if (rows.count) [_table reloadDataForRowIndexes:rows columnIndexes:[NSIndexSet indexSetWithIndex:0]];
}
- (NSView *)viewOf:(NSString *)ident rect:(NSRect *)rect {
    for (NSUInteger row = 0; row < _spots.count; row++) if (ident && [_spots[row]->project.ident isEqualToString:ident]) {
        [_table scrollRowToVisible:row];
        *rect = [_table rectOfRow:row];
        return _table;
    }
    return nil;
}
- (void)setUnfinished:(NSArray *)unfinished { _unfinished = unfinished.copy; [self reload]; }

- (void)reload {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<MGSpot *> *all = [NSMutableArray array];
    void (^section)(NSString *, NSArray<MGSpot *> *) = ^(NSString *title, NSArray<MGSpot *> *spots) {
        if (!spots.count) return;
        [all addObject:Spot(title, nil, nil)];
        [all addObjectsFromArray:spots];
    };
    NSString *home = NSHomeDirectory();
    NSMutableArray<MGSpot *> *spots = [NSMutableArray arrayWithObject:Spot([fm displayNameAtPath:home], @"house.fill", home)];
    for (NSString *e in @[@"Desktop", @"Downloads", @"Documents", @"Pictures", @"Music", @"Movies"]) {
        NSString *path = [home stringByAppendingPathComponent:e];
        if ([fm fileExistsAtPath:path]) [spots addObject:Spot(MGDisplayName(path), MGFolderSymbol(home, e), path)];
    }
    if ([fm fileExistsAtPath:@"/Applications"]) [spots addObject:Spot(MGDisplayName(@"/Applications"), MGFolderSymbol(@"/", @"Applications"), @"/Applications")];
    section(L(@"Places"), spots);

    spots = [NSMutableArray array];
    for (NSString *path in MGBookmarks.paths) {
        MGSpot *s = Spot([MGBookmarks nameOf:path] ?: MGFolderName(path), @"star.fill", path);
        s->bookmark = YES;
        [spots addObject:s];
    }
    section(L(@"Bookmarks"), spots);

    spots = [NSMutableArray array];
    for (MGProjectRow *p in _projects) {
        MGSpot *s = Spot(p.name, p.symbol, p.path);
        s->project = p;
        [spots addObject:s];
    }
    section(L(@"My Projects"), spots);
    if (spots.count) all[all.count - spots.count - 1]->projects = YES;

    spots = [NSMutableArray array];
    NSMutableSet<NSString *> *accounts = [NSMutableSet set];   // disks that are clouds
    for (MGCloud *c in MGClouds.shared.all) if (c.isDisk) [accounts addObject:c.path];
    for (MGCloud *c in MGClouds.shared.shown) {
        MGSpot *s = Spot(c.title, [c.service isEqualToString:@"iCloud Drive"] ? @"icloud.fill" : @"cloud.fill", c.path);
        s->cloud = c;
        s->size = MAX(0, c.size);
        s->free = c.free;
        [spots addObject:s];
    }
    for (NSString *service in MGClouds.shared.lost) {
        MGSpot *s = Spot([NSString stringWithFormat:L(@"%@: Choose a Folder…"), service], @"cloud", nil);
        s->lost = service;
        [spots addObject:s];
    }
    section(L(@"Clouds"), spots);
    if (spots.count) all[all.count - spots.count - 1]->clouds = YES;

    spots = [NSMutableArray array];
    for (MGProjectRow *b in _backups) {
        MGSpot *s = Spot(b.name, b.symbol, nil);
        s->project = b;
        [spots addObject:s];
    }
    section(L(@"Backups"), spots);

    MGSpot *import = Spot(L(@"Photo Import"), @"square.and.arrow.down.on.square", nil);
    import->imports = YES;
    spots = [NSMutableArray arrayWithObject:import];
    for (id<MGPhotoSource> phone in _phones) {
        MGSpot *s = Spot(phone.name, nil, [MGPhoneSpace keyOf:phone.identity]);
        s->phone = phone;
        [spots addObject:s];
    }
    for (NSUInteger i = 0; i < _unfinished.count; i++) {
        MGSpot *s = Spot([NSString stringWithFormat:L(@"Finish: %@"), _unfinished[i]], @"arrow.clockwise", nil);
        s->unfinished = @(i);
        [spots addObject:s];
    }
    section(L(@"Phones"), spots);

    spots = [NSMutableArray array];
    for (MGServer *server in _servers) {
        MGSpot *s = Spot(server.title, @"network", server.key);
        s->server = YES;
        [spots addObject:s];
    }
    section(L(@"Servers"), spots);

    NSMutableArray<MGSpot *> *disks = [NSMutableArray array];
    for (NSURL *url in [fm mountedVolumeURLsIncludingResourceValuesForKeys:nil options:NSVolumeEnumerationSkipHiddenVolumes]) {
        if ([accounts containsObject:url.path]) continue;
        BOOL root = [url.path isEqualToString:@"/"];
        MGSpot *s = Spot(MGDisplayName(url.path), nil, url.path);
        s->kind = MGDiskKind(url.path);
        s->disk = YES;
        s->ejectable = !root;
        for (MGSpot *old in _spots) if (old->disk && [old->path isEqualToString:s->path]) { s->size = old->size; s->free = old->free; }   // until the disk answers
        [disks addObject:s];
    }
    section(L(@"Disks"), disks);
    _spots = all;
    [_table reloadData];
    [self showPath:_shown];

    [self measure];
}

- (NSArray<NSArray<NSString *> *> *)disks {
    NSMutableArray *all = [NSMutableArray array];
    for (MGSpot *s in _spots) if (s->disk) [all addObject:@[s->title, s->path]];
    return all;
}

- (void)measure {
    __weak MGSidebar *me = self;
    for (MGSpot *s in _spots) {
        if (!s->disk || s->asked) continue;
        s->asked = YES;   // a sleeping or distant disk may take its time to answer, and holds up no other
        __block int64_t size = 0, free = 0;
        MGBackground(^{ size = [MGDirectory spaceAt:s->path free:&free]; }, ^{
            NSString *before = s->size ? [s.usedText stringByAppendingString:s.freeText] : @"";
            s->asked = NO;
            s->size = size;
            s->free = free;
            MGSidebar *bar = me;
            NSUInteger row = bar ? [bar->_spots indexOfObjectIdenticalTo:s] : NSNotFound;
            if (row != NSNotFound) [bar nameDisks];
            if (row != NSNotFound && ![before isEqualToString:size ? [s.usedText stringByAppendingString:s.freeText] : @""])
                [bar->_table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:row] columnIndexes:[NSIndexSet indexSetWithIndex:0]];
        });
    }
}

static NSImage *PhoneIcon(MGSpot *s, CGFloat side) { return MGPhoneIcon([(id)s->phone respondsToSelector:@selector(isCamera)] && ((MGPhone *)s->phone).isCamera, side); }

static BOOL IsInside(NSString *path, NSString *folder) {
    return [path isEqualToString:folder] || [folder isEqualToString:@"/"] || [path hasPrefix:[folder stringByAppendingString:@"/"]];
}

- (NSMenu *)disksMenuFor:(NSString *)path chosen:(void (^)(NSString *))chosen {
    NSMenu *menu = [NSMenu new];
    menu.autoenablesItems = NO;
    menu.delegate = self;
    menu.font = [NSFont menuFontOfSize:0];
    NSMenuItem *present = nil;
    for (MGSpot *s in _spots) {
        if (!s->disk) continue;
        NSMenuItem *item = [menu addItemWithTitle:s->title action:@selector(diskChosen:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = s;
        MGMenuImage(item, MGDiskIcon(s->kind, 18));
        if (path && IsInside(path, s->path) && s->path.length > (present ? ((MGSpot *)present.representedObject)->path.length : 0)) present = item;
    }
    BOOL line = NO;
    for (MGSpot *s in _spots) {
        if (!s->cloud) continue;
        if (!line) [menu addItem:NSMenuItem.separatorItem];
        line = YES;
        NSMenuItem *item = [menu addItemWithTitle:s->title action:@selector(diskChosen:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = s;
        MGMenuImage(item, MGGlyphIcon(s->symbol, MGTheme.current.accent, 18));
        if (path && IsInside(path, s->path)) present = item;
    }
    if (_phones.count) [menu addItem:NSMenuItem.separatorItem];
    for (MGSpot *s in _spots) {
        if (!s->phone) continue;
        NSMenuItem *item = [menu addItemWithTitle:s->title action:@selector(diskChosen:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = s;
        MGMenuImage(item, PhoneIcon(s, 18));
        if (path && IsInside(path, s->path)) present = item;
    }
    if (_servers.count) [menu addItem:NSMenuItem.separatorItem];
    for (MGSpot *s in _spots) {
        if (!s->server) continue;
        NSMenuItem *item = [menu addItemWithTitle:s->title action:@selector(diskChosen:) keyEquivalent:@""];
        item.target = self;
        item.representedObject = s;
        MGMenuImage(item, MGGlyphIcon(@"network", MGTheme.current.accent, 18));
        if (path && IsInside(path, s->path)) present = item;
    }
    present.state = NSControlStateValueOn;
    _disksMenu = menu;
    _diskChosen = chosen;
    [self nameDisksWithBright:nil];
    [self measure];
    return menu;
}
- (void)diskChosen:(NSMenuItem *)item { _diskChosen(((MGSpot *)item.representedObject)->path); }

/// The name on the left and the free space on the right. A disk that does not answer has only its name.
- (void)nameDisks { [self nameDisksWithBright:_disksMenu.highlightedItem]; }
- (void)menu:(NSMenu *)menu willHighlightItem:(NSMenuItem *)item { if (menu == _disksMenu) [self nameDisksWithBright:item]; }
- (void)nameDisksWithBright:(NSMenuItem *)bright {
    NSMenu *menu = _disksMenu;
    if (!menu) return;
    NSDictionary *font = @{ NSFontAttributeName: menu.font };
    CGFloat names = 0, numbers = 0;
    for (NSMenuItem *item in menu.itemArray) {
        MGSpot *s = item.representedObject;
        if (!s) continue;   // the line above the phones
        names = MAX(names, [s->title sizeWithAttributes:font].width);
        if (s->disk || s->cloud.free > 0) numbers = MAX(numbers, [s.freeText sizeWithAttributes:font].width);   // room for it also before the first answer
    }
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    style.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentRight location:ceil(names + numbers) + 32 options:@{}]];
    for (NSMenuItem *item in menu.itemArray) {
        MGSpot *s = item.representedObject;
        if (!s) continue;
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:s->title attributes:font];
        if (s->size || s->cloud.free > 0) [text appendAttributedString:[[NSAttributedString alloc] initWithString:[@"\t" stringByAppendingString:s.freeText] attributes:@{ NSFontAttributeName: menu.font, NSForegroundColorAttributeName: item == bright ? NSColor.selectedMenuItemTextColor : NSColor.secondaryLabelColor }]];
        [text addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, text.length)];
        if (![item.attributedTitle isEqualToAttributedString:text]) item.attributedTitle = text;
    }
}

- (void)showPath:(NSString *)path {
    _shown = path;
    NSInteger best = -1;
    for (NSUInteger i = 0; i < _spots.count; i++) {
        NSString *p = _spots[i]->path;
        if (!p || !path) continue;
        if (IsInside(path, p) && (best < 0 || p.length > _spots[best]->path.length)) best = i;
    }
    if (best < 0) [_table deselectAll:nil];
    else [_table selectRowIndexes:[NSIndexSet indexSetWithIndex:best] byExtendingSelection:NO];
}

- (void)clicked:(id)sender {
    NSInteger row = _table.clickedRow;
    if (row >= 0 && _spots[row]->project.run) _spots[row]->project.run();
    else if (row >= 0 && _spots[row]->imports) self.phoneChosen(nil);
    else if (row >= 0 && _spots[row]->lost) self.addCloud(_spots[row]->lost);
    else if (row >= 0 && _spots[row]->unfinished) self.finishChosen(_spots[row]->unfinished.unsignedIntegerValue);
    else if (row >= 0 && _spots[row]->path) self.opened(_spots[row]->path, (NSEvent.modifierFlags & NSEventModifierFlagOption) != 0);
    [self showPath:_shown];   // the panel says when it is there
}

- (void)eject:(MGSpot *)spot {
    __weak MGSidebar *me = self;
    [NSFileManager.defaultManager unmountVolumeAtURL:[NSURL fileURLWithPath:spot->path] options:NSFileManagerUnmountAllPartitionsAndEjectDisk completionHandler:^(NSError *error) {
        if (error) dispatch_async(dispatch_get_main_queue(), ^{ if (me.failed) me.failed(error); });
    }];
}

#pragma mark Table

- (NSInteger)numberOfRowsInTableView:(NSTableView *)t { return _spots.count; }
/// -1 small, 0 medium, 1 large.
- (int)step { return _table.effectiveRowSizeStyle == NSTableViewRowSizeStyleSmall ? -1 : _table.effectiveRowSizeStyle == NSTableViewRowSizeStyleLarge ? 1 : 0; }
- (CGFloat)tableView:(NSTableView *)t heightOfRow:(NSInteger)row {
    return _spots[row].isHeading ? HeadingHeight : _spots[row].hasGauge ? DiskHeight + self.step * 7 : PlaceHeight + self.step * 4 + (_spots[row].hasLine ? 15 : 0);
}
- (BOOL)tableView:(NSTableView *)t shouldSelectRow:(NSInteger)row { return !_spots[row].isHeading; }
- (NSTableRowView *)tableView:(NSTableView *)t rowViewForRow:(NSInteger)row { return [MGSpotRow new]; }

- (NSView *)tableView:(NSTableView *)t viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    MGSpot *s = _spots[row];
    MGTheme *theme = MGTheme.current;
    NSView *cell = s->cloud ? [MGCloudCell of:s->cloud] : [NSView new];
    NSTextField *title = MGLabel(s->lost ?: s->title, s.isHeading ? theme.dim : theme.text);
    title.font = [NSFont systemFontOfSize:s.isHeading ? 11 : 13 + self.step * 2 weight:s.isHeading ? NSFontWeightSemibold : NSFontWeightRegular];
    title.lineBreakMode = NSLineBreakByTruncatingTail;
    title.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:title];
    if (s.isHeading) {
        [NSLayoutConstraint activateConstraints:@[[title.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:SideInset],
            [title.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-8], [title.bottomAnchor constraintEqualToAnchor:cell.bottomAnchor constant:-4]]];
        return cell;
    }
    if (!s->cloud) cell.toolTip = s->project ? s->project.tip : s->lost ? [NSString stringWithFormat:L(@"%@ is installed, but its folder is not visible. Start its program, or click to add the folder."), s->lost] : s->imports ? L(@"Copy photos and videos…") : s->phone ? s->title : [MGServerSpace at:s->path] ? [[MGServerSpace at:s->path] addressOf:s->path] : s->unfinished ? L(@"Goes on with copying from where it stopped") : s->size ? [@[s->path, s.usedText, s.freeText] componentsJoinedByString:@"\n"] : s->path;
    CGFloat side = 20 + self.step * 3;
    NSImageView *icon = [NSImageView imageViewWithImage:s->phone ? PhoneIcon(s, side + 2) : s->disk ? MGDiskIcon(s->kind, side + 2) : s->unfinished || s->imports || s->server || s->project || [s->symbol containsString:@"cloud"] ? MGGlyphIcon(s->symbol, theme.accent, side)
                                                                    : MGFolderIcon(s->symbol, theme.accent, side)];
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:icon];
    NSLayoutXAxisAnchor *end = cell.trailingAnchor;
    CGFloat gap = SideInset;
    if (s->project.isGone) icon.alphaValue = title.alphaValue = 0.45;
    if (s->project.numbers.count) {
        NSMutableAttributedString *text = [NSMutableAttributedString new];
        for (NSString *number in s->project.numbers) {
            if (text.length) [text appendAttributedString:[[NSAttributedString alloc] initWithString:@"  "]];
            [text appendAttributedString:[[NSAttributedString alloc] initWithString:number attributes:@{ NSForegroundColorAttributeName: [number isEqualToString:@"●"] ? [theme ink:theme.good] : [number hasPrefix:@"●"] || [number isEqualToString:@"!"] ? [theme ink:theme.warn] : theme.text }]];
        }
        [text addAttribute:NSFontAttributeName value:[NSFont monospacedDigitSystemFontOfSize:11 + self.step weight:NSFontWeightSemibold] range:NSMakeRange(0, text.length)];
        NSTextField *numbers = [NSTextField labelWithAttributedString:text];
        numbers.accessibilityElement = NO;   // the name has them as its help
        numbers.translatesAutoresizingMaskIntoConstraints = NO;
        [numbers setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
        [cell addSubview:numbers];
        [numbers.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-SideInset].active = YES;
        [numbers.centerYAnchor constraintEqualToAnchor:title.centerYAnchor].active = YES;
        title.accessibilityHelp = s->project.tip;
        end = numbers.leadingAnchor;
        gap = 8;
    }
    if (s->ejectable || s->server) {
        __weak MGSidebar *me = self;
        MGButton *eject = [MGButton symbol:@"eject.fill" tip:s->server ? L(@"Disconnect") : L(@"Eject") run:^{ if (s->server) me.disconnected(s->path); else [me eject:s]; }];
        eject.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:eject];
        [eject.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-14].active = YES;
        [eject.centerYAnchor constraintEqualToAnchor:title.centerYAnchor].active = YES;
        end = eject.leadingAnchor;
        gap = 4;
    }
    [NSLayoutConstraint activateConstraints:@[
        [icon.centerXAnchor constraintEqualToAnchor:cell.leadingAnchor constant:SideInset + 10], [icon.centerYAnchor constraintEqualToAnchor:title.centerYAnchor constant:s.hasGauge ? 5 : 0],
        [title.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:SideInset + 28], [title.trailingAnchor constraintLessThanOrEqualToAnchor:end constant:-gap],
        s.hasGauge || s.hasLine ? [title.topAnchor constraintEqualToAnchor:cell.topAnchor constant:6] : [title.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor]]];
    NSTextField *(^line)(NSString *) = ^(NSString *text) {
        NSTextField *f = MGLabel(text, MGFade(theme.text, 0.85));   // also on the coloured row of the present disk
        f.font = [NSFont monospacedDigitSystemFontOfSize:11 + self.step weight:NSFontWeightRegular];
        f.allowsDefaultTighteningForTruncation = YES;
        f.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:f];
        return f;
    };
    if (s.hasLine) {
        NSTextField *free = line(s->lost ? L(@"Add a Cloud Folder…") : s.freeText);
        if (!s->lost) free.accessibilityLabel = [NSString stringWithFormat:L(@"%@ free in the account"), MGFormatSpace(s->free, 0)];
        [NSLayoutConstraint activateConstraints:@[[free.leadingAnchor constraintEqualToAnchor:title.leadingAnchor], [free.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:1],
            [free.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-SideInset]]];
    }
    if (s.hasGauge) {
        MGGauge *gauge = [MGGauge new];
        gauge.fraction = s.used;
        gauge.translatesAutoresizingMaskIntoConstraints = NO;
        [cell addSubview:gauge];
        [NSLayoutConstraint activateConstraints:@[[gauge.leadingAnchor constraintEqualToAnchor:title.leadingAnchor], [gauge.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-SideInset - (s->size ? 34 + self.step * 3 : 0)],
            [gauge.topAnchor constraintEqualToAnchor:title.bottomAnchor constant:5], [gauge.heightAnchor constraintEqualToConstant:4]]];
        if (!s->size) return cell;
        NSTextField *used = line([NSString stringWithFormat:@"%@ / %@", MGFormatSpace(s->size - s->free, s->size), MGFormatSpace(s->size, 0)]);
        NSTextField *percent = line([NSString stringWithFormat:@"%lu%%", s.percent]), *free = line(s.freeText);
        used.accessibilityLabel = s.usedText;
        percent.accessibilityElement = NO;   // the line below says it
        [NSLayoutConstraint activateConstraints:@[
            [used.leadingAnchor constraintEqualToAnchor:title.leadingAnchor], [used.topAnchor constraintEqualToAnchor:gauge.bottomAnchor constant:5],
            [used.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-SideInset],
            [percent.trailingAnchor constraintEqualToAnchor:cell.trailingAnchor constant:-SideInset], [percent.centerYAnchor constraintEqualToAnchor:gauge.centerYAnchor],
            [free.leadingAnchor constraintEqualToAnchor:title.leadingAnchor], [free.topAnchor constraintEqualToAnchor:used.bottomAnchor constant:1],
            [free.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor constant:-SideInset]]];
    }
    return cell;
}

#pragma mark Drop and menu

static NSArray<NSString *> *DroppedPaths(id<NSDraggingInfo> info) {
    return MGPathsOn(info.draggingPasteboard);
}
static BOOL WantsMove(void) { return (NSEvent.modifierFlags & (NSEventModifierFlagShift | NSEventModifierFlagCommand)) != 0; }

- (NSDragOperation)tableView:(NSTableView *)t validateDrop:(id<NSDraggingInfo>)info proposedRow:(NSInteger)row proposedDropOperation:(NSTableViewDropOperation)operation {
    if (operation != NSTableViewDropOn || row < 0 || row >= (NSInteger)_spots.count || !_spots[row]->path || _spots[row]->phone) return NSDragOperationNone;
    for (NSString *path in DroppedPaths(info)) if ([path.stringByDeletingLastPathComponent isEqualToString:_spots[row]->path]) return NSDragOperationNone;
    return WantsMove() ? NSDragOperationMove : NSDragOperationCopy;
}

- (BOOL)tableView:(NSTableView *)t acceptDrop:(id<NSDraggingInfo>)info row:(NSInteger)row dropOperation:(NSTableViewDropOperation)operation {
    NSArray<NSString *> *paths = DroppedPaths(info);
    if (!paths.count) return NO;
    self.dropped(paths, _spots[row]->path, WantsMove());
    return YES;
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    if (menu != _table.menu) return;
    [menu removeAllItems];
    NSInteger row = _table.clickedRow;
    if (row >= 0 && _spots[row]->projects && self.projectCommands) self.projectCommands(menu);
    if (row >= 0 && _spots[row]->clouds) {
        NSMenuItem *item = [menu addItemWithTitle:L(@"Add a Cloud Folder…") action:@selector(addCloudFolder:) keyEquivalent:@""];
        item.target = self;
        MGMenuImage(item, MGSymbol(@"plus", nil));
    }
    if (row >= 0 && _spots[row]->project.run && _spots[row]->project.commands) _spots[row]->project.commands(menu);
    if (row < 0 || _spots[row].isHeading || _spots[row]->project.run) return;
    NSMenuItem *(^add)(NSString *, NSString *, SEL) = ^(NSString *title, NSString *symbol, SEL action) {
        NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
        MGMenuImage(item, MGSymbol(symbol, nil));
        item.target = self;
        item.representedObject = self->_spots[row];
        return item;
    };
    if (_spots[row]->unfinished) return;
    if (_spots[row]->lost) { add(L(@"Add a Cloud Folder…"), @"plus", @selector(addCloudFolder:)); add(L(@"Hide in the Sidebar"), @"eye.slash", @selector(leaveLost:)); return; }
    if (_spots[row]->phone || _spots[row]->imports) add(L(@"Copy photos and videos…"), @"square.and.arrow.down.on.square", @selector(copyPhotos:));
    if (_spots[row]->imports) return;
    add(L(@"Open"), @"arrow.up.forward.square", @selector(openHere:));
    add(L(@"Open in the Other Panel"), @"rectangle.righthalf.inset.filled", @selector(openThere:));
    if (_spots[row]->project.commands) _spots[row]->project.commands(menu);
    if (_spots[row]->bookmark) {
        add(L(@"Rename Bookmark…"), @"pencil", @selector(renameBookmark:));
        add(L(@"Remove from Bookmarks"), @"star.slash", @selector(removeBookmark:));
    }
    if (_spots[row]->cloud) add(_spots[row]->cloud.isAdded ? L(@"Remove from the Sidebar") : L(@"Hide in the Sidebar"), @"eye.slash", @selector(leaveCloud:));
    if (_spots[row]->server) add(L(@"Disconnect"), @"xmark.circle", @selector(disconnectItem:));
    if (_spots[row]->ejectable) add(L(@"Eject"), @"eject", @selector(ejectItem:));
}
- (void)addCloudFolder:(NSMenuItem *)item { if (self.addCloud) self.addCloud(((MGSpot *)item.representedObject)->lost); }
- (void)leaveLost:(NSMenuItem *)item { [MGClouds.shared forgetLost:((MGSpot *)item.representedObject)->lost]; }
- (void)leaveCloud:(NSMenuItem *)item {
    MGCloud *cloud = ((MGSpot *)item.representedObject)->cloud;
    if (cloud.isAdded) { [MGClouds.shared remove:cloud]; return; }
    [MGClouds.shared hide:cloud hidden:YES];
    if (self.cloudHidden) self.cloudHidden();
}
- (void)copyPhotos:(NSMenuItem *)item { self.phoneChosen(((MGSpot *)item.representedObject)->phone); }
- (void)openHere:(NSMenuItem *)item { self.opened(((MGSpot *)item.representedObject)->path, NO); }
- (void)openThere:(NSMenuItem *)item { self.opened(((MGSpot *)item.representedObject)->path, YES); }
- (void)disconnectItem:(NSMenuItem *)item { self.disconnected(((MGSpot *)item.representedObject)->path); }
- (void)ejectItem:(NSMenuItem *)item { [self eject:item.representedObject]; }
- (void)renameBookmark:(NSMenuItem *)item { self.renamed(((MGSpot *)item.representedObject)->path); }
- (void)removeBookmark:(NSMenuItem *)item {
    NSMutableArray *saved = [MGBookmarks.paths mutableCopy];
    [saved removeObject:((MGSpot *)item.representedObject)->path];
    MGBookmarks.paths = saved;
    [self reload];
}
@end
