#import "MGGitCare.h"
#import "MGGitUndo.h"
#import <copyfile.h>
#import <sys/stat.h>

static const off_t MostBytes = 2 << 20, MostTogether = 64 << 20;   // larger files are not searched for keys, nor more than so much in all
static const NSUInteger MostPatch = 2 << 20;
/// A short list of sure signs, because false alarms teach to pass over warnings. Git and this program both understand it.
static NSString *const Keys = @"-----BEGIN [A-Z ]*PRIVATE KEY-----|gh[pos]_[A-Za-z0-9]{36}|github_pat_[A-Za-z0-9]|AKIA[A-Z0-9]{16}";

#pragma mark - Parts of a file

typedef struct { NSUInteger old, oldCount, new, newCount, start, body, end, firstOld, firstNew; } Part;

@implementation MGGitPatch {
@public
    NSData *_bytes;
    NSUInteger _head;      // where the first part begins
    NSMutableData *_parts;
}
- (NSUInteger)count { return _parts.length / sizeof(Part); }
- (const Part *)parts { return _parts.bytes; }
- (void)first:(NSUInteger)part old:(NSUInteger *)old new:(NSUInteger *)new { *old = self.parts[part].firstOld; *new = self.parts[part].firstNew; }
- (BOOL)isLike:(MGGitPatch *)other { return [_bytes isEqualToData:other->_bytes]; }

+ (instancetype)parse:(NSData *)bytes of:(MGGitChange *)change {
    MGGitPatch *patch = [self new];
    patch->_change = change;
    patch->_bytes = bytes;
    patch->_parts = [NSMutableData data];
    const char *all = bytes.bytes, *at = all, *end = all + bytes.length;
    NSUInteger oldLeft = 0, newLeft = 0;
    Part *now = NULL;
    while (at < end) {
        const char *stop = memchr(at, '\n', end - at) ?: end - 1;
        if (!oldLeft && !newLeft && end - at > 4 && !memcmp(at, "@@ -", 4)) {
            Part p = { .oldCount = 1, .newCount = 1, .start = at - all, .body = stop + 1 - all };
            char *next;
            p.old = strtoul(at + 4, &next, 10);
            if (*next == ',') p.oldCount = strtoul(next + 1, &next, 10);
            if (strncmp(next, " +", 2)) return nil;
            p.new = strtoul(next + 2, &next, 10);
            if (*next == ',') p.newCount = strtoul(next + 1, &next, 10);
            oldLeft = p.oldCount;
            newLeft = p.newCount;
            if (!patch.count) patch->_head = p.start;
            [patch->_parts appendBytes:&p length:sizeof p];
            now = (Part *)patch->_parts.mutableBytes + patch.count - 1;
        } else if (now) {
            BOOL isFirst = !now->firstOld && !now->firstNew;
            if (*at == '-' && oldLeft) { if (isFirst) now->firstOld = now->old + now->oldCount - oldLeft; oldLeft--; }
            else if (*at == '+' && newLeft) { if (isFirst) now->firstNew = now->new + now->newCount - newLeft; newLeft--; }
            else if (*at == ' ') { oldLeft -= oldLeft > 0; newLeft -= newLeft > 0; }
            now->end = stop + 1 - all;
        }
        at = stop + 1;
    }
    patch.chosen = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(0, patch.count)];
    return patch.count ? patch : nil;
}

/// The patch with only the chosen parts.
- (NSData *)chosenBytes {
    NSMutableData *all = [[_bytes subdataWithRange:NSMakeRange(0, _head)] mutableCopy];
    long missing = 0;   // lines that the parts left out would have added
    for (NSUInteger i = 0; i < self.count; i++) {
        Part p = self.parts[i];
        if (![_chosen containsIndex:i]) { missing += (long)p.newCount - (long)p.oldCount; continue; }
        // Git looks for the place at the second number, and text that repeats would mislead it.
        [all appendData:[[NSString stringWithFormat:@"@@ -%lu,%lu +%ld,%lu @@\n", p.old, p.oldCount, (long)p.new - missing, p.newCount] dataUsingEncoding:NSUTF8StringEncoding]];
        [all appendData:[_bytes subdataWithRange:NSMakeRange(p.body, p.end - p.body)]];
    }
    return all;
}
@end

