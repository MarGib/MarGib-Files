#import "MGSharing.h"
#import "MGLocalization.h"
#import "MGVisuals.h"
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#pragma mark Pictures of the files

@interface MGShareFace () <NSDraggingSource>
@end
@implementation MGShareFace { NSMutableArray<NSImage *> *_images; NSSize _size; NSPoint _down; }

+ (instancetype)files:(NSArray<NSString *> *)paths size:(NSSize)size {
    MGShareFace *f = [[self alloc] initWithFrame:(NSRect){ .size = size }];
    f->_size = size;
    f->_images = [NSMutableArray array];
    f.accessibilityElement = YES;
    f.accessibilityRole = NSAccessibilityImageRole;
    f.accessibilityLabel = [[paths valueForKey:@"lastPathComponent"] componentsJoinedByString:@", "];
    NSUInteger count = MIN(paths.count, 3u);
    for (NSUInteger i = 0; i < count; i++) {
        [f->_images addObject:[NSWorkspace.sharedWorkspace iconForContentType:[UTType typeWithFilenameExtension:paths[i].pathExtension] ?: UTTypeData]];
        QLThumbnailGenerationRequest *request = [[QLThumbnailGenerationRequest alloc] initWithFileAtURL:[NSURL fileURLWithPath:paths[i]] size:size scale:2 representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
        __weak MGShareFace *me = f;
        [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:request completionHandler:^(QLThumbnailRepresentation *picture, NSError *error) {
            NSImage *image = picture.NSImage;
            if (image) dispatch_async(dispatch_get_main_queue(), ^{ MGShareFace *s = me; if (s) { s->_images[i] = image; s.needsDisplay = YES; } });
        }];
    }
    return f;
}
- (NSRect)place:(NSUInteger)i {
    NSSize all = self.bounds.size, s = _images[i].size;
    CGFloat step = _images.count > 1 ? 5 : 0, wide = all.width - step * (_images.count - 1), high = all.height - step * (_images.count - 1);
    CGFloat scale = MIN(wide / MAX(1, s.width), high / MAX(1, s.height));
    s = NSMakeSize(round(s.width * scale), round(s.height * scale));
    return NSMakeRect(floor((wide - s.width) / 2) + step * i, floor((high - s.height) / 2) + step * i, s.width, s.height);
}
- (void)drawRect:(NSRect)dirty {
    for (NSInteger i = (NSInteger)_images.count - 1; i >= 0; i--) {
        NSRect r = [self place:i];
        [NSGraphicsContext saveGraphicsState];
        NSBezierPath *path = [NSBezierPath bezierPathWithRoundedRect:r xRadius:4 yRadius:4];
        [path addClip];
        [_images[i] drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1 respectFlipped:YES hints:nil];
        [NSGraphicsContext restoreGraphicsState];
        if (_images.count > 1) { [MGTheme.current.border set]; [path stroke]; }
    }
}
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (void)resetCursorRects { if (self.files) [self addCursorRect:self.bounds cursor:NSCursor.openHandCursor]; }
- (void)mouseDown:(NSEvent *)event { _down = event.locationInWindow; }
- (void)mouseDragged:(NSEvent *)event {
    NSPoint at = event.locationInWindow;
    if (!self.files.count || hypot(at.x - _down.x, at.y - _down.y) < 3) return;
    NSMutableArray<NSDraggingItem *> *items = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.files.count; i++) {
        NSDraggingItem *one = [[NSDraggingItem alloc] initWithPasteboardWriter:[NSURL fileURLWithPath:self.files[i]]];
        NSUInteger n = MIN(i, _images.count - 1);
        [one setDraggingFrame:[self place:n] contents:_images[n]];
        [items addObject:one];
    }
    _down = NSMakePoint(CGFLOAT_MAX, CGFLOAT_MAX);
    [self beginDraggingSessionWithItems:items event:event source:self];
}
- (NSDragOperation)draggingSession:(NSDraggingSession *)s sourceOperationMaskForDraggingContext:(NSDraggingContext)c { return NSDragOperationCopy; }
- (void)draggingSession:(NSDraggingSession *)s endedAtPoint:(NSPoint)p operation:(NSDragOperation)o { if (o != NSDragOperationNone && self.dropped) self.dropped(); }
@end

#pragma mark Card

@interface MGSharePanel : NSPanel
@end
@implementation MGSharePanel
- (BOOL)canBecomeKeyWindow { return NO; }
- (BOOL)canBecomeMainWindow { return NO; }
@end

@implementation MGShareCard

static MGSharePanel *panel;
static NSTimer *clock_;
enum { Wide = 340, Side = 14, Stays = 300 };

+ (NSPanel *)shown { return panel; }
+ (void)close {
    [clock_ invalidate];
    clock_ = nil;
    MGSharePanel *old = panel;
    panel = nil;
    [old orderOut:nil];
}

