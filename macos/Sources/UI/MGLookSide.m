#import "MGLookSide.h"
#import "MGLocalization.h"
#import "MGMain.h"
#import "MGPanel.h"
#import "MGReadDoc.h"
#import "MGServerSpace.h"
#import "MGVisuals.h"
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>

/// Small pictures and lengths of the files that can be seen, the last ones asked for first.
@interface MGLookSmall : NSObject { @public CGImageRef image; double seconds; NSString *key; }
@end
@implementation MGLookSmall
- (void)dealloc { CGImageRelease(image); }
@end

@interface MGLookThumbs : NSObject
@property BOOL isFar;
@property (copy) MGBlock arrived;
/// Whether anybody still sees the file.
@property (copy) BOOL (^isSeen)(NSString *path);
- (MGLookSmall *)of:(MGItem *)item;
- (MGLookSmall *)known:(NSString *)path;
@end

@implementation MGLookThumbs {
    NSMutableDictionary<NSString *, MGLookSmall *> *_known;
    NSMutableArray<NSString *> *_order;             // the oldest first
    NSMutableArray<MGItem *> *_waiting;
    NSMutableSet<NSString *> *_running;
    BOOL _tooSlow;
}
enum { MostKept = 200, AtOnce = 2 };
enum { Head = 44, Extra = 26, RowHeight = 56, PictureWide = 66, PictureHigh = 44 };

- (instancetype)init {
    if (!(self = [super init])) return nil;
    _known = [NSMutableDictionary dictionary];
    _order = [NSMutableArray array];
    _waiting = [NSMutableArray array];
    _running = [NSMutableSet set];
    return self;
}

- (MGLookSmall *)known:(NSString *)path { return _known[path]; }

- (MGLookSmall *)of:(MGItem *)item {
    NSString *path = item.path;
    MGLookSmall *small = _known[path];
    if (small && [small->key isEqualToString:[self keyOf:item]]) return small;
    // Nothing is fetched for a small picture, neither from a cloud nor from a server or a phone.
    if (item->isRemote || item->inCloud || _tooSlow || [_running containsObject:path]) return small;
    [_waiting removeObjectIdenticalTo:item];
    [_waiting addObject:item];
    if (_waiting.count > 60) [_waiting removeObjectAtIndex:0];
    [self performSelector:@selector(next) withObject:nil afterDelay:0];
    return small;
}

- (NSString *)keyOf:(MGItem *)item { return [NSString stringWithFormat:@"%lld %ld", item->size, item->modified]; }

- (void)next {
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(next) object:nil];
    while (_waiting.count && _running.count < (self.isFar ? 1 : AtOnce) && !_tooSlow) {
        MGItem *item = _waiting.lastObject;
        [_waiting removeLastObject];
        if (self.isSeen && !self.isSeen(item.path)) continue;
        [self make:item];
    }
}

- (void)make:(MGItem *)item {
    NSString *path = item.path, *key = [self keyOf:item];
    [_running addObject:path];
    CFAbsoluteTime began = CFAbsoluteTimeGetCurrent();
    BOOL timed = item->kind == MGKindVideo || item->kind == MGKindAudio;
    void (^done)(CGImageRef, double) = ^(CGImageRef image, double seconds) {
        CGImageRetain(image);
        dispatch_async(dispatch_get_main_queue(), ^{
            MGLookSmall *small = [MGLookSmall new];
            small->image = image;
            small->seconds = seconds;
            small->key = key;
            self->_known[path] = small;
            [self->_order removeObject:path];
            [self->_order addObject:path];
            if (self->_order.count > MostKept) { [self->_known removeObjectForKey:self->_order[0]]; [self->_order removeObjectAtIndex:0]; }
            [self->_running removeObject:path];
            if (self.isFar && CFAbsoluteTimeGetCurrent() - began > 2) self->_tooSlow = YES;
            if (self.arrived) self.arrived();
            [self next];
        });
    };
    if ([MGBook reads:item->name]) {   // macOS knows no covers of books
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ CGImageRef cover = MGCoverPicture(path, 2 * PictureWide); done(cover, 0); CGImageRelease(cover); });
        return;
    }
    QLThumbnailGenerationRequest *request = [[QLThumbnailGenerationRequest alloc] initWithFileAtURL:[NSURL fileURLWithPath:path] size:CGSizeMake(66, 66) scale:2
                                                                                 representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
    [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:request completionHandler:^(QLThumbnailRepresentation *picture, NSError *error) {
        CGImageRef image = picture.CGImage;
        if (!timed) { done(image, 0); return; }
        CGImageRetain(image);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ done(image, [MGMedia secondsOf:path]); CGImageRelease(image); });
    }];
}
@end

