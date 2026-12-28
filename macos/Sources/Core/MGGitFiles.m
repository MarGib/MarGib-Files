#import "MGGitParts.h"
#import <sys/stat.h>

/// Without the last option Git runs programs from the settings of repositories inside of this one.
static NSString *const Status = @"status --porcelain=v2 -z --branch --untracked-files=normal --ignore-submodules=dirty";
static NSString *const FromInput = @"--pathspec-from-file=- --pathspec-file-nul";
NSString *const MGGitDiffOptions = @"diff --no-ext-diff --no-textconv --no-color --find-renames --ignore-submodules=dirty --submodule=short";
static const NSTimeInterval Limit = 10;
static const NSUInteger MostNew = 10000;        // new files are listed one by one only up to this number
static const NSUInteger MostLines = 5000, MostBytes = 2 << 20;   // a view of changes stops at the first of these
static const NSUInteger MostWhole = 200000, MostWholeBytes = 10 << 20;   // and one with everything around them at these
static const off_t Large = 50 << 20;            // GitHub refuses files over 100 MB, and even half of it is rarely meant

NSArray<NSString *> *MGWords(NSString *text) { return [text componentsSeparatedByString:@" "]; }

#pragma mark - Status

@implementation MGGitChange
- (instancetype)init { self = [super init]; _added = _removed = -1; return self; }
+ (instancetype)code:(NSString *)code link:(BOOL)isLink path:(NSString *)path from:(NSString *)from {
    MGGitChange *c = [self new];
    c.isFolder = isLink || MGBefore(path, @"/");
    c.path = MGBefore(path, @"/") ?: path;
    c.from = from;
    unichar a = [code characterAtIndex:0], b = code.length > 1 ? [code characterAtIndex:1] : 0;
    c.isUntracked = a == '?';
    c.isPartlyPrepared = b && a != '.' && b != '.';
    c.sign = a == 'U' && !b ? MGSignConflict : a == '?' ? MGSignNew : a == 'D' || b == 'D' ? MGSignDeleted : from ? MGSignRenamed
        : a == 'A' || a == 'C' || b == 'A' || b == 'C' ? MGSignNew : MGSignChanged;
    return c;
}
- (NSArray *)paths { return _from ? @[_from, _path] : @[_path]; }
- (BOOL)canRestore { return _sign != MGSignNew && !_isFolder; }
- (NSString *)description { return [NSString stringWithFormat:@"%@ %@", MGSignLetter(_sign), _path]; }
@end

@implementation MGGitSigns {
@public
    BOOL _allNew;
    NSMutableDictionary<NSString *, NSNumber *> *_names;
}
- (BOOL)isEmpty { return !_allNew && !_names.count; }
- (MGSign)signOf:(NSString *)name {
    NSNumber *sign = _names[name.precomposedStringWithCanonicalMapping];
    return sign ? sign.intValue : _allNew ? MGSignNew : MGSignNone;
}
@end

@implementation MGGitStatus

+ (instancetype)parse:(NSData *)output {
    MGGitStatus *s = [self new];
    s->_ahead = s->_behind = -1;
    NSMutableArray *changes = [NSMutableArray array];
    NSArray<NSString *> *lines = MGParts(output);
    for (NSUInteger i = 0; i < lines.count; i++) {
        NSString *line = lines[i];
        NSArray<NSString *> *w;
        MGGitChange *c = nil;
        switch (line.length ? [line characterAtIndex:0] : 0) {
            case '#': [s header:line]; break;
            case '1': if ((w = MGSplit(line, @" ", 9)).count == 9 && w[1].length == 2) c = [MGGitChange code:w[1] link:MGAfter(w[2], @"S") != nil path:w[8] from:nil]; break;
            case '2': {
                NSString *from = ++i < lines.count ? lines[i] : nil;
                if ((w = MGSplit(line, @" ", 10)).count == 10 && w[1].length == 2) c = [MGGitChange code:w[1] link:MGAfter(w[2], @"S") != nil path:w[9] from:MGAfter(w[8], @"R") ? from : nil];
                break;
            }
            case 'u': if ((w = MGSplit(line, @" ", 11)).count == 11) c = [MGGitChange code:@"U" link:MGAfter(w[2], @"S") != nil path:w[10] from:nil]; break;
            case '?': if (line.length > 2) c = [MGGitChange code:@"?" link:NO path:[line substringFromIndex:2] from:nil]; break;
            default: break;   // lines of an unknown kind are passed over, as Git asks
        }
        if (c) [changes addObject:c];
    }
    s->_changes = changes;
    return s;
}

