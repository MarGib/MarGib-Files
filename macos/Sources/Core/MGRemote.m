#import "MGRemote.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGServer.h"
#import "MGTools.h"
#import "MGTransfer.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#import <sys/stat.h>

static NSString *const SitesKey = @"sites";

@implementation MGSite

- (BOOL)isSFTP { return [self.protocol isEqualToString:@"SFTP"]; }

+ (NSArray<MGSite *> *)saved {
    NSMutableArray *sites = [NSMutableArray array];
    for (NSDictionary *d in [NSUserDefaults.standardUserDefaults arrayForKey:SitesKey]) {
        MGSite *s = [MGSite new];
        [s setValuesForKeysWithDictionary:[d dictionaryWithValuesForKeys:@[@"name", @"protocol", @"host", @"user", @"path", @"port"]]];
        s.remembers = [d[@"remembers"] boolValue];
        [sites addObject:s];
    }
    return sites;
}

+ (void)setSaved:(NSArray<MGSite *> *)sites {
    NSMutableArray *rows = [NSMutableArray array];
    for (MGSite *s in sites) [rows addObject:[s dictionaryWithValuesForKeys:@[@"name", @"protocol", @"host", @"user", @"path", @"port", @"remembers"]]];
    [NSUserDefaults.standardUserDefaults setObject:rows forKey:SitesKey];
}

- (NSMutableDictionary *)keychainItem {
    return [@{ (id)kSecClass: (id)kSecClassInternetPassword, (id)kSecAttrServer: self.host ?: @"", (id)kSecAttrAccount: self.user ?: @"",
               (id)kSecAttrPort: @(self.port), (id)kSecAttrProtocol: (id)([self.protocol isEqualToString:@"FTPS"] ? kSecAttrProtocolFTPS : kSecAttrProtocolFTP) } mutableCopy];
}

- (BOOL)keepPassword:(NSError **)error {
    [self forgetPassword];   // a new entry belongs to this version of the application, so macOS does not ask about it
    NSMutableDictionary *item = self.keychainItem;
    item[(id)kSecValueData] = [self.password ?: @"" dataUsingEncoding:NSUTF8StringEncoding];
    item[(id)kSecAttrLabel] = [@"MarGib Files: " stringByAppendingString:self.host ?: @""];
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
    if (status && error) *error = MGError(CFBridgingRelease(SecCopyErrorMessageString(status, NULL)));
    return !status;
}

- (void)forgetPassword { SecItemDelete((__bridge CFDictionaryRef)self.keychainItem); }

- (NSString *)keptPassword {
    NSMutableDictionary *item = self.keychainItem;
    item[(id)kSecReturnData] = @YES;
    CFTypeRef data = NULL;
    if (SecItemCopyMatching((__bridge CFDictionaryRef)item, &data)) return nil;
    return [[NSString alloc] initWithData:CFBridgingRelease(data) encoding:NSUTF8StringEncoding];
}
@end

#pragma mark Certificates

static NSString *const KeysKey = @"certificates";   // of servers: "host:port" and the key in the words of curl

static NSString *PlaceOf(MGSite *site) { return [NSString stringWithFormat:@"%@:%ld", site.host.lowercaseString, (long)(site.port ?: 21)]; }
static NSString *AcceptedKey(MGSite *site) { return [NSUserDefaults.standardUserDefaults dictionaryForKey:KeysKey][PlaceOf(site)]; }

/// The bytes between two lines of a PEM text.
static NSData *Inside(NSString *text, NSString *what) {
    NSRange from = [text rangeOfString:[NSString stringWithFormat:@"-----BEGIN %@-----", what]], to = [text rangeOfString:[NSString stringWithFormat:@"-----END %@-----", what]];
    if (!from.length || !to.length || to.location < NSMaxRange(from)) return nil;
    return [[NSData alloc] initWithBase64EncodedString:[text substringWithRange:NSMakeRange(NSMaxRange(from), to.location - NSMaxRange(from))] options:NSDataBase64DecodingIgnoreUnknownCharacters];
}

