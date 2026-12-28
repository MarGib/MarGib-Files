#import "MGSubtitles.h"
#import "MGItem.h"

@implementation MGCue
@end

@implementation MGSubtitles

/// "1:02:03,5" or "02:03.5" in seconds.
static double Seconds(NSString *t) {
    double total = 0;
    t = [[t stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] componentsSeparatedByString:@" "].firstObject;
    for (NSString *part in [[t stringByReplacingOccurrencesOfString:@"," withString:@"."] componentsSeparatedByString:@":"]) total = total * 60 + part.doubleValue;
    return total;
}

static NSString *Plain(NSString *text) {
    text = [text stringByReplacingOccurrencesOfString:@"<[^>]*>|\\{[^}]*\\}" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

+ (MGCue *)cue:(NSString *)text from:(double)from to:(double)to {
    text = [[text stringByReplacingOccurrencesOfString:@"\\N" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
    text = Plain([text ?: @"" stringByReplacingOccurrencesOfString:@"\\h" withString:@" "]);
    if (!text.length) return nil;
    MGCue *c = [MGCue new];
    c->from = from;
    c->to = to;
    c->text = text;
    return c;
}

+ (NSArray<MGCue *> *)read:(NSString *)text fps:(double)fps {
    NSMutableArray<MGCue *> *cues = [NSMutableArray array];
    void (^add)(double, double, NSString *) = ^(double from, double to, NSString *body) {
        body = Plain(body);
        if (!body.length) return;
        MGCue *c = [MGCue new];
        c->from = from;
        c->to = to;
        c->text = body;
        [cues addObject:c];
    };
    if (fps < 1) fps = 23.976;
    text = [text stringByReplacingOccurrencesOfString:@"\uFEFF" withString:@""];
    text = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSArray<NSString *> *lines = [text componentsSeparatedByString:@"\n"];
    static NSRegularExpression *frames, *tenths, *clock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        frames = [NSRegularExpression regularExpressionWithPattern:@"^\\{(\\d+)\\}\\{(\\d*)\\}(.*)$" options:0 error:nil];
        tenths = [NSRegularExpression regularExpressionWithPattern:@"^\\[(\\d+)\\]\\[(\\d*)\\](.*)$" options:0 error:nil];
        clock = [NSRegularExpression regularExpressionWithPattern:@"^(\\d{1,2}:\\d{2}:\\d{2})[:=](.*)$" options:0 error:nil];
    });
    const double open = -1;   // ends with the next one
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = lines[i];
        if (!line.length) continue;
        NSRange arrow = [line rangeOfString:@"-->"];
        if (arrow.length) {
            // Text goes on to an empty line. Files without one are cut before the next time, whose number is dropped.
            NSUInteger end = i + 1;
            while (end < lines.count && [lines[end] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length && ![lines[end] containsString:@"-->"]) end++;
            NSUInteger last = end;
            if (end < lines.count && [lines[end] containsString:@"-->"] && last > i + 1) last--;
            add(Seconds([line substringToIndex:arrow.location]), Seconds([line substringFromIndex:NSMaxRange(arrow)]), [[lines subarrayWithRange:NSMakeRange(i + 1, last - i - 1)] componentsJoinedByString:@"\n"]);
            i = end - 1;
            continue;
        }
        if ([line hasPrefix:@"Dialogue:"]) {   // ASS: layer, from, to, style, name, three margins, effect, text with commas
            NSArray<NSString *> *parts = [line componentsSeparatedByString:@","];
            if (parts.count < 10) continue;
            NSString *body = [[parts subarrayWithRange:NSMakeRange(9, parts.count - 9)] componentsJoinedByString:@","];
            body = [[body stringByReplacingOccurrencesOfString:@"\\N" withString:@"\n"] stringByReplacingOccurrencesOfString:@"\\n" withString:@"\n"];
            add(Seconds(parts[1]), Seconds(parts[2]), [body stringByReplacingOccurrencesOfString:@"\\h" withString:@" "]);
            continue;
        }
        NSRange all = NSMakeRange(0, line.length);
        __block NSTextCheckingResult *m;
        NSString *(^group)(NSUInteger) = ^(NSUInteger g) { return [line substringWithRange:[m rangeAtIndex:g]]; };
        NSString *(^body)(NSString *) = ^(NSString *s) {   // | is a new line, / before a line means italics
            NSMutableArray *rows = [NSMutableArray array];
            for (NSString *row in [s componentsSeparatedByString:@"|"]) [rows addObject:[row hasPrefix:@"/"] ? [row substringFromIndex:1] : row];
            return [rows componentsJoinedByString:@"\n"];
        };
        if ((m = [frames firstMatchInString:line options:0 range:all])) {
            double from = group(1).doubleValue, to = group(2).doubleValue;
            if (from <= 1 && to <= 1 && group(3).doubleValue > 1) { fps = group(3).doubleValue; continue; }
            add(from / fps, group(2).length ? to / fps : open, body(group(3)));
        } else if ((m = [tenths firstMatchInString:line options:0 range:all]))
            add(group(1).doubleValue / 10, group(2).length ? group(2).doubleValue / 10 : open, body(group(3)));
        else if ((m = [clock firstMatchInString:line options:0 range:all]))
            add(Seconds(group(1)), open, body(group(2)));
    }
    [cues sortWithOptions:NSSortStable usingComparator:^(MGCue *a, MGCue *b) { return a->from < b->from ? NSOrderedAscending : a->from > b->from ? NSOrderedDescending : NSOrderedSame; }];
    for (NSUInteger i = 0; i < cues.count; i++)
        if (cues[i]->to <= cues[i]->from) cues[i]->to = MIN(cues[i]->from + 5, i + 1 < cues.count ? cues[i + 1]->from : INFINITY);
    return cues;
}

+ (NSString *)textIn:(NSArray<MGCue *> *)cues at:(double)time {
    // The first one that starts later; those that matter are right before it.
    NSUInteger low = 0, high = cues.count;
    while (low < high) {
        NSUInteger middle = (low + high) / 2;
        if (cues[middle]->from <= time) low = middle + 1; else high = middle;
    }
    NSString *text = nil;
    for (NSUInteger i = low, n = 0; i-- > 0 && n < 8; n++) if (time < cues[i]->to) text = text ? [NSString stringWithFormat:@"%@\n%@", cues[i]->text, text] : cues[i]->text;
    return text;
}

/// "s02e05" from "Show.S02E05.1080p" or "Show 2x05", nil when there is none.
static NSString *Episode(NSString *name) {
    static NSRegularExpression *pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ pattern = [NSRegularExpression regularExpressionWithPattern:@"(?:s(\\d{1,2})[ ._-]?e(\\d{1,3}))|(?:\\b(\\d{1,2})x(\\d{2,3})\\b)" options:NSRegularExpressionCaseInsensitive error:nil]; });
    NSTextCheckingResult *m = [pattern firstMatchInString:name options:0 range:NSMakeRange(0, name.length)];
    if (!m) return nil;
    NSUInteger g = [m rangeAtIndex:1].length ? 1 : 3;
    return [NSString stringWithFormat:@"%d-%d", [name substringWithRange:[m rangeAtIndex:g]].intValue, [name substringWithRange:[m rangeAtIndex:g + 1]].intValue];
}

