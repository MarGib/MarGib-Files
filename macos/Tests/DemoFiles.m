// Invented files for the pictures in the README.
#import <Cocoa/Cocoa.h>

static NSString *root;
static int age;

static void Put(NSString *name, NSData *data) {
    NSString *path = [root stringByAppendingPathComponent:name];
    [data writeToFile:path atomically:NO];
    [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: [NSDate dateWithTimeIntervalSinceReferenceDate:804000000 - 3600.0 * 7 * age++] } ofItemAtPath:path error:nil];
}
static NSData *Text(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }
static NSData *Zeros(double mb) { return [NSMutableData dataWithLength:(NSUInteger)(mb * 1048576)]; }

static NSData *Mountains(CGFloat hue) {
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:1200 pixelsHigh:900 bitsPerSample:8 samplesPerPixel:4
        hasAlpha:YES isPlanar:NO colorSpaceName:NSCalibratedRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithBitmapImageRep:rep];
    [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithHue:hue saturation:0.55 brightness:0.95 alpha:1] endingColor:[NSColor colorWithHue:hue + 0.45 saturation:0.35 brightness:1 alpha:1]]
        drawInRect:NSMakeRect(0, 0, 1200, 900) angle:-90];
    [[NSColor colorWithWhite:1 alpha:0.9] set];
    [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(820, 620, 130, 130)] fill];
    for (int layer = 0; layer < 4; layer++) {
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(0, 0)];
        for (int x = 0; x <= 1200; x += 10)
            [p lineToPoint:NSMakePoint(x, 480 - layer * 110 + 90 * sin(x / (170.0 - layer * 20) + layer * 2) + 34 * fabs(sin(x / 47.0 + layer)))];
        [p lineToPoint:NSMakePoint(1200, 0)];
        [[NSColor colorWithHue:hue + 0.02 saturation:0.5 + layer * 0.1 brightness:0.62 - layer * 0.14 alpha:1] set];
        [p fill];
    }
    return [rep representationUsingType:NSBitmapImageFileTypeJPEG properties:@{ NSImageCompressionFactor: @0.8 }];
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        root = @(argv[1]);
        for (int i = 1; i <= 8; i++) {
            NSData *picture = Mountains(0.5 + i * 0.03);
            Put([NSString stringWithFormat:@"Projects/Trip/DSC_%04d.jpg", 1040 + i], picture);
            if (i < 6) Put([NSString stringWithFormat:@"Backup/Trip/DSC_%04d.jpg", 1040 + i], picture);
        }
        Put(@"Projects/Music/Theme.m4a", Zeros(6.2));
        Put(@"Projects/Website/index.html", Text(@"<h1>Hello</h1>\n"));
        age = 0;
        Put(@"Projects/Report 2026.pdf", Zeros(2.4));
        Put(@"Projects/Mountains.jpg", Mountains(0.58));
        Put(@"Projects/Budget.xlsx", Zeros(0.4));
        Put(@"Projects/Interview.mov", Zeros(18.5));
        Put(@"Projects/release.zip", Zeros(9.1));
        Put(@"Projects/backup.sh", Text(@"#!/bin/sh\nrsync -a Projects/ Backup/\n"));
        Put(@"Projects/main.swift", Text(@"print(\"Hello\")\n"));
        Put(@"Projects/Notes.md", Text(@"# Notes\n\n- call the printer\n- order new cables\n"));
        Put(@"Projects/Contract.docx", Zeros(0.2));
        Put(@"Projects/Podcast.mp3", Zeros(12.7));
        age += 30;
        Put(@"Backup/Budget.xlsx", Zeros(0.3));
        Put(@"Backup/Notes.md", Text(@"# Notes\n"));
        Put(@"Backup/Contract 2025.docx", Zeros(0.2));
        Put(@"Backup/Interview.mov", Zeros(18.5));
        Put(@"Backup/Old logo.png", Zeros(1.1));
    }
}
