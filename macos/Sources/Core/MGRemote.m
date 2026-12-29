#import "MGRemote.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGServer.h"
#import "MGTools.h"
#import "MGTransfer.h"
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
    if ([site.protocol isEqualToString:@"FTPS"]) [config appendString:@"ssl-reqd\n"];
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
    NSMutableString *config = [self settingsFor:site];
    [config appendString:@"show-error\n"];
    AddOption(config, @"url", [self address:path on:site]);
    for (NSString *key in extra) AddOption(config, key, extra[key]);
    return [self run:config watch:!cancelled ? nil : ^(NSTask *task) { if (cancelled()) [task terminate]; }];
}

/// `code` is that of curl. Panels and copies ask only what it means.
static NSError *Problem(int code, NSString *text) {
    NSInteger meaning = code == 67 ? MGSftpWrongLogin : code == 5 || code == 6 || code == 7 || code == 28 ? MGSftpNoServer : 0;
    if (!meaning) return MGError(text);
    return [NSError errorWithDomain:MGSftpDomain code:meaning userInfo:@{ NSLocalizedDescriptionKey: meaning == MGSftpWrongLogin ? L(@"The server did not accept the user name or the password.") : L(@"The server does not answer.") }];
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
+ (NSMutableString *)sending:(MGLoad *)f to:(MGSite *)site {
    NSMutableString *config = [self settingsFor:site];
    AddOption(config, @"write-out", @"%{stderr}%{exitcode} %{errormsg}\\n");
    [config appendString:@"ftp-create-dirs\n"];
    AddOption(config, @"upload-file", f->here);
    NSString *folder = f->there.stringByDeletingLastPathComponent, *name = f->there.lastPathComponent;
    AddOption(config, @"url", [self address:f->part ? [folder stringByAppendingPathComponent:f->part] : f->there on:site]);
    if (!f->part) return config;
    // The dash: in the folder of the file, and only after all of it has arrived.
    if (f->replaces && f->mode >= 0) AddOption(config, @"quote", [NSString stringWithFormat:@"-*SITE CHMOD %03o %@", f->mode, f->part]);
    AddOption(config, @"quote", [@"-RNFR " stringByAppendingString:f->part]);
    AddOption(config, @"quote", [@"-RNTO " stringByAppendingString:name]);
    return config;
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
    if (!arrived) return MGError(text);
    // The old one steps aside, and is deleted only when the new one has its name.
    NSString *old = Unused(@"old"), *from = There(folder, name), *aside = There(folder, old);
    NSError *problem = [self command:@[[@"RNFR " stringByAppendingString:from], [@"RNTO " stringByAppendingString:aside], [@"RNFR " stringByAppendingString:part], [@"RNTO " stringByAppendingString:from], [@"*DELE " stringByAppendingString:aside]] on:site];
    if (!problem) return nil;
    [self command:@[[@"RNFR " stringByAppendingString:aside], [@"RNTO " stringByAppendingString:from]] on:site];
    [self command:@[[@"*DELE " stringByAppendingString:part]] on:site];
    NSArray<NSString *> *now = [[self list:folder on:site cancelled:nil error:nil] valueForKey:@"name"];
    if ([now containsObject:name] || (now && ![now containsObject:old] && [name hasPrefix:@"."])) return MGError(text);
    return MGError([NSString stringWithFormat:L(@"%@: the server stopped answering while the file was being replaced. The old one may be there under the name %@."), name, old]);
}

/// Many small files share one connection: signing in takes far longer than sending one of them.
+ (void)move:(NSArray<MGLoad *> *)files up:(BOOL)upload on:(MGSite *)site tally:(MGTally *)tally arrived:(void (^)(MGLoad *))arrived {
    enum { MostFiles = 64, Refused = 25, NotRenamed = 21 };
    const int64_t mostBytes = 8 << 20;
    MGJob *job = tally.job;
    NSUInteger most = 1;
    int tries = 0;
    for (NSUInteger at = 0; at < files.count && [job proceed];) {
        NSUInteger end = at;
        for (int64_t bytes = 0; end < files.count && end - at < most && (end == at || bytes + files[end]->size <= mostBytes); end++) bytes += files[end]->size;
        NSArray<MGLoad *> *batch = [files subarrayWithRange:NSMakeRange(at, end - at)];
        [tally now:batch[0]->there.lastPathComponent];
        NSMutableString *config;
        if (upload) for (MGLoad *f in batch) {
            f->part = Unused(@"part");
            if (config) [config appendString:@"next\n"]; else config = [NSMutableString string];
            [config appendString:[self sending:f to:site]];
        } else {
            config = [self settingsFor:site];
            // An answer for each file. It goes to the error output, which curl does not hold back.
            AddOption(config, @"write-out", @"%{stderr}%{exitcode} %{errormsg}\\n");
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
            struct stat st;
            if (!upload) for (MGLoad *f in batch) if (!stat(f->here.fileSystemRepresentation, &st)) bytes += st.st_size;
            if (bytes > seen) { [tally passed:bytes - seen]; seen = bytes; }
        };
        MGProcess *p = [self run:config watch:watch];
        [tally passed:-seen];
        NSArray<NSString *> *answers = p.errorText.length ? [p.errorText componentsSeparatedByString:@"\n"] : @[];
        int code = 0;
        NSMutableArray *halves = [NSMutableArray array];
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
            if (upload && f->part && job.state != MGJobCancelled && answered && (code == Refused || code == NotRenamed)) {
                // Hidden files are missing from the lists of many servers, so of those nobody can say that they are not there.
                failure = [self settle:f on:site arrived:code == NotRenamed exists:f->replaces || [name hasPrefix:@"."] failure:failure watch:watch];
                if (job.state == MGJobCancelled) failure = nil;
            }
            // Nothing of a file that did not arrive stays there.
            else if (upload && f->part && (answered ? code != 0 : i == answers.count || i + 1 == answers.count)) [halves addObject:[@"*DELE " stringByAppendingString:There(folder, f->part)]];
            // A server that is gone for a moment: this file and those after it come again.
            if (failure && MGIsLost(failure) && tries < 4 && job.state != MGJobCancelled) { next = at + i; break; }
            if (!upload && answered && !failure) {
                if (![MGFileOps exists:f->here]) [MGFileOps createEmptyFile:f->here error:&failure];   // curl skips empty files
                struct timespec times[2] = { { 0, UTIME_NOW }, { f->modified, 0 } };
                if (f->modified > 0) utimensat(AT_FDCWD, f->here.fileSystemRepresentation, times, 0);
            }
            if (failure) [job report:failure];
            else if (answered) { [tally fileDone]; arrived(f); }
            [tally passed:f->size];
        }
        if (code == 67) return;   // a wrong password does not get better
        if (halves.count) [self command:halves on:site];
        if (next < end) {
            static const int pauses[] = { 2, 5, 15, 30 };
            for (int i = 0; i < pauses[tries] * 10 && job.state != MGJobCancelled; i++) usleep(100000);
            if (next > at) tries = 0;
            tries++;
            at = next;
            continue;
        }
        if (code == 5 || code == 6 || code == 7 || code == 28) return;   // the next file will not do better
        tries = 0;
        at = end;
        most = MIN(most * 4, (NSUInteger)MostFiles);
    }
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
