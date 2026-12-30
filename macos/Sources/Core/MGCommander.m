#import "MGCommander.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import <fcntl.h>
#import <sys/stat.h>

@implementation MGBrought @end

@implementation MGCommander
enum { MostEntries = 5000 };

static NSString *Paged(NSData *data, int page) {
    NSStringEncoding e = CFStringConvertEncodingToNSStringEncoding(CFStringConvertWindowsCodepageToEncoding(page));
    NSString *s = [[NSString alloc] initWithData:data encoding:e];
    if (s) return s;
    // A few bytes have no letter there. They cost only themselves.
    NSMutableString *out = [NSMutableString string];
    const uint8_t *b = data.bytes;
    for (NSUInteger i = 0; i < data.length;) {
        NSString *one;
        NSUInteger n = 1;
        for (; n <= 2 && i + n <= data.length && !one; n++) one = [[NSString alloc] initWithBytes:b + i length:n encoding:e];
        [out appendString:one ?: @"\ufffd"];
        i += one ? n - 1 : 1;
    }
    return out;
}

+ (NSString *)textOf:(NSData *)data page:(int)page {
    const uint8_t *b = data.bytes;
    if (data.length >= 2 && ((b[0] == 0xff && b[1] == 0xfe) || (b[0] == 0xfe && b[1] == 0xff))) return [[NSString alloc] initWithData:data encoding:NSUTF16StringEncoding] ?: @"";
    NSData *mark = [NSData dataWithBytes:"\xef\xbb\xbf" length:3];
    if (data.length >= 3 && !memcmp(b, mark.bytes, 3)) {
        NSString *s = [[NSString alloc] initWithData:[data subdataWithRange:NSMakeRange(3, data.length - 3)] encoding:NSUTF8StringEncoding];
        if (s) return s;
    }
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger at = 0; at <= data.length;) {
        const uint8_t *nl = at < data.length ? memchr(b + at, '\n', data.length - at) : NULL;
        NSUInteger end = nl ? (NSUInteger)(nl - b) : data.length, stop = end > at && nl && b[end - 1] == '\r' ? end - 1 : end;
        const uint8_t *eq = stop > at ? memchr(b + at, '=', stop - at) : NULL;
        NSUInteger value = eq ? (NSUInteger)(eq - b) + 1 : stop;
        [out appendString:Paged([data subdataWithRange:NSMakeRange(at, value - at)], page)];
        NSData *rest = [data subdataWithRange:NSMakeRange(value, stop - value)];
        if (rest.length >= 3 && !memcmp(rest.bytes, mark.bytes, 3)) {
            rest = [rest subdataWithRange:NSMakeRange(3, rest.length - 3)];
            [out appendString:[[NSString alloc] initWithData:rest encoding:NSUTF8StringEncoding] ?: Paged(rest, page)];
        } else [out appendString:Paged(rest, page)];
        if (!nl) break;
        [out appendString:@"\n"];
        at = end + 1;
    }
    return out;
}

+ (int)pageOf:(NSString *)language {
    NSNumber *page = @{ @"pl": @1250, @"cs": @1250, @"uk": @1251, @"ja": @932, @"zh-Hans": @936, @"ko": @949 }[language];
    return page ? page.intValue : 1252;
}

static NSString *Trim(NSString *s) { return [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]; }

static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *Sections(NSString *text) {
    NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSString *> *> *all = [NSMutableDictionary dictionary];
    __block NSMutableDictionary<NSString *, NSString *> *now;
    [text enumerateLinesUsingBlock:^(NSString *line, BOOL *stop) {
        line = Trim(line);
        if (line.length > 1 && [line hasPrefix:@"["] && [line hasSuffix:@"]"]) {
            NSString *name = [line substringWithRange:NSMakeRange(1, line.length - 2)].lowercaseString;
            now = all[name] ?: (all[name] = [NSMutableDictionary dictionary]);
            return;
        }
        NSUInteger at = [line rangeOfString:@"="].location;
        if (!now || at == NSNotFound || [line hasPrefix:@";"]) return;
        NSString *key = Trim([line substringToIndex:at]).lowercaseString;
        if ([key isEqualToString:@"password"]) return;
        if (!now[key]) now[key] = Trim([line substringFromIndex:at + 1]);
    }];
    return all;
}

/// The numbers after `prefix`, in their order; there can be holes.
static NSArray<NSNumber *> *Numbers(NSDictionary<NSString *, NSString *> *section, NSString *prefix) {
    NSMutableArray<NSNumber *> *all = [NSMutableArray array];
    NSCharacterSet *other = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    for (NSString *key in section) {
        NSString *n = !prefix.length || [key hasPrefix:prefix] ? [key substringFromIndex:prefix.length] : @"";
        if (n.length && n.length < 10 && [n rangeOfCharacterFromSet:other].location == NSNotFound) [all addObject:@(n.integerValue)];
    }
    [all sortUsingSelector:@selector(compare:)];
    return all.count > MostEntries ? [all subarrayWithRange:NSMakeRange(0, MostEntries)] : all;
}
static NSString *Numbered(NSDictionary<NSString *, NSString *> *section, NSString *prefix, NSNumber *n) { return section[[prefix stringByAppendingString:n.stringValue]]; }

