#import "MGIcons.h"
#import "MGUI.h"
#import <DiskArbitration/DiskArbitration.h>
#import <sys/mount.h>

static NSColor *RGBOf(NSColor *c) { return [c colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.grayColor; }
static NSColor *Mix(NSColor *c, NSColor *with, CGFloat part) { return [c blendedColorWithFraction:part ofColor:RGBOf(with)]; }
static NSColor *Light(NSColor *c, CGFloat part) { return Mix(c, NSColor.whiteColor, part); }
static NSColor *Deep(NSColor *c, CGFloat part) { return Mix(c, NSColor.blackColor, part); }

/// Every icon is drawn once on a grid of 32 × 32 and kept.
static NSImage *Icon(NSString *name, NSArray<NSColor *> *colors, CGFloat side, void (^draw)(void)) {
    static NSCache<NSString *, NSImage *> *cache;
    if (!cache) cache = [NSCache new];
    NSMutableString *key = [NSMutableString stringWithFormat:@"%@ %g", name, side];
    for (NSColor *c in colors) [key appendFormat:@" %02x%02x%02x", (int)(c.redComponent * 255), (int)(c.greenComponent * 255), (int)(c.blueComponent * 255)];
    NSImage *icon = [cache objectForKey:key];
    if (!icon) {
        icon = [NSImage imageWithSize:NSMakeSize(side, side) flipped:NO drawingHandler:^BOOL(NSRect r) {
            NSAffineTransform *grid = [NSAffineTransform transform];
            [grid scaleBy:r.size.width / 32];
            [grid concat];
            draw();
            return YES;
        }];
        [cache setObject:icon forKey:key];
    }
    return icon;
}

static void Fill(NSBezierPath *path, NSColor *top, NSColor *bottom) { [[[NSGradient alloc] initWithStartingColor:top endingColor:bottom] drawInBezierPath:path angle:-90]; }

/// A symbol that just fits into `box`, in one colour.
static void Sign(NSString *symbol, NSRect box, NSColor *color) {
    NSImage *image = [MGSymbol(symbol, nil) imageWithSymbolConfiguration:[[NSImageSymbolConfiguration configurationWithPointSize:24 weight:NSFontWeightBold]
        configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[color]]]];
    NSSize size = image.size;
    if (!size.width) return;
    CGFloat scale = MIN(box.size.width / size.width, box.size.height / size.height);
    size = NSMakeSize(size.width * scale, size.height * scale);
    [image drawInRect:NSMakeRect(NSMidX(box) - size.width / 2, NSMidY(box) - size.height / 2, size.width, size.height)];
}

/// A closed path through the points with round corners.
static NSBezierPath *Round(const NSPoint *p, int count, CGFloat radius) {
    NSBezierPath *path = [NSBezierPath bezierPath];
    [path moveToPoint:NSMakePoint((p[count - 1].x + p[0].x) / 2, (p[count - 1].y + p[0].y) / 2)];
    for (int i = 0; i < count; i++) [path appendBezierPathWithArcFromPoint:p[i] toPoint:p[(i + 1) % count] radius:radius];
    [path closePath];
    return path;
}

NSImage *MGFolderIcon(NSString *symbol, NSColor *color, CGFloat side) {
    color = RGBOf(color);
    return Icon([@"folder " stringByAppendingString:symbol ?: @""], @[color], side, ^{
        const NSPoint back[] = { {2, 27.5}, {12, 27.5}, {15, 24.5}, {30, 24.5}, {30, 5}, {2, 5} };
        Fill(Round(back, 6, 2.5), Deep(color, 0.12), Deep(color, 0.3));
        NSBezierPath *front = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(2, 4.5, 28, 17) xRadius:3 yRadius:3];
        Fill(front, Light(color, 0.38), color);
        [NSGraphicsContext saveGraphicsState];   // light falls on the upper edge
        [front addClip];
        [[NSColor colorWithWhite:1 alpha:0.45] set];
        NSRectFillUsingOperation(NSMakeRect(2, 20.4, 28, 1.1), NSCompositingOperationSourceOver);
        [NSGraphicsContext restoreGraphicsState];
        if (symbol) Sign(symbol, NSMakeRect(8.5, 6, 15, 13.2), Deep(color, 0.56));
    });
}