@implementation MGGit (Care)

#pragma mark - Keys

+ (BOOL)hasKey:(NSString *)text {
    static NSRegularExpression *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ keys = [NSRegularExpression regularExpressionWithPattern:Keys options:0 error:nil]; });
    return text && [keys firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
}

- (NSSet<NSString *> *)withKeys:(NSArray<MGGitChange *> *)changes error:(NSError **)error {
    NSMutableSet *found = [NSMutableSet set];
    NSMutableDictionary<NSString *, MGGitChange *> *known = [NSMutableDictionary dictionary];
    off_t left = MostTogether;
    for (MGGitChange *c in changes) {
        NSString *path = MGJoined(self.place.root, c.path);
        struct stat st;
        // Reading what is only in the cloud would download it.
        if (c.sign == MGSignDeleted || lstat(path.fileSystemRepresentation, &st) || !S_ISREG(st.st_mode) || st.st_size > MIN(MostBytes, left) || st.st_flags & SF_DATALESS) continue;
        left -= st.st_size;
        if (!c.isUntracked) { known[c.path] = c; continue; }
        NSData *bytes = [NSData dataWithContentsOfFile:path];
        if (bytes && !memchr(bytes.bytes, 0, MIN(bytes.length, 8000u)) && [MGGit hasKey:MGUTF8(bytes)]) [found addObject:c.path];
    }
    if (!known.count) return found;
    NSString *base = [self known:error];
    if (!base) return nil;
    NSArray<NSString *> *names = known.allKeys;
    for (NSUInteger at = 0; at < names.count; at += 500) {   // many names do not fit in one command
        NSArray *some = [names subarrayWithRange:NSMakeRange(at, MIN(500u, names.count - at))];
        NSData *output = [[self ask:[[MGWords([MGGitDiffOptions stringByAppendingString:@" --name-only -z"]) arrayByAddingObjectsFromArray:@[[@"-G" stringByAppendingString:Keys], base, @"--"]] arrayByAddingObjectsFromArray:some]] run:error];
        if (!output) return nil;
        for (NSString *path in MGParts(output)) {   // it may also be a line that was removed
            MGGitDiff *diff = known[path] ? [self diff:known[path] versions:@[base] error:error] : nil;
            for (MGDiffLine *line in diff.lines) if (line.kind == MGLineAdded && [MGGit hasKey:line.text]) { [found addObject:path]; break; }
        }
    }
    return found;
}

/// The last commit, or nothing at all before the first one.
- (NSString *)known:(NSError **)error {
    NSString *head = [self targetOf:@"HEAD^{commit}" error:error];
    return head.length ? @"HEAD" : head ? [self nothing:error] : nil;
}

#pragma mark - Files to ignore

static NSString *Escaped(NSString *name) {
    NSMutableString *all = [NSMutableString string];
    NSUInteger end = name.length;
    while (end && [name characterAtIndex:end - 1] == ' ') end--;   // spaces at the end would be left out
    for (NSUInteger i = 0; i < name.length; i++) {
        unichar c = [name characterAtIndex:i];
        if (i >= end || (c < 128 && strchr("\\*?[]", c))) [all appendString:@"\\"];
        [all appendFormat:@"%C", c];
    }
    return all;
}
+ (NSString *)patternFor:(NSString *)path { return [@"/" stringByAppendingString:Escaped(path)]; }
+ (NSString *)patternForEndingOf:(NSString *)path { return path.pathExtension.length ? [@"*." stringByAppendingString:Escaped(path.pathExtension)] : nil; }