+ (NSArray<NSString *> *)filesFor:(NSString *)video sure:(NSUInteger *)sure {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *folder = video.stringByDeletingLastPathComponent, *stem = video.lastPathComponent.stringByDeletingPathExtension.lowercaseString, *episode = Episode(stem);
    NSSet *types = [NSSet setWithObjects:@"srt", @"vtt", @"ass", @"ssa", @"sub", @"txt", nil], *places = [NSSet setWithObjects:@"subs", @"subtitles", @"napisy", @"sub", nil];
    NSMutableArray<NSString *> *files = [NSMutableArray array];
    NSUInteger videos = 0;
    for (NSString *name in [fm contentsOfDirectoryAtPath:folder error:nil]) {
        if ([name hasPrefix:@"."]) continue;
        NSString *path = [folder stringByAppendingPathComponent:name];
        if ([types containsObject:name.pathExtension.lowercaseString]) [files addObject:path];
        else if ([places containsObject:name.lowercaseString])
            for (NSString *inside in [fm contentsOfDirectoryAtPath:path error:nil]) if (![inside hasPrefix:@"."] && [types containsObject:inside.pathExtension.lowercaseString]) [files addObject:[path stringByAppendingPathComponent:inside]];
        videos += [MGItem itemWithName:name directory:folder folder:NO]->kind == MGKindVideo;
    }
    NSString *language = [NSLocale.preferredLanguages.firstObject componentsSeparatedByString:@"-"].firstObject.lowercaseString ?: @"en";
    NSUInteger (^rank)(NSString *) = ^NSUInteger(NSString *path) {
        NSString *name = path.lastPathComponent.stringByDeletingPathExtension.lowercaseString;
        if ([name isEqualToString:stem]) return 0;
        if (name.length > stem.length && [name hasPrefix:stem] && ![NSCharacterSet.alphanumericCharacterSet characterIsMember:[name characterAtIndex:stem.length]]) {
            NSArray *words = [[name substringFromIndex:stem.length] componentsSeparatedByCharactersInSet:NSCharacterSet.alphanumericCharacterSet.invertedSet];
            BOOL sequel = words.count > 1 && [words[1] intValue] > 0;   // "Film 2.srt" is not for "Film.mkv"
            return sequel ? 4 : [words containsObject:language] ? 1 : 2;
        }
        if (episode && [Episode(name) isEqualToString:episode]) return 3;
        // A plain text is only taken when its name says that it belongs to the video.
        return [path.pathExtension.lowercaseString isEqualToString:@"txt"] ? NSNotFound : 4;
    };
    NSMutableDictionary<NSString *, NSNumber *> *ranks = [NSMutableDictionary dictionary];
    for (NSString *f in files) ranks[f] = @(rank(f));
    [files filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *f, NSDictionary *b) { return ranks[f].unsignedIntegerValue != NSNotFound; }]];
    [files sortUsingComparator:^(NSString *a, NSString *b) {
        NSComparisonResult r = [ranks[a] compare:ranks[b]];
        return r ?: [a localizedStandardCompare:b];
    }];
    NSUInteger certain = 0;
    for (NSString *f in files) certain += ranks[f].unsignedIntegerValue < 4;
    if (!certain && files.count && videos == 1) certain = files.count;   // a film in a folder of its own
    if (sure) *sure = certain;
    return files;
}
@end
