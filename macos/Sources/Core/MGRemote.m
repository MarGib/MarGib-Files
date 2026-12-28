#import "MGRemote.h"
#import "MGFileOps.h"
#import "MGLocalization.h"
#import "MGProcess.h"
#import "MGTools.h"
#import "MGTransfer.h"
#import <Security/Security.h>
#import <fts.h>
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

/// One file on its way to or from a server.
@interface MGRemoteFile : NSObject {
@public
    NSString *remote, *local, *temp;
    int64_t size;
}
@end
@implementation MGRemoteFile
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
    return config;
}

/// The settings go to curl through standard input: on the command line any user of the Mac could read the password.
+ (MGProcess *)curl:(MGSite *)site path:(NSString *)path extra:(NSDictionary<NSString *, NSString *> *)extra {
    NSMutableString *config = [self settingsFor:site];
    [config appendString:@"show-error\n"];
    AddOption(config, @"url", [self address:path on:site]);
    for (NSString *key in extra) AddOption(config, key, extra[key]);
    return [MGProcess run:@"/usr/bin/curl" arguments:@[@"-q", @"-K", @"-"] folder:nil input:[config dataUsingEncoding:NSUTF8StringEncoding]];
}

+ (NSError *)errorOf:(MGProcess *)p {
    if (!p.status) return nil;
    return MGError(p.errorText.length ? p.errorText : [NSString stringWithFormat:@"curl: %d", p.status]);
}