NSImage *MGFileIcon(MGKind kind, NSColor *color, NSColor *paper, CGFloat side) {
    static NSString *const signs[MGKindCount] = {
        [MGKindApp] = @"gearshape.fill", [MGKindImage] = @"mountain.2.fill", [MGKindPDF] = @"text.below.photo.fill", [MGKindDocument] = @"text.alignleft",
        [MGKindSheet] = @"tablecells.fill", [MGKindArchive] = @"shippingbox.fill", [MGKindAudio] = @"music.note", [MGKindVideo] = @"play.fill",
        [MGKindCode] = @"chevron.left.forwardslash.chevron.right", [MGKindText] = @"text.alignleft", [MGKindLink] = @"link",
    };
    NSString *sign = kind < MGKindCount ? signs[kind] : nil;
    color = RGBOf(color);
    paper = paper ? RGBOf(paper) : nil;
    return Icon([NSString stringWithFormat:@"file %d", kind], paper ? @[color, paper] : @[color], side, ^{
        const NSPoint sheet[] = { {5.5, 30}, {18.5, 30}, {26.5, 22}, {26.5, 2}, {5.5, 2} };
        NSColor *base = paper ?: color;
        Fill(Round(sheet, 5, 2.8), paper ? base : Light(base, 0.25), paper ? Deep(base, 0.08) : base);
        const NSPoint fold[] = { {18.2, 30}, {18.2, 22}, {26.5, 22} };
        Fill(Round(fold, 3, 1), paper ? Mix(base, color, 0.45) : Light(base, 0.72), paper ? Mix(base, color, 0.3) : Light(base, 0.5));
        if (sign) Sign(sign, NSMakeRect(8.6, 5, 14.8, 14), paper ? color : NSColor.whiteColor);
    });
}

NSImage *MGDiskIcon(MGDisk disk, CGFloat side) {
    NSColor *silver = [NSColor colorWithSRGBRed:0.66 green:0.69 blue:0.74 alpha:1];
    NSColor *body = RGBOf(disk == MGDiskExternal ? NSColor.systemOrangeColor : disk == MGDiskNetwork ? NSColor.systemTealColor : disk == MGDiskCard ? NSColor.systemIndigoColor : disk == MGDiskStick ? NSColor.systemGreenColor : silver);
    NSString *badge = disk == MGDiskExternal ? @"eject.fill" : disk == MGDiskNetwork ? @"globe" : disk == MGDiskImage ? @"arrow.down" : nil;
    return Icon([NSString stringWithFormat:@"disk %ld", disk], @[body], side, ^{
        if (disk == MGDiskCard) {
            const NSPoint card[] = { {6, 30}, {20, 30}, {26, 24}, {26, 2}, {6, 2} };
            Fill(Round(card, 5, 2.5), Light(body, 0.3), body);
            [[NSColor colorWithWhite:1 alpha:0.85] set];
            for (int i = 0; i < 4; i++) [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(8.5 + i * 3.4, 22, 2.1, 5.5) xRadius:0.8 yRadius:0.8] fill];
            [[NSColor colorWithWhite:1 alpha:0.3] set];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(8.8, 5, 14.4, 11.5) xRadius:1.6 yRadius:1.6] fill];
            return;
        }
        if (disk == MGDiskStick) {   // leans to the right, the plug up
            NSAffineTransform *lean = [NSAffineTransform transform];
            [lean translateXBy:16 yBy:16];
            [lean rotateByDegrees:-32];
            [lean scaleBy:0.93];
            [lean translateXBy:-16 yBy:-16];
            [lean concat];
            Fill([NSBezierPath bezierPathWithRoundedRect:NSMakeRect(11, 21, 10, 11) xRadius:1.2 yRadius:1.2], Light(silver, 0.55), silver);
            [Deep(silver, 0.55) set];
            for (int i = 0; i < 2; i++) [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(12.8 + i * 3.9, 26, 2.5, 3) xRadius:0.5 yRadius:0.5] fill];
            NSBezierPath *stick = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(8, 0, 16, 22.5) xRadius:4 yRadius:4];
            Fill(stick, Light(body, 0.25), Deep(body, 0.18));
            [[NSColor colorWithWhite:1 alpha:0.9] set];
            [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(11.5, 15.5, 9, 2.4) xRadius:1.2 yRadius:1.2] fill];
            [[NSColor colorWithWhite:1 alpha:0.35] set];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(13.2, 3, 5.6, 5.6)] fill];
            return;
        }
        const NSPoint top[] = { {7, 26}, {25, 26}, {30, 13}, {2, 13} };
        Fill(Round(top, 4, 2.6), Light(body, 0.62), Light(body, 0.3));
        NSBezierPath *front = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(2, 6, 28, 10) xRadius:3 yRadius:3];
        Fill(front, body, Deep(body, 0.28));
        [NSGraphicsContext saveGraphicsState];
        [front addClip];
        [[NSColor colorWithWhite:1 alpha:0.5] set];
        NSRectFillUsingOperation(NSMakeRect(2, 15, 28, 1), NSCompositingOperationSourceOver);
        [NSGraphicsContext restoreGraphicsState];
        [Deep(body, 0.55) set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(6, 10, 10, 2) xRadius:1 yRadius:1] fill];
        if (!badge) {   // the lamp
            [RGBOf(NSColor.systemGreenColor) set];
            [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(23, 9.2, 3.6, 3.6)] fill];
            return;
        }
        NSRect circle = NSMakeRect(16.5, 1, 15, 15);
        [NSColor.whiteColor set];
        [[NSBezierPath bezierPathWithOvalInRect:circle] fill];
        circle = NSInsetRect(circle, 1.2, 1.2);
        NSColor *deep = Deep(body, 0.3);
        Fill([NSBezierPath bezierPathWithOvalInRect:circle], Deep(body, 0.15), deep);
        Sign(badge, NSInsetRect(circle, 2.4, 2.4), NSColor.whiteColor);
    });
}