/// Puts the views on the card and the card into the corner. `views` are laid out already, from the top.
+ (void)show:(NSArray<NSView *> *)views high:(CGFloat)high on:(NSScreen *)screen {
    MGTheme *theme = MGTheme.current;
    BOOL fresh = !panel;
    if (fresh) {
        panel = [[MGSharePanel alloc] initWithContentRect:NSMakeRect(0, 0, Wide, high) styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel backing:NSBackingStoreBuffered defer:YES];
        panel.releasedWhenClosed = NO;
        panel.level = NSFloatingWindowLevel;
        panel.hidesOnDeactivate = NO;
        panel.opaque = NO;
        panel.backgroundColor = NSColor.clearColor;
        panel.hasShadow = YES;
        panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
        panel.title = L(@"Share");
    }
    panel.appearance = theme.appearance;
    NSBox *box = [NSBox new];
    box.boxType = NSBoxCustom;
    box.titlePosition = NSNoTitle;
    box.cornerRadius = 12;
    box.borderColor = theme.border;
    box.fillColor = theme.dialog ?: theme.background;
    box.contentViewMargins = NSZeroSize;
    for (NSView *v in views) {   // counted from the top, the box counts from below
        NSRect f = v.frame;
        f.origin.y = high - NSMaxY(f);
        v.frame = f;
        [box.contentView addSubview:v];
    }
    NSRect room = (screen ?: NSScreen.mainScreen).visibleFrame;
    panel.contentView = box;
    [panel setFrame:NSMakeRect(NSMaxX(room) - Wide - 20, NSMinY(room) + 20, Wide, high) display:YES];
    [panel invalidateShadow];
    [panel orderFrontRegardless];
}

static NSTextField *Line(NSString *text, NSColor *color, CGFloat points, BOOL strong, CGFloat x, CGFloat *y, CGFloat wide) {
    NSTextField *t = MGNote(text);
    t.textColor = color;
    t.font = [NSFont systemFontOfSize:points weight:strong ? NSFontWeightSemibold : NSFontWeightRegular];
    t.preferredMaxLayoutWidth = wide;
    CGFloat high = ceil([t.cell cellSizeForBounds:NSMakeRect(0, 0, wide, 1000)].height);
    t.frame = NSMakeRect(x, *y, wide, high);
    *y += high + 3;
    return t;
}
static MGHoverButton *Cross(MGBlock run) {
    MGHoverButton *b = [MGHoverButton title:@"" run:run];
    b.image = MGSymbol(@"xmark", nil);
    b.imagePosition = NSImageOnly;
    b.contentTintColor = MGTheme.current.dim;
    b.toolTip = b.accessibilityLabel = L(@"Close");
    b.frame = NSMakeRect(Wide - 32, 8, 24, 24);
    return b;
}

+ (void)prepare:(MGShareWork *)work name:(NSString *)name on:(NSScreen *)screen cancelled:(MGBlock)cancelled {
    [self close];
    MGTheme *theme = MGTheme.current;
    CGFloat y = Side;
    NSTextField *title = Line(L(@"Preparing the copy…"), theme.text, 13, YES, Side, &y, Wide - 2 * Side);
    NSTextField *file = MGLabel(name, theme.dim);
    file.frame = NSMakeRect(Side, y, Wide - 2 * Side, 17);
    y += 25;
    MGProgressBar *bar = [[MGProgressBar alloc] initWithFrame:NSMakeRect(Side, y, Wide - 2 * Side, 8)];
    bar.fraction = work.packs ? -1 : work.fraction;
    y += 18;
    MGButton *stop = [MGButton title:L(@"Cancel") run:^{ [MGShareCard close]; cancelled(); }];
    CGFloat w = ceil(stop.fittingSize.width);
    stop.frame = NSMakeRect(Wide - Side - w, y, w, 26);
    y += 26 + Side;
    [self show:@[title, file, bar, stop] high:y on:screen];
    clock_ = [NSTimer timerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *t) { if (!work.packs) bar.fraction = work.fraction; }];
    [NSRunLoop.mainRunLoop addTimer:clock_ forMode:NSRunLoopCommonModes];
}

+ (void)ready:(NSArray<NSString *> *)files place:(NSString *)place note:(NSString *)note warns:(BOOL)warns on:(NSScreen *)screen {
    [self close];
    MGTheme *theme = MGTheme.current;
    BOOL photo = YES;
    for (NSString *f in files) photo &= MGShareKindNamed(f) == MGSharePicture;
    enum { Face = 84 };
    CGFloat x = Side + Face + 12, w = Wide - x - Side, y = Side;
    NSMutableArray<NSView *> *views = [NSMutableArray array];
    NSString *title = files.count > 1 ? (photo ? L(@"Your photos are ready to paste") : L(@"Your files are ready to paste")) : photo ? L(@"Your photo is ready to paste") : L(@"Your file is ready to paste");
    [views addObject:Line(title, theme.text, 13, YES, x, &y, w - 20)];
    [views addObject:Line([NSString stringWithFormat:L(@"Paste in %@: %@"), place, @"⌘V"], theme.text, 13, NO, x, &y, w)];
    [views addObject:Line(L(@"Does not work? Drag it from here."), theme.dim, 12, NO, x, &y, w)];
    if (note) { y += 3; [views addObject:Line(note, warns ? [theme ink:theme.warn] : theme.dim, 11.5, NO, x, &y, w)]; }
    CGFloat high = MAX(y - 3, Side + 64) + Side;
    MGShareFace *face = [MGShareFace files:files size:NSMakeSize(Face, 64)];
    face.frame = NSMakeRect(Side, Side, Face, 64);
    face.files = files;
    face.toolTip = L(@"Drag it from here");
    face.dropped = ^{ [MGShareCard close]; };
    [views addObject:face];
    [views addObject:Cross(^{ [MGShareCard close]; })];
    [self show:views high:high on:screen];
    clock_ = [NSTimer timerWithTimeInterval:Stays repeats:NO block:^(NSTimer *t) { [MGShareCard close]; }];
}
@end