- (BOOL)ignore:(NSString *)pattern error:(NSError **)error {
    // A line cannot hold the end of a line.
    if (!pattern.length || [pattern rangeOfCharacterFromSet:NSCharacterSet.newlineCharacterSet].length) { if (error) *error = [self errorFor:MGGitUnknown details:nil]; return NO; }
    NSString *path = MGJoined(self.place.root, @".gitignore");
    int fd = open(path.fileSystemRepresentation, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0644);
    if (fd < 0) { if (error) *error = MGPosixError(errno, path); return NO; }
    NSFileHandle *file = [[NSFileHandle alloc] initWithFileDescriptor:fd closeOnDealloc:YES];
    NSData *old = [file readDataToEndOfFileAndReturnError:error];
    if (!old) return NO;
    NSString *text = MGUTF8(old), *end = MGHas(text, @"\r\n") ? @"\r\n" : @"\n";
    for (NSString *line in MGSplit(text, @"\n", NSUIntegerMax)) if ([MGBefore(line, @"\r") ?: line isEqualToString:pattern]) return YES;
    // NSString takes "\r\n" for one sign, so the end is looked at as bytes.
    BOOL isEnded = !old.length || ((const char *)old.bytes)[old.length - 1] == '\n';
    return [file writeData:[[NSString stringWithFormat:@"%@%@%@", isEnded ? @"" : end, pattern, end] dataUsingEncoding:NSUTF8StringEncoding] error:error];
}

- (BOOL)keeps:(NSString *)path { return [[self ask:@[@"ls-files", @"-z", @"--", path]] run:nil].length > 0; }
- (BOOL)stopKeeping:(NSArray<NSString *> *)paths error:(NSError **)error { return [[self act:@"rm --quiet --cached --force" on:paths] run:error] != nil; }

#pragma mark - Descriptions

- (NSArray<NSString *> *)messages:(NSError **)error {
    NSString *mail, *head = [self targetOf:@"HEAD^{commit}" error:error];
    if (!head) return nil;
    if (!head.length || ![self authorName:&mail] || !mail.length) return @[];
    NSData *output = [[self ask:[MGWords(@"log -z --max-count=20 --no-show-signature --no-color --encoding=UTF-8 --fixed-strings --format=%B") arrayByAddingObjectsFromArray:@[[NSString stringWithFormat:@"--author=<%@>", mail], @"HEAD", @"--"]]] run:error];
    if (!output) return nil;
    NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSet];
    for (NSString *text in MGParts(output)) if (MGTrimmed(text).length) [all addObject:MGTrimmed(text)];
    return all.array;
}

- (NSString *)template:(NSError **)error {
    MGGitAnswer *answer = [[self ask:MGWords(@"config --type=path --get commit.template")] answer:error];
    NSString *path = answer && !answer.code ? [MGUTF8(answer.output) stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet] : nil;
    NSData *text = path.length ? MGSmallFile(MGJoined(self.place.root, path)) : nil;
    return text.length ? MGUTF8(text) : nil;
}
+ (NSString *)withoutComments:(NSString *)text {
    NSMutableArray *all = [NSMutableArray array];
    for (NSString *line in MGSplit(text, @"\n", NSUIntegerMax)) if (!MGAfter(line, @"#")) [all addObject:line];
    return MGTrimmed([all componentsJoinedByString:@"\n"]);
}

#pragma mark - Commits

- (MGGitPatch *)patch:(MGGitChange *)change error:(NSError **)error {
    if (change.sign != MGSignChanged || change.from || change.isPartlyPrepared || change.isFolder) return nil;
    // The settings of the user can leave the prefixes out, and join parts that are near each other.
    MGGitCall *call = [self ask:[MGWords([MGGitDiffOptions stringByAppendingString:@" --unified=3 --inter-hunk-context=0 --src-prefix=a/ --dst-prefix=b/ HEAD --"]) arrayByAddingObject:change.path]];
    call.most = MostPatch;
    MGGitAnswer *answer = [call answer:error];
    if (answer.code && !answer.isCut && error) *error = answer.problem;
    if (!answer || answer.code || answer.isCut) return nil;
    return [MGGitPatch parse:answer.output of:change];
}

- (MGGitLast)last:(NSString **)message error:(NSError **)error {
    NSString *head = [self targetOf:@"HEAD^{commit}" error:error];
    if (!head.length) return head ? MGGitLastNone : MGGitLastUnknown;
    NSData *output = [[self ask:@[@"log", @"--max-count=1", @"--no-show-signature", @"--no-color", @"--encoding=UTF-8", @"--format=%P%n%B", head, @"--"]] run:error];
    NSString *parents, *words;
    if (!output || !MGCut(MGUTF8(output), @"\n", NO, &parents, &words)) return MGGitLastUnknown;
    if (message) *message = MGTrimmed(words);
    return MGHas(parents, @" ") ? MGGitLastMerge : [self isSent:head] ? MGGitLastSent : MGGitLastFree;
}

