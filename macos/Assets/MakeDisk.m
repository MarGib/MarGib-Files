// Arranges the window of the disk image: the application on the left, the Applications folder on the right, an arrow between them.
//   clang -fobjc-arc -framework Cocoa Assets/MakeDisk.m -o build/make-disk && build/make-disk "/Volumes/MarGib Files" Assets/AppIcon.icns
// Finder keeps such things in .DS_Store. It is written here directly, so no window has to open and nothing asks for permission.
#import <Cocoa/Cocoa.h>
#import <sys/xattr.h>

enum { Width = 640, Height = 400, Side = 128, Middle = 190, Left = 170, Right = 470 };

static NSColor *RGB(uint32_t v) { return [NSColor colorWithSRGBRed:(v >> 16 & 255) / 255.0 green:(v >> 8 & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1]; }

static NSBitmapImageRep *Backdrop(int scale) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:Width * scale pixelsHigh:Height * scale
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = NSMakeSize(Width, Height);
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    enum { Stripes = 50 };
    for (int i = 0; i < Stripes; i++) {
        [[RGB(0xDCE7FB) blendedColorWithFraction:i / (CGFloat)Stripes ofColor:RGB(0xF7F9FD)] set];
        NSRectFill(NSMakeRect(0, i * Height / Stripes, Width, Height / Stripes));
    }
    CGFloat y = Height - Middle;
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    [arrow moveToPoint:NSMakePoint(284, y)];
    [arrow lineToPoint:NSMakePoint(354, y)];
    [arrow moveToPoint:NSMakePoint(332, y + 22)];
    [arrow lineToPoint:NSMakePoint(354, y)];
    [arrow lineToPoint:NSMakePoint(332, y - 22)];
    arrow.lineWidth = 9;
    arrow.lineCapStyle = NSLineCapStyleRound;
    arrow.lineJoinStyle = NSLineJoinStyleRound;
    [RGB(0x2563EB) set];
    [arrow stroke];
    return rep;
}

static void Put32(NSMutableData *d, uint32_t v) { v = CFSwapInt32HostToBig(v); [d appendBytes:&v length:4]; }
static void PutName(NSMutableData *d, NSString *name) { Put32(d, (uint32_t)name.length); [d appendData:[name dataUsingEncoding:NSUTF16BigEndianStringEncoding]]; }
static void PutBlob(NSMutableData *d, NSString *file, const char *what, NSData *blob) {
    PutName(d, file);
    [d appendBytes:what length:4];
    [d appendBytes:"blob" length:4];
    Put32(d, (uint32_t)blob.length);
    [d appendData:blob];
}
static NSData *List(NSDictionary *d) { return [NSPropertyListSerialization dataWithPropertyList:d format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil]; }
static NSData *Place(uint32_t x, uint32_t y) {
    NSMutableData *d = [NSMutableData data];
    Put32(d, x); Put32(d, y); Put32(d, 0xFFFFFFFF); Put32(d, 0xFFFF0000);
    return d;
}