NSImage *MGGlyphIcon(NSString *symbol, NSColor *color, CGFloat side) {
    color = RGBOf(color);
    return Icon([@"glyph " stringByAppendingString:symbol], @[color], side, ^{
        CGContextRef c = NSGraphicsContext.currentContext.CGContext;
        CGContextBeginTransparencyLayer(c, NULL);
        NSRect all = NSMakeRect(1, 1, 30, 30);
        Sign(symbol, all, color);
        CGContextSetBlendMode(c, kCGBlendModeSourceAtop);
        NSGradient *g = [[NSGradient alloc] initWithStartingColor:Light(color, 0.4) endingColor:color];
        [g drawFromPoint:NSMakePoint(16, 26) toPoint:NSMakePoint(16, 6) options:NSGradientDrawsBeforeStartingLocation | NSGradientDrawsAfterEndingLocation];
        CGContextEndTransparencyLayer(c);
    });
}

NSImage *MGSwatch(NSColor *background, NSColor *accent) {
    background = RGBOf(background);
    accent = RGBOf(accent);
    return Icon(@"swatch", @[background, accent], 16, ^{
        NSBezierPath *p = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(3, 3, 26, 26)];
        [background set];
        [p fill];
        [NSGraphicsContext saveGraphicsState];
        [p addClip];
        [accent set];
        NSRectFill(NSMakeRect(16, 0, 16, 32));
        [NSGraphicsContext restoreGraphicsState];
        [[NSColor colorWithWhite:0.5 alpha:0.7] set];
        p.lineWidth = 2;
        [p stroke];
    });
}

