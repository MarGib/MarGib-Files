#import "MGMedia.h"
#import "MGLocalization.h"
#import "MGMovie.h"
#import <AVFoundation/AVFoundation.h>
#import <ImageIO/ImageIO.h>
#import <sys/stat.h>

@implementation MGMedia {
    NSMutableArray<NSString *> *_line;
    NSMutableArray<NSArray<NSString *> *> *_rows, *_fileRows;
}

+ (NSString *)clock:(double)t {
    int s = (int)t;
    return s >= 3600 ? [NSString stringWithFormat:@"%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60] : [NSString stringWithFormat:@"%d:%02d", s / 60, s % 60];
}

+ (NSString *)safe:(id)text {
    if ([text isKindOfClass:NSNumber.class]) text = [text stringValue];
    if (![text isKindOfClass:NSString.class]) return nil;
    NSString *s = [[[text componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    enum { Most = 500 };
    if (s.length > Most) s = [[s substringToIndex:[s rangeOfComposedCharacterSequenceAtIndex:Most].location] stringByAppendingString:@"…"];
    return s.length ? s : nil;
}

- (void)row:(NSString *)name is:(id)value {
    NSString *text = [MGMedia safe:value];
    if (text) [_rows addObject:@[name, text]];
}
- (void)say:(NSString *)text { if (text.length) [_line addObject:text]; }

/// "2026:07:14 18:22:05" the way dates are written here. No time zone is worked out: the camera knows best what its clock said.
static NSString *CameraDate(NSString *text, NSString **day) {
    int y, mo, d, h, mi;
    if (![text isKindOfClass:NSString.class] || sscanf(text.UTF8String, "%4d%*1[:-]%2d%*1[:-]%2d%*1[ T]%2d:%2d", &y, &mo, &d, &h, &mi) != 5 || y < 1800 || mo < 1 || mo > 12 || d < 1 || d > 31) return nil;
    if (day) *day = [NSString stringWithFormat:@"%04d-%02d-%02d", y, mo, d];
    return [NSString stringWithFormat:@"%04d-%02d-%02d %02d:%02d", y, mo, d, h, mi];
}

static NSString *Tidy(double v, int most) {
    NSNumberFormatter *f = [NSNumberFormatter new];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.maximumFractionDigits = most;
    f.minimumIntegerDigits = 1;
    return MGDecimal([f stringFromNumber:@(v)]);
}

+ (instancetype)of:(MGItem *)item at:(NSString *)path asset:(AVURLAsset *)asset {
    MGMedia *m = [self new];
    m->_line = [NSMutableArray array];
    m->_rows = [NSMutableArray array];
    m->_fileRows = [NSMutableArray array];
    if (item->kind == MGKindImage) [m readPicture:item at:path]; else [m readSound:item at:path asset:asset];
    struct stat st;
    [m->_fileRows addObject:@[L(@"Size"), item.sizeText]];
    if (!item->isRemote && !lstat(path.fileSystemRepresentation, &st)) [m->_fileRows addObject:@[L(@"Created"), MGFormatDate(st.st_birthtimespec.tv_sec)]];
    if (item->modified) [m->_fileRows addObject:@[L(@"Modified"), item.modifiedText]];
    return m;
}

- (void)readPicture:(MGItem *)item at:(NSString *)path {
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], (__bridge CFDictionaryRef)@{ (id)kCGImageSourceShouldCache: @NO });
    size_t at = source ? CGImageSourceGetPrimaryImageIndex(source) : 0;
    NSDictionary *all = source ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, at, NULL)) : nil;
    if (source) CFRelease(source);
    NSDictionary *exif = all[(id)kCGImagePropertyExifDictionary], *tiff = all[(id)kCGImagePropertyTIFFDictionary], *gps = all[(id)kCGImagePropertyGPSDictionary], *iptc = all[(id)kCGImagePropertyIPTCDictionary];
    double w = [all[(id)kCGImagePropertyPixelWidth] doubleValue], h = [all[(id)kCGImagePropertyPixelHeight] doubleValue];
    if ([all[(id)kCGImagePropertyOrientation] intValue] >= 5) { double t = w; w = h; h = t; }
    NSString *day = nil, *taken = CameraDate(exif[(id)kCGImagePropertyExifDateTimeOriginal] ?: exif[(id)kCGImagePropertyExifDateTimeDigitized], &day);
    _day = day;
    if (w > 0) {
        NSString *size = [NSString stringWithFormat:@"%.0f × %.0f", w, h];
        [self say:size];
        [self row:L(@"Dimensions") is:w * h >= 1e6 ? [NSString stringWithFormat:@"%@, %@ Mpx", size, Tidy(w * h / 1e6, 1)] : size];
    }
    [self say:[item->extension isEqualToString:@"JPG"] ? @"JPEG" : item->extension];
    [self say:item.sizeText];
    if (taken) [self say:[NSString stringWithFormat:L(@"taken %@"), taken]];
    else if (item->modified) [self say:[NSString stringWithFormat:L(@"changed %@"), item.modifiedText]];
    [self row:L(@"Date taken") is:taken];
    NSString *make = [MGMedia safe:tiff[(id)kCGImagePropertyTIFFMake]], *model = [MGMedia safe:tiff[(id)kCGImagePropertyTIFFModel]];
    [self row:L(@"Camera") is:make && model && ![model.lowercaseString hasPrefix:[make.lowercaseString componentsSeparatedByString:@" "][0]] ? [NSString stringWithFormat:@"%@ %@", make, model] : model ?: make];
    [self row:L(@"Lens") is:exif[(id)kCGImagePropertyExifLensModel]];
    double time = [exif[(id)kCGImagePropertyExifExposureTime] doubleValue], f = [exif[(id)kCGImagePropertyExifFNumber] doubleValue], mm = [exif[(id)kCGImagePropertyExifFocalLength] doubleValue];
    if (time > 0) [self row:L(@"Exposure") is:time < 0.4 ? [NSString stringWithFormat:@"1/%.0f s", 1 / time] : [Tidy(time, 1) stringByAppendingString:@" s"]];
    if (f > 0) [self row:L(@"Aperture") is:[@"f/" stringByAppendingString:Tidy(f, 1)]];
    [self row:@"ISO" is:[exif[(id)kCGImagePropertyExifISOSpeedRatings] isKindOfClass:NSArray.class] ? [exif[(id)kCGImagePropertyExifISOSpeedRatings] firstObject] : nil];
    if (mm > 0) [self row:L(@"Focal length") is:[Tidy(mm, 1) stringByAppendingString:@" mm"]];
    NSArray *words = iptc[(id)kCGImagePropertyIPTCKeywords];
    if ([words isKindOfClass:NSArray.class]) [self row:L(@"Keywords") is:[[words valueForKey:@"description"] componentsJoinedByString:@", "]];
    [self row:L(@"Description") is:iptc[(id)kCGImagePropertyIPTCCaptionAbstract] ?: tiff[(id)kCGImagePropertyTIFFImageDescription]];
    NSNumber *lat = gps[(id)kCGImagePropertyGPSLatitude], *lon = gps[(id)kCGImagePropertyGPSLongitude];
    if (lat && lon) _place = [NSString stringWithFormat:@"%.5f, %.5f", [gps[(id)kCGImagePropertyGPSLatitudeRef] isEqual:@"S"] ? -lat.doubleValue : lat.doubleValue, [gps[(id)kCGImagePropertyGPSLongitudeRef] isEqual:@"W"] ? -lon.doubleValue : lon.doubleValue];
}