+ (NSMutableArray<MGItem *> *)list:(NSString *)path on:(MGSite *)site error:(NSError **)error {
    NSMutableArray *items = [NSMutableArray array];
    if (path.length > 1) [items addObject:[MGItem parentItemForDirectory:path remote:YES]];
    MGProcess *p = [self curl:site path:[path hasSuffix:@"/"] ? path : [path stringByAppendingString:@"/"] extra:nil];
    NSError *failure = [self errorOf:p];
    if (failure) { if (error) *error = failure; return items; }
    for (NSString *line in [[MGTools textFromData:p.output encoding:NULL] componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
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
    it->modified = ParseDate(windows ? group(1) : group(3), windows);
    [it prepareSortKey];
    return it;
}

#pragma mark Files and folders

+ (void)download:(NSArray<MGItem *> *)items from:(MGSite *)site to:(NSString *)folder job:(MGJob *)job {
    NSMutableArray<MGRemoteFile *> *files = [NSMutableArray array];
    for (MGItem *it in items) if (!it->isParent && ![self collect:it from:site to:folder into:files depth:0 job:job]) return;
    [self move:files on:site upload:NO job:job];
}

/// Finds out what is in a folder and makes it here. NO when there is no point in going on.
+ (BOOL)collect:(MGItem *)it from:(MGSite *)site to:(NSString *)folder into:(NSMutableArray<MGRemoteFile *> *)files depth:(int)depth job:(MGJob *)job {
    enum { Deepest = 100 };
    if (![job proceed]) return NO;
    if (!it->isFolder) {
        MGRemoteFile *f = [MGRemoteFile new];
        f->remote = it.path;
        f->local = [folder stringByAppendingPathComponent:it->name];
        f->size = it->size;
        [files addObject:f];
        return YES;
    }
    job.current = it->name;
    NSError *error;
    NSArray<MGItem *> *inside = [self list:it.path on:site error:&error];
    if (error) { [job report:error]; return depth > 0; }
    NSString *here = [MGFileOps freePathFor:[folder stringByAppendingPathComponent:it->name]];
    if (mkdir(here.fileSystemRepresentation, 0777)) { [job report:MGPosixError(errno, here)]; return NO; }
    if (depth < Deepest) for (MGItem *child in inside) if (!child->isParent && ![self collect:child from:site to:here into:files depth:depth + 1 job:job]) return NO;
    return YES;
}

+ (void)upload:(NSArray<NSString *> *)paths to:(NSString *)folder on:(MGSite *)site job:(MGJob *)job {
    NSMutableArray<MGRemoteFile *> *files = [NSMutableArray array];
    for (NSString *path in paths) {
        size_t skip = strlen(path.stringByDeletingLastPathComponent.fileSystemRepresentation);
        char *start[] = { (char *)path.fileSystemRepresentation, NULL };
        FTS *walk = fts_open(start, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
        if (!walk) { [job report:MGPosixError(errno, path)]; continue; }
        for (FTSENT *e; (e = fts_read(walk)) && [job proceed];) {
            NSString *local = [NSFileManager.defaultManager stringWithFileSystemRepresentation:e->fts_path length:e->fts_pathlen];
            struct stat st = *e->fts_statp;
            BOOL empty = NO;
            if (e->fts_info == FTS_D) {
                empty = !fts_children(walk, FTS_NAMEONLY);
                if (!empty) continue;   // it appears together with its files
            }
            else if (e->fts_info == FTS_DP) continue;
            else if (e->fts_info == FTS_DNR || e->fts_info == FTS_ERR || e->fts_info == FTS_NS) { [job report:MGPosixError(e->fts_errno, local)]; continue; }
            else if (e->fts_info == FTS_SL || e->fts_info == FTS_SLNONE) {
                if (stat(e->fts_path, &st)) { [job report:MGPosixError(errno, local)]; continue; }
                if (S_ISDIR(st.st_mode)) { [job report:MGError([NSString stringWithFormat:L(@"%@ is a link to a folder and was skipped."), local.lastPathComponent])]; continue; }
            }
            if (!empty && !S_ISREG(st.st_mode)) continue;
            MGRemoteFile *f = [MGRemoteFile new];
            f->remote = [folder stringByAppendingPathComponent:[NSFileManager.defaultManager stringWithFileSystemRepresentation:e->fts_path + skip + (skip > 1) length:e->fts_pathlen - skip - (skip > 1)]].precomposedStringWithCanonicalMapping;
            // The settings of curl have one line each.
            if ([f->remote rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].length) { [job report:MGError([NSString stringWithFormat:@"%@: %@", local.lastPathComponent, L(@"Invalid name.")])]; continue; }
            if (empty) f->remote = [f->remote stringByAppendingString:@"/"];
            else f->local = local;
            f->size = empty ? 0 : st.st_size;
            [files addObject:f];
        }
        fts_close(walk);
    }
    [self move:files on:site upload:YES job:job];
}

/// Many small files share one connection: signing in takes far longer than sending one of them.
+ (void)move:(NSArray<MGRemoteFile *> *)files on:(MGSite *)site upload:(BOOL)upload job:(MGJob *)job {
    enum { MostFiles = 64 };
    const int64_t mostBytes = 8 << 20;
    int64_t total = 0;
    for (MGRemoteFile *f in files) total += f->size;
    job.totalBytes = total;
    job.totalFiles = files.count;
    __block int64_t done = 0;
    NSUInteger most = 1;
    for (NSUInteger at = 0; at < files.count && [job proceed];) {
        NSUInteger end = at;
        // Files and empty folders never share a call: curl gives an upload to the first address that has none yet.
        for (int64_t bytes = 0; end < files.count && end - at < most && (end == at || (!files[end]->local == !files[at]->local && bytes + files[end]->size <= mostBytes)); end++) bytes += files[end]->size;
        NSArray<MGRemoteFile *> *batch = [files subarrayWithRange:NSMakeRange(at, end - at)];
        job.current = (batch[0]->local ?: batch[0]->remote).lastPathComponent;
        NSMutableString *config = [self settingsFor:site];
        // An answer for each file. It goes to the error output, which curl does not hold back.
        AddOption(config, @"write-out", @"%{stderr}%{exitcode} %{errormsg}\\n");
        if (upload) [config appendString:@"ftp-create-dirs\n"];
        for (MGRemoteFile *f in batch) {
            AddOption(config, @"url", [self address:f->remote on:site]);
            if (upload && f->local) { AddOption(config, @"upload-file", f->local); continue; }
            if (!upload) f->temp = [f->local.stringByDeletingLastPathComponent stringByAppendingPathComponent:[@".mg-" stringByAppendingString:NSUUID.UUID.UUIDString]];
            AddOption(config, @"output", f->temp ?: @"/dev/null");   // looking into an empty folder makes it
        }
        MGProcess *p = [MGProcess run:@"/usr/bin/curl" arguments:@[@"-q", @"-K", @"-"] folder:nil input:[config dataUsingEncoding:NSUTF8StringEncoding] watch:^(NSTask *task) {
            if (job.state == MGJobCancelled) { [task resume]; [task terminate]; return; }
            if (job.state == MGJobPaused) { [task suspend]; while (job.state == MGJobPaused) usleep(50000); [task resume]; return; }
            int64_t bytes = 0;
            struct stat st;
            for (MGRemoteFile *f in batch) if (f->temp && !stat(f->temp.fileSystemRepresentation, &st)) bytes += st.st_size;
            if (bytes) { job.doneBytes = done + bytes; if (total) job.fraction = MIN(1, (double)(done + bytes) / total); }
        }];
        NSArray<NSString *> *answers = p.errorText.length ? [p.errorText componentsSeparatedByString:@"\n"] : @[];
        int code = 0;
        for (NSUInteger i = 0; i < batch.count; i++) {
            MGRemoteFile *f = batch[i];
            BOOL answered = i < answers.count;
            NSError *failure;
            if (answered) code = answers[i].intValue;
            if (answered && code) {
                NSRange gap = [answers[i] rangeOfString:@" "];
                NSString *reason = gap.length ? [answers[i] substringFromIndex:NSMaxRange(gap)] : @"";
                failure = MGError([NSString stringWithFormat:@"%@: %@", f->remote.lastPathComponent, reason.length ? reason : [NSString stringWithFormat:@"curl: %d", code]]);
            } else if (!answered) {
                if (job.state != MGJobCancelled) failure = MGError([NSString stringWithFormat:@"%@: curl: %d", f->remote.lastPathComponent, p.status]);
                // Half a file must not stay on the server under the name of the whole one.
                else if (upload && f->local && i == answers.count) [self curl:site path:@"/" extra:@{ @"quote": [@"DELE " stringByAppendingString:[f->remote substringFromIndex:[f->remote hasPrefix:@"/"]]], @"output": @"/dev/null" }];
            }
            if (f->temp) {
                if (answered && !failure && ![MGFileOps exists:f->temp]) [MGFileOps createEmptyFile:f->temp error:&failure];   // curl skips empty files
                if (answered && !failure) [MGFileOps rename:f->temp to:[MGFileOps freePathFor:f->local] error:&failure];
                unlink(f->temp.fileSystemRepresentation);   // gone already when it has arrived
            }
            if (failure) [job report:failure];
            else if (answered) job.doneFiles++;
            done += f->size;
        }
        job.doneBytes = done;
        job.fraction = total ? (double)done / total : (double)end / files.count;
        // No such server, no connection, too slow, wrong password: the next file will not do better.
        if (code == 5 || code == 6 || code == 7 || code == 28 || code == 67) return;
        at = end;
        most = MIN(most * 4, (NSUInteger)MostFiles);
    }
}

+ (BOOL)openSFTP:(MGSite *)site {
    NSString *address = site.user.length ? [NSString stringWithFormat:@"%@@%@:%@", site.user, site.host, site.path] : [NSString stringWithFormat:@"%@:%@", site.host, site.path];
    return [MGProcess runInTerminal:[NSString stringWithFormat:@"/usr/bin/sftp -P %ld -- %@", (long)site.port, [MGProcess quote:address]] folder:NSHomeDirectory()];
}
@end
