// Invented files for the pictures in the README.
#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>

static NSString *root;
static int age;

/// So many seconds before June 24th 2026, 13:20 on this Mac. The pictures of Windows and Ubuntu show the same sizes and dates.
static NSDate *Day(double before) {
    NSDate *noon = [NSDate dateWithTimeIntervalSinceReferenceDate:804000000];
    return [noon dateByAddingTimeInterval:-before - [NSTimeZone.localTimeZone secondsFromGMTForDate:noon]];
}
static void Put(NSString *name, NSData *data) {
    NSString *path = [root stringByAppendingPathComponent:name];
    [data writeToFile:path atomically:NO];
    [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: Day(3600.0 * 7 * age++) } ofItemAtPath:path error:nil];
}
static NSData *Text(NSString *s) { return [s dataUsingEncoding:NSUTF8StringEncoding]; }
/// A picture of just this size: what follows its end does not count.
static NSData *Sized(NSData *picture, NSUInteger size) {
    NSMutableData *d = [picture mutableCopy];
    d.length = MAX(d.length, size / 1000 * 1024 + size % 1000 * 1024 / 1000);   // sizes in thousands, as they are shown
    return d;
}
/// Megabytes without a meaning, the same ones for the same number.
static NSData *Noise(double megabytes, uint32_t seed) {
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)(megabytes * 1048576)];
    uint32_t *p = d.mutableBytes;
    for (NSUInteger i = 0; i < d.length / 4; i++) p[i] = seed = seed * 1664525 + 1013904223;
    return d;
}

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

