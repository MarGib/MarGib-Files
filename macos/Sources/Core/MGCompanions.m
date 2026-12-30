#import "MGCompanions.h"
#import "MGFileOps.h"
#import "MGHistory.h"
#import "MGItem.h"
#import "MGLocalization.h"
#import "MGSubtitles.h"

@implementation MGCompanions

static NSSet<NSString *> *Raw(void) {
    static NSSet *set;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = [NSSet setWithObjects:@"raw", @"dng", @"cr2", @"cr3", @"nef", @"arw", @"orf", @"rw2", @"raf", nil]; });
    return set;
}

/// `a` and `b` have the same name and these endings.
static BOOL Pair(NSString *a, NSString *b) {
    NSSet *still = [NSSet setWithObjects:@"jpg", @"jpeg", @"heic", @"heif", nil], *side = [NSSet setWithObjects:@"aae", @"xmp", nil];
    for (int turn = 0; turn < 2; turn++) {
        NSString *x = turn ? b : a, *y = turn ? a : b;
        BOOL picture = [still containsObject:x] || [Raw() containsObject:x];
        if ([side containsObject:y] && (picture || [side containsObject:x] || [x isEqualToString:@"mov"])) return YES;
        if ([still containsObject:x] && ([Raw() containsObject:y] || [y isEqualToString:@"mov"])) return YES;
    }
    return NO;
}

+ (NSArray<NSString *> *)of:(NSString *)path {
    NSString *folder = path.stringByDeletingLastPathComponent, *own = path.lastPathComponent, *stem = own.stringByDeletingPathExtension, *ending = own.pathExtension.lowercaseString;
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    MGKind kind = [MGItem itemWithName:own directory:@"" folder:NO]->kind;
    if (kind != MGKindImage && kind != MGKindVideo) return found;
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:nil])
        if (![name isEqualToString:own] && [name.stringByDeletingPathExtension caseInsensitiveCompare:stem] == NSOrderedSame && Pair(ending, name.pathExtension.lowercaseString))
            [found addObject:[folder stringByAppendingPathComponent:name]];
    if (kind == MGKindVideo) {
        // Only those whose name begins with that of the film. A lonely file of another name is shown with the film, but is not its own.
        NSUInteger sure = 0;
        NSArray<NSString *> *files = [MGSubtitles filesFor:path sure:&sure];
        for (NSString *f in [files subarrayWithRange:NSMakeRange(0, sure)]) {
            NSString *name = f.lastPathComponent;
            if ([name rangeOfString:stem options:NSCaseInsensitiveSearch | NSAnchoredSearch].length && [name characterAtIndex:MIN(stem.length, name.length - 1)] == '.' && ![found containsObject:f]) [found addObject:f];
        }
    }
    [found sortUsingSelector:@selector(localizedStandardCompare:)];
    return found;
}

+ (NSString *)name:(NSString *)companion of:(NSString *)path renamed:(NSString *)name {
    NSString *old = companion.lastPathComponent;
    return [name.stringByDeletingPathExtension stringByAppendingString:[old substringFromIndex:MIN(old.length, path.lastPathComponent.stringByDeletingPathExtension.length)]];
}

+ (BOOL)rename:(NSString *)path to:(NSString *)name with:(NSArray<NSString *> *)companions action:(MGAction *)action error:(NSError **)error {
    NSMutableArray<NSArray<NSString *> *> *all = [NSMutableArray arrayWithObject:@[path, [path.stringByDeletingLastPathComponent stringByAppendingPathComponent:name]]];
    for (NSString *c in companions) [all addObject:@[c, [c.stringByDeletingLastPathComponent stringByAppendingPathComponent:[self name:c of:path renamed:name]]]];
    NSError *problem = nil;
    for (NSArray<NSString *> *pair in all) {
        if ((problem = [MGFileOps validateName:pair[1].lastPathComponent])) break;
        if ([MGFileOps exists:pair[1]] && ![MGFileOps isSameFile:pair[0] as:pair[1]]) { problem = MGPosixError(EEXIST, pair[1]); break; }
    }
    NSMutableArray<NSArray<NSString *> *> *done = [NSMutableArray array];
    if (!problem) for (NSArray<NSString *> *pair in all) {
        if (![MGFileOps rename:pair[0] to:pair[1] error:&problem]) break;
        problem = nil;
        [done addObject:pair];
    }
    if (!problem) {
        for (NSArray<NSString *> *pair in done) [action moved:pair[0] to:pair[1]];
        return YES;
    }
    for (NSArray<NSString *> *pair in done.reverseObjectEnumerator) [MGFileOps rename:pair[1] to:pair[0] error:nil];
    if (error) *error = problem;
    return NO;
}

/// The number at the end of a name, and where it begins; NSNotFound without one.
static NSUInteger NumberIn(NSString *name, long long *value) {
    NSUInteger at = name.length;
    while (at && [name characterAtIndex:at - 1] >= '0' && [name characterAtIndex:at - 1] <= '9' && name.length - at < 9) at--;
    if (at == name.length || !at || ![[NSCharacterSet characterSetWithCharactersInString:@" _-"] characterIsMember:[name characterAtIndex:at - 1]]) return NSNotFound;
    *value = [name substringFromIndex:at].longLongValue;
    return at;
}

+ (NSString *)next:(NSString *)name {
    long long number = 0;
    NSUInteger at = NumberIn(name, &number);
    if (at == NSNotFound) return [name stringByAppendingString:@" 2"];
    return [[name substringToIndex:at] stringByAppendingFormat:@"%0*lld", (int)(name.length - at), number + 1];
}

+ (NSString *)freeName:(NSString *)name in:(NSString *)folder {
    NSString *ending = name.pathExtension, *stem = name.stringByDeletingPathExtension;
    for (int i = 0; i < 10000; i++) {
        stem = [self next:stem];
        NSString *whole = ending.length ? [stem stringByAppendingPathExtension:ending] : stem;
        if (whole && ![MGFileOps exists:[folder stringByAppendingPathComponent:whole]]) return whole;
    }
    return nil;
}

+ (NSString *)clean:(NSString *)name {
    NSMutableString *s = [NSMutableString string];
    [name enumerateSubstringsInRange:NSMakeRange(0, name.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r, NSRange e, BOOL *stop) {
        unichar u = [c characterAtIndex:0];
        [s appendString:u < 32 || u == 127 ? @" " : [@"/\\:*?\"<>|" rangeOfString:c].length ? @"-" : c];
    }];
    NSString *clean = [s stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    while ([clean hasPrefix:@"."]) clean = [clean substringFromIndex:1];
    while ([clean hasSuffix:@"."]) clean = [clean substringToIndex:clean.length - 1];
    while (strlen(clean.fileSystemRepresentation ?: "") > 200) clean = [clean substringToIndex:[clean rangeOfComposedCharacterSequenceAtIndex:clean.length - 1].location];
    return clean;
}
@end