/// The name people know for what a track is packed with.
static NSString *Codec(FourCharCode c) {
    static NSDictionary<NSString *, NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = @{ @"avc1": @"H.264", @"avc3": @"H.264", @"hvc1": @"HEVC", @"hev1": @"HEVC", @"dvh1": @"HEVC", @"dvhe": @"HEVC", @"muxa": @"HEVC", @"av01": @"AV1", @"vp09": @"VP9", @"vp08": @"VP8", @"mp4v": @"MPEG-4", @"jpeg": @"Motion JPEG", @"mjpa": @"Motion JPEG",
            @"apcn": @"ProRes 422", @"apch": @"ProRes 422 HQ", @"apcs": @"ProRes 422 LT", @"apco": @"ProRes 422 Proxy", @"ap4h": @"ProRes 4444", @"ap4x": @"ProRes 4444 XQ", @"s263": @"H.263", @"mp2v": @"MPEG-2",
            @"aac ": @"AAC", @"aach": @"AAC", @"aacp": @"AAC", @"mp4a": @"AAC", @"alac": @"ALAC", @".mp3": @"MP3", @".mp2": @"MP2", @"ac-3": @"Dolby Digital", @"ec-3": @"Dolby Digital Plus", @"lpcm": @"PCM", @"flac": @"FLAC", @"opus": @"Opus", @"samr": @"AMR", @"ima4": @"IMA 4:1", @"ulaw": @"µ-law", @"alaw": @"A-law" };
    });
    char t[5] = { (char)(c >> 24), (char)(c >> 16), (char)(c >> 8), (char)c, 0 };
    NSString *code = @(t);
    return names[code] ?: [code stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].uppercaseString;
}