/// Mountains that move past each other while the sun comes up.
static void Film(NSString *path) {
    enum { Width = 1280, Height = 720, Rate = 12, Seconds = 60 };
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:path] fileType:AVFileTypeMPEG4 error:nil];
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{ AVVideoCodecKey: AVVideoCodecTypeH264, AVVideoWidthKey: @(Width), AVVideoHeightKey: @(Height),
        AVVideoCompressionPropertiesKey: @{ AVVideoMaxKeyFrameIntervalKey: @24, AVVideoAverageBitRateKey: @4000000 } }];
    AVAssetWriterInputPixelBufferAdaptor *a = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:in sourcePixelBufferAttributes:
        @{ (id)kCVPixelBufferPixelFormatTypeKey: @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey: @(Width), (id)kCVPixelBufferHeightKey: @(Height) }];
    [w addInput:in];
    [w startWriting];
    [w startSessionAtSourceTime:kCMTimeZero];
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    for (int i = 0; i < Rate * Seconds; i++) @autoreleasepool {
        while (!in.readyForMoreMediaData) usleep(500);
        CVPixelBufferRef b = NULL;
        CVPixelBufferPoolCreatePixelBuffer(NULL, a.pixelBufferPool, &b);
        CVPixelBufferLockBaseAddress(b, 0);
        CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(b), Width, Height, 8, CVPixelBufferGetBytesPerRow(b), space, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | (CGBitmapInfo)kCGBitmapByteOrder32Little);
        NSGraphicsContext.currentContext = [NSGraphicsContext graphicsContextWithCGContext:c flipped:NO];
        double t = (double)i / Rate, dawn = MIN(1, t / 40);
        [[[NSGradient alloc] initWithStartingColor:[NSColor colorWithHue:0.62 - 0.05 * dawn saturation:0.7 - 0.2 * dawn brightness:0.35 + 0.5 * dawn alpha:1]
                                       endingColor:[NSColor colorWithHue:0.06 + 0.03 * dawn saturation:0.6 brightness:0.8 + 0.2 * dawn alpha:1]] drawInRect:NSMakeRect(0, 0, Width, Height) angle:-90];
        [[NSColor colorWithHue:0.12 saturation:0.35 brightness:1 alpha:0.95] set];
        [[NSBezierPath bezierPathWithOvalInRect:NSMakeRect(820, 260 + 260 * dawn, 120, 120)] fill];
        for (int layer = 0; layer < 5; layer++) {
            NSBezierPath *p = [NSBezierPath bezierPath];
            [p moveToPoint:NSMakePoint(0, 0)];
            for (int x = 0; x <= Width; x += 8) {
                double at = x + t * (6 + layer * layer * 7) + layer * 700;
                [p lineToPoint:NSMakePoint(x, 400 - layer * 82 + 70 * sin(at / (190.0 - layer * 18)) + 30 * fabs(sin(at / 53.0)) + 8 * sin(at / 17.0))];
            }
            [p lineToPoint:NSMakePoint(Width, 0)];
            [[NSColor colorWithHue:0.6 - layer * 0.015 saturation:0.35 + layer * 0.1 brightness:(0.62 - layer * 0.12) * (0.6 + 0.4 * dawn) alpha:1] set];
            [p fill];
        }
        CGContextRelease(c);
        CVPixelBufferUnlockBaseAddress(b, 0);
        [a appendPixelBuffer:b withPresentationTime:CMTimeMake(i, Rate)];
        CVPixelBufferRelease(b);
    }
    CGColorSpaceRelease(space);
    [in markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        root = @(argv[1]);
        for (int i = 1; i <= 8; i++) {
            static const int sizes[] = { 67600, 66500, 66200, 67000, 68300, 67400, 68900, 68800 };
            NSData *picture = Sized(Mountains(0.5 + i * 0.03), sizes[i - 1]);
            age = i;
            Put([NSString stringWithFormat:@"Projects/Trip/DSC_%04d.jpg", 1040 + i], picture);
            age = i;
            if (i < 6) Put([NSString stringWithFormat:@"Backup/Trip/DSC_%04d.jpg", 1040 + i], picture);
        }
        Put(@"Projects/Music/Theme.m4a", Noise(4.9, 803));
        Put(@"Projects/Website/index.html", Text(@"<h1>Hello</h1>\n"));
        Film([root stringByAppendingPathComponent:@"Projects/Mountains at Dawn.mp4"]);
        age = 0;
        Put(@"Projects/Report 2026.pdf", Noise(2.4, 1230));
        Put(@"Projects/Mountains.jpg", Sized(Mountains(0.58), 66900));
        Put(@"Projects/Budget.xlsx", Noise(0.4, 1112));
        Put(@"Projects/Interview.mov", Noise(18.5, 1341));
        Put(@"Projects/release.zip", Noise(9.1, 1122));
        // As large as on the other systems, with a box that players skip.
        NSMutableData *film = [NSMutableData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"Projects/Mountains at Dawn.mp4"]];
        NSUInteger whole = 8.4 * 1048576, rest = whole - film.length;
        uint32_t box[] = { CFSwapInt32HostToBig((uint32_t)rest), CFSwapInt32HostToBig('free') };
        [film appendBytes:box length:sizeof box];
        film.length = whole;
        Put(@"Projects/Mountains at Dawn.mp4", film);
        Put(@"Projects/Mountains at Dawn.srt", Text(@"1\r\n00:00:01,000 --> 00:00:15,000\r\nThe valley is still asleep.\r\n\r\n2\r\n00:00:16,000 --> 00:00:40,000\r\nThen the first light touches the peaks.\r\n\r\n3\r\n00:00:41,000 --> 00:00:58,000\r\nA new day begins.\r\n"));
        Put(@"Projects/backup.sh", Text(@"#!/bin/sh\nrsync -a Projects/ Backup/\n"));
        Put(@"Projects/main.swift", Text(@"import Foundation\n\n/// Walks through a folder and adds up what it holds.\nstruct Folder {\n    let url: URL\n\n    func size() throws -> Int {\n        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.fileSizeKey])\n        return try files.reduce(0) { sum, file in\n            sum + (try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)\n        }\n    }\n}\n\nlet trip = Folder(url: URL(fileURLWithPath: \"Trip\"))\nprint(\"Trip: \\(try trip.size()) bytes\")\n"));
        Put(@"Projects/Notes.md", Text(@"# Notes\n\n- call the printer\n- order new cables\n- choose photos for the album\n- back up the website\n"));
        Put(@"Projects/Contract.docx", Noise(0.2, 1306));
        Put(@"Projects/Podcast.mp3", Noise(12.2, 1036));
        age = 42;
        Put(@"Backup/Budget.xlsx", Noise(0.3, 99));
        Put(@"Backup/Notes.md", Text(@"# Notes\n\n- call the printer\n- renew the domain\n- choose photos for the album\n"));
        Put(@"Backup/Contract 2025.docx", Noise(0.2, 2025));
        Put(@"Backup/Interview.mov", Noise(18.5, 1341));
        Put(@"Backup/Report 2026 copy.pdf", [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"Projects/Report 2026.pdf"]]);
        Put(@"Backup/Old logo.png", [Noise(0.02, 1123) subdataWithRange:NSMakeRange(0, 20377)]);
        // Folders get dates as well, or they would all be from the moment the pictures were taken.
        NSDictionary *days = @{ @"Projects/Trip": @13, @"Projects/Music": @14, @"Projects/Website": @16, @"Backup/Trip": @11, @"Backup/Music": @12 };
        for (NSString *folder in days)
            [NSFileManager.defaultManager setAttributes:@{ NSFileModificationDate: Day(86400 * [days[folder] doubleValue]) } ofItemAtPath:[root stringByAppendingPathComponent:folder] error:nil];
    }
}