static void Keep(NSString *place, NSString *key) {
    NSMutableDictionary *all = [[NSUserDefaults.standardUserDefaults dictionaryForKey:KeysKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    all[place] = key;
    [NSUserDefaults.standardUserDefaults setObject:all forKey:KeysKey];
}

static NSData *Sum(NSData *data) {
    NSMutableData *sum = [NSMutableData dataWithLength:CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, sum.mutableBytes);
    return sum;
}

@implementation MGCertificate { NSString *_place, *_key; }

+ (instancetype)of:(MGSite *)site cancelled:(BOOL (^)(void))cancelled {
    enum { Patience = 15 };
    NSString *host = [site.host stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"[]"]];
    BOOL number = [host containsString:@":"] || ![host rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789."].invertedSet].length;
    if (!host.length || [host hasPrefix:@"-"]) return nil;
    NSMutableArray *words = [@[@"s_client", @"-starttls", @"ftp", @"-connect", [NSString stringWithFormat:[host containsString:@":"] ? @"[%@]:%ld" : @"%@:%ld", host, (long)(site.port ?: 21)]] mutableCopy];
    if (!number) [words addObjectsFromArray:@[@"-servername", host]];   // some hosts have a certificate for each name
    NSDate *late = [NSDate dateWithTimeIntervalSinceNow:Patience];
    MGProcess *p = [MGProcess run:@"/usr/bin/openssl" arguments:words folder:nil input:NSData.data watch:^(NSTask *task) { if (late.timeIntervalSinceNow < 0 || (cancelled && cancelled())) [task terminate]; }];
    NSData *all = Inside([[NSString alloc] initWithData:p.output encoding:NSISOLatin1StringEncoding], @"CERTIFICATE");
    if (!all) return nil;
    p = [MGProcess run:@"/usr/bin/openssl" arguments:@[@"x509", @"-inform", @"DER", @"-noout", @"-pubkey", @"-enddate"] folder:nil input:all];
    NSString *said = [[NSString alloc] initWithData:p.output encoding:NSISOLatin1StringEncoding];
    NSData *key = Inside(said, @"PUBLIC KEY");
    if (!key) return nil;
    MGCertificate *c = [self new];
    c->_place = PlaceOf(site);
    c->_key = [@"sha256//" stringByAppendingString:[Sum(key) base64EncodedStringWithOptions:0]];
    NSMutableString *sum = [NSMutableString string];
    NSData *bytes = Sum(all);
    for (NSUInteger i = 0; i < bytes.length; i++) [sum appendFormat:i ? @":%02X" : @"%02X", ((const uint8_t *)bytes.bytes)[i]];
    c->_fingerprint = sum;
    SecCertificateRef one = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)all);
    if (one) { c->_name = CFBridgingRelease(SecCertificateCopySubjectSummary(one)); CFRelease(one); }
    // "notAfter=Dec 31 10:00:00 2026 GMT"
    NSRange end = [said rangeOfString:@"notAfter="];
    struct tm tm = {0};
    if (end.length && strptime([said substringFromIndex:NSMaxRange(end)].UTF8String, "%b %d %H:%M:%S %Y", &tm)) c->_end = [NSDate dateWithTimeIntervalSince1970:timegm(&tm)];
    return c;
}

- (BOOL)isAnother { NSString *key = [NSUserDefaults.standardUserDefaults dictionaryForKey:KeysKey][_place]; return key && ![key isEqualToString:_key]; }

+ (BOOL)isKnown:(MGSite *)site {
    NSString *key = AcceptedKey(site);
    if (!key) return NO;
    Keep(PlaceOf(site), nil);
    NSError *e = [MGRemote command:@[] on:site];
    if (!e || ([e.domain isEqualToString:MGSftpDomain] && e.code == MGSftpWrongLogin)) return YES;
    Keep(PlaceOf(site), key);
    return NO;
}

- (void)accept { Keep(_place, _key); }
@end

@implementation MGRemote