#pragma mark -

/// Its content begins at the top.
@interface MGLookClip : NSClipView
@end
@implementation MGLookClip
- (BOOL)isFlipped { return YES; }
@end

@implementation MGLookSide {
    NSSegmentedControl *_tabs;
    NSTextField *_chosen;
    MGPlate *_ground;
    MGButton *_all;
    MGLookThumbs *_thumbs;
    NSScrollView *_details;
    NSStackView *_rows;
    MGItem *_told;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    __weak MGLookSide *me = self;
    MGTheme *theme = MGTheme.current;
    MGPlate *ground = _ground = [MGPlate color:theme.chrome radius:0];
    ground.frame = self.bounds;
    ground.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self addSubview:ground];
    _tabs = [NSSegmentedControl segmentedControlWithLabels:@[L(@"Files"), L(@"Details")] trackingMode:NSSegmentSwitchTrackingSelectOne target:self action:@selector(choose:)];
    _tabs.accessibilityLabel = [NSString stringWithFormat:@"%@, %@", L(@"Files"), L(@"Details")];
    _tabs.selectedSegment = 0;
    _tabs.segmentDistribution = NSSegmentDistributionFillEqually;
    _tabs.refusesFirstResponder = YES;
    _chosen = MGLabel(@"", theme.dim);
    _chosen.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _all = [MGButton title:L(@"Show All") run:^{ if (me.wantsAll) me.wantsAll(); }];
    _all.controlSize = NSControlSizeSmall;
    _all.font = _chosen.font;
    _table = [MGGitList new];
    _table.rowHeight = RowHeight;
    _table.table.accessibilityLabel = L(@"Files");
    _table.draw = ^(NSUInteger row, MGGitRow how) { [me draw:row how:how]; };
    _table.tip = ^NSString *(NSUInteger row) { return [me at:row].item->name; };
    _table.spoken = ^NSString *(NSUInteger row) {
        MGItem *it = [me at:row].item;
        return it->inCloud ? [NSString stringWithFormat:@"%@, %@", it->name, L(@"only in the cloud|file")] : [NSString stringWithFormat:@"%@, %@", it->name, it.sizeText];
    };
    _table.menuFor = ^NSMenu *(NSUInteger row) { MGLookSide *s = me; if (row != s.list.index && s.picked) s.picked(row); return s.menuFor ? s.menuFor() : nil; };
    _table.chosen = ^{ MGLookSide *s = me; if (s.picked && s.table.selected >= 0) s.picked(s.table.selected); };
    _thumbs = [MGLookThumbs new];
    _thumbs.arrived = ^{ [me redraw]; };
    _thumbs.isSeen = ^BOOL(NSString *path) {
        MGLookSide *s = me;
        NSUInteger row = [s.list indexOf:path];
        return row != NSNotFound && NSLocationInRange(row, [s.table.table rowsInRect:s.table.table.visibleRect]);
    };
    _rows = [NSStackView new];
    _rows.orientation = NSUserInterfaceLayoutOrientationVertical;
    _rows.alignment = NSLayoutAttributeLeading;
    _rows.spacing = 2;
    _rows.edgeInsets = NSEdgeInsetsMake(4, 14, 14, 14);
    _rows.translatesAutoresizingMaskIntoConstraints = NO;
    _details = [NSScrollView new];
    _details.drawsBackground = NO;
    _details.hasVerticalScroller = YES;
    _details.autohidesScrollers = YES;
    NSClipView *clip = [MGLookClip new];
    clip.drawsBackground = NO;
    _details.contentView = clip;
    _details.documentView = _rows;
    [NSLayoutConstraint activateConstraints:@[[_rows.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor], [_rows.trailingAnchor constraintEqualToAnchor:clip.trailingAnchor], [_rows.topAnchor constraintEqualToAnchor:clip.topAnchor]]];
    _details.hidden = YES;
    for (NSView *v in @[_tabs, _chosen, _all, _table, _details]) [self addSubview:v];
    return self;
}

- (void)repaint {
    MGTheme *theme = [MGTheme of:self.window];
    _ground.color = theme.chrome;
    _chosen.textColor = theme.dim;
    _tabs.selectedSegmentBezelColor = theme.chosen;
    _table.drawsBackground = NO;
    _table.table.backgroundColor = NSColor.clearColor;
    _table.table.usesAlternatingRowBackgroundColors = NO;
    [self redraw];
}