- (void)header:(NSString *)line {
    NSString *name, *value;
    if (!MGCut(MGAfter(line, @"# branch."), @" ", NO, &name, &value)) return;
    if ([name isEqualToString:@"oid"]) _commit = MGAfter(value, @"(") ? nil : value;
    else if ([name isEqualToString:@"head"]) _branch = [value isEqualToString:@"(detached)"] ? nil : value;
    else if ([name isEqualToString:@"upstream"]) _upstream = value;
    else if ([name isEqualToString:@"ab"]) {
        long ahead, behind;
        if (sscanf(value.UTF8String, "+%ld -%ld", &ahead, &behind) == 2) { _ahead = ahead; _behind = behind; }
    }
}

- (MGGitSigns *)signsIn:(NSString *)folder {
    MGGitSigns *signs = [MGGitSigns new];
    signs->_names = [NSMutableDictionary dictionary];
    NSString *inside = folder.length ? [folder.precomposedStringWithCanonicalMapping stringByAppendingString:@"/"] : @"";
    for (MGGitChange *c in _changes) {
        if (c.isFolder && c.isUntracked && MGAfter(inside, [c.path.precomposedStringWithCanonicalMapping stringByAppendingString:@"/"])) signs->_allNew = YES;
        for (NSString *path in c.paths) {
            NSString *whole = path.precomposedStringWithCanonicalMapping, *rest = inside.length ? MGAfter(whole, inside) : whole, *name;
            if (!rest.length) continue;
            BOOL isHere = !MGCut(rest, @"/", NO, &name, NULL);
            if (isHere) name = rest;
            // What is gone has no row, and the old name neither.
            if (isHere && (c.sign == MGSignDeleted || path != c.path)) continue;
            MGSign sign = isHere || c.sign == MGSignConflict ? c.sign : MGSignInside;
            if (sign > signs->_names[name].intValue) signs->_names[name] = @(sign);
        }
    }
    return signs;
}

- (instancetype)with:(NSArray<MGGitChange *> *)changes partial:(BOOL)isPartial {
    MGGitStatus *s = [MGGitStatus new];
    s->_branch = _branch; s->_commit = _commit; s->_upstream = _upstream; s->_ahead = _ahead; s->_behind = _behind;
    s->_changes = changes; s->_isPartial = isPartial;
    return s;
}
@end

#pragma mark - Differences

@implementation MGGitLine
+ (instancetype)kind:(MGGitLineKind)kind old:(NSUInteger)old new:(NSUInteger)new text:(NSString *)text {
    MGGitLine *line = [self new];
    line->_kind = kind; line->_old = old; line->_new = new; line->_text = text;
    return line;
}
@end

/// Calls `take` for every line without its end; NO stops.
static void EachLine(NSData *data, BOOL (^take)(const char *line, NSUInteger length)) {
    const char *at = data.bytes, *end = at + data.length;
    while (at < end) {
        const char *stop = memchr(at, '\n', end - at) ?: end;
        if (!take(at, stop - at)) return;
        at = stop + 1;
    }
}
static NSString *TextOf(const char *line, NSUInteger length) { return MGUTF8([NSData dataWithBytes:line length:length]); }

