#import "MGGitBlame.h"
#import "MGGitParts.h"
#import "MGGitSpace.h"
#import "MGLocalization.h"

@implementation MGGitBlame {
    NSMutableArray<MGGitCommit *> *_commits;
    NSMutableData *_lines;   // for each its place in the list, or -1
}

+ (instancetype)parse:(NSData *)output {
    MGGitBlame *b = [self new];
    b->_commits = [NSMutableArray array];
    b->_lines = [NSMutableData data];
    // Every line has a head, "id before after count", and then itself after a tab. A commit is described only where it comes first.
    NSMutableDictionary<NSString *, NSNumber *> *places = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *facts;
    int32_t now = -1;
    BOOL head = YES;
    const char *at = output.bytes, *end = at + output.length;
    while (at < end) @autoreleasepool {
        const char *stop = memchr(at, '\n', end - at) ?: end;
        if (*at == '\t') {
            if (facts) { [b->_commits addObject:[MGGitCommit facts:facts]]; facts = nil; }
            [b->_lines appendBytes:&now length:sizeof now];
            head = YES;
        } else {
            const char *space = memchr(at, ' ', stop - at) ?: stop;
            if (head) {
                NSString *name = [[NSString alloc] initWithBytes:at length:space - at encoding:NSASCIIStringEncoding] ?: @"";
                NSNumber *known = places[name];
                if (known) now = known.intValue;
                else if (strspn(at, "0") >= (size_t)(space - at)) now = -1;
                else { now = (int32_t)places.count; places[name] = @(now); facts = [@{ @"id": name } mutableCopy]; }
                head = NO;
            } else if (facts) {
                NSString *name = [[NSString alloc] initWithBytes:at length:space - at encoding:NSASCIIStringEncoding];
                if (name && space < stop) facts[name] = MGUTF8([NSData dataWithBytes:space + 1 length:stop - space - 1]);
            }
        }
        at = stop + 1;
    }
    return b;
}

+ (instancetype)of:(NSString *)path git:(MGGit *)git error:(NSError **)error {
    MGGitSpace *past = [MGGitSpace at:path];
    if (past && !(git = [past ready:error])) return nil;
    if (!git) git = [[MGGit alloc] initWithPlace:[MGGitPlace find:path.stringByDeletingLastPathComponent] program:MGGitProgram.find trust:MGGitTrust.shared];
    NSString *inside = past ? [past inside:path] : [git.place relative:path];
    if (!inside.length) { if (error) *error = MGGitError(MGGitUnknown, nil); return nil; }
    NSMutableArray *words = [MGWords(@"blame --porcelain -w --no-textconv --encoding=UTF-8") mutableCopy];
    if (past) [words addObject:past.commit];
    [words addObjectsFromArray:@[@"--", inside]];
    NSError *e;
    NSData *output = [[git ask:words] run:&e];
    if (output) return [self parse:output];
    if (e.code == MGGitUnknown && (MGHas(e.gitDetails, @"no such path") || MGHas(e.gitDetails, @"no such ref"))) e = MGError(L(@"Git does not keep any version of this file yet."));
    if (error) *error = e;
    return nil;
}

- (NSUInteger)count { return _lines.length / sizeof(int32_t); }
- (MGGitCommit *)commitOf:(NSUInteger)line {
    int32_t place = line < self.count ? ((const int32_t *)_lines.bytes)[line] : -1;
    return place < 0 ? nil : _commits[(NSUInteger)place];
}
@end