static NSString *Rate(double bits) { return bits >= 1e6 ? [Tidy(bits / 1e6, 1) stringByAppendingString:@" Mb/s"] : [NSString stringWithFormat:@"%.0f kb/s", bits / 1000]; }

/// Waits for what AVFoundation reads on its own threads; at most ten seconds.
static BOOL Load(id<AVAsynchronousKeyValueLoading> thing, NSArray<NSString *> *keys) {
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    [thing loadValuesAsynchronouslyForKeys:keys completionHandler:^{ dispatch_semaphore_signal(ready); }];
    return !dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 10 * (int64_t)NSEC_PER_SEC));
}

static NSArray<AVAssetTrack *> *Tracks(AVAsset *asset, AVMediaType type) {
    return [asset.tracks filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(AVAssetTrack *t, NSDictionary *d) { return [t.mediaType isEqualToString:type]; }]];
}

static NSString *Languages(NSArray<AVAssetTrack *> *tracks) {
    NSMutableOrderedSet *names = [NSMutableOrderedSet orderedSet];
    NSLocale *here = [NSLocale localeWithLocaleIdentifier:MGLanguage.current];
    for (AVAssetTrack *t in tracks) {
        NSString *code = t.extendedLanguageTag ?: t.languageCode;
        if (code.length && ![code isEqualToString:@"und"]) [names addObject:[here localizedStringForLanguageCode:code] ?: code];
    }
    return names.count ? [names.array componentsJoinedByString:@", "] : nil;
}