/// "-12,7", where a missing length is one line.
static BOOL Range(NSString *word, NSString *sign, NSUInteger *start, NSUInteger *count) {
    int from = 0, lines = 1;
    if (sscanf(MGAfter(word, sign).UTF8String ?: "", "%d,%d", &from, &lines) < 1 || from < 0 || lines < 0) return NO;
    *start = from; *count = lines;
    return YES;
}

@implementation MGGitDiff

+ (instancetype)parse:(NSData *)output { return [self parse:output most:MostLines]; }
+ (instancetype)parse:(NSData *)output most:(NSUInteger)most {
    MGGitDiff *diff = [self new];
    NSMutableArray *lines = [NSMutableArray array];
    // Lines that are still to come in this part, and the numbers of the next ones, before and after.
    __block NSUInteger oldLeft = 0, newLeft = 0, old = 0, new = 0;
    EachLine(output, ^BOOL(const char *line, NSUInteger length) {
        if (lines.count >= most) { diff.isCut = YES; return NO; }
        if (!oldLeft && !newLeft) {
            if (length > 3 && !memcmp(line, "@@ ", 3)) {
                NSArray *w = MGSplit(TextOf(line, length), @" ", 4);
                if (w.count == 4 && Range(w[1], @"-", &old, &oldLeft) && Range(w[2], @"+", &new, &newLeft) && lines.count) [lines addObject:[MGGitLine kind:MGGitGap old:0 new:0 text:@""]];
            } else if (length > 13 && !memcmp(line, "Binary files ", 13)) diff.isBinary = YES;
            return YES;
        }
        char sign = length ? *line : 0;
        // The rest is "\ No newline at end of file".
        if (sign != ' ' && sign != '+' && sign != '-') return YES;
        NSUInteger before = 0, after = 0;
        if (sign != '+') { before = old++; if (oldLeft) oldLeft--; }
        if (sign != '-') { after = new++; if (newLeft) newLeft--; }
        [lines addObject:[MGGitLine kind:sign == ' ' ? MGGitSame : sign == '+' ? MGGitAdded : MGGitRemoved old:before new:after text:TextOf(line + 1, length - 1)]];
        return YES;
    });
    diff.lines = lines;
    return diff;
}

/// A whole file as new.
+ (instancetype)added:(NSString *)path error:(NSError **)error {
    MGGitDiff *diff = [self new];
    diff.lines = @[];
    struct stat st;
    NSMutableData *bytes = [NSMutableData dataWithLength:MostBytes + 1];
    if (lstat(path.fileSystemRepresentation, &st)) { if (error) *error = MGPosixError(errno, path); return nil; }
    ssize_t size = 0;
    if (S_ISLNK(st.st_mode)) size = readlink(path.fileSystemRepresentation, bytes.mutableBytes, MAXPATHLEN);
    else if (S_ISREG(st.st_mode)) {
        int fd = open(path.fileSystemRepresentation, O_RDONLY | O_CLOEXEC);
        if (fd < 0) { if (error) *error = MGPosixError(errno, path); return nil; }
        for (ssize_t part = 1; part > 0 && size <= (ssize_t)MostBytes; size += MAX(part, 0)) part = read(fd, (char *)bytes.mutableBytes + size, MostBytes + 1 - size);
        close(fd);
    }
    bytes.length = MAX(size, 0);
    // Git tells text from the rest by a zero in the first 8000 bytes too.
    if (memchr(bytes.bytes, 0, MIN(bytes.length, 8000u))) { diff.isBinary = YES; diff.sizeAfter = st.st_size; return diff; }
    diff.isCut = bytes.length > MostBytes;
    if (diff.isCut) bytes.length = MostBytes;
    NSMutableArray *lines = [NSMutableArray array];
    EachLine(bytes, ^BOOL(const char *line, NSUInteger length) {
        if (lines.count == MostLines) { diff.isCut = YES; return NO; }
        [lines addObject:[MGGitLine kind:MGGitAdded old:0 new:lines.count + 1 text:TextOf(line, length)]];
        return YES;
    });
    diff.lines = lines;
    return diff;
}
@end

