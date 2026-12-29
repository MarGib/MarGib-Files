#import "MGGitFind.h"
#import "MGGitParts.h"
#import "MGGitSpace.h"
#import "MGLocalization.h"
#import "MGTools.h"

@implementation MGGitHit
enum { Before = 40, Shown = 300, Longest = 1 << 20 };

/// `column` counts bytes, from 0.
+ (instancetype)item:(MGItem *)item line:(NSUInteger)line column:(NSUInteger)column in:(NSData *)bytes text:(NSString *)text {
    MGGitHit *h = [self new];
    h->_item = item;
    h->_line = line;
    if (!line) return h;
    NSString *before = MGUTF8([bytes subdataWithRange:NSMakeRange(0, MIN(column, bytes.length))]), *all = MGUTF8(bytes);
    NSUInteger at = MIN(before.length, all.length);
    NSRange place = [all rangeOfString:text options:NSCaseInsensitiveSearch | NSAnchoredSearch range:NSMakeRange(at, all.length - at)];
    if (place.location == NSNotFound) place = NSMakeRange(at, MIN(text.length, all.length - at));
    h->_column = at + 1;
    h->_length = place.length;
    NSUInteger from = 0;
    while (from < at && [NSCharacterSet.whitespaceCharacterSet characterIsMember:[all characterAtIndex:from]]) from++;
    BOOL cut = at - from > Before + 10;
    if (cut) from = at - Before;
    NSRange shown = [all rangeOfComposedCharacterSequencesForRange:NSMakeRange(from, MIN(all.length - from, Shown))];
    h->_text = [cut ? @"…" : @"" stringByAppendingString:[all substringWithRange:shown]];
    h->_found = NSIntersectionRange(NSMakeRange(at - shown.location + cut, place.length), NSMakeRange(0, h->_text.length));
    return h;
}
@end

@implementation MGGitFind

static BOOL Says(NSError *e, NSError **error) { if (error) *error = [MGGitSpace said:e]; return NO; }

/// "Żó." becomes "[Żż][óÓ]\\.". With its own option for this Git needs 40 seconds instead of 0.1 for 200 000 lines in one file, because
/// the library of macOS then starts again at every line that was found.
static NSString *AnyCase(NSString *text) {
    NSMutableString *all = [NSMutableString string];
    [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByComposedCharacterSequences usingBlock:^(NSString *c, NSRange r, NSRange around, BOOL *stop) {
        NSString *small = c.lowercaseString, *large = c.uppercaseString;
        if (![small isEqualToString:large] && small.length == 1 && large.length == 1) [all appendFormat:@"[%@%@]", small, large];
        else if (c.length == 1 && [c characterAtIndex:0] < 128 && ispunct([c characterAtIndex:0])) [all appendFormat:@"\\%@", c];
        else [all appendString:c];
    }];
    return all;
}

