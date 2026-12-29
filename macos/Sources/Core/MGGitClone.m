#import "MGGitClone.h"
#import "MGGitCare.h"
#import "MGGitParts.h"
#import <sys/stat.h>

/// Everything else can run programs or read files of this Mac.
static NSDictionary *OnlyServers(void) { return @{ @"GIT_ALLOW_PROTOCOL": @"https:ssh" }; }

@implementation MGGitClone

+ (NSString *)address:(NSString *)text wrong:(MGGitWrong *)wrong {
    MGGitWrong none;
    if (!wrong) wrong = &none;
    *wrong = MGGitNoAddress;
    NSString *url = MGTrimmed(text ?: @"");
    url = [MGTrimmed(MGAfter(url, @"git clone ") ?: url) stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\"'"]];
    NSString *scheme, *rest, *host, *path, *user = @"", *server;
    if (MGCut(url, @"://", NO, &scheme, &rest)) {
        if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"ssh"]) return nil;
        if (!MGCut(rest, @"/", NO, &host, &path)) return nil;
        if (!MGCut(host, @"@", YES, &user, &server)) { user = @""; server = host; }
    } else {
        if (!MGCut(url, @":", NO, &host, &path)) return nil;
        if (!MGCut(host, @"@", NO, &user, &server) || !user.length) return nil;
    }
    if (MGHas(user, @":") || [MGGit hasKey:url]) { *wrong = MGGitHasPassword; return nil; }
    BOOL odd = [url rangeOfCharacterFromSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length || [user hasPrefix:@"-"] || [server hasPrefix:@"-"] || MGHas(server, @"/");
    if (odd || !server.length || ![path stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/"]].length || ![MGGitAddress isPlain:url]) return nil;
    *wrong = MGGitNotWrong;
    return url;
}

+ (NSString *)nameOf:(NSString *)address {
    NSString *path = [address componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"?#"]].firstObject;
    while ([path hasSuffix:@"/"]) path = [path substringToIndex:path.length - 1];
    NSString *name = [path componentsSeparatedByCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"/:"]].lastObject ?: @"";
    name = MGBefore(name, @".git") ?: name;
    return [name isEqualToString:@"."] || [name isEqualToString:@".."] ? @"" : name;
}

+ (BOOL)isLikely:(NSString *)text {
    if (text.length > 2000) return NO;
    NSString *url = [self address:text wrong:NULL], *rest = MGAfter(url, @"https://");
    if (!rest) return url != nil;
    while ([rest hasSuffix:@"/"]) rest = [rest substringToIndex:rest.length - 1];
    NSArray<NSString *> *parts = [rest componentsSeparatedByString:@"/"];
    return [rest hasSuffix:@".git"] || (parts.count == 3 && [@[@"github.com", @"gitlab.com", @"bitbucket.org", @"codeberg.org"] containsObject:parts[0]]);
}

/// Outside of every repository, so that only the settings of the user count.
static BOOL Run(MGGitProgram *program, NSArray<NSString *> *words, MGGitStop stop, MGGitProgress progress, NSError **error) {
    MGGitCall *call = [MGGitCall new];
    call.changes = YES;
    call.folder = @"/";
    call.surroundings = OnlyServers();
    call.stop = stop;
    call.progress = progress;
    MGGitAnswer *answer = [call start:program.path arguments:[@[@"--no-pager"] arrayByAddingObjectsFromArray:words] error:error];
    if (answer && answer.code && error) *error = answer.problem;
    return answer && !answer.code;
}

+ (BOOL)clone:(NSString *)address to:(NSString *)folder program:(MGGitProgram *)program stop:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    if (mkdir(folder.fileSystemRepresentation, 0777)) { if (error) *error = MGPosixError(errno, folder); return NO; }
    if (Run(program, @[@"clone", @"--progress", @"--no-recurse-submodules", @"--", address, folder], stop, progress, error)) return YES;
    [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    return NO;
}

+ (BOOL)create:(NSString *)folder program:(MGGitProgram *)program taken:(NSString **)taken error:(NSError **)error {
    MGGitPlace *place = [MGGitPlace find:folder];
    if (place) { if (taken) *taken = place.root; if (error) *error = MGGitError(MGGitRefused, nil); return NO; }
    return Run(program, @[@"-c", @"init.defaultBranch=main", @"init", @"--quiet", @"--", folder], nil, nil, error);
}
@end

@implementation MGGit (Submodules)
- (BOOL)hasSubmodules { return !access([self.place.root stringByAppendingPathComponent:@".gitmodules"].fileSystemRepresentation, R_OK); }
/// Older ones could write outside of the folder of the repository.
- (BOOL)isSafeForSubmodules { return self.program.major > 2 || self.program.minor >= 57; }
- (BOOL)getSubmodules:(MGGitStop)stop progress:(MGGitProgress)progress error:(NSError **)error {
    MGGitCall *call = [self act:@[@"submodule", @"update", @"--init", @"--recursive", @"--progress"]];
    call.surroundings = OnlyServers();
    call.notLiteral = YES;
    call.stop = stop;
    call.progress = progress;
    return [call run:error] != nil;
}
@end
