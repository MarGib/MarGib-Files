#import "NCPreview.h"
#import "NCDirectory.h"
#import "NCLocalization.h"
#import "NCPanel.h"
#import "NCTools.h"
#import "NCUI.h"
#import "NCVisuals.h"
#import <ImageIO/ImageIO.h>
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <sys/stat.h>

enum { FactKind, FactSize, FactDimensions, FactCreated, FactModified, FactCount };

@implementation NCPreview {
    NSTextField *_title, *_cloud, *_facts[FactCount];
    NSGridView *_table;
    NSImageView *_image;
    NSLayoutConstraint *_shape;
    NSScrollView *_text;
    NSView *_rest;
    NCHint *_hint;
    NCItem *_item;
    NSUInteger _ticket;
    QLThumbnailGenerationRequest *_request;
}

/// The picture, the name, the facts, and for texts their beginning.
- (instancetype)initWithFrame:(NSRect)frame {
    enum { Margin = 12 };
    if (!(self = [super initWithFrame:frame])) return nil;
    NCTheme *theme = NCTheme.current;
    _title = NCNote(@"");
    _title.textColor = theme.text;
    _title.font = [NSFont systemFontOfSize:14 weight:NSFontWeightSemibold];
    _title.lineBreakMode = NSLineBreakByCharWrapping;
    _title.maximumNumberOfLines = 3;
    _title.cell.truncatesLastVisibleLine = YES;
    _image = [NSImageView new];
    _image.imageScaling = NSImageScaleProportionallyUpOrDown;
    _image.wantsLayer = YES;
    _image.layer.cornerRadius = 8;
    _image.layer.masksToBounds = YES;
    for (int o = 0; o < 2; o++) {
        [_image setContentCompressionResistancePriority:1 forOrientation:o];
        [_image setContentHuggingPriority:1 forOrientation:o];
    }
    NSArray *names = @[L(@"Kind"), L(@"Size"), L(@"Dimensions"), L(@"Created"), L(@"Modified")];
    NSMutableArray *rows = [NSMutableArray array];
    for (int i = 0; i < FactCount; i++) {
        NSTextField *name = NCLabel(names[i], theme.dim);
        _facts[i] = NCLabel(@"", theme.text);
        [name setContentHuggingPriority:800 forOrientation:NSLayoutConstraintOrientationHorizontal];
        name.font = _facts[i].font = [NSFont monospacedDigitSystemFontOfSize:NSFont.smallSystemFontSize weight:NSFontWeightRegular];
        [rows addObject:@[name, _facts[i]]];
    }
    _table = NCForm(rows);
    _table.rowSpacing = 5;
    [_table columnAtIndex:0].xPlacement = NSGridCellPlacementLeading;
    _cloud = NCNote(L(@"Only in the cloud, to save space on this Mac. macOS downloads the whole file when you open it."));
    _cloud.hidden = YES;
    _text = NCTextArea(@"", NO);
    _text.wantsLayer = YES;
    _text.layer.cornerRadius = 8;
    _rest = NCSpacer();
    NSStackView *all = NCColumn(@[_image, _title, _cloud, _table, _text, _rest]);
    all.spacing = 10;
    all.edgeInsets = NSEdgeInsetsMake(Margin, Margin, Margin, Margin);
    for (NSLayoutConstraint *c in [all.constraints copy]) if (c.firstAttribute == NSLayoutAttributeWidth && c.secondItem == all) c.active = NO;
    for (NSView *v in @[_image, _title, _cloud, _text]) [v.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-2 * Margin].active = YES;
    [_table.widthAnchor constraintLessThanOrEqualToAnchor:all.widthAnchor constant:-2 * Margin].active = YES;
    all.frame = self.bounds;
    all.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    all.translatesAutoresizingMaskIntoConstraints = YES;
    [self addSubview:all];
    _hint = [NCHint in:self];
    [_hint symbol:@"eye" text:L(@"Nothing selected")];
    [self showImage:nil];
    return self;
}

/// An empty fact takes its line away.
- (void)fact:(int)i is:(NSString *)value {
    _facts[i].stringValue = value ?: @"";
    [_table rowAtIndex:i].hidden = !value.length;
}

- (void)show:(NCItem *)item {
    _ticket++;
    if (_request) { [QLThumbnailGenerator.sharedGenerator cancelRequest:_request]; _request = nil; }
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    _item = item && !item->isParent ? item : nil;
    _title.stringValue = _title.toolTip = _item ? _item->name : @"";
    _hint.hidden = _item != nil;
    _table.hidden = !_item;
    _cloud.hidden = !_item || !_item->inCloud;
    if (_item) {
        [self fact:FactKind is:_item->isFolder ? L(@"folder") : _item->extension];
        [self fact:FactSize is:_item->isFolder && !_item->sizeKnown ? nil : _item.sizeText];
        [self fact:FactModified is:_item.modifiedText];
        [self fact:FactDimensions is:nil];
        [self fact:FactCreated is:nil];
    }
    // Holding an arrow key must not start hundreds of previews.
    [self performSelector:@selector(load) withObject:nil afterDelay:0.08];
}

/// As wide as the pane and as high as the picture needs, but never higher than wide and a third.
- (void)showImage:(NSImage *)image {
    _image.image = image;
    _image.hidden = !image;
    _text.hidden = YES;
    _rest.hidden = NO;
    _shape.active = NO;
    NSSize size = image.size;
    if (size.width > 0) {
        _shape = [_image.heightAnchor constraintEqualToAnchor:_image.widthAnchor multiplier:MIN(size.height / size.width, 1.33)];
        _shape.priority = 700;
        _shape.active = YES;
    }
}