- (MGLookFile *)at:(NSUInteger)row { return row < self.list.files.count ? self.list.files[row] : nil; }

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height, top = h - Head;
    // A file that is alone needs no list.
    _tabs.hidden = self.list.files.count < 2;
    if (_tabs.hidden) top = h - 8;
    _tabs.frame = NSMakeRect(12, h - 34, w - 24, 24);
    BOOL some = self.list.chosen && !self.showsDetails;
    _chosen.hidden = _all.hidden = !some;
    if (some) {
        CGFloat wide = MIN(ceil(_all.fittingSize.width), w * 0.55);
        _all.frame = NSMakeRect(w - 12 - wide, top - 19, wide, 20);
        _chosen.frame = NSMakeRect(14, top - 17, w - 34 - wide, 16);
        top -= Extra;
    }
    _table.frame = NSMakeRect(0, 0, w, top);
    _details.frame = NSMakeRect(0, 0, w, _tabs.hidden ? top : h - Head);
}

- (void)setList:(MGLookList *)list { _list = list; [self refresh]; }
- (void)refresh {
    _chosen.stringValue = [NSString stringWithFormat:L(@"Marked: %lu"), (unsigned long)self.list.files.count];
    _table.count = self.list.files.count;
    self.needsLayout = YES;
    [self point];
}
- (void)point { if (_table.selected != (NSInteger)self.list.index) _table.selected = self.list.index; }
- (void)redraw { [_table.table enumerateAvailableRowViewsUsingBlock:^(NSTableRowView *v, NSInteger row) { v.needsDisplay = YES; }]; }
- (void)setIsFar:(BOOL)far { _isFar = _thumbs.isFar = far; }
- (CGImageRef)pictureOf:(NSString *)path { MGLookSmall *s = [_thumbs known:path]; return s ? s->image : NULL; }

- (void)choose:(id)sender { self.showsDetails = _tabs.selectedSegment == 1; }
- (void)setShowsDetails:(BOOL)shows {
    _showsDetails = shows;
    _tabs.selectedSegment = shows;
    _table.hidden = shows;
    _details.hidden = !shows;
    self.needsLayout = YES;
}