#pragma mark - Versions

@implementation MGGit (Versions)

- (NSString *)nothing:(NSError **)error {
    NSData *name = [[self ask:MGWords(@"hash-object -t tree --stdin")] run:error];
    return name ? MGTrimmed(MGUTF8(name)) : nil;
}

- (int64_t)sizeOf:(NSString *)path in:(NSString *)version {
    return MGUTF8([[self ask:@[@"cat-file", @"-s", [NSString stringWithFormat:@"%@:%@", version, path]]] run:nil]).longLongValue;
}

- (MGGitDiff *)diff:(MGGitChange *)change versions:(NSArray<NSString *> *)versions error:(NSError **)error { return [self diff:change options:nil versions:versions error:error]; }
- (MGGitDiff *)diff:(MGGitChange *)change options:(NSArray<NSString *> *)options versions:(NSArray<NSString *> *)versions error:(NSError **)error {
    MGGitCall *call = [self ask:[[[[MGWords(MGGitDiffOptions) arrayByAddingObjectsFromArray:options ?: @[]] arrayByAddingObjectsFromArray:versions] arrayByAddingObject:@"--"] arrayByAddingObjectsFromArray:change.paths]];
    BOOL whole = options.count > 0;
    call.most = whole ? MostWholeBytes : MostBytes;
    NSData *output = [call run:error];
    if (!output) return nil;
    MGGitDiff *diff = [MGGitDiff parse:output most:whole ? MostWhole : MostLines];
    if (output.length >= call.most) diff.isCut = YES;
    return diff;
}
@end

#pragma mark - Work with files

@implementation MGGit (Files)

- (MGGitStatus *)status:(NSString *)folder error:(NSError **)error {
    enum { Pause = 300 };   // seconds until a slow repository is tried as a whole again
    NSError *problem;
    MGGitCall *call;
    NSData *output;
    BOOL slow = self.slowUntil > CFAbsoluteTimeGetCurrent();
    if (!slow) {
        call = [self ask:MGWords(Status)];
        call.limit = Limit;
        output = [call run:&problem];
        if (output) return [MGGitStatus parse:output];
        slow = [problem.domain isEqualToString:MGGitDomain] && problem.code == MGGitTooLong;
        if (slow) self.slowUntil = CFAbsoluteTimeGetCurrent() + Pause;
    }
    if (slow) {
        call = [self ask:[MGWords(Status) arrayByAddingObjectsFromArray:@[@"--", folder.length ? folder : @"."]]];
        call.limit = Limit;
        MGGitStatus *part = (output = [call run:&problem]) ? [MGGitStatus parse:output] : nil;
        if (part) return [part with:part.changes partial:YES];
    }
    if (error) *error = problem;
    return nil;
}

- (BOOL)refresh:(NSError **)error { return [[self act:MGWords(Status)] run:error] != nil; }

/// Those of the paths that an ignore rule fits. For each path Git goes through the whole index to see whether it knows the
/// file, so `quick` leaves that out.
- (NSArray<NSString *> *)ignored:(NSArray<NSString *> *)paths quick:(BOOL)quick error:(NSError **)error {
    if (!paths.count) return @[];
    MGGitCall *call = [self ask:MGWords(quick ? @"check-ignore -z --stdin --no-index" : @"check-ignore -z --stdin")];
    call.notLiteral = YES;
    call.limit = Limit;
    call.names = paths;
    MGGitAnswer *answer = [call answer:error];
    if (!answer || answer.code == 0) return answer ? MGParts(answer.output) : nil;
    if (answer.code == 1) return @[];   // there are none
    if (error) *error = answer.problem;
    return nil;
}

