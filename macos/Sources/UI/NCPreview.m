#import "NCPreview.h"
#import "NCDirectory.h"
#import "NCLocalization.h"
#import "NCPanel.h"
#import "NCTools.h"
#import "NCUI.h"
#import <QuickLookThumbnailing/QuickLookThumbnailing.h>
#import <sys/stat.h>

@implementation NCPreview {
    NSTextField *_title, *_info;
    NSImageView *_image;
    NSScrollView *_text;
    NCItem *_item;
    NSUInteger _ticket;
    QLThumbnailGenerationRequest *_request;
}

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    _title = NCLabel(@"", NCTheme.current.text);
    _title.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    _info = NCLabel(@"", NCTheme.current.dim);
    _info.font = [NSFont systemFontOfSize:NSFont.smallSystemFontSize];
    _image = [NSImageView new];
    _image.imageScaling = NSImageScaleProportionallyUpOrDown;
    for (int o = 0; o < 2; o++) {
        [_image setContentCompressionResistancePriority:1 forOrientation:o];
        [_image setContentHuggingPriority:1 forOrientation:o];
    }
    _text = NCTextArea(@"", NO);
    _text.hidden = YES;
    NSStackView *all = NCColumn(@[_title, _info, _image, _text]);
    all.spacing = 4;
    all.edgeInsets = NSEdgeInsetsMake(10, 8, 8, 8);
    for (NSLayoutConstraint *c in all.constraints) if (c.firstItem == _text && c.secondItem == all) c.constant = -16;
    [_image.widthAnchor constraintEqualToAnchor:all.widthAnchor constant:-16].active = YES;
    all.frame = self.bounds;
    all.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    all.translatesAutoresizingMaskIntoConstraints = YES;
    [self addSubview:all];
    return self;
}

- (void)show:(NCItem *)item {
    _ticket++;
    if (_request) { [QLThumbnailGenerator.sharedGenerator cancelRequest:_request]; _request = nil; }
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    _item = item && !item->isParent ? item : nil;
    _title.stringValue = _item ? _item->name : @"";
    _info.stringValue = !_item ? L(@"Nothing selected", @"Nic nie zaznaczono")
        : [NSString stringWithFormat:@"%@ · %@", _item->isFolder && !_item->sizeKnown ? L(@"folder", @"folder") : _item.sizeText, _item.modifiedText];
    // Holding an arrow key must not start hundreds of previews.
    [self performSelector:@selector(load) withObject:nil afterDelay:0.08];
}

- (void)showImage:(NSImage *)image {
    _image.image = image;
    _image.hidden = NO;
    _text.hidden = YES;
}

- (void)load {
    NCItem *item = _item;
    if (!item) { [self showImage:nil]; return; }
    NSString *path = item.path;
    struct stat st;
    // Previewing must never download a file that is only in iCloud.
    BOOL local = !item->isRemote && !lstat(path.fileSystemRepresentation, &st) && !(st.st_flags & SF_DATALESS);
    if (!local) { [self showLargeIcon:item]; return; }
    BOOL text = item->kind == NCKindCode || item->kind == NCKindText || item->kind == NCKindOther;
    if (text && !item->isFolder) {
        NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:path];
        NSData *data = [file readDataUpToLength:16000 error:nil];
        [file closeFile];
        NSString *content = data.length ? [NCTools textFromData:data encoding:NULL] : nil;
        if (content && [content rangeOfString:@"\0"].location == NSNotFound) {
            ((NSTextView *)_text.documentView).string = content.length > 4000 ? [[content substringToIndex:4000] stringByAppendingString:@"\n…"] : content;
            [(NSTextView *)_text.documentView scrollRangeToVisible:NSMakeRange(0, 0)];
            _text.hidden = NO;
            _image.hidden = YES;
            return;
        }
    }
    if (item->isFolder && !item->isPackage) { [self showLargeIcon:item]; return; }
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
    NSImage *icon = [NCIconFor(item) copy];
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
    NSMutableString *text = [NSMutableString stringWithFormat:L(@"%@\n\n%lu files, %lu folders, %@\n\nLargest files:\n", @"%@\n\nPliki: %lu, foldery: %lu, razem %@\n\nNajwiększe pliki:\n"),
                             folder, files, folders, NCFormatBytes(total)];
    for (NCItem *it in [top subarrayWithRange:NSMakeRange(0, MIN(top.count, Largest))]) {
        NSString *path = it.path;
        [text appendFormat:@"%10s  %@\n", it.sizeText.UTF8String, [path hasPrefix:folder] ? [path substringFromIndex:MIN(path.length, folder.length + 1)] : path];
    }
    return text;
}