/// What only a look into the file tells. Reads the header of a picture, never the picture.
static void ReadFacts(NCItem *item, struct stat st, NSString *__strong *facts) {
    NSURL *url = [NSURL fileURLWithPath:item.path];
    NSString *kind;
    [url getResourceValue:&kind forKey:NSURLLocalizedTypeDescriptionKey error:nil];
    facts[FactKind] = kind;
    facts[FactCreated] = NCFormatDate(st.st_birthtimespec.tv_sec);
    if (item->kind != NCKindImage) return;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
    if (!source) return;
    NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    CFRelease(source);
    NSNumber *width = about[(id)kCGImagePropertyPixelWidth], *height = about[(id)kCGImagePropertyPixelHeight];
    if (width && height) facts[FactDimensions] = [NSString stringWithFormat:@"%@ × %@", width, height];
}

- (void)load {
    NCItem *item = _item;
    if (!item) { [self showImage:nil]; return; }
    if (item->isRemote) { [self showLargeIcon:item]; return; }
    NSUInteger ticket = _ticket;
    __block BOOL local = NO;
    __block NSString *content, *kind, *created, *dimensions;
    // All reading happens away from the window: a slow disk must not hold up the arrow keys.
    NCBackground(^{
        NSString *path = item.path;
        struct stat st;
        // Previewing must never download a file that is only in iCloud.
        local = !lstat(path.fileSystemRepresentation, &st) && !(st.st_flags & SF_DATALESS);
        if (!local) return;
        NSString *facts[FactCount] = { nil };
        ReadFacts(item, st, facts);
        kind = facts[FactKind];
        created = facts[FactCreated];
        dimensions = facts[FactDimensions];
        if (item->isFolder || (item->kind != NCKindCode && item->kind != NCKindText && item->kind != NCKindOther)) return;
        NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
        NSData *data = [file readDataUpToLength:16000 error:nil];
        [file closeFile];
        content = data.length ? [NCTools textFromData:data encoding:NULL] : nil;
        if ([content rangeOfString:@"\0"].location != NSNotFound) content = nil;
    }, ^{
        if (self->_ticket != ticket) return;
        if (!local) { [self showLargeIcon:item]; return; }
        if (kind.length) [self fact:FactKind is:kind];
        [self fact:FactCreated is:created];
        [self fact:FactDimensions is:dimensions];
        if (content) [self showText:content];
        else if (item->isFolder && !item->isPackage) [self showLargeIcon:item];
        else [self showPicture:item];
    });
}

- (void)showText:(NSString *)content {
    ((NSTextView *)_text.documentView).string = content.length > 4000 ? [[content substringToIndex:4000] stringByAppendingString:@"\n…"] : content;
    [(NSTextView *)_text.documentView scrollRangeToVisible:NSMakeRange(0, 0)];
    _text.hidden = NO;
    _image.hidden = _rest.hidden = YES;
}

- (void)showPicture:(NCItem *)item {
    NSString *path = item.path;
    NSUInteger ticket = _ticket;
    CGFloat side = MIN(MAX(NSWidth(self.bounds), 200), 900);
    _request = [[QLThumbnailGenerationRequest alloc] initWithFileAtURL:[NSURL fileURLWithPath:path] size:NSMakeSize(side, side)
        scale:self.window.backingScaleFactor ?: 2 representationTypes:QLThumbnailGenerationRequestRepresentationTypeThumbnail];
    [QLThumbnailGenerator.sharedGenerator generateBestRepresentationForRequest:_request completionHandler:^(QLThumbnailRepresentation *result, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_ticket != ticket) return;
            if (result) [self showImage:result.NSImage]; else [self showLargeIcon:item];
        });
    }];
}

- (void)showLargeIcon:(NCItem *)item {
    NSImage *icon = [(item->isRemote || (item->isFolder && !item->isPackage) ? NCIconFor(item) : [NSWorkspace.sharedWorkspace iconForFile:item.path]) copy];
    icon.size = NSMakeSize(128, 128);
    [self showImage:icon];
}
@end

NSString *NCFolderSummary(NSString *folder) {
    enum { Largest = 25 };
    __block NSUInteger files = 0, folders = 0;
    __block int64_t total = 0;
    NSMutableArray<NCItem *> *top = [NSMutableArray array];
    [NCTools search:folder name:@"" text:@"" limit:NSUIntegerMax cancelled:nil found:^(NSArray<NCItem *> *batch) {
        for (NCItem *it in batch) {
            if (it->isFolder) { folders++; continue; }
            files++;
            total += it->size;
            [top addObject:it];
        }
        if (top.count < 5000) return;
        [NCDirectory sort:top by:NCSortSize ascending:NO];
        [top removeObjectsInRange:NSMakeRange(Largest, top.count - Largest)];
    }];
    [NCDirectory sort:top by:NCSortSize ascending:NO];
    NSMutableString *text = [NSMutableString stringWithFormat:L(@"%@\n\nFiles: %lu, folders: %lu, %@\n\nLargest files:\n"),
                             folder, files, folders, NCFormatBytes(total)];
    for (NCItem *it in [top subarrayWithRange:NSMakeRange(0, MIN(top.count, Largest))]) {
        NSString *path = it.path;
        [text appendFormat:@"%10s  %@\n", it.sizeText.UTF8String, [path hasPrefix:folder] ? [path substringFromIndex:MIN(path.length, folder.length + 1)] : path];
    }
    return text;
}