- (void)draw:(NSUInteger)row how:(MGGitRow)how {
    MGLookFile *file = [self at:row];
    MGItem *item = file.item;
    if (!item) return;
    MGTheme *theme = [MGTheme of:self.window];
    MGLookSmall *small = [_thumbs of:item];
    NSRect box = NSMakeRect(how.frame.origin.x, NSMidY(how.frame) - PictureHigh / 2, PictureWide, PictureHigh);
    CGImageRef image = small ? small->image : NULL;
    if (image) {
        CGFloat w = CGImageGetWidth(image), h = CGImageGetHeight(image), scale = MIN(box.size.width / w, box.size.height / h);
        NSRect r = [self backingAlignedRect:NSMakeRect(NSMidX(box) - w * scale / 2, NSMidY(box) - h * scale / 2, w * scale, h * scale) options:NSAlignAllEdgesNearest];
        [NSGraphicsContext saveGraphicsState];
        [[NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4] addClip];
        [[[NSImage alloc] initWithCGImage:image size:r.size] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:@{ NSImageHintInterpolation: @(NSImageInterpolationHigh) }];
        [NSGraphicsContext restoreGraphicsState];
    } else [MGIconFor(item) drawInRect:NSMakeRect(NSMidX(box) - 16, NSMidY(box) - 16, 32, 32) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
    CGFloat x = NSMaxX(box) + 10, wide = NSMaxX(how.frame) - x, middle = NSMidY(how.frame);
    if (item->inCloud) { wide -= 20; MGGitSymbol(@"icloud", NSMakeRect(NSMaxX(how.frame) - 16, middle - 8, 16, 16), 11, how.letters ?: theme.dim); }
    NSFont *font = [NSFont systemFontOfSize:12 weight:row == self.list.index ? NSFontWeightSemibold : NSFontWeightRegular];
    MGGitCut(item->name, NSMakeRect(x, middle - 18, wide, 18), font, how.letters ?: theme.text, NSLineBreakByTruncatingMiddle);
    NSString *below = small && small->seconds > 0 ? [NSString stringWithFormat:@"%@ · %@", [MGMedia clock:small->seconds], item.sizeText] : item.sizeText;
    if (self.base && item->directory && ![item->directory isEqualToString:self.base]) {
        // Below this folder its way, and from another panel its folder: two files may have one name.
        NSString *inside = [self.base hasSuffix:@"/"] ? self.base : [self.base stringByAppendingString:@"/"];
        below = [NSString stringWithFormat:@"%@ · %@", [item->directory hasPrefix:inside] ? [item->directory substringFromIndex:inside.length] : item->directory.lastPathComponent, below];
    }
    MGGitCut(below, NSMakeRect(x, middle + 1, wide, 16), [NSFont monospacedDigitSystemFontOfSize:11 weight:NSFontWeightRegular], how.letters ?: theme.dim, NSLineBreakByTruncatingMiddle);
}

#pragma mark Details

- (void)add:(NSString *)name value:(NSView *)value {
    NSTextField *label = MGLabel(name, [MGTheme of:self.window].dim);
    label.font = [NSFont systemFontOfSize:11];
    [_rows addArrangedSubview:label];
    [_rows addArrangedSubview:value];
    [_rows setCustomSpacing:9 afterView:value];
    [label.widthAnchor constraintLessThanOrEqualToAnchor:_rows.widthAnchor constant:-28].active = YES;
    [value.widthAnchor constraintLessThanOrEqualToAnchor:_rows.widthAnchor constant:-28].active = YES;
}
- (NSTextField *)value:(NSString *)text {
    NSTextField *v = MGNote(text);
    v.selectable = YES;
    v.textColor = [MGTheme of:self.window].text;
    v.font = [NSFont systemFontOfSize:12];
    v.lineBreakMode = NSLineBreakByWordWrapping;
    v.preferredMaxLayoutWidth = self.bounds.size.width - 28 - 15;
    return v;
}
- (void)heading:(NSString *)text {
    NSTextField *h = MGLabel(text, [MGTheme of:self.window].text);
    h.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
    if (_rows.arrangedSubviews.count) [_rows setCustomSpacing:16 afterView:_rows.arrangedSubviews.lastObject];
    [_rows addArrangedSubview:h];
    [_rows setCustomSpacing:7 afterView:h];
}

- (void)tell:(MGMedia *)media of:(MGItem *)item { [self tell:media rows:media.rows heading:item->kind == MGKindImage ? L(@"Picture") : item->kind == MGKindVideo ? L(@"Film") : L(@"Track|music") of:item]; }
- (void)tell:(NSArray<NSArray<NSString *> *> *)rows heading:(NSString *)heading of:(MGItem *)item { [self tell:nil rows:rows heading:heading of:item]; }
- (void)tell:(MGMedia *)media rows:(NSArray<NSArray<NSString *> *> *)rows heading:(NSString *)heading of:(MGItem *)item {
    for (NSView *v in _rows.arrangedSubviews.copy) [v removeFromSuperview];
    _told = item;
    if (!item) return;
    __weak MGLookSide *me = self;
    NSImage *cover = media.cover ? [[NSImage alloc] initWithData:media.cover] : nil;
    if (cover) {
        NSImageView *view = [NSImageView imageViewWithImage:cover];
        view.imageScaling = NSImageScaleProportionallyUpOrDown;
        view.accessibilityLabel = L(@"Cover");
        [_rows addArrangedSubview:view];
        [view.widthAnchor constraintEqualToAnchor:_rows.widthAnchor constant:-28].active = YES;
        [view.heightAnchor constraintEqualToAnchor:view.widthAnchor].active = YES;
        [_rows setCustomSpacing:12 afterView:view];
    }
    if (rows.count || media.place) [self heading:heading];
    for (NSArray<NSString *> *r in rows) [self add:r[0] value:[self value:r[1]]];
    if (media.place) {
        // Nobody sees by accident where a picture was taken.
        __block __weak NSStackView *row;
        NSTextField *said = [self value:L(@"saved in the file")];
        NSString *place = media.place;
        MGButton *show = [MGButton title:L(@"Show|place") run:nil];
        show.controlSize = NSControlSizeSmall;
        show.font = [NSFont systemFontOfSize:11];
        __weak MGButton *button = show;
        show.block = ^{
            if ([said.stringValue isEqualToString:place]) { MGCopyText(place); return; }
            said.stringValue = place;
            button.title = L(@"Copy");
            row.needsLayout = YES;
        };
        NSStackView *line = [NSStackView stackViewWithViews:@[said, show]];
        said.preferredMaxLayoutWidth = 120;
        row = line;
        [self add:L(@"Location") value:line];
    }
    [self heading:L(@"File")];
    for (NSArray<NSString *> *r in media.fileRows ?: @[@[L(@"Size"), item.sizeText], @[L(@"Modified"), item.modifiedText]]) [self add:r[0] value:[self value:r[1]]];
    NSString *tag = MGTagName(item->tag);
    if (tag) [self add:L(@"Color tag") value:[self value:tag]];
    [self add:L(@"Folder") value:[self value:item->isRemote ? item->directory.lastPathComponent : item->directory.stringByAbbreviatingWithTildeInPath]];
    [me.superview layoutSubtreeIfNeeded];
    [_details.contentView scrollToPoint:NSZeroPoint];
}
@end