+ (NSString *)address:(NSString *)path on:(MGSite *)site {
    NSString *encoded = [path stringByAddingPercentEncodingWithAllowedCharacters:
                         [NSCharacterSet characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~/"]];
    return [NSString stringWithFormat:@"ftp://%@:%ld%@", site.host, (long)site.port, encoded];
}

static void AddOption(NSMutableString *config, NSString *key, NSString *value) {
    value = [[value stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"] stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    value = [[value componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] componentsJoinedByString:@""];
    [config appendFormat:@"%@ = \"%@\"\n", key, value];
}

/// What every call has in common.
+ (NSMutableString *)settingsFor:(MGSite *)site {
    NSMutableString *config = [NSMutableString stringWithString:@"silent\ngloboff\n"];
    if ([site.protocol isEqualToString:@"FTPS"]) {
        [config appendString:@"ssl-reqd\n"];
        // What the user has accepted counts in place of what macOS knows, and nothing but this key.
        NSString *key = AcceptedKey(site);
        if (key) { [config appendString:@"insecure\n"]; AddOption(config, @"pinnedpubkey", key); }
    }
    AddOption(config, @"user", [NSString stringWithFormat:@"%@:%@", site.user ?: @"", site.password ?: @""]);
    AddOption(config, @"connect-timeout", @"10");
    AddOption(config, @"proto", @"=ftp,ftps");
    if (MGJob.speedLimit > 0) AddOption(config, @"limit-rate", [NSString stringWithFormat:@"%.0f", MGJob.speedLimit]);
    return config;
}

+ (MGProcess *)run:(NSString *)config watch:(void (^)(NSTask *task))watch {
    return [MGProcess run:@"/usr/bin/curl" arguments:@[@"-q", @"-K", @"-"] folder:nil input:[config dataUsingEncoding:NSUTF8StringEncoding] watch:watch];
}

/// The settings go to curl through standard input: on the command line any user of the Mac could read the password.
+ (MGProcess *)curl:(MGSite *)site path:(NSString *)path extra:(NSDictionary<NSString *, NSString *> *)extra cancelled:(BOOL (^)(void))cancelled {
    return [self curl:site path:path extra:extra head:NO cancelled:cancelled];
}
+ (MGProcess *)curl:(MGSite *)site path:(NSString *)path extra:(NSDictionary<NSString *, NSString *> *)extra head:(BOOL)head cancelled:(BOOL (^)(void))cancelled {
    NSMutableString *config = [self settingsFor:site];
    if (head) [config appendString:@"head\n"];
    [config appendString:@"show-error\n"];
    AddOption(config, @"url", [self address:path on:site]);
    for (NSString *key in extra) AddOption(config, key, extra[key]);
    return [self run:config watch:!cancelled ? nil : ^(NSTask *task) { if (cancelled()) [task terminate]; }];
}

/// `code` is that of curl. Panels and copies ask only what it means.
static NSError *Problem(int code, NSString *text) {
    NSInteger meaning = code == 67 ? MGSftpWrongLogin : code == 5 || code == 6 || code == 7 || code == 28 ? MGSftpNoServer : code == 18 || code == 52 || code == 55 || code == 56 ? MGSftpLost : code == 51 || code == 60 || code == 90 ? MGSftpCertificate : 0;
    if (!meaning) return MGError(text);
    NSString *words = meaning == MGSftpWrongLogin ? L(@"The server did not accept the user name or the password.") : meaning == MGSftpLost ? L(@"The connection was interrupted.") : meaning == MGSftpCertificate ? L(@"The certificate of the server is not trusted.") : L(@"The server does not answer.");
    return [NSError errorWithDomain:MGSftpDomain code:meaning userInfo:@{ NSLocalizedDescriptionKey: words }];
}

+ (NSError *)errorOf:(MGProcess *)p { return p.status ? Problem(p.status, p.errorText.length ? p.errorText : [NSString stringWithFormat:@"curl: %d", p.status]) : nil; }

/// Runs commands on the server one after the other, until one is refused. Those with a "*" may fail.
+ (NSError *)command:(NSArray<NSString *> *)commands on:(MGSite *)site {
    NSMutableString *config = [self settingsFor:site];
    [config appendString:@"show-error\n"];
    AddOption(config, @"url", [self address:@"/" on:site]);
    AddOption(config, @"output", @"/dev/null");
    for (NSString *c in commands) AddOption(config, @"quote", c);
    return [self errorOf:[self run:config watch:nil]];
}
/// First where the user arrives, then for each @[folder, take]: its place, NSNull when there is no way in, @YES when `take` has already
/// deleted it. A list that ends early means that the server has.
+ (NSArray *)placesOf:(NSArray<NSArray *> *)folders on:(MGSite *)site {
    NSMutableString *config = [self settingsFor:site];
    [config appendString:@"verbose\n"];
    AddOption(config, @"url", [self address:@"/" on:site]);
    AddOption(config, @"output", @"/dev/null");
    AddOption(config, @"quote", @"*PWD");
    for (NSArray *f in folders) {
        if ([f[1] boolValue]) AddOption(config, @"quote", [@"*RMD " stringByAppendingString:f[0]]);
        AddOption(config, @"quote", [@"*CWD " stringByAppendingString:f[0]]);
        AddOption(config, @"quote", @"*PWD");
    }
    MGProcess *p = [self run:config watch:nil];
    // "> command" and "< answer", whose last line has a space after the number. curl asks PWD once by itself, after signing in.
    NSMutableArray *all = [NSMutableArray array];
    NSString *asked;
    BOOL inside = NO, gone = NO;
    int own = 0;
    for (NSString *line in [[MGTools textFromData:[p.errorText dataUsingEncoding:NSUTF8StringEncoding] encoding:NULL] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        if ([line hasPrefix:@"> "]) { asked = [line substringFromIndex:2]; continue; }
        if (!asked || line.length < 6 || ![line hasPrefix:@"< "] || [line characterAtIndex:5] != ' ') continue;
        int code = [line substringWithRange:NSMakeRange(2, 3)].intValue;
        if (code < 200) continue;
        BOOL good = code < 300;
        if ([asked hasPrefix:@"RMD "]) gone = good;
        else if ([asked hasPrefix:@"CWD "]) inside = good;
        else if ([asked isEqualToString:@"PWD"] && own++) {
            // 257 "/a ""quoted"" name" and more words
            NSRange from = [line rangeOfString:@"\""], to = [line rangeOfString:@"\"" options:NSBackwardsSearch];
            NSString *place = good && to.location > from.location && to.length ? [[line substringWithRange:NSMakeRange(NSMaxRange(from), to.location - NSMaxRange(from))] stringByReplacingOccurrencesOfString:@"\"\"" withString:@"\""] : nil;
            [all addObject:gone ? @YES : place && (inside || !all.count) ? place : NSNull.null];
            inside = gone = NO;
            if (all.count == folders.count + 1) break;
        }
        asked = nil;
    }
    return all;
}

/// For commands a path begins where the user arrives, as in addresses.
static NSString *There(NSString *folder, NSString *name) {
    NSString *path = [folder stringByAppendingPathComponent:name];
    return [path hasPrefix:@"/"] ? [path substringFromIndex:1] : path;
}

+ (NSArray<NSString *> *)linesOf:(NSString *)path on:(MGSite *)site cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    MGProcess *p = [self curl:site path:[path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"] extra:nil cancelled:cancelled];
    NSError *failure = cancelled && cancelled() ? [NSError errorWithDomain:MGSftpDomain code:MGSftpCancelled userInfo:nil] : [self errorOf:p];
    if (failure) { if (error) *error = failure; return nil; }
    return [[MGTools textFromData:p.output encoding:NULL] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];
}

+ (NSMutableArray<MGItem *> *)list:(NSString *)path on:(MGSite *)site cancelled:(BOOL (^)(void))cancelled error:(NSError **)error {
    NSArray<NSString *> *lines = [self linesOf:path on:site cancelled:cancelled error:error];
    if (!lines) return nil;
    NSMutableArray *items = [NSMutableArray array];
    for (NSString *line in lines) {
        MGItem *it = [self itemFromLine:line folder:path];
        if (it) [items addObject:it];
    }
    return items;
}

static NSMutableSet<NSString *> *exact, *vague;   // servers that know MLSD, and those that do not

+ (void)initialize { if (self == MGRemote.class) { exact = [NSMutableSet set]; vague = [NSMutableSet set]; } }
+ (BOOL)knowsSeconds:(MGSite *)site { @synchronized (exact) { return [exact containsObject:PlaceOf(site)]; } }

+ (NSArray *)lists:(NSArray<NSString *> *)paths on:(MGSite *)site cancelled:(BOOL (^)(void))cancelled {
    // Both kinds of list: only LIST tells links on some servers, and only MLSD has seconds and hidden files.
    NSString *place = PlaceOf(site), *desk = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    BOOL both;
    @synchronized (exact) { both = ![vague containsObject:place]; }
    [NSFileManager.defaultManager createDirectoryAtPath:desk withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions: @0700 } error:nil];
    NSMutableString *config = [NSMutableString string];
    NSUInteger ways = both ? 2 : 1;
    for (NSUInteger i = 0; i < paths.count * ways; i++) {
        if (i) [config appendString:@"next\n"];
        [config appendString:[self settingsFor:site]];
        AddOption(config, @"write-out", @"%{stderr}%{exitcode} %{errormsg}\\n");
        AddOption(config, @"speed-time", @"60");
        NSString *path = paths[i / ways];
        AddOption(config, @"url", [self address:[path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"] on:site]);
        AddOption(config, @"output", [desk stringByAppendingPathComponent:@(i).stringValue]);
        if (i % ways) AddOption(config, @"request", @"MLSD");
    }
    MGProcess *p = [self run:config watch:!cancelled ? nil : ^(NSTask *task) { if (cancelled()) [task terminate]; }];
    NSArray<NSString *> *answers = [p.errorText ?: @"" componentsSeparatedByString:@"\n"];
    NSArray<NSString *> *(^lines)(NSUInteger) = ^NSArray<NSString *> *(NSUInteger i) {
        NSData *data = [NSData dataWithContentsOfFile:[desk stringByAppendingPathComponent:@(i).stringValue]];
        return data.length ? [[MGTools textFromData:data encoding:NULL] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet] : @[];
    };
    int (^code)(NSUInteger) = ^int(NSUInteger i) { return i < answers.count && answers[i].length ? answers[i].intValue : p.status ?: 56; };
    NSMutableArray *all = [NSMutableArray array];
    for (NSUInteger n = 0; n < paths.count; n++) @autoreleasepool {
        NSUInteger i = n * ways;
        int plain = code(i), facts = both ? code(i + 1) : -1;
        if (plain) {
            NSRange gap = i < answers.count ? [answers[i] rangeOfString:@" "] : NSMakeRange(NSNotFound, 0);
            [all addObject:Problem(plain, [NSString stringWithFormat:@"%@: %@", [paths[n] lastPathComponent], gap.length && NSMaxRange(gap) < answers[i].length ? [answers[i] substringFromIndex:NSMaxRange(gap)] : [NSString stringWithFormat:@"curl: %d", plain]])];
            continue;
        }
        NSMutableArray<MGItem *> *items = [NSMutableArray array];
        NSMutableDictionary<NSString *, MGItem *> *byName = [NSMutableDictionary dictionary];
        for (NSString *line in lines(i)) { MGItem *it = [self itemFromLine:line folder:paths[n]]; if (it) { [items addObject:it]; byName[it->name] = it; } }
        if (!facts) for (NSString *line in lines(i + 1)) {
            MGItem *it = [self itemFromFacts:line folder:paths[n]], *known = it ? byName[it->name] : nil;
            if (!it) continue;
            if (!known) { [items addObject:it]; continue; }
            if (it->modified) known->modified = it->modified;
            if (it->mode >= 0) known->mode = it->mode;
            if (!known->isFolder && !(known->attributes & MGAttrLink) && it->sizeKnown) known->size = it->size;
        }
        if (both && !MGIsLost(Problem(facts, @"")) && facts != 28) @synchronized (exact) { [facts ? vague : exact addObject:place]; }
        [all addObject:items];
    }
    [NSFileManager.defaultManager removeItemAtPath:desk error:nil];
    return all;
}

/// "type=file;size=12;modify=20261228120000;UNIX.mode=0644; name"
+ (MGItem *)itemFromFacts:(NSString *)line folder:(NSString *)folder {
    NSRange gap = [line rangeOfString:@" "];
    if (!gap.length || gap.location < 2) return nil;
    NSString *name = [line substringFromIndex:NSMaxRange(gap)], *type = @"";
    int64_t size = -1;
    int mode = -1;
    time_t modified = 0;
    for (NSString *fact in [[line substringToIndex:gap.location] componentsSeparatedByString:@";"]) {
        NSRange is = [fact rangeOfString:@"="];
        if (!is.length) continue;
        NSString *key = [fact substringToIndex:is.location].lowercaseString, *value = [fact substringFromIndex:NSMaxRange(is)];
        if ([key isEqualToString:@"type"]) type = value.lowercaseString;
        else if ([key isEqualToString:@"size"]) size = value.longLongValue;
        else if ([key isEqualToString:@"unix.mode"]) mode = (int)strtol(value.UTF8String, NULL, 8) & 07777;
        else if ([key isEqualToString:@"modify"]) {
            struct tm tm = {0};
            if (value.length >= 14 && strptime([value substringToIndex:14].UTF8String, "%Y%m%d%H%M%S", &tm)) modified = timegm(&tm);
        }
    }
    BOOL link = [type hasPrefix:@"os.unix=s"], isFolder = [type isEqualToString:@"dir"];
    if (!(link || isFolder || [type isEqualToString:@"file"]) || [MGFileOps validateName:name]) return nil;
    MGItem *it = [MGItem itemWithName:name directory:folder folder:isFolder];
    it->isRemote = YES;
    it->isPackage = NO;
    if (isFolder) it->kind = MGKindRemoteFolder;
    else { it->size = MAX(size, 0); it->sizeKnown = size >= 0; }
    if (link) it->attributes |= MGAttrLink;
    if ([name hasPrefix:@"."]) it->attributes |= MGAttrHidden;
    it->mode = isFolder ? -1 : mode;
    it->modified = modified;
    [it prepareSortKey];
    return it;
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

+ (MGItem *)itemFromLine:(NSString *)line folder:(NSString *)folder {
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
    if ([MGFileOps validateName:name]) return nil;
    MGItem *it = [MGItem itemWithName:name directory:folder folder:[type isEqualToString:@"d"] || [type isEqualToString:@"<DIR>"]];
    it->isRemote = YES;
    it->isPackage = NO;
    if (it->isFolder) it->kind = MGKindRemoteFolder;
    else { it->size = group(2).longLongValue; it->sizeKnown = YES; }
    if (link) it->attributes |= MGAttrLink;
    if ([name hasPrefix:@"."]) it->attributes |= MGAttrHidden;
    it->mode = -1;
    if (!windows && !link && !it->isFolder) {
        it->mode = 0;
        for (NSUInteger i = 1; i <= 9; i++) it->mode = it->mode << 1 | !strchr("-ST", [line characterAtIndex:i]);
    }
    it->modified = ParseDate(windows ? group(1) : group(3), windows);
    [it prepareSortKey];
    return it;
}

#pragma mark Replacing files on the server

/// The settings that send one file. It arrives under another name and gets its own only when it is there as a whole, so the
/// file from before stays until then.
+ (NSMutableString *)sending:(MGLoad *)f to:(MGSite *)site { return [self sending:f to:site more:NO]; }
+ (NSMutableString *)sending:(MGLoad *)f to:(MGSite *)site more:(BOOL)more {
    NSMutableString *config = [self settingsFor:site];
    AddOption(config, @"write-out", @"%{stderr}%{exitcode} %{errormsg}\\n");
    [config appendString:@"ftp-create-dirs\n"];
    AddOption(config, @"upload-file", f->here);
    NSString *folder = f->there.stringByDeletingLastPathComponent, *name = f->there.lastPathComponent;
    AddOption(config, @"url", [self address:f->part ? [folder stringByAppendingPathComponent:f->part] : f->there on:site]);
    // Goes on after what the server has. It gets its name only when somebody has looked at how long it is.
    if (more) { AddOption(config, @"continue-at", @"-"); return config; }
    if (!f->part) return config;
    // The dash: in the folder of the file, and only after all of it has arrived.
    if (f->replaces && f->mode >= 0) AddOption(config, @"quote", [NSString stringWithFormat:@"-*SITE CHMOD %03o %@", f->mode, f->part]);
    if (f->modified > 0) AddOption(config, @"quote", [NSString stringWithFormat:@"-*MFMT %@ %@", Stamp(f->modified), f->part]);
    AddOption(config, @"quote", [@"-RNFR " stringByAppendingString:f->part]);
    AddOption(config, @"quote", [@"-RNTO " stringByAppendingString:name]);
    return config;
}

/// A date for MFMT.
static NSString *Stamp(time_t t) {
    struct tm tm;
    char text[32];
    gmtime_r(&t, &tm);
    strftime(text, sizeof text, "%Y%m%d%H%M%S", &tm);
    return @(text);
}

static NSString *Unused(NSString *ending) { return [NSString stringWithFormat:@".mg-%016llx.%@", (unsigned long long)arc4random() << 32 | arc4random(), ending]; }

/// A server that lets nobody give a file a name that is taken, or no new names at all. `exists`: something has this name.
+ (NSError *)settle:(MGLoad *)f on:(MGSite *)site arrived:(BOOL)arrived exists:(BOOL)exists failure:(NSError *)failure watch:(void (^)(NSTask *))watch {
    NSString *folder = f->there.stringByDeletingLastPathComponent, *name = f->there.lastPathComponent, *part = There(folder, f->part);
    if (!exists) {
        // Nothing can be lost, so it goes there directly.
        if (arrived) [self command:@[[@"*DELE " stringByAppendingString:part]] on:site];
        f->part = nil;
        MGProcess *p = [self run:[self sending:f to:site] watch:watch];
        if (p.status) [self command:@[[@"*DELE " stringByAppendingString:There(folder, name)]] on:site];
        return p.status ? failure : nil;
    }
    NSString *text = [NSString stringWithFormat:L(@"%@: the server does not let this file be replaced safely, so the old one was left as it was. Delete it there first, then send the new one again."), name];
    NSError *unsafe = [NSError errorWithDomain:MGSftpDomain code:MGSftpUnsafe userInfo:@{ NSLocalizedDescriptionKey: text }];
    if (!arrived) return unsafe;
    // The old one steps aside, and is deleted only when the new one has its name.
    NSString *old = f->named ? [f->named stringByReplacingOccurrencesOfString:@".part" withString:@".old"] : Unused(@"old"), *from = There(folder, name), *aside = There(folder, old);
    NSError *problem = [self command:@[[@"RNFR " stringByAppendingString:from], [@"RNTO " stringByAppendingString:aside], [@"RNFR " stringByAppendingString:part], [@"RNTO " stringByAppendingString:from], [@"*DELE " stringByAppendingString:aside]] on:site];
    if (!problem) return nil;
    [self command:@[[@"RNFR " stringByAppendingString:aside], [@"RNTO " stringByAppendingString:from]] on:site];
    [self command:@[[@"*DELE " stringByAppendingString:part]] on:site];
    NSArray<NSString *> *now = [[self list:folder on:site cancelled:nil error:nil] valueForKey:@"name"];
    if ([now containsObject:name] || (now && ![now containsObject:old] && [name hasPrefix:@"."])) return unsafe;
    return MGError([NSString stringWithFormat:L(@"%@: the server stopped answering while the file was being replaced. The old one may be there under the name %@."), name, old]);
}

static BOOL IsAway(int code) { return code == 5 || code == 6 || code == 7 || code == 28; }

/// How long a file on the server is; -1 when it is not there or the server does not say it, and -2 when there is no answer.
+ (int64_t)sizeOf:(NSString *)path on:(MGSite *)site {
    MGProcess *p = [self curl:site path:path extra:@{ @"max-time": @"60" } head:YES cancelled:nil];
    if (IsAway(p.status)) return -2;
    NSString *said = p.status ? nil : [[NSString alloc] initWithData:p.output encoding:NSISOLatin1StringEncoding];
    NSRange at = [said rangeOfString:@"Content-Length: " options:NSCaseInsensitiveSearch];
    return at.length ? [said substringFromIndex:NSMaxRange(at)].longLongValue : -1;
}

#ifndef MGPauses
#define MGPauses { 2, 5, 15, 30 }   // seconds
#endif
enum { WorthResuming = 5 << 20, WorthTheWay = 1 << 20 };

/// Whether the file on the server is still the one whose first part is here.
+ (BOOL)isSame:(MGLoad *)f on:(MGSite *)site {
    for (MGItem *it in [self list:f->there.stringByDeletingLastPathComponent on:site cancelled:nil error:nil])
        if ([it->name isEqualToString:f->there.lastPathComponent]) return it->size == f->size && it->modified == f->modified;
    return NO;
}

/// Whether the server still has what the user has seen.
+ (BOOL)stands:(MGLoad *)f on:(MGSite *)site {
    id list = [self lists:@[f->there.stringByDeletingLastPathComponent] on:site cancelled:nil].firstObject;
    if (![list isKindOfClass:NSArray.class]) return YES;   // the next step finds out why
    for (MGItem *it in list) if ([it->name isEqualToString:f->there.lastPathComponent]) return it->size == f->oldSize && it->modified == f->oldTime;
    return f->oldSize < 0;
}

/// The last step of a file that was sent in parts.
+ (NSError *)finish:(MGLoad *)f on:(MGSite *)site watch:(void (^)(NSTask *))watch {
    NSString *folder = f->there.stringByDeletingLastPathComponent, *name = f->there.lastPathComponent, *part = There(folder, f->part);
    NSMutableArray *steps = [NSMutableArray array];
    if (f->replaces && f->mode >= 0) [steps addObject:[NSString stringWithFormat:@"*SITE CHMOD %03o %@", f->mode, part]];
    if (f->modified > 0) [steps addObject:[NSString stringWithFormat:@"*MFMT %@ %@", Stamp(f->modified), part]];
    [steps addObjectsFromArray:@[[@"RNFR " stringByAppendingString:part], [@"RNTO " stringByAppendingString:There(folder, name)]]];
    NSError *e = [self command:steps on:site];
    if (!e || [e.domain isEqualToString:MGSftpDomain]) return e;
    return [self settle:f on:site arrived:YES exists:f->replaces || [name hasPrefix:@"."] failure:e watch:watch];
}

/// Many small files share one connection: signing in takes far longer than sending one of them. When the connection breaks, it is tried
/// again after 2, 5, 15 and 30 seconds, and then the job waits for the user. A large file goes on where it was.
+ (void)move:(NSArray<MGLoad *> *)files up:(BOOL)upload on:(MGSite *)site tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    enum { MostFiles = 64, Refused = 25, NotRenamed = 21 };
    static const int pauses[] = MGPauses;
    const int64_t mostBytes = 8 << 20;
    MGJob *job = tally.job;
    NSUInteger most = 1;
    int tries = 0;
    MGLoad *half = nil;          // a file whose first part has arrived
    int64_t had = 0;             // how long that part was the last time
    BOOL whole = NO;             // the server cannot go on in the middle
    BOOL broke = NO;             // the connection, at least once
    NSMutableArray<NSString *> *halves = [NSMutableArray array];   // parts to delete as soon as the server is there
    for (NSUInteger at = 0; at < files.count && [job proceed];) {
        NSUInteger end = at;
        for (int64_t bytes = 0; end < files.count && end - at < (half ? 1 : most) && (end == at || bytes + files[end]->size <= mostBytes); end++) bytes += files[end]->size;
        NSArray<MGLoad *> *batch = [files subarrayWithRange:NSMakeRange(at, end - at)];
        if (upload && broke) {
            // While the connection was broken somebody else may have changed a file.
            NSMutableArray<MGLoad *> *left = [files mutableCopy];
            for (MGLoad *f in batch) if (f->guarded && ![self stands:f on:site]) {
                [left removeObjectIdenticalTo:f];
                f->error = [MGServer changed:f->there.lastPathComponent];
                if (!f->tells) [job report:f->error];
                if (f == half) { [halves addObject:[@"*DELE " stringByAppendingString:There(f->there.stringByDeletingLastPathComponent, f->part)]]; half = nil; had = 0; }
                [tally passed:f->size];
            }
            if (left.count < files.count) { files = left; continue; }
        }
        [tally now:batch[0]->there.lastPathComponent];
        BOOL more = half != nil;
        NSMutableString *config;
        struct stat st;
        if (upload) for (MGLoad *f in batch) {
            if (!more) {
                f->part = f->named ?: Unused(@"part");
                f->modified = stat(f->here.fileSystemRepresentation, &st) ? 0 : st.st_mtime;
            }
            if (config) [config appendString:@"next\n"]; else config = [NSMutableString string];
            [config appendString:[self sending:f to:site more:more]];
            AddOption(config, @"speed-time", @"60");   // so long without a byte: the connection is dead
        } else {
            config = [self settingsFor:site];
            AddOption(config, @"speed-time", @"60");
            // An answer for each file. It goes to the error output, which curl does not hold back.
            AddOption(config, @"write-out", @"%{stderr}%{exitcode} %{errormsg}\\n");
            if (more) AddOption(config, @"continue-at", [NSString stringWithFormat:@"%lld", had]);
            for (MGLoad *f in batch) {
                AddOption(config, @"url", [self address:f->there on:site]);
                AddOption(config, @"output", f->here);
            }
        }
        __block int64_t seen = 0;
        void (^watch)(NSTask *) = ^(NSTask *task) {
            if (job.state == MGJobCancelled) { [task resume]; [task terminate]; return; }
            if (job.state == MGJobPaused) { [task suspend]; while (job.state == MGJobPaused) usleep(50000); [task resume]; return; }
            int64_t bytes = 0;
            struct stat now;
            if (!upload) for (MGLoad *f in batch) if (!stat(f->here.fileSystemRepresentation, &now)) bytes += now.st_size;
            if (bytes > seen) { [tally passed:bytes - seen]; seen = bytes; }
        };
        MGProcess *p = [self run:config watch:watch];
        [tally passed:-seen];
        NSArray<NSString *> *answers = p.errorText.length ? [p.errorText componentsSeparatedByString:@"\n"] : @[];
        int code = 0, pause = 0;
        BOOL away = NO;
        NSUInteger next = end;
        for (NSUInteger i = 0; i < batch.count; i++) {
            MGLoad *f = batch[i];
            BOOL answered = i < answers.count && answers[i].length;
            NSString *folder = f->there.stringByDeletingLastPathComponent, *name = f->there.lastPathComponent;
            NSError *failure;
            if (answered) code = answers[i].intValue;
            if (answered && code) {
                NSRange gap = [answers[i] rangeOfString:@" "];
                NSString *reason = gap.length ? [answers[i] substringFromIndex:NSMaxRange(gap)] : @"";
                failure = Problem(code, [NSString stringWithFormat:@"%@: %@", name, reason.length ? reason : [NSString stringWithFormat:@"curl: %d", code]]);
            } else if (!answered && job.state != MGJobCancelled) failure = MGError([NSString stringWithFormat:@"%@: curl: %d", name, p.status]);
            BOOL lost = failure && MGIsLost(failure) && job.state != MGJobCancelled, again = NO;
            if (more && job.state != MGJobCancelled) {
                // A part is good only when all of it together is as long as it should be.
                if (failure && !lost) again = whole = YES;   // for example a server that knows no REST
                else if (answered && !code && upload) {
                    int64_t size = [self sizeOf:[folder stringByAppendingPathComponent:f->part] on:site];
                    if (size != f->size || stat(f->here.fileSystemRepresentation, &st) || st.st_size != f->size || st.st_mtime != f->modified) again = whole = YES;
                    else { failure = [self finish:f on:site watch:watch]; if (failure) lost = NO; }
                } else if (answered && !code && (stat(f->here.fileSystemRepresentation, &st) || st.st_size != f->size || ![self isSame:f on:site])) again = whole = YES;
            } else if (upload && f->part && job.state != MGJobCancelled && answered && (code == Refused || code == NotRenamed)) {
                // Hidden files are missing from the lists of many servers, so of those nobody can say that they are not there.
                failure = [self settle:f on:site arrived:code == NotRenamed exists:f->replaces || [name hasPrefix:@"."] failure:failure watch:watch];
                if (job.state == MGJobCancelled) failure = nil;
                lost = NO;
            }
            if (lost) {
                broke = YES;
                BOOL answers = !IsAway(code);
                if (!answers) pause = tries < 4 ? pauses[tries++] : job.insists ? 60 : -1;
                if (pause == 60) job.problem = failure.localizedDescription;
                else pause = 1;
                if (pause > 0) for (int n = 0; n < pause * 10 && job.state != MGJobCancelled; n++) usleep(100000);
                else {
                    job.problem = failure.localizedDescription;
                    if (job.state == MGJobRunning) [job togglePause];
                    [job proceed];   // "Resume" tries again
                    job.problem = nil;
                    tries = 0;
                }
                // Those who answer and let next to nothing pass may do so for ever.
                int64_t size = -1;
                if (f->size >= WorthResuming && !whole && job.state != MGJobCancelled) {
                    if (upload) size = stat(f->here.fileSystemRepresentation, &st) || st.st_size != f->size || st.st_mtime != f->modified ? -1 : [self sizeOf:[folder stringByAppendingPathComponent:f->part] on:site];
                    else size = stat(f->here.fileSystemRepresentation, &st) || !st.st_size ? -1 : st.st_size;
                }
                if (size == -2) answers = NO;
                away = !answers;
                if (size > 0 && size <= f->size) {
                    f->lost = !answers ? f->lost : size >= had + WorthTheWay || !half ? 0 : f->lost + 1;
                    half = f;
                    had = size;
                } else if (answers || !upload || f->size < WorthResuming) {
                    if (answers) f->lost++;
                    half = nil;
                    had = 0;
                } else half = f;   // what the server has is known when it is back
                if (f->lost < 2) {
                    if (upload && half != f && f->part) [halves addObject:[@"*DELE " stringByAppendingString:There(folder, f->part)]];
                    next = at + i;
                    break;
                }
            }
            if (again) {
                if (upload) [halves addObject:[@"*DELE " stringByAppendingString:There(folder, f->part)]];
                half = nil;
                had = 0;
                next = at + i;
                break;
            }
            // Nothing of a file that did not arrive stays there.
            if (upload && f->part && (failure || !answered || code) && (more || (answered ? code != 0 : i == answers.count || i + 1 == answers.count)))
                [halves addObject:[@"*DELE " stringByAppendingString:There(folder, f->part)]];
            half = nil;
            had = 0;
            whole = NO;
            if (!upload && answered && !failure) {
                if (![MGFileOps exists:f->here]) [MGFileOps createEmptyFile:f->here error:&failure];   // curl skips empty files
                struct timespec times[2] = { { 0, UTIME_NOW }, { f->modified, 0 } };
                if (f->modified > 0) utimensat(AT_FDCWD, f->here.fileSystemRepresentation, times, 0);
            }
            if (failure && f->tells) f->error = failure;
            else if (failure) [job report:failure];
            else if (answered) { [tally fileDone]; arrived(f); }
            [tally passed:f->size];
        }
        if (code == 67) return;   // a wrong password does not get better
        if (halves.count && !away) { [self command:halves on:site]; [halves removeAllObjects]; }
        if (next < end) { at = next; continue; }
        tries = 0;
        if (job.insists) job.problem = nil;
        at = end;
        most = MIN(most * 4, (NSUInteger)MostFiles);
    }
    if (upload && half) [halves addObject:[@"*DELE " stringByAppendingString:There(half->there.stringByDeletingLastPathComponent, half->part)]];
    if (halves.count) [self command:halves on:site];
}

+ (NSError *)overwrite:(MGLoad *)load on:(MGSite *)site {
    MGLoad *plain = [MGLoad new];
    plain->here = load->here;
    plain->there = load->there;
    plain->mode = -1;
    return [self errorOf:[self run:[self sending:plain to:site] watch:nil]];
}

+ (NSData *)start:(NSString *)path length:(NSUInteger)length on:(MGSite *)site error:(NSError **)error {
    MGProcess *p = [self curl:site path:path extra:@{ @"range": [NSString stringWithFormat:@"0-%lu", length - 1] } cancelled:nil];
    NSError *failure = p.output.length ? nil : [self errorOf:p];   // some servers call it an error when a file is left early
    if (failure && error) *error = failure;
    return failure ? nil : p.output.length > length ? [p.output subdataWithRange:NSMakeRange(0, length)] : p.output;
}
@end