- (BOOL)commit:(NSArray<MGGitChange *> *)whole parts:(NSArray<MGGitPatch *> *)parts message:(NSString *)message amend:(BOOL)amend error:(NSError **)error {
    MGGitLast last = amend ? [self last:NULL error:error] : MGGitLastFree;
    if (last != MGGitLastFree) {
        if (last && error) *error = [self errorFor:last == MGGitLastSent ? MGGitSentAlready : MGGitUnknown details:nil];
        return NO;
    }
    // Git keeps them no more, but they are still on the disk, where a commit would find them again.
    NSMutableArray *dropped = [NSMutableArray array], *kept = [NSMutableArray array], *all = [NSMutableArray array];
    for (MGGitChange *c in whole) {
        [all addObjectsFromArray:c.paths];
        if (c.sign == MGSignDeleted && [MGFileOps exists:MGJoined(self.place.root, c.path)]) [dropped addObject:c.path];
        else [kept addObjectsFromArray:c.paths];
    }
    if (!parts.count && !amend && !dropped.count) return [self commit:whole message:message error:error];
    if (![self checkFinished:error]) return NO;
    if (!MGTrimmed(message).length || !(amend || whole.count || parts.count)) { if (error) *error = [self errorFor:MGGitUnknown details:nil]; return NO; }
    NSMutableArray *command = [MGWords(@"-c user.useConfigOnly=true commit --quiet --cleanup=whitespace") mutableCopy];
    if (amend) [command addObject:@"--amend"];
    [command addObject:[@"--message=" stringByAppendingString:message]];
    MGGitDid what = amend ? MGGitDidAmend : MGGitDidCommit;
    if (!whole.count && !parts.count) {
        [command addObject:@"--only"];
        return [self record:what more:nil error:error by:^BOOL(NSError **e) { return [[self act:command] run:e] != nil; }];
    }
    if (![self check:YES error:error]) return NO;

    NSMutableData *patches = [NSMutableData data];
    for (MGGitPatch *shown in parts) {
        MGGitPatch *now = [self patch:shown.change error:error];
        if (!now || ![now isLike:shown]) {
            if (error && !*error) *error = [NSError errorWithDomain:MGGitDomain code:MGGitMeanwhile userInfo:@{ @"files": @[shown.change.path] }];
            return NO;
        }
        [patches appendData:shown.chosenBytes];
        [all addObject:shown.change.path];
    }

    // The state of the last commit, made from the usual list, so that Git need not read all files again.
    NSString *index = MGJoined(self.place.own, @"margib-index");
    MGGitCall *(^with)(MGGitCall *) = ^(MGGitCall *call) { call.surroundings = @{ @"GIT_INDEX_FILE": index }; return call; };
    void (^tidy)(void) = ^{ unlink(index.fileSystemRepresentation); unlink([index stringByAppendingString:@".lock"].fileSystemRepresentation); };
    tidy();
    copyfile(MGJoined(self.place.own, @"index").fileSystemRepresentation, index.fileSystemRepresentation, NULL, COPYFILE_DATA | COPYFILE_CLONE);
    NSString *base = [self known:error];
    BOOL done = base && [with([self act:[base isEqualToString:@"HEAD"] ? MGWords(@"read-tree -m HEAD") : MGWords(@"read-tree --empty")]) run:error];
    if (done && kept.count) done = [with([self act:@"add --force" on:kept]) run:error] != nil;
    if (done && dropped.count) done = [with([self act:@"rm --quiet --cached --force" on:dropped]) run:error] != nil;
    if (done && patches.length) {
        MGGitCall *apply = with([self act:MGWords(@"apply --cached --whitespace=nowarn -")]);
        apply.input = patches;
        done = [apply run:error] != nil;
    }
    if (done) done = [self record:what more:nil error:error by:^BOOL(NSError **e) { return [with([self act:command]) run:e] != nil; }];
    tidy();
    // Otherwise the usual list would seem to take the recorded parts back.
    return done && [[self act:@"reset --quiet" on:all] run:error];
}
@end