- (NSSet<NSString *> *)ignoredIn:(NSString *)folder names:(NSArray<NSString *> *)names error:(NSError **)error {
    // With a dot in front no name looks like an instruction for Git.
    NSString *start = folder.length ? [NSString stringWithFormat:@"./%@/", folder] : @"./";
    BOOL composes = self.place.config.composesNames;
    NSMutableArray *paths = [NSMutableArray arrayWithCapacity:names.count];
    for (NSString *name in names) [paths addObject:[start stringByAppendingString:composes ? name.precomposedStringWithCanonicalMapping : name]];
    // A file that Git knows is not ignored, whatever the rules say. That is only asked about the few that a rule fits.
    NSArray *fitting = [self ignored:paths quick:YES error:error], *ignored = fitting ? [self ignored:fitting quick:NO error:error] : nil;
    if (!ignored) return nil;
    NSMutableSet *all = [NSMutableSet set];
    for (NSString *path in ignored) [all addObject:path.lastPathComponent.precomposedStringWithCanonicalMapping];
    return all;
}

- (MGGitStatus *)withNewFiles:(MGGitStatus *)status error:(NSError **)error {
    NSMutableArray<MGGitChange *> *rest = [NSMutableArray array], *folders = [NSMutableArray array];
    for (MGGitChange *c in status.changes) [c.isUntracked && c.isFolder ? folders : rest addObject:c];
    if (folders.count) {
        NSData *list = [[self ask:[[MGWords(@"ls-files --others --exclude-standard -z --") arrayByAddingObjectsFromArray:[folders valueForKey:@"path"]] copy]] run:error];
        if (!list) return nil;
        NSArray<NSString *> *files = MGParts(list);
        if (files.count > MostNew) [rest addObjectsFromArray:folders];
        else for (NSString *path in files) if (path.length) [rest addObject:[MGGitChange code:@"?" link:NO path:path from:nil]];
    }
    // By folder: what is in "new" comes before "new file".
    NSString *(^key)(MGGitChange *) = ^(MGGitChange *c) { return [c.path stringByReplacingOccurrencesOfString:@"/" withString:@"\x01"]; };
    [rest sortUsingComparator:^(MGGitChange *a, MGGitChange *b) { return [key(a) compare:key(b) options:NSLiteralSearch]; }];
    return [status with:rest partial:status.isPartial];
}

+ (BOOL)isSecret:(NSString *)name {
    name = name.lowercaseString;
    for (NSString *start in @[@".env", @"id_rsa", @"id_ed25519"]) if ([name hasPrefix:start]) return YES;
    for (NSString *end in @[@".pem", @".key", @".p12", @".pfx"]) if ([name hasSuffix:end]) return YES;
    return NO;
}

- (MGGitDoubt)doubt:(MGGitChange *)change {
    if (!change.isUntracked) return MGGitDoubtNone;
    if (change.isFolder) return MGGitDoubtFolder;
    if ([MGGit isSecret:change.path.lastPathComponent]) return MGGitDoubtSecret;
    struct stat st;
    return !lstat(MGJoined(self.place.root, change.path).fileSystemRepresentation, &st) && st.st_size >= Large ? MGGitDoubtLarge : MGGitDoubtNone;
}

- (MGGitDiff *)diff:(MGGitChange *)change error:(NSError **)error {
    if (change.isUntracked && change.isFolder) return [MGGitDiff parse:NSData.data];
    NSString *path = MGJoined(self.place.root, change.path);
    if (change.isUntracked) return [MGGitDiff added:path error:error];
    // The last commit, or nothing at all before the first one.
    MGGitAnswer *answer = [[self ask:MGWords(@"rev-parse --quiet --verify HEAD^{commit}")] answer:error];
    if (!answer) return nil;
    if (answer.code != 0 && answer.code != 1) { if (error) *error = answer.problem; return nil; }
    NSString *base = answer.code ? [self nothing:error] : @"HEAD";
    MGGitDiff *diff = base ? [self diff:change versions:@[base] error:error] : nil;
    if (diff.isBinary) {
        struct stat st;
        diff.sizeBefore = [self sizeOf:change.from ?: change.path in:base];
        diff.sizeAfter = lstat(path.fileSystemRepresentation, &st) ? 0 : st.st_size;
    }
    return diff;
}