NSString *MGFolderSymbol(NSString *directory, NSString *name) {
    static NSDictionary<NSString *, NSString *> *own, *system;
    static NSString *home;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        home = NSHomeDirectory();
        own = @{ @"Desktop": @"menubar.dock.rectangle", @"Downloads": @"arrow.down", @"Documents": @"doc.text.fill", @"Pictures": @"photo.fill", @"Music": @"music.note",
                 @"Movies": @"film.fill", @"Public": @"person.2.fill", @"Library": @"building.columns.fill", @"Applications": @"square.grid.2x2.fill" };
        system = @{ @"Applications": @"square.grid.2x2.fill", @"Library": @"building.columns.fill", @"System": @"gearshape.fill", @"Users": @"person.2.fill" };
    });
    if ([directory isEqualToString:home]) return own[name];
    if ([directory isEqualToString:@"/"]) return system[name];
    return [name isEqualToString:home.lastPathComponent] && [directory isEqualToString:home.stringByDeletingLastPathComponent] ? @"house.fill" : nil;
}

NSImage *MGPhoneIcon(BOOL camera, CGFloat side) {
    NSColor *body = RGBOf(NSColor.systemPinkColor);
    if (camera) return MGGlyphIcon(@"camera.fill", body, side);
    return Icon(@"phone", @[body], side, ^{
        Fill([NSBezierPath bezierPathWithRoundedRect:NSMakeRect(7, 0.5, 18, 31) xRadius:4.6 yRadius:4.6], [NSColor colorWithWhite:0.42 alpha:1], [NSColor colorWithWhite:0.2 alpha:1]);
        NSBezierPath *screen = [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(8.8, 2.3, 14.4, 27.4) xRadius:3 yRadius:3];
        [NSGraphicsContext saveGraphicsState];
        [screen addClip];
        Fill([NSBezierPath bezierPathWithRect:screen.bounds], RGBOf(NSColor.systemOrangeColor), body);
        // A photo: the sun and two hills.
        [[NSColor colorWithWhite:1 alpha:0.95] set];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(17, 18, 4, 4)] fill];
        const NSPoint back[] = { {13, 2}, {26, 2}, {26, 10}, {19.5, 14.5} }, front[] = { {6, 2}, {21, 2}, {12.5, 12.5} };
        [[NSColor colorWithWhite:1 alpha:0.55] set];
        [Round(back, 4, 0.6) fill];
        [[NSColor colorWithWhite:1 alpha:0.9] set];
        [Round(front, 3, 0.6) fill];
        [NSGraphicsContext restoreGraphicsState];
        [[NSColor colorWithWhite:0.1 alpha:1] set];
        [[NSBezierPath bezierPathWithRoundedRect:NSMakeRect(13, 26.6, 6, 1.8) xRadius:0.9 yRadius:0.9] fill];
    });
}

MGDisk MGDiskKind(NSString *path) {
    struct statfs *all, *found = NULL;
    for (int i = getmntinfo(&all, MNT_NOWAIT) - 1; i >= 0; i--) if (!strcmp(all[i].f_mntonname, path.fileSystemRepresentation)) found = all + i;
    if (!found || [path isEqualToString:@"/"]) return MGDiskInternal;
    if (!(found->f_flags & MNT_LOCAL)) return MGDiskNetwork;
    DASessionRef session = DASessionCreate(NULL);
    DADiskRef disk = session ? DADiskCreateFromBSDName(NULL, session, found->f_mntfromname) : NULL;
    NSDictionary *facts = disk ? CFBridgingRelease(DADiskCopyDescription(disk)) : nil;
    if (disk) CFRelease(disk);
    if (session) CFRelease(session);
    return MGDiskKindOf(facts);
}

MGDisk MGDiskKindOf(NSDictionary *facts) {
    NSString *protocol = facts[(__bridge NSString *)kDADiskDescriptionDeviceProtocolKey];
    if ([protocol isEqualToString:@"Disk Image"] || [protocol isEqualToString:@"Virtual Interface"]) return MGDiskImage;
    if ([protocol isEqualToString:@"Secure Digital"]) return MGDiskCard;
    if ([facts[(__bridge NSString *)kDADiskDescriptionDeviceInternalKey] boolValue]) return MGDiskInternal;
    // Drives in a case say that their medium is fixed, sticks that it can be taken out.
    BOOL removable = [facts[(__bridge NSString *)kDADiskDescriptionMediaRemovableKey] boolValue];
    return removable && [protocol isEqualToString:@"USB"] ? MGDiskStick : MGDiskExternal;
}