/// "&Clients" is the name "Clients" with the letter C; "&&" is an ampersand.
static NSString *Title(NSString *raw, NSString **letter) {
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < raw.length; i++) {
        unichar c = [raw characterAtIndex:i];
        if (c == '&' && i + 1 < raw.length) {
            NSRange whole = [raw rangeOfComposedCharacterSequenceAtIndex:++i];
            c = [raw characterAtIndex:i];
            if (c != '&' && letter && !(*letter).length) *letter = [raw substringWithRange:whole].uppercaseString;
        }
        [out appendFormat:@"%C", c];
    }
    return out;
}

static BOOL IsWindowsPath(NSString *p) {
    if (p.length < 3) return NO;
    unichar a = [p characterAtIndex:0], b = [p characterAtIndex:1], c = [p characterAtIndex:2];
    return (((a >= 'A' && a <= 'Z') || (a >= 'a' && a <= 'z')) && b == ':' && c == '\\') || (a == '\\' && b == '\\' && c != '\\');
}

+ (NSArray<MGBrought *> *)foldersIn:(NSString *)text environment:(NSDictionary<NSString *, NSString *> *)environment skipped:(NSArray<NSString *> **)skipped redirect:(NSString **)redirect {
    NSDictionary<NSString *, NSString *> *menu = Sections(text)[@"dirmenu"];
    if (menu[@"redirectsection"]) { if (redirect) *redirect = menu[@"redirectsection"]; return @[]; }
    NSMutableDictionary *known = [NSMutableDictionary dictionary];
    for (NSString *k in environment) known[k.lowercaseString] = environment[k];
    NSMutableArray<MGBrought *> *taken = [NSMutableArray array];
    NSMutableArray<NSString *> *others = [NSMutableArray array], *above = [NSMutableArray array];
    NSMutableSet<NSString *> *letters = [NSMutableSet set];
    NSRegularExpression *variable = [NSRegularExpression regularExpressionWithPattern:@"%([^%]+)%" options:0 error:nil];
    for (NSNumber *n in Numbers(menu, @"menu")) {
        NSString *raw = Numbered(menu, @"menu", n), *letter = @"";
        if ([raw isEqualToString:@"-"]) continue;
        if ([raw hasPrefix:@"--"]) { [above removeLastObject]; continue; }
        if ([raw hasPrefix:@"-"]) { [above addObject:Title([raw substringFromIndex:1], NULL)]; continue; }
        NSString *name = Title(raw, &letter), *command = Numbered(menu, @"cmd", n) ?: @"", *path = @"";
        if (command.length > 3 && [[command substringToIndex:2].lowercaseString isEqualToString:@"cd"] && [NSCharacterSet.whitespaceCharacterSet characterIsMember:[command characterAtIndex:2]])
            path = [Trim([command substringFromIndex:3]) stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\""]];
        for (NSTextCheckingResult *m in [variable matchesInString:path options:0 range:NSMakeRange(0, path.length)].reverseObjectEnumerator) {
            NSString *value = known[[path substringWithRange:[m rangeAtIndex:1]].lowercaseString];
            if (value) path = [path stringByReplacingCharactersInRange:m.range withString:value];
        }
        if (!IsWindowsPath(path)) { [others addObject:name]; continue; }
        while (path.length > 3 && [path hasSuffix:@"\\"]) path = [path substringToIndex:path.length - 1];
        if (above.count || [letters containsObject:letter]) letter = @"";
        if (letter.length) [letters addObject:letter];
        MGBrought *b = [MGBrought new];
        b.name = [[above arrayByAddingObject:name] componentsJoinedByString:@" › "];
        b.path = path;
        b.letter = letter;
        [taken addObject:b];
    }
    if (skipped) *skipped = others;
    return taken;
}

