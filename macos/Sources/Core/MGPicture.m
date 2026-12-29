#import "MGPicture.h"
#import <ImageIO/ImageIO.h>

NSData *MGPictureForCopying(NSString *path) {
    const double Most = 50e6;
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], NULL);
    if (!source) return nil;
    size_t main = CGImageSourceGetPrimaryImageIndex(source);
    NSDictionary *about = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, main, NULL));
    double width = [about[(id)kCGImagePropertyPixelWidth] doubleValue], height = [about[(id)kCGImagePropertyPixelHeight] doubleValue];
    double longer = MAX(width, height), points = width * height;
    if (points > Most) longer = floor(longer * sqrt(Most / points));
    CGImageRef image = longer < 1 ? NULL : CGImageSourceCreateThumbnailAtIndex(source, main, (__bridge CFDictionaryRef)@{
        (id)kCGImageSourceCreateThumbnailFromImageAlways: @YES, (id)kCGImageSourceCreateThumbnailWithTransform: @YES, (id)kCGImageSourceThumbnailMaxPixelSize: @(longer) });
    CFRelease(source);
    if (!image) return nil;
    NSMutableData *png = [NSMutableData data];
    CGImageDestinationRef out = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)png, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(out, image, NULL);
    BOOL good = CGImageDestinationFinalize(out);
    CFRelease(out);
    CGImageRelease(image);
    return good ? png : nil;
}
