#import "NCRemote.h"
#import "NCFileOps.h"
#import "NCLocalization.h"
#import "NCProcess.h"
#import "NCTools.h"

static NSString *const SitesKey = @"sites";

@implementation NCSite

- (BOOL)isSFTP { return [self.protocol isEqualToString:@"SFTP"]; }

+ (NSArray<NCSite *> *)saved {
    NSMutableArray *sites = [NSMutableArray array];
    for (NSDictionary *d in [NSUserDefaults.standardUserDefaults arrayForKey:SitesKey]) {
        NCSite *s = [NCSite new];
        [s setValuesForKeysWithDictionary:[d dictionaryWithValuesForKeys:@[@"name", @"protocol", @"host", @"user", @"path", @"port"]]];
        [sites addObject:s];
    }
    return sites;
}

+ (void)setSaved:(NSArray<NCSite *> *)sites {
    NSMutableArray *rows = [NSMutableArray array];
    for (NCSite *s in sites) [rows addObject:[s dictionaryWithValuesForKeys:@[@"name", @"protocol", @"host", @"user", @"path", @"port"]]];
    [NSUserDefaults.standardUserDefaults setObject:rows forKey:SitesKey];
}
@end

@implementation NCRemote

/// The settings go to curl through standard input: on the command line any user of the Mac could read the password.
+ (NCProcess *)curl:(NCSite *)site path:(NSString *)path extra:(NSDictionary<NSString *, NSString *> *)extra {
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:
                         [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/"]];
    NSMutableDictionary *options = [@{
        @"url": [NSString stringWithFormat:@"ftp://%@:%ld%@", site.host, (long)site.port, encoded],
        @"user": [NSString stringWithFormat:@"%@:%@", site.user ?: @"", site.password ?: @""],
        @"connect-timeout": @"10",
        @"proto": @"=ftp,ftps",
    } mutableCopy];
    [options addEntriesFromDictionary:extra ?: @{}];
    NSMutableString *config = [NSMutableString stringWithString:@"silent\nshow-error\ngloboff\n"];
    if ([site.protocol isEqualToString:@"FTPS"]) [config appendString:@"ssl-reqd\n"];
    for (NSString *key in options) {
        NSString *value = [[options[key] stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
        value = [[value componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@""];
        [config appendFormat:@"%@ = \"%@\"\n", key, value];
    }
    return [NCProcess run:@"/usr/bin/curl" arguments:@[@"-q", @"-K", @"-"] folder:nil input:[config dataUsingEncoding:NSUTF8StringEncoding]];
}

+ (NSError *)errorOf:(NCProcess *)p {
    if (!p.status) return nil;
    return NCError(p.errorText.length ? p.errorText : [NSString stringWithFormat:@"curl: %d", p.status]);
}

+ (NSMutableArray<NCItem *> *)list:(NSString *)path on:(NCSite *)site error:(NSError **)error {
    NSMutableArray *items = [NSMutableArray array];
    if (path.length > 1) [items addObject:[NCItem parentItemForDirectory:path remote:YES]];
    NCProcess *p = [self curl:site path:[path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"] extra:nil];
    NSError *failure = [self errorOf:p];
    if (failure) { if (error) *error = failure; return items; }
    for (NSString *line in [[NCTools textFromData:p.output encoding:NULL] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NCItem *it = [self itemFromLine:line folder:path];
        if (it) [items addObject:it];
    }
    return items;
}

/// "Dec 12 10:00" (this past year), "Dec 12 2024" or "12-24-24 10:00AM".
static time_t ParseDate(NSString *text, BOOL windows) {
    struct tm tm = { .tm_isdst = -1 };
    time_t now = time(NULL);
    if (windows) return strptime(text.UTF8String, "%m-%d-%y %I:%M%p", &tm) || strptime(text.UTF8String, "%m-%d-%Y %H:%M", &tm) ? mktime(&tm) : 0;
    if (![text containsString:@":"]) return strptime(text.UTF8String, "%b %d %Y", &tm) ? mktime(&tm) : 0;
    struct tm today;
    localtime_r(&now, &today);
    if (!strptime(text.UTF8String, "%b %d %H:%M", &tm)) return 0;
    tm.tm_year = today.tm_year;
    tm.tm_isdst = -1;
    time_t t = mktime(&tm);
    if (t > now + 86400) { tm.tm_year--; tm.tm_isdst = -1; t = mktime(&tm); }
    return t;
}

+ (NCItem *)itemFromLine:(NSString *)line folder:(NSString *)folder {
    static NSRegularExpression *unix, *dos;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        unix = [NSRegularExpression regularExpressionWithPattern:@"^([dl-])\\S{9}\\S*\\s+\\d+\\s+\\S+\\s+\\S+\\s+(\\d+)\\s+(\\w{3}\\s+\\d+\\s+[\\d:]+) (.+)$" options:0 error:nil];
        dos = [NSRegularExpression regularExpressionWithPattern:@"^(\\d+-\\d+-\\d+\\s+\\d+:\\d+(?:[AP]M)?)\\s+(<DIR>|\\d+)\\s+(.+)$" options:0 error:nil];
    });
    NSRange all = NSMakeRange(0, line.length);
    NSTextCheckingResult *m = [unix firstMatchInString:line options:0 range:all];
    BOOL windows = !m;
    if (!m) m = [dos firstMatchInString:line options:0 range:all];
    if (!m) return nil;
    NSString *(^group)(NSUInteger) = ^(NSUInteger i) { return [line substringWithRange:[m rangeAtIndex:i]]; };
    NSString *type = windows ? group(2) : group(1), *name = windows ? group(3) : group(4);
    BOOL link = [type isEqualToString:@"l"];
    if (link) name = [name componentsSeparatedByString:@" -> "].firstObject;
    // A server must not be able to choose where a download lands.
    if ([NCFileOps validateName:name]) return nil;
    NCItem *it = [NCItem itemWithName:name directory:folder folder:[type isEqualToString:@"d"] || [type isEqualToString:@"<DIR>"]];
    it->isRemote = YES;
    it->isPackage = NO;
    if (it->isFolder) it->kind = NCKindRemoteFolder;
    else { it->size = group(2).longLongValue; it->sizeKnown = YES; }
    if (link) it->attributes |= NCAttrLink;
    it->modified = ParseDate(windows ? group(1) : group(3), windows);
    [it prepareSortKey];
    return it;
}

+ (BOOL)download:(NSString *)remote from:(NCSite *)site to:(NSString *)local error:(NSError **)error {
    NSString *temp = [local.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".nc-" stringByAppendingString:NSUUID.UUID.UUIDString]];
    NSError *failure = [self errorOf:[self curl:site path:remote extra:@{ @"output": temp }]];
    if (!failure && ![NCFileOps exists:temp]) [NCFileOps createEmptyFile:temp error:&failure];   // curl skips empty files
    if (!failure) [NCFileOps rename:temp to:local error:&failure];
    if (failure) unlink(temp.fileSystemRepresentation);
    if (error) *error = failure;
    return !failure;
}

+ (BOOL)upload:(NSString *)local to:(NSString *)folder on:(NCSite *)site error:(NSError **)error {
    NSString *target = [folder stringByAppendingPathComponent:local.lastPathComponent];
    NSError *failure = [self errorOf:[self curl:site path:target extra:@{ @"upload-file": local }]];
    if (error) *error = failure;
    return !failure;
}

+ (BOOL)openSFTP:(NCSite *)site {
    NSString *address = site.user.length ? [NSString stringWithFormat:@"%@@%@:%@", site.user, site.host, site.path] : [NSString stringWithFormat:@"%@:%@", site.host, site.path];
    return [NCProcess runInTerminal:[NSString stringWithFormat:@"/usr/bin/sftp -P %ld -- %@", (long)site.port, [NCProcess quote:address]] folder:NSHomeDirectory()];
}
@end