+ (NSArray<MGBrought *> *)serversIn:(NSString *)text redirect:(NSString **)redirect {
    NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *sections = Sections(text);
    NSDictionary<NSString *, NSString *> *connections = sections[@"connections"];
    if (connections[@"redirectsection"]) { if (redirect) *redirect = connections[@"redirectsection"]; return @[]; }
    NSMutableArray<MGBrought *> *taken = [NSMutableArray array];
    for (NSNumber *n in Numbers(connections, @"")) {
        NSString *name = Numbered(connections, @"", n), *protocol = @"ftp";
        NSDictionary<NSString *, NSString *> *site = sections[name.lowercaseString];
        NSString *host = site[@"host"];
        if (!host.length) continue;
        for (NSString *p in @[@"ftp", @"ftps", @"ftpes", @"sftp"]) {
            if (![host.lowercaseString hasPrefix:[p stringByAppendingString:@"://"]]) continue;
            protocol = [p isEqualToString:@"ftpes"] ? @"ftps" : p;
            host = [host substringFromIndex:p.length + 3];
            break;
        }
        NSUInteger slash = [host rangeOfString:@"/"].location;
        NSString *inside = slash == NSNotFound ? @"" : [host substringFromIndex:slash];
        if (slash != NSNotFound) host = [host substringToIndex:slash];
        int port = [protocol isEqualToString:@"sftp"] ? 22 : 21;
        NSUInteger colon = [host rangeOfString:@":" options:NSBackwardsSearch].location;
        if (colon != NSNotFound && ([[host substringToIndex:colon] hasSuffix:@"]"] || [host rangeOfString:@":"].location == colon)) {
            NSString *digits = [host substringFromIndex:colon + 1];
            if (digits.length && [digits rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].location == NSNotFound) {
                if (digits.length < 6 && digits.intValue > 0 && digits.intValue < 65536) port = digits.intValue;
                host = [host substringToIndex:colon];
            }
        }
        if (!host.length) continue;
        MGBrought *b = [MGBrought new];
        b.name = name;
        b.protocol = protocol;
        b.host = host;
        b.port = port;
        b.user = [site[@"anonymous"] isEqualToString:@"1"] ? @"anonymous" : site[@"username"] ?: @"";
        b.path = site[@"directory"].length ? site[@"directory"] : inside;
        b.passive = ![site[@"pasvmode"] isEqualToString:@"0"];
        [taken addObject:b];
    }
    return taken;
}
@end

@implementation MGCommanderFile
enum { MostBytes = 4 << 20, MostSteps = 3 };

/// Never more than there can be in such a file, and never from anything that is no file.
static NSData *Small(NSString *path, NSError **error) {
    int file = open(path.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
    struct stat st;
    if (file < 0 || fstat(file, &st)) { if (error) *error = MGPosixError(errno, path); if (file >= 0) close(file); return nil; }
    NSMutableData *data = [NSMutableData dataWithLength:S_ISREG(st.st_mode) && st.st_size <= MostBytes ? (NSUInteger)st.st_size : 0];
    ssize_t got = data.length ? pread(file, data.mutableBytes, data.length, 0) : 0;
    if (got < 0 && error) *error = MGPosixError(errno, path);
    close(file);
    if (got < 0) return nil;
    data.length = got;
    return data;
}

+ (instancetype)read:(NSString *)path page:(int)page error:(NSError **)error {
    NSData *first = Small(path, error);
    if (!first) return nil;
    NSString *folder = path.stringByDeletingLastPathComponent;
    NSMutableDictionary<NSString *, NSString *> *beside = [NSMutableDictionary dictionary];
    for (NSString *n in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil]) beside[n.lowercaseString] = n;
    NSString *(^text)(NSString *) = ^NSString *(NSString *name) {
        NSString *real = beside[name.lowercaseString];
        NSData *data = real ? Small([folder stringByAppendingPathComponent:real], NULL) : nil;
        return data ? [MGCommander textOf:data page:page] : nil;
    };
    NSString *chosen = [MGCommander textOf:first page:page];
    MGCommanderFile *f = [self new];
    // The chosen file counts first, then the one that has it by custom.
    NSArray<MGBrought *> *(^look)(NSString *, NSArray<MGBrought *> *(^)(NSString *, NSString **)) = ^NSArray<MGBrought *> *(NSString *usual, NSArray<MGBrought *> *(^parse)(NSString *, NSString **)) {
        for (NSString *start in @[chosen, text(usual) ?: @""]) {
            NSString *now = start, *other;
            for (int i = 0; i <= MostSteps; i++) {
                other = nil;
                NSArray *found = parse(now, &other);
                if (found.count) return found;
                if (!other) break;
                other = [other componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\\/"]].lastObject;
                now = text(other);
                if (!now) { f->_missing = other; break; }
            }
        }
        return @[];
    };
    f->_folders = look(@"wincmd.ini", ^(NSString *t, NSString **other) {
        NSArray *skipped;
        NSArray *found = [MGCommander foldersIn:t environment:@{} skipped:&skipped redirect:other];
        if (skipped.count) f->_skipped = skipped;
        return found;
    });
    f->_servers = look(@"wcx_ftp.ini", ^(NSString *t, NSString **other) { return [MGCommander serversIn:t redirect:other]; });
    if (!f->_skipped) f->_skipped = @[];
    return f;
}
@end