/// One leaf of a B-tree inside a buddy allocator. Offsets do not count the first four bytes of the file.
static NSData *Store(NSData *records, uint32_t count) {
    enum { Info = 0x20, Root = 0x800, Leaf = 0x2000, LeafBits = 13, End = 0x4000 };
    NSMutableData *leaf = [NSMutableData data];
    Put32(leaf, 0); Put32(leaf, count);
    [leaf appendData:records];
    if (leaf.length > 1 << LeafBits) { fputs("too much for one leaf\n", stderr); exit(1); }
    NSMutableData *root = [NSMutableData data];
    const uint32_t blocks[] = { Root | 11, Info | 5, Leaf | LeafBits };
    Put32(root, 3); Put32(root, 0);
    for (int i = 0; i < 256; i++) Put32(root, i < 3 ? blocks[i] : 0);
    Put32(root, 1);
    [root appendBytes:"\4DSDB" length:5];
    Put32(root, 1);
    for (int bits = 0; bits < 32; bits++) {   // free: every power of two that is not in use
        BOOL used = bits < 6 || bits == 11 || bits == LeafBits || bits == 31;
        Put32(root, !used);
        if (!used) Put32(root, 1u << bits);
    }
    NSMutableData *head = [NSMutableData data], *info = [NSMutableData data];
    Put32(head, 1);
    [head appendBytes:"Bud1" length:4];
    Put32(head, Root); Put32(head, 2048); Put32(head, Root);
    Put32(info, 2); Put32(info, 0); Put32(info, count); Put32(info, 1); Put32(info, 0x1000);
    NSMutableData *file = [NSMutableData dataWithLength:4 + End];
    [file replaceBytesInRange:NSMakeRange(0, head.length) withBytes:head.bytes];
    [file replaceBytesInRange:NSMakeRange(4 + Info, info.length) withBytes:info.bytes];
    [file replaceBytesInRange:NSMakeRange(4 + Root, root.length) withBytes:root.bytes];
    [file replaceBytesInRange:NSMakeRange(4 + Leaf, leaf.length) withBytes:leaf.bytes];
    return file;
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        if (argc < 3) return 2;
        NSString *disk = @(argv[1]), *picture = [disk stringByAppendingPathComponent:@".background.tiff"];
        NSData *tiff = [NSBitmapImageRep TIFFRepresentationOfImageRepsInArray:@[Backdrop(1), Backdrop(2)] usingCompression:NSTIFFCompressionLZW factor:0];
        if (![tiff writeToFile:picture atomically:NO]) return 1;
        NSError *error;
        NSData *bookmark = [[NSURL fileURLWithPath:picture] bookmarkDataWithOptions:NSURLBookmarkCreationMinimalBookmark includingResourceValuesForKeys:nil relativeToURL:nil error:&error];
        if (!bookmark) { fprintf(stderr, "%s\n", error.description.UTF8String); return 1; }
        // In the order of the tree: by name, then by what is said about it.
        NSMutableData *records = [NSMutableData data];
        PutBlob(records, @".", "bwsp", List(@{ @"WindowBounds": [NSString stringWithFormat:@"{{300, 260}, {%d, %d}}", Width, Height + 28], @"ShowSidebar": @NO, @"ContainerShowSidebar": @NO, @"ShowToolbar": @NO,
            @"ShowStatusBar": @NO, @"ShowPathbar": @NO, @"ShowTabView": @NO, @"SidebarWidth": @0 }));
        PutBlob(records, @".", "icvp", List(@{ @"viewOptionsVersion": @1, @"backgroundType": @2, @"backgroundImageAlias": bookmark, @"backgroundColorRed": @1.0, @"backgroundColorGreen": @1.0, @"backgroundColorBlue": @1.0,
            @"arrangeBy": @"none", @"iconSize": @(Side + 0.0), @"textSize": @13.0, @"labelOnBottom": @YES, @"showIconPreview": @YES, @"showItemInfo": @NO,
            @"gridSpacing": @100.0, @"gridOffsetX": @0.0, @"gridOffsetY": @0.0, @"scrollPositionX": @0.0, @"scrollPositionY": @0.0 }));
        PutBlob(records, @".", "pBBk", bookmark);
        PutName(records, @"."); [records appendBytes:"vSrnlong" length:8]; Put32(records, 1);
        PutBlob(records, @"Applications", "Iloc", Place(Right, Middle));
        PutBlob(records, @"MarGib Files.app", "Iloc", Place(Left, Middle));
        if (![Store(records, 6) writeToFile:[disk stringByAppendingPathComponent:@".DS_Store"] atomically:NO]) return 1;
        // The disk carries the icon of the application.
        [[NSData dataWithContentsOfFile:@(argv[2])] writeToFile:[disk stringByAppendingPathComponent:@".VolumeIcon.icns"] atomically:NO];
        const uint8_t custom[32] = { [8] = 0x04 };
        return setxattr(disk.fileSystemRepresentation, "com.apple.FinderInfo", custom, sizeof custom, 0, 0) != 0;
    }
}