- (void)readSound:(MGItem *)item at:(NSString *)path asset:(AVURLAsset *)asset {
    BOOL film = item->kind == MGKindVideo;
    if (!asset && ![MGMovie reads:path]) asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    NSArray<AVAssetTrack *> *pictures = nil, *sounds = nil, *texts = nil;
    NSMutableDictionary<NSString *, AVMetadataItem *> *tags = [NSMutableDictionary dictionary];
    if (asset && Load(asset, @[@"duration", @"tracks", @"metadata", @"commonMetadata"])) {
        double s = CMTimeGetSeconds(asset.duration);
        _seconds = isfinite(s) ? s : 0;
        pictures = Tracks(asset, AVMediaTypeVideo);
        sounds = Tracks(asset, AVMediaTypeAudio);
        texts = [Tracks(asset, AVMediaTypeSubtitle) arrayByAddingObjectsFromArray:Tracks(asset, AVMediaTypeText)];
        for (AVMetadataItem *t in asset.metadata) if (t.identifier && !tags[t.identifier]) tags[t.identifier] = t;
        for (AVMetadataItem *t in asset.commonMetadata) if (t.commonKey && !tags[t.commonKey]) tags[t.commonKey] = t;
    }
    NSString *(^tag)(NSArray<NSString *> *) = ^NSString *(NSArray<NSString *> *names) {
        for (NSString *n in names) { NSString *text = [MGMedia safe:tags[n].stringValue ?: tags[n].numberValue]; if (text) return text; }
        return nil;
    };
    NSString *clock = _seconds > 0 ? [MGMedia clock:_seconds] : nil;
    AVAssetTrack *picture = pictures.firstObject, *sound = sounds.firstObject;
    CMFormatDescriptionRef drawn = (__bridge CMFormatDescriptionRef)picture.formatDescriptions.firstObject, heard = (__bridge CMFormatDescriptionRef)sound.formatDescriptions.firstObject;
    NSString *look = drawn ? Codec(CMFormatDescriptionGetMediaSubType(drawn)) : nil, *tone = heard ? Codec(CMFormatDescriptionGetMediaSubType(heard)) : nil;
    const AudioStreamBasicDescription *stream = heard ? CMAudioFormatDescriptionGetStreamBasicDescription(heard) : NULL;
    NSString *day = nil, *taken = CameraDate(tag(@[AVMetadataCommonKeyCreationDate, AVMetadataIdentifierQuickTimeMetadataCreationDate]), &day);
    _day = day;
    if (film) {
        CGSize size = picture ? CGRectApplyAffineTransform((CGRect){ .size = picture.naturalSize }, picture.preferredTransform).size : CGSizeZero;
        NSString *dimensions = size.width > 0 ? [NSString stringWithFormat:@"%.0f × %.0f", size.width, size.height] : nil;
        [self say:dimensions];
        [self say:clock];
        [self say:look ? [NSString stringWithFormat:@"%@, %@", item->extension, look] : item->extension];
        [self say:item.sizeText];
        [self say:taken ?: item->modified ? item.modifiedText : nil];
        [self row:L(@"Dimensions") is:dimensions];
        [self row:L(@"Duration") is:clock];
        if (picture.nominalFrameRate > 0) [self row:L(@"Frames per second") is:Tidy(picture.nominalFrameRate, 2)];
        [self row:L(@"Picture|codec") is:look];
        [self row:L(@"Sound|codec") is:tone];
        double rate = 0;
        for (AVAssetTrack *t in asset.tracks) rate += t.estimatedDataRate;
        if (rate > 0) [self row:L(@"Data rate") is:Rate(rate)];
        [self row:L(@"Recorded") is:taken];
        NSString *make = tag(@[AVMetadataCommonKeyMake]), *model = tag(@[AVMetadataCommonKeyModel]);
        [self row:L(@"Camera") is:make && model ? [NSString stringWithFormat:@"%@ %@", make, model] : model ?: make];
        [self row:L(@"Languages of the sound") is:Languages(sounds)];
        [self row:L(@"Languages of the subtitles") is:Languages(texts)];
        NSString *place = tag(@[AVMetadataCommonKeyLocation, AVMetadataIdentifierQuickTimeMetadataLocationISO6709, AVMetadataIdentifierQuickTimeUserDataLocationISO6709]);
        double lat, lon;
        if (place && sscanf(place.UTF8String, "%lf%lf", &lat, &lon) == 2) _place = [NSString stringWithFormat:@"%.5f, %.5f", lat, lon];
        return;
    }
    _title = tag(@[AVMetadataCommonKeyTitle]);
    _artist = tag(@[AVMetadataCommonKeyArtist]);
    NSString *album = tag(@[AVMetadataCommonKeyAlbumName]);
    NSData *number = tags[AVMetadataIdentifieriTunesMetadataTrackNumber].dataValue;
    if (number.length >= 4 && ((const uint8_t *)number.bytes)[3]) _track = @(((const uint8_t *)number.bytes)[3]).stringValue;
    else _track = [tag(@[AVMetadataIdentifierID3MetadataTrackNumber]) componentsSeparatedByString:@"/"].firstObject;
    NSString *year = tag(@[AVMetadataIdentifierID3MetadataRecordingTime, AVMetadataIdentifierID3MetadataYear, AVMetadataIdentifieriTunesMetadataReleaseDate, AVMetadataCommonKeyCreationDate]);
    NSString *genre = tag(@[AVMetadataIdentifieriTunesMetadataUserGenre, AVMetadataIdentifierID3MetadataContentType, AVMetadataCommonKeyType]);
    if ([genre hasPrefix:@"("] && [genre containsString:@")"] && ![genre hasSuffix:@")"]) genre = [genre substringFromIndex:[genre rangeOfString:@")"].location + 1];
    NSData *cover = tags[AVMetadataCommonKeyArtwork].dataValue;
    if (cover.length && cover.length <= 10 << 20) _cover = cover;
    BOOL lossless = [@[@"FLAC", @"ALAC", @"PCM"] containsObject:tone ?: @""];
    NSString *hertz = stream && stream->mSampleRate > 0 ? [Tidy(stream->mSampleRate / 1000, 1) stringByAppendingString:@" kHz"] : nil;
    NSString *quality = !tone ? item->extension : lossless ? (hertz ? [NSString stringWithFormat:@"%@, %@", tone, hertz] : tone) : sound.estimatedDataRate > 0 ? [NSString stringWithFormat:@"%@, %@", tone, Rate(sound.estimatedDataRate)] : tone;
    [self say:_artist && _title ? [NSString stringWithFormat:@"%@ – %@", _artist, _title] : _title ?: _artist];
    [self say:clock];
    [self say:quality];
    [self say:item.sizeText];
    [self row:L(@"Title") is:_title];
    [self row:L(@"Artist") is:_artist];
    [self row:L(@"Album") is:album];
    [self row:L(@"Year") is:year.length >= 4 ? [year substringToIndex:4] : year];
    [self row:L(@"Track number") is:_track];
    [self row:L(@"Genre") is:genre];
    [self row:L(@"Duration") is:clock];
    [self row:L(@"Quality") is:quality];
    if (!lossless) [self row:L(@"Sampling rate") is:hertz];
}

+ (double)secondsOf:(NSString *)path {
    if ([MGMovie reads:path]) return 0;
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:[NSURL fileURLWithPath:path] options:nil];
    if (!Load(asset, @[@"duration"])) return 0;
    double s = CMTimeGetSeconds(asset.duration);
    return isfinite(s) ? s : 0;
}
@end