- (BOOL)commit:(NSArray<MGGitChange *> *)changes message:(NSString *)message error:(NSError **)error {
    if (![self checkFinished:error]) return NO;
    // Without paths Git would take everything.
    if (!changes.count || !MGTrimmed(message).length) { if (error) *error = MGGitError(MGGitUnknown, nil); return NO; }
    NSMutableArray *new = [NSMutableArray array], *all = [NSMutableArray array];
    for (MGGitChange *c in changes) { [all addObjectsFromArray:c.paths]; if (c.isUntracked) [new addObject:c.path]; }
    MGGitCall *(^with)(NSString *, NSArray *, NSArray *) = ^(NSString *command, NSArray *more, NSArray *names) {
        MGGitCall *call = [self act:[[MGWords(command) arrayByAddingObjectsFromArray:more] arrayByAddingObjectsFromArray:MGWords(FromInput)]];
        call.names = names;
        return call;
    };
    BOOL done = !new.count || [with(@"add --intent-to-add", @[], new) run:error];
    if (done) done = [with(@"-c user.useConfigOnly=true commit --quiet --only --cleanup=whitespace", @[[@"--message=" stringByAppendingString:message]], all) run:error] != nil;
    if (!done && new.count) [with(@"reset --quiet", @[], new) run:nil];
    return done;
}

- (NSString *)authorName:(NSString **)mail {
    MGGitAnswer *answer = [[self ask:MGWords(@"-c user.useConfigOnly=true var GIT_AUTHOR_IDENT")] answer:nil];
    NSString *name, *rest;
    if (!answer || answer.code || !MGCut(MGUTF8(answer.output), @" <", NO, &name, &rest)) return nil;
    MGCut(rest, @">", NO, mail, NULL);
    return name;
}
- (NSString *)authorName { NSString *mail; return [self authorName:&mail]; }
- (NSString *)author {
    NSString *mail, *name = [self authorName:&mail];
    return name && mail.length ? [NSString stringWithFormat:@"%@, %@", name, mail] : name;
}
- (BOOL)hasAuthor { return self.authorName != nil; }
- (BOOL)setAuthor:(NSString *)name email:(NSString *)email error:(NSError **)error {
    return [[self act:@[@"config", @"--local", @"user.name", MGTrimmed(name)]] run:error] && [[self act:@[@"config", @"--local", @"user.email", MGTrimmed(email)]] run:error];
}

- (NSArray<NSArray<NSString *> *> *)restore:(NSArray<MGGitChange *> *)changes error:(NSError **)error {
    NSMutableArray *names = [NSMutableArray array];
    NSMutableArray<NSArray<NSString *> *> *moved = [NSMutableArray array];
    for (MGGitChange *c in changes) if (c.canRestore) [names addObjectsFromArray:c.paths];
    if (!names.count) return moved;
    if (![self check:YES error:error]) return nil;
    BOOL done = YES;
    for (MGGitChange *c in changes) {
        NSString *path = MGJoined(self.place.root, c.path);
        struct stat st;
        if (!done || !c.canRestore || lstat(path.fileSystemRepresentation, &st)) continue;
        NSString *place = [MGFileOps trash:path error:error];
        if (place) [moved addObject:@[place, path]];
        else done = NO;
    }
    if (done) {
        MGGitCall *call = [self act:[MGWords(@"restore --source=HEAD --staged --worktree") arrayByAddingObjectsFromArray:MGWords(FromInput)]];
        call.names = names;
        done = [call run:error] != nil;
    }
    if (done) return moved;
    // Git may have put back some files before it gave up; the work of the user goes before them.
    for (NSArray<NSString *> *pair in moved) {
        if ([MGFileOps exists:pair[1]]) unlink(pair[1].fileSystemRepresentation);
        [MGFileOps rename:pair[0] to:pair[1] error:nil];
    }
    return nil;
}
@end