+ (BOOL)find:(NSString *)text name:(NSString *)name in:(NSString *)folder git:(MGGit *)git most:(NSUInteger)most
        stop:(MGGitStop)stop found:(void (^)(NSArray<MGGitHit *> *))found error:(NSError **)error {
    MGGitSpace *past = [MGGitSpace at:folder];
    NSString *inside = past ? [past inside:folder] : @"";
    if (past) { if (!(git = [past ready:error])) return NO; }
    else {
        if (!git) git = [[MGGit alloc] initWithPlace:[MGGitPlace find:folder] program:MGGitProgram.find trust:MGGitTrust.shared];
        inside = [git.place relative:folder];
        if (!inside) return Says(nil, error);
    }
    NSArray *paths = inside.length ? @[@"--", inside] : @[@"--"];
    NSMutableArray<MGGitHit *> *batch = [NSMutableArray array];
    __block NSUInteger count = 0;
    __block CFAbsoluteTime sent = CFAbsoluteTimeGetCurrent();
    void (^send)(BOOL) = ^(BOOL now) {
        if (!batch.count || (!now && CFAbsoluteTimeGetCurrent() - sent < 0.15)) return;
        found(batch.copy);
        [batch removeAllObjects];
        sent = CFAbsoluteTimeGetCurrent();
    };
    /// From a path in the repository. nil when its name does not fit, or when it was deleted.
    MGItem *(^itemOf)(NSString *) = ^MGItem *(NSString *path) {
        if (name.length && ![MGTools name:path.lastPathComponent fits:name]) return nil;
        NSString *own = inside.length ? MGAfter(path, [inside stringByAppendingString:@"/"]) : path;
        if (!own.length) return nil;
        NSString *whole = MGJoined(folder, own);
        if (!past) return [MGItem itemAtPath:whole];
        MGItem *it = [MGItem itemWithName:whole.lastPathComponent directory:whole.stringByDeletingLastPathComponent folder:NO];
        it->isRemote = YES;
        return it;
    };
    NSError *e;

    if (!text.length) {
        if (past) {
            NSArray<MGItem *> *all = [past below:folder cancelled:stop error:error];
            if (!all) return NO;
            for (MGItem *it in all) {
                if (it->isFolder || (name.length && ![MGTools name:it->name fits:name])) continue;
                [batch addObject:[MGGitHit item:it line:0 column:0 in:nil text:nil]];
                if (++count >= most) break;
            }
            send(YES);
            return YES;
        }
        MGGitCall *call = [git ask:[MGWords(@"ls-files -z --cached --others --exclude-standard") arrayByAddingObjectsFromArray:paths]];
        call.stop = stop;
        NSData *list = [call run:&e];
        if (!list) return Says(e, error);
        // A file with a conflict is named once for each side, and what was deleted is still known to Git.
        for (NSString *path in [NSOrderedSet orderedSetWithArray:MGParts(list)]) @autoreleasepool {
            if (count >= most || (stop && stop())) break;
            MGItem *it = itemOf(path);
            if (!it || it->isFolder) continue;
            count++;
            [batch addObject:[MGGitHit item:it line:0 column:0 in:nil text:nil]];
            send(NO);
        }
        send(YES);
        return YES;
    }

    NSMutableArray *words = [MGWords(@"grep -n --column -I -z -E --no-color --no-textconv") mutableCopy];
    if (!past) [words addObject:@"--untracked"];
    if (git.program.major > 2 || git.program.minor >= 38) [words addObject:[NSString stringWithFormat:@"--max-count=%lu", (unsigned long)most]];
    [words addObjectsFromArray:@[@"-e", AnyCase(text.precomposedStringWithCanonicalMapping)]];
    if (past) [words addObject:past.commit];
    [words addObjectsFromArray:paths];
    // "path 0 line 0 column 0 text\n". The name of the version comes first, and a file can have a colon in its name as well.
    NSString *start = past ? [past.commit stringByAppendingString:@":"] : nil;
    NSMutableData *part = [NSMutableData data];
    __block int parts = 0;
    __block NSString *path, *last;
    __block MGItem *item;
    __block NSUInteger line = 0, column = 0;
    MGGitCall *call = [git ask:words];
    call.stop = ^BOOL { return count >= most || (stop && stop()); };
    call.received = ^(const char *bytes, NSUInteger length) {
        const char *end = bytes + length;
        while (bytes < end && count < most) @autoreleasepool {
            const char *mark = memchr(bytes, parts < 3 ? 0 : '\n', end - bytes);
            // A line can be as long as its file, but nobody reads all of it.
            if (part.length < Longest) [part appendBytes:bytes length:MIN((NSUInteger)((mark ?: end) - bytes), Longest - part.length)];
            if (!mark) return;
            bytes = mark + 1;
            if (!parts) { path = MGUTF8(part); if (start) path = MGAfter(path, start) ?: path; }
            else if (parts < 3) { [part appendBytes:"" length:1]; NSUInteger n = strtoul(part.bytes, NULL, 10); if (parts == 1) line = n; else column = n; }
            else {
                if (![path isEqualToString:last]) { last = path; item = itemOf(path); }
                if (item) { count++; [batch addObject:[MGGitHit item:item line:line column:column ? column - 1 : 0 in:part text:text]]; }
            }
            parts = (parts + 1) % 4;
            part.length = 0;
        }
        send(NO);
    };
    MGGitAnswer *answer = [call answer:&e];
    send(YES);
    if (count >= most) return YES;
    if (!answer) return Says(e, error);
    // 1 without a word means that there is nothing.
    return answer.code == 0 || (answer.code == 1 && !answer.errors.length) || Says(answer.problem, error);
}
@end
