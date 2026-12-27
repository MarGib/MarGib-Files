// Draws the application icon: the two panels and the arrow of the Windows version, in the shape macOS uses.
//   clang -fobjc-arc -framework Cocoa Assets/MakeIcon.m -o build/make-icon && build/make-icon Assets/AppIcon.icns
#import <Cocoa/Cocoa.h>

static NSColor *RGB(uint32_t v) { return [NSColor colorWithSRGBRed:(v >> 16 & 255) / 255.0 green:(v >> 8 & 255) / 255.0 blue:(v & 255) / 255.0 alpha:1]; }
static NSBezierPath *Round(CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat r) { return [NSBezierPath bezierPathWithRoundedRect:NSMakeRect(x, y, w, h) xRadius:r yRadius:r]; }

/// A vertical gradient of flat stripes. NSGradient adds noise against banding, which makes the PNG files five times larger.
static void Fill(NSBezierPath *path, uint32_t top, uint32_t bottom) {
    [NSGraphicsContext saveGraphicsState];
    [path addClip];
    NSRect r = path.bounds;
    enum { Stripes = 64 };
    for (int i = 0; i < Stripes; i++) {
        [[RGB(top) blendedColorWithFraction:i / (CGFloat)Stripes ofColor:RGB(bottom)] set];
        NSRectFill(NSMakeRect(r.origin.x, r.origin.y, r.size.width, r.size.height * (Stripes - i) / Stripes));
    }
    [NSGraphicsContext restoreGraphicsState];
}

static void Draw(void) {   // on a 1024 × 1024 canvas
    NSBezierPath *tile = Round(100, 100, 824, 824, 186);
    Fill(tile, 0x1E2A4A, 0x0B1222);
    const uint32_t panel[2][2] = { { 0x38BDF8, 0x2563EB }, { 0xC084FC, 0x7C3AED } };
    for (int side = 0; side < 2; side++) {
        CGFloat x = side ? 536 : 188;
        Fill(Round(x, 220, 300, 584, 52), panel[side][0], panel[side][1]);
        [[NSColor colorWithWhite:1 alpha:0.9] set];
        const CGFloat widths[] = { 204, 150, 180, 120 };
        for (int i = 0; i < 4; i++) [Round(x + 48, 690 - i * 116, widths[i], 40, 20) fill];
    }
    NSBezierPath *arrow = [NSBezierPath bezierPath];
    const NSPoint points[] = { { 392, 548 }, { 536, 548 }, { 536, 632 }, { 672, 498 }, { 536, 364 }, { 536, 448 }, { 392, 448 } };
    [arrow appendBezierPathWithPoints:(NSPoint *)points count:7];
    [arrow closePath];
    arrow.lineJoinStyle = NSLineJoinStyleRound;
    arrow.lineWidth = 56;
    [RGB(0x111A30) set];
    [arrow stroke];
    arrow.lineWidth = 16;
    [RGB(0x34D399) set];
    [arrow stroke];
    [arrow fill];
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:@"MarGibFiles.iconset"];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        const struct { int pixels; const char *name; } sizes[] = { { 16, "16x16" }, { 32, "16x16@2x" }, { 64, "32x32@2x" }, { 128, "128x128" }, { 256, "128x128@2x" }, { 512, "256x256@2x" }, { 1024, "512x512@2x" } };
        for (size_t i = 0; i < sizeof sizes / sizeof *sizes; i++) {
            NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:sizes[i].pixels pixelsHigh:sizes[i].pixels
                bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
            NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
            CGContextScaleCTM(NSGraphicsContext.currentContext.CGContext, sizes[i].pixels / 1024.0, sizes[i].pixels / 1024.0);
            Draw();
            [[rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}]
                writeToFile:[folder stringByAppendingFormat:@"/icon_%s.png", sizes[i].name] atomically:YES];
        }
        NSTask *task = [NSTask launchedTaskWithLaunchPath:@"/usr/bin/iconutil" arguments:@[@"-c", @"icns", folder, @"-o", @(argv[1])]];
        [task waitUntilExit];
        return task.terminationStatus;
    }
}
